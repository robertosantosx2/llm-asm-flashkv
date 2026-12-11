; Integration tests for durable append-only physical slot reservation.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/allocation_slots.asm"

%define AT_FDCWD       -100
%define O_RDONLY       0
%define O_RDWR         2
%define O_CREAT        0x40
%define O_EXCL         0x80
%define SYS_openat     257
%define SYS_unlinkat   263

SECTION .text
_start:
    sub     rsp, 224
    ; Open /tmp as the trusted directory and remove a stale test artifact.
    mov     eax, SYS_openat
    mov     edi, AT_FDCWD
    lea     rsi, [rel tmp_directory]
    xor     edx, edx
    xor     r10d, r10d
    syscall
    test    rax, rax
    js      .fail
    mov     r12, rax
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    lea     rsi, [rel test_name]
    xor     edx, edx
    syscall

    mov     rdi, r12
    lea     rsi, [rel test_name]
    mov     edx, O_RDWR | O_CREAT | O_EXCL
    mov     ecx, 384
    call    flashkv_open_regular_at
    test    rax, rax
    js      .fail_dir
    mov     r13, rax

    ; Create a 5-byte tail. Reservation must skip it and begin at slot 1.
    mov     rdi, r13
    lea     rsi, [rel tail_bytes]
    mov     edx, 5
    xor     ecx, ecx
    call    flashkv_pwrite_full
    cmp     rax, 5
    jne     .fail_file
    mov     rdi, r13
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail_file

    mov     qword [rsp], -1
    mov     qword [rsp + 8], -1
    mov     rdi, r13
    mov     esi, 2
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [rsp]
    lea     r9, [rsp + 8]
    call    flashkv_allocator_reserve_slots
    test    rax, rax
    jnz     .fail_file
    cmp     qword [rsp], 1
    jne     .fail_file
    cmp     qword [rsp + 8], 2
    jne     .fail_file

    ; Durable extent must now be exactly three 4KiB slots (12288 bytes).
    mov     eax, 5                   ; fstat
    mov     edi, r13d
    lea     rsi, [rsp + 16]
    syscall
    test    rax, rax
    js      .fail_file
    cmp     qword [rsp + 16 + 48], 12288
    jne     .fail_file

    ; Next reservation starts at slot 3; old slots are never reused.
    mov     rdi, r13
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [rsp]
    lea     r9, [rsp + 8]
    call    flashkv_allocator_reserve_slots
    test    rax, rax
    jnz     .fail_file
    cmp     qword [rsp], 3
    jne     .fail_file

    ; Reserve the fifth slot exactly at the configured slot/file limit.
    mov     rdi, r13
    mov     esi, 1
    mov     edx, 5
    mov     ecx, 20480
    lea     r8, [rsp]
    lea     r9, [rsp + 8]
    call    flashkv_allocator_reserve_slots
    test    rax, rax
    jnz     .fail_file
    cmp     qword [rsp], 4
    jne     .fail_file

    ; The next request exceeds both configured bounds and must not publish outputs.
    mov     rax, 0x1122334455667788
    mov     [rsp], rax
    mov     rax, 0x8877665544332211
    mov     [rsp + 8], rax
    mov     rdi, r13
    mov     esi, 1
    mov     edx, 5
    mov     ecx, 20480
    lea     r8, [rsp]
    lea     r9, [rsp + 8]
    call    flashkv_allocator_reserve_slots
    cmp     rax, -22
    jne     .fail_file
    mov     rax, 0x1122334455667788
    cmp     [rsp], rax
    jne     .fail_file
    mov     rax, 0x8877665544332211
    cmp     [rsp + 8], rax
    jne     .fail_file

    ; Zero count, negative fd, and null output pointers fail before syscalls.
    mov     rdi, r13
    xor     esi, esi
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [rsp]
    lea     r9, [rsp + 8]
    call    flashkv_allocator_reserve_slots
    cmp     rax, -22
    jne     .fail_file
    mov     rdi, -1
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [rsp]
    lea     r9, [rsp + 8]
    call    flashkv_allocator_reserve_slots
    cmp     rax, -22
    jne     .fail_file

    mov     rdi, r13
    call    flashkv_close
    test    rax, rax
    js      .fail_dir
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    lea     rsi, [rel test_name]
    xor     edx, edx
    syscall
    mov     rdi, r12
    call    flashkv_close
    test    rax, rax
    js      .fail
    xor     edi, edi
    jmp     .exit
.fail_file:
    mov     rdi, r13
    call    flashkv_close
.fail_dir:
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    lea     rsi, [rel test_name]
    xor     edx, edx
    syscall
    mov     rdi, r12
    call    flashkv_close
.fail:
    mov     edi, 1
.exit:
    mov     eax, 60
    syscall

SECTION .rodata
tmp_directory: db "/tmp", 0
test_name:     db "flashkv-allocation-slots-test.tmp", 0
tail_bytes:    db "TAIL!"
