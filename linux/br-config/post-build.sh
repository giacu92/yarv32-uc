#!/usr/bin/env bash
# Buildroot post-build hook ($1 = target dir). Sets BusyBox's FLAT stack
# explicitly: elf2flt's default is 4 KiB, which hush can overrun (no MMU,
# no guard page -- an overflow silently corrupts the process's own data).
# 16 KiB costs 12 KiB per process.
set -eu
FLTHDR="$HOST_DIR/bin/riscv32-buildroot-linux-uclibc-flthdr"
"$FLTHDR" -s 16384 "$1/bin/busybox"
"$FLTHDR" "$1/bin/busybox"
