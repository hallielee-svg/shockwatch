-- ============================================================================
-- MCS status and escalation from 12 to 24 hours after ICU index
--
-- Team-approved hierarchy:
--   0 = No MCS
--   1 = IABP
--   2 = Impella
--   3 = ECMO-level support
--
-- Primary MCS escalation:
-- The maximum MCS level active or newly initiated after the 12-hour landmark
-- is greater than the patient's MCS level active at the 12-hour landmark.
--
-- ECMO is labelled "ECMO-level support" because the available procedureevent
-- labels establish ECMO exposure but do not by themselves guarantee VA rather
-- than VV configuration.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_mcs_status_12to24_v2` AS

WITH cohort AS (
  SELECT
    subject_id,
    hadm_id,
    stay_id,
    index_time,
    landmark_time,
    horizon_end_time,
    icu_intime,
    icu_outtime
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2`
),

-- ---------------------------------------------------------------------------
-- Pull every relevant raw device interval that overlaps the index-to-24h
-- study period. Unlike the prior query, do not collapse multiple IABP or
-- Impella intervals across time.
-- ---------------------------------------------------------------------------
raw_intervals AS (
  SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    c.index_time,
    c.landmark_time,
    c.horizon_end_time,

    CASE
      WHEN p.itemid = 224272 THEN 'IABP'
      WHEN p.itemid = 228169 THEN 'Impella'
      WHEN p.itemid IN (229529, 229530) THEN 'ECMO'
    END AS mcs_device,

    CASE
      WHEN p.itemid = 224272 THEN 1
      WHEN p.itemid = 228169 THEN 2
      WHEN p.itemid IN (229529, 229530) THEN 3
    END AS mcs_level,

    p.itemid,
    p.starttime AS device_starttime,
    COALESCE(p.endtime, p.starttime) AS device_endtime,

    CASE
      WHEN p.itemid IN (229529, 229530) THEN 'ECMO procedure line'
      WHEN p.itemid = 224272 THEN 'IABP procedure line'
      WHEN p.itemid = 228169 THEN 'Impella procedure line'
    END AS evidence_source

  FROM cohort AS c
  INNER JOIN `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
    ON c.stay_id = p.stay_id
  WHERE p.itemid IN (224272, 228169, 229529, 229530)
    AND p.starttime IS NOT NULL

    -- Retain intervals that overlap the index-to-24h study period.
    AND p.starttime <= c.horizon_end_time
    AND COALESCE(p.endtime, p.starttime) >= c.index_time
),

-- ---------------------------------------------------------------------------
-- Collapse only duplicate ECMO inflow/outflow records. Their start times are
-- generally the same or nearly the same; grouping by the minute keeps paired
-- lines together while preserving genuinely separate ECMO runs.
-- ---------------------------------------------------------------------------
mcs_intervals AS (
  SELECT
    subject_id,
    hadm_id,
    stay_id,
    index_time,
    landmark_time,
    horizon_end_time,
    mcs_device,
    mcs_level,

    MIN(device_starttime) AS device_starttime,
    MAX(device_endtime) AS device_endtime,

    ARRAY_AGG(DISTINCT itemid ORDER BY itemid) AS source_itemids,
    STRING_AGG(DISTINCT evidence_source, ' | ') AS evidence_sources

  FROM raw_intervals
  GROUP BY
    subject_id,
    hadm_id,
    stay_id,
    index_time,
    landmark_time,
    horizon_end_time,
    mcs_device,
    mcs_level,

    -- Preserve distinct IABP/Impella intervals.
    -- Pair ECMO inflow/outflow records occurring in the same minute.
    CASE
      WHEN mcs_device = 'ECMO'
        THEN TIMESTAMP_TRUNC(device_starttime, MINUTE)
      ELSE device_starttime
    END
),

-- ---------------------------------------------------------------------------
-- MCS level active exactly at the 12h landmark.
-- A device beginning exactly at 12h is considered available at landmark.
-- ---------------------------------------------------------------------------
mcs_at_landmark AS (
  SELECT
    c.stay_id,

    COALESCE(MAX(
      CASE
        WHEN m.device_starttime <= c.landmark_time
         AND m.device_endtime > c.landmark_time
          THEN m.mcs_level
        ELSE 0
      END
    ), 0) AS mcs_level_at_12h

  FROM cohort AS c
  LEFT JOIN mcs_intervals AS m
    ON c.stay_id = m.stay_id
  GROUP BY c.stay_id
),

-- ---------------------------------------------------------------------------
-- Highest MCS level present any time strictly after 12h, through 24h.
-- This includes a device already active at 12h, since it remains part of
-- the patient's support context, but escalation requires a higher level.
-- ---------------------------------------------------------------------------
mcs_after_landmark AS (
  SELECT
    c.stay_id,

    COALESCE(MAX(
      CASE
        WHEN m.device_endtime > c.landmark_time
         AND m.device_starttime <= c.horizon_end_time
          THEN m.mcs_level
        ELSE 0
      END
    ), 0) AS max_mcs_level_12to24h

  FROM cohort AS c
  LEFT JOIN mcs_intervals AS m
    ON c.stay_id = m.stay_id
  GROUP BY c.stay_id
),

-- ---------------------------------------------------------------------------
-- First initiation of a device level higher than support present at landmark.
-- This timestamp will later be compared with other outcome component times.
-- ---------------------------------------------------------------------------
first_escalation AS (
  SELECT
    c.stay_id,
    MIN(m.device_starttime) AS first_mcs_escalation_time

  FROM cohort AS c
  INNER JOIN mcs_at_landmark AS l
    ON c.stay_id = l.stay_id
  INNER JOIN mcs_intervals AS m
    ON c.stay_id = m.stay_id

  WHERE m.device_starttime > c.landmark_time
    AND m.device_starttime <= c.horizon_end_time
    AND m.mcs_level > l.mcs_level_at_12h

  GROUP BY c.stay_id
)

SELECT
  c.subject_id,
  c.hadm_id,
  c.stay_id,
  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  l.mcs_level_at_12h,
  a.max_mcs_level_12to24h,

  CASE
    WHEN a.max_mcs_level_12to24h > l.mcs_level_at_12h THEN 1
    ELSE 0
  END AS mcs_escalation_12to24_flag,

  e.first_mcs_escalation_time,

  CASE l.mcs_level_at_12h
    WHEN 0 THEN 'None'
    WHEN 1 THEN 'IABP'
    WHEN 2 THEN 'Impella'
    WHEN 3 THEN 'ECMO-level support'
  END AS mcs_at_12h_label,

  CASE a.max_mcs_level_12to24h
    WHEN 0 THEN 'None'
    WHEN 1 THEN 'IABP'
    WHEN 2 THEN 'Impella'
    WHEN 3 THEN 'ECMO-level support'
  END AS max_mcs_12to24h_label

FROM cohort AS c
LEFT JOIN mcs_at_landmark AS l
  ON c.stay_id = l.stay_id
LEFT JOIN mcs_after_landmark AS a
  ON c.stay_id = a.stay_id
LEFT JOIN first_escalation AS e
  ON c.stay_id = e.stay_id;

-- ---- QC / exploratory queries ----
SELECT
  mcs_at_12h_label,
  max_mcs_12to24h_label,
  COUNT(*) AS stays,
  COUNTIF(mcs_escalation_12to24_flag = 1) AS escalation_events,
  MIN(first_mcs_escalation_time) AS earliest_escalation_time,
  MAX(first_mcs_escalation_time) AS latest_escalation_time
FROM `YOUR_PROJECT.YOUR_DATASET.cs_mcs_status_12to24_v2`
GROUP BY
  mcs_at_12h_label,
  max_mcs_12to24h_label
ORDER BY
  mcs_level_at_12h,
  max_mcs_level_12to24h;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,

  COUNTIF(
    mcs_escalation_12to24_flag = 1
    AND first_mcs_escalation_time IS NULL
  ) AS escalation_missing_time,

  COUNTIF(
    mcs_escalation_12to24_flag = 0
    AND first_mcs_escalation_time IS NOT NULL
  ) AS nonescalation_with_time,

  COUNTIF(
    first_mcs_escalation_time IS NOT NULL
    AND first_mcs_escalation_time <= landmark_time
  ) AS escalation_at_or_before_landmark,

  COUNTIF(
    first_mcs_escalation_time IS NOT NULL
    AND first_mcs_escalation_time > horizon_end_time
  ) AS escalation_after_horizon

FROM `YOUR_PROJECT.YOUR_DATASET.cs_mcs_status_12to24_v2`;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- Identify vasoactive/inotropic medication item IDs actually present in the
-- landmark-eligible cardiogenic shock cohort.
--
-- This is a discovery/QC query only. Do not use it to define outcomes yet.
-- ============================================================================

SELECT
  i.itemid,
  d.label,
  d.abbreviation,
  d.category,

  i.rateuom,
  i.amountuom,

  COUNT(*) AS infusion_rows,
  COUNT(DISTINCT i.stay_id) AS unique_stays,

  MIN(i.starttime) AS earliest_starttime,
  MAX(i.starttime) AS latest_starttime,

  MIN(i.rate) AS minimum_rate,
  APPROX_QUANTILES(i.rate, 100)[OFFSET(50)] AS median_rate,
  APPROX_QUANTILES(i.rate, 100)[OFFSET(95)] AS p95_rate,
  MAX(i.rate) AS maximum_rate,

  COUNTIF(i.rate IS NULL) AS rows_missing_rate,
  COUNTIF(i.endtime IS NULL) AS rows_missing_endtime

FROM `physionet-data.mimiciv_3_1_icu.inputevents` AS i
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS c
  ON i.stay_id = c.stay_id
INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
  ON i.itemid = d.itemid

WHERE
  REGEXP_CONTAINS(
    LOWER(d.label),
    r'(norepinephrine|epinephrine|phenylephrine|vasopressin|dopamine|dobutamine|milrinone|isoproterenol|angiotensin)'
  )

  -- Restrict to anything that could affect this study's support status:
  -- from ICU admission through the 24-hour post-index horizon.
  AND i.starttime <= c.horizon_end_time
  AND COALESCE(i.endtime, i.starttime) >= c.icu_intime

GROUP BY
  i.itemid,
  d.label,
  d.abbreviation,
  d.category,
  i.rateuom,
  i.amountuom

ORDER BY
  d.label,
  i.rateuom,
  i.itemid;
