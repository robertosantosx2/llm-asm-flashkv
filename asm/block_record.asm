; FlashKV v1 fixed-record construction and structural validation.
; Pure x86-64 NASM; caller owns the 4096-byte record buffer.
;
; Metadata input (64 bytes):
;   +0  u64 generation (must be non-zero)
;   +8  16-byte session_id
;   +24 32-byte model_fingerprint
;   +56 u64 logical_block_id
;
; flashkv_record_build(rdi=record[4096], rsi=payload, rdx=payload_len,
;                      rcx=metadata[64]) -> rax=0 or -EINVAL
; flashkv_record_validate(rdi=record[4096]) -> rax=0 or -EBADMSG
;
; Build zeroes the entire record, copies payload, writes v1 metadata and CRCs.
; Validation checks format, committed flag, lengths, reserved/padding zeros,
; header CRC and full 3968-byte payload CRC. Caller compares identity fields.

BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_crc32c
%endif

GLOBAL flashkv_record_build
GLOBAL flashkv_record_validate

%define RECORD_BYTES       4096
%define HEADER_BYTES       128
%define PAYLOAD_BYTES      3968
%define MAGIC_QWORD        0x31564b4853414c46
%define FORMAT_VERSION     1
%define FLAG_COMMITTED     1
%define EINVAL             22
%define EBADMSG            74

SECTION .text
flashkv_record_build:
    test    rdi, rdi
    jz      .build_invalid
    test    rsi, rsi
    jz      .build_invalid
    test    rcx, rcx
    jz      .build_invalid
    cmp     rdx, 1
    jb      .build_invalid
    cmp     rdx, PAYLOAD_BYTES
    ja      .build_invalid
    cmp     qword [rcx], 0
    je      .build_invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                ; record
    mov     r13, rsi                ; source payload
    mov     r14, rdx                ; payload length
    mov     r15, rcx                ; metadata

    ; Deterministic zero padding and reserved bytes.
    mov     rdi, r12
    xor     eax, eax
    mov     ecx, RECORD_BYTES
    cld
    rep stosb

    ; Copy only payload_len bytes; the remainder remains zero.
    lea     rdi, [r12 + HEADER_BYTES]
    mov     rsi, r13
    mov     rcx, r14
    rep movsb

    mov     rax, MAGIC_QWORD
    mov     [r12], rax
    mov     word [r12 + 8], FORMAT_VERSION
    mov     word [r12 + 10], HEADER_BYTES
    mov     dword [r12 + 12], FLAG_COMMITTED
    mov     rax, [r15]
    mov     [r12 + 16], rax
    lea     rdi, [r12 + 24]
    lea     rsi, [r15 + 8]
    mov     ecx, 16
    rep movsb
    lea     rdi, [r12 + 40]
    lea     rsi, [r15 + 24]
    mov     ecx, 32
    rep movsb
    mov     rax, [r15 + 56]
    mov     [r12 + 72], rax
    mov     [r12 + 80], r14d

    ; Payload checksum covers the entire padded payload area.
    lea     rdi, [r12 + HEADER_BYTES]
    mov     esi, PAYLOAD_BYTES
    call    flashkv_crc32c
    mov     [r12 + 84], eax

    ; Header checksum covers bytes [0, 88).
    mov     rdi, r12
    mov     esi, 88
    call    flashkv_crc32c
    mov     [r12 + 88], eax

    xor     eax, eax
    jmp     .build_return

.build_invalid:
    mov     rax, -EINVAL
    ret
.build_return:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret

flashkv_record_validate:
    test    rdi, rdi
    jz      .validate_invalid
    push    rbx
    push    r12
    push    r13
    mov     r12, rdi

    mov     rax, MAGIC_QWORD
    cmp     [r12], rax
    jne     .validate_bad
    cmp     word [r12 + 8], FORMAT_VERSION
    jne     .validate_bad
    cmp     word [r12 + 10], HEADER_BYTES
    jne     .validate_bad
    cmp     dword [r12 + 12], FLAG_COMMITTED
    jne     .validate_bad
    cmp     qword [r12 + 16], 0
    je      .validate_bad

    mov     r13d, [r12 + 80]
    test    r13d, r13d
    jz      .validate_bad
    cmp     r13d, PAYLOAD_BYTES
    ja      .validate_bad

    ; All reserved bytes must be zero.
    lea     rbx, [r12 + 92]
    mov     ecx, 36
.reserved_loop:
    cmp     byte [rbx], 0
    jne     .validate_bad
    inc     rbx
    dec     ecx
    jnz     .reserved_loop

    ; Header CRC.
    mov     rdi, r12
    mov     esi, 88
    call    flashkv_crc32c
    cmp     eax, [r12 + 88]
    jne     .validate_bad

    ; Payload CRC includes every padding byte.
    lea     rdi, [r12 + HEADER_BYTES]
    mov     esi, PAYLOAD_BYTES
    call    flashkv_crc32c
    cmp     eax, [r12 + 84]
    jne     .validate_bad

    ; Payload padding must be zero, even if an attacker recomputed CRC.
    lea     rbx, [r12 + HEADER_BYTES]
    add     rbx, r13
    mov     ecx, PAYLOAD_BYTES
    sub     ecx, r13d
.padding_loop:
    test    ecx, ecx
    jz      .validate_ok
    cmp     byte [rbx], 0
    jne     .validate_bad
    inc     rbx
    dec     ecx
    jmp     .padding_loop

.validate_ok:
    xor     eax, eax
    jmp     .validate_return
.validate_bad:
    mov     rax, -EBADMSG
.validate_return:
    pop     r13
    pop     r12
    pop     rbx
    ret
.validate_invalid:
    mov     rax, -EINVAL
    ret

; The CRC implementation is included by the standalone test harness and
; linked into this translation unit through the same NASM source include.

; Compare a validated record's generation/session/model/block identity with the
; caller's 64-byte metadata descriptor. Return 0 or -ESTALE.
; flashkv_record_matches(rdi=record[4096], rsi=metadata[64])
%define ESTALE 116
GLOBAL flashkv_record_matches
flashkv_record_matches:
    test    rdi, rdi
    jz      .match_invalid
    test    rsi, rsi
    jz      .match_invalid
    push    rbx
    push    r12
    push    r13
    mov     r12, rdi
    mov     r13, rsi

    mov     rax, [r12 + 16]
    cmp     rax, [r13]
    jne     .match_stale
    mov     rax, [r12 + 72]
    cmp     rax, [r13 + 56]
    jne     .match_stale

    lea     rbx, [r12 + 24]
    mov     rdi, rbx
    lea     rsi, [r13 + 8]
    mov     ecx, 16
    cld
    repe cmpsb
    jne     .match_stale

    lea     rbx, [r12 + 40]
    lea     rsi, [r13 + 24]
    mov     ecx, 32
    mov     rdi, rbx
    repe cmpsb
    jne     .match_stale

    xor     eax, eax
    jmp     .match_return
.match_stale:
    mov     rax, -ESTALE
.match_return:
    pop     r13
    pop     r12
    pop     rbx
    ret
.match_invalid:
    mov     rax, -EINVAL
    ret

; Compare only session/model identity, for rebuilding a session-scoped block index.
; The record must have passed flashkv_record_validate first.
; flashkv_record_session_matches(rdi=record, rsi=expected_metadata) -> 0 / -ESTALE.
GLOBAL flashkv_record_session_matches
flashkv_record_session_matches:
    test    rdi, rdi
    jz      .session_match_invalid
    test    rsi, rsi
    jz      .session_match_invalid
    push    r12
    push    r13
    mov     r12, rdi
    mov     r13, rsi

    lea     rdi, [r12 + 24]
    lea     rsi, [r13 + 8]
    mov     ecx, 16
    cld
    repe cmpsb
    jne     .session_match_stale

    lea     rdi, [r12 + 40]
    lea     rsi, [r13 + 24]
    mov     ecx, 32
    repe cmpsb
    jne     .session_match_stale

    xor     eax, eax
    jmp     .session_match_return
.session_match_stale:
    mov     rax, -ESTALE
.session_match_return:
    pop     r13
    pop     r12
    ret
.session_match_invalid:
    mov     rax, -EINVAL
    ret
