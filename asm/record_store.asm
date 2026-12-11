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
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_record_validate
EXTERN flashkv_pwrite_full
EXTERN flashkv_fdatasync
EXTERN flashkv_pread_full
EXTERN flashkv_record_matches
EXTERN flashkv_slotmap_init
EXTERN flashkv_slot_mark_used
EXTERN flashkv_index_init
EXTERN flashkv_record_session_matches
EXTERN flashkv_index_insert
%endif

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

; Bounded recovery lookup. Scan at most max_records fixed-size slots and return
; the first structurally valid record whose full identity matches expected.
; Invalid/corrupt/truncated slots are skipped; unexpected I/O errors propagate.
; flashkv_record_scan_next(rdi=fd, rsi=scratch_record, rdx=start_offset,
;                           rcx=file_limit, r8=expected_metadata,
;                           r9=max_records) -> rax=found offset or negative errno.
%define ENOENT 2
%define E2BIG 7
GLOBAL flashkv_record_scan_next
flashkv_record_scan_next:
    test    rdi, rdi
    js      .scan_invalid
    test    rsi, rsi
    jz      .scan_invalid
    test    r8, r8
    jz      .scan_invalid
    test    r9, r9
    jz      .scan_invalid
    test    rcx, rcx
    jz      .scan_invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 16
    mov     r12, rdi                 ; fd
    mov     r13, rsi                 ; scratch record
    mov     r14, rdx                 ; current offset
    mov     r15, rcx                 ; configured file extent
    mov     [rsp], r8                ; expected metadata
    mov     rbx, r9                  ; remaining scan budget

    test    r15, r15
    js      .scan_invalid_stack
    test    r14, r14
    js      .scan_invalid_stack
    test    r14, RECORD_BYTES - 1
    jnz     .scan_invalid_stack

.scan_loop:
    ; Stop cleanly when no complete record remains inside the configured extent.
    mov     rax, r14
    add     rax, RECORD_BYTES
    jc      .scan_no_entry
    test    rax, rax
    js      .scan_no_entry
    cmp     rax, r15
    ja      .scan_no_entry

    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, r14
    mov     rcx, r15
    call    flashkv_record_load
    test    rax, rax
    jz      .scan_match
    cmp     rax, -EBADMSG
    je      .scan_advance
    cmp     rax, -ENODATA
    je      .scan_advance
    jmp     .scan_return

.scan_match:
    mov     rdi, r13
    mov     rsi, [rsp]
    call    flashkv_record_matches
    test    rax, rax
    jz      .scan_found
    cmp     rax, -ESTALE
    jne     .scan_return

.scan_advance:
    add     r14, RECORD_BYTES
    jc      .scan_no_entry
    dec     rbx
    jnz     .scan_loop
    ; Distinguish an exhausted budget from reaching the end of the file extent.
    mov     rax, r14
    add     rax, RECORD_BYTES
    jc      .scan_no_entry
    test    rax, rax
    js      .scan_no_entry
    cmp     rax, r15
    ja      .scan_no_entry
    mov     rax, -E2BIG
    jmp     .scan_return

.scan_found:
    mov     rax, r14
    jmp     .scan_return
.scan_no_entry:
    mov     rax, -ENOENT
    jmp     .scan_return
.scan_invalid_stack:
    mov     rax, -EINVAL
.scan_return:
    add     rsp, 16
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.scan_invalid:
    mov     rax, -EINVAL
    ret

; Rebuild an empty caller-owned slot bitmap from records matching one session.
; The caller must provide ceil(slot_count/64)*8 bytes of 8-byte-aligned map memory.
; flashkv_slotmap_rebuild(rdi=fd, rsi=scratch_record, rdx=slotmap,
;                         rcx=slot_count, r8=file_limit,
;                         r9=expected_metadata) -> number of occupied slots
; or negative errno. Corrupt/truncated/stale records remain free.
GLOBAL flashkv_slotmap_rebuild
flashkv_slotmap_rebuild:
    test    rdi, rdi
    js      .rebuild_invalid
    test    rsi, rsi
    jz      .rebuild_invalid
    test    rdx, rdx
    jz      .rebuild_invalid
    test    rcx, rcx
    jz      .rebuild_invalid
    test    r8, r8
    jz      .rebuild_invalid
    test    r9, r9
    jz      .rebuild_invalid

    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 24                  ; 16 bytes locals plus call-alignment padding
    mov     r12, rdi                 ; fd
    mov     r13, rsi                 ; scratch record
    mov     r14, rdx                 ; slotmap
    mov     r15, rcx                 ; slot_count
    mov     rbp, r8                  ; file_limit
    mov     [rsp], r9                ; expected metadata
    mov     [rsp + 8], r8            ; preserve file limit across nested calls
    test    rbp, rbp
    js      .rebuild_invalid_stack
    mov     rax, rbp
    shr     rax, 12
    cmp     r15, rax
    ja      .rebuild_invalid_stack

    ; Initialize exactly the bitmap words needed for this slot count.
    mov     rax, r15
    add     rax, 63
    jc      .rebuild_invalid_stack
    shr     rax, 6
    shl     rax, 3
    mov     rdi, r14
    mov     rsi, r15
    mov     rdx, rax
    call    flashkv_slotmap_init
    test    rax, rax
    js      .rebuild_return

    xor     ebx, ebx                 ; slot index
    xor     ebp, ebp                 ; matched/occupied count
.rebuild_loop:
    cmp     rbx, r15
    jae     .rebuild_done
    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, rbx
    shl     rdx, 12
    mov     rcx, [rsp + 8]           ; file_limit saved below
    call    flashkv_record_load
    test    rax, rax
    jz      .rebuild_identity
    cmp     rax, -EBADMSG
    je      .rebuild_next
    cmp     rax, -ENODATA
    je      .rebuild_next
    jmp     .rebuild_return

.rebuild_identity:
    mov     rdi, r13
    mov     rsi, [rsp]
    call    flashkv_record_matches
    test    rax, rax
    jz      .rebuild_mark
    cmp     rax, -ESTALE
    jne     .rebuild_return
    jmp     .rebuild_next

.rebuild_mark:
    mov     rdi, r14
    mov     rsi, r15
    mov     rdx, rbx
    call    flashkv_slot_mark_used
    test    rax, rax
    js      .rebuild_return
    inc     rbp

.rebuild_next:
    inc     rbx
    jmp     .rebuild_loop

.rebuild_done:
    mov     rax, rbp
.rebuild_return:
    add     rsp, 24
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.rebuild_invalid_stack:
    mov     rax, -EINVAL
    jmp     .rebuild_return
.rebuild_invalid:
    mov     rax, -EINVAL
    ret

; Rebuild a session-scoped logical-ID index from validated records.
; The caller provides table memory for capacity*32 bytes and a scratch record.
; flashkv_index_rebuild(rdi=fd, rsi=scratch_record, rdx=index_table,
;                       rcx=index_capacity_pow2, r8=file_limit,
;                       r9=expected_metadata) -> indexed count or negative errno.
; Corrupt/truncated/stale records are skipped. Duplicate logical IDs with
; conflicting physical locations/generations and index exhaustion are errors.
GLOBAL flashkv_index_rebuild
%ifdef FLASHKV_STANDALONE_OBJECT
EXTERN flashkv_record_validate
EXTERN flashkv_pwrite_full
EXTERN flashkv_fdatasync
EXTERN flashkv_pread_full
EXTERN flashkv_slotmap_init
EXTERN flashkv_slot_mark_used
EXTERN flashkv_index_init
EXTERN flashkv_record_session_matches
EXTERN flashkv_index_insert
%endif

flashkv_index_rebuild:
    test    rdi, rdi
    js      .index_rebuild_invalid
    test    rsi, rsi
    jz      .index_rebuild_invalid
    test    rdx, rdx
    jz      .index_rebuild_invalid
    test    rcx, rcx
    jz      .index_rebuild_invalid
    test    r8, r8
    jz      .index_rebuild_invalid
    test    r9, r9
    jz      .index_rebuild_invalid

    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 24
    mov     r12, rdi                 ; fd
    mov     r13, rsi                 ; scratch record
    mov     r14, rdx                 ; index table
    mov     r15, rcx                 ; index capacity
    mov     rbp, r8                  ; configured file extent
    mov     [rsp], r9                ; expected session/model metadata
    mov     qword [rsp + 16], 0      ; indexed record count
    test    rbp, rbp
    js      .index_rebuild_invalid_stack

    ; Initialize fixed-capacity table; caller guarantees capacity*32 bytes.
    mov     rax, r15
    shr     rax, 59
    jnz     .index_rebuild_invalid_stack
    mov     rax, r15
    shl     rax, 5
    mov     rdi, r14
    mov     rsi, r15
    mov     rdx, rax
    call    flashkv_index_init
    test    rax, rax
    js      .index_rebuild_return

    mov     rax, rbp
    shr     rax, 12
    mov     [rsp + 8], rax           ; complete record slots in file extent
    xor     ebx, ebx

.index_rebuild_loop:
    cmp     rbx, [rsp + 8]
    jae     .index_rebuild_done
    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, rbx
    shl     rdx, 12
    mov     rcx, rbp
    call    flashkv_record_load
    test    rax, rax
    jz      .index_rebuild_session
    cmp     rax, -EBADMSG
    je      .index_rebuild_next
    cmp     rax, -ENODATA
    je      .index_rebuild_next
    jmp     .index_rebuild_return

.index_rebuild_session:
    mov     rdi, r13
    mov     rsi, [rsp]
    call    flashkv_record_session_matches
    test    rax, rax
    jz      .index_rebuild_insert
    cmp     rax, -ESTALE
    jne     .index_rebuild_return
    jmp     .index_rebuild_next

.index_rebuild_insert:
    mov     rdi, r14
    mov     rsi, r15
    mov     rdx, [r13 + 72]          ; logical block ID
    mov     rcx, rbx                 ; physical slot
    mov     r8, [r13 + 16]           ; record generation
    call    flashkv_index_insert
    test    rax, rax
    js      .index_rebuild_return
    inc     qword [rsp + 16]

.index_rebuild_next:
    inc     rbx
    jmp     .index_rebuild_loop

.index_rebuild_done:
    mov     rax, [rsp + 16]
    jmp     .index_rebuild_return
.index_rebuild_invalid_stack:
    mov     rax, -EINVAL
.index_rebuild_return:
    add     rsp, 24
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.index_rebuild_invalid:
    mov     rax, -EINVAL
    ret
