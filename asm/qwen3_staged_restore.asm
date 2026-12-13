; Reconstruct a validated Qwen3 canonical K-then-V byte stream into private staging.
; No live runtime pointers or state are published by this function.
;
; Config (96 bytes):
;  +0 data_fd, +8 slot_count, +16 file_limit, +24 manifest,
;  +32 manifest_bytes, +40 validated_metadata[224],
;  +48 record_scratch[4096], +56 slot_bitmap, +64 bitmap_bytes,
;  +72 private_staging, +80 staging_capacity, +88 out_bytes pointer.
;
; flashkv_qwen3_restore_stream_at(rdi=restore_config[96])
; -> total reconstructed bytes or negative errno. out_bytes is reset to zero
;    before work and written only after every record has been loaded, validated,
;    identity-matched, length-checked and copied in canonical logical-ID order.
; On any failure, private staging may contain a partial prefix and MUST be
; discarded; the live runtime is never touched.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_manifest_validate
EXTERN flashkv_manifest_verify_records
EXTERN flashkv_qwen3_recovery_verify_tensor_coverage
EXTERN flashkv_record_load
EXTERN flashkv_record_matches
%endif
GLOBAL flashkv_qwen3_restore_stream_at

%define EINVAL 22
%define EOVERFLOW 75
%define EBADMSG 74
%define ENOSPC 28
%define RECORD_BYTES 4096
%define RECORD_HEADER 128
%define MANIFEST_HEADER 128
%define MANIFEST_ENTRY 24
%define META_BYTES 224

SECTION .text
flashkv_qwen3_restore_stream_at:
    test rdi, rdi
    jz .invalid
    cmp qword [rdi + 88], 0
    je .invalid
    mov r12, rdi
    mov rax, [r12 + 88]
    mov qword [rax], 0           ; never expose a partial byte count

    ; Validate every required pointer/extent before calling any subsystem.
    cmp qword [r12 + 0], 0
    js .invalid_out
    cmp qword [r12 + 8], 0
    je .invalid_out
    cmp qword [r12 + 16], 0
    je .invalid_out
    cmp qword [r12 + 24], 0
    je .invalid_out
    cmp qword [r12 + 32], 0
    je .invalid_out
    cmp qword [r12 + 40], 0
    je .invalid_out
    cmp qword [r12 + 48], 0
    je .invalid_out
    cmp qword [r12 + 56], 0
    je .invalid_out
    cmp qword [r12 + 64], 0
    je .invalid_out
    cmp qword [r12 + 72], 0
    je .invalid_out
    cmp qword [r12 + 80], 0
    je .invalid_out

    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 88                  ; metadata descriptor[64], entry ptr, offsets
    mov r12, rdi                 ; config
    mov r13, [r12 + 24]          ; manifest
    mov r14, [r12 + 40]          ; validated metadata
    mov r15, [r12 + 48]          ; record scratch
    mov rbx, [r12 + 72]          ; private staging

    ; Revalidate the manifest and the Qwen3 geometry/stream coverage.
    mov rdi, r13
    mov rsi, [r12 + 32]
    call flashkv_manifest_validate
    test rax, rax
    js .return
    mov rbp, [r13 + 80]          ; exact canonical stream byte count
    test rbp, rbp
    jz .bad_manifest
    cmp rbp, [r12 + 80]
    ja .no_space

    mov rdi, r13
    mov rsi, [r12 + 32]
    mov rdx, r14
    call flashkv_qwen3_recovery_verify_tensor_coverage
    test rax, rax
    jnz .return

    ; Check the active staging range and scratch record do not overlap.
    mov rax, r15
    add rax, RECORD_BYTES
    jc .overflow
    mov rdx, rbx
    add rdx, rbp
    jc .overflow
    cmp rbx, rax
    jae .ranges_disjoint
    cmp r15, rdx
    jae .ranges_disjoint
    jmp .invalid_stack
.ranges_disjoint:

    ; Revalidate physical-slot bounds/uniqueness and every record before copy.
    sub rsp, 16
    mov rax, [r12 + 56]
    mov [rsp], rax
    mov rax, [r12 + 64]
    mov [rsp + 8], rax
    mov rdi, [r12 + 0]
    mov rsi, r13
    mov rdx, [r12 + 32]
    mov rcx, [r12 + 8]
    mov r8, [r12 + 16]
    mov r9, r15
    call flashkv_manifest_verify_records
    add rsp, 16
    test rax, rax
    js .return

    ; Build the immutable record identity descriptor prefix once.
    mov rax, [r13 + 16]
    mov [rsp], rax
    lea rdi, [rsp + 8]
    lea rsi, [r13 + 24]
    mov ecx, 56
    cld
    rep movsb

    mov qword [rsp + 72], 0      ; bytes written
    mov qword [rsp + 80], 0      ; entry index
.restore_loop:
    mov rax, [r13 + 96]
    cmp [rsp + 80], rax
    jae .restore_done

    mov rax, [rsp + 80]
    imul rax, MANIFEST_ENTRY
    jo .overflow
    lea r8, [r13 + MANIFEST_HEADER + rax]
    mov [rsp + 64], r8

    ; The manifest verifier has checked slot bounds; check again before offset.
    mov rax, [r8 + 8]
    cmp rax, [r12 + 8]
    jae .bad_manifest
    mov rdx, 0x000fffffffffffff
    cmp rax, rdx
    ja .overflow
    shl rax, 12
    mov rdi, [r12 + 0]
    mov rsi, r15
    mov rdx, rax
    mov rcx, [r12 + 16]
    call flashkv_record_load
    test rax, rax
    js .return

    ; Bind this freshly loaded record to generation/session/fingerprint/logical ID.
    mov r8, [rsp + 64]
    mov rax, [r8]
    mov [rsp + 56], rax
    mov rdi, r15
    lea rsi, [rsp]
    call flashkv_record_matches
    test rax, rax
    js .return

    ; Payload length must match the exact manifest entry before staging copy.
    mov r8, [rsp + 64]
    mov eax, [r8 + 16]
    cmp eax, [r15 + 80]
    jne .bad_manifest

    ; Append only the verified payload bytes; padding never enters the stream.
    mov rdi, rbx
    add rdi, [rsp + 72]
    jc .overflow
    lea rsi, [r15 + RECORD_HEADER]
    mov ecx, [r8 + 16]
    cld
    rep movsb
    mov r8, [rsp + 64]
    mov eax, [r8 + 16]
    add [rsp + 72], rax
    jc .overflow
    inc qword [rsp + 80]
    jmp .restore_loop

.restore_done:
    cmp [rsp + 72], rbp
    jne .bad_manifest
    mov rax, [r12 + 88]
    mov [rax], rbp
    mov rax, rbp
    jmp .return

.bad_manifest:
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
    add rsp, 88
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

.invalid_out:
    mov rax, [r12 + 88]
    mov qword [rax], 0
.invalid:
    mov rax, -EINVAL
    ret
