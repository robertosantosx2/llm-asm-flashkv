; Qwen3 session metadata envelope v1 codec.
; The caller-owned field block uses the exact 224-byte wire layout described
; in docs/QWEN3_SESSION_METADATA_CODEC_ABI_V1.md. All integers are little-endian.
;
; encode(rdi=canonical_fields, rsi=dst, rdx=capacity, rcx=out_bytes)
; decode(rdi=src, rsi=exact_bytes, rdx=dst_fields)
; matches(rdi=decoded_fields, rsi=expected_wire_identity)
; expected identity uses the same offsets as the envelope.
;
; Encode ignores the input CRC field and recomputes it. All other fixed header
; fields must already contain the v1 constants. Failures never publish output.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_crc32c
%endif
GLOBAL flashkv_qwen3_metadata_encode
GLOBAL flashkv_qwen3_metadata_decode
GLOBAL flashkv_qwen3_metadata_matches

%define EINVAL 22
%define ENOSPC 28
%define EBADMSG 74
%define ESTALE 116
%define META_BYTES 224
%define META_MAGIC 0x314d533351564b46 ; bytes "FKVQ3SM1"

SECTION .text

; Internal validator: rdi=buffer, esi=length, edx=check_crc.
; Returns 0 or negative errno. Clobbers caller-saved registers only.
flashkv_qwen3_metadata_validate_internal:
    test rdi, rdi
    jz .bad
    cmp esi, META_BYTES
    jne .bad
    mov rax, META_MAGIC
    cmp qword [rdi], rax
    jne .corrupt
    cmp word [rdi+8], 1
    jne .corrupt
    cmp word [rdi+10], 0
    jne .corrupt
    cmp word [rdi+12], META_BYTES
    jne .corrupt
    cmp word [rdi+14], META_BYTES
    jne .corrupt
    cmp dword [rdi+16], 0
    jne .corrupt
    ; Session ID, generation, fingerprint, model and tokenizer digests nonzero.
    lea r8, [rdi+24]
    mov ecx, 16
    sub rsp, 8
    sub rsp, 8
    call .any_nonzero
    add rsp, 8
    add rsp, 8
    test eax, eax
    jz .corrupt
    cmp qword [rdi+40], 0
    je .corrupt
    lea r8, [rdi+48]
    mov ecx, 32
    sub rsp, 8
    call .any_nonzero
    add rsp, 8
    test eax, eax
    jz .corrupt
    lea r8, [rdi+80]
    mov ecx, 32
    sub rsp, 8
    call .any_nonzero
    add rsp, 8
    test eax, eax
    jz .corrupt
    lea r8, [rdi+112]
    mov ecx, 32
    sub rsp, 8
    call .any_nonzero
    add rsp, 8
    test eax, eax
    jz .corrupt
    cmp dword [rdi+144], 1
    jne .corrupt
    cmp dword [rdi+148], 1
    jne .corrupt
    cmp dword [rdi+152], 1
    jne .corrupt
    cmp dword [rdi+156], 1
    jne .corrupt
    cmp dword [rdi+160], 0
    je .corrupt
    cmp dword [rdi+164], 0
    je .corrupt
    cmp dword [rdi+168], 0
    je .corrupt
    cmp dword [rdi+172], 0
    je .corrupt
    mov eax, [rdi+176]
    test eax, eax
    jz .corrupt
    cmp eax, [rdi+172]
    ja .corrupt
    cmp dword [rdi+180], 0
    je .corrupt
    mov eax, [rdi+184]
    test eax, 0xfffffff8
    jnz .corrupt
    test eax, 1
    jz .corrupt
    ; Temperature must be finite. Any finite value <= 0 is greedy.
    mov eax, [rdi+188]
    mov ecx, eax
    and ecx, 0x7f800000
    cmp ecx, 0x7f800000
    je .corrupt
    mov ecx, eax
    and ecx, 0x7fffffff
    test eax, 0x80000000
    jnz .temp_greedy
    test ecx, ecx
    jz .temp_greedy
    ; Positive temperature => sampling mode 1.
    cmp dword [rdi+196], 1
    jne .corrupt
    jmp .top_p
.temp_greedy:
    cmp dword [rdi+196], 0
    jne .corrupt
.top_p:
    ; top_p is finite, strictly positive, and <= +1.0f.
    mov eax, [rdi+192]
    test eax, 0x80000000
    jnz .corrupt
    test eax, eax
    jz .corrupt
    mov ecx, eax
    and ecx, 0x7f800000
    cmp ecx, 0x7f800000
    je .corrupt
    cmp eax, 0x3f800000
    ja .corrupt
    cmp dword [rdi+200], 1
    jne .corrupt
    cmp qword [rdi+204], 0
    je .corrupt
    lea r8, [rdi+212]
    mov ecx, 12
.reserved_loop:
    cmp byte [r8], 0
    jne .corrupt
    inc r8
    loop .reserved_loop
    test edx, edx
    jz .valid
    ; CRC-32C over [0,224) with CRC field logically zeroed.
    ; Avoid mutating caller bytes: compute the two surrounding ranges and
    ; combine through a bounded local copy in the public decode path instead.
    ; Here use the canonical rule via a 224-byte stack scratch copy.
    push rbx
    push r12
    sub rsp, 232
    mov r12, rdi
    mov rdi, rsp
    mov rsi, r12
    mov ecx, META_BYTES
    rep movsb
    mov dword [rsp+20], 0
    mov rdi, rsp
    mov esi, META_BYTES
    call flashkv_crc32c
    cmp eax, [r12+20]
    jne .crc_fail
    add rsp, 232
    pop r12
    pop rbx
.valid:
    xor eax, eax
    ret
.crc_fail:
    add rsp, 232
    pop r12
    pop rbx
.corrupt:
    mov eax, -EBADMSG
    ret
.bad:
    mov eax, -EINVAL
    ret

.any_nonzero:
    xor eax, eax
.nz_loop:
    cmp byte [r8], 0
    jne .nz_yes
    inc r8
    loop .nz_loop
    ret
.nz_yes:
    mov eax, 1
    ret

flashkv_qwen3_metadata_encode:
    test rdi, rdi
    jz .encode_bad
    test rsi, rsi
    jz .encode_bad
    test rcx, rcx
    jz .encode_bad
    cmp rdx, META_BYTES
    jb .encode_space
    push rbx
    push r12
    push r13
    sub rsp, 16
    mov r12, rdi
    mov r13, rsi
    mov rbx, rcx
    ; Validate fields while ignoring the source CRC.
    mov rdi, r12
    mov esi, META_BYTES
    xor edx, edx
    call flashkv_qwen3_metadata_validate_internal
    test eax, eax
    jnz .encode_return
    ; Copy full envelope, zero CRC, calculate canonical checksum.
    mov rdi, r13
    mov rsi, r12
    mov ecx, META_BYTES
    cld
    rep movsb
    mov dword [r13+20], 0
    mov rdi, r13
    mov esi, META_BYTES
    call flashkv_crc32c
    mov [r13+20], eax
    mov qword [rbx], META_BYTES
    xor eax, eax
.encode_return:
    add rsp, 16
    pop r13
    pop r12
    pop rbx
    ret
.encode_space:
    mov eax, -ENOSPC
    ret
.encode_bad:
    mov eax, -EINVAL
    ret

flashkv_qwen3_metadata_decode:
    test rdi, rdi
    jz .decode_bad
    test rdx, rdx
    jz .decode_bad
    cmp rsi, META_BYTES
    jne .decode_bad
    push rbx
    push r12
    push r13
    sub rsp, 8
    mov r12, rdi
    mov r13, rdx
    mov rdi, r12
    mov esi, META_BYTES
    mov edx, 1
    call flashkv_qwen3_metadata_validate_internal
    test eax, eax
    jnz .decode_return
    mov rdi, r13
    mov rsi, r12
    mov ecx, META_BYTES
    cld
    rep movsb
    xor eax, eax
.decode_return:
    add rsp, 8
    pop r13
    pop r12
    pop rbx
    ret
.decode_bad:
    mov eax, -EINVAL
    ret

flashkv_qwen3_metadata_matches:
    test rdi, rdi
    jz .matches_bad
    test rsi, rsi
    jz .matches_bad
    ; Compare session ID, generation, and model/layout fingerprint.
    mov rax, [rdi+40]
    cmp rax, [rsi+40]
    jne .matches_stale
    lea rdi, [rdi+24]
    lea rsi, [rsi+24]
    mov ecx, 56
    cld
    repe cmpsb
    jne .matches_stale
    xor eax, eax
    ret
.matches_stale:
    mov eax, -ESTALE
    ret
.matches_bad:
    mov eax, -EINVAL
    ret
