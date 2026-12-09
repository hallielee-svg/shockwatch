-- ============================================================================
-- Invasive mechanical ventilation status and new ventilation events
-- from >12 through 24 hours after ICU index time.
--
-- Primary MIMIC source:
-- procedureevents.itemid = 225792, "Invasive Ventilation"
--
-- Primary post-landmark event:
-- New invasive ventilation starts after the 12-hour landmark in a patient
-- who was NOT invasively ventilated at the landmark.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_ventilation_status_12to24_v2` AS

WITH cohort AS (
  SELECT
    subject_id,
    hadm_id,
    stay_id,
    index_time,
    landmark_time,
    horizon_end_time
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2`
),

-- ---------------------------------------------------------------------------
-- Extract invasive-ventilation intervals that overlap the study period.
-- ---------------------------------------------------------------------------
raw_ventilation AS (
  SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    c.index_time,
    c.landmark_time,
    c.horizon_end_time,

    p.itemid,
    d.label AS evidence_label,

    p.starttime AS ventilation_starttime,
    COALESCE(p.endtime, p.starttime) AS ventilation_endtime,
    p.storetime,

    'procedureevents' AS source_table

  FROM cohort AS c
  INNER JOIN `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
    ON c.stay_id = p.stay_id
  INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
    ON p.itemid = d.itemid

  WHERE p.itemid = 225792
    AND p.starttime IS NOT NULL

    -- Interval must overlap the index-to-24h study range.
    AND p.starttime <= c.horizon_end_time
    AND COALESCE(p.endtime, p.starttime) >= c.index_time
),

-- ---------------------------------------------------------------------------
-- Retain usable positive-duration intervals. The observed ventilation records
-- have long durations, but this guard keeps the definition reproducible.
-- ---------------------------------------------------------------------------
ventilation_intervals AS (
  SELECT
    *,
    TIMESTAMP_DIFF(
      ventilation_endtime,
      ventilation_starttime,
      MINUTE
    ) AS ventilation_duration_minutes
  FROM raw_ventilation
  WHERE ventilation_endtime > ventilation_starttime
),

-- ---------------------------------------------------------------------------
-- Determine whether invasive ventilation is active exactly at the landmark.
-- ---------------------------------------------------------------------------
ventilation_at_landmark AS (
  SELECT
    c.stay_id,
    MAX(
      CASE
        WHEN v.ventilation_starttime <= c.landmark_time
         AND v.ventilation_endtime > c.landmark_time
          THEN 1
        ELSE 0
      END
    ) AS invasive_ventilation_at_12h_flag
  FROM cohort AS c
  LEFT JOIN ventilation_intervals AS v
    ON c.stay_id = v.stay_id
  GROUP BY c.stay_id
),

-- ---------------------------------------------------------------------------
-- New ventilation after landmark:
-- must start strictly after 12h, on/before 24h, and last at least 30 minutes
-- within the prediction horizon. It will only count as an outcome in someone
-- not ventilated at 12 hours.
-- ---------------------------------------------------------------------------
new_ventilation_candidates AS (
  SELECT
    c.stay_id,
    v.ventilation_starttime AS event_time,

    TIMESTAMP_DIFF(
      LEAST(v.ventilation_endtime, c.horizon_end_time),
      v.ventilation_starttime,
      MINUTE
    ) AS duration_within_horizon_minutes

  FROM cohort AS c
  INNER JOIN ventilation_intervals AS v
    ON c.stay_id = v.stay_id
  INNER JOIN ventilation_at_landmark AS l
    ON c.stay_id = l.stay_id

  WHERE l.invasive_ventilation_at_12h_flag = 0
    AND v.ventilation_starttime > c.landmark_time
    AND v.ventilation_starttime <= c.horizon_end_time
),

first_new_ventilation AS (
  SELECT
    stay_id,
    MIN(event_time) AS first_new_invasive_ventilation_time
  FROM new_ventilation_candidates
  WHERE duration_within_horizon_minutes >= 30
  GROUP BY stay_id
)

SELECT
  c.subject_id,
  c.hadm_id,
  c.stay_id,

  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  COALESCE(l.invasive_ventilation_at_12h_flag, 0)
    AS invasive_ventilation_at_12h_flag,

  CASE
    WHEN n.first_new_invasive_ventilation_time IS NOT NULL THEN 1
    ELSE 0
  END AS new_invasive_ventilation_12to24_flag,

  n.first_new_invasive_ventilation_time,

  'procedureevents.itemid=225792' AS primary_definition

FROM cohort AS c
LEFT JOIN ventilation_at_landmark AS l
  ON c.stay_id = l.stay_id
LEFT JOIN first_new_ventilation AS n
  ON c.stay_id = n.stay_id;

-- ---- QC / exploratory queries ----
SELECT
COUNT(*) AS total_stays,

COUNTIF(invasive_ventilation_at_12h_flag = 1)
AS ventilated_at_12h,

COUNTIF(new_invasive_ventilation_12to24_flag = 1)
AS new_ventilation_events,

COUNTIF(
new_invasive_ventilation_12to24_flag = 1
AND first_new_invasive_ventilation_time IS NULL
) AS event_missing_time,

COUNTIF(
new_invasive_ventilation_12to24_flag = 0
AND first_new_invasive_ventilation_time IS NOT NULL
) AS nonevent_with_time,

COUNTIF(
first_new_invasive_ventilation_time IS NOT NULL
AND first_new_invasive_ventilation_time <= landmark_time
) AS event_at_or_before_landmark,

COUNTIF(
first_new_invasive_ventilation_time IS NOT NULL
AND first_new_invasive_ventilation_time > horizon_end_time
) AS event_after_horizon

FROM `YOUR_PROJECT.YOUR_DATASET.cs_ventilation_status_12to24_v2`;
