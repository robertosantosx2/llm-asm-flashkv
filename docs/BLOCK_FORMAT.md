# FlashKV block format v1

Status: proposed implementation contract for the first file-backed engine. The format is little-endian and independent of model-specific KV packing.

## 1. Fixed geometry

| Property | Value |
|---|---:|
| Record size | 4096 bytes |
| Header size | 128 bytes |
| Payload area | 3968 bytes |
| Record alignment | 4096 bytes |
| Integer byte order | Little-endian |
| Checksum | CRC-32C (Castagnoli) |

A file is a sequence of fixed-size records. Record n starts at byte offset n * 4096; multiplication and addition must use checked unsigned arithmetic. A logical block ID is metadata and is not implicitly a file offset.

The 3968-byte payload area is an opaque byte string. A model adapter owns tensor-to-block packing, tensor element types, layer/head/token mapping, and any quantization scales. The storage engine must not infer these from a model name. payload_len is in the range 1..3968. Bytes from payload_len through the end of the payload area are zero on write and are included in the payload checksum.

## 2. Header layout

All offsets below are from the start of the 4096-byte record.

| Offset | Size | Field | v1 rule |
|---:|---:|---|---|
| 0 | 8 | magic | ASCII FLASHKV1 |
| 8 | 2 | format_version | 1 |
| 10 | 2 | header_bytes | 128 |
| 12 | 4 | flags | bit 0 = COMMITTED; all other bits zero |
| 16 | 8 | generation | Non-zero monotonically assigned generation |
| 24 | 16 | session_id | Opaque session identifier |
| 40 | 32 | model_fingerprint | SHA-256 identity supplied by the caller |
| 72 | 8 | logical_block_id | Caller-defined stable block identifier |
| 80 | 4 | payload_len | 1..3968 |
| 84 | 4 | payload_crc32c | CRC-32C of all 3968 payload bytes |
| 88 | 4 | header_crc32c | CRC-32C of header bytes 0..87 |
| 92 | 36 | reserved | Must be zero; readers reject non-zero |
| 128 | 3968 | payload | Opaque payload followed by zero padding |

The magic is the eight bytes 46 4c 41 53 48 4b 56 31. The header checksum covers exactly bytes 0 through 87, including flags and payload checksum, and excludes the checksum field itself and reserved bytes. Readers separately verify that reserved bytes are zero.

CRC-32C uses the reflected Castagnoli polynomial 0x82F63B78, initial value 0xffffffff, and final XOR 0xffffffff. The checksum is stored as a little-endian 32-bit integer.

## 3. Validity and write protocol

A record is readable only if all of these checks pass: magic, version, header size, known flags, COMMITTED set, non-zero generation, payload length bounds, zero reserved bytes, header checksum, payload checksum, and zero payload padding.

The conservative v1 durable replacement sequence is:

1. Write a zero/invalid 128-byte header at the target record and call fdatasync. Do not proceed if either operation fails.
2. Write the complete 3968-byte payload area (including zero padding) and call fdatasync.
3. Construct the final header with COMMITTED set and valid checksums, write all 128 bytes, then call fdatasync.
4. Report durable success only after the final sync succeeds.

No partially written record may be accepted: structural checks and both CRCs reject torn or corrupt contents. If the first invalidation barrier fails while replacing an existing record, recovery may still find the previous complete generation or a cache miss; callers must match the requested generation and identity. If the payload barrier fails after invalidation is durable, recovery must see a cache miss. If the final header barrier fails, the commit result is indeterminate: recovery may find the new complete CRC-valid record or a cache miss, but must never accept a torn record. The caller must not report durable success unless the final sync succeeds. This protocol intentionally prioritizes recoverability over write throughput. A future relaxed durability mode would require a separately specified and tested contract; it must not be silently substituted for v1.

For a new record, the same protocol applies. The implementation must not claim that a 128-byte regular-file write is atomic. Checksums and the ordering protocol are the validity mechanism.

## 4. Reader and recovery behavior

- Short reads, EOF, syscall errors, unknown versions/flags, malformed lengths, checksum mismatch, or non-zero reserved/padding bytes make the record invalid.
- Invalid records are cache misses. They must never be passed to the inference engine.
- A record's session ID, model fingerprint, generation, and logical block ID must match the request before it can be accepted.
- Recovery scans only within the configured file extent and uses checked offsets. It does not repair or rewrite records automatically.
- A model fingerprint mismatch invalidates the record; no best-effort reinterpretation is allowed.

## 5. Security and storage boundaries

The backend operates only on a caller-selected managed regular file. It must reject block devices, character devices, directories, symlinks where safe path resolution cannot be guaranteed, and files outside configured size limits. It never opens a raw NVMe namespace, unbinds a kernel driver, mounts/unmounts filesystems, or manipulates swap.

## 6. Compatibility

A reader must reject any format version it does not explicitly support. Version 1 has no compression, encryption, sparse block packing, or model-specific assumptions. Those require new versioned metadata and independent compatibility tests.
