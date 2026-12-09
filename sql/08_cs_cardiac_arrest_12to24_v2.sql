-- ============================================================================
-- Cardiac arrest occurring strictly after the 12-hour landmark and through
-- 24 hours after ICU index time.
--
-- Primary source:
-- procedureevents.itemid = 225466 ("Cardiac Arrest")
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_cardiac_arrest_12to24_v2` AS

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

arrest_events AS (
  SELECT
    c.stay_id,
    MIN(p.starttime) AS first_cardiac_arrest_time
  FROM cohort AS c
  INNER JOIN `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
    ON c.stay_id = p.stay_id

  WHERE p.itemid = 225466
    AND p.starttime > c.landmark_time
    AND p.starttime <= c.horizon_end_time

  GROUP BY c.stay_id
)

SELECT
  c.subject_id,
  c.hadm_id,
  c.stay_id,

  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  CASE
    WHEN a.first_cardiac_arrest_time IS NOT NULL THEN 1
    ELSE 0
  END AS cardiac_arrest_12to24_flag,

  a.first_cardiac_arrest_time,

  'procedureevents.itemid=225466 (Cardiac Arrest)' AS primary_definition

FROM cohort AS c
LEFT JOIN arrest_events AS a
  ON c.stay_id = a.stay_id;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,

  COUNTIF(cardiac_arrest_12to24_flag = 1) AS cardiac_arrest_events,

  COUNTIF(
    cardiac_arrest_12to24_flag = 1
    AND first_cardiac_arrest_time IS NULL
  ) AS event_missing_time,

  COUNTIF(
    cardiac_arrest_12to24_flag = 0
    AND first_cardiac_arrest_time IS NOT NULL
  ) AS nonevent_with_time,

  COUNTIF(
    first_cardiac_arrest_time IS NOT NULL
    AND first_cardiac_arrest_time <= landmark_time
  ) AS event_at_or_before_landmark,

  COUNTIF(
    first_cardiac_arrest_time IS NOT NULL
    AND first_cardiac_arrest_time > horizon_end_time
  ) AS event_after_horizon

FROM `YOUR_PROJECT.YOUR_DATASET.cs_cardiac_arrest_12to24_v2`;
