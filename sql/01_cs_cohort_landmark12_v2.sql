CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS

WITH

-- ---------------------------------------------------------------------------
-- 1. Admission-level cardiogenic shock diagnosis flag
-- ---------------------------------------------------------------------------
cs_diagnosis AS (
SELECT
hadm_id,
MAX(
CASE
WHEN icd_version = 9
AND REPLACE(icd_code, '.', '') = '78551'
THEN 1
WHEN icd_version = 10
AND REPLACE(icd_code, '.', '') = 'R570'
THEN 1
ELSE 0
END
) AS cs_diagnosis_flag
 FROM `physionet-data.mimiciv_3_1_hosp.diagnoses_icd`
GROUP BY hadm_id
),

-- ---------------------------------------------------------------------------
-- 2. Adult hospital admissions
-- MIMIC ages >89 are protected; record them as 90 rather than attempting
-- to infer an exact age.
-- ---------------------------------------------------------------------------
adult_admissions AS (
SELECT
a.subject_id,
a.hadm_id,
a.admittime,
a.dischtime,
a.deathtime,
a.hospital_expire_flag,

CASE
WHEN EXTRACT(YEAR FROM a.admittime) - p.anchor_year + p.anchor_age > 89
THEN 90
ELSE EXTRACT(YEAR FROM a.admittime) - p.anchor_year + p.anchor_age
END AS age
FROM `physionet-data.mimiciv_3_1_hosp.admissions` AS a
INNER JOIN `physionet-data.mimiciv_3_1_hosp.patients` AS p
ON a.subject_id = p.subject_id
WHERE
CASE
WHEN EXTRACT(YEAR FROM a.admittime) - p.anchor_year + p.anchor_age > 89
THEN 90
ELSE EXTRACT(YEAR FROM a.admittime) - p.anchor_year + p.anchor_age
END >= 18
),

-- ---------------------------------------------------------------------------
-- 3. Rank ICU stays so that we retain the first ICU stay per admission.
-- This avoids multiple correlated rows for the same admission.
-- ---------------------------------------------------------------------------
icu_stays_ranked AS (
SELECT
i.subject_id,
i.hadm_id,
i.stay_id,
i.intime,
i.outtime,
i.first_careunit,
i.last_careunit,

ROW_NUMBER() OVER (
PARTITION BY i.hadm_id
ORDER BY i.intime, i.stay_id
) AS icu_stay_rank
FROM `physionet-data.mimiciv_3_1_icu.icustays` AS i
),

first_icu_per_admission AS (
SELECT
subject_id,
hadm_id,
stay_id,
intime,
outtime,
first_careunit,
last_careunit
FROM icu_stays_ranked
WHERE icu_stay_rank = 1
),

-- ---------------------------------------------------------------------------
-- 4. Merge the diagnosis-based CS phenotype with adult admissions and ICU stay.
-- At this stage, everyone with cardiogenic shock is retained, even if they
-- die or leave the ICU before 12 hours. That makes exclusions auditable.
-- ---------------------------------------------------------------------------
candidate_cohort AS (
SELECT
i.subject_id,
i.hadm_id,
i.stay_id,

a.age,
a.admittime,
a.dischtime,
a.deathtime,
a.hospital_expire_flag,

i.intime AS icu_intime,
i.outtime AS icu_outtime,
i.first_careunit,
i.last_careunit,

-- For this first revised analysis, shock index is ICU admission.
-- Replace later only if you formally validate a computable shock-recognition time.
i.intime AS index_time,

TIMESTAMP_ADD(i.intime, INTERVAL 12 HOUR) AS landmark_time,
TIMESTAMP_ADD(i.intime, INTERVAL 24 HOUR) AS horizon_end_time,

d.cs_diagnosis_flag
FROM first_icu_per_admission AS i
INNER JOIN adult_admissions AS a
ON i.hadm_id = a.hadm_id
INNER JOIN cs_diagnosis AS d
ON i.hadm_id = d.hadm_id
WHERE d.cs_diagnosis_flag = 1
),

-- ---------------------------------------------------------------------------
-- 5. Explicit eligibility/exclusion flags at the 12-hour landmark.
--
-- We use ICU discharge/exit as the observability rule, not hospital discharge.
-- A patient is eligible if their ICU stay reaches the 12-hour landmark
-- and they have not died before that point.
-- ---------------------------------------------------------------------------
cohort_with_flags AS (
SELECT
*,

CASE
WHEN deathtime IS NOT NULL
AND deathtime <= landmark_time
THEN 1
ELSE 0
END AS death_at_or_before_landmark_flag,

CASE
WHEN icu_outtime <= landmark_time
THEN 1
ELSE 0
END AS icu_exit_at_or_before_landmark_flag,

CASE
WHEN icu_outtime > landmark_time
AND (deathtime IS NULL OR deathtime > landmark_time)
THEN 1
ELSE 0
END AS landmark_eligible_flag,

CASE
WHEN deathtime IS NOT NULL
AND deathtime <= landmark_time
THEN 'death_at_or_before_landmark'

WHEN icu_outtime <= landmark_time
THEN 'ICU_exit_at_or_before_landmark'

ELSE 'eligible'
END AS landmark_eligibility_status
FROM candidate_cohort
)

-- ---------------------------------------------------------------------------
-- 6. Final output:
-- Keep only landmark-eligible stays for the model-development cohort.
-- The eligibility flags remain so this table can be audited later.
-- ---------------------------------------------------------------------------
SELECT
subject_id,
hadm_id,
stay_id,

age,
admittime,
dischtime,
deathtime,
hospital_expire_flag,

icu_intime,
icu_outtime,
first_careunit,
last_careunit,

cs_diagnosis_flag,

index_time,
landmark_time,
horizon_end_time,

death_at_or_before_landmark_flag,
icu_exit_at_or_before_landmark_flag,
landmark_eligible_flag,
landmark_eligibility_status

FROM cohort_with_flags
WHERE landmark_eligible_flag = 1;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_eligible_stays,
  COUNT(DISTINCT stay_id) AS unique_stays,
  COUNT(DISTINCT hadm_id) AS unique_admissions,
  COUNT(DISTINCT subject_id) AS unique_patients,

  COUNTIF(landmark_eligible_flag = 1) AS landmark_eligible_stays,
  COUNTIF(icu_outtime <= landmark_time) AS invalid_icu_exit_at_or_before_landmark,
  COUNTIF(deathtime IS NOT NULL AND deathtime <= landmark_time)
    AS invalid_death_at_or_before_landmark,

  MIN(index_time) AS earliest_index_time,
  MAX(index_time) AS latest_index_time
FROM `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2`;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- Find candidate MCS-related item IDs in the MIMIC-IV ICU dictionary
-- ============================================================================
SELECT
  itemid,
  label,
  abbreviation,
  linksto,
  category,
  unitname,
  param_type
FROM `physionet-data.mimiciv_3_1_icu.d_items`
WHERE
  REGEXP_CONTAINS(
    LOWER(label),
    r'(iabp|balloon pump|intra.?aortic|impella|ecmo|extracorporeal)'
  )
  OR REGEXP_CONTAINS(
    LOWER(COALESCE(abbreviation, '')),
    r'(iabp|balloon|impella|ecmo)'
  )
ORDER BY
  linksto,
  category,
  label,
  itemid;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- Diagnostic: inspect candidate MCS procedureevents in the 2,912-stay cohort
-- ============================================================================
SELECT
  p.itemid,
  d.label,
  COUNT(*) AS procedure_rows,
  COUNT(DISTINCT p.stay_id) AS unique_stays,
  MIN(p.starttime) AS earliest_starttime,
  MAX(p.starttime) AS latest_starttime,
  COUNTIF(p.starttime IS NULL) AS missing_starttime_rows,
  COUNTIF(p.endtime IS NULL) AS missing_endtime_rows
FROM `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS c
  ON p.stay_id = c.stay_id
INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
  ON p.itemid = d.itemid
WHERE p.itemid IN (
  224272,  -- IABP line
  228169,  -- Impella line
  229529,  -- ECMO inflow line
  229530   -- ECMO outflow line
)
GROUP BY
  p.itemid,
  d.label
ORDER BY
  P.itemid;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- Sample MCS records for manual plausibility checking
-- ============================================================================
SELECT
  c.subject_id,
  c.hadm_id,
  p.stay_id,

  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  p.itemid,
  d.label,

  p.starttime,
  p.endtime,
  p.storetime,

  DATETIME_DIFF(
    DATETIME(p.starttime),
    DATETIME(c.index_time),
    HOUR
  ) AS hours_from_index_to_mcs_start,

  DATETIME_DIFF(
    DATETIME(COALESCE(p.endtime, p.starttime)),
    DATETIME(c.index_time),
    HOUR
  ) AS hours_from_index_to_mcs_end

FROM `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS c
  ON p.stay_id = c.stay_id
INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
  ON p.itemid = d.itemid
WHERE p.itemid IN (224272, 228169, 229529, 229530)
ORDER BY
  p.stay_id,
  p.starttime,
  p.itemid
LIMIT 200;
