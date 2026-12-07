# yarv32 T1: RV32 MMU Linux + OpenSBI on Spike (2026-12-04)

Transition plan step T1 (`yarv-uc/docs/linux_assessment.md` §6.5): software only,
no RTL. Nothing in `/home/giacomo/yarv-uc` was modified; `out/`, `soc/`, `spike/`
(the nommu build) are untouched.

**Result: OpenSBI 1.8.1 `fw_dynamic` (M) -> Linux 6.18.64 Sv32 (S) -> BusyBox
hush (U) reaches an interactive shell on Spike, with the board's boot layout,
`--priv=msu`, `--pmpregions=0` (no PMP), no F/D, no Sstc, and runs commands.**
The same images also boot on QEMU 11.0 `virt` with a CPU restricted to the core's
extensions (`pmp=false`, so the `pmp*` CSRs really trap there), and again with
`priv_spec=v1.10.0` (`mcountinhibit`, `menvcfg`, `stimecmp` illegal).

```
OpenSBI v1.8 ...
Boot HART Priv Version      : v1.12
Boot HART ISA Extensions    : zicntr,sdtrig
Boot HART PMP Count         : 0
...
[    0.000000] Machine model: yarv32 Linux SoC (Tang Nano 20K), Sv32
[    0.000585] Memory: 5332K/7168K available (915K kernel code, 77K rwdata, 132K rodata, 92K init, 51K bss, 1596K reserved, 0K cma-reserved)
[    0.001260] SBI misaligned access exception delegation ok
[    0.010655] Run /bin/sh as init process

BusyBox v1.38.0 (2026-12-04 21:01:08 CET) hush - the humble shell
Enter 'help' for a list of built-in commands.

/ # mount -t proc proc /proc; uname -a; cat /proc/meminfo; free; cat /proc/cpuinfo; ls /bin; echo SPIKE-MMU-DONE
Linux (none) 6.18.64 #1 Fri Dec  4 20:58:26 CET 2026 riscv32
MemTotal:           5852 kB
MemFree:            4668 kB
MemAvailable:       4228 kB
...
              total        used        free      shared  buff/cache   available
Mem:           5852         852        4660           0         340        4220
isa		: rv32imac_zicntr_zicsr_zifencei_zaamo_zalrsc_zca
mmu		: sv32
...
SPIKE-MMU-DONE
/ #
```
(full logs: `mmu/spike-run5.log` Spike, `mmu/qemu-run1.log` QEMU, `mmu/qemu-run-priv110.log`.)

## 1. How to build and run

```
./build-mmu.sh          # needs build.sh to have run once (verified Buildroot,
                        # kernel tarball, host cpio). ~2.5 h from scratch on this
                        # machine (toolchain dominates), minutes incrementally.
mmu/run-spike.sh        # interactive; extra args go to Spike (-l, --instructions=N)
mmu/run-qemu.sh         # interactive; Ctrl-A x quits
```

`build-mmu.sh`:
1. re-checks the kernel tarball's sha256, `make defconfig` from
   `br-config/yarv_rv32_mmu_defconfig` into **`out-mmu/`**, builds the musl
   toolchain + host dtc;
2. expands `br-config/linux-yarv-mmu.frag` with `allnoconfig
   KCONFIG_ALLCONFIG=` using that cross compiler, **fails if any fragment line did
   not survive**, and writes `br-config/linux-yarv-mmu.config`;
3. builds kernel, BusyBox, rootfs.cpio, OpenSBI;
4. runs `mmu/mkboot.sh`: layout checks, three DTBs, the handoff stub, the boot
   ELFs, `mmu/images/`.

Downloads: kernel 6.18.64 is the tarball `build.sh` verified against kernel.org's
signed `sha256sums.asc`; its hash is in `br-config/patches-mmu/linux/linux.hash`
and (same line) `linux-headers/linux-headers.hash`. musl 1.2.6, gcc 15.3.0,
binutils, BusyBox and OpenSBI are checked by Buildroot against its own `.hash`
files (`BR2_DOWNLOAD_FORCE_CHECK_HASHES=y`), the Buildroot tree itself being
PGP-verified by `build.sh`. **OpenSBI is pinned as a *custom* version 1.8.1 on
purpose**: for its "latest" choice Buildroot puts the tarball in
`BR_NO_CHECK_HASH_FOR` (`boot/opensbi/opensbi.mk`), i.e. skips the check. The
tarball (`dl/opensbi/opensbi-1.8.1.tar.gz`) was also checked by hand against
`boot/opensbi/opensbi.hash` (sha256 `fb1ae61a...321c6f`) before it was used.

## 2. What was built

| | |
|---|---|
| Buildroot | 2026.08.2, `O=out-mmu`, defconfig `br-config/yarv_rv32_mmu_defconfig` |
| Toolchain | internal, **musl 1.2.6**, gcc 15.3.0, rv32imac / ilp32 (soft-float via the existing `buildroot-soft-float-ilp32.patch`), `BR2_RISCV_USE_MMU=y` |
| Userspace | **static** BusyBox 1.38.0 (`BR2_STATIC_LIBS=y`: no libc.so in the rootfs), `br-config/busybox-yarv-mmu.config`, `rdinit=/bin/sh`, no init system |
| Kernel | 6.18.64, `CONFIG_MMU=y`, `ARCH_RV32I`, `RISCV_ISA_C`, no FPU, no SMP, `RISCV_SBI` + `RISCV_TIMER` (SBI timer, no CLINT driver), `SIFIVE_PLIC`, 8250 + OF + earlycon (+SBI earlycon), `RISCV_EMULATED_UNALIGNED_ACCESS`, `BINFMT_ELF`/`SCRIPT`, `BLK_DEV_INITRD` with **no decompressors** (external uncompressed cpio), `SLUB_TINY`, `CC_OPTIMIZE_FOR_SIZE`, `LOG_BUF_SHIFT=12`, no modules/net/block. **No built-in DTB** — the DT comes from OpenSBI in a1. Fragment `br-config/linux-yarv-mmu.frag`, expanded config `br-config/linux-yarv-mmu.config` |
| OpenSBI | 1.8.1, `PLATFORM=generic`, `PLATFORM_RISCV_ISA=rv32imac_zicsr_zifencei PLATFORM_RISCV_ABI=ilp32` (its own default is imafdc), `FW_TEXT_START=0x80700000`; also `fw_jump` (`FW_JUMP_ADDR=0x80000000`, `FW_JUMP_FDT_ADDR=0x806F0000`) as a fallback, unused |

**Why musl:** first choice, built and ran with no problem, nothing to record against
it. uClibc-ng was not tried.

## 3. Boot layout and handoff

| addr | content | size | limit |
|---|---|---|---|
| 0x8000_0000 | `Image` | 1 251 688 B file, **1 306 056 B in memory** (header `image_size`, incl. bss) | 4 MiB |
| 0x8040_0000 | `rootfs.cpio` (uncompressed) | 207 360 B (gzip -9: 135 615 B) | 3 MiB − 64 KiB |
| 0x806F_0000 | DTB | 1 715 B (SoC), 1 727 B (Spike/QEMU) | 64 KiB |
| 0x8070_0000 | `fw_dynamic.bin` | 270 384 B file; **runtime 317 KiB + 64 KiB** (see §5) | 1 MiB |

**The proposed layout fits as is, with large margins**; nothing was moved.
`mkboot.sh` checks every limit (kernel `image_size` from the Image header, not the
file size) and fails rather than move anything. `linux,initrd-start/-end` are in
the DT `/chosen` (end computed from the cpio size by `mkboot.sh`); the board loader
(T2) must either patch them or use the same fixed values.

Handoff = `fw_dynamic`, not `fw_jump`. The boot ELF (`mmu/boot-spike.elf`) contains
the four blobs at those addresses plus a 7-instruction stub that does exactly what
the T2 loader will do:
```
csrr a0, mhartid ; li a1, 0x806F0000 ; lla a2, fw_info ; fence.i ; li t0, 0x80700000 ; jr t0
fw_info: .word 0x4942534f /*OSBI*/, 2 /*version*/, 0x80000000 /*next_addr*/, 1 /*next_mode=S*/, 0 /*options*/, 0 /*boot_hart*/
```
On Spike the stub lives outside the 8 MiB in a 4 KiB "loader ROM" region
(`-m0x70000000:0x1000,0x80000000:0x800000`), like the board's boot ROM; Spike's own
boot ROM jumps to it. On QEMU (`-bios none`, generic loader with `cpu-num=0`) virt
has no free non-RAM region, so the QEMU ELF puts the stub at 0x806E_0000, in the
gap below the DTB; it is dead once it jumps. OpenSBI reported `Next Address
0x80000000, Next Arg1 0x806f0000, Next Mode S-mode`.

## 4. Device trees

`br-config/dts-mmu/yarv-mmu-soc.dts.in` + one device include per target
(`devices-{soc,spike,qemu}.dtsi`); `mkboot.sh` writes `mmu/yarv-mmu-{soc,spike,qemu}.dts`
and the DTBs. **Board DT = `mmu/yarv-mmu-soc.dts` / `mmu/images/yarv-mmu-soc.dtb`.**

Changes vs `yarv-uc/docs/linux_soc.dts` (full diff `mmu/linux_soc-to-yarv-mmu-soc.dts.diff`):
- `memory@80000000`, `reg = <0x80000000 0x00700000>` (was the M8 placeholder
  `memory@0`, 8 MiB). Only 7 MiB: the top MiB is OpenSBI's and **is not described
  at all**, because with no PMP nothing else keeps S-mode out of it.
- cpu: `mmu-type = "riscv,sv32"`. ISA strings unchanged
  (`rv32imac_zicsr_zifencei_zicntr`): **S and U are not DT ISA letters** (the
  binding allows none; OpenSBI and Linux take S/U from `misa`).
- `/chosen`: `bootargs = "earlycon console=ttyS0,115200 rdinit=/bin/sh"` (bare
  `earlycon` takes the UART from `stdout-path`, mmio32 from reg-io-width),
  `linux,initrd-start = <0x80400000>`, `linux,initrd-end`.
- comments only on CLINT ("used by OpenSBI only") and PLIC ("Linux in S-mode
  uses context 1"). CLINT, PLIC (both contexts `<11>, <9>`), UART, timebase
  50 MHz: unchanged.

Spike variant (diff `mmu/yarv-mmu-soc-to-spike.dts.diff`) — Spike hard-wires its
devices, same as the nommu Spike variant: CLINT 0x0200_0000/0xc000, PLIC
0x0c00_0000 ndev 31 (+`riscv,plic0`), UART reg-shift 0 / io-width 1 / 10 MHz /
size 0x100, timebase 10 MHz (Spike: mtime += 1 per 100 steps). Unlike the nommu
variant **the PLIC keeps both contexts** (`--priv=msu` creates M and S contexts,
M = 0, S = 1, as on the SoC). Compatible string changed. Nothing else.
QEMU variant: CLINT 0x0200_0000, PLIC 0x0c00_0000 ndev 95, UART source 10,
3.6864 MHz, timebase 10 MHz.

## 5. Measurements

| | |
|---|---|
| `fw_dynamic.bin` | 270 384 B |
| OpenSBI runtime footprint | "Firmware Size 317 KB", RW offset 0x40000, RW 61 KB, heap 37 KB (10 used), scratch 4 KiB. Domain regions **0x8070_0000–0x8073_FFFF (256 KiB, M: R/X)** + **0x8074_0000–0x8074_FFFF (64 KiB, M: R/W)**: 320 KiB of the 1 MiB. 0x8075_0000–0x807F_FFFF (704 KiB) is unused by anyone |
| `Image` | 1 251 688 B (1 306 056 B with bss); `Memory:` 915K code, 77K rwdata, 132K rodata, 92K init, 51K bss |
| initramfs | `rootfs.cpio` 207 360 B, `.gz` 135 615 B |
| DTB | 1 715 B (board), 1 727 B (Spike/QEMU) |
| kernel `Memory:` | **5332K/7168K available**, 1596K reserved |
| at the prompt (Spike) | **MemTotal 5852 kB, MemFree 4668 kB, MemAvailable 4228 kB**; `free`: used 852, buff/cache 340 |
| at the prompt (QEMU) | MemTotal 5852 kB, MemFree 4680 kB |
| nommu for comparison (NOTES.md §3) | MemTotal 6664 kB, MemFree 5340 kB at the prompt, in 8 MiB with no firmware |

So the MMU build costs 812 kB of MemTotal against nommu (6664 -> 5852 kB): the
1 MiB withheld for OpenSBI, partly offset by the initramfs being loaded
separately and freed after unpacking (188K), against a kernel slightly larger
than nommu's (915K code vs 862K).
**Cheap recovery available:** OpenSBI actually uses 320 KiB, so the memory node
could cover up to 0x8075_0000 (7.3 MiB) — or OpenSBI could move to +7.5 MiB with
512 KiB. Not done: it would change the planned layout, which is the T2 contract.

**Instruction counts on Spike** (bisected with `--instructions`, ±20 k; Spike
steps include steps idle in WFI), stdin closed:

| milestone | Spike steps |
|---|---|
| OpenSBI banner | 1 328 125 |
| `Linux version` | 4 726 562 |
| `Run /bin/sh` | 17 265 625 |
| `/ # ` prompt | **17 734 375** |

From a `-l` trace stopped at the prompt: **12 622 358 instructions actually
executed**, of which **3 887 267 in OpenSBI** (M, 0x807x_xxxx), 8 664 926 in the
kernel at its virtual addresses, 30 375 in U-mode, ~40 k kernel pre-MMU + stub. The
remaining ~5.1 M steps are WFI idle (the same tick-granular console-handoff wait
the nommu Spike notes describe). The nommu kernel executed ~8.0 M to the prompt;
the MMU kernel's own S-mode share (8.66 M) is comparable, the new cost is OpenSBI's
~3.9 M, mostly its banner/boot printing through the polled UART and FDT parsing.

Traps to the prompt: 7 illegal-instruction (OpenSBI probes, §6), 1 breakpoint
(OpenSBI semihosting probe), 1 misaligned load (the kernel's probe, delegated to S
via FWFT and emulated by Linux), 3 instruction / 3 load / 5 store page faults,
23 S-ecalls (SBI), 31 U-ecalls, 8 SEI (UART), 2 STI, 2 MTI.

## 6. What OpenSBI 1.8.1 and Linux 6.18 touch, and what tolerates a trap

Source: OpenSBI 1.8.1 (`lib/sbi/sbi_hart.c`, `firmware/fw_base.S`,
`lib/sbi/sbi_expected_trap.S`, `sbi_dbtr.c`, `sbi_pmu.c`, `sbi_fwft.c`,
`sbi_timer.c`, `sbi_hart_pmp.c`, `sbi_emulate_csr.c`), Linux 6.18.64 `arch/riscv`,
and the Spike trace above. "Core today" = `decode_stage.sv csr_addr_known()` on
yarv-uc `linux-mmu` @38b9285: mstatus, misa, mie, mtvec, mscratch, mepc, mcause,
mtval, mip, mcycle[h], minstret[h], cycle/time/instret[h], **mcounteren (0x306),
mstatush (0x310)**, mvendorid/marchid/mimpid/mhartid/mconfigptr, tselect/tdata1-3.

### 6.1 OpenSBI accesses that are NOT guarded — a trap here is fatal

A trap before `mtvec` is set lands in `_start_hang`; after, `sbi_trap_error` hangs.

| CSR / instr | where | core today | note |
|---|---|---|---|
| `mstatush` (`csrc`, CLEAR_MDT) | `fw_base.S`: at entry, at warm init, **and at every trap entry** (RV32 only) | yes (reads 0) | must never trap; read-0/ignore-writes is enough |
| mstatus, mepc, mcause, mtval, mtvec, mscratch, mhartid, mie | entry, trap path | yes | `mtvec` direct mode with arbitrary 4-byte-aligned bases: OpenSBI swaps it with `csrrw` around every probe |
| `misa` | many | yes | **must report S and U.** `S` gates `mideleg`/`medeleg`, `satp`, `scounteren`, the switch to S; with S absent OpenSBI refuses `next_mode = S` |
| `mip` | timer (`csrc/csrs mip, STIP`), IPI (SSIP) | yes (M bits) | STIP and SSIP writable from M. **SEIP: a CSRRS/CSRRC on `mip` must use only the software-writable SEIP bit for its read** (priv spec §3.1.9), see §7.2 |
| `mideleg` | init | **no** | SSIP, STIP, SEIP |
| `medeleg` | init, FWFT | **no** | bits 0, 3, 8, 12, 13, 15 (generic platform: "Platform Features: medeleg" = page faults delegated), 4 and 6 when Linux asks for misaligned delegation (it does) |
| `satp` | init (`csrw satp, 0` if misa.S), mode switch | **no** | |
| `stvec`, `sscratch`, `sie` | mode switch | **no** | |
| `stval`, `sepc`, `scause`, `stvec` | trap redirect to S | **no** | |
| `scounteren` | init, **if** `mcounteren` read OK and misa.S | **no** | the core already decodes `mcounteren`, so **adding misa.S without `scounteren` would crash OpenSBI** |
| `mcounteren` | init, if its probe read OK | yes | write -1; must be **writable** (TM/CY/IR) or S/U `rdtime` traps to M and is emulated, see 6.3 |
| `mcountinhibit` | init, if its probe read OK (→ priv 1.11) | no | fine to leave out |
| `menvcfg` **and `menvcfgh`** | init, `csr_read64/write64`, if `menvcfg` probe read OK (→ priv 1.12) | no | on RV32 64-bit access = both halves: **implementing `menvcfg` without `menvcfgh` is fatal**. Recommendation: leave both out (priv 1.10/1.11) — verified, see 6.4 |
| `mcycle[h]`, `minstret[h]` | emulation of `cycle`/`instret` reads from S/U that trapped | yes | |
| `mret`, precise illegal-instruction trap with `mepc` = the CSR instruction | `__sbi_expected_trap` does `mepc += 4` | yes | it also clears `mstatus.MPRV` |
| `ebreak` (32-bit) after `slli x0,x0,0x1f`, under a temporary `mtvec` | semihosting probe | yes | must trap with cause 3 and `mepc` = the ebreak (seen once in the trace) |
| `mstatus.MPRV` (+MXR, SUM) loads/stores | misaligned emulation (`sbi_misaligned_ldst`), `sbi_get_insn` | **no** | needed only if Linux does not take misaligned delegation; 6.18 does (FWFT), so on this boot OpenSBI emulated none. Still needed for T3 per the plan |
| `sfence.vma` | `sbi_tlb` remote fence (local on 1 hart) | no | |

### 6.2 OpenSBI probes — trap tolerated (`csr_read_allowed`/`csr_write_allowed`)

Each is executed under a temporary `mtvec = __sbi_expected_trap`; an
illegal-instruction trap just records "absent".

| probe | outcome if it traps | seen trapping on Spike |
|---|---|---|
| `pmpcfg0` write, then `pmpaddr0..63` | **PMP count 0; `sbi_hart_pmp_configure` returns early**, no domain enforcement, boot continues | yes (`csrw pmpcfg0`) |
| `mhpmcounter3..31` (write 1, read back) | no HPM; `mhpmevent*` then never touched | no (Spike: read-only 0, also "absent") |
| `mcounteren` read | priv version unknown (< 1.10); `mcounteren`/`scounteren` then never written | no |
| `mcountinhibit` read | priv 1.10 | no |
| `menvcfg` read | priv ≤ 1.11; `menvcfg[h]` never touched | no |
| `scountovf` (priv ≥ 1.11) | no Sscofpmf | yes |
| `mtopi` | no Smaia | yes |
| `stimecmp` (priv ≥ 1.12) | **no Sstc** → timer via CLINT `mtimecmp` + `mip.STIP` injection | yes |
| `mstateen0`, `sstateen0` (≥ 1.12) | no Smstateen/Ssstateen | yes, yes |
| `mcyclecfg` (≥ 1.12) | no Smcntrpmf | yes |
| `tselect` (+ `tinfo`, `tdata1`) | `tselect` OK → Sdtrig "detected"; then writes `tselect`, reads `tinfo` (trap tolerated), reads `tdata1`: type 0 → **0 triggers**. Core today: tselect/tdata1 read 0, tinfo (0x7a4) traps → exactly that | — |
| `cycle`, `time`, `instret` (M-mode reads) | Zicntr not reported; reads from S/U then emulated | no |

Not accessed at all by OpenSBI 1.8.1 on this hart: **`mconfigptr`**, **`mseccfg`**
(only with Smepmp declared in the DT, or Zkr), `mnstatus`/Smrnmi CSRs, `mtval2`/
`mtinst`/`hstatus` & co (only with misa.H), `fcsr`/F registers (only with misa.F/D),
`mhpmevent*` (only if HPM counters were detected). The PMU paths that read
`mcountinhibit` unguarded (`sbi_pmu.c` counter start/stop) are reached only
through SBI PMU calls, which this kernel does not make (`RISCV_PMU_SBI` off).

### 6.3 Linux 6.18 (S-mode) at boot

| | note |
|---|---|
| `sstatus` (SIE, SPP, SPIE, SUM, FS writes ignored), `sie`, `sip` (`csrw sip, 0`), `stvec`, `sscratch`, `sepc`, `scause`, `stval` | all required |
| `satp` + `sfence.vma` | Sv32. **ASID probing: `asids_init()` writes all-ones into `satp.ASID`, reads it back, and with ≥ 1 bit enables the ASID allocator and stops flushing the TLB on context switch** (Spike: "ASID allocator using 9 bits"). See §7.1 |
| `time`/`timeh` | `riscv_clocksource`, `sched_clock`, `get_cycles`, vDSO (U-mode `rdtime`). Direct if the CSR exists and `mcounteren.TM` (S) / `scounteren.TM` (U, OpenSBI sets 0x2) are 1; **otherwise illegal → M → OpenSBI emulates from the CLINT `mtime`** (`sbi_emulate_csr.c`): correct but one trap per read |
| `sret`, `wfi` (S, `mstatus.TW = 0`), `fence.i`, `sfence.vma`, `sfence.vma x0, asid` | |
| SBI calls (ecall from S) | base, TIME (`set_timer` — no Sstc), RFENCE, DBCN, FWFT (`MISALIGNED_EXC_DELEG` → medeleg bits 4/6), HSM probe |
| misaligned load (`check_unaligned_access_emulated`, `lw a5,1(a5)`) | trapped, delegated to S, emulated by Linux: "SBI misaligned access exception delegation ok" |
| not touched | `senvcfg` (only with Zicbom/Zicboz), `stimecmp` (only with Sstc), `scounteren` (only the PMU driver), pointer-masking `envcfg` (64-bit only), any `h*`/`vs*` |

### 6.4 Evidence that the trap paths work

- Spike `--pmpregions=0` makes every `pmp*` access illegal (`csrs.cc`
  `pmpaddr_csr_t::verify_permissions`): OpenSBI took the trap and reported
  `PMP Count 0`.
- QEMU `pmp=false`: same, booted to the shell.
- **QEMU `priv_spec=v1.10.0`** (`mcountinhibit`, `menvcfg[h]`, `stimecmp` illegal):
  `Boot HART Priv Version v1.10`, booted to the shell (`mmu/qemu-run-priv110.log`).
  That is the configuration recommended for the core: `mcounteren` + `scounteren`,
  no `mcountinhibit`, no `menvcfg`.

## 7. What the RTL must provide that the plan did not list

1. **`satp.ASID` must be hardwired to 0 (ASIDLEN = 0), or the TLB must honour
   ASIDs.** §6.5 T5 says "ASID stored and ignored". Storing it is the dangerous
   half: Linux probes the ASID width by writing all-ones and reading back, and with
   any bits present it switches `satp` between processes *without* flushing, relying
   on the ASID tag. A TLB that ignores a stored ASID would then serve the previous
   process's translations — silent memory corruption after the first fork/exec, and
   not visible in any single-process test. With ASID reading 0, Linux prints "ASID
   allocator disabled (0 bits)" and uses `set_mm_noasid()` (switch + full local
   flush) — exactly the global-flush TLB the plan describes.
2. **`mip.SEIP` read-modify-write semantics.** `mip.SEIP` = PLIC S-context line OR a
   software-writable bit, and CSRRS/CSRRC must read only the software bit (priv spec
   §3.1.9). OpenSBI does `csrc mip, STIP` / `csrs mip, STIP` on every timer event;
   if the RMW reads the OR, the first timer event that coincides with a pending
   UART interrupt latches SEIP forever. **This exact bug is in the in-tree Spike**
   (§8) and produces an interrupt storm; the RTL must not copy it.
3. **`scounteren` must exist as soon as `misa.S` is set**, because the core already
   implements `mcounteren` (OpenSBI then writes `scounteren` unguarded).
4. **`mcounteren` should be writable** (at least TM; CY/IR too): otherwise every
   S/U `rdtime` (clocksource, sched_clock, vDSO) is an illegal-instruction trap +
   OpenSBI emulation.
5. **On RV32, `menvcfg` implies `menvcfgh`** — or leave both out (recommended).
6. **`mstatush` must stay non-trapping** (it is read on every OpenSBI trap entry).
7. Precise `ebreak` in M-mode (semihosting probe) and precise illegal-CSR traps
   with `mepc` = the CSR instruction (OpenSBI resumes at `mepc + 4`; CSR
   instructions are always 32-bit, so that is correct).
8. `tinfo` (0x7a4) may trap; `tselect`/`tdata1` reading 0 gives zero triggers.
   Fine as is.
9. Misaligned accesses: Linux 6.18 asks for and gets delegation of causes 4/6
   (FWFT), so **the kernel, not OpenSBI, emulates them** — `medeleg` bits 4 and 6
   must be writable. MPRV is still needed for OpenSBI's fallback path and for
   `sbi_get_insn`, as T3 already plans.

## 8. Problems met and fixes

1. **Missing hash for `linux-headers`.** With `BR2_KERNEL_HEADERS_AS_KERNEL` the
   headers package downloads the same tarball but looks for its own
   `linux-headers/linux-headers.hash`. Added (same verified line).
2. **Fragment lines that cannot apply** — caught by the new check in
   `build-mmu.sh`: `EARLY_PRINTK` (no such symbol on riscv; the nommu fragment
   carries it too, silently), `INITRAMFS_COMPRESSION_NONE` (exists only with a
   built-in `INITRAMFS_SOURCE`), `RISCV_APLIC`/`RISCV_IMSIC` off (selected by
   `arch/riscv/Kconfig`). Removed, with a note in the fragment.
3. **No shell prompt: hush ran non-interactively.** The kernel reached `Run
   /bin/sh`, BusyBox started and blocked in `read()` without printing anything: it
   never issued `ioctl(TCGETS)`. Cause: **`br-config/busybox-yarv.config` has every
   `HUSH_*` option off**; the nommu build only worked because Buildroot's
   `busybox.mk` turns hush's features on for `!MMU`. Fix: new
   `br-config/busybox-yarv-mmu.config` = the nommu build's *effective* config
   (`out/build/busybox-1.38.0/.config`) minus `CONFIG_NOMMU`, so both builds have
   the same applets. Found by symbolising the trace (`vmlinux` + the Spike `-l` log).
4. **Spike: only the first typed line is ever received** (the shell answers it,
   then never sees more input). Trace: right after a `csrc mip` in OpenSBI's timer
   path, executed while the UART's RX interrupt was pending, the hart enters an
   **endless S-external-interrupt storm** — `plic_handle_irq` claims and gets 0,
   SEIP stays set. Cause: Spike 1.1.1-dev `mip_csr_t::write_with_mask` sends any
   SEIP write to `mvip.SEIP` and `read()` returns line OR `mvip.SEIP`, so a CSRRC
   that reads the PLIC-driven 1 writes it back into the software bit. That is a
   Spike bug (priv §3.1.9), and the nommu build never hit it because it never
   touches `mip` this way in M-mode. QEMU implements it correctly and takes any
   number of typed lines. **Workaround on Spike: give the whole session as one
   line** (`mmu/spike-run5.log`). Not fixed in Spike, since Spike lives in the
   yarv-uc tree (read-only for this step). It is item 2 of §7 for the RTL.
5. Spike console input typed before the 8250 driver opens the tty is lost (same as
   nommu): type after the prompt, about 20 s of wall time after start.

## 9. Files

- `build-mmu.sh` — full reproducible build
- `br-config/yarv_rv32_mmu_defconfig`, `br-config/linux-yarv-mmu.frag`,
  `br-config/linux-yarv-mmu.config` (generated), `br-config/busybox-yarv-mmu.config`,
  `br-config/patches-mmu/{linux,linux-headers}/*.hash`,
  `br-config/dts-mmu/` (DT template + per-target device includes)
- `mmu/mkboot.sh`, `mmu/run-spike.sh`, `mmu/run-qemu.sh`
- `mmu/images/` — `Image`, `fw_dynamic.bin`, `fw_jump.bin`, `rootfs.cpio`,
  `rootfs.cpio.gz`, `yarv-mmu-{soc,spike,qemu}.dtb` (**the set for the board**:
  Image, rootfs.cpio, yarv-mmu-soc.dtb, fw_dynamic.bin)
- `mmu/yarv-mmu-*.dts`, `mmu/boot-{spike,qemu,soc}.elf`, `mmu/stub.S`,
  `mmu/linux_soc-to-yarv-mmu-soc.dts.diff`, `mmu/yarv-mmu-soc-to-{spike,qemu}.dts.diff`
- logs: `mmu/build{1,2,3,4}.log`, `mmu/spike-run{1..7}.log` (5 = full session,
  6/7 = the lost-input diagnosis), `mmu/qemu-run1.log`, `mmu/qemu-run-priv110.log`
- `out-mmu/` (Buildroot output; `out-mmu/build/linux-6.18.64/vmlinux` for symbols),
  `src/linux-6.18.64-mmucfg/` (config-expansion tree), `src/opensbi-ref/`
  (unpacked verified OpenSBI source used for §6), `dl/opensbi/`
