# Qwen3 recovery tensor coverage v1

Status: pure NASM manifest/metadata compatibility verifier. It is now a mandatory gate in `flashkv_recovery_scan_qwen3`; it is not a restore implementation.

## API

`flashkv_qwen3_recovery_verify_tensor_coverage(rdi=validated_manifest, rsi=exact_manifest_bytes, rdx=validated_metadata[224])`

The function re-runs manifest validation before trusting inventory fields. Metadata must already have passed the Qwen3 sidecar codec/identity gate.

## Enforced contract

- Only adapter schema 1, Qwen3 FAST_Q8=1 head-major layout ID 1, FP32 element type 1, and little-endian representation 1 are accepted.
- Manifest adapter contract and element type must match the metadata envelope.
- The exact canonical stream length is computed with checked arithmetic:
  `2 * n_layers * n_kv_heads * head_dim * chat_pos * 4`.
- That length must equal manifest `total_kv_bytes`.
- Entry count must equal `ceil(total_kv_bytes / 3968)`.
- Logical block IDs must form one contiguous sequence from the first manifest ID. The first ID remains an opaque caller-selected base; all subsequent IDs must be base + entry index.
- Each entry payload length must be exactly 3968 bytes except the final entry, which must equal the exact remaining tail (1..3968).
- No missing, extra, overlapping, gapped, or short/oversized stream chunks are accepted.

Manifest validation independently enforces strict logical-ID ordering, entry reserved fields, per-entry length bounds, checksums, and exact total-byte sum. Record verification independently binds each entry to its actual physical record.

## Recovery integration

After the candidate's metadata sidecar is loaded and identity-bound, `flashkv_recovery_scan_qwen3` invokes this verifier before retaining candidate eligibility. Any failure clears the complete candidate count; no partial set or older-generation fallback is published.

This verifies canonical stream coverage and geometry, not the physical tensor pointer mapping in a live runtime. A future restore adapter must still verify destination arena extents and publish K/V pointers only after full staging validation.
