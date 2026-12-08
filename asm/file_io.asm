; Thin Linux x86-64 positional-I/O and durability syscall wrappers.
; All functions return the raw kernel result: byte count / zero / negative errno.
; The caller owns retry policy, short-I/O handling, bounds, and buffer lifetime.
;
; flashkv_pread64(rdi=fd, rsi=buffer, rdx=count, rcx=offset)
; flashkv_pwrite64(rdi=fd, rsi=buffer, rdx=count, rcx=offset)
; flashkv_fdatasync(rdi=fd)
; flashkv_ftruncate(rdi=fd, rsi=length)

BITS 64
GLOBAL flashkv_pread64
GLOBAL flashkv_pwrite64
GLOBAL flashkv_fdatasync
GLOBAL flashkv_ftruncate

%define SYS_pread64    17
%define SYS_pwrite64   18
%define SYS_fdatasync  75
%define SYS_ftruncate  77

SECTION .text
flashkv_pread64:
    mov     r10, rcx
    mov     eax, SYS_pread64
    syscall
    ret

flashkv_pwrite64:
    mov     r10, rcx
    mov     eax, SYS_pwrite64
    syscall
    ret

flashkv_fdatasync:
    mov     eax, SYS_fdatasync
    syscall
    ret

flashkv_ftruncate:
    mov     eax, SYS_ftruncate
    syscall
    ret
