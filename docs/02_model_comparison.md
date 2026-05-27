# Model Comparison

## Three Model Tiers

The pipeline has been run with three distinct LLM configurations, each representing a different trade-off between cost, speed, quality, and infrastructure complexity.

| Attribute | claude-sonnet-4.5 (API) | qwen3:8b + llama3.1:8b (Ollama) | qwen2.5:72b (Lightning AI GPU) |
|---|---|---|---|
| **Provider** | OpenRouter → Anthropic API | Local Ollama (CPU/small GPU) | Local Ollama (97GB VRAM GPU) |
| **Papers completed** | 30 | 26 | 7 (ongoing) |
| **Total rows** | 2927 | 1084 | 549+ |
| **Speed** | ~10s per paper | ~5 min per paper | ~13 min per cohort |
| **Cost** | ~$0.15/paper (~$4.50 total) | GPU/CPU electricity | GPU cloud instance time |
| **Context window** | 200k tokens | 16k–32k tokens | 128k tokens |
| **JSON compliance** | Native structured outputs | Requires normalizer | Mostly compliant |
| **Quality tier** | Gold standard | Baseline | High quality |

---

## Tier 1: claude-sonnet-4.5 (API) — Gold Standard

**Configuration:** `LLM_PROVIDER=openrouter`, `MODEL_EXTRACT=anthropic/claude-sonnet-4-5`

**Why it's the gold standard:**

- 200k token context window means every paper fits without any chunking or filtering
- Native structured JSON output (no normalizer needed for field names)
- Extremely fast: a 26-paper full run completes in under 45 minutes
- Per-table extraction via parallel `ThreadPoolExecutor` calls makes it even faster

**Total output:** 2,927 predictor rows across 30 papers, including the 4 held-out test papers. This database is the reference for all quality comparisons.

**Prompt caching:** The system prompt is cached via `anthropic_beta: "prompt-caching-2024-07-31"`. Each paper's extraction re-uses the cached system prompt tokens, reducing cost by ~60%.

---

## Tier 2: Small 8b/9b Models (Ollama Local) — Baseline

**Models tried:** `qwen3:8b`, `qwen3.5:9b`, `llama3.1:8b`, `gemma4:31b`

**Configuration:** `LLM_PROVIDER=ollama`, local Ollama server at `localhost:11434`

**Results (best run — Gemma4:31b on 96GB GPU):**

| Paper | Sonnet rows | Gemma4 rows | Notes |
|---|---|---|---|
| Baloch_2022 | 17 | 17 | Identical |
| Besen_2016 | 122 | 122 | Both models over-split cohorts |
| Bidart_2024 | 50 | 50 | Identical |
| Cao_2021 | 10 | 5 | Fewer rows |
| Chen_2021 | 11 | 22 | Gemma: fewer cohorts but more rows |
| Cilloniz_2019 | 78 | 44 | Both over-split |
| Holanda_2020 | 23 | 13 | Gemma missed cohorts |
| Luo_2022 | 35 | 104 | **Gemma correct** — 4 cohorts vs Sonnet's 2 |
| Roh_2019 | 58 | 80 | Gemma extracted more rows |
| **TOTAL (26 papers)** | **1,084** | **1,166** | Gemma +8% rows overall |

**Why small 8b/9b models underperform:**

1. **Context limits:** 16k–32k token context windows cannot fit a full paper. The pipeline must truncate, and truncated context means missed tables.

2. **Hallucination without chunking:** When presented with multiple regression tables at once, small models confuse columns across tables. They may copy a value from Table 3 into a Table 2 row, producing numeric contradictions caught by the verifier.

3. **JSON schema non-compliance:** Models use wrong field names (`cohort` instead of `cohort_id`, `predictor` instead of `predictors`, `source_span` instead of `anchor`). The `_normalize_cohort_enum()` and `_normalize_predictor_row()` functions handle ~15 known alias variants, but unusual departures still fail.

4. **p-value formatting:** Small models write `"0.001*"` (with asterisk) or `"< 0.05"` as the `p_value` float field. The normalizer strips these, but the pattern adds fragility.

5. **Thinking mode blowup:** Qwen3 models in "thinking" mode generate 20k–27k reasoning tokens on confused prompts. At 30 tokens/second, one confused call can take 15+ minutes. Solved by passing `think: false` in the Ollama API body.

---

## Tier 3: qwen2.5:72b (Lightning AI 97GB GPU) — High Quality

**Configuration:** `LLM_PROVIDER=ollama`, `MODEL_EXTRACT=qwen2.5:72b`, 97GB VRAM GPU on Lightning AI cloud

**Why qwen2.5:72b is better than the 8b models:**

1. **Parameter count:** 72B parameters vs 8B. More capacity for medical terminology, complex table structures, and multi-step chain-of-thought reasoning.

2. **Per-table chunking:** Each regression table is extracted independently. A paper with 4 regression tables gets 4 separate LLM calls. This eliminates cross-table hallucination and reduces KV cache pressure per call.

3. **128k context:** Unlike 8b models, qwen2.5:72b can hold the full paper (29k–57k chars) plus system prompt plus output buffer without truncation.

4. **Better JSON compliance:** 72B models reliably follow the JSON schema. The normalizer is still active but fires rarely.

**Quality ratios vs. Sonnet (rows extracted / Sonnet rows):**

| Paper | qwen2.5:72b rows | Sonnet rows | Ratio |
|---|---|---|---|
| Li_2024 | 8 (from memory) | ~4.4 estimated | **1.82×** |
| Tang_2025 | 12 | 11 | **1.10×** |
| Tartaglia_2021 | 160 | 39 | **4.1× (inflated — see below)** |
| Holanda_2020 | ~136 | ~23 | **~5.9× (inflated)** |
| Varga_2024 | ~47 | ~47 | **~1.0×** |
| Suttapanit_2022 | ~30 | ~30 | **~1.0×** |

---

## Deep Dive: Tartaglia_2021 — 160 Rows vs Sonnet's 39

**Symptom:** qwen2.5:72b extracted 160 rows for Tartaglia_2021. Sonnet extracted 39. A 4× inflation like this could mean:
- (a) The model hallucinated values, **OR**
- (b) A systematic duplication bug

**Root cause analysis — it is NOT hallucination:**

After manual inspection, the 160 rows were found to contain values that exactly match the paper's tables. The same rows simply appeared 3–4 times with different `cohort_id` labels.

**Actual root cause:** Cross-cohort table leakage. The paper has 3 cohorts. The `_run_predictor_extract_per_table()` function was sending **all regression tables to every cohort** without filtering by cohort scope. Result: 3 cohorts × ~53 rows/cohort = ~160 rows, all numerically correct but 2/3 duplicates.

This was identified as the primary bug to fix (see `03_bugs_and_fixes.md` Bug 1). The fix is:
1. **COHORT SCOPE RULE** injected into the system prompt: only emit rows whose anchor text is from the section/table reporting this specific cohort
2. **Post-merge dedup** on `(predictor, outcome, effect_type, effect_value)` to catch residual leakage

**After the fix (projected):** Tartaglia_2021 should produce ~40–55 rows, matching Sonnet's 39.

---

## Cohort Detection Accuracy (5 Papers Manually Verified)

| Paper | Sonnet verdict | Gemma4 verdict | Ground truth |
|---|---|---|---|
| Luo_2022 | ❌ 2 cohorts (under-split) | ✅ 4 cohorts | 4 cohorts (Total + 3 HCT groups) |
| Chen_2021 | ✅ 3 cohorts (phosphate subgroups) | ❌ 1 cohort | ~7 cohorts |
| Besen_2016 | ❌ 6 cohorts (over-split) | ❌ 7 cohorts | 3 Sepsis-3 categories |
| Wang_2020 | ❌ 3 cohorts | ❌ 8 cohorts | 2 cohorts (Sepsis vs Non-sepsis) |
| Cilloniz_2019 | ❌ 6 cohorts (over-split) | ❌ 5 cohorts | 2 cohorts (with/without sepsis) |

**Pattern:** Cohort over-splitting is a systematic failure for both models on papers where the distinction between "enrolled cohort" and "analytical subgroup" is subtle. The prompt includes explicit negative examples ("do NOT emit survivors vs non-survivors as separate cohorts") but complex papers with many subgroups still trip the model.

This is a **prompt-level problem**, not a model-level problem — the same failure occurs with both Sonnet and Gemma4.

---

## Cost and Speed Summary

| Configuration | 26-paper run cost | 26-paper wall time |
|---|---|---|
| claude-sonnet-4.5 API | ~$4–$5 | ~45 min |
| qwen3:8b Ollama (local CPU) | electricity only | ~8–12 hrs |
| Gemma4:31b on 96GB GPU | GPU instance time | ~8 hrs |
| qwen2.5:72b on 97GB GPU | GPU instance time | ~3–5 days (est.) |

The API approach is dramatically faster and cheaper for one-time runs. The GPU approach is valuable when:
- API budget is constrained
- The volume of calls exceeds API rate limits
- Experimenting with newer open-weight models not yet on OpenRouter
