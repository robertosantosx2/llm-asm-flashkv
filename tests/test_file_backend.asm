; No-libc integration tests for the managed regular-file syscall boundary.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/file_backend.asm"

%define AT_FDCWD       -100
%define O_RDWR         2
%define O_CREAT        0x40
%define O_EXCL         0x80
%define SYS_unlinkat   263

SECTION .text
_start:
    ; Create a uniquely named regular file without following symlinks.
    mov     edi, AT_FDCWD
    lea     rsi, [rel test_path]
    mov     edx, O_RDWR | O_CREAT | O_EXCL
    mov     ecx, 0o600
    call    flashkv_open_regular_at
    test    rax, rax
    js      .fail
    mov     r12, rax

    ; Close must succeed.
    mov     rdi, r12
    call    flashkv_close
    test    rax, rax
    jnz     .fail_cleanup

    ; A directory must never be accepted as a managed data file.
    mov     edi, AT_FDCWD
    lea     rsi, [rel directory_path]
    xor     edx, edx                 ; O_RDONLY
    xor     ecx, ecx
    call    flashkv_open_regular_at
    cmp     rax, -22                 ; -EINVAL after fstat identifies directory
    jne     .fail_cleanup

    ; Remove only the test file we created.
    mov     eax, SYS_unlinkat
    mov     edi, AT_FDCWD
    lea     rsi, [rel test_path]
    xor     edx, edx
    syscall
    test    rax, rax
    js      .fail

    xor     edi, edi
    jmp     .exit

.fail_cleanup:
    ; Best-effort cleanup after an assertion failure.
    mov     eax, SYS_unlinkat
    mov     edi, AT_FDCWD
    lea     rsi, [rel test_path]
    xor     edx, edx
    syscall
.fail:
    mov     edi, 1
.exit:
    mov     eax, 60
    syscall
    ud2

SECTION .rodata
test_path:      db "/tmp/asm-flashkv-ci-20261209.tmp", 0
directory_path: db "/tmp", 0
