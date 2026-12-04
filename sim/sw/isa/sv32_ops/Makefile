# Sv32 oracle (linux-mmu, plan T5 = M12): translation, page faults, A/D,
# megapages, SUM/MXR, MPRV, sfence.vma, U-mode under paging, and the
# spanning-fetch fault. Writes 0x600D / 0xBAD @0x2000 and, on failure, the
# failing check @0x2004. Without Sv32 (satp.MODE does not stick) it passes
# at once and writes 0x5EED @0x2008. Pure assembly with its own _start.

S_SRCS := sv32_ops_test.S

include ../../common/sw_build.mk
