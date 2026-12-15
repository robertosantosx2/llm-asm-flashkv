; Frame the logical K||V stream directly from two separate physical spans.
; No full-size canonical stream copy is required. Handles a record that straddles
; the K-to-V boundary by gathering at most one 3968-byte payload on the stack.
;
; flashkv_qwen3_stream_build_record_parts(
;   rdi=record[4096], rsi=K_base, rdx=V_base, rcx=tensor_bytes,
;   r8=block_index, r9=metadata_template[64])
; -> payload length (1..3968) or negative errno.
;
; K and V each expose exactly tensor_bytes readable bytes. record and metadata
; must be caller-owned and must not alias either source span.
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
%define OFFSET_OFF 4040
%define K_COPY_OFF 4048

SECTION .text
flashkv_qwen3_stream_build_record_parts:
    test rdi, rdi
    jz .invalid
    test rsi, rsi
    jz .invalid
    test rdx, rdx
    jz .invalid
    test rcx, rcx
    jz .invalid
    test r9, r9
    jz .invalid

    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 4168                 ; stage + metadata + locals; 16-byte aligned

    mov r12, rdi                  ; output record
    mov r13, rsi                  ; K base
    mov r14, rdx                  ; V base
    mov r15, rcx                  ; bytes per tensor
    mov rbp, r8                   ; block index
    mov rbx, r9                   ; metadata template

    ; Prove all caller-provided ranges and total stream length cannot wrap.
    mov rax, r12
    add rax, RECORD_BYTES
    jc .overflow
    mov rax, r13
    add rax, r15
    jc .overflow
    mov rax, r14
    add rax, r15
    jc .overflow
    mov rax, rbx
    add rax, 64
    jc .overflow

    mov rax, r15
    add rax, r15
    jc .overflow
    mov [rsp + OFFSET_OFF], rax    ; total logical K||V bytes

    ; offset = block_index * payload, checked before any source access.
    mov rax, rbp
    mov ecx, PAYLOAD_BYTES
    mul rcx
    test rdx, rdx
    jnz .overflow
    cmp rax, [rsp + OFFSET_OFF]
    jae .invalid_stack
    mov [rsp + K_COPY_OFF], rax   ; logical stream offset

    ; payload_len = min(3968, total_bytes - offset).
    mov rdx, [rsp + OFFSET_OFF]
    sub rdx, rax
    cmp rdx, PAYLOAD_BYTES
    jbe .length_ready
    mov edx, PAYLOAD_BYTES
.length_ready:
    mov [rsp + LENGTH_OFF], rdx

    ; Copy metadata and derive this record's checked logical block ID.
    lea rdi, [rsp + META_OFF]
    mov rsi, rbx
    mov ecx, 7
    cld
    rep movsq
    mov rax, [rbx + 56]
    add rax, rbp
    jc .overflow
    mov [rsp + META_OFF + 56], rax

    ; Gather this logical stream window from K, V, or both.
    mov rax, [rsp + K_COPY_OFF]
    lea rdi, [rsp + STAGE_OFF]
    cmp rax, r15
    jae .from_v
    ; First segment is within K.
    mov rdx, r15
    sub rdx, rax                    ; K bytes remaining
    mov rcx, [rsp + LENGTH_OFF]
    cmp rcx, rdx
    jbe .copy_k_all
    mov [rsp + K_COPY_OFF], rdx     ; K segment length
    mov rsi, r13
    add rsi, rax
    mov rcx, rdx
    rep movsb
    ; The remainder begins at V byte zero.
    mov rax, [rsp + LENGTH_OFF]
    sub rax, [rsp + K_COPY_OFF]
    mov rcx, rax
    mov rsi, r14
    rep movsb
    jmp .gathered
.copy_k_all:
    mov rsi, r13
    add rsi, rax
    rep movsb
    jmp .gathered

.from_v:
    sub rax, r15
    mov rsi, r14
    add rsi, rax
    mov rcx, [rsp + LENGTH_OFF]
    rep movsb

.gathered:
    mov rdi, r12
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
