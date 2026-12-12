# Qwen3 FAST_Q8=1 KV adapter v1

Status: first standalone canonical tensor pack/unpack unit. This is not a runtime integration or a session manager.

## Scope and compatibility gate

The first adapter target is the audited Qwen3 Phase 1 FAST_Q8=1 physical cache layout:

`[layer][kv_head][position][head_dim]`

K and V are separate FP32 arrays. The adapter handles one tensor per call; the caller serializes K first and V second. FAST_Q8=0 is unsupported and must fail closed at the integration boundary. No runtime probing or inference-state mutation is performed by this module.

## Canonical stream

For each tensor, canonical bytes are emitted in ascending layer, KV-head, valid-position, and head-dimension order. Each FP32 element is copied as its original four bytes; no conversion or arithmetic occurs.

The canonical tensor byte length is `n_layers * n_kv_heads * valid_positions * head_dim * 4`. The physical stride between adjacent layer/head vectors is `max_seq * head_dim * 4`. The packer copies only the valid prefix of each physical vector and omits unused context capacity. The unpacker restores only that prefix and leaves every unused physical position untouched.

The full session stream is K tensor bytes followed immediately by V tensor bytes. The 3,968-byte FlashKV payload size is divisible by four, so a later block-stream layer can split the canonical byte stream at record boundaries without splitting an FP32 element.

## NASM API

Both routines use the System V AMD64 ABI and caller-owned buffers:

- `flashkv_qwen3_fastq8_pack_tensor(physical_src, canonical_dst, n_layers, n_kv_heads, max_seq, head_dim, valid_positions, dst_capacity, out_bytes)`
- `flashkv_qwen3_fastq8_unpack_tensor(canonical_src, physical_dst, n_layers, n_kv_heads, max_seq, head_dim, valid_positions, src_length, out_bytes)`

The final three arguments are stack-passed 64-bit values. The buffer-capacity/length argument must be at least the exact canonical byte length.

Return values: `0`, `-EINVAL`, `-EOVERFLOW`, or `-ENOSPC`. The output-length pointer is written only on success. Size and end-pointer arithmetic is checked before the first copy. The caller must supply valid mapped, non-overlapping source and destination ranges; buffer mapping/ownership and session quiescence are caller responsibilities.

K and V are separate invocations. Pack K at the stream base, then V at base + K byte length. Restore in the same order using the corresponding physical K/V destinations.

## Deliberate non-goals

- No FAST_Q8=0 position-major repacking.
- No Qwen3 runtime pointer discovery, chat metadata, PRNG capture, or model fingerprint generation.
- No FlashKV record allocation, manifest publication, generation reservation, or session transaction.
- No inference worker coordination, park/restore state machine, or cache pointer publication.
- No AVX2, AVX-VNNI, FAST_Q8 kernel, prefill, decode, or upstream llm.asm changes.

## Acceptance

The NASM test uses two layers, two KV heads, five physical positions, head dimension two, and three valid positions. It checks canonical byte order, omission of unused physical capacity, K-then-V composition, exact valid-prefix restoration, untouched destination tails, insufficient-capacity rejection, and invalid position bounds. The test is a static no-libc ELF and runs as part of `make check`.

File-backed record/manifest roundtrip is now covered by `tests/test_qwen3_stream_roundtrip.asm` and documented in `docs/QWEN3_STREAM_ROUNDTRIP.md`. Remaining before model integration: source/destination guard-page tests, binding the actual model/runtime fingerprint and metadata envelope, a restore into a separate staging arena, and inference-parity checks. Validate on the MSI only after the GitHub CI and source review pass. Full session restore additionally requires the chat metadata envelope and inference parity tests from the adapter audit.
