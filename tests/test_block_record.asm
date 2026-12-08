; No-libc tests for FlashKV v1 record construction and validation.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/crc32c.asm"
%include "asm/block_record.asm"

%define EINVAL 22
%define EBADMSG 74

SECTION .text
_start:
    ; Build a committed record with non-zero generation and caller identity.
    mov     rdi, record_buffer
    mov     rsi, payload_data
    mov     edx, payload_data_end - payload_data
    mov     rcx, metadata
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail

    ; The freshly constructed record must validate.
    mov     rdi, record_buffer
    call    flashkv_record_validate
    test    rax, rax
    jnz     .fail

    ; Confirm the header's payload length and logical block ID.
    mov     rbx, record_buffer
    cmp     dword [rbx + 80], payload_data_end - payload_data
    jne     .fail
    mov     rax, [rbx + 72]
    mov     rdx, 0x1122334455667788
    cmp     rax, rdx
    jne     .fail

    ; Payload mutation must be rejected by the payload checksum.
    mov     rbx, record_buffer
    xor     byte [rbx + 128], 0x01
    mov     rdi, record_buffer
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Rebuild, then corrupt a reserved header byte; it must be rejected.
    mov     rdi, record_buffer
    mov     rsi, payload_data
    mov     edx, payload_data_end - payload_data
    mov     rcx, metadata
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail
    mov     rbx, record_buffer
    mov     byte [rbx + 92], 1
    mov     rdi, record_buffer
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Rebuild, then clear COMMITTED: an uncommitted record is never valid.
    mov     rdi, record_buffer
    mov     rsi, payload_data
    mov     edx, payload_data_end - payload_data
    mov     rcx, metadata
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail
    mov     rbx, record_buffer
    mov     dword [rbx + 12], 0
    mov     rdi, record_buffer
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Zero generation is not accepted by the builder.
    mov     rbx, metadata
    mov     qword [rbx], 0
    mov     rdi, record_buffer
    mov     rsi, payload_data
    mov     edx, payload_data_end - payload_data
    mov     rcx, metadata
    call    flashkv_record_build
    cmp     rax, -EINVAL
    jne     .fail

    ; Payload length 3969 exceeds the v1 payload area.
    mov     rbx, metadata
    mov     qword [rbx], 1
    mov     rdi, record_buffer
    mov     rsi, payload_data
    mov     edx, 3969
    mov     rcx, metadata
    call    flashkv_record_build
    cmp     rax, -EINVAL
    jne     .fail

    xor     edi, edi
    jmp     .exit
.fail:
    mov     edi, 1
.exit:
    mov     eax, 60
    syscall
    ud2

SECTION .data
metadata:
    dq 7
    db "FLASHKV-SESSION1"
    times 32 db 0x5a
    dq 0x1122334455667788
payload_data: db "record-payload-test"
payload_data_end:

SECTION .bss
align 16
record_buffer: resb 4096
