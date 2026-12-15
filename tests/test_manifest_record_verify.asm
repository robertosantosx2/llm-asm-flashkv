; No-libc integration tests for complete manifest-to-record-set verification.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/session_manifest.asm"
%include "asm/restart_enumeration.asm"
%include "asm/session_manifest_io.asm"
%include "asm/manifest_record_verify.asm"
%include "asm/recovery_candidate.asm"

%define SYS_openat 257
%define SYS_ftruncate 77
%define SYS_unlinkat 263
%define SYS_openat 257
%define AT_FDCWD -100
%define O_RDONLY 0
%define O_DIRECTORY 0x10000
%define O_RDWR 2
%define O_CREAT 0x40
%define O_TRUNC 0x200
%define MODE_0600 384
%define AT_FDCWD -100
%define O_RDWR 2
%define O_CREAT 0x40
%define O_TRUNC 0x200
%define MODE_0600 384
%define EBADMSG 74
%define ESTALE 116

SECTION .text
_start:
    ; Create a private, test-owned managed file in /tmp.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs data_path]
    mov edx, O_RDWR | O_CREAT | O_TRUNC
    mov r10d, MODE_0600
    syscall
    test rax, rax
    js .fail
    mov r12, rax

    mov eax, SYS_ftruncate
    mov edi, r12d
    mov esi, 16384
    syscall
    test rax, rax
    js .fail_cleanup

    ; Build two records with one session/model identity and distinct block IDs.
    mov qword [abs record_meta1], 7
    lea rdi, [abs record_meta1 + 8]
    lea rsi, [rel session_id]
    mov ecx, 16
    rep movsb
    lea rdi, [abs record_meta1 + 24]
    mov ecx, 32
    mov al, 0x5a
    rep stosb
    mov qword [abs record_meta1 + 56], 10

    mov rdi, record1
    lea rsi, [rel payload1]
    mov edx, payload1_end - payload1
    lea rcx, [abs record_meta1]
    call flashkv_record_build
    test rax, rax
    jnz .fail_cleanup

    mov qword [abs record_meta2], 7
    lea rdi, [abs record_meta2 + 8]
    lea rsi, [rel session_id]
    mov ecx, 16
    rep movsb
    lea rdi, [abs record_meta2 + 24]
    mov ecx, 32
    mov al, 0x5a
    rep stosb
    mov qword [abs record_meta2 + 56], 20

    mov rdi, record2
    lea rsi, [rel payload2]
    mov edx, payload2_end - payload2
    lea rcx, [abs record_meta2]
    call flashkv_record_build
    test rax, rax
    jnz .fail_cleanup

    ; Persist the records at slots 1 and 3 (holes are permitted).
    mov rdi, r12
    mov rsi, record1
    mov edx, 4096
    mov ecx, 4096
    call flashkv_pwrite_full
    cmp rax, 4096
    jne .fail_cleanup
    mov rdi, r12
    mov rsi, record2
    mov edx, 4096
    mov ecx, 12288
    call flashkv_pwrite_full
    cmp rax, 4096
    jne .fail_cleanup

    ; Build a manifest with sorted logical IDs, unique slots and exact byte sum.
    mov qword [abs manifest_meta], 7
    lea rdi, [abs manifest_meta + 8]
    lea rsi, [rel session_id]
    mov ecx, 16
    rep movsb
    lea rdi, [abs manifest_meta + 24]
    mov ecx, 32
    mov al, 0x5a
    rep stosb
    mov dword [abs manifest_meta + 56], 1
    mov dword [abs manifest_meta + 60], 1
    mov qword [abs manifest_meta + 64], 9

    mov qword [abs manifest_entries], 10
    mov qword [abs manifest_entries + 8], 1
    mov dword [abs manifest_entries + 16], 4
    mov dword [abs manifest_entries + 20], 0
    mov qword [abs manifest_entries + 24], 20
    mov qword [abs manifest_entries + 32], 3
    mov dword [abs manifest_entries + 40], 5
    mov dword [abs manifest_entries + 44], 0

    mov rdi, manifest
    mov esi, 4096
    lea rdx, [abs manifest_meta]
    lea rcx, [abs manifest_entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne .fail_cleanup

    ; Complete verification succeeds; slots 1 and 3 set bitmap bits 0x0a.
    mov rdi, r12
    mov rsi, manifest
    mov edx, 176
    mov rcx, scratch_record
    lea r8, [abs slot_bitmap]
    mov r9d, 4
    push qword 1                   ; bitmap_bytes
    push qword 16384               ; file_limit
    call flashkv_manifest_records_verify
    add rsp, 16
    test rax, rax
    jnz .fail_cleanup
    cmp byte [abs slot_bitmap], 0x0a
    jne .fail_cleanup

    ; Exercise the full caller-owned restart pipeline with a deterministic
    ; dirent batch and a real canonical manifest file under /tmp.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs tmp_directory]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail_cleanup
    mov r15, rax

    mov eax, SYS_openat
    mov edi, r15d
    lea rsi, [abs canonical_manifest_name]
    mov edx, O_RDWR | O_CREAT | O_TRUNC
    mov r10d, MODE_0600
    syscall
    test rax, rax
    js .fail_pipeline_dir
    mov r14, rax
    mov rdi, r14
    mov rsi, manifest
    mov edx, 176
    xor ecx, ecx
    call flashkv_pwrite_full
    cmp rax, 176
    jne .fail_pipeline_file
    mov rdi, r14
    call flashkv_close
    test rax, rax
    jnz .fail_pipeline_dir

    mov [abs enum_state], r15
    lea rax, [abs enum_dirent]
    mov [abs enum_state + 8], rax
    mov qword [abs enum_state + 16], 4096
    mov qword [abs enum_state + 24], 80
    mov qword [abs enum_state + 32], 0
    mov qword [abs enum_state + 40], 1
    lea rdi, [abs enum_state]
    lea rsi, [abs enum_output]
    mov rdx, manifest
    mov ecx, 4096
    mov r8, scratch_record
    lea r9, [abs slot_bitmap]
    push qword 16384              ; arg 10: data-file limit
    push qword 4                  ; arg 9: slot count
    push r12                     ; arg 8: data fd
    push qword 1                  ; arg 7: bitmap bytes
    call flashkv_recovery_next_verified
    add rsp, 32
    cmp rax, 1
    jne .fail_pipeline_dir
    cmp byte [abs slot_bitmap], 0x0a
    jne .fail_pipeline_dir

    mov eax, SYS_unlinkat
    mov edi, r15d
    lea rsi, [abs canonical_manifest_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_pipeline_dir
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_cleanup

    ; Duplicate physical slot must be rejected (builder allows it; verifier owns it).
    mov qword [abs manifest_entries + 32], 1
    mov rdi, manifest
    mov esi, 4096
    lea rdx, [abs manifest_meta]
    lea rcx, [abs manifest_entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne .fail_cleanup
    mov rdi, r12
    mov rsi, manifest
    mov edx, 176
    mov rcx, scratch_record
    lea r8, [abs slot_bitmap]
    mov r9d, 4
    push qword 1
    push qword 16384
    call flashkv_manifest_records_verify
    add rsp, 16
    cmp rax, -EBADMSG
    jne .fail_cleanup

    ; Restore slot 3; wrong logical-block identity must fail.
    mov qword [abs manifest_entries + 32], 3
    mov rdi, manifest
    mov esi, 4096
    lea rdx, [abs manifest_meta]
    lea rcx, [abs manifest_entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, 176
    jne .fail_cleanup
    mov qword [abs record_meta2 + 56], 21
    mov rdi, record2
    lea rsi, [rel payload2]
    mov edx, payload2_end - payload2
    lea rcx, [abs record_meta2]
    call flashkv_record_build
    test rax, rax
    jnz .fail_cleanup
    mov rdi, r12
    mov rsi, record2
    mov edx, 4096
    mov ecx, 12288
    call flashkv_pwrite_full
    cmp rax, 4096
    jne .fail_cleanup
    mov rdi, r12
    mov rsi, manifest
    mov edx, 176
    mov rcx, scratch_record
    lea r8, [abs slot_bitmap]
    mov r9d, 4
    push qword 1
    push qword 16384
    call flashkv_manifest_records_verify
    add rsp, 16
    cmp rax, -ESTALE
    jne .fail_cleanup

    mov rdi, r12
    call flashkv_close
    test rax, rax
    jnz .fail
    mov eax, SYS_unlinkat
    mov edi, AT_FDCWD
    lea rsi, [abs data_path]
    xor edx, edx
    syscall
    test rax, rax
    js .fail
    xor edi, edi
    jmp .exit

.fail_pipeline_file:
    mov rdi, r14
    call flashkv_close
.fail_pipeline_dir:
    mov eax, SYS_unlinkat
    mov edi, r15d
    lea rsi, [abs canonical_manifest_name]
    xor edx, edx
    syscall
    mov rdi, r15
    call flashkv_close
    jmp .fail_cleanup
.fail_cleanup:
    mov rdi, r12
    call flashkv_close
    mov eax, SYS_unlinkat
    mov edi, AT_FDCWD
    lea rsi, [abs data_path]
    xor edx, edx
    syscall
.fail:
    mov edi, 1
.exit:
    mov eax, 60
    syscall
    ud2

SECTION .rodata
data_path: db "/tmp/flashkv-manifest-record-verify-v1.bin", 0
tmp_directory: db "/tmp", 0
canonical_manifest_name: db "s-464c4153484b562d53455353494f4e31-g-0000000000000007.mf1", 0

enum_dirent:
    dq 1
    dq 1
    dw 80
    db 8
    db "s-464c4153484b562d53455353494f4e31-g-0000000000000007.mf1", 0
    times 80-19-58 db 0
session_id: db "FLASHKV-SESSION1"
payload1: db "AAAA"
payload1_end:
payload2: db "BBBBB"
payload2_end:

SECTION .bss
align 4096
record1: resb 4096
record2: resb 4096
scratch_record: resb 4096
manifest: resb 4096
align 8
record_meta1: resb 64
record_meta2: resb 64
manifest_meta: resb 72
manifest_entries: resb 48
slot_bitmap: resb 1
enum_state: resb 48
enum_output: resb 82
