# ASM-FlashKV storage I/O counters RFC

**Status:** initial implementation in a separate feature branch; review and CI pending  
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

Initial implementation: the optional fifth SysV argument (`r8`) to `flashkv_pread_full_counted` / `flashkv_pwrite_full_counted` points to two caller-owned qwords: `bytes` at +0 and `errors` at +8. The caller initializes and synchronizes the block; the routines allocate nothing and saturate each counter at UINT64_MAX. A null pointer disables accounting. Existing four-argument `flashkv_pread_full` / `flashkv_pwrite_full` entry points and descriptor layout remain unchanged. This is a per-call/per-worker block, not a shared concurrent counter.

The batch dispatcher now exposes `flashkv_batch_execute_counted` with an optional fourth SysV argument (`rcx`) pointing to eight caller-owned qwords: read attempts, read terminal completions, read bytes, read errors, write attempts, write terminal completions, write bytes, write errors. Attempts count descriptors claimed for a valid read/write operation; terminal completions count successful generation-checked descriptor state transitions, even when the I/O result is an error (the error counter distinguishes that case). Byte/error pairs are passed to the exact-transfer helpers. The legacy `flashkv_batch_execute` remains unchanged and takes no metrics block.

Future dispatcher-level extension fields (not part of the initial two-qword helper ABI):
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

The initial helper exposes only the `bytes` and `errors` qwords described above; request attempts, completions, requested bytes, short counts, last errno, cancellation, and identity-aware block multiplicity remain future dispatcher-level extensions. All fields are bounded integer counters. Updates saturate rather than wrap. No heap allocation, global unbounded maps, hidden background workers, or implicit shared state. A null/disabled counter pointer preserves the existing behavior.

## 4. Accounting semantics

- **Attempted request:** a valid read descriptor is claimed for execution.
- **Terminal completion:** the dispatcher successfully publishes the generation-checked terminal result to the descriptor. This includes terminal I/O errors; inspect the separate error counter/result to distinguish success.
- **Requested bytes:** validated descriptor length.
- **Transferred bytes:** positive bytes actually returned by each syscall, accumulated immediately, including short progress before a later failure. EINTR contributes zero.
- **Short read:** terminal EOF/short-transfer outcome according to the existing exact-read contract; EINTR retries are not separate requests.
- **Error:** terminal negative errno or zero-progress EOF/error after the wrapper's documented retry behavior. The counted exact-transfer routines increment the error qword once per failed call; argument-validation failures before I/O are not included.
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

1. Review the caller-owned exact-transfer and batch-dispatch counter APIs and compatibility guarantees.
2. Deterministically test short-progress-then-error, successful reads, read EOF, and mixed read/write batch accounting.
3. Run GitHub CI and static ELF inspection; fix any failures before merging.
4. Publish a storage-only baseline.
5. Defer MSI validation until CI is green and a specific hardware-dependent question remains.

This work must be a separate branch/PR from restart enumeration and recovery. No code change in PR #4 is proposed by this RFC.
