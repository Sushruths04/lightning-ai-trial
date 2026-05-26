import json
import os
import time
import uuid
import hashlib
import functools
from pathlib import Path
from typing import Any, Callable

from sepsis_atlas.config import (
    OPENROUTER_API_KEY,
    OPENROUTER_BASE_URL,
    LOGS_DIR,
    LANGFUSE_PUBLIC_KEY,
    LANGFUSE_SECRET_KEY,
    LANGFUSE_HOST,
    LLM_PROVIDER,
    CLAUDE_CLI_BIN,
    CLAUDE_CLI_TIMEOUT_S,
)

# Conditional Langfuse-traced OpenAI client. Falls back silently when keys absent
# or when langfuse import / network fails. The bug that broke this previously
# was upstream Cloudflare 524 returning choices=None which Langfuse couldn't
# handle; that's been fixed at the extractor level by switching off strict
# json_schema, so the wrapper is safe to re-enable here.
if LANGFUSE_PUBLIC_KEY and LANGFUSE_SECRET_KEY:
    import os as _os
    _os.environ.setdefault("LANGFUSE_PUBLIC_KEY", LANGFUSE_PUBLIC_KEY)
    _os.environ.setdefault("LANGFUSE_SECRET_KEY", LANGFUSE_SECRET_KEY)
    _os.environ.setdefault("LANGFUSE_HOST", LANGFUSE_HOST)
    try:
        from langfuse.openai import OpenAI  # type: ignore
        _LANGFUSE_ENABLED = True
    except Exception:
        from openai import OpenAI  # type: ignore
        _LANGFUSE_ENABLED = False
else:
    from openai import OpenAI  # type: ignore
    _LANGFUSE_ENABLED = False

_LOG_PATH = LOGS_DIR / "llm_calls.jsonl"

# Typed as `Any` because `claude-cli` returns our adapter, not an OpenAI client.
# Both expose `.chat.completions.create(messages=..., model=..., **kwargs)`,
# which is the only surface our extractors touch.
_client: Any | None = None


def get_client() -> Any:
    """Return whatever provider `LLM_PROVIDER` selects.

    Default `openrouter` returns an OpenAI-shaped client pointing at
    OpenRouter. `claude-cli` returns the local-CLI adapter; same
    `.chat.completions.create()` surface, no API key required.
    """
    global _client
    if _client is not None:
        return _client

    provider = (LLM_PROVIDER or "openrouter").strip().lower()
    if provider == "claude-cli":
        from sepsis_atlas.providers.claude_cli import ClaudeCLIClient

        _client = ClaudeCLIClient(bin_path=CLAUDE_CLI_BIN, timeout_s=CLAUDE_CLI_TIMEOUT_S)
        return _client

    if provider == "ollama":
        import subprocess as _sp
        import json as _json
        from types import SimpleNamespace as _SN

        _OLLAMA_BASE = "http://localhost:11434"

        # Warm up: load the model into VRAM with a tiny request so the
        # first real (large) prompt doesn't trigger a runner crash.
        _warm_model = os.getenv("MODEL_EXTRACT") or "qwen3.5:9b"
        _sp.run(
            ["curl", "-s", "--max-time", "60",
             f"{_OLLAMA_BASE}/api/generate",
             "-d", _json.dumps({"model": _warm_model, "prompt": "hello", "stream": False})],
            capture_output=True, timeout=90,
        )

        class _OllamaClient:
            class _Chat:
                class _Completions:
                    def create(self, **kwargs):
                        model = kwargs.pop("model", _warm_model)
                        messages = kwargs.pop("messages", [])
                        rf = kwargs.pop("response_format", None)
                        kwargs.pop("stream", None)
                        kwargs.pop("temperature", None)
                        kwargs.pop("extra_body", {})
                        max_tokens = kwargs.pop("max_tokens", None)

                        # Context window sizing for 96GB VRAM + qwen3-next:80b (81.8GB weights).
                        # Available for KV cache: 96 - 81.8 = ~14GB.
                        # KV per token for 80B model ≈ 320KB → max safe ctx ≈ 45k tokens.
                        # Cap at 40960 to leave Ollama overhead room.
                        # Output buffer of 24k tokens covers even the largest cohort tables.
                        _msg_chars = sum(
                            len(m.get("content", "") if isinstance(m.get("content"), str)
                                else " ".join(b.get("text","") for b in m.get("content",[]) if isinstance(b,dict)))
                            for m in messages
                        )
                        _ctx = min(40960, max(32768, _msg_chars // 3 + 24576))
                        body = {
                            "model": model,
                            "messages": messages,
                            "stream": False,
                            "think": False,
                            "options": {"num_ctx": _ctx, "num_predict": max_tokens or 0},
                        }

                        body_json = _json.dumps(body, ensure_ascii=False)
                        result = _sp.run(
                            ["curl", "-s", "--max-time", "1800",
                             f"{_OLLAMA_BASE}/api/chat",
                             "-d", "@-"],
                            input=body_json,
                            capture_output=True, text=True, timeout=1800,
                        )
                        result.check_returncode()
                        data = _json.loads(result.stdout)
                        msg = data.get("message") or {}
                        content = (msg.get("content") or "").strip()
                        prompt_tokens = (data.get("prompt_eval_count") or 0)
                        completion_tokens = (data.get("eval_count") or 0)
                        return _SN(
                            choices=[_SN(
                                message=_SN(content=content, refusal=None),
                                finish_reason="stop",
                            )],
                            usage=_SN(
                                prompt_tokens=prompt_tokens,
                                completion_tokens=completion_tokens,
                                total_cost=0.0,
                            ),
                            error=None,
                            model_extra={},
                        )
                completions = _Completions()
            chat = _Chat()

        _client = _OllamaClient()
        return _client

    # Default: OpenRouter via OpenAI client.
    _client = OpenAI(
        api_key=OPENROUTER_API_KEY,
        base_url=OPENROUTER_BASE_URL,
        timeout=300.0,
        max_retries=3,
        default_headers={
            "HTTP-Referer": "https://github.com/sepsis-atlas",
            "X-Title": "Sepsis Atlas",
        },
    )
    return _client


def _hash_prompt(prompt: str | list[dict]) -> str:
    payload = prompt if isinstance(prompt, str) else json.dumps(prompt, sort_keys=True)
    return hashlib.sha256(payload.encode()).hexdigest()[:16]


def _append_log(record: dict) -> None:
    with _LOG_PATH.open("a") as f:
        f.write(json.dumps(record) + "\n")


def logged_llm_call(stage: str):
    """Decorator that wraps an OpenRouter call and emits an audit row.

    The wrapped function must accept (messages, model, **kwargs) and return
    an OpenAI ChatCompletion-shaped object.
    """

    def deco(func: Callable[..., Any]):
        @functools.wraps(func)
        def wrapper(*args, **kwargs):
            call_id = str(uuid.uuid4())
            run_id = kwargs.pop("run_id", None)
            row_id = kwargs.pop("row_id", None)
            paper_id = kwargs.pop("paper_id", None)
            query_id = kwargs.pop("query_id", None)
            prompt_id = kwargs.pop("prompt_id", "")

            messages = kwargs.get("messages") or (args[0] if args else None)
            model = kwargs.get("model") or (args[1] if len(args) > 1 else "")

            prompt_hash = _hash_prompt(messages or "")

            if _LANGFUSE_ENABLED:
                kwargs.setdefault("name", stage)
                kwargs.setdefault(
                    "metadata",
                    {
                        "stage": stage,
                        "run_id": run_id,
                        "row_id": row_id,
                        "paper_id": paper_id,
                        "query_id": query_id,
                        "prompt_id": prompt_id,
                        "prompt_hash": prompt_hash,
                    },
                )
            t0 = time.time()
            err = None
            resp = None
            try:
                resp = func(*args, **kwargs)
                return resp
            except Exception as e:
                err = repr(e)
                raise
            finally:
                latency_ms = int((time.time() - t0) * 1000)
                tokens_in = getattr(getattr(resp, "usage", None), "prompt_tokens", 0) if resp else 0
                tokens_out = getattr(getattr(resp, "usage", None), "completion_tokens", 0) if resp else 0
                cost_usd = float(
                    getattr(getattr(resp, "usage", None), "total_cost", 0.0) or 0.0
                ) if resp else 0.0
                record = {
                    "call_id": call_id,
                    "ts": time.time(),
                    "stage": stage,
                    "run_id": run_id,
                    "row_id": row_id,
                    "paper_id": paper_id,
                    "query_id": query_id,
                    "model": model,
                    "prompt_id": prompt_id,
                    "prompt_hash": prompt_hash,
                    "tokens_in": tokens_in,
                    "tokens_out": tokens_out,
                    "cost_usd": cost_usd,
                    "latency_ms": latency_ms,
                    "error": err,
                }
                _append_log(record)

        return wrapper

    return deco


@logged_llm_call(stage="generic")
def chat(messages: list[dict], model: str, **kwargs):
    """Default OpenRouter chat-completion call. Override per-stage as needed."""
    client = get_client()
    return client.chat.completions.create(messages=messages, model=model, **kwargs)
