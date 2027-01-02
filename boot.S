// ============================================================
// PiOS-ASM v0.13 - sistema operacional bare-metal para Raspberry Pi 3
// 100% assembly AArch64. Sem C, sem bibliotecas, sem Linux.
//
// Arranque: o firmware do Pi carrega kernel8.img em 0x80000 e
// salta para _start no nucleo 0, em EL2 (armstub do firmware;
// confirmado no QEMU raspi3b). Descemos para EL1, instalamos
// vetores de excecao, ligamos o timer generico como IRQ de
// 100 Hz pelo controlador local BCM2837 (0x40000000; nao ha
// GIC no Pi 3), arrancamos os nucleos 1-3 pela spin table do
// firmware (0xE0/0xE8/0xF0) e corremos um escalonador
// preemptivo simples + heap com lista livre (ver seccao
// NUCLEO abaixo). Nada disto foi testado em Pi real.
//
// Perifericos usados (BCM2837, base 0x3F000000):
//   GPIO  0x3F200000  - pinos 14/15 para UART
//   UART0 0x3F201000  - PL011, consola serie 115200 8N1
//   MBOX  0x3F00B880  - mailbox para pedir framebuffer HDMI
//   PM    0x3F100000  - watchdog, para reboot
// ============================================================

// ---- placa alvo da compilacao (hal.S / docs/PLACAS.md) ----
// make            -> PIOS_BOARD=3 kernel8.img       (Pi 3)
// make pi4        -> PIOS_BOARD=4 kernel8-2711.img  (Pi 4)
// make pi5        -> PIOS_BOARD=5 kernel_2712.img   (Pi 5)
// A placa real e detetada no arranque (hal_detect: DT/MIDR);
// estes enderecos sao os da imagem compilada. So Pi 3 provado
// (QEMU raspi3b); Pi4/Pi5 por provar em hardware.
#ifndef PIOS_BOARD
#define PIOS_BOARD 3
#endif
// NOTA: os .include do assembler NAO passam pelo pre-processador,
// por isso a placa e o EMMC vao como equates daqui (hal.S/sd.S).
.equ PIOS_BOARD_ASM, PIOS_BOARD
// Zona .pia: 256 MiB em todas as placas (o BSS do Pi 3 ja
// passa de 138 MiB com o Navegador; a antiga zona a 128 MiB
// sobrepunha o BSS e corrompia instancias .pia).
.equ PIA_BASE_ASM, 0x10000000
#if PIOS_BOARD == 4
.equ EMMC_BASE, 0xFE340000
#elif PIOS_BOARD == 5
.equ EMMC_BASE, 0x107C0FF000
#else
.equ EMMC_BASE, 0x3F300000
#endif
#if PIOS_BOARD == 4
.equ PERIPHERAL_BASE, 0xFE000000
.equ GPIO_BASE,       0xFE200000
.equ UART0_BASE,      0xFE201000
.equ MBOX_BASE,       0xFE00B880
.equ PM_BASE,         0xFE100000
#elif PIOS_BOARD == 5
.equ PERIPHERAL_BASE, 0x107C000000
.equ GPIO_BASE,       0x1F000D0000   // cabecalho: RP1 (PCIe)
.equ UART0_BASE,      0x107D001000   // UART depuracao BCM2712
.equ MBOX_BASE,       0x107C013880
.equ PM_BASE,         0x107D100000
#else
.equ PERIPHERAL_BASE, 0x3F000000
.equ GPIO_BASE,       0x3F200000
.equ UART0_BASE,      0x3F201000
.equ MBOX_BASE,       0x3F00B880
.equ PM_BASE,         0x3F100000
#endif

// Pedido inicial ao firmware: 1024x768 em todas as placas
// (resolucao do layout atual; Pi 3 provado assim). A
// resolucao real volta da mailbox para fb_width/fb_height
// (hal.S), as primitivas recortam por ela, hal_layout da as
// metricas escaladas ate 3840x2160 e os buffers Pi4/Pi5 ja
// estao dimensionados para 4K - subir o pedido e o passo
// seguinte, com o desktop/dock a usar hal_layout (PLACAS.md).
.equ FB_WIDTH,  1024
.equ FB_HEIGHT, 768
// Teto dos buffers de imagem/cache: Pi4/Pi5 dimensionados
// para 4K (3840x2160x4 = 33,2 MB cada); Pi 3 mantem
// 1024x768 (nao promete 4K; RAM e GPU nao chegam p/ fluido).
#if PIOS_BOARD >= 4
.equ FB_MAX_W, 3840
.equ FB_MAX_H, 2160
#else
.equ FB_MAX_W, 1024
.equ FB_MAX_H, 768
#endif
// Teto H.264 por placa (constantes para os .include, que o
// pre-processador nao revisita): Pi 3 720p, Pi 4/Pi 5 4K.
#if PIOS_BOARD >= 4
.equ H264_MAX_MB_W, 240
.equ H264_MAX_MB_H, 135
.equ H264_MAX_MBS, 32400
.equ H264_FRAME_SLOT, 12441600
#else
.equ H264_MAX_MB_W, 80
.equ H264_MAX_MB_H, 45
.equ H264_MAX_MBS, 3600
.equ H264_FRAME_SLOT, 1382400
#endif
.equ CHAR_W, 16          // fonte 8x16 com escala 2
.equ CHAR_H, 32
.equ COLS, 64            // 1024 / 16
.equ ROWS, 24            // 768 / 32

.equ COLOR_BG, 0x00101820
.equ COLOR_FG, 0x00E8F0E8
.equ COLOR_ACCENT, 0x00FF8000

.section .text.boot,"ax",@progbits
.global _start
_start:
    mov     x20, x0                 // x0 do firmware = DTB (hal.S)
    // So o nucleo 0 continua aqui; os nucleos 1-3 ficam na
    // spin table do firmware ate smp_start os libertar para
    // secondary_entry (se algum entrar aqui, estaciona).
    mrs     x0, mpidr_el1
    and     x0, x0, #3
    cbnz    x0, park_core

    // Descer de EL2 para EL1 (o firmware entrega EL2; os
    // vetores/timer deste sistema sao de EL1). Se ja estivermos
    // em EL1, nao fazer nada. DAIF fica mascarado ate irq_init.
    mrs     x0, currentel
    lsr     x0, x0, #2
    cmp     x0, #2
    b.ne    1f
    mov     x0, #(1 << 31)          // HCR_EL2.RW: EL1 em AArch64
    msr     hcr_el2, x0
    mov     x0, #0x3C5              // SPSR: EL1h, DAIF mascarado
    msr     spsr_el2, x0
    adrp    x0, el1_entry
    add     x0, x0, :lo12:el1_entry
    msr     elr_el2, x0
    eret
1:
el1_entry:
    // Pilha logo abaixo do endereco de carga
    movz    x0, #0
    movk    x0, #8, lsl #16
    mov     sp, x0

    // Desligar verificacao de alinhamento (SCTLR_EL1.A): o
    // stub do QEMU raspi4b liga-a e codigo existente faz
    // acessos nao alinhados validos em memoria normal.
    mrs     x0, sctlr_el1
    bic     x0, x0, #2
    msr     sctlr_el1, x0
    isb

    // Ligar FP/NEON (descodificador MP3 usa ponto flutuante)
    mrs     x0, cpacr_el1
    orr     x0, x0, #(3 << 20)
    msr     cpacr_el1, x0
    isb

    // Limpar BSS
    adrp    x0, __bss_start
    add     x0, x0, :lo12:__bss_start
    adrp    x1, __bss_end
    add     x1, x1, :lo12:__bss_end
1:  cmp     x0, x1
    b.ge    2f
    str     xzr, [x0], #8
    b       1b
2:
    mov     x0, x20                 // DTB guardado em _start
    bl      hal_detect              // placa: DT -> MIDR -> build
    bl      hal_mmu_init            // identidade RAM Normal/perif. Device
    bl      uart_init
    bl      usbg_early_init         // depuracao USB CDC-ACM Pi4/Pi5 (usbgadget.S)
    bl      fb_init
    bl      kernel_init             // heap+escalonador+IRQ+SMP

    adrp    x0, msg_banner
    add     x0, x0, :lo12:msg_banner
    bl      print_string
    bl      hal_print_board         // placa detetada (hal.S)
    bl      usbg_print_boot_line    // depuracao USB/log (usbgadget.S)
    adrp    x0, msg_help_hint
    add     x0, x0, :lo12:msg_help_hint
    bl      print_string
#if PIOS_BOARD == 5
    // Pi 5: SD/RP1/KMS ainda sem driver (hal_driver_status=2).
    // Nao sondar enderecos Pi3/Pi4: shell + deteccao + timer
    // GIC sao o que esta pronto; o resto e erro honesto.
    adrp    x0, msg_pi5_partial
    add     x0, x0, :lo12:msg_pi5_partial
    bl      print_string
    b       shell_loop
#endif
    bl      fs_mount                // PiOSFS (sem SD: erro, segue)
    bl      users_boot              // usuarios.db / guard 1234
    bl      ses_internal_on         // arranque interno do nucleo
    bl      font_scan_installed     // /Sistema/Fontes (v0.8)
    bl      settings_load           // aplica fonte/idioma/rede
    bl      settings_apply_boot     // rede manual/DHCP + bonds BT
    bl      pia_init_hooks
    adrp    x0, cfg_startup_snd
    add     x0, x0, :lo12:cfg_startup_snd
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sound_startup
1:  bl      ses_internal_off
    bl      gui_main                // arranque: inicio de sessao
    b       shell_loop

park_core:
    wfe
    b       park_core

// ------------------------------------------------------------
// UART0 (PL011) nos GPIO 14 (TX) e 15 (RX), 115200 8N1
// Requer init_uart_clock=48000000 no config.txt
// ------------------------------------------------------------
uart_init:
#if PIOS_BOARD == 5
    // Pi 5: UART de depuracao dedicada do BCM2712, sem mux
    // GPIO (o cabecalho e RP1, registos diferentes). Relogio
    // assumido 48 MHz como Pi3/Pi4 - por provar em hardware.
    b       uart_init_pl011
#endif
    movz    x0, #(GPIO_BASE & 0xFFFF)
    movk    x0, #((GPIO_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((GPIO_BASE >> 32) & 0xFFFF), lsl #32
    // GPIO14/15 -> funcao alternativa 0 (UART0)
    ldr     w1, [x0, #4]            // GPFSEL1
    bic     w1, w1, #(7 << 12)      // limpar GPIO14
    bic     w1, w1, #(7 << 15)      // limpar GPIO15
    orr     w1, w1, #(4 << 12)      // ALT0 = 100b
    orr     w1, w1, #(4 << 15)
    str     w1, [x0, #4]
    // Desligar pull-up/pull-down nos pinos 14/15
    str     wzr, [x0, #0x94]        // GPPUD = 0
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    mov     w1, #(1 << 14) | (1 << 15)
    str     w1, [x0, #0x98]         // GPPUDCLK0
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    str     wzr, [x0, #0x98]

uart_init_pl011:
    movz    x0, #(UART0_BASE & 0xFFFF)
    movk    x0, #((UART0_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((UART0_BASE >> 32) & 0xFFFF), lsl #32
    str     wzr, [x0, #0x30]        // UARTCR: desligar
    mov     w1, #0x7FF
    str     w1, [x0, #0x44]         // UARTICR: limpar interrupcoes
    mov     w1, #26
    str     w1, [x0, #0x24]         // UARTIBRD: 48MHz/(16*115200)=26.04
    mov     w1, #3
    str     w1, [x0, #0x28]         // UARTFBRD
    mov     w1, #(1 << 4) | (3 << 5) // FIFO on, 8 bits
    str     w1, [x0, #0x2C]         // UARTLCRH
    mov     w1, #(1 << 0) | (1 << 8) | (1 << 9) // enable, TX, RX
    str     w1, [x0, #0x30]         // UARTCR
    ret

// uart_putc: w0 = carater. Espelha para o registo de depuracao
// em memoria e para a consola USB CDC-ACM (usbgadget.S); a serie
// GPIO continua a ser escrita sempre, gadget ou nao.
uart_putc:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    movz    x1, #(UART0_BASE & 0xFFFF)
    movk    x1, #((UART0_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((UART0_BASE >> 32) & 0xFFFF), lsl #32
1:  ldr     w2, [x1, #0x18]         // UARTFR
    tst     w2, #(1 << 5)           // TXFF: FIFO cheia?
    b.ne    1b
    str     w19, [x1, #0x00]        // UARTDR
    mov     w0, w19
    bl      usbg_console_putc
    ldp     x19, x30, [sp], #16
    ret

// uart_getc: devolve w0 = carater (bloqueante)
uart_getc:
    movz    x1, #(UART0_BASE & 0xFFFF)
    movk    x1, #((UART0_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((UART0_BASE >> 32) & 0xFFFF), lsl #32
1:  ldr     w2, [x1, #0x18]
    tst     w2, #(1 << 4)           // RXFE: FIFO vazia?
    b.ne    1b
    ldr     w0, [x1, #0x00]
    and     w0, w0, #0xFF
    ret

// uart_try_getc: w0 = carater ou -1 se nao houver. Le primeiro
// a consola USB CDC-ACM (comandos do PC, usbgadget.S) e depois a
// serie GPIO: shell e GUI aceitam as duas origens.
uart_try_getc:
    stp     x19, x30, [sp, #-16]!
    bl      usbg_try_getc
    cmp     w0, #0
    b.ge    2f
    movz    x1, #(UART0_BASE & 0xFFFF)
    movk    x1, #((UART0_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((UART0_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w2, [x1, #0x18]
    tst     w2, #(1 << 4)
    b.eq    1f
    mov     w0, #-1
    b       2f
1:  ldr     w0, [x1, #0x00]
    and     w0, w0, #0xFF
2:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Framebuffer HDMI via mailbox (property tags, canal 8)
// ------------------------------------------------------------
fb_init:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mbox_msg
    add     x0, x0, :lo12:mbox_msg
    // O endereco vai com os 4 bits baixos = canal 8;
    // a GPU ve o endereco pelo barramento (alias 0xC0000000)
    orr     x1, x0, #0xC0000000
    orr     x1, x1, #8
    movz    x2, #(MBOX_BASE & 0xFFFF)
    movk    x2, #((MBOX_BASE >> 16) & 0xFFFF), lsl #16
    movk    x2, #((MBOX_BASE >> 32) & 0xFFFF), lsl #32
    // Timeout em todas as esperas: no Pi 5 nao ha framebuffer
    // legado e a mailbox pode nao responder a esta tag; sem
    // resposta fb_ptr fica 0 e a shell serie continua.
    movz    x4, #33920
    movk    x4, #30, lsl #16
1:  ldr     w3, [x2, #0x18]         // STATUS
    tst     w3, #(1 << 31)          // FULL?
    b.eq    3f
    subs    x4, x4, #1
    b.ne    1b
    b       fb_init_fail
3:  str     w1, [x2, #0x20]         // WRITE
    movz    x4, #33920
    movk    x4, #30, lsl #16
2:  ldr     w3, [x2, #0x18]
    tst     w3, #(1 << 30)          // EMPTY?
    b.eq    4f
    subs    x4, x4, #1
    b.ne    2b
    b       fb_init_fail
4:  ldr     w3, [x2, #0x00]         // READ
    and     w3, w3, #0xF
    cmp     w3, #8
    b.ne    2b

    // Resposta: ponteiro do framebuffer e pitch
    adrp    x0, mbox_msg
    add     x0, x0, :lo12:mbox_msg
    ldr     w1, [x0, #0x5C]         // ponteiro devolvido pela tag "allocate"
    and     w1, w1, #0x3FFFFFFF     // endereco fisico ARM
    adrp    x2, fb_ptr
    add     x2, x2, :lo12:fb_ptr
    str     x1, [x2]
    ldr     w1, [x0, #0x70]         // valor devolvido pela tag "pitch"
    adrp    x2, fb_pitch
    add     x2, x2, :lo12:fb_pitch
    str     w1, [x2]
    // Resolucao real devolvida (tag tamanho fisico: +20/+24);
    // valida 320..3840 x 240..2160, senao fica o pedido.
    ldr     w1, [x0, #20]
    cmp     w1, #320
    b.lt    5f
    cmp     w1, #3840
    b.gt    5f
    ldr     w2, [x0, #24]
    cmp     w2, #240
    b.lt    5f
    cmp     w2, #2160
    b.gt    5f
    adrp    x3, fb_width
    add     x3, x3, :lo12:fb_width
    str     w1, [x3]
    adrp    x3, fb_height
    add     x3, x3, :lo12:fb_height
    str     w2, [x3]
5:

    bl      fb_clear
    ldp     x29, x30, [sp], #16
    ret
fb_init_fail:
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    str     xzr, [x0]               // sem framebuffer: dito, nao
    ldp     x29, x30, [sp], #16     // pendurado (Pi 5/KMS futuro)
    ret

fb_clear:
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, 2f
    movz    w1, #6176
    movk    w1, #16, lsl #16
    adrp    x2, fb_width
    add     x2, x2, :lo12:fb_width           // resolucao real, nao constante
    ldr     w2, [x2]
    adrp    x3, fb_height
    add     x3, x3, :lo12:fb_height
    ldr     w3, [x3]
    umull   x2, w2, w3
1:  str     w1, [x0], #4
    subs    x2, x2, #1
    b.ne    1b
2:  adrp    x0, cursor_x
    add     x0, x0, :lo12:cursor_x
    str     wzr, [x0]
    adrp    x0, cursor_y
    add     x0, x0, :lo12:cursor_y
    str     wzr, [x0]
    ret


// fb_scroll: desloca o framebuffer uma linha de texto para
// cima e limpa a ultima linha; cursor_y = ROWS-1.
fb_scroll:
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]               // dst
    cbz     x0, 3f
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    ldr     w1, [x1]
    mov     w2, #CHAR_H
    mul     w2, w1, w2             // bytes por linha de texto
    add     x3, x0, x2             // src
    mov     w4, #(ROWS - 1)
    mul     x4, x4, x2             // bytes a copiar
1:  cbz     x4, 2f
    ldr     x5, [x3], #8
    str     x5, [x0], #8
    sub     x4, x4, #8
    b       1b
2:  movz    w5, #6176          // limpar ultima linha
    movk    w5, #16, lsl #16
    mov     x4, x2
21: cbz     x4, 3f
    str     w5, [x0], #4
    sub     x4, x4, #4
    b       21b
3:  adrp    x0, cursor_y
    add     x0, x0, :lo12:cursor_y
    mov     w1, #(ROWS - 1)
    str     w1, [x0]
    ret

// fb_putc: w0 = carater ASCII; trata \n, \r, backspace
fb_putc:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x22, [sp, #16]
    mov     w19, w0
    adrp    x20, fb_ptr
    add     x20, x20, :lo12:fb_ptr
    ldr     x20, [x20]
    cbz     x20, fb_putc_done

    cmp     w19, #'\n'
    b.eq    fb_newline
    cmp     w19, #'\r'
    b.eq    fb_putc_done
    cmp     w19, #8                 // backspace
    b.eq    fb_backspace
    cmp     w19, #32
    b.lt    fb_putc_done
    cmp     w19, #126
    b.gt    fb_putc_done

    // Endereco do glifo: font_data + (c-32)*16
    sub     w0, w19, #32
    adrp    x21, font_data
    add     x21, x21, :lo12:font_data
    add     x21, x21, x0, lsl #4

    adrp    x0, cursor_x
    add     x0, x0, :lo12:cursor_x
    ldr     w22, [x0]               // coluna
    adrp    x0, cursor_y
    add     x0, x0, :lo12:cursor_y
    ldr     w1, [x0]                // linha
    adrp    x0, fb_pitch
    add     x0, x0, :lo12:fb_pitch
    ldr     w2, [x0]
    // base = fb + linha*CHAR_H*pitch + coluna*CHAR_W*4
    mov     w3, #CHAR_H
    mul     w1, w1, w3
    mul     w1, w1, w2
    add     x20, x20, x1
    mov     w3, #(CHAR_W * 4)
    mul     w3, w22, w3
    add     x20, x20, x3

    mov     w4, #0                  // y do glifo 0..15
fb_row:
    ldrb    w5, [x21, x4]           // bits da linha
    mov     w6, #0                  // x do glifo 0..7
fb_col:
    mov     w7, #7
    sub     w7, w7, w6
    lsr     w8, w5, w7
    and     w8, w8, #1
    cbz     w8, fb_bg
    movz    w9, #61672
    movk    w9, #232, lsl #16
    b       fb_pixel
fb_bg:
    movz    w9, #6176
    movk    w9, #16, lsl #16
fb_pixel:
    // pixel (x*2, y*2) e vizinhos: escala 2x2
    adrp    x0, fb_pitch
    add     x0, x0, :lo12:fb_pitch
    ldr     w2, [x0]
    mov     w10, w4
    lsl     w10, w10, #1
    mul     w10, w10, w2
    mov     w11, w6
    lsl     w11, w11, #3            // x*2 pixels * 4 bytes
    add     w10, w10, w11
    add     x12, x20, x10
    str     w9, [x12]
    str     w9, [x12, #4]
    add     x12, x12, x2
    str     w9, [x12]
    str     w9, [x12, #4]
    add     w6, w6, #1
    cmp     w6, #8
    b.lt    fb_col
    add     w4, w4, #1
    cmp     w4, #16
    b.lt    fb_row

    // Avancar cursor
    adrp    x0, cursor_x
    add     x0, x0, :lo12:cursor_x
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #COLS
    b.lt    1f
    mov     w1, #0
    str     w1, [x0]
    b       fb_newline
1:  str     w1, [x0]
    b       fb_putc_done

fb_backspace:
    adrp    x0, cursor_x
    add     x0, x0, :lo12:cursor_x
    ldr     w1, [x0]
    cbz     w1, fb_putc_done
    sub     w1, w1, #1
    str     w1, [x0]
    // Apagar a celula escrevendo um espaco sem avancar:
    // reutiliza o caminho normal com cursor ja recuado e
    // depois recua outra vez.
    mov     w0, #32
    // (chamada recursiva controlada: guarda retorno)
    stp     x29, x30, [sp, #-16]!
    bl      fb_putc
    ldp     x29, x30, [sp], #16
    adrp    x0, cursor_x
    add     x0, x0, :lo12:cursor_x
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
    b       fb_putc_done

fb_newline:
    adrp    x0, cursor_x
    add     x0, x0, :lo12:cursor_x
    str     wzr, [x0]
    adrp    x0, cursor_y
    add     x0, x0, :lo12:cursor_y
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #ROWS
    b.lt    1f
    // Scroll: sobe o conteudo uma linha de texto e limpa a
    // ultima; o cursor fica na ultima linha.
    stp     x29, x30, [sp, #-16]!
    bl      fb_scroll
    ldp     x29, x30, [sp], #16
    b       fb_putc_done
1:  str     w1, [x0]

fb_putc_done:
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// putc: escreve na consola serie e no HDMI
putc:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #'\n'
    b.ne    1f
    mov     w0, #'\r'
    bl      uart_putc
1:  mov     w0, w19
    bl      uart_putc
    adrp    x0, gui_active
    add     x0, x0, :lo12:gui_active
    ldr     w0, [x0]
    cbnz    w0, 2f
    mov     w0, w19
    bl      fb_putc
2:
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// print_string: x0 = endereco da string terminada em zero
print_string:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
1:  ldrb    w0, [x19], #1
    cbz     w0, 2f
    bl      putc
    b       1b
2:  ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// print_hex: x0 = valor, imprime 16 digitos hexadecimais
print_hex:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     x19, x0
    mov     x20, #60
1:  lsr     x0, x19, x20
    and     w0, w0, #0xF
    cmp     w0, #10
    b.lt    2f
    add     w0, w0, #('a' - 10)
    b       3f
2:  add     w0, w0, #'0'
3:  bl      putc
    subs    x20, x20, #4
    b.ge    1b
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// print_dec: x0 = valor sem sinal
print_dec:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    sub     sp, sp, #32
    mov     x19, x0
    add     x20, sp, #31
    strb    wzr, [x20]
    cbnz    x19, 1f
    mov     w0, #'0'
    bl      putc
    b       3f
1:  mov     x1, #10
    udiv    x2, x19, x1
    msub    x3, x2, x1, x19         // resto
    add     w3, w3, #'0'
    sub     x20, x20, #1
    strb    w3, [x20]
    mov     x19, x2
    cbnz    x19, 1b
    mov     x0, x20
    bl      print_string
3:  add     sp, sp, #32
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// NUCLEO-INICIO (v0.8): interrupcoes, escalonador, heap, SMP
// ============================================================
// - Vetores EL1 (VBAR_EL1) com frame completo de 288 bytes
//   (x0-x30, ELR, SPSR, SP). IRQ do timer generico fisico
//   (CNTP, 100 Hz) via controlador local BCM2837: o Pi 3 nao
//   tem GIC; quem encaminha timer/mailbox/GPU para os nucleos
//   e o bloco em 0x40000000 (QA7). GPU IRQ fica encaminhada
//   para o nucleo 0 mas nenhuma fonte GPU e ligada ainda
//   (UART/USB continuam em polling); se uma chegar, conta e
//   mascara tudo no controlador legado p/ nao entrar em storm.
// - Escalonador preemptivo simples: tarefa 0 = shell/GUI
//   (pilha principal), ate 8 tarefas do nucleo com pilha
//   propria de 16 KiB. O tick (10 ms) troca para a proxima
//   tarefa pronta (round-robin); svc #0=yield, #1=exit,
//   #2=sleep_ms, #3=ticks. So registos inteiros sao guardados:
//   tarefas do nucleo nao podem usar FP/NEON (o estado FP da
//   tarefa interrompida, ex. MP3, fica intacto porque ninguem
//   mais o toca). Sem protecao de memoria (sem MMU): tarefa
//   com bug pode corromper o sistema, como os apps .pia.
// - Heap: arena de 4 MiB em .bss, first-fit com divisao e
//   coalescencia dos vizinhos, alinhamento 16, deteccao de
//   double-free/ponteiro invalido por magic. So nucleo 0
//   (sem lock; SMP nao aloca).
// - SMP: nucleos 1-3 libertados pela spin table do firmware
//   (0xE0/0xE8/0xF0 + sev; provado no QEMU raspi3b). Cada um
//   corre trabalhos despachados por smp_send_work e dorme em
//   wfe entre trabalhos. Pilhas: 0x70000/0x60000/0x50000.
// Provado em QEMU (tools/test_kernel_qemu.py) e heap em
// Unicorn (tools/test_heap.py). NAO testado em Pi real.
// ============================================================

.equ LOCAL_BASE,      0x40000000
.equ LOCAL_TIMER_IRQCTL, 0x40   // por nucleo: +4*nucleo
.equ LOCAL_MBOX_IRQCTL,  0x50
.equ LOCAL_IRQ_SOURCE,   0x60   // por nucleo: +4*nucleo
.equ LOCAL_GPU_ROUTE,    0x0C
.equ IRQ_SRC_TIMER,   (1 << 1)  // CNTPNSIRQ
.equ IRQ_SRC_MBOX0,   (1 << 4)
.equ IRQ_SRC_GPU,     (1 << 8)
.equ GPU_IRQ_BASE,    0x3F00B200
.equ TICK_MS,         10
.equ FRAME_SIZE,      288
.equ TASK_MAX,        8         // alem da tarefa 0 (principal)
.equ TASK_STACK_SIZE, 16384
.equ TASK_FREE,       0
.equ TASK_READY,      1
.equ TASK_RUNNING,    2
.equ TASK_SLEEPING,   3
.equ TASK_DONE,       4
.equ HEAP_ARENA_SIZE, 0x400000  // 4 MiB
.equ HEAP_MAGIC,      0x50494F53 // "PIOS"

// kernel_init: heap, escalonador, IRQ/timer, SMP, heartbeat.
kernel_init:
    stp     x19, x30, [sp, #-16]!
    bl      heap_init_default
    bl      sched_init
    bl      irq_init
    bl      smp_start
    // Tarefa de fundo: acorda 1x/s e conta (prova sleep+tick
    // sem roubar a GUI; so incrementa um contador).
    adrp    x0, task_heartbeat
    add     x0, x0, :lo12:task_heartbeat
    mov     x1, #0
    bl      sched_create
    ldp     x19, x30, [sp], #16
    ret

// ---------- IRQ / excecoes ----------
irq_init:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, exception_vectors
    add     x0, x0, :lo12:exception_vectors
    msr     vbar_el1, x0
    isb
#if PIOS_BOARD >= 4
    // Pi 4/Pi 5: GIC-400 (hal.S), timer fisico = PPI 30.
    // Por provar em hardware; QEMU raspi4b e a aproximacao.
    mov     w0, #7                  // HAL_F_IRQ (GICD)
    bl      hal_field
    mov     x19, x0
    mov     w0, #8                  // HAL_F_GICC
    bl      hal_field
    mov     x1, x0
    mov     x0, x19
    bl      hal_gic_init
    bl      timer_rearm
    msr     daifclr, #2             // desmascarar IRQ
    ldp     x19, x30, [sp], #16
    ret
#endif
    // GPU IRQ -> nucleo 0 (bits 0-1=0), FIQ -> nucleo 0
    mov     x0, #0x40000000
    str     wzr, [x0, #LOCAL_GPU_ROUTE]
    // nucleo 0: timer fisico + mailbox0 + GPU
    mov     w1, #(IRQ_SRC_TIMER | IRQ_SRC_MBOX0 | IRQ_SRC_GPU)
    str     w1, [x0, #LOCAL_TIMER_IRQCTL]
    mov     w1, #1                  // mailbox0 gera IRQ
    str     w1, [x0, #LOCAL_MBOX_IRQCTL]
    // limpar pendentes herdados do firmware (mailbox0/GPU)
    // antes de desmascarar, senao IRQ em tempestade
    ldr     w1, [x0, #0x80]
    str     w1, [x0, #0x80]
    movz    x0, #45568
    movk    x0, #16128, lsl #16
    movz    w1, #65535
    movk    w1, #65535, lsl #16
    str     w1, [x0, #0x21C]
    str     w1, [x0, #0x220]
    str     w1, [x0, #0x224]
    bl      timer_rearm
    msr     daifclr, #2             // desmascarar IRQ
    ldp     x19, x30, [sp], #16
    ret

// irq_enable_local: w0=mascara de fontes locais a ligar
irq_enable_local:
    mov     x1, #0x40000000
    ldr     w2, [x1, #LOCAL_TIMER_IRQCTL]
    orr     w2, w2, w0
    str     w2, [x1, #LOCAL_TIMER_IRQCTL]
    ret

timer_rearm:
    mrs     x0, cntfrq_el0
    cbz     x0, 1f
    mov     x1, #(1000 / TICK_MS)
    udiv    x0, x0, x1
    cbnz    x0, 2f
    mov     x0, #1
2:  msr     cntp_tval_el0, x0
    mov     x0, #1                  // ENABLE, IMASK=0
    msr     cntp_ctl_el0, x0
1:  ret

// Vetores: 16 entradas de 128 bytes. So usamos o grupo
// "current EL, SPx" (0x200..0x380); os outros caem no mesmo
// tratamento (lower EL nao existe sem MMU/utilizador).
.balign 2048
exception_vectors:
    b       exc_sync                // 0x000 sync SP0
    .balign 128
    b       exc_irq                 // 0x080 IRQ SP0
    .balign 128
    b       exc_fiq                 // 0x100 FIQ SP0
    .balign 128
    b       exc_serror              // 0x180 SError SP0
    .balign 128
    b       exc_sync                // 0x200 sync SPx
    .balign 128
    b       exc_irq                 // 0x280 IRQ SPx
    .balign 128
    b       exc_fiq                 // 0x300 FIQ SPx
    .balign 128
    b       exc_serror              // 0x380 SError SPx
    .balign 128
    b       exc_sync                // 0x400 sync lower A64
    .balign 128
    b       exc_irq
    .balign 128
    b       exc_fiq
    .balign 128
    b       exc_serror
    .balign 128
    b       exc_sync                // 0x600 sync lower A32
    .balign 128
    b       exc_irq
    .balign 128
    b       exc_fiq
    .balign 128
    b       exc_serror

// Entradas: guardam frame completo na pilha da tarefa atual
// e chamam exception_dispatch(w0=tipo, x1=frame), que devolve
// em x0 o frame a restaurar (pode ser de outra tarefa).
.macro EXC_ENTRY tipo
    sub     sp, sp, #FRAME_SIZE
    stp     x0, x1, [sp, #0]
    stp     x2, x3, [sp, #16]
    stp     x4, x5, [sp, #32]
    stp     x6, x7, [sp, #48]
    stp     x8, x9, [sp, #64]
    stp     x10, x11, [sp, #80]
    stp     x12, x13, [sp, #96]
    stp     x14, x15, [sp, #112]
    stp     x16, x17, [sp, #128]
    stp     x18, x19, [sp, #144]
    stp     x20, x21, [sp, #160]
    stp     x22, x23, [sp, #176]
    stp     x24, x25, [sp, #192]
    stp     x26, x27, [sp, #208]
    stp     x28, x29, [sp, #224]
    str     x30, [sp, #240]
    mrs     x0, elr_el1
    str     x0, [sp, #248]
    mrs     x0, spsr_el1
    str     x0, [sp, #256]
    add     x0, sp, #FRAME_SIZE
    str     x0, [sp, #264]          // SP da tarefa
    mov     w0, #\tipo
    mov     x1, sp
    bl      exception_dispatch
    mov     sp, x0                  // frame (talvez outra tarefa)
    ldr     x0, [sp, #248]
    msr     elr_el1, x0
    ldr     x0, [sp, #256]
    msr     spsr_el1, x0
    ldp     x2, x3, [sp, #16]
    ldp     x4, x5, [sp, #32]
    ldp     x6, x7, [sp, #48]
    ldp     x8, x9, [sp, #64]
    ldp     x10, x11, [sp, #80]
    ldp     x12, x13, [sp, #96]
    ldp     x14, x15, [sp, #112]
    ldp     x16, x17, [sp, #128]
    ldp     x18, x19, [sp, #144]
    ldp     x20, x21, [sp, #160]
    ldp     x22, x23, [sp, #176]
    ldp     x24, x25, [sp, #192]
    ldp     x26, x27, [sp, #208]
    ldp     x28, x29, [sp, #224]
    ldr     x30, [sp, #240]
    ldp     x0, x1, [sp, #0]
    add     sp, sp, #FRAME_SIZE
    eret
.endm

exc_sync:
    EXC_ENTRY 0
exc_irq:
    EXC_ENTRY 1
exc_fiq:
    EXC_ENTRY 2
exc_serror:
    EXC_ENTRY 3

// exception_dispatch: w0=tipo (0 sync,1 irq,2 fiq,3 serror)
// x1=frame -> x0=frame a restaurar.
exception_dispatch:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1                 // frame atual
    cmp     w19, #1
    b.eq    exc_do_irq
    cmp     w19, #0
    b.ne    exc_fatal
    // Sync: SVC?
    mrs     x0, esr_el1
    lsr     x1, x0, #26
    and     x1, x1, #0x3F           // EC
    cmp     x1, #0x15               // SVC AArch64
    b.ne    exc_fatal
    and     w1, w0, #0xFFFF         // imediato do svc
    cmp     w1, #0
    b.eq    exc_yield
    cmp     w1, #1
    b.eq    exc_exit
    cmp     w1, #2
    b.eq    exc_sleep
    cmp     w1, #3
    b.eq    exc_ticks
    b       exc_fatal
exc_ticks:
    adrp    x0, kernel_ticks
    add     x0, x0, :lo12:kernel_ticks
    ldr     x0, [x0]
    str     x0, [x20, #0]           // retorno em x0 do frame
    mov     x0, x20
    b       exc_ret
exc_yield:
    mov     x0, x20
    bl      sched_switch            // -> frame da proxima
    b       exc_ret
exc_exit:
    bl      sched_current_ptr
    mov     w1, #TASK_DONE
    str     w1, [x0, #0]
    mov     x0, x20
    bl      sched_switch
    b       exc_ret
exc_sleep:
    bl      sched_current_ptr
    mov     x2, x0                  // ptr da tarefa atual
    ldr     x0, [x20, #0]
    mov     x1, #TICK_MS
    udiv    x0, x0, x1
    cbnz    x0, 1f
    mov     x0, #1
1:  adrp    x1, kernel_ticks
    add     x1, x1, :lo12:kernel_ticks
    ldr     x1, [x1]
    add     x0, x0, x1
    str     x0, [x2, #16]
    mov     w1, #TASK_SLEEPING
    str     w1, [x2, #0]
    mov     x0, x20
    bl      sched_switch
    b       exc_ret
exc_do_irq:
    adrp    x0, irq_count
    add     x0, x0, :lo12:irq_count
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
#if PIOS_BOARD >= 4
    // GIC: ack -> INTID; 30 = timer fisico (tick+preempcao);
    // outros contam e levam EOI (sem driver de SPI ainda).
    bl      hal_gic_ack
    mov     w19, w0
    adrp    x0, last_irq_source
    add     x0, x0, :lo12:last_irq_source
    str     w19, [x0]
    cmp     w19, #1023
    b.eq    exc_ret                 // espurio: sem EOI
    cmp     w19, #30
    b.ne    1f
    adrp    x0, kernel_ticks
    add     x0, x0, :lo12:kernel_ticks
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    bl      timer_rearm
    mov     w0, w19
    bl      hal_gic_eoi
    mov     x0, x20
    bl      sched_switch
    b       exc_ret
1:  adrp    x0, gpu_irq_count
    add     x0, x0, :lo12:gpu_irq_count
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    mov     w0, w19
    bl      hal_gic_eoi
    mov     x0, x20
    b       exc_ret
#endif
    mov     x0, #0x40000000
    ldr     w19, [x0, #LOCAL_IRQ_SOURCE]
    adrp    x0, last_irq_source
    add     x0, x0, :lo12:last_irq_source
    str     w19, [x0]
    // fontes nao-timer: contar, tratar abaixo e mascarar no
    // controlador local p/ nunca entrar em tempestade; um
    // driver futuro volta a ligar com irq_enable_local.
    mov     w1, #IRQ_SRC_TIMER
    bic     w1, w19, w1
    cbz     w1, 0f
    mov     x0, #0x40000000
    ldr     w2, [x0, #LOCAL_TIMER_IRQCTL]
    bic     w2, w2, w1
    str     w2, [x0, #LOCAL_TIMER_IRQCTL]
0:
    tst     w19, #IRQ_SRC_MBOX0
    b.eq    1f
    adrp    x0, ipi_count
    add     x0, x0, :lo12:ipi_count
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    mov     x0, #0x40000000
    ldr     w1, [x0, #0x80]         // mailbox0 rd/clr nucleo 0
    str     w1, [x0, #0x80]         // escrever limpa os bits
1:  tst     w19, #IRQ_SRC_GPU
    b.eq    2f
    adrp    x0, gpu_irq_count
    add     x0, x0, :lo12:gpu_irq_count
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    // Sem driver de IRQ GPU ainda: mascarar tudo no legado
    // para nao entrar em storm; fica contado p/ diagnostico.
    movz    x0, #45568
    movk    x0, #16128, lsl #16
    movz    w1, #65535
    movk    w1, #65535, lsl #16
    str     w1, [x0, #0x21C]
    str     w1, [x0, #0x220]
    str     w1, [x0, #0x224]
2:  tst     w19, #IRQ_SRC_TIMER
    b.eq    3f
    adrp    x0, kernel_ticks
    add     x0, x0, :lo12:kernel_ticks
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    bl      timer_rearm
    mov     x0, x20
    bl      sched_switch            // preempcao no tick
    b       exc_ret
3:  mov     x0, x20
exc_ret:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret
exc_fatal:
    // Excecao nao tratada: registar e parar com diagnostico
    // (antes disto o sistema pendurava sem dizer nada).
    adrp    x0, fatal_esr
    add     x0, x0, :lo12:fatal_esr
    mrs     x1, esr_el1
    str     x1, [x0]
    adrp    x0, fatal_elr
    add     x0, x0, :lo12:fatal_elr
    ldr     x1, [x20, #248]
    str     x1, [x0]
    adrp    x0, fatal_count
    add     x0, x0, :lo12:fatal_count
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    adrp    x0, msg_fatal
    add     x0, x0, :lo12:msg_fatal
    bl      print_string
    adrp    x0, fatal_esr
    add     x0, x0, :lo12:fatal_esr
    ldr     x0, [x0]
    bl      print_hex
    adrp    x0, msg_fatal_elr
    add     x0, x0, :lo12:msg_fatal_elr
    bl      print_string
    adrp    x0, fatal_elr
    add     x0, x0, :lo12:fatal_elr
    ldr     x0, [x0]
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
1:  wfe
    b       1b

// ---------- Escalonador ----------
// Tarefa: +0 estado +8 frame +16 wake_tick +24 entry
//         +32 arg +40 trocas +48 pilha_topo (64 bytes)
sched_init:
    adrp    x0, sched_tasks
    add     x0, x0, :lo12:sched_tasks
    mov     w1, #TASK_RUNNING
    str     w1, [x0, #0]
    adrp    x1, sched_current
    add     x1, x1, :lo12:sched_current
    str     wzr, [x1]
    ret

// sched_current_ptr -> x0 = ptr da tarefa atual
sched_current_ptr:
    adrp    x0, sched_current
    add     x0, x0, :lo12:sched_current
    ldr     w0, [x0]
    adrp    x1, sched_tasks
    add     x1, x1, :lo12:sched_tasks
    add     x0, x1, x0, lsl #6
    ret

// sched_create: x0=entry x1=arg -> w0=id ou -1 (so nucleo 0)
sched_create:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    msr     daifset, #2
    mov     w21, #1
1:  cmp     w21, #TASK_MAX
    b.gt    9f
    adrp    x0, sched_tasks
    add     x0, x0, :lo12:sched_tasks
    add     x0, x0, x21, lsl #6
    ldr     w1, [x0, #0]
    cmp     w1, #TASK_FREE
    b.eq    2f
    cmp     w1, #TASK_DONE
    b.eq    2f
    add     w21, w21, #1
    b       1b
2:  // pilha da tarefa id: task_stacks + id*16KiB (id>=1)
    adrp    x1, task_stacks
    add     x1, x1, :lo12:task_stacks
    add     x1, x1, x21, lsl #14    // topo (TASK_STACK_SIZE)
    str     x1, [x0, #48]
    str     x19, [x0, #24]
    str     x20, [x0, #32]
    str     xzr, [x0, #40]
    str     xzr, [x0, #16]
    // frame inicial no topo da pilha
    sub     x2, x1, #FRAME_SIZE
    str     x2, [x0, #8]
    mov     x3, #0
3:  str     xzr, [x2, x3]
    add     x3, x3, #8
    cmp     x3, #FRAME_SIZE
    b.lt    3b
    str     x20, [x2, #0]           // x0 = arg
    adrp    x3, sched_task_exit
    add     x3, x3, :lo12:sched_task_exit
    str     x3, [x2, #240]          // x30: retorno = exit
    str     x19, [x2, #248]         // ELR = entry
    mov     x3, #0x005              // SPSR: EL1h, DAIF livre
    str     x3, [x2, #256]
    str     x1, [x2, #264]          // SP
    mov     w1, #TASK_READY
    str     w1, [x0, #0]
    msr     daifclr, #2
    mov     w0, w21
    b       8f
9:  msr     daifclr, #2
    mov     w0, #-1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

sched_task_exit:
    svc     #1
    b       sched_task_exit
sched_yield:
    svc     #0
    ret
sched_sleep_ms:                     // x0 = ms
    svc     #2
    ret
sched_ticks:                        // -> x0 = ticks (10 ms)
    adrp    x0, kernel_ticks
    add     x0, x0, :lo12:kernel_ticks
    ldr     x0, [x0]
    ret

// sched_switch: x0=frame atual -> x0=frame a restaurar.
// Chamado so de exception_dispatch (IRQ mascarada no handler).
// Acorda quem dormia, escolhe a proxima pronta em round-robin;
// se nao houver outra, devolve o mesmo frame.
sched_switch:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                 // frame atual
    // guardar frame na tarefa atual; se estava RUNNING, READY
    bl      sched_current_ptr
    str     x19, [x0, #8]
    ldr     w1, [x0, #0]
    cmp     w1, #TASK_RUNNING
    b.ne    1f
    mov     w1, #TASK_READY
    str     w1, [x0, #0]
1:  // acordar sleepers cujo prazo chegou
    adrp    x20, kernel_ticks
    add     x20, x20, :lo12:kernel_ticks
    ldr     x20, [x20]
    mov     w21, #0
2:  cmp     w21, #TASK_MAX
    b.gt    3f
    adrp    x0, sched_tasks
    add     x0, x0, :lo12:sched_tasks
    add     x0, x0, x21, lsl #6
    ldr     w1, [x0, #0]
    cmp     w1, #TASK_SLEEPING
    b.ne    21f
    ldr     x1, [x0, #16]
    cmp     x20, x1
    b.lt    21f
    mov     w1, #TASK_READY
    str     w1, [x0, #0]
21: add     w21, w21, #1
    b       2b
3:  // round-robin a partir da atual+1
    adrp    x0, sched_current
    add     x0, x0, :lo12:sched_current
    ldr     w20, [x0]               // atual
    mov     w21, #1                 // passos
4:  cmp     w21, #(TASK_MAX + 1)
    b.gt    7f                      // ninguem: ficar
    add     w1, w20, w21
    cmp     w1, #TASK_MAX
    b.le    5f
    sub     w1, w1, #(TASK_MAX + 1)
5:  adrp    x0, sched_tasks
    add     x0, x0, :lo12:sched_tasks
    add     x0, x0, x1, lsl #6
    ldr     w2, [x0, #0]
    cmp     w2, #TASK_READY
    b.ne    6f
    cmp     w1, w20
    b.eq    7f                      // so a atual: ficar, sem contar
    // trocar para w1
    mov     w2, #TASK_RUNNING
    str     w2, [x0, #0]
    ldr     x2, [x0, #40]
    add     x2, x2, #1
    str     x2, [x0, #40]
    adrp    x2, sched_current
    add     x2, x2, :lo12:sched_current
    str     w1, [x2]
    adrp    x2, sched_switches
    add     x2, x2, :lo12:sched_switches
    ldr     x3, [x2]
    add     x3, x3, #1
    str     x3, [x2]
    ldr     x0, [x0, #8]            // frame da proxima
    b       8f
6:  add     w21, w21, #1
    b       4b
7:  // ficar na atual (volta a RUNNING se estava READY)
    bl      sched_current_ptr
    ldr     w1, [x0, #0]
    cmp     w1, #TASK_READY
    b.ne    71f
    mov     w1, #TASK_RUNNING
    str     w1, [x0, #0]
71: mov     x0, x19
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

task_heartbeat:
    adrp    x0, heartbeat_count
    add     x0, x0, :lo12:heartbeat_count
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    mov     x0, #1000
    bl      sched_sleep_ms
    b       task_heartbeat

// ---------- Heap (HEAP-INICIO p/ teste Unicorn) ----------
// Bloco: +0 tamanho_total|usado(bit0) +8 tamanho_anterior
//        +16 magic +24 reservado; dados em +32, alinhado 16.
// Lista implicita first-fit varrendo a arena; free junta os
// vizinhos livres (anterior via tamanho_anterior).
heap_init_default:
    adrp    x0, heap_arena
    add     x0, x0, :lo12:heap_arena
    mov     x1, #0x400000
    b       heap_init
// heap_init: x0=base x1=tamanho (multiplo de 16)
heap_init:
    adrp    x2, heap_base
    add     x2, x2, :lo12:heap_base
    str     x0, [x2]
    adrp    x2, heap_size
    add     x2, x2, :lo12:heap_size
    str     x1, [x2]
    str     x1, [x0, #0]            // um bloco livre gigante
    str     xzr, [x0, #8]
    movz    x2, #20307
    movk    x2, #20553, lsl #16
    str     x2, [x0, #16]
    str     xzr, [x0, #24]
    adrp    x0, heap_allocs
    add     x0, x0, :lo12:heap_allocs
    str     xzr, [x0]
    adrp    x0, heap_frees
    add     x0, x0, :lo12:heap_frees
    str     xzr, [x0]
    adrp    x0, heap_errors
    add     x0, x0, :lo12:heap_errors
    str     xzr, [x0]
    ret

// kmalloc: x0=tamanho -> x0=ptr ou 0
kmalloc:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // necessario = alinhar16(tamanho)+32, minimo 48
    add     x19, x0, #15
    and     x19, x19, #~15
    add     x19, x19, #32
    cmp     x19, #48
    b.ge    1f
    mov     x19, #48
1:  adrp    x20, heap_base
    add     x20, x20, :lo12:heap_base
    ldr     x20, [x20]              // bloco atual
    adrp    x21, heap_size
    add     x21, x21, :lo12:heap_size
    ldr     x21, [x21]
    add     x21, x21, x20           // fim da arena
2:  cmp     x20, x21
    b.ge    9f                      // sem espaco
    ldr     x0, [x20, #0]
    and     x1, x0, #~1             // tamanho do bloco
    cbz     x1, 9f                  // arena corrompida
    tst     x0, #1
    b.ne    3f                      // usado: proximo
    cmp     x1, x19
    b.ge    4f                      // cabe
3:  add     x20, x20, x1
    b       2b
4:  // dividir se sobrar bloco util (>=48)
    sub     x2, x1, x19
    cmp     x2, #48
    b.lt    5f
    add     x3, x20, x19            // novo bloco livre
    str     x2, [x3, #0]
    str     x19, [x3, #8]
    movz    x4, #20307
    movk    x4, #20553, lsl #16
    str     x4, [x3, #16]
    str     xzr, [x3, #24]
    // corrigir tamanho_anterior do bloco seguinte
    add     x3, x3, x2
    cmp     x3, x21
    b.ge    5f
    str     x2, [x3, #8]
5:  ldr     x0, [x20, #0]
    and     x1, x0, #~1
    cmp     x1, x19
    b.eq    6f
    // houve divisao: tamanho deste bloco passa a x19
    mov     x1, x19
6:  orr     x1, x1, #1
    str     x1, [x20, #0]
    adrp    x0, heap_allocs
    add     x0, x0, :lo12:heap_allocs
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    add     x0, x20, #32
    b       8f
9:  mov     x0, #0
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// kfree: x0=ptr (0 = no-op). Double-free/invalido conta erro.
kfree:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    cbz     x0, 8f
    sub     x19, x0, #32            // cabecalho
    adrp    x0, heap_base
    add     x0, x0, :lo12:heap_base
    ldr     x20, [x0]
    cmp     x19, x20
    b.lt    9f
    adrp    x0, heap_size
    add     x0, x0, :lo12:heap_size
    ldr     x0, [x0]
    add     x21, x20, x0            // fim
    cmp     x19, x21
    b.ge    9f
    ldr     x0, [x19, #16]
    movz    x1, #20307
    movk    x1, #20553, lsl #16
    cmp     x0, x1
    b.ne    9f
    ldr     x0, [x19, #0]
    tst     x0, #1
    b.eq    9f                      // double-free
    and     x0, x0, #~1
    str     x0, [x19, #0]           // livre
    adrp    x1, heap_frees
    add     x1, x1, :lo12:heap_frees
    ldr     x2, [x1]
    add     x2, x2, #1
    str     x2, [x1]
    // juntar com o seguinte se livre
    add     x1, x19, x0
    cmp     x1, x21
    b.ge    2f
    ldr     x2, [x1, #0]
    tst     x2, #1
    b.ne    2f
    and     x2, x2, #~1
    add     x0, x0, x2
    str     x0, [x19, #0]
    add     x1, x19, x0
    cmp     x1, x21
    b.ge    2f
    str     x0, [x1, #8]
2:  // juntar com o anterior se livre
    ldr     x1, [x19, #8]           // tamanho anterior
    cbz     x1, 8f
    sub     x2, x19, x1
    cmp     x2, x20
    b.lt    8f
    ldr     x3, [x2, #0]
    tst     x3, #1
    b.ne    8f
    and     x3, x3, #~1
    cmp     x3, x1
    b.ne    8f                      // inconsistente: nao juntar
    ldr     x0, [x19, #0]
    add     x0, x0, x3
    str     x0, [x2, #0]
    add     x1, x2, x0
    cmp     x1, x21
    b.ge    8f
    str     x0, [x1, #8]
    b       8f
9:  adrp    x0, heap_errors
    add     x0, x0, :lo12:heap_errors
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// krealloc: x0=ptr x1=novo tamanho -> x0=ptr ou 0
krealloc:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    cbz     x19, 1f
    cbz     x20, 2f
    mov     x0, x20
    bl      kmalloc
    cbz     x0, 8f                   // antigo fica intacto
    mov     x21, x0
    // copiar min(antigo_util, novo)
    sub     x1, x19, #32
    ldr     x1, [x1, #0]
    and     x1, x1, #~1
    sub     x1, x1, #32
    cmp     x1, x20
    b.le    3f
    mov     x1, x20
3:  mov     x2, #0
4:  cmp     x2, x1
    b.ge    5f
    ldrb    w3, [x19, x2]
    strb    w3, [x21, x2]
    add     x2, x2, #1
    b       4b
5:  mov     x0, x19
    bl      kfree
    mov     x0, x21
    b       8f
1:  mov     x0, x20
    bl      kmalloc
    b       8f
2:  mov     x0, x19
    bl      kfree
    mov     x0, #0
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// heap_stats: x0=out (6 x u64): total, usado, livre,
// maior_livre, blocos, erros
heap_stats:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    adrp    x0, heap_size
    add     x0, x0, :lo12:heap_size
    ldr     x0, [x0]
    str     x0, [x19, #0]
    str     xzr, [x19, #8]
    str     xzr, [x19, #16]
    str     xzr, [x19, #24]
    str     xzr, [x19, #32]
    adrp    x0, heap_errors
    add     x0, x0, :lo12:heap_errors
    ldr     x0, [x0]
    str     x0, [x19, #40]
    adrp    x20, heap_base
    add     x20, x20, :lo12:heap_base
    ldr     x20, [x20]
    adrp    x21, heap_size
    add     x21, x21, :lo12:heap_size
    ldr     x21, [x21]
    add     x21, x21, x20
1:  cmp     x20, x21
    b.ge    8f
    ldr     x0, [x20, #0]
    and     x1, x0, #~1
    cbz     x1, 8f
    ldr     x2, [x19, #32]
    add     x2, x2, #1
    str     x2, [x19, #32]
    tst     x0, #1
    b.eq    2f
    ldr     x2, [x19, #8]
    add     x2, x2, x1
    str     x2, [x19, #8]
    b       3f
2:  ldr     x2, [x19, #16]
    add     x2, x2, x1
    str     x2, [x19, #16]
    ldr     x2, [x19, #24]
    cmp     x1, x2
    b.le    3f
    str     x1, [x19, #24]
3:  add     x20, x20, x1
    b       1b
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// heap_selftest -> w0=0 ok, senao codigo da falha (1..9).
// Aloca/liberta padroes e confirma fragmentacao/coalescencia;
// no fim a heap tem de voltar ao estado inicial (1 bloco).
heap_selftest:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    sub     sp, sp, #64             // stats em [sp]
    mov     x0, #100
    bl      kmalloc
    cbz     x0, 91f
    mov     x19, x0                 // A
    mov     w1, #0xAA
    strb    w1, [x19]
    strb    w1, [x19, #99]
    mov     x0, #200
    bl      kmalloc
    cbz     x0, 92f
    mov     x20, x0                 // B
    mov     x0, #100
    bl      kmalloc
    cbz     x0, 93f
    mov     x21, x0                 // C
    // alinhamento 16
    tst     x19, #15
    b.ne    94f
    tst     x20, #15
    b.ne    94f
    // libertar B e alocar D=150: tem de caber no buraco de B
    mov     x0, x20
    bl      kfree
    mov     x0, #150
    bl      kmalloc
    cbz     x0, 95f
    mov     x22, x0                 // D
    cmp     x22, x20
    b.ne    95f                     // first-fit reutiliza o buraco
    // padrao de A intacto
    ldrb    w1, [x19]
    cmp     w1, #0xAA
    b.ne    96f
    ldrb    w1, [x19, #99]
    cmp     w1, #0xAA
    b.ne    96f
    // realloc A 100->5000 preserva dados
    mov     x0, x19
    mov     x1, #5000
    bl      krealloc
    cbz     x0, 97f
    mov     x19, x0
    ldrb    w1, [x19, #99]
    cmp     w1, #0xAA
    b.ne    97f
    // alocacao impossivel falha sem partir nada
    adrp    x0, heap_size
    add     x0, x0, :lo12:heap_size
    ldr     x0, [x0]
    add     x0, x0, #4096
    bl      kmalloc
    cbnz    x0, 98f
    // double-free conta erro mas nao corrompe
    adrp    x0, heap_errors
    add     x0, x0, :lo12:heap_errors
    ldr     x23, [x0]
    mov     x0, x21
    bl      kfree
    mov     x0, x21
    bl      kfree                    // double-free
    adrp    x0, heap_errors
    add     x0, x0, :lo12:heap_errors
    ldr     x0, [x0]
    sub     x0, x0, x23
    cmp     x0, #1
    b.ne    99f
    mov     x0, x19
    bl      kfree
    mov     x0, x22
    bl      kfree
    // coalescencia total: 1 bloco, tudo livre
    mov     x0, sp
    bl      heap_stats
    ldr     x0, [sp, #32]           // blocos
    cmp     x0, #1
    b.ne    90f
    ldr     x0, [sp, #8]            // usado
    cbnz    x0, 90f
    mov     w0, #0
    b       8f
90: mov     w0, #10
    b       8f
91: mov     w0, #1
    b       8f
92: mov     w0, #2
    b       8f
93: mov     w0, #3
    b       8f
94: mov     w0, #4
    b       8f
95: mov     w0, #5
    b       8f
96: mov     w0, #6
    b       8f
97: mov     w0, #7
    b       8f
98: mov     w0, #8
    b       8f
99: mov     w0, #9
8:  add     sp, sp, #64
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret
// HEAP-FIM

// ---------- SMP (nucleos 1-3) ----------
// Trabalho por nucleo: +0 estado (0 livre,1 pedido,2 feito)
// +8 fn +16 arg +24 resultado (32 bytes por nucleo)
smp_start:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
#if PIOS_BOARD == 5
    // Pi 5: nucleos secundarios libertam-se por PSCI (SMC),
    // nao pela spin table 0xE0 do Pi3/Pi4. Sem driver PSCI
    // ainda: fica so o nucleo 0, dito no arranque.
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldr     x30, [sp, #80]
    ldp     x19, x20, [sp], #96
    ret
#endif
    // libertar 1-3 pela spin table do firmware
    adrp    x0, secondary_entry
    add     x0, x0, :lo12:secondary_entry
    mov     x1, #0xE0
    str     x0, [x1]
    mov     x1, #0xE8
    str     x0, [x1]
    mov     x1, #0xF0
    str     x0, [x1]
    dsb     sy
    sev
    // trabalho de prova: soma 1..100000 em cada nucleo
    mov     w19, #1
1:  cmp     w19, #3
    b.gt    2f
    mov     w0, w19
    adrp    x1, smp_demo_work
    add     x1, x1, :lo12:smp_demo_work
    movz    x2, #34464
    movk    x2, #1, lsl #16
    bl      smp_send_work
    add     w19, w19, #1
    b       1b
2:  // esperar ate 2 s pelos tres (sem bloquear para sempre)
    bl      sched_ticks
    add     x19, x0, #200
3:  mov     w20, #0                 // feitos
    mov     w1, #1
31: cmp     w1, #3
    b.gt    32f
    adrp    x0, smp_jobs
    add     x0, x0, :lo12:smp_jobs
    add     x0, x0, x1, lsl #5
    ldr     x0, [x0, #0]
    cmp     x0, #2
    b.ne    33f
    add     w20, w20, #1
33: add     w1, w1, #1
    b       31b
32: cmp     w20, #3
    b.ge    4f
    bl      sched_ticks
    cmp     x0, x19
    b.lt    3b
4:  adrp    x0, smp_online
    add     x0, x0, :lo12:smp_online
    str     w20, [x0]
    adrp    x0, msg_smp
    add     x0, x0, :lo12:msg_smp
    bl      print_string
    mov     w0, w20
    bl      print_dec
    adrp    x0, msg_smp2
    add     x0, x0, :lo12:msg_smp2
    bl      print_string
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// smp_send_work: w0=nucleo(1-3) x1=fn x2=arg -> w0=0/-1
smp_send_work:
    cmp     w0, #1
    b.lt    9f
    cmp     w0, #3
    b.gt    9f
    adrp    x3, smp_jobs
    add     x3, x3, :lo12:smp_jobs
    add     x3, x3, x0, lsl #5
    ldr     x4, [x3, #0]
    cmp     x4, #1
    b.eq    9f                      // ocupado
    str     x1, [x3, #8]
    str     x2, [x3, #16]
    str     xzr, [x3, #24]
    dsb     sy
    mov     x4, #1
    str     x4, [x3, #0]
    dsb     sy
    sev
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

// smp_demo_work: x0=n -> x0=soma 1..n (trabalho de prova)
smp_demo_work:
    mov     x1, #0
    mov     x2, #1
1:  cmp     x2, x0
    b.gt    2f
    add     x1, x1, x2
    add     x2, x2, #1
    b       1b
2:  mov     x0, x1
    ret

// Entrada dos nucleos 1-3 (spin table). EL2->EL1, pilha
// propria, FP ligado, DAIF mascarado (sem IRQ nestes nucleos
// por agora), ciclo wfe a espera de trabalhos.
secondary_entry:
    mrs     x0, currentel
    lsr     x0, x0, #2
    cmp     x0, #2
    b.ne    1f
    mov     x0, #(1 << 31)
    msr     hcr_el2, x0
    mov     x0, #0x3C5
    msr     spsr_el2, x0
    adrp    x0, secondary_el1
    add     x0, x0, :lo12:secondary_el1
    msr     elr_el2, x0
    eret
1:
secondary_el1:
    mrs     x19, mpidr_el1
    and     x19, x19, #3            // id do nucleo
    movz    x0, #0
    movk    x0, #8, lsl #16
    sub     x0, x0, x19, lsl #16    // 0x70000/0x60000/0x50000
    mov     sp, x0
    mrs     x0, cpacr_el1
    orr     x0, x0, #(3 << 20)
    msr     cpacr_el1, x0
    isb
    bl      hal_mmu_enable          // tabelas do nucleo 0
    adrp    x0, smp_alive
    add     x0, x0, :lo12:smp_alive
    mov     w1, #1
    str     w1, [x0, x19, lsl #2]
    dsb     sy
secondary_loop:
    adrp    x0, smp_jobs
    add     x0, x0, :lo12:smp_jobs
    add     x20, x0, x19, lsl #5    // trabalho deste nucleo
    ldr     x0, [x20, #0]
    cmp     x0, #1
    b.ne    2f
    ldr     x1, [x20, #8]
    ldr     x0, [x20, #16]
    blr     x1
    str     x0, [x20, #24]
    adrp    x0, smp_done_count
    add     x0, x0, :lo12:smp_done_count
    ldr     x1, [x0, x19, lsl #3]
    add     x1, x1, #1
    str     x1, [x0, x19, lsl #3]
    dsb     sy
    mov     x0, #2
    str     x0, [x20, #0]
    dsb     sy
    sev
    b       secondary_loop
2:  wfe
    b       secondary_loop

// ---------- Comandos de diagnostico do nucleo ----------
// cmd_nucleo: estado de IRQ/ticks/tarefas/heap/nucleos
cmd_nucleo:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    sub     sp, sp, #64
    adrp    x0, msg_nuc_el
    add     x0, x0, :lo12:msg_nuc_el
    bl      print_string
    mrs     x0, currentel
    lsr     x0, x0, #2
    bl      print_dec
    adrp    x0, msg_nuc_ticks
    add     x0, x0, :lo12:msg_nuc_ticks
    bl      print_string
    adrp    x0, kernel_ticks
    add     x0, x0, :lo12:kernel_ticks
    ldr     x0, [x0]
    bl      print_dec
    adrp    x0, msg_nuc_irq
    add     x0, x0, :lo12:msg_nuc_irq
    bl      print_string
    adrp    x0, irq_count
    add     x0, x0, :lo12:irq_count
    ldr     x0, [x0]
    bl      print_dec
    adrp    x0, msg_nuc_sw
    add     x0, x0, :lo12:msg_nuc_sw
    bl      print_string
    adrp    x0, sched_switches
    add     x0, x0, :lo12:sched_switches
    ldr     x0, [x0]
    bl      print_dec
    adrp    x0, msg_nuc_hb
    add     x0, x0, :lo12:msg_nuc_hb
    bl      print_string
    adrp    x0, heartbeat_count
    add     x0, x0, :lo12:heartbeat_count
    ldr     x0, [x0]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    adrp    x0, msg_nuc_cores
    add     x0, x0, :lo12:msg_nuc_cores
    bl      print_string
    mov     w19, #1
1:  cmp     w19, #3
    b.gt    2f
    mov     w0, w19
    add     w0, w0, #'0'
    bl      putc
    mov     w0, #'='
    bl      putc
    adrp    x0, smp_jobs
    add     x0, x0, :lo12:smp_jobs
    add     x0, x0, x19, lsl #5
    ldr     x0, [x0, #24]
    bl      print_dec
    mov     w0, #' '
    bl      putc
    add     w19, w19, #1
    b       1b
2:  mov     w0, #'\n'
    bl      putc
    mov     x0, sp
    bl      heap_stats
    adrp    x0, msg_nuc_heap
    add     x0, x0, :lo12:msg_nuc_heap
    bl      print_string
    ldr     x0, [sp, #0]
    lsr     x0, x0, #20
    bl      print_dec
    adrp    x0, msg_nuc_heap2
    add     x0, x0, :lo12:msg_nuc_heap2
    bl      print_string
    ldr     x0, [sp, #8]
    bl      print_dec
    adrp    x0, msg_nuc_heap3
    add     x0, x0, :lo12:msg_nuc_heap3
    bl      print_string
    ldr     x0, [sp, #24]
    bl      print_dec
    adrp    x0, msg_nuc_heap4
    add     x0, x0, :lo12:msg_nuc_heap4
    bl      print_string
    ldr     x0, [sp, #32]
    bl      print_dec
    adrp    x0, msg_nuc_heap5
    add     x0, x0, :lo12:msg_nuc_heap5
    bl      print_string
    ldr     x0, [sp, #40]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    add     sp, sp, #64
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// cmd_heap: auto-teste da heap
cmd_heap:
    stp     x19, x30, [sp, #-16]!
    bl      heap_selftest
    cbnz    w0, 1f
    adrp    x0, msg_heap_ok
    add     x0, x0, :lo12:msg_heap_ok
    bl      print_string
    b       2f
1:  mov     w19, w0
    adrp    x0, msg_heap_fail
    add     x0, x0, :lo12:msg_heap_fail
    bl      print_string
    mov     w0, w19
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
2:  ldp     x19, x30, [sp], #16
    ret

// cmd_tarefas: 3 tarefas a imprimir A/B/C em ciclo ocupado;
// so a preempcao do tick as intercala (nenhuma faz yield).
cmd_tarefas:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, msg_tarefas
    add     x0, x0, :lo12:msg_tarefas
    bl      print_string
    mov     w19, #0                 // ids criados em x19..x21? ids
    adrp    x0, task_demo_letter
    add     x0, x0, :lo12:task_demo_letter
    mov     x1, #'A'
    bl      sched_create
    mov     w19, w0
    adrp    x0, task_demo_letter
    add     x0, x0, :lo12:task_demo_letter
    mov     x1, #'B'
    bl      sched_create
    mov     w20, w0
    adrp    x0, task_demo_letter
    add     x0, x0, :lo12:task_demo_letter
    mov     x1, #'C'
    bl      sched_create
    mov     w21, w0
    // esperar as tres terminarem (yield + tick fazem o resto)
1:  mov     w0, #0
    // contar terminadas
    mov     x1, #0
    adrp    x2, sched_tasks
    add     x2, x2, :lo12:sched_tasks
    add     x3, x2, x19, lsl #6
    ldr     w3, [x3, #0]
    cmp     w3, #TASK_DONE
    b.ne    11f
    add     x1, x1, #1
11: add     x3, x2, x20, lsl #6
    ldr     w3, [x3, #0]
    cmp     w3, #TASK_DONE
    b.ne    12f
    add     x1, x1, #1
12: add     x3, x2, x21, lsl #6
    ldr     w3, [x3, #0]
    cmp     w3, #TASK_DONE
    b.ne    13f
    add     x1, x1, #1
13: cmp     x1, #3
    b.ge    2f
    bl      sched_yield
    b       1b
2:  mov     w0, #'\n'
    bl      putc
    adrp    x0, msg_tarefas_ok
    add     x0, x0, :lo12:msg_tarefas_ok
    bl      print_string
    adrp    x0, sched_switches
    add     x0, x0, :lo12:sched_switches
    ldr     x0, [x0]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

task_demo_letter:                   // x0 = letra
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #30
1:  mov     w0, w19
    bl      uart_putc
    // ocupado ~4 ms sem yield: a troca tem de vir do tick
    mrs     x0, cntfrq_el0
    mov     x1, #250
    udiv    x0, x0, x1
    mrs     x1, cntpct_el0
    add     x0, x0, x1
2:  mrs     x1, cntpct_el0
    cmp     x1, x0
    b.lt    2b
    sub     w20, w20, #1
    cbnz    w20, 1b
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret                             // retorno -> sched_task_exit

.section .rodata,"a",@progbits
msg_smp:        .asciz "Nucleos secundarios online: "
msg_smp2:       .asciz "/3 (trabalho de prova feito)\n"
msg_fatal:      .asciz "\nEXCECAO NAO TRATADA ESR=0x"
msg_fatal_elr:  .asciz " ELR=0x"
msg_nuc_el:     .asciz "Nucleo: EL"
msg_nuc_ticks:  .asciz " ticks="
msg_nuc_irq:    .asciz " irq="
msg_nuc_sw:     .asciz " trocas="
msg_nuc_hb:     .asciz " heartbeat="
msg_nuc_cores:  .asciz "Somas SMP (1..100000): "
msg_nuc_heap:   .asciz "Heap: "
msg_nuc_heap2:  .asciz " MiB, usado="
msg_nuc_heap3:  .asciz " maior_livre="
msg_nuc_heap4:  .asciz " blocos="
msg_nuc_heap5:  .asciz " erros="
msg_heap_ok:    .asciz "Heap: auto-teste OK (alloc/free/fragmentacao/coalescencia)\n"
msg_heap_fail:  .asciz "Heap: FALHA no auto-teste, codigo "
msg_tarefas:    .asciz "Tarefas A/B/C (preempcao por tick, sem yield):\n"
msg_tarefas_ok: .asciz "Tarefas terminadas. Trocas totais: "

.section .bss,"aw",@nobits
.align 3
kernel_ticks:   .quad 0
irq_count:      .quad 0
ipi_count:      .quad 0
gpu_irq_count:  .quad 0
last_irq_source:.word 0
fatal_count:    .quad 0
fatal_esr:      .quad 0
fatal_elr:      .quad 0
sched_current:  .word 0
sched_switches: .quad 0
heartbeat_count:.quad 0
sched_tasks:    .space 64 * (TASK_MAX + 1)
task_stacks:    .space TASK_STACK_SIZE * (TASK_MAX + 1)
heap_base:      .quad 0
heap_size:      .quad 0
heap_allocs:    .quad 0
heap_frees:     .quad 0
heap_errors:    .quad 0
.align 4
heap_arena:     .space HEAP_ARENA_SIZE
smp_online:     .word 0
smp_alive:      .space 16
smp_done_count: .space 32
smp_jobs:       .space 32 * 4
.section .text,"ax",@progbits
// NUCLEO-FIM
// ============================================================


// ------------------------------------------------------------
// Shell: le uma linha do UART, executa comandos
// ------------------------------------------------------------
shell_loop:
#if PIOS_BOARD != 5
    b       pish_serial_main   // v0.13: pish + legados
#endif
    adrp    x0, msg_prompt
    add     x0, x0, :lo12:msg_prompt
    bl      print_string

    adrp    x19, line_buffer
    add     x19, x19, :lo12:line_buffer
    mov     x20, #0                 // comprimento
read_char:
    bl      net_poll
    bl      usb_hotplug_poll
    bl      dbg_log_autosave_poll   // log auto -> depuracao.log
    bl      uart_try_getc
    cmp     w0, #0
    b.lt    read_char
    cmp     w0, #'\r'
    b.eq    line_done
    cmp     w0, #'\n'
    b.eq    line_done
    cmp     w0, #8
    b.eq    do_backspace
    cmp     w0, #127
    b.eq    do_backspace
    cmp     w0, #32
    b.lt    read_char
    cmp     x20, #126
    b.ge    read_char
    strb    w0, [x19, x20]
    add     x20, x20, #1
    bl      putc                    // eco
    b       read_char
do_backspace:
    cbz     x20, read_char
    sub     x20, x20, #1
    mov     w0, #8
    bl      putc
    mov     w0, #32
    bl      uart_putc
    mov     w0, #8
    bl      uart_putc
    b       read_char
line_done:
    strb    wzr, [x19, x20]
    mov     w0, #'\n'
    bl      putc
    cbz     x20, shell_loop
    bl      exec_command
    b       shell_loop

// strcmp: x0, x1 -> w0 = 0 se iguais
strcmp:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    2f
    cbnz    w2, 1b
    mov     w0, #0
    ret
2:  mov     w0, #1
    ret

// starts_with: x0 = linha, x1 = prefixo -> w0 = 0 se comeca
starts_with:
1:  ldrb    w3, [x1], #1
    cbz     w3, 2f
    ldrb    w2, [x0], #1
    cmp     w2, w3
    b.ne    3f
    b       1b
2:  mov     w0, #0
    ret
3:  mov     w0, #1
    ret

exec_command:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.ge    exec_ok
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_gui
    add     x1, x1, :lo12:str_cmd_gui
    bl      strcmp
    cbz     w0, do_gui
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_help
    add     x1, x1, :lo12:cmd_help
    bl      strcmp
    cbz     w0, do_help
    adrp    x0, msg_need_login
    add     x0, x0, :lo12:msg_need_login
    bl      print_string
    b       exec_done
exec_ok:

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_help
    add     x1, x1, :lo12:cmd_help
    bl      strcmp
    cbz     w0, do_help

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_info
    add     x1, x1, :lo12:cmd_info
    bl      strcmp
    cbz     w0, do_info

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_placa
    add     x1, x1, :lo12:cmd_placa
    bl      strcmp
    cbz     w0, do_placa

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_clear
    add     x1, x1, :lo12:cmd_clear
    bl      strcmp
    cbz     w0, do_clear

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_uptime
    add     x1, x1, :lo12:cmd_uptime
    bl      strcmp
    cbz     w0, do_uptime

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_nucleo
    add     x1, x1, :lo12:str_cmd_nucleo
    bl      strcmp
    cbz     w0, do_nucleo

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_heap
    add     x1, x1, :lo12:str_cmd_heap
    bl      strcmp
    cbz     w0, do_heap

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_tarefas
    add     x1, x1, :lo12:str_cmd_tarefas
    bl      strcmp
    cbz     w0, do_tarefas

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_ntp
    add     x1, x1, :lo12:str_cmd_ntp
    bl      strcmp
    cbz     w0, do_ntp

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_ntp_prefix
    add     x1, x1, :lo12:str_cmd_ntp_prefix
    bl      starts_with
    cbz     w0, do_ntp

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_eco
    add     x1, x1, :lo12:str_cmd_eco
    bl      strcmp
    cbz     w0, do_eco

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_eco_prefix
    add     x1, x1, :lo12:str_cmd_eco_prefix
    bl      starts_with
    cbz     w0, do_eco

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_bt_scan
    add     x1, x1, :lo12:str_cmd_bt_scan
    bl      strcmp
    cbz     w0, do_bt_scan

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_bt_patch
    add     x1, x1, :lo12:str_cmd_bt_patch
    bl      strcmp
    cbz     w0, do_bt_patch

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_bt_list
    add     x1, x1, :lo12:str_cmd_bt_list
    bl      strcmp
    cbz     w0, do_bt_list

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_bt_pair
    add     x1, x1, :lo12:str_cmd_bt_pair
    bl      starts_with
    cbz     w0, do_bt_pair

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_bt_unpair
    add     x1, x1, :lo12:str_cmd_bt_unpair
    bl      starts_with
    cbz     w0, do_bt_unpair

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_bt_off
    add     x1, x1, :lo12:str_cmd_bt_off
    bl      strcmp
    cbz     w0, do_bt_off

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_echo_prefix
    add     x1, x1, :lo12:cmd_echo_prefix
    bl      starts_with
    cbz     w0, do_echo

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_reboot
    add     x1, x1, :lo12:cmd_reboot
    bl      strcmp
    cbz     w0, do_reboot

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, cmd_halt
    add     x1, x1, :lo12:cmd_halt
    bl      strcmp
    cbz     w0, do_halt

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_gui
    add     x1, x1, :lo12:str_cmd_gui
    bl      strcmp
    cbz     w0, do_gui

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_sdinfo
    add     x1, x1, :lo12:str_cmd_sdinfo
    bl      strcmp
    cbz     w0, do_sdinfo

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_mbr
    add     x1, x1, :lo12:str_cmd_mbr
    bl      strcmp
    cbz     w0, do_mbr

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_ls
    add     x1, x1, :lo12:str_cmd_ls
    bl      strcmp
    cbz     w0, do_ls

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_cat
    add     x1, x1, :lo12:str_cmd_cat
    bl      starts_with
    cbz     w0, do_cat

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usb
    add     x1, x1, :lo12:str_cmd_usb
    bl      strcmp
    cbz     w0, do_usb

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_write
    add     x1, x1, :lo12:str_cmd_write
    bl      starts_with
    cbz     w0, do_write

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_rm
    add     x1, x1, :lo12:str_cmd_rm
    bl      starts_with
    cbz     w0, do_rm

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_sdtest
    add     x1, x1, :lo12:str_cmd_sdtest
    bl      strcmp
    cbz     w0, do_sdtest

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_net
    add     x1, x1, :lo12:str_cmd_net
    bl      strcmp
    cbz     w0, do_net

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_wifi
    add     x1, x1, :lo12:str_cmd_wifi
    bl      strcmp
    cbz     w0, do_wifi

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_wifi_off
    add     x1, x1, :lo12:str_cmd_wifi_off
    bl      strcmp
    cbz     w0, do_wifi_off

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_bt
    add     x1, x1, :lo12:str_cmd_bt
    bl      strcmp
    cbz     w0, do_bt

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_tcp
    add     x1, x1, :lo12:str_cmd_tcp
    bl      starts_with
    cbz     w0, do_tcp

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_beep
    add     x1, x1, :lo12:str_cmd_beep
    bl      strcmp
    cbz     w0, do_beep_default

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_beep_prefix
    add     x1, x1, :lo12:str_cmd_beep_prefix
    bl      starts_with
    cbz     w0, do_beep_arg

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_som
    add     x1, x1, :lo12:str_cmd_som
    bl      strcmp
    cbz     w0, do_som

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_som_teste
    add     x1, x1, :lo12:str_cmd_som_teste
    bl      strcmp
    cbz     w0, do_som_teste

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_som_off
    add     x1, x1, :lo12:str_cmd_som_off
    bl      strcmp
    cbz     w0, do_som_off

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbgadget
    add     x1, x1, :lo12:str_cmd_usbgadget
    bl      strcmp
    cbz     w0, do_usbgadget

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbg_status
    add     x1, x1, :lo12:str_cmd_usbg_status
    bl      strcmp
    cbz     w0, do_usbgadget

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbg_ligar
    add     x1, x1, :lo12:str_cmd_usbg_ligar
    bl      strcmp
    cbz     w0, do_usbgadget

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbg_otg
    add     x1, x1, :lo12:str_cmd_usbg_otg
    bl      strcmp
    cbz     w0, do_usbgadget

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbg_desligar
    add     x1, x1, :lo12:str_cmd_usbg_desligar
    bl      strcmp
    cbz     w0, do_usbgadget

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_log
    add     x1, x1, :lo12:str_cmd_log
    bl      strcmp
    cbz     w0, do_log

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_log_salvar
    add     x1, x1, :lo12:str_cmd_log_salvar
    bl      strcmp
    cbz     w0, do_log

    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_log_auto
    add     x1, x1, :lo12:str_cmd_log_auto
    bl      strcmp
    cbz     w0, do_log

    adrp    x0, msg_unknown
    add     x0, x0, :lo12:msg_unknown
    bl      print_string
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    bl      print_string
    mov     w0, #'\n'
    bl      putc
    b       exec_done

do_help:
    adrp    x0, msg_help
    add     x0, x0, :lo12:msg_help
    bl      print_string
    b       exec_done

do_clear:
    bl      fb_clear
    b       exec_done

do_echo:
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    add     x0, x0, #5              // saltar "echo "
    bl      print_string
    mov     w0, #'\n'
    bl      putc
    b       exec_done

do_uptime:
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    udiv    x0, x0, x1              // segundos
    bl      print_dec
    adrp    x0, msg_seconds
    add     x0, x0, :lo12:msg_seconds
    bl      print_string
    b       exec_done

do_placa:
    bl      hal_print_board
    b       exec_done

do_info:
    bl      hal_print_board
    adrp    x0, msg_info1
    add     x0, x0, :lo12:msg_info1
    bl      print_string
    mrs     x0, midr_el1
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
    adrp    x0, msg_info2
    add     x0, x0, :lo12:msg_info2
    bl      print_string
    mrs     x0, currentel
    lsr     x0, x0, #2
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    adrp    x0, msg_info3
    add     x0, x0, :lo12:msg_info3
    bl      print_string
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
    b       exec_done

do_reboot:
    adrp    x0, msg_reboot
    add     x0, x0, :lo12:msg_reboot
    bl      print_string
    movz    x0, #(PM_BASE & 0xFFFF)
    movk    x0, #((PM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((PM_BASE >> 32) & 0xFFFF), lsl #32
    movz    w1, #10
    movk    w1, #23040, lsl #16
    str     w1, [x0, #0x24]         // PM_WDOG: timeout curto
    movz    w1, #32
    movk    w1, #23040, lsl #16
    str     w1, [x0, #0x1C]         // PM_RSTC: full reset
1:  wfe
    b       1b

do_halt:
    adrp    x0, msg_halt
    add     x0, x0, :lo12:msg_halt
    bl      print_string
1:  wfe
    b       1b

do_gui:
    bl      gui_main
    b       exec_done
do_sdinfo:
    bl      cmd_sdinfo
    b       exec_done
do_mbr:
    bl      cmd_mbr
    b       exec_done
do_ls:
    bl      cmd_ls
    b       exec_done
do_cat:
    bl      cmd_cat
    b       exec_done
do_usb:
    bl      cmd_usb
    b       exec_done
do_write:
    bl      cmd_write
    b       exec_done
do_rm:
    bl      cmd_rm
    b       exec_done
do_sdtest:
    bl      cmd_sdtest
    b       exec_done
do_net:
    bl      cmd_net
    b       exec_done
do_wifi:
    bl      cmd_wifi
    b       exec_done
do_wifi_off:
    bl      wifi_disconnect_user
    bl      wifi_status_print
    b       exec_done
do_bt:
    bl      cmd_bt
    b       exec_done
do_nucleo:
    bl      cmd_nucleo
    b       exec_done
do_heap:
    bl      cmd_heap
    b       exec_done
do_tarefas:
    bl      cmd_tarefas
    b       exec_done
do_ntp:
    bl      cmd_ntp
    b       exec_done
do_eco:
    bl      cmd_eco
    b       exec_done
do_bt_scan:
    bl      cmd_bt_scan
    b       exec_done
do_bt_patch:
    bl      cmd_bt_patch
    b       exec_done
do_bt_list:
    bl      cmd_bt_list
    b       exec_done
do_bt_pair:
    bl      cmd_bt_pair_line
    b       exec_done
do_bt_unpair:
    bl      cmd_bt_unpair_line
    b       exec_done
do_bt_off:
    bl      bt_power_off
    b       exec_done
do_tcp:
    bl      cmd_tcp
    b       exec_done
do_som:
    bl      sound_status_print
    b       exec_done
do_som_teste:
    bl      sound_startup
    b       exec_done
do_som_off:
    bl      sound_off
    b       exec_done
do_usbgadget:
    bl      cmd_usbgadget
    b       exec_done
do_log:
    bl      cmd_log
    b       exec_done
do_beep_default:
    mov     w0, #880
    mov     w1, #250
    bl      sound_beep
    b       exec_done
do_beep_arg:
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    add     x0, x0, #5
    mov     w1, #0
    mov     w2, #0
1:  ldrb    w3, [x0], #1
    cmp     w3, #'0'
    b.lt    2f
    cmp     w3, #'9'
    b.gt    2f
    mov     w2, #1
    mov     w4, #10000
    cmp     w1, w4
    b.ge    1b
    sub     w3, w3, #'0'
    mov     w4, #10
    mul     w1, w1, w4
    add     w1, w1, w3
    b       1b
2:  cbz     w2, do_beep_default
    mov     w0, w1
    mov     w1, #250
    bl      sound_beep
    b       exec_done

exec_done:
    ldp     x29, x30, [sp], #16
    ret

.include "hal.S"   // deteccao Pi3/Pi4/Pi5, GIC, layout 4K
.include "gui.S"
.include "topbar_draw.S" // barra superior: TOPBAR_H p/ apps.S
.include "apps.S"
.include "topbar_state.S"
.include "topbar_menu.S"
.include "files.S"
.include "sd.S"
.include "fs.S"
.include "fs4.S"   // PiOSFS v4: nucleo ligado ao fs.S
.include "users.S" // utilizadores/guard ligados (ver docs)
.include "fonts.S"
.include "usb.S"
.include "usbgadget.S" // depuracao USB CDC-ACM + registo (docs/DEPURACAO-USB.md)
.include "net.S"
.include "wifi.S" // driver Wi-Fi FullMAC SDIO/SDPCM/BCDC
.include "web_css.S" // CSS do Navegador (autonomo)
.include "mail.S" // inclui html.S no fim
.include "js.S"      // JavaScript do Navegador (apos html.S)
.include "sound.S"
.include "media.S"
.equ PIOS_H264_TU_ASM, 1 // TU unica: ver binding em h264.S
.include "h264.S"        // H.264 Constrained Baseline: nucleo intra
.include "h264_deblock.S" // filtro de deblocking (frente B)
.include "h264_inter.S"  // predicao inter P (frente B)
.include "h264_pslice.S" // sintaxe de fatia P (frente B2)
.include "settings.S"
.include "crypto.S" // ChaCha/Poly1305/X25519/SHA-512 p/ TLS e SSH
.include "tls_crypto.S" // AES-GCM/SHA-256/384/P-256/P-384/RSA/Ed25519
.include "wifi_wpa.S" // WPA2/WPA3: PBKDF2/PTK/MIC/GTK/SAE (apos tls_crypto)
.include "tls_x509.S"   // X.509 + raizes Mozilla (tls_roots.inc)
.include "tls.S"        // TLS 1.3 (https/SMTPS/IMAPS/STARTTLS)
.include "browser_net.S" // HTTP/HTTPS do Navegador (apos tls.S)
.include "ssh.S"    // config SSH (servidor apos TLS; desligado)
.include "session.S" // sessao/login/usuarios ligados
.include "pia.S"
.include "zip.S"     // DEFLATE/CRC p/ pish e Gerenciador
.include "zipfile.S" // arquivos ZIP criar/extrair
.include "pish.S"    // shell do Terminal/serie (apos pia.S)
.include "browser.S" // Navegador (app 18)
.include "terminal.S" // Terminal com pish (app 0)

// ------------------------------------------------------------
// Dados
// ------------------------------------------------------------
.section .rodata,"a",@progbits
msg_banner:
    .asciz "PiOS-ASM v0.13 - Raspberry Pi 3/4/5, 100% assembly AArch64\n"
msg_pi5_partial:
    .asciz "Pi 5: SD/USB/Ethernet/GPIO (RP1) e video KMS ainda sem driver; shell serie ativa. Ver docs/PLACAS.md\n"
msg_help_hint:
    .asciz "Escreve 'help' na consola serie (UART 115200).\n"
msg_prompt:
    .asciz "pios> "
msg_unknown:
    .asciz "Comando desconhecido: "
msg_help:
    .asciz "Comandos:\n  help    esta ajuda\n  info    placa, CPU, nivel de excecao, framebuffer\n  placa   placa detetada (Pi 3/4/5) e fonte\n  uptime  segundos desde a inicializacao\n  echo X  imprime X\n  clear   limpa a tela HDMI\n  gui     ambiente grafico (q sai)\n  sdinfo  inicializa/mostra o cartao SD\n  mbr     particoes do cartao\n  ls      arquivos PiOSFS (particao 2)\n  cat X   mostra o arquivo X\n  usb     inicializa USB/HID (experimental)\n  usbgadget [ligar|desligar|otg]  consola depuracao USB CDC-ACM (Pi4/Pi5 USB-C)\n  log [salvar|auto]  registo depuracao (depuracao.log no cartao)\n  write N T  salva texto T no arquivo N (PiOSFS v4)\n  rm N    exclui o arquivo N\n  sdtest  testa escrita SD em bloco reservado\n  net     Ethernet LAN9514: DHCP/ARP/ping\n  wifi    Wi-Fi: firmware/scan/estado (wifi off desliga)\n  bt      Bluetooth: bt scan/list/pair N [PIN]/unpair N/off\n  nucleo  IRQ/ticks/tarefas/heap/nucleos SMP\n  heap    auto-teste do alocador\n  tarefas demo do escalonador preemptivo (A/B/C)\n  ntp [servidor]  acertar relogio/calendario pela rede (sem RTC)\n  eco [porta]  servidor TCP de eco (listen; q sai)\n  tcp IP/NOME PORTA [texto]  cliente TCP (execute net antes)\n  beep [Hz]  tom no jack de fones\n  som     estado do audio PWM (som teste/off)\n  reboot  reinicia o Pi\n  halt    para o CPU\n"
msg_info1:
    .asciz "MIDR_EL1: 0x"
msg_info2:
    .asciz "Exception level: "
msg_info3:
    .asciz "Framebuffer: 0x"
msg_seconds:
    .asciz " segundos\n"
msg_reboot:
    .asciz "A reiniciar...\n"
msg_halt:
    .asciz "CPU parado. Desliga a alimentacao.\n"
cmd_help:        .asciz "help"
cmd_info:        .asciz "info"
cmd_placa:       .asciz "placa"
cmd_clear:       .asciz "clear"
cmd_uptime:      .asciz "uptime"
str_cmd_nucleo:      .asciz "nucleo"
str_cmd_heap:        .asciz "heap"
str_cmd_tarefas:     .asciz "tarefas"
str_cmd_ntp:         .asciz "ntp"
str_cmd_ntp_prefix:  .asciz "ntp "
str_cmd_eco:         .asciz "eco"
str_cmd_eco_prefix:  .asciz "eco "
str_cmd_bt_scan:     .asciz "bt scan"
str_cmd_bt_patch:    .asciz "bt patch"
str_cmd_bt_list:     .asciz "bt list"
str_cmd_bt_pair:     .asciz "bt pair "
str_cmd_bt_unpair:   .asciz "bt unpair "
str_cmd_bt_off:      .asciz "bt off"
cmd_echo_prefix: .asciz "echo "
cmd_reboot:      .asciz "reboot"
cmd_halt:        .asciz "halt"
str_cmd_gui:         .asciz "gui"
msg_need_login: .asciz "Inicie sessao primeiro (comando gui).\n"
str_cmd_sdinfo:      .asciz "sdinfo"
str_cmd_mbr:         .asciz "mbr"
str_cmd_ls:          .asciz "ls"
str_cmd_cat:  .asciz "cat "
str_cmd_usb:         .asciz "usb"
str_cmd_write:  .asciz "write "
str_cmd_rm:     .asciz "rm "
str_cmd_sdtest: .asciz "sdtest"
str_cmd_net:     .asciz "net"
str_cmd_wifi:    .asciz "wifi"
str_cmd_wifi_off:.asciz "wifi off"
str_cmd_bt:      .asciz "bt"
str_cmd_tcp:     .asciz "tcp "
str_cmd_beep:    .asciz "beep"
str_cmd_beep_prefix: .asciz "beep "
str_cmd_som:     .asciz "som"
str_cmd_som_teste: .asciz "som teste"
str_cmd_som_off: .asciz "som off"

.include "font.inc"
.include "font_prop.inc"

.section .data,"aw",@progbits
.align 4
// Mensagem mailbox: pedir framebuffer 1024x768x32
mbox_msg:
    .word mbox_end - mbox_msg       // tamanho total
    .word 0                         // pedido
    // Tag: tamanho fisico
    .word 0x00048003
    .word 8
    .word 0
    .word FB_WIDTH
    .word FB_HEIGHT
    // Tag: tamanho virtual
    .word 0x00048004
    .word 8
    .word 0
    .word FB_WIDTH
    .word FB_HEIGHT
    // Tag: profundidade de cor
    .word 0x00048005
    .word 4
    .word 0
    .word 32
    // Tag: ordem de pixel (0 = BGR, 1 = RGB). As cores do
    // codigo sao 0x00RRGGBB; em little-endian os bytes na
    // memoria sao B,G,R,X, logo a ordem certa e BGR (0).
    // Com 1, R e B trocam (visto no QEMU raspi3b: fundo
    // azul-petroleo saia castanho/azeitona).
    .word 0x00048006
    .word 4
    .word 0
    .word 0
    // Tag: alocar framebuffer -> ponteiro em 0x5C, tamanho em 0x60
    .word 0x00040001
    .word 8
    .word 0
    .word 16                        // alinhamento pedido
    .word 0                         // tamanho devolvido
    // Tag: pitch -> valor em 0x70
    .word 0x00040008
    .word 4
    .word 0
    .word 0
    .word 0                         // fim das tags
mbox_end:

.section .bss,"aw",@nobits
.align 3
fb_ptr:     .quad 0
fb_pitch:   .word 0
cursor_x:   .word 0
cursor_y:   .word 0
line_buffer: .space 128
