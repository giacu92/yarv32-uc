#!/usr/bin/env python3
"""Send a program to the yload boot loader over the board UART, then stay
on the line as a serial terminal.

    yboot.py <frame.yl | sdram.hex> [--port /dev/ttyUSB1] [--baud 115200]
             [--entry 0x80000000] [--no-wait]

<frame.yl> is a raw yload frame (yframe.py output) or a chain of 'YM'
frames (ychain.py output: OpenSBI + kernel + DTB + initramfs). A .hex SDRAM
word image is framed on the fly with --entry (default 0x8000_0000, the Linux
entry; use 0 for a bare-metal program linked at SDRAM 0).

Sequence: wait for the loader's 'Y' (press the board's reset button S1 if it
does not come: the loader sends it once, when it falls back to the UART),
send the frame with a progress line, expect 'K' (CRC good, jumping) or 'E'
(CRC bad). In a chain every frame is acknowledged with 'K' and the loader
sends 'Y' again before the next one. Then act as a terminal: everything received is printed,
keystrokes are sent. Ctrl-] quits.

Tang Nano 20K: the BL616 debugger enumerates as an FT2232-compatible device
(0403:6010); interface 0 is JTAG, interface 1 (/dev/ttyUSB1,
/dev/serial/by-id/usb-SIPEED_USB_Debugger_*-if01-port0) is the UART.
Needs pyserial.
"""
import argparse, os, select, sys, termios, time, tty, zlib

import serial

ap = argparse.ArgumentParser()
ap.add_argument('image')
ap.add_argument('--port', default='/dev/ttyUSB1')
ap.add_argument('--baud', type=int, default=115200)
ap.add_argument('--entry', default='0x80000000')
ap.add_argument('--no-wait', action='store_true', help="send without waiting for 'Y'")
a = ap.parse_args()


def frame_from_hex(path, entry):
    words, addr = {}, 0
    for tok in open(path).read().split():
        if tok.startswith('@'):
            addr = int(tok[1:], 16)
            continue
        words[addr] = int(tok, 16)
        addr += 1
    lo, hi = min(words), max(words) + 1
    payload = b''.join(words.get(w, 0).to_bytes(4, 'little') for w in range(lo, hi))
    u32 = lambda v: v.to_bytes(4, 'little')
    return (b'YL' + u32(4 * lo) + u32(len(payload)) + u32(entry) + payload +
            u32(zlib.crc32(payload) & 0xFFFFFFFF))


if a.image.endswith('.hex'):
    blob = frame_from_hex(a.image, int(a.entry, 0))
else:
    blob = open(a.image, 'rb').read()

# Split the file into frames: 'YL' has a 14-byte header, 'YM' 22 bytes.
frames = []
pos = 0
while pos < len(blob):
    magic = blob[pos:pos + 2]
    if magic not in (b'YL', b'YM'):
        sys.exit(f'no yload magic at byte {pos}')
    hdr = 14 if magic == b'YL' else 22
    addr, length, entry = (int.from_bytes(blob[pos + o:pos + o + 4], 'little') for o in (2, 6, 10))
    end = pos + hdr + length + 4
    frames.append(blob[pos:end])
    print(f'frame {len(frames) - 1}: {magic.decode()} load 0x{addr:08x}, {length} bytes, '
          + ('more follow' if entry == 0xFFFFFFFF else f'entry 0x{entry:08x}'))
    pos = end
print(f'~{len(blob) * 10 / a.baud:.0f} s at {a.baud} baud')

s = serial.Serial(a.port, a.baud, timeout=0.1)
if a.no_wait:
    # Nothing drains the line before frame 0 in this mode, so bytes the board
    # printed before the port was opened (an earlier firmware's output, the
    # loader's own 'Y') would be read as frame 0's ack.
    time.sleep(0.2)
    s.reset_input_buffer()
s.reset_input_buffer()


def wait_y(first):
    if first:
        print("waiting for the loader's 'Y' -- press reset (S1) on the board if nothing happens")
    while True:
        c = s.read(1)
        if c == b'Y':
            return
        if c:
            sys.stdout.write(c.decode('latin-1'))
            sys.stdout.flush()


t0 = time.time()
CH = 4096
for n, frame in enumerate(frames):
    if n > 0 or not a.no_wait:
        wait_y(n == 0)
    print(f'sending frame {n}...')
    for i in range(0, len(frame), CH):
        s.write(frame[i:i + CH])
        s.flush()
        done = min(i + CH, len(frame))
        el = time.time() - t0
        sys.stdout.write(f'\r  {done}/{len(frame)} bytes  {100 * done // len(frame)}%  {el:.0f} s')
        sys.stdout.flush()
    print()
    deadline = time.time() + 10
    ack = b''
    while time.time() < deadline and not ack:
        ack = s.read(1)
    if ack == b'E':
        sys.exit("'E': CRC mismatch, the loader is waiting for a new frame (restart from frame 0)")
    if ack != b'K':
        print(f'no ack (got {ack!r}); staying on the line anyway')
        break
    last = n == len(frames) - 1
    print(f"'K': frame {n} CRC good" + (f', loader jumped ({time.time() - t0:.0f} s)' if last else ''))

print('--- terminal (Ctrl-] quits) ---')
fd = sys.stdin.fileno()
old = termios.tcgetattr(fd) if os.isatty(fd) else None
try:
    if old:
        tty.setraw(fd)
    while True:
        r, _, _ = select.select([s.fileno(), fd], [], [])
        if s.fileno() in r:
            d = s.read(s.in_waiting or 1)
            if d:
                os.write(sys.stdout.fileno(), d)
        if fd in r:
            k = os.read(fd, 64)
            if b'\x1d' in k:
                break
            s.write(k.replace(b'\n', b'\r') if not old else k)
finally:
    if old:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
    print()
