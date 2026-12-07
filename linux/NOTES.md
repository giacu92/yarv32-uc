# yarv32 M10 de-risk: RV32 nommu Linux on an emulator

Worker C, 2026-11-22. Nothing in `/home/giacomo/yarv-uc` was touched. All tools are
user-local under `/home/giacomo/yarv-linux`.

## 1. Is RV32 nommu still supported in 6.18 LTS?

Source: `linux-6.18.64` (longterm per kernel.org releases.json, 2026-11-22).

- `arch/riscv/Kconfig`:
  ```
  config MMU
  	bool "MMU-based Paged Memory Management Support"
  	default y
  	help
  	  Select if you want MMU-based virtualised addressing space
  	  support by paged memory management. If unsure, say 'Y'.
  ```
  `MMU` is a plain user-visible bool with no `depends on 64BIT`. Nothing in
  `arch/riscv/Kconfig*` marks NOMMU as deprecated: the only "deprecated" hits
  are `RISCV_SBI_V01` and the `riscv,isa` DT property. **So the 2024
  deprecation proposal has not landed as of 6.18.64.**
- `config RISCV_M_MODE` — `depends on !MMU`, `default y`: "Build a kernel that
  runs in machine mode". M-mode `select`s `CLINT_TIMER` (line 96).
- `!MMU` selects `BINFMT_FLAT_NO_DATA_START_OFFSET`, `RELOCATABLE` (unless
  `PHYS_RAM_BASE_FIXED`) and `UACCESS_MEMCPY`.
- **Defconfig:** 6.18 has no `rv32_nommu_virt_defconfig`.
  `arch/riscv/configs/` holds `defconfig`, `nommu_virt_defconfig` (64-bit),
  `nommu_k210_defconfig`, `nommu_k210_sdcard_defconfig`, and the fragments
  `32-bit.config` / `64-bit.config`. A 32-bit nommu kernel is
  `nommu_virt_defconfig` + `32-bit.config`, or the Buildroot fragment below.
- **Misaligned accesses:** `kernel/Makefile` builds `traps_misaligned.o` under
  `CONFIG_RISCV_MISALIGNED`. The "Unaligned Accesses Support" choice
  (`RISCV_PROBE_UNALIGNED_ACCESS` default, or `RISCV_EMULATED_UNALIGNED_ACCESS`)
  selects `RISCV_SCALAR_MISALIGNED`, which emulates trapping scalar
  loads/stores. This kernel sets `RISCV_EMULATED_UNALIGNED_ACCESS=y`, which is
  right for a core that traps every misaligned access (cause 4/6).

## 2. Toolchain

- Local `~/_toolchains/riscv32-ilp32d--glibc--stable-2025.08-1` (GCC 14.3.0)
  is **unsuitable for userspace**, for three reasons:
  - glibc has no nommu support (it needs `fork`/`mmap`-backed loaders);
  - its ABI is `ilp32d`, which assumes F/D registers the core does not have;
  - it links ELF executables, while a nommu kernel needs FLAT (or FDPIC)
    binaries.
  It could compile the kernel itself (kbuild forces `-mabi=ilp32` and
  `-nostdlib`), but there is no reason to mix toolchains.
- **Used:** Buildroot 2026.08.2 (latest stable, released 2026-11-17)
  internal toolchain: uClibc-ng, `BR2_BINFMT_FLAT`, rv32imac / ilp32.
  Buildroot ships `configs/qemu_riscv32_nommu_virt_defconfig` (kernel 6.18.7,
  `board/qemu/riscv32-virt/linux-nommu.config`); it is the base of
  `br-config/yarv_rv32_nommu_defconfig`.

## Build problems met

- The machine had no host `cpio`, which Buildroot requires. GNU cpio 2.15 was
  built into `tools/` (signature verified against the GNU keyring).
- Buildroot refuses a PATH containing spaces. WSL inherits
  `/mnt/c/Program Files/...` entries, so the build uses a clean PATH
  (`build.sh` sets it).
- Kernel 6.18.64 is not one of Buildroot's hashed versions. Its tarball was
  verified against kernel.org's signed `sha256sums.asc`, copied into the
  Buildroot `dl/` directory, and its hash added to
  `br-config/patches/linux/linux.hash`.

## 3. M10 on QEMU: shell prompt in 8 MiB (2026-11-27)

**Result: BusyBox hush prompt, interactive, in 8 MiB, with 5.3 MiB free.**
`boot-icount-8M.log` is the log (`./boot.py`).

| | before (2026-11-22) | now |
|---|---|---|
| `Image` (incl. initramfs) | ~3.5 MB | **1 835 244 B** (1.75 MiB) |
| initramfs (`rootfs.cpio`, uncompressed, built in) | ~800 KB | **224 256 B** |
| `/bin/busybox` (static FLAT, 11 applets + hush) | 610 KB alloc | **198 764 B** |
| kernel `Memory:` line | 1534K code, 855K rwdata, 796K init | 862K code, 369K rwdata, 129K rodata, 426K init (freed), 37K bss |
| MemTotal / free at init | managed 5260 kB / 1352 kB free | **6664 kB / 5340 kB free** |
| outcome | `binfmt_flat ... errno -12`, panic | shell |

At the prompt (`/proc/meminfo`): **MemTotal 6664 kB, MemFree 5340 kB,
MemAvailable 4876 kB**; `MmapCopy` 484 kB is the shell's own FLAT copy
(text + data + bss + 16 KiB stack + heap). With three more processes alive
(`sh -c 'sh -c "ps; cat /proc/meminfo"'`): MemFree 4784 kB, MmapCopy 988 kB,
i.e. ~250 kB per extra busybox process. Commands verified: `mount`, `free`,
`cat /proc/meminfo`, `ls`, `ls -l`, `echo`, `uname -a`, `cat /proc/cpuinfo`,
`ps`, nested `sh -c`, `dmesg`.

### Instruction count to the prompt

`-icount shift=0`: 1 ns of guest time per instruction, so printk timestamps
count instructions (1 us = 1000 instructions). `/proc/uptime` (10 ms) is too
coarse, so `boot.py` types, while the CPU is still loading `/bin/sh`,
`mount -t devtmpfs dev /dev; echo M1 >/dev/kmsg; echo M2 >/dev/kmsg; mount -t
proc proc /proc; echo M3 >/dev/kmsg` -- hush finds it pending when it prints
the prompt, so no idle time enters. `echo` is a builtin; M3-M2 is the cost of
one `mount` fork+exec, which is subtracted from M1.

| run | Run /bin/sh | M1 | M2 | M3 | prompt = M1-(M3-M2) |
|---|---|---|---|---|---|
| 1 | 10.901 ms | 12.662 | 12.692 | 13.098 | 12.256 ms |
| 2 | 10.960 | 12.722 | 12.752 | 13.158 | 12.316 |
| 3 | 10.923 | 12.684 | 12.714 | 13.120 | 12.278 |

**Reset to shell prompt ~= 12.3 M instructions** (kernel to `Run /bin/sh`
10.9 M, BusyBox load + hush start 1.4 M); run-to-run spread 0.5%.
On a 50 MHz core: CPI 1.0 -> 0.25 s, CPI 2.0 -> 0.49 s, CPI 3.0 -> 0.74 s.
The SoC measured CPI 2.08 on CoreMark from SDRAM (M5), and kernel code is
more memory-bound than CoreMark, so **expect ~0.5-1 s of execution**. That
excludes loading the 1.75 MiB Image: ~160 s over 115200-baud UART, about a
second from SPI flash. Caveats: QEMU completes misaligned accesses in
"hardware", so the kernel's misaligned-trap emulation costs nothing here;
on the SoC every misaligned access is a trap + emulation.

### Device tree: built in, two variants, one config

`CONFIG_BUILTIN_DTB=y`; the kernel ignores the DTB QEMU passes in a1, **so
QEMU's `-append` is ignored too -- bootargs live in the DT `/chosen`.**
Sources: `br-config/dts/yarv-qemu.dts` and `br-config/dts/yarv-soc.dts`,
put into the kernel tree by `br-config/patches/linux/0001-yarv-dts.patch`
(regenerate with `br-config/dts/mkpatch.sh` after editing a .dts) as
`arch/riscv/boot/dts/yarv/`. Both DTBs are always built;
`CONFIG_BUILTIN_DTB_NAME` (`yarv/yarv-qemu` or `yarv/yarv-soc`) picks the
one linked in. `out/images/Image` = QEMU; `soc/Image` = SoC, built by
`./build-soc-image.sh`; the two `.config`s differ in that one line only
(checked with diff).

QEMU 'virt' cannot be remapped, so the QEMU DT describes QEMU:

| | QEMU virt (`yarv-qemu.dts`) | yarv32 SoC (`yarv-soc.dts`) |
|---|---|---|
| RAM | 0x8000_0000, 8 MiB | 0x8000_0000, 8 MiB (aliases SDRAM 0, D21) |
| CLINT | 0x0200_0000 | 0x1001_0000 (64 KiB) |
| PLIC | 0x0c00_0000, ndev 95 | 0x1040_0000 (4 MiB), ndev 15 |
| 16550 | 0x1000_0000, reg-shift 0, io-width 1, 3.6864 MHz | 0x1000_0000, reg-shift 2, io-width 4, 50 MHz |
| UART PLIC source | 10 | 1 |
| timebase | 10 MHz | 50 MHz |
| poweroff | sifive,test0 @0x10_0000 + syscon-poweroff | none |

bootargs: `earlycon console=ttyS0[,115200] rdinit=/bin/sh`. Bare `earlycon`
takes the UART from `stdout-path` and honours reg-shift/reg-io-width, so the
SoC gets `uart8250,mmio32` without spelling it.

**DT offsets check against the SoC** (yarv-uc `linux-soc` @6eb5c9c:
`rv32_pkg.sv` LINUX-BRANCH PERIPHERAL MAP, `sim/soc/sim_soc.sv`, `clint.sv`,
`axi4_lite_plic_sifive.sv`, `axi4_lite_uart16550.sv`) against the 6.18.64
drivers:
- CLINT: RTL msip +0x0, mtimecmp +0x4000/+0x4004, mtime +0xBFF8/+0xBFFC;
  `timer-clint.c` CLINT_IPI_OFF 0, CLINT_TIMER_CMP_OFF 0x4000,
  CLINT_TIMER_VAL_OFF 0xbff8, matches `sifive,clint0` and `riscv,clint0`.
  **Match.** mtime += 1 per core clock -> timebase 50 MHz.
- PLIC: RTL priority +4*id, pending +0x1000, enable +0x2000+0x80*ctx,
  threshold/claim +0x200000+0x1000*ctx (+0/+4), 16 sources (id 0 reserved),
  2 contexts (0 = M -> meip, 1 = S -> unconnected); `irq-sifive-plic.c`
  PRIORITY_BASE 0 / PER_ID 4, CONTEXT_ENABLE_BASE 0x2000 / SIZE 0x80,
  CONTEXT_BASE 0x200000 / SIZE 0x1000, CLAIM +4. **Match.** ndev 15. The
  driver uses context 0 (parent hwirq 11 = RV_IRQ_EXT in M-mode) and, for
  context 1 (hwirq 9), only clears its enable bits. UART is source 1
  (`PLIC_SRC_UART`); SPI 3 and GPIO 4 are not described (own register maps).
- UART: RTL registers at 4*i, data in [7:0], 50 MHz clock divided by 16*DL
  -> `reg-shift = 2`, `reg-io-width = 4`, `clock-frequency = 50000000`;
  `8250_of` then uses UPIO_MEM32 and DL = 27 at 115200. **Match.**
- RAM: 0x8000_0000 + 8 MiB, per D21 (the cache decodes addr[23:0]).
  `docs/linux_soc.dts` in yarv-uc still has the M8 placeholder `memory@0`;
  `yarv-soc.dts` here is that file with the memory node fixed and bootargs
  added. Its PLIC/CLINT/UART nodes are unchanged.

### Files for the SoC run

- `soc/Image` (1 835 244 B, raw binary, initramfs inside) -- load at
  **0x8000_0000**, entry **0x8000_0000** (Image offset 0 is `_start`),
  M-mode, interrupts off, a0 = 0 (hart id), a1 = don't care (built-in DTB).
  `soc/vmlinux` for symbols (linked at 0, RELOCATABLE: the kernel relocates
  itself to where it was loaded; footprint incl. bss 0x1ca798 = 1.79 MiB).
- `soc/yarv-soc.dtb` (same DTB that is inside the Image; for Spike/reference)
  and its source `br-config/dts/yarv-soc.dts`. Command line: from the DT,
  `earlycon console=ttyS0,115200 rdinit=/bin/sh`.
- `soc/kernel.config`.

### What the SoC must provide that QEMU gave for free

- **fence.i must make the I-cache see D-side writes (M7).** binfmt_flat
  copies busybox's text into RAM with stores and then runs `fence.i`
  (`flush_icache_user_range`). On the SoC today `fencei_ack_i` is tied to 1
  and the D-cache is write-back: the first `exec` of `/bin/sh` can fetch
  stale lines. Same for the boot loader writing the Image. QEMU has no caches.
- **Misaligned load/store traps (mcause 4/6) are emulated by the kernel**
  (`RISCV_EMULATED_UNALIGNED_ACCESS`), never exercised under QEMU, which
  performs misaligned accesses natively. First real test is the SoC.
- **timebase-frequency = the mtime tick = the core clock (50 MHz).** Change
  the clock and both `timebase-frequency` and the UART `clock-frequency`
  must change in `yarv-soc.dts`.
- **mtimecmp is written as two 32-bit stores, low then high**
  (`io-64-nonatomic-lo-hi`); a transient early MTIP between them is a
  spurious timer interrupt the kernel tolerates. mtime is read hi/lo/hi.
- **UART**: 32-bit accesses only, 16 x DL bit time, LSR.THRE/TEMT and the
  THRE-on-IIR-read behaviour the 8250 autoconfig and console poll on.
- **Illegal CSR traps**: M-mode `head.S` writes `pmpaddr0`/`pmpcfg0` under a
  temporary mtvec and expects an illegal-instruction trap if PMP is absent
  (the SoC traps unimplemented CSRs since M1, which is what it needs).
- No SBI and no firmware: none needed in M-mode. No poweroff device (QEMU's
  sifive,test0 is only in the QEMU DT); `poweroff` is not in the BusyBox
  build anyway.

### Config changes in this step

Kernel (`br-config/linux-yarv-nommu.frag`, expanded with
`make allnoconfig KCONFIG_ALLCONFIG=linux-yarv-nommu.frag` into
`br-config/linux-yarv-nommu.config`): the allnoconfig-based trim from the
2026-11-27 morning session (no net/block/modules/sysvipc, no BUG,
`CC_OPTIMIZE_FOR_SIZE`, `LOG_BUF_SHIFT=12` -- the log buffer was 128 KiB +
400 KiB of metadata, now 4 KiB + 12.5 KiB -- `INITRAMFS_COMPRESSION_NONE`,
no RD_* decompressors) was never booted before; this step added
`BUILTIN_DTB=y`, `BUILTIN_DTB_NAME="yarv/yarv-qemu"`, `SLUB_TINY=y`.
(`RISCV_APLIC`/`RISCV_IMSIC` cannot be dropped: `arch/riscv/Kconfig:216`
selects them.) The initramfs is unpacked from `__initramfs_start` into
rootfs and the init section, which holds it, is freed (`Freeing unused
kernel image (initmem) memory: 424K`), so it is not kept twice.

BusyBox (`br-config/busybox-yarv.config`): `CONFIG_LFS=y` -- the trimmed
config had it off, and with Buildroot's `_FILE_OFFSET_BITS=64` that fails to
compile (`BUG_off_t_size_is_misdetected`). Applets: cat, dmesg, echo, ls,
mkdir, mount, ps, true, uname, free, uptime, hush as sh. No grep/head/tail.

Buildroot (`br-config/yarv_rv32_nommu_defconfig`):
`BR2_ROOTFS_POST_BUILD_SCRIPT=br-config/post-build.sh`, which sets
BusyBox's FLAT stack to 16 KiB with `flthdr -s 16384` (elf2flt default is
4 KiB; with no MMU an overflow silently corrupts the process).

`boot.py`: no `-append` (ignored with a built-in DT), kmsg-marker icount
measurement, more commands, exits on `BOOTPY-DONE`.

Build problem met: a clean rebuild had been started and was killed; it was
rerun (`build4.log`), failed on the BusyBox LFS error, and was finished
after the fix (`build5.log`, `build6.log`).
