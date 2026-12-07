# M10 on Spike: yarv nommu kernel boots to an interactive shell (2026-11-27)

**Result: boots to the BusyBox hush prompt and answers typed commands**, first
attempt, no kernel or Spike changes beyond moving the devices in the built-in DT.
Logs: `run1.log` (boot to prompt), `run2.log` / `run5.log` (typed commands:
`mount`, `ls -l /bin`, `ps`, `uname -a`, `free`, `cat /proc/meminfo`,
`cat /proc/cpuinfo`, nested `sh -c`, `dmesg`; all answered).

## Command line

```
./build-spike-image.sh      # kernel + Image.elf (nice -n 10, -j8; incremental, ~1 min)
./run-spike.sh              # = spike --isa=rv32imac_zicsr_zifencei --priv=mu \
                            #         -m0x80000000:0x800000 Image.elf
```

Spike: `/home/giacomo/yarv-uc/sim/cosim/riscv-isa-sim-install/bin/spike`
(1.1.1-dev @38c2a30, unmodified apart from `build_spike.sh`'s two relocations,
debug module -> 0x10_0000 and boot ROM -> 0x20_0000; neither touches 0x8000_0000
or the device range). The ROM sets a0 = mhartid, a1 = Spike's own DTB (ignored:
built-in DTB) and jumps to the ELF entry. The warning
`tohost and fromhost symbols not in ELF` is harmless (no htif needed; console is
the ns16550). Ctrl-C drops into Spike's debug prompt; `q` quits.

`Image.elf` is the raw `Image` wrapped in an ELF (`objcopy -I binary` + `ld -N
-Ttext=0x80000000 -e 0x80000000`; byte-identical payload, verified with `cmp`).
`vmlinux` cannot be used directly: it is linked at 0 (RELOCATABLE) and Spike
has no memory there. `--kernel=` would also work only with a dummy target and
puts the image at DRAM+0x40_0000 on RV32.

## What changed vs the SoC build

Config: one line (`diff ../soc/kernel.config kernel.config`):
`CONFIG_BUILTIN_DTB_NAME="yarv/yarv-soc"` -> `"yarv/yarv-spike"`. Same initramfs
(`out/images/rootfs.cpio`, read only), same everything else. Built in
`spike/linux`, a copy of `out/build/linux-6.18.64`, so `out/` and `soc/` are
untouched. DT source `yarv-spike.dts` (diff vs SoC: `yarv-soc-to-spike.dts.diff`):

| | SoC | Spike |
|---|---|---|
| CLINT | 0x1001_0000 / 64 KiB | **0x0200_0000 / 0xc000** (same offsets) |
| PLIC | 0x1040_0000, ndev 15, contexts `<11>, <9>` | **0x0c00_0000, ndev 31, only `<&intc 11>`** |
| 16550 | 0x1000_0000, reg-shift 2, io-width 4, 50 MHz | 0x1000_0000, **reg-shift 0, io-width 1, 10 MHz**, size 0x100 |
| UART PLIC source | 1 | 1 |
| timebase | 50 MHz | **10 MHz** (Spike: mtime += 1 per 100 instructions) |
| RAM, cpu node, bootargs | 0x8000_0000 + 8 MiB, rv32imac..., `earlycon console=ttyS0,115200 rdinit=/bin/sh` | unchanged |

The PLIC context list matters: with `--priv=mu` Spike instantiates only the M
context, and the driver writes the enable bits of every listed context, so a
listed S context (`9`) would be an access past the last context.

## How far / instruction counts (deterministic, stdin = /dev/null)

Bisected with `--instructions=N` (the first N at which the string appears;
Spike "instructions" = processor steps, incl. trapping instructions and steps
spent idle in WFI):

| milestone | Spike steps |
|---|---|
| `Linux version` (earlycon live) | 590 022 |
| `clint: timer running` | 1 941 094 |
| `Run /bin/sh as init process` | 12 625 898 |
| BusyBox banner | 13 031 092 |
| `/ # ` prompt | **13 090 705** |

But **~5.06 M of those steps are one WFI idle period, not execution**: the
`-l` log to the prompt holds only **~8.03 M executed instructions**. The idle is
at the bootconsole -> ttyS0 handoff: `unregister_console` ->
`synchronize_srcu` (TINY_SRCU) waits for the next timer tick (HZ=250,
periodic), the CPU has nothing else to run and sits in `arch_cpu_idle` until
MTIP. It is **wall-clock time (~5 ms of Spike time, i.e. tick-granular at 4 ms
jiffies), not instructions**: on the SoC it costs ~5 ms whatever the CPI is. The printk
timestamps show it as the jump `0.004755 -> 0.010380`.

Two consequences for the QEMU numbers in `../NOTES.md` §3:
- printk timestamps start at sched_clock registration, which on Spike is at
  ~1.99 M instructions (`Run /bin/sh` printk 10.635 ms ~= 12.63 M - 1.99 M).
  The QEMU icount figures (10.9 M to `Run /bin/sh`, 12.3 M to prompt) are
  printk-derived and so **omit the ~2 M instructions before the CLINT
  clocksource**, and they **include the same idle wait**, which `-icount`
  warps across. Net: they are not executed-instruction counts.
- Executed work reset -> prompt on Spike: **~8.0 M instructions**; at 50 MHz
  that is 0.16 s at CPI 1, 0.33 s at CPI 2, plus the ~4-5 ms tick wait.

## Kernel-visible differences from QEMU / SoC

- **Misaligned accesses trap on Spike (as on the SoC, unlike QEMU).** Exactly
  one `trap_load_address_misaligned` to the prompt and through the whole
  interactive session: the kernel's own probe
  (`check_unaligned_access_emulated`, `lw a5,1(a5)` at vmlinux+0x631a). It is
  emulated and boot continues, so the `RISCV_EMULATED_UNALIGNED_ACCESS` path
  is exercised once and works. No misaligned access in BusyBox/hush/ps/mount.
- Traps seen in a full interactive session (`run5`): 871 U-mode ecalls,
  3774 MTIP, 345 MEIP (UART RX/TX via PLIC; interrupt-driven console works),
  1 misaligned load, **no illegal-instruction traps** (the `pmpaddr0` probe in
  `head.S` succeeds on Spike, which has PMP; on the SoC it traps).
- Memory at the prompt identical in shape to QEMU: `Memory: 6028K/8192K
  available`, MemTotal 6664 kB, MemFree 5328 kB (QEMU 5340), MmapCopy 484 kB.
- `riscv: base ISA extensions acim` (the DT's `a` is reported; Spike's
  `--isa` includes A, matching the DT, so atomics run natively).
  `/proc/cpuinfo` lists `zicntr` (from the DT) although the Spike `--isa`
  string above omits it; nothing in the boot or the commands used
  `rdcycle`/`rdtime` from U-mode. Add `_zicntr` to `--isa` to match the SoC.
- Console input: Spike's ns16550 polls stdin only after the 8250 driver
  enables the FIFO, and the tty open flushes it; text sent before the prompt is
  partly lost. Type (or pipe) after the prompt, so a typed-ahead kmsg-marker
  measurement like `boot.py`'s does not work here; `--instructions` bisection
  replaces it.

## Files

`yarv-spike.dts`, `yarv-spike.dtb`, `build-spike-image.sh`, `run-spike.sh`,
`Image`, `Image.elf`, `vmlinux`, `kernel.config`, `base-soc.config` (copy of
`../soc/kernel.config`), `yarv-soc-to-spike.dts.diff`, `run*.log`,
`linux/` (kernel build tree copy, 1.8 GB, deletable).
