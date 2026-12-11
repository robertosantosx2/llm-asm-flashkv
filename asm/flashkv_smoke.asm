; ASM-FlashKV bootstrap smoke test.
; This file intentionally has no libc, external symbols, or runtime dependencies.
; It is not the KV engine; it only verifies the NASM + ld build contract.

BITS 64
DEFAULT REL
GLOBAL _start

SECTION .text
_start:
    xor     edi, edi            ; exit status = 0
    mov     eax, 60             ; __NR_exit (Linux x86-64)
    syscall
    ud2                         ; unreachable if the syscall succeeds
