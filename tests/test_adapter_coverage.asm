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
    lea rdi, [abs manifest]
    mov esi, 8192
    lea rdx, [abs metadata]
    lea rcx, [abs entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne .fail1

    ; Positive: one tensor, exactly covered by two contiguous ranges.
    call .validate
    test rax, rax
    jnz .fail2
    cmp byte [abs bitmap], 3
    jne .fail3

    ; Fingerprint mismatch must be a compatibility rejection.
    xor byte [abs expected], 1
    call .validate
    cmp rax, -ESTALE
    jne .fail4
    xor byte [abs expected], 1

    ; Adapter contract version mismatch.
    inc dword [abs expected + 32]
    call .validate
    cmp rax, -ESTALE
    jne .fail5
    dec dword [abs expected + 32]

    ; Expected KV type mismatch.
    inc dword [abs expected + 36]
    call .validate
    cmp rax, -ESTALE
    jne .fail6
    dec dword [abs expected + 36]

    ; Gap and overlap in the second range.
    mov qword [abs ranges + 40 + 16], 3969
    call .validate
    cmp rax, -EBADMSG
    jne .fail7
    mov qword [abs ranges + 40 + 16], 3967
    call .validate
    cmp rax, -EBADMSG
    jne .fail8
    mov qword [abs ranges + 40 + 16], 3968

    ; Duplicate manifest entry index.
    mov dword [abs ranges + 40], 0
    call .validate
    cmp rax, -EBADMSG
    jne .fail9
    mov dword [abs ranges + 40], 1

    ; Logical block ID mismatch.
    mov qword [abs ranges + 40 + 8], 21
    call .validate
    cmp rax, -EBADMSG
    jne .fail10
    mov qword [abs ranges + 40 + 8], 20

    ; Tensor extent mismatch and tensor element-type mismatch.
    mov qword [abs tensors + 8], 4001
    call .validate
    cmp rax, -EBADMSG
    jne .fail11
    mov qword [abs tensors + 8], 4000
    mov dword [abs tensors + 4], 2
    call .validate
    cmp rax, -ESTALE
    jne .fail12
    mov dword [abs tensors + 4], 1

    ; Reserved range bytes must remain zero.
    mov qword [abs ranges + 40 + 32], 1
    call .validate
    cmp rax, -EBADMSG
    jne .fail13
    mov qword [abs ranges + 40 + 32], 0

    ; Range byte length must exactly equal manifest valid_bytes.
    mov dword [abs ranges + 40 + 24], 31
    call .validate
    cmp rax, -EBADMSG
    jne .fail14
    mov dword [abs ranges + 40 + 24], 32

    ; A second tensor with no complete range coverage must be rejected.
    mov qword [abs tensors + 16], 6
    mov dword [abs tensors + 20], 1
    mov qword [abs tensors + 24], 1
    mov qword [abs tensors + 8], 3999
    mov qword [abs tensors + 24], 1
    mov qword [abs range_count], 2
    mov qword [abs tensor_count], 2
    mov qword [abs ranges + 40 + 16], 3968
    call .validate
    cmp rax, -EBADMSG
    jne .fail15

    xor edi, edi
    jmp .exit
.fail:
    mov edi, 1
.exit:
    mov eax, SYS_exit
    syscall
    ud2

.fail1:
    mov edi, 1
    jmp .exit

.fail2:
    mov edi, 2
    jmp .exit

.fail3:
    mov edi, 3
    jmp .exit

.fail4:
    mov edi, 4
    jmp .exit

.fail5:
    mov edi, 5
    jmp .exit

.fail6:
    mov edi, 6
    jmp .exit

.fail7:
    mov edi, 7
    jmp .exit

.fail8:
    mov edi, 8
    jmp .exit

.fail9:
    mov edi, 9
    jmp .exit

.fail10:
    mov edi, 10
    jmp .exit

.fail11:
    mov edi, 11
    jmp .exit

.fail12:
    mov edi, eax
    jmp .exit

.fail13:
    mov edi, 13
    jmp .exit

.fail14:
    mov edi, 14
    jmp .exit

.fail15:
    mov edi, 15
    jmp .exit

.validate:
    ; Three stack arguments: range_count, bitmap pointer, bitmap byte capacity.
    sub rsp, 40
    mov rax, [abs range_count]
    mov [rsp + 0], rax
    lea rax, [abs bitmap]
    mov [rsp + 8], rax
    mov qword [rsp + 16], 1
    lea rdi, [abs manifest]
    mov esi, 176
    lea rdx, [abs expected]
    lea rcx, [abs tensors]
    mov r8, [abs tensor_count]
    lea r9, [abs ranges]
    call flashkv_adapter_coverage_validate
    add rsp, 40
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
