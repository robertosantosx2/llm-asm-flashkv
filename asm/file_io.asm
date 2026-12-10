; Thin Linux x86-64 positional-I/O and durability syscall wrappers.
; Raw syscall wrappers return byte count / zero / negative errno.
; Exact-transfer helpers retry EINTR and short positive I/O; callers still own
; configured file bounds, buffer lifetime, and higher-level transaction policy.
;
; flashkv_pread64(rdi=fd, rsi=buffer, rdx=count, rcx=offset)
; flashkv_pwrite64(rdi=fd, rsi=buffer, rdx=count, rcx=offset)
; flashkv_fdatasync(rdi=fd)
; flashkv_ftruncate(rdi=fd, rsi=length)

BITS 64
GLOBAL flashkv_pread64
GLOBAL flashkv_pwrite64
GLOBAL flashkv_fdatasync
GLOBAL flashkv_ftruncate
GLOBAL flashkv_pread_full
GLOBAL flashkv_pwrite_full
GLOBAL flashkv_pread_full_counted
GLOBAL flashkv_pwrite_full_counted

%define SYS_pread64    17
%define SYS_pwrite64   18
%define SYS_fdatasync  75
%define SYS_ftruncate  77
%define EINTR           4
%define EIO             5
%define ENODATA         61
%define EINVAL          22
%define EOVERFLOW       75

SECTION .text
flashkv_pread64:
    mov     r10, rcx
    mov     eax, SYS_pread64
    %ifdef FLASHKV_TEST_SYSCALL_HOOKS
    call    flashkv_test_syscall
    %else
    syscall
    %endif
    ret

flashkv_pwrite64:
    mov     r10, rcx
    mov     eax, SYS_pwrite64
    %ifdef FLASHKV_TEST_SYSCALL_HOOKS
    call    flashkv_test_syscall
    %else
    syscall
    %endif
    ret

flashkv_fdatasync:
    mov     eax, SYS_fdatasync
    %ifdef FLASHKV_TEST_SYSCALL_HOOKS
    call    flashkv_test_syscall
    %else
    syscall
    %endif
    ret

flashkv_ftruncate:
    mov     eax, SYS_ftruncate
    %ifdef FLASHKV_TEST_SYSCALL_HOOKS
    call    flashkv_test_syscall
    %else
    syscall
    %endif
    ret

; Counted variants accept r8=pointer to caller-owned {bytes, errors} qwords.
; The caller initializes both fields and owns synchronization/lifetime. Counters
; saturate at UINT64_MAX. Bytes include successful short syscalls even if a later
; syscall fails. Existing entry points retain their original four-argument ABI.
; flashkv_pread_full_counted(rdi=fd, rsi=buffer, rdx=count, rcx=offset, r8=counter)
; flashkv_pwrite_full_counted(rdi=fd, rsi=buffer, rdx=count, rcx=offset, r8=counter)
;
; Exact-transfer helpers. Return the original byte count on success, otherwise
; a negative errno. Retry EINTR and short positive transfers. A zero-byte
; transfer before completion is -EIO for writes and -ENODATA for reads.
; flashkv_pread_full(rdi=fd, rsi=buffer, rdx=count, rcx=offset)
; flashkv_pwrite_full(rdi=fd, rsi=buffer, rdx=count, rcx=offset)
flashkv_pread_full:
    xor     r8d, r8d
    xor     r9d, r9d
    jmp     flashkv_io_full_worker
flashkv_pwrite_full:
    ; Shared worker: r8d=1 selects pwrite, 0 selects pread.
    mov     r8d, 1
    xor     r9d, r9d
    jmp     flashkv_io_full_worker
flashkv_pread_full_counted:
    mov     r9, r8                 ; fifth argument: counter pointer
    xor     r8d, r8d               ; operation: pread
    jmp     flashkv_io_full_worker
flashkv_pwrite_full_counted:
    mov     r9, r8                 ; fifth argument: counter pointer
    mov     r8d, 1                 ; operation: pwrite
    jmp     flashkv_io_full_worker

flashkv_io_full_worker:
    test    rcx, rcx
    js      .full_invalid
    test    rdx, rdx
    jz      .full_zero
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                ; fd
    mov     r13, rsi                ; current buffer
    mov     r14, rdx                ; remaining bytes
    mov     r15, rdx                ; original count
    mov     rbx, rcx                ; current offset
    ; r8d is caller-saved and cannot survive calls: save operation in stack.
    sub     rsp, 16
    mov     [rsp], r9                 ; optional caller-owned counter
    mov     [rsp + 8], r8d             ; operation selector
.full_loop:
    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, r14
    mov     rcx, rbx
    cmp     dword [rsp + 8], 0
    jne     .do_pwrite
    call    flashkv_pread64
    jmp     .io_result
.do_pwrite:
    call    flashkv_pwrite64
.io_result:
    test    rax, rax
    js      .negative
    jz      .zero_transfer
    ; Account each successful syscall immediately, including short transfers.
    ; Saturation avoids wrapping caller-owned observability state.
    mov     r10, [rsp]
    test    r10, r10
    jz      .counted_bytes_done
    add     qword [r10], rax
    jnc     .counted_bytes_done
    mov     qword [r10], -1
.counted_bytes_done:
    cmp     rax, r14
    ja      .overflow
    add     r13, rax
    jc      .overflow
    sub     r14, rax
    add     rbx, rax
    js      .overflow
    test    r14, r14
    jnz     .full_loop
    mov     rax, r15
    jmp     .full_return
.negative:
    cmp     rax, -EINTR
    je      .full_loop
    call    .count_error
    jmp     .full_return
.zero_transfer:
    call    .count_error
    cmp     dword [rsp + 8], 0
    jne     .write_zero
    mov     rax, -ENODATA
    jmp     .full_return
.write_zero:
    mov     rax, -EIO
    jmp     .full_return
.overflow:
    call    .count_error
    mov     rax, -EOVERFLOW
.full_return:
    add     rsp, 16
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
; r10 is the optional counter pointer. Increment errors with saturation.
.count_error:
    ; CALL pushed a return address; worker-local counter is at [rsp + 8].
    mov     r10, [rsp + 8]
    test    r10, r10
    jz      .count_error_done
    add     qword [r10 + 8], 1
    jnc     .count_error_done
    mov     qword [r10 + 8], -1
.count_error_done:
    ret
.full_invalid:
    mov     rax, -EINVAL
    ret
.full_zero:
    xor     eax, eax
    ret
