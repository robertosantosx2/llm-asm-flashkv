; Crash-conscious FlashKV v1 record replacement using a managed regular file.
; All I/O is direct NASM syscall wrappers; no raw block-device access.
;
; flashkv_record_commit(rdi=fd, rsi=record[4096], rdx=record_offset,
;                       rcx=configured_file_limit)
;   Returns 0 only after the final fdatasync, otherwise negative errno.
;   Offset must be 4096-aligned and [offset, offset+4096) must fit within
;   configured_file_limit and signed Linux off_t range.
;
; Protocol: zero 128-byte header + fdatasync; padded payload + fdatasync;
; committed header + fdatasync. A failure at any phase returns an error.
; The caller must pass a structurally valid committed record and must have
; exclusive ownership of the target record during replacement.

BITS 64
DEFAULT REL
GLOBAL flashkv_record_commit

%define RECORD_BYTES       4096
%define HEADER_BYTES       128
%define PAYLOAD_BYTES      3968
%define EINVAL             22
%define EOVERFLOW          75
%define ENODATA            61

SECTION .text
flashkv_record_commit:
    test    rdi, rdi
    js      .invalid
    test    rsi, rsi
    jz      .invalid
    test    rcx, rcx
    jz      .invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, HEADER_BYTES        ; zero/invalid header scratch, aligned
    mov     r12, rdi                 ; fd
    mov     r13, rsi                 ; record
    mov     r14, rdx                 ; record offset
    mov     r15, rcx                 ; configured maximum file extent
    test    r15, r15
    js      .invalid_stack

    ; Validate non-negative aligned offset and checked end against both limits.
    test    r14, r14
    js      .invalid_stack
    test    r14, RECORD_BYTES - 1
    jnz     .invalid_stack
    mov     rax, r14
    add     rax, RECORD_BYTES
    jc      .overflow_stack
    test    rax, rax
    js      .overflow_stack
    cmp     rax, r15
    ja      .invalid_stack

    ; Only a fully constructed, committed v1 record can be persisted.
    mov     rdi, r13
    call    flashkv_record_validate
    test    rax, rax
    js      .return_stack

    ; Phase 1: invalidate the old header, then force it to stable storage.
    mov     rdi, rsp
    xor     eax, eax
    mov     ecx, HEADER_BYTES / 8
    cld
    rep stosq
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, HEADER_BYTES
    mov     rcx, r14
    call    flashkv_pwrite_full
    test    rax, rax
    js      .return_stack
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    js      .return_stack

    ; Phase 2: write the complete padded payload, then sync.
    mov     rdi, r12
    lea     rsi, [r13 + HEADER_BYTES]
    mov     edx, PAYLOAD_BYTES
    lea     rcx, [r14 + HEADER_BYTES]
    call    flashkv_pwrite_full
    test    rax, rax
    js      .return_stack
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    js      .return_stack

    ; Phase 3: publish the committed header last, then sync once more.
    mov     rdi, r12
    mov     rsi, r13
    mov     edx, HEADER_BYTES
    mov     rcx, r14
    call    flashkv_pwrite_full
    test    rax, rax
    js      .return_stack
    mov     rdi, r12
    call    flashkv_fdatasync
    test    rax, rax
    js      .return_stack

    xor     eax, eax
    jmp     .return_stack

.invalid_stack:
    mov     rax, -EINVAL
    jmp     .return_stack
.overflow_stack:
    mov     rax, -EOVERFLOW
.return_stack:
    add     rsp, HEADER_BYTES
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.invalid:
    mov     rax, -EINVAL
    ret

; Read one record from a bounded managed file and validate it before returning.
; flashkv_record_load(rdi=fd, rsi=record_buffer[4096], rdx=offset,
;                     rcx=configured_file_limit) -> 0 or negative errno.
; Invalid, truncated, or corrupt records are rejected and must remain cache misses.
GLOBAL flashkv_record_load
flashkv_record_load:
    test    rdi, rdi
    js      .load_invalid
    test    rsi, rsi
    jz      .load_invalid
    test    rcx, rcx
    jz      .load_invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                 ; fd
    mov     r13, rsi                 ; destination record buffer
    mov     r14, rdx                 ; record offset
    mov     r15, rcx                 ; configured file extent
    test    r15, r15
    js      .load_invalid_stack
    test    r14, r14
    js      .load_invalid_stack
    test    r14, RECORD_BYTES - 1
    jnz     .load_invalid_stack
    mov     rax, r14
    add     rax, RECORD_BYTES
    jc      .load_overflow
    test    rax, rax
    js      .load_overflow
    cmp     rax, r15
    ja      .load_invalid_stack

    mov     rdi, r12
    mov     rsi, r13
    mov     edx, RECORD_BYTES
    mov     rcx, r14
    call    flashkv_pread_full
    test    rax, rax
    js      .load_return
    cmp     rax, RECORD_BYTES
    jne     .load_truncated

    mov     rdi, r13
    call    flashkv_record_validate
    jmp     .load_return

.load_truncated:
    mov     rax, -ENODATA
    jmp     .load_return
.load_invalid_stack:
    mov     rax, -EINVAL
    jmp     .load_return
.load_overflow:
    mov     rax, -EOVERFLOW
.load_return:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.load_invalid:
    mov     rax, -EINVAL
    ret
