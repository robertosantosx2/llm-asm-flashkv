; Tests canonical sidecar derivation and candidate/manifest identity binding.
BITS 64
DEFAULT REL
GLOBAL _start
GLOBAL flashkv_recovery_parse_name
GLOBAL flashkv_recovery_verify_qwen3_metadata_at
%include "asm/qwen3_recovery_candidate_gate.asm"
%define SYS_exit 60
%define ESTALE 116
%define EIO 5
SECTION .text
_start:
    ; Candidate descriptor and manifest share session 00..0f, generation 9.
    mov qword [rel manifest+16], 9
    mov qword [rel manifest+24], 0x0706050403020100
    mov qword [rel manifest+32], 0x0f0e0d0c0b0a0908
    lea rdi, [rel candidate]
    mov dword [rdi], 0x2d303173 ; "s10-" placeholder
    ; Parser stub verifies the descriptor name pointer and supplies identity.
    mov rdi, 3
    lea rsi, [rel candidate]
    lea rdx, [rel manifest]
    lea rcx, [rel metadata]
    call flashkv_qwen3_recovery_candidate_gate_at
    test rax, rax
    jnz .fail1
    lea rsi, [rel observed_name]
    lea rdi, [rel expected_name]
    mov ecx, 61
    repe cmpsb
    jne .fail2

    ; A descriptor/manifest generation mismatch must fail before sidecar I/O.
    mov qword [rel candidate+64], 10
    mov rdi, 3
    lea rsi, [rel candidate]
    lea rdx, [rel manifest]
    lea rcx, [rel metadata]
    call flashkv_qwen3_recovery_candidate_gate_at
    cmp rax, -ESTALE
    jne .fail4

    ; Sidecar I/O errors must propagate unchanged.
    mov qword [rel candidate+64], 9
    mov qword [rel gate_result], -EIO
    mov rdi, 3
    lea rsi, [rel candidate]
    lea rdx, [rel manifest]
    lea rcx, [rel metadata]
    call flashkv_qwen3_recovery_candidate_gate_at
    cmp rax, -EIO
    jne .fail5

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
.exit:
    mov eax, SYS_exit
    syscall
    ud2

; Isolate the already independently-tested canonical manifest parser.
; It returns generation=9 and session bytes 00..0f for the fixture.
flashkv_recovery_parse_name:
    lea rax, [rel candidate]
    cmp rdi, rax
    jne .parse_bad
    cmp rsi, 57
    jne .parse_bad
    mov qword [rdx], 9
    xor ecx, ecx
.parse_session:
    mov [rdx+8+rcx], cl
    inc ecx
    cmp ecx, 16
    jb .parse_session
    xor eax, eax
    ret
.parse_bad:
    mov rax, -22
    ret

; Capture the derived basename and return a controllable status.
flashkv_recovery_verify_qwen3_metadata_at:
    cmp rdi, 3
    jne .gate_bad
    mov rdi, observed_name
    mov ecx, 61
    rep movsb
    mov rax, [rel gate_result]
    ret
.gate_bad:
    mov rax, -22
    ret

SECTION .data
align 16
candidate: db "s-000102030405060708090a0b0c0d0e0f-g-0000000000000009.mf1",0
times 64-($-candidate) db 0
dq 9
dq 0x0706050403020100, 0x0f0e0d0c0b0a0908
manifest: times 128 db 0
metadata: times 224 db 0
observed_name: times 64 db 0
expected_name: db "q3m-000102030405060708090a0b0c0d0e0f-g-0000000000000009.meta",0
gate_result: dq 0
