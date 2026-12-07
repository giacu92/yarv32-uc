ENTRY(_start)
SECTIONS {
  .stub   0x70000000       : { *(.text.stub) }
  .kernel 0x80000000     : { KEEP(*(.kernel)) }
  .initrd 0x80400000  : { KEEP(*(.initrd)) }
  .dtb    0x806F0000     : { KEEP(*(.dtb)) }
  .fw     0x80700000      : { KEEP(*(.fw)) }
  /DISCARD/ : { *(*) }
}
