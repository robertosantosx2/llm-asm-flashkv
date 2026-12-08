; No-libc tests for FlashKV v1 record construction and validation.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/crc32c.asm"
%include "asm/block_record.asm"

%define EINVAL 22
%define EBADMSG 74

%define SYS_mmap 9
%define PROT_READ_WRITE 3
%define MAP_PRIVATE_ANON 0x22

SECTION .text
_start:
    ; Allocate the mutable 4 KiB record at runtime; test constants remain in .text.
    mov     eax, SYS_mmap
    xor     edi, edi
    mov     esi, 8192
    mov     edx, PROT_READ_WRITE
    mov     r10d, MAP_PRIVATE_ANON
    mov     r8, -1
    xor     r9d, r9d
    syscall
    test    rax, rax
    js      .fail
    mov     r15, rax
    lea     r14, [r15 + 4096]       ; writable metadata area
    mov     qword [r14], 7
    lea     rdi, [r14 + 8]
    lea     rsi, [rel session_data]
    mov     ecx, 16
    cld
    rep movsb
    lea     rdi, [r14 + 24]
    mov     ecx, 32
    mov     al, 0x5a
    rep stosb
    mov     rax, 0x1122334455667788
    mov     [r14 + 56], rax
    ; Build a committed record with non-zero generation and caller identity.
    mov     rdi, r15
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail

    ; The freshly constructed record must validate.
    mov     rdi, r15
    call    flashkv_record_validate
    test    rax, rax
    jnz     .fail

    ; Confirm the header's payload length and logical block ID.
    mov     rbx, r15
    cmp     dword [rbx + 80], payload_data_end - payload_data
    jne     .fail
    mov     rax, [rbx + 72]
    mov     rdx, 0x1122334455667788
    cmp     rax, rdx
    jne     .fail

    ; Payload mutation must be rejected by the payload checksum.
    mov     rbx, r15
    xor     byte [rbx + 128], 0x01
    mov     rdi, r15
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Rebuild, then corrupt a reserved header byte; it must be rejected.
    mov     rdi, r15
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail
    mov     rbx, r15
    mov     byte [rbx + 92], 1
    mov     rdi, r15
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Rebuild, then clear COMMITTED: an uncommitted record is never valid.
    mov     rdi, r15
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    mov     rcx, r14
    call    flashkv_record_build
    test    rax, rax
    jnz     .fail
    mov     rbx, r15
    mov     dword [rbx + 12], 0
    mov     rdi, r15
    call    flashkv_record_validate
    cmp     rax, -EBADMSG
    jne     .fail

    ; Zero generation is not accepted by the builder.
    mov     rbx, r14
    mov     qword [rbx], 0
    mov     rdi, r15
    lea     rsi, [rel payload_data]
    mov     edx, payload_data_end - payload_data
    mov     rcx, r14
    call    flashkv_record_build
    cmp     rax, -EINVAL
    jne     .fail

    ; Payload length 3969 exceeds the v1 payload area.
    mov     rbx, r14
    mov     qword [rbx], 1
    mov     rdi, r15
    lea     rsi, [rel payload_data]
    mov     edx, 3969
    mov     rcx, r14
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

session_data: db "FLASHKV-SESSION1"
payload_data: db "record-payload-test"
payload_data_end:

