/* S-mode co-sim probe (plan T3 acceptance). Runs on Spike --priv=msu and on
 * the RTL built with S_MODE_EN=1; cosim_diff.py compares every retire
 * (pc, rd, value), so every CSR value the handlers read is checked against
 * Spike, not against expectations written here.
 *
 * Flow:
 *   M : stvec/mtvec, medeleg = illegal | breakpoint | ecall-U, mideleg = SSI,
 *       mret to S.
 *   S : sscratch round trip; `csrr mstatus` (illegal in S, delegated);
 *       ebreak (delegated); an SSIP software interrupt taken in S;
 *       sret to U.
 *   U : ecall (cause 8, delegated); `csrr sstatus` (illegal in U, delegated);
 *       jump to an unmapped address -> instruction access fault, NOT
 *       delegated, lands in M, which records it and parks.
 *
 * Every trap handler reads cause/epc/tval into registers, so the diff sees
 * them. ecall is never taken into M: the run ends with the access fault.
 * norvc throughout, so the "+4" epc advance is always right.
 */
    .option norvc
#include "pmp_open.h"

    .section .text.init, "ax"
    .global _start
_start:
    /* PMP (MCU default PMP_N = 4) denies S/U everything until opened. */
    PMP_OPEN_ALL
    li      sp, 0x4000
    la      t0, m_handler
    csrw    mtvec, t0
    la      t0, s_handler
    csrw    stvec, t0
    li      t0, (1 << 2) | (1 << 3) | (1 << 8)
    csrw    medeleg, t0
    li      t0, (1 << 1)                /* SSI */
    csrw    mideleg, t0
    csrr    s0, medeleg
    csrr    s1, mideleg
    li      t0, 0x1800                  /* MPP = S */
    csrc    mstatus, t0
    li      t0, 0x0800
    csrs    mstatus, t0
    la      t0, s_entry
    csrw    mepc, t0
    mret

s_entry:
    csrr    a0, sscratch
    li      t1, 0x1234
    csrw    sscratch, t1
    csrr    a1, sscratch
    csrr    t0, mstatus                 /* illegal in S -> s_handler */
    ebreak                              /* delegated breakpoint */
    /* S software interrupt: delegated, enabled in sie, sstatus.SIE on. */
    csrsi   sie, 2
    csrsi   sstatus, 2
    csrsi   sip, 2                      /* pending -> taken in S */
    addi    s2, zero, 1
    addi    s2, s2, 1
    addi    s2, s2, 1
    csrci   sstatus, 2
    csrr    s3, sip
    /* to U */
    li      t0, 0x100                   /* SPP = U */
    csrc    sstatus, t0
    la      t0, u_entry
    csrw    sepc, t0
    sret

u_entry:
    addi    a2, zero, 5
    ecall                               /* cause 8, delegated */
    addi    a2, a2, 1
    csrr    t0, sstatus                 /* illegal in U, delegated */
    addi    a2, a2, 1
    li      t0, 0x100000
    jr      t0                          /* access fault -> M */

    .align 2
s_handler:
    csrr    a3, scause
    csrr    a4, sepc
    csrr    a5, stval
    csrr    a6, sstatus
    bltz    a3, 1f
    addi    a4, a4, 4
    csrw    sepc, a4
    sret
1:  csrci   sip, 2                      /* interrupt: clear SSIP, same sepc */
    sret

    .align 2
m_handler:
    csrr    a3, mcause
    csrr    a4, mepc
    csrr    a5, mtval
    li      t3, 0x2000
    li      t4, 0x600D
    sw      t4, 0(t3)
park:
    j       park
