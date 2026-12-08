/* PMP oracle -- M programs regions, U (and M) probe them.
 *
 * Needs PMP_N >= 4 entries and granularity G = 1 (8 bytes), the MCU
 * default (rv32_pkg::PMP_N / PMP_G). Spike co-sim: --pmpregions=4
 * --pmpgranularity=8 (sim/cosim/pmp).
 *
 * Each check loads its number into s11 first, so a failure leaves it at
 * D-mem 0x2004 next to the 0xBAD marker (mcause at 0x200C). Traps go to
 * trap_handler, which checks mcause against s10 (the cause the test is
 * waiting for, -1 = none), saves mstatus / mepc / mtval in s7 / s6 / s9 and
 * jumps to s8 IN M-MODE (no mret), so each U fragment is one trap long.
 *
 * Map (code in I-mem / data in D-mem; one space in Spike):
 *   0x0000-0x0BF7  all code, U fragments included
 *   0x0BF8         .text.edge: c.nop x3, then a 32-bit insn at 0x0BFE
 *   0x0C08         .text.deny: m_deny_fn (M may run it, U may not)
 *   0x2000         result marker; 0x2400 RW_A; 0x2800-0x28FF RO window;
 *                  0x2900 RW_B; 0x3800-0x3BFF locked TOR (phase B)
 *
 * Phase A entries (unlocked):
 *   e0  TOR   [0, 0x0C00)        X       U code
 *   e1  NAPOT 0x2800, 256 B      R       read-only window, overlaps e2
 *   e2  NAPOT 0x2000, 8 KiB      R W     U data
 *   e3  OFF
 * Phase B (M under lock):
 *   e1  NAPOT 0x2800, 256 B      L R     M may not store / execute there
 *   e2  OFF, pmpaddr2 = 0x3800   (lower bound of e3)
 *   e3  TOR   [0x3800, 0x3C00)   L R     locks pmpaddr2 too
 *
 * Checks:
 *   1  pmpaddr3 (OFF) written all ones reads 0xFFFFFFFE (G = 1: bit 0 reads
 *      0 in OFF / TOR); 4 entries exist.
 *   2  pmpcfg WARL: 0x72 (bits 6:5, W without R, A = NA4) reads 0x18
 *      (NAPOT, W dropped, 6:5 dropped).
 *   3  in NAPOT, pmpaddr3's bit 0 reads back as written (1).
 *   4  pmpcfg1 / pmpaddr8 (beyond PMP_N) read 0 and ignore writes; the
 *      phase A entries read back.
 *   5  M stores to the R-only window (an unlocked entry does not bind M).
 *   6  U: load + store in e2, load in e1 (lowest entry wins: e1 R-only).
 *   7  U store to e1 -> cause 7, mtval, mepc; memory unchanged (priority:
 *      e2 would allow it).
 *   8  U byte store to the last byte of e1 -> cause 7; memory unchanged.
 *   9  U store just past e1 (in e2) succeeds.
 *  10  U amoadd.w on e1 -> cause 7; memory and rd unchanged.
 *  11  U sc.w on e1 (no reservation) -> cause 7; rd unchanged.
 *  12  U lr.w on e1 reads.
 *  13  U load from code (e0: X only) -> cause 5; rd unchanged (a live load
 *      that completed on the bus must not write back).
 *  14  U load where no entry matches -> cause 5.
 *  15  mret into U at 0x0C08 (outside e0) -> cause 1, mepc = mtval = 0x0C08.
 *  16  U jumps to the 32-bit insn at 0x0BFE that straddles into 0x0C00 ->
 *      cause 1, mepc = 0x0BFE, mtval = 0x0C00.
 *  17  (MMIO) U store to GPIO OUT -> cause 7 and OUT unchanged; U load of
 *      GPIO VALUE -> cause 5.
 *  18  MPRV = 1, MPP = U: M loads with U's rights (e1 readable).
 *  19  ... and its store to e1 faults (cause 7, memory unchanged); the trap
 *      leaves MPRV = 1 and sets MPP = M.
 *  20  MPRV = 1, MPP = M: M stores to e1 again.
 *  21  MPRV = 1, MPP = U: a load where no entry matches faults, but M still
 *      FETCHES from 0x0C08 (MPRV is for loads and stores only).
 *  22  mret to U clears MPRV.
 *  23  phase B entries read back.
 *  24  locked e1: M load works, M store -> cause 7, memory unchanged.
 *  25  locked e1 has no X: M jump into it -> cause 1.
 *  26  locked TOR e3: M store -> cause 7; around it (no match) M stores.
 *  27  pmpaddr1 / 2 / 3 ignore writes (locked; 2 is e3's TOR base);
 *      pmpaddr0 does not.
 *  28  pmpcfg0 writes change only the unlocked bytes.
 */

    .equ    RW_A,      0x2400
    .equ    RO_A,      0x2800
    .equ    RW_B,      0x2900
    .equ    NOENT,     0x1800
    .equ    LOCK_LO,   0x3800
    .equ    LOCK_HI,   0x3C00
    .equ    GPIO_VAL,  0x10007000
    .equ    GPIO_OUT,  0x10007004
    .equ    C_IACC,    1
    .equ    C_LACC,    5
    .equ    C_SACC,    7
    .equ    C_ECALL_U, 8
    .equ    MPRV,      0x20000

    .macro  CHECK n, reg, expect
    li      s11, \n
    li      t1, \expect
    bne     \reg, t1, bad
    .endm

    /* a word in memory */
    .macro  CHECKMEM n, addr, expect
    li      t0, \addr
    lw      t2, 0(t0)
    CHECK   \n, t2, \expect
    .endm

    /* expect a trap of cause \cause, continue at \cont */
    .macro  EXPECT cause, cont
    la      s8, \cont
    li      s10, \cause
    .endm

    /* enter U at \ucode expecting cause \cause, continue at \cont */
    .macro  TO_U ucode, cause, cont
    EXPECT  \cause, \cont
    li      t0, 0x1800
    csrc    mstatus, t0
    la      t0, \ucode
    csrw    mepc, t0
    mret
    .endm

    .section .text.init, "ax"
    .globl _start
_start:
    la      t0, trap_handler
    csrw    mtvec, t0
    li      s10, -1

    /* 1 */
    li      s11, 1
    li      t0, -1
    csrw    pmpaddr3, t0
    csrr    a0, pmpaddr3
    CHECK   1, a0, 0xFFFFFFFE
    /* 2 */
    li      t0, 0x72
    csrw    pmpcfg0, t0
    csrr    a0, pmpcfg0
    CHECK   2, a0, 0x18
    /* 3 */
    li      t0, 0x18000000
    csrw    pmpcfg0, t0
    csrr    a0, pmpaddr3
    CHECK   3, a0, 0xFFFFFFFF
    csrw    pmpcfg0, zero
    /* 4 */
    li      t0, -1
    csrw    pmpcfg1, t0
    csrr    a0, pmpcfg1
    CHECK   4, a0, 0
    csrw    pmpaddr8, t0
    csrr    a0, pmpaddr8
    CHECK   4, a0, 0
    li      t0, 0x300               /* 0x0C00 >> 2 */
    csrw    pmpaddr0, t0
    li      t0, 0xA1F               /* 0x2800 >> 2 | (256 / 8 - 1) */
    csrw    pmpaddr1, t0
    li      t0, 0xBFF               /* 0x2000 >> 2 | (8192 / 8 - 1) */
    csrw    pmpaddr2, t0
    csrw    pmpaddr3, zero
    li      t0, 0x001B190C          /* e3 OFF, e2 NAPOT RW, e1 NAPOT R, e0 TOR X */
    csrw    pmpcfg0, t0
    csrr    a0, pmpcfg0
    CHECK   4, a0, 0x001B190C
    csrr    a0, pmpaddr0
    CHECK   4, a0, 0x300
    csrr    a0, pmpaddr1
    CHECK   4, a0, 0xA1F
    csrr    a0, pmpaddr2
    CHECK   4, a0, 0xBFF

    /* 5: data, written by M through the unlocked R-only entry */
    li      t0, RW_A
    li      t1, 0x01010101
    sw      t1, 0(t0)
    li      t0, RO_A
    li      t1, 0x11223344
    sw      t1, 0(t0)
    li      t1, 0x55667788
    sw      t1, 0xFC(t0)
    CHECKMEM 5, RO_A, 0x11223344
    CHECKMEM 5, RO_A + 0xFC, 0x55667788

    /* 6 */
    TO_U    u_rw, C_ECALL_U, 6f
6:  CHECK   6, a1, 0x01010101
    CHECK   6, a3, 0x11223344
    CHECKMEM 6, RW_A, 0xA5A5A5A5

    /* 7 */
    TO_U    u_st_ro, C_SACC, 7f
7:  CHECK   7, s9, RO_A
    la      t0, u_st_ro_insn
    bne     s6, t0, bad
    CHECKMEM 7, RO_A, 0x11223344

    /* 8 */
    TO_U    u_sb_ro, C_SACC, 8f
8:  CHECK   8, s9, RO_A + 0xFF
    CHECKMEM 8, RO_A + 0xFC, 0x55667788

    /* 9 */
    TO_U    u_st_rwb, C_ECALL_U, 9f
9:  CHECKMEM 9, RW_B, 0x0BADCAFE

    /* 10 */
    li      a1, 0x77
    TO_U    u_amo_ro, C_SACC, 10f
10: CHECK   10, s9, RO_A
    CHECK   10, a1, 0x77
    CHECKMEM 10, RO_A, 0x11223344

    /* 11 */
    li      a1, 0x77
    TO_U    u_sc_ro, C_SACC, 11f
11: CHECK   11, s9, RO_A
    CHECK   11, a1, 0x77
    CHECKMEM 11, RO_A, 0x11223344

    /* 12 */
    TO_U    u_lr_ro, C_ECALL_U, 12f
12: CHECK   12, a1, 0x11223344

    /* 13 */
    li      a1, 0x77
    TO_U    u_ld_code, C_LACC, 13f
13: CHECK   13, s9, 0x0
    CHECK   13, a1, 0x77

    /* 14 */
    li      a1, 0x77
    TO_U    u_ld_noent, C_LACC, 14f
14: CHECK   14, s9, NOENT
    CHECK   14, a1, 0x77

    /* 15 */
    TO_U    m_deny_fn, C_IACC, 15f
15: CHECK   15, s9, 0x0C08
    CHECK   15, s6, 0x0C08

    /* 16 */
    TO_U    u_edge_jump, C_IACC, 16f
16: CHECK   16, s9, 0x0C00
    CHECK   16, s6, 0x0BFE

#ifndef NO_MMIO
    /* 17 */
    li      t0, GPIO_OUT
    li      t1, 0x5
    sw      t1, 0(t0)
    TO_U    u_gpio_st, C_SACC, 17f
17: CHECK   17, s9, GPIO_OUT
    li      t0, GPIO_OUT
    lw      t2, 0(t0)
    andi    t2, t2, 0xF
    CHECK   17, t2, 0x5
    TO_U    u_gpio_ld, C_LACC, 170f
170: CHECK  17, s9, GPIO_VAL
#endif

    /* 18 */
    li      t0, 0x1800
    csrc    mstatus, t0             /* MPP = U */
    li      t0, MPRV
    csrs    mstatus, t0
    li      t0, RO_A
    lw      a0, 0(t0)
    CHECK   18, a0, 0x11223344
    /* 19 */
    EXPECT  C_SACC, 19f
    li      t0, RO_A
    li      t1, 0xDEADBEEF
    sw      t1, 0(t0)
    j       bad
19: CHECK   19, s9, RO_A
    CHECKMEM 19, RO_A, 0x11223344
    li      t0, MPRV | 0x1800
    and     t0, s7, t0
    CHECK   19, t0, MPRV | 0x1800
    /* 20: MPRV = 1 with MPP = M (the trap set it) */
    li      t0, RO_A
    li      t1, 0x99887766
    sw      t1, 0(t0)
    CHECKMEM 20, RO_A, 0x99887766
    /* 21 */
    li      t0, 0x1800
    csrc    mstatus, t0             /* MPP = U, MPRV still 1 */
    EXPECT  C_LACC, 21f
    li      t0, NOENT
    lw      a0, 0(t0)
    j       bad
21: CHECK   21, s9, NOENT
    li      t0, 0x1800
    csrc    mstatus, t0             /* the trap set MPP = M again */
    li      a0, 0
    call    m_deny_fn               /* M fetch from 0x0C08, U loads/stores */
    CHECK   21, a0, 0x1234
    /* 22 */
    li      t0, 0x1800
    csrc    mstatus, t0
    li      t0, MPRV
    csrs    mstatus, t0
    EXPECT  C_ECALL_U, 22f
    la      t0, u_ecall
    csrw    mepc, t0
    mret
22: li      t0, MPRV
    and     t0, s7, t0
    CHECK   22, t0, 0
    csrr    t0, mstatus
    li      t1, MPRV
    and     t0, t0, t1
    CHECK   22, t0, 0

    /* 23: phase B */
    csrw    pmpcfg0, zero
    li      t0, 0xE00               /* 0x3800 >> 2 */
    csrw    pmpaddr2, t0
    li      t0, 0xF00               /* 0x3C00 >> 2 */
    csrw    pmpaddr3, t0
    li      t0, 0x8900990C          /* e3 TOR L R, e2 OFF, e1 NAPOT L R, e0 TOR X */
    csrw    pmpcfg0, t0
    csrr    a0, pmpcfg0
    CHECK   23, a0, 0x8900990C

    /* 24 */
    CHECKMEM 24, RO_A, 0x99887766
    EXPECT  C_SACC, 24f
    li      t0, RO_A
    li      t1, 0xDEADBEEF
    sw      t1, 0(t0)
    j       bad
24: CHECK   24, s9, RO_A
    CHECKMEM 24, RO_A, 0x99887766

    /* 25 */
    EXPECT  C_IACC, 25f
    li      t0, RO_A
    jalr    t0
    j       bad
25: CHECK   25, s9, RO_A
    CHECK   25, s6, RO_A

    /* 26 */
    li      t0, LOCK_LO
    li      t1, 0x12345678
    li      s11, 26
    EXPECT  C_SACC, 26f
    sw      t1, 0(t0)
    j       bad
26: CHECK   26, s9, LOCK_LO
    li      t0, LOCK_LO
    lw      a0, 0(t0)
    li      t1, 0x12345678
    beq     a0, t1, bad
    li      t0, LOCK_LO - 4
    li      t1, 0x0A0A0A0A
    sw      t1, 0(t0)
    CHECKMEM 26, LOCK_LO - 4, 0x0A0A0A0A
    li      t0, LOCK_HI
    li      t1, 0x0B0B0B0B
    sw      t1, 0(t0)
    CHECKMEM 26, LOCK_HI, 0x0B0B0B0B

    /* 27 */
    li      t0, 0x123
    csrw    pmpaddr1, t0
    csrw    pmpaddr2, t0
    csrw    pmpaddr3, t0
    csrr    a0, pmpaddr1
    CHECK   27, a0, 0xA1F
    csrr    a0, pmpaddr2
    CHECK   27, a0, 0xE00
    csrr    a0, pmpaddr3
    CHECK   27, a0, 0xF00
    li      t0, 0x7FC
    csrw    pmpaddr0, t0
    csrr    a0, pmpaddr0
    CHECK   27, a0, 0x7FC
    li      t0, 0x300
    csrw    pmpaddr0, t0

    /* 28 */
    li      t0, 0x001B000C
    csrw    pmpcfg0, t0
    csrr    a0, pmpcfg0
    CHECK   28, a0, 0x891B990C
    csrw    pmpcfg0, zero
    csrr    a0, pmpcfg0
    CHECK   28, a0, 0x89009900

    /* all good */
    li      t0, 0x2000
    li      t1, 0x600D
    sw      t1, 0(t0)
park:
#ifdef BOARD_UART
    j       board_report
#endif
    j       park

bad:
    li      t0, 0x2000
    li      t1, 0xBAD
    sw      t1, 0(t0)
    sw      s11, 4(t0)
badpark:
#ifdef BOARD_UART
    j       board_report
#endif
    j       badpark

    /* ---- U-mode fragments (all below 0x0C00) ---- */
u_rw:
    li      t0, RW_A
    lw      a1, 0(t0)
    li      a2, 0xA5A5A5A5
    sw      a2, 0(t0)
    li      t0, RO_A
    lw      a3, 0(t0)
u_ecall:
    ecall
1:  j       1b
u_st_ro:
    li      t0, RO_A
    li      a2, 0xDEADBEEF
u_st_ro_insn:
    sw      a2, 0(t0)
    ecall
u_sb_ro:
    li      t0, RO_A + 0xFF
    li      a2, 0xEE
    sb      a2, 0(t0)
    ecall
u_st_rwb:
    li      t0, RW_B
    li      a2, 0x0BADCAFE
    sw      a2, 0(t0)
    ecall
u_amo_ro:
    li      t0, RO_A
    li      a2, 0x100
    amoadd.w a1, a2, (t0)
    ecall
u_sc_ro:
    li      t0, RO_A
    li      a2, 0x200
    sc.w    a1, a2, (t0)
    ecall
u_lr_ro:
    li      t0, RO_A
    lr.w    a1, (t0)
    ecall
u_ld_code:
    li      t0, 0
    lw      a1, 0(t0)
    ecall
u_ld_noent:
    li      t0, NOENT
    lw      a1, 0(t0)
    ecall
u_edge_jump:
    la      t0, edge_insn
    jr      t0
#ifndef NO_MMIO
u_gpio_st:
    li      t0, GPIO_OUT
    li      a2, 0xA
    sw      a2, 0(t0)
    ecall
u_gpio_ld:
    li      t0, GPIO_VAL
    lw      a1, 0(t0)
    ecall
#endif

    .align  2
trap_handler:
    csrr    t1, mcause
    li      t2, 0
    bne     t1, s10, unexpected
    csrr    s7, mstatus
    csrr    s6, mepc
    csrr    s9, mtval
    li      s10, -1
    jr      s8
unexpected:
    li      t0, 0x2000
    li      t2, 0xBAD
    sw      t2, 0(t0)
    sw      s11, 4(t0)
    sw      t1, 12(t0)
th_park:
#ifdef BOARD_UART
    j       board_report
#endif
    j       th_park

    /* ---- 0x0BF8: a 32-bit instruction straddling 0x0C00 ---- */
    .section .text.edge, "ax"
    .option push
    .option rvc
    c.nop
    c.nop
    c.nop
    .option norvc
edge_insn:
    addi    a0, a0, 1               /* never runs: its upper half faults */
    .option pop

    /* ---- 0x0C08: M may execute, U may not ---- */
    .section .text.deny, "ax"
m_deny_fn:
    li      a0, 0x1234
    ret

#ifdef BOARD_UART
/* ---- Board build (-DBOARD_UART): report the D-mem result over the 16550
 * UART at 115200 Bd (50 MHz, DL = 27), forever, ~once a second:
 *   "PMP GOOD\r\n"  or  "PMP BAD cccccccc mmmmmmmm\r\n" (failing check
 * @0x2004, mcause @0x200C). Runs in M; the locked entries of phase B do not
 * cover the UART or 0x2000. Text is emitted from immediates: .rodata would
 * land at 0x2000, under the result marker. Not part of the sim / cosim builds. */
    .macro  PUTCH c
    li      a2, \c
    jal     ra, br_putc
    .endm
    .macro  PUTS4 a, b, c, d
    PUTCH   \a
    PUTCH   \b
    PUTCH   \c
    PUTCH   \d
    .endm

    .section .text.board, "ax"
board_report:
    li      a0, 0x10000000
    li      t0, 0x80
    sw      t0, 12(a0)              /* LCR: DLAB */
    li      t0, 27
    sw      t0, 0(a0)               /* DLL */
    sw      zero, 4(a0)             /* DLM */
    li      t0, 0x03
    sw      t0, 12(a0)              /* LCR: 8N1 */
    li      t0, 0x07
    sw      t0, 8(a0)               /* FCR: enable + clear FIFOs */
br_loop:
    li      t0, 0x2000
    lw      s0, 0(t0)
    PUTS4   'P', 'M', 'P', ' '
    li      t1, 0x600D
    bne     s0, t1, 2f
    PUTS4   'G', 'O', 'O', 'D'
    j       3f
2:  PUTS4   'B', 'A', 'D', ' '
    li      t0, 0x2000
    lw      a3, 4(t0)
    jal     ra, br_hex
    PUTCH   ' '
    li      t0, 0x2000
    lw      a3, 12(t0)
    jal     ra, br_hex
3:  PUTCH   13
    PUTCH   10
    li      t0, 10000000            /* ~1 s at 50 MHz */
4:  addi    t0, t0, -1
    bnez    t0, 4b
    j       br_loop

br_putc:                            /* a2 = char; clobbers t2 */
    lw      t2, 20(a0)              /* LSR */
    andi    t2, t2, 0x20            /* THRE */
    beqz    t2, br_putc
    sw      a2, 0(a0)
    ret
br_hex:                             /* a3 = word, 8 hex digits; uses t4-t6 */
    mv      t6, ra
    mv      t5, a3
    li      t4, 8
7:  srli    a2, t5, 28
    slli    t5, t5, 4
    addi    a2, a2, 48
    li      t2, 58
    blt     a2, t2, 8f
    addi    a2, a2, 39
8:  jal     ra, br_putc
    addi    t4, t4, -1
    bnez    t4, 7b
    mv      ra, t6
    ret
#endif
