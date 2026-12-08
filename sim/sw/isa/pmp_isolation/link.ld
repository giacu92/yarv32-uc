/* pmp_isolation: the Harvard split of common/link.ld, with two pinned code
 * sections. U may execute [0x0000, 0x0C00) only (PMP entry 0 is TOR there):
 *   .text.edge  at 0x0BF8: three c.nop, then a 32-bit instruction at 0x0BFE
 *               whose upper half is at 0x0C00 (a fetch that straddles into
 *               a region U may not execute);
 *   .text.deny  at 0x0C08 (past the straddling insn's upper half): code U
 *               may not execute (M may).
 * Everything else must fit below 0x0BF8 (the ASSERT says so). Data at
 * 0x2000 as everywhere, so Spike's unified space (0x0:0x4000) matches. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
    IMEM (rx)  : ORIGIN = 0x00000000, LENGTH = 16K
    DMEM (rwx) : ORIGIN = 0x00002000, LENGTH = 8K
}

SECTIONS
{
    .text : {
        KEEP(*(.text.init))
        *(.text)
        __main_end = .;
        . = 0x0BF8;
        KEEP(*(.text.edge))
        . = 0x0C08;
        KEEP(*(.text.deny))
        KEEP(*(.text.board))   /* -DBOARD_UART reporter, M only */
    } > IMEM
    ASSERT(__main_end <= 0x0BF8, "pmp_isolation: main code overlaps .text.edge")
    .rodata : { *(.rodata*) *(.srodata*) } > DMEM
    .data   : { *(.data*) *(.sdata*) } > DMEM
    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.riscv.attributes) }
}
