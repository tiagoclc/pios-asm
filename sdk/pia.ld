/* pia.ld - app .pia carregado em endereco fixo (docs/PIA.md).
 * Codigo+dados cabem em 1 MiB; .bss fica a seguir na area
 * reservada de 4 MiB (zerada pelo carregador) e a pilha no
 * topo da area. Usar com ld.lld -T sdk/pia.ld. */
ENTRY(pia_entrada)
SECTIONS
{
    . = 0x08000000;
    .text   : { *(.text) *(.text.*) }
    .rodata : { *(.rodata) *(.rodata.*) }
    .data   : { *(.data) *(.data.*) }
    .bss    : { *(.bss) *(.bss.*) *(COMMON) }
    /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }
}
