# Speed Optimizations

This document traces the full timeline of performance work on the SepsisAtlas pipeline, from the initial baseline to the current state. Each optimization is described with its before/after numbers.

---

## Baseline: Naïve Full-Paper Extraction

**Configuration:** qwen3:8b / llama3.1:8b on local machine, single LLM call per paper, all tables concatenated

**Behavior:**
- User payload: `json.dumps(paper_json)[:200_000]` (raw Docling JSON, 130k–270k chars)
- Single call per paper: one cohort_enum + one predictor_extract for all cohorts
- Context window: 16k tokens

**Wall time:** 60–410 seconds per predictor_extract call (median ~7 min/paper)

**Problems:**
1. 200k char payload into a 16k token window → Ollama truncates from the beginning → system prompt lost → model confused → 20k thinking tokens → 7–30 min
2. All tables in one call → model conflates Table 2 and Table 3 values → hallucinated effect sizes
3. Token limit hit mid-array → only first 5–8 rows returned

---

## Optimization 1: Section-Aware Extraction (95% Input Reduction)

**What changed:** `_paper_as_text()` renders tables as pipe-separated text instead of Docling JSON.

**Before:** Raw JSON table metadata includes bounding boxes, row/col coordinates, font info:
```json
{
  "cells": [
    {"row": 0, "col": 0, "text": "APACHE II", "bbox": [72.3, 441.2, 180.1, 453.7], ...},
    ...
  ]
}
```

**After:** Same table rendered as plain text:
```
--- TABLE 3 (page 4) ---
Variable | OR (95% CI) | p-value
APACHE II score | 1.45 (1.10-1.92) | 0.008
Lactate | 2.31 (1.78-2.99) | <0.001
```

**Numbers:**
- Luo_2022: 100k table JSON chars → 3k pipe-text chars (**97% reduction**)
- Average paper: 130k–270k chars → 29k–57k chars (**78–89% reduction**)
- All 26 papers now fit within a 128k context window with no section filtering

**Impact:** Eliminated truncation for all papers. Model now sees the complete paper including all sections.

---

## Optimization 2: Per-Table Extraction

**What changed:** Stage 2 now makes one LLM call per regression table instead of one call for all tables.

**Before:**
```
One predictor_extract call → all N tables → LLM produces N×M rows
```

**After:**
```
For each table T in regression_tables:
    predictor_extract(T) → rows_for_T
All rows merged
```

**Problems solved:**
1. **Cross-table hallucination:** Model can no longer confuse Table 2 OR with Table 3 HR
2. **Token overflow:** Each call is bounded by one table's size (typically 500–2,000 chars)
3. **Row loss from truncation:** Each call is independent — truncation in one table doesn't affect others

**Impact:**
- Baloch_2022: 5 rows (truncated) → 12 rows (complete)
- Tartaglia_2021 (before cross-cohort fix): 39 → 160 rows (over-extraction, different bug)
- Quality: verifier "ok" rate improved (fewer numeric contradictions)

---

## Optimization 3: Parallel Chunk Dispatch

**What changed:** Multiple table chunks are dispatched concurrently via `ThreadPoolExecutor`.

**Before:** Sequential for-loop over table chunks:
```python
for chunk in table_chunks:
    rows += _extract_one_table(chunk, cohort)
```

**After:** Concurrent dispatch:
```python
MAX_WORKERS = int(os.getenv("EXTRACT_PARALLEL_CHUNKS", "4"))
with ThreadPoolExecutor(max_workers=MAX_WORKERS) as pool:
    futures = {pool.submit(_extract_one_table, c, cohort): c for c in chunks}
    for fut in as_completed(futures):
        rows += fut.result()
```

**Timing example (paper with 4 regression tables):**

| Configuration | Wall time |
|---|---|
| Sequential, 4 tables × 3.5 min | 14 min |
| Parallel, 4 tables, slowest = 3.5 min | 3.5 min |
| Speedup | **4×** |

**Caveat:** Ollama queues requests. True GPU-level parallelism is limited by `OLLAMA_NUM_PARALLEL`. With `NUM_PARALLEL=2`, two tables process with overlapping compute. With `NUM_PARALLEL=1`, they queue sequentially despite the parallel Python threads. Set `EXTRACT_PARALLEL_CHUNKS` to match `OLLAMA_NUM_PARALLEL`.

---

## Optimization 4: OLLAMA_NUM_PARALLEL Tuning

**What changed:** Reduced from `OLLAMA_NUM_PARALLEL=4` to `OLLAMA_NUM_PARALLEL=2`.

**Before (NUM_PARALLEL=4):**
- KV cache reserved: 4 × ~12 GB = 48 GB
- Available VRAM after weights: 50 GB
- Headroom: 2 GB → frequent VRAM pressure → RAM offloading → 20% GPU utilization
- cohort_enum call: 15+ min

**After (NUM_PARALLEL=2):**
- KV cache reserved: 2 × ~12 GB = 24 GB
- Available VRAM after weights: 50 GB
- Headroom: 26 GB → no pressure → all KV in VRAM → 70% GPU utilization
- cohort_enum call: 3–5 min

**Impact:** 3–5× speedup on cohort_enum calls. Total per-paper time dropped from ~35 min → ~12 min.

See `04_kv_cache_deep_dive.md` for the detailed memory math.

---

## Optimization 5: WAL Checkpoint + Periodic SCP + GitHub Push

**What changed:** Added a periodic push pattern to the run workflow.

**Problem:** Lightning AI machines die without warning (OOM, preemption, network timeout). One machine crash mid-run lost Li_2020's data (70+ rows). The machine died before the rows were committed.

**Fix pattern:**

```bash
# After every 5 papers or on script exit:
python -c "
import sqlite3
c = sqlite3.connect('db.sqlite')
c.execute('PRAGMA wal_checkpoint(TRUNCATE)')
c.commit()
"
cp db.sqlite /tmp/db_snapshot_$(date +%Y%m%d_%H%M).sqlite

git add db.sqlite
git commit -m "checkpoint: $(sqlite3 db.sqlite 'SELECT COUNT(*) FROM predictor_model') rows — progress"
git push origin results/qwen25-72b
```

This three-step pattern:
1. **Checkpoint:** Flushes WAL → main DB file (no missing rows on copy)
2. **Local copy:** `/tmp/` copy survives if the working directory dies
3. **Git push:** Survives if the whole machine dies (rows safe on GitHub)

**Impact:** Li_2020 was the only paper lost. All subsequent papers are safe even on machine death.

---

## Optimization 6: Compact System Prompt for Ollama

**What changed:** For Ollama models, the system prompt includes an upfront POPULATION SCAN step.

**Problem (without it):** qwen3:8b routinely missed cohorts in multi-cohort papers. For Cilloniz_2019 (which has 5 cohorts), the model returned 1 cohort on first run.

**Fix:** Mandatory chain-of-thought before JSON output:
```
MANDATORY FIRST STEP — before writing any JSON, output a plain-text block
starting with 'POPULATION SCAN:' that lists EVERY distinct numeric N you can
find anywhere in the paper (Methods, Results, Abstract, Tables, body text)
and the population it counts. Format: N=<number> → <population name>.
```

This forces the model to enumerate all patient counts before deciding on cohort boundaries. Cilloniz_2019 went from 1 → 10 cohorts initially (then down to 5 after filtering).

**Impact:** Cohort recall improved from ~60% to ~80% for multi-cohort papers with small models. Has no negative impact on Sonnet (which doesn't use this step).

---

## Optimization 7: Thinking Mode Disabled Globally

**What changed:** `think: false` is passed in every Ollama API body.

**Problem:** Qwen3 models default to "thinking mode" where they generate internal reasoning tokens (`<think>...</think>`) before the answer. For a confused model (truncated context, wrong prompt), thinking can spiral to 20k–27k tokens at 30 tokens/second = 10–15 minutes.

**Fix:** In `llm.py` Ollama client:
```python
extra_body = {"think": False}
# Passed to every chat.completions.create call
```

**Impact:** Eliminated runaway calls. Worst-case call time bounded by model's output cap (`max_tokens=24000`) rather than unbounded thinking.

---

## Full Timeline Summary

| Optimization | Before | After | Speedup |
|---|---|---|---|
| Section-aware extraction | 200k chars → truncated | 29–57k chars → full paper | Qualitative (accuracy) |
| Per-table extraction | 1 call/cohort (all tables) | 1 call/table | Accuracy + correctness |
| Parallel chunk dispatch | N × 3.5 min | 3.5 min (slowest) | 4× for 4-table papers |
| OLLAMA_NUM_PARALLEL=2 | 20% GPU, 15 min/cohort | 70% GPU, 3–5 min/cohort | 3–5× |
| Thinking disabled | Unbounded (up to 30 min) | Bounded at 24k output tokens | Safety bound |
| WAL checkpoint before copy | Missing rows on scp | All rows present | Correctness |

**Combined effect:** A paper that took 35 minutes end-to-end in the baseline configuration now completes in 8–13 minutes with all optimizations applied.

---

## Projected Timings (All Optimizations Active)

| Phase | Time per paper | Notes |
|---|---|---|
| Docling parse | 30–90s | Run once offline; cached |
| cohort_enum | 3–5 min | One call per paper |
| predictor_extract | 3–5 min × N cohorts | N = 1–6 cohorts |
| Verification (Tier 1) | 0s | Regex, free |
| Verification (Tier 2) | 0.5–2s per row | LLM judge, cached |
| **Total per paper** | **8–25 min** | Depends on cohort count |
| **26 papers total** | **~35–65 hours** | Sequential on one GPU |

With `--concurrency 3` (3 papers in parallel threads, using 2 Ollama slots rotating):
- Estimated total: 15–25 hours for all 26 papers

**Compare:** Claude Sonnet API with OpenRouter, all 26 papers: **45 minutes**.
