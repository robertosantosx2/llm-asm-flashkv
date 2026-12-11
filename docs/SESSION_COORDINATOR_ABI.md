# Session coordinator v1 — ABI and ownership contract (draft)

Status: **design/ABI draft; a pure state-transition validator is implemented, but no park/restore coordinator or adapter exists yet**. This branch is stacked on allocation-ledger implementation PR #14 at `ec9ef16748dd10eaf8385308c09f369d237df6b0`. PR #14 remains draft and unmerged. This document does not claim that its prerequisite has been accepted or integrated.

Tracking: [issue #8](https://github.com/robertosantosx2/llm-asm-flashkv/issues/8). Storage prerequisites: record/manifest/recovery APIs plus [allocation ledger ABI](ALLOCATION_LEDGER_ABI.md).

## 1. Scope and invariants

The coordinator implements whole-session KV snapshot park/restore. It is model-agnostic: the adapter supplies identity, representation metadata, exact logical-block inventory, coverage proof, and pack/unpack operations. The storage layer never infers tensor geometry.

Hard invariants:

1. Source KV remains allocated, pinned and immutable from successful quiesce until a durable park commit is positively confirmed.
2. No record write occurs until the global writer lock, never-reused generation, and append-only slot range have all been successfully reserved.
3. No manifest is published until every expected record has been written and read back with exact identity, length and integrity.
4. Only successful manifest publication (return 0) permits source-KV release and PARKED ownership. `-EUCLEAN` is commit-indeterminate: source KV remains retained and the session is blocked pending reconciliation. No same-generation retry.
5. Restore writes only into a separate staging allocation. It cannot be visible to inference before all records, unpack operations and coverage checks pass.
6. Restore publication must report exactly NOT_PUBLISHED, PUBLISHED or INDETERMINATE. Only PUBLISHED transfers ownership and enters ACTIVE. INDETERMINATE quarantines both allocations.
7. No GC, deletion, slot reuse, truncation, compaction, async I/O, active-decode paging, or `llm.asm` integration in v1.

The first milestone proves KV byte round-trip, not complete chat/application resumability.

## 2. State and outcomes

State values are stable ABI integers for the v1 coordinator:

| Value | State | Meaning |
|---:|---|---|
| 1 | ACTIVE | Source KV is owned by inference and may be mutated. |
| 2 | QUIESCING | Adapter is stopping mutation; source remains owned and pinned. |
| 3 | PARKING | Immutable inventory is being serialized to reserved records. |
| 4 | VERIFYING | All expected records are read back and checked. |
| 5 | PARK_COMMITTING | Canonical manifest publication is in progress. |
| 6 | PARKED | Durable manifest commit confirmed; source KV may be released. |
| 7 | RESTORING | Separate staging allocation is being populated. |
| 8 | RESTORE_VERIFYING | Staging bytes and adapter coverage are being verified. |
| 9 | PARK_BLOCKED | Quiesce/resume or pre-commit abort could not safely restore ACTIVE ownership. |
| 10 | PARK_COMMIT_INDETERMINATE | Manifest rename may have occurred but directory durability is unknown. Source remains retained. |
| 11 | RESTORE_PUBLISH_INDETERMINATE | Ownership publication is ambiguous; source and staging are quarantined. |

Allowed transitions:

- ACTIVE -> QUIESCING -> PARKING -> VERIFYING -> PARK_COMMITTING -> PARKED.
- Any failure before entering PARK_COMMITTING may return to ACTIVE only after adapter resume is positively confirmed. If resume fails or is ambiguous, enter PARK_BLOCKED.
- PARK_COMMITTING -> PARKED only on publisher return 0.
- PARK_COMMITTING -> PARK_COMMIT_INDETERMINATE on `-EUCLEAN`; other failures enter PARK_BLOCKED until reconciliation and safe resume are proven.
- PARKED -> RESTORING -> RESTORE_VERIFYING.
- RESTORE_VERIFYING -> ACTIVE only after publication outcome PUBLISHED.
- Restore failure or NOT_PUBLISHED discards staging and returns to PARKED.
- INDETERMINATE restore publication enters RESTORE_PUBLISH_INDETERMINATE; neither allocation may be freed until reconciliation.
- No direct transition from a blocked/indeterminate state to ACTIVE or PARKED is allowed without an explicit reconciliation operation in a later ABI revision.

The implementation must reject illegal transitions, repeated terminal events, and stale transaction generations without changing the state/output sentinel.

### Pure transition-validator ABI (implemented)

`flashkv_session_transition(rdi=current_state, rsi=requested_next_state, rdx=transaction_generation, rcx=expected_generation, r8=out_state)` returns 0 only for an allowed edge. It returns `-EINVAL` for an invalid state, illegal edge, null output pointer, or zero generation, and `-ESTALE` when the two nonzero generation values differ. The caller-owned 32-bit output state is written only on success; every error preserves its prior value.

The validator is a pure, synchronous SysV function: no allocation, syscalls, callbacks, global mutable state, context offsets, or storage access. Its 11×11 transition matrix is covered exhaustively by `tests/test_session_transition.asm`, including all legal/illegal state pairs, stale/zero generations, invalid state values, and output-sentinel preservation. This is only the state-edge gate; it does not perform adapter actions or own/update a coordinator context.

## 3. Caller-owned transaction context

No heap allocation is performed by the coordinator. The caller owns and sizes all buffers. The initial implementation will use a versioned, fixed-width context with explicit capacities. The ABI must include at least:

- state and transaction generation;
- immutable session ID (16 bytes), model/layout fingerprint (32 bytes), adapter contract version, KV element type and total KV bytes;
- entry count and pointer/capacity for canonical 24-byte manifest entries;
- manifest buffer pointer/capacity/serialized length;
- one 4096-byte record scratch buffer and bounded readback scratch;
- caller-supplied adapter context and callback table;
- source-KV ownership token, staging-KV ownership token and publication outcome;
- managed directory/data descriptors, file/slot limits and lock descriptor state;
- first reserved slot/count and generation reservation;
- explicit sizes for every workspace and checked arithmetic before any write.

Pointers are borrowed only for the duration of a synchronous coordinator call. The coordinator must not retain caller pointers after return. It must not publish request descriptors or asynchronous completions in v1.

The exact context offsets and alignment are not frozen until the synthetic fixture proves the ABI and test harness. Do not silently extend a published v1 structure: use a size/version field and reject unsupported versions/sizes.

## 4. Adapter contract (proposed synchronous SysV callbacks)

All callbacks return 0 or negative errno, preserve callee-saved registers, and may not retain coordinator-owned temporary pointers. The adapter context remains caller-owned.

- `quiesce(adapter_ctx, session_id[16], out_identity)`: stop mutation, wait for all workers, and pin the source allocation. Success guarantees a stable source snapshot.
- `resume(adapter_ctx, source_token)`: restore normal mutation only after a pre-commit abort. Success is required before returning to ACTIVE.
- `describe(adapter_ctx, out_metadata)`: provide stable session identity, composite model/layout fingerprint, representation metadata and exact total KV bytes.
- `inventory(adapter_ctx, entries, capacity, out_count, out_total_bytes)`: enumerate every required logical block in strictly increasing logical ID order, with exact valid byte lengths. The adapter must independently prove tensor-range coverage: no gaps, overlaps, duplicate/unknown ranges or omitted bytes.
- `pack(adapter_ctx, logical_id, destination, capacity, out_valid_bytes)`: serialize one block deterministically into the 3968-byte record payload bound.
- `allocate_staging(adapter_ctx, total_bytes, out_staging_token)`: allocate a distinct unpublished destination.
- `unpack(adapter_ctx, staging_token, logical_id, source, valid_bytes)`: place validated block bytes into staging.
- `publish_staging(adapter_ctx, source_token, staging_token, out_outcome)`: atomically transfer the active KV ownership. Outcome is NOT_PUBLISHED=0, PUBLISHED=1 or INDETERMINATE=2; no other value is accepted.
- `discard_staging(adapter_ctx, staging_token)`: release only staging proven not published.

The adapter must not mutate source KV while quiesced. Pack output must be deterministic and byte-exact. The same fingerprint and representation metadata must be used for every record and manifest in one generation.

## 5. Park transaction ordering

1. Validate context version, all capacities, descriptors, limits and callback table before side effects.
2. Transition ACTIVE -> QUIESCING; call quiesce. On failure, resume if necessary; never assume quiescence.
3. Capture immutable identity/representation and canonical inventory. Validate nonzero sizes, strict logical-ID ordering, per-entry length 1..3968, exact total byte sum, unique mapping, and adapter coverage proof. Reject before storage writes.
4. Transition to PARKING. Acquire the global writer lock using the allocation-ledger ABI.
5. Reserve a never-reused generation (new-session API only with authoritative new-session proof; otherwise existing-session API) and append-only slot range. Any failed/indeterminate reservation prohibits all record writes.
6. Pack and commit each record into its exclusively reserved slot. Each record binds the exact session, fingerprint, generation, logical ID and valid byte count.
7. Transition to VERIFYING. Read back every reserved record and compare full identity, payload length and bytes against the packed source. Reject missing, duplicate, stale, corrupt or unexpected data.
8. Build and validate the canonical manifest with exact inventory and physical slots.
9. Transition to PARK_COMMITTING. Publish the generation-specific manifest with no-replace semantics and directory fsync.
10. On return 0, release the writer lock, transition to PARKED, then release source KV ownership. On `-EUCLEAN`, retain source and lock/reconciliation state as required by the ledger contract; transition to PARK_COMMIT_INDETERMINATE. On any pre-commit failure, release lock, retain source, and call resume; ACTIVE is legal only if resume succeeds.

No rollback of reserved generations or slots is attempted. No cleanup of orphan records occurs.

## 6. Restore transaction ordering

1. Start only from a fully verified recovery candidate; bind exact session, generation, fingerprint, adapter version, KV type and byte count.
2. Validate every manifest entry and physical slot before allocating staging.
3. Allocate separate staging through the adapter. Source parked state remains authoritative.
4. Load every record into bounded scratch, validate record CRC/padding/identity/generation/logical ID/valid length, then unpack into staging.
5. Verify exact byte accounting and adapter tensor-range coverage across the completed staging allocation.
6. Transition to RESTORE_VERIFYING and call atomic publish. PUBLISHED transfers ownership and enters ACTIVE. NOT_PUBLISHED discards staging and returns PARKED. INDETERMINATE quarantines both tokens and enters RESTORE_PUBLISH_INDETERMINATE.
7. Any earlier failure discards staging and leaves the session PARKED. If staging discard itself fails, quarantine the allocation; never expose it.

Restore is read-only with respect to the allocation ledger and recovery scanner.

## 7. Synthetic fixture and implementation gates

Before a model adapter exists, implement a synthetic adapter with deterministic byte arrays spanning:
- one block, multiple blocks, and a partial final block;
- logical IDs not equal to physical slot numbers;
- byte patterns that expose ordering, truncation, duplication and corruption;
- exact pack/unpack byte equality and explicit tensor-range coverage.

Required negative fixtures:
- inventory gaps, overlaps, duplicate IDs, out-of-order IDs, zero/oversized lengths and total-byte mismatch;
- wrong session/fingerprint/representation/generation;
- record corruption, short read, failed sync and manifest publication failure at every boundary;
- adapter quiesce/resume failure;
- staging allocation/unpack/discard failure;
- publication outcomes NOT_PUBLISHED, PUBLISHED and INDETERMINATE;
- stale transaction generation and illegal state transition.

Acceptance sequence:
1. Freeze exact context/callback offsets after fixture review.
2. Implement pure state transition validator and its exhaustive legal/illegal transition tests. **Complete:** see `asm/session_transition.asm` and `tests/test_session_transition.asm`.
3. Implement park with deterministic syscall/adapter fault injection.
4. Implement restore staging and atomic publication outcome handling.
5. Prove exact byte-for-byte round-trip and read-only recovery.
6. Run GitHub CI; request targeted MSI validation only after all standalone tests stabilize.

No park/restore coordinator, adapter, session manager, or runtime integration is claimed by this document. The standalone transition validator is not a coordinator implementation.
