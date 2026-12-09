-- ============================================================================
-- Baseline demographic and comorbidity predictors
--
-- One row per landmark-eligible cardiogenic shock ICU stay.
--
-- IMPORTANT:
-- Diagnoses are admission-level discharge coding. They are appropriate for
-- retrospective risk adjustment but may include diagnoses confirmed later in
-- the hospital course. We will perform a sensitivity analysis excluding them.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_baseline_comorbidity_v2` AS

WITH cohort AS (
  SELECT
    subject_id,
    hadm_id,
    stay_id,
    age,
    admittime,
    dischtime,
    icu_intime,
    icu_outtime,
    index_time,
    landmark_time,
    horizon_end_time,
    first_careunit,
    last_careunit
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2`
),

admission_comorbidities AS (
  SELECT
    d.hadm_id,

    -- Heart failure or cardiomyopathy
    MAX(
      CASE
        WHEN d.icd_version = 9
          AND (
            d.icd_code LIKE '428%'
            OR d.icd_code LIKE '425%'
          )
          THEN 1
        WHEN d.icd_version = 10
          AND (
            d.icd_code LIKE 'I50%'
            OR d.icd_code LIKE 'I42%'
          )
          THEN 1
        ELSE 0
      END
    ) AS heart_failure_cardiomyopathy_flag,

    -- Ischemic heart disease / acute or chronic myocardial infarction
    MAX(
      CASE
        WHEN d.icd_version = 9
          AND (
            d.icd_code LIKE '410%'
            OR d.icd_code LIKE '411%'
            OR d.icd_code LIKE '412%'
            OR d.icd_code LIKE '414%'
          )
          THEN 1
        WHEN d.icd_version = 10
          AND (
            d.icd_code LIKE 'I21%'
            OR d.icd_code LIKE 'I22%'
            OR d.icd_code LIKE 'I23%'
            OR d.icd_code LIKE 'I24%'
            OR d.icd_code LIKE 'I25%'
          )
          THEN 1
        ELSE 0
      END
    ) AS ischemic_heart_disease_flag,

    -- Diabetes mellitus
    MAX(
      CASE
        WHEN d.icd_version = 9
          AND d.icd_code LIKE '250%'
          THEN 1
        WHEN d.icd_version = 10
          AND (
            d.icd_code LIKE 'E10%'
            OR d.icd_code LIKE 'E11%'
            OR d.icd_code LIKE 'E13%'
          )
          THEN 1
        ELSE 0
      END
    ) AS diabetes_flag,

    -- Chronic kidney disease
    MAX(
      CASE
        WHEN d.icd_version = 9
          AND d.icd_code LIKE '585%'
          THEN 1
        WHEN d.icd_version = 10
          AND d.icd_code LIKE 'N18%'
          THEN 1
        ELSE 0
      END
    ) AS chronic_kidney_disease_flag,

    -- Chronic obstructive pulmonary disease
    MAX(
      CASE
        WHEN d.icd_version = 9
          AND d.icd_code IN ('491', '492', '496')
          THEN 1
        WHEN d.icd_version = 9
          AND (
            d.icd_code LIKE '491%'
            OR d.icd_code LIKE '492%'
            OR d.icd_code LIKE '496%'
          )
          THEN 1
        WHEN d.icd_version = 10
          AND d.icd_code LIKE 'J44%'
          THEN 1
        ELSE 0
      END
    ) AS copd_flag,

    -- Hypertension
    MAX(
      CASE
        WHEN d.icd_version = 9
          AND (
            d.icd_code LIKE '401%'
            OR d.icd_code LIKE '402%'
            OR d.icd_code LIKE '403%'
            OR d.icd_code LIKE '404%'
            OR d.icd_code LIKE '405%'
          )
          THEN 1
        WHEN d.icd_version = 10
          AND (
            d.icd_code LIKE 'I10%'
            OR d.icd_code LIKE 'I11%'
            OR d.icd_code LIKE 'I12%'
            OR d.icd_code LIKE 'I13%'
            OR d.icd_code LIKE 'I15%'
          )
          THEN 1
        ELSE 0
      END
    ) AS hypertension_flag,

    -- Atrial fibrillation / atrial flutter
    MAX(
      CASE
        WHEN d.icd_version = 9
          AND d.icd_code LIKE '4273%'
          THEN 1
        WHEN d.icd_version = 10
          AND d.icd_code LIKE 'I48%'
          THEN 1
        ELSE 0
      END
    ) AS atrial_fibrillation_flutter_flag

  FROM `physionet-data.mimiciv_3_1_hosp.diagnoses_icd` AS d
  INNER JOIN cohort AS c
    ON d.hadm_id = c.hadm_id
  GROUP BY d.hadm_id
)

SELECT
  c.subject_id,
  c.hadm_id,
  c.stay_id,

  c.age,
  c.admittime,
  c.dischtime,
  c.icu_intime,
  c.icu_outtime,
  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  c.first_careunit,
  c.last_careunit,

  COALESCE(a.heart_failure_cardiomyopathy_flag, 0)
    AS heart_failure_cardiomyopathy_flag,

  COALESCE(a.ischemic_heart_disease_flag, 0)
    AS ischemic_heart_disease_flag,

  COALESCE(a.diabetes_flag, 0)
    AS diabetes_flag,

  COALESCE(a.chronic_kidney_disease_flag, 0)
    AS chronic_kidney_disease_flag,

  COALESCE(a.copd_flag, 0)
    AS copd_flag,

  COALESCE(a.hypertension_flag, 0)
    AS hypertension_flag,

  COALESCE(a.atrial_fibrillation_flutter_flag, 0)
    AS atrial_fibrillation_flutter_flag

FROM cohort AS c
LEFT JOIN admission_comorbidities AS a
  ON c.hadm_id = a.hadm_id;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,
  COUNT(DISTINCT stay_id) AS unique_stays,

  COUNTIF(age IS NULL) AS missing_age,

  COUNTIF(heart_failure_cardiomyopathy_flag = 1) AS heart_failure_cardiomyopathy,
  COUNTIF(ischemic_heart_disease_flag = 1) AS ischemic_heart_disease,
  COUNTIF(diabetes_flag = 1) AS diabetes,
  COUNTIF(chronic_kidney_disease_flag = 1) AS chronic_kidney_disease,
  COUNTIF(copd_flag = 1) AS copd,
  COUNTIF(hypertension_flag = 1) AS hypertension,
  COUNTIF(atrial_fibrillation_flutter_flag = 1) AS atrial_fibrillation_flutter

FROM `YOUR_PROJECT.YOUR_DATASET.cs_baseline_comorbidity_v2`;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- Verify candidate vital-sign and laboratory item IDs before serial extraction
-- ============================================================================
WITH requested_icu_items AS (
  SELECT itemid
  FROM UNNEST([
    220052,  -- arterial MAP
    52,      -- legacy arterial MAP
    220179,  -- noninvasive systolic BP
    51,      -- legacy systolic BP
    220045,  -- heart rate
    211      -- legacy heart rate
  ]) AS itemid
),

requested_lab_items AS (
  SELECT itemid
  FROM UNNEST([
    50813,  -- lactate
    50820,  -- pH (candidate; verify fluid/specimen)
    50912,  -- creatinine
    50885,  -- total bilirubin
    50861,  -- ALT
    50878   -- AST
  ]) AS itemid
)

SELECT
  'icu.d_items' AS dictionary_source,
  d.itemid,
  d.label,
  d.abbreviation,
  d.linksto,
  d.category,
  d.unitname AS unit,
  d.param_type
FROM `physionet-data.mimiciv_3_1_icu.d_items` AS d
INNER JOIN requested_icu_items AS r
  ON d.itemid = r.itemid

UNION ALL

SELECT
  'hosp.d_labitems' AS dictionary_source,
  dl.itemid,
  dl.label,
  CAST(NULL AS STRING) AS abbreviation,
  CAST(NULL AS STRING) AS linksto,
  dl.category,
  dl.fluid AS unit,
  CAST(NULL AS STRING) AS param_type
FROM `physionet-data.mimiciv_3_1_hosp.d_labitems` AS dl
INNER JOIN requested_lab_items AS r
  ON dl.itemid = r.itemid

ORDER BY
  dictionary_source,
  itemid;

-- ---- QC / exploratory queries ----
Discovering on invasive map

-- ============================================================================
-- Find all current MIMIC-IV MAP-related chartevent item IDs and inspect use
-- in the landmark cardiogenic shock cohort.
-- ============================================================================

SELECT
  d.itemid,
  d.label,
  d.abbreviation,
  d.category,
  d.unitname,
  d.param_type,

  COUNT(ce.stay_id) AS chart_rows,
  COUNT(DISTINCT ce.stay_id) AS unique_stays,

  MIN(ce.valuenum) AS minimum_value,
  APPROX_QUANTILES(ce.valuenum, 100)[OFFSET(50)] AS median_value,
  APPROX_QUANTILES(ce.valuenum, 100)[OFFSET(95)] AS p95_value,
  MAX(ce.valuenum) AS maximum_value

FROM `physionet-data.mimiciv_3_1_icu.d_items` AS d
LEFT JOIN `physionet-data.mimiciv_3_1_icu.chartevents` AS ce
  ON d.itemid = ce.itemid
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS c
  ON ce.stay_id = c.stay_id
 AND ce.charttime >= c.index_time
 AND ce.charttime < c.landmark_time

WHERE
  REGEXP_CONTAINS(
    LOWER(d.label),
    r'(mean arterial|blood pressure mean|arterial pressure mean|non.?invasive.*mean)'
  )
  AND d.linksto = 'chartevents'

GROUP BY
  d.itemid,
  d.label,
  d.abbreviation,
  d.category,
  d.unitname,
  d.param_type

HAVING COUNT(ce.stay_id) > 0

ORDER BY
  unique_stays DESC,
  d.itemid;
