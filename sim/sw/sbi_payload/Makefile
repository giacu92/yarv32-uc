# T4 S-mode payload for OpenSBI (see payload.S). Output: build/payload.bin
# No C in -march: with C the linker relaxes calls to c.jal and leaves
# s_trap (.align 2 under .option norvc) halfword-aligned; stvec ignores
# BASE[1:0], so every S trap then lands 2 bytes early (hangs at "ticks:").
RISCV_PREFIX ?= $(HOME)/_toolchains/riscv32-ilp32d--glibc--stable-2025.08-1/bin/riscv32-buildroot-linux-gnu

build/payload.bin: build/payload.elf
	$(RISCV_PREFIX)-objcopy -O binary $< $@

build/payload.elf: payload.S link.ld
	mkdir -p build
	$(RISCV_PREFIX)-gcc -march=rv32ima_zicsr -mabi=ilp32 -nostdlib -ffreestanding -static -no-pie -Wl,-N -T link.ld -o $@ payload.S

clean:
	rm -f build/payload.elf build/payload.bin
.PHONY: clean
