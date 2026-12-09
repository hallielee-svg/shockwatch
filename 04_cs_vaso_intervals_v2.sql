-- ============================================================================
-- Vasoactive / inotropic infusion intervals for landmark CS cohort
--
-- Included medications:
--  Norepinephrine, epinephrine, phenylephrine, vasopressin, dopamine,
--  dobutamine, milrinone, and angiotensin II.
--
-- Each row is a rate-specific infusion interval from MIMIC inputevents.
-- MIMIC creates a new interval when the infusion rate changes.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_vaso_intervals_v2` AS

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

raw_vaso AS (
  SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,

    c.index_time,
    c.landmark_time,
    c.horizon_end_time,
    c.icu_intime,
    c.icu_outtime,

    i.itemid,
    d.label AS evidence_label,

    CASE
      WHEN i.itemid = 221906 THEN 'Norepinephrine'
      WHEN i.itemid = 221289 THEN 'Epinephrine'
      WHEN i.itemid IN (221749, 229630, 229632) THEN 'Phenylephrine'
      WHEN i.itemid = 222315 THEN 'Vasopressin'
      WHEN i.itemid = 221662 THEN 'Dopamine'
      WHEN i.itemid = 221653 THEN 'Dobutamine'
      WHEN i.itemid = 221986 THEN 'Milrinone'
      WHEN i.itemid = 229764 THEN 'Angiotensin II'
    END AS vaso_agent,

    CASE
      WHEN i.itemid IN (
        221906, 221289, 221749, 229630, 229632, 221662, 221653, 221986
      ) THEN 'mcg/kg/min'

      WHEN i.itemid = 222315 THEN 'units/hour'
      WHEN i.itemid = 229764 THEN 'ng/kg/min'
    END AS expected_rate_unit,

    i.rate AS infusion_rate,
    i.rateuom AS observed_rate_unit,

    i.starttime AS infusion_starttime,
    COALESCE(i.endtime, i.starttime) AS infusion_endtime,
    i.storetime,

    'inputevents' AS source_table

  FROM cohort AS c
  INNER JOIN `physionet-data.mimiciv_3_1_icu.inputevents` AS i
    ON c.stay_id = i.stay_id
  INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
    ON i.itemid = d.itemid

  WHERE i.itemid IN (
    221906,                                  -- norepinephrine
    221289,                                  -- epinephrine
    221749, 229630, 229632,                  -- phenylephrine formulations
    222315,                                  -- vasopressin
    221662,                                  -- dopamine
    221653,                                  -- dobutamine
    221986,                                  -- milrinone
    229764                                   -- angiotensin II
  )

    -- Retain intervals that overlap the study time range:
    -- ICU arrival through 24 hours after index.
    AND i.starttime <= c.horizon_end_time
    AND COALESCE(i.endtime, i.starttime) >= c.icu_intime

    -- Rate is required for a rate-based exposure or escalation definition.
    AND i.rate IS NOT NULL
    AND i.rate > 0
),

clean_vaso AS (
  SELECT
    *,

    -- Rate must agree with the expected documented unit for this agent.
    CASE
      WHEN LOWER(observed_rate_unit) = LOWER(expected_rate_unit) THEN 1
      ELSE 0
    END AS expected_rate_unit_flag,

    -- Ensure malformed / zero-duration records do not enter persistence logic.
    CASE
      WHEN infusion_endtime > infusion_starttime THEN 1
      ELSE 0
    END AS positive_duration_flag,

    TIMESTAMP_DIFF(
      infusion_endtime,
      infusion_starttime,
      MINUTE
    ) AS interval_duration_minutes,

    -- Flag infusions active at the 12-hour landmark.
    CASE
      WHEN infusion_starttime <= landmark_time
       AND infusion_endtime > landmark_time
        THEN 1
      ELSE 0
    END AS active_at_landmark_flag,

    -- Flag infusion intervals occurring after the landmark, in the 12–24h window.
    CASE
      WHEN infusion_endtime > landmark_time
       AND infusion_starttime <= horizon_end_time
        THEN 1
      ELSE 0
    END AS overlaps_12to24h_flag

  FROM raw_vaso
)

SELECT
  subject_id,
  hadm_id,
  stay_id,

  index_time,
  landmark_time,
  horizon_end_time,

  itemid,
  evidence_label,
  vaso_agent,

  infusion_rate,
  observed_rate_unit,
  expected_rate_unit,

  infusion_starttime,
  infusion_endtime,
  storetime,

  interval_duration_minutes,

  expected_rate_unit_flag,
  positive_duration_flag,
  active_at_landmark_flag,
  overlaps_12to24h_flag,

  source_table

FROM clean_vaso

WHERE expected_rate_unit_flag = 1
  AND positive_duration_flag = 1;
