# MSI validation report

## Result

**PASS — standalone NASM build, deterministic correctness suite, and static ELF inspection.**

Four local validations have now passed on the MSI. The latest run validates the bounded restart scanner and its record-set verification/fault-injection suite in addition to the prior storage primitives, request lifecycle and session-manifest tests. This report does not qualify end-to-end KV-cache integration or storage performance.

## Latest MSI run: eleven-test suite

| Field | Value |
|---|---|
| Repository | `robertosantosx2/llm-asm-flashkv` |
| Validated commit | `602cc1dd9a2736935f5cf46779c0f1cfadfe23e3` |
| Validation time (UTC) | `2026-12-09 01:04:05` |
| OS kernel | `Linux 7.0.0-44-generic` |
| Architecture | `x86_64` |
| Assembler | `NASM 3.01` |
| Linker | `GNU ld 2.46` |
| Local log | `~/logs/flashkv-msi/20261209T010405Z/validation.log` |

Results: clean build of eleven statically linked NASM executables; all eleven correctness tests passed; all eleven ELF executables have no dynamic section. Coverage includes checked arithmetic/CRC-32C, managed-file safety and positional I/O, record validation, atomic and multiprocess slot allocation, logical-block indexing, generation-safe request lifecycle, injected I/O and durability failures, canonical session-manifest encoding/identity/checksums/inventory bounds, and durable manifest publication/no-replace/readback.

Runner result: `ALL VALIDATION STEPS PASSED`, `RESULT: PASS`.

## Latest MSI run: restart recovery (12-suite validation)

| Field | Value |
|---|---|
| Repository | `robertosantosx2/llm-asm-flashkv` |
| Validated commit | `2a66f383f43be3e2ba6e125d00265f847cd8d87c` |
| Validation time (UTC) | `2026-12-11 18:36:41` |
| OS kernel | `Linux 7.0.0-44-generic` |
| Architecture | `x86_64` |
| Assembler | `NASM 3.01` |
| Linker | `GNU ld 2.46` |
| Local log | `~/logs/flashkv-msi/20261211T183641Z/validation.log` |

Results: clean build of twelve statically linked NASM executables; all twelve correctness suites passed, including the complete bounded restart-recovery scanner; all twelve ELF executables have no dynamic section. Recovery coverage includes canonical filename/manifest identity, bounded directory enumeration, record-set verification, numeric multi-generation sorting, capacity exhaustion, symlink/non-regular rejection, empty directories, post-scan integrity checks, and injected getdents/openat/fstat/manifest-read/record-read failures. Runner output: `ALL VALIDATION STEPS PASSED`, `RESULT: PASS`.

GitHub Actions [run #432](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48410035504) also passed build, all 12 executable test suites, and static ELF verification at this exact commit.

## Previous MSI runs

| Commit | UTC | Tests | Result | Log |
|---|---|---:|---|---|
| `d65f704885ff766391e1d179dd7919bac4c7da60` | `2026-12-09 00:49:08` | 9 | PASS | `~/logs/flashkv-msi/20261209T004908Z/validation.log` |
| `f50e98f396cb3c3328cd6f35633b2cc1f6d2172a` | `2026-12-09 00:29:53` | 7 | PASS | `~/logs/flashkv-msi/20261209T002953Z/validation.log` |

The nine-test run included deterministic `EINTR`, short-I/O, `ENOSPC`, `fdatasync`, and record-commit barrier fault injection. The earlier locale-dependent ELF inspection issue was corrected by setting `LC_ALL=C` in the Makefile.

## Scope and limitations

This result proves that the current standalone NASM implementation builds and passes its deterministic tests on the MSI environment listed above.

It does **not** yet establish:

- filesystem/SSD throughput, latency, endurance, or behavior under storage pressure;
- asynchronous kernel I/O or overlap between inference compute and storage I/O;
- model-specific KV packing/unpacking or safe eviction/residency policy;
- session parking/restoration with exact KV preservation;
- exact greedy-token parity against ordinary in-memory KV;
- end-to-end llm.asm integration or inference performance.

No raw NVMe device, controller unbind, mount manipulation, swap manipulation, CUDA path, or inference kernel was used or changed.

## Next qualification gates

1. Specify and test session identity, generation, and exact-byte park/restore semantics before connecting a model adapter.
2. Prove complete tensor-range coverage, no gaps/overlaps, and exact model/KV-layout compatibility before restore allocation.
3. Define transactional publication, staged restore, source-KV retention on indeterminate durability, and crash recovery for the full session lifecycle.
4. Validate the managed regular-file backend and filesystem/SSD behavior with reproducible measurements on the normal mounted filesystem.
5. Implement a minimal, default-off llm.asm adapter only after the KV layout and residency contract is explicit.
6. Measure memory reduction, restore latency, and exact token parity before making any performance claim.


## Latest MSI run: append-only allocation ledger v1 (14-suite validation)

| Field | Value |
|---|---|
| Repository | `robertosantosx2/llm-asm-flashkv` |
| Validated commit | `0c86842a28e1fc4bd675a77496fe1d42cf097604` |
| Validation time (UTC) | `2026-12-11 22:29:54` |
| OS kernel | `Linux 7.0.0-44-generic` |
| Architecture | `x86_64` |
| Assembler | `NASM 3.01` |
| Linker | `GNU ld 2.46` |
| Local log | `~/logs/flashkv-msi/20261211T222954Z/validation.log` |

The exact PR HEAD was fetched and checked out detached; the validation script confirmed the expected full SHA and the working tree was clean. Results: clean build of fourteen statically linked NASM executables; all fourteen correctness tests passed, including global writer lock, append-only allocation, durable generation journals, cross-session record/manifest transactions, aborted-park isolation, and read-only recovery. All fourteen ELF executables passed static inspection and had no dynamic section. Runner output: `ALL VALIDATION STEPS PASSED`, `RESULT: PASS`. The previous Makefile shell-status diagnostic did not recur.

GitHub Actions [run #583](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48888036084) passed build, all fourteen tests, smoke test, and static ELF verification at this same exact commit.

This is targeted validation on the checkout filesystem. It is not a physical SSD power-cut/sudden-power-loss qualification, endurance test, or performance benchmark.


## Latest MSI run: Qwen3 FAST_Q8 canonical tensor adapter (15-suite validation)

| Field | Value |
|---|---|
| Repository | `robertosantosx2/llm-asm-flashkv` |
| Validated commit | `b5288580af51d3765779219d95c38dad990228cb` |
| Validation time (UTC) | `2026-12-11 22:57:02` |
| OS kernel | `Linux 7.0.0-44-generic` |
| Architecture | `x86_64` |
| Assembler | `NASM 3.01` |
| Linker | `GNU ld 2.46` |
| Local log | `~/logs/flashkv-msi/20261211T225702Z/validation.log` |

The exact adapter PR commit was checked out detached. The runner built fifteen statically linked NASM test executables; all fifteen correctness suites passed, including Qwen3 FAST_Q8 canonical K/V tensor pack/unpack, byte-exact valid-prefix restoration, untouched physical tails, capacity/position bounds, and overflow rejection. All fifteen ELF executables passed static inspection and had no dynamic section. Runner output: `ALL VALIDATION STEPS PASSED`, `RESULT: PASS`.

This validates the standalone tensor codec on the MSI. It does not establish FlashKV record-stream integration, session metadata/PRNG capture, transactional park/restore, inference token parity, performance, or physical SSD power-cut/sudden-power-loss behavior.
