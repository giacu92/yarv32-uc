#!/usr/bin/env bash
# Boot the MMU image set on QEMU riscv32 'virt', CPU restricted to the yarv32
# core: rv32imac + zicsr/zifencei/zicntr, M/S/U, Sv32, no F/D, no PMP, no
# Sstc, no zihpm. -bios none: the generic loader puts every blob at the fixed
# layout and starts the hart on the boot ELF's stub (ignores QEMU's own DTB).
Q=/home/giacomo/yarv-linux/out/host/bin/qemu-system-riscv32
CPU=rv32,f=false,d=false,pmp=false,sstc=false,zihpm=false,h=false,v=false
CPU=$CPU,zicbom=false,zicboz=false,zicbop=false,svadu=false,zawrs=false,zfa=false
exec $Q -M virt -m 8M -smp 1 -cpu $CPU -bios none -nographic \
     -device loader,file=/home/giacomo/yarv-linux/mmu/boot-qemu.elf,cpu-num=0 "$@"
