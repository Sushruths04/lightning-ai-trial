# SepsisAtlas — Project Overview

## What Is SepsisAtlas?

SepsisAtlas is an automated meta-analysis pipeline that extracts **statistical predictors of sepsis outcomes** from medical research PDFs and stores them in a structured SQLite database. The goal is to turn a collection of 26–30 sepsis papers — each containing dense regression tables, survival analyses, and ROC curves — into a queryable dataset of effect sizes, confidence intervals, and p-values that can power systematic review and evidence synthesis.

Rather than a human analyst reading each paper and transcribing numbers by hand (which takes weeks and introduces transcription errors), SepsisAtlas delegates the reading and structuring to a large language model, with a deterministic verifier layer to catch hallucinated values before they enter the database.

---

## Why It Exists

Traditional meta-analysis of sepsis prediction models requires:

1. Manually screening dozens of papers.
2. Extracting effect sizes (OR, HR, AUC) for each predictor.
3. Harmonising different reporting styles (some papers report OR, others HR; some give exact p-values, others give only `p < 0.05`).
4. Tracking which numbers come from which cohort within a paper (a single paper often studies 2–6 distinct patient populations).

This process across 26 papers would take a skilled researcher 2–4 weeks. SepsisAtlas reduces it to hours of compute time.

**The research question:** *Which clinical variables (biomarkers, severity scores, vital signs, comorbidities) are the strongest predictors of sepsis outcomes (in-hospital mortality, 28-day mortality, ICU length of stay) across the published literature?*

---

## Pipeline Stages

```
PDF file
   │
   ▼
[Stage 0] Docling PDF parser
   │  Outputs: JSON with sections[], tables[], full_text
   │
   ▼
[Stage 1] cohort_enum  (LLM call — Claude / Ollama)
   │  Input:  abstract + methods + table captions from parsed JSON
   │  Output: list of StudyCohortOut objects
   │          (cohort_id, cohort_label, size_n, mortality_rate, anchor_text)
   │
   ▼
[Stage 2] predictor_extract  (one LLM call per cohort)
   │  Input:  regression/survival tables for that cohort
   │  Output: list of PredictorModelOut rows
   │          (predictor, outcome, effect_type, effect_value, CI, p-value, AUC)
   │
   ▼
[Verifier]  Tier 1 = regex  |  Tier 2 = LLM judge
   │  Checks: numeric atoms present in anchor_text verbatim
   │  Verdict: ok / partial / reject
   │
   ▼
[SQLite DB]  study_cohort + predictor_model tables
```

---

## Key Concepts

### What Is a "Cohort"?

A **cohort** is a group of patients enrolled together in a study, analyzed as a unit. In plain English: it is the population whose data was collected and whose outcomes were measured.

One paper can have multiple cohorts when the researchers:
- Split patients by dataset source (e.g., "MIMIC-IV derivation set" and "eICU validation set")
- Split by enrollment phenotype (e.g., "Septic Shock subgroup" and "Non-septic Shock subgroup")
- Split by site (Hospital A vs Hospital B)
- Split by time period or inclusion criteria

**Example:** Tartaglia 2021 has 3 cohorts: a "Total Cohort" of all enrolled patients, a "Septic Shock" subgroup, and a "Vasopressor" subgroup. Each cohort gets its own row in the `study_cohort` table.

**Critical distinction:** Survivors vs. non-survivors is **not** a cohort split — it is an outcome partition of a single cohort. The pipeline explicitly filters these out.

### What Is a "predictor_model Row"?

One row in the `predictor_model` table represents:

> **One predictor variable** (e.g., "APACHE II score") measured in **one cohort** (e.g., "Tang 2025 Total Cohort"), predicting **one outcome** (e.g., "in-hospital mortality"), under **one model specification** (e.g., "Multivariable logistic regression, adjusted for age and sex"), with its **statistical effect** (OR = 2.1, 95% CI 1.4–3.2, p = 0.001).

The same predictor generates multiple rows if:
- It appears in both univariate and multivariate models (different `model_specification`)
- It predicts multiple outcomes (e.g., 28-day mortality and 90-day mortality)
- It appears with different covariate adjustments

Fields per row:

| Field | Type | Description |
|---|---|---|
| `predictors` | string | Predictor name verbatim from paper |
| `outcome` | string | Outcome being predicted |
| `effect_type` | enum | OR / HR / RR / AUC / AUROC / c_index / other |
| `effect_value` | float | Point estimate |
| `ci_lo`, `ci_hi` | float | 95% confidence interval bounds |
| `p_value` | float or null | Exact p-value (null for `p < 0.05` style) |
| `auc` | float or null | AUROC when applicable |
| `model_specification` | string | Which model / analysis produced this number |
| `anchor_text` | string | Verbatim source span from the paper |
| `verifier_verdict` | ok/partial/reject | Trustworthiness of this row |

---

## The Three Databases

| Database | Model | Papers | Rows | Notes |
|---|---|---|---|---|
| `db_claude_sonnet.sqlite` | claude-sonnet-4.5 (API via OpenRouter) | 30 | 2927 | Gold standard. ~10s/paper. ~$0.15/paper |
| `db.sqlite` / `ollama_results.sqlite` | qwen3:8b + llama3.1:8b (Ollama local) | 26 | 1084 | Baseline small-model run. ~5 min/paper |
| `db_qwen25_72b.sqlite` | qwen2.5:72b (Lightning AI 97GB GPU) | 7 done so far | 549+ | Ongoing. ~13 min/cohort. Higher quality than 8b |

The **Sonnet API database** is the gold standard: it was run first on all 30 papers (including the 4 held-out test papers used only for evaluation) and serves as the reference for quality comparisons.

---

## Repository Structure

```
.
├── src/
│   ├── sepsis_atlas/           # Shared package
│   │   ├── db.py               # SQLAlchemy ORM models (StudyCohort, PredictorModel, etc.)
│   │   ├── schemas.py          # Pydantic output schemas (StudyCohortOut, PredictorModelOut)
│   │   ├── llm.py              # LLM client factory (OpenRouter / Ollama / Claude CLI)
│   │   ├── config.py           # Env vars, paths (DB_PATH, MODEL_EXTRACT, etc.)
│   │   └── providers/          # Provider-specific adapters
│   ├── extract/
│   │   ├── extractor.py        # Two-stage extraction logic (run_cohort_enum, run_predictor_extract)
│   │   ├── run_extract.py      # CLI entrypoint (--paper, --all, --concurrency)
│   │   ├── verify_nli.py       # Tiered verifier (Tier 1 regex, Tier 2 LLM judge)
│   │   ├── verify_llm.py       # LLM judge implementation
│   │   ├── parse_effect.py     # Regex effect-size parser
│   │   ├── anchor_resolver.py  # Maps anchor_text → bbox + page via Docling provenance
│   │   └── prompts/
│   │       ├── cohort_enum_v1.md       # Stage 1 system prompt
│   │       └── predictor_extract_v1.md # Stage 2 system prompt
│   └── parse/                  # Docling PDF-to-JSON stage
├── data/
│   ├── papers/raw/             # PDF files (gitignored)
│   ├── papers/parsed/          # Docling JSON outputs (gitignored)
│   └── ground_truth/           # CSV validation files for 4 held-out test papers
├── db.sqlite                   # Active extraction database
├── run_new.sh                  # Main production run script (qwen2.5:72b)
├── run_96gb.sh                 # GPU-specific run script
└── RESULTS_COMPARISON.md       # Per-paper row counts across model tiers
```

---

## Test Set Rule

Four papers are permanently held out for evaluation only. They must **never** be used to tune prompts or debug extraction logic, as that would contaminate the ground truth:

- `Gai_2022`
- `Seymour_2016`
- `Wang_2023`
- `Zhang_2021`

All production runs use `--no-gt` to exclude these automatically.
