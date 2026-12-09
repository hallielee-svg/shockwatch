-- ============================================================================
-- Final model-ready table:
-- Predict deterioration from >12 to 24 hours using information available
-- through the 12-hour landmark only.
--
-- One row per landmark-eligible ICU stay.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_modeling_landmark12_v2` AS

SELECT
  -- -------------------------------------------------------------------------
  -- Identifiers and timing (retain for QC / split management; DO NOT model)
  -- -------------------------------------------------------------------------
  c.subject_id,
  c.hadm_id,
  c.stay_id,

  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  -- -------------------------------------------------------------------------
  -- Baseline demographics and diagnosis-coded comorbidities
  -- -------------------------------------------------------------------------
  b.age,

  b.heart_failure_cardiomyopathy_flag,
  b.ischemic_heart_disease_flag,
  b.diabetes_flag,
  b.chronic_kidney_disease_flag,
  b.copd_flag,
  b.hypertension_flag,
  b.atrial_fibrillation_flutter_flag,

  -- -------------------------------------------------------------------------
  -- Support state at the 12-hour landmark
  -- -------------------------------------------------------------------------
  t.mcs_level_at_12h,
  t.invasive_ventilation_at_12h_flag,
  t.vaso_agent_count_at_12h,

  t.norepinephrine_active_at_12h_flag,
  t.norepinephrine_rate_at_12h,

  t.epinephrine_active_at_12h_flag,
  t.epinephrine_rate_at_12h,

  t.phenylephrine_active_at_12h_flag,
  t.phenylephrine_rate_at_12h,

  t.vasopressin_active_at_12h_flag,
  t.vasopressin_rate_at_12h,

  t.dopamine_active_at_12h_flag,
  t.dopamine_rate_at_12h,

  t.dobutamine_active_at_12h_flag,
  t.dobutamine_rate_at_12h,

  t.milrinone_active_at_12h_flag,
  t.milrinone_rate_at_12h,

  -- -------------------------------------------------------------------------
  -- Latest pre-landmark 6–12 h physiology and organ function
  -- -------------------------------------------------------------------------
  tr.map_6to12h,
  tr.heart_rate_6to12h,
  tr.lactate_6to12h,
  tr.creatinine_6to12h,
  tr.ph_6to12h,

  tr.bilirubin_total_6to12h,
  tr.alt_6to12h,
  tr.ast_6to12h,

  -- -------------------------------------------------------------------------
  -- Limited pre-landmark trajectories
  -- -------------------------------------------------------------------------
  tr.delta_map_3to6_to_6to12h,
  tr.delta_heart_rate_3to6_to_6to12h,
  tr.delta_lactate_3to6_to_6to12h,
  tr.delta_creatinine_3to6_to_6to12h,

  -- -------------------------------------------------------------------------
  -- Missingness predictors
  -- -------------------------------------------------------------------------
  tr.map_missing_6to12h_flag,
  tr.heart_rate_missing_6to12h_flag,
  tr.lactate_missing_6to12h_flag,
  tr.creatinine_missing_6to12h_flag,
  tr.ph_missing_6to12h_flag,

  tr.bilirubin_missing_6to12h_flag,
  tr.alt_missing_6to12h_flag,
  tr.ast_missing_6to12h_flag,

  -- -------------------------------------------------------------------------
  -- Outcomes: retain component flags for descriptive / sensitivity analyses.
  -- The primary label for Python is composite_deterioration_12to24_flag.
  -- -------------------------------------------------------------------------
  o.vasoactive_escalation_12to24_flag,
  o.mcs_escalation_12to24_flag,
  o.new_invasive_ventilation_12to24_flag,
  o.cardiac_arrest_12to24_flag,
  o.death_12to24_flag,

  o.composite_deterioration_12to24_flag,
  o.hard_composite_deterioration_12to24_flag,

  -- Keep only for outcome QA / time-to-event description; DO NOT model.
  o.first_deterioration_time,
  o.first_deterioration_type

FROM `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS c
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_baseline_comorbidity_v2` AS b
  ON c.stay_id = b.stay_id
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_treatment_state_12h_v2` AS t
  ON c.stay_id = t.stay_id
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_trajectory_features_12h_v2` AS tr
  ON c.stay_id = tr.stay_id
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2` AS o
  ON c.stay_id = o.stay_id;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_rows,
  COUNT(DISTINCT stay_id) AS unique_stays,
  COUNT(DISTINCT hadm_id) AS unique_admissions,
  COUNT(DISTINCT subject_id) AS unique_patients,

  COUNTIF(composite_deterioration_12to24_flag = 1)
    AS primary_composite_events,

  COUNTIF(hard_composite_deterioration_12to24_flag = 1)
    AS hard_composite_events,

  COUNTIF(
    composite_deterioration_12to24_flag = 1
    AND first_deterioration_time IS NULL
  ) AS positive_outcome_missing_event_time,

  COUNTIF(
    composite_deterioration_12to24_flag = 0
    AND first_deterioration_time IS NOT NULL
  ) AS negative_outcome_with_event_time,

  COUNTIF(
    first_deterioration_time IS NOT NULL
    AND first_deterioration_time <= landmark_time
  ) AS event_at_or_before_landmark,

  COUNTIF(
    first_deterioration_time IS NOT NULL
    AND first_deterioration_time > horizon_end_time
  ) AS event_after_horizon,

  COUNTIF(age IS NULL) AS missing_age,
  COUNTIF(mcs_level_at_12h IS NULL) AS missing_mcs_level,
  COUNTIF(invasive_ventilation_at_12h_flag IS NULL) AS missing_ventilation_flag,
  COUNTIF(vaso_agent_count_at_12h IS NULL) AS missing_vaso_agent_count

FROM `YOUR_PROJECT.YOUR_DATASET.cs_modeling_landmark12_v2`;

-- ---- QC / exploratory queries ----

