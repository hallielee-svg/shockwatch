"""
ShockWatch: Batch 1 improvement analyses (companion to the hard-event and additional-analysis scripts)

Uses the SAME seed, cohort file and 5-fold splits as before, so the primary model reproduces
(AUROC 0.740) and every comparison is paired.

  A  Clinical benchmarks         Does the model beat what a clinician could already do?
       - lactate only; lactate + vasoactive count; support state only (vasoactive count, MCS, ventilation)
       - a fixed "SCAI-inspired" severity proxy (NOT a validated SCAI stage; rule is defined below, no fitting)
       - paired bootstrap differences, all patients AND lactate-measured patients
       - alert-rate-matched sensitivity/PPV, decision-curve net benefit
       -> A_benchmarks_*.csv, A_scai_proxy_distribution.csv, A_alert_matched.csv, A_decision_curve.csv,
          fig_A_benchmark_auroc.png, fig_A_decision_curve.png

  B  Stricter shock definitions  Does performance hold when "ICD-defined" is replaced by physiology/support?
       - frozen model (primary OOF predictions) evaluated in each stricter cohort
       - model re-trained inside each stricter cohort (new folds)
       -> B_stricter_phenotypes.csv

  C  Lactate-history features    (runs only if LACTATE_FEATURES_PATH is set; needs the new SQL pull)
       - last lactate 0-12 h, count, time since last, slope, clearance, lab-ordering intensity
       - paired comparison vs primary, plus subgroups with/without a 6-12 h lactate
       -> C_lactate_feature_models.csv, C_lactate_feature_subgroups.csv

Edit ONLY the CONFIG block. Nothing here changes the earlier results.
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
from sklearn.compose import ColumnTransformer
from sklearn.impute import SimpleImputer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import average_precision_score, brier_score_loss, roc_auc_score
from sklearn.model_selection import StratifiedKFold
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

warnings.filterwarnings("ignore")

# =====================================================================================
# CONFIG
# =====================================================================================
DATA_PATH = "shockwatch_landmark_cohort.csv"
LACTATE_FEATURES_PATH = None          # e.g. "lactate_features_0to12h.csv" once you have run the new SQL (Part C)
OUT_DIR = Path("batch1_outputs")
SEED = 20260928
N_FOLDS = 5
N_BOOT = 2000                         # use 200 for a quick test
MIN_EVENTS_RETRAIN = 40               # do not re-train inside a stricter cohort with fewer events than this
MIN_TREND_SPAN_H = 1.0                # slope/clearance need two lactates at least this many hours apart

ID_COL = "stay_id"
Y_HARD = "hard_composite_deterioration_12to24_flag"
LACTATE = "lactate_6to12h"            # whatever summary your SQL stored for 6-12 h (mean/last/max); units mmol/L
LACTATE_THRESHOLD = 2.0               # mmol/L, used for the stricter definitions and the SCAI-inspired proxy

HARD_CONT = ["age", "map_6to12h", "heart_rate_6to12h", "lactate_6to12h", "creatinine_6to12h", "ph_6to12h"]
HARD_COMPLETE = ["lactate_missing_6to12h_flag", "creatinine_missing_6to12h_flag", "ph_missing_6to12h_flag",
                 "mcs_level_at_12h", "invasive_ventilation_at_12h_flag", "vaso_agent_count_at_12h",
                 "heart_failure_cardiomyopathy_flag"]
THRESHOLDS = [0.03, 0.05, 0.07, 0.10, 0.15, 0.20]
# =====================================================================================

OUT_DIR.mkdir(parents=True, exist_ok=True)
df = pd.read_csv(DATA_PATH)
y = df[Y_HARD].to_numpy().astype(int)
n_total = len(df)
print(f"Rows {n_total}, hard events {y.sum()} ({y.mean():.3%}), seed {SEED}")


# ------------------------------------ helpers (same logic as earlier scripts) -----------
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


def oof_predict(X, y_, folds, cont, complete):
    p = np.full(len(y_), np.nan)
    for tr, te in folds:
        m = build_model(cont, complete).fit(X.iloc[tr], y_[tr])
        p[te] = m.predict_proba(X.iloc[te])[:, 1]
    assert not np.isnan(p).any()
    return p


def cal_params(y_, p):
    lp = logit(p)
    slope = sm.GLM(y_, sm.add_constant(lp), family=sm.families.Binomial()).fit().params[1]
    citl = sm.GLM(y_, np.ones((len(y_), 1)), family=sm.families.Binomial(), offset=lp).fit().params[0]
    return float(citl), float(slope)


def boot_indices(n, n_boot, seed):
    rng = np.random.default_rng(seed)
    return [rng.integers(0, n, n) for _ in range(n_boot)]


def ci(v):
    lo, hi = np.percentile(v, [2.5, 97.5])
    return f"{lo:.3f} to {hi:.3f}", lo, hi


def rank_table(preds, y_, ref, n_boot, prob=()):
    """AUROC/AUPRC with bootstrap CIs and paired differences vs `ref`. Same resamples for every model."""
    idx = [i for i in boot_indices(len(y_), n_boot, SEED) if y_[i].min() != y_[i].max()]
    dr = {k: np.array([[roc_auc_score(y_[i], p[i]), average_precision_score(y_[i], p[i])] for i in idx])
          for k, p in preds.items()}
    pt = {k: (roc_auc_score(y_, p), average_precision_score(y_, p)) for k, p in preds.items()}
    rows = []
    for k, p in preds.items():
        r = {"Model": k, "N": len(y_), "Events": int(y_.sum()), "Prevalence": round(y_.mean(), 4),
             "AUROC": round(pt[k][0], 3)}
        r["AUROC_CI"], r["AUROC_lo"], r["AUROC_hi"] = ci(dr[k][:, 0])
        r["AUPRC"] = round(pt[k][1], 3)
        r["AUPRC_CI"] = ci(dr[k][:, 1])[0]
        r["Brier"] = round(brier_score_loss(y_, p), 4) if k in prob else ""
        if ref in preds and k != ref:
            for j, q in enumerate(["AUROC", "AUPRC"]):
                d = dr[k][:, j] - dr[ref][:, j]
                s, lo, hi = ci(d)
                r[f"d{q}_vs_reference"] = round(pt[k][j] - pt[ref][j], 3)
                r[f"d{q}_CI"] = s
                r[f"d{q}_CI_excludes_0"] = bool(lo > 0 or hi < 0)
        rows.append(r)
    return pd.DataFrame(rows)


def perf_single(y_, p, n_boot):
    """Full probabilistic metrics with bootstrap CIs for ONE set of predictions."""
    idx = [i for i in boot_indices(len(y_), n_boot, SEED) if y_[i].min() != y_[i].max()]
    def m(yy, pp):
        c, s = cal_params(yy, pp)
        return [roc_auc_score(yy, pp), average_precision_score(yy, pp), brier_score_loss(yy, pp), c, s]
    pt = m(y_, p)
    dr = np.array([m(y_[i], p[i]) for i in idx])
    out = {}
    for j, q in enumerate(["AUROC", "AUPRC", "Brier", "Cal_intercept", "Cal_slope"]):
        out[q] = round(pt[j], 3)
        out[q + "_CI"] = ci(dr[:, j])[0]
    return out


def net_benefit(y_, p, t):
    f = p >= t
    n = len(y_)
    tp, fp = np.sum(f & (y_ == 1)), np.sum(f & (y_ == 0))
    return tp / n - fp / n * t / (1 - t)


# Same folds as the earlier scripts: StratifiedKFold(5, shuffle, SEED) on X_hard and y.
X_hard = df[HARD_CONT + HARD_COMPLETE]
folds = list(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(X_hard, y))
p_full = oof_predict(X_hard, y, folds, HARD_CONT, HARD_COMPLETE)
print(f"Primary model AUROC {roc_auc_score(y, p_full):.3f} (should be 0.740)")

lac = df[LACTATE].to_numpy(dtype=float)
agents = df["vaso_agent_count_at_12h"].to_numpy(dtype=float)
mcs = df["mcs_level_at_12h"].to_numpy(dtype=float)
lac_measured = ~np.isnan(lac)

# ===================================================================================
# A. Clinical benchmarks
# ===================================================================================
FULL = "Full ShockWatch model"
bench = {FULL: p_full}
bench["Lactate only"] = oof_predict(df[[LACTATE, "lactate_missing_6to12h_flag"]], y, folds,
                                    [LACTATE], ["lactate_missing_6to12h_flag"])
bench["Lactate + vasoactive agent count"] = oof_predict(
    df[[LACTATE, "lactate_missing_6to12h_flag", "vaso_agent_count_at_12h"]], y, folds,
    [LACTATE], ["lactate_missing_6to12h_flag", "vaso_agent_count_at_12h"])
bench["Support state only (agents, MCS, ventilation)"] = oof_predict(
    df[["mcs_level_at_12h", "invasive_ventilation_at_12h_flag", "vaso_agent_count_at_12h"]], y, folds,
    [], ["mcs_level_at_12h", "invasive_ventilation_at_12h_flag", "vaso_agent_count_at_12h"])
PROB = set(bench)


def scai_inspired_proxy(lactate, n_agents, mcs_level):
    """FIXED rule, nothing fitted. A crude, SCAI-INSPIRED severity ordering built only from 12-h data.
       It is NOT a validated SCAI stage (no hemodynamics, no arrest timing, no response-to-therapy).
       0 = no vasoactive agent and no MCS
       1 = on vasoactive agent or MCS, lactate < 2 or not measured
       2 = on support AND lactate >= 2 (hypoperfusion on support)
       3 = escalated support (>= 2 agents or any MCS) AND lactate >= 2
       4 = extremis proxy: lactate >= 8, or >= 3 agents with lactate >= 2, or MCS with >= 2 agents and lactate >= 2
    """
    hyper = np.nan_to_num(lactate, nan=-1) >= LACTATE_THRESHOLD
    on = (n_agents >= 1) | (mcs_level > 0)
    s = np.zeros(len(lactate), dtype=int)
    s[on] = 1
    s[on & hyper] = 2
    s[((n_agents >= 2) | (mcs_level > 0)) & hyper] = 3
    s[(np.nan_to_num(lactate, nan=-1) >= 8) | ((n_agents >= 3) & hyper)
      | ((mcs_level > 0) & (n_agents >= 2) & hyper)] = 4
    return s


stage = scai_inspired_proxy(lac, agents, mcs)
bench["SCAI-inspired proxy (fixed rule)"] = stage.astype(float)
dist = (pd.DataFrame({"stage": stage, "event": y}).groupby("stage")
        .agg(N=("event", "size"), Events=("event", "sum"), Event_rate=("event", "mean")).reset_index())
dist["Pct_of_cohort"] = dist["N"] / n_total * 100
dist.round(4).to_csv(OUT_DIR / "A_scai_proxy_distribution.csv", index=False)
print("\n=== A. SCAI-inspired proxy: distribution and event rate ===\n", dist.round(3).to_string(index=False))

print("\nBootstrapping benchmarks ...")
tab_all = rank_table(bench, y, FULL, N_BOOT, PROB)
tab_all.insert(0, "Cohort", "All patients")
tab_lac = rank_table({k: v[lac_measured] for k, v in bench.items()}, y[lac_measured], FULL, N_BOOT, PROB)
tab_lac.insert(0, "Cohort", "Lactate measured 6-12 h")
tab_ben = pd.concat([tab_all, tab_lac], ignore_index=True)
tab_ben.drop(columns=["AUROC_lo", "AUROC_hi"]).to_csv(OUT_DIR / "A_benchmarks_all_and_lactate_measured.csv", index=False)
print("\n=== A. Benchmarks (paired differences are vs the full model; negative = benchmark is worse) ===")
print(tab_ben.drop(columns=["AUROC_lo", "AUROC_hi", "Prevalence"]).to_string(index=False))

# alert-rate-matched comparison: at the SAME fraction of patients flagged, who is caught?
rows = []
for cut in [2, 3, 4]:
    flag = stage >= cut
    a = flag.mean()
    n_alert = int(round(a * n_total))
    row = {"Rule": f"SCAI-inspired stage >= {cut}", "Alert_rate": round(a, 4), "N_flagged": int(flag.sum())}
    row.update({"Rule_sensitivity": round(y[flag].sum() / y.sum(), 3), "Rule_PPV": round(y[flag].mean(), 3) if flag.any() else np.nan})
    for name in [FULL, "Lactate + vasoactive agent count"]:
        top = np.argsort(-bench[name], kind="stable")[:n_alert]
        sel = np.zeros(n_total, bool); sel[top] = True
        row[f"{name}: sensitivity at same alert rate"] = round(y[sel].sum() / y.sum(), 3)
        row[f"{name}: PPV at same alert rate"] = round(y[sel].mean(), 3)
    rows.append(row)
alert = pd.DataFrame(rows)
alert.to_csv(OUT_DIR / "A_alert_matched.csv", index=False)
print("\n=== A. Same number of patients flagged: rule vs model ===\n", alert.T.to_string())

# decision curves
dca_models = [FULL, "Lactate only", "Lactate + vasoactive agent count", "Support state only (agents, MCS, ventilation)"]
rows = []
for t in THRESHOLDS:
    r = {"Threshold": t, "Treat all": y.mean() - (1 - y.mean()) * t / (1 - t), "Treat none": 0.0}
    for k in dca_models:
        r[k] = net_benefit(y, bench[k], t)
    rows.append(r)
dca = pd.DataFrame(rows)
dca.round(5).to_csv(OUT_DIR / "A_decision_curve.csv", index=False)
print("\n=== A. Net benefit (per patient) ===\n", dca.round(4).to_string(index=False))

fig, ax = plt.subplots(figsize=(6.5, 4.5))
ts = np.linspace(0.02, 0.25, 60)
ax.plot(ts, [y.mean() - (1 - y.mean()) * t / (1 - t) for t in ts], color="gray", ls="--", label="Treat all")
ax.axhline(0, color="black", lw=.8, label="Treat none")
for k, c in zip(dca_models, ["tab:blue", "tab:orange", "tab:green", "tab:purple"]):
    ax.plot(ts, [net_benefit(y, bench[k], t) for t in ts], color=c, lw=2 if k == FULL else 1.3, label=k)
ax.set(xlabel="Threshold probability", ylabel="Net benefit", ylim=(-0.01, y.mean() + 0.005))
ax.legend(fontsize=7); ax.grid(alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_A_decision_curve.png", dpi=300); plt.close(fig)

fig, ax = plt.subplots(figsize=(7, 3.8))
order = list(bench)[::-1]
for off, (cohort, tab, col) in zip([-0.15, 0.15], [("All patients", tab_all, "tab:blue"),
                                                    ("Lactate measured 6-12 h", tab_lac, "tab:red")]):
    t_ = tab.set_index("Model").loc[order]
    ypos = np.arange(len(order)) + off
    ax.errorbar(t_["AUROC"], ypos, xerr=[t_["AUROC"] - t_["AUROC_lo"], t_["AUROC_hi"] - t_["AUROC"]],
                fmt="o", color=col, capsize=2, label=cohort)
ax.axvline(0.5, color="lightgray", ls="--")
ax.set_yticks(range(len(order))); ax.set_yticklabels(order, fontsize=8)
ax.set_xlabel("AUROC (hard-event composite, out-of-fold, 95% bootstrap CI)"); ax.legend(fontsize=8); ax.grid(axis="x", alpha=.25)
fig.tight_layout(); fig.savefig(OUT_DIR / "fig_A_benchmark_auroc.png", dpi=300); plt.close(fig)

# ===================================================================================
# B. Stricter shock definitions
# ===================================================================================
on_support = (agents >= 1) | (mcs > 0)
hyper = np.nan_to_num(lac, nan=-1) >= LACTATE_THRESHOLD
PHENOS = {
    "P0 Primary cohort (ICD-defined)": np.ones(n_total, bool),
    "P1 + vasoactive agent or MCS at 12 h": on_support,
    f"P2 + lactate >= {LACTATE_THRESHOLD:g} mmol/L (6-12 h)": hyper,
    f"P3 + vasoactive/MCS at 12 h AND lactate >= {LACTATE_THRESHOLD:g}": on_support & hyper,
    "P4 + >= 2 agents or MCS at 12 h, AND lactate >= 2": ((agents >= 2) | (mcs > 0)) & hyper,
}
rows = []
print("\nStricter phenotypes ...")
for name, mask in PHENOS.items():
    ys = y[mask]
    row = {"Cohort": name, "N": int(mask.sum()), "Pct_of_primary": round(mask.mean() * 100, 1),
           "Events": int(ys.sum()), "Event_rate_%": round(ys.mean() * 100, 2) if mask.any() else np.nan}
    if ys.sum() < 10 or ys.sum() == len(ys):
        row["Note"] = "too few events"; rows.append(row); continue
    fz = perf_single(ys, p_full[mask], min(N_BOOT, 1000))
    row.update({f"Frozen_{k}": v for k, v in fz.items()})
    if ys.sum() >= MIN_EVENTS_RETRAIN:
        sub = df.loc[mask, HARD_CONT + HARD_COMPLETE].reset_index(drop=True)
        keep = [c for c in HARD_COMPLETE if sub[c].nunique() > 1]          # drop columns constant in this cohort
        cont = [c for c in HARD_CONT if sub[c].notna().any()]
        f2 = list(StratifiedKFold(N_FOLDS, shuffle=True, random_state=SEED).split(sub, ys))
        pr = oof_predict(sub[cont + keep], ys, f2, cont, keep)
        row.update({f"Retrained_{k}": v for k, v in perf_single(ys, pr, min(N_BOOT, 1000)).items()})
    else:
        row["Note"] = f"retrain skipped (< {MIN_EVENTS_RETRAIN} events)"
    rows.append(row)
tab_b = pd.DataFrame(rows)
tab_b.to_csv(OUT_DIR / "B_stricter_phenotypes.csv", index=False)
show = [c for c in ["Cohort", "N", "Events", "Event_rate_%", "Frozen_AUROC", "Frozen_AUROC_CI", "Frozen_Cal_intercept",
                    "Frozen_Cal_slope", "Retrained_AUROC", "Retrained_AUROC_CI", "Note"] if c in tab_b]
print("\n=== B. Stricter definitions ===\n", tab_b[show].to_string(index=False))
print("Frozen = the primary model's out-of-fold predictions evaluated inside the cohort (no refit).")
print("Retrained = reduced model refit inside the cohort. P2-P4 require a MEASURED lactate, so they also remove the "
      "missing-lactate problem; interpret them together with the lactate-measured result in Part A.")

# ===================================================================================
# C. Lactate-history features (needs the new SQL output)
# ===================================================================================
if LACTATE_FEATURES_PATH:
    lf = pd.read_csv(LACTATE_FEATURES_PATH)
    d2 = df.merge(lf, on=ID_COL, how="left", validate="one_to_one")
    assert len(d2) == n_total and (d2[ID_COL].to_numpy() == df[ID_COL].to_numpy()).all(), "merge changed row order"
    n = d2["n_lactate_0to12h"].fillna(0)
    first, last = d2["first_lactate"], d2["last_lactate"]
    span = d2["last_lactate_hr"] - d2["first_lactate_hr"]
    trend_ok = (n >= 2) & (span >= MIN_TREND_SPAN_H)
    d2["n_lactate_log"] = np.log1p(n)
    d2["lactate_any_0to12h_flag"] = (n > 0).astype(int)
    d2["hours_since_last_lactate"] = (12 - d2["last_lactate_hr"]).where(n > 0, 12.0)   # 12 = never measured
    d2["last_lactate_0to12h"] = last
    d2["max_lactate_0to12h"] = d2["max_lactate"]
    d2["lactate_slope_per_h"] = ((last - first) / span).where(trend_ok)
    d2["lactate_clearance_pct"] = ((first - last) / first * 100).where(trend_ok & (first > 0))
    d2["lactate_trend_available_flag"] = trend_ok.astype(int)
    d2["n_creatinine_log"] = np.log1p(d2["n_creatinine_0to12h"].fillna(0))
    d2["n_ph_log"] = np.log1p(d2["n_ph_0to12h"].fillna(0))

    ADD = {
        "Primary": ([], []),
        "+ last/max lactate 0-12 h": (["last_lactate_0to12h", "max_lactate_0to12h"], ["lactate_any_0to12h_flag"]),
        "+ lactate timing (count, time since last)": ([], ["n_lactate_log", "hours_since_last_lactate"]),
        "+ lactate trend (slope, clearance)": (["lactate_slope_per_h", "lactate_clearance_pct"],
                                               ["lactate_trend_available_flag"]),
        "+ lab-ordering intensity (creatinine, pH)": ([], ["n_creatinine_log", "n_ph_log"]),
        "+ all lactate-history and ordering features": (
            ["last_lactate_0to12h", "max_lactate_0to12h", "lactate_slope_per_h", "lactate_clearance_pct"],
            ["lactate_any_0to12h_flag", "n_lactate_log", "hours_since_last_lactate", "lactate_trend_available_flag",
             "n_creatinine_log", "n_ph_log"]),
    }
    cpreds = {}
    for name, (ac, am) in ADD.items():
        cont, comp = HARD_CONT + ac, HARD_COMPLETE + am
        cpreds[name] = oof_predict(d2[cont + comp], y, folds, cont, comp)
    assert abs(roc_auc_score(y, cpreds["Primary"]) - roc_auc_score(y, p_full)) < 1e-9
    print("\nBootstrapping lactate-feature models ...")
    tc = rank_table(cpreds, y, "Primary", N_BOOT, set(cpreds))
    tc.drop(columns=["AUROC_lo", "AUROC_hi"]).to_csv(OUT_DIR / "C_lactate_feature_models.csv", index=False)
    print("\n=== C. Lactate-history feature models ===\n", tc.drop(columns=["AUROC_lo", "AUROC_hi", "Prevalence"]).to_string(index=False))

    subs = {"Lactate measured 6-12 h": lac_measured,
            "No 6-12 h lactate, but one earlier (0-6 h)": (~lac_measured) & (n.to_numpy() > 0),
            "No lactate at all 0-12 h": n.to_numpy() == 0}
    rows = []
    for sname, mask in subs.items():
        if y[mask].sum() < 10:
            rows.append({"Subgroup": sname, "N": int(mask.sum()), "Events": int(y[mask].sum()), "Note": "too few events"})
            continue
        t_ = rank_table({k: v[mask] for k, v in cpreds.items()}, y[mask], "Primary", min(N_BOOT, 1000))
        t_.insert(0, "Subgroup", sname)
        rows.append(t_.drop(columns=["AUROC_lo", "AUROC_hi", "Prevalence"]))
    tcs = pd.concat([r if isinstance(r, pd.DataFrame) else pd.DataFrame([r]) for r in rows], ignore_index=True)
    tcs.to_csv(OUT_DIR / "C_lactate_feature_subgroups.csv", index=False)
    print("\n=== C. Same models inside lactate-availability subgroups ===\n", tcs.to_string(index=False))
    print("Key question: does AUROC in the 'no 6-12 h lactate' groups rise above ~0.57? A gain there may reflect "
          "ordering behaviour (informative presence) rather than physiology; describe it that way.")
else:
    print("\nPart C skipped: set LACTATE_FEATURES_PATH after running shockwatch_lactate_features.sql.")

(OUT_DIR / "run_log_batch1.json").write_text(json.dumps(
    {"seed": SEED, "n_folds": N_FOLDS, "n_boot": N_BOOT, "lactate_threshold": LACTATE_THRESHOLD,
     "lactate_column": LACTATE, "lactate_features_path": LACTATE_FEATURES_PATH,
     "hard_cont": HARD_CONT, "hard_complete": HARD_COMPLETE}, indent=2))
print(f"\nDone. Outputs in {OUT_DIR.resolve()}")
