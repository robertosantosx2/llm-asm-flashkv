; Bounded caller-owned catalog for fully verified restart candidates.
; State (40 bytes): entries*, capacity, count, conflicted_session_count, reserved.
; Entry (96 bytes): basename[58], pad[6], session_id[16], generation u64,
;                   flags u32 (bit 0 = session has multiple generations), reserved u32.
; Candidate input is the 82-byte output of flashkv_manifest_enum_next:
;                   basename[58], decoded identity[24].
; init(rdi=state, rsi=entries, rdx=capacity) -> 0 or -EINVAL.
; add(rdi=state, rsi=verified_candidate) -> 0 inserted, 1 inserted/conflict,
;      -EEXIST duplicate session+generation, -ENOSPC full, -errno otherwise.
; This catalog reports; it never chooses a generation or restores KV.

BITS 64
DEFAULT REL
GLOBAL flashkv_recovery_catalog_init
GLOBAL flashkv_recovery_catalog_add

%define EINVAL 22
%define EEXIST 17
%define ENOSPC 28
%define EBADMSG 74
%define ESTALE 116
%define CATALOG_MAX_ENTRIES 1048576
%define CATALOG_STATE_BYTES 40
%define CATALOG_ENTRY_BYTES 96
%define CATALOG_FLAG_CONFLICT 1

SECTION .text
flashkv_recovery_catalog_init:
    test    rdi, rdi
    jz      .init_invalid
    test    rsi, rsi
    jz      .init_invalid
    test    rdx, rdx
    jz      .init_invalid
    cmp     rdx, CATALOG_MAX_ENTRIES
    ja      .init_invalid
    mov     r8, rdi
    xor     eax, eax
    mov     rcx, CATALOG_STATE_BYTES / 8
    rep stosq
    mov     [r8], rsi
    mov     [r8 + 8], rdx
    xor     eax, eax
    ret
.init_invalid:
    mov     rax, -EINVAL
    ret

flashkv_recovery_catalog_add:
    test    rdi, rdi
    jz      .add_invalid
    test    rsi, rsi
    jz      .add_invalid
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 40
    mov     r12, rdi                ; state
    mov     r13, rsi                ; candidate
    mov     r14, [r12]              ; entries
    mov     r15, [r12 + 8]           ; capacity
    mov     rbp, [r12 + 16]          ; count
    test    r14, r14
    jz      .add_invalid_stack
    test    r15, r15
    jz      .add_invalid_stack
    cmp     r15, CATALOG_MAX_ENTRIES
    ja      .add_invalid_stack
    cmp     rbp, r15
    ja      .add_corrupt
    cmp     qword [r12 + 24], rbp
    ja      .add_corrupt

    ; Independently parse the basename and require its decoded identity to
    ; match the candidate's identity bytes before storing anything.
    mov     rdi, r13
    mov     rsi, rsp
    call    flashkv_manifest_name_parse
    test    rax, rax
    js      .add_bad_candidate
    lea     rsi, [r13 + 58]
    mov     rdi, rsp
    mov     ecx, 24
    repe cmpsb
    jne     .add_stale

    xor     ebx, ebx                ; index
    xor     r11d, r11d              ; this insertion creates/extends a conflict
    xor     r9d, r9d                ; an earlier entry already counted this session
.scan:
    cmp     rbx, rbp
    jae     .append
    mov     rax, rbx
    imul    rax, CATALOG_ENTRY_BYTES
    lea     r10, [r14 + rax]
    ; Session ID equality.
    lea     rdi, [r10 + 64]
    lea     rsi, [rsp]
    mov     ecx, 16
    repe cmpsb
    jne     .scan_next
    ; Same session: exact generation duplicates are rejected.
    mov     rax, [r10 + 80]
    cmp     rax, [rsp + 16]
    je      .add_duplicate
    ; A different generation means this session is conflicted.
    mov     r11d, 1
    test    dword [r10 + 88], CATALOG_FLAG_CONFLICT
    jz      .scan_next
    mov     r9d, 1
.scan_next:
    inc     rbx
    jmp     .scan

 .append:
    cmp     rbp, r15
    jae     .add_full
    ; Only mutate prior entries after capacity and duplicate checks pass.
    test    r11d, r11d
    jz      .append_new
    xor     ebx, ebx
.mark_prior:
    cmp     rbx, rbp
    jae     .append_new
    mov     rax, rbx
    imul    rax, CATALOG_ENTRY_BYTES
    lea     r10, [r14 + rax]
    lea     rdi, [r10 + 64]
    lea     rsi, [rsp]
    mov     ecx, 16
    repe cmpsb
    jne     .mark_next
    mov     dword [r10 + 88], CATALOG_FLAG_CONFLICT
.mark_next:
    inc     rbx
    jmp     .mark_prior
.append_new:
    mov     rax, rbp
    imul    rax, CATALOG_ENTRY_BYTES
    lea     r10, [r14 + rax]
    ; Zero the entry, then copy the canonical name and decoded identity.
    push    r10
    mov     rdi, r10
    xor     eax, eax
    mov     ecx, CATALOG_ENTRY_BYTES / 8
    rep stosq
    pop     r10
    mov     rdi, r10
    mov     rsi, r13
    mov     ecx, 58
    rep movsb
    lea     rdi, [r10 + 64]
    lea     rsi, [rsp]
    mov     ecx, 24
    rep movsb
    test    r11d, r11d
    jz      .append_count
    mov     dword [r10 + 88], CATALOG_FLAG_CONFLICT
    test    r9d, r9d
    jnz     .append_count
    inc     qword [r12 + 24]        ; count each conflicted session once
.append_count:
    inc     qword [r12 + 16]
    mov     eax, r11d
    jmp     .add_return
.add_duplicate:
    mov     rax, -EEXIST
    jmp     .add_return
.add_full:
    mov     rax, -ENOSPC
    jmp     .add_return
.add_stale:
    mov     rax, -ESTALE
    jmp     .add_return
.add_bad_candidate:
    mov     rax, -EBADMSG
    jmp     .add_return
.add_corrupt:
    mov     rax, -EBADMSG
    jmp     .add_return
.add_invalid_stack:
    mov     rax, -EINVAL
.add_return:
    add     rsp, 40
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.add_invalid:
    mov     rax, -EINVAL
    ret
