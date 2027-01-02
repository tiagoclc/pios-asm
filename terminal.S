    .section .text,"ax",@progbits
// ============================================================
// terminal.S - app Terminal (id 0) com a shell pish (v0.13).
// Scrollback proprio (48 KiB, sem cores ANSI: sequencias de
// escape sao retiradas, dito), prompt/edicao/historico/Tab/
// Ctrl da pish via pish_feed_key. Desenvolvido por tiagoclc.
// ============================================================

.equ TERM_SB_CAP, 49152

term_ensure:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, term_started
    add     x0, x0, :lo12:term_started
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     w0, #1
    adrp    x1, term_started
    add     x1, x1, :lo12:term_started
    str     w0, [x1]
    bl      pish_init
    adrp    x0, term_out_cb
    add     x0, x0, :lo12:term_out_cb
    bl      pish_set_output
    adrp    x0, term_poll_cb
    add     x0, x0, :lo12:term_poll_cb
    bl      pish_set_poll_hook
    adrp    x0, term_legacy_cb
    add     x0, x0, :lo12:term_legacy_cb
    bl      pish_set_legacy_hook
    adrp    x0, term_welcome
    add     x0, x0, :lo12:term_welcome
    bl      term_puts
9:  ldp     x19, x30, [sp], #16
    ret

term_on_open:
    stp     x19, x30, [sp, #-16]!
    bl      term_ensure
    ldp     x19, x30, [sp], #16
    ret

term_puts:                      // x0=str
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    bl      term_out_cb
    b       1b
9:  ldp     x19, x30, [sp], #16
    ret

// saida da pish -> scrollback (tira ANSI, trata \r \b \t)
term_out_cb:                    // w0=carater
    adrp    x1, term_esc
    add     x1, x1, :lo12:term_esc
    ldr     w2, [x1]
    cbnz    w2, 5f
    cmp     w0, #27
    b.ne    1f
    mov     w2, #1
    str     w2, [x1]
    ret
1:  cmp     w0, #13
    b.ne    2f
    // \r: apagar ate ao inicio da linha atual
    adrp    x1, term_sb_len
    add     x1, x1, :lo12:term_sb_len
    ldr     w2, [x1]
    adrp    x3, term_sb
    add     x3, x3, :lo12:term_sb
3:  cbz     w2, 4f
    sub     w2, w2, #1
    ldrb    w4, [x3, x2]
    cmp     w4, #10
    b.ne    3b
    add     w2, w2, #1
4:  str     w2, [x1]
    ret
2:  cmp     w0, #8
    b.ne    21f
    adrp    x1, term_sb_len
    add     x1, x1, :lo12:term_sb_len
    ldr     w2, [x1]
    cbz     w2, 9f
    sub     w2, w2, #1
    str     w2, [x1]
    ret
21: cmp     w0, #9
    b.ne    22f
    mov     w0, #' '
    b       term_out_cb
22: cmp     w0, #32
    b.ge    23f
    cmp     w0, #10
    b.ne    9f
23: adrp    x1, term_sb_len
    add     x1, x1, :lo12:term_sb_len
    ldr     w2, [x1]
    movz    w3, #49151
    cmp     w2, w3
    b.lt    24f
    // cheio: descartar primeira metade
    adrp    x3, term_sb
    add     x3, x3, :lo12:term_sb
    mov     w4, #(TERM_SB_CAP/2)
    mov     w5, #0
25: add     w6, w4, w5
    cmp     w6, w2
    b.ge    26f
    ldrb    w6, [x3, x6]
    strb    w6, [x3, x5]
    add     w5, w5, #1
    b       25b
26: mov     w2, w5
24: adrp    x3, term_sb
    add     x3, x3, :lo12:term_sb
    strb    w0, [x3, x2]
    add     w2, w2, #1
    str     w2, [x1]
    strb    wzr, [x3, x2]
9:  ret
5:  // dentro de escape: CSI ... letra final
    cmp     w2, #1
    b.ne    6f
    cmp     w0, #'['
    b.ne    7f
    mov     w2, #2
    str     w2, [x1]
    ret
6:  cmp     w0, #0x40
    b.lt    9b
    cmp     w0, #0x7E
    b.gt    9b
7:  str     wzr, [x1]
    ret

// poll durante comandos longos: bombear GUI, entregar Ctrl
term_poll_cb:
    stp     x19, x30, [sp, #-16]!
    bl      net_poll
    bl      usb_poll_gui
    adrp    x0, term_pending_key
    add     x0, x0, :lo12:term_pending_key
    ldr     w19, [x0]
    str     wzr, [x0]
    cmp     w19, #3                 // Ctrl+C
    b.eq    1f
    cmp     w19, #26                // Ctrl+Z
    b.eq    1f
    mov     w0, #-1
    b       9f
1:  mov     w0, w19
9:  ldp     x19, x30, [sp], #16
    ret

// comandos legados da serie tambem no Terminal: sem eles
// aqui (a serie mantem-nos via mesmo gancho em boot.S).
term_legacy_cb:
    mov     w0, #0
    ret

term_clear:
    adrp    x0, term_sb_len
    add     x0, x0, :lo12:term_sb_len
    str     wzr, [x0]
    adrp    x0, term_sb
    add     x0, x0, :lo12:term_sb
    strb    wzr, [x0]
    adrp    x0, term_scroll
    add     x0, x0, :lo12:term_scroll
    str     wzr, [x0]
    ret

term_draw:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    bl      term_ensure
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w19, [x0]
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]
    adrp    x0, win_content_w
    add     x0, x0, :lo12:win_content_w
    ldr     w21, [x0]
    adrp    x0, win_content_h
    add     x0, x0, :lo12:win_content_h
    ldr     w22, [x0]
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #12
    movz    w5, #7202
    movk    w5, #20, lsl #16
    bl      fill_squircle_rect
    // colunas/linhas (fonte pequena ~7px, linha 16px)
    sub     w23, w21, #24
    mov     w0, #7
    udiv    w23, w23, w0            // cols
    cmp     w23, #20
    b.ge    1f
    mov     w23, #20
1:  cmp     w23, #160
    b.le    2f
    mov     w23, #160
2:  sub     w24, w22, #20
    mov     w0, #16
    udiv    w24, w24, w0            // linhas visiveis
    // construir linhas visuais em term_vis (offsets)
    bl      term_build_lines        // w23=cols -> term_nlines
    adrp    x0, term_nlines
    add     x0, x0, :lo12:term_nlines
    ldr     w25, [x0]
    // prompt ocupa linhas extra no fim
    adrp    x0, term_prompt_buf
    add     x0, x0, :lo12:term_prompt_buf
    mov     w1, #256
    bl      pish_prompt
    // inicio: ultimas w24 linhas, menos scroll
    adrp    x0, term_scroll
    add     x0, x0, :lo12:term_scroll
    ldr     w26, [x0]
    sub     w0, w25, w24
    add     w0, w0, #2              // prompt+cursor
    cmp     w0, #0
    b.ge    3f
    mov     w0, #0
3:  sub     w0, w0, w26
    cmp     w0, #0
    b.ge    4f
    mov     w0, #0
4:  str     w0, [sp, #72]           // primeira linha
    mov     w26, #0                 // linha ecran
5:  cmp     w26, w24
    b.ge    8f
    ldr     w0, [sp, #72]
    add     w0, w0, w26
    cmp     w0, w25
    b.ge    6f
    // linha do scrollback
    adrp    x1, term_vis
    add     x1, x1, :lo12:term_vis
    ldr     w2, [x1, w0, uxtw #2]
    adrp    x0, term_sb
    add     x0, x0, :lo12:term_sb
    add     x0, x0, w2, uxtw
    bl      term_copy_line          // -> term_line_buf
    add     w0, w19, #12
    mov     w1, #16
    mul     w1, w26, w1
    add     w1, w1, w20
    add     w1, w1, #8
    adrp    x2, term_line_buf
    add     x2, x2, :lo12:term_line_buf
    movz    w3, #58344
    movk    w3, #215, lsl #16
    bl      draw_text_small
    add     w26, w26, #1
    b       5b
6:  // prompt + linha editada (uma linha visual truncada
    // a esquerda se longa, cursor visivel)
    add     w0, w19, #12
    mov     w1, #16
    mul     w1, w26, w1
    add     w1, w1, w20
    add     w1, w1, #8
    str     w1, [sp, #76]
    adrp    x2, term_prompt_buf
    add     x2, x2, :lo12:term_prompt_buf
    movz    w3, #53386
    movk    w3, #127, lsl #16
    bl      draw_text_small
    adrp    x0, term_prompt_buf
    add     x0, x0, :lo12:term_prompt_buf
    bl      br_strlen
    mov     w1, #6
    mul     w0, w0, w1
    add     w0, w0, w19
    add     w0, w0, #12
    str     w0, [sp, #80]           // x da linha
    ldr     w1, [sp, #76]
    adrp    x2, pish_line
    add     x2, x2, :lo12:pish_line
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_small
    // cursor
    adrp    x0, term_blink
    add     x0, x0, :lo12:term_blink
    ldr     w0, [x0]
    cbz     w0, 8f
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    ldr     w0, [x0]
    mov     w1, #6
    mul     w0, w0, w1
    ldr     w1, [sp, #80]
    add     w0, w0, w1
    ldr     w1, [sp, #76]
    mov     w2, #7
    mov     w3, #14
    movz    w4, #53386
    movk    w4, #127, lsl #16
    bl      fill_rect
8:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// term_build_lines: w23=cols; offsets em term_vis
term_build_lines:
    adrp    x0, term_sb
    add     x0, x0, :lo12:term_sb
    adrp    x1, term_sb_len
    add     x1, x1, :lo12:term_sb_len
    ldr     w1, [x1]
    adrp    x2, term_vis
    add     x2, x2, :lo12:term_vis
    mov     w3, #0                  // pos
    mov     w4, #0                  // n linhas
    mov     w5, #0                  // col
    str     wzr, [x2]
    mov     w4, #1
1:  cmp     w3, w1
    b.ge    9f
    ldrb    w6, [x0, x3]
    add     w3, w3, #1
    cmp     w6, #10
    b.ne    2f
    cmp     w4, #4095
    b.ge    9f
    str     w3, [x2, w4, uxtw #2]
    add     w4, w4, #1
    mov     w5, #0
    b       1b
2:  add     w5, w5, #1
    cmp     w5, w23
    b.lt    1b
    cmp     w4, #4095
    b.ge    9f
    str     w3, [x2, w4, uxtw #2]
    add     w4, w4, #1
    mov     w5, #0
    b       1b
9:  adrp    x0, term_nlines
    add     x0, x0, :lo12:term_nlines
    str     w4, [x0]
    ret

// term_copy_line: x0=ptr -> term_line_buf ate \n ou 200
term_copy_line:
    adrp    x1, term_line_buf
    add     x1, x1, :lo12:term_line_buf
    mov     w2, #0
1:  cmp     w2, #200
    b.ge    2f
    ldrb    w3, [x0, x2]
    cbz     w3, 2f
    cmp     w3, #10
    b.eq    2f
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  strb    wzr, [x1, x2]
    ret

term_click:
    mov     w0, #0
    ret

term_wheel:                     // w0=delta positivo=cima
    adrp    x1, term_scroll
    add     x1, x1, :lo12:term_scroll
    ldr     w2, [x1]
    mov     w3, #3
    mul     w0, w0, w3
    add     w2, w2, w0
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  str     w2, [x1]
    ret

term_tick:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
    adrp    x0, term_tick_n
    add     x0, x0, :lo12:term_tick_n
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w2, #10
    udiv    w3, w1, w2
    and     w3, w3, #1
    adrp    x0, term_blink
    add     x0, x0, :lo12:term_blink
    ldr     w4, [x0]
    cmp     w3, w4
    b.eq    1f
    str     w3, [x0]
    mov     w19, #1
1:  bl      term_ensure
    bl      pish_jobs_poll
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      term_clear
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    str     wzr, [x0]
    mov     w19, #1
2:  mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

term_key:                       // w0=tecla -> consumida
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, term_busy
    add     x0, x0, :lo12:term_busy
    ldr     w0, [x0]
    cbz     w0, 01f
    cmp     w19, #3
    b.eq    02f
    cmp     w19, #26
    b.ne    8f
02: adrp    x0, term_pending_key
    add     x0, x0, :lo12:term_pending_key
    str     w19, [x0]
    b       8f
01:    bl      term_ensure
    // PgUp/PgDn: scrollback local
    cmp     w19, #263
    b.ne    1f
    adrp    x0, term_scroll
    add     x0, x0, :lo12:term_scroll
    ldr     w1, [x0]
    add     w1, w1, #20
    str     w1, [x0]
    b       8f
1:  cmp     w19, #264
    b.ne    1f
    adrp    x0, term_scroll
    add     x0, x0, :lo12:term_scroll
    ldr     w1, [x0]
    sub     w1, w1, #20
    cmp     w1, #0
    b.ge    11f
    mov     w1, #0
11: str     w1, [x0]
    b       8f
1:  // Unicode 128..255: UTF-8 byte a byte p/ a pish
    cmp     w19, #128
    b.lt    4f
    cmp     w19, #256
    b.ge    4f
    lsr     w0, w19, #6
    orr     w0, w0, #0xC0
    bl      pish_feed_key
    and     w0, w19, #0x3F
    orr     w0, w0, #0x80
    bl      pish_feed_key
    b       8f
4:  mov     w0, w19
    bl      pish_feed_key
    mov     w20, w0                 // flags
    tst     w20, #4
    b.eq    5f
    bl      term_clear
5:  tst     w20, #16
    b.eq    6f
    adrp    x0, pish_complete_list
    add     x0, x0, :lo12:pish_complete_list
    bl      term_puts
    mov     w0, #10
    bl      term_out_cb
6:  tst     w20, #2
    b.eq    7f
    // ecoar prompt+linha e executar
    adrp    x0, term_prompt_buf
    add     x0, x0, :lo12:term_prompt_buf
    mov     w1, #256
    bl      pish_prompt
    adrp    x0, term_prompt_buf
    add     x0, x0, :lo12:term_prompt_buf
    bl      term_puts
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    bl      term_puts
    mov     w0, #10
    bl      term_out_cb
    adrp    x0, term_scroll
    add     x0, x0, :lo12:term_scroll
    str     wzr, [x0]
        adrp    x0, term_busy
        add     x0, x0, :lo12:term_busy
    mov     w1, #1
    str     w1, [x0]
adrp    x0, pish_line
add     x0, x0, :lo12:pish_line
    bl      pish_exec_line
    // limpar a linha executada (contrato pish_feed_key:
    // flag 2 entrega pish_line ao chamador, que a limpa)
    adrp    x0, pish_line
    add     x0, x0, :lo12:pish_line
    strb    wzr, [x0]
    adrp    x0, pish_line_len
    add     x0, x0, :lo12:pish_line_len
    str     wzr, [x0]
    adrp    x0, pish_cursor
    add     x0, x0, :lo12:pish_cursor
    str     wzr, [x0]
    adrp    x0, term_busy
    add     x0, x0, :lo12:term_busy
    str     wzr, [x0]
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    ldr     w0, [x0]
    cbz     w0, 61f
    bl      term_clear
    adrp    x0, pish_clear_req
    add     x0, x0, :lo12:pish_clear_req
    str     wzr, [x0]
61: adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    ldr     w0, [x0]
    cbz     w0, 7f
    // exit: fechar janela, sessao reinicia ao reabrir
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    str     wzr, [x0]
    bl      pish_reset
    mov     w0, #0
    bl      app_close
    b       8f
7:  tst     w20, #8
    b.eq    8f
    adrp    x0, pish_want_exit
    add     x0, x0, :lo12:pish_want_exit
    str     wzr, [x0]
    bl      pish_reset
    mov     w0, #0
    bl      app_close
8:  mov     w0, #1
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

    .align 3
term_sb:        .skip TERM_SB_CAP
term_vis:       .skip 4096*4
term_prompt_buf: .skip 256
term_line_buf:  .skip 256
term_sb_len:    .word 0
term_nlines:    .word 0
term_scroll:    .word 0
term_started:   .word 0
term_esc:       .word 0
term_blink:     .word 0
term_tick_n:    .word 0
term_pending_key: .word 0
term_busy:      .word 0
term_welcome:   .asciz "pish - a shell do PiOS-ASM. Escreva 'help' para ajuda.\n"
    .align 2

// ---------- consola serie: pish + comandos legados ----------
pish_serial_main:
    stp     x19, x30, [sp, #-16]!
    bl      pish_init
    mov     x0, #0
    bl      pish_set_output
    mov     x0, #0
    bl      pish_set_poll_hook
    adrp    x0, serial_legacy_cb
    add     x0, x0, :lo12:serial_legacy_cb
    bl      pish_set_legacy_hook
1:  bl      pish_repl
    b       1b

// serial_legacy_cb: x0=linha -> 0 nao tratou, 1 tratou
serial_legacy_cb:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    // primeira palavra em term_word
    adrp    x20, term_word
    add     x20, x20, :lo12:term_word
    mov     w1, #0
1:  ldrb    w2, [x19, x1]
    cbz     w2, 2f
    cmp     w2, #' '
    b.eq    2f
    cmp     w1, #30
    b.ge    2f
    strb    w2, [x20, x1]
    add     w1, w1, #1
    b       1b
2:  strb    wzr, [x20, x1]
    adrp    x21, term_legacy_list
    add     x21, x21, :lo12:term_legacy_list
3:  ldr     x22, [x21], #8
    cbz     x22, 8f
    mov     x0, x20
    mov     x1, x22
    bl      br_streq
    cbz     w0, 3b
    // copiar linha p/ line_buffer (legado, max 126)
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    mov     w1, #0
4:  cmp     w1, #126
    b.ge    5f
    ldrb    w2, [x19, x1]
    cbz     w2, 5f
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       4b
5:  strb    wzr, [x0, x1]
    bl      exec_command
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

    .align 3
term_legacy_list:
    .quad term_l_gui, term_l_info, term_l_placa
    .quad term_l_nucleo, term_l_heap, term_l_tarefas
    .quad term_l_ntp, term_l_eco, term_l_bt, term_l_net
    .quad term_l_wifi, term_l_tcp, term_l_beep, term_l_som
    .quad term_l_usbgadget, term_l_log, term_l_sdinfo
    .quad term_l_mbr, term_l_usb, term_l_sdtest
    .quad term_l_reboot, term_l_halt, term_l_uptime, 0
term_word: .skip 32
term_l_gui: .asciz "gui"
term_l_info: .asciz "info"
term_l_placa: .asciz "placa"
term_l_nucleo: .asciz "nucleo"
term_l_heap: .asciz "heap"
term_l_tarefas: .asciz "tarefas"
term_l_ntp: .asciz "ntp"
term_l_eco: .asciz "eco"
term_l_bt: .asciz "bt"
term_l_net: .asciz "net"
term_l_wifi: .asciz "wifi"
term_l_tcp: .asciz "tcp"
term_l_beep: .asciz "beep"
term_l_som: .asciz "som"
term_l_usbgadget: .asciz "usbgadget"
term_l_log: .asciz "log"
term_l_sdinfo: .asciz "sdinfo"
term_l_mbr: .asciz "mbr"
term_l_usb: .asciz "usb"
term_l_sdtest: .asciz "sdtest"
term_l_reboot: .asciz "reboot"
term_l_halt: .asciz "halt"
term_l_uptime: .asciz "uptime"
    .align 2
