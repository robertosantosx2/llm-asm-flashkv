; Qwen3 canonical KV byte stream -> FlashKV v1 record framing.
; Pure in-memory framing; caller persists and publishes the records.
; flashkv_qwen3_stream_build_record(rdi=record[4096], rsi=stream,
;   rdx=stream_bytes, rcx=block_index, r8=metadata[64])
; -> payload length (1..3968) or negative errno.
; metadata: generation, session_id[16], fingerprint[32], logical_id_base.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_record_build
%endif
GLOBAL flashkv_qwen3_stream_build_record
%define EINVAL 22
%define EOVERFLOW 75
%define PAYLOAD_BYTES 3968
SECTION .text
flashkv_qwen3_stream_build_record:
    test rdi,rdi
    jz .invalid
    test rsi,rsi
    jz .invalid
    test rdx,rdx
    jz .invalid
    test r8,r8
    jz .invalid
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp,80
    mov r12,rdi
    mov r13,rsi
    mov r14,rdx
    mov r15,rcx
    mov rbx,r8
    ; Check writable record and readable metadata pointer extents.
    mov rax,r12
    add rax,4096
    jc .overflow
    mov rax,rbx
    add rax,64
    jc .overflow
    cmp qword [rbx],0
    je .invalid_stack
    mov rax,r13
    add rax,r14
    jc .overflow
    mov rax,r15
    mov ecx,PAYLOAD_BYTES
    mul rcx
    test rdx,rdx
    jnz .overflow
    cmp rax,r14
    jae .invalid_stack
    mov [rsp+64],rax
    mov rdx,r14
    sub rdx,rax
    cmp rdx,PAYLOAD_BYTES
    jbe .length_ready
    mov edx,PAYLOAD_BYTES
.length_ready:
    mov [rsp+72],rdx
    mov rsi,rbx
    mov rdi,rsp
    mov ecx,7
    rep movsq
    mov rax,[rbx+56]
    add rax,r15
    jc .overflow
    mov [rsp+64],rax
    mov rax,r15
    mov ecx,PAYLOAD_BYTES
    mul rcx
    lea rsi,[r13+rax]
    mov rdi,r12
    mov rdx,[rsp+72]
    mov rcx,rsp
    call flashkv_record_build
    test rax,rax
    js .return
    mov rax,[rsp+72]
    jmp .return
.invalid_stack:
    mov rax,-EINVAL
    jmp .return
.overflow:
    mov rax,-EOVERFLOW
.return:
    add rsp,80
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.invalid:
    mov rax,-EINVAL
    ret
