; Build one bounded FlashKV record directly from live physical Qwen3 K/V.
; This avoids allocating a full canonical K+V stream during capture.
;
; flashkv_qwen3_capture_build_record(rdi=config[80]) -> payload length or -errno
; Config:
;   +0 record[4096]
;   +8 physical K base
;   +16 physical V base
;   +24 layers:u64 (u32 value)
;   +32 kv_heads:u64 (u32 value)
;   +40 max_seq:u64 (u32 value)
;   +48 head_dim:u64 (u32 value)
;   +56 valid_positions/chat_pos:u64 (u32 value)
;   +64 block_index:u64 (zero-based canonical 3968-byte block)
;   +72 metadata_template[64] (generation, session_id, fingerprint, logical_id_base)
;
; Canonical order is K tensor then V tensor; within each tensor:
; [layer][kv_head][valid_position][head_dim]. Physical source order uses max_seq.
; Caller guarantees the K/V mappings are readable and inference is quiescent.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_record_build
%endif
GLOBAL flashkv_qwen3_capture_build_record

%define EINVAL 22
%define EOVERFLOW 75
%define RECORD_BYTES 4096
%define PAYLOAD_BYTES 3968
%define META_BYTES 64
%define U32_MAX 0xffffffff
%define MAX_BYTES_BEFORE_SHIFT 0x1fffffffffffffff

SECTION .text
flashkv_qwen3_capture_build_record:
    test    rdi, rdi
    jz      .invalid
    push    rbx
    push    rbp
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 4184                    ; bounded payload + metadata + checked extents

    mov     r12, rdi                     ; config
    mov     r13, [r12 + 0]               ; output record
    mov     r14, [r12 + 8]               ; physical K
    mov     r15, [r12 + 16]              ; physical V
    mov     rbx, [r12 + 72]               ; metadata template
    test    r13, r13
    jz      .invalid_stack
    test    r14, r14
    jz      .invalid_stack
    test    r15, r15
    jz      .invalid_stack
    test    rbx, rbx
    jz      .invalid_stack

    ; Copy the caller's metadata before touching the record destination.
    lea     rdi, [rsp + 3968]
    mov     rsi, rbx
    mov     ecx, META_BYTES / 8
    cld
    rep     movsq

    ; Geometry is serialized as u32 in the metadata ABI.
    mov     rax, [r12 + 24]
    test    rax, rax
    jz      .invalid_stack
    mov     rdx, U32_MAX
    cmp     rax, rdx
    ja      .invalid_stack
    mov     [rsp + 4032], rax           ; layers

    mov     rax, [r12 + 32]
    test    rax, rax
    jz      .invalid_stack
    mov     rdx, U32_MAX
    cmp     rax, rdx
    ja      .invalid_stack
    mov     [rsp + 4040], rax           ; KV heads

    mov     rax, [r12 + 40]
    test    rax, rax
    jz      .invalid_stack
    mov     rdx, U32_MAX
    cmp     rax, rdx
    ja      .invalid_stack
    mov     [rsp + 4048], rax           ; max_seq

    mov     rax, [r12 + 48]
    test    rax, rax
    jz      .invalid_stack
    mov     rdx, U32_MAX
    cmp     rax, rdx
    ja      .invalid_stack
    mov     [rsp + 4056], rax           ; head_dim

    mov     rax, [r12 + 56]
    test    rax, rax
    jz      .invalid_stack
    mov     rdx, U32_MAX
    cmp     rax, rdx
    ja      .invalid_stack
    cmp     rax, [rsp + 4048]
    ja      .invalid_stack
    mov     [rsp + 4064], rax           ; valid_positions

    ; head_count = layers * KV heads.
    mov     rax, [rsp + 4032]
    mul     qword [rsp + 4040]
    test    rdx, rdx
    jnz     .overflow
    test    rax, rax
    js      .overflow
    mov     [rsp + 4072], rax

    ; Canonical bytes per head = valid_positions * head_dim * sizeof(FP32).
    mov     rax, [rsp + 4064]
    mul     qword [rsp + 4056]
    test    rdx, rdx
    jnz     .overflow
    mov     rdx, MAX_BYTES_BEFORE_SHIFT
    cmp     rax, rdx
    ja      .overflow
    shl     rax, 2
    mov     [rsp + 4080], rax           ; valid_head_bytes

    ; Physical stride per head = max_seq * head_dim * sizeof(FP32).
    mov     rax, [rsp + 4048]
    mul     qword [rsp + 4056]
    test    rdx, rdx
    jnz     .overflow
    mov     rdx, MAX_BYTES_BEFORE_SHIFT
    cmp     rax, rdx
    ja      .overflow
    shl     rax, 2
    mov     [rsp + 4088], rax           ; physical_head_stride

    ; One canonical tensor and the complete physical extent.
    mov     rax, [rsp + 4072]
    mul     qword [rsp + 4080]
    test    rdx, rdx
    jnz     .overflow
    test    rax, rax
    js      .overflow
    mov     [rsp + 4096], rax           ; tensor_bytes
    add     rax, rax
    jc      .overflow
    test    rax, rax
    js      .overflow
    mov     [rsp + 4104], rax           ; total K+V canonical bytes

    mov     rax, [rsp + 4072]
    mul     qword [rsp + 4088]
    test    rdx, rdx
    jnz     .overflow
    test    rax, rax
    js      .overflow
    mov     [rsp + 4112], rax           ; physical_bytes per tensor

    ; Validate K/V physical ranges and the record destination before copying.
    mov     r8, r13
    add     r8, RECORD_BYTES
    jc      .overflow
    test    r8, r8
    js      .overflow                   ; record_end must remain in user address space
    mov     r9, r14
    add     r9, [rsp + 4112]
    jc      .overflow
    test    r9, r9
    js      .overflow                   ; K_end
    mov     r10, r15
    add     r10, [rsp + 4112]
    jc      .overflow
    test    r10, r10
    js      .overflow                   ; V_end

    cmp     r14, r10
    jae     .kv_ranges_disjoint
    cmp     r15, r9
    jae     .kv_ranges_disjoint
    jmp     .invalid_stack
.kv_ranges_disjoint:
    cmp     r13, r9
    jae     .record_k_disjoint
    cmp     r14, r8
    jae     .record_k_disjoint
    jmp     .invalid_stack
.record_k_disjoint:
    cmp     r13, r10
    jae     .record_v_disjoint
    cmp     r15, r8
    jae     .record_v_disjoint
    jmp     .invalid_stack
.record_v_disjoint:

    ; The metadata and config input ranges must not wrap or alias the output.
    mov     r11, rbx
    add     r11, META_BYTES
    jc      .overflow
    test    r11, r11
    js      .overflow
    cmp     r13, r11
    jae     .record_metadata_disjoint
    cmp     rbx, r8
    jae     .record_metadata_disjoint
    jmp     .invalid_stack
.record_metadata_disjoint:
    mov     r11, r12
    add     r11, 80
    jc      .overflow
    test    r11, r11
    js      .overflow
    cmp     r13, r11
    jae     .record_config_disjoint
    cmp     r12, r8
    jae     .record_config_disjoint
    jmp     .invalid_stack
.record_config_disjoint:

    ; block_offset = block_index * 3968; reject blocks beyond the canonical stream.
    mov     rax, [r12 + 64]
    mov     ecx, PAYLOAD_BYTES
    mul rcx
    test    rdx, rdx
    jnz     .overflow
    cmp     rax, [rsp + 4104]
    jae     .invalid_stack
    mov     [rsp + 4120], rax           ; block_offset

    mov     rdx, [rsp + 4104]
    sub     rdx, rax
    cmp     rdx, PAYLOAD_BYTES
    jbe     .payload_length_ready
    mov     edx, PAYLOAD_BYTES
.payload_length_ready:
    mov     [rsp + 4128], rdx           ; payload length

    ; Convert logical block index to the immutable logical ID.
    mov     rax, [rsp + 3968 + 56]
    add     rax, [r12 + 64]
    jc      .overflow
    mov     [rsp + 3968 + 56], rax

    mov     qword [rsp + 4136], 0       ; bytes copied
.copy_loop:
    mov     rax, [rsp + 4120]
    add     rax, [rsp + 4136]
    jc      .overflow
    mov     [rsp + 4144], rax           ; current canonical byte offset

    ; Select K or V and determine the remaining bytes in that tensor.
    cmp     rax, [rsp + 4096]
    jae     .copy_from_v
    mov     r10, r14
    mov     rcx, [rsp + 4096]
    sub     rcx, rax
    mov     [rsp + 4168], rcx           ; tensor bytes remaining
    jmp     .copy_map_head
.copy_from_v:
    mov     r10, r15
    sub     rax, [rsp + 4096]
    mov     rcx, [rsp + 4104]
    sub     rcx, [rsp + 4144]
    mov     [rsp + 4168], rcx           ; tensor bytes remaining

.copy_map_head:
    ; Map the canonical [head][valid_position][head_dim] offset to the
    ; physical [head][max_seq_position][head_dim] source range.
    xor     edx, edx
    div     qword [rsp + 4080]
    mov     [rsp + 4152], rax           ; head index
    mov     [rsp + 4160], rdx           ; byte offset within valid head

    mov     rax, [rsp + 4080]
    sub     rax, [rsp + 4160]           ; bytes to end of this valid head
    cmp     rax, [rsp + 4168]
    jbe     .head_limit_ready
    mov     rax, [rsp + 4168]
.head_limit_ready:
    mov     rcx, [rsp + 4128]
    sub     rcx, [rsp + 4136]           ; bytes left in this record
    cmp     rax, rcx
    jbe     .copy_count_ready
    mov     rax, rcx
.copy_count_ready:
    test    rax, rax
    jz      .invalid_stack
    mov     [rsp + 4176], rax           ; bounded copy length

    mov     rax, [rsp + 4152]
    mul qword [rsp + 4088]
    test    rdx, rdx
    jnz     .overflow
    add     rax, [rsp + 4160]
    jc      .overflow
    add     rax, r10
    jc      .overflow                   ; physical source pointer

    lea     rdi, [rsp]
    add     rdi, [rsp + 4136]
    mov     rsi, rax
    mov     r11, [rsp + 4176]
    mov     rcx, r11
    cld
    rep movsb
    add     [rsp + 4136], r11
    mov     rax, [rsp + 4136]
    cmp     rax, [rsp + 4128]
    jb      .copy_loop

    ; Build a complete checksummed record from the bounded stack payload.
    mov     rdi, r13
    lea     rsi, [rsp]
    mov     rdx, [rsp + 4128]
    lea     rcx, [rsp + 3968]
    call    flashkv_record_build
    test    rax, rax
    js      .return
    mov     rax, [rsp + 4128]
    jmp     .return

.invalid_stack:
    mov     rax, -EINVAL
    jmp     .return
.overflow:
    mov     rax, -EOVERFLOW
.return:
    add     rsp, 4184
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbp
    pop     rbx
    ret
.invalid:
    mov     rax, -EINVAL
    ret
