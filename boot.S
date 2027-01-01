// ============================================================
// PiOS-ASM v0.7 - sistema operacional bare-metal para Raspberry Pi 3
// 100% assembly AArch64. Sem C, sem bibliotecas, sem Linux.
//
// Arranque: o firmware do Pi carrega kernel8.img em 0x80000 e
// salta para _start. So o nucleo 0 trabalha; os outros dormem.
//
// Perifericos usados (BCM2837, base 0x3F000000):
//   GPIO  0x3F200000  - pinos 14/15 para UART
//   UART0 0x3F201000  - PL011, consola serie 115200 8N1
//   MBOX  0x3F00B880  - mailbox para pedir framebuffer HDMI
//   PM    0x3F100000  - watchdog, para reboot
// ============================================================

.equ PERIPHERAL_BASE, 0x3F000000
.equ GPIO_BASE,       0x3F200000
.equ UART0_BASE,      0x3F201000
.equ MBOX_BASE,       0x3F00B880
.equ PM_BASE,         0x3F100000

.equ FB_WIDTH,  1024
.equ FB_HEIGHT, 768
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
    // So o nucleo 0 continua; os outros ficam em espera
    mrs     x0, mpidr_el1
    and     x0, x0, #3
    cbnz    x0, park_core

    // Pilha logo abaixo do endereco de carga
    ldr     x0, =0x80000
    mov     sp, x0

    // Ligar FP/NEON (descodificador MP3 usa ponto flutuante)
    mrs     x0, cpacr_el1
    orr     x0, x0, #(3 << 20)
    msr     cpacr_el1, x0
    isb

    // Limpar BSS
    ldr     x0, =__bss_start
    ldr     x1, =__bss_end
1:  cmp     x0, x1
    b.ge    2f
    str     xzr, [x0], #8
    b       1b
2:
    bl      uart_init
    bl      fb_init

    ldr     x0, =msg_banner
    bl      print_string
    ldr     x0, =msg_help_hint
    bl      print_string
    bl      settings_load
    bl      pia_init_hooks
    ldr     x0, =cfg_startup_snd
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sound_startup
1:

    b       shell_loop

park_core:
    wfe
    b       park_core

// ------------------------------------------------------------
// UART0 (PL011) nos GPIO 14 (TX) e 15 (RX), 115200 8N1
// Requer init_uart_clock=48000000 no config.txt
// ------------------------------------------------------------
uart_init:
    ldr     x0, =GPIO_BASE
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

    ldr     x0, =UART0_BASE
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

// uart_putc: w0 = carater
uart_putc:
    ldr     x1, =UART0_BASE
1:  ldr     w2, [x1, #0x18]         // UARTFR
    tst     w2, #(1 << 5)           // TXFF: FIFO cheia?
    b.ne    1b
    str     w0, [x1, #0x00]         // UARTDR
    ret

// uart_getc: devolve w0 = carater (bloqueante)
uart_getc:
    ldr     x1, =UART0_BASE
1:  ldr     w2, [x1, #0x18]
    tst     w2, #(1 << 4)           // RXFE: FIFO vazia?
    b.ne    1b
    ldr     w0, [x1, #0x00]
    and     w0, w0, #0xFF
    ret

// uart_try_getc: w0 = carater ou -1 se nao houver
uart_try_getc:
    ldr     x1, =UART0_BASE
    ldr     w2, [x1, #0x18]
    tst     w2, #(1 << 4)
    b.eq    1f
    mov     w0, #-1
    ret
1:  ldr     w0, [x1, #0x00]
    and     w0, w0, #0xFF
    ret

// ------------------------------------------------------------
// Framebuffer HDMI via mailbox (property tags, canal 8)
// ------------------------------------------------------------
fb_init:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =mbox_msg
    // O endereco vai com os 4 bits baixos = canal 8;
    // a GPU ve o endereco pelo barramento (alias 0xC0000000)
    orr     x1, x0, #0xC0000000
    orr     x1, x1, #8
    ldr     x2, =MBOX_BASE
1:  ldr     w3, [x2, #0x18]         // STATUS
    tst     w3, #(1 << 31)          // FULL?
    b.ne    1b
    str     w1, [x2, #0x20]         // WRITE
2:  ldr     w3, [x2, #0x18]
    tst     w3, #(1 << 30)          // EMPTY?
    b.ne    2b
    ldr     w3, [x2, #0x00]         // READ
    and     w3, w3, #0xF
    cmp     w3, #8
    b.ne    2b

    // Resposta: ponteiro do framebuffer e pitch
    ldr     x0, =mbox_msg
    ldr     w1, [x0, #0x5C]         // ponteiro devolvido pela tag "allocate"
    and     w1, w1, #0x3FFFFFFF     // endereco fisico ARM
    ldr     x2, =fb_ptr
    str     x1, [x2]
    ldr     w1, [x0, #0x70]         // valor devolvido pela tag "pitch"
    ldr     x2, =fb_pitch
    str     w1, [x2]

    bl      fb_clear
    ldp     x29, x30, [sp], #16
    ret

fb_clear:
    ldr     x0, =fb_ptr
    ldr     x0, [x0]
    cbz     x0, 2f
    ldr     w1, =COLOR_BG
    mov     x2, #(FB_WIDTH * FB_HEIGHT)
1:  str     w1, [x0], #4
    subs    x2, x2, #1
    b.ne    1b
2:  ldr     x0, =cursor_x
    str     wzr, [x0]
    ldr     x0, =cursor_y
    str     wzr, [x0]
    ret


// fb_scroll: desloca o framebuffer uma linha de texto para
// cima e limpa a ultima linha; cursor_y = ROWS-1.
fb_scroll:
    ldr     x0, =fb_ptr
    ldr     x0, [x0]               // dst
    cbz     x0, 3f
    ldr     x1, =fb_pitch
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
2:  ldr     w5, =COLOR_BG          // limpar ultima linha
    mov     x4, x2
21: cbz     x4, 3f
    str     w5, [x0], #4
    sub     x4, x4, #4
    b       21b
3:  ldr     x0, =cursor_y
    mov     w1, #(ROWS - 1)
    str     w1, [x0]
    ret

// fb_putc: w0 = carater ASCII; trata \n, \r, backspace
fb_putc:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x22, [sp, #16]
    mov     w19, w0
    ldr     x20, =fb_ptr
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
    ldr     x21, =font_data
    add     x21, x21, x0, lsl #4

    ldr     x0, =cursor_x
    ldr     w22, [x0]               // coluna
    ldr     x0, =cursor_y
    ldr     w1, [x0]                // linha
    ldr     x0, =fb_pitch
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
    ldr     w9, =COLOR_FG
    b       fb_pixel
fb_bg:
    ldr     w9, =COLOR_BG
fb_pixel:
    // pixel (x*2, y*2) e vizinhos: escala 2x2
    ldr     x0, =fb_pitch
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
    ldr     x0, =cursor_x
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
    ldr     x0, =cursor_x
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
    ldr     x0, =cursor_x
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
    b       fb_putc_done

fb_newline:
    ldr     x0, =cursor_x
    str     wzr, [x0]
    ldr     x0, =cursor_y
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
    ldr     x0, =gui_active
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

// ------------------------------------------------------------
// Shell: le uma linha do UART, executa comandos
// ------------------------------------------------------------
shell_loop:
    ldr     x0, =msg_prompt
    bl      print_string

    ldr     x19, =line_buffer
    mov     x20, #0                 // comprimento
read_char:
    bl      net_poll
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

    ldr     x0, =line_buffer
    ldr     x1, =cmd_help
    bl      strcmp
    cbz     w0, do_help

    ldr     x0, =line_buffer
    ldr     x1, =cmd_info
    bl      strcmp
    cbz     w0, do_info

    ldr     x0, =line_buffer
    ldr     x1, =cmd_clear
    bl      strcmp
    cbz     w0, do_clear

    ldr     x0, =line_buffer
    ldr     x1, =cmd_uptime
    bl      strcmp
    cbz     w0, do_uptime

    ldr     x0, =line_buffer
    ldr     x1, =cmd_echo_prefix
    bl      starts_with
    cbz     w0, do_echo

    ldr     x0, =line_buffer
    ldr     x1, =cmd_reboot
    bl      strcmp
    cbz     w0, do_reboot

    ldr     x0, =line_buffer
    ldr     x1, =cmd_halt
    bl      strcmp
    cbz     w0, do_halt

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_gui
    bl      strcmp
    cbz     w0, do_gui

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_sdinfo
    bl      strcmp
    cbz     w0, do_sdinfo

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_mbr
    bl      strcmp
    cbz     w0, do_mbr

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_ls
    bl      strcmp
    cbz     w0, do_ls

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_cat
    bl      starts_with
    cbz     w0, do_cat

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_usb
    bl      strcmp
    cbz     w0, do_usb

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_write
    bl      starts_with
    cbz     w0, do_write

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_rm
    bl      starts_with
    cbz     w0, do_rm

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_sdtest
    bl      strcmp
    cbz     w0, do_sdtest

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_net
    bl      strcmp
    cbz     w0, do_net

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_bt
    bl      strcmp
    cbz     w0, do_bt

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_tcp
    bl      starts_with
    cbz     w0, do_tcp

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_beep
    bl      strcmp
    cbz     w0, do_beep_default

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_beep_prefix
    bl      starts_with
    cbz     w0, do_beep_arg

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_som
    bl      strcmp
    cbz     w0, do_som

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_som_teste
    bl      strcmp
    cbz     w0, do_som_teste

    ldr     x0, =line_buffer
    ldr     x1, =str_cmd_som_off
    bl      strcmp
    cbz     w0, do_som_off

    ldr     x0, =msg_unknown
    bl      print_string
    ldr     x0, =line_buffer
    bl      print_string
    mov     w0, #'\n'
    bl      putc
    b       exec_done

do_help:
    ldr     x0, =msg_help
    bl      print_string
    b       exec_done

do_clear:
    bl      fb_clear
    b       exec_done

do_echo:
    ldr     x0, =line_buffer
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
    ldr     x0, =msg_seconds
    bl      print_string
    b       exec_done

do_info:
    ldr     x0, =msg_info1
    bl      print_string
    mrs     x0, midr_el1
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
    ldr     x0, =msg_info2
    bl      print_string
    mrs     x0, currentel
    lsr     x0, x0, #2
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    ldr     x0, =msg_info3
    bl      print_string
    ldr     x0, =fb_ptr
    ldr     x0, [x0]
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
    b       exec_done

do_reboot:
    ldr     x0, =msg_reboot
    bl      print_string
    ldr     x0, =PM_BASE
    ldr     w1, =0x5A00000A
    str     w1, [x0, #0x24]         // PM_WDOG: timeout curto
    ldr     w1, =0x5A000020
    str     w1, [x0, #0x1C]         // PM_RSTC: full reset
1:  wfe
    b       1b

do_halt:
    ldr     x0, =msg_halt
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
do_bt:
    bl      cmd_bt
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
do_beep_default:
    mov     w0, #880
    mov     w1, #250
    bl      sound_beep
    b       exec_done
do_beep_arg:
    ldr     x0, =line_buffer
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

.include "gui.S"
.include "apps.S"
.include "files.S"
.include "sd.S"
.include "fs.S"
.include "usb.S"
.include "net.S"
.include "mail.S"
.include "sound.S"
.include "media.S"
.include "settings.S"
.include "pia.S"

// ------------------------------------------------------------
// Dados
// ------------------------------------------------------------
.section .rodata,"a",@progbits
msg_banner:
    .asciz "PiOS-ASM v0.7 - Raspberry Pi 3, 100% assembly AArch64\n"
msg_help_hint:
    .asciz "Escreve 'help' na consola serie (UART 115200).\n"
msg_prompt:
    .asciz "pios> "
msg_unknown:
    .asciz "Comando desconhecido: "
msg_help:
    .asciz "Comandos:\n  help    esta ajuda\n  info    CPU, nivel de excecao, framebuffer\n  uptime  segundos desde a inicializacao\n  echo X  imprime X\n  clear   limpa a tela HDMI\n  gui     ambiente grafico (q sai)\n  sdinfo  inicializa/mostra o cartao SD\n  mbr     particoes do cartao\n  ls      arquivos PiOSFS (particao 2)\n  cat X   mostra o arquivo X\n  usb     inicializa USB/HID (experimental)\n  write N T  salva texto T no arquivo N (PiOSFS v3)\n  rm N    exclui o arquivo N\n  sdtest  testa escrita SD em bloco reservado\n  net     Ethernet LAN9514: DHCP/ARP/ping\n  bt      Bluetooth HCI: reset/versao\n  tcp IP/NOME PORTA [texto]  cliente TCP (execute net antes)\n  beep [Hz]  tom no jack de fones\n  som     estado do audio PWM (som teste/off)\n  reboot  reinicia o Pi\n  halt    para o CPU\n"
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
cmd_clear:       .asciz "clear"
cmd_uptime:      .asciz "uptime"
cmd_echo_prefix: .asciz "echo "
cmd_reboot:      .asciz "reboot"
cmd_halt:        .asciz "halt"
str_cmd_gui:         .asciz "gui"
str_cmd_sdinfo:      .asciz "sdinfo"
str_cmd_mbr:         .asciz "mbr"
str_cmd_ls:          .asciz "ls"
str_cmd_cat:  .asciz "cat "
str_cmd_usb:         .asciz "usb"
str_cmd_write:  .asciz "write "
str_cmd_rm:     .asciz "rm "
str_cmd_sdtest: .asciz "sdtest"
str_cmd_net:     .asciz "net"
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
