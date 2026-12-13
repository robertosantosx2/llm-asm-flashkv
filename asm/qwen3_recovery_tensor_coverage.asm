; Verify Qwen3 FAST_Q8=1 canonical K-then-V stream coverage from manifest + metadata.
; Both buffers must already have passed their respective codecs/gates; manifest
; validation is repeated here before any inventory fields are trusted.
;
; flashkv_qwen3_recovery_verify_tensor_coverage(
;   rdi=manifest, rsi=exact_manifest_bytes, rdx=validated_metadata[224])
; -> 0 or -errno. Enforces adapter/layout/element/endian identity, exact
;    geometry-derived byte count, contiguous logical IDs, and exact 3968-byte
;    chunk/tail lengths. No gaps, overlaps, omitted chunks, or extra bytes.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_manifest_validate
%endif
GLOBAL flashkv_qwen3_recovery_verify_tensor_coverage

%define EINVAL 22
%define EOVERFLOW 75
%define EBADMSG 74
%define ESTALE 116
%define META_BYTES 224
%define MANIFEST_HEADER 128
%define MANIFEST_ENTRY 24
%define PAYLOAD_BYTES 3968
%define ADAPTER_SCHEMA 1
%define KV_LAYOUT_FASTQ8_HEAD_MAJOR 1
%define ELEMENT_FP32 1
%define ENDIAN_LITTLE 1

SECTION .text
flashkv_qwen3_recovery_verify_tensor_coverage:
    test rdi, rdi
    jz .invalid
    test rsi, rsi
    jz .invalid
    cmp rsi, MANIFEST_HEADER + MANIFEST_ENTRY
    jb .invalid
    test rdx, rdx
    jz .invalid

    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                  ; align before manifest validator call
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx

    mov rdi, r12
    mov rsi, r13
    call flashkv_manifest_validate
    test rax, rax
    js .return

    ; Only the audited Qwen3 FAST_Q8=1, FP32, little-endian adapter is accepted.
    cmp dword [r14 + 144], ADAPTER_SCHEMA
    jne .stale
    cmp dword [r14 + 148], KV_LAYOUT_FASTQ8_HEAD_MAJOR
    jne .stale
    cmp dword [r14 + 152], ELEMENT_FP32
    jne .stale
    cmp dword [r14 + 156], ENDIAN_LITTLE
    jne .stale
    mov eax, [r14 + 144]
    cmp eax, [r12 + 72]
    jne .stale
    mov eax, [r14 + 152]
    cmp eax, [r12 + 76]
    jne .stale

    ; Validate the geometry fields and compute:
    ; total = 2 * layers * kv_heads * head_dim * chat_pos * sizeof(FP32).
    mov eax, [r14 + 160]
    test eax, eax
    jz .bad_manifest
    mov ebx, [r14 + 164]
    test ebx, ebx
    jz .bad_manifest
    mul rbx
    test rdx, rdx
    jnz .overflow
    mov ebx, [r14 + 168]
    test ebx, ebx
    jz .bad_manifest
    mul rbx
    test rdx, rdx
    jnz .overflow
    mov ebx, [r14 + 172]
    test ebx, ebx
    jz .bad_manifest
    mov r15d, [r14 + 176]
    test r15d, r15d
    jz .bad_manifest
    cmp r15d, ebx
    ja .bad_manifest
    mov ebx, r15d
    mul rbx
    test rdx, rdx
    jnz .overflow
    mov rbx, 0x1fffffffffffffff
    cmp rax, rbx
    ja .overflow
    shl rax, 3
    mov rbp, rax
    cmp rbp, [r12 + 80]
    jne .bad_manifest

    ; The canonical stream is split into consecutive 3968-byte chunks.
    ; The first logical ID is an opaque caller-selected base; all following
    ; IDs must be exactly base + index, matching qwen3_record_stream.
    mov ebx, [r12 + 96]
    test ebx, ebx
    jz .bad_manifest
    mov rax, rbp
    xor edx, edx
    mov ecx, PAYLOAD_BYTES
    div rcx
    test rdx, rdx
    jz .chunk_count_ready
    inc rax
.chunk_count_ready:
    cmp rax, rbx
    jne .bad_manifest

    mov r11, [r12 + MANIFEST_HEADER] ; logical ID base
    xor r9d, r9d                    ; entry index
    mov r10, rbp                    ; remaining canonical bytes
.coverage_loop:
    cmp r9d, ebx
    jae .coverage_done
    mov rax, r9
    imul rax, MANIFEST_ENTRY
    jo .overflow
    lea r8, [r12 + MANIFEST_HEADER + rax]

    mov rax, r11
    add rax, r9
    jc .overflow
    cmp [r8], rax
    jne .bad_manifest

    mov rdx, r10
    cmp rdx, PAYLOAD_BYTES
    jbe .tail_length
    mov edx, PAYLOAD_BYTES
.tail_length:
    mov eax, [r8 + 16]
    cmp rax, rdx
    jne .bad_manifest
    sub r10, rdx
    inc r9
    jmp .coverage_loop

.coverage_done:
    test r10, r10
    jnz .bad_manifest
    xor eax, eax
    jmp .return

.stale:
    mov rax, -ESTALE
    jmp .return
.bad_manifest:
    mov rax, -EBADMSG
    jmp .return
.overflow:
    mov rax, -EOVERFLOW
.return:
    add rsp, 8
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
