# Qwen3 split-span record framing v1

Status: in-memory record framing only; no file writes or runtime capture are performed.

## Purpose

The Linux llm.asm runtime owns K and V in one dedicated mapping, but the physical V base follows the 64-byte-aligned K stride. The canonical FlashKV stream is the exact K tensor bytes followed immediately by the exact V tensor bytes. Those regions therefore are not necessarily adjacent in logical-stream order when K has alignment padding.

A full-size contiguous K || V staging allocation would duplicate the complete KV cache. This helper avoids that copy: it gathers at most one FlashKV payload (3968 bytes) from the two caller-provided spans, including a record that crosses the K/V boundary.

## ABI

flashkv_qwen3_stream_build_record_parts(record, K, V, tensor_bytes, block_index, metadata_template)

| Register | Input |
|---|---|
| rdi | writable 4096-byte record destination |
| rsi | K tensor base |
| rdx | V tensor base |
| rcx | exact readable bytes in each tensor |
| r8 | zero-based record index |
| r9 | 64-byte metadata template |

Returns the payload length (1..3968) or negative errno. Logical offset is block_index * 3968 in the virtual concatenation K[0:tensor_bytes] || V[0:tensor_bytes]. The metadata template's logical block ID base at +56 is increased by the index with overflow checking. The helper delegates record construction, checksums, and padding to the existing v1 record builder.

The caller must provide non-overlapping writable record and metadata storage, and readable K/V spans that remain stable for the duration of the call. The helper checks pointer-end and arithmetic overflow, empty/out-of-range blocks, and logical-ID overflow. It does not allocate, persist, reserve physical slots, or publish a manifest.

## Tests

The no-libc test uses separate 5000-byte K and V arrays. It verifies:
- a full record entirely within K;
- a full record crossing the K/V boundary (1032 K bytes followed by 2936 V bytes);
- the final V-only tail and zero padding;
- record CRC/format validation and consecutive logical block IDs;
- out-of-range block, empty tensor, and logical-ID overflow rejection.

This is a prerequisite for a live capture writer that can stream the runtime's split K/V spans without allocating another full-size canonical stream. It does not itself capture a session or establish durable park/resume behavior.
