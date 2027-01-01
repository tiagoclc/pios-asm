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
.equ SET_SEC_ABOUT, 7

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
set_switch:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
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
    bl      set_hover
    str     w0, [sp, #40]
    // pista
    mov     w0, w19
    mov     w1, w20
    mov     w2, #52
    mov     w3, #30
    mov     w4, #15
    cbz     w21, 1f
    ldr     w5, =0x0035A468
    ldr     w6, =COL_GREEN
    b       2f
1:  ldr     w5, =0x00C9D4D8
    ldr     w6, =0x009FB0B4
2:  bl      gradient_rounded_rect
    ldr     w0, [sp, #40]
    cbz     w0, 3f
    sub     w0, w19, #2
    sub     w1, w20, #2
    mov     w2, #56
    mov     w3, #34
    mov     w4, #17
    ldr     w5, =COL_AMBER_L
    mov     w6, #70
    bl      blend_rounded_rect
3:  // botao
    cbz     w21, 4f
    add     w19, w19, #24
4:  add     w0, w19, #15
    add     w1, w20, #17
    mov     w2, #12
    ldr     w3, =0x00041C26
    mov     w4, #60
    // sombra do botao (circulo translucido via blend_rect nao;
    // usa circulo cinzento atras)
    bl      fill_circle
    add     w0, w19, #15
    add     w1, w20, #15
    mov     w2, #12
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    add     w0, w19, #10
    add     w1, w20, #7
    mov     w2, #10
    mov     w3, #6
    mov     w4, #3
    ldr     w5, =GUI_WHITE
    mov     w6, #70
    bl      blend_rounded_rect
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_btn: w0=x w1=y w2=w x3=rotulo w4=acao w5=primario
set_btn:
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
    mov     w3, #36
    mov     w4, w23
    bl      set_hit
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #36
    bl      set_hover
    str     w0, [sp, #56]
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #36
    mov     x4, x22
    cbz     w24, 1f
    ldr     w5, =COL_TEAL_L
    ldr     w6, =0x0035A4BC
    ldr     w7, =GUI_WHITE
    b       2f
1:  ldr     w5, =COL_BTN
    ldr     w6, =COL_BTN_GLOSS
    ldr     w7, =COL_INK
2:  ldr     w0, [sp, #56]
    cbz     w0, 3f
    // hover: face mais clara
    cbz     w24, 4f
    ldr     w5, =0x002E8A8E
    b       3f
4:  ldr     w5, =0x00F7F2E6
3:  mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #36
    mov     x4, x22
    mov     w8, #1
    bl      draw_button_c
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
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
    bl      gradient_rounded_rect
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

// icone mini da seccao: w0=seccao w1=x w2=y (28x28)
set_sec_icon:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    ldr     x0, =set_sec_colors
    ldr     w4, [x0, w19, uxtw #2]
    add     x0, x0, #32
    ldr     w5, [x0, w19, uxtw #2]
    mov     w0, w20
    mov     w1, w21
    mov     w2, #28
    mov     w3, #8
    bl      icon_tile
    add     w22, w20, #14           // cx
    add     w20, w21, #14           // cy em w20
    cmp     w19, #0
    b.eq    sicon_net
    cmp     w19, #1
    b.eq    sicon_wifi
    cmp     w19, #2
    b.eq    sicon_bt
    cmp     w19, #3
    b.eq    sicon_sound
    cmp     w19, #4
    b.eq    sicon_look
    cmp     w19, #5
    b.eq    sicon_time
    cmp     w19, #6
    b.eq    sicon_store
    // sobre: i
    mov     w0, w22
    sub     w1, w20, #5
    mov     w2, #2
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    sub     w0, w22, #2
    sub     w1, w20, #1
    mov     w2, #4
    mov     w3, #8
    mov     w4, #2
    ldr     w5, =GUI_WHITE
    bl      fill_rounded_rect
    b       sicon_done
sicon_net:      // globo
    mov     w0, w22
    mov     w1, w20
    mov     w2, #8
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    mov     w0, w22
    mov     w1, w20
    mov     w2, #6
    ldr     x3, =set_sec_colors
    ldr     w3, [x3, #32]
    bl      fill_circle
    sub     w0, w22, #8
    sub     w1, w20, #1
    mov     w2, #16
    mov     w3, #2
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    sub     w0, w22, #1
    sub     w1, w20, #8
    mov     w2, #2
    mov     w3, #16
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    b       sicon_done
sicon_wifi:     // arcos + ponto
    mov     w0, w22
    add     w1, w20, #6
    mov     w2, #3
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    sub     w0, w22, #7
    sub     w1, w20, #2
    add     w2, w22, #7
    sub     w3, w20, #2
    ldr     w4, =GUI_WHITE
    bl      draw_line
    sub     w0, w22, #9
    sub     w1, w20, #7
    add     w2, w22, #9
    sub     w3, w20, #7
    ldr     w4, =GUI_WHITE
    bl      draw_line
    b       sicon_done
sicon_bt:       // runa bluetooth simplificada
    mov     w0, w22
    sub     w1, w20, #9
    add     w2, w22, #6
    sub     w3, w20, #4
    ldr     w4, =GUI_WHITE
    bl      draw_line
    add     w0, w22, #6
    sub     w1, w20, #4
    sub     w2, w22, #5
    add     w3, w20, #5
    ldr     w4, =GUI_WHITE
    bl      draw_line
    sub     w0, w22, #5
    sub     w1, w20, #5
    add     w2, w22, #6
    add     w3, w20, #4
    ldr     w4, =GUI_WHITE
    bl      draw_line
    add     w0, w22, #6
    add     w1, w20, #4
    mov     w2, w22
    add     w3, w20, #9
    ldr     w4, =GUI_WHITE
    bl      draw_line
    mov     w0, w22
    sub     w1, w20, #9
    mov     w2, w22
    add     w3, w20, #9
    ldr     w4, =GUI_WHITE
    bl      draw_line
    b       sicon_done
sicon_sound:    // altifalante + ondas
    sub     w0, w22, #8
    sub     w1, w20, #3
    mov     w2, #5
    mov     w3, #6
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    sub     w0, w22, #3
    mov     w1, w20
    mov     w2, #7
    mov     w3, #6
    ldr     w4, =GUI_WHITE
    bl      fill_tri_right
    add     w0, w22, #6
    sub     w1, w20, #5
    add     w2, w22, #9
    mov     w3, w20
    ldr     w4, =GUI_WHITE
    bl      draw_line
    add     w0, w22, #9
    mov     w1, w20
    add     w2, w22, #6
    add     w3, w20, #5
    ldr     w4, =GUI_WHITE
    bl      draw_line
    b       sicon_done
sicon_look:     // sol/tema
    mov     w0, w22
    mov     w1, w20
    mov     w2, #6
    ldr     w3, =COL_AMBER_L
    bl      fill_circle
    mov     w0, w22
    sub     w1, w20, #11
    mov     w2, w22
    sub     w3, w20, #8
    ldr     w4, =GUI_WHITE
    bl      draw_line
    mov     w0, w22
    add     w1, w20, #8
    mov     w2, w22
    add     w3, w20, #11
    ldr     w4, =GUI_WHITE
    bl      draw_line
    sub     w0, w22, #11
    mov     w1, w20
    sub     w2, w22, #8
    mov     w3, w20
    ldr     w4, =GUI_WHITE
    bl      draw_line
    add     w0, w22, #8
    mov     w1, w20
    add     w2, w22, #11
    mov     w3, w20
    ldr     w4, =GUI_WHITE
    bl      draw_line
    b       sicon_done
sicon_time:     // relogio
    mov     w0, w22
    mov     w1, w20
    mov     w2, #9
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    mov     w0, w22
    mov     w1, w20
    sub     w2, w22, #4
    add     w3, w20, #3
    ldr     w4, =COL_INK
    bl      draw_line
    mov     w0, w22
    mov     w1, w20
    mov     w2, w22
    sub     w3, w20, #6
    ldr     w4, =COL_INK
    bl      draw_line
    b       sicon_done
sicon_store:    // disco/pilha
    sub     w0, w22, #9
    sub     w1, w20, #6
    mov     w2, #18
    mov     w3, #5
    mov     w4, #2
    ldr     w5, =GUI_WHITE
    bl      fill_rounded_rect
    sub     w0, w22, #9
    add     w1, w20, #1
    mov     w2, #18
    mov     w3, #5
    mov     w4, #2
    ldr     w5, =COL_AMBER_L
    bl      fill_rounded_rect
sicon_done:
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
    ldr     w5, =0x0017708A
    ldr     w6, =0x000A2E3A
    bl      gradient_rounded_rect
    add     w0, w19, #18
    add     w1, w20, #14
    ldr     x2, =str_set_title
    ldr     w3, =GUI_WHITE
    bl      draw_text_title
    ldr     x0, =set_section
    ldr     w23, [x0]               // seccao atual
    mov     w24, #0                 // i
set_side_loop:
    cmp     w24, #8
    b.ge    set_detail
    mov     w0, #50
    mul     w25, w24, w0
    add     w25, w25, w20
    add     w25, w25, #58           // y do item
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #176
    mov     w3, #44
    add     w4, w24, #40
    bl      set_hit
    cmp     w24, w23
    b.ne    1f
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #176
    mov     w3, #44
    mov     w4, #12
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_rounded_rect
    b       2f
1:  add     w0, w19, #10
    mov     w1, w25
    mov     w2, #176
    mov     w3, #44
    bl      set_hover
    cbz     w0, 2f
    add     w0, w19, #10
    mov     w1, w25
    mov     w2, #176
    mov     w3, #44
    mov     w4, #12
    ldr     w5, =0x00FFFFFF
    mov     w6, #36
    bl      blend_rounded_rect
2:  mov     w0, w24
    add     w1, w19, #20
    add     w2, w25, #8
    bl      set_sec_icon
    ldr     x0, =set_sec_names
    ldr     x2, [x0, w24, uxtw #3]
    add     w0, w19, #58
    add     w1, w25, #13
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
    sub     w25, w21, #220          // dw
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
    // estado (rodape do detalhe)
    ldr     x0, =set_status
    ldr     x2, [x0]
    cbz     x2, 1f
    mov     w0, w24
    add     w1, w20, w22
    sub     w1, w1, #24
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

// ---- Aspeto ----
set_draw_look:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #300
    bl      set_card
    add     w0, w24, #18
    add     w1, w20, #92
    ldr     x2, =str_set_theme
    ldr     w3, =COL_INK
    bl      draw_text_t
    // tres botoes de tema
    ldr     x0, =cfg_theme
    ldr     w26, [x0]
    add     w0, w24, #18
    add     w1, w20, #122
    mov     w2, #130
    ldr     x3, =str_set_theme0
    mov     w4, #11
    cmp     w26, #0
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #160
    add     w1, w20, #122
    mov     w2, #130
    ldr     x3, =str_set_theme1
    mov     w4, #12
    cmp     w26, #1
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #302
    add     w1, w20, #122
    mov     w2, #130
    ldr     x3, =str_set_theme2
    mov     w4, #13
    cmp     w26, #2
    cset    w5, eq
    bl      set_btn
    add     w0, w24, #18
    add     w1, w20, #176
    sub     w2, w25, #36
    bl      set_sep
    ldr     x0, =cfg_dock_mag
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #184
    mov     w2, w25
    ldr     x3, =str_set_mag
    mov     w5, #9
    bl      set_row_switch
    ldr     x0, =cfg_dock_labels
    ldr     w4, [x0]
    mov     w0, w24
    add     w1, w20, #250
    mov     w2, w25
    ldr     x3, =str_set_labels
    mov     w5, #10
    bl      set_row_switch
    add     w0, w24, #18
    add     w1, w20, #392
    ldr     x2, =str_set_look_note
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    b       set_draw_done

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
    ldr     x3, =str_set_minus
    mov     w4, w24
    mov     w5, #0
    bl      set_btn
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
    ldr     x3, =str_set_plus
    add     w4, w24, #1
    mov     w5, #0
    bl      set_btn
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
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #120
    mov     w2, w25
    ldr     x3, =str_set_used
    ldr     x4, =set_val_buf
    bl      set_row_val
    ldr     x0, =fm_free_kb
    ldr     w0, [x0]
    ldr     x1, =set_val_buf
    bl      fmt_dec
    mov     w0, w24
    add     w1, w20, #156
    mov     w2, w25
    ldr     x3, =str_set_free
    ldr     x4, =set_val_buf
    bl      set_row_val
    // barra de ocupacao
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

// ---- Sobre ----
set_draw_about:
    mov     w0, w24
    add     w1, w20, #76
    mov     w2, w25
    mov     w3, #400
    bl      set_card
    // engrenagem grande (glifo escalado)
    add     w0, w24, #18
    add     w1, w20, #94
    mov     w2, #84
    mov     w3, #20
    ldr     w4, =0x005F7A8A
    ldr     w5, =0x00334A52
    bl      icon_tile
    ldr     x0, =icon_sc256
    mov     w1, #384
    str     w1, [x0]
    mov     w0, #APP_SETTINGS
    add     w1, w24, #18
    add     w2, w20, #94
    bl      draw_app_icon_glyph
    ldr     x0, =icon_sc256
    mov     w1, #256
    str     w1, [x0]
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
    add     w1, w20, #214
    mov     w2, w25
    ldr     x3, =str_set_cpu
    ldr     x4, =str_set_cpu_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #232
    mov     w2, w25
    ldr     x3, =str_set_arch
    ldr     x4, =str_set_arch_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #286
    mov     w2, w25
    ldr     x3, =str_set_ram
    ldr     x4, =str_set_ram_v
    bl      set_row_val
    mov     w0, w24
    add     w1, w20, #322
    mov     w2, w25
    ldr     x3, =str_set_apps
    ldr     x4, =str_set_apps_v
    bl      set_row_val
    add     w0, w24, #18
    add     w1, w20, #366
    ldr     x2, =str_set_creator
    ldr     w3, =COL_INK
    bl      draw_text_t
    add     w0, w24, #18
    add     w1, w20, #394
    ldr     x2, =str_set_license1
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #416
    ldr     x2, =str_set_license2
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #438
    ldr     x2, =str_set_license3
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w24, #18
    add     w1, w20, #460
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
    cmp     w19, #40
    b.lt    1f
    sub     w0, w19, #40
    cmp     w0, #8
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
    cmp     w19, #'8'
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
    cmp     w1, #8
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
    cbz     w0, 1f
    ldr     x0, =str_set_save_fail
    bl      set_set_status
    b       9f
1:  ldr     x0, =str_set_saved
    bl      set_set_status
9:  ldp     x19, x30, [sp], #16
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
str_set_title:    .asciz "Defini\347\365es"
str_settings_cfg: .asciz "settings.cfg"
str_set_nl:       .asciz "\n"
str_k_volume:  .asciz "volume="
str_k_startup: .asciz "arranque="
str_k_clicks:  .asciz "cliques="
str_k_mag:     .asciz "magnificacao="
str_k_labels:  .asciz "etiquetas="
str_k_theme:   .asciz "tema="
str_k_net:     .asciz "rede="
str_k_bt:      .asciz "bluetooth="
str_k_year:    .asciz "ano="
str_k_month:   .asciz "mes="
str_k_day:     .asciz "dia="
str_k_clock:   .asciz "relogio_seg="
.align 3
set_sec_names:
    .quad str_sec_net, str_sec_wifi, str_sec_bt, str_sec_sound
    .quad str_sec_look, str_sec_time, str_sec_store, str_sec_about
set_sec_subs:
    .quad str_sub_net, str_sub_wifi, str_sub_bt, str_sub_sound
    .quad str_sub_look, str_sub_time, str_sub_store, str_sub_about
set_sec_colors:     // topo (8) + fundo (8)
    .word 0x0035A4BC, 0x005E9EB8, 0x003A74B8, 0x00E86A55
    .word 0x00E8A83A, 0x008E7AA3, 0x0035A468, 0x009FB0B4
    .word 0x001E6E7A, 0x002E6E8E, 0x0020508A, 0x00A93424
    .word 0x00B96A1E, 0x006B5A7A, 0x001E7A4F, 0x005A5A5A
str_sec_net:   .asciz "Rede"
str_sec_wifi:  .asciz "Wi-Fi"
str_sec_bt:    .asciz "Bluetooth"
str_sec_sound: .asciz "Som"
str_sec_look:  .asciz "Aspeto"
str_sec_time:  .asciz "Data e hora"
str_sec_store: .asciz "Armazenamento"
str_sec_about: .asciz "Sobre"
str_sub_net:   .asciz "Ethernet LAN9514 por USB, DHCP"
str_sub_wifi:  .asciz "Sem driver: estado honesto"
str_sub_bt:    .asciz "HCI por mini-UART (BCM43438)"
str_sub_sound: .asciz "Audio PWM no jack de auscultadores"
str_sub_look:  .asciz "Tema do ambiente e comportamento do dock"
str_sub_time:  .asciz "Sem RTC: base ajust\341vel + uptime"
str_sub_store: .asciz "PiOSFS na parti\347\343o 2 do cart\343o SD"
str_sub_about: .asciz "Sobre este sistema"
str_set_state: .asciz "Estado"
str_set_net_on: .asciz "Liga\347\343o Ethernet"
str_set_net_ok: .asciz "Ligada, IP por DHCP"
str_set_net_dhcp: .asciz "Sem IP (DHCP/link?)"
str_set_net_none: .asciz "N\343o inicializada"
str_set_mac:   .asciz "MAC"
str_set_ip:    .asciz "Endere\347o IP"
str_set_mask:  .asciz "M\341scara"
str_set_gw:    .asciz "Gateway"
str_set_dns:   .asciz "DNS"
str_set_speed: .asciz "Velocidade (Mbit/s)"
str_set_dhcp_renew: .asciz "Renovar DHCP"
str_set_dhcp_renewing: .asciz "DHCP a renovar..."
str_set_net_starting: .asciz "A inicializar Ethernet..."
str_set_net_off: .asciz "Ethernet desligada (sem poll na GUI)"
str_set_net_note: .asciz "No QEMU n\343o h\341 LAN9514: estados s\343o do emulador."
str_set_wifi_none: .asciz "N\343o implementado (sem driver)"
str_set_wifi_chip: .asciz "Chip SDIO"
str_set_wifi_det: .asciz "Detetado por SDIO"
str_set_wifi_nodet: .asciz "N\343o detetado (ou n\343o sondado)"
str_set_wifi_vendor: .asciz "Fabricante (CIS)"
str_set_wifi_id: .asciz "Chip ID"
str_set_wifi_note1: .asciz "O Wi-Fi saiu do \342mbito: n\343o h\341 redes nem liga\347\343o."
str_set_wifi_note2: .asciz "Falta firmware brcmfmac + SDPCM/BCDC."
str_set_wifi_probe: .asciz "Detetar chip (SDIO)"
str_set_wifi_warn: .asciz "Aviso: a dete\347\343o SDIO desliga o microSD at\351 reiniciar."
str_set_wifi_probed: .asciz "Dete\347\343o SDIO conclu\355da (ver estado)."
str_set_bt_on: .asciz "Bluetooth"
str_set_bt_ok: .asciz "HCI responde"
str_set_bt_none: .asciz "Sem resposta HCI"
str_set_bt_addr: .asciz "Endere\347o"
str_set_bt_hci: .asciz "Vers\343o HCI"
str_set_bt_manuf: .asciz "Fabricante"
str_set_bt_note1: .asciz "Sem patchram BCM43430A1.hcd carregado:"
str_set_bt_note2: .asciz "funcionalidade limitada ao HCI b\341sico."
str_set_bt_probed: .asciz "Sondagem HCI conclu\355da."
str_set_bt_off: .asciz "Bluetooth desligado (BT_ON=0)."
str_set_volume: .asciz "Volume geral"
str_set_startup: .asciz "Som de arranque"
str_set_clicks: .asciz "Cliques da interface"
str_set_test: .asciz "Testar som"
str_set_test_done: .asciz "A tocar melodia de teste."
str_set_sound_note: .asciz "O volume aplica-se j\341 e fica guardado."
str_set_theme: .asciz "Tema do ambiente"
str_set_theme0: .asciz "Petr\363leo"
str_set_theme1: .asciz "Noite"
str_set_theme2: .asciz "\302mbar"
str_set_mag: .asciz "Magnifica\347\343o do dock"
str_set_labels: .asciz "Etiquetas do dock"
str_set_look_note: .asciz "Tema e dock aplicam-se j\341 e ficam guardados."
str_set_year: .asciz "Ano"
str_set_month: .asciz "M\352s"
str_set_day: .asciz "Dia"
str_set_hour: .asciz "Hora"
str_set_min: .asciz "Minuto"
str_set_minus: .asciz "-"
str_set_plus: .asciz "+"
str_set_time_note: .asciz "Base do Calend\341rio/Rel\363gio; sem RTC perde-se sem guardar."
str_set_piosfs: .asciz "PiOSFS"
str_set_store_ok: .asciz "Montado (parti\347\343o 2)"
str_set_store_none: .asciz "Sem PiOSFS (SD/parti\347\343o 2?)"
str_set_used: .asciz "Usado (KB)"
str_set_free: .asciz "Livre (KB)"
str_set_files_n: .asciz "Ficheiros"
str_set_trash_n: .asciz "Na lixeira"
str_set_open_files: .asciz "Abrir Ficheiros"
str_set_open_trash: .asciz "Abrir Lixeira"
str_set_about_name: .asciz "PiOS-ASM"
str_set_about_ver: .asciz "Vers\343o 0.6.2 - 21 aplica\347\365es"
str_set_cpu: .asciz "Processador"
str_set_cpu_v: .asciz "BCM2837 Cortex-A53 (Pi 3)"
str_set_arch: .asciz "Arquitetura"
str_set_arch_v: .asciz "AArch64, 100% assembly"
str_set_ram: .asciz "Mem\363ria"
str_set_ram_v: .asciz "1 GB (Raspberry Pi 3)"
str_set_apps: .asciz "Interface"
str_set_apps_v: .asciz "Dock, gaveta, janelas"
str_set_creator: .asciz "Desenvolvido por PagLev e Muse."
str_set_license1: .asciz "C\363digo do PiOS-ASM: licen\347a MIT."
str_set_license2: .asciz "Firmware oficial Raspberry Pi e licen\347as de terceiros"
str_set_license3: .asciz "s\343o separados e est\343o na parti\347\343o de arranque."
str_set_credits: .asciz "Fonte DejaVu Sans (licen\347a livre inclu\355da)."
str_set_saved: .asciz "Guardado em settings.cfg."
str_set_save_fail: .asciz "Sem PiOSFS: n\343o foi poss\355vel guardar."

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

.section .text,"ax",@progbits
