# Linux bring-up — status, decisions, lessons

Companion to `docs/linux_assessment.md` (plan, go/no-go criteria, T7
review). This file holds the current state, how to reproduce it, the PnR
run table, every decision D1..D83 (source comments cite them by number),
the durable lessons and the open items. The chronological session log it
replaced is in git history (`git log -- docs/linux_progress.md`).

---

## 1. Current status (2026-12-07)

Two Linux builds, both board-verified, both on `main`. Since D82 the MMU
build is the SoC default; the nommu one is a knob away (`PKG_SET` for PnR,
`VPARAMS` in sim):

| | nommu (`linux-soc`) | MMU (`linux-mmu`) |
|---|---|---|
| Software | Linux 6.18.64 nommu, M-mode, BusyBox | OpenSBI 1.8.1 `fw_dynamic` → Linux 6.18.64 Sv32 in S → BusyBox in U |
| Core knobs | `SOC_S_MODE_EN = SOC_SV32_EN = 0` (`PKG_SET`; sim `VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0"`) | `SOC_S_MODE_EN = SOC_SV32_EN = 1` (**default**, D82), ITLB 4 / DTLB 4, `SV32_PRED_INCYCLE = 1`, `FE_HEAD_REG = 0` |
| Bitstream | soc-r3 (board boot, UART), soc-r4 (SD loader, +0.311 ns), **soc-r34v** (D75 + D77 + 16 KiB caches + 2-cycle I+D cache hits D79 + registered fetch outputs D80): +2.269 ns worst setup, +0.307 ns hold, 50 MHz, BSRAM 23/46; SD boot 5/5 on the board, Linux CoreMark 59.95 it/s; soc-r42v rebuilds it from the D82 default, same `.fs` |
| Board | Booted to a shell on soc-r3 over the UART loader (2026-11-27) | soc-r13v: 5/5 UART boots, 161-162 s program-to-prompt. **soc-r17v: 3/3 UART boots (164 s each) + SD boot** (`KKKKK`, shell 3.5 s after the UART was opened, ~13 s from the start of SRAM programming). soc-r34v: 5/5 SD boots, prompt 3.9 s |
| Sim | `make -C sim/soc linux`: `Run /bin/sh` 51 272 437 cyc, prompt 73 149 888; `linux-sd`: prompt 198.5 M cyc (3.97 s) | SD chain via `opensbi.py`: loader `K` 89.7 M, OpenSBI banner 126.8 M, kernel 145.3 M, `Enter 'help'` 212 390 519 cyc (4.25 s) |

Every T7 row reads GO (`linux_assessment.md` §6.6) since soc-r19v / r20v
booted on the board; the owner made the MMU build the SoC default (D82:
`SOC_S_MODE_EN` / `SOC_SV32_EN` = 1). The MCU and every module default keep
`S_MODE_EN = SV32_EN = 0`.

Resources (GowinSynthesis, soc-r34v, S + SV32): logic 14 502 / 20 736
(70%), BSRAM 23 / 46 (16 KiB 2-way caches since soc-r20v, D78), DSP 1.
Earlier, soc-r13v: logic 12 898 (62%), FF 4 883 / 15 915, BSRAM 15 / 46,
DSP 1 MULT36X36.

Verification on the shipping tree: BSRAM `make regress` 22/22 in three
configs (S off / S on / S + SV32; quicksort 48510 / 48510 / 49804); SoC
regress 29 pass + 1 skip (`ifault`, D17) in both SDRAM phases, with S off
and S + SV32; SoC compliance S + SV32 81 + 2 xfail (`rv32ui-ma_data`,
`rv32mi-pmpaddr`); riscv-tests `v` env 60 + 1 xfail (`ma_data`); Spike
co-sims PASS: quicksort 33589, ecall 17, smode 94, sv32 6933, amo_stress
62581, coremark 331282 retires; `sv32_ops` catches 13/13 RTL mutants.

Performance: bare-metal CoreMark on the SoC 534 363 cyc/iter with 2-cycle
I+D hits (D79; 611 504, crc 0xfcaf, on the r13v and r17v cache pins);
Linux CoreMark 63.94 it/s on soc-r34v with the HZ=100 kernel (D83; 59.95 at HZ=250). BSRAM build with S + SV32: CoreMark
(10 iterations) 418 234 cyc/iter, quicksort 49 804 cyc (48 510 without
SV32; the +2.7% is one cycle per mispredict, D70). Uncached fetch is
slower since the cache input register (SD loader +9%, UART loader +0.14%,
`soc_torture` +2.1%).

---

## 2. How to reproduce

**Simulation** (from the repo root; toolchain prefix as in CLAUDE.md):
```bash
make -C sim regress                      # BSRAM oracles; VPARAMS="-GS_MODE_EN=1 -GSV32_EN=1" for S + SV32
make -C sim regress-fuzz                 # variable-latency memories, seeds 1 2 3
make -C sim/soc regress                  # SoC (S + SV32 by default), board SDRAM phase then +SDRAM_CLK0
make -C sim/soc compliance               # rv32si / XFAIL follow the build's effective S / SV32
make -C sim/sw/compliance v RISCV_PREFIX=... && make -C sim/soc compliance-v
NOMMU='VPARAMS=-GS_MODE_EN=0 -GSV32_EN=0'
make -C sim/soc regress "$NOMMU"         # the nommu SoC (same for compliance)
make -C sim/soc linux "$NOMMU"           # nommu kernel to BOOT-OK (also linux-sd; LINUX_IMAGE, default ~/yarv-linux/soc/Image)
sim/soc/opensbi.py --kernel IMG --dtb DTB --fw FW_DYNAMIC [--initrd CPIO] [--expect REGEX]
                                         # T4/T6 chain from the SD model; SOC_BIN default = sim/soc/obj_soc (S + SV32)
```
Co-sims: `make -C sim/cosim/<quicksort|ecall|smode|sv32|amo_stress|coremark> cosim`.
Kernel, rootfs and OpenSBI builds live outside the repo in `~/yarv-linux/`
(nommu: `soc/Image`; MMU: `mmu/images/`, `build-mmu.sh`, `NOTES-mmu.md`;
Spike boot of the nommu kernel: `spike/`).

**PnR** (Gowin host 192.168.10.36, one fresh directory per run, reports
copied to `impl/runs/<tag>/`, gitignored):
```bash
impl/remote_pnr_soc.sh <ref|WORKTREE> soc-rNv     # MMU build (default)
PKG_SET="SOC_S_MODE_EN=0 SOC_SV32_EN=0" impl/remote_pnr_soc.sh <ref> soc-rN   # nommu
```
`PKG_SET` overrides `rv32_pkg` localparams in the staged copy only; the SoC
top reads the `SOC_*` knobs (`S_MODE_EN` / `SV32_EN` are the MCU's). Build
the boot ROM first (`make -C sim/sw/bootrom RISCV_PREFIX=...`). The script
ships `linux_soc.gprj` and only the files it names (D49), regenerates
`impl/soc_rtl/` from the cache pin of that ref, and refuses a seed when
`gw_sh` has none (D37). MCU runs use `impl/remote_pnr.sh`.

**Board** (kit in `~/yarv-boot/` on the Gowin host; T6 set in
`~/yarv-boot/t6/`, `boot5.sh`; board UART `/dev/ttyUSB1`):
1. Program SRAM first, alone: `programmer_cli --device GW2AR-18C --run 2
   --fsFile <ABSOLUTE path>.fs` (a relative path fails with `Not found any
   data File`; with the UART held open the programmer never exits).
2. Wait 3 s (the boot ROM probes for an SD card first).
3. `yboot.py --no-wait <chain>.yl` (flushes stale input, sends the frames,
   then stays on the line as a terminal). Or, without `--no-wait`, let it
   wait for the loader's `Y`.

SD boot instead: write the chain raw at sector 2048 (`wipefs` + zero the
first 2 MiB, `dd if=t6.yl of=/dev/sdX bs=512 seek=2048 conv=fsync`, read
back and `cmp` after dropping caches), insert the card, power up; the
loader falls back to the UART if the card is absent or a CRC fails.

---

## 3. PnR runs of the SoC top (50 MHz constraint, one run each)

| Tag | Config / change | Worst setup | Hold | Limiter / note |
|---|---|---|---|---|
| soc-r1 | First SoC top (nommu) | -0.246 (49.392 MHz) | clean | `head_q → decoder → forwarding compare → de_q.rs1_data`; logic 11 754 |
| soc-r2 | D38 forwarding compare on raw fields | +0.015 | — | same group; logic 11 541 |
| soc-r3 | + D43 negedge SDRAM capture | — | — | first board Linux (nommu, UART) |
| soc-r4 | SD loader, TF pins (`f7674ba`) | +0.311 | +0.212 | `csr regs → trap/vec_target → pc_q`; logic 11 710 |
| soc-r5 | — | — | — | never ran: `gw_sh` rejects `-init_primitives` |
| soc-r5a | D55 trap target as concatenation (`3f15747`) | +0.036 | +0.313 | decoder cone → regfile read address |
| soc-r6 | + D62 | +0.218 | +0.313 | `ex_state_q → bridge → PLIC` (MMIO) |
| soc-r6s | S on | -3.23 | — | PLIC → trap target → I-side address → cache slot lookup |
| soc-r7s | S on + `TRAP_REDIR_INCYCLE` (`4cddb6f`) | +0.357 | +0.313 | PLIC → CSR trap write; head_q group +0.539. T4 board PASS |
| soc-r8v | S + SV32, first MMU (`0f7c772`) | -4.042 | — | three MMU pass-through paths (A/B/C) |
| soc-r9v | + D70 | -0.882 | — | fetch → MMU I mux → I-cache ready; PLIC → pc_q |
| soc-r10v | + D71 | -2.162 | — | ALU EA → MMU D mux → bridge → PLIC |
| soc-r11v | + D72 | -2.386 | — | fetch → I-cache ready → pc_q (untouched path: -0.882 / -1.37 / -2.39 in r9v-r11v) |
| soc-r12v | + D73 in fetch/MMU | -0.487 | — | `pred_dir_target → cache accept → slot_lookup_q` |
| soc-r13v | + split `cache_accept[0]` (`333207a`) | **+0.079** | +0.316 | head_q → decoder → `slot_lookup_q`. T6 board 5/5 |
| soc-r14v | D4 confirmation of r13v (`680830d`) | +0.079 | +0.316 | `timing_paths` byte-identical to r13v |
| soc-r15v | `FE_HEAD_REG = 1` (D48) | +0.011 | +0.232 | no gain; still ends at `slot_lookup_q` |
| soc-r16v | `SV32_PRED_INCYCLE = 0` (D74) | +0.643 | +0.313 | +7.3% CoreMark cycles; not shipped |
| soc-r17v | cache input register (`ba47452`) | +0.280 | +0.316 | cache gone from the 25 worst; `head_q → decoder → de_q.exception_tval / illegal`, `req_pc_q`. Board 3/3 + SD |
| soc-r18v | + D75 (fetch in-flight PC slots) | +0.649 | +0.315 | `req_pc_q` CE group gone; new worst: target bit 23 → MMU → I-cache `ready` → `is_v_q` |
| soc-r19v | + D77 (MMU split ready) | +1.495 | +0.211 | `de_q.is_sc → PLIC insvc_q` +1.495/+1.557, then the decoder group at +1.77..+2.22; nothing from the target adder into the I side. Board: SD boot OK |
| **soc-r20v** | + caches 16 KiB 2-way (D78 default) | **+1.011** | +0.313 | `head_q[1] → decoder → de_q.exception_tval` (D76's target). Logic 13 004 / 20 736, BSRAM 23 / 46. Board: SD boot OK, kernel `Run /init` at 1.000 s (r19v 1.104 s). |
| soc-r21v | r20v + `CACHE_HIT_LAT2=3` (D79, I+D) | +0.040 | +0.231 | `head_q[1] → buf mux → u_cache/in_q.addr`. Logic 13 796. Board: boots; Linux CoreMark 59.92 it/s (+12.7 %) |
| soc-r22v | r20v + `CACHE_HIT_LAT2=2` (D only) | +0.600 | +0.211 | `head_q[1] → de_q.exception_tval`, `u_cache/in_q.addr`. Logic 13 466. Board CoreMark 56.67 (+6.6 %) |
| **soc-r23v** | r20v + `CACHE_HIT_LAT2=1` (I only) | **+0.823** | +0.313 | `head_q[2] → de_q.exception_tval`. Logic 13 638, BSRAM 23 / 46. Board: 5/5 SD boots, prompt 4.0 s, CoreMark 55.97-56.01 it/s (+5.4 %), all validated. Shipped as df69bea |
| soc-r24v | r21v + D76 | +0.119 | +0.307 | `head_q[0] → decode predict (pred_target_sel) → fe_req.addr → MMU → u_cache cache_accept → in_v_q`. D76 moves the limiter, does not lift it |
| soc-r30v | `FE_OUT_REG=1` (D80, `0067f56`) + `CACHE_HIT_LAT2=3` | +1.833 | +0.307 | `out0_q.fault → decode is_cf → pred target → MMU → cache in_q`. Logic 14 732 / 20 736, BSRAM 23 |
| soc-r31v | `0067f56`, `FE_OUT_REG=1`, HIT_LAT2 0 | +0.005 | +0.316 | `priv_q → MMU → bridge → PLIC insvc_q`; `priv_q → execute stall → pop → out1_q` +0.543 |
| soc-r32v | `0067f56`, `FE_OUT_REG=1`, HIT_LAT2 1 | +0.096 | +0.307 | `count_q → decoded_valid → … → de_q.exception_tval` |
| soc-r33v | `0067f56`, `FE_OUT_REG=1`, HIT_LAT2 2 | +0.060 | +0.307 | PLIC; `count_q → rready → cache → push pc0 → PHT → out0_q.pred_lo` +0.146 |
| **soc-r34v** | `c79082d` (valid/select flops, PHT push index off the handshake), `FE_OUT_REG=1` + HIT_LAT2 3 | **+2.269** | +0.307 | `priv_q → PLIC insvc_q`, D-cache → `mem_wdata_q`; no fetch/decode path in the top 10. Logic 14 502, BSRAM 23. Board: 5/5 SD boots, prompt 3.9 s, Linux CoreMark 59.93-59.99 it/s (+12.8 % over r20v), all validated. **Shipping** |
| soc-r35v | r34v + D76 cherry-pick (`6a0323a`, side branch) | +0.824 | +0.307 | CSR → redirect → `count_d` → `vld0_q`/`ge1_q` |
| soc-r36v | `c79082d`, `FE_OUT_REG=1`, HIT_LAT2 0 | +0.621 | +0.316 | CSR → redirect → `count_d` → `vld0_q` |
| soc-r37v | `c79082d`, `FE_OUT_REG=1`, HIT_LAT2 2 | +0.118 | +0.313 | bus busy → execute stall → pop → `count_d` → `vld1_q` |
| soc-r38v | `7671c4d` (flags off the `count_d` adder), `FE_OUT_REG=1` + HIT_LAT2 3 | +0.295 | +0.307 | `out0_q.pc → decode predict → pc_q / cache in_v_q`, `exception_tval`. Reverted (`c804ac2`) |
| soc-r39v | `7671c4d`, `FE_OUT_REG=1`, HIT_LAT2 2 | +0.491 | +0.313 | `satp_q → … → out1_q.ghr` |

MCU-side checkpoints queued on 2026-11-22 (`m0-main-b96a49b`,
`m1a/m1b/m1c`) are not recorded as run; see §6.

---

## 4. Milestones (outcome only)

| M / T | Outcome |
|---|---|
| M0 | Baseline on `main` `b96a49b`: regress 20/20, compliance 62/5; CoreMark GCC 14.3.0 2000 iter in sim 412 244 cyc/iter (2.42 CM/MHz, `crcfinal 0x4983`) |
| M1 | `main-fixes`: `misa`, counters + `minstret` on commit, illegal-CSR trap; compliance 63/4; 0 cycles. `misa` later corrected again (M bit, `d310749`, 0x4000_1104) |
| M2 | A extension (LR/SC + 9 AMOs); `rv32ua` 10/10; Zilx off on the branch |
| M3 | Depth-2 in-flight PC FIFO; `regress-fuzz` 23/23 on seeds 1-3; 0 cycles on BSRAM |
| M4/M4b | Cache ~34.8k yosys cells (`fpga_top`, 36 BSRAM) → 2 115 (`-nowidelut` on the SoC wrapper, D27), BSRAM 12; C1 write-back kept (D14) |
| M5 | SoC sim (`sim/soc`), cache I-port ordering bug found and fixed in the cache repo |
| M6 | SDRAM bursts: clean miss 78/82/90 → 15/15/20 cycles; CoreMark 617 529 → 610 201 cyc/iter |
| M7 | Real `fence.i`; `rv32ui-fence_i` and `rv32uc-rvc` pass on the SoC; torture phases B and D |
| M8 | 16550 UART, SiFive CLINT/PLIC; `docs/linux_soc.dts` |
| M9 / M9b | yload loader (`YL` frame, CRC-32); SD card (SPI mode, sector 2048) replaces SPI flash, 71.5 clk/byte, UART fallback |
| M10 | nommu shell in Verilator, on Spike and on the board (soc-r3) |
| T0-T2 | soc-r5a (D55); MMU software on Spike/QEMU; chainable `YM` frames (`fe7ceda`) |
| T3 | S-mode behind `S_MODE_EN`; `smode_ops`, rv32si, S co-sim 94 retires |
| T4 | OpenSBI + S test payload: sim `T4-OK` at 39 538 811 cyc; board PASS on soc-r7s |
| T5 | Sv32 behind `SV32_EN` (`mmu.sv`, D64-D69); `sv32_ops`, sv32 co-sim 6933 retires, `v` env |
| T6 | MMU Linux to the shell: sim, then board 5/5 (soc-r13v), 3/3 + SD (soc-r17v) |
| T7 | Review in `linux_assessment.md` §6.6: CONDITIONAL on timing only |

---

## 5. Decisions

| # | Date | Decision — why |
|---|---|---|
| D1 | 11-22 | Linux docs and log on `linux-soc` (from `main` `b96a49b`); `main-fixes` merged in, never rebased — `main` is never committed to |
| D2 | 11-22 | `main-fixes` branches from `main` `b96a49b` — carries only the M1 fixes for review |
| D3 | 11-22 | PHT-in-BSRAM is closed only by the MCU PnR / board CoreMark run; M1/M2 proceed — they touch neither predictor nor BSRAM |
| D4 | 11-22 | "≥ 3 seeds" = one run per configuration plus a confirmation re-run of the same tree — Gowin PnR here is deterministic; the ~0.7 ns figure is re-placement between netlists, not run-to-run noise |
| D5 | 11-22 | `impl/remote_pnr.sh`, one host directory per run — never overwrite a run (owner) |
| D6 | 11-22 | Pre-existing `format-check` failures on `main` left alone; only touched files formatted |
| D7 | 11-22 | `minstret` counts on `op_commits` — fixes the one-cycle-late count at the source |
| D8 | 11-22 | `tselect`/`tdata1..3` read 0, no trap — keeps `rv32mi-breakpoint` passing; OpenSBI accepts it |
| D9 | 11-22 | `mstatush`, `mconfigptr` read 0 — mandatory/harmless on RV32 M |
| D10 | 11-22 | `time` wired from the CLINT `mtime`, not a second counter |
| D11 | 11-22 | Zilx behind `rv32_pkg::ZILX_EN`, 0 on the Linux branches — owner; no encoding conflict with A |
| D12 | 11-22 | Atomics to the peri port raise access fault 5/7 — keeps the AXI bridge unchanged |
| D13 | 11-22 | aq/rl accepted and ignored — one in-order hart |
| D14 | 11-27 | Cache option C1 (write-back) kept — the logic is in the request machinery, not the write policy; C2/C3 cost CPI for no area. Budget = 20 736 × 0.75 = 15 552 usable LUT4 |
| D15 | 11-27 | M4b: second reduction pass, CPU-facing ports frozen so M5 proceeds in parallel |
| D16 | 11-27 | Cache repo is a submodule of this repo, pinned to a commit — owner |
| D17 | 11-27 | SoC regress skips `ifault` — its 16 KiB fault boundary is an MCU property |
| D18 | 11-27 | `wfi_trap` arms its timer relative to `mtime` — not an assumption about boot time |
| D19 | 11-27 | Flash image at 2 MiB — bitstream ~0.9 MB (superseded by D42) |
| D20 | 11-27 | Loader tries flash, then UART — UART is the recovery path (flash later replaced by SD, D42) |
| D21 | 11-27 | Linux RAM base 0x8000_0000 (cache decodes [23:0]); SoC fetch `IMEM_ADDR_W = 32` |
| D22 | 11-27 | `fence.i`: level request / pulse ack; the flush drains first |
| D23 | 11-27 | SoC has its own compliance runner and XFAIL list — unified memory passes `fence_i`/`rvc` |
| D24 | 11-27 | Minimal U-mode (M + U, no S): MPP WARL {00,11}, ecall cause 8, CSR/mret/wfi illegal in U — nommu Linux runs userspace in U |
| D25 | 11-27 | WFI resumes on `mip & mie`, independent of `mstatus.MIE` — spec; Linux idles with MIE = 0 |
| D26 | 11-27 | Compliance env trap vector accepts the U-mode ecall |
| D27 | 11-27 | Cache cells counted on the SoC-shaped wrapper with `-nowidelut` — default count unstable |
| D28 | 11-27 | Bursts stop at 15 cycles — the rest is SDRAM protocol; CoreMark's cost is the hit path |
| D29 | 11-27 | Formatting applied to whole touched files (Verible cannot format line ranges) |
| D30 | 11-27 | `soc_torture` in the SoC regress only — its addresses alias on BSRAM |
| D31 | 11-27 | Torture phase B checks device checksums over a window dirtied just before `fence.i` — the old phase was vacuous twice |
| D32 | 11-27 | Mutants built from a private snapshot copy (`snapmut`/`obj_mut`), deleted after |
| D33 | 11-27 | `make linux` passes on a shell OUTPUT line equal to `BOOT-OK` (not the echo) and kills the sim |
| D34 | 11-27 | Board reset gated on PLL lock, synchroniser power-up value, init primitives |
| D35 | 11-27 | SPI on header pins 27-30 instead of the config flash (superseded by the TF slot, D42) |
| D36 | 11-27 | Spike boot of nommu from a Spike-specific DT in `~/yarv-linux/spike/` |
| D37 | 11-27 | `remote_pnr_soc.sh` refuses a seed when `gw_sh` has no seed option (D4) |
| D38 | 11-27 | Forwarding compare on raw register fields, `uses_rs*` ANDed last — soc-r1's 17 failing endpoints; equivalence asserted in sim |
| D39 | 11-27 | `impl/linux_soc_process_config.json` (SV2017, 50 MHz, place 2 / route 1, init primitives) — IDE defaulted to Verilog 2001 |
| D40 | 11-27 | yload jumps with a0 = mhartid, a1 = 0 — it used to jump with a0 = 'K' |
| D41 | 11-27 | Load times extrapolated linearly from 4 KiB-256 KiB runs |
| D42 | 11-27 | microSD (SPI mode, raw from sector 2048) replaces SPI flash; loader order SD → UART — also closes NG-4 (mapping the config-flash MSPI pins, never verified) |
| D43 | 11-27 | SDRAM read data captured on the falling edge, 180° device clock kept — 0° reads all-ones on the board |
| D44 | 11-27 | SoC sim models `+SDRAM_CLK180` and the 2-flop MISO synchroniser — each hid a real bug class |
| D45 | 11-27 | Host run naming: `soc-rN` builds, `soc-probe*` diagnostics; broken runs deleted after copying reports |
| D46 | 11-27 | SoC sim clocks SDRAM at 180° by default, `+SDRAM_CLK0` in phase; `make regress` runs both |
| D47 | 11-27 | No SDRAM `set_input/output_delay` until the die's AC table is known — no invented numbers |
| D48 | 11-27 | `FE_HEAD_REG` knob (default 0, behaviour-identical) for a one-variable A/B — measured no gain (soc-r15v) |
| D49 | 11-27 | A Gowin snapshot carries one `.gprj` and only the files it names — a whole-tree archive built the MCU |
| D50 | 12-04 | TLB size is a PnR parameter, starting ITLB 4 / DTLB 4 (8-16 withdrawn) — Beresheet: ~3.5 ns per DTLB doubling |
| D51 | 12-04 | With translation on, TLBs are fed only from registered addresses; S/U pays cycles, M keeps the fast paths |
| D52 | 12-04 | Route B behind `S_MODE_EN`/`SV32_EN` (default 0, cycle-identical off) on `linux-mmu`; nommu is the fallback until the MMU build boots 5/5 |
| D53 | 12-04 | Register the trap-entry target before M11 — soc-r4's limiter (implemented as D55) |
| D54 | 12-04 | MMU layout: kernel at base, initramfs +4 MiB, DTB +7 MiB − 64 KiB, OpenSBI +7 MiB, DT memory 7 MiB |
| D55 | 12-04 | Vectored `mtvec` BASE[5:2] WARL 0, trap target = `{tvec[31:6], code, 2'b00}` — removes the carry chain at zero cycles |
| D56 | 12-04 | `S_MODE_EN` gates every S CSR, SRET, delegation and the S trap path |
| D57 | 12-04 | `mip.SEIP` read-only (PLIC context-1 line only) |
| D58 | 12-04 | `satp` stays Bare until `SV32_EN` (MODE = 1 writes ignored) |
| D59 | 12-04 | `sstatus.SUM/MXR` writable even without an MMU |
| D60 | 12-04 | `ebreak` writes its pc to xtval (was 0) — matches Spike |
| D61 | 12-04 | Each distinct `VPARAMS` builds into its own `obj_dir_<hash>` / `obj_soc_<hash>` |
| D62 | 12-04 | Regfile read addresses straight from the instruction fields; unused source zeroed after the read — ~6 ns of decoder cone off the regfile address |
| D63 | 12-04 | `satp.ASID` is not stored, reads 0 — Linux would otherwise enable its ASID allocator over an ASID-less TLB |
| D64 | 12-05 | The MMU sits at the CPU's ports; with translation off every port is a wire |
| D65 | 12-05 | Translated D accesses always take the captured launch; DTLB result registered; store page faults precise |
| D66 | 12-05 | I side: one-entry stage register before the ITLB; fetch faults injected in order; fetch range check off while translating |
| D67 | 12-05 | Shared two-level walker through the D port, D before I; Svade (hardware never writes a PTE); PPN above 4 GiB = access fault |
| D68 | 12-05 | TLBs fully associative, round robin, 4 KiB + 4 MiB pages, no ASID; `sfence.vma`/satp write flush both |
| D69 | 12-05 | Spanning fetch fault: epc = instruction start (`hold_pc_q`), tval = faulting page |
| D70 | 12-05 | MMU reads execute's flop-only captured launch (`mem_cap_o`); I-fault waits on fetch `inflight_q`; under SV32 fetch's `EXEC_REDIR_INCYCLE = 0` and address select on ungated `pred_sel_i` — +1 cycle per mispredict |
| D71 | 12-05 | PLIC meip/seip registered — +1 cycle interrupt latency, arbitration off the trap-target path |
| D72 | 12-05 | Peri request driven only by the captured launch, zero otherwise — removes the live EA from bridge awaddr |
| D73 | 12-05 | Fetch launch off flop-only cached/uncached cache readies, address bit 23 as the last 2:1; `pc_q` advances on `launch_seq` |
| D74 | 12-05 | `SV32_PRED_INCYCLE` knob; ships at 1 (owner) — 0 gave +0.643 ns but +7.3% CoreMark and still missed +0.7 ns |
| D75 | 12-07 | Fetch `req_pc_q`/`req_pc2_q` load whenever their slot is free, launch or not: the CE is flop-only (the late `launch`, carrying target bit 23, was the end of r17v's second group). Shadow launch-only FIFO asserted equal on every occupied slot. 0 cycles |
| D76 | 12-07 | **Parked, not merged** (branch `d76-illegal-parked` in the timing worktree): illegal check straight from the raw word / compressed half, tval selected without the illegal decision. Proven exhaustively vs expand-then-check; not PnR'd — the next lever if margin is needed |
| D77 | 12-07 | MMU I-stage (`is_v_q`) clears on the cache's flop-only split ready picked by the translated address bit, not on the address-muxed `ready`. Asserted equal when the send fires; swapped-ready mutant caught by `sv32_ops`. 0 cycles |
| D78 | 12-07 | `CACHE_SIZE` / `CACHE_N_WAY` pass-through in `top_soc` / `sim_soc` (one size for I and D). Sweep, Linux MMU boot from SD to `/ # ` (8 KiB 263.1 M cyc; after the uncached loader: 161.5 M): 16 KiB 2-way −3.0 % (−4.9 %), 23/46 BSRAM; 32 KiB −4.8 % (−7.8 %), 39/46; 16 KiB 4-way −0.6 % — the 1-bit round-robin pointer only ever evicts ways 0/1. CoreMark unchanged. **Owner: 16 KiB 2-way, BSRAM cap 25-30 of 46** |
| D79 | 12-07 | Cache hit latency 3 → 2 cycles behind `cache_cntrl` `HIT_LAT2` (per port; a line predictor vouches for the hit, rvalid from flops, rdata off the data BSRAMs through a flop-selected mux). Plumbed as `rv32_pkg::CACHE_HIT_LAT2`. Sim: regress 29/0/1 both phases, compliance 81/2/0 and -v 60/1/0 at 2 and 3; Spike cosim of amo_stress / CoreMark / quicksort matches; a D fast-data mutant fails 21 regress tests. Bare-metal CoreMark cycles/iter: 625 529 / I 581 428 (−7.1 %) / D 578 335 (−7.5 %) / both 534 363 (−14.6 %). Board Linux CoreMark (2000 iter, t8 chain): 53.16 / 56.02 / 56.67 / 59.92 it/s. **Shipping 1 (I only)**: the only one over +0.7 ns; the head_q cone, not the cache, limits 2 and 3 |
| D80 | 12-07 | `FE_OUT_REG` (fetch_stage, package default 0): the buffer head and head+1 entries decode reads are two registers, next state a 3:1 on the pop count over four candidates selected by count flags (flops); `vld`/candidate-select copies of `count`, push-time PHT index on `req_pc_q`. Asserted equal to the array read on every valid entry (mutant caught). 0 cycles everywhere (SoC CoreMark 534 363 cyc/iter at HIT_LAT2=3 both ways). With HIT_LAT2=3: soc-r34v +2.269 ns (`c79082d`); 7671c4d's flag rewrite measured +0.295 (r38v) and was reverted. Placement spread of this netlist family is ~2 ns (r30v-r38v). **Shipping: SoC default `SOC_FE_OUT_REG=1` + `CACHE_HIT_LAT2=3`** (MCU keeps `FE_OUT_REG=0`, never PnR'd with it) |
| D82 | 12-07 | MMU build is the SoC default: `rv32_pkg::SOC_S_MODE_EN` / `SOC_SV32_EN` = 1 read by `top_soc` and `sim_soc` (the `SOC_FE_OUT_REG` precedent); MCU top, `sim_top` and module defaults keep `S_MODE_EN = SV32_EN = 0`. `sim/soc` compliance follows the build's effective S/SV32 instead of grepping VPARAMS. SoC elaboration equals soc-r34v's (`c79082d` + `PKG_SET` S/SV32); PnR soc-r42v (`d195d6e`, no `PKG_SET`): +2.269 ns setup, +0.307 hold, `.timing_paths` byte-identical and `.fs` bit-identical to r34v apart from the `Created Time` header. nommu SoC: `VPARAMS="-GS_MODE_EN=0 -GSV32_EN=0"` / `PKG_SET="SOC_S_MODE_EN=0 SOC_SV32_EN=0"` |
| D83 | 12-07 | Kernel tick 250 → 100 Hz (`linux/br-config/linux-yarv-mmu.frag`). Measured in sim (cycle-stamped retire trace, CoreMark window): a tick costs ~20k cycles (4.3k instructions, ~4.6 CPI on cold caches; ~85 % generic kernel tick — timekeeping, sched load tracking, hrtimer — and ~15 % OpenSBI `set_timer`), i.e. 9.9 % of the CPU at 250 Hz, 4.2 % at 100 Hz. Board (soc-r34v, chain t9-hz100, 5/5 boots, prompt 3.8 s): CoreMark 63.85-63.99 it/s vs 59.93 (+6.7 %, 1.28 CM/MHz). `NO_HZ_IDLE` measured slightly worse under load (+2.7k cycles/tick) and not taken. Sstc would remove only the OpenSBI share (~1.5 % at 250 Hz, ~0.7 % at 100 Hz): not pursued. The tick is not the main Linux-vs-bare-metal gap: user-mode CoreMark costs ~755k cyc/iter under Linux vs 534k bare metal (compiler / TLB, unmeasured). | Shipping |

---

## 6. Lessons

- **WFI wakes on `mip & mie`, independent of `mstatus.MIE`** (D25). Linux
  idles with MIE = 0; the old gate hung the first idle.
- **nommu M-mode Linux still needs U-mode** (D24): `start_thread` clears MPP.
  QEMU has U and never showed it.
- **Model every board clock phase in sim** (D43, D44, D46). The in-phase
  SDRAM model hid a read-capture bug that broke every read on silicon; the
  missing MISO synchroniser hid another.
- **A loader's CRC-good `K` proves the bytes received, not the bytes
  stored.** `sim/sw/sdram_probe` (ROM and registers only) is the tool that
  found the SDRAM bug.
- **A coherence check must make sure the state it checks exists when it
  checks it** (D31). Mutation-check every phase separately.
- **`yboot.py --no-wait` is only safe once the loader is at its `Y`
  prompt**: wait 3 s after programming. Program the FPGA before opening the
  UART, with an absolute `--fsFile` path.
- **Prove a gate can fail before trusting it**: the first `regress-fuzz`
  piped through `tail` and could never fail.
- **Oracles can enshrine bugs**: `misa` set N (bit 13) instead of M since
  `main`, and `csr_ops`/`amo_ops` expected the wrong value.
- **A static path counts even when it is dynamically irrelevant**: the MMU
  read live-address muxes in modes where they were unused, and soc-r8v
  measured them (-4.042 ns).
- **Between netlists, placement noise on the SoC is ~1.5 ns**: an untouched
  path measured -0.882 / -1.37 / -2.39 ns in three runs. A limiter has to
  go, not shrink. Same tree reproduces byte for byte (D4).
- **Read the endpoint list, not the slack**: `FE_HEAD_REG` cut a fanout
  that was not binding and bought nothing (soc-r15v).
- **On the SoC, CoreMark's cost is the cache hit path, not the miss** (M6:
  clean misses 78 → 15 cycles moved CoreMark only 617 529 → 610 201
  cyc/iter).
- **yosys `-nowidelut` is the close estimate** of GowinSynthesis logic
  (10 766 vs 11 754); the default mapping (18 390) is not. Dynamically
  indexed array accesses explode into per-bit muxes after sv2v + yosys (the
  root of the cache's 34.8k cells).
- **Ship one `.gprj` and only its files** to the Gowin host (D49).
- **Boot protocol registers matter**: a0 = hartid, a1 = DTB (D40). A boot
  stub that zeroes them hides a loader bug.

---

## 7. Open items

1. ~~Timing margin to ≥ +0.7 ns~~: soc-r19v +1.495 ns, soc-r20v +1.011,
   soc-r23v +0.823, soc-r34v +2.269, all booted on the board. D80 splits the
   head_q cone; D76 (parked) did not (soc-r24v).
2. ~~Make the MMU build the Linux SoC default~~: done, D82.
3. T6 userspace program using `rdtime` and `fork` (never run); the plan's
   `make linux-mmu` target was never added (`opensbi.py` does the job).
4. Optional T7 items, each its own PnR A/B: VIPT lookup in the cache (live
   load launch under translation), Sstc, larger TLBs.
5. Performance: caches 16 KiB 2-way (D78), 2-cycle I+D hits (D79) with
   registered fetch outputs (D80) shipped, soc-r34v; miss
   cuts left are early restart, CL=2 (unchecked on this die), issuing from
   S_IDLE.
6. SDRAM I/O timing constraints (D47) once the die's tAC/tOH are known.
7. MCU items from 2026-11-22, not recorded as done: PnR of `main` and of the
   M1 commits (`impl/remote_pnr.sh`), and the board CoreMark run of
   `sim/sw/coremark/build-m0-i2000` (sim 824 488 511 ticks = 412 244
   cyc/iter) that closes the PHT-in-BSRAM question (D3).
8. Cache repo branch push: last recorded on 2026-11-27 as not pushed from
   the bring-up machine (no GitHub credentials there).
9. Known oracle blind spot: `amo_ops` cannot distinguish `amo_old_q` from
   the load data on BSRAM (`native_ram` holds its output); a cache can.
