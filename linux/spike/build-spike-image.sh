#!/usr/bin/env bash
# Spike variant of the M10 Image: the SoC kernel .config with only
# CONFIG_BUILTIN_DTB_NAME="yarv/yarv-spike". Builds in spike/linux, a copy of
# out/build/linux-6.18.64, so out/ and soc/ are untouched.
set -euo pipefail
ROOT=${ROOT:-/home/giacomo/yarv-linux}
D=$ROOT/spike
export PATH=$ROOT/out/host/bin:$ROOT/tools/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export BR_BINARIES_DIR=$ROOT/out/images      # CONFIG_INITRAMFS_SOURCE (read only)
K=$D/linux
M="-C $K ARCH=riscv CROSS_COMPILE=riscv32-buildroot-linux-uclibc-"
cp $D/yarv-spike.dts $K/arch/riscv/boot/dts/yarv/
grep -q yarv-spike.dtb $K/arch/riscv/boot/dts/yarv/Makefile || \
  sed -i 's/yarv-soc.dtb$/yarv-soc.dtb yarv-spike.dtb/' $K/arch/riscv/boot/dts/yarv/Makefile
cp $D/base-soc.config $K/.config
sed -i 's|^CONFIG_BUILTIN_DTB_NAME=.*|CONFIG_BUILTIN_DTB_NAME="yarv/yarv-spike"|' $K/.config
make $M olddefconfig >/dev/null
nice -n 10 make $M -j8 Image
cp $K/arch/riscv/boot/Image $K/vmlinux $K/arch/riscv/boot/dts/yarv/yarv-spike.dtb $D/
cp $K/.config $D/kernel.config
# Raw Image -> ELF at 0x8000_0000 (Spike needs an ELF target program; the
# kernel is RELOCATABLE and runs where it is loaded, entry = Image offset 0).
riscv32-buildroot-linux-uclibc-objcopy -I binary -O elf32-littleriscv -B riscv \
  --rename-section .data=.text,alloc,load,code,contents \
  $D/Image $D/Image.o
riscv32-buildroot-linux-uclibc-ld -m elf32lriscv -N -Ttext=0x80000000 -e 0x80000000 \
  -o $D/Image.elf $D/Image.o
diff $ROOT/soc/kernel.config $D/kernel.config || true
