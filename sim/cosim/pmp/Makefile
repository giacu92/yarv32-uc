# PMP co-sim: the sim/sw/isa/pmp_isolation oracle -- TOR / NAPOT regions,
# priority, locked entries, MPRV, denied U loads / stores / AMOs / LR/SC /
# fetches (a straddling one included), the pmpcfg / pmpaddr WARL -- diffed
# per retire (pc, rd, val) against Spike --priv=mu with the core's PMP
# geometry: 4 regions, 8-byte granularity (rv32_pkg::PMP_N / PMP_G). The
# image is the oracle's source built with -DNO_MMIO into build/ here (Spike
# has no GPIO; the regress build keeps those checks). RTL: the default MCU
# build (M + U, PMP_N = 4).
#
#   make cosim     build + run both + diff
#   make clean     remove logs + build

SCRIPT_DIR := $(dir $(realpath $(lastword $(MAKEFILE_LIST))))
SPIKE      := $(SCRIPT_DIR)../riscv-isa-sim-install/bin/spike
SRC_DIR    := $(SCRIPT_DIR)../../sw/isa/pmp_isolation
BUILD      := $(SCRIPT_DIR)build
ELF        := $(BUILD)/program.elf

RISCV_PREFIX ?= $(HOME)/_toolchains/riscv32-ilp32d--glibc--stable-2025.08-1/bin/riscv32-buildroot-linux-gnu

SPIKE_LOG  := $(SCRIPT_DIR)spike.log
RTL_LOG    := $(SCRIPT_DIR)rtl.trace
RTL_STDOUT := $(SCRIPT_DIR)rtl.stdout

# Not a retire count (Spike spends it in its interleave loop too): 20000
# stopped after ~220 retires. 400000 reaches the park loop with margin.
SPIKE_MAXINSTR ?= 400000
SPIKE_MEM := 0x0:0x4000
SPIKE_PMP := --pmpregions=4 --pmpgranularity=8

.PHONY: cosim clean spike-run rtl-run diff image

cosim: diff

image:
	@$(MAKE) --no-print-directory -C $(SRC_DIR) BUILD=$(BUILD) EXTRA_CFLAGS=-DNO_MMIO \
	    RISCV_PREFIX=$(RISCV_PREFIX) > /dev/null

spike-run: image
	@rm -f $(SPIKE_LOG)
	@$(SPIKE) --isa=rv32imac_zicsr_zifencei --priv=mu $(SPIKE_PMP) -m$(SPIKE_MEM) \
	    --instructions=$(SPIKE_MAXINSTR) --log-commits $(ELF) 2> $(SPIKE_LOG) \
	  || true
	@echo "spike: $$(wc -l < $(SPIKE_LOG)) commit lines -> $(SPIKE_LOG)"

rtl-run: image
	@rm -f $(RTL_LOG)
	@RTL_TRACE=$(RTL_LOG) MAX_CYC=20000 \
	  $(MAKE) --no-print-directory -C $(SCRIPT_DIR)../.. run \
	    RUN_ARGS="+IINIT=$(BUILD)/imem.hex +DINIT=$(BUILD)/dmem.hex" \
	  > $(RTL_STDOUT)
	@test -s $(RTL_LOG) || { echo "rtl: no trace produced"; exit 1; }
	@echo "rtl: $$(wc -l < $(RTL_LOG)) retires -> $(RTL_LOG)"

diff: spike-run rtl-run
	@python3 ../cosim_diff.py --rtl $(RTL_LOG) --spike $(SPIKE_LOG)

clean:
	rm -f $(SPIKE_LOG) $(RTL_LOG) $(RTL_STDOUT)
	rm -rf build
