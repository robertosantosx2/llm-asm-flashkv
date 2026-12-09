; No-libc positive/negative tests for strict adapter tensor coverage.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/crc32c.asm"
%include "asm/session_manifest.asm"
%include "asm/adapter_coverage.asm"

%define EBADMSG 74
%define ESTALE 116

%macro RUN_VALIDATOR 1
    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel expected_model]
    mov ecx, %1
    mov r8d, 1
    mov r9d, 9
    push qword 1
    lea rax, [rel entry_bitmap]
    push rax
    push qword 2
    lea rax, [rel ranges]
    push rax
    push qword 1
    lea rax, [rel tensors]
    push rax
    call flashkv_adapter_coverage_validate
    add rsp, 48
%endmacro

SECTION .text
_start:
    ; Build a canonical manifest with two blocks totaling nine bytes.
    mov qword [rel manifest_meta], 7
    lea rdi, [rel manifest_meta + 8]
    lea rsi, [rel session_id]
    mov ecx, 16
    rep movsb
    lea rdi, [rel manifest_meta + 24]
    lea rsi, [rel expected_model]
    mov ecx, 32
    rep movsb
    mov dword [rel manifest_meta + 56], 1
    mov dword [rel manifest_meta + 60], 1
    mov qword [rel manifest_meta + 64], 9

    mov qword [rel manifest_entries], 10
    mov qword [rel manifest_entries + 8], 1
    mov dword [rel manifest_entries + 16], 4
    mov qword [rel manifest_entries + 24], 20
    mov qword [rel manifest_entries + 32], 2
    mov dword [rel manifest_entries + 40], 5

    lea rdi, [rel manifest]
    mov esi, 176
    lea rdx, [rel manifest_meta]
    lea rcx, [rel manifest_entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne test_fail1
    cmp dword [rel manifest + 72], 1
    jne test_fail1
    cmp dword [rel manifest + 76], 1
    jne test_fail1

    ; Tensor 7 consists of [block 10: 4 bytes][block 20: 5 bytes].
    mov dword [rel tensors], 7
    mov dword [rel tensors + 4], 1
    mov qword [rel tensors + 8], 9

    mov dword [rel ranges], 0
    mov dword [rel ranges + 4], 7
    mov qword [rel ranges + 8], 10
    mov qword [rel ranges + 16], 0
    mov dword [rel ranges + 24], 4
    mov dword [rel ranges + 28], 1
    mov qword [rel ranges + 32], 0

    mov dword [rel ranges + 40], 1
    mov dword [rel ranges + 44], 7
    mov qword [rel ranges + 48], 20
    mov qword [rel ranges + 56], 4
    mov dword [rel ranges + 64], 5
    mov dword [rel ranges + 68], 1
    mov qword [rel ranges + 72], 0

    RUN_VALIDATOR 1
    test rax, rax
    jnz test_fail2

    ; A gap between adjacent ranges is rejected.
    mov qword [rel ranges + 56], 5
    RUN_VALIDATOR 1
    cmp eax, -EBADMSG
    jne test_fail3
    mov qword [rel ranges + 56], 4

    ; An overlap is rejected.
    mov qword [rel ranges + 56], 3
    RUN_VALIDATOR 1
    cmp eax, -EBADMSG
    jne test_fail4
    mov qword [rel ranges + 56], 4

    ; Duplicate manifest entry index is rejected by the bitmap.
    mov dword [rel ranges + 40], 0
    RUN_VALIDATOR 1
    cmp eax, -EBADMSG
    jne test_fail5
    mov dword [rel ranges + 40], 1

    ; Wrong logical block identity is stale adapter metadata.
    mov qword [rel ranges + 48], 21
    RUN_VALIDATOR 1
    cmp eax, -ESTALE
    jne test_fail6
    mov qword [rel ranges + 48], 20

    ; Wrong element type is rejected.
    mov dword [rel ranges + 68], 2
    RUN_VALIDATOR 1
    cmp eax, -ESTALE
    jne test_fail7
    mov dword [rel ranges + 68], 1

    ; A model fingerprint mismatch is rejected before range validation.
    mov byte [rel expected_model], 0
    RUN_VALIDATOR 1
    cmp eax, -ESTALE
    jne test_fail8
    mov byte [rel expected_model], 0x5a

    ; Adapter contract version mismatch is rejected through the same ABI path.
    RUN_VALIDATOR 2
    test eax, eax
    jns test_fail9

    ; Tensor extent that disagrees with total bytes is rejected.
    mov qword [rel tensors + 8], 8
    RUN_VALIDATOR 1
    test eax, eax
    jns test_fail10
    mov qword [rel tensors + 8], 9

    xor edi, edi
    jmp test_exit
test_fail1: mov edi, 1; jmp test_exit
test_fail2: mov edi, 2; jmp test_exit
test_fail3: mov edi, 3; jmp test_exit
test_fail4: mov edi, 4; jmp test_exit
test_fail5: mov edi, 5; jmp test_exit
test_fail6: mov edi, 6; jmp test_exit
test_fail7: mov edi, 7; jmp test_exit
test_fail8: mov edi, 8; jmp test_exit
 test_fail9:
    mov ebx, eax
    shr eax, 4
    and eax, 15
    lea rsi, [rel hex_digits]
    mov al, [rsi + rax]
    mov [rel failure_code], al
    mov eax, ebx
    and eax, 15
    mov al, [rsi + rax]
    mov [rel failure_code + 1], al
    mov eax, 1
    mov edi, 1
    lea rsi, [rel failure_code]
    mov edx, 2
    syscall
    mov edi, 9
    jmp test_exit_now
test_fail10: neg eax; and eax, 15; mov edi, eax; jmp test_exit
test_unused_fail:
    nop
test_exit:
    test edi, edi
    jz test_exit_now
    mov ebx, edi
    mov eax, edi
    add al, 0x30
    mov byte [rel failure_code], al
    mov eax, 1
    mov edi, 1
    lea rsi, [rel failure_code]
    mov edx, 1
    syscall
    mov edi, ebx
test_exit_now:
    mov eax, 60
    syscall
    ud2

SECTION .rodata
session_id: db "FLASHKV-SESSION1"

SECTION .data
expected_model: times 32 db 0x5a
failure_code: times 2 db 0
hex_digits: db '0123456789ABCDEF'

SECTION .bss
align 8
manifest: resb 176
manifest_meta: resb 72
manifest_entries: resb 48
tensors: resb 16
ranges: resb 80
entry_bitmap: resb 1
