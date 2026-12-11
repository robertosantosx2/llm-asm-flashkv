# Qwen3 canonical stream to FlashKV record framing

Status: first in-memory record-framing layer on top of the FAST_Q8=1 tensor adapter.

The canonical stream is K tensor bytes followed immediately by V tensor bytes. The framer treats it as opaque bytes and partitions it into consecutive chunks of at most 3968 bytes. No tensor header or reordering is inserted. Because 3968 is divisible by four, current FP32 element boundaries are preserved.

Each chunk is passed to the existing FlashKV v1 record builder. The caller supplies a 64-byte metadata template: non-zero generation, 16-byte session ID, 32-byte model fingerprint, and logical block ID base. The framer assigns base + block_index with checked overflow. The last chunk may be short; the record builder zero-pads it and checksums the complete padded payload.

API: `flashkv_qwen3_stream_build_record(record, stream, stream_bytes, block_index, metadata_template)`. It returns payload length (1..3968) or a negative errno. It rejects null/empty inputs, out-of-range block indices, source-range wraparound, and logical-ID overflow. It creates a complete in-memory record only; it performs no file I/O.

The caller remains responsible for append-only slot reservation, `flashkv_record_commit`, readback with `flashkv_record_load`, identity checks, reconstruction into a separate staging buffer, and manifest publication only after every record is verified. This module does not implement durable persistence, multi-record transaction orchestration, manifest inventory generation, restore publication, runtime pointer discovery, chat metadata/PRNG capture, or inference parity. A failed/interrupted multi-record write is not a committed snapshot; the generation-specific manifest remains the publication boundary.

The no-libc test covers a 3973-byte stream: one full record and a five-byte tail, byte-exact payload, zero padding, generation and logical IDs, out-of-range index, and logical-ID overflow. File-backed roundtrip through the real record-store and manifest APIs remains the next acceptance stage.
