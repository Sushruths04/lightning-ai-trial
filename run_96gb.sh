#!/bin/bash
# Run full extraction on 96GB GPU with qwen3-next:80b.
# NEVER run test-set papers: Gai_2022 Seymour_2016 Wang_2023 Zhang_2021
set -euo pipefail

REPO=/teamspace/studios/this_studio/sepsis
MODEL=qwen3-next:80b

cd "$REPO"
source .venv/bin/activate

export LLM_PROVIDER=ollama
export MODEL_EXTRACT=$MODEL
export MODEL_VERIFY=$MODEL
export MODEL_VERIFY_LLM=$MODEL
export PAYLOAD_CAP=200000

echo "[setup] checking model..."
ollama list | grep -q "qwen3-next" || ollama pull $MODEL

echo "[setup] warming up model..."
curl -s --max-time 180 http://localhost:11434/api/generate \
  -d "{\"model\":\"$MODEL\",\"prompt\":\"hello\",\"stream\":false,\"options\":{\"num_ctx\":512}}" > /dev/null
echo "[setup] warm-up done"

# Papers to run (5 at a time; never run test-set papers)
PAPERS=(
    Besen_2016
    Cilloniz_2019
    Luo_2022
    Chen_2021
    Wang_2020
)

for p in "${PAPERS[@]}"; do
    echo "[run] $p"
    python -m extract.run_extract --paper "$p" --force 2>&1
    echo "[done] $p"
done

echo "ALL_DONE"
