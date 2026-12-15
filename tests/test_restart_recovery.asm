; Read-only restart-recovery parser and dirent validation tests.
BITS 64
DEFAULT REL
GLOBAL _start

%define FLASHKV_TEST_FILE_BACKEND_HOOKS 1
%define FLASHKV_TEST_SYSCALL_HOOKS 1
%define FLASHKV_TEST_MANIFEST_DIAGNOSTICS 1
%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/session_manifest.asm"
%include "asm/block_record.asm"
%include "asm/slotmap.asm"
%include "asm/block_index.asm"
%include "asm/record_store.asm"
%include "asm/session_manifest_io.asm"
%define FLASHKV_TEST_RECOVERY_HOOKS 1
%include "asm/restart_recovery.asm"

%define SYS_exit 60
%define EINVAL 22
%define EBADMSG 74
%define SYS_openat 257
%define SYS_unlinkat 263
%define SYS_symlinkat 266
%define SYS_mkdirat 258
%define AT_REMOVEDIR 0x200
%define AT_FDCWD -100
%define O_RDONLY 0
%define O_RDWR 2
%define O_CREAT 0x40
%define O_EXCL 0x80
%define O_DIRECTORY 0x10000

SECTION .text
_start:
    mov r15d, 1
    mov [abs flashkv_test_stage], r15d
    ; Canonical filename: generation 42, session bytes 00..ff pattern.
    lea rdi, [abs canonical_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    test rax, rax
    jnz .fail
    cmp qword [abs identity], 42
    jne .fail
    lea rsi, [abs expected_session]
    lea rdi, [abs identity + 8]
    mov ecx, 16
    cld
    repe cmpsb
    jne .fail

    ; Ignore unrelated names, accept canonical names, fail closed for reserved s-.
    lea rdi, [abs unrelated_name]
    mov esi, 9
    lea rdx, [abs identity]
    call flashkv_recovery_classify_name
    test rax, rax
    jnz .fail
    lea rdi, [abs canonical_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_classify_name
    cmp rax, 1
    jne .fail
    lea rdi, [abs bad_suffix_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_classify_name
    cmp rax, -EINVAL
    jne .fail

    mov r15d, 2
    mov [abs flashkv_test_stage], r15d
    ; Uppercase hex is not canonical.
    lea rdi, [abs uppercase_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail

    mov r15d, 3
    mov [abs flashkv_test_stage], r15d
    ; Zero generation is forbidden.
    lea rdi, [abs zero_generation_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail

    mov r15d, 4
    mov [abs flashkv_test_stage], r15d
    ; Wrong length and wrong suffix are rejected.
    lea rdi, [abs canonical_name]
    mov esi, 56
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail
    lea rdi, [abs bad_suffix_name]
    mov esi, 57
    lea rdx, [abs identity]
    call flashkv_recovery_parse_name
    cmp rax, -EINVAL
    jne .fail

    mov r15d, 5
    mov [abs flashkv_test_stage], r15d
    ; A valid linux_dirent64 record has reclen=24 and a bounded NUL name.
    lea rdi, [abs valid_dirent]
    mov esi, 24
    call flashkv_recovery_next_dirent
    cmp rax, 24
    jne .fail
    cmp rcx, 3
    jne .fail
    mov rdi, rdx
    lea rsi, [abs expected_dirent_name]
    mov ecx, 4
    cld
    repe cmpsb
    jne .fail

    mov r15d, 6
    mov [abs flashkv_test_stage], r15d
    ; Reject too-short record, reclen beyond returned bytes and missing NUL.
    lea rdi, [abs valid_dirent]
    mov esi, 19
    call flashkv_recovery_next_dirent
    cmp rax, -EBADMSG
    jne .fail
    ; Reject a caller buffer whose end pointer would wrap uint64.
    mov rdi, -10
    mov esi, 20
    call flashkv_recovery_next_dirent
    cmp rax, -EBADMSG
    jne .fail
    lea rdi, [abs oversized_dirent]
    mov esi, 24
    call flashkv_recovery_next_dirent
    cmp rax, -EBADMSG
    jne .fail
    lea rdi, [abs unterminated_dirent]
    mov esi, 24
    call flashkv_recovery_next_dirent
    cmp rax, -EBADMSG
    jne .fail

    mov r15d, 7
    mov [abs flashkv_test_stage], r15d
    ; Invalid getdents arguments fail before entering the kernel.
    mov rdi, -1
    lea rsi, [abs valid_dirent]
    mov edx, 24
    call flashkv_recovery_getdents
    cmp rax, -EINVAL
    jne .fail

    ; Exercise record-set verification against a real managed test file.
    mov r15d, 8
    mov [abs flashkv_test_stage], r15d
    mov r15d, 80
    mov [abs flashkv_test_stage], r15d
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs tmp_directory]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov r12, rax
    mov r15d, 81
    mov [abs flashkv_test_stage], r15d

    ; getdents64 must retry EINTR and surface a subsequent hard error.
    mov dword [abs recovery_hook_mode], 1
    mov dword [abs recovery_hook_attempts], 0
    mov rdi, r12
    lea rsi, [abs getdents_buffer]
    mov edx, 4096
    call flashkv_recovery_getdents
    mov r15d, 82
    mov [abs flashkv_test_stage], r15d
    test rax, rax
    jle .fail_close_dir
    mov r15d, 83
    mov [abs flashkv_test_stage], r15d
    cmp dword [abs recovery_hook_attempts], 1
    jne .fail_close_dir
    mov r15d, 84
    mov [abs flashkv_test_stage], r15d
    mov dword [abs recovery_hook_mode], 2
    mov rdi, r12
    lea rsi, [abs getdents_buffer]
    mov edx, 4096
    call flashkv_recovery_getdents
    cmp rax, -5
    je .getdents_eio_ok
    test rax, rax
    js .getdents_unexpected_errno
    mov r15d, 86
    mov [abs flashkv_test_stage], r15d
    jmp .fail_close_dir
.getdents_unexpected_errno:
    neg eax
    mov [abs flashkv_test_diag_value], rax
    mov dword [abs flashkv_test_stage], 91
    jmp .fail_close_dir
.getdents_eio_ok:
    mov r15d, 9
    mov [abs flashkv_test_stage], r15d
    mov dword [abs recovery_hook_mode], 0

    mov rdi, r12
    lea rsi, [abs recovery_file_name]
    mov edx, O_RDWR | O_CREAT | O_EXCL
    mov ecx, 0o600
    call flashkv_open_regular_at
    test rax, rax
    js .fail_close_dir
    mov r13, rax
    mov r15d, 10
    mov [abs flashkv_test_stage], r15d

    ; Persist one valid record at physical slot 1.
    lea rdi, [abs record_buffer]
    lea rsi, [abs recovery_payload]
    mov edx, 4
    lea rcx, [abs record_metadata]
    call flashkv_record_build
    test rax, rax
    jnz .fail_cleanup_file
    mov r15d, 11
    mov [abs flashkv_test_stage], r15d
    mov rdi, r13
    lea rsi, [abs record_buffer]
    mov edx, 4096
    mov ecx, 8192
    call flashkv_record_commit
    test rax, rax
    jnz .fail_cleanup_file
    mov r15d, 12
    mov [abs flashkv_test_stage], r15d

    ; One-entry manifest must verify and reserve physical slot 1 in the bitmap.
    lea rdi, [abs manifest_buffer]
    mov esi, 4096
    lea rdx, [abs manifest_metadata]
    lea rcx, [abs entry_one]
    mov r8d, 1
    call flashkv_manifest_build
    cmp rax, 152
    jne .fail_cleanup_file
    mov r15d, 13
    mov [abs flashkv_test_stage], r15d

    ; Publish a generation-specific manifest, then load it through the
    ; safe candidate path which binds filename identity to the header.
    mov dword [abs flashkv_manifest_test_phase], 0
    mov dword [abs flashkv_test_stage], 130
    mov rdi, r12
    lea rsi, [abs manifest_temp_name]
    lea rdx, [abs manifest_final_name]
    lea rcx, [abs manifest_buffer]
    mov r8d, 152
    call flashkv_manifest_publish_at
    mov [abs flashkv_test_publish_errno], rax
    mov eax, [abs flashkv_manifest_test_phase]
    mov [abs flashkv_test_publish_phase], eax
    mov dword [abs flashkv_test_stage], 131
    cmp qword [abs flashkv_test_publish_errno], 0
    je .first_manifest_published
    ; Encode phase in the hundreds and retain errno in the dedicated qword.
    add eax, 160
    mov [abs flashkv_test_stage], eax
    jmp .fail_cleanup_file
.first_manifest_published:
    mov r15d, 14
    mov [abs flashkv_test_stage], r15d
    mov rdi, r12
    lea rsi, [abs manifest_final_name]
    mov edx, 57
    lea rcx, [abs manifest_buffer]
    mov r8d, 4096
    lea r9, [abs identity]
    call flashkv_recovery_load_candidate
    cmp rax, 152
    jne .fail_cleanup_file
    mov r15d, 15
    mov [abs flashkv_test_stage], r15d

    ; A valid manifest under a different generation filename is corruption.
    mov rdi, r12
    lea rsi, [abs manifest_temp_name2]
    lea rdx, [abs manifest_mismatch_name]
    lea rcx, [abs manifest_buffer]
    mov r8d, 152
    call flashkv_manifest_publish_at
    test rax, rax
    jnz .fail_cleanup_file
    mov rdi, r12
    lea rsi, [abs manifest_mismatch_name]
    mov edx, 57
    lea rcx, [abs manifest_buffer]
    mov r8d, 4096
    lea r9, [abs identity]
    call flashkv_recovery_load_candidate
    cmp rax, -116
    jne .fail_cleanup_file
    mov r15d, 16
    mov [abs flashkv_test_stage], r15d

    sub rsp, 16
    lea rax, [abs bitmap_buffer]
    mov [rsp], rax
    mov qword [rsp + 8], 8
    mov rdi, r13
    lea rsi, [abs manifest_buffer]
    mov edx, 152
    mov ecx, 2
    mov r8d, 8192
    lea r9, [abs record_scratch]
    call flashkv_manifest_verify_records
    add rsp, 16
    cmp rax, 1
    jne .fail_cleanup_file
    movzx eax, byte [abs bitmap_buffer]
    cmp eax, 2
    je .vr_bitmap_return_ok
    mov dword [abs flashkv_test_stage], 104
    jmp .fail_cleanup_file
.vr_bitmap_return_ok:
    lea rax, [abs bitmap_buffer]
    cmp [abs flashkv_test_vr_bitmap_ptr], rax
    je .vr_bitmap_pointer_ok
    mov dword [abs flashkv_test_stage], 101
    jmp .fail_cleanup_file
.vr_bitmap_pointer_ok:
    cmp qword [abs flashkv_test_vr_last_slot], 1
    je .vr_slot_ok
    mov dword [abs flashkv_test_stage], 102
    jmp .fail_cleanup_file
.vr_slot_ok:
    cmp dword [abs flashkv_test_vr_last_bitmap], 2
    je .vr_bitmap_value_ok
    mov dword [abs flashkv_test_stage], 103
    jmp .fail_cleanup_file
.vr_bitmap_value_ok:
    mov r15d, 17
    mov [abs flashkv_test_stage], r15d
    test byte [abs bitmap_buffer], 2
    jnz .bitmap_slot_one_ok
    movzx eax, byte [abs bitmap_buffer]
    or eax, 0x100                 ; expose actual bitmap byte in CI exit status
    mov [abs flashkv_test_stage], eax
    jmp .fail_cleanup_file
.bitmap_slot_one_ok:

    ; Two logical IDs mapped to the same physical slot must be rejected.
    mov rax, 8
    mov [abs manifest_metadata + 64], rax
    lea rdi, [abs manifest_buffer]
    mov esi, 4096
    lea rdx, [abs manifest_metadata]
    lea rcx, [abs entries_duplicate_slot]
    mov r8d, 2
    mov dword [abs flashkv_test_stage], 171
    call flashkv_manifest_build
    mov dword [abs flashkv_test_stage], 172
    cmp rax, 176
    je .duplicate_manifest_built
    mov r15d, eax
    neg r15d
    and r15d, 0xff
    or r15d, 0x300              ; expose duplicate-manifest build result
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.duplicate_manifest_built:
    sub rsp, 16
    lea rax, [abs bitmap_buffer]
    mov [rsp], rax
    mov qword [rsp + 8], 8
    mov rdi, r13
    lea rsi, [abs manifest_buffer]
    mov edx, 176
    mov ecx, 2
    mov r8d, 8192
    lea r9, [abs record_scratch]
    call flashkv_manifest_verify_records
    add rsp, 16
    cmp rax, -17
    je .duplicate_slot_rejected
    mov r15d, eax
    neg r15d
    and r15d, 0xff
    or r15d, 0x200              ; expose unexpected verifier errno/value
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.duplicate_slot_rejected:
    mov r15d, 18
    mov [abs flashkv_test_stage], r15d

    ; A slot outside the configured data-file extent is rejected.
    mov rax, 4
    mov [abs manifest_metadata + 64], rax
    lea rdi, [abs manifest_buffer]
    mov esi, 4096
    lea rdx, [abs manifest_metadata]
    lea rcx, [abs entry_out_of_range]
    mov r8d, 1
    call flashkv_manifest_build
    cmp rax, 152
    jne .fail_cleanup_file
    mov r15d, 19
    mov [abs flashkv_test_stage], r15d
    sub rsp, 16
    lea rax, [abs bitmap_buffer]
    mov [rsp], rax
    mov qword [rsp + 8], 8
    mov rdi, r13
    lea rsi, [abs manifest_buffer]
    mov edx, 152
    mov ecx, 2
    mov r8d, 8192
    lea r9, [abs record_scratch]
    call flashkv_manifest_verify_records
    add rsp, 16
    cmp rax, -22
    je .out_of_range_ok
    test rax, rax
    js .out_of_range_errno
    mov r15d, 90
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.out_of_range_errno:
    mov [abs flashkv_test_diag_value], rax
    mov dword [abs flashkv_test_stage], 92
    jmp .fail_cleanup_file
.out_of_range_ok:
    mov r15d, 20
    mov [abs flashkv_test_stage], r15d

    ; Remove the deliberately mismatched candidate; a full scan must fail
    ; closed while it exists, then return the one fully verified manifest.
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_mismatch_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov r15d, 201
    mov [abs flashkv_test_stage], r15d

    ; Reopen the directory to reset enumeration without relying on
    ; filesystem-specific directory lseek support.
    mov rdi, r12
    call flashkv_close
    test rax, rax
    jnz .fail_cleanup_file
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs tmp_directory]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov r12, rax
    mov r15d, 202
    mov [abs flashkv_test_stage], r15d

    ; Create a second, fully valid immutable generation (43) at physical slot 0.
    mov r15d, 203
    mov [abs flashkv_test_stage], r15d
    mov qword [abs record_metadata], 43
    mov qword [abs record_metadata + 56], 8
    lea rdi, [abs record_buffer]
    lea rsi, [abs recovery_payload]
    mov edx, 4
    lea rcx, [abs record_metadata]
    call flashkv_record_build
    test rax, rax
    jnz .fail_cleanup_file
    mov r15d, 204
    mov [abs flashkv_test_stage], r15d
    mov rdi, r13
    lea rsi, [abs record_buffer]
    xor edx, edx                    ; physical slot 0
    mov ecx, 8192                   ; configured data-file extent
    call flashkv_record_commit
    test rax, rax
    jnz .fail_cleanup_file
    mov r15d, 205
    mov [abs flashkv_test_stage], r15d
    mov qword [abs manifest_metadata], 43
    lea rdi, [abs manifest_buffer]
    mov esi, 4096
    lea rdx, [abs manifest_metadata]
    lea rcx, [abs entry_second]
    mov r8d, 1
    call flashkv_manifest_build
    cmp rax, 152
    jne .fail_cleanup_file
    mov r15d, 206
    mov [abs flashkv_test_stage], r15d
    mov rdi, r12
    lea rsi, [abs manifest_temp_name2]
    lea rdx, [abs manifest_mismatch_name]
    lea rcx, [abs manifest_buffer]
    mov r8d, 152
    call flashkv_manifest_publish_at
    test rax, rax
    jnz .fail_cleanup_file
    mov r15d, 22
    mov [abs flashkv_test_stage], r15d

    ; Build the explicit caller-owned scanner workspace.
    mov qword [abs scan_config + 0], 0
    mov [abs scan_config + 0], r13
    mov qword [abs scan_config + 8], 2
    mov qword [abs scan_config + 16], 8192
    lea rax, [abs getdents_buffer]
    mov [abs scan_config + 24], rax
    mov qword [abs scan_config + 32], 4096
    lea rax, [abs manifest_buffer]
    mov [abs scan_config + 40], rax
    mov qword [abs scan_config + 48], 4096
    lea rax, [abs identity]
    mov [abs scan_config + 56], rax
    lea rax, [abs record_scratch]
    mov [abs scan_config + 64], rax
    lea rax, [abs bitmap_buffer]
    mov [abs scan_config + 72], rax
    mov qword [abs scan_config + 80], 8
    lea rax, [abs candidate_buffer]
    mov [abs scan_config + 88], rax
    mov qword [abs scan_config + 96], 1
    lea rax, [abs candidate_count]
    mov [abs scan_config + 104], rax
    ; Two valid generations with capacity one must fail, never truncate.
    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, -7                     ; E2BIG
    jne .fail_cleanup_file
    cmp qword [abs candidate_count], 0
    jne .fail_cleanup_file
    mov r15d, 23
    mov [abs flashkv_test_stage], r15d
    mov qword [abs scan_config + 96], 4

    ; Inject openat, fstat and pread failures through compile-time-only hooks.
    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    mov dword [abs file_hook_mode], 1
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, -13                    ; EACCES from openat
    jne .fail_cleanup_file
    cmp qword [abs candidate_count], 0
    jne .fail_cleanup_file
    mov r15d, 24
    mov [abs flashkv_test_stage], r15d
    mov dword [abs file_hook_mode], 0

    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    mov dword [abs file_hook_mode], 2
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, -5                     ; EIO from fstat
    jne .fail_cleanup_file
    mov r15d, 25
    mov [abs flashkv_test_stage], r15d
    mov dword [abs file_hook_mode], 0

    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    mov dword [abs io_hook_mode], 3
    mov dword [abs io_hook_pread_count], 0
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, -5                     ; EIO from manifest pread
    jne .fail_cleanup_file
    mov r15d, 26
    mov [abs flashkv_test_stage], r15d
    mov dword [abs io_hook_mode], 0

    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    mov dword [abs io_hook_mode], 4
    mov dword [abs io_hook_pread_count], 0
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, -5                     ; EIO from record pread after manifest read
    jne .fail_cleanup_file
    mov r15d, 27
    mov [abs flashkv_test_stage], r15d
    mov dword [abs io_hook_mode], 0

    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, 2
    jne .fail_cleanup_file
    cmp qword [abs candidate_count], 2
    jne .fail_cleanup_file
    mov r15d, 28
    mov [abs flashkv_test_stage], r15d

    ; Diagnose scan output before sorting: both candidates must carry
    ; distinct non-zero generations and the same expected session identity.
    mov rax, [abs candidate_buffer + 64]
    mov rdx, [abs candidate_buffer + 160]
    test rax, rax
    jz .scan_generation_invalid
    test rdx, rdx
    jz .scan_generation_invalid
    cmp rax, rdx
    je .scan_generation_duplicate
    lea rsi, [abs expected_session]
    lea rdi, [abs candidate_buffer + 72]
    mov ecx, 16
    cld
    repe cmpsb
    jne .scan_session_first_invalid
    lea rsi, [abs expected_session]
    lea rdi, [abs candidate_buffer + 168]
    mov ecx, 16
    cld
    repe cmpsb
    jne .scan_session_second_invalid
    mov r15d, 142
    mov [abs flashkv_test_stage], r15d
    lea rdi, [abs candidate_buffer]
    mov esi, 2
    mov edx, 4
    call flashkv_recovery_sort_candidates
    cmp rax, 2
    jne .sort_count_failed
    cmp qword [abs candidate_buffer + 64], 43
    jne .sort_order_failed
    mov r15d, 29
    mov [abs flashkv_test_stage], r15d
    mov rax, [abs candidate_buffer + 160]
    cmp rax, 42
    je .second_generation_ok
    mov r15d, eax                 ; expose unexpected generation in exit status
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.scan_generation_invalid:
    mov dword [abs flashkv_test_stage], 143
    jmp .fail_cleanup_file
.scan_generation_duplicate:
    mov dword [abs flashkv_test_stage], 144
    jmp .fail_cleanup_file
.scan_session_first_invalid:
    mov dword [abs flashkv_test_stage], 145
    jmp .fail_cleanup_file
.scan_session_second_invalid:
    mov dword [abs flashkv_test_stage], 146
    jmp .fail_cleanup_file
.sort_count_failed:
    mov [abs flashkv_test_diag_value], rax
    mov dword [abs flashkv_test_stage], 93
    jmp .fail_cleanup_file
.sort_order_failed:
    mov r15d, 81
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.second_generation_ok:
    mov r15d, 30
    mov [abs flashkv_test_stage], r15d
    lea rsi, [abs expected_session]
    lea rdi, [abs candidate_buffer + 72]
    mov ecx, 16
    cld
    repe cmpsb
    jne .fail_cleanup_file
    mov r15d, 31
    mov [abs flashkv_test_stage], r15d
    lea rsi, [abs manifest_final_name]
    lea rdi, [abs candidate_buffer + 96]
    mov ecx, 58
    cld
    repe cmpsb
    jne .fail_cleanup_file
    mov r15d, 32
    mov [abs flashkv_test_stage], r15d

    ; A canonical-name symlink must be rejected by O_NOFOLLOW.
    mov r15d, 33
    mov [abs flashkv_test_stage], r15d
    mov eax, SYS_symlinkat
    lea rdi, [abs manifest_final_name]
    mov esi, r12d
    lea rdx, [abs manifest_symlink_name]
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov r15d, 34
    mov [abs flashkv_test_stage], r15d
    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, -40                    ; ELOOP
    je .symlink_rejected
    test rax, rax
    js .symlink_errno
    mov r15d, 35
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.symlink_errno:
    mov [abs flashkv_test_diag_value], rax
    mov dword [abs flashkv_test_stage], 94
    jmp .fail_cleanup_file
.symlink_rejected:
    mov r15d, 45
    mov [abs flashkv_test_stage], r15d
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_symlink_name]
    xor edx, edx
    syscall
    test rax, rax
    jns .symlink_unlinked
    neg eax
    mov r15d, eax
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.symlink_unlinked:
    mov r15d, 46
    mov [abs flashkv_test_stage], r15d

    ; A directory occupying a canonical manifest name is non-regular.
    mov r15d, 37
    mov [abs flashkv_test_stage], r15d
    mov eax, SYS_mkdirat
    mov edi, r12d
    lea rsi, [abs manifest_directory_name]
    mov edx, 0o700
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov r15d, 38
    mov [abs flashkv_test_stage], r15d
    mov eax, 8
    mov edi, r12d
    xor esi, esi
    xor edx, edx
    syscall
    ; Keep all injected syscall failures disabled for this real filesystem case.
    mov dword [abs file_hook_mode], 0
    mov dword [abs io_hook_mode], 0
    mov dword [abs recovery_hook_mode], 0
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, -22                    ; non-regular candidate
    je .directory_rejected
    test rax, rax
    js .directory_errno
    mov r15d, 39
    mov [abs flashkv_test_stage], r15d
    jmp .fail_cleanup_file
.directory_errno:
    mov [abs flashkv_test_diag_value], rax
    neg eax
    add eax, 128                 ; expose errno in process exit status
    mov [abs flashkv_test_stage], eax
    jmp .fail_cleanup_file
.directory_rejected:
    mov r15d, 40
    mov [abs flashkv_test_stage], r15d
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_directory_name]
    mov edx, AT_REMOVEDIR
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov r15d, 41
    mov [abs flashkv_test_stage], r15d

    ; An empty directory is a successful scan with zero candidates.
    mov eax, SYS_mkdirat
    mov edi, AT_FDCWD
    lea rsi, [abs empty_dir_path]
    mov edx, 0o700
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov r15d, 42
    mov [abs flashkv_test_stage], r15d
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs empty_dir_path]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov rbx, rax
    mov r15d, 43
    mov [abs flashkv_test_stage], r15d
    mov rdi, rbx
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    test rax, rax
    jz .empty_scan_ok
    mov [abs flashkv_test_diag_value], rax
    mov dword [abs flashkv_test_stage], 96
    jmp .fail_empty_dir
.empty_scan_ok:
    mov r15d, 44
    mov [abs flashkv_test_stage], r15d
    cmp qword [abs candidate_count], 0
    jne .fail_empty_dir
    mov rdi, rbx
    call flashkv_close
    test rax, rax
    jnz .fail_cleanup_file
    mov eax, SYS_unlinkat
    mov edi, AT_FDCWD
    lea rsi, [abs empty_dir_path]
    mov edx, AT_REMOVEDIR
    syscall
    test rax, rax
    js .fail_cleanup_file

    ; Re-read both records and both manifests after all scans: no bytes were
    ; rewritten, truncated, or replaced by recovery discovery.
    mov rdi, r13
    lea rsi, [abs record_scratch]
    xor edx, edx
    mov ecx, 8192
    call flashkv_record_load
    test rax, rax
    jnz .fail_cleanup_file
    lea rdi, [abs record_scratch]
    lea rsi, [abs record_metadata]
    call flashkv_record_matches
    test rax, rax
    jnz .fail_cleanup_file
    mov qword [abs record_metadata], 42
    mov qword [abs record_metadata + 56], 7
    mov rdi, r13
    lea rsi, [abs record_scratch]
    mov edx, 4096
    mov ecx, 8192
    call flashkv_record_load
    test rax, rax
    jnz .fail_cleanup_file
    lea rdi, [abs record_scratch]
    lea rsi, [abs record_metadata]
    call flashkv_record_matches
    test rax, rax
    jnz .fail_cleanup_file
    mov rdi, r12
    lea rsi, [abs manifest_final_name]
    lea rdx, [abs manifest_buffer]
    mov ecx, 4096
    call flashkv_manifest_load_at
    cmp rax, 152
    jne .fail_cleanup_file
    mov rdi, r12
    lea rsi, [abs manifest_mismatch_name]
    lea rdx, [abs manifest_buffer]
    mov ecx, 4096
    call flashkv_manifest_load_at
    cmp rax, 152
    jne .fail_cleanup_file

    ; The data extent is unchanged after read-only scans.
    mov eax, 5                       ; fstat(data_fd)
    mov edi, r13d
    lea rsi, [abs stat_buffer]
    syscall
    test rax, rax
    js .fail_cleanup_file
    cmp qword [abs stat_buffer + 48], 8192
    jne .fail_cleanup_file

    ; Candidate sorting is numeric, not lexical: 10, 2, 1 for one session.
    lea rdi, [abs candidate_sort_buffer]
    xor eax, eax
    mov ecx, 36
    rep stosq
    mov qword [abs candidate_sort_buffer + 64], 2
    mov qword [abs candidate_sort_buffer + 160], 10
    mov qword [abs candidate_sort_buffer + 256], 1
    lea rsi, [abs expected_session]
    lea rdi, [abs candidate_sort_buffer + 72]
    mov ecx, 16
    rep movsb
    lea rsi, [abs expected_session]
    lea rdi, [abs candidate_sort_buffer + 168]
    mov ecx, 16
    rep movsb
    lea rsi, [abs expected_session]
    lea rdi, [abs candidate_sort_buffer + 264]
    mov ecx, 16
    rep movsb
    lea rdi, [abs candidate_sort_buffer]
    mov esi, 3
    mov edx, 3
    call flashkv_recovery_sort_candidates
    cmp rax, 3
    jne .fail_cleanup_file
    cmp qword [abs candidate_sort_buffer + 64], 10
    jne .fail_cleanup_file
    cmp qword [abs candidate_sort_buffer + 160], 2
    jne .fail_cleanup_file
    cmp qword [abs candidate_sort_buffer + 256], 1
    jne .fail_cleanup_file
    ; Duplicate identity is ambiguous and must be rejected.
    mov rax, 10
    mov [abs candidate_sort_buffer + 160], rax
    lea rdi, [abs candidate_sort_buffer]
    mov esi, 3
    mov edx, 3
    call flashkv_recovery_sort_candidates
    cmp rax, -17
    jne .fail_cleanup_file

    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_final_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_mismatch_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_cleanup_file
    mov rdi, r13
    call flashkv_close
    test rax, rax
    jnz .fail_cleanup_file
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs recovery_file_name]
    xor edx, edx
    syscall
    test rax, rax
    js .fail_close_dir
    mov rdi, r12
    call flashkv_close
    test rax, rax
    jnz .fail
    xor edi, edi
    jmp .exit

.fail_empty_dir:
    mov rdi, rbx
    call flashkv_close
.fail_cleanup_file:
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_symlink_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_directory_name]
    mov edx, AT_REMOVEDIR
    syscall
    mov eax, SYS_unlinkat
    mov edi, AT_FDCWD
    lea rsi, [abs empty_dir_path]
    mov edx, AT_REMOVEDIR
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_final_name]
    xor edx, edx
    syscall
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs manifest_mismatch_name]
    xor edx, edx
    syscall
    mov rdi, r13
    call flashkv_close
    mov eax, SYS_unlinkat
    mov edi, r12d
    lea rsi, [abs recovery_file_name]
    xor edx, edx
    syscall
.fail_close_dir:
    mov rdi, r12
    call flashkv_close
    jmp .fail
.fail:
    mov edi, [abs flashkv_test_stage]
.exit:
    mov eax, SYS_exit
    syscall
    ud2

%ifdef FLASHKV_TEST_FILE_BACKEND_HOOKS
; mode 1 injects openat EACCES; mode 2 injects fstat EIO.
flashkv_file_backend_test_syscall:
    cmp dword [abs file_hook_mode], 1
    jne .fb_check_fstat
    cmp eax, 257
    jne .fb_real
    mov rax, -13
    ret
.fb_check_fstat:
    cmp dword [abs file_hook_mode], 2
    jne .fb_real
    cmp eax, 5
    jne .fb_real
    mov rax, -5
    ret
.fb_real:
    syscall
    ret
%endif

%ifdef FLASHKV_TEST_SYSCALL_HOOKS
; mode 3 fails first pread (manifest); mode 4 fails second (record).
flashkv_test_syscall:
    cmp eax, 17
    jne .io_real
    inc dword [abs io_hook_pread_count]
    cmp dword [abs io_hook_mode], 3
    jne .io_check_record
    mov rax, -5
    ret
.io_check_record:
    cmp dword [abs io_hook_mode], 4
    jne .io_real
    cmp dword [abs io_hook_pread_count], 2
    jne .io_real
    mov rax, -5
    ret
.io_real:
    syscall
    ret
%endif

%ifdef FLASHKV_TEST_RECOVERY_HOOKS
; Mode 1 injects one EINTR then executes the real syscall; mode 2 injects EIO.
flashkv_recovery_test_syscall:
    cmp dword [abs recovery_hook_mode], 1
    jne .hook_check_eio
    cmp dword [abs recovery_hook_attempts], 0
    jne .hook_real
    inc dword [abs recovery_hook_attempts]
    mov rax, -4
    ret
.hook_check_eio:
    cmp dword [abs recovery_hook_mode], 2
    jne .hook_real
    mov rax, -5
    ret
.hook_real:
    syscall
    ret
%endif

SECTION .rodata
tmp_directory: db "/tmp", 0
recovery_file_name: db "flashkv-recovery-verify-test.bin", 0
manifest_temp_name: db "flashkv-recovery-manifest-a.tmp", 0
manifest_temp_name2: db "flashkv-recovery-manifest-b.tmp", 0
manifest_final_name: db "s-00112233445566778899aabbccddeeff-g-000000000000002a.mf1", 0
manifest_mismatch_name: db "s-00112233445566778899aabbccddeeff-g-000000000000002b.mf1", 0
manifest_symlink_name: db "s-ffeeddccbbaa99887766554433221100-g-0000000000000001.mf1", 0
manifest_directory_name: db "s-ffeeddccbbaa99887766554433221100-g-0000000000000002.mf1", 0
empty_dir_path: db "/tmp/flashkv-recovery-empty-test-dir", 0
recovery_payload: db "KV!!"
canonical_name:
    db "s-00112233445566778899aabbccddeeff-g-000000000000002a.mf1"
uppercase_name:
    db "s-00112233445566778899AABBCCDDEEFF-g-000000000000002a.mf1"
zero_generation_name:
    db "s-00112233445566778899aabbccddeeff-g-0000000000000000.mf1"
bad_suffix_name:
    db "s-00112233445566778899aabbccddeeff-g-000000000000002a.mfx"
expected_session:
    db 0x00,0x11,0x22,0x33,0x44,0x55,0x66,0x77
    db 0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff
expected_dirent_name: db "abc",0
unrelated_name: db "notes.txt",0

SECTION .bss align=4096
record_buffer: resb 4096
align 4
flashkv_manifest_test_phase: resd 1
flashkv_test_stage: resd 1
flashkv_test_vr_bitmap_ptr: resq 1
flashkv_test_vr_last_slot: resq 1
flashkv_test_vr_last_bitmap: resd 1
flashkv_test_publish_errno: resq 1
flashkv_test_publish_phase: resd 1
flashkv_test_diag_value: resq 1
record_scratch: resb 4096
manifest_buffer: resb 4096
bitmap_buffer: resb 8
getdents_buffer: resb 4096
candidate_buffer: resb 4 * 96
candidate_sort_buffer: resb 3 * 96
scan_config: resq 14
candidate_count: resq 1
stat_buffer: resb 144

SECTION .data
align 8
record_metadata:
    dq 42
    db 0x00,0x11,0x22,0x33,0x44,0x55,0x66,0x77
    db 0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff
    times 32 db 0x4c
    dq 7
manifest_metadata:
    dq 42
    db 0x00,0x11,0x22,0x33,0x44,0x55,0x66,0x77
    db 0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff
    times 32 db 0x4c
    dd 1
    dd 1
    dq 4
entry_one:
    dq 7
    dq 1
    dd 4
    dd 0
entry_second:
    dq 8
    dq 0
    dd 4
    dd 0
entries_duplicate_slot:
    dq 7
    dq 1
    dd 4
    dd 0
    dq 8
    dq 1
    dd 4
    dd 0
entry_out_of_range:
    dq 7
    dq 2
    dd 4
    dd 0
align 8
recovery_hook_mode: dd 0
recovery_hook_attempts: dd 0
file_hook_mode: dd 0
io_hook_mode: dd 0
io_hook_pread_count: dd 0
identity: times 24 db 0
valid_dirent:
    dq 1
    dq 0
    dw 24
    db 8
    db "abc",0
    times 1 db 0
oversized_dirent:
    dq 1
    dq 0
    dw 25
    db 8
    db "abc",0
    times 1 db 0
unterminated_dirent:
    dq 1
    dq 0
    dw 24
    db 8
    db "abcd",0x7f
