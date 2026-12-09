; Strict v1 model-adapter tensor-range coverage validator.
; No allocation, I/O, libc, model mutation or restore publication.
;
; flashkv_adapter_coverage_validate(
;   rdi=validated manifest buffer, rsi=serialized bytes,
;   rdx=expected model fingerprint[32], rcx=expected adapter version,
;   r8d=expected KV element type, r9=expected total KV bytes,
;   [rsp+8]=tensor table, [rsp+16]=tensor count,
;   [rsp+24]=range table, [rsp+32]=range count,
;   [rsp+40]=entry bitmap, [rsp+48]=bitmap capacity bytes)
; The manifest serialized byte count is passed in rsi.
; Returns 0 on exact coverage; -EINVAL/-EBADMSG/-ESTALE/-EOVERFLOW otherwise.
;
; Tensor descriptor (16): tensor_id u32, element_type u32, total_bytes u64.
; Range descriptor (40): manifest_index u32, tensor_id u32,
;   logical_block_id u64, tensor_offset u64, byte_length u32,
;   element_type u32, reserved u64.
; Limits: tensors <= 65536; ranges <= manifest v1 max (699045).

BITS 64
DEFAULT REL
GLOBAL flashkv_adapter_coverage_validate

%define EINVAL 22
%define EOVERFLOW 75
%define EBADMSG 74
%define ESTALE 116
%define MAX_TENSORS 65536
%define MAX_RANGES 699045
%define MANIFEST_HEADER_BYTES 128
%define MANIFEST_ENTRY_BYTES 24
%define MANIFEST_MAX_BYTES 0x01000000

SECTION .text
flashkv_adapter_coverage_validate:
    test    rdi, rdi
    jz      .invalid
    test    rdx, rdx
    jz      .invalid
    test    rcx, rcx
    jz      .invalid
    test    r8d, r8d
    jz      .invalid
    test    r9, r9
    jz      .invalid
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 88
    mov     r12, rdi                ; manifest
    mov     [rsp + 40], rdx         ; expected model fingerprint
    mov     ebx, ecx                 ; expected adapter version (callee-saved)
    mov     [rsp + 76], r8d         ; expected element type
    mov     [rsp + 24], r9          ; expected total bytes
    mov     [rsp + 32], rsi         ; manifest serialized bytes
    mov     r14, [rsp + 144]        ; tensor table
    mov     rax, [rsp + 152]        ; tensor count
    mov     [rsp], rax
    mov     rax, [rsp + 160]        ; range table
    mov     [rsp + 48], rax
    mov     rax, [rsp + 168]        ; range count
    mov     [rsp + 8], rax
    mov     rbp, [rsp + 176]        ; entry bitmap
    mov     rax, [rsp + 184]        ; bitmap capacity bytes
    mov     [rsp + 16], rax

    test    r14, r14
    jz      .invalid_stack
    test    ebx, ebx
    jz      .invalid_stack
    cmp     qword [rsp + 48], 0
    je      .invalid_stack
    test    rbp, rbp
    jz      .invalid_stack
    mov     rax, [rsp]
    test    rax, rax
    jz      .invalid_stack
    cmp     rax, MAX_TENSORS
    ja      .invalid_stack
    mov     rax, [rsp + 8]
    test    rax, rax
    jz      .invalid_stack
    cmp     rax, MAX_RANGES
    ja      .invalid_stack

    ; Structural validation precedes all manifest field use.
    mov     rdi, r12
    mov     rsi, [rsp + 32]         ; manifest serialized bytes
    call    flashkv_manifest_validate
    test    rax, rax
    js      .return

    ; Adapter identity must exactly match the validated manifest.
    ; Compare the 32-byte model fingerprint as four fixed qwords.
    mov     rdx, [rsp + 40]
    mov     rax, [r12 + 40]
    cmp     rax, [rdx]
    jne     .stale
    mov     rax, [r12 + 48]
    cmp     rax, [rdx + 8]
    jne     .stale
    mov     rax, [r12 + 56]
    cmp     rax, [rdx + 16]
    jne     .stale
    mov     rax, [r12 + 64]
    cmp     rax, [rdx + 24]
    jne     .stale
    ; This implementation accepts contract v1 only; both manifest and
    ; adapter expectation must name v1. Future versions need a new validator.
    cmp     dword [r12 + 72], 1
    jne     .stale
    cmp     ebx, 1
    jne     .stale
    mov     eax, [r12 + 76]
    cmp     eax, [rsp + 76]
    jne     .stale
    mov     rax, [r12 + 80]
    cmp     rax, [rsp + 24]
    jne     .stale

    ; The range count must cover every manifest inventory entry exactly once.
    mov     eax, [r12 + 96]
    mov     [rsp + 56], rax
    cmp     rax, [rsp + 8]
    jne     .bad
    ; Bitmap must hold ceil(manifest_count / 8) bytes; clear it.
    add     rax, 7
    jc      .overflow
    shr     rax, 3
    cmp     rax, [rsp + 16]
    ja      .invalid_stack
    mov     rdi, rbp
    mov     rcx, rax
    xor     eax, eax
    cld
    rep stosb

    ; Validate tensor table: sorted unique IDs, homogeneous type, nonzero
    ; extents, checked sum exactly equal to adapter/manifest total bytes.
    xor     ebx, ebx
    xor     r10, r10                ; previous tensor ID
    xor     r11, r11                ; sum of tensor extents
.tensor_loop:
    cmp     rbx, [rsp]
    jae     .tensor_done
    mov     rax, rbx
    shl     rax, 4
    lea     rsi, [r14 + rax]
    mov     eax, [rsi]              ; tensor_id
    test    ebx, ebx
    jz      .tensor_first
    cmp     eax, r10d
    jbe     .bad
.tensor_first:
    mov     r10d, eax
    mov     eax, [rsi + 4]
    cmp     eax, [rsp + 44]
    jne     .stale
    mov     rax, [rsi + 8]
    test    rax, rax
    jz      .bad
    add     r11, rax
    jc      .overflow
    inc     rbx
    jmp     .tensor_loop
.tensor_done:
    cmp     r11, [rsp + 24]
    jne     .stale

    ; Merge-walk the sorted range table against the sorted tensor table.
    ; Each tensor must be covered contiguously from offset 0 to total_bytes.
    xor     ebx, ebx                ; range index
    xor     r10d, r10d              ; current tensor index
    xor     r11, r11                ; current tensor end offset
.range_loop:
    cmp     rbx, [rsp + 8]
    jae     .ranges_done
    mov     rax, rbx
    imul    rax, 40
    mov     rdx, [rsp + 48]
    lea     rsi, [rdx + rax]
    mov     eax, [rsi]              ; manifest entry index
    cmp     rax, [rsp + 56]
    jae     .bad
    ; Explicit bounded duplicate scan (also independent of bitmap contents).
    xor     ecx, ecx
.duplicate_scan:
    cmp     rcx, rbx
    jae     .unique_index
    mov     rdx, rcx
    imul    rdx, 40
    mov     rdi, [rsp + 48]
    cmp     eax, [rdi + rdx]
    je      .bad
    inc     rcx
    jmp     .duplicate_scan
.unique_index:
    ; Record the unique manifest index in the caller-owned coverage bitmap.
    mov     rdx, rax
    mov     rcx, rdx
    shr     rcx, 3
    lea     rdi, [rbp + rcx]
    and     edx, 7
    mov     ecx, edx
    mov     edx, 1
    shl     edx, cl
    or      byte [rdi], dl

    ; Range identity and representation must match its manifest entry.
    mov     eax, [rsi + 4]          ; tensor_id
    mov     rdx, r10
    shl     rdx, 4
    lea     rdi, [r14 + rdx]
    cmp     eax, [rdi]              ; current tensor ID
    je      .same_tensor
    ; Transition only to the immediately next tensor, after exact coverage.
    mov     rdx, [rdi + 8]
    cmp     r11, rdx
    jne     .bad
    inc     r10d
    cmp     r10, [rsp]
    jae     .bad
    mov     r11, 0
    mov     rdx, r10
    shl     rdx, 4
    lea     rdi, [r14 + rdx]
    cmp     eax, [rdi]
    jne     .bad                     ; rejects skipped/unknown tensor IDs
.same_tensor:
    mov     rdx, [rsi + 8]          ; logical_block_id
    mov     ecx, [rsi]              ; manifest entry index
    imul    rcx, MANIFEST_ENTRY_BYTES
    lea     rax, [r12 + MANIFEST_HEADER_BYTES + rcx]
    cmp     rdx, [rax]
    jne     .stale
    mov     edx, [rsi + 24]         ; byte_length
    test    edx, edx
    jz      .bad
    cmp     edx, [rax + 16]         ; exact manifest valid_bytes
    jne     .stale
    mov     edx, [rsi + 28]         ; range element type
    cmp     edx, [rsp + 76]
    jne     .stale
    cmp     qword [rsi + 32], 0
    jne     .bad

    ; Range offset must equal the previous end; checked end <= tensor extent.
    mov     rax, [rsi + 16]         ; tensor byte offset
    cmp     rax, r11
    jne     .bad
    mov     edx, [rsi + 24]
    add     rax, rdx
    jc      .overflow
    cmp     rax, [rdi + 8]
    ja      .bad
    mov     r11, rax
    inc     rbx
    jmp     .range_loop

.ranges_done:
    ; Final tensor must be fully covered; all tensors must have appeared.
    mov     rax, r10
    inc     rax
    cmp     rax, [rsp]
    jne     .bad
    mov     rdx, r10
    shl     rdx, 4
    lea     rdi, [r14 + rdx]
    cmp     r11, [rdi + 8]
    jne     .bad
    xor     eax, eax
    jmp     .return

.stale:
    mov     eax, -ESTALE
    cdqe
    jmp     .return
.bad:
    mov     eax, -EBADMSG
    cdqe
    jmp     .return
.overflow:
    mov     eax, -EOVERFLOW
    cdqe
    jmp     .return
.invalid_stack:
    mov     eax, -EINVAL
    cdqe
.return:
    add     rsp, 88
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.invalid:
    mov     rax, -EINVAL
    ret
