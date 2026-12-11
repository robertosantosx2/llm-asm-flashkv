; Durable per-session generation reservation journal, v1.
; Fixed 64-byte records, CRC-32C, append-only with repair of only an incomplete
; final record. Caller MUST hold the global writer lock for reserve operations.
;
; flashkv_generation_reserve_at(rdi=dirfd, rsi=session_id[16],
;                               rdx=out_generation) -> 0 or -errno.
; flashkv_generation_validate_at(rdi=dirfd, rsi=session_id[16],
;                                rdx=out_last_generation) -> 0 or -errno.
; Validation is read-only. Missing journal returns -ENOENT. Empty journal
; returns last_generation=0. Out parameter is unchanged on every error.
BITS 64
DEFAULT REL
GLOBAL flashkv_generation_reserve_at
GLOBAL flashkv_generation_validate_at

%define SYS_fstat       5
%define SYS_fsync       74
%define S_IFMT          0xf000
%define S_IFREG         0x8000
%define O_RDONLY        0
%define O_RDWR          2
%define O_CREAT         64
%define O_EXCL          128
%define FILE_MODE       0x180
%define EEXIST          17
%define EINVAL          22
%define ENOENT          2
%define EFBIG           27
%define EBADMSG         74
%define EOVERFLOW       75
%define MAX_JOURNAL     0x01000000
%define STAT_MODE_OFF   24
%define STAT_SIZE_OFF   48
%define REC_SIZE        64
%define REC_MAGIC       0x00314e4547564b46

extern flashkv_open_regular_at
extern flashkv_close
extern flashkv_pread_full
extern flashkv_pwrite_full
extern flashkv_fdatasync
extern flashkv_crc32c

SECTION .text
flashkv_generation_reserve_at:
    mov     r11d, 1
    jmp     flashkv_generation_worker

flashkv_generation_validate_at:
    xor     r11d, r11d
    jmp     flashkv_generation_worker

; rbx=1 reserve, rbx=0 validate. Stack locals:
; +0 path[39], +40 CRC/error, +48 stat[144], +192 record[64], +256 count.
flashkv_generation_worker:
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 264                 ; aligned before every CALL
    mov     dword [rsp + 44], r11d
    mov     r12, rdi                ; dirfd
    mov     r13, rsi                ; session id
    mov     r14, rdx                ; output pointer
    xor     ebp, ebp                ; last generation
    xor     ebx, ebx                ; current journal offset

    test    r12d, r12d
    js      .invalid
    test    r13, r13
    jz      .invalid
    test    r14, r14
    jz      .invalid

    ; Canonical basename: g-<32 lowercase hex digits>.log
    mov     word [rsp], 0x2d67      ; "g-"
    lea     r8, [r13]
    lea     r9, [rsp + 2]
    mov     r10, 16
    lea     r11, [rel hex_digits]
.hex_loop:
    movzx   eax, byte [r8]
    mov     edx, eax
    shr     eax, 4
    and     edx, 15
    mov     al, [r11 + rax]
    mov     [r9], al
    mov     eax, edx
    mov     al, [r11 + rax]
    mov     [r9 + 1], al
    inc     r8
    add     r9, 2
    dec     r10
    jnz     .hex_loop
    mov     dword [rsp + 34], 0x676f6c2e ; ".log"
    mov     byte [rsp + 38], 0

    ; Open/create only for reservation. Existing files are reopened O_RDWR.
    cmp     dword [rsp + 44], 1
    jne     .open_read_only
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, O_RDWR | O_CREAT | O_EXCL
    mov     ecx, FILE_MODE
    call    flashkv_open_regular_at
    test    rax, rax
    jns     .created_journal
    cmp     rax, -EEXIST
    jne     .return
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, O_RDWR
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .return
    mov     r15d, eax
    jmp     .journal_open
.created_journal:
    mov     r15d, eax
    jmp     .journal_open

.open_read_only:
    mov     rdi, r12
    mov     rsi, rsp
    mov     edx, O_RDONLY
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .return
    mov     r15d, eax

.journal_open:
    ; A reserve always syncs the directory entry, including after an earlier
    ; failed fsync on a previous attempt. No record may be appended otherwise.
    cmp     dword [rsp + 44], 0
    je      .stat_journal
 .sync_directory:
    mov     eax, SYS_fsync
    mov     edi, r12d
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    cmp     rax, -4
    je      .sync_directory
    test    rax, rax
    js      .fail_close
.stat_journal:
    ; fstat and bound the journal before reading.
 .stat_retry:
    mov     eax, SYS_fstat
    mov     edi, r15d
    lea     rsi, [rsp + 48]
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    cmp     rax, -4
    je      .stat_retry
    test    rax, rax
    js      .fail_close
    mov     eax, dword [rsp + 48 + STAT_MODE_OFF]
    and     eax, S_IFMT
    cmp     eax, S_IFREG
    jne     .bad_message
    mov     rax, [rsp + 48 + STAT_SIZE_OFF]
    test    rax, rax
    js      .bad_message
    cmp     rax, MAX_JOURNAL
    ja      .too_big
    mov     rdx, rax
    shr     rdx, 6
    mov     [rsp + 256], rdx        ; number of complete records

.scan_loop:
    cmp     qword [rsp + 256], 0
    je      .scan_done
    mov     rdi, r15
    lea     rsi, [rsp + 192]
    mov     edx, REC_SIZE
    mov     rcx, rbx
    call    flashkv_pread_full
    cmp     rax, REC_SIZE
    jne     .scan_io_error

    ; Magic, version, record size and exact session identity.
    mov     rax, [rsp + 192]
    mov     rdx, REC_MAGIC
    cmp     rax, rdx
    jne     .bad_message
    cmp     dword [rsp + 200], 1
    jne     .bad_message
    cmp     dword [rsp + 204], REC_SIZE
    jne     .bad_message
    mov     rax, [rsp + 208]
    cmp     rax, [r13]
    jne     .bad_message
    mov     rax, [rsp + 216]
    cmp     rax, [r13 + 8]
    jne     .bad_message

    ; Strictly increasing, non-zero unsigned generation.
    mov     rax, [rsp + 224]
    test    rax, rax
    jz      .bad_message
    cmp     rax, rbp
    jbe     .bad_message
    mov     rbp, rax

    ; Canonical reserved bytes.
    cmp     qword [rsp + 232], 0
    jne     .bad_message
    cmp     qword [rsp + 240], 0
    jne     .bad_message
    cmp     dword [rsp + 252], 0
    jne     .bad_message

    ; CRC field is zeroed for the canonical CRC computation.
    mov     eax, dword [rsp + 248]
    mov     [rsp + 40], eax
    mov     dword [rsp + 248], 0
    lea     rdi, [rsp + 192]
    mov     esi, REC_SIZE
    call    flashkv_crc32c
    cmp     eax, dword [rsp + 40]
    jne     .bad_message

    add     rbx, REC_SIZE
    dec     qword [rsp + 256]
    jmp     .scan_loop

.scan_done:
    cmp     dword [rsp + 44], 0
    je      .validate_success

    ; Reserve max(last_generation)+1. UINT64_MAX is terminal.
    mov     rax, rbp
    add     rax, 1
    jc      .overflow
    test    rax, rax
    jz      .overflow
    cmp     rbx, MAX_JOURNAL
    jae     .too_big
    inc     rbp

    ; Construct a canonical zero-filled 64-byte reservation record.
    lea     rdi, [rsp + 192]
    xor     eax, eax
    cld
    mov     ecx, 8
    rep     stosq
    mov     rax, REC_MAGIC
    mov     [rsp + 192], rax
    mov     dword [rsp + 200], 1
    mov     dword [rsp + 204], REC_SIZE
    mov     rax, [r13]
    mov     [rsp + 208], rax
    mov     rax, [r13 + 8]
    mov     [rsp + 216], rax
    mov     [rsp + 224], rbp

    lea     rdi, [rsp + 192]
    mov     esi, REC_SIZE
    call    flashkv_crc32c
    mov     [rsp + 248], eax

    ; Offset RBX is complete_record_count * 64. If a partial tail exists,
    ; this overwrites only that incomplete final record region.
    mov     rdi, r15
    lea     rsi, [rsp + 192]
    mov     edx, REC_SIZE
    mov     rcx, rbx
    call    flashkv_pwrite_full
    cmp     rax, REC_SIZE
    jne     .fail_close
 .sync_journal:
    mov     rdi, r15
    call    flashkv_fdatasync
    cmp     rax, -4
    je      .sync_journal
    test    rax, rax
    js      .fail_close

.validate_success:
    ; Close before publishing output; close errors never leak a success value.
    mov     rdi, r15
    call    flashkv_close
    test    rax, rax
    js      .return
    mov     [r14], rbp
    xor     eax, eax
    jmp     .return

.scan_io_error:
    test    rax, rax
    js      .fail_close
    mov     rax, -61               ; -ENODATA: complete record read short
    jmp     .fail_close
.bad_message:
    mov     rax, -EBADMSG
    jmp     .fail_close
.too_big:
    mov     rax, -EFBIG
    jmp     .fail_close
.overflow:
    mov     rax, -EOVERFLOW
    jmp     .fail_close
.invalid:
    mov     rax, -EINVAL
    jmp     .return
.fail_close:
    mov     [rsp + 40], rax
    mov     rdi, r15
    call    flashkv_close
    mov     rax, [rsp + 40]
.return:
    add     rsp, 264
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret

SECTION .text
align 16
hex_digits: db "0123456789abcdef"
