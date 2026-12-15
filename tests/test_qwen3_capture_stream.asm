; No-libc test for bounded record construction directly from physical Qwen3 K/V.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/qwen3_capture_stream.asm"

%define SYS_exit 60
%define LAYERS 2
%define HEADS 3
%define MAX_SEQ 17
%define HEAD_DIM 16
%define VALID_POS 13
%define HEAD_COUNT (LAYERS * HEADS)
%define PHYSICAL_HEAD_BYTES (MAX_SEQ * HEAD_DIM * 4)
%define VALID_HEAD_BYTES (VALID_POS * HEAD_DIM * 4)
%define PHYSICAL_BYTES (HEAD_COUNT * PHYSICAL_HEAD_BYTES)
%define TENSOR_BYTES (HEAD_COUNT * VALID_HEAD_BYTES)
%define TOTAL_BYTES (2 * TENSOR_BYTES)
%define BLOCK0_BYTES 3968
%define BLOCK1_BYTES 3968
%define BLOCK2_BYTES (TOTAL_BYTES - BLOCK0_BYTES - BLOCK1_BYTES)

SECTION .text
_start:
    ; Fill complete physical tensors with distinct deterministic byte patterns.
    lea rdi, [rel k_phys]
    xor ebx, ebx
.fill_k:
    mov eax, ebx
    imul eax, 13
    add eax, 7
    mov [rdi + rbx], al
    inc ebx
    cmp ebx, PHYSICAL_BYTES
    jb .fill_k

    lea rdi, [rel v_phys]
    xor ebx, ebx
.fill_v:
    mov eax, ebx
    imul eax, 29
    add eax, 19
    mov [rdi + rbx], al
    inc ebx
    cmp ebx, PHYSICAL_BYTES
    jb .fill_v

    ; Build the expected canonical K tensor by omitting each head's unused tail.
    xor r12d, r12d
    xor r13d, r13d
.pack_expected_k:
    mov rax, r12
    imul rax, PHYSICAL_HEAD_BYTES
    lea rsi, [rel k_phys]
    add rsi, rax
    lea rdi, [rel expected_stream]
    add rdi, r13
    mov ecx, VALID_HEAD_BYTES
    cld
    rep movsb
    add r13d, VALID_HEAD_BYTES
    inc r12d
    cmp r12d, HEAD_COUNT
    jb .pack_expected_k

    ; Canonical V follows the complete canonical K tensor.
    xor r12d, r12d
.pack_expected_v:
    mov rax, r12
    imul rax, PHYSICAL_HEAD_BYTES
    lea rsi, [rel v_phys]
    add rsi, rax
    ; r13 is already the K tensor byte count; append each valid V head.
    lea rdi, [rel expected_stream]
    add rdi, r13
    mov ecx, VALID_HEAD_BYTES
    rep movsb
    add r13d, VALID_HEAD_BYTES
    inc r12d
    cmp r12d, HEAD_COUNT
    jb .pack_expected_v
    cmp r13d, TOTAL_BYTES
    jne .fail1

    ; Immutable record metadata template.
    mov qword [rel metadata], 9
    lea rsi, [rel session_id]
    lea rdi, [rel metadata + 8]
    mov ecx, 16
    rep movsb
    lea rsi, [rel fingerprint]
    lea rdi, [rel metadata + 24]
    mov ecx, 32
    rep movsb
    mov qword [rel metadata + 56], 700

    ; Fill the 80-byte descriptor.
    lea rax, [rel record_buffer]
    mov [rel cfg + 0], rax
    lea rax, [rel k_phys]
    mov [rel cfg + 8], rax
    lea rax, [rel v_phys]
    mov [rel cfg + 16], rax
    mov qword [rel cfg + 24], LAYERS
    mov qword [rel cfg + 32], HEADS
    mov qword [rel cfg + 40], MAX_SEQ
    mov qword [rel cfg + 48], HEAD_DIM
    mov qword [rel cfg + 56], VALID_POS
    lea rax, [rel metadata]
    mov [rel cfg + 72], rax

    ; All three records must reconstruct the exact canonical byte stream.
    xor ebx, ebx
.capture_loop:
    mov [rel cfg + 64], rbx
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp ebx, 0
    jne .capture_not_first
    cmp rax, BLOCK0_BYTES
    jne .fail2
    jmp .capture_length_ok
.capture_not_first:
    cmp ebx, 1
    jne .capture_last
    cmp rax, BLOCK1_BYTES
    jne .fail3
    jmp .capture_length_ok
.capture_last:
    cmp rax, BLOCK2_BYTES
    jne .fail4
.capture_length_ok:
    lea rdi, [rel record_buffer]
    call flashkv_record_validate
    test rax, rax
    jnz .fail5
    mov rax, [rel metadata]
    cmp [rel record_buffer + 16], rax
    jne .fail6
    mov rax, [rel metadata + 56]
    add rax, rbx
    cmp [rel record_buffer + 72], rax
    jne .fail7

    ; Compare exactly this record's valid payload against the canonical stream.
    mov rax, rbx
    imul rax, 3968
    lea rsi, [rel expected_stream]
    add rsi, rax
    lea rdi, [rel record_buffer + 128]
    mov ecx, [rel record_buffer + 80]
    cld
    repe cmpsb
    jne .fail8
    inc ebx
    cmp ebx, 3
    jb .capture_loop

    ; The final record has deterministic zero padding.
    lea rdi, [rel record_buffer + 128 + BLOCK2_BYTES]
    mov ecx, 3968 - BLOCK2_BYTES
.padding:
    test ecx, ecx
    jz .padding_ok
    cmp byte [rdi], 0
    jne .fail9
    inc rdi
    dec ecx
    jmp .padding
.padding_ok:

    ; Out-of-range block index must fail before changing the output record.
    lea rdi, [rel record_buffer]
    mov ecx, 4096
    mov al, 0xa5
    rep stosb
    mov qword [rel cfg + 64], 3
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -22
    jne .fail10
    cmp byte [rel record_buffer], 0xa5
    jne .fail11

    ; Output record must not overwrite metadata or its own config descriptor.
    lea rax, [rel metadata]
    mov [rel cfg + 0], rax
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -22
    jne .fail19
    cmp qword [rel metadata], 9
    jne .fail19
    lea rax, [rel cfg]
    mov [rel cfg + 0], rax
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -22
    jne .fail20
    lea rax, [rel record_buffer]
    mov [rel cfg + 0], rax

    ; K and V source extents may not overlap.
    lea rax, [rel k_phys]
    mov [rel cfg + 16], rax
    mov qword [rel cfg + 64], 0
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -22
    jne .fail12
    cmp byte [rel record_buffer], 0xa5
    jne .fail13
    lea rax, [rel v_phys]
    mov [rel cfg + 16], rax

    ; Output record may not overlap either live source tensor.
    lea rax, [rel k_phys]
    mov [rel cfg + 0], rax
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -22
    jne .fail14
    cmp byte [rel k_phys], 7
    jne .fail15
    lea rax, [rel record_buffer]
    mov [rel cfg + 0], rax

    ; chat_pos greater than max_seq is rejected.
    mov qword [rel cfg + 56], MAX_SEQ + 1
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -22
    jne .fail16
    mov qword [rel cfg + 56], VALID_POS

    ; Logical-ID overflow is rejected before the record is touched.
    mov qword [rel metadata + 56], -1
    mov qword [rel cfg + 64], 1
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -75
    jne .fail17
    mov qword [rel metadata + 56], 700

    ; Unsigned u32 geometry bounds are enforced before any multiplication.
    mov rax, 0x100000000
    mov [rel cfg + 24], rax
    lea rdi, [rel cfg]
    call flashkv_qwen3_capture_build_record
    cmp rax, -22
    jne .fail18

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
    jmp .exit
.fail14: mov edi, 14
    jmp .exit
.fail15: mov edi, 15
    jmp .exit
.fail16: mov edi, 16
    jmp .exit
.fail17: mov edi, 17
    jmp .exit
.fail18: mov edi, 18
    jmp .exit
.fail19: mov edi, 19
    jmp .exit
.fail20: mov edi, 20
.exit:
    mov eax, SYS_exit
    syscall
    ud2

SECTION .rodata
session_id: times 16 db 0x31
fingerprint: times 32 db 0x7c
SECTION .data
align 16
cfg: times 10 dq 0
metadata: times 8 dq 0
SECTION .bss.k nobits align=4096
k_phys: resb PHYSICAL_BYTES
SECTION .bss.v nobits align=4096
v_phys: resb PHYSICAL_BYTES
SECTION .bss.record nobits align=4096
record_buffer: resb 4096
SECTION .bss.expected nobits align=16
expected_stream: resb TOTAL_BYTES
