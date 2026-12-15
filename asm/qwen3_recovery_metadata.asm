; Recovery gate for a manifest candidate's Qwen3 metadata sidecar.
; Caller must pass a manifest buffer that has already passed
; flashkv_manifest_validate and whose filename identity was checked.
;
; flashkv_recovery_verify_qwen3_metadata_at(
;   rdi=trusted_dirfd, rsi=metadata_basename,
;   rdx=validated_manifest_buffer, rcx=metadata_staging[224])
; -> 0 only when the exact-size sidecar passes CRC/semantic validation and
;    session ID, generation and model/layout fingerprint match the manifest.
; Missing/corrupt/incompatible metadata is a recovery error, never a cache miss.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_qwen3_metadata_load_at
%endif
GLOBAL flashkv_recovery_verify_qwen3_metadata_at

%define EINVAL 22
%define ESTALE 116
%define META_BYTES 224

SECTION .text
flashkv_recovery_verify_qwen3_metadata_at:
    test rdi, rdi
    js .bad
    test rsi, rsi
    jz .bad
    test rdx, rdx
    jz .bad
    test rcx, rcx
    jz .bad
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov rbx, rcx

    ; The sidecar loader validates regular-file type, exact length, CRC and
    ; every metadata ABI invariant before publishing into caller staging.
    mov rdi, r12
    mov rsi, r13
    mov rdx, rbx
    mov ecx, META_BYTES
    call flashkv_qwen3_metadata_load_at
    cmp rax, META_BYTES
    jne .return

    ; Manifest v1 header offsets: generation +16, session +24,
    ; model/layout fingerprint +40. Metadata v1 uses +40, +24 and +48.
    mov rax, [rbx+40]
    cmp rax, [r14+16]
    jne .stale
    lea rdi, [rbx+24]
    lea rsi, [r14+24]
    mov ecx, 16
    cld
    repe cmpsb
    jne .stale
    lea rdi, [rbx+48]
    lea rsi, [r14+40]
    mov ecx, 32
    cld
    repe cmpsb
    jne .stale
    xor eax, eax
.return:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.stale:
    mov rax, -ESTALE
    jmp .return
.bad:
    mov rax, -EINVAL
    ret
