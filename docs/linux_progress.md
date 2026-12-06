# Linux bring-up — running log

Companion to `docs/linux_assessment.md` (plan, criteria). This file records,
per milestone: what was done, what was measured, what was decided without
supervision (with the reasoning), and what remains. Newest entries are at the
bottom of each milestone. Dates are absolute.

Execution mode from 2026-11-22: **unattended**. The owner cannot answer
questions. Ambiguities are resolved conservatively and recorded here.

---

## Needs Giacomo

Physical or host actions that this session cannot do. Each has exact
commands. Nothing below blocks the milestones that do not depend on it.

### NG-1 — Gowin host unreachable from this machine (blocks every PnR checkpoint)

`ssh giacomo@192.168.10.36` → `No route to host` / `Connection timed out`
(2026-11-22, retried several times). This machine's network (WSL,
172.27.176.0/20) has no route to 192.168.10.0/24, presumably because it is
not on that LAN or VPN. Every PnR checkpoint below is queued here as one
command. From a machine that reaches the host, with this repo checked out
and the firmware built (`make sw-all RISCV_PREFIX=...` — the I-mem/D-mem
INIT_FILE hex are build products and are shipped from the working tree):

```bash
git fetch && git checkout linux-soc    # for impl/remote_pnr.sh
# M0 baseline: current main (FFT + I2S, never PnR'd)
impl/remote_pnr.sh b96a49b m0-main-b96a49b
# M1 checkpoints, one variable per run (on main-fixes)
impl/remote_pnr.sh 091b6e2 m1a-misa-091b6e2
impl/remote_pnr.sh 8e647f7 m1b-counters-8e647f7
impl/remote_pnr.sh 8943377 m1c-illegal-csr-8943377
```

Each writes only `~/gowin_proj/<tag>/` on the host (never the frozen
`~/gowin_proj/rv32imac_Zicsr_Zifencei/`), refuses an existing tag, and copies
reports into `impl/runs/<tag>/` (gitignored), including
`pht_primitives.txt`, the `.vg` grep that answers the PHT-in-BSRAM question.

### NG-2 — CoreMark baseline image on the board (GCC 14.3.0, 2000 iterations)

The M0 baseline image is `sim/sw/coremark/build-m0-i2000/{imem,dmem}.hex`
(GCC 14.3.0, `ITERATIONS=2000`, `CLK_HZ=50000000`). It is a build product;
rebuild it identically with:

```bash
make -C sim/sw/coremark RISCV_PREFIX=~/_toolchains/riscv32-ilp32d--glibc--stable-2025.08-1/bin/riscv32-buildroot-linux-gnu \
     ITERATIONS=2000 BUILD=build-m0-i2000
```

To run it on silicon, point `top_module.sv`'s two `INIT_FILE`s at those two
files, synthesise + PnR (NG-1 flow, e.g.
`impl/remote_pnr.sh <commit> m0-coremark-board`), flash the `.fs`, and capture
the UART at 115200 8N1. Record `Ticks`, `Cycles / iteration` and
`crcfinal`. **Compare `Ticks` against the simulated figure in M0 below:
equal means the PHT netlist predicts exactly as the RTL does** (the cheap
closure of the PHT-in-BSRAM question). A difference means the netlist and the
RTL diverge — read `impl/runs/<tag>/pht_primitives.txt`.

---

## Standing decisions (2026-11-22)

| # | Decision | Reasoning |
|---|---|---|
| D1 | Docs and the progress log live on `linux-soc`. That branch starts from `main` at `b96a49b`, and `main-fixes` is merged into it (merge, never rebase) after M1 | `main` is never committed to. The plan documents are Linux work. A merge keeps both branches' history intact |
| D2 | `main-fixes` branches from `main` at `b96a49b` | It carries only the M1 fixes for the owner's review |

---

## M0 — Baseline

**Done 2026-11-22 (local part):**
- Firmware rebuilt with GCC 14.3.0 (`riscv32-ilp32d--glibc--stable-2025.08-1`).
  `make regress` 20/20, `make compliance` 62 pass / 5 XFAIL / 0 fail,
  cosim quicksort PASS 29293 retires, ecall PASS 17. That is the baseline on `main` `b96a49b`.
- yosys estimate of `main` (`impl/yosys_estimate.sh --no-baseline`): LUT1-4
  9860, MUX2 2535, ALU 1784 = **14179 logic cells**, FF 3825, **BSRAM 23**,
  MULT18 4, MULT36 1, LUT-RAM 149. (Yosys caveats: the regfile is patched out of BSRAM,
  and the PHT is forced into flops.)
- yosys estimate of the cache subproject's `fpga_top`: **~34.8k logic cells**,
  1739 FF, 36 BSRAM (single-port SPX9). The M4 diagnosis starts from this.
- CoreMark GCC 14.3.0, 10 iterations, sim: **4 134 117 ticks = 413 411
  cycles/iteration = 2.41 CM/MHz** (not a valid run: too short).
- **CoreMark GCC 14.3.0, 2000 iterations, sim on `main` `b96a49b`: 824 488 511
  ticks = 412 244 cycles/iteration = 2.42 CM/MHz, `crcfinal = 0x4983`,
  "Correct operation validated"**; predictor 91.97% accuracy, 15.30 MPKI.
  This is the number NG-2's board run must reproduce exactly.

**Blocked (NG-1, NG-2):** PnR of `main`, the GowinSynthesis resource table,
the `.vg` PHT grep, and the board run of the 14.3.0 image.

**Decisions:**
| # | Decision | Reasoning |
|---|---|---|
| D3 | The PHT-in-BSRAM question is closed only by NG-2 / NG-1. M1 and M2 proceed without it | M1 and M2 do not touch the predictor or BSRAM. Blocking on it would idle every milestone |
| D4 | "≥ 3 seeds" is replaced by **one run per configuration, plus a confirmation re-run of the same tree** when the tool exposes no seed option | Recorded on 2026-08-31 (`gowin-pnr-measurement-method` memory note): Gowin PnR here is deterministic, so the same tree reproduces to the picosecond. The ~0.7 ns figure in CLAUDE.md is the effect of any netlist change re-placing the design, not run-to-run noise. Several identical runs would measure nothing. If `gw_sh` exposes a seed, `PNR_EXTRA` in `impl/remote_pnr.sh` takes it and the plan's 3 seeds apply as written |
| D5 | PnR tooling: new `impl/remote_pnr.sh`, one directory per run | The owner asked for separate directories and an untouched run 8; the old flow rsynced over a single directory |
| D6 | Pre-existing `make format-check` failures on `main` (`axi4_lite_i2c.sv`, `axi4_lite_spi.sv`, `top_module.sv`) are left alone; only files a commit touches are formatted | Reformatting unrelated files would mix noise into the reviewed diffs |

---

## M1 — CSR correctness on `main-fixes`

**Done 2026-11-22.** Three commits on `main-fixes` (branched from `main`
`b96a49b`), plus one CLAUDE.md commit. `main-fixes` was merged into
`linux-soc` (merge commit `f956a9c`).

| Commit | Change | Evidence |
|---|---|---|
| `091b6e2` M1a | `misa` 0x4000_2105 → 0x4000_2104 (A no longer claimed) | regress 21/21 with the new `sw/isa/csr_ops`; mutant (old misa) FAILs |
| `8e647f7` M1b | `mcycleh`/`minstreth`; `cycle`/`time`/`instret` + `h` shadows; `time` = CLINT `mtime` (new `clint_timer.mtime_o` → CPU `mtime_i`); write-suppress semantics; **minstret counts on the commit cycle (`execute.commit_o`)** | regress 21/21; compliance **63 / 4 XFAIL / 0** (`instret_overflow` XPASS, removed from the list); two mutants FAIL; cosims PASS; CoreMark ticks unchanged |
| `8943377` M1c | Illegal-instruction trap on unimplemented CSR / write to a read-only CSR; `mhartid` & co, `mstatush`, `tselect`/`tdata1..3` read 0 | regress 21/21; compliance 63/4/0; pre-change RTL FAILs the new checks; cosims PASS; CoreMark ticks unchanged |
| `caf1d6d` | CLAUDE.md updated | — |

**Measured:** CoreMark 10-iteration ticks are identical across M1
(4 134 117), so M1 costs nothing in cycles. **PnR not measured** (NG-1); the
three commands are queued there.

**Decisions:**
| # | Decision | Reasoning |
|---|---|---|
| D7 | `minstret` counts on `op_commits` (new port) instead of compensating in the read mux | The off-by-one was a real timing bug: counting on the registered `ex_valid` lands a cycle late. Fixing it at the source costs one wire. Compensating in the read would add an adder to the read path and still leave the write-suppress semantics wrong |
| D8 | `tselect`/`tdata1..3` read 0 instead of trapping | `rv32mi-breakpoint` (passing before M1c) broke when they trapped. Reading 0 is the debug spec's "no trigger here" answer, which OpenSBI's probe also accepts. This is the more conservative of the two legal behaviours, because it keeps an external test passing |
| D9 | `mstatush` and `mconfigptr` read 0 rather than trapping | Mandatory / harmless for RV32 M-mode. A trap there could break firmware that reads them unguarded |
| D10 | `time` is wired from the CLINT rather than duplicated as a second counter | A duplicate would diverge once the CLINT `mtime` becomes writable (standard layout, M8) |

**Remaining:** PnR ×(1 + confirmation) for each of the three commits (NG-1).
The owner reviews and merges `main-fixes`.

---

## M2 — A extension (`linux-soc`)

**Done 2026-11-22**, commit `b6373b6`.

- LR.W / SC.W / nine AMO*.W, built on the existing LSU (details in the
  commit and in `execute_stage.sv`). Atomics to the peri port take access
  fault 5/7. Reservation cleared on every SC and every trap/interrupt/mret.
  `misa` = 0x4000_2105 on this branch.
- `ZILX_EN = 0` on `linux-soc` (D11). quicksort's hand-encoded `lxs.w`
  falls back to plain C (`QS_ZILX`).

**Measured:** `make regress` 23/23 (new `isa/amo_ops`, 29 checks, and
`amo_stress`, 600 random atomics vs a C shadow); `make compliance` 73 pass /
4 XFAIL / 0 fail with `rv32ua` enabled (10/10); Spike cosim `amo_stress`
PASS 62 581 retires, quicksort PASS 33 589 (no-Zilx build), ecall PASS 17;
CoreMark 10-iteration ticks 4 134 117 (unchanged). PnR pending (NG-1).

**Mutation checks:** AMOMIN signed→unsigned, SC ignoring the address, and
the reservation surviving a trap each FAIL `amo_ops`. One mutant survives:
writing back the load data instead of `amo_old_q`. `native_ram` holds its
read output during the store phase, so the two are equivalent on BSRAM. The
flop stays because a cache's output will not hold. This is a known blind
spot of the oracle on BSRAM, not a bug.

| # | Decision | Reasoning |
|---|---|---|
| D11 | Zilx behind `rv32_pkg::ZILX_EN`, 0 on `linux-soc` | Owner's instruction. The encodings do not collide with A, so a parameter costs nothing and `main` keeps Zilx |
| D12 | Atomics to the peri port raise an access fault instead of being executed through the AXI bridge | A read-modify-write through the single-phase bridge to a side-effecting slave is not used by any supported software. Refusing it keeps the bridge unchanged. This is the conservative option |
| D13 | aq/rl bits accepted and ignored | One hart, in-order, every access already globally ordered |

---

## M3 — Variable-latency tolerance (`linux-soc`)

**Done 2026-11-22** (sim). PnR pending (NG-1).

- `fetch_stage.sv`: the single in-flight PC register became a depth-2 FIFO
  (`req_pc_q` oldest, `req_pc2_q` younger). `issue_addr` stays on the last
  2:1 into `req_pc_q`, an endpoint of the frozen worst path.
- `sim/mem_fuzz.sv`: a latency-fuzz shim between each CPU port and its
  `native_ram`. With `+MEM_FUZZ=<seed>` it refuses ~25% of accepts, caps
  outstanding reads at the port's depth, and delays each response by 0–7
  extra cycles in order. Without the plusarg it is pure wires.
- `sim/Makefile`: `REGRESS_ARGS`, `REGRESS_CYC_MULT`, and the
  `regress-fuzz` target (seeds 1 2 3, MAX_CYC × 8).

**Bug found in review, fixed before use as the gate (2026-11-22).** The
first `regress-fuzz` piped `$(MAKE) regress | tail -1 || rc=1`. The `||`
then saw `tail`'s exit status, so a failing regress could never set `rc`
and the target always passed. The owner spotted it. Fix: capture make's
status into `rc` before trimming the output
(`out=$$($(MAKE) ... 2>&1) || rc=1; echo "$$out" | tail -1`).
**Proven able to fail:** `make regress-fuzz FUZZ_SEEDS=1 FUZZ_CYC_MULT=1`
(cycle bounds too small for a fuzzed memory) reports `guitar_tuner FAIL`
and exits **2**. Only after that was it used as the M3 gate.

**Measured:**
- `make regress-fuzz` (seeds 1 2 3, MAX_CYC × 8): **23/23 on every seed**, exit 0.
- Fuzz off: every regress cycle count is **identical** to the pre-M3 tree
  (diff of the PASS lines empty), so M3 costs zero cycles on BSRAM.
- Mutant (FIFO reverted to the single register): under `+MEM_FUZZ=1`,
  quicksort, bp_pred, csr_ops, amo_ops, amo_stress, div_ops, rvc_scramble,
  span_target and more FAIL. So the fuzz really does put two reads in
  flight, and the FIFO is what makes them correct.
- LSU: no change was needed. Every D-mem path is already handshake-driven,
  and the whole set passes with random accept refusal and 0–7 cycles of
  response delay.

---

## Session state at stop (2026-11-22, owner asked to stop for the day)

**Branches:**
- `main-fixes` @ `caf1d6d` — M1a/M1b/M1c + CLAUDE.md. Ready for review
  once PnR runs (NG-1).
- `linux-soc` — docs, M1 merge, M2 (`b6373b6`), M3 (this commit).
- Cache subproject (`src/sub/yarv32-native-caches`, its own git repo):
  branch `m4-resource` created at `8f67d78` by the parallel M4 agent,
  **no commits**. The agent was stopped before its per-module yosys
  breakdown finished. What it confirmed: baseline `make sim` passes,
  `make bist` PASS, format clean; `iverilog` is not installed, so
  `make gatesim` cannot run on this machine.

**Resume here:** M4 step 1, the per-module cell breakdown of the cache's
`fpga_top` (yosys, non-flattened `stat`), then §6.1 budget → §6.2 option
choice → implementation on `m4-resource`. After that: M5 (Linux SoC top),
M6 (SDRAM bursts, ≤ 20-cycle clean miss), M7 (`fence.i`), M8 (standard
peripherals), M9 (loader), M10 (nommu boot), then the §6.3 review.

**Still blocked:** NG-1 (Gowin host unreachable: every PnR checkpoint) and
NG-2 (board CoreMark run of the 14.3.0 image).

Also done this session: Python allowlisted for Bash in
`.claude/settings.local.json` (gitignored, local only).

---

## Session 2 (2026-11-22 evening → 2026-11-27): parallel workers

Three workers ran in parallel: A on M4 (cache repo), B on M8 (git worktree), and
C on M10 prep (outside the repo). The main thread did the core side of M7
and prepared M5.

### M4 — cache resource reduction (worker A, cache repo branch `m4-resource`)

Commits in `src/sub/yarv32-native-caches`: `c63238f` (64-bit data macros,
a line = four 64-bit beats), `afd50f3` (clean-miss latency probe),
`14747b9` (constant-index way requests, one mux per skid read), `412e656`
(TODO Phase 10 findings). `make sim`, `make bist`, `+RAM_GARBAGE`,
`lint-fpga`, `format-check` all green. No gatesim (no iverilog).

| step | yosys flat logic cells | BSRAM |
|---|---|---|
| baseline `8f67d78` | ~34 840 | 36 |
| `14747b9` | **7 769** | **12** |

**Root cause of the 34.8k:**
- 256-bit data macros (8 blocks each, and the full line width runs through every mux).
- More of it came from **dynamically indexed array writes/reads**
  (`imem_req[fsm_victim_way] = …`, `skid_q[req_sel_q][miss_slot_q]`, seven
  sites). After sv2v + yosys these become per-bit priority muxes and 556-bit
  shifters. The pre-mapping mux weight went from 191 731 to 30 696.

**Clean-miss latency (sim, `make bist`, 50 MHz): min 78 / avg 82 / max 90
core cycles.** This is the M6 baseline; the target is ≤ 20.

**Budget (§6.1, provisional, yosys units): does not fit.**
- Usable: 20 736 × 0.75 = 15 552.
- Worker A's core estimate: 12 570. The M8 worker measured the whole
  Linux-branch top (core + UART16550/CLINT/PLIC/SPI/GPIO, before the cache)
  at **13 543**, so the measured remainder is ~2.0k, against a cache at 7.8k.
- Caveat that cuts the other way: yosys builds the register file in
  flops (the script patches it out of BSRAM; GowinSynthesis maps it to
  BSRAM). So the yosys core figure is inflated by roughly the 32×32 regfile
  plus its read muxes (≈ 1k FF and 1–2k LUT [E]). A GowinSynthesis table is
  the only real answer (NG-1).

| # | Decision | Reasoning |
|---|---|---|
| D14 | Keep option **C1** (write-back) at 7.8k cells | Worker A measured C2's lower bound at 7 753 cells and the C3 hack at 9 815 (unreliable). The write policy is not where the logic is: it is in the request machinery (2-slot skids, response queues, uncached-path arbitration, `rr_q[2][128]`), duplicated for I and D. C2/C3 would cost CPI for no area. The §6.2 rule ("first that fits") has no fitting option, so the conservative reading is to keep the option with the best CPI at equal area and keep reducing |
| D15 | M4 continues as **M4b**: a second reduction pass on the request machinery (I-port skid of 1 if fetch allows, no response queue, round-robin state to LUT-RAM or 1 bit per cache, one uncached path), with the CPU-facing ports frozen so M5 integration can proceed in parallel | The budget is missed even before the margin. Reduction is cheaper now than after M5–M7 build on the controller |
| D16 | M5 integrates the current `m4-resource` cache. `src/sub/yarv32-native-caches` becomes a submodule pinned to a commit of `m4-resource` | Owner's decision (submodule, pinned). The CPU-facing interface is frozen for M4b, so the pin can move forward without M5 rework |

### M7 core side (main thread) — `f6aa60e`
`fence.i` is a real flush + refetch. EX_FENCEI holds `fencei_req_o` until
`fencei_ack_i` (tied 1 in the CPU top until the cache exists). New oracle
`isa/fencei_ops`; regress-fuzz green. Details are in the commit.

### M5 prep (main thread) — `4c9d02a`
`src/rtl/utils/dport_32to64.sv` (32-bit LSU → 64-bit native port) +
`sim/hw/dport_tb`: 1947 checks PASS, and two mutants caught (950 / 1512 errors).

### M8 — standard-compatible peripherals (worker B) — merged `3afeeda`, fix `8a61f1f`
- New Linux-branch map: UART16550 `0x1000_0000` (`ns16550a`, reg-shift 2,
  io-width 4, DT `clock-frequency = <50000000>`, DL 27 → 115 741 baud);
  SPI `0x1000_6000`; GPIO `0x1000_7000`; CLINT `0x1001_0000`/64 KiB
  (`sifive,clint0`); PLIC `0x1040_0000`/4 MiB (`sifive,plic-1.0.0`, ctx 0 = M,
  ctx 1 = S `seip_o` unconnected until M11). FFT/I2S/I2C and the MCU
  CLINT/PLIC/UART are gone from both Linux-branch tops.
- TBs: `clint_tb` 60, `plic_sifive_tb` 146, `uart16550_tb` 125 checks, all
  PASS, each with mutants caught. `docs/linux_soc.dts` compiles with dtc.
- Regress drops five main-only tests on this branch (fft, guitar_tuner,
  i2c_reg, i2c_scan, i2s): **19/19**. After the merge `fencei_ops` still
  used the old MSIP address; `8a61f1f` fixes it.
- Worker decisions recorded in the merge's commits: writable `mtime`,
  3-bit PLIC priority/threshold (all reset 0), 16550 is 8N1-only (LCR
  stored, not applied), THRE edge interrupt, sim UART 3.125 MBaud.
- Open: driver offsets come from the worker's knowledge of the drivers and
  must be re-checked against the pinned 6.18 source (M10). The yosys
  whole-top figure is 13 543 cells / 3 132 FF / 16 BSRAM.

### M10 prep (worker C)
Stopped by an API usage limit during the Buildroot toolchain build in
`~/yarv-linux/`. It is resumed in this session.

### M5 — Linux SoC sim, IN PROGRESS (stopped 2026-11-27 at the owner's request: session limit)

Done:
- `src/sub/yarv32-native-caches` is a submodule pinned to `m4-resource`
  `412e656` (`0b6d83c`). **NG-3: that commit is local-only; push the cache
  repo's `m4-resource` branch before anyone clones.**
- `sim/soc/` scaffolding (WIP commit): `sim_soc.sv` (sim_top with the BSRAMs
  replaced by `dport_32to64` + `cache_cntrl` + sdram controller +
  `sdram_model`, CPU `IMEM_ADDR_W=24`, boot at the bootrom 0x80_0000, a
  CPU-store shadow for PROBE), `mkimage.py` (merges imem.hex + dmem.hex into
  one SDRAM image, refuses overlap), `bootrom_jump0.hex`, and a Makefile that
  builds the cache from the PINNED commit (`git archive`), not the submodule
  working tree. `sim_main.cpp` gains `-DSOC_BUILD`: PROBE reads the shadow, and
  `$time` advances 10 ns per half period, because the SDRAM model checks real
  ns. The main BSRAM sim is unchanged (regress 19/19).

**Blocker hit, with the fix to apply next:** both projects wildcard-import
their package at FILE scope (`import rv32_pkg::*;` / `import
yarv32_cache_pkg::*;`). Verilator compiles everything into one `$unit`, so
the cache's `mem_req_t` resolves to `rv32_pkg`'s (`Member 'valid' not found
in structure`). Fix (next step): in the Makefile's snapshot step, rewrite
the snapshot copies of the cache files to use package-qualified types
(`yarv32_cache_pkg::mem_req_t` etc.) and drop their file-scope import.
The submodule itself is not edited.

Workers at stop time:
- A: M4b (request-machinery reduction), then M6 (SDRAM bursts, target ≤ 20
  cycles from the measured 78/82/90), in the cache repo.
- C: resumed M10 prep (Buildroot nommu 6.18 build in `~/yarv-linux/`, plus
  checking the CLINT/PLIC/8250 offsets against the 6.18 sources).
Both may finish after this log entry; their results go in the next session.

Remaining in order: finish M5 (fix above, then regress on the SoC,
quicksort/amo cosim, CoreMark relinked unified, PnR → NG-1), M6, M7 proper
(cache clean+invalidate ack), M9 (loader on 16550 + SPI flash), M10, §6.3 review.

**Workers stopped at the same point (2026-11-27):**
- A: committed `781c0b4` "store only what the request machinery reads
  (M4b step A)" on `m4-resource` (not yet pinned; the pin stays `412e656`).
  It also left an **uncommitted** edit in `src/rtl/cache_cntrl.sv` of the
  cache repo: its next M4b step, unreviewed. Left untouched. Review it or
  discard it (`git -C src/sub/yarv32-native-caches diff`) when resuming.
- C: the RV32 nommu 6.18 kernel built in `~/yarv-linux/` (`Image`
  3 501 464 B, initramfs built in). It was about to boot it on QEMU with
  8 MiB and icount. NOTES.md / build.sh state is whatever it wrote; verify
  them before relying on them.

### M5 — continued (2026-11-27, after the owner said "57%, continue")

- SoC sim builds and runs (`56a594a`): `qualify_pkg.py` resolves the package
  collision in the build snapshot; `$time` advances in the design precision
  (the SDRAM model saw ps before), so all runs are free of SDRAM protocol
  errors.
- **SoC regress (`make -C sim/soc regress`): 15 passed, 1 failed (amo_ops),
  1 skipped (ifault: the fault boundary is 16 MiB on the SoC).**
  `wfi_trap` needed a timer armed relative to `mtime` (`1f6aa62`): absolute
  400 fired before the program started on the SoC. The BSRAM regress is still 19/19.
- **Spike cosim on the SoC: quicksort PASS 33 589 retires, amo_stress PASS
  62 581** (same image, SoC trace vs Spike).
- Unified link for programs above 8 KiB of text: `sim/soc/link_unified.ld`
  + `start_unified.S` (sp = 8 MiB) + `elf2sdram.sh`.

**CACHE BUG found by M5: the I-port delivers responses out of order.**
The native protocol and the fetch stage need strict in-order delivery. With
`+ITRACE`:
- `amo_ops`: requests 0x40, 0x48 (same missing line) answered 0x48 first,
  then 0x40.
- CoreMark (unified): 3 of 14 820 I responses rotated across a miss, a
  same-line follower and a hit after a redirect. The core then executes
  wrong instructions and traps (a misaligned load from a corrupted pointer).
The core's own latency fuzzer is in-order by construction, so this is not
a core problem. Reported to worker A as top priority, ahead of M4b. The
submodule pin moves to its fix.

| # | Decision | Reasoning |
|---|---|---|
| D17 | The SoC regress skips `ifault` instead of changing the test | Its expectation (fault above 16 KiB) is a property of the MCU's I-mem. The SoC's 16 MiB boundary is checked by the fetch range logic it shares; a SoC-specific ifault test can come with M9 |
| D18 | `wfi_trap` arms its timer relative to `mtime` on this branch | An absolute deadline is an assumption about boot time, not about the WFI logic under test |

### M5 + M9 status at stop (2026-11-27, session at ~82%)

- **Cache I-port ordering bug FIXED by worker A**: `ffa1ad8` on
  `m4-resource` (skid slots are a free list, so the FSM picked the youngest
  waiting miss; now an age bit picks the oldest). New cache `sim_top` phase O
  (O1–O3); the pre-fix RTL fails O1 and O3. **Submodule pin moved to
  `ffa1ad8`** (still local-only, NG-3). M4b steps A/B (`781c0b4`, `aa03132`)
  are included in the pin; M4b's cell count after them was not reported before stop.
- **SoC regress: 17 passed, 0 failed, 1 skipped (ifault)**, including
  `amo_ops` and the new `yload_qs`. BSRAM regress 19/19.
- **M9 loader (`sim/sw/bootrom/yload.S`, 424 of 2048 ROM bytes)**:
  - Framed protocol: `YL`, load address, length, entry, payload, CRC-32.
    `yframe.py` builds the frame.
  - Stores go to SDRAM with `CACHE_BYPASS` set, then `fence.i` and a jump
    to the entry point.
  - Boot order: the SPI flash at **2 MiB** (D19), then the UART if the magic
    is absent or the CRC fails.
  - Sim: UART boot of quicksort PASS (1 876 137 cyc); flash boot of
    quicksort PASS (`+SPIFLASH +FINIT`, new `sim/spi_flash_model.sv`, READ
    0x03 + JEDEC 0x9F). Both reach `0x600D`.
- Not done: CoreMark on the SoC after the fix (unified build ready in
  `sw/coremark/build-soc-i10`, image `soc/img/coremark10.hex`); board pin
  mapping of the configuration flash (NG-4); M6 (bursts, latency baseline
  78/82/90 → target ≤ 20); M7 proper (cache clean+invalidate ack); M10.
- Worker C had built the RV32 nommu 6.18 `Image` (3.5 MB) and was
  rebuilding a trimmed one when stopped (`~/yarv-linux/`). Its QEMU boot
  result is not in yet.

| # | Decision | Reasoning |
|---|---|---|
| D19 | Flash image offset 2 MiB | The GW2AR-18 bitstream is ~0.9 MB (the `.fs` holds ~7.26 M bit characters). 1 MiB would be tight; 2 MiB leaves 6 MiB, enough for the 3.5 MB kernel |
| D20 | The loader tries flash first, then UART | Unattended boot needs flash. UART remains the recovery path, so a bad flash image can never brick the board |

**NG-4 (board):** the Tang Nano 20K configuration-flash pins
(MSPI/SPI pins of the GW2AR-18C QFN88) must be mapped to the SoC SPI
master in the board top's `.cst`, and "MSPI as GPIO" may need to be enabled in
the Gowin device configuration. This is unverified; see the
`ArthurHeymans/tang_20k_spi_flash` reference in the assessment. Then flash
the frame at offset 0x200000, e.g. with `openFPGALoader --external-flash
-o 0x200000 frame.bin` (frame from `sim/sw/bootrom/yframe.py`).

### Cache: M4b step C committed, pin moved (2026-11-27)
- Cache repo `m4-resource`: `3271811` (constant-index skid fill + line-buffer
  writes, finishing worker A's uncommitted step) and `f6c8fe5` (begin/end so
  Verible keeps the indentation). Cache `make sim` (also with `+RAM_GARBAGE`)
  and `make bist` PASS; format-check clean.
- Pin moved to `f6c8fe5`. SoC regress: 17 passed, 0 failed, 1 skipped.
- **Push NOT done (NG-3 still open):** this machine has no GitHub
  credentials. HTTPS has no username/helper, and SSH reports
  `git@github.com: Permission denied (publickey)` (the local
  `~/.ssh/id_ed25519` is not registered on GitHub). To push:
  `git -C src/sub/yarv32-native-caches push -u origin m4-resource`
  from a machine/account with access.

### Paused (2026-11-27, owner: "pause")
- **CoreMark on the SoC** (cache pin `f6c8fe5`, before M6 bursts):
  **617 529 cycles/iteration = 1.61 CoreMark/MHz**, CRCs correct (BSRAM:
  413 411 = 2.41). CPI 2.075: load-wait 0.355, lsu-launch 0.252, imem-starve
  0.260, redirect 0.077. The misses are where the cost is, which M6 targets.
- RAM base decision **D21: Linux at 0x8000_0000**. The cache decodes bits
  [23:0] only, so 0x8000_0000 aliases SDRAM 0. The SoC CPU now uses
  `IMEM_ADDR_W = 32` (no fetch fault). `fetch_stage.sv` computes the fault
  as `|(pc >> IMEM_ADDR_W)` so a width of 32 is legal (same wires below 32).
  BSRAM regress 19/19, SoC regress 17/0/1.
- Workers A (M6 bursts, then the cache side of M7) and C (QEMU boot of the
  trimmed nommu kernel, DT at 0x80000000, built-in DTB) were both resumed and
  then stopped by the API usage limit. Resume them with SendMessage. C was
  told about the 0x80000000 base.

## RESUME HERE (handoff for a fresh session, 2026-11-27)

State: branch `linux-soc` at the commit that adds this section (parent
`b3386a6`). Tree clean. BSRAM `make regress` 19/19, SoC regress (`sim/soc`,
`make regress`) 17 passed / 0 failed / 1 skipped (ifault). Cache submodule pinned
at `f6c8fe5` (local branch `m4-resource`, plus an empty `m6-burst` at the same
commit). No agents are running; the old worker IDs cannot be resumed from a new
session, so start fresh agents with the briefs below.

Work still to do, in order:

1. **M6, SDRAM burst reads.** The target is a clean miss of 20 core cycles or
   less (78/82/90 measured today). The work lives in the cache repo (branch
   `m6-burst` from `f6c8fe5`) and its nested `src/ips/sdram-controller`
   (detached at `a08a1b7`, branch `gw2ar-32bit`). No burst work was saved:
   there is no `burst` branch and no diff, so this starts from zero.
   Acceptance: measured miss latency, cache `make sim`/`make bist` PASS, SoC
   regress green, CoreMark on the SoC re-measured (today 617 529 cyc/iter =
   1.61 CM/MHz; load-wait 0.355 and imem-starve 0.260 CPI are the target).
2. **M7, cache side of fence.i.** Add `fencei_req_i`/`fencei_ack_o` to
   `cache_cntrl` (write back the D-cache, invalidate the I-cache), add a
   `sim_top` phase in the cache repo, then wire it to the CPU in
   `sim/soc/sim_soc.sv`. The CPU side is done (`EX_FENCEI`, `fencei_req_o`);
   today `fencei_ack_i` is tied to 1. Remove `rv32ui-fence_i` from the XFAIL
   list once it passes on the SoC.
3. **M4b, cell reduction.** The cache is about 7.8k yosys cells against a
   2-3k provisional budget (D14: keep C1, keep reducing).
4. **M10 on QEMU (worker C area, `~/yarv-linux/`).** The kernel is linux 6.18.64,
   RV32 nommu M-mode, 3.5 MB Image (`build.sh`, `NOTES.md`, `boot.py`). The last
   boot (`boot-icount-8M.log`) reaches init and panics with
   `binfmt_flat: Unable to allocate RAM for process text/data, errno -12`:
   8 MiB is too tight for the flat `/bin/sh`. Next, cut memory use: a smaller
   initramfs, fewer built-ins, a smaller kernel `LOG_BUF`, a static busybox
   with a smaller stack, or an XIP-less trim. Then report the icount to
   shell, the footprint, and the check of the CLINT 0x1001_0000, PLIC
   0x1040_0000 and 16550 0x1000_0000 offsets against our DT. Base
   0x8000_0000, built-in DTB.
5. **M10 on the SoC sim**: boot the same Image on `sim/soc`. Then write the
   §6.3 go/no-go review in `docs/linux_assessment.md`. **Stop before M11** and
   wait for the owner's decision.

Open owner items (unchanged): NG-1 (PnR on 192.168.10.36, `impl/remote_pnr.sh
<ref> <tag>`), NG-2 (board CoreMark of build-m0-i2000; the sim figure is 412 244
cyc/iter), NG-3 (push the cache repo `m4-resource`, since this machine has no
GitHub credentials), NG-4 (config-flash pins, frame at 0x200000).

Do not touch `~/yarv32-native-caches/` (the owner's own clone, branch
`edit/dmem-32b`, with uncommitted edits). The submodule is the one under
`src/sub/`. Worktree `.claude/worktrees/agent-a325591640f50a755` (M8) is already
merged (`3afeeda`) and can be left alone.

Working rules: unattended, log decisions as D22 onward, few large commits, the
toolchain is in CLAUDE.md / memory, and the owner reports the session-limit
percentage (stop before 95%).

## Session 3 (2026-11-27, unattended, after the RESUME HERE handoff)

Two fresh workers: A in the cache submodule (M6, M7 cache side, M4b), C in
`~/yarv-linux` (M10 on QEMU). Main thread: integration, the SoC Linux boot,
and the core fixes that boot exposed.

### M6 — SDRAM burst reads (cache repo `m6-burst` `d45ad0d`, controller `e190d36`)
- **Clean miss at 50 MHz: 78 / 82 / 90 -> 15 / 15 / 20 core cycles** (min /
  avg / max, `make bist`). Target (≤ 20) met; the max of 20 is a refresh
  falling due as the request arrives.
- Where the 78 went: 72 were the controller doing eight single-word
  transactions of 9 cycles each; 6 were the cache FSM. No CDC cost (one clock).
- The 15 left: 1 arbitrate, 1 ACT, 1 READ (tRCD = 1 clock at 50 MHz), 3 CAS
  (CL plus the controller's input register), 8 data words, 1 unstall. Further
  cuts need early restart at the requested word, CL=2 (unchecked on the
  GW2AR die) or issuing from S_IDLE.
- The SDRAM model now checks tRAS, tRC, auto-precharge + tRP, tREFI and
  commands issued during a burst (it did not before); controller mutants
  breaking tRCD, write recovery, tRAS, refresh period and CL are each caught.
- **CoreMark on the SoC barely moved: 617 529 -> 610 201 cyc/iter (1.61 ->
  1.63 CM/MHz), CRCs correct.** load-wait stays 0.353 CPI and imem-starve
  0.243: CoreMark's working set fits the caches, so its cost is the cache
  HIT path, not the miss. That is the next performance lever, not bursts.

### M7 — fence.i (cache `2d8265b`, wired in this commit)
- `fencei_req_i` level / `fencei_ack_o` one-cycle pulse; the flush drains
  in-flight requests, writes back every dirty D line (lines stay valid,
  clean), invalidates every I line. 2 cycles per set + ~20 per dirty line.
- The CPU top gained `fencei_req_o` / `fencei_ack_i`; the BSRAM tops tie the
  ack to 1 (BSRAM is coherent), `sim_soc.sv` wires the cache.
- **SoC riscv-tests**: new `sim/soc/compliance.py` (`make compliance` in
  `sim/soc`), own expected-failure list. **75 pass, 2 expected failures**
  (`rv32ui-ma_data`, `rv32mi-pmpaddr`); `rv32ui-fence_i` and `rv32uc-rvc`
  pass on the SoC (one coherent space with a real fence.i).

### M4b — cache cells (cache `d26e8df`)
- Measurement reconciled: the old 7 769 and the later 2 996 / 3 090 were the
  same flow on `fpga_top`, which under-counts the cache by ~40% (the
  self-test prunes address decode, fence.i was tied off). New `make cells`
  synthesises a SoC-shaped wrapper. The default yosys count swings by
  thousands on small edits (wide-LUT packing); `-nowidelut` is stable.
- **2d8265b -> d26e8df: 3 221 -> 2 115 cells (-nowidelut), 5 789 -> 3 029
  (default), FF 949 -> 777, BSRAM 12.** Cuts: no line buffer (writeback
  streams from the victim way), explicit 2:1 lookup mux, one address/wdata per
  cache. Latency unchanged (15/15/20).
- Not pushed (NG-3).

### M10 — QEMU (worker C, `~/yarv-linux/NOTES.md` §3)
- **Shell in 8 MiB.** Image 1.75 MiB (was 3.5 MB), initramfs 224 KB, static
  FLAT busybox 199 KB, MemFree 5 340 kB at the prompt.
- **≈ 12.3 M instructions from reset to the prompt** (10.9 M kernel, 1.4 M
  shell start).
- SoC files: `~/yarv-linux/soc/Image` (load and entry 0x8000_0000, a0 = 0,
  built-in DTB `yarv-soc.dts`, cmdline `earlycon console=ttyS0,115200
  rdinit=/bin/sh`). DT checked against the RTL: CLINT, PLIC (`ndev = 15`,
  UART = source 1), 16550 (reg-shift 2, 50 MHz) all match.

### M10 — on the SoC sim: two core bugs found, both fixed
Boot stub `sim/soc/bootrom_linux.hex` (a0 = a1 = 0, jump to 0x8000_0000),
`+NOPROBE` (the 16 KiB probe shadow cannot take a kernel image),
`UART_RX_START=<cycles>` in `sim_main.cpp` (type into the shell only once it
listens).
1. **Boot 1** reached `Run /bin/sh as init process` (≈ 0.75 s of simulated
   time), then `Oops - environment call from M-mode`. A nommu M-mode kernel
   runs userspace in **U-mode** (`start_thread` clears MPP) and handles only
   cause 8. QEMU has U, so it never showed there. **Fix: minimal U-mode**
   (D24).
2. **Boot 2** printed the start of the BusyBox banner and then idled forever
   (IPC 0.083 for the rest of 160 M cycles). **Cause: WFI only woke on
   `int_pending`, which includes `mstatus.MIE`.** Linux's idle loop executes
   `wfi` with MIE = 0 and enables interrupts afterwards; the spec resumes WFI
   on `mip & mie` alone. **Fix: `wfi_wake` = pending & locally enabled,
   independent of MIE** (D25).
3. Boot 3 (with both fixes) is the run this commit is waiting on.

New oracle `sw/isa/umode_ops` (in both regress lists): MPP WARL, ecall from
U = 8 with MPP = 00, CSR / mret / wfi illegal in U, M-to-M mret leaves
MPP = U, M interrupts taken in U with MIE = 0, and a `wfi` with MIE = 0 that
must resume. Mutation-checked: ecall cause, the U interrupt enable, the U CSR
check and the WFI wake are each caught. `csr_ops` / `amo_ops` updated for
the new `misa`.

| # | Decision | Reasoning |
|---|---|---|
| D22 | fence.i is a level request / pulse acknowledge, flush drains first | The CPU's `EX_FENCEI` already holds a level; draining needs no precondition from the caller |
| D23 | The SoC gets its own compliance runner and expected-failure list | Its memory is one coherent space: `fence_i` and `rvc` pass there and must not be reported as XPASS against the Harvard list |
| D24 | Minimal **U-mode now** (M + U, no S, no delegation): privilege flop, MPP WARL {00, 11}, ecall cause 8, every CSR / mret / wfi illegal in U, M interrupts always enabled in U, `mcounteren` read-only zero, `misa` = 0x4010_2105 | M10 cannot pass without it, and this is the least of M11 that Linux nommu needs. S-mode, delegation and the S CSRs stay in M11 |
| D25 | WFI resumes on `mip & mie`, independent of `mstatus.MIE` | Required by the privileged spec and by Linux's idle loop; the previous gate hung the kernel on its first idle |
| D26 | The compliance env's trap vector accepts the U-mode ecall | Upstream runs `rv32u*` bodies in U; with U implemented ours now do too, so the report ecall is cause 8 |
| D27 | The cache figure is the SoC-shaped wrapper counted with `-nowidelut` | The board top prunes the cache and the default count is unstable (worker A) |
| D28 | Bursts stop at 15 cycles | The remainder is SDRAM protocol; the CoreMark measurement shows the hit path, not the miss, is now what costs |
| D29 | Formatting applied to whole touched files | `top_module.sv` and `sim_top.sv` were already off-format on the branch; formatting only the edited lines is not possible with Verible |

### M10 on the SoC sim: shell reached (boot 3, after D24 + D25)
- Same `~/yarv-linux/soc/Image`, `+NOPROBE`, `bootrom_linux.hex`,
  `UART_BIT_CYCLES=432`, `UART_RX_START=60000000`. `Run /bin/sh as init
  process` at 0.743 s of kernel time (~37 M cycles at 50 MHz); BusyBox hush
  prompt; typed `uname -a`, `ls /`, `echo BOOT-OK` all answered. ~5 min of
  wall time. `/proc` is not mounted under `rdinit=/bin/sh`, so
  `cat /proc/meminfo` failed: expected, mount it first next time.
- **Memory torture test** `sim/sw/soc_torture` (SoC only): 30 000 random
  cached byte/half/word ops over 64 KiB with a shadow, then fence.i +
  CACHE_BYPASS device reads, then bypass writes read back cached. PASS,
  9.5 M cycles. Not yet in the SoC regress and not yet mutation-checked.
- Next steps and owner items: the resume prompt (kept outside git).

## Session 3, continued (2026-11-27): the resume-prompt list, items 1-7

### Torture test: in the SoC regress, and phase B made non-vacuous
- `sim/soc/regress.py` runs `soc_torture` after the `REGRESS_TESTS` list
  (SoC only: its SDRAM addresses alias on the BSRAM build). Bound
  2 000 000 × 8 + 20 000 cycles; it takes 12.6 M.
- **Mutant 1, dirty victim never written back** (`S_ARBITRATE`, the
  `S_WB_READ` decision): caught, but in **phase A** (`0xBAD`, phase `0xA1`):
  the refill brings back stale SDRAM data, which the shadow sees at once.
- **Mutant 2, fence.i flush skips its writeback** (`S_FI_CHK`): **PASSED**
  the original test. Phase B, which exists to catch exactly this, was
  vacuous for two independent reasons:
  1. it compared device R against device S, but R and S are 64 KiB apart,
     i.e. the same cache sets, so a lost writeback leaves both stale at the
     same offset and the comparison sees equal values;
  2. the last `compare_all` of phase A sweeps 128 KiB through an 8 KiB
     cache, which evicts every dirty line through the ordinary victim
     writeback: at the fence.i **nothing was dirty**, so the flush had
     nothing to lose. A first fix (digest instead of R-vs-S) still passed
     for this second reason.
  Phase B now takes an additive checksum of R through the cache, rewrites
  4 KiB of R and S (R in one way, S in the other of the same sets) updating
  the expected checksum word by word, executes fence.i with no cached access
  to R/S in between, and checks both device checksums against it. Mutant 2
  now fails in phase B (`0xBAD`, phase `0xB0`); the clean build passes.
- Mutants were applied to a private copy of the build snapshot
  (`sim/soc/snapmut`, built in `obj_mut`), never the submodule or the shared
  `snap/<pin>` (a regress was reading it at the time); both deleted after.
- Lesson, short: **a coherence check must make sure the state it checks
  exists at the instant it checks it.** "Every dirty line written back"
  passes trivially when no line is dirty.

### `make linux` (sim/soc)
`make -C sim/soc linux [LINUX_IMAGE=...]` (default `~/yarv-linux/soc/Image`)
runs `linux.py`: raw Image -> word hex, `bootrom_linux.hex`, types
`mount -t proc proc /proc`, `cat /proc/meminfo`, `free`, `uname -a`,
`ls /`, `echo BOOT-OK` from cycle 60 M, and stops the simulation as soon as
the shell prints a line that is exactly `BOOT-OK`. `sim_soc.sv` now also
writes `sim_events.txt` (cycle stamp per TX byte and per misaligned trap),
which is where the timings come from.

| | cycles | at 50 MHz |
|---|---|---|
| `Run /bin/sh as init process` line | 51 272 437 | 1.025 s |
| first shell prompt | 73 149 888 | 1.463 s |
| wall time of the run | | 416 s |

The first prompt arrives after the typed input started (60 M); the
input is buffered by the 16550 and answered in order, so the prompt
figure is an upper bound on boot. `free`: total 6 664 kB, used 708,
free 5 604 (QEMU 5 340 free).
**Misaligned-access emulation ran exactly once**: one trap at cycle
22 556 222, mtval 0x801e3e6d — the kernel's own
`check_unaligned_access_emulated` probe (Spike shows the same single trap at
the same place, below). Neither the boot nor BusyBox nor the typed
commands made any other misaligned access.

### Spike boot (M10 acceptance item): DONE
Same kernel source and config, one config line changed
(`CONFIG_BUILTIN_DTB_NAME` -> `yarv/yarv-spike`), same initramfs; the DT
moves the devices to Spike's addresses (CLINT 0x0200_0000, PLIC
0x0c00_0000 with only context 11 since `--priv=mu` creates no S context,
16550 reg-shift 0 / io-width 1 / 10 MHz, timebase 10 MHz). The raw Image is
wrapped in an ELF at 0x8000_0000. Everything lives outside this repo in
`~/yarv-linux/spike/` (`build-spike-image.sh`, `run-spike.sh`,
`NOTES-spike.md`, `yarv-soc-to-spike.dts.diff`):

```
spike --isa=rv32imac_zicsr_zifencei --priv=mu -m0x80000000:0x800000 Image.elf
```

Reaches `/ # ` and answers `mount`, `ps`, `free`, `cat /proc/meminfo`,
`cat /proc/cpuinfo`, `dmesg`, nested `sh -c`. Steps to the prompt:
13 090 705, of which ~5.06 M are one WFI idle at the console handoff; ~8.0 M
instructions actually executed. `Run /bin/sh` at 12 625 898 steps.
Findings: (a) the QEMU "12.3 M instructions" in `NOTES.md` §3 came from
printk timestamps and includes the same idle, so it is not an executed-
instruction count; (b) Spike has PMP, so `head.S`'s `pmpaddr0` probe does not
trap there as it does on the SoC; (c) the `--isa` string should gain
`_zicntr` to match the SoC (nothing used it).

### SoC board top (item 3) — written, lint-clean, NOT synthesised
- `src/rtl/soc/top_soc.sv`: `sim_soc.sv` minus the SDRAM / SPI-flash
  models; rPLL as `top_module` (25 -> 50 MHz) plus `CLKOUTP` with
  `PSDA_SEL="1000"` (180°) as the SDRAM clock, as the cache repo's
  `fpga_top`; reset synchronised and gated on `rst_i` and PLL lock, with a
  power-up value on the synchroniser; UART RX, SPI MISO, GPIO
  double-flopped; GPIO per-bit tri-state. Embedded-SDRAM ports copied
  verbatim from `fpga_top.sv` lines 72-82: `O_sdram_clk/cke/cs_n/cas_n/
  ras_n/wen_n`, `O_sdram_dqm[3:0]`, `O_sdram_addr[10:0]`,
  `O_sdram_ba[1:0]`, `IO_sdram_dq[31:0]` (no `.cst` entries: the toolchain
  binds them by name). Boot ROM = `sim/sw/bootrom/build/bootrom.hex`
  (gitignored build product; path valid from the repo root).
- `src/phys/linux_soc.cst` / `.sdc`, `linux_soc.gprj` (SDC as
  `file.sdc`), `impl/remote_pnr_soc.sh <ref|WORKTREE> <tag> [seed]`.
- `impl/soc_rtl.sh` + `impl/soc_rtl/` (from the previous session) reviewed:
  byte-identical to the sim's `snap/d26e8df…` files.
- `verilator --lint-only --top-module top_soc` with the sim's `-Wno-`
  set: 0 warnings. Without it: 11, all pre-existing in core files.
  The rPLL needs a lint stub (rv32_pkg defines `GOWIN`); none exists in the
  repo, the one used lives outside it.

### yosys estimate of the whole SoC top (item 4) — PROVISIONAL
`impl/yosys_estimate_soc.sh` (approach and traps of `yosys_estimate.sh`).

| mapping | LUT1-4 | MUX2_LUT5-8 | ALU | logic cells | FF | BSRAM | DSP | LUT-RAM |
|---|---|---|---|---|---|---|---|---|
| default | 12 501 | 4 434 | 1 455 | 18 390 | 3 703 | 14 | 1 MULT18X18 + 1 MULT36X36 | 152 |
| `-nowidelut` | 9 315 | 0 | 1 451 | 10 766 | 3 703 | 14 | same | 152 |

Device: 20 736 LUT4 (assessment §4.1, unverified on this die), FF limit
15 750 (GowinSynthesis's own error message, 2026-09-15), 46 BSRAM.
BSRAM: 8 cache data + 4 tag + bootrom (SPX9). LUT-RAM: regfile (yosys has
no async-read BSRAM, so this inflates LUT/FF versus GowinSynthesis), PHT,
round-robin bits, the four UART/SPI FIFOs. Fell back to flops: only small
arrays (fetch buffer by design, two tiny ROMs) — no large memory.
The default row is the wide-LUT packing already known to be unstable on the
cache (D27); judge by `-nowidelut`.

| # | Decision | Reasoning |
|---|---|---|
| D30 | `soc_torture` runs in the SoC regress only | Its SDRAM addresses alias on the 16 KiB BSRAM build |
| D31 | Phase B checks device checksums against a cached checksum, over a window dirtied just before fence.i | The R-vs-S comparison and the dirty-free cache at fence.i each made the phase vacuous (mutant 2) |
| D32 | Mutants built from a private copy of the snapshot (`snapmut`/`obj_mut`), deleted after | Never the submodule; the shared snapshot was in use by a running regress |
| D33 | `make linux` passes on a shell OUTPUT line equal to `BOOT-OK`, and kills the sim there | The echo of the typed `echo BOOT-OK` must not count; the kernel otherwise idles to MAX_CYC |
| D34 | Board reset gated on PLL lock, synchroniser has a power-up value, `-init_primitives 1` | MCU top's proven scheme plus the cache repo's reset-chain lesson. The cache repo's working `fpga_top` build 11 dropped the lock gate without a recorded reason: first thing to check if the board never leaves reset |
| D35 | SPI on header pins 27-30 (MISO pulled up), not the configuration flash | No document in either repo settles the MSPI pins (NG-4 stays open); with no flash the loader falls back to UART |
| D36 | Spike boot from a Spike-specific DT build kept in `~/yarv-linux/spike/` | Spike's devices are fixed at other addresses; one config line differs |
| D37 | `remote_pnr_soc.sh` refuses a seed when `gw_sh` exposes no seed option | Gowin PnR measured deterministic (D4): N runs labelled N seeds would be one measurement |

### First GowinSynthesis + PnR of the SoC top: `soc-r1` (owner-run, 2026-11-27)
Run by the owner on 192.168.10.36 from a snapshot shipped from this working
tree; reports in `impl/runs/soc-r1/` (gitignored). The first attempt
failed before synthesis: the project had no process-config JSON, so the IDE
parsed every file as Verilog 2001 (`EX3444 'package' is an unknown type`).
Fixed with `impl/linux_soc_process_config.json` (SV2017, top `top_soc`,
50 MHz, place 2 / route 1, plain-text timing, init primitives).

| | used | device | |
|---|---|---|---|
| Logic (LUT + ALU + SSRAM) | 11 754 | 20 736 | 57% |
| Registers | 4 177 | 15 915 | 27% |
| BSRAM | 15 (12 SP, 2 pROM, 1 SDPB) | 46 | 33% |
| DSP | 1 MULT36X36 | | |

Yosys `-nowidelut` (10 766 cells) was the close estimate; the default
mapping (18 390) was not. **Timing: 49.392 MHz against 50, worst setup
-0.246 ns, TNS -2.628, 17 endpoints, hold clean.** Every failing endpoint is
`de_q.rs1_data[*]` from `fetch head_q[0]`, 20 levels, 60% routing:
`head select -> buf_fault RAMOUT -> decoded_valid -> pred_imm/imm ->
de_d.is_lr -> wb_src -> rs1_addr -> 5-bit forwarding compare (carry chain)
-> rs1_fwd mux`. It is the frozen design's group B, longer by the A-extension
and U-mode terms the decoder gained on this branch: the forwarding compare
used `rs1_addr_dec = uses_rs1 ? field : 0`, so it waited for the bottom of
the decoder case tree.

**Fix (D38):** compare the RAW field, AND `uses_rs*` in last. Same function
(x0 never forwards; an unused field was forced to 0). The old expression is
a `$fatal` equivalence assertion under `ifdef VERILATOR`, so every run
proves it: BSRAM regress 20/20, SoC regress 19 + 1 skip, SoC compliance
75 + 2, no assertion. Shipped to the host as `soc-r2`; **not yet PnR'd**.

### Torture phase D: code written through the D-cache, then executed
`phase_d()` (worker): the code region is pre-filled under bypass with
`c.li a0,-1; c.jr ra`, so code that never reached SDRAM returns -1 instead
of trapping; 4 rounds of cached halfword stores, one fence.i, calls through
function pointers: routine A crosses a 32-byte line and is already in the
I-cache from round 1, B all 32-bit, C a never-fetched line per round, S
self-modifying (overwrites the instruction after its own fence.i). Placed in
I sets above `.text` and away from the stack's D sets, so the lines are
still dirty at the fence.i. Total test 12 373 026 cycles.

| mutant (private copies, deleted) | phase D alone | full test |
|---|---|---|
| flush does not invalidate the I ways | 0xD4 (S returns OLD) | 0xD4 |
| flush skips the D writeback | 0xD1 (returns the filler) | 0xB0 (phase B first) |
| core: no refetch after fence.i | 0xD4 | — |

This closes the M7 acceptance item "torture test extended with code-write
phases".

### Loader load time (M9 acceptance, `sim/soc/loadtime.py`)
Measured on the SoC sim, extrapolated linearly (fit residuals: SPI 3.7 k
cycles on 62 M, UART 2 cycles).

| path | 1 MiB | 4 MiB | Linux Image (1 835 244 B) | fit |
|---|---|---|---|---|
| SPI flash (clk/4 = 12.5 MHz) | 4.98 s | 19.94 s | 8.72 s | 12 080 + 237.65 clk/B |
| UART 115200 | 91.0 s | 364.1 s | 159.4 s | 4340 clk/B (line rate) |

SPI is CPU-bound, not wire-bound: 32 of 238 clocks per byte shift bits, the
rest is the bit-serial CRC loop at IPC 0.29 (data-dependent branch, ~6
mispredicts/byte, boot-ROM fetch starvation). A branch-free CRC step or a
nibble table would cut it several-fold; CLKDIV 0 would save only ~7%. Not
done. The UART path is line-bound (the loader needs 193 clk/byte, 22x under
the line).

### Board boot kit
`sim/sw/bootrom/yboot.py`: waits for the loader's 'Y', sends a frame (or
frames an SDRAM .hex on the fly, entry 0x8000_0000 by default), reports
'K'/'E', then stays on the line as a terminal. Copied to the owner's host
(`~/yarv-boot/`, with `linux.yl`); the board's UART there is `/dev/ttyUSB1`
(Sipeed debugger `if01`, FT2232-compatible 0403:6010).
**Found while preparing it: the loader jumped with a0 = 'K'** (the ack byte
it had just sent). Linux reads a0 as the boot hart ID and a1 as the DTB
pointer; `make linux` had never caught it because it boots through
`bootrom_linux.hex`, which zeroes both. yload now sets a0 = mhartid,
a1 = 0 (D40). `make linux-flash` boots through the real loader (frame at
2 MiB in the flash model); `sim_main` gained `UART_RX_WAIT=<string>` so
typing starts only once the console has printed the prompt, whose time
depends on the load.

| # | Decision | Reasoning |
|---|---|---|
| D38 | Forwarding compare on raw fields, `uses_rs*` last | soc-r1's 17 failing endpoints all sat behind the decoder tree through `rs1_addr_dec`; equivalence asserted in sim |
| D39 | `impl/linux_soc_process_config.json` mirrors the MCU's, with 50 MHz and init primitives | Without it the IDE defaults to Verilog 2001; the Tcl wrapper sets the same options for CLI runs |
| D40 | yload jumps with a0 = mhartid, a1 = 0 | RISC-V Linux boot protocol; a1 = 0 selects the built-in DTB |
| D41 | Load-time figures extrapolated linearly from 4 KiB-256 KiB runs | A 4 MiB UART load is 18 G cycles of simulation; the fits are linear to within a few cycles |

### Board bring-up of the SoC (2026-11-27, evening): the SDRAM read bug
- `soc-r2` (D38 forwarding fix) **closes 50 MHz: +0.015 ns, 0 failing
  endpoints** (soc-r1: -0.246). Logic 11 541 / 20 736 (56%), BSRAM 15/46.
  Limiter unchanged (`head_q -> decoder -> de_q.rs1_data` / `req_pc_q`).
  Reports in `impl/runs/soc-r2/`. +0.015 is inside the noise.
- On the board the loader worked (`Y`, 1.8 MB at 115200 in 159 s, `K`), and
  then **nothing ran from SDRAM**: Linux, memtest and CoreMark all silent.
  `K` only proves the CRC of the bytes received, not what reached memory.
- **Diagnosis tool: `sim/sw/sdram_probe`**, a boot ROM that runs from ROM and
  registers only and prints six SDRAM tests (bypass word, address walk,
  data walk, cached write + fence.i, bypass write + cached read, code run
  from SDRAM). Board result: **every read returned the word at A+4**, some
  bits mid-change; writes were fine.
- **Cause:** the board clocks the SDRAM with CLKOUTP at 180 degrees
  (`PSDA_SEL "1000"`); the sim clocked the model in phase. At 180 degrees
  the device drives each burst word half a cycle earlier, and the
  controller's posedge capture already saw the next word. **Reproduced in
  sim** with the new `+SDRAM_CLK180` (model on the inverted clock): the probe
  fails with the board's exact pattern. A phase sweep on the board: 0
  degrees reads all-ones (commands not taken), so 180 stays.
- **Fix (D43):** the controller captures read data on the falling edge of
  clk and hands it to the posedge pipeline. Works in both phases, latency
  unchanged. Controller `m6-burst` 4d6fca7, cache `m6-burst` fe1eb3c (pin),
  cache `make sim` ALL CHECKS PASSED, `make bist` PASS. **Board: the probe
  passes** (`soc-probe-fix`). `soc-r3` = soc-r2 + the fix, on the host for
  the Linux run. SoC regress green in phase and with `+SDRAM_CLK180`
  (`SOC_PLUSARGS=+SDRAM_CLK180 python3 sim/soc/regress.py`).
- Lesson: **a simulation that clocks every device in phase cannot see a
  capture-window bug that depends on a board clock phase.** The board top's
  PLL phases must be modelled (or bounded) in sim.

### M9b: boot from the microSD card (sim done, board pending)
- `sim/sd_spi_model.sv` (worker): SD card in SPI mode, `+SDCARD`,
  `+SDINIT`, `+SDSC`, `+SDLOG`, `+SDDELAY`, `+SDNCR`; CRC7 checked on
  CMD0/CMD8, real CRC16 on data, CMD0/8/55/41/58/59/16/17/18/12/9/10.
  `sim/sw/soc_sdtest` (SDHC + SDSC) in the SoC regress, mutation-checked
  (start token, CCS, data CRC, init clock).
- The sim gained the board's **2-flop MISO synchroniser** (it had none):
  SPI at clk/4 only works with a 1-cycle card delay, so the loader runs the
  card at clk/8 (4 core clocks per half period; boots with `+SDDELAY` 1-5).
- `yload.S` (worker): **SD -> UART**, the SPI-flash source is gone (D42).
  Init at 390.6 kHz (CMD0, CMD8 + v1 fallback, ACMD41 bounded, CMD58/CCS,
  CMD16 for SDSC), then CMD18 from **sector 2048**, CMD12. Nibble-table CRC
  and a pipelined SPI stream: **238 -> 71.5 clk/byte**; the Linux Image
  loads in 2.63 s (UART: 159 s). ROM 1064 / 2048 bytes. Any SD failure
  falls back to the UART (`yload_sd_badcrc`: `EYK`).
- **`make -C sim/soc linux-sd`: PASS** — loader `K` at 131.4 M cycles
  (2.63 s), `Run /bin/sh` 182.7 M (3.65 s), first prompt 198.5 M (3.97 s);
  one misaligned trap (the kernel's probe). This is also the first proof
  in sim of loader -> kernel with the D40 register convention.
- `top_soc` pins moved to the TF slot in `linux_soc.cst` (CLK 83, CMD 82,
  DAT0 84, DAT3 81, pull-ups). **Not yet synthesised** (soc-r3 still has
  the old ROM and header pins). Card prep:
  `dd if=linux.yl of=/dev/sdX bs=512 seek=2048 conv=fsync`.

### Board kit additions
`sim/sw/soc_memtest` (8 MiB SDRAM test that prints), the CoreMark SoC frame,
`yboot.py`; all in `~/yarv-boot/` on the owner's host.

| # | Decision | Reasoning |
|---|---|---|
| D42 | The SD card replaces the SPI-flash boot source | Same controller, pins move to the TF slot; the configuration-flash pins (NG-4) are no longer needed |
| D43 | SDRAM read data captured on negedge clk, 180-degree device clock kept | 0 degrees fails on the board (all-ones); negedge capture sits mid-window at 180 and works in phase too |
| D44 | `+SDRAM_CLK180` and the 2-flop MISO synchroniser in the SoC sim | Both are board behaviour the sim did not model; each hid a real bug class |
| D45 | Remote run directories: `soc-rN` = full SoC builds, `soc-probe*` = diagnostics; broken `soc-r1`/`soc-r2` deleted on the host after their reports were copied to `impl/runs/` | Owner request |

### M10 on the board: Linux boots (2026-11-27, owner-run)
**Owner report: "linux booted!"** on `soc-r3` (soc-r2 + D43 negedge capture,
UART loader with D40, header SPI pins), loaded with
`~/yarv-boot/yboot.py linux.yl` over the 115200 UART (~159 s of transfer).
This is the first Linux shell on the yarv32 silicon. Not yet recorded:
power-on/`K`-to-prompt time and the 5-consecutive-boot reliability run
(§6.3), and the SD-card boot (`soc-r4`, M9b), which would cut the load from
159 s to ~2.6 s.

## Session 4 (2026-11-27, late): resume prompt #03

Item 1 of the prompt (Linux on the board, `soc-r3`) was already reported
done above. The Gowin host refused key-based ssh from this machine
(`Permission denied (publickey,password)`), so nothing was shipped: soc-r4
and the seed runs wait for the owner (or for a password, used only through
a temporary SSH_ASKPASS helper).

### SDRAM clock phase in sim: board phase is the default (D46)
`sim/soc/sim_soc.sv` now clocks the SDRAM model on the inverted clock unless
`+SDRAM_CLK0` is given (`+SDRAM_CLK180` is accepted and is a no-op). Every
SoC sim tool (`regress.py`, `compliance.py`, `linux.py`, `make linux-sd`)
therefore runs the board's phase by default. `make -C sim/soc regress` runs
the set twice: board phase, then `SOC_PLUSARGS=+SDRAM_CLK0`, so the
controller's negedge capture stays checked in both.

### Fetch head select: `FE_HEAD_REG` knob (item 3, NOT PnR'd)
Every worst setup path of MCU run 8, soc-r1 and soc-r2 starts at a fetch
`head_q` bit (fanout 154/306) or at `head_next = head_q + 1` (fanout 300),
with routing at 54-63% of the path. `fetch_stage.sv` gained
`FE_HEAD_REG` (`rv32_pkg`, default **0**): at 1, head+1 is a register loaded
with `head_d + 1`, and the head and head+1 indices are replicated three ways
(instruction word / PC / 1-bit metadata), each copy `syn_preserve`, so no
flop drives more than about a third of the old load and no adder sits behind
`head_q`. Behaviour-identical: BSRAM `make regress` 20/20 with **identical
cycle counts on every test** at 0 and 1, and an equivalence `$fatal` checks
every copy against `head_q` / `head_q + 1` each cycle under VERILATOR
(mutant: one copy loaded with `head_d` instead of `head_d + 1` -- every test
dies). Default stays 0 so soc-r4 measures only the SD boot change; the
A/B is one PnR run with the knob at 1 (soc-r5). Whether GowinSynthesis keeps
the copies (`syn_preserve`) must be read off the netlist / fanout in the
report, not assumed.

### SDRAM I/O constraints: deferred (D47)
The capture window to constrain is written down in `src/phys/linux_soc.sdc`
(setup 20 ns - tAC - route, hold tOH + route, against clk_core's fall). The
die's tAC/tOH are not in either repo nor found in DS226/UG206; typical 166 MHz
SDR figures (tAC 5.4 ns at CL3, tOH 2.5-3 ns) leave ~14 ns of setup, so the
hold side is the open risk, covered empirically by the board probe. No
invented numbers go into the constraints.

| # | Decision | Reasoning |
|---|---|---|
| D46 | SoC sim clocks the SDRAM model at the board's 180 degrees by default; `+SDRAM_CLK0` for in-phase; `make regress` runs both | The sim must model the board by default (D43/D44 lesson); the in-phase run keeps the controller phase-independent |
| D47 | No `set_input_delay`/`set_output_delay` on the SDRAM ports until the die's AC table is known | Constraints from invented numbers would report a margin nobody measured; the window and the method are written in the .sdc |
| D48 | `FE_HEAD_REG` added default 0, behaviour-identical, for a one-variable PnR A/B | Attacks the head_q fanout that starts every worst path; soc-r4 stays a pure SD-boot change |

### soc-r4 shipped wrong, then re-shipped (2026-11-27)
The first `soc-r4` was a full `git archive` of the commit, so it carried
BOTH projects. The IDE opened `rv32imac_Zicsr_Zifencei.gprj`: top
`top_module` (the MCU), `Global_Freq` 55, MCU hex files missing, so most
of the design was swept (`NL0002`). That bitstream is not the SoC. The
directory was moved to `~/gowin_proj/soc-r4-broken`, and `soc-r4` was
re-shipped with soc-r3's exact layout: `linux_soc.gprj`, its process config,
the files it names, regenerated `impl/soc_rtl/`, `bootrom.hex`, `run.tcl`
(file list diffed against soc-r3: identical). Rule (D49): **a snapshot
for the Gowin host carries one `.gprj` and only the files it names**, which
is what `remote_pnr_soc.sh`'s WORKTREE path does. A whole-tree archive is never
shipped.

### Host cleanup (2026-11-27, owner request)
`~/gowin_proj` on 192.168.10.36 now holds only `soc-r3` and `soc-r4`.
Deleted: `soc-probe`, `soc-probe-fix`, `soc-probe-p0000/p0010/p0100`,
`soc-r4-broken`, and, on the owner's explicit choice, the MCU directory
`rv32imac_Zicsr_Zifencei` (the frozen run 8 location), `yarv32` and
`yarv32-native-caches`. Before deleting, the timing/resource reports were
copied into `impl/runs/<name>/` (gitignored); the MCU ones are in
`impl/runs/mcu-run8-frozen/`. A future MCU run therefore starts from a
fresh directory (`impl/remote_pnr.sh`).

### soc-r4 PnR (owner-run, 2026-11-27): 50 MHz closed, +0.311 ns
`f7674ba` (SD loader in ROM, TF pins, `FE_HEAD_REG = 0`), top `top_soc`
confirmed in the synthesis log. Reports in `impl/runs/soc-r4/`.
- **Worst setup +0.311 ns** (soc-r2: +0.015), hold +0.212, 0 failing
  endpoints. Logic 11 710 / 20 736 (57%), FF 4 209 (27%), BSRAM 15/46,
  DSP 2/24.
- **The limiter moved.** 24 of the 25 worst paths now start at
  `u_csr_regfile/regs[8]` (bit 11) and run through `d_mcause` ->
  `wfi_halt_d` -> `trap/we_mstatus` -> `trap/vec_target` (carry chain) into
  fetch `pc_q` / `req_pc_q` and one cache `slot_lookup_q`: the trap-entry
  target (vectored mtvec + 4*cause) launching the next fetch. The fetch
  `head_q -> decode -> de_q.rs2_data` path is now at +0.972, sixth.
  So `FE_HEAD_REG` (D48) no longer attacks the worst path; its A/B still
  says whether the head-select group moves, but it cannot move the
  worst slack. The next lever for the worst slack is the trap target:
  register `vec_target` (trap entry is rare, a cycle there costs ~nothing)
  or compute it from flopped mtvec/cause.
- +0.311 is one run, still below the §6.3 +0.7 ns GO line (CONDITIONAL).

## Session 5 (2026-12-04): Route B planning

### Beresheet comparison and the transition plan (docs only)
The owner pointed at Beresheet_core (VladislavPerepelichnyi), which boots
Sv32 Linux 6.9 through OpenSBI on a Tang Nano 20K at 24 MHz. Read at
`6f940cd` and compared in `docs/linux_assessment.md` §4.5; the transition
from nommu to Sv32 + OpenSBI is planned as steps T0-T7 in §6.5. No RTL
changed.

| # | Decision | Why |
|---|---|---|
| D50 | B5's TLB size (8-16 per side) withdrawn; TLB size becomes a PnR parameter, starting at ITLB 4 / DTLB 4 | Beresheet measured ~3.5 ns per DTLB doubling on this device; like the PHT, the size is set by timing |
| D51 | With translation on, a TLB is fed only from a registered address; S/U pays cycles (captured D launch, no in-cycle fetch redirect) and M-mode keeps today's fast paths | The combinational ALU-to-DTLB path is what holds Beresheet at 24 MHz; also makes store page faults precise for posted stores |
| D52 | Route B goes behind `S_MODE_EN` / `SV32_EN` (default 0, cycle-identical when off) on a new branch `linux-mmu`; nommu stays the fallback until the MMU build boots 5/5 | One variable per PnR run, and the board always keeps a working Linux |
| D53 | Before M11, register the trap-entry target (soc-r5) | soc-r4's limiter is `trap/vec_target`, which M11 doubles (M/S target, delegation) |
| D54 | MMU memory layout: kernel at the base, initramfs +4 MiB, DTB +7 MiB - 64 KiB, OpenSBI +7 MiB, DT memory 7 MiB | Sv32 kernel needs a 4 MiB-aligned base; Beresheet's working layout |

### T0 board items skipped; UART loader kept (owner, 2026-12-04)
The owner had no time for the T0 board checks and asked to keep the UART
loader as the fallback and go straight on with the plan on `linux-mmu`.
T2 (chainable `YM` frames, `fe7ceda`) keeps the `YL` single-image UART path
and the SD path unchanged; a chain only adds frames.

### T0b + T3 (M11): S-mode behind `S_MODE_EN` (sim done, NOT PnR'd)

| # | Decision | Why |
|---|---|---|
| D55 | D53 implemented as a concatenation, not a register: vectored `mtvec` BASE[5:2] is WARL-forced to 0, so the trap target is `{tvec[31:6], code, 2'b00}` | Removes the `vec_target` carry chain (soc-r4's limiter) at zero cycles; legal WARL, and a VERILATOR assert checks it equals BASE + 4*code |
| D56 | `S_MODE_EN` in `rv32_pkg` (default 0) gates every S CSR, SRET, delegation and the S trap path | Knob-off build must be cycle-identical (quicksort 48510 both before and after) |
| D57 | `mip.SEIP` is read-only: it is the PLIC context-1 line only, no software-writable bit ORed in | Simpler and enough for OpenSBI/Linux, which never write SEIP; a spec-allowed choice for a platform without a hypervisor |
| D58 | `satp` exists but keeps Bare (writes with MODE=1 ignored) until `SV32_EN` | WARL-legal; Linux probes satp and falls back cleanly |
| D59 | `sstatus.SUM/MXR` are writable even without an MMU | They are state OpenSBI and `rv32mi-illegal` probe for; no effect without translation |

Verified:
- BSRAM `make regress`: 21/21 with `S_MODE_EN=0` (cycle-identical) and with
  `=1`. New oracle `sw/isa/smode_ops` (19 checks; with S it runs the whole
  delegation/sret/TSR/TW/TVM/counteren/interrupt-priority matrix, without S
  it checks misa and passes). Mutation-checked: deleting delegation,
  ignoring sie, sret keeping MPRV, ignoring TSR, and S-before-M interrupt
  priority are each caught.
- `make compliance`: S=0 73 pass / 4 xfail; S=1 77 pass / 6 xfail. rv32si
  now builds always and runs only on an S core (`VPARAMS` decides in both
  BSRAM and SoC targets). Two new S-only expected failures: `rv32si-dirty`
  (needs Sv32, T5) and, on the Harvard BSRAM core only, `rv32mi-illegal`
  case 2 -- with S present it goes on to trap `sfence.vma`/`satp` under TVM,
  and its handler verifies mtval by loading the instruction from mepc, i.e.
  a data load of I-mem. On the SoC (unified memory) it passes.
- SoC compliance S=1: 80 pass / 3 xfail (ma_data, pmpaddr, rv32si-dirty).
- SoC regress S=1: both phases (board SDRAM phase and +SDRAM_CLK0) 28 pass / 1 skipped.
- Env change for rv32si (`sw/compliance/env/riscv_test.h`): `RVTEST_RV32S`
  sets MPP=S and delegates SSIP/STIP like upstream; `trap_vector` accepts
  cause 9; `stvec_handler` delegation done only when the test defines one,
  so S-less cores never touch stvec/medeleg.

nommu Linux on the S_MODE_EN=1 SoC model: boots to the shell (`Run /bin/sh` 51.27 M cyc, first prompt 73.15 M cyc), so S being present does not disturb the shipping M-mode kernel.

Still open for T3 acceptance: PnR of
`S_MODE_EN=1` (soc-r5).

### T3: Spike co-sim of an S program (`sim/cosim/smode`)
`make -C sim/cosim/smode cosim`: M delegates illegal / breakpoint /
ecall-U and SSI, mrets to S; S does an sscratch round trip, an illegal
`csrr mstatus`, an `ebreak`, takes an SSIP interrupt, srets to U; U does an
ecall and an illegal `csrr sstatus` (both delegated), then jumps to an
unmapped address, an access fault that lands in M. Every handler reads
cause/epc/tval/sstatus into registers, so the diff checks them against Spike
`--priv=msu`. **PASS, 94 retires**, the interrupt taken at the same
instruction boundary as Spike.

| # | Decision | Why |
|---|---|---|
| D60 | `ebreak` writes its own pc to xtval (was 0) | Spike does; both are legal, and matching keeps the co-sim exact. Data-only change to the CSR write, cycle-identical. |
| D61 | Both sim Makefiles build each distinct `VPARAMS` into its own `obj_dir_<hash>` / `obj_soc_<hash>` | An S/no-S A/B used to need a manual clean, and a forgotten one runs a stale model silently |

Re-verified after D60: quicksort / ecall cosims PASS, `make regress` 21/21
and `make compliance` 73+4 / 77+6 with S off / on.

### soc-r5a PnR (2026-12-04): +0.036 ns, 50 MHz closed; limiter back in decode
`impl/remote_pnr_soc.sh HEAD soc-r5a` at `3f15747` (S_MODE_EN=0, trap
target as concatenation D55). The first attempt, soc-r5, never ran: this
`gw_sh` rejects `set_option -init_primitives`; the line is gone and the
script now fails loudly unless `cmd.do` carries `-init_all` (it does, from
the process config's `Initialize_Primitives`, exactly as soc-r4).
- Worst setup **+0.036 ns**, hold +0.313. `trap/vec_target` is gone from the
  25 worst paths: D55 removed the soc-r4 limiter.
- New limiter, 18 of 25 paths: `fetch head_q[2] -> buf_fault RAMOUT ->
  pred_imm -> src_instr32 -> de_d.csr_wren -> sys_op -> wb_src ->
  reg_write -> uses_rs1 -> rs1_addr -> regfile -> rs1_fwd -> de_q.rs1_data`.
  The register-file READ ADDRESS was `uses_rs1 ? rs1_field : 0`, so the
  whole decoder cone (now longer by the M1/T3 CSR-legality terms) sat in
  front of the regfile. The other 7 are `head_q[0] -> u_cache` skid/slot
  registers at +0.396 and up.

| # | Decision | Why |
|---|---|---|
| D62 | Register-file read addresses come straight from `rs1_field`/`rs2_field`; `de_d.rs*_data` is zeroed after the read when the source is unused | Bit-identical (an unused source read x0 = 0 before, is forced to 0 now; forwarding already required `uses_rs*`), and takes ~6 ns of decoder cone out of the regfile address. quicksort 48510 cyc unchanged, all cosims/compliance/regress green |

### soc-r6 PnR (2026-12-04): +0.218 ns with D62
Working tree = `3f15747` + D62, S_MODE_EN=0. Worst setup **+0.218 ns**
(soc-r5a +0.036), hold +0.313, `-init_all` present. The decode
`uses_rs1 -> regfile` group is gone from the 25 worst paths. New order:
`ex_state_q -> u_dport -> bus_bridge accept -> axi awaddr -> u_plic`
claim/complete decode `-> insvc_q` (+0.218 .. +0.747, MMIO, three
fabric levels in one cycle as in PnR run 1 of the MCU), then
`head_q[1] -> u_cache slot_lookup_q / fetch req_pc_q` (+0.486), then
`u_cache rq_blk_q -> fetch buf_pred_lo_q` (+0.827). Nothing in the list
is new logic from T3.

### T1 done (background agent, 2026-12-04): MMU Linux + OpenSBI on Spike/QEMU
Outside this repo, in `~/yarv-linux` (notes `NOTES-mmu.md`, build
`build-mmu.sh`, images `mmu/images/`, boot set `Image`, `rootfs.cpio`,
`yarv-mmu-soc.dtb`, `fw_dynamic.bin`). OpenSBI 1.8.1 fw_dynamic -> Linux
6.18.64 Sv32 in S -> BusyBox hush in U reaches an interactive prompt on
Spike (`--priv=msu --pmpregions=0`, rv32imac_zicsr_zifencei_zicntr, no
Sstc) and on QEMU `virt` with `pmp=false` (also with `priv_spec=v1.10.0`).
The D54 layout fits unchanged (Image 1.31 MB in memory of 4 MiB; cpio
207 KB; DTB 1.7 KB; OpenSBI reserves 320 KiB of its 1 MiB). 12.62 M
instructions to the prompt: OpenSBI 3.89 M, kernel 8.66 M. MemTotal 5852 kB
against nommu's 6664 kB.

Requirements it found, checked against T3:
- Already met: `mstatush` reads 0 without trapping (OpenSBI clears it on
  every trap entry); `scounteren` exists whenever `misa.S` does (OpenSBI
  writes it unconditionally); `menvcfg` / `mcountinhibit` trap (if
  `menvcfg` existed, `menvcfgh` would have to as well); `medeleg` bits
  12/13/15 writable; precise `ebreak` (semihosting probe); illegal-CSR
  traps precise; **`mip.SEIP` RMW only touches the software bit** -- D57
  makes SEIP read-only, so the in-tree Spike's SEIP storm (only one typed
  line accepted; a Spike `csrs.cc` bug, QEMU is fine) cannot happen here.
- **New for T5: `satp.ASID` must read 0** (or the TLB must really tag by
  ASID). Linux writes all-ones to ASID and reads it back; any sticking bit
  enables its ASID allocator and it stops flushing on context switch, which
  with a global-flush, ASID-ignoring TLB is silent cross-process corruption
  after the first fork. §6.5's "ASID stored and ignored" is therefore wrong:
  **ASID is NOT stored** (D63).
- `time` reads go direct when OpenSBI sets `mcounteren.TM` (it does when
  the probe passes), else trap and are emulated -- both work.

### Paused (owner request, 2026-12-04 late) -- state and resume point
Committed on `linux-mmu`: fe7ceda (T2), 9e97c54 (T0b+T3), 3f15747 (S
co-sim, D60/D61), 8f8196e (D62, soc-r5a/soc-r6).

UNCOMMITTED in the working tree (all sim-verified except the last item):
- D63 `satp.ASID` reads 0 + `smode_ops` check (mutation-checked).
- `misa` M bit: every value since `main` set bit 13 (N) instead of 12 (M)
  -- OpenSBI printed `rv32iacn`. Now built from letters; `csr_ops` /
  `amo_ops` expectations fixed (they had enshrined the bug). **`main` has
  the same bug (0x4000_2104) -- fix it on `main-fixes`.** BSRAM regress
  21/21 and compliance 73+4 / 77+6 green; SoC regress 28/1 skipped both
  phases; T4 rerun PASS with OpenSBI now reporting `Base ISA: rv32imac`
  (both built before the incomplete TRAP_REDIR_INCYCLE edit).
- T4 harness `sim/soc/opensbi.py` + payload `sim/sw/sbi_payload/`: OpenSBI
  1.8.1 fw_dynamic via the real loader from the SD model (T2 chain) ->
  S payload: DBCN console, misaligned lw emulated through MPRV, rdtime, 3
  SBI timer ticks, `T4-OK` at 39.5 M cycles. **T4 PASSES in sim.**
- T1 report logged (above), D63.
- **INCOMPLETE, does not build yet**: `TRAP_REDIR_INCYCLE` (fetch
  parameter + `branch_trap_i`/`branch_nt_addr_i`; execute outputs
  `branch_trap_o`/`branch_nt_addr_o`). Still to do: wire both in
  `rv32imac_zicsr_zifencei.sv` and pass `TRAP_REDIR_INCYCLE = !S_MODE_EN`
  to fetch. Why: **soc-r6s (S_MODE_EN=1) failed at -3.23 ns** --
  `u_plic prio_q -> interrupt pick -> priv/delegation -> sync_cause ->
  tvec mux -> trap redirect_addr -> fetch imem_req.addr -> launch ->
  u_cache slot_lookup_q`. A trap redirect then loads only pc_q (+1 cycle
  per trap) and the trap target leaves the I-side address path.

Next steps, in order:
1. Finish the TRAP_REDIR_INCYCLE wiring; regress/compliance/cosims both
   ways (S off must stay cycle-identical), SoC regress, T4 again; commit
   with D63/misa/T4.
2. PnR soc-r7s (S on). If still negative, next lever: register the PLIC
   meip/seip lines (+1 cycle interrupt latency, free).
3. T4 on the board (board on the Gowin host; needs an S=1 bitstream that
   closes timing, i.e. after step 2).
4. T5 Sv32 behind `SV32_EN` (ASID reads 0 per D63), then T6, T7.

### Resumed (2026-12-04): TRAP_REDIR_INCYCLE wired, committed with D63 / misa / T4
`rv32imac_zicsr_zifencei.sv` now passes `TRAP_REDIR_INCYCLE = !S_MODE_EN`
to fetch and wires execute's `branch_trap_o` / `branch_nt_addr_o`. With S
on, a trap-class redirect (sync trap, interrupt, mret, sret) only loads
`pc_q` and its read goes out next cycle; mispredicts and fence.i keep the
in-cycle launch through `branch_nt_addr`, which carries no trap target.
With S off the build is unchanged.

Verified on this tree: BSRAM regress 21/21 S off and S on (quicksort
48510 both); compliance 73+4 xfail (S off) / 77+6 (S on); cosims
quicksort / ecall / smode PASS; SoC regress 28 pass / 1 skipped both
phases (S off); SoC compliance S on 80+3 xfail; T4 PASS, `T4-OK` at
39 538 811 cycles (39 538 791 before: +20, one cycle per trap redirect).

Next: PnR soc-r7s with S on, then T4 on the board, then T5.

### soc-r7s PnR (2026-12-04): +0.357 ns with S ON -- 50 MHz closed
Tree 4cddb6f with `rv32_pkg::S_MODE_EN = 1` set only for the ship (the
committed default stays 0). Worst setup **+0.357 ns**, worst hold
+0.313 ns (SPI/UART RX flops). soc-r6s was -3.23 ns on the same S-on
core; TRAP_REDIR_INCYCLE is the only change between them.
Endpoint list (25 worst setup) has two groups, close together:
- `u_plic/prio_q -> rmux -> csr_rdata -> u_trap tvec -> de_q.valid ->
  sync_cause -> u_trap n307 -> tvec -> u_csr_regfile regs[6]` (+0.357,
  +0.510, +0.639): the interrupt pick now ends at the CSR trap write
  (xepc/xcause/xtval), not at the I-side address. The register-the-PLIC-
  lines lever from soc-r6s is still there if this becomes the limiter.
- `fetch head_q[2] -> decode cone` (+0.539 ... +0.658): the MCU's frozen
  limiter, as in soc-r5a/r6.
The fetch -> imem address -> cache slot lookup leg is gone from the list.
Next: T4 on the board with this bitstream.

### T4 on the board (2026-12-04): PASS
soc-r7s bitstream (S on, +0.357 ns) loaded into SRAM only
(`programmer_cli --device GW2AR-18C --run 2`, flash untouched) on the
board attached to the Gowin host; the T4 chain (payload + DTB + OpenSBI
1.8.1 fw_dynamic + fw_dynamic_info, 274 963 bytes, the same 4 YM frames
the sim boots) sent over the 115200 UART fallback with `yboot.py`
(non-interactive, kit in `~/yarv-boot/t4/` on the host). Console:
OpenSBI banner with `Base ISA: rv32imac`, MIDELEG 0x222, MEDELEG 0xb109,
then `misaligned lw emulated`, `rdtime ok`, `ticks: T1 T2 T3`, `T4-OK` --
identical to the sim. The T4 gate (OpenSBI + S payload, no MMU) is met in
sim and on silicon. Next: T5 (Sv32 behind `SV32_EN`).

### T5 (2026-12-04): Sv32 behind `SV32_EN` -- sim green, NOT PnR'd
New `src/rtl/core/mmu.sv`, instantiated by the CPU top only when
`SV32_EN = 1` (package default 0; sim A/B with `-GS_MODE_EN=1 -GSV32_EN=1`;
`ITLB_N` / `DTLB_N` = 4 in `rv32_pkg`). With `SV32_EN = 0` the core is
cycle-identical to bddf6d4: BSRAM regress cycle columns diffed equal against
a HEAD build, S off and S on.

Decisions:
- **D64 The MMU sits at the CPU's ports, not inside the stages.** It owns
  the D-mem, peri and I-mem ports between the core and the memories /
  caches. With translation off (M-mode without MPRV, or satp Bare) every
  port is a wire, gated only by "the MMU has nothing of its own in flight",
  so the M-mode fast paths (live D-mem load launch, in-cycle fetch launch)
  are unchanged.
- **D65 Translated D accesses always take the captured launch.**
  `d_xlate_o` turns execute's live load launch and its peri split off, so
  the request reaching the DTLB comes from flops. Cycle L: DTLB lookup on
  that request, result (PA or fault) registered. Cycle L+1: a fault comes
  back in place of `wready`, a good translation is accepted into a one-entry
  output buffer that drives the D-mem or the peri bridge by PA bit 28. So
  permission is known before a posted store retires: store page faults are
  precise, and no regfile-derived value reaches a TLB compare and a memory
  address in one cycle. Cost: one cycle per translated access (the price of
  the M-mode live load, which is still there in M).
- **D66 I side: a one-entry stage register in front of the ITLB.** Fetch's
  in-cycle launch ends at that flop; the PA goes to the I-mem / I-cache next
  cycle. A fetch fault is injected as a response, in order, once every older
  I response has been delivered. Fetch's own `IMEM_ADDR_W` range check is
  off while translating (it would check the VA); the MMU checks the PA.
- **D67 Walker: shared, two levels, through the D port** (coherent with
  stores through the D-cache). D side has priority over I. **Svade**: A = 0,
  or a store to D = 0, page-faults; the hardware never writes a PTE (Linux
  sets A/D itself when the CPU lacks Svadu). A store that hits a TLB entry
  with D = 0 re-walks, so software setting D needs no sfence. A leaf PPN
  above 4 GiB or a PTE address in the peripheral window is an access fault.
- **D68 TLBs: fully associative, round robin, 4 KiB + 4 MiB pages, no
  ASID** (satp.ASID reads 0, D63), overlapping entries invalidated on fill.
  `sfence.vma` and a satp write flush both TLBs and refetch from the next
  instruction; a walk in flight at a flush does not fill.
- **D69 Spanning fetch fault**: a 32-bit instruction whose upper half faults
  traps with epc = the instruction's start (`hold_pc_q`) and tval = the
  faulting page, as the spec (and Spike) require.

New oracle `sim/sw/isa/sv32_ops` (16 checks: walk, megapage, R/W/X/U,
SUM, MXR, Svade A and D, misaligned megapage, W without R, PPN above 4 GiB
access fault, sfence.vma remap, MPRV, U code with delegated ecall, spanning
fetch fault). Self-skips (0x600D + 0x5EED at 0x2008) without misa.S or when
satp.MODE does not stick. New co-sim `sim/cosim/sv32` runs the same image
against Spike --priv=msu: **PASS, 6933 retires**. Two test-side fixes the
co-sim forced, both Harvard/ASID artefacts, not RTL bugs: the MXR load goes
to x0 (it reads a code word through the D side), and check 1 writes MODE
only (Spike implements ASID). Two test bugs found on the way: linker
relaxation had moved the `.org 0xFFE` spanning half to 0xFFC
(`.option norelax`), and an unaligned `xfunc`.
Compliance env: `DRAM_BASE` is 0 (our images link at 0); with that
`rv32si-dirty` passes under SV32 and stays an XFAIL without it.

Verified on this tree:
- BSRAM regress 22/22 in all three configs (S off, S on, S + SV32);
  quicksort 48510 in all; sv32_ops 11773 cycles (SV32).
- BSRAM compliance 73+4 / 77+6 / 78+5 xfail.
- SoC regress 29 / 1 skipped both SDRAM phases (S on, S + SV32; sv32_ops
  32769 cycles on the SoC); SoC compliance 75+2 / 80+3 / 81+2.
- Co-sims quicksort / ecall / smode / amo_stress / coremark / sv32 PASS.
- Mutation check, sv32_ops against 13 single-line RTL mutants (SUM / MXR
  ignored, A or D not checked, megapage alignment, W without R, PPN above
  4 GiB, no TLB flush, S fetching a U page, store without W, U touching an
  S page, no re-walk on a D = 0 hit, spanning-fault epc): **13/13 caught.**
  The first pass missed two -- check 3's read-only page had D = 0 and check
  11's W-only PTE was not a leaf, so other rules faulted them first; the
  PTEs now isolate the rule each check is named for (R A D read-only page,
  W X A D leaf without R, checked with a store).

### soc-r8v PnR (2026-12-05): S + Sv32, -4.042 ns -- three MMU paths
First PnR with the MMU (tree 0f7c772, `S_MODE_EN = SV32_EN = 1` for the
ship only). Worst setup **-4.042 ns**. Three groups in the 25 worst, every
one through `g_mmu.u_mmu`, each a combinational value the MMU read in a mode
where it is only dynamically irrelevant:
- A, -4.04: `de_q.alu_op -> ALU EA (live load launch) -> ex_dreq.addr mux ->
  DTLB tag compare -> walker start -> w_state_q`. Under translation execute
  drives only its captured launch, but the live address is still on the mux
  feeding the MMU, and timing sees the static path.
- B, -3.58: `regfile -> branch compare -> mispredict -> decode flush -> fetch
  address -> I-cache ready -> MMU I handshake -> ic_out_q`, in pass-through
  mode too.
- C, -3.36: the same mispredict cone on the fetch address SELECT, then the
  MMU's pass/translate address mux, into the I-cache slot lookup / skid.

### D70: three structural fixes for the MMU paths
- `execute_stage.mem_cap_o`: the captured D-mem launch alone, from flops.
  The MMU reads it (`c_dcap_i`) for every translated-mode decision -- DTLB
  lookup, walk start, output-buffer capture; `c_dreq_i` is used only for the
  pass-through. A sim assert checks the two are equal under translation.
- The I-fault injection waits on fetch's own `inflight_q` (a flop, new
  `inflight_o`) being 1 -- only the stage's request outstanding -- instead
  of an MMU counter of I-mem handshakes. The counter is kept under
  `ifdef VERILATOR` and asserted equivalent every cycle a fault waits; the
  SoC's variable-latency I-cache exercises it.
- With `SV32_EN` the core forces fetch's `EXEC_REDIR_INCYCLE = 0`, and with
  that setting fetch selects its address on `pred_sel_i` -- decode's
  prediction WITHOUT its stall / flush gating (new `pred_target_sel_o`); the
  gating moves to the issue enable. A redirect held by a decode stall issues
  nothing, which is free: those words are past a predicted-taken branch.
  Cost: one cycle per mispredict under SV32 -- quicksort 48510 -> 49804
  (+2.7%). S off and S on without SV32 are cycle-identical.
Verified: BSRAM regress 22/22 in all three configs; BSRAM compliance 73+4 /
78+5; co-sims sv32 / smode / quicksort / coremark PASS; SoC (S + SV32)
regress 29 / 1 skipped both phases, compliance 81+2.

### soc-r9v PnR (2026-12-05): S + Sv32 after D70, -0.882 ns
Same configuration with D70 (`impl/remote_pnr_soc.sh` gained `PKG_SET`,
which overrides `rv32_pkg` localparams in the staged copy only, so a knob
build no longer edits the working tree). Worst setup **-0.882 ns** (from
-4.042). The MMU is no longer a startpoint or endpoint; it appears only as
the pass-through muxes on three groups:
- `fetch head_q -> decode cone -> pred_dir_target -> fetch address -> MMU I
  pass mux -> I-cache ready -> fetch inflight_d -> pc_q` (-0.882), and the
  same address into `u_cache skid_q` (-0.827): the MCU's frozen limiter with
  the MMU's I mux added.
- `PLIC prio -> wfi_halt -> priv -> scause -> trap tvec -> pc_q` (-0.819):
  soc-r7s's limiter (+0.357 there), worse by placement.
- `ALU EA -> u_dport -> MMU D pass mux -> peri xbar -> UART` (-0.642).
Not closed. Next levers, in order of expected yield: take the MMU's I
pass-through mux out of the fetch -> I-cache handshake (the ready back to
fetch is the endpoint that binds); register the PLIC lines (the lever noted
at soc-r6s/r7s).

### riscv-tests `v` environment (2026-12-05): 60 pass / 1 xfail on the SoC
rv32ui / um / ua / uc as U-mode programs under Sv32, with upstream's vm.c
mapping pages on demand and emulating A/D in software (our core is Svade).
SoC only: vm.c copies code pages through the data side and needs ~512 KiB,
neither possible on the Harvard BSRAM build. Upstream env/v is compiled
verbatim (manifest extended to 177 files, `verify-upstream` passes); our
pieces are `env/v/prelude.h` (DRAM_BASE 0), `env/v/link_soc.ld` (tohost at
0x2000) and `test_v.mk`. Run: `make -C sim/sw/compliance v` then
`make -C sim/soc compliance-v VPARAMS="-GS_MODE_EN=1 -GSV32_EN=1"`.
Result on S + SV32: **rv32ui 38+1, rv32um 8, rv32ua 10, rv32uc 1, 0 fail**;
the xfail is `ma_data` (misaligned traps, the documented property). The
trace of `rv32ui-ld_st` shows the A and D software paths taken (fetch fault
twice, store fault three times on one page).

### T6 in sim (2026-12-05): Linux with Sv32 boots to the BusyBox shell
SoC sim, S + SV32 core (the D70 tree, 9c95aa5), the board's boot path: the
M9 loader copies the T2 chain from the SD card model (1 731 301 bytes:
Linux 6.18 Image + initramfs + DTB + OpenSBI 1.8 fw_dynamic), OpenSBI
enters the kernel in S-mode with paging. Milestones: loader `K` 89.7 M
cycles, OpenSBI banner 126.8 M, kernel 145.3 M, `Enter 'help'` at
**212 390 519 cycles (4.25 s at 50 MHz)**. The kernel reports `ASID
allocator disabled (0 bits)` (D63), base ISA acim, the PLIC with 2
contexts, ttyS0 on the 16550; `/bin/sh` runs as init in U-mode. Console
kept in `impl/runs/t6-sim/` (gitignored). The T6 sim gate is met; the board
run needs 50 MHz closed with SV32 first (soc-r9v..r11v, below/above).

### D71 / D72 and soc-r10v, soc-r11v (2026-12-05)
- **D71** `axi4_lite_plic_sifive`: meip/seip registered. The arbitration
  (priority compare over every source) reached mip, the interrupt pick and
  the trap target into `pc_q` in one cycle -- soc-r7s's limiter and
  soc-r9v's second group. One cycle of interrupt latency; after a claim
  the line drops a cycle late (the ordinary "claim returns 0" case).
- **D72** `execute_stage`: the peri request is driven only by the captured
  launch and is zero otherwise. It used to be the second arm of the D-mem
  if-chain, behind the live load launch, so every peri field depended on
  `dmem_load_drive` -- the live EA's peri bit -- and the bridge passes
  awaddr straight into the slaves' write decode. The two launches are
  exclusive by state (EX_IDLE vs EX_MEM_LAUNCH). An idle peri bus is now
  all-zero instead of showing the last registered address.
Runs, S + SV32, one change each:
- soc-r10v (D71): **-2.162 ns**. PLIC -> pc_q gone; the new worst is
  `ALU EA -> MMU D pass mux -> bridge awaddr -> PLIC insvc` (D72's target).
- soc-r11v (D71 + D72): **-2.386 ns**. Every one of the 25 worst paths is
  now the fetch group: `head_q -> decode -> pred_dir_target -> fetch
  address -> I-cache ready (addr bit 23, cached vs uncached) -> MMU I pass
  mux -> fetch launch -> pc_q / req_pc_q`. The same path measured -0.882 /
  -1.37 / -2.39 in r9v / r10v / r11v without being touched: placement
  noise on this design is well above the 0.7 ns quoted for the MCU, so the
  path has to go, not shrink. Fix in progress: the cache exports flop-only
  cached / uncached readies and fetch picks one with the address bit as
  its last 2:1 (and on the sequential, flop-derived address for pc_q).
Verified (D71 + D72): BSRAM regress 22/22 in all three configs (quicksort
48510 / 48510 / 49804); SoC S + SV32 regress 29 / 1 skipped both phases,
compliance 81+2; SoC S-off regress 29 / 1 skipped both phases.

### D73 and soc-r12v, soc-r13v (2026-12-05): 50 MHz closed with S + SV32
- **D73** fetch launch off flop-only cache readies. The cache
  (`yarv32-native-caches` 108a705) exports `icache_wready_c_o` /
  `icache_wready_nc_o`, both from flops (the bypass folded into `_c`); the
  MMU passes them through split (`c_irdy_c_o` / `c_irdy_nc_o`). Fetch
  computes `launch = issue_nc ? launch_nc : launch_c`, so the fetch
  address's bit 23 (`rv32_pkg::IFETCH_NC_BIT`, must equal
  `yarv32_cache_pkg::SYS_MEM_BIT`) is the last 2:1 instead of feeding the
  ready itself, and `pc_q` advances on `launch_seq`, which selects on the
  sequential (flop-derived) address. The cache's own `cache_accept[0]`
  uses the same split form. VERILATOR asserts: the split readies agree
  with the combined one, `launch` equals `bus_issue && ready`, and
  `launch_seq == launch` whenever no redirect is in the cycle. The BSRAM
  tops tie both readies to `imem_rsp.ready`.
Runs, S + SV32:
- soc-r12v (D73 in fetch/MMU, cache accept still on the combined ready):
  **-0.487 ns**, one endpoint: `head_q -> decode -> pred_dir_target ->
  cache accept -> slot_lookup_q`. The fetch -> pc_q group is gone.
- soc-r13v (+ split `cache_accept[0]`): **+0.079 ns worst setup, hold
  +0.316 ns, no violated endpoint. 50 MHz closed with S + SV32.** The
  worst paths start at `head_q[0]` / `head_q[2]` and run through the
  decoder, the MCU build's limiter; the worst still ends at
  `slot_lookup_q`. +0.079 is inside the placement noise, so this is a pass,
  not a margin.

### T6 on the board (2026-12-05): PASS -- Linux with Sv32 to the BusyBox shell
soc-r13v bitstream (S + SV32, +0.079 ns) loaded into SRAM with
`programmer_cli --run 2`; the T6 chain (the same 1 731 301-byte, 5-frame
image the sim boots from its SD model, md5 e676ace1) sent over the 115200
UART with `yboot.py --no-wait` (kit in `~/yarv-boot/t6/` on the host). All
five frames CRC good, loader jumped after 150 s of transfer; OpenSBI v1.8
(`Base ISA rv32imac`), Linux 6.18.64, `ASID allocator disabled (0 bits)`,
`Memory: 5320K/7168K available`, `Run /bin/sh as init process` at 0.95 s
kernel time, `/ #`. The same sequence as the sim. Console in
`impl/runs/t6-board/` (gitignored). **The T6 gate is met in sim and on
silicon.**
Two lessons from the three runs that failed before it, both in the host
flow, not the design:
- Program the FPGA *before* opening the UART. With the FT2232's UART
  channel held open by yboot, `programmer_cli` programs the device but
  never exits, and killing it drops the UART under yboot. Programmed alone
  it exits in ~8 s. (T4 got away with the other order: its 24 s transfer
  ended before the programmer was ever killed.)
- `yboot.py --no-wait` now flushes the input buffer before frame 0. Without
  that, bytes the board printed before the port was opened (here an older
  firmware's output) were read as frame 0's ack, and yboot left the
  sequence after frame 0 although the loader had answered `K`.

### T6: 5/5 board boots; T7 review drafted (2026-12-05)
- Boots 2-5 ran back to back from `~/yarv-boot/t6/boot5.sh` on the host
  (program SRAM with an absolute `--fsFile` path -- a relative one fails
  with `Not found any data File` -- then `yboot.py --no-wait`, wait for
  `/ #`). All PASS: program-to-prompt 162 / 161 / 161 / 162 s, loader jump
  at 150 s every time, kernel `Run /bin/sh` at 0.945413 s in all five boots
  (the boot is deterministic to the printk microsecond). With the T6 boot
  that makes **5/5**, all over the UART; the SD path has not carried the
  MMU chain on silicon. Logs in `impl/runs/t6-board/` (gitignored).
- **T7 review** written as `docs/linux_assessment.md` §6.6: resources,
  boot time, reliability and correctness GO; timing (+0.079 ns, one run)
  and the limiter location (worst path ends at the cache `slot_lookup_q`)
  CONDITIONAL. **Verdict CONDITIONAL**; the MMU build does not become the
  default yet. Next actions listed there: the D4 confirmation PnR run, one
  SD boot, timing margin starting with the `FE_HEAD_REG = 1` A/B.
- Co-sims on the D73 tree, all PASS: quicksort 33589, ecall 17, smode 94,
  sv32 6933, amo_stress 62581, coremark 331282 retires.
- BusyBox `df` (with `-h`) enabled in the MMU rootfs
  (`~/yarv-linux/br-config/busybox-yarv-mmu.config`, outside this repo;
  image `~/yarv-linux/mmu/images/rootfs-df.cpio`, chain `t6-df.yl` on the
  host). Sim: `mount -t proc proc /proc; df -h` answers at 222.2 M cycles.
  The only filesystem is the initramfs (ramfs, size 0), which `df` lists
  only with `-a`.
- `misa` fixed on `main-fixes` (`d310749`): 0x4000_2104 set N (bit 13)
  instead of M (bit 12); now 0x4000_1104, spelled out by letter. regress
  21/21, compliance 63 + 4 xfail, quicksort cosim PASS. Pushed.
- **soc-r14v (D4 confirmation run)**: `680830d` with `PKG_SET="S_MODE_EN=1
  SV32_EN=1"`, i.e. soc-r13v's RTL and cache pin from a commit instead of a
  dirty tree. `linux_soc.timing_paths` byte-identical to soc-r13v (+0.079 /
  +0.316 ns), `-init_all` present. The ssh master dropped during the report
  copy (connection reset); PnR had finished on the host and the reports were
  copied by hand.
- **soc-r15v (`FE_HEAD_REG = 1` A/B, D48's first PnR)**: S + SV32, same
  tree as soc-r14v plus the knob. Sim first: BSRAM regress 22/22 (S off and
  S + SV32, quicksort 48510 / 49804, unchanged) and SoC regress 29 / 1
  skipped both phases, with the copy-equivalence `$fatal` live. PnR: worst
  setup **+0.011 ns** (r14v +0.079), hold +0.232. Inside the noise, i.e.
  **no gain**: the worst paths now start at the replicated `head_p_q` copy
  and still end at `u_cache/slot_lookup_q` (then `miss_seen_q`). The
  `head_q` fanout was not what binds; the predicted target reaching the
  cache's slot lookup in the same cycle is. `FE_HEAD_REG` stays 0. Next
  lever (§6.5 fallback): take the decode-predicted address off the I-cache
  request in its own cycle under SV32, or make the cache's slot lookup
  independent of the request address.

### D74: `SV32_PRED_INCYCLE` knob, and soc-r16v (2026-12-05)
- `fetch_stage` parameter `PRED_REDIR_INCYCLE`: at 0 a predicted redirect
  only loads `pc_q` and the first read at the target goes out next cycle;
  `issue_addr` is then `pc_q`, a flop, on every cycle, and `pred_hold`
  (on the ungated `pred_sel_i`) covers the redirect cycle. The CPU top sets
  it from the new `rv32_pkg::SV32_PRED_INCYCLE` under `SV32_EN`, and to 1
  without the MMU.
- **soc-r16v** (S + SV32, knob 0): worst setup **+0.643 ns** (r13v +0.079),
  hold +0.313. The target adder is gone from the paths; the new worst is
  `head_q -> decoder -> pred_target_sel -> MMU i_take -> u_cache
  cache_accept -> skid_q[0][0].addr` CE, i.e. the request VALID.
- Cost in sim (S + SV32): CoreMark (BSRAM, 10 iterations) 418 234 ->
  448 942 cyc/iter (**+7.3%**), quicksort 49 804 -> 53 115 (+6.6%). Without
  SV32 unchanged (48 510). All green with the knob at 0: BSRAM regress 22/22
  in three configs, SoC regress 29 / 1 both phases, SoC compliance 81 + 2,
  co-sims sv32 / smode / coremark PASS.
- **Decision (owner): the shipping value stays 1** (soc-r13v behaviour, 0
  cycles), because 0 costs 7% of CoreMark and still misses the +0.7 ns GO
  line. With the knob at 1 the cycle counts are r13v's (CoreMark 418 234,
  quicksort 49 804), BSRAM regress 22/22 (S off, S + SV32), SoC regress
  29 / 1 both phases. Next: register the I request at the cache input (the
  cache's own `cache_accept` / slot bookkeeping is the common end of the
  r13v and r16v paths).

### Cache input register (option A), soc-r17v (2026-12-06)
- Cache submodule `ba47452` (`m6-burst`): the request is registered at the
  cache input (`in_q` / `in_v_q` / `in_byp_q`, loaded every cycle, valid on
  `cache_accept[0]`), so `cache_accept` and the slot bookkeeping no longer
  sit at the end of the fetch -> cache handshake. Uncached requests
  (`in_nc`) are held off the fast readies; `fi_drained` waits for `in_v_q`.
- Sim (SoC, both SDRAM phases): regress 29 / 1 skipped with S + SV32 and
  with S off, compliance 81 + 2, riscv-tests `v` env 60 + 1 xfail. CoreMark
  on the SoC identical on both pins (611 504 cyc/iter, crc 0xfcaf). Only
  uncached fetch is slower: SD loader +9%, UART loader +0.14%,
  `soc_torture` +2.1%.
- **soc-r17v** (S + SV32, `SV32_PRED_INCYCLE = 1`, cache `ba47452`): worst
  setup **+0.280 ns** (r13v / r14v +0.079), hold +0.316, BSRAM unchanged.
  **The cache is gone from the 25 worst paths.** All start at fetch
  `head_q[1]` / `head_q[2]` and end at decode `de_q.exception_tval[*]` /
  `de_q.exception` / `de_q.illegal` or at fetch `req_pc_q[*]`, i.e. the
  buffer head through the decoder cone, the same limiter as the frozen
  BSRAM build.
- Board: the first boot (r17a) **failed** with no ack for frame 0 and binary
  garbage on the UART. Not the design: a control run of soc-r13v with the
  same script passed, and a probe on r17v answered `K` to continuation
  frames of 16 B to 256 KiB and `E` to a bad CRC. Cause: `yboot.py
  --no-wait` starts sending right after SRAM programming, while the
  bootrom is still probing for an SD card (no card: up to ~1.5 s). The
  slower uncached fetch stretches that probe, the head of frame 0 was lost,
  the loader parsed a wrong header and wrote the payload to a wrong
  address (the garbage was kernel bytes landing on the UART). The board
  script now waits 3 s after programming before starting yboot; with it
  r17v boots to `/ #` three times in a row (r17b-d, 164 s each from
  programming to prompt).
  **Rule: `--no-wait` is only safe once the loader is at its `Y` prompt.**
- **SD boot on the board (soc-r17v)**: `t6.yl` written raw at sector 2048
  of a 4 GiB card on the Gowin host (`wipefs` + 2 MiB zeroed first, then
  `dd seek=2048`, read back with `cmp` after dropping caches). With the card
  in the Tang Nano and no host input, the loader acknowledged all five
  frames from the card (`KKKKK`) and the shell answered 3.5 s after the
  UART was opened (~13 s from the start of SRAM programming, ~9 s of which
  is the programmer); `uname -a` = `Linux (none) 6.18.64 ... riscv32`.
  T7 action 2 done. Log `impl/runs/t6-board/r17v/bootsd.log`.
