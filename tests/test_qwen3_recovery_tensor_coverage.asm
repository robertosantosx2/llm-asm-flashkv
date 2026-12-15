; Tests geometry-derived byte counts and exact contiguous Qwen3 stream coverage.
BITS 64
DEFAULT REL
GLOBAL _start
GLOBAL flashkv_manifest_validate
%include "asm/qwen3_recovery_tensor_coverage.asm"
%define SYS_exit 60
%define EBADMSG 74
%define ESTALE 116
%define EIO 5
SECTION .text
_start:
    ; One layer/head/dimension, 497 valid positions => 3976 bytes (K then V).
    mov dword [rel metadata+144], 1
    mov dword [rel metadata+148], 1
    mov dword [rel metadata+152], 1
    mov dword [rel metadata+156], 1
    mov dword [rel metadata+160], 1
    mov dword [rel metadata+164], 1
    mov dword [rel metadata+168], 1
    mov dword [rel metadata+172], 512
    mov dword [rel metadata+176], 497

    mov dword [rel manifest+72], 1
    mov dword [rel manifest+76], 1
    mov qword [rel manifest+80], 3976
    mov dword [rel manifest+96], 2
    mov qword [rel manifest+128], 700
    mov qword [rel manifest+136], 0
    mov dword [rel manifest+144], 3968
    mov qword [rel manifest+152], 701
    mov qword [rel manifest+160], 1
    mov dword [rel manifest+168], 8

    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel metadata]
    call flashkv_qwen3_recovery_verify_tensor_coverage
    test rax, rax
    jnz .fail1

    ; A logical-ID gap is rejected even though manifest ordering is increasing.
    mov qword [rel manifest+152], 702
    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel metadata]
    call flashkv_qwen3_recovery_verify_tensor_coverage
    cmp rax, -EBADMSG
    jne .fail2
    mov qword [rel manifest+152], 701

    ; A short non-final/tail length mismatch is rejected.
    mov dword [rel manifest+168], 7
    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel metadata]
    call flashkv_qwen3_recovery_verify_tensor_coverage
    cmp rax, -EBADMSG
    jne .fail3
    mov dword [rel manifest+168], 8

    ; Geometry must derive the exact manifest total byte count.
    mov dword [rel metadata+168], 2
    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel metadata]
    call flashkv_qwen3_recovery_verify_tensor_coverage
    cmp rax, -EBADMSG
    jne .fail4
    mov dword [rel metadata+168], 1

    ; Unsupported layout is a compatibility mismatch, not a coverage miss.
    mov dword [rel metadata+148], 2
    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel metadata]
    call flashkv_qwen3_recovery_verify_tensor_coverage
    cmp rax, -ESTALE
    jne .fail5
    mov dword [rel metadata+148], 1

    ; Underlying manifest codec errors propagate unchanged.
    mov qword [rel validator_result], -EIO
    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel metadata]
    call flashkv_qwen3_recovery_verify_tensor_coverage
    cmp rax, -EIO
    jne .fail6

    xor edi, edi
    jmp .exit
.fail1: mov edi, 1
    jmp .exit
.fail2: mov edi, 2
    jmp .exit
.fail3: mov edi, 3
    jmp .exit
.fail4: mov edi, 4
    jmp .exit
.fail5: mov edi, 5
    jmp .exit
.fail6: mov edi, 6
.exit:
    mov eax, SYS_exit
    syscall
    ud2

flashkv_manifest_validate:
    mov rax, [rel validator_result]
    ret

SECTION .data
align 16
manifest: times 176 db 0
metadata: times 224 db 0
validator_result: dq 0
