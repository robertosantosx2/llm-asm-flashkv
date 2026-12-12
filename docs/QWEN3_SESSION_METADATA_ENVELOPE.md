# Qwen3 session metadata envelope v1 — design contract

Status: design-only contract, stacked after the file-backed KV roundtrip. No runtime capture, persistence code, restore code, or llm.asm changes are included here. The format is deliberately fail-closed: a KV snapshot without this metadata is not a resumable chat session.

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
| chat_pos:u32 | Number of committed valid KV positions; must be <= max_seq. |
| session_flags:u32 | Explicit bitset for audited opt_chat, opt_think, and opt_raw semantics. Unknown bits are rejected. |
| temperature_f32_bits:u32 | Exact IEEE-754 binary32 bit pattern, not a decimal reformatting. |
| top_p_f32_bits:u32 | Exact IEEE-754 binary32 bit pattern. |
| sampling_mode:u32 | Explicit greedy/sampling mode. Unsupported modes fail closed. |
| rng_algorithm_id:u32 | Stable identifier for the exact PRNG algorithm/state ABI. |
| rng_state_len:u32 + rng_state[] | Opaque, pointer-free serialized PRNG state bytes; length bounded by the envelope format. |

All integer fields are little-endian. Floating-point values are preserved as raw binary32 bits and validated for the supported finite/range constraints before restore. No pointer, virtual address, arena offset, file descriptor, thread ID, or process-local handle may be serialized.

## 3. PRNG gate — intentionally unresolved until source ABI is pinned

The adapter audit established that saving only an RNG seed is insufficient; continuation requires the actual opt_rng state. It did not establish a stable, serializable PRNG state structure or algorithm identifier.

Consequently:

- The envelope format reserves an algorithm ID and bounded opaque state blob.
- A producer MUST provide a documented serializer for the exact PRNG implementation and version.
- A consumer MUST reject unknown algorithm IDs, unsupported state lengths, or invalid state encodings.
- A pointer to an RNG object, an address-derived token, or the original seed alone is never acceptable.
- If the exact runtime PRNG state ABI cannot be captured and restored, only deterministic greedy continuation may be supported; non-greedy session resume MUST fail closed.

Do not invent an RNG algorithm ID or state size from the option name. Pin these from the exact llm.asm source revision before implementing the producer/consumer.

## 4. Geometry and byte-count validation

For the supported Qwen3 FAST_Q8=1 layout:

- Physical K and V are separate FP32 arrays.
- Physical order is [layer][kv_head][position][head_dim].
- Canonical stream order is K followed by V; each tensor is [layer][kv_head][valid_position][head_dim].
- kv_dim = n_kv_heads * head_dim.
- valid_positions = chat_pos.
- total_kv_bytes = 2 * n_layers * chat_pos * n_kv_heads * head_dim * 4.

All products and additions MUST use checked arithmetic. The computed byte count MUST equal the manifest's total_kv_bytes and the sum of manifest entry valid_bytes. The physical source/destination extent MUST be independently checked using max_seq strides. Do not serialize unused positions [chat_pos,max_seq).

A restore MUST validate every metadata field, model/tokenizer digest, manifest identity, exact dimensions, layout ID, element representation, context bounds, RNG contract, record identity, record CRC, inventory coverage, and reconstructed byte count before publishing any destination pointers or session state.

## 5. Serialization and storage rules

The implementation PR MUST freeze a canonical binary encoding with:

- magic, major/minor version, header length, total encoded length;
- explicit fixed-width field offsets and zero-reserved regions;
- a maximum total envelope size and maximum RNG-state length;
- CRC-32C over the canonical envelope with the CRC field zeroed;
- exact-length validation (no trailing bytes);
- rejection of unknown major versions, unknown flags, non-zero reserved bytes, malformed floats, and integer overflow.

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
- verify runtime geometry, supported layout, options, context position, and PRNG serializer;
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
6. Context boundary tests: chat_pos=0, chat_pos=max_seq, and chat_pos=max_seq+1.
7. FP32 bit-pattern validation, including NaN, infinity, negative temperature/top-p, and values outside the accepted semantic range.
8. RNG known-answer roundtrip for every supported algorithm/state version; unknown algorithm and malformed state must fail closed.
9. File-backed sidecar commit/readback and corruption tests, including ambiguous post-rename directory-sync handling.
10. Separate-staging restore test proving the destination/live sentinel remains unchanged on every pre-publication failure.
11. Greedy continuation parity against uninterrupted inference; sampling parity only after exact PRNG state restore is proven.

The existing synthetic KV roundtrip remains useful but does not satisfy these session-resume tests.

## 8. Scope and compatibility boundary

This contract does not implement runtime probing, metadata capture, PRNG serialization, sidecar I/O, session management, worker quiescence, live pointer publication, or inference parity. It does not modify llm.asm, FAST_Q8, AVX2, AVX-VNNI, or batched prefill.

The next implementation step is to pin the exact runtime option and PRNG state ABI from the audited llm.asm revision, then implement the pure NASM envelope codec and its golden/corruption tests. Only after that should file-backed sidecar I/O and separate-arena restore be added.
