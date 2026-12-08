# Test strategy

Tests are split into deterministic correctness checks and hardware performance experiments.

## Current bootstrap checks

`make all` assembles and links the standalone NASM smoke executable. `make check` executes it and verifies a zero exit status.

## Required future test groups

- Checked arithmetic: add/multiply overflow, negative/invalid dimensions, offset wrap.
- Layout: block boundaries, partial final blocks, per-layer/head mapping, alignment.
- Metadata: magic/version/reserved bytes, model fingerprint, generation, checksum.
- Storage: short read/write, EINTR, ENOSPC, permission errors, invalid path, bounded file size.
- State machine: illegal transitions, duplicate completion, stale completion, queue saturation.
- Recovery: truncated header/payload, torn commit, checksum mismatch, interrupted session.
- Semantics: ordinary KV vs FlashKV exact greedy token parity.
- Performance: RAM baseline vs warm/cold storage, latency percentiles, memory footprint, prefill/decode throughput.

No benchmark is a correctness test. Hardware results must include raw logs and complete configuration.
