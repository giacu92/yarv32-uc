/* S-mode oracle (linux-mmu, plan T3 = M11): supervisor mode, delegation,
 * sret, the S CSR views, TVM/TSR/TW, counter enables, S interrupts.
 *
 * Runs only when misa.S is set (sim built with -GS_MODE_EN=1). Without S
 * it writes 0x600D at once and 0x0000_5EED at 0x2008 ("not run"), so the
 * default regress stays green; the S build is where it checks anything.
 *
 * Each check loads its number into s11 first; a failure leaves it at
 * D-mem 0x2004 next to the 0xBAD marker, and mcause / scause at 0x2008 /
 * 0x200C.
 *
 * Machinery. A trap to M lands in m_handler: it checks mcause against s10
 * (the cause the test is waiting for), saves mstatus / mepc / mtval in
 * s4 / s6 / s7 and continues IN M at s8. A trap to S lands in s_handler:
 * it saves scause / sepc / stval / sstatus in a2 / a3 / a4 / a5 and then
 * executes ecall, so every S trap ends as an "ecall from S" (cause 9) in
 * m_handler. So: s10 = 9 means "an S trap is expected".
 *
 * Checks:
 *   1  medeleg / mideleg WARL: all-ones reads back 0xB3FF / 0x222.
 *   2  mret with MPP = S enters S: ecall there is cause 9 (not delegated),
 *      MPP recorded = 01.
 *   3  S cannot read an M CSR (mscratch): illegal, to M (not delegated).
 *   4  with illegal (2) delegated, the same access traps to S: scause 2,
 *      stval = the instruction word, sstatus.SPP = 1 (came from S).
 *   5  S -> U with sret (SPP = 0); ecall in U delegated: scause 8, SPP = 0,
 *      sepc = the ecall.
 *   6  sret in U is illegal (to S, delegated).
 *   7  sret in S with mstatus.TSR = 1 is illegal (to S); TSR = 0 is legal
 *      (covered by 5).
 *   8  sfence.vma and csrr satp in S with TVM = 1: illegal; with TVM = 0
 *      both work. A Bare write with ASID all-ones reads back ASID 0
 *      (Linux must not see ASIDs the TLB does not tag; D63). Sv32 itself
 *      is sw/isa/sv32_ops's job: with SV32_EN it would translate this code.
 *   9  wfi in S with TW = 1: illegal.
 *  10  sstatus is a view: writing all-ones from S sets only SIE, SPIE,
 *      SPP, SUM, MXR in mstatus; MIE/MPP untouched.
 *  11  sie / sip are views through mideleg: with mideleg = STI only, sie
 *      reads back STIE only, and writing sie cannot set MTIE.
 *  12  counters: cycle in S with mcounteren = 0 is illegal; with CY set it
 *      reads; in U it also needs scounteren.
 *  13  a delegated STI (mip.STIP set by M) is taken in S with SIE = 1:
 *      scause 0x8000_0005; SIE cleared and SPIE set on entry.
 *  14  the same STI is NOT taken in M (S interrupts never preempt M), and
 *      NOT taken in S with SIE = 0, but IS taken in U whatever SIE says.
 *  15  an M-level MSI outranks a pending delegated SSI: in U, where both
 *      levels are enabled, mcause 0x8000_0003 comes first.
 *  16  vectored stvec: a delegated STI enters at BASE + 4*5.
 *  17  mret to S clears MPRV; sret clears MPRV.
 *  18  ecall from S with ecall-S (9) delegated goes to S itself (scause 9).
 *  19  WFI in S (TW = 0) with a pending delegated interrupt resumes.
 *
 * Pure assembly with its own _start. Runs in the BSRAM sim: I-mem holds
 * the code, D-mem the scratch at 0x2000.
 */

#include "pmp_open.h"

    .section .text.init, "ax"

    .equ    MSIP_ADDR, 0x10010000

    .macro  CHECK n, reg, expect
    li      s11, \n
    li      t1, \expect
    bne     \reg, t1, bad
    .endm

    /* Enter mode \mpp (0 U, 1 S) at \code with M expecting cause \cause,
     * continuing in M at \cont. */
    .macro  ENTER mpp, code, cause, cont
    la      s8, \cont
    li      s10, \cause
    li      t0, 0x1800
    csrc    mstatus, t0
    li      t0, (\mpp << 11)
    csrs    mstatus, t0
    la      t0, \code
    csrw    mepc, t0
    mret
    .endm

    .globl _start
_start:
    /* PMP (MCU default PMP_N = 4) denies S/U everything until opened. */
    PMP_OPEN_ALL
    la      t0, m_handler
    csrw    mtvec, t0
    li      s10, -1

    csrr    t0, misa
    srli    t0, t0, 18
    andi    t0, t0, 1
    bnez    t0, have_s
    li      t0, 0x2000
    li      t1, 0x5EED
    sw      t1, 8(t0)
    li      t1, 0x600D
    sw      t1, 0(t0)
1:  j       1b

have_s:
    la      t0, s_handler      /* stvec exists only with S */
    csrw    stvec, t0

    /* ---- 1: delegation WARL ---- */
    li      t0, -1
    csrw    medeleg, t0
    csrr    a0, medeleg
    CHECK   1, a0, 0xB3FF
    csrw    mideleg, t0
    csrr    a0, mideleg
    CHECK   1, a0, 0x222
    csrw    medeleg, zero
    csrw    mideleg, zero

    /* ---- 2: mret to S, ecall from S -> M cause 9, MPP = 01 ---- */
    ENTER   1, s_ecall, 9, c2
c2: li      t0, 0x1800
    and     a0, s4, t0
    CHECK   2, a0, 0x0800
    la      t0, s_ecall
    bne     s6, t0, bad            /* mepc = the ecall */

    /* ---- 3: S reads mscratch -> illegal to M ---- */
    ENTER   1, s_rd_mscratch, 2, c3
c3: li      t1, 0x34002573         /* csrrs a0, mscratch, x0 */
    li      s11, 3
    bne     s7, t1, bad

    /* ---- 4: illegal delegated -> S; stval = word, SPP = 1 ---- */
    li      t0, (1 << 2)
    csrw    medeleg, t0
    li      a2, 0
    ENTER   1, s_rd_mscratch, 9, c4
c4: CHECK   4, a2, 2
    li      t1, 0x34002573
    bne     a4, t1, bad
    srli    a0, a5, 8              /* sstatus.SPP */
    andi    a0, a0, 1
    CHECK   4, a0, 1

    /* ---- 5: S -> U via sret; U ecall delegated -> S, scause 8 ---- */
    li      t0, (1 << 2) | (1 << 8)
    csrw    medeleg, t0
    li      a2, 0
    ENTER   1, s_to_u_ecall, 9, c5
c5: CHECK   5, a2, 8
    la      t1, u_ecall
    bne     a3, t1, bad
    srli    a0, a5, 8
    andi    a0, a0, 1
    CHECK   5, a0, 0               /* SPP = U */

    /* ---- 6: sret in U -> illegal (delegated to S) ---- */
    li      a2, 0
    ENTER   1, s_to_u_sret, 9, c6
c6: CHECK   6, a2, 2
    li      t1, 0x10200073         /* sret */
    bne     a4, t1, bad

    /* ---- 7: sret in S with TSR -> illegal ---- */
    li      t0, (1 << 22)
    csrs    mstatus, t0
    li      a2, 0
    ENTER   1, s_sret_self, 9, c7
c7: li      t0, (1 << 22)
    csrc    mstatus, t0
    CHECK   7, a2, 2

    /* ---- 8: TVM ---- */
    li      t0, (1 << 20)
    csrs    mstatus, t0
    li      a2, 0
    ENTER   1, s_sfence, 9, c8a
c8a: CHECK  8, a2, 2
    li      a2, 0
    ENTER   1, s_rd_satp, 9, c8b
c8b: CHECK  8, a2, 2
    li      t0, (1 << 20)
    csrc    mstatus, t0
    li      a2, 0x77
    ENTER   1, s_tvm_ok, 9, c8c    /* sfence + satp access, then ecall */
c8c: CHECK  8, a2, 0x77            /* no S trap (the ecall goes to M) */
    CHECK   8, a1, 0x123           /* ASID reads 0 (D63) */

    /* ---- 9: wfi in S with TW -> illegal ---- */
    li      t0, (1 << 21)
    csrs    mstatus, t0
    li      a2, 0
    ENTER   1, s_wfi, 9, c9
c9: li      t0, (1 << 21)
    csrc    mstatus, t0
    CHECK   9, a2, 2

    /* ---- 10: sstatus view ---- */
    csrw    medeleg, zero
    ENTER   1, s_sstatus_all, 9, c10
c10: csrr   a0, mstatus
    li      t0, 0x000C0122         /* SIE SPIE SPP SUM MXR */
    and     a1, a0, t0
    CHECK   10, a1, 0x000C0122
    andi    a1, a0, 0x88           /* MIE, MPIE: sstatus cannot set MIE, so */
    CHECK   10, a1, 0              /* the trap entry copied MIE = 0 to MPIE */
    li      t0, 0x000C0122
    csrc    mstatus, t0

    /* ---- 11: sie / sip views ---- */
    li      t0, (1 << 5)           /* delegate STI only */
    csrw    mideleg, t0
    csrw    mie, zero
    ENTER   1, s_sie_all, 9, c11
c11: CHECK  11, a1, 0x20           /* sie read back from S */
    csrr    a0, mie
    CHECK   11, a0, 0x20           /* MTIE not set through sie */
    csrw    mie, zero
    csrw    mideleg, zero

    /* ---- 12: counter enables ---- */
    li      t0, (1 << 2)
    csrw    medeleg, t0
    csrw    mcounteren, zero
    csrw    scounteren, zero
    li      a2, 0
    ENTER   1, s_rd_cycle, 9, c12a
c12a: CHECK 12, a2, 2
    li      t0, 1
    csrw    mcounteren, t0         /* CY */
    li      a2, 0x77
    ENTER   1, s_rd_cycle, 9, c12b
c12b: CHECK 12, a2, 0x77           /* no S trap */
    li      a2, 0
    ENTER   0, u_rd_cycle, 9, c12c /* U: scounteren still 0 -> illegal to S */
c12c: CHECK 12, a2, 2
    li      t0, 1
    csrw    scounteren, t0
    li      a2, 0x77
    li      t0, (1 << 8)
    csrs    medeleg, t0
    ENTER   0, u_rd_cycle, 9, c12d /* now legal: U ecall -> S (cause 8) */
c12d: CHECK 12, a2, 8
    csrw    mcounteren, zero
    csrw    scounteren, zero
    csrw    medeleg, zero

    /* ---- 13: delegated STI taken in S with SIE = 1 ---- */
    li      t0, (1 << 5)
    csrw    mideleg, t0
    csrw    mie, t0                /* STIE */
    csrs    mip, t0                /* STIP, set by M */
    li      a2, 0
    ENTER   1, s_sie_on_spin, 9, c13
c13: li     t0, 0x80000005
    li      s11, 13
    bne     a2, t0, bad
    andi    a0, a5, 0x22           /* sstatus at entry: SIE 0, SPIE 1 */
    CHECK   13, a0, 0x20
    li      t0, (1 << 5)
    csrc    mip, t0                /* drop STIP */

    /* ---- 14: STI not taken in M; not in S with SIE = 0; taken in U ---- */
    li      t0, (1 << 5)
    csrs    mip, t0                /* STIP pending, delegated, enabled */
    csrsi   mstatus, 0x8           /* even with MIE = 1 in M: no trap */
    nop
    nop
    nop
    csrci   mstatus, 0x8
    li      a2, 0x77
    ENTER   1, s_sie_off_ecall, 9, c14a
c14a: CHECK 14, a2, 0x77           /* no S trap */
    li      a2, 0
    ENTER   0, u_spin, 9, c14b     /* U: taken whatever SIE says */
c14b: li    t0, 0x80000005
    li      s11, 14
    bne     a2, t0, bad
    li      t0, (1 << 5)
    csrc    mip, t0
    csrw    mie, zero
    csrw    mideleg, zero

    /* ---- 15: M-level MSI outranks delegated SSI, in S ---- */
    li      t0, (1 << 1)
    csrw    mideleg, t0            /* SSI delegated, MSI not */
    li      t0, (1 << 1) | (1 << 3)
    csrw    mie, t0
    csrs    mip, 2                 /* SSIP */
    li      t1, MSIP_ADDR
    li      t0, 1
    sw      t0, 0(t1)              /* MSIP */
    li      t0, 30
1:  addi    t0, t0, -1             /* let mip sample the MSIP line */
    bnez    t0, 1b
    ENTER   0, u_spin, 0x80000003, c15   /* in U both levels are enabled */
c15: li     t1, MSIP_ADDR
    sw      zero, 0(t1)
    csrc    mip, 2
    csrw    mie, zero
    csrw    mideleg, zero
    li      t0, 0x1800
    and     a0, s4, t0
    CHECK   15, a0, 0x0000         /* came from U */

    /* ---- 16: vectored stvec, delegated STI at BASE + 20 ---- */
    li      t0, (1 << 5)
    csrw    mideleg, t0
    csrw    mie, t0
    la      t0, s_vec
    ori     t0, t0, 1
    csrw    stvec, t0
    li      t0, (1 << 5)
    csrs    mip, t0
    li      a2, 0
    ENTER   1, s_sie_on_spin, 9, c16
c16: la     t0, s_handler
    csrw    stvec, t0
    li      t0, (1 << 5)
    csrc    mip, t0
    csrw    mie, zero
    csrw    mideleg, zero
    CHECK   16, a2, 0x55           /* s_vec entry 5 marks a2 = 0x55 */

    /* ---- 17: MPRV cleared by mret to S and by sret ---- */
    li      t0, (1 << 17)
    csrs    mstatus, t0
    ENTER   1, s_ecall, 9, c17a
c17a: srli  a0, s4, 17
    andi    a0, a0, 1
    CHECK   17, a0, 0
    /* sret executed in M (legal) to S, with MPRV set: clears it */
    li      t0, (1 << 17)
    csrs    mstatus, t0
    li      t0, (1 << 8)
    csrs    mstatus, t0            /* SPP = S */
    la      t0, s_ecall
    csrw    sepc, t0
    la      s8, c17b
    li      s10, 9
    sret
c17b: srli  a0, s4, 17
    andi    a0, a0, 1
    CHECK   17, a0, 0
    li      t0, 0x1800
    and     a0, s4, t0
    CHECK   17, a0, 0x0800         /* the sret went to S */

    /* ---- 18: ecall from S delegated -> S ---- */
    li      t0, (1 << 9)
    csrw    medeleg, t0
    la      t0, s_handler18        /* records, then traps to M as illegal */
    csrw    stvec, t0
    li      a2, 0
    ENTER   1, s_ecall, 2, c18
c18: la     t0, s_handler
    csrw    stvec, t0
    csrw    medeleg, zero
    CHECK   18, a2, 9

    /* ---- 19: wfi in S resumes on a pending delegated interrupt ---- */
    li      t0, (1 << 5)
    csrw    mideleg, t0
    csrw    mie, t0
    csrs    mip, t0                /* STIP pending; SIE stays 0 in S */
    li      a2, 0x77
    ENTER   1, s_wfi_resume, 9, c19
c19: CHECK  19, a2, 0x77           /* no S trap: SIE = 0 */
    li      t0, (1 << 5)
    csrc    mip, t0
    csrw    mie, zero
    csrw    mideleg, zero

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
    csrr    t1, mcause
    sw      t1, 8(t0)
    csrr    t1, scause
    sw      t1, 12(t0)
badpark:
    j       badpark

/* ===================== S and U fragments ===================== */
s_ecall:
    ecall
s_rd_mscratch:
    csrr    a0, mscratch
    ecall                          /* only reached if the read did not trap */
s_to_u_ecall:
    la      t0, u_ecall
    csrw    sepc, t0
    li      t0, (1 << 8)
    csrc    sstatus, t0            /* SPP = U */
    sret
u_ecall:
    ecall
s_to_u_sret:
    la      t0, u_sret
    csrw    sepc, t0
    li      t0, (1 << 8)
    csrc    sstatus, t0
    sret
u_sret:
    sret
    ecall
s_sret_self:
    la      t0, s_sret_escaped     /* where a (wrongly) legal sret lands */
    csrw    sepc, t0
    li      t0, (1 << 8)
    csrs    sstatus, t0            /* SPP = S */
    sret                           /* TSR = 1: illegal */
    ecall
s_sret_escaped:
    li      a2, 0x99
    ecall
s_sfence:
    sfence.vma
    ecall
s_rd_satp:
    csrr    a0, satp
    ecall
s_tvm_ok:
    sfence.vma
    /* Bare, ASID all-ones: ASID reads 0 (D63). MODE = Sv32 is not written
     * here: with SV32_EN it would turn translation on under this S code;
     * sw/isa/sv32_ops covers it. */
    li      t0, 0x7FC00123
    csrw    satp, t0
    csrr    a1, satp
    csrw    satp, zero
    ecall
s_wfi:
    wfi
    ecall
s_sstatus_all:
    li      t0, -1
    csrw    sstatus, t0
    ecall
s_sie_all:
    li      t0, -1
    csrw    sie, t0
    csrr    a1, sie
    ecall
s_rd_cycle:
    csrr    a0, cycle
    ecall
u_rd_cycle:
    csrr    a0, cycle
    ecall
s_sie_on_spin:
    csrsi   sstatus, 2             /* SIE */
s_spin:
    li      t0, 200
1:  addi    t0, t0, -1
    bnez    t0, 1b
    ecall                          /* no interrupt came: S handler sees 9 */
s_sie_off_ecall:
    li      t0, 50
1:  addi    t0, t0, -1
    bnez    t0, 1b
    ecall
u_spin:
    li      t0, 200
1:  addi    t0, t0, -1
    bnez    t0, 1b
    ecall
s_wfi_resume:
    wfi
    ecall

/* S trap handler: record, then report to M with ecall (cause 9). */
    .align  2
s_handler:
    csrr    a2, scause
    csrr    a3, sepc
    csrr    a4, stval
    csrr    a5, sstatus
    ecall

/* Test 18: ecall-from-S is delegated, so the closing ecall would come back
 * here. Report to M with an illegal instruction instead (not delegated). */
    .align  2
s_handler18:
    csrr    a2, scause
    csrr    t0, mscratch

/* Vectored S table for check 16 (entry 5 = STI). */
    .align  6
    .option push
    .option norvc
s_vec:
    j       s_vec_bad
    j       s_vec_bad
    j       s_vec_bad
    j       s_vec_bad
    j       s_vec_bad
    j       s_vec_sti
    j       s_vec_bad
    j       s_vec_bad
    j       s_vec_bad
    j       s_vec_bad
    .option pop
s_vec_sti:
    li      a2, 0x55
    ecall
s_vec_bad:
    li      a2, 0xBB
    ecall

/* M trap handler. */
    .align  2
m_handler:
    csrr    t1, mcause
    bne     t1, s10, unexpected
    csrr    s4, mstatus
    csrr    s6, mepc
    csrr    s7, mtval
    li      s10, -1
    jr      s8
unexpected:
    li      t0, 0x2000
    li      t1, 0xBAD
    sw      t1, 0(t0)
    sw      s11, 4(t0)
    csrr    t1, mcause
    sw      t1, 8(t0)
    csrr    t1, scause
    sw      t1, 12(t0)
mh_park:
    j       mh_park
