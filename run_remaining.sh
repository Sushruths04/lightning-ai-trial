#!/bin/bash
# Run remaining papers — reordered: small/medium first, fixups, big papers last
# NEVER run: Gai_2022 Seymour_2016 Wang_2023 Zhang_2021
set -euo pipefail

REPO=/teamspace/studios/this_studio/sepsis
MODEL=qwen2.5:72b
cd "$REPO"
source .venv/bin/activate

export LLM_PROVIDER=ollama
export MODEL_EXTRACT=$MODEL
export MODEL_VERIFY=$MODEL
export MODEL_VERIFY_LLM=$MODEL
export PAYLOAD_CAP=200000
export EXTRACT_PARALLEL_CHUNKS=4

log() { echo "[$(date '+%H:%M:%S')] $*"; }

log 'warming up model...'
curl -s --max-time 180 http://localhost:11434/api/generate \
  -d "{\"model\":\"$MODEL\",\"prompt\":\"hello\",\"stream\":false,\"options\":{\"num_ctx\":512}}" > /dev/null
log 'warm-up done'

# Already-done papers first (checkpoint skips them); smaller new papers next; big papers moved to end
PAPERS=(Roh_2019 Ren_2022 Schlapbach_2018 Cao_2021 Bidart_2024
        Wen_2019 Chen_2021 Liu_2019 Zhang_2019 Luo_2022
        Park_2022 Todi_2024 Besen_2016)

for p in "${PAPERS[@]}"; do
    log "[run] $p"
    python -m extract.run_extract --paper "$p" 2>&1 | tee -a /tmp/run.log
    log "[done] $p"
done

# ---------------------------------------------------------------------------
# Fixup reruns — delete existing dirty/empty rows first, then re-extract
# Papers: cross-cohort leakage (Tartaglia, Holanda, Tang_2025, Li_2024),
#         Russian 0-row (Kochkin, Koozi, Kozlov), Baloch, Wen_2019 (missed cohorts)
# ---------------------------------------------------------------------------
log 'Starting fixup reruns...'

clean_paper() {
    local stem="$1"
    python3 - "$stem" << 'PYEOF'
import sqlite3, sys
stem = sys.argv[1]
conn = sqlite3.connect('db.sqlite')
# Delete predictor_model rows for this paper (via cohort FK)
deleted_pm = conn.execute('''
    DELETE FROM predictor_model WHERE cohort_id IN (
        SELECT cohort_id FROM study_cohort WHERE file_name = ?
    )
''', (stem,)).rowcount
# Delete study_cohort rows for this paper
deleted_sc = conn.execute(
    'DELETE FROM study_cohort WHERE file_name = ?', (stem,)
).rowcount
conn.execute('PRAGMA wal_checkpoint(TRUNCATE)')
conn.commit()
conn.close()
print(f'  [clean] {stem}: removed {deleted_pm} predictor rows, {deleted_sc} cohort rows')
PYEOF
}

FIXUPS=(Baloch_2022 Kochkin_2021 Koozi_2023 Kozlov_2022 Wen_2019 Tartaglia_2021 Holanda_2020 Tang_2025 Li_2024 Luo_2022 Cao_2021 Park_2022 Li_2020)

for p in "${FIXUPS[@]}"; do
    log "[fixup-clean] $p"
    clean_paper "$p"
    log "[fixup-run] $p"
    python -m extract.run_extract --paper "$p" --force 2>&1 | tee -a /tmp/run.log
    log "[done-fixup] $p"
done

# ---------------------------------------------------------------------------
# Big multi-cohort papers last (Wang_2020 ~14 cohorts, Cilloniz_2019 ~15)
# ---------------------------------------------------------------------------
log 'Starting big papers...'

BIG_PAPERS=(Wang_2020 Cilloniz_2019)

for p in "${BIG_PAPERS[@]}"; do
    log "[run] $p"
    python -m extract.run_extract --paper "$p" 2>&1 | tee -a /tmp/run.log
    log "[done] $p"
done

log 'ALL_DONE'
