<div align="center">

# ASM-FlashKV

**Optional, pure x86-64 NASM KV-cache storage and scheduling for llm.asm.**

Zero libc · Zero C/C++/Rust · Zero dynamic runtime dependencies · CPU-first

[Architecture](docs/ARCHITECTURE.md) · [Qwen3 runtime restore integration gate](docs/QWEN3_RUNTIME_RESTORE_INTEGRATION_GATE_V1.md) · [Qwen3 split-span record framing](docs/QWEN3_SPLIT_SPAN_RECORD_FRAMING_V1.md) · [Qwen3 private K/V tensor unpack](docs/QWEN3_STAGED_TENSOR_UNPACK_V1.md) · [Qwen3 private staged restore](docs/QWEN3_STAGED_RESTORE_V1.md) · [Qwen3 recovery tensor coverage](docs/QWEN3_RECOVERY_TENSOR_COVERAGE_V1.md) · [Qwen3 recovery scan manager](docs/QWEN3_RECOVERY_SCAN_MANAGER_V1.md) · [Qwen3 recovery candidate manager](docs/QWEN3_RECOVERY_CANDIDATE_MANAGER_V1.md) · [Qwen3 recovery metadata gate](docs/QWEN3_RECOVERY_METADATA_GATE_V1.md) · [Qwen3 session commit ordering](docs/QWEN3_SESSION_COMMIT_ORDER_V1.md) · [Qwen3 metadata sidecar I/O](docs/QWEN3_METADATA_SIDECAR_IO_V1.md) · [Qwen3 metadata codec ABI](docs/QWEN3_SESSION_METADATA_CODEC_ABI_V1.md) · [Model-neutral state objects](docs/MODEL_NEUTRAL_STATE_OBJECT_ARCHITECTURE.md) · [Block format](docs/BLOCK_FORMAT.md) · [Session manifest format](docs/SESSION_MANIFEST_FORMAT.md) · [Session lifecycle](docs/SESSION_LIFECYCLE.md) · [Restart recovery](docs/RESTART_RECOVERY.md) · [Allocation ledger](docs/ALLOCATION_LEDGER.md) · [Allocation ABI](docs/ALLOCATION_LEDGER_ABI.md) · [Integration contract](docs/INTEGRATION_CONTRACT.md) · [Roadmap](docs/ROADMAP.md) · [Contributing](CONTRIBUTING.md) · [Tests](tests/README.md)

</div>

---

## Project contract

ASM-FlashKV is an optional subsystem designed to extend the KV-cache lifecycle of [llm.asm](https://github.com/robertosantosx2/llm.asm). It follows the upstream Phase 01–03 engineering contract:

- **100% x86-64 NASM** for implementation code; assemble with `nasm`, link with `ld`.
- No C, C++, Rust, libc, libm, CUDA, external storage libraries, or runtime frameworks.
- Direct Linux x86-64 system calls only where OS services are required.
- No mandatory dependency or behavior change in the existing llm.asm inference path.
- Feature is **disabled by default** and must be explicitly enabled.
- Preserve existing model files, `.asmbin` v1/v2 compatibility, current KV semantics, and existing FAST_Q8 / AVX2 / AVX-VNNI paths.
- Every correctness or performance claim requires reproducible tests and measured evidence.

This repository is the implementation and research home. Upstream integration will be proposed only after the standalone NASM implementation, compatibility gates, and real-hardware validation are complete.

## What it is — and what it is not

MFlashKV inspires the block-oriented, batched, asynchronous KV movement model. ASM-FlashKV reimplements applicable concepts within llm.asm's constraints; it is **not** a source-level port of the CUDA/DOCA/Ascend implementation and does not claim GPU-direct NVMe behavior.

The initial target is a safe, file-backed NVMe tier controlled by pure NASM and Linux syscalls. It must never seize an NVMe controller, unbind a system storage driver, or write raw device sectors. The storage format is a managed cache file with strict bounds, alignment, metadata validation, and integrity checks.

Dense attention must retain exact semantics. Moving cold KV blocks to storage does not make dense attention sparse and is not presumed to improve decode throughput. Model-specific sparse selection and lookahead are separate future capabilities and must be enabled only when the model explicitly supports them.

## Optional capability model

The intended integration contract is opt-in:

- `FLASHKV=0` / feature absent: current in-memory KV-cache path, unchanged.
- `FLASHKV=1`: request FlashKV only after runtime capability and model-layout checks succeed.
- Unsupported model, CPU, kernel, filesystem, or storage configuration: fail closed or fall back to the ordinary KV-cache path; never silently change numerical behavior.
- Selection policy must be explicit and inspectable. No automatic activation based only on device presence.

The exact command-line/configuration surface will be finalized against the current llm.asm parser before upstream integration.

## Development status


The first Qwen3 FAST_Q8=1 canonical tensor adapter is available under draft PR #16. GitHub Actions [run #592](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48892271571) and targeted MSI validation both pass at exact executable-code commit `b5288580af51d3765779219d95c38dad990228cb`: all 15 correctness suites and static ELF checks pass. The adapter is currently a standalone byte-exact tensor codec only; FlashKV record streaming, session metadata/PRNG envelope, transactional park/restore, and inference parity remain future gates. See [Qwen3 FAST_Q8 adapter contract](docs/QWEN3_FAST_Q8_ADAPTER.md) and [MSI validation report](docs/MSI_VALIDATION.md).

**Status:** standalone NASM storage core with v1 block records, durable commit/recovery primitives, deterministic fault injection, bounded session-manifest v1 publication/loading, a bounded read-only restart scanner, and the append-only allocation ledger under draft PR #14. The ledger provides global non-blocking writer exclusion, durable physical extent reservation, per-session monotonic generation journals, and fail-closed existing-session validation. Its 14-executable GitHub acceptance suite passes [run #583](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48888036084) at `0c86842a28e1fc4bd675a77496fe1d42cf097604`. The same exact commit passed targeted MSI validation on 2026-12-11: all 14 correctness tests and static ELF checks passed on the checkout filesystem; see [MSI validation report](docs/MSI_VALIDATION.md). Ledger fixtures use the checkout filesystem rather than `/tmp`. This remains a storage/recovery core, not a production session manager or `llm.asm` integration. The scanner validates canonical manifests and every referenced record, returns fixed-size candidate descriptors, fails closed on malformed/error/capacity states, and sorts generations numerically. GitHub Actions run [#432](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48410035504) and real-MSI validation both pass at commit `2a66f383f43be3e2ba6e125d00265f847cd8d87c` (12 correctness suites and static ELF inspection). Model-aware KV integration, transactional park/restore, and async I/O remain pending.

Implemented and covered by GitHub Actions:

- Checked unsigned 64-bit addition, multiplication, and power-of-two alignment.
- Portable software CRC-32C, including the standard `123456789` test vector.
- Versioned 4 KiB record-format specification and NASM record construction/validation.
- Header and padded-payload CRC-32C checks, committed/version/length validation, zero-reserved and zero-padding enforcement.
- Corruption tests for payload, reserved metadata, uncommitted records, zero generation, and oversized payload.
- Safe `openat`/`fstat` regular-file gate and `close` wrapper.
- Basename-only path confinement, forced `O_CLOEXEC | O_NOFOLLOW`, and rejection of non-regular files.
- Positional `pread64`/`pwrite64`, `fdatasync`, and `ftruncate` syscall wrappers, plus exact-transfer loops with short-I/O and `EINTR` handling.
- Ordered record commit: invalidate header + sync, full padded payload + sync, committed header + final sync; configured file-extent and offset checks.
- Bounded record loading with exact read and structural validation; generation/session/model/block identity matching to reject stale cache entries.
- Bounded recovery scan over configured file extents and record budgets; skips invalid/truncated/stale slots without exposing them to inference.
- Session slotmap reconstruction from persisted records, filtering by generation/session/model/block identity.
- Fixed-capacity open-addressed logical-block index with idempotent insert, conflict detection, bounded lookup, and explicit ENOSPC.
- Session-scoped index rebuild from valid records, keyed by logical block ID and retaining physical slot plus generation; stale model/session entries are excluded.
- Bounded request-descriptor pool with atomic reservation/claim/completion/recycle transitions and generation-safe stale completion rejection.
- Synchronous bounded batch dispatcher for queued positional reads/writes; each request receives its own byte-count or negative-errno result.
- Crash-state tests for interruption after header invalidation, after payload persistence, and a torn 64-byte commit header; all remain unreadable.
- Deterministic syscall fault injection for `EINTR`, short positional I/O, `ENOSPC`, and `fdatasync` errors, plus commit-barrier fault injection proving recovery returns only a complete valid record or a cache miss.
- Bounded canonical session-manifest v1 codec binding session generation, model/layout identity, adapter contract, KV element type, total KV bytes and sorted logical-block inventory.
- Durable session-manifest publication through exclusive temp files, file `fdatasync`, `renameat2(RENAME_NOREPLACE)`, and directory `fsync`; post-rename sync errors are reported as indeterminate.
- Caller-owned atomic bitmap allocator (`LOCK BTS/BTR`) with allocation, release, and recovery-time slot reservation; a four-process shared-map stress test verifies 32 unique allocations.
- Deterministic file create/write/sync/read/truncate/EOF tests, directory/traversal rejection, and final-component symlink rejection.
- Static ELF test executables linked without libc or dynamic dependencies.

The canonical session-manifest v1 codec, durable no-replace publication, bounded loader, read-only directory-wide restart scanner, and allocation-ledger primitives are implemented. The end-to-end allocation/record/manifest test passes in GitHub Actions run #583 and on the MSI at commit `0c86842a28e1fc4bd675a77496fe1d42cf097604` (14 test executables and static ELF inspection). This repository remains a tested storage/recovery core, not a production session manager or `llm.asm` integration: it does not yet activate sessions or provide the model-agnostic park/restore coordinator. See the [MSI validation report](docs/MSI_VALIDATION.md) and [restart recovery contract](docs/RESTART_RECOVERY.md).

## Quick start

Requirements: Linux x86-64, NASM, GNU binutils, Make.

```bash
make clean all
make check
make inspect
```

No model download or MSI hardware is required for the deterministic syscall tests.

For the user's MSI, run the low-impact local validation runner after cloning the repository:

```bash
bash scripts/msi_validate.sh
```

It records the commit, kernel, NASM/binutils versions, complete build/test/ELF-inspection log, and a PASS/FAIL result under `~/logs/flashkv-msi/`. It does not download models, use CUDA, benchmark inference, or access raw NVMe devices.

## Model portability

The storage core is intended to remain model-neutral. Qwen3 FAST_Q8=1 is the first narrow adapter; future architectures must describe all required inference state as typed objects rather than assuming every model is KV-only. The proposed adapter/object boundary, Qwen3 reference contract, Qwen4 requirements, and versioning rules are documented in [Model-neutral state-object architecture v1](docs/MODEL_NEUTRAL_STATE_OBJECT_ARCHITECTURE.md). This is a design proposal, not an implemented Qwen4 adapter or resumable-session feature.

## Planned components

- Model-specific KV packing/unpacking adapters and exact tensor-layout fingerprints.
- Session parking/restoration and KV residency/eviction policy.
- Optional asynchronous I/O and compute overlap, only if kernel support and measurements justify it.
- Sparse retrieval/prefetch only for models with a validated selection contract.
- End-to-end token parity, memory and latency benchmarks on the MSI.

See [Architecture](docs/ARCHITECTURE.md) and [Roadmap](docs/ROADMAP.md).

## License

MIT. See [LICENSE](LICENSE).


### Qwen3 record-stream framing

`asm/qwen3_record_stream.asm` frames the canonical K-then-V byte stream into consecutive FlashKV v1 payloads (3968 bytes maximum), assigning logical block IDs from the supplied base. It constructs validated in-memory records only; durable record-store integration and manifest publication remain the next stage. See [`docs/QWEN3_RECORD_STREAM.md`](docs/QWEN3_RECORD_STREAM.md).
