.section .text,"ax",@progbits
// ============================================================
// hal.S - Camada de hardware multi-placa (Pi 3 / Pi 4 / Pi 5)
// Desenvolvido por tiagoclc.
//
// O mesmo codigo-fonte compila tres imagens (Makefile):
//   kernel8.img       PIOS_BOARD=3  Pi 3  BCM2837 Cortex-A53
//   kernel8-2711.img  PIOS_BOARD=4  Pi 4  BCM2711 Cortex-A72
//   kernel_2712.img   PIOS_BOARD=5  Pi 5  BCM2712 Cortex-A76 + RP1
// A placa e DETETADA no arranque (hal_detect, chamado de
// boot.S com o x0 que o firmware entrega):
//   1. device tree (FDT) do firmware: propriedade "compatible"
//      da raiz com brcm,bcm2837 / bcm2711 / bcm2712;
//   2. MIDR_EL1 (parte do nucleo): 0xD03=A53, 0xD08=A72,
//      0xD0B=A76 - funciona mesmo sem DT (ex.: QEMU -kernel);
//   3. placa de compilacao (PIOS_BOARD), ultimo recurso.
// hal_board / hal_board_source ficam consultaveis por todo o
// sistema (shell "placa"/"info"; gancho p/ Configuracoes >
// Sobre em docs/PLACAS.md). Se a placa detetada nao for a da
// imagem compilada, hal_board_mismatch=1: os drivers compilados
// sao os da imagem, nao os da placa - dito, nao escondido.
//
// ESTADO HONESTO: so o Pi 3 esta provado (QEMU raspi3b).
// Pi 4/Pi 5: tabelas de enderecos + deteccao + GIC + layout
// prontos; drivers que nao existem devolvem erro claro via
// hal_driver_status (2 = estrutura sem driver), nunca fingem.
// Pi 5 nao tem framebuffer legado por mailbox nem H.264 por
// hardware (tem HEVC); GPIO/USB/Ethernet vivem no RP1 atras
// de PCIe (janela do firmware, pciex4_reset=0 no config.txt).
// Ver docs/PLACAS.md para a matriz completa e ordem de teste.
// ============================================================

// PIOS_BOARD_ASM vem do boot.S (.include nao pre-processa).

// Bases por placa: no kernel vem do boot.S; em compilacao
// isolada (testes) derivam da placa (omissao: Pi 3).
.ifndef PIOS_BOARD_ASM
#ifdef PIOS_BOARD
.equ PIOS_BOARD_ASM, PIOS_BOARD
#else
.equ PIOS_BOARD_ASM, 3
#endif
// via .include o pre-processador nao corre: montam as
// duas linhas .equ e ganha a ultima (Pi 3); quem inclui
// p/ outra placa define PIOS_BOARD_ASM antes.
.endif
.ifndef PERIPHERAL_BASE
.if PIOS_BOARD_ASM == 4
.equ PERIPHERAL_BASE, 0xFE000000
.elseif PIOS_BOARD_ASM == 5
.equ PERIPHERAL_BASE, 0x107C000000
.else
.equ PERIPHERAL_BASE, 0x3F000000
.endif
.endif

// ---- campos da tabela por placa (hal_field) ----
.equ HAL_F_PERI,   0    // base de perifericos do SoC
.equ HAL_F_GPIO,   1
.equ HAL_F_UART,   2    // PL011 principal/depuracao
.equ HAL_F_MBOX,   3    // mailbox VideoCore (tags)
.equ HAL_F_EMMC,   4    // controlador do cartao SD
.equ HAL_F_USB,    5    // DWC2 (Pi3/Pi4) / xHCI RP1 (Pi5)
.equ HAL_F_ETH,    6    // LAN9514=0 via USB / GENET / RP1 GEM
.equ HAL_F_IRQ,    7    // controlador local (Pi3) / GICD
.equ HAL_F_GICC,   8    // interface de CPU do GIC (0 no Pi3)
.equ HAL_F_PM,     9    // watchdog/reset
.equ HAL_F_RP1,    10   // base RP1 (so Pi5; 0 nos outros)
.equ HAL_F_CAPS,   11   // bits HAL_CAP_*
.equ HAL_F_RAM_MB, 12   // RAM tipica (informativo)
.equ HAL_F_USBGADGET, 13 // DWC2 gadget USB-C (Pi4/Pi5; Pi3 so Zero/3A+)
.equ HAL_F_N,      14

.equ HAL_CAP_UART,  (1 << 0)
.equ HAL_CAP_GPIO,  (1 << 1)
.equ HAL_CAP_MBOXFB,(1 << 2)   // framebuffer legado por mailbox
.equ HAL_CAP_SD,    (1 << 3)
.equ HAL_CAP_USB,   (1 << 4)
.equ HAL_CAP_ETH,   (1 << 5)
.equ HAL_CAP_GIC,   (1 << 6)
.equ HAL_CAP_LOCALIRQ,(1 << 7)
.equ HAL_CAP_RP1,   (1 << 8)
.equ HAL_CAP_KMS,   (1 << 9)   // caminho futuro KMS/DRM
.equ HAL_CAP_H264HW,(1 << 10)  // H.264 por hardware (Pi3/Pi4)
.equ HAL_CAP_HEVCHW,(1 << 11)  // HEVC por hardware (Pi5)
.equ HAL_CAP_USBGADGET,(1 << 12) // DWC2 gadget exposto (nao Pi3B/3B+)

// ---- subsistemas (hal_driver_status) ----
.equ HAL_SUB_UART, 0
.equ HAL_SUB_GPIO, 1
.equ HAL_SUB_FB,   2
.equ HAL_SUB_SD,   3
.equ HAL_SUB_USB,  4
.equ HAL_SUB_ETH,  5
.equ HAL_SUB_IRQ,  6
.equ HAL_SUB_WIFI, 7
.equ HAL_SUB_BT,   8
.equ HAL_SUB_AUDIO,9
.equ HAL_SUB_USBGADGET,10 // depuracao CDC-ACM (usbgadget.S)
.equ HAL_SUB_N,    11
// estado: 0 implementado, 1 parcial/offset partilhado por
// provar, 2 estrutura sem driver (erro honesto), 3 n/a

// ------------------------------------------------------------
// hal_detect: x0 = ponteiro DTB do firmware (ou 0).
// Preenche hal_board (3/4/5/0), hal_board_source
// (1=DT, 2=MIDR, 3=compilacao), hal_dtb_ptr, hal_midr,
// hal_board_mismatch. Nao usa pilha nem chama nada: seguro
// logo no arranque, antes de UART/framebuffer.
// ------------------------------------------------------------
hal_detect:
    adrp    x1, hal_dtb_ptr
    add     x1, x1, :lo12:hal_dtb_ptr
    str     x0, [x1]
    mrs     x1, midr_el1
    adrp    x2, hal_midr
    add     x2, x2, :lo12:hal_midr
    str     x1, [x2]
    // --- 1. device tree ---
    cbz     x0, hal_detect_midr
    tst     x0, #3
    b.ne    hal_detect_midr
    ldr     w1, [x0]                // magic (big-endian)
    rev     w1, w1
    movz    w2, #65261
    movk    w2, #53261, lsl #16
    cmp     w1, w2
    b.ne    hal_detect_midr
    ldr     w1, [x0, #4]            // totalsize
    rev     w1, w1
    cmp     w1, #64
    b.lt    hal_detect_midr
    movz    w2, #0           // teto 1 MiB: DT absurdo nao
    movk    w2, #16, lsl #16
    cmp     w1, w2                  // pode fazer-nos ler RAM toda
    b.gt    hal_detect_midr
    mov     x9, x0                  // x9 = dtb
    add     x10, x0, w1, uxtw       // x10 = fim do DTB
    ldr     w1, [x0, #8]            // off_dt_struct
    rev     w1, w1
    add     x11, x9, w1, uxtw       // x11 = cursor da estrutura
    ldr     w1, [x0, #36]           // size_dt_struct
    rev     w1, w1
    add     x12, x11, w1, uxtw       // x12 = fim da estrutura
    cmp     x12, x10
    b.gt    hal_detect_midr
    ldr     w1, [x0, #12]           // off_dt_strings
    rev     w1, w1
    add     x13, x9, w1, uxtw       // x13 = bloco de strings
    ldr     w1, [x0, #32]           // size_dt_strings
    rev     w1, w1
    add     x14, x13, w1, uxtw       // x14 = fim das strings
    cmp     x14, x10
    b.gt    hal_detect_midr
hal_dt_loop:
    add     x1, x11, #4
    cmp     x1, x12
    b.gt    hal_detect_midr
    ldr     w1, [x11], #4
    rev     w1, w1                  // token
    cmp     w1, #1                  // FDT_BEGIN_NODE: saltar nome
    b.eq    hal_dt_node
    cmp     w1, #3                  // FDT_PROP
    b.eq    hal_dt_prop
    cmp     w1, #9                  // FDT_END
    b.eq    hal_detect_midr
    cmp     w1, #2                  // FDT_END_NODE
    b.eq    hal_dt_loop
    cmp     w1, #4                  // FDT_NOP
    b.eq    hal_dt_loop
    b       hal_detect_midr          // token desconhecido: desiste
hal_dt_node:
    // nome terminado em NUL, alinhado a 4
1:  cmp     x11, x12
    b.ge    hal_detect_midr
    ldrb    w1, [x11], #1
    cbnz    w1, 1b
    add     x11, x11, #3
    and     x11, x11, #-4
    b       hal_dt_loop
hal_dt_prop:
    add     x1, x11, #8
    cmp     x1, x12
    b.gt    hal_detect_midr
    ldr     w15, [x11], #4          // len
    rev     w15, w15
    ldr     w16, [x11], #4          // nameoff
    rev     w16, w16
    add     x17, x13, w16, uxtw     // nome da propriedade
    cmp     x17, x14
    b.ge    hal_detect_midr
    // nome == "compatible"?
    adrp    x1, hal_str_compatible
    add     x1, x1, :lo12:hal_str_compatible
    mov     x2, x17
1:  ldrb    w3, [x1], #1
    ldrb    w4, [x2], #1
    cmp     w3, w4
    b.ne    hal_dt_skip_prop
    cbnz    w3, 1b
    // valor em x11, comprimento w15: procurar bcm2837/2711/2712
    mov     x0, x11
    mov     w1, w15
    adrp    x2, hal_str_bcm2837
    add     x2, x2, :lo12:hal_str_bcm2837
    bl      hal_contains
    cbnz    w0, hal_dt_pi3
    mov     x0, x11
    mov     w1, w15
    adrp    x2, hal_str_bcm2711
    add     x2, x2, :lo12:hal_str_bcm2711
    bl      hal_contains
    cbnz    w0, hal_dt_pi4
    mov     x0, x11
    mov     w1, w15
    adrp    x2, hal_str_bcm2712
    add     x2, x2, :lo12:hal_str_bcm2712
    bl      hal_contains
    cbnz    w0, hal_dt_pi5
hal_dt_skip_prop:
    add     x11, x11, w15, uxtw
    add     x11, x11, #3
    and     x11, x11, #-4
    b       hal_dt_loop
hal_dt_pi3:
    mov     w0, #3
    b       hal_dt_found
hal_dt_pi4:
    mov     w0, #4
    b       hal_dt_found
hal_dt_pi5:
    mov     w0, #5
hal_dt_found:
    mov     w1, #1                  // fonte = DT
    b       hal_detect_store
    // --- 2. MIDR_EL1: parte do nucleo ---
hal_detect_midr:
    adrp    x0, hal_midr
    add     x0, x0, :lo12:hal_midr
    ldr     x0, [x0]
    lsr     x0, x0, #4
    and     w0, w0, #0xFFF          // PartNum
    mov     w1, #0xD03              // Cortex-A53
    cmp     w0, w1
    b.eq    hal_midr_pi3
    mov     w1, #0xD08              // Cortex-A72
    cmp     w0, w1
    b.eq    hal_midr_pi4
    mov     w1, #0xD0B              // Cortex-A76
    cmp     w0, w1
    b.eq    hal_midr_pi5
    // --- 3. placa de compilacao ---
    mov     w0, #PIOS_BOARD_ASM
    mov     w1, #3
    b       hal_detect_store
hal_midr_pi3:
    mov     w0, #3
    mov     w1, #2
    b       hal_detect_store
hal_midr_pi4:
    mov     w0, #4
    mov     w1, #2
    b       hal_detect_store
hal_midr_pi5:
    mov     w0, #5
    mov     w1, #2
hal_detect_store:
    adrp    x2, hal_board
    add     x2, x2, :lo12:hal_board
    str     w0, [x2]
    adrp    x2, hal_board_source
    add     x2, x2, :lo12:hal_board_source
    str     w1, [x2]
    mov     w1, #PIOS_BOARD_ASM
    cmp     w0, w1
    cset    w1, ne
    adrp    x2, hal_board_mismatch
    add     x2, x2, :lo12:hal_board_mismatch
    str     w1, [x2]
    ret

// hal_contains: x0=haystack x1=len w2.. x2=needle (asciz)
// -> w0=1 se needle aparece dentro de haystack[0..len).
// Nao chama nada; usa x3-x8.
hal_contains:
    mov     x3, #0                  // comprimento da agulha
1:  ldrb    w4, [x2, x3]
    cbz     w4, 2f
    add     x3, x3, #1
    b       1b
2:  cbz     x3, hal_contains_yes
    cmp     x1, x3
    b.lt    hal_contains_no
    sub     x4, x1, x3              // ultima posicao inicial
    mov     x5, #0                  // i
3:  mov     x6, #0                  // j
4:  cmp     x6, x3
    b.ge    hal_contains_yes
    add     x7, x5, x6
    ldrb    w7, [x0, x7]
    ldrb    w8, [x2, x6]
    cmp     w7, w8
    b.ne    5f
    add     x6, x6, #1
    b       4b
5:  add     x5, x5, #1
    cmp     x5, x4
    b.le    3b
hal_contains_no:
    mov     w0, #0
    ret
hal_contains_yes:
    mov     w0, #1
    ret

// hal_table_ptr -> x0 = tabela da placa detetada (ou da
// compilacao se deteccao ainda nao correu / placa estranha)
hal_table_ptr:
    adrp    x0, hal_board
    add     x0, x0, :lo12:hal_board
    ldr     w0, [x0]
    cmp     w0, #4
    b.eq    1f
    cmp     w0, #5
    b.eq    2f
    adrp    x0, hal_table_pi3
    add     x0, x0, :lo12:hal_table_pi3
    ret
1:  adrp    x0, hal_table_pi4
    add     x0, x0, :lo12:hal_table_pi4
    ret
2:  adrp    x0, hal_table_pi5
    add     x0, x0, :lo12:hal_table_pi5
    ret

// hal_field: w0=campo HAL_F_* -> x0=valor (0 se invalido)
hal_field:
    cmp     w0, #HAL_F_N
    b.hs    1f
    stp     x29, x30, [sp, #-16]!
    mov     w1, w0
    bl      hal_table_ptr
    ldr     x0, [x0, w1, uxtw #3]
    ldp     x29, x30, [sp], #16
    ret
1:  mov     x0, #0
    ret

// hal_driver_status: w0=subsistema -> w0=estado (ver topo);
// subsistema invalido -> 2 (sem driver, erro honesto)
hal_driver_status:
    cmp     w0, #HAL_SUB_N
    b.hs    2f
    stp     x29, x30, [sp, #-16]!
    mov     w1, w0
    adrp    x0, hal_board
    add     x0, x0, :lo12:hal_board
    ldr     w0, [x0]
    cmp     w0, #4
    b.eq    3f
    cmp     w0, #5
    b.eq    4f
    adrp    x0, hal_status_pi3
    add     x0, x0, :lo12:hal_status_pi3
    b       5f
3:  adrp    x0, hal_status_pi4
    add     x0, x0, :lo12:hal_status_pi4
    b       5f
4:  adrp    x0, hal_status_pi5
    add     x0, x0, :lo12:hal_status_pi5
5:  ldrb    w0, [x0, w1, uxtw]
    ldp     x29, x30, [sp], #16
    ret
2:  mov     w0, #2
    ret

// hal_board_name -> x0 = "Raspberry Pi N (BCMxxxx ...)"
hal_board_name:
    adrp    x0, hal_board
    add     x0, x0, :lo12:hal_board
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    3f
    cmp     w0, #4
    b.eq    4f
    cmp     w0, #5
    b.eq    5f
    adrp    x0, hal_name_unknown
    add     x0, x0, :lo12:hal_name_unknown
    ret
3:  adrp    x0, hal_name_pi3
    add     x0, x0, :lo12:hal_name_pi3
    ret
4:  adrp    x0, hal_name_pi4
    add     x0, x0, :lo12:hal_name_pi4
    ret
5:  adrp    x0, hal_name_pi5
    add     x0, x0, :lo12:hal_name_pi5
    ret

// hal_board_source_name -> x0 = como foi detetada
hal_board_source_name:
    adrp    x0, hal_board_source
    add     x0, x0, :lo12:hal_board_source
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    adrp    x0, hal_src_build
    add     x0, x0, :lo12:hal_src_build
    ret
1:  adrp    x0, hal_src_dt
    add     x0, x0, :lo12:hal_src_dt
    ret
2:  adrp    x0, hal_src_midr
    add     x0, x0, :lo12:hal_src_midr
    ret

// hal_print_board: linha de diagnostico na consola serie
// (usa print_string/print_dec de boot.S)
hal_print_board:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, hal_msg_board
    add     x0, x0, :lo12:hal_msg_board
    bl      print_string
    bl      hal_board_name
    bl      print_string
    adrp    x0, hal_msg_via
    add     x0, x0, :lo12:hal_msg_via
    bl      print_string
    bl      hal_board_source_name
    bl      print_string
    adrp    x0, hal_msg_build
    add     x0, x0, :lo12:hal_msg_build
    bl      print_string
    mov     x0, #PIOS_BOARD_ASM
    bl      print_dec
    adrp    x0, hal_msg_close
    add     x0, x0, :lo12:hal_msg_close
    bl      print_string
    adrp    x0, hal_board_mismatch
    add     x0, x0, :lo12:hal_board_mismatch
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, hal_msg_mismatch
    add     x0, x0, :lo12:hal_msg_mismatch
    bl      print_string
1:  mov     w0, #'\n'
    bl      putc
    ldp     x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// MMU identidade minima (todas as placas).
// Sem MMU, os acessos sao Device-nGnRnE e qualquer acesso
// nao alinhado falha - o stub do QEMU raspi4b expoe isso
// (codigo existente tem estruturas nao alinhadas a 8).
// Mapa identidade: RAM = Normal nao-cacheavel (sem problemas
// de coerencia com DMA/mailbox, desempenho como hoje),
// perifericos = Device. Granulo 4K, VA 39 bits (T0SZ=25,
// comeca no nivel 1, blocos de 1 GiB; primeiro GiB partido
// em blocos de 2 MiB para separar RAM de 0x3F000000 no Pi 3).
// hal_mmu_init constroi as tabelas (nucleo 0, apos BSS) e
// liga; hal_mmu_enable so liga (nucleos secundarios).
// ------------------------------------------------------------
hal_mmu_init:
    stp     x19, x30, [sp, #-16]!
    // limpar L1+L2 (8 KiB)
    adrp    x0, hal_pg_l1
    add     x0, x0, :lo12:hal_pg_l1
    mov     x1, #1024
1:  str     xzr, [x0], #8
    subs    x1, x1, #1
    b.ne    1b
    // L2: blocos 2 MiB do primeiro GiB
    adrp    x19, hal_pg_l2
    add     x19, x19, :lo12:hal_pg_l2
    mov     x0, #0                  // indice
2:  lsl     x1, x0, #21             // endereco fisico
    // Pi 3: >= 0x3F000000 e periferico (Device); resto RAM.
    // Pi4/Pi5: primeiro GiB e todo RAM.
    adrp    x2, hal_board
    add     x2, x2, :lo12:hal_board
    ldr     w2, [x2]
    cmp     w2, #3
    b.ne    3f
    movz    x3, #(PERIPHERAL_BASE & 0xFFFF)
    movk    x3, #((PERIPHERAL_BASE >> 16) & 0xFFFF), lsl #16
    movk    x3, #((PERIPHERAL_BASE >> 32) & 0xFFFF), lsl #32
    cmp     x1, x3
    b.hs    4f
3:  mov     x3, #0x701              // bloco Normal: AF|SH inner|attr0|01
    b       5f
4:  mov     x3, #0x405              // bloco Device: AF|attr1|01
5:  orr     x1, x1, x3
    str     x1, [x19, x0, lsl #3]
    add     x0, x0, #1
    cmp     x0, #512
    b.lt    2b
    // L1[0] -> L2 (descritor de tabela)
    adrp    x0, hal_pg_l1
    add     x0, x0, :lo12:hal_pg_l1
    adrp    x1, hal_pg_l2
    add     x1, x1, :lo12:hal_pg_l2
    orr     x1, x1, #3
    str     x1, [x0]
    // L1[1..3]: 1-4 GiB. Pi 4: perifericos em 0xFC-0xFF
    // (GENET/GIC/DWC2) = Device no bloco 3; Pi 3/Pi 5 RAM.
    mov     x2, #1
6:  lsl     x1, x2, #30
    mov     x3, #0x701
    adrp    x4, hal_board
    add     x4, x4, :lo12:hal_board
    ldr     w4, [x4]
    cmp     w4, #4
    b.ne    7f
    cmp     x2, #3
    b.ne    7f
    mov     x3, #0x405
7:  orr     x1, x1, x3
    str     x1, [x0, x2, lsl #3]
    add     x2, x2, #1
    cmp     x2, #4
    b.lt    6b
    // Pi 5: SoC 0x107C000000 (L1 indice 65) e RP1
    // 0x1F00000000 (indice 124), ambos Device 1 GiB.
    adrp    x4, hal_board
    add     x4, x4, :lo12:hal_board
    ldr     w4, [x4]
    cmp     w4, #5
    b.ne    8f
    movz    x1, #(PERIPHERAL_BASE & 0xFFFF)
    movk    x1, #((PERIPHERAL_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((PERIPHERAL_BASE >> 32) & 0xFFFF), lsl #32
    mov     x3, #0x405
    orr     x1, x1, x3
    str     x1, [x0, #520]          // 65*8
    movz    x1, #0
    movk    x1, #31, lsl #32
    orr     x1, x1, x3
    str     x1, [x0, #992]          // 124*8
8:  bl      hal_mmu_enable
    ldp     x19, x30, [sp], #16
    ret

hal_mmu_enable:
    // MAIR: attr0 Normal NC (0x44), attr1 Device-nGnRnE (0x00)
    mov     x0, #0x44
    msr     mair_el1, x0
    adrp    x0, hal_pg_l1
    add     x0, x0, :lo12:hal_pg_l1
    msr     ttbr0_el1, x0
    // TCR: T0SZ=25 (VA39), TG0=4K, SH0=inner, IRGN/ORGN=WBWA,
    // IPS=40 bits (Pi 5/RP1 acima de 4 GiB)
    movz    x0, #13593
    movk    x0, #2, lsl #32
    msr     tcr_el1, x0
    isb
    tlbi    vmalle1
    dsb     sy
    isb
    mrs     x0, sctlr_el1
    orr     x0, x0, #1              // M: MMU ligada
    bic     x0, x0, #2              // A: sem verif. alinhamento
    msr     sctlr_el1, x0
    isb
    ret

// ------------------------------------------------------------
// GIC-400 (GICv2) generico - Pi 4 e Pi 5. No Pi 3 nao ha GIC:
// quem encaminha e o controlador local BCM2837 (boot.S).
// hal_gic_init: x0=GICD x1=GICC. Liga o distribuidor e a
// interface desta CPU e habilita o PPI 30 (timer fisico nao
// seguro, CNTP) com prioridade media. SPIs de perifericos
// ficam desligados ate um driver os pedir (hal_gic_enable).
// Por provar em hardware Pi4/Pi5 (QEMU raspi4b: ver PLACAS).
// ------------------------------------------------------------
hal_gic_init:
    str     wzr, [x0]               // GICD_CTLR: desligar
    // prioridade do INTID 30 (byte em GICD_IPRIORITYR+30)
    add     x2, x0, #0x400
    mov     w3, #0x80
    strb    w3, [x2, #30]
    // habilitar INTID 30: GICD_ISENABLER0 bit 30
    mov     w3, #(1 << 30)
    str     w3, [x0, #0x100]
    mov     w3, #1
    str     w3, [x0]                // GICD_CTLR: ligar (grupo 0/1
                                    // conforme firmware; EL1 NS)
    mov     w3, #0xFF
    str     w3, [x1, #0x04]         // GICC_PMR: nao mascarar nada
    mov     w3, #1
    str     w3, [x1]                // GICC_CTLR: ligar interface
    ret

// hal_gic_enable: w0=INTID (SPI >= 32) - prioridade media,
// destino CPU0, habilita. Para drivers futuros (GENET etc).
hal_gic_enable:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     w0, #HAL_F_IRQ
    bl      hal_field               // x0 = GICD
    add     x1, x0, #0x400          // IPRIORITYR
    mov     w2, #0x80
    strb    w2, [x1, w19, uxtw]
    add     x1, x0, #0x800          // ITARGETSR
    mov     w2, #1                  // CPU0
    strb    w2, [x1, w19, uxtw]
    lsr     w1, w19, #5             // ISENABLER[n]
    and     w2, w19, #31
    mov     w3, #1
    lsl     w3, w3, w2
    add     x0, x0, #0x100
    str     w3, [x0, w1, uxtw #2]
    ldp     x19, x30, [sp], #16
    ret

// hal_gic_ack -> w0 = INTID (1023 = espurio/sem IRQ)
hal_gic_ack:
    stp     x29, x30, [sp, #-16]!
    mov     w0, #HAL_F_GICC
    bl      hal_field
    cbz     x0, 1f
    ldr     w0, [x0, #0x0C]         // GICC_IAR
    and     w0, w0, #0x3FF
    ldp     x29, x30, [sp], #16
    ret
1:  mov     w0, #1023
    ldp     x29, x30, [sp], #16
    ret

// hal_gic_eoi: w0 = INTID lido no ack
hal_gic_eoi:
    stp     x29, x30, [sp, #-16]!
    mov     w1, w0
    mov     w0, #HAL_F_GICC
    bl      hal_field
    cbz     x0, 1f
    str     w1, [x0, #0x10]         // GICC_EOIR
1:  ldp     x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Layout escalavel ate 4K (3840x2160).
// A interface foi desenhada a 1024x768; hal_layout calcula a
// escala e as metricas para qualquer resolucao entre
// 320x240 e 3840x2160 (clamp), sem constantes escondidas:
//   escala_q16 = min(w/1024, h/768) em 16.16, teto 4.0
//   dock/titulo/icone escalam com ela; cols/rows sao as
//   celulas de texto 16x32 ja escaladas.
// Saida (x2): +0 w +4 h +8 escala_q16 +12 cols +16 rows
//   +20 dock_h +24 titulo_h +28 icone +32 fb_bytes (quad)
//   +40 cache_bytes (quad, = fb_bytes) +48 escala_int
// -> w0=0 ok, -1 se x2 nulo ou dimensao zero.
// Funcao pura: provada em Unicorn (tools/test_hal.py) a
// 1024x768, 1920x1080 e 3840x2160. Nao promete 4K fluido no
// Pi 3: la o pedido ao firmware continua 1024x768.
// ------------------------------------------------------------
hal_layout:
    cbz     x2, hal_layout_err
    cbz     w0, hal_layout_err
    cbz     w1, hal_layout_err
    // clamp w 320..3840, h 240..2160
    mov     w3, #320
    cmp     w0, w3
    csel    w0, w3, w0, lt
    mov     w3, #3840
    cmp     w0, w3
    csel    w0, w3, w0, gt
    mov     w3, #240
    cmp     w1, w3
    csel    w1, w3, w1, lt
    mov     w3, #2160
    cmp     w1, w3
    csel    w1, w3, w1, gt
    str     w0, [x2]
    str     w1, [x2, #4]
    // escala_q16 = min(w<<16/1024, h<<16/768)
    lsl     w3, w0, #16
    mov     w4, #1024
    udiv    w3, w3, w4
    lsl     w4, w1, #16
    mov     w5, #768
    udiv    w4, w4, w5
    cmp     w3, w4
    csel    w3, w3, w4, lt
    mov     w4, #(4 << 16)          // teto 4.0x
    cmp     w3, w4
    csel    w3, w4, w3, gt
    str     w3, [x2, #8]
    lsr     w4, w3, #16
    cbz     w4, 1f
    b       2f
1:  mov     w4, #1                  // escala_int minimo 1
2:  str     w4, [x2, #48]
    // cols = w / (16*escala_int), rows = h / (32*escala_int)
    lsl     w5, w4, #4
    udiv    w5, w0, w5
    str     w5, [x2, #12]
    lsl     w5, w4, #5
    udiv    w5, w1, w5
    str     w5, [x2, #16]
    // dock_h = 72*escala, titulo_h = 38*escala, icone = 56*escala
    mov     w5, #72
    mul     w5, w5, w3
    lsr     w5, w5, #16
    str     w5, [x2, #20]
    mov     w5, #38
    mul     w5, w5, w3
    lsr     w5, w5, #16
    str     w5, [x2, #24]
    mov     w5, #56
    mul     w5, w5, w3
    lsr     w5, w5, #16
    str     w5, [x2, #28]
    // fb_bytes = w*h*4 (64 bits: 3840*2160*4 = 33177600)
    umull   x3, w0, w1
    lsl     x3, x3, #2
    str     x3, [x2, #32]
    str     x3, [x2, #40]
    mov     w0, #0
    ret
hal_layout_err:
    mov     w0, #-1
    ret

// hal_fb_bytes: w0=w w1=h -> x0 = w*h*4
hal_fb_bytes:
    umull   x0, w0, w1
    lsl     x0, x0, #2
    ret

// ------------------------------------------------------------
// hal_h264_target: w0=placa x1=saida (w,h,fps em words)
// -> w0 = 0 (descodificador software ligado).
// Tetos de descodificacao, nao promessas de fluidez:
//   Pi 3: 1280x720 (meta fluida 480p, software A53;
//         H.264 HW existe mas sem driver VCHIQ)
//   Pi 4: 3840x2160 (A72 software; HW nao usado)
//   Pi 5: 3840x2160 (A76 software; SEM H.264 HW no
//         BCM2712 - o bloco de video e HEVC)
// Buffers de imagem/cache nas imagens Pi4/Pi5 ja estao
// dimensionados para 3840x2160 (gui.S/media.S).
// ------------------------------------------------------------
hal_h264_target:
    cmp     w0, #4
    b.eq    4f
    cmp     w0, #5
    b.eq    5f
    mov     w2, #1280
    mov     w3, #720
    b       6f
4:  mov     w2, #3840
    mov     w3, #2160
    b       6f
5:  mov     w2, #3840
    mov     w3, #2160
6:  cbz     x1, 7f
    str     w2, [x1]
    str     w3, [x1, #4]
    mov     w2, #30
    str     w2, [x1, #8]
7:  mov     w0, #0                  // descodificador software
    ret

// ------------------------------------------------------------
// Tabelas por placa. Enderecos fisicos ARM (nao de barramento).
// Pi 3 BCM2837: perifericos 0x3F000000, local 0x40000000.
// Pi 4 BCM2711: perifericos 0xFE000000 (modo low-peripheral),
//   GENET 0xFD580000, GIC-400 0xFF841000/0xFF842000,
//   EMMC2 (slot SD) 0xFE340000, DWC2 (USB-C OTG) 0xFE980000;
//   portas USB-A sao xHCI VL805 atras de PCIe (sem driver).
// Pi 5 BCM2712: SoC 0x107C000000 (40 bits); UART de depuracao
//   PL011 0x107D001000, mailbox 0x107C013880, SD (xdhci)
//   0x107C0FF000, GIC 0x107FFF9000/0x107FFFA000. GPIO do
//   cabecalho, UART0, USB e Ethernet vivem no RP1 atras de
//   PCIe: janela do firmware 0x1F00000000 (confirmar no
//   arranque; firmware novo pode mover - ver PLACAS.md),
//   GPIO RP1 +0xD0000, UART0 RP1 +0x30000, Ethernet +0x100000.
// ------------------------------------------------------------
.section .rodata,"a",@progbits
.align 3
hal_table_pi3:
    .quad 0x3F000000                // PERI
    .quad 0x3F200000                // GPIO
    .quad 0x3F201000                // UART0 PL011
    .quad 0x3F00B880                // MBOX
    .quad 0x3F300000                // EMMC
    .quad 0x3F980000                // USB DWC2 (hub LAN9514)
    .quad 0                         // ETH: via USB (LAN9514)
    .quad 0x40000000                // IRQ local BCM2837
    .quad 0                         // sem GIC
    .quad 0x3F100000                // PM watchdog
    .quad 0                         // sem RP1
    .quad HAL_CAP_UART | HAL_CAP_GPIO | HAL_CAP_MBOXFB | HAL_CAP_SD | HAL_CAP_USB | HAL_CAP_ETH | HAL_CAP_LOCALIRQ | HAL_CAP_H264HW
    .quad 1024                      // RAM MB tipica
    .quad 0x3F980000                // DWC2: gadget so Zero/3A+ (3B atras do hub)
hal_table_pi4:
    .quad 0xFE000000
    .quad 0xFE200000
    .quad 0xFE201000
    .quad 0xFE00B880
    .quad 0xFE340000                // EMMC2: slot microSD
    .quad 0xFE980000                // DWC2: so USB-C OTG
    .quad 0xFD580000                // GENET v5 (sem driver)
    .quad 0xFF841000                // GICD
    .quad 0xFF842000                // GICC
    .quad 0xFE100000
    .quad 0
    .quad HAL_CAP_UART | HAL_CAP_GPIO | HAL_CAP_MBOXFB | HAL_CAP_SD | HAL_CAP_ETH | HAL_CAP_GIC | HAL_CAP_KMS | HAL_CAP_H264HW | HAL_CAP_USBGADGET
    .quad 4096
    .quad 0xFE980000                // DWC2 gadget no USB-C
hal_table_pi5:
    .quad 0x107C000000
    .quad 0x1F000D0000              // GPIO cabecalho: RP1
    .quad 0x107D001000              // UART depuracao BCM2712
    .quad 0x107C013880              // mailbox (sem FB legado)
    .quad 0x107C0FF000              // SD xdhci
    .quad 0x1F00200000              // USB xHCI RP1 (sem driver)
    .quad 0x1F00100000              // Ethernet GEM RP1 (sem driver)
    .quad 0x107FFF9000              // GICD
    .quad 0x107FFFA000              // GICC
    .quad 0x107D100000              // PM (aprox. BCM2712, confirmar)
    .quad 0x1F00000000              // janela RP1 do firmware
    .quad HAL_CAP_UART | HAL_CAP_GPIO | HAL_CAP_SD | HAL_CAP_USB | HAL_CAP_ETH | HAL_CAP_GIC | HAL_CAP_RP1 | HAL_CAP_KMS | HAL_CAP_HEVCHW | HAL_CAP_USBGADGET
    .quad 8192
    .quad 0x100480000               // DWC2 BCM2712 gadget no USB-C

// estado por subsistema: UART GPIO FB SD USB ETH IRQ WIFI BT AUDIO USBGADGET
// USBGADGET=1: implementado (usbgadget.S) mas por provar em hardware;
// no Pi3 so modelos OTG (Zero/3A+) com ligacao explicita, nunca 3B.
hal_status_pi3: .byte 0,0,0,0,0,0,0,1,1,0,1
hal_status_pi4: .byte 1,1,1,1,2,2,1,2,2,1,1
hal_status_pi5: .byte 1,2,2,2,2,2,1,2,2,2,1
.align 3

hal_name_pi3: .asciz "Raspberry Pi 3 (BCM2837 Cortex-A53)"
hal_name_pi4: .asciz "Raspberry Pi 4 (BCM2711 Cortex-A72)"
hal_name_pi5: .asciz "Raspberry Pi 5 (BCM2712 Cortex-A76 + RP1)"
hal_name_unknown: .asciz "placa desconhecida"
hal_src_dt:    .asciz "device tree do firmware"
hal_src_midr:  .asciz "MIDR_EL1"
hal_src_build: .asciz "placa de compilacao (sem DT/MIDR)"
hal_str_compatible: .asciz "compatible"
hal_str_bcm2837: .asciz "bcm2837"
hal_str_bcm2711: .asciz "bcm2711"
hal_str_bcm2712: .asciz "bcm2712"
hal_msg_board: .asciz "Placa: "
hal_msg_via:   .asciz " [deteccao: "
hal_msg_build: .asciz "; imagem compilada p/ Pi "
hal_msg_close: .asciz "]"
hal_msg_mismatch: .asciz " AVISO: imagem nao e desta placa"

.section .bss,"aw",@nobits
.align 3
hal_board:          .word 0
hal_board_source:   .word 0
hal_board_mismatch: .word 0
.align 3
hal_dtb_ptr:        .quad 0
hal_midr:           .quad 0
.align 12
hal_pg_l1:          .space 4096
hal_pg_l2:          .space 4096
.section .data,"aw",@progbits
.align 2
// resolucao real do framebuffer (boot.S fb_init preenche a
// partir da resposta da mailbox; omissao = pedido inicial).
// Primitivas da GUI recortam por aqui, nao por constante.
fb_width:           .word FB_WIDTH
fb_height:          .word FB_HEIGHT
