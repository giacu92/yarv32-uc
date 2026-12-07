# Linux on yarv32-uc — assessment, plan and go/no-go

First written 2026-11-21 against `main` `b96a49b` as a read-only
assessment; condensed 2026-12-07 now that the plan has been executed.
Estimates that measurements have replaced are gone; the measurement is
quoted instead. Running state, decisions D1..D83 and lessons:
`docs/linux_progress.md`. Section numbers §4.1, §6.3, §6.5 and §6.6 are
cited from code and other docs and are kept.

---

## 0. Summary

1. The starting core was RV32IMC + Zicsr + custom Zilx, M-mode only, with
   no A extension (while `misa` advertised it), counters reading 0, no
   illegal-CSR trap, `fence.i` a nop, a fixed 1-cycle Harvard BSRAM memory
   and non-standard CLINT/PLIC/UART (§1).
2. Chosen structure: **option (c)** — `main` stays the frozen MCU, the Linux
   SoC lives on its own branch and board top; **Route A (nommu) as a gate,
   then Route B (Sv32 + OpenSBI)** (§5).
3. Both routes are done and board-verified: nommu Linux 6.18 (soc-r3,
   2026-11-27) and OpenSBI 1.8 + Linux 6.18 Sv32 (soc-r13v 5/5, soc-r17v
   3/3 + SD boot).
4. T7 verdict on the MMU build: **GO on every row** with soc-r19v (+1.495 ns),
   and soc-r19v / r20v / r23v / r34v (16 KiB caches, 2-cycle I+D hits, +2.269 ns) boot on the board (§6.6).

---

## 1. Starting point (2026-11-21, `main` `b96a49b`)

| Gap | Resolution |
|---|---|
| No A extension; `misa` = 0x4000_2105 claimed A | `misa` fixed on `main-fixes` (M1a; M bit corrected again in `d310749`, 0x4000_1104); A implemented on the branch (M2) |
| `cycle`/`time`/`instret` read 0, no `mcycleh`/`minstreth` | M1b, `time` from the CLINT `mtime` |
| Unimplemented CSRs read 0 without trapping (so OpenSBI could not emulate `rdtime`) | M1c illegal-CSR trap |
| M-mode only | minimal U (D24), then S behind `S_MODE_EN` (T3) |
| `fence.i` nop, Harvard, no D→I path | unified SDRAM + caches, real `fence.i` (M5-M7) |
| Fetch assumed a fixed 1-cycle I-mem | depth-2 in-flight PC FIFO (M3) |
| Custom CLINT/PLIC/UART register maps | SiFive CLINT, `sifive,plic-1.0.0`, 16550 (M8) |
| Misaligned loads/stores trap | kept: the kernel (nommu) and OpenSBI (MMU) emulate them; the nommu boot took exactly one such trap (the kernel's own probe) |

---

## 4. Resources and precedents

### 4.1 Device and measured resources

GW2AR-18C: 20 736 LUT4, flip-flop limit 15 750 (GowinSynthesis's own error
message; the PnR report gives 15 915 registers), 46 BSRAM blocks (828 Kb),
48 MULT18X18, 8 MiB SDRAM on a separate die.

| Build | Logic | FF | BSRAM | Source |
|---|---|---|---|---|
| MCU `main` `b96a49b` (FFT + I2S) | 14 179 yosys cells | 3 825 | 23 | yosys estimate, never PnR'd |
| Cache subproject `fpga_top`, as found | ~34 800 yosys cells | 1 739 | 36 | yosys; root cause 256-bit data macros + dynamically indexed arrays |
| Cache after M4b | 2 115 cells (`-nowidelut`, SoC wrapper) | 777 | 12 | yosys |
| SoC nommu, soc-r1 | 11 754 (57%) | 4 177 | 15 | GowinSynthesis |
| SoC S + SV32, soc-r13v | 12 898 (62%) | 4 883 | 15 | GowinSynthesis |
| SoC S + SV32, soc-r34v (16 KiB 2-way caches, D78-D80) | 14 502 (70%) | — | 23 | GowinSynthesis |

yosys `-nowidelut` on the whole SoC top (10 766) was the close estimate of
soc-r1; the default mapping (18 390) was not. FFT, I2S and I2C were
dropped on the Linux branch (they stay on `main`).

### 4.5 Precedents: KianV and Beresheet

- **KianV** (ISC): its multicycle **nommu** SoC lists the Tang Nano 20K; its
  Sv32 SoC does not. No resource or Fmax figures published. Design
  reference only, no reuse.
- **Beresheet** (`6f940cd`, MIT for its own code): boots Linux 6.9 Sv32
  through OpenSBI `fw_dynamic` on a Tang Nano 20K at 24 MHz, on a simpler
  core (no C, BTB only, 2-cycle cache hit, DTLB on a combinational ALU
  output). What this plan took from it:
  1. Global `sfence.vma`, Svade A/D, no PMP and an SBI timer through
     `mip.STIP` are enough for mainline Linux + OpenSBI.
  2. TLB size is a timing parameter (~3.5 ns per DTLB doubling there):
     sizes set by PnR, starting at ITLB 4 / DTLB 4 (D50).
  3. Translate only from flops (D51) — its combinational DTLB path is what
     holds it at 24 MHz.
  4. Its three walker bugs became `sv32_ops` cases: a walk tied to its VPN,
     a remembered fault never blocking a new walk, a faulted fetch never
     starting a data walk.
  5. Memory layout (D54): kernel at the base, initramfs +4 MiB, DTB
     +7 MiB − 64 KiB, OpenSBI +7 MiB, DT memory 7 MiB.

---

## 5. Decision

| Option | Meaning |
|---|---|
| (a) Evolve `main` in place, Route A then B | sacrifices the frozen MCU (2.40 CM/MHz, 53 MHz, 1-cycle BSRAM, FFT) |
| (b) Route B directly | as (a), and loses the nommu integration gate |
| **(c) Separate Linux SoC, shared core with knobs** | two tops and two configurations to maintain |
| (d) Not worth it | — |

**Chosen: (c), Route A as a gate, then Route B** (approved 2026-11-21).
The MCU and the Linux SoC want opposite memory systems: every recent MCU
win (live load launch, in-cycle redirect, push-time PHT) is built on 1-cycle
BSRAM, while Linux needs a variable-latency cache over SDRAM. Route A is a
strict prefix of Route B and tests caches, SDRAM, `fence.i`, interrupts and
A with the MMU and OpenSBI out of the picture. RV32 nommu is in mainline
since 6.4 but was proposed for deprecation (removal targeted ~2027), so it
is a gate, pinned at 6.18 LTS, not the end state.

Measured cost of the SoC against the MCU, same 50 MHz clock: CoreMark
617 529 cyc/iter on the SoC against 413 411 on BSRAM (same image, before
bursts); 610 201 after bursts; 611 504 on the r13v/r17v cache pins;
534 363 with 2-cycle I+D cache hits (D79, the current build).

---

## 6. Plan

### Review decisions (2026-11-21/22)

- `misa`, counter and illegal-CSR fixes go to `main` via `main-fixes`; Linux
  work on `linux-soc`, then `linux-mmu` for Route B. Never commit to `main`.
- Linux-branch peripherals: UART, CLINT, PLIC, SPI, minimal GPIO; all
  standard-compatible (no new drivers). Zilx off on the branch.
- Success criterion: **boots to a shell, no minimum speed**; boot time
  reported at every booting milestone.
- Clean-miss target ≤ 20 core cycles; cache project a pinned submodule.
- Rules for every step: `regress` and `compliance` green (XFAIL list
  updated, an XPASS recorded), `format-check` clean on touched files, Spike
  co-sim for ISA changes, PnR checkpoint per core change (one run plus a
  confirmation re-run, D4).

### Milestones

M0 baseline · M1a-c `misa` / counters / illegal-CSR trap (`main-fixes`) ·
M2 A extension · M3 variable-latency tolerance · M4 cache reduction ·
M5 SoC top + sim · M6 SDRAM bursts · M7 `fence.i` · M8 standard
peripherals · M9/M9b loader, SD boot · M10 nommu gate · M11-M13 = T3, T5,
T4 + T6 (§6.5). **All done** except the MCU-side M0/M1 PnR runs and the M0
board CoreMark run, which are not recorded (`linux_progress.md` §7).

### 6.1 / 6.2 Cache budget and option (resolved)

Rule: `LUT_device × 0.75 − core − peripherals`; first fitting option of
C1 write-back, C2 write-through, C3 uncached D. Outcome (D14): none fit the
provisional yosys budget and C2/C3 were not smaller, so C1 was kept and
reduced; GowinSynthesis then measured 57% (soc-r1), 62% (soc-r13v) and
70% (soc-r34v, 16 KiB caches).

### 6.3 Go/no-go criteria

Fixed on 2026-11-22, **before any M0-M10 number existed**, so the review
cannot be fitted to the results.

| Criterion | GO | CONDITIONAL (go only with the stated mitigation planned) | NO-GO |
|---|---|---|---|
| **Free LUT4** after M10 | ≥ 25% of device (M11–M12 estimated +3–4.5k cells) | 15–25%: GO only if a named area cut covers the shortfall (predictor depth, Zicsr subset, C2→C3, smaller TLBs) | < 15% |
| Free FF | ≥ 20% | 10–20% | < 10% |
| Free BSRAM | ≥ 2 blocks | 1 | 0 |
| **Timing**: median worst setup slack over ≥ 3 seeds at the chosen Linux-SoC clock | ≥ +0.7 ns (one noise width) at ≥ 40 MHz | closes at 25–40 MHz, or at ≥ 40 MHz with < +0.7 ns | does not close at 25 MHz |
| Limiter location (endpoint list) | not in the cache tag-compare / hit path, where the TLB will sit | in the tag-compare path, with ≥ +2 ns there | in the tag-compare path, with < +2 ns |
| **Boot time**, nommu 6.18, power-on to shell, board | ≤ 5 min, loader included | 5–15 min | > 15 min |
| Boot reliability | 5/5 consecutive boots | 4/5 | ≤ 3/5 |
| Correctness | `regress`, `compliance` (updated XFAIL), torture test, cosims all green at the M10 commit | one documented, understood non-Linux-relevant failure | any unexplained failure |

Decision rule: **GO** if every row is GO. **NO-GO** if any row is NO-GO.
Otherwise **CONDITIONAL**, listing the mitigations. A row that could not be
measured is **UNMEASURED**; an UNMEASURED LUT, timing or boot row makes the
verdict at best CONDITIONAL. "≥ 3 seeds" reads as one run plus a
confirmation re-run of the same tree (D4: Gowin PnR here is deterministic
and has no seed option).

### 6.4 Route A (nommu) review, 2026-11-27

soc-r1/r2: LUT 43% free, FF 73% free, BSRAM 31 free — GO. Timing soc-r2
+0.015 ns (later soc-r4 +0.311 ns), CONDITIONAL. Limiter `head_q → decoder
→ forwarding compare`, not the cache — GO. Linux booted on the board
(soc-r3, UART load ~159 s); 5-boot reliability and board power-on-to-shell
time were not run on the nommu build. Correctness GO. **Verdict:
CONDITIONAL**, and Route B went ahead on that basis (T0).

### 6.5 Transition plan: nommu → Sv32 + OpenSBI

**Ground rules.**
1. Keep nommu as the board fallback until the MMU build boots 5/5 (met,
   soc-r13v). S-mode and Sv32 behind `S_MODE_EN` / `SV32_EN` in `rv32_pkg`,
   default 0, cycle-identical when off (D52).
2. Branch `linux-mmu` from `linux-soc`; fixes cherry-picked across.
3. Translate only from registered addresses; M-mode keeps the fast paths
   (D51, D64-D66).
4. Size TLBs by PnR, not hit rate (D50).

| Step | Content | Result |
|---|---|---|
| T0 | Register the trap-entry target | done as a concatenation (D55), soc-r5a |
| T1 | MMU kernel + OpenSBI on Spike / QEMU, no RTL | done: 12.62 M instructions to the prompt (OpenSBI 3.89 M, kernel 8.66 M), MemTotal 5852 kB; found the `satp.ASID` requirement (D63) |
| T2 | Chainable `YM` boot frames, `fw_dynamic` hand-off | done (`fe7ceda`); nommu `YL` frame unchanged |
| T3 = M11 | U/S, `sret`, delegation, S CSRs, TSR/TVM/TW, MPRV/SUM/MXR behind `S_MODE_EN` | done: `smode_ops`, rv32si, S co-sim 94 retires |
| T4 | OpenSBI + S test payload, no MMU | done: sim and board (soc-r7s) |
| T5 = M12 | Sv32 behind `SV32_EN`: `mmu.sv` at the CPU ports, ITLB/DTLB 4, two-level walker through the D port, Svade, no ASID | done: `sv32_ops` 13/13 mutants, sv32 co-sim 6933 retires, `v` env 60 + 1 |
| T6 = M13 | OpenSBI → Linux in S → BusyBox | done: sim and board (soc-r13v 5/5, soc-r17v 3/3 + SD); the `rdtime`/`fork` userspace program is still open |
| T7 | Route B review; MMU build becomes the default if GO | §6.6: GO since soc-r19v; default since D82 |

**Fallbacks if a step misses the §6.3 thresholds, in order:** (1) spend
cycles (a captured launch, a stall cycle on the fetch → cache accept);
(2) shrink the TLBs (DTLB 2, as Beresheet); (3) give up predictor depth
(PHT 512 → 128); (4) lower the clock (25-40 MHz is CONDITIONAL, not NO-GO).

### 6.6 T7 review of the MMU build (updated 2026-12-07)

Build reviewed: `top_soc` with `S_MODE_EN = SV32_EN = 1`, ITLB/DTLB 4.
soc-r13v (tree `333207a`) for resources and the 5/5 run; **soc-r17v**
(cache input register, cache pin `ba47452`) for the current timing and
limiter.

| Criterion | Evidence | Verdict |
|---|---|---|
| Free LUT4 | soc-r13v: 12 898 / 20 736 used (62%), **38% free**; soc-r34v: 14 502 (70%), 30% free | **GO** |
| Free FF | 4 883 / 15 915 used (31%), 69% free | **GO** |
| Free BSRAM | 15 / 46 used (12 SP, 1 SDPB, 2 pROM), 31 free; DSP 1 MULT36X36; unchanged in soc-r17v. 23 / 46 since soc-r20v (16 KiB caches, D78), 23 free | **GO** |
| Timing | **soc-r19v (D75 + D77): +1.495 ns worst setup, +0.211 ns hold, 50 MHz, 0 violated endpoints**, one run (deterministic under D4). Before: soc-r17v +0.280 ns. soc-r13v +0.079 ns was confirmed byte for byte by the re-run soc-r14v (D4). Between netlists the placement noise is ~1.5 ns (an untouched path measured -0.882 / -1.37 / -2.39 ns in soc-r9v / r10v / r11v) | **GO** (≥ +0.7 ns since soc-r19v; CONDITIONAL before) |
| Limiter location | soc-r17v: no path of the 25 worst touches the cache or a TLB; all start at fetch `head_q[1]` / `head_q[2]` and end at decode `de_q.exception_tval` / `exception` / `illegal` or at fetch `req_pc_q` — the BSRAM build's own limiter. (In soc-r13v the worst path ended at the cache's `slot_lookup_q`, which was judged CONDITIONAL; registering the request at the cache input removed it) | **GO** |
| Boot time | Board UART: 150 s of transfer for the 1 731 301-byte chain, program-to-prompt 161-162 s (soc-r13v), 164 s (soc-r17v). **Board SD (soc-r17v): shell ~13 s after SRAM programming started, 3.5 s after the UART was opened.** Sim SD path: prompt at 212.4 M cycles = 4.25 s | **GO** |
| Boot reliability | soc-r13v **5/5** over the UART (kernel `Run /bin/sh` at 0.945413 s in all five); soc-r17v 3/3 over the UART plus one SD boot. Failed attempts before these were host-flow faults (programmer/UART order, stale input, `--no-wait` before the loader's `Y`), not the design | **GO** |
| Correctness | BSRAM regress 22/22 in three configs; SoC regress 29 + 1 skip both SDRAM phases (incl. `soc_torture`); SoC compliance S + SV32 81 + 2 xfail; `v` env 60 + 1 xfail; co-sims quicksort 33589, ecall 17, smode 94, sv32 6933, amo_stress 62581, coremark 331282 retires; `sv32_ops` 13/13 mutants | **GO** |

**Cost of Sv32.** One cycle per mispredict under SV32 (D70: quicksort
48510 → 49804, +2.7%) and one per translated D access (D65). M-mode code
and builds with `SV32_EN = 0` keep the fast paths. Cache input register:
0 cycles on cached code, CoreMark on the SoC 611 504 cyc/iter on both
pins.

**Verdict: GO on every row since soc-r19v (2026-12-07); r19v, r20v, r23v and r34v (16 KiB caches + 2-cycle I+D hits + registered fetch outputs, +2.269 ns, BSRAM 23/46; 5/5 boots) boot Linux from SD on the board.** It was CONDITIONAL on timing alone until then.

Actions:
1. ~~D4 confirmation re-run~~ — done (soc-r14v, byte-identical).
2. ~~One SD boot~~ — done 2026-12-06 on soc-r17v (`KKKKK` from the card).
3. **Timing margin to ≥ +0.7 ns at 50 MHz**, one variable per run. Tried:
   `FE_HEAD_REG = 1` (soc-r15v, +0.011, no gain); no in-cycle predicted
   launch under SV32 (soc-r16v, +0.643 but +7.3% CoreMark cycles, not
   shipped, D74); request registered at the cache input (soc-r17v,
   +0.280, shipped); in-flight PC slots loaded without the launch (D75,
   soc-r18v +0.649); MMU I-stage on the split ready (D77, soc-r19v
   **+1.495**). Done.
4. Optional, each its own A/B and only after item 3: VIPT lookup inside the
   cache (live load launch under translation), Sstc, larger TLBs.

**Default.** Done (D82): the SoC reads `rv32_pkg::SOC_S_MODE_EN` /
`SOC_SV32_EN` = 1; the MCU and module defaults keep `S_MODE_EN = SV32_EN =
0`. nommu stays buildable while 6.18 LTS supports it:
`PKG_SET="SOC_S_MODE_EN=0 SOC_SV32_EN=0"` for PnR, `VPARAMS="-GS_MODE_EN=0
-GSV32_EN=0"` in `sim/soc`.

---

## 9. External sources

- RISC-V nommu deprecation proposal (2024):
  [LKML](https://lkml.iu.edu/hypermail/linux/kernel/2402.3/02880.html),
  [follow-up](https://lkml.iu.edu/2403.3/04869.html)
- RV32 nommu series (2023, mainline 6.4):
  [patchwork](https://patchwork.kernel.org/project/linux-riscv/cover/20230301002657.352637-1-Mr.Bossman075@gmail.com),
  [v1 incl. `rv32_nommu_virt_defconfig`](https://patchew.org/linux/20230119052642.1112171-1-Mr.Bossman075@gmail.com/)
- K210 nommu, ~6 MiB usable: [LKML](https://lkml.iu.edu/hypermail/linux/kernel/2403.0/04909.html)
- nommu 6.18 LTS on an RV32IMAC soft core at 50 MHz:
  [see_neorv32_run_linux](https://github.com/14sea/see_neorv32_run_linux)
- KianV: [repository](https://github.com/splinedrive/kianRiscV)
- Beresheet: [repository](https://github.com/VladislavPerepelichnyi/Beresheet_core),
  [virtual memory](https://github.com/VladislavPerepelichnyi/Beresheet_core/blob/main/doc/arch/core/06-virtual-memory.md)
- OpenSBI: [upstream](https://github.com/riscv-software-src/opensbi)
