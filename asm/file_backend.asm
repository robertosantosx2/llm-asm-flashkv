; Safe managed-file entry points for Linux x86-64.
; No libc, no external symbols, no raw block-device access.
;
; flashkv_open_regular_at(rdi=dirfd, rsi=path, rdx=flags, rcx=mode)
;   Opens relative to dirfd, forcibly adding O_CLOEXEC | O_NOFOLLOW.
;   Returns fd >= 0 only for a regular file; otherwise returns negative errno.
;   If the opened object is not regular, it is closed and -EINVAL is returned.
;
; flashkv_close(rdi=fd) -> raw Linux close result (0 or negative errno).
;
; The caller is responsible for selecting a trusted directory fd and basename.
; O_NOFOLLOW rejects a final-component symlink; parent-directory resolution is
; intentionally delegated to the caller's already-open directory descriptor.

BITS 64
DEFAULT REL
GLOBAL flashkv_open_regular_at
GLOBAL flashkv_close

%define SYS_close       3
%define SYS_fstat       5
%define SYS_openat      257
%define O_CLOEXEC       0x80000
%define O_NOFOLLOW      0x20000
%define S_IFMT          0xf000
%define S_IFREG         0x8000
%define EINVAL           22

SECTION .text
flashkv_open_regular_at:
    push    rbx
    sub     rsp, 144                 ; struct stat, 16-byte aligned
    mov     r8, rdx                  ; preserve caller flags across syscall
    mov     r9, rcx                  ; preserve caller mode
    mov     rax, SYS_openat
    or      r8, O_CLOEXEC | O_NOFOLLOW
    mov     rdx, r9
    mov     r10, rdx                 ; openat mode is in r10
    mov     rdx, r9
    mov     r10, r9
    mov     rdx, r8                  ; openat flags
    ; Re-establish Linux openat argument registers: dirfd, path, flags, mode.
    mov     rdx, r8
    mov     r10, r9
    syscall
    test    rax, rax
    js      .return
    mov     ebx, eax

    ; fstat(fd, stack_buffer)
    mov     eax, SYS_fstat
    mov     edi, ebx
    mov     rsi, rsp
    syscall
    test    rax, rax
    js      .close_and_return_error

    ; Linux x86-64 struct stat: st_mode is a 32-bit field at byte offset 24.
    mov     eax, dword [rsp + 24]
    and     eax, S_IFMT
    cmp     eax, S_IFREG
    jne     .close_and_invalid

    mov     eax, ebx
    add     rsp, 144
    pop     rbx
    ret

.close_and_invalid:
    mov     eax, SYS_close
    mov     edi, ebx
    syscall
    mov     rax, -EINVAL
    jmp     .return

.close_and_return_error:
    mov     r12, rax                 ; preserve negative errno across close
    mov     eax, SYS_close
    mov     edi, ebx
    syscall
    mov     rax, r12

.return:
    add     rsp, 144
    pop     rbx
    ret

flashkv_close:
    mov     eax, SYS_close
    syscall
    ret
