; No-libc byte-exact Qwen3 canonical stream -> FlashKV record tests.
BITS 64
DEFAULT REL
GLOBAL _start
%include "asm/crc32c.asm"
%include "asm/block_record.asm"
%include "asm/qwen3_record_stream.asm"
%define PAYLOAD 3968
SECTION .text
_start:
    lea rdi,[rel stream]
    mov ecx,3973
    xor ebx,ebx
.fill:
    mov eax,ebx
    imul eax,29
    add eax,11
    mov [rdi+rbx],al
    inc ebx
    loop .fill
    mov qword [rel metadata],9
    lea rsi,[rel session]
    lea rdi,[rel metadata+8]
    mov ecx,16
    cld
    rep movsb
    lea rsi,[rel fingerprint]
    lea rdi,[rel metadata+24]
    mov ecx,32
    rep movsb
    mov qword [rel metadata+56],700
    lea rdi,[rel record_a]
    lea rsi,[rel stream]
    mov edx,3973
    xor ecx,ecx
    lea r8,[rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax,PAYLOAD
    jne .fail
    lea rdi,[rel record_a]
    call flashkv_record_validate
    test rax,rax
    jnz .fail
    cmp qword [rel record_a+16],9
    jne .fail
    cmp qword [rel record_a+72],700
    jne .fail
    cmp dword [rel record_a+80],PAYLOAD
    jne .fail
    lea rsi,[rel stream]
    lea rdi,[rel record_a+128]
    mov ecx,PAYLOAD
    repe cmpsb
    jne .fail
    lea rdi,[rel record_b]
    lea rsi,[rel stream]
    mov edx,3973
    mov ecx,1
    lea r8,[rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax,5
    jne .fail
    lea rdi,[rel record_b]
    call flashkv_record_validate
    test rax,rax
    jnz .fail
    cmp qword [rel record_b+72],701
    jne .fail
    cmp dword [rel record_b+80],5
    jne .fail
    lea rsi,[rel stream+PAYLOAD]
    lea rdi,[rel record_b+128]
    mov ecx,5
    repe cmpsb
    jne .fail
    cmp byte [rel record_b+133],0
    jne .fail
    lea rdi,[rel record_b]
    lea rsi,[rel stream]
    mov edx,3973
    mov ecx,2
    lea r8,[rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax,-22
    jne .fail
    mov qword [rel metadata+56],-1
    lea rdi,[rel record_b]
    lea rsi,[rel stream]
    mov edx,3973
    mov ecx,1
    lea r8,[rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax,-75
    jne .fail
    xor edi,edi
    jmp .exit
.fail:
    mov edi,1
.exit:
    mov eax,60
    syscall
    ud2
SECTION .rodata
session: times 16 db 0x31
fingerprint: times 32 db 0x7c
SECTION .data
metadata: times 8 dq 0
SECTION .bss align=4096
stream: resb 3973
record_a: resb 4096
record_b: resb 4096
