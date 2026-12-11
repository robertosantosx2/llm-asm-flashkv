; End-to-end allocation-ledger -> record-store -> manifest -> read-only recovery test.
; Two sessions, multiple committed generations, and aborted reservations must
; never reuse slots or damage an older committed snapshot.
BITS 64
DEFAULT REL
GLOBAL _start

GLOBAL flashkv_test_syscall
GLOBAL flashkv_allocation_test_syscall

EXTERN flashkv_writer_lock_at
EXTERN flashkv_writer_unlock
EXTERN flashkv_open_regular_at
EXTERN flashkv_close
EXTERN flashkv_generation_reserve_at
EXTERN flashkv_generation_reserve_existing_at
EXTERN flashkv_generation_validate_at
EXTERN flashkv_slot_reserve_append
EXTERN flashkv_record_build
EXTERN flashkv_record_commit
EXTERN flashkv_record_load
EXTERN flashkv_record_matches
EXTERN flashkv_manifest_build
EXTERN flashkv_manifest_publish_at
EXTERN flashkv_manifest_load_at
EXTERN flashkv_recovery_scan
EXTERN flashkv_recovery_sort_candidates

%define SYS_openat   257
%define SYS_unlinkat 263
%define SYS_mkdirat  258
%define SYS_getpid    39
%define SYS_fstat      5
%define SYS_exit      60
%define AT_FDCWD    -100
%define AT_REMOVEDIR 0x200
%define O_RDONLY      0
%define O_RDWR        2
%define O_CREAT     0x40
%define O_EXCL      0x80
%define O_DIRECTORY 0x10000
%define EIO             5
%define ENOENT          2
%define EBADMSG        74
%define ENODATA        61
%define EUCLEAN       117
%define FILE_LIMIT 65536
%define MAX_SLOTS 16
%define MANIFEST_BYTES 152

SECTION .text
_start:
    ; Create a private PID-scoped fixture directory under /tmp.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [abs tmp_dir]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov rbx, rax
    mov [abs parent_fd], rbx

    mov eax, SYS_getpid
    syscall
    test rax, rax
    js .fail_parent
    lea rdi, [abs test_dir_name + 25]
    mov ecx, 8
.pid_hex:
    xor edx, edx
    mov esi, 16
    div rsi
    mov r8, rax
    mov al, dl
    cmp al, 9
    ja .pid_alpha
    add al, '0'
    jmp .pid_store
.pid_alpha:
    add al, 'a' - 10
.pid_store:
    mov [rdi], al
    mov rax, r8
    dec rdi
    loop .pid_hex

    mov eax, SYS_mkdirat
    mov edi, ebx
    lea rsi, [abs test_dir_name]
    mov edx, 0o700
    syscall
    test rax, rax
    js .fail_parent
    mov eax, SYS_openat
    mov edi, ebx
    lea rsi, [abs test_dir_name]
    mov edx, O_RDONLY | O_DIRECTORY
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail_remove_dir
    mov r12, rax
    mov [abs dir_fd], r12
    mov dword [abs test_stage], 1

    ; Global writer lock and managed data file.
    mov rdi, r12
    lea rsi, [abs lock_name]
    call flashkv_writer_lock_at
    test rax, rax
    js .fail_dir
    mov r13, rax
    mov [abs lock_fd], r13
    mov dword [abs test_stage], 2

    mov rdi, r12
    lea rsi, [abs data_name]
    mov edx, O_RDWR | O_CREAT | O_EXCL
    mov ecx, 0o600
    call flashkv_open_regular_at
    test rax, rax
    js .fail_unlock
    mov r14, rax
    mov [abs data_fd], r14
    ; Persist the newly created managed data-file directory entry.
    mov eax, 74
    mov edi, r12d
    syscall
    test rax, rax
    js .fail_data
    mov dword [abs test_stage], 3

    mov dword [abs test_stage], 10
    ; Commit session A generation 1 into slot 0.
    lea rax, [abs session_a]
    mov [abs txn_session_ptr], rax
    lea rax, [abs payload_a1]
    mov [abs txn_payload_ptr], rax
    lea rax, [abs temp_a1]
    mov [abs txn_temp_ptr], rax
    lea rax, [abs final_a1]
    mov [abs txn_final_ptr], rax
    mov qword [abs txn_logical_id], 0
    mov qword [abs txn_existing], 0
    call commit_snapshot
    test rax, rax
    jnz .fail_data
    cmp qword [abs txn_generation], 1
    jne .fail_data
    cmp qword [abs txn_slot], 0
    jne .fail_data
    mov rax, [abs txn_slot]
    mov [abs slot_a1], rax

    mov dword [abs test_stage], 11
    ; Commit independent session B generation 1 into slot 1.
    lea rax, [abs session_b]
    mov [abs txn_session_ptr], rax
    lea rax, [abs payload_b1]
    mov [abs txn_payload_ptr], rax
    lea rax, [abs temp_b1]
    mov [abs txn_temp_ptr], rax
    lea rax, [abs final_b1]
    mov [abs txn_final_ptr], rax
    mov qword [abs txn_logical_id], 0
    mov qword [abs txn_existing], 0
    call commit_snapshot
    test rax, rax
    jnz .fail_data
    cmp qword [abs txn_generation], 1
    jne .fail_data
    cmp qword [abs txn_slot], 1
    jne .fail_data
    mov rax, [abs txn_slot]
    mov [abs slot_b1], rax

    mov dword [abs test_stage], 12
    ; Commit session A generation 2 into slot 2.
    lea rax, [abs session_a]
    mov [abs txn_session_ptr], rax
    lea rax, [abs payload_a2]
    mov [abs txn_payload_ptr], rax
    lea rax, [abs temp_a2]
    mov [abs txn_temp_ptr], rax
    lea rax, [abs final_a2]
    mov [abs txn_final_ptr], rax
    mov qword [abs txn_logical_id], 0
    mov qword [abs txn_existing], 1
    call commit_snapshot
    test rax, rax
    jnz .fail_data
    cmp qword [abs txn_generation], 2
    jne .fail_data
    cmp qword [abs txn_slot], 2
    jne .fail_data
    mov rax, [abs txn_slot]
    mov [abs slot_a2], rax

    mov dword [abs test_stage], 13
    ; An aborted park consumes session A generation 3 and physical slot 3.
    mov rdi, r12
    lea rsi, [abs session_a]
    lea rdx, [abs generation_out]
    call flashkv_generation_reserve_existing_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation_out], 3
    jne .fail_data
    mov rdi, r14
    mov esi, 1
    mov edx, MAX_SLOTS
    mov ecx, FILE_LIMIT
    lea r8, [abs slot_out]
    lea r9, [abs count_out]
    call flashkv_slot_reserve_append
    test rax, rax
    jnz .fail_data
    cmp qword [abs slot_out], 3
    jne .fail_data
    mov rax, [abs slot_out]
    mov [abs aborted_slot], rax
    ; Deliberately do not build/write a record or publish a manifest.

    mov dword [abs test_stage], 141
    ; A second aborted park consumes generation 4, but its slot reservation
    ; fails after ftruncate. Distinct failure stages identify the exact check.
    mov rdi, r12
    lea rsi, [abs session_a]
    lea rdx, [abs generation_out]
    call flashkv_generation_reserve_existing_at
    test rax, rax
    jnz .fail_data
    mov dword [abs test_stage], 142
    cmp qword [abs generation_out], 4
    jne .fail_data
    mov rax, 0xaaaaaaaaaaaaaaaa
    mov [abs slot_out], rax
    mov rax, 0xbbbbbbbbbbbbbbbb
    mov [abs count_out], rax
    mov qword [abs fault_syscall], 75
    mov qword [abs fault_kind], 2
    mov dword [abs test_stage], 143
    mov rdi, r14
    mov esi, 1
    mov edx, MAX_SLOTS
    mov ecx, FILE_LIMIT
    lea r8, [abs slot_out]
    lea r9, [abs count_out]
    call flashkv_slot_reserve_append
    mov dword [abs test_stage], 144
    cmp rax, -EIO
    jne .fail_data
    mov dword [abs test_stage], 145
    mov rax, 0xaaaaaaaaaaaaaaaa
    cmp [abs slot_out], rax
    jne .fail_data
    mov dword [abs test_stage], 146
    mov rax, 0xbbbbbbbbbbbbbbbb
    cmp [abs count_out], rax
    jne .fail_data
    mov dword [abs test_stage], 14
    mov qword [abs txn_abort_seen], 1

    ; Failed reservation never leads to a record write: abandoned slots
    ; remain invalid cache misses. Distinguish each failed assertion.
    mov dword [abs test_stage], 147
    mov rdi, r14
    lea rsi, [abs record_scratch]
    mov edx, 3 * 4096
    mov ecx, FILE_LIMIT
    call flashkv_record_load
    cmp rax, -EBADMSG
    jne .fail_data
    mov dword [abs test_stage], 148
    mov rdi, r14
    lea rsi, [abs record_scratch]
    mov edx, 4 * 4096
    mov ecx, FILE_LIMIT
    call flashkv_record_load
    cmp rax, -EBADMSG
    jne .fail_data
    ; Slot 5 is the next high-water slot, not yet inside the file extent:
    ; an exact read therefore reports EOF (-ENODATA), also a cache miss.
    mov dword [abs test_stage], 149
    mov rdi, r14
    lea rsi, [abs record_scratch]
    mov edx, 5 * 4096
    mov ecx, FILE_LIMIT
    call flashkv_record_load
    cmp rax, -ENODATA
    jne .fail_data
    mov dword [abs test_stage], 14

    mov dword [abs test_stage], 15
    ; A later retry consumes generation 5 and slot 5, never reusing 3 or 4.
    mov rdi, r12
    lea rsi, [abs session_a]
    lea rdx, [abs generation_out]
    call flashkv_generation_reserve_existing_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation_out], 5
    jne .fail_data
    mov rdi, r14
    mov esi, 1
    mov edx, MAX_SLOTS
    mov ecx, FILE_LIMIT
    lea r8, [abs slot_out]
    lea r9, [abs count_out]
    call flashkv_slot_reserve_append
    test rax, rax
    jnz .fail_data
    cmp qword [abs slot_out], 5
    jne .fail_data

    ; Verify all earlier committed records byte-for-byte by identity and payload.
    mov qword [abs verify_generation], 1
    mov qword [abs verify_slot], 0
    lea rax, [abs session_a]
    mov [abs verify_session_ptr], rax
    lea rax, [abs payload_a1]
    mov [abs verify_payload_ptr], rax
    call verify_snapshot
    test rax, rax
    jnz .fail_data

    mov qword [abs verify_generation], 1
    mov qword [abs verify_slot], 1
    lea rax, [abs session_b]
    mov [abs verify_session_ptr], rax
    lea rax, [abs payload_b1]
    mov [abs verify_payload_ptr], rax
    call verify_snapshot
    test rax, rax
    jnz .fail_data

    mov qword [abs verify_generation], 2
    mov qword [abs verify_slot], 2
    lea rax, [abs session_a]
    mov [abs verify_session_ptr], rax
    lea rax, [abs payload_a2]
    mov [abs verify_payload_ptr], rax
    call verify_snapshot
    test rax, rax
    jnz .fail_data

    mov dword [abs test_stage], 16
    ; Save the data-file extent, then run the read-only scanner.
    mov eax, SYS_fstat
    mov edi, r14d
    lea rsi, [abs stat_buf]
    syscall
    test rax, rax
    js .fail_data
    mov rax, [abs stat_buf + 48]
    mov [abs extent_before_scan], rax

    mov qword [abs scan_config + 0], 0
    mov [abs scan_config + 0], r14
    mov qword [abs scan_config + 8], MAX_SLOTS
    mov qword [abs scan_config + 16], FILE_LIMIT
    lea rax, [abs getdents_buffer]
    mov [abs scan_config + 24], rax
    mov qword [abs scan_config + 32], 4096
    lea rax, [abs manifest_buffer]
    mov [abs scan_config + 40], rax
    mov qword [abs scan_config + 48], 4096
    lea rax, [abs identity_scratch]
    mov [abs scan_config + 56], rax
    lea rax, [abs record_scratch]
    mov [abs scan_config + 64], rax
    lea rax, [abs bitmap_buffer]
    mov [abs scan_config + 72], rax
    mov qword [abs scan_config + 80], 8
    lea rax, [abs candidate_array]
    mov [abs scan_config + 88], rax
    mov qword [abs scan_config + 96], 4
    lea rax, [abs candidate_count]
    mov [abs scan_config + 104], rax
    mov rdi, r12
    lea rsi, [abs scan_config]
    call flashkv_recovery_scan
    cmp rax, 3
    jne .fail_data
    cmp qword [abs candidate_count], 3
    jne .fail_data

    mov dword [abs test_stage], 171
    ; Sort by session then unsigned generation descending: A2, A1, B1.
    lea rdi, [abs candidate_array]
    mov esi, 3
    mov edx, 4
    call flashkv_recovery_sort_candidates
    cmp rax, 3
    jne .fail_data
    mov rax, [abs candidate_array + 64]
    cmp rax, 2
    je .sorted_newest_ok
    ; Encode the unexpected generation in the process exit status for CI diagnosis.
    and eax, 0xff
    add eax, 180
    mov [abs test_stage], eax
    jmp .fail_data
.sorted_newest_ok:
    mov dword [abs test_stage], 172
    mov dword [abs test_stage], 173
    cmp qword [abs candidate_array + 96 + 64], 1
    jne .fail_data
    mov dword [abs test_stage], 174
    cmp qword [abs candidate_array + 192 + 64], 1
    jne .fail_data
    mov dword [abs test_stage], 175
    lea rsi, [abs session_a]
    lea rdi, [abs candidate_array + 72]
    mov ecx, 16
    cld
    repe cmpsb
    jne .fail_data
    mov dword [abs test_stage], 176
    lea rsi, [abs session_a]
    lea rdi, [abs candidate_array + 96 + 72]
    mov ecx, 16
    cld
    repe cmpsb
    jne .fail_data
    mov dword [abs test_stage], 177
    lea rsi, [abs session_b]
    lea rdi, [abs candidate_array + 192 + 72]
    mov ecx, 16
    cld
    repe cmpsb
    jne .fail_data
    mov dword [abs test_stage], 178
    cmp qword [abs candidate_array + 88], MANIFEST_BYTES
    jne .fail_data
    mov dword [abs test_stage], 179
    cmp qword [abs candidate_array + 96 + 88], MANIFEST_BYTES
    jne .fail_data
    mov dword [abs test_stage], 180
    cmp qword [abs candidate_array + 192 + 88], MANIFEST_BYTES
    jne .fail_data
    mov dword [abs test_stage], 18

    mov dword [abs test_stage], 18
    ; No manifest was published for aborted A generations 3, 4 or 5.
    mov rdi, r12
    lea rsi, [abs final_a3]
    lea rdx, [abs manifest_buffer]
    mov ecx, 4096
    call flashkv_manifest_load_at
    cmp rax, -ENOENT
    jne .fail_data

    mov dword [abs test_stage], 19
    ; The scanner did not mutate the data-file extent; journal state is checked below.
    mov eax, SYS_fstat
    mov edi, r14d
    lea rsi, [abs stat_buf]
    syscall
    test rax, rax
    js .fail_data
    mov rax, [abs stat_buf + 48]
    cmp rax, [abs extent_before_scan]
    jne .fail_data

    ; Verify the scanner left both generation journals byte-length stable.
    mov rdi, r12
    lea rsi, [abs journal_a]
    xor edx, edx
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov eax, SYS_fstat
    mov edi, r15d
    lea rsi, [abs stat_buf]
    syscall
    test rax, rax
    js .fail_data_close
    cmp qword [abs stat_buf + 48], 320
    jne .fail_data_close
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data

    mov rdi, r12
    lea rsi, [abs journal_b]
    xor edx, edx
    xor ecx, ecx
    call flashkv_open_regular_at
    test rax, rax
    js .fail_data
    mov r15, rax
    mov eax, SYS_fstat
    mov edi, r15d
    lea rsi, [abs stat_buf]
    syscall
    test rax, rax
    js .fail_data_close
    cmp qword [abs stat_buf + 48], 64
    jne .fail_data_close
    mov rdi, r15
    call flashkv_close
    test rax, rax
    jnz .fail_data

    mov rdi, r12
    lea rsi, [abs session_a]
    lea rdx, [abs generation_out]
    call flashkv_generation_validate_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation_out], 5
    jne .fail_data
    mov rdi, r12
    lea rsi, [abs session_b]
    lea rdx, [abs generation_out]
    call flashkv_generation_validate_at
    test rax, rax
    jnz .fail_data
    cmp qword [abs generation_out], 1
    jne .fail_data

    mov dword [abs test_stage], 20
    ; Re-read the three committed records after scanning.
    mov qword [abs verify_generation], 1
    mov qword [abs verify_slot], 0
    lea rax, [abs session_a]
    mov [abs verify_session_ptr], rax
    lea rax, [abs payload_a1]
    mov [abs verify_payload_ptr], rax
    call verify_snapshot
    test rax, rax
    jnz .fail_data
    mov qword [abs verify_generation], 1
    mov qword [abs verify_slot], 1
    lea rax, [abs session_b]
    mov [abs verify_session_ptr], rax
    lea rax, [abs payload_b1]
    mov [abs verify_payload_ptr], rax
    call verify_snapshot
    test rax, rax
    jnz .fail_data
    mov qword [abs verify_generation], 2
    mov qword [abs verify_slot], 2
    lea rax, [abs session_a]
    mov [abs verify_session_ptr], rax
    lea rax, [abs payload_a2]
    mov [abs verify_payload_ptr], rax
    call verify_snapshot
    test rax, rax
    jnz .fail_data

    mov dword [abs test_stage], 21
    cmp qword [abs post_abort_data_pwrite_count], 0
    jne .fail_data
    ; Release the lock before unlinking its permanent test fixture inode.
    mov rdi, r13
    call flashkv_writer_unlock
    test rax, rax
    jnz .fail_data_unlocked
    mov qword [abs lock_fd], -1
    mov rdi, r14
    call flashkv_close
    test rax, rax
    jnz .fail_dir
    mov qword [abs data_fd], -1

    ; Remove only the test-owned files.
    mov rdi, r12
    lea rsi, [abs data_name]
    call unlink_fixture
    test rax, rax
    jnz .fail_dir
    mov rdi, r12
    lea rsi, [abs lock_name]
    call unlink_fixture
    test rax, rax
    jnz .fail_dir
    mov rdi, r12
    lea rsi, [abs journal_a]
    call unlink_fixture
    test rax, rax
    jnz .fail_dir
    mov rdi, r12
    lea rsi, [abs journal_b]
    call unlink_fixture
    test rax, rax
    jnz .fail_dir
    mov rdi, r12
    lea rsi, [abs final_a1]
    call unlink_fixture
    test rax, rax
    jnz .fail_dir
    mov rdi, r12
    lea rsi, [abs final_b1]
    call unlink_fixture
    test rax, rax
    jnz .fail_dir
    mov rdi, r12
    lea rsi, [abs final_a2]
    call unlink_fixture
    test rax, rax
    jnz .fail_dir
    mov rdi, r12
    call flashkv_close
    test rax, rax
    jnz .fail
    mov eax, SYS_unlinkat
    mov edi, [abs parent_fd]
    lea rsi, [abs test_dir_name]
    mov edx, AT_REMOVEDIR
    syscall
    test rax, rax
    js .fail
    mov rdi, [abs parent_fd]
    call flashkv_close
    test rax, rax
    jnz .fail
    xor edi, edi
    jmp .exit

.fail_data_close:
    mov rdi, r15
    call flashkv_close
.fail_data:
    mov rdi, [abs data_fd]
    test rdi, rdi
    js .fail_unlock
    call flashkv_close
    mov qword [abs data_fd], -1
.fail_unlock:
    mov rdi, [abs lock_fd]
    test rdi, rdi
    js .fail_dir
    call flashkv_writer_unlock
    mov qword [abs lock_fd], -1
.fail_data_unlocked:
.fail_dir:
    mov rdi, [abs dir_fd]
    test rdi, rdi
    js .fail_remove_dir
    ; Best-effort cleanup; every name is a fixed fixture basename.
    mov rdi, [abs dir_fd]
    lea rsi, [abs data_name]
    call unlink_fixture
    mov rdi, [abs dir_fd]
    lea rsi, [abs lock_name]
    call unlink_fixture
    mov rdi, [abs dir_fd]
    lea rsi, [abs journal_a]
    call unlink_fixture
    mov rdi, [abs dir_fd]
    lea rsi, [abs journal_b]
    call unlink_fixture
    mov rdi, [abs dir_fd]
    lea rsi, [abs final_a1]
    call unlink_fixture
    mov rdi, [abs dir_fd]
    lea rsi, [abs final_b1]
    call unlink_fixture
    mov rdi, [abs dir_fd]
    lea rsi, [abs final_a2]
    call unlink_fixture
    mov rdi, [abs dir_fd]
    call flashkv_close
    mov qword [abs dir_fd], -1
.fail_remove_dir:
    mov eax, SYS_unlinkat
    mov edi, [abs parent_fd]
    lea rsi, [abs test_dir_name]
    mov edx, AT_REMOVEDIR
    syscall
.fail_parent:
    mov rdi, [abs parent_fd]
    test rdi, rdi
    js .fail
    call flashkv_close
.fail:
    mov edi, [abs test_stage]
    test edi, edi
    jz .fail_default
    add edi, 40
    jmp .exit
.fail_default:
    mov edi, 1
.exit:
    mov eax, SYS_exit
    syscall
    ud2

; commit_snapshot uses the current txn_* globals and commits one complete
; generation: durable generation -> append-only slot -> record commit/readback
; -> canonical manifest build -> atomic no-replace publication.
commit_snapshot:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [abs dir_fd]
    mov r13, [abs data_fd]

    mov rdi, r12
    mov rsi, [abs txn_session_ptr]
    lea rdx, [abs txn_generation]
    cmp qword [abs txn_existing], 0
    jne .cs_reserve_existing
    call flashkv_generation_reserve_at
    jmp .cs_generation_reserved
.cs_reserve_existing:
    call flashkv_generation_reserve_existing_at
.cs_generation_reserved:
    test rax, rax
    js .cs_return

    mov rdi, r13
    mov esi, 1
    mov edx, MAX_SLOTS
    mov ecx, FILE_LIMIT
    lea r8, [abs txn_slot]
    lea r9, [abs txn_count]
    call flashkv_slot_reserve_append
    test rax, rax
    js .cs_return
    cmp qword [abs txn_count], 1
    jne .cs_bad
    mov rax, [abs txn_slot]
    shl rax, 12
    mov [abs txn_offset], rax

    ; Build record metadata.
    mov rax, [abs txn_generation]
    mov [abs record_metadata], rax
    mov rsi, [abs txn_session_ptr]
    lea rdi, [abs record_metadata + 8]
    mov ecx, 16
    cld
    rep movsb
    lea rsi, [abs model_fingerprint]
    lea rdi, [abs record_metadata + 24]
    mov ecx, 32
    cld
    rep movsb
    mov rax, [abs txn_logical_id]
    mov [abs record_metadata + 56], rax

    lea rdi, [abs record_buffer]
    mov rsi, [abs txn_payload_ptr]
    mov edx, 4
    lea rcx, [abs record_metadata]
    call flashkv_record_build
    test rax, rax
    js .cs_return

    mov rdi, r13
    lea rsi, [abs record_buffer]
    mov rdx, [abs txn_offset]
    mov ecx, FILE_LIMIT
    call flashkv_record_commit
    test rax, rax
    js .cs_return

    mov rdi, r13
    lea rsi, [abs record_scratch]
    mov rdx, [abs txn_offset]
    mov ecx, FILE_LIMIT
    call flashkv_record_load
    test rax, rax
    js .cs_return
    lea rdi, [abs record_scratch]
    lea rsi, [abs record_metadata]
    call flashkv_record_matches
    test rax, rax
    js .cs_return
    mov rax, [abs txn_payload_ptr]
    mov eax, [rax]
    cmp eax, [abs record_scratch + 128]
    jne .cs_bad

    ; Build the matching one-entry manifest inventory.
    mov rax, [abs txn_generation]
    mov [abs manifest_metadata], rax
    mov rsi, [abs txn_session_ptr]
    lea rdi, [abs manifest_metadata + 8]
    mov ecx, 16
    cld
    rep movsb
    lea rsi, [abs model_fingerprint]
    lea rdi, [abs manifest_metadata + 24]
    mov ecx, 32
    cld
    rep movsb
    mov dword [abs manifest_metadata + 56], 1
    mov dword [abs manifest_metadata + 60], 1
    mov qword [abs manifest_metadata + 64], 4

    mov rax, [abs txn_logical_id]
    mov [abs manifest_entry], rax
    mov rax, [abs txn_slot]
    mov [abs manifest_entry + 8], rax
    mov dword [abs manifest_entry + 16], 4
    mov dword [abs manifest_entry + 20], 0
    lea rdi, [abs manifest_buffer]
    mov esi, 4096
    lea rdx, [abs manifest_metadata]
    lea rcx, [abs manifest_entry]
    mov r8d, 1
    call flashkv_manifest_build
    cmp rax, MANIFEST_BYTES
    jne .cs_bad

    mov rdi, r12
    mov rsi, [abs txn_temp_ptr]
    mov rdx, [abs txn_final_ptr]
    lea rcx, [abs manifest_buffer]
    mov r8d, MANIFEST_BYTES
    call flashkv_manifest_publish_at
.cs_return:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.cs_bad:
    mov rax, -EUCLEAN
    jmp .cs_return

; verify_snapshot uses verify_* globals and checks both the record identity and
; the exact four-byte payload, not merely a successful read.
verify_snapshot:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, [abs data_fd]
    mov rax, [abs verify_generation]
    mov [abs record_metadata], rax
    mov rsi, [abs verify_session_ptr]
    lea rdi, [abs record_metadata + 8]
    mov ecx, 16
    cld
    rep movsb
    lea rsi, [abs model_fingerprint]
    lea rdi, [abs record_metadata + 24]
    mov ecx, 32
    cld
    rep movsb
    mov qword [abs record_metadata + 56], 0

    mov rax, [abs verify_slot]
    shl rax, 12
    mov rdi, r12
    lea rsi, [abs record_scratch]
    mov rdx, rax
    mov ecx, FILE_LIMIT
    call flashkv_record_load
    test rax, rax
    js .vs_return
    lea rdi, [abs record_scratch]
    lea rsi, [abs record_metadata]
    call flashkv_record_matches
    test rax, rax
    js .vs_return
    mov rax, [abs verify_payload_ptr]
    mov eax, [rax]
    cmp eax, [abs record_scratch + 128]
    jne .vs_bad
    xor eax, eax
.vs_return:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.vs_bad:
    mov rax, -EUCLEAN
    jmp .vs_return

; unlink_fixture(dirfd=rdi, basename=rsi) -> 0 or -errno.
unlink_fixture:
    mov eax, SYS_unlinkat
    xor edx, edx
    syscall
    ret

; Shared one-shot test hook. fault_kind=2 injects EIO once; all other calls
; execute the real syscall. The hook is compiled only in this test executable.
flashkv_allocation_test_syscall:
flashkv_test_syscall:
    ; After a failed reservation, count data-file pwrite calls. Journal appends
    ; are allowed; record-store writes to the data file are not.
    cmp     qword [abs txn_abort_seen], 1
    jne     .txn_fault_check
    cmp     rax, 18                 ; SYS_pwrite64
    jne     .txn_fault_check
    cmp     rdi, [abs data_fd]
    jne     .txn_fault_check
    inc     qword [abs post_abort_data_pwrite_count]
.txn_fault_check:
    cmp     rax, [abs fault_syscall]
    jne     .txn_real
    cmp     qword [abs fault_kind], 2
    jne     .txn_real
    mov     qword [abs fault_kind], 0
    mov     rax, -EIO
    ret
.txn_real:
    syscall
    ret

SECTION .rodata
tmp_dir: db ".", 0
lock_name: db "flashkv-writer.lock", 0
data_name: db "kv.data", 0
journal_a: db "g-000102030405060708090a0b0c0d0e0f.log", 0
journal_b: db "g-f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff.log", 0
temp_a1: db "txn-a1.tmp", 0
temp_b1: db "txn-b1.tmp", 0
temp_a2: db "txn-a2.tmp", 0
final_a1: db "s-000102030405060708090a0b0c0d0e0f-g-0000000000000001.mf1", 0
final_b1: db "s-f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff-g-0000000000000001.mf1", 0
final_a2: db "s-000102030405060708090a0b0c0d0e0f-g-0000000000000002.mf1", 0
final_a3: db "s-000102030405060708090a0b0c0d0e0f-g-0000000000000003.mf1", 0
payload_a1: db "A001"
payload_a2: db "A002"
payload_b1: db "B001"
model_fingerprint: times 32 db 0x5a
session_a: db 0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07
           db 0x08,0x09,0x0a,0x0b,0x0c,0x0d,0x0e,0x0f
session_b: db 0xf0,0xf1,0xf2,0xf3,0xf4,0xf5,0xf6,0xf7
           db 0xf8,0xf9,0xfa,0xfb,0xfc,0xfd,0xfe,0xff

SECTION .data
test_dir_name: db "flashkv-alloc-txn-", "00000000", 0

SECTION .bss align=4096
align 8
parent_fd: resq 1
dir_fd: resq 1
lock_fd: resq 1
data_fd: resq 1
txn_session_ptr: resq 1
txn_payload_ptr: resq 1
txn_temp_ptr: resq 1
txn_final_ptr: resq 1
txn_logical_id: resq 1
txn_existing: resq 1
txn_generation: resq 1
txn_slot: resq 1
txn_count: resq 1
txn_offset: resq 1
slot_a1: resq 1
slot_b1: resq 1
slot_a2: resq 1
aborted_slot: resq 1
generation_out: resq 1
slot_out: resq 1
count_out: resq 1
fault_syscall: resq 1
fault_kind: resq 1
verify_generation: resq 1
verify_slot: resq 1
verify_session_ptr: resq 1
verify_payload_ptr: resq 1
extent_before_scan: resq 1
candidate_count: resq 1
test_stage: resd 1
txn_abort_seen: resq 1
post_abort_data_pwrite_count: resq 1
stat_buf: resb 144
record_buffer: resb 4096
record_scratch: resb 4096
manifest_buffer: resb 4096
manifest_entry: resb 24
manifest_metadata: resb 72
record_metadata: resb 64
getdents_buffer: resb 4096
identity_scratch: resb 24
bitmap_buffer: resb 8
candidate_array: resb 4 * 96
scan_config: resq 14
