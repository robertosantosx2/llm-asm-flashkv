# Qwen3 session metadata envelope v1 — binary codec ABI

Status: wire ABI for the pure NASM codec. The codec is implemented and CI-tested in PR #24; generation-specific sidecar I/O remains future work. This document refines the semantic contract in `QWEN3_SESSION_METADATA_ENVELOPE.md`.

## 1. Fixed envelope

Version 1 is exactly 224 bytes. There are no optional extensions, variable-length fields, trailing bytes, or pointers. All integers are unsigned little-endian unless explicitly stated. The CRC is CRC-32C (Castagnoli), using the repository's `flashkv_crc32c` convention.

| Offset | Size | Field | v1 rule |
|---:|---:|---|---|
| 0 | 8 | magic | ASCII bytes `FKVQ3SM1` |
| 8 | 2 | major_version | 1 |
| 10 | 2 | minor_version | 0 |
| 12 | 2 | header_bytes | 224 |
| 14 | 2 | total_bytes | 224 |
| 16 | 4 | envelope_flags | 0; unknown bits rejected |
| 20 | 4 | crc32c | CRC over all 224 bytes with bytes 20..23 zeroed |
| 24 | 16 | session_id | Exact nonzero 128-bit identifier; not all zero |
| 40 | 8 | generation | Nonzero |
| 48 | 32 | model_layout_fingerprint | Exact 32-byte manifest identity |
| 80 | 32 | model_digest | Exact model artifact/canonical identity digest; nonzero |
| 112 | 32 | tokenizer_digest | Exact tokenizer asset/config digest; nonzero |
| 144 | 4 | adapter_schema | 1 for the audited Qwen3 FAST_Q8=1 adapter |
| 148 | 4 | kv_layout_id | 1 = Qwen3 FAST_Q8=1 head-major `[layer][kv_head][position][head_dim]` |
| 152 | 4 | kv_element_type | 1 = raw IEEE-754 binary32 bytes |
| 156 | 4 | endianness | 1 = little-endian |
| 160 | 4 | n_layers | Nonzero |
| 164 | 4 | n_kv_heads | Nonzero |
| 168 | 4 | head_dim | Nonzero |
| 172 | 4 | max_seq | Nonzero |
| 176 | 4 | chat_pos | 1..max_seq |
| 180 | 4 | max_gen_tokens | Nonzero |
| 184 | 4 | session_flags | Bit 0 opt_chat, bit 1 opt_think, bit 2 opt_raw; other bits rejected; bit 0 required for resumable interactive chat |
| 188 | 4 | temperature_f32_bits | Exact finite binary32; finite values <= 0.0 are greedy, values > 0.0 are sampling; preserve the original bits |
| 192 | 4 | top_p_f32_bits | Exact finite binary32 in (0,1] |
| 196 | 4 | sampling_mode | 0 = greedy (finite temperature <= 0), 1 = sampling (positive temperature) |
| 200 | 4 | rng_algorithm_id | 1 = audited xorshift64* state transition |
| 204 | 8 | rng_state | Exact nonzero current 64-bit state |
| 212 | 12 | reserved | All zero |

The magic is the literal eight-byte sequence, not a host-endian integer. The session ID, fingerprints, and digests are opaque byte arrays. Their digest algorithms and canonical input definitions are supplied by the caller/model loader; this codec only validates required nonzero identity bytes and exact equality against caller-provided expected values.

## 2. CRC and canonicalization

Encoding MUST zero all 224 destination bytes before writing fields. Reserved bytes and flags therefore serialize as zero. The CRC field is zero while calculating CRC-32C over the complete 224-byte envelope, then receives the resulting little-endian 32-bit value.

Decoding MUST first require an exact input length of 224 bytes, verify magic/version/lengths/flags/reserved bytes, copy the envelope into bounded scratch storage or calculate CRC in a way that logically zeroes bytes 20..23, and compare the stored CRC. No decoded output field may be published until every structural and semantic validation succeeds.

The codec must not modify input bytes. On any failure, the caller-provided decoded-output structure remains byte-for-byte unchanged. Encoding similarly leaves the destination and output length unchanged on validation failure; successful output length is exactly 224.

## 3. Semantic validation

The v1 decoder/encoder must reject:

- zero session ID, generation, model digest, tokenizer digest, or model/layout fingerprint;
- adapter schema, layout, element type, or endianness other than the exact v1 constants;
- zero geometry fields, `chat_pos=0`, or `chat_pos>max_seq`;
- zero `max_gen_tokens`;
- unknown session flag bits or `opt_chat=0` for the resumable-chat profile;
- NaN, infinity, or temperature/mode disagreement; finite negative temperatures and negative zero are preserved as greedy modes;
- top-p that is NaN, infinity, zero, negative, or greater than one;
- sampling mode other than 0/1;
- RNG algorithm other than 1 or zero RNG state;
- nonzero envelope flags or reserved bytes;
- any arithmetic overflow when the adapter separately computes expected KV byte counts.

The temperature rule follows the audited runtime branch: sampling is selected only when `opt_temp > 0.0f`; finite values <= 0.0f are greedy. Preserve the exact binary32 bits, including negative values and negative zero, because the runtime parser stores the parsed value without normalization. NaN and infinities are rejected by the persistence contract even though the CLI parser itself does not establish that validation. The sampling_mode field must agree with this numeric comparison; the codec must not rewrite temperature bits.

The codec does not calculate the KV tensor byte count in v1. The adapter/coordinator must use checked multiplication for `2 * n_layers * n_kv_heads * chat_pos * head_dim * 4`, compare it to manifest v1 total bytes and inventory sum, and independently validate physical extents using `max_seq` strides.

## 4. Identity binding

After structural decode, a separate match routine compares:

- session ID at 24..39;
- generation at 40..47;
- model/layout fingerprint at 48..79;

against the validated manifest and generation journal. Model and tokenizer digests must then match the exact runtime-loaded artifacts. The manifest v1 format does not bind the sidecar CRC/digest cryptographically; this remains accidental-corruption protection plus identity cross-check, not authenticity.

### Canonical model/layout fingerprint derivation

For the audited Qwen3 FAST_Q8=1 adapter, the 32-byte `model_layout_fingerprint` is no longer an opaque caller-selected value. It is SHA-256 of exactly 103 bytes:

1. 39-byte domain tag: `llm.asm/flashkv/qwen3-fastq8-layout/v1\0`.
2. The exact 32-byte `model_digest`.
3. Eight little-endian u32 values, in order: `adapter_schema=1`, `kv_layout_id=1`, `kv_element_type=1`, `endianness=1`, `n_layers`, `n_kv_heads`, `head_dim`, `max_seq`.

The model digest is SHA-256 of the exact `.asmbin` artifact bytes `[0:HDR_FILE_SIZE]`; the tokenizer digest is independently SHA-256 of the packed tokenizer bytes `[HDR_OFF_TOKENIZER:HDR_OFF_EMBED]`. The full model digest already binds the tokenizer bytes, while the separate tokenizer digest provides an explicit independent compatibility check.

The geometry uses the effective runtime `max_seq`, not a model-family default. Any change to the domain tag, field order, identifiers, widths, or geometry definition requires a new fingerprint domain/version. Manifest creation, metadata encoding, recovery matching, and the llm.asm runtime must use these exact bytes.

## 5. NASM API contract

The implementation should expose:

- `flashkv_qwen3_metadata_encode(src_fields, dst, capacity, out_bytes)`: returns 0 or negative errno; writes exactly 224 bytes and sets `out_bytes=224` only on success.
- `flashkv_qwen3_metadata_decode(src, src_bytes, dst_fields)`: returns 0 or negative errno; publishes the complete decoded fields only on success.
- `flashkv_qwen3_metadata_matches(decoded_fields, expected_identity)`: returns 0 or `-ESTALE`.

The input field block is a 224-byte wire-shaped structure at the offsets above. It must contain the fixed magic/version/length/flags and semantic fields; its CRC field is ignored by encode. Encode writes the canonical 224-byte envelope to a distinct destination and publishes `out_bytes=224` only after success. Decode requires exactly 224 source bytes and writes the complete validated envelope to a distinct destination only after success. The match routine compares session ID, generation, and model/layout fingerprint at their wire offsets against an expected 224-byte wire-shaped identity block. All three routines use SysV AMD64; the exact register contracts are listed above. Callers own buffer mapping, non-overlap, runtime quiescence, digest production, and checked tensor-geometry arithmetic.

## 6. Required codec tests

- Fixed 224-byte golden vector with independently calculated CRC-32C.
- Encode/decode roundtrip preserving every field and all FP32 bit patterns accepted by v1.
- Reject lengths 0, 223, 225, and a larger bounded input; reject trailing bytes.
- Mutate each fixed header field, flags, every reserved byte, and CRC.
- Zero identity/generation/digest cases and mismatched manifest identity.
- Geometry boundaries: chat_pos 1, chat_pos max_seq, chat_pos max_seq+1, and zero geometry.
- FP32: +0 and -0 greedy, finite negative greedy, positive sampling, NaN, ±infinity, top-p 0, top-p 1, and top-p >1.
- Unknown adapter/layout/type/endian/PRNG IDs and zero RNG state.
- Sentinel-preserving decode failure for every malformed case; encode destination and output-length sentinels unchanged on failure.
- Static no-libc ELF and integration into `make check`.

## 7. Implementation boundary

This ABI remains Qwen3-specific and does not encode generic typed state objects or Qwen4 recurrent state. The model-neutral object architecture will carry a future session-envelope version and object inventory; do not repurpose this 224-byte v1 envelope or manifest v1 reserved bytes for Qwen4.

After the pure codec passes golden/corruption tests, implement generation-specific sidecar publication/readback. Keep the existing source KV intact through ambiguous durability outcomes. The KV manifest remains the final commit marker.
