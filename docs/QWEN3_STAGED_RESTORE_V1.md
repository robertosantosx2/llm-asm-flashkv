# Qwen3 private staged stream reconstruction v1

Status: NASM reconstruction primitive implemented and covered by deterministic CI tests. This is not a live runtime restore.

## API and workspace

`flashkv_qwen3_restore_stream_at(rdi=restore_config[96])`

| Offset | Field | Meaning |
|---:|---|---|
| 0 | data_fd | Managed KV record file descriptor |
| 8 | slot_count | Configured physical record slots |
| 16 | file_limit | Maximum permitted data-file extent |
| 24 | manifest | Manifest-v1 buffer |
| 32 | manifest_bytes | Exact serialized manifest length |
| 40 | validated_metadata | Decoded, validated 224-byte Qwen3 envelope |
| 48 | record_scratch | Private 4096-byte record buffer |
| 56 | slot_bitmap | Scratch bitmap for physical-slot uniqueness |
| 64 | bitmap_bytes | Available bitmap capacity |
| 72 | private_staging | Separate destination buffer |
| 80 | staging_capacity | Available staging bytes |
| 88 | out_bytes | Pointer to a u64 published only on success |

The function resets `out_bytes` to zero before work. The caller must provide disjoint manifest, metadata, record scratch, bitmap, output-length, and private staging ranges. Staging and record scratch overlap is explicitly rejected.

## Restore preparation

1. Revalidates the manifest and Qwen3 metadata-derived tensor coverage.
2. Checks staging capacity and scratch/staging range separation.
3. Revalidates physical-slot uniqueness and the complete record set through `flashkv_manifest_verify_records`.
4. Loads each record again through the bounded managed-file loader, which validates exact record length, CRCs, padding, and committed format.
5. Rebinds generation, session ID, model fingerprint, and logical block ID with `flashkv_record_matches`.
6. Requires each loaded record's valid payload length to equal its manifest entry.
7. Copies only valid payload bytes into private staging in canonical logical-ID order. Zero padding is never copied into the tensor stream.
8. Publishes the reconstructed byte count only after the entire stream length exactly matches the geometry-derived manifest total.

If any operation fails, `out_bytes` remains zero. The private staging buffer may contain a partial prefix after a late I/O/identity failure and must be discarded; it is never exposed to inference by this function.

## Scope boundary

This reconstructs the canonical K-then-V byte stream only. It does not unpack that stream into live K/V tensor pointers, allocate a model-specific arena, coordinate/quiesce inference workers, restore chat options or PRNG state into a runtime, atomically publish runtime pointers, or prove inference parity. A separate Qwen3 runtime adapter must still validate exact destination geometry and perform an atomic publish after complete staging validation. No Qwen4 support is implied.
