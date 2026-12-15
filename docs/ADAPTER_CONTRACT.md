# Model adapter contract v1

Status: proposed, conservative compatibility contract. This document defines the first adapter boundary for validating a persisted KV inventory before any restore allocation. It does not imply that a model adapter or restore implementation is already integrated.

## 1. Compatibility gate

The adapter supplies an expected tuple:

- 32-byte model fingerprint;
- exact adapter contract version;
- exact KV element-type code;
- expected tensor inventory and total byte extent.

The manifest must pass its own structural/CRC validation first. The caller then checks its model fingerprint, adapter contract version, KV element type and total KV byte count against the adapter's expected tuple. Unknown versions or element-type codes are rejected; there is no best-effort conversion or reinterpretation.

The element-type code is an adapter-defined stable numeric identifier. Its mapping to the model's actual representation (including quantization format, scale layout, byte order and packing rules) must be documented by that adapter. The storage engine does not infer a type from a model name or from payload length.

## 2. First supported mapping: one block to one tensor range

The initial contract is intentionally strict:

- Each manifest logical-block entry maps to exactly one contiguous byte range in exactly one KV tensor.
- A logical block may not span multiple tensors.
- A tensor range may not be split across multiple logical blocks unless the adapter represents each resulting range as an independently addressable tensor extent with its own stable tensor identity.
- A block's valid_bytes must equal the exact tensor-range byte length.
- Each range must use the manifest's single declared KV element-type code.
- Quantization scales/metadata, if required, are part of the adapter's explicitly defined packed representation and must be included in the model fingerprint and adapter contract.

This is not claimed to fit every architecture. An adapter that needs multi-tensor packing, heterogeneous KV types, per-range scales or non-contiguous gather/scatter must use a later explicit contract version rather than weakening these checks.

## 3. Expected tensor table

The adapter provides a bounded table sorted by strictly increasing tensor_id. Each descriptor is 16 bytes:

| Offset | Size | Field | Rule |
|---:|---:|---|---|
| 0 | 4 | tensor_id | Stable adapter-defined ID; strictly increasing |
| 4 | 4 | element_type | Must equal the expected manifest KV element type |
| 8 | 8 | total_bytes | Non-zero exact byte extent of this tensor's KV region |

The sum of total_bytes across the table must equal the manifest's total_kv_bytes. Tensor IDs and extents are adapter-owned metadata, not inferred from manifest logical IDs.

## 4. Logical-block range table

For each manifest entry, the adapter provides exactly one 40-byte descriptor. Descriptors are sorted by (tensor_id, tensor_byte_offset):

| Offset | Size | Field | Rule |
|---:|---:|---|---|
| 0 | 4 | manifest_entry_index | Index into the manifest's sorted inventory; in range and unique |
| 4 | 4 | tensor_id | Must identify an entry in the expected tensor table |
| 8 | 8 | logical_block_id | Must equal the manifest entry at manifest_entry_index |
| 16 | 8 | tensor_byte_offset | Byte offset within the tensor |
| 24 | 4 | byte_length | Non-zero; must equal manifest valid_bytes |
| 28 | 4 | element_type | Must equal both tensor-table and manifest expected type |
| 32 | 8 | reserved | Must be zero |

The range table count must equal the manifest inventory count. A caller-owned bitmap proves every manifest entry index appears exactly once. This prevents a valid-looking tensor layout from omitting or duplicating a manifest block.

## 5. Coverage proof

Before restore allocation, the adapter validator must prove all of the following:

1. Manifest adapter version, KV element type, model fingerprint and total byte count exactly match the expected adapter tuple.
2. Tensor-table IDs are unique and strictly increasing; each extent and type is valid.
3. Range descriptors are sorted by tensor ID and offset, have no duplicate manifest index, and reference the exact logical block ID from that manifest entry.
4. For each tensor, the first range begins at byte offset zero; every subsequent range begins exactly at the previous range's end. Any gap, overlap, wraparound or out-of-bounds extent is rejected.
5. The final range ends exactly at that tensor's declared total_bytes; no tensor may be missing or only partially covered.
6. Every manifest entry is referenced exactly once, and the sum of tensor extents equals the manifest total KV byte count.

The validator uses caller-owned descriptor arrays and bitmap memory, has explicit maximum counts, performs checked arithmetic, and does not allocate or modify model state. Failure leaves the original in-memory KV untouched.

## 6. Restore boundary

Passing this validator means only that the persisted inventory is structurally compatible with the adapter's declared byte layout. It does not authorize releasing source KV or publishing restored pointers.

The restore transaction must still stage all data in private memory, verify exact reads and unpacked tensor extents, compare the restored representation against the adapter's expected layout, and publish the new residency atomically only after every range succeeds. Until that transaction exists, the ordinary in-memory KV remains authoritative.

## 7. Future contract versions

A future version may describe multiple tensor ranges per block, heterogeneous element types, scale sidecars, quantized sub-blocks or scatter/gather mappings. Each requires explicit versioned metadata and independent positive/negative coverage tests. Version 1 must remain strict and fail closed.
