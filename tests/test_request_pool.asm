; No-libc tests for bounded generation-safe FlashKV request descriptors.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/request_pool.asm"

%define EINVAL 22
%define ENOSPC 28
%define EAGAIN 11
%define ESTALE 116
%define EOVERFLOW 75
%define EIO 5

SECTION .text
_start:
    ; Two descriptors occupy 128 aligned bytes on the stack.
    sub     rsp, 128
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 128
    call    flashkv_request_pool_init
    test    rax, rax
    jnz     .fail_1

    ; Reserve and publish a write request.
    lea     rdi, [rsp]
    mov     esi, 2
    call    flashkv_request_reserve
    test    rax, rax
    jnz     .fail_2
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 4096
    lea     rcx, [rel request_payload]
    mov     r8d, 4
    mov     r9d, 7
    call    flashkv_request_publish
    test    rax, rax
    jnz     .fail_3

    ; A queued request has no result until claimed and completed.
    lea     rdi, [rsp]
    mov     esi, 7
    call    flashkv_request_result
    cmp     rax, -EAGAIN
    jne     .fail_4
    lea     rdi, [rsp]
    call    flashkv_request_claim
    test    rax, rax
    jnz     .fail_5
    lea     rdi, [rsp]
    call    flashkv_request_claim
    cmp     rax, -EAGAIN
    jne     .fail_6

    ; A stale completion cannot complete a newer generation.
    lea     rdi, [rsp]
    mov     esi, 8
    mov     edx, 4
    call    flashkv_request_finish
    cmp     rax, -ESTALE
    jne     .fail_7
    lea     rdi, [rsp]
    mov     esi, 7
    mov     edx, 4
    call    flashkv_request_finish
    test    rax, rax
    jnz     .fail_8
    lea     rdi, [rsp]
    mov     esi, 7
    call    flashkv_request_result
    cmp     rax, 4
    jne     .fail_9

    ; Completed descriptors can be recycled exactly once.
    lea     rdi, [rsp]
    call    flashkv_request_recycle
    test    rax, rax
    jnz     .fail_10
    lea     rdi, [rsp]
    call    flashkv_request_recycle
    cmp     rax, -EAGAIN
    jne     .fail_11

    ; A failed I/O result is retained in ERROR state and can also be recycled.
    lea     rdi, [rsp]
    mov     esi, 2
    call    flashkv_request_reserve
    test    rax, rax
    jnz     .fail_12
    lea     rdi, [rsp]
    mov     esi, 1
    xor     edx, edx
    lea     rcx, [rel request_payload]
    mov     r8d, 4
    mov     r9d, 8
    call    flashkv_request_publish
    test    rax, rax
    jnz     .fail_13
    lea     rdi, [rsp]
    call    flashkv_request_claim
    test    rax, rax
    jnz     .fail_14
    lea     rdi, [rsp]
    mov     esi, 8
    mov     rdx, -EIO
    call    flashkv_request_finish
    test    rax, rax
    jnz     .fail_15
    lea     rdi, [rsp]
    mov     esi, 8
    call    flashkv_request_result
    cmp     rax, -EIO
    jne     .fail_16
    lea     rdi, [rsp]
    call    flashkv_request_recycle
    test    rax, rax
    jnz     .fail_17

    ; Fill both descriptors and reject a third reservation.
    lea     rdi, [rsp]
    mov     esi, 2
    call    flashkv_request_reserve
    test    rax, rax
    jnz     .fail_18
    lea     rdi, [rsp]
    mov     esi, 2
    call    flashkv_request_reserve
    cmp     rax, 1
    jne     .fail_19
    lea     rdi, [rsp]
    mov     esi, 2
    call    flashkv_request_reserve
    cmp     rax, -ENOSPC
    jne     .fail_20

    ; Invalid operation, offset overflow, and undersized pool are rejected.
    lea     rdi, [rsp]
    mov     esi, 3
    mov     edx, 0
    lea     rcx, [rel request_payload]
    mov     r8d, 4
    mov     r9d, 1
    call    flashkv_request_publish
    cmp     rax, -EINVAL
    jne     .fail_21
    lea     rdi, [rsp]
    mov     esi, 2
    mov     rdx, 0x7ffffffffffffffc
    lea     rcx, [rel request_payload]
    mov     r8d, 8
    mov     r9d, 1
    call    flashkv_request_publish
    cmp     rax, -EOVERFLOW
    jne     .fail_22
    ; A failed publication must release its RESERVED descriptor explicitly.
    lea     rdi, [rsp]
    call    flashkv_request_cancel_reserved
    test    rax, rax
    jnz     .fail_24
    lea     rdi, [rsp]
    call    flashkv_request_cancel_reserved
    cmp     rax, -EAGAIN
    jne     .fail_25
    lea     rdi, [rsp]
    mov     esi, 2
    call    flashkv_request_reserve
    test    rax, rax
    jnz     .fail_26
    lea     rdi, [rsp]
    mov     esi, 2
    mov     edx, 64
    call    flashkv_request_pool_init
    cmp     rax, -EINVAL
    jne     .fail_23

    xor     edi, edi
    jmp     .exit

.fail_1: mov edi, 1
    jmp .exit
.fail_2: mov edi, 2
    jmp .exit
.fail_3: mov edi, 3
    jmp .exit
.fail_4: mov edi, 4
    jmp .exit
.fail_5: mov edi, 5
    jmp .exit
.fail_6: mov edi, 6
    jmp .exit
.fail_7: mov edi, 7
    jmp .exit
.fail_8: mov edi, 8
    jmp .exit
.fail_9: mov edi, 9
    jmp .exit
.fail_10: mov edi, 10
    jmp .exit
.fail_11: mov edi, 11
    jmp .exit
.fail_12: mov edi, 12
    jmp .exit
.fail_13: mov edi, 13
    jmp .exit
.fail_14: mov edi, 14
    jmp .exit
.fail_15: mov edi, 15
    jmp .exit
.fail_16: mov edi, 16
    jmp .exit
.fail_17: mov edi, 17
    jmp .exit
.fail_18: mov edi, 18
    jmp .exit
.fail_19: mov edi, 19
    jmp .exit
.fail_20: mov edi, 20
    jmp .exit
.fail_21: mov edi, 21
    jmp .exit
.fail_22: mov edi, 22
    jmp .exit
.fail_23: mov edi, 23
    jmp .exit
.fail_24: mov edi, 24
    jmp .exit
.fail_25: mov edi, 25
    jmp .exit
.fail_26: mov edi, 26
    jmp .exit
.exit:
    mov     eax, 60
    syscall
    ud2

request_payload: db "KV!!"
