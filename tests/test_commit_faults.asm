; Fault injection at each durability barrier in flashkv_record_commit.
; The test uses a memfd only; no real filesystem device or block device is touched.
BITS 64
DEFAULT REL
GLOBAL _start

%define FLASHKV_TEST_SYSCALL_HOOKS 1
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/slotmap.asm"
%include "asm/block_index.asm"
%include "asm/record_store.asm"

%define SYS_memfd_create 319
%define SYS_close 3
%define EIO 5
%define EBADMSG 74
%define ENODATA 61

SECTION .text
_start:
    mov eax, SYS_memfd_create
    lea rdi, [abs memfd_name]
    xor esi, esi
    syscall
    test rax, rax
    js test_fail
    mov r12, rax

    ; Build one valid committed record in memory.
    lea rdi, [abs record_buffer]
    lea rsi, [abs payload]
    mov edx, payload_length
    lea rcx, [abs metadata]
    call flashkv_record_build
    test rax, rax
    jnz test_fail_close

    ; Barrier 1: failure to persist the invalidated header.
    mov qword [abs fault_skip], 0
    mov rdi, r12
    lea rsi, [abs record_buffer]
    xor edx, edx
    mov ecx, 4096
    call flashkv_record_commit
    cmp rax, -EIO
    jne test_fail_close
    call check_record_is_miss
    test rax, rax
    jnz test_fail_close

    ; Barrier 2: invalid header is durable, payload sync fails.
    mov qword [abs fault_skip], 1
    mov rdi, r12
    lea rsi, [abs record_buffer]
    xor edx, edx
    mov ecx, 4096
    call flashkv_record_commit
    cmp rax, -EIO
    jne test_fail_close
    call check_record_is_miss
    test rax, rax
    jnz test_fail_close

    ; Barrier 3: payload is durable, final committed-header sync fails.
    ; The result is deliberately treated as indeterminate: recovery may see
    ; either a complete CRC-valid record or a cache miss, never a torn hit.
    mov qword [abs fault_skip], 2
    mov rdi, r12
    lea rsi, [abs record_buffer]
    xor edx, edx
    mov ecx, 4096
    call flashkv_record_commit
    cmp rax, -EIO
    jne test_fail_close
    mov rdi, r12
    lea rsi, [abs scratch_buffer]
    xor edx, edx
    mov ecx, 4096
    call flashkv_record_load
    test rax, rax
    jz .phase3_valid
    cmp rax, -EBADMSG
    jne test_fail_close
    jmp .success
.phase3_valid:
    lea rdi, [abs scratch_buffer]
    lea rsi, [abs metadata]
    call flashkv_record_matches
    test rax, rax
    jnz test_fail_close
    lea rdi, [abs scratch_buffer + 128]
    lea rsi, [abs payload]
    mov ecx, payload_length
    cld
    repe cmpsb
    jne test_fail_close

.success:
    mov eax, SYS_close
    mov edi, r12d
    syscall
    test rax, rax
    js test_fail
    xor edi, edi
    jmp test_exit

; Returns zero only when the record is rejected after phase 1 or phase 2.
check_record_is_miss:
    mov rdi, r12
    lea rsi, [abs scratch_buffer]
    xor edx, edx
    mov ecx, 4096
    call flashkv_record_load
    cmp rax, -EBADMSG
    je .miss_ok
    cmp rax, -ENODATA
    jne .miss_fail
.miss_ok:
    xor eax, eax
    ret
.miss_fail:
    mov eax, 1
    ret

; Intercept only fdatasync. Skip N matching calls, then inject -EIO once.
flashkv_test_syscall:
    cmp rax, 75
    jne .real
    mov r11, [abs fault_skip]
    test r11, r11
    jz .inject
    dec qword [abs fault_skip]
.real:
    syscall
    ret
.inject:
    mov qword [abs fault_skip], -1
    mov rax, -EIO
    ret

test_fail_close:
    mov eax, SYS_close
    mov edi, r12d
    syscall
test_fail:
    mov edi, 1
test_exit:
    mov eax, 60
    syscall
    ud2

SECTION .rodata
memfd_name: db "flashkv-commit-fault", 0
payload: db "transactional-commit-fault"
payload_length equ $ - payload
metadata:
    dq 1
    db "FLASHKV-SESSION1"
    times 32 db 0x42
    dq 7

SECTION .bss
align 4096
record_buffer: resb 4096
scratch_buffer: resb 4096
align 8
fault_skip: resq 1
