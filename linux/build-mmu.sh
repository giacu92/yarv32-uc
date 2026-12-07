#!/usr/bin/env bash
# Reproducible build of the yarv32 MMU image set (transition plan step T1):
#   OpenSBI 1.8.1 fw_dynamic (M) -> Linux 6.18.64 Sv32 (S) -> static BusyBox (U)
# Output: $ROOT/out-mmu (Buildroot O=), $ROOT/mmu (DTBs, boot ELFs, logs).
# Prerequisite: build.sh has run once (it verifies and unpacks Buildroot, the
# kernel tarball and host cpio; this script reuses them and touches nothing in
# out/, soc/ or spike/). New downloads (musl, OpenSBI, gcc if not cached) are
# checked by Buildroot against its own hash files, with
# BR2_DOWNLOAD_FORCE_CHECK_HASHES=y; the Buildroot tree carrying those hash
# files was itself PGP-verified by build.sh.
set -euo pipefail
ROOT=${ROOT:-/home/giacomo/yarv-linux}
BR=$ROOT/src/buildroot-2026.08.2
O=$ROOT/out-mmu
CFG=$ROOT/br-config
KV=6.18.64
J=${J:-8}
export PATH=$ROOT/tools/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Re-check the kernel tarball the build will use (same sha256 as build.sh).
echo "020d45510c539972e6f14c5c71566878d3b7ef56fb082b3e09134f2ebaade562  $BR/dl/linux/linux-$KV.tar.xz" | sha256sum -c -

# ---- phase 1: toolchain (musl) + host dtc ----
cd "$BR"
make O="$O" defconfig BR2_DEFCONFIG="$CFG/yarv_rv32_mmu_defconfig"
make O="$O" BR2_JLEVEL=$J toolchain host-dtc

# ---- phase 2: expand the kernel fragment (allnoconfig + fragment) ----
# Done with the real cross compiler so toolchain-dependent symbols
# (TOOLCHAIN_HAS_ZICSR_ZIFENCEI, CC_HAS_*, ...) resolve as in the build.
CROSS=$O/host/bin/riscv32-buildroot-linux-musl-
KX=$ROOT/src/linux-$KV-mmucfg
if [ ! -d "$KX" ]; then
    mkdir -p "$KX.tmp" && tar xJf "$BR/dl/linux/linux-$KV.tar.xz" -C "$KX.tmp"
    mv "$KX.tmp/linux-$KV" "$KX" && rmdir "$KX.tmp"
fi
make -C "$KX" ARCH=riscv CROSS_COMPILE="$CROSS" mrproper >/dev/null
make -C "$KX" ARCH=riscv CROSS_COMPILE="$CROSS" allnoconfig \
     KCONFIG_ALLCONFIG="$CFG/linux-yarv-mmu.frag" >/dev/null
# every line of the fragment must survive the expansion
missing=0
while read -r l; do
    if [[ $l == "# CONFIG_"*" is not set" ]]; then
        s=${l#\# }; s=${s% is not set}
        if grep -q "^$s=" "$KX/.config"; then echo "fragment: $s should be off"; missing=1; fi
    elif [[ $l == CONFIG_* ]]; then
        grep -qx "$l" "$KX/.config" || { echo "fragment: $l not applied"; missing=1; }
    fi
done < "$CFG/linux-yarv-mmu.frag"
[ $missing = 0 ] || { echo "kernel fragment not fully applied"; exit 1; }
cp "$KX/.config" "$CFG/linux-yarv-mmu.config"

# ---- phase 3: kernel, BusyBox, rootfs, OpenSBI ----
make O="$O" BR2_JLEVEL=$J
ls -l "$O/images"

# ---- phase 4: DTBs + boot ELFs for Spike/QEMU (see mmu/mkboot.sh) ----
"$ROOT/mmu/mkboot.sh"
