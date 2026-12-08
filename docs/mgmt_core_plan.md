# yarv as a management core — gap plan

Status 2026-12-07. Target: yarv (MCU configuration, `top_module.sv`) as the
management / housekeeping core of a larger FPGA or ASIC design — board
management, power sequencing, telemetry, accelerator boot and supervision.
The Linux SoC configuration is not the target here; everything below is
expected to be parameter-gated so it can be left out of it.

## What is already there

- RV32IMAC + Zicsr + Zifencei, M + U (S + Sv32 optional): standard GCC/LLVM
  target, compact code.
- CLINT + PLIC with the SiFive layout (Zephyr / FreeRTOS / OpenSBI drivers
  work), native memory ports + AXI4-Lite peripheral port.
- 2.40 CoreMark/MHz, ~1.05 DMIPS/MHz (MCU run 8): same class as Ibex /
  CV32E40P.
- Verification: riscv-tests (rv32ui/um/ua/uc/mi[/si]), Spike lock-step cosim
  on six workloads, in-house self-checking oracles, Linux booting on silicon.

## Gaps, in priority order

`[x]` marks a sub-item that is already done in the RTL / flow today.

| # | Gap | Why it matters for a management core | Effort | Status |
|---|-----|--------------------------------------|--------|--------|
| 1 | PMP | U-mode without PMP isolates nothing: a U task can read/write all memory | 1-2 weeks | **done** (main; mcu-r11-pmp +0.928 ns at 50 MHz) |
| 2 | Debug (RISC-V Debug Spec 0.13/1.0 + JTAG DTM) | bring-up and field recovery need halt / step / register and memory access | 3-5 weeks | open |
| 3 | Deterministic interrupt latency | supervisory loops need bounded response | 1-2 weeks | partial: BP_EN knob and TCM build exist |
| 4 | Production-grade verification | formal ISA proof + random instruction streams + coverage | 3-4 weeks | partial: riscv-tests, Spike cosim, oracles |
| 5 | Robustness | watchdog, parity / ECC on state memories | 1-2 weeks | open |
| 6 | ASIC portability | regfile and memories are Gowin BSRAM inferences | 1-2 weeks + PD | partial: rPLL in tops only, reset synchronizer |

[x] Not a gap: misaligned and cross-word sub-word accesses trap. The privileged
spec allows the EEI to trap them; keep as is.

## 1. PMP

**Status: done.** In main since e70f984. MCU PnR mcu-r11-pmp: worst setup +0.928 ns, hold +0.210 at 50 MHz (main without PMP, mcu-r9-main: +0.770); logic 9 291 -> 10 603 LUT4+ALU (+1 312, +6 % of the device), registers 3 591 -> 3 744; PMP absent from the top-25 paths (fetch `head_q` cone again); zero cycle cost. Board: `pmp_isolation -DBOARD_UART` prints `PMP GOOD`; CoreMark 2000 iter 413 773 cyc/iter = 2.41 CM/MHz (crc 0x4983).
- [x] `PMP_N` (package, MCU 4) / `SOC_PMP_N` (0: the SoC netlist is unchanged)
  / `PMP_G` = 1 (8-byte granule, chosen so one I-side check covers an aligned
  64-bit fetch block; `PMP_G` = 0 is rejected at elaboration). NA4 is not
  selectable with G >= 1 and WARLs to NAPOT, as on Spike.
- [x] `pmp_check.sv`: OFF / TOR / NAPOT, lowest match wins, L enforces on M.
  CSRs 0x3A0-0x3EF decode; unimplemented ones read 0 and ignore writes. L
  locks cfg + pmpaddr, and pmpaddr[i-1] under a locked TOR entry.
- [x] I side on `req_pc_q` at the response; D side on the live EA in the
  capture cycle, verdict latched as `pmp_deny_q` beside `mem_addr_q` (MPRV/MPP
  privilege), so only a flop reaches bus-request / retire control. The first
  version checked `mem_addr_q` combinationally and failed MCU PnR
  (mcu-r10-pmp, -1.025 ns, `mem_addr_q` -> TOR compare -> bus/retire); zero
  cycles added by the fix. Denied live loads complete then trap with no writeback; captured
  launches (stores, AMO, SC, peri) trap before the bus is driven. A pmp CSR
  write refetches. `mret` to a non-M mode clears MPRV whenever PMP exists.
- [x] Sv32: PA checked in the MMU path (I, D), page-table walker reads
  checked as S reads (a denied PTE read is never issued, raises the access
  fault of the original access).
- [x] `rv32mi-pmpaddr` passes (XFAIL only on `PMP_N=0`); `pmp_isolation`
  oracle (28 checks) in `make regress`, Spike cosim `sim/cosim/pmp`, 11
  mutants all killed.
- [x] yosys estimate, MCU: +155 FF, BSRAM and DSP unchanged.
- [x] MCU PnR at 50 MHz with the latched D-side verdict: mcu-r11-pmp +0.928 ns.
- [ ] No dedicated oracle for a PMP-denied page-table walk (covered only by
  review; the `sv32` cosim runs with PMP open).


**Scope.** `PMP_N` entries (parameter, 0 = today's core, default 4 for the
management build, 0 for the SoC unless Linux wants it), `pmpcfg0..` /
`pmpaddr0..` CSRs, OFF / TOR / NA4 / NAPOT, R/W/X, L (lock, also enforces on
M), `mstatus.MPRV` / `MPP` for data accesses, priority = lowest-numbered
matching entry, no match = allow for M, deny for U/S when any entry is
implemented. Optional granularity knob `PMP_G` (e.g. G = 10 → 4 KiB minimum
region; low pmpaddr bits read as per spec).

**Where the check sits** (keeps the timing invariants in CLAUDE.md):
- **Instruction side:** check the fetch request PC (`req_pc_q` side, a flop)
  on the response path; the fault bit already rides in the instruction
  buffer entry (same path as the MMU instruction fault). Raises
  instruction-access-fault (cause 1) at decode/execute like today's faults.
- **Data side:** never gate the live load launch with a function of
  `alu_result`. D-mem loads still launch live (BSRAM reads have no side
  effects); the PMP check runs on the captured `mem_addr_q` and, on a
  violation, suppresses writeback and raises load-access-fault (5). Stores,
  AMOs and all peripheral accesses already go through the capture state, so
  the check gates the bus request there and raises store/AMO-access-fault
  (7) before anything is driven. With Sv32 on, check the physical address
  out of the DTLB (already registered).
- CSR writes to pmp* flush nothing on the MCU (no TLB); with Sv32 the spec
  requires an `sfence.vma` from software, nothing in hardware.

**Logic cost (estimate, to be confirmed with `impl/yosys_estimate.sh` for
FF counts and one PnR run for LUTs / timing):**

| Configuration | FF | LUT4 (est.) |
|---|---|---|
| CSRs, per entry | 32 (pmpaddr) + 8 (cfg) | ~10 (read mux, WARL) |
| NAPOT/NA4 match, per entry per port | — | ~45-60 (mask from trailing ones + masked equality) |
| TOR match, per entry per port | — | ~35-40 (one 32-bit compare on the carry chain; the lower bound is the previous entry's compare) |
| Priority + permission, per port | — | ~20-40 |
| **4 entries, NAPOT+TOR, I + D** | **~160** | **~800-1 000** |
| **4 entries, NAPOT only, G = 10, I + D** | **~130** | **~400-500** |
| 8 entries, full, I + D | ~320 | ~1 600-2 000 |
| 16 entries, full, I + D | ~640 | ~3 200-4 000 |

On the GW2AR-18C (20 736 LUT4) the recommended 4-entry configuration is
2-5 % of the device. Cheaper options if needed: NAPOT-only (no TOR
comparators), coarser granularity (fewer compared bits), D-side only with a
single fixed "U may execute here" window for I. Timing risk is low on the I
side (flop-sourced PC) and contained on the D side because the check is off
the launch path by construction.

**Verification.** Remove `pmpaddr` from `COMPLIANCE_XFAIL` (it must pass);
Spike cosim with `--pmpregions=N` on a new `pmp_isolation` oracle (U task
probes allowed / denied / locked regions, TOR and NAPOT, MPRV); a mutant per
mode (e.g. ignore L, swap priority) must fail it.

## 2. Debug

**Scope.** External debug per RISC-V Debug Spec: debug mode in the core
(`dcsr`, `dpc`, `dscratch0/1`, `ebreak` to debug per `dcsr.ebreakm/u`,
single step, halt request, resethaltreq), a Debug Module (abstract
"access register" command, program buffer of 2+ words, optional system bus
access), and a JTAG DTM. One trigger (`tselect`/`tdata1/2`, mcontrol
breakpoint on PC) is enough for a management core.

**Route.** Evaluate vendoring `pulp-platform/riscv-dbg` (SolderPad, used by
Ibex / CVA6) for DM + DTM and implementing only the core side here; it is
the shortest path to OpenOCD + GDB compatibility. Core side: a debug-mode
entry in `trap_unit.sv` (highest priority, not a trap — no mcause/mepc
update), `dret`, a debug ROM / program-buffer window in the I-side address
map, `dcsr.step` handling in execute, stop `mcycle` per `dcsr.stopcount`.

**Board.** The GW2AR's JTAG pins are the configuration port; check whether
Gowin exposes a user-JTAG primitive. If not, route a second TAP to 4 spare
header pins for the DTM.

**Verification.** OpenOCD + GDB on the board (halt, step, breakpoints,
memory read/write, load-and-run); riscv-tests `debug` suite via OpenOCD
against the Verilator model with a remote-bitbang JTAG (the standard
Ibex/Rocket setup).

## 3. Deterministic interrupt latency

- [x] Knobs exist: `BP_EN=0` disables prediction, and the MCU top already
  runs from BSRAM I/D TCM without caches. Open: choose the management
  build's defaults after measuring jitter.
- Make "a pending interrupt does not preempt a mem op" bounded: document and
  measure worst-case latency (longest non-interruptible op = 32-cycle DIV +
  peripheral access with AXI back-pressure); consider making DIV
  interruptible (abort and restart) if the bound matters.
- [x] Vectored `mtvec` mode is implemented. Open: it was never cosimmed; add the cosim
  (closes a deferred item).
- Optional: CLIC (Smclic) for per-interrupt priority and preemption; only if
  a user needs nested interrupts in hardware — PLIC + software nesting is
  usually enough for this class.
- Deliverable: `sim/sw/intr/latency` measuring entry latency in cycles,
  min/max over random phases, with BP on/off.

## 4. Verification to production grade

- **RVFI port** on the core (`ifdef RVFI`) and **riscv-formal** (yosys + SBY,
  both open source) for the instruction checks plus PC / register / memory
  consistency. The highest-value single item here: it proves ISA
  conformance per instruction, including corners compiled code never hits.
- **Random instruction streams** against Spike, reusing the existing cosim
  harness: riscv-dv's Python generator (pygen, no commercial simulator
  needed) or riscv-torture, with traps, interrupts, PMP and CSR churn.
- **Coverage:** Verilator `--coverage` line/toggle on regress + compliance +
  random; target the control FSMs and trap paths.
- [x] Existing gates: `make regress`, `make compliance` (riscv-tests),
  Spike cosim, SoC regress/compliance. Open: run them as CI.

## 5. Robustness

- **Watchdog peripheral** (AXI4-Lite, windowed, reset output + pre-timeout
  interrupt), ~100 LUT.
- **Parity** on the register file and BSRAM memories (one bit per byte,
  fault → NMI-like trap or reset); full ECC only if the target has it in the
  memory macros (cost and timing on the regfile read path are not free).
- Optional, only for safety targets: dual-core lockstep — not planned.

## 6. ASIC portability

- `REGFILE_IMPL` knob: BSRAM (today) / flops / latch array; a flop regfile
  also gets a runtime reset.
- Memory wrappers: all BSRAM inferences behind one wrapper module per
  shape, so an ASIC flow swaps in SRAM macros.
- [x] FPGA primitives (rPLL) live in the board tops only.
- [x] Reset synchronizer at the top (`top_module.sv` `rst_sync`, deassert
  synchronized to `clk_core`, held while the PLL is unlocked). Open:
  document the reset strategy for an ASIC (async assert).
- Re-time on the target library; the FPGA critical path (fetch head →
  decode cone) will likely not be the ASIC one.

## Order and exit criteria

1. **PMP** (4 entries) — `pmpaddr` compliance passes, `pmp_isolation` oracle
   + mutants, Spike cosim, MCU PnR meets 50 MHz.
2. **RVFI + riscv-formal** — all instruction checks pass on the MCU config.
3. **Debug** — GDB halt / step / breakpoint / load on the board.
4. **Latency + vectored cosim + watchdog.**
5. **Random-stream cosim + coverage report.**
6. **Parity, regfile/memory wrappers** — when an ASIC or safety target is
   real.
