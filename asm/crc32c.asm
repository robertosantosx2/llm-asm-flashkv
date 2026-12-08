; Portable software CRC-32C (Castagnoli), no ISA or runtime dependencies.
; flashkv_crc32c(rdi=buffer, rsi=length) -> eax=CRC-32C.
; SysV AMD64 ABI. Empty input returns zero.
BITS 64
GLOBAL flashkv_crc32c

SECTION .text
flashkv_crc32c:
    mov     eax, 0xffffffff
    test    rsi, rsi
    jz      .finish
.byte_loop:
    movzx   edx, byte [rdi]
    xor     eax, edx
    mov     ecx, 8
.bit_loop:
    shr     eax, 1
    jnc     .no_poly
    xor     eax, 0x82f63b78
.no_poly:
    dec     ecx
    jnz     .bit_loop
    inc     rdi
    dec     rsi
    jnz     .byte_loop
.finish:
    not     eax
    ret
