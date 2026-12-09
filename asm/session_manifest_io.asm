; Durable publication for a validated session manifest.
; Uses only a trusted directory fd, managed regular files and Linux x86-64 syscalls.
;
; flashkv_manifest_publish_at(rdi=dirfd, rsi=temp_basename, rdx=final_basename,
;                             rcx=validated_manifest, r8=serialized_bytes)
; Returns 0 only after file fdatasync, no-replace renameat2, and directory fsync.
; Returns negative errno before rename. Returns -EUCLEAN after rename if directory
; fsync fails: publication is indeterminate and source KV must remain resident.
;
; The caller must use generation-specific final names and must not release source
; KV on any non-zero return. A successful return is the only PARKED transition.

BITS 64
DEFAULT REL
GLOBAL flashkv_manifest_publish_at
GLOBAL flashkv_manifest_load_at
GLOBAL flashkv_manifest_load_named_at
GLOBAL flashkv_validate_basename

%define SYS_renameat2 316
%define SYS_unlinkat  263
%define SYS_fsync      74
%define SYS_fstat       5
%define AT_FDCWD      -100
%define O_WRONLY      1
%define O_NONBLOCK    0x800
%define O_CREAT       0x40
%define O_EXCL        0x80
%define MODE_0600     384
%define RENAME_NOREPLACE 1
%define EUCLEAN       117
%define EINVAL        22
%define EIO           5
%define EBADMSG       74
%define E2BIG          7
%define ENODATA       61
%define MANIFEST_MAX_BYTES 0x01000000

SECTION .text
flashkv_validate_basename:
    test    rdi, rdi
    jz      .name_invalid
    cmp     byte [rdi], 0
    je      .name_invalid
    cmp     byte [rdi], '.'
    jne     .name_scan
    cmp     byte [rdi + 1], 0
    je      .name_invalid
    cmp     byte [rdi + 1], '.'
    jne     .name_scan
    cmp     byte [rdi + 2], 0
    je      .name_invalid
.name_scan:
    mov     rax, rdi
.name_loop:
    mov     dl, [rax]
    test    dl, dl
    jz      .name_valid
    cmp     dl, '/'
    je      .name_invalid
    inc     rax
    jmp     .name_loop
.name_valid:
    xor     eax, eax
    ret
.name_invalid:
    mov     rax, -EINVAL
    ret


; flashkv_manifest_load_at(rdi=dirfd, rsi=basename, rdx=buffer, rcx=capacity)
; Returns exact serialized byte length or negative errno. Rejects non-regular
; files, negative/oversized/truncated files, trailing bytes and invalid manifests.
GLOBAL flashkv_manifest_load_at
flashkv_manifest_load_at:
    test    rdi, rdi
    js      .load_invalid
    test    rsi, rsi
    jz      .load_invalid
    test    rdx, rdx
    jz      .load_invalid
    cmp     rcx, 152
    jb      .load_invalid
    cmp     rcx, MANIFEST_MAX_BYTES
    ja      .load_invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 160
    mov     r12, rdi                ; trusted directory fd
    mov     r13, rsi                ; manifest basename
    mov     r14, rdx                ; caller-owned buffer
    mov     r15, rcx                ; capacity

    mov     rdi, r13
    call    flashkv_validate_basename
    test    rax, rax
    js      .load_return

    mov     rdi, r12
    mov     rsi, r13
    mov     edx, O_NONBLOCK         ; prevent FIFO open from blocking before fstat
    xor     ecx, ecx
    call    flashkv_open_regular_at
    test    rax, rax
    js      .load_return
    mov     rbx, rax

    ; fstat: Linux x86-64 st_size is a signed 64-bit value at offset 48.
    mov     eax, SYS_fstat
    mov     edi, ebx
    mov     rsi, rsp
    syscall
    test    rax, rax
    js      .load_close_error

    mov     rax, [rsp + 48]
    test    rax, rax
    js      .load_bad_file
    cmp     rax, 152
    jb      .load_bad_file
    cmp     rax, MANIFEST_MAX_BYTES
    ja      .load_too_big
    cmp     rax, r15
    ja      .load_too_big
    mov     r15, rax                ; exact on-disk length

    mov     rdi, rbx
    mov     rsi, r14
    mov     rdx, r15
    xor     ecx, ecx
    call    flashkv_pread_full
    cmp     rax, r15
    jne     .load_read_error

    mov     rdi, rbx
    call    flashkv_close
    test    rax, rax
    js      .load_return
    mov     rdi, r14
    mov     rsi, r15
    call    flashkv_manifest_validate
    test    rax, rax
    js      .load_return
    mov     rax, r15
    jmp     .load_return

.load_read_error:
    mov     [rsp + 152], rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, [rsp + 152]
    jmp     .load_return
.load_close_error:
    mov     [rsp + 152], rax
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, [rsp + 152]
    jmp     .load_return
.load_bad_file:
    mov     qword [rsp + 152], -EBADMSG
    jmp     .load_close_error_saved
.load_too_big:
    mov     qword [rsp + 152], -E2BIG
.load_close_error_saved:
    mov     rdi, rbx
    call    flashkv_close
    mov     rax, [rsp + 152]
.load_return:
    add     rsp, 160
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.load_invalid:
    mov     rax, -EINVAL
    ret


; flashkv_manifest_load_named_at(rdi=dirfd, rsi=canonical_basename,
;                                rdx=buffer, rcx=capacity, r8=identity[24])
; Loads and validates the manifest, then requires filename identity to match.
; Returns exact serialized length or negative errno.
flashkv_manifest_load_named_at:
    test    r8, r8
    jz      .named_invalid
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 16
    mov     r12, rdi
    mov     r13, rsi
    mov     r14, rdx
    mov     r15, rcx
    mov     rbx, r8

    mov     rdi, r13
    mov     rsi, rbx
    call    flashkv_manifest_name_parse
    test    rax, rax
    js      .named_return

    mov     rdi, r12
    mov     rsi, r13
    mov     rdx, r14
    mov     rcx, r15
    call    flashkv_manifest_load_at
    test    rax, rax
    js      .named_return
    mov     [rsp], rax

    mov     rdi, r14
    mov     rsi, rbx
    call    flashkv_manifest_name_matches
    test    rax, rax
    js      .named_return
    mov     rax, [rsp]
.named_return:
    add     rsp, 16
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.named_invalid:
    mov     rax, -EINVAL
    ret

flashkv_manifest_publish_at:
    test    rdi, rdi
    js      .publish_invalid
    test    rsi, rsi
    jz      .publish_invalid
    test    rdx, rdx
    jz      .publish_invalid
    test    rcx, rcx
    jz      .publish_invalid
    test    r8, r8
    jz      .publish_invalid
    cmp     r8, MANIFEST_MAX_BYTES
    ja      .publish_invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 16
    mov     r12, rdi                ; trusted directory fd
    mov     r13, rsi                ; temporary basename
    mov     r14, rdx                ; final basename
    mov     r15, rcx                ; serialized manifest
    mov     rbx, r8                 ; exact length
    mov     qword [rsp], -1         ; fd not opened yet
    mov     qword [rsp + 8], 0      ; renamed flag

    mov     rdi, r13
    call    flashkv_validate_basename
    test    rax, rax
    js      .publish_return
    mov     rdi, r14
    call    flashkv_validate_basename
    test    rax, rax
    js      .publish_return

    ; Reject identical temporary and final names.
    mov     rdi, r13
    mov     rsi, r14
.compare_names:
    mov     al, [rdi]
    cmp     al, [rsi]
    jne     .names_differ
    test    al, al
    jz      .publish_invalid_stack
    inc     rdi
    inc     rsi
    jmp     .compare_names
.names_differ:
    mov     rdi, r15
    mov     rsi, rbx
    call    flashkv_manifest_validate
    test    rax, rax
    js      .publish_return

    ; Exclusive, no-follow creation relative to the trusted directory fd.
    mov     rdi, r12
    mov     rsi, r13
    mov     edx, O_WRONLY | O_CREAT | O_EXCL
    mov     ecx, MODE_0600
    call    flashkv_open_regular_at
    test    rax, rax
    js      .publish_return
    mov     [rsp], rax

    ; Exact write, then persist file contents and metadata.
    mov     rdi, rax
    mov     rsi, r15
    mov     rdx, rbx
    xor     ecx, ecx
    call    flashkv_pwrite_full
    cmp     rax, rbx
    je      .write_complete
    test    rax, rax
    js      .write_failed
    mov     rax, -EIO
    jmp     .write_failed
.write_complete:
    mov     rdi, [rsp]
    call    flashkv_fdatasync
    test    rax, rax
    js      .write_failed

    ; Close before publication; any close error aborts the transaction.
    mov     rdi, [rsp]
    call    flashkv_close
    test    rax, rax
    js      .close_failed
    mov     qword [rsp], -1

    ; Atomic no-replace publication. Existing generation files are immutable.
    mov     eax, SYS_renameat2
    mov     edi, r12d
    mov     rsi, r13
    mov     edx, r12d
    mov     r10, r14
    mov     r8d, RENAME_NOREPLACE
    %ifdef FLASHKV_TEST_MANIFEST_HOOKS
    call    flashkv_manifest_test_syscall
    %else
    syscall
    %endif
    test    rax, rax
    js      .rename_failed
    mov     qword [rsp + 8], 1

    ; Persist the directory entry. Failure after rename is indeterminate.
    mov     eax, SYS_fsync
    mov     edi, r12d
    %ifdef FLASHKV_TEST_MANIFEST_HOOKS
    call    flashkv_manifest_test_syscall
    %else
    syscall
    %endif
    test    rax, rax
    js      .directory_sync_indeterminate
    xor     eax, eax
    jmp     .publish_return

.write_failed:
    mov     [rsp + 8], rax          ; preserve original error
    mov     rdi, [rsp]
    call    flashkv_close
    mov     qword [rsp], -1
    mov     rax, [rsp + 8]
    jmp     .unlink_temp
.close_failed:
    mov     [rsp + 8], rax
    mov     qword [rsp], -1
    mov     rax, [rsp + 8]
.unlink_temp:
    ; Cleanup is restricted to the exact temporary basename supplied above.
    mov     eax, SYS_unlinkat
    mov     edi, r12d
    mov     rsi, r13
    xor     edx, edx
    syscall
    mov     rax, [rsp + 8]
    jmp     .publish_return

.rename_failed:
    mov     [rsp + 8], rax
    jmp     .unlink_temp

.directory_sync_indeterminate:
    mov     rax, -EUCLEAN
    jmp     .publish_return

.publish_invalid_stack:
    mov     rax, -EINVAL
.publish_return:
    add     rsp, 16
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.publish_invalid:
    mov     rax, -EINVAL
    ret
