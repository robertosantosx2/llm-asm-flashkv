# ASM-FlashKV architecture

## 1. Design objective

Provide an optional storage tier for KV-cache blocks while preserving the semantics and default execution path of llm.asm. The implementation is constrained to pure x86-64 NASM and direct Linux syscalls, consistent with llm.asm Phases 01–03.

The project adopts MFlashKV's useful systems ideas — fixed-size blocks, batched requests, asynchronous overlap, explicit completion handling, and residency management — but does not port its GPU/transport stack.

## 2. Runtime topology

```text
llm.asm inference
  ├─ ordinary in-memory KV cache (default; unchanged)
  └─ optional FlashKV adapter
       ├─ model/layout capability gate
       ├─ KV residency manager
       │    ├─ HOT: resident memory
       │    ├─ COLD: persisted cache-file blocks
       │    └─ IN_FLIGHT: submitted / completing
       ├─ block map + versioned metadata
       ├─ bounded batch scheduler
       └─ NASM syscall I/O engine
            └─ managed cache file on a supported filesystem
```

No external daemon, library, GPU runtime, kernel module, raw NVMe access, or controller ownership transfer is part of this design.

## 3. Feature gating

FlashKV is opt-in. The adapter must validate:
- model architecture and exact KV tensor geometry;
- supported KV element representation and scale metadata;
- block-size and alignment compatibility;
- available memory budget and configured cache-file bounds;
- Linux syscall and filesystem behavior required by the selected I/O mode.

If any mandatory capability is missing, initialization returns a specific error and the caller retains the normal in-memory KV path. No automatic fallback may conceal a correctness failure after a request has partially mutated cache state.

## 4. Block model

The initial storage unit is a fixed 4 KiB logical block, inspired by MFlashKV. This is a design target, not a universal model packing rule. A model adapter defines the mapping from layer/head/token ranges to block payloads. A block must never mix incompatible tensor types or scale domains.

A versioned block record will include:
- magic and format version;
- model/layout fingerprint;
- session identifier and generation;
- logical block identifier;
- payload length and representation;
- checksum;
- validity/commit marker;
- reserved fields that must be zero.

Exact byte offsets and checksums are frozen in [BLOCK_FORMAT.md](BLOCK_FORMAT.md). The NASM builder now constructs the v1 header and zero-padded payload, and the validator checks the magic, version, header size, committed flag, generation, payload bounds, reserved bytes, header/payload CRCs, and zero padding. Caller code must still compare session/model/logical-block identity against the requested object. All integer fields use explicitly documented little-endian encoding.

## 5. State machine

```text
FREE -> RESERVED -> WRITING -> VALID -> READING -> RESIDENT
                    |             |
                    v             v
                  ERROR         EVICTABLE
```

A block is visible as VALID only after payload and metadata have been written and verified according to the selected commit protocol. Interrupted writes must be treated as invalid. Generation counters prevent stale references from aliasing newly allocated blocks.

## 6. Batching and request lifecycle

The NASM request pool provides fixed-capacity 64-byte descriptors with explicit FREE, RESERVED, QUEUED, IN_FLIGHT, COMPLETING, COMPLETE, and ERROR states. Reservation, worker claim, completion ownership, and recycle use atomic compare-exchange. Each descriptor carries operation, checked file offset, buffer, length, generation, and result. Completion rechecks generation after acquiring COMPLETING so a stale worker cannot publish into a recycled descriptor.

The synchronous batch dispatcher scans a fixed descriptor capacity, claims queued work, executes exact positional reads/writes, and publishes byte counts or negative errno results through the generation-safe completion path. Queue capacity is the backpressure boundary. This dispatcher is not an asynchronous kernel-I/O backend and does not overlap inference compute; async submission/finish and measured overlap remain future work.

## 7. Storage safety and syscall layer

The implemented opening primitive accepts a trusted, already-open directory descriptor and a single non-empty basename. It rejects empty names, `.`, `..`, and names containing `/`; it forces `O_CLOEXEC | O_NOFOLLOW`, then uses `fstat` to accept only regular files. Non-regular objects are closed and rejected.

The positional-I/O layer exposes NASM wrappers for Linux `pread64`, `pwrite64`, `fdatasync`, and `ftruncate`. It also provides exact-transfer read/write loops that retry `EINTR`, handle short positive transfers, and fail on premature EOF. Raw wrappers return kernel results, including negative errno values. The test harness verifies regular-file create/open/close, a four-byte positional write/read round trip, `fdatasync`, EOF behavior, directory rejection, traversal rejection, and final-component symlink rejection through `O_NOFOLLOW`. A separate NASM harness verifies v1 record construction, structural validation, and rejection of payload corruption, non-zero reserved bytes, an unset COMMITTED flag, zero generation, and oversized payload. The managed-file test also commits a complete record using the v1 three-phase invalid-header/payload/committed-header protocol, syncing after each phase, then reads it back through a bounded exact-read path and validates the record. The identity matcher checks generation, session ID, model fingerprint, and logical block ID before a cache entry is accepted. A bounded recovery scan walks aligned record slots only within the configured extent and caller-supplied record budget, skips corrupt/truncated/stale entries, and returns only a full identity match. The in-memory slot map is a caller-owned bounded bitmap; `LOCK BTS/BTR` makes allocation, release, and recovery-time reservation atomic between concurrent workers. A separate fixed-capacity open-addressed index maps logical block IDs to physical slots and generations. Insert/lookup are bounded and reject conflicting duplicate IDs; callers must externally serialize index mutation and lookup in this v1 implementation. Recovery rebuild initializes the index and inserts only structurally valid records whose session ID and model fingerprint match the requested session; duplicate logical IDs with conflicting slots/generations and capacity exhaustion are hard errors. A rebuild routine clears the map and scans the configured slot extent, marking only records that pass structural validation and full session/model/block identity matching. Corrupt, truncated, and stale records remain free. Initialization is a one-time operation that must complete before the map is shared. CI also forks four workers against one shared bitmap; each reserves eight slots and the parent verifies 32 unique occupied bits after joining all workers. Configured file extent, alignment, negative offset, and negative file-limit checks are exercised. Tests also simulate interruption after header invalidation, after payload persistence, and during a 64-byte torn final-header write; all three states remain invalid to the reader.

The session-manifest v1 codec binds session generation, session/model identity, adapter contract version, KV element type, total KV bytes, and sorted logical-block inventory. It validates canonical ordering, per-entry lengths, reserved bytes, exact byte accounting, and CRC-32C. A separate NASM publisher writes a validated manifest to an exclusive temporary regular file, fdatasyncs it, closes it, publishes it with renameat2(RENAME_NOREPLACE), then fsyncs the directory. A directory-fsync failure after rename is reported as indeterminate; callers must retain source KV. See [SESSION_MANIFEST_FORMAT.md](SESSION_MANIFEST_FORMAT.md). Restart recovery and park/restore orchestration remain pending.\n\nThe commit routine requires a caller-supplied configured file extent and an already validated managed-file descriptor. It validates the record before I/O, checks the aligned record range against the configured extent and signed Linux offset range, and returns success only after the final `fdatasync`. The caller still owns buffer lifetime, exclusive record ownership, cache-file policy, and model/session identity matching. Deterministic fault injection at all commit barriers, including EINTR/short I/O/ENOSPC, is implemented and CI-tested. The latest nine-test suite also includes the manifest codec; MSI validation is recorded in [MSI_VALIDATION.md](MSI_VALIDATION.md).

Before persistence is enabled, the backend must also:
- enforce configured file-size and record-count limits;
- use checked offsets and lengths for every I/O operation;
- implement the v1 invalid-header / payload / committed-header sync sequence;
- never claim durability before the final sync succeeds;
- verify all record metadata, checksums, reserved bytes, and payload padding;
- keep cache cleanup explicit and confined to the selected cache directory.

The backend never opens raw NVMe namespaces, unbinds kernel drivers, mounts/unmounts filesystems, or manipulates swap. Direct I/O is a capability to be measured, not assumed; the first implementation should use buffered regular-file I/O until alignment and filesystem behavior have dedicated tests.

## 8. Dense versus sparse attention

For dense GQA, every previous token's KV may be required at each decode step. Offloading cold blocks can therefore cause read amplification and latency. It is a capacity/session-lifecycle feature first, not an assumed tok/s optimization.

Sparse KV retrieval requires a model-provided selection contract. Any lookahead/prefetch policy must be backed by model-specific evidence and must not silently skip KV entries for a dense model. A sparse profile is a later milestone, not part of the baseline.

## 9. Hardware selection

The feature remains CPU-first and independent of CUDA. Hardware/model selection is explicit and conservative. A CPU with AVX2 or AVX-VNNI does not automatically imply that FlashKV is beneficial; ISA detection remains the responsibility of the inference engine, while storage capability is checked separately.

The RTX 3050 SM86 is not a Hopper-class GPU and cannot run MFlashKV's original Hopper/DOCA GPU-direct path. This project does not attempt to emulate that path.

## 10. Required invariants

1. Disabled mode has no FlashKV I/O and preserves the existing code path.
2. Enabled mode cannot change token results versus the ordinary cache.
3. No out-of-range file access is possible from malformed metadata.
4. No invalid or incomplete block can become visible as valid.
5. All queues and allocations are bounded.
6. Unsupported configurations fail safely.
7. A failed FlashKV operation never corrupts the ordinary KV state.
