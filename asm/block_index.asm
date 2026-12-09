; Fixed-capacity open-addressed logical-block index for FlashKV.
; Entries are 32 bytes: state u64, logical_block_id u64, slot u64, generation u64.
; state 0 = empty, 1 = occupied. This v1 index is single-writer / externally
; synchronized; the slot bitmap separately provides atomic reservation.
;
; flashkv_index_init(rdi=table, rsi=capacity_pow2, rdx=table_bytes) -> 0 / -EINVAL
; flashkv_index_insert(rdi=table, rsi=capacity, rdx=logical_id,
;                      rcx=slot, r8=generation) -> 0 / -EEXIST / -ENOSPC
; flashkv_index_lookup(rdi=table, rsi=capacity, rdx=logical_id)
;                      -> rax=slot, rdx=generation; -ENOENT if absent.
;
; Capacity and table memory are caller-owned and fixed for the table lifetime.
; Insert/lookup must be externally serialized; no unbounded growth or allocation.

BITS 64
DEFAULT REL
GLOBAL flashkv_index_init
GLOBAL flashkv_index_insert
GLOBAL flashkv_index_lookup

%define EINVAL 22
%define ENOSPC 28
%define ENOENT 2
%define EEXIST 17
%define ENTRY_BYTES 32

SECTION .text
flashkv_index_init:
    test    rdi, rdi
    jz      .index_init_invalid
    test    rdi, 7
    jnz     .index_init_invalid
    test    rsi, rsi
    jz      .index_init_invalid
    mov     r8, rdx                  ; preserve caller-supplied table_bytes
    mov     rax, rsi
    lea     rcx, [rax - 1]
    test    rax, rcx
    jnz     .index_init_invalid
    mov     rdx, 0x07ffffffffffffff
    cmp     rax, rdx
    ja      .index_init_invalid
    shl     rax, 5
    cmp     r8, rax
    jb      .index_init_invalid
    mov     rcx, rax
    shr     rcx, 3
    xor     eax, eax
    cld
    rep stosq
    xor     eax, eax
    ret
.index_init_invalid:
    mov     rax, -EINVAL
    ret

flashkv_index_insert:
    test    rdi, rdi
    jz      .index_insert_invalid
    test    rdi, 7
    jnz     .index_insert_invalid
    test    rsi, rsi
    jz      .index_insert_invalid
    mov     r10, rcx                 ; preserve slot argument across geometry checks
    mov     rax, rsi
    lea     rcx, [rax - 1]
    test    rax, rcx
    jnz     .index_insert_invalid
    test    r8, r8
    jz      .index_insert_invalid

    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 8
    mov     r12, rdi                 ; table
    mov     r13, rsi                 ; capacity
    mov     r14, rdx                 ; logical ID
    mov     r15, r10                 ; slot
    mov     rbx, r8                  ; generation

    ; SplitMix-style 64-bit finalizer, then mask to a power-of-two capacity.
    mov     rax, r14
    mov     rdx, rax
    shr     rdx, 30
    xor     rax, rdx
    mov     rdx, 0xbf58476d1ce4e5b9
    imul    rax, rdx
    mov     rdx, rax
    shr     rdx, 27
    xor     rax, rdx
    mov     rdx, 0x94d049bb133111eb
    imul    rax, rdx
    mov     rdx, rax
    shr     rdx, 31
    xor     rax, rdx
    mov     rdx, r13
    dec     rdx
    and     rax, rdx
    mov     rbp, rax                 ; initial bucket
    mov     r10, r13                 ; bounded probe count

.index_insert_probe:
    mov     rax, rbp
    shl     rax, 5
    lea     r11, [r12 + rax]         ; entry
    cmp     qword [r11], 0
    je      .index_insert_empty
    cmp     qword [r11], 1
    jne     .index_insert_invalid_stack
    cmp     qword [r11 + 8], r14
    je      .index_insert_duplicate
    inc     rbp
    mov     rax, r13
    dec     rax
    and     rbp, rax
    dec     r10
    jnz     .index_insert_probe
    mov     rax, -ENOSPC
    jmp     .index_insert_return

.index_insert_empty:
    mov     [r11 + 8], r14
    mov     [r11 + 16], r15
    mov     [r11 + 24], rbx
    mov     qword [r11], 1           ; publish occupied after fields
    xor     eax, eax
    jmp     .index_insert_return

.index_insert_duplicate:
    mov     rax, [r11 + 16]
    cmp     rax, r15
    jne     .index_insert_conflict
    mov     rax, [r11 + 24]
    cmp     rax, rbx
    jne     .index_insert_conflict
    xor     eax, eax                 ; idempotent insert
    jmp     .index_insert_return
.index_insert_conflict:
    mov     rax, -EEXIST
    jmp     .index_insert_return
.index_insert_invalid_stack:
    mov     rax, -EINVAL
.index_insert_return:
    add     rsp, 8
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.index_insert_invalid:
    mov     rax, -EINVAL
    ret

flashkv_index_lookup:
    test    rdi, rdi
    jz      .index_lookup_invalid
    test    rdi, 7
    jnz     .index_lookup_invalid
    test    rsi, rsi
    jz      .index_lookup_invalid
    mov     rax, rsi
    lea     rcx, [rax - 1]
    test    rax, rcx
    jnz     .index_lookup_invalid

    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 8
    mov     r12, rdi
    mov     r13, rsi
    mov     r14, rdx

    mov     rax, r14
    mov     rdx, rax
    shr     rdx, 30
    xor     rax, rdx
    mov     rdx, 0xbf58476d1ce4e5b9
    imul    rax, rdx
    mov     rdx, rax
    shr     rdx, 27
    xor     rax, rdx
    mov     rdx, 0x94d049bb133111eb
    imul    rax, rdx
    mov     rdx, rax
    shr     rdx, 31
    xor     rax, rdx
    mov     rdx, r13
    dec     rdx
    and     rax, rdx
    mov     r15, rax
    mov     rbx, r13

.index_lookup_probe:
    mov     rax, r15
    shl     rax, 5
    lea     r11, [r12 + rax]
    cmp     qword [r11], 0
    je      .index_lookup_missing
    cmp     qword [r11], 1
    jne     .index_lookup_invalid_stack
    cmp     qword [r11 + 8], r14
    je      .index_lookup_found
    inc     r15
    mov     rax, r13
    dec     rax
    and     r15, rax
    dec     rbx
    jnz     .index_lookup_probe
.index_lookup_missing:
    mov     rax, -ENOENT
    jmp     .index_lookup_return
.index_lookup_found:
    mov     rax, [r11 + 16]
    mov     rdx, [r11 + 24]
    jmp     .index_lookup_return
.index_lookup_invalid_stack:
    mov     rax, -EINVAL
.index_lookup_return:
    add     rsp, 8
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
.index_lookup_invalid:
    mov     rax, -EINVAL
    ret
