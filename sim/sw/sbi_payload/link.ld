OUTPUT_ARCH("riscv")
ENTRY(_start)
SECTIONS
{
    . = 0x80000000;
    .text : { KEEP(*(.text.init)) *(.text*) }
    .data : { *(.rodata*) *(.srodata*) *(.data*) *(.sdata*) *(.bss*) *(.sbss*) }
    /DISCARD/ : { *(.comment) *(.note*) *(.riscv.attributes) }
}
