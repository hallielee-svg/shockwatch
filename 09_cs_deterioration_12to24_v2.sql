-- ============================================================================
-- Primary composite deterioration outcome: >12 through 24 hours
--
-- Components:
-- 1. Vasoactive escalation
-- 2. MCS escalation
-- 3. New invasive mechanical ventilation
-- 4. Cardiac arrest
-- 5. Death
--
-- "Hard-event" sensitivity composite excludes vasoactive escalation.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2` AS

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

component_events AS (

  -- -------------------------------------------------------------------------
  -- Vasoactive escalation
  -- -------------------------------------------------------------------------
  SELECT
    stay_id,
    first_vaso_escalation_time AS event_time,
    'vasoactive_escalation' AS event_type,
    1 AS event_priority
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_vaso_status_12to24_v2`
  WHERE vaso_escalation_12to24_flag = 1

  UNION ALL

  -- -------------------------------------------------------------------------
  -- MCS escalation
  -- -------------------------------------------------------------------------
  SELECT
    stay_id,
    first_mcs_escalation_time AS event_time,
    'mcs_escalation' AS event_type,
    2 AS event_priority
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_mcs_status_12to24_v2`
  WHERE mcs_escalation_12to24_flag = 1

  UNION ALL

  -- -------------------------------------------------------------------------
  -- New invasive mechanical ventilation
  -- -------------------------------------------------------------------------
  SELECT
    stay_id,
    first_new_invasive_ventilation_time AS event_time,
    'new_invasive_ventilation' AS event_type,
    3 AS event_priority
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_ventilation_status_12to24_v2`
  WHERE new_invasive_ventilation_12to24_flag = 1

  UNION ALL

  -- -------------------------------------------------------------------------
  -- Cardiac arrest
  -- -------------------------------------------------------------------------
  SELECT
    stay_id,
    first_cardiac_arrest_time AS event_time,
    'cardiac_arrest' AS event_type,
    4 AS event_priority
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_cardiac_arrest_12to24_v2`
  WHERE cardiac_arrest_12to24_flag = 1

  UNION ALL

  -- -------------------------------------------------------------------------
  -- Death
  -- -------------------------------------------------------------------------
  SELECT
    stay_id,
    death_12to24_time AS event_time,
    'death' AS event_type,
    5 AS event_priority
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_death_12to24_v2`
  WHERE death_12to24_flag = 1
),

-- Select the earliest event. If two components share an identical timestamp,
-- event_priority gives a reproducible tie-breaker.
first_component_event AS (
  SELECT
    stay_id,
    ARRAY_AGG(
      STRUCT(
        event_time,
        event_type,
        event_priority
      )
      ORDER BY event_time, event_priority
      LIMIT 1
    )[OFFSET(0)] AS first_event
  FROM component_events
  WHERE event_time IS NOT NULL
  GROUP BY stay_id
)

SELECT
  c.subject_id,
  c.hadm_id,
  c.stay_id,

  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  -- Individual components
  COALESCE(v.vaso_escalation_12to24_flag, 0)
    AS vasoactive_escalation_12to24_flag,

  COALESCE(m.mcs_escalation_12to24_flag, 0)
    AS mcs_escalation_12to24_flag,

  COALESCE(vent.new_invasive_ventilation_12to24_flag, 0)
    AS new_invasive_ventilation_12to24_flag,

  COALESCE(a.cardiac_arrest_12to24_flag, 0)
    AS cardiac_arrest_12to24_flag,

  COALESCE(d.death_12to24_flag, 0)
    AS death_12to24_flag,

  -- Broad composite (SECONDARY in the manuscript): all five components, including vasoactive escalation.
  CASE
    WHEN COALESCE(v.vaso_escalation_12to24_flag, 0) = 1
      OR COALESCE(m.mcs_escalation_12to24_flag, 0) = 1
      OR COALESCE(vent.new_invasive_ventilation_12to24_flag, 0) = 1
      OR COALESCE(a.cardiac_arrest_12to24_flag, 0) = 1
      OR COALESCE(d.death_12to24_flag, 0) = 1
      THEN 1
    ELSE 0
  END AS composite_deterioration_12to24_flag,

  -- Hard-event composite (PRIMARY in the manuscript): excludes clinician-mediated vasoactive escalation.
  CASE
    WHEN COALESCE(m.mcs_escalation_12to24_flag, 0) = 1
      OR COALESCE(vent.new_invasive_ventilation_12to24_flag, 0) = 1
      OR COALESCE(a.cardiac_arrest_12to24_flag, 0) = 1
      OR COALESCE(d.death_12to24_flag, 0) = 1
      THEN 1
    ELSE 0
  END AS hard_composite_deterioration_12to24_flag,

  f.first_event.event_time AS first_deterioration_time,
  f.first_event.event_type AS first_deterioration_type

FROM cohort AS c
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_vaso_status_12to24_v2` AS v
  ON c.stay_id = v.stay_id
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_mcs_status_12to24_v2` AS m
  ON c.stay_id = m.stay_id
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_ventilation_status_12to24_v2` AS vent
  ON c.stay_id = vent.stay_id
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_cardiac_arrest_12to24_v2` AS a
  ON c.stay_id = a.stay_id
LEFT JOIN `YOUR_PROJECT.YOUR_DATASET.cs_death_12to24_v2` AS d
  ON c.stay_id = d.stay_id
LEFT JOIN first_component_event AS f
  ON c.stay_id = f.stay_id;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,

  COUNTIF(vasoactive_escalation_12to24_flag = 1)
    AS vasoactive_escalation_events,

  COUNTIF(mcs_escalation_12to24_flag = 1)
    AS mcs_escalation_events,

  COUNTIF(new_invasive_ventilation_12to24_flag = 1)
    AS new_invasive_ventilation_events,

  COUNTIF(cardiac_arrest_12to24_flag = 1)
    AS cardiac_arrest_events,

  COUNTIF(death_12to24_flag = 1)
    AS death_events,

  COUNTIF(composite_deterioration_12to24_flag = 1)
    AS primary_composite_events,

  COUNTIF(hard_composite_deterioration_12to24_flag = 1)
    AS hard_composite_events,

  COUNTIF(
    composite_deterioration_12to24_flag = 1
    AND first_deterioration_time IS NULL
  ) AS composite_missing_first_time,

  COUNTIF(
    composite_deterioration_12to24_flag = 0
    AND first_deterioration_time IS NOT NULL
  ) AS non_event_with_first_time,

  COUNTIF(
    first_deterioration_time IS NOT NULL
    AND first_deterioration_time <= landmark_time
  ) AS event_at_or_before_landmark,

  COUNTIF(
    first_deterioration_time IS NOT NULL
    AND first_deterioration_time > horizon_end_time
  ) AS event_after_horizon

FROM `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2`;

-- ---- QC / exploratory queries ----
WITH source_counts AS (

  SELECT
    'vasoactive_escalation' AS component,
    COUNTIF(vaso_escalation_12to24_flag = 1) AS source_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_vaso_status_12to24_v2`

  UNION ALL

  SELECT
    'mcs_escalation' AS component,
    COUNTIF(mcs_escalation_12to24_flag = 1) AS source_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_mcs_status_12to24_v2`

  UNION ALL

  SELECT
    'new_invasive_ventilation' AS component,
    COUNTIF(new_invasive_ventilation_12to24_flag = 1) AS source_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_ventilation_status_12to24_v2`

  UNION ALL

  SELECT
    'cardiac_arrest' AS component,
    COUNTIF(cardiac_arrest_12to24_flag = 1) AS source_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_cardiac_arrest_12to24_v2`

  UNION ALL

  SELECT
    'death' AS component,
    COUNTIF(death_12to24_flag = 1) AS source_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_death_12to24_v2`
),

composite_counts AS (

  SELECT
    'vasoactive_escalation' AS component,
    COUNTIF(vasoactive_escalation_12to24_flag = 1) AS composite_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2`

  UNION ALL

  SELECT
    'mcs_escalation' AS component,
    COUNTIF(mcs_escalation_12to24_flag = 1) AS composite_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2`

  UNION ALL

  SELECT
    'new_invasive_ventilation' AS component,
    COUNTIF(new_invasive_ventilation_12to24_flag = 1) AS composite_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2`

  UNION ALL

  SELECT
    'cardiac_arrest' AS component,
    COUNTIF(cardiac_arrest_12to24_flag = 1) AS composite_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2`

  UNION ALL

  SELECT
    'death' AS component,
    COUNTIF(death_12to24_flag = 1) AS composite_event_count
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2`
)

SELECT
  s.component,
  s.source_event_count,
  c.composite_event_count,
  s.source_event_count - c.composite_event_count AS difference
FROM source_counts AS s
INNER JOIN composite_counts AS c
  USING (component)
ORDER BY component;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,

  COUNTIF(composite_deterioration_12to24_flag = 1)
    AS primary_events,

  ROUND(
    100.0 * COUNTIF(composite_deterioration_12to24_flag = 1) / COUNT(*),
    1
  ) AS primary_event_rate_percent,

  COUNTIF(hard_composite_deterioration_12to24_flag = 1)
    AS hard_events,

  ROUND(
    100.0 * COUNTIF(hard_composite_deterioration_12to24_flag = 1) / COUNT(*),
    1
  ) AS hard_event_rate_percent

FROM `YOUR_PROJECT.YOUR_DATASET.cs_deterioration_12to24_v2`;
