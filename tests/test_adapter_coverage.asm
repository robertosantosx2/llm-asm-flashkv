; Focused no-libc positive/negative tests for adapter tensor coverage.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/crc32c.asm"
%include "asm/session_manifest.asm"
%include "asm/adapter_coverage.asm"

%define SYS_exit 60
%define ESTALE 116
%define EBADMSG 74

SECTION .text
_start:
    ; Build canonical manifest: two logical blocks totaling 4000 bytes.
    lea rdi, [rel manifest]
    mov esi, 8192
    lea rdx, [rel metadata]
    lea rcx, [rel entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne .fail

    ; Positive: one tensor, exactly covered by two contiguous ranges.
    call .validate
    test rax, rax
    jnz .fail
    cmp byte [rel bitmap], 3
    jne .fail

    ; Fingerprint mismatch must be a compatibility rejection.
    xor byte [rel expected], 1
    call .validate
    cmp rax, -ESTALE
    jne .fail
    xor byte [rel expected], 1

    ; Adapter contract version mismatch.
    inc dword [rel expected + 32]
    call .validate
    cmp rax, -ESTALE
    jne .fail
    dec dword [rel expected + 32]

    ; Expected KV type mismatch.
    inc dword [rel expected + 36]
    call .validate
    cmp rax, -ESTALE
    jne .fail
    dec dword [rel expected + 36]

    ; Gap and overlap in the second range.
    mov qword [rel ranges + 40 + 16], 3969
    call .validate
    cmp rax, -EBADMSG
    jne .fail
    mov qword [rel ranges + 40 + 16], 3967
    call .validate
    cmp rax, -EBADMSG
    jne .fail
    mov qword [rel ranges + 40 + 16], 3968

    ; Duplicate manifest entry index.
    mov dword [rel ranges + 40], 0
    call .validate
    cmp rax, -EBADMSG
    jne .fail
    mov dword [rel ranges + 40], 1

    ; Logical block ID mismatch.
    mov qword [rel ranges + 40 + 8], 21
    call .validate
    cmp rax, -EBADMSG
    jne .fail
    mov qword [rel ranges + 40 + 8], 20

    ; Tensor extent mismatch and tensor element-type mismatch.
    mov qword [rel tensors + 8], 4001
    call .validate
    cmp rax, -EBADMSG
    jne .fail
    mov qword [rel tensors + 8], 4000
    mov dword [rel tensors + 4], 2
    call .validate
    cmp rax, -ESTALE
    jne .fail
    mov dword [rel tensors + 4], 1

    ; Reserved range bytes must remain zero.
    mov qword [rel ranges + 40 + 32], 1
    call .validate
    cmp rax, -EBADMSG
    jne .fail
    mov qword [rel ranges + 40 + 32], 0

    ; Range byte length must exactly equal manifest valid_bytes.
    mov dword [rel ranges + 40 + 24], 31
    call .validate
    cmp rax, -EBADMSG
    jne .fail
    mov dword [rel ranges + 40 + 24], 32

    ; A second tensor with no complete range coverage must be rejected.
    mov qword [rel tensors + 16], 6
    mov dword [rel tensors + 20], 1
    mov qword [rel tensors + 24], 1
    mov qword [rel tensors + 8], 3999
    mov qword [rel tensors + 24], 1
    mov qword [rel range_count], 2
    mov qword [rel tensor_count], 2
    mov qword [rel ranges + 40 + 4], 5
    mov qword [rel ranges + 40 + 16], 3968
    call .validate
    cmp rax, -EBADMSG
    jne .fail

    xor edi, edi
    jmp .exit
.fail:
    mov edi, 1
.exit:
    mov eax, SYS_exit
    syscall
    ud2

.validate:
    ; Three stack arguments: range_count, bitmap pointer, bitmap byte capacity.
    sub rsp, 32
    mov rax, [rel range_count]
    mov [rsp + 0], rax
    lea rax, [rel bitmap]
    mov [rsp + 8], rax
    mov qword [rsp + 16], 1
    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel expected]
    lea rcx, [rel tensors]
    mov r8, [rel tensor_count]
    lea r9, [rel ranges]
    call flashkv_adapter_coverage_validate
    add rsp, 32
    ret

SECTION .data
align 16
metadata:
    dq 77
    db "FLASHKV-SESSION1"
    times 32 db 0x6d
    dd 3
    dd 1
    dq 4000
entries:
    dq 10, 2
    dd 3968, 0
    dq 20, 7
    dd 32, 0
expected:
    times 32 db 0x6d
    dd 3
    dd 1
    dq 4000
tensors:
    dd 5, 1
    dq 4000
    times 16 db 0
ranges:
    dd 0, 5
    dq 10, 0
    dd 3968, 1
    dq 0
    dd 1, 5
    dq 20, 3968
    dd 32, 1
    dq 0

SECTION .bss
align 16
manifest: resb 8192
bitmap: resb 1

SECTION .data
range_count: dq 2
tensor_count: dq 1
