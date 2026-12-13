# Qwen3 recovery metadata gate v1

Status: implemented NASM validation primitive. It is an additional gate for a Qwen3 session manager; it does not silently change the existing generic scanner workspace ABI.

## API

`flashkv_recovery_verify_qwen3_metadata_at(rdi=trusted_dirfd, rsi=metadata_basename, rdx=validated_manifest_buffer, rcx=metadata_staging_224)`

The caller must first obtain a manifest through the existing safe recovery candidate loader and validate its referenced KV records. This function then:

1. Opens the named sidecar relative to the trusted directory fd through the existing managed regular-file loader.
2. Requires an exact 224-byte file and validates the complete metadata ABI, CRC-32C, reserved bytes, geometry and sampling/PRNG semantics.
3. Compares metadata generation, session ID and model/layout fingerprint against manifest-v1 fields.
4. Returns zero only on exact identity match; returns the underlying I/O/format error or `-ESTALE` for identity mismatch.

The metadata staging buffer is written only after the sidecar has been completely read and validated by `flashkv_qwen3_metadata_load_at`. Callers must not treat missing or invalid metadata as a cache miss or silently fall back to an older generation.

## Deterministic sidecar name

The session manager derives the basename from the already-validated manifest identity:

`q3m-<32 lowercase hex session-id>-g-<16 lowercase hex generation>.meta`

The manifest filename remains `s-<session>-g-<generation>.mf1`. The two names must encode exactly the same identity. The gate accepts a basename rather than deriving it itself; name construction and comparison to the manifest filename remain manager responsibilities.

## Required recovery orchestration

For Qwen3 resumable candidates, the session manager must require all gates in this order:

1. Canonical manifest filename and manifest header identity match.
2. Full manifest inventory and every referenced KV record pass the existing read-only recovery verifier.
3. The generation-specific metadata sidecar passes this metadata gate.
4. Metadata session ID, generation and model/layout fingerprint match the manifest.
5. The Qwen3 adapter independently verifies complete tensor-range coverage and exact runtime compatibility before any restore allocation is published.

Only then may the manager expose the candidate as eligible for a later staged restore. This PR does not modify `flashkv_recovery_scan` or its 112-byte workspace; generic/non-Qwen3 manifest scanning remains unchanged. The Qwen3 session manager must call this gate before presenting a candidate as resumable.

## Scope

This is not session activation, runtime capture, worker quiescence, park/restore, sidecar digest binding in manifest v1, Qwen4 support or inference parity. A valid sidecar alone is not a committed session; the matching manifest and all KV records must also pass their existing checks. A manifest without its valid matching sidecar is not Qwen3-resumable.
