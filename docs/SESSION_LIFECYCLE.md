# Session parking and restoration contract

Status: lifecycle design contract. The standalone core implements the canonical session-manifest v1 codec, durable no-replace publisher, bounded loader, and read-only directory-wide restart enumeration with complete record-set verification (see [SESSION_MANIFEST_FORMAT.md](SESSION_MANIFEST_FORMAT.md) and [RESTART_RECOVERY.md](RESTART_RECOVERY.md)). The session manager, model adapter, and end-to-end transactional park/restore remain unimplemented.

## 1. Purpose and non-goals

The first useful dense-attention use case is parking an inactive or completed inference session, releasing its resident KV allocation, and restoring that exact state before continuing. This is a capacity/lifecycle feature, not an assumed decode-speed optimization.

This contract does not define active-decode SSD paging, sparse attention, speculative prefetch, compression, quantization, or a model-specific tensor layout. It does not change inference kernels or the default in-memory cache.

## 2. Preconditions

A session may be parked only at an explicit quiescent boundary:

- No decode, prefill, attention, or KV mutation is in progress for the session.
- All workers that can read or write its KV have reached the same session generation and are quiescent.
- The model adapter supplies a stable model/layout fingerprint, exact KV representation metadata, session ID, generation, and a complete logical-block inventory.
- The inventory defines a one-to-one mapping from every required KV byte range to a logical block and records its exact valid byte length. It must account for partial final blocks and padding.
- The adapter can prove that every required KV element is represented exactly once; gaps, overlaps, duplicate IDs, unknown tensor ranges, or unsupported layouts reject parking.

The storage engine must not infer the inventory from a model name or assume that a 4 KiB payload corresponds to a token, head, or layer.

## 3. Park protocol

Parking is transactional from the inference engine's perspective:

1. **Quiesce:** stop session mutation and pin the source KV allocation until the operation commits or aborts.
2. **Freeze identity:** capture session ID, unique generation, model/layout fingerprint, KV representation, tensor geometry, and complete block inventory.
3. **Persist blocks:** write every block through the existing bounded record API. Each record must pass structural checks and match session, model, logical ID, and generation. A block write is not a session commit.
4. **Verify completeness:** read back and validate every expected block; verify exact lengths and that the persisted set equals the inventory. Missing, duplicate, stale, corrupt, or unexpected records fail the operation.
5. **Commit session metadata:** publish a durable session-level completion manifest using the canonical codec and no-replace publisher. Directory-wide restart recovery and session-manager orchestration remain implementation gates; a directory scan alone is never proof of completeness.
6. **Release RAM:** only after the session-level commit is durable may the engine release the original KV allocation and report the session as PARKED.
7. **Abort:** on any error before step 6, retain the original in-memory KV and report the precise failure. Partially written records are unreachable garbage and may be reclaimed only by bounded, explicit cleanup.

A crash before the durable session commit leaves no resumable parked session, even if some or all block records exist. A crash after commit leaves a candidate parked session that must still pass full restore validation.

## 4. Restore protocol

Restore must not expose partially reconstructed KV to inference:

1. Enumerate and select a committed manifest generation using the rules in [RESTART_RECOVERY.md](RESTART_RECOVERY.md); load and validate the exact manifest.
2. Require exact session ID, model/layout fingerprint, generation, KV element type, quantization/scales, tensor geometry, and adapter version compatibility. No best-effort reinterpretation is allowed.
3. Allocate a separate staging KV region with checked size arithmetic and enforce the caller's memory budget.
4. Load every inventory entry into staging memory. Validate each record's checksum, padding, identity, generation, logical ID, and exact valid length before unpacking.
5. Verify the complete inventory and all adapter-defined tensor ranges. Any missing, duplicate, overlapping, stale, corrupt, or out-of-range block aborts restore.
6. Only after every block has been validated and unpacked may the inference engine atomically publish the staging KV allocation and mark the session ACTIVE.
7. On failure, discard staging memory and leave the session PARKED. Never resume from a partially restored cache.

The first implementation should restore the entire session. Partial/lazy restore would require an explicit attention-consumption contract and is out of scope.

## 5. State machine

```text
ACTIVE
  -> QUIESCING
  -> PARKING
  -> VERIFYING
  -> PARK_COMMITTING
  -> PARKED

Any pre-commit park failure -> ACTIVE (original KV retained)

PARKED
  -> RESTORING
  -> RESTORE_VERIFYING
  -> ACTIVE (atomic publish)

Any restore failure -> PARKED (staging allocation discarded)
```

A session generation is unique and never reused for a different snapshot. Re-parking a changed session creates a new generation. Old generations remain stale and cannot satisfy a restore request for a newer snapshot.

## 6. Required session metadata

The session-level manifest v1 binds the following fields:

- manifest magic, format version, and committed state;
- session ID and unique generation;
- model/layout fingerprint and adapter contract version;
- KV element representation, quantization and scale metadata;
- tensor geometry and total logical KV byte count;
- block size, expected block count, and complete logical block inventory;
- per-block logical ID, valid length, and physical record slot;
- integrity checksums over the canonical inventory.

The manifest codec is bounded to 16 MiB and 699,045 entries, checksummed, and rejects malformed or non-canonical inventories. The exact encoding is specified in [SESSION_MANIFEST_FORMAT.md](SESSION_MANIFEST_FORMAT.md). The publisher, bounded loader, read-only directory scanner, and referenced-record verification are implemented and validated in GitHub CI and on the MSI. Session transaction orchestration, restore staging, and model-adapter coverage remain separate gates.

## 7. Dense-attention correctness

A parked session is a serialized representation of the complete KV state, not a sparse subset. Every KV element required by the ordinary dense attention path must be restored byte-for-byte before inference resumes. The adapter may perform deterministic layout packing/unpacking, but it must prove round-trip byte identity for the represented KV state.

No block may be skipped because it appears cold, unimportant, or unlikely to be attended. Any future sparse policy requires a model-provided selection contract and separate semantic evidence.

## 8. Failure handling and resource ownership

- The inference engine owns source/staging KV buffers; the storage worker must not retain pointers beyond the request lifetime.
- A request descriptor's generation is unique across reuse; stale completions cannot publish into a newer request.
- The caller owns exclusive record-slot allocation and index serialization under the current v1 contract.
- File-size, record-count, memory, inventory, and request-pool limits are checked before mutation.
- No raw block-device access, driver unbind, mount/swap manipulation, or destructive storage operation is permitted.
- Cleanup is explicit and confined to the configured managed cache directory. It must never delete records referenced by a committed session.

## 9. Acceptance tests before model integration

1. Inventory coverage: complete, partial, duplicate, overlapping, and out-of-range tensor maps.
2. Park fault injection at every block write, readback, metadata write, and sync boundary; original KV remains usable unless commit succeeds.
3. Restore fault injection at every record read and unpack boundary; no partial cache is published.
4. Crash/restart before and after session commit; only a fully committed and verified generation is resumable.
5. Stale generation, wrong session, wrong model/layout, changed quantization/scales, and adapter-version mismatch rejection.
6. Exact byte-for-byte KV round-trip for supported layouts, including partial final blocks.
7. End-to-end greedy token-sequence parity against the ordinary in-memory KV path.
8. Memory accounting proving the source KV is released only after park commit and staging memory is released on restore failure.

No session park/restore or performance claim is valid until these tests and real-hardware evidence pass.
