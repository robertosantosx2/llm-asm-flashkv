; Pure v1 session-state transition validator.
; No context layout, callbacks, storage side effects, or global mutable state.
;
; flashkv_session_transition(
;   rdi = current state (uint32),
;   rsi = requested next state (uint32),
;   rdx = transaction generation (uint64),
;   rcx = expected generation (uint64),
;   r8  = caller-owned uint32 output state
; ) -> 0 on an allowed transition; negative errno otherwise.
;
; The output is written only on success. Generation zero is invalid and a
; generation mismatch returns -ESTALE. Illegal state pairs return -EINVAL.
;
; State values are defined by SESSION_COORDINATOR_ABI.md:
; ACTIVE=1, QUIESCING=2, PARKING=3, VERIFYING=4,
; PARK_COMMITTING=5, PARKED=6, RESTORING=7, RESTORE_VERIFYING=8,
; PARK_BLOCKED=9, PARK_COMMIT_INDETERMINATE=10,
; RESTORE_PUBLISH_INDETERMINATE=11.

BITS 64
DEFAULT REL

GLOBAL flashkv_session_transition

%define EINVAL 22
%define ESTALE 116
%define SESSION_STATE_MIN 1
%define SESSION_STATE_MAX 11
%define SESSION_STATE_COUNT 11

SECTION .text
flashkv_session_transition:
    test    r8, r8
    jz      .invalid_output
    test    rdx, rdx
    jz      .invalid_generation
    cmp     rdx, rcx
    jne     .stale

    cmp     edi, SESSION_STATE_MIN
    jb      .invalid_state
    cmp     edi, SESSION_STATE_MAX
    ja      .invalid_state
    cmp     esi, SESSION_STATE_MIN
    jb      .invalid_state
    cmp     esi, SESSION_STATE_MAX
    ja      .invalid_state

    ; Row-major 11x11 matrix indexed by (current - 1, next - 1).
    mov     eax, edi
    dec     eax
    imul    eax, SESSION_STATE_COUNT
    mov     r10d, esi
    dec     r10d
    add     eax, r10d
    lea     r9, [rel flashkv_session_transition_matrix]
    cmp     byte [r9 + rax], 1
    jne     .invalid_edge

    mov     [r8], esi
    xor     eax, eax
    ret

.stale:
    mov     rax, -ESTALE
    ret
; Temporary distinct negative values identify which validation gate rejects.
.invalid_output:
    mov     rax, -EINVAL
    ret
.invalid_generation:
    mov     rax, -EINVAL
    ret
.invalid_state:
    mov     rax, -EINVAL
    ret
.invalid_edge:
    mov     rax, -EINVAL
    ret

SECTION .rodata
; Rows and columns follow the stable state numbering 1..11.
; Allowed:
; 1->2
; 2->1,3,9
; 3->1,4,9
; 4->1,5,9
; 5->6,9,10
; 6->7
; 7->6,8
; 8->1,6,11
; 9,10,11 are terminal in v1.
flashkv_session_transition_matrix:
    db 0,1,0,0,0,0,0,0,0,0,0
    db 1,0,1,0,0,0,0,0,1,0,0
    db 1,0,0,1,0,0,0,0,1,0,0
    db 1,0,0,0,1,0,0,0,1,0,0
    db 0,0,0,0,0,1,0,0,1,1,0
    db 0,0,0,0,0,0,1,0,0,0,0
    db 0,0,0,0,0,1,0,1,0,0,0
    db 1,0,0,0,0,1,0,0,0,0,1
    times 33 db 0
