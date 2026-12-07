	.section .text.stub, "ax"
	.globl _start
_start:
	csrr	a0, mhartid
	li	a1, 0x806F0000
	lla	a2, fw_info
	fence.i
	li	t0, 0x80700000
	jr	t0
	.balign 8
fw_info:			/* struct fw_dynamic_info, OpenSBI include/sbi/fw_dynamic.h */
	.word	0x4942534f	/* magic "OSBI" */
	.word	2		/* version */
	.word	0x80000000		/* next_addr: kernel Image */
	.word	1		/* next_mode: S */
	.word	0		/* options */
	.word	0		/* boot_hart */
