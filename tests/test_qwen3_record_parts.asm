; Byte-exact Qwen3 FAST_Q8 physical K/V layout -> canonical FlashKV records.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/qwen3_record_parts.asm"
%define PAYLOAD 3968
%define LAYERS 2
%define HEADS 3
%define MAX_SEQ 40
%define HEAD_DIM 16
%define VALID 30
%define VECTORS (LAYERS*HEADS)
%define PHYS_STRIDE (MAX_SEQ*HEAD_DIM*4)
%define VALID_VECTOR_BYTES (VALID*HEAD_DIM*4)
%define TENSOR_BYTES (VECTORS*VALID_VECTOR_BYTES)
%define TOTAL_BYTES (2*TENSOR_BYTES)
%define PHYSICAL_BYTES (VECTORS*PHYS_STRIDE)
%define RECORD_COUNT 6

SECTION .text
_start:
    ; Initialize physical padding to a poison byte; only valid prefixes belong
    ; in the canonical stream.
    lea rdi, [rel k_data]
    mov ecx, PHYSICAL_BYTES
    mov al, 0xee
    rep stosb
    lea rdi, [rel v_data]
    mov ecx, PHYSICAL_BYTES
    rep stosb

    ; Fill each valid K vector with a distinct deterministic pattern.
    xor ebx, ebx
.k_vector:
    mov eax, ebx
    imul eax, PHYS_STRIDE
    lea rdi, [rel k_data]
    add rdi, rax
    xor ecx, ecx
.k_byte:
    mov eax, ecx
    imul eax, 7
    mov edx, ebx
    imul edx, 17
    add eax, edx
    add eax, 3
    mov [rdi + rcx], al
    inc ecx
    cmp ecx, VALID_VECTOR_BYTES
    jb .k_byte
    inc ebx
    cmp ebx, VECTORS
    jb .k_vector

    ; Fill V independently so a K/V boundary error is visible.
    xor ebx, ebx
.v_vector:
    mov eax, ebx
    imul eax, PHYS_STRIDE
    lea rdi, [rel v_data]
    add rdi, rax
    xor ecx, ecx
.v_byte:
    mov eax, ecx
    imul eax, 11
    mov edx, ebx
    imul edx, 29
    add eax, edx
    add eax, 5
    mov [rdi + rcx], al
    inc ecx
    cmp ecx, VALID_VECTOR_BYTES
    jb .v_byte
    inc ebx
    cmp ebx, VECTORS
    jb .v_vector

    ; Build the reference canonical K||V stream by concatenating valid
    ; prefixes from each physical [layer][head] vector.
    xor ebx, ebx
.ref_k:
    mov eax, ebx
    imul eax, PHYS_STRIDE
    lea rsi, [rel k_data]
    add rsi, rax
    mov eax, ebx
    imul eax, VALID_VECTOR_BYTES
    lea rdi, [rel expected]
    add rdi, rax
    mov ecx, VALID_VECTOR_BYTES
    cld
    rep movsb
    inc ebx
    cmp ebx, VECTORS
    jb .ref_k

    xor ebx, ebx
.ref_v:
    mov eax, ebx
    imul eax, PHYS_STRIDE
    lea rsi, [rel v_data]
    add rsi, rax
    mov eax, ebx
    imul eax, VALID_VECTOR_BYTES
    add eax, TENSOR_BYTES
    lea rdi, [rel expected]
    add rdi, rax
    mov ecx, VALID_VECTOR_BYTES
    rep movsb
    inc ebx
    cmp ebx, VECTORS
    jb .ref_v

    ; Record metadata template.
    mov qword [rel metadata], 9
    lea rsi, [rel session]
    lea rdi, [rel metadata + 8]
    mov ecx, 16
    rep movsb
    lea rsi, [rel fingerprint]
    lea rdi, [rel metadata + 24]
    mov ecx, 32
    rep movsb
    mov qword [rel metadata + 56], 700

    ; Config: physical layout dimensions and caller-owned output buffers.
    lea rax, [rel record]
    mov [rel cfg + 0], rax
    lea rax, [rel k_data]
    mov [rel cfg + 8], rax
    lea rax, [rel v_data]
    mov [rel cfg + 16], rax
    mov dword [rel cfg + 24], LAYERS
    mov dword [rel cfg + 28], HEADS
    mov dword [rel cfg + 32], MAX_SEQ
    mov dword [rel cfg + 36], HEAD_DIM
    mov dword [rel cfg + 40], VALID
    mov dword [rel cfg + 44], 0
    mov qword [rel cfg + 48], 0
    lea rax, [rel metadata]
    mov [rel cfg + 56], rax

    ; Every record is compared with the canonical byte stream, including
    ; records that cross a head-vector boundary and the K-to-V boundary.
    xor ebx, ebx
.record_loop:
    mov [rel cfg + 48], rbx
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp ebx, RECORD_COUNT-1
    jne .full_record
    cmp rax, TOTAL_BYTES - (RECORD_COUNT-1)*PAYLOAD
    jne .fail1
    mov ecx, TOTAL_BYTES - (RECORD_COUNT-1)*PAYLOAD
    jmp .record_length_ready
.full_record:
    cmp rax, PAYLOAD
    jne .fail1
    mov ecx, PAYLOAD
 .record_length_ready:
    mov [rel record_len], rcx
    lea rdi, [rel record]
    call flashkv_record_validate
    test rax, rax
    jnz .fail2

    mov rcx, [rel record_len]
    mov eax, ebx
    imul rax, PAYLOAD
    lea rsi, [rel expected]
    add rsi, rax
    lea rdi, [rel record + 128]
    repe cmpsb
    jne .fail3
    mov rax, 700
    add rax, rbx
    cmp [rel record + 72], rax
    jne .fail4
    cmp ebx, RECORD_COUNT-1
    jne .record_no_tail_check
    cmp byte [rel record + 128 + (TOTAL_BYTES - (RECORD_COUNT-1)*PAYLOAD)], 0
    jne .fail10
.record_no_tail_check:
    inc ebx
    cmp ebx, RECORD_COUNT
    jb .record_loop

    ; Out-of-range block, invalid geometry and pointer wrap are rejected.
    mov qword [rel cfg + 48], RECORD_COUNT
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -22
    jne .fail5

    mov dword [rel cfg + 40], MAX_SEQ+1
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -22
    jne .fail6
    mov dword [rel cfg + 40], VALID

    mov qword [rel cfg + 8], -8
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail7
    lea rax, [rel k_data]
    mov [rel cfg + 8], rax

    mov qword [rel cfg + 16], -8
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail11
    lea rax, [rel v_data]
    mov [rel cfg + 16], rax

    mov dword [rel cfg + 44], 1
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -22
    jne .fail12
    mov dword [rel cfg + 44], 0

    mov rax, 0x8000000000000000
    mov [rel cfg + 48], rax
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
    jne .fail8

    mov qword [rel metadata + 56], -1
    mov qword [rel cfg + 48], 1
    lea rdi, [rel cfg]
    call flashkv_qwen3_stream_build_record_parts
    cmp rax, -75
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
.exit:
    mov eax, 60
    syscall
    ud2

SECTION .rodata
session: times 16 db 0x31
fingerprint: times 32 db 0x7c
SECTION .data
cfg: times 8 dq 0
metadata: times 8 dq 0
record_len: dq 0
SECTION .bss align=4096
k_data: resb PHYSICAL_BYTES
v_data: resb PHYSICAL_BYTES
record: resb 4096
expected: resb TOTAL_BYTES
