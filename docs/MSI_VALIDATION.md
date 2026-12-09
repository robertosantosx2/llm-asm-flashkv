# MSI validation report

## Result

**PASS — standalone NASM build, deterministic correctness suite, and static ELF inspection.**

This report records two successful local validations on the MSI. The initial seven-test run at `f50e98f` was followed by a nine-test run at `d65f704`, which includes deterministic I/O and record-commit fault injection. The session-manifest codec, durable publisher and bounded loader were added after that MSI run and are currently GitHub-CI-tested only (eleven executable tests). This report does not qualify end-to-end KV-cache integration or storage performance.

## Reproducibility

| Field | Value |
|---|---|
| Repository | `robertosantosx2/llm-asm-flashkv` |
| Validated commit | `f50e98f396cb3c3328cd6f35633b2cc1f6d2172a` |
| Validation time (UTC) | `2026-12-09 00:29:53` |
| OS kernel | `Linux 7.0.0-44-generic` |
| Architecture | `x86_64` |
| Assembler | `NASM 3.01` |
| Linker | `GNU ld 2.46` |
| Local log | `~/logs/flashkv-msi/20261209T002953Z/validation.log` |

## Latest MSI run: nine-test suite

| Field | Value |
|---|---|
| Validated commit | `d65f704885ff766391e1d179dd7919bac4c7da60` |
| Validation time (UTC) | `2026-12-09 00:49:08` |
| Kernel / architecture | `Linux 7.0.0-44-generic` / `x86_64` |
| NASM / linker | `NASM 3.01` / `GNU ld 2.46` |
| Local log | `~/logs/flashkv-msi/20261209T004908Z/validation.log` |

Results: nine NASM executables built; all nine correctness tests passed, including `EINTR`, short I/O, `ENOSPC`, and all three record-commit durability barriers; all nine ELF executables were statically linked with no dynamic section. Runner result: `ALL VALIDATION STEPS PASSED`, `RESULT: PASS`.

## Earlier seven-test run

- Clean build of all seven NASM test executables present at the validated commit.
- Checked arithmetic and CRC-32C primitives.
- Managed-file safety, positional I/O, synchronization, truncation, and EOF handling.
- FlashKV v1 record construction, validation, and corruption rejection.
- Bounded atomic slotmap allocation and release.
- Concurrent slot allocation across forked workers.
- Bounded logical-block index insertion and lookup.
- Generation-safe bounded request descriptor lifecycle.
- Static ELF inspection: all seven executables are x86-64 statically linked and have no dynamic section.
- Final runner result: `ALL VALIDATION STEPS PASSED`, `RESULT: PASS`.

The earlier locale-dependent ELF inspection failure was corrected by setting `LC_ALL=C` in the Makefile. The successful run above was performed after pulling that fix.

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

1. Run the current eleven-test suite on the MSI after the session-manifest publisher/loader merge; add directory-wide restart enumeration and recovery tests before treating sessions as parkable.
2. Specify and test session identity, generation, and exact-byte park/restore semantics before connecting a model adapter.
3. Validate the managed regular-file backend only inside a dedicated temporary directory on the normal mounted filesystem.
4. Implement a minimal, default-off llm.asm adapter only after the KV layout and residency contract is explicit.
5. Measure memory reduction, restore latency, and exact token parity before making any performance claim.
