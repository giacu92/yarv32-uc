/* CSR oracle -- machine CSR values and side effects.
 *
 * Each check loads its number into s11 first, so a failure leaves the
 * failing check number at D-mem 0x2004 next to the 0xBAD marker.
 *
 * Checks:
 *   1  misa == 0x4010_1105 on linux-soc: RV32 I + M + A + C + U, or
 *      0x4014_1105 with S (linux-mmu, S_MODE_EN = 1) (A implemented
 *      2026-11-22). Until 2026-12-04 this expected 0x...2105, which has
 *      bit 13 (N) where M (bit 12) belongs -- the oracle had enshrined the
 *      RTL's bug; OpenSBI's "Base ISA: rv32iacn" exposed it. The constants
 *      are now built from letters.
 *   2  mcycle advances between two reads.
 *   3  cycle (0xC00) tracks mcycle: read back-to-back, within 16 cycles.
 *   4  instret counts exactly: two reads 10 nops apart differ by 11 (the
 *      first csrr + 10 nops retired in between).
 *   5  instret == minstret shadow, same exactness.
 *   6  minstret/minstreth write suppresses the increment of the writing
 *      instruction (rv32mi-instret_overflow case 3): write -1 to both
 *      halves, one nop wraps the 64-bit counter to exactly 0.
 *   7  ... and the wrap carried into minstreth (case 4): reads 0.
 *   8  mcycleh is writable and reads back (and cycleh mirrors it).
 *   9  instreth mirrors minstreth.
 *  10  time advances, and tracks the CLINT mtime MMIO register at
 *      0x1001_BFF8 within 64 cycles (time is mtime, not a counter of its
 *      own).
 *  11  timeh == the CLINT mtime_hi MMIO register.
 *  12  csrr of an unimplemented CSR traps: mcause 2, mtval = the
 *      instruction word. satp (0x180) without S, hstatus (0x600) with S.
 *  13  csrw to a read-only CSR (cycle) traps, mcause 2.
 *  14  csrrs/csrrsi/csrrci with x0 / zimm 0 on a read-only CSR do NOT trap
 *      (they do not write).
 *  15  mhartid and the other machine information CSRs, and mstatush, read
 *      0 without trapping (mandatory; Linux and OpenSBI read mhartid).
 *  16  mtvec in VECTORED mode is WARL 64-byte aligned: BASE[5:2] reads 0
 *      (linux-mmu, 2026-12-04; makes the vectored target a concatenation).
 *      Direct mode keeps BASE[5:2] as written.
 *  17  a vectored machine software interrupt lands at BASE + 4*3 (the
 *      only check of vectored entry in the tree; the trap unit's
 *      VERILATOR assertion compares it against the adder form).
 *
 * Expected traps: s10 holds the count of traps the test is waiting for. The
 * handler accepts a trap only while s10 != 0, checks mcause == 2, stores
 * mtval in s9, steps mepc over the 4-byte instruction and returns. A trap
 * with s10 == 0 is a FAIL (marker 0xBAD, 0x2004 = 0xEEEE).
 *
 * Any trap the test does not expect lands in trap_handler, which writes
 * 0xBAD, so a missing CSR that traps is a FAIL rather than a hang.
 * Pass marker: 0x600D at D-mem 0x2000.
 */

    .section .text.init, "ax"

    .macro  CHECK n, reg, expect
    li      s11, \n
    li      t1, \expect
    bne     \reg, t1, bad
    .endm

    .globl _start
_start:
    li      s10, 0
    la      t0, trap_handler
    csrw    mtvec, t0

    /* ---- 1: misa ---- */
    csrr    a0, misa
    li      t1, (1<<30)|(1<<20)|(1<<18)|(1<<12)|(1<<8)|(1<<2)|1  /* with S */
    li      s11, 1
    beq     a0, t1, 1f
    CHECK   1, a0, (1<<30)|(1<<20)|(1<<12)|(1<<8)|(1<<2)|1  /* RV32 U M I C A */
1:  srli    s7, a0, 18           /* s7 = misa.S for the checks below */
    andi    s7, s7, 1

    /* ---- 2: mcycle advances ---- */
    csrr    a0, mcycle
    nop
    csrr    a1, mcycle
    li      s11, 2
    bgeu    a0, a1, bad

    /* ---- 3: cycle tracks mcycle ---- */
    csrr    a0, mcycle
    csrr    a1, cycle
    sub     a2, a1, a0
    li      s11, 3
    li      t1, 16
    bgeu    a2, t1, bad

    /* ---- 4: instret exact ---- */
    csrr    a0, instret
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    csrr    a1, instret
    sub     a2, a1, a0
    CHECK   4, a2, 11

    /* ---- 5: minstret exact ---- */
    csrr    a0, minstret
    nop
    nop
    nop
    csrr    a1, minstret
    sub     a2, a1, a0
    CHECK   5, a2, 4

    /* ---- 6/7: write suppresses the increment ---- */
    li      t0, 0xffffffff
    csrw    minstret, t0
    csrw    minstreth, t0
    nop
    csrr    a0, minstret
    CHECK   6, a0, 0
    csrr    a0, minstreth
    CHECK   7, a0, 0

    /* ---- 8: mcycleh writable, cycleh mirrors ---- */
    li      t0, 5
    csrw    mcycleh, t0
    csrw    mcycle, zero
    csrr    a0, mcycleh
    CHECK   8, a0, 5
    csrr    a0, cycleh
    CHECK   8, a0, 5

    /* ---- 9: instreth mirrors minstreth ---- */
    li      t0, 7
    csrw    minstreth, t0
    csrr    a0, instreth
    CHECK   9, a0, 7

    /* ---- 10: time advances and tracks mtime ---- */
    csrr    a0, time
    nop
    csrr    a1, time
    li      s11, 10
    bgeu    a0, a1, bad
    li      t2, 0x1001BFF8         /* CLINT mtime (linux-soc) */
    lw      a0, 0(t2)              /* mtime_lo */
    csrr    a1, time
    sub     a2, a1, a0
    li      t1, 64
    bgeu    a2, t1, bad

    /* ---- 11: timeh == mtime_hi ---- */
    lw      a0, 4(t2)              /* mtime_hi */
    csrr    a1, timeh
    CHECK   11, a1, 0
    bne     a0, a1, bad

    /* ---- 12: unimplemented CSR traps, mtval = instruction ---- */
    li      s10, 1
    li      s9, 0
    bnez    s7, 1f
trap12:
    csrr    a0, satp
    li      s11, 12
    bnez    s10, bad               /* no trap taken */
    /* .text is I-mem only (Harvard), so the word cannot be loaded; compare
     * against its encoding: csrr a0, satp = csrrs a0, 0x180, x0 */
    li      t1, 0x18002573
    bne     s9, t1, bad
    j       2f
1:  csrr    a0, hstatus            /* no hypervisor: still unimplemented */
    li      s11, 12
    bnez    s10, bad
    li      t1, 0x60002573         /* csrrs a0, 0x600, x0 */
    bne     s9, t1, bad
2:

    /* ---- 13: write to a read-only CSR traps ---- */
    li      s10, 1
    csrw    cycle, zero
    li      s11, 13
    bnez    s10, bad

    /* ---- 14: non-writing forms on a read-only CSR do not trap ---- */
    csrrs   a0, cycle, x0
    csrrsi  a0, instret, 0
    csrrci  a0, time, 0

    /* ---- 15: machine information CSRs and mstatush read 0 ---- */
    csrr    a0, mhartid
    CHECK   15, a0, 0
    csrr    a0, mvendorid
    CHECK   15, a0, 0
    csrr    a0, marchid
    CHECK   15, a0, 0
    csrr    a0, mimpid
    CHECK   15, a0, 0
    csrr    a0, 0xF15              /* mconfigptr */
    CHECK   15, a0, 0
    csrr    a0, 0x310              /* mstatush */
    CHECK   15, a0, 0

    /* ---- 16: mtvec vectored BASE is 64-byte aligned (WARL) ---- */
    li      s11, 16
    li      t0, 0x0000103D         /* BASE 0x103C, MODE vectored */
    csrw    mtvec, t0
    csrr    a0, mtvec
    li      t1, 0x00001001         /* BASE[5:2] cleared */
    bne     a0, t1, bad16
    li      t0, 0x0000103C         /* same BASE, direct mode */
    csrw    mtvec, t0
    csrr    a0, mtvec
    li      t1, 0x0000103C         /* kept as written */
    bne     a0, t1, bad16

    /* ---- 17: vectored MSI enters at BASE + 12 ---- */
    li      s11, 17
    li      s8, 0
    la      t0, vec_table
    ori     t0, t0, 1
    csrw    mtvec, t0
    li      t0, 0x8                /* mie.MSIE */
    csrw    mie, t0
    li      t2, 0x10010000         /* CLINT msip (linux-soc) */
    li      t0, 1
    sw      t0, 0(t2)
    csrsi   mstatus, 0x8           /* MIE: the interrupt is taken here */
    li      t0, 64                 /* or within a few cycles: the store */
1:  addi    t0, t0, -1             /* to msip is posted through the peri */
    bnez    t0, 1b                 /* bridge and mip samples it a cycle later */
    csrci   mstatus, 0x8
    csrw    mie, zero
    la      t0, trap_handler       /* back to the direct handler */
    csrw    mtvec, t0
    li      t1, 0xA5
    bne     s8, t1, bad

    /* ===== all checks passed ===== */
    li      t0, 0x2000
    li      t1, 0x600D
    sw      t1, 0(t0)
park:
    j       park

bad:
    li      t0, 0x2000
    li      t1, 0xBAD
    sw      t1, 0(t0)
    sw      s11, 4(t0)
    sw      a0, 8(t0)              /* last value read, for post-mortem */
    sw      a1, 12(t0)
badpark:
    j       badpark

bad16:
    la      t0, trap_handler       /* restore a direct handler first */
    csrw    mtvec, t0
    j       bad

    /* Vector table for check 17: 64-byte aligned, entry 3 = MSI. Every
     * other entry is a failure. */
    .align  6
    .option push
    .option norvc                  /* entries must be 4 bytes: BASE + 4*code */
vec_table:
    j       vec_bad                /* 0: sync exceptions */
    j       vec_bad                /* 1 */
    j       vec_bad                /* 2 */
    j       vec_msi                /* 3: MSI */
    j       vec_bad                /* 4 */
    j       vec_bad                /* 5 */
    j       vec_bad                /* 6 */
    j       vec_bad                /* 7: MTI */
    j       vec_bad                /* 8 */
    j       vec_bad                /* 9 */
    j       vec_bad                /* 10 */
    j       vec_bad                /* 11: MEI */
    .option pop
vec_msi:
    li      t2, 0x10010000
    sw      zero, 0(t2)            /* clear msip */
    csrr    t1, mcause
    li      t0, 0x80000003
    bne     t1, t0, vec_bad
    li      s8, 0xA5
    mret
vec_bad:
    csrw    mie, zero
    la      t0, trap_handler
    csrw    mtvec, t0
    j       bad

    .align  2
trap_handler:
    beqz    s10, unexpected
    csrr    t1, mcause
    li      t0, 2
    bne     t1, t0, unexpected
    csrr    s9, mtval
    addi    s10, s10, -1
    csrr    t1, mepc
    addi    t1, t1, 4
    csrw    mepc, t1
    mret
unexpected:
    li      t0, 0x2000
    li      t1, 0xBAD
    sw      t1, 0(t0)
    li      t1, 0xEEEE
    sw      t1, 4(t0)
th_park:
    j       th_park
