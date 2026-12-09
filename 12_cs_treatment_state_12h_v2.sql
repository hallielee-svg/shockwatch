-- ============================================================================
-- Treatment state available at exactly the 12-hour landmark
--
-- These are predictors, not outcomes:
-- - MCS level at 12h
-- - invasive ventilation status at 12h
-- - vasoactive/inotropic agent count and agent-specific rates at 12h
--
-- No post-landmark information is used.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_treatment_state_12h_v2` AS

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

-- Agent-specific landmark rates were already calculated while constructing
-- the vasoactive outcome. Recreate them from the clean interval table here so
-- the predictor table remains independently auditable.
vaso_at_landmark AS (
  SELECT
    v.stay_id,
    v.vaso_agent,
    v.infusion_rate,
    v.expected_rate_unit,
    v.infusion_starttime,
    v.infusion_endtime
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_vaso_intervals_v2` AS v
  WHERE v.active_at_landmark_flag = 1
    AND v.vaso_agent IN (
      'Norepinephrine',
      'Epinephrine',
      'Phenylephrine',
      'Vasopressin',
      'Dopamine',
      'Dobutamine',
      'Milrinone'
    )
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY v.stay_id, v.vaso_agent
    ORDER BY v.infusion_starttime DESC, v.infusion_endtime DESC
  ) = 1
),

vaso_wide AS (
  SELECT
    stay_id,

    COUNT(DISTINCT vaso_agent) AS vaso_agent_count_at_12h,

    MAX(IF(vaso_agent = 'Norepinephrine', 1, 0))
      AS norepinephrine_active_at_12h_flag,
    MAX(IF(vaso_agent = 'Norepinephrine', infusion_rate, NULL))
      AS norepinephrine_rate_at_12h,

    MAX(IF(vaso_agent = 'Epinephrine', 1, 0))
      AS epinephrine_active_at_12h_flag,
    MAX(IF(vaso_agent = 'Epinephrine', infusion_rate, NULL))
      AS epinephrine_rate_at_12h,

    MAX(IF(vaso_agent = 'Phenylephrine', 1, 0))
      AS phenylephrine_active_at_12h_flag,
    MAX(IF(vaso_agent = 'Phenylephrine', infusion_rate, NULL))
      AS phenylephrine_rate_at_12h,

    MAX(IF(vaso_agent = 'Vasopressin', 1, 0))
      AS vasopressin_active_at_12h_flag,
    MAX(IF(vaso_agent = 'Vasopressin', infusion_rate, NULL))
      AS vasopressin_rate_at_12h,

    MAX(IF(vaso_agent = 'Dopamine', 1, 0))
      AS dopamine_active_at_12h_flag,
    MAX(IF(vaso_agent = 'Dopamine', infusion_rate, NULL))
      AS dopamine_rate_at_12h,

    MAX(IF(vaso_agent = 'Dobutamine', 1, 0))
      AS dobutamine_active_at_12h_flag,
    MAX(IF(vaso_agent = 'Dobutamine', infusion_rate, NULL))
      AS dobutamine_rate_at_12h,

    MAX(IF(vaso_agent = 'Milrinone', 1, 0))
      AS milrinone_active_at_12h_flag,
    MAX(IF(vaso_agent = 'Milrinone', infusion_rate, NULL))
      AS milrinone_rate_at_12h

  FROM vaso_at_landmark
  GROUP BY stay_id
)

SELECT
  c.subject_id,
  c.hadm_id,
  c.stay_id,
  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  -- MCS state at 12 hours
  COALESCE(m.mcs_level_at_12h, 0) AS mcs_level_at_12h,
  COALESCE(m.mcs_at_12h_label, 'None') AS mcs_at_12h_label,

  -- Invasive ventilation at 12 hours
  COALESCE(vent.invasive_ventilation_at_12h_flag, 0)
    AS invasive_ventilation_at_12h_flag,

  -- Vasoactive support at 12 hours
  COALESCE(v.vaso_agent_count_at_12h, 0) AS vaso_agent_count_at_12h,

  COALESCE(v.norepinephrine_active_at_12h_flag, 0)
    AS norepinephrine_active_at_12h_flag,
  v.norepinephrine_rate_at_12h,

  COALESCE(v.epinephrine_active_at_12h_flag, 0)
    AS epinephrine_active_at_12h_flag,
  v.epinephrine_rate_at_12h,

  COALESCE(v.phenylephrine_active_at_12h_flag, 0)
    AS phenylephrine_active_at_12h_flag,
  v.phenylephrine_rate_at_12h,

  COALESCE(v.vasopressin_active_at_12h_flag, 0)
    AS vasopressin_active_at_12h_flag,
  v.vasopressin_rate_at_12h,

  COALESCE(v.dopamine_active_at_12h_flag, 0)
    AS dopamine_active_at_12h_flag,
  v.dopamine_rate_at_12h,

  COALESCE(v.dobutamine_active_at_12h_flag, 0)
    AS dobutamine_active_at_12h_flag,
  v.dobutamine_rate_at_12h,

  COALESCE(v.milrinone_active_at_12h_flag, 0)
    AS milrinone_active_at_12h_flag,
  v.milrinone_rate_at_12h

FROM cohort AS c
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_mcs_status_12to24_v2` AS m
  ON c.stay_id = m.stay_id
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_ventilation_status_12to24_v2` AS vent
  ON c.stay_id = vent.stay_id
LEFT JOIN vaso_wide AS v
  ON c.stay_id = v.stay_id;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,
  COUNT(DISTINCT stay_id) AS unique_stays,

  COUNTIF(mcs_level_at_12h > 0) AS any_mcs_at_12h,
  COUNTIF(invasive_ventilation_at_12h_flag = 1) AS ventilated_at_12h,
  COUNTIF(vaso_agent_count_at_12h > 0) AS any_vasoactive_agent_at_12h,

  COUNTIF(norepinephrine_active_at_12h_flag = 1) AS norepinephrine_at_12h,
  COUNTIF(epinephrine_active_at_12h_flag = 1) AS epinephrine_at_12h,
  COUNTIF(phenylephrine_active_at_12h_flag = 1) AS phenylephrine_at_12h,
  COUNTIF(vasopressin_active_at_12h_flag = 1) AS vasopressin_at_12h,
  COUNTIF(dopamine_active_at_12h_flag = 1) AS dopamine_at_12h,
  COUNTIF(dobutamine_active_at_12h_flag = 1) AS dobutamine_at_12h,
  COUNTIF(milrinone_active_at_12h_flag = 1) AS milrinone_at_12h,

  MAX(vaso_agent_count_at_12h) AS maximum_agent_count_at_12h

FROM `YOUR_PROJECT.YOUR_DATASET.cs_treatment_state_12h_v2`;
