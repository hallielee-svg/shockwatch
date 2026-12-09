SELECT
  vaso_agent,
  expected_rate_unit,

  COUNT(*) AS infusion_intervals,
  COUNT(DISTINCT stay_id) AS unique_stays,

  COUNTIF(active_at_landmark_flag = 1) AS intervals_active_at_12h,
  COUNTIF(overlaps_12to24h_flag = 1) AS intervals_overlapping_12to24h,

  COUNTIF(interval_duration_minutes < 30) AS intervals_shorter_than_30_min,
  COUNTIF(interval_duration_minutes <= 0) AS invalid_duration_intervals,

  MIN(infusion_rate) AS min_rate,
  APPROX_QUANTILES(infusion_rate, 100)[OFFSET(50)] AS median_rate,
  APPROX_QUANTILES(infusion_rate, 100)[OFFSET(95)] AS p95_rate,
  MAX(infusion_rate) AS max_rate

FROM `YOUR_PROJECT.YOUR_DATASET.cs_vaso_intervals_v2`

GROUP BY
  vaso_agent,
  expected_rate_unit

ORDER BY
  vaso_agent;

–-- ============================================================================
-- Vasoactive status and escalation, landmark 12h -> horizon 24h
--
-- Primary escalation definition:
--   A) New agent after landmark, not active at landmark, sustained >=30 min
--   B) For an agent active at landmark: >=50% rate increase relative to its
--      landmark rate, sustained >=30 continuous minutes.
--
-- Angiotensin II is excluded from the primary escalation algorithm because
-- only one patient received it in the cohort. It remains in cs_vaso_intervals_v2
-- for descriptive reporting.
--
-- IMPORTANT:
-- Rate comparison is within-agent only. No cross-agent rate comparison occurs.
-- ============================================================================

CREATE OR REPLACE TABLE `YOUR_PROJECT.YOUR_DATASET.cs_vaso_status_12to24_v2` AS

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
-- Primary-analysis medication intervals
-- ---------------------------------------------------------------------------
vaso AS (
  SELECT
    *
  FROM `YOUR_PROJECT.YOUR_DATASET.cs_vaso_intervals_v2`
  WHERE vaso_agent IN (
    'Norepinephrine',
    'Epinephrine',
    'Phenylephrine',
    'Vasopressin',
    'Dopamine',
    'Dobutamine',
    'Milrinone'
  )
),

-- ---------------------------------------------------------------------------
-- Agent-specific rate actively running at exactly the 12-hour landmark.
-- If overlapping rate-change intervals somehow occur, use the most recently
-- started active interval as the best representation of current dose.
-- ---------------------------------------------------------------------------
landmark_agent_rate AS (
  SELECT
    stay_id,
    vaso_agent,
    infusion_rate AS landmark_rate,
    expected_rate_unit AS landmark_rate_unit,
    infusion_starttime AS landmark_rate_interval_start,
    infusion_endtime AS landmark_rate_interval_end
  FROM vaso
  WHERE active_at_landmark_flag = 1
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY stay_id, vaso_agent
    ORDER BY infusion_starttime DESC, infusion_endtime DESC
  ) = 1
),

-- ---------------------------------------------------------------------------
-- Number of unique active agents at 12 hours.
-- ---------------------------------------------------------------------------
landmark_summary AS (
  SELECT
    c.stay_id,
    COUNT(DISTINCT l.vaso_agent) AS vaso_agent_count_at_12h
  FROM cohort AS c
  LEFT JOIN landmark_agent_rate AS l
    ON c.stay_id = l.stay_id
  GROUP BY c.stay_id
),

-- ---------------------------------------------------------------------------
-- New-agent initiation:
-- medication interval begins strictly after 12h and is not one of the agents
-- running at the landmark. Require >=30 min of overlap in the 12–24h window.
-- ---------------------------------------------------------------------------
new_agent_candidates AS (
  SELECT
    c.stay_id,
    v.vaso_agent,

    GREATEST(v.infusion_starttime, c.landmark_time) AS escalation_starttime,

    LEAST(v.infusion_endtime, c.horizon_end_time) AS escalation_endtime,

    v.infusion_rate AS escalation_rate,
    v.expected_rate_unit AS escalation_rate_unit

  FROM cohort AS c
  INNER JOIN vaso AS v
    ON c.stay_id = v.stay_id
  LEFT JOIN landmark_agent_rate AS l
    ON c.stay_id = l.stay_id
   AND v.vaso_agent = l.vaso_agent

  WHERE v.infusion_starttime > c.landmark_time
    AND v.infusion_starttime <= c.horizon_end_time
    AND l.vaso_agent IS NULL
),

new_agent_events AS (
  SELECT
    stay_id,
    vaso_agent,
    MIN(escalation_starttime) AS event_time,
    'new_agent' AS escalation_type
  FROM new_agent_candidates
  WHERE TIMESTAMP_DIFF(escalation_endtime, escalation_starttime, MINUTE) >= 30
  GROUP BY
    stay_id,
    vaso_agent
),

-- ---------------------------------------------------------------------------
-- High-rate candidates:
-- only agents active at landmark are eligible. A high-rate interval must begin
-- after landmark and be >=150% of the landmark rate.
-- ---------------------------------------------------------------------------
high_rate_candidates AS (
  SELECT
    c.stay_id,
    v.vaso_agent,

    GREATEST(v.infusion_starttime, c.landmark_time) AS high_rate_starttime,

    LEAST(v.infusion_endtime, c.horizon_end_time) AS high_rate_endtime,

    v.infusion_rate AS high_rate,
    l.landmark_rate,
    l.landmark_rate_unit

  FROM cohort AS c
  INNER JOIN landmark_agent_rate AS l
    ON c.stay_id = l.stay_id
  INNER JOIN vaso AS v
    ON c.stay_id = v.stay_id
   AND l.vaso_agent = v.vaso_agent

  WHERE v.infusion_endtime > c.landmark_time
    AND v.infusion_starttime <= c.horizon_end_time

    -- Do not label the landmark interval itself as an escalation.
    AND v.infusion_starttime > c.landmark_time

    -- Within-agent >=50% dose increase.
    AND v.infusion_rate >= 1.50 * l.landmark_rate
),

-- ---------------------------------------------------------------------------
-- Require a single high-rate interval lasting >=30 minutes in the future
-- window. This is conservative and avoids calling transient titrations events.
--
-- A later sensitivity analysis can use episode-building to join contiguous
-- high-rate intervals; this primary specification is intentionally simple.
-- ---------------------------------------------------------------------------
high_rate_events AS (
  SELECT
    stay_id,
    vaso_agent,
    MIN(high_rate_starttime) AS event_time,
    'rate_increase_50pct_30min' AS escalation_type
  FROM high_rate_candidates
  WHERE TIMESTAMP_DIFF(high_rate_endtime, high_rate_starttime, MINUTE) >= 30
  GROUP BY
    stay_id,
    vaso_agent
),

all_vaso_events AS (
  SELECT * FROM new_agent_events
  UNION ALL
  SELECT * FROM high_rate_events
),

first_vaso_event AS (
  SELECT
    stay_id,
    ARRAY_AGG(
      STRUCT(
        event_time,
        vaso_agent,
        escalation_type
      )
      ORDER BY event_time, vaso_agent, escalation_type
      LIMIT 1
    )[OFFSET(0)] AS first_event
  FROM all_vaso_events
  GROUP BY stay_id
),

-- ---------------------------------------------------------------------------
-- Highest observed number of concurrent agents in 12–24h.
-- This is an explanatory variable / audit field, not the primary rule.
-- It is calculated at each infusion interval start.
-- ---------------------------------------------------------------------------
post_landmark_agent_counts AS (
  SELECT
    c.stay_id,
    v.infusion_starttime AS assessment_time,
    COUNT(DISTINCT v2.vaso_agent) AS active_agent_count
  FROM cohort AS c
  INNER JOIN vaso AS v
    ON c.stay_id = v.stay_id
  INNER JOIN vaso AS v2
    ON c.stay_id = v2.stay_id
   AND v2.infusion_starttime <= v.infusion_starttime
   AND v2.infusion_endtime > v.infusion_starttime

  WHERE v.infusion_starttime > c.landmark_time
    AND v.infusion_starttime <= c.horizon_end_time

  GROUP BY
    c.stay_id,
    v.infusion_starttime
),

post_landmark_summary AS (
  SELECT
    stay_id,
    MAX(active_agent_count) AS max_vaso_agent_count_12to24h
  FROM post_landmark_agent_counts
  GROUP BY stay_id
)

SELECT
  c.subject_id,
  c.hadm_id,
  c.stay_id,

  c.index_time,
  c.landmark_time,
  c.horizon_end_time,

  COALESCE(l.vaso_agent_count_at_12h, 0) AS vaso_agent_count_at_12h,
  COALESCE(p.max_vaso_agent_count_12to24h, 0) AS max_vaso_agent_count_12to24h,

  CASE
    WHEN f.first_event IS NOT NULL THEN 1
    ELSE 0
  END AS vaso_escalation_12to24_flag,

  f.first_event.event_time AS first_vaso_escalation_time,
  f.first_event.vaso_agent AS first_vaso_escalation_agent,
  f.first_event.escalation_type AS first_vaso_escalation_type

FROM cohort AS c
LEFT JOIN landmark_summary AS l
  ON c.stay_id = l.stay_id
LEFT JOIN post_landmark_summary AS p
  ON c.stay_id = p.stay_id
LEFT JOIN first_vaso_event AS f
  ON c.stay_id = f.stay_id;

-- ---- QC / exploratory queries ----
SELECT
  first_vaso_escalation_type,
  first_vaso_escalation_agent,

  COUNT(*) AS escalation_events,

  MIN(first_vaso_escalation_time) AS earliest_event_time,
  MAX(first_vaso_escalation_time) AS latest_event_time

FROM `YOUR_PROJECT.YOUR_DATASET.cs_vaso_status_12to24_v2`

WHERE vaso_escalation_12to24_flag = 1

GROUP BY
  first_vaso_escalation_type,
  first_vaso_escalation_agent

ORDER BY
  first_vaso_escalation_type,
  escalation_events DESC,
  first_vaso_escalation_agent;

-- ---- QC / exploratory queries ----
SELECT
  COUNT(*) AS total_stays,

  COUNTIF(vaso_escalation_12to24_flag = 1) AS total_vaso_escalations,

  COUNTIF(
    vaso_escalation_12to24_flag = 1
    AND first_vaso_escalation_time IS NULL
  ) AS escalation_missing_time,

  COUNTIF(
    vaso_escalation_12to24_flag = 0
    AND first_vaso_escalation_time IS NOT NULL
  ) AS nonescalation_with_time,

  COUNTIF(
    first_vaso_escalation_time IS NOT NULL
    AND first_vaso_escalation_time <= landmark_time
  ) AS escalation_at_or_before_landmark,

  COUNTIF(
    first_vaso_escalation_time IS NOT NULL
    AND first_vaso_escalation_time > horizon_end_time
  ) AS escalation_after_horizon

FROM `YOUR_PROJECT.YOUR_DATASET.cs_vaso_status_12to24_v2`;

-- ---- QC / exploratory queries ----
-- ============================================================================
-- Discover candidate invasive-ventilation / intubation procedure item IDs
-- among the landmark-eligible cardiogenic shock cohort.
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
  )[OFFSET(50)] AS median_duration_minutes,

  APPROX_QUANTILES(
    TIMESTAMP_DIFF(
      COALESCE(p.endtime, p.starttime),
      p.starttime,
      MINUTE
    ),
    100
  )[OFFSET(95)] AS p95_duration_minutes

FROM `physionet-data.mimiciv_3_1_icu.procedureevents` AS p
INNER JOIN `YOUR_PROJECT.YOUR_DATASET.cs_cohort_landmark12_v2` AS c
  ON p.stay_id = c.stay_id
INNER JOIN `physionet-data.mimiciv_3_1_icu.d_items` AS d
  ON p.itemid = d.itemid

WHERE
  p.starttime <= c.horizon_end_time
  AND COALESCE(p.endtime, p.starttime) >= c.icu_intime

  AND (
    REGEXP_CONTAINS(
      LOWER(d.label),
      r'(ventilat|intubat|endotracheal|ett|airway)'
    )
    OR REGEXP_CONTAINS(
      LOWER(COALESCE(d.category, '')),
      r'(ventilat|intubat|airway)'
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
