# ShockWatch

Code for **"ShockWatch: A 12-Hour Landmark Model for Detecting Clinical Deterioration, Incorporating Treatment Intensity, in Cardiogenic Shock"** (manuscript under review).

A retrospective study in MIMIC-IV v3.1: adults with diagnosis-code-defined cardiogenic shock who were alive in the ICU at 12 hours (n = 2,912). Predictors come from data at or before 12 hours; outcomes are events after 12 and through 24 hours. The primary outcome is a hard-event composite (death, cardiac arrest, new invasive ventilation, new or escalated mechanical circulatory support). A broad composite that adds vasoactive escalation is secondary. The model is elastic-net logistic regression with 5-fold out-of-fold validation (seed 20260928).

## No data are included
MIMIC-IV is credentialed-access data and cannot be redistributed. To reproduce this work:
1. Complete human-subjects training and sign the PhysioNet Credentialed Health Data Use Agreement.
2. Get access to MIMIC-IV v3.1 (https://doi.org/10.13026/kpb9-mt58), for example through BigQuery.
3. Never upload patient-level data or derived patient-level tables to this repository.

## Run order
**1. SQL (BigQuery Standard SQL, `sql/`).** Replace `YOUR_PROJECT.YOUR_DATASET` with a project and dataset you can write to, then run the files in numeric order. Each file creates one table and ends with optional QC queries.

| File | Table / purpose |
|---|---|
| 01 | `cs_cohort_landmark12_v2`: first ICU stay per admission, ICD-defined cardiogenic shock, alive and in ICU at 12 h |
| 02-03 | MCS events and escalation 12-24 h (IABP = 1, Impella = 2, ECMO-level = 3) |
| 04-05 | Vasoactive infusion intervals and escalation (new agent, or a rate increase of at least 50%, lasting at least 30 min) |
| 06 | New invasive ventilation 12-24 h |
| 07-08 | Death and cardiac arrest 12-24 h |
| 09 | Outcome table: hard-event composite (primary) and broad composite (secondary) |
| 10-13 | Comorbidities, 0-12 h serial physiology and labs, support state at 12 h, trajectory features |
| 14 | `cs_modeling_landmark12_v2`: one row per stay, the analytic table |

**2. Python (`python/`).** Install `requirements.txt`, then edit only the CONFIG block at the top of each script.
- `shockwatch_hard_event_analysis.py`: primary hard-event model, performance, calibration, thresholds, decision curves, coefficients.
- `shockwatch_additional_analyses.py`: Table 2, missingness, nested model comparison, subgroups, fold metrics, broad-composite rerun. Uses the same seed and folds.
- `batch1_exploratory/`: extra benchmark analyses that are **not** part of the reported results.

## Notes on reproducibility
- The seed for all hard-event analyses is 20260928. The seed of the original broad-composite run was not recorded, so the broad-composite folds are reproduced approximately (see the Supplement).
- Each script writes its package versions and settings to `run_log.json`.
- Table names in the SQL use a placeholder project. Item IDs (for example, MCS 224272, 228169, 229529, 229530; ventilation 225792; cardiac arrest 225466) are from MIMIC-IV v3.1.

## Limitations
This is research code for model development and internal validation. It does not establish causal effects or readiness for clinical use.

## License
MIT. See `LICENSE`.
