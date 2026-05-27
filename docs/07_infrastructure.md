# Infrastructure

## Overview

The SepsisAtlas pipeline runs across two environments: local development (for code, prompt iteration, and small-model testing) and Lightning AI (for large-model GPU inference). Results are synchronized via GitHub.

---

## Lightning AI: GPU Cloud Platform

**What it is:** Lightning AI is an on-demand GPU cloud platform targeted at ML researchers. It provides "Studios" — cloud workspaces with attached GPU instances that can be started and stopped on demand.

**Our configuration:**
- **GPU:** NVIDIA RTX PRO 6000 Blackwell
- **VRAM:** 97 GB
- **CPU:** 32 cores
- **RAM:** 256 GB
- **Storage:** Teamspace persistent storage (survives instance restart/death)

**Key properties:**

### Teamspace Storage
Unlike the instance's local disk (which is wiped on termination), the **teamspace** directory (`/teamspace/studios/this_studio/`) persists across machine restarts. This is critical:

```bash
# Working directory in run scripts
REPO=/teamspace/studios/this_studio/sepsis
```

When a machine dies, a new instance can pick up from the same teamspace directory and resume from the checkpoint file. This saved the run after the Li_2020 machine crash — all data up to that point was safe in teamspace.

### Machine Death Incident
During the qwen2.5:72b run, the Lightning AI instance died mid-extraction of Li_2020. The paper had been partially processed (rows were being committed to SQLite) but the process was killed before completion.

**What was lost:** Li_2020's predictor rows (~35 rows based on Sonnet's count)

**What was preserved:**
- All previously completed papers' rows (in SQLite on teamspace)
- The checkpoint file (Li_2020 was not marked done since it had errors)
- All code changes (on GitHub)

**Recovery:** Started a new Lightning AI instance, which automatically found the same teamspace directory. Resumed extraction from the checkpoint — Li_2020 was re-queued and re-run.

**Lesson:** The WAL checkpoint + Git push pattern (see `05_speed_optimizations.md`) is insurance against exactly this scenario.

---

## Ollama: Local LLM Server

**What it is:** Ollama is an open-source tool that manages local LLM serving. It handles model download, VRAM loading, and exposes an OpenAI-compatible HTTP API.

**API endpoint:** `http://localhost:11434`

**OpenAI-compatible endpoints used:**
- `POST /api/generate` — single-turn completion (used for warm-up)
- `POST /v1/chat/completions` — chat format (used for all extraction calls)

**Configuration that matters:**

```bash
# Environment variables before starting Ollama server
OLLAMA_NUM_PARALLEL=2    # KV cache slots (see 04_kv_cache_deep_dive.md)
OLLAMA_NUM_CTX=8192      # Default context window (can override per-call)
OLLAMA_MAX_LOADED_MODELS=1  # Only one model in VRAM at a time
```

**Model management:**
```bash
# Download model
ollama pull qwen2.5:72b

# List loaded models
ollama list

# Check running model
ollama ps
```

**The LLM provider abstraction:**

The pipeline's `llm.py` factory pattern allows swapping providers without changing extraction code:

```python
LLM_PROVIDER = os.getenv("LLM_PROVIDER", "ollama")

# "openrouter" → OpenAI client pointing at https://openrouter.ai/api/v1
# "ollama"     → OpenAI client pointing at http://localhost:11434/v1
# "claude-cli" → Shell subprocess calling the claude CLI binary

client = get_client()  # Returns appropriate client
client.chat.completions.create(messages=..., model=...)  # Identical call surface
```

This means the same `extractor.py` code runs against Claude API, local Ollama, and the Claude CLI without modification.

---

## GitHub Repository

**Primary remote:** `https://github.com/Sushruths04/lightning-ai-trial`

**NEVER push to:** `https://github.com/OrFrederick/SepsisAtlas` — that is the original team repo and is off-limits for this work.

### Branch Strategy

| Branch | Purpose |
|---|---|
| `main` | Stable production code (OrFrederick merge target) |
| `results/qwen25-72b` | Active Lightning AI run — database checkpoints committed here |
| `fix/parallel-chunks-cohort-scope` | Bug fixes: parallel chunks + cross-cohort scope rule |
| `feature/ollama-full-run-results` | Gemma4:31b / Ollama full run results |
| `docs/project-notes` | This documentation branch |

### Commit Pattern During Active Runs

Every ~5 papers or after each major milestone, a checkpoint commit is pushed:

```bash
# Example checkpoint commits on results/qwen25-72b
"checkpoint: 549 rows — Suttapanit_2022 done, Li_2020 running"
"checkpoint: 523 rows — Varga_2024 done, Suttapanit_2022 started"
"checkpoint: 503 rows — Holanda_2020 done, Varga_2024 started"
```

The commit message always includes the current row count so the progress history is visible from `git log`.

### What Is Gitignored

Critical paths that are NOT committed:
- `data/papers/raw/` — PDF files (too large, PHI considerations)
- `data/papers/parsed/` — Docling JSON outputs (regenerable, too large)
- `logs/` — LLM call JSONL logs
- `.env*` (except `.env.example`) — API keys
- `runs/` — per-run manifest files

What IS committed on the results branch:
- `db.sqlite` / `db_qwen25_72b.sqlite` — extraction databases (committed after WAL checkpoint)
- All code changes

---

## Setup Script for New Lightning AI Instance

```bash
# setup_new_machine.sh (runs on fresh instance)

# 1. Clone repo (or pull from teamspace)
cd /teamspace/studios/this_studio/
git clone https://github.com/Sushruths04/lightning-ai-trial.git sepsis
cd sepsis

# 2. Set up Python environment
uv venv .venv --python 3.11
source .venv/bin/activate
uv pip install -e ".[dev]"

# 3. Install Ollama
curl -fsSL https://ollama.ai/install.sh | sh

# 4. Start Ollama server with optimized settings
OLLAMA_NUM_PARALLEL=2 OLLAMA_MAX_LOADED_MODELS=1 ollama serve &

# 5. Pull model
ollama pull qwen2.5:72b  # ~47 GB download

# 6. Configure environment
cp .env.example .env
# Edit .env: set MODEL_EXTRACT=qwen2.5:72b, LLM_PROVIDER=ollama

# 7. Resume extraction from checkpoint
python -m extract.run_extract --no-gt  # Skips already-completed papers
```

---

## Monitoring and Alerting

### GPU Monitoring
```bash
# Real-time GPU stats
watch -n1 nvidia-smi

# Key metrics to watch:
# GPU-Util: 65-75% = healthy, 20% = VRAM pressure
# Memory-Usage: 70-85 GB = normal for qwen2.5:72b
# Temp: <85°C = safe
```

### Extraction Progress
```bash
# Count rows in real time
watch -n30 "sqlite3 db.sqlite 'SELECT COUNT(*) FROM predictor_model'"

# Per-paper breakdown
sqlite3 db.sqlite "
SELECT sc.file_name, COUNT(*) as rows
FROM predictor_model pm
JOIN study_cohort sc ON pm.cohort_id = sc.cohort_id
GROUP BY sc.file_name
ORDER BY sc.file_name;"
```

### Chain-Watcher for Auto-Fixup

A lightweight monitoring script can be added to automatically re-queue papers that failed (had `summary["errors"]`):

```bash
# Poll checkpoint every 5 minutes, re-run failed papers
while true; do
    # Run extraction for papers not yet checkpointed
    python -m extract.run_extract --no-gt 2>&1 | tee -a run.log

    # Check if all done
    grep -q "nothing to do" run.log && break

    sleep 300
done
```

This is the "chain-watcher" pattern: since failed papers are not checkpointed, simply re-running the extraction CLI repeatedly will automatically retry them. The loop exits when all papers are checkpointed successfully.

---

## Estimated Resource Consumption (Full 26-Paper Run)

| Resource | Amount |
|---|---|
| GPU VRAM | 75–90 GB (47 GB weights + 28–43 GB KV) |
| GPU compute | ~30–50 GPU-hours |
| System RAM | 50–80 GB (CPU-side buffers, Python overhead) |
| Storage | ~5 GB (SQLite db + Docling JSONs) |
| Network | ~50 GB (model weights download, ~0 during inference) |
| Lightning AI cost | ~$15–$30 (at $0.50–$1.00/GPU-hour for Blackwell) |
