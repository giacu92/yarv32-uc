/* Linker script for riscv-tests' `v` environment on the Linux SoC sim.
 *
 * Replaces riscv-tests' env/v/link.ld, which is the same layout based at
 * 0x8000_0000. Here the base is 0 (one unified SDRAM space, booted by
 * bootrom_jump0.hex into address 0), matching DRAM_BASE = 0 from prelude.h.
 * The only other change is that `.tohost` is pinned at 0x2000 instead of
 * following .text.init at the next 4 KiB boundary (0x1000), so the runner
 * reads every verdict at the same PROBE=0x2000 as the p environment, and
 * .bss is page-aligned explicitly (see below).
 *
 *   0x0000  .text.init   entry.S: reset, M-mode trap vector, pop_tf,
 *                        trap_entry (M-mode only; user VA page 0 is never
 *                        mapped -- vm.c asserts addr >= PGSIZE)
 *   0x2000  .tohost      tohost / fromhost
 *           .text        test body (user code) + vm.c + string.c
 *           .data        test data
 *   4K-aligned .bss      page tables, freelist, user_mapping (emitted as zeros)
 *   _end + 16 KiB        kernel stack top (entry.S: STACK_TOP)
 *
 * vm.c backs user pages with physical pages 64..126 (PA 0x40000..0x7EFFF),
 * so everything up to the stack top must stay below 0x40000; asserted below.
 *
 * .bss IS in the image, as explicit zeros (test_v.mk converts the ELF with
 * --set-section-flags .bss=alloc,load,contents): upstream relies on its ELF
 * loader to zero it -- entry.S never clears it, and vm.c's page tables, free
 * list and user_mapping live there -- while the SoC's SDRAM model starts
 * filled with a non-zero pattern. The image is therefore larger than 16 KiB,
 * so the runner passes +NOPROBE (see sim/soc/compliance.py).
 */
OUTPUT_ARCH("riscv")
ENTRY(_start)

SECTIONS
{
  . = 0x00000000;
  .text.init : { *(.text.init) }
  . = 0x2000;
  .tohost : { *(.tohost) }
  .text : { *(.text) *(.text.*) }
  .data : { *(.data) *(.data.*) *(.sdata .sdata.*) *(.rodata .rodata.*) *(.srodata .srodata.*) }
  /* Page-aligned on purpose (upstream gets the same from pt[]'s alignment):
   * kernel state must never share a page with anything the user test maps,
   * or evict()'s write-back of a dirty user page would restore a stale copy
   * of it, and its memcmp would see kernel-side changes on a page the user
   * never wrote and fail assert(PTE_D). */
  . = ALIGN(0x1000);
  .bss : { *(.bss) *(.bss.*) *(.sbss .sbss.*) *(COMMON) }
  _end = .;

  /DISCARD/ : {
    *(.comment)
    *(.note .note.*)
    *(.eh_frame .eh_frame_hdr)
  }
}
ASSERT(_end + 0x4000 <= 0x40000, "v env image + kernel stack overlap vm.c's user page pool at 0x40000")
ASSERT(ADDR(.text.init) + SIZEOF(.text.init) <= 0x2000, ".text.init runs into tohost at 0x2000")
