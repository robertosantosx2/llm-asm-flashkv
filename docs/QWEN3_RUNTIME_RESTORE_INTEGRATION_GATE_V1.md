# Qwen3 runtime restore integration gate v1

Status: source-audited integration contract only. No `llm.asm` files are modified by this document or by the FlashKV PR stack.

## Pinned runtime source

Audit target: `robertosantosx2/llm.asm` commit `677cd6c893ae884842c21d3776f44d4b0663148d`.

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

The K and V caches are separate FP32 arrays. Under `FAST_Q8=1`, `transformer_forward` stores them in head-major order `[layer][kv_head][position][head_dim]`, with `max_seq * head_dim * 4` bytes between adjacent KV heads. This matches the narrow FlashKV Qwen3 adapter contract.

`model_init` builds one anonymous arena containing scratch buffers and both KV caches, records its base/size in `CTX_ARENA_BASE/SIZE`, and relocates twenty `CTX_BUF_*` offsets to absolute pointers. `model_free` unmaps that arena and the model-file mapping. Replacing only the K/V pointers with separately mapped staging buffers would therefore require explicit new ownership fields and cleanup; simply overwriting the two pointers would leak memory and make ownership ambiguous.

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

## Refined KV allocation ownership design

The source audit identifies a concrete ownership strategy for the Linux Qwen3 runtime. Avoid replacing only `CTX_BUF_K_CACHE` and `CTX_BUF_V_CACHE` while they remain subranges of the original activation arena: `model_free` owns and unmaps that entire arena, which also contains scratch buffers.

For the Linux restore-capable path, split the KV cache into one dedicated anonymous mapping:
- Keep the activation/scratch arena for the other 18 buffers.
- Allocate one contiguous KV mapping of `2 * tensor_bytes`, where `tensor_bytes = n_layers * max_seq * kv_dim * sizeof(float)`, with checked multiplication/addition and page-aligned mapping semantics.
- Set K to the mapping base and V to base + tensor_bytes. Store the mapping base and full mapping length in explicit context ownership fields appended after the existing context fields; increase `CTX_SIZE` accordingly.
- Do not include the two KV pointers in the scratch-arena offset-relocation loop. Preserve the existing combined-arena path for BARE_METAL until that allocator's ownership semantics are separately audited.
- Extend `model_free` to release the active KV mapping exactly once in addition to the scratch arena and model mapping. Error paths in `model_init` must unwind any successfully allocated mapping before returning.

A restore candidate can then be unpacked directly into a newly allocated private contiguous KV mapping (K at base, V at base + tensor_bytes). The prepare phase owns this mapping but does not touch live context fields. At the turn boundary, publication installs both KV pointers and the mapping base/length together with session globals; only after publication succeeds is the old KV mapping unmapped. A failed prepare discards only the candidate mapping and leaves the active mapping and every live global untouched.

This split-mapping strategy avoids copying the restored K/V arrays a second time, avoids retaining one leaked mapping per restore, keeps scratch buffers stable, and gives repeated park/restore a simple single-owner lifecycle. It is a proposed runtime change, not an implemented capability in the current FlashKV PR stack.

### Additional ownership acceptance tests

- Initial `model_init`: both K/V pointers lie within the dedicated KV mapping, do not overlap the scratch arena, and have exact non-overlapping tensor extents.
- Allocation failure at every mapping step: all earlier mappings are released once and no partially initialized ownership fields escape.
- Restore prepare failure (metadata, stream read, unpack, geometry, capacity): active K/V pointers, mapping owner, chat position, options and PRNG remain byte-for-byte unchanged.
- Successful publish: new K/V pointers and owner fields agree; old KV mapping is unmapped exactly once after publication.
- Repeated restore and `model_free`: every superseded/current KV mapping and the scratch/model mappings are unmapped exactly once.
- BARE_METAL build retains its existing allocation path and does not accidentally unmap an arena subrange as an independent mapping.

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
