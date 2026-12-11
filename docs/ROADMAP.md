# Roadmap

Effort estimates are engineering estimates, not measured durations. A phase is complete only after code, tests, and review evidence are committed.

| Phase | Deliverable | Effort | Exit criteria |
|---|---|---:|---|
| 0 | Upstream contract audit, ABI and disk-format spec | 2–4 days | Exact NASM/syscall conventions; format and state machine reviewed |
| 1 | NASM primitives and checked block geometry | 3–5 days | Overflow, alignment, bounds, endian and checksum tests pass |
| 2 | Safe managed-file syscall engine | 1–2 weeks | Bounded open/read/write/sync/close; failure and size-limit tests |
| 3 | Block map, metadata and crash-safe commit | 1–2 weeks | Round-trip, corruption, torn-write and restart tests |
| 4 | Bounded batch scheduler and completion state machine | 1–2 weeks | Queue saturation, backpressure, stale-generation and error tests |
| 5 | llm.asm adapter and opt-in feature gate | 1–2 weeks | Default path unchanged; unsupported models reject/fallback safely |
| 6 | MSI validation and performance characterization | 3–5 days | Reproducible CPU/RAM/SSD baseline and token parity |
| 7a | Canonical session manifest codec | Complete | Bounded inventory, identity binding, exact byte accounting and CRC-32C validation |
| 7b | Atomic manifest publication and bounded loading | Complete | Durable publisher/loader, no-replace semantics, exact-size checks and post-rename directory-sync fault injection |
| 7c | Restart enumeration/recovery design | Complete | Canonical generation filename, bounded fail-closed scan, candidate selection and record-set verification contract documented in [RESTART_RECOVERY.md](RESTART_RECOVERY.md) |
| 7d0 | Restart recovery primitives | Complete | Bounded getdents64 wrapper, dirent parser, canonical name decoder, safe candidate loader with filename/header identity binding, and read-only record-set verifier; tests pass in [CI run #255](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48203823959) |
| 7d | Directory-wide restart enumeration and record verification | Complete | Bounded fail-closed scanner, full record-set verification, numeric sorting, syscall fault injection, scanner acceptance suite, GitHub CI and real-MSI validation all pass |
| 7e | Transactional park/restore and residency policy | Pending | Complete inventory, staged restore, exact KV/token parity; prefetch only if beneficial |
| 8 | Upstream PR preparation | 2–4 days | Focused diff, tests, evidence, Ecosystem/integration discussion |

A functional prototype is expected after phases 0–4. A validated llm.asm adapter follows phases 5–6. Advanced sparse/model-specific scheduling is explicitly not a prerequisite for the first upstream proposal.

## Current implementation checkpoint

The standalone repository now has the following CI-backed milestones:

| Area | Evidence | Status |
|---|---|---|
| NASM primitives | Checked u64 math, CRC-32C, syscall wrappers | Complete |
| Managed file safety | basename confinement, no-follow, regular-file gate | Complete |
| Exact file I/O | `pread64`/`pwrite64` loops, EINTR and short-I/O handling | Complete |
| Record v1 | Builder, validator, header/payload checksums, identity matcher | Complete |
| Durable write | Three-phase invalid-header/payload/committed-header protocol with `fdatasync` barriers | Complete |
| Durability fault injection | Deterministic failure at each commit barrier; recovery accepts only a complete valid record or a cache miss | Complete — GitHub CI run [#179](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48198560734) |
| Session manifest v1 codec | Bounded canonical inventory, exact byte accounting, identity binding, CRC-32C, stale/corrupt rejection | Complete — GitHub CI run [#199](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48199704473) |
| Durable manifest publication/load | Exclusive temp file, file fdatasync, no-replace rename, directory fsync, bounded regular-file load, exact-size validation, conflict cleanup and indeterminate-sync handling | Complete — GitHub CI run [#221](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48200811562) |
| Restart recovery contract | Canonical session/generation filename, bounded enumeration, fail-closed candidate validation and record-set verification | Complete — [RESTART_RECOVERY.md](RESTART_RECOVERY.md) |
| Restart recovery primitives and scanner | getdents64 wrapper, strict dirent parser, canonical name classifier, safe candidate loader, complete record verifier, bounded directory scan, fixed candidate descriptors and numeric generation sorter | **PASS** — [GitHub CI run #432](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48410035504) and real MSI validation at `2a66f383f43be3e2ba6e125d00265f847cd8d87c` |
| Read/recovery primitives | Bounded exact record load and bounded identity-filtered scan | Complete |
| Slot allocation | Atomic bitmap alloc/release/recovery reservation; forked-worker uniqueness test | Complete |
| Crash-state validation | Invalid header, payload-only, and torn-header states rejected | Complete |
| Session slotmap reconstruction | Rebuild occupancy bitmap from valid matching records | Complete |
| Logical block index | Fixed-capacity insert/lookup, idempotence, duplicate conflict rejection | Complete |
| Allocation ledger v1 | Global non-blocking writer lock, append-only physical extents, durable per-session generations, read-only existing-session validation, syscall fault matrix, and two-session record/manifest transaction with aborted-park isolation | **GitHub CI PASS** — draft PR #14, run [#48876985430](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48876985430); 14 executables and static ELF checks. Targeted MSI validation pending |
| Index recovery rebuild | Rebuild session/model logical-ID index from validated records | Complete |
| Request descriptor pool | Bounded atomic lifecycle and generation-safe completion | Complete |
| Synchronous batch dispatcher | Bounded queued read/write execution and per-request completion | Complete |
| Async overlap | Kernel async I/O and measured compute/I/O overlap | Pending |
| Directory-wide restart enumeration | Enumerate committed manifests, verify every referenced record, and return bounded validated candidates | **Complete for read-only discovery** — PR #3; CI #432 and MSI PASS. Session activation/reconstruction remains future work |
| llm.asm adapter | Explicit opt-in and unchanged default inference path | Pending |
| MSI validation | Standalone build, deterministic tests, and static ELF inspection on real MSI hardware | **PASS** — commit `2a66f383f43be3e2ba6e125d00265f847cd8d87c`; 12 executables, 12 correctness suites, static ELF inspection. See [MSI validation report](MSI_VALIDATION.md). Filesystem/SSD and end-to-end inference measurements remain pending |

“Complete” means the standalone NASM component and its current deterministic checks are implemented; it does not mean production qualification or upstream integration. The 12-suite standalone build and static ELF inspection passed on the MSI at commit `2a66f383f43be3e2ba6e125d00265f847cd8d87c`; the newer 14-executable allocation-ledger transaction suite passes GitHub Actions run #48876985430, with targeted MSI validation pending. Read-only directory-wide restart enumeration and record verification are complete for this phase. Transactional park/restore coordinator integration, model adapter, filesystem/SSD performance, exact inference parity, and end-to-end llm.asm integration remain pending.

## Priority order

1. Correctness and safety.
2. Implement bounded directory-wide manifest enumeration/recovery and crash-consistency tests.
3. Validate each manifest inventory against records, including physical-slot uniqueness/range and complete logical-block coverage.
4. Define exact model/KV layout compatibility and byte-level park/restore semantics.
5. Implement transactional park/restore with staged publication and exact byte/token parity.
6. Establish useful memory-capacity/session lifecycle behavior.
7. Add batching and overlap only when justified by measurements.
8. Consider model-specific sparse retrieval only if a model exposes a validated selection contract.

## MSI validation matrix

The first target is the x86-64 MSI: Intel Core i7-12650H, 16 logical CPUs, 16 GB RAM, RTX 3050 Laptop 4 GB (SM86), AVX2 and AVX-VNNI. The initial storage backend is CPU/NASM only; GPU-direct MFlashKV is not supported on this GPU.

Test separately:
- ordinary in-memory KV baseline;
- FlashKV enabled with warm cache;
- FlashKV enabled with cold cache;
- session park and restore;
- bounded queue depths and block batch sizes;
- error injection and restart recovery.

Record exact model hash, prompt, context length, generated tokens, thread affinity, CPU governor, memory pressure, SSD model/filesystem, kernel, build flags, and raw logs. Compare exact greedy token sequences, peak RSS, resident KV bytes, read/write throughput, p50/p95 I/O latency, prefill/decode tok/s, and restore latency.

No speedup target is asserted before measurements. The first success criterion is a demonstrable reduction in resident memory or reliable session parking with exact output parity and no material regression when disabled.

## Upstream integration gate

Do not open an llm.asm code PR until:
- NASM-only implementation is complete and independently builds;
- disabled path is unchanged;
- the adapter diff is minimal and follows current llm.asm conventions;
- all correctness and safety tests pass;
- MSI evidence is committed;
- README/CONTRIBUTING scope is respected.

The first upstream change may be documentation/Ecosystem discovery if the maintainer prefers the subsystem to remain external. Any code integration must be separately justified and reviewed.
