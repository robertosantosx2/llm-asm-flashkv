; Allocation-ledger integration and crash/fault tests, no libc.
BITS 64
DEFAULT ABS
GLOBAL _start

%define FLASHKV_TEST_FILE_BACKEND_HOOKS 1
%define FLASHKV_TEST_SYSCALL_HOOKS 1
%define FLASHKV_TEST_ALLOCATOR_HOOKS 1
%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/file_lock.asm"
%include "asm/slot_allocator.asm"
%include "asm/generation_ledger.asm"

DEFAULT ABS

%define AT_FDCWD       -100
%define O_RDONLY       0
%define O_RDWR         2
%define O_DIRECTORY    0x10000
%define SYS_openat     257
%define SYS_unlinkat   263
%define SYS_memfd_create 319
%define SYS_fork       57
%define SYS_wait4      61
%define SYS_exit       60
%define SYS_pwrite64   18
%define EINTR          4
%define EIO            5
%define ENOSPC         28
%define EBUSY          16
%define EBADMSG        74

SECTION .text
_start:
    sub     rsp, 512
    ; Open /tmp as the trusted managed directory.
    mov     eax, SYS_openat
    mov     edi, AT_FDCWD
    lea     rsi, [tmp_dir]
    mov     edx, O_RDONLY | O_DIRECTORY
    xor     r10d, r10d
    syscall
    test    rax, rax
    js      .fail
    mov     r12, rax

    ; Remove stale journals from an interrupted prior test run.
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    lea     rsi, [journal_name]
    xor     edx, edx
    syscall
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    lea     rsi, [corrupt_name]
    xor     edx, edx
    syscall

    ; Inject EINTR into openat once; the managed-file wrapper must retry.
    mov     dword [fault_syscall], 257
    mov     dword [fault_kind], 1
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    test    rax, rax
    js      .fail
    mov     r13, rax
    mov     rdi, r13
    call    flashkv_writer_unlock
    test    rax, rax
    jnz     .fail

    ; A directory fsync failure must not acquire the lock; retrying the
    ; permanent inode must sync it successfully. EINTR is retried as well.
    mov     dword [fault_syscall], 74
    mov     dword [fault_kind], 3
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    cmp     rax, -EIO
    jne     .fail
    mov     dword [fault_syscall], 74
    mov     dword [fault_kind], 1
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    test    rax, rax
    js      .fail
    mov     r13, rax
    mov     dword [fault_syscall], 5
    mov     dword [fault_kind], 1
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    cmp     rax, -EBUSY
    jne     .fail
    mov     rdi, r13
    call    flashkv_writer_unlock
    test    rax, rax
    jnz     .fail

    ; Acquire a lock in the parent; a forked process must observe EBUSY.
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    test    rax, rax
    js      .fail
    mov     r13, rax
    mov     eax, SYS_fork
    syscall
    test    rax, rax
    js      .fail
    jz      .child_contended
    mov     r14, rax
    mov     eax, SYS_wait4
    mov     rdi, r14
    lea     rsi, [rsp + 400]
    xor     edx, edx
    xor     r10d, r10d
    syscall
    test    rax, rax
    js      .fail
    cmp     dword [rsp + 400], 0
    jne     .fail
    mov     rdi, r13
    call    flashkv_writer_unlock
    test    rax, rax
    jnz     .fail

    ; A child that exits while holding the lock must release it in the kernel.
    mov     eax, SYS_fork
    syscall
    test    rax, rax
    js      .fail
    jz      .child_holds_lock
    mov     r14, rax
    mov     eax, SYS_wait4
    mov     rdi, r14
    lea     rsi, [rsp + 400]
    xor     edx, edx
    xor     r10d, r10d
    syscall
    test    rax, rax
    js      .fail
    cmp     dword [rsp + 400], 0
    jne     .fail
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    test    rax, rax
    js      .fail
    mov     r14, rax                ; hold global writer lock for all allocator calls

    ; Append-only slot allocator: first reservation starts at slot zero.
    mov     eax, SYS_memfd_create
    lea     rdi, [memfd_name]
    mov     esi, 1
    syscall
    test    rax, rax
    js      .fail
    mov     r15, rax
    mov     qword [out_first], -1
    mov     qword [out_count], -1
    mov     dword [fault_syscall], 5
    mov     dword [fault_kind], 1
    mov     rdi, r15
    mov     esi, 2
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    test    rax, rax
    jnz     .fail
    cmp     qword [out_first], 0
    jne     .fail
    cmp     qword [out_count], 2
    jne     .fail

    ; Simulate a committed record in session A / generation 1 at physical slot 0.
    ; Later reservations and aborted writes must never overwrite these bytes.
    mov     rdi, r15
    lea     rsi, [old_slot_expected]
    mov     edx, 4096
    xor     ecx, ecx
    call    flashkv_pwrite_full
    cmp     rax, 4096
    jne     .fail
    mov     rdi, r15
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail

    ; A second reservation starts after the durable high-water extent.
    ; ftruncate must transparently retry EINTR.
    mov     dword [fault_syscall], 77
    mov     dword [fault_kind], 1
    mov     rdi, r15
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    test    rax, rax
    jnz     .fail
    cmp     qword [out_first], 2
    jne     .fail

    ; A partial data-file tail is skipped, never filled or reused.
    mov     rdi, r15
    mov     esi, 8193
    call    flashkv_ftruncate
    test    rax, rax
    jnz     .fail
    mov     dword [fault_syscall], 75
    mov     dword [fault_kind], 1
    mov     rdi, r15
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    test    rax, rax
    jnz     .fail
    cmp     qword [out_first], 3
    jne     .fail

    ; fstat and ftruncate errors fail closed and leave outputs untouched.
    mov     rax, 0xaaaaaaaaaaaaaaaa
    mov     [out_first], rax
    mov     rax, 0xbbbbbbbbbbbbbbbb
    mov     [out_count], rax
    mov     dword [fault_syscall], 5
    mov     dword [fault_kind], 3
    mov     rdi, r15
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    cmp     rax, -EIO
    jne     .fail
    mov     dword [fault_syscall], 77
    mov     dword [fault_kind], 3
    mov     rdi, r15
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    cmp     rax, -EIO
    jne     .fail
    mov     rax, 0xaaaaaaaaaaaaaaaa
    cmp     [out_first], rax
    jne     .fail
    mov     rax, 0xbbbbbbbbbbbbbbbb
    cmp     [out_count], rax
    jne     .fail

    ; fdatasync failure returns no slot range. ftruncate may have extended the
    ; file, so the next attempt derives the high-water mark from fstat.
    mov     rax, 0xaaaaaaaaaaaaaaaa
    mov     [out_first], rax
    mov     rax, 0xbbbbbbbbbbbbbbbb
    mov     [out_count], rax
    mov     dword [fault_syscall], 75
    mov     dword [fault_kind], 3
    mov     rdi, r15
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    cmp     rax, -EIO
    jne     .fail
    mov     rax, 0xaaaaaaaaaaaaaaaa
    cmp     [out_first], rax
    jne     .fail
    mov     rax, 0xbbbbbbbbbbbbbbbb
    cmp     [out_count], rax
    jne     .fail
    mov     rdi, r15
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 32768
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    test    rax, rax
    jnz     .fail
    cmp     qword [out_first], 5
    jne     .fail

    ; Configured exact file limit is enforced before publishing output.
    mov     rax, 0xaaaaaaaaaaaaaaaa
    mov     [out_first], rax
    mov     rax, 0xbbbbbbbbbbbbbbbb
    mov     [out_count], rax
    mov     rdi, r15
    mov     esi, 1
    mov     edx, 8
    mov     ecx, 24576
    lea     r8, [out_first]
    lea     r9, [out_count]
    call    flashkv_slot_reserve_append
    cmp     rax, -ENOSPC
    jne     .fail
    mov     rax, 0xaaaaaaaaaaaaaaaa
    cmp     [out_first], rax
    jne     .fail

    ; Reserve generations 1 and 2, then validate the journal read-only.
    mov     qword [out_generation], -1
    mov     dword [fault_syscall], 74
    mov     dword [fault_kind], 3
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    cmp     rax, -EIO
    jne     .fail
    cmp     qword [out_generation], -1
    jne     .fail
    mov     dword [fault_syscall], 74
    mov     dword [fault_kind], 1
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 1
    jne     .fail
    mov     dword [fault_syscall], 75
    mov     dword [fault_kind], 1
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 2
    jne     .fail
    mov     qword [out_generation], -1
    mov     dword [fault_syscall], 5
    mov     dword [fault_kind], 7
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_validate_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 2
    jne     .fail

    ; Simulate a torn final journal record. Reservation repairs only that tail.
    mov     rdi, r12
    lea     rsi, [journal_name]
    mov     edx, O_RDWR
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .fail
    mov     r13, rax
    mov     rdi, r13
    mov     esi, 145
    call    flashkv_ftruncate
    test    rax, rax
    jnz     .fail
    mov     rdi, r13
    call    flashkv_close
    test    rax, rax
    jnz     .fail
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 3
    jne     .fail

    ; A short positive write followed by ENOSPC leaves a partial tail; retry
    ; overwrites only that tail and reserves generation 4.
    mov     rax, 0xaaaaaaaaaaaaaaaa
    mov     [out_generation], rax
    mov     dword [fault_syscall], 18
    mov     dword [fault_kind], 5
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    cmp     rax, -ENOSPC
    jne     .fail
    mov     rax, 0xaaaaaaaaaaaaaaaa
    cmp     [out_generation], rax
    jne     .fail
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 4
    jne     .fail

    ; EINTR is retried transparently during the next journal append.
    mov     dword [fault_syscall], 18
    mov     dword [fault_kind], 1
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 5
    jne     .fail

    ; A complete record followed by fdatasync failure is not returned, but
    ; remains a valid consumed generation if visible on the next scan.
    mov     rax, 0xaaaaaaaaaaaaaaaa
    mov     [out_generation], rax
    mov     dword [fault_syscall], 75
    mov     dword [fault_kind], 3
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    cmp     rax, -EIO
    jne     .fail
    mov     rax, 0xaaaaaaaaaaaaaaaa
    cmp     [out_generation], rax
    jne     .fail
    mov     rdi, r12
    lea     rsi, [session_id]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 7
    jne     .fail

    ; A distinct session gets an independent generation journal.
    mov     rdi, r12
    lea     rsi, [corrupt_session]
    lea     rdx, [out_generation]
    call    flashkv_generation_reserve_at
    test    rax, rax
    jnz     .fail
    cmp     qword [out_generation], 1
    jne     .fail

    ; Corrupt the journal magic and ensure read-only validation fails closed.
    mov     rdi, r12
    lea     rsi, [corrupt_name]
    mov     edx, O_RDWR
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .fail
    mov     r13, rax
    mov     byte [corrupt_byte], 0
    mov     rdi, r13
    lea     rsi, [corrupt_byte]
    mov     edx, 1
    xor     ecx, ecx
    call    flashkv_pwrite_full
    cmp     rax, 1
    jne     .fail
    mov     rdi, r13
    call    flashkv_fdatasync
    test    rax, rax
    jnz     .fail
    mov     rdi, r13
    call    flashkv_close
    test    rax, rax
    jnz     .fail
    mov     rdi, r12
    lea     rsi, [corrupt_session]
    lea     rdx, [out_generation]
    call    flashkv_generation_validate_at
    cmp     rax, -EBADMSG
    jne     .fail

    ; Verify the earlier committed physical slot is byte-identical after all
    ; subsequent reservations, a partial tail, and an injected failed park.
    mov     rdi, r15
    lea     rsi, [old_slot_snapshot]
    mov     edx, 4096
    xor     ecx, ecx
    call    flashkv_pread_full
    cmp     rax, 4096
    jne     .fail
    lea     rsi, [old_slot_expected]
    lea     rdi, [old_slot_snapshot]
    mov     ecx, 4096
    cld
    repe    cmpsb
    jne     .fail

    ; Remove test journals. The permanent lock inode is intentionally retained.
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    lea     rsi, [journal_name]
    xor     edx, edx
    syscall
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    lea     rsi, [corrupt_name]
    xor     edx, edx
    syscall
    mov     rdi, r15
    call    flashkv_close
    test    rax, rax
    jnz     .fail
    mov     rdi, r14
    call    flashkv_writer_unlock
    test    rax, rax
    jnz     .fail
    mov     rdi, r12
    call    flashkv_close
    test    rax, rax
    jnz     .fail
    xor     edi, edi
    jmp     .exit

.child_contended:
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    cmp     rax, -EBUSY
    jne     .child_fail
    xor     edi, edi
    mov     eax, SYS_exit
    syscall
.child_holds_lock:
    mov     rdi, r12
    lea     rsi, [lock_name]
    call    flashkv_writer_lock_at
    test    rax, rax
    js      .child_fail
    ; Deliberately exit without unlock; the kernel must release flock.
    xor     edi, edi
    mov     eax, SYS_exit
    syscall
.child_fail:
    mov     edi, 1
    mov     eax, SYS_exit
    syscall

.fail:
    mov     edi, 1
.exit:
    mov     eax, SYS_exit
    syscall
    ud2

; Test syscall hooks. A fault is one-shot. Kind 5 performs a 2-byte pwrite
; followed by kind 6 returning ENOSPC, leaving an incomplete final journal tail.
flashkv_test_syscall:
    cmp     eax, dword [fault_syscall]
    jne     .real
    mov     r11d, dword [fault_kind]
    cmp     r11d, 1
    je      .eintr
    cmp     r11d, 3
    je      .eio
    cmp     r11d, 4
    je      .enospc
    cmp     r11d, 5
    je      .short_then_error
    cmp     r11d, 6
    je      .enospc
.real:
    syscall
    ret
.eintr:
    mov     dword [fault_kind], 0
    mov     rax, -EINTR
    ret
.eio:
    mov     dword [fault_kind], 0
    mov     rax, -EIO
    ret
.enospc:
    mov     dword [fault_kind], 0
    mov     rax, -ENOSPC
    ret
.short_then_error:
    mov     dword [fault_kind], 6
    mov     edx, 2
    syscall
    ret

flashkv_allocator_test_syscall:
    cmp     eax, dword [fault_syscall]
    jne     .real
    cmp     dword [fault_kind], 1
    je      .eintr
    cmp     dword [fault_kind], 7
    je      .eintr
    cmp     dword [fault_kind], 3
    je      .eio
.real:
    syscall
    ret
.eintr:
    mov     dword [fault_kind], 0
    mov     rax, -EINTR
    ret
.eio:
    mov     dword [fault_kind], 0
    mov     rax, -EIO
    ret
.real:
    syscall
    ret

flashkv_file_backend_test_syscall:
    cmp     eax, dword [fault_syscall]
    jne     .real
    cmp     dword [fault_kind], 1
    je      .eintr
    cmp     dword [fault_kind], 3
    je      .eio
.real:
    syscall
    ret
.eintr:
    mov     dword [fault_kind], 0
    mov     rax, -EINTR
    ret
.eio:
    mov     dword [fault_kind], 0
    mov     rax, -EIO
    ret

SECTION .rodata
tmp_dir:       db "/tmp", 0
lock_name:     db ".flashkv-writer.lock", 0
journal_name:  db "g-000102030405060708090a0b0c0d0e0f.log", 0
corrupt_name:  db "g-11111111111111111111111111111111.log", 0
memfd_name:    db "flashkv-allocation-test", 0
session_id:    db 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
corrupt_session: times 16 db 0x11
old_slot_expected: times 4096 db 0xa5

SECTION .bss
old_slot_snapshot: resb 4096

SECTION .data
fault_syscall: dd 0
fault_kind:    dd 0
out_first:     dq 0
out_count:     dq 0
out_generation:dq 0
corrupt_byte:  db 0
