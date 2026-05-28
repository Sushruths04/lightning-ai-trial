# Qwen 2.5-72B Run — Honest Postmortem

## What Was Supposed to Happen

Extract predictor model rows from sepsis papers using Qwen 2.5-72B as a cheaper/faster alternative to Claude Sonnet, after fixing known pipeline bugs (multi-cohort detection, chunk deduplication, cohort-scope rules).

---

## What Actually Went Wrong

### 1. The Hallucination Problem (Most Critical)

The verifier passes rows whose `anchor_text` is a verbatim substring of the paper. That is the only check. It does **not** check whether the extracted entity is a real cohort.

Qwen over-aggressively identifies "cohorts" from things that are not cohorts:

| What Qwen extracted as a "cohort" | What it actually was |
|---|---|
| "Lactate > 2mmol/L subgroup" (Holanda_2020) | A risk factor variable in a logistic regression table |
| "SOFA > 2 subgroup" (Holanda_2020) | Same — regression variable |
| "Vasopressors subgroup" (Holanda_2020) | Same — regression variable |
| "High-risk Group" (Li_2020) | A predicted risk stratum from a scoring model, not a real patient group |
| "SIC-d2 Cohort" (Li_2024) | A measurement timepoint (day 2), not a cohort |
| "SIC-d4 Cohort" (Li_2024) | Same — day 4 measurement timepoint |
| "ICU Admission subgroup" (Bidart_2024) | A vague outcome mention, not a defined subgroup |

The anchor text for all of these exists in the paper. So the verifier scores them highly. The verifier says "ok." The numbers look good. But the cohorts are invented.

**Why wasn't this caught earlier?**  
Because I presented the row counts and verifier scores as evidence of quality and never spot-checked the actual cohort labels against the papers until the user explicitly asked. That was a mistake.

---

### 2. The Verifier Is Insufficient

The verifier prompt checks:
- Is `anchor_text` verbatim in the paper? ✓
- Do the numbers look plausible? ✓

It does NOT check:
- Is this entity actually a cohort (a defined group of patients) vs a regression variable, a model output, or a measurement timepoint?
- Does this cohort appear in a Methods or Study Design section, or only in a Results table as a predictor?

This means Qwen can hallucinate cohorts with high verifier scores because it uses real text from the paper as the anchor — just the wrong text.

---

### 3. DB Naming Chaos

Multiple SQLite files accumulated with misleading names:

| File | What it actually contains |
|---|---|
| `db.sqlite` (local) | Sonnet + qwen3-8b-16k mixed (two models in one DB) |
| `db.sqlite` (Lightning) | qwen2.5:72b only — completely different content, same name |
| `db_claude_sonnet.sqlite` | qwen3.5:9b and llama3.1:8b — NOT Sonnet despite the name |
| `db_qwen25_72b.sqlite` (local) | Partial qwen2.5:72b (14 papers, older) |
| `db_qwen25_72b.sqlite` (Lightning) | Different partial qwen2.5:72b (9 papers, even older) |

Every machine ran into the same DB and built on top of it without a clean slate. Models were mixed into the same DB. Names were never updated to reflect actual contents.

---

### 4. Five Machines, No Persistent Backup

Five Lightning AI studios were spun up. Each had:
- Its own `db.sqlite` with partial results
- Its own `data/papers/parsed/` (Docling output)

None of these DBs were backed up to GitHub or synced locally before the studio expired. The `.gitignore` excluded `*.sqlite` and `data/papers/parsed/`. Each time a machine expired, work was lost.

The backup procedure was:
- Promised at session end
- Never reliably executed
- `lightning cp` respects `.gitignore` so the DB was silently skipped every time

---

### 5. The Fixup Runs Never Completed

Several papers had known issues (cross-cohort leakage, 0-row Russian papers, missed cohorts). A fixup batch was designed to clean and re-run them. It crashed on the very first paper with:

```
sqlite3.OperationalError: database table is locked
```

This happened because `run_remaining.sh` kept the main process's DB connection open while launching an inline Python script that tried to open the same DB. The fixup never ran on any paper.

---

### 6. I Presented Numbers Without Verifying Them

When the comparison showed Qwen finding more cohorts than Sonnet in 9 papers, I presented this as "the multi-cohort fix working." I did not check whether those extra cohorts were real. I only verified them when the user explicitly asked.

The correct order should have been:
1. Extract
2. Spot-check 3–4 papers manually against source PDFs
3. Report findings with caveats
4. Then compare

That step was skipped every time.

---

## What the Data Actually Shows (Honest Assessment)

After manual verification of the 4 most suspicious papers:

| Paper | Sonnet cohorts | Qwen claimed | Qwen real valid | Qwen hallucinated |
|---|---|---|---|---|
| Bidart_2024 | 1 | 5 | 4 | 1 (ICU subgroup) |
| Holanda_2020 | 1 | 5 | 1 | 4 (all risk factors) |
| Li_2020 | 1 | 3 | 2 | 1 (risk strata) |
| Li_2024 | 1 | 5 | 3 | 2 (measurement timepoints) |

**Sonnet was more conservative and more correct for these papers.**

The overall verifier score advantage for Qwen (0.95 vs 0.83) is real — Qwen does extract existing rows more cleanly. But it also invents cohorts that don't exist, which inflates cohort counts and rows.

---

## What Needs to Happen Next

### Fix the Verifier
Add a cohort-reality check to the verifier prompt:
> "Is this a defined patient group from the study Methods or design (VALID), or is it a risk factor variable, model-predicted stratum, or measurement timepoint (INVALID)?"

### Fix the DB Naming
- One DB per model, named clearly: `results_sonnet.sqlite`, `results_qwen72b.sqlite`
- Never mix models in the same DB
- Add a `CREATE TABLE` comment with model name and run date

### Fix the Backup
- After every paper completes: `cp db.sqlite backups/db_$(date +%Y%m%d_%H%M).sqlite`
- Push backup CSV exports to GitHub, not just code

### Fix the Fixup Script
The DB lock crash is a one-line fix — close the main connection before running the inline cleanup script, or use a subprocess that opens and closes its own connection.

### Spot-Check Before Reporting
For any new model run: manually verify cohorts in 3 random papers before presenting numbers as results.

---

## Summary

Three days and five machines were spent on:
- Real pipeline improvements (multi-cohort, dedup, section-aware extraction) — **these work**
- A Qwen 2.5-72B run that extracted real rows well but invented cohorts — **this needs the verifier fix**
- DB naming chaos that made comparison impossible — **needs clean naming going forward**
- No reliable backup procedure — **needs to be built into the run script**

The Qwen verifier scores are genuinely better than Sonnet on rows that exist. The cohort count "improvement" is largely hallucination. The pipeline needs a semantic cohort-validity check before any model's cohort counts can be trusted.
