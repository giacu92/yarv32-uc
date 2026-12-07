# YARV32-uC — Yet Another RISC-V ~~uController~~ uProcessor

[![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/giacu92/yarv32-uc)

An in-order **RV32IMAC + Zicsr + Zifencei** soft core for the **Sipeed Tang Nano 20K**
(Gowin GW2AR-18C), running at **50 MHz**, that grows into a small SoC able to
**boot Linux** — both nommu and with an Sv32 MMU — from the board's microSD card.

Written in SystemVerilog, verified with Verilator, Spike co-simulation and the
official riscv-tests suite, and running on silicon. A hobby/learning project,
built with Claude Code assistance.

```
OpenSBI v1.8
[    0.000000] Linux version 6.18.64 ...
[    0.945363] Run /bin/sh as init process
BusyBox v1.38.0 (2026-12-04 21:01:08 CET) hush - the humble shell
/ # uname -a
Linux (none) 6.18.64 #1 Fri Dec  4 20:58:26 CET 2026 riscv32
```
<sub>Tang Nano 20K booting from the microSD card (Sv32 build).</sub>

## Headline numbers

| | Result |
|---|---|
| CoreMark (MCU) | **2.40 CoreMark/MHz** (416 331 cycles/iteration, 2000 iterations on the board, `crcfinal 0x4983`) |
| Dhrystone (MCU) | **1.04–1.05 DMIPS/MHz** (537–543 cycles/iteration, depending on GCC version) |
| Core Fmax (MCU) | **53.26 MHz** after place & route against the 50 MHz constraint (+1.224 ns worst setup) |
| Linux SoC timing | +2.269 ns worst setup at 50 MHz (S + Sv32 build); CoreMark under Linux 63.94 it/s (HZ=100) |
| Linux | 6.18 **nommu** (M + U mode) and **Sv32** (OpenSBI 1.8 + S-mode kernel), BusyBox shell |
| Boot from SD | shell **~13 s** after the FPGA starts programming (~3.5 s after programming ends) |
| Boot over UART | ~2.7 min (1.7 MB image at 115200 baud) |
| Device usage (Linux SoC) | 70% logic (14 502 / 20 736), 23 of 46 BSRAM, 1 DSP |

## Features

**Core** (`src/rtl/core/`)
- 3-stage in-order pipeline: Fetch / Decode / Execute.
- 64-bit fetch, 2 outstanding reads, 8-entry instruction buffer; redirects issue at the target in the same cycle.
- RVC expanded at decode; zero-bubble branch targets that straddle a fetch word.
- Branch prediction at decode: **gshare** (512 × 2-bit PHT, 9-bit history) + **8-entry return-address stack**; execute is the golden resolver.
- Execute→decode **forwarding**: zero-bubble distance-1 RAW, including load-use.
- Single-cycle multiply on a DSP, 32-cycle restoring divider.
- Machine-mode traps and interrupts: precise exceptions, `mret`, `wfi`, direct and vectored `mtvec`, software / timer / external interrupts.

**MCU build** (`top_module`) — Harvard 16 KiB I-mem + 16 KiB D-mem in BSRAM, AXI4-Lite
peripherals, the same set and addresses as the Linux SoC:

| Peripheral | Notes |
|---|---|
| UART | 16550-compatible, FIFOs, interrupts |
| CLINT | SiFive-style `mtime` / `mtimecmp` / `msip` |
| PLIC | SiFive-style, priorities + threshold |
| GPIO | 4 header pins, edge/level interrupts |
| SPI | master (SD card, flash, ADC drivers in `sim/sw/common/`) |

More peripherals live in `src/rtl/utils/` with their own testbenches but are not wired
into the current tops: an I2C master, an **FFT coprocessor** (radix-2, Q15, up to 1024
points) and an **I2S receiver**.

**Linux SoC** (`src/rtl/soc/top_soc.sv`)
- Write-back **I/D caches** (16 KiB 2-way each, 2-cycle hits) over the in-package **8 MiB SDRAM** (burst refills, real `fence.i`).
- **A extension** (LR/SC + AMOs), Zicntr counters, **U-mode**, **S-mode + Sv32 MMU** (ITLB/DTLB; on by default, a nommu M-mode build is one knob away).
- Linux-compatible peripherals: 16550 UART, SiFive CLINT and PLIC, SPI, GPIO (see `docs/linux_soc.dts`).
- Boot ROM loader: reads the image from the **microSD card** (SPI mode, raw sectors from 2048, CRC-checked), falls back to the UART.

![Core overview](docs/img/yarv_core_overview.png)

## Repository layout

```
src/rtl/core/      pipeline stages, CPU top, branch predictor, MMU, board top
src/rtl/soc/       Linux SoC top (caches + SDRAM)
src/rtl/utils/     memories and peripherals
src/rtl/bus/       AXI4-Lite bridge and crossbar
src/sub/           yarv32-native-caches (submodule: cache + SDRAM controller)
src/phys/          pin (.cst) and timing (.sdc) constraints
impl/              Gowin synthesis / PnR scripts, yosys resource estimate
sim/               Verilator testbench, oracles, Spike co-sim, compliance
sim/soc/           Linux SoC simulation (regress, compliance, Linux boot)
sim/sw/            firmware: benchmarks, oracles, drivers, boot ROM + loader tools
docs/              Linux assessment and progress log, device tree
```

`CLAUDE.md` holds the detailed architecture and build notes.

## Quick start

Clone with submodules (`git clone --recursive`, or `git submodule update --init`).

### Simulate

Requires Verilator.

```bash
cd sim
make run          # hand-written Harvard oracle
make regress      # every firmware oracle, pass/fail per line
make compliance   # riscv-tests (build sim/sw/compliance first, see below)
```

### Build firmware

Any RV32 GCC works; point `RISCV_PREFIX` at it (the default path is the
author's machine):

```bash
make -C sim/sw/coremark RISCV_PREFIX=/path/to/riscv32-...-
make -C sim/sw/compliance RISCV_PREFIX=/path/to/riscv32-...-
make sw-run       # build the default C program (quicksort) and simulate it
```

Images are built `-march=rv32imac -mabi=ilp32 -mstrict-align` with absolute
addressing (`-mcmodel=medlow`, no PIE).

### Build the bitstream

Gowin EDA (tested with V1.9.11.03), from the repo root:

```bash
export QT_QPA_PLATFORM=offscreen QT_OPENGL=software LIBGL_ALWAYS_SOFTWARE=1
gw_sh impl/synth_check.tcl    # MCU build: rv32imac_Zicsr_Zifencei.gprj
gw_sh impl/pnr_check.tcl
```

The Linux SoC is `linux_soc.gprj`; `impl/remote_pnr_soc.sh` runs synthesis and
PnR for it on a Gowin host. Program the board with `programmer_cli` or the
Gowin programmer. Without the Gowin tools, `impl/yosys_estimate.sh` gives a
resource estimate (no timing).

### Boot Linux on the board

1. Build the boot ROM (`make -C sim/sw/bootrom RISCV_PREFIX=...`), then the
   SoC bitstream, and program it.
2. Pack OpenSBI, kernel, initramfs and device tree into one loader chain:
   ```bash
   sim/sw/bootrom/ychain.py --entry FW --a1 DTB --fw-dynamic INFO KERNEL \
       Image@KERNEL rootfs.cpio@INITRD board.dtb@DTB fw_dynamic.bin@FW > linux.yl
   ```
3. Either write it to an SD card at sector 2048 and power up with the card inserted:
   ```bash
   sudo dd if=linux.yl of=/dev/sdX bs=512 seek=2048 conv=fsync
   ```
   or send it over the UART (no card), then use the same script as a terminal:
   ```bash
   sim/sw/bootrom/yboot.py linux.yl --port /dev/ttyUSB1
   ```

At the shell, mount `/proc` first (`mount -t proc proc /proc`): the kernel
starts `/bin/sh` directly, with no init script. The S1 button resets the core
and re-runs the loader; the bitstream stays loaded until power-off.

The same chain runs in simulation with `sim/soc/opensbi.py` (SD-card model,
shell at ~4.3 s of simulated 50 MHz time). The older nommu kernel boots on the
nommu build: `make -C sim/soc linux VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0"`
(or `linux-sd`).

## Verification

- **riscv-tests**: 73 of 77 pass on the MCU core; the 4 expected failures are design
  choices (Harvard `fence.i`, misaligned access traps, data reads of I-mem, no PMP).
  The SoC passes 81 + 2 expected failures, plus the virtual-memory (`v`) environment.
- **Spike co-simulation**, retire by retire: quicksort, ecall, CoreMark, S-mode, Sv32, AMO stress.
- **Self-checking firmware oracles** (`make regress`): ISA corners (RVC immediates,
  MUL/DIV edge cases, CSRs), branch-predictor recovery, traps and interrupts, peripherals.
- **Peripheral testbenches** in `sim/hw/`, including a bit-exact model plus a
  double-precision DFT reference for the FFT.
- CoreMark and Dhrystone sources are vendored verbatim and hash-checked.

## Status and limitations

- The MCU core is board-verified (CoreMark, peripherals); the I2C, FFT and I2S blocks are verified in simulation only and are not in the current tops.
- The Sv32 MMU build is the default SoC configuration (S + Sv32, +2.269 ns at 50 MHz,
  SD boot 5/5 on the board). The nommu build: `PKG_SET="SOC_S_MODE_EN=0 SOC_SV32_EN=0"`
  for PnR, `VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0"` in `sim/soc`.
- No PMP.
- MCU programs are limited to 16 KiB of code and 16 KiB of data; larger programs need the SoC.
- Misaligned loads and stores trap rather than being split in hardware.

## License

Apache License 2.0 — see [LICENSE](LICENSE). Vendored third-party code
(CoreMark, Dhrystone, riscv-tests, Spike) and the git submodules keep their
own licenses; [NOTICE](NOTICE) lists them.
