.section .text,"ax",@progbits
// ============================================================
// BARRA SUPERIOR: menus suspensos dos icones (painel
// translucido logo abaixo da barra, sobreposto as janelas;
// quem chama topbar_menu_draw desenha por ultimo).
//
// Ids dos icones (os mesmos de topbar_draw.S):
//   0 Bluetooth   1 Wi-Fi   2 LAN   3 Volume   4 Relogio
//
// API exportada:
//   topbar_menu_id        .word com o id aberto, ou -1
//                         (lido pelo desenho da barra p/
//                         destacar o icone ativo)
//   topbar_menu_open      w0=id: abre/troca; se ja aberto
//                         nesse id, fecha (toggle)
//   topbar_menu_close     fecha (sem menu: nao faz nada)
//   topbar_menu_is_open   -> w0=0/1
//   topbar_menu_draw      desenha o painel, se aberto
//   topbar_menu_click     w0=x w1=y -> w0=1 se consumiu o
//                         clique (dentro do painel, ou fora
//                         fechando), 0 se nao havia menu.
//                         Clique num icone da barra e tratado
//                         pelo coordenador antes (toggle);
//                         aqui, fora do painel = fecha+consome.
//   topbar_menu_key       w0=tecla -> w0=1 se consumiu
//                         (Esc=27 fecha); senao 0.
//
// Geometria: painel de 288px de largura, topo em
// TOPBAR_H+6, centrado no slot do icone (topbar_slot_x da
// o x esquerdo; slot de 38px, relogio 96px) e preso a tela
// de 1024px com margem de 8px -- Volume e Relogio, a
// direita, encostam na margem direita. Alturas: Volume 112, LAN/Wi-Fi/BT 124,
// Relogio 154. Margem interna de 16px; botoes e slider com
// 256px de largura util. Desenho e clique usam a mesma
// funcao de geometria (tbm_geom) e os mesmos deslocamentos
// de linha, para o hit-test bater com o que se ve.
//
// Estado honesto: os textos vem de topbar_state_*
// (topbar_state.S); nada e fingido aqui -- Wi-Fi sem driver
// diz "Sem driver Wi-Fi ainda", BT ligado sem controlador
// diz "Indisponivel".
// ============================================================

.ifndef TOPBAR_H
.equ TOPBAR_H, 30               // altura da barra (topbar_draw.S)
.endif

.equ TBM_BT,    0
.equ TBM_WIFI,  1
.equ TBM_LAN,   2
.equ TBM_VOL,   3
.equ TBM_CLOCK, 4

.equ TBM_W,     288             // largura do painel
.equ TBM_PAD,   16              // margem interna
.equ TBM_IN_W,  256             // largura util (288 - 2*16)
.equ TBM_Y,     TOPBAR_H + 6    // topo do painel
.equ TBM_R,     14              // raio dos cantos
.equ TBM_H_VOL,   112
.equ TBM_H_STAT,  124           // LAN / Wi-Fi / Bluetooth
.equ TBM_H_CLOCK, 154
// Deslocamentos de linha dentro do painel (desenho = clique):
.equ TBM_VOL_SLIDER_Y, 48       // slider: y+48, altura 34
.equ TBM_STAT_BTN_Y,   72       // botao: y+72, altura 36
.equ TBM_CLK_BTN1_Y,   58       // botoes do relogio: 58 e 102
.equ TBM_CLK_BTN2_Y,   102
.equ TBM_BTN_H,        36

.globl topbar_menu_id
.globl topbar_menu_open, topbar_menu_close, topbar_menu_is_open
.globl topbar_menu_draw, topbar_menu_click, topbar_menu_key

// ---------- abrir / fechar ----------

// topbar_menu_open: w0=id (0..4). Toggle no mesmo id;
// id invalido e ignorado (menu atual fica como esta).
topbar_menu_open:
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #4
    b.gt    9f
    adrp    x1, topbar_menu_id
    add     x1, x1, :lo12:topbar_menu_id
    ldr     w2, [x1]
    cmp     w2, w0
    b.ne    1f
    mov     w0, #-1             // ja aberto nesse icone: fecha
1:  str     w0, [x1]
9:  ret

topbar_menu_close:
    adrp    x0, topbar_menu_id
    add     x0, x0, :lo12:topbar_menu_id
    mov     w1, #-1
    str     w1, [x0]
    ret

topbar_menu_is_open:
    adrp    x0, topbar_menu_id
    add     x0, x0, :lo12:topbar_menu_id
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w0, ge
    ret

// topbar_menu_key: w0=tecla -> w0=1 se consumiu (Esc fecha)
topbar_menu_key:
    cmp     w0, #27             // Esc
    b.ne    8f
    adrp    x0, topbar_menu_id
    add     x0, x0, :lo12:topbar_menu_id
    ldr     w1, [x0]
    cmp     w1, #0
    b.lt    8f                  // sem menu: nao consome
    mov     w1, #-1
    str     w1, [x0]
    mov     w0, #1
    ret
8:  mov     w0, #0
    ret

// ---------- geometria ----------

// tbm_geom: w0=id -> w0=x w1=y w2=largura w3=altura do painel.
// Centra no slot (38px; relogio 96px, como em topbar_draw.S)
// e prende x a [8, 1024-288-8].
tbm_geom:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0             // id
    bl      topbar_slot_x       // w0 = x esquerdo do slot
    cmp     w19, #TBM_CLOCK
    b.eq    5f
    add     w0, w0, #(38 / 2 - TBM_W / 2)
    b       6f
5:  add     w0, w0, #(96 / 2 - TBM_W / 2)
6:
    cmp     w0, #8
    b.ge    1f
    mov     w0, #8
1:  cmp     w0, #(1024 - TBM_W - 8)
    b.le    2f
    mov     w0, #(1024 - TBM_W - 8)
2:  mov     w1, #TBM_Y
    mov     w2, #TBM_W
    cmp     w19, #TBM_VOL
    b.eq    3f
    cmp     w19, #TBM_CLOCK
    b.eq    4f
    mov     w3, #TBM_H_STAT
    b       9f
3:  mov     w3, #TBM_H_VOL
    b       9f
4:  mov     w3, #TBM_H_CLOCK
9:  ldp     x19, x30, [sp], #16
    ret

// tbm_button: w0=x w1=y x2=rotulo. Botao fantasma escuro
// (sobre o painel escuro), estado automatico (hover/clique
// pelo cursor), 256x36, sem icone -- o rotulo mais longo
// ("Configuracoes de Bluetooth...") precisa da largura toda.
tbm_button:
    mov     x4, x2
    mov     w2, #TBM_IN_W
    mov     w3, #TBM_BTN_H
    mov     w5, #4              // BTN_GHOST_DARK
    mov     w6, #4              // BTN_AUTO
    mov     w7, #-1             // sem icone
    b       draw_button2

// tbm_center_text: w0=centro x w1=y x2=str w3=cor w4=tamanho
// (0 pequeno, 1 corpo, 2 titulo). Centra pela largura real.
tbm_center_text:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0             // centro x
    mov     w20, w1             // y
    mov     x21, x2             // str
    mov     w22, w3             // cor
    mov     w23, w4             // tamanho
    mov     x0, x21
    mov     w1, w23
    bl      text_width_p        // w0 = largura
    lsr     w0, w0, #1
    sub     w0, w19, w0
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    mov     w4, w23
    bl      draw_text_p
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- desenho ----------

// topbar_menu_draw: painel translucido arredondado com
// sombra e borda fina, conteudo conforme o id aberto.
// Registradores: w19=px w20=py w21=altura w22=estado/volume
// x23=titulo x24=texto de estado x25=rotulo do botao.
topbar_menu_draw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    adrp    x0, topbar_menu_id
    add     x0, x0, :lo12:topbar_menu_id
    ldr     w25, [x0]           // id (temporario em w25)
    cmp     w25, #0
    b.lt    tbm_draw_done
    cmp     w25, #4
    b.gt    tbm_draw_done
    mov     w0, w25
    bl      tbm_geom            // w0=x w1=y w3=altura
    mov     w19, w0
    mov     w20, w1
    mov     w21, w3
    // sombra
    mov     w0, w19
    add     w1, w20, #5
    mov     w2, #TBM_W
    mov     w3, w21
    mov     w4, #TBM_R
    movz    w5, #8235     // GUI_WIN_SHADOW
    movk    w5, #4, lsl #16
    mov     w6, #90
    bl      blend_rounded_rect
    // borda (camada cheia; a face entra 1px depois)
    mov     w0, w19
    mov     w1, w20
    mov     w2, #TBM_W
    mov     w3, w21
    mov     w4, #TBM_R
    movz    w5, #28810     // GUI_TEAL_L
    movk    w5, #23, lsl #16
    mov     w6, #140
    bl      blend_rounded_rect
    // face translucida
    add     w0, w19, #1
    add     w1, w20, #1
    mov     w2, #(TBM_W - 2)
    sub     w3, w21, #2
    mov     w4, #(TBM_R - 1)
    movz    w5, #11834     // petroleo escuro (dock)
    movk    w5, #10, lsl #16
    mov     w6, #238
    bl      blend_rounded_rect
    // conteudo por id
    adrp    x0, topbar_menu_id
    add     x0, x0, :lo12:topbar_menu_id
    ldr     w0, [x0]
    cmp     w0, #TBM_VOL
    b.eq    tbm_draw_vol
    cmp     w0, #TBM_CLOCK
    b.eq    tbm_draw_clock
    cmp     w0, #TBM_LAN
    b.eq    tbm_draw_lan
    cmp     w0, #TBM_WIFI
    b.eq    tbm_draw_wifi
    // Bluetooth (id 0)
    adrp    x23, tbm_str_bt_tit
    add     x23, x23, :lo12:tbm_str_bt_tit
    bl      topbar_state_bt     // w0=0/1/2
    mov     w22, w0
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    adrp    x24, tbm_str_desligado
    add     x24, x24, :lo12:tbm_str_desligado
    b       3f
1:  adrp    x24, tbm_str_ativo
    add     x24, x24, :lo12:tbm_str_ativo
    b       3f
2:  adrp    x24, tbm_str_indisponivel
    add     x24, x24, :lo12:tbm_str_indisponivel
3:  adrp    x25, tbm_str_bt_btn
    add     x25, x25, :lo12:tbm_str_bt_btn
    b       tbm_draw_status

tbm_draw_lan:
    adrp    x23, tbm_str_lan_tit
    add     x23, x23, :lo12:tbm_str_lan_tit
    bl      topbar_state_lan    // w0=0/1
    mov     w22, w0
    cbz     w0, 1f
    adrp    x24, tbm_str_conectada
    add     x24, x24, :lo12:tbm_str_conectada
    b       2f
1:  adrp    x24, tbm_str_sem_conexao
    add     x24, x24, :lo12:tbm_str_sem_conexao
2:  adrp    x25, tbm_str_lan_btn
    add     x25, x25, :lo12:tbm_str_lan_btn
    b       tbm_draw_status

tbm_draw_wifi:
    adrp    x23, tbm_str_wifi_tit
    add     x23, x23, :lo12:tbm_str_wifi_tit
    bl      topbar_state_wifi   // w0=0/1/2
    mov     w22, w0
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    adrp    x24, tbm_str_desligado
    add     x24, x24, :lo12:tbm_str_desligado
    b       3f
1:  adrp    x24, wifi_conn_str
    add     x24, x24, :lo12:wifi_conn_str
    b       3f
2:  adrp    x24, tbm_str_sem_driver
    add     x24, x24, :lo12:tbm_str_sem_driver
3:  adrp    x25, tbm_str_wifi_btn
    add     x25, x25, :lo12:tbm_str_wifi_btn
    // cai para tbm_draw_status

// Titulo + ponto de estado + texto + botao de configuracoes.
// x23=titulo x24=estado (texto) w22=estado (0/1/2) x25=botao.
tbm_draw_status:
    add     w0, w19, #TBM_PAD
    add     w1, w20, #12
    mov     x2, x23
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_title
    // ponto de estado: verde ativo, ambar indisponivel,
    // cinzento-azulado desligado/sem ligacao
    cmp     w22, #1
    b.eq    1f
    cmp     w22, #2
    b.eq    2f
    movz    w5, #47294
    movk    w5, #159, lsl #16
    b       3f
1:  movz    w5, #47471
    movk    w5, #63, lsl #16
    b       3f
2:  movz    w5, #45916
    movk    w5, #255, lsl #16
3:  add     w0, w19, #TBM_PAD
    add     w1, w20, #44
    mov     w2, #10
    mov     w3, #10
    mov     w4, #5
    mov     w6, #255
    bl      blend_rounded_rect
    add     w0, w19, #(TBM_PAD + 18)
    add     w1, w20, #42
    mov     x2, x24
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_t
    add     w0, w19, #TBM_PAD
    add     w1, w20, #TBM_STAT_BTN_Y
    mov     x2, x25
    bl      tbm_button
    b       tbm_draw_done

tbm_draw_vol:
    add     w0, w19, #TBM_PAD
    add     w1, w20, #12
    adrp    x2, tbm_str_volume
    add     x2, x2, :lo12:tbm_str_volume
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_title
    bl      sound_get_volume    // w0=0..100
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, #100
    b.le    2f
    mov     w0, #100
2:  mov     w22, w0             // volume
    // "NN%" alinhado a direita, na linha do titulo
    mov     x0, x22
    adrp    x1, tbm_buf
    add     x1, x1, :lo12:tbm_buf
    bl      fmt_dec             // x0=comprimento
    adrp    x1, tbm_buf
    add     x1, x1, :lo12:tbm_buf
    mov     w2, #'%'
    strb    w2, [x1, x0]
    add     x0, x0, #1
    strb    wzr, [x1, x0]
    adrp    x0, tbm_buf
    add     x0, x0, :lo12:tbm_buf
    mov     w1, #2              // titulo
    bl      text_width_p
    add     w1, w19, #(TBM_PAD + TBM_IN_W)
    sub     w0, w1, w0
    add     w1, w20, #12
    adrp    x2, tbm_buf
    add     x2, x2, :lo12:tbm_buf
    movz    w3, #45916
    movk    w3, #255, lsl #16
    bl      draw_text_title
    // slider com a fracao atual (0..256)
    add     w0, w19, #TBM_PAD
    add     w1, w20, #TBM_VOL_SLIDER_Y
    mov     w2, #TBM_IN_W
    mov     w3, #256
    mul     w3, w22, w3
    mov     w4, #100
    udiv    w3, w3, w4
    mov     w4, #0              // hover: registo basta
    bl      draw_slider
    add     w0, w19, #TBM_PAD
    add     w1, w20, #88
    adrp    x2, tbm_str_vol_dica
    add     x2, x2, :lo12:tbm_str_vol_dica
    movz    w3, #47294
    movk    w3, #159, lsl #16
    bl      draw_text_small
    b       tbm_draw_done

tbm_draw_clock:
    adrp    x0, tbm_buf
    add     x0, x0, :lo12:tbm_buf
    bl      topbar_clock_text   // "HH:MM:SS" em tbm_buf
    add     w0, w19, #(TBM_W / 2)
    add     w1, w20, #16
    adrp    x2, tbm_buf
    add     x2, x2, :lo12:tbm_buf
    movz    w3, #65535
    movk    w3, #255, lsl #16
    mov     w4, #2              // titulo (hora grande)
    bl      tbm_center_text
    add     w0, w19, #TBM_PAD
    add     w1, w20, #TBM_CLK_BTN1_Y
    adrp    x2, tbm_str_abrir_relogio
    add     x2, x2, :lo12:tbm_str_abrir_relogio
    bl      tbm_button
    add     w0, w19, #TBM_PAD
    add     w1, w20, #TBM_CLK_BTN2_Y
    adrp    x2, tbm_str_data_hora
    add     x2, x2, :lo12:tbm_str_data_hora
    bl      tbm_button
    // cai para tbm_draw_done

tbm_draw_done:
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- clique ----------

// topbar_menu_click: w0=x w1=y -> w0=1 consumiu / 0 sem menu.
// Dentro do painel: slider ajusta o volume (menu fica
// aberto), botoes agem e fecham, resto do painel so consome.
// Fora do painel: fecha e consome.
// Registradores: w19=x w20=y w21=id w22=px w23=py.
topbar_menu_click:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    adrp    x0, topbar_menu_id
    add     x0, x0, :lo12:topbar_menu_id
    ldr     w21, [x0]
    cmp     w21, #0
    b.lt    tbm_click_none
    cmp     w21, #4
    b.gt    tbm_click_none
    mov     w0, w21
    bl      tbm_geom            // w0=px w1=py w3=altura
    mov     w22, w0
    mov     w23, w1
    // dentro do painel?
    cmp     w19, w22
    b.lt    tbm_click_outside
    add     w0, w22, #TBM_W
    cmp     w19, w0
    b.ge    tbm_click_outside
    cmp     w20, w23
    b.lt    tbm_click_outside
    add     w0, w23, w3
    cmp     w20, w0
    b.ge    tbm_click_outside
    // dentro: despacha por id
    cmp     w21, #TBM_VOL
    b.eq    tbm_click_vol
    cmp     w21, #TBM_CLOCK
    b.eq    tbm_click_clock
    // LAN/Wi-Fi/BT: botao de configuracoes
    bl      tbm_click_in_button // w0=1 se no botao (y+72)
    cbz     w0, tbm_click_eat
    bl      topbar_menu_close
    cmp     w21, #TBM_LAN
    b.eq    1f
    cmp     w21, #TBM_WIFI
    b.eq    2f
    mov     w0, #2              // seccao Bluetooth
    b       3f
1:  mov     w0, #0              // seccao Rede
    b       3f
2:  mov     w0, #1              // seccao Wi-Fi
3:  bl      settings_open_section
    b       tbm_click_eat

tbm_click_clock:
    // botao 1: abrir o Relogio (app 4)
    add     w0, w23, #TBM_CLK_BTN1_Y
    cmp     w20, w0
    b.lt    tbm_click_eat
    add     w0, w0, #TBM_BTN_H
    cmp     w20, w0
    b.ge    1f
    bl      tbm_click_in_inner_x
    cbz     w0, tbm_click_eat
    bl      topbar_menu_close
    mov     w0, #4              // app Relogio
    bl      app_raise
    b       tbm_click_eat
1:  // botao 2: Data e hora (seccao 5)
    add     w0, w23, #TBM_CLK_BTN2_Y
    cmp     w20, w0
    b.lt    tbm_click_eat
    add     w0, w0, #TBM_BTN_H
    cmp     w20, w0
    b.ge    tbm_click_eat
    bl      tbm_click_in_inner_x
    cbz     w0, tbm_click_eat
    bl      topbar_menu_close
    mov     w0, #5              // seccao Data e hora
    bl      settings_open_section
    b       tbm_click_eat

tbm_click_vol:
    // slider: x util [px+16, px+272), y [py+48, py+82).
    // A pista do draw_slider vai de +10 a +(largura-10);
    // o clique e convertido na mesma escala, com
    // arredondamento, e preso a 0..100.
    add     w0, w23, #TBM_VOL_SLIDER_Y
    cmp     w20, w0
    b.lt    tbm_click_eat
    add     w0, w0, #34
    cmp     w20, w0
    b.ge    tbm_click_eat
    bl      tbm_click_in_inner_x
    cbz     w0, tbm_click_eat
    sub     w0, w19, w22
    sub     w0, w0, #(TBM_PAD + 10)   // 0..236 na pista
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, #(TBM_IN_W - 20)
    b.le    2f
    mov     w0, #(TBM_IN_W - 20)
2:  mov     w1, #100
    mul     w0, w0, w1
    add     w0, w0, #((TBM_IN_W - 20) / 2)
    mov     w1, #(TBM_IN_W - 20)
    udiv    w0, w0, w1          // volume 0..100
    bl      sound_set_volume    // menu continua aberto
    b       tbm_click_eat

tbm_click_outside:
    bl      topbar_menu_close
tbm_click_eat:
    mov     w0, #1
    b       tbm_click_done
tbm_click_none:
    mov     w0, #0
tbm_click_done:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tbm_click_in_inner_x: -> w0=1 se w19 (x do clique) esta na
// faixa util dos botoes/slider [px+16, px+272). Usa w19/w22
// do chamador; so toca w0.
tbm_click_in_inner_x:
    add     w0, w22, #TBM_PAD
    cmp     w19, w0
    b.lt    8f
    add     w0, w22, #(TBM_PAD + TBM_IN_W)
    cmp     w19, w0
    b.ge    8f
    mov     w0, #1
    ret
8:  mov     w0, #0
    ret

// tbm_click_in_button: -> w0=1 se o clique (w19,w20) esta no
// botao dos menus de estado (y+72..y+108, faixa util).
// So toca w0 e x30 (chama tbm_click_in_inner_x).
tbm_click_in_button:
    stp     x29, x30, [sp, #-16]!
    add     w0, w23, #TBM_STAT_BTN_Y
    cmp     w20, w0
    b.lt    8f
    add     w0, w0, #TBM_BTN_H
    cmp     w20, w0
    b.ge    8f
    bl      tbm_click_in_inner_x
    ldp     x29, x30, [sp], #16
    ret
8:  mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// ---------- textos e dados ----------

.section .rodata,"a",@progbits
tbm_str_volume:        .asciz "Volume"
tbm_str_vol_dica:      .asciz "Clique na pista para ajustar"
tbm_str_lan_tit:       .asciz "Rede cabeada"
tbm_str_wifi_tit:      .asciz "Wi-Fi"
tbm_str_bt_tit:        .asciz "Bluetooth"
tbm_str_conectada:     .asciz "Conectada"
tbm_str_sem_conexao:   .asciz "Sem conex\343o"
tbm_str_conectado:     .asciz "Conectado"
tbm_str_desligado:     .asciz "Desligado"
tbm_str_sem_driver:    .asciz "Sem firmware/driver Wi-Fi"
tbm_str_ativo:         .asciz "Ativo"
tbm_str_indisponivel:  .asciz "Indispon\355vel"
tbm_str_lan_btn:       .asciz "Abrir configura\347\365es..."
tbm_str_wifi_btn:      .asciz "Abrir configura\347\365es..."
tbm_str_bt_btn:        .asciz "Abrir configura\347\365es..."
tbm_str_abrir_relogio: .asciz "Abrir o Rel\363gio"
tbm_str_data_hora:     .asciz "Data e hora..."

.section .data,"aw",@progbits
.align 2
topbar_menu_id: .word -1        // id do menu aberto, ou -1

.section .bss,"aw",@nobits
.align 3
tbm_buf: .space 32              // "HH:MM:SS" ou "NN%"

.section .text,"ax",@progbits
