; Append-only physical extent allocator (FlashKV allocation ledger v1).
; Caller MUST hold the global writer lock for the entire transaction.
;
; flashkv_allocator_reserve_slots(rdi=data_fd, rsi=requested_count,
;   rdx=max_slots, rcx=max_file_bytes, r8=&out_first_slot, r9=&out_count)
; Returns 0 only after ftruncate + fdatasync. Outputs are written only on success.
; Existing partial tail bytes are skipped; no slot is ever reused or truncated.

BITS 64
DEFAULT REL
GLOBAL flashkv_allocator_reserve_slots

%define SYS_fstat       5
%define SYS_fdatasync   75
%define SYS_ftruncate   77
%define EINVAL          22
%define EOVERFLOW       75
%define EINTR            4
%define S_IFMT        0xf000
%define S_IFREG       0x8000

SECTION .text
flashkv_allocator_reserve_slots:
    test    rdi, rdi
    js      .invalid
    test    rsi, rsi
    jz      .invalid
    test    rdx, rdx
    jz      .invalid
    test    rcx, rcx
    jz      .invalid
    test    r8, r8
    jz      .invalid
    test    r9, r9
    jz      .invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 160                 ; Linux x86-64 struct stat (144 bytes)
    mov     r12, rdi                 ; data fd
    mov     r13, rsi                 ; requested slots
    mov     r14, rdx                 ; max slots
    mov     r15, rcx                 ; max file bytes
    test    r15, r15
    js      .invalid_stack
    mov     [rsp + 144], r8          ; output first slot
    mov     [rsp + 152], r9          ; output count

    ; fstat(data_fd, stat). st_size is signed 64-bit at offset 48.
.fstat_retry:
    mov     eax, SYS_fstat
    mov     edi, r12d
    mov     rsi, rsp
    syscall
    cmp     rax, -EINTR
    je      .fstat_retry
    test    rax, rax
    js      .return

    ; Only managed regular files may be extended by this allocator.
    mov     eax, dword [rsp + 24]
    and     eax, S_IFMT
    cmp     eax, S_IFREG
    jne     .invalid_stack

    mov     rbx, [rsp + 48]
    test    rbx, rbx
    js      .invalid_stack
    cmp     rbx, r15
    ja      .invalid_stack

    ; first = ceil(st_size / 4096); never fill a partial previous slot.
    mov     rax, rbx
    shr     rax, 12
    test    rbx, 4095
    jz      .first_ready
    inc     rax
    jz      .overflow
.first_ready:
    mov     rbx, rax                 ; first slot
    add     rax, r13                 ; exclusive end slot
    jc      .overflow
    cmp     rax, r14
    ja      .invalid_stack

    ; extent = end_slot * 4096; pre-check before shifting to prevent wrap.
    mov     rdx, 0x0007ffffffffffff ; INT64_MAX / 4096
    cmp     rax, rdx
    ja      .overflow
    shl     rax, 12
    test    rax, rax
    js      .overflow
    cmp     rax, r15
    ja      .invalid_stack

    ; Preserve extent across EINTR retries; syscall overwrites rax.
    mov     [rsp + 136], rax
    ; Extend first, then force metadata/data extent before exposing the range.
.ftruncate_retry:
    mov     rdi, r12
    mov     rsi, [rsp + 136]
    mov     eax, SYS_ftruncate
    syscall
    cmp     rax, -EINTR
    je      .ftruncate_retry
    test    rax, rax
    js      .return

.fdatasync_retry:
    mov     edi, r12d
    mov     eax, SYS_fdatasync
    syscall
    cmp     rax, -EINTR
    je      .fdatasync_retry
    test    rax, rax
    js      .return

    ; Publish outputs only after both durability operations succeeded.
    mov     rdx, [rsp + 144]
    mov     [rdx], rbx
    mov     rdx, [rsp + 152]
    mov     [rdx], r13
    xor     eax, eax
    jmp     .return
.invalid_stack:
    mov     rax, -EINVAL
    jmp     .return
.overflow:
    mov     rax, -EOVERFLOW
.return:
    add     rsp, 160
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.invalid:
    mov     rax, -EINVAL
    ret
