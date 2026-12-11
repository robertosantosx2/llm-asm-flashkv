; Bounded, caller-owned, atomic in-memory bitmap allocator for FlashKV slots.
; The map is a sequence of 64-bit words. Initialization must complete before
; sharing the map with concurrent callers. Allocation/release use LOCK BTS/BTR.
;
; flashkv_slotmap_init(rdi=map, rsi=slot_count, rdx=map_bytes) -> 0 / -EINVAL
; flashkv_slot_alloc(rdi=map, rsi=slot_count) -> slot index / -ENOSPC
; flashkv_slot_release(rdi=map, rsi=slot_count, rdx=slot) -> 0 / negative errno
;
; The map pointer must be 8-byte aligned. The caller owns map memory and must
; serialize init against all allocations/releases.

BITS 64
DEFAULT REL
GLOBAL flashkv_slotmap_init
GLOBAL flashkv_slot_alloc
GLOBAL flashkv_slot_release

%define EINVAL 22
%define ENOSPC 28
%define EALREADY 114

SECTION .text
flashkv_slotmap_init:
    test    rdi, rdi
    jz      .init_invalid
    test    rdi, 7
    jnz     .init_invalid
    test    rsi, rsi
    jz      .init_invalid
    mov     rax, rsi
    add     rax, 63
    jc      .init_invalid
    shr     rax, 6
    shl     rax, 3                  ; required bytes = ceil(slots/64)*8
    cmp     rdx, rax
    jb      .init_invalid
    mov     rcx, rax
    shr     rcx, 3
    xor     eax, eax
    cld
    rep stosq
    xor     eax, eax
    ret
.init_invalid:
    mov     rax, -EINVAL
    ret

flashkv_slot_alloc:
    test    rdi, rdi
    jz      .alloc_invalid
    test    rdi, 7
    jnz     .alloc_invalid
    test    rsi, rsi
    jz      .alloc_invalid
    push    rbx
    push    r12
    push    r13
    mov     r12, rdi
    mov     r13, rsi
    xor     ebx, ebx
.alloc_loop:
    cmp     rbx, r13
    jae     .alloc_full
    mov     rax, rbx
    shr     rax, 6
    lea     rdx, [r12 + rax*8]
    mov     rcx, rbx
    and     ecx, 63
    lock bts qword [rdx], rcx
    jnc     .alloc_success
    inc     rbx
    jmp     .alloc_loop
.alloc_success:
    mov     rax, rbx
    jmp     .alloc_return
.alloc_full:
    mov     rax, -ENOSPC
.alloc_return:
    pop     r13
    pop     r12
    pop     rbx
    ret
.alloc_invalid:
    mov     rax, -EINVAL
    ret

flashkv_slot_release:
    test    rdi, rdi
    jz      .release_invalid
    test    rdi, 7
    jnz     .release_invalid
    test    rsi, rsi
    jz      .release_invalid
    cmp     rdx, rsi
    jae     .release_invalid
    mov     rax, rdx
    shr     rax, 6
    lea     r8, [rdi + rax*8]
    mov     rcx, rdx
    and     ecx, 63
    lock btr qword [r8], rcx
    jnc     .release_already_free
    xor     eax, eax
    ret
.release_already_free:
    mov     rax, -EALREADY
    ret
.release_invalid:
    mov     rax, -EINVAL
    ret

; Mark a persisted record slot as occupied during recovery-map reconstruction.
; flashkv_slot_mark_used(rdi=map, rsi=slot_count, rdx=slot) -> 0 / -EALREADY / -EINVAL
GLOBAL flashkv_slot_mark_used
flashkv_slot_mark_used:
    test    rdi, rdi
    jz      .mark_invalid
    test    rdi, 7
    jnz     .mark_invalid
    test    rsi, rsi
    jz      .mark_invalid
    cmp     rdx, rsi
    jae     .mark_invalid
    mov     rax, rdx
    shr     rax, 6
    lea     r8, [rdi + rax*8]
    mov     rcx, rdx
    and     ecx, 63
    lock bts qword [r8], rcx
    jc      .mark_already_used
    xor     eax, eax
    ret
.mark_already_used:
    mov     rax, -EALREADY
    ret
.mark_invalid:
    mov     rax, -EINVAL
    ret
