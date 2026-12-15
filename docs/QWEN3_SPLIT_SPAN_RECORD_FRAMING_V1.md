# Qwen3 physical K/V record framing v1

Status: in-memory record framing only; no file writes or runtime capture are performed.

## Purpose

The Qwen3 FAST_Q8=1 physical cache layout is [layer][kv_head][position][head_dim], with K and V in separate physical arrays. Each layer/head vector reserves max_seq positions, while the canonical session stream includes only valid_positions. A simple contiguous read of tensor_bytes from each physical base would serialize unused context tails and omit later active prefixes. This helper explicitly walks the physical vector stride and emits only valid prefixes.

A full-size contiguous K || V staging allocation is avoided. The helper gathers at most one FlashKV payload (3968 bytes) on the stack, including records that cross a head-vector boundary or the K-to-V boundary.

## ABI

The single config descriptor is 64 bytes:

| Offset | Field |
|---:|---|
| +0 | writable 4096-byte record destination |
| +8 | physical K base |
| +16 | physical V base |
| +24 | layers (u32) |
| +28 | KV heads (u32) |
| +32 | max_seq (u32) |
| +36 | head_dim (u32) |
| +40 | valid_positions (u32) |
| +44 | reserved, must be zero |
| +48 | zero-based record index (u64) |
| +56 | 64-byte metadata template pointer |

Call flashkv_qwen3_stream_build_record_parts(config). The helper derives canonical bytes as:

- vector_bytes = valid_positions * head_dim * 4
- physical_stride = max_seq * head_dim * 4
- tensor_bytes = layers * kv_heads * vector_bytes
- stream = K valid prefixes, then V valid prefixes

It translates each canonical byte range back into the corresponding physical layer/head vector, skipping unused positions. The metadata template's logical block ID base at +56 is increased by the record index with overflow checking. Record construction, CRCs, and padding are delegated to the existing v1 record builder.

The caller must keep both physical arrays stable and mapped for the duration of the call and provide non-overlapping output record/metadata storage. The helper checks dimensions, valid_positions <= max_seq, pointer-end arithmetic, total stream size, record index bounds, and logical-ID overflow. It does not allocate, persist, reserve physical slots, or publish a manifest.

## Tests

The no-libc test uses two layers, three KV heads, max_seq 40, head_dim 16, and 30 valid positions. Each physical vector contains poisoned unused tails. It builds the reference K-then-V stream from the six valid prefixes per tensor and verifies every resulting record byte-for-byte, including cross-vector and K/V boundary cases, the final tail, CRC validation, consecutive logical IDs, invalid geometry, pointer wraparound, and offset/ID overflow.

This is a prerequisite for a live capture writer that can read the runtime's actual physical cache layout without allocating another full-size canonical stream. It does not itself capture a session or establish durable park/resume behavior.
