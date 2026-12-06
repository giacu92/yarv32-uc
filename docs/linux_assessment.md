# Linux on yarv32-uc — Phase 1 assessment

Status: **Phase 1 (read-only) deliverable.** No RTL, constraint or build file
was changed to produce it. Written 2026-11-21 against `main` at `b96a49b`;
§4.5 and §6.5 (Beresheet comparison, transition to Sv32 + OpenSBI) added
2026-12-04 on `linux-soc`.

Conventions used throughout:

- **[V]** = verified in this session by reading the RTL / reports / running a
  tool; a `file:line` citation follows.
- **[E]** = estimate or engineering judgement. Never treat an [E] number as a
  measurement.
- **[X]** = external fact, cited at the end (§9). Where an external source was
  inconclusive it says so.

---

## 0. Summary

1. The core is **RV32IMC + Zicsr + Zifencei(nop) + custom Zilx, M-mode only.**
   The "A" in RV32IMAC is not implemented: every standard AMO/LR/SC decodes
   to illegal. Worse, `misa` *advertises* A, so software that trusts `misa`
   would execute AMOs and trap. (§1)
2. Both Linux routes require the same large, core-invasive base: A
   extension, a variable-latency unified memory over the 8 MiB SDRAM with
   I/D caches, a real `fence.i`, working counter CSRs (`time` in particular),
   Linux-compatible CLINT/PLIC/UART register layouts, and a boot path.
   Route B adds S/U, delegation and Sv32 on top. **Route A's work is a strict
   prefix of Route B's.** (§2)
3. 8 MiB is **sufficient for Route A** and **sufficient but tight for Route
   B** (§3.6). Linux has already run on this exact board: KianV's
   multicycle **nommu** SoC lists the Tang Nano 20K as supported. KianV's
   Sv32 SoC does not list it (§4.4) [X]. So (d) is not the honest answer for
   Route A. For Route B on this board there is no precedent.
3a. **RV32 nommu is in mainline** since Linux 6.4 (2023), and a vanilla
   6.18 LTS nommu kernel boots on another RV32IMAC soft core at 50 MHz
   (NEORV32) [X]. It was proposed for deprecation in 2024, with removal
   targeted for ~2027 [X]. The nommu gate therefore stays, on a pinned LTS.
4. The BSRAM budget does not fit as currently drafted: the cache subproject
   spends **32 of 46 blocks on 16 KiB of cache data** because its line
   macros are 256 bits wide. Re-shaping them to 64-bit-wide data macros
   recovers ~24 blocks. Its logic is the bigger problem: yosys measures the
   cache subproject at ~34.8k logic cells, on the order of the whole device,
   before the CPU is added. It needs a resource-driven redesign. (§4.1)
5. Every Linux-capable configuration loses the two cycle-count wins the
   frozen MCU is built around (1-cycle BSRAM memories, live D-mem load
   launch into a 1-cycle slave). [E] CoreMark/MHz falls from 2.40 to roughly
   1.6–1.9. (§5)
6. **Recommendation: (c) as the structure, executed as Route A then Route B.**
   Keep `main` as the frozen microcontroller; build the Linux SoC on a
   long-lived branch with its own board top. Only the `misa`, counter and
   illegal-CSR fixes land on `main`, each after its own PnR measurement (the
   A extension stays on the branch). The nommu boot (mainline since 6.4) is a
   go/no-go integration gate, not a product, because RISC-V nommu was
   proposed for deprecation [X]. **Approved in principle 2026-11-21; §6 is
   the revised plan.** (§5, §6)
7. **Blockers before any of this:** the PHT-in-BSRAM question, the fact that
   the current `main` tree (FFT + I2S) has **never been through PnR** — the
   frozen +1.224 ns run predates both — and the cache subproject's open board
   bring-up. (§4.3, §6 M0)

---

## 1. Ground truth of the current ISA and privilege support

### 1.1 Instruction set

| Item | Status | Evidence |
|---|---|---|
| RV32I | Implemented | decode case tree, `src/rtl/core/decode_stage.sv` (opcode cases through :1300) [V] |
| M (MUL/DIV/REM) | Implemented; MUL single-cycle DSP, DIV 32-iteration FSM | `alu.sv`; guarded by `sw/isa/mul_ops`, `div_ops` [V by CLAUDE.md + oracle list] |
| C | Implemented, expand-then-decode | `decode_stage.sv` `c_expand` (~:270–:560) [V] |
| **A (LR/SC, AMOs)** | **NOT implemented. All standard AMO encodings are illegal.** | `OPC_AMO` handles only Zilx funct5 `10010`/`11010`; everything else leaves `zilx_ok=0` and the instruction illegal — `decode_stage.sv:1104-1182`, comment `:1169` "real AMO -> illegal"; header `:67-70`, `:79` [V]. The compliance Makefile excludes `rv32ua` as "NOT RUNNABLE. This core has no A extension" — `sim/sw/compliance/Makefile:27` [V] |
| `misa` | **Advertises A although A is absent.** `MISA_RESET = 32'h4000_2105` sets bits 0 (A), 2 (C), 8 (I), 13 (M); the comment says "RV32 I/M/A/C" | `src/rtl/core/csr_regfile.sv:99-103` [V]. Bug independent of Linux: should read `0x4000_2104` until A exists |
| Zilx (custom indexed loads) | Implemented under the standard AMO major opcode | `decode_stage.sv:1104-1182`; `rv32_pkg.sv:403` [V]. Its funct5 values do not collide with A, Zabha or Zacas, so A can coexist; it is still a custom encoding inside standard opcode space |
| Zicsr | CSRRW/S/C(+I) decoded and retired; RMW in execute | `decode_stage.sv:1210-1241` [V] |
| Zifencei | `fence.i` decodes as `SYS_FENCE_I` and **is a nop**; `fence` likewise | `decode_stage.sv:1277-1294`; no consumer of `SYS_FENCE`/`SYS_FENCE_I` in `execute_stage.sv` (grep: only `SYS_WFI`, `:628`) [V]. Compliance XFAIL `rv32ui-fence_i` — `sim/Makefile:259-262` [V] |
| `sfence.vma` | Illegal | `decode_stage.sv:1269-1270` [V] |
| `ecall` | Always cause 11 (ecall-from-M); no U/S variants | `decode_stage.sv:1250-1255` [V] |
| `mret`, `wfi`, `ebreak` | Implemented; no `sret` | `decode_stage.sv:1256-1268` [V] |

### 1.2 Privilege and CSRs

- **Privilege modes: M only.** No privilege-level register exists; `MPP` is
  forced to `11` on every RMW write (`csr_regfile.sv:153-154`) and on every
  trap entry / `mret` (`trap_unit.sv:166-177`) [V].
- **Implemented CSRs (11):** `mstatus misa mie mtvec mscratch mepc mcause
  mtval mip mcycle minstret` — `rv32_pkg.sv:562-572`, read mux
  `csr_regfile.sv:105-120` [V].
- **Everything else reads 0 and ignores writes, without trapping**
  (`csr_regfile.sv:118`, header `:16-18`) [V]. Consequences that matter for
  Linux:
  - `cycle`/`time`/`instret` (`0xC00-0xC02`) and their `h` halves read **0**.
    The riscv-tests `zicntr` test passes only because it checks that the
    access does not trap, not the value
    (`sim/sw/compliance/riscv-tests/isa/rv64mi/zicntr.S`) [V].
  - `mcycleh`/`minstreth` absent (known gap, XFAIL `rv32mi-instret_overflow`,
    `sim/Makefile:272-276`) [V].
  - `mhartid`, `mvendorid`, `marchid`, `mimpid` read 0 — acceptable (hart 0).
  - Because an unimplemented CSR does not trap, **OpenSBI cannot emulate
    `rdtime`** (it does so from the illegal-instruction handler). Route B
    therefore needs either a real `time` CSR or the illegal-CSR trap; Route A
    needs `time` or a clocksource from CLINT MMIO.
- `mstatus` stores all other bits raw (MPRV, SUM, MXR, TVM, TW, TSR…) with
  no effect (`csr_regfile.sv:153-154`) [V].
- `mtvec` direct + vectored (`csr_regfile.sv:159-160`, `trap_unit.sv:127-136`) [V].
- CSR read is **registered**, one cycle late (`csr_regfile.sv:201-208`) [V].
- No PMP CSRs (XFAIL `rv32mi-pmpaddr`) [V].

### 1.3 Traps, misaligned access, interrupts

- Sync causes implemented: 1, 2, 3, 4, 6, 11 (`rv32_pkg.sv:537-545`) [V]. No
  page-fault causes (12/13/15), no access-fault on load/store (5/7), no ecall
  8/9.
- **Misaligned load/store: trapped, never performed.** `misaligned_of()`
  (`execute_stage.sv:419-426`) gates the launch and raises cause 4/6 from
  `EX_MEM_TRAP` (`:428-437`) [V]. Legal per spec; Linux handles it in M-mode
  (`traps_misaligned.c`) and OpenSBI emulates it for S-mode [X, well-known
  behaviour; verify against the pinned kernel].
- Interrupts: MSI/MTI/MEI, priority MEI>MSI>MTI, gated by `mstatus.MIE`
  (`trap_unit.sv:106-119`) [V]. A pending interrupt does not preempt a memory
  op (`execute_stage.sv:669`) [V] — legal.
- **CLINT layout is non-standard** [V]:
  - `clint_timer` at `0x1000_1000`, four 32-bit words: `mtime_lo/hi`,
    `mtimecmp_lo/hi` (`clint_timer.sv:10-17`); `mtime` increments every core
    clock (`:72-74`) so the timebase is 50 MHz.
  - MSIP is a separate 1-bit peripheral at `0x1000_3000`
    (`rv32_pkg.sv:201`).
  - Linux's `timer-clint` driver and OpenSBI's CLINT expect the SiFive
    layout — `msip` at +0, `mtimecmp` at +0x4000, `mtime` at +0xBFF8 in one
    window [X; to verify against the pinned kernel source]. OpenSBI's
    ACLINT binding can describe split MSWI/MTIMER regions, but Linux's M-mode
    nommu path uses the CLINT driver directly.
- **PLIC is non-standard** [V]: three registers — `PENDING` (0x00),
  `ENABLE` (0x04), `CLAIM` (0x08, read-only, side-effect-free), no priority,
  no threshold, no complete-write, 16 sources, 4 KiB window
  (`axi4_lite_plic.sv:26-34`, `:92-94`, `:235-237`; `rv32_pkg.sv:209-210`).
  Linux's `irq-sifive-plic` needs per-source priority (it writes 1 to unmask,
  0 to mask), the enable array at +0x2000, threshold/claim/complete at
  +0x200000 per context [X]. Not usable as-is.
- **UART is a custom register map** (`axi4_lite_uart.sv:23-43`) [V]; no
  mainline Linux driver matches it.

### 1.4 Memory system (verified)

- Harvard. I-mem 64-bit read-only, D-mem 32-bit; both `native_ram`
  `ADDR_W=14` (16 KiB), instantiated in `top_module.sv:324-374` [V].
  `READ_ONLY` removes the I-mem write path entirely (`native_ram.sv:235`) [V],
  so **no D→I path exists** — the root of the `fence.i` and `rvc` case-6
  XFAILs.
- The two spaces overlap at address 0: a data load of address *x* reads
  D-mem, never I-mem. Peripherals are selected by `addr[28]`
  (`rv32_pkg.sv:254`, `execute_stage.sv:393`) [V].
- Fetch faults any PC ≥ 16 KiB (`fetch_stage.sv:301`) [V].
- **Fixed-latency assumption:** fetch keeps a single in-flight PC
  (`req_pc_q`) and asserts that a second launch never overlaps an unanswered
  one (`fetch_stage.sv:626`) [V]. A cache with ≥2-cycle hit latency or any
  miss breaks this; CLAUDE.md plan item 2 already records the fix (depth-2
  in-flight PC FIFO).

---

## 2. Gap analysis

Effort is **[E]**, in engineer-weeks for one person who knows this codebase,
including verification but excluding board debug of surprises. Risk is the
probability that the item costs >2× its estimate or forces a redesign.

### 2.1 Route A — Linux nommu, M-mode only

| # | Item | Touches | Effort [E] | Risk | Notes |
|---|---|---|---|---|---|
| A1 | Fix `misa` (drop A until it exists) | `csr_regfile.sv:103` | 0.1 | low | Correctness bug, independent of Linux |
| A2 | Counters: `cycle/instret/time` + `cycleh/instreth/timeh`, `mcycleh/minstreth` with write-suppress semantics | `csr_regfile.sv`, `rv32_pkg.sv`, a wire from `clint_timer` `mtime` | 1 | low | Turns `rv32mi-instret_overflow` into XPASS |
| A3 | Illegal-instruction trap on unimplemented/read-only-write CSR | `decode_stage.sv` or `execute_stage.sv`, `csr_regfile.sv` | 1 | med | Needs an address-valid decode; the CSR read is registered, so the check must be on the decode-side address. Changes MCU firmware semantics (YarvMon etc. must not touch unimplemented CSRs) |
| A4 | **A extension**: LR.W/SC.W + 9 AMO.W | `decode_stage.sv` (OPC_AMO), `execute_stage.sv` (new FSM states: load → op → store), small AMO ALU fed from the load-data flop, reservation register | 2–3 | med | Single hart, no DMA into SDRAM, so atomicity is trivial; the cost is FSM states and keeping the AMO ALU off the `alu_result` critical path. Reservation cleared on trap/`mret`/SC. Misaligned AMO → cause 6 |
| A5 | **Unified memory over SDRAM**, I-cache + D-cache, write-back | new SoC top; `yarv32-native-caches/cache_cntrl.sv`; `fetch_stage.sv` (in-flight PC FIFO); `execute_stage.sv` (LSU over a multi-cycle slave; 32↔64-bit D port adapter) | 6–10 | **high** | The single biggest item. See §3 |
| A6 | **Real `fence.i`**: clean dirty D-lines + invalidate I-cache, then refetch | cache controller (sweep FSM), `execute_stage.sv` (stall + redirect to pc+4), `fetch_stage.sv` (kill buffer) | 1.5 | med | Linux calls `fence.i` on every module load / exec of new text; without it nommu exec of a freshly loaded binary fetches stale lines |
| A7 | CLINT in the standard layout (one window: msip +0, mtimecmp +0x4000, mtime +0xBFF8) | `clint_timer.sv`, `msip_peri.sv` (merge), `rv32_pkg.sv`, both tops, firmware headers | 0.5–1 | low | Breaks `sw/common/timer.h` users on the MCU — do it only in the Linux top or behind a parameter |
| A8 | PLIC in the SiFive layout (priority per source, enable array, threshold, claim/complete, gateway) | `axi4_lite_plic.sv` (or new module), xbar window ≥ 0x20_1000 → **4 MiB** window | 1–1.5 | low | Context 0 (M) for Route A; Route B adds context 1 (S) |
| A9 | **16550-compatible UART** (decided 2026-11-21): RBR/THR, IER, IIR/FCR, LCR (DLAB divisor latch), MCR, LSR, MSR, SCR, `reg-shift=2`/`reg-io-width=4` | new block or a 16550 front end over the existing FIFOs/baud generator | 1–1.5 | low | Mainline `8250_of` / `ns16550a`, OpenSBI `uart8250`, earlycon `uart8250,mmio32` — no driver to write |
| A9b | **SPI loader path** for kernel/initramfs from flash (decided: SPI stays on the Linux branch) | existing `axi4_lite_spi.sv` + boot ROM code | 1 | med | Which flash (on-board config flash vs external) is open question Q7 |
| A10 | Boot ROM + loader | BSRAM ROM (the cache project already has a 2 KiB bootrom at `0x80_0000`), loader firmware | 1–2 | low (UART) / med (SPI flash) | §3.5 |
| A11 | Device tree, Buildroot config, kernel config, pinned kernel | software only | 2–3 | med | RV32 nommu is in mainline since 6.4 (`rv32_nommu_virt_defconfig`) and is demonstrated on 6.18 LTS by the NEORV32 port [X]. Pin 6.18 LTS; removal proposed for ~2027 [X] |
| A12 | Misaligned access | none | 0 | low | Kernel M-mode trap handler emulates [X, verify]; userspace built with strict alignment helps |

**Route A total [E]: 18–28 engineer-weeks**, dominated by A5.

### 2.2 Route B — full Linux with MMU (everything in Route A, plus)

| # | Item | Touches | Effort [E] | Risk | Notes |
|---|---|---|---|---|---|
| B1 | Privilege level register; U and S modes; `mret` to MPP, `sret` to SPP; MPRV | `csr_regfile.sv`, `trap_unit.sv`, `execute_stage.sv`, `decode_stage.sv` | 2 | med | Today MPP is a constant; trap entry must pick M or S by delegation |
| B2 | `medeleg`/`mideleg`; S-mode trap entry; SEI/STI/SSI with correct priority across levels; `mip.STIP` writable from M | `trap_unit.sv` (doubles), `csr_regfile.sv` | 2 | med | Interrupt eligibility depends on current privilege + `mstatus.SIE/MIE` |
| B3 | Supervisor CSR set: `sstatus sie sip stvec sscratch sepc scause stval satp scounteren`, plus `mcounteren` | `csr_regfile.sv` (≈11 → ≈25 entries) | 1 | low | Read mux grows; it is registered already, so off the timing hot path |
| B4 | Privilege checks: CSR privilege, `sret`/`sfence.vma`/`wfi` with TSR/TVM/TW, U-mode illegal on M-only instructions; ecall causes 8/9 | `decode_stage.sv`, `execute_stage.sv` | 1 | low | |
| B5 | **Sv32 MMU**: ITLB + DTLB (fully associative, **size a PnR parameter, starting at 4 + 4**; was 8–16 each, withdrawn 2026-12-04, §4.5), hardware page-table walker sharing the D-cache port, superpages (4 MiB), permission checks (R/W/X/U, SUM, MXR), page-fault causes 12/13/15 | new `mmu.sv`/`ptw.sv`; `fetch_stage.sv`, LSU in `execute_stage.sv`, cache tag compare | 6–8 | **high** | See §4.2 for where it lands relative to timing. **VIPT is free at this cache shape**: 8 KiB 2-way = 4 KiB per way = page size, so set index + offset sit entirely in the untranslated 12 bits and the TLB lookup runs parallel to the tag read |
| B6 | `sfence.vma` (flush TLBs; ASID optional — treat as global flush) | `decode_stage.sv`, MMU | 0.5 | low | |
| B7 | A/D bits: **trap approach (Svade)** — raise page fault when A=0, or D=0 on a store; no hardware PTE update | MMU | 0.5 | low | Linux supports this; avoids a PTW write path |
| B8 | PMP: none (CSRs trap or read 0). OpenSBI probes PMP count and copes with zero | — | 0 | low | Requires A3 so the probe sees a trap [X, verify OpenSBI version] |
| B9 | OpenSBI `fw_jump`/`fw_dynamic`, generic platform + DT; SBI timer via `mtimecmp` (or Sstc later) | software | 2 | med | Places ~256 KiB of firmware in SDRAM |
| B10 | Kernel + Buildroot (MMU, RV32, `rv32ima[c]`) | software | 2 | med | Better-trodden than nommu |

**Route B increment [E]: +17–19 engineer-weeks; total ≈ 35–47.**

---

## 3. Memory subsystem

### 3.1 What exists

`src/sub/yarv32-native-caches/` (untracked in this repo; its own git
history, last commit `8f67d78`) is a 2-way, 8 KiB + 8 KiB, 32-byte-line,
write-back cache controller over the embedded SDRAM, with the
`stffrdhrn/sdram-controller` fork (32-bit, CL=3, BL=1, auto-precharge every
access), a 2 KiB bootrom, a cache-bypass control register for loaders, and a
board BIST [V: its `CLAUDE.md` §Files/§Cache configuration, `TODO.md`].
Its own status [V, `TODO.md:220-437`]:

- RTL sim, BIST sim and gate-level sim pass.
- **Board bring-up is not closed.** Several hang root causes were found and
  fixed (unreset power-up state, tag RAM never invalidated, SDRAM 100 µs
  power-up wait, `Initialize_Primitives`). Whether build `V10` passes on the
  board is not recorded. Treat as **open** (question Q3).
- Never PnR'd at 50 MHz ("Re-run the flow" item open, `TODO.md:276`).
- CPU ports are **64-bit on both I and D**; this core's D port is 32-bit
  (`mem_req_t`). An adapter (or a 32-bit D port in the cache) is needed.

### 3.2 Latency and what it costs

- Hit latency [E from `cache_cntrl.sv:868-875`: accept into a skid,
  lookup launched, tag + data answer one cycle later, then the response
  stage]: **≥2 cycles**, versus 1 today. To be measured in sim (M4).
- Miss latency [E]: BL=1 with auto-precharge means every 32-bit word pays
  ACT + tRCD + READ + CL + precharge, ~6–8 cycles at 50 MHz, so a 32-byte
  refill is **~50–70 cycles** and a dirty eviction roughly doubles it. The
  plan's "~12 cycles/miss" (CLAUDE.md plan item 2) assumed bursts; the chosen
  controller does not burst. **Burst reads are now an explicit milestone (M6
  in §6), and they must land before any cache performance figure is
  reported.** Its acceptance criterion is a *measured* line-refill latency.
  An 8-beat burst with one ACT and CL=3 would be ~14–16 SDRAM cycles [E];
  the fork can set a burst length in the mode register or chain column
  reads to an open row.

### 3.3 Sizing within 46 BSRAM blocks

See §4.1 for the full budget. The key finding: the cache data macros are one
**256-bit** word per line, and a GW2A BSRAM is at most 36 bits wide, so each
256-bit macro costs **8 blocks** regardless of depth [V: cache `TODO.md:255-262`
"8 blocks per data macro (32) + 1 per tag macro (4) = 36 of 46"]. 16 KiB of
cache data therefore occupies 32 blocks whose raw capacity is 72 KiB — 22%
utilisation. **Recommendation:** 64-bit-wide data macros (4 KiB/way = 512 ×
64 → 2 blocks per way), refill writes 4 × 64-bit beats (hidden under a ~60
cycle SDRAM refill). Data cost drops 32 → 8 blocks [E, arithmetic; verify with
GowinSynthesis, which has already disagreed with yosys once on this design].
That leaves room either for the FFT or for bigger caches — but keep **4 KiB
per way** (i.e. grow by adding ways, 16 KiB 4-way) if Route B is planned,
or VIPT starts aliasing.

### 3.4 I/D coherence and `fence.i`

With a write-back D-cache, code written by stores (kernel loading an ELF,
module, or the loader itself) lives in dirty D-lines the I-cache cannot see.
`fence.i` must: (1) write back every dirty D-line (or the whole D-cache),
(2) invalidate the I-cache, (3) kill the fetch buffer and refetch from pc+4.
A sweep FSM over 128 sets × 2 ways is ~256 cycles plus writebacks [E]; Linux
issues `fence.i` rarely enough that this is fine. The bypass register in the
cache project is explicitly **not** a coherence mechanism (its `CLAUDE.md`
§System address map) [V]. Acceptance test: `rv32ui-fence_i` turns XPASS, and
`rv32uc-rvc` case 6 passes once data loads can read text.

### 3.5 Boot ROM and getting the kernel in

- **Boot ROM:** the cache project's 2 KiB BSRAM ROM at `0x80_0000`, readable
  by both ports [V]. Enough for a loader.
- **UART loader** (first): 115200 8N1 ≈ 11.5 KB/s, so a 1.5 MiB nommu image
  ≈ 2.3 min and a 4 MiB MMU kernel + initramfs ≈ 6 min [E, arithmetic]. The
  BL616 bridge may run faster rates (§8 Q6). Simple, already-proven path
  (YarvMon is a UART monitor).
- **On-board SPI flash** (second, for real boot): the Tang Nano 20K carries a
  64 Mbit config flash; the bitstream uses well under 1 MiB of it, so a
  kernel fits behind it. Access from fabric depends on the MSPI pins being
  user-accessible after configuration (a community project does this [X]).
  Needs verification (§8 Q7).
- **microSD** (PIN80–85, unused since the SDIO controller was dropped — README
  pin table) via SPI mode: feasible, adds a controller and FAT/raw-sector
  loader. Lower priority.
- **Preload via bitstream:** impossible for SDRAM (it is a separate die;
  only BSRAM initialises from the bitstream).

### 3.6 Is 8 MiB enough?

| | Route A (nommu) | Route B (MMU) |
|---|---|---|
| Firmware | none (kernel runs in M) | OpenSBI ~128–256 KiB, reserved |
| Kernel image (tiny config, RV32) [E] | ~1.0–1.5 MiB | ~2.5–4 MiB |
| Kernel runtime (slab, page tables, buffers) [E] | ~0.5–1 MiB | ~1–2 MiB |
| initramfs (BusyBox) [E] | 0.3–0.8 MiB | 0.5–1 MiB |
| **Free for userspace / page cache** [E] | **~4–5 MiB** | **~1–3 MiB** |
| Verdict | **Sufficient.** K210 boots nommu Linux with ~6 MiB usable [X] | **Sufficient but tight.** Shell + BusyBox, little else. No glibc; uClibc-ng or musl |

Caveat to check (in M13): RV32 Linux wants the kernel at a PMD-aligned physical
address (4 MiB on Sv32); with OpenSBI at the base, whether the memory below
the kernel is reclaimed depends on the kernel version.
**Resolved by precedent (2026-12-04, §4.5):** Beresheet puts the kernel at
the base (the only 4 MiB slot it fits in), the initramfs at +4 MiB, the DTB
at +7 MiB - 64 KiB and OpenSBI at +7 MiB, and declares only 7 MiB in the
DT memory node. §6.5 T4 adopts the same layout.

---

## 4. FPGA resource and timing budget

### 4.1 Resources

Device: GW2AR-18C — 46 BSRAM blocks (828 Kb), 48 MULT18X18, flip-flop limit
15 750 (from GowinSynthesis's own error message, CLAUDE.md FFT entry), LUT4
count ~20.7k [X: device datasheet figure, verify].

Measured today with `impl/yosys_estimate.sh --no-baseline` [V, run
2026-11-21; yosys LUT figures are order-of-magnitude only, register file
patched out of BSRAM, PHT forced into flops]:

| Config | LUT1-4 | MUX2 | ALU | Logic cells | FF | BSRAM | MULT18 | MULT36 | LUT-RAM |
|---|---|---|---|---|---|---|---|---|---|
| current `main` tree | 9860 | 2535 | 1784 | **14179** | 3825 | 23 | 4 | 1 | 149 |
| FFT alone | 1236 | 149 | 415 | 1800 | 681 | 7 | 4 | 0 | 0 |

**The real GowinSynthesis resource table for the current tree is not
available locally** (`impl/gwsynthesis/` is not checked in) — Q1.

BSRAM budget per configuration [E unless marked]:

| Item | MCU today | Linux SoC, cache as drafted | Linux SoC, 64-bit data macros |
|---|---|---|---|
| I-mem / D-mem 16+16 KiB | 16 [V] | 0 (replaced) | 0 |
| Cache data | — | 32 [V cache TODO] | 8 |
| Cache tags | — | 4 [V cache TODO] | 4 |
| Boot ROM 2 KiB | — | 1 | 1 |
| Register file | 1–2 (GowinSynthesis maps it to BSRAM; yosys cannot) | 1–2 | 1–2 |
| PHT (512) | 0–1 (**unresolved**, §4.3) | 0–1 | 0–1 |
| FFT | 7 [V] | 7 → **0, dropped on the Linux branch (review decision)** | 0 |
| **Total** | **24–26** | **45–47 with FFT; 38–40 without** | **14–16** |

**Cache subproject, measured** [V, `make lint-yosys` in
`src/sub/yarv32-native-caches`, 2026-11-21; whole `fpga_top` = `cache_cntrl`
+ SDRAM controller + BIST + debug UART, final `stat` section of
`/tmp/yarv32-yosys-check/synth.log`]:

| LUT1-4 | MUX2_LUT5-8 | ALU | Logic cells | FF | BSRAM (SPX9) |
|---|---|---|---|---|---|
| 29 792 | 4 282 | 766 | **~34 800** | 1 739 | 36 |

**This is the largest risk in the whole assessment.** Even granting the
script's own caveat that yosys LUT counts can run ~2× high, the cache
controller *alone* is on the order of the entire device (~20.7k LUT4), and
the CPU (~14k cells by the same tool) has to fit beside it. The likely
cause [E, not yet localised] is the 256-bit line datapath: line-wide
store-merge muxes, line buffers and response staging, all replicated for
I and D. The 64-bit-data-macro reshaping recommended in §3.3 attacks the
same root cause and should shrink logic as well as BSRAM, but **the cache
controller needs a resource-driven redesign before integration (M0/M4),
and a GowinSynthesis run is required to know the real figure.** The BIST
and debug reporter are included in the count but are small blocks.

Logic [E, deltas over today]: A extension +0.5–1k cells, +~100 FF; counters
and illegal-CSR trap +0.3k; standard PLIC/CLINT/UART ≈ neutral; cache
controller + SDRAM controller as above (must shrink);
S/U + delegation + S-CSRs +1–1.5k cells, +~500 FF; Sv32 (2 × 8-entry TLB +
PTW) +2–3k cells, +~1k FF. Route B could plausibly exceed the LUT budget if
FFT, I2S, I2C and SPI all stay in the Linux top; the Linux top should start
with UART + CLINT + PLIC + SPI only (review decision; FFT, I2S and I2C stay on `main`).

DSP: unaffected (MUL stays one MULT36X36; FFT 4 × MULT18).

### 4.2 Where new logic lands relative to the critical paths

Frozen-run facts [V, `impl/pnr/yarv32-uc-v0.1.0-tangnano20k-50mhz.tr`,
2026-09-14; CLAUDE.md FROZEN paragraph]: worst setup +1.224 ns, every one of
the 25 worst paths starts at `fetch_stage_i/head_q[0]` or `head_q[2]` and
ends in `req_pc_q`, `pc_q`, `u_imem AD[*]`, or `de_bus.rs*_data`; the ALU,
LSU and regfile do not appear in setup. Logic level 15, routing 54–63% of
every path.

Per the repo's rule — *a knob verdict expires when the limiter moves* —
none of those facts is a prediction for a Linux SoC. What can be said
structurally:

- **Group A (`head_q → … → pred_dir_target → imem_req.addr → u_imem AD`)
  ends on a BSRAM address pin.** In a cache SoC the fetch address goes into
  the I-cache's skid register instead; the BSRAM address tail (≈9.8 ns per
  CLAUDE.md item 1e) moves behind a flop. This path probably gets *easier*
  [E], but a 64-bit fetch from a cache with ≥2-cycle hits lengthens the
  predicted-taken refill bubble.
- **Group B (`head_q → decoder cone → forwarding compare → de_bus`)** is
  untouched by memory changes but **grows with every decode addition**: A
  extension decode, privilege-dependent illegal checks (B4), CSR-address
  validity (A3). These must be kept as late-arriving *exception* bits that
  ride `de_t`, not as terms on the operand/forwarding path. This is the main
  timing risk of the ISA items.
- **The live D-mem load launch (`alu_result → u_dmem ADA`)** is gone in a
  cache SoC: the cache's skid flop captures the address. The cycle that
  `LSU_LIVE_LOAD=1` bought is lost in cycles, but the path stops being a
  candidate limiter [E].
- **MMU**: with VIPT at 4 KiB/way, the TLB CAM sits in the cache's
  tag-compare cycle (registered VA → TLB → PPN compare → hit → way mux →
  response). That is a new, entirely post-flop path inside the cache, not on
  fetch→decode — but it is a CAM + 20-bit compare + 2-way select in one
  cycle, and on a device where routing is >50% of each path it is the
  likeliest new limiter [E]. If it does not close, add a cycle to the hit
  (costs CPI on every load).
- **Trap unit** doubles (M vs S target, delegation mux) and sits on
  `branch_valid_o → fetch`. Its inputs are flops/CSR taps, so it is not on
  the regfile path; keep it that way.

**Noise rule:** run-to-run placement noise is ~0.7 ns; every PnR checkpoint
in §6 is ≥3 seeds or it is not evidence.

### 4.4 Comparison with KianV

Sources: the kianRiscV repository README, `LICENSE.md`, and the READMEs of
`linux_socs/kianv_mc_rv32ima_sv32` and `linux_socs/kianv_harris_mcycle_edition`
[X, read 2026-11-21]. The crowdsupply tape-out write-up returned HTTP 403
and was not read. KianV publishes no LUT/FF/BSRAM figures, no Fmax and no CPI,
so a numeric resource comparison is **not possible from published data**.
The comparison below is architectural.

| | yarv32-uc Linux SoC (this plan) | KianV Sv32 SoC | KianV "Harris mcycle" SoC |
|---|---|---|---|
| Tang Nano 20K | target | **not in its board list** | **listed as supported** |
| Linux | nommu gate → Sv32 | Sv32, "most recent stable" kernel, Buildroot | **nommu**, Buildroot from mini-rv32ima |
| Core | 3-stage pipeline, 64-bit fetch, gshare predictor, forwarding | **multicycle** | multicycle |
| ISA | RV32IMAC + Zicsr/Zifencei/Zicntr (+Zilx) | RV32IMA, Zicntr, Zicsr, Zifencei, **Sstc** | RV32IMA |
| MMU | Sv32, I/D TLB (8 entries each [E]), HW PTW, Svade | Sv32, "2 TLBs (one for data and one for instructions)"; sizes, PTW, A/D handling **not stated** | none |
| Caches | 2-way I + 2-way write-back D, 4 KiB/way (VIPT) | **2-way I-cache only, no D-cache**; size not stated | not stated |
| Memory | 8 MiB in-package SDRAM | SDRAM controller; README cites 64 MiB (ULX3S) for X11 | not stated for this board |
| Boot | boot ROM + UART loader, then SPI flash | `make flash_os` to a block device | SPI NOR / SD mentioned, "not checking it in" |

What the comparison says about this plan:

1. **KianV's feasibility evidence for this board is nommu only.** It does
   not demonstrate Sv32 in the GW2AR-18's 46 BSRAM blocks and ~20k LUTs.
   Route B on this device remains unproven by anyone, as far as this
   assessment found. **Superseded 2026-12-04**: Beresheet boots Sv32 Linux
   through OpenSBI on this board (§4.5).
2. **KianV saves area in exactly the places this plan spends it.** A
   multicycle core with no D-cache and an I-cache-only hierarchy is the
   minimum-area way to boot Linux. This plan keeps a pipelined core and adds
   a write-back D-cache, so it is necessarily larger. That matters given the
   cache subproject's measured ~34.8k yosys cells (§4.1). **A fallback worth
   keeping open is a write-through or uncached D-side for the Linux branch**:
   no dirty state, no writeback path, and a much simpler `fence.i` (invalidate
   I only). The cost is every store going to SDRAM. Decide at M4/M5 by
   measurement.
3. **Sstc** (S-mode `stimecmp`) is in KianV and not in this plan. It removes
   the SBI timer round-trip through M-mode. It is cheap and can be a post-M13
   option.
4. **License: ISC** (`LICENSE.md`, "Copyright (C) 2022 Hirosh Dabui"; the Sv32
   directory carries its own ISC `LICENSE.md`, 2024). ISC is permissive and
   allows reuse with the copyright and permission notice retained.
   **No reuse is proposed.** The microarchitectures differ: multicycle, with
   no interface in common with `native_ram`/`de_t`. If any piece is reused
   later (for example a page-table-walker reference), the notice must travel
   with it, and the per-file license must be checked first. Only two
   directories' licenses were read.

### 4.5 Comparison with Beresheet (added 2026-12-04)

Sources: the Beresheet_core repository at `6f940cd` (2026-11-28): README,
`doc/arch/core/06-virtual-memory.md`, `07-caches.md`, `10-limitations.md`,
`02-pipeline.md` §2.7, and the parameter comment in `RTL/core/riscv_core.v`
[X, read 2026-12-04]. Its figures (clock, logic share, TLB sizes) are the
author's own and were not reproduced here.

**This changes item 1 of §4.4.** Beresheet boots Linux 6.9 with Sv32, through
OpenSBI `fw_dynamic`, to a BusyBox shell **on a Tang Nano 20K**, i.e. on this
device and this 8 MiB SDRAM. Route B on the GW2AR-18 is no longer unproven.
What is still unproven is Route B **at 50 MHz on a pipelined core with
compressed instructions**. Beresheet reaches it at 24 MHz on a simpler core.

| | yarv32-uc Linux SoC (soc-r4) | Beresheet |
|---|---|---|
| Linux | 6.18 LTS nommu, M-mode, no SBI | **6.9 Sv32, OpenSBI `fw_dynamic`**, Buildroot 2026.02, musl, BusyBox |
| ISA | RV32IMAC, Zicsr, Zifencei, Zicntr | RV32IMA, Zicsr, Zifencei, Zicntr; **no C** |
| Privilege | M + minimal U | M/S/U, `medeleg`/`mideleg`, MPRV/SUM/MXR, TSR/TVM/TW |
| Pipeline | 3 stages, 64-bit fetch + 8-entry buffer, gshare + RAS, forwarding | 3 stages, BTB only (no direction predictor, no RAS), write-through register file bypass; **WFI is a no-op** |
| Clock | **50 MHz**, +0.311 ns (one run) | **24 MHz**, constrained at 27 MHz for margin |
| Logic | 11 710 / 20 736 LUT (57%) | "about 60% of the logic" (no table published) |
| Caches | I + D 8 KiB each, 2-way, 32 B lines, write-back D, 64-bit CPU port | I + D 4 KiB each, 4-way, 64 B lines, write-back D, **2-cycle hit (IPC ≤ 0.5)**; tags in flip-flops |
| TLB | — | **ITLB 4, DTLB 2**, fully associative, round-robin, 4 MiB megapages |
| Where translation sits | — | ITLB on the fetch PC in stage 1; DTLB on the ALU address in stage 2. **The caches are physically indexed**: translation completes before the address leaves the core |
| PTW | — | hardware, two levels, reads through the D-cache port. Priority: stage-3 access, then the data walker, then the instruction walker |
| A/D bits | — | Svade-style: A = 0, or D = 0 on a store, page-faults; the hardware never writes a PTE |
| `sfence.vma` | — | flushes both TLBs and both walkers; a `satp` write does the same; ASID operand and G bit ignored |
| PMP | none | none; the CSRs are illegal, and OpenSBI runs anyway |
| S timer | — | OpenSBI forwards the M timer as `mip.STIP` (no Sstc) |
| Access faults | instruction access fault (1) | **none**: an unmapped access returns 0 and sets a sticky flag |
| Boot | ROM loader (yload): SD raw sectors from 2048, UART fallback | BIOS in 32 KiB boot RAM: SDRAM test, FAT32, `BOOT.TXT` lists OpenSBI / Image / DTB / initramfs and their load addresses |
| Reference model | Spike (own DT) | QEMU `virt` restricted to its extensions; CLINT/PLIC/UART at QEMU's addresses |
| License | — | MIT for its own code; SD controller GPL-3.0, UART LGPL-2.1, SDRAM controller Apache-2.0 |

What it says about this plan:

1. **B6–B9 are sufficient as written.** Global `sfence.vma`, Svade A/D, no
   PMP and an SBI timer through `mip.STIP` together run a mainline kernel
   and OpenSBI. That is now a demonstrated result, not an argument from
   the specification.
2. **TLB size is a timing parameter, not a hit-rate parameter.** This is
   the same lesson as this repo's PHT depth. Beresheet's DTLB compare ends
   its longest path (load data → bypass → ALU → DTLB). Its author measured
   about 3.5 ns per doubling, and settled on 2 entries at 24 MHz.
   **B5's "8–16 entries each" is therefore withdrawn.** The TLB size
   becomes a parameter, starting at ITLB 4 / DTLB 4, and is chosen by PnR
   (§6.5). Four ITLB entries are not a functional limit: Linux maps its own
   text with 4 MiB megapages, so they cover 16 MiB of kernel code.
3. **Translate only from flops.** Beresheet put the DTLB on a combinational
   ALU output, and that path is what holds it at 24 MHz. Here the
   equivalent would be the live D-mem load launch (`alu_result` → cache)
   and the in-cycle fetch redirect launch (`pred_dir_target` → I port),
   which are exactly the two paths this repo has already learned to keep
   short (CLAUDE.md items 1e/1f). §6.5 makes the rule explicit: with
   translation on, a TLB is looked up only from a registered address.
4. **Its walker bugs are free test cases.** Three bugs Beresheet found on
   the way to a shell go straight into the M12 oracle:
   - a walk must be tied to the VPN it started for, and abandoned if the
     request moves to another page;
   - a fault must be remembered per VPN and must never block a new walk,
     otherwise a page that faulted once stays unreachable (Linux hung on
     this);
   - a fetch that already faulted must not start a data walk (a "phantom
     load" starved the instruction walk the trap was waiting for).
5. **Area.** Beresheet shows that S/U plus a small Sv32 MMU plus caches
   fit in about 60% of this device. Its caches are half the size of ours,
   and it has no predictor and no C decoder. With 43% free at soc-r4, the
   §4.1 estimates of +1–1.5k cells (S/U) and +2–3k (MMU) for 8-entry TLBs
   fit. With 4-entry TLBs the MMU estimate drops to +1–2k cells [E].
6. **No reuse.** Both are MIT-compatible, but the designs differ too much
   to share code: Verilog-2001 against SystemVerilog, a request/ready port
   against `native_ram`/`de_t`, and translation before the cache against
   a VIPT option here. It is a design reference, the same as KianV.

### 4.3 Blockers to resolve first

1. **PHT-in-BSRAM** (CLAUDE.md Open work, first entry). It changes the
   BSRAM budget by up to one block and it is a netlist-vs-RTL fidelity
   question of exactly the class a Linux bring-up cannot afford. Cheapest
   close: simulate CoreMark at 2000 iterations on the frozen configuration
   and diff against the board's 416 331 cycles/iteration; then grep the
   `.vg` for the `pht_q` primitives.
2. **The current `main` has never been through PnR.** The only report on
   disk is the 2026-09-14 frozen run (`.tr` "Created Time: Mon Sep 14");
   the FFT (2026-09-15) and I2S (2026-09-16) landed after it. There is no
   valid MCU baseline to measure Linux changes against until this runs.
3. **Cache subproject board status** (§3.1). Integrating a cache that has
   not passed its own BIST on silicon into a CPU makes every hang
   ambiguous between core and cache.

---

## 5. Decision

### Options

| Option | What it means | Sacrifices |
|---|---|---|
| (a) Evolve in place, Route A then B | `main` becomes the Linux SoC | The frozen MCU: 2.40 CM/MHz, 53 MHz PnR, 32 KiB of 1-cycle BSRAM, the FFT (BSRAM), the guitar tuner's deterministic timing. Every MCU application becomes a Linux-SoC application |
| (b) Route B directly | Same, skipping the nommu boot | Same as (a), plus loses the intermediate integration gate: the first kernel boot exercises MMU + S-mode + OpenSBI + caches + SDRAM at once, which is the worst place to debug a cache bug |
| (c) Separate Linux SoC (branch + own top), reuse modules | `main` stays the frozen MCU; Linux SoC shares the core with knobs/parameters where possible and diverges where not | Maintenance of two tops and two configurations; some core changes (fetch latency tolerance, MMU) must be parameterised or live on the branch |
| (d) Not worth it on this FPGA | — | — |

### Recommendation: **(c), executed as Route A as a gate, then Route B**

Reasoning:

1. **The MCU and the Linux SoC want opposite memory systems.** Every recent
   performance win on this core — live load launch, in-cycle redirect,
   push-time PHT at depth 512 — is built on 1-cycle BSRAM memories. A
   Linux SoC needs a variable-latency cache over SDRAM. Doing it in place
   (a/b) destroys the frozen, board-verified configuration to get a slower
   one. [E] CoreMark/MHz for the Linux SoC: lsu-launch rises by roughly one
   cycle per load (+~0.25 CPI), I-cache hit latency adds ~0.05–0.1 CPI to
   the predicted-taken bubble, and CoreMark's 11.1 KiB of text overflows an
   8 KiB I-cache (+misses at ~60 cycles) — **CPI ~1.43 → ~1.8–2.2, i.e.
   ~1.6–1.9 CoreMark/MHz**, and Fmax unknown until PnR (plausibly 40–50 MHz).
   Programs lose the 16+16 KiB of deterministic BSRAM; FFT may or may not
   fit (§4.1).
2. **Route A is a strict prefix of Route B**, so doing it first costs only
   the nommu-specific software (A11). What it buys is an integration test
   of the hardest hardware (caches, SDRAM, `fence.i`, interrupts, A
   extension) with the MMU and OpenSBI still out of the picture.
3. **Route A should not be the end state.** RV32 nommu has been in mainline
   since 6.4 and still boots on 6.18 LTS (the NEORV32 port) [X]. It was
   proposed for deprecation in 2024, with removal targeted for ~2027, against
   pushback from FPGA users [X]. Pin 6.18 LTS for the gate, then move to MMU.
4. **Not (d), for Route A:** nommu Linux has run on this board (KianV's
   multicycle SoC) and on ~6 MiB of usable memory (K210) [X]. **Route B on
   this board has no precedent** (§4.4). M11–M13 carry real feasibility risk,
   and the go/no-go review after M10 exists for that reason. Expect slow
   boots: tens of seconds to minutes at ~50 MHz [E]. Boot time is reported
   at every milestone that boots anything.
5. Items that are pure correctness and cost nothing measurable on the MCU
   (`misa` fix, counters, `mcycleh`, illegal-CSR trap, A extension) can land
   on `main` — **each only after a PnR measurement against the post-M0
   baseline**, because the decode-side ones touch the current limiter's
   cone (§4.2, group B).

---

## 6. Milestone plan (revised 2026-11-21, after review)

### Decisions recorded from the review

- Option **(c)** approved in principle. `main` stays the frozen MCU. The
  `misa`, counter and illegal-CSR fixes go to `main` first, **each with its
  own PnR measurement** (M1a/M1b/M1c).
- Linux-branch peripherals: **UART, timer (CLINT), PLIC, and SPI** (for
  loading kernel/initramfs from flash). **FFT, I2S and I2C are dropped on
  the Linux branch** and stay on `main`. This frees 7 BSRAM blocks and their
  logic. GPIO is not in the list, so it is dropped too unless you say
  otherwise.
- Peripherals are made **standard-compatible** rather than writing Linux
  drivers: SiFive-layout CLINT, `sifive,plic-1.0.0` PLIC, 16550 UART (M8).
- Success criterion: **boots to a shell. No minimum speed.** Boot time is
  measured and reported at every milestone that boots anything (column
  below).
- RV32 nommu **is in mainline** (since 6.4, still working on 6.18 LTS), so
  the nommu gate stays (M10). The kernel-free tests you proposed are kept
  as well, as the acceptance of the memory milestones (M5–M7), because they
  localise a memory-system bug far better than a kernel hang does.

### Rules for every milestone

`make regress` green. `make compliance` passes with an updated XFAIL list;
an XPASS is progress and must be recorded. `make format-check` clean. Spike
co-sim wherever a milestone adds ISA. For any change to the core, a PnR
checkpoint of **≥3 seeds** that reports worst slack, Fmax, the endpoint list
and the GowinSynthesis resource table. FROZEN knobs stay unchanged unless a
checkpoint justifies the change in writing. Durable lessons go into CLAUDE.md
as they happen.

### Milestones

| M | Content | Where | Acceptance | Boot time reported |
|---|---|---|---|---|
| **M0** | Baseline. (a) PnR the current `main` (FFT + I2S, never PnR'd) ×3 seeds. (b) Close PHT-in-BSRAM: CoreMark 2000-iteration sim cycle diff against the board's 416 331, then grep the `.vg`. (c) GowinSynthesis resource table for `main`. | `main` | Numbers recorded in CLAUDE.md; the PHT question closed one way or the other | — |
| **M1a** | `misa` = `0x4000_2104` (drop A until A exists) | `main` | `sw/isa/csr_ops` checks `misa`; `regress`; PnR ×3 vs M0 | — |
| **M1b** | `cycle/time/instret` + `h` halves (`time` from CLINT `mtime`), `mcycleh/minstreth` with write-suppresses-increment | `main` | `rv32mi-instret_overflow` XPASS and dropped from XFAIL; oracle checks the values, not just the absence of a trap; PnR ×3 | — |
| **M1c** | Illegal-instruction trap on unimplemented CSR / write to read-only CSR | `main` | `csr_ops` mutation-checked; YarvMon and every `main` firmware still `regress`-green; PnR ×3. **This one sits in the group-B decode cone, so it is the likeliest of the three to cost slack.** | — |
| — | **Branch point `linux-soc`** | | | |
| **M2** | A extension (LR/SC + 9 AMOs), AMO ALU fed from the load-data flop | branch | `rv32ua` enabled in `make compliance`; `sw/isa/amo_ops` (non-vacuous); Spike co-sim of an AMO-heavy C program; `misa` A bit set again; PnR ×3 | — |
| **M3** | Variable-latency tolerance: fetch in-flight PC FIFO, LSU over multi-cycle slaves, **latency-fuzz wrapper** around `native_ram` | branch (parameterised) | Whole `regress` + cosims pass with fuzz on over several seeds; cycle counts identical with fuzz off; PnR ×3 | — |
| **M4** | Cache subproject, in this order: (1) **diagnose the 34.8k cells first** — locate which memories (tags, data, line buffers, response queue) yosys and GowinSynthesis inferred as flops/LUT-RAM instead of BSRAM, from the per-module `stat` and the GowinSynthesis resource report; (2) derive the **cache LUT budget** from the M0 table (§6.1); (3) choose among the three cache options of §6.2 the one that fits the budget, preferring the write-back cache only if it fits; (4) implement, `make sim`/`bist`/`gatesim` green; (5) board BIST | cache repo (submodule pinned to a commit) | Cache logic ≤ budget (GowinSynthesis, or yosys with the M0 yosys→Gowin ratio applied when the host is unreachable); BSRAM as predicted; sim/BIST/gatesim green; board BIST passes (Needs Giacomo); PnR ×3 | — |
| **M5** | Linux SoC top: core + cache + SDRAM + boot ROM + unified map; peripherals UART/CLINT/PLIC/SPI only (FFT/I2S/I2C/GPIO gone). Functional only — **no performance number is reported from this milestone** | branch | **Kernel-free gate, part 1:** `make regress` and `make compliance` relinked to run from SDRAM through the caches; quicksort and CoreMark Spike co-sim (the unified map now matches Spike's single address space); **memory torture test** — random-address, random-size, random-strobe load/store against a shadow model, sized to evict through every set and way, and run uncached-vs-cached; all of it on the board too | Loader-to-`main` time for the torture image |
| **M6** | **SDRAM burst reads** in the controller fork (8-beat line refill, one ACT, CL=3; writeback bursts if cheap) | cache repo + branch | **Measured** refill latency: cycles from miss detect to line commit, from a counter in `cache_cntrl` (sim, then read out on the board). Pass = the measured figure is recorded and at or below the agreed target (proposal: ≤ 20 core cycles for a clean miss, from ~50–70 [E] today). **Only after this: first CoreMark cycles/iteration on the Linux SoC**, with I/D miss counts | — |
| **M7** | `fence.i`: clean dirty D-lines, invalidate I-cache, kill buffer, refetch | branch | `rv32ui-fence_i` and `rv32uc-rvc` XPASS; self-modifying-code oracle (write code through D, `fence.i`, execute it); the torture test extended with code-write phases | — |
| **M8** | **Standard-compatible peripherals, no new drivers:** CLINT in the SiFive layout (`msip` +0x0, `mtimecmp` +0x4000, `mtime` +0xBFF8, one 64 KiB window); PLIC compatible with `sifive,plic-1.0.0` (per-source priority, pending +0x1000, enables +0x2000 + 0x80·ctx, threshold/claim-complete +0x200000 + 0x1000·ctx, gateway holding a claimed source until complete, contexts 0 = M and 1 = S); **16550-compatible UART** (`ns16550a`, `reg-shift = 2`, `reg-io-width = 4`); DT nodes for all of them | branch | Extended TBs (`plic_tb`, `uart_tb`, timer TB) check each register at the offset the mainline driver uses. Driver offsets are taken from the pinned 6.18 sources (`timer-clint.c`, `irq-sifive-plic.c`, `8250_of.c`) and quoted in the TB. Firmware oracles ported. OpenSBI's `fdt_serial`/`aclint`/`plic` drivers probe them in Spike-equivalent sim | — |
| **M9** | Boot ROM loader: UART (CRC-checked) first, then **SPI flash** via `axi4_lite_spi` | branch | Board: CoreMark loaded from SPI flash into SDRAM and run to `crcfinal=0x4983` | **Load time for a 1 MiB and a 4 MiB image, UART and SPI** |
| **M9b** | **Boot from the microSD card** (added 2026-11-27, owner request): SPI mode on the existing `axi4_lite_spi`, moved to the TF slot pins (CLK 83, CMD 82, DAT0 84, DAT3 81); loader order SD -> UART; the yload frame in raw sectors at sector 2048, no FAT; faster CRC in the loader | branch | SD-SPI sim model (SDHC + SDSC), `yload_sd` in the SoC regress, `make linux-sd` to `BOOT-OK`; board: Linux from the card | **Load time of the Linux Image from SD**; replaces the configuration-flash path and closes NG-4 |
| **M10** | **Route A gate:** 6.18 LTS `rv32_nommu_virt`-derived config + BusyBox initramfs, to a shell | branch | Shell prompt in Verilator (`NO_VCD`, long run) and on the board; Spike boots the same image with the same DT; **go/no-go review before Route B** | **Power-on to shell**, split into load / kernel / init |
| **M11** | Privilege (detailed in §6.5, T3): U/S, `medeleg`/`mideleg`, S-CSRs, `sret`, TSR/TVM/TW, ecall 8/9 | branch | `rv32si` enabled; remaining `rv32mi`; riscv-arch-test privilege suite where applicable; co-sim of S-mode test programs; PnR ×3 | nommu image still boots (regression), time reported |
| **M12** | Sv32 (detailed in §6.5, T5): I/D TLB, hardware PTW, translation from registered addresses (VIPT as a later option), `sfence.vma`, page faults 12/13/15, Svade | branch | riscv-tests **`v` environment** (`rv32ui`/`um`/`ua` re-run under paging); PTW corner-case oracle (superpages, permission and A/D faults); PnR ×3. **Most likely milestone to move the limiter** | nommu regression boot |
| **M13** | (detailed in §6.5, T4 + T6) OpenSBI `fw_dynamic` (generic platform + DT) + 6.18 LTS MMU kernel + Buildroot to a shell | branch | Board boot log to a shell; a userspace program using `rdtime` and `fork` | **Power-on to shell**, split into load / OpenSBI / kernel / init |

[E] Calendar for one person: M0–M1 ~3–4 weeks, M2–M7 ~16–22 weeks (M4 and
M6 widen this range the most), M8–M10 ~6–8 weeks, M11–M13 ~15–18 weeks.

### 6.1 Cache LUT budget (derivation fixed now, numbers filled at M0/M4)

```
budget_cache = LUT_device × (1 − margin)
             − LUT_core(M2, no Zilx, Linux knobs)
             − LUT_peripherals(UART16550 + CLINT + PLIC + SPI + minimal GPIO + xbar + bridge)
             − LUT_bootrom_glue
```

- `LUT_device` = the GW2AR-18C's LUT4 count, from the GowinSynthesis
  resource report (the M0 report states it).
- `margin` = **25%**. Two reasons: routing is already 54–63% of every
  critical path at the frozen design's ~70% utilisation [E], and M11–M12 still
  have to fit their estimated +3–4.5k cells **inside** that margin. The
  margin is that reservation, not slack for the cache.
- `LUT_core` and `LUT_peripherals` come from the M0 GowinSynthesis report,
  split per hierarchy, minus the blocks the Linux branch drops (FFT, I2S,
  I2C, and the MCU's I-mem/D-mem glue).
- Fallback when the Gowin host is unreachable: yosys figures, scaled by the
  measured yosys/Gowin ratio for the same tree. If no ratio exists yet,
  use the raw yosys numbers, which overestimate (conservative), and mark the
  result provisional in `docs/linux_progress.md`.

### 6.2 Cache options (first-class alternatives)

| Option | Instruction side | Data side | `fence.i` | Relative logic [E] | CPI cost [E] |
|---|---|---|---|---|---|
| **C1** write-back (current subproject, reshaped) | 2-way I-cache | 2-way write-back D-cache | clean D + invalidate I | largest (dirty state, writeback path, victim buffer, store merge) | lowest |
| **C2** KianV-style + write-through | 2-way I-cache | 2-way **write-through** D-cache, no-write-allocate, posted store buffer of 1 entry | invalidate I only | medium: no dirty bits, no writeback FSM, no victim path | every store pays an SDRAM write (posted, so mostly hidden unless back-to-back) |
| **C3** KianV minimum | 2-way I-cache | **uncached** (every load to SDRAM, burst-free single word) | invalidate I only | smallest | every load pays ~6–8 SDRAM cycles [E] |

Rule: pick the **first option, in the order C1, C2, C3, that fits the §6.1
budget** with the 64-bit-data-macro reshaping applied. Record the choice
and the measured cells in the log. A C2/C3 choice can be revisited after
M10 if LUTs are left over.

### 6.3 Go/no-go criteria for the post-M10 review

These were fixed on 2026-11-22, **before any M0–M10 number existed**, so
the review cannot be fitted to the results. All figures are for the
Linux-SoC top at the end of M10, from GowinSynthesis/PnR where the host was
reachable, otherwise from the stated fallback, marked provisional.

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
Otherwise **CONDITIONAL**, listing the mitigations. Rows that could not be
measured because the board or the Gowin host was unavailable are reported as
**UNMEASURED**. An UNMEASURED LUT, timing or boot row makes the verdict at
best CONDITIONAL.

### 6.4 Milestone status and provisional post-M10 review (2026-11-27)

**Status.** Done in simulation and verified as stated in
`docs/linux_progress.md`: M0-M8, M9 (UART + flash loader), M10 in Verilator
(shell, `make -C sim/soc linux`) and on Spike (same kernel, a Spike DT).
**M10 is not complete**: its acceptance also asks for the shell on the
board and the power-on-to-shell time, and the review below is
CONDITIONAL. Open: M9b (SD boot, new), the board half of M5/M9/M10, and
the loader -> kernel path in simulation. **Update (evening):** loader ->
kernel proven in sim through the SD path (`make -C sim/soc linux-sd`, prompt
at 3.97 s); M9b done in sim; on the board the SDRAM read capture was wrong
(180-degree device clock) and is fixed (D43, probe passes on the board); the
Linux **booted on the board** on `soc-r3` (UART load); timing of the boot and 5/5 reliability are the next owner steps. M11-M13 not started
(stop point).

**Review by the §6.3 criteria** (soc-r1 = first GowinSynthesis + PnR of the
SoC top, owner-run, one run, reports in `impl/runs/soc-r1/`):

| Criterion | Evidence | Verdict |
|---|---|---|
| Free LUT4 | 11 754 / 20 736 used (GowinSynthesis), 43% free | **GO** |
| Free FF | 4 177 / 15 915 used, 73% free | **GO** |
| Free BSRAM | 15 / 46 used, 31 free | **GO** |
| Timing | soc-r1: 49.392 MHz, -0.246 ns; soc-r2 (D38): **50 MHz closed, +0.015 ns**, one run (not a 3-seed median); limiter still `head_q -> decoder` | **CONDITIONAL** (≥ 40 MHz with < +0.7 ns); provisional until ≥ 3 seeds |
| Limiter location | `fetch head_q -> decoder -> forwarding compare -> de_q.rs1_data`: not the cache tag-compare / hit path | **GO** (provisional, same single run) |
| Boot time | Board UNMEASURED. Sim: kernel to first prompt 1.46 s at 50 MHz; loader 159 s over UART; **from SD (M9b) prompt at 3.97 s from reset** (`make -C sim/soc linux-sd`) | **UNMEASURED** (sim estimate in the GO range: ≤ 5 min even over UART) |
| Boot reliability | **Linux booted to a shell on the board** (`soc-r3`, UART load, 2026-11-27); 5 consecutive boots not yet run | **UNMEASURED** (1 boot seen) |
| Correctness | BSRAM regress 20/20, SoC regress 19 + 1 documented skip (ifault: 16 MiB fault boundary), compliance 73 + 4 / 75 + 2 documented XFAILs, torture test A-D mutation-checked, cosims PASS | **GO** |

**Verdict: CONDITIONAL.** No row is NO-GO; timing is CONDITIONAL and two
rows are UNMEASURED. To turn it into GO the owner must: (1) PnR `soc-r2`
(and confirm over ≥ 3 seeds, or one run + a re-run if gw_sh has no seed
option) to ≥ +0.7 ns median at 50 MHz, or accept a lower clock; (2) boot
Linux on the board 5 times in a row with `~/yarv-boot/yboot.py` (later from
SD) and record power-on to shell. A NO-GO would be: timing not closing at
25 MHz, or fewer than 4/5 boots, or a boot slower than 15 min.

### Decisions of 2026-11-22 (second review)

Unattended execution of M0–M10. After that, a stop and the §6.3 review. The
running log, with every decision taken without supervision, is
`docs/linux_progress.md`.

- CoreMark baseline: **GCC 14.3.0** image. Its board run is a "Needs Giacomo" item.
- PnR on 192.168.10.36, one directory per run and seed under `~/gowin_proj/`.
  The frozen run 8 reports are never overwritten.
- Cache self-test on the board: **assumed failing**.
- GPIO: **minimal GPIO kept** on the Linux branch (debug LEDs).
- Zilx: behind a parameter, **default off on the Linux branch**, on for `main`.
- UART: the highest BL616 rate verified stable, else 115200.
- Boot flash: **the on-board SPI configuration flash**, at an offset past the bitstream.
- Miss latency target: **≤ 20 core cycles** for a clean miss.
- Cache project: **git submodule pinned to a commit**.
- Branches: M1 → `main-fixes` (reviewed and merged by the owner); Linux
  work → `linux-soc`. Never commit to `main`.

### 6.5 Transition plan: nommu → Sv32 + OpenSBI (added 2026-12-04)

This section turns M11–M13 into ordered steps, T0–T7. It uses what §4.5
learned from Beresheet and the soc-r4 endpoint list. The milestone rules
above still apply to every step: regress and compliance green, Spike
co-sim where ISA changes, and PnR ×3 for every core change.

**Ground rules for the whole transition**

1. **The nommu build stays the fallback until the MMU build boots 5/5 on
   the board.** S-mode and the MMU are added behind two `rv32_pkg` knobs,
   `S_MODE_EN` and `SV32_EN`, both defaulting to 0, in the repo's usual
   A/B style. With both at 0 the core must be cycle-identical to today:
   same `regress` cycle counts, same nommu boot log and same time to the
   prompt. That gives every PnR run a one-variable comparison, and it means
   the board always has a working Linux.
2. **Branch.** The work goes on `linux-mmu`, created from `linux-soc` at the
   end of T0. `linux-soc` keeps the board-verified nommu SoC; fixes found on
   either branch are cherry-picked across.
3. **Translate only from registered addresses** (§4.5 item 3). Neither TLB
   is ever fed from `alu_result`, `pred_dir_target` or any other
   combinational address. When translation is on, the core pays cycles
   instead. Translation is on only in S/U with `satp.MODE = 1`, or for M
   accesses with MPRV set. M-mode code (OpenSBI, the loader, the nommu
   kernel) keeps today's fast paths unchanged.
4. **Size by PnR, not by hit rate.** TLB entries, and whether a micro-TLB
   exists, are parameters settled by the endpoint list, as for the PHT.

**Steps**

| Step | Content | Exit criterion | Effort [E] |
|---|---|---|---|
| **T0** | **Close Route A and clear the path the trap unit will grow on.** (a) The §6.4 owner items: 5/5 SD boots with power-on → `K` → prompt times, and ≥ 3 PnR runs. (b) soc-r5: **register the trap target** (`vec_target`, or compute it from flopped `mtvec`/cause). soc-r4 shows that the trap-entry target is the worst path (+0.311 ns), and T3 doubles exactly that logic (M or S target, `mtvec` or `stvec`, delegation mux). Trap entry is rare, so one more cycle costs nothing measurable. (c) §6.4 verdict restated. | §6.4 verdict GO or CONDITIONAL with a named mitigation; soc-r5 limiter no longer in `trap_unit` | 1–2 w |
| **T1** | **Software first, no RTL.** Buildroot (musl, BusyBox) + 6.18 LTS **MMU** kernel (`rv32ima` + C, no FPU) + OpenSBI `fw_dynamic` (generic platform), with our DT extended for S-mode (`mmu-type = "riscv,sv32"`; PLIC context 1 and CLINT already in the DT). Boot on Spike, built from our tree with S-mode and Sv32 enabled, and on QEMU `virt` restricted to our extensions. Record the Image, initramfs and OpenSBI sizes and the free memory at the prompt. | Shell on Spike with our memory map; the §3.6 Route B column replaced by measured figures | 1–2 w |
| **T2** | **Boot-frame format for several images.** yload loads one frame today. Extend it (or add a manifest at the start of the frame) to place OpenSBI, Image, DTB and initramfs at fixed addresses, using Beresheet's layout: kernel at the base, initramfs at +4 MiB, DTB at +7 MiB − 64 KiB, OpenSBI at +7 MiB, DT memory node 7 MiB. Hand off with the `fw_dynamic` convention (`a0` hart, `a1` DTB, `a2` `fw_dynamic_info`, `next_mode` = S), with `fence.i` before the jump. The nommu single-image frame must keep working. | `make -C sim/soc linux-sd` still boots nommu; a T1 image set loads in sim and OpenSBI prints its banner (it may stop at the first S-mode instruction) | 1 w |
| **T3 = M11** | **Privilege, behind `S_MODE_EN`.** 2-bit privilege register, `sret`, `medeleg`/`mideleg`, S trap entry into `stvec`, S CSRs (`sstatus`/`sie`/`sip` as views of the M registers, `sscratch`/`sepc`/`scause`/`stval`/`satp` with MODE stored but no translation yet), `mcounteren`/`scounteren`, SEI/STI/SSI, `mip.STIP`/`SSIP` writable from M, TSR/TVM/TW, ecall 9, **MPRV/SUM/MXR**. MPRV is needed before the MMU: OpenSBI emulates the misaligned loads and stores this core traps (§1.3) by reading S memory through MPRV. The privilege and CSR-legality checks ride `de_t` as late exception bits, never on the operand or forwarding path (§4.2, group B). | `rv32si` in `make compliance` (all but `dirty`, which needs T5); new `sw/isa/smode_ops` oracle (delegation, `sret`, interrupt priority across levels, TSR/TW traps; mutation-checked); Spike co-sim of an S-mode program; knob-off build cycle-identical; PnR ×3, knob on and off | 3–4 w |
| **T4** | **OpenSBI gate without an MMU.** On T3 hardware with `satp` Bare, OpenSBI starts its S-mode **test payload** instead of a kernel. This exercises the SBI console, the SBI timer through `mip.STIP`, delegation, MPRV misaligned emulation and the T2 frame, **with no MMU yet**. A failure here is then a privilege or firmware bug, never a page-table bug. | "Test payload running" plus periodic SBI timer ticks, in sim and **on the board** | 1 w |
| **T5 = M12** | **Sv32, behind `SV32_EN`.** One `mmu.sv` instantiated twice. Fully associative TLBs, round-robin replacement, 4 MiB megapages, ASID stored and ignored, global flush on `sfence.vma` and on `satp` writes. Svade A/D. A PPN above 32 bits faults. **Data side:** with translation on, every D access goes through the captured launch (`EX_MEM_LAUNCH`, as stores and peri accesses already do), and the DTLB looks up the registered `mem_addr_q`. Hit and permission are therefore known before a posted store retires, so store page faults are precise. Cost: loads in S/U lose the live launch (+1 cycle per load; M-mode keeps it). **Fetch side:** the ITLB looks up a registered PC. With translation on, the in-cycle redirect launch is disabled (+1 cycle per taken redirect in S/U), or a 1-entry same-page micro-TLB compare keeps it; PnR decides. **Walker:** two levels, through the D-cache port; priority: older LSU access, then the data walker, then the instruction walker. Start at ITLB 4 / DTLB 4, then shrink or grow by PnR. | riscv-tests **`v` environment** (`rv32ui`/`um`/`ua`/`uc` under paging) and `rv32si-dirty`; new `sw/isa/sv32_ops` oracle covering 4 KiB pages and megapages, R/W/X/U/SUM/MXR, A/D faults, misaligned megapage, PPN above 4 GiB, `sfence.vma` after a PTE change, MPRV loads, and **the three Beresheet walker bugs** (§4.5 item 4) plus store-fault precision, each mutation-checked; Spike co-sim; nommu boot unchanged with `SV32_EN = 0`; PnR ×3 with the TLB size as the single variable. **The step most likely to move the limiter.** | 6–8 w |
| **T6 = M13** | **Linux with MMU.** T1 images, T2 frame, T5 hardware: OpenSBI → kernel in S → BusyBox. Sim first (`make -C sim/soc linux-mmu`), then board. | Shell on the board; a userspace program using `rdtime` and `fork`; 5/5 boots; power-on to shell split into load / OpenSBI / kernel / init | 2–3 w |
| **T7** | **Route B review and cleanup.** Apply §6.3's criteria to the MMU build (the same thresholds; boot time includes OpenSBI). If GO, the MMU build becomes the default of the Linux SoC; nommu stays buildable as long as 6.18 LTS supports it. Optional performance steps, each its own A/B: VIPT lookup inside the cache (the geometry allows it: 4 KiB per way = page size; needs a cache-interface change in the submodule) to get the live load launch back under translation; Sstc; larger TLBs if slack allows. | Review recorded in §6.4's format | 1 w + optional |

Total T0–T7 [E]: **16–22 weeks** for one person, against 15–18 weeks
for M11–M13 in §6. The difference is T0–T2 and T4: work that was implicit
before and is now a separate gate.

**Area and timing fallbacks, in order.** If a step fails the §6.3 thresholds:
(1) spend cycles: captured launches, an ITLB stall cycle, or one more
cycle on cache hits under translation; (2) shrink the TLBs: DTLB 2, as
Beresheet does; (3) give up predictor depth (PHT 512 → 128); (4) lower the
clock. §6.3 calls 25–40 MHz CONDITIONAL; Beresheet runs at 24 MHz.
Area is not expected to bind: 43% free at soc-r4, against +2–3.5k cells
for T3 + T5 with 4-entry TLBs [E].

**What does not change:** the cache (C1 write-back, physically tagged; the
SDRAM base is physical, so no flush is needed on a mapping change), the
SD boot path, the M8 peripherals (the PLIC already has an S context), and
`fence.i`.

### 6.6 T7 review of the MMU build (2026-12-05)

**Status.** T0-T6 are done. T6 met its gate in simulation (the SD-card
model, run through `sim/soc/opensbi.py`; the `make linux-mmu` target the
plan names was never added) and on the board: the soc-r13v
bitstream (S + SV32, tree `333207a`, board log `6315952`) booted OpenSBI
1.8 and Linux 6.18.64 with Sv32 paging to the BusyBox shell over the UART
loader on 2026-12-05, and then four more times in a row (5/5). The T6
item still open is the `rdtime` / `fork` userspace program. This review applies §6.3's criteria row by row to
that build, with the same thresholds; boot time includes OpenSBI. As in
§6.4, every timing figure comes from a single PnR run.

**Review by the §6.3 criteria** (soc-r13v = GowinSynthesis + PnR of
`top_soc` with `S_MODE_EN = SV32_EN = 1`, ITLB/DTLB 4 entries, one run):

| Criterion | Evidence | Verdict |
|---|---|---|
| Free LUT4 | 12 898 / 20 736 logic used (62%), **38% free** | **GO** |
| Free FF | 4 883 / 15 915 used (31%), 69% free | **GO** |
| Free BSRAM | 15 / 46 used (12 SP, 1 SDPB, 2 pROM), 31 free; DSP 1 MULT36X36 | **GO** |
| Timing | 50 MHz: worst setup **+0.079 ns**, worst hold +0.316 ns, 0 violated endpoints. One run. Under D4, Gowin PnR is deterministic and has no seed option, so "≥ 3 seeds" means one run plus a confirmation re-run of the same tree. **Confirmation re-run done: soc-r14v (tree `680830d`, same RTL and cache pin) produced a byte-identical `timing_paths` report, +0.079 / +0.316 ns.** The median is therefore +0.079 ns. Between netlists the placement noise here is ~1.5 ns: the same untouched path measured -0.882 / -1.37 / -2.39 ns in soc-r9v / r10v / r11v. **Update 2026-12-06: soc-r17v (cache input register, `ba47452`) +0.280 ns / hold +0.316 ns, still under the +0.7 ns line** | **CONDITIONAL** (≥ 40 MHz with < +0.7 ns) |
| Limiter location | The worst paths start at fetch `head_q[0]` / `head_q[2]` and run through the decoder cone and `pred_dir_target`. The worst one **ends at `u_cache/slot_lookup_q`**, the cache's lookup/slot register (+0.079 ns). See the paragraph below the table. **Update 2026-12-06, soc-r17v: with the request registered at the cache input, no path of the 25 worst touches the cache; all run `head_q` -> decoder -> `de_q.exception_tval` / `illegal` or -> `req_pc_q`, the BSRAM build's own limiter** | **GO** (since soc-r17v) |
| Boot time | Board: UART load of the 1 731 301-byte chain took 150 s at 115200, then OpenSBI + Linux reached the shell in a few seconds (kernel timestamp `Run /bin/sh` at 0.95 s). **Power-on to shell ≈ 2.7 min**: boots 2-5 measured 161-162 s from SRAM programming (~8 s) to the prompt. Sim, SD path: OpenSBI banner at 126.8 M cycles, prompt at 212.4 M cycles = 4.25 s at 50 MHz, loader included. Board SD path (soc-r17v, 2026-12-06): shell ~13 s after SRAM programming started, ~3.5 s of it after programming | **GO** (≤ 5 min, loader included) |
| Boot reliability | **5/5**: the T6 boot, then boots 2-5 back to back from a script (program SRAM, send the chain with `yboot.py --no-wait`, wait for `/ #`). Every boot: all five frames CRC good, loader jump at 150 s, kernel `Run /bin/sh` at 0.945413 s (identical in all five), program-to-prompt 161-162 s. The three failed attempts before the first boot were host-flow faults (programmer killed while yboot held the UART; stale input read as frame 0's ack), not the design. All five used the UART path, none the SD card | **GO** |
| Correctness | On the D73 tree: BSRAM regress 22/22 in three configs (S off, S on, S + SV32; quicksort 48510 / 48510 / 49804). SoC regress 29 pass + 1 skipped in both SDRAM phases, with S + SV32 and with S off (includes `soc_torture`). SoC compliance S + SV32: 81 pass + 2 expected failures (`rv32mi-pmpaddr`, `rv32ui-ma_data`). riscv-tests `v` env: 60 pass + 1 xfail (`ma_data`). Co-sims vs Spike all PASS: quicksort 33589, ecall 17, smode 94, sv32 6933, amo_stress 62581, coremark 331282 retires. `sv32_ops` caught 13/13 RTL mutants | **GO** |

**How the limiter row was judged.** §6.3 wrote this row before the MMU
existed. It assumed the TLB would sit in the cache's tag-compare / hit
path, and it asked whether the limiter was already there. The design took
another route. The MMU sits at the CPU's ports (D64), with a registered
stage in front of both the ITLB (D66) and the DTLB (D65). No TLB compare
is in the cache hit path, and no TLB appears in the 25 worst paths. Read
literally, the row is therefore GO: the binding path is not a tag compare.
The worst path does end inside the cache, though. It ends at the lookup
register that accepts a fetch request, reached through the fetch -> cache
request handshake. Its slack is +0.079 ns, far below the +2 ns that the
CONDITIONAL column asks for. The row was written to protect the cache
front end from the address path, and that protection is not in place. The
risk is not the TLB but the fetch handshake into the cache, which three
fixes (D70, D73 and the split `cache_accept[0]`) have already pushed back
once. Because the literal reading and the intent disagree, the row is
recorded as CONDITIONAL. The mitigation is the same as for the timing
row.

**Performance cost of Sv32, recorded for the default decision.** The core
pays one cycle per mispredict under SV32, because the core forces fetch's
`EXEC_REDIR_INCYCLE = 0` (D70): quicksort goes from 48510 to 49804 cycles,
+2.7%. It also pays one cycle per translated D access, because translated
accesses always take the captured launch (D65). M-mode code (OpenSBI, the
loader) and builds with `SV32_EN = 0` keep the fast paths, and with S off or
S on without SV32 the core is cycle-identical to the earlier builds. The
nommu boot reaches its prompt at 73.15 M cycles, but that run starts from a
bootrom stub with no loader. It cannot be set against the 212.4 M cycles of
the SD boot above, so no MMU-vs-nommu boot ratio is claimed here.

**Verdict: CONDITIONAL.** No row is NO-GO. Timing and the limiter location
are CONDITIONAL; every other row, boot reliability included (5/5), is GO.
Since soc-r17v (2026-12-06) the limiter row is GO and timing (+0.280 ns)
is the only CONDITIONAL row.
To reach GO, the owner must:

1. ~~Re-run PnR on the soc-r13v tree~~ (the D4 confirmation run): **done**,
   soc-r14v reproduced it byte for byte, so the D4 premise holds here too.
2. ~~Boot once from the SD card~~: **done 2026-12-06** on soc-r17v. The
   chain written raw at sector 2048 of a 4 GiB card, read back and compared
   byte for byte; all five frames acknowledged from the card (`KKKKK`), the
   shell 3.5 s after the UART was opened, ~13 s after SRAM programming
   started (programming itself ~9 s).
3. **Buy timing margin to ≥ +0.7 ns at 50 MHz**, one variable per run. The
   first lever, the `FE_HEAD_REG = 1` A/B (D48), was run as soc-r15v:
   +0.011 ns, no gain -- the paths moved to the replicated head copy and
   still end at the cache's `slot_lookup_q`. What binds is the
   decode-predicted fetch address reaching the I-cache slot lookup in one
   cycle. Second lever, soc-r16v: no in-cycle predicted launch under
   SV32, +0.643 ns but +7.3% CoreMark cycles; not shipped. Third lever,
   soc-r17v: the request registered at the cache input, +0.280 ns, cache
   out of the worst paths, 0 cycles on cached code; shipped. The
   remaining limiter is `head_q` through the decoder cone. If that is not enough, the §6.5
   fallbacks follow in order: spend a cycle on the fetch -> cache accept,
   shrink the TLBs, give up predictor depth, lower the clock. The last
   still leaves timing CONDITIONAL rather than NO-GO down to 25 MHz.
4. **Optional T7 performance items**, each as its own A/B with PnR. None is
   needed for GO, and none should go in before items 1-3, because each one
   moves the netlist that the margin is measured on:
   - VIPT lookup inside the cache, to get the live load launch back under
     translation (needs a cache-interface change in the submodule).
   - Sstc.
   - Larger TLBs, if slack allows.

**Default.** Per §6.5 T7, the MMU build becomes the Linux SoC default once
this review reads GO, and nommu stays buildable as long as 6.18 LTS
supports it. **The current CONDITIONAL verdict does not make it the
default yet.** `S_MODE_EN` and `SV32_EN` stay 0 in `rv32_pkg`, and the
nommu build on `linux-soc` remains the board fallback. Ground rule 1 of
§6.5 (keep nommu until the MMU build boots 5/5) is now satisfied, so only
the timing and limiter rows stand between this build and the default.

---

## 7. What was verified vs estimated

Verified in this session: every row of §1 with a citation; the BSRAM/FF/DSP
figures in §4.1's first table (tool run); the frozen PnR summary and its
date; the cache subproject's status as written in its own `TODO.md`.

Estimated: all effort figures, all footprints in §3.6, cache hit/miss
latency, the LUT deltas, the CoreMark/MHz and Fmax for a Linux SoC, the
64-bit-macro BSRAM saving.

External, confirmed by two sources: RV32 nommu in mainline since 6.4
(release summary + the merged series), working on 6.18 LTS (NEORV32 port).
KianV's license (ISC, read from `LICENSE.md`), its Sv32 SoC's architecture
(multicycle, 2 TLBs, I-cache only), and the Tang Nano 20K appearing only in
its nommu SoC's board list. Beresheet's architecture, TLB sizes, boot
layout and license (MIT), read from its repository at `6f940cd` (§4.5);
its clock and logic share are the author's figures and were not
reproduced.

External and only partly confirmed: Linux driver register layouts
(CLINT/PLIC/8250) — M8 takes them from the pinned 6.18 source; whether the
2024 nommu deprecation has advanced since 6.18; KianV's TLB sizes,
resources and Tang Nano 20K memory configuration (unpublished); SPI-flash
access from fabric.

---

## 8. Open questions

All questions of the first two reviews are answered: see §6, "Decisions of
2026-11-22". New ambiguities met during execution are resolved
conservatively and logged in `docs/linux_progress.md`, not asked.

---

## 9. External sources

- RISC-V nommu deprecation proposal and objections (2024):
  [LKML "riscv: deprecate CONFIG_MMU=n"](https://lkml.iu.edu/hypermail/linux/kernel/2402.3/02880.html),
  [follow-up](https://lkml.iu.edu/2403.3/04869.html)
- RV32 nommu support series (2023):
  [patchwork cover letter](https://patchwork.kernel.org/project/linux-riscv/cover/20230301002657.352637-1-Mr.Bossman075@gmail.com),
  [LKML v3](https://lkml.indiana.edu/2303.0/08098.html)
- K210 nommu, ~6 MiB usable: [LKML K230/K210 thread](https://lkml.iu.edu/hypermail/linux/kernel/2403.0/04909.html)
- RV32 nommu in mainline 6.4: [Linux 6.4 release summary](https://hardforum.com/threads/linux-6-4-release-main-changes-arm-risc-v-and-mips-architectures.2028947/),
  [v1 series incl. `rv32_nommu_virt_defconfig`](https://patchew.org/linux/20230119052642.1112171-1-Mr.Bossman075@gmail.com/)
- Vanilla nommu 6.18 LTS on an RV32IMAC soft core at 50 MHz:
  [see_neorv32_run_linux](https://github.com/14sea/see_neorv32_run_linux)
- KianV: [repository](https://github.com/splinedrive/kianRiscV),
  [LICENSE.md (ISC)](https://github.com/splinedrive/kianRiscV/blob/master/LICENSE.md),
  [Sv32 SoC README](https://github.com/splinedrive/kianRiscV/tree/master/linux_socs/kianv_mc_rv32ima_sv32),
  [Sv32 LICENSE.md](https://github.com/splinedrive/kianRiscV/blob/master/linux_socs/kianv_mc_rv32ima_sv32/LICENSE.md),
  [nommu "Harris mcycle" SoC README (lists tangNano20K)](https://github.com/splinedrive/kianRiscV/blob/master/linux_socs/kianv_harris_mcycle_edition/README.md),
  [tape-out write-up — HTTP 403, not read](https://www.crowdsupply.com/wafer-space/gf180mcu-run-2/updates/taping-out-kianv-a-linux-xv6-capable-risc-v-soc)
- Beresheet (Sv32 Linux + OpenSBI on a Tang Nano 20K, 2026):
  [repository](https://github.com/VladislavPerepelichnyi/Beresheet_core),
  [virtual-memory chapter](https://github.com/VladislavPerepelichnyi/Beresheet_core/blob/main/doc/arch/core/06-virtual-memory.md),
  [boot chapter](https://github.com/VladislavPerepelichnyi/Beresheet_core/blob/main/doc/arch/core/09-boot.md)
- OpenSBI: [upstream](https://github.com/riscv-software-src/opensbi)
- Tang Nano 20K Linux demos: [CNX Software](https://www.cnx-software.com/2023/05/22/25-sipeed-tang-nano-20k-fpga-board-can-simulate-a-risc-v-core-run-linux-retro-games/),
  [linux-on-litex-vexriscv](https://github.com/enjoy-digital/linux-on-litex-vexriscv)
  (its board PR mentions 32 MB SDRAM — inconsistent with this board's 8 MiB,
  unresolved: [litex-boards PR 31](https://github.com/litex-hub/litex-boards/pull/31))
- Fabric access to the Tang 20K SPI flash: [tang_20k_spi_flash](https://github.com/ArthurHeymans/tang_20k_spi_flash)
