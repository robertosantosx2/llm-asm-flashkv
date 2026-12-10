; Test-only syscall fault injection for positional I/O retry/error paths.
; This static test intentionally uses fixed-address references; the linker places
; the executable below the signed 32-bit address boundary.
; The hook is compiled only into this test; production builds issue syscalls directly.
BITS 64
DEFAULT REL
GLOBAL _start

%define FLASHKV_TEST_SYSCALL_HOOKS 1
%include "asm/file_io.asm"

%define SYS_memfd_create 319
%define SYS_close 3
%define EINTR 4
%define EIO 5
%define ENOSPC 28

SECTION .text
_start:
    mov eax, SYS_memfd_create
    lea rdi, [abs memfd_name]
    xor esi, esi
    syscall
    test rax, rax
    js .fail
    mov r12, rax

    mov qword [abs fault_syscall], 18
    mov qword [abs fault_kind], 1
    mov rdi, r12
    lea rsi, [abs source_data]
    mov edx, 8
    xor ecx, ecx
    call flashkv_pwrite_full
    cmp rax, 8
    jne .fail_close

    mov qword [abs fault_syscall], 18
    mov qword [abs fault_kind], 2
    mov rdi, r12
    lea rsi, [abs source_data]
    mov edx, 8
    mov ecx, 8
    call flashkv_pwrite_full
    cmp rax, 8
    jne .fail_close

    mov qword [abs fault_syscall], 17
    mov qword [abs fault_kind], 1
    mov rdi, r12
    lea rsi, [abs read_data]
    mov edx, 8
    xor ecx, ecx
    call flashkv_pread_full
    cmp rax, 8
    jne .fail_close
    mov rax, [abs read_data]
    cmp rax, [abs source_data]
    jne .fail_close

    mov qword [abs fault_syscall], 17
    mov qword [abs fault_kind], 2
    mov rdi, r12
    lea rsi, [abs read_data]
    mov edx, 8
    mov ecx, 8
    call flashkv_pread_full
    cmp rax, 8
    jne .fail_close
    mov rax, [abs read_data]
    cmp rax, [abs source_data]
    jne .fail_close

    mov qword [abs fault_syscall], 75
    mov qword [abs fault_kind], 3
    mov rdi, r12
    call flashkv_fdatasync
    cmp rax, -EIO
    jne .fail_close
    mov rdi, r12
    call flashkv_fdatasync
    test rax, rax
    jnz .fail_close

    ; ENOSPC from a positional write must propagate without retrying as success.
    mov qword [abs fault_syscall], 18
    mov qword [abs fault_kind], 4
    mov rdi, r12
    lea rsi, [abs source_data]
    mov edx, 8
    mov ecx, 16
    call flashkv_pwrite_full
    cmp rax, -ENOSPC
    jne .fail_close
    ; The one-shot fault is consumed; a subsequent real write must succeed.
    mov rdi, r12
    lea rsi, [abs source_data]
    mov edx, 8
    mov ecx, 16
    call flashkv_pwrite_full
    cmp rax, 8
    jne .fail_close

    ; Counted exact I/O records short positive progress before completion.
    mov qword [abs io_counters], 0
    mov qword [abs io_counters + 8], 0
    mov qword [abs fault_syscall], 18
    mov qword [abs fault_kind], 5
    mov qword [abs fault_stage], 0
    mov rdi, r12
    lea rsi, [abs source_data]
    mov edx, 8
    mov ecx, 24
    lea r8, [abs io_counters]
    call flashkv_pwrite_full_counted
    cmp rax, -ENOSPC
    jne .fail_close
    cmp qword [abs io_counters], 2
    jne .fail_close
    cmp qword [abs io_counters + 8], 1
    jne .fail_close

    ; A successful counted read records the requested bytes and no errors.
    mov qword [abs io_counters], 0
    mov qword [abs io_counters + 8], 0
    mov qword [abs fault_syscall], 17
    mov qword [abs fault_kind], 2
    mov rdi, r12
    lea rsi, [abs read_data]
    mov edx, 8
    xor ecx, ecx
    lea r8, [abs io_counters]
    call flashkv_pread_full_counted
    cmp rax, 8
    jne .fail_close
    cmp qword [abs io_counters], 8
    jne .fail_close
    cmp qword [abs io_counters + 8], 0
    jne .fail_close

    mov eax, SYS_close
    mov edi, r12d
    syscall
    test rax, rax
    js .fail
    xor edi, edi
    jmp .exit

.fail_close:
    mov eax, SYS_close
    mov edi, r12d
    syscall
.fail:
    mov edi, 1
.exit:
    mov eax, 60
    syscall
    ud2

; Syscall ABI: rax=number, args in rdi/rsi/rdx/r10/r8/r9.
; fault_kind: 1 => one EINTR; 2 => one 2-byte short transfer;
; 3 => -EIO; 4 => -ENOSPC; 5 => 2-byte progress then -ENOSPC.
flashkv_test_syscall:
    cmp rax, [abs fault_syscall]
    jne .real
    mov r11, [abs fault_kind]
    test r11, r11
    jz .real
    cmp r11, 5
    je .short_then_enospc
    mov qword [abs fault_kind], 0
    cmp r11, 1
    je .eintr
    cmp r11, 2
    je .short
    cmp r11, 4
    je .enospc
    mov rax, -EIO
    ret
.short_then_enospc:
    cmp qword [abs fault_stage], 0
    jne .enospc
    mov qword [abs fault_stage], 1
    cmp rdx, 2
    jbe .real
    mov edx, 2
    syscall
    ret
 .enospc:
    mov qword [abs fault_kind], 0
    mov rax, -ENOSPC
    ret
.eintr:
    mov rax, -EINTR
    ret
.short:
    cmp rdx, 2
    jbe .real
    mov edx, 2
.real:
    syscall
    ret

SECTION .rodata
memfd_name: db "flashkv-fault-test", 0
source_data: dq 0x1122334455667788

SECTION .bss
align 8
fault_syscall: resq 1
fault_kind: resq 1
fault_stage: resq 1
io_counters: resq 2
read_data: resq 1
