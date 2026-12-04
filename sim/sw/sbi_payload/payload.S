/* T4 gate: an S-mode payload for OpenSBI fw_dynamic, no MMU (satp Bare).
 *
 * Loaded at 0x8000_0000 (the kernel's slot in the D54 layout) and entered
 * by OpenSBI in S-mode with a0 = hartid, a1 = DTB. It exercises, in order:
 *   1. SBI DBCN console (EID "DBCN", FID 2 write_byte)  -> banner
 *   2. a misaligned lw, which this core traps and OpenSBI must emulate in
 *      M through an MPRV load of S memory (and `sbi_get_insn`)
 *   3. rdtime (direct if OpenSBI set mcounteren.TM, else emulated)
 *   4. three SBI TIME set_timer -> STIP -> S timer interrupt round trips
 * and prints "T4-OK" and parks in a one-instruction loop (the sim stops
 * there). Any unexpected S trap prints "T4-FAIL c=<scause>" and parks.
 */
    .option norvc
    .section .text.init, "ax"
    .global _start
_start:
    la      sp, stack_top
    la      t0, s_trap
    csrw    stvec, t0
    la      a0, msg_banner
    call    puts

    /* 2. misaligned load: word at buf+1 = 0x44332211's neighbours */
    la      t0, mis_buf
    lw      s0, 1(t0)
    li      t1, 0x55443322
    bne     s0, t1, fail_mis
    la      a0, msg_mis
    call    puts

    /* 3. time */
    rdtime  s1
    rdtime  s2
    bltu    s2, s1, fail_time
    la      a0, msg_time
    call    puts

    /* 4. timer ticks */
    li      s3, 0                       /* ticks taken */
    li      t0, (1 << 5)                /* sie.STIE */
    csrs    sie, t0
    call    arm_timer
    csrsi   sstatus, 2                  /* SIE */
1:  wfi
    li      t0, 3
    blt     s3, t0, 1b
    csrci   sstatus, 2
    la      a0, msg_ok
    call    puts
park:
    j       park

fail_mis:
    la      a0, msg_fmis
    call    puts
    j       park
fail_time:
    la      a0, msg_ftime
    call    puts
    j       park

/* sbi_set_timer(time + 200000): 4 ms at the 50 MHz timebase */
arm_timer:
    rdtime  a0
    li      t0, 200000
    add     a0, a0, t0
    li      a1, 0                       /* RV32: upper half */
    sltu    t0, a0, t0                  /* carry if the add wrapped */
    rdtimeh a1
    add     a1, a1, t0
    li      a7, 0x54494D45              /* "TIME" */
    li      a6, 0
    ecall
    ret

    .align 2
s_trap:
    addi    sp, sp, -16
    sw      ra, 0(sp)
    sw      a0, 4(sp)
    sw      a1, 8(sp)
    sw      a7, 12(sp)
    csrr    t0, scause
    li      t1, 0x80000005              /* S timer interrupt */
    bne     t0, t1, unexpected
    addi    s3, s3, 1
    li      a0, 'T'
    call    putc
    li      a0, '0'
    add     a0, a0, s3
    call    putc
    li      a0, ' '
    call    putc
    li      t0, 3
    blt     s3, t0, 2f
    li      a0, -1                      /* last tick: disarm (time = max) */
    li      a1, -1
    li      a7, 0x54494D45
    li      a6, 0
    ecall
    j       3f
2:  call    arm_timer                   /* clears STIP and re-arms */
3:  lw      ra, 0(sp)
    lw      a0, 4(sp)
    lw      a1, 8(sp)
    lw      a7, 12(sp)
    addi    sp, sp, 16
    sret
unexpected:
    la      a0, msg_fail
    call    puts
    csrr    a0, scause
    call    puthex
    li      a0, '\n'
    call    putc
    j       park

/* putc(a0): SBI DBCN write_byte */
putc:
    li      a7, 0x4442434E
    li      a6, 2
    ecall
    ret

/* puts(a0 = NUL-terminated string) */
puts:
    addi    sp, sp, -8
    sw      ra, 0(sp)
    sw      s0, 4(sp)
    mv      s0, a0
1:  lbu     a0, 0(s0)
    beqz    a0, 2f
    call    putc
    addi    s0, s0, 1
    j       1b
2:  lw      ra, 0(sp)
    lw      s0, 4(sp)
    addi    sp, sp, 8
    ret

/* puthex(a0): 8 hex digits */
puthex:
    addi    sp, sp, -12
    sw      ra, 0(sp)
    sw      s0, 4(sp)
    sw      s1, 8(sp)
    mv      s0, a0
    li      s1, 8
1:  srli    a0, s0, 28
    slli    s0, s0, 4
    li      t0, 10
    blt     a0, t0, 2f
    addi    a0, a0, 'a' - 10 - '0'
2:  addi    a0, a0, '0'
    call    putc
    addi    s1, s1, -1
    bnez    s1, 1b
    lw      ra, 0(sp)
    lw      s0, 4(sp)
    lw      s1, 8(sp)
    addi    sp, sp, 12
    ret

    .section .data
    .align 4
mis_buf:    .byte 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88
msg_banner: .asciz "\nT4 payload: S-mode under OpenSBI\n"
msg_mis:    .asciz "misaligned lw emulated\n"
msg_time:   .asciz "rdtime ok\nticks: "
msg_ok:     .asciz "\nT4-OK\n"
msg_fmis:   .asciz "T4-FAIL misaligned\n"
msg_ftime:  .asciz "T4-FAIL time\n"
msg_fail:   .asciz "\nT4-FAIL c="
    .align 4
    .space 2048
stack_top:
