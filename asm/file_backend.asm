; Safe managed-file entry points for Linux x86-64.
; No libc, no external symbols, no raw block-device access.
;
; flashkv_open_regular_at(rdi=dirfd, rsi=basename, rdx=flags, rcx=mode)
;   basename must be a non-empty single path component (no slash, "." or "..").
;   Opens relative to dirfd, forcibly adding O_CLOEXEC | O_NOFOLLOW.
;   Returns fd >= 0 only for a regular file; otherwise returns negative errno.
;   If the opened object is not regular, it is closed and -EINVAL is returned.
;
; flashkv_close(rdi=fd) -> raw Linux close result (0 or negative errno).
;
; The caller supplies a trusted, already-open directory descriptor. Restricting
; the name to one component prevents parent-path traversal and parent symlinks;
; O_NOFOLLOW rejects a symlink at the final component.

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
%define EINVAL          22

SECTION .text
flashkv_open_regular_at:
    push    rbx
    sub     rsp, 160                 ; 144-byte stat + 16 bytes saved arguments
    mov     qword [rsp + 144], rdx   ; preserve flags across path validation
    mov     qword [rsp + 152], rcx   ; preserve mode

    ; Validate a single, non-empty basename before passing it to the kernel.
    test    rsi, rsi
    jz      .invalid_argument
    cmp     byte [rsi], 0
    je      .invalid_argument
    cmp     byte [rsi], '.'
    jne     .scan_name
    cmp     byte [rsi + 1], 0
    je      .invalid_argument
    cmp     byte [rsi + 1], '.'
    jne     .scan_name
    cmp     byte [rsi + 2], 0
    je      .invalid_argument
.scan_name:
    mov     rdx, rsi
.scan_loop:
    mov     al, byte [rdx]
    test    al, al
    jz      .name_valid
    cmp     al, '/'
    je      .invalid_argument
    inc     rdx
    jmp     .scan_loop

.name_valid:
    mov     r8, qword [rsp + 144]
    mov     r9, qword [rsp + 152]
    or      r8, O_CLOEXEC | O_NOFOLLOW

    ; openat(dirfd, basename, flags, mode)
.openat_retry:
    mov     eax, SYS_openat
    mov     rdx, r8
    mov     r10, r9
    %ifdef FLASHKV_TEST_FILE_BACKEND_HOOKS
    call    flashkv_file_backend_test_syscall
    %else
    syscall
    %endif
    cmp     rax, -4
    je      .openat_retry
    test    rax, rax
    js      .return
    mov     ebx, eax

    ; fstat(fd, &stat)
.fstat_retry:
    mov     eax, SYS_fstat
    mov     edi, ebx
    mov     rsi, rsp
    %ifdef FLASHKV_TEST_FILE_BACKEND_HOOKS
    call    flashkv_file_backend_test_syscall
    %else
    syscall
    %endif
    cmp     rax, -4
    je      .fstat_retry
    test    rax, rax
    js      .close_and_return_error

    ; Linux x86-64 struct stat: st_mode is at byte offset 24.
    mov     eax, dword [rsp + 24]
    and     eax, S_IFMT
    cmp     eax, S_IFREG
    jne     .close_and_invalid

    mov     eax, ebx
    add     rsp, 160
    pop     rbx
    ret

.close_and_invalid:
    mov     eax, SYS_close
    mov     edi, ebx
    syscall
    mov     rax, -EINVAL
    jmp     .return

.close_and_return_error:
    mov     qword [rsp + 136], rax   ; preserve errno across close syscall
    mov     eax, SYS_close
    mov     edi, ebx
    syscall
    mov     rax, qword [rsp + 136]
    jmp     .return

.invalid_argument:
    mov     rax, -EINVAL
.return:
    add     rsp, 160
    pop     rbx
    ret

flashkv_close:
    mov     eax, SYS_close
    syscall
    ret
