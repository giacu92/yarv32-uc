# PMP oracle (docs/mgmt_core_plan.md section 1): M programs PMP regions --
# TOR, NAPOT, a priority overlap, locked entries, MPRV -- and U (and M) probe
# allowed and denied loads, stores, AMOs, LR/SC and fetches. Writes 0x600D /
# 0xBAD @0x2000 and, on failure, the failing check @0x2004 and mcause
# @0x200C. Needs PMP_N >= 4 and PMP_G = 1 (the MCU default); a PMP_N = 0
# core traps the first pmp CSR access and fails (the SoC regress skips it).
#
# Custom link.ld: U may execute 0x0000-0x0BFF only (PMP entry 0, TOR), so
# the code that must NOT be executable from U sits at 0x0C08 (.text.deny)
# and a 32-bit instruction straddling 0x0C00 at 0x0BFE (.text.edge).
#
# EXTRA_CFLAGS=-DNO_MMIO drops the GPIO checks (the Spike co-sim build,
# sim/cosim/pmp: Spike has no device there).

S_SRCS  := pmp_isolation_test.S
LINK_LD := link.ld

include ../../common/sw_build.mk
