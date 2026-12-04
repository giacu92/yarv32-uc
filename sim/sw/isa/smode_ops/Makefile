# S-mode oracle (linux-mmu, plan T3 = M11): supervisor mode, medeleg /
# mideleg, sret, the sstatus / sie / sip views, TVM / TSR / TW, counter
# enables, S interrupts and their priority against M interrupts.
# Writes 0x600D / 0xBAD @0x2000 and, on failure, the failing check @0x2004.
# Without S (misa.S = 0) it passes at once and writes 0x5EED @0x2008.
# Pure assembly with its own _start.

S_SRCS := smode_ops_test.S

include ../../common/sw_build.mk
