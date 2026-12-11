; Global writer exclusion, append-only physical slots and per-session
; durable generation reservations. Linux x86-64, direct syscalls only.
;
; Public ABI is specified in docs/ALLOCATION_LEDGER_ABI.md.
;
; flashkv_writer_lock_at(rdi=dirfd, rsi=lock_basename) -> fd or -errno
; flashkv_writer_unlock(rdi=locked_fd) -> 0 or -errno; consumes fd
; flashkv_slot_reserve_append(rdi=data_fd, rsi=count, rdx=max_slots,
;   rcx=max_file_bytes, r8=out_first, r9=out_count) -> 0 or -errno
; flashkv_generation_reserve_at(rdi=dirfd, rsi=session_id[16],
;   rdx=out_generation) -> 0 or -errno; caller holds writer lock
;
BITS 64
DEFAULT REL
GLOBAL flashkv_writer_lock_at
GLOBAL flashkv_writer_unlock
GLOBAL flashkv_slot_reserve_append
GLOBAL flashkv_generation_reserve_at
GLOBAL flashkv_generation_validate_at
GLOBAL flashkv_generation_reserve_existing_at

%define SYS_close       3
%define SYS_fstat       5
%define SYS_fsync      74
%define SYS_fdatasync  75
%define SYS_ftruncate  77
%define SYS_flock      73
%define LOCK_EX         2
%define LOCK_NB         4
%define LOCK_UN         8
%define O_RDWR          2
%define O_CREAT       0x40
%define O_EXCL        0x80
%define MODE_0600     384
%define EIO             5
%define E2BIG           7
%define EAGAIN         11
%define EBUSY          16
%define EEXIST         17
%define EINVAL         22
%define EOVERFLOW      75
%define EUCLEAN       117
%define EINTR           4
%define RECORD_BYTES 4096
%define GEN_BYTES      64
%define GEN_JOURNAL_MAX_BYTES 0x01000000
%define S_IFMT       0xf000
%define S_IFREG      0x8000

; Test builds route allocator syscalls through a deterministic one-shot hook.
; Production objects retain direct Linux syscall instructions.
%macro FLASHKV_ALLOC_SYSCALL 0
    %ifdef FLASHKV_TEST_ALLOCATION_LEDGER_HOOKS
    call    flashkv_allocation_test_syscall
    %else
    syscall
    %endif
%endmacro

SECTION .text

; Every opener fsyncs the directory before taking the lock. This ensures that
; the permanent lock inode cannot disappear after a successful transaction
; merely because its first directory entry was never made durable.
flashkv_writer_lock_at:
    test    rdi, rdi
    js      .lock_invalid
    test    rsi, rsi
    jz      .lock_invalid
    push    rbx
    push    r12
    sub     rsp, 8
    mov     r12, rdi
    mov     rbx, rsi
    ; Create the permanent lock inode exclusively; on EEXIST, reopen it.
    mov     rdi, r12
    mov     rsi, rbx
    mov     edx, O_RDWR | O_CREAT | O_EXCL
    mov     ecx, MODE_0600
    call    flashkv_open_regular_at
    test    rax, rax
    jns     .lock_opened
    cmp     rax, -EEXIST
    jne     .lock_return
    mov     rdi, r12
    mov     rsi, rbx
    mov     edx, O_RDWR
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .lock_return
.lock_opened:
    mov     rbx, rax
.lock_sync_dir:
    mov     eax, SYS_fsync
    mov     edi, r12d
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .lock_take
    cmp     rax, -EINTR
    je      .lock_sync_dir
    mov     r12, rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, r12
    jmp     .lock_return
.lock_take:
    mov     eax, SYS_flock
    mov     edi, ebx
    mov     esi, LOCK_EX | LOCK_NB
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .lock_success
    cmp     rax, -EINTR
    je      .lock_take
    cmp     rax, -EAGAIN
    je      .lock_busy
    cmp     rax, -EBUSY
    je      .lock_busy
    mov     r12, rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, r12
    jmp     .lock_return
.lock_busy:
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, -EBUSY
    jmp     .lock_return
.lock_success:
    mov     rax, rbx
.lock_return:
    add     rsp, 8
    pop     r12
    pop     rbx
    ret
.lock_invalid:
    mov     rax, -EINVAL
    ret

flashkv_writer_unlock:
    test    rdi, rdi
    js      .unlock_invalid
    push    rbx
    push    r12
    sub     rsp, 8
    mov     rbx, rdi
.unlock_try:
    mov     eax, SYS_flock
    mov     edi, ebx
    mov     esi, LOCK_UN
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .unlock_close
    cmp     rax, -EINTR
    je      .unlock_try
    mov     r12, rax
    jmp     .unlock_close_saved
.unlock_close:
    xor     r12d, r12d
.unlock_close_saved:
    mov     rdi, rbx
    call    flashkv_close
    test    r12, r12
    jnz     .unlock_return_saved
    mov     r12, rax
.unlock_return_saved:
    mov     rax, r12
    add     rsp, 8
    pop     r12
    pop     rbx
    ret
.unlock_invalid:
    mov     rax, -EINVAL
    ret

; The data-file extent is the durable high-water mark. No bitmap is consulted.
flashkv_slot_reserve_append:
    test    rdi, rdi
    js      .slot_invalid
    test    rsi, rsi
    jz      .slot_invalid
    test    rdx, rdx
    jz      .slot_invalid
    test    rcx, rcx
    jz      .slot_invalid
    test    r8, r8
    jz      .slot_invalid
    test    r9, r9
    jz      .slot_invalid
    test    rcx, 0xfff
    jnz     .slot_invalid
    test    rcx, rcx
    js      .slot_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 160
    mov     r12, rdi                ; data fd
    mov     r13, rsi                ; requested count
    mov     r14, rdx                ; max slots
    mov     r15, rcx                ; max bytes
    mov     [rsp + 144], r8         ; output first
    mov     [rsp + 152], r9         ; output count

.slot_fstat:
    mov     eax, SYS_fstat
    mov     edi, r12d
    mov     rsi, rsp
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .slot_fstat_ok
    cmp     rax, -EINTR
    je      .slot_fstat
    jmp     .slot_return
.slot_fstat_ok:
    mov     eax, [rsp + 24]         ; require regular data file
    and     eax, S_IFMT
    cmp     eax, S_IFREG
    jne     .slot_bad_file
    mov     rbx, [rsp + 48]         ; signed st_size
    test    rbx, rbx
    js      .slot_bad_file
    cmp     rbx, r15
    ja      .slot_bad_file

    ; ceil(st_size / 4096), skipping any incomplete tail.
    mov     rax, rbx
    add     rax, RECORD_BYTES - 1
    jc      .slot_overflow
    shr     rax, 12
    mov     rbx, rax                ; first slot
    mov     rax, rbx
    add     rax, r13
    jc      .slot_overflow
    cmp     rax, r14
    ja      .slot_too_big
    mov     rdx, rax                ; exclusive end slot
    mov     rcx, rax
    shr     rcx, 52
    test    rcx, rcx
    jnz     .slot_overflow
    shl     rax, 12                 ; end byte offset
    cmp     rax, r15
    ja      .slot_too_big
    test    rax, rax
    js      .slot_too_big
    cmp     rax, [rsp + 48]
    jbe     .slot_corrupt
    mov     [rsp + 136], rax       ; preserve target extent across EINTR
.slot_truncate:
    mov     rsi, [rsp + 136]
    mov     edi, r12d
    mov     eax, SYS_ftruncate
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .slot_sync
    cmp     rax, -EINTR
    je      .slot_truncate
    jmp     .slot_return
.slot_sync:
    mov     eax, SYS_fdatasync
    mov     edi, r12d
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .slot_sync_ok
    cmp     rax, -EINTR
    je      .slot_sync
    jmp     .slot_return
.slot_sync_ok:
    mov     rax, rbx
    mov     rdx, [rsp + 144]
    mov     [rdx], rax
    mov     rdx, [rsp + 152]
    mov     [rdx], r13
    xor     eax, eax
    jmp     .slot_return
.slot_bad_file:
    mov     rax, -EINVAL
    jmp     .slot_return
.slot_too_big:
    mov     rax, -E2BIG
    jmp     .slot_return
.slot_overflow:
    mov     rax, -EOVERFLOW
    jmp     .slot_return
.slot_corrupt:
    mov     rax, -EUCLEAN
.slot_return:
    add     rsp, 160
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.slot_invalid:
    mov     rax, -EINVAL
    ret

; Durable generation journal. One 64-byte canonical record per consumed
; generation. Only an incomplete trailing record may be overwritten.
flashkv_generation_reserve_at:
    test    rdi, rdi
    js      .gen_invalid
    test    rsi, rsi
    jz      .gen_invalid
    test    rdx, rdx
    jz      .gen_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 320
    mov     r12, rdi                ; directory fd
    mov     r13, rsi                ; session id
    mov     r14, rdx                ; output generation
    lea     r15, [rsp + 224]        ; basename buffer
    lea     rbx, [rsp + 160]        ; record buffer
    mov     qword [rsp + 288], 0    ; max generation
    mov     qword [rsp + 296], 0    ; reserved

    ; Construct g-<32 lowercase hex>.log
    mov     byte [r15], 'g'
    mov     byte [r15 + 1], '-'
    xor     ecx, ecx
.gen_name_loop:
    mov     rdx, rcx
    shr     rdx, 1
    movzx   eax, byte [r13 + rdx]
    test    cl, 1
    jnz     .gen_low_nibble
    shr     al, 4
    jmp     .gen_nibble
.gen_low_nibble:
    and     al, 0x0f
.gen_nibble:
    cmp     al, 9
    ja      .gen_alpha_digit
    add     al, '0'
    jmp     .gen_store_digit
.gen_alpha_digit:
    add     al, 'a' - 10
.gen_store_digit:
    mov     [r15 + rcx + 2], al
    inc     ecx
    cmp     ecx, 32
    jne     .gen_name_loop
    mov     dword [r15 + 34], 0x676f6c2e ; ".log"
    mov     byte [r15 + 38], 0

    ; Create exclusively; reopen existing on EEXIST.
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, O_RDWR | O_CREAT | O_EXCL
    mov     ecx, MODE_0600
    call    flashkv_open_regular_at
    test    rax, rax
    jns     .gen_created
    cmp     rax, -EEXIST
    jne     .gen_return
    mov     rdi, r12
    mov     rsi, r15
    mov     edx, O_RDWR
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .gen_return
    mov     rbx, rax
    jmp     .gen_sync_dir
.gen_created:
    mov     rbx, rax
.gen_sync_dir:
    ; Every opener confirms the journal directory entry is durable.
    mov     eax, SYS_fsync
    mov     edi, r12d
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .gen_fstat
    cmp     rax, -EINTR
    je      .gen_sync_dir
    jmp     .gen_close_error

.gen_fstat:
    mov     eax, SYS_fstat
    mov     edi, ebx
    lea     rsi, [rsp]
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .gen_fstat_ok
    cmp     rax, -EINTR
    je      .gen_fstat
    jmp     .gen_close_error
.gen_fstat_ok:
    mov     r15, [rsp + 48]         ; journal size
    test    r15, r15
    js      .gen_bad_journal
    ; Bound per-session scan cost and journal growth. A partial tail at
    ; MAX_BYTES-1 may still be repaired by replacing its final record.
    cmp     r15, GEN_JOURNAL_MAX_BYTES
    jae     .gen_too_big

    ; Read and validate every complete 64-byte record.
    mov     qword [rsp + 304], 0    ; current offset
    mov     rax, r15
    shr     rax, 6
    mov     [rsp + 312], rax       ; complete record count
.gen_read_loop:
    mov     rax, [rsp + 304]
    cmp     rax, [rsp + 312]
    jae     .gen_read_done
    shl     rax, 6
    mov     rdi, rbx
    mov     rsi, rsp
    add     rsi, 160
    mov     edx, GEN_BYTES
    mov     rcx, rax
    call    flashkv_pread_full
    cmp     rax, GEN_BYTES
    jne     .gen_io_error
    ; magic, version, record size
    mov     rax, 0x00314e4547564b46
    cmp     [rsp + 160], rax
    jne     .gen_bad_journal
    cmp     dword [rsp + 168], 1
    jne     .gen_bad_journal
    cmp     dword [rsp + 172], GEN_BYTES
    jne     .gen_bad_journal
    ; exact session identity
    mov     rsi, r13
    lea     rdi, [rsp + 176]
    mov     ecx, 16
    cld
    repe cmpsb
    jne     .gen_bad_journal
    ; reserved fields
    mov     rax, [rsp + 200]
    or      rax, [rsp + 208]
    test    rax, rax
    jnz     .gen_bad_journal
    cmp     dword [rsp + 220], 0
    jne     .gen_bad_journal
    mov     eax, [rsp + 216]
    mov     [rsp + 280], eax       ; preserve stored CRC
    mov     dword [rsp + 216], 0
    lea     rdi, [rsp + 160]
    mov     esi, GEN_BYTES
    call    flashkv_crc32c
    cmp     eax, [rsp + 280]
    jne     .gen_bad_journal
    ; generation must be nonzero and strictly increasing.
    mov     rax, [rsp + 192]
    test    rax, rax
    jz      .gen_bad_journal
    cmp     rax, [rsp + 288]
    jbe     .gen_bad_journal
    mov     [rsp + 288], rax
    inc     qword [rsp + 304]
    jmp     .gen_read_loop

.gen_read_done:
    mov     rax, [rsp + 288]
    test    rax, rax
    jnz     .gen_next
    mov     eax, 1
    jmp     .gen_build
.gen_next:
    cmp     rax, -1
    je      .gen_overflow
    inc     rax
.gen_build:
    ; Preserve next generation while constructing the canonical record.
    mov     [rsp + 272], rax
    ; Build canonical reservation record at stack offset 160.
    mov     rax, 0x00314e4547564b46
    mov     [rsp + 160], rax
    mov     dword [rsp + 168], 1
    mov     dword [rsp + 172], GEN_BYTES
    mov     rsi, r13
    lea     rdi, [rsp + 176]
    mov     ecx, 16
    cld
    rep movsb
    mov     rax, [rsp + 272]
    mov     [rsp + 192], rax
    mov     qword [rsp + 200], 0
    mov     qword [rsp + 208], 0
    mov     dword [rsp + 216], 0
    mov     dword [rsp + 220], 0
    mov     rdi, rsp
    add     rdi, 160
    mov     esi, GEN_BYTES
    call    flashkv_crc32c
    mov     [rsp + 216], eax

    ; Append at the first incomplete/unused record boundary.
    mov     rax, [rsp + 312]
    shl     rax, 6
    mov     rdi, rbx
    lea     rsi, [rsp + 160]
    mov     edx, GEN_BYTES
    mov     rcx, rax
    call    flashkv_pwrite_full
    cmp     rax, GEN_BYTES
    jne     .gen_io_error
    mov     rdi, rbx
.gen_sync_journal:
    call    flashkv_fdatasync
    test    rax, rax
    jns     .gen_sync_ok
    cmp     rax, -EINTR
    je      .gen_sync_journal
    jmp     .gen_close_error
.gen_sync_ok:
    mov     rax, [rsp + 192]
    mov     [rsp + 272], rax       ; generation remains consumed if close fails
    mov     rdi, rbx
    call    flashkv_close
    test    rax, rax
    js      .gen_return
    mov     rax, [rsp + 272]
    mov     [r14], rax
    xor     eax, eax
    jmp     .gen_return

.gen_too_big:
    mov     rax, -E2BIG
    jmp     .gen_close_error
.gen_overflow:
    mov     rax, -EOVERFLOW
    jmp     .gen_close_error
.gen_bad_journal:
    mov     rax, -EUCLEAN
    jmp     .gen_close_error
.gen_io_error:
    test    rax, rax
    js      .gen_close_error
    mov     rax, -EIO
.gen_close_error:
    mov     [rsp + 280], rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, [rsp + 280]
.gen_return:
    add     rsp, 320
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.gen_invalid:
    mov     rax, -EINVAL
    ret


; Read-only validation for a session that is already known to exist.
; Unlike reserve_at, this routine never creates a missing journal. It accepts
; only a bounded journal with valid complete records and a repairable partial
; tail; out_last_generation is written only after full validation and close.
; flashkv_generation_validate_at(rdi=dirfd, rsi=session_id[16],
;                                rdx=out_last_generation) -> 0 or -errno.
flashkv_generation_validate_at:
    test    rdi, rdi
    js      .validate_invalid
    test    rsi, rsi
    jz      .validate_invalid
    test    rdx, rdx
    jz      .validate_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 320
    mov     r12, rdi                ; trusted directory fd
    mov     r13, rsi                ; expected session ID
    mov     r14, rdx                ; output last generation
    lea     r15, [rsp + 224]        ; canonical journal basename
    mov     qword [rsp + 288], 0    ; last generation
    mov     qword [rsp + 304], 0    ; record index

    ; Construct the exact g-<32 lowercase hex>.log basename.
    mov     byte [r15], 'g'
    mov     byte [r15 + 1], '-'
    xor     ecx, ecx
.validate_name_loop:
    mov     rdx, rcx
    shr     rdx, 1
    movzx   eax, byte [r13 + rdx]
    test    cl, 1
    jnz     .validate_low_nibble
    shr     al, 4
    jmp     .validate_nibble
.validate_low_nibble:
    and     al, 0x0f
.validate_nibble:
    cmp     al, 9
    ja      .validate_alpha_digit
    add     al, '0'
    jmp     .validate_store_digit
.validate_alpha_digit:
    add     al, 'a' - 10
.validate_store_digit:
    mov     [r15 + rcx + 2], al
    inc     ecx
    cmp     ecx, 32
    jne     .validate_name_loop
    mov     dword [r15 + 34], 0x676f6c2e
    mov     byte [r15 + 38], 0

    ; Read-only open: ENOENT is preserved so callers cannot confuse a missing
    ; existing-session journal with a new session's first reservation.
    mov     rdi, r12
    mov     rsi, r15
    xor     edx, edx                ; O_RDONLY
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .validate_return
    mov     rbx, rax

.validate_fstat:
    mov     eax, SYS_fstat
    mov     edi, ebx
    mov     rsi, rsp
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .validate_fstat_ok
    cmp     rax, -EINTR
    je      .validate_fstat
    jmp     .validate_close_error
.validate_fstat_ok:
    mov     r15, [rsp + 48]         ; signed st_size
    test    r15, r15
    js      .validate_corrupt
    cmp     r15, GEN_JOURNAL_MAX_BYTES
    jae     .validate_too_big
    mov     rax, r15
    shr     rax, 6
    mov     [rsp + 312], rax       ; complete record count

.validate_read_loop:
    mov     rax, [rsp + 304]
    cmp     rax, [rsp + 312]
    jae     .validate_read_done
    shl     rax, 6
    mov     rdi, rbx
    lea     rsi, [rsp + 160]
    mov     edx, GEN_BYTES
    mov     rcx, rax
    call    flashkv_pread_full
    cmp     rax, GEN_BYTES
    jne     .validate_io_error

    mov     rax, 0x00314e4547564b46
    cmp     [rsp + 160], rax
    jne     .validate_corrupt
    cmp     dword [rsp + 168], 1
    jne     .validate_corrupt
    cmp     dword [rsp + 172], GEN_BYTES
    jne     .validate_corrupt
    mov     rsi, r13
    lea     rdi, [rsp + 176]
    mov     ecx, 16
    cld
    repe cmpsb
    jne     .validate_corrupt
    mov     rax, [rsp + 200]
    or      rax, [rsp + 208]
    test    rax, rax
    jnz     .validate_corrupt
    cmp     dword [rsp + 220], 0
    jne     .validate_corrupt
    mov     eax, [rsp + 216]
    mov     [rsp + 280], eax
    mov     dword [rsp + 216], 0
    lea     rdi, [rsp + 160]
    mov     esi, GEN_BYTES
    call    flashkv_crc32c
    cmp     eax, [rsp + 280]
    jne     .validate_corrupt
    mov     rax, [rsp + 192]
    test    rax, rax
    jz      .validate_corrupt
    cmp     rax, [rsp + 288]
    jbe     .validate_corrupt
    mov     [rsp + 288], rax
    inc     qword [rsp + 304]
    jmp     .validate_read_loop

.validate_read_done:
    ; An existing-session journal must contain at least one complete durable
    ; generation. Empty or torn-first-record journals fail closed.
    cmp     qword [rsp + 312], 0
    je      .validate_corrupt
    mov     rdi, rbx
    call    flashkv_close
    test    rax, rax
    js      .validate_return
    mov     rax, [rsp + 288]
    mov     [r14], rax
    xor     eax, eax
    jmp     .validate_return

.validate_io_error:
    test    rax, rax
    js      .validate_close_error
    mov     rax, -EIO
    jmp     .validate_close_error
.validate_corrupt:
    mov     rax, -EUCLEAN
    jmp     .validate_close_error
.validate_too_big:
    mov     rax, -E2BIG
.validate_close_error:
    mov     [rsp + 280], rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, [rsp + 280]
.validate_return:
    add     rsp, 320
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.validate_invalid:
    mov     rax, -EINVAL
    ret


; Reserve the next generation only for a journal that already exists and
; validates completely. Caller holds the global writer lock across validation
; and reservation, so a missing/corrupt journal can never be silently recreated.
; flashkv_generation_reserve_existing_at(rdi=dirfd, rsi=session_id[16],
;                                         rdx=out_generation) -> 0 or -errno.
flashkv_generation_reserve_existing_at:
    test    rdi, rdi
    js      .existing_invalid
    test    rsi, rsi
    jz      .existing_invalid
    test    rdx, rdx
    jz      .existing_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    sub     rsp, 8
    mov     r12, rdi
    mov     r13, rsi
    mov     r14, rdx

    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, rsp
    call    flashkv_generation_validate_at
    test    rax, rax
    js      .existing_return

    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, r14
    call    flashkv_generation_reserve_at
.existing_return:
    add     rsp, 8
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.existing_invalid:
    mov     rax, -EINVAL
    ret


; Read-only validation of an existing per-session generation journal.
; flashkv_generation_validate_at(rdi=dirfd, rsi=session_id[16],
;   rdx=out_last_generation) -> 0 or -errno.
; Missing journals are errors; this routine never creates, repairs, writes,
; truncates, or syncs. An incomplete final record is ignored as uncommitted.
GLOBAL flashkv_generation_validate_at
flashkv_generation_validate_at:
    test    rdi, rdi
    js      .val_invalid
    test    rsi, rsi
    jz      .val_invalid
    test    rdx, rdx
    jz      .val_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 320
    mov     r12, rdi
    mov     r13, rsi
    mov     r14, rdx
    lea     r15, [rsp + 224]
    mov     qword [rsp + 288], 0
    mov     qword [rsp + 296], 0

    ; Derive the canonical journal basename without creating it.
    mov     byte [r15], 'g'
    mov     byte [r15 + 1], '-'
    xor     ecx, ecx
.val_name_loop:
    mov     rdx, rcx
    shr     rdx, 1
    movzx   eax, byte [r13 + rdx]
    test    cl, 1
    jnz     .val_low_nibble
    shr     al, 4
    jmp     .val_nibble
.val_low_nibble:
    and     al, 0x0f
.val_nibble:
    cmp     al, 9
    ja      .val_alpha_digit
    add     al, '0'
    jmp     .val_store_digit
.val_alpha_digit:
    add     al, 'a' - 10
.val_store_digit:
    mov     [r15 + rcx + 2], al
    inc     ecx
    cmp     ecx, 32
    jne     .val_name_loop
    mov     dword [r15 + 34], 0x676f6c2e
    mov     byte [r15 + 38], 0

    mov     rdi, r12
    mov     rsi, r15
    xor     edx, edx                ; O_RDONLY, no O_CREAT
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .val_return
    mov     rbx, rax

.val_fstat:
    mov     eax, SYS_fstat
    mov     edi, ebx
    mov     rsi, rsp
    FLASHKV_ALLOC_SYSCALL
    test    rax, rax
    jns     .val_fstat_ok
    cmp     rax, -EINTR
    je      .val_fstat
    jmp     .val_close_error
.val_fstat_ok:
    mov     r15, [rsp + 48]
    test    r15, r15
    js      .val_bad_journal
    cmp     r15, GEN_JOURNAL_MAX_BYTES
    ja      .val_too_big
    mov     qword [rsp + 304], 0
    mov     rax, r15
    shr     rax, 6
    mov     [rsp + 312], rax
.val_read_loop:
    mov     rax, [rsp + 304]
    cmp     rax, [rsp + 312]
    jae     .val_read_done
    shl     rax, 6
    mov     rdi, rbx
    lea     rsi, [rsp + 160]
    mov     edx, GEN_BYTES
    mov     rcx, rax
    call    flashkv_pread_full
    cmp     rax, GEN_BYTES
    jne     .val_io_error
    mov     rax, 0x00314e4547564b46
    cmp     [rsp + 160], rax
    jne     .val_bad_journal
    cmp     dword [rsp + 168], 1
    jne     .val_bad_journal
    cmp     dword [rsp + 172], GEN_BYTES
    jne     .val_bad_journal
    mov     rsi, r13
    lea     rdi, [rsp + 176]
    mov     ecx, 16
    cld
    repe cmpsb
    jne     .val_bad_journal
    mov     rax, [rsp + 200]
    or      rax, [rsp + 208]
    test    rax, rax
    jnz     .val_bad_journal
    cmp     dword [rsp + 220], 0
    jne     .val_bad_journal
    mov     eax, [rsp + 216]
    mov     [rsp + 280], eax
    mov     dword [rsp + 216], 0
    lea     rdi, [rsp + 160]
    mov     esi, GEN_BYTES
    call    flashkv_crc32c
    cmp     eax, [rsp + 280]
    jne     .val_bad_journal
    mov     rax, [rsp + 192]
    test    rax, rax
    jz      .val_bad_journal
    cmp     rax, [rsp + 288]
    jbe     .val_bad_journal
    mov     [rsp + 288], rax
    inc     qword [rsp + 304]
    jmp     .val_read_loop

.val_read_done:
    mov     rdi, rbx
    call    flashkv_close
    test    rax, rax
    js      .val_return
    mov     rax, [rsp + 288]
    mov     [r14], rax
    xor     eax, eax
    jmp     .val_return
.val_too_big:
    mov     rax, -E2BIG
    jmp     .val_close_error
.val_bad_journal:
    mov     rax, -EUCLEAN
    jmp     .val_close_error
.val_io_error:
    test    rax, rax
    js      .val_close_error
    mov     rax, -EIO
.val_close_error:
    mov     [rsp + 280], rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, [rsp + 280]
.val_return:
    add     rsp, 320
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.val_invalid:
    mov     rax, -EINVAL
    ret
