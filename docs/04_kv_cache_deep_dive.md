# KV Cache Deep Dive

This is a technical explanation of the KV cache and its direct impact on the SepsisAtlas pipeline. Understanding this is essential for explaining why `OLLAMA_NUM_PARALLEL=4` caused 20% GPU utilization and why reducing it to 2 restored 70%.

---

## What Is a KV Cache?

In a transformer-based language model, generating each new token requires computing attention over **all previous tokens** in the sequence. Without caching, every generation step re-computes the key (K) and value (V) vectors for the entire prompt from scratch.

**Without KV cache:**
- For a 4,000-token prompt generating 500 output tokens:
  - Step 1: Compute attention over 4,000 tokens
  - Step 2: Compute attention over 4,001 tokens
  - Step 3: Compute attention over 4,002 tokens
  - ...
  - Total: 4,000 + 4,001 + ... + 4,499 = ~2.1M attention computations
  - Complexity: O(N²) where N is total sequence length

**With KV cache:**
- Compute K,V for the entire prompt once and store it
- Each new generation step only computes attention for the single new token against the cached K,V
- Complexity: O(N) for prefix computation + O(1) per new token

The KV cache trades memory for compute speed. It is why long-context generation is fast in practice despite the quadratic attention complexity.

---

## Memory Formula

The KV cache memory requirement for a single sequence at a given context length:

```
KV_bytes = 2 × num_layers × num_heads × head_dim × seq_len × dtype_bytes
```

Where:
- `2` is for K and V (two tensors)
- `dtype_bytes` is 2 for float16/bfloat16, 4 for float32

**For qwen2.5:72b:**

| Parameter | Value |
|---|---|
| num_layers | 80 |
| num_heads | 64 (grouped query attention) |
| head_dim | 128 |
| dtype | bfloat16 (2 bytes) |

Per token:
```
KV per token = 2 × 80 × 64 × 128 × 2 = 2,621,440 bytes ≈ 2.5 MB/token
```

At common context lengths:

| Context (tokens) | KV Cache Size |
|---|---|
| 1,024 | ~2.5 GB |
| 4,096 | ~10 GB |
| 8,192 | ~20 GB |
| 16,384 | ~40 GB |
| 32,768 | ~80 GB |

A full 4,096-token context costs approximately **10 GB of VRAM** just for the KV cache.

---

## Model Weights vs. KV Cache

When Ollama loads qwen2.5:72b, the VRAM is split:

```
97 GB total VRAM (Lightning AI GPU)
├── ~47 GB  ── model weights (72B params × Q4 quantization ≈ 4 bits/param → 36 GB weights + overhead)
└── ~50 GB  ── available for KV caches + activations
```

The 50 GB remaining must service all KV cache slots that Ollama allocates.

---

## OLLAMA_NUM_PARALLEL: How It Works

`OLLAMA_NUM_PARALLEL` controls how many simultaneous inference requests Ollama pre-allocates KV cache slots for.

When Ollama starts with `OLLAMA_NUM_PARALLEL=N`:
1. It allocates N KV cache slots in VRAM immediately (not lazily)
2. Each slot is sized for `num_ctx` tokens (the configured context length)
3. Total reservation = N × KV_size_per_context

This reservation happens at **startup**, regardless of whether all N slots are currently in use. If you set `NUM_PARALLEL=4` with `num_ctx=16384`, Ollama locks in:

```
4 slots × 16,384 tokens/slot × 2.5 MB/token ≈ 164 GB reserved
```

This is obviously impossible on a 97 GB GPU. Ollama's actual behavior with insufficient VRAM is to:
1. Offload some KV cache layers to RAM
2. Continue serving requests, but with 10–50× slower memory access

---

## The 20% GPU Utilization Problem

With `OLLAMA_NUM_PARALLEL=4` and `num_ctx=8192`:

```
4 slots × 8,192 tokens × 2.5 MB/token = 82 GB reserved for KV caches
```

But only 50 GB is available. Ollama must offload ~32 GB of KV cache to system RAM.

**Result:** When the GPU processes each attention step, it must:
1. Load K,V tensors from RAM over PCIe bus (12–16 GB/s)
2. Wait for transfer before computing
3. GPU execution units sit idle waiting for data

This "memory-bound" bottleneck keeps GPU utilization at 20% — the GPU is active 20% of the time, waiting for memory 80% of the time.

**Monitoring:**
```bash
# Watch GPU utilization in real time
watch -n1 nvidia-smi

# Expected with NUM_PARALLEL=4, num_ctx=8192
# GPU-Util: 20-25%

# Expected with NUM_PARALLEL=2, num_ctx=8192
# GPU-Util: 65-75%
```

---

## The Fix: NUM_PARALLEL=2

With `OLLAMA_NUM_PARALLEL=2`:

```
2 slots × 8,192 tokens × 2.5 MB/token = 41 GB reserved for KV caches
```

50 GB available - 41 GB reserved = 9 GB headroom → entirely in VRAM.

No RAM offloading. All KV cache accesses happen at HBM3 speeds (3 TB/s). GPU utilization jumps to 65–75%.

**Why not NUM_PARALLEL=1?**

The pipeline sends parallel chunk calls. With NUM_PARALLEL=1, only one chunk processes at a time — wasting the parallelism benefit from Bug 5's fix. NUM_PARALLEL=2 allows two concurrent slots (matching typical 2-chunk papers) while leaving comfortable VRAM headroom.

---

## KV Cache and the Pipeline

### cohort_enum Call

- Input: full paper text, ~29k–57k characters
- Tokenized: approximately 8,000–15,000 tokens
- KV cache needed: 8,000 × 2.5 MB/token = 20 GB per call
- With NUM_PARALLEL=2: 20 GB fits in one of the 25 GB slots ✓

### predictor_extract Per-Table Call

- Input: one regression table + system prompt + cohort context
- Tokenized: approximately 1,000–4,000 tokens
- KV cache needed: 4,000 × 2.5 MB/token = 10 GB per call
- With NUM_PARALLEL=2: two tables can run concurrently (2 × 10 GB = 20 GB, fits in 50 GB) ✓

### Why Per-Table Chunking Also Helps KV Cache

Sending all tables at once vs. per-table:

| | All tables at once | Per table |
|---|---|---|
| Input tokens | 15,000–25,000 | 2,000–5,000 |
| KV cache per call | 37–62 GB | 5–12 GB |
| Fits in VRAM? | Marginal / no | Yes |
| Attention computation | O(N²) on 25k | O(N²) on 5k → 25× faster |

The quadratic attention complexity means that halving the context length quarters the attention computation. Per-table chunking is thus a KV cache optimization as much as a correctness optimization.

---

## Practical Checklist (Before Starting a Run)

Before launching a qwen2.5:72b run on Lightning AI:

```bash
# 1. Check current GPU memory state
nvidia-smi

# 2. Verify Ollama is running with correct NUM_PARALLEL
ps aux | grep ollama
# Should show: OLLAMA_NUM_PARALLEL=2

# 3. Check num_ctx in your run env
echo $OLLAMA_NUM_CTX  # Should be 32768 or 65536 for 72b

# 4. Memory math sanity check
# 2 slots × 32768 tokens × 2.5 MB = 163 GB  ← TOO MUCH
# 2 slots × 16384 tokens × 2.5 MB = 82 GB   ← TOO MUCH
# 2 slots ×  8192 tokens × 2.5 MB = 41 GB   ← OK (50 GB available)

# 5. Warm up model before first real call
curl -s --max-time 180 http://localhost:11434/api/generate \
  -d '{"model":"qwen2.5:72b","prompt":"hello","stream":false,"options":{"num_ctx":512}}'
```

---

## Comparison to Anthropic Prompt Caching

For the Claude API runs, a different caching mechanism is used: **Anthropic's prompt caching** (`anthropic_beta: "prompt-caching-2024-07-31"`).

This caches the system prompt tokens server-side between calls. Each paper extraction re-uses the cached system prompt, paying only the incremental cost of the per-paper user content. This reduces cost by ~60% for high-volume runs.

| | KV Cache (Ollama) | Prompt Caching (Anthropic) |
|---|---|---|
| Where | Local GPU VRAM | Anthropic server |
| What is cached | K,V tensors for all prefix tokens | System prompt tokens only |
| Lifetime | Duration of model session | Up to 5 minutes (ephemeral) |
| Cost savings | Speed (no recompute) | Billed at 0.1× of input tokens |
| Relevance | Memory management | API cost reduction |
