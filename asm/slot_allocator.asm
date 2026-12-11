; Durable append-only physical slot reservation.
; The data file is caller-opened and must be a managed regular file.
;
; flashkv_slot_reserve_append(rdi=data_fd, rsi=requested_count,
;   rdx=max_slots_exclusive, rcx=max_file_bytes, r8=out_first_slot,
;   r9=out_count) -> 0 or -errno.
; Caller MUST hold the global writer lock through all record writes and
; manifest publication. Out parameters are unchanged on error.
BITS 64
DEFAULT REL
GLOBAL flashkv_slot_reserve_append

%define SYS_fstat       5
%define SYS_ftruncate   77
%define SYS_fdatasync   75
%define S_IFMT          0xf000
%define S_IFREG         0x8000
%define EINVAL          22
%define EFBIG           27
%define ENOSPC          28
%define EOVERFLOW       75
%define STAT_SIZE_OFF   48
%define STAT_MODE_OFF   24
%define SLOT_SHIFT      12
%define SLOT_MASK       4095
%define MAX_SIGNED_SIZE 0x0007ffffffffffff

SECTION .text
flashkv_slot_reserve_append:
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 160                 ; x86-64 struct stat scratch
    mov     r12, rdi                ; fd
    mov     r13, rsi                ; requested count
    mov     r14, rdx                ; exclusive max slots
    mov     r15, rcx                ; max file bytes
    mov     [rsp + 144], r8         ; output first
    mov     [rsp + 152], r9         ; output count

    test    r13, r13
    jz      .invalid
    test    r14, r14
    jz      .invalid
    test    r15, r15
    jz      .invalid
    bt      r15, 63
    jc      .invalid
    test    r15, SLOT_MASK
    jnz     .invalid
    cmp     r15, 0x7ffffffffffff000
    ja      .invalid
    cmp     qword [rsp + 144], 0
    je      .invalid
    cmp     qword [rsp + 152], 0
    je      .invalid

    ; fstat(data_fd, &stat)
    mov     eax, SYS_fstat
    mov     edi, r12d
    mov     rsi, rsp
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    test    rax, rax
    js      .return
    mov     eax, dword [rsp + STAT_MODE_OFF]
    and     eax, S_IFMT
    cmp     eax, S_IFREG
    jne     .invalid
    mov     rbx, [rsp + STAT_SIZE_OFF]
    test    rbx, rbx
    js      .invalid
    cmp     rbx, r15
    ja      .too_big

    ; first_slot = ceil(st_size / 4096), skipping any partial tail.
    mov     rax, rbx
    shr     rax, SLOT_SHIFT
    test    rbx, SLOT_MASK
    jz      .aligned
    inc     rax
    jc      .overflow
.aligned:
    mov     rdx, rax                ; first_slot
    add     rax, r13               ; exclusive end slot
    jc      .overflow
    cmp     rax, r14
    ja      .no_space
    ; end_bytes must fit signed off_t and configured maximum.
    cmp     rax, MAX_SIGNED_SIZE
    ja      .overflow
    shl     rax, SLOT_SHIFT
    jc      .overflow
    cmp     rax, r15
    ja      .no_space
    cmp     rax, rbx
    jbe     .corrupt_extent

    ; Extend then fdatasync. Never write records unless both succeed.
    mov     rdi, r12
    mov     rsi, rax
    mov     eax, SYS_ftruncate
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    test    rax, rax
    js      .return
    mov     edi, r12d
    mov     eax, SYS_fdatasync
%ifdef FLASHKV_TEST_ALLOCATOR_HOOKS
    call    flashkv_allocator_test_syscall
%else
    syscall
%endif
    test    rax, rax
    js      .return

    ; Publish outputs only after the extent is durable.
    mov     rdx, [rsp + 144]
    mov     rax, rdx                ; restore pointer below
    mov     rdx, [rsp + 144]
    mov     rax, [rsp + 144]
    mov     rdx, [rsp + 152]
    ; first_slot was in RDX before syscalls; recompute from old st_size.
    mov     rcx, rbx
    shr     rcx, SLOT_SHIFT
    test    rbx, SLOT_MASK
    jz      .store_outputs
    inc     rcx
.store_outputs:
    mov     rdx, [rsp + 144]
    mov     [rdx], rcx
    mov     rdx, [rsp + 152]
    mov     [rdx], r13
    xor     eax, eax
    jmp     .return
.invalid:
    mov     rax, -EINVAL
    jmp     .return
.too_big:
    mov     rax, -EFBIG
    jmp     .return
.no_space:
    mov     rax, -ENOSPC
    jmp     .return
.overflow:
    mov     rax, -EOVERFLOW
    jmp     .return
.corrupt_extent:
    mov     rax, -117                ; -EUCLEAN
.return:
    add     rsp, 160
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
