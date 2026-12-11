# Allocation ledger v1 — frozen ABI and on-disk records

Status: implementation contract for `feature/allocation-ledger-implementation-v1`.

Tracking: [issue #10](https://github.com/robertosantosx2/llm-asm-flashkv/issues/10). This branch is stacked on the design-only allocation PR #11. It does not change the read-only recovery scanner or the coordinator contract.

## 1. Lock contract

- Lock basename: `.flashkv-writer.lock`.
- Open relative to the caller's trusted directory fd with `openat(O_RDWR|O_CREAT|O_CLOEXEC|O_NOFOLLOW, 0600)`.
- Validate the resulting descriptor as a regular file using `fstat`.
- Every acquisition opens a fresh file description. Never share or duplicate a lock fd between independent writer attempts.
- Acquire Linux `flock(fd, LOCK_EX|LOCK_NB)` (x86-64 syscall 73, operation 6). `-EWOULDBLOCK` is returned as busy; no fallback to unlocked operation exists.
- Keep the lock descriptor open for the entire reservation + record-write + readback + manifest-publication transaction. Close releases the lock on every exit and kernel process death releases it automatically.
- If the lock file is newly created, sync the directory before proceeding. The file is persistent and is never unlinked by normal operation; unlinking a locked inode would permit split-brain locks.
- Advisory locking protects cooperating FlashKV writers only. The directory and data file must not be modified by non-cooperating processes.

## 2. Data-file high-water ABI

`flashkv_allocator_reserve_slots(data_fd, requested_count, max_slots, max_file_bytes, out_first_slot, out_count)` is called only while the global writer lock is held.

- `fstat` Linux x86-64 `st_size` is read as signed 64-bit at offset 48. Negative values fail closed.
- `first = ceil(st_size / 4096)`; the existing partial tail is never filled.
- `end = first + requested_count`, `extent = end * 4096`; every operation is checked for unsigned overflow.
- Require `requested_count > 0`, `end <= max_slots`, `extent <= max_file_bytes`, and `extent <= INT64_MAX`.
- Extend with `ftruncate(data_fd, extent)`, then `fdatasync(data_fd)`. Return the range only after both succeed.
- No rollback/truncate is attempted on error. Recompute from `fstat` on a later attempt. No record write may start on a failed or indeterminate reservation.

## 3. Generation journal ABI

Journal basename is derived only from the 16-byte session ID:
`g-` + 32 lowercase hexadecimal characters + `.v1`.
No user-supplied path fragment is accepted. Open with `O_RDWR|O_CREAT|O_CLOEXEC|O_NOFOLLOW`, validate regular-file type, and operate only while holding the global lock.

Each journal cell is exactly 64 bytes, little-endian:

| Offset | Size | Field |
|---:|---:|---|
| 0 | 8 | ASCII magic `FKVGEN1\0` |
| 8 | 4 | version = 1 |
| 12 | 4 | cell size = 64 |
| 16 | 16 | exact session ID |
| 32 | 8 | non-zero unsigned generation |
| 40 | 16 | reserved, all zero |
| 56 | 4 | CRC-32C over bytes [0,56) |
| 60 | 4 | commit marker `0x314E4547` (`GEN1`) |

The commit marker is the final field and is covered by neither the CRC nor the record identity. The CRC protects all identity, generation, and reserved bytes. Reservation uses a two-phase cell commit: write bytes [0,60) exactly and `fdatasync`; then write the 4-byte commit marker at offset +60 exactly and `fdatasync` again. The generation is returned only after both syncs succeed. A full valid cell is consumed permanently, even if a later operation fails.

Journal scan rules:

1. Validate every complete 64-byte cell in order. Session ID, magic, version, size, reserved bytes, CRC, commit marker, and strictly increasing non-zero generation must all match.
2. A complete cell with the commit marker present must validate every field and CRC; any mismatch fails closed. A complete cell with the marker absent is accepted as an interrupted reservation only when its CRC over bytes [0,56) is valid and all fields/reserved bytes are canonical. Any other malformed complete cell fails closed.
3. A final short cell is an interrupted append and is not a reservation. Preserve every byte; never truncate or overwrite it. A short tail shorter than 60 bytes, or one whose 60-byte prefix is not a fully valid canonical reservation prefix, fails closed because its intent cannot be established safely.
4. For a valid 60-byte uncommitted prefix, the next append offset is `align_up(file_size, 64)`. Write zero padding only into the gap between old EOF and aligned offset and `fdatasync` the journal. This turns the old incomplete cell into a full 64-byte cell with a zero (absent) marker, which remains recognizable by its valid 60-byte prefix.
5. Append the next cell at the aligned offset using the two-phase commit protocol above. Never write into the preserved 60-byte prefix.
6. Generation is `last_valid_generation + 1` with checked unsigned arithmetic. If no complete valid cell exists, first generation is 1. Exhaustion fails closed.

A crash before the 60-byte prefix is durable leaves an invalid short tail and the journal fails closed. A crash after the valid 60-byte prefix but before the marker leaves a recognizable uncommitted cell; its bytes are preserved and the next append uses the next 64-byte boundary. A crash after marker persistence leaves a full valid consumed generation, even if the final sync returned an error. The caller receives no generation on any write or sync error.

## 4. Ordering and descriptor ownership

The coordinator must hold the global lock continuously across:

1. Generation journal validation and durable generation reservation.
2. Physical slot high-water reservation and durable extent sync.
3. Every record write and readback verification.
4. Final manifest publication attempt, including the directory-sync outcome.

The allocator owns only descriptors it opens. The caller owns the trusted directory fd and the data fd. The allocator closes its lock and journal descriptors on every return path. A close error is reported if no earlier error exists; it must not replace the first failure. The caller must not begin record writes unless both generation and slot reservation returned success.

## 5. Error and recovery boundary

- Recovery enumeration stays read-only and never opens or changes allocator journals.
- Missing journals may be created only by the allocator while holding the global lock. A malformed existing journal is not treated as empty.
- No slot reuse, journal compaction, journal truncation, record deletion, or garbage collection is implemented.
- A failed generation or slot reservation never returns an output identity/range.
- A successfully returned generation or slot range is permanently consumed.
- This ABI does not make non-cooperating external file mutation safe; the managed directory must remain exclusively controlled by FlashKV.
