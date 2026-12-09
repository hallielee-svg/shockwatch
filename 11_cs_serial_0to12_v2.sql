-- ============================================================================
-- REVISED serial physiologic and laboratory predictors: index through 12 hours
--
-- MAP definition: arterial MAP (220052) OR noninvasive MAP (220181)
-- Time bins: [0,3), [3,6), [6,12) hours
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_serial_0to12_v2` AS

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

bins AS (
  SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    c.index_time,
    c.landmark_time,
    1 AS bin_id,
    c.index_time AS bin_start,
    TIMESTAMP_ADD(c.index_time, INTERVAL 3 HOUR) AS bin_end
  FROM cohort AS c

  UNION ALL

  SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    c.index_time,
    c.landmark_time,
    2 AS bin_id,
    TIMESTAMP_ADD(c.index_time, INTERVAL 3 HOUR) AS bin_start,
    TIMESTAMP_ADD(c.index_time, INTERVAL 6 HOUR) AS bin_end
  FROM cohort AS c

  UNION ALL

  SELECT
    c.subject_id,
    c.hadm_id,
    c.stay_id,
    c.index_time,
    c.landmark_time,
    3 AS bin_id,
    TIMESTAMP_ADD(c.index_time, INTERVAL 6 HOUR) AS bin_start,
    TIMESTAMP_ADD(c.index_time, INTERVAL 12 HOUR) AS bin_end
  FROM cohort AS c
),

vitals_by_bin AS (
  SELECT
    b.stay_id,
    b.bin_id,

    -- Combined arterial or noninvasive MAP
    AVG(
      CASE
        WHEN ce.itemid IN (220052, 220181)
         AND ce.valuenum BETWEEN 20 AND 200
          THEN ce.valuenum
      END
    ) AS map_mean,

    MIN(
      CASE
        WHEN ce.itemid IN (220052, 220181)
         AND ce.valuenum BETWEEN 20 AND 200
          THEN ce.valuenum
      END
    ) AS map_min,

    AVG(
      CASE
        WHEN ce.itemid = 220179
         AND ce.valuenum BETWEEN 30 AND 300
          THEN ce.valuenum
      END
    ) AS sbp_mean,

    MIN(
      CASE
        WHEN ce.itemid = 220179
         AND ce.valuenum BETWEEN 30 AND 300
          THEN ce.valuenum
      END
    ) AS sbp_min,

    AVG(
      CASE
        WHEN ce.itemid = 220045
         AND ce.valuenum BETWEEN 20 AND 300
          THEN ce.valuenum
      END
    ) AS hr_mean,

    MAX(
      CASE
        WHEN ce.itemid = 220045
         AND ce.valuenum BETWEEN 20 AND 300
          THEN ce.valuenum
      END
    ) AS hr_max,

    COUNTIF(
      ce.itemid IN (220052, 220181)
      AND ce.valuenum BETWEEN 20 AND 200
    ) AS map_n,

    COUNTIF(
      ce.itemid = 220179
      AND ce.valuenum BETWEEN 30 AND 300
    ) AS sbp_n,

    COUNTIF(
      ce.itemid = 220045
      AND ce.valuenum BETWEEN 20 AND 300
    ) AS hr_n

  FROM bins AS b
  LEFT JOIN `physionet-data.mimiciv_3_1_icu.chartevents` AS ce
    ON b.stay_id = ce.stay_id
   AND ce.charttime >= b.bin_start
   AND ce.charttime < b.bin_end
   AND ce.charttime < b.landmark_time
   AND ce.itemid IN (220052, 220181, 220179, 220045)
   AND ce.valuenum IS NOT NULL

  GROUP BY
    b.stay_id,
    b.bin_id
),

labs_by_bin AS (
  SELECT
    b.stay_id,
    b.bin_id,

    AVG(
      CASE
        WHEN le.itemid = 50813
         AND le.valuenum BETWEEN 0.1 AND 30
          THEN le.valuenum
      END
    ) AS lactate_mean,

    MAX(
      CASE
        WHEN le.itemid = 50813
         AND le.valuenum BETWEEN 0.1 AND 30
          THEN le.valuenum
      END
    ) AS lactate_max,

    MIN(
      CASE
        WHEN le.itemid = 50820
         AND le.valuenum BETWEEN 6.5 AND 8.0
          THEN le.valuenum
      END
    ) AS ph_min,

    AVG(
      CASE
        WHEN le.itemid = 50820
         AND le.valuenum BETWEEN 6.5 AND 8.0
          THEN le.valuenum
      END
    ) AS ph_mean,

    AVG(
      CASE
        WHEN le.itemid = 50912
         AND le.valuenum BETWEEN 0.1 AND 20
          THEN le.valuenum
      END
    ) AS creatinine_mean,

    MAX(
      CASE
        WHEN le.itemid = 50912
         AND le.valuenum BETWEEN 0.1 AND 20
          THEN le.valuenum
      END
    ) AS creatinine_max,

    AVG(
      CASE
        WHEN le.itemid = 50885
         AND le.valuenum BETWEEN 0.0 AND 100
          THEN le.valuenum
      END
    ) AS bilirubin_total_mean,

    AVG(
      CASE
        WHEN le.itemid = 50861
         AND le.valuenum BETWEEN 0 AND 10000
          THEN le.valuenum
      END
    ) AS alt_mean,

    AVG(
      CASE
        WHEN le.itemid = 50878
         AND le.valuenum BETWEEN 0 AND 10000
          THEN le.valuenum
      END
    ) AS ast_mean,

    COUNTIF(le.itemid = 50813 AND le.valuenum BETWEEN 0.1 AND 30) AS lactate_n,
    COUNTIF(le.itemid = 50820 AND le.valuenum BETWEEN 6.5 AND 8.0) AS ph_n,
    COUNTIF(le.itemid = 50912 AND le.valuenum BETWEEN 0.1 AND 20) AS creatinine_n

  FROM bins AS b
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.labevents` AS le
    ON b.hadm_id = le.hadm_id
   AND le.charttime >= b.bin_start
   AND le.charttime < b.bin_end
   AND le.charttime < b.landmark_time
   AND le.itemid IN (50813, 50820, 50912, 50885, 50861, 50878)
   AND le.valuenum IS NOT NULL

  GROUP BY
    b.stay_id,
    b.bin_id
),

long_serial AS (
  SELECT
    b.stay_id,
    b.bin_id,

    v.map_mean,
    v.map_min,
    v.sbp_mean,
    v.sbp_min,
    v.hr_mean,
    v.hr_max,
    v.map_n,
    v.sbp_n,
    v.hr_n,

    l.lactate_mean,
    l.lactate_max,
    l.ph_min,
    l.ph_mean,
    l.creatinine_mean,
    l.creatinine_max,
    l.bilirubin_total_mean,
    l.alt_mean,
    l.ast_mean,
    l.lactate_n,
    l.ph_n,
    l.creatinine_n

  FROM bins AS b
  LEFT JOIN vitals_by_bin AS v
    ON b.stay_id = v.stay_id
   AND b.bin_id = v.bin_id
  LEFT JOIN labs_by_bin AS l
    ON b.stay_id = l.stay_id
   AND b.bin_id = l.bin_id
)

SELECT
  stay_id,

  -- 0–3 hours
  MAX(IF(bin_id = 1, map_mean, NULL)) AS map_mean_0to3h,
  MAX(IF(bin_id = 1, map_min, NULL)) AS map_min_0to3h,
  MAX(IF(bin_id = 1, sbp_mean, NULL)) AS sbp_mean_0to3h,
  MAX(IF(bin_id = 1, sbp_min, NULL)) AS sbp_min_0to3h,
  MAX(IF(bin_id = 1, hr_mean, NULL)) AS hr_mean_0to3h,
  MAX(IF(bin_id = 1, hr_max, NULL)) AS hr_max_0to3h,
  MAX(IF(bin_id = 1, lactate_mean, NULL)) AS lactate_mean_0to3h,
  MAX(IF(bin_id = 1, lactate_max, NULL)) AS lactate_max_0to3h,
  MAX(IF(bin_id = 1, ph_min, NULL)) AS ph_min_0to3h,
  MAX(IF(bin_id = 1, ph_mean, NULL)) AS ph_mean_0to3h,
  MAX(IF(bin_id = 1, creatinine_mean, NULL)) AS creatinine_mean_0to3h,
  MAX(IF(bin_id = 1, creatinine_max, NULL)) AS creatinine_max_0to3h,
  MAX(IF(bin_id = 1, bilirubin_total_mean, NULL)) AS bilirubin_total_mean_0to3h,
  MAX(IF(bin_id = 1, alt_mean, NULL)) AS alt_mean_0to3h,
  MAX(IF(bin_id = 1, ast_mean, NULL)) AS ast_mean_0to3h,

  -- 3–6 hours
  MAX(IF(bin_id = 2, map_mean, NULL)) AS map_mean_3to6h,
  MAX(IF(bin_id = 2, map_min, NULL)) AS map_min_3to6h,
  MAX(IF(bin_id = 2, sbp_mean, NULL)) AS sbp_mean_3to6h,
  MAX(IF(bin_id = 2, sbp_min, NULL)) AS sbp_min_3to6h,
  MAX(IF(bin_id = 2, hr_mean, NULL)) AS hr_mean_3to6h,
  MAX(IF(bin_id = 2, hr_max, NULL)) AS hr_max_3to6h,
  MAX(IF(bin_id = 2, lactate_mean, NULL)) AS lactate_mean_3to6h,
  MAX(IF(bin_id = 2, lactate_max, NULL)) AS lactate_max_3to6h,
  MAX(IF(bin_id = 2, ph_min, NULL)) AS ph_min_3to6h,
  MAX(IF(bin_id = 2, ph_mean, NULL)) AS ph_mean_3to6h,
  MAX(IF(bin_id = 2, creatinine_mean, NULL)) AS creatinine_mean_3to6h,
  MAX(IF(bin_id = 2, creatinine_max, NULL)) AS creatinine_max_3to6h,
  MAX(IF(bin_id = 2, bilirubin_total_mean, NULL)) AS bilirubin_total_mean_3to6h,
  MAX(IF(bin_id = 2, alt_mean, NULL)) AS alt_mean_3to6h,
  MAX(IF(bin_id = 2, ast_mean, NULL)) AS ast_mean_3to6h,

  -- 6–12 hours
  MAX(IF(bin_id = 3, map_mean, NULL)) AS map_mean_6to12h,
  MAX(IF(bin_id = 3, map_min, NULL)) AS map_min_6to12h,
  MAX(IF(bin_id = 3, sbp_mean, NULL)) AS sbp_mean_6to12h,
  MAX(IF(bin_id = 3, sbp_min, NULL)) AS sbp_min_6to12h,
  MAX(IF(bin_id = 3, hr_mean, NULL)) AS hr_mean_6to12h,
  MAX(IF(bin_id = 3, hr_max, NULL)) AS hr_max_6to12h,
  MAX(IF(bin_id = 3, lactate_mean, NULL)) AS lactate_mean_6to12h,
  MAX(IF(bin_id = 3, lactate_max, NULL)) AS lactate_max_6to12h,
  MAX(IF(bin_id = 3, ph_min, NULL)) AS ph_min_6to12h,
  MAX(IF(bin_id = 3, ph_mean, NULL)) AS ph_mean_6to12h,
  MAX(IF(bin_id = 3, creatinine_mean, NULL)) AS creatinine_mean_6to12h,
  MAX(IF(bin_id = 3, creatinine_max, NULL)) AS creatinine_max_6to12h,
  MAX(IF(bin_id = 3, bilirubin_total_mean, NULL)) AS bilirubin_total_mean_6to12h,
  MAX(IF(bin_id = 3, alt_mean, NULL)) AS alt_mean_6to12h,
  MAX(IF(bin_id = 3, ast_mean, NULL)) AS ast_mean_6to12h,

  -- Measurement counts: retain for missingness analysis
  MAX(IF(bin_id = 1, map_n, NULL)) AS map_n_0to3h,
  MAX(IF(bin_id = 2, map_n, NULL)) AS map_n_3to6h,
  MAX(IF(bin_id = 3, map_n, NULL)) AS map_n_6to12h,

  MAX(IF(bin_id = 1, lactate_n, NULL)) AS lactate_n_0to3h,
  MAX(IF(bin_id = 2, lactate_n, NULL)) AS lactate_n_3to6h,
  MAX(IF(bin_id = 3, lactate_n, NULL)) AS lactate_n_6to12h,

  MAX(IF(bin_id = 1, creatinine_n, NULL)) AS creatinine_n_0to3h,
  MAX(IF(bin_id = 2, creatinine_n, NULL)) AS creatinine_n_3to6h

FROM long_serial
GROUP BY stay_id;

-- ---- QC / exploratory queries ----
Rerun QC

SELECT
  COUNT(*) AS total_stays,

  COUNTIF(map_mean_0to3h IS NOT NULL) AS map_available_0to3h,
  COUNTIF(map_mean_3to6h IS NOT NULL) AS map_available_3to6h,
  COUNTIF(map_mean_6to12h IS NOT NULL) AS map_available_6to12h,

  COUNTIF(hr_mean_0to3h IS NOT NULL) AS hr_available_0to3h,
  COUNTIF(hr_mean_3to6h IS NOT NULL) AS hr_available_3to6h,
  COUNTIF(hr_mean_6to12h IS NOT NULL) AS hr_available_6to12h,

  COUNTIF(lactate_mean_0to3h IS NOT NULL) AS lactate_available_0to3h,
  COUNTIF(lactate_mean_3to6h IS NOT NULL) AS lactate_available_3to6h,
  COUNTIF(lactate_mean_6to12h IS NOT NULL) AS lactate_available_6to12h

FROM `YOUR_PROJECT.YOUR_DATASET.cs_serial_0to12_v2`;
