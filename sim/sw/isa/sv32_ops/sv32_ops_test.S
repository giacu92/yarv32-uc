/* Sv32 oracle (linux-mmu, plan T5 = M12).
 *
 * Runs only when satp.MODE = Sv32 sticks (sim built with -GS_MODE_EN=1
 * -GSV32_EN=1). Otherwise it writes 0x600D at once and 0x0000_5EED at
 * 0x2008 ("not run"), so the other builds stay green.
 *
 * Each check loads its number into s11 first; a failure leaves it at
 * D-mem 0x2004 next to the 0xBAD marker, and mcause / scause at 0x2008 /
 * 0x200C.
 *
 * Machinery (as smode_ops). A trap to M lands in m_handler: it checks
 * mcause against s10, saves mstatus / mepc / mtval in s4 / s6 / s7 and
 * continues IN M at s8. A trap to S lands in s_handler, which saves scause /
 * sepc / stval / sstatus in a2 / a3 / a4 / a5 and executes ecall; S code
 * that does not fault ends with its own ecall. So every S visit returns to
 * M as cause 9, and a2 = 0 (set before the access) means "no S trap".
 * medeleg delegates 5, 8, 12, 13, 15 to S.
 *
 * Memory (fits the 16 KiB BSRAM sim and the SoC's unified SDRAM image):
 *   0x0000-0x0FFF  code (PA page 0; .org 0xFFE holds the spanning half)
 *   0x1000-0x1FFF  L0 table (built at run time)
 *   0x2000-0x2FFF  markers at +0, test data at +0x100
 *   0x3000-0x3FFF  root (L1) table
 * Root: [0] identity megapage RWX (code, data, tables) -- S runs here;
 *       [1] -> L0 at 0x1000 (VA 0x0040_0000..);
 *       [2] megapage with PPN[9:0] != 0 (misaligned superpage);
 *       [3] W X without R (reserved leaf);
 *       [4] megapage with PPN[21] set (PA above 4 GiB: access fault).
 * L0 (VA 0x0040_0000 + i * 4 KiB):
 *   [0] -> 0x2000 RW A D      [1] -> 0x2000 R A D (read-only)
 *   [2] -> 0x2000 U RW A D    [3] -> 0x2000 RW D, A = 0
 *   [4] -> 0x2000 RW A, D = 0 [5] -> 0x0000 X A (execute-only code)
 *   [6] invalid               [7] -> 0x0000 U X A (U code)
 *   [8] -> 0x0000 X A         [9] invalid (the page after [8])
 *
 * Checks:
 *   1  satp.MODE sticks.
 *   2  S runs translated (identity megapage); load and store through the
 *      L0 alias reach PA 0x2100.
 *   3  store to a read-only page: scause 15, stval = VA, sepc = the store.
 *   4  U page from S: load faults (13) with SUM = 0, works with SUM = 1.
 *   5  A = 0: load faults (13) (Svade).
 *   6  D = 0: load works, store faults (15); the PTE is not written.
 *   7  execute-only page: a call into it runs; a load from it faults (13)
 *      unless MXR = 1.
 *   8  fetch from an invalid page: scause 12, sepc = stval = the target.
 *   9  S fetch from a U page: 12.
 *  10  misaligned megapage: 13.   11  W without R (a W X leaf): store 15.
 *  12  PPN above 4 GiB: load ACCESS fault (5), not a page fault.
 *  13  sfence.vma: after a PTE change, the new mapping is used.
 *  14  MPRV with MPP = S: M loads go through the S translation.
 *  15  U code on a U page: a U load works, ecall is cause 8 with sepc =
 *      the VA; a U load of an S page faults (13).
 *  16  a 32-bit instruction whose upper half lies on an invalid page:
 *      scause 12, sepc = the instruction (page end - 2), stval = the
 *      start of the invalid page.
 */

#include "pmp_open.h"

    .section .text.init, "ax"
/* No linker relaxation: it deletes bytes after the assembler has resolved
 * `.org 0xFFE` below, which moved the spanning half to 0xFFC. */
    .option norelax

    .equ    ROOT, 0x3000
    .equ    L0T, 0x1000
    .equ    DATA, 0x2100
    .equ    VA0, 0x00400000            /* L0 page 0 */
    .equ    PG, 0x1000

    .macro  CHECK n, reg, expect
    li      s11, \n
    li      t1, \expect
    bne     \reg, t1, bad
    .endm

    .macro  CHECKR n, reg, reg2
    li      s11, \n
    bne     \reg, \reg2, bad
    .endm

    /* Enter mode \mpp (0 U, 1 S) at \code + \vbase, M expecting cause
     * \cause, continuing in M at \cont. */
    .macro  ENTERV mpp, code, vbase, cause, cont
    la      s8, \cont
    li      s10, \cause
    li      t0, 0x1800
    csrc    mstatus, t0
    li      t0, (\mpp << 11)
    csrs    mstatus, t0
    la      t0, \code
    li      t1, \vbase
    add     t0, t0, t1
    csrw    mepc, t0
    li      a2, 0
    mret
    .endm

    .macro  PTE addr, val
    li      t0, \addr
    li      t1, \val
    sw      t1, 0(t0)
    .endm

    .globl _start
_start:
    /* PMP (MCU default PMP_N = 4) denies S/U everything until opened. */
    PMP_OPEN_ALL
    la      t0, m_handler
    csrw    mtvec, t0
    li      s10, -1

    /* ---- 1: Sv32 present? MODE sticks, ASID reads 0 ---- */
    /* Without S, satp does not exist and the access traps: test misa.S
     * first. */
    csrr    t0, misa
    srli    t0, t0, 18
    andi    t0, t0, 1
    beqz    t0, no_sv32
    /* MODE only: ASID reading 0 (D63) is smode_ops' check, and Spike
     * implements ASID, so writing ASID bits here would split the co-sim. */
    li      t0, 0x80000000             /* MODE = Sv32, ASID 0, PPN 0 */
    csrw    satp, t0
    csrr    a0, satp
    csrw    satp, zero
    bnez    a0, have_sv32
no_sv32:
    li      t0, 0x2000
    li      t1, 0x5EED
    sw      t1, 8(t0)
    li      t1, 0x600D
    sw      t1, 0(t0)
1:  j       1b
have_sv32:
    CHECK   1, a0, 0x80000000

    la      t0, s_handler
    csrw    stvec, t0
    li      t0, (1 << 5) | (1 << 8) | (1 << 12) | (1 << 13) | (1 << 15)
    csrw    medeleg, t0

    /* Zero both tables (SDRAM is not zero at reset). */
    li      t0, L0T
    li      t2, L0T + PG
2:  sw      zero, 0(t0)
    addi    t0, t0, 4
    bne     t0, t2, 2b
    li      t0, ROOT
    li      t2, ROOT + PG
3:  sw      zero, 0(t0)
    addi    t0, t0, 4
    bne     t0, t2, 3b

    /* PTE flags: V 1 R 2 W 4 X 8 U 0x10 A 0x40 D 0x80; PPN << 10. */
    PTE     ROOT + 0,  0x000000CF      /* identity megapage RWX A D */
    PTE     ROOT + 4,  0x00000401      /* -> L0 at PPN 1 */
    PTE     ROOT + 8,  0x000004CF      /* PPN 1: misaligned superpage */
    PTE     ROOT + 12, 0x000000CD      /* W X A D without R: a leaf, so only
                                         * the W-without-R rule rejects it */
    PTE     ROOT + 16, 0x800000CF      /* PPN[21] set */
    PTE     L0T + 0,  0x000008C7       /* -> 0x2000 RW A D */
    PTE     L0T + 4,  0x000008C3       /* -> 0x2000 R A D: D = 1, so only
                                         * the missing W faults a store */
    PTE     L0T + 8,  0x000008D7       /* -> 0x2000 U RW A D */
    PTE     L0T + 12, 0x00000887       /* -> 0x2000 RW D, A = 0 */
    PTE     L0T + 16, 0x00000847       /* -> 0x2000 RW A, D = 0 */
    PTE     L0T + 20, 0x00000049       /* -> 0x0000 X A */
    PTE     L0T + 28, 0x00000059       /* -> 0x0000 U X A */
    PTE     L0T + 32, 0x00000049       /* -> 0x0000 X A */

    li      t0, DATA
    li      t1, 0x11223344
    sw      t1, 0(t0)
    sw      zero, 4(t0)

    li      t0, 0x80000000 | (ROOT >> 12)
    csrw    satp, t0
    sfence.vma

    /* ---- 2: S translated; load / store through the alias ---- */
    ENTERV  1, s2, 0, 9, c2
c2: CHECK   2, a2, 0
    CHECK   2, a0, 0x11223344
    li      t0, DATA
    lw      a0, 4(t0)
    CHECK   2, a0, 0x55

    /* ---- 3: store to a read-only page ---- */
    ENTERV  1, s3, 0, 9, c3
c3: CHECK   3, a2, 15
    CHECK   3, a4, VA0 + PG + 0x100
    la      t0, s3_st
    CHECKR  3, a3, t0

    /* ---- 4: U page from S, SUM = 0 then 1 ---- */
    ENTERV  1, s4, 0, 9, c4a
c4a: CHECK  4, a2, 13
    CHECK   4, a4, VA0 + 2 * PG + 0x100
    li      t0, 1 << 18
    csrs    mstatus, t0
    ENTERV  1, s4, 0, 9, c4b
c4b: CHECK  4, a2, 0
    CHECK   4, a0, 0x11223344
    li      t0, 1 << 18
    csrc    mstatus, t0

    /* ---- 5: A = 0 ---- */
    ENTERV  1, s5, 0, 9, c5
c5: CHECK   5, a2, 13

    /* ---- 6: D = 0: load ok, store faults, PTE untouched ---- */
    ENTERV  1, s6, 0, 9, c6
c6: CHECK   6, a0, 0x11223344
    CHECK   6, a2, 15
    CHECK   6, a4, VA0 + 4 * PG + 0x104
    li      t0, L0T + 16
    lw      a0, 0(t0)
    CHECK   6, a0, 0x00000847

    /* ---- 7: execute-only page ---- */
    ENTERV  1, s7a, 0, 9, c7a
c7a: CHECK  7, a2, 0
    CHECK   7, a0, 0x5A
    ENTERV  1, s7b, 0, 9, c7b
c7b: CHECK  7, a2, 13
    li      t0, 1 << 19
    csrs    mstatus, t0
    ENTERV  1, s7b, 0, 9, c7c
c7c: CHECK  7, a2, 0
    li      t0, 1 << 19
    csrc    mstatus, t0

    /* ---- 8: fetch from an invalid page ---- */
    ENTERV  1, s8, 0, 9, c8
c8: CHECK   8, a2, 12
    CHECK   8, a3, VA0 + 6 * PG
    CHECK   8, a4, VA0 + 6 * PG

    /* ---- 9: S fetch from a U page ---- */
    ENTERV  1, s9, 0, 9, c9
c9: CHECK   9, a2, 12
    la      t0, xfunc
    li      t1, VA0 + 7 * PG
    add     t0, t0, t1
    CHECKR  9, a4, t0

    /* ---- 10, 11: bad leaf / reserved encoding ---- */
    ENTERV  1, s10f, 0, 9, c10
c10: CHECK  10, a2, 13
    CHECK   10, a4, 0x00800000
    ENTERV  1, s11f, 0, 9, c11
c11: CHECK  11, a2, 15

    /* ---- 12: PA above 4 GiB: access fault ---- */
    ENTERV  1, s12, 0, 9, c12
c12: CHECK  12, a2, 5
    CHECK   12, a4, 0x01000000

    /* ---- 13: sfence.vma picks up a changed PTE ---- */
    PTE     L0T + 0, 0x00000CC7        /* L0[0] -> 0x3000 (the root) */
    ENTERV  1, s13, 0, 9, c13
c13: CHECK  13, a2, 0
    CHECK   13, a0, 0x000000CF         /* root[0] */
    PTE     L0T + 0, 0x000008C7
    sfence.vma

    /* ---- 14: MPRV with MPP = S ---- */
    li      t0, 0x1800
    csrc    mstatus, t0
    li      t0, (1 << 17) | (1 << 11)
    csrs    mstatus, t0
    li      t0, VA0 + 0x100
    lw      a0, 0(t0)
    li      t0, 1 << 17
    csrc    mstatus, t0
    CHECK   14, a0, 0x11223344

    /* ---- 15: U code on a U page ---- */
    ENTERV  0, ufunc, VA0 + 7 * PG, 9, c15a
c15a: CHECK 15, a2, 8
    CHECK   15, a0, 0x11223344
    la      t0, ufunc_ecall
    li      t1, VA0 + 7 * PG
    add     t0, t0, t1
    CHECKR  15, a3, t0
    ENTERV  0, ufunc2, VA0 + 7 * PG, 9, c15b
c15b: CHECK 15, a2, 13
    CHECK   15, a4, VA0 + 0x100

    /* ---- 16: spanning fetch into an invalid page ---- */
    ENTERV  1, s16, 0, 9, c16
c16: CHECK  16, a2, 12
    CHECK   16, a3, VA0 + 8 * PG + 0xFFE
    CHECK   16, a4, VA0 + 9 * PG

    csrw    satp, zero
    sfence.vma
    li      t0, 0x2000
    li      t1, 0x600D
    sw      t1, 0(t0)
pass_park:
    j       pass_park

bad:
    csrw    satp, zero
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
s2: li      t0, VA0 + 0x100
    lw      a0, 0(t0)
    li      t1, 0x55
    sw      t1, 4(t0)
    ecall
s3: li      t0, VA0 + PG + 0x100
s3_st:
    sw      t1, 0(t0)
    ecall
s4: li      t0, VA0 + 2 * PG + 0x100
    lw      a0, 0(t0)
    ecall
s5: li      t0, VA0 + 3 * PG + 0x100
    lw      a0, 0(t0)
    ecall
s6: li      t0, VA0 + 4 * PG + 0x100
    lw      a0, 0(t0)
    sw      a0, 4(t0)
    ecall
s7a: la     t0, xfunc
    li      t1, VA0 + 5 * PG
    add     t0, t0, t1
    jalr    ra, t0
    ecall
s7b: la     t0, xfunc
    li      t1, VA0 + 5 * PG
    add     t0, t0, t1
    /* Into x0: only the permission outcome is checked. The value is a code
     * word read through the D side, which is D-mem on the Harvard RTL and
     * the code itself on Spike's unified memory. */
    lw      x0, 0(t0)
    ecall
s8: li      t0, VA0 + 6 * PG
    jalr    ra, t0
    ecall
s9: la      t0, xfunc
    li      t1, VA0 + 7 * PG
    add     t0, t0, t1
    jalr    ra, t0
    ecall
s10f: li    t0, 0x00800000
    lw      a0, 0(t0)
    ecall
s11f: li    t0, 0x00C00000
    sw      zero, 0(t0)        /* W is set: only the reserved encoding faults */
    ecall
s12: li     t0, 0x01000000
    lw      a0, 0(t0)
    ecall
s13: sfence.vma
    li      t0, VA0
    lw      a0, 0(t0)
    ecall
s16: li     t0, VA0 + 8 * PG + 0xFFE
    jalr    ra, t0
    ecall

    .align  2                          /* s7b loads a word from it */
xfunc:
    li      a0, 0x5A
    ret

/* U code, run through the U alias at VA0 + 7 pages. */
ufunc:
    li      t0, VA0 + 2 * PG + 0x100   /* U page: allowed */
    lw      a0, 0(t0)
ufunc_ecall:
    ecall
ufunc2:
    li      t0, VA0 + 0x100            /* S page: faults in U */
    lw      a1, 0(t0)
    ecall

    .align  2
s_handler:
    csrr    a2, scause
    csrr    a3, sepc
    csrr    a4, stval
    csrr    a5, sstatus
    ecall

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
    csrw    satp, zero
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

/* Check 16: the low half of a 32-bit instruction (addi x0, x0, 0) at PA
 * 0xFFE, i.e. at the last halfword of the code page. Through L0[8] it sits
 * at VA0 + 8 pages + 0xFFE; its upper half is on L0[9], which is invalid. */
    .org    0xFFE
    .half   0x0013
