import os
from pathlib import Path
from dotenv import load_dotenv

load_dotenv()

ROOT = Path(__file__).resolve().parents[2]
DATA_DIR = ROOT / "data"
PAPERS_RAW = DATA_DIR / "papers" / "raw"
PAPERS_PARSED = DATA_DIR / "papers" / "parsed"
GROUND_TRUTH = DATA_DIR / "ground_truth"
LOGS_DIR = ROOT / "logs"
RUNS_DIR = ROOT / "runs"
STATIC_DIR = ROOT / "static"
DB_PATH = ROOT / "db.sqlite"

# KG_DB_PATH is the SQLite file used by everything in the KG/extract path
# (verifier-cache writes in ``extract.verify_llm``, etc.). Hardcoded to a
# sibling file so the canonical SQL pipeline ``db.sqlite`` is never opened
# by the KG pipeline — no env var, no flag, no way to misconfigure.
KG_DB_PATH = ROOT / "db_kg.sqlite"

OPENROUTER_API_KEY = os.getenv("OPENROUTER_API_KEY", "")
OPENROUTER_BASE_URL = os.getenv("OPENROUTER_BASE_URL", "https://openrouter.ai/api/v1")

# LLM provider switch. "ollama" (default) uses a local Ollama instance.
# "openrouter" hits api.openrouter.ai with the OPENROUTER_API_KEY.
# "claude-cli" shells out to the local `claude` binary.
LLM_PROVIDER = os.getenv("LLM_PROVIDER", "ollama")
CLAUDE_CLI_BIN = os.getenv("CLAUDE_CLI_BIN", "claude")
# 600s: predictor_extract on a long paper (~30k input tokens) takes 60-180s
# under load; subprocess overhead + cold cache adds another 30s on the first
# call. The default is generous so paper extraction doesn't fail on slow days.
CLAUDE_CLI_TIMEOUT_S = int(os.getenv("CLAUDE_CLI_TIMEOUT_S", "600"))

MODEL_EXTRACT = os.getenv("MODEL_EXTRACT", "qwen2.5:7b-ctx")
MODEL_VERIFY = os.getenv("MODEL_VERIFY", "qwen2.5:7b-ctx")
MODEL_VERIFY_LLM = os.getenv("MODEL_VERIFY_LLM", "qwen2.5:7b-ctx")
MODEL_INTENT = os.getenv("MODEL_INTENT", "qwen2.5:7b-ctx")
MODEL_NARRATIVE = os.getenv("MODEL_NARRATIVE", "qwen2.5:7b-ctx")
MODEL_TRANSLATE = os.getenv("MODEL_TRANSLATE", "qwen2.5:7b-ctx")

LANGFUSE_PUBLIC_KEY = os.getenv("LANGFUSE_PUBLIC_KEY", "")
LANGFUSE_SECRET_KEY = os.getenv("LANGFUSE_SECRET_KEY", "")
LANGFUSE_HOST = os.getenv("LANGFUSE_HOST", "https://cloud.langfuse.com")

PIPELINE_VERSION = os.getenv("PIPELINE_VERSION", "0.1.0")
SCHEMA_VERSION = os.getenv("SCHEMA_VERSION", "1")

LOGS_DIR.mkdir(exist_ok=True)
RUNS_DIR.mkdir(exist_ok=True)
PAPERS_PARSED.mkdir(parents=True, exist_ok=True)
