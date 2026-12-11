; Bounded request-descriptor pool for FlashKV batch scheduling.
; Each 64-byte descriptor:
;   +0 state (FREE=0, RESERVED=1, QUEUED=2, IN_FLIGHT=3,
;             COMPLETING=4, COMPLETE=5, ERROR=6)
;   +8 operation (1=read, 2=write)
;   +16 file offset, +24 buffer pointer, +32 byte length
;   +40 generation, +48 result, +56 reserved
;
; Reservation/claim/completion/recycle transitions use atomic compare-exchange.
; I/O workers perform the actual syscall and publish result through finish().
; This is a bounded descriptor pool, not an async kernel-I/O implementation.
;
; flashkv_request_pool_init(rdi=table, rsi=capacity, rdx=table_bytes)
; flashkv_request_reserve(rdi=table, rsi=capacity) -> slot / -ENOSPC
; flashkv_request_publish(rdi=descriptor, rsi=op, rdx=offset, rcx=buffer,
;                         r8=length, r9=generation) -> 0 / -EINVAL / -EAGAIN
; flashkv_request_claim(rdi=descriptor) -> 0 / -EAGAIN
; flashkv_request_finish(rdi=descriptor, rsi=generation, rdx=result)
;                         -> 0 / -ESTALE / -EAGAIN
; flashkv_request_result(rdi=descriptor, rsi=generation)
;                         -> result / -ESTALE / -EAGAIN
; flashkv_request_recycle(rdi=descriptor) -> 0 / -EAGAIN

BITS 64
DEFAULT REL
GLOBAL flashkv_request_pool_init
GLOBAL flashkv_request_reserve
GLOBAL flashkv_request_publish
GLOBAL flashkv_request_claim
GLOBAL flashkv_request_finish
GLOBAL flashkv_request_result
GLOBAL flashkv_request_recycle

%define REQ_FREE 0
%define REQ_RESERVED 1
%define REQ_QUEUED 2
%define REQ_IN_FLIGHT 3
%define REQ_COMPLETING 4
%define REQ_COMPLETE 5
%define REQ_ERROR 6
%define REQ_BYTES 64
%define EINVAL 22
%define ENOSPC 28
%define EAGAIN 11
%define ESTALE 116
%define EOVERFLOW 75

SECTION .text
flashkv_request_pool_init:
    test    rdi, rdi
    jz      .req_init_invalid
    test    rdi, 7
    jnz     .req_init_invalid
    test    rsi, rsi
    jz      .req_init_invalid
    mov     rax, rsi
    shr     rax, 58
    jnz     .req_init_invalid
    mov     rax, rsi
    shl     rax, 6
    cmp     rdx, rax
    jb      .req_init_invalid
    mov     rcx, rax
    shr     rcx, 3
    xor     eax, eax
    cld
    rep stosq
    xor     eax, eax
    ret
.req_init_invalid:
    mov     rax, -EINVAL
    ret

flashkv_request_reserve:
    test    rdi, rdi
    jz      .req_reserve_invalid
    test    rdi, 7
    jnz     .req_reserve_invalid
    test    rsi, rsi
    jz      .req_reserve_invalid
    push    rbx
    push    r12
    push    r13
    mov     r12, rdi
    mov     r13, rsi
    xor     ebx, ebx
.req_reserve_loop:
    cmp     rbx, r13
    jae     .req_reserve_full
    mov     rax, rbx
    shl     rax, 6
    lea     rdx, [r12 + rax]
    xor     eax, eax
    mov     ecx, REQ_RESERVED
    lock cmpxchg qword [rdx], rcx
    jz      .req_reserve_success
    inc     rbx
    jmp     .req_reserve_loop
.req_reserve_success:
    mov     rax, rbx
    jmp     .req_reserve_return
.req_reserve_full:
    mov     rax, -ENOSPC
.req_reserve_return:
    pop     r13
    pop     r12
    pop     rbx
    ret
.req_reserve_invalid:
    mov     rax, -EINVAL
    ret

flashkv_request_publish:
    test    rdi, rdi
    jz      .req_publish_invalid
    test    rdi, 7
    jnz     .req_publish_invalid
    cmp     rsi, 1
    jb      .req_publish_invalid
    cmp     rsi, 2
    ja      .req_publish_invalid
    test    rcx, rcx
    jz      .req_publish_invalid
    test    r8, r8
    jz      .req_publish_invalid
    test    r9, r9
    jz      .req_publish_invalid
    test    rdx, rdx
    js      .req_publish_invalid
    mov     rax, rdx
    add     rax, r8
    jc      .req_publish_overflow
    test    rax, rax
    js      .req_publish_overflow
    cmp     qword [rdi], REQ_RESERVED
    jne     .req_publish_again
    mov     [rdi + 8], rsi
    mov     [rdi + 16], rdx
    mov     [rdi + 24], rcx
    mov     [rdi + 32], r8
    mov     [rdi + 40], r9
    mov     qword [rdi + 48], 0
    mov     qword [rdi + 56], 0
    mfence
    mov     qword [rdi], REQ_QUEUED
    xor     eax, eax
    ret
.req_publish_again:
    mov     rax, -EAGAIN
    ret
.req_publish_overflow:
    mov     rax, -EOVERFLOW
    ret
.req_publish_invalid:
    mov     rax, -EINVAL
    ret

flashkv_request_claim:
    test    rdi, rdi
    jz      .req_claim_invalid
    mov     eax, REQ_QUEUED
    mov     edx, REQ_IN_FLIGHT
    lock cmpxchg qword [rdi], rdx
    jnz     .req_claim_again
    xor     eax, eax
    ret
.req_claim_again:
    mov     rax, -EAGAIN
    ret
.req_claim_invalid:
    mov     rax, -EINVAL
    ret

flashkv_request_finish:
    test    rdi, rdi
    jz      .req_finish_invalid
    cmp     qword [rdi + 40], rsi
    jne     .req_finish_stale
    mov     eax, REQ_IN_FLIGHT
    mov     ecx, REQ_COMPLETING
    lock cmpxchg qword [rdi], rcx
    jnz     .req_finish_again
    ; Recheck after owning COMPLETING: recycle/reuse may have raced the fast check.
    cmp     qword [rdi + 40], rsi
    jne     .req_finish_restore_stale
    mov     [rdi + 48], rdx
    test    rdx, rdx
    js      .req_finish_error
    mfence
    mov     qword [rdi], REQ_COMPLETE
    xor     eax, eax
    ret
.req_finish_error:
    mfence
    mov     qword [rdi], REQ_ERROR
    xor     eax, eax
    ret
.req_finish_restore_stale:
    mfence
    mov     qword [rdi], REQ_IN_FLIGHT
.req_finish_stale:
    mov     rax, -ESTALE
    ret
.req_finish_again:
    mov     rax, -EAGAIN
    ret
.req_finish_invalid:
    mov     rax, -EINVAL
    ret

flashkv_request_result:
    test    rdi, rdi
    jz      .req_result_invalid
    cmp     qword [rdi + 40], rsi
    jne     .req_result_stale
    mov     rax, [rdi]
    cmp     rax, REQ_COMPLETE
    je      .req_result_ready
    cmp     rax, REQ_ERROR
    jne     .req_result_again
.req_result_ready:
    mov     rdx, [rdi + 48]
    cmp     qword [rdi + 40], rsi
    jne     .req_result_stale
    mov     rax, rdx
    ret
.req_result_stale:
    mov     rax, -ESTALE
    ret
.req_result_again:
    mov     rax, -EAGAIN
    ret
.req_result_invalid:
    mov     rax, -EINVAL
    ret

flashkv_request_recycle:
    test    rdi, rdi
    jz      .req_recycle_invalid
    mov     rax, [rdi]
    cmp     rax, REQ_COMPLETE
    je      .req_recycle_cas
    cmp     rax, REQ_ERROR
    jne     .req_recycle_again
.req_recycle_cas:
    mov     edx, REQ_FREE
    lock cmpxchg qword [rdi], rdx
    jnz     .req_recycle_again
    xor     eax, eax
    ret
.req_recycle_again:
    mov     rax, -EAGAIN
    ret
.req_recycle_invalid:
    mov     rax, -EINVAL
    ret

; Release a reservation when request publication fails before QUEUED.
; flashkv_request_cancel_reserved(rdi=descriptor) -> 0 / -EAGAIN.
GLOBAL flashkv_request_cancel_reserved
flashkv_request_cancel_reserved:
    test    rdi, rdi
    jz      .req_cancel_invalid
    mov     eax, REQ_RESERVED
    xor     edx, edx
    lock cmpxchg qword [rdi], rdx
    jnz     .req_cancel_again
    xor     eax, eax
    ret
.req_cancel_again:
    mov     rax, -EAGAIN
    ret
.req_cancel_invalid:
    mov     rax, -EINVAL
    ret
