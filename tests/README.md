# Test strategy

Tests are split into deterministic correctness checks and hardware performance experiments. All executable test logic is NASM; the harness exits through the Linux x86-64 syscall ABI and links without libc.

## Current deterministic checks

- Checked unsigned 64-bit addition and multiplication, including overflow.
- Power-of-two alignment, invalid alignment, and alignment overflow.
- CRC-32C known vector ("123456789" = 0xe3069283) and empty input.
- Managed-file creation/open/close using a trusted directory descriptor.
- Directory rejection after `fstat`.
- Parent-path traversal rejection by the basename validator.
- Final-component symlink rejection through `O_NOFOLLOW`.
- `O_CLOEXEC` is enforced by the open wrapper.
- Positional write/read round trip, `fdatasync`, `ftruncate` extend/shrink, and EOF short-read behavior.
- Exact positional I/O helpers, including all-or-error EOF semantics.
- Durable v1 record commit and on-disk bounded readback/validation, including configured-size, alignment, negative-offset, and negative-limit rejection.
- Interrupted commit states: invalidated header only, invalidated header plus durable payload, and a torn 64-byte final header are all rejected as cache misses.
- Record identity matching across generation, session ID, model fingerprint, and logical block ID; mismatched identity returns stale-entry error.
- Bounded recovery scan skips an invalid slot, locates a matching record, and returns no-entry for stale model identity.
- FlashKV v1 record construction and structural validation.
- Payload/header corruption, reserved-byte, COMMITTED-flag, generation, and payload-length rejection.
- Atomic slotmap allocation/release, double-release detection, recovery reservation, exhaustion, and 64-bit bitmap-word boundary.
- Four forked workers concurrently reserve 32 slots from a shared bitmap; the parent verifies exactly 32 unique bits after all children exit.
- Session slotmap rebuild marks only valid matching persisted records as occupied; mismatched model fingerprints leave slots free.
- Fixed-capacity logical-block index insert/lookup, idempotent duplicate, conflicting mapping rejection, exhaustion, missing-key and invalid-geometry handling.
- Session-scoped index rebuild from persisted records; validates the logical ID/slot/generation mapping and excludes a mismatched model fingerprint.
- Request-pool lifecycle: reserve, publish, claim, complete/error, result retrieval, recycle, exhaustion, invalid ranges, cancellation, and stale-generation rejection.
- Batch dispatch integration: queued write, successful readback, EOF read error, and per-request completion results.
- Test-only syscall hooks: one-shot `EINTR`, short positive `pread64`/`pwrite64`, `ENOSPC` propagation, and `fdatasync` error handling; production builds retain direct syscalls.
- Allocation-ledger-only syscall hook: one-shot directory `fsync`, allocator `fstat`, `ftruncate`, `pwrite` EIO, `fdatasync` EIO, `EINTR`, and short-write injection. Tests verify unchanged output sentinels, extent consumption after post-truncate sync failure, and generation consumption after a full journal write followed by sync failure. Production builds retain direct syscalls.
- Record-commit fault injection at each of the three `fdatasync` barriers: phase-1/phase-2 failures recover as cache misses; phase-3 failure is treated as indeterminate and recovery may return only a complete CRC-valid record or a miss, never a torn hit.
- Session manifest v1 codec: canonical ordered inventory, exact serialized length, metadata identity, adapter/KV type binding, total byte accounting, CRC-32C, stale generation and corruption rejection.
- Session manifest publication and load: exclusive temporary file, exact write, file fdatasync, no-replace atomic rename, directory fsync, readback through bounded regular-file loading, exact-size enforcement (trailing bytes rejected), existing-generation protection, temporary-file cleanup on conflict, and injected post-rename directory-sync failure.
- Restart-recovery scanner: full bounded `getdents64` directory loop, `EINTR` retry, dirent pointer/reclen/NUL validation, reserved-prefix classification, canonical filename/header identity binding, safe regular-file loading, complete manifest-to-record verification, fixed-size result descriptors and explicit `-E2BIG` capacity failure.
- Candidate ordering: session IDs sorted lexicographically and generations sorted by unsigned numeric value descending; duplicate session/generation identities return `-EEXIST`.
- Recovery syscall fault injection: `getdents64` EINTR and EIO; `openat` EACCES; `fstat` EIO; manifest `pread64` EIO; record `pread64` EIO. Hooks exist only in the recovery test build; production assembly retains direct syscalls. Full scanner, two-generation ordering, capacity-failure, symlink/non-regular rejection, empty-directory and read-only integrity tests pass [GitHub Actions run #432](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48410035504) and the real-MSI validation at commit `2a66f383f43be3e2ba6e125d00265f847cd8d87c`.
- Allocation ledger v1: non-blocking global flock exclusion, permanent lock-file durability, append-only physical slot high-water reservation, partial 4096-byte tail skipping, configured file-limit/output-preservation checks, per-session 64-byte CRC-32C generation journal, monotonic generation reservations, and repair of an incomplete final journal record without truncating complete records. The test uses a PID-scoped private directory under `/tmp`, verifies same-process and forked-process lock contention, and proves that process exit releases the owner's flock. It removes the lock inode only after releasing the lock and completing the isolated fixture. The journal test also corrupts a complete record's magic and CRC independently, requiring fail-closed rejection and unchanged output sentinels. Additional journal coverage now includes CRC-recomputed semantic mutations of version/size, identity, reserved fields, zero generation, duplicate/decreasing generation, and `UINT64_MAX` generation overflow. Slot tests cover sparse high-water extents, exact signed `off_t` boundary, one-slot-over-limit rejection, and slot-count/byte-offset arithmetic overflow. The allocation-ledger and end-to-end transaction fixtures are created under the current working directory so the test exercises the filesystem backing the checkout. End-to-end transaction coverage is now included: two sessions, three committed snapshots across multiple generations, globally distinct physical slots, aborted reservations, failed `fdatasync`, no record write into abandoned slots, read-only recovery scan, and preservation of earlier records and journals. Existing-session validation rejects missing, empty, torn-first-record, and corrupt journals. GitHub CI run #48877526303 passes all 14 test executables and static ELF inspection. Targeted MSI validation remains pending. Test target: `make check`.
- Session coordinator transition validator: exhaustive 11×11 allowed/illegal state-pair matrix, generation mismatch/zero rejection, invalid state and null-output rejection, and output-sentinel preservation on every failure. This is a pure state-edge validator only; no coordinator context, adapter callbacks, storage operations or park/restore behavior are implemented. Test target: `make check`.
- Static ELF / no dynamic section inspection in CI.

Run with:

```sh
make clean all
make check
make inspect
```

The block-format contract is specified in docs/BLOCK_FORMAT.md; the session manifest layout and durable-publication contract are specified in docs/SESSION_MANIFEST_FORMAT.md. Record construction, validation, exact-I/O loops, ordered durable commit, bounded recovery scanning, slot allocation, logical indexing, request lifecycle, synchronous dispatch, and deterministic syscall/commit fault injection are implemented. The end-to-end scanner and core syscall fault injection are implemented and tested with two valid on-disk generations, numeric newest-first ordering, and explicit result-capacity exhaustion. Read-only restart enumeration and its acceptance suite are complete and validated on GitHub Actions and the MSI. Async I/O overlap, model-aware KV packing/residency, exact inference parity and transactional park/restore remain future work.

## Remaining test groups

- Layout: block boundaries, partial final blocks, per-layer/head mapping, alignment.
- Metadata: magic/version/reserved bytes, model fingerprint, generation, header and payload checksum.
- Storage: permission errors, invalid path, bounded file size (short I/O, EINTR, and ENOSPC are covered by deterministic syscall hooks).
- State machine: illegal transitions, duplicate completion, stale completion, queue saturation.
- Recovery: truncated header/payload, torn commit, checksum mismatch, interrupted session.
- Semantics: ordinary KV vs FlashKV exact greedy token parity.
- Performance: RAM baseline vs warm/cold storage, latency percentiles, memory footprint, prefill/decode throughput.

No benchmark is a correctness test. Hardware results must include raw logs and complete configuration.
