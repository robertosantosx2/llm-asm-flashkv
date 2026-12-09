; Bounded, read-only restart-recovery primitives.
; Pure x86-64 NASM; caller owns all buffers and the trusted directory fd.
;
; flashkv_recovery_getdents(rdi=dirfd,rsi=buffer,rdx=capacity)
;   -> bytes returned by Linux getdents64 or negative errno; retries EINTR.
; flashkv_recovery_next_dirent(rdi=buffer,rsi=remaining)
;   -> rax=record bytes, rdx=name pointer, rcx=name length; negative -EBADMSG.
;   Validates linux_dirent64 reclen and an in-record NUL terminator.
; flashkv_recovery_parse_name(rdi=name,rsi=name_length,rdx=identity[24])
;   -> 0 or -EINVAL. identity: generation u64 at +0, session ID[16] at +8.
;   Accepts only s-<32 lowercase hex>-g-<16 lowercase hex>.mf1.
; flashkv_manifest_verify_records(rdi=data_fd,rsi=validated_manifest,rdx=manifest_len,
;   rcx=slot_count,r8=file_limit,r9=scratch_record,
;   [rsp+8]=slot_bitmap,[rsp+16]=bitmap_bytes) -> entry count or negative errno.
;   Revalidates manifest, checks slot bounds/uniqueness, exact record load,
;   record CRC/padding/identity/generation/logical ID and exact payload length.
;   Bitmap is caller-owned and cleared. No files are modified.
;
; Directory enumeration policy (candidate naming, safe open, bounded load) is
; intentionally composed by the caller from these primitives and existing
; flashkv_open_regular_at / flashkv_manifest_load_at APIs.

BITS 64
DEFAULT REL
GLOBAL flashkv_recovery_getdents
GLOBAL flashkv_recovery_next_dirent
GLOBAL flashkv_recovery_parse_name
GLOBAL flashkv_recovery_classify_name
GLOBAL flashkv_recovery_load_candidate
GLOBAL flashkv_manifest_verify_records

%define SYS_getdents64 217
%define EINVAL 22
%define EBADMSG 74
%define EOVERFLOW 75
%define EEXIST 17
%define ESTALE 116
%define RECORD_BYTES 4096
%define RECORD_PAYLOAD 3968
%define MANIFEST_HEADER 128
%define MANIFEST_ENTRY 24

SECTION .text
flashkv_recovery_getdents:
    test    rdi, rdi
    js      .gd_invalid
    test    rsi, rsi
    jz      .gd_invalid
    test    rdx, rdx
    jz      .gd_invalid
    cmp     rdx, 0x7ffff000
    ja      .gd_invalid
.gd_retry:
    mov     eax, SYS_getdents64
    mov     r10, rdx
    %ifdef FLASHKV_TEST_RECOVERY_HOOKS
    call    flashkv_recovery_test_syscall
    %else
    syscall
    %endif
    cmp     rax, -4                  ; EINTR: retry without losing buffer/capacity
    je      .gd_retry
    ret
.gd_invalid:
    mov     rax, -EINVAL
    ret

; Parse one linux_dirent64 record from a getdents64 buffer.
flashkv_recovery_next_dirent:
    test    rdi, rdi
    jz      .de_bad
    cmp     rsi, 20
    jb      .de_bad
    mov     rax, rdi
    add     rax, rsi
    jc      .de_bad                 ; reject buffer-end pointer wrap
    movzx   eax, word [rdi + 16]
    cmp     eax, 20
    jb      .de_bad
    cmp     rax, rsi
    ja      .de_bad
    lea     rdx, [rdi + 19]
    mov     rcx, rax
    sub     rcx, 19
    xor     r8d, r8d
.de_find_nul:
    cmp     r8, rcx
    jae     .de_bad
    cmp     byte [rdx + r8], 0
    je      .de_found
    inc     r8
    jmp     .de_find_nul
.de_found:
    test    r8, r8
    jz      .de_bad
    mov     rcx, r8
    movzx   eax, word [rdi + 16]
    ret
.de_bad:
    mov     rax, -EBADMSG
    ret

; Decode the canonical manifest name into an immutable identity descriptor.
flashkv_recovery_parse_name:
    test    rdi, rdi
    jz      .pn_invalid
    test    rdx, rdx
    jz      .pn_invalid
    cmp     rsi, 57
    jne     .pn_invalid
    cmp     byte [rdi], 's'
    jne     .pn_invalid
    cmp     byte [rdi + 1], '-'
    jne     .pn_invalid
    cmp     byte [rdi + 34], '-'
    jne     .pn_invalid
    cmp     byte [rdi + 35], 'g'
    jne     .pn_invalid
    cmp     byte [rdi + 36], '-'
    jne     .pn_invalid
    cmp     byte [rdi + 53], '.'
    jne     .pn_invalid
    cmp     byte [rdi + 54], 'm'
    jne     .pn_invalid
    cmp     byte [rdi + 55], 'f'
    jne     .pn_invalid
    cmp     byte [rdi + 56], '1'
    jne     .pn_invalid
    push    rbx
    push    r12
    push    r13
    mov     r12, rdi
    mov     r13, rdx
    ; Decode the 16-byte session identifier.
    lea     rbx, [r12 + 2]
    lea     rdi, [r13 + 8]
    mov     ecx, 16
.pn_session:
    movzx   eax, byte [rbx]
    call    .pn_hex
    test    edx, edx
    jnz     .pn_invalid_stack
    shl     al, 4
    mov     r8b, al
    movzx   eax, byte [rbx + 1]
    call    .pn_hex
    test    edx, edx
    jnz     .pn_invalid_stack
    or      al, r8b
    mov     [rdi], al
    add     rbx, 2
    inc     rdi
    loop    .pn_session
    ; Decode generation as 16 lowercase hex nibbles.
    xor     r9, r9
    lea     rbx, [r12 + 37]
    mov     ecx, 16
.pn_generation:
    movzx   eax, byte [rbx]
    call    .pn_hex
    test    edx, edx
    jnz     .pn_invalid_stack
    shl     r9, 4
    or      r9, rax
    inc     rbx
    loop    .pn_generation
    test    r9, r9
    jz      .pn_invalid_stack
    mov     [r13], r9
    xor     eax, eax
    jmp     .pn_return
.pn_hex:
    ; Input AL, output AL nibble and EDX=0; reject uppercase/non-hex.
    cmp     al, '0'
    jb      .pn_hex_bad
    cmp     al, '9'
    jbe     .pn_hex_digit
    cmp     al, 'a'
    jb      .pn_hex_bad
    cmp     al, 'f'
    ja      .pn_hex_bad
    sub     al, 'a' - 10
    xor     edx, edx
    ret
.pn_hex_digit:
    sub     al, '0'
    xor     edx, edx
    ret
.pn_hex_bad:
    mov     edx, 1
    ret
.pn_invalid_stack:
    mov     rax, -EINVAL
.pn_return:
    pop     r13
    pop     r12
    pop     rbx
    ret
.pn_invalid:
    mov     rax, -EINVAL
    ret



; Classify directory names before candidate loading.
; flashkv_recovery_classify_name(rdi=name,rsi=name_length,rdx=identity[24])
; -> 0 for unrelated names, 1 for a canonical manifest name, -EINVAL for a
; malformed name in the reserved s- namespace.
flashkv_recovery_classify_name:
    test    rdi, rdi
    jz      .cn_invalid
    cmp     rsi, 2
    jb      .cn_ignore
    cmp     byte [rdi], 's'
    jne     .cn_ignore
    cmp     byte [rdi + 1], '-'
    jne     .cn_ignore
    call    flashkv_recovery_parse_name
    test    rax, rax
    js      .cn_return
    mov     eax, 1
    ret
.cn_ignore:
    xor     eax, eax
    ret
.cn_invalid:
    mov     rax, -EINVAL
.cn_return:
    ret

; Safely load one canonical candidate and bind filename identity to manifest.
; flashkv_recovery_load_candidate(rdi=dirfd,rsi=NUL_name,rdx=name_length,
;   rcx=manifest_buffer,r8=capacity,r9=identity_scratch[24])
; -> exact manifest length or negative errno. Uses the existing O_NOFOLLOW,
; regular-file, bounded loader; rejects filename/header identity mismatch.
flashkv_recovery_load_candidate:
    test    rdi, rdi
    js      .lc_invalid
    test    rsi, rsi
    jz      .lc_invalid
    test    rdx, rdx
    jz      .lc_invalid
    test    rcx, rcx
    jz      .lc_invalid
    test    r8, r8
    jz      .lc_invalid
    test    r9, r9
    jz      .lc_invalid
    push    rbp
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 8
    mov     r12, rdi                ; trusted directory fd
    mov     r13, rsi                ; canonical basename
    mov     r14, rdx                ; exact dirent name length
    mov     r15, rcx                ; caller manifest buffer
    mov     rbx, r8                 ; capacity
    mov     [rsp], r9               ; identity scratch

    mov     rdi, r13
    mov     rsi, r14
    mov     rdx, [rsp]
    call    flashkv_recovery_parse_name
    test    rax, rax
    js      .lc_return

    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, r15
    mov     rcx, rbx
    call    flashkv_manifest_load_at
    test    rax, rax
    js      .lc_return
    mov     rbp, rax                ; preserve exact manifest length

    ; Generation in filename must match validated header generation.
    mov     rax, [r15 + 16]
    mov     rdx, [rsp]
    cmp     rax, [rdx]
    jne     .lc_stale
    ; Session ID in filename must match validated header session ID.
    lea     rdi, [r15 + 24]
    lea     rsi, [rdx + 8]
    mov     ecx, 16
    cld
    repe cmpsb
    jne     .lc_stale
    mov     rax, rbp
    jmp     .lc_return
.lc_stale:
    mov     rax, -ESTALE
.lc_return:
    add     rsp, 8
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret
.lc_invalid:
    mov     rax, -EINVAL
    ret

; Verify every manifest entry against the exact record at its physical slot.
flashkv_manifest_verify_records:
    test    rdi, rdi
    js      .vr_invalid
    test    rsi, rsi
    jz      .vr_invalid
    test    rcx, rcx
    jz      .vr_invalid
    test    r8, r8
    jz      .vr_invalid
    test    r9, r9
    jz      .vr_invalid
    cmp     qword [rsp + 8], 0
    je      .vr_invalid
    cmp     qword [rsp + 16], 0
    je      .vr_invalid

    push    rbp
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 88                 ; metadata[64], bitmap args and entry count
    mov     r12, rdi                ; data fd
    mov     r13, rsi                ; manifest
    mov     r14, rdx                ; manifest bytes
    mov     r15, rcx                ; slot count
    mov     rbp, r8                 ; configured file extent
    mov     rbx, r9                 ; scratch record
    mov     r10, [rsp + 144]        ; bitmap pointer
    mov     r11, [rsp + 152]        ; bitmap bytes
    mov     [rsp + 64], r10
    mov     [rsp + 72], r11

    ; Manifest must be fully valid before any inventory field is trusted.
    mov     rdi, r13
    mov     rsi, r14
    call    flashkv_manifest_validate
    test    rax, rax
    js      .vr_return

    ; Require a file extent that can contain every declared slot.
    mov     rax, r15
    shr     rax, 52
    jnz     .vr_overflow
    mov     rax, r15
    shl     rax, 12
    cmp     rax, rbp
    ja      .vr_invalid_stack

    ; Bitmap must hold ceil(slot_count/8) bytes; clear only that range.
    mov     rax, r15
    add     rax, 7
    jc      .vr_overflow
    shr     rax, 3
    cmp     r11, rax
    jb      .vr_invalid_stack
    mov     rdi, r10
    mov     rcx, rax
    xor     eax, eax
    rep stosb

    ; Build record identity descriptor from manifest header.
    mov     rax, [r13 + 16]
    mov     [rsp], rax
    lea     rdi, [rsp + 8]
    lea     rsi, [r13 + 24]
    mov     ecx, 56
    rep movsb

    mov     rdi, r13
    mov     eax, [r13 + 96]
    mov     [rsp + 80], eax         ; immutable entry count
    xor     r14d, r14d              ; entry index
.vr_entry:
    cmp     r14d, [rsp + 80]
    jae     .vr_done
    mov     eax, r14d
    imul    rax, MANIFEST_ENTRY
    lea     rsi, [r13 + MANIFEST_HEADER + rax]
    mov     rax, [rsi + 8]          ; physical slot
    cmp     rax, r15
    jae     .vr_invalid_stack
    mov     rdx, rax
    shr     rdx, 3
    mov     rdi, [rsp + 64]
    add     rdi, rdx
    mov     ecx, eax
    and     ecx, 7
    mov     eax, 1
    shl     eax, cl
    test    byte [rdi], al
    jnz     .vr_duplicate_slot
    or      byte [rdi], al

    ; Checked slot*4096 and bounded exact record load.
    mov     rax, [rsi + 8]
    shl     rax, 12
    jc      .vr_overflow
    mov     rdi, r12
    mov     rsi, rbx
    mov     rdx, rax
    mov     rcx, rbp
    call    flashkv_record_load
    test    rax, rax
    js      .vr_return

    ; Fill expected logical block ID then compare all record identity fields.
    mov     eax, r14d
    imul    rax, MANIFEST_ENTRY
    mov     rdx, [r13 + MANIFEST_HEADER + rax]
    mov     [rsp + 56], rdx
    mov     rdi, rbx
    lea     rsi, [rsp]
    call    flashkv_record_matches
    test    rax, rax
    js      .vr_return
    mov     eax, r14d
    imul    rax, MANIFEST_ENTRY
    mov     edx, [r13 + MANIFEST_HEADER + rax + 16]
    cmp     edx, [rbx + 80]
    jne     .vr_corrupt
    inc     r14d
    jmp     .vr_entry
.vr_done:
    mov     eax, [rsp + 80]
    jmp     .vr_return
.vr_duplicate_slot:
    mov     rax, -EEXIST
    jmp     .vr_return
.vr_corrupt:
    mov     rax, -EBADMSG
    jmp     .vr_return
.vr_overflow:
    mov     rax, -EOVERFLOW
    jmp     .vr_return
.vr_invalid_stack:
    mov     rax, -EINVAL
.vr_return:
    add     rsp, 88
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret
.vr_invalid:
    mov     rax, -EINVAL
    ret
