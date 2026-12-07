#!/usr/bin/env bash
# Boot the Spike variant of the M10 nommu kernel. Interactive: the console is
# Spike's ns16550 on stdin/stdout. Extra args are passed to Spike (e.g. -l,
# --instructions=N).
S=/home/giacomo/yarv-uc/sim/cosim/riscv-isa-sim-install/bin/spike
exec $S --isa=rv32imac_zicsr_zifencei --priv=mu -m0x80000000:0x800000 "$@" \
     /home/giacomo/yarv-linux/spike/Image.elf
