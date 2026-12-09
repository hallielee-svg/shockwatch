-- ShockWatch Batch 1, Part C: lactate-history and lab-ordering features, ICU admission to the 12-h landmark.
-- Dialect: BigQuery Standard SQL (MIMIC-IV on PhysioNet/BigQuery). If you run PostgreSQL, change the
-- TIMESTAMP_DIFF(...) calls to EXTRACT(EPOCH FROM (a - b)) / 3600.0 and ARRAY_AGG(...)[OFFSET(0)] to a
-- window function or DISTINCT ON.
--
-- BEFORE RUNNING, make these three things match your existing cohort SQL exactly:
--   1. COHORT TABLE  : the table that holds one row per kept stay (stay_id, subject_id, ICU intime).
--                      Use the final 2,912-patient table, not the 3,106 screened.
--   2. LACTATE ITEMIDS: copy the itemids and any value cleaning (range limits, unit handling) from the SQL that
--                      built lactate_6to12h. The ids below are the usual MIMIC-IV labevents lactate ids and are
--                      a default only. If yours differ, the new features will not agree with lactate_6to12h.
--   3. LANDMARK      : 12 hours after ICU intime (same as before).
-- Everything is restricted to charttime <= landmark, so nothing after 12 h leaks into the features.

WITH cohort AS (
  SELECT stay_id, subject_id, intime,
         TIMESTAMP_ADD(intime, INTERVAL 12 HOUR) AS landmark
  FROM `YOUR_PROJECT.YOUR_DATASET.shockwatch_cohort`          -- <-- EDIT
),

lab AS (
  SELECT c.stay_id,
         le.itemid,
         le.valuenum,
         TIMESTAMP_DIFF(le.charttime, c.intime, MINUTE) / 60.0 AS hr_since_admit
  FROM cohort c
  JOIN `physionet-data.mimiciv_3_1_hosp.labevents` le           -- <-- EDIT if your dataset path differs
    ON le.subject_id = c.subject_id
   AND le.charttime >= c.intime
   AND le.charttime <= c.landmark
  WHERE le.valuenum IS NOT NULL
    AND le.itemid IN (50813, 52442, 53154,                      -- lactate  (<-- EDIT to match your SQL)
                      50912,                                     -- creatinine
                      50820)                                     -- pH
),

lactate AS (
  SELECT stay_id, hr_since_admit, valuenum
  FROM lab
  WHERE itemid IN (50813, 52442, 53154)                          -- <-- same list as above
    AND valuenum > 0 AND valuenum <= 30                          -- <-- EDIT: use YOUR plausibility limits
)

SELECT
  c.stay_id,
  COUNT(l.valuenum)                                                           AS n_lactate_0to12h,
  COUNTIF(l.hr_since_admit < 6)                                               AS n_lactate_0to6h,
  ARRAY_AGG(l.valuenum        ORDER BY l.hr_since_admit ASC  LIMIT 1)[SAFE_OFFSET(0)] AS first_lactate,
  ARRAY_AGG(l.hr_since_admit  ORDER BY l.hr_since_admit ASC  LIMIT 1)[SAFE_OFFSET(0)] AS first_lactate_hr,
  ARRAY_AGG(l.valuenum        ORDER BY l.hr_since_admit DESC LIMIT 1)[SAFE_OFFSET(0)] AS last_lactate,
  ARRAY_AGG(l.hr_since_admit  ORDER BY l.hr_since_admit DESC LIMIT 1)[SAFE_OFFSET(0)] AS last_lactate_hr,
  MAX(l.valuenum)                                                             AS max_lactate,
  (SELECT COUNT(DISTINCT CONCAT(CAST(x.stay_id AS STRING), '_', CAST(x.hr_since_admit AS STRING)))
     FROM lab x WHERE x.stay_id = c.stay_id AND x.itemid = 50912)             AS n_creatinine_0to12h,
  (SELECT COUNT(DISTINCT CONCAT(CAST(x.stay_id AS STRING), '_', CAST(x.hr_since_admit AS STRING)))
     FROM lab x WHERE x.stay_id = c.stay_id AND x.itemid = 50820)             AS n_ph_0to12h
FROM cohort c
LEFT JOIN lactate l ON l.stay_id = c.stay_id
GROUP BY c.stay_id;

-- Export the result as lactate_features_0to12h.csv (one row per stay_id, 2,912 rows) and put it next to the
-- cohort CSV. Patients with no lactate get n_lactate_0to12h = 0 and NULL for the other lactate columns; that is
-- intended (the Python script handles it).
-- Sanity checks before analysis:
--   * 2,912 rows, one per stay_id
--   * share with n_lactate_0to12h = 0 should be at or below the 37.7% missing in 6-12 h (it is a longer window)
--   * for patients with a 6-12 h lactate, last_lactate should be close to lactate_6to12h
--   * last_lactate_hr must never exceed 12
