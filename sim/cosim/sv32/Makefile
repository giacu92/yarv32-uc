# Sv32 co-sim (plan T5): page-table walks, TLB fills, page / access faults,
# SUM / MXR / MPRV, sfence.vma, a fetch fault on the upper half of a spanning
# instruction -- diffed per retire (pc, rd, val) against Spike --priv=msu.
# Runs the sim/sw/isa/sv32_ops image itself (build it first: make -C
# ../../sw/isa/sv32_ops); the RTL is built with S_MODE_EN=1 SV32_EN=1.
#
#   make cosim     run both + diff
#   make clean     remove logs

SCRIPT_DIR := $(dir $(realpath $(lastword $(MAKEFILE_LIST))))
SPIKE      := $(SCRIPT_DIR)../riscv-isa-sim-install/bin/spike
IMG        := $(SCRIPT_DIR)../../sw/isa/sv32_ops/build
ELF        := $(IMG)/program.elf

SPIKE_LOG  := $(SCRIPT_DIR)spike.log
RTL_LOG    := $(SCRIPT_DIR)rtl.trace
RTL_STDOUT := $(SCRIPT_DIR)rtl.stdout

# Spike's --instructions budget is not a retire count here: under
# translation it runs out after ~6.7 k retires at 100000. 200000 reaches the
# park loop with margin.
SPIKE_MAXINSTR ?= 200000
# Code 0x0000-0x0FFF, page tables 0x1000 / 0x3000, data 0x2000: one 16 KiB
# space in Spike, the Harvard I-mem + D-mem pair in the RTL.
SPIKE_MEM := 0x0:0x4000

.PHONY: cosim clean spike-run rtl-run diff

cosim: diff

$(ELF):
	@echo "build the image first: make -C sim/sw/isa/sv32_ops"; exit 1

spike-run: $(ELF)
	@rm -f $(SPIKE_LOG)
	@$(SPIKE) --isa=rv32imac_zicsr_zifencei --priv=msu -m$(SPIKE_MEM) \
	    --instructions=$(SPIKE_MAXINSTR) --log-commits $(ELF) 2> $(SPIKE_LOG) \
	  || true
	@echo "spike: $$(wc -l < $(SPIKE_LOG)) commit lines -> $(SPIKE_LOG)"

rtl-run: $(ELF)
	@rm -f $(RTL_LOG)
	@RTL_TRACE=$(RTL_LOG) MAX_CYC=60000 \
	  $(MAKE) --no-print-directory -C $(SCRIPT_DIR)../.. run \
	    VPARAMS="-GS_MODE_EN=1 -GSV32_EN=1" \
	    RUN_ARGS="+IINIT=sw/isa/sv32_ops/build/imem.hex +DINIT=sw/isa/sv32_ops/build/dmem.hex" \
	  > $(RTL_STDOUT)
	@test -s $(RTL_LOG) || { echo "rtl: no trace produced"; exit 1; }
	@echo "rtl: $$(wc -l < $(RTL_LOG)) retires -> $(RTL_LOG)"

diff: spike-run rtl-run
	@python3 ../cosim_diff.py --rtl $(RTL_LOG) --spike $(SPIKE_LOG)

clean:
	rm -f $(SPIKE_LOG) $(RTL_LOG) $(RTL_STDOUT)
