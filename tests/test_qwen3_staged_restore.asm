; Tests private Qwen3 stream reconstruction and failure publication semantics.
BITS 64
DEFAULT REL
GLOBAL _start
GLOBAL flashkv_manifest_validate
GLOBAL flashkv_manifest_verify_records
GLOBAL flashkv_qwen3_recovery_verify_tensor_coverage
GLOBAL flashkv_record_load
GLOBAL flashkv_record_matches
%include "asm/qwen3_staged_restore.asm"
%define SYS_exit 60
%define ENOSPC 28
%define EIO 5
%define ESTALE 116
SECTION .text
_start:
    ; Restore config: data fd, slots, extent, manifest, metadata, scratch,
    ; bitmap, private staging and output-length pointer.
    mov qword [rel cfg+0], 4
    mov qword [rel cfg+8], 8
    mov qword [rel cfg+16], 32768
    lea rax, [rel manifest]
    mov [rel cfg+24], rax
    mov qword [rel cfg+32], 176
    lea rax, [rel metadata]
    mov [rel cfg+40], rax
    lea rax, [rel scratch]
    mov [rel cfg+48], rax
    lea rax, [rel bitmap]
    mov [rel cfg+56], rax
    mov qword [rel cfg+64], 1
    lea rax, [rel staging]
    mov [rel cfg+72], rax
    mov qword [rel cfg+80], 3976
    lea rax, [rel out_bytes]
    mov [rel cfg+88], rax

    ; Manifest: two contiguous stream blocks, 3968 bytes + exact 8-byte tail.
    mov qword [rel manifest+16], 1
    mov rax, 0x0706050403020100
    mov [rel manifest+24], rax
    mov rax, 0x0f0e0d0c0b0a0908
    mov [rel manifest+32], rax
    mov qword [rel manifest+80], 3976
    mov dword [rel manifest+96], 2
    mov qword [rel manifest+128], 700
    mov qword [rel manifest+136], 2
    mov dword [rel manifest+144], 3968
    mov qword [rel manifest+152], 701
    mov qword [rel manifest+160], 3
    mov dword [rel manifest+168], 8

    ; Successful restore publishes exact byte count only after both records.
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_qwen3_restore_stream_at
    cmp rax, 3976
    jne .fail1
    cmp qword [rel out_bytes], 3976
    jne .fail2
    cmp qword [rel load_calls], 2
    jne .fail3
    cmp qword [rel match_calls], 2
    jne .fail4
    mov ecx, 3968
    lea rsi, [rel staging]
.check_first:
    cmp byte [rsi], 0x11
    jne .fail5
    inc rsi
    loop .check_first
    mov ecx, 8
.check_tail:
    cmp byte [rsi], 0x22
    jne .fail6
    inc rsi
    loop .check_tail

    ; A second-record read error leaves published length zero.
    mov qword [rel load_calls], 0
    mov qword [rel load_fail_at], 2
    mov qword [rel load_error], -EIO
    mov qword [rel out_bytes], 123
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_qwen3_restore_stream_at
    cmp rax, -EIO
    jne .fail7
    cmp qword [rel out_bytes], 0
    jne .fail8

    ; Insufficient capacity fails before any record load.
    mov qword [rel load_calls], 0
    mov qword [rel load_fail_at], 0
    mov qword [rel cfg+80], 3975
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_qwen3_restore_stream_at
    cmp rax, -ENOSPC
    jne .fail9
    cmp qword [rel load_calls], 0
    jne .fail10
    cmp qword [rel out_bytes], 0
    jne .fail11

    ; A freshly loaded record with stale identity is rejected before success.
    mov qword [rel cfg+80], 3976
    mov qword [rel load_calls], 0
    mov qword [rel match_calls], 0
    mov qword [rel match_fail_at], 1
    mov qword [rel match_error], -ESTALE
    mov rdi, 3
    lea rsi, [rel cfg]
    call flashkv_qwen3_restore_stream_at
    cmp rax, -ESTALE
    jne .fail12
    cmp qword [rel out_bytes], 0
    jne .fail13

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
.fail13: mov edi, 13
.exit:
    mov eax, SYS_exit
    syscall
    ud2

flashkv_manifest_validate:
    xor eax, eax
    ret

flashkv_qwen3_recovery_verify_tensor_coverage:
    xor eax, eax
    ret

flashkv_manifest_verify_records:
    cmp rdi, 4
    jne .verify_bad
    cmp rcx, 8
    jne .verify_bad
    cmp r8, 32768
    jne .verify_bad
    lea rax, [rel scratch]
    cmp r9, rax
    jne .verify_bad
    lea rax, [rel bitmap]
    cmp [rsp+8], rax
    jne .verify_bad
    cmp qword [rsp+16], 1
    jne .verify_bad
    xor eax, eax
    ret
.verify_bad:
    mov rax, -22
    ret

; Populate a validated-looking record scratch from its physical slot.
flashkv_record_load:
    cmp rdi, 4
    jne .load_bad
    lea rax, [rel scratch]
    cmp rsi, rax
    jne .load_bad
    cmp rcx, 32768
    jne .load_bad
    inc qword [rel load_calls]
    mov rax, [rel load_fail_at]
    cmp [rel load_calls], rax
    je .load_injected
    cmp rdx, 8192
    je .load_first
    cmp rdx, 12288
    je .load_tail
    jmp .load_bad
.load_first:
    mov qword [rsi+16], 1
    mov qword [rsi+72], 700
    mov dword [rsi+80], 3968
    lea rdi, [rsi+24]
    lea rsi, [rel manifest+24]
    mov ecx, 48
    cld
    rep movsb
    lea rdi, [rel scratch+128]
    mov ecx, 3968
    mov al, 0x11
    rep stosb
    xor eax, eax
    ret
.load_tail:
    mov qword [rsi+16], 1
    mov qword [rsi+72], 701
    mov dword [rsi+80], 8
    lea rdi, [rsi+24]
    lea rsi, [rel manifest+24]
    mov ecx, 48
    cld
    rep movsb
    lea rdi, [rel scratch+128]
    mov ecx, 8
    mov al, 0x22
    rep stosb
    xor eax, eax
    ret
.load_injected:
    mov rax, [rel load_error]
    ret
.load_bad:
    mov rax, -22
    ret

flashkv_record_matches:
    lea rax, [rel scratch]
    cmp rdi, rax
    jne .match_bad
    cmp qword [rsi], 1
    jne .match_stale
    mov rax, [rsi+56]
    cmp rax, [rdi+72]
    jne .match_stale
    lea rdi, [rdi+24]
    lea rsi, [rsi+8]
    mov ecx, 48
    cld
    repe cmpsb
    jne .match_stale
    inc qword [rel match_calls]
    mov rax, [rel match_fail_at]
    cmp [rel match_calls], rax
    je .match_injected
    xor eax, eax
    ret
.match_injected:
    mov rax, [rel match_error]
    ret
.match_stale:
    mov rax, -ESTALE
    ret
.match_bad:
    mov rax, -22
    ret

SECTION .data
align 16
cfg: times 12 dq 0
manifest: times 176 db 0
metadata: times 224 db 0
scratch: times 4096 db 0
bitmap: db 0
staging: times 3976 db 0
out_bytes: dq 0
load_calls: dq 0
match_calls: dq 0
load_fail_at: dq 0
load_error: dq 0
match_fail_at: dq 0
match_error: dq 0
