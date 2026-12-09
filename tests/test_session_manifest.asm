; No-libc tests for canonical FlashKV session manifest v1 encoding.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/crc32c.asm"
%include "asm/session_manifest.asm"

%define SYS_mmap 9
%define PROT_READ_WRITE 3
%define MAP_PRIVATE_ANON 0x22
%define ESTALE 116
%define EINVAL 22

SECTION .text
_start:
    ; Allocate writable manifest storage.
    mov eax, SYS_mmap
    xor edi, edi
    mov esi, 8192
    mov edx, PROT_READ_WRITE
    mov r10d, MAP_PRIVATE_ANON
    mov r8, -1
    xor r9d, r9d
    syscall
    test rax, rax
    js .fail
    mov r12, rax

    ; Build canonical manifest: 3968 + 32 bytes across two ordered blocks.
    mov rdi, r12
    mov esi, 8192
    lea rdx, [abs metadata]
    lea rcx, [abs entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne .fail

    ; Full serialized length and checksums must validate.
    mov rdi, r12
    mov esi, 176
    call flashkv_manifest_validate
    test rax, rax
    jnz .fail

    ; Exact identity, including adapter, KV element type and byte count.
    mov rdi, r12
    lea rsi, [abs metadata]
    call flashkv_manifest_matches
    test rax, rax
    jnz .fail

    ; A different generation must not match.
    mov qword [abs metadata + 0], 78
    mov rdi, r12
    lea rsi, [abs metadata]
    call flashkv_manifest_matches
    cmp rax, -ESTALE
    jne .fail
    mov qword [abs metadata + 0], 77

    ; A different total KV byte count must not match.
    mov qword [abs metadata + 64], 4001
    mov rdi, r12
    lea rsi, [abs metadata]
    call flashkv_manifest_matches
    cmp rax, -ESTALE
    jne .fail
    mov qword [abs metadata + 64], 4000

    ; Corrupt inventory bytes without updating the checksum: reject.
    xor byte [r12 + 128 + 16], 1
    mov rdi, r12
    mov esi, 176
    call flashkv_manifest_validate
    test rax, rax
    jz .fail

    ; Rebuild after restoring canonical inventory.
    mov rdi, r12
    mov esi, 8192
    lea rdx, [abs metadata]
    lea rcx, [abs entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne .fail

    ; Duplicate / descending logical IDs are rejected by the builder.
    mov rax, [abs entries]
    mov [abs entries + 24], rax
    mov rdi, r12
    mov esi, 8192
    lea rdx, [abs metadata]
    lea rcx, [abs entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, -EINVAL
    jne .fail

    ; Restore second logical ID, then reject inventory byte-sum mismatch.
    mov qword [abs entries + 24], 20
    mov qword [abs metadata + 64], 3999
    mov rdi, r12
    mov esi, 8192
    lea rdx, [abs metadata]
    lea rcx, [abs entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, -EINVAL
    jne .fail

    xor edi, edi
    jmp .exit
.fail:
    mov edi, 1
.exit:
    mov eax, 60
    syscall
    ud2

SECTION .data
align 8
metadata:
    dq 77
    db "FLASHKV-SESSION1"
    times 32 db 0x6d
    dd 3                         ; adapter contract version
    dd 1                         ; KV element type: adapter-defined enum
    dq 4000                      ; exact sum of valid inventory bytes
entries:
    dq 10                        ; logical block ID
    dq 2                         ; physical slot
    dd 3968                      ; valid bytes
    dd 0                         ; reserved
    dq 20
    dq 7
    dd 32
    dd 0
