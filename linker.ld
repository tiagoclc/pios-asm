ENTRY(_start)
SECTIONS
{
    . = 0x80000;
    .text : { *(.text.boot) *(.text) }
    .rodata : { *(.rodata) }
    .data : { *(.data) }
    .bss : {
        . = ALIGN(8);
        __bss_start = .;
        *(.bss)
        . = ALIGN(8);
        __bss_end = .;
    }
    /* PIA_BASE: 0x10000000 em todas as placas (boot.S);
       a cache PiOSFS v4 nao pode invadir a zona .pia */
    ASSERT(__bss_end < 0x10000000, "BSS invade PIA_BASE")
}
