; No-libc tests for the bounded logical-block hash index.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/block_index.asm"

%define EINVAL 22
%define ENOSPC 28
%define ENOENT 2
%define EEXIST 17

SECTION .text
_start:
    ; Reserve an aligned 64-byte table for two entries.
    sub     rsp, 64
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 64
    call    flashkv_index_init
    test    rax, rax
    jnz     .fail_1

    ; Insert and look up a logical block with its slot and generation.
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 0x11223344
    mov     ecx, 5
    mov     r8d, 7
    call    flashkv_index_insert
    test    rax, rax
    jnz     .fail_2
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 0x11223344
    call    flashkv_index_lookup
    cmp     rax, 5
    jne     .fail_3
    cmp     rdx, 7
    jne     .fail_4

    ; Repeating the same mapping is idempotent; conflicting mapping is rejected.
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 0x11223344
    mov     ecx, 5
    mov     r8d, 7
    call    flashkv_index_insert
    test    rax, rax
    jnz     .fail_5
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 0x11223344
    mov     ecx, 6
    mov     r8d, 7
    call    flashkv_index_insert
    cmp     rax, -EEXIST
    jne     .fail_6

    ; Insert a second key and verify the fixed table reports exhaustion.
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 0x55667788
    mov     ecx, 9
    mov     r8d, 8
    call    flashkv_index_insert
    test    rax, rax
    jnz     .fail_7
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 0x99aabbcc
    mov     ecx, 10
    mov     r8d, 9
    call    flashkv_index_insert
    cmp     rax, -ENOSPC
    jne     .fail_8

    ; Missing key and malformed table geometries are rejected.
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 0xdeadbeef
    call    flashkv_index_lookup
    cmp     rax, -ENOENT
    jne     .fail_9
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 96
    call    flashkv_index_init
    cmp     rax, -EINVAL
    jne     .fail_10
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 32
    call    flashkv_index_init
    cmp     rax, -EINVAL
    jne     .fail_11

    xor     edi, edi
    jmp     .exit
.fail_1: mov edi, 1
    jmp     .exit
.fail_2: mov edi, 2
    jmp     .exit
.fail_3: mov edi, 3
    jmp     .exit
.fail_4: mov edi, 4
    jmp     .exit
.fail_5: mov edi, 5
    jmp     .exit
.fail_6: mov edi, 6
    jmp     .exit
.fail_7: mov edi, 7
    jmp     .exit
.fail_8: mov edi, 8
    jmp     .exit
.fail_9: mov edi, 9
    jmp     .exit
.fail_10: mov edi, 10
    jmp     .exit
.fail_11: mov edi, 11
    jmp     .exit
    mov     edi, 1
.exit:
    mov     eax, 60
    syscall
    ud2
