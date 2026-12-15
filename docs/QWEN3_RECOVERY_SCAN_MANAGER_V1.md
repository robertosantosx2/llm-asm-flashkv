# Qwen3 recovery scan manager v1

Status: NASM orchestration entry point implemented and covered by CI tests. This is a read-only candidate eligibility layer; it is not session activation or runtime restore.

## API

`flashkv_recovery_scan_qwen3(rdi=trusted_dirfd, rsi=manager_workspace[128])`

The first 112 bytes of the workspace are byte-for-byte the existing `flashkv_recovery_scan` workspace. The extension is:

| Offset | Field | Meaning |
|---:|---|---|
| 112 | `metadata_staging` | Caller-owned buffer of at least 224 bytes |
| 120 | `metadata_staging_capacity` | Must be at least 224 |

The existing fields, candidate descriptor layout, and 112-byte generic scanner ABI remain unchanged.

## Orchestration

1. Calls the generic read-only scanner. It enumerates canonical manifests and verifies every referenced KV record.
2. For each returned candidate, reloads the manifest through `flashkv_recovery_load_candidate`, re-binding the canonical filename to the validated manifest header.
3. Re-runs `flashkv_manifest_verify_records` against the reloaded manifest. This deliberately closes the scan-to-manager gap for mutable or corrupted backing data.
4. Calls `flashkv_qwen3_recovery_candidate_gate_at`, which derives the canonical generation-specific metadata basename and invokes the strict 224-byte sidecar/identity gate.
5. Returns the candidate count only if every candidate passes. Any candidate error clears `candidate_count_out` to zero and returns the underlying error. It never silently filters a bad Qwen3 candidate and falls back to another generation.

An undersized or missing metadata staging buffer is rejected before scanning. On that workspace error, the output count is cleared when its pointer is supplied.

## Safety boundary

- The generic scanner's 112-byte ABI is unchanged.
- The manager is read-only and does not activate a session.
- It does not choose a latest generation; callers still apply explicit generation policy to the fully gated candidate set.
- Callers must treat the result as Qwen3-resumable eligibility only, not as proof that the current runtime can restore it.
- The adapter must still verify tensor-range coverage and exact runtime compatibility before a future staged restore.
- There is no worker quiescence, runtime capture, restore arena, atomic runtime pointer publication, or inference parity here.
- Manifest v1 still does not cryptographically bind the sidecar digest. Sidecar CRC and identity binding are checked, but this is not a cryptographic cross-file digest commitment.

## Tests

The NASM orchestration test uses deterministic stubs to verify that two candidates each cause manifest reload, record verification, metadata gating, and tensor coverage validation; that a metadata or coverage error on the second candidate invalidates the entire output set; and that an undersized metadata staging buffer is rejected with a cleared count. The independent tensor-coverage suite checks geometry-derived byte counts, contiguous logical IDs, exact chunk/tail lengths, layout rejection, and validator-error propagation. Existing scanner, manifest, record, metadata codec, sidecar I/O, and candidate-name gate suites independently cover their own contracts.
