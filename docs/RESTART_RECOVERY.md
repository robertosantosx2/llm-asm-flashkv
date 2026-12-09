# Restart enumeration and recovery design

Status: implementation in progress. The manifest codec, durable no-replace publisher, bounded single-file loader, canonical filename decoder, bounded `linux_dirent64` parser, `getdents64` wrapper, safe candidate loader with filename/header identity cross-check, and low-level read-only record-set verifier now exist. A bounded directory scanner now drives enumeration, safe manifest loading and record-set verification into a caller-owned candidate array. Candidate results retain the canonical name, numeric generation, session ID and exact manifest length; capacity exhaustion is an explicit error. The sort helper provides deterministic session grouping and newest-generation-first ordering. The separate `flashkv_recovery_sort_candidates` helper orders session IDs lexicographically and generations by unsigned numeric value descending; duplicate session/generation identities are rejected. Directory order is never used as a recency signal. No session is considered recoverable merely because a filename or manifest header exists.

## Goals and non-goals

Recovery must discover candidate committed manifests after process restart using only a caller-supplied trusted directory descriptor and safe managed-file operations. It must fail closed on ambiguous or incomplete state and must never mutate inference state or release memory.

This phase does not implement session activation, KV allocation, model adapters, cleanup/garbage collection, or inference integration. It does not use raw NVMe access, controller takeover, mount/swap changes, or GPU-direct I/O.

## Canonical committed-manifest filename

A committed manifest filename is deterministic and encodes its immutable identity:

`s-<32 lowercase hex session-id>-g-<16 lowercase hex generation>.mf1`

- The session ID is the 16-byte manifest field rendered as 32 lowercase hexadecimal characters.
- Generation is the non-zero 64-bit manifest field rendered as exactly 16 lowercase hexadecimal characters, most-significant nibble first.
- The prefix, separators, suffix, character case, and exact length are fixed.
- Temporary publication names are not committed names and must never be treated as candidates.
- The scanner must parse the filename and compare both encoded identity fields with the fully validated manifest header. A mismatch is corruption, not a reason to silently accept the file under another identity.

The publisher API continues to accept basenames from its caller. The session manager is responsible for constructing this canonical final name before publication. This naming rule does not change the v1 manifest binary layout.

## Enumeration contract

The implementation uses bounded NASM APIs over an already-open directory descriptor. `asm/restart_recovery.asm` exposes `flashkv_recovery_getdents`, `flashkv_recovery_next_dirent`, `flashkv_recovery_parse_name`, `flashkv_recovery_classify_name`, `flashkv_recovery_load_candidate`, `flashkv_manifest_verify_records`, `flashkv_recovery_scan`, and `flashkv_recovery_sort_candidates`. The candidate loader composes canonical name decoding with `flashkv_manifest_load_at` and rejects a filename/header session or generation mismatch. The verifier checks the manifest inventory against fixed 4 KiB records, including physical-slot bounds and uniqueness. The scanner `flashkv_recovery_scan` drives the `getdents64`/dirent loop and invokes these candidate and record checks for each canonical entry. It must:

1. Enumerate entries with Linux `getdents64` using a caller-owned bounded buffer.
2. Validate every directory record before advancing: minimum record size, record length within returned bytes, NUL-terminated name within the record, and no arithmetic overflow.
3. Ignore ordinary unrelated files and known temporary names. A name claiming the committed-manifest namespace but failing the exact canonical grammar must be reported as malformed; it must not be followed or deleted.
4. For each canonical candidate, open relative to the trusted directory fd with `O_NOFOLLOW`, require a regular file, and use the bounded loader to validate exact file length, manifest CRCs, canonical inventory and reserved fields.
5. Compare filename session/generation to the validated manifest session/generation. Reject mismatches.
6. Return candidates incrementally or into an explicitly bounded caller buffer. Never allocate based on untrusted directory contents and never silently truncate results.
7. Treat read/permission/I/O errors as recovery errors, not as evidence that a session is absent.

The scanner does not trust `d_type`; symlinks, directories, devices and other non-regular objects must be rejected by the safe open/fstat path if they occupy a canonical manifest name.

## Scanner API and caller workspace

The complete scanner entry point is:

`flashkv_recovery_scan(rdi=trusted_dirfd, rsi=workspace_config)`

The caller allocates the workspace as fourteen 64-bit words (112 bytes):

| Offset | Field | Meaning |
|---:|---|---|
| 0 | `data_fd` | Open descriptor for the managed block-record file |
| 8 | `slot_count` | Number of configured 4 KiB record slots |
| 16 | `file_limit` | Maximum permitted data-file extent in bytes |
| 24 | `dir_buffer` | Caller-owned `getdents64` buffer |
| 32 | `dir_buffer_capacity` | Buffer capacity in bytes |
| 40 | `manifest_buffer` | Reusable caller-owned manifest buffer |
| 48 | `manifest_capacity` | Manifest buffer capacity |
| 56 | `identity_scratch` | At least 24 bytes for parsed filename identity |
| 64 | `record_scratch` | At least 4096 bytes for one record |
| 72 | `slot_bitmap` | Caller-owned physical-slot uniqueness bitmap |
| 80 | `slot_bitmap_bytes` | Available bitmap bytes |
| 88 | `candidate_array` | Caller-owned output array |
| 96 | `candidate_capacity` | Number of 96-byte descriptors available |
| 104 | `candidate_count_out` | Pointer to a 64-bit count, reset to zero on any error |

A successful scan returns the number of fully verified candidates and writes the same value to `candidate_count_out`. Any malformed reserved name, I/O error, invalid manifest, failed record check, or capacity exhaustion returns a negative errno and resets the published count to zero. The output array may contain stale partial bytes after failure; callers must ignore it unless the function returns a non-negative count.

Each 96-byte candidate descriptor contains the canonical NUL-terminated basename in bytes 0–57, the unsigned generation at offset 64, the 16-byte session ID at offset 72, and the exact manifest length at offset 88. The scanner preserves filesystem enumeration order and does not infer recency from it.

Call `flashkv_recovery_sort_candidates(rdi=array, rsi=count, rdx=capacity)` when deterministic ordering is required. It sorts session IDs lexicographically ascending and generations by unsigned numeric value descending within each session. Duplicate session/generation pairs return `-EEXIST`; generation values are never compared as filename strings.

## Candidate ordering and conflicts

- A session may have multiple generations. They are immutable snapshots, not overwrites.
- Generation comparison is unsigned 64-bit numeric comparison, not lexical filename ordering.
- The recovery layer must not infer that the numerically largest generation is valid/current until its entire referenced record set has passed verification.
- If multiple valid manifests for one session are found, expose the candidates and their generations to the session manager; policy for selecting a resumable snapshot must be explicit.
- A malformed canonical-name entry, filename/header mismatch, or duplicate logical identity must be surfaced as a recovery fault. Do not silently skip it and fall back to an older generation.
- Never delete older generations or orphan records as part of enumeration.

## Record-set verification gate

A manifest is only a candidate until all of these checks pass:

1. Every physical slot is within the configured data-file slot count and is unique within the manifest.
2. Every referenced 4 KiB record can be read exactly and passes record header/payload CRC and padding validation.
3. Every record matches the manifest's session ID, model fingerprint, generation, logical block ID, and exact valid payload length.
4. The number of validated records equals the manifest entry count; no duplicate, missing, or substituted record is accepted.
5. The sum of valid payload bytes equals the manifest's total KV bytes (also enforced by the codec).
6. The model adapter later proves complete tensor-range coverage, no gaps/overlaps, and exact compatibility with the current KV layout before any restore allocation is published.

Slot uniqueness, slot bounds, and record-set checks belong to the recovery/session-manager layer, not the manifest codec. The first implementation should keep enumeration and record verification separate so each can be fault-injected independently.

## Crash and failure semantics

- A temporary file without a canonical committed name is never a committed session.
- A canonical final name with a truncated, malformed, CRC-invalid, or identity-mismatched manifest is a recovery fault; do not load it as a session.
- If publication returned `-EUCLEAN`, the caller retained the source KV. After restart, the final name may or may not be durable; if present, it is only a candidate and must pass all validation gates.
- An I/O error during enumeration or record verification must not be converted into a cache miss.
- Recovery is read-only. Reclamation of temporary files, stale generations, and orphan records is a later explicit operation with separate safety tests.

## Acceptance tests

1. Empty directory and unrelated files produce no candidates.
2. Exact canonical names parse session ID and generation correctly, including leading zeroes.
3. Wrong length, uppercase hex, invalid separators, zero generation, and malformed names in the reserved namespace are reported.
4. Truncated directory records, invalid `d_reclen`, missing NUL terminators, and buffer-boundary records are rejected.
5. Symlink and non-regular canonical-name entries are rejected without following them.
6. Manifest CRC failure, trailing bytes, filename/header mismatch, and duplicate identity are rejected.
7. Multiple generations are enumerated and numerically ordered without overwriting or deleting any generation.
8. Slot out-of-range, duplicate slot, missing record, corrupt record, wrong session/model/generation/logical ID, and payload-length mismatch are rejected.
9. Injected `getdents64`, open, fstat, read, and record-read errors remain visible as errors.
10. Enumeration and verification never mutate files or publish a session as ACTIVE.

Directory-name classification ignores unrelated files, accepts only the canonical committed-name form, and treats malformed names under the reserved s- prefix as recovery faults. The dirent parser rejects pointer-end wrap before dereferencing the caller buffer. The primitive tests cover canonical filename decoding (including lowercase hex and non-zero generation), malformed names and directory records, safe candidate loading, filename/header mismatch, successful record-set verification, duplicate physical slots, and out-of-range slots. The `getdents64` wrapper retries `EINTR`; a deterministic test hook injects one `EINTR` followed by a real directory read, then injects `EIO` and verifies that the hard error is returned unchanged. These tests pass GitHub Actions run [#260](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48205402137). These tests pass GitHub Actions run [#255](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48203823959). The scanner emits candidates in filesystem enumeration order; callers that need deterministic ordering must invoke `flashkv_recovery_sort_candidates` before selecting a generation. Its numeric ordering and duplicate-identity rejection are covered by tests. Full open/stat/read fault injection and multiple fully populated generation fixtures remain pending. The implementation is complete only when every acceptance test passes in GitHub CI and on the MSI. Until then, restart recovery and park/restore remain unavailable.
