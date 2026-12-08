; Standalone no-libc test harness for checked arithmetic.
BITS 64
DEFAULT REL
GLOBAL _start
EXTERN flashkv_checked_add_u64
EXTERN flashkv_checked_mul_u64
EXTERN flashkv_checked_align_up_u64

SECTION .text
_start:
    ; 10 + 20 = 30
    mov     edi, 10
    mov     esi, 20
    call    flashkv_checked_add_u64
    cmp     eax, 30
    jne     .fail
    test    edx, edx
    jnz     .fail

    ; UINT64_MAX + 1 must report overflow.
    mov     rdi, -1
    mov     esi, 1
    call    flashkv_checked_add_u64
    test    edx, edx
    jz      .fail

    ; 7 * 9 = 63
    mov     edi, 7
    mov     esi, 9
    call    flashkv_checked_mul_u64
    cmp     eax, 63
    jne     .fail
    test    edx, edx
    jnz     .fail

    ; UINT64_MAX * 2 must report overflow.
    mov     rdi, -1
    mov     esi, 2
    call    flashkv_checked_mul_u64
    test    edx, edx
    jz      .fail

    ; align_up(4097, 4096) = 8192
    mov     edi, 4097
    mov     esi, 4096
    call    flashkv_checked_align_up_u64
    cmp     eax, 8192
    jne     .fail
    test    edx, edx
    jnz     .fail

    ; Non-power-of-two alignment is invalid.
    mov     edi, 100
    mov     esi, 3
    call    flashkv_checked_align_up_u64
    test    edx, edx
    jz      .fail

    ; Alignment overflow must be rejected.
    mov     rdi, -8
    mov     esi, 16
    call    flashkv_checked_align_up_u64
    test    edx, edx
    jz      .fail

    xor     edi, edi
    jmp     .exit
.fail:
    mov     edi, 1
.exit:
    mov     eax, 60
    syscall
    ud2
