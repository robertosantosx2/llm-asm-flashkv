# Contributing to ASM-FlashKV

ASM-FlashKV is an optional NASM-only extension designed to comply with the Phase 01–03 rules of [llm.asm](https://github.com/robertosantosx2/llm.asm).

## Non-negotiable implementation rules

1. Production implementation code is **100% x86-64 NASM**.
2. Build with `nasm` and GNU `ld`; no C, C++, Rust, compiler-generated runtime, libc, libm, CUDA, or third-party runtime library.
3. Linux services are reached through direct x86-64 syscalls from assembly.
4. Python or shell may be used only for offline test orchestration/reference generation where justified; never as a runtime dependency.
5. The ordinary llm.asm KV-cache remains the default and must remain usable without FlashKV.
6. No change to `.asmbin` v1/v2 or model weights is allowed without a separately specified compatibility proposal.
7. No raw NVMe controller takeover, driver unbinding, raw-sector writes, or destructive storage experiments.
8. No performance claim without exact commands, hardware/software details, raw measurements, and repeated runs.

## Scope

In scope: NASM block manager, metadata validation, checksum routines, bounded file-backed storage, direct syscall I/O, queue/batch state machines, optional residency/prefetch policies, tests, and integration documentation.

Out of scope: CUDA/DOCA, GPU-direct RDMA, Ascend, C/C++/Rust helpers, external storage engines, HTTP services, generic host wrappers, and claims that SSD offload accelerates dense attention without measurement.

## Engineering practices

- Keep changes small and cohesive.
- Define every on-disk structure with explicit sizes, offsets, endianness, version, and reserved fields.
- Check every addition, multiplication, offset, length, and alignment operation for overflow before use.
- Treat disk metadata as untrusted input.
- Never expose partially written blocks as valid.
- Use generation numbers and checksums to detect stale/corrupt records.
- Make I/O state transitions explicit and idempotent where possible.
- Keep error paths and resource cleanup auditable.
- Preserve registers and stack alignment at all ABI boundaries.
- Add a negative test for every validation rule.
- Keep performance tests separate from correctness tests.

## Verification

Run:

```bash
make clean
make all
make check
```

Before claiming integration readiness, additionally provide:
- bit-exact token parity against the ordinary KV-cache path;
- block-format round-trip and corruption tests;
- crash/restart and truncated-file tests;
- bounded-memory and out-of-range I/O tests;
- baseline-vs-enabled latency and throughput measurements;
- exact MSI CPU, RAM, SSD, kernel, NASM, and build configuration.

## Pull requests

A PR must state the invariant being protected, describe the test coverage, include exact reproduction commands, and distinguish measured results from hypotheses. Do not mix unrelated refactors.
