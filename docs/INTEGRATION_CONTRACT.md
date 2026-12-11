# llm.asm integration contract

## Scope

ASM-FlashKV remains a separate, optional NASM subsystem until the llm.asm maintainer confirms the appropriate upstream boundary. The repository does not change the default inference path, model loader, tokenizer, or CPU kernels.

The integration must preserve the llm.asm Phase 01–03 contract: implementation in x86-64 NASM, assembled with NASM and linked with the existing low-level build; no C/C++/Rust, libc, libm, CUDA, or runtime framework dependencies.

## Feature gate

- Default: `FLASHKV=0`. No FlashKV initialization, file access, allocation, or behavior change.
- Explicit opt-in: `FLASHKV=1`. Initialization succeeds only after every model, layout, filesystem, and configured-capacity check passes.
- Unsupported or inconsistent metadata: return a precise error and retain the ordinary in-memory KV path.
- A failure after a request has changed cache residency must restore a valid in-memory state or abort that FlashKV operation; it must never silently omit required KV entries.
- No automatic activation based only on disk presence, CPU ISA, or GPU presence.

The final CLI/configuration syntax is intentionally deferred until the current llm.asm argument/configuration conventions and maintainer preference are confirmed.

## Model adapter responsibilities

The storage engine is model-agnostic. A model adapter must provide:

1. Stable model fingerprint covering architecture, tensor geometry, KV representation, quantization/scales, and relevant layout version.
2. Session identifier and monotonically unique generation.
3. Logical block IDs and exact mapping to the model's KV tensors.
4. Payload packing/unpacking with explicit element type, byte order, scale metadata, and valid payload length.
5. A residency policy that proves when a block can be evicted and when it must be restored.

The storage layer must not infer Q/K/V tensor layout from model names or assume that a 4 KiB record payload naturally matches a model's token/head geometry.

## Dense and sparse attention

For dense attention, every prior token may remain semantically required at every decode step. SSD-backed cold-block reads can add latency and read amplification; this feature is not presumed to improve tok/s.

Initial useful policy is session parking/restoration: persist a completed or inactive session, release its RAM KV allocation, then restore and validate it before resuming. Active decode offload requires separate evidence.

Sparse retrieval/prefetch is permitted only when the model exposes a validated block-selection contract. The storage layer cannot decide to skip KV blocks for a dense model.

## CPU and accelerator compatibility

FlashKV is CPU-first and independent of CUDA. Existing AVX2, AVX-VNNI, FAST_Q8, and batched-prefill code paths remain untouched. Storage work must not introduce a GPU dependency or alter numerical kernels.

The original MFlashKV Hopper/DOCA GPU-direct path is not part of this project. A low-memory consumer GPU does not change that boundary.

## Persistence contract

A session-scoped managed regular file stores 4 KiB records. Each record is accepted only after:
- record format/version and committed flag validation;
- header and padded-payload CRC-32C validation;
- zero-reserved/padding validation;
- session ID, model fingerprint, logical block ID, and generation matching.

A record replacement follows the three durable phases implemented in the standalone engine:
1. Write invalid header; `fdatasync`.
2. Write complete padded payload; `fdatasync`.
3. Write committed header; `fdatasync`.

A torn or interrupted record is a cache miss, never a partially valid KV block. Filesystem capacity and cache directory permissions remain caller responsibilities.

## Upstream contribution boundary

Before proposing changes to llm.asm:
- complete standalone NASM tests and MSI filesystem validation;
- document the adapter API and exact default-off behavior;
- inspect the current upstream contribution rules and seek maintainer agreement on whether a core adapter belongs in llm.asm or whether this repository should be linked from its ecosystem documentation.

No upstream code change is authorized by this design document.
