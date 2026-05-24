#!/usr/bin/env bash
set -euo pipefail

cd /teamspace/studios/this_studio/sepsis/lightning-ai-trial

export LLM_PROVIDER=ollama
export MODEL_EXTRACT=qwen2.5:7b-ctx
export MODEL_VERIFY=qwen2.5:7b-ctx
export MODEL_VERIFY_LLM=qwen2.5:7b-ctx
export MODEL_TRANSLATE=qwen2.5:7b-ctx
export OLLAMA_NUM_PARALLEL=2
export OPENAI_API_KEY=ollama

PAPERS=(
  Baloch_2022 Besen_2016 Bidart_2024 Cao_2021 Chen_2021 Cilloniz_2019
  Holanda_2020 Kochkin_2021 Koozi_2023 Kozlov_2022 Li_2020 Li_2024 Liu_2019
  Luo_2022 Park_2022 Ren_2022 Roh_2019 Schlapbach_2018 Suttapanit_2022 Tang_2025
  Tartaglia_2021 Todi_2024 Varga_2024 Wang_2020 Wen_2019 Zhang_2019
)

CONCURRENCY=1

echo ""
echo "======================================================================"
echo "  BATCH EXTRACT: ${#PAPERS[@]} papers, concurrency=${CONCURRENCY}"
echo "======================================================================"
echo ""

.venv/bin/python -m src.extract.run_extract --all --concurrency "${CONCURRENCY}" --force 2>&1

EXIT_CODE=$?
if [ $EXIT_CODE -ne 0 ]; then
  echo "[ERROR] Batch extraction failed with exit code ${EXIT_CODE}"
  exit 1
fi

echo ""
echo "======================================================================"
echo "  VALIDATING RESULTS"
echo "======================================================================"

for paper in "${PAPERS[@]}"; do
  echo ""
  echo "--- DB check for ${paper} ---"
  sqlite3 -header -column db.sqlite "
    SELECT sc.file_name,
           COUNT(DISTINCT sc.cohort_id) as cohorts,
           SUM(CASE WHEN pm.verifier_verdict='ok' THEN 1 ELSE 0 END) as ok,
           SUM(CASE WHEN pm.verifier_verdict='partial' THEN 1 ELSE 0 END) as partial,
           SUM(CASE WHEN pm.verifier_verdict='reject' THEN 1 ELSE 0 END) as reject,
           COUNT(*) as total_rows
    FROM study_cohort sc
    LEFT JOIN predictor_model pm ON pm.cohort_id = sc.cohort_id
    WHERE sc.file_name='${paper}'
    GROUP BY sc.file_name;
  " 2>&1

  # Check cohort details
  echo ""
  echo "--- Cohort details for ${paper} ---"
  sqlite3 -header -column db.sqlite "
    SELECT cohort_id, cohort_size_n, verifier_verdict, verifier_score
    FROM study_cohort
    WHERE file_name='${paper}';
  " 2>&1

  # Check for problems: cohort_ids not starting with paper name
  BAD_IDS=$(sqlite3 db.sqlite "
    SELECT cohort_id FROM study_cohort
    WHERE file_name='${paper}'
    AND cohort_id NOT LIKE '${paper//_/ }%';
  " 2>&1)
  if [ -n "${BAD_IDS}" ]; then
    echo ""
    echo "[FLAG] ${paper}: cohort_ids don't start with paper name!"
    echo "${BAD_IDS}"
    exit 1
  fi

  # Check for all-identical cohort_size_n (hallucination) — only flag if 2+ cohorts
  NCT=$(sqlite3 db.sqlite "
    SELECT COUNT(*) FROM study_cohort WHERE file_name='${paper}';
  " 2>&1)
  if [ "${NCT}" -ge 2 ]; then
    IDENTICAL=$(sqlite3 db.sqlite "
      SELECT CASE WHEN COUNT(DISTINCT cohort_size_n) <= 1 THEN 'identical' ELSE 'varied' END
      FROM study_cohort WHERE file_name='${paper}' AND cohort_size_n IS NOT NULL;
    " 2>&1)
    if [ "${IDENTICAL}" = "identical" ]; then
      echo ""
      echo "[FLAG] ${paper}: all n_total values are identical (hallucination?)"
      sqlite3 -header -column db.sqlite "SELECT cohort_id, cohort_size_n FROM study_cohort WHERE file_name='${paper}';"
      exit 1
    fi
  fi

  # Check if ALL predictor rows are reject
  ALL_REJECT=$(sqlite3 db.sqlite "
    SELECT CASE WHEN COUNT(*) > 0 AND SUM(CASE WHEN pm.verifier_verdict != 'reject' THEN 1 ELSE 0 END) = 0 THEN 'all_reject' ELSE 'ok' END
    FROM predictor_model pm
    JOIN study_cohort sc ON pm.cohort_id = sc.cohort_id
    WHERE sc.file_name='${paper}';
  " 2>&1)
  if [ "${ALL_REJECT}" = "all_reject" ]; then
    echo ""
    echo "[FLAG] ${paper}: ALL predictor rows are reject (extraction may have failed)"
    exit 1
  fi

  echo "--- ${paper} OK ---"
done

echo ""
echo "======================================================================"
echo "  ALL PAPERS COMPLETE"
echo "======================================================================"

# Final summary
echo ""
echo "=== FINAL SUMMARY ==="
sqlite3 -header -column db.sqlite "
  SELECT sc.file_name as paper,
         COUNT(DISTINCT sc.cohort_id) as cohorts,
         SUM(CASE WHEN pm.verifier_verdict='ok' THEN 1 ELSE 0 END) as ok,
         SUM(CASE WHEN pm.verifier_verdict='partial' THEN 1 ELSE 0 END) as partial,
         SUM(CASE WHEN pm.verifier_verdict='reject' THEN 1 ELSE 0 END) as reject,
         COUNT(*) as total_rows,
         ROUND(CAST(SUM(CASE WHEN pm.verifier_verdict='ok' THEN 1 ELSE 0 END) AS REAL) / NULLIF(COUNT(*), 0) * 100, 1) as ok_pct
  FROM study_cohort sc
  LEFT JOIN predictor_model pm ON pm.cohort_id = sc.cohort_id
  GROUP BY sc.file_name
  ORDER BY sc.file_name;
" 2>&1

# Total cost from manifests
echo ""
echo "=== TOTAL COST ==="
total=0
for m in runs/*/manifest.json; do
  cost=$(python3 -c "import json; print(json.load(open('${m}'))['totals']['cost_usd'])" 2>/dev/null || echo 0)
  total=$(echo "${total} + ${cost}" | bc 2>/dev/null || echo 0)
done
echo "Total cost across all runs: \$${total}"
