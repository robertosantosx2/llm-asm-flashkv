; Byte-exact tests for framing a logical K||V stream from separate spans.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/qwen3_record_parts.asm"
%define PAYLOAD 3968
%define TENSOR_BYTES 5000

SECTION .text
_start:
    ; Different deterministic patterns make the K/V boundary observable.
    lea rdi, [rel k_data]
    xor ebx, ebx
.k_fill:
    mov eax, ebx
    imul eax, 13
    add eax, 7
    mov [rdi + rbx], al
    inc ebx
    cmp ebx, TENSOR_BYTES
    jb .k_fill

    lea rdi, [rel v_data]
    xor ebx, ebx
.v_fill:
    mov eax, ebx
    imul eax, 31
    add eax, 19
    mov [rdi + rbx], al
    inc ebx
    cmp ebx, TENSOR_BYTES
    jb .v_fill

    mov qword [rel metadata], 9
    lea rsi, [rel session]
    lea rdi, [rel metadata + 8]
    mov ecx, 16
    cld
    rep movsb
    lea rsi, [rel fingerprint]
    lea rdi, [rel metadata + 24]
    mov ecx, 32
    rep movsb
    mov qword [rel metadata + 56], 700

    ; Block 0: first 3968 bytes entirely from K.
    lea rdi, [rel record0]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    xor r8d, r8d
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, PAYLOAD
    jne .fail1
    lea rdi, [rel record0]
    call flashkv_record_validate
    test rax, rax
    jnz .fail2
    lea rsi, [rel k_data]
    lea rdi, [rel record0 + 128]
    mov ecx, PAYLOAD
    repe cmpsb
    jne .fail3
    cmp qword [rel record0 + 72], 700
    jne .fail4

    ; Block 1 straddles the boundary: 1032 K bytes + 2936 V bytes.
    lea rdi, [rel record1]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    mov r8d, 1
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, PAYLOAD
    jne .fail5
    lea rdi, [rel record1]
    call flashkv_record_validate
    test rax, rax
    jnz .fail6
    lea rsi, [rel k_data + 3968]
    lea rdi, [rel record1 + 128]
    mov ecx, 1032
    repe cmpsb
    jne .fail7
    lea rsi, [rel v_data]
    mov ecx, 2936
    repe cmpsb
    jne .fail8
    cmp qword [rel record1 + 72], 701
    jne .fail9

    ; Block 2 is the final 2064 bytes from V.
    lea rdi, [rel record2]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    mov r8d, 2
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, 2064
    jne .fail10
    lea rdi, [rel record2]
    call flashkv_record_validate
    test rax, rax
    jnz .fail11
    lea rsi, [rel v_data + 2936]
    lea rdi, [rel record2 + 128]
    mov ecx, 2064
    repe cmpsb
    jne .fail12
    cmp byte [rel record2 + 128 + 2064], 0
    jne .fail13
    cmp qword [rel record2 + 72], 702
    jne .fail14

    ; Out-of-range block, empty tensor and logical-ID overflow fail closed.
    lea rdi, [rel record2]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    mov r8d, 3
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -22
    jne .fail15

    lea rdi, [rel record2]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    xor ecx, ecx
    xor r8d, r8d
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -22
    jne .fail16

    mov qword [rel metadata + 56], -1
    lea rdi, [rel record2]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    mov r8d, 1
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail17

    ; Pointer-end wraparound is rejected before dereferencing any fake range.
    lea rdi, [rel record2]
    mov rsi, -8
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    xor r8d, r8d
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail18

    lea rdi, [rel record2]
    lea rsi, [rel k_data]
    mov rdx, -8
    mov ecx, TENSOR_BYTES
    xor r8d, r8d
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail19

    mov rdi, -2048
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    xor r8d, r8d
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail20

    lea rdi, [rel record2]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    xor r8d, r8d
    mov r9, -32
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail21

    lea rdi, [rel record2]
    lea rsi, [rel k_data]
    lea rdx, [rel v_data]
    mov ecx, TENSOR_BYTES
    mov r8, 0x8000000000000000
    lea r9, [rel metadata]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail22

    xor edi, edi
    jmp .exit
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
    mov edi, 12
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
.fail16:
    mov edi, 16
    jmp .exit
.fail17:
    mov edi, 17
    jmp .exit
.fail18:
    mov edi, 18
    jmp .exit
.fail19:
    mov edi, 19
    jmp .exit
.fail20:
    mov edi, 20
    jmp .exit
.fail21:
    mov edi, 21
    jmp .exit
.fail22:
    mov edi, 22
    jmp .exit
.exit:
    mov eax, 60
    syscall
    ud2

SECTION .rodata
session: times 16 db 0x31
fingerprint: times 32 db 0x7c
SECTION .data
metadata: times 8 dq 0
SECTION .bss align=4096
k_data: resb TENSOR_BYTES
v_data: resb TENSOR_BYTES
record0: resb 4096
record1: resb 4096
record2: resb 4096
