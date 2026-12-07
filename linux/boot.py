#!/usr/bin/env python3
"""Boot the yarv32 nommu image on the user-local QEMU, to a shell, and measure.

Machine: QEMU 'virt', RV32 with the MMU off and no F/D (the core is
RV32IMAC + Zicsr + Zifencei, M-mode only), 8 MiB of RAM, no firmware
(-bios none: the kernel runs in M-mode itself).

With -icount shift=0 QEMU advances virtual time by exactly 1 ns per guest
instruction, so the guest's own clock -- printk timestamps and /proc/uptime --
counts instructions: t[s] * 1e9 = instructions retired. That is the number
that projects to a board boot time: cycles = instructions * CPI.

Usage: boot.py [--no-icount] [--mem 8M]
Writes boot-<mode>.log next to this script and prints a summary.
"""
import os, select, subprocess, sys, time

ROOT = os.path.dirname(os.path.abspath(__file__))
QEMU = os.path.join(ROOT, "out/host/bin/qemu-system-riscv32")
IMAGE = os.path.join(ROOT, "out/images/Image")

icount = "--no-icount" not in sys.argv
mem = "8M"
if "--mem" in sys.argv:
    mem = sys.argv[sys.argv.index("--mem") + 1]

cmd = [QEMU, "-M", "virt", "-m", mem, "-bios", "none", "-kernel", IMAGE,
       "-cpu", os.environ.get("QCPU", "rv32,mmu=off,f=false,d=false,zfa=false,zca=true,zcf=false,zcd=false,v=false,h=false,zicboz=false,zicbom=false,zicbop=false,zawrs=false,zfh=false,zfhmin=false,zihintntl=false,zihintpause=false,zba=false,zbb=false,zbc=false,zbs=false,zicond=false,zimop=false,zcmop=false,zacas=false,zama16b=false,zabha=false,sstc=false,svadu=false,svpbmt=false,svnapot=false,svinval=false,smstateen=false,sscofpmf=false"), "-nographic", "-no-reboot",
       # The Image carries its own DT (CONFIG_BUILTIN_DTB, yarv/yarv-qemu): the
       # bootargs come from that DT's /chosen, and QEMU's -append is ignored.
       ]
if icount:
    cmd += ["-icount", "shift=0"]

log = open(os.path.join(ROOT, f"boot-{'icount' if icount else 'free'}-{mem}.log"), "w")
log.write(" ".join(cmd) + "\n")
t0 = time.time()
p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
buf = b""
state = "boot"
t_shell = None
deadline = t0 + 600
# Typed as soon as the kernel hands over to init, i.e. while the CPU is still
# busy loading /bin/sh: hush finds it waiting when it prints its prompt, so no
# idle time (which -icount does not turn into instructions) sneaks in. The
# markers go through /dev/kmsg because printk timestamps have 1 us = 1000
# instruction resolution, against /proc/uptime's 10 ms. `echo` is a hush
# builtin (no fork), so marker cost is negligible; the devtmpfs mount before
# M1 is a fork+exec, and the M2..M3 bracket around an identical-cost mount
# measures it, so:  prompt ~= t(M1) - (t(M3) - t(M2)).
early = (b"mount -t devtmpfs dev /dev; echo M1 >/dev/kmsg; echo M2 >/dev/kmsg; "
         b"mount -t proc proc /proc; echo M3 >/dev/kmsg; dmesg\n")
script = [b"free\n", b"cat /proc/meminfo\n", b"ls /\n", b"ls -l /bin\n", b"echo hello from userspace\n",
          b"uname -a\n", b"cat /proc/cpuinfo\n", b"sh -c 'sh -c \"ps; cat /proc/meminfo\"'\n", b"echo BOOTPY-DONE\n"]
sent_early = False

while time.time() < deadline:
    r, _, _ = select.select([p.stdout], [], [], 1.0)
    if r:
        chunk = os.read(p.stdout.fileno(), 4096)
        if not chunk:
            break
        buf += chunk
        log.write(chunk.decode(errors="replace"))
        log.flush()
        if not sent_early and b"as init process" in buf:
            p.stdin.write(early); p.stdin.flush(); sent_early = True
        if state == "boot":
            if buf.rstrip().endswith(b"login:"):
                t_login = time.time() - t0
                p.stdin.write(b"root\n"); p.stdin.flush()
                state = "wait-prompt"
            elif b"Please press Enter" in buf:
                p.stdin.write(b"\n"); p.stdin.flush()
                state = "wait-prompt"
            elif buf.rstrip().endswith(b"#") or buf.rstrip().endswith(b"$"):
                state = "wait-prompt"
        if state == "wait-prompt" and buf.rstrip().endswith(b"#"):
            t_shell = time.time() - t0
            state = "cmds"
            for line in script:
                p.stdin.write(line); p.stdin.flush()
                time.sleep(1.0)
    if p.poll() is not None or b"\nBOOTPY-DONE" in buf:
        break
try:
    p.kill()
except Exception:
    pass
log.close()
print(f"host wall time to shell prompt: {t_shell}")
print(f"log: {log.name}")
