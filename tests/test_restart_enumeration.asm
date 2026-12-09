; No-libc tests for bounded getdents64 parsing and manifest-name identity codec.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/restart_enumeration.asm"

%define SYS_exit 60
%define EBADMSG 74
%define ENOENT 2
%define EINVAL 22

SECTION .text
_start:
    ; Parse one valid Linux dirent64 record (24 bytes, name "abc").
    lea rdi, [abs dirents]
    mov esi, 48
    xor edx, edx
    lea rcx, [abs entry_out]
    call flashkv_getdents64_next
    cmp rax, 24
    jne .fail
    lea rax, [abs dirents + 19]
    cmp [abs entry_out], rax
    jne .fail
    cmp qword [abs entry_out + 8], 3
    jne .fail
    mov rax, 0x1122334455667788
    cmp [abs entry_out + 16], rax
    jne .fail
    cmp byte [abs entry_out + 24], 8
    jne .fail
    cmp word [abs entry_out + 26], 24
    jne .fail

    ; Parse second record; then exact end-of-buffer is -ENOENT.
    lea rdi, [abs dirents]
    mov esi, 48
    mov edx, 24
    lea rcx, [abs entry_out]
    call flashkv_getdents64_next
    cmp rax, 48
    jne .fail
    lea rdi, [abs dirents]
    mov esi, 48
    mov edx, 48
    lea rcx, [abs entry_out]
    call flashkv_getdents64_next
    cmp rax, -ENOENT
    jne .fail

    ; A reclen below the Linux dirent64 minimum is malformed.
    mov word [abs bad_reclen + 16], 19
    lea rdi, [abs bad_reclen]
    mov esi, 24
    xor edx, edx
    lea rcx, [abs entry_out]
    call flashkv_getdents64_next
    cmp rax, -EBADMSG
    jne .fail

    ; Missing NUL terminator inside d_reclen must be rejected.
    mov byte [abs bad_nul + 19], 'x'
    mov byte [abs bad_nul + 20], 'y'
    mov byte [abs bad_nul + 21], 'z'
    mov byte [abs bad_nul + 22], 'w'
    mov byte [abs bad_nul + 23], 'q'
    lea rdi, [abs bad_nul]
    mov esi, 24
    xor edx, edx
    lea rcx, [abs entry_out]
    call flashkv_getdents64_next
    cmp rax, -EBADMSG
    jne .fail

    ; Parse exact canonical name; verify raw session ID and generation.
    lea rdi, [abs canonical_name]
    lea rsi, [abs identity]
    call flashkv_manifest_name_parse
    test rax, rax
    jnz .fail
    mov rax, 0x0123456789abcdef
    cmp [abs identity + 16], rax
    jne .fail
    mov rax, 0xefcdab8967452301
    cmp [abs identity], rax
    jne .fail
    mov rax, 0x1032547698badcfe
    cmp [abs identity + 8], rax
    jne .fail

    ; Uppercase hex, wrong suffix, and zero generation are all rejected.
    mov byte [abs bad_upper_name + 2], 'A'
    lea rdi, [abs bad_upper_name]
    lea rsi, [abs identity]
    call flashkv_manifest_name_parse
    cmp rax, -EINVAL
    jne .fail
    lea rdi, [abs bad_suffix_name]
    lea rsi, [abs identity]
    call flashkv_manifest_name_parse
    cmp rax, -EINVAL
    jne .fail
    lea rdi, [abs zero_generation_name]
    lea rsi, [abs identity]
    call flashkv_manifest_name_parse
    cmp rax, -EINVAL
    jne .fail

    ; Stateful iterator skips unrelated names and returns canonical candidates.
    mov qword [abs enum_state], 0       ; valid dummy dirfd; no syscall with eof=1
    lea rax, [abs enum_dirents]
    mov [abs enum_state + 8], rax
    mov qword [abs enum_state + 16], 4096
    mov qword [abs enum_state + 24], 112
    mov qword [abs enum_state + 32], 0
    mov qword [abs enum_state + 40], 1
    lea rdi, [abs enum_state]
    lea rsi, [abs enum_output]
    call flashkv_manifest_enum_next
    cmp rax, 1
    jne .fail
    lea rdi, [abs enum_output]
    lea rsi, [abs canonical_name]
    mov ecx, 58
    repe cmpsb
    jne .fail
    mov rax, 0x0123456789abcdef
    cmp [abs enum_output + 58 + 16], rax
    jne .fail
    lea rdi, [abs enum_state]
    lea rsi, [abs enum_output]
    call flashkv_manifest_enum_next
    test rax, rax
    jnz .fail

    ; Filename identity must match the validated manifest's generation/session ID.
    mov rax, 0x0123456789abcdef
    mov [abs manifest_identity_fixture + 16], rax
    mov rax, 0xefcdab8967452301
    mov [abs manifest_identity_fixture + 24], rax
    mov rax, 0x1032547698badcfe
    mov [abs manifest_identity_fixture + 32], rax
    lea rdi, [abs manifest_identity_fixture]
    lea rsi, [abs enum_output + 58]
    call flashkv_manifest_name_matches
    test rax, rax
    jnz .fail
    inc qword [abs manifest_identity_fixture + 16]
    lea rdi, [abs manifest_identity_fixture]
    lea rsi, [abs enum_output + 58]
    call flashkv_manifest_name_matches
    cmp rax, -116
    jne .fail

    ; Reserved namespace with a non-canonical name fails closed.
    lea rax, [abs malformed_dirent]
    mov [abs enum_state + 8], rax
    mov qword [abs enum_state + 24], 80
    mov qword [abs enum_state + 32], 0
    mov qword [abs enum_state + 40], 1
    lea rdi, [abs enum_state]
    lea rsi, [abs enum_output]
    call flashkv_manifest_enum_next
    cmp rax, -EBADMSG
    jne .fail

    xor edi, edi
    jmp .exit
.fail:
    mov edi, 1
.exit:
    mov eax, SYS_exit
    syscall
    ud2

SECTION .rodata
align 8
dirents:
    dq 0x1122334455667788
    dq 1
    dw 24
    db 8
    db "abc", 0
    db 0
    dq 0x8877665544332211
    dq 2
    dw 24
    db 4
    db "xyz", 0
    db 0
canonical_name: db "s-0123456789abcdeffedcba9876543210-g-0123456789abcdef.mf1", 0
bad_suffix_name: db "s-0123456789abcdeffedcba9876543210-g-0123456789abcdef.mfx", 0
zero_generation_name: db "s-0123456789abcdeffedcba9876543210-g-0000000000000000.mf1", 0

SECTION .data
align 8
bad_reclen:
    dq 1
    dq 1
    dw 19
    db 8
    db "x", 0
    times 3 db 0
bad_nul:
    dq 1
    dq 1
    dw 24
    db 8
    db "12345"
bad_upper_name: db "s-0123456789abcdeffedcba9876543210-g-0123456789abcdef.mf1", 0

SECTION .data
align 8
enum_dirents:
    dq 1
    dq 1
    dw 32
    db 8
    db "other", 0
    times 32-19-6 db 0
    dq 2
    dq 2
    dw 80
    db 8
    db "s-0123456789abcdeffedcba9876543210-g-0123456789abcdef.mf1", 0
    times 80-19-58 db 0
malformed_dirent:
    dq 3
    dq 3
    dw 80
    db 8
    db "s-x", 0
    times 80-19-4 db 0

SECTION .bss
align 8
entry_out: resb 32
identity: resb 24
enum_state: resb 48
enum_output: resb 82
manifest_identity_fixture: resb 128
