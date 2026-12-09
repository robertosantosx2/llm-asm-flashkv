# Restart enumeration and recovery design

Status: bounded candidate-integrity pipeline implemented and CI-tested. Directory enumeration, safe named-manifest loading, filename/header identity validation, and complete referenced-record verification are composed into one incremental candidate API. Session/generation conflict reporting, adapter tensor-range compatibility, and restore publication/state transitions remain unimplemented. No session is considered recoverable merely because a filename or manifest header exists.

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

The parser foundation is implemented in `asm/restart_enumeration.asm`. `flashkv_getdents64_read` issues Linux x86-64 `getdents64` with a caller-owned buffer capped at 1 MiB and retries `EINTR`; `flashkv_getdents64_next` validates one returned dirent64 record (minimum size, `d_reclen`, buffer extent, non-empty NUL-terminated name) and returns the next byte cursor. `flashkv_manifest_name_parse` accepts only the exact 57-byte lowercase canonical filename and decodes the 16-byte session ID plus non-zero generation into caller-owned storage. The new live syscall test opens `/tmp`, reads a directory batch, and parses every returned record. CI run [#312](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48291096145) passes the 13-executable build, correctness suite, and static ELF inspection. `flashkv_manifest_enum_next` now retains a caller-owned directory fd/buffer/cursor/EOF state, refills bounded batches, skips unrelated names, returns one canonical candidate at a time, and fails closed on malformed names in the reserved `s-` namespace. The iterator does not open files. `flashkv_manifest_load_named_at` now composes canonical filename parsing, the bounded `flashkv_manifest_load_at` path, manifest CRC/inventory validation, and an exact filename-vs-header session ID/generation comparison. The loader opens relative to the trusted dirfd with `O_NOFOLLOW`/`O_CLOEXEC`, adds `O_NONBLOCK` so a FIFO cannot stall recovery before `fstat`, requires a regular file, bounds its size, reads the exact file length, and validates the serialized manifest. The filename/header mismatch path returns `-ESTALE`. `asm/recovery_candidate.asm` exports `flashkv_recovery_next_verified`, composing the caller-owned directory iterator, safe named-manifest loader, filename/header identity comparison, and record-set verifier. Each call returns one fully verified candidate (`1`), directory EOF (`0`), or the first negative error. It deliberately stops on a malformed canonical candidate or record fault rather than silently skipping to an older generation. The caller retains ownership of the directory state, manifest buffer, record scratch, slot bitmap, data fd and configured file bounds.\n\nThe iterator and loader are now composed into an end-to-end bounded candidate pipeline over an already-open trusted directory descriptor. Remaining recovery-manager work must:

1. Enumerate all candidates and expose multiple valid generations for a session without silently choosing the numerically largest one.
2. Surface malformed canonical entries, filename/header mismatches, duplicate session/generation identities and record-set faults as explicit recovery errors.
3. Prove complete model-adapter tensor-range coverage, no gaps/overlaps, and exact compatibility with the current KV layout before allocating or publishing restored KV state.
4. Define explicit restore publication/state transitions; source KV remains resident until every validation and restore step succeeds.
5. Treat read/permission/I/O errors as recovery errors, not as evidence that a session is absent.

The scanner must not trust `d_type`; symlinks, directories, devices and other non-regular objects must be rejected by the safe open/fstat path if they occupy a canonical manifest name.

## Candidate ordering and conflicts

- A session may have multiple generations. They are immutable snapshots, not overwrites.
- Generation comparison is unsigned 64-bit numeric comparison, not lexical filename ordering.
- The recovery layer must not infer that the numerically largest generation is valid/current until its entire referenced record set has passed verification.
- If multiple valid manifests for one session are found, expose the candidates and their generations to the session manager; policy for selecting a resumable snapshot must be explicit.
- A malformed canonical-name entry, filename/header mismatch, or duplicate logical identity must be surfaced as a recovery fault. Do not silently skip it and fall back to an older generation.
- Never delete older generations or orphan records as part of enumeration.

## Record-set verification gate

`asm/manifest_record_verify.asm` now exports `flashkv_manifest_records_verify`. It first validates the complete serialized manifest, then iterates its bounded inventory using a caller-owned 4 KiB scratch record and slot bitmap. It rejects slots outside the configured slot count/file extent, duplicate physical slots, incomplete reads, corrupt record headers/payloads/padding, generation/session/model/logical-block mismatches, and payload-length mismatches. It also recomputes the sum of valid payload bytes against the manifest total. The bitmap is cleared and rebuilt on each invocation; the current implementation caps slot count at 16,777,216 to keep the bitmap operation bounded. The function is read-only and performs no allocation.

A manifest is a recoverable snapshot only after all of these checks pass:

1. Every physical slot is within the configured data-file slot count and is unique within the manifest.
2. Every referenced 4 KiB record can be read exactly and passes record header/payload CRC and padding validation.
3. Every record matches the manifest's session ID, model fingerprint, generation, logical block ID, and exact valid payload length.
4. The number of validated records equals the manifest entry count; no duplicate, missing, or substituted record is accepted.
5. The sum of valid payload bytes equals the manifest's total KV bytes (also enforced by the codec).
6. The model adapter later proves complete tensor-range coverage, no gaps/overlaps, and exact compatibility with the current KV layout before any restore allocation is published.

Slot uniqueness, slot bounds, and record-set checks belong to the recovery/session-manager layer, not the manifest codec. The pipeline composes separate enumeration, manifest-loading and record-verification modules so each layer remains independently testable and fault-injectable.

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
8. Slot out-of-range, duplicate slot, missing record, corrupt record, wrong session/model/generation/logical ID, and payload-length mismatch are rejected by the record-set verifier.
9. Injected `getdents64`, open, fstat, read, and record-read errors remain visible as errors.
10. Enumeration and verification never mutate files or publish a session as ACTIVE.

The candidate-integrity pipeline is now exercised end-to-end in GitHub CI. Full restart/restore remains unavailable until conflict policy, adapter tensor-range coverage, explicit restore publication/state transitions, and consolidated MSI validation are complete.
## Verified-generation catalog

`asm/recovery_catalog.asm` adds a bounded, caller-owned catalog for candidates already returned successfully by `flashkv_recovery_next_verified` (or by the verified candidate iterator contract):

- `flashkv_recovery_catalog_init` initializes caller-owned state and a caller-owned fixed-capacity entry array; the current hard cap is 1,048,576 entries.
- `flashkv_recovery_catalog_add` independently reparses the canonical basename and requires the decoded session/generation identity to match the candidate identity before insertion.
- Every distinct session/generation is retained. An exact duplicate session+generation is rejected with `-EEXIST`; a full catalog returns `-ENOSPC`.
- When one session appears with multiple generations, all entries for that session receive the conflict flag. The state counts each conflicted session once, even if three or more generations are present.
- The API reports inventory and conflicts only. It does not choose the newest generation, discard older candidates, allocate KV, or publish restored state.
- Failed duplicate/full/identity checks do not append an entry; conflict flags are only changed after capacity is confirmed.

The new no-libc smoke test covers distinct sessions, two and three generations for one session, one-time conflict counting, duplicate rejection, capacity exhaustion, and filename/identity mismatch.