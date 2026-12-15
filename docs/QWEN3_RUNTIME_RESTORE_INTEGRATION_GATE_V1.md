# Qwen3 runtime restore integration gate v1

Status: source-audited integration contract only. No `llm.asm` files are modified by this document or by the FlashKV PR stack.

## Pinned runtime source

Audit target: `robertosantosx2/llm.asm` commit `4fec518a2a6f6fb8f7eae85fbf79625251ba4dba`.

Relevant source files:
- `01-qwen3-inference/main.asm`
- `shared/transformer.asm`
- `shared/threads.asm`
- `shared/constants.inc`

## Confirmed runtime facts

### KV layout and pointer ownership

The pinned runtime exposes the following context fields in `g_ctx`:

- `CTX_MAX_SEQ`: offset 160.
- `CTX_BUF_K_CACHE`: offset 328.
- `CTX_BUF_V_CACHE`: offset 336.
- `CTX_ARENA_BASE`: offset 16.
- `CTX_ARENA_SIZE`: offset 24.
- `CTX_KV_MAPPING_BASE/SIZE`: offsets 384/392.
- `CTX_KV_RETIRED_BASE/SIZE`: offsets 512/520; retains one superseded mapping when post-publication `munmap` fails.

The K and V caches are separate FP32 arrays. Under `FAST_Q8=1`, `transformer_forward` stores them in head-major order `[layer][kv_head][position][head_dim]`, with `max_seq * head_dim * 4` bytes between adjacent KV heads. This matches the narrow FlashKV Qwen3 adapter contract.

On Linux, `model_init` allocates the scratch arena for the other 18 buffers and a separate contiguous K+V mapping. The two K/V pointers and mapping owner are tracked independently from `CTX_ARENA_BASE/SIZE`; the Linux relocation loop skips the K/V pointer slots. The BARE_METAL build retains the original arena-backed allocation. `model_free` releases the active KV mapping, any retained superseded KV mapping, the scratch arena, and the model-file mapping. It clears an owner only after `munmap` succeeds and returns nonzero if any mapping remains owned, allowing a later cleanup retry. `model_init` refuses to overwrite any active, retired, scratch, or model mapping owner that remains recorded; allocation-failure paths also preserve owners when cleanup fails. Replacing only the K/V pointers without the associated owner fields would leak memory and make ownership ambiguous.

### Safe turn boundary

`run_tokens` performs prefill, decode, and the optional assistant-turn closing tokens. In chat mode it writes the final `g_chat_pos` only after those operations. A park/capture must therefore occur after `run_tokens` returns, not during prefill, decode, `transformer_forward`, or an individual worker job.

The thread-pool dispatchers `tp_matmul_q8_0` and `tp_gqa_attn` wait for every worker's generation-specific completion slot and execute an `lfence` before returning. `transformer_forward` uses these synchronous dispatchers. Consequently, in the current single-main-thread chat loop, after `run_tokens` returns there is no outstanding worker job and the workers are waiting for the next generation. A manager invoked synchronously between turns can prepare and publish state before the next dispatch.

This guarantee depends on there being only one inference/session-manager caller. If the runtime later permits concurrent request threads or asynchronous inference, it must add an explicit ownership lock/quiescence protocol before reusing this integration contract.

### Why `tp_shutdown` is not a quiescence/join API

`tp_shutdown` sets `tp_stop`, increments the generation, and wakes futex waiters. Workers observe the stop flag and exit through `SYS_exit`. There is no worker-exit acknowledgement counter or join operation. It must not be treated as proof that all worker stacks have terminated or as a memory-reclamation barrier.

The intended current-runtime integration point is the synchronous turn boundary, not shutdown/restart of the pool.

### Session state that must move together

The pinned runtime stores chat/session execution state in main-thread globals, including:
- `g_chat_pos`
- `opt_chat`, `opt_think`, `opt_raw`
- `opt_temp`, `opt_topp`, `opt_max_tok`
- `opt_rng`

The audited PRNG is xorshift64* with one mutable 64-bit state word. These fields must be restored consistently with K/V pointers before the next call to `run_tokens`. A KV-only pointer swap is not a resumable chat restore.

## Implemented Linux KV allocation ownership

The source audit identifies a concrete ownership strategy for the Linux Qwen3 runtime. Avoid replacing only `CTX_BUF_K_CACHE` and `CTX_BUF_V_CACHE` while they remain subranges of the original activation arena: `model_free` owns and unmaps that entire arena, which also contains scratch buffers.

For the Linux restore-capable path, split the KV cache into one dedicated anonymous mapping:
- Keep the activation/scratch arena for the other 18 buffers.
- Allocate one contiguous KV mapping of `2 * tensor_bytes`, where `tensor_bytes = n_layers * max_seq * kv_dim * sizeof(float)`, with checked multiplication/addition and page-aligned mapping semantics.
- Set K to the mapping base and V to base + tensor_bytes. Store the mapping base and full mapping length in explicit context ownership fields appended after the existing context fields; increase `CTX_SIZE` accordingly.
- Do not include the two KV pointers in the scratch-arena offset-relocation loop. Preserve the existing combined-arena path for BARE_METAL until that allocator's ownership semantics are separately audited.
- Extend `model_free` to release the active KV mapping exactly once in addition to the scratch arena and model mapping. Error paths in `model_init` must unwind any successfully allocated mapping before returning.

A restore candidate can then be unpacked directly into a newly allocated private contiguous KV mapping (K at base, V at base + tensor_bytes). The prepare phase owns this mapping but does not touch live context fields. At the turn boundary, publication installs both KV pointers and the mapping base/length together with session globals; only after publication succeeds is the old KV mapping unmapped. A failed prepare discards only the candidate mapping and leaves the active mapping and every live global untouched.

This split-mapping strategy avoids copying the restored K/V arrays a second time and keeps scratch buffers stable. PR #8 implements the separate active mapping; PR #12 adds a single retired-owner slot that records the previous mapping if its post-publication `munmap` fails. Further restores first retry that cleanup and return `-EBUSY` without publishing if the retired mapping still cannot be released. `model_free` also retries the retired owner. This bounds retained ownership to one mapping rather than leaking one mapping per restore. It is a proposed runtime change, not an implemented capability in the current FlashKV PR stack.

### Additional ownership acceptance tests

- Initial `model_init`: both K/V pointers lie within the dedicated KV mapping, do not overlap the scratch arena, and have exact non-overlapping tensor extents.
- Allocation failure at every mapping step: all earlier mappings are released once and no partially initialized ownership fields escape.
- Restore prepare failure (metadata, stream read, unpack, geometry, capacity): active K/V pointers, mapping owner, chat position, options and PRNG remain byte-for-byte unchanged.
- Successful publish: new K/V pointers and owner fields agree; old KV mapping is unmapped exactly once after publication.
- Post-publish `munmap` failure: old owner is retained, a subsequent restore retries it, and persistent failure returns `-EBUSY` without changing the live session.
- Repeated restore and `model_free`: every superseded/current/retired KV mapping and the scratch/model mappings are unmapped exactly once, or ownership remains recorded for retry.
- BARE_METAL build retains its existing allocation path and does not accidentally unmap an arena subrange as an independent mapping.

## Runtime model and tokenizer identity gate
## Canonical model/layout fingerprint

The runtime-side fingerprint algorithm is fixed to the same 103-byte descriptor used by the metadata codec ABI: 39-byte domain tag `llm.asm/flashkv/qwen3-fastq8-layout/v1\0`, 32-byte exact model digest, then eight LE32 values in order: adapter schema 1, Qwen3 FAST_Q8=1 head-major layout ID 1, FP32 element type 1, little-endian ID 1, n_layers, n_kv_heads, head_dim, and effective max_seq. SHA-256 of those 103 bytes is the manifest/envelope `model_layout_fingerprint`. The runtime helper caches this independently from the model and tokenizer digests. Any change to this descriptor requires a new fingerprint domain/version.


The runtime must compare the sidecar's `model_digest` and `tokenizer_digest` against the exact artifact currently loaded by `model_init`. The FlashKV recovery metadata gate only proves that the sidecar agrees with its manifest; it does not prove that the loaded process has the same model or tokenizer.

For the current `.asmbin` v1/v2 layout, the canonical identity inputs are:

- `model_digest = SHA-256(file_bytes[0:HDR_FILE_SIZE])`, over the exact loaded `.asmbin` artifact.
- `tokenizer_digest = SHA-256(file_bytes[HDR_OFF_TOKENIZER:HDR_OFF_EMBED])`, over the packed tokenizer blob actually consumed by the NASM tokenizer.
- Before hashing, require the declared `HDR_FILE_SIZE` to equal the mapped file size and validate `0 <= HDR_OFF_TOKENIZER < HDR_OFF_EMBED <= HDR_FILE_SIZE`. Reject malformed offsets and integer overflow.

These are two distinct digests even though the tokenizer blob is contained in the full model artifact. They must be compared byte-for-byte with the decoded metadata before any candidate K/V mapping is published. A model name, path, file size, header geometry, or manifest fingerprint alone is not a substitute for either digest.

The exact `.asmbin` digest definition intentionally binds quantization, scale representation, tokenizer packing, weights, and model header. The tokenizer subrange digest makes tokenizer identity independently diagnosable. Any future format that changes tokenizer section boundaries must version this derivation rather than silently reinterpret it.

Implementation consequence: the Linux runtime needs a pure-NASM SHA-256 routine (no libc or external runtime dependency), cached in `g_ctx` after successful `model_init`. Hashing is a one-time load cost, not per-turn work. Benchmark its startup cost separately on the reference MSI before making performance claims. The Bare Metal path must not gain an unconditional multi-gigabyte hash pass; keep the digest operation behind the Linux restore-capable path or a future explicit build option.

Until these two runtime digests are computed and compared, the runtime publication adapter must fail closed. Geometry/layout matching alone is insufficient to resume a session safely.

## Runtime publication adapter ABI (llm.asm draft PR #12)

The current runtime-side publication adapter is defined as `qwen3_publish_restore(cfg)`, with a 64-byte config:

| Offset | Field |
|---:|---|
| 0 | candidate contiguous K/V mapping base |
| 8 | mapping length |
| 16 | candidate K pointer (must equal base) |
| 24 | candidate V pointer (must equal base + aligned tensor stride) |
| 32 | aligned physical tensor stride |
| 40 | pointer to the decoded 224-byte metadata envelope |
| 48 | metadata length (must be 224) |
| 56 | reserved zero |

The caller must supply a candidate mapping already populated by staged restore/unpack and a metadata envelope already accepted by the FlashKV decoder/CRC and recovery gates. The publisher independently checks metadata identity, layout fingerprint, geometry, chat position, sampling/PRNG fields, K/V extents, pointer relationships, alignment, and non-overlap with all live mappings, including the retired-owner range.

Return semantics:
- `0`: publication completed and the previous KV mapping was unmapped.
- `1`: publication completed, but unmapping the previous mapping failed; the new mapping is live and the old owner is retained in `CTX_KV_RETIRED_BASE/SIZE` for retry.
- `-EBUSY`: a previously retired mapping still cannot be unmapped; publication is refused and the current live session is unchanged.
- Negative: validation/prepare failure; live KV pointers and session globals remain unchanged, and the caller retains ownership of the candidate mapping.

This is a synchronous logical transition, not a lock-free atomic pointer swap. It may only be called by the sole session-manager thread between completed `run_tokens` calls, after worker dispatches have returned. It does not perform storage I/O, invoke the FlashKV manager, capture a live session, or prove resumed inference parity. The code remains in an unmerged draft PR and is not wired to a user-facing restore command.

## Required prepare/publish protocol

Prepare phase, with no live-state mutation:
1. Obtain one fully eligible candidate from `flashkv_recovery_scan_qwen3`.
2. Reload its exact manifest and canonical metadata sidecar; revalidate identity and tensor coverage.
3. Reconstruct the canonical stream with `flashkv_qwen3_restore_stream_at`.
4. Unpack K and V into separate physical staging arrays with `flashkv_qwen3_restore_unpack_tensors`.
5. Check staging extents, runtime geometry, model/tokenizer identity, options, context position, and exact PRNG ABI.
6. Establish ownership for the destination allocation before publication.

Publish phase, synchronously between `run_tokens` calls:
1. Confirm this is the only session-manager/inference caller and that the previous dispatcher returned with all worker completion slots satisfied.
2. Install the new K/V pointers and the associated arena ownership fields.
3. Install `g_chat_pos`, chat flags, generation options, and PRNG state as one logical main-thread transition.
4. Only after the new state is fully installed may the previous KV allocation be reclaimed.
5. On any prepare failure, discard all staging allocations and leave every live pointer/global unchanged.

The runtime currently has no dedicated transaction API for this multi-field transition. The implementation must add a small, audited main-thread publication function and explicit ownership/cleanup fields rather than writing scattered globals from a generic storage module.

## Acceptance gates before calling this live restore

- Source audit of every writer/reader of the affected context fields and globals at the pinned revision.
- A turn-boundary test proving no worker job remains outstanding when the manager runs.
- Allocation ownership tests proving old and new arenas are unmapped exactly once on success, failure, and shutdown.
- Sentinel tests proving every pre-publication failure leaves all live pointers/options/PRNG/chat position unchanged.
- Greedy continuation parity against an uninterrupted session.
- Sampling continuation parity after exact PRNG-state restore.
- Repeated park/restore cycles and context-boundary tests.
- A real runtime snapshot test; the existing file-backed FlashKV roundtrip is synthetic and does not establish this.

## Explicit non-claims

The FlashKV PR stack currently provides candidate eligibility, metadata/tensor validation, canonical stream reconstruction, and private physical K/V staging. It does not yet capture a live `llm.asm` session, publish runtime pointers, resume inference, or prove inference parity. No Qwen4 compatibility is implied; Qwen4 recurrent state requires a separate runtime audit and additional typed state objects.
