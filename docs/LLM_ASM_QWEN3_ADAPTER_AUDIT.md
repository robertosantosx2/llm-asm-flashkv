# Qwen3 adapter audit for llm.asm

Status: **source audit and adapter design only**. No llm.asm runtime files are modified. This document pins the first integration target to the current Qwen3 Phase 1 implementation in the downstream fork and defines the compatibility gates an adapter must satisfy before any KV bytes may be parked or restored.

## Source revision and policy boundary

Audited downstream fork: [robertosantosx2/llm.asm](https://github.com/robertosantosx2/llm.asm), source commit [677cd6c893ae884842c21d3776f44d4b0663148d](https://github.com/robertosantosx2/llm.asm/commit/677cd6c893ae884842c21d3776f44d4b0663148d).

Relevant source:
- [shared/constants.inc](https://github.com/robertosantosx2/llm.asm/blob/677cd6c893ae884842c21d3776f44d4b0663148d/shared/constants.inc) — runtime context offsets, including `CTX_MAX_SEQ`, `CTX_KV_DIM`, `CTX_BUF_K_CACHE`, and `CTX_BUF_V_CACHE`.
- [shared/transformer.asm](https://github.com/robertosantosx2/llm.asm/blob/677cd6c893ae884842c21d3776f44d4b0663148d/shared/transformer.asm) — anonymous arena allocation and the KV store/attention layout.
- [01-qwen3-inference/main.asm](https://github.com/robertosantosx2/llm.asm/blob/677cd6c893ae884842c21d3776f44d4b0663148d/01-qwen3-inference/main.asm) — chat position, prompt/decode lifecycle, and runtime options.
- [CONTRIBUTING.md](https://github.com/robertosantosx2/llm.asm/blob/677cd6c893ae884842c21d3776f44d4b0663148d/CONTRIBUTING.md) — upstream scope.

The fork's contribution policy explicitly keeps heavy host-side wrappers and general runtime glue out of upstream `main`; downstream ports and wrappers belong in their own repository and may be listed through an Ecosystem issue/PR. Therefore FlashKV remains a separate optional subsystem. No direct KV-storage code should be added to the llm.asm core without a maintainer-approved, narrowly scoped exception. The preferred future upstream change is an Ecosystem link, not a storage-engine integration.

## Observed Qwen3 KV representation

The current Phase 1 engine allocates one anonymous mmap arena containing scratch/activation buffers, token buffers, and both KV arrays. The KV arrays are distinct regions inside that arena:
- `CTX_BUF_K_CACHE`: K cache base.
- `CTX_BUF_V_CACHE`: V cache base.
- Each array has `n_layers * max_seq * kv_dim * 4` bytes.
- Element representation is FP32 (4 bytes per element).
- `kv_dim = n_kv_heads * head_dim`.

The whole arena must **never** be persisted as KV: it also contains mutable scratch, logits/probabilities, token buffers, RoPE tables, and other non-session data. The adapter must address only the exact K and V ranges and must validate all multiplication/addition/alignment operations before reading or writing.

### Compile-time layout distinction

The physical layout is selected by the compile-time `FAST_Q8` macro in `shared/transformer.asm`; this is independent of the fact that the KV elements themselves are FP32.

| Build | Physical order | Address formula (element index) |
|---|---|---|
| `FAST_Q8=1` | `[layer][kv_head][position][head_dim]` | `(((layer * n_kv_heads + kv_head) * max_seq + position) * head_dim + d)` |
| `FAST_Q8=0` | `[layer][position][kv_head][head_dim]` | `(((layer * max_seq + position) * n_kv_heads + kv_head) * head_dim + d)` |

For both builds, K and V are separate arrays with the same shape and byte extent. In the `FAST_Q8=1` path the source explicitly copies one head vector at a time into head-major storage; the legacy path copies the full KV vector at each position. An adapter must identify the build/layout at compile time or through an explicit immutable layout identifier. It must not guess from the model name or infer the layout from a sample buffer.

**Initial implementation recommendation:** support only the audited `FAST_Q8=1` head-major layout first, fail closed for `FAST_Q8=0`, and add the legacy layout only with its own byte-exact round-trip tests. This avoids silently restoring bytes under the wrong physical ordering.

## Session boundary and non-KV state

The chat loop stores the number of committed cache positions in `g_chat_pos`. `run_tokens` reads that value as the starting prefill position and updates it only after the inference turn has completed its KV writes, including the assistant end-of-turn tokens when applicable. The `/clear` command resets `g_chat_pos` to zero.

A safe park point is therefore **after** `run_tokens` has returned to the chat loop, never during prefill/decode, a transformer call, or a worker operation. The caller must additionally prove that all worker threads are quiescent and no other code can mutate the session's cache.

KV bytes alone are not sufficient to resume the same chat behavior. At minimum the adapter/session envelope must also preserve and validate:
- `g_chat_pos` (number of valid positions; must be <= `CTX_MAX_SEQ`);
- `opt_chat`, `opt_think`, and `opt_raw` semantics;
- `opt_temp` and `opt_topp` when sampling behavior is to continue;
- PRNG state (`opt_rng` target/state, not merely the original seed) when non-greedy continuation is supported;
- exact model/tokenizer identity and the effective context length;
- any additional generation/session options that affect token construction or future inference.

This list is a minimum audit result, not a claim that the current FlashKV manifest v1 already encodes these fields. The manifest binds model/KV identity and block inventory; application-level chat state needs a versioned adapter metadata envelope or a separately committed session metadata object bound to the same session ID and generation. Until that exists, only a KV snapshot can be validated, not a fully resumable chat session.

## Canonical adapter stream

Do not make FlashKV logical block IDs depend on the engine's physical address order. Define a canonical byte stream for the adapter:
1. K tensor bytes in a documented canonical order.
2. V tensor bytes in the same canonical order.
3. For each tensor, order by `layer, kv_head, position, head_dim`, regardless of the runtime's physical layout.

For `FAST_Q8=1`, this can be copied as contiguous head-major ranges. For `FAST_Q8=0`, the adapter must transpose/repack from position-major to canonical order on park and reverse the operation on restore; alternatively it must reject that build until a separately tested path exists.

The stream length is:

`total_kv_bytes = 2 * n_layers * max_seq * n_kv_heads * head_dim * sizeof(float32)`

For a live session, only positions `[0, g_chat_pos)` contain semantically valid KV. The serialized length should therefore use `g_chat_pos`, not the configured maximum context:

`valid_kv_bytes = 2 * n_layers * g_chat_pos * n_kv_heads * head_dim * 4`

The adapter must still gather from the physical max-sequence strides; it must not serialize unused capacity between valid positions in head-major layout. Use checked arithmetic and exact byte coverage. FlashKV's 3,968-byte payload is divisible by four, so canonical FP32 byte streams can be split without breaking element boundaries, but a block may cross a head or layer boundary. The manifest inventory must describe the exact canonical byte ranges and valid final-block length.

## Fingerprint and compatibility gates

The model/layout fingerprint must change when any of these change:
- architecture/configuration and tensor geometry (`n_layers`, `n_kv_heads`, `head_dim`, `kv_dim`);
- KV element representation and endianness;
- compile-time physical layout (`FAST_Q8` head-major vs legacy position-major), unless the adapter canonicalizes both into the same declared stream;
- RoPE/KV semantics or any future cache packing/quantization/scales;
- adapter serialization version and metadata schema.

The adapter must compare exact runtime dimensions and computed byte lengths against the manifest before touching the destination cache. A matching model name or weight filename is not a compatibility proof.

## Proposed staged implementation

1. **Read-only adapter probe:** expose dimensions, K/V base pointers, valid position count, compile-time layout ID, and session options; calculate exact source ranges without copying or mutating state.
2. **Canonical pack/unpack unit:** deterministic byte-exact conversion for the supported layout, including partial final blocks and guard bytes around source/destination.
3. **Snapshot round trip:** copy to a separate staging buffer, serialize to FlashKV records, reload, unpack into a second staging buffer, and compare the valid K and V bytes exactly.
4. **Session metadata commit:** bind chat position/options/PRNG state to the same session ID and generation. Do not release source KV before durable commit is unambiguous.
5. **Restore publication:** validate every record and metadata field, reconstruct a separate arena/cache, and publish the restored pointers/state atomically only after complete validation.
6. **Inference parity:** resume the same prompt continuation from the restored cache and compare greedy token IDs against an uninterrupted in-memory run. Test sampling separately with restored PRNG state.

Every stage is default-off. A failure leaves the ordinary in-memory cache untouched. No active-decode paging, lazy block fetch, sparse KV skipping, or performance claim is included.

## Scope decision

The standalone FlashKV repository is the correct home for the adapter and session-manager work. The current restart-recovery implementation in [PR #3](https://github.com/robertosantosx2/llm-asm-flashkv/pull/3) supplies discovery/verification primitives but does not activate or restore an llm.asm session. A future adapter PR must be separate from the storage/recovery PR and must not modify the AVX2, AVX-VNNI, FAST_Q8, or batched-prefill kernels.

No MSI validation is required for this source-only audit. Runtime adapter work will require the MSI after the pack/unpack and round-trip tests exist.
