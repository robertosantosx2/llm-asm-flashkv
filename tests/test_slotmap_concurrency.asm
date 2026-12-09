; Multi-process stress test for LOCK BTS slot allocation on a shared bitmap.
; Four forked workers each reserve eight slots. Exactly 32 unique bits must be set.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/slotmap.asm"

%define SYS_mmap 9
%define SYS_fork 57
%define SYS_wait4 61
%define SYS_exit 60
%define PROT_READ_WRITE 3
%define MAP_SHARED_ANON 0x21
%define WORKERS 4
%define ALLOCS_PER_WORKER 8
%define EXPECTED_ALLOCATIONS (WORKERS * ALLOCS_PER_WORKER)

SECTION .text
_start:
    ; Shared anonymous map visible to all forked workers.
    mov     eax, SYS_mmap
    xor     edi, edi
    mov     esi, 8
    mov     edx, PROT_READ_WRITE
    mov     r10d, MAP_SHARED_ANON
    mov     r8, -1
    xor     r9d, r9d
    syscall
    test    rax, rax
    js      .fail
    mov     r15, rax

    mov     rdi, r15
    mov     esi, 64
    mov     edx, 8
    call    flashkv_slotmap_init
    test    rax, rax
    jnz     .fail

    ; Keep wait status in writable stack memory.
    sub     rsp, 32
    xor     ebx, ebx
.fork_loop:
    mov     eax, SYS_fork
    syscall
    test    rax, rax
    js      .fail
    jz      .child_worker
    inc     ebx
    cmp     ebx, WORKERS
    jb      .fork_loop

    ; Parent reaps every child and checks its exit status.
    mov     r12d, WORKERS
.wait_loop:
    mov     eax, SYS_wait4
    mov     edi, -1
    lea     rsi, [rsp]
    xor     edx, edx
    xor     r10d, r10d
    syscall
    test    rax, rax
    js      .fail
    cmp     dword [rsp], 0
    jne     .fail
    dec     r12d
    jnz     .wait_loop

    ; Count set bits; 32 allocations must have produced 32 unique slots.
    mov     rax, [r15]
    xor     edx, edx
    mov     ecx, 64
.count_loop:
    test    al, 1
    jz      .count_next
    inc     rdx
.count_next:
    shr     rax, 1
    dec     ecx
    jnz     .count_loop
    cmp     rdx, EXPECTED_ALLOCATIONS
    jne     .fail

    xor     edi, edi
    jmp     .exit

.child_worker:
    mov     r12d, ALLOCS_PER_WORKER
.child_alloc_loop:
    mov     rdi, r15
    mov     esi, 64
    call    flashkv_slot_alloc
    test    rax, rax
    js      .child_fail
    dec     r12d
    jnz     .child_alloc_loop
    xor     edi, edi
    jmp     .exit
.child_fail:
    mov     edi, 1
.exit:
    mov     eax, SYS_exit
    syscall
    ud2
.fail:
    mov     edi, 1
    jmp     .exit
