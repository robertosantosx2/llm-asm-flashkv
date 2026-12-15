; Unit test for the recovery metadata identity gate.
BITS 64
DEFAULT REL
GLOBAL _start
GLOBAL flashkv_qwen3_metadata_load_at
%include "asm/qwen3_recovery_metadata.asm"
%define SYS_exit 60
%define ESTALE 116
SECTION .text
_start:
    ; Construct matching manifest/metadata identity.
    mov qword [rel manifest+16], 9
    mov qword [rel metadata+40], 9
    mov byte [rel manifest+24], 0x11
    mov byte [rel metadata+24], 0x11
    mov byte [rel manifest+39], 0x22
    mov byte [rel metadata+39], 0x22
    mov byte [rel manifest+40], 0x33
    mov byte [rel metadata+48], 0x33
    mov byte [rel manifest+71], 0x44
    mov byte [rel metadata+79], 0x44

    mov rdi, 3
    lea rsi, [rel sidecar_name]
    lea rdx, [rel manifest]
    lea rcx, [rel metadata]
    call flashkv_recovery_verify_qwen3_metadata_at
    test rax, rax
    jnz .fail1

    ; Generation mismatch is a hard stale error.
    mov qword [rel metadata+40], 10
    mov rdi, 3
    lea rsi, [rel sidecar_name]
    lea rdx, [rel manifest]
    lea rcx, [rel metadata]
    call flashkv_recovery_verify_qwen3_metadata_at
    cmp rax, -ESTALE
    jne .fail2

    ; Session ID mismatch is a hard stale error.
    mov qword [rel metadata+40], 9
    mov byte [rel metadata+24], 0x12
    mov rdi, 3
    lea rsi, [rel sidecar_name]
    lea rdx, [rel manifest]
    lea rcx, [rel metadata]
    call flashkv_recovery_verify_qwen3_metadata_at
    cmp rax, -ESTALE
    jne .fail3

    ; Model/layout fingerprint mismatch is a hard stale error.
    mov byte [rel metadata+24], 0x11
    mov byte [rel metadata+48], 0x34
    mov rdi, 3
    lea rsi, [rel sidecar_name]
    lea rdx, [rel manifest]
    lea rcx, [rel metadata]
    call flashkv_recovery_verify_qwen3_metadata_at
    cmp rax, -ESTALE
    jne .fail4
    xor edi, edi
    jmp .exit
.fail1: mov edi, 1
    jmp .exit
.fail2: mov edi, 2
    jmp .exit
.fail3: mov edi, 3
    jmp .exit
.fail4: mov edi, 4
.exit:
    mov eax, SYS_exit
    syscall
    ud2

; The sidecar I/O layer is covered end-to-end by test_qwen3_metadata_sidecar.
; This stub isolates the identity-binding logic in this test.
flashkv_qwen3_metadata_load_at:
    cmp rdi, 3
    jne .load_bad
    test rsi, rsi
    jz .load_bad
    test rdx, rdx
    jz .load_bad
    cmp rcx, 224
    jb .load_bad
    mov eax, 224
    ret
.load_bad:
    mov rax, -22
    ret

SECTION .rodata
sidecar_name: db "q3m-test-session-gen9.meta",0
SECTION .data
align 16
manifest: times 128 db 0
metadata: times 224 db 0
