# yarv32 MMU kernel (T1): allnoconfig + exactly these. 6.18 LTS, S-mode under
# OpenSBI, Sv32, rv32imac, no FPU, 7 MiB for Linux. Size choices follow
# linux-yarv-nommu.frag where they apply. Expanded by build-mmu.sh into
# linux-yarv-mmu.config.
CONFIG_NONPORTABLE=y
CONFIG_ARCH_RV32I=y
CONFIG_MMU=y
# CONFIG_ARCH_VIRT is not set
CONFIG_RISCV_ISA_C=y
# CONFIG_FPU is not set
# CONFIG_SMP is not set
CONFIG_RISCV_SBI=y
# CONFIG_RISCV_SBI_V01 is not set
CONFIG_RISCV_TIMER=y
CONFIG_RISCV_EMULATED_UNALIGNED_ACCESS=y
CONFIG_CC_OPTIMIZE_FOR_SIZE=y
CONFIG_EXPERT=y
CONFIG_MULTIUSER=y
CONFIG_PRINTK=y
CONFIG_PRINTK_TIME=y
CONFIG_LOG_BUF_SHIFT=12
CONFIG_BLK_DEV_INITRD=y
CONFIG_BINFMT_ELF=y
CONFIG_BINFMT_SCRIPT=y
CONFIG_TTY=y
CONFIG_SERIAL_8250=y
CONFIG_SERIAL_8250_CONSOLE=y
CONFIG_SERIAL_OF_PLATFORM=y
CONFIG_SERIAL_EARLYCON=y
CONFIG_SERIAL_EARLYCON_RISCV_SBI=y
CONFIG_SERIAL_8250_NR_UARTS=1
CONFIG_SERIAL_8250_RUNTIME_UARTS=1
CONFIG_DEVTMPFS=y
CONFIG_DEVTMPFS_MOUNT=y
CONFIG_PROC_FS=y
CONFIG_SYSFS=y
CONFIG_SIFIVE_PLIC=y
CONFIG_SLUB_TINY=y
# The external initramfs is an uncompressed cpio: no decompressors needed.
# CONFIG_RD_GZIP is not set
# CONFIG_RD_BZIP2 is not set
# CONFIG_RD_LZMA is not set
# CONFIG_RD_XZ is not set
# CONFIG_RD_LZO is not set
# CONFIG_RD_LZ4 is not set
# CONFIG_RD_ZSTD is not set
# Not listed on purpose (build-mmu.sh rejects fragment lines that do not
# survive allnoconfig): EARLY_PRINTK (no such symbol on riscv),
# INITRAMFS_COMPRESSION_NONE (only exists with a built-in INITRAMFS_SOURCE),
# RISCV_APLIC/RISCV_IMSIC off (selected by arch/riscv/Kconfig).
CONFIG_SHMEM=y
CONFIG_TMPFS=y
# ---- tick (D83, 2026-12-07): HZ=100, periodic tick. 250 Hz spent ~10 % of
# the CPU in the tick (~20k cycles each); board CoreMark 59.93 -> 63.94 it/s.
# CONFIG_HZ_250 is not set
CONFIG_HZ_100=y
