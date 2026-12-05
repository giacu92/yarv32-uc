// Pre-included (gcc -include) into every translation unit of a v-environment
// build: upstream's entry.S, vm.c, string.c and the test source itself.
//
// Its one job is DRAM_BASE. Upstream's encoding.h defines it unconditionally
// as 0x8000_0000; on the Linux SoC sim the SDRAM -- the only memory the v
// environment can run from, see env/v/README in Makefile.v -- is based at 0.
// encoding.h is include-guarded, so including it here first and then
// redefining the macro makes every later `#include "encoding.h"` (from
// upstream's p/riscv_test.h, reached through v/riscv_test.h) a no-op that
// leaves this value standing. No vendored file is edited.
//
// 0 satisfies vm.c's own constraint `DRAM_BASE % MEGAPAGE_SIZE == 0`: the
// kernel megapage (VA 0xFFC0_0000) maps PA 0, and user VA x is backed by a
// copy of PA x.
#include "encoding.h"
#undef DRAM_BASE
#define DRAM_BASE 0
