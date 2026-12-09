; Read-only restart-recovery parser and dirent validation tests.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/session_manifest.asm"
%include "asm/block_record.asm"
%include "asm/slotmap.asm"
%include "asm/block_index.asm"
%include "asm/record_store.asm"
%include "asm/restart_recovery.asm"

%define SYS_exit 60
%define EINVAL 22
%define EBADMSG 74

SECTION .text
_start:
    mov r15d, 1
    ; Canonical filename: generation 42, session bytes 00..ff pattern.
    lea rdi, [abs canonical_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    test rax, rax
    jnz .fail
    cmp qword [abs identity], 42
    jne .fail
    lea rsi, [abs expected_session]
    lea rdi, [abs identity + 8]
    mov ecx, 16
    cld
    repe cmpsb
    jne .fail

    mov r15d, 2
    ; Uppercase hex is not canonical.
    lea rdi, [abs uppercase_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail

    mov r15d, 3
    ; Zero generation is forbidden.
    lea rdi, [abs zero_generation_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail

    mov r15d, 4
    ; Wrong length and wrong suffix are rejected.
    lea rdi, [abs canonical_name]
    mov esi, 56
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail
    lea rdi, [abs bad_suffix_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail

    mov r15d, 5
    ; A valid linux_dirent64 record has reclen=24 and a bounded NUL name.
    lea rdi, [abs valid_dirent]
    mov esi, 24
    call flashkv_recovery_next_dirent
    cmp rax, 24
    jne .fail
    lea rsi, [abs expected_dirent_name]
    cmp rdx, rsi
    jne .fail
    cmp rcx, 3
    jne .fail

    mov r15d, 6
    ; Reject too-short record, reclen beyond returned bytes and missing NUL.
    lea rdi, [abs valid_dirent]
    mov esi, 19
    call flashkv_recovery_next_dirent
    cmp rax, -EBADMSG
    jne .fail
    lea rdi, [abs oversized_dirent]
    mov esi, 24
    call flashkv_recovery_next_dirent
    cmp rax, -EBADMSG
    jne .fail
    lea rdi, [abs unterminated_dirent]
    mov esi, 24
    call flashkv_recovery_next_dirent
    cmp rax, -EBADMSG
    jne .fail

    mov r15d, 7
    ; Invalid getdents arguments fail before entering the kernel.
    mov rdi, -1
    lea rsi, [abs valid_dirent]
    mov edx, 24
    call flashkv_recovery_getdents
    cmp rax, -EINVAL
    jne .fail

    xor edi, edi
    jmp .exit
.fail:
    mov edi, r15d
.exit:
    mov eax, SYS_exit
    syscall
    ud2

SECTION .rodata
canonical_name:
    db "s-00112233445566778899aabbccddeeff-g-000000000000002a.mf1"
uppercase_name:
    db "s-00112233445566778899AABBCCDDEEFF-g-000000000000002a.mf1"
zero_generation_name:
    db "s-00112233445566778899aabbccddeeff-g-0000000000000000.mf1"
bad_suffix_name:
    db "s-00112233445566778899aabbccddeeff-g-000000000000002a.mfx"
expected_session:
    db 0x00,0x11,0x22,0x33,0x44,0x55,0x66,0x77
    db 0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff
expected_dirent_name: db "abc",0

SECTION .data
align 8
identity: times 24 db 0
valid_dirent:
    dq 1
    dq 0
    dw 24
    db 8
    db "abc",0
    times 1 db 0
oversized_dirent:
    dq 1
    dq 0
    dw 25
    db 8
    db "abc",0
    times 1 db 0
unterminated_dirent:
    dq 1
    dq 0
    dw 24
    db 8
    db "abcd",0x7f
