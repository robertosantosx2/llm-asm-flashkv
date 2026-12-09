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
- Test-only syscall hook: one-shot `EINTR`, short positive `pread64`/`pwrite64`, `ENOSPC` propagation, and `fdatasync` error handling; production builds retain direct syscalls.
- Record-commit fault injection at each of the three `fdatasync` barriers: phase-1/phase-2 failures recover as cache misses; phase-3 failure is treated as indeterminate and recovery may return only a complete CRC-valid record or a miss, never a torn hit.
- Session manifest v1 codec: canonical ordered inventory, exact serialized length, metadata identity, adapter/KV type binding, total byte accounting, CRC-32C, stale generation and corruption rejection.
- Session manifest publication and load: exclusive temporary file, exact write, file fdatasync, no-replace atomic rename, directory fsync, readback through bounded regular-file loading, exact-size enforcement (trailing bytes rejected), existing-generation protection, temporary-file cleanup on conflict, and injected post-rename directory-sync failure.
- Restart-recovery primitives: bounded `getdents64` syscall wrapper, strict `linux_dirent64` record-length/NUL validation, canonical lowercase session/generation filename decoder, safe candidate loading with filename/header session+generation cross-check, and read-only manifest-to-record verification with exact record identity/payload checks, slot-range and duplicate-slot rejection. The current primitive suite passes [GitHub Actions run #255](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48203823959).
- Static ELF / no dynamic section inspection in CI.

Run with:

```sh
make clean all
make check
make inspect
```

The block-format contract is specified in docs/BLOCK_FORMAT.md; the session manifest layout and durable-publication contract are specified in docs/SESSION_MANIFEST_FORMAT.md. Record construction, validation, exact-I/O loops, ordered durable commit, bounded recovery scanning, slot allocation, logical indexing, request lifecycle, synchronous dispatch, and deterministic syscall/commit fault injection are implemented. Directory-wide enumeration orchestration is not yet wired into one end-to-end scanner; candidate open/load and filename/header cross-check now exist as tested primitives. Remaining work includes recovery fault-injection coverage, permission-error injection, async I/O overlap, model-aware KV packing/residency, exact inference parity, and MSI validation of the new recovery code.

## Remaining test groups

- Layout: block boundaries, partial final blocks, per-layer/head mapping, alignment.
- Metadata: magic/version/reserved bytes, model fingerprint, generation, header and payload checksum.
- Storage: permission errors, invalid path, bounded file size (short I/O, EINTR, and ENOSPC are covered by deterministic syscall hooks).
- State machine: illegal transitions, duplicate completion, stale completion, queue saturation.
- Recovery: truncated header/payload, torn commit, checksum mismatch, interrupted session.
- Semantics: ordinary KV vs FlashKV exact greedy token parity.
- Performance: RAM baseline vs warm/cold storage, latency percentiles, memory footprint, prefill/decode throughput.

No benchmark is a correctness test. Hardware results must include raw logs and complete configuration.
