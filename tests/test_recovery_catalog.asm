; No-libc tests for bounded verified-candidate cataloguing and conflict reporting.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/restart_enumeration.asm"
%include "asm/recovery_catalog.asm"

%define EEXIST 17
%define ENOSPC 28
%define ESTALE 116

SECTION .text
_start:
    lea rdi, [rel catalog_state]
    lea rsi, [rel catalog_entries]
    mov edx, 4
    call flashkv_recovery_catalog_init
    test rax, rax
    jnz .fail

    ; First generation for session A: inserted without conflict.
    lea rdi, [rel candidate_a1]
    lea rsi, [rel candidate_a1 + 58]
    call flashkv_manifest_name_parse
    test rax, rax
    jnz .fail
    lea rdi, [rel catalog_state]
    lea rsi, [rel candidate_a1]
    call flashkv_recovery_catalog_add
    test rax, rax
    jnz .fail
    cmp qword [rel catalog_state + 16], 1
    jne .fail
    cmp qword [rel catalog_state + 24], 0
    jne .fail

    ; A second generation for the same session is retained and flagged.
    lea rdi, [rel candidate_a2]
    lea rsi, [rel candidate_a2 + 58]
    call flashkv_manifest_name_parse
    test rax, rax
    jnz .fail
    lea rdi, [rel catalog_state]
    lea rsi, [rel candidate_a2]
    call flashkv_recovery_catalog_add
    cmp rax, 1
    jne .fail
    cmp qword [rel catalog_state + 16], 2
    jne .fail
    cmp qword [rel catalog_state + 24], 1
    jne .fail
    cmp dword [rel catalog_entries + 88], 1
    jne .fail
    cmp dword [rel catalog_entries + 96 + 88], 1
    jne .fail

    ; A third generation does not count the same conflicted session twice.
    lea rdi, [rel candidate_a3]
    lea rsi, [rel candidate_a3 + 58]
    call flashkv_manifest_name_parse
    test rax, rax
    jnz .fail
    lea rdi, [rel catalog_state]
    lea rsi, [rel candidate_a3]
    call flashkv_recovery_catalog_add
    cmp rax, 1
    jne .fail
    cmp qword [rel catalog_state + 16], 3
    jne .fail
    cmp qword [rel catalog_state + 24], 1
    jne .fail
    cmp dword [rel catalog_entries + 2*96 + 88], 1
    jne .fail

    ; Different session is independent and does not create a conflict.
    lea rdi, [rel candidate_b1]
    lea rsi, [rel candidate_b1 + 58]
    call flashkv_manifest_name_parse
    test rax, rax
    jnz .fail
    lea rdi, [rel catalog_state]
    lea rsi, [rel candidate_b1]
    call flashkv_recovery_catalog_add
    test rax, rax
    jnz .fail
    cmp qword [rel catalog_state + 16], 4
    jne .fail
    cmp qword [rel catalog_state + 24], 1
    jne .fail

    ; Duplicate session+generation is rejected without changing the catalog.
    lea rdi, [rel catalog_state]
    lea rsi, [rel candidate_a1]
    call flashkv_recovery_catalog_add
    cmp rax, -EEXIST
    jne .fail
    cmp qword [rel catalog_state + 16], 4
    jne .fail

    ; Full catalog rejects a fifth candidate and leaves count unchanged.
    lea rdi, [rel candidate_b2]
    lea rsi, [rel candidate_b2 + 58]
    call flashkv_manifest_name_parse
    test rax, rax
    jnz .fail
    lea rdi, [rel catalog_state]
    lea rsi, [rel candidate_b2]
    call flashkv_recovery_catalog_add
    cmp rax, -ENOSPC
    jne .fail
    cmp qword [rel catalog_state + 16], 4
    jne .fail

    ; Tampering with decoded identity must be rejected before insertion.
    mov byte [rel candidate_b2 + 58], 0xff
    lea rdi, [rel catalog_state]
    lea rsi, [rel candidate_b2]
    call flashkv_recovery_catalog_add
    cmp rax, -ESTALE
    jne .fail
    cmp qword [rel catalog_state + 16], 4
    jne .fail

    xor edi, edi
    jmp .exit
.fail:
    mov edi, 1
.exit:
    mov eax, 60
    syscall
    ud2

SECTION .rodata
candidate_a1:
    db "s-00000000000000000000000000000001-g-0000000000000001.mf1", 0
    times 58-($-candidate_a1) db 0
    times 24 db 0
candidate_a2:
    db "s-00000000000000000000000000000001-g-0000000000000002.mf1", 0
    times 58-($-candidate_a2) db 0
    times 24 db 0
candidate_a3:
    db "s-00000000000000000000000000000001-g-0000000000000003.mf1", 0
    times 58-($-candidate_a3) db 0
    times 24 db 0
candidate_b1:
    db "s-00000000000000000000000000000002-g-0000000000000001.mf1", 0
    times 58-($-candidate_b1) db 0
    times 24 db 0
candidate_b2:
    db "s-00000000000000000000000000000002-g-0000000000000002.mf1", 0
    times 58-($-candidate_b2) db 0
    times 24 db 0

SECTION .bss
align 8
catalog_state: resb 40
catalog_entries: resb 4*96
