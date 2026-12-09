; One-step restart candidate pipeline: enumerate -> load/validate manifest ->
; verify every referenced KV record. Caller owns every buffer and descriptor.
;
; flashkv_recovery_next_verified(
;   rdi=enum_state[48], rsi=enum_output[82], rdx=manifest_buffer,
;   rcx=manifest_capacity, r8=record_scratch[4096], r9=slot_bitmap,
;   [rsp+8]=bitmap_bytes, [rsp+16]=data_fd, [rsp+24]=slot_count,
;   [rsp+32]=file_limit)
; Returns 1 for one fully verified candidate, 0 at directory EOF, or -errno.
; It intentionally stops on any malformed canonical candidate or record fault;
; it never silently skips a damaged generation in favor of an older one.

BITS 64
DEFAULT REL
GLOBAL flashkv_recovery_next_verified

%define EINVAL 22

SECTION .text
flashkv_recovery_next_verified:
    test    rdi, rdi
    jz      .pipeline_invalid
    test    rsi, rsi
    jz      .pipeline_invalid
    test    rdx, rdx
    jz      .pipeline_invalid
    test    rcx, rcx
    jz      .pipeline_invalid
    test    r8, r8
    jz      .pipeline_invalid
    test    r9, r9
    jz      .pipeline_invalid

    mov     r10, [rsp + 8]          ; bitmap bytes
    mov     r11, [rsp + 16]         ; data fd
    mov     rax, [rsp + 24]         ; slot count
    mov     rcx, [rsp + 32]         ; file limit

    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 40                 ; locals, aligned for calls

    mov     r12, rdi                ; enumeration state
    mov     r13, rsi                ; enumeration output
    mov     r14, rdx                ; manifest buffer
    mov     r15, rcx                ; manifest capacity
    mov     rbx, r8                 ; record scratch
    mov     rbp, r9                 ; slot bitmap
    mov     [rsp], r10              ; bitmap bytes
    mov     [rsp + 8], r11          ; data fd
    mov     [rsp + 16], rax         ; slot count
    mov     [rsp + 24], rcx         ; file limit

    ; Obtain one canonical candidate; EOF and errors propagate unchanged.
    mov     rdi, r12
    mov     rsi, r13
    call    flashkv_manifest_enum_next
    test    rax, rax
    jle     .pipeline_return

    ; Load bounded manifest and require filename/header identity agreement.
    mov     rdi, [r12]              ; trusted manifest directory fd
    mov     rsi, r13                ; canonical basename
    mov     rdx, r14                ; caller manifest buffer
    mov     rcx, r15                ; capacity
    lea     r8, [r13 + 58]          ; decoded filename identity
    call    flashkv_manifest_load_named_at
    test    rax, rax
    js      .pipeline_return
    mov     [rsp + 32], rax         ; exact manifest byte length

    ; Verify every physical record against the manifest inventory.
    mov     rdi, [rsp + 8]          ; data fd
    mov     rsi, r14
    mov     rdx, [rsp + 32]         ; manifest bytes
    mov     rcx, rbx                ; scratch record
    mov     r8, rbp                 ; slot bitmap
    mov     r9, [rsp + 16]          ; slot count
    mov     r10, [rsp]              ; bitmap bytes
    mov     r11, [rsp + 24]         ; file limit
    push    r10                     ; verifier arg 8: bitmap bytes
    push    r11                     ; verifier arg 7: file limit
    call    flashkv_manifest_records_verify
    add     rsp, 16
    test    rax, rax
    js      .pipeline_return
    mov     eax, 1
.pipeline_return:
    add     rsp, 40
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.pipeline_invalid:
    mov     rax, -EINVAL
    ret
