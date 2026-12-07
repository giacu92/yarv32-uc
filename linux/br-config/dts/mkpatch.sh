#!/usr/bin/env bash
# Regenerate ../patches/linux/0001-yarv-dts.patch from the .dts files here, so
# the kernel tree gets arch/riscv/boot/dts/yarv/{yarv-qemu,yarv-soc}.dts and
# both DTBs are built. CONFIG_BUILTIN_DTB_NAME picks the one linked in.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/a/arch/riscv/boot/dts" "$T/b/arch/riscv/boot/dts/yarv"
cp "$D"/yarv-qemu.dts "$D"/yarv-soc.dts "$T/b/arch/riscv/boot/dts/yarv/"
printf 'dtb-y += yarv-qemu.dtb yarv-soc.dtb\n' > "$T/b/arch/riscv/boot/dts/yarv/Makefile"
cd "$T"
{ diff -Nru a b || true; } > "$D/../patches/linux/0001-yarv-dts.patch"
# subdir hook in arch/riscv/boot/dts/Makefile (appended line)
cat >> "$D/../patches/linux/0001-yarv-dts.patch" <<'P'
--- a/arch/riscv/boot/dts/Makefile
+++ b/arch/riscv/boot/dts/Makefile
@@ -10,3 +10,4 @@
 subdir-y += spacemit
 subdir-y += starfive
 subdir-y += thead
+subdir-y += yarv
P
