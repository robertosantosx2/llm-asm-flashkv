# Crash-safe append-only allocation ledger v1 — design proposal

Status: **v1 NASM implementation and end-to-end acceptance suite present in draft PR #14**. The implementation includes global non-blocking `flock`, append-only physical extent reservation, per-session CRC-32C generation journals, torn-tail repair, read-only existing-session validation, fail-closed missing/empty/corrupt journal handling, cross-process lock contention/owner-death tests, semantic corruption checks, and test-only injection for directory `fsync`, `fstat`, `ftruncate`, `pwrite`, `fdatasync`, `EINTR`, and short writes. The integrated transaction suite commits records and manifests for two sessions and multiple generations, exercises aborted reservations and failed sync, and verifies read-only recovery. Allocation-ledger fixtures are created under the current working directory (not `/tmp`) so an MSI run exercises the filesystem backing the checkout. GitHub CI [run #583](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48888036084) and targeted MSI validation both passed at commit `0c86842a28e1fc4bd675a77496fe1d42cf097604`, including all 14 executables and static ELF checks. Final source/external review remains; keep PR #14 open and draft.

Tracking issue: [#10 — Define crash-safe global slot and generation allocation](https://github.com/robertosantosx2/llm-asm-flashkv/issues/10). This is a blocking prerequisite for coordinator issue [#8](https://github.com/robertosantosx2/llm-asm-flashkv/issues/8).

## 1. Safety problem

The existing record commit routine invalidates the target record header before writing its replacement. A physical slot referenced by any committed manifest is therefore immutable for the lifetime of that manifest. Reusing it for another session or generation would destroy a previously committed snapshot.

The current slot bitmap is volatile caller-owned memory. The existing rebuild helper filters by one expected record identity/session. Neither is a global durable proof that a slot is unreferenced across all manifests.

The v1 policy is deliberately conservative:

- Physical slots are append-only and never reused.
- Generation values are durably reserved and never reused after a successful reservation.
- Incomplete records and orphaned slots consume capacity.
- Reclamation, compaction, truncation, and GC are excluded.
- Allocation is globally serialized; no cross-process writer concurrency is promised.

## 2. Global writer exclusion

The allocator uses a dedicated lock file inside the trusted managed directory, opened relative to the caller-supplied directory descriptor with no-follow semantics and validated as a regular file.

A separate open file description is required for each writer attempt. Acquire an exclusive non-blocking advisory file lock before reading either allocation ledger or reserving any slot. A lock conflict returns a busy/error result; it is never treated as permission to proceed without the lock.

The lock is held across generation reservation, physical extent reservation, record writes, record readback, and the final manifest publication attempt. It is released on every return path and automatically by the kernel when the process exits. The initial implementation is single-writer globally, even for different sessions.

The callable contract and descriptor ownership are frozen in [ALLOCATION_LEDGER_ABI.md](ALLOCATION_LEDGER_ABI.md). The NASM implementation opens the permanent lock inode through the shared safe-file helper, which forces `O_CLOEXEC | O_NOFOLLOW` and validates a regular file. It uses a fresh open file description per attempt, non-blocking `flock`, and directory `fsync` before returning the acquired lock. Advisory locking protects cooperating FlashKV writers; the managed directory and data file must not be modified by non-cooperating processes.

## 3. Physical slot high-water reservation

The record data file is append-only. The allocator does not consult the slot bitmap to choose a reusable slot.

While holding the global writer lock:

1. Obtain the current signed file size using fstat. Reject negative size, a size beyond the configured file limit, or an extent that cannot be represented safely as signed Linux off_t.
2. Compute the first candidate slot as ceil(file_size / 4096), using checked arithmetic. This skips any partial trailing record left by an interrupted earlier write.
3. Compute the exclusive end slot as candidate_slot + requested_slot_count, checked for overflow.
4. Compute the reserved file extent as end_slot * 4096, checked against signed off_t, configured file limit, and configured slot count.
5. Extend the file to the complete reserved extent with ftruncate, then call fdatasync on the data file.
6. Only after fdatasync succeeds may the allocator return the reserved slot range to the transaction for record writes.

The durable file extent is the physical allocation high-water mark. A partial old tail is skipped, never filled in. A successfully reserved range remains consumed even if the park later aborts or the process crashes. The allocator never truncates the data file.

If ftruncate or fdatasync fails, no record write may begin. Treat the reservation result as failed/indeterminate, release the lock, and let a later attempt recompute from fstat. If the extent survived, it is skipped; if it did not survive, no record was written into that range, so no committed snapshot can reference it. Preserve the original syscall error and do not claim a slot range was returned.

The current NASM implementation performs the checked extent calculation, `ftruncate`, and `fdatasync` before publishing output parameters. The test suite covers partial-tail skipping, disjoint ranges, preservation of earlier durable bytes, configured file-limit rejection, sparse-file high-water extents, exact signed `off_t` boundaries, one-slot-over-limit rejection, and slot-count/byte-offset overflow. Test-only syscall hooks inject `fstat`, `ftruncate`, and `fdatasync` failures, as well as `EINTR` and short writes; the end-to-end transaction test verifies that a failed reservation causes zero subsequent data-file `pwrite64` calls. `ftruncate + fdatasync` persists logical file size, not physical block allocation; record writes must still handle `ENOSPC`.

## 4. Durable per-session generation journal

A committed-manifest scan cannot discover generation values consumed by transactions that aborted before manifest publication. Each session therefore has a separate append-only generation journal, keyed by the exact 16-byte session ID.

The journal is a sequence of fixed-size, versioned reservation records. Each record binds:
- journal magic and format version;
- exact session ID;
- non-zero unsigned 64-bit generation;
- canonical reserved fields;
- CRC-32C over the canonical record.

The allocator validates the complete journal before choosing the next generation. Each per-session journal is bounded to 16 MiB (262,144 records); at or above the cap, reservation returns `-E2BIG` without changing the output parameter. V1 deliberately has no journal compaction; reaching the cap requires a future checkpoint/compaction design and fails closed. Generation values increase monotonically per session and are never reused. The global writer lock serializes journal reads and appends.

Reservation protocol:

1. Read and validate every complete journal record. Reject identity mismatch, bad CRC, invalid ordering, duplicate generation, or malformed complete records.
2. Determine the next generation with checked unsigned arithmetic. Exhaustion fails closed.
3. Append one complete canonical reservation record at the next journal boundary.
4. Require an exact write and successful fdatasync before returning the generation to the caller.
5. Only after successful reservation may the coordinator reserve physical slots or write any block record.

A short write or fdatasync error returns no generation to the caller and prohibits all subsequent data-record writes for that attempt. On restart, a complete valid journal record is treated as consumed. A partial trailing journal record is not a valid reservation. The next reservation may overwrite only that incomplete final 64-byte record at its original aligned offset; it must never truncate the journal or modify any complete record. The exact rule is specified in docs/ALLOCATION_LEDGER_ABI.md. If journal corruption prevents unambiguous recovery, generation allocation fails closed pending a separate repair procedure.

A generation is consumed even if later slot reservation, record persistence, readback, or manifest publication fails. Retrying the same logical park requires a new generation.

The 64-byte record layout, append alignment, partial-tail repair, CRC coverage, canonical journal filename, and explicit new-session versus existing-session journal APIs are implemented and specified in [ALLOCATION_LEDGER_ABI.md](ALLOCATION_LEDGER_ABI.md). Current tests cover monotonic reservations, partial-tail repair, complete-record magic corruption, CRC corruption, and rejection of a full 16 MiB journal with output-sentinel preservation. The current semantic-corruption matrix recomputes CRC after mutating version, record size, session identity, reserved bytes, zero generation, and duplicate/decreasing generation; every case requires `-EUCLEAN` and preserves the output sentinel. Generation overflow, sparse extents, exact signed `off_t` boundary, one-slot-over-limit rejection, and slot-count/byte-offset arithmetic overflow are now covered by deterministic tests. Test-only syscall hooks now exercise directory `fsync`, allocator `fstat`, `ftruncate`, `pwrite`, `fdatasync`, `EINTR`, and short-write paths while production objects retain direct syscalls. The journal must be protected by the same global writer lock.

## 5. Transaction ordering

The required order is:

1. Acquire global writer lock.
2. Validate session identity and generation-journal state.
3. Durably reserve a new generation.
4. Durably reserve a fresh append-only physical slot range.
5. Persist all records into only that reserved range.
6. Read back and verify every record.
7. Publish the generation-specific manifest using the existing no-replace durable publisher.
8. Release the global writer lock.

No manifest may reference a slot range until every record has passed readback verification. No record write may occur before both generation and physical slot reservations have succeeded.

A pre-manifest failure leaves consumed generation/slot capacity as orphaned state. This is intentional. The source KV remains resident under coordinator rules. No cleanup is attempted.

## 6. Recovery interaction

The restart scanner remains read-only. It validates manifests and referenced records but does not:
- reserve or free slots;
- update generation journals;
- delete partial journal tails;
- truncate the data file;
- reclaim orphan records;
- repair allocation state.

Allocator initialization validates the journals and derives the physical high-water mark from the data-file extent. It does not infer that unreferenced slots are reusable. A missing, malformed, or inaccessible journal is an allocator error, not an empty journal.

## 7. Crash matrix

| Crash/failure point | Required result |
|---|---|
| Before generation reservation | No generation returned; no record write |
| During generation append, before successful fdatasync | No generation returned; no record write; restart validates or rejects journal tail |
| After successful generation reservation | Generation permanently consumed |
| Before physical extent reservation | Generation consumed; no physical slot returned |
| During ftruncate/fdatasync extent reservation | No record write; restart derives high-water from persisted file size |
| After successful extent reservation | Entire reserved slot range permanently consumed |
| During record commit | Reserved slot remains consumed; manifest not published |
| After all records/readback, before manifest publish | Slots and generation remain consumed; no committed session |
| Manifest publish returns -EUCLEAN | Source KV retained; reconcile final manifest on restart; slots/generation remain consumed |
| Manifest publish succeeds | Candidate is durably committed; restart still revalidates every referenced record |

## 8. Acceptance tests

Current coverage is tracked in [PR #14](https://github.com/robertosantosx2/llm-asm-flashkv/pull/14). The GitHub acceptance suite and targeted MSI validation both pass for the integrated record/manifest transaction test; final source/external review remains before this draft PR can be considered for merge.

- Two sessions and multiple generations never share physical slots.
- A later failed park cannot corrupt an older committed generation.
- Generation reservation survives abort and process restart.
- Exact write, short write, EINTR, fdatasync failure, ftruncate failure, fstat failure, and lock contention are injected.
- Partial data-file tail is skipped and never reused.
- Partial journal tail is preserved; no unsafe truncation or duplicate generation occurs.
- Exact file limit, slot-count limit, signed off_t limit, and arithmetic overflow are rejected.
- Sparse-file reservation and file-size persistence are checked on Linux.
- A killed writer releases the lock; a second writer then proceeds using the persisted high-water state.
- Recovery scanning remains read-only and never changes allocation state.

## 9. Explicit non-goals

No slot reuse, GC, compaction, data-file truncation, multi-writer parallel allocation, per-session concurrent transactions, async I/O, model-specific layout, or inference integration. The targeted MSI run is not a physical SSD power-cut qualification; this PR does not claim production performance or `llm.asm` integration.

The append-only policy trades capacity efficiency for a much simpler proof: no operation can overwrite a record that an older committed manifest may still reference.


The callable x86-64 ABI, flock lifecycle, exact slot reservation syscall sequence, generation journal record layout, torn-tail repair rule, and fault-hook requirements are specified in [ALLOCATION_LEDGER_ABI.md](ALLOCATION_LEDGER_ABI.md).