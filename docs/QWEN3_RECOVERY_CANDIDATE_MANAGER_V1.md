# Qwen3 recovery candidate manager gate v1

Status: NASM helper implemented. This is the manager-side identity/name gate layered on top of PR #27; it is not yet a full directory-scan orchestrator or a runtime restore path.

## API

`flashkv_qwen3_recovery_candidate_gate_at(rdi=trusted_dirfd, rsi=candidate_descriptor[96], rdx=validated_manifest_buffer, rcx=metadata_staging[224])`

The caller must supply a candidate descriptor produced by `flashkv_recovery_scan` and a manifest buffer that has already passed manifest validation and complete KV-record verification. The helper:

1. Parses the descriptor's canonical manifest basename with the existing strict manifest-name parser.
2. Requires the parsed filename identity, descriptor generation/session ID, and validated manifest generation/session ID to agree.
3. Derives the exact sidecar basename `q3m-<32 lowercase hex session-id>-g-<16 lowercase hex generation>.meta` from that bound identity.
4. Calls `flashkv_recovery_verify_qwen3_metadata_at`, which loads and validates the exact 224-byte metadata sidecar and binds its session ID, generation and model/layout fingerprint to the manifest.

The function returns zero only if every step succeeds. Parse, I/O, format and codec errors propagate; identity mismatches return `-ESTALE`. It never converts missing or invalid metadata into a cache miss.

## Safety boundary

- No changes to `flashkv_recovery_scan` or its 112-byte workspace ABI.
- No arbitrary sidecar basename is accepted from the manager caller; it is derived from the verified candidate identity.
- The caller must not expose the candidate as Qwen3-resumable unless this helper returns zero.
- The caller remains responsible for ensuring the candidate came from a successful read-only scan and that the supplied manifest/record verification belongs to that same candidate. Revalidate records if the storage threat model permits concurrent mutation between scan and manager processing.
- This helper does not enumerate candidates, select a generation, allocate a restore arena, coordinate inference workers, publish runtime pointers, or implement park/restore.
- Manifest v1 still does not cryptographically bind the sidecar digest. This helper checks identity and sidecar integrity, not a cryptographic relationship between the two files.

## Tests

The unit test checks exact canonical sidecar-name derivation, successful gate propagation, descriptor/manifest generation mismatch rejection, and preservation of sidecar I/O errors. The strict manifest filename parser and sidecar loader retain their own independent test suites.
