; Durable generation-specific Qwen3 metadata sidecar I/O.
; Uses a trusted directory fd and basename-only paths.
;
; publish_at(rdi=dirfd, rsi=temp_basename, rdx=final_basename,
;            rcx=envelope, r8=exact_bytes=224)
; Returns 0 after file fdatasync, close, renameat2(NOREPLACE), directory fsync.
; Returns -EUCLEAN after rename if directory fsync is indeterminate.
;
; load_at(rdi=dirfd, rsi=basename, rdx=dst, rcx=capacity)
; Returns 224 only after exact-size read, close, and full codec validation.
; Destination is unchanged on any failure.
;
; The caller derives immutable final basenames from session ID + generation
; and must publish the KV manifest only after this sidecar is durably published.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_open_regular_at
EXTERN flashkv_close
EXTERN flashkv_pread_full
EXTERN flashkv_pwrite_full
EXTERN flashkv_fdatasync
EXTERN flashkv_qwen3_metadata_decode
%endif
GLOBAL flashkv_qwen3_metadata_publish_at
GLOBAL flashkv_qwen3_metadata_load_at

%define SYS_renameat2 316
%define SYS_unlinkat 263
%define SYS_fsync 74
%define SYS_fstat 5
%define O_RDONLY 0
%define O_WRONLY 1
%define O_CREAT 0x40
%define O_EXCL 0x80
%define MODE_0600 384
%define RENAME_NOREPLACE 1
%define EINVAL 22
%define EIO 5
%define EBADMSG 74
%define ENOSPC 28
%define EUCLEAN 117
%define META_BYTES 224

SECTION .text

flashkv_qwen3_metadata_publish_at:
    test rdi, rdi
    js .pub_invalid
    test rsi, rsi
    jz .pub_invalid
    test rdx, rdx
    jz .pub_invalid
    test rcx, rcx
    jz .pub_invalid
    cmp r8, META_BYTES
    jne .pub_invalid

    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 272
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov qword [rsp], -1
    mov qword [rsp+8], 0

    mov rdi, r13
    call flashkv_qwen3_metadata_validate_name
    test rax, rax
    js .pub_return
    mov rdi, r14
    call flashkv_qwen3_metadata_validate_name
    test rax, rax
    js .pub_return

    ; Temporary and final names must differ.
    mov rdi, r13
    mov rsi, r14
.pub_compare_names:
    mov al, [rdi]
    cmp al, [rsi]
    jne .pub_names_differ
    test al, al
    jz .pub_invalid_stack
    inc rdi
    inc rsi
    jmp .pub_compare_names
.pub_names_differ:
    ; Validate the exact envelope before creating any file.
    mov rdi, r15
    mov rsi, rbx
    lea rdx, [rsp+32]
    call flashkv_qwen3_metadata_decode
    test rax, rax
    js .pub_return

    mov rdi, r12
    mov rsi, r13
    mov edx, O_WRONLY | O_CREAT | O_EXCL
    mov ecx, MODE_0600
    call flashkv_open_regular_at
    test rax, rax
    js .pub_return
    mov [rsp], rax

    mov rdi, rax
    mov rsi, r15
    mov rdx, rbx
    xor ecx, ecx
    call flashkv_pwrite_full
    cmp rax, rbx
    je .pub_write_ok
    test rax, rax
    js .pub_write_failed
    mov rax, -EIO
    jmp .pub_write_failed
.pub_write_ok:
    mov rdi, [rsp]
    call flashkv_fdatasync
    test rax, rax
    js .pub_write_failed

    mov rdi, [rsp]
    call flashkv_close
    test rax, rax
    js .pub_close_failed
    mov qword [rsp], -1

    mov eax, SYS_renameat2
    mov edi, r12d
    mov rsi, r13
    mov edx, r12d
    mov r10, r14
    mov r8d, RENAME_NOREPLACE
    syscall
    test rax, rax
    js .pub_rename_failed
    mov qword [rsp+8], 1

    mov eax, SYS_fsync
    mov edi, r12d
    syscall
    test rax, rax
    js .pub_indeterminate
    xor eax, eax
    jmp .pub_return

.pub_write_failed:
    mov [rsp+8], rax
    mov rdi, [rsp]
    call flashkv_close
    mov qword [rsp], -1
    mov rax, [rsp+8]
    jmp .pub_unlink_temp
.pub_close_failed:
    mov [rsp+8], rax
    mov qword [rsp], -1
    jmp .pub_unlink_temp
.pub_rename_failed:
    mov [rsp+8], rax
.pub_unlink_temp:
    mov eax, SYS_unlinkat
    mov edi, r12d
    mov rsi, r13
    xor edx, edx
    syscall
    mov rax, [rsp+8]
    jmp .pub_return
.pub_indeterminate:
    mov rax, -EUCLEAN
    jmp .pub_return
.pub_invalid_stack:
    mov rax, -EINVAL
.pub_return:
    add rsp, 272
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.pub_invalid:
    mov rax, -EINVAL
    ret

; Single-component basename validation, rejecting empty, ".", "..", and '/'.
flashkv_qwen3_metadata_validate_name:
    test rdi, rdi
    jz .name_bad
    cmp byte [rdi], 0
    je .name_bad
    cmp byte [rdi], '.'
    jne .name_scan
    cmp byte [rdi+1], 0
    je .name_bad
    cmp byte [rdi+1], '.'
    jne .name_scan
    cmp byte [rdi+2], 0
    je .name_bad
.name_scan:
    mov rax, rdi
.name_loop:
    mov dl, [rax]
    test dl, dl
    jz .name_ok
    cmp dl, '/'
    je .name_bad
    inc rax
    jmp .name_loop
.name_ok:
    xor eax, eax
    ret
.name_bad:
    mov rax, -EINVAL
    ret

flashkv_qwen3_metadata_load_at:
    test rdi, rdi
    js .load_invalid
    test rsi, rsi
    jz .load_invalid
    test rdx, rdx
    jz .load_invalid
    cmp rcx, META_BYTES
    jb .load_space

    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 384
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx

    mov rdi, r13
    call flashkv_qwen3_metadata_validate_name
    test rax, rax
    js .load_return

    mov rdi, r12
    mov rsi, r13
    mov edx, O_RDONLY
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .load_return
    mov rbx, rax

    mov eax, SYS_fstat
    mov edi, ebx
    mov rsi, rsp
    syscall
    test rax, rax
    js .load_close_error
    cmp qword [rsp+48], META_BYTES
    jne .load_bad_file

    mov rdi, rbx
    lea rsi, [rsp+160]
    mov edx, META_BYTES
    xor ecx, ecx
    call flashkv_pread_full
    cmp rax, META_BYTES
    jne .load_read_error

    mov rdi, rbx
    call flashkv_close
    test rax, rax
    js .load_return

    ; Decode into caller memory only after full read and successful close.
    lea rdi, [rsp+160]
    mov esi, META_BYTES
    mov rdx, r14
    call flashkv_qwen3_metadata_decode
    test rax, rax
    js .load_return
    mov eax, META_BYTES
    jmp .load_return

.load_read_error:
    test rax, rax
    js .load_close_error
    mov rax, -EIO
    jmp .load_close_error
.load_bad_file:
    mov rax, -EBADMSG
.load_close_error:
    mov [rsp+144], rax
    mov rdi, rbx
    call flashkv_close
    mov rax, [rsp+144]
.load_return:
    add rsp, 384
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.load_space:
    mov rax, -ENOSPC
    ret
.load_invalid:
    mov rax, -EINVAL
    ret
