; No-libc file-backed Qwen3 metadata sidecar publication/load test.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/qwen3_session_metadata.asm"
%include "asm/qwen3_metadata_sidecar_io.asm"

%define SYS_openat 257
%define SYS_unlinkat 263
%define SYS_pwrite64 18
%define SYS_exit 60
%define AT_FDCWD -100
%define O_RDONLY 0
%define O_RDWR 2
%define O_DIRECTORY 0x10000
%define ENOENT 2
%define EEXIST 17
%define EINVAL 22
%define EBADMSG 74

SECTION .text
_start:
    mov r15d, 1
    ; Open /tmp as trusted dirfd and remove stale fixture names.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [rel tmp_dir]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov r12, rax
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel temp_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel temp_name2]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel final_name]
    xor edx, edx
    syscall

    ; Encode a canonical Qwen3 session envelope.
    lea rdi, [rel fields]
    lea rsi, [rel envelope]
    mov edx, 224
    lea rcx, [rel out_bytes]
    call flashkv_qwen3_metadata_encode
    test rax, rax
    jnz .fail_close

    mov r15d, 2
    ; Publish: temp -> immutable generation sidecar, with directory durability.
    mov rdi, r12
    lea rsi, [rel temp_name]
    lea rdx, [rel final_name]
    lea rcx, [rel envelope]
    mov r8d, 224
    call flashkv_qwen3_metadata_publish_at
    test rax, rax
    jnz .fail_close

    mov r15d, 3
    ; Load validates exact file size, CRC, and semantic envelope.
    lea rdi, [rel restored]
    mov ecx, 224
    mov al, 0xa5
    cld
    rep stosb
    mov rdi, r12
    lea rsi, [rel final_name]
    lea rdx, [rel restored]
    mov ecx, 224
    call flashkv_qwen3_metadata_load_at
    cmp rax, 224
    jne .fail_close
    lea rsi, [rel envelope]
    lea rdi, [rel restored]
    mov ecx, 224
    cld
    repe cmpsb
    jne .fail_close

    mov r15d, 4
    ; Existing final generation is immutable; failed publish removes its temp.
    mov rdi, r12
    lea rsi, [rel temp_name2]
    lea rdx, [rel final_name]
    lea rcx, [rel envelope]
    mov r8d, 224
    call flashkv_qwen3_metadata_publish_at
    cmp rax, -EEXIST
    jne .fail_close
    mov rdi, r12
    lea rsi, [rel temp_name2]
    mov edx, O_RDONLY
    xor ecx, ecx
    call flashkv_open_regular_at
    cmp rax, -ENOENT
    jne .fail_close

    mov r15d, 5
    ; Corrupt one byte in the committed sidecar. Load must reject and preserve dst.
    mov rdi, r12
    lea rsi, [rel final_name]
    mov edx, O_RDWR
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_close
    mov r13, rax
    mov eax, SYS_pwrite64
    mov edi, r13d
    lea rsi, [rel corrupt_byte]
    mov edx, 1
    mov r10d, 80
    syscall
    cmp rax, 1
    jne .fail_fd
    mov rdi, r13
    call flashkv_close
    test rax, rax
    js .fail_close

    lea rdi, [rel restored]
    mov ecx, 224
    mov al, 0x5a
    cld
    rep stosb
    mov rdi, r12
    lea rsi, [rel final_name]
    lea rdx, [rel restored]
    mov ecx, 224
    call flashkv_qwen3_metadata_load_at
    cmp rax, -EBADMSG
    jne .fail_close
    lea rdi, [rel restored]
    mov ecx, 224
.sentinel:
    cmp byte [rdi], 0x5a
    jne .fail_close
    inc rdi
    loop .sentinel

    mov r15d, 6
    ; Reject path traversal and keep final sidecar cleanup explicit.
    mov rdi, r12
    lea rsi, [rel bad_name]
    lea rdx, [rel restored]
    mov ecx, 224
    call flashkv_qwen3_metadata_load_at
    cmp rax, -EINVAL
    jne .fail_close

    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel final_name]
    xor edx, edx
    syscall
    mov rdi, r12
    call flashkv_close
    xor edi, edi
    jmp .exit

.fail_fd:
    mov rdi, r13
    call flashkv_close
.fail_close:
    mov rdi, r12
    call flashkv_close
.fail:
    mov edi, r15d
.exit:
    mov eax, SYS_exit
    syscall
    ud2

SECTION .rodata
tmp_dir: db "/tmp",0
temp_name: db "flashkv-q3-meta-v1.tmp",0
temp_name2: db "flashkv-q3-meta-v1-retry.tmp",0
final_name: db "flashkv-q3-meta-v1.sidecar",0
bad_name: db "../flashkv-q3-meta-v1.sidecar",0
SECTION .data
align 16
fields:
    dq 0x314d533351564b46
    dw 1, 0, 224, 224
    dd 0, 0
    times 16 db 0x11
    dq 7
    times 32 db 0x22
    times 32 db 0x33
    times 32 db 0x44
    dd 1, 1, 1, 1
    dd 36, 8, 128, 4096
    dd 128, 256, 1
    dd 0, 0x3f800000
    dd 0, 1
    dq 0x123456789abcdef
    times 12 db 0
out_bytes: dq 0
corrupt_byte: db 0xff
SECTION .bss
align 16
envelope: resb 224
restored: resb 224
