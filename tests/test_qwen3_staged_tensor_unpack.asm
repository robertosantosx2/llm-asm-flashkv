; Tests private physical K/V staging from the canonical K-then-V byte stream.
BITS 64
DEFAULT REL
GLOBAL _start
GLOBAL flashkv_qwen3_fastq8_unpack_tensor
%include "asm/qwen3_staged_tensor_unpack.asm"
%define SYS_exit 60
%define ENOSPC 28
%define EBADMSG 74
%define ESTALE 116
%define EIO 5
SECTION .text
_start:
    ; Nontrivial geometry: 2 layers, 3 KV heads, head_dim=2,
    ; max_seq=5, chat_pos=3. Each canonical tensor is 144 bytes;
    ; each full physical destination is 240 bytes.
    lea rax, [rel stream]
    mov [rel cfg+0], rax
    mov qword [rel cfg+8], 288
    lea rax, [rel metadata]
    mov [rel cfg+16], rax
    lea rax, [rel k_staging]
    mov [rel cfg+24], rax
    mov qword [rel cfg+32], 240
    lea rax, [rel v_staging]
    mov [rel cfg+40], rax
    mov qword [rel cfg+48], 240
    mov dword [rel metadata+144], 1
    mov dword [rel metadata+148], 1
    mov dword [rel metadata+152], 1
    mov dword [rel metadata+156], 1
    mov dword [rel metadata+160], 2
    mov dword [rel metadata+164], 3
    mov dword [rel metadata+168], 2
    mov dword [rel metadata+172], 5
    mov dword [rel metadata+176], 3

    lea rdi, [rel stream]
    xor ebx, ebx
.fill_stream:
    mov [rdi+rbx], bl
    inc ebx
    cmp ebx, 288
    jb .fill_stream

    lea rdi, [rel k_staging]
    mov ecx, 240
    mov al, 0xaa
    rep stosb
    lea rdi, [rel v_staging]
    mov ecx, 240
    rep stosb

    ; Successful unpack produces valid prefixes and zeroed unused context tails.
    lea rdi, [rel cfg]
    call flashkv_qwen3_restore_unpack_tensors
    test rax, rax
    jnz .fail1
    lea rsi, [rel stream]
    lea rdi, [rel k_staging]
    mov ecx, 144
    cld
    repe cmpsb
    jne .fail2
    lea rsi, [rel stream+144]
    lea rdi, [rel v_staging]
    mov ecx, 144
    repe cmpsb
    jne .fail3
    lea rsi, [rel k_staging+144]
    lea rdi, [rel v_staging+144]
    mov ecx, 96
.zero_tails:
    cmp byte [rsi], 0
    jne .fail4
    cmp byte [rdi], 0
    jne .fail5
    inc rsi
    inc rdi
    loop .zero_tails

    ; Insufficient physical capacity is rejected before either staging buffer changes.
    lea rdi, [rel k_staging]
    mov ecx, 240
    mov al, 0xaa
    rep stosb
    lea rdi, [rel v_staging]
    mov ecx, 240
    rep stosb
    mov qword [rel cfg+32], 239
    lea rdi, [rel cfg]
    call flashkv_qwen3_restore_unpack_tensors
    cmp rax, -ENOSPC
    jne .fail6
    cmp byte [rel k_staging], 0xaa
    jne .fail7
    cmp byte [rel v_staging], 0xaa
    jne .fail8
    mov qword [rel cfg+32], 240

    ; A stream length mismatch and unsupported layout fail before writes.
    mov qword [rel cfg+8], 287
    lea rdi, [rel cfg]
    call flashkv_qwen3_restore_unpack_tensors
    cmp rax, -EBADMSG
    jne .fail9
    mov qword [rel cfg+8], 288
    mov dword [rel metadata+148], 2
    lea rdi, [rel cfg]
    call flashkv_qwen3_restore_unpack_tensors
    cmp rax, -ESTALE
    jne .fail10
    mov dword [rel metadata+148], 1

    ; Metadata must not alias a staging destination that is zeroed before unpack.
    mov byte [rel metadata+223], 0x5a
    lea rax, [rel metadata]
    mov [rel cfg+24], rax
    mov byte [rel fail_code], 12
    lea rdi, [rel cfg]
    call flashkv_qwen3_restore_unpack_tensors
    cmp rax, -22
    jne .fail12
    cmp byte [rel metadata+223], 0x5a
    jne .fail12
    mov byte [rel metadata+223], 0
    lea rax, [rel k_staging]
    mov [rel cfg+24], rax

    ; A failure during V unpack leaves private staging unpublishable.
    mov qword [rel unpack_calls], 0
    mov qword [rel unpack_fail_at], 2
    mov qword [rel unpack_error], -EIO
    lea rdi, [rel cfg]
    call flashkv_qwen3_restore_unpack_tensors
    cmp rax, -EIO
    jne .fail11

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
.exit:
    mov eax, SYS_exit
    syscall
    ud2

; Stub the independently tested Qwen3 FAST_Q8 unpack adapter.
flashkv_qwen3_fastq8_unpack_tensor:
    cmp rdx, 2
    jne .unpack_bad
    cmp rcx, 3
    jne .unpack_bad
    cmp r8, 5
    jne .unpack_bad
    cmp r9, 2
    jne .unpack_bad
    cmp qword [rsp+8], 3
    jne .unpack_bad
    cmp qword [rsp+16], 144
    jne .unpack_bad
    inc qword [rel unpack_calls]
    mov r10, [rel unpack_fail_at]
    cmp [rel unpack_calls], r10
    je .unpack_injected
    mov r10, [rsp+24]
    mov rcx, [rsp+16]
    cld
    rep movsb
    mov rax, [rsp+16]
    mov [r10], rax
    xor eax, eax
    ret
.unpack_injected:
    mov rax, [rel unpack_error]
    ret
.unpack_bad:
    mov rax, -22
    ret

SECTION .data
align 16
cfg: times 7 dq 0
metadata: times 224 db 0
stream: times 288 db 0
k_staging: times 240 db 0
v_staging: times 240 db 0
unpack_calls: dq 0
unpack_fail_at: dq 0
unpack_error: dq 0
