#!/usr/bin/env python3
"""Run the BSRAM regress oracle set on the Linux SoC sim (M5).

Reads REGRESS_TESTS from ../Makefile, merges each Harvard image pair into one
SDRAM image (mkimage.py), boots it through the bootrom stub and checks the
same marker the BSRAM regress checks. MAX_CYC is scaled (cache misses +
the 200 us SDRAM power-up wait). Exit status is non-zero on any failure.

Also runs the SoC-only tests listed after REGRESS_TESTS (soc_torture, and
soc_sdtest against the SD card model as SDHC and as SDSC).

Skipped, with the reason printed:
  ifault  -- it jumps to 0x100000 expecting an instruction access fault; on
             the SoC that address is SDRAM (fetch faults only at >= 16 MiB).
  pmp_isolation -- on a build without PMP (the default, SOC_PMP_N = 0).
"""
import os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SIM = os.path.dirname(HERE)
# SOC_PLUSARGS: extra plusargs for EVERY run, e.g. SOC_PLUSARGS=+SDRAM_CLK0
# to run the whole set with the in-phase SDRAM model (the default is the
# board's 180-degree device clock, D46; `make regress` runs both).
GLOBAL = os.environ.get('SOC_PLUSARGS', '').split()
BIN = os.environ.get('SOC_BIN', os.path.join(HERE, 'obj_soc', 'Vsim_top'))
SKIP = {'ifault': 'fault boundary is 16 MiB on the SoC, the test expects 16 KiB'}
# The build's PMP entries (Makefile PMP_N_EFF: -GPMP_N= else SOC_PMP_N).
if int(os.environ.get('PMP_N_EFF', '0') or 0) == 0:
    SKIP['pmp_isolation'] = 'no PMP in this build (SOC_PMP_N = 0; -GPMP_N=4 to run it)'
MULT = int(os.environ.get('SOC_CYC_MULT', '8'))
EXTRA = 20000  # SDRAM power-up wait (200 us at 50 MHz = 10000) + margin

mk = open(os.path.join(SIM, 'Makefile')).read()
block = mk[mk.index('REGRESS_TESTS :='):]
block = block[:block.index('\n\n')]
tests = re.findall(r'^\s*([\w]+):([\w/.-]+):(\d+):(\S+?)\s*\\?$', block, re.M)
# SoC-only tests: they use SDRAM addresses far above 16 KiB, which alias on the
# BSRAM build, so they cannot sit in ../Makefile's list. Same tuple shape;
# MAX_CYC is scaled by MULT like the rest. soc_torture: ~12.6 M cycles.
tests += [('soc_torture', 'soc_torture/build', '2000000', 'probe@0x2000=600d')]

os.makedirs(os.path.join(HERE, 'img'), exist_ok=True)


def sd_hash(i):
    w = (i * 2654435761) & 0xFFFFFFFF
    return w ^ (w >> 15) ^ 0x5D0C0DE5


# soc_sdtest: SD card (SPI mode) model, SDHC and SDSC. The card image is
# generated here: 32-bit LE word i = sd_hash(i), the same function as
# sw/soc_sdtest/main.c. 16 KiB covers every block the test reads (0..7).
SDIMG = os.path.join(HERE, 'img', 'sdcard.hex')
with open(SDIMG, 'w') as f:
    f.write('@0\n' + ''.join(f'{sd_hash(i):08x}\n' for i in range(4096)))
tests += [('soc_sdtest', 'soc_sdtest/build', '250000', 'probe@0x2000=600d',
           ['+SDCARD', f'+SDINIT={SDIMG}']),
          ('soc_sdtest_sdsc', 'soc_sdtest/build', '250000', 'probe@0x2000=600d',
           ['+SDCARD', '+SDSC', f'+SDINIT={SDIMG}'])]
npass = nfail = nskip = 0
for name, d, maxc, check, *extra in tests:
    extra = extra[0] if extra else []
    if name in SKIP:
        print(f'{name:15s} SKIP   {SKIP[name]}'); nskip += 1; continue
    imem = os.path.join(SIM, 'sw', d, 'imem.hex')
    dmem = os.path.join(SIM, 'sw', d, 'dmem.hex')
    img = os.path.join(HERE, 'img', name + '.hex')
    r = subprocess.run(['python3', os.path.join(HERE, 'mkimage.py'), imem, dmem, img],
                       capture_output=True, text=True)
    if r.returncode:
        print(f'{name:15s} FAIL   image: {r.stderr.strip()}'); nfail += 1; continue
    env = dict(os.environ, NO_VCD='1', MAX_CYC=str(int(maxc) * MULT + EXTRA),
               RTL_TRACE=os.path.join(HERE, 'img', name + '.trace'))
    want = None; probe = None; reg = None
    if check.startswith('probe@'):
        probe, want = check[6:].split('=')
        env['PROBE'] = probe
    elif check.startswith('trace:'):
        reg, want = check[6:].split('=')
    out = subprocess.run([BIN, f'+SINIT={img}', f'+BINIT={os.path.join(HERE, "bootrom_jump0.hex")}'] + extra + GLOBAL,
                         cwd=SIM, env=env, capture_output=True, text=True, errors='replace').stdout
    cyc = re.search(r'^retired \d+ instructions in (\d+) cycles', out, re.M)
    cyc = cyc.group(1) if cyc else '?'
    bad = []
    if 'WFI-HALT FAIL' in out: bad.append('WFI-HALT FAIL')
    if 'parked at' not in out: bad.append('no clean park')
    if 'SDRAM MODEL ERROR' in out: bad.append('SDRAM protocol error')
    if 'SD WARNING' in out: bad.append('SD model warning')
    got = None
    if probe:
        m = re.findall(r'^probe\[.*\] = 0x0*([0-9a-fA-F]*)$', out, re.M)
        got = m[-1] if m else None
    elif reg:
        tr = open(env['RTL_TRACE']).read()
        m = re.findall(rf'^0x[0-9a-f]* {reg} 0x0*([0-9a-f]*)$', tr, re.M)
        got = m[-1] if m else None
    if want and (got or '').lower() != want.lower():
        bad.append(f'marker=0x{got or "none"} want=0x{want}')
    if bad:
        print(f'{name:15s} FAIL   {cyc} cyc -- {"; ".join(bad)}'); nfail += 1
    else:
        print(f'{name:15s} PASS   {cyc} cyc'); npass += 1
# yload: boot the UART loader from the ROM and send quicksort over the 16550.
# Checks the whole M9 path: framing, CRC, CACHE_BYPASS stores to SDRAM,
# fence.i, jump to the entry point.
rom = os.path.join(SIM, 'sw', 'bootrom', 'build', 'bootrom.hex')
qs = os.path.join(HERE, 'img', 'quicksort.hex')
if os.path.exists(rom) and os.path.exists(qs):
    frame = subprocess.run(['python3', os.path.join(SIM, 'sw', 'bootrom', 'yframe.py'), qs,
                            '--escape'], capture_output=True, text=True).stdout
    tr = os.path.join(HERE, 'img', 'yload.trace')
    env = dict(os.environ, NO_VCD='1', MAX_CYC='6000000', UART_RX=frame, RTL_TRACE=tr)
    # Private cwd: the console log (sim_uart_tx.txt) is the verdict, and a
    # concurrent run in a shared cwd would overwrite it.
    cwd = os.path.join(HERE, 'img', 'yload_qs.d')
    os.makedirs(cwd, exist_ok=True)
    out = subprocess.run([BIN, f'+BINIT={rom}'] + GLOBAL, cwd=cwd, env=env, capture_output=True,
                         text=True, errors='replace').stdout
    tx = open(os.path.join(cwd, 'sim_uart_tx.txt'), errors='replace').read()
    m = re.findall(r'^0x[0-9a-f]* x10 0x0*([0-9a-f]*)$', open(tr).read(), re.M)
    ok = tx.startswith('YK') and m and m[-1] == '600d' and 'SDRAM MODEL ERROR' not in out
    cyc = re.search(r'^retired \d+ instructions in (\d+) cycles', out, re.M)
    print(f"{'yload_qs':15s} {'PASS' if ok else 'FAIL'}   {cyc.group(1) if cyc else '?'} cyc"
          f"{'' if ok else ' -- tx=' + repr(tx[:8]) + ' x10=' + (m[-1] if m else 'none')}")
    npass += ok; nfail += (not ok)
else:
    print(f"{'yload_qs':15s} SKIP   build sw/bootrom first"); nskip += 1


# yload_sd* (M9b, D42): the same quicksort frame at sector 2048 of the SD card
# model (+SDCARD), booted by the loader with no UART input. _sdsc: a
# standard-capacity card (byte addressing, CMD16). _badcrc: one payload bit
# flipped on the card -- the loader must answer 'E', fall back to the UART
# ('Y') and boot the frame the host sends there ("EYK").
def sd_image(frame_bytes, path, flip=False):
    fr = bytearray(frame_bytes)
    if flip:
        fr[100] ^= 1
    fr += b'\xff' * (-len(fr) % 4)
    with open(path, 'w') as f:
        f.write(f'@{2048 * 512 // 4:08x}\n')
        for i in range(0, len(fr), 4):
            f.write(f"{int.from_bytes(fr[i:i+4], 'little'):08x}\n")


if os.path.exists(rom) and os.path.exists(qs):
    yf = os.path.join(SIM, 'sw', 'bootrom', 'yframe.py')
    raw = subprocess.run(['python3', yf, qs], capture_output=True).stdout
    esc = subprocess.run(['python3', yf, qs, '--escape'], capture_output=True, text=True).stdout
    for name, args, flip, want_tx in (('yload_sd', [], False, 'K'),
                                      ('yload_sd_sdsc', ['+SDSC'], False, 'K'),
                                      ('yload_sd_badcrc', [], True, 'EYK')):
        sdhex = os.path.join(HERE, 'img', name + '.sd.hex')
        sd_image(raw, sdhex, flip)
        tr = os.path.join(HERE, 'img', name + '.trace')
        env = dict(os.environ, NO_VCD='1', MAX_CYC='8000000', RTL_TRACE=tr)
        if flip:
            env['UART_RX'] = esc
        cwd = os.path.join(HERE, 'img', name + '.d')
        os.makedirs(cwd, exist_ok=True)
        out = subprocess.run([BIN, f'+BINIT={rom}', '+SDCARD', f'+SDINIT={sdhex}'] + args + GLOBAL,
                             cwd=cwd, env=env, capture_output=True, text=True,
                             errors='replace').stdout
        tx = open(os.path.join(cwd, 'sim_uart_tx.txt'), errors='replace').read()
        m = re.findall(r'^0x[0-9a-f]* x10 0x0*([0-9a-f]*)$', open(tr).read(), re.M)
        ok = (tx.startswith(want_tx) and m and m[-1] == '600d'
              and 'SDRAM MODEL ERROR' not in out and 'SD WARNING' not in out)
        cyc = re.search(r'^retired \d+ instructions in (\d+) cycles', out, re.M)
        print(f"{name:15s} {'PASS' if ok else 'FAIL'}   {cyc.group(1) if cyc else '?'} cyc"
              f"{'' if ok else ' -- tx=' + repr(tx[:8]) + ' x10=' + (m[-1] if m else 'none')}")
        npass += ok; nfail += (not ok)
else:
    print(f"{'yload_sd':15s} SKIP   build sw/bootrom first"); nskip += 1


# yload chains (T2, linux-mmu): quicksort split into two 'YM' frames (the
# first one with entry 0xFFFF_FFFF), so 0x600D needs both halves stored and
# the jump taken from the second. Over the UART the loader acks each frame
# and asks again ("YKYK"); on the SD card the chain is one stream ("KK");
# _badcrc flips a bit in the SECOND frame: the first is acked, the second
# fails, and the UART reloads the whole chain ("KEYKYK").
def chain_bytes(escape=False):
    words, w = {}, 0
    for tok in open(qs).read().split():
        if tok.startswith('@'):
            w = int(tok[1:], 16)
            continue
        words[w] = int(tok, 16)
        w += 1
    lo, hi = min(words), max(words) + 1
    data = b''.join(words.get(i, 0).to_bytes(4, 'little') for i in range(lo, hi))
    half = (len(data) // 2) & ~3
    paths = []
    for k, chunk in enumerate((data[:half], data[half:])):
        pth = os.path.join(HERE, 'img', f'chain{k}.bin')
        open(pth, 'wb').write(chunk)
        paths.append(pth)
    cmd = ['python3', os.path.join(SIM, 'sw', 'bootrom', 'ychain.py'), '--entry', '0',
           '--a1', '0x1234', '--a2', '0x5678', f'{paths[0]}@{4 * lo}',
           f'{paths[1]}@{4 * lo + half}']
    if escape:
        return subprocess.run(cmd + ['--escape'], capture_output=True, text=True).stdout
    return subprocess.run(cmd, capture_output=True).stdout


if os.path.exists(rom) and os.path.exists(qs):
    raw = chain_bytes()
    esc = chain_bytes(escape=True)
    first_len = 22 + int.from_bytes(raw[6:10], 'little') + 4
    for name, args, sd, flip_at, want_tx in (
            ('yload_chain', [], False, None, 'YKYK'),
            ('yload_sd_chain', [], True, None, 'KK'),
            ('yload_sd_chain_badcrc', [], True, first_len + 100, 'KEYKYK')):
        env = dict(os.environ, NO_VCD='1', MAX_CYC='12000000')
        tr = os.path.join(HERE, 'img', name + '.trace')
        env['RTL_TRACE'] = tr
        plus = [f'+BINIT={rom}']
        if sd:
            fr = bytearray(raw)
            if flip_at is not None:
                fr[flip_at] ^= 1
            sdhex = os.path.join(HERE, 'img', name + '.sd.hex')
            sd_image(bytes(fr), sdhex)
            plus += ['+SDCARD', f'+SDINIT={sdhex}']
        if not sd or flip_at is not None:
            env['UART_RX'] = esc
        cwd = os.path.join(HERE, 'img', name + '.d')
        os.makedirs(cwd, exist_ok=True)
        out = subprocess.run([BIN] + plus + args + GLOBAL, cwd=cwd, env=env, capture_output=True,
                             text=True, errors='replace').stdout
        tx = open(os.path.join(cwd, 'sim_uart_tx.txt'), errors='replace').read()
        m = re.findall(r'^0x[0-9a-f]* x10 0x0*([0-9a-f]*)$', open(tr).read(), re.M)
        ok = (tx.startswith(want_tx) and m and m[-1] == '600d'
              and 'SDRAM MODEL ERROR' not in out and 'SD WARNING' not in out)
        cyc = re.search(r'^retired \d+ instructions in (\d+) cycles', out, re.M)
        print(f"{name:15s} {'PASS' if ok else 'FAIL'}   {cyc.group(1) if cyc else '?'} cyc"
              f"{'' if ok else ' -- tx=' + repr(tx[:8]) + ' x10=' + (m[-1] if m else 'none')}")
        npass += ok; nfail += (not ok)
else:
    print(f"{'yload_chain':15s} SKIP   build sw/bootrom first"); nskip += 1
print(f'\n{npass} passed, {nfail} failed, {nskip} skipped')
sys.exit(1 if nfail else 0)
