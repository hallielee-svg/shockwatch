-- ============================================================================
-- Lean trajectory features from the prediction-safe serial table
--
-- Latest level: 6–12 hour bin
-- Change: (6–12 h) minus (3–6 h)
--
-- Positive delta means an increase over time.
-- Negative MAP delta means a fall in MAP.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_trajectory_features_12h_v2` AS

SELECT
  stay_id,

  -- -------------------------------------------------------------------------
  -- Latest available pre-landmark physiologic/laboratory level: 6–12 hours
  -- -------------------------------------------------------------------------
  map_mean_6to12h AS map_6to12h,
  hr_mean_6to12h AS heart_rate_6to12h,
  lactate_mean_6to12h AS lactate_6to12h,
  creatinine_mean_6to12h AS creatinine_6to12h,
  ph_mean_6to12h AS ph_6to12h,

  bilirubin_total_mean_6to12h AS bilirubin_total_6to12h,
  alt_mean_6to12h AS alt_6to12h,
  ast_mean_6to12h AS ast_6to12h,

  -- -------------------------------------------------------------------------
  -- Changes from 3–6h to 6–12h
  -- Positive lactate/creatinine delta = worsening physiologic trajectory.
  -- Negative MAP delta = worsening hemodynamic trajectory.
  -- -------------------------------------------------------------------------
  map_mean_6to12h - map_mean_3to6h AS delta_map_3to6_to_6to12h,
  hr_mean_6to12h - hr_mean_3to6h AS delta_heart_rate_3to6_to_6to12h,
  lactate_mean_6to12h - lactate_mean_3to6h AS delta_lactate_3to6_to_6to12h,
  creatinine_mean_6to12h - creatinine_mean_3to6h
    AS delta_creatinine_3to6_to_6to12h,

  -- -------------------------------------------------------------------------
  -- Measurement availability flags: 1 = no valid value in 6–12h.
  -- These are model predictors because monitoring/testing can reflect acuity.
  -- -------------------------------------------------------------------------
  CASE WHEN map_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS map_missing_6to12h_flag,

  CASE WHEN hr_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS heart_rate_missing_6to12h_flag,

  CASE WHEN lactate_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS lactate_missing_6to12h_flag,

  CASE WHEN creatinine_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS creatinine_missing_6to12h_flag,

  CASE WHEN ph_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS ph_missing_6to12h_flag,

  CASE WHEN bilirubin_total_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS bilirubin_missing_6to12h_flag,

  CASE WHEN alt_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS alt_missing_6to12h_flag,

  CASE WHEN ast_mean_6to12h IS NULL THEN 1 ELSE 0 END
    AS ast_missing_6to12h_flag,

  -- -------------------------------------------------------------------------
  -- Trajectory availability flags: 1 = delta cannot be calculated.
  -- Keep these for descriptive missingness analysis. Do not necessarily place
  -- every one into the primary model, which could create too many parameters.
  -- -------------------------------------------------------------------------
  CASE
    WHEN map_mean_3to6h IS NULL OR map_mean_6to12h IS NULL THEN 1
    ELSE 0
  END AS delta_map_missing_flag,

  CASE
    WHEN lactate_mean_3to6h IS NULL OR lactate_mean_6to12h IS NULL THEN 1
    ELSE 0
  END AS delta_lactate_missing_flag,

  CASE
    WHEN creatinine_mean_3to6h IS NULL OR creatinine_mean_6to12h IS NULL THEN 1
    ELSE 0
  END AS delta_creatinine_missing_flag

FROM `YOUR_PROJECT.YOUR_DATASET.cs_serial_0to12_v2`;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,
  COUNT(DISTINCT stay_id) AS unique_stays,

  COUNTIF(map_6to12h IS NOT NULL) AS map_available_6to12h,
  COUNTIF(heart_rate_6to12h IS NOT NULL) AS heart_rate_available_6to12h,
  COUNTIF(lactate_6to12h IS NOT NULL) AS lactate_available_6to12h,
  COUNTIF(creatinine_6to12h IS NOT NULL) AS creatinine_available_6to12h,
  COUNTIF(ph_6to12h IS NOT NULL) AS ph_available_6to12h,

  COUNTIF(delta_map_3to6_to_6to12h IS NOT NULL) AS delta_map_available,
  COUNTIF(delta_lactate_3to6_to_6to12h IS NOT NULL) AS delta_lactate_available,
  COUNTIF(delta_creatinine_3to6_to_6to12h IS NOT NULL)
    AS delta_creatinine_available,

  COUNTIF(lactate_missing_6to12h_flag = 1) AS lactate_missing_6to12h,
  COUNTIF(delta_lactate_missing_flag = 1) AS delta_lactate_missing

FROM `YOUR_PROJECT.YOUR_DATASET.cs_trajectory_features_12h_v2`;
