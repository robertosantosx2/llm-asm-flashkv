; End-to-end orchestration contract test with deterministic syscall-free stubs.
BITS 64
DEFAULT REL
GLOBAL _start
GLOBAL flashkv_recovery_scan
GLOBAL flashkv_recovery_load_candidate
GLOBAL flashkv_manifest_verify_records
GLOBAL flashkv_qwen3_recovery_candidate_gate_at
GLOBAL flashkv_qwen3_recovery_verify_tensor_coverage
%include "asm/qwen3_recovery_scan_manager.asm"
%define SYS_exit 60
%define EINVAL 22
%define EIO 5
SECTION .text
_start:
    ; Build the extended 128-byte manager workspace.
    mov qword [rel cfg+0], 4
    mov qword [rel cfg+8], 8
    mov qword [rel cfg+16], 32768
    lea rax, [rel dirbuf]
    mov [rel cfg+24], rax
    mov qword [rel cfg+32], 128
    lea rax, [rel manifest]
    mov [rel cfg+40], rax
    mov qword [rel cfg+48], 512
    lea rax, [rel identity]
    mov [rel cfg+56], rax
    lea rax, [rel record]
    mov [rel cfg+64], rax
    lea rax, [rel bitmap]
    mov [rel cfg+72], rax
    mov qword [rel cfg+80], 1
    lea rax, [rel candidates]
    mov [rel cfg+88], rax
    mov qword [rel cfg+96], 2
    lea rax, [rel countout]
    mov [rel cfg+104], rax
    lea rax, [rel metadata]
    mov [rel cfg+112], rax
    mov qword [rel cfg+120], 224

    ; Both candidates pass every manager gate.
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_recovery_scan_qwen3
    cmp rax, 2
    jne .fail1
    cmp qword [rel countout], 2
    jne .fail2
    cmp qword [rel gate_calls], 2
    jne .fail3
    cmp qword [rel load_calls], 2
    jne .fail4
    cmp qword [rel verify_calls], 2
    jne .fail5
    cmp qword [rel coverage_calls], 2
    jne .fail10

    ; A failure on candidate two invalidates the entire result, not a subset.
    mov qword [rel gate_calls], 0
    mov qword [rel gate_fail_at], 2
    mov qword [rel gate_error], -EIO
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_recovery_scan_qwen3
    cmp rax, -EIO
    jne .fail6
    cmp qword [rel countout], 0
    jne .fail7

    ; Tensor-coverage failure also invalidates the complete candidate set.
    mov qword [rel gate_calls], 0
    mov qword [rel coverage_calls], 0
    mov qword [rel gate_fail_at], 0
    mov qword [rel coverage_fail_at], 2
    mov qword [rel coverage_error], -EBADMSG
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_recovery_scan_qwen3
    cmp rax, -EBADMSG
    jne .fail11
    cmp qword [rel countout], 0
    jne .fail12

    ; An undersized metadata staging buffer is rejected and clears the count.
    mov qword [rel countout], 2
    mov qword [rel coverage_fail_at], 0
    mov qword [rel cfg+120], 223
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_recovery_scan_qwen3
    cmp rax, -EINVAL
    jne .fail8
    cmp qword [rel countout], 0
    jne .fail9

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
    jmp .exit
.fail7: mov edi, 7
    jmp .exit
.fail8: mov edi, 8
    jmp .exit
.fail9: mov edi, 9
    jmp .exit
.fail10: mov edi, 10
    jmp .exit
.fail11: mov edi, 11
    jmp .exit
.fail12: mov edi, 12
    jmp .exit
.exit:
    mov eax, SYS_exit
    syscall
    ud2

; The scanner fixture publishes two canonical 96-byte candidate descriptors.
flashkv_recovery_scan:
    cmp rdi, 3
    jne .scan_bad
    mov rdx, rsi
    mov rdi, [rdx+88]
    lea rsi, [rel candidate1]
    mov ecx, 96
    cld
    rep movsb
    mov rdi, [rdx+88]
    add rdi, 96
    lea rsi, [rel candidate2]
    mov ecx, 96
    rep movsb
    mov rax, [rdx+104]
    mov qword [rax], 2
    mov eax, 2
    ret
.scan_bad:
    mov rax, -EINVAL
    ret

; Reload the selected manifest and bind its header identity to the descriptor.
flashkv_recovery_load_candidate:
    cmp rdi, 3
    jne .load_bad
    cmp edx, 57
    jne .load_bad
    cmp r8, 512
    jb .load_bad
    inc qword [rel load_calls]
    mov rax, [rsi+64]
    mov [rcx+16], rax
    lea rdi, [rcx+24]
    lea rsi, [rsi+72]
    mov ecx, 16
    cld
    rep movsb
    mov eax, 128
    ret
.load_bad:
    mov rax, -EINVAL
    ret

; Validate the stack-passed bitmap pointer/size as well as the fixed ABI args.
flashkv_manifest_verify_records:
    cmp rdi, 4
    jne .verify_bad
    cmp rcx, 8
    jne .verify_bad
    cmp r8, 32768
    jne .verify_bad
    lea rax, [rel record]
    cmp r9, rax
    jne .verify_bad
    lea rax, [rel bitmap]
    cmp [rsp+8], rax
    jne .verify_bad
    cmp qword [rsp+16], 1
    jne .verify_bad
    inc qword [rel verify_calls]
    mov eax, 2
    ret
.verify_bad:
    mov rax, -EINVAL
    ret

; Mandatory Qwen3 metadata candidate gate; fail the selected call on demand.
flashkv_qwen3_recovery_candidate_gate_at:
    cmp rdi, 3
    jne .gate_bad
    lea rax, [rel manifest]
    cmp rdx, rax
    jne .gate_bad
    lea rax, [rel metadata]
    cmp rcx, rax
    jne .gate_bad
    inc qword [rel gate_calls]
    mov rax, [rel gate_fail_at]
    cmp [rel gate_calls], rax
    jne .gate_ok
    mov rax, [rel gate_error]
    ret
.gate_ok:
    xor eax, eax
    ret
.gate_bad:
    mov rax, -EINVAL
    ret

; Verify that the manager passes the reloaded manifest and validated sidecar.
flashkv_qwen3_recovery_verify_tensor_coverage:
    lea rax, [rel manifest]
    cmp rdi, rax
    jne .coverage_bad
    cmp rsi, 128
    jne .coverage_bad
    lea rax, [rel metadata]
    cmp rdx, rax
    jne .coverage_bad
    inc qword [rel coverage_calls]
    mov rax, [rel coverage_fail_at]
    cmp [rel coverage_calls], rax
    jne .coverage_ok
    mov rax, [rel coverage_error]
    ret
.coverage_ok:
    xor eax, eax
    ret
.coverage_bad:
    mov rax, -EINVAL
    ret

SECTION .data
align 16
cfg: times 16 dq 0
countout: dq 0
gate_calls: dq 0
load_calls: dq 0
verify_calls: dq 0
coverage_calls: dq 0
coverage_fail_at: dq 0
coverage_error: dq 0
gate_fail_at: dq 0
gate_error: dq 0
dirbuf: times 128 db 0
manifest: times 512 db 0
identity: times 24 db 0
record: times 4096 db 0
bitmap: db 0
metadata: times 224 db 0
candidates: times 192 db 0
candidate1: db "s-000102030405060708090a0b0c0d0e0f-g-0000000000000009.mf1",0
times 64-($-candidate1) db 0
dq 9
db 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
times 8 db 0
candidate2: db "s-000102030405060708090a0b0c0d0e0f-g-000000000000000a.mf1",0
times 64-($-candidate2) db 0
dq 10
db 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
times 8 db 0
