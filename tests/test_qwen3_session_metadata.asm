; No-libc tests for the Qwen3 session metadata v1 codec.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/crc32c.asm"
%include "asm/qwen3_session_metadata.asm"
%define SYS_exit 60
%define EINVAL 22
%define ENOSPC 28
%define EBADMSG 74
%define ESTALE 116

SECTION .text
_start:
    mov r15d, 1
    ; Encode a canonical field block; source CRC is deliberately zero/ignored.
    lea rdi, [rel fields]
    lea rsi, [rel encoded]
    mov edx, 224
    lea rcx, [rel out_bytes]
    call flashkv_qwen3_metadata_encode
    test rax, rax
    jnz .fail
    cmp qword [rel out_bytes], 224
    jne .fail
    cmp dword [rel encoded+20], 0x3886f98c
    jne .fail

    mov r15d, 2
    ; Decode verifies CRC and preserves every serialized byte.
    lea rdi, [rel encoded]
    mov esi, 224
    lea rdx, [rel decoded]
    call flashkv_qwen3_metadata_decode
    test rax, rax
    jnz .fail
    lea rsi, [rel encoded]
    lea rdi, [rel decoded]
    mov ecx, 224
    cld
    repe cmpsb
    jne .fail

    mov r15d, 3
    ; Session/generation/fingerprint identity matches the expected descriptor.
    lea rdi, [rel decoded]
    lea rsi, [rel fields]
    call flashkv_qwen3_metadata_matches
    test rax, rax
    jnz .fail

    mov r15d, 4
    ; Different generation must fail stale.
    mov qword [rel expected+40], 8
    lea rdi, [rel decoded]
    lea rsi, [rel expected]
    call flashkv_qwen3_metadata_matches
    cmp rax, -ESTALE
    jne .fail

    mov r15d, 5
    ; Corrupt payload without updating CRC; decode must reject and not touch dst.
    xor byte [rel encoded+80], 1
    lea rdi, [rel decoded]
    mov ecx, 224
    mov al, 0xa5
    cld
    rep stosb
    lea rdi, [rel encoded]
    mov esi, 224
    lea rdx, [rel decoded]
    call flashkv_qwen3_metadata_decode
    cmp rax, -EBADMSG
    jne .fail
    lea rdi, [rel decoded]
    mov ecx, 224
.sentinel:
    cmp byte [rdi], 0xa5
    jne .fail
    inc rdi
    loop .sentinel

    mov r15d, 6
    ; Insufficient capacity leaves output-length sentinel unchanged.
    mov rax, 0x1122334455667788
    mov [rel out_bytes], rax
    lea rdi, [rel fields]
    lea rsi, [rel encoded]
    mov edx, 223
    lea rcx, [rel out_bytes]
    call flashkv_qwen3_metadata_encode
    cmp rax, -ENOSPC
    jne .fail
    mov rax, 0x1122334455667788
    cmp [rel out_bytes], rax
    jne .fail

    mov r15d, 7
    ; Invalid chat position is rejected before output publication.
    mov dword [rel fields+176], 4097
    lea rdi, [rel fields]
    lea rsi, [rel encoded]
    mov edx, 224
    lea rcx, [rel out_bytes]
    call flashkv_qwen3_metadata_encode
    test rax, rax
    jz .fail
    mov rax, 0x1122334455667788
    cmp [rel out_bytes], rax
    jne .fail

    xor edi, edi
    jmp .exit
.fail:
    mov edi, r15d
.exit:
    mov eax, SYS_exit
    syscall
    ud2

SECTION .data
align 16
fields:
    dq 0x314d533351564b46
    dw 1, 0, 224, 224
    dd 0, 0
    times 16 db 0x11
    dq 7
    times 32 db 0x22
    times 32 db 0x33
    times 32 db 0x44
    dd 1, 1, 1, 1
    dd 36, 8, 128, 4096
    dd 128, 256, 1
    dd 0, 0x3f800000
    dd 0, 1
    dq 0x123456789abcdef
    times 12 db 0
expected:
    times 24 db 0
    times 16 db 0x11
    dq 8
    times 32 db 0x22
out_bytes: dq 0xfeedface
SECTION .bss
align 16
encoded: resb 224
decoded: resb 224
