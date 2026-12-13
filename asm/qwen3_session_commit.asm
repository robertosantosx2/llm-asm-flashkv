; Qwen3 metadata + KV manifest commit ordering helper.
;
; flashkv_qwen3_session_commit_at(rdi=descriptor) -> 0 or negative errno.
; Descriptor (72 bytes):
;   +0  dirfd                 qword, trusted directory fd
;   +8  metadata_temp_name    pointer to basename
;   +16 metadata_final_name   pointer to basename
;   +24 metadata_envelope     pointer to 224-byte wire envelope
;   +32 metadata_bytes        qword, must be 224
;   +40 manifest_temp_name    pointer to basename
;   +48 manifest_final_name   pointer to basename
;   +56 manifest_buffer       pointer to validated manifest bytes
;   +64 manifest_bytes        qword
;
; Validates both objects and cross-binds session/generation/fingerprint before
; any file creation. Publishes metadata sidecar first and KV manifest last.
; A sidecar may remain orphaned if manifest publication fails; never remove it
; here because a post-rename manifest error may be indeterminate.
; Caller retains source KV unless this routine returns exactly zero.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_qwen3_metadata_decode
EXTERN flashkv_qwen3_metadata_matches
EXTERN flashkv_qwen3_metadata_publish_at
EXTERN flashkv_manifest_validate
EXTERN flashkv_manifest_publish_at
%endif
GLOBAL flashkv_qwen3_session_commit_at

%define EINVAL 22
%define ESTALE 116
%define META_BYTES 224

SECTION .text
flashkv_qwen3_session_commit_at:
    test rdi, rdi
    jz .commit_invalid
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 512
    mov r12, rdi
    mov r13, [r12]
    test r13, r13
    js .commit_invalid_stack
    mov r14, [r12+24]
    test r14, r14
    jz .commit_invalid_stack
    cmp qword [r12+32], META_BYTES
    jne .commit_invalid_stack
    mov r15, [r12+56]
    test r15, r15
    jz .commit_invalid_stack
    mov rbx, [r12+64]
    test rbx, rbx
    jz .commit_invalid_stack

    ; Validate the metadata envelope into private scratch.
    mov rdi, r14
    mov rsi, [r12+32]
    lea rdx, [rsp+32]
    call flashkv_qwen3_metadata_decode
    test rax, rax
    js .commit_return

    ; Validate manifest v1 before creating any sidecar.
    mov rdi, r15
    mov rsi, rbx
    call flashkv_manifest_validate
    test rax, rax
    js .commit_return

    ; Build a wire-shaped expected identity from manifest v1:
    ; manifest +16 generation, +24 session ID, +40 model/layout fingerprint.
    lea rdi, [rsp+256]
    xor eax, eax
    mov ecx, META_BYTES
    cld
    rep stosb
    lea rdi, [rsp+280]             ; expected +24 session_id
    lea rsi, [r15+24]
    mov ecx, 16
    cld
    rep movsb
    mov rax, [r15+16]
    mov [rsp+296], rax             ; expected +40 generation
    lea rdi, [rsp+304]             ; expected +48 fingerprint
    lea rsi, [r15+40]
    mov ecx, 32
    cld
    rep movsb

    mov rdi, rsp
    add rdi, 32                    ; decoded metadata
    lea rsi, [rsp+256]             ; expected identity
    call flashkv_qwen3_metadata_matches
    test rax, rax
    js .commit_return

    ; First durable object: metadata sidecar.
    mov rdi, r13
    mov rsi, [r12+8]
    mov rdx, [r12+16]
    mov rcx, r14
    mov r8, [r12+32]
    call flashkv_qwen3_metadata_publish_at
    test rax, rax
    js .commit_return

    ; Final commit marker: publish the KV manifest only after sidecar success.
    mov rdi, r13
    mov rsi, [r12+40]
    mov rdx, [r12+48]
    mov rcx, r15
    mov r8, rbx
    call flashkv_manifest_publish_at
    jmp .commit_return

.commit_invalid_stack:
    mov rax, -EINVAL
.commit_return:
    add rsp, 512
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.commit_invalid:
    mov rax, -EINVAL
    ret
