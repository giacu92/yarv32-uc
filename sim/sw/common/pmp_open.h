/* pmp_open.h -- open all of memory to S and U through PMP entry 0.
 *
 * For assembly oracles (#include from a .S) that drop below M. With PMP
 * (rv32_pkg::PMP_N > 0, the MCU default) S and U are denied everything until
 * some entry grants it -- the spec's reset state -- so a test that runs code
 * in S or U must program PMP first. Same as riscv-tests' INIT_PMP and as
 * Spike's reset: pmpaddr0 = all ones, pmpcfg0 = NAPOT | R | W | X.
 *
 * Works on a core without PMP too (the Linux SoC, PMP_N = 0, where the pmp
 * CSRs are illegal): mtvec points at the label after the writes for the
 * duration, so a trapping write lands there. A trap clobbers mepc / mcause /
 * mtval and sets mstatus.MPP = M, MPIE = MIE, MIE = 0 -- call this first
 * thing in _start, before anything those matter to.
 *
 * Clobbers t0, t1.
 */
#ifndef PMP_OPEN_H
#define PMP_OPEN_H

    .macro  PMP_OPEN_ALL
    la      t0, 9999f
    csrrw   t1, mtvec, t0
    li      t0, -1
    csrw    pmpaddr0, t0
    li      t0, 0x1F                /* A = NAPOT, X, W, R */
    csrw    pmpcfg0, t0
    .balign 4
9999:
    csrw    mtvec, t1
    .endm

#endif
