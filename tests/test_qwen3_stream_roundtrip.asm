; File-backed Qwen3 canonical stream -> FlashKV record/manifest roundtrip.
; No libc. Exercises generation + append-only slots + record commit/readback +
; byte-exact reconstruction + manifest publication/load on an isolated fixture.
BITS 64
DEFAULT REL
GLOBAL _start

%include "asm/file_backend.asm"
%include "asm/file_io.asm"
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/slotmap.asm"
%include "asm/block_index.asm"
%include "asm/record_store.asm"
%include "asm/session_manifest.asm"
%include "asm/session_manifest_io.asm"
%include "asm/allocation_ledger.asm"
%include "asm/qwen3_record_stream.asm"

%define AT_FDCWD       -100
%define O_RDONLY       0
%define O_RDWR         2
%define O_DIRECTORY    0x10000
%define O_CLOEXEC      0x80000
%define MODE_0700      448
%define SYS_openat     257
%define SYS_mkdirat    258
%define SYS_unlinkat   263
%define SYS_getpid      39
%define AT_REMOVEDIR  0x200
%define FILE_LIMIT    65536
%define MAX_SLOTS        16
%define STREAM_BYTES   3973
%define PAYLOAD_BYTES  3968
%define MANIFEST_BYTES  176

SECTION .text
_start:
    mov qword [rel parent_fd], -1
    mov qword [rel dir_fd], -1
    mov qword [rel lock_fd], -1
    mov qword [rel data_fd], -1

    ; Build a PID-unique fixture directory name.
    mov eax, SYS_getpid
    syscall
    test rax, rax
    js .fail
    lea rdi, [rel fixture_name + 9]
    mov ecx, 8
    mov ebx, eax
.pid_hex:
    mov eax, ebx
    shr eax, 28
    and eax, 15
    cmp al, 9
    ja .pid_alpha
    add al, '0'
    jmp .pid_store
.pid_alpha:
    add al, 'a' - 10
.pid_store:
    mov [rdi], al
    inc rdi
    shl ebx, 4
    loop .pid_hex

    ; Open checkout directory, create fixture with mode 0700, then open it.
    mov eax, SYS_openat
    mov edi, AT_FDCWD
    lea rsi, [rel dot_name]
    mov edx, O_RDONLY | O_DIRECTORY | O_CLOEXEC
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov [rel parent_fd], rax

    mov eax, SYS_mkdirat
    mov edi, [rel parent_fd]
    lea rsi, [rel fixture_name]
    mov edx, MODE_0700
    syscall
    test rax, rax
    js .fail

    mov eax, SYS_openat
    mov edi, [rel parent_fd]
    lea rsi, [rel fixture_name]
    mov edx, O_RDONLY | O_DIRECTORY | O_CLOEXEC
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail
    mov [rel dir_fd], rax

    ; Serialize all allocator and journal operations under the global lock.
    mov rdi, [rel dir_fd]
    lea rsi, [rel lock_name]
    call flashkv_writer_lock_at
    test rax, rax
    js .fail
    mov [rel lock_fd], rax

    ; Open the managed data file and reserve two append-only record slots.
    mov rdi, [rel dir_fd]
    lea rsi, [rel data_name]
    mov edx, O_RDWR | 0x40 | 0x80
    mov ecx, 384
    call flashkv_open_regular_at
    test rax, rax
    js .fail
    mov [rel data_fd], rax

    ; Durable generation reservation for this session.
    mov rdi, [rel dir_fd]
    lea rsi, [rel session_id]
    lea rdx, [rel generation]
    call flashkv_generation_reserve_at
    test rax, rax
    js .fail
    cmp qword [rel generation], 1
    jne .fail

    mov rdi, [rel data_fd]
    mov esi, 2
    mov edx, MAX_SLOTS
    mov ecx, FILE_LIMIT
    lea r8, [rel first_slot]
    lea r9, [rel slot_count]
    call flashkv_slot_reserve_append
    test rax, rax
    js .fail
    cmp qword [rel first_slot], 0
    jne .fail
    cmp qword [rel slot_count], 2
    jne .fail

    ; Deterministic canonical K-then-V byte stream (3973 bytes).
    lea rdi, [rel canonical_stream]
    xor ebx, ebx
.fill_stream:
    mov eax, ebx
    imul eax, 29
    add eax, 11
    mov [rdi + rbx], al
    inc ebx
    cmp ebx, STREAM_BYTES
    jb .fill_stream

    mov qword [rel metadata], 1
    lea rsi, [rel session_id]
    lea rdi, [rel metadata + 8]
    mov ecx, 16
    cld
    rep movsb
    lea rsi, [rel fingerprint]
    lea rdi, [rel metadata + 24]
    mov ecx, 32
    rep movsb
    mov qword [rel metadata + 56], 700

    ; Frame, durably commit, reload, identity-check and reconstruct block 0.
    lea rdi, [rel record_buffer]
    lea rsi, [rel canonical_stream]
    mov edx, STREAM_BYTES
    xor ecx, ecx
    lea r8, [rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax, PAYLOAD_BYTES
    jne .fail
    mov [rel payload0], eax

    mov rdi, [rel data_fd]
    lea rsi, [rel record_buffer]
    xor edx, edx
    mov ecx, FILE_LIMIT
    call flashkv_record_commit
    test rax, rax
    js .fail

    mov rdi, [rel data_fd]
    lea rsi, [rel record_scratch]
    xor edx, edx
    mov ecx, FILE_LIMIT
    call flashkv_record_load
    test rax, rax
    js .fail
    lea rdi, [rel record_scratch]
    lea rsi, [rel metadata]
    call flashkv_record_matches
    test rax, rax
    jnz .fail
    mov eax, [rel record_scratch + 80]
    cmp eax, dword [rel payload0]
    jne .fail
    lea rsi, [rel record_scratch + 128]
    lea rdi, [rel reconstructed]
    mov ecx, [rel payload0]
    cld
    rep movsb

    ; Frame, commit and read back the final five-byte tail as block 1.
    lea rdi, [rel record_buffer]
    lea rsi, [rel canonical_stream]
    mov edx, STREAM_BYTES
    mov ecx, 1
    lea r8, [rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax, 5
    jne .fail
    mov [rel payload1], eax

    mov rdi, [rel data_fd]
    lea rsi, [rel record_buffer]
    mov edx, 4096
    mov ecx, FILE_LIMIT
    call flashkv_record_commit
    test rax, rax
    js .fail

    mov rdi, [rel data_fd]
    lea rsi, [rel record_scratch]
    mov edx, 4096
    mov ecx, FILE_LIMIT
    call flashkv_record_load
    test rax, rax
    js .fail

    mov qword [rel metadata + 56], 701
    lea rdi, [rel record_scratch]
    lea rsi, [rel metadata]
    call flashkv_record_matches
    test rax, rax
    jnz .fail
    mov eax, [rel record_scratch + 80]
    cmp eax, dword [rel payload1]
    jne .fail
    lea rsi, [rel record_scratch + 128]
    lea rdi, [rel reconstructed + PAYLOAD_BYTES]
    mov ecx, [rel payload1]
    rep movsb

    ; Byte-exact roundtrip: only verified record payloads enter staging.
    lea rsi, [rel canonical_stream]
    lea rdi, [rel reconstructed]
    mov ecx, STREAM_BYTES
    repe cmpsb
    jne .fail

    ; Build a two-entry manifest only after both records passed readback.
    mov qword [rel manifest_metadata], 1
    lea rsi, [rel session_id]
    lea rdi, [rel manifest_metadata + 8]
    mov ecx, 16
    rep movsb
    lea rsi, [rel fingerprint]
    lea rdi, [rel manifest_metadata + 24]
    mov ecx, 32
    rep movsb
    mov dword [rel manifest_metadata + 56], 1
    mov dword [rel manifest_metadata + 60], 1
    mov qword [rel manifest_metadata + 64], STREAM_BYTES

    mov qword [rel manifest_entries], 700
    mov rax, [rel first_slot]
    mov [rel manifest_entries + 8], rax
    mov eax, [rel payload0]
    mov [rel manifest_entries + 16], eax
    mov dword [rel manifest_entries + 20], 0

    mov qword [rel manifest_entries + 24], 701
    mov rax, [rel first_slot]
    inc rax
    mov [rel manifest_entries + 32], rax
    mov eax, [rel payload1]
    mov [rel manifest_entries + 40], eax
    mov dword [rel manifest_entries + 44], 0

    lea rdi, [rel manifest_buffer]
    mov esi, 4096
    lea rdx, [rel manifest_metadata]
    lea rcx, [rel manifest_entries]
    mov r8d, 2
    call flashkv_manifest_build
    cmp rax, MANIFEST_BYTES
    jne .fail
    mov [rel manifest_length], rax

    mov rdi, [rel dir_fd]
    lea rsi, [rel manifest_temp]
    lea rdx, [rel manifest_final]
    lea rcx, [rel manifest_buffer]
    mov r8, [rel manifest_length]
    call flashkv_manifest_publish_at
    test rax, rax
    js .fail

    mov rdi, [rel dir_fd]
    lea rsi, [rel manifest_final]
    lea rdx, [rel manifest_loaded]
    mov ecx, 4096
    call flashkv_manifest_load_at
    cmp rax, [rel manifest_length]
    jne .fail
    lea rsi, [rel manifest_buffer]
    lea rdi, [rel manifest_loaded]
    mov ecx, [rel manifest_length]
    repe cmpsb
    jne .fail

    ; Release the lock, close files, and remove only this test-owned fixture.
    mov rdi, [rel lock_fd]
    call flashkv_writer_unlock
    test rax, rax
    js .fail_after_unlock
    mov qword [rel lock_fd], -1

    mov rdi, [rel data_fd]
    call flashkv_close
    test rax, rax
    js .fail_cleanup
    mov qword [rel data_fd], -1

    mov rdi, [rel dir_fd]
    lea rsi, [rel data_name]
    call unlink_one
    mov rdi, [rel dir_fd]
    lea rsi, [rel lock_name]
    call unlink_one
    mov rdi, [rel dir_fd]
    lea rsi, [rel journal_name]
    call unlink_one
    mov rdi, [rel dir_fd]
    lea rsi, [rel manifest_final]
    call unlink_one

    mov rdi, [rel dir_fd]
    call flashkv_close
    mov qword [rel dir_fd], -1
    mov eax, SYS_unlinkat
    mov edi, [rel parent_fd]
    lea rsi, [rel fixture_name]
    mov edx, AT_REMOVEDIR
    syscall
    mov rdi, [rel parent_fd]
    call flashkv_close
    xor edi, edi
    jmp .exit

.fail:
    mov edi, 1
    jmp .cleanup
.fail_after_unlock:
    mov edi, 2
    jmp .cleanup
.fail_cleanup:
    mov edi, 3
.cleanup:
    mov [rel exit_code], edi
    cmp qword [rel data_fd], 0
    jl .cleanup_lock
    mov rdi, [rel data_fd]
    call flashkv_close
    mov qword [rel data_fd], -1
.cleanup_lock:
    cmp qword [rel lock_fd], 0
    jl .cleanup_files
    mov rdi, [rel lock_fd]
    call flashkv_writer_unlock
    mov qword [rel lock_fd], -1
.cleanup_files:
    cmp qword [rel dir_fd], 0
    jl .cleanup_parent
    mov rdi, [rel dir_fd]
    lea rsi, [rel data_name]
    call unlink_one
    mov rdi, [rel dir_fd]
    lea rsi, [rel lock_name]
    call unlink_one
    mov rdi, [rel dir_fd]
    lea rsi, [rel journal_name]
    call unlink_one
    mov rdi, [rel dir_fd]
    lea rsi, [rel manifest_temp]
    call unlink_one
    mov rdi, [rel dir_fd]
    lea rsi, [rel manifest_final]
    call unlink_one
    mov rdi, [rel dir_fd]
    call flashkv_close
    mov qword [rel dir_fd], -1
    mov eax, SYS_unlinkat
    mov edi, [rel parent_fd]
    lea rsi, [rel fixture_name]
    mov edx, AT_REMOVEDIR
    syscall
.cleanup_parent:
    cmp qword [rel parent_fd], 0
    jl .exit_saved
    mov rdi, [rel parent_fd]
    call flashkv_close
.exit_saved:
    mov edi, [rel exit_code]
.exit:
    mov eax, 60
    syscall
    ud2

unlink_one:
    mov eax, SYS_unlinkat
    xor edx, edx
    syscall
    ret

SECTION .rodata
dot_name: db ".",0
lock_name: db ".flashkv-writer.lock",0
data_name: db "kv.data",0
journal_name: db "g-000102030405060708090a0b0c0d0e0f.log",0
manifest_temp: db "qwen3-snapshot.tmp",0
manifest_final: db "s-000102030405060708090a0b0c0d0e0f-g-0000000000000001.mf1",0
session_id: db 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
fingerprint: times 32 db 0x7c
SECTION .data
fixture_name: db "qwen3-rt-00000000",0
SECTION .bss align=4096
align 8
parent_fd: resq 1
dir_fd: resq 1
lock_fd: resq 1
data_fd: resq 1
generation: resq 1
first_slot: resq 1
slot_count: resq 1
payload0: resq 1
payload1: resq 1
manifest_length: resq 1
exit_code: resd 1
metadata: resb 64
manifest_metadata: resb 72
manifest_entries: resb 48
record_buffer: resb 4096
record_scratch: resb 4096
manifest_buffer: resb 4096
manifest_loaded: resb 4096
canonical_stream: resb STREAM_BYTES
reconstructed: resb STREAM_BYTES
