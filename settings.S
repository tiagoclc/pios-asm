.section .text,"ax",@progbits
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
.equ SET_SEC_ABOUT, 8

// ---------- zonas de clique (registadas ao desenhar) ----------
// set_hit: w0=x w1=y w2=w w3=h w4=acao (coords absolutas)
set_hit:
    ldr     x5, =set_hit_n
    ldr     w6, [x5]
    cmp     w6, #28
    b.ge    9f
    ldr     x7, =set_hits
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
    ldr     x4, =mouse_x
    ldr     w4, [x4]
    cmp     w4, w0
    b.lt    9f
    add     w5, w0, w2
    cmp     w4, w5
    b.ge    9f
    ldr     x4, =mouse_y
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
    ldr     x24, =set_sw_anim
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
    ldr     x1, =switch_anim_active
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
    ldr     w5, =0x00FFFFFF
    ldr     w6, =0x00F2EEE2
    bl      gradient_squircle_rect
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_sep: w0=x w1=y w2=w (separador fino)
set_sep:
    mov     w3, #1
    ldr     w4, =0x00E3DCC8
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
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    mov     x0, x22
    bl      text_width
    add     w1, w19, w21
    sub     w1, w1, #18
    sub     w0, w1, w0
    add     w1, w20, #10
    mov     x2, x22
    ldr     w3, =COL_INK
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
    ldr     w3, =COL_INK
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
    ldr     x0, =set_sec_icon_cb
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
    ldr     w4, =\cor
    bl      fill_rect
.endm
.macro SMRRECT dx, dy, w, h, r, cor
    SMX     w0, \dx
    SMY     w1, \dy
    SMS     w2, \w
    SMS     w3, \h
    SMS     w4, \r
    ldr     w5, =\cor
    bl      fill_squircle_rect
.endm
.macro SMCIRC cx, cy, r, cor
    SMX     w0, \cx
    SMY     w1, \cy
    SMS     w2, \r
    ldr     w3, =\cor
    bl      fill_circle
.endm
.macro SMLINE x0, y0, x1, y1, cor
    SMX     w0, \x0
    SMY     w1, \y0
    SMX     w2, \x1
    SMY     w3, \y1
    ldr     w4, =\cor
    bl      draw_line
.endm
.macro SMTRIUP cx, top, halfw, h, cor
    SMX     w0, \cx
    SMY     w1, \top
    SMS     w2, \halfw
    SMS     w3, \h
    ldr     w4, =\cor
    bl      fill_tri_up
.endm
.macro SMTRIDOWN cx, top, halfw, h, cor
    SMX     w0, \cx
    SMY     w1, \top
    SMS     w2, \halfw
    SMS     w3, \h
    ldr     w4, =\cor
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
    ldr     x1, =line_thickness
    str     w0, [x1]
    ldr     x0, =set_sec_colors
    ldr     w4, [x0, w21, uxtw #2]
    add     x0, x0, #36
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
    b.eq    si_about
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
    ldr     w4, =GUI_WHITE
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
si_about:
    SMCIRC 14, 9, 3, GUI_WHITE
    SMRRECT 12, 14, 4, 8, 2, GUI_WHITE
si_done:
    ldr     x0, =line_thickness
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
    ldr     x0, =set_hit_n
    str     wzr, [x0]
    ldr     x0, =win_content_x
    ldr     w19, [x0]               // cx
    ldr     x0, =win_content_y
    ldr     w20, [x0]               // cy
    ldr     x0, =win_content_w
    ldr     w21, [x0]               // cw
    ldr     x0, =win_content_h
    ldr     w22, [x0]               // ch
    // barra lateral
    mov     w0, w19
    mov     w1, w20
    mov     w2, #214
    mov     w3, w22
    mov     w4, #16
    ldr     w5, =0x001E7A8C
    ldr     w6, =0x000A2E3A
    bl      gradient_squircle_rect
    add     w0, w19, #18
    add     w1, w20, #14
    ldr     x2, =str_set_title
    ldr     w3, =GUI_WHITE
    bl      draw_text_title
    ldr     x0, =set_section
    ldr     w23, [x0]               // seccao atual
    mov     w24, #0                 // i
set_side_loop:
    cmp     w24, #9
    b.ge    set_detail
    mov     w0, #46
    mul     w25, w24, w0
    add     w25, w25, w20
    add     w25, w25, #58           // y do item
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #40
    add     w4, w24, #40
    bl      set_hit
    cmp     w24, w23
    b.ne    1f
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #40
    mov     w4, #12
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_squircle_rect
    b       2f
1:  add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #44
    bl      set_hover
    cbz     w0, 2f
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #194
    mov     w3, #40
    mov     w4, #12
    ldr     w5, =0x00FFFFFF
    mov     w6, #36
    bl      blend_squircle_rect
2:  mov     w0, w24
    add     w1, w19, #20
    add     w2, w25, #6
    bl      set_sec_icon
    ldr     x0, =set_sec_names
    ldr     x2, [x0, w24, uxtw #3]
    add     w0, w19, #58
    add     w1, w25, #11
    cmp     w24, w23
    b.eq    3f
    ldr     w3, =GUI_WHITE
    b       4f
3:  ldr     w3, =0x003A2408
4:  bl      draw_text_t
    add     w24, w24, #1
    b       set_side_loop
set_detail:
    add     w24, w19, #230          // dx
    sub     w25, w21, #246          // dw (margem dir. 16)
    str     w24, [sp, #64]
    str     w25, [sp, #68]
    ldr     x0, =set_sec_names
    ldr     x2, [x0, w23, uxtw #3]
    mov     w0, w24
    add     w1, w20, #10
    ldr     w3, =COL_INK
    bl      draw_text_title
    ldr     x0, =set_sec_subs
    ldr     x2, [x0, w23, uxtw #3]
    mov     w0, w24
    add     w1, w20, #42
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    // status: alinhado a direita na linha do subtitulo
    // (nao sobrepoe as notas do rodape de cada secao)
    ldr     x0, =set_status
    ldr     x2, [x0]
    cbz     x2, 1f
    str     x2, [sp, #72]
    mov     x0, x2
    bl      text_width
    add     w1, w24, w25
    sub     w0, w1, w0
    add     w1, w20, #42
    ldr     x2, [sp, #72]
    ldr     w3, =COL_TEAL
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
    b       set_draw_about
set_draw_done:
    ldr     x30, [sp, #80]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---- Rede ----
set_draw_net:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #330
    bl      set_card
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    ldr     x3, =str_set_net_on
    ldr     x0, =cfg_net_on
    ldr     w4, [x0]
    mov     w5, #1
    mov     w0, w24
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #120
    sub     w2, w25, #36
    bl      set_sep
    // estado
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x0, =net_ready
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x4, =str_set_net_ok
    b       3f
2:  ldr     x4, =str_set_net_dhcp
    b       3f
1:  ldr     x4, =str_set_net_none
3:  mov     w0, w24
    add     w1, w20, #126
    mov     w2, w25
    ldr     x3, =str_set_state
    bl      set_row_val
    ldr     x0, =net_mac
    ldr     x1, =set_val_buf
    bl      set_fmt_mac
    mov     w0, w24
    add     w1, w20, #162
    mov     w2, w25
    ldr     x3, =str_set_mac
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =net_ip
    ldr     x1, =set_val_buf
    bl      set_fmt_ip
    mov     w0, w24
    add     w1, w20, #198
    mov     w2, w25
    ldr     x3, =str_set_ip
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =net_mask
    ldr     x1, =set_val_buf
    bl      set_fmt_ip
    mov     w0, w24
    add     w1, w20, #234
    mov     w2, w25
    ldr     x3, =str_set_mask
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =net_gw
    ldr     x1, =set_val_buf
    bl      set_fmt_ip
    mov     w0, w24
    add     w1, w20, #270
    mov     w2, w25
    ldr     x3, =str_set_gw
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =net_dns
    ldr     x1, =set_val_buf
    bl      set_fmt_ip
    mov     w0, w24
    add     w1, w20, #306
    mov     w2, w25
    ldr     x3, =str_set_dns
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =net_speed
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #342
    mov     w2, w25
    ldr     x3, =str_set_speed
    ldr     x4, =set_val_buf
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #438
    mov     w2, #200
    ldr     x3, =str_set_dhcp_renew
    mov     w4, #2
    mov     w5, #1
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #472
    ldr     x2, =str_set_net_note
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    b       set_draw_done

// ---- Wi-Fi (honesto: sem driver) ----
set_draw_wifi:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #240
    bl      set_card
    mov     w0, w24
    add     w1, w20, #84
    mov     w2, w25
    ldr     x3, =str_set_state
    ldr     x4, =str_set_wifi_none
    bl      set_row_val
    ldr     x0, =wifi_present
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x4, =str_set_wifi_det
    b       2f
1:  ldr     x4, =str_set_wifi_nodet
2:  mov     w0, w24
    add     w1, w20, #120
    mov     w2, w25
    ldr     x3, =str_set_wifi_chip
    bl      set_row_val
    ldr     x0, =wifi_vendor
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      set_fmt_hex
    mov     w0, w24
    add     w1, w20, #156
    mov     w2, w25
    ldr     x3, =str_set_wifi_vendor
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =wifi_chip_id
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      set_fmt_hex
    mov     w0, w24
    add     w1, w20, #192
    mov     w2, w25
    ldr     x3, =str_set_wifi_id
    ldr     x4, =set_val_buf
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #236
    ldr     x2, =str_set_wifi_note1
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    add     w0, w24, #18
    add     w1, w20, #262
    ldr     x2, =str_set_wifi_note2
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    add     w0, w24, #18
    add     w1, w20, #300
    mov     w2, #240
    ldr     x3, =str_set_wifi_probe
    mov     w4, #3
    mov     w5, #0
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #366
    ldr     x2, =str_set_wifi_warn
    ldr     w3, =COL_RED
    bl      draw_text_small
    b       set_draw_done

// ---- Bluetooth ----
set_draw_bt:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #240
    bl      set_card
    ldr     x0, =cfg_bt_on
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    ldr     x3, =str_set_bt_on
    mov     w5, #4
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #120
    sub     w2, w25, #36
    bl      set_sep
    ldr     x0, =bt_present
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x4, =str_set_bt_ok
    b       2f
1:  ldr     x4, =str_set_bt_none
2:  mov     w0, w24
    add     w1, w20, #126
    mov     w2, w25
    ldr     x3, =str_set_state
    bl      set_row_val
    ldr     x0, =bt_bdaddr
    ldr     x1, =set_val_buf
    bl      set_fmt_mac
    mov     w0, w24
    add     w1, w20, #162
    mov     w2, w25
    ldr     x3, =str_set_bt_addr
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =bt_hci_ver
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #198
    mov     w2, w25
    ldr     x3, =str_set_bt_hci
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =bt_manufacturer
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #234
    mov     w2, w25
    ldr     x3, =str_set_bt_manuf
    ldr     x4, =set_val_buf
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #336
    ldr     x2, =str_set_bt_note1
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    add     w0, w24, #18
    add     w1, w20, #362
    ldr     x2, =str_set_bt_note2
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    b       set_draw_done

// ---- Som ----
set_draw_sound:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #300
    bl      set_card
    add     w0, w24, #18
    add     w1, w20, #92
    ldr     x2, =str_set_volume
    ldr     w3, =COL_INK
    bl      draw_text_t
    bl      sound_get_volume
    str     w0, [sp, #72]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    // acrescentar %
    ldr     x0, =set_val_buf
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
    ldr     x2, =set_val_buf
    ldr     w3, =COL_INK
    bl      draw_text_t
    // slider: pista x+18..x+dw-18, y+128
    add     w0, w24, #18
    ldr     x3, =set_vol_x
    str     w0, [x3]
    sub     w2, w25, #36
    ldr     x3, =set_vol_w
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
    ldr     w5, =0x00E3DCC8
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
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_rounded_rect
3:  ldr     w0, [sp, #76]
    add     w0, w0, w24
    add     w0, w0, #18
    add     w1, w20, #137
    mov     w2, #13
    ldr     w3, =0x00041C26
    bl      fill_circle
    ldr     w0, [sp, #76]
    add     w0, w0, w24
    add     w0, w0, #18
    add     w1, w20, #135
    mov     w2, #13
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    ldr     w0, [sp, #76]
    add     w0, w0, w24
    add     w0, w0, #13
    add     w1, w20, #130
    mov     w2, #5
    ldr     w3, =0x00F2F2F2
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
    ldr     x0, =cfg_startup_snd
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #176
    mov     w2, w25
    ldr     x3, =str_set_startup
    mov     w5, #6
    bl      set_row_switch
    ldr     x0, =cfg_click_snd
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #224
    mov     w2, w25
    ldr     x3, =str_set_clicks
    mov     w5, #7
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #288
    mov     w2, #180
    ldr     x3, =str_set_test
    mov     w4, #8
    mov     w5, #1
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #392
    ldr     x2, =str_set_sound_note
    ldr     w3, =COL_MUTED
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
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_squircle_rect
1:  ldr     x0, =wp_builtin_table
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
    ldr     w3, =0x00155E70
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
    ldr     w3, =0x001B2A5E
    bl      fill_circle
    add     w0, w19, #18
    add     w1, w20, #14
    mov     w2, #2
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    add     w0, w19, #38
    add     w1, w20, #24
    mov     w2, #1
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    add     w0, w19, #58
    add     w1, w20, #12
    mov     w2, #2
    ldr     w3, =GUI_WHITE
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
    ldr     w3, =0x00FFD9A0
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
    ldr     w3, =0x00B96A1E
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
    ldr     w4, =0x001E7A4F
    bl      fill_tri_up
swt_label:
    // repor o recorte do conteudo da janela
    ldr     x0, =win_content_x
    ldr     w0, [x0]
    ldr     x1, =win_content_y
    ldr     w1, [x1]
    ldr     x2, =win_content_w
    ldr     w2, [x2]
    add     w2, w2, w0
    ldr     x3, =win_content_h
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
    ldr     w5, =GUI_WHITE
    mov     w6, #36
    bl      blend_squircle_rect
1:  mov     w0, w23
    bl      wp_builtin_name
    str     x0, [sp, #72]
    add     w0, w19, #9
    add     w1, w20, w22
    sub     w1, w1, #17
    ldr     x2, [sp, #72]
    ldr     w3, =0x00041C26
    bl      draw_text_small
    add     w0, w19, #8
    add     w1, w20, w22
    sub     w1, w1, #18
    ldr     x2, [sp, #72]
    ldr     w3, =GUI_WHITE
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
    mov     w3, #340
    bl      set_card
    add     w0, w24, #18
    add     w1, w20, #90
    ldr     x2, =str_set_theme
    ldr     w3, =COL_INK
    bl      draw_text_t
    // tres botoes de tema
    ldr     x0, =cfg_theme
    ldr     w26, [x0]
    add     w0, w24, #18
    add     w1, w20, #114
    mov     w2, #130
    ldr     x3, =str_set_theme0
    mov     w4, #11
    cmp     w26, #0
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #160
    add     w1, w20, #114
    mov     w2, #130
    ldr     x3, =str_set_theme1
    mov     w4, #12
    cmp     w26, #1
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #302
    add     w1, w20, #114
    mov     w2, #130
    ldr     x3, =str_set_theme2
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
    ldr     x2, =str_set_wallpaper
    ldr     w3, =COL_INK
    bl      draw_text_t
    bl      set_wp_current_name      // x0 = nome atual
    str     x0, [sp, #64]
    bl      text_width
    add     w1, w24, w25
    sub     w1, w1, #18
    sub     w0, w1, w0
    add     w1, w20, #170
    ldr     x2, [sp, #64]
    ldr     w3, =COL_MUTED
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
    ldr     x5, =wp_kind
    ldr     w5, [x5]
    cmp     w5, #1
    b.ne    3f
    ldr     x5, =wp_builtin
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
    ldr     x3, =str_set_wp_choose
    mov     w4, #64
    mov     w5, #23                 // icone imagem
    bl      set_btn_icon_label
    add     w0, w24, #268
    add     w1, w20, #262
    mov     w2, #190
    ldr     x3, =str_set_wp_default
    mov     w4, #65
    ldr     x5, =wp_kind
    ldr     w5, [x5]
    cmp     w5, #0
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #306
    sub     w2, w25, #36
    bl      set_sep
    ldr     x0, =cfg_dock_mag
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #312
    mov     w2, w25
    ldr     x3, =str_set_mag
    mov     w5, #9
    bl      set_row_switch
    ldr     x0, =cfg_dock_labels
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #356
    mov     w2, w25
    ldr     x3, =str_set_labels
    mov     w5, #10
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #426
    ldr     x2, =str_set_look_note
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    b       set_draw_done

// set_wp_current_name: -> x0 nome do fundo atual
// (padrao / nome do incluido / nome base do arquivo)
set_wp_current_name:
    ldr     x0, =wp_kind
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    ldr     x0, =str_set_wp_padrao
    ret
1:  ldr     x0, =wp_builtin
    ldr     w0, [x0]
    b       wp_builtin_name
2:  ldr     x0, =wp_path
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
    ldr     w3, =COL_INK
    bl      draw_text_t
    add     w0, w19, w21
    sub     w0, w0, #190
    add     w1, w20, #4
    mov     w2, #44
    mov     w3, #12
    mov     w4, w24
    bl      set_btn_icon
    mov     x0, x23
    bl      text_width
    add     w1, w19, w21
    sub     w1, w1, #82
    lsr     w0, w0, #1
    sub     w0, w1, w0
    add     w1, w20, #13
    mov     x2, x23
    ldr     w3, =COL_INK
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
    ldr     x0, =set_val_buf
    ldr     w1, [sp, #64]
    str     x0, [sp, #80]
    mov     x0, x1
    ldr     x1, [sp, #80]
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #84
    mov     w2, w25
    ldr     x3, =str_set_year
    ldr     x4, =set_val_buf
    mov     w5, #24
    bl      set_row_pm
    ldr     w0, [sp, #68]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #132
    mov     w2, w25
    ldr     x3, =str_set_month
    ldr     x4, =set_val_buf
    mov     w5, #22
    bl      set_row_pm
    ldr     w0, [sp, #72]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #180
    mov     w2, w25
    ldr     x3, =str_set_day
    ldr     x4, =set_val_buf
    mov     w5, #20
    bl      set_row_pm
    add     w0, w24, #18
    add     w1, w20, #232
    sub     w2, w25, #36
    bl      set_sep
    // hora atual
    bl      uptime_seconds
    ldr     x1, =clock_offset
    ldr     x1, [x1]
    add     x0, x0, x1
    ldr     x1, =86400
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
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #240
    mov     w2, w25
    ldr     x3, =str_set_hour
    ldr     x4, =set_val_buf
    mov     w5, #26
    bl      set_row_pm
    ldr     w0, [sp, #68]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #288
    mov     w2, w25
    ldr     x3, =str_set_min
    ldr     x4, =set_val_buf
    mov     w5, #28
    bl      set_row_pm
    add     w0, w24, #18
    add     w1, w20, #422
    ldr     x2, =str_set_time_note
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    b       set_draw_done

// ---- Armazenamento ----
set_draw_store:
    // usado/livre vem de files_refresh (fs_space_info)
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #300
    bl      set_card
    ldr     x0, =fm_ok
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x4, =str_set_store_ok
    b       2f
1:  ldr     x4, =str_set_store_none
2:  mov     w0, w24
    add     w1, w20, #84
    mov     w2, w25
    ldr     x3, =str_set_piosfs
    bl      set_row_val
    ldr     x0, =fm_used_kb
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      fmt_size_kb
    mov     w0, w24
    add     w1, w20, #120
    mov     w2, w25
    ldr     x3, =str_set_used
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =fm_free_kb
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      fmt_size_kb
    mov     w0, w24
    add     w1, w20, #156
    mov     w2, w25
    ldr     x3, =str_set_free
    ldr     x4, =set_val_buf
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #198
    sub     w2, w25, #36
    mov     w3, #14
    mov     w4, #7
    ldr     w5, =0x00E3DCC8
    bl      fill_rounded_rect
    ldr     x0, =fm_used_kb
    ldr     w0, [x0]
    ldr     x1, =fm_free_kb
    ldr     w1, [x1]
    add     w2, w0, w1
    cbz     w2, 3f
    sub     w3, w25, #36
    mul     w3, w3, w0
    udiv    w2, w3, w2
    cbz     w2, 3f
    add     w0, w24, #18
    add     w1, w20, #198
    mov     w3, #14
    mov     w4, #7
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_rounded_rect
3:  ldr     x0, =fm_count
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #228
    mov     w2, w25
    ldr     x3, =str_set_files_n
    ldr     x4, =set_val_buf
    bl      set_row_val
    bl      trash_count_cached
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #264
    mov     w2, w25
    ldr     x3, =str_set_trash_n
    ldr     x4, =set_val_buf
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #392
    mov     w2, #190
    ldr     x3, =str_set_open_files
    mov     w4, #30
    mov     w5, #1
    bl      set_btn
    add     w0, w24, #224
    add     w1, w20, #392
    mov     w2, #190
    ldr     x3, =str_set_open_trash
    mov     w4, #31
    mov     w5, #0
    bl      set_btn
    b       set_draw_done

// ---- Aplicativos (.pia instalados em /Aplicativos) ----
// Lista os .pia da pasta /Aplicativos (PiOSFS v3) com
// Abrir (janela do sistema, pia_wm_open_by_name) e
// Desinstalar por item. A desinstalacao usa
// pia_uninstall_hook (gui.S); sem hook, apaga o arquivo.
set_draw_apps:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w24                // dx
    mov     w20, w25                // dw
    mov     w0, w19
    ldr     x0, =win_content_y
    ldr     w21, [x0]               // cy
    mov     w0, w19
    add     w1, w21, #76
    mov     w2, w20
    mov     w3, #380
    bl      set_card
    ldr     x0, =str_apps_dir
    bl      fs_resolve_path
    cmp     w0, #0
    b.le    set_apps_empty
    ldr     x1, =set_apps_dirents
    mov     w2, #16
    bl      fs_list_dir
    cmp     w0, #0
    b.le    set_apps_empty
    mov     w22, w0                 // n
    ldr     x0, =set_apps_count
    str     w22, [x0]
    mov     w21, #0                 // i
set_apps_loop:
    cmp     w21, w22
    b.ge    set_apps_done
    cmp     w21, #8
    b.ge    set_apps_done
    ldr     x0, =set_apps_dirents
    mov     w1, #48
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    str     x0, [sp, #40]
    mov     w0, #44
    mul     w0, w21, w0
    ldr     x1, =win_content_y
    ldr     w1, [x1]
    add     w0, w0, w1
    add     w0, w0, #92
    str     w0, [sp, #48]           // y linha
    add     w0, w19, #18
    ldr     w1, [sp, #48]
    add     w1, w1, #6
    mov     w2, #9
    bl      fm_type_icon
    add     w0, w19, #50
    ldr     w1, [sp, #48]
    add     w1, w1, #10
    ldr     x2, [sp, #40]
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, [sp, #40]
    bl      set_name_is_pia
    cbz     w0, 1f
    add     w0, w19, w20
    sub     w0, w0, #252
    ldr     w1, [sp, #48]
    mov     w2, #92
    ldr     x3, =str_btn_open_app
    add     w4, w21, #70
    mov     w5, #1
    bl      set_btn
1:  add     w0, w19, w20
    sub     w0, w0, #150
    ldr     w1, [sp, #48]
    mov     w2, #132
    ldr     x3, =str_btn_uninstall
    add     w4, w21, #50
    mov     w5, #0
    bl      set_btn
    add     w21, w21, #1
    b       set_apps_loop
set_apps_empty:
    ldr     x0, =set_apps_count
    str     wzr, [x0]
    add     w0, w19, #18
    ldr     x1, =win_content_y
    ldr     w1, [x1]
    add     w1, w1, #100
    ldr     x2, =str_apps_none
    ldr     w3, =COL_MUTED
    bl      draw_text_t
set_apps_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    b       set_draw_done

// set_name_is_pia: x0=nome -> w0=1 se termina em .pia
set_name_is_pia:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fm_strlen
    cmp     w0, #5
    b.lt    9f
    add     x0, x19, w0, uxtw
    sub     x0, x0, #4
    ldr     x1, =str_pia_ext
    bl      strcmp
    cmp     w0, #0
    cset    w0, eq
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret

// set_open_app: w0=indice na lista; abre na janela .pia
set_open_app:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    ldr     x0, =set_apps_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    ldr     x0, =set_apps_dirents
    mov     w1, #48
    mul     w1, w19, w1
    add     x20, x0, w1, uxtw
    mov     x0, x20
    bl      set_name_is_pia
    cbz     w0, 9f
    mov     x0, x20
    bl      fm_strlen
    sub     w0, w0, #4              // sem ".pia"
    cmp     w0, #63
    b.gt    9f
    ldr     x1, =set_apps_name
    mov     w2, #0
1:  cmp     w2, w0
    b.ge    2f
    ldrb    w3, [x20, x2]
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  strb    wzr, [x1, x2]
    ldr     x0, =set_apps_name
    bl      pia_wm_open_by_name
    cbnz    w0, 8f
    ldr     x0, =str_apps_opened
    bl      set_set_status
    b       9f
8:  ldr     x0, =str_apps_open_err
    bl      set_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// set_uninstall_app: w0=indice na lista
set_uninstall_app:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    ldr     x0, =set_apps_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    ldr     x0, =set_apps_dirents
    mov     w1, #48
    mul     w1, w19, w1
    add     x20, x0, w1, uxtw
    // caminho /Aplicativos/<nome>
    ldr     x0, =set_apps_path
    ldr     x1, =str_apps_prefix
    bl      fm_strcpy
    ldr     x0, =set_apps_path
    bl      fm_strlen
    ldr     x1, =set_apps_path
    add     x0, x1, w0, uxtw
    mov     x1, x20
    bl      fm_strcpy
    ldr     x0, =pia_uninstall_hook
    ldr     x0, [x0]
    cbz     x0, 1f
    ldr     x0, =set_apps_path
    ldr     x1, =pia_uninstall_hook
    ldr     x1, [x1]
    blr     x1
    b       2f
1:  ldr     x0, =set_apps_path
    bl      fs_delete_tree
2:  cbnz    w0, 8f
    bl      pia_wm_refresh          // gaveta sem o desinstalado
    ldr     x0, =str_apps_uninstalled
    bl      set_set_status
    b       9f
8:  ldr     x0, =str_apps_uninstall_err
    bl      set_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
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
    ldr     w7, =0x005F7A8A
    ldr     w8, =0x00334A52
    bl      draw_app_icon_ex
    add     w0, w24, #120
    add     w1, w20, #100
    ldr     x2, =str_set_about_name
    ldr     w3, =COL_INK
    bl      draw_text_title
    add     w0, w24, #120
    add     w1, w20, #132
    ldr     x2, =str_set_about_ver
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    mov     w0, w24
    add     w1, w20, #206
    mov     w2, w25
    ldr     x3, =str_set_cpu
    ldr     x4, =str_set_cpu_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #238
    mov     w2, w25
    ldr     x3, =str_set_arch
    ldr     x4, =str_set_arch_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #270
    mov     w2, w25
    ldr     x3, =str_set_ram
    ldr     x4, =str_set_ram_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #302
    mov     w2, w25
    ldr     x3, =str_set_apps
    ldr     x4, =str_set_apps_v
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #338
    ldr     x2, =str_set_creator
    ldr     w3, =COL_INK
    bl      draw_text_t
    add     w0, w24, #18
    add     w1, w20, #364
    ldr     x2, =str_set_license1
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #384
    ldr     x2, =str_set_license2
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #404
    ldr     x2, =str_set_license3
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #424
    ldr     x2, =str_set_credits
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    b       set_draw_done

// ---------- acoes ----------
set_set_status: // x0=str
    ldr     x1, =set_status
    str     x0, [x1]
    ret

// alternar variavel word em x0 -> w0 novo valor
set_toggle_var:
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    mov     w0, w1
    ret

settings_action:    // w0=acao w1=x absoluto do clique
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    cmp     w19, #70
    b.lt    0f
    cmp     w19, #78
    b.ge    9f
    sub     w0, w19, #70            // Abrir aplicativo .pia
    bl      set_open_app
    b       9f
0:  cmp     w19, #60
    b.lt    0f
    cmp     w19, #65
    b.gt    9f
    b       act_wallpaper
0:  cmp     w19, #40
    b.lt    1f
    cmp     w19, #50
    b.lt    1f
    cmp     w19, #58
    b.ge    9f
    sub     w0, w19, #50
    bl      set_uninstall_app
    b       9f
1:  sub     w0, w19, #40
    cmp     w0, #9
    b.ge    9f
    ldr     x1, =set_section
    str     w0, [x1]
    cmp     w0, #SET_SEC_STORE
    b.ne    9f
    bl      files_refresh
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
2:  cmp     w19, #20
    b.lt    3f
    cmp     w19, #29
    b.le    act_time
3:  cmp     w19, #30
    b.eq    act_files
    cmp     w19, #31
    b.eq    act_trash
    b       9f
act_net:
    ldr     x0, =cfg_net_on
    bl      set_toggle_var
    cbz     w0, 1f
    ldr     x0, =str_set_net_starting
    bl      set_set_status
    ldr     x0, =net_dev_addr
    ldr     w0, [x0]
    cbnz    w0, 2f
    bl      net_init
2:  bl      net_poll
    b       act_save
1:  ldr     x0, =str_set_net_off
    bl      set_set_status
    b       act_save
act_dhcp:
    mov     w0, #1
    ldr     x1, =net_dhcp_state
    str     w0, [x1]
    ldr     x1, =net_dhcp_retries
    str     wzr, [x1]
    ldr     x1, =net_dhcp_deadline
    str     xzr, [x1]
    ldr     x1, =net_ready
    str     wzr, [x1]
    bl      net_poll
    ldr     x0, =str_set_dhcp_renewing
    bl      set_set_status
    b       9f
act_wifi:
    bl      wifi_probe
    ldr     x0, =str_set_wifi_probed
    bl      set_set_status
    b       9f
act_bt:
    ldr     x0, =cfg_bt_on
    bl      set_toggle_var
    cbz     w0, 1f
    bl      bt_probe
    ldr     x0, =str_set_bt_probed
    bl      set_set_status
    b       act_save
1:  mov     w0, #128                // BT_ON
    mov     w1, #0
    bl      net_mbox_set_expander_gpio
    ldr     x0, =bt_present
    str     wzr, [x0]
    ldr     x0, =str_set_bt_off
    bl      set_set_status
    b       act_save
act_vol:
    // w20 = x absoluto; pista registada em set_vol_x/w
    ldr     x0, =set_vol_x
    ldr     w0, [x0]
    sub     w20, w20, w0
    cmp     w20, #0
    b.ge    1f
    mov     w20, #0
1:  ldr     x0, =set_vol_w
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
    ldr     x0, =cfg_startup_snd
    bl      set_toggle_var
    b       act_save
act_clicks:
    ldr     x0, =cfg_click_snd
    bl      set_toggle_var
    b       act_save
act_test:
    bl      sound_startup
    ldr     x0, =str_set_test_done
    bl      set_set_status
    b       9f
act_mag:
    ldr     x0, =cfg_dock_mag
    bl      set_toggle_var
    b       act_save
act_labels:
    ldr     x0, =cfg_dock_labels
    bl      set_toggle_var
    b       act_save
act_theme:
    sub     w0, w19, #11
    ldr     x1, =cfg_theme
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
    ldr     x1, =fm_pick_wallpaper
    str     w0, [x1]
    ldr     x0, =str_fm_pick_wp
    bl      fm_set_status
    ldr     x0, =str_set_wp_choose_hint
    bl      set_set_status
    mov     w0, #APP_FILES
    bl      app_raise
    mov     w0, #APP_FILES
    bl      app_on_open
    bl      gui_redraw_all
    b       9f
act_wp_fail:
    ldr     x0, =str_set_wp_fail
    bl      set_set_status
    b       9f
act_wp_done:
    ldr     x0, =wp_last_save_ok
    ldr     w0, [x0]
    cbz     w0, 9f                  // manter aviso de nao gravado
    ldr     x0, =str_set_wp_applied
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
    ldr     x0, =cal_base_year
    ldr     w1, [x0]
    add     w1, w1, w19
    cmp     w1, #2020
    b.lt    9f
    cmp     w1, #2099
    b.gt    9f
    str     w1, [x0]
    ldr     x0, =cal_view_year
    str     w1, [x0]
    b       9f
sta_month:
    ldr     x0, =cal_base_month
    ldr     w1, [x0]
    add     w1, w1, w19
    cmp     w1, #1
    b.ge    1f
    mov     w1, #12
1:  cmp     w1, #12
    b.le    2f
    mov     w1, #1
2:  str     w1, [x0]
    ldr     x0, =cal_view_month
    str     w1, [x0]
    b       sta_clamp_day
sta_day:
    ldr     x0, =cal_base_day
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
    ldr     x0, =cal_base_year
    ldr     w0, [x0]
    ldr     x1, =cal_base_month
    ldr     w1, [x1]
    bl      days_in_month
    ldr     x1, =cal_base_day
    ldr     w2, [x1]
    cmp     w2, w0
    b.le    9f
    str     w0, [x1]
    b       9f
sta_hour:
    mov     x0, #3600
    sxtw    x3, w19
    mul     x0, x0, x3
    ldr     x1, =clock_offset
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
    b       9f
sta_min:
    mov     x0, #60
    sxtw    x3, w19
    mul     x0, x0, x3
    ldr     x1, =clock_offset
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
    ldr     x3, =win_cur_x
    ldr     w3, [x3]
    add     w19, w0, w3             // x absoluto
    ldr     x3, =win_cur_y
    ldr     w3, [x3]
    add     w20, w1, w3             // y absoluto
    ldr     x0, =set_hit_n
    ldr     w21, [x0]
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    9f
    ldr     x0, =set_hits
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

settings_key:       // w0=tecla
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #'1'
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
2:  ldr     x0, =set_section
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #9
    b.lt    4f
    mov     w1, #0
4:  str     w1, [x0]
    b       9f
3:  cmp     w19, #256
    b.eq    2f
    cmp     w19, #'w'
    b.ne    5f
2:  ldr     x0, =set_section
    ldr     w1, [x0]
    sub     w1, w1, #1
    cmp     w1, #0
    b.ge    4f
    mov     w1, #7
4:  str     w1, [x0]
    b       9f
5:  ldr     x0, =set_section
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
7:  ldr     x0, =wp_kind            // f: proximo fundo incluido
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    1f
    ldr     x0, =wp_builtin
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
    ldr     x0, =set_section
    ldr     w0, [x0]
    cmp     w0, #SET_SEC_SOUND
    b.eq    7f
    cmp     w0, #SET_SEC_LOOK
    b.ne    9f
    ldr     x0, =cfg_theme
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
    ldr     x1, =set_cfg_pos
    ldr     x2, [x1]
    ldr     x3, =set_cfg_buf
    add     x2, x3, x2
    mov     w4, #0
1:  ldrb    w5, [x0, x4]
    cbz     w5, 2f
    strb    w5, [x2, x4]
    add     w4, w4, #1
    b       1b
2:  ldr     x1, =set_cfg_pos
    ldr     x3, [x1]
    add     x3, x3, x4
    str     x3, [x1]
    ret

set_app_int:        // x0=valor
    stp     x19, x30, [sp, #-16]!
    ldr     x1, =set_num_buf
    bl      fmt_dec
    ldr     x0, =set_num_buf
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
    ldr     x0, =str_set_nl
    bl      set_app_str
    ldp     x19, x30, [sp], #16
    ret

settings_save:
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =set_cfg_pos
    str     xzr, [x0]
    ldr     x0, =str_k_volume
    bl      sound_get_volume
    mov     x1, x0
    ldr     x0, =str_k_volume
    bl      set_app_kv
    ldr     x0, =str_k_startup
    ldr     x1, =cfg_startup_snd
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_clicks
    ldr     x1, =cfg_click_snd
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_mag
    ldr     x1, =cfg_dock_mag
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_labels
    ldr     x1, =cfg_dock_labels
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_theme
    ldr     x1, =cfg_theme
    ldr     w1, [x1]
    bl      set_app_kv
    // fundo=padrao | incluido:N | arquivo:/caminho
    ldr     x0, =str_k_fundo
    bl      set_app_str
    ldr     x0, =wp_kind
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    ldr     x0, =str_wp_padrao
    bl      set_app_str
    b       3f
1:  ldr     x0, =str_wp_incluido
    bl      set_app_str
    ldr     x0, =wp_builtin
    ldr     w0, [x0]
    bl      set_app_int
    b       3f
2:  ldr     x0, =str_wp_arquivo
    bl      set_app_str
    ldr     x0, =wp_path
    bl      set_app_str
3:  ldr     x0, =str_set_nl
    bl      set_app_str
    ldr     x0, =str_k_net
    ldr     x1, =cfg_net_on
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_bt
    ldr     x1, =cfg_bt_on
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_year
    ldr     x1, =cal_base_year
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_month
    ldr     x1, =cal_base_month
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_day
    ldr     x1, =cal_base_day
    ldr     w1, [x1]
    bl      set_app_kv
    ldr     x0, =str_k_clock
    ldr     x1, =clock_offset
    ldr     x1, [x1]
    bl      set_app_kv
    ldr     x0, =str_settings_cfg
    ldr     x1, =set_cfg_buf
    ldr     x2, =set_cfg_pos
    ldr     w2, [x2]
    bl      fs_write_file
    mov     w19, w0
    cbz     w0, 1f
    ldr     x0, =str_set_save_fail
    bl      set_set_status
    b       9f
1:  ldr     x0, =str_set_saved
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
2:  ldr     x21, =set_cfg_buf
    ldr     x0, =set_cfg_len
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
8:  ldr     x0, =-999999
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
    ldr     x1, =-999999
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
2:  ldr     x21, =set_cfg_buf
    ldr     x0, =set_cfg_len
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
    ldr     x0, =str_k_fundo
    bl      set_find_key
    cbz     x0, 9f
    mov     x19, x0                 // valor
    mov     x0, x19
    ldr     x1, =str_wp_incluido
    bl      set_str_prefix
    cbz     w0, 1f
    ldrb    w0, [x19, #9]           // digito apos "incluido:"
    sub     w0, w0, #'0'
    cmp     w0, #0
    b.lt    7f
    cmp     w0, #4
    b.ge    7f
    ldr     x1, =wp_builtin
    str     w0, [x1]
    mov     w0, #1
    ldr     x1, =wp_kind
    str     w0, [x1]
    b       8f
1:  mov     x0, x19
    ldr     x1, =str_wp_arquivo
    bl      set_str_prefix
    cbz     w0, 7f                  // "padrao"/desconhecido
    add     x19, x19, #8            // caminho apos "arquivo:"
    ldr     x0, =wp_path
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
    ldr     x1, =wp_kind
    str     w0, [x1]
8:  bl      wp_restore
    b       9f
7:  ldr     x0, =wp_kind            // padrao explicito
    str     wzr, [x0]
    ldr     x0, =wp_cache_valid
    str     wzr, [x0]
    ldr     x0, =wp_path
    strb    wzr, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

settings_load:
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =str_settings_cfg
    ldr     x1, =set_cfg_buf
    mov     w2, #1023
    bl      fs_read_file
    cmp     w0, #0
    b.lt    9f                      // sem SD/config: padroes
    ldr     x1, =set_cfg_len
    str     w0, [x1]
    ldr     x0, =str_k_volume
    bl      set_parse_key
    ldr     x1, =-999999
    cmp     x0, x1
    b.eq    1f
    bl      sound_set_volume
1:  ldr     x0, =str_k_startup
    ldr     x1, =cfg_startup_snd
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    ldr     x0, =str_k_clicks
    ldr     x1, =cfg_click_snd
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    ldr     x0, =str_k_mag
    ldr     x1, =cfg_dock_mag
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    ldr     x0, =str_k_labels
    ldr     x1, =cfg_dock_labels
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    ldr     x0, =str_k_theme
    ldr     x1, =cfg_theme
    mov     w2, #0
    mov     w3, #2
    bl      set_load_key
    bl      set_load_fundo           // plano de fundo + wp_restore
    ldr     x0, =str_k_net
    ldr     x1, =cfg_net_on
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    ldr     x0, =str_k_bt
    ldr     x1, =cfg_bt_on
    mov     w2, #0
    mov     w3, #1
    bl      set_load_key
    ldr     x0, =str_k_year
    ldr     x1, =cal_base_year
    mov     w2, #2020
    ldr     w3, =2099
    bl      set_load_key
    ldr     x0, =str_k_month
    ldr     x1, =cal_base_month
    mov     w2, #1
    mov     w3, #12
    bl      set_load_key
    ldr     x0, =str_k_day
    ldr     x1, =cal_base_day
    mov     w2, #1
    mov     w3, #31
    bl      set_load_key
    ldr     x0, =cal_base_year
    ldr     w0, [x0]
    ldr     x1, =cal_view_year
    str     w0, [x1]
    ldr     x0, =cal_base_month
    ldr     w0, [x0]
    ldr     x1, =cal_view_month
    str     w0, [x1]
    ldr     x0, =str_k_clock
    bl      set_parse_key
    ldr     x1, =-999999
    cmp     x0, x1
    b.eq    9f
    ldr     x1, =clock_offset
    str     x0, [x1]
9:  ldp     x19, x30, [sp], #16
    ret

.section .rodata,"a",@progbits
str_set_title:    .asciz "Configura\347\365es"
str_settings_cfg: .asciz "settings.cfg"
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
    .quad str_sec_about
set_sec_subs:
    .quad str_sub_net, str_sub_wifi, str_sub_bt, str_sub_sound
    .quad str_sub_look, str_sub_time, str_sub_store, str_sub_apps
    .quad str_sub_about
set_sec_colors:     // topo (9) + fundo (9)
    .word 0x0035A4BC, 0x005E9EB8, 0x003A74B8, 0x00E86A55
    .word 0x00E8A83A, 0x008E7AA3, 0x0035A468, 0x0035A4BC
    .word 0x009FB0B4
    .word 0x001E6E7A, 0x002E6E8E, 0x0020508A, 0x00A93424
    .word 0x00B96A1E, 0x006B5A7A, 0x001E7A4F, 0x001E6E7A
    .word 0x005A5A5A
str_sec_net:   .asciz "Rede"
str_sec_wifi:  .asciz "Wi-Fi"
str_sec_bt:    .asciz "Bluetooth"
str_sec_sound: .asciz "Som"
str_sec_look:  .asciz "Apar\352ncia"
str_sec_time:  .asciz "Data e hora"
str_sec_store: .asciz "Armazenamento"
str_sec_apps:  .asciz "Aplicativos"
str_sec_about: .asciz "Sobre"
str_sub_net:   .asciz "Ethernet LAN9514 por USB, DHCP"
str_sub_wifi:  .asciz "Sem driver: status real"
str_sub_bt:    .asciz "HCI por mini-UART (BCM43438)"
str_sub_sound: .asciz "\301udio PWM na sa\355da de fones de ouvido"
str_sub_look:  .asciz "Tema, plano de fundo e dock"
str_sub_time:  .asciz "Sem RTC: base ajust\341vel + uptime"
str_sub_store: .asciz "PiOSFS na parti\347\343o 2 do cart\343o SD"
str_sub_apps:  .asciz "Aplicativos .pia instalados em /Aplicativos"
str_sub_about: .asciz "Sobre este sistema"
str_apps_dir:  .asciz "Aplicativos"
str_apps_prefix: .asciz "/Aplicativos/"
str_btn_uninstall: .asciz "Desinstalar"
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
str_set_net_note: .asciz "No QEMU n\343o h\341 LAN9514: status \351 do emulador."
str_set_wifi_none: .asciz "N\343o implementado (sem driver)"
str_set_wifi_chip: .asciz "Chip SDIO"
str_set_wifi_det: .asciz "Detectado por SDIO"
str_set_wifi_nodet: .asciz "N\343o detectado (ou n\343o verificado)"
str_set_wifi_vendor: .asciz "Fabricante (CIS)"
str_set_wifi_id: .asciz "Chip ID"
str_set_wifi_note1: .asciz "O Wi-Fi saiu do escopo: n\343o h\341 redes nem conex\343o."
str_set_wifi_note2: .asciz "Falta firmware brcmfmac + SDPCM/BCDC."
str_set_wifi_probe: .asciz "Detectar chip (SDIO)"
str_set_wifi_warn: .asciz "Aviso: a detec\347\343o SDIO desliga o microSD at\351 reiniciar."
str_set_wifi_probed: .asciz "Detec\347\343o SDIO conclu\355da (ver status)."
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
str_set_piosfs: .asciz "PiOSFS"
str_set_store_ok: .asciz "Montado (parti\347\343o 2)"
str_set_store_none: .asciz "Sem PiOSFS (SD/parti\347\343o 2?)"
str_set_used: .asciz "Usado"
str_set_free: .asciz "Livre"
str_set_files_n: .asciz "Arquivos"
str_set_trash_n: .asciz "Na lixeira"
str_set_open_files: .asciz "Abrir Arquivos"
str_set_open_trash: .asciz "Abrir Lixeira"
str_set_about_name: .asciz "PiOS-ASM"
str_set_about_ver: .asciz "Vers\343o 0.7 - 21 aplicativos"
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
str_set_saved: .asciz "Salvo em settings.cfg."
str_set_save_fail: .asciz "Sem PiOSFS: n\343o salvou."

.section .data,"aw",@progbits
.align 3
cfg_net_on:     .word 1
cfg_bt_on:      .word 0
cfg_startup_snd: .word 1
cfg_click_snd:  .word 1
cfg_dock_mag:   .word 1
cfg_dock_labels: .word 1
cfg_theme:      .word 0
set_section:    .word 0
set_status:     .quad 0

.section .bss,"aw",@nobits
.align 3
set_hit_n:      .word 0
set_vol_x:      .word 0
set_vol_w:      .word 0
set_cfg_len:    .word 0
set_cfg_pos:    .quad 0
set_hits:       .space 28*20
set_val_buf:    .space 96
set_num_buf:    .space 32
set_cfg_buf:    .space 1024
set_space_buf:  .space 32
set_apps_dirents: .space 16*48
set_apps_count: .word 0
set_apps_path:  .space 256
set_apps_name:  .space 64
switch_anim_active: .word 0
set_sw_anim:    .space 48*24

.section .text,"ax",@progbits
