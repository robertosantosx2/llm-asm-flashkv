# Qwen3 metadata + manifest commit ordering v1

Status: pure storage transaction helper. This is not a live runtime park operation and does not prove that the manifest's referenced KV records were written by the caller.

## 1. Purpose

The helper binds the 224-byte Qwen3 metadata envelope to a validated manifest-v1 identity, then publishes the metadata sidecar before publishing the KV manifest. The manifest remains the final discoverability/commit marker.

## 2. NASM descriptor ABI

`flashkv_qwen3_session_commit_at(rdi=descriptor)` accepts a caller-owned 72-byte descriptor:

| Offset | Type | Field |
|---:|---|---|
| 0 | u64 | trusted directory fd (nonnegative) |
| 8 | ptr | metadata temporary basename |
| 16 | ptr | metadata final basename |
| 24 | ptr | 224-byte metadata envelope |
| 32 | u64 | metadata length; exactly 224 |
| 40 | ptr | manifest temporary basename |
| 48 | ptr | manifest final basename |
| 56 | ptr | serialized manifest-v1 buffer |
| 64 | u64 | exact manifest length |

## 3. Validation and publication sequence

Before creating either file, the helper:

1. Decodes and fully validates the metadata envelope into private stack staging.
2. Validates the complete manifest-v1 buffer and inventory.
3. Constructs the expected identity from manifest-v1 generation/session/fingerprint fields.
4. Compares session ID, generation, and model/layout fingerprint using the metadata identity matcher.

Only after all checks pass:

5. Publishes and durably syncs the metadata sidecar.
6. Publishes the KV manifest last using the existing immutable no-replace API.

Returns zero only after both publication APIs report durable success. Any failure is returned to the caller. If sidecar publication succeeded but manifest publication fails, the sidecar remains an orphan; this helper does not delete it because a post-rename manifest directory-sync failure may be indeterminate. Recovery must treat a sidecar without a valid matching manifest as non-parked data.

## 4. Caller obligations and limitations

The caller must:

- hold the global writer lock and own the session transaction;
- reserve the generation and append-only KV slots;
- persist, sync, read back, and validate every referenced KV record before calling this helper;
- supply unique generation-specific basenames;
- retain source K/V on every nonzero return, including `-EUCLEAN`;
- reconcile ambiguous post-rename errors before retrying.

This helper does not reserve generations/slots, write KV records, inspect the ledger, scan recovery candidates, bind a sidecar digest into manifest v1, release source KV, capture runtime state, coordinate workers, or publish runtime pointers. Its integration test uses a synthetic manifest to test identity and ordering only; it is not evidence of a complete KV snapshot or resumable inference session.

Manifest v1 still provides no cryptographic sidecar digest binding. The exact identity cross-check plus sidecar CRC protects against accidental mismatch/corruption only.
