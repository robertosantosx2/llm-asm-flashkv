; Unpack a validated canonical Qwen3 K-then-V stream into separate private
; physical-layout K and V staging arrays. Unused context tails are zeroed.
;
; Config (56 bytes):
;   +0 canonical_stream, +8 exact_stream_bytes, +16 validated_metadata[224],
;   +24 k_staging, +32 k_capacity, +40 v_staging, +48 v_capacity.
;
; flashkv_qwen3_restore_unpack_tensors(rdi=config[56]) -> 0 or -errno.
; It writes only caller-owned staging arrays; no runtime pointers are published.
; On a late adapter error, both staging arrays must be discarded.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_qwen3_fastq8_unpack_tensor
%endif
GLOBAL flashkv_qwen3_restore_unpack_tensors

%define EINVAL 22
%define EOVERFLOW 75
%define EBADMSG 74
%define ENOSPC 28
%define ESTALE 116
%define ADAPTER_SCHEMA 1
%define KV_LAYOUT_FASTQ8_HEAD_MAJOR 1
%define ELEMENT_FP32 1
%define ENDIAN_LITTLE 1

SECTION .text
flashkv_qwen3_restore_unpack_tensors:
    test rdi, rdi
    jz .invalid
    cmp qword [rdi + 0], 0
    je .invalid
    cmp qword [rdi + 8], 0
    je .invalid
    cmp qword [rdi + 16], 0
    je .invalid
    cmp qword [rdi + 24], 0
    je .invalid
    cmp qword [rdi + 32], 0
    je .invalid
    cmp qword [rdi + 40], 0
    je .invalid
    cmp qword [rdi + 48], 0
    je .invalid

    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56                  ; call args[24], out_bytes[8], physical and stream extents
    mov r12, rdi                 ; config
    mov r13, [r12 + 0]           ; canonical K-then-V stream
    mov r14, [r12 + 16]          ; validated metadata
    mov r15, [r12 + 24]          ; K staging
    mov rbx, [r12 + 40]          ; V staging

    ; Enforce the one audited physical representation.
    cmp dword [r14 + 144], ADAPTER_SCHEMA
    jne .stale
    cmp dword [r14 + 148], KV_LAYOUT_FASTQ8_HEAD_MAJOR
    jne .stale
    cmp dword [r14 + 152], ELEMENT_FP32
    jne .stale
    cmp dword [r14 + 156], ENDIAN_LITTLE
    jne .stale

    ; Validate dimensions and context bounds.
    mov eax, [r14 + 160]         ; layers
    test eax, eax
    jz .bad_stream
    mov ecx, [r14 + 164]         ; KV heads
    test ecx, ecx
    jz .bad_stream
    mul rcx
    test rdx, rdx
    jnz .overflow
    mov ecx, [r14 + 168]         ; head_dim
    test ecx, ecx
    jz .bad_stream
    mul rcx
    test rdx, rdx
    jnz .overflow
    mov ecx, [r14 + 176]         ; chat_pos
    test ecx, ecx
    jz .bad_stream
    cmp ecx, [r14 + 172]         ; max_seq
    ja .bad_stream
    mov rbp, rax                 ; layers * heads * head_dim
    mov eax, ecx
    mul rbp
    test rdx, rdx
    jnz .overflow
    mov r10, 0x3fffffffffffffff
    cmp rax, r10
    ja .overflow
    shl rax, 2
    mov rbp, rax                 ; one canonical tensor byte length

    ; Full physical tensor extent includes max_seq positions.
    mov eax, [r14 + 172]         ; max_seq
    mov ecx, [r14 + 160]         ; layers (32-bit field; do not read kv_heads)
    mul rcx
    test rdx, rdx
    jnz .overflow
    mov ecx, [r14 + 164]
    mul rcx
    test rdx, rdx
    jnz .overflow
    mov ecx, [r14 + 168]
    mul rcx
    test rdx, rdx
    jnz .overflow
    mov r10, 0x3fffffffffffffff
    cmp rax, r10
    ja .overflow
    shl rax, 2
    mov [rsp + 32], rax         ; physical bytes per K/V destination

    ; Stream must be exactly K tensor followed by V tensor.
    mov rax, rbp
    add rax, rbp
    jc .overflow
    mov [rsp + 40], rax
    cmp rax, [r12 + 8]
    jne .bad_stream

    ; Both physical destinations must have their complete max_seq extent.
    mov rdx, [rsp + 32]
    cmp rdx, [r12 + 32]
    ja .no_space
    cmp rdx, [r12 + 48]
    ja .no_space

    ; Check all active ranges for arithmetic wrap and mutual overlap.
    mov rax, r13
    add rax, [rsp + 40]
    jc .overflow                 ; stream_end
    mov rcx, r15
    add rcx, rdx
    jc .overflow                 ; k_end
    mov r8, rbx
    add r8, rdx
    jc .overflow                 ; v_end

    cmp r15, r8
    jae .kv_disjoint
    cmp rbx, rcx
    jae .kv_disjoint
    jmp .invalid_stack
.kv_disjoint:
    cmp r13, rcx
    jae .stream_k_disjoint
    cmp r15, rax
    jae .stream_k_disjoint
    jmp .invalid_stack
.stream_k_disjoint:
    cmp r13, r8
    jae .all_disjoint
    cmp rbx, rax
    jae .all_disjoint
    jmp .invalid_stack
.all_disjoint:

    ; The decoded metadata envelope is immutable input too; it must not alias
    ; the stream or either destination that is zeroed before unpack begins.
    mov r9, r14
    add r9, 224
    jc .overflow
    cmp r15, r9
    jae .metadata_k_disjoint
    cmp r14, rcx
    jae .metadata_k_disjoint
    jmp .invalid_stack
.metadata_k_disjoint:
    cmp rbx, r9
    jae .metadata_v_disjoint
    cmp r14, r8
    jae .metadata_v_disjoint
    jmp .invalid_stack
.metadata_v_disjoint:
    cmp r13, r9
    jae .metadata_stream_disjoint
    cmp r14, rax
    jae .metadata_stream_disjoint
    jmp .invalid_stack
.metadata_stream_disjoint:

    ; Zero the complete physical staging extents; unpack writes valid prefixes.
    mov rdi, r15
    xor eax, eax
    mov rcx, [rsp + 32]
    cld
    rep stosb
    mov rdi, rbx
    xor eax, eax
    mov rcx, [rsp + 32]
    rep stosb

    ; SysV stack arguments for adapter: valid_positions, source_bytes, out_bytes.
    mov eax, [r14 + 176]
    mov [rsp], rax
    mov [rsp + 8], rbp
    lea rax, [rsp + 24]
    mov [rsp + 16], rax
    mov qword [rsp + 24], 0
    mov rdi, r13
    mov rsi, r15
    mov edx, [r14 + 160]
    mov ecx, [r14 + 164]
    mov r8d, [r14 + 172]
    mov r9d, [r14 + 168]
    call flashkv_qwen3_fastq8_unpack_tensor
    test rax, rax
    js .return
    cmp [rsp + 24], rbp
    jne .bad_stream

    ; V starts exactly one canonical tensor after K.
    mov qword [rsp + 24], 0
    lea rdi, [r13 + rbp]
    mov rsi, rbx
    mov edx, [r14 + 160]
    mov ecx, [r14 + 164]
    mov r8d, [r14 + 172]
    mov r9d, [r14 + 168]
    call flashkv_qwen3_fastq8_unpack_tensor
    test rax, rax
    js .return
    cmp [rsp + 24], rbp
    jne .bad_stream

    xor eax, eax
    jmp .return

.stale:
    mov rax, -ESTALE
    jmp .return
.bad_stream:
    mov rax, -EBADMSG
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
    add rsp, 56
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
