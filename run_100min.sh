#!/bin/bash
# 100-minute optimised run: skip test-set papers, prioritise papers not yet in DB.
# Saves db.sqlite back to /tmp/db_results.sqlite when done for scp retrieval.
# NEVER run: Gai_2022  Seymour_2016  Wang_2023  Zhang_2021
set -euo pipefail

REPO=/teamspace/studios/this_studio/sepsis
MODEL=gemma4:31b

cd "$REPO"
source .venv/bin/activate

export LLM_PROVIDER=ollama
export MODEL_EXTRACT=$MODEL
export MODEL_VERIFY=$MODEL
export MODEL_VERIFY_LLM=$MODEL
export PAYLOAD_CAP=200000

echo "[setup] warming up model..."
curl -s --max-time 180 http://localhost:11434/api/generate \
  -d "{\"model\":\"$MODEL\",\"prompt\":\"hello\",\"stream\":false,\"options\":{\"num_ctx\":512}}" > /dev/null
echo "[setup] warm-up done"

# Order: simpler papers (fewer cohorts) first to maximise papers completed
# within 100 min. Complex multi-cohort papers last.
PAPERS=(
    Wang_2020
    Chen_2021
    Luo_2022
    Roh_2019
    Kochkin_2021
    Holanda_2020
    Kozlov_2022
    Ren_2022
    Baloch_2022
    Cao_2021
    Liu_2019
    Zhang_2019
    Wen_2019
    Suttapanit_2022
    Park_2022
    Li_2020
    Li_2024
    Koozi_2023
    Todi_2024
    Varga_2024
    Tang_2025
    Tartaglia_2021
    Bidart_2024
    Schlapbach_2018
    Besen_2016
    Cilloniz_2019
)

for p in "${PAPERS[@]}"; do
    echo "[run] $p"
    python -m extract.run_extract --paper "$p" 2>&1
    echo "[done] $p"
done

echo "ALL_DONE"
cp db.sqlite /tmp/db_results.sqlite
echo "DB saved to /tmp/db_results.sqlite"
