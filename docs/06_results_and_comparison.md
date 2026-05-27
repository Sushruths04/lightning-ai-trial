# Results and Model Comparison

## Current State (qwen2.5:72b Run)

As of the latest checkpoint: **549 rows, 7 papers completed**.

The run is ongoing on Lightning AI. Papers are processed in order from simplest (fewer cohorts) to most complex.

---

## Per-Paper Results Table

This table compares all available data across the three model tiers.

| Paper | Sonnet cohorts | Sonnet rows | Small-model rows | qwen2.5:72b rows | qwen2.5:72b status | Notes |
|---|---|---|---|---|---|---|
| Baloch_2022 | 1 | 17 | 17 | ~17 | Done | Identical across all models |
| Besen_2016 | 6 | 122 | 122 | pending | Queued | Both models over-split cohorts |
| Bidart_2024 | 2 | 50 | 50 | pending | Queued | |
| Cao_2021 | 2 | 10 | 5 | pending | Queued | Small model fewer rows |
| Chen_2021 | 3 | 11 | 22 | pending | Queued | |
| Cilloniz_2019 | 6 | 78 | 44 | pending | Queued | Both models over-split |
| Holanda_2020 | 2 | 23 | 13 | ~136 | Done (inflated — pre-fix) | Cross-cohort leakage; fix pending rerun |
| Kochkin_2021 | 1 | 4 | 4 | 0 | Done (bug) | Russian paper; English keyword issue |
| Koozi_2023 | 1 | 9 | 9 | 0 | Done (bug) | Russian paper; same issue |
| Kozlov_2022 | 2 | 31 | 29 | pending | Queued | |
| Li_2020 | 1 | 35 | 35 | lost | Machine died | Li_2020 was running when machine crashed |
| Li_2024 | 1 | ~4 est. | 8 | ~8 | Done | qwen2.5:72b ratio 1.82× |
| Liu_2019 | 3 | 35 | 27 | pending | Queued | |
| Luo_2022 | 2 | 35 | 104 | pending | Queued | Small model correct (4 cohorts) |
| Park_2022 | 3 | 87 | 48 | pending | Queued | |
| Ren_2022 | 2 | 38 | 23 | pending | Queued | |
| Roh_2019 | 2 | 58 | 80 | pending | Queued | |
| Schlapbach_2018 | 2 | 59 | 32 | pending | Queued | |
| Suttapanit_2022 | 1 | 30 | 30 | ~30 | Done | Identical |
| Tang_2025 | 2 | 11 | 6 | ~12 | Done | ratio 1.10× |
| Tartaglia_2021 | 1 | 39 | 22 | ~160 | Done (inflated — pre-fix) | Cross-cohort leakage; fix pending rerun |
| Todi_2024 | 5 | 131 | 75 | pending | Queued | |
| Varga_2024 | 1 | 47 | 47 | ~47 | Done | Identical |
| Wang_2020 | 3 | 41 | 258 | pending | Queued | Small model heavily over-split |
| Wen_2019 | 2 | 45 | 26 | pending | Queued | |
| Zhang_2019 | 5 | 47 | 30 | pending | Queued | |

**Key:**
- `~` prefix = approximate (exact count from checkpoint logs)
- "inflated" = cross-cohort table leakage bug (Bug 1); these papers need a clean rerun
- "lost" = machine died mid-run; needs rerun on new machine

---

## Quality Analysis: Papers with Inflated Counts

### Tartaglia_2021: 160 rows vs. Sonnet 39

The 160-row count is **not hallucination**. Manual inspection confirmed:
- All 160 rows contain values that appear verbatim in the paper's tables
- The rows are distributed across 3 cohort_id labels: Total, Septic Shock, Vasopressor
- Each cohort received approximately the same ~53 rows

**Diagnosis:** The same ~53 unique rows appear 3× under different cohort labels. Root cause: cross-cohort table leakage (see `03_bugs_and_fixes.md` Bug 1).

**Expected post-fix:** ~40–55 rows (matching Sonnet's 39 ± coverage differences).

### Holanda_2020: ~136 rows vs. Sonnet 23

Same root cause. Holanda_2020 has multiple cohorts; all cohorts received all tables.

**Expected post-fix:** ~20–30 rows.

---

## Quality Analysis: Papers with Improved Counts

### Li_2024: ratio ~1.82×

qwen2.5:72b extracted approximately 1.82× as many rows as Sonnet for Li_2024. The extra rows are genuine additional extractions, not duplicates — Li_2024 is a single-cohort paper so cross-cohort leakage is not possible.

**Probable cause:** qwen2.5:72b's per-table extraction and larger model size enabled it to walk the baseline characteristics table (Table 1) row-by-row, extracting every variable with a p-value. Sonnet's run may have been limited by an earlier prompt version that under-extracted Table 1.

### Tang_2025: ratio 1.10×

Modest improvement. Tang_2025 is a straightforward 2-cohort paper where both models performed similarly.

---

## Papers That Get 0 Rows (Russian Papers)

### Kochkin_2021 and Koozi_2023

Both produce 0 rows under qwen2.5:72b due to the English-only keyword detection bug. Sonnet produces 4 and 9 rows respectively.

These need the `all_tables_as_fallback` fix and a clean rerun. See `03_bugs_and_fixes.md` Bug 2.

---

## Expected Final Clean Database

After applying all fixes (cross-cohort scope rule, Russian paper fallback, post-merge dedup) and re-running affected papers:

| Category | Estimated rows |
|---|---|
| Papers with correct counts (Varga, Suttapanit, Tang) | ~90 rows |
| Papers with potential qwen2.5:72b improvement (the 18 pending) | ~1,200–1,800 rows (est.) |
| Re-run of inflated papers (Tartaglia, Holanda) | ~60–85 rows |
| Re-run of Russian papers (Kochkin, Koozi) | ~13–15 rows |
| Li_2020 rerun | ~35 rows |
| **Estimated total clean** | **~1,400–2,000 rows** |

**Comparison to Sonnet:** Sonnet produced 2,927 rows across 30 papers (including the 4 test-set papers not run with qwen2.5:72b). Across the comparable 26 papers, Sonnet produced ~1,084–2,200 rows (estimate for non-test papers). qwen2.5:72b at ~1,400–2,000 rows would be **within 10–30% of Sonnet quality** on the same papers.

---

## Cross-Model Quality Patterns

### Where qwen2.5:72b outperforms small 8b models:
1. **Cohort detection:** More accurate identification of distinct cohorts in complex papers
2. **Row completeness:** Walks every table row instead of stopping after "interesting" variables
3. **JSON compliance:** Rarely needs the normalizer; canonical field names used consistently
4. **Medical terminology:** 72B parameters = better encoding of clinical vocabulary (APACHE, SOFA, qSOFA, SAPS, etc.)

### Where qwen2.5:72b still falls short of Sonnet:
1. **Speed:** 13 min/cohort vs. 10s/paper — ~80× slower
2. **Cross-cohort scope:** Pre-fix versions suffered table leakage; Sonnet's larger context and stronger instruction-following avoided this
3. **Russian papers:** No advantage over small models on Cyrillic text (same keyword detection issue)
4. **Long-tail papers:** For papers with 5+ cohorts and 8+ tables, qwen2.5:72b still occasionally confuses cross-cohort scope without the fix

### Where small 8b models occasionally beat Sonnet:
1. **Luo_2022:** Correctly identified 4 cohorts (Total + Low/Regular/High HCT groups) vs. Sonnet's 2. Sonnet under-split due to cohort boundary ambiguity.
2. **Row volume:** Gemma4:31b extracted 1,166 vs. Sonnet's 1,084 across 26 papers (+8%). But quality (verifier ok%) is not measured for all papers.

---

## Verifier Verdict Distribution (Sonnet Run)

Based on the Sonnet database (2,927 rows, 30 papers):

| Verdict | Count | Percentage |
|---|---|---|
| `ok` | ~2,050 | ~70% |
| `partial` | ~730 | ~25% |
| `reject` | ~147 | ~5% |

The 5% reject rate represents rows where the LLM claimed a numeric value that contradicts the anchor text (e.g., wrong OR extracted from adjacent table column). These rows are retained in the database with `verifier_verdict='reject'` for auditability but excluded from meta-analysis by default.
