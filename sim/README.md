# Simulation (Verilator)

Two tops share one harness (`sim_main.cpp`): **`sim_top.sv`**, the core on
native BSRAM-style memories (64-bit read-only I-mem, byte-strobed D-mem) —
the fast in-house bench — and **`soc/sim_soc.sv`**, the Linux SoC with caches,
SDRAM controller + model, boot ROM, SPI flash and SD card models (see
[SoC sim](#soc-sim-simsoc)).

Peripherals on `sim_top` (bases from `rv32_pkg`, behind the parametric
`axi4_lite_xbar`; unmapped addresses return DECERR):

| Slave | Base | Notes |
|---|---|---|
| `axi4_lite_uart16550` | `0x1000_0000` | 16550, reg-shift 2; TX bytes logged to `sim_uart_tx.txt`, RX driven by `UART_RX` |
| `axi4_lite_spi` | `0x1000_6000` | MISO looped to MOSI |
| `axi4_lite_gpio` | `0x1000_7000` | 4 pins looped back with pull-up semantics |
| `clint` | `0x1001_0000` | SiFive layout: msip `+0x0`, mtimecmp `+0x4000`, mtime `+0xBFF8` |
| `axi4_lite_plic_sifive` | `0x1040_0000` | SiFive PLIC; sources 1 UART, 3 SPI, 4 GPIO |

The I2C, FFT and I2S blocks are not instantiated in this top; only their
standalone TBs under `hw/` build them.

## Build and run

Needs `verilator`, `make`, `g++`.

```
cd sim
make run                                   # hand-written Harvard oracle (imem.hex/dmem.hex)
make run RUN_ARGS="+IINIT=sw/quicksort/build/imem.hex +DINIT=sw/quicksort/build/dmem.hex"
make wave                                  # open sim_top.vcd in GTKWave
make lint                                  # advisory Verilator UNUSED/UNDRIVEN report
make clean
```

From the repo root: `make sw-run` (build + run quicksort), `make sw-all`
(build everything). Firmware: [`sw/README.md`](sw/README.md).

**`VPARAMS`** passes `-G` overrides (A/B knobs from `rv32_pkg`, UART timing).
Each distinct `VPARAMS` builds into its own `obj_dir_<hash>`, so switching
configurations never runs a stale model:

```
make run VPARAMS="-GBP_EN=0"                      # predictor off
make regress VPARAMS="-GS_MODE_EN=1 -GSV32_EN=1"  # S-mode + Sv32 core
```

### Run-time controls

Environment variables read by `sim_main.cpp`:

| Variable | Effect |
|---|---|
| `MAX_CYC=<n>` | cycle bound (default 4000). The run also stops on park: 8 identical retires. |
| `NO_VCD=1` | skip the waveform dump (needed for long runs) |
| `INSTR_LOG=0/1` | per-cycle fetch/decode/retire transcript; default on for the Harvard oracle only |
| `PROBE=<addr>[,<addr>...]` | print D-mem words at exit (`probe[0x...] = 0x...`) |
| `RTL_TRACE=<file>` | one line per retire (`0x<pc> x<n> 0x<val>`), used by cosim and `regress` |
| `UART_RX="..."` | type this string as 8N1 frames; C escapes decoded (`\r` = Enter) |
| `UART_RX_PACED=0` | send frames back-to-back instead of waiting for RX FIFO room (provokes overrun) |
| `UART_RX_START=<cyc>` | keep the line idle this long before the first frame |
| `UART_RX_WAIT=<str>` | (SoC) wait until the console prints `<str>`, then apply `UART_RX_START` |
| `UART_BIT_CYCLES=<n>` | clocks per bit in the RX driver; default 16 (16550 with DL = 1) |
| `WFI_HALT_N`, `WFI_STUCK_N` | bounds for the WFI liveness checks (default 4000 / 64 cycles) |

Plusargs: `+IINIT=<hex>` / `+DINIT=<hex>` select the images (`$readmemh`;
I-mem 64-bit words, D-mem 32-bit). `+MEM_FUZZ=<seed>` puts random latency
on both memories (`mem_fuzz.sv`).

Board-accurate UART (115200 at 50 MHz, DL = 27, 432 clocks/bit):

```
make VPARAMS="-GUART_BAUD=115200"
NO_VCD=1 UART_BIT_CYCLES=432 UART_RX='2000\r' MAX_CYC=400000 \
  ./obj_dir_*/Vsim_top +IINIT=sw/yarvmon/build/imem.hex +DINIT=sw/yarvmon/build/dmem.hex
```

(Use the `obj_dir_<hash>` that build created.) Every run ends with retire
count, IPC, the stall histogram and CPI decomposition below, predictor/RAS
stats, and the WFI-halt check (`WFI-HALT FAIL` exits non-zero).
`gtkwave_alu_op.txt` / `gtkwave_opcode.txt` are GTKWave translate filters.

## Stall analysis

Every no-retire cycle is charged to exactly one bucket, first match in this
order, so retire cycles plus the buckets equal the run length:

| Bucket | Signal | Meaning |
|---|---|---|
| `load-wait` | `mem_running` | load issued, waiting for `rvalid` |
| `lsu-launch` | bus drive / peri capture, not a store | LSU issue cycle |
| `lsu-mistrap` | `misaligned_trap` | misaligned access raising its trap (`EX_MEM_TRAP`) |
| `div/rem` | `div_running \| alu_start` | multi-cycle divide (33 cycles each) |
| `csr-read` | `csr_start` | registered CSR read (`EX_CSR_WAIT`) |
| `wfi-halt` | `wfi_stall` | halted until an interrupt is pending |
| `rvc-hold` | `resource_stall` | compressed upper half held against a fresh word |
| `rvc-span` | `span_wait` | 32-bit instruction straddling a word boundary |
| `redirect` | branch/trap redirect until next retire | flush + refill |
| `imem-starve` | buffer empty, no redirect | fetch fell behind |
| `decode-bubble` | `~decoded_valid` | words available, no instruction out |
| `other` | residual | decode produced one, execute retired nothing |

**CPI decomposition** prints the same buckets divided by retires; 1.000 plus
the buckets is the CPI. Compare designs with this, not with `stalled N/M
cycles` — `dbg_stall_o` does not see fetch bubbles. Event counters (loads,
stores, divides, CSR ops, redirects) let a bucket be read per operation.
Identity check: `div/rem` == 33 × divides. Benchmark
numbers: top-level `CLAUDE.md`; predictor A/B: [`bench_ipc_ab.md`](bench_ipc_ab.md).

## `make regress`

Runs every self-checking oracle, one line each, non-zero exit on any failure.
Build the images first (`make sw-all` from the repo root, or `make -C sw`).

```
make regress
make regress VPARAMS="-GLSU_LIVE_LOAD=0"     # against an A/B config
make regress-fuzz                            # whole set on variable-latency memories,
                                             # seeds FUZZ_SEEDS="1 2 3", MAX_CYC x FUZZ_CYC_MULT
```

The list is `REGRESS_TESTS` in `Makefile`, entries
`<name>:<image dir under sw/>:<MAX_CYC>:<check>`. Check kinds:

- `probe@<addr>=<hex>` — reads the marker word out of the RTL's D-mem
  (`PROBE`). Never replace this with a grep of the retire trace: the `li` of
  `0x600D` retires even if the store after it never ran.
- `trace:<reg>=<hex>` — last writeback of a register (quicksort, whose `main`
  returns `0x600D` in `a0`; its real check is the cosim).
- `park` — clean park plus the WFI-halt invariant only.

Any test also fails on `WFI-HALT FAIL` or no clean park; missing images are
`SKIP`. After the list come `uart_echo` (typed `abcdefgh`, passes when TX ends
`GOOD`) and `harvard_oracle`. `REGRESS_ARGS` adds plusargs to every run,
`REGRESS_CYC_MULT` scales every bound.

## `make compliance`

The upstream riscv-tests ISA suite — see
[`sw/compliance/README.md`](sw/compliance/README.md).

```
make -C sw/compliance RISCV_PREFIX=<riscv32 prefix>   # build images
make compliance                                       # run; COMPLIANCE_MAXC=<n> raises the bound
make compliance VPARAMS="-GS_MODE_EN=1"               # also runs rv32si
```

Expected failures are listed in `COMPLIANCE_XFAIL`; a test that starts
passing (`XPASS`) fails the target, because the list is then stale.
`rv32mi-pmpaddr` is expected to fail only when the build has no PMP
(`VPARAMS="-GPMP_N=0"`, the SoC's `SOC_PMP_N=0`). The env opens PMP at reset
(`INIT_PMP`, trap-skipped without PMP) because the RTL resets every entry OFF.

## Unit testbenches (`hw/`)

Standalone benches, no CPU; each is `cd hw/<tb> && make run`.

| TB | Covers |
|---|---|
| `native_mem_tb` | `native_ram`, 32-bit D-mem config: held RVALID, strobes, posted stores |
| `native_ram64_tb` | `native_ram`, 64-bit / `OUTSTANDING=2` fetch config |
| `dport_tb` | `dport_32to64` against a 64-bit `native_ram`, random traffic vs a shadow model |
| `ram_tb` | `axi4_lite_ram` AXI4-Lite handshakes and strobes |
| `uart_tb` | MCU `axi4_lite_uart` FIFOs, overrun, IRQ |
| `uart16550_tb` | `axi4_lite_uart16550` registers as the Linux 8250 driver uses them |
| `clint_tb` | `clint`, SiFive offsets |
| `plic_tb` | MCU `axi4_lite_plic` cause/claim contract |
| `plic_sifive_tb` | `axi4_lite_plic_sifive` priority/enable/threshold/claim/complete |
| `i2c_tb` | I2C master against a slave-device model |
| `spi_tb` | SPI modes, FIFO, IRQ against a shift-register slave |
| `gpio_tb` | GPIO OUT/DIR, edge/level IRQ, W1C |
| `fft_tb` | FFT coprocessor, every transform vs a bit-exact model and a double-precision DFT |
| `i2s_tb` | I2S receiver framing, FIFO, IRQ, master-mode clocking |

## Co-simulation against Spike (`cosim/`)

Each harness runs the same ELF on Spike (`--log-commits`) and on the RTL, then
`cosim_diff.py` compares every retire (pc + register write). `make cosim` in
a harness directory does everything, including building Spike once via
`build_spike.sh` (in-tree install at `cosim/riscv-isa-sim-install/`).

| Harness | Workload |
|---|---|
| `quicksort` | `sw/quicksort`, `PRINT_ARRAY=0`; stops at the first UART access (Spike has no UART) |
| `coremark` | CoreMark built `COSIM=1 -O2` (no cycle counter, `.text` below 0x2000) |
| `ecall` | an illegal-instruction sync trap |
| `amo_stress` | `sw/amo_stress`, A extension |
| `smode` | delegated traps, `sret`, M/S/U transitions (RTL `S_MODE_EN=1`, Spike `--priv=msu`) |
| `sv32` | `sw/isa/sv32_ops`: page walks, faults, SUM/MXR/MPRV, `sfence.vma` |
| `pmp` | `sw/isa/pmp_isolation` built `-DNO_MMIO`: WARL, TOR/NAPOT, locks, U/MPRV denials (Spike `--priv=mu --pmpregions=4 --pmpgranularity=8`) |

Images put `.data` at 0x2000 so Spike's one address space holds code and
data disjoint; Dhrystone (D-mem from 0) cannot be co-simulated. The sim's
stdout is kept as `rtl.stdout` — its CPI is the co-sim build's, not the timed
build's.

## SoC sim (`sim/soc`)

```
cd sim/soc
make                 # build obj_soc/Vsim_top: S + Sv32 (obj_soc_<hash> with VPARAMS;
                     # nommu SoC: VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0")
make regress         # REGRESS_TESTS on the SoC, then again with +SDRAM_CLK0
make compliance      # riscv-tests on the SoC
make compliance-v    # rv32u* in upstream's `v` env (S + Sv32 build);
                     # images from `make -C ../sw/compliance v`
make linux           # boot the nommu kernel to the BusyBox shell (LINUX_IMAGE=..., default
                     # ~/yarv-linux/soc/Image); run it with the nommu VPARAMS above
make linux-sd        # same, booted the board's way from the SD card model
make linux-flash     # SPI-flash boot path (obsolete loader only)
```

`regress` merges each Harvard image pair into one SDRAM image
(`mkimage.py`), skips `ifault` (the fault boundary is 16 MiB here), and adds
the SoC-only tests `soc_torture` and `soc_sdtest` (SDHC and SDSC).
`pmp_isolation` is skipped when the build's effective `PMP_N` is 0. Knobs:
`SOC_PLUSARGS` (plusargs for every run), `SOC_CYC_MULT` (bound scale, default
8); for `linux`: `LINUX_TIMEOUT_S`, `UART_RX_START`, `SD_ARGS`.

SoC plusargs: `+SINIT=<hex>` SDRAM image, `+BINIT=<hex>` boot ROM;
`+SDRAM_CLK0` in-phase SDRAM model (the default is the board's 180° device
clock, which is what exposes read-capture bugs; `+SDRAM_CLK180` is a no-op);
`+NOPROBE` for images over 16 KiB; `+ITRACE` logs every I/D port transfer;
`+SPIFLASH +FINIT=<hex>` SPI flash on MISO; `+SDCARD +SDINIT=<hex>` SD card
on MISO, with `+SDSC` (standard capacity), `+SDLOG`, `+SDDELAY=<n>`,
`+SDNCR=<n>`.

Other files: `imem.hex`/`dmem.hex` (Harvard oracle), stimulus models
`mem_fuzz.sv`, `spi_flash_model.sv`, `sd_spi_model.sv`, `i2c_slave_model.sv`,
`i2s_master_model.sv`, `i2s_mic_model.sv`. Build artefacts are gitignored.
