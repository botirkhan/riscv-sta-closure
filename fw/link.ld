/* link.ld - one image for QEMU `virt` and the RV32I SoC.
 * Everything (code, read-only data, data, bss, stack) lives in the first
 * 8 KB of RAM at 0x8000_0000: QEMU loads the ELF there and jumps to _start;
 * the SoC resets to 0x8000_0000 with the same bytes preloaded in RAM. */
OUTPUT_ARCH("riscv")
ENTRY(_start)

RAM_SIZE   = 8K;
STACK_SIZE = 1K;

MEMORY
{
  RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 8K
}

SECTIONS
{
  .text : {
    KEEP(*(.text.init))          /* _start must be first: reset PC */
    *(.text .text.*)
  } > RAM

  .rodata : ALIGN(4) {
    *(.rodata .rodata.* .srodata .srodata.*)
  } > RAM

  .data : ALIGN(4) {
    __data_start = .;
    *(.data .data.*)
    __global_pointer$ = . + 0x800;
    *(.sdata .sdata.*)
    . = ALIGN(4);
    __data_end = .;
  } > RAM

  .bss (NOLOAD) : ALIGN(4) {
    __bss_start = .;
    *(.sbss .sbss.* .bss .bss.* COMMON)
    . = ALIGN(4);
    __bss_end = .;
  } > RAM

  _end = .;
  __stack_top = ORIGIN(RAM) + RAM_SIZE;
  ASSERT(_end + STACK_SIZE <= __stack_top, "image + stack does not fit in 8 KB")

  /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) *(.eh_frame*) }
}
