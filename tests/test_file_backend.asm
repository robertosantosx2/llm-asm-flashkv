; No-libc integration tests for the managed regular-file syscall boundary.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/slotmap.asm"
%include "asm/block_index.asm"
%include "asm/record_store.asm"
%include "asm/request_pool.asm"
%include "asm/batch_dispatch.asm"

%define AT_FDCWD       -100
%define O_RDONLY       0
%define O_RDWR         2
%define O_CREAT        0x40
%define O_EXCL         0x80
%define O_DIRECTORY    0x10000
%define SYS_openat     257
%define SYS_unlinkat   263
%define SYS_symlinkat  266

SECTION .text
_start:
    sub     rsp, 512                ; private scratch for I/O buffers, maps, and descriptors
    ; Open /tmp once, then use only single-component names relative to its fd.
    mov     eax, SYS_openat
    mov     edi, AT_FDCWD
    lea     rsi, [rel tmp_directory]
    xor     edx, edx                 ; O_RDONLY
    xor     r10d, r10d
    syscall
    test    rax, rax
    js      .fail
    mov     r13, rax                 ; trusted temporary directory fd

    ; Create a uniquely named regular file without following symlinks.
    mov     rdi, r13
    lea     rsi, [rel test_basename]
    mov     edx, O_RDWR | O_CREAT | O_EXCL
    mov     ecx, 384                 ; 0600
    call    flashkv_open_regular_at
    test    rax, rax
    js      .fail_cleanup
    mov     r12, rax

    ; Positional write must transfer exactly four bytes.
    mov     rdi, r12
    lea     rsi, [rel test_payload]
    mov     edx, 4
    xor     ecx, ecx
    call    flashkv_pwrite_full
    cmp     rax, 4
    jne     .fail_cleanup

    ; fdatasync must succeed before the test reads the persisted bytes.
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_cleanup

    ; Positional read must return the same four bytes.
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, 4
    xor     ecx, ecx
    call    flashkv_pread_full
    cmp     rax, 4
    jne     .fail_cleanup
    cmp     dword [rsp], 0x2121564b ; "KV!!"
    jne     .fail_cleanup

    ; ftruncate extends the file; the extended range must read as zeroes.
    mov     rdi, r12
    mov     esi, 8
    call    flashkv_ftruncate
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, 4
    mov     ecx, 4
    call    flashkv_pread64
    cmp     rax, 4
    jne     .fail_cleanup
    cmp     dword [rsp], 0
    jne     .fail_cleanup

    ; Restore the original length and sync the metadata update.
    mov     rdi, r12
    mov     esi, 4
    call    flashkv_ftruncate
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_cleanup

    ; Reading at EOF returns zero rather than fabricating a full block.
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, 1
    mov     ecx, 4
    call    flashkv_pread64
    test    rax, rax
    jnz     .fail_cleanup

    ; Exact read treats premature EOF as -ENODATA, not a successful short read.
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, 1
    mov     ecx, 4
    call    flashkv_pread_full
    cmp     rax, -61
    jne     .fail_cleanup

    ; Zero-length exact I/O is a successful no-op.
    mov     rdi, -1
    xor     esi, esi
    xor     edx, edx
    xor     ecx, ecx
    call    flashkv_pread_full
    test    rax, rax
    jnz     .fail_cleanup

    ; Build and durably commit a v1 record at an aligned file offset.
    mov     eax, 9                   ; mmap
    xor     edi, edi
    mov     esi, 8192
    mov     edx, 3                   ; PROT_READ | PROT_WRITE
    mov     r10d, 0x22               ; MAP_PRIVATE | MAP_ANONYMOUS
    mov     r8, -1
    xor     r9d, r9d
    syscall
    test    rax, rax
    js      .fail_cleanup
    mov     r15, rax
    lea     r14, [r15 + 4096]
    mov     qword [r14], 9
    lea     rdi, [r14 + 8]
    lea     rsi, [rel record_session]
    mov     ecx, 16
    cld
    rep movsb
    lea     rdi, [r14 + 24]
    mov     ecx, 32
    mov     al, 0x6b
    rep stosb
    mov     rax, 0x8877665544332211
    mov     [r14 + 56], rax

    mov     rdi, r15
    lea     rsi, [rel test_payload]
    mov     edx, 4
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail_cleanup

    ; A file-limit violation and an unaligned offset must fail before writes.
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     ecx, 8191
    call    flashkv_record_commit
    cmp     rax, -22
    jne     .fail_cleanup
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4097
    mov     ecx, 8192
    call    flashkv_record_commit
    cmp     rax, -22
    jne     .fail_cleanup
    mov     rdi, r12
    mov     rsi, r15
    mov     rdx, -4096
    mov     ecx, 8192
    call    flashkv_record_commit
    cmp     rax, -22
    jne     .fail_cleanup
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     rcx, -1
    call    flashkv_record_commit
    cmp     rax, -22
    jne     .fail_cleanup

    ; Commit uses invalidate -> payload -> committed header, syncing each phase.
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     ecx, 8192
    call    flashkv_record_commit
    test    rax, rax
    jnz     .fail_cleanup

    ; Bounded load rejects an insufficient configured extent before reading.
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     ecx, 8191
    call    flashkv_record_load
    cmp     rax, -22
    jne     .fail_cleanup

    ; Read and structurally validate the committed record from its file offset.
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     ecx, 8192
    call    flashkv_record_load
    test    rax, rax
    jnz     .fail_cleanup

    ; Identity must match generation, session, model fingerprint and block ID.
    mov     rdi, r15
    mov     rsi, r14
    call    flashkv_record_matches
    test    rax, rax
    jnz     .fail_cleanup
    xor     byte [r14 + 24], 1
    mov     rdi, r15
    mov     rsi, r14
    call    flashkv_record_matches
    cmp     rax, -116               ; -ESTALE
    jne     .fail_cleanup
    xor     byte [r14 + 24], 1

    ; Bounded recovery scan skips the invalid first slot and finds the second.
    mov     rdi, r12
    mov     rsi, r15
    xor     edx, edx
    mov     ecx, 8192
    mov     r8, r14
    mov     r9d, 2
    call    flashkv_record_scan_next
    cmp     rax, 4096
    jne     .fail_cleanup

    ; A stale model fingerprint must not be returned by recovery scanning.
    xor     byte [r14 + 24], 1
    mov     rdi, r12
    mov     rsi, r15
    xor     edx, edx
    mov     ecx, 8192
    mov     r8, r14
    mov     r9d, 2
    call    flashkv_record_scan_next
    cmp     rax, -2                 ; -ENOENT: no matching record
    jne     .fail_cleanup
    xor     byte [r14 + 24], 1

    ; Rebuild the in-memory slot bitmap from valid records in the session.
    mov     rdi, r12
    mov     rsi, r15
    mov     rdx, rsp
    mov     ecx, 2
    mov     r8d, 8192
    mov     r9, r14
    call    flashkv_slotmap_rebuild
    cmp     rax, 1
    jne     .fail_cleanup
    mov     rdi, rsp
    mov     esi, 2
    call    flashkv_slot_alloc
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, rsp
    mov     esi, 2
    call    flashkv_slot_alloc
    cmp     rax, -28                ; slot 1 reconstructed as occupied
    jne     .fail_cleanup

    ; A different model fingerprint rebuilds an empty map, not a stale hit.
    xor     byte [r14 + 24], 1
    mov     rdi, r12
    mov     rsi, r15
    mov     rdx, rsp
    mov     ecx, 2
    mov     r8d, 8192
    mov     r9, r14
    call    flashkv_slotmap_rebuild
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, rsp
    mov     esi, 2
    call    flashkv_slot_alloc
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, rsp
    mov     esi, 2
    call    flashkv_slot_alloc
    cmp     rax, 1
    jne     .fail_cleanup
    xor     byte [r14 + 24], 1

    ; Rebuild the logical-ID index from the same validated session records.
    mov     rdi, r12
    mov     rsi, r15
    mov     rdx, rsp
    mov     ecx, 2
    mov     r8d, 8192
    mov     r9, r14
    call    flashkv_index_rebuild
    cmp     rax, 1
    jne     .fail_cleanup
    mov     rdi, rsp
    mov     esi, 2
    mov     rdx, 0x8877665544332211
    call    flashkv_index_lookup
    cmp     rax, 1
    jne     .fail_cleanup
    cmp     rdx, 9
    jne     .fail_cleanup

    ; A mismatched model fingerprint must rebuild an empty logical-ID index.
    xor     byte [r14 + 24], 1
    mov     rdi, r12
    mov     rsi, r15
    mov     rdx, rsp
    mov     ecx, 2
    mov     r8d, 8192
    mov     r9, r14
    call    flashkv_index_rebuild
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, rsp
    mov     esi, 2
    mov     rdx, 0x8877665544332211
    call    flashkv_index_lookup
    cmp     rax, -2
    jne     .fail_cleanup
    xor     byte [r14 + 24], 1

    ; Queue a write, a successful read, and a read that reaches EOF.
    mov     rdi, rsp
    mov     esi, 3
    mov     edx, 192
    call    flashkv_request_pool_init
    test    rax, rax
    jnz     .fail_cleanup

    mov     rdi, rsp
    mov     esi, 3
    call    flashkv_request_reserve
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, rsp
    mov     esi, 2
    xor     edx, edx
    lea     rcx, [rel test_payload]
    mov     r8d, 4
    mov     r9d, 101
    call    flashkv_request_publish
    test    rax, rax
    jnz     .fail_cleanup

    mov     rdi, rsp
    mov     esi, 3
    call    flashkv_request_reserve
    cmp     rax, 1
    jne     .fail_cleanup
    lea     rdi, [rsp + 64]
    mov     esi, 1
    xor     edx, edx
    lea     rcx, [rsp + 192]
    mov     r8d, 4
    mov     r9d, 102
    call    flashkv_request_publish
    test    rax, rax
    jnz     .fail_cleanup

    mov     rdi, rsp
    mov     esi, 3
    call    flashkv_request_reserve
    cmp     rax, 2
    jne     .fail_cleanup
    lea     rdi, [rsp + 128]
    mov     esi, 1
    mov     edx, 8192
    lea     rcx, [rsp + 196]
    mov     r8d, 4
    mov     r9d, 103
    call    flashkv_request_publish
    test    rax, rax
    jnz     .fail_cleanup

    ; Opt-in dispatcher counters: 8 caller-owned qwords at rsp+256.
    ; read: attempts/completed/bytes/errors; write: attempts/completed/bytes/errors.
    mov     qword [rsp + 256], 0
    mov     qword [rsp + 264], 0
    mov     qword [rsp + 272], 0
    mov     qword [rsp + 280], 0
    mov     qword [rsp + 288], 0
    mov     qword [rsp + 296], 0
    mov     qword [rsp + 304], 0
    mov     qword [rsp + 312], 0
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, 3
    lea     rcx, [rsp + 256]
    call    flashkv_batch_execute_counted
    cmp     rax, 3
    jne     .fail_cleanup
    cmp     qword [rsp + 256], 2       ; read attempts
    jne     .fail_cleanup
    cmp     qword [rsp + 264], 2       ; terminally finished reads, including EOF
    jne     .fail_cleanup
    cmp     qword [rsp + 272], 4       ; successful read bytes
    jne     .fail_cleanup
    cmp     qword [rsp + 280], 1       ; read errors
    jne     .fail_cleanup
    cmp     qword [rsp + 288], 1       ; write attempts
    jne     .fail_cleanup
    cmp     qword [rsp + 296], 1       ; completed writes
    jne     .fail_cleanup
    cmp     qword [rsp + 304], 4       ; successful write bytes
    jne     .fail_cleanup
    cmp     qword [rsp + 312], 0       ; write errors
    jne     .fail_cleanup

    lea     rdi, [rsp]
    mov     esi, 101
    call    flashkv_request_result
    cmp     rax, 4
    jne     .fail_cleanup
    lea     rdi, [rsp + 64]
    mov     esi, 102
    call    flashkv_request_result
    cmp     rax, 4
    jne     .fail_cleanup
    cmp     dword [rsp + 192], 0x2121564b
    jne     .fail_cleanup
    lea     rdi, [rsp + 128]
    mov     esi, 103
    call    flashkv_request_result
    cmp     rax, -61
    jne     .fail_cleanup

    lea     rdi, [rsp]
    call    flashkv_request_recycle
    test    rax, rax
    jnz     .fail_cleanup
    lea     rdi, [rsp + 64]
    call    flashkv_request_recycle
    test    rax, rax
    jnz     .fail_cleanup
    lea     rdi, [rsp + 128]
    call    flashkv_request_recycle
    test    rax, rax
    jnz     .fail_cleanup

    ; Crash after phase 1: a durable invalid header must be a cache miss.
    mov     rdi, r15
    lea     rsi, [rel test_payload]
    mov     edx, 4
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r15
    xor     eax, eax
    mov     ecx, 16
    cld
    rep stosq
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 128
    mov     ecx, 4096
    call    flashkv_pwrite_full
    cmp     rax, 128
    jne     .fail_cleanup
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     ecx, 8192
    call    flashkv_record_load
    cmp     rax, -74
    jne     .fail_cleanup

    ; Crash after phase 2: payload durability without committed header is invalid.
    mov     rdi, r15
    lea     rsi, [rel test_payload]
    mov     edx, 4
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r15
    xor     eax, eax
    mov     ecx, 16
    cld
    rep stosq
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 128
    mov     ecx, 4096
    call    flashkv_pwrite_full
    cmp     rax, 128
    jne     .fail_cleanup
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r12
    lea     rsi, [r15 + 128]
    mov     edx, 3968
    mov     ecx, 4224
    call    flashkv_pwrite_full
    cmp     rax, 3968
    jne     .fail_cleanup
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     ecx, 8192
    call    flashkv_record_load
    cmp     rax, -74
    jne     .fail_cleanup

    ; A torn 64-byte final header must also fail the header CRC.
    mov     rdi, r15
    lea     rsi, [rel test_payload]
    mov     edx, 4
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r15
    xor     eax, eax
    mov     ecx, 16
    cld
    rep stosq
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 128
    mov     ecx, 4096
    call    flashkv_pwrite_full
    cmp     rax, 128
    jne     .fail_cleanup
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r15
    lea     rsi, [rel test_payload]
    mov     edx, 4
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 64
    mov     ecx, 4096
    call    flashkv_pwrite_full
    cmp     rax, 64
    jne     .fail_cleanup
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_cleanup
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, 4096
    mov     ecx, 8192
    call    flashkv_record_load
    cmp     rax, -74
    jne     .fail_cleanup

    ; Close must succeed.
    mov     rdi, r12
    call    flashkv_close
    test    rax, rax
    jnz     .fail_cleanup

    ; A directory opened relative to "/" must be rejected after fstat.
    mov     eax, SYS_openat
    mov     edi, AT_FDCWD
    lea     rsi, [rel root_directory]
    mov     edx, O_RDONLY | O_DIRECTORY
    xor     r10d, r10d
    syscall
    test    rax, rax
    js      .fail_cleanup
    mov     r14, rax
    mov     rdi, r14
    lea     rsi, [rel tmp_basename]
    xor     edx, edx
    xor     ecx, ecx
    call    flashkv_open_regular_at
    cmp     rax, -22                 ; -EINVAL: object is a directory
    jne     .fail_cleanup
    mov     rdi, r14
    call    flashkv_close
    test    rax, rax
    jnz     .fail_cleanup

    ; Parent traversal must be rejected before openat.
    mov     rdi, r13
    lea     rsi, [rel traversal_name]
    xor     edx, edx
    xor     ecx, ecx
    call    flashkv_open_regular_at
    cmp     rax, -22
    jne     .fail_cleanup

    ; A final-component symlink must be rejected by O_NOFOLLOW.
    mov     eax, SYS_symlinkat
    lea     rdi, [rel test_basename]
    mov     rsi, r13
    lea     rdx, [rel symlink_basename]
    syscall
    test    rax, rax
    js      .fail_cleanup
    mov     rdi, r13
    lea     rsi, [rel symlink_basename]
    xor     edx, edx
    xor     ecx, ecx
    call    flashkv_open_regular_at
    cmp     rax, -40                 ; -ELOOP from O_NOFOLLOW
    jne     .fail_cleanup

    ; Remove only the symlink and file created by this test.
    mov     eax, SYS_unlinkat
    mov     edi, r13d
    lea     rsi, [rel symlink_basename]
    xor     edx, edx
    syscall
    test    rax, rax
    js      .fail_cleanup
    mov     eax, SYS_unlinkat
    mov     edi, r13d
    lea     rsi, [rel test_basename]
    xor     edx, edx
    syscall
    test    rax, rax
    js      .fail_cleanup

    mov     rdi, r13
    call    flashkv_close
    test    rax, rax
    jnz     .fail

    xor     edi, edi
    jmp     .exit

.fail_cleanup:
    ; Best-effort cleanup of the fixed CI test basename.
    mov     eax, SYS_unlinkat
    mov     edi, r13d
    lea     rsi, [rel symlink_basename]
    xor     edx, edx
    syscall
    mov     eax, SYS_unlinkat
    mov     edi, r13d
    lea     rsi, [rel test_basename]
    xor     edx, edx
    syscall
.fail:
    mov     edi, 1
.exit:
    mov     eax, 60
    syscall
    ud2

SECTION .text
tmp_directory:  db "/tmp", 0
root_directory: db "/", 0
test_basename:  db "asm-flashkv-ci-20261209.tmp", 0
tmp_basename:   db "tmp", 0
traversal_name: db "../tmp/escape", 0
symlink_basename: db "asm-flashkv-ci-link.tmp", 0
test_payload:   db "KV!!"
record_session: db "FLASHKV-SESSION1"
