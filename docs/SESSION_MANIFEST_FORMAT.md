# FlashKV session manifest format v1

Status: canonical codec, durable no-replace publisher, and bounded loader implemented. Directory-wide restart enumeration and transactional park/restore remain pending.

## Purpose

The manifest is the session-level commit object. A set of individually valid block records is not a parked session until a complete manifest for the exact generation has been durably published. The v1 codec is pure NASM and operates on caller-owned bounded buffers.

## Limits and encoding

- Little-endian integers.
- Header: 128 bytes.
- Inventory entry: 24 bytes.
- Maximum serialized manifest: 16 MiB.
- Maximum entries: 699,045.
- Maximum block payload represented by an entry: 3,968 bytes.
- Checksums: CRC-32C (Castagnoli).
- Only format version 1 and the exact COMMITTED flag are accepted.

The serialized length is exactly `128 + entry_count * 24`; trailing bytes are rejected.

## Header layout

| Offset | Size | Field | Rule |
|---:|---:|---|---|
| 0 | 8 | magic | ASCII `FLASHMF1` |
| 8 | 2 | format_version | 1 |
| 10 | 2 | header_bytes | 128 |
| 12 | 4 | flags | bit 0 COMMITTED; no other bits |
| 16 | 8 | generation | non-zero snapshot generation |
| 24 | 16 | session_id | opaque session identity |
| 40 | 32 | model_fingerprint | SHA-256 identity |
| 72 | 4 | adapter_contract_version | exact adapter ABI/version |
| 76 | 4 | kv_element_type | adapter-defined stable enum |
| 80 | 8 | total_kv_bytes | non-zero; exact sum of entry valid lengths |
| 88 | 4 | max_payload_bytes | 3968 |
| 92 | 4 | entry_bytes | 24 |
| 96 | 4 | entry_count | 1..699045 |
| 100 | 4 | inventory_crc32c | CRC-32C of all inventory bytes |
| 104 | 4 | header_crc32c | CRC-32C of bytes 0..103 |
| 108 | 20 | reserved | all zero |

## Inventory entry layout

Entries are sorted by strictly increasing logical block ID. This gives a canonical byte representation and rejects duplicate logical IDs.

| Offset | Size | Field | Rule |
|---:|---:|---|---|
| 0 | 8 | logical_block_id | caller-defined stable ID |
| 8 | 8 | physical_slot | slot containing the referenced v1 block record |
| 16 | 4 | valid_bytes | 1..3968; exact unpadded bytes for this block |
| 20 | 4 | reserved | zero |

The sum of every `valid_bytes` must equal `total_kv_bytes`. Each referenced record must independently match the manifest's session ID, model fingerprint, generation, and logical block ID, and its payload length must equal the entry's `valid_bytes`. The adapter must supply a composite model/layout fingerprint that changes when tensor geometry, KV packing, element representation, quantization, or scale metadata changes; the same fingerprint must be written into every referenced block record. The manifest's `kv_element_type` and `adapter_contract_version` are additional explicit compatibility gates, not substitutes for that composite fingerprint.

The codec enforces canonical ordering, entry lengths, reserved bytes, total byte sum, exact length, header CRC and inventory CRC. The session manager must additionally enforce physical-slot uniqueness, slot bounds, full record readback, and adapter-provided tensor-range coverage (no gaps, overlaps, or omitted KV bytes). The codec does not infer model geometry.

## Durable publication protocol

The implemented publisher uses a caller-selected trusted directory descriptor and generation-specific single-component names:

1. Create a unique temporary regular file with exclusive creation and no-follow semantics.
2. Write the entire serialized manifest with exact positional I/O.
3. Call `fdatasync(temp_fd)`; close it and treat close errors as failures.
4. Atomically publish to a generation-specific final name using no-replace semantics (never overwrite a previously committed generation).
5. Call `fsync(dir_fd)` to persist the directory entry.
6. Only after every step succeeds may the session manager report PARKED and release the original KV allocation.

If failure occurs before rename, the temporary file is uncommitted garbage and the source KV remains ACTIVE. If rename succeeds but directory fsync fails, publication is indeterminate: retain source KV, report an indeterminate commit, and on restart accept the manifest only if it passes complete validation. Never overwrite or delete a previously committed generation during cleanup.

Restore must open only the exact generation-specific manifest, validate it completely, validate all referenced records and adapter tensor ranges into staging memory, then publish the staging allocation atomically. No partial restore is visible to inference.

## NASM codec and I/O API

- `flashkv_manifest_build(buffer, capacity, metadata[72], entries, count)` returns serialized byte length or negative errno.
- `flashkv_manifest_validate(buffer, serialized_length)` returns zero or a negative error.
- `flashkv_manifest_matches(validated_buffer, metadata[72])` compares generation, session, model, adapter contract, KV element type and total KV byte count.
- `flashkv_manifest_publish_at(dirfd, temp_name, final_name, buffer, length)` writes and syncs an exclusive temp file, publishes with no-replace rename, and syncs the directory. It returns `-EUCLEAN` if rename succeeded but directory sync failed.
- `flashkv_manifest_load_at(dirfd, final_name, buffer, capacity)` accepts only a bounded regular file whose exact size and complete contents validate.

The codec allocates no memory. The loader reads one caller-selected generation filename; it does not enumerate a directory or decide which generation is current. Restart enumeration, record-set verification, park/restore orchestration and memory ownership remain separate implementation gates.
