; Qwen3 recovery-manager candidate gate.
; Input candidate must be a 96-byte descriptor returned by the verified
; generic recovery scanner. The manifest must already have passed record
; verification. This helper re-binds descriptor identity to the manifest,
; parses the canonical manifest basename, derives the sidecar basename, and
; invokes the strict Qwen3 metadata gate.
;
; flashkv_qwen3_recovery_candidate_gate_at(
;   rdi=trusted_dirfd, rsi=candidate_descriptor[96],
;   rdx=validated_manifest_buffer, rcx=metadata_staging[224])
; -> 0 only when the canonical sidecar passes metadata validation and
;    session/generation/model-layout identity matches the manifest.
;
; No scanner ABI changes. Caller must ignore the candidate on any error.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_recovery_parse_name
EXTERN flashkv_recovery_verify_qwen3_metadata_at
%endif
GLOBAL flashkv_qwen3_recovery_candidate_gate_at

%define EINVAL 22
%define ESTALE 116
%define DESC_GENERATION 64
%define DESC_SESSION 72
%define DESC_NAME_BYTES 57
%define META_BYTES 224

SECTION .rodata
qwen3_recovery_hex_digits: db "0123456789abcdef"

SECTION .text
flashkv_qwen3_recovery_candidate_gate_at:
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
    push r15
    sub rsp, 104                 ; aligned call frame; identity[24], name[64]
    mov r12, rdi                 ; trusted dirfd
    mov r13, rsi                 ; candidate descriptor
    mov r14, rdx                 ; validated manifest
    mov r15, rcx                 ; metadata staging

    ; Parse and validate the descriptor's canonical manifest basename.
    mov rdi, r13
    mov esi, DESC_NAME_BYTES
    mov rdx, rsp
    call flashkv_recovery_parse_name
    test rax, rax
    js .return

    ; The parsed filename, scanner descriptor, and validated manifest must
    ; encode one identical immutable session/generation identity.
    mov rax, [rsp]
    cmp rax, [r13 + DESC_GENERATION]
    jne .stale
    cmp rax, [r14 + 16]
    jne .stale
    lea rdi, [rsp + 8]
    lea rsi, [r13 + DESC_SESSION]
    mov ecx, 16
    cld
    repe cmpsb
    jne .stale
    lea rdi, [rsp + 8]
    lea rsi, [r14 + 24]
    mov ecx, 16
    cld
    repe cmpsb
    jne .stale

    ; Build q3m-<session-id>-g-<generation>.meta in lowercase hex.
    lea rdi, [rsp + 32]
    mov dword [rdi], 0x2d6d3371 ; "q3m-" little endian
    add rdi, 4
    lea rsi, [r13 + DESC_SESSION]
    lea r10, [rel qwen3_recovery_hex_digits]
    mov ecx, 16
.session_hex:
    movzx eax, byte [rsi]
    mov edx, eax
    shr eax, 4
    and edx, 0x0f
    mov al, [r10 + rax]
    mov [rdi], al
    mov al, [r10 + rdx]
    mov [rdi + 1], al
    add rdi, 2
    inc rsi
    loop .session_hex

    mov dword [rdi], 0x672d       ; "-g" plus NUL temporarily
    mov byte [rdi + 2], '-'
    add rdi, 3
    mov rdx, [r13 + DESC_GENERATION]
    bswap rdx
    mov ecx, 8
.generation_hex:
    movzx eax, dl
    mov ebx, eax
    shr eax, 4
    and ebx, 0x0f
    mov al, [r10 + rax]
    mov [rdi], al
    mov al, [r10 + rbx]
    mov [rdi + 1], al
    add rdi, 2
    shr rdx, 8
    loop .generation_hex

    mov dword [rdi], 0x74656d2e ; ".met"
    mov byte [rdi + 4], 'a'
    mov byte [rdi + 5], 0

    ; The gate validates exact sidecar length, codec semantics/CRC, and the
    ; model-layout fingerprint in addition to session and generation.
    lea rsi, [rsp + 32]
    mov rdi, r12
    mov rdx, r14
    mov rcx, r15
    call flashkv_recovery_verify_qwen3_metadata_at
    jmp .return

.stale:
    mov rax, -ESTALE
.return:
    add rsp, 104
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.bad:
    mov rax, -EINVAL
    ret
