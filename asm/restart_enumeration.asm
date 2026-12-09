; Bounded Linux getdents64 record parser and canonical manifest filename codec.
; Pure NASM helpers: no allocation, no syscalls, no libc.
;
; flashkv_getdents64_next(rdi=buffer, rsi=bytes_returned, rdx=cursor,
;                         rcx=entry_out[32])
;   -> next cursor, -ENOENT at end, -EINVAL for bad arguments,
;      -EBADMSG for malformed/truncated dirent.
; entry_out:
;   +0 name pointer (into caller buffer), +8 name length,
;   +16 inode, +24 d_type byte, +26 d_reclen word.
;
; flashkv_manifest_name_parse(rdi=basename, rsi=identity_out[24])
;   -> 0 or -EINVAL. Output: session_id[16], generation u64 (native LE).
; Grammar: s-<32 lowercase hex>-g-<16 lowercase hex>.mf1 (57 bytes).
; Generation zero and uppercase/non-hex characters are rejected.

BITS 64
DEFAULT REL
GLOBAL flashkv_getdents64_read
GLOBAL flashkv_getdents64_next
GLOBAL flashkv_manifest_name_parse

%define EINVAL 22
%define ENOENT 2
%define EBADMSG 74
%define EINTR 4
%define SYS_getdents64 217
%define GETDENTS64_MAX_BYTES 0x00100000
%define DIRENT64_NAME_OFF 19
%define DIRENT64_MIN 20
%define MANIFEST_NAME_LEN 57

SECTION .text

; flashkv_getdents64_read(rdi=directory_fd, rsi=buffer, rdx=capacity)
; -> bytes returned (0 at EOF) or negative errno. Retries EINTR.
; Caller owns the buffer; capacity is bounded to 1 MiB.
flashkv_getdents64_read:
    test    edi, edi
    js      .read_invalid
    test    rsi, rsi
    jz      .read_invalid
    cmp     rdx, DIRENT64_MIN
    jb      .read_invalid
    cmp     rdx, GETDENTS64_MAX_BYTES
    ja      .read_invalid
.read_retry:
    mov     eax, SYS_getdents64
    syscall
    cmp     rax, -EINTR
    je      .read_retry
    ret
.read_invalid:
    mov     rax, -EINVAL
    ret

flashkv_getdents64_next:
    test    rdi, rdi
    jz      .dir_invalid
    test    rcx, rcx
    jz      .dir_invalid
    test    rsi, rsi
    js      .dir_invalid
    test    rdx, rdx
    js      .dir_invalid
    cmp     rdx, rsi
    ja      .dir_corrupt
    je      .dir_end

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                ; buffer
    mov     r13, rsi                ; bytes returned
    mov     r14, rdx                ; cursor
    mov     r15, rcx                ; output

    mov     rax, r13
    sub     rax, r14                ; remaining bytes
    cmp     rax, DIRENT64_MIN
    jb      .dir_bad_stack

    lea     rbx, [r12 + r14]
    movzx   eax, word [rbx + 16]    ; d_reclen
    cmp     eax, DIRENT64_MIN
    jb      .dir_bad_stack
    cmp     rax, r13
    ja      .dir_bad_stack
    mov     rdx, r14
    add     rdx, rax
    jc      .dir_bad_stack
    cmp     rdx, r13
    ja      .dir_bad_stack

    ; Require a NUL within the record's name area. Empty names are invalid.
    lea     rsi, [rbx + DIRENT64_NAME_OFF]
    mov     ecx, eax
    sub     ecx, DIRENT64_NAME_OFF
    jz      .dir_bad_stack
    xor     edx, edx
.name_scan:
    cmp     edx, ecx
    jae     .dir_bad_stack
    cmp     byte [rsi + rdx], 0
    je      .name_found
    inc     edx
    jmp     .name_scan
.name_found:
    test    edx, edx
    jz      .dir_bad_stack

    mov     [r15], rsi
    mov     [r15 + 8], rdx
    mov     rax, [rbx]
    mov     [r15 + 16], rax
    mov     al, [rbx + 18]
    mov     [r15 + 24], al
    movzx   eax, word [rbx + 16]
    mov     [r15 + 26], ax
    mov     rax, r14
    movzx   edx, word [rbx + 16]
    add     rax, rdx
    jmp     .dir_return

.dir_bad_stack:
    mov     rax, -EBADMSG
.dir_return:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.dir_end:
    mov     rax, -ENOENT
    ret
.dir_corrupt:
    mov     rax, -EBADMSG
    ret
.dir_invalid:
    mov     rax, -EINVAL
    ret

flashkv_manifest_name_parse:
    test    rdi, rdi
    jz      .name_invalid
    test    rsi, rsi
    jz      .name_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                ; source name
    mov     r13, rsi                ; identity output

    ; Exact length check, bounded to 58 reads including the terminator.
    xor     ecx, ecx
.length_loop:
    cmp     ecx, MANIFEST_NAME_LEN
    jae     .length_check
    cmp     byte [r12 + rcx], 0
    je      .name_bad_stack
    inc     ecx
    jmp     .length_loop
.length_check:
    cmp     byte [r12 + MANIFEST_NAME_LEN], 0
    jne     .name_bad_stack

    cmp     byte [r12], 's'
    jne     .name_bad_stack
    cmp     byte [r12 + 1], '-'
    jne     .name_bad_stack
    cmp     byte [r12 + 34], '-'
    jne     .name_bad_stack
    cmp     byte [r12 + 35], 'g'
    jne     .name_bad_stack
    cmp     byte [r12 + 36], '-'
    jne     .name_bad_stack
    cmp     byte [r12 + 53], '.'
    jne     .name_bad_stack
    cmp     byte [r12 + 54], 'm'
    jne     .name_bad_stack
    cmp     byte [r12 + 55], 'f'
    jne     .name_bad_stack
    cmp     byte [r12 + 56], '1'
    jne     .name_bad_stack

    ; Decode 16-byte session ID from 32 lowercase hex digits.
    xor     r15d, r15d
.session_loop:
    cmp     r15d, 16
    jae     .session_done
    lea     rbx, [r12 + 2 + r15*2]
    movzx   edi, byte [rbx]
    call    flashkv_hex_nibble
    test    eax, eax
    js      .name_bad_stack
    shl     eax, 4
    mov     r14d, eax
    movzx   edi, byte [rbx + 1]
    call    flashkv_hex_nibble
    test    eax, eax
    js      .name_bad_stack
    or      r14d, eax
    mov     [r13 + r15], r14b
    inc     r15d
    jmp     .session_loop
.session_done:

    ; Decode 16 hex digits as an unsigned big-endian textual generation.
    xor     r14d, r14d
    xor     r15d, r15d
.generation_loop:
    cmp     r15d, 16
    jae     .generation_done
    movzx   edi, byte [r12 + 37 + r15]
    call    flashkv_hex_nibble
    test    eax, eax
    js      .name_bad_stack
    shl     r14, 4
    or      r14, rax
    inc     r15d
    jmp     .generation_loop
.generation_done:
    test    r14, r14
    jz      .name_bad_stack
    mov     [r13 + 16], r14
    xor     eax, eax
    jmp     .name_return

.name_bad_stack:
    mov     rax, -EINVAL
.name_return:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.name_invalid:
    mov     rax, -EINVAL
    ret

; Input EDI = ASCII character. Output EAX = nibble or -1.
flashkv_hex_nibble:
    cmp     edi, '0'
    jb      .hex_lower
    cmp     edi, '9'
    ja      .hex_lower
    sub     edi, '0'
    mov     eax, edi
    ret
.hex_lower:
    cmp     edi, 'a'
    jb      .hex_invalid
    cmp     edi, 'f'
    ja      .hex_invalid
    sub     edi, 'a' - 10
    mov     eax, edi
    ret
.hex_invalid:
    mov     eax, -1
    ret

; Stateful bounded candidate iterator. Caller-owned state (48 bytes):
;   +0 directory fd (u64), +8 buffer pointer, +16 capacity,
;   +24 bytes currently returned, +32 cursor, +40 EOF flag.
; Output (82 bytes): canonical filename[58] incl NUL, identity[24].
; flashkv_manifest_enum_next(rdi=state, rsi=output) -> 1 candidate,
;   0 EOF, or negative errno. Ordinary names are ignored. Any basename
;   beginning "s-" but failing the strict grammar fails closed with -EBADMSG.
; The iterator never opens files and never allocates memory.
GLOBAL flashkv_manifest_enum_next
%define ENUM_STATE_BYTES 48
%define ENUM_OUTPUT_BYTES 82
%define ENUM_MIN_BUFFER 20
%define ENUM_MAX_BUFFER 0x00100000

flashkv_manifest_enum_next:
    test    rdi, rdi
    jz      .enum_invalid
    test    rsi, rsi
    jz      .enum_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                ; state
    mov     r13, rsi                ; output
    mov     r14, [r12]              ; directory fd
    mov     r15, [r12 + 8]          ; buffer
    test    r14, r14
    js      .enum_invalid_stack
    test    r15, r15
    jz      .enum_invalid_stack
    mov     rax, [r12 + 16]         ; capacity
    cmp     rax, ENUM_MIN_BUFFER
    jb      .enum_invalid_stack
    cmp     rax, ENUM_MAX_BUFFER
    ja      .enum_invalid_stack
    mov     rbx, [r12 + 24]         ; bytes
    cmp     rbx, rax
    ja      .enum_corrupt_stack
    mov     rdx, [r12 + 32]         ; cursor
    cmp     rdx, rbx
    ja      .enum_corrupt_stack
    cmp     qword [r12 + 40], 1
    ja      .enum_corrupt_stack

.enum_next_record:
    cmp     rdx, rbx
    jb      .enum_parse_record
    cmp     qword [r12 + 40], 1
    je      .enum_eof_stack

    ; Refill only after the current batch has been consumed.
    mov     rdi, r14
    mov     rsi, r15
    mov     rdx, [r12 + 16]
    call    flashkv_getdents64_read
    test    rax, rax
    js      .enum_return_error
    jz      .enum_mark_eof
    mov     [r12 + 24], rax
    mov     qword [r12 + 32], 0
    xor     edx, edx
    mov     rbx, rax
    jmp     .enum_next_record

.enum_mark_eof:
    mov     qword [r12 + 40], 1
    jmp     .enum_eof_stack

.enum_parse_record:
    mov     rdi, r15
    mov     rsi, rbx
    mov     rcx, r13                ; temporary dirent output is not output;
                                    ; use stack scratch below instead.
    sub     rsp, 32
    mov     rcx, rsp
    call    flashkv_getdents64_next
    add     rsp, 32
    test    rax, rax
    js      .enum_return_error
    mov     [r12 + 32], rax         ; advance cursor
    ; The parser output scratch was on stack and has been released. Re-parse
    ; name pointer/length from the record after validating it above.
    mov     rdx, [r12 + 32]
    mov     rax, rdx
    sub     rax, [r12 + 32]         ; placeholder replaced below
    ; Recover current record start as next_cursor - d_reclen.
    mov     rax, rdx
    lea     rdi, [r15 + rdx - 1]
    ; d_reclen is at record+16; walk back using the just-validated record.
    movzx   ecx, word [r15 + rdx - 1 + 16]
    ; The record cursor is advanced by the validated d_reclen.
    mov     rax, rdx
    sub     rax, rcx
    lea     rsi, [r15 + rax + 19]   ; basename
    mov     rcx, [r15 + rax + 16]
    movzx   ecx, cx
    sub     ecx, 19
    xor     eax, eax
.scan_name_len:
    cmp     eax, ecx
    jae     .enum_corrupt_stack
    cmp     byte [rsi + rax], 0
    je      .enum_name_ready
    inc     eax
    jmp     .scan_name_len
.enum_name_ready:
    test    eax, eax
    jz      .enum_corrupt_stack
    cmp     byte [rsi], 's'
    jne     .enum_next_record
    cmp     byte [rsi + 1], '-'
    jne     .enum_next_record

    ; Copy the bounded name into caller output before parsing identity.
    cmp     eax, 57
    ja      .enum_malformed_stack
    mov     rdi, r13
    mov     r8, rsi
    mov     ecx, eax
    rep movsb
    mov     byte [r13 + rcx], 0
    lea     rdi, [r13]
    lea     rsi, [r13 + 58]
    call    flashkv_manifest_name_parse
    test    rax, rax
    js      .enum_malformed_stack
    mov     eax, 1
    jmp     .enum_return

.enum_return_error:
    jmp     .enum_return
.enum_malformed_stack:
    mov     rax, -EBADMSG
    jmp     .enum_return
.enum_corrupt_stack:
    mov     rax, -EBADMSG
    jmp     .enum_return
.enum_invalid_stack:
    mov     rax, -EINVAL
    jmp     .enum_return
.enum_eof_stack:
    xor     eax, eax
.enum_return:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.enum_invalid:
    mov     rax, -EINVAL
    ret
