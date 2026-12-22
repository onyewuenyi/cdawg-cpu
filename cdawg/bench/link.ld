ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text   : { *(.text.init) *(.text .text.*) }
  .tohost : { *(.tohost) }
  .data   : { *(.rodata .rodata.* .srodata .srodata.*) *(.data .data.* .sdata .sdata.*) }
  .bss    : { *(.sbss .sbss.* .bss .bss.* COMMON) }
}
