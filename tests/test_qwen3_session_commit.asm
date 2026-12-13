; No-libc test for metadata identity cross-binding and manifest-last publication.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/session_manifest.asm"
%include "asm/session_manifest_io.asm"
%include "asm/qwen3_session_metadata.asm"
%include "asm/qwen3_metadata_sidecar_io.asm"
%include "asm/qwen3_session_commit.asm"

%define SYS_openat 257
%define SYS_unlinkat 263
%define SYS_mmap 9
%define SYS_exit 60
%define AT_FDCWD -100
%define O_RDONLY 0
%define O_DIRECTORY 0x10000
%define PROT_READ_WRITE 3
%define MAP_PRIVATE_ANON 0x22
%define ENOENT 2
%define EEXIST 17
%define ESTALE 116

SECTION .text
_start:
    mov r15d, 1
    ; Trusted /tmp directory and stale fixture cleanup.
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
    lea rsi, [rel meta_final]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel manifest_final]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel meta_temp]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel manifest_temp]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel meta8_temp]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel meta8_final]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel meta2_temp]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel manifest2_temp]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel manifest2_final]
    xor edx, edx
    syscall

    ; Build a small synthetic manifest v1. This test exercises ordering and
    ; identity binding only; it does not claim the referenced KV record exists.
    mov eax, SYS_mmap
    xor edi, edi
    mov esi, 4096
    mov edx, PROT_READ_WRITE
    mov r10d, MAP_PRIVATE_ANON
    mov r8, -1
    xor r9d, r9d
    syscall
    test rax, rax
    js .fail_close
    mov r13, rax
    mov rdi, r13
    mov esi, 4096
    lea rdx, [rel manifest_meta]
    lea rcx, [rel manifest_entries]
    mov r8d, 1
    call flashkv_manifest_build
    cmp rax, 152
    jne .fail_close
    mov [rel descriptor+56], r13
    mov qword [rel descriptor+64], 152

    ; Encode metadata with the same session/generation/fingerprint as manifest.
    lea rdi, [rel fields]
    lea rsi, [rel envelope]
    mov edx, 224
    lea rcx, [rel out_bytes]
    call flashkv_qwen3_metadata_encode
    test rax, rax
    jnz .fail_close

    mov r15d, 2
    mov [rel descriptor], r12
    lea rax, [rel meta_temp]
    mov [rel descriptor+8], rax
    lea rax, [rel meta_final]
    mov [rel descriptor+16], rax
    lea rax, [rel envelope]
    mov [rel descriptor+24], rax
    mov qword [rel descriptor+32], 224
    lea rax, [rel manifest_temp]
    mov [rel descriptor+40], rax
    lea rax, [rel manifest_final]
    mov [rel descriptor+48], rax

    ; Successful transaction: metadata is durable before manifest publication.
    lea rdi, [rel descriptor]
    call flashkv_qwen3_session_commit_at
    test rax, rax
    jnz .fail_close

    mov r15d, 3
    ; Both immutable objects are independently readable and validated.
    mov rdi, r12
    lea rsi, [rel meta_final]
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
    mov rdi, r12
    lea rsi, [rel manifest_final]
    mov rdx, r13
    mov ecx, 4096
    call flashkv_manifest_load_at
    cmp rax, 152
    jne .fail_close

    mov r15d, 4
    ; Mismatched generation is rejected before creating the generation-8 sidecar.
    mov qword [rel fields+40], 8
    lea rdi, [rel fields]
    lea rsi, [rel envelope]
    mov edx, 224
    lea rcx, [rel out_bytes]
    call flashkv_qwen3_metadata_encode
    test rax, rax
    jnz .fail_close
    lea rax, [rel meta8_temp]
    mov [rel descriptor+8], rax
    lea rax, [rel meta8_final]
    mov [rel descriptor+16], rax
    lea rdi, [rel descriptor]
    call flashkv_qwen3_session_commit_at
    cmp rax, -ESTALE
    jne .fail_close
    mov rdi, r12
    lea rsi, [rel meta8_final]
    mov edx, O_RDONLY
    xor ecx, ecx
    call flashkv_open_regular_at
    cmp rax, -ENOENT
    jne .fail_close

    mov r15d, 5
    ; Restore matching metadata. Existing sidecar causes EEXIST; manifest #2
    ; must not be published, proving the coordinator stops before manifest.
    mov qword [rel fields+40], 7
    lea rdi, [rel fields]
    lea rsi, [rel envelope]
    mov edx, 224
    lea rcx, [rel out_bytes]
    call flashkv_qwen3_metadata_encode
    test rax, rax
    jnz .fail_close
    lea rax, [rel meta2_temp]
    mov [rel descriptor+8], rax
    lea rax, [rel meta_final]
    mov [rel descriptor+16], rax
    lea rax, [rel manifest2_temp]
    mov [rel descriptor+40], rax
    lea rax, [rel manifest2_final]
    mov [rel descriptor+48], rax
    lea rdi, [rel descriptor]
    call flashkv_qwen3_session_commit_at
    cmp rax, -EEXIST
    jne .fail_close
    mov rdi, r12
    lea rsi, [rel manifest2_final]
    mov edx, O_RDONLY
    xor ecx, ecx
    call flashkv_open_regular_at
    cmp rax, -ENOENT
    jne .fail_close

    ; Remove successful fixture files.
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel meta_final]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [rel manifest_final]
    xor edx, edx
    syscall
    mov rdi, r12
    call flashkv_close
    xor edi, edi
    jmp .exit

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
meta_temp: db "flashkv-q3-session-meta.tmp",0
meta_final: db "flashkv-q3-session-gen7.meta",0
manifest_temp: db "flashkv-q3-session-manifest.tmp",0
manifest_final: db "flashkv-q3-session-gen7.manifest",0
meta8_temp: db "flashkv-q3-session-gen8.tmp",0
meta8_final: db "flashkv-q3-session-gen8.meta",0
meta2_temp: db "flashkv-q3-session-meta2.tmp",0
manifest2_temp: db "flashkv-q3-session-manifest2.tmp",0
manifest2_final: db "flashkv-q3-session-gen7-second.manifest",0
SECTION .data
align 16
descriptor: times 9 dq 0
manifest_meta:
    dq 7
    times 16 db 0x11
    times 32 db 0x22
    dd 1, 1
    dq 4
manifest_entries:
    dq 0
    dq 1
    dd 4
    dd 0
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
SECTION .bss
align 16
envelope: resb 224
restored: resb 224
