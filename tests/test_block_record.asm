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
    lea     rdi, [rel record_buffer]
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    lea     rcx, [rel metadata]
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail

    ; The freshly constructed record must validate.
    lea     rdi, [rel record_buffer]
    call    flashkv_record_validate
    test    rax, rax
    jnz     .fail

    ; Confirm the header's payload length and logical block ID.
    cmp     dword [rel record_buffer + 80], payload_data_end - payload_data
    jne     .fail
    mov     rax, [rel record_buffer + 72]
    cmp     rax, 0x1122334455667788
    jne     .fail

    ; Payload mutation must be rejected by the payload checksum.
    xor     byte [rel record_buffer + 128], 0x01
    lea     rdi, [rel record_buffer]
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Rebuild, then corrupt a reserved header byte; it must be rejected.
    lea     rdi, [rel record_buffer]
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    lea     rcx, [rel metadata]
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail
    mov     byte [rel record_buffer + 92], 1
    lea     rdi, [rel record_buffer]
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Rebuild, then clear COMMITTED: an uncommitted record is never valid.
    lea     rdi, [rel record_buffer]
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    lea     rcx, [rel metadata]
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail
    mov     dword [rel record_buffer + 12], 0
    lea     rdi, [rel record_buffer]
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Zero generation is not accepted by the builder.
    mov     qword [rel metadata], 0
    lea     rdi, [rel record_buffer]
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    lea     rcx, [rel metadata]
    call    flashkv_record_build
    cmp     rax, -EINVAL
    jne     .fail

    ; Payload length 3969 exceeds the v1 payload area.
    mov     qword [rel metadata], 1
    lea     rdi, [rel record_buffer]
    lea     rsi, [rel payload_data]
    mov     edx, 3969
    lea     rcx, [rel metadata]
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
