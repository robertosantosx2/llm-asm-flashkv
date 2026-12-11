; Exhaustive no-libc tests for the v1 coordinator transition validator.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/session_transition.asm"

%define EINVAL 22
%define ESTALE 116
%define SENTINEL 0x5a17c0de

SECTION .text
_start:
    sub     rsp, 16
    lea     r14, [rel expected_matrix]
    mov     r12d, 1                  ; current state

.from_loop:
    mov     r13d, 1                  ; requested next state
.to_loop:
    mov     eax, r12d
    dec     eax
    imul    eax, eax, 11
    mov     edx, r13d
    dec     edx
    add     eax, edx
    movzx   ebx, byte [r14 + rax]

    mov     dword [rsp], SENTINEL
    mov     edi, r12d
    mov     esi, r13d
    mov     edx, 77
    mov     ecx, 77
    lea     r8, [rsp]
    call    flashkv_session_transition

    test    ebx, ebx
    jz      .expect_reject
    test    rax, rax
    jnz     .fail_1
    cmp     dword [rsp], r13d
    jne     .fail_2
    jmp     .next_pair

.expect_reject:
    cmp     rax, -EINVAL
    jne     .fail_3
    cmp     dword [rsp], SENTINEL
    jne     .fail_4

.next_pair:
    inc     r13d
    cmp     r13d, 12
    jbe     .to_loop
    inc     r12d
    cmp     r12d, 12
    jbe     .from_loop

    ; A stale transaction generation must not publish the requested state.
    mov     dword [rsp], SENTINEL
    mov     edi, 1
    mov     esi, 2
    mov     edx, 10
    mov     ecx, 9
    lea     r8, [rsp]
    call    flashkv_session_transition
    cmp     rax, -ESTALE
    jne     .fail_5
    cmp     dword [rsp], SENTINEL
    jne     .fail_6

    ; Generation zero is invalid even when both generation arguments match.
    mov     dword [rsp], SENTINEL
    mov     edi, 1
    mov     esi, 2
    xor     edx, edx
    xor     ecx, ecx
    lea     r8, [rsp]
    call    flashkv_session_transition
    cmp     rax, -EINVAL
    jne     .fail_7
    cmp     dword [rsp], SENTINEL
    jne     .fail_8

    ; Out-of-range states and a null output pointer are rejected.
    mov     edi, 0
    mov     esi, 2
    mov     edx, 1
    mov     ecx, 1
    lea     r8, [rsp]
    call    flashkv_session_transition
    cmp     rax, -EINVAL
    jne     .fail_9
    mov     edi, 1
    mov     esi, 12
    mov     edx, 1
    mov     ecx, 1
    lea     r8, [rsp]
    call    flashkv_session_transition
    cmp     rax, -EINVAL
    jne     .fail_10
    mov     edi, 1
    mov     esi, 2
    mov     edx, 1
    mov     ecx, 1
    xor     r8d, r8d
    call    flashkv_session_transition
    cmp     rax, -EINVAL
    jne     .fail_11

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
.exit:
    add     rsp, 16
    mov     eax, 60
    syscall
    ud2

SECTION .rodata
expected_matrix:
    db 0,1,0,0,0,0,0,0,0,0,0
    db 1,0,1,0,0,0,0,0,1,0,0
    db 1,0,0,1,0,0,0,0,1,0,0
    db 1,0,0,0,1,0,0,0,1,0,0
    db 0,0,0,0,0,1,0,0,1,1,0
    db 0,0,0,0,0,0,1,0,0,0,0
    db 0,0,0,0,0,1,0,1,0,0,0
    db 1,0,0,0,0,1,0,0,0,0,1
    times 33 db 0
