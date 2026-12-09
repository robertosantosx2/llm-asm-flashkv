; No-libc tests for the bounded atomic FlashKV slot bitmap.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/slotmap.asm"

%define EINVAL 22
%define ENOSPC 28
%define EALREADY 114

SECTION .text
_start:
    ; Reserve 16 writable stack bytes for a one-word map.
    sub     rsp, 16
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 8
    call    flashkv_slotmap_init
    test    rax, rax
    jnz     .fail

    ; Allocations return the lowest free slot in deterministic order.
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    cmp     rax, 1
    jne     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    cmp     rax, 2
    jne     .fail

    ; A full map reports ENOSPC.
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    cmp     rax, -ENOSPC
    jne     .fail

    ; Release slot 1, then verify it can be allocated again.
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 1
    call    flashkv_slot_release
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    cmp     rax, 1
    jne     .fail

    ; A second release of the same slot is rejected.
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 1
    call    flashkv_slot_release
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 1
    call    flashkv_slot_release
    cmp     rax, -EALREADY
    jne     .fail

    ; Out-of-range slots and undersized maps are rejected.
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 3
    call    flashkv_slot_release
    cmp     rax, -EINVAL
    jne     .fail
    lea     rdi, [rsp]
    mov     esi, 65
    mov     edx, 8
    call    flashkv_slotmap_init
    cmp     rax, -EINVAL
    jne     .fail
    lea     rdi, [rsp + 1]
    mov     esi, 1
    mov     edx, 8
    call    flashkv_slotmap_init
    cmp     rax, -EINVAL
    jne     .fail

    ; Recovery can mark persisted slots before normal allocations resume.
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 8
    call    flashkv_slotmap_init
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 2
    call    flashkv_slot_mark_used
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 2
    call    flashkv_slot_mark_used
    cmp     rax, -EALREADY
    jne     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    cmp     rax, 1
    jne     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    cmp     rax, -ENOSPC
    jne     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 2
    call    flashkv_slot_release
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 3
    call    flashkv_slot_alloc
    cmp     rax, 2
    jne     .fail

    ; Cross the 64-bit bitmap-word boundary without allocating slot 64 early.
    lea     rdi, [rsp]
    mov     esi, 65
    mov     edx, 16
    call    flashkv_slotmap_init
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 65
    mov     edx, 64
    call    flashkv_slot_mark_used
    test    rax, rax
    jnz     .fail
    xor     r12d, r12d
.slot64_loop:
    lea     rdi, [rsp]
    mov     esi, 65
    call    flashkv_slot_alloc
    cmp     rax, r12
    jne     .fail
    inc     r12
    cmp     r12, 64
    jb      .slot64_loop
    lea     rdi, [rsp]
    mov     esi, 65
    call    flashkv_slot_alloc
    cmp     rax, -ENOSPC
    jne     .fail
    lea     rdi, [rsp]
    mov     esi, 65
    mov     edx, 64
    call    flashkv_slot_release
    test    rax, rax
    jnz     .fail
    lea     rdi, [rsp]
    mov     esi, 65
    call    flashkv_slot_alloc
    cmp     rax, 64
    jne     .fail

    xor     edi, edi
    jmp     .exit
.fail:
    mov     edi, 1
.exit:
    mov     eax, 60
    syscall
    ud2
