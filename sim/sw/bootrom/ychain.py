#!/usr/bin/env python3
"""Build a chain of yload 'YM' frames (see yload.S) from several images.

  ychain.py [--entry ADDR] [--a1 ADDR] [--a2 ADDR]
            [--fw-dynamic INFO_ADDR NEXT_ADDR] [--escape]
            IMAGE@ADDR [IMAGE@ADDR ...]

Each IMAGE is loaded at ADDR by its own frame. IMAGE is a raw binary, or a
32-bit word image (.hex with @word addresses, soc/mkimage.py output), in
which case ADDR may be omitted ("prog.hex") and the image's own addresses
are used. Every frame but the last carries entry 0xFFFF_FFFF ("more frames
follow"); the last one carries --entry, --a1 and --a2, which the loader
puts in pc, a1 and a2 at the jump (a0 = mhartid).

--fw-dynamic INFO_ADDR NEXT_ADDR appends a frame holding OpenSBI's
struct fw_dynamic_info (include/sbi/fw_dynamic.h, version 2, RV32 layout:
magic "OSBI", version, next_addr, next_mode = S, options = 0,
boot_hart = 0) at INFO_ADDR, and defaults --a2 to INFO_ADDR. With OpenSBI's
fw_dynamic.bin the boot set is then:

  ychain.py --entry FW --a1 DTB --fw-dynamic INFO KERNEL \\
      Image@KERNEL rootfs.cpio@INITRD board.dtb@DTB fw_dynamic.bin@FW

Output is the raw chain on stdout (dd it to sector 2048 of the card, or
send it with yboot.py), or with --escape a C-escaped string for sim_main's
UART_RX.
"""
import argparse, struct, sys, zlib

CONT = 0xFFFFFFFF
FW_DYNAMIC_INFO_MAGIC = 0x4942534F  # "OSBI"
FW_DYNAMIC_INFO_VERSION = 2
NEXT_MODE_S = 1


def num(s):
    return int(s, 0)


def load(spec):
    if '@' in spec:
        path, addr = spec.rsplit('@', 1)
        addr = num(addr)
    else:
        path, addr = spec, None
    if path.endswith('.hex'):
        words, w = {}, 0
        for tok in open(path).read().split():
            if tok.startswith('@'):
                w = int(tok[1:], 16)
                continue
            words[w] = int(tok, 16)
            w += 1
        lo, hi = min(words), max(words) + 1
        data = b''.join(words.get(i, 0).to_bytes(4, 'little') for i in range(lo, hi))
        return (4 * lo if addr is None else addr), data
    if addr is None:
        sys.exit(f'{spec}: a raw image needs @ADDR')
    return addr, open(path, 'rb').read()


def frame(addr, data, entry, a1=0, a2=0):
    return (b'YM' + struct.pack('<5I', addr, len(data), entry, a1, a2) + data +
            struct.pack('<I', zlib.crc32(data) & 0xFFFFFFFF))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('images', nargs='+')
    ap.add_argument('--entry', type=num, required=True)
    ap.add_argument('--a1', type=num, default=0)
    ap.add_argument('--a2', type=num, default=None)
    ap.add_argument('--fw-dynamic', nargs=2, type=num, metavar=('INFO_ADDR', 'NEXT_ADDR'))
    ap.add_argument('--escape', action='store_true')
    a = ap.parse_args()

    parts = [load(s) for s in a.images]
    a2 = a.a2
    if a.fw_dynamic:
        info_addr, next_addr = a.fw_dynamic
        info = struct.pack('<6I', FW_DYNAMIC_INFO_MAGIC, FW_DYNAMIC_INFO_VERSION, next_addr,
                           NEXT_MODE_S, 0, 0)
        parts.append((info_addr, info))
        if a2 is None:
            a2 = info_addr
    a2 = a2 or 0
    for (lo, d), (lo2, d2) in [(p, q) for i, p in enumerate(parts) for q in parts[i + 1:]]:
        if lo < lo2 + len(d2) and lo2 < lo + len(d):
            sys.exit(f'images overlap: 0x{lo:08x}+{len(d)} and 0x{lo2:08x}+{len(d2)}')
    out = b''
    for i, (addr, data) in enumerate(parts):
        last = i == len(parts) - 1
        out += frame(addr, data, a.entry if last else CONT, a.a1 if last else 0,
                     a2 if last else 0)
        print(f'frame {i}: 0x{addr:08x} {len(data):8d} bytes'
              f'{f"  entry 0x{a.entry:08x} a1 0x{a.a1:08x} a2 0x{a2:08x}" if last else ""}',
              file=sys.stderr)
    if a.escape:
        sys.stdout.write(''.join(f'\\x{c:02x}' for c in out))
    else:
        sys.stdout.buffer.write(out)


if __name__ == '__main__':
    main()
