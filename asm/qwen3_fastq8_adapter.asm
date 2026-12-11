; Qwen3 FAST_Q8=1 KV tensor canonical pack/unpack.
; Physical layout: [layer][kv_head][position][head_dim], FP32.
; Canonical stream omits positions >= valid_positions for every layer/head.
; K and V are separate tensors; caller packs K first, then V.
; API: rdi=src, rsi=dst, rdx=layers, rcx=kv_heads, r8=max_seq, r9=head_dim,
; stack+8=valid_positions, stack+16=buffer_capacity, stack+24=out_bytes.
; Returns 0 or negative errno. Output length is published only on success.
; Caller owns buffers and guarantees mapped, non-overlapping ranges/quiescence.
BITS 64
DEFAULT REL
GLOBAL flashkv_qwen3_fastq8_pack_tensor
GLOBAL flashkv_qwen3_fastq8_unpack_tensor
%define EINVAL 22
%define EOVERFLOW 75
%define ENOSPC 28
SECTION .text
flashkv_qwen3_fastq8_pack_tensor:
    xor r10d, r10d
    jmp flashkv_qwen3_fastq8_transfer
flashkv_qwen3_fastq8_unpack_tensor:
    mov r10d, 1
    jmp flashkv_qwen3_fastq8_transfer
flashkv_qwen3_fastq8_transfer:
    test rdi, rdi
    jz .invalid
    test rsi, rsi
    jz .invalid
    test rdx, rdx
    jz .invalid
    test rcx, rcx
    jz .invalid
    test r8, r8
    jz .invalid
    test r9, r9
    jz .invalid
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov rbp, r8
    mov rbx, r9
    mov [rsp + 24], r10d
    mov r11, [rsp + 120]
    test r11, r11
    jz .invalid_stack
    mov rax, [rsp + 104]
    test rax, rax
    jz .invalid_stack
    cmp rax, rbp
    ja .invalid_stack
    mul rbx
    test rdx, rdx
    jnz .overflow
    mov rdx, rax
    shr rdx, 62
    jnz .overflow
    shl rax, 2
    mov [rsp], rax
    mov rax, rbp
    mul rbx
    test rdx, rdx
    jnz .overflow
    mov rdx, rax
    shr rdx, 62
    jnz .overflow
    shl rax, 2
    mov [rsp + 8], rax
    mov rax, r14
    mul r15
    test rdx, rdx
    jnz .overflow
    test rax, rax
    jz .overflow
    mov r14, rax
    mul qword [rsp]
    test rdx, rdx
    jnz .overflow
    mov [rsp + 16], rax
    ; Check input and output extents according to direction before copying.
    cmp dword [rsp + 24], 0
    jne .check_unpack_ranges
    mov rax, [rsp + 8]
    mul r14
    test rdx, rdx
    jnz .overflow
    add rax, r12
    jc .overflow
    mov rax, [rsp + 16]
    add rax, r13
    jc .overflow
    jmp .check_capacity
.check_unpack_ranges:
    mov rax, [rsp + 16]
    add rax, r12
    jc .overflow
    mov rax, [rsp + 8]
    mul r14
    test rdx, rdx
    jnz .overflow
    add rax, r13
    jc .overflow
.check_capacity:
    mov rax, [rsp + 112]
    cmp rax, [rsp + 16]
    jb .no_space
.transfer_loop:
    test r14, r14
    jz .transfer_done
    mov rsi, r12
    mov rdi, r13
    mov rcx, [rsp]
    cld
    rep movsb
    cmp dword [rsp + 24], 0
    jne .unpack_advance
    add r12, [rsp + 8]
    add r13, [rsp]
    jmp .next_head
.unpack_advance:
    add r12, [rsp]
    add r13, [rsp + 8]
.next_head:
    dec r14
    jmp .transfer_loop
.transfer_done:
    mov rax, [rsp + 16]
    mov [r11], rax
    xor eax, eax
    jmp .return
.no_space:
    mov rax, -ENOSPC
    jmp .return
.overflow:
    mov rax, -EOVERFLOW
    jmp .return
.invalid_stack:
    mov rax, -EINVAL
.return:
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.invalid:
    mov rax, -EINVAL
    ret
