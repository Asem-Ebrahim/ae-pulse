; knock: asks a web service on this machine whether it is healthy.
;
;   knock PORT [PATH]
;
; Ends with 0 if the answer is 2xx or 3xx, 1 if it is anything else or does not
; come within 3 seconds, and 2 if it was called in a wrong way.
;
; It talks to the Linux kernel directly and needs no C library, so it also runs in
; an empty container image, where curl and even a shell are missing.

BITS 64
DEFAULT REL

SYS_read         equ 0
SYS_write        equ 1
SYS_rt_sigaction equ 13
SYS_alarm        equ 37
SYS_socket       equ 41
SYS_connect      equ 42
SYS_sendto       equ 44
SYS_exit         equ 60

AF_INET          equ 2
SOCK_STREAM      equ 1
SIGALRM          equ 14
SA_RESTORER      equ 0x04000000
MSG_NOSIGNAL     equ 0x4000
SECONDS          equ 3
MAX_PATH         equ 1024

section .rodata
usage:      db "Usage: knock PORT [PATH]", 10
usage_len   equ $ - usage
get:        db "GET "
get_len     equ $ - get
rest:       db " HTTP/1.1", 13, 10, "Host: localhost", 13, 10
            db "User-Agent: knock", 13, 10, "Connection: close", 13, 10, 13, 10
rest_len    equ $ - rest
slash:      db "/", 0

section .data
; struct sigaction as the kernel wants it: handler, flags, restorer, mask
on_alarm:   dq unhealthy, SA_RESTORER, unhealthy, 0
; struct sockaddr_in: 127.0.0.1, the port is filled in later
address:    dw AF_INET, 0
            db 127, 0, 0, 1
            dq 0

section .bss
request:    resb get_len + MAX_PATH + rest_len
answer:     resb 16

section .text
global _start

_start:
    mov     rax, [rsp]              ; argc
    cmp     rax, 2
    jb      wrong
    cmp     rax, 3
    ja      wrong

    ; The port, from text to a number between 1 and 65535.
    mov     rsi, [rsp + 16]
    xor     eax, eax
.digit:
    movzx   ecx, byte [rsi]
    test    ecx, ecx
    jz      .number
    sub     ecx, '0'
    cmp     ecx, 9
    ja      wrong
    imul    eax, eax, 10
    add     eax, ecx
    cmp     eax, 65535
    ja      wrong
    inc     rsi
    jmp     .digit
.number:
    test    eax, eax                ; also catches an empty text
    jz      wrong
    xchg    al, ah                  ; the network sends the high byte first
    mov     [address + 2], ax

    ; The path is "/" unless one is given. It has to start with a slash.
    lea     rbx, [slash]
    cmp     qword [rsp], 3
    jne     .build
    mov     rbx, [rsp + 24]
    cmp     byte [rbx], '/'
    jne     wrong

.build:
    lea     rdi, [request]
    lea     rsi, [get]
    mov     ecx, get_len
    rep movsb
    mov     ecx, MAX_PATH
.path:
    mov     al, [rbx]
    test    al, al
    jz      .ending
    cmp     al, ' '                 ; spaces and line breaks could add headers
    jbe     wrong
    stosb
    inc     rbx
    dec     ecx
    jnz     .path
    jmp     wrong
.ending:
    lea     rsi, [rest]
    mov     ecx, rest_len
    rep movsb
    lea     rax, [request]
    sub     rdi, rax
    mov     r13, rdi                ; length of the request

    ; One alarm covers everything, so an answer that drips in slowly fails as well.
    mov     eax, SYS_rt_sigaction
    mov     edi, SIGALRM
    lea     rsi, [on_alarm]
    xor     edx, edx
    mov     r10d, 8
    syscall
    mov     eax, SYS_alarm
    mov     edi, SECONDS
    syscall

    mov     eax, SYS_socket
    mov     edi, AF_INET
    mov     esi, SOCK_STREAM
    xor     edx, edx
    syscall
    test    eax, eax
    js      unhealthy
    mov     r12d, eax

    mov     eax, SYS_connect
    mov     edi, r12d
    lea     rsi, [address]
    mov     edx, 16
    syscall
    test    rax, rax
    js      unhealthy

    lea     r14, [request]
.send:
    mov     eax, SYS_sendto
    mov     edi, r12d
    mov     rsi, r14
    mov     rdx, r13
    mov     r10d, MSG_NOSIGNAL
    xor     r8d, r8d
    xor     r9d, r9d
    syscall
    test    rax, rax
    jle     unhealthy
    add     r14, rax
    sub     r13, rax
    jnz     .send

    ; "HTTP/1.1 200" are the only 12 bytes that matter.
    xor     r13d, r13d
.receive:
    xor     eax, eax                ; SYS_read
    mov     edi, r12d
    lea     rsi, [answer]
    add     rsi, r13
    mov     edx, 12
    sub     edx, r13d
    syscall
    test    rax, rax
    jle     unhealthy
    add     r13, rax
    cmp     r13, 12
    jb      .receive

    mov     rax, "HTTP/1."
    mov     rcx, [answer]
    shl     rcx, 8                  ; leaves out the eighth byte, the minor version
    shl     rax, 8
    cmp     rax, rcx
    jne     unhealthy
    cmp     byte [answer + 8], ' '
    jne     unhealthy
    mov     al, [answer + 9]
    sub     al, '2'                 ; 2xx and 3xx
    cmp     al, 1
    ja      unhealthy

    xor     edi, edi
    jmp     exit

unhealthy:
    mov     edi, 1
    jmp     exit

wrong:
    mov     eax, SYS_write
    mov     edi, 2
    lea     rsi, [usage]
    mov     edx, usage_len
    syscall
    mov     edi, 2
exit:
    mov     eax, SYS_exit
    syscall

section .note.GNU-stack noalloc noexec nowrite progbits
