"""
ShockWatch: hard-event composite rerun (calibrated model + full performance suite)

What this script does (one run, one documented seed):
  0. Loads the landmark cohort (one row per ICU stay) and runs sanity checks against
     the numbers already in the manuscript (N, event counts, missingness).
  1. Fits elastic-net logistic regression for the hard-event composite in three
     variants using the SAME stratified 5-fold out-of-fold (OOF) framework:
        A. unweighted                       (recommended primary: calibrated probabilities)
        B. class-weighted, uncalibrated     (reproduces the earlier model, for comparison)
        C. class-weighted + sigmoid calib.  (nested inner CV, same logic as the XGBoost arm)
  2. Reports AUROC, AUPRC, Brier, calibration intercept and slope with patient-level
     bootstrap 95% CIs on the pooled OOF predictions.
  3. Threshold table, decision-curve analysis, calibration points, ROC/PR/calibration/DCA figures.
  4. Full-cohort model coefficients (OR per SD) with treatment-intensity variables flagged.
  5. Optional reproduction check: same pipeline on the broad composite, to compare with the
     numbers already reported (AUROC 0.741, AUPRC 0.518, Brier 0.176).

Edit ONLY the CONFIG block. Everything below it should run as is.
"""
import json
import platform
import warnings
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import sklearn
import statsmodels.api as sm
from sklearn.calibration import CalibratedClassifierCV
from sklearn.compose import ColumnTransformer
from sklearn.impute import SimpleImputer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (average_precision_score, brier_score_loss,
                             precision_recall_curve, roc_auc_score, roc_curve)
from sklearn.model_selection import StratifiedKFold
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

warnings.filterwarnings("ignore", category=FutureWarning)
warnings.filterwarnings("ignore", category=UserWarning)

# =====================================================================================
# CONFIG  (edit this block)
# =====================================================================================
DATA_PATH = "shockwatch_landmark_cohort.csv"   # local copy of the modeling table
LOAD_FROM_BIGQUERY = True   # if DATA_PATH does not exist, pull the table below and save it there
BQ_PROJECT = "YOUR_PROJECT"
BQ_TABLE = "YOUR_PROJECT.YOUR_DATASET.cs_modeling_landmark12_v2"   # final table from your SQL
OUT_DIR = Path("hard_event_outputs")

# The original Python seed is NOT in the SQL export you uploaded. This is a NEW seed: pick it once,
# report it in the manuscript/supplement, and do not change it after seeing results.
SEED = 20260928
N_FOLDS = 5
N_BOOT = 2000          # use 200 for a quick test run
RUN_BROAD_CHECK = True # reproduce the broad-composite numbers as a validation of the pipeline

# --- column names, taken from cs_modeling_landmark12_v2 -------------------------------
ID_COL = "stay_id"
Y_HARD = "hard_composite_deterioration_12to24_flag"   # MCS escalation, new vent, arrest/CPR, death
Y_BROAD = "composite_deterioration_12to24_flag"       # hard events + vasoactive escalation (check only)

# continuous 6-12 h predictors and age (median-imputed within each training fold)
CONT = ["age", "map_6to12h", "heart_rate_6to12h", "lactate_6to12h", "creatinine_6to12h",
        "ph_6to12h", "bilirubin_total_6to12h", "alt_6to12h", "ast_6to12h"]

# The SQL already provides 0/1 missingness flags (1 = no valid value in 6-12 h), so the imputer
# does not add its own indicators.
ADD_INDICATOR_IN_IMPUTER = False
MISSING_FLAGS = ["map_missing_6to12h_flag", "heart_rate_missing_6to12h_flag",
                 "lactate_missing_6to12h_flag", "creatinine_missing_6to12h_flag",
                 "ph_missing_6to12h_flag", "bilirubin_missing_6to12h_flag",
                 "alt_missing_6to12h_flag", "ast_missing_6to12h_flag"]

COMORBIDITIES = ["heart_failure_cardiomyopathy_flag", "ischemic_heart_disease_flag",
                 "diabetes_flag", "chronic_kidney_disease_flag", "copd_flag",
                 "hypertension_flag", "atrial_fibrillation_flutter_flag"]

# Support state at 12 h = the treatment-intensity variables. Agent infusion RATES are deliberately
# not modeled (dose units are not comparable across agents; see Methods).
SUPPORT_STATE = ["mcs_level_at_12h", "invasive_ventilation_at_12h_flag", "vaso_agent_count_at_12h",
                 "norepinephrine_active_at_12h_flag", "epinephrine_active_at_12h_flag",
                 "phenylephrine_active_at_12h_flag", "vasopressin_active_at_12h_flag",
                 "dopamine_active_at_12h_flag", "dobutamine_active_at_12h_flag",
                 "milrinone_active_at_12h_flag"]

# fully observed predictors (all standardized)
COMPLETE = COMORBIDITIES + SUPPORT_STATE + MISSING_FLAGS

# used only to LABEL the coefficient table
TREATMENT_INTENSITY = SUPPORT_STATE

# Reduced, clinically selected predictor set for the hard-event model.
# The earlier reduced list is not recoverable from the SQL export. PROPOSED DEFAULT below (13 model
# parameters, ~15 events per parameter for 201 events): core physiology, the three missingness flags
# for the laboratory values, the three headline support-state variables, and heart failure.
# Replace with your original list if you recover it. Fix it BEFORE looking at results.
HARD_CONT = ["age", "map_6to12h", "heart_rate_6to12h", "lactate_6to12h", "creatinine_6to12h",
             "ph_6to12h"]
HARD_COMPLETE = ["lactate_missing_6to12h_flag", "creatinine_missing_6to12h_flag",
                 "ph_missing_6to12h_flag", "mcs_level_at_12h", "invasive_ventilation_at_12h_flag",
                 "vaso_agent_count_at_12h", "heart_failure_cardiomyopathy_flag"]

# Model choice for the headline analysis and for coefficients
PRIMARY_MODEL = "EN unweighted"

# Thresholds for the hard-event endpoint (6.9% prevalence: the 10/20/30/40% grid used for the
# broad composite would flag almost nobody). Fix these before looking at results.
THRESHOLDS = [0.03, 0.05, 0.07, 0.10, 0.15, 0.20]
DCA_RANGE = (0.01, 0.30)   # review-all crosses zero at the prevalence (~6.9%)

# Values already in the manuscript, used only for sanity checks (percent missing, 6-12 h window)
EXPECTED_N, EXPECTED_HARD, EXPECTED_BROAD = 2912, 201, 830
EXPECTED_MISSING = {"map_6to12h": 5.2, "heart_rate_6to12h": 0.4, "lactate_6to12h": 37.7,
                    "creatinine_6to12h": 34.2, "ph_6to12h": 40.0, "bilirubin_total_6to12h": 67.3,
                    "alt_6to12h": 67.4, "ast_6to12h": 67.6}
# =====================================================================================


# ---------------------------------- helpers ------------------------------------------
def logit(p):
    p = np.clip(p, 1e-6, 1 - 1e-6)
    return np.log(p / (1 - p))


def make_lr(weighted):
    kw = dict(solver="saga", l1_ratio=0.5, C=1.0, max_iter=10000, random_state=SEED,
              class_weight="balanced" if weighted else None)
    try:  # scikit-learn < 1.8 needs penalty="elasticnet"; 1.8+ infers it from l1_ratio
        return LogisticRegression(penalty="elasticnet", **kw)
    except Exception:
        return LogisticRegression(**kw)


def build_model(cont, complete, weighted):
    pre = ColumnTransformer(
        [("cont", Pipeline([("imp", SimpleImputer(strategy="median", add_indicator=ADD_INDICATOR_IN_IMPUTER)),
                            ("sc", StandardScaler())]), cont),
         ("complete", StandardScaler(), complete)],
        verbose_feature_names_out=False)
    return Pipeline([("pre", pre), ("clf", make_lr(weighted))])


def oof_predict(X, y, folds, cont, complete, weighted, calibrate):
    p = np.full(len(y), np.nan)
    for tr, te in folds:
        model = build_model(cont, complete, weighted)
        if calibrate:  # nested: calibration folds come only from the outer TRAINING data
            inner = StratifiedKFold(5, shuffle=True, random_state=SEED)
            model = CalibratedClassifierCV(model, method="sigmoid", cv=inner)
        model.fit(X.iloc[tr], y[tr])
        p[te] = model.predict_proba(X.iloc[te])[:, 1]
    assert not np.isnan(p).any()
    return p


def cal_params(y, p):
    """Calibration-in-the-large (slope fixed at 1, offset model) and calibration slope."""
    lp = logit(p)
    slope_fit = sm.GLM(y, sm.add_constant(lp), family=sm.families.Binomial()).fit()
    citl_fit = sm.GLM(y, np.ones((len(y), 1)), family=sm.families.Binomial(), offset=lp).fit()
    return float(citl_fit.params[0]), float(slope_fit.params[1]), float(slope_fit.params[0])


def metrics(y, p):
    citl, slope, joint_int = cal_params(y, p)
    return {"AUROC": roc_auc_score(y, p), "AUPRC": average_precision_score(y, p),
            "Brier": brier_score_loss(y, p), "Cal_intercept": citl, "Cal_slope": slope,
            "Cal_intercept_joint_fit": joint_int}


def bootstrap_ci(y, p, n_boot, seed):
    rng = np.random.default_rng(seed)
    n, keys, draws = len(y), ["AUROC", "AUPRC", "Brier", "Cal_intercept", "Cal_slope"], []
    for _ in range(n_boot):
        i = rng.integers(0, n, n)
        if y[i].min() == y[i].max():
            continue
        m = metrics(y[i], p[i])
        draws.append([m[k] for k in keys])
    d = np.array(draws)
    return {k: (np.percentile(d[:, j], 2.5), np.percentile(d[:, j], 97.5)) for j, k in enumerate(keys)}


def performance_row(name, y, p, n_boot):
    m, ci = metrics(y, p), bootstrap_ci(y, p, n_boot, SEED)
    row = {"Model": name, "Prevalence": y.mean()}
    for k in ["AUROC", "AUPRC", "Brier", "Cal_intercept", "Cal_slope"]:
        row[k] = round(m[k], 3)
        row[k + "_CI"] = f"{ci[k][0]:.3f} to {ci[k][1]:.3f}"
    row["Brier_noninformative"] = round(y.mean() * (1 - y.mean()), 3)
    return row


def threshold_table(name, y, p, thresholds):
    rows, n = [], len(y)
    for t in thresholds:
        flag = p >= t
        tp, fp = np.sum(flag & (y == 1)), np.sum(flag & (y == 0))
        fn, tn = np.sum(~flag & (y == 1)), np.sum(~flag & (y == 0))
        rows.append({"Model": name, "Threshold": t, "N_flagged": int(flag.sum()),
                     "Alert_rate": flag.mean(), "Sensitivity": tp / (tp + fn),
                     "Specificity": tn / (tn + fp),
                     "PPV": tp / (tp + fp) if (tp + fp) else np.nan,
                     "NPV": tn / (tn + fn) if (tn + fn) else np.nan})
    return pd.DataFrame(rows)


def net_benefit(y, p, pts):
    n, prev = len(y), y.mean()
    nb_model = []
    for t in pts:
        flag = p >= t
        tp, fp = np.sum(flag & (y == 1)), np.sum(flag & (y == 0))
        nb_model.append(tp / n - fp / n * t / (1 - t))
    nb_all = prev - (1 - prev) * pts / (1 - pts)
    return np.array(nb_model), nb_all


def calibration_points(y, p, bins=10):
    df = pd.DataFrame({"y": y, "p": p})
    df["bin"] = pd.qcut(df["p"], bins, duplicates="drop")
    g = df.groupby("bin", observed=True).agg(mean_pred=("p", "mean"), obs_freq=("y", "mean"), n=("y", "size"))
    return g.reset_index(drop=True)


def unpack_names(pre):
    return list(pre.get_feature_names_out())


# ---------------------------------- load + checks ------------------------------------
OUT_DIR.mkdir(parents=True, exist_ok=True)
if not Path(DATA_PATH).exists() and LOAD_FROM_BIGQUERY:
    from google.cloud import bigquery
    print(f"{DATA_PATH} not found; querying {BQ_TABLE} ...")
    df = bigquery.Client(project=BQ_PROJECT).query(f"SELECT * FROM `{BQ_TABLE}`").to_dataframe()
    df.to_csv(DATA_PATH, index=False)
else:
    df = pd.read_csv(DATA_PATH)

need = [ID_COL, Y_HARD] + CONT + COMPLETE
missing_cols = [c for c in need if c not in df.columns]
if missing_cols:
    raise SystemExit(f"Columns not found in {DATA_PATH}: {missing_cols}\nAvailable: {list(df.columns)}\n"
                     "Edit the CONFIG block so the names match your query output.")

print("\n=== SANITY CHECKS against the manuscript ===")
print(f"Rows: {len(df)} (expected {EXPECTED_N}); unique stays: {df[ID_COL].nunique()}")
print(f"Hard-event composite: {int(df[Y_HARD].sum())} (expected {EXPECTED_HARD}), "
      f"prevalence {df[Y_HARD].mean():.3%} (expected 6.9%)")
if Y_BROAD in df.columns:
    print(f"Broad composite: {int(df[Y_BROAD].sum())} (expected {EXPECTED_BROAD}), "
          f"prevalence {df[Y_BROAD].mean():.3%} (expected 28.5%)")
print("Percent missing, 6-12 h window (observed vs manuscript):")
for c, exp in EXPECTED_MISSING.items():
    if c in df.columns:
        print(f"  {c:18s} {df[c].isna().mean() * 100:5.1f}%   (manuscript {exp}%)")
if df[COMPLETE].isna().any().any():
    print("WARNING: columns listed in COMPLETE contain missing values:",
          list(df[COMPLETE].columns[df[COMPLETE].isna().any()]))
if len(df) != EXPECTED_N or int(df[Y_HARD].sum()) != EXPECTED_HARD:
    print("\n*** COHORT DOES NOT MATCH THE MANUSCRIPT. Resolve this before interpreting results. ***")

# leakage guard: no outcome, timing, or QA column may be a predictor
banned = [c for c in df.columns if c.endswith("_12to24_flag") or c in
          ("first_deterioration_time", "first_deterioration_type", "index_time", "landmark_time",
           "horizon_end_time", "subject_id", "hadm_id", "stay_id")]
used = set(CONT + COMPLETE + HARD_CONT + HARD_COMPLETE)
assert not (used & set(banned)), f"Leakage: {used & set(banned)}"

y = df[Y_HARD].to_numpy().astype(int)

hard_cont = HARD_CONT if HARD_CONT is not None else CONT
hard_complete = HARD_COMPLETE if HARD_COMPLETE is not None else COMPLETE
if HARD_CONT is None and HARD_COMPLETE is None:
    print("\nWARNING: HARD_CONT/HARD_COMPLETE not set; using the FULL static feature set. "
          "The manuscript describes a reduced set, so decide and document it.")
X_hard = df[hard_cont + hard_complete]
n_params_approx = len(hard_cont) * (2 if ADD_INDICATOR_IN_IMPUTER else 1) + len(hard_complete)
print(f"\nHard-event features: {len(hard_cont)} continuous (+ indicators) and {len(hard_complete)} complete; "
      f"up to ~{n_params_approx} parameters for {y.sum()} events "
      f"(~{y.sum() / n_params_approx:.1f} events per parameter)")

folds = list(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(X_hard, y))

# ---------------------------------- hard-event models --------------------------------
VARIANTS = {"EN unweighted": dict(weighted=False, calibrate=False),
            "EN weighted (uncalibrated)": dict(weighted=True, calibrate=False),
            "EN weighted + sigmoid calibration": dict(weighted=True, calibrate=True)}

oof = {}
for name, kw in VARIANTS.items():
    print(f"Fitting {name} ...")
    oof[name] = oof_predict(X_hard, y, folds, hard_cont, hard_complete, **kw)

oof_df = pd.DataFrame({ID_COL: df[ID_COL], "y_hard": y, **{k: v for k, v in oof.items()}})
oof_df.to_csv(OUT_DIR / "hard_event_oof_predictions.csv", index=False)

print("\nBootstrapping (this can take a few minutes) ...")
perf = pd.DataFrame([performance_row(k, y, v, N_BOOT) for k, v in oof.items()])
perf.to_csv(OUT_DIR / "hard_event_performance.csv", index=False)
print("\n=== HARD-EVENT PERFORMANCE (pooled OOF) ===")
print(perf.T.to_string())

thr = pd.concat([threshold_table(k, y, v, THRESHOLDS) for k, v in oof.items()])
thr.to_csv(OUT_DIR / "hard_event_thresholds.csv", index=False)
print("\n=== THRESHOLD TABLE ===")
print(thr.round(3).to_string(index=False))

pts = np.linspace(DCA_RANGE[0], DCA_RANGE[1], 100)
dca = pd.DataFrame({"threshold": pts})
for k, v in oof.items():
    dca[k], nb_all = net_benefit(y, v, pts)
dca["Review all"], dca["Review none"] = nb_all, 0.0
dca.to_csv(OUT_DIR / "hard_event_decision_curve.csv", index=False)

cal = pd.concat([calibration_points(y, v).assign(Model=k) for k, v in oof.items()])
cal.to_csv(OUT_DIR / "hard_event_calibration_points.csv", index=False)

# ---------------------------------- figures ------------------------------------------
TITLE = "Hard-event composite"
colors = dict(zip(oof.keys(), ["tab:blue", "tab:orange", "tab:green"]))

fig, ax = plt.subplots(figsize=(6.5, 5.5))
for k, v in oof.items():
    fpr, tpr, _ = roc_curve(y, v)
    ax.plot(fpr, tpr, color=colors[k], lw=2, label=f"{k} (AUROC = {roc_auc_score(y, v):.3f})")
ax.plot([0, 1], [0, 1], "--", color="gray", label="No discrimination")
ax.set(xlabel="False-positive rate (1 - specificity)", ylabel="True-positive rate (sensitivity)",
       title=f"{TITLE}: out-of-fold ROC curves")
ax.legend(loc="lower right", fontsize=8); ax.grid(alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_hard_roc.png", dpi=300); plt.close(fig)

fig, ax = plt.subplots(figsize=(6.5, 5.5))
for k, v in oof.items():
    pr, rc, _ = precision_recall_curve(y, v)
    ax.plot(rc, pr, color=colors[k], lw=2, label=f"{k} (AUPRC = {average_precision_score(y, v):.3f})")
ax.axhline(y.mean(), ls="--", color="gray", label=f"No-skill prevalence = {y.mean():.3f}")
ax.set(xlabel="Recall (sensitivity)", ylabel="Precision (positive predictive value)",
       title=f"{TITLE}: out-of-fold precision-recall curves", ylim=(0, 1.02))
ax.legend(loc="upper right", fontsize=8); ax.grid(alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_hard_pr.png", dpi=300); plt.close(fig)

fig, ax = plt.subplots(figsize=(6.5, 5.5))
lim = max(cal["mean_pred"].max(), cal["obs_freq"].max()) * 1.1
ax.plot([0, lim], [0, lim], "--", color="gray", label="Perfect calibration")
for k in oof:
    c = cal[cal.Model == k]
    ax.plot(c["mean_pred"], c["obs_freq"], "o-", color=colors[k], lw=2, label=k)
ax.set(xlabel="Mean predicted risk", ylabel="Observed event frequency",
       title=f"{TITLE}: out-of-fold calibration curves", xlim=(0, lim), ylim=(0, lim))
ax.legend(loc="upper left", fontsize=8); ax.grid(alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_hard_calibration.png", dpi=300); plt.close(fig)

fig, ax = plt.subplots(figsize=(6.5, 5.5))
for k in oof:
    ax.plot(dca["threshold"], dca[k], color=colors[k], lw=2, label=k)
ax.plot(dca["threshold"], dca["Review all"], "--", color="gray", label="Review all")
ax.axhline(0, ls=":", color="black", label="Review none")
ax.set(xlabel="Threshold probability for enhanced clinical review", ylabel="Net benefit",
       title=f"{TITLE}: decision-curve analysis", ylim=(-0.03, y.mean() * 1.15))
ax.legend(loc="upper right", fontsize=8); ax.grid(alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_hard_dca.png", dpi=300); plt.close(fig)

# ---------------------------------- coefficients -------------------------------------
final = build_model(hard_cont, hard_complete, weighted=VARIANTS[PRIMARY_MODEL]["weighted"])
final.fit(X_hard, y)
names = unpack_names(final.named_steps["pre"])
coef = final.named_steps["clf"].coef_[0]
coefs = pd.DataFrame({"feature": names, "std_coef": coef, "OR_per_SD": np.exp(coef)})
coefs["abs_coef"] = coefs["std_coef"].abs()
coefs["treatment_intensity"] = coefs["feature"].apply(lambda f: any(t in f for t in TREATMENT_INTENSITY))
coefs = coefs.sort_values("abs_coef", ascending=False).reset_index(drop=True)
coefs.to_csv(OUT_DIR / "hard_event_coefficients.csv", index=False)
top10 = coefs.head(10)
print(f"\n=== TOP-10 STANDARDIZED COEFFICIENTS ({PRIMARY_MODEL}, full cohort) ===")
print(top10[["feature", "OR_per_SD", "treatment_intensity"]].round(3).to_string(index=False))
print(f"Treatment-intensity variables in top 10: {int(top10['treatment_intensity'].sum())} of 10")

# ---------------------------------- broad-composite reproduction check ----------------
if RUN_BROAD_CHECK and Y_BROAD in df.columns:
    print("\n=== REPRODUCTION CHECK: broad composite, full static set, unweighted elastic net ===")
    yb = df[Y_BROAD].to_numpy().astype(int)
    Xb = df[CONT + COMPLETE]
    folds_b = list(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(Xb, yb))
    pb = oof_predict(Xb, yb, folds_b, CONT, COMPLETE, weighted=False, calibrate=False)
    mb = metrics(yb, pb)
    print(f"AUROC {mb['AUROC']:.3f} (manuscript 0.741) | AUPRC {mb['AUPRC']:.3f} (0.518) | "
          f"Brier {mb['Brier']:.3f} (0.176) | intercept {mb['Cal_intercept']:.3f} (-0.064) | "
          f"slope {mb['Cal_slope']:.3f} (0.923)")
    print("Small differences are expected because the fold assignment differs. Large differences "
          "(AUROC off by more than ~0.02) mean the cohort, features, or preprocessing differ from the original run.")

# ---------------------------------- run log ------------------------------------------
log = {"seed": SEED, "n_folds": N_FOLDS, "n_boot": N_BOOT, "n": int(len(y)), "events": int(y.sum()),
       "features_continuous": hard_cont, "features_complete": hard_complete,
       "thresholds": THRESHOLDS, "dca_range": DCA_RANGE, "primary_model": PRIMARY_MODEL,
       "python": platform.python_version(), "sklearn": sklearn.__version__,
       "pandas": pd.__version__, "numpy": np.__version__}
(OUT_DIR / "run_log.json").write_text(json.dumps(log, indent=2))
print(f"\nDone. Outputs in {OUT_DIR.resolve()}")
