#!/usr/bin/env bash
# Build the SoC variant of the M10 Image: the SAME kernel config and initramfs
# as out/images/Image (QEMU), only CONFIG_BUILTIN_DTB_NAME changed to
# yarv/yarv-soc. Run after build.sh. Output in soc/. Restores the tree to the
# QEMU DT afterwards and lets Buildroot rebuild out/images/Image.
set -euo pipefail
ROOT=${ROOT:-/home/giacomo/yarv-linux}
export PATH=$ROOT/out/host/bin:$ROOT/tools/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export BR_BINARIES_DIR=$ROOT/out/images      # CONFIG_INITRAMFS_SOURCE refers to it
K=$ROOT/out/build/linux-6.18.64
M="-C $K ARCH=riscv CROSS_COMPILE=riscv32-buildroot-linux-uclibc-"
setdtb() { sed -i "s|^CONFIG_BUILTIN_DTB_NAME=.*|CONFIG_BUILTIN_DTB_NAME=\"$1\"|" $K/.config; make $M olddefconfig >/dev/null; }
setdtb yarv/yarv-soc
make $M -j"$(nproc)" Image
mkdir -p $ROOT/soc
cp $K/arch/riscv/boot/Image $K/vmlinux $K/arch/riscv/boot/dts/yarv/yarv-soc.dtb $ROOT/soc/
cp $K/.config $ROOT/soc/kernel.config
setdtb yarv/yarv-qemu
cd $ROOT/src/buildroot-2026.08.2 && make O=$ROOT/out linux-rebuild all
ls -l $ROOT/soc $ROOT/out/images
