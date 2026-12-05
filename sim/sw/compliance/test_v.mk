# Build fragment for ONE riscv-tests ISA test in upstream's `v` (virtual
# memory) environment, for the Linux SoC sim. Not invoked directly -- the
# compliance Makefile's `v` target recurses into it once per test:
#
#   make -f test_v.mk SUITE=rv32ui TEST=add
#
# What the v environment does (riscv-tests/env/v, compiled VERBATIM): boot in
# M, build an Sv32 page table (kernel = uppermost megapage -> PA DRAM_BASE,
# user = lowest megapage, every 4 KiB page unmapped), sret into the test body
# in U mode at VA (userstart - DRAM_BASE). Every first touch of a user page
# then page-faults into an S-mode handler (vm.c) that copies the page to a
# fresh physical page and maps it -- WITHOUT A and D -- so the next access
# faults again for A, and the first store for D: exactly the Svade behaviour
# of this MMU (D67). At the end the U-mode ecall makes the handler write back
# dirty pages (asserting A/D were set), then write tohost.
#
# WHY SoC ONLY, NOT THE BSRAM SIM: vm.c serves a fetch page fault by copying
# the code page with memcpy through the DATA side and then fetching from the
# copy. On the Harvard BSRAM build the D side cannot read the I-mem nor write
# it, so every user instruction would be fetched from an I-mem address that
# never received the copy. It also needs ~0x80000 of RAM (user page pool at
# PA 0x40000-0x7F000) against a 16 KiB D-mem. The SoC is one coherent 8 MiB
# space with a real fence.i, which is exactly what the environment assumes.
#
# Our pieces, all in env/v/ (riscv-tests/ is not touched):
#   prelude.h          -include'd everywhere: DRAM_BASE = 0 (SDRAM base)
#   link_soc.ld        replaces env/v/link.ld: base 0, tohost at 0x2000,
#                      .bss page-aligned
#   shim/gnu/stubs-ilp32.h   glibc-toolchain header shim (see the file)
#
# Flags follow upstream's isa/Makefile v rule: -mcmodel=medany (REQUIRED --
# the S-mode handler runs at kernel VA 0xFFC0_0000+x while M-mode boot ran
# at PA x, so every symbol reference must be PC-relative), -O2, -std=gnu99,
# -DENTROPY from the test name (upstream: md5 of the target name; it seeds
# which physical pages back which user pages). Two additions the glibc
# toolchain needs: -fno-stack-protector (its default; there is no
# __stack_chk_guard) and -fno-tree-loop-distribute-patterns (so gcc cannot
# turn string.c's memcpy loop into a call to memcpy).
#
# -march: like the p env, NO C for the test (rv32uc/rvc.S enables C per case
# with .option rvc). vm.c alone is compiled with F, only so the assembler
# accepts its `fssr x0` -- it is never executed, vm.c merely compares an
# illegal instruction's word against it ("FP test on FP-less hardware").

ifeq ($(strip $(SUITE))$(strip $(TEST)),)
$(error test_v.mk needs SUITE=<rv32ui|rv32um|rv32ua|rv32uc> and TEST=<name>)
endif

RISCV_PREFIX ?= $(HOME)/_toolchains/riscv32-zilx/out/bin/riscv32-unknown-elf
CC      := $(RISCV_PREFIX)-gcc
OBJCOPY := $(RISCV_PREFIX)-objcopy
OBJDUMP := $(RISCV_PREFIX)-objdump

UP      := riscv-tests
BUILD   := build-v/$(SUITE)-$(TEST)
ARCH    := rv32ima_zicsr_zifencei
ENTROPY := 0x$(shell echo $(SUITE)-v-$(TEST) | md5sum | cut -c 1-7)

CFLAGS  := -mabi=ilp32 -static -mcmodel=medany -fvisibility=hidden -nostdlib \
           -nostartfiles -fno-pie -std=gnu99 -O2 -fno-stack-protector \
           -fno-tree-loop-distribute-patterns -DENTROPY=$(ENTROPY) \
           -include env/v/prelude.h -Ienv/v/shim -I$(UP)/env/v -I$(UP)/env \
           -I$(UP)/isa/macros/scalar
LDFLAGS := -march=$(ARCH) -mabi=ilp32 -static -nostdlib -nostartfiles -no-pie \
           -Wl,-N -Wl,--no-warn-rwx-segments -T env/v/link_soc.ld

OBJS := $(BUILD)/entry.o $(BUILD)/vm.o $(BUILD)/string.o $(BUILD)/test.o
DEPS := env/v/prelude.h env/v/link_soc.ld test_v.mk

all: $(BUILD)/sdram.hex $(BUILD)/program.elf.objdump

$(BUILD):
	@mkdir -p $@
$(BUILD)/entry.o: $(UP)/env/v/entry.S $(DEPS) | $(BUILD)
	$(CC) -march=$(ARCH) $(CFLAGS) -c $< -o $@
$(BUILD)/vm.o: $(UP)/env/v/vm.c $(DEPS) | $(BUILD)
	$(CC) -march=rv32imaf_zicsr_zifencei $(CFLAGS) -c $< -o $@
$(BUILD)/string.o: $(UP)/env/v/string.c $(DEPS) | $(BUILD)
	$(CC) -march=$(ARCH) $(CFLAGS) -c $< -o $@
$(BUILD)/test.o: $(UP)/isa/$(SUITE)/$(TEST).S $(DEPS) | $(BUILD)
	$(CC) -march=$(ARCH) $(CFLAGS) -c $< -o $@
$(BUILD)/program.elf: $(OBJS)
	$(CC) $(LDFLAGS) $(OBJS) -o $@
# One SDRAM image of 32-bit words, word index = byte address / 4, as
# soc/mkimage.py produces. .bss is emitted as zeros: upstream's entry.S never
# clears it (its ELF loader does) and the SDRAM model powers up patterned.
$(BUILD)/sdram.bin: $(BUILD)/program.elf
	$(OBJCOPY) -O binary --set-section-flags .bss=alloc,load,contents \
	    -R .riscv.attributes $< $@
$(BUILD)/sdram.hex: $(BUILD)/sdram.bin
	python3 ../common/bin2hex.py $< $@
$(BUILD)/program.elf.objdump: $(BUILD)/program.elf
	$(OBJDUMP) -D $< > $@
