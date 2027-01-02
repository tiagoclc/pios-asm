.section .text,"ax",@progbits
// ============================================================
// Barra superior (topbar) - desenho e geometria
//
// Barra translucida fixa no topo (TOPBAR_H px), nome do
// sistema a esquerda e, a direita, os icones de estado e o
// relogio digital. Icones desenhados por codigo com as
// primitivas AA existentes (draw_line/fill_circle/
// fill_rect/blend_*), sem bitmaps.
//
// INTEGRACAO: incluir DEPOIS de gui.S (macros SCR_W/SCR_H e
// cores GUI_*) e ANTES de apps.S, para os .equ abaixo
// valerem la. draw_line vive em apps.S; como e uma so
// unidade de montagem, a referencia resolve na mesma.
// topbar_draw() desenha em coordenadas absolutas: guarda e
// repoe draw_off_*/clip_* do chamador, por isso pode ser
// chamada por ultimo, por cima das janelas, sem estragar o
// contexto de desenho de quem chamou.
//
// GEOMETRIA (W = SCR_W, largura real do framebuffer):
//   slots contiguos encostados a direita, margem de 8px:
//     TB_BT    x = W-256  largura 38
//     TB_WIFI  x = W-218  largura 38
//     TB_LAN   x = W-180  largura 38
//     TB_VOL   x = W-142  largura 38
//     TB_CLOCK x = W-104  largura 96
//   Em 1024px: 768 / 806 / 844 / 882 / 920..1016.
//   topbar_hit e topbar_slot_x usam exatamente isto.
//
// ESTADO (topbar_state.S / sound.S / topbar_menu.S):
//   topbar_state_bt()   -> 0 desligado 1 ativo 2 indisponivel
//   topbar_state_wifi() -> 0 desligado 1 conectado
//                          2 indisponivel/sem driver
//   topbar_state_lan()  -> 0 sem link 1 conectado
//   sound_get_volume()  -> 0..100 (0 = mudo)
//   topbar_clock_text(buf>=16) -> "HH:MM:SS" (12/24h)
//   topbar_menu_id (word) -> -1 fechado, senao TB_* aberto
//   mouse_x/mouse_y (words) -> hover
// Ativo/conectado a branco, desligado esmaecido (GUI_MUTED),
// indisponivel esmaecido com traco diagonal coral. Hover e
// menu aberto ganham fundo arredondado translucido claro
// (menu aberto mais claro que hover).
//
// Sem estado proprio alem do buffer do relogio. Todas as
// funcoes preservam os registos callee-saved (x19-x28);
// topbar_hit/topbar_slot_x so mexem em w0-w4 e x16 (scratch
// da macro SCR_W).
// ============================================================

.ifndef TOPBAR_H
.equ TOPBAR_H, 30
.endif
.equ TB_BT, 0
.equ TB_WIFI, 1
.equ TB_LAN, 2
.equ TB_VOL, 3
.equ TB_CLOCK, 4

.equ TB_SLOT_W, 38              // largura de cada icone
.equ TB_CLOCK_W, 96             // largura do slot do relogio
.equ TB_MARGIN_R, 8             // margem direita

// topbar_slot_x: w0=id TB_* -> w0=x esquerdo do slot
// (para o menu alinhar por baixo do icone). Id invalido: -1.
topbar_slot_x:
    cmp     w0, #TB_CLOCK
    b.eq    tb_slot_clock
    cmp     w0, #TB_VOL
    b.hi    tb_slot_invalido    // unsigned: apanha negativos
    SCR_W   w1
    sub     w1, w1, #256        // W - 8 - 96 - 4*38
    mov     w2, #TB_SLOT_W
    madd    w0, w0, w2, w1      // x = (W-256) + id*38
    ret
tb_slot_clock:
    SCR_W   w0
    sub     w0, w0, #104        // W - 8 - 96
    ret
tb_slot_invalido:
    mov     w0, #-1
    ret

// topbar_hit: w0=x w1=y -> w0=id TB_* ou -1 (fora da barra,
// na margem direita ou sem icone, ex.: sobre o nome).
topbar_hit:
    cmp     w1, #TOPBAR_H
    b.hs    tb_hit_fora         // unsigned: y<0 tambem fora
    SCR_W   w2
    sub     w3, w2, #256        // x do primeiro slot (BT)
    cmp     w0, w3
    b.lt    tb_hit_fora
    sub     w4, w2, #TB_MARGIN_R
    cmp     w0, w4
    b.ge    tb_hit_fora         // margem direita: sem icone
    sub     w0, w0, w3          // deslocamento nos slots
    cmp     w0, #152            // 4*38: a partir daqui relogio
    b.ge    tb_hit_clock
    mov     w1, #TB_SLOT_W
    udiv    w0, w0, w1          // id = deslocamento / 38
    ret
tb_hit_clock:
    mov     w0, #TB_CLOCK
    ret
tb_hit_fora:
    mov     w0, #-1
    ret

// tb_highlight: w0=x do slot w1=largura w2=alpha
// Fundo arredondado claro dentro do slot (hover/menu).
tb_highlight:
    mov     w6, w2              // alpha
    add     w0, w0, #2
    sub     w2, w1, #4
    mov     w1, #3
    mov     w3, #24             // TOPBAR_H - 6
    mov     w4, #7              // raio
    movz    w5, #65535
    movk    w5, #255, lsl #16
    b       blend_rounded_rect

// tb_poly: w0=cx w1=cor x2=pontos w3=n pontos (>=2)
// Polilinha AA: cada ponto e (.byte dx com sinal, .byte y
// absoluto na barra); dx e relativo ao centro do slot.
tb_poly:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0             // cx
    mov     w20, w1             // cor
    mov     x21, x2             // pontos
    mov     w22, w3             // restantes
tb_poly_loop:
    cmp     w22, #2
    b.lt    tb_poly_done
    ldrsb   w0, [x21]
    add     w0, w19, w0
    ldrb    w1, [x21, #1]
    ldrsb   w2, [x21, #2]
    add     w2, w19, w2
    ldrb    w3, [x21, #3]
    mov     w4, w20
    bl      draw_line
    add     x21, x21, #2
    sub     w22, w22, #1
    b       tb_poly_loop
tb_poly_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tb_slash: w0=cx. Traco diagonal coral de "indisponivel"
// por cima do icone esmaecido.
tb_slash:
    movz    w1, #20285
    movk    w1, #217, lsl #16
    adrp    x2, tb_pts_slash
    add     x2, x2, :lo12:tb_pts_slash
    mov     w3, #2
    b       tb_poly

// tb_icon_bt: w0=cx w1=cor. Runa Bluetooth estilizada:
// haste vertical e dois lobos apontados a direita.
tb_icon_bt:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adrp    x2, tb_pts_bt_haste
    add     x2, x2, :lo12:tb_pts_bt_haste
    mov     w3, #2
    bl      tb_poly             // w0=cx w1=cor ja estao
    mov     w0, w19
    mov     w1, w20
    adrp    x2, tb_pts_bt_runa
    add     x2, x2, :lo12:tb_pts_bt_runa
    mov     w3, #5
    bl      tb_poly
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tb_icon_wifi: w0=cx w1=cor. Tres arcos e ponto central.
tb_icon_wifi:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adrp    x2, tb_pts_wifi3
    add     x2, x2, :lo12:tb_pts_wifi3
    mov     w3, #6
    bl      tb_poly
    mov     w0, w19
    mov     w1, w20
    adrp    x2, tb_pts_wifi2
    add     x2, x2, :lo12:tb_pts_wifi2
    mov     w3, #5
    bl      tb_poly
    mov     w0, w19
    mov     w1, w20
    adrp    x2, tb_pts_wifi1
    add     x2, x2, :lo12:tb_pts_wifi1
    mov     w3, #4
    bl      tb_poly
    mov     w0, w19
    mov     w1, #21
    mov     w2, #2
    mov     w3, w20
    bl      fill_circle
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tb_icon_lan: w0=cx w1=cor. Ficha Ethernet: pinos em cima,
// corpo com rasgo, cabo a sair por baixo.
tb_icon_lan:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adrp    x2, tb_pts_lan_cabo
    add     x2, x2, :lo12:tb_pts_lan_cabo
    mov     w3, #3
    bl      tb_poly             // cabo primeiro, corpo cobre a juncao
    // pinos: tres retangulos 2x4 em y=7..10
    sub     w0, w19, #5
    mov     w1, #7
    mov     w2, #2
    mov     w3, #4
    mov     w4, w20
    bl      fill_rect
    sub     w0, w19, #1
    mov     w1, #7
    mov     w2, #2
    mov     w3, #4
    mov     w4, w20
    bl      fill_rect
    add     w0, w19, #3
    mov     w1, #7
    mov     w2, #2
    mov     w3, #4
    mov     w4, w20
    bl      fill_rect
    // corpo 14x9 em y=11..19
    sub     w0, w19, #7
    mov     w1, #11
    mov     w2, #14
    mov     w3, #9
    mov     w4, w20
    bl      fill_rect
    // rasgo escuro do corpo (cor da barra, parece um furo)
    sub     w0, w19, #4
    mov     w1, #14
    mov     w2, #8
    mov     w3, #3
    movz    w4, #12350
    movk    w4, #9, lsl #16
    bl      fill_rect
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tb_icon_vol: w0=cx w1=cor w2=volume 0..100.
// Alto-falante (caixa + cone por colunas) e ondas conforme
// o nivel: 1 arco ate 33, 2 ate 66, 3 acima. Mudo (0):
// alto-falante esmaecido (cor vem de fora) com X coral.
tb_icon_vol:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0             // cx
    mov     w20, w1             // cor
    mov     w21, w2             // volume
    // caixa do alto-falante
    sub     w0, w19, #11
    mov     w1, #12
    mov     w2, #4
    mov     w3, #6
    mov     w4, w20
    bl      fill_rect
    // cone: 6 colunas de cx-7 a cx-2, meia-altura 3..8
    mov     w22, #0
tb_vol_cone:
    cmp     w22, #6
    b.ge    tb_vol_ondas
    add     w0, w19, w22
    sub     w0, w0, #7          // x da coluna
    add     w3, w22, #3         // meia-altura
    mov     w1, #15
    sub     w1, w1, w3          // y = 15 - meia-altura
    lsl     w3, w3, #1
    add     w3, w3, #1          // altura = 2*meia + 1
    mov     w2, #1
    mov     w4, w20
    bl      fill_rect
    add     w22, w22, #1
    b       tb_vol_cone
tb_vol_ondas:
    cbnz    w21, tb_vol_som
    // mudo: X coral a direita do alto-falante
    mov     w0, w19
    movz    w1, #20285
    movk    w1, #217, lsl #16
    adrp    x2, tb_pts_vol_x1
    add     x2, x2, :lo12:tb_pts_vol_x1
    mov     w3, #2
    bl      tb_poly
    mov     w0, w19
    movz    w1, #20285
    movk    w1, #217, lsl #16
    adrp    x2, tb_pts_vol_x2
    add     x2, x2, :lo12:tb_pts_vol_x2
    mov     w3, #2
    bl      tb_poly
    b       tb_vol_done
tb_vol_som:
    mov     w0, w19
    mov     w1, w20
    adrp    x2, tb_pts_vol1
    add     x2, x2, :lo12:tb_pts_vol1
    mov     w3, #3
    bl      tb_poly
    cmp     w21, #34
    b.lt    tb_vol_done
    mov     w0, w19
    mov     w1, w20
    adrp    x2, tb_pts_vol2
    add     x2, x2, :lo12:tb_pts_vol2
    mov     w3, #5
    bl      tb_poly
    cmp     w21, #67
    b.lt    tb_vol_done
    mov     w0, w19
    mov     w1, w20
    adrp    x2, tb_pts_vol3
    add     x2, x2, :lo12:tb_pts_vol3
    mov     w3, #5
    bl      tb_poly
tb_vol_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// topbar_draw: desenha a barra inteira (fundo, nome,
// icones com estado/hover/menu, relogio). Sem argumentos.
topbar_draw:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // guarda offset/clip do chamador ([sp,#88..#112]) e
    // desenha em coordenadas absolutas do ecra
    adrp    x9, draw_off_x
    add     x9, x9, :lo12:draw_off_x
    ldr     w10, [x9]
    str     w10, [sp, #88]
    adrp    x9, draw_off_y
    add     x9, x9, :lo12:draw_off_y
    ldr     w10, [x9]
    str     w10, [sp, #92]
    adrp    x9, clip_on
    add     x9, x9, :lo12:clip_on
    ldr     w10, [x9]
    str     w10, [sp, #96]
    adrp    x9, clip_x0
    add     x9, x9, :lo12:clip_x0
    ldr     w10, [x9]
    str     w10, [sp, #100]
    adrp    x9, clip_y0
    add     x9, x9, :lo12:clip_y0
    ldr     w10, [x9]
    str     w10, [sp, #104]
    adrp    x9, clip_x1
    add     x9, x9, :lo12:clip_x1
    ldr     w10, [x9]
    str     w10, [sp, #108]
    adrp    x9, clip_y1
    add     x9, x9, :lo12:clip_y1
    ldr     w10, [x9]
    str     w10, [sp, #112]
    bl      clip_set_full

    SCR_W   w19                 // largura do ecra
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    bl      topbar_hit
    mov     w20, w0             // id sob o mouse, ou -1
    adrp    x0, topbar_menu_id
    add     x0, x0, :lo12:topbar_menu_id
    ldr     w21, [x0]           // id do menu aberto, ou -1

    // fundo translucido escuro em toda a largura
    mov     w0, #0
    mov     w1, #0
    mov     w2, w19
    mov     w3, #TOPBAR_H
    movz    w4, #12350
    movk    w4, #9, lsl #16
    mov     w5, #170
    bl      blend_rect
    // linha inferior subtil de 1px
    mov     w0, #0
    mov     w1, #29             // TOPBAR_H - 1
    mov     w2, w19
    mov     w3, #1
    movz    w4, #28810
    movk    w4, #23, lsl #16
    mov     w5, #140
    bl      blend_rect
    // nome do sistema a esquerda
    mov     w0, #12
    mov     w1, #9
    adrp    x2, tb_str_nome
    add     x2, x2, :lo12:tb_str_nome
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_small

    // icones TB_BT..TB_VOL
    mov     w22, #0             // id
tb_draw_loop:
    cmp     w22, #4
    b.ge    tb_draw_clock
    mov     w0, w22
    bl      topbar_slot_x
    mov     w23, w0             // x do slot
    add     w26, w23, #19       // cx = x + 38/2
    // fundo de hover/menu aberto
    cmp     w22, w21
    b.eq    tb_draw_fundo_menu
    cmp     w22, w20
    b.ne    tb_draw_estado
    mov     w2, #44             // hover: claro discreto
    b       tb_draw_fundo
tb_draw_fundo_menu:
    mov     w2, #84             // menu aberto: mais claro
tb_draw_fundo:
    mov     w0, w23
    mov     w1, #TB_SLOT_W
    bl      tb_highlight
tb_draw_estado:
    cmp     w22, #TB_BT
    b.eq    tb_draw_est_bt
    cmp     w22, #TB_WIFI
    b.eq    tb_draw_est_wifi
    cmp     w22, #TB_LAN
    b.eq    tb_draw_est_lan
    bl      sound_get_volume
    b       tb_draw_est_ok
tb_draw_est_bt:
    bl      topbar_state_bt
    b       tb_draw_est_ok
tb_draw_est_wifi:
    bl      topbar_state_wifi
    b       tb_draw_est_ok
tb_draw_est_lan:
    bl      topbar_state_lan
tb_draw_est_ok:
    mov     w24, w0             // estado (ou volume)
    // cor: ativo/conectado ou volume>0 a branco, resto muted
    cmp     w22, #TB_VOL
    b.eq    tb_draw_cor_vol
    cmp     w24, #1
    b.eq    tb_draw_cor_branco
    b       tb_draw_cor_muted
tb_draw_cor_vol:
    cbnz    w24, tb_draw_cor_branco
tb_draw_cor_muted:
    movz    w25, #47294
    movk    w25, #159, lsl #16
    b       tb_draw_icone
tb_draw_cor_branco:
    movz    w25, #65535
    movk    w25, #255, lsl #16
tb_draw_icone:
    mov     w0, w26
    mov     w1, w25
    mov     w2, w24
    cmp     w22, #TB_BT
    b.eq    tb_draw_ic_bt
    cmp     w22, #TB_WIFI
    b.eq    tb_draw_ic_wifi
    cmp     w22, #TB_LAN
    b.eq    tb_draw_ic_lan
    bl      tb_icon_vol
    b       tb_draw_slash
tb_draw_ic_bt:
    bl      tb_icon_bt
    b       tb_draw_slash
tb_draw_ic_wifi:
    bl      tb_icon_wifi
    b       tb_draw_slash
tb_draw_ic_lan:
    bl      tb_icon_lan
tb_draw_slash:
    // indisponivel (so BT/Wi-Fi tem estado 2): traco coral
    cmp     w22, #TB_LAN
    b.ge    tb_draw_prox
    cmp     w24, #2
    b.ne    tb_draw_prox
    mov     w0, w26
    bl      tb_slash
tb_draw_prox:
    add     w22, w22, #1
    b       tb_draw_loop

tb_draw_clock:
    mov     w0, #TB_CLOCK
    bl      topbar_slot_x
    mov     w23, w0             // x do slot do relogio
    cmp     w21, #TB_CLOCK
    b.eq    tb_clock_fundo_menu
    cmp     w20, #TB_CLOCK
    b.ne    tb_clock_texto
    mov     w2, #44
    b       tb_clock_fundo
tb_clock_fundo_menu:
    mov     w2, #84
tb_clock_fundo:
    mov     w0, w23
    mov     w1, #TB_CLOCK_W
    bl      tb_highlight
tb_clock_texto:
    adrp    x0, tb_clock_buf
    add     x0, x0, :lo12:tb_clock_buf
    bl      topbar_clock_text   // "HH:MM:SS" no buffer
    adrp    x0, tb_clock_buf
    add     x0, x0, :lo12:tb_clock_buf
    bl      text_width
    mov     w24, w0             // largura do texto
    mov     w0, #TB_CLOCK_W
    sub     w0, w0, w24
    asr     w0, w0, #1
    add     w0, w0, w23         // centrado no slot
    mov     w1, #7
    adrp    x2, tb_clock_buf
    add     x2, x2, :lo12:tb_clock_buf
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_t

    // repoe offset/clip do chamador
    ldr     w10, [sp, #88]
    adrp    x9, draw_off_x
    add     x9, x9, :lo12:draw_off_x
    str     w10, [x9]
    ldr     w10, [sp, #92]
    adrp    x9, draw_off_y
    add     x9, x9, :lo12:draw_off_y
    str     w10, [x9]
    ldr     w10, [sp, #96]
    adrp    x9, clip_on
    add     x9, x9, :lo12:clip_on
    str     w10, [x9]
    ldr     w10, [sp, #100]
    adrp    x9, clip_x0
    add     x9, x9, :lo12:clip_x0
    str     w10, [x9]
    ldr     w10, [sp, #104]
    adrp    x9, clip_y0
    add     x9, x9, :lo12:clip_y0
    str     w10, [x9]
    ldr     w10, [sp, #108]
    adrp    x9, clip_x1
    add     x9, x9, :lo12:clip_x1
    str     w10, [x9]
    ldr     w10, [sp, #112]
    adrp    x9, clip_y1
    add     x9, x9, :lo12:clip_y1
    str     w10, [x9]

    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #128
    ret

.section .rodata,"a",@progbits
tb_str_nome:    .asciz "PiOS-ASM"
// Pontos dos icones: pares (.byte dx, .byte y), dx relativo
// ao centro do slot, y absoluto dentro da barra (0..29).
tb_pts_bt_haste: .byte -2,6, -2,24
tb_pts_bt_runa:  .byte -2,6, 6,11, -2,15, 6,19, -2,24
tb_pts_wifi3:    .byte -10,13, -6,9, -3,8, 3,8, 6,9, 10,13
tb_pts_wifi2:    .byte -7,15, -4,13, 0,12, 4,13, 7,15
tb_pts_wifi1:    .byte -4,18, -2,16, 2,16, 4,18
tb_pts_lan_cabo: .byte 0,20, 0,24, 5,26
tb_pts_vol1:     .byte 3,11, 4,15, 3,19
tb_pts_vol2:     .byte 5,9, 7,12, 8,15, 7,18, 5,21
tb_pts_vol3:     .byte 8,6, 11,10, 12,15, 11,20, 8,24
tb_pts_vol_x1:   .byte 4,10, 11,20
tb_pts_vol_x2:   .byte 11,10, 4,20
tb_pts_slash:    .byte -10,6, 10,24

.section .bss,"aw",@nobits
tb_clock_buf:   .space 16

.section .text,"ax",@progbits
