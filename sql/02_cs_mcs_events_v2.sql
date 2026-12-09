-- ============================================================================
-- MCS procedure-event table for landmark cardiogenic-shock cohort
--
-- MCS hierarchy:
--   0 = None
--   1 = IABP
--   2 = Impella
--   3 = ECMO-level support
--
-- NOTE:
-- The ECMO procedureevent labels establish ECMO support, but they do not
-- reliably identify VA versus VV configuration. Therefore this code labels
-- level 3 as "ECMO" / "ECMO-level support", not specifically VA-ECMO.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_mcs_events_v2` AS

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

raw_mcs AS (
  SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,

    c.index_time,
    c.landmark_time,
    c.horizon_end_time,
    c.icu_intime,
    c.icu_outtime,

    p.itemid,
    d.label AS evidence_label,
    p.starttime,
    p.endtime,
    p.storetime,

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

    'procedureevents' AS source_table

  FROM cohort AS c
  INNER JOIN `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
    ON c.stay_id = p.stay_id
  INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
    ON p.itemid = d.itemid

  WHERE p.itemid IN (224272, 228169, 229529, 229530)

    -- Require a usable start time.
    AND p.starttime IS NOT NULL

    -- Retain only device intervals overlapping ICU admission through the
    -- 24-hour study horizon. This prevents later ICU-course devices from
    -- entering this short-horizon analysis.
    AND p.starttime <= c.horizon_end_time
    AND COALESCE(p.endtime, p.starttime) >= c.icu_intime
),

-- Collapse duplicate rows for the same device category.
-- Especially important for ECMO, which commonly has inflow + outflow records.
device_episodes AS (
  SELECT
    subject_id,
    hadm_id,
    stay_id,

    index_time,
    landmark_time,
    horizon_end_time,
    icu_intime,
    icu_outtime,

    mcs_device,
    mcs_level,

    MIN(starttime) AS device_starttime,
    MAX(COALESCE(endtime, starttime)) AS device_endtime,

    ARRAY_AGG(DISTINCT itemid ORDER BY itemid) AS source_itemids,
    STRING_AGG(DISTINCT evidence_label, ' | ' ORDER BY evidence_label)
      AS evidence_labels,

    'procedureevents' AS source_table

  FROM raw_mcs
  GROUP BY
    subject_id,
    hadm_id,
    stay_id,
    index_time,
    landmark_time,
    horizon_end_time,
    icu_intime,
    icu_outtime,
    mcs_device,
    mcs_level
)

SELECT
  subject_id,
  hadm_id,
  stay_id,

  index_time,
  landmark_time,
  horizon_end_time,

  mcs_device,
  mcs_level,

  device_starttime,
  device_endtime,

  source_itemids,
  evidence_labels,
  source_table,

  -- Device is active at landmark if its interval overlaps the exact landmark.
  CASE
    WHEN device_starttime <= landmark_time
     AND device_endtime > landmark_time
      THEN 1
    ELSE 0
  END AS active_at_landmark_flag,

  -- Device began after the prediction landmark and during the prediction horizon.
  CASE
    WHEN device_starttime > landmark_time
     AND device_starttime <= horizon_end_time
      THEN 1
    ELSE 0
  END AS started_after_landmark_flag,

  TIMESTAMP_DIFF(device_starttime, index_time, MINUTE) / 60.0
    AS hours_from_index_to_device_start,

  TIMESTAMP_DIFF(device_starttime, landmark_time, MINUTE) / 60.0
    AS hours_from_landmark_to_device_start

FROM device_episodes;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- MCS event table quality check
-- ============================================================================
SELECT
  mcs_device,
  mcs_level,

  COUNT(*) AS device_episodes,
  COUNT(DISTINCT stay_id) AS unique_stays,

  COUNTIF(active_at_landmark_flag = 1) AS active_at_12h,
  COUNTIF(started_after_landmark_flag = 1) AS started_12_to_24h,

  COUNTIF(device_starttime > device_endtime) AS invalid_time_order,

  MIN(hours_from_index_to_device_start) AS min_hours_from_index,
  MAX(hours_from_index_to_device_start) AS max_hours_from_index

FROM `YOUR_PROJECT.YOUR_DATASET.cs_mcs_events_v2`
GROUP BY
  mcs_device,
  mcs_level
ORDER BY
  mcs_level;
