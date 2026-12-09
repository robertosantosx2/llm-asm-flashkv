; No-libc integration test for durable session-manifest publication.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/session_manifest.asm"
%define FLASHKV_TEST_MANIFEST_HOOKS 1
%include "asm/session_manifest_io.asm"

%define SYS_openat 257
%define SYS_unlinkat 263
%define AT_FDCWD -100
%define O_RDONLY 0
%define O_DIRECTORY 0x10000
%define ENOENT 2
%define EEXIST 17
%define EINVAL 22

SECTION .text
_start:
    ; Open /tmp as the trusted directory descriptor; all names below are basenames.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs tmp_directory]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov r12, rax

    ; Build a small canonical manifest in caller-owned writable memory.
    mov eax, 9
    xor edi, edi
    mov esi, 4096
    mov edx, 3
    mov r10d, 0x22
    mov r8, -1
    xor r9d, r9d
    syscall
    test rax, rax
    js .fail_close_dir
    mov r13, rax

    mov rdi, r13
    mov esi, 4096
    lea rdx, [abs metadata]
    lea rcx, [abs entries]
    mov r8d, 1
    call flashkv_manifest_build
    cmp rax, 152
    jne .fail_cleanup

    ; Publish temp -> final: write, fdatasync, close, renameat2(NOREPLACE), fsync(dir).
    mov rdi, r12
    lea rsi, [abs temp_name]
    lea rdx, [abs final_name]
    mov rcx, r13
    mov r8d, 152
    call flashkv_manifest_publish_at
    test rax, rax
    jnz .fail_cleanup

    ; A second generation cannot overwrite the existing final name.
    mov rdi, r12
    lea rsi, [abs temp_name2]
    lea rdx, [abs final_name]
    mov rcx, r13
    mov r8d, 152
    call flashkv_manifest_publish_at
    cmp rax, -EEXIST
    jne .fail_cleanup

    ; The failed no-replace attempt must remove its temporary file.
    mov rdi, r12
    lea rsi, [abs temp_name2]
    xor edx, edx
    xor ecx, ecx
    call flashkv_open_regular_at
    cmp rax, -ENOENT
    jne .fail_cleanup

    ; Read back the published file and validate the complete manifest.
    mov rdi, r12
    lea rsi, [abs final_name]
    xor edx, edx
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_cleanup
    mov r14, rax
    mov rdi, r14
    mov rsi, r13
    mov edx, 152
    xor ecx, ecx
    call flashkv_pread_full
    cmp rax, 152
    jne .fail_close_file
    mov rdi, r13
    mov esi, 152
    call flashkv_manifest_validate
    test rax, rax
    jnz .fail_close_file

    mov rdi, r14
    call flashkv_close
    test rax, rax
    jnz .fail_cleanup

    ; Invalid traversal name must fail before creating any file.
    mov rdi, r12
    lea rsi, [abs traversal_name]
    lea rdx, [abs final_name]
    mov rcx, r13
    mov r8d, 152
    call flashkv_manifest_publish_at
    cmp rax, -EINVAL
    jne .fail_cleanup

    ; Inject directory-fsync failure after rename. The API must report
    ; indeterminate publication, and the final file must remain fully valid.
    mov qword [abs inject_dir_fsync], 1
    mov rdi, r12
    lea rsi, [abs temp_name3]
    lea rdx, [abs final_name2]
    mov rcx, r13
    mov r8d, 152
    call flashkv_manifest_publish_at
    cmp rax, -117                 ; -EUCLEAN: renamed, directory sync uncertain
    jne .fail_cleanup
    mov rdi, r12
    lea rsi, [abs final_name2]
    xor edx, edx
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_cleanup
    mov r14, rax
    mov rdi, r14
    mov rsi, r13
    mov edx, 152
    xor ecx, ecx
    call flashkv_pread_full
    cmp rax, 152
    jne .fail_close_file
    mov rdi, r13
    mov esi, 152
    call flashkv_manifest_validate
    test rax, rax
    jnz .fail_close_file
    mov rdi, r14
    call flashkv_close
    test rax, rax
    jnz .fail_cleanup

    ; Remove only the test-owned published manifest.
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs final_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_cleanup
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs final_name2]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_cleanup

    mov rdi, r12
    call flashkv_close
    test rax, rax
    jnz .fail
    xor edi, edi
    jmp .exit

; Test-only hook: fail exactly one directory fsync after atomic rename.
flashkv_manifest_test_syscall:
    cmp eax, 74
    jne .manifest_real_syscall
    cmp qword [abs inject_dir_fsync], 1
    jne .manifest_real_syscall
    mov qword [abs inject_dir_fsync], 0
    mov rax, -5
    ret
.manifest_real_syscall:
    syscall
    ret

.fail_close_file:
    mov rdi, r14
    call flashkv_close
.fail_cleanup:
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs temp_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs temp_name2]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs temp_name3]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs final_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs final_name2]
    xor edx, edx
    syscall
    mov rdi, r12
    call flashkv_close
    jmp .fail
.fail_close_dir:
    mov rdi, r12
    call flashkv_close
.fail:
    mov edi, 1
.exit:
    mov eax, 60
    syscall
    ud2

SECTION .rodata
tmp_directory: db "/tmp", 0
temp_name: db "flashkv-session-manifest-tmp-v1.tmp", 0
temp_name2: db "flashkv-session-manifest-tmp-v1b.tmp", 0
final_name: db "flashkv-session-manifest-final-v1.bin", 0
final_name2: db "flashkv-session-manifest-final-v1b.bin", 0
temp_name3: db "flashkv-session-manifest-tmp-v1c.tmp", 0
traversal_name: db "../flashkv-invalid.tmp", 0

SECTION .data
metadata:
    dq 9001
    db "FLASHKV-SESSION1"
    times 32 db 0x4c
    dd 1
    dd 1
    dq 17
align 8
inject_dir_fsync: dq 0
entries:
    dq 0
    dq 3
    dd 17
    dd 0
