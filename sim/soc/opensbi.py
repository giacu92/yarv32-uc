#!/usr/bin/env python3
"""Boot OpenSBI fw_dynamic + an S-mode image on the SoC sim, the board's way.

    opensbi.py --kernel IMG --dtb DTB --fw FW_DYNAMIC [--initrd CPIO]
               [--expect REGEX] [--uart-rx TEXT] [workdir]

Plan §6.5 T4 (OpenSBI test payload, no MMU) and T6 (Linux with MMU). The
images are chained into yload 'YM' frames (sw/bootrom/ychain.py, T2) in the
D54 layout -- kernel at 0x8000_0000, initrd at +4 MiB, DTB at +7 MiB - 64 KiB,
fw_dynamic_info 4 KiB above the DTB, OpenSBI at +7 MiB -- and the chain is
placed at sector 2048 of the SD card model. The real M9 loader ROM copies
it, then enters OpenSBI with a0 = hartid, a1 = DTB, a2 = &fw_dynamic_info
(next_addr = kernel, next_mode = S).

The core must be built with S_MODE_EN=1 (the default SoC build since D82,
sim/soc/obj_soc/Vsim_top after `make`; this script runs $SOC_BIN, else that).

PASS = REGEX (default "T4-OK") appears on the console; the sim is stopped as
soon as it does. The console is left in <workdir>/sim_uart_tx.txt with a
cycle stamp per byte in <workdir>/sim_events.txt; the script reports the
cycle of the OpenSBI banner, of the first kernel/payload line after it, and
of the match.
"""
import argparse, os, re, signal, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
SIM = os.path.dirname(HERE)
BIN = os.environ.get('SOC_BIN', os.path.join(HERE, 'obj_soc', 'Vsim_top'))
LOADER = os.path.join(SIM, 'sw', 'bootrom', 'build', 'bootrom.hex')
YCHAIN = os.path.join(SIM, 'sw', 'bootrom', 'ychain.py')

BASE = 0x80000000
INITRD = BASE + 0x400000
DTB = BASE + 0x6F0000
INFO = DTB + 0x1000
FW = BASE + 0x700000


def sd_image(frame_bytes, path):
    fr = bytearray(frame_bytes) + b'\xff' * (-len(frame_bytes) % 4)
    with open(path, 'w') as f:
        f.write(f'@{2048 * 512 // 4:08x}\n')
        for i in range(0, len(fr), 4):
            f.write(f"{int.from_bytes(fr[i:i+4], 'little'):08x}\n")


def events(path):
    """(text, cycle-per-char) from sim_events.txt's "U <cycle> <hex>" lines."""
    text, cyc = [], []
    if not os.path.exists(path):
        return '', []
    for line in open(path, errors='replace'):
        p = line.split()
        if len(p) == 3 and p[0] == 'U':
            text.append(chr(int(p[2], 16)))
            cyc.append(int(p[1]))
    return ''.join(text), cyc


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--kernel', required=True)
    ap.add_argument('--dtb', required=True)
    ap.add_argument('--fw', required=True)
    ap.add_argument('--initrd')
    ap.add_argument('--expect', default=r'T4-OK')
    ap.add_argument('--uart-rx', default='')
    ap.add_argument('--max-cyc', type=int, default=int(os.environ.get('MAX_CYC', '400000000')))
    ap.add_argument('--timeout', type=int, default=int(os.environ.get('OPENSBI_TIMEOUT_S', '7200')))
    ap.add_argument('workdir', nargs='?', default=os.path.join(HERE, 'opensbi_run'))
    a = ap.parse_args()

    work = os.path.abspath(a.workdir)
    os.makedirs(work, exist_ok=True)
    imgs = [f'{a.kernel}@{BASE:#x}']
    if a.initrd:
        imgs.append(f'{a.initrd}@{INITRD:#x}')
    imgs += [f'{a.dtb}@{DTB:#x}', f'{a.fw}@{FW:#x}']
    r = subprocess.run(['python3', YCHAIN, '--entry', hex(FW), '--a1', hex(DTB),
                        '--fw-dynamic', hex(INFO), hex(BASE)] + imgs, capture_output=True)
    if r.returncode:
        sys.exit(r.stderr.decode())
    sys.stdout.write(r.stderr.decode())
    sdhex = os.path.join(work, 'sdcard.hex')
    sd_image(r.stdout, sdhex)
    print(f'chain {len(r.stdout)} bytes at sector 2048 -> {sdhex}')

    env = dict(os.environ, NO_VCD='1', INSTR_LOG='0', MAX_CYC=str(a.max_cyc),
               UART_BIT_CYCLES='432')
    if a.uart_rx:
        env.update(UART_RX=a.uart_rx, UART_RX_WAIT='# ', UART_RX_START='100000')
    cmd = [BIN, '+NOPROBE', '+SDCARD', f'+SDINIT={sdhex}', f'+BINIT={os.path.abspath(LOADER)}']
    cmd += os.environ.get('SOC_PLUSARGS', '').split()
    evt = os.path.join(work, 'sim_events.txt')
    if os.path.exists(evt):
        os.remove(evt)
    t0 = time.time()
    p = subprocess.Popen(cmd, cwd=work, env=env, stdout=open(os.path.join(work, 'sim.log'), 'w'),
                         stderr=subprocess.STDOUT)
    pat = re.compile(a.expect, re.M)
    ok = False
    while p.poll() is None:
        time.sleep(3)
        if pat.search(events(evt)[0]):
            ok = True
            time.sleep(1)
            p.send_signal(signal.SIGTERM)
            break
        if time.time() - t0 > a.timeout:
            p.send_signal(signal.SIGTERM)
            break
    p.wait()
    text, cyc = events(evt)
    m = pat.search(text)
    ok = ok or bool(m)

    def at(i):
        return f'{cyc[i]} cycles ({cyc[i] / 50e6:.3f} s at 50 MHz)' if 0 <= i < len(cyc) else 'not reached'

    i_sbi = text.find('OpenSBI')
    i_next = text.find('\n', text.find('Boot HART', max(i_sbi, 0))) if i_sbi >= 0 else -1
    print(f"loader 'K'  : {at(text.find('K'))}")
    print(f'OpenSBI     : {at(i_sbi)}')
    print(f'after banner: {at(text.find(chr(10), text.rfind("Boot HART")) + 1 if "Boot HART" in text else -1)}')
    print(f'match       : {at(m.start()) if m else "not reached"}')
    print(f'console: {os.path.join(work, "sim_uart_tx.txt")}   wall {time.time() - t0:.0f} s')
    print('PASS' if ok else f'FAIL: /{a.expect}/ never appeared')
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
