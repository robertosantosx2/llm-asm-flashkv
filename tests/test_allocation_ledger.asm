; No-libc deterministic tests for allocation ledger v1.
BITS 64
DEFAULT REL
GLOBAL _start

%define FLASHKV_TEST_SYSCALL_HOOKS 1
%define FLASHKV_TEST_ALLOCATION_LEDGER_HOOKS 1
%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/record_store.asm"
%include "asm/session_manifest.asm"
%include "asm/session_manifest_io.asm"
%include "asm/restart_recovery.asm"
%include "asm/allocation_ledger.asm"

%define SYS_openat   257
%define SYS_unlinkat 263
%define SYS_mkdirat  258
%define SYS_getpid    39
%define SYS_fork      57
%define SYS_wait4     61
%define AT_REMOVEDIR 0x200
%define AT_FDCWD    -100
%define O_RDONLY      0
%define O_RDWR        2
%define O_CREAT     0x40
%define O_EXCL      0x80
%define O_DIRECTORY 0x10000
%define EBUSY         16
%define EIO            5
%define EOVERFLOW     75
%define ENOENT         2
%define E2BIG          7
%define EUCLEAN       117

SECTION .text
_start:
    mov dword [abs test_stage], 1
    ; Open /tmp as trusted managed directory.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs tmp_dir]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov rbx, rax                ; trusted /tmp parent directory

    ; Create a per-process fixture directory (PID rendered as 8 hex digits).
    mov eax, SYS_getpid
    syscall
    test rax, rax
    js .fail
    lea rdi, [abs test_dir_name + 38]
    mov ecx, 8
.pid_hex:
    xor edx, edx
    mov esi, 16
    div rsi
    mov r8, rax
    mov al, dl
    cmp al, 9
    ja .pid_alpha
    add al, '0'
    jmp .pid_store
.pid_alpha:
    add al, 'a' - 10
.pid_store:
    mov [rdi], al
    mov rax, r8
    dec rdi
    loop .pid_hex
    mov eax, SYS_mkdirat
    mov edi, ebx
    lea rsi, [abs test_dir_name]
    mov edx, 0o700
    syscall
    test rax, rax
    js .fail
    mov eax, SYS_openat
    mov edi, ebx
    lea rsi, [abs test_dir_name]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov r12, rax                ; isolated fixture directory
    mov dword [abs test_stage], 2

    ; Global writer lock is exclusive even for two independent opens in one process.
    mov rdi, r12
    lea rsi, [abs lock_name]
    call flashkv_writer_lock_at
    test rax, rax
    js .fail_dir
    mov r13, rax
    mov dword [abs test_stage], 3

    ; A forked process opens a fresh lock description and must see contention.
    mov eax, SYS_fork
    syscall
    test rax, rax
    js .fail_unlock
    jz .child_contend
    mov r15, rax
    mov eax, SYS_wait4
    mov rdi, r15
    lea rsi, [abs wait_status]
    xor edx, edx
    xor r10d, r10d
    syscall
    cmp rax, r15
    jne .fail_unlock
    cmp dword [abs wait_status], 0
    jne .fail_unlock
    jmp .after_contend
.child_contend:
    mov rdi, r12
    lea rsi, [abs lock_name]
    call flashkv_writer_lock_at
    cmp rax, -EBUSY
    jne .child_fail
    xor edi, edi
    mov eax, 60
    syscall
.child_fail:
    mov edi, 1
    mov eax, 60
    syscall
.after_contend:
    mov dword [abs test_stage], 4
    ; Same-process independent open must also fail while the parent owns it.
    mov rdi, r12
    lea rsi, [abs lock_name]
    call flashkv_writer_lock_at
    cmp rax, -EBUSY
    jne .fail_unlock

    mov rdi, r13
    call flashkv_writer_unlock
    test rax, rax
    jnz .fail_dir

    ; The child acquires the lock and exits without unlocking. Kernel close on
    ; process death must release flock so the parent can acquire a fresh one.
    mov eax, SYS_fork
    syscall
    test rax, rax
    js .fail_dir
    jz .child_owner_death
    mov r15, rax
    mov eax, SYS_wait4
    mov rdi, r15
    lea rsi, [abs wait_status]
    xor edx, edx
    xor r10d, r10d
    syscall
    cmp rax, r15
    jne .fail_dir
    cmp dword [abs wait_status], 0
    jne .fail_dir
    mov rdi, r12
    lea rsi, [abs lock_name]
    call flashkv_writer_lock_at
    test rax, rax
    js .fail_dir
    mov r13, rax
    jmp .after_owner_death
.child_owner_death:
    mov rdi, r12
    lea rsi, [abs lock_name]
    call flashkv_writer_lock_at
    test rax, rax
    js .child_fail
    ; Deliberately exit with the locked fd open; exit(2) closes it.
    xor edi, edi
    mov eax, 60
    syscall
.after_owner_death:
    mov dword [abs test_stage], 5

    ; Create managed append-only data file.
    mov rdi, r12
    lea rsi, [abs data_name]
    mov edx, O_RDWR | O_CREAT | O_EXCL
    mov ecx, 0o600
    call flashkv_open_regular_at
    test rax, rax
    js .fail_unlock
    mov r14, rax
    mov dword [abs test_stage], 6

    ; Session A reserves slots [0,2), durable extent 8192.
    mov rdi, r14
    mov esi, 2
    mov edx, 100
    mov ecx, 409600
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    test rax, rax
    jnz .fail_data
    cmp qword [abs first_slot], 0
    jne .fail_data
    cmp qword [abs slot_count], 2
    jne .fail_data
    mov dword [abs test_stage], 7

    ; Persist a marker in session A's first slot so a later reservation/abort
    ; cannot silently truncate or overwrite an earlier committed extent.
    mov rdi, r14
    lea rsi, [abs prior_marker]
    mov edx, 8
    xor ecx, ecx
    call flashkv_pwrite_full
    cmp rax, 8
    jne .fail_data
    mov rdi, r14
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_data
    mov dword [abs test_stage], 8

    ; Session B reserves the next disjoint range [2,3).
    mov rdi, r14
    mov esi, 1
    mov edx, 100
    mov ecx, 409600
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    test rax, rax
    jnz .fail_data
    cmp qword [abs first_slot], 2
    jne .fail_data
    cmp qword [abs slot_count], 1
    jne .fail_data
    mov dword [abs test_stage], 9

    ; Verify session A's earlier durable bytes survived session B's reserve.
    mov rdi, r14
    lea rsi, [abs marker_readback]
    mov edx, 8
    xor ecx, ecx
    call flashkv_pread_full
    cmp rax, 8
    jne .fail_data
    mov rax, [abs marker_readback]
    cmp rax, [abs prior_marker]
    jne .fail_data

    ; Session B's next park is treated as aborted: its range stays consumed.
    ; Leave a partial trailing record; allocator must round up, never fill it.
    mov rdi, r14
    mov esi, 12289
    call flashkv_ftruncate
    test rax, rax
    jnz .fail_data
    mov rdi, r14
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_data
    mov rdi, r14
    mov esi, 1
    mov edx, 100
    mov ecx, 409600
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    test rax, rax
    jnz .fail_data
    cmp qword [abs first_slot], 4
    jne .fail_data
    cmp qword [abs slot_count], 1
    jne .fail_data
    mov dword [abs test_stage], 11

    ; File-limit failure leaves both output sentinels untouched.
    mov rax, 0xaaaaaaaaaaaaaaaa
    mov [abs first_slot], rax
    mov rax, 0xbbbbbbbbbbbbbbbb
    mov [abs slot_count], rax
    mov rdi, r14
    mov esi, 1
    mov edx, 100
    mov ecx, 20480
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -E2BIG
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs slot_count], rax
    jne .fail_data

    mov dword [abs test_stage], 10
    ; Inject allocator fstat/ftruncate/fdatasync errors. Neither output may
    ; be published on failure; a failed post-truncate sync consumes the extent.
    mov rax, 0xaaaaaaaaaaaaaaaa
    mov [abs first_slot], rax
    mov rax, 0xbbbbbbbbbbbbbbbb
    mov [abs slot_count], rax
    mov qword [abs fault_syscall], 5
    mov qword [abs fault_kind], 2
    mov rdi, r14
    mov esi, 1
    mov edx, 100
    mov ecx, 409600
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs slot_count], rax
    jne .fail_data

    mov qword [abs fault_syscall], 77
    mov qword [abs fault_kind], 2
    mov rdi, r14
    mov esi, 1
    mov edx, 100
    mov ecx, 409600
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data

    mov qword [abs fault_syscall], 75
    mov qword [abs fault_kind], 2
    mov rdi, r14
    mov esi, 1
    mov edx, 100
    mov ecx, 409600
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs slot_count], rax
    jne .fail_data
    ; The extent was already extended before fdatasync failed: next reservation
    ; must start after that consumed range, not reuse it.
    mov rdi, r14
    mov esi, 1
    mov edx, 100
    mov ecx, 409600
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    test rax, rax
    jnz .fail_data
    cmp qword [abs first_slot], 6
    jne .fail_data
    mov dword [abs test_stage], 0

    mov dword [abs test_stage], 20
    ; Generation journal syscall failures: directory fsync, fstat and pwrite
    ; all leave the caller's generation sentinel unchanged.
    mov rax, 0xeeeeeeeeeeeeeeee
    mov [abs generation], rax
    mov qword [abs fault_syscall], 74
    mov qword [abs fault_kind], 2
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data

    mov qword [abs fault_syscall], 5
    mov qword [abs fault_kind], 2
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data

    mov qword [abs fault_syscall], 18
    mov qword [abs fault_kind], 2
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data

    ; EINTR and short pwrite are retried to exact completion.
    mov qword [abs fault_syscall], 18
    mov qword [abs fault_kind], 1
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 1
    jne .fail_data

    mov qword [abs fault_syscall], 18
    mov qword [abs fault_kind], 3
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 2
    jne .fail_data
    mov dword [abs test_stage], 0

    ; A full journal record followed by failed fdatasync is indeterminate.
    ; The output stays untouched; the next scan consumes that generation.
    mov rax, 0xeeeeeeeeeeeeeeee
    mov [abs generation], rax
    mov qword [abs fault_syscall], 75
    mov qword [abs fault_kind], 2
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 4
    jne .fail_data
    mov dword [abs test_stage], 0

    ; Existing-session validation is read-only and reports the last durable
    ; generation without reserving another one.
    mov rax, 0xeeeeeeeeeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_validate_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 4
    jne .fail_data

    ; Existing-session reserve validates first, then consumes generation 5.
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_existing_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 5
    jne .fail_data

    ; A missing journal for a known existing session must not be interpreted
    ; as generation zero or silently created by the read-only validator.
    mov rax, 0xeeeeeeeeeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id_limit]
    lea rdx, [abs generation]
    call flashkv_generation_validate_at
    cmp rax, -ENOENT
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data
    mov rdi, r12
    lea rsi, [abs session_id_limit]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_existing_at
    cmp rax, -ENOENT
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data

    ; An existing but empty journal is also corruption, not generation zero.
    mov rdi, r12
    lea rsi, [abs empty_journal_name]
    mov edx, O_RDWR | O_CREAT | O_EXCL
    mov ecx, 0o600
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs empty_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_existing_at
    cmp rax, -EUCLEAN
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data

    mov dword [abs test_stage], 30
    ; A valid-CRC UINT64_MAX generation must fail with -EOVERFLOW and leave
    ; the output sentinel untouched (rather than wrapping to generation zero).
    mov rdi, r12
    lea rsi, [abs fault_journal_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov rdi, r15
    lea rsi, [abs journal_work]
    mov edx, 64
    mov ecx, 256
    call flashkv_pread_full
    cmp rax, 64
    jne .fail_fault_journal
    mov qword [abs journal_work + 32], -1
    mov dword [abs journal_work + 56], 0
    lea rdi, [abs journal_work]
    mov esi, 64
    call flashkv_crc32c
    mov [abs journal_work + 56], eax
    mov rdi, r15
    lea rsi, [abs journal_work]
    mov edx, 64
    mov ecx, 256
    call flashkv_pwrite_full
    cmp rax, 64
    jne .fail_fault_journal
    mov rdi, r15
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_fault_journal
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs fault_session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EOVERFLOW
    jne .fail_data
    mov rax, 0xeeeeeeeeeeeeeeee
    cmp [abs generation], rax
    jne .fail_data
    mov dword [abs test_stage], 0

    mov dword [abs test_stage], 40
    ; Exercise the exact largest aligned signed off_t boundary without
    ; creating a huge file: injected ftruncate EIO proves validation passed.
    mov rax, 0xaaaaaaaaaaaaaaaa
    mov [abs first_slot], rax
    mov rax, 0xbbbbbbbbbbbbbbbb
    mov [abs slot_count], rax
    mov qword [abs fault_syscall], 77
    mov qword [abs fault_kind], 2
    mov rdi, r14
    mov rsi, 0x7fffffffffff8
    mov rdx, 0x7fffffffffffffff
    mov rcx, 0x7ffffffffffff000
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -EIO
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs slot_count], rax
    jne .fail_data

    mov dword [abs test_stage], 41
    ; One slot beyond the signed off_t/file limit must be rejected before
    ; ftruncate and must not publish either output.
    mov rdi, r14
    mov rsi, 0x7fffffffffff9
    mov rdx, 0x7fffffffffffffff
    mov rcx, 0x7ffffffffffff000
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -E2BIG
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs slot_count], rax
    jne .fail_data

    mov dword [abs test_stage], 42
    ; ftruncate creates a sparse 64 MiB extent. The allocator must derive
    ; high-water from st_size and skip all 16,384 preceding logical slots.
    mov rdi, r14
    mov rsi, 67108864
    call flashkv_ftruncate
    test rax, rax
    jnz .fail_data
    mov rdi, r14
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_data
    mov rdi, r14
    mov esi, 1
    mov edx, 32768
    mov ecx, 134217728
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    test rax, rax
    jnz .fail_data
    cmp qword [abs first_slot], 16384
    jne .fail_data
    cmp qword [abs slot_count], 1
    jne .fail_data
    mov dword [abs test_stage], 0

    mov dword [abs test_stage], 43
    ; Reject slot-count-to-byte-offset overflow and unsigned addition overflow.
    mov rax, 0xaaaaaaaaaaaaaaaa
    mov [abs first_slot], rax
    mov rax, 0xbbbbbbbbbbbbbbbb
    mov [abs slot_count], rax
    mov rdi, r14
    mov rsi, 0x20000000000000
    mov rdx, -1
    mov rcx, 0x7ffffffffffff000
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -EOVERFLOW
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs slot_count], rax
    jne .fail_data

    mov rdi, r14
    mov rsi, -1
    mov rdx, -1
    mov rcx, 0x7ffffffffffff000
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -EOVERFLOW
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs first_slot], rax
    jne .fail_data
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs slot_count], rax
    jne .fail_data
    mov dword [abs test_stage], 0

    ; Reserve generations 1 and 2 for one exact 16-byte session identity.
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 1
    jne .fail_data
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 2
    jne .fail_data

    ; Append a deliberately torn two-byte tail to the 128-byte journal.
    mov rdi, r12
    lea rsi, [abs journal_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov rdi, r15
    lea rsi, [abs torn_tail]
    mov edx, 2
    mov ecx, 128
    call flashkv_pwrite_full
    cmp rax, 2
    jne .fail_journal
    mov rdi, r15
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_journal
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data

    ; Read-only validation accepts a repairable partial tail but reports
    ; only the last complete generation and does not change the output on error.
    mov rax, 0xeeeeeeeeeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_validate_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 2
    jne .fail_data

    ; The incomplete final reservation is repaired in place; next gen is 3.
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation], 3
    jne .fail_data

    ; Journal is now exactly three complete 64-byte records.
    mov rdi, r12
    lea rsi, [abs journal_name]
    mov edx, O_RDONLY
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov eax, SYS_fstat
    mov edi, r15d
    lea rsi, [abs stat_buf]
    syscall
    test rax, rax
    js .fail_journal
    cmp qword [abs stat_buf + 48], 192
    jne .fail_journal
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data

    ; Complete-record corruption must fail closed and preserve the output.
    mov rdi, r12
    lea rsi, [abs journal_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov rdi, r15
    lea rsi, [abs bad_magic]
    mov edx, 1
    xor ecx, ecx
    call flashkv_pwrite_full
    cmp rax, 1
    jne .fail_journal
    mov rdi, r15
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_journal
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data
    mov rax, 0xcccccccccccccccc
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EUCLEAN
    jne .fail_data
    mov rax, 0xcccccccccccccccc
    cmp [abs generation], rax
    jne .fail_data

    ; Restore magic, then independently corrupt the stored CRC byte.
    mov rdi, r12
    lea rsi, [abs journal_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov rdi, r15
    lea rsi, [abs good_magic]
    mov edx, 1
    xor ecx, ecx
    call flashkv_pwrite_full
    cmp rax, 1
    jne .fail_journal
    mov rdi, r15
    lea rsi, [abs corrupt_byte]
    mov edx, 1
    mov ecx, 56
    call flashkv_pread_full
    cmp rax, 1
    jne .fail_journal
    mov al, [abs corrupt_byte]
    mov [abs good_crc_byte], al
    xor byte [abs corrupt_byte], 1
    mov rdi, r15
    lea rsi, [abs corrupt_byte]
    mov edx, 1
    mov ecx, 56
    call flashkv_pwrite_full
    cmp rax, 1
    jne .fail_journal
    mov rdi, r15
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_journal
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data
    mov rax, 0xdddddddddddddddd
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EUCLEAN
    jne .fail_data
    mov rax, 0xdddddddddddddddd
    cmp [abs generation], rax
    jne .fail_data

    ; Restore the original CRC byte so semantic corruption cases are isolated.
    mov rdi, r12
    lea rsi, [abs journal_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov rdi, r15
    lea rsi, [abs good_crc_byte]
    mov edx, 1
    mov ecx, 56
    call flashkv_pwrite_full
    cmp rax, 1
    jne .fail_journal
    mov rdi, r15
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_journal
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data

    ; A full 16 MiB generation journal is rejected before an unbounded
    ; scan; output generation must remain untouched.
    mov rdi, r12
    lea rsi, [abs limit_journal_name]
    mov edx, O_RDWR | O_CREAT | O_EXCL
    mov ecx, 0o600
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov rdi, r15
    mov esi, GEN_JOURNAL_MAX_BYTES
    call flashkv_ftruncate
    test rax, rax
    jnz .fail_journal
    mov rdi, r15
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_journal
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data
    mov rax, 0xeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id_limit]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -E2BIG
    jne .fail_data
    mov rax, 0xeeeeeeee
    cmp [abs generation], rax
    jne .fail_data

    ; Semantic corruption matrix with valid recomputed CRC32C.
    mov rdi, r12
    mov esi, 0
    mov edx, 8
    mov ecx, 1
    call test_corrupt_record
    test eax, eax
    jnz .semantic_failure
    mov rdi, r12
    mov esi, 0
    mov edx, 12
    mov ecx, 1
    call test_corrupt_record
    test eax, eax
    jnz .semantic_failure
    mov rdi, r12
    mov esi, 0
    mov edx, 16
    mov ecx, 1
    call test_corrupt_record
    test eax, eax
    jnz .semantic_failure
    mov rdi, r12
    mov esi, 0
    mov edx, 40
    mov ecx, 1
    call test_corrupt_record
    test eax, eax
    jnz .semantic_failure
    ; First record generation 1 -> 0.
    mov rdi, r12
    mov esi, 0
    mov edx, 32
    mov ecx, 1
    call test_corrupt_record
    test eax, eax
    jnz .semantic_failure
    ; Second record generation 2 -> 1 (duplicate/decreasing).
    mov rdi, r12
    mov esi, 64
    mov edx, 32
    mov ecx, 3
    call test_corrupt_record
    test eax, eax
    jnz .semantic_failure
    jmp .cleanup

.semantic_failure:
    mov edi, eax
    add edi, 40
    jmp .exit


    ; End-to-end transaction proof: A/gen1, A/gen2 and B/gen1 each get
    ; a fresh ledger slot, a durable record commit and an immutable manifest.
    mov dword [abs test_stage], 50
    mov rdi, r12
    mov rsi, r14
    lea rdx, [abs txn_session_a]
    lea rcx, [abs txn_manifest_a1]
    lea r8, [abs txn_temp_a1]
    xor r9d, r9d
    call test_publish_snapshot
    test rax, rax
    js .transaction_failure
    mov dword [abs test_stage], 51
    mov rdi, r12
    mov rsi, r14
    lea rdx, [abs txn_session_a]
    lea rcx, [abs txn_manifest_a2]
    lea r8, [abs txn_temp_a2]
    mov r9d, 1
    call test_publish_snapshot
    test rax, rax
    js .transaction_failure
    mov dword [abs test_stage], 52
    mov rdi, r12
    mov rsi, r14
    lea rdx, [abs txn_session_b]
    lea rcx, [abs txn_manifest_b1]
    lea r8, [abs txn_temp_b1]
    xor r9d, r9d
    call test_publish_snapshot
    test rax, rax
    js .transaction_failure

    ; A later park consumes generation 3, then its slot reservation fails.
    ; The failure path must not issue record_commit or publish a manifest.
    mov dword [abs test_stage], 53
    mov rdi, r12
    lea rsi, [abs txn_session_a]
    lea rdx, [abs txn_generation]
    call flashkv_generation_reserve_existing_at
    test rax, rax
    js .transaction_failure
    cmp qword [abs txn_generation], 3
    jne .transaction_failure
    mov qword [abs first_slot], 0xdeadbeef
    mov qword [abs slot_count], 0xcafebabe
    mov qword [abs fault_syscall], 77       ; ftruncate
    mov qword [abs fault_kind], 2           ; injected EIO
    mov rdi, r14
    mov esi, 1
    mov edx, 128
    mov ecx, 524288
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    cmp rax, -EIO
    jne .transaction_failure
    mov rax, 0xdeadbeef
    cmp [abs first_slot], rax
    jne .transaction_failure
    mov rax, 0xcafebabe
    cmp [abs slot_count], rax
    jne .transaction_failure
    mov dword [abs test_stage], 54

    ; Existing committed manifests and their records remain recoverable.
    lea rax, [abs txn_scan_config]
    mov qword [rax + 0], 0
    mov [rax + 0], r14
    mov qword [rax + 8], 128
    mov qword [rax + 16], 524288
    lea rdx, [abs txn_dirents]
    mov [rax + 24], rdx
    mov qword [rax + 32], 4096
    lea rdx, [abs txn_manifest_buffer]
    mov [rax + 40], rdx
    mov qword [rax + 48], 4096
    lea rdx, [abs txn_identity]
    mov [rax + 56], rdx
    lea rdx, [abs txn_record_scratch]
    mov [rax + 64], rdx
    lea rdx, [abs txn_bitmap]
    mov [rax + 72], rdx
    mov qword [rax + 80], 16
    lea rdx, [abs txn_candidates]
    mov [rax + 88], rdx
    mov qword [rax + 96], 4
    lea rdx, [abs txn_candidate_count]
    mov [rax + 104], rdx
    mov rdi, r12
    lea rsi, [abs txn_scan_config]
    call flashkv_recovery_scan
    cmp rax, 3
    jne .transaction_failure
    cmp qword [abs txn_candidate_count], 3
    jne .transaction_failure
    mov dword [abs test_stage], 55
    jmp .cleanup

.transaction_failure:
    mov dword [abs test_stage], 56
    jmp .fail_data

.cleanup:
    ; Cleanup only files owned by this test; release lock first.
    mov rdi, r14
    call flashkv_close
    test rax, rax
    jnz .fail_unlock
    mov rdi, r13
    call flashkv_writer_unlock
    test rax, rax
    jnz .fail_dir
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_manifest_a1]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_manifest_a2]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_manifest_b1]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_journal_a]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_journal_b]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_temp_a1]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_temp_a2]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs txn_temp_b1]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs data_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_dir
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs journal_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_dir
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs limit_journal_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_dir
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs fault_journal_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_dir
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs empty_journal_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_dir
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs lock_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_dir
    mov rdi, r12
    call flashkv_close
    test rax, rax
    jnz .fail
    mov eax, SYS_unlinkat
    mov edi, ebx
    lea rsi, [abs test_dir_name]
    mov edx, AT_REMOVEDIR
    syscall
    test rax, rax
    js .fail
    mov rdi, rbx
    call flashkv_close
    test rax, rax
    jnz .fail
    xor edi, edi
    jmp .exit

.fail_fault_journal:
    mov rdi, r15
    call flashkv_close
    jmp .fail_data
.fail_journal:
    mov rdi, r15
    call flashkv_close
.fail_data:
    mov rdi, r14
    call flashkv_close
.fail_unlock:
    mov rdi, r13
    call flashkv_writer_unlock
.fail_dir:
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs journal_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs fault_journal_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs empty_journal_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs limit_journal_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs data_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs lock_name]
    xor edx, edx
    syscall
    mov rdi, r12
    call flashkv_close
    mov eax, SYS_unlinkat
    mov edi, ebx
    lea rsi, [abs test_dir_name]
    mov edx, AT_REMOVEDIR
    syscall
    mov rdi, rbx
    call flashkv_close
.fail:
    mov edi, [abs test_stage]
    test edi, edi
    jnz .exit
    mov edi, 1
.exit:
    mov eax, 60
    syscall
    ud2

; Mutate one byte of a complete record, recompute its CRC, require -EUCLEAN
; with an unchanged output sentinel, then restore the original 64-byte record.
; Inputs: rdi=dirfd, esi=file offset, edx=record byte offset, ecx=xor mask.
; Returns eax=0 on success, 1 on any failed assertion or I/O operation.
test_corrupt_record:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16
    mov [rsp], ecx
    mov r12, rdi
    mov r13d, esi
    mov r14d, edx
    mov r15d, 1
    mov rdi, r12
    lea rsi, [abs journal_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .tcr_fail
    mov rbx, rax
    mov r15d, 2
    mov rdi, rbx
    lea rsi, [abs journal_work]
    mov edx, 64
    mov ecx, r13d
    call flashkv_pread_full
    cmp rax, 64
    jne .tcr_close_fail
    mov r15d, 3
    lea rsi, [abs journal_work]
    lea rdi, [abs journal_saved]
    mov ecx, 64
    cld
    rep movsb
    mov al, [rsp]
    xor byte [abs journal_work + r14], al
    mov dword [abs journal_work + 56], 0
    lea rdi, [abs journal_work]
    mov esi, 64
    call flashkv_crc32c
    mov [abs journal_work + 56], eax
    mov rdi, rbx
    lea rsi, [abs journal_work]
    mov edx, 64
    mov ecx, r13d
    call flashkv_pwrite_full
    cmp rax, 64
    jne .tcr_close_fail
    mov r15d, 4
    mov rdi, rbx
    call flashkv_fdatasync
    test rax, rax
    jnz .tcr_close_fail
    mov r15d, 5
    mov rdi, rbx
    call flashkv_close
    test rax, rax
    jnz .tcr_fail
    mov rax, 0xeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_at
    cmp rax, -EUCLEAN
    jne .tcr_fail
    mov r15d, 6
    mov rax, 0xeeeeeeee
    cmp [abs generation], rax
    jne .tcr_fail

    ; The read-only validator must reject the same complete corrupt record.
    mov rax, 0xeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_validate_at
    cmp rax, -EUCLEAN
    jne .tcr_fail
    mov rax, 0xeeeeeeee
    cmp [abs generation], rax
    jne .tcr_fail

    mov rax, 0xeeeeeeee
    mov [abs generation], rax
    mov rdi, r12
    lea rsi, [abs session_id]
    lea rdx, [abs generation]
    call flashkv_generation_reserve_existing_at
    cmp rax, -EUCLEAN
    jne .tcr_fail
    mov rax, 0xeeeeeeee
    cmp [abs generation], rax
    jne .tcr_fail
    mov r15d, 7
    ; Restore the original valid record so the next independent case starts clean.
    mov rdi, r12
    lea rsi, [abs journal_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .tcr_fail
    mov rbx, rax
    mov r15d, 8
    mov rdi, rbx
    lea rsi, [abs journal_saved]
    mov edx, 64
    mov ecx, r13d
    call flashkv_pwrite_full
    cmp rax, 64
    jne .tcr_close_fail
    mov r15d, 9
    mov rdi, rbx
    call flashkv_fdatasync
    test rax, rax
    jnz .tcr_close_fail
    mov rdi, rbx
    call flashkv_close
    test rax, rax
    jnz .tcr_fail
    xor eax, eax
    jmp .tcr_return
.tcr_close_fail:
    mov rdi, rbx
    call flashkv_close
.tcr_fail:
    mov eax, r15d
    test eax, eax
    jnz .tcr_return
    mov eax, 1
.tcr_return:
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

SECTION .text


; Commit one allocator-owned record and publish its matching immutable manifest.
; Inputs: rdi=dirfd, rsi=datafd, rdx=session_id[16], rcx=final basename,
;         r8=temp basename, r9d=1 for existing-session generation.
; Returns 0 or a negative errno. Caller holds the global writer lock.
test_publish_snapshot:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov [abs txn_temp_ptr], r8
    mov [abs txn_existing], r9

    mov rdi, r12
    mov rsi, r14
    lea rdx, [abs txn_generation]
    cmp qword [abs txn_existing], 0
    jne .txn_existing_generation
    call flashkv_generation_reserve_at
    jmp .txn_generation_done
.txn_existing_generation:
    call flashkv_generation_reserve_existing_at
.txn_generation_done:
    test rax, rax
    js .txn_return

    mov rdi, r13
    mov esi, 1
    mov edx, 128
    mov ecx, 524288
    lea r8, [abs first_slot]
    lea r9, [abs slot_count]
    call flashkv_slot_reserve_append
    test rax, rax
    js .txn_return

    ; Record identity = generation + session + fingerprint + logical block 7.
    mov rax, [abs txn_generation]
    mov [abs txn_record_metadata], rax
    lea rdi, [abs txn_record_metadata + 8]
    mov rsi, r14
    mov ecx, 16
    cld
    rep movsb
    lea rdi, [abs txn_record_metadata + 24]
    lea rsi, [abs txn_fingerprint]
    mov ecx, 32
    rep movsb
    mov qword [abs txn_record_metadata + 56], 7

    lea rdi, [abs txn_record]
    lea rsi, [abs txn_payload]
    mov edx, 4
    lea rcx, [abs txn_record_metadata]
    call flashkv_record_build
    test rax, rax
    js .txn_return

    mov rdi, r13
    lea rsi, [abs txn_record]
    mov rdx, [abs first_slot]
    shl rdx, 12
    mov ecx, 524288
    call flashkv_record_commit
    test rax, rax
    js .txn_return

    ; Manifest metadata and its single inventory entry mirror the record.
    mov rax, [abs txn_generation]
    mov [abs txn_manifest_metadata], rax
    lea rdi, [abs txn_manifest_metadata + 8]
    mov rsi, r14
    mov ecx, 16
    rep movsb
    lea rdi, [abs txn_manifest_metadata + 24]
    lea rsi, [abs txn_fingerprint]
    mov ecx, 32
    rep movsb
    mov dword [abs txn_manifest_metadata + 56], 1
    mov dword [abs txn_manifest_metadata + 60], 1
    mov qword [abs txn_manifest_metadata + 64], 4

    mov qword [abs txn_entry], 7
    mov rax, [abs first_slot]
    mov [abs txn_entry + 8], rax
    mov dword [abs txn_entry + 16], 4
    mov dword [abs txn_entry + 20], 0

    lea rdi, [abs txn_manifest_buffer]
    mov esi, 4096
    lea rdx, [abs txn_manifest_metadata]
    lea rcx, [abs txn_entry]
    mov r8d, 1
    call flashkv_manifest_build
    test rax, rax
    js .txn_return
    mov [abs txn_manifest_length], rax

    mov rdi, r12
    mov rsi, [abs txn_temp_ptr]
    mov rdx, r15
    lea rcx, [abs txn_manifest_buffer]
    mov r8, [abs txn_manifest_length]
    call flashkv_manifest_publish_at
.txn_return:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; Shared one-shot syscall injector for allocator and positional-I/O test builds.
; fault_kind: 1=EINTR, 2=EIO, 3=2-byte short pwrite, 4=ENOSPC.
flashkv_allocation_test_syscall:
    cmp     rax, [abs fault_syscall]
    jne     .alloc_real
    mov     r11, [abs fault_kind]
    test    r11, r11
    jz      .alloc_real
    mov     qword [abs fault_kind], 0
    cmp     r11, 1
    je      .alloc_eintr
    cmp     r11, 3
    je      .alloc_short
    cmp     r11, 4
    je      .alloc_enospc
    mov     rax, -EIO
    ret
.alloc_short:
    cmp     eax, 18
    jne     .alloc_eio
    cmp     rdx, 2
    jbe     .alloc_real
    mov     edx, 2
    jmp     .alloc_real
.alloc_enospc:
    mov     rax, -28
    ret
.alloc_eintr:
    mov     rax, -4
    ret
.alloc_eio:
    mov     rax, -EIO
    ret
.alloc_real:
    syscall
    ret

flashkv_test_syscall:
    jmp flashkv_allocation_test_syscall


SECTION .rodata
tmp_dir: db "/tmp", 0

SECTION .data
test_dir_name: db "flashkv-allocation-ledger-test-", "00000000", 0

SECTION .rodata
lock_name: db "flashkv-allocation-ledger-test.lock", 0
data_name: db "flashkv-allocation-ledger-test.data", 0
txn_journal_a: db "g-101112131415161718191a1b1c1d1e1f.log", 0
txn_journal_b: db "g-202122232425262728292a2b2c2d2e2f.log", 0
txn_manifest_a1: db "s-101112131415161718191a1b1c1d1e1f-g-0000000000000001.mf1", 0
txn_manifest_a2: db "s-101112131415161718191a1b1c1d1e1f-g-0000000000000002.mf1", 0
txn_manifest_b1: db "s-202122232425262728292a2b2c2d2e2f-g-0000000000000001.mf1", 0
txn_temp_a1: db "txn-a1.tmp", 0
txn_temp_a2: db "txn-a2.tmp", 0
txn_temp_b1: db "txn-b1.tmp", 0
txn_session_a: db 0x10,0x11,0x12,0x13,0x14,0x15,0x16,0x17,0x18,0x19,0x1a,0x1b,0x1c,0x1d,0x1e,0x1f
txn_session_b: db 0x20,0x21,0x22,0x23,0x24,0x25,0x26,0x27,0x28,0x29,0x2a,0x2b,0x2c,0x2d,0x2e,0x2f
txn_fingerprint: times 32 db 0x5a
txn_payload: db "KV!!"
journal_name: db "g-00112233445566778899aabbccddeeff.log", 0
fault_journal_name: db "g-102132435465768798a9bacbdcedfe0f.log", 0
empty_journal_name: db "g-a0a1a2a3a4a5a6a7a8a9aaabacadaeaf.log", 0
empty_session_id: db 0xa0,0xa1,0xa2,0xa3,0xa4,0xa5,0xa6,0xa7
                  db 0xa8,0xa9,0xaa,0xab,0xac,0xad,0xae,0xaf
fault_session_id: db 0x10,0x21,0x32,0x43,0x54,0x65,0x76,0x87
                  db 0x98,0xa9,0xba,0xcb,0xdc,0xed,0xfe,0x0f
limit_journal_name: db "g-ffeeddccbbaa99887766554433221100.log", 0
session_id: db 0x00,0x11,0x22,0x33,0x44,0x55,0x66,0x77
            db 0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff
session_id_limit: db 0xff,0xee,0xdd,0xcc,0xbb,0xaa,0x99,0x88
                  db 0x77,0x66,0x55,0x44,0x33,0x22,0x11,0x00
torn_tail: db 0xa5,0x5a
bad_magic: db 0
good_magic: db 'F'
prior_marker: dq 0x4b565f5345535341

SECTION .bss
align 8
first_slot: resq 1
slot_count: resq 1
generation: resq 1
stat_buf: resb 144
wait_status: resd 1
marker_readback: resq 1
corrupt_byte: resb 1
good_crc_byte: resb 1
journal_work: resb 64
journal_saved: resb 64
fault_syscall: resq 1
fault_kind: resq 1
test_stage: resd 1
txn_generation: resq 1
txn_existing: resq 1
txn_temp_ptr: resq 1
txn_manifest_length: resq 1
txn_record_metadata: resb 64
txn_manifest_metadata: resb 72
txn_entry: resb 24
txn_record: resb 4096
txn_manifest_buffer: resb 4096
txn_dirents: resb 4096
txn_identity: resb 24
txn_record_scratch: resb 4096
txn_bitmap: resb 16
txn_candidates: resb 4 * 96
txn_candidate_count: resq 1
txn_scan_config: resb 112
