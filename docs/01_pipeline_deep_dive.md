# Pipeline Deep Dive

## Overview

The full pipeline has five distinct phases. Each phase is independently runnable, checkpointed, and logged. Papers can be re-processed with `--force` to overwrite existing DB rows.

```
PDF → [Stage 0: Docling] → [Stage 1: cohort_enum] → [Stage 2: predictor_extract] → [Verifier] → [SQLite]
```

---

## Stage 0: Docling PDF Parsing

**Entry point:** `python -m parse.run_parse --paper <stem>`

**What it does:**

Docling is an open-source PDF-to-structured-JSON library from IBM. It uses a layout analysis model to identify document structure: text blocks, table cells, headings, figure captions, and page coordinates.

**Output JSON structure:**

```json
{
  "title": "Predictors of 28-day mortality in sepsis...",
  "sections": [
    {
      "title": "Methods",
      "text": "We enrolled 1,388 patients admitted to..."
    }
  ],
  "tables": [
    {
      "page": 3,
      "cells": [
        {"row": 0, "col": 0, "text": "APACHE II score"},
        {"row": 0, "col": 1, "text": "OR (95% CI)"},
        {"row": 1, "col": 0, "text": "APACHE II"},
        {"row": 1, "col": 1, "text": "1.45 (1.10-1.92)"}
      ]
    }
  ],
  "full_text": "...(entire paper as one string)..."
}
```

**Why this matters:** Table cells come with `(row, col, page, bbox)` provenance. After LLM extraction, the `anchor_resolver.py` uses this provenance to attach bounding box coordinates to each extracted row — enabling PDF highlighting in the viewer UI.

**Size numbers:** Raw JSON with table metadata ranges from 130k–270k characters per paper. The pipeline renders tables as pipe-separated text (`_paper_as_text()`) which reduces this to 29k–57k characters — small enough to fit in a 128k context window without filtering any sections.

---

## Stage 1: Cohort Enumeration

**Function:** `run_cohort_enum(paper_json, paper_id, run_id)` in `src/extract/extractor.py`

**Purpose:** Identify every distinct patient population in the paper for which the authors report separate results. This is a prerequisite for Stage 2 — if a cohort is missed here, all its predictor rows are silently lost.

### Input Construction

```python
# Compact text format: renders tables as pipe-separated rows
paper_text = _paper_as_text(paper_json)
# Typically 29k-57k chars after rendering

messages = [
    {"role": "system", "content": sys_prompt + schema_hint},
    {"role": "user", "content": f"Enumerate cohorts for paper_id={paper_id}\n\n{paper_text}"}
]
```

The system prompt (`cohort_enum_v1.md`) is ~2,400 words. It includes:
- Definition of what counts as a cohort vs. an outcome partition
- A mandatory 5-step decomposition (enumerate all Ns → reconcile to populations → detect exclusion subsets → filter outcome partitions → self-review)
- Worked positive and negative examples with clear `Author Year` placeholders

### Output Schema

```python
class StudyCohortOut(BaseModel):
    cohort_id: str          # "Tang 2025  Total Cohort"
    paper_ref: str          # "Tang 2025"
    cohort_label: str       # "Total Cohort"
    cohort_size_n: str      # "1,388"
    mortality_rate_pct: float  # 32.1 (percent, not fraction)
    mortality_timepoint: str   # "In-hospital mortality"
    population_location: str   # "Wuhan, China"
    study_design: str          # "Retrospective cohort"
    anchor: Anchor             # verbatim source span + page
```

### Normalizer

Small/local models frequently return non-canonical JSON. The `_normalize_cohort_enum()` function maps all known variants before Pydantic validation:

- `{"cohort": {...}}` (singular) → `{"cohorts": [...]}`
- `{"study_cohorts": [...]}` → `{"cohorts": [...]}`
- `cohort_id` aliases: `id`, `name`, `cohort_name`, `label`
- `anchor_text` / `source_span` / `supporting_text` → `anchor.text`
- `mortality_rate_pct` with `%` suffix or pipe-separated alternatives → float

For Ollama models, an additional post-processing step enforces that every `cohort_id` starts with the paper's author-year label to prevent the model from copying example names (e.g., "Author 2001") from the prompt.

---

## Stage 2: Predictor Extraction

**Function:** `run_predictor_extract(paper_json, cohort, paper_id, run_id)` in `src/extract/extractor.py`

**Purpose:** For each cohort identified in Stage 1, extract every (predictor, outcome, model_specification) triple with its statistical effect. This is the core data extraction step.

### What Gets Extracted

The prompt instructs the model to walk **every row of every results table** for the named cohort, including:
- Baseline characteristics tables (Table 1: demographics with p-values)
- Univariate regression tables
- Multivariable regression tables (multiple model columns = multiple rows per predictor)
- ROC/AUROC tables
- Body-text reported effects

One row is emitted per `(predictor, outcome, model_specification)` tuple. A single predictor like "SOFA score" in a paper with two regression models and an ROC analysis generates 3+ rows.

### Cohort Scoping

The prompt explicitly instructs: *"Only emit rows whose anchor text is from the section/table reporting this cohort."* For papers with multiple cohorts, this prevents cross-cohort table leakage (see Bug 1 in `03_bugs_and_fixes.md`).

### Output Schema

```python
class PredictorModelOut(BaseModel):
    cohort_id: str
    predictors: str           # "SOFA score"
    outcome: str              # "In-hospital mortality"
    model_specification: str  # "Multivariable logistic regression (Model 2)"
    effect_size_str: str      # "OR 1.45 (95% CI 1.10-1.92), p=0.008"
    effect_type: str          # "OR"
    effect_value: float       # 1.45
    ci_lo: float              # 1.10
    ci_hi: float              # 1.92
    p_value: float | None     # 0.008 (None if "p < 0.05")
    auc: float | None
    anchor: Anchor            # verbatim table row as source span
```

### Per-Table Extraction (Key Optimization)

Rather than sending all regression tables in a single LLM call, each table is extracted independently. This:
1. Eliminates context overflow (the main cause of truncated rows)
2. Prevents cross-table confusion (model can't conflate Table 2 and Table 3 numbers)
3. Enables parallel dispatch via `ThreadPoolExecutor`

### JSON Recovery on Truncation

If the model truncates mid-response (hits output token limit mid-array), the extractor attempts to recover completed rows:

```python
# Scan backwards from truncation point for last complete row object
for pat in ('},', '}\n', '} ', '}]'):
    last = suffix.rfind(pat)
    if last >= 0:
        candidate = prefix + suffix[:last+1] + ']}'
        raw_obj = json.loads(candidate)  # try to parse
        break
```

This recovered 30–80 rows from papers where qwen2.5:72b hit the 24,000 output token cap.

---

## The Verifier

**Function:** `run_verifier(claim, source_span, paper_id, run_id, row_id)` in `src/extract/verify_nli.py`

The verifier is a two-tier system that checks whether each extracted row is supported by the paper.

### Tier 1: Regex Numeric Atom Check (no LLM)

For every numeric field in the claim (`effect_value`, `ci_lo`, `ci_hi`, `p_value`, `auc`, `sens`, `spec`, etc.), the verifier checks whether that number appears in `anchor_text`:

```python
_NUMERIC_FIELDS = ("effect_value", "ci_lo", "ci_hi", "p_value",
                   "auc", "auc_ci_lo", "auc_ci_hi", "sens", "spec", "ppv", "npv", "c_index")

for f in _NUMERIC_FIELDS:
    v = claim.get(f)
    if v is None: continue
    forms = {v}
    if f in _PCT_FIELDS:  # sens/spec/ppv/npv can be 0.71 or 71%
        forms.add(v * 100.0)
    if any(approx_in(x, span_nums) for x in forms):
        matched.append(f)
    else:
        absent.append(f)
```

**Short-circuit rules:**
- Any numeric contradiction (span has a different value) → immediately `"reject"` without LLM
- All numeric atoms match → immediately `"ok"` without LLM
- Mixed (some absent) → escalate to Tier 2

**Why this is important:** Tier 1 costs zero money and zero latency. For simple numeric-only rows, it handles ~60% of verdicts. The contradiction short-circuit is the strongest guard against hallucinated numbers.

### Tier 2: LLM Judge (Haiku-4.5)

When Tier 1 is inconclusive, the LLM judge (`verify_llm.py`) receives:
- The structured claim
- The `anchor_text` verbatim source span
- Up to 4,000 characters of surrounding paragraph/table context
- The full paper text (up to 150k chars for API, 15k for Ollama)

The judge returns `{"verdict": "ok"|"partial"|"reject", "score": 0.0-1.0, "rationale": "..."}`.

**Caching:** LLM judge responses are cached by SHA-256 hash of `(claim, source_span, paper_text)`. Re-runs don't pay twice for the same judgment.

**Cost:** Haiku-4.5 is used for verification (not Sonnet) because verifier calls are volume-heavy (~10–50 per paper) and verification is a simpler classification task than extraction.

### Verdict Distribution (Typical Run)

| Verdict | Meaning | Typical % |
|---|---|---|
| `ok` | All numeric atoms match anchor text | ~70% |
| `partial` | Some atoms absent from anchor, no contradiction | ~25% |
| `reject` | Numeric contradiction found | ~5% |

`partial` rows are kept in the database but flagged — downstream analysis can filter on `verifier_verdict = 'ok'` for high-confidence results.

---

## Anchor Resolution

**Function:** `anchor_resolver.build_index()` + `anchor_resolver.resolve()` in `src/extract/anchor_resolver.py`

After extraction, every row's `anchor_text` is looked up in the Docling parse index to retrieve the exact `(page, bbox)` coordinates. This enables PDF bounding-box highlighting in the viewer.

The resolver does substring matching: if `anchor.text` is a verbatim substring of the full paper text, it finds the corresponding Docling text span and copies its `(page, bbox)` back into the row.

Misses (anchor text not found verbatim) increment `summary["anchor_missed"]` but do not reject the row — the LLM's anchor_text is kept as-is.

---

## SQLite Schema

The database has four main tables:

### `study_cohort`

One row per cohort per paper. Primary key: `cohort_id` (e.g., `"Tang 2025  Total Cohort"`).

Key fields: `paper_ref`, `file_name`, `cohort_size_n`, `mortality_rate_pct`, `anchor_text`, `verifier_verdict`, `extractor_model`, `run_id`.

### `predictor_model`

One row per (predictor, cohort, outcome, model_specification). Primary key: UUID `id`.
Foreign key: `cohort_id` → `study_cohort.cohort_id`.

Key fields: `predictors`, `outcome`, `effect_type`, `effect_value`, `ci_lo`, `ci_hi`, `p_value`, `auc`, `anchor_text`, `verifier_verdict`, `cost_usd`, `tokens_in`, `tokens_out`, `latency_ms`.

### `llm_calls`

Full audit log of every LLM call: model, prompt_id (hash), tokens, cost, latency, stage. This allows reproducing exactly which prompt version generated which rows.

### SQLite WAL Mode

The database runs in WAL (Write-Ahead Logging) mode, configured at connection time:

```python
cur.execute("PRAGMA journal_mode=WAL")
cur.execute("PRAGMA busy_timeout=30000")  # 30s retry on locked DB
cur.execute("PRAGMA synchronous=NORMAL")  # Balance safety vs speed
```

**Why WAL matters:** WAL lets readers query the database while a writer is mid-commit. Without WAL, a `SELECT *` during an active extraction run blocks for the full transaction duration. With WAL, readers see a consistent snapshot without blocking.

**Critical operational note:** WAL keeps committed rows in a separate `.wal` file until an explicit checkpoint. Before `scp`-ing the database off the machine, always run:

```sql
PRAGMA wal_checkpoint(TRUNCATE);
```

Without this, the copied `.sqlite` file can be missing rows that are committed but not yet folded into the main database file (see Bug 4 in `03_bugs_and_fixes.md`).

---

## Session Management Pattern

The pipeline deliberately avoids holding SQLAlchemy sessions open across LLM calls. SQLite's single-writer lock would serialize all extraction workers if a session were held during a 5–30 second LLM call.

Pattern used:

```python
# 1. All LLM work first — no session open
cohorts, ce_meta = run_cohort_enum(paper_json, ...)
rows, pm_meta = run_predictor_extract(paper_json, cohort, ...)

# 2. Short-lived session for insert only
with session_factory() as session:
    for r, verdict in row_verdicts:
        _insert_predictor(session, r, ...)
    session.commit()
# Session is immediately closed/returned to pool
```

This pattern allows `--concurrency N` (multiple papers in parallel threads) without "database is locked" errors.

---

## Checkpoint System

**Module:** `src/sepsis_atlas/checkpoint.py`

Each successfully completed paper is written to a `.checkpoint` file. Re-running the extraction CLI with the same target list skips already-completed papers:

```bash
# Resume from where it left off after a machine crash
python -m extract.run_extract --all

# Force re-run even if checkpointed
python -m extract.run_extract --all --force
```

A paper is only checkpointed if `summary["errors"]` is empty. Papers with LLM or DB errors are left un-checkpointed so they are automatically retried on the next run.
