# Branch-predictor A/B measurements

Historical record of how the predictor configuration was chosen. All numbers
are Verilator cycle counts on the BSRAM `sim_top`; current shipping figures
are in the top-level `CLAUDE.md`.

## Reproduce

```bash
make -C sim/sw/quicksort PRINT_ARRAY=0     # parks at ~30k retires
make -C sim/sw/coremark  ITERATIONS=1
make -C sim/sw/dhrystone DHRY_ITERS=2000
cd sim
NO_VCD=1 MAX_CYC=4000000 make run RUN_ARGS="+IINIT=sw/coremark/build/imem.hex +DINIT=sw/coremark/build/dmem.hex"
NO_VCD=1 MAX_CYC=4000000 make run VPARAMS="-GBP_EN=0" RUN_ARGS="..."   # predictor off
```

Read `IPC =`, `= CPI`, `branch predictor:`, `RAS:` and `density:` from stdout.
The benchmark's own score (from `mcycle`) goes to `sim_uart_tx.txt`, which
every run overwrites — run benchmarks one at a time. Compare **cycles**, not
IPC, whenever code generation changes: UART poll loops and relaxation change
the retire count.

## Results

**Predictor on vs off** (2026-08-28): CPI 1.860→1.822 quicksort, 1.775→1.711
CoreMark, 1.925→1.868 Dhrystone. The whole win is fewer redirects; LSU and
divide buckets are unchanged. quicksort retires the same 29675 instructions
both ways — the predictor is architecturally invisible.

**Linker relaxation × PHT size** (2026-08-30, `BP_EN=1`):

| | PHT 64 × GHR 6 | PHT 512 × GHR 9 |
|---|---|---|
| CoreMark ticks, no-relax / relax | 510008 / 505950 | 503998 / **501118** |
| Dhrystone cyc/iter, no-relax / relax | 677 / 651 | 660 / **638** |

Relaxation turns `auipc+jalr` calls into predictable `jal` (most of the
Dhrystone win, accuracy 78.5% → 99.3%); the larger PHT removes capacity
aliasing (most of the CoreMark win, MPKI 27.5 → 17.1).

**PHT depth with decode-time lookup** (2026-08-31, CoreMark ITERATIONS=4):
512 × 9 → 2004284 ticks, 256 × 8 → +0.31%, 128 × 7 → +0.65%. The decode-time
read sat on the decode → fetch path (6.1 ns at 512), so 128 shipped then.

**Push-time lookup** (`BP_PUSH_LOOKUP=1`, 2026-09-01): the PHT is read when
fetch pushes a word, so depth stops costing decode-path timing, at the price
of a slightly older GHR:

| Config | quicksort | CoreMark cyc/iter | Dhrystone cyc/iter | CM accuracy | CM MPKI |
|---|---|---|---|---|---|
| decode lookup, 128 × 7 | 40154 | 401976 | 486 | 88.24% | 23.79 |
| push lookup, 128 × 7 | 40135 | 402827 | 485 | 87.84% | 24.59 |
| push lookup, 512 × 9 | 40057 | 398441 | 485 | 91.57% | 17.07 |
| decode lookup, 512 × 9 | 40067 | 398093 | 485 | 91.89% | 16.41 |

The stale GHR costs ~0.1-0.2%; the value is that 512 entries become
affordable. Push lookup only pays together with the larger table (the frozen
configuration ships push lookup + 512 × 9).

## Lessons

- **Judge predictor changes on accuracy/MPKI, not on tests passing.** A missed
  `[5:0]` alias during the 6 → 9-bit index resize truncated every training
  write; every oracle and cosim still passed (execute is the golden
  resolver), and only the 48.6% accuracy line showed it. `-Wno-WIDTH` hid it.
- The ALU result mux is ordered by measured arrival time (MUL last, then the
  adder); the reorder was cycle-identical by construction and verified so.
