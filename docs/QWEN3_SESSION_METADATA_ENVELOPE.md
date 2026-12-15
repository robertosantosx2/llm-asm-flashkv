# Qwen3 session metadata envelope v1 — design contract

Status: format contract. The pure NASM codec, sidecar I/O, manifest-last commit gate, recovery gates, private staging restore, and bounded physical-K/V record builder now exist in the draft PR stack. A durable live-capture coordinator and llm.asm turn-boundary integration are still missing. The format is deliberately fail-closed: a KV snapshot without this metadata is not a resumable chat session.

## 1. Purpose and transaction boundary

The KV stream and the chat execution state are separate objects:

- The existing KV manifest v1 binds session ID, generation, model/layout fingerprint, adapter contract, element type, total canonical KV bytes, and logical-block inventory.
- This envelope binds the execution state required to interpret and continue that KV cache.

Both objects MUST carry the same 16-byte session ID, non-zero generation, and 32-byte model/layout fingerprint. A restore MUST reject any mismatch before writing to a destination cache.

The envelope is a versioned sidecar object, not bytes appended to the canonical K-then-V tensor stream. It MUST be committed durably before the generation-specific KV manifest is published. The KV manifest remains the final commit marker: a generation without a valid manifest is not a parked session. Recovery MUST require both the manifest and its matching envelope; it MUST NOT infer resumability from KV records alone.

The current manifest v1 has no metadata digest field. Therefore v1 binding is by exact session ID + generation + fingerprint, with the envelope's own CRC-32C for accidental corruption detection. This is not an authenticity mechanism. If cryptographic binding against deliberate substitution is required, define manifest v2 with an envelope digest before production use; do not silently repurpose reserved v1 bytes.

## 2. Required semantic fields

The v1 semantic contract includes:

| Field | Requirement |
|---|---|
| session_id[16] | Exact session identity; must equal manifest/session journal identity. |
| generation:u64 | Non-zero; must equal manifest and generation journal. |
| model_layout_fingerprint[32] | Exact adapter/model/KV compatibility identity; must equal manifest fingerprint. |
| model_digest[32] | Digest of the exact model artifact or canonical model identity supplied by the model loader. A filename or model name is insufficient. |
| tokenizer_digest[32] | Digest of the exact tokenizer assets/configuration used to construct tokens. |
| adapter_schema:u32 | Exact canonical KV adapter schema version. |
| kv_layout_id:u32 | Explicit supported physical layout identifier; v1 accepts only the audited FAST_Q8=1 head-major layout. |
| kv_element_type:u32 | FP32 identifier for this adapter. |
| endianness:u32 | Little-endian identifier; unsupported representations fail closed. |
| n_layers:u32 | Exact runtime layer count. |
| n_kv_heads:u32 | Exact runtime KV-head count. |
| head_dim:u32 | Exact runtime head dimension. |
| max_seq:u32 | Effective configured context capacity, not a model-family default. |
| chat_pos:u32 | Number of committed valid KV positions; for a parkable manifest-v1 snapshot, 1..max_seq. |
| max_gen_tokens:u32 | Exact opt_max_tok limit governing the next generation turn. |
| session_flags:u32 | Explicit bitset for opt_chat, opt_think, and opt_raw semantics. A resumable interactive chat requires opt_chat=1. Unknown bits are rejected. |
| temperature_f32_bits:u32 | Exact IEEE-754 binary32 bit pattern of opt_temp. |
| top_p_f32_bits:u32 | Exact IEEE-754 binary32 bit pattern of opt_topp. |
| sampling_mode:u32 | Derived mode: greedy when opt_temp <= 0.0f; sampling when opt_temp > 0.0f. |
| rng_algorithm_id:u32 | Stable identifier for the exact PRNG algorithm/state ABI below. |
| rng_state:u64 | Exact current opt_rng state, not the original seed and not a pointer. |

All integer fields are little-endian. Floating-point values are preserved as raw binary32 bits and validated for finite, supported semantic ranges before restore. No pointer, virtual address, arena offset, file descriptor, thread ID, or process-local handle may be serialized.

## 3. Audited PRNG ABI

The exact audited runtime source is robertosantosx2/llm.asm commit 4fec518a2a6f6fb8f7eae85fbf79625251ba4dba:

- 01-qwen3-inference/main.asm stores opt_rng as one 64-bit state word. The --seed parser maps a zero seed to 1.
- pick_next_token passes the address of opt_rng to sample_top_p only when opt_temp > 0.0f. Greedy argmax does not advance the PRNG.
- shared/math.asm sample_top_p uses xorshift64* and writes the updated state back before converting the generated value to a 24-bit uniform sample.

For this exact audited implementation, reserve rng_algorithm_id=1 for xorshift64* with this transition (all operations modulo 2^64):

1. x = state XOR (state >> 12)
2. x = x XOR (x << 25)
3. x = x XOR (x >> 27)
4. state' = x
5. output_word = x * 0x2545F4914F6CDD1D

The persisted state is the 64-bit state' after the last completed sampling call. The multiplication output is not the state. State zero is invalid. The serialized state length is exactly 8 bytes, little-endian.

This algorithm ID is scoped to the audited source revision and exact transition above. Any change to the PRNG algorithm, state transition, sampling-consumption behavior, or state representation requires a new algorithm ID or envelope compatibility version. A model seed alone is never sufficient. Greedy sessions still carry the current state word so a later supported switch to sampling has the same state, although greedy inference itself does not consume it.

The audited code does not establish a safe atomic publication primitive for changing opt_rng together with cache pointers and chat options. That remains a separate runtime synchronization gate.

## 4. Geometry and byte-count validation

For the supported Qwen3 FAST_Q8=1 layout:

- Physical K and V are separate FP32 arrays.
- Physical order is [layer][kv_head][position][head_dim].
- Canonical stream order is K followed by V; each tensor is [layer][kv_head][valid_position][head_dim].
- kv_dim = n_kv_heads * head_dim.
- valid_positions = chat_pos.
- total_kv_bytes = 2 * n_layers * chat_pos * n_kv_heads * head_dim * 4.

All products and additions MUST use checked arithmetic. The computed byte count MUST equal the manifest's total_kv_bytes and the sum of manifest entry valid_bytes. The physical source/destination extent MUST be independently checked using max_seq strides. Do not serialize unused positions [chat_pos,max_seq).

A parkable manifest-v1 snapshot cannot have chat_pos=0 because manifest v1 requires non-zero total_kv_bytes. An empty chat after /clear is therefore not a KV snapshot under this format; it needs a separate empty-session representation or must remain unparked.

A restore MUST validate every metadata field, model/tokenizer digest, manifest identity, exact dimensions, layout ID, element representation, context bounds, RNG algorithm/state, record identity, record CRC, inventory coverage, and reconstructed byte count before publishing any destination pointers or session state.

## 5. Serialization and storage rules

The implementation PR MUST freeze a canonical binary encoding with:

- magic, major/minor version, header length, total encoded length;
- explicit fixed-width field offsets and zero-reserved regions;
- a maximum total envelope size;
- CRC-32C over the canonical envelope with the CRC field zeroed;
- exact-length validation (no trailing bytes);
- rejection of unknown major versions, unknown flags, non-zero reserved bytes, malformed floats, zero PRNG state, and integer overflow.

The envelope MUST be stored as a generation-specific sidecar under a basename derived only from the session ID and generation. Use the existing trusted-dirfd/basename-only file APIs. Publish it through temp-file creation, full write, fdatasync, close, renameat2(RENAME_NOREPLACE), and directory fsync. A post-rename directory-sync error is indeterminate: retain the in-memory source KV and reconcile on restart.

Commit order:

1. Capture metadata only at a safe park point after run_tokens returns and all workers are quiescent.
2. Reserve generation and append-only KV slots under the global writer lock.
3. Persist and read back all KV records; reconstruct and byte-compare in a separate staging buffer.
4. Serialize, persist, reload, validate, and identity-check the metadata envelope.
5. Publish the KV manifest last. Only an unambiguous successful manifest publication can make the generation discoverable as parked.
6. Retain source KV until the caller has reconciled every ambiguous I/O result and confirmed the durable commit.

The exact sidecar naming and loader API must be frozen in the implementation ABI document. The restart scanner must remain read-only; it must not repair or mutate sidecars.

## 6. Restore publication contract

Restore is a two-phase operation:

Prepare (no live-state mutation):
- load and validate manifest and envelope;
- verify exact session/generation/fingerprint and model/tokenizer digests;
- verify runtime geometry, supported layout, options, context position, and PRNG algorithm/state;
- load and validate every referenced record;
- reconstruct K and V into a separate staging arena/buffer;
- verify exact canonical byte coverage and any staging guard regions.

Publish (single logical transition):
- require worker quiescence and ownership of the session;
- publish K/V pointers, chat_pos, options, and PRNG state together under the runtime's synchronization contract;
- if any precondition fails, discard staging and leave the original live cache and options untouched.

The current llm.asm source audit does not yet establish a safe atomic publication primitive for its context pointers/options. No code in this repository may claim live restore or mutate llm.asm runtime state until that contract is independently audited and approved.

## 7. Required tests before implementation can be considered complete

1. Canonical encode/decode byte-for-byte test with fixed golden bytes.
2. CRC, magic, version, header/total length, reserved-byte, truncation, and trailing-byte rejection.
3. Sentinel-preserving failure tests for every invalid field and insufficient capacity.
4. Overflow tests for every geometry and length calculation.
5. Model digest, tokenizer digest, session ID, generation, and fingerprint mismatch matrix.
6. Context boundary tests: chat_pos=1, chat_pos=max_seq, and chat_pos=max_seq+1; empty chat is explicitly not parkable in manifest v1.
7. FP32 bit-pattern validation, including NaN, infinity, negative temperature, invalid top-p, and values outside the accepted semantic range.
8. PRNG known-answer tests for algorithm ID 1, exact 8-byte state roundtrip, zero-state rejection, and unknown algorithm rejection.
9. File-backed sidecar commit/readback and corruption tests, including ambiguous post-rename directory-sync handling.
10. Separate-staging restore test proving the destination/live sentinel remains unchanged on every pre-publication failure.
11. Greedy continuation parity against uninterrupted inference; sampling parity only after exact PRNG state restore is proven.

The existing synthetic KV roundtrip remains useful but does not satisfy these session-resume tests.

## 8. Scope and compatibility boundary

This contract does not implement runtime probing, metadata capture, PRNG serialization, sidecar I/O, session management, worker quiescence, live pointer publication, or inference parity. It does not modify llm.asm, FAST_Q8, AVX2, AVX-VNNI, or batched prefill.

The next implementation step is a durable capture coordinator: reserve generation and append-only slots under the writer lock; stream bounded records from the quiescent runtime K/V arrays; persist payloads before committed headers; read back and validate every record; build the manifest inventory; publish the metadata sidecar; and publish the KV manifest last. It must retain the live source K/V until the final manifest commit is unambiguous. Only after that storage path is tested should llm.asm add the turn-boundary hook that supplies the session ID, exact metadata envelope, and live tensor pointers.
