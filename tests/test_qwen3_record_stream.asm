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
    jne .fail1
    lea rdi,[rel record_a]
    call flashkv_record_validate
    test rax,rax
    jnz .fail2
    cmp qword [rel record_a+16],9
    jne .fail3
    cmp qword [rel record_a+72],700
    jne .fail4
    cmp dword [rel record_a+80],PAYLOAD
    jne .fail5
    lea rsi,[rel stream]
    lea rdi,[rel record_a+128]
    mov ecx,PAYLOAD
    repe cmpsb
    jne .fail6
    lea rdi,[rel record_b]
    lea rsi,[rel stream]
    mov edx,3973
    mov ecx,1
    lea r8,[rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax,5
    jne .fail7
    lea rdi,[rel record_b]
    call flashkv_record_validate
    test rax,rax
    jnz .fail8
    cmp qword [rel record_b+72],701
    jne .fail9
    cmp dword [rel record_b+80],5
    jne .fail10
    lea rsi,[rel stream+PAYLOAD]
    lea rdi,[rel record_b+128]
    mov ecx,5
    repe cmpsb
    jne .fail11
    cmp byte [rel record_b+133],0
    jne .fail12
    lea rdi,[rel record_b]
    lea rsi,[rel stream]
    mov edx,3973
    mov ecx,2
    lea r8,[rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax,-22
    jne .fail13
    mov qword [rel metadata+56],-1
    lea rdi,[rel record_b]
    lea rsi,[rel stream]
    mov edx,3973
    mov ecx,1
    lea r8,[rel metadata]
    call flashkv_qwen3_stream_build_record
    cmp rax,-75
    jne .fail14
    xor edi,edi
    jmp .exit
.fail1:
    mov edi,1
    jmp .exit
.fail2:
    mov edi,2
    jmp .exit
.fail3:
    mov edi,3
    jmp .exit
.fail4:
    mov edi,4
    jmp .exit
.fail5:
    mov edi,5
    jmp .exit
.fail6:
    mov edi,6
    jmp .exit
.fail7:
    mov edi,7
    jmp .exit
.fail8:
    mov edi,8
    jmp .exit
.fail9:
    mov edi,9
    jmp .exit
.fail10:
    mov edi,10
    jmp .exit
.fail11:
    mov edi,11
    jmp .exit
.fail12:
    mov edi,12
    jmp .exit
.fail13:
    mov edi,13
    jmp .exit
.fail14:
    mov edi,14
    jmp .exit
.fail:
    mov edi,255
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
