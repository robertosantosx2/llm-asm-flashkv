; Global cooperating-writer exclusion for the managed FlashKV directory.
; x86-64 Linux, direct syscalls, no libc.
;
; flashkv_writer_lock_at(rdi=dirfd, rsi=lock_basename) -> fd >= 0 or -errno.
; flashkv_writer_unlock(rdi=locked_fd) -> 0 or first negative errno; always closes.
BITS 64
DEFAULT REL
GLOBAL flashkv_writer_lock_at
GLOBAL flashkv_writer_unlock

%define SYS_fsync       74
%define SYS_flock       73
%define LOCK_EX         2
%define LOCK_NB         4
%define LOCK_UN         8
%define EINTR           4
%define EEXIST          17
%define EAGAIN          11
%define EBUSY           16
%define O_RDWR          2
%define O_CREAT         64
%define O_EXCL          128
%define LOCK_MODE       0x180

extern flashkv_open_regular_at
extern flashkv_close

SECTION .text
flashkv_writer_lock_at:
    push    rbx
    push    r12
    push    r13
    mov     r12, rdi
    mov     r13, rsi

    ; First creator makes a permanent lock inode. The helper adds CLOEXEC and
    ; NOFOLLOW and rejects non-regular objects.
    mov     rdi, r12
    mov     rsi, r13
    mov     edx, O_RDWR | O_CREAT | O_EXCL
    mov     ecx, LOCK_MODE
    call    flashkv_open_regular_at
    test    rax, rax
    jns     .created
    cmp     rax, -EEXIST
    jne     .return

    ; Existing permanent lock file: open a fresh open-file-description.
    mov     rdi, r12
    mov     rsi, r13
    mov     edx, O_RDWR
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .return
    mov     ebx, eax
    jmp     .sync_directory

.created:
    mov     ebx, eax
    jmp     .sync_directory

.sync_directory:
    ; Sync on every acquisition, not just creation: a previous directory fsync
    ; may have failed while leaving the lock inode visible in this process.
    mov     eax, SYS_fsync
    mov     edi, r12d
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    cmp     rax, -EINTR
    je      .sync_directory
    test    rax, rax
    js      .close_error

.acquire:
    mov     edi, ebx
    mov     esi, LOCK_EX | LOCK_NB
    mov     eax, SYS_flock
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    cmp     rax, -EINTR
    je      .acquire
    cmp     rax, -EAGAIN
    je      .busy_error
    test    rax, rax
    js      .close_error
    mov     eax, ebx
    jmp     .return

.busy_error:
    mov     r12, -EBUSY
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, r12
    jmp     .return
.close_error:
    mov     r12, rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, r12
.return:
    pop     r13
    pop     r12
    pop     rbx
    ret

flashkv_writer_unlock:
    push    rbx
    push    r12
    sub     rsp, 8
    mov     ebx, edi
.unlock_retry:
    mov     eax, SYS_flock
    mov     edi, ebx
    mov     esi, LOCK_UN
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    cmp     rax, -EINTR
    je      .unlock_retry
    mov     r12, rax
    mov     rdi, rbx
    call    flashkv_close
    test    r12, r12
    js      .unlock_first_error
    mov     r12, rax
.unlock_first_error:
    mov     rax, r12
    add     rsp, 8
    pop     r12
    pop     rbx
    ret
