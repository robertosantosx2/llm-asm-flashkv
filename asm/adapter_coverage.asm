; FlashKV adapter v1 tensor-range coverage validator.
; Pure NASM, read-only, no allocation. Caller owns all descriptors and bitmap.
;
; ABI:
;   rdi = validated-or-untrusted manifest buffer (validated internally)
;   rsi = exact manifest byte length
;   rdx = expected tuple[48]:
;           +0 model_fingerprint[32], +32 adapter_version u32,
;           +36 kv_element_type u32, +40 total_kv_bytes u64
;   rcx = tensor table, sorted by tensor_id; 16-byte entries
;   r8  = tensor_count
;   r9  = range table, sorted by (tensor_id, tensor_byte_offset); 40-byte entries
;   [rsp+8]  = range_count
;   [rsp+16] = caller-owned manifest-index bitmap
;   [rsp+24] = bitmap capacity in bytes
;
; Returns 0 only for exact, gap-free coverage of every tensor and manifest entry.
; -EINVAL: invalid pointers/counts/capacity; -ESTALE: compatibility mismatch;
; -EBADMSG: malformed/duplicate/gapped/overlapping/out-of-range layout;
; -EOVERFLOW: checked arithmetic overflow.
;
; This validates byte layout only. It does not allocate, restore, unpack or publish KV.

BITS 64
DEFAULT REL
GLOBAL flashkv_adapter_coverage_validate

%define EINVAL 22
%define EOVERFLOW 75
%define EBADMSG 74
%define ESTALE 116
%define MANIFEST_HEADER 128
%define MANIFEST_ENTRY 24
%define TENSOR_DESC 16
%define RANGE_DESC 40
%define MAX_DESCRIPTORS 699045

SECTION .text
flashkv_adapter_coverage_validate:
    ; Preserve original stack arguments before changing RSP.
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 120                ; aligned for calls; locals through +112

    mov     [rsp + 0], rdi          ; manifest
    mov     [rsp + 8], rsi          ; manifest bytes
    mov     [rsp + 16], rdx         ; expected tuple
    mov     [rsp + 24], rcx         ; tensors
    mov     [rsp + 32], r8          ; tensor count
    mov     [rsp + 40], r9          ; ranges
    mov     rax, [rsp + 176]        ; original [rsp+8]
    mov     [rsp + 48], rax         ; range count
    mov     rax, [rsp + 184]        ; original [rsp+16]
    mov     [rsp + 56], rax         ; bitmap
    mov     rax, [rsp + 192]        ; original [rsp+24]
    mov     [rsp + 64], rax         ; bitmap bytes

    test    rdi, rdi
    jz      .invalid
    test    rdx, rdx
    jz      .invalid
    test    rcx, rcx
    jz      .invalid
    test    r8, r8
    jz      .invalid
    test    r9, r9
    jz      .invalid
    test    rax, rax
    jz      .invalid
    cmp     r8, MAX_DESCRIPTORS
    ja      .invalid
    cmp     qword [rsp + 48], MAX_DESCRIPTORS
    ja      .invalid

    ; Manifest is never trusted until its own exact structure and CRCs pass.
    mov     rdi, [rsp + 0]
    mov     rsi, [rsp + 8]
    call    flashkv_manifest_validate
    test    rax, rax
    js      .return

    mov     rbx, [rsp + 0]           ; manifest
    mov     rbp, [rsp + 16]          ; expected tuple
    mov     r12, [rsp + 24]          ; tensor table
    mov     r13, [rsp + 40]          ; range table
    mov     r14, [rsp + 56]          ; bitmap
    mov     r15, [rsp + 32]          ; tensor count

    ; Exact compatibility tuple: fingerprint, adapter version, KV type, bytes.
    lea     rdi, [rbx + 24]
    mov     rsi, rbp
    mov     ecx, 32
    cld
    repe cmpsb
    jne     .stale
    mov     eax, [rbx + 72]
    cmp     eax, [rbp + 32]
    jne     .stale
    mov     eax, [rbx + 76]
    cmp     eax, [rbp + 36]
    jne     .stale
    mov     rax, [rbx + 80]
    cmp     rax, [rbp + 40]
    jne     .stale

    mov     ebp, [rbx + 96]          ; manifest entry count
    cmp     [rsp + 48], rbp
    jne     .bad
    test    ebp, ebp
    jz      .bad
    test    r15, r15
    jz      .bad

    ; Require ceil(entry_count/8) bytes and clear exactly that bitmap range.
    mov     eax, ebp
    add     eax, 7
    jc      .overflow
    shr     eax, 3
    cmp     rax, [rsp + 64]
    ja      .invalid
    mov     rdi, r14
    mov     rcx, rax
    xor     eax, eax
    cld
    rep stosb

    ; Validate tensor table, including strict ID ordering, type and total extent.
    xor     r8d, r8d                 ; tensor index
    xor     r9d, r9d                 ; aggregate tensor bytes
    xor     r10d, r10d               ; previous tensor id
.tensor_check:
    cmp     r8, r15
    jae     .tensor_sum_done
    mov     rax, r8
    shl     rax, 4
    lea     rdi, [r12 + rax]
    mov     eax, [rdi]               ; tensor_id
    test    r8d, r8d
    jz      .tensor_first
    cmp     eax, r10d
    jbe     .bad
.tensor_first:
    mov     r10d, eax
    cmp     dword [rdi + 4], [rbx + 76]
    jne     .stale
    mov     rax, [rdi + 8]
    test    rax, rax
    jz      .bad
    add     r9, rax
    jc      .overflow
    inc     r8
    jmp     .tensor_check
.tensor_sum_done:
    cmp     r9, [rbx + 80]
    jne     .bad

    ; Consume sorted ranges tensor by tensor. Each tensor must be covered [0,size).
    xor     r8d, r8d                 ; tensor index
    xor     r9d, r9d                 ; range index
.tensor_ranges:
    cmp     r8, r15
    jae     .all_tensors_done
    mov     rax, r8
    shl     rax, 4
    lea     rdi, [r12 + rax]
    mov     r10d, [rdi]              ; current tensor id
    mov     r11, [rdi + 8]           ; exact tensor extent
    xor     r14d, r14d               ; expected next byte offset
    xor     r15d, r15d               ; ranges consumed for this tensor

.range_loop:
    cmp     r9, [rsp + 48]
    jae     .tensor_ranges_done
    mov     rax, r9
    imul    rax, RANGE_DESC
    lea     rsi, [r13 + rax]
    mov     eax, [rsi + 4]           ; range tensor_id
    cmp     eax, r10d
    jb      .bad                     ; unsorted or references absent tensor
    ja      .tensor_ranges_done     ; next tensor begins later

    ; Range offset must equal current end: rejects gaps and overlaps.
    mov     rax, [rsi + 16]
    cmp     rax, r14
    jne     .bad
    mov     ecx, [rsi + 24]          ; byte_length
    test    ecx, ecx
    jz      .bad
    mov     rdx, rax
    add     rdx, rcx
    jc      .overflow
    cmp     rdx, r11
    ja      .bad

    ; Exact adapter element type and zero reserved field.
    mov     eax, [rsi + 28]
    cmp     eax, [rbx + 76]
    jne     .stale
    cmp     qword [rsi + 32], 0
    jne     .bad

    ; Manifest index must be in range and occur exactly once.
    mov     eax, [rsi + 0]
    cmp     eax, ebp
    jae     .bad
    mov     rax, rax
    mov     rcx, rax
    shr     rcx, 3
    cmp     rcx, [rsp + 64]
    jae     .bad
    lea     rdi, [r14 + rcx]         ; bitmap base is restored below
    ; r14 currently holds end offset, so use saved bitmap pointer.
    mov     rdi, [rsp + 56]
    add     rdi, rcx
    mov     eax, [rsi + 0]
    and     eax, 7
    mov     ecx, eax
    mov     eax, 1
    shl     eax, cl
    test    byte [rdi], al
    jnz     .bad
    or      byte [rdi], al

    ; Range logical block ID and byte length must exactly match its manifest entry.
    mov     eax, [rsi + 0]
    imul    rax, MANIFEST_ENTRY
    lea     rdi, [rbx + MANIFEST_HEADER + rax]
    mov     rax, [rdi]
    cmp     rax, [rsi + 8]
    jne     .bad
    mov     eax, [rdi + 16]
    cmp     eax, [rsi + 24]
    jne     .bad

    mov     r14, rdx                 ; advance exact coverage end
    inc     r9
    inc     r15
    jmp     .range_loop

.tensor_ranges_done:
    test    r15, r15
    jz      .bad                     ; empty tensor is not permitted
    cmp     r14, r11
    jne     .bad                     ; final extent must match exactly
    inc     r8
    jmp     .tensor_ranges

.all_tensors_done:
    cmp     r9, [rsp + 48]
    jne     .bad                     ; no ranges may remain
    xor     eax, eax
    jmp     .return

.invalid:
    mov     rax, -EINVAL
    jmp     .return
.stale:
    mov     rax, -ESTALE
    jmp     .return
.bad:
    mov     rax, -EBADMSG
    jmp     .return
.overflow:
    mov     rax, -EOVERFLOW
.return:
    add     rsp, 120
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
