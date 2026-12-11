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
; flashkv_recovery_scan(rdi=trusted_dirfd,rsi=workspace_config)
;   -> verified candidate count or negative errno. Workspace config is 14
;      qwords; see docs/RESTART_RECOVERY.md for the exact layout.
; flashkv_recovery_sort_candidates(rdi=descriptor_array,rsi=count,rdx=capacity)
;   -> sorted count or negative errno. Groups by session ID and sorts unsigned
;      generations descending; duplicate session/generation is -EEXIST.

BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_manifest_load_at
EXTERN flashkv_manifest_validate
EXTERN flashkv_record_load
EXTERN flashkv_record_matches
%endif

GLOBAL flashkv_recovery_getdents
GLOBAL flashkv_recovery_next_dirent
GLOBAL flashkv_recovery_parse_name
GLOBAL flashkv_recovery_classify_name
GLOBAL flashkv_recovery_scan
GLOBAL flashkv_recovery_sort_candidates
GLOBAL flashkv_recovery_load_candidate
GLOBAL flashkv_manifest_verify_records
%ifdef FLASHKV_STANDALONE_OBJECT
EXTERN flashkv_manifest_load_at
EXTERN flashkv_manifest_validate
EXTERN flashkv_record_load
EXTERN flashkv_record_matches
%endif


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

; Complete bounded directory scan. The caller supplies one fixed workspace:
; cfg+0 data_fd, +8 slot_count, +16 file_limit, +24 dir_buffer,
; +32 dir_buffer_capacity, +40 manifest_buffer, +48 manifest_capacity,
; +56 identity_scratch[24], +64 record_scratch[4096], +72 slot_bitmap,
; +80 slot_bitmap_bytes, +88 candidate_array, +96 candidate_capacity,
; +104 candidate_count_out.
; Candidate records are 96 bytes: basename[58] at +0, generation u64 +64,
; session_id[16] +72, manifest_length u64 +88. Scan order is filesystem order;
; the caller must use the explicit numeric comparator before selecting a latest
; generation. Any error invalidates the entire result (count_out is reset to 0).
; flashkv_recovery_scan(rdi=trusted_dirfd,rsi=cfg) -> candidate count or -errno.
flashkv_recovery_scan:
    test    rdi, rdi
    js      .sc_invalid
    test    rsi, rsi
    jz      .sc_invalid
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 40
    mov     r13, rdi
    mov     r12, rsi
    mov     qword [rsp + 0], 0       ; bitmap stack argument
    mov     qword [rsp + 8], 0       ; bitmap byte count
    mov     qword [rsp + 16], 0      ; current dirent name pointer
    mov     qword [rsp + 24], 0      ; current dirent name length
    mov     qword [rsp + 32], 0      ; validated manifest length

    ; Validate the fixed workspace before touching the directory.
    cmp     qword [r12 + 0], 0
    js      .sc_invalid_stack
    cmp     qword [r12 + 8], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 16], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 24], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 32], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 40], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 48], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 56], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 64], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 72], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 80], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 88], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 96], 0
    je      .sc_invalid_stack
    cmp     qword [r12 + 104], 0
    je      .sc_invalid_stack
    mov     rax, [r12 + 104]
    mov     qword [rax], 0
    xor     r14d, r14d               ; accepted candidate count

.sc_read_directory:
    mov     rdi, r13
    mov     rsi, [r12 + 24]
    mov     rdx, [r12 + 32]
    call    flashkv_recovery_getdents
    test    rax, rax
    js      .sc_error
    jz      .sc_success
    mov     r15, [r12 + 24]          ; current buffer cursor
    mov     rbp, rax                 ; bytes remaining in this batch

.sc_next_entry:
    test    rbp, rbp
    jz      .sc_read_directory
    mov     rdi, r15
    mov     rsi, rbp
    call    flashkv_recovery_next_dirent
    test    rax, rax
    js      .sc_error
    mov     rbx, rax                 ; validated reclen
    mov     [rsp + 16], rdx          ; d_name pointer
    mov     [rsp + 24], rcx          ; d_name length
    add     r15, rbx
    jc      .sc_bad_dirent
    sub     rbp, rbx

    mov     rdi, [rsp + 16]
    mov     rsi, [rsp + 24]
    mov     rdx, [r12 + 56]
    call    flashkv_recovery_classify_name
    test    rax, rax
    jz      .sc_next_entry           ; unrelated file or temp publication
    test    rax, rax
    js      .sc_error

    ; Load exact manifest and bind its validated header to the canonical name.
    mov     rdi, r13
    mov     rsi, [rsp + 16]
    mov     rdx, [rsp + 24]
    mov     rcx, [r12 + 40]
    mov     r8, [r12 + 48]
    mov     r9, [r12 + 56]
    call    flashkv_recovery_load_candidate
    test    rax, rax
    js      .sc_error
    mov     [rsp + 32], rax

    ; Verify every physical record before exposing this candidate.
    mov     rdi, [r12 + 0]
    mov     rsi, [r12 + 40]
    mov     rdx, [rsp + 32]
    mov     rcx, [r12 + 8]
    mov     r8, [r12 + 16]
    mov     r9, [r12 + 64]
    mov     rax, [r12 + 72]
    mov     [rsp + 0], rax
    mov     rax, [r12 + 80]
    mov     [rsp + 8], rax
    call    flashkv_manifest_verify_records
    test    rax, rax
    js      .sc_error

    ; Never truncate: fail the whole scan when the caller's result array fills.
    cmp     r14, [r12 + 96]
    jae     .sc_too_many
    mov     rax, r14
    imul    rax, 96
    jo      .sc_overflow
    add     rax, [r12 + 88]
    jc      .sc_overflow
    mov     rdi, rax
    mov     rsi, [rsp + 16]
    mov     ecx, 57
    cld
    rep movsb
    mov     byte [rdi], 0
    add     rdi, 7                 ; fixed padding: descriptor offset 64
                                      ; (do not align the absolute address; the
                                      ; caller's array base need not be 8-aligned)
    ; The candidate identity comes from the already validated manifest
    ; header. load_candidate has bound that header to the canonical filename;
    ; do not depend on the mutable filename-parse scratch after record checks.
    mov     rax, [r12 + 40]
    mov     rax, [rax + 16]
    mov     [rdi], rax
    mov     rsi, [r12 + 40]
    add     rsi, 24
    add     rdi, 8
    mov     ecx, 16
    rep movsb
    mov     rax, [rsp + 32]
    mov     [rdi], rax
    inc     r14
    jmp     .sc_next_entry

.sc_success:
    mov     rax, [r12 + 104]
    mov     [rax], r14
    mov     rax, r14
    jmp     .sc_return
.sc_bad_dirent:
    mov     rax, -EBADMSG
    jmp     .sc_error
.sc_too_many:
    mov     rax, -E2BIG
    jmp     .sc_error
.sc_overflow:
    mov     rax, -EOVERFLOW
.sc_error:
    mov     rbx, rax
    mov     rax, [r12 + 104]
    mov     qword [rax], 0
    mov     rax, rbx
    jmp     .sc_return
.sc_invalid_stack:
    mov     rax, -EINVAL
.sc_return:
    add     rsp, 40
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.sc_invalid:
    mov     rax, -EINVAL
    ret

; Sort candidate descriptors in place by session ID ascending, then by
; unsigned numeric generation descending. Duplicate session/generation pairs
; are rejected. flashkv_recovery_sort_candidates(rdi=array,rsi=count,rdx=capacity)
; -> count or negative errno. Descriptor layout is the 96-byte scan result.
flashkv_recovery_sort_candidates:
    test    rdi, rdi
    jz      .so_invalid
    cmp     rsi, rdx
    ja      .so_invalid
    test    rsi, rsi
    jz      .so_empty
    mov     rax, rsi
    mov     ecx, 96
    mul     rcx                    ; unsigned count*descriptor_size
    test    rdx, rdx
    jnz     .so_overflow
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 120               ; temporary descriptor + A/B pointers
    mov     r12, rdi
    mov     r13, rsi
    mov     r14, rsi
    dec     r14                    ; outer pass count
.so_outer:
    test    r14, r14
    jz      .so_done
    xor     r15d, r15d
.so_inner:
    cmp     r15, r14
    jae     .so_next_pass
    mov     rax, r15
    imul    rax, 96
    jo      .so_overflow_stack
    add     rax, r12
    jc      .so_overflow_stack
    mov     rbx, rax                ; A
    lea     rbp, [rbx + 96]        ; B
    cmp     rbp, rbx
    jb      .so_overflow_stack
    ; Lexicographic unsigned session ID order.
    lea     rdi, [rbx + 72]
    lea     rsi, [rbp + 72]
    mov     ecx, 16
    cld
    repe cmpsb
    ja      .so_swap
    jb      .so_no_swap
    ; Same session: compare generation numerically, newest first.
    mov     rax, [rbx + 64]
    mov     rdx, [rbp + 64]
    test    rax, rax
    jz      .so_invalid_stack
    test    rdx, rdx
    jz      .so_invalid_stack
    cmp     rax, rdx
    jb      .so_swap
    ja      .so_no_swap
    mov     rax, -EEXIST
    jmp     .so_return
.so_swap:
    mov     [rsp + 96], rbx
    mov     [rsp + 104], rbp
    lea     rdi, [rsp]
    mov     rsi, rbx
    mov     ecx, 96
    rep movsb
    mov     rdi, [rsp + 96]
    mov     rsi, [rsp + 104]
    mov     ecx, 96
    rep movsb
    mov     rdi, [rsp + 104]
    lea     rsi, [rsp]
    mov     ecx, 96
    rep movsb
.so_no_swap:
    inc     r15
    jmp     .so_inner
.so_next_pass:
    dec     r14
    jmp     .so_outer
.so_done:
    mov     rax, r13
    jmp     .so_return
.so_invalid_stack:
    mov     rax, -EINVAL
    jmp     .so_return
.so_overflow_stack:
    mov     rax, -EOVERFLOW
.so_return:
    add     rsp, 120
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.so_empty:
    xor     eax, eax
    ret
.so_overflow:
    mov     rax, -EOVERFLOW
    ret
.so_invalid:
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
%ifdef FLASHKV_TEST_RECOVERY_HOOKS
    mov     [abs flashkv_test_vr_bitmap_ptr], r10
%endif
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
%ifdef FLASHKV_TEST_RECOVERY_HOOKS
    mov     [abs flashkv_test_vr_last_slot], rax
%endif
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
%ifdef FLASHKV_TEST_RECOVERY_HOOKS
    movzx   eax, byte [rdi]
    mov     [abs flashkv_test_vr_last_bitmap], eax
%endif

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
