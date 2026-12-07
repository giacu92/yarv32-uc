#!/usr/bin/env bash
# Build /bin/coremark for the yarv MMU Linux rootfs: static musl binary,
# CLOCK_MONOTONIC timing (core_portme.*), unmodified EEMBC sources from
# sim/sw/coremark/eembc. Output: ./coremark (stripped).
# Toolchain: the Buildroot musl cross compiler built by build-mmu.sh.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
EEMBC=$HERE/../../sim/sw/coremark/eembc
CROSS=${CROSS:-$HOME/yarv-linux/out-mmu/host/bin/riscv32-linux-}
ITER=${ITERATIONS:-2000}
FLAGS="-O3 -static"
${CROSS}gcc $FLAGS -I"$HERE" -I"$EEMBC" \
    -DITERATIONS=$ITER -DPERFORMANCE_RUN=1 -DFLAGS_STR="\"$FLAGS\"" \
    "$EEMBC"/core_list_join.c "$EEMBC"/core_main.c "$EEMBC"/core_matrix.c \
    "$EEMBC"/core_state.c "$EEMBC"/core_util.c "$HERE"/core_portme.c \
    -o "$HERE"/coremark.unstripped
${CROSS}strip -o "$HERE"/coremark "$HERE"/coremark.unstripped
rm -f "$HERE"/coremark.unstripped
