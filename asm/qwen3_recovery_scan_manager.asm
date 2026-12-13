; Fail-closed Qwen3 recovery orchestration over the generic verified scanner.
;
; Manager workspace is the existing 112-byte flashkv_recovery_scan workspace
; followed by:
;   +112 metadata_staging[224]
;   +120 metadata_staging_capacity (must be >=224)
;
; flashkv_recovery_scan_qwen3(rdi=trusted_dirfd,rsi=manager_workspace[128])
; -> candidate count only if every generic candidate has its manifest and
;    records reloaded/reverified and its canonical Qwen3 metadata sidecar gate
;    succeeds. Any candidate failure resets candidate_count_out to zero.
;
; The scanner's 112-byte ABI is unchanged. This API is read-only and does not
; activate a session or publish runtime state.
BITS 64
DEFAULT REL
%ifdef FLASHKV_MODULAR_BUILD
EXTERN flashkv_recovery_scan
EXTERN flashkv_recovery_load_candidate
EXTERN flashkv_manifest_verify_records
EXTERN flashkv_qwen3_recovery_candidate_gate_at
EXTERN flashkv_qwen3_recovery_verify_tensor_coverage
%endif
GLOBAL flashkv_recovery_scan_qwen3

%define EINVAL 22
%define EOVERFLOW 75
%define EBADMSG 74
%define MANIFEST_HEADER 128
%define DESC_BYTES 96
%define MANIFEST_NAME_BYTES 57
%define META_BYTES 224

SECTION .text
flashkv_recovery_scan_qwen3:
    test rdi, rdi
    js .invalid
    test rsi, rsi
    jz .invalid
    cmp qword [rsi + 104], 0
    je .invalid
    cmp qword [rsi + 112], 0
    je .invalid_workspace
    cmp qword [rsi + 120], META_BYTES
    jb .invalid_workspace

    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                  ; align stack before SysV calls
    mov r12, rdi                ; trusted directory fd
    mov r13, rsi                ; extended manager workspace

    ; The generic scanner validates canonical manifests and all KV records.
    mov rdi, r12
    mov rsi, r13                ; first 112 bytes retain the existing ABI
    call flashkv_recovery_scan
    test rax, rax
    js .return
    mov r14, rax                ; immutable candidate count
    xor r15d, r15d              ; candidate index

.candidate_loop:
    cmp r15, r14
    jae .success

    ; Locate the current 96-byte descriptor with checked arithmetic.
    imul rax, r15, DESC_BYTES
    jo .overflow
    add rax, [r13 + 88]
    jc .overflow
    mov rbx, rax

    ; Reload the manifest and rebind its canonical filename to its header.
    mov rdi, r12
    mov rsi, rbx
    mov edx, MANIFEST_NAME_BYTES
    mov rcx, [r13 + 40]
    mov r8, [r13 + 48]
    mov r9, [r13 + 56]
    call flashkv_recovery_load_candidate
    test rax, rax
    js .candidate_error
    cmp rax, MANIFEST_HEADER
    jb .bad_manifest
    mov rbp, rax                ; exact validated manifest length

    ; Reverify the complete record inventory after reloading the manifest.
    ; This closes the scan-to-manager gap for mutable/corrupted backing data.
    sub rsp, 16
    mov rax, [r13 + 72]
    mov [rsp], rax
    mov rax, [r13 + 80]
    mov [rsp + 8], rax
    mov rdi, [r13 + 0]
    mov rsi, [r13 + 40]
    mov rdx, rbp
    mov rcx, [r13 + 8]
    mov r8, [r13 + 16]
    mov r9, [r13 + 64]
    call flashkv_manifest_verify_records
    add rsp, 16
    test rax, rax
    js .candidate_error

    ; Mandatory Qwen3 metadata gate. The helper derives the sidecar basename
    ; from the candidate identity and binds it to this validated manifest.
    mov rdi, r12
    mov rsi, rbx
    mov rdx, [r13 + 40]
    mov rcx, [r13 + 112]
    call flashkv_qwen3_recovery_candidate_gate_at
    test rax, rax
    jnz .candidate_error

    ; The validated metadata now supplies exact Qwen3 geometry. Require the
    ; manifest inventory to cover the full canonical K-then-V byte stream.
    mov rdi, [r13 + 40]
    mov rsi, rbp
    mov rdx, [r13 + 112]
    call flashkv_qwen3_recovery_verify_tensor_coverage
    test rax, rax
    jnz .candidate_error

    inc r15
    jmp .candidate_loop

.success:
    mov rax, r14
    jmp .return

.bad_manifest:
    mov rax, -EBADMSG
.candidate_error:
    mov rbp, rax
    mov rax, [r13 + 104]
    mov qword [rax], 0           ; invalidate the entire result, never filter
    mov rax, rbp
    jmp .return

.overflow:
    mov rax, -EOVERFLOW
    jmp .candidate_error

.return:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

.invalid_workspace:
    mov rax, [rsi + 104]
    mov qword [rax], 0
.invalid:
    mov rax, -EINVAL
    ret
