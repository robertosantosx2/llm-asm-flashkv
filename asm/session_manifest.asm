; FlashKV session manifest v1: bounded canonical inventory validation.
; Pure x86-64 NASM. No allocation, libc, or external runtime dependencies.
;
; Metadata descriptor (72 bytes):
;   +0 generation u64 (non-zero)
;   +8 session_id[16]
;   +24 model_fingerprint[32]
;   +56 adapter_contract_version u32
;   +60 kv_element_type u32
;   +64 total_kv_bytes u64 (non-zero)
;
; Inventory entry (24 bytes):
;   +0 logical_block_id u64
;   +8 physical_slot u64
;   +16 valid_bytes u32 (1..3968)
;   +20 reserved u32 (zero)
; Entries must be strictly increasing by logical_block_id.
;
; flashkv_manifest_build(rdi=buffer, rsi=capacity, rdx=metadata,
;                        rcx=entries, r8=count) -> rax=serialized bytes or -errno.
; flashkv_manifest_validate(rdi=buffer, rsi=serialized_bytes) -> 0 or -EBADMSG.
; flashkv_manifest_matches(rdi=validated_buffer, rsi=metadata) -> 0 or -ESTALE.
; The caller must run flashkv_manifest_validate before identity matching.
;
; The caller owns buffer lifetime, physical-slot uniqueness, adapter tensor-range
; coverage, record readback, and atomic publication to a generation-specific
; manifest filename. This module only validates canonical manifest bytes.

BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_crc32c
%endif

GLOBAL flashkv_manifest_build
GLOBAL flashkv_manifest_validate
GLOBAL flashkv_manifest_matches
%ifdef FLASHKV_STANDALONE_OBJECT
EXTERN flashkv_crc32c
%endif


%define MANIFEST_HEADER_BYTES 128
%define MANIFEST_ENTRY_BYTES 24
%define MANIFEST_MAX_BYTES   0x01000000
%define MANIFEST_MAX_ENTRIES 699045
%define MANIFEST_PAYLOAD     3968
%define MANIFEST_MAGIC       0x31464d4853414c46
%define MANIFEST_VERSION     1
%define MANIFEST_COMMITTED   1
%define EINVAL               22
%define EOVERFLOW            75
%define EBADMSG              74
%define ESTALE               116

SECTION .text
flashkv_manifest_build:
    test    rdi, rdi
    jz      .build_invalid
    test    rdx, rdx
    jz      .build_invalid
    test    rcx, rcx
    jz      .build_invalid
    test    r8d, r8d
    jz      .build_invalid
    cmp     r8d, MANIFEST_MAX_ENTRIES
    ja      .build_invalid
    cmp     qword [rdx], 0
    je      .build_invalid
    cmp     qword [rdx + 64], 0
    je      .build_invalid
    cmp     dword [rdx + 56], 0
    je      .build_invalid
    cmp     dword [rdx + 60], 0
    je      .build_invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                ; destination
    mov     r13, rsi                ; capacity
    mov     r14, rdx                ; metadata
    mov     r15, rcx                ; entries
    mov     ebx, r8d                ; count

    mov     eax, ebx
    imul    rax, MANIFEST_ENTRY_BYTES
    jo      .build_overflow
    add     rax, MANIFEST_HEADER_BYTES
    jc      .build_overflow
    cmp     rax, MANIFEST_MAX_BYTES
    ja      .build_invalid_stack
    cmp     rax, r13
    ja      .build_invalid_stack
    mov     r13, rax                ; exact serialized size

    ; Validate canonical entry ordering, lengths, reserved fields and byte sum.
    xor     r10d, r10d              ; total valid bytes
    xor     r11d, r11d              ; index
    xor     r9d, r9d                ; previous logical id
.entry_check:
    cmp     r11d, ebx
    jae     .entries_checked
    mov     rax, r11
    imul    rax, MANIFEST_ENTRY_BYTES
    lea     rsi, [r15 + rax]
    mov     rax, [rsi]              ; logical id
    test    r11d, r11d
    jz      .first_entry
    cmp     rax, r9
    jbe     .build_invalid_stack
.first_entry:
    mov     r9, rax
    mov     eax, [rsi + 16]
    test    eax, eax
    jz      .build_invalid_stack
    cmp     eax, MANIFEST_PAYLOAD
    ja      .build_invalid_stack
    cmp     dword [rsi + 20], 0
    jne     .build_invalid_stack
    add     r10, rax
    jc      .build_overflow
    inc     r11d
    jmp     .entry_check
.entries_checked:
    cmp     r10, [r14 + 64]
    jne     .build_invalid_stack

    ; Zero the entire serialized range, then write canonical header and entries.
    mov     rdi, r12
    xor     eax, eax
    mov     rcx, r13
    rep stosb
    mov     rax, MANIFEST_MAGIC
    mov     [r12], rax
    mov     word [r12 + 8], MANIFEST_VERSION
    mov     word [r12 + 10], MANIFEST_HEADER_BYTES
    mov     dword [r12 + 12], MANIFEST_COMMITTED
    mov     rax, [r14]
    mov     [r12 + 16], rax
    lea     rdi, [r12 + 24]
    lea     rsi, [r14 + 8]
    mov     ecx, 56
    rep movsb
    mov     rax, [r14 + 64]
    mov     [r12 + 80], rax
    mov     dword [r12 + 88], MANIFEST_PAYLOAD
    mov     dword [r12 + 92], MANIFEST_ENTRY_BYTES
    mov     [r12 + 96], ebx

    lea     rdi, [r12 + MANIFEST_HEADER_BYTES]
    mov     rsi, r15
    mov     rcx, r13
    sub     rcx, MANIFEST_HEADER_BYTES
    rep movsb

    ; Inventory CRC covers every canonical entry byte.
    lea     rdi, [r12 + MANIFEST_HEADER_BYTES]
    mov     esi, r13d
    sub     esi, MANIFEST_HEADER_BYTES
    call    flashkv_crc32c
    mov     [r12 + 100], eax
    ; Header CRC covers bytes [0,104).
    mov     rdi, r12
    mov     esi, 104
    call    flashkv_crc32c
    mov     [r12 + 104], eax
    mov     rax, r13
    jmp     .build_return

.build_invalid_stack:
    mov     rax, -EINVAL
    jmp     .build_return
.build_overflow:
    mov     rax, -EOVERFLOW
.build_return:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.build_invalid:
    mov     rax, -EINVAL
    ret

flashkv_manifest_validate:
    test    rdi, rdi
    jz      .validate_bad
    test    rsi, rsi
    jz      .validate_bad
    cmp     rsi, MANIFEST_HEADER_BYTES + MANIFEST_ENTRY_BYTES
    jb      .validate_bad
    cmp     rsi, MANIFEST_MAX_BYTES
    ja      .validate_bad
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi
    mov     r13, rsi

    mov     rax, MANIFEST_MAGIC
    cmp     [r12], rax
    jne     .validate_corrupt
    cmp     word [r12 + 8], MANIFEST_VERSION
    jne     .validate_corrupt
    cmp     word [r12 + 10], MANIFEST_HEADER_BYTES
    jne     .validate_corrupt
    cmp     dword [r12 + 12], MANIFEST_COMMITTED
    jne     .validate_corrupt
    cmp     qword [r12 + 16], 0
    je      .validate_corrupt
    cmp     qword [r12 + 80], 0
    je      .validate_corrupt
    cmp     dword [r12 + 72], 0
    je      .validate_corrupt
    cmp     dword [r12 + 76], 0
    je      .validate_corrupt
    cmp     dword [r12 + 88], MANIFEST_PAYLOAD
    jne     .validate_corrupt
    cmp     dword [r12 + 92], MANIFEST_ENTRY_BYTES
    jne     .validate_corrupt
    mov     ebx, [r12 + 96]
    test    ebx, ebx
    jz      .validate_corrupt
    cmp     ebx, MANIFEST_MAX_ENTRIES
    ja      .validate_corrupt

    ; Exact length must match 128 + count*24 without overflow.
    mov     eax, ebx
    imul    rax, MANIFEST_ENTRY_BYTES
    jo      .validate_corrupt
    add     rax, MANIFEST_HEADER_BYTES
    jc      .validate_corrupt
    cmp     rax, r13
    jne     .validate_corrupt

    ; Reserved header bytes are zero.
    lea     rdi, [r12 + 108]
    mov     ecx, 20
.reserved:
    cmp     byte [rdi], 0
    jne     .validate_corrupt
    inc     rdi
    loop    .reserved

    ; Header and inventory checksums.
    mov     rdi, r12
    mov     esi, 104
    call    flashkv_crc32c
    cmp     eax, [r12 + 104]
    jne     .validate_corrupt
    lea     rdi, [r12 + MANIFEST_HEADER_BYTES]
    mov     esi, r13d
    sub     esi, MANIFEST_HEADER_BYTES
    call    flashkv_crc32c
    cmp     eax, [r12 + 100]
    jne     .validate_corrupt

    ; Entry invariants and exact sum of valid byte lengths.
    xor     r14d, r14d
    xor     r15d, r15d
    xor     r9d, r9d
.entry_validate:
    cmp     r14d, ebx
    jae     .entries_validated
    mov     eax, r14d
    imul    rax, MANIFEST_ENTRY_BYTES
    lea     rdi, [r12 + MANIFEST_HEADER_BYTES + rax]
    mov     rax, [rdi]
    test    r14d, r14d
    jz      .validate_first
    cmp     rax, r9
    jbe     .validate_corrupt
.validate_first:
    mov     r9, rax
    mov     eax, [rdi + 16]
    test    eax, eax
    jz      .validate_corrupt
    cmp     eax, MANIFEST_PAYLOAD
    ja      .validate_corrupt
    cmp     dword [rdi + 20], 0
    jne     .validate_corrupt
    add     r15, rax
    jc      .validate_corrupt
    inc     r14d
    jmp     .entry_validate
.entries_validated:
    cmp     r15, [r12 + 80]
    jne     .validate_corrupt
    xor     eax, eax
    jmp     .validate_return
.validate_corrupt:
    mov     rax, -EBADMSG
.validate_return:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.validate_bad:
    mov     rax, -EINVAL
    ret

flashkv_manifest_matches:
    test    rdi, rdi
    jz      .matches_invalid
    test    rsi, rsi
    jz      .matches_invalid
    push    r12
    push    r13
    mov     r12, rdi
    mov     r13, rsi
    mov     rax, [r12 + 16]
    cmp     rax, [r13]
    jne     .matches_stale
    lea     rdi, [r12 + 24]
    lea     rsi, [r13 + 8]
    mov     ecx, 56
    cld
    repe cmpsb
    jne     .matches_stale
    mov     rax, [r12 + 80]
    cmp     rax, [r13 + 64]
    jne     .matches_stale
    xor     eax, eax
    jmp     .matches_return
.matches_stale:
    mov     rax, -ESTALE
.matches_return:
    pop     r13
    pop     r12
    ret
.matches_invalid:
    mov     rax, -EINVAL
    ret
