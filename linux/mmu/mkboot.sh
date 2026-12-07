#!/usr/bin/env bash
# Generate the MMU-build DTBs and the Spike/QEMU boot ELFs from out-mmu/images.
#
# Fixed layout (B = RAM base 0x8000_0000), as the board loader (T2) will use:
#   B+0x000000 Image, B+0x400000 rootfs.cpio, B+0x6F0000 DTB, B+0x700000 fw_dynamic
# The boot ELF adds a 7-instruction stub that does what the T2 loader will do:
# a0 = mhartid, a1 = DTB, a2 = &fw_dynamic_info {OSBI, v2, next_addr = B,
# next_mode = S, options 0, boot_hart 0}, fence.i, jump to fw_dynamic.
# The stub lives OUTSIDE the 8 MiB on Spike (a 4 KiB "loader ROM" region at
# 0x7000_0000, like the board's boot ROM), and inside the unused gap below the
# DTB on QEMU (virt has no free non-RAM region; the stub is dead once it jumps).
set -euo pipefail
ROOT=${ROOT:-/home/giacomo/yarv-linux}
I=$ROOT/out-mmu/images
H=$ROOT/out-mmu/host/bin
X=$H/riscv32-buildroot-linux-musl-
D=$ROOT/br-config/dts-mmu
M=$ROOT/mmu
cd "$M"

B=0x80000000; KER=$B; INITRD=0x80400000; DTB=0x806F0000; FW=0x80700000
img=$I/Image; cpio=$I/rootfs.cpio; fw=$I/fw_dynamic.bin

# ---- layout checks (fail loudly instead of silently moving anything) ----
ksz=$(stat -c %s "$img")
# Image header (riscv/boot-image-header): u64 image_size at offset 16 = the
# kernel's in-memory footprint incl. bss, which must end below the initramfs.
kmem=$(od -An -t u8 -j 16 -N 8 "$img" | tr -d ' ')
csz=$(stat -c %s "$cpio")
fsz=$(stat -c %s "$fw")
printf 'Image file %d B, in-memory image_size %d B (limit %d)\n' $ksz $kmem $((INITRD-KER))
printf 'rootfs.cpio %d B (limit %d)\n' $csz $((DTB-INITRD))
printf 'fw_dynamic.bin %d B (+heap/stacks at run time; limit %d)\n' $fsz $((0x80800000-FW))
[ "$kmem" -le $((INITRD-KER)) ] || { echo "LAYOUT: kernel image_size overlaps initramfs"; exit 1; }
[ "$csz" -le $((DTB-INITRD)) ] || { echo "LAYOUT: initramfs overlaps DTB"; exit 1; }
[ "$fsz" -lt $((0x80800000-FW)) ] || { echo "LAYOUT: OpenSBI does not fit"; exit 1; }
END=$(printf '0x%08x' $((INITRD + csz)))

# ---- DTBs ----
mk_dts() { # name timebase devices-file
    sed -e "s/@INITRD_END@/$END/" -e "s/@TIMEBASE@/$2/" \
        -e "/@DEVICES@/{r $D/$3" -e "d}" "$D/yarv-mmu-soc.dts.in" > "$M/yarv-mmu-$1.dts"
    "$H/dtc" -q -I dts -O dtb -o "$M/yarv-mmu-$1.dtb" "$M/yarv-mmu-$1.dts"
    local s; s=$(stat -c %s "$M/yarv-mmu-$1.dtb")
    [ "$s" -le 4096 ] || { echo "LAYOUT: DTB $1 is $s B"; exit 1; }
}
mk_dts soc   50000000 devices-soc.dtsi
mk_dts spike 10000000 devices-spike.dtsi    # Spike: mtime += 1 per 100 instr @ 1 GHz nominal
mk_dts qemu  10000000 devices-qemu.dtsi
sed -i 's/compatible = "yarv32,linux-soc";/compatible = "yarv32,linux-spike";/' yarv-mmu-spike.dts
sed -i 's/compatible = "yarv32,linux-soc";/compatible = "yarv32,linux-qemu";/' yarv-mmu-qemu.dts
for v in spike qemu; do "$H/dtc" -q -I dts -O dtb -o yarv-mmu-$v.dtb yarv-mmu-$v.dts; done
diff -u yarv-mmu-soc.dts yarv-mmu-spike.dts > yarv-mmu-soc-to-spike.dts.diff || true
diff -u yarv-mmu-soc.dts yarv-mmu-qemu.dts > yarv-mmu-soc-to-qemu.dts.diff || true

# ---- handoff stub (what the T2 loader does) ----
cat > stub.S <<EOF
	.section .text.stub, "ax"
	.globl _start
_start:
	csrr	a0, mhartid
	li	a1, $DTB
	lla	a2, fw_info
	fence.i
	li	t0, $FW
	jr	t0
	.balign 8
fw_info:			/* struct fw_dynamic_info, OpenSBI include/sbi/fw_dynamic.h */
	.word	0x4942534f	/* magic "OSBI" */
	.word	2		/* version */
	.word	$KER		/* next_addr: kernel Image */
	.word	1		/* next_mode: S */
	.word	0		/* options */
	.word	0		/* boot_hart */
EOF
${X}gcc -march=rv32imac_zicsr_zifencei -mabi=ilp32 -c stub.S -o stub.o

bin2o() { # file section out
    ${X}objcopy -I binary -O elf32-littleriscv -B riscv \
        --rename-section .data=$2,alloc,load,contents "$1" "$3"
}
bin2o "$img"  .kernel kernel.o
bin2o "$cpio" .initrd initrd.o
bin2o "$fw"   .fw     fw.o

mk_elf() { # name stub-addr
    bin2o "$M/yarv-mmu-$1.dtb" .dtb dtb-$1.o
    cat > boot-$1.ld <<EOF
ENTRY(_start)
SECTIONS {
  .stub   $2       : { *(.text.stub) }
  .kernel $KER     : { KEEP(*(.kernel)) }
  .initrd $INITRD  : { KEEP(*(.initrd)) }
  .dtb    $DTB     : { KEEP(*(.dtb)) }
  .fw     $FW      : { KEEP(*(.fw)) }
  /DISCARD/ : { *(*) }
}
EOF
    ${X}ld -m elf32lriscv -N -T boot-$1.ld -o boot-$1.elf stub.o kernel.o initrd.o dtb-$1.o fw.o
}
mk_elf spike 0x70000000
mk_elf qemu  0x806E0000
mk_elf soc   0x70000000    # reference only: the board loads the four blobs itself

# ---- separate images for the loader, plus the gzip form for reference ----
mkdir -p "$M/images"
cp "$img" "$fw" "$I/fw_jump.bin" "$cpio" "$M/images/"
gzip -9nc "$cpio" > "$M/images/rootfs.cpio.gz"
cp yarv-mmu-soc.dtb yarv-mmu-spike.dtb yarv-mmu-qemu.dtb "$M/images/"
${X}readelf -lW boot-spike.elf | sed -n '/Program Headers/,$p'
ls -l "$M/images"
