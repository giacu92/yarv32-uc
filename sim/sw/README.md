# Firmware tree (`sim/sw`)

Builds bare-metal RISC-V programs into the two `$readmemh` files the sim
loads: `build/imem.hex` (code, 64-bit words → I-mem) and `build/dmem.hex`
(data, 32-bit words → D-mem).

## Build

```
make -C sim/sw                 # every group in GROUPS (sim/sw/Makefile)
make -C sim/sw/isa             # one group (isa, intr, peri)
make -C sim/sw/quicksort       # one program
make show                      # (in a program dir) disassemble build/program.elf
make sw-run                    # (repo root) build quicksort and run it in the sim
```

Run any image from `sim/`:

```
make run RUN_ARGS="+IINIT=sw/intr/trap/build/imem.hex +DINIT=sw/intr/trap/build/dmem.hex"
```

Each leaf Makefile sets a few variables and includes `common/sw_build.mk`
(`ARCH`, `C_SRCS`, `S_SRCS`, `LINK_LD`, `DMEM_BASE`, `EXTRA_CFLAGS`,
`EXTRA_LDFLAGS`, `EXTRA_LDLIBS`; see its header). A flag change forces a
rebuild via the `build/.config` stamp.

**Toolchain.** Default `RISCV_PREFIX` is
`~/_toolchains/riscv32-zilx/out/bin/riscv32-unknown-elf` (the author's
machine); override it for any other rv32 toolchain, e.g. the buildroot glibc
`riscv32-buildroot-linux-gnu`. `sw_build.mk` adds `-fno-pie -no-pie -Wl,-N`
because a glibc toolchain defaults to PIE and emits a `PT_PHDR` segment, both
wrong for a flat Harvard image that needs medlow absolute addressing. Linker
relaxation is on (calls become predictable `jal`). `gp` relaxation is inert:
no linker script defines `__global_pointer$` — don't add one without setting
`gp` in `start.S`.

## Shared assets (`common/`)

- `start.S` — `_start` at 0: zero `.bss`, `sp = 0x4000` (top of the 16 KiB
  D-mem), zero `a0`/`a1`, `call main`, park.
- `link.ld` — `.text` → I-mem 0, data → D-mem `0x2000` (keeps Spike's single
  address space disjoint). Collects `.srodata*`/`.sdata*`/`.sbss*` into
  `.rodata`/`.data`/`.bss`; without that, small objects never reach
  `dmem.hex`.
- `bin2hex.py` — `.bin` → `$readmemh`; `--base` sets the `@` index,
  `--pad-words N --pad-value W` pads board images to the full I-mem depth.
- `ee_printf.c` — integer `printf` over the UART (CoreMark, Dhrystone).
- Peripheral and device headers (`uart.h`, `sys.h`, `timer.h`, `plic.h`,
  `gpio.h`, `spi.h`, `i2c.h`, `fft.h`, `i2s.h`, device drivers) — see
  [`common/LIBRARIES.md`](common/LIBRARIES.md).

## Programs

| Dir | What |
|---|---|
| `quicksort/` | recursive quicksort over a 256-word LCG array; returns `0x600D` in `a0`. `PRINT_ARRAY=0` drops the UART dump (needed for cosim). |
| `coremark/` | EEMBC CoreMark. `eembc/` is vendored verbatim; `make verify-eembc` fails the build on any edit. Knobs: `ITERATIONS`, `COSIM=1` (no `mcycle`, `-O2`, for `cosim/coremark`). Built `-O3 -mstrict-align` (the core traps on misaligned access). |
| `dhrystone/` | Dhrystone 2.1. `sifive/` vendored verbatim, `make verify-sifive`. Knob `DHRY_ITERS` (≈184 k for a 2 s run at 50 MHz). Links its own `dhry_link.ld` (D-mem from 0 for its 10 KiB `.bss`), so it is not co-simulated. |
| `yarvmon/` | wozmon-style serial monitor (hex examine, `:` deposit, `.` dump, `R` call); board firmware, padded I-mem image. |
| `sha256/` | interactive UART SHA-256 monitor |
| `amo_stress/` | LR/SC + AMO stress for `cosim/amo_stress`; returns `0x600D` in `a0` |
| `guitar_tuner/` | I2S mic → CIC → FFT → SSD1306 tuner. `build/` is the board image, `build-sim/` (`-DTUNER_SIM=1`) the self-check with a synthetic source. Needs the FFT/I2S/I2C blocks, which this branch's `sim_top` does not have. |

Oracles (self-checking; `0x600D`/`0xBAD` at the address `make regress` probes):

| Dir | Checks |
|---|---|
| `isa/bp_pred` | predictor never changes architectural state (9 cases incl. RAS, mispredict with 2 reads outstanding) |
| `isa/mul_ops`, `isa/div_ops` | M extension incl. `MULH*` and divide corners (`REM x,0`, overflow, divisor > 2³¹) |
| `isa/csr_ops` | machine CSR values and behaviour, checked by value |
| `isa/amo_ops` | LR.W / SC.W and the nine AMOs |
| `isa/fencei_ops` | `fence.i` flush + refetch in every fetch context |
| `isa/rvc_scramble` | every RVC immediate bit in isolation |
| `isa/span_target` | 32-bit instruction at offset 2/6 of a fetch word after a branch |
| `isa/ifault`, `isa/ifault_hold` | instruction access fault; fault vs a stashed RVC half (`gen_hex.py`, no toolchain) |
| `isa/isa_probe` | board bring-up probe reporting through fixed strings (check: `park`) |
| `isa/umode_ops` | M↔U transitions, U ecall, CSR/mret/wfi protection |
| `isa/smode_ops` | S-mode, delegation, `sret`, TVM/TSR/TW (core built `S_MODE_EN=1`) |
| `isa/sv32_ops` | Sv32 translation, faults, SUM/MXR/MPRV (`S_MODE_EN=1 SV32_EN=1`) |
| `intr/trap` | ecall, load-misaligned, illegal, MSIP + WFI |
| `intr/timer` | `mtimecmp` → MTIP wake |
| `intr/wfi_trap` | WFI wake vs a sync trap behind it (`gen_hex.py`, no toolchain) |
| `peri/uart_echo` | echo by polling and by MEIP interrupt; run with `UART_RX='abcdefgh'`, TX ends `GOOD` |
| `peri/plic_gpio` | GPIO edge → PLIC → MEIP, claim/complete |
| `peri/spi_loop` | `spi.h` against the MISO=MOSI loopback, all four modes |
| `peri/i2c_reg`, `peri/i2c_scan`, `peri/fft`, `peri/i2s` | need peripherals not in this branch's `sim_top` |
| `peri/gpio_blink` | board blinker; never parks |

`isa/umode_ops`, `isa/smode_ops` and `isa/sv32_ops` are not in
`isa/Makefile`'s `TESTS`; build them with `make -C sim/sw/isa/<name>`.

SoC-only programs (run on `sim/soc`, not on `sim_top`): `soc_torture`,
`soc_memtest`, `soc_sdtest` (SD card model), `sdram_probe` (ROM-only SDRAM
diagnostic), `bootrom` (the `yload` loader ROM), `sbi_payload`
(S-mode payload for OpenSBI). `compliance/` is the riscv-tests harness — see
its README.

Build artefacts (`build*/`) are gitignored.
