# Qwen3 metadata sidecar I/O v1

Status: NASM sidecar publication/load implementation proposal. The pure 224-byte codec is implemented separately. This module does not publish the KV manifest and does not make a session PARKED by itself.

## 1. File identity and naming

Each metadata sidecar is immutable and generation-specific. Production callers derive the final basename only from the 16-byte session ID and nonzero u64 generation:

`q3m-<32 lowercase hex session-id>-<16 lowercase hex generation>.meta`

The temporary basename uses the same stem plus `.tmp`. Names are single path components, contain no slash, and are opened relative to a trusted directory fd. The exact final basename is never reused for another generation. The I/O API accepts basenames from the caller; name construction and identity cross-checking remain coordinator responsibilities.

## 2. NASM API

### Publish

`flashkv_qwen3_metadata_publish_at(rdi=dirfd, rsi=temp_basename, rdx=final_basename, rcx=envelope, r8=exact_bytes)`

- Requires exactly 224 bytes.
- Validates the complete envelope with `flashkv_qwen3_metadata_decode` before creating a file.
- Uses exclusive, no-follow regular-file creation with mode 0600.
- Writes exactly 224 bytes, calls `fdatasync`, closes, atomically renames with `renameat2(RENAME_NOREPLACE)`, then `fsync`s the directory.
- Returns 0 only after all durability barriers succeed.
- Removes only the supplied temporary basename on every pre-rename failure.
- Returns `-EUCLEAN` if directory fsync fails after rename. The final sidecar may exist; caller must retain source KV, must not publish the KV manifest, and must reconcile on restart.

### Load

`flashkv_qwen3_metadata_load_at(rdi=dirfd, rsi=basename, rdx=dst, rcx=capacity)`

- Requires capacity >=224.
- Opens a regular file relative to the trusted directory fd.
- Requires exact on-disk size 224; truncation and trailing bytes are rejected.
- Reads exactly 224 bytes into private staging memory, closes the file, then calls the pure metadata decoder.
- Returns 224 only after CRC and all semantic checks pass.
- Caller destination remains byte-for-byte unchanged on any failure.

Both functions reject empty, dot, dot-dot, and slash-containing basenames. They do not accept arbitrary paths, follow symlinks, overwrite existing generations, or mutate the manifest.

## 3. Commit ordering

The metadata sidecar is published before the KV manifest:

1. Reach an adapter-approved quiescent boundary and capture metadata.
2. Persist/read back/validate KV records.
3. Publish and durably sync the generation-specific metadata sidecar.
4. Publish the KV manifest last using the existing manifest publication API.
5. Treat the generation as discoverable only when the manifest is valid and the matching sidecar passes exact identity checks.

If sidecar publication returns nonzero, do not publish the manifest and do not release source KV. If sidecar publication returns `-EUCLEAN`, the file may exist but its directory entry durability is indeterminate; retain source KV and reconcile before retrying. An orphan sidecar without a manifest is not a parked session.

## 4. Scope and limitations

This module does not:

- reserve generations or slots;
- derive basenames from session identity (caller responsibility);
- cross-check session ID/generation/fingerprint against the manifest;
- bind a sidecar digest into manifest v1;
- scan or repair sidecars during recovery;
- capture live runtime metadata, coordinate workers, park, restore, or publish runtime pointers;
- implement Qwen4 or generic typed state objects.

Manifest v1 still does not cryptographically bind the sidecar. The envelope CRC protects against accidental corruption, and the coordinator must compare session ID, generation, and model/layout fingerprint. Stronger binding requires a future manifest version.
