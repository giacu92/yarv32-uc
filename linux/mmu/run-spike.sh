#!/usr/bin/env bash
# Boot the MMU image set on Spike: M/S/U, Sv32, no PMP regions, no F/D.
# The two -m regions: a 4 KiB "loader ROM" holding the handoff stub, and the
# 8 MiB RAM. Extra args go to Spike (-l, --instructions=N, ...).
S=/home/giacomo/yarv-uc/sim/cosim/riscv-isa-sim-install/bin/spike
exec $S --isa=rv32imac_zicsr_zifencei_zicntr --priv=msu --pmpregions=0 \
     -m0x70000000:0x1000,0x80000000:0x800000 "$@" \
     /home/giacomo/yarv-linux/mmu/boot-spike.elf
