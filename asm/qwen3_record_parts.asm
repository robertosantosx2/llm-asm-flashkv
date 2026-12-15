; Build one canonical Qwen3 K||V record directly from physical FAST_Q8=1
; cache arrays. Each [layer][kv_head] vector has max_seq capacity, but only
; valid_positions are serialized. At most one 3968-byte record is staged.
;
; Config (64 bytes):
;   +0 record[4096], +8 physical K base, +16 physical V base,
;   +24 layers u32, +28 kv_heads u32, +32 max_seq u32, +36 head_dim u32,
;   +40 valid_positions u32, +44 reserved u32=0,
;   +48 block_index u64, +56 metadata_template[64].
; flashkv_qwen3_stream_build_record_parts(rdi=config[64])
; -> payload length (1..3968) or negative errno.
;
; Metadata template: generation, session_id[16], model fingerprint[32],
; logical block ID base. The helper increments the logical ID by block_index.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_record_build
%endif
GLOBAL flashkv_qwen3_stream_build_record_parts

%define EINVAL 22
%define EOVERFLOW 75
%define RECORD_BYTES 4096
%define PAYLOAD_BYTES 3968
%define STAGE_OFF 0
%define META_OFF 3968
%define LENGTH_OFF 4032
%define TENSOR_OFF 4040
%define VECTOR_OFF 4048
%define STRIDE_OFF 4056
%define REMAIN_OFF 4064
%define LOGICAL_OFF 4072
%define WITHIN_OFF 4080
%define COPIED_OFF 4088
%define TOTAL_OFF 4096

SECTION .text
flashkv_qwen3_stream_build_record_parts:
    test rdi, rdi
    jz .invalid
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4168                 ; one payload + metadata + checked locals

    mov r12, rdi                  ; config
    mov r15, [r12 + 0]            ; output record
    mov r13, [r12 + 8]            ; physical K
    mov r14, [r12 + 16]           ; physical V
    mov rbx, [r12 + 48]           ; block index
    mov rbp, [r12 + 56]           ; record metadata template

    test r15, r15
    jz .invalid_stack
    test r13, r13
    jz .invalid_stack
    test r14, r14
    jz .invalid_stack
    test rbp, rbp
    jz .invalid_stack
    cmp dword [r12 + 44], 0
    jne .invalid_stack

    ; All dimensions are explicit, nonzero and bounded by valid<=max_seq.
    mov eax, [r12 + 24]            ; layers
    test eax, eax
    jz .invalid_stack
    mov ecx, [r12 + 28]            ; KV heads
    test ecx, ecx
    jz .invalid_stack
    mov edx, [r12 + 32]            ; max_seq
    test edx, edx
    jz .invalid_stack
    mov esi, [r12 + 36]            ; head_dim
    test esi, esi
    jz .invalid_stack
    mov edi, [r12 + 40]            ; valid_positions
    test edi, edi
    jz .invalid_stack
    cmp edi, edx
    ja .invalid_stack

    ; Canonical vector bytes = valid_positions * head_dim * sizeof(FP32).
    mov eax, [r12 + 40]
    mov ecx, [r12 + 36]
    mul rcx
    test rdx, rdx
    jnz .overflow
    mov r10, 0x3fffffffffffffff
    cmp rax, r10
    ja .overflow
    shl rax, 2
    mov [rsp + VECTOR_OFF], rax

    ; Physical vector stride = max_seq * head_dim * sizeof(FP32).
    mov eax, [r12 + 32]
    mov ecx, [r12 + 36]
    mul rcx
    test rdx, rdx
    jnz .overflow
    cmp rax, r10
    ja .overflow
    shl rax, 2
    mov [rsp + STRIDE_OFF], rax

    ; Exact canonical tensor bytes and full physical tensor extent.
    mov eax, [r12 + 24]
    mov ecx, [r12 + 28]
    mul rcx
    test rdx, rdx
    jnz .overflow
    mul qword [rsp + VECTOR_OFF]
    test rdx, rdx
    jnz .overflow
    mov [rsp + TENSOR_OFF], rax
    mov r10, rax
    add rax, r10
    jc .overflow
    mov [rsp + TOTAL_OFF], rax

    mov eax, [r12 + 24]
    mov ecx, [r12 + 28]
    mul rcx
    test rdx, rdx
    jnz .overflow
    mul qword [rsp + STRIDE_OFF]
    test rdx, rdx
    jnz .overflow
    mov r10, rax                 ; physical extent per K or V

    ; Check every caller-owned pointer end before any memory access.
    mov rax, r15
    add rax, RECORD_BYTES
    jc .overflow
    mov rax, r13
    add rax, r10
    jc .overflow
    mov rax, r14
    add rax, r10
    jc .overflow
    mov rax, rbp
    add rax, 64
    jc .overflow

    ; offset = block_index * payload, and it must address a nonempty chunk.
    mov rax, rbx
    mov ecx, PAYLOAD_BYTES
    mul rcx
    test rdx, rdx
    jnz .overflow
    cmp rax, [rsp + TOTAL_OFF]
    jae .invalid_stack
    mov [rsp + LOGICAL_OFF], rax
    mov rdx, [rsp + TOTAL_OFF]
    sub rdx, rax
    cmp rdx, PAYLOAD_BYTES
    jbe .length_ready
    mov edx, PAYLOAD_BYTES
.length_ready:
    mov [rsp + LENGTH_OFF], rdx
    mov [rsp + REMAIN_OFF], rdx
    mov qword [rsp + COPIED_OFF], 0

    ; Copy metadata and increment its logical block ID with overflow checking.
    lea rdi, [rsp + META_OFF]
    mov rsi, rbp
    mov ecx, 7
    cld
    rep movsq
    mov rax, [rbp + 56]
    add rax, rbx
    jc .overflow
    mov [rsp + META_OFF + 56], rax

    ; Gather the virtual canonical K||V stream. For each logical vector,
    ; translate its valid-prefix offset to the larger physical max_seq stride.
.gather_loop:
    cmp qword [rsp + REMAIN_OFF], 0
    je .gather_done
    mov rax, [rsp + LOGICAL_OFF]
    cmp rax, [rsp + TENSOR_OFF]
    jae .select_v
    mov rsi, r13
    jmp .select_vector
.select_v:
    sub rax, [rsp + TENSOR_OFF]
    mov rsi, r14
.select_vector:
    xor edx, edx
    div qword [rsp + VECTOR_OFF] ; rax=vector index, rdx=within-vector offset
    mov [rsp + WITHIN_OFF], rdx
    mul qword [rsp + STRIDE_OFF]
    test rdx, rdx
    jnz .overflow
    add rax, [rsp + WITHIN_OFF]
    jc .overflow
    add rax, rsi
    jc .overflow
    mov rsi, rax

    mov rdx, [rsp + VECTOR_OFF]
    sub rdx, [rsp + WITHIN_OFF]
    cmp rdx, [rsp + REMAIN_OFF]
    jbe .segment_ready
    mov rdx, [rsp + REMAIN_OFF]
.segment_ready:
    mov rcx, rdx
    lea rdi, [rsp + STAGE_OFF]
    add rdi, [rsp + COPIED_OFF]
    rep movsb
    add [rsp + LOGICAL_OFF], rdx
    jc .overflow
    sub [rsp + REMAIN_OFF], rdx
    add [rsp + COPIED_OFF], rdx
    jc .overflow
    jmp .gather_loop

.gather_done:
    mov rdi, r15
    lea rsi, [rsp + STAGE_OFF]
    mov rdx, [rsp + LENGTH_OFF]
    lea rcx, [rsp + META_OFF]
    call flashkv_record_build
    test rax, rax
    js .return
    mov rax, [rsp + LENGTH_OFF]
    jmp .return

.invalid_stack:
    mov rax, -EINVAL
    jmp .return
.overflow:
    mov rax, -EOVERFLOW
.return:
    add rsp, 4168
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
