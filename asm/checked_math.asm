; Checked unsigned arithmetic primitives for FlashKV metadata and offsets.
; SysV AMD64 callable routines. No external symbols or runtime dependencies.
;
; flashkv_checked_add_u64(rdi=a, rsi=b)
;   rax = sum when edx=0; edx=1 on overflow.
;
; flashkv_checked_mul_u64(rdi=a, rsi=b)
;   rax = product when edx=0; edx=1 on overflow.
;
; flashkv_checked_align_up_u64(rdi=value, rsi=alignment)
;   rax = aligned value when edx=0; edx=1 for invalid alignment/overflow.
;   Alignment must be a non-zero power of two.

BITS 64
DEFAULT REL
GLOBAL flashkv_checked_add_u64
GLOBAL flashkv_checked_mul_u64
GLOBAL flashkv_checked_align_up_u64

SECTION .text
flashkv_checked_add_u64:
    mov     rax, rdi
    add     rax, rsi
    setc    dl
    movzx   edx, dl
    ret

flashkv_checked_mul_u64:
    mov     rax, rdi
    mul     rsi
    test    rdx, rdx
    setnz   dl
    movzx   edx, dl
    ret

flashkv_checked_align_up_u64:
    test    rsi, rsi
    jz      .invalid
    lea     rcx, [rsi - 1]
    test    rsi, rcx
    jnz     .invalid
    mov     rax, rdi
    add     rax, rcx
    jc      .invalid
    neg     rsi
    and     rax, rsi
    xor     edx, edx
    ret
.invalid:
    xor     eax, eax
    mov     edx, 1
    ret
