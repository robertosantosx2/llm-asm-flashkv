# Qwen3 bounded physical-K/V capture stream v1

Status: bounded in-memory record builder. It reads the audited Qwen3 FAST_Q8=1 physical K/V arrays and creates one complete FlashKV v1 record at a time. It does not write files or publish a parked session.

## API

`flashkv_qwen3_capture_build_record(rdi=config[80])`

| Offset | Field | Meaning |
|---:|---|---|
| 0 | record | Writable 4096-byte output record |
| 8 | k_physical | Physical K tensor base |
| 16 | v_physical | Physical V tensor base |
| 24 | layers | Nonzero u32 layer count in a u64 slot |
| 32 | kv_heads | Nonzero u32 KV-head count in a u64 slot |
| 40 | max_seq | Nonzero u32 physical context capacity |
| 48 | head_dim | Nonzero u32 head dimension |
| 56 | valid_positions | Committed chat position, 1..max_seq |
| 64 | block_index | Zero-based 3968-byte canonical record index |
| 72 | metadata_template | 64-byte record metadata (generation, session ID, fingerprint, logical ID base) |

Returns the exact payload length (1..3968) or a negative errno. The final block may be shorter. The emitted record has a complete v1 header, payload CRC, header CRC, and zero padding.

## Bounded extraction

The canonical stream is K tensor bytes followed by V tensor bytes. Within each tensor, canonical order is `[layer][kv_head][valid_position][head_dim]`; physical order is `[layer][kv_head][max_seq_position][head_dim]`.

The builder maps the requested canonical byte range back to the physical source one head segment at a time. It uses a fixed 3968-byte stack staging buffer and never materializes the complete K+V canonical stream. A block can cross head boundaries and the K-to-V boundary without changing byte order.

The logical block ID is `metadata.logical_id_base + block_index`, with checked overflow. The caller computes the total canonical byte count as:

`2 * layers * kv_heads * valid_positions * head_dim * 4`

and calls the builder for block indices from zero through `ceil(total_bytes / 3968) - 1`.

## Safety checks

Before writing the output record, the builder checks:
- non-null record, K/V and metadata pointers;
- u32 geometry bounds and `valid_positions <= max_seq`;
- all geometry products and address-end additions for overflow;
- K/V physical source ranges are disjoint;
- the output record does not overlap either live source tensor;
- the block index is within the canonical K+V stream;
- logical block ID addition does not overflow.

The caller must guarantee the source mappings are readable and remain quiescent for the duration of capture. In llm.asm the intended call point is strictly between `run_tokens` calls, after all worker dispatches have returned.

## Scope boundary

This module only constructs one in-memory record. It does not acquire the writer lock, reserve a generation or append-only slots, persist or read back records, build/publish the manifest, capture the 224-byte execution metadata envelope, generate a session ID, or release/park the live runtime. A future storage coordinator must persist and read back every record, reconstruct/verify exact byte coverage, publish the metadata sidecar, and publish the KV manifest last. No live session capture or inference-resume claim is made by this PR.

## Test

The no-libc test uses 2 layers, 3 KV heads, max_seq 17, head_dim 16 and chat_pos 13. It verifies all three records (3968, 3968 and 2048 bytes) against an independently constructed canonical stream, including a block crossing the K/V boundary, zero padding, record CRCs, out-of-range block rejection, K/V overlap, record/source overlap, invalid context position, logical-ID overflow, and u32 geometry bounds.
