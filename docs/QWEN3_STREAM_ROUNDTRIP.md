# Qwen3 file-backed stream roundtrip v1

Status: first file-backed integration test for the in-memory canonical stream framer. This remains a test-only integration layer; it is not a production session manager or runtime park/restore path.

## Executed protocol

The no-libc NASM test uses an isolated PID-named directory and the existing FlashKV APIs:

1. Acquire the global writer lock.
2. Reserve a durable generation for a test session.
3. Reserve two append-only 4096-byte slots in the managed data file.
4. Frame a deterministic 3973-byte canonical K-then-V stream into two records (3968 bytes and 5 bytes).
5. Commit each record with `flashkv_record_commit`.
6. Read each record back with `flashkv_record_load`, validate its session/model/generation/logical-block identity, and copy only its declared valid payload bytes into a separate reconstruction buffer.
7. Compare the reconstructed 3973 bytes against the original stream byte-for-byte.
8. Build the two-entry manifest only after both record readbacks and the complete byte comparison succeed.
9. Publish with `flashkv_manifest_publish_at`, reload with `flashkv_manifest_load_at`, and compare the serialized manifest bytes.

The fixture removes only its own files after releasing the test lock. The test binary is static and has no dynamic section.

## Deliberate limits

- Uses deterministic synthetic bytes, not a live Qwen3 runtime cache.
- Does not discover runtime K/V pointers or coordinate inference workers.
- Does not capture chat options, PRNG state, or the complete session metadata envelope.
- Does not restore into a live model arena, publish runtime pointers, or claim inference parity.
- Does not test physical SSD power loss or power-cut recovery.

This validates durable record framing, readback, reconstruction, and manifest publication as a single test path. It is not evidence that an inference session can yet be parked and resumed.
