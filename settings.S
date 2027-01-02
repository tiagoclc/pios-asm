.section .text,"ax",@progbits
.globl wifi_list_first, wifi_scan_n
// ============================================================
// Configuracoes (app 20) - v0.6.2, estilo Definicoes do
// Sistema: barra lateral com secoes+icones, detalhe a direita,
// interruptores/slider/botoes desenhados por codigo no tema.
// So controlos reais: rede LAN/DHCP, Wi-Fi honesto (sem
// driver), Bluetooth HCI, som, aspeto (tema/magnificacao/
// etiquetas), data/hora base, armazenamento e Sobre.
// Persistencia: settings.cfg no PiOSFS (chave=valor), lido no
// arranque (settings_load); sem SD ficam os padroes.
// ============================================================

.equ SET_SEC_NET, 0
.equ SET_SEC_WIFI, 1
.equ SET_SEC_BT, 2
.equ SET_SEC_SOUND, 3
.equ SET_SEC_LOOK, 4
.equ SET_SEC_TIME, 5
.equ SET_SEC_STORE, 6
.equ SET_SEC_APPS, 7
.equ SET_SEC_FONTS, 8
.equ SET_SEC_ABOUT, 9
.equ SET_SEC_LANG, 10
.equ SET_SEC_USERS, 11
.equ SET_SEC_SSH, 12
.equ SET_SEC_BROWSER, 13

// ---------- zonas de clique (registadas ao desenhar) ----------
// set_hit: w0=x w1=y w2=w w3=h w4=acao (coords absolutas)
set_hit:
    adrp    x5, set_hit_n
    add     x5, x5, :lo12:set_hit_n
    ldr     w6, [x5]
    cmp     w6, #44
    b.ge    9f
    adrp    x7, set_hits
    add     x7, x7, :lo12:set_hits
    mov     w8, #20
    mul     w8, w6, w8
    add     x7, x7, w8, uxtw
    str     w0, [x7]
    str     w1, [x7, #4]
    str     w2, [x7, #8]
    str     w3, [x7, #12]
    str     w4, [x7, #16]
    add     w6, w6, #1
    str     w6, [x5]
9:  ret

// set_hover: w0=x w1=y w2=w w3=h -> w0=1 se cursor dentro
set_hover:
    adrp    x4, mouse_x
    add     x4, x4, :lo12:mouse_x
    ldr     w4, [x4]
    cmp     w4, w0
    b.lt    9f
    add     w5, w0, w2
    cmp     w4, w5
    b.ge    9f
    adrp    x4, mouse_y
    add     x4, x4, :lo12:mouse_y
    ldr     w4, [x4]
    cmp     w4, w1
    b.lt    9f
    add     w5, w1, w3
    cmp     w4, w5
    b.ge    9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// ---------- controlos ----------
// set_switch: w0=x w1=y w2=ligado w3=acao (52x30)
// Toggle em pilula SSAA (draw_switch_pill em gui.S) com
// transicao suave de ~180ms: a posicao do botao e a cor do
// trilho interpolam entre desligado/ligado. O estado da
// animacao fica por acao; wm_periodic_tick (apps.S)
// redesenha enquanto switch_anim_active=1.
set_switch:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w2, #52
    mov     w3, #30
    mov     w4, w22
    bl      set_hit
    mov     w0, w19
    mov     w1, w20
    mov     w2, #52
    mov     w3, #30
    bl      btn_register
    mov     w0, w19
    mov     w1, w20
    mov     w2, #52
    mov     w3, #30
    bl      set_hover
    str     w0, [sp, #56]           // hover
    // fracao animada 0..256
    lsl     w23, w21, #8            // alvo
    cmp     w22, #48
    b.ge    8f
    cmp     w22, #0
    b.lt    8f
    adrp    x24, set_sw_anim
    add     x24, x24, :lo12:set_sw_anim
    mov     w0, #24
    mul     w0, w22, w0
    add     x24, x24, w0, uxtw      // entrada da acao
    ldr     x0, [x24, #16]          // start
    cbnz    x0, 1f
    // primeira vez: sem animacao, direto ao estado
    str     w23, [x24]
    str     w23, [x24, #4]
    str     w23, [x24, #8]
    mov     x0, #1
    str     x0, [x24, #16]
    b       7f
1:  ldr     w0, [x24, #4]           // alvo guardado
    cmp     w0, w23
    b.eq    2f
    // mudou: comecar transicao da fracao atual
    ldr     w0, [x24]
    str     w0, [x24, #8]           // from
    str     w23, [x24, #4]
    mrs     x0, cntpct_el0
    str     x0, [x24, #16]
2:  ldr     w0, [x24]               // frac atual
    cmp     w0, w23
    b.eq    7f
    mrs     x0, cntpct_el0
    ldr     x1, [x24, #16]
    sub     x0, x0, x1              // decorrido
    mrs     x1, cntfrq_el0
    mov     x2, #180
    mul     x1, x1, x2
    mov     x2, #1000
    udiv    x1, x1, x2              // duracao (ticks)
    cmp     x0, x1
    b.ge    6f
    // progresso 0..256 com ease-out quadratico
    lsl     x0, x0, #8
    udiv    x0, x0, x1              // p
    mov     x1, #256
    sub     x2, x1, x0
    mul     x2, x2, x2
    lsr     x2, x2, #8
    sub     x0, x1, x2              // eased
    ldr     w1, [x24, #8]           // from
    sub     w2, w23, w1
    mul     w2, w2, w0
    asr     w2, w2, #8
    add     w0, w1, w2
    str     w0, [x24]
    adrp    x1, switch_anim_active
    add     x1, x1, :lo12:switch_anim_active
    mov     w2, #1
    str     w2, [x1]
    b       9f
6:  str     w23, [x24]
7:  ldr     w0, [x24]
9:  mov     w2, w0
    b       10f
8:  mov     w2, w23
10: mov     w0, w19
    mov     w1, w20
    ldr     w3, [sp, #56]
    bl      draw_switch_pill
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// set_btn: w0=x w1=y w2=w x3=rotulo w4=acao w5=primario
// Botao do sistema unico (gui.S), altura 36, hover auto;
// regista a acao em set_hit como antes.
set_btn:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     w23, w4
    mov     w24, w5
    mov     w3, #36
    mov     w4, w23
    bl      set_hit
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #36
    mov     x4, x22
    mov     w5, #BTN_SECONDARY
    cbz     w24, 1f
    mov     w5, #BTN_PRIMARY
1:  mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_btn_icon: w0=x w1=y w2=w w3=icone w4=acao
set_btn_icon:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     w3, [sp, #32]
    str     x30, [sp, #40]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w3, #36
    bl      set_hit
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #36
    mov     x4, #0
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    ldr     w7, [sp, #32]
    bl      draw_button2
    ldr     x30, [sp, #40]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_card: w0=x w1=y w2=w w3=h (cartao branco moderno)
set_card:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w4, #14
    bl      soft_shadow_rounded
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #61154
    movk    w6, #242, lsl #16
    bl      gradient_squircle_rect
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_sep: w0=x w1=y w2=w (separador fino)
set_sep:
    mov     w3, #1
    movz    w4, #56520
    movk    w4, #227, lsl #16
    b       fill_rect

// set_row_val: w0=x w1=y w2=w x3=rotulo x4=valor
set_row_val:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x4
    add     w0, w19, #18
    add     w1, w20, #10
    mov     x2, x3
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    mov     x0, x22
    bl      text_width
    add     w1, w19, w21
    sub     w1, w1, #18
    sub     w0, w1, w0
    add     w1, w20, #10
    mov     x2, x22
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_row_switch: w0=x w1=y w2=w x3=rotulo w4=ligado w5=acao
set_row_switch:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     w23, w4
    mov     w24, w5
    add     w0, w19, #18
    add     w1, w20, #13
    mov     x2, x22
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, w21
    sub     w0, w0, #70
    add     w1, w20, #7
    mov     w2, w23
    mov     w3, w24
    bl      set_switch
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- formatacao ----------
set_fmt_ip:     // x0=ptr4 x1=buf
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0
1:  cmp     w21, #4
    b.ge    9f
    cbz     w21, 2f
    mov     w0, #'.'
    strb    w0, [x20], #1
2:  ldrb    w0, [x19, x21]
    mov     x1, x20
    bl      fmt_dec
    add     x20, x20, x0
    add     w21, w21, #1
    b       1b
9:  strb    wzr, [x20]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

set_fmt_mac:    // x0=ptr6 x1=buf
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0
1:  cmp     w21, #6
    b.ge    9f
    cbz     w21, 2f
    mov     w0, #':'
    strb    w0, [x20], #1
2:  ldrb    w0, [x19, x21]
    lsr     w1, w0, #4
    and     w1, w1, #15
    cmp     w1, #10
    b.lt    3f
    add     w1, w1, #('A'-10)
    b       4f
3:  add     w1, w1, #'0'
4:  strb    w1, [x20], #1
    and     w1, w0, #15
    cmp     w1, #10
    b.lt    5f
    add     w1, w1, #('A'-10)
    b       6f
5:  add     w1, w1, #'0'
6:  strb    w1, [x20], #1
    add     w21, w21, #1
    b       1b
9:  strb    wzr, [x20]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

set_fmt_hex:    // w0=valor x1=buf -> "0x...."
    mov     w2, #'0'
    strb    w2, [x1], #1
    mov     w2, #'x'
    strb    w2, [x1], #1
    mov     w2, #28
1:  lsr     w3, w0, w2
    and     w3, w3, #15
    cmp     w3, #10
    b.lt    2f
    add     w3, w3, #('A'-10)
    b       3f
2:  add     w3, w3, #'0'
3:  strb    w3, [x1], #1
    subs    w2, w2, #4
    b.ge    1b
    strb    wzr, [x1]
    ret

// ---------- desenho ----------
// settings_open_section: w0=secao; abre Configuracoes nela
settings_open_section:
    stp     x29, x30, [sp, #-16]!
    adrp    x1, set_section
    add     x1, x1, :lo12:set_section
    str     w0, [x1]
    mov     w0, #17
    bl      app_raise
    bl      settings_on_open
    ldp     x29, x30, [sp], #16
    ret

settings_on_open:
    stp     x29, x30, [sp, #-16]!
    bl      files_refresh
    ldp     x29, x30, [sp], #16
    ret

// set_sec_icon: w0=seccao w1=x w2=y (28x28)
// Icone squircle (raio 22,4% = 6px) com SSAA 4x + cache
// por seccao (ssaa_draw em gui.S).
set_sec_icon:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w21, w0                 // seccao
    mov     w19, w1
    mov     w20, w2
    sub     sp, sp, #64
    str     w19, [sp]
    str     w20, [sp, #4]
    mov     w0, #28
    str     w0, [sp, #8]
    str     w0, [sp, #12]
    adrp    x0, set_sec_icon_cb
    add     x0, x0, :lo12:set_sec_icon_cb
    str     x0, [sp, #16]
    str     w21, [sp, #24]
    str     wzr, [sp, #28]
    str     wzr, [sp, #32]
    str     wzr, [sp, #36]
    mov     w0, #3
    str     w0, [sp, #40]
    mov     x0, sp
    bl      ssaa_draw
    add     sp, sp, #64
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// Macros de escala: coordenadas logicas 28x28 x SS (w22),
// origem w19/w20.
.macro SMS reg, val
    mov     \reg, #\val
    mul     \reg, \reg, w22
.endm
.macro SMX reg, val
    SMS     \reg, \val
    add     \reg, w19, \reg
.endm
.macro SMY reg, val
    SMS     \reg, \val
    add     \reg, w20, \reg
.endm
.macro SMRECT dx, dy, w, h, cor
    SMX     w0, \dx
    SMY     w1, \dy
    SMS     w2, \w
    SMS     w3, \h
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_rect
.endm
.macro SMRRECT dx, dy, w, h, r, cor
    SMX     w0, \dx
    SMY     w1, \dy
    SMS     w2, \w
    SMS     w3, \h
    SMS     w4, \r
    movz    w5, #(\cor & 0xFFFF)
    movk    w5, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_squircle_rect
.endm
.macro SMCIRC cx, cy, r, cor
    SMX     w0, \cx
    SMY     w1, \cy
    SMS     w2, \r
    movz    w3, #(\cor & 0xFFFF)
    movk    w3, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_circle
.endm
.macro SMLINE x0, y0, x1, y1, cor
    SMX     w0, \x0
    SMY     w1, \y0
    SMX     w2, \x1
    SMY     w3, \y1
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      draw_line
.endm
.macro SMTRIUP cx, top, halfw, h, cor
    SMX     w0, \cx
    SMY     w1, \top
    SMS     w2, \halfw
    SMS     w3, \h
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_tri_up
.endm
.macro SMTRIDOWN cx, top, halfw, h, cor
    SMX     w0, \cx
    SMY     w1, \top
    SMS     w2, \halfw
    SMS     w3, \h
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_tri_down
.endm

// set_sec_icon_cb: w0=seccao w1=escala*256 w2=origem
set_sec_icon_cb:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w2
    mov     w20, w2
    mov     w21, w0
    lsr     w22, w1, #8
    lsl     w0, w22, #1
    adrp    x1, line_thickness
    add     x1, x1, :lo12:line_thickness
    str     w0, [x1]
    adrp    x0, set_sec_colors
    add     x0, x0, :lo12:set_sec_colors
    ldr     w4, [x0, w21, uxtw #2]
    add     x0, x0, #56          // fundo: 14 cores apos topo
    ldr     w5, [x0, w21, uxtw #2]
    mov     w0, w19
    mov     w1, w20
    SMS     w2, 28
    mov     w3, #0                  // raio 22,4% automatico
    bl      icon_tile
    cmp     w21, #1
    b.eq    si_wifi
    cmp     w21, #2
    b.eq    si_bt
    cmp     w21, #3
    b.eq    si_sound
    cmp     w21, #4
    b.eq    si_look
    cmp     w21, #5
    b.eq    si_time
    cmp     w21, #6
    b.eq    si_store
    cmp     w21, #7
    b.eq    si_apps
    cmp     w21, #8
    b.eq    si_fonts
    cmp     w21, #9
    b.eq    si_about
    cmp     w21, #11
    b.eq    si_users
    cmp     w21, #12
    b.eq    si_ssh
    cmp     w21, #13
    b.eq    si_browser
    // rede: globo
    SMCIRC 14, 14, 9, GUI_WHITE
    SMCIRC 14, 14, 7, 0x0017708A
    SMRECT 6, 13, 16, 2, GUI_WHITE
    SMRECT 13, 6, 2, 16, GUI_WHITE
    b       si_done
si_wifi:
    SMCIRC 14, 20, 3, GUI_WHITE
    SMLINE 7, 12, 21, 12, GUI_WHITE
    SMLINE 5, 7, 23, 7, GUI_WHITE
    b       si_done
si_bt:
    SMLINE 14, 5, 14, 23, GUI_WHITE
    SMLINE 14, 5, 20, 10, GUI_WHITE
    SMLINE 20, 10, 9, 18, GUI_WHITE
    SMLINE 9, 10, 20, 18, GUI_WHITE
    SMLINE 20, 18, 14, 23, GUI_WHITE
    b       si_done
si_sound:
    SMRECT 6, 11, 5, 6, GUI_WHITE
    SMX     w0, 14
    SMY     w1, 14
    SMS     w2, 5
    SMS     w3, 10
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_right
    SMLINE 20, 10, 23, 14, GUI_WHITE
    SMLINE 23, 14, 20, 18, GUI_WHITE
    b       si_done
si_look:
    SMCIRC 14, 14, 6, COL_AMBER_L
    SMRECT 13, 3, 2, 5, GUI_WHITE
    SMRECT 13, 20, 2, 5, GUI_WHITE
    SMRECT 3, 13, 5, 2, GUI_WHITE
    SMRECT 20, 13, 5, 2, GUI_WHITE
    b       si_done
si_time:
    SMCIRC 14, 14, 9, GUI_WHITE
    SMLINE 14, 14, 10, 17, COL_INK
    SMLINE 14, 14, 14, 8, COL_INK
    b       si_done
si_store:
    SMRRECT 5, 8, 18, 5, 2, GUI_WHITE
    SMRRECT 5, 15, 18, 5, 2, COL_AMBER_L
    b       si_done
si_apps:
    SMRRECT 5, 5, 8, 8, 2, GUI_WHITE
    SMRRECT 15, 5, 8, 8, 2, COL_AMBER_L
    SMRRECT 5, 15, 8, 8, 2, COL_AMBER_L
    SMRRECT 15, 15, 8, 8, 2, GUI_WHITE
    b       si_done
si_fonts:
    SMLINE 7, 23, 14, 5, GUI_WHITE
    SMLINE 21, 23, 14, 5, GUI_WHITE
    SMRECT 10, 16, 8, 2, COL_AMBER_L
    b       si_done
si_about:
    SMCIRC 14, 9, 3, GUI_WHITE
    SMRRECT 12, 14, 4, 8, 2, GUI_WHITE
    b       si_done
si_users:
    SMCIRC 14, 10, 5, GUI_WHITE
    SMRRECT 6, 17, 16, 7, 3, GUI_WHITE
    b       si_done
si_browser:     // globo com agulha (Navegador)
    SMCIRC 14, 14, 10, GUI_WHITE
    SMCIRC 14, 14, 8, 0x00BFE3F2
    SMRECT 6, 13, 16, 2, 0x000E5A7A
    SMRECT 13, 6, 2, 16, 0x000E5A7A
    SMCIRC 14, 14, 2, COL_AMBER
    b       si_done
si_ssh:
    SMLINE 7, 8, 13, 14, GUI_WHITE
    SMLINE 13, 14, 7, 20, GUI_WHITE
    SMRECT 15, 19, 7, 2, GUI_WHITE
si_done:
    adrp    x0, line_thickness
    add     x0, x0, :lo12:line_thickness
    str     wzr, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


settings_draw:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #80]
    adrp    x0, set_hit_n
    add     x0, x0, :lo12:set_hit_n
    str     wzr, [x0]
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w19, [x0]               // cx
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]               // cy
    adrp    x0, win_content_w
    add     x0, x0, :lo12:win_content_w
    ldr     w21, [x0]               // cw
    adrp    x0, win_content_h
    add     x0, x0, :lo12:win_content_h
    ldr     w22, [x0]               // ch
    // barra lateral
    mov     w0, w19
    mov     w1, w20
    mov     w2, #214
    mov     w3, w22
    mov     w4, #16
    movz    w5, #31372
    movk    w5, #30, lsl #16
    movz    w6, #11834
    movk    w6, #10, lsl #16
    bl      gradient_squircle_rect
    add     w0, w19, #18
    add     w1, w20, #14
    adrp    x2, str_set_title
    add     x2, x2, :lo12:str_set_title
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_title
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w23, [x0]               // seccao atual
    // status e da seccao onde nasceu: ao mudar de seccao
    // limpa (ex. aviso Wi-Fi nao aparece nas outras)
    adrp    x0, set_status_section
    add     x0, x0, :lo12:set_status_section
    ldr     w0, [x0]
    cmp     w0, w23
    b.eq    1f
    adrp    x0, set_status_section
    add     x0, x0, :lo12:set_status_section
    str     w23, [x0]
    adrp    x0, set_status
    add     x0, x0, :lo12:set_status
    str     xzr, [x0]
1:
    mov     w24, #0                 // i
set_side_loop:
    cmp     w24, #14
    b.ge    set_detail
    mov     w0, #31
    mul     w25, w24, w0
    add     w25, w25, w20
    add     w25, w25, #52           // y do item
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #29
    add     w4, w24, #40
    bl      set_hit
    cmp     w24, w23
    b.ne    1f
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #29
    mov     w4, #12
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
    b       2f
1:  add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #29
    bl      set_hover
    cbz     w0, 2f
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #29
    mov     w4, #12
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #36
    bl      blend_squircle_rect
2:  mov     w0, w24
    add     w1, w19, #20
    add     w2, w25, #2
    bl      set_sec_icon
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    ldr     w0, [x0]
    adrp    x1, set_sec_names
    add     x1, x1, :lo12:set_sec_names
    cbz     w0, 5f
    adrp    x1, set_sec_names_en
    add     x1, x1, :lo12:set_sec_names_en
5:  ldr     x2, [x1, w24, uxtw #3]
    add     w0, w19, #58
    add     w1, w25, #7
    cmp     w24, w23
    b.eq    3f
    movz    w3, #65535
    movk    w3, #255, lsl #16
    b       4f
3:  movz    w3, #9224
    movk    w3, #58, lsl #16
4:  bl      draw_text_t
    add     w24, w24, #1
    b       set_side_loop
set_detail:
    add     w24, w19, #230          // dx
    sub     w25, w21, #246          // dw (margem dir. 16)
    str     w24, [sp, #64]
    str     w25, [sp, #68]
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    ldr     w0, [x0]
    adrp    x1, set_sec_names
    add     x1, x1, :lo12:set_sec_names
    cbz     w0, 5f
    adrp    x1, set_sec_names_en
    add     x1, x1, :lo12:set_sec_names_en
5:  ldr     x2, [x1, w23, uxtw #3]
    mov     w0, w24
    add     w1, w20, #10
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_title
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    ldr     w0, [x0]
    adrp    x1, set_sec_subs
    add     x1, x1, :lo12:set_sec_subs
    cbz     w0, 5f
    adrp    x1, set_sec_subs_en
    add     x1, x1, :lo12:set_sec_subs_en
5:  ldr     x2, [x1, w23, uxtw #3]
    str     x2, [sp, #72]
    mov     x0, x2
    bl      text_width
    str     w0, [sp, #88]
    mov     w0, w24
    add     w1, w20, #42
    ldr     x2, [sp, #72]
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    // status: alinhado a direita na linha do subtitulo
    // (nao sobrepoe as notas do rodape de cada secao)
    adrp    x0, set_status
    add     x0, x0, :lo12:set_status
    ldr     x2, [x0]
    cbz     x2, 1f
    str     x2, [sp, #72]
    mov     x0, x2
    bl      text_width
    add     w1, w24, w25
    sub     w0, w1, w0
    add     w1, w20, #42
    ldr     w2, [sp, #88]
    add     w2, w24, w2
    add     w2, w2, #16
    cmp     w0, w2
    b.ge    2f
    mov     w0, w24                // nao cabe: linha abaixo
    add     w1, w20, #60
2:  ldr     x2, [sp, #72]
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      draw_text_t
1:  cmp     w23, #SET_SEC_NET
    b.eq    set_draw_net
    cmp     w23, #SET_SEC_WIFI
    b.eq    set_draw_wifi
    cmp     w23, #SET_SEC_BT
    b.eq    set_draw_bt
    cmp     w23, #SET_SEC_SOUND
    b.eq    set_draw_sound
    cmp     w23, #SET_SEC_LOOK
    b.eq    set_draw_look
    cmp     w23, #SET_SEC_TIME
    b.eq    set_draw_time
    cmp     w23, #SET_SEC_STORE
    b.eq    set_draw_store
    cmp     w23, #SET_SEC_APPS
    b.eq    set_draw_apps
    cmp     w23, #SET_SEC_FONTS
    b.eq    set_draw_fonts
    cmp     w23, #SET_SEC_LANG
    b.eq    set_draw_lang
    cmp     w23, #SET_SEC_USERS
    b.eq    set_draw_users
    cmp     w23, #SET_SEC_SSH
    b.eq    set_draw_ssh
    cmp     w23, #SET_SEC_BROWSER
    b.eq    set_draw_browser
    b       set_draw_about
set_draw_done:
    ldr     x30, [sp, #80]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- rede manual (LAN/Wi-Fi) ----------
// Campos editaveis centrados em capsula, com respiro.
// DHCP ligado: campos mostram os valores guardados mas
// nao editam (cinzentos). Aplicar valida tudo, guarda em
// settings.cfg e chama o gancho net_apply_manual (fraco:
// pilha de rede, outra frente) se existir.
.weak net_apply_manual, bt_pair, bt_unpair
.weak font_count, font_name, font_is_installed
.weak font_ui_get, font_ui_set, font_ui_name
.weak font_ui_set_by_name, font_draw_preview
.weak font_draw_selector, font_remove_installed
.weak font_scan_installed, font_install_file
.weak font_install_info, font_error_str, font_draw
.weak font_ui_set_size

// ---------- integracao v0.8: rede manual + bonds BT ----------
// net_apply_manual: w0=iface (0 LAN, 1 Wi-Fi) w1=dhcp
// x2=ptr p/ 5x IPv4 (ip/mascara/gateway/dns1/dns2, ordem de
// rede). Monta struct net_config e chama net_config_apply
// (net.S) se esse meio estiver ativo/ligado; senao 2 (so
// guardado, aplica ao ligar). Um meio de cada vez: aplicar
// LAN com Wi-Fi ativo e Ethernet presente troca de meio.
net_apply_manual:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    cbz     w0, 1f
    // Wi-Fi: so aplica se associado (meio ativo)
    adrp    x3, wifi_connected
    add     x3, x3, :lo12:wifi_connected
    ldr     w3, [x3]
    cbz     w3, 9f
    b       2f
1:  // LAN: se Wi-Fi ativo e ha Ethernet, Wi-Fi desliga
    adrp    x3, net_iface_active
    add     x3, x3, :lo12:net_iface_active
    ldr     w3, [x3]
    cmp     w3, #2
    b.ne    2f
    adrp    x3, net_dev_addr
    add     x3, x3, :lo12:net_dev_addr
    ldr     w3, [x3]
    cbz     w3, 9f                  // sem Ethernet: so guardado
    str     w1, [sp, #24]
    str     x2, [sp, #28]
    bl      wifi_switch_to_ethernet
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    adrp    x1, net_eth_mac
    add     x1, x1, :lo12:net_eth_mac
    ldr     w2, [x1]
    str     w2, [x0]
    ldrh    w2, [x1, #4]
    strh    w2, [x0, #4]
    ldr     w1, [sp, #24]
    ldr     x2, [sp, #28]
2:
    adrp    x19, set_net_struct
    add     x19, x19, :lo12:set_net_struct
    str     w1, [x19]
    mov     w20, #0
1:  cmp     w20, #20
    b.ge    2f
    ldrb    w0, [x2, x20]
    add     x1, x19, #4
    strb    w0, [x1, x20]
    add     w20, w20, #1
    b       1b
2:  mov     x0, x19
    bl      net_config_apply
    b       8f
9:  mov     w0, #2
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// set_bt_sync_paired: cfg_bt_paired (apresentacao) a partir
// da tabela de bonds do net.S (addr LE, entradas de 80B).
set_bt_sync_paired:
    adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w0, [x0]
    cmp     w0, #4
    b.le    1f
    mov     w0, #4
1:  adrp    x1, cfg_bt_paired_n
    add     x1, x1, :lo12:cfg_bt_paired_n
    str     w0, [x1]
    mov     w1, #0                  // i
2:  adrp    x0, cfg_bt_paired_n
    add     x0, x0, :lo12:cfg_bt_paired_n
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    9f
    mov     w2, #80
    mul     w2, w1, w2
    adrp    x3, bt_bond_table
    add     x3, x3, :lo12:bt_bond_table
    add     x3, x3, w2, uxtw        // entrada LE
    mov     w2, #6
    mul     w2, w1, w2
    adrp    x4, cfg_bt_paired
    add     x4, x4, :lo12:cfg_bt_paired
    add     x4, x4, w2, uxtw        // destino apresentacao
    mov     w2, #0
3:  cmp     w2, #6
    b.ge    4f
    mov     w5, #5
    sub     w5, w5, w2
    ldrb    w5, [x3, x5]
    strb    w5, [x4, x2]
    add     w2, w2, #1
    b       3b
4:  add     w1, w1, #1
    b       2b
9:  ret

// bt_bonds_changed: chamado pelo net.S apos parear/desparear;
// persiste o export em bluetooth.bonds nas Configuracoes
// (chaves de ligacao: arquivo do sistema, nao partilhar).
bt_bonds_changed:
    stp     x19, x30, [sp, #-16]!
    bl      set_bt_sync_paired
    adrp    x0, set_bt_bonds_buf
    add     x0, x0, :lo12:set_bt_bonds_buf
    mov     w1, #1024
    bl      bt_bonds_export
    cbz     w0, 9f
    mov     w2, w0
    adrp    x0, str_bt_bonds_path
    add     x0, x0, :lo12:str_bt_bonds_path
    adrp    x1, set_bt_bonds_buf
    add     x1, x1, :lo12:set_bt_bonds_buf
    bl      fs_write_file
9:  ldp     x19, x30, [sp], #16
    ret

// settings_apply_boot: apos settings_load no arranque.
// Aplica a config de rede guardada (estatico ou DHCP; sem
// Ethernet fica guardada e net_init aplica) e importa os
// bonds Bluetooth persistidos.
settings_apply_boot:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #0                  // LAN
    adrp    x1, cfg_lan_dhcp
    add     x1, x1, :lo12:cfg_lan_dhcp
    ldr     w1, [x1]
    adrp    x2, cfg_lan_ip
    add     x2, x2, :lo12:cfg_lan_ip
    bl      net_apply_manual
    adrp    x0, str_bt_bonds_path
    add     x0, x0, :lo12:str_bt_bonds_path
    adrp    x1, set_bt_bonds_buf
    add     x1, x1, :lo12:set_bt_bonds_buf
    mov     w2, #1024
    bl      fs_read_file
    cmp     w0, #0
    b.le    9f
    mov     w1, w0
    adrp    x0, set_bt_bonds_buf
    add     x0, x0, :lo12:set_bt_bonds_buf
    bl      bt_bonds_import
    cbnz    w0, 9f
    bl      set_bt_sync_paired
9:  ldp     x19, x30, [sp], #16
    ret

// set_net_init_fields: buffers a partir dos cfg (uma vez)
set_net_init_fields:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    adrp    x0, set_fields_init
    add     x0, x0, :lo12:set_fields_init
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     w0, #1
    adrp    x1, set_fields_init
    add     x1, x1, :lo12:set_fields_init
    str     w0, [x1]
    mov     w19, #0                 // iface 0/1
1:  cmp     w19, #2
    b.ge    9f
    mov     w20, #0                 // campo
2:  cmp     w20, #5
    b.ge    3f
    mov     w0, w19
    mov     w1, w20
    bl      set_net_cfg_ptr
    str     x0, [sp, #24]           // antes de w1 apagar x1
    mov     w0, w19
    mov     w1, w20
    bl      set_net_buf_ptr
    mov     x1, x0
    ldr     x0, [sp, #24]
    bl      set_fmt_ip
    add     w20, w20, #1
    b       2b
3:  add     w19, w19, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// set_net_cfg_ptr: w0=iface w1=campo -> x0=ptr4 cfg
set_net_cfg_ptr:
    adrp    x2, cfg_lan_ip
    add     x2, x2, :lo12:cfg_lan_ip
    cbz     w0, 1f
    adrp    x2, cfg_wifi_ip
    add     x2, x2, :lo12:cfg_wifi_ip
1:  add     x0, x2, w1, uxtw #2
    ret
// set_net_buf_ptr: w0=iface w1=campo -> x0=buf16
set_net_buf_ptr:
    adrp    x2, set_lan_fields
    add     x2, x2, :lo12:set_lan_fields
    cbz     w0, 1f
    adrp    x2, set_wifi_fields
    add     x2, x2, :lo12:set_wifi_fields
1:  lsl     w1, w1, #4
    add     x0, x2, w1, uxtw
    ret
// set_net_dhcp_ptr: w0=iface -> x0=ptr word
set_net_dhcp_ptr:
    cbz     w0, 1f
    adrp    x0, cfg_wifi_dhcp
    add     x0, x0, :lo12:cfg_wifi_dhcp
    ret
1:  adrp    x0, cfg_lan_dhcp
    add     x0, x0, :lo12:cfg_lan_dhcp
    ret

// set_parse_ipv4: x0=str x1=out4 -> w0=0 ok, -1 invalido
set_parse_ipv4:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0                 // octeto
1:  cmp     w21, #4
    b.ge    8f
    mov     w22, #0                 // valor
    mov     w0, #0                  // digitos
2:  ldrb    w1, [x19]
    cmp     w1, #'0'
    b.lt    3f
    cmp     w1, #'9'
    b.gt    3f
    sub     w1, w1, #'0'
    mov     w2, #10
    mul     w22, w22, w2
    add     w22, w22, w1
    cmp     w22, #255
    b.gt    9f
    add     w0, w0, #1
    cmp     w0, #3
    b.gt    9f
    add     x19, x19, #1
    b       2b
3:  cbz     w0, 9f
    strb    w22, [x20, x21]
    add     w21, w21, #1
    cmp     w21, #4
    b.ge    4f
    ldrb    w1, [x19]
    cmp     w1, #'.'
    b.ne    9f
    add     x19, x19, #1
    b       1b
4:  ldrb    w1, [x19]
    cbnz    w1, 9f
8:  mov     w0, #0
    b       7f
9:  mov     w0, #-1
7:  ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// set_net_apply: w0=iface. Valida, guarda, gancho.
set_net_apply:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    sub     sp, sp, #32             // tmp 5*4
    mov     w19, w0
    bl      set_net_dhcp_ptr
    ldr     w20, [x0]               // dhcp
    cbnz    w20, set_net_apply_dhcp
    mov     w21, #0
1:  cmp     w21, #5
    b.ge    2f
    mov     w0, w19
    mov     w1, w21
    bl      set_net_buf_ptr
    add     x1, sp, w21, uxtw #2
    bl      set_parse_ipv4
    cbnz    w0, set_net_apply_bad
    add     w21, w21, #1
    b       1b
2:  // IP nao pode ser 0.0.0.0 nem 255.255.255.255
    ldr     w0, [sp]
    cbz     w0, set_net_apply_bad
    movz    w1, #65535
    movk    w1, #65535, lsl #16
    cmp     w0, w1
    b.eq    set_net_apply_bad
    // mascara contigua: ~m+1 potencia de 2 (ou m=0 recusado)
    ldr     w0, [sp, #4]
    cbz     w0, set_net_apply_bad
    // mascara em ordem de rede nos bytes; montar u32 BE
    ldrb    w0, [sp, #4]
    lsl     w0, w0, #24
    ldrb    w1, [sp, #5]
    orr     w0, w0, w1, lsl #16
    ldrb    w1, [sp, #6]
    orr     w0, w0, w1, lsl #8
    ldrb    w1, [sp, #7]
    orr     w0, w0, w1
    mvn     w1, w0
    add     w2, w1, #1
    and     w1, w1, w2
    cbnz    w1, set_net_apply_mask
    // gateway na mesma sub-rede do IP
    mov     w21, #0
3:  cmp     w21, #4
    b.ge    4f
    ldrb    w0, [sp, x21]
    add     w1, w21, #4
    ldrb    w1, [sp, x1]
    and     w0, w0, w1
    add     w1, w21, #8
    ldrb    w2, [sp, x1]
    add     w1, w21, #4
    ldrb    w1, [sp, x1]
    and     w2, w2, w1
    cmp     w0, w2
    b.ne    set_net_apply_gw
    add     w21, w21, #1
    b       3b
4:  // copiar tmp -> cfg
    mov     w21, #0
5:  cmp     w21, #5
    b.ge    6f
    mov     w0, w19
    mov     w1, w21
    bl      set_net_cfg_ptr
    add     x1, sp, w21, uxtw #2
    ldr     w2, [x1]
    str     w2, [x0]
    add     w21, w21, #1
    b       5b
6:  bl      settings_save
    // gancho pilha de rede (fraco)
    adrp    x0, net_apply_manual
    add     x0, x0, :lo12:net_apply_manual
    cbz     x0, 7f
    mov     w0, w19
    mov     w1, #0
    mov     w2, #0
    bl      set_net_cfg_ptr
    mov     x2, x0
    mov     w0, w19
    mov     w1, w20
    adrp    x3, net_apply_manual
    add     x3, x3, :lo12:net_apply_manual
    blr     x3
7:  adrp    x0, str_set_net_applied
    add     x0, x0, :lo12:str_set_net_applied
    bl      set_set_status
    b       set_net_apply_done
set_net_apply_dhcp:
    bl      settings_save
    adrp    x0, net_apply_manual
    add     x0, x0, :lo12:net_apply_manual
    cbz     x0, 1f
    mov     w0, w19
    mov     w1, #1
    mov     x2, #0
    adrp    x3, net_apply_manual
    add     x3, x3, :lo12:net_apply_manual
    blr     x3
    b       2f
1:  cbz     w19, 2f
    b       3f
2:  cbz     w19, 4f
3:  adrp    x0, str_set_wifi_dhcp_saved
    add     x0, x0, :lo12:str_set_wifi_dhcp_saved
    bl      set_set_status
    b       set_net_apply_done
4:  // LAN DHCP: renovar ja pelo caminho existente
    mov     w0, #2
    mov     w1, #0
    bl      settings_action
    adrp    x0, str_set_net_dhcp_on
    add     x0, x0, :lo12:str_set_net_dhcp_on
    bl      set_set_status
    b       set_net_apply_done
set_net_apply_bad:
    adrp    x0, str_set_net_bad_ip
    add     x0, x0, :lo12:str_set_net_bad_ip
    bl      set_set_status
    b       set_net_apply_done
set_net_apply_mask:
    adrp    x0, str_set_net_bad_mask
    add     x0, x0, :lo12:str_set_net_bad_mask
    bl      set_set_status
    b       set_net_apply_done
set_net_apply_gw:
    adrp    x0, str_set_net_bad_gw
    add     x0, x0, :lo12:str_set_net_bad_gw
    bl      set_set_status
set_net_apply_done:
    add     sp, sp, #32
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// set_net_field: w0=x w1=y w2=w x3=rotulo x4=buf
// w5=acao w6=editavel. Capsula centrada a direita.
set_net_field:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     x23, x4
    mov     w24, w5
    str     w6, [sp, #56]
    add     w0, w19, #18
    add     w1, w20, #13
    mov     x2, x22
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // capsula: x+170 .. x+w-18, altura 36
    add     w0, w19, #170
    mov     w1, w20
    sub     w2, w21, #188
    mov     w3, #36
    mov     w4, w24
    bl      set_hit
    adrp    x0, set_net_focus
    add     x0, x0, :lo12:set_net_focus
    ldr     w0, [x0]
    add     w1, w24, #-400
    cmp     w0, w1
    b.ne    1f
    ldr     w0, [sp, #56]
    cbz     w0, 1f
    add     w0, w19, #168
    sub     w1, w20, #2
    sub     w2, w21, #184
    mov     w3, #40
    mov     w4, #12
    movz    w5, #35642
    movk    w5, #232, lsl #16
    bl      fill_squircle_rect
1:  add     w0, w19, #170
    mov     w1, w20
    sub     w2, w21, #188
    mov     w3, #36
    mov     w4, #10
    movz    w5, #61154
    movk    w5, #242, lsl #16
    ldr     w0, [sp, #56]
    cbnz    w0, 2f
    movz    w5, #57550
    movk    w5, #231, lsl #16
2:  add     w0, w19, #170
    bl      fill_squircle_rect
    mov     x0, x23
    bl      text_width
    sub     w1, w21, #188
    sub     w1, w1, w0
    asr     w1, w1, #1
    add     w0, w19, #170
    add     w0, w0, w1
    add     w1, w20, #13
    mov     x2, x23
    movz    w3, #12859
    movk    w3, #23, lsl #16
    ldr     w0, [sp, #56]
    cbnz    w0, 3f
    movz    w3, #29818
    movk    w3, #95, lsl #16
3:  sub     w1, w21, #188
    mov     x0, x23
    str     w3, [sp, #60]
    bl      text_width
    sub     w1, w21, #188
    sub     w1, w1, w0
    asr     w1, w1, #1
    add     w0, w19, #170
    add     w0, w0, w1
    add     w1, w20, #13
    mov     x2, x23
    ldr     w3, [sp, #60]
    bl      draw_text_t
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// set_draw_net_fields: w0=iface; usa w24/w25/w20 do pai
// linhas a partir de cy+196, passo 42
set_draw_net_fields:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    bl      set_net_init_fields
    mov     w0, w19
    bl      set_net_dhcp_ptr
    ldr     w0, [x0]
    eor     w22, w0, #1             // editavel
    mov     w20, #0
1:  cmp     w20, #5
    b.ge    9f
    mov     w0, #42
    mul     w0, w20, w0
    add     w0, w0, w20
    // y = cy + 196 + campo*42 (w20 do pai guardado?)
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    mov     w0, #42
    mul     w0, w20, w0
    add     w21, w1, w0
    adrp    x0, set_net_fields_y
    add     x0, x0, :lo12:set_net_fields_y
    ldr     w0, [x0]
    add     w21, w21, w0
    mov     w0, w19
    mov     w1, w20
    bl      set_net_buf_ptr
    str     x0, [sp, #40]
    adrp    x0, set_net_labels
    add     x0, x0, :lo12:set_net_labels
    ldr     x3, [x0, w20, uxtw #3]
    mov     w0, w24
    mov     w1, w21
    mov     w2, w25
    ldr     x4, [sp, #40]
    mov     w5, #400
    cmp     w19, #0
    b.eq    2f
    mov     w5, #410
2:  add     w5, w5, w20
    mov     w6, w22
    bl      set_net_field
    add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret




// ---- SSH (servidor real; estado de ssh_status) ----
// w24=dx w20=cy w25=dw (como set_draw_net)
set_draw_ssh:
    mov     w19, w24
    mov     w21, w25
    // sincronizar campo se nao estiver em edicao
    adrp    x0, set_ssh_focus
    add     x0, x0, :lo12:set_ssh_focus
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, cfg_ssh_port
    add     x0, x0, :lo12:cfg_ssh_port
    ldr     w0, [x0]
    adrp    x1, set_ssh_port_buf
    add     x1, x1, :lo12:set_ssh_port_buf
    bl      fmt_dec
1:  mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    mov     w3, #330
    bl      set_card
    adrp    x0, cfg_ssh_on
    add     x0, x0, :lo12:cfg_ssh_on
    ldr     w4, [x0]
    mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    adrp    x3, str_ssh_on
    add     x3, x3, :lo12:str_ssh_on
    mov     w5, #490
    bl      set_row_switch
    bl      ssh_status
    mov     w9, w0
    adrp    x4, str_ssh_state_off
    add     x4, x4, :lo12:str_ssh_state_off
    adrp    x0, cfg_ssh_on
    add     x0, x0, :lo12:cfg_ssh_on
    ldr     w0, [x0]
    cbz     w0, 3f
    adrp    x4, str_ssh_state_wait
    add     x4, x4, :lo12:str_ssh_state_wait
    tst     w9, #1
    b.eq    3f
    adrp    x4, str_ssh_state_on
    add     x4, x4, :lo12:str_ssh_state_on
    tst     w9, #2
    b.eq    3f
    adrp    x4, str_ssh_state_client
    add     x4, x4, :lo12:str_ssh_state_client
3:  mov     w0, w19
    add     w1, w20, #120
    mov     w2, w21
    adrp    x3, str_set_state
    add     x3, x3, :lo12:str_set_state
    bl      set_row_val
    add     w0, w19, #18
    add     w1, w20, #162
    sub     w2, w21, #36
    bl      set_sep
    // campo da porta (capsula como a da rede)
    add     w0, w19, #18
    add     w1, w20, #189
    adrp    x2, str_ssh_port
    add     x2, x2, :lo12:str_ssh_port
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #170
    add     w1, w20, #176
    sub     w2, w21, #188
    mov     w3, #36
    mov     w4, #491
    bl      set_hit
    adrp    x0, set_ssh_focus
    add     x0, x0, :lo12:set_ssh_focus
    ldr     w0, [x0]
    cbz     w0, 2f
    add     w0, w19, #168
    add     w1, w20, #174
    sub     w2, w21, #184
    mov     w3, #40
    mov     w4, #12
    movz    w5, #35642
    movk    w5, #232, lsl #16
    bl      fill_squircle_rect
2:  add     w0, w19, #170
    add     w1, w20, #176
    sub     w2, w21, #188
    mov     w3, #36
    mov     w4, #10
    movz    w5, #61154
    movk    w5, #242, lsl #16
    bl      fill_squircle_rect
    adrp    x0, set_ssh_port_buf
    add     x0, x0, :lo12:set_ssh_port_buf
    bl      text_width
    sub     w1, w21, #188
    sub     w1, w1, w0
    asr     w1, w1, #1
    add     w0, w19, #170
    add     w0, w0, w1
    add     w1, w20, #189
    adrp    x2, set_ssh_port_buf
    add     x2, x2, :lo12:set_ssh_port_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #18
    add     w1, w20, #228
    mov     w2, #170
    adrp    x3, str_set_apply
    add     x3, x3, :lo12:str_set_apply
    mov     w4, #492
    mov     w5, #1
    bl      set_btn
    add     w0, w19, #18
    add     w1, w20, #286
    adrp    x2, str_ssh_note1
    add     x2, x2, :lo12:str_ssh_note1
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w19, #18
    add     w1, w20, #308
    adrp    x2, str_ssh_note2
    add     x2, x2, :lo12:str_ssh_note2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w19, #18
    add     w1, w20, #330
    adrp    x2, str_ssh_note3
    add     x2, x2, :lo12:str_ssh_note3
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_done

// ---- Rede (LAN) ----
set_draw_net:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #430
    bl      set_card
    adrp    x0, cfg_net_on
    add     x0, x0, :lo12:cfg_net_on
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    adrp    x3, str_set_net_on
    add     x3, x3, :lo12:str_set_net_on
    mov     w5, #1
    bl      set_row_switch
    adrp    x0, cfg_lan_dhcp
    add     x0, x0, :lo12:cfg_lan_dhcp
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #120
    mov     w2, w25
    adrp    x3, str_set_dhcp
    add     x3, x3, :lo12:str_set_dhcp
    mov     w5, #32
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #164
    sub     w2, w25, #36
    bl      set_sep
    // estado atual (DHCP/manual + ligado)
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x4, str_set_net_ok
    add     x4, x4, :lo12:str_set_net_ok
    b       3f
2:  adrp    x4, str_set_net_dhcp
    add     x4, x4, :lo12:str_set_net_dhcp
    b       3f
1:  adrp    x4, str_set_net_none
    add     x4, x4, :lo12:str_set_net_none
3:  mov     w0, w24
    add     w1, w20, #166
    mov     w2, w25
    adrp    x3, str_set_state
    add     x3, x3, :lo12:str_set_state
    bl      set_row_val
    mov     w0, #0
    bl      set_draw_net_fields
    add     w0, w24, #18
    add     w1, w20, #410
    mov     w2, #170
    adrp    x3, str_set_apply
    add     x3, x3, :lo12:str_set_apply
    mov     w4, #420
    mov     w5, #1
    bl      set_btn
    add     w0, w24, #198
    add     w1, w20, #410
    mov     w2, #190
    adrp    x3, str_set_dhcp_renew
    add     x3, x3, :lo12:str_set_dhcp_renew
    mov     w4, #2
    mov     w5, #0
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #454
    adrp    x2, str_set_net_note
    add     x2, x2, :lo12:str_set_net_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #474
    adrp    x2, str_set_net_tls
    add     x2, x2, :lo12:str_set_net_tls
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_done

// ---- Wi-Fi: lista/senha/rede conhecida (driver v0.12) ----
// Scan/ligar assincronos via net.S (wifi_scan_request/
// wifi_connect_request, wifi_tick); tabelas com BSSID/
// canal/auth. Senha guardada cifrada (ChaCha20-Poly1305,
// chave da conta), apagada da RAM apos ligar. Estado real
// em wifi_status_str/wifi_conn_str; sem firmware/driver a
// lista vem vazia com o erro dito. IP manual avancado.
set_draw_wifi:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w24               // dx
    mov     w21, w25               // dw
    mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    mov     w3, #430
    bl      set_card
    // estado: ligado, estado do driver, ou sem driver
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x4, wifi_conn_str
    add     x4, x4, :lo12:wifi_conn_str
    b       2f
1:  adrp    x4, wifi_status_str
    add     x4, x4, :lo12:wifi_status_str
    ldrb    w0, [x4]
    cbnz    w0, 2f
    adrp    x4, str_wifi_no_driver
    add     x4, x4, :lo12:str_wifi_no_driver
2:  mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    adrp    x3, str_set_state
    add     x3, x3, :lo12:str_set_state
    bl      set_row_val
    adrp    x0, wifi_advanced
    add     x0, x0, :lo12:wifi_advanced
    ldr     w0, [x0]
    cbnz    w0, set_draw_wifi_adv
    // titulo + Atualizar (respiro: estado y+76, botao
    // y+124, titulo y+150, lista y+186 passo 32)
    add     w0, w19, #18
    add     w1, w20, #150
    adrp    x2, str_wifi_networks
    add     x2, x2, :lo12:str_wifi_networks
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    sub     w0, w21, #158
    add     w0, w19, w0
    add     w1, w20, #124
    mov     w2, #140
    adrp    x3, str_wifi_refresh
    add     x3, x3, :lo12:str_wifi_refresh
    mov     w4, #500
    mov     w5, #0
    bl      set_btn
    // lista (max 5 visiveis)
    adrp    x0, wifi_scan_n
    add     x0, x0, :lo12:wifi_scan_n
    ldr     w22, [x0]
    cbz     w22, set_draw_wifi_empty
    // rolagem: primeira visivel limitada a [0, n-5]
    adrp    x0, wifi_list_first
    add     x0, x0, :lo12:wifi_list_first
    ldr     w20, [x0]
    cmp     w20, #0
    b.ge    7f
    mov     w20, #0
7:  sub     w1, w22, #5
    cmp     w1, #0
    b.ge    7f
    mov     w1, #0
7:  cmp     w20, w1
    b.le    7f
    mov     w20, w1
7:  adrp    x0, wifi_list_first
    add     x0, x0, :lo12:wifi_list_first
    str     w20, [x0]
    str     wzr, [sp, #40]         // visivel 0..4
1:  cmp     w20, w22
    b.ge    set_draw_wifi_sel
    ldr     w0, [sp, #40]
    cmp     w0, #5
    b.ge    set_draw_wifi_sel
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w1, [x0]
    ldr     w0, [sp, #40]
    mov     w3, #32
    mul     w0, w0, w3
    add     w1, w1, w0
    add     w1, w1, #186
    add     w0, w19, #18
    sub     w2, w21, #36
    mov     w3, #30
    ldr     w4, [sp, #40]
    add     w4, w4, #501
    bl      set_hit
    // fundo da linha selecionada
    adrp    x0, wifi_sel
    add     x0, x0, :lo12:wifi_sel
    ldr     w0, [x0]
    cmp     w0, w20
    b.ne    2f
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w1, [x0]
    ldr     w0, [sp, #40]
    mov     w3, #32
    mul     w0, w0, w3
    add     w1, w1, w0
    add     w1, w1, #186
    add     w0, w19, #18
    sub     w2, w21, #36
    mov     w3, #30
    mov     w4, #9
    movz    w5, #57544
    movk    w5, #232, lsl #16
    bl      fill_squircle_rect
2:  // nome
    mov     w0, #33
    mul     w0, w20, w0
    adrp    x2, wifi_scan_names
    add     x2, x2, :lo12:wifi_scan_names
    add     x2, x2, w0, uxtw
    add     w0, w19, #30
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    ldr     w3, [sp, #40]
    mov     w4, #32
    mul     w3, w3, w4
    add     w1, w1, w3
    add     w1, w1, #196
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // sinal + cadeado a direita: "82% Protegida"
    adrp    x0, wifi_scan_signal
    add     x0, x0, :lo12:wifi_scan_signal
    ldrb    w0, [x0, x20]
    adrp    x1, wifi_tmp_str
    add     x1, x1, :lo12:wifi_tmp_str
    bl      fmt_dec
    adrp    x0, wifi_tmp_str
    add     x0, x0, :lo12:wifi_tmp_str
    bl      set_strlen
    adrp    x1, wifi_tmp_str
    add     x1, x1, :lo12:wifi_tmp_str
    add     x1, x1, w0, uxtw
    mov     w0, #'%'
    strb    w0, [x1]
    strb    wzr, [x1, #1]
    sub     w0, w21, #190
    add     w0, w19, w0
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    ldr     w3, [sp, #40]
    mov     w4, #32
    mul     w3, w3, w4
    add     w1, w1, w3
    add     w1, w1, #196
    adrp    x2, wifi_tmp_str
    add     x2, x2, :lo12:wifi_tmp_str
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    adrp    x0, wifi_scan_auth
    add     x0, x0, :lo12:wifi_scan_auth
    ldrb    w0, [x0, x20]
    cbz     w0, 3f
    cmp     w0, #3
    b.eq    5f
    cmp     w0, #4
    b.eq    6f
    cmp     w0, #2
    b.eq    7f
    adrp    x2, str_wifi_secure
    add     x2, x2, :lo12:str_wifi_secure
    b       4f
5:  adrp    x2, str_wifi_wpa3
    add     x2, x2, :lo12:str_wifi_wpa3
    b       4f
6:  adrp    x2, str_wifi_mixed
    add     x2, x2, :lo12:str_wifi_mixed
    b       4f
7:  adrp    x2, str_wifi_wpa2
    add     x2, x2, :lo12:str_wifi_wpa2
    b       4f
3:  adrp    x2, str_wifi_open
    add     x2, x2, :lo12:str_wifi_open
4:  sub     w0, w21, #120
    add     w0, w19, w0
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    ldr     w3, [sp, #40]
    mov     w4, #32
    mul     w3, w3, w4
    add     w1, w1, w3
    add     w1, w1, #196
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    add     w20, w20, #1
    b       1b
set_draw_wifi_empty:
    add     w0, w19, #18
    add     w1, w20, #210
    adrp    x2, str_wifi_empty1
    add     x2, x2, :lo12:str_wifi_empty1
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #18
    add     w1, w20, #236
    adrp    x2, wifi_driver_present
    add     x2, x2, :lo12:wifi_driver_present
    ldr     w2, [x2]
    cbz     w2, 1f
    adrp    x2, str_wifi_empty3
    add     x2, x2, :lo12:str_wifi_empty3
    b       2f
1:  adrp    x2, str_wifi_empty2
    add     x2, x2, :lo12:str_wifi_empty2
2:
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    ldrb    w0, [x0]
    cbz     w0, set_draw_wifi_adv_btn
    add     w0, w19, #18
    add     w1, w20, #280
    adrp    x2, str_wifi_known
    add     x2, x2, :lo12:str_wifi_known
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #18
    add     w1, w20, #306
    adrp    x2, cfg_wifi_ssid
    add     x2, x2, :lo12:cfg_wifi_ssid
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    b       set_draw_wifi_adv_btn
set_draw_wifi_sel:
    // barra de rolagem (so se houver mais redes que as 5)
    cmp     w22, #5
    b.le    8f
    add     w0, w19, w21
    sub     w0, w0, #16
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    add     w1, w1, #186
    mov     w2, #6
    mov     w3, #158
    mov     w4, #3
    movz    w5, #53436
    movk    w5, #216, lsl #16
    bl      fill_squircle_rect     // trilho
    mov     w0, #790               // 158*5
    udiv    w23, w0, w22           // altura do cursor
    cmp     w23, #24
    b.ge    7f
    mov     w23, #24
7:  mov     w0, #158
    sub     w0, w0, w23
    adrp    x1, wifi_list_first
    add     x1, x1, :lo12:wifi_list_first
    ldr     w1, [x1]
    mul     w0, w0, w1
    sub     w1, w22, #5
    udiv    w0, w0, w1             // deslocamento
    add     w0, w19, w21
    sub     w0, w0, #16
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    add     w1, w1, #186
    // w0 recomputado acima perdeu deslocamento: refazer
    mov     w2, #158
    sub     w2, w2, w23
    adrp    x3, wifi_list_first
    add     x3, x3, :lo12:wifi_list_first
    ldr     w3, [x3]
    mul     w2, w2, w3
    sub     w3, w22, #5
    udiv    w2, w2, w3
    add     w1, w1, w2
    mov     w2, #6
    mov     w3, w23
    mov     w4, #3
    movz    w5, #29818
    movk    w5, #95, lsl #16
    bl      fill_squircle_rect     // cursor
8:  adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]
    adrp    x0, wifi_sel
    add     x0, x0, :lo12:wifi_sel
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    set_draw_wifi_adv_btn
    // rotulo Senha + campo
    add     w0, w19, #18
    add     w1, w20, #360
    adrp    x2, str_wifi_pass
    add     x2, x2, :lo12:str_wifi_pass
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #18
    add     w1, w20, #380
    mov     w2, #250
    mov     w3, #36
    mov     w4, #510
    bl      set_hit
    add     w0, w19, #18
    add     w1, w20, #380
    mov     w2, #250
    mov     w3, #36
    mov     w4, #10
    movz    w5, #61154
    movk    w5, #242, lsl #16
    bl      fill_squircle_rect
    bl      wifi_pass_display
    add     w0, w19, #30
    add     w1, w20, #393
    adrp    x2, wifi_pass_disp
    add     x2, x2, :lo12:wifi_pass_disp
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #278
    add     w1, w20, #380
    mov     w2, #100
    adrp    x9, wifi_pass_show
    add     x9, x9, :lo12:wifi_pass_show
    ldr     w9, [x9]
    cbz     w9, 1f
    adrp    x3, str_wifi_hide
    add     x3, x3, :lo12:str_wifi_hide
    b       2f
1:  adrp    x3, str_wifi_show
    add     x3, x3, :lo12:str_wifi_show
2:  mov     w4, #511
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #388
    add     w1, w20, #380
    sub     w2, w21, #406
    adrp    x3, str_wifi_connect
    add     x3, x3, :lo12:str_wifi_connect
    mov     w4, #512
    mov     w5, #1
    bl      set_btn
set_draw_wifi_adv_btn:
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]
    add     w0, w19, #18
    add     w1, w20, #424
    mov     w2, #190
    adrp    x3, str_wifi_advanced
    add     x3, x3, :lo12:str_wifi_advanced
    mov     w4, #513
    mov     w5, #0
    bl      set_btn
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    ldrb    w0, [x0]
    cbz     w0, 1f
    add     w0, w19, #218
    add     w1, w20, #424
    mov     w2, #170
    adrp    x3, str_wifi_forget
    add     x3, x3, :lo12:str_wifi_forget
    mov     w4, #514
    mov     w5, #0
    bl      set_btn
1:  add     w0, w19, #18
    add     w1, w20, #468
    adrp    x2, str_wifi_note
    add     x2, x2, :lo12:str_wifi_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_wifi_done
set_draw_wifi_adv:
    adrp    x0, cfg_wifi_dhcp
    add     x0, x0, :lo12:cfg_wifi_dhcp
    ldr     w4, [x0]
    mov     w0, w19
    add     w1, w20, #112
    mov     w2, w21
    adrp    x3, str_set_dhcp
    add     x3, x3, :lo12:str_set_dhcp
    mov     w5, #33
    bl      set_row_switch
    mov     w0, #150
    adrp    x1, set_net_fields_y
    add     x1, x1, :lo12:set_net_fields_y
    str     w0, [x1]
    mov     w24, w19
    mov     w25, w21
    mov     w0, #1
    bl      set_draw_net_fields
    mov     w0, #196
    adrp    x1, set_net_fields_y
    add     x1, x1, :lo12:set_net_fields_y
    str     w0, [x1]
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]
    add     w0, w19, #18
    add     w1, w20, #386
    mov     w2, #170
    adrp    x3, str_set_apply
    add     x3, x3, :lo12:str_set_apply
    mov     w4, #421
    mov     w5, #1
    bl      set_btn
    add     w0, w19, #198
    add     w1, w20, #386
    mov     w2, #190
    adrp    x3, str_wifi_back
    add     x3, x3, :lo12:str_wifi_back
    mov     w4, #513
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #18
    add     w1, w20, #434
    adrp    x2, str_wifi_adv_note
    add     x2, x2, :lo12:str_wifi_adv_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
set_draw_wifi_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    b       set_draw_done

// set_streq: x0=a x1=b -> w0=1/0
set_streq:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// wifi_pass_display: mascara ou texto em wifi_pass_disp
wifi_pass_display:
    adrp    x0, wifi_pass_show
    add     x0, x0, :lo12:wifi_pass_show
    ldr     w0, [x0]
    cbnz    w0, 2f
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 3f
    adrp    x3, wifi_pass_disp
    add     x3, x3, :lo12:wifi_pass_disp
    mov     w2, #'*'
    strb    w2, [x3, x1]
    add     w1, w1, #1
    cmp     w1, #63
    b.lt    1b
3:  adrp    x3, wifi_pass_disp
    add     x3, x3, :lo12:wifi_pass_disp
    strb    wzr, [x3, x1]
    ret
2:  adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    adrp    x1, wifi_pass_disp
    add     x1, x1, :lo12:wifi_pass_disp
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    strb    w3, [x1, x2]
    cbz     w3, 9f
    add     w2, w2, #1
    cmp     w2, #63
    b.lt    1b
    strb    wzr, [x1, x2]
9:  ret

// set_strlen: x0=str -> w0
set_strlen:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// wifi_key_derive: x0=ssid -> w0=0/-1; chave em wifi_key
// HKDF-SHA256(salt=ssid, ikm=sal16+hash32 da conta da
// sessao, info="PiOS-ASM Wi-Fi senha v1"). A chave nunca
// vai para o arquivo: settings.cfg so tem o cifrado.
wifi_key_derive:
    stp     x19, x20, [sp, #-64]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    bl      users_find
    cmp     w0, #0
    b.lt    9f
    bl      us_rec                 // registo da conta
    mov     x20, x0
    add     x0, x20, #76           // sal16+hash32 (48 B)
    adrp    x1, wifi_ikm
    add     x1, x1, :lo12:wifi_ikm
    mov     w2, #0
1:  cmp     w2, #48
    b.ge    2f
    ldrb    w3, [x0, x2]
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  mov     x0, x19
    bl      set_strlen
    mov     x1, x0                 // salt_len
    mov     x0, x19                // salt=ssid
    adrp    x2, wifi_ikm
    add     x2, x2, :lo12:wifi_ikm
    mov     w3, #48
    adrp    x4, str_wifi_info
    add     x4, x4, :lo12:str_wifi_info
    mov     w5, #23
    adrp    x6, wifi_key
    add     x6, x6, :lo12:wifi_key
    mov     w7, #32
    bl      crypto_hkdf_sha256
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wifi_save_known: x0=ssid x1=senha -> w0=0/-1
// Cifra com ChaCha20-Poly1305 (nonce aleatorio, AAD=ssid)
// e guarda hex nonce|cifrado|tag em cfg_wifi_enc.
wifi_save_known:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x20
    bl      set_strlen
    mov     w21, w0                // len senha
    cmp     w21, #63
    b.hi    9f
    mov     x0, x19
    bl      wifi_key_derive
    cbnz    w0, 9f
    adrp    x0, wifi_nonce
    add     x0, x0, :lo12:wifi_nonce
    mov     w1, #12
    bl      entropy_fill
    mov     x0, x19
    bl      set_strlen
    mov     w22, w0                // aad_len
    adrp    x0, wifi_key
    add     x0, x0, :lo12:wifi_key
    adrp    x1, wifi_nonce
    add     x1, x1, :lo12:wifi_nonce
    mov     x2, x19
    mov     w3, w22
    mov     x4, x20
    mov     w5, w21
    adrp    x6, wifi_cipher
    add     x6, x6, :lo12:wifi_cipher
    adrp    x7, wifi_tag
    add     x7, x7, :lo12:wifi_tag
    bl      crypto_chacha20poly1305_seal
    // hex: nonce(12)+cifrado(len)+tag(16) -> cfg_wifi_enc
    adrp    x0, wifi_nonce
    add     x0, x0, :lo12:wifi_nonce
    mov     w1, #12
    adrp    x2, cfg_wifi_enc
    add     x2, x2, :lo12:cfg_wifi_enc
    bl      wifi_hex_encode
    mov     w0, #24
    adrp    x1, cfg_wifi_enc
    add     x1, x1, :lo12:cfg_wifi_enc
    add     x2, x1, w0, uxtw
    adrp    x0, wifi_cipher
    add     x0, x0, :lo12:wifi_cipher
    mov     w1, w21
    bl      wifi_hex_encode
    lsl     w0, w21, #1
    add     w0, w0, #24
    adrp    x1, cfg_wifi_enc
    add     x1, x1, :lo12:cfg_wifi_enc
    add     x2, x1, w0, uxtw
    adrp    x0, wifi_tag
    add     x0, x0, :lo12:wifi_tag
    mov     w1, #16
    bl      wifi_hex_encode
    lsl     w0, w21, #1
    add     w0, w0, #56
    adrp    x1, cfg_wifi_enc
    add     x1, x1, :lo12:cfg_wifi_enc
    strb    wzr, [x1, x0]
    // ssid conhecido
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    mov     w1, #0
1:  ldrb    w2, [x19, x1]
    strb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    cmp     w1, #32
    b.lt    1b
    strb    wzr, [x0, x1]
2:  bl      wifi_wipe_settings_secrets
    mov     w0, #0
    b       8f
9:  bl      wifi_wipe_settings_secrets
    mov     w0, #-1
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// wifi_hex_encode: x0=src w1=len x2=dst (sem NUL)
wifi_hex_encode:
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    9f
    ldrb    w4, [x0, x3]
    lsr     w5, w4, #4
    cmp     w5, #10
    b.lt    2f
    add     w5, w5, #('a'-10)
    b       3f
2:  add     w5, w5, #'0'
3:  lsl     w6, w3, #1
    strb    w5, [x2, x6]
    and     w5, w4, #15
    cmp     w5, #10
    b.lt    4f
    add     w5, w5, #('a'-10)
    b       5f
4:  add     w5, w5, #'0'
5:  add     w6, w6, #1
    strb    w5, [x2, x6]
    add     w3, w3, #1
    b       1b
9:  ret

// wifi_hex_decode: x0=hex w1=bytes x2=dst -> w0=0/-1
wifi_hex_decode:
    stp     x19, x30, [sp, #-16]!
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    8f
    lsl     w4, w3, #1
    ldrb    w5, [x0, x4]
    bl      wifi_hex_val
    cmp     w5, #0
    b.lt    9f
    lsl     w6, w5, #4
    add     w4, w4, #1
    ldrb    w5, [x0, x4]
    bl      wifi_hex_val
    cmp     w5, #0
    b.lt    9f
    orr     w6, w6, w5
    strb    w6, [x2, x3]
    add     w3, w3, #1
    b       1b
8:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #-1
    ldp     x19, x30, [sp], #16
    ret
wifi_hex_val:                      // w5=char -> w5=valor/-1
    cmp     w5, #'0'
    b.lt    1f
    cmp     w5, #'9'
    b.gt    1f
    sub     w5, w5, #'0'
    ret
1:  cmp     w5, #'a'
    b.lt    2f
    cmp     w5, #'f'
    b.gt    2f
    sub     w5, w5, #('a'-10)
    ret
2:  mov     w5, #-1
    ret

// wifi_load_known_pass: -> w0=0 senha em wifi_pass_buf
// (decifra cfg_wifi_enc; -1 se nao houver/for de outra
// conta/senha da conta mudou)
wifi_load_known_pass:
    stp     x19, x20, [sp, #-64]!
    str     x30, [sp, #16]
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    ldrb    w0, [x0]
    cbz     w0, 9f
    adrp    x0, cfg_wifi_enc
    add     x0, x0, :lo12:cfg_wifi_enc
    bl      set_strlen
    cmp     w0, #56
    b.lt    9f
    sub     w0, w0, #56
    tst     w0, #1
    b.ne    9f
    lsr     w19, w0, #1            // len senha
    cmp     w19, #63
    b.hi    9f
    adrp    x0, cfg_wifi_enc
    add     x0, x0, :lo12:cfg_wifi_enc
    mov     w1, #12
    adrp    x2, wifi_nonce
    add     x2, x2, :lo12:wifi_nonce
    bl      wifi_hex_decode
    cbnz    w0, 9f
    adrp    x0, cfg_wifi_enc
    add     x0, x0, :lo12:cfg_wifi_enc
    add     x0, x0, #24
    mov     w1, w19
    adrp    x2, wifi_cipher
    add     x2, x2, :lo12:wifi_cipher
    bl      wifi_hex_decode
    cbnz    w0, 9f
    lsl     w0, w19, #1
    add     w0, w0, #24
    adrp    x1, cfg_wifi_enc
    add     x1, x1, :lo12:cfg_wifi_enc
    add     x0, x1, w0, uxtw
    mov     w1, #16
    adrp    x2, wifi_tag
    add     x2, x2, :lo12:wifi_tag
    bl      wifi_hex_decode
    cbnz    w0, 9f
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    bl      wifi_key_derive
    cbnz    w0, 9f
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    bl      set_strlen
    mov     w20, w0
    adrp    x0, wifi_key
    add     x0, x0, :lo12:wifi_key
    adrp    x1, wifi_nonce
    add     x1, x1, :lo12:wifi_nonce
    adrp    x2, cfg_wifi_ssid
    add     x2, x2, :lo12:cfg_wifi_ssid
    mov     w3, w20
    adrp    x4, wifi_cipher
    add     x4, x4, :lo12:wifi_cipher
    mov     w5, w19
    adrp    x6, wifi_pass_buf
    add     x6, x6, :lo12:wifi_pass_buf
    adrp    x7, wifi_tag
    add     x7, x7, :lo12:wifi_tag
    bl      crypto_chacha20poly1305_open
    cbnz    w0, 9f
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    strb    wzr, [x0, x19]
    bl      wifi_wipe_settings_secrets
    mov     w0, #0
    b       8f
9:  bl      wifi_wipe_settings_secrets
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    mov     x1, #64
    bl      wifi_wipe
    mov     w0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wifi_scan_refresh: arranca scan real (assincrono; as
// tabelas wifi_scan_* chegam via wifi_tick). Sem firmware/
// driver: lista vazia e erro dito no estado.
wifi_scan_refresh:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_scan_n
    add     x0, x0, :lo12:wifi_scan_n
    str     wzr, [x0]
    adrp    x0, wifi_sel
    add     x0, x0, :lo12:wifi_sel
    mov     w1, #-1
    str     w1, [x0]
    bl      wifi_scan_request
    adrp    x0, wifi_status_str
    add     x0, x0, :lo12:wifi_status_str
    ldrb    w0, [x0]
    cbz     w0, 1f
    adrp    x0, wifi_status_str
    add     x0, x0, :lo12:wifi_status_str
    bl      set_set_status
    b       2f
1:  adrp    x0, str_wifi_empty_status
    add     x0, x0, :lo12:str_wifi_empty_status
    bl      set_set_status
2:  ldp     x19, x30, [sp], #16
    ret

// wifi_wipe_settings_secrets: chave/ikm/nonce/cifrado/tag
wifi_wipe_settings_secrets:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_key
    add     x0, x0, :lo12:wifi_key
    mov     x1, #32
    bl      wifi_wipe
    adrp    x0, wifi_ikm
    add     x0, x0, :lo12:wifi_ikm
    mov     x1, #48
    bl      wifi_wipe
    adrp    x0, wifi_nonce
    add     x0, x0, :lo12:wifi_nonce
    mov     x1, #12
    bl      wifi_wipe
    adrp    x0, wifi_cipher
    add     x0, x0, :lo12:wifi_cipher
    mov     x1, #64
    bl      wifi_wipe
    adrp    x0, wifi_tag
    add     x0, x0, :lo12:wifi_tag
    mov     x1, #16
    bl      wifi_wipe
    ldp     x19, x30, [sp], #16
    ret

// set_wifi_key: w0=tecla no campo da senha
set_wifi_key:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #27               // Esc: sai do campo
    b.eq    8f
    cmp     w19, #10
    b.eq    7f
    cmp     w19, #13
    b.eq    7f
    cmp     w19, #8
    b.eq    6f
    cmp     w19, #127
    b.eq    6f
    cmp     w19, #32
    b.lt    9f
    cmp     w19, #126
    b.gt    9f
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    bl      set_strlen
    cmp     w0, #63
    b.ge    9f
    adrp    x1, wifi_pass_buf
    add     x1, x1, :lo12:wifi_pass_buf
    strb    w19, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
    b       9f
6:  adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    bl      set_strlen
    cbz     w0, 9f
    sub     w0, w0, #1
    adrp    x1, wifi_pass_buf
    add     x1, x1, :lo12:wifi_pass_buf
    strb    wzr, [x1, x0]
    b       9f
7:  mov     w0, #512               // Enter: Ligar
    mov     w1, #0
    bl      settings_action
8:  adrp    x0, wifi_focus
    add     x0, x0, :lo12:wifi_focus
    str     wzr, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

// ---- Bluetooth (pareamento) ----
set_draw_bt:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w24
    mov     w20, w20
    mov     w21, w25
    mov     w0, w19
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]
    mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    mov     w3, #430
    bl      set_card
    adrp    x0, cfg_bt_on
    add     x0, x0, :lo12:cfg_bt_on
    ldr     w4, [x0]
    mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    adrp    x3, str_set_bt_on
    add     x3, x3, :lo12:str_set_bt_on
    mov     w5, #4
    bl      set_row_switch
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x4, str_set_bt_ok
    add     x4, x4, :lo12:str_set_bt_ok
    b       2f
1:  adrp    x4, str_set_bt_none
    add     x4, x4, :lo12:str_set_bt_none
2:  mov     w0, w19
    add     w1, w20, #120
    mov     w2, w21
    adrp    x3, str_set_state
    add     x3, x3, :lo12:str_set_state
    bl      set_row_val
    add     w0, w19, #18
    add     w1, w20, #162
    mov     w2, #200
    adrp    x3, str_set_bt_search
    add     x3, x3, :lo12:str_set_bt_search
    mov     w4, #430
    mov     w5, #1
    bl      set_btn
    add     w0, w19, #18
    add     w1, w20, #206
    adrp    x2, str_set_bt_found
    add     x2, x2, :lo12:str_set_bt_found
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // lista encontrados (bt_scan_table: addr6, classe@8, rssi@12)
    adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    ldr     w22, [x0]
    cmp     w22, #4
    b.le    3f
    mov     w22, #4
3:  cbz     w22, set_bt_none_found
    mov     w0, #0
    str     w0, [sp, #40]
set_bt_row:
    ldr     w0, [sp, #40]
    cmp     w0, w22
    b.ge    set_bt_paired
    mov     w0, #40
    ldr     w1, [sp, #40]
    mul     w0, w1, w0
    add     w0, w0, w20
    add     w0, w0, #228
    str     w0, [sp, #44]           // y
    ldr     w0, [sp, #40]
    mov     w1, #80                 // entrada bt_scan_table
    mul     w0, w0, w1
    adrp    x1, bt_scan_table
    add     x1, x1, :lo12:bt_scan_table
    add     x1, x1, w0, uxtw
    str     x1, [sp, #48]
    // endereco invertido p/ apresentacao
    mov     w0, #0
4:  cmp     w0, #6
    b.ge    5f
    ldr     x1, [sp, #48]
    mov     w2, #5
    sub     w2, w2, w0
    ldrb    w2, [x1, x2]
    adrp    x1, set_bt_addr_tmp
    add     x1, x1, :lo12:set_bt_addr_tmp
    strb    w2, [x1, x0]
    add     w0, w0, #1
    b       4b
5:  adrp    x0, set_bt_addr_tmp
    add     x0, x0, :lo12:set_bt_addr_tmp
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      set_fmt_mac
    add     w0, w19, #18
    ldr     w1, [sp, #44]
    add     w1, w1, #10
    adrp    x2, set_val_buf
    add     x2, x2, :lo12:set_val_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // tipo pela classe maior + sinal
    ldr     x0, [sp, #48]
    ldr     w0, [x0, #8]
    lsr     w0, w0, #8
    and     w0, w0, #31
    adrp    x2, str_bt_tipo_outro
    add     x2, x2, :lo12:str_bt_tipo_outro
    cmp     w0, #1
    b.ne    6f
    adrp    x2, str_bt_tipo_pc
    add     x2, x2, :lo12:str_bt_tipo_pc
    b       7f
6:  cmp     w0, #2
    b.ne    6f
    adrp    x2, str_bt_tipo_tel
    add     x2, x2, :lo12:str_bt_tipo_tel
    b       7f
6:  cmp     w0, #4
    b.ne    7f
    adrp    x2, str_bt_tipo_audio
    add     x2, x2, :lo12:str_bt_tipo_audio
7:  add     w0, w19, #190
    ldr     w1, [sp, #44]
    add     w1, w1, #10
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    ldr     x0, [sp, #48]
    ldr     w0, [x0, #12]
    cbz     w0, 8f
    sxtw    x0, w0
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    add     w0, w19, #290
    ldr     w1, [sp, #44]
    add     w1, w1, #10
    adrp    x2, set_val_buf
    add     x2, x2, :lo12:set_val_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
8:  add     w0, w19, w21
    sub     w0, w0, #150
    ldr     w1, [sp, #44]
    mov     w2, #132
    adrp    x3, str_set_bt_pair
    add     x3, x3, :lo12:str_set_bt_pair
    ldr     w4, [sp, #40]
    add     w4, w4, #440
    mov     w5, #1
    bl      set_btn
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       set_bt_row
set_bt_none_found:
    add     w0, w19, #18
    add     w1, w20, #238
    adrp    x2, str_set_bt_none_found
    add     x2, x2, :lo12:str_set_bt_none_found
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
set_bt_paired:
    add     w0, w19, #18
    add     w1, w20, #396
    adrp    x2, str_set_bt_paired
    add     x2, x2, :lo12:str_set_bt_paired
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    adrp    x0, cfg_bt_paired_n
    add     x0, x0, :lo12:cfg_bt_paired_n
    ldr     w0, [x0]
    cbz     w0, set_bt_no_paired
    mov     w0, #0
    str     w0, [sp, #40]
set_bt_prow:
    ldr     w0, [sp, #40]
    adrp    x1, cfg_bt_paired_n
    add     x1, x1, :lo12:cfg_bt_paired_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    set_bt_done
    cmp     w0, #2
    b.ge    set_bt_done
    mov     w1, #40
    mul     w1, w0, w1
    add     w1, w1, w20
    add     w1, w1, #420
    str     w1, [sp, #44]
    ldr     w0, [sp, #40]
    mov     w1, #6
    mul     w0, w0, w1
    adrp    x1, cfg_bt_paired
    add     x1, x1, :lo12:cfg_bt_paired
    add     x0, x1, w0, uxtw
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      set_fmt_mac
    add     w0, w19, #18
    ldr     w1, [sp, #44]
    add     w1, w1, #10
    adrp    x2, set_val_buf
    add     x2, x2, :lo12:set_val_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, w21
    sub     w0, w0, #150
    ldr     w1, [sp, #44]
    mov     w2, #132
    adrp    x3, str_set_bt_unpair
    add     x3, x3, :lo12:str_set_bt_unpair
    ldr     w4, [sp, #40]
    add     w4, w4, #450
    mov     w5, #0
    bl      set_btn
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       set_bt_prow
set_bt_no_paired:
    add     w0, w19, #18
    add     w1, w20, #426
    adrp    x2, str_set_bt_no_paired
    add     x2, x2, :lo12:str_set_bt_no_paired
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
set_bt_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    b       set_draw_done

// ---- Fontes ----
set_draw_fonts:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w24
    mov     w21, w25
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]
    mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    mov     w3, #430
    bl      set_card
    // dialogo instalar (duplo clique no Gerenciador)
    adrp    x0, set_font_pending
    add     x0, x0, :lo12:set_font_pending
    ldrb    w0, [x0]
    cbz     w0, set_fonts_list
    add     w0, w19, #18
    add     w1, w20, #92
    adrp    x2, str_set_font_install_q
    add     x2, x2, :lo12:str_set_font_install_q
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #18
    add     w1, w20, #120
    adrp    x2, set_font_pending_name
    add     x2, x2, :lo12:set_font_pending_name
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w19, #18
    add     w1, w20, #148
    mov     w2, #120
    adrp    x3, str_set_yes
    add     x3, x3, :lo12:str_set_yes
    mov     w4, #487
    mov     w5, #1
    bl      set_btn
    add     w0, w19, #148
    add     w1, w20, #148
    mov     w2, #120
    adrp    x3, str_set_no
    add     x3, x3, :lo12:str_set_no
    mov     w4, #488
    mov     w5, #0
    bl      set_btn
    b       set_fonts_done
set_fonts_list:
    adrp    x0, font_count
    add     x0, x0, :lo12:font_count
    cbz     x0, set_fonts_no_engine
    bl      font_count
    mov     w22, w0                 // total
    adrp    x0, set_font_first
    add     x0, x0, :lo12:set_font_first
    ldr     w0, [x0]
    cmp     w0, w22
    b.lt    1f
    str     wzr, [x0]
1:  adrp    x0, font_ui_get
    add     x0, x0, :lo12:font_ui_get
    cbz     x0, 2f
    bl      font_ui_get
    b       3f
2:  mov     w0, #0
3:  str     w0, [sp, #40]           // selecionada (interface)
    adrp    x0, set_font_sel
    add     x0, x0, :lo12:set_font_sel
    ldr     w0, [x0]
    cmp     w0, #0
    b.ge    4f
    ldr     w0, [sp, #40]
    adrp    x1, set_font_sel
    add     x1, x1, :lo12:set_font_sel
    str     w0, [x1]
4:  add     w0, w19, #18
    add     w1, w20, #84
    sub     w2, w21, #36
    adrp    x0, set_font_sel
    add     x0, x0, :lo12:set_font_sel
    ldr     w3, [x0]
    adrp    x0, set_font_first
    add     x0, x0, :lo12:set_font_first
    ldr     w4, [x0]
    mov     w5, #7
    add     w0, w19, #18
    bl      font_draw_selector
    // hits das 7 linhas
    mov     w0, #0
    str     w0, [sp, #44]
5:  ldr     w0, [sp, #44]
    cmp     w0, #7
    b.ge    6f
    add     w0, w19, #18
    mov     w1, #34
    ldr     w2, [sp, #44]
    mul     w1, w2, w1
    add     w1, w1, w20
    add     w1, w1, #84
    sub     w2, w21, #36
    mov     w3, #34
    ldr     w4, [sp, #44]
    add     w4, w4, #460
    bl      set_hit
    ldr     w0, [sp, #44]
    add     w0, w0, #1
    str     w0, [sp, #44]
    b       5b
6:  add     w0, w19, #18
    add     w1, w20, #330
    mov     w2, #104
    adrp    x3, str_btn_anterior
    add     x3, x3, :lo12:str_btn_anterior
    mov     w4, #478
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #132
    add     w1, w20, #330
    mov     w2, #92
    adrp    x3, str_btn_proxima
    add     x3, x3, :lo12:str_btn_proxima
    mov     w4, #479
    mov     w5, #0
    bl      set_btn
    // previa da selecionada + tamanho
    add     w0, w19, #18
    add     w1, w20, #376
    adrp    x0, set_font_sel
    add     x0, x0, :lo12:set_font_sel
    ldr     w2, [x0]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    add     w0, w19, #18
    bl      font_draw_preview
    add     w0, w19, #18
    add     w1, w20, #420
    mov     w2, #150
    adrp    x3, str_set_font_use
    add     x3, x3, :lo12:str_set_font_use
    mov     w4, #483
    mov     w5, #1
    bl      set_btn
    add     w0, w19, #178
    add     w1, w20, #420
    mov     w2, #170
    adrp    x3, str_set_font_install
    add     x3, x3, :lo12:str_set_font_install
    mov     w4, #484
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #358
    add     w1, w20, #420
    mov     w2, #132
    adrp    x3, str_set_font_remove
    add     x3, x3, :lo12:str_set_font_remove
    mov     w4, #485
    mov     w5, #0
    bl      set_btn
    // tamanho: 12/15/18
    mov     w0, #0
    str     w0, [sp, #44]
7:  ldr     w0, [sp, #44]
    cmp     w0, #3
    b.ge    set_fonts_done
    mov     w1, #76
    mul     w1, w0, w1
    add     w0, w19, #240
    add     w0, w0, w1
    add     w1, w20, #330
    mov     w2, #66
    adrp    x3, set_font_sizes
    add     x3, x3, :lo12:set_font_sizes
    ldr     w4, [sp, #44]
    ldr     x3, [x3, w4, uxtw #3]
    add     w4, w4, #480
    adrp    x5, cfg_font_size
    add     x5, x5, :lo12:cfg_font_size
    ldr     w5, [x5]
    adrp    x6, set_font_size_vals
    add     x6, x6, :lo12:set_font_size_vals
    ldr     w0, [sp, #44]
    ldr     w6, [x6, w0, uxtw #2]
    cmp     w5, w6
    cset    w5, eq
    mov     w1, #76
    mul     w1, w0, w1
    add     w0, w19, #240
    add     w0, w0, w1
    add     w1, w20, #330
    bl      set_btn
    ldr     w0, [sp, #44]
    add     w0, w0, #1
    str     w0, [sp, #44]
    b       7b
set_fonts_no_engine:
    add     w0, w19, #18
    add     w1, w20, #92
    adrp    x2, str_set_font_no_engine
    add     x2, x2, :lo12:str_set_font_no_engine
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w19, #18
    add     w1, w20, #120
    adrp    x2, str_set_font_builtin
    add     x2, x2, :lo12:str_set_font_builtin
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_small
set_fonts_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    b       set_draw_done

// settings_font_open: x0=caminho .ttf/.otf (Gerenciador)
// Abre Configuracoes > Fontes e pergunta (nao instala).
settings_font_open:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x0, set_font_pending
    add     x0, x0, :lo12:set_font_pending
    mov     x1, x19
    bl      fm_strcpy
    // nome base p/ dialogo
    mov     x0, x19
    mov     x1, x0
1:  ldrb    w2, [x0]
    cbz     w2, 2f
    cmp     w2, #'/'
    b.ne    3f
    add     x1, x0, #1
3:  add     x0, x0, #1
    b       1b
2:  adrp    x0, set_font_pending_name
    add     x0, x0, :lo12:set_font_pending_name
    bl      fm_strcpy
    // familia/estilo se o motor existir
    adrp    x0, font_install_info
    add     x0, x0, :lo12:font_install_info
    cbz     x0, 4f
    sub     sp, sp, #128
    adrp    x0, set_font_pending
    add     x0, x0, :lo12:set_font_pending
    mov     x1, sp
    bl      font_install_info
    cbnz    w0, 5f
    adrp    x0, set_font_pending_name
    add     x0, x0, :lo12:set_font_pending_name
    mov     x1, sp
    bl      fm_strcpy
5:  add     sp, sp, #128
4:  adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    mov     w1, #SET_SEC_FONTS
    str     w1, [x0]
    mov     w0, #APP_SETTINGS
    bl      app_raise
    ldp     x19, x30, [sp], #16
    ret


// ---- Som ----
set_draw_sound:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #300
    bl      set_card
    add     w0, w24, #18
    add     w1, w20, #92
    adrp    x2, str_set_volume
    add     x2, x2, :lo12:str_set_volume
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    bl      sound_get_volume
    str     w0, [sp, #72]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    // acrescentar %
    adrp    x0, set_val_buf
    add     x0, x0, :lo12:set_val_buf
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w2, #'%'
    strb    w2, [x0, x1]
    add     w1, w1, #1
    strb    wzr, [x0, x1]
    mov     x0, x0
    bl      text_width
    add     w1, w24, w25
    sub     w1, w1, #18
    sub     w0, w1, w0
    add     w1, w20, #92
    adrp    x2, set_val_buf
    add     x2, x2, :lo12:set_val_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // slider: pista x+18..x+dw-18, y+128
    add     w0, w24, #18
    adrp    x3, set_vol_x
    add     x3, x3, :lo12:set_vol_x
    str     w0, [x3]
    sub     w2, w25, #36
    adrp    x3, set_vol_w
    add     x3, x3, :lo12:set_vol_w
    str     w2, [x3]
    add     w1, w20, #124
    mov     w3, #28
    mov     w4, #5
    bl      set_hit
    add     w0, w24, #18
    add     w1, w20, #132
    sub     w2, w25, #36
    mov     w3, #10
    mov     w4, #5
    movz    w5, #56520
    movk    w5, #227, lsl #16
    bl      fill_rounded_rect
    ldr     w0, [sp, #72]
    sub     w2, w25, #36
    mul     w2, w2, w0
    mov     w0, #100
    udiv    w2, w2, w0
    str     w2, [sp, #76]
    cbz     w2, 3f
    add     w0, w24, #18
    add     w1, w20, #132
    mov     w3, #10
    mov     w4, #5
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_rounded_rect
3:  ldr     w0, [sp, #76]
    add     w0, w0, w24
    add     w0, w0, #18
    add     w1, w20, #137
    mov     w2, #13
    movz    w3, #7206
    movk    w3, #4, lsl #16
    bl      fill_circle
    ldr     w0, [sp, #76]
    add     w0, w0, w24
    add     w0, w0, #18
    add     w1, w20, #135
    mov     w2, #13
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    ldr     w0, [sp, #76]
    add     w0, w0, w24
    add     w0, w0, #13
    add     w1, w20, #130
    mov     w2, #5
    movz    w3, #62194
    movk    w3, #242, lsl #16
    bl      fill_circle
    add     w0, w24, #18
    add     w1, w20, #124
    sub     w2, w25, #36
    mov     w3, #28
    bl      btn_register
    add     w0, w24, #18
    add     w1, w20, #168
    sub     w2, w25, #36
    bl      set_sep
    adrp    x0, cfg_startup_snd
    add     x0, x0, :lo12:cfg_startup_snd
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #176
    mov     w2, w25
    adrp    x3, str_set_startup
    add     x3, x3, :lo12:str_set_startup
    mov     w5, #6
    bl      set_row_switch
    adrp    x0, cfg_click_snd
    add     x0, x0, :lo12:cfg_click_snd
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #224
    mov     w2, w25
    adrp    x3, str_set_clicks
    add     x3, x3, :lo12:str_set_clicks
    mov     w5, #7
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #288
    mov     w2, #180
    adrp    x3, str_set_test
    add     x3, x3, :lo12:str_set_test
    mov     w4, #8
    mov     w5, #1
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #392
    adrp    x2, str_set_sound_note
    add     x2, x2, :lo12:str_set_sound_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_done

// set_btn_icon_label: w0=x w1=y w2=w x3=rotulo w4=acao w5=icone
set_btn_icon_label:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     w23, w4
    mov     w24, w5
    mov     w3, #36
    mov     w4, w23
    bl      set_hit
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #36
    mov     x4, x22
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, w24
    bl      draw_button2
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_wp_thumb: w0=x w1=y w2=w w3=h w4=id w5=selecionado
// Miniatura de um fundo incluido (gradiente + motivo), com
// anel ambar quando selecionado; clique = acao 60+id.
set_wp_thumb:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4                 // id
    mov     w24, w5                 // selecionado
    add     w4, w23, #60
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    bl      set_hit
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    bl      btn_register
    cbz     w24, 1f
    sub     w0, w19, #3
    sub     w1, w20, #3
    add     w2, w21, #6
    add     w3, w22, #6
    mov     w4, #14
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
1:  adrp    x0, wp_builtin_table
    add     x0, x0, :lo12:wp_builtin_table
    mov     w1, #24
    mul     w1, w23, w1
    add     x0, x0, w1, uxtw
    ldr     w25, [x0, #8]           // disco
    ldr     w26, [x0, #16]          // destaque
    ldr     w5, [x0]                // topo
    ldr     w6, [x0, #4]            // fundo
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #11
    bl      gradient_squircle_rect
    // recortar o motivo a miniatura (colinas/sol nao vazam)
    add     w0, w19, #2
    add     w1, w20, #2
    add     w2, w19, w21
    sub     w2, w2, #2
    add     w3, w20, w22
    sub     w3, w3, #2
    bl      clip_set
    cmp     w23, #1
    b.eq    swt_noite
    cmp     w23, #2
    b.eq    swt_ambar
    cmp     w23, #3
    b.eq    swt_foto
    // Ondas: aneis a direita
    add     w0, w19, w21
    sub     w0, w0, #18
    add     w1, w20, #16
    mov     w2, #15
    mov     w3, w25
    bl      fill_circle
    add     w0, w19, w21
    sub     w0, w0, #18
    add     w1, w20, #16
    mov     w2, #9
    movz    w3, #24176
    movk    w3, #21, lsl #16
    bl      fill_circle
    add     w0, w19, #52
    add     w1, w20, #34
    mov     w2, #3
    mov     w3, w26
    bl      fill_circle
    b       swt_label
swt_noite:
    add     w0, w19, w21
    sub     w0, w0, #22
    add     w1, w20, #18
    mov     w2, #11
    mov     w3, w26
    bl      fill_circle
    add     w0, w19, w21
    sub     w0, w0, #27
    add     w1, w20, #15
    mov     w2, #9
    movz    w3, #10846
    movk    w3, #27, lsl #16
    bl      fill_circle
    add     w0, w19, #18
    add     w1, w20, #14
    mov     w2, #2
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    add     w0, w19, #38
    add     w1, w20, #24
    mov     w2, #1
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    add     w0, w19, #58
    add     w1, w20, #12
    mov     w2, #2
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    b       swt_label
swt_ambar:
    lsr     w0, w21, #1
    add     w0, w19, w0
    add     w1, w20, #30
    mov     w2, #17
    mov     w3, w26
    bl      fill_circle
    lsr     w0, w21, #1
    add     w0, w19, w0
    add     w1, w20, #30
    mov     w2, #13
    movz    w3, #55712
    movk    w3, #255, lsl #16
    bl      fill_circle
    add     w0, w19, #14
    add     w1, w20, w22
    add     w1, w1, #8
    mov     w2, #30
    mov     w3, w25
    bl      fill_circle
    add     w0, w19, w21
    sub     w0, w0, #14
    add     w1, w20, w22
    add     w1, w1, #10
    mov     w2, #34
    movz    w3, #27166
    movk    w3, #185, lsl #16
    bl      fill_circle
    b       swt_label
swt_foto:
    add     w0, w19, w21
    sub     w0, w0, #24
    add     w1, w20, #16
    mov     w2, #9
    mov     w3, w26
    bl      fill_circle
    add     w0, w19, #30
    add     w1, w20, #22
    mov     w2, #26
    mov     w3, #34
    mov     w4, w25
    bl      fill_tri_up
    add     w0, w19, w21
    sub     w0, w0, #34
    add     w1, w20, #28
    mov     w2, #30
    mov     w3, #30
    movz    w4, #31311
    movk    w4, #30, lsl #16
    bl      fill_tri_up
swt_label:
    // repor o recorte do conteudo da janela
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w0, [x0]
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    adrp    x2, win_content_w
    add     x2, x2, :lo12:win_content_w
    ldr     w2, [x2]
    add     w2, w2, w0
    adrp    x3, win_content_h
    add     x3, x3, :lo12:win_content_h
    ldr     w3, [x3]
    add     w3, w3, w1
    bl      clip_set
    // hover: clarear
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    bl      set_hover
    cbz     w0, 1f
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #11
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #36
    bl      blend_squircle_rect
1:  mov     w0, w23
    bl      wp_builtin_name
    str     x0, [sp, #72]
    add     w0, w19, #9
    add     w1, w20, w22
    sub     w1, w1, #17
    ldr     x2, [sp, #72]
    movz    w3, #7206
    movk    w3, #4, lsl #16
    bl      draw_text_small
    add     w0, w19, #8
    add     w1, w20, w22
    sub     w1, w1, #18
    ldr     x2, [sp, #72]
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_small
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---- Aparencia ----
set_draw_look:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #392
    bl      set_card
    add     w0, w24, #18
    add     w1, w20, #90
    adrp    x2, str_set_theme
    add     x2, x2, :lo12:str_set_theme
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // tres botoes de tema
    adrp    x0, cfg_theme
    add     x0, x0, :lo12:cfg_theme
    ldr     w26, [x0]
    add     w0, w24, #18
    add     w1, w20, #114
    mov     w2, #130
    adrp    x3, str_set_theme0
    add     x3, x3, :lo12:str_set_theme0
    mov     w4, #11
    cmp     w26, #0
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #160
    add     w1, w20, #114
    mov     w2, #130
    adrp    x3, str_set_theme1
    add     x3, x3, :lo12:str_set_theme1
    mov     w4, #12
    cmp     w26, #1
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #302
    add     w1, w20, #114
    mov     w2, #130
    adrp    x3, str_set_theme2
    add     x3, x3, :lo12:str_set_theme2
    mov     w4, #13
    cmp     w26, #2
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #160
    sub     w2, w25, #36
    bl      set_sep
    // plano de fundo: rotulo + atual a direita
    add     w0, w24, #18
    add     w1, w20, #168
    adrp    x2, str_set_wallpaper
    add     x2, x2, :lo12:str_set_wallpaper
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    bl      set_wp_current_name      // x0 = nome atual
    str     x0, [sp, #64]
    bl      text_width
    add     w1, w24, w25
    sub     w1, w1, #18
    sub     w0, w1, w0
    add     w1, w20, #170
    ldr     x2, [sp, #64]
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    // miniaturas dos fundos incluidos (4)
    sub     w26, w25, #66           // dw - margens - espacos
    lsr     w26, w26, #2            // largura de cada miniatura
    str     w26, [sp, #72]
    mov     w26, #0                 // i
1:  cmp     w26, #4
    b.ge    2f
    ldr     w0, [sp, #72]
    add     w0, w0, #10
    mul     w0, w26, w0
    add     w0, w0, w24
    add     w0, w0, #18             // x
    add     w1, w20, #192           // y
    ldr     w2, [sp, #72]
    mov     w3, #60
    mov     w4, w26
    adrp    x5, wp_kind
    add     x5, x5, :lo12:wp_kind
    ldr     w5, [x5]
    cmp     w5, #1
    b.ne    3f
    adrp    x5, wp_builtin
    add     x5, x5, :lo12:wp_builtin
    ldr     w5, [x5]
    cmp     w5, w26
    cset    w5, eq
    b       4f
3:  mov     w5, #0
4:  str     w26, [sp, #76]
    bl      set_wp_thumb
    ldr     w26, [sp, #76]
    add     w26, w26, #1
    b       1b
2:  // escolher imagem dos arquivos / voltar ao padrao
    add     w0, w24, #18
    add     w1, w20, #262
    mov     w2, #240
    adrp    x3, str_set_wp_choose
    add     x3, x3, :lo12:str_set_wp_choose
    mov     w4, #64
    mov     w5, #23                 // icone imagem
    bl      set_btn_icon_label
    add     w0, w24, #268
    add     w1, w20, #262
    mov     w2, #190
    adrp    x3, str_set_wp_default
    add     x3, x3, :lo12:str_set_wp_default
    mov     w4, #65
    adrp    x5, wp_kind
    add     x5, x5, :lo12:wp_kind
    ldr     w5, [x5]
    cmp     w5, #0
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #306
    sub     w2, w25, #36
    bl      set_sep
    adrp    x0, cfg_dock_mag
    add     x0, x0, :lo12:cfg_dock_mag
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #312
    mov     w2, w25
    adrp    x3, str_set_mag
    add     x3, x3, :lo12:str_set_mag
    mov     w5, #9
    bl      set_row_switch
    adrp    x0, cfg_dock_labels
    add     x0, x0, :lo12:cfg_dock_labels
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #356
    mov     w2, w25
    adrp    x3, str_set_labels
    add     x3, x3, :lo12:str_set_labels
    mov     w5, #10
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #412
    mov     w2, #300
    adrp    x3, str_set_font_row
    add     x3, x3, :lo12:str_set_font_row
    mov     w4, #486
    mov     w5, #0
    bl      set_btn
    add     w0, w24, #330
    add     w1, w20, #424
    adrp    x2, cfg_font_name
    add     x2, x2, :lo12:cfg_font_name
    ldrb    w0, [x2]
    cbnz    w0, 1f
    adrp    x2, str_set_font_default
    add     x2, x2, :lo12:str_set_font_default
1:  add     w0, w24, #330
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_done

// set_wp_current_name: -> x0 nome do fundo atual
// (padrao / nome do incluido / nome base do arquivo)
set_wp_current_name:
    adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    adrp    x0, str_set_wp_padrao
    add     x0, x0, :lo12:str_set_wp_padrao
    ret
1:  adrp    x0, wp_builtin
    add     x0, x0, :lo12:wp_builtin
    ldr     w0, [x0]
    b       wp_builtin_name
2:  adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    mov     x1, x0                  // ultimo '/' + 1
    mov     w2, #0
3:  ldrb    w3, [x0, x2]
    cbz     w3, 4f
    cmp     w3, #'/'
    b.ne    5f
    add     x1, x0, x2
    add     x1, x1, #1
5:  add     w2, w2, #1
    b       3b
4:  mov     x0, x1
    ret

// ---- Data e hora ----
// linha - valor + : w0=x w1=y w2=w x3=rotulo x4=valor w5=acao-
set_row_pm:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     x23, x4
    mov     w24, w5
    add     w0, w19, #18
    add     w1, w20, #13
    mov     x2, x22
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, w21
    sub     w0, w0, #190
    add     w1, w20, #4
    mov     w2, #44
    mov     w3, #12
    mov     w4, w24
    bl      set_btn_icon
    // campo centrado entre os botoes - e + (respiro 6):
    // botoes terminam/comecam em dw-146 e dw-62; centro dw-104
    add     w0, w19, w21
    sub     w0, w0, #140
    add     w1, w20, #4
    mov     w2, #72
    mov     w3, #36
    mov     w4, #10
    movz    w5, #61154
    movk    w5, #242, lsl #16
    bl      fill_squircle_rect
    mov     x0, x23
    bl      text_width
    add     w1, w19, w21
    sub     w1, w1, #104
    lsr     w0, w0, #1
    sub     w0, w1, w0
    add     w1, w20, #13
    mov     x2, x23
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, w21
    sub     w0, w0, #62
    add     w1, w20, #4
    mov     w2, #44
    mov     w3, #11
    add     w4, w24, #1
    bl      set_btn_icon
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

set_draw_time:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #330
    bl      set_card
    bl      cal_today               // w0 ano w1 mes w2 dia
    str     w0, [sp, #64]
    str     w1, [sp, #68]
    str     w2, [sp, #72]
    // data atual formatada AAAA-MM-DD (simples, com fmt_dec)
    ldr     w0, [sp, #64]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #84
    mov     w2, w25
    adrp    x3, str_set_year
    add     x3, x3, :lo12:str_set_year
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    mov     w5, #24
    bl      set_row_pm
    ldr     w0, [sp, #68]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #132
    mov     w2, w25
    adrp    x3, str_set_month
    add     x3, x3, :lo12:str_set_month
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    mov     w5, #22
    bl      set_row_pm
    ldr     w0, [sp, #72]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #180
    mov     w2, w25
    adrp    x3, str_set_day
    add     x3, x3, :lo12:str_set_day
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    mov     w5, #20
    bl      set_row_pm
    add     w0, w24, #18
    add     w1, w20, #232
    sub     w2, w25, #36
    bl      set_sep
    // hora atual
    bl      uptime_seconds
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x1, [x1]
    add     x0, x0, x1
    movz    x1, #20864
    movk    x1, #1, lsl #16
    udiv    x2, x0, x1
    msub    x0, x2, x1, x0
    mov     x1, #3600
    udiv    x2, x0, x1
    str     w2, [sp, #64]
    msub    x0, x2, x1, x0
    mov     x1, #60
    udiv    x2, x0, x1
    str     w2, [sp, #68]
    ldr     w0, [sp, #64]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #240
    mov     w2, w25
    adrp    x3, str_set_hour
    add     x3, x3, :lo12:str_set_hour
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    mov     w5, #26
    bl      set_row_pm
    ldr     w0, [sp, #68]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #288
    mov     w2, w25
    adrp    x3, str_set_min
    add     x3, x3, :lo12:str_set_min
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    mov     w5, #28
    bl      set_row_pm
    // formato 12h/24h (toggle pilula via botao)
    add     w0, w24, #18
    add     w1, w20, #346
    adrp    x2, str_set_hora_fmt
    add     x2, x2, :lo12:str_set_hora_fmt
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w24, w25
    sub     w0, w0, #150
    add     w1, w20, #338
    mov     w2, #132
    adrp    x0, cfg_hora12
    add     x0, x0, :lo12:cfg_hora12
    ldr     w0, [x0]
    adrp    x3, str_fmt_24
    add     x3, x3, :lo12:str_fmt_24
    cbz     w0, 1f
    adrp    x3, str_fmt_12
    add     x3, x3, :lo12:str_fmt_12
1:  mov     w4, #34
    mov     w5, #1
    add     w0, w24, w25
    sub     w0, w0, #150
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #422
    adrp    x2, str_set_time_note
    add     x2, x2, :lo12:str_set_time_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_done

// ---- Armazenamento ----
set_draw_store:
    // usado/livre vem de files_refresh (fs_space_info)
    mov     w0, w24
    add     w1, w20, #70
    mov     w2, w25
    mov     w3, #368
    bl      set_card
    adrp    x0, fm_ok
    add     x0, x0, :lo12:fm_ok
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x4, str_set_store_ok
    add     x4, x4, :lo12:str_set_store_ok
    b       2f
1:  adrp    x4, str_set_store_none
    add     x4, x4, :lo12:str_set_store_none
2:  mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    adrp    x3, str_set_piosfs
    add     x3, x3, :lo12:str_set_piosfs
    bl      set_row_val
    adrp    x0, fm_used_kb
    add     x0, x0, :lo12:fm_used_kb
    ldr     x0, [x0]                // u64 (area em GB)
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_size_kb
    mov     w0, w24
    add     w1, w20, #102
    mov     w2, w25
    adrp    x3, str_set_used
    add     x3, x3, :lo12:str_set_used
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    bl      set_row_val
    adrp    x0, fm_free_kb
    add     x0, x0, :lo12:fm_free_kb
    ldr     x0, [x0]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_size_kb
    mov     w0, w24
    add     w1, w20, #128
    mov     w2, w25
    adrp    x3, str_set_free
    add     x3, x3, :lo12:str_set_free
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #156
    sub     w2, w25, #36
    mov     w3, #14
    mov     w4, #7
    movz    w5, #56520
    movk    w5, #227, lsl #16
    bl      fill_rounded_rect
    adrp    x0, fm_used_kb
    add     x0, x0, :lo12:fm_used_kb
    ldr     x0, [x0]
    adrp    x1, fm_free_kb
    add     x1, x1, :lo12:fm_free_kb
    ldr     x1, [x1]
    add     x2, x0, x1
    cbz     x2, 3f
    sub     w3, w25, #36
    mul     x3, x3, x0
    udiv    x2, x3, x2
    cbz     w2, 3f
    add     w0, w24, #18
    add     w1, w20, #156
    mov     w3, #14
    mov     w4, #7
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_rounded_rect
3:  adrp    x0, set_fs_stats
    add     x0, x0, :lo12:set_fs_stats
    bl      fs_stats
    adrp    x0, set_fs_stats
    add     x0, x0, :lo12:set_fs_stats
    ldr     w0, [x0]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #178
    mov     w2, w25
    adrp    x3, str_set_files_n
    add     x3, x3, :lo12:str_set_files_n
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    bl      set_row_val
    bl      trash_count_cached
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #204
    mov     w2, w25
    adrp    x3, str_set_trash_n
    add     x3, x3, :lo12:str_set_trash_n
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    bl      set_row_val
    // categorias reais (bytes -> KB formatado)
    mov     w26, #0
1:  cmp     w26, #5
    b.ge    2f
    adrp    x0, set_fs_stats
    add     x0, x0, :lo12:set_fs_stats
    mov     w1, #16                 // categorias u64 @16..
    add     w1, w1, w26, lsl #3
    ldr     x0, [x0, x1]
    lsr     x0, x0, #10
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      fmt_size_kb
    mov     w0, w24
    mov     w1, #26
    mul     w1, w26, w1
    add     w1, w1, w20
    add     w1, w1, #230
    mov     w2, w25
    adrp    x3, set_cat_names
    add     x3, x3, :lo12:set_cat_names
    ldr     x3, [x3, w26, uxtw #3]
    adrp    x4, set_val_buf
    add     x4, x4, :lo12:set_val_buf
    bl      set_row_val
    add     w26, w26, #1
    b       1b
2:  add     w0, w24, #18
    add     w1, w20, #372
    mov     w2, #190
    adrp    x3, str_set_open_files
    add     x3, x3, :lo12:str_set_open_files
    mov     w4, #30
    mov     w5, #1
    bl      set_btn
    add     w0, w24, #224
    add     w1, w20, #372
    mov     w2, #190
    adrp    x3, str_set_open_trash
    add     x3, x3, :lo12:str_set_open_trash
    mov     w4, #31
    mov     w5, #0
    bl      set_btn
    b       set_draw_done

// ---- Aplicativos (fabrica .pia + utilizador) ----
// Lista paginada (7 por pagina): os 19 de fabrica sempre
// (instalados ou nao, com Instalar/Desinstalar; protegidos
// sem desinstalar) e depois os do utilizador. Rodape com
// Anterior/Proxima e «Restaurar aplicativos padrao».
// A lista vem da cache pia_wm_list (sem reler o disco a
// cada redesenho); acoes refrescam cache/gaveta/dock.
.equ SET_APPS_POR_PAGINA, 7
.equ SET_APPS_FABRICA, 19  // ids 0..18 (18=Navegador)

// set_apps_user_count: -> w0=apps do utilizador na cache
set_apps_user_count:
    mov     w0, #0
    mov     w1, #0
1:  adrp    x2, pia_wm_count
    add     x2, x2, :lo12:pia_wm_count
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    9f
    mov     w2, #96
    mul     w2, w1, w2
    adrp    x3, pia_wm_list
    add     x3, x3, :lo12:pia_wm_list
    ldr     w2, [x3, w2, uxtw]
    // origem em +72: reler com offset
    mov     w2, #96
    mul     w2, w1, w2
    add     w2, w2, #72
    adrp    x3, pia_wm_list
    add     x3, x3, :lo12:pia_wm_list
    ldr     w2, [x3, w2, uxtw]
    cbnz    w2, 2f
    add     w0, w0, #1
2:  add     w1, w1, #1
    b       1b
9:  ret

// set_apps_total: -> w0=linhas (19 fabrica + utilizador)
set_apps_total:
    stp     x29, x30, [sp, #-16]!
    bl      set_apps_user_count
    add     w0, w0, #SET_APPS_FABRICA
    ldp     x29, x30, [sp], #16
    ret

// set_apps_user_entry: w0=n do utilizador -> x0=entrada/0,
// w1=indice na cache
set_apps_user_entry:
    mov     w1, #0                 // indice cache
    mov     w2, #0                 // contados
1:  adrp    x3, pia_wm_count
    add     x3, x3, :lo12:pia_wm_count
    ldr     w3, [x3]
    cmp     w1, w3
    b.ge    9f
    mov     w3, #96
    mul     w3, w1, w3
    adrp    x4, pia_wm_list
    add     x4, x4, :lo12:pia_wm_list
    add     x4, x4, w3, uxtw
    ldr     w3, [x4, #72]
    cbnz    w3, 2f
    cmp     w2, w0
    b.eq    8f
    add     w2, w2, #1
2:  add     w1, w1, #1
    b       1b
8:  mov     x0, x4
    ret
9:  mov     x0, #0
    mov     w1, #-1
    ret

set_draw_apps:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #80]
    mov     w19, w24                // dx
    mov     w20, w25                // dw
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w21, [x0]               // cy
    mov     w0, w19
    add     w1, w21, #76
    mov     w2, w20
    mov     w3, #380
    bl      set_card
    bl      set_apps_total
    mov     w22, w0                 // total linhas
    // pagina valida
    add     w0, w22, #(SET_APPS_POR_PAGINA-1)
    mov     w1, #SET_APPS_POR_PAGINA
    udiv    w23, w0, w1             // paginas
    cmp     w23, #1
    b.ge    1f
    mov     w23, #1
1:  adrp    x0, set_apps_page
    add     x0, x0, :lo12:set_apps_page
    ldr     w24, [x0]
    cmp     w24, w23
    b.lt    1f
    sub     w24, w23, #1
    adrp    x0, set_apps_page
    add     x0, x0, :lo12:set_apps_page
    str     w24, [x0]
1:  cmp     w24, #0
    b.ge    1f
    mov     w24, #0
    adrp    x0, set_apps_page
    add     x0, x0, :lo12:set_apps_page
    str     w24, [x0]
1:  mov     w25, #0                 // linha na pagina
set_apps_row_loop:
    cmp     w25, #SET_APPS_POR_PAGINA
    b.ge    set_apps_footer
    mov     w0, #SET_APPS_POR_PAGINA
    mul     w26, w24, w0
    add     w26, w26, w25           // linha global
    cmp     w26, w22
    b.ge    set_apps_footer
    mov     w0, #42
    mul     w0, w25, w0
    add     w0, w0, w21
    add     w0, w0, #90
    str     w0, [sp, #64]           // y da linha
    cmp     w26, #SET_APPS_FABRICA
    b.ge    set_apps_row_user
    // --- fabrica: id = linha ---
    mov     w0, w26
    add     w1, w19, #18
    ldr     w2, [sp, #64]
    mov     w3, #32
    mov     w4, #26
    mov     w5, #0
    mov     w6, #0
    mov     w7, #0
    mov     w8, #0
    bl      draw_app_icon_ex
    mov     w0, w26
    bl      app_title_ptr
    mov     x2, x0
    add     w0, w19, #62
    ldr     w1, [sp, #64]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    mov     w0, w26
    bl      pia_factory_entry
    ldr     w0, [x0, #24]           // flags
    str     w0, [sp, #68]
    mov     w0, w26
    bl      pia_wm_factory_entry
    str     x0, [sp, #72]           // entrada ou 0
    add     w0, w19, #62
    ldr     w1, [sp, #64]
    add     w1, w1, #19
    ldr     x0, [sp, #72]
    cbz     x0, 1f
    ldr     w2, [sp, #68]
    tst     w2, #1
    b.ne    2f
    tst     w2, #2
    b.ne    3f
    adrp    x2, str_apps_fabrica_pia
    add     x2, x2, :lo12:str_apps_fabrica_pia
    b       4f
2:  adrp    x2, str_apps_protegido
    add     x2, x2, :lo12:str_apps_protegido
    b       4f
3:  adrp    x2, str_apps_fabrica_interno
    add     x2, x2, :lo12:str_apps_fabrica_interno
    b       4f
1:  adrp    x2, str_apps_nao_instalado
    add     x2, x2, :lo12:str_apps_nao_instalado
4:  mov     w0, w0
    add     w0, w19, #62
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    ldr     x0, [sp, #72]
    cbz     x0, set_apps_btn_install
    // Abrir
    add     w0, w19, w20
    sub     w0, w0, #252
    ldr     w1, [sp, #64]
    mov     w2, #92
    adrp    x3, str_btn_open_app
    add     x3, x3, :lo12:str_btn_open_app
    add     w4, w26, #100
    mov     w5, #1
    bl      set_btn
    ldr     w0, [sp, #68]
    tst     w0, #1
    b.ne    set_apps_btn_protegido
    add     w0, w19, w20
    sub     w0, w0, #150
    ldr     w1, [sp, #64]
    mov     w2, #132
    adrp    x3, str_btn_uninstall
    add     x3, x3, :lo12:str_btn_uninstall
    add     w4, w26, #200
    mov     w5, #0
    bl      set_btn
    b       set_apps_row_next
set_apps_btn_protegido:
    add     w0, w19, w20
    sub     w0, w0, #150
    ldr     w1, [sp, #64]
    mov     w2, #132
    adrp    x3, str_btn_protegido
    add     x3, x3, :lo12:str_btn_protegido
    mov     w4, #399                // sem acao
    mov     w5, #0
    bl      set_btn
    b       set_apps_row_next
set_apps_btn_install:
    adrp    x0, set_restore_mode
    add     x0, x0, :lo12:set_restore_mode
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, set_restore_mask
    add     x0, x0, :lo12:set_restore_mask
    ldr     w0, [x0]
    mov     w1, #1
    lsl     w1, w1, w26
    tst     w0, w1
    adrp    x3, str_check_off
    add     x3, x3, :lo12:str_check_off
    b.eq    2f
    adrp    x3, str_check_on
    add     x3, x3, :lo12:str_check_on
2:  add     w0, w19, w20
    sub     w0, w0, #150
    ldr     w1, [sp, #64]
    mov     w2, #132
    add     w4, w26, #320
    mov     w5, #0
    bl      set_btn
    b       set_apps_row_next
1:  add     w0, w19, w20
    sub     w0, w0, #150
    ldr     w1, [sp, #64]
    mov     w2, #132
    adrp    x3, str_btn_install
    add     x3, x3, :lo12:str_btn_install
    add     w4, w26, #200
    mov     w5, #1
    bl      set_btn
    b       set_apps_row_next
set_apps_row_user:
    sub     w0, w26, #SET_APPS_FABRICA
    bl      set_apps_user_entry
    cbz     x0, set_apps_footer
    str     w1, [sp, #68]           // indice na cache
    add     w0, w19, #18
    ldr     w1, [sp, #64]
    mov     w2, #9
    bl      fm_type_icon
    ldr     w0, [sp, #68]
    add     w1, w19, #20
    ldr     w2, [sp, #64]
    add     w2, w2, #2
    mov     w3, #28
    bl      pia_wm_draw_list_icon
    ldr     w0, [sp, #68]
    bl      pia_wm_label
    mov     x2, x0
    add     w0, w19, #62
    ldr     w1, [sp, #64]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #62
    ldr     w1, [sp, #64]
    add     w1, w1, #19
    adrp    x2, str_apps_utilizador
    add     x2, x2, :lo12:str_apps_utilizador
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w19, w20
    sub     w0, w0, #252
    ldr     w1, [sp, #64]
    mov     w2, #92
    adrp    x3, str_btn_open_app
    add     x3, x3, :lo12:str_btn_open_app
    add     w4, w26, #100
    mov     w5, #1
    bl      set_btn
    add     w0, w19, w20
    sub     w0, w0, #150
    ldr     w1, [sp, #64]
    mov     w2, #132
    adrp    x3, str_btn_uninstall
    add     x3, x3, :lo12:str_btn_uninstall
    add     w4, w26, #200
    mov     w5, #0
    bl      set_btn
set_apps_row_next:
    add     w25, w25, #1
    b       set_apps_row_loop
set_apps_footer:
    // < | Pagina x/y | > | Restaurar padrao
    // setas iguais e menores (44 px), indicador entre elas
    add     w0, w19, #18
    add     w1, w21, #404
    mov     w2, #44
    adrp    x3, str_btn_anterior
    add     x3, x3, :lo12:str_btn_anterior
    mov     w4, #300
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #126
    add     w1, w21, #404
    mov     w2, #44
    adrp    x3, str_btn_proxima
    add     x3, x3, :lo12:str_btn_proxima
    mov     w4, #301
    mov     w5, #0
    bl      set_btn
    add     w0, w19, w20
    sub     w0, w0, #238
    add     w1, w21, #404
    mov     w2, #220
    adrp    x3, str_btn_restaurar
    add     x3, x3, :lo12:str_btn_restaurar
    mov     w4, #302
    mov     w5, #1
    bl      set_btn
    // "Pagina x/y" centrado entre as setas (zona 70..118)
    sub     sp, sp, #32
    mov     w0, #0
    add     w24, w24, #1
    add     w24, w24, #'0'
    strb    w24, [sp, w0, uxtw]
    add     w0, w0, #1
    mov     w1, #'/'
    strb    w1, [sp, w0, uxtw]
    add     w0, w0, #1
    add     w23, w23, #'0'
    strb    w23, [sp, w0, uxtw]
    add     w0, w0, #1
    strb    wzr, [sp, w0, uxtw]
    mov     x0, sp
    bl      text_width
    add     w1, w19, #70            // inicio da zona livre
    add     w2, w19, #118           // fim da zona livre
    sub     w2, w2, w1
    sub     w2, w2, w0
    asr     w2, w2, #1
    add     w0, w1, w2
    add     w1, w21, #414
    mov     x2, sp
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     sp, sp, #32
    adrp    x0, set_restore_mode
    add     x0, x0, :lo12:set_restore_mode
    ldr     w0, [x0]
    cbz     w0, 1f
    add     w0, w19, #18
    add     w1, w21, #448
    mov     w2, #190
    adrp    x3, str_btn_restore_sel
    add     x3, x3, :lo12:str_btn_restore_sel
    mov     w4, #303
    mov     w5, #1
    bl      set_btn
    add     w0, w19, #218
    add     w1, w21, #448
    mov     w2, #130
    adrp    x3, str_btn_restore_all
    add     x3, x3, :lo12:str_btn_restore_all
    mov     w4, #304
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #358
    add     w1, w21, #448
    mov     w2, #100
    adrp    x3, str_btn_back2
    add     x3, x3, :lo12:str_btn_back2
    mov     w4, #305
    mov     w5, #0
    bl      set_btn
1:  adrp    x0, set_uninstall_pending
    add     x0, x0, :lo12:set_uninstall_pending
    ldr     w0, [x0]
    cbz     w0, 2f
    add     w0, w19, #90
    add     w1, w21, #190
    sub     w2, w20, #180
    mov     w3, #130
    bl      set_card
    add     w0, w19, #114
    add     w1, w21, #214
    adrp    x2, str_confirm_uninstall
    add     x2, x2, :lo12:str_confirm_uninstall
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #114
    add     w1, w21, #246
    adrp    x2, str_confirm_uninstall2
    add     x2, x2, :lo12:str_confirm_uninstall2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w19, #114
    add     w1, w21, #276
    mov     w2, #110
    adrp    x3, str_btn_desinstalar_conf
    add     x3, x3, :lo12:str_btn_desinstalar_conf
    mov     w4, #310
    mov     w5, #1
    bl      set_btn
    add     w0, w19, #234
    add     w1, w21, #276
    mov     w2, #110
    adrp    x3, str_btn_cancelar_conf
    add     x3, x3, :lo12:str_btn_cancelar_conf
    mov     w4, #311
    mov     w5, #0
    bl      set_btn
2:  ldr     x30, [sp, #80]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    b       set_draw_done

// set_apps_row_name: w0=linha -> x0=nome UTF-8 ou 0
set_apps_row_name:
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #SET_APPS_FABRICA
    b.ge    1f
    bl      pia_factory_entry
    cbz     x0, 9f
    ldr     x0, [x0]
    b       8f
1:  sub     w0, w0, #SET_APPS_FABRICA
    bl      set_apps_user_entry
    // x0 = entrada (nome em +0) ou 0
8:  ldp     x19, x30, [sp], #16
    ret
9:  mov     x0, #0
    b       8b

// set_open_app: w0=linha; abre (fabrica interno/.pia ou
// utilizador) pela janela do sistema
set_open_app:
    stp     x19, x30, [sp, #-16]!
    bl      set_apps_row_name
    cbz     x0, 9f
    bl      pia_wm_open_by_name
    cbnz    w0, 8f
    adrp    x0, str_apps_opened
    add     x0, x0, :lo12:str_apps_opened
    bl      set_set_status
    b       9f
8:  adrp    x0, str_apps_open_err
    add     x0, x0, :lo12:str_apps_open_err
    bl      set_set_status
9:  ldp     x19, x30, [sp], #16
    ret

// set_install_uninstall_app: w0=linha. Fabrica nao
// instalada instala; instalada/utilizador desinstala
// (fechando a janela primeiro). Protegido recusa.
set_install_uninstall_app:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0                 // linha
    cmp     w19, #SET_APPS_FABRICA
    b.ge    set_iu_user
    mov     w0, w19
    bl      pia_wm_factory_entry
    cbnz    x0, set_iu_uninstall
    mov     w0, w19
    bl      pia_factory_install_one
    cbnz    w0, 8f
    bl      pia_wm_refresh
    bl      dock_rebuild
    adrp    x0, str_apps_installed
    add     x0, x0, :lo12:str_apps_installed
    bl      set_set_status
    b       9f
set_iu_user:
    sub     w0, w19, #SET_APPS_FABRICA
    bl      set_apps_user_entry
    cbz     x0, 9f
set_iu_uninstall:
    mov     w0, w19
    bl      set_apps_row_name
    cbz     x0, 9f
    mov     x20, x0                 // nome
    // fechar se estiver aberto (janela .pia ou interna)
    mov     x0, x20
    bl      pia_find_running
    cmp     w0, #0
    b.lt    1f
    bl      pia_slot_window_id
    cmp     w0, #0
    b.lt    1f
    mov     w1, #1
    bl      pia_wm_close_window
1:  cmp     w19, #SET_APPS_FABRICA
    b.ge    2f
    mov     w0, w19
    bl      app_is_open
    cbz     w0, 2f
    mov     w0, w19
    bl      app_close
2:  mov     x0, x20
    bl      pia_uninstall
    cbnz    w0, 8f
    bl      pia_wm_refresh
    bl      dock_rebuild
    adrp    x0, str_apps_uninstalled
    add     x0, x0, :lo12:str_apps_uninstalled
    bl      set_set_status
    b       9f
8:  cmp     w0, #-13
    b.ne    7f
    adrp    x0, str_apps_protegido_err
    add     x0, x0, :lo12:str_apps_protegido_err
    bl      set_set_status
    b       9f
7:  adrp    x0, str_apps_uninstall_err
    add     x0, x0, :lo12:str_apps_uninstall_err
    bl      set_set_status
9:  ldp     x19, x20, [sp], #48
    ret

// set_restore_factory: Restaurar aplicativos padrao
set_restore_factory:
    stp     x19, x30, [sp, #-16]!
    bl      pia_factory_restore
    mov     w19, w0
    bl      pia_wm_refresh
    bl      dock_rebuild
    cmp     w19, #0
    b.lt    8f
    adrp    x0, str_apps_restored
    add     x0, x0, :lo12:str_apps_restored
    bl      set_set_status
    b       9f
8:  adrp    x0, str_apps_restore_err
    add     x0, x0, :lo12:str_apps_restore_err
    bl      set_set_status
9:  ldp     x19, x30, [sp], #16
    ret


// ---- Sobre ----
set_draw_about:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #400
    bl      set_card
    // engrenagem grande: icone SSAA 84 squircle raio 19
    mov     w0, #APP_SETTINGS
    add     w1, w24, #18
    add     w2, w20, #94
    mov     w3, #84
    mov     w4, #84
    mov     w5, #0
    mov     w6, #0
    movz    w7, #31370
    movk    w7, #95, lsl #16
    movz    w8, #19026
    movk    w8, #51, lsl #16
    bl      draw_app_icon_ex
    add     w0, w24, #120
    add     w1, w20, #100
    adrp    x2, str_set_about_name
    add     x2, x2, :lo12:str_set_about_name
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_title
    add     w0, w24, #120
    add     w1, w20, #132
    adrp    x2, str_set_about_ver
    add     x2, x2, :lo12:str_set_about_ver
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    bl      hal_board_name          // placa detetada (hal.S)
    mov     x4, x0
    mov     w0, w24
    add     w1, w20, #206
    mov     w2, w25
    adrp    x3, str_set_cpu
    add     x3, x3, :lo12:str_set_cpu
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #238
    mov     w2, w25
    adrp    x3, str_set_arch
    add     x3, x3, :lo12:str_set_arch
    adrp    x4, str_set_arch_v
    add     x4, x4, :lo12:str_set_arch_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #270
    mov     w2, w25
    adrp    x3, str_set_ram
    add     x3, x3, :lo12:str_set_ram
    adrp    x4, str_set_ram_v
    add     x4, x4, :lo12:str_set_ram_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #302
    mov     w2, w25
    adrp    x3, str_set_apps
    add     x3, x3, :lo12:str_set_apps
    adrp    x4, str_set_apps_v
    add     x4, x4, :lo12:str_set_apps_v
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #338
    adrp    x2, str_set_creator
    add     x2, x2, :lo12:str_set_creator
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w24, #18
    add     w1, w20, #364
    adrp    x2, str_set_license1
    add     x2, x2, :lo12:str_set_license1
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #384
    adrp    x2, str_set_license2
    add     x2, x2, :lo12:str_set_license2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #404
    adrp    x2, str_set_license3
    add     x2, x2, :lo12:str_set_license3
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #424
    adrp    x2, str_set_credits
    add     x2, x2, :lo12:str_set_credits
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_done

// ---------- acoes ----------
set_set_status: // x0=str (status so na seccao atual)
    adrp    x1, set_status
    add     x1, x1, :lo12:set_status
    str     x0, [x1]
    adrp    x1, set_section
    add     x1, x1, :lo12:set_section
    ldr     w1, [x1]
    adrp    x2, set_status_section
    add     x2, x2, :lo12:set_status_section
    str     w1, [x2]
    ret

// alternar variavel word em x0 -> w0 novo valor
set_toggle_var:
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    mov     w0, w1
    ret

// set_action_new: w19=acao >=400 (rede/bt/fontes)
set_action_new:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w20, w19
    cmp     w20, #420
    b.eq    san_apply_lan
    cmp     w20, #421
    b.eq    san_apply_wifi
    cmp     w20, #430
    b.eq    san_bt_search
    cmp     w20, #440
    b.lt    san_field
    cmp     w20, #444
    b.le    san_bt_pair
    cmp     w20, #450
    b.lt    san_done
    cmp     w20, #451
    b.le    san_bt_unpair
    cmp     w20, #460
    b.lt    san_done
    cmp     w20, #466
    b.le    san_font_row
    cmp     w20, #478
    b.eq    san_font_prev
    cmp     w20, #479
    b.eq    san_font_next
    cmp     w20, #480
    b.lt    san_done
    cmp     w20, #482
    b.le    san_font_size
    cmp     w20, #483
    b.eq    san_font_use
    cmp     w20, #484
    b.eq    san_font_install_btn
    cmp     w20, #485
    b.eq    san_font_remove
    cmp     w20, #486
    b.eq    san_font_section
    cmp     w20, #487
    b.eq    san_font_install_yes
    cmp     w20, #488
    b.eq    san_font_install_no
    cmp     w20, #490
    b.eq    san_ssh_toggle
    cmp     w20, #491
    b.eq    san_ssh_field
    cmp     w20, #492
    b.eq    san_ssh_apply
    cmp     w20, #500
    b.eq    san_wifi_refresh
    cmp     w20, #501
    b.lt    san_done
    cmp     w20, #505
    b.le    san_wifi_select
    cmp     w20, #510
    b.eq    san_wifi_field
    cmp     w20, #511
    b.eq    san_wifi_show
    cmp     w20, #512
    b.eq    san_wifi_connect
    cmp     w20, #513
    b.eq    san_wifi_advanced
    cmp     w20, #514
    b.eq    san_wifi_forget
    // Navegador 520..527 (510..514 sao do Wi-Fi, acima)
    cmp     w20, #520
    b.lt    san_done
    cmp     w20, #527
    b.le    san_browser
    b       san_done
san_wifi_refresh:
    bl      wifi_scan_refresh
    b       san_done
san_wifi_select:
    sub     w0, w20, #501
    adrp    x1, wifi_list_first
    add     x1, x1, :lo12:wifi_list_first
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, wifi_scan_n
    add     x1, x1, :lo12:wifi_scan_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    san_done
    adrp    x1, wifi_sel
    add     x1, x1, :lo12:wifi_sel
    str     w0, [x1]
    adrp    x1, wifi_focus
    add     x1, x1, :lo12:wifi_focus
    mov     w2, #1
    str     w2, [x1]
    // rede conhecida? preenche a senha decifrada
    mov     w0, #33
    sub     w1, w20, #501
    adrp    x2, wifi_list_first
    add     x2, x2, :lo12:wifi_list_first
    ldr     w2, [x2]
    add     w1, w1, w2
    mul     w0, w1, w0
    adrp    x1, wifi_scan_names
    add     x1, x1, :lo12:wifi_scan_names
    add     x0, x1, w0, uxtw
    adrp    x1, cfg_wifi_ssid
    add     x1, x1, :lo12:cfg_wifi_ssid
    bl      set_streq
    cbz     w0, 1f
    bl      wifi_load_known_pass
    b       san_done
1:  adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    strb    wzr, [x0]
    b       san_done
san_wifi_field:
    adrp    x0, wifi_focus
    add     x0, x0, :lo12:wifi_focus
    mov     w1, #1
    str     w1, [x0]
    b       san_done
san_wifi_show:
    adrp    x0, wifi_pass_show
    add     x0, x0, :lo12:wifi_pass_show
    bl      set_toggle_var
    b       san_done
san_wifi_connect:
    adrp    x0, wifi_sel
    add     x0, x0, :lo12:wifi_sel
    ldr     w19, [x0]
    cmp     w19, #0
    b.lt    san_done
    adrp    x0, wifi_scan_n
    add     x0, x0, :lo12:wifi_scan_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    san_done
    // auth da tabela; aberta nao pede senha
    adrp    x0, wifi_scan_auth
    add     x0, x0, :lo12:wifi_scan_auth
    ldrb    w20, [x0, x19]
    cmp     w20, #0
    b.eq    1f
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    bl      set_strlen
    cmp     w0, #8
    b.lt    san_wifi_pass_short
    cmp     w0, #63
    b.gt    san_wifi_pass_short
1:  // guardar conhecida cifrada + settings.cfg ANTES de
    // ligar (no Pi 3 ligar tira o microSD do Arasan)
    mov     w0, #33
    mul     w0, w19, w0
    adrp    x1, wifi_scan_names
    add     x1, x1, :lo12:wifi_scan_names
    add     x0, x1, w0, uxtw
    adrp    x1, wifi_pass_buf
    add     x1, x1, :lo12:wifi_pass_buf
    bl      wifi_save_known
    cbnz    w0, san_wifi_save_fail
    bl      settings_save
    adrp    x0, wifi_focus
    add     x0, x0, :lo12:wifi_focus
    str     wzr, [x0]
    // ligar (assincrono; estado em wifi_status_str)
    mov     w0, #33
    mul     w0, w19, w0
    adrp    x1, wifi_scan_names
    add     x1, x1, :lo12:wifi_scan_names
    add     x0, x1, w0, uxtw
    adrp    x1, wifi_pass_buf
    add     x1, x1, :lo12:wifi_pass_buf
    cmp     w20, #0
    b.ne    2f
    mov     x1, #0
2:  mov     w2, w20
    mov     w0, #6
    mul     w0, w19, w0
    adrp    x3, wifi_scan_bssid
    add     x3, x3, :lo12:wifi_scan_bssid
    add     x3, x3, w0, uxtw
    mov     w0, #33
    mul     w0, w19, w0
    adrp    x1, wifi_scan_names
    add     x1, x1, :lo12:wifi_scan_names
    add     x0, x1, w0, uxtw
    adrp    x1, wifi_pass_buf
    add     x1, x1, :lo12:wifi_pass_buf
    cmp     w20, #0
    b.ne    3f
    mov     x1, #0
3:  adrp    x4, wifi_scan_chan
    add     x4, x4, :lo12:wifi_scan_chan
    ldrb    w4, [x4, x19]
    adrp    x5, wifi_scan_akm
    add     x5, x5, :lo12:wifi_scan_akm
    ldr     w5, [x5, x19, lsl #2]
    adrp    x6, wifi_scan_cipher
    add     x6, x6, :lo12:wifi_scan_cipher
    ldr     w6, [x6, x19, lsl #2]
    bl      wifi_connect_request
    // apagar senha do campo (copia ja tratada em net.S)
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    mov     x1, #64
    bl      wifi_wipe
    adrp    x0, wifi_pass_disp
    add     x0, x0, :lo12:wifi_pass_disp
    mov     x1, #64
    bl      wifi_wipe
    adrp    x0, wifi_status_str
    add     x0, x0, :lo12:wifi_status_str
    bl      set_set_status
    b       san_done
san_wifi_pass_short:
    adrp    x0, str_wifi_pass_short
    add     x0, x0, :lo12:str_wifi_pass_short
    bl      set_set_status
    b       san_done
san_wifi_save_fail:
    adrp    x0, str_wifi_save_fail
    add     x0, x0, :lo12:str_wifi_save_fail
    bl      set_set_status
    b       san_done
san_wifi_advanced:
    adrp    x0, wifi_advanced
    add     x0, x0, :lo12:wifi_advanced
    bl      set_toggle_var
    b       san_done
san_wifi_forget:
    bl      wifi_forget             // desliga + repoe SD (Pi3)
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    strb    wzr, [x0]
    adrp    x0, cfg_wifi_enc
    add     x0, x0, :lo12:cfg_wifi_enc
    strb    wzr, [x0]
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    mov     x1, #64
    bl      wifi_wipe
    adrp    x0, wifi_pass_disp
    add     x0, x0, :lo12:wifi_pass_disp
    mov     x1, #64
    bl      wifi_wipe
    bl      wifi_wipe_settings_secrets
    bl      settings_save
    adrp    x0, str_wifi_forgotten
    add     x0, x0, :lo12:str_wifi_forgotten
    bl      set_set_status
    b       san_done
// SSH: servidor em ssh.S, chamado de net_poll; ligar ou
// trocar a porta reconcilia a escuta no ciclo seguinte.
san_ssh_toggle:
    adrp    x0, cfg_ssh_on
    add     x0, x0, :lo12:cfg_ssh_on
    bl      set_toggle_var
    bl      settings_save
    adrp    x0, cfg_ssh_on
    add     x0, x0, :lo12:cfg_ssh_on
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, str_ssh_saved_on
    add     x0, x0, :lo12:str_ssh_saved_on
    bl      set_set_status
    b       san_done
1:  adrp    x0, str_ssh_saved_off
    add     x0, x0, :lo12:str_ssh_saved_off
    bl      set_set_status
    b       san_done
san_ssh_field:
    adrp    x0, cfg_ssh_port
    add     x0, x0, :lo12:cfg_ssh_port
    ldr     w0, [x0]
    adrp    x1, set_ssh_port_buf
    add     x1, x1, :lo12:set_ssh_port_buf
    bl      fmt_dec
    mov     w0, #1
    adrp    x1, set_ssh_focus
    add     x1, x1, :lo12:set_ssh_focus
    str     w0, [x1]
    b       san_done
san_ssh_apply:
    adrp    x0, set_ssh_port_buf
    add     x0, x0, :lo12:set_ssh_port_buf
    bl      ssh_port_parse
    cmp     w0, #0
    b.lt    1f
    bl      ssh_set_port
    adrp    x0, set_ssh_focus
    add     x0, x0, :lo12:set_ssh_focus
    str     wzr, [x0]
    bl      settings_save
    adrp    x0, str_ssh_port_saved
    add     x0, x0, :lo12:str_ssh_port_saved
    bl      set_set_status
    b       san_done
1:  adrp    x0, str_ssh_port_bad
    add     x0, x0, :lo12:str_ssh_port_bad
    bl      set_set_status
    b       san_done
san_field:
    cmp     w20, #415
    b.gt    san_done
    sub     w0, w20, #400
    adrp    x1, set_net_focus
    add     x1, x1, :lo12:set_net_focus
    str     w0, [x1]
    b       san_done
san_apply_lan:
    mov     w0, #0
    bl      set_net_apply
    b       san_done
san_apply_wifi:
    mov     w0, #1
    bl      set_net_apply
    b       san_done
san_bt_search:
    adrp    x0, cfg_bt_on
    add     x0, x0, :lo12:cfg_bt_on
    ldr     w0, [x0]
    cbz     w0, san_bt_off
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbnz    w0, 1f
    bl      bt_power_on
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbz     w0, san_bt_none
1:  adrp    x0, str_set_bt_searching
    add     x0, x0, :lo12:str_set_bt_searching
    bl      set_set_status
    bl      bt_scan
    cmp     w0, #0
    b.lt    san_bt_none
    bl      bt_scan_names
    adrp    x0, str_set_bt_searched
    add     x0, x0, :lo12:str_set_bt_searched
    bl      set_set_status
    b       san_done
san_bt_off:
    adrp    x0, str_set_bt_off_msg
    add     x0, x0, :lo12:str_set_bt_off_msg
    bl      set_set_status
    b       san_done
san_bt_none:
    adrp    x0, str_set_bt_none
    add     x0, x0, :lo12:str_set_bt_none
    bl      set_set_status
    b       san_done
san_bt_pair:
    sub     w0, w20, #440
    mov     w1, #80                 // entrada bt_scan_table
    mul     w0, w0, w1
    adrp    x1, bt_scan_table
    add     x1, x1, :lo12:bt_scan_table
    add     x19, x1, w0, uxtw       // entrada (addr LE)
    // guardar endereco de apresentacao (invertido)
    sub     sp, sp, #16
    mov     w0, #0
1:  cmp     w0, #6
    b.ge    2f
    mov     w1, #5
    sub     w1, w1, w0
    ldrb    w1, [x19, x1]
    strb    w1, [sp, x0]
    add     w0, w0, #1
    b       1b
2:  str     x19, [sp, #8]          // entrada (addr LE)
    mov     x0, sp
    bl      set_bt_store_paired
    ldr     x0, [sp, #8]            // bt_pair(addr LE, PIN=0)
    mov     x1, #0
    bl      bt_pair
    cbnz    w0, 4f
    adrp    x0, str_set_bt_paired_ok
    add     x0, x0, :lo12:str_set_bt_paired_ok
    bl      set_set_status
    b       5f
4:  adrp    x0, str_set_bt_pair_fail
    add     x0, x0, :lo12:str_set_bt_pair_fail
    bl      set_set_status
    b       5f
5:  add     sp, sp, #16
    bl      settings_save
    b       san_done
san_bt_unpair:
    sub     w0, w20, #450
    bl      set_bt_remove_paired
    bl      settings_save
    adrp    x0, str_set_bt_unpaired
    add     x0, x0, :lo12:str_set_bt_unpaired
    bl      set_set_status
    b       san_done
san_font_row:
    sub     w0, w20, #460
    adrp    x1, set_font_first
    add     x1, x1, :lo12:set_font_first
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, set_font_sel
    add     x1, x1, :lo12:set_font_sel
    str     w0, [x1]
    b       san_done
san_font_prev:
    adrp    x0, set_font_first
    add     x0, x0, :lo12:set_font_first
    ldr     w1, [x0]
    sub     w1, w1, #7
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  str     w1, [x0]
    b       san_done
san_font_next:
    adrp    x0, font_count
    add     x0, x0, :lo12:font_count
    cbz     x0, san_done
    bl      font_count
    adrp    x1, set_font_first
    add     x1, x1, :lo12:set_font_first
    ldr     w2, [x1]
    add     w2, w2, #7
    cmp     w2, w0
    b.ge    san_done
    str     w2, [x1]
    b       san_done
san_font_size:
    sub     w0, w20, #480
    adrp    x1, set_font_size_vals
    add     x1, x1, :lo12:set_font_size_vals
    ldr     w0, [x1, w0, uxtw #2]
    adrp    x1, cfg_font_size
    add     x1, x1, :lo12:cfg_font_size
    str     w0, [x1]
    bl      font_ui_set_size
    bl      settings_save
    adrp    x0, str_set_font_size_saved
    add     x0, x0, :lo12:str_set_font_size_saved
    bl      set_set_status
    b       san_done
san_font_use:
    adrp    x0, font_ui_set
    add     x0, x0, :lo12:font_ui_set
    cbz     x0, san_font_no_engine
    adrp    x0, set_font_sel
    add     x0, x0, :lo12:set_font_sel
    ldr     w0, [x0]
    bl      font_ui_set
    adrp    x0, font_ui_name
    add     x0, x0, :lo12:font_ui_name
    cbz     x0, 1f
    bl      font_ui_name
    mov     x1, x0
    adrp    x0, cfg_font_name
    add     x0, x0, :lo12:cfg_font_name
    bl      fm_strcpy
1:  bl      settings_save
    adrp    x0, str_set_font_applied
    add     x0, x0, :lo12:str_set_font_applied
    bl      set_set_status
    b       san_done
san_font_install_btn:
    adrp    x0, fm_pick_font
    add     x0, x0, :lo12:fm_pick_font
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #APP_FILES
    bl      app_raise
    adrp    x0, str_set_font_pick
    add     x0, x0, :lo12:str_set_font_pick
    bl      set_set_status
    b       san_done
san_font_remove:
    adrp    x0, font_is_installed
    add     x0, x0, :lo12:font_is_installed
    cbz     x0, san_font_no_engine
    adrp    x0, set_font_sel
    add     x0, x0, :lo12:set_font_sel
    ldr     w0, [x0]
    bl      font_is_installed
    cbz     w0, san_font_builtin
    adrp    x0, font_remove_installed
    add     x0, x0, :lo12:font_remove_installed
    cbz     x0, san_font_no_engine
    adrp    x0, set_font_sel
    add     x0, x0, :lo12:set_font_sel
    ldr     w0, [x0]
    bl      font_remove_installed
    cbnz    w0, san_font_err
    adrp    x0, set_font_sel
    add     x0, x0, :lo12:set_font_sel
    str     wzr, [x0]
    adrp    x0, str_set_font_removed
    add     x0, x0, :lo12:str_set_font_removed
    bl      set_set_status
    b       san_done
san_font_builtin:
    adrp    x0, str_set_font_builtin_no
    add     x0, x0, :lo12:str_set_font_builtin_no
    bl      set_set_status
    b       san_done
san_font_section:
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    mov     w1, #SET_SEC_FONTS
    str     w1, [x0]
    b       san_done
san_font_install_yes:
    adrp    x0, font_install_file
    add     x0, x0, :lo12:font_install_file
    cbz     x0, san_font_no_engine
    adrp    x0, set_font_pending
    add     x0, x0, :lo12:set_font_pending
    bl      font_install_file
    cmp     w0, #0
    b.lt    san_font_err_neg
    adrp    x0, set_font_pending
    add     x0, x0, :lo12:set_font_pending
    strb    wzr, [x0]
    adrp    x0, str_set_font_installed
    add     x0, x0, :lo12:str_set_font_installed
    bl      set_set_status
    b       san_done
san_font_install_no:
    adrp    x0, set_font_pending
    add     x0, x0, :lo12:set_font_pending
    strb    wzr, [x0]
    adrp    x0, str_set_font_cancelled
    add     x0, x0, :lo12:str_set_font_cancelled
    bl      set_set_status
    b       san_done
san_font_no_engine:
    adrp    x0, str_set_font_no_engine
    add     x0, x0, :lo12:str_set_font_no_engine
    bl      set_set_status
    b       san_done
san_font_err_neg:
    neg     w0, w0
san_font_err:
    mov     w19, w0
    adrp    x0, font_error_str
    add     x0, x0, :lo12:font_error_str
    cbz     x0, san_font_no_engine
    mov     w0, w19
    bl      font_error_str
    bl      set_set_status
san_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// set_bt_store_paired: x0=addr6 apresentacao -> w0=0/-1
set_bt_store_paired:
    adrp    x1, cfg_bt_paired_n
    add     x1, x1, :lo12:cfg_bt_paired_n
    ldr     w2, [x1]
    cmp     w2, #4
    b.ge    9f
    mov     w3, #6
    mul     w3, w2, w3
    adrp    x4, cfg_bt_paired
    add     x4, x4, :lo12:cfg_bt_paired
    add     x4, x4, w3, uxtw
    mov     w3, #0
1:  cmp     w3, #6
    b.ge    2f
    ldrb    w5, [x0, x3]
    strb    w5, [x4, x3]
    add     w3, w3, #1
    b       1b
2:  add     w2, w2, #1
    str     w2, [x1]
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

// set_bt_remove_paired: w0=indice
set_bt_remove_paired:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w1, #6
    mul     w0, w19, w1
    adrp    x1, cfg_bt_paired
    add     x1, x1, :lo12:cfg_bt_paired
    add     x0, x1, w0, uxtw        // apresentacao
    mov     w1, #0
6:  cmp     w1, #6
    b.ge    7f
    mov     w2, #5
    sub     w2, w2, w1
    ldrb    w2, [x0, x2]
    add     x3, sp, #24
    strb    w2, [x3, x1]            // LE p/ bt_unpair
    add     w1, w1, #1
    b       6b
7:  add     x0, sp, #24
    bl      bt_unpair
1:  adrp    x0, cfg_bt_paired_n
    add     x0, x0, :lo12:cfg_bt_paired_n
    ldr     w20, [x0]
    cmp     w19, w20
    b.ge    9f
2:  add     w0, w19, #1
    cmp     w0, w20
    b.ge    3f
    mov     w1, #6
    mul     w2, w0, w1
    adrp    x3, cfg_bt_paired
    add     x3, x3, :lo12:cfg_bt_paired
    add     x3, x3, w2, uxtw
    mul     w2, w19, w1
    adrp    x4, cfg_bt_paired
    add     x4, x4, :lo12:cfg_bt_paired
    add     x4, x4, w2, uxtw
    mov     w1, #0
4:  cmp     w1, #6
    b.ge    5f
    ldrb    w2, [x3, x1]
    strb    w2, [x4, x1]
    add     w1, w1, #1
    b       4b
5:  add     w19, w19, #1
    b       2b
3:  sub     w20, w20, #1
    adrp    x0, cfg_bt_paired_n
    add     x0, x0, :lo12:cfg_bt_paired_n
    str     w20, [x0]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret


settings_action:    // w0=acao w1=x absoluto do clique
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    cmp     w19, #600
    b.lt    0f
    mov     w0, w19
    bl      users_panel_action
    b       9f
0:  cmp     w19, #400
    b.lt    0f
    bl      set_action_new
    b       9f
0:  cmp     w19, #300
    b.lt    0f
    cmp     w19, #300
    b.eq    act_apps_prev
    cmp     w19, #301
    b.eq    act_apps_next
    cmp     w19, #302
    b.ne    1f
    adrp    x0, set_restore_mode
    add     x0, x0, :lo12:set_restore_mode
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, set_restore_mask
    add     x0, x0, :lo12:set_restore_mask
    str     wzr, [x0]
    b       9f
1:  cmp     w19, #303
    b.ne    1f
    bl      set_restore_selected
    b       9f
1:  cmp     w19, #304
    b.ne    1f
    bl      set_restore_factory
    adrp    x0, set_restore_mode
    add     x0, x0, :lo12:set_restore_mode
    str     wzr, [x0]
    b       9f
1:  cmp     w19, #305
    b.ne    1f
    adrp    x0, set_restore_mode
    add     x0, x0, :lo12:set_restore_mode
    str     wzr, [x0]
    b       9f
1:  cmp     w19, #310
    b.ne    1f
    adrp    x0, set_uninstall_pending
    add     x0, x0, :lo12:set_uninstall_pending
    ldr     w0, [x0]
    sub     w0, w0, #1
    adrp    x1, set_uninstall_pending
    add     x1, x1, :lo12:set_uninstall_pending
    str     wzr, [x1]
    bl      set_install_uninstall_app
    b       9f
1:  cmp     w19, #311
    b.ne    1f
    adrp    x0, set_uninstall_pending
    add     x0, x0, :lo12:set_uninstall_pending
    str     wzr, [x0]
    b       9f
1:  cmp     w19, #320
    b.lt    9f
    cmp     w19, #339
    b.ge    9f
    sub     w0, w19, #320
    mov     w1, #1
    lsl     w1, w1, w0
    adrp    x0, set_restore_mask
    add     x0, x0, :lo12:set_restore_mask
    ldr     w2, [x0]
    eor     w2, w2, w1
    str     w2, [x0]
    b       9f
act_apps_prev:
    adrp    x0, set_apps_page
    add     x0, x0, :lo12:set_apps_page
    ldr     w1, [x0]
    cbz     w1, 9f
    sub     w1, w1, #1
    str     w1, [x0]
    b       9f
act_apps_next:
    adrp    x0, set_apps_page
    add     x0, x0, :lo12:set_apps_page
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]                // desenho limita a pagina
    b       9f
0:  cmp     w19, #200
    b.lt    0f
    sub     w0, w19, #200           // Instalar/Desinstalar
    bl      set_install_uninstall_app
    b       9f
0:  cmp     w19, #100
    b.lt    0f
    sub     w0, w19, #100           // Abrir aplicativo
    bl      set_open_app
    b       9f
0:  cmp     w19, #60
    b.lt    0f
    cmp     w19, #65
    b.gt    9f
    b       act_wallpaper
0:  cmp     w19, #40
    b.lt    1f
    sub     w0, w19, #40
    cmp     w0, #14
    b.ge    9f
    adrp    x1, set_section
    add     x1, x1, :lo12:set_section
    str     w0, [x1]
    adrp    x1, set_ssh_focus
    add     x1, x1, :lo12:set_ssh_focus
    str     wzr, [x1]
    cmp     w0, #SET_SEC_STORE
    b.ne    1f
    bl      files_refresh
    b       9f
1:  cmp     w0, #SET_SEC_APPS
    b.ne    9f
    bl      pia_wm_refresh          // cache fresca ao entrar
    b       9f
1:  cmp     w19, #1
    b.eq    act_net
    cmp     w19, #2
    b.eq    act_dhcp
    cmp     w19, #3
    b.eq    act_wifi
    cmp     w19, #4
    b.eq    act_bt
    cmp     w19, #5
    b.eq    act_vol
    cmp     w19, #6
    b.eq    act_startup
    cmp     w19, #7
    b.eq    act_clicks
    cmp     w19, #8
    b.eq    act_test
    cmp     w19, #9
    b.eq    act_mag
    cmp     w19, #10
    b.eq    act_labels
    cmp     w19, #11
    b.lt    2f
    cmp     w19, #13
    b.le    act_theme
2:  cmp     w19, #18
    b.lt    3f
    cmp     w19, #29
    b.le    act_time
3:  cmp     w19, #30
    b.eq    act_files
    cmp     w19, #31
    b.eq    act_trash
    cmp     w19, #32
    b.eq    act_lan_dhcp
    cmp     w19, #33
    b.eq    act_wifi_dhcp
    cmp     w19, #34
    b.ne    1f
    adrp    x0, cfg_hora12
    add     x0, x0, :lo12:cfg_hora12
    bl      set_toggle_var
    b       act_save
1:  cmp     w19, #35
    b.ne    1f
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    str     wzr, [x0]
    b       act_save
1:  cmp     w19, #36
    b.ne    9f
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    mov     w1, #1
    str     w1, [x0]
    b       act_save
act_lan_dhcp:
    adrp    x0, cfg_lan_dhcp
    add     x0, x0, :lo12:cfg_lan_dhcp
    bl      set_toggle_var
    b       act_save
act_wifi_dhcp:
    adrp    x0, cfg_wifi_dhcp
    add     x0, x0, :lo12:cfg_wifi_dhcp
    bl      set_toggle_var
    b       act_save
act_net:
    adrp    x0, cfg_net_on
    add     x0, x0, :lo12:cfg_net_on
    bl      set_toggle_var
    cbz     w0, 1f
    adrp    x0, str_set_net_starting
    add     x0, x0, :lo12:str_set_net_starting
    bl      set_set_status
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    cbnz    w0, 2f
    bl      net_init
2:  bl      net_poll
    b       act_save
1:  adrp    x0, str_set_net_off
    add     x0, x0, :lo12:str_set_net_off
    bl      set_set_status
    b       act_save
act_dhcp:
    bl      net_config_apply_dhcp   // limpa IP e recomeca DHCP
    bl      net_poll
    adrp    x0, str_set_dhcp_renewing
    add     x0, x0, :lo12:str_set_dhcp_renewing
    bl      set_set_status
    b       9f
act_wifi:
    bl      wifi_scan_refresh
    b       9f
act_bt:
    adrp    x0, cfg_bt_on
    add     x0, x0, :lo12:cfg_bt_on
    bl      set_toggle_var
    cbz     w0, 1f
    bl      bt_power_on
    adrp    x0, str_set_bt_probed
    add     x0, x0, :lo12:str_set_bt_probed
    bl      set_set_status
    b       act_save
1:  bl      bt_power_off
    adrp    x0, str_set_bt_off
    add     x0, x0, :lo12:str_set_bt_off
    bl      set_set_status
    b       act_save
act_vol:
    // w20 = x absoluto; pista registada em set_vol_x/w
    adrp    x0, set_vol_x
    add     x0, x0, :lo12:set_vol_x
    ldr     w0, [x0]
    sub     w20, w20, w0
    cmp     w20, #0
    b.ge    1f
    mov     w20, #0
1:  adrp    x0, set_vol_w
    add     x0, x0, :lo12:set_vol_w
    ldr     w0, [x0]
    cmp     w20, w0
    b.le    2f
    mov     w20, w0
2:  mov     w1, #100
    mul     w20, w20, w1
    udiv    w0, w20, w0
    bl      sound_set_volume
    b       act_save
act_startup:
    adrp    x0, cfg_startup_snd
    add     x0, x0, :lo12:cfg_startup_snd
    bl      set_toggle_var
    b       act_save
act_clicks:
    adrp    x0, cfg_click_snd
    add     x0, x0, :lo12:cfg_click_snd
    bl      set_toggle_var
    b       act_save
act_test:
    bl      sound_startup
    adrp    x0, str_set_test_done
    add     x0, x0, :lo12:str_set_test_done
    bl      set_set_status
    b       9f
act_mag:
    adrp    x0, cfg_dock_mag
    add     x0, x0, :lo12:cfg_dock_mag
    bl      set_toggle_var
    b       act_save
act_labels:
    adrp    x0, cfg_dock_labels
    add     x0, x0, :lo12:cfg_dock_labels
    bl      set_toggle_var
    b       act_save
act_theme:
    sub     w0, w19, #11
    adrp    x1, cfg_theme
    add     x1, x1, :lo12:cfg_theme
    str     w0, [x1]
    b       act_save
act_time:
    bl      settings_time_action
    b       act_save
act_files:
    mov     w0, #APP_FILES
    bl      app_raise
    mov     w0, #APP_FILES
    bl      app_on_open
    b       9f
act_trash:
    mov     w0, #APP_TRASH
    bl      app_raise
    mov     w0, #APP_TRASH
    bl      app_on_open
    b       9f
act_wallpaper:      // 60..63 incluido, 64 escolher, 65 padrao
    cmp     w19, #64
    b.eq    act_wp_choose
    cmp     w19, #65
    b.eq    act_wp_default
    sub     w0, w19, #60
    bl      wp_set_builtin
    cbnz    w0, act_wp_fail
    b       act_wp_done
act_wp_default:
    bl      wp_set_default
    b       act_wp_done
act_wp_choose:
    mov     w0, #1
    adrp    x1, fm_pick_wallpaper
    add     x1, x1, :lo12:fm_pick_wallpaper
    str     w0, [x1]
    adrp    x0, str_fm_pick_wp
    add     x0, x0, :lo12:str_fm_pick_wp
    bl      fm_set_status
    adrp    x0, str_set_wp_choose_hint
    add     x0, x0, :lo12:str_set_wp_choose_hint
    bl      set_set_status
    mov     w0, #APP_FILES
    bl      app_raise
    mov     w0, #APP_FILES
    bl      app_on_open
    bl      gui_redraw_all
    b       9f
act_wp_fail:
    adrp    x0, str_set_wp_fail
    add     x0, x0, :lo12:str_set_wp_fail
    bl      set_set_status
    b       9f
act_wp_done:
    adrp    x0, wp_last_save_ok
    add     x0, x0, :lo12:wp_last_save_ok
    ldr     w0, [x0]
    cbz     w0, 9f                  // manter aviso de nao gravado
    adrp    x0, str_set_wp_applied
    add     x0, x0, :lo12:str_set_wp_applied
    bl      set_set_status
    b       9f
act_save:
    bl      settings_save
9:  ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// settings_time_action: w19=20..29 (dia/mes/ano/hora/min -/+)
settings_time_action:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w20, w19
    and     w1, w20, #1             // 1 = +
    mov     w19, #-1
    cbz     w1, 1f
    mov     w19, #1
1:  sub     w20, w20, #20
    lsr     w20, w20, #1            // 0 dia 1 mes 2 ano 3 hora 4 min
    cmp     w20, #3
    b.eq    sta_hour
    cmp     w20, #4
    b.eq    sta_min
    cmp     w20, #0
    b.eq    sta_day
    cmp     w20, #1
    b.eq    sta_month
    // ano
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w1, [x0]
    add     w1, w1, w19
    cmp     w1, #2020
    b.lt    9f
    cmp     w1, #2099
    b.gt    9f
    str     w1, [x0]
    adrp    x0, cal_view_year
    add     x0, x0, :lo12:cal_view_year
    str     w1, [x0]
    b       9f
sta_month:
    adrp    x0, cal_base_month
    add     x0, x0, :lo12:cal_base_month
    ldr     w1, [x0]
    add     w1, w1, w19
    cmp     w1, #1
    b.ge    1f
    mov     w1, #12
1:  cmp     w1, #12
    b.le    2f
    mov     w1, #1
2:  str     w1, [x0]
    adrp    x0, cal_view_month
    add     x0, x0, :lo12:cal_view_month
    str     w1, [x0]
    b       sta_clamp_day
sta_day:
    adrp    x0, cal_base_day
    add     x0, x0, :lo12:cal_base_day
    ldr     w1, [x0]
    add     w1, w1, w19
    cmp     w1, #1
    b.ge    1f
    mov     w1, #31
1:  cmp     w1, #31
    b.le    2f
    mov     w1, #1
2:  str     w1, [x0]
sta_clamp_day:
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w0, [x0]
    adrp    x1, cal_base_month
    add     x1, x1, :lo12:cal_base_month
    ldr     w1, [x1]
    bl      days_in_month
    adrp    x1, cal_base_day
    add     x1, x1, :lo12:cal_base_day
    ldr     w2, [x1]
    cmp     w2, w0
    b.le    9f
    str     w0, [x1]
    b       9f
sta_hour:
    mov     x0, #3600
    sxtw    x3, w19
    mul     x0, x0, x3
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
    b       9f
sta_min:
    mov     x0, #60
    sxtw    x3, w19
    mul     x0, x0, x3
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
9:  ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

settings_click:     // w0=lx w1=ly w2=direito (rel. janela)
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x3, win_cur_x
    add     x3, x3, :lo12:win_cur_x
    ldr     w3, [x3]
    add     w19, w0, w3             // x absoluto
    adrp    x3, win_cur_y
    add     x3, x3, :lo12:win_cur_y
    ldr     w3, [x3]
    add     w20, w1, w3             // y absoluto
    adrp    x0, set_hit_n
    add     x0, x0, :lo12:set_hit_n
    ldr     w21, [x0]
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    9f
    adrp    x0, set_hits
    add     x0, x0, :lo12:set_hits
    mov     w1, #20
    mul     w1, w22, w1
    add     x0, x0, w1, uxtw
    ldr     w1, [x0]
    cmp     w19, w1
    b.lt    2f
    ldr     w2, [x0, #8]
    add     w2, w1, w2
    cmp     w19, w2
    b.ge    2f
    ldr     w1, [x0, #4]
    cmp     w20, w1
    b.lt    2f
    ldr     w2, [x0, #12]
    add     w2, w1, w2
    cmp     w20, w2
    b.ge    2f
    ldr     w0, [x0, #16]
    mov     w1, w19
    bl      settings_action
    b       9f
2:  add     w22, w22, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


// set_net_key: w0=tecla -> w0=1 consumida
set_net_key:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, set_net_focus
    add     x0, x0, :lo12:set_net_focus
    ldr     w20, [x0]
    cmp     w19, #9                 // Tab: campo seguinte
    b.eq    snk_tab
    cmp     w19, #10
    b.eq    snk_enter
    cmp     w19, #13
    b.eq    snk_enter
    // buffer do campo
    cmp     w20, #10
    b.ge    1f
    mov     w0, #0
    mov     w1, w20
    b       2f
1:  mov     w0, #1
    sub     w1, w20, #10
2:  bl      set_net_buf_ptr
    mov     x20, x0
    cmp     w19, #8
    b.eq    snk_back
    cmp     w19, #127
    b.eq    snk_back
    cmp     w19, #'.'
    b.eq    snk_add
    cmp     w19, #'0'
    b.lt    snk_no
    cmp     w19, #'9'
    b.gt    snk_no
snk_add:
    mov     x0, x20
    bl      fm_strlen
    cmp     w0, #15
    b.ge    snk_yes
    strb    w19, [x20, x0]
    add     w0, w0, #1
    strb    wzr, [x20, x0]
    b       snk_yes
snk_back:
    mov     x0, x20
    bl      fm_strlen
    cbz     w0, snk_yes
    sub     w0, w0, #1
    strb    wzr, [x20, x0]
    b       snk_yes
snk_tab:
    add     w20, w20, #1
    cmp     w20, #5
    b.eq    1f
    cmp     w20, #15
    b.lt    2f
    mov     w20, #10
    b       2f
1:  mov     w20, #0
2:  adrp    x0, set_net_focus
    add     x0, x0, :lo12:set_net_focus
    str     w20, [x0]
    b       snk_yes
snk_enter:
    cmp     w20, #10
    b.ge    1f
    mov     w0, #0
    b       2f
1:  mov     w0, #1
2:  bl      set_net_apply
snk_yes:
    mov     w0, #1
    b       snk_done
snk_no:
    mov     w0, #0
snk_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// set_ssh_key: w0=tecla no campo da porta SSH
set_ssh_key:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #10
    b.eq    8f
    cmp     w19, #13
    b.eq    8f
    cmp     w19, #27
    b.eq    7f
    cmp     w19, #9
    b.eq    7f
    adrp    x20, set_ssh_port_buf
    add     x20, x20, :lo12:set_ssh_port_buf
    cmp     w19, #8
    b.eq    6f
    cmp     w19, #127
    b.eq    6f
    cmp     w19, #'0'
    b.lt    9f
    cmp     w19, #'9'
    b.gt    9f
    mov     x0, x20
    bl      fm_strlen
    cmp     w0, #5
    b.ge    9f
    strb    w19, [x20, x0]
    add     w0, w0, #1
    strb    wzr, [x20, x0]
    b       9f
6:  mov     x0, x20
    bl      fm_strlen
    cbz     w0, 9f
    sub     w0, w0, #1
    strb    wzr, [x20, x0]
    b       9f
7:  adrp    x0, set_ssh_focus
    add     x0, x0, :lo12:set_ssh_focus
    str     wzr, [x0]
    b       9f
8:  mov     w0, #492
    mov     w1, #0
    bl      settings_action
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

settings_key:       // w0=tecla
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w0, [x0]
    cmp     w0, #SET_SEC_SSH
    b.ne    1f
    adrp    x0, set_ssh_focus
    add     x0, x0, :lo12:set_ssh_focus
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, w19
    bl      set_ssh_key
    b       9f
1:
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w0, [x0]
    cmp     w0, #SET_SEC_USERS
    b.ne    1f
    cmp     w19, #258               // esquerda: seccao anterior
    b.eq    2f
    cmp     w19, #259               // direita: seguinte
    b.eq    3f
    mov     w0, w19
    bl      users_panel_key
    b       9f
2:  adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
    b       9f
3:  adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    str     wzr, [x0]
    b       9f
1:
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w0, [x0]
    cmp     w0, #SET_SEC_WIFI
    b.ne    1f
    adrp    x0, wifi_focus
    add     x0, x0, :lo12:wifi_focus
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, w19
    bl      set_wifi_key
    b       9f
1:
    adrp    x0, set_net_focus
    add     x0, x0, :lo12:set_net_focus
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    1f
    mov     w0, w19
    bl      set_net_key
    cbnz    w0, 9f
1:
    cmp     w19, #'0'
    b.ne    1f
    mov     w0, #49
    mov     w1, #0
    bl      settings_action
    b       9f
1:  cmp     w19, #'1'
    b.lt    1f
    cmp     w19, #'9'
    b.gt    1f
    sub     w0, w19, #'1'
    add     w0, w0, #40
    mov     w1, #0
    bl      settings_action
    b       9f
1:  cmp     w19, #257
    b.eq    2f
    cmp     w19, #'s'
    b.ne    3f
2:  adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #13                  // 13 seccoes (0..12)
    b.lt    4f
    mov     w1, #0
4:  str     w1, [x0]
    b       9f
3:  cmp     w19, #256
    b.eq    2f
    cmp     w19, #'w'
    b.ne    5f
2:  adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w1, [x0]
    sub     w1, w1, #1
    cmp     w1, #0
    b.ge    4f
    mov     w1, #12                  // ultima: SSH
4:  str     w1, [x0]
    b       9f
5:  adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w0, [x0]
    cmp     w0, #SET_SEC_LOOK
    b.ne    5f
    cmp     w19, #'f'
    b.eq    7f
    cmp     w19, #'i'
    b.eq    8f
    cmp     w19, #'0'
    b.ne    5f
    mov     w0, #65                 // 0: fundo padrao
    mov     w1, #0
    bl      settings_action
    b       9f
7:  adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind            // f: proximo fundo incluido
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    1f
    adrp    x0, wp_builtin
    add     x0, x0, :lo12:wp_builtin
    ldr     w0, [x0]
    add     w0, w0, #1
    cmp     w0, #4
    b.lt    2f
1:  mov     w0, #0
2:  add     w0, w0, #60
    mov     w1, #0
    bl      settings_action
    b       9f
8:  mov     w0, #64                 // i: escolher imagem
    mov     w1, #0
    bl      settings_action
    b       9f
5:  cmp     w19, #'a'
    b.eq    6f
    cmp     w19, #'d'
    b.ne    9f
6:  // a/d: volume na seccao Som, tema no Aspeto
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w0, [x0]
    cmp     w0, #SET_SEC_SOUND
    b.eq    7f
    cmp     w0, #SET_SEC_LOOK
    b.ne    9f
    adrp    x0, cfg_theme
    add     x0, x0, :lo12:cfg_theme
    ldr     w1, [x0]
    cmp     w19, #'d'
    b.eq    8f
    sub     w1, w1, #1
    cmp     w1, #0
    b.ge    4f
    mov     w1, #2
    b       4f
8:  add     w1, w1, #1
    cmp     w1, #2
    b.le    4f
    mov     w1, #0
4:  str     w1, [x0]
    bl      settings_save
    b       9f
7:  bl      sound_get_volume
    cmp     w19, #'d'
    b.eq    8f
    sub     w0, w0, #5
    b       4f
8:  add     w0, w0, #5
4:  bl      sound_set_volume
    bl      settings_save
9:  ldp     x19, x30, [sp], #16
    ret

// ---------- persistencia settings.cfg ----------
// set_app_str: x0=str (acrescenta a set_cfg_buf em set_cfg_pos)
set_app_str:
    adrp    x1, set_cfg_pos
    add     x1, x1, :lo12:set_cfg_pos
    ldr     x2, [x1]
    adrp    x3, set_cfg_buf
    add     x3, x3, :lo12:set_cfg_buf
    add     x2, x3, x2
    mov     w4, #0
1:  ldrb    w5, [x0, x4]
    cbz     w5, 2f
    strb    w5, [x2, x4]
    add     w4, w4, #1
    b       1b
2:  adrp    x1, set_cfg_pos
    add     x1, x1, :lo12:set_cfg_pos
    ldr     x3, [x1]
    add     x3, x3, x4
    str     x3, [x1]
    ret

set_app_int:        // x0=valor
    stp     x19, x30, [sp, #-16]!
    adrp    x1, set_num_buf
    add     x1, x1, :lo12:set_num_buf
    bl      fmt_dec
    adrp    x0, set_num_buf
    add     x0, x0, :lo12:set_num_buf
    bl      set_app_str
    ldp     x19, x30, [sp], #16
    ret

// set_app_kv: x0=chave ("volume=") x1=valor
set_app_kv:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x1
    bl      set_app_str
    mov     x0, x19
    bl      set_app_int
    adrp    x0, str_set_nl
    add     x0, x0, :lo12:str_set_nl
    bl      set_app_str
    ldp     x19, x30, [sp], #16
    ret


// set_app_ip_kv: x0=chave x1=ptr4
set_app_ip_kv:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x1
    bl      set_app_str
    mov     x0, x19
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      set_fmt_ip
    adrp    x0, set_val_buf
    add     x0, x0, :lo12:set_val_buf
    bl      set_app_str
    adrp    x0, str_set_nl
    add     x0, x0, :lo12:str_set_nl
    bl      set_app_str
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret
// set_app_str_kv: x0=chave x1=str
set_app_str_kv:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x1
    bl      set_app_str
    mov     x0, x19
    bl      set_app_str
    adrp    x0, str_set_nl
    add     x0, x0, :lo12:str_set_nl
    bl      set_app_str
    ldp     x19, x30, [sp], #16
    ret
// set_parse_str_key: x0=chave x1=out w2=max -> w0=1 achou
set_parse_str_key:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      fm_strlen
    mov     w22, w0
    adrp    x0, set_cfg_buf
    add     x0, x0, :lo12:set_cfg_buf
    adrp    x1, set_cfg_len
    add     x1, x1, :lo12:set_cfg_len
    ldr     w1, [x1]
    mov     w2, #0
1:  add     w3, w2, w22
    cmp     w3, w1
    b.gt    8f
    mov     w3, #0
2:  cmp     w3, w22
    b.ge    3f
    add     w4, w2, w3
    ldrb    w4, [x0, x4]
    ldrb    w5, [x19, x3]
    cmp     w4, w5
    b.ne    4f
    add     w3, w3, #1
    b       2b
4:  add     w2, w2, #1
    b       1b
3:  add     w2, w2, w22
    mov     w3, #0
5:  add     w4, w2, w3
    cmp     w4, w1
    b.ge    6f
    ldrb    w4, [x0, x4]
    cmp     w4, #10
    b.eq    6f
    cmp     w4, #13
    b.eq    6f
    cmp     w3, w21
    b.ge    6f
    strb    w4, [x20, x3]
    add     w3, w3, #1
    b       5b
6:  strb    wzr, [x20, x3]
    mov     w0, #1
    b       9f
8:  strb    wzr, [x20]
    mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret
// set_load_ip_key: x0=chave x1=ptr4
set_load_ip_key:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x1
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    mov     w2, #31
    bl      set_parse_str_key
    cbz     w0, 9f
    adrp    x0, set_val_buf
    add     x0, x0, :lo12:set_val_buf
    mov     x1, x19
    bl      set_parse_ipv4
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret


set_save_new_prefs:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    adrp    x0, str_k_ssh
    add     x0, x0, :lo12:str_k_ssh
    adrp    x1, cfg_ssh_on
    add     x1, x1, :lo12:cfg_ssh_on
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_ssh_port
    add     x0, x0, :lo12:str_k_ssh_port
    adrp    x1, cfg_ssh_port
    add     x1, x1, :lo12:cfg_ssh_port
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_lan_dhcp
    add     x0, x0, :lo12:str_k_lan_dhcp
    adrp    x1, cfg_lan_dhcp
    add     x1, x1, :lo12:cfg_lan_dhcp
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_wifi_dhcp
    add     x0, x0, :lo12:str_k_wifi_dhcp
    adrp    x1, cfg_wifi_dhcp
    add     x1, x1, :lo12:cfg_wifi_dhcp
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_wifi_ssid
    add     x0, x0, :lo12:str_k_wifi_ssid
    adrp    x1, cfg_wifi_ssid
    add     x1, x1, :lo12:cfg_wifi_ssid
    bl      set_app_str_kv
    adrp    x0, str_k_wifi_enc
    add     x0, x0, :lo12:str_k_wifi_enc
    adrp    x1, cfg_wifi_enc
    add     x1, x1, :lo12:cfg_wifi_enc
    bl      set_app_str_kv
    mov     w19, #0
1:  cmp     w19, #10
    b.ge    2f
    adrp    x0, set_net_keys
    add     x0, x0, :lo12:set_net_keys
    ldr     x0, [x0, w19, uxtw #3]
    cmp     w19, #5
    b.ge    3f
    mov     w0, #0
    mov     w1, w19
    b       4f
3:  mov     w0, #1
    sub     w1, w19, #5
4:  str     w19, [sp, #24]
    bl      set_net_cfg_ptr
    mov     x1, x0
    ldr     w19, [sp, #24]
    adrp    x0, set_net_keys
    add     x0, x0, :lo12:set_net_keys
    ldr     x0, [x0, w19, uxtw #3]
    bl      set_app_ip_kv
    add     w19, w19, #1
    b       1b
2:  adrp    x0, str_k_font_name
    add     x0, x0, :lo12:str_k_font_name
    adrp    x1, cfg_font_name
    add     x1, x1, :lo12:cfg_font_name
    bl      set_app_str_kv
    adrp    x0, str_k_font_size
    add     x0, x0, :lo12:str_k_font_size
    adrp    x1, cfg_font_size
    add     x1, x1, :lo12:cfg_font_size
    ldr     w1, [x1]
    bl      set_app_kv
    // bt pareados: bt_pareadoN=AA:BB:CC:DD:EE:FF
    mov     w19, #0
5:  adrp    x0, cfg_bt_paired_n
    add     x0, x0, :lo12:cfg_bt_paired_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    adrp    x0, set_bt_keys
    add     x0, x0, :lo12:set_bt_keys
    ldr     x0, [x0, w19, uxtw #3]
    mov     w1, #6
    mul     w1, w19, w1
    adrp    x2, cfg_bt_paired
    add     x2, x2, :lo12:cfg_bt_paired
    add     x2, x2, w1, uxtw
    str     x0, [sp, #24]
    mov     x0, x2
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      set_fmt_mac
    ldr     x0, [sp, #24]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    bl      set_app_str_kv
    add     w19, w19, #1
    b       5b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

set_load_new_prefs:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    adrp    x0, str_k_ssh
    add     x0, x0, :lo12:str_k_ssh
    adrp    x1, cfg_ssh_on
    add     x1, x1, :lo12:cfg_ssh_on
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_ssh_port
    add     x0, x0, :lo12:str_k_ssh_port
    adrp    x1, cfg_ssh_port
    add     x1, x1, :lo12:cfg_ssh_port
    mov     w2, #1
    mov     w3, #65535
    bl      set_load_key
    adrp    x0, str_k_lan_dhcp
    add     x0, x0, :lo12:str_k_lan_dhcp
    adrp    x1, cfg_lan_dhcp
    add     x1, x1, :lo12:cfg_lan_dhcp
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_wifi_dhcp
    add     x0, x0, :lo12:str_k_wifi_dhcp
    adrp    x1, cfg_wifi_dhcp
    add     x1, x1, :lo12:cfg_wifi_dhcp
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_wifi_ssid
    add     x0, x0, :lo12:str_k_wifi_ssid
    adrp    x1, cfg_wifi_ssid
    add     x1, x1, :lo12:cfg_wifi_ssid
    mov     w2, #32
    bl      set_parse_str_key
    adrp    x0, str_k_wifi_enc
    add     x0, x0, :lo12:str_k_wifi_enc
    adrp    x1, cfg_wifi_enc
    add     x1, x1, :lo12:cfg_wifi_enc
    mov     w2, #191
    bl      set_parse_str_key
    mov     w19, #0
1:  cmp     w19, #10
    b.ge    2f
    cmp     w19, #5
    b.ge    3f
    mov     w0, #0
    mov     w1, w19
    b       4f
3:  mov     w0, #1
    sub     w1, w19, #5
4:  bl      set_net_cfg_ptr
    mov     x1, x0
    adrp    x0, set_net_keys
    add     x0, x0, :lo12:set_net_keys
    ldr     x0, [x0, w19, uxtw #3]
    bl      set_load_ip_key
    add     w19, w19, #1
    b       1b
2:  adrp    x0, str_k_font_name
    add     x0, x0, :lo12:str_k_font_name
    adrp    x1, cfg_font_name
    add     x1, x1, :lo12:cfg_font_name
    mov     w2, #47
    bl      set_parse_str_key
    adrp    x0, str_k_font_size
    add     x0, x0, :lo12:str_k_font_size
    adrp    x1, cfg_font_size
    add     x1, x1, :lo12:cfg_font_size
    mov     w2, #12
    mov     w3, #18
    bl      set_load_key
    adrp    x0, font_ui_set_by_name
    add     x0, x0, :lo12:font_ui_set_by_name
    cbz     x0, 5f
    adrp    x0, cfg_font_name
    add     x0, x0, :lo12:cfg_font_name
    ldrb    w0, [x0]
    cbz     w0, 5f
    adrp    x0, cfg_font_name
    add     x0, x0, :lo12:cfg_font_name
    bl      font_ui_set_by_name
5:  adrp    x0, cfg_font_size
    add     x0, x0, :lo12:cfg_font_size
    ldr     w0, [x0]
    bl      font_ui_set_size
    // bt pareados
    adrp    x0, cfg_bt_paired_n
    add     x0, x0, :lo12:cfg_bt_paired_n
    str     wzr, [x0]
    mov     w19, #0
6:  cmp     w19, #4
    b.ge    9f
    adrp    x0, set_bt_keys
    add     x0, x0, :lo12:set_bt_keys
    ldr     x0, [x0, w19, uxtw #3]
    adrp    x1, set_val_buf
    add     x1, x1, :lo12:set_val_buf
    mov     w2, #31
    bl      set_parse_str_key
    cbz     w0, 9f
    adrp    x0, set_val_buf
    add     x0, x0, :lo12:set_val_buf
    bl      set_parse_mac
    cbz     w0, 9f
    add     w19, w19, #1
    b       6b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// set_parse_mac: x0="AA:BB:.." -> guarda em cfg_bt_paired
set_parse_mac:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    sub     sp, sp, #16
    mov     w20, #0
1:  cmp     w20, #6
    b.ge    8f
    mov     w0, #0
    mov     w1, #0
2:  cmp     w1, #2
    b.ge    3f
    ldrb    w2, [x19]
    cmp     w2, #'0'
    b.lt    9f
    cmp     w2, #'9'
    b.le    4f
    cmp     w2, #'A'
    b.lt    9f
    cmp     w2, #'F'
    b.le    5f
    cmp     w2, #'a'
    b.lt    9f
    cmp     w2, #'f'
    b.gt    9f
    sub     w2, w2, #('a'-10)
    b       6f
5:  sub     w2, w2, #('A'-10)
    b       6f
4:  sub     w2, w2, #'0'
6:  lsl     w0, w0, #4
    orr     w0, w0, w2
    add     x19, x19, #1
    add     w1, w1, #1
    b       2b
3:  strb    w0, [sp, x20]
    add     w20, w20, #1
    cmp     w20, #6
    b.ge    8f
    ldrb    w2, [x19]
    cmp     w2, #':'
    b.ne    9f
    add     x19, x19, #1
    b       1b
8:  mov     x0, sp
    bl      set_bt_store_paired
    mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  add     sp, sp, #16
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

settings_save:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, set_cfg_pos
    add     x0, x0, :lo12:set_cfg_pos
    str     xzr, [x0]
    adrp    x0, str_k_volume
    add     x0, x0, :lo12:str_k_volume
    bl      sound_get_volume
    mov     x1, x0
    adrp    x0, str_k_volume
    add     x0, x0, :lo12:str_k_volume
    bl      set_app_kv
    adrp    x0, str_k_startup
    add     x0, x0, :lo12:str_k_startup
    adrp    x1, cfg_startup_snd
    add     x1, x1, :lo12:cfg_startup_snd
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_clicks
    add     x0, x0, :lo12:str_k_clicks
    adrp    x1, cfg_click_snd
    add     x1, x1, :lo12:cfg_click_snd
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_mag
    add     x0, x0, :lo12:str_k_mag
    adrp    x1, cfg_dock_mag
    add     x1, x1, :lo12:cfg_dock_mag
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_labels
    add     x0, x0, :lo12:str_k_labels
    adrp    x1, cfg_dock_labels
    add     x1, x1, :lo12:cfg_dock_labels
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_theme
    add     x0, x0, :lo12:str_k_theme
    adrp    x1, cfg_theme
    add     x1, x1, :lo12:cfg_theme
    ldr     w1, [x1]
    bl      set_app_kv
    // fundo=padrao | incluido:N | arquivo:/caminho
    adrp    x0, str_k_fundo
    add     x0, x0, :lo12:str_k_fundo
    bl      set_app_str
    adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    adrp    x0, str_wp_padrao
    add     x0, x0, :lo12:str_wp_padrao
    bl      set_app_str
    b       3f
1:  adrp    x0, str_wp_incluido
    add     x0, x0, :lo12:str_wp_incluido
    bl      set_app_str
    adrp    x0, wp_builtin
    add     x0, x0, :lo12:wp_builtin
    ldr     w0, [x0]
    bl      set_app_int
    b       3f
2:  adrp    x0, str_wp_arquivo
    add     x0, x0, :lo12:str_wp_arquivo
    bl      set_app_str
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    bl      set_app_str
3:  adrp    x0, str_set_nl
    add     x0, x0, :lo12:str_set_nl
    bl      set_app_str
    adrp    x0, str_k_net
    add     x0, x0, :lo12:str_k_net
    adrp    x1, cfg_net_on
    add     x1, x1, :lo12:cfg_net_on
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_bt
    add     x0, x0, :lo12:str_k_bt
    adrp    x1, cfg_bt_on
    add     x1, x1, :lo12:cfg_bt_on
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_year
    add     x0, x0, :lo12:str_k_year
    adrp    x1, cal_base_year
    add     x1, x1, :lo12:cal_base_year
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_month
    add     x0, x0, :lo12:str_k_month
    adrp    x1, cal_base_month
    add     x1, x1, :lo12:cal_base_month
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_day
    add     x0, x0, :lo12:str_k_day
    adrp    x1, cal_base_day
    add     x1, x1, :lo12:cal_base_day
    ldr     w1, [x1]
    bl      set_app_kv
    adrp    x0, str_k_clock
    add     x0, x0, :lo12:str_k_clock
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x1, [x1]
    bl      set_app_kv
    bl      set_save_new_prefs
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal     // sistema guarda prefs:
    mov     w1, #1                  // settings.cfg imutavel
    str     w1, [x0]                // p/ escrita direta
    adrp    x0, str_settings_cfg
    add     x0, x0, :lo12:str_settings_cfg
    adrp    x1, set_cfg_buf
    add     x1, x1, :lo12:set_cfg_buf
    adrp    x2, set_cfg_pos
    add     x2, x2, :lo12:set_cfg_pos
    ldr     w2, [x2]
    bl      fs_write_file
    mov     w19, w0
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    str     wzr, [x0]
    cbz     w0, 1f
    adrp    x0, str_set_save_fail
    add     x0, x0, :lo12:str_set_save_fail
    bl      set_set_status
    b       9f
1:  adrp    x0, str_set_saved
    add     x0, x0, :lo12:str_set_saved
    bl      set_set_status
9:  cmp     w19, #0
    b.eq    1f
    mov     w0, #-1
    b       2f
1:  mov     w0, #0
2:  ldp     x19, x30, [sp], #16
    ret

// set_parse_key: x0=chave ("volume=") -> x0=valor ou -999999
// procura a chave em set_cfg_buf (set_cfg_len bytes)
set_parse_key:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // chave
    mov     w20, #0                 // comprimento da chave
1:  ldrb    w0, [x19, x20]
    cbz     w0, 2f
    add     w20, w20, #1
    b       1b
2:  adrp    x21, set_cfg_buf
    add     x21, x21, :lo12:set_cfg_buf
    adrp    x0, set_cfg_len
    add     x0, x0, :lo12:set_cfg_len
    ldr     w22, [x0]
    mov     w0, #0                  // pos
3:  add     w1, w0, w20
    cmp     w1, w22
    b.gt    8f
    mov     w2, #0
4:  cmp     w2, w20
    b.ge    5f
    add     w3, w0, w2
    ldrb    w3, [x21, x3]
    ldrb    w4, [x19, x2]
    cmp     w3, w4
    b.ne    6f
    add     w2, w2, #1
    b       4b
5:  add     w0, w0, w20             // pos apos chave
    mov     x1, #0                  // valor
    mov     w2, #0                  // negativo?
    ldrb    w3, [x21, x0]
    cmp     w3, #'-'
    b.ne    7f
    mov     w2, #1
    add     w0, w0, #1
7:  cmp     w0, w22
    b.ge    9f
    ldrb    w3, [x21, x0]
    cmp     w3, #'0'
    b.lt    9f
    cmp     w3, #'9'
    b.gt    9f
    sub     w3, w3, #'0'
    mov     x4, #10
    mul     x1, x1, x4
    add     x1, x1, x3
    add     w0, w0, #1
    b       7b
9:  cbz     w2, 10f
    neg     x1, x1
10: mov     x0, x1
    b       11f
6:  add     w0, w0, #1
    b       3b
8:  movz    x0, #48577
    movk    x0, #65520, lsl #16
    movk    x0, #65535, lsl #32
    movk    x0, #65535, lsl #48
11: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_load_key: x0=chave x1=var word w2=min w3=max
set_load_key:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x1
    mov     w20, w2
    mov     w21, w3
    bl      set_parse_key
    movz    x1, #48577
    movk    x1, #65520, lsl #16
    movk    x1, #65535, lsl #32
    movk    x1, #65535, lsl #48
    cmp     x0, x1
    b.eq    9f
    cmp     w0, w20
    b.lt    9f
    cmp     w0, w21
    b.gt    9f
    str     w0, [x19]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


// set_find_key: x0=chave -> x0=ptr valor em set_cfg_buf ou 0
// (procura a chave em qualquer posicao, como set_parse_key)
set_find_key:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, #0
1:  ldrb    w0, [x19, x20]
    cbz     w0, 2f
    add     w20, w20, #1
    b       1b
2:  adrp    x21, set_cfg_buf
    add     x21, x21, :lo12:set_cfg_buf
    adrp    x0, set_cfg_len
    add     x0, x0, :lo12:set_cfg_len
    ldr     w22, [x0]
    mov     w0, #0
3:  add     w1, w0, w20
    cmp     w1, w22
    b.gt    8f
    mov     w2, #0
4:  cmp     w2, w20
    b.ge    5f
    add     w3, w0, w2
    ldrb    w3, [x21, x3]
    ldrb    w4, [x19, x2]
    cmp     w3, w4
    b.ne    6f
    add     w2, w2, #1
    b       4b
5:  add     w0, w0, w20
    add     x0, x21, x0
    b       9f
6:  add     w0, w0, #1
    b       3b
8:  mov     x0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// set_str_prefix: x0=str x1=prefixo -> w0=1 se comeca por ele
set_str_prefix:
    mov     w2, #0
1:  ldrb    w3, [x1, x2]
    cbz     w3, 2f
    ldrb    w4, [x0, x2]
    cmp     w3, w4
    b.ne    3f
    add     w2, w2, #1
    b       1b
2:  mov     w0, #1
    ret
3:  mov     w0, #0
    ret

// set_load_fundo: le fundo= de set_cfg_buf para wp_* e aplica
// com wp_restore (arquivo sumido -> padrao, sem crash/gravar)
set_load_fundo:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, str_k_fundo
    add     x0, x0, :lo12:str_k_fundo
    bl      set_find_key
    cbz     x0, 9f
    mov     x19, x0                 // valor
    mov     x0, x19
    adrp    x1, str_wp_incluido
    add     x1, x1, :lo12:str_wp_incluido
    bl      set_str_prefix
    cbz     w0, 1f
    ldrb    w0, [x19, #9]           // digito apos "incluido:"
    sub     w0, w0, #'0'
    cmp     w0, #0
    b.lt    7f
    cmp     w0, #4
    b.ge    7f
    adrp    x1, wp_builtin
    add     x1, x1, :lo12:wp_builtin
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, wp_kind
    add     x1, x1, :lo12:wp_kind
    str     w0, [x1]
    b       8f
1:  mov     x0, x19
    adrp    x1, str_wp_arquivo
    add     x1, x1, :lo12:str_wp_arquivo
    bl      set_str_prefix
    cbz     w0, 7f                  // "padrao"/desconhecido
    add     x19, x19, #8            // caminho apos "arquivo:"
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    mov     w1, #0
2:  cmp     w1, #255
    b.ge    3f
    ldrb    w2, [x19, x1]
    cbz     w2, 3f
    cmp     w2, #10
    b.eq    3f
    cmp     w2, #13
    b.eq    3f
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       2b
3:  strb    wzr, [x0, x1]
    cbz     w1, 7f
    mov     w0, #2
    adrp    x1, wp_kind
    add     x1, x1, :lo12:wp_kind
    str     w0, [x1]
8:  bl      wp_restore
    b       9f
7:  adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind            // padrao explicito
    str     wzr, [x0]
    adrp    x0, wp_cache_valid
    add     x0, x0, :lo12:wp_cache_valid
    str     wzr, [x0]
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    strb    wzr, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

settings_load:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, str_settings_cfg
    add     x0, x0, :lo12:str_settings_cfg
    adrp    x1, set_cfg_buf
    add     x1, x1, :lo12:set_cfg_buf
    mov     w2, #2047
    bl      fs_read_file
    cmp     w0, #0
    b.ge    1f
    adrp    x0, str_settings_legado
    add     x0, x0, :lo12:str_settings_legado   // compat: raiz antiga
    adrp    x1, set_cfg_buf
    add     x1, x1, :lo12:set_cfg_buf
    mov     w2, #2047
    bl      fs_read_file
    cmp     w0, #0
    b.lt    9f                      // sem SD/config: padroes
1:
    adrp    x1, set_cfg_len
    add     x1, x1, :lo12:set_cfg_len
    str     w0, [x1]
    adrp    x0, str_k_volume
    add     x0, x0, :lo12:str_k_volume
    bl      set_parse_key
    movz    x1, #48577
    movk    x1, #65520, lsl #16
    movk    x1, #65535, lsl #32
    movk    x1, #65535, lsl #48
    cmp     x0, x1
    b.eq    1f
    bl      sound_set_volume
1:  adrp    x0, str_k_startup
    add     x0, x0, :lo12:str_k_startup
    adrp    x1, cfg_startup_snd
    add     x1, x1, :lo12:cfg_startup_snd
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_clicks
    add     x0, x0, :lo12:str_k_clicks
    adrp    x1, cfg_click_snd
    add     x1, x1, :lo12:cfg_click_snd
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_mag
    add     x0, x0, :lo12:str_k_mag
    adrp    x1, cfg_dock_mag
    add     x1, x1, :lo12:cfg_dock_mag
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_labels
    add     x0, x0, :lo12:str_k_labels
    adrp    x1, cfg_dock_labels
    add     x1, x1, :lo12:cfg_dock_labels
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_theme
    add     x0, x0, :lo12:str_k_theme
    adrp    x1, cfg_theme
    add     x1, x1, :lo12:cfg_theme
    mov     w2, #0
    mov     w3, #2
    bl      set_load_key
    bl      set_load_fundo           // plano de fundo + wp_restore
    adrp    x0, str_k_net
    add     x0, x0, :lo12:str_k_net
    adrp    x1, cfg_net_on
    add     x1, x1, :lo12:cfg_net_on
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_bt
    add     x0, x0, :lo12:str_k_bt
    adrp    x1, cfg_bt_on
    add     x1, x1, :lo12:cfg_bt_on
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    adrp    x0, str_k_year
    add     x0, x0, :lo12:str_k_year
    adrp    x1, cal_base_year
    add     x1, x1, :lo12:cal_base_year
    mov     w2, #2020
    movz    w3, #2099
    bl      set_load_key
    adrp    x0, str_k_month
    add     x0, x0, :lo12:str_k_month
    adrp    x1, cal_base_month
    add     x1, x1, :lo12:cal_base_month
    mov     w2, #1
    mov     w3, #12
    bl      set_load_key
    adrp    x0, str_k_day
    add     x0, x0, :lo12:str_k_day
    adrp    x1, cal_base_day
    add     x1, x1, :lo12:cal_base_day
    mov     w2, #1
    mov     w3, #31
    bl      set_load_key
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w0, [x0]
    adrp    x1, cal_view_year
    add     x1, x1, :lo12:cal_view_year
    str     w0, [x1]
    adrp    x0, cal_base_month
    add     x0, x0, :lo12:cal_base_month
    ldr     w0, [x0]
    adrp    x1, cal_view_month
    add     x1, x1, :lo12:cal_view_month
    str     w0, [x1]
    bl      set_load_new_prefs
    adrp    x0, str_k_clock
    add     x0, x0, :lo12:str_k_clock
    bl      set_parse_key
    movz    x1, #48577
    movk    x1, #65520, lsl #16
    movk    x1, #65535, lsl #32
    movk    x1, #65535, lsl #48
    cmp     x0, x1
    b.eq    9f
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    str     x0, [x1]
9:  ldp     x19, x30, [sp], #16
    ret

.section .rodata,"a",@progbits
str_set_title:    .asciz "Configura\347\365es"
str_settings_cfg: .asciz "/Sistema/Configura\303\247\303\265es/settings.cfg"
str_settings_legado: .asciz "settings.cfg"
str_set_nl:       .asciz "\n"
str_k_volume:  .asciz "volume="
str_k_startup: .asciz "arranque="
str_k_clicks:  .asciz "cliques="
str_k_mag:     .asciz "magnificacao="
str_k_labels:  .asciz "etiquetas="
str_k_theme:   .asciz "tema="
str_k_fundo:   .asciz "fundo="
str_wp_padrao: .asciz "padrao"
str_wp_incluido: .asciz "incluido:"
str_wp_arquivo: .asciz "arquivo:"
str_k_net:     .asciz "rede="
str_k_bt:      .asciz "bluetooth="
str_k_year:    .asciz "ano="
str_k_month:   .asciz "mes="
str_k_day:     .asciz "dia="
str_k_clock:   .asciz "relogio_seg="
.align 3
set_sec_names:
    .quad str_sec_net, str_sec_wifi, str_sec_bt, str_sec_sound
    .quad str_sec_look, str_sec_time, str_sec_store, str_sec_apps
    .quad str_sec_fonts, str_sec_about, str_sec_lang
    .quad str_users_title, str_sec_ssh, str_sec_browser
set_sec_names_en:
    .quad str_sec_net_en, str_sec_wifi, str_sec_bt, str_sec_sound_en
    .quad str_sec_look_en, str_sec_time_en, str_sec_store_en
    .quad str_sec_apps_en, str_sec_fonts_en, str_sec_about_en
    .quad str_sec_lang_en, str_sec_users_en, str_sec_ssh
    .quad str_sec_browser_en
set_sec_subs:
    .quad str_sub_net, str_sub_wifi, str_sub_bt, str_sub_sound
    .quad str_sub_look, str_sub_time, str_sub_store, str_sub_apps
    .quad str_sub_fonts, str_sub_about, str_sub_lang
    .quad str_users_sub, str_sub_ssh, str_sub_browser
set_sec_subs_en:
    .quad str_sub_net_en, str_sub_wifi_en, str_sub_bt
    .quad str_sub_sound_en, str_sub_look_en, str_sub_time_en
    .quad str_sub_store_en, str_sub_apps_en, str_sub_fonts_en
    .quad str_sub_about_en, str_sub_lang
    .quad str_sub_users_en, str_sub_ssh_en, str_sub_browser_en
str_sub_wifi_en:  .asciz "Driver SDIO: real status"
str_sub_sound_en: .asciz "PWM audio on the headphone jack"
str_sub_look_en:  .asciz "Theme, wallpaper and dock"
str_sub_time_en:  .asciz "No RTC: adjustable base + uptime"
str_sub_store_en: .asciz "PiOSFS on SD card partition 2"
str_sub_apps_en:  .asciz ".pia apps installed in /Sistema/Aplicativos"
str_sub_fonts_en: .asciz "System and installed fonts"
str_sub_about_en: .asciz "About this system"
str_sub_net_en:   .asciz "Ethernet LAN9514 over USB, DHCP"
set_sec_colors:     // topo (14) + fundo (14)
    .word 0x0035A4BC, 0x005E9EB8, 0x003A74B8, 0x00E86A55
    .word 0x00E8A83A, 0x008E7AA3, 0x0035A468, 0x0035A4BC
    .word 0x008E5AA3, 0x009FB0B4, 0x0035A468, 0x00E86A55
    .word 0x003A74B8, 0x0035A4BC
    .word 0x001E6E7A, 0x002E6E8E, 0x0020508A, 0x00A93424
    .word 0x00B96A1E, 0x006B5A7A, 0x001E7A4F, 0x001E6E7A
    .word 0x005A2E7A, 0x005A5A5A, 0x001E7A4F, 0x00A93424
    .word 0x0020508A, 0x000E5A7A
str_sec_users_en: .asciz "Users"
str_sec_ssh:      .asciz "SSH"
str_sub_ssh:      .asciz "Acesso remoto a este sistema"
str_sub_ssh_en:   .asciz "Remote access to this system"
str_ssh_on:       .asciz "Ativar servidor SSH"
str_ssh_state_off: .asciz "Desligado"
str_ssh_state_wait: .asciz "A aguardar rede"
str_ssh_state_on: .asciz "A escutar"
str_ssh_state_client: .asciz "Cliente ligado"
str_ssh_port:     .asciz "Porta"
str_ssh_note1:    .asciz "Shell, SFTP e SCP com usu\341rio e senha (sem chave de cliente)."
str_ssh_note2:    .asciz "Acesso com usu\341rio e senha: guard e administradores."
str_ssh_note3:    .asciz "Um cliente de cada vez. Desligado por padr\343o."
str_ssh_saved_on: .asciz "SSH ativado e guardado."
str_ssh_saved_off: .asciz "SSH desligado e guardado."
str_ssh_port_saved: .asciz "Porta SSH guardada e aplicada."
str_ssh_port_bad: .asciz "Porta inv\341lida: use um n\372mero de 1 a 65535."
str_k_ssh:        .asciz "ssh="
str_k_ssh_port:   .asciz "ssh_porta="
str_sub_users_en: .asciz "Accounts, administrators and passwords"
str_sec_net:   .asciz "Rede"
str_sec_wifi:  .asciz "Wi-Fi"
str_sec_bt:    .asciz "Bluetooth"
str_sec_sound: .asciz "Som"
str_sec_look:  .asciz "Apar\352ncia"
str_sec_time:  .asciz "Data e hora"
str_sec_store: .asciz "Armazenamento"
str_sec_apps:  .asciz "Aplicativos"
str_sec_fonts: .asciz "Fontes"
str_sec_about: .asciz "Sobre"
str_sub_net:   .asciz "Ethernet LAN9514 por USB, DHCP"
str_sub_wifi:  .asciz "Driver SDIO: estado real"
str_sub_bt:    .asciz "HCI por mini-UART (BCM43438)"
str_sub_sound: .asciz "\301udio PWM na sa\355da de fones de ouvido"
str_sub_look:  .asciz "Tema, plano de fundo e dock"
str_sub_time:  .asciz "Sem RTC: base ajust\341vel + uptime"
str_sub_store: .asciz "PiOSFS na parti\347\343o 2 do cart\343o SD"
str_sub_apps:  .asciz "Aplicativos .pia instalados em /Sistema/Aplicativos"
str_sub_fonts: .asciz "Fonte do sistema e instaladas"
str_sub_about: .asciz "Sobre este sistema"
str_apps_dir:  .asciz "Aplicativos"
str_apps_prefix: .asciz "/Sistema/Aplicativos/"
str_btn_uninstall: .asciz "Desinstalar"
str_btn_install: .asciz "Instalar"
str_btn_protegido: .asciz "Protegido"
str_btn_anterior: .asciz "<"
str_btn_proxima: .asciz ">"
str_btn_restaurar: .asciz "Restaurar aplicativos padr\343o"
str_pagina: .asciz "P\341gina "
str_apps_fabrica_pia: .asciz "F\341brica \267 .pia em assembly"
str_apps_fabrica_interno: .asciz "F\341brica \267 m\363dulo do sistema"
str_apps_protegido: .asciz "F\341brica \267 protegido do sistema"
str_apps_nao_instalado: .asciz "F\341brica \267 n\343o instalado"
str_apps_utilizador: .asciz "Do usu\341rio \267 .pia"
str_apps_installed: .asciz "Aplicativo instalado."
str_apps_restored: .asciz "Aplicativos padr\343o restaurados."
str_apps_restore_err: .asciz "N\343o foi poss\355vel restaurar tudo."
str_apps_protegido_err: .asciz "Aplicativo protegido: n\343o desinstala."
str_btn_open_app: .asciz "Abrir"
str_pia_ext:    .asciz ".pia"
str_apps_opened: .asciz "Aplicativo aberto na janela do sistema."
str_apps_open_err: .asciz "Nao foi possivel abrir o aplicativo."
str_apps_none: .asciz "Nenhum aplicativo instalado."
str_apps_none2: .asciz "Abra um arquivo .pia no Gerenciador de arquivos."
str_apps_uninstalled: .asciz "Aplicativo desinstalado."
str_apps_uninstall_err: .asciz "Nao foi possivel desinstalar."
str_set_state: .asciz "Estado"
str_set_net_on: .asciz "Conex\343o Ethernet"
str_set_net_ok: .asciz "Conectada, IP por DHCP"
str_set_net_dhcp: .asciz "Sem IP (DHCP/link?)"
str_set_net_none: .asciz "N\343o inicializada"
str_set_mac:   .asciz "MAC"
str_set_ip:    .asciz "Endere\347o IP"
str_set_mask:  .asciz "M\341scara"
str_set_gw:    .asciz "Gateway"
str_set_dns:   .asciz "DNS"
str_set_speed: .asciz "Velocidade (Mbit/s)"
str_set_dhcp_renew: .asciz "Renovar DHCP"
str_set_dhcp_renewing: .asciz "Renovando DHCP..."
str_set_net_starting: .asciz "Inicializando Ethernet..."
str_set_net_off: .asciz "Ethernet desligada (sem polling na interface)"
str_set_net_note: .asciz "Conex\365es seguras (HTTPS e e-mail): ativas, com verifica\347\343o de certificado."
str_set_net_tls:  .asciz "Para o certificado ser aceito, a data e a hora precisam estar certas."
str_set_wifi_none: .asciz "Wi-Fi desligado"
str_wifi_no_driver: .asciz "Sem driver Wi-Fi (lista vazia)"
str_wifi_networks: .asciz "Redes dispon\355veis"
str_wifi_refresh: .asciz "Atualizar"
str_wifi_secure: .asciz "Protegida"
str_wifi_wpa2: .asciz "WPA2"
str_wifi_wpa3: .asciz "WPA3"
str_wifi_mixed: .asciz "WPA2/3"
str_wifi_pass_short: .asciz "Senha WPA: 8 a 63 caracteres."
str_wifi_open: .asciz "Aberta"
str_wifi_empty1: .asciz "Nenhuma rede encontrada."
str_wifi_empty2: .asciz "Sem firmware/driver: ver /Sistema/Firmware."
str_wifi_empty3: .asciz "Toque em Atualizar para procurar outra vez."
str_wifi_empty_status: .asciz "Nenhuma rede encontrada."
str_wifi_known: .asciz "Rede conhecida guardada:"
str_wifi_pass: .asciz "Senha"
str_wifi_show: .asciz "Mostrar"
str_wifi_hide: .asciz "Ocultar"
str_wifi_connect: .asciz "Ligar"
str_wifi_advanced: .asciz "Avan\347ado (IP manual)"
str_wifi_back: .asciz "Voltar \340s redes"
str_wifi_forget: .asciz "Esquecer rede"
str_wifi_note: .asciz "A senha fica guardada cifrada, nunca em texto simples."
str_wifi_adv_note: .asciz "IP manual do Wi-Fi: aplicado ao ligar (DHCP ou fixo)."
str_wifi_saved_no_driver: .asciz "Rede guardada (senha cifrada)."
str_wifi_save_fail: .asciz "N\343o foi poss\355vel guardar a rede."
str_wifi_forgotten: .asciz "Rede conhecida esquecida."
str_wifi_info: .asciz "PiOS-ASM Wi-Fi senha v1"
str_set_bt_on: .asciz "Bluetooth"
str_set_bt_ok: .asciz "HCI responde"
str_set_bt_none: .asciz "Sem resposta HCI"
str_set_bt_addr: .asciz "Endere\347o"
str_set_bt_hci: .asciz "Vers\343o HCI"
str_set_bt_manuf: .asciz "Fabricante"
str_set_bt_note1: .asciz "Sem patchram BCM43430A1.hcd carregado:"
str_set_bt_note2: .asciz "funcionalidade limitada ao HCI b\341sico."
str_set_bt_probed: .asciz "Verifica\347\343o HCI conclu\355da."
str_set_bt_off: .asciz "Bluetooth desligado (BT_ON=0)."
str_set_volume: .asciz "Volume geral"
str_set_startup: .asciz "Som de inicializa\347\343o"
str_set_clicks: .asciz "Cliques da interface"
str_set_test: .asciz "Testar som"
str_set_test_done: .asciz "Tocando melodia de teste."
str_set_sound_note: .asciz "O volume \351 aplicado j\341 e fica salvo."
str_set_theme: .asciz "Tema da \341rea de trabalho"
str_set_theme0: .asciz "Petr\363leo"
str_set_theme1: .asciz "Noite"
str_set_theme2: .asciz "\302mbar"
str_set_mag: .asciz "Amplia\347\343o do dock"
str_set_labels: .asciz "R\363tulos do dock"
str_set_wallpaper: .asciz "Plano de fundo"
str_set_wp_padrao: .asciz "Padr\343o"
str_set_wp_choose: .asciz "Escolher imagem..."
str_set_wp_default: .asciz "Voltar ao padr\343o"
str_set_wp_applied: .asciz "Plano de fundo aplicado."
str_set_wp_fail: .asciz "N\343o foi poss\355vel aplicar esse fundo."
str_set_wp_choose_hint: .asciz "Escolha em Arquivos."
str_set_look_note: .asciz "Teclas: f fundo inclu\355do, i imagem, 0 padr\343o. Fica salvo."
str_set_year: .asciz "Ano"
str_set_month: .asciz "M\352s"
str_set_day: .asciz "Dia"
str_set_hour: .asciz "Hora"
str_set_min: .asciz "Minuto"
str_set_minus: .asciz "-"
str_set_plus: .asciz "+"
str_set_time_note: .asciz "Base do Calend\341rio/Rel\363gio; sem RTC, perde-se sem salvar."
str_set_piosfs: .asciz "PiOSFS v4"
str_set_store_ok: .asciz "Montado (parti\347\343o 2)"
str_set_store_none: .asciz "Sem PiOSFS (SD/parti\347\343o 2?)"
str_set_used: .asciz "Usado"
str_set_free: .asciz "Livre"
str_set_files_n: .asciz "Arquivos (total)"
str_cat_apps: .asciz "Aplicativos (.pia)"
str_cat_img: .asciz "Imagens"
str_cat_audio: .asciz "Audio e musica"
str_cat_video: .asciz "Video"
str_cat_docs: .asciz "Documentos"
.align 3
set_cat_names:
    .quad str_cat_apps, str_cat_img, str_cat_audio
    .quad str_cat_video, str_cat_docs
str_set_trash_n: .asciz "Na lixeira"
str_set_open_files: .asciz "Abrir Arquivos"
str_set_open_trash: .asciz "Abrir Lixeira"
str_set_about_name: .asciz "PiOS-ASM"
str_set_about_ver: .asciz "Vers\343o 0.13 - 19 aplicativos"
str_set_cpu: .asciz "Processador"
str_set_cpu_v: .asciz "BCM2837 Cortex-A53 (Pi 3)"
str_set_arch: .asciz "Arquitetura"
str_set_arch_v: .asciz "AArch64, 100% assembly"
str_set_ram: .asciz "Mem\363ria"
str_set_ram_v: .asciz "1 GB (Raspberry Pi 3)"
str_set_apps: .asciz "Interface"
str_set_apps_v: .asciz "Dock, gaveta, janelas"
str_set_creator: .asciz "Desenvolvido por tiagoclc."
str_set_license1: .asciz "C\363digo do PiOS-ASM: licen\347a MIT."
str_set_license2: .asciz "Firmware oficial Raspberry Pi e licen\347as de terceiros"
str_set_license3: .asciz "s\343o separados e est\343o na parti\347\343o de inicializa\347\343o."
str_set_credits: .asciz "Fonte DejaVu Sans (licen\347a livre inclu\355da)."
str_set_saved: .asciz "Salvo em Sistema/Configura\347\365es."
str_set_save_fail: .asciz "Sem PiOSFS: n\343o salvou."


str_set_dhcp: .asciz "DHCP autom\341tico"
str_set_apply: .asciz "Aplicar"
str_set_net_applied: .asciz "Rede manual aplicada e guardada."
str_set_net_dhcp_on: .asciz "DHCP ligado: a renovar endere\347o."
str_set_wifi_dhcp_saved: .asciz "DHCP do Wi-Fi: aplicado ao ligar."
str_set_net_bad_ip: .asciz "Endere\347o inv\341lido: usa 4 n\372meros 0-255 com pontos."
str_set_net_bad_mask: .asciz "M\341scara inv\341lida: ex. 255.255.255.0."
str_set_net_bad_gw: .asciz "Gateway fora da sub-rede do IP/m\341scara."
str_set_bt_search: .asciz "Procurar dispositivos"
str_set_bt_found: .asciz "Encontrados"
str_set_bt_none_found: .asciz "Nenhum ainda. Toca em Procurar dispositivos."
str_set_bt_paired: .asciz "Pareados / guardados"
str_set_bt_no_paired: .asciz "Nenhum dispositivo guardado."
str_set_bt_pair: .asciz "Parear"
str_set_bt_unpair: .asciz "Desparear"
str_set_bt_searching: .asciz "A procurar dispositivos Bluetooth..."
str_set_bt_searched: .asciz "Procura conclu\355da."
str_set_bt_off_msg: .asciz "Liga o Bluetooth primeiro."
str_set_bt_paired_ok: .asciz "Dispositivo pareado e guardado."
str_set_bt_pair_fail: .asciz "Pareamento falhou; ficou guardado."
str_set_bt_saved_only: .asciz "Guardado. Pareamento HCI ainda n\343o ligado."
str_set_bt_unpaired: .asciz "Dispositivo despareado."
str_bt_tipo_pc: .asciz "Computador"
str_bt_tipo_tel: .asciz "Telefone"
str_bt_tipo_audio: .asciz "A\372dio"
str_bt_tipo_outro: .asciz "Dispositivo"
str_set_font_row: .asciz "Fonte do sistema..."
str_set_font_default: .asciz "DejaVu Sans (padr\343o)"
str_set_font_use: .asciz "Usar esta fonte"
str_set_font_install: .asciz "Instalar fonte..."
str_set_font_remove: .asciz "Remover"
str_set_font_install_q: .asciz "Instalar esta fonte?"
str_set_yes: .asciz "Sim"
str_set_no: .asciz "N\343o"
str_set_font_applied: .asciz "Fonte da interface aplicada e guardada."
str_set_font_pick: .asciz "Escolhe um arquivo .ttf ou .otf."
str_set_font_removed: .asciz "Fonte instalada removida."
str_set_font_builtin_no: .asciz "Fonte padr\343o do sistema: n\343o se desinstala."
str_set_font_installed: .asciz "Fonte instalada em Sistema/Fontes."
str_set_font_cancelled: .asciz "Instala\347\343o cancelada."
str_set_font_no_engine: .asciz "Motor de fontes ainda n\343o ligado."
str_set_font_builtin: .asciz "Inclu\355das: DejaVu, Carlito, Liberation, Noto, Lato."
str_set_font_size_saved: .asciz "Tamanho da fonte guardado."
str_bt_bonds_path: .asciz "/Sistema/Configura\303\247\303\265es/bluetooth.bonds"
str_k_lan_dhcp: .asciz "lan_dhcp="
str_k_wifi_dhcp: .asciz "wifi_dhcp="
str_k_wifi_ssid: .asciz "wifi_rede="
str_k_wifi_enc: .asciz "wifi_senha_enc="
str_k_font_name: .asciz "fonte_ui="
str_k_font_size: .asciz "fonte_tamanho="
str_k_lan_ip: .asciz "lan_ip="
str_k_lan_mask: .asciz "lan_mascara="
str_k_lan_gw: .asciz "lan_gateway="
str_k_lan_dns1: .asciz "lan_dns1="
str_k_lan_dns2: .asciz "lan_dns2="
str_k_wifi_ip: .asciz "wifi_ip="
str_k_wifi_mask: .asciz "wifi_mascara="
str_k_wifi_gw: .asciz "wifi_gateway="
str_k_wifi_dns1: .asciz "wifi_dns1="
str_k_wifi_dns2: .asciz "wifi_dns2="
str_k_bt1: .asciz "bt_pareado1="
str_k_bt2: .asciz "bt_pareado2="
str_k_bt3: .asciz "bt_pareado3="
str_k_bt4: .asciz "bt_pareado4="
str_net_lbl_ip: .asciz "Endere\347o IP"
str_net_lbl_mask: .asciz "M\341scara"
str_net_lbl_gw: .asciz "Gateway"
str_net_lbl_dns1: .asciz "DNS prim\341rio"
str_net_lbl_dns2: .asciz "DNS secund\341rio"
str_font_sz12: .asciz "12 px"
str_font_sz15: .asciz "15 px"
str_font_sz18: .asciz "18 px"
.align 3
set_net_labels:
    .quad str_net_lbl_ip, str_net_lbl_mask, str_net_lbl_gw
    .quad str_net_lbl_dns1, str_net_lbl_dns2
set_net_keys:
    .quad str_k_lan_ip, str_k_lan_mask, str_k_lan_gw
    .quad str_k_lan_dns1, str_k_lan_dns2
    .quad str_k_wifi_ip, str_k_wifi_mask, str_k_wifi_gw
    .quad str_k_wifi_dns1, str_k_wifi_dns2
set_bt_keys:
    .quad str_k_bt1, str_k_bt2, str_k_bt3, str_k_bt4
set_font_sizes:
    .quad str_font_sz12, str_font_sz15, str_font_sz18
set_font_size_vals:
    .word 12, 15, 18

.section .data,"aw",@progbits
.align 3
cfg_net_on:     .word 1
cfg_lan_dhcp:   .word 1
cfg_wifi_dhcp:  .word 1
cfg_lan_ip:     .byte 192,168,0,50
cfg_lan_mask:   .byte 255,255,255,0
cfg_lan_gw:     .byte 192,168,0,1
cfg_lan_dns1:   .byte 192,168,0,1
cfg_lan_dns2:   .byte 8,8,8,8
cfg_wifi_ip:    .byte 192,168,0,60
cfg_wifi_mask:  .byte 255,255,255,0
cfg_wifi_gw:    .byte 192,168,0,1
cfg_wifi_dns1:  .byte 192,168,0,1
cfg_wifi_dns2:  .byte 8,8,8,8
cfg_bt_paired_n: .word 0
cfg_font_size:  .word 15
set_net_focus:  .word -1
set_net_fields_y: .word 196
set_ssh_focus:  .word 0
set_font_sel:   .word -1
set_font_first: .word 0
cfg_bt_on:      .word 0
cfg_startup_snd: .word 1
cfg_click_snd:  .word 1
cfg_dock_mag:   .word 1
cfg_dock_labels: .word 1
cfg_theme:      .word 0
set_section:    .word 0
wifi_sel:       .word -1
wifi_focus:     .word 0
wifi_pass_show: .word 0
wifi_advanced:  .word 0
// wifi_connected definido em net.S (seccao TCP)
wifi_scan_n:    .word 0
wifi_list_first: .word 0
set_apps_page:  .word 0
set_status:     .quad 0
set_status_section: .word -1

.section .bss,"aw",@nobits
.align 3
set_hit_n:      .word 0
set_fields_init: .word 0
set_lan_fields: .space 80
set_wifi_fields: .space 80
cfg_bt_paired:  .space 24
cfg_wifi_ssid:  .space 33
cfg_wifi_enc:   .space 192
wifi_scan_names: .space 1056
wifi_scan_signal: .space 32
wifi_scan_secure: .space 32
wifi_scan_bssid: .space 192
wifi_scan_chan:  .space 32
wifi_scan_auth:  .space 32
wifi_scan_akm:   .space 128
wifi_scan_cipher:.space 128
wifi_conn_str:  .space 96
wifi_pass_buf:  .space 64
wifi_pass_disp: .space 64
wifi_tmp_str:   .space 32
wifi_key:       .space 32
wifi_ikm:       .space 48
wifi_nonce:     .space 12
wifi_cipher:    .space 64
wifi_tag:       .space 16
set_bt_addr_tmp: .space 8
cfg_font_name:  .space 48
set_font_pending: .space 192
set_font_pending_name: .space 64
set_vol_x:      .word 0
set_vol_w:      .word 0
set_cfg_len:    .word 0
set_cfg_pos:    .quad 0
set_hits:       .space 44*20
set_val_buf:    .space 96
set_ssh_port_buf: .space 32
set_net_struct: .space 24
set_bt_bonds_buf: .space 1024
set_num_buf:    .space 32
set_cfg_buf:    .space 2048
set_space_buf:  .space 32
set_apps_dirents: .space 16*288
set_apps_count: .word 0
set_apps_path:  .space 256
set_apps_name:  .space 64
switch_anim_active: .word 0
set_sw_anim:    .space 48*24

.section .text,"ax",@progbits

.section .bss,"aw",@nobits
set_fs_stats: .space 56
.section .text,"ax",@progbits

// set_apps_confirm_gate: w0=linha; desinstalar pede
// confirmacao, instalar e direto.
set_apps_confirm_gate:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #18
    b.ge    1f
    mov     w0, w19
    bl      pia_wm_factory_entry
    cbz     x0, 2f                  // nao instalado: instala
1:  adrp    x0, set_uninstall_pending
    add     x0, x0, :lo12:set_uninstall_pending
    add     w1, w19, #1
    str     w1, [x0]
    b       9f
2:  mov     w0, w19
    bl      set_install_uninstall_app
9:  ldp     x19, x30, [sp], #16
    ret

// set_restore_selected: instala so os marcados na mascara
set_restore_selected:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #0
    mov     w20, #0
1:  cmp     w19, #18
    b.ge    2f
    adrp    x0, set_restore_mask
    add     x0, x0, :lo12:set_restore_mask
    ldr     w0, [x0]
    mov     w1, #1
    lsl     w1, w1, w19
    tst     w0, w1
    b.eq    3f
    mov     w0, w19
    bl      pia_factory_install_one
    cbnz    w0, 3f
    add     w20, w20, #1
3:  add     w19, w19, #1
    b       1b
2:  bl      pia_wm_refresh
    bl      dock_rebuild
    adrp    x0, set_restore_mode
    add     x0, x0, :lo12:set_restore_mode
    str     wzr, [x0]
    adrp    x0, str_apps_restored
    add     x0, x0, :lo12:str_apps_restored
    bl      set_set_status
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.section .rodata,"a",@progbits
str_check_on: .asciz "[x] Restaurar"
str_check_off: .asciz "[ ] Restaurar"
str_btn_restore_sel: .asciz "Restaurar selecionados"
str_btn_restore_all: .asciz "Todos"
str_btn_back2: .asciz "Voltar"
str_confirm_uninstall: .asciz "Desinstalar este aplicativo?"
str_confirm_uninstall2: .asciz "Some da gaveta e do dock. Pode restaurar depois."
str_btn_desinstalar_conf: .asciz "Desinstalar"
str_btn_cancelar_conf: .asciz "Cancelar"
.section .bss,"aw",@nobits
set_restore_mode: .word 0
set_restore_mask: .word 0
set_uninstall_pending: .word 0
.section .text,"ax",@progbits

// ---- Idioma / Language ----
set_draw_lang:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #240
    bl      set_card
    add     w0, w24, #18
    add     w1, w20, #96
    adrp    x2, str_lang_note
    add     x2, x2, :lo12:str_lang_note
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w24, #18
    add     w1, w20, #140
    mov     w2, #220
    adrp    x3, str_lang_pt
    add     x3, x3, :lo12:str_lang_pt
    mov     w4, #35
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    ldr     w0, [x0]
    mov     w5, #1
    cbz     w0, 1f
    mov     w5, #0
1:  add     w0, w24, #18
    bl      set_btn
    add     w0, w24, #254
    add     w1, w20, #140
    mov     w2, #220
    adrp    x3, str_lang_en
    add     x3, x3, :lo12:str_lang_en
    mov     w4, #36
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    ldr     w0, [x0]
    mov     w5, #0
    cbz     w0, 1f
    mov     w5, #1
1:  add     w0, w24, #254
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #210
    adrp    x2, str_lang_note2
    add     x2, x2, :lo12:str_lang_note2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       set_draw_done

.section .rodata,"a",@progbits
str_sec_lang: .asciz "Idioma"
str_sec_lang_en: .asciz "Language"
str_sec_net_en: .asciz "Network"
str_sec_sound_en: .asciz "Sound"
str_sec_look_en: .asciz "Appearance"
str_sec_time_en: .asciz "Date & Time"
str_sec_store_en: .asciz "Storage"
str_sec_apps_en: .asciz "Applications"
str_sec_fonts_en: .asciz "Fonts"
str_sec_about_en: .asciz "About"
str_sub_lang: .asciz "Portugues (Brasil) ou English"
str_lang_note: .asciz "Idioma da interface / Interface language:"
str_lang_pt: .asciz "Portugues (Brasil)"
str_lang_en: .asciz "English"
str_lang_note2: .asciz "A escolha fica guardada nas preferencias."
str_set_hora_fmt: .asciz "Formato da hora:"
str_fmt_24: .asciz "24 horas"
str_fmt_12: .asciz "12 horas"
str_k_hora12: .asciz "hora12="
str_k_idioma: .asciz "idioma="
.section .bss,"aw",@nobits
.align 3
cfg_idioma: .word 0
.section .text,"ax",@progbits

// ---------- Navegador (v0.13) ----------
// Preferencias vivem no browser.S (arquivo do utilizador);
// aqui so controlos reais sobre browser_pref_*.
set_draw_browser:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w24                // dx
    mov     w20, w20                // cy (ja)
    mov     w21, w25                // dw
    bl      browser_prefs_load
    mov     w0, w19
    add     w1, w20, #76
    mov     w2, w21
    mov     w3, #400
    bl      set_card
    // pagina inicial (botao cicla presets)
    add     w0, w19, #18
    add     w1, w20, #92
    adrp    x2, str_br_home
    add     x2, x2, :lo12:str_br_home
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    mov     w0, #4
    bl      browser_pref_get        // x0=texto
    mov     x3, x0
    add     w0, w19, #18
    add     w1, w20, #116
    sub     w2, w21, #36
    mov     w4, #520
    mov     w5, #0
    bl      set_btn
    // motor de pesquisa
    add     w0, w19, #18
    add     w1, w20, #166
    adrp    x2, str_br_search
    add     x2, x2, :lo12:str_br_search
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    mov     w0, #3
    bl      browser_pref_get        // w0=indice
    adrp    x3, str_br_search_ddg
    add     x3, x3, :lo12:str_br_search_ddg
    cbz     w0, 1f
    cmp     w0, #1
    b.ne    2f
    adrp    x3, str_br_search_bing
    add     x3, x3, :lo12:str_br_search_bing
    b       1f
2:  adrp    x3, str_br_search_google
    add     x3, x3, :lo12:str_br_search_google
1:  add     w0, w19, #18
    add     w1, w20, #190
    sub     w2, w21, #36
    mov     w4, #521
    mov     w5, #0
    bl      set_btn
    // interruptores: privado / JavaScript / imagens
    mov     w0, #0
    bl      browser_pref_get
    mov     w4, w0
    mov     w0, w19
    add     w1, w20, #240
    mov     w2, w21
    adrp    x3, str_br_private
    add     x3, x3, :lo12:str_br_private
    mov     w5, #522
    bl      set_row_switch
    mov     w0, #1
    bl      browser_pref_get
    mov     w4, w0
    mov     w0, w19
    add     w1, w20, #284
    mov     w2, w21
    adrp    x3, str_br_js
    add     x3, x3, :lo12:str_br_js
    mov     w5, #523
    bl      set_row_switch
    mov     w0, #2
    bl      browser_pref_get
    mov     w4, w0
    mov     w0, w19
    add     w1, w20, #328
    mov     w2, w21
    adrp    x3, str_br_images
    add     x3, x3, :lo12:str_br_images
    mov     w5, #524
    bl      set_row_switch
    // limpar / abrir
    add     w0, w19, #18
    add     w1, w20, #386
    mov     w2, #220
    adrp    x3, str_br_clear_hist
    add     x3, x3, :lo12:str_br_clear_hist
    mov     w4, #525
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #254
    add     w1, w20, #386
    mov     w2, #220
    adrp    x3, str_br_clear_cookies
    add     x3, x3, :lo12:str_br_clear_cookies
    mov     w4, #526
    mov     w5, #0
    bl      set_btn
    add     w0, w19, #18
    add     w1, w20, #432
    sub     w2, w21, #36
    adrp    x3, str_br_open
    add     x3, x3, :lo12:str_br_open
    mov     w4, #527
    mov     w5, #1
    bl      set_btn
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    b       set_draw_done

san_browser:                        // w20=520..527
    stp     x19, x30, [sp, #-16]!
    bl      browser_prefs_load
    cmp     w20, #520
    b.ne    1f
    bl      browser_cycle_home
    b       9f
1:  cmp     w20, #521
    b.ne    1f
    bl      browser_cycle_search
    b       9f
1:  cmp     w20, #525
    b.ne    1f
    bl      browser_clear_history
    adrp    x0, str_br_hist_cleared
    add     x0, x0, :lo12:str_br_hist_cleared
    bl      set_set_status
    b       9f
1:  cmp     w20, #526
    b.ne    1f
    bl      browser_clear_cookies_cache
    adrp    x0, str_br_cookies_cleared
    add     x0, x0, :lo12:str_br_cookies_cleared
    bl      set_set_status
    b       9f
1:  cmp     w20, #527
    b.ne    1f
    mov     w0, #18                 // APP_BROWSER
    bl      app_raise
    bl      browser_on_open
    b       9f
1:  // 522 privado, 523 js, 524 imagens: alternar
    sub     w19, w20, #522
    mov     w0, w19
    bl      browser_pref_get
    eor     w1, w0, #1
    mov     w0, w19
    bl      browser_pref_set
9:  ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #16
    b       san_done

.section .rodata,"a",@progbits
str_sec_browser:    .asciz "Navegador"
str_sec_browser_en: .asciz "Browser"
str_sub_browser:    .asciz "P\341gina inicial, pesquisa e privacidade"
str_sub_browser_en: .asciz "Home page, search and privacy"
str_br_home:        .asciz "P\341gina inicial (toque para mudar)"
str_br_search:      .asciz "Motor de pesquisa (toque para mudar)"
str_br_search_ddg:  .asciz "DuckDuckGo"
str_br_search_bing: .asciz "Bing"
str_br_search_google:.asciz "Google"
str_br_private:     .asciz "Modo privado (sem hist\363rico/cookies)"
str_br_js:          .asciz "JavaScript"
str_br_images:      .asciz "Carregar imagens"
str_br_clear_hist:  .asciz "Limpar hist\363rico"
str_br_clear_cookies:.asciz "Limpar cookies/cache"
str_br_open:        .asciz "Abrir o Navegador"
str_br_hist_cleared:.asciz "Hist\363rico limpo"
str_br_cookies_cleared:.asciz "Cookies e cache limpos"
.section .text,"ax",@progbits
