-- ============================================================================
-- Death occurring strictly after the 12-hour landmark and through 24 hours
-- after ICU index time.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_death_12to24_v2` AS

SELECT
  subject_id,
  hadm_id,
  stay_id,

  index_time,
  landmark_time,
  horizon_end_time,

  deathtime,

  CASE
    WHEN deathtime > landmark_time
     AND deathtime <= horizon_end_time
      THEN 1
    ELSE 0
  END AS death_12to24_flag,

  CASE
    WHEN deathtime > landmark_time
     AND deathtime <= horizon_end_time
      THEN deathtime
    ELSE NULL
  END AS death_12to24_time

FROM `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2`;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,

  COUNTIF(death_12to24_flag = 1) AS deaths_12to24,

  COUNTIF(
    death_12to24_flag = 1
    AND death_12to24_time IS NULL
  ) AS death_missing_time,

  COUNTIF(
    death_12to24_flag = 0
    AND death_12to24_time IS NOT NULL
  ) AS nondeath_with_time,

  COUNTIF(
    death_12to24_time IS NOT NULL
    AND death_12to24_time <= landmark_time
  ) AS death_at_or_before_landmark,

  COUNTIF(
    death_12to24_time IS NOT NULL
    AND death_12to24_time > horizon_end_time
  ) AS death_after_horizon

FROM `YOUR_PROJECT.YOUR_DATASET.cs_death_12to24_v2`;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- Discover time-stamped cardiac-arrest / CPR procedureevents
-- in the landmark-eligible cardiogenic shock cohort.
-- ============================================================================

SELECT
  p.itemid,
  d.label,
  d.abbreviation,
  d.category,
  d.param_type,

  COUNT(*) AS procedure_rows,
  COUNT(DISTINCT p.stay_id) AS unique_stays,

  MIN(p.starttime) AS earliest_starttime,
  MAX(p.starttime) AS latest_starttime,

  COUNTIF(p.starttime IS NULL) AS missing_starttime_rows,
  COUNTIF(p.endtime IS NULL) AS missing_endtime_rows,

  APPROX_QUANTILES(
    TIMESTAMP_DIFF(
      COALESCE(p.endtime, p.starttime),
      p.starttime,
      MINUTE
    ),
    100
  )[OFFSET(50)] AS median_duration_minutes

FROM `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS c
  ON p.stay_id = c.stay_id
INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
  ON p.itemid = d.itemid

WHERE
  p.starttime <= c.horizon_end_time
  AND COALESCE(p.endtime, p.starttime) >= c.icu_intime

  AND (
    p.itemid = 225466
    OR REGEXP_CONTAINS(
      LOWER(d.label),
      r'(cardiac arrest|cardiopulmonary resuscitation|bcprb|code blue|resuscitation)'
    )
  )

GROUP BY
  p.itemid,
  d.label,
  d.abbreviation,
  d.category,
  d.param_type

ORDER BY
  unique_stays DESC,
  d.label,
  p.itemid;
