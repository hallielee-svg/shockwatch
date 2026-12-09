"""
ShockWatch: additional analyses for the manuscript (companion to shockwatch_hard_event_analysis.py)

Uses the SAME seed, the SAME cohort table and the SAME 5-fold splits as the hard-event script, so
its hard-event numbers reproduce yours exactly. It produces:

  T1  Missingness by hard-event status                       -> table_missingness_by_hard_event.csv
  T2  Baseline characteristics by hard-event status ("Table 2")-> table_baseline_by_hard_event.csv
  T3  Nested model comparison on the hard-event composite     -> table_model_comparison.csv
        treatment-intensity only vs physiology only vs full (paired bootstrap for the differences)
  T4  Coefficients with bootstrap 95% CIs (primary model)     -> table_coefficients_with_ci.csv
  T5  Ventilation / at-risk-structure checks                  -> table_ventilation_*.csv
  T6  Discrimination in clinical subgroups (fold-pooled OOF)  -> table_subgroup_auroc.csv
  T7  Fold-by-fold AUROC/AUPRC (supplement)                   -> table_fold_metrics.csv
  T8  Broad composite re-run with this seed (full metrics, thresholds, coefficients, optional
      trajectory model)                                       -> broad_*.csv
  Figures: fig_model_comparison_roc.png, fig_coefficients_forest.png, fig_missingness.png

Edit ONLY the CONFIG block. Nothing here changes the hard-event results.
"""
import json
import warnings
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
import statsmodels.api as sm
from scipy import stats
from sklearn.compose import ColumnTransformer
from sklearn.impute import SimpleImputer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import (average_precision_score, brier_score_loss, roc_auc_score, roc_curve)
from sklearn.model_selection import StratifiedKFold
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

warnings.filterwarnings("ignore")

# =====================================================================================
# CONFIG  (must match the hard-event script)
# =====================================================================================
DATA_PATH = "shockwatch_landmark_cohort.csv"      # same file the first script saved
OUT_DIR = Path("additional_outputs")
SEED = 20260928
N_FOLDS = 5
N_BOOT = 2000           # use 200 for a quick test
N_BOOT_COEF = 1000      # bootstrap refits for coefficient CIs
RUN_BROAD = True        # T8
RUN_XGBOOST = False     # needs `pip install xgboost`; the ORIGINAL hyperparameters are not recoverable,
                        # so any new XGBoost result must be reported with the settings below
XGB_PARAMS = dict(n_estimators=300, max_depth=3, learning_rate=0.05, subsample=0.8,
                  colsample_bytree=0.8, min_child_weight=5, reg_lambda=1.0)

ID_COL = "stay_id"
Y_HARD = "hard_composite_deterioration_12to24_flag"
Y_BROAD = "composite_deterioration_12to24_flag"
COMPONENTS = {"Death": "death_12to24_flag",
              "Cardiac arrest/CPR": "cardiac_arrest_12to24_flag",
              "New invasive ventilation": "new_invasive_ventilation_12to24_flag",
              "MCS escalation": "mcs_escalation_12to24_flag",
              "Vasoactive escalation": "vasoactive_escalation_12to24_flag"}  # if named vaso_escalation_..., edit

CONT = ["age", "map_6to12h", "heart_rate_6to12h", "lactate_6to12h", "creatinine_6to12h", "ph_6to12h",
        "bilirubin_total_6to12h", "alt_6to12h", "ast_6to12h"]
MISSING_FLAGS = ["map_missing_6to12h_flag", "heart_rate_missing_6to12h_flag", "lactate_missing_6to12h_flag",
                 "creatinine_missing_6to12h_flag", "ph_missing_6to12h_flag", "bilirubin_missing_6to12h_flag",
                 "alt_missing_6to12h_flag", "ast_missing_6to12h_flag"]
COMORBIDITIES = ["heart_failure_cardiomyopathy_flag", "ischemic_heart_disease_flag", "diabetes_flag",
                 "chronic_kidney_disease_flag", "copd_flag", "hypertension_flag",
                 "atrial_fibrillation_flutter_flag"]
SUPPORT_STATE = ["mcs_level_at_12h", "invasive_ventilation_at_12h_flag", "vaso_agent_count_at_12h",
                 "norepinephrine_active_at_12h_flag", "epinephrine_active_at_12h_flag",
                 "phenylephrine_active_at_12h_flag", "vasopressin_active_at_12h_flag",
                 "dopamine_active_at_12h_flag", "dobutamine_active_at_12h_flag",
                 "milrinone_active_at_12h_flag"]
COMPLETE = COMORBIDITIES + SUPPORT_STATE + MISSING_FLAGS

# --- hard-event feature sets (primary set is IDENTICAL to the first script) ---
HARD_CONT = ["age", "map_6to12h", "heart_rate_6to12h", "lactate_6to12h", "creatinine_6to12h", "ph_6to12h"]
HARD_COMPLETE = ["lactate_missing_6to12h_flag", "creatinine_missing_6to12h_flag", "ph_missing_6to12h_flag",
                 "mcs_level_at_12h", "invasive_ventilation_at_12h_flag", "vaso_agent_count_at_12h",
                 "heart_failure_cardiomyopathy_flag"]
TI_VARS = ["mcs_level_at_12h", "invasive_ventilation_at_12h_flag", "vaso_agent_count_at_12h"]
# Nested comparison (all use the same folds):
#   treatment-intensity only = the three support-state variables
#   physiology only          = everything in the primary set except those three
#   full                     = primary set
MODEL_SETS = {
    "Treatment intensity only": ([], TI_VARS),
    "Physiology + demographics only": (HARD_CONT, [c for c in HARD_COMPLETE if c not in TI_VARS]),
    "Full hard-event model": (HARD_CONT, HARD_COMPLETE),
}

# --- optional trajectory features for the broad composite (skipped if columns are absent) ---
DELTA_CONT = ["delta_map_3to6_to_6to12h", "delta_heart_rate_3to6_to_6to12h",
              "delta_lactate_3to6_to_6to12h", "delta_creatinine_3to6_to_6to12h"]
DELTA_FLAGS = ["delta_map_missing_flag", "delta_lactate_missing_flag", "delta_creatinine_missing_flag"]

THRESHOLDS_BROAD = [0.10, 0.20, 0.30, 0.40]
# =====================================================================================

OUT_DIR.mkdir(parents=True, exist_ok=True)
df = pd.read_csv(DATA_PATH)
y = df[Y_HARD].to_numpy().astype(int)
print(f"Rows {len(df)}, hard events {y.sum()} ({y.mean():.3%}), seed {SEED}")


# ---------------------------------- helpers (same logic as the first script) ---------
def logit(p):
    p = np.clip(p, 1e-6, 1 - 1e-6)
    return np.log(p / (1 - p))


def make_lr():
    kw = dict(solver="saga", l1_ratio=0.5, C=1.0, max_iter=10000, random_state=SEED, class_weight=None)
    try:
        return LogisticRegression(penalty="elasticnet", **kw)
    except Exception:
        return LogisticRegression(**kw)


def build_model(cont, complete):
    parts = []
    if cont:
        parts.append(("cont", Pipeline([("imp", SimpleImputer(strategy="median")), ("sc", StandardScaler())]), cont))
    if complete:
        parts.append(("complete", StandardScaler(), complete))
    return Pipeline([("pre", ColumnTransformer(parts, verbose_feature_names_out=False)), ("clf", make_lr())])


def oof_predict(X, y_, folds, cont, complete, model_builder=None):
    p = np.full(len(y_), np.nan)
    for tr, te in folds:
        m = model_builder() if model_builder else build_model(cont, complete)
        m.fit(X.iloc[tr], y_[tr])
        p[te] = m.predict_proba(X.iloc[te])[:, 1]
    assert not np.isnan(p).any()
    return p


def cal_params(y_, p):
    lp = logit(p)
    slope_fit = sm.GLM(y_, sm.add_constant(lp), family=sm.families.Binomial()).fit()
    citl_fit = sm.GLM(y_, np.ones((len(y_), 1)), family=sm.families.Binomial(), offset=lp).fit()
    return float(citl_fit.params[0]), float(slope_fit.params[1])


def metrics(y_, p):
    citl, slope = cal_params(y_, p)
    return {"AUROC": roc_auc_score(y_, p), "AUPRC": average_precision_score(y_, p),
            "Brier": brier_score_loss(y_, p), "Cal_intercept": citl, "Cal_slope": slope}


KEYS = ["AUROC", "AUPRC", "Brier", "Cal_intercept", "Cal_slope"]


def boot_indices(n, n_boot, seed):
    rng = np.random.default_rng(seed)
    return [rng.integers(0, n, n) for _ in range(n_boot)]


def perf_rows(preds, y_, n_boot):
    """Bootstrap CIs; the same resamples are used for every model (needed for paired differences)."""
    idx = boot_indices(len(y_), n_boot, SEED)
    idx = [i for i in idx if y_[i].min() != y_[i].max()]
    draws = {k: [] for k in preds}
    for i in idx:
        for k, p in preds.items():
            m = metrics(y_[i], p[i])
            draws[k].append([m[q] for q in KEYS])
    draws = {k: np.array(v) for k, v in draws.items()}
    rows = []
    for k, p in preds.items():
        m, r = metrics(y_, p), {"Model": k, "Prevalence": round(y_.mean(), 4)}
        for j, q in enumerate(KEYS):
            lo, hi = np.percentile(draws[k][:, j], [2.5, 97.5])
            r[q] = round(m[q], 3)
            r[q + "_CI"] = f"{lo:.3f} to {hi:.3f}"
        rows.append(r)
    return pd.DataFrame(rows), draws


def paired_diff(draws, a, b, y_, preds):
    """Difference (a - b) in AUROC, AUPRC, Brier with percentile CI from the SAME resamples."""
    out = []
    for j, q in enumerate(["AUROC", "AUPRC", "Brier"]):
        d = draws[a][:, j] - draws[b][:, j]
        est = metrics(y_, preds[a])[q] - metrics(y_, preds[b])[q]
        lo, hi = np.percentile(d, [2.5, 97.5])
        out.append({"Comparison": f"{a} minus {b}", "Metric": q, "Difference": round(est, 3),
                    "CI_95": f"{lo:.3f} to {hi:.3f}", "CI_excludes_0": bool(lo > 0 or hi < 0)})
    return out


def threshold_table(name, y_, p, thresholds):
    rows = []
    for t in thresholds:
        f = p >= t
        tp, fp = np.sum(f & (y_ == 1)), np.sum(f & (y_ == 0))
        fn, tn = np.sum(~f & (y_ == 1)), np.sum(~f & (y_ == 0))
        rows.append({"Model": name, "Threshold": t, "N_flagged": int(f.sum()), "Alert_rate": f.mean(),
                     "Sensitivity": tp / (tp + fn), "Specificity": tn / (tn + fp),
                     "PPV": tp / (tp + fp) if (tp + fp) else np.nan,
                     "NPV": tn / (tn + fn) if (tn + fn) else np.nan})
    return pd.DataFrame(rows)


def smd(a, b):
    sd = np.sqrt((np.nanvar(a, ddof=1) + np.nanvar(b, ddof=1)) / 2)
    return (np.nanmean(a) - np.nanmean(b)) / sd if sd > 0 else np.nan


# The same folds as the first script: StratifiedKFold(5, shuffle, SEED) on X_hard and y.
X_hard = df[HARD_CONT + HARD_COMPLETE]
folds = list(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(X_hard, y))

# ===================================================================================
# T1. Missingness by hard-event status
# ===================================================================================
rows = []
for c, f in zip(["map_6to12h", "heart_rate_6to12h", "lactate_6to12h", "creatinine_6to12h", "ph_6to12h",
                 "bilirubin_total_6to12h", "alt_6to12h", "ast_6to12h"], MISSING_FLAGS):
    miss = df[c].isna().to_numpy()
    a, b = miss[y == 1], miss[y == 0]
    tab = [[a.sum(), (~a).sum()], [b.sum(), (~b).sum()]]
    _, pval = stats.fisher_exact(tab)
    rows.append({"Variable": c, "Missing_overall_%": round(miss.mean() * 100, 1),
                 "Missing_hard_event_%": round(a.mean() * 100, 1), "Missing_no_event_%": round(b.mean() * 100, 1),
                 "Difference_pp": round((a.mean() - b.mean()) * 100, 1), "Fisher_p": pval,
                 "Flag_column_agrees_with_NaN": bool((df[f].to_numpy() == miss.astype(int)).all()) if f in df else None})
t1 = pd.DataFrame(rows)
t1.to_csv(OUT_DIR / "table_missingness_by_hard_event.csv", index=False)
print("\n=== T1 Missingness by hard-event status ===\n", t1.round(4).to_string(index=False))

fig, ax = plt.subplots(figsize=(7, 4.2))
xs = np.arange(len(t1))
ax.bar(xs - 0.2, t1["Missing_no_event_%"], 0.4, label="No hard event", color="tab:blue")
ax.bar(xs + 0.2, t1["Missing_hard_event_%"], 0.4, label="Hard event", color="tab:red")
ax.set_xticks(xs); ax.set_xticklabels([v.replace("_6to12h", "") for v in t1["Variable"]], rotation=35, ha="right")
ax.set_ylabel("Missing in 6-12 h window (%)"); ax.legend(); ax.grid(axis="y", alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_missingness.png", dpi=300); plt.close(fig)

# ===================================================================================
# T2. Baseline characteristics by hard-event status
# ===================================================================================
rows = []
g1, g0 = df[y == 1], df[y == 0]
rows.append({"Variable": "N", "Overall": len(df), "Hard event": len(g1), "No hard event": len(g0), "p": "", "SMD": ""})
contv = ["age", "map_6to12h", "heart_rate_6to12h", "lactate_6to12h", "creatinine_6to12h", "ph_6to12h",
         "bilirubin_total_6to12h", "alt_6to12h", "ast_6to12h", "vaso_agent_count_at_12h", "mcs_level_at_12h"]
for c in contv:
    f = lambda s: f"{s.median():.1f} ({s.quantile(.25):.1f}-{s.quantile(.75):.1f})"
    _, pv = stats.mannwhitneyu(g1[c].dropna(), g0[c].dropna())
    rows.append({"Variable": c + " median (IQR)", "Overall": f(df[c]), "Hard event": f(g1[c]),
                 "No hard event": f(g0[c]), "p": f"{pv:.3g}", "SMD": round(smd(g1[c], g0[c]), 2)})
for c in COMORBIDITIES + [v for v in SUPPORT_STATE if v.endswith("_flag")]:
    fmt = lambda s: f"{int(s.sum())} ({s.mean() * 100:.1f}%)"
    tab = [[g1[c].sum(), len(g1) - g1[c].sum()], [g0[c].sum(), len(g0) - g0[c].sum()]]
    _, pv = stats.chi2_contingency(tab)[:2]
    rows.append({"Variable": c + " n (%)", "Overall": fmt(df[c]), "Hard event": fmt(g1[c]),
                 "No hard event": fmt(g0[c]), "p": f"{pv:.3g}", "SMD": round(smd(g1[c], g0[c]), 2)})
t2 = pd.DataFrame(rows)
t2.to_csv(OUT_DIR / "table_baseline_by_hard_event.csv", index=False)
print("\n=== T2 Baseline characteristics by hard-event status ===\n", t2.to_string(index=False))

# ===================================================================================
# T3. Nested model comparison (treatment intensity vs physiology vs full)
# ===================================================================================
preds = {}
for name, (cont, comp) in MODEL_SETS.items():
    preds[name] = oof_predict(df[cont + comp], y, folds, cont, comp)
print("\nBootstrapping model comparison ...")
t3, draws = perf_rows(preds, y, N_BOOT)
t3.to_csv(OUT_DIR / "table_model_comparison.csv", index=False)
full, ti, phys = "Full hard-event model", "Treatment intensity only", "Physiology + demographics only"
diffs = pd.DataFrame(paired_diff(draws, full, ti, y, preds) + paired_diff(draws, full, phys, y, preds)
                     + paired_diff(draws, phys, ti, y, preds))
diffs.to_csv(OUT_DIR / "table_model_comparison_paired_differences.csv", index=False)
print("\n=== T3 Model comparison ===\n", t3.T.to_string())
print("\n=== T3 Paired bootstrap differences ===\n", diffs.to_string(index=False))
print("Check: the full model AUROC should equal the hard-event script's EN unweighted AUROC (0.740).")

fig, ax = plt.subplots(figsize=(6.5, 5.5))
for k, c in zip(preds, ["tab:gray", "tab:green", "tab:blue"]):
    fpr, tpr, _ = roc_curve(y, preds[k])
    ax.plot(fpr, tpr, lw=2, color=c, label=f"{k} (AUROC {roc_auc_score(y, preds[k]):.3f})")
ax.plot([0, 1], [0, 1], "--", color="lightgray")
ax.set(xlabel="False-positive rate", ylabel="True-positive rate", title="Hard-event composite: nested models")
ax.legend(loc="lower right", fontsize=8); ax.grid(alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_model_comparison_roc.png", dpi=300); plt.close(fig)

# ===================================================================================
# T4. Coefficients with bootstrap CIs (primary model, full cohort)
# ===================================================================================
final = build_model(HARD_CONT, HARD_COMPLETE).fit(X_hard, y)
names = list(final.named_steps["pre"].get_feature_names_out())
beta = final.named_steps["clf"].coef_[0]
rng = np.random.default_rng(SEED)
bs = []
for _ in range(N_BOOT_COEF):
    i = rng.integers(0, len(y), len(y))
    if y[i].min() == y[i].max():
        continue
    m = build_model(HARD_CONT, HARD_COMPLETE).fit(X_hard.iloc[i], y[i])
    bs.append(m.named_steps["clf"].coef_[0])
bs = np.array(bs)
lo, hi = np.percentile(bs, [2.5, 97.5], axis=0)
t4 = pd.DataFrame({"feature": names, "std_coef": beta, "OR_per_SD": np.exp(beta),
                   "OR_CI_low": np.exp(lo), "OR_CI_high": np.exp(hi),
                   "treatment_intensity": [f in TI_VARS for f in names]})
t4["abs"] = t4["std_coef"].abs()
t4 = t4.sort_values("abs", ascending=False).drop(columns="abs").reset_index(drop=True)
t4.to_csv(OUT_DIR / "table_coefficients_with_ci.csv", index=False)
print("\n=== T4 Coefficients (bootstrap CI; penalized coefficients, CIs are approximate) ===\n",
      t4.round(3).to_string(index=False))

fig, ax = plt.subplots(figsize=(7, 5))
d = t4.iloc[::-1].reset_index(drop=True)
ax.errorbar(d["OR_per_SD"], d.index, xerr=[d["OR_per_SD"] - d["OR_CI_low"], d["OR_CI_high"] - d["OR_per_SD"]],
            fmt="o", color="black", ecolor="gray", capsize=2)
for j, r in d.iterrows():
    if r["treatment_intensity"]:
        ax.plot(r["OR_per_SD"], j, "o", color="tab:red", ms=8)
ax.axvline(1, ls="--", color="gray"); ax.set_xscale("log")
ax.set_yticks(d.index); ax.set_yticklabels([f.replace("_6to12h", "").replace("_flag", "") for f in d["feature"]], fontsize=8)
ax.set_xlabel("Odds ratio per SD (log scale); red = treatment-intensity variable"); ax.grid(axis="x", alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_coefficients_forest.png", dpi=300); plt.close(fig)

# ===================================================================================
# T5. Ventilation / at-risk-structure checks
# ===================================================================================
vent = df["invasive_ventilation_at_12h_flag"].to_numpy().astype(int)
comp_present = {k: v for k, v in COMPONENTS.items() if v in df.columns}
rows = []
for k, col in comp_present.items():
    for lab, mask in [("Ventilated at 12 h", vent == 1), ("Not ventilated at 12 h", vent == 0)]:
        rows.append({"Component": k, "Group": lab, "N_at_group": int(mask.sum()),
                     "Events": int(df.loc[mask, col].sum()), "Rate_%": round(df.loc[mask, col].mean() * 100, 2)})
for lab, mask in [("Ventilated at 12 h", vent == 1), ("Not ventilated at 12 h", vent == 0)]:
    rows.append({"Component": "HARD COMPOSITE", "Group": lab, "N_at_group": int(mask.sum()),
                 "Events": int(y[mask].sum()), "Rate_%": round(y[mask].mean() * 100, 2)})
t5a = pd.DataFrame(rows)
t5a.to_csv(OUT_DIR / "table_ventilation_component_rates.csv", index=False)
print("\n=== T5a Component rates by ventilation status ===\n", t5a.to_string(index=False))

# composite consistency check
needed = [COMPONENTS[k] for k in ["Death", "Cardiac arrest/CPR", "New invasive ventilation", "MCS escalation"]]
if all(c in df.columns for c in needed):
    rebuilt = (df[needed].sum(axis=1) > 0).astype(int).to_numpy()
    print(f"Hard composite rebuilt from components matches the flag in {(rebuilt == y).mean():.4f} of rows")

    # (i) outcome without the new-ventilation component, full cohort: does the ventilation OR change sign?
    y_nv = (df[[c for c in needed if c != COMPONENTS["New invasive ventilation"]]].sum(axis=1) > 0).astype(int).to_numpy()
    m_nv = build_model(HARD_CONT, HARD_COMPLETE).fit(X_hard, y_nv)
    nm = list(m_nv.named_steps["pre"].get_feature_names_out())
    or_nv = float(np.exp(m_nv.named_steps["clf"].coef_[0][nm.index("invasive_ventilation_at_12h_flag")]))
    or_full = float(np.exp(beta[names.index("invasive_ventilation_at_12h_flag")]))
    # (ii) restrict to patients NOT ventilated at 12 h (all components possible), drop the ventilation flag
    keep = vent == 0
    comp2 = [c for c in HARD_COMPLETE if c != "invasive_ventilation_at_12h_flag"]
    Xk, yk = df.loc[keep, HARD_CONT + comp2].reset_index(drop=True), y[keep]
    fk = list(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(Xk, yk))
    pk = oof_predict(Xk, yk, fk, HARD_CONT, comp2)
    r_k, _ = perf_rows({"Not ventilated at 12 h (n=%d, events=%d)" % (keep.sum(), yk.sum()): pk}, yk, min(N_BOOT, 1000))
    r_k.to_csv(OUT_DIR / "table_ventilation_restricted_model.csv", index=False)
    print(f"\n=== T5b Ventilation OR per SD: full outcome {or_full:.2f}; outcome WITHOUT new-ventilation component {or_nv:.2f} ===")
    print("If the OR moves toward or above 1 once the new-ventilation component is removed, the at-risk structure "
          "explains the negative coefficient.")
    print(r_k.T.to_string())
    pd.DataFrame([{"OR_full_outcome": or_full, "OR_without_new_vent_component": or_nv}]).to_csv(
        OUT_DIR / "table_ventilation_or_check.csv", index=False)

# ===================================================================================
# T6. Subgroup discrimination (pooled OOF predictions of the primary model)
# ===================================================================================
p_full = preds[full]
subs = {"Ventilated at 12 h": vent == 1, "Not ventilated at 12 h": vent == 0,
        "Any MCS at 12 h": df["mcs_level_at_12h"].to_numpy() > 0, "No MCS at 12 h": df["mcs_level_at_12h"].to_numpy() == 0,
        ">=1 vasoactive agent": df["vaso_agent_count_at_12h"].to_numpy() >= 1,
        "No vasoactive agent": df["vaso_agent_count_at_12h"].to_numpy() == 0,
        "Lactate measured 6-12 h": ~df["lactate_6to12h"].isna().to_numpy(),
        "Lactate not measured": df["lactate_6to12h"].isna().to_numpy(),
        "Heart failure/cardiomyopathy": df["heart_failure_cardiomyopathy_flag"].to_numpy() == 1,
        "No heart failure/cardiomyopathy": df["heart_failure_cardiomyopathy_flag"].to_numpy() == 0}
rows, rng = [], np.random.default_rng(SEED)
for lab, mask in subs.items():
    ys, ps = y[mask], p_full[mask]
    if ys.sum() < 10 or ys.sum() == len(ys):
        rows.append({"Subgroup": lab, "N": int(mask.sum()), "Events": int(ys.sum()), "AUROC": np.nan, "CI": "too few events"})
        continue
    bb = []
    for _ in range(min(N_BOOT, 1000)):
        i = rng.integers(0, len(ys), len(ys))
        if ys[i].min() != ys[i].max():
            bb.append(roc_auc_score(ys[i], ps[i]))
    rows.append({"Subgroup": lab, "N": int(mask.sum()), "Events": int(ys.sum()),
                 "AUROC": round(roc_auc_score(ys, ps), 3),
                 "CI": f"{np.percentile(bb, 2.5):.3f} to {np.percentile(bb, 97.5):.3f}"})
t6 = pd.DataFrame(rows)
t6.to_csv(OUT_DIR / "table_subgroup_auroc.csv", index=False)
print("\n=== T6 Subgroup AUROC (exploratory; wide CIs expected) ===\n", t6.to_string(index=False))

# ===================================================================================
# T7. Fold-level metrics
# ===================================================================================
rows = []
for f_i, (tr, te) in enumerate(folds, 1):
    rows.append({"Fold": f_i, "N": len(te), "Events": int(y[te].sum()),
                 "AUROC": round(roc_auc_score(y[te], p_full[te]), 3),
                 "AUPRC": round(average_precision_score(y[te], p_full[te]), 3),
                 "Brier": round(brier_score_loss(y[te], p_full[te]), 4)})
t7 = pd.DataFrame(rows)
t7.to_csv(OUT_DIR / "table_fold_metrics.csv", index=False)
print("\n=== T7 Fold-level metrics (hard-event primary model) ===\n", t7.to_string(index=False))

# ===================================================================================
# T8. Broad composite re-run with this seed
# ===================================================================================
if RUN_BROAD and Y_BROAD in df.columns:
    yb = df[Y_BROAD].to_numpy().astype(int)
    Xb = df[CONT + COMPLETE]
    folds_b = list(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(Xb, yb))
    bpreds = {"EN static (broad)": oof_predict(Xb, yb, folds_b, CONT, COMPLETE)}
    dyn_cols = DELTA_CONT + DELTA_FLAGS
    if all(c in df.columns for c in dyn_cols):
        Xd = df[CONT + COMPLETE + dyn_cols]
        bpreds["EN static + trajectory (broad)"] = oof_predict(
            Xd, yb, folds_b, CONT + DELTA_CONT, COMPLETE + DELTA_FLAGS)
    else:
        print("\nTrajectory columns not all found; skipping the dynamic model:",
              [c for c in dyn_cols if c not in df.columns])
    if RUN_XGBOOST:
        from xgboost import XGBClassifier

        def xgb_builder():
            pre = ColumnTransformer([("c", SimpleImputer(strategy="median"), CONT), ("k", "passthrough", COMPLETE)])
            return Pipeline([("pre", pre), ("clf", XGBClassifier(**XGB_PARAMS, random_state=SEED,
                                                                 eval_metric="logloss", n_jobs=1))])
        bpreds["XGBoost unweighted (broad)"] = oof_predict(Xb, yb, folds_b, CONT, COMPLETE, xgb_builder)
    print("\nBootstrapping broad-composite analyses ...")
    tb, bdraws = perf_rows(bpreds, yb, N_BOOT)
    tb.to_csv(OUT_DIR / "broad_performance.csv", index=False)
    print("\n=== T8 Broad composite, this seed ===\n", tb.T.to_string())
    ks = list(bpreds)
    if len(ks) > 1:
        bd = pd.DataFrame(sum([paired_diff(bdraws, k, ks[0], yb, bpreds) for k in ks[1:]], []))
        bd.to_csv(OUT_DIR / "broad_paired_differences.csv", index=False)
        print("\n", bd.to_string(index=False))
    pd.concat([threshold_table(k, yb, v, THRESHOLDS_BROAD) for k, v in bpreds.items()]).to_csv(
        OUT_DIR / "broad_thresholds.csv", index=False)
    fb = build_model(CONT, COMPLETE).fit(Xb, yb)
    nb = list(fb.named_steps["pre"].get_feature_names_out())
    cb = fb.named_steps["clf"].coef_[0]
    pd.DataFrame({"feature": nb, "std_coef": cb, "OR_per_SD": np.exp(cb),
                  "treatment_intensity": [f in SUPPORT_STATE for f in nb]}).assign(
        abs=lambda d: d.std_coef.abs()).sort_values("abs", ascending=False).drop(columns="abs").to_csv(
        OUT_DIR / "broad_coefficients.csv", index=False)
    pd.DataFrame({ID_COL: df[ID_COL], "y_broad": yb, **bpreds}).to_csv(OUT_DIR / "broad_oof_predictions.csv", index=False)

(OUT_DIR / "run_log_additional.json").write_text(json.dumps(
    {"seed": SEED, "n_folds": N_FOLDS, "n_boot": N_BOOT, "n_boot_coef": N_BOOT_COEF,
     "hard_cont": HARD_CONT, "hard_complete": HARD_COMPLETE, "ti_vars": TI_VARS,
     "xgboost_run": RUN_XGBOOST, "xgb_params": XGB_PARAMS if RUN_XGBOOST else None}, indent=2))
print(f"\nDone. Outputs in {OUT_DIR.resolve()}")
