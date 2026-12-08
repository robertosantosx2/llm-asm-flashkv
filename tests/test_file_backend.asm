; No-libc integration tests for the managed regular-file syscall boundary.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/file_backend.asm"
%include "asm/file_io.asm"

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
