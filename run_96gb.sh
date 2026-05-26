#!/bin/bash
# Run full extraction on 96GB GPU with qwen3:72b.
# Pull the model first if not already present.
set -euo pipefail

cd /teamspace/studios/this_studio/sepsis/lightning-ai-trial
source .venv/bin/activate

export LLM_PROVIDER=ollama
export MODEL_EXTRACT=qwen3:72b
export MODEL_VERIFY=qwen3:72b
export MODEL_VERIFY_LLM=qwen3:72b
export PAYLOAD_CAP=200000

echo "[setup] pulling qwen3:72b if not cached..."
ollama pull qwen3:72b

echo "[setup] warming up model..."
curl -s --max-time 120 http://localhost:11434/api/generate \
  -d '{"model":"qwen3:72b","prompt":"hello","stream":false}' > /dev/null
echo "[setup] warm-up done"

# Papers to run (5 at a time per policy; never run Gai_2022 Seymour_2016 Wang_2023 Zhang_2021)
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
