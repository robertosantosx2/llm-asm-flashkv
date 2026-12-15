# ASM-FlashKV storage I/O counters RFC

**Status:** research design; no assembly ABI or runtime behavior changed  
**Scope:** storage-core I/O accounting only; not attention/GQA instrumentation  
**Must remain separate from:** restart/recovery PR #4

## 1. Objective

Add a bounded, caller-owned way to account for storage requests at the existing NASM I/O boundary. The first deliverable is a storage microbenchmark and observability contract. It must not claim cache hits, GQA reuse, physical SSD traffic, or decode TPOT unless those are measured by a future, real model/KV consumer.

## 2. Existing measurement boundary

The repository already contains:
- exact positional read/write wrappers around Linux `pread64`/`pwrite64`;
- bounded request descriptors and a fixed-capacity request pool;
- `asm/batch_dispatch.asm`, which claims queued descriptors, performs read/write operations, and publishes per-request byte counts or negative errno results;
- versioned block records and a session manifest binding session/model/adapter identity, KV element type, total KV bytes, and logical-block inventory.

This is sufficient to count completed storage requests and bytes at the syscall-wrapper/dispatcher boundary. It is not sufficient to measure attention consumption or GQA reuse.

## 3. Proposed caller-owned counter block

Design a versioned, fixed-size counter block passed explicitly by the caller. The exact register/argument ABI and offsets must be frozen in a follow-up implementation PR only after checking all existing public NASM entry-point contracts.

Minimum fields:
- structure version and structure size;
- read request attempts and completed read requests;
- requested read bytes and successfully transferred read bytes;
- short-read count;
- read error count and last negative errno (diagnostic only);
- cancelled request count, if cancellation is represented at this layer;
- overflow flag and reserved-zero fields for forward compatibility.

Optional fields:
- write request/byte counters, kept separate from read counters;
- logical block read multiplicity, only if the request descriptor carries a validated generation/session/model/block identity;
- per-tier/source counters only when the source is explicit and authoritative.

All fields are bounded integer counters. Updates must use checked arithmetic or saturate with an overflow flag. No silent wraparound, heap allocation, global unbounded maps, hidden background workers, or implicit shared state. A null/disabled counter pointer must preserve the existing fast path.

## 4. Accounting semantics

- **Attempted request:** a valid read descriptor is claimed for execution.
- **Completed request:** the exact-transfer operation returns success.
- **Requested bytes:** validated descriptor length.
- **Transferred bytes:** positive bytes actually returned by the exact-transfer loop, accumulated without double-counting retries.
- **Short read:** terminal EOF/short-transfer outcome according to the existing exact-read contract; EINTR retries are not separate requests.
- **Error:** negative errno result after the wrapper's documented retry behavior.
- **Cancelled:** count only if a real cancellation state and ownership transition exist; do not infer cancellation from an unclaimed descriptor.
- **Per-block multiplicity:** count only after validating the full logical identity (generation, session, model/layout, block ID); block index alone is insufficient.

The report must call these **storage-layer counters**. Successful `pread64` bytes are bytes returned to the process, not proof of NAND/media bytes or cache misses. The OS page cache may satisfy reads.

## 5. Safety and compatibility invariants

- Pure x86-64 NASM and direct Linux syscalls; no C/C++/Rust runtime dependency.
- Preserve current block/manifest formats and public entry-point semantics.
- Caller-owned bounded buffers; validate pointer, size, alignment, and arithmetic before access.
- Preserve CRC32C, generation/session/model/block identity checks, and fail-closed recovery.
- Do not change durable commit ordering, cancellation ownership, or descriptor state transitions just to simplify counters.
- Counters are observational only and never influence recovery, residency, eviction, or model output.
- Do not add mandatory io_uring, CUDA, AMX, raw NVMe access, driver unbinding, filesystem/swap changes, or background I/O.
- Keep existing AVX2 and AVX-VNNI 256-bit paths elsewhere in llm.asm untouched.

## 6. Deterministic test matrix

Add NASM tests for:
1. disabled/null counter block leaves existing request results unchanged;
2. one successful read counts one request and exact transferred bytes;
3. multiple descriptors count independently;
4. EINTR retries do not inflate request count or bytes;
5. short transfer/EOF follows the existing error contract and counters;
6. negative errno increments error count and records the result;
7. invalid descriptors are rejected without counter corruption;
8. arithmetic overflow saturates/sets overflow and never wraps;
9. generation/session/model/block mismatch cannot be merged into one logical-block counter;
10. concurrent request completion has well-defined ownership and no lost/double updates (if shared counters are ever allowed; otherwise enforce per-worker blocks).

Also run all existing block, manifest, file-backend, request-pool, fault-injection, and ELF inspection tests.

## 7. Benchmark protocol and claims

The storage microbenchmark must record commit, kernel, NASM/binutils versions, filesystem and mount options, cache state, file size, block size, request count, concurrency, warmup/repetitions, and raw counters. Report requested bytes, returned bytes, request latency distribution, errors, and throughput.

Do not label returned bytes as physical device bytes without a validated method that bypasses or measures the OS cache. Do not report TPOT or GQA shared-read gains from this harness.

A future model adapter and attention consumer may add a separate end-to-end experiment with token/logit parity, GQA head mapping, and decode TPOT. That work must not be conflated with storage counters.

## 8. Implementation sequence

1. Freeze the caller-owned counter ABI and document register/structure ownership.
2. Add counters at the narrowest exact-transfer completion boundary, preserving descriptor state semantics.
3. Add deterministic NASM tests and overflow/error/fault-injection coverage.
4. Run GitHub CI and static ELF inspection.
5. Publish a storage-only baseline.
6. Defer MSI validation until CI is green and a specific hardware-dependent question remains.

This work must be a separate branch/PR from restart enumeration and recovery. No code change in PR #4 is proposed by this RFC.
