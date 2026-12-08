# Linux SoC simulation (M5): the same core and Linux-branch peripherals as
# sim/sim_top.sv, but with the cache subproject + SDRAM controller + SDRAM
# model in place of the two BSRAMs. Reuses sim_main.cpp (built with
# -DSOC_BUILD).
#
#   make            build obj_soc/Vsim_top (obj_soc_<hash> with VPARAMS)
#   make regress    run the oracle set on the SoC (images merged by mkimage.py)
#
# The cache sources are taken from the commit the superproject PINS for the
# submodule (git archive), not from the submodule's working tree, so the
# build is reproducible whatever is checked out there.
REPO      := $(abspath ../..)
CACHE_DIR := $(REPO)/src/sub/yarv32-native-caches
CACHE_REV := $(shell git -C $(REPO) ls-files -s src/sub/yarv32-native-caches | awk '{print $$2}')
SDRC_REV  := $(shell git -C $(CACHE_DIR) ls-tree $(CACHE_REV) src/ips/sdram-controller | awk '{print $$3}')
SNAP      := snap/$(CACHE_REV)

CORE := $(REPO)/src/rtl
# Linux-branch peripherals (keep in step with ../Makefile's RTL list).
PERI_RTL := $(CORE)/utils/clint.sv $(CORE)/utils/axi4_lite_uart16550.sv \
	$(CORE)/utils/axi4_lite_spi.sv $(CORE)/utils/axi4_lite_gpio.sv \
	$(CORE)/utils/axi4_lite_plic_sifive.sv

RTL := \
	$(CORE)/pkg/rv32_pkg.sv \
	$(SNAP)/src/rtl/pkg/yarv32_cache_pkg.sv \
	$(CORE)/bus/axi4_lite_if.sv \
	$(CORE)/bus/axi4_lite_master_bridge.sv \
	$(CORE)/bus/axi4_lite_xbar.sv \
	$(CORE)/core/fetch_stage.sv \
	$(CORE)/core/reg_file.sv \
	$(CORE)/core/csr_regfile.sv \
	$(CORE)/core/decode_stage.sv \
	$(CORE)/core/trap_unit.sv \
	$(CORE)/core/alu.sv \
	$(CORE)/core/branch_predictor.sv \
	$(CORE)/core/execute_stage.sv \
	$(CORE)/core/rv32imac_zicsr_zifencei.sv \
	$(CORE)/core/mmu.sv \
	$(CORE)/core/pmp_check.sv \
	$(CORE)/utils/dport_32to64.sv \
	$(SNAP)/src/rtl/native_ram.sv \
	$(SNAP)/src/rtl/cache_cntrl.sv \
	$(SNAP)/src/ips/sdram-controller/rtl/sdram_controller.v \
	$(SNAP)/sim/sdram_model.sv \
	$(PERI_RTL) \
	$(abspath ..)/spi_flash_model.sv \
	$(abspath ..)/sd_spi_model.sv \
	sim_soc.sv
# VPARAMS: -G overrides for an A/B build. Each distinct VPARAMS builds into
# its own obj_soc_<hash> (plain obj_soc when empty), and every script target
# is handed that binary as SOC_BIN. The default build is S + Sv32
# (rv32_pkg SOC_S_MODE_EN / SOC_SV32_EN, D82); the nommu SoC is
# VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0".
VPARAMS ?=
# Effective S / Sv32 of the build: the last -GS_MODE_EN= / -GSV32_EN= in
# VPARAMS, else sim_soc's default, read from the package. compliance.py keys
# on these (rv32si, xfail list), not on the text of VPARAMS.
pkg_val = $(shell sed -nE 's/^\s*localparam int unsigned $(1) = ([0-9]+);.*/\1/p' $(CORE)/pkg/rv32_pkg.sv)
vp_val = $(lastword $(patsubst -G$(1)=%,%,$(filter -G$(1)=%,$(VPARAMS))))
S_MODE_EFF := $(or $(call vp_val,S_MODE_EN),$(call pkg_val,SOC_S_MODE_EN))
SV32_EFF := $(or $(call vp_val,SV32_EN),$(call pkg_val,SOC_SV32_EN))
# Effective PMP entries (rv32_pkg::SOC_PMP_N unless -GPMP_N=): regress.py
# skips pmp_isolation without PMP, compliance.py keys rv32mi-pmpaddr on it.
PMP_EFF := $(or $(call vp_val,PMP_N),$(call pkg_val,SOC_PMP_N))
export PMP_N_EFF := $(PMP_EFF)
ifeq ($(S_MODE_EFF)$(SV32_EFF),01)
$(error SV32_EN=1 needs S_MODE_EN=1 -- the nommu SoC is VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0")
endif
OBJ_SOC := obj_soc$(if $(strip $(VPARAMS)),_$(shell printf '%s' '$(strip $(VPARAMS))' | md5sum | cut -c1-8))
TOP := $(OBJ_SOC)/Vsim_top
export SOC_BIN := $(abspath $(TOP))
VFLAGS := --cc --exe --build --top-module sim_top -Mdir $(OBJ_SOC) -CFLAGS -DSOC_BUILD $(VPARAMS) \
	-Wno-WIDTH -Wno-UNUSED -Wno-UNOPTFLAT -Wno-LATCH -Wno-INITIALDLY -Wno-TIMESCALEMOD \
	-Wno-MULTIDRIVEN -Wno-PINMISSING --public-flat-rw --trace \
	-I$(CORE)/pkg -I$(SNAP)/src/rtl/pkg

$(SNAP)/.done:
	@test -n "$(CACHE_REV)" || { echo "no pinned submodule commit"; exit 1; }
	mkdir -p $(SNAP)/src/ips/sdram-controller
	git -C $(CACHE_DIR) archive $(CACHE_REV) | tar -x -C $(SNAP)
	git -C $(CACHE_DIR)/src/ips/sdram-controller archive $(SDRC_REV) | tar -x -C $(SNAP)/src/ips/sdram-controller
	python3 qualify_pkg.py $(SNAP)/src/rtl/pkg/yarv32_cache_pkg.sv \
	    $(SNAP)/src/rtl/native_ram.sv $(SNAP)/src/rtl/cache_cntrl.sv
	touch $@

$(TOP): $(SNAP)/.done ../sim_main.cpp sim_soc.sv ../spi_flash_model.sv ../sd_spi_model.sv $(filter $(CORE)/%,$(RTL))
	verilator $(VFLAGS) ../sim_main.cpp $(RTL)

build: $(TOP)
clean:
	rm -rf obj_soc obj_soc_* snap img linux_run linux_*_run

.PHONY: build clean

# Board SDRAM clock phase (180 deg, the sim default since D46), then the
# in-phase model: the controller's negedge capture must work in both.
regress: $(TOP)
	python3 regress.py
	SOC_PLUSARGS="$(SOC_PLUSARGS) +SDRAM_CLK0" python3 regress.py
.PHONY: regress
compliance: $(TOP)
	S_MODE=$(S_MODE_EFF) SV32=$(SV32_EFF) python3 compliance.py
.PHONY: compliance
# The rv32u* suites in riscv-tests' `v` environment (U mode under Sv32, S-mode
# demand paging): build with `make -C ../sw/compliance v RISCV_PREFIX=...`,
# run on the default (S + Sv32) build.
compliance-v: $(TOP)
	COMPLIANCE_ENV=v S_MODE=$(S_MODE_EFF) SV32=$(SV32_EFF) python3 compliance.py
.PHONY: compliance-v

# Boot the nommu kernel to the BusyBox shell (M10). Its regular runs are on
# the nommu build: make linux VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0". Pass = the shell echoes
# BOOT-OK. Reports cycles to `Run /bin/sh` and to the first prompt, and the
# number of misaligned-access traps the kernel took. ~5-10 min of wall time.
LINUX_IMAGE ?= $(HOME)/yarv-linux/soc/Image
linux: $(TOP)
	python3 linux.py $(LINUX_IMAGE) linux_run
# Same, booted the board's way: M9 loader ROM, Image as a yload frame at
# 2 MiB in the SPI flash model. Copying 1.8 MB over SPI adds a long prefix.
linux-flash: $(TOP)
	python3 linux.py $(LINUX_IMAGE) linux_flash_run --flash
# The board's way since M9b (D42): Image as a yload frame at sector 2048 of
# the SPI-mode SD card model (+SDCARD). SD_ARGS=+SDSC for a byte-addressed card.
linux-sd: $(TOP)
	python3 linux.py $(LINUX_IMAGE) linux_sd_run --sd
.PHONY: linux linux-flash linux-sd

# Effective S / Sv32 of this VPARAMS (sanity check of the parsing above).
print-config:
	@echo "VPARAMS='$(VPARAMS)' S_MODE_EN=$(S_MODE_EFF) SV32_EN=$(SV32_EFF) SOC_BIN=$(SOC_BIN)"
.PHONY: print-config
