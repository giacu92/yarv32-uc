# CLAUDE.md

Guidance for Claude Code in this repo. Kept short on purpose: history lives in git and in `docs/linux_progress.md`; this file holds what an agent needs to work here, the current state, and one-line lessons.

## Project

RV32IMAC + Zicsr + Zifencei RISC-V core (+ A, U-mode; optional S-mode and Sv32 MMU) for a **Gowin GW2AR-18C** (QFN88) on a Tang Nano 20k. Two board tops:
- **MCU** — `src/rtl/core/top_module.sv`, project `rv32imac_Zicsr_Zifencei.gprj`: Harvard, 16 KiB BSRAM I-mem (64-bit RO) + 16 KiB D-mem (`ADDR_W=14`).
- **Linux SoC** — `src/rtl/soc/top_soc.sv`, project `linux_soc.gprj`: same core, the BSRAMs replaced by the cache subproject (`src/sub/yarv32-native-caches`, pinned submodule) over the in-package 8 MiB SDRAM, 2 KiB boot ROM @ `0x80_0000`. Boots Linux 6.18 to a shell from UART or the SD card: the Sv32 MMU chain (OpenSBI + S-mode kernel) on the default build (`SOC_S_MODE_EN = SOC_SV32_EN = 1`, D82), the nommu M-mode kernel on the nommu build.

**Clock:** 25 MHz single-ended from the MS5351M (CLK0, PIN10, LVCMOS33) — not the stock 27 MHz oscillator. On-chip rPLL to **50 MHz**: `IDIV_SEL=4 / FBDIV_SEL=9 / ODIV_SEL=16` (PFD 5 MHz, VCO 800 MHz), `clk_core` period 20 ns. **Four places must agree** or reports constrain the wrong design: rPLL params in the top, `create_generated_clock ... -multiply_by 10 -divide_by 5` in the `.sdc`, `global_freq` in the Tcl wrapper, `"Global_Freq"` in the project's `impl/*_process_config.json` (what a GUI run uses; both say 50.000). `rv32_pkg::UART_CLK_HZ` (= core clock) must track the rPLL too, else the UART baud is wrong and the board goes silent. 25 MHz bypass recipe is in `top_module`.

**Frozen MCU configuration (2026-09-14, PnR run 8 — the reference every later run compares against; `impl/runs/mcu-run8-frozen`):** `BP_EN=1`, `MUL_SHARED_DSP=1`, `BP_PUSH_LOOKUP=1`, `EXEC_REDIR_INCYCLE=1`, `LSU_LIVE_LOAD=1`, PHT 512×2b / GHR 9 / RAS 8. **53.259 MHz against the 50 MHz constraint, worst setup +1.224 ns**, hold +0.211, TNS 0. **CoreMark 416331 cyc/iter = 2.40 CM/MHz** (2000 iter, `crcfinal=0x4983`, GCC 16.1.0 -O3), board-verified. Dhrystone ~1.04-1.05 DMIPS/MHz. That build predates this branch's peripheral map, A, U and S.

**Current limiter (MCU run 8 and SoC soc-r17v alike): fetch buffer head → decoder cone.** Every worst setup path starts at a fetch `head_q` bit (fanout 150-300) and goes through the decoder into decode flops, fetch `req_pc_q`/`pc_q`, or the I-mem/I-cache request. The ALU, DSP and regfile are not in the top-25. Routing is 54-63 % of each path, so fanout/placement is the lever. `FE_HEAD_REG=1` (registered head+1) was measured on the SoC: no gain.

**SoC state (2026-12-07, soc-r34v, S + SV32, caches 16 KiB 2-way, 2-cycle I+D cache hits `CACHE_HIT_LAT2=3`, registered fetch outputs `SOC_FE_OUT_REG=1`):** worst setup +2.269 ns, hold +0.307, BSRAM 23/46 (owner cap 25-30), logic 14 502/20 736; Linux boots on the board from SD 5/5 (`uname`: 6.18.64 riscv32). Linux CoreMark (2000 iter, `/bin/coremark`, HZ=100 kernel, chain t9-hz100 built by `linux/mkchain.sh`) 63.94 it/s (59.95 at HZ=250, D83); bare-metal sim 534k cyc/iter. The bitstream is in the board's external flash.

## Structural knobs — `src/rtl/pkg/rv32_pkg.sv`

All A/B knobs live in the package so board tops and sim cannot diverge: `BP_EN`, `MUL_SHARED_DSP`, `BP_PUSH_LOOKUP`, `EXEC_REDIR_INCYCLE`, `LSU_LIVE_LOAD`, `FE_HEAD_REG` (0), `FE_OUT_REG` (0; the SoC uses `SOC_FE_OUT_REG` = 1), `CACHE_HIT_LAT2` (3, SoC only), `SV32_PRED_INCYCLE` (1), `S_MODE_EN` (0), `SV32_EN` (0, needs S) — MCU/module defaults; the SoC uses `SOC_S_MODE_EN` / `SOC_SV32_EN` (1), `ITLB_N`/`DTLB_N` (4, set by timing), `PMP_N` (4 on the MCU, 0 = no PMP and no pmp CSRs; the SoC uses `SOC_PMP_N` = 0) / `PMP_G` (1 = 8-byte granule, the minimum: one I-side check covers a 64-bit fetch block), `ZILX_EN` (0 on this branch — the AMO opcode belongs to A; Zilx funct5 10010/11010 do not collide), BP geometry `BP_PHT_DEPTH`/`BP_PHT_IDX_W`/`BP_GHR_W` (=IDX_W)/`BP_RAS_DEPTH`.
- **Every module's own parameter default must equal the package value.** A mismatch is invisible while the tops override it, and bites the first standalone or new instantiation.
- Sim A/B: `make VPARAMS="-GS_MODE_EN=1 -GSV32_EN=1"` (MCU S + SV32) / `make -C sim/soc VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0"` (nommu SoC); each VPARAMS gets its own obj dir. PnR A/B: `PKG_SET="SOC_S_MODE_EN=0 SOC_SV32_EN=0"` (nommu SoC) on `impl/remote_pnr_soc.sh` edits the staged copy only.
- `UART_BAUD`=115200 is the BOARD baud; `sim_top` deliberately defaults to 3.125 MBaud (DL=1). Never copy the sim value into the package.
- PHT depth and TLB size are **timing parameters**, not accuracy parameters.

## Build flow (Gowin EDA)

IDE-only, no RTL Makefile. Toolchain on remote host `giacomo@192.168.10.36`: `gw_sh` at `/home/giacomo/gowin_ide/IDE/bin/gw_sh` (V1.9.11.03). Run headless with `QT_QPA_PLATFORM=offscreen QT_OPENGL=software LIBGL_ALWAYS_SOFTWARE=1`.
- **Preferred: `impl/remote_pnr.sh <git-ref> <tag> [top]`** (MCU) and **`impl/remote_pnr_soc.sh <git-ref|WORKTREE> <tag>`** (SoC, also `PKG_SET=...`; needs `sim/sw/bootrom/build/bootrom.hex` built first). Each builds in a fresh `~/gowin_proj/<tag>/`, refuses an existing tag, ships the INIT_FILE hex from this tree (an I-mem without init may be optimised away), sets `-gen_text_timing_rpt 1`, and copies reports to `impl/runs/<tag>/` (gitignored). Read `*.tr.txt` / `*.timing_paths` for the per-cell path dump — `.tr.html` has only the summary.
- Manual: rsync to `~/gowin_proj/rv32imac_Zicsr_Zifencei/`, then `gw_sh impl/synth_check.tcl` and `gw_sh impl/pnr_check.tcl` (`-place_option 2` timing priority, `-route_option 1` route by timing — algorithm selectors, not effort levels). **Both no-op if outputs exist — delete them by filename first.** `gw_sh -pnr -do` is not a valid flag in this version. `impl/pnr/cmd.do` is an OUTPUT; editing it changes nothing.
- Synthesis errors: `impl/gwsynthesis/*_syn.rpt.html`. **The `.sdc` must be a `<File type="file.sdc">` in the `.gprj`**, or PnR silently falls back to unconstrained 100 MHz.
- **Gowin PnR here is deterministic** (same tree + options = same slack to the ps). Any netlist change re-places the design and moves slack by ~0.7 ns, so a single run is not evidence about a small RTL change in either direction. One variable per run.
- **`impl/yosys_estimate.sh`** (`impl/yosys_estimate_soc.sh` for the SoC): sv2v + yosys `synth_gowin`, ~40 s, no Gowin host, can diff against a `git archive` baseline. **Trust BSRAM/DSP/FF columns; do not trust LUT counts; it gives no timing.** It is evidence, not proof, of inference — GowinSynthesis has rejected shapes yosys accepted. It strips the regfile's `ram_style` attribute (yosys has no async-read RAM) and de-duplicates `synth_gowin`'s trailing `stat`.
- Constraints (`src/phys/`): `clk_i` PIN10, `rst_i` PIN88 (active-high, S1), `uart_txd_o` 69 / `uart_rxd_i` 70; `rst_i`/`led_o`/`uart_rxd_i` false-pathed. SoC SDRAM ports (`O_sdram_*`/`IO_sdram_dq`) are bound by NAME, not `.cst` — never rename them.

## Simulation (Verilator, `sim/`)

- `sim/sim_top.sv` (MCU wrapper, `$readmemh` via `+IINIT=`/`+DINIT=`, peripheral models), `sim/sim_main.cpp` (clk/rst, retire log, **stall-cause histogram + CPI decomposition**, stops on 8 identical retires = park, or `MAX_CYC`, default 4000; `NO_VCD=1`, `UART_RX="..."`, `UART_BIT_CYCLES=432` board-accurate (DL=27 × 16), `PROBE=<addr>` reads a D-mem word). Taxonomy in `sim/README.md`.
- `cd sim && make run` — hand-crafted Harvard oracle (`sim/imem.hex`/`dmem.hex`). From repo root: `make sw-run`, `make sw-all && make regress`.
- **`make regress`** — the in-house oracle set (`REGRESS_TESTS` in `sim/Makefile`, currently 21 entries, plus `uart_echo` special-cased on its `GOOD` TX and `harvard_oracle`: 23 results; `pmp_isolation` SKIPs on `PMP_N=0`). Checks are `probe@addr=value` (reads the RTL's D-mem — never substitute a trace grep: the `li 0x600D` retires even if the store didn't), `trace:x10=600d` (quicksort), or `park`. Unbuilt images SKIP. `VPARAMS=` forwards an A/B. `fft`/`i2s`/`i2c_*`/`guitar_tuner` are not in the list: those peripherals are not instantiated on this branch.
- **`make compliance`** — riscv-tests as a pinned submodule in `sim/sw/compliance/riscv-tests/` (`riscv-tests.sha256`) (`make -C sim/sw/compliance verify-upstream` guards edits); build with `make -C sim/sw/compliance RISCV_PREFIX=...` (rv32ui/um/ua/uc/mi/si; rv32si runs only with `S_MODE_EN=1`). `tohost` pinned at D-mem 0x2000. Expected failures (`COMPLIANCE_XFAIL`): `fence_i`, `ma_data`, `rvc` case 6 (all Harvard / misaligned-traps), `pmpaddr` only on `PMP_N=0` builds (MCU `-GPMP_N=0`, the SoC), plus `rv32mi-illegal` and (without SV32) `rv32si-dirty` on S builds. An unexpected pass (XPASS) fails the target — update the list. Built `-march=rv32im…` without C so `add` tests `add`, not `c.add`.
- **SoC sim `sim/soc`:** builds S + SV32 by default; `compliance` keys rv32si / XFAIL on the build's effective S/SV32 (VPARAMS `-G`, else the package), and `SV32_EN=1` without S is rejected. `make regress` (runs both SDRAM clock phases: 180° default = board, then `+SDRAM_CLK0`), `make compliance`, `make compliance-v` (upstream `v` env), `make linux` / `linux-flash` / `linux-sd` (`LINUX_IMAGE`, default `~/yarv-linux/soc/Image`, the nommu kernel: run with the nommu VPARAMS); the MMU chain boots through `opensbi.py`. Cache RTL comes from the submodule's PINNED commit, not its working tree.
- **Cosim vs Spike** (`sim/cosim/`: quicksort, ecall, coremark, amo_stress, smode, sv32, pmp (`--pmpregions=4 --pmpgranularity=8`); `make cosim` → PASS N retires). Spike is in-tree: `sim/cosim/riscv-isa-sim-install/bin/spike`. Harvard images need `.data` at 0x2000 so Spike's unified space matches; retire counts depend on the compiler that built the image.
- **HW TBs** (`sim/hw/*_tb`): native_mem, native_ram64, ram, uart, uart16550, i2c, spi, gpio, plic, plic_sifive, clint, dport, fft, i2s. Not covered by `make regress` — run separately.
- **Firmware oracles** (`sim/sw/isa/*`, `intr/*`, `peri/*`; self-checking, `0x600D`/`0xBAD` at 0x2000 or 0x3000). Every new oracle must be shown non-vacuous by a mutant that makes it fail. Compiled benchmarks never reach M-extension corners (div by zero, MULH*), hence `mul_ops`/`div_ops`.
- **Template for arithmetic RTL (`sim/hw/fft_tb`)**: a bit-exact model of the datapath AND an independently formulated reference (e.g. double-precision DFT with tolerance). Brute-force the model against the reference before writing the oracle.

### Toolchain and firmware rules
- Default `RISCV_PREFIX` (`~/_toolchains/riscv32-zilx/out/...`) **does not exist on this machine**; use `RISCV_PREFIX=~/_toolchains/riscv32-ilp32d--glibc--stable-2025.08-1/bin/riscv32-buildroot-linux-gnu` (GCC 14.3.0) for any `sw/` or `cosim/` make.
- Build include `sim/sw/common/sw_build.mk` (`ARCH`/`C_SRCS`/`LINK_LD`/`EXTRA_CFLAGS`/...; stamps `build/.config` so a flag change rebuilds). Flags: `-nostdlib -ffreestanding -fno-pie -no-pie -Wl,-N`, **medlow absolute addressing** (the glibc toolchain defaults to PIE, which breaks the Harvard split). **`-mstrict-align` is load-bearing** — misaligned loads/stores trap.
- **Linker relaxation is ON** (`call` → `jal`, predictable). gp-relative relaxation is inert: no `__global_pointer$`, `start.S` never sets gp — do not define one without setting gp.
- Every `link.ld` must collect `.srodata*`/`.sdata*`/`.sbss*` into `.rodata`/`.data`/`.bss`. `start.S` zeroes `.bss` and `a0`/`a1`, `sp = 0x4000` (top of 16 KiB D-mem; higher addresses alias silently). Harvard: I-mem holds only `.text`.
- Benchmarks: `sim/sw/coremark` (`eembc/` vendored verbatim, `make verify-eembc`), `sim/sw/dhrystone` (`sifive/` vendored, `make verify-sifive`, `-std=gnu17`, word-at-a-time strcpy, DMEM at 0 so not cosimmed). A modified workload is not comparable. CoreMark `CLK_HZ=50000000`; valid `ITERATIONS` 1197-10277 at 50 MHz.
- Peripheral driver headers (header-only `static`) in `sim/sw/common/`, manual in `LIBRARIES.md`.

## Code formatting and conventions
- Verible policy in `verible.flags` (4-space, 100 col, aligned) — edit that file, not CLI flags. `make format` / `make format-check` / `make format-diff`. Binary not in apt: `~/tools/verible` on the build host.
- Every RTL file: `` `resetall `` / `` `timescale 1ns/1ps `` / `` `default_nettype none `` + `import rv32_pkg::*;`. Ports `_i`/`_o`, flops `_q`, next-state `_d`, instances `u_*`, stage debug taps `fe_`/`de_`/`ex_` (internal; `dbg_stall_o` is the only exported one).
- `make -C sim lint` is advisory (Verilator UNUSED/UNDRIVEN); act only on a whole signal nothing reads.

## Architecture

CPU top `rv32imac_zicsr_zifencei.sv`: fetch + decode + execute + reg_file + csr_regfile + trap_unit + branch_predictor (+ `mmu.sv` with `SV32_EN`). Three ports: native `imem` (64-bit RO), native `dmem` (32-bit, byte strobes), AXI4-Lite `axi_peri`. LSU steers on `addr[PERI_ADDR_BIT=28]`.
- **`fetch_stage.sv`** — 64-bit, 2-outstanding, depth-8 (32-bit word) instruction buffer; redirect kills the buffer, launches the target in the same cycle and drops the killed path's responses by counting (`stale_q`). In-flight PCs ride a depth-2 FIFO (`req_pc_q` = oldest outstanding, `req_pc2_q`), so a variable-latency I-cache is fine. Split PC stamp: the half containing the fetch PC is stamped `req_pc_q`. Range check and the PMP X check (`pmp_addr_o` = `req_pc_q`, flop-sourced) sit on the response side; the fault rides the buffer entry. With `BP_PUSH_LOOKUP` the PHT is read at buffer push and the bit rides in the entry.
- **`decode_stage.sv`** — RVC expand-then-decode with a hold buffer; branch-target span is zero-bubble, sequential span is 1 bubble. Predicts at decode (direct targets, PHT direction, RAS returns), off the regfile path. A predicted-taken redirect must also flush the RVC hold buffer. Unimplemented/read-only CSR writes trap illegal. **Forwarding**: distance-1 execute→decode bypass, zero bubble.
- **`execute_stage.sv`** — golden branch resolver (mispredict → redirect, training at resolve); unified FSM for DIV/LSU/CSR. D-mem loads launch live from `alu_result`; stores and all peri accesses go through a capture state. Misaligned access traps. PMP (`PMP_N`>0) checks `mem_addr_q`: a denied live load completes on the bus, then traps (cause 5) with no writeback; stores/AMOs/peri are stopped in the capture state before anything is driven (cause 7); a pmp CSR write refetches like `satp`. A pending interrupt does not preempt a mem op.
- **`alu.sv`** — single-cycle MUL (DSP), 32-iteration restoring DIV. `ea_o` taps the adder before the result mux for the LSU.
- **`csr_regfile.sv`** — registered read (data next cycle), M (+U, +S with `S_MODE_EN`) CSRs, `mcycle(h)`/`minstret(h)`, Zicntr shadows (`time` = CLINT mtime). **`misa` is built from letters: MXL=RV32, I, M (bit 12), A, C, U, plus S when `S_MODE_EN`** — earlier values set bit 13 (N) instead of M. `minstret` counts on the commit-cycle pulse.
- **`branch_predictor.sv`** — gshare PHT + GHR + RAS; execute is the golden resolver, so a wrong PHT can only cost accuracy, never correctness.
- **`trap_unit.sv`** — combinational trap/interrupt entry + mret/sret; priority MEI>MSI>MTI. **WFI wakes on `mip & mie` regardless of `mstatus.MIE`.**
- **`pmp_check.sv`** — combinational PMP matcher (OFF/TOR/NAPOT, NA4 WARLs to NAPOT since G=1; lowest match wins; M allowed unless L; S/U need a match). Instances: I (fetch PC), D (`mem_addr_q`, privilege = MPP under MPRV), and with `SV32_EN` three in `mmu.sv`'s path (I PA, D PA, page-table walker as an S read). The CSRs live in `csr_regfile.sv` (L locks cfg and pmpaddr, and pmpaddr[i-1] under a locked TOR). **Reset is all-OFF (spec), unlike Spike's open pmp0: firmware that drops to U/S must open PMP first** (`sim/sw/common/pmp_open.h` `PMP_OPEN_ALL`; the compliance env's `INIT_PMP`; both trap-skip on `PMP_N=0`).
- `native_ram.sv` — parametric Harvard slave (`DATA_WIDTH`, `READ_ONLY`, `OUTSTANDING`, `ADDR_W`, must match fetch's `IMEM_ADDR_W`). `reg_file.sv` — 32×32, 2 async reads, BSRAM, no runtime reset.
- Bus: `axi4_lite_master_bridge.sv` (native↔AXI4-Lite, single outstanding), `axi4_lite_xbar.sv` (parametric 1→N, flat-vector master side; override `N`/`BASES`/`SIZES` together; unmapped → DECERR), `dport_32to64.sv` (SoC D-port).

**Peripheral map on this branch (both tops, `rv32_pkg.sv`):** UART 16550 `0x1000_0000` (4 KiB, `ns16550a`, reg-shift 2), SPI `0x1000_6000`, GPIO `0x1000_7000` (4 pins), CLINT `0x1001_0000` (64 KiB, sifive layout: msip +0, mtimecmp +0x4000, mtime +0xBFF8), PLIC `0x1040_0000` (4 MiB, `axi4_lite_plic_sifive`, context 1 → SEIP with S). Rest of `0x1xxx_xxxx` DECERRs (`amo_ops` relies on `0x1000_4000`). The MCU-era blocks — `clint_timer`/`msip_peri`, `axi4_lite_plic` (PLIC_SRC IDs UART 1/I2C 2/SPI 3/GPIO 4/FFT 5/I2S 6), `axi4_lite_i2c`, `axi4_lite_fft` (`0x1000_A000`, 8 KiB), `axi4_lite_i2s` (`0x1000_C000`), `axi4_lite_uart` — are kept as source with their constants but **not instantiated by any top here**.

### Invariants (each one was a silicon or synthesis bug)
- **A value downstream of `alu_result` may be consumed only in the cycle it is produced**; a later cycle must latch it. Load byte select reads **`mem_addr_q[1:0]`, never `alu_result`** (sim settles any depth, silicon does not).
- **A bus is either fully registered or fully driven from one cycle's values, and idle = zero.** "The receiver ignores that field" is a property of today's receiver (a mixed-lifetime bundle reboot-looped the board with sim clean).
- Before deleting a launch flop, ask which **control** signals (stall/retire/commit) become functions of the value it held — not how deep the datapath gets. Only flop- or PC-derived addresses belong on a BSRAM/I-mem address pin (long physical tail).
- **BSRAM: read-enable and write-enable must be the SAME condition inverted** (one WRITE_MODE field; Gowin DPB supports only 2'b00/2'b01). **GowinSynthesis does not stitch a 1024×32 true dual-port** and has no byte enables on DPB — it silently falls back to flops; slice to 16-bit arrays in RTL (`fft_dpram.sv`).
- **A SystemVerilog part select is unsigned** — sign-extend explicitly (`axi4_lite_fft.sv`).
- **Divider's 32-bit partial remainder is bounded by the 32-bit dividend × 32 iterations**; change either and `rem_part` must grow to XLEN+1.
- Simulation elaborates RTL, not the netlist: memory inference must be checked in the synthesis resource table / `.vg` (`src/sub/yarv32-native-caches/scripts/gatesim.sh` does gate-level sim).

### Linux SoC — durable lessons
Running log and decisions: `docs/linux_progress.md`; plan and go/no-go: `docs/linux_assessment.md`. Board top `src/rtl/soc/top_soc.sv` + `linux_soc.gprj`, sim `sim/soc`, PnR `impl/remote_pnr_soc.sh` (`PKG_SET`).
- nommu M-mode Linux still needs U-mode (`start_thread` clears MPP; kernel only handles ecall cause 8).
- Model every board clock phase in sim (SDRAM clocked at 180° on the board; missing 2-flop MISO sync is the same class). Diagnostic: `sim/sw/sdram_probe`.
- A loader's "CRC good" proves the bytes received, not the bytes stored. `yboot.py --no-wait` is only safe once the loader shows its `Y` prompt.
- A coherence check must make sure the state it checks exists when it checks it — mutation-check every phase separately.

## Lessons (one line each)
- Read the PnR **endpoint list**, not the slack number; removing delay from a non-binding path buys exactly zero.
- **A knob verdict expires when the limiter moves** — re-measure, never inherit (three measured regressions shipped once the critical path moved).
- On this device DSP count and DSP contribution to the critical path are near-independent; folding multipliers saves area, not slack.
- A silicon-only failure: bisect against a known-good build before theorising (causes: inference, timing, bitstream).
- When HW and sim disagree, suspect a value whose lifetime differs, and treat the reporting path as untrusted.
- Prove timing rewrites with an equivalence assertion against the old expression under `ifdef VERILATOR`; identical traces alone do not.
- Compare benchmark **cycles**, not IPC, across changes that alter instruction count.

## Open work
- **PHT partly in BSRAM at depth 512?** Run 8's report places `u_bp/pht_q_pht_q_0_0_s` on a BSRAM site. Unverified; bounded to accuracy (never correctness). Close by diffing a sim CoreMark cycle count against the board's at the same ITERATIONS, or grepping the `.vg` (`impl/runs/<tag>/pht_primitives.txt` from the remote scripts). If benign, depth 1024 is worth a run.
- **SoC timing:** D80 (`FE_OUT_REG`) took the `head_q` → decoder cone out of the top paths (soc-r34v); near-critical now: `priv_q` → PLIC `insvc_q`, D-cache → `mem_wdata_q`, execute stall/redirect → pop count → the new fetch output flops. This netlist family's placement spread is ~2 ns. `SV32_PRED_INCYCLE=0` costs 7 % CoreMark and was rejected.
- FFT / I2S / I2C blocks: sim-verified, never PnR'd on any branch, not instantiated here.
- Deferred: cross-word sub-word accesses, vectored-mode interrupt cosim, sequential RVC span bubble (dual-issue), MMIO gap in cosim (Spike has no such devices).
