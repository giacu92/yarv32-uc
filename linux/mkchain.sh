#!/usr/bin/env bash
# Assemble the SD / UART boot chain of the MMU build (OpenSBI fw_dynamic ->
# Linux -> BusyBox, + /bin/coremark), as written to the board's SD card.
#   1. build linux/coremark/coremark (coremark/build.sh)
#   2. rootfs-cm.cpio = Buildroot rootfs.cpio + a second newc archive holding
#      bin/coremark (the kernel unpacks concatenated archives in order)
#   3. DTB from mmu/yarv-mmu-soc-cm.dts (linux,initrd-end must equal
#      0x80400000 + size of rootfs-cm.cpio; checked below)
#   4. ychain.py image at 0x80000000 / initrd 0x80400000 / DTB 0x806F0000 /
#      OpenSBI 0x80700000
# Usage: mkchain.sh <out.yl> [Image]   (default Image: $ROOT/mmu/images/Image)
# With the HZ=100 Image (D83) the output is t9-hz100.yl (md5 f0df59e1...);
# with the old 250 Hz Image it is t8.yl (md5 1096f1ff...).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=${ROOT:-$HOME/yarv-linux}
I=$ROOT/mmu/images
OUT=${1:?usage: mkchain.sh <out.yl> [Image]}
IMAGE=${2:-$I/Image}
DTC=$ROOT/out-mmu/host/bin/dtc
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

"$HERE"/coremark/build.sh
# newc archive written field by field so the chain is byte-reproducible: the
# inode / mtime / device numbers are the ones of the shipped t8 archive (a
# cpio(1) run would stamp the build host's).
python3 - "$HERE"/coremark/coremark "$W/cm.cpio" <<'PY'
import sys
data = open(sys.argv[1], 'rb').read()
def entry(name, mode, body, ino, mtime, maj, mnr):
    n = name.encode() + b'\0'
    h = b'070701' + b''.join(b'%08X' % v for v in (
        ino, mode, 0, 0, 1, mtime, len(body), maj, mnr, 0, 0, len(n), 0))
    e = h + n
    e += b'\0' * (-len(e) % 4) + body
    return e + b'\0' * (-len(e) % 4)
out = entry('bin/coremark', 0o100755, data, 0x269A22, 0x6B16AA7B, 8, 0x30)
out += entry('TRAILER!!!', 0, b'', 0, 0, 0, 0)
out += b'\0' * (-len(out) % 512)
open(sys.argv[2], 'wb').write(out)
PY
cat "$I/rootfs.cpio" "$W/cm.cpio" > "$W/rootfs-cm.cpio"

end=$(printf '0x%x' $((0x80400000 + $(stat -c%s "$W/rootfs-cm.cpio"))))
grep -q "linux,initrd-end = <$end>" "$HERE"/mmu/yarv-mmu-soc-cm.dts \
    || { echo "update linux,initrd-end in mmu/yarv-mmu-soc-cm.dts to $end"; exit 1; }
"$DTC" -q -I dts -O dtb -o "$W/soc.dtb" "$HERE"/mmu/yarv-mmu-soc-cm.dts

python3 "$HERE"/../sim/sw/bootrom/ychain.py --entry 0x80700000 --a1 0x806F0000 \
    --fw-dynamic 0x806F1000 0x80000000 \
    "$IMAGE@0x80000000" "$W/rootfs-cm.cpio@0x80400000" \
    "$W/soc.dtb@0x806F0000" "$I/fw_dynamic.bin@0x80700000" > "$OUT"
md5sum "$OUT"
