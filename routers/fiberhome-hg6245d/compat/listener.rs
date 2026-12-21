#![feature(no_core, rustc_attrs)]
#![no_core]
#![no_main]
#![allow(internal_features)]

#[rustc_builtin_macro]
macro_rules! global_asm { () => {} }

global_asm!(r#"
.syntax unified
.arm
.arch armv7-a
.global _start
.type _start, %function

/* argv: listener A B C D PORT /absolute/request-handler */
_start:
    ldr r0, [sp]
    cmp r0, #7
    bne invalid
    add r4, sp, #4
    add r11, r4, #32              @ envp follows the argv terminator
    sub sp, sp, #32
    mov r8, #0
    mov r5, #0                    @ sockaddr IPv4 bytes in memory order
read_octet:
    add r8, r8, #1
    ldr r0, [r4, r8, lsl #2]
    bl number
    cmp r0, #255
    bhi invalid
    sub r1, r8, #1
    lsl r1, r1, #3
    orr r5, r5, r0, lsl r1
    cmp r8, #4
    blo read_octet
    cmp r5, #0
    beq invalid
    ldr r0, [r4, #20]
    bl number
    movw r1, #65535
    cmp r0, r1
    bhi invalid
    cmp r0, #1024
    blo invalid
    rev16 r0, r0
    mov r1, #2                    @ AF_INET
    strh r1, [sp]
    strh r0, [sp, #2]
    str r5, [sp, #4]
    mov r0, #0
    str r0, [sp, #8]
    str r0, [sp, #12]
    ldr r10, [r4, #24]

    mov r0, #2                    @ AF_INET, SOCK_STREAM, default protocol
    mov r1, #1
    mov r2, #0
    movw r7, #281                 @ socket
    svc #0
    cmp r0, #0
    blt failure
    mov r9, r0

    mov r0, #1
    str r0, [sp, #16]
    mov r0, r9
    mov r1, #1                    @ SOL_SOCKET
    mov r2, #2                    @ SO_REUSEADDR
    add r3, sp, #16
    mov r4, #4
    movw r7, #294                 @ setsockopt
    svc #0
    cmp r0, #0
    blt failure

    mov r0, r9
    mov r1, sp
    mov r2, #16
    movw r7, #282                 @ bind
    svc #0
    cmp r0, #0
    blt failure
    mov r0, r9
    mov r1, #8
    movw r7, #284                 @ listen
    svc #0
    cmp r0, #0
    blt failure

accept_request:
    mov r0, r9
    add r1, sp, #16              @ peer sockaddr_in
    add r2, sp, #12              @ socklen_t
    mov r3, #16
    str r3, [r2]
    movw r7, #285                 @ accept
    svc #0
    cmp r0, #0
    blt retry_accept
    mov r8, r0
    mov r7, #2                    @ fork
    svc #0
    cmp r0, #0
    beq child
    mov r6, r0
    mov r0, r8
    mov r7, #6                    @ close
    svc #0
    cmp r6, #0
    blt failure
wait_child:
    mov r0, r6
    mov r1, #0
    mov r2, #0
    mov r3, #0
    mov r7, #114                  @ wait4
    svc #0
    cmn r0, #4                    @ EINTR
    beq wait_child
    cmp r0, #0
    blt failure
    b accept_request
retry_accept:
    cmn r0, #4
    beq accept_request
    b failure

child:
    mov r0, r9
    mov r7, #6
    svc #0
    mov r0, r8
    mov r1, #0
    mov r7, #63                   @ dup2
    svc #0
    cmp r0, #0
    blt failure
    mov r0, r8
    mov r1, #1
    mov r7, #63
    svc #0
    cmp r0, #0
    blt failure
    cmp r8, #1
    ble set_request_deadline
    mov r0, r8
    mov r7, #6
    svc #0
set_request_deadline:
    mov r0, #0                    @ ITIMER_REAL (survives execve)
    str r0, [sp]
    str r0, [sp, #4]
    mov r1, #8
    str r1, [sp, #8]
    str r0, [sp, #12]
    mov r1, sp
    mov r2, #0
    mov r7, #104                  @ setitimer, ARM EABI
    svc #0
    cmp r0, #0
    blt failure
    ldr r5, [sp, #20]             @ peer IPv4 bytes, network order in memory
    adr r6, hex_digits
    add r1, sp, #16
    mov r4, #4
peer_octet:
    and r2, r5, #255
    lsr r3, r2, #4
    ldrb r3, [r6, r3]
    strb r3, [r1], #1
    and r2, r2, #15
    ldrb r3, [r6, r2]
    strb r3, [r1], #1
    lsr r5, r5, #8
    subs r4, r4, #1
    bne peer_octet
    mov r0, #0
    strb r0, [r1]
    str r10, [sp]
    add r1, sp, #16
    str r1, [sp, #4]             @ argv[1] is the actual socket peer, never an HTTP header
    str r0, [sp, #8]
    mov r0, r10
    mov r1, sp
    mov r2, r11
    mov r7, #11                   @ execve
    svc #0
    b failure

number:
    mov r1, r0
    mov r0, #0
    mov r3, #0
next_digit:
    ldrb r2, [r1], #1
    cmp r2, #0
    bne accumulate
    cmp r3, #0
    beq invalid
    bx lr
accumulate:
    sub r2, r2, #48
    cmp r2, #9
    bhi invalid
    add r3, r3, #1
    cmp r3, #5
    bhi invalid
    add r0, r0, r0, lsl #2
    add r0, r2, r0, lsl #1
    b next_digit

hex_digits:
    .ascii "0123456789abcdef"
    .align 2

invalid:
    mov r0, #2
    b quit
failure:
    mov r0, #1
quit:
    mov r7, #1
    svc #0
.size _start, .-_start
"#);

