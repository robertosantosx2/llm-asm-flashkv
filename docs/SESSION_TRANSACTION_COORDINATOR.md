# Session transaction coordinator v1 — design proposal

Status: **design phase; no coordinator implementation or park/restore guarantee yet**.

Tracking issue: [#8 — Implement model-agnostic transactional session park/restore coordinator](https://github.com/robertosantosx2/llm-asm-flashkv/issues/8).

This document defines the first implementation boundary above the existing record store, manifest publisher/loader, and read-only restart scanner. It is deliberately model-agnostic. It does not define a Qwen-specific tensor layout, a runtime integration, or a performance claim.

## 1. Scope and invariants

The coordinator owns transaction sequencing, state transitions, and resource-release decisions. The caller/model adapter owns inference quiescence, KV memory, tensor geometry, and the semantic mapping between KV bytes and logical blocks. The storage layer owns managed-file I/O, record integrity, manifest durability, and read-only candidate discovery.

Hard invariants:
1. Source KV remains valid and owned by the caller until park has a confirmed durable manifest commit.
2. A manifest is published only after every inventory record has been written and read back with exact identity and byte-length verification.
3. An indeterminate manifest publication result (-EUCLEAN, including a post-rename directory-sync failure) never authorizes source-KV release.
4. Restore writes only into a separate staging allocation. No staging pointer becomes visible to inference before every record has been loaded, checked, unpacked, and coverage-verified.
5. Any restore failure before publication leaves the session PARKED and discards staging. An indeterminate final publication quarantines both allocations until ownership is reconciled.
6. Generation identities are immutable and never overwritten or reused for a different snapshot.
7. Coordinator errors are explicit negative errno/status results; a failed step is never converted into a cache miss.
8. No cleanup/GC is performed by park, restore, or restart discovery.

## 2. State model

The initial single-session state machine is:

| State | Meaning |
|---|---|
| ACTIVE | Caller owns a valid resident KV snapshot; no transaction is in progress. |
| QUIESCING | Adapter is establishing a mutation-free boundary. |
| PARKING | Immutable identity/inventory accepted; records are being persisted. |
| VERIFYING | All expected records are read back and checked against the inventory. |
| PARK_COMMITTING | The canonical manifest is being durably published. |
| PARKED | Durable manifest commit was confirmed; caller may release source KV. |
| RESTORING | A previously verified candidate has been selected and staging is being populated. |
| RESTORE_VERIFYING | Every staged block and adapter-defined range is being checked. |
| PARK_COMMIT_INDETERMINATE | Manifest rename may have occurred but directory durability is unconfirmed; source KV is retained and the session is blocked pending reconciliation. |
| PARK_ABORTED_FROZEN | Park aborted but adapter resume/quiescence ownership is not confirmed; source KV is retained and inference mutation is prohibited. |
| RESTORE_PUBLISH_INDETERMINATE | Adapter cannot prove whether staging was atomically published; both allocations are quarantined pending reconciliation. |

Legal successful transitions:
- ACTIVE -> QUIESCING -> PARKING -> VERIFYING -> PARK_COMMITTING -> PARKED
- PARKED -> RESTORING -> RESTORE_VERIFYING -> ACTIVE

Failure transitions:
- A park failure returns to ACTIVE only after the adapter confirms that the source is safely resumed. If quiescence or resume is indeterminate/failed, transition to PARK_ABORTED_FROZEN; retain source KV and prohibit inference mutation until explicit recovery. Preserve both the transaction error and resume error.
- PARK_COMMITTING returning -EUCLEAN transitions to PARK_COMMIT_INDETERMINATE, not success. Source KV remains retained. The caller must not retry with the same generation/name blindly; restart discovery or an explicit reconciliation procedure must determine whether the final manifest exists and validates.
- A restore failure before publication returns to PARKED and discards staging. A final publish result of NOT_PUBLISHED has the same behavior; PUBLISHED transfers staging ownership and permits ACTIVE; INDETERMINATE transitions to RESTORE_PUBLISH_INDETERMINATE and quarantines both allocations until reconciliation.

Reconciliation transitions are explicit: PARK_ABORTED_FROZEN may return to ACTIVE only after the adapter confirms resume; PARK_COMMIT_INDETERMINATE may become PARKED only after the final manifest and all records are revalidated as a durable candidate, or return through the abort/resume path if no committed candidate exists; RESTORE_PUBLISH_INDETERMINATE may become ACTIVE or PARKED only after the adapter proves which allocation is published. If ownership cannot be proven, the session remains blocked and both allocations stay quarantined.\n\nThe first version is single-transaction-per-session. Concurrent park/restore for the same session is rejected. Cross-session parallelism is outside this coordinator's first contract.

## 3. Ownership and lifetime

| Resource | Owner | Lifetime / release rule |
|---|---|---|
| Source KV allocation | Inference caller | Retained and immutable from quiesce through confirmed park commit; caller releases only after coordinator returns confirmed PARKED. |
| Staging KV allocation | Restore caller via adapter hooks | Allocated before reads; discarded on every restore failure; transferred/published only after final validation succeeds. |
| Session identity and generation | Caller/session manager | Immutable for one snapshot; generation must be unique and no-replace publication is mandatory. |
| Inventory and manifest buffers | Caller | Fixed capacity supplied before transaction; no allocation based on untrusted file/directory contents. |
| Record scratch and I/O buffers | Caller | Remain valid for the duration of synchronous operation; no pointer retained after return. |
| Physical-slot reservations | Storage allocator | Append-only and globally unique; once durably reserved they are never rolled back or reused in v1, even after abort. |
| Request descriptors | Request-pool owner | Existing generation-safe lifecycle; coordinator v1 uses synchronous dispatch and does not promise compute/I/O overlap. |
| Directory/data-file descriptors | Caller | Trusted descriptors supplied by caller; coordinator does not open arbitrary paths or alter mounts. |

The coordinator does not free caller memory directly. It invokes explicit adapter hooks and reports which ownership transition has been confirmed.

## 4. Adapter boundary

The adapter is an opaque contract, not a model-name switch. Before park is allowed it must supply and validate:
- immutable session ID and non-reused generation;
- stable composite model/layout fingerprint;
- adapter contract version and KV element representation;
- exact tensor geometry and all quantization/scale metadata needed to interpret bytes;
- total logical KV byte count;
- canonical ordered logical-block inventory with exact valid byte lengths;
- a proof that every required KV byte range is represented exactly once, with no gaps, overlaps, duplicate IDs, unknown tensor ranges, or out-of-range references.

Pack/unpack may be implemented as caller-mediated bounded buffers in v1. If callbacks are used, their ABI, clobber rules, error convention, reentrancy, and pointer lifetime must be specified before code is written. The coordinator must not assume a 4 KiB record payload maps to a token, head, layer, or tensor boundary.

The storage engine remains unaware of tensor geometry. It validates the supplied manifest and records; the adapter proves that the inventory corresponds exactly to the model's KV state.

## 5. Park transaction

1. Validate all capacities, arithmetic, identity fields, generation uniqueness, inventory ordering, exact byte totals, slot bounds, and adapter coverage before persistent writes.
2. Ask the adapter to quiesce the session. On success, the source KV becomes immutable for the operation but remains owned and allocated.
3. Persist every inventory block using the existing durable record commit path. Each record must bind session, model fingerprint, generation, logical ID, and exact valid payload length.
4. Read back every expected record and validate CRC, padding, identity, generation, logical ID, and exact payload length. The verified set must equal the inventory; no missing, duplicate, or unexpected record is accepted.
5. Build and validate the canonical manifest from the exact verified inventory.
6. Publish the canonical final name with the existing exclusive temp + file sync + no-replace rename + directory sync publisher.
7. Only a confirmed success from publication allows the coordinator to report PARKED. The caller may then release source KV.
8. Resume/unquiesce handling must be explicit for abort paths. A pre-commit abort returns a usable ACTIVE session only after the adapter confirms resume.

No path may release source KV on a block write, readback, manifest validation, rename, close, or sync error.

## 6. Restore transaction

1. Run read-only restart discovery and select a candidate according to an explicit caller policy. The highest generation is not automatically resumable solely because it is numerically largest; it must have passed the full scanner verification and match the requested session.
2. Require exact session ID, generation, model/layout fingerprint, adapter contract version, KV element type, quantization/scales, geometry, and byte-count compatibility.
3. Allocate a separate staging region through caller-supplied hooks using checked arithmetic and a caller memory budget.
4. Load every inventory record, revalidate its identity and integrity, and unpack only into staging.
5. Prove exact complete inventory and tensor-range coverage after unpack.
6. Ask the adapter to atomically publish/swap the fully validated staging allocation into the inference session.
7. Only after publication succeeds may the state become ACTIVE. On any prior failure, discard staging and preserve PARKED.

Partial/lazy restore is explicitly out of scope.

## 7. Error and crash matrix

| Failure point | Required externally visible result | Source KV | Staging KV |
|---|---|---|---|
| Quiesce or preflight | Abort; no persistent commit | Retained | Not allocated |
| Record write/readback | Abort; no manifest commit | Retained | Not applicable |
| Manifest validation/publish before rename | Abort | Retained | Not applicable |
| Post-rename directory sync (-EUCLEAN) | PARK_COMMIT_INDETERMINATE; reconcile before retry | Retained | Not applicable |
| Park abort resume failure/indeterminate | PARK_ABORTED_FROZEN; no inference mutation | Retained | Not applicable |
| Restore record read/validation/unpack | Restore failure; remain PARKED | Not applicable | Discard |
| Final adapter publish = NOT_PUBLISHED | Remain PARKED | Not applicable | Discard |
| Final adapter publish = PUBLISHED | ACTIVE; ownership transfers exactly once | Not applicable | Transferred to inference |
| Final adapter publish = INDETERMINATE | RESTORE_PUBLISH_INDETERMINATE; quarantine both allocations | Quarantined | Quarantined |

A process crash before durable manifest commit must not expose a resumable parked session. A crash after a durable commit leaves a candidate only; restart discovery must revalidate all records before a restore transaction can begin.

## 8. Implementation sequence

1. Freeze ABI, state constants, transition helper, workspace layout, callback contract, and ownership outcomes.
2. Build a synthetic adapter fixture with deterministic byte inventory, partial final block, and exact byte-for-byte pack/unpack round-trip.
3. Implement preflight and park orchestration with fault injection at every record and publication boundary.
4. Implement restore staging and atomic publish with fault injection at every read/unpack/finalization boundary.
5. Add crash/restart tests, stale-generation tests, and exact source/staging ownership assertions.
6. Run GitHub CI throughout. Run the real MSI validation only after the full deterministic suite stabilizes.

## 9. Explicit non-goals

No llm.asm integration, no Qwen-specific adapter, no active-decode SSD paging, no sparse attention, no asynchronous I/O/compute overlap, no GPU/DOCA path, no raw NVMe/controller takeover, no mount/swap changes, and no cleanup/garbage collection.


## 10. Blocking design review — prerequisites before NASM implementation

A source review of the existing storage primitives exposes the following constraints. These are implementation gates, not optional optimizations.

### 10.1 Physical slots must be globally immutable

flashkv_record_commit invalidates the existing 128-byte header before replacing a record in a physical slot. Therefore, a slot referenced by any committed manifest must never be passed to that function for another generation. Doing so would corrupt an older snapshot even though its manifest filename remains present.

The current flashkv_slotmap_rebuild is scoped to one expected record identity/session, and the in-memory bitmap is not a durable global ownership ledger. It cannot by itself prove that a slot is unreferenced by every session and every committed generation.

**v1 decision: append-only physical allocation.** A single global writer reserves new monotonically increasing slots beyond the data file's current high-water extent; no physical slot is reused. A crash or failed park may strand slots, which is safe and preferable to aliasing. The allocator must validate fstat size, round a partial tail up to the next 4096-byte boundary with checked arithmetic, enforce the configured file limit, and serialize reservation plus record writes under one global writer lock. The bitmap may be used as an in-process consistency check, but is not the authority for reuse. Reclamation/reuse requires a separate GC design that proves no committed manifest references the slot.

### 10.2 Generation reservation must survive aborts and restarts

RENAME_NOREPLACE prevents two committed manifests from occupying the same canonical name, but it does not prevent an aborted transaction from reusing a generation number before any manifest was published. The caller must reserve a non-zero, never-reused generation durably before writing records. A retry after any record write consumes a new generation. The generation allocator must be serialized per session and survive process restart; a scan of committed manifests alone is insufficient because it cannot see generations consumed by aborted attempts.

### 10.3 Abort does not always return to ACTIVE

A park failure can return to ACTIVE only after the adapter confirms that resume/unquiesce succeeded. If resume fails, the source KV remains retained but the session is not safely ACTIVE. The ABI must expose a distinct frozen/abort-failed outcome (or equivalent explicit state) and must not permit inference to mutate the source until the caller successfully recovers the quiescence contract. Preserve both the original transaction error and any resume error; do not overwrite one with the other.

### 10.4 Restore publication needs three ownership outcomes

The adapter's final publish hook must distinguish:
- **NOT_PUBLISHED:** no pointer/state became visible; staging remains caller-owned and may be discarded.
- **PUBLISHED:** the swap is atomic and complete; staging ownership transfers exactly once to the inference session.
- **INDETERMINATE:** the caller cannot prove whether publication occurred; neither old nor staging memory may be freed or reused until an explicit reconciliation hook resolves ownership. Returning a generic error is insufficient.

The callback ABI must define register clobbers, stack alignment, preserved registers, reentrancy, lifetime, and the exact result encoding before implementation.

### 10.5 v1 coordinator scope is KV snapshot, not complete chat resumability

Manifest v1 binds KV identity and block inventory but does not encode application chat state such as committed position, mode/options, sampling parameters, or PRNG state. The separate Qwen3 source audit identifies these as necessary to resume identical chat behavior. Consequently, this coordinator v1 may claim only a verified KV snapshot round-trip. It must not claim complete chat/session resumability until a versioned application-metadata envelope is durably bound to the same session and generation and is validated before restore publication. Do not silently place non-KV metadata into total_kv_bytes or disguise it as KV inventory entries.

### 10.6 Concurrency contract

The initial coordinator remains single-transaction-per-session, but append-only physical allocation also requires a single global writer (or a separately proven atomic reservation primitive) across sessions. This is stricter than the session-local exclusion rule. Readers/recovery may run concurrently only if the caller guarantees that the data file and committed records are immutable while they are being verified. The v1 implementation should reject a second writer rather than rely on the slot bitmap to arbitrate durable ownership.

### 10.7 Required pre-code deliverables

Before implementing the coordinator, freeze:
1. A global append-only slot allocator ABI and crash-safe high-water rule.
2. A durable per-session generation reservation ABI; consumed generations are never rolled back.
3. Explicit park-abort/resume-failure outcomes and restore publish ownership outcomes.
4. A callback ABI document, including x86-64 System V register/stack rules and pointer lifetimes.
5. A synthetic fixture proving two generations never share a physical slot and that an older committed generation remains readable after a later park aborts.
6. A statement in every API/documentation surface that v1 restores KV bytes only, not complete application/chat state.

No MSI run is warranted for these design changes. Keep PR #3 and the Qwen3 audit PR #9 separate; this review does not authorize either PR to be merged.
