# Allocation ledger v1 — syscall and binary ABI

Status: frozen v1 implementation contract. NASM implementation, syscall-fault matrix, boundary tests, read-only existing-session validation, and end-to-end record/manifest transaction tests are in draft PR #14. GitHub CI [run #583](https://github.com/robertosantosx2/llm-asm-flashkv/actions/runs/48888036084) and targeted MSI validation both pass at commit `0c86842a28e1fc4bd675a77496fe1d42cf097604` (all 14 executables and static ELF inspection). Final source/external review remains. Refines docs/ALLOCATION_LEDGER.md.

## 1. Calling convention and exports

All routines use x86-64 System V AMD64. Preserve RBX, RBP, R12-R15; maintain 16-byte stack alignment before CALL; do not retain caller pointers. Raw syscall failures are negative errno in RAX. Public functions return zero or negative errno unless noted. No libc, PLT, dynamic loader, or external runtime.

Implemented exports:
- flashkv_writer_lock_at(dirfd, lock_name) -> locked fd >= 0 or -errno.
- flashkv_writer_unlock(fd) -> 0 or -errno; consumes/closes fd.
- flashkv_slot_reserve_append(data_fd, requested_count, max_slots, max_file_bytes, out_first_slot, out_count) -> 0 or -errno.
- flashkv_generation_reserve_at(dirfd, session_id[16], out_generation) -> 0 or -errno; creates a journal only for a new session; caller MUST hold global writer lock.
- flashkv_generation_validate_at(dirfd, session_id[16], out_last_generation) -> 0 or -errno; read-only; missing journal is `-ENOENT`, empty/corrupt journal is `-EUCLEAN`; caller MUST hold lock when using result to allocate.
- flashkv_generation_reserve_existing_at(dirfd, session_id[16], out_generation) -> 0 or -errno; validates an existing journal and reserves its next generation without recreating missing/corrupt state; caller MUST hold global writer lock.

Out parameters remain unchanged on error. The caller owns the lock descriptor after acquisition and holds it through generation/slot reservation, record writes, readback and manifest publication/reconciliation. Unlock consumes it on every path.

## 2. Global writer lock

Canonical basename: `.flashkv-writer.lock`, one component in a trusted managed directory. Create using openat with O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC|O_NOFOLLOW, mode 0600. On EEXIST reopen O_RDWR|O_CLOEXEC|O_NOFOLLOW. Validate regular-file type using fstat. The first creator fsyncs dirfd before returning. The lock file is permanent: never unlink, rename, truncate or replace it. The directory must not be writable by untrusted/non-cooperating actors.

Acquire Linux flock syscall 73 with LOCK_EX|LOCK_NB (6), retry EINTR. EWOULDBLOCK/EAGAIN returns -EBUSY; never proceed unlocked. Each attempt opens a new file description; do not dup a shared descriptor. Kernel releases lock when the last descriptor for that open description closes or process exits. Unlock uses LOCK_UN (8), then close; preserve first error while still attempting close. Advisory locking protects only cooperating writers.

## 3. Physical append-only slot reservation

Record size = 4096. Caller supplies an existing managed regular data fd. Never create, unlink, shrink, punch holes, compact or truncate it.

Inputs: requested_count in 1..max_slots; max_slots is exclusive slot limit; max_file_bytes <= INT64_MAX and multiple of 4096. Under global lock:
1. fstat; reject negative st_size or st_size > max_file_bytes.
2. first_slot = ceil(st_size/4096), checked. A partial tail is skipped, never filled.
3. end_slot = first_slot + requested_count, checked and <= max_slots.
4. end_bytes = end_slot*4096, checked and <= max_file_bytes and INT64_MAX.
5. Require end_bytes > st_size; otherwise fail -EUCLEAN.
6. ftruncate(data_fd,end_bytes), then fdatasync(data_fd). Only after both succeed publish out_first_slot/out_count.

After successful fdatasync the whole range is consumed forever, including after abort. A crash before records are written leaves orphan/sparse capacity; next reservation starts at persisted file extent. If ftruncate/fdatasync fails, return no range and prohibit record writes; retry recomputes from fstat. The caller holds global lock through writes and manifest publication. Assumptions: local Linux filesystem honors fdatasync for file-size metadata; network/weak filesystems are out of scope until validated.

## 4. Per-session generation journal v1

For session ID 16 bytes, basename is `g-` + 32 lowercase hex digits + `.log` (38 bytes excluding NUL). `flashkv_generation_reserve_at` is the new-session entry point: it opens relative to dirfd with O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC|O_NOFOLLOW, mode 0600; EEXIST reopens O_RDWR|O_CLOEXEC|O_NOFOLLOW. Validate regular file. New journal requires fsync(dirfd) before returning a generation. Existing sessions MUST use `flashkv_generation_validate_at` or `flashkv_generation_reserve_existing_at`; never call the create-capable entry point merely because an existing session's journal is missing.

Each reservation is a fixed 64-byte little-endian record. The per-session journal is capped at 16 MiB (262,144 records); a reservation that would exceed this bound returns `-E2BIG` without changing the output parameter. This bounds startup/append scan work. V1 has no journal compaction; reaching the cap requires a future versioned checkpoint/compaction design and must fail closed.

| Offset | Size | Field |
|---:|---:|---|
| 0 | 8 | ASCII `FKVGEN1\0` |
| 8 | 4 | version = 1 |
| 12 | 4 | record_size = 64 |
| 16 | 16 | exact session ID |
| 32 | 8 | non-zero generation |
| 40 | 16 | reserved, all zero |
| 56 | 4 | CRC-32C over all 64 bytes with this field zero |
| 60 | 4 | reserved, zero |

Validate all fields, identity, reserved bytes and CRC. Complete records must have strictly increasing generations. Reject journal sizes at or above 16 MiB before scanning; a partial tail below the cap can be repaired only if the resulting full record remains within the cap. Any malformed complete record, duplicate/decreasing generation or identity mismatch fails closed. The read-only validator requires at least one complete valid generation; missing, empty, or torn-first-record journals cannot be treated as an existing session.

### Torn final record

Parse complete 64-byte records through floor(st_size/64)*64. If st_size%64 != 0, the remaining bytes are an incomplete final reservation: generation is returned only after full 64-byte write and successful fdatasync, so this tail cannot be a successful reservation. On the next attempt, overwrite only this incomplete tail at offset floor(st_size/64)*64 with the next full 64-byte record, using pwrite_full then fdatasync. Do not truncate or alter any complete record. A short write or sync error returns no generation. On restart, a complete CRC-valid record is consumed; a partial tail is eligible for the same repair. A complete invalid-CRC record is corruption, never skipped or overwritten.

Next generation = max(valid generations)+1, or 1 for empty journal. Checked unsigned addition; UINT64_MAX -> -EOVERFLOW. Only after exact full-record write AND fdatasync succeeds may out_generation be written. A generation is consumed forever after success, even if later slot/record/manifest work fails. Global writer lock serializes all journal operations; no per-session lock is required.

## 5. New-session and existing-session rules

- Use `flashkv_generation_reserve_at` only when the session manager has authoritative proof that the session ID is new.
- Use `flashkv_generation_validate_at` to inspect an existing session without mutation; it returns the last complete generation and accepts a repairable partial tail only when at least one complete record exists.
- Use `flashkv_generation_reserve_existing_at` for the next generation of an existing session. It validates first, then reserves under the same caller-held global lock.
- A missing journal returns `-ENOENT`; an empty, torn-first-record, malformed, or corrupt journal returns `-EUCLEAN`. Existing-session APIs never create or repair missing state.

## 6. Error/ownership rules

- -EBUSY: global writer lock not acquired.
- -EUCLEAN: durable state ambiguous/corrupt; do not guess or retry allocation.
- Successful generation reservation consumes generation forever.
- Successful slot reservation consumes full range forever.
- Slot failure after generation success does not roll back generation.
- Manifest publish -EUCLEAN retains source KV; reconcile before release.
- Recovery scanner remains read-only and never opens or mutates allocation journals.

## 7. Required fault tests

Lock EAGAIN/EBUSY, allocator fstat error, negative/oversized st_size, ftruncate failure, fdatasync failure, directory fsync failure, pwrite EIO/EINTR/short write, generation CRC/identity/order corruption (including valid-CRC semantic mutations of version, record size, identity, reserved fields, zero generation, and duplicate/decreasing generation), partial tail repair, directory fsync failure on journal creation, lock release after child death, sparse extent, exact configured limits, UINT64_MAX generation overflow, sparse extents, signed `off_t` boundary, one-slot-over-limit rejection, and slot-count/byte-offset arithmetic overflow. Test hooks exist only in test builds; production code uses direct syscalls.

## 8. Explicit scope

No GC, slot reuse, concurrent writers, lock-file repair, repair of complete journal corruption, chat metadata, inference integration or MSI validation during design. The target filesystem must be identified and validated on MSI before production use.
