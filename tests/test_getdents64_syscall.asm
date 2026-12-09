; Live Linux getdents64 syscall smoke test plus bounded parser validation.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/restart_enumeration.asm"

%define SYS_openat 257
%define SYS_close 3
%define SYS_exit 60
%define AT_FDCWD -100
%define O_RDONLY 0
%define O_DIRECTORY 0x10000
%define EINVAL 22
%define ENOENT 2

SECTION .text
_start:
    ; Invalid arguments are rejected before issuing a syscall.
    mov edi, -1
    lea rsi, [abs dir_buffer]
    mov edx, 4096
    call flashkv_getdents64_read
    cmp rax, -EINVAL
    jne .fail
    mov edi, 3
    xor esi, esi
    mov edx, 4096
    call flashkv_getdents64_read
    cmp rax, -EINVAL
    jne .fail
    mov edi, 3
    lea rsi, [abs dir_buffer]
    mov edx, 19
    call flashkv_getdents64_read
    cmp rax, -EINVAL
    jne .fail

    ; Open a trusted directory and issue the actual getdents64 syscall.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs tmp_directory]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov r12, rax

    mov rdi, r12
    lea rsi, [abs dir_buffer]
    mov edx, 4096
    call flashkv_getdents64_read
    test rax, rax
    jle .fail_close
    mov r13, rax
    xor r14d, r14d
    xor r15d, r15d

.parse_loop:
    mov rdi, r12                 ; parser buffer base
    mov rsi, r13                 ; returned byte count
    mov rdx, r14                 ; current cursor
    lea rcx, [abs entry_out]
    call flashkv_getdents64_next
    cmp rax, -ENOENT
    je .parsed_all
    test rax, rax
    js .fail_close
    mov r14, rax
    inc r15d
    jmp .parse_loop

.parsed_all:
    test r15d, r15d
    jz .fail_close
    mov rdi, r12
    mov eax, SYS_close
    syscall
    test rax, rax
    js .fail
    xor edi, edi
    jmp .exit

.fail_close:
    mov edi, r12d
    mov eax, SYS_close
    syscall
.fail:
    mov edi, 1
.exit:
    mov eax, SYS_exit
    syscall
    ud2

SECTION .rodata
tmp_directory: db "/tmp", 0

SECTION .bss
align 16
dir_buffer: resb 4096
align 8
entry_out: resb 32
