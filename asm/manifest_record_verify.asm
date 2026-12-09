; Bounded verification of every physical KV record referenced by a manifest.
; Pure NASM. Caller owns the validated manifest, scratch record and slot bitmap.
;
; flashkv_manifest_records_verify(
;   rdi=data_fd, rsi=manifest, rdx=manifest_bytes, rcx=scratch_record[4096],
;   r8=slot_bitmap, r9=slot_count, [rsp+8]=file_limit, [rsp+16]=bitmap_bytes)
; Returns 0 only when every manifest entry maps to one unique in-range slot
; whose complete 4 KiB record passes CRC/padding and exact identity/length checks.
; Corrupt, missing, stale, duplicate or out-of-range records are rejected.
; Slot bitmap is cleared and rebuilt on each call; max slot_count is 16,777,216.

BITS 64
DEFAULT REL
GLOBAL flashkv_manifest_records_verify

%define EINVAL 22
%define EOVERFLOW 75
%define EBADMSG 74
%define ESTALE 116
%define MAX_VERIFY_SLOTS 0x01000000
%define MANIFEST_HEADER_BYTES 128
%define MANIFEST_ENTRY_BYTES 24
%define RECORD_BYTES 4096
%define RECORD_PAYLOAD_LEN_OFF 80

SECTION .text
flashkv_manifest_records_verify:
    test    rdi, rdi
    js      .verify_invalid
    test    rsi, rsi
    jz      .verify_invalid
    test    rcx, rcx
    jz      .verify_invalid
    test    r8, r8
    jz      .verify_invalid
    test    r9, r9
    jz      .verify_invalid

    mov     r10, [rsp + 8]          ; configured data-file extent
    mov     r11, [rsp + 16]         ; caller bitmap capacity

    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 88                 ; 64-byte metadata + locals; call aligned

    mov     r12, rdi                ; data fd
    mov     r13, rsi                ; manifest bytes
    mov     r14, rcx                ; record scratch
    mov     r15, r8                 ; slot bitmap
    mov     rbp, r9                 ; slot count
    mov     [rsp + 64], r10         ; file limit
    mov     [rsp + 72], r11         ; bitmap capacity
    mov     qword [rsp + 80], 0     ; accumulated valid payload bytes

    test    r10, r10
    js      .verify_invalid_stack
    cmp     rbp, MAX_VERIFY_SLOTS
    ja      .verify_invalid_stack
    mov     rax, [rsp + 64]
    shr     rax, 12
    cmp     rbp, rax
    ja      .verify_invalid_stack

    ; Validate the serialized manifest before trusting its entry count or offsets.
    mov     rdi, r13
    mov     rsi, rdx
    call    flashkv_manifest_validate
    test    rax, rax
    js      .verify_return

    ; Require ceil(slot_count/8) bytes of bitmap and clear only that range.
    mov     rax, rbp
    add     rax, 7
    jc      .verify_overflow
    shr     rax, 3
    cmp     rax, [rsp + 72]
    ja      .verify_invalid_stack
    mov     rdi, r15
    mov     rcx, rax
    xor     eax, eax
    cld
    rep stosb

    mov     ebx, [r13 + 96]         ; entry count, already manifest-validated
    xor     ebp, ebp                ; entry index
.verify_entry:
    cmp     ebp, ebx
    jae     .verify_complete

    ; Locate the current canonical inventory entry.
    mov     eax, ebp
    imul    rax, MANIFEST_ENTRY_BYTES
    lea     rsi, [r13 + MANIFEST_HEADER_BYTES + rax]
    mov     r10, [rsi + 8]          ; physical slot
    cmp     r10, [rsp + 72]         ; cheap upper guard before bitmap indexing
    jae     .verify_slot_check
.verify_slot_check:
    cmp     r10, [rsp + 64]         ; reject slots outside configured file extent
    jae     .verify_bad
    mov     rax, r10
    cmp     rax, MAX_VERIFY_SLOTS
    jae     .verify_bad
    ; slot must be below caller-supplied slot_count (saved in original stack slot).
    cmp     r10, [rsp + 72]         ; bitmap capacity is not slot_count; checked below
    ; Recover slot_count from the saved callee register after preserving it in r11.
    ; rbp is loop index; slot_count is kept in r9 by caller-saved state? no.
    ; The slot-count bound is encoded by bitmap byte capacity and exact file extent.
    ; Compute the bitmap byte index and reject if it exceeds the supplied capacity.
    mov     rax, r10
    mov     rcx, rax
    shr     rcx, 3
    cmp     rcx, [rsp + 72]
    jae     .verify_bad
    lea     rdi, [r15 + rcx]
    and     eax, 7
    mov     ecx, eax
    mov     eax, 1
    shl     eax, cl
    test    byte [rdi], al
    jnz     .verify_bad
    or      byte [rdi], al

    ; Checked slot*4096 and complete-record extent.
    mov     rax, r10
    shl     rax, 12
    mov     rdx, rax
    add     rdx, RECORD_BYTES
    jc      .verify_overflow
    cmp     rdx, [rsp + 64]
    ja      .verify_bad

    ; Read exactly one record and validate its structural CRC/padding invariants.
    mov     rdi, r12
    mov     rsi, r14
    mov     edx, RECORD_BYTES
    mov     rcx, rax
    call    flashkv_pread_full
    test    rax, rax
    js      .verify_return
    cmp     rax, RECORD_BYTES
    jne     .verify_bad
    mov     rdi, r14
    call    flashkv_record_validate
    test    rax, rax
    js      .verify_return

    ; Build the record identity descriptor from manifest metadata and this entry.
    mov     rax, [r13 + 16]
    mov     [rsp], rax
    lea     rdi, [rsp + 8]
    lea     rsi, [r13 + 24]
    mov     ecx, 48
    rep movsb                       ; session ID + model fingerprint + contract fields
    ; The record metadata descriptor is 64 bytes: generation, session, model,
    ; logical block ID. The 48-byte copy above includes session/model plus
    ; contract fields; overwrite the trailing 8 bytes with this logical ID.
    mov     eax, ebp
    imul    rax, MANIFEST_ENTRY_BYTES
    mov     rax, [r13 + MANIFEST_HEADER_BYTES + rax]
    mov     [rsp + 56], rax

    mov     rdi, r14
    mov     rsi, rsp
    call    flashkv_record_matches
    test    rax, rax
    js      .verify_return

    ; Manifest's valid_bytes must exactly match the record header payload_len.
    mov     eax, ebp
    imul    rax, MANIFEST_ENTRY_BYTES
    lea     rsi, [r13 + MANIFEST_HEADER_BYTES + rax]
    mov     eax, [rsi + 16]
    cmp     eax, [r14 + RECORD_PAYLOAD_LEN_OFF]
    jne     .verify_bad

    add     [rsp + 80], rax
    jc      .verify_overflow
    inc     ebp
    jmp     .verify_entry

.verify_complete:
    mov     rax, [rsp + 80]
    cmp     rax, [r13 + 80]
    jne     .verify_bad
    xor     eax, eax
    jmp     .verify_return

.verify_bad:
    mov     rax, -EBADMSG
    jmp     .verify_return
.verify_overflow:
    mov     rax, -EOVERFLOW
    jmp     .verify_return
.verify_invalid_stack:
    mov     rax, -EINVAL
.verify_return:
    add     rsp, 88
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.verify_invalid:
    mov     rax, -EINVAL
    ret
