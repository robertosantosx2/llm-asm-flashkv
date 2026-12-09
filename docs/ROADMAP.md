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
| 7d1 | Restart parser foundation | Complete | Bounded Linux dirent64 record parser, canonical manifest filename decoder, and live bounded getdents64 syscall reader; 13-test CI and static ELF pass (PR #4) |
| 7d2 | Directory-wide restart enumeration | Pending | Directory scanner state machine, safe manifest opens, filename/header identity checks, incremental candidate output and enumeration fault injection |
| 7d3 | Complete record-set verification | Pending | Slot uniqueness/range, exact record identity/length/CRC validation and complete inventory coverage |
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
| Restart recovery contract | Canonical session/generation filename, bounded enumeration, fail-closed candidate validation and record-set verification | Design complete — [RESTART_RECOVERY.md](RESTART_RECOVERY.md); implementation pending |
| Restart parser foundation | Bounded `getdents64` dirent parser, canonical filename decoder, and bounded syscall reader | Complete — PR #4, CI run [#309](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48290213828) |
| Read/recovery primitives | Bounded exact record load and bounded identity-filtered scan | Complete |
| Slot allocation | Atomic bitmap alloc/release/recovery reservation; forked-worker uniqueness test | Complete |
| Crash-state validation | Invalid header, payload-only, and torn-header states rejected | Complete |
| Session slotmap reconstruction | Rebuild occupancy bitmap from valid matching records | Complete |
| Logical block index | Fixed-capacity insert/lookup, idempotence, duplicate conflict rejection | Complete |
| Index recovery rebuild | Rebuild session/model logical-ID index from validated records | Complete |
| Request descriptor pool | Bounded atomic lifecycle and generation-safe completion | Complete |
| Synchronous batch dispatcher | Bounded queued read/write execution and per-request completion | Complete |
| Async overlap | Kernel async I/O and measured compute/I/O overlap | Pending |
| Directory-wide restart recovery | Enumerate and verify all committed manifest generations, report conflicts, then apply an explicit selection policy | Partial — bounded verified-candidate pipeline and generation catalog are implemented; live directory-wide orchestration and selection policy remain |
| llm.asm adapter | Explicit opt-in and unchanged default inference path | Pending |
| MSI validation | Standalone build, deterministic tests, and static ELF inspection on real MSI hardware | **PASS** — commit `602cc1d`; eleven executables, eleven correctness tests, and static ELF inspection. See [MSI validation report](MSI_VALIDATION.md). Filesystem/SSD and end-to-end inference measurements remain pending |

“Complete” means the standalone NASM component and its current deterministic checks are implemented; it does not mean production qualification or upstream integration. The eleven-test standalone build, correctness suite and static ELF inspection passed on the MSI at commit `602cc1d`. GitHub CI also passes the manifest codec, publisher and loader. The dirent parser, live bounded syscall reader, stateful candidate iterator, record-set verifier and bounded generation catalog are implemented and GitHub-CI tested. The model-adapter tensor-range coverage validator is specified in ADAPTER_CONTRACT.md but not yet implemented. Live directory-wide orchestration, selection policy, transactional restore, filesystem/SSD performance, and end-to-end inference remain pending.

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
