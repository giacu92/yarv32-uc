#!/usr/bin/env bash
# Tick variants of the MMU kernel (2026-12-07). Same toolchain, tarball and
# fragment expansion as build-mmu.sh phase 2, but the kernel is built out of
# tree in $ROOT/out-tick/<variant>; out-mmu/ and mmu/images/Image are untouched.
# Usage: build-mmu-tick.sh <variant>   (fragment br-config/linux-yarv-mmu-<variant>.frag,
#        "base" = linux-yarv-mmu.frag, for the reproduction check)
set -euo pipefail
ROOT=${ROOT:-/home/giacomo/yarv-linux}
V=$1
KV=6.18.64
J=${J:-12}
BR=$ROOT/src/buildroot-2026.08.2
CFG=$ROOT/br-config
FRAG=$CFG/linux-yarv-mmu-$V.frag; [ "$V" = base ] && FRAG=$CFG/linux-yarv-mmu.frag
CROSS=$ROOT/out-mmu/host/bin/riscv32-buildroot-linux-musl-
export PATH=$ROOT/out-mmu/host/bin:$ROOT/tools/bin:/usr/local/bin:/usr/bin:/bin
echo "020d45510c539972e6f14c5c71566878d3b7ef56fb082b3e09134f2ebaade562  $BR/dl/linux/linux-$KV.tar.xz" | sha256sum -c -
KS=$ROOT/src/linux-$KV-tick
if [ ! -d "$KS" ]; then
    mkdir -p "$KS.tmp" && tar xJf "$BR/dl/linux/linux-$KV.tar.xz" -C "$KS.tmp"
    mv "$KS.tmp/linux-$KV" "$KS" && rmdir "$KS.tmp"
fi
O=$ROOT/out-tick/$V
mkdir -p "$O"
make -C "$KS" O="$O" ARCH=riscv CROSS_COMPILE="$CROSS" allnoconfig KCONFIG_ALLCONFIG="$FRAG" >/dev/null
missing=0
while read -r l; do
    if [[ $l == "# CONFIG_"*" is not set" ]]; then
        s=${l#\# }; s=${s% is not set}
        if grep -q "^$s=" "$O/.config"; then echo "fragment: $s should be off"; missing=1; fi
    elif [[ $l == CONFIG_* ]]; then
        grep -qx "$l" "$O/.config" || { echo "fragment: $l not applied"; missing=1; }
    fi
done < "$FRAG"
[ $missing = 0 ] || { echo "kernel fragment not fully applied"; exit 1; }
make -C "$KS" O="$O" ARCH=riscv CROSS_COMPILE="$CROSS" -j"$J" Image
mkdir -p "$ROOT/mmu/images/$V"
cp "$O/arch/riscv/boot/Image" "$ROOT/mmu/images/$V/Image"
cp "$O/.config" "$ROOT/mmu/images/$V/kernel.config"
ls -l "$ROOT/mmu/images/$V"
