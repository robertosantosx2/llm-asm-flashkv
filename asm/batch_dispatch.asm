; Synchronous bounded batch dispatcher for queued FlashKV I/O descriptors.
; Workers claim each QUEUED descriptor, execute exact positional I/O, then publish
; byte count or negative errno through generation-safe completion.
; This does not provide kernel async I/O or compute/I/O overlap.
;
; flashkv_batch_execute(rdi=fd, rsi=descriptors, rdx=capacity)
; flashkv_batch_execute_counted(rdi=fd, rsi=descriptors, rdx=capacity,
;                               rcx=caller-owned metrics[8])
; metrics qwords: read_attempts, read_completed, read_bytes, read_errors,
;                 write_attempts, write_completed, write_bytes, write_errors.
; All counters saturate at UINT64_MAX. Caller initializes/owns/synchronizes block.

BITS 64
DEFAULT REL
GLOBAL flashkv_batch_execute
GLOBAL flashkv_batch_execute_counted

%define REQ_QUEUED 2
%define OP_READ 1
%define OP_WRITE 2
%define EINVAL 22
%define EAGAIN 11

%macro FLASHKV_SAT_INC 1
    mov     r10, [rsp + 16]
    test    r10, r10
    jz      %%done
    add     qword [r10 + %1], 1
    jnc     %%done
    mov     qword [r10 + %1], -1
%%done:
%endmacro

SECTION .text
flashkv_batch_execute:
    xor     r8d, r8d
    jmp     flashkv_batch_execute_worker
flashkv_batch_execute_counted:
    mov     r8, rcx
    jmp     flashkv_batch_execute_worker

flashkv_batch_execute_worker:
    test    rdi, rdi
    js      .batch_invalid
    test    rsi, rsi
    jz      .batch_invalid
    test    rsi, 7
    jnz     .batch_invalid
    test    rdx, rdx
    jz      .batch_invalid

    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 24                  ; local descriptor/generation + call alignment
    mov     r12, rdi                 ; fd
    mov     r13, rsi                 ; table
    mov     r14, rdx                 ; capacity
    mov     [rsp + 16], r8           ; optional metrics block
    xor     r15d, r15d               ; descriptor index
    xor     ebp, ebp                 ; processed count

.batch_loop:
    cmp     r15, r14
    jae     .batch_done
    mov     rax, r15
    shl     rax, 6
    lea     rbx, [r13 + rax]
    cmp     qword [rbx], REQ_QUEUED
    jne     .batch_next

    mov     rdi, rbx
    call    flashkv_request_claim
    test    rax, rax
    js      .batch_next              ; another worker claimed it or state changed

    mov     [rsp], rbx               ; descriptor
    mov     rax, [rbx + 40]
    mov     [rsp + 8], rax           ; generation

    mov     rdi, r12                 ; fd
    mov     rsi, [rbx + 24]          ; buffer
    mov     rdx, [rbx + 32]          ; length
    mov     rcx, [rbx + 16]          ; offset
    mov     rax, [rbx + 8]           ; operation
    cmp     rax, OP_READ
    je      .batch_read
    cmp     rax, OP_WRITE
    je      .batch_write
    mov     rax, -EINVAL
    jmp     .batch_finish

.batch_read:
    FLASHKV_SAT_INC 0
    mov     r10, [rsp + 16]
    test    r10, r10
    jz      .batch_read_plain
    lea     r8, [r10 + 16]            ; {read_bytes, read_errors}
    call    flashkv_pread_full_counted
    jmp     .batch_finish
.batch_read_plain:
    call    flashkv_pread_full
    jmp     .batch_finish
.batch_write:
    FLASHKV_SAT_INC 32
    mov     r10, [rsp + 16]
    test    r10, r10
    jz      .batch_write_plain
    lea     r8, [r10 + 48]             ; {write_bytes, write_errors}
    call    flashkv_pwrite_full_counted
    jmp     .batch_finish
.batch_write_plain:
    call    flashkv_pwrite_full

.batch_finish:
    mov     rdi, [rsp]
    mov     rsi, [rsp + 8]
    mov     rdx, rax
    call    flashkv_request_finish
    test    rax, rax
    jz      .batch_completed
    cmp     rax, -EAGAIN
    je      .batch_next
    cmp     rax, -116               ; stale completion: descriptor belongs to newer generation
    je      .batch_next
    jmp     .batch_return

.batch_completed:
    mov     r10, [rsp + 16]
    test    r10, r10
    jz      .batch_count
    mov     r11, [rsp]                 ; descriptor
    cmp     qword [r11 + 8], OP_READ
    je      .batch_read_completed
    cmp     qword [r11 + 8], OP_WRITE
    je      .batch_write_completed
    jmp     .batch_count
.batch_read_completed:
    FLASHKV_SAT_INC 8
    jmp     .batch_count
.batch_write_completed:
    FLASHKV_SAT_INC 40
.batch_count:
    inc     rbp
.batch_next:
    inc     r15
    jmp     .batch_loop

.batch_done:
    mov     rax, rbp
.batch_return:
    add     rsp, 24
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.batch_invalid:
    mov     rax, -EINVAL
    ret
