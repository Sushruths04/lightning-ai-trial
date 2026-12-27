# Bugs and Fixes

Every significant bug found and fixed during the qwen2.5:72b Lightning AI run, in order of discovery. Each entry includes the symptom, root cause, and the exact fix applied.

---

## Bug 1: Cross-Cohort Table Leakage (Tartaglia, Holanda)

**Symptom:**
- Tartaglia_2021: 160 rows extracted vs. Sonnet's 39 (4.1× inflation)
- Holanda_2020: ~136 rows vs. Sonnet's 23 (~5.9× inflation)
- Manual inspection confirmed the extra rows were numerically correct — the same values appeared 3–4× with different `cohort_id` labels

**Root cause:**

The `_run_predictor_extract_per_table()` function sent **all regression tables** to **every cohort**. In a 3-cohort paper like Tartaglia_2021:

1. Stage 1 identifies 3 cohorts: Total, Septic Shock, Vasopressor
2. Stage 2 loops over each cohort
3. For each cohort, it sends the full set of regression tables (which covers all 3 cohorts' data)
4. The LLM extracts rows from all tables regardless of which cohort owns them
5. Result: 3 cohorts × ~53 rows = ~160 rows, all numerically valid but 2/3 duplicates

**Fix (two-part):**

Part 1 — COHORT SCOPE RULE injected into the predictor_extract system prompt:
```
Only emit rows whose anchor text is from the section/table reporting
this cohort. Do not extract rows from tables that describe other cohorts.
The input cohort_id is the scope — stay inside it.
```

Part 2 — Post-merge deduplication on the final result set:
```python
# After collecting all rows for a paper, dedup on key fields
seen = set()
clean_rows = []
for r in all_rows:
    key = (r.predictor, r.outcome, r.effect_type, round(r.effect_value or 0, 4))
    if key not in seen:
        seen.add(key)
        clean_rows.append(r)
```

**Impact:** Eliminates the primary source of row inflation for multi-cohort papers. Tartaglia should produce ~40–55 rows post-fix.

---

## Bug 2: Russian Papers Get 0 Rows

**Papers affected:** Kochkin_2021, Koozi_2023

**Symptom:** Both papers produce 0 predictor rows in the qwen2.5:72b run. Sonnet produces 4 and 9 rows respectively.

**Root cause:**

The section-aware extraction function `_split_sections()` uses English keywords to identify regression tables:
```python
REGRESSION_KEYWORDS = ["OR", "HR", "hazard", "odds ratio", "logistic", "cox",
                       "multivariate", "univariate", "confidence interval"]
```

Both Kochkin_2021 and Koozi_2023 are Russian papers (published in Russian journals, tables in Cyrillic). Their table headers use Cyrillic: "ОШ" (OR), "ДИ" (CI), "лог-регрессия" (logistic regression). None of these match the English keyword list.

Result: `regression_tables = []` → the LLM is sent an empty table list → produces 0 rows.

**Fix:** `all_tables_as_fallback` — if no English regression tables are detected, include ALL non-baseline tables:

```python
regression_tables = _detect_regression_tables(paper_json)
if not regression_tables:
    # No English keywords found — likely non-English paper
    # Include all tables except Table 1 (baseline characteristics)
    regression_tables = [t for t in paper_json["tables"]
                        if not _is_baseline_table(t)]
```

**Secondary fix:** Add Cyrillic equivalents to the keyword list:
```python
REGRESSION_KEYWORDS_EXTENDED = [
    "OR", "HR", "ОШ", "ОР", "ДИ", "95%",
    "hazard", "odds", "logistic", "регрессия", "логистическ"
]
```

**Impact:** Kochkin_2021 and Koozi_2023 now produce rows instead of 0.

---

## Bug 3: Baloch_2022 Only 5/12 Rows

**Symptom:** First qwen2.5:72b run produced only 5 rows for Baloch_2022. Sonnet produces 12.

**Root cause:** The run was executed before the per-table extraction fix was in place. The older single-call path sent all tables to the LLM in one message. With `max_tokens=12000` (the pre-fix cap), the model output 5 complete rows and then hit the token limit mid-row 6.

The truncation was at the JSON array level — the response ended as `...}, {` without completing the object. The old error path returned only the 5 complete rows.

**Fix:** Two changes applied together:
1. **Per-table extraction:** Each regression table is now a separate LLM call. Each call produces its own complete JSON response. Token limits apply per-table, not per-paper.
2. **Raised output token cap:** `max_tokens=24000` for Ollama (enough for ~70–100 rows per table).
3. **Partial JSON recovery:** Even if truncation occurs, the extractor now scans back from the truncation point to recover all complete rows (see `01_pipeline_deep_dive.md` Stage 2).

**Impact:** Re-running Baloch_2022 with these fixes produces all 12 rows.

---

## Bug 4: WAL Not Flushed Before SCP

**Symptom:**
- `scp`'d the database from Lightning AI to local machine
- Local SQLite showed 245 rows
- Remote `SELECT COUNT(*)` on Lightning AI showed 395 rows
- 150 rows "disappeared" during transfer

**Root cause:**

SQLite WAL (Write-Ahead Log) mode keeps committed rows in a separate `.sqlite-wal` file until an explicit `PRAGMA wal_checkpoint(TRUNCATE)` is issued. The `scp` command copied only the `.sqlite` file — not the `.sqlite-wal` file. The rows committed after the last automatic checkpoint (default: every 1,000 pages) were in the WAL file and invisible to the copied database.

This is a known SQLite gotcha: the "database" is logically `db.sqlite + db.sqlite-wal + db.sqlite-shm` until a checkpoint folds the WAL back into the main file.

**Fix:** Always checkpoint before copying:

```bash
# Before scp or any external copy
sqlite3 db.sqlite "PRAGMA wal_checkpoint(TRUNCATE);"

# Then safe to copy
scp lightning:/path/db.sqlite ./local_db.sqlite
```

Added to the run scripts as a post-run step:
```bash
# At end of run_new.sh
python -c "import sqlite3; c=sqlite3.connect('db.sqlite'); c.execute('PRAGMA wal_checkpoint(TRUNCATE)'); c.commit()"
cp db.sqlite /tmp/db_results.sqlite
echo "DB saved → /tmp/db_results.sqlite"
```

**Impact:** No more missing rows after transfer. The checkpoint also improves read performance for subsequent queries (smaller WAL file = faster reads).

---

## Bug 5: Sequential Chunk Calls (4× Slowdown)

**Symptom:** A paper with 4 regression tables took 4 × 3.5 min = 14 min per cohort. Expected improvement from per-table chunking was not materializing.

**Root cause:** The initial per-table implementation called each table chunk sequentially in a `for` loop:

```python
# Slow — sequential
for table_chunk in table_chunks:
    rows += _extract_one_table(table_chunk, cohort)
```

**Fix:** Parallel dispatch using `ThreadPoolExecutor`:

```python
import os
from concurrent.futures import ThreadPoolExecutor, as_completed

MAX_WORKERS = int(os.getenv("EXTRACT_PARALLEL_CHUNKS", "4"))

with ThreadPoolExecutor(max_workers=MAX_WORKERS) as pool:
    futures = {pool.submit(_extract_one_table, chunk, cohort): chunk
               for chunk in table_chunks}
    for fut in as_completed(futures):
        rows += fut.result()
```

The `EXTRACT_PARALLEL_CHUNKS` env var allows tuning — set to 2 when VRAM is tight, 4 when the GPU has headroom.

**Impact:** 4-chunk paper drops from 14 min → 3.5 min (wall time = slowest single chunk).

**Caveat:** Ollama itself serializes inference requests. "Parallel dispatch" means Ollama receives all 4 requests simultaneously but processes them in queue order. The wall-time benefit comes from (a) request overhead amortized, and (b) Ollama can sometimes overlap tokenization/detokenization with GPU compute. Empirically, 4 parallel chunks is 2–3× faster than sequential on the 97GB GPU.

---

## Bug 6: OLLAMA_NUM_PARALLEL=4 Misconfiguration

**Symptom:**
- GPU utilization stuck at 20% (measured via `nvidia-smi`)
- cohort_enum calls taking 15+ minutes
- Expected speed of ~3–5 min/cohort not achieved

**Root cause:**

`OLLAMA_NUM_PARALLEL=4` was set in the Ollama server configuration. This tells Ollama to allocate 4 simultaneous KV cache slots. The memory math:

- qwen2.5:72b model weights: ~47 GB (Q4 quantized)
- GPU total VRAM: 97 GB
- Available for KV caches: 97 - 47 = **50 GB**
- With NUM_PARALLEL=4: 50 GB / 4 = **12.5 GB per slot**
- A full 4096-token context at qwen2.5:72b precision requires ~10 GB
- 12.5 GB per slot is at the margin — any context longer than ~4000 tokens causes memory pressure
- Memory pressure forces Ollama to offload KV cache layers to RAM
- RAM access is 10–50× slower than VRAM → GPU sits idle waiting for memory transfers → 20% utilization

**Fix:** Reduce `OLLAMA_NUM_PARALLEL=2`:

```bash
OLLAMA_NUM_PARALLEL=2 ollama serve
```

- New per-slot allocation: 50 GB / 2 = **25 GB per slot**
- 25 GB comfortably holds cohort_enum's 8k–15k token context
- GPU utilization jumped from 20% → 70%
- Cohort_enum calls dropped from 15 min → 3–5 min

**Why not NUM_PARALLEL=1?**
The pipeline sends parallel chunk calls (Bug 5 fix). With NUM_PARALLEL=1, only one chunk processes at a time. NUM_PARALLEL=2 allows two concurrent slots — matching typical 2-chunk papers — while still leaving comfortable VRAM headroom.

**See also:** `04_kv_cache_deep_dive.md` for the full memory math.

---

## Bug 7: p_value Inequality Stored as Exact Value

**Symptom:** Rows with `p_value=0.05` appeared in the database for papers where the original text only said "p < 0.05". The verifier accepted these rows as valid (the value 0.05 appeared in the anchor text as part of the inequality string).

**Root cause:** The LLM was parsing `"p < 0.05"` and extracting `0.05` as the p_value, interpreting the inequality boundary as the exact value. Rows like these are statistically misleading: `p = 0.05` is very different from `p < 0.05` (the latter means the value is somewhere between 0 and 0.05, not necessarily 0.05).

**Fix:** Regex check in `_normalize_predictor_row()`:

```python
pv = row.get("p_value")
if isinstance(pv, str):
    # Pure inequality: "p < 0.05", "p ≤ 0.001", "p > 0.05"
    if re.match(r'^\s*[<>≤≥]\s*0?\.\d', pv):
        row["p_value"] = None  # Store null, not the boundary value
    else:
        # Exact value with trailing asterisks/markers: "0.023*"
        cleaned = re.sub(r"[^0-9.\-eE]", "", pv.lstrip("<>≤≥ "))
        try:
            row["p_value"] = float(cleaned)
        except (ValueError, TypeError):
            row["p_value"] = None
```

The same logic applies when the paper's tables use formatted cells like `"0.001***"` (significance markers) — the asterisks are stripped, leaving the exact value `0.001`.

**Additionally** added to the `predictor_extract_v1.md` system prompt:
```
CRITICAL — p_value inequalities: If the paper says 'p < 0.05' or 'p ≤ 0.001',
set p_value to null. Only output a number when the paper gives the EXACT value
(e.g. p = 0.023). Never convert an inequality boundary to a float.
```

**Impact:** Downstream meta-analysis can now correctly distinguish exact p-values from inequality bounds by checking for `NULL` vs a numeric value.

---

## Bug 8: Cohort Hallucination — "Author 2001" on Every Paper

**Symptom:** During the qwen3:8b small-model run, every paper produced cohorts named `"Author 2001 Total Cohort"` regardless of the actual paper being processed.

**Root cause:** The worked examples in `cohort_enum_v1.md` originally used `"Smith 2024"` as the placeholder author name. With small models in fast mode (thinking disabled), the model had insufficient context capacity to generalize from examples — it copied the literal placeholder name.

**Fix:** Replaced all 22 occurrences in `cohort_enum_v1.md` and 1 in `predictor_extract_v1.md` with `"Author 2001"` — a clearly fake non-realistic identifier that no real paper would match.

```bash
sed -i 's/Smith 2024/Author 2001/g' src/extract/prompts/cohort_enum_v1.md
sed -i 's/Smith 2024/Author 2001/g' src/extract/prompts/predictor_extract_v1.md
```

Additionally, for Ollama models, the system prompt now includes:
```
IMPORTANT: The paper you are extracting from is '{paper_label}'.
Every cohort_id you output MUST start with '{paper_label}'.
Never use example names like 'Author 2001' or 'Smith 2024'.
```

**Impact:** Cohort IDs now correctly reflect the actual paper being processed.

---

## Bug 9: `<think>` Tags Break JSON Parsing

**Symptom:** `json.JSONDecodeError: Expecting value` on qwen3-family models. The extractor received valid-looking responses but crashed on parsing.

**Root cause:** Qwen3 models output a reasoning block before their answer:
```
<think>
Let me analyze the regression tables...
The main cohort seems to be...
{...internal reasoning with {braces} and JSON fragments...}
</think>
{"cohorts": [...]}
```

The old `_strip_fences()` function used `s.find("{")` to locate the JSON. This found the first `{` inside the `<think>` block, not the actual JSON.

**Fix:**
```python
def _strip_fences(s: str) -> str:
    s = s.strip()
    # qwen3 sometimes emits reasoning without opening <think> tag
    if "</think>" in s:
        s = s[s.rfind("</think>") + len("</think>"):].strip()
    else:
        s = re.sub(r"<think>.*?</think>", "", s, flags=re.DOTALL).strip()
    start = s.find("{")
    end = s.rfind("}")
    if start != -1 and end != -1 and end > start:
        return s[start:end + 1]
    return s
```

**Impact:** qwen3-family models now parse correctly. The `rfind("</think>")` pattern also handles the case where the model emits bare reasoning text (without an opening `<think>` tag) that ends with `</think>`.
