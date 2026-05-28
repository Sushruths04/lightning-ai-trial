# Qwen 2.5-72B vs Claude Sonnet — Extraction Results

## Setup

| | Claude Sonnet | Qwen 2.5-72B |
|---|---|---|
| Provider | Anthropic API | Ollama (Lightning AI A100 80GB) |
| Model ID | `anthropic/claude-sonnet-4.5` | `qwen2.5:72b` |
| Papers run | 30 | 21 |
| Total rows extracted | 2,642 | 1,764 |
| Total cohorts | 87 | 72 |

---

## Row Quality (Verifier Scores)

The verifier checks every extracted row: anchor text must be verbatim in the paper, numbers must be consistent, fields must be complete.

| Metric | Claude Sonnet | Qwen 2.5-72B |
|---|---|---|
| Avg verifier score | 0.834 | **0.950** |
| OK rate | 70.6% | **91.2%** |
| Partial rate | 21.4% | 8.3% |
| Reject rate | **9.7%** | 0.9% |

Qwen's row-level extraction quality is meaningfully better — higher scores, 10× lower reject rate.

---

## Paper-by-Paper Comparison (21 overlapping papers)

| Paper | S.cohorts | S.rows | S.score | S.ok% | Q.cohorts | Q.rows | Q.score | Q.ok% | Winner |
|---|---|---|---|---|---|---|---|---|---|
| Baloch_2022 | 1 | 12 | 0.85 | 83% | 1 | 5 | 0.92 | 80% | Qwen |
| Besen_2016 | 7 | 500 | 0.97 | 95% | 7 | 219 | 0.99 | 97% | Qwen |
| Bidart_2024 | 1 | 62 | 0.99 | 98% | 5 | 117 | 0.93 | 87% | Sonnet |
| Cao_2021 | 3 | 66 | 1.00 | 100% | 3 | 30 | 1.00 | 100% | Tie |
| Chen_2021 | 16 | 420 | 0.50 | 22% | 8 | 101 | 0.80 | 58% | Qwen |
| Holanda_2020 | 1 | 25 | 0.94 | 84% | 5 | 136 | 0.97 | 100% | ⚠ See note |
| Li_2020 | 1 | 30 | 0.63 | 27% | 3 | 47 | 0.95 | 100% | ⚠ See note |
| Li_2024 | 1 | 44 | 0.50 | 0% | 5 | 80 | 0.91 | 81% | ⚠ See note |
| Liu_2019 | 1 | 51 | 0.57 | 14% | 3 | 114 | 0.93 | 86% | Qwen |
| Luo_2022 | 4 | 134 | 0.91 | 84% | 4 | 30 | 0.95 | 97% | Qwen |
| Park_2022 | 1 | 58 | 0.92 | 86% | 3 | 153 | 0.98 | 99% | Qwen |
| Ren_2022 | 3 | 125 | 1.00 | 100% | 2 | 46 | 1.00 | 100% | Sonnet |
| Roh_2019 | 1 | 36 | 0.98 | 97% | 3 | 36 | 0.94 | 92% | Sonnet |
| Schlapbach_2018 | 1 | 68 | 0.92 | 84% | 2 | 66 | 1.00 | 100% | Qwen |
| Suttapanit_2022 | 1 | 66 | 0.78 | 48% | 1 | 26 | 0.81 | 73% | Qwen |
| Tang_2025 | 5 | 111 | 0.64 | 19% | 5 | 122 | 0.94 | 95% | Qwen |
| Tartaglia_2021 | 1 | 39 | 0.98 | 92% | 3 | 160 | 0.99 | 98% | Qwen |
| Todi_2024 | 3 | 205 | 0.99 | 96% | 3 | 186 | 0.93 | 81% | Sonnet |
| Varga_2024 | 1 | 25 | 0.89 | 72% | 1 | 20 | 0.99 | 100% | Qwen |
| Wen_2019 | 3 | 75 | 0.98 | 97% | 1 | 5 | 1.00 | 100% | ⚠ See note |
| Zhang_2019 | 3 | 82 | 0.89 | 77% | 4 | 65 | 0.99 | 97% | Qwen |

**Head-to-head: Qwen wins 14, Sonnet wins 4, Tie 1, Needs review 4**

---

## ⚠ Cohort Hallucination — Verified Papers

When manually verified against source PDFs, Qwen invented cohorts in 4 papers by converting regression variables and measurement timepoints into patient groups.

### Holanda_2020
- Sonnet: 1 cohort (Total, n=155) — **correct**
- Qwen: 5 cohorts — **4 are hallucinated**
  - ❌ "Lactate > 2mmol/L subgroup" — this is a risk factor (RR=4.60) in multivariate regression, not a patient group
  - ❌ "Vasopressors subgroup" — same, a regression variable (RR=17.32)
  - ❌ "SOFA > 2 subgroup" — same, a regression variable
  - ❌ "Septic Shock at Admission subgroup" — same, an outcome variable

### Li_2024
- Sonnet: 1 cohort (Total, n=209) — partially correct (missed survivor split)
- Qwen: 5 cohorts — **2 are hallucinated**
  - ✅ Total Cohort (n=209)
  - ✅ Survivor Group / Non-Survivor Group
  - ❌ "SIC-d2 Cohort" — day 2 is a measurement timepoint, not a cohort
  - ❌ "SIC-d4 Cohort" — same

### Li_2020
- Sonnet: 1 cohort — **missed the CR-Kp subgroup (real)**
- Qwen: 3 cohorts — **1 hallucinated**
  - ✅ Total Cohort (n=146)
  - ✅ CR-Kp Subgroup (n=71) — real, confirmed in text
  - ❌ "High/Medium-risk Group" — model-predicted risk strata, not actual patient divisions

### Bidart_2024
- Sonnet: 1 cohort — **missed 3 real subgroups**
- Qwen: 5 cohorts — **1 hallucinated, 1 minor error**
  - ✅ Total Cohort (n=665), Positive Blood Cultures (n=98), Severity=1pt (n=356)
  - ⚠ qSOFA≥2: correct subgroup but n=391 not 390 (minor)
  - ❌ "ICU Admission subgroup" — only a vague outcome mention, not a defined subgroup

---

## Root Cause of Hallucinations

The verifier checks that `anchor_text` is verbatim in the paper. It does **not** check whether the extracted entity is a true patient cohort vs a regression variable or timepoint. Qwen picks up real sentences about risk factors and labels them as cohorts. The anchor passes verification because the text is real — but the semantic interpretation is wrong.

**Fix needed:** Add a cohort-validity check to the verifier prompt asking whether the entity appears in the study design/methods as a defined patient group.

---

## Papers Still Not Run by Qwen (9 papers)

These are in the Sonnet DB but Qwen has not processed them:

| Paper | Sonnet cohorts | Sonnet rows |
|---|---|---|
| Cilloniz_2019 | 3 | 34 |
| Gai_2022 | 1 | 16 |
| Kochkin_2021 | 1 | 18 |
| Koozi_2023 | 1 | 37 |
| Kozlov_2022 | 2 | 12 |
| Seymour_2016 | 10 | 65 |
| Wang_2020 | 6 | 138 |
| Wang_2023 | 2 | 46 |
| Zhang_2021 | 2 | 42 |

---

## What to Say When Presenting

**What went well:**
- Qwen 2.5-72B extracts individual predictor rows with higher quality than Sonnet (score 0.95 vs 0.83, reject rate 0.9% vs 9.7%)
- On papers with clear table structure, Qwen is more accurate and more complete
- Pipeline fixes (multi-cohort detection, parallel chunking, section-aware context) genuinely improved output quality over earlier runs

**What needs caveats:**
- Cohort detection in papers heavy on subgroup/regression analysis is unreliable — the model over-generates cohorts from risk factors
- 9 papers still need to be run through Qwen
- The verifier needs a semantic cohort-validity check before results can be fully trusted

**Honest comparison conclusion:**
Qwen 2.5-72B is a viable extraction model for row-level data quality, but requires a stronger verifier for cohort identification. Sonnet is more conservative and misses fewer cohorts in simpler papers, but underperforms on papers with complex multi-cohort designs. Neither model is ready to publish without manual spot-checking.
