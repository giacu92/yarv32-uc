# Linux build environment (OpenSBI + Linux + BusyBox)

Versioned copy of the build environment that produces the images the SoC
boots (`docs/linux_progress.md`). Sources and build outputs are not here: the
scripts download and verify Buildroot 2026.08.2, Linux 6.18.64 and GNU cpio
themselves, and work in a scratch root `$ROOT` (default `~/yarv-linux`).

| Path | What |
|---|---|
| `build.sh` | first-time setup: verified downloads (sha256 + PGP), host cpio, nommu M-mode image (uClibc FLAT BusyBox) + user-local QEMU |
| `build-soc-image.sh` | nommu Image with the SoC device tree built in |
| `build-mmu.sh` | **MMU build (SoC default)**: musl toolchain, Linux Sv32 (S-mode), static BusyBox, OpenSBI 1.8.1 `fw_dynamic` |
| `build-mmu-tick.sh <variant>` | kernel-only rebuild from `br-config/linux-yarv-mmu-<variant>.frag` into `$ROOT/out-tick/<variant>` (`base` = the default fragment, `hz100-nohz`) |
| `mkchain.sh <out.yl> [Image]` | SD / UART boot chain: Image + rootfs with `/bin/coremark` + DTB + OpenSBI, via `sim/sw/bootrom/ychain.py`; byte-reproduces the shipped `t9-hz100.yl` (and `t8.yl` with the old 250 Hz Image) |
| `coremark/` | Linux userspace CoreMark port (`CLOCK_MONOTONIC`, µs ticks) over the unmodified `sim/sw/coremark/eembc` sources; `build.sh` byte-reproduces the shipped binary |
| `br-config/` | Buildroot defconfigs (nommu, mmu), kernel fragments (`*.frag`, expanded with allnoconfig; the expanded `*.config` is kept for diffing), BusyBox configs, DTS sources, patches/hashes, rootfs overlay (`init`), post-build hook |
| `mmu/` | MMU device trees (SoC, SoC + coremark initrd, QEMU, Spike), boot stubs/linker scripts and `mkboot.sh` for QEMU/Spike, run scripts |
| `spike/` | nommu-on-Spike notes and scripts |
| `boot.py` | UART loader used before the SD path |
| `NOTES.md`, `NOTES-mmu.md` | bring-up logs of the nommu and MMU builds (decisions, pitfalls) |

## Rebuild from scratch

The scripts read their configuration from `$ROOT/br-config` and
`$ROOT/mmu`; point those at this directory:

```sh
export ROOT=~/yarv-linux
mkdir -p $ROOT && ln -sfn $PWD/linux/br-config $ROOT/br-config
mkdir -p $ROOT/mmu && cp linux/mmu/* $ROOT/mmu/
linux/build.sh           # downloads + verification + nommu image (once)
linux/build-mmu.sh       # MMU image set -> $ROOT/out-mmu/images
cp $ROOT/out-mmu/images/{Image,rootfs.cpio,fw_dynamic.bin} $ROOT/mmu/images/
linux/mkchain.sh t9.yl   # boot chain for the SD card (sector 2048)
```

Kernel tick: `HZ=100` since D83 (tick ≈ 20k cycles: ~10 % of the CPU at
250 Hz, ~4 % at 100 Hz; board CoreMark 59.93 → 63.94 it/s).
