; No-libc byte-exact tests for Qwen3 FAST_Q8=1 KV tensor packing.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/qwen3_fastq8_adapter.asm"
%define SYS_exit 60
SECTION .text
_start:
    lea r12, [rel k_source]
lea r13, [rel v_source]
xor r8d, r8d
.fill:
cmp r8d, 160
jae .init_sentinels
mov eax, r8d
imul eax, 13
add eax, 7
mov [r12 + r8], al
mov eax, r8d
imul eax, 17
add eax, 3
mov [r13 + r8], al
inc r8d
jmp .fill
.init_sentinels:
lea rdi, [rel k_packed]
mov esi, 112
mov al, 0xcc
call fill_bytes
lea rdi, [rel k_packed]
add rdi, 96
mov esi, 96
mov al, 0xdd
call fill_bytes
lea rdi, [rel k_restored]
mov esi, 160
mov al, 0xa5
call fill_bytes
lea rdi, [rel v_restored]
mov esi, 160
mov al, 0x5a
call fill_bytes
    ; Pack K tensor.
sub rsp, 32
mov qword [rsp], 3
mov qword [rsp + 8], 112
lea rax, [rel k_out]
mov [rsp + 16], rax
lea rdi, [rel k_source]
lea rsi, [rel k_packed]
mov edx, 2
mov ecx, 2
mov r8d, 5
mov r9d, 2
call flashkv_qwen3_fastq8_pack_tensor
add rsp, 32
test rax, rax
jnz .fail
cmp qword [rel k_out], 96
jne .fail
    ; Pack V tensor; its stream follows K.
sub rsp, 32
mov qword [rsp], 3
mov qword [rsp + 8], 112
lea rax, [rel v_out]
mov [rsp + 16], rax
lea rdi, [rel v_source]
lea rsi, [rel k_packed]
add rsi, 96
mov edx, 2
mov ecx, 2
mov r8d, 5
mov r9d, 2
call flashkv_qwen3_fastq8_pack_tensor
add rsp, 32
test rax, rax
jnz .fail
cmp qword [rel v_out], 96
jne .fail
    ; Verify the 4 heads, each with 24 valid bytes and a 40-byte physical stride.
lea r12, [rel k_source]
lea r13, [rel k_packed]
xor r8d, r8d
.verify_k:
cmp r8d, 4
jae .verify_v_init
xor ecx, ecx
mov eax, r8d
imul eax, 40
lea r14, [r12 + rax]
.verify_k_bytes:
cmp ecx, 24
jae .verify_k_next
mov al, [r14 + rcx]
cmp al, [r13 + rcx]
jne .fail
inc ecx
jmp .verify_k_bytes
.verify_k_next:
add r13, 24
inc r8d
jmp .verify_k
.verify_v_init:
lea r12, [rel v_source]
lea r13, [rel k_packed]
add r13, 96
xor r8d, r8d
.verify_v:
cmp r8d, 4
jae .unpack_init
xor ecx, ecx
mov eax, r8d
imul eax, 40
lea r14, [r12 + rax]
.verify_v_bytes:
cmp ecx, 24
jae .verify_v_next
mov al, [r14 + rcx]
cmp al, [r13 + rcx]
jne .fail
inc ecx
jmp .verify_v_bytes
.verify_v_next:
add r13, 24
inc r8d
jmp .verify_v
.unpack_init:
    ; Restore K and V to separate physical caches.
sub rsp, 32
mov qword [rsp], 3
mov qword [rsp + 8], 160
lea rax, [rel restore_out]
mov [rsp + 16], rax
lea rdi, [rel k_packed]
lea rsi, [rel k_restored]
mov edx, 2
mov ecx, 2
mov r8d, 5
mov r9d, 2
call flashkv_qwen3_fastq8_unpack_tensor
add rsp, 32
test rax, rax
jnz .fail
cmp qword [rel restore_out], 96
jne .fail
    sub rsp, 32
mov qword [rsp], 3
mov qword [rsp + 8], 160
lea rax, [rel restore_out]
mov [rsp + 16], rax
lea rdi, [rel k_packed]
add rdi, 96
lea rsi, [rel v_restored]
mov edx, 2
mov ecx, 2
mov r8d, 5
mov r9d, 2
call flashkv_qwen3_fastq8_unpack_tensor
add rsp, 32
test rax, rax
jnz .fail
    ; Compare all 24-byte valid prefixes and all 16-byte untouched tails.
lea r12, [rel k_source]
lea r13, [rel k_restored]
lea r14, [rel v_source]
lea r15, [rel v_restored]
xor r8d, r8d
.restore_heads:
cmp r8d, 4
jae .error_cases
mov eax, r8d
imul eax, 40
xor ecx, ecx
.restore_valid:
cmp ecx, 24
jae .restore_tail_init
mov ebx, eax
add rbx, rcx
mov dl, [r12 + rbx]
cmp dl, [r13 + rbx]
jne .fail
mov dl, [r14 + rbx]
cmp dl, [r15 + rbx]
jne .fail
inc ecx
jmp .restore_valid
.restore_tail_init:
add eax, 24
mov ecx, 16
.restore_tail:
cmp byte [r13 + rax], 0xa5
jne .fail
cmp byte [r15 + rax], 0x5a
jne .fail
inc eax
loop .restore_tail
inc r8d
jmp .restore_heads
.error_cases:
    ; Capacity error must not publish the output-length sentinel.
mov qword [rel error_out], 0x12345678
sub rsp, 32
mov qword [rsp], 3
mov qword [rsp + 8], 95
lea rax, [rel error_out]
mov [rsp + 16], rax
lea rdi, [rel k_source]
lea rsi, [rel k_packed]
mov edx, 2
mov ecx, 2
mov r8d, 5
mov r9d, 2
call flashkv_qwen3_fastq8_pack_tensor
add rsp, 32
cmp rax, -ENOSPC
jne .fail
cmp qword [rel error_out], 0x12345678
jne .fail
    ; Invalid valid-position bound also preserves the output sentinel.
sub rsp, 32
mov qword [rsp], 6
mov qword [rsp + 8], 160
lea rax, [rel error_out]
mov [rsp + 16], rax
lea rdi, [rel k_source]
lea rsi, [rel k_packed]
mov edx, 2
mov ecx, 2
mov r8d, 5
mov r9d, 2
call flashkv_qwen3_fastq8_pack_tensor
add rsp, 32
cmp rax, -EINVAL
jne .fail
cmp qword [rel error_out], 0x12345678
jne .fail
    ; Geometry whose byte stride overflows must fail before touching buffers.
sub rsp, 32
mov qword [rsp], 1
mov qword [rsp + 8], 0xffffffffffffffff
lea rax, [rel error_out]
mov [rsp + 16], rax
lea rdi, [rel k_source]
lea rsi, [rel k_packed]
mov edx, 1
mov ecx, 1
mov r8, -1
mov r9d, 1
call flashkv_qwen3_fastq8_pack_tensor
add rsp, 32
cmp rax, -75
jne .fail
cmp qword [rel error_out], 0x12345678
jne .fail
    xor edi, edi
jmp .exit
.fail:
mov edi, 1
.exit:
mov eax, SYS_exit
syscall
ud2
fill_bytes:
mov ecx, esi
cld
rep stosb
ret
SECTION .data
k_out: dq 0
v_out: dq 0
restore_out: dq 0
error_out: dq 0x12345678
SECTION .bss
align 16
k_source: resb 160
v_source: resb 160
k_packed: resb 192
; V follows K in one contiguous canonical stream.
; k_packed is 192 bytes total.
k_restored: resb 160
v_restored: resb 160
