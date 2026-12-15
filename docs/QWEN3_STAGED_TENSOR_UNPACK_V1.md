# Qwen3 private K/V tensor unpack v1

Status: NASM staging adapter implemented and covered by deterministic CI tests. This is not a live runtime pointer publication.

## API

`flashkv_qwen3_restore_unpack_tensors(rdi=config[56])`

| Offset | Field | Meaning |
|---:|---|---|
| 0 | canonical_stream | Exact K-then-V byte stream from the staged restore API |
| 8 | exact_stream_bytes | Must equal the geometry-derived K+V byte count |
| 16 | validated_metadata | Decoded, validated 224-byte Qwen3 envelope |
| 24 | k_staging | Separate physical K tensor destination |
| 32 | k_capacity | Full physical K extent capacity |
| 40 | v_staging | Separate physical V tensor destination |
| 48 | v_capacity | Full physical V extent capacity |

Only adapter schema 1, Qwen3 FAST_Q8=1 head-major layout ID 1, FP32, and little-endian data are accepted. Geometry and pointer arithmetic are checked before either destination is modified. Stream, K destination, and V destination active ranges must be disjoint.

## Behavior

- Computes canonical bytes per tensor from layers, KV heads, head dimension, and `chat_pos`.
- Computes full physical destination extent using `max_seq`, and requires both capacities to cover it.
- Requires stream length to equal exactly two canonical tensors.
- Zeroes both full physical staging arrays, then invokes the existing audited Qwen3 unpack adapter once for K and once for V.
- Valid positions are restored; unused context tails remain zero.
- Checks each adapter call reports exactly the expected tensor byte count.

The staging arrays are private and separate. If the second unpack fails after K has been unpacked, both arrays must be discarded; this function never publishes runtime pointers or state.

## Scope boundary

This creates correctly laid-out K/V staging arrays only. It does not discover live llm.asm pointers, coordinate or quiesce workers, replace runtime allocations, restore chat options/PRNG, atomically publish pointers, or prove inference parity. A separate runtime integration must establish those synchronization and ownership contracts before any live session can be resumed.
