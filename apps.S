.section .text,"ax",@progbits
// ============================================================
// Apps v0.6.2 - gestor de janelas + dock/gaveta macOS
// v0.6.2: Lixeira sozinha na ponta direita do dock, a
//  direita do relogio (posicao fixa, fora do fixar/desafixar)
// IDs (fixos, combinados entre frentes):
//  0 Terminal 1 Sobre 2 Editor 3 Calendario 4 Calculadora
//  5 Relogio 6 Minesweeper 7 Monitor (esta frente)
//  8 MIDI 9 Imagens 10 Musica 13 Video 14 Audio 15 Folha
//  16 Slides (media.S)  11 Email 12 Mensagens (mail.S)
//  17 3D  18 Ficheiros  19 Lixeira (files.S)  APP_COUNT=21
//  21 = janela generica do app .pia aberto (um de cada vez,
//  v1; pia.S). Nao e uma app do sistema: na gaveta aparecem
//  as instaladas (pia_list) depois das 21 do sistema, e o
//  slot 21 e a janela/dock/Alt+Tab da que estiver aberta.
//  Fixar no dock fixa esse slot generico (dock.cfg ID 21,
//  ignorado por versoes antigas), nao um app especifico:
//  o tile mostra o app .pia aberto ou o icone generico.
//
// INTERFACE media.S / mail.S (outras frentes):
//   media_draw_app/mail_draw_app: w0=app id; desenha o conteudo
//     dentro da janela atual. Variaveis expostas (palavras .word,
//     atualizadas antes de cada chamada):
//       win_cur_id, win_cur_x, win_cur_y, win_cur_w, win_cur_h
//       win_content_x, win_content_y, win_content_w,
//       win_content_h  (area util: x+8, y+36, w-16, h-44)
//       win_focused (1 se esta app tem o foco)
//     O clip ja esta ativo para win_content_* e o offset de
//     desenho e 0: desenhar em coordenadas absolutas do ecra
//     com as primitivas existentes (fill_rect, fill_circle,
//     fill_rounded_rect, draw_text_t/s, draw_line AA,
//     blend_pixel, draw_button...). Nao desenhar moldura/titulo
//     nem botoes fechar/min/max: sao do gestor de janelas.
//   media_click/mail_click: w0=app, w1=x, w2=y relativos ao
//     canto superior esquerdo da JANELA (nao do conteudo).
//   media_key/mail_key: w0=app, w1=carater (ASCII ou
//     256=cima 257=baixo 258=esquerda 259=direita). Recebe as
//     teclas quando a app tem foco (incl. espaco/setas/l/q),
//     exceto Esc (larga foco), Ctrl-Q (sai da GUI), Ctrl-T/`
//     (alt+tab), Ctrl-G/B/N/P do gestor e, fora das apps de
//     texto isentas, m/r/z/x (mover/redim./min/max).
//   media_tick/mail_tick: sem argumentos, chamado a CADA
//     iteracao do loop da GUI (bomba de audio da media.S);
//     devolver w0=1 pede redesenho da janela media/mail no
//     topo (limitado a ~20x/s aqui).
//   Icones/nomes/dock/gaveta/alt+tab das apps 8-16: daqui.
//
// GESTOR DE JANELAS (v0.6):
//  Rato USB: arrastar barra de titulo move; botoes -/quadrado/X
//   minimizam/maximizam-restauram/fecham; arrastar canto
//   inferior direito ou bordas direita/inferior redimensiona
//   (minimos por app em app_mins). Clique no dock: abre/
//   restaura; se ja focada, minimiza. Maximizada ocupa
//   12,10 1000x662 (area util acima do dock).
//  Serie: m = modo mover (setas/wasd movem a janela focada,
//   maiusculas=rapido, Enter/Esc termina), r = modo
//   redimensionar (setas/wasd), z = minimizar, x = max/
//   restaurar, Ctrl-T ou ` = alt+tab (Tab/espaco avanca,
//   Enter confirma, Esc cancela). USB: Alt+Tab mantendo Alt.
//   (Editor com foco captura teclas: Esc primeiro. Relogio:
//   'm' passou a ser do gestor; +1 min fica no botao.)
//  Dock: [gaveta + fixadas/abertas | relogio | Lixeira].
//   Por omissao gaveta + Calendario + Calculadora + Terminal,
//   depois o relogio e, sozinha na ponta direita, a Lixeira.
//   A Lixeira tem posicao fixa permanente: nao entra no
//   fixar/desafixar nem no dock.cfg (IDs antigos sao
//   ignorados ao ler). O utilizador fixa/desafixa as outras
//   apps (botao direito ou tecla f sobre o icone, na gaveta
//   ou no dock; clique no distintivo +/fixado da gaveta
//   tambem alterna). Fixados persistem em dock.cfg (PiOSFS,
//   IDs decimais separados por espacos). Apps abertas nao
//   fixadas aparecem temporariamente (estilo macOS) e somem
//   ao fechar. A capsula encolhe/centra conforme os icones;
//   espacamento adapta-se (18 abertas cabem). Gaveta: 4x2
//   por pagina, 3 paginas, ,/. ou setas mudam de pagina.
//  Apps 0-6 desenhadas em coordenadas absolutas antigas
//   acompanham a janela via offset+clip (gui.S), centradas
//   quando a janela cresce, recortadas quando encolhe.
// ============================================================

.equ APP_COUNT, 21
.equ APP_TERM, 0
.equ APP_ABOUT, 1
.equ APP_EDITOR, 2
.equ APP_CAL, 3
.equ APP_CALC, 4
.equ APP_CLOCK, 5
.equ APP_MINES, 6
.equ APP_MONITOR, 7
.equ APP_MIDI, 8
.equ APP_IMAGES, 9
.equ APP_MUSIC, 10
.equ APP_EMAIL, 11
.equ APP_MSGS, 12
.equ APP_VIDEO, 13
.equ APP_AUDIO, 14
.equ APP_SHEET, 15
.equ APP_SLIDES, 16
.equ APP_3D, 17
.equ APP_FILES, 18
.equ APP_TRASH, 19
.equ APP_SETTINGS, 20
.equ APP_PIA, 21
.equ WIN_COUNT, 22   // slots de janela (21 sistema + .pia)
.equ PIA_WM_MAX, 16  // instaladas listadas na gaveta
.equ KEY_UP, 256
.equ KEY_DOWN, 257
.equ KEY_LEFT, 258
.equ KEY_RIGHT, 259

.equ COL_INK, 0x0017323B
.equ COL_MUTED, 0x005F747A
.equ COL_PAPER, 0x00FFFFFF
.equ COL_BTN, 0x00E9E2D2
.equ COL_BTN_GLOSS, 0x00F7F2E6
.equ COL_BTN_EDGE, 0x00B4A888
.equ COL_BTN_SHADOW, 0x00CFC6B4
.equ COL_RED, 0x00D94F3D
.equ COL_GREEN, 0x001E7A4F
.equ COL_BLUE, 0x0020508A
.equ COL_GREY, 0x009FB0B4
.equ COL_LIGHT, 0x00EFE9DA
.equ COL_PANEL, 0x0010262F
.equ COL_PANEL_TX, 0x00BFE3C8
.equ COL_AMBER, 0x00E88B3A
.equ COL_AMBER_L, 0x00FFC65C
.equ COL_TEAL, 0x000E4A5A
.equ COL_TEAL_L, 0x0017708A

// Dock estilo macOS: capsula centrada que encolhe/cresce
// com o numero de icones (dock_rebuild calcula dock_x/w,
// separadores, relogio e a Lixeira na ponta direita).
.equ DOCK_Y, 684
.equ DOCK_H, 80
.equ DOCK_CLOCK_W, 128
.equ DOCK_CY, 722
.equ DOCK_ICON, 54
.equ DOCK_ICON_NEAR, 60
.equ DOCK_ICON_HOVER, 68

// ---------- utilidades de desenho ----------
// draw_char_xy: w0=x w1=y w2=char w3=cor w4=fundo
draw_char_xy:
    sub     sp, sp, #16
    strb    w2, [sp]
    strb    wzr, [sp, #1]
    mov     x2, sp
    // w0,w1,w3,w4 ja estao certos
    stp     x29, x30, [sp, #-16]!
    bl      draw_text_xy
    ldp     x29, x30, [sp], #16
    add     sp, sp, #16
    ret

// draw_char_s: w0=x w1=y w2=char w3=cor w4=escala (transparente)
draw_char_s:
    sub     sp, sp, #16
    strb    w2, [sp]
    strb    wzr, [sp, #1]
    mov     x2, sp
    stp     x29, x30, [sp, #-16]!
    bl      draw_text_s
    ldp     x29, x30, [sp], #16
    add     sp, sp, #16
    ret

// fmt_dec: x0=valor com sinal, x1=buffer (>=24) -> x0=comprimento
fmt_dec:
    mov     x2, x1                  // cursor escrita (temporario invertido)
    add     x3, x1, #23
    strb    wzr, [x3]
    mov     x4, x0
    cmp     x4, #0
    b.ge    1f
    neg     x4, x4
1:  cbnz    x4, 2f
    sub     x3, x3, #1
    mov     w5, #'0'
    strb    w5, [x3]
    b       4f
2:  cbz     x4, 3f
    mov     x5, #10
    udiv    x6, x4, x5
    msub    x7, x6, x5, x4
    add     w7, w7, #'0'
    sub     x3, x3, #1
    strb    w7, [x3]
    mov     x4, x6
    b       2b
3:  cmp     x0, #0
    b.ge    4f
    sub     x3, x3, #1
    mov     w5, #'-'
    strb    w5, [x3]
4:  // copiar x3.. para x1
    mov     x0, #0
5:  ldrb    w5, [x3, x0]
    strb    w5, [x1, x0]
    cbz     w5, 6f
    add     x0, x0, #1
    b       5b
6:  ret

// fmt_size_kb: w0=tamanho em KB, x1=buffer (>=24)
// Totais sempre em MB/GB com uma casa decimal (virgula
// pt-BR): abaixo de 1 GB -> "512,0 MB"; a partir de
// 1 GB -> "1,5 GB". Devolve x0=comprimento.
fmt_size_kb:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0                 // KB
    mov     x20, x1                 // buffer
    ldr     w0, =1048576
    cmp     w19, w0
    b.ge    1f
    // MB: decimos = KB*10/1024
    mov     w0, #10
    mul     w0, w19, w0
    lsr     w0, w0, #10
    mov     w2, #'M'
    b       2f
1:  // GB: decimos = KB*10/1048576
    mov     w0, #10
    mul     x0, x19, x0
    lsr     x0, x0, #20
    mov     w2, #'G'
2:  str     w2, [sp, #16]           // letra da unidade
    mov     w1, #10
    udiv    w3, w0, w1              // inteiro
    msub    w4, w3, w1, w0          // decimo
    str     w4, [sp, #20]
    mov     w0, w3
    mov     x1, x20
    bl      fmt_dec                 // x0=len
    add     x1, x20, x0
    mov     w2, #','
    strb    w2, [x1], #1
    ldr     w2, [sp, #20]
    add     w2, w2, #'0'
    strb    w2, [x1], #1
    mov     w2, #' '
    strb    w2, [x1], #1
    ldr     w2, [sp, #16]
    strb    w2, [x1], #1
    mov     w2, #'B'
    strb    w2, [x1], #1
    strb    wzr, [x1]
    sub     x0, x1, x20
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// fmt_size_bytes: w0=bytes, x1=buffer (>=24) -> x0=len
// Arquivo pequeno: "512 B" / "24 KB"; grande: MB/GB com
// uma casa decimal (fmt_size_kb).
fmt_size_bytes:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    cmp     w19, #1024
    b.ge    1f
    mov     w0, w19
    mov     x1, x20
    bl      fmt_dec
    add     x1, x20, x0
    mov     w2, #' '
    strb    w2, [x1], #1
    mov     w2, #'B'
    strb    w2, [x1], #1
    strb    wzr, [x1]
    sub     x0, x1, x20
    b       9f
1:  lsr     w0, w19, #10            // KB
    cmp     w0, #1024
    b.ge    2f
    mov     x1, x20
    bl      fmt_dec
    add     x1, x20, x0
    mov     w2, #' '
    strb    w2, [x1], #1
    mov     w2, #'K'
    strb    w2, [x1], #1
    mov     w2, #'B'
    strb    w2, [x1], #1
    strb    wzr, [x1]
    sub     x0, x1, x20
    b       9f
2:  lsr     w0, w19, #10
    mov     x1, x20
    bl      fmt_size_kb
9:  ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// draw_dec_xy: w0=x w1=y x2=valor w3=cor w4=fundo -> w0=largura px
draw_dec_xy:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    sub     sp, sp, #32
    mov     w19, w0
    mov     w20, w1
    mov     w21, w3
    mov     w22, w4
    mov     x0, x2
    mov     x1, sp
    bl      fmt_dec
    mov     x19, x19                // (x guardado)
    mov     w0, w19
    mov     w1, w20
    mov     x2, sp
    mov     w3, w21
    mov     w4, w22
    // guardar comprimento: fmt_dec devolveu em x0, perdido; recalcular
    bl      draw_text_xy
    // largura: contar caracteres em sp
    mov     x0, sp
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  lsl     w0, w1, #3
    add     sp, sp, #32
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// draw_dec_t: w0=x w1=y x2=valor w3=cor (transparente) -> w0=largura
draw_dec_t:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    sub     sp, sp, #32
    mov     w19, w0
    mov     w20, w1
    mov     w21, w3
    mov     x0, x2
    mov     x1, sp
    bl      fmt_dec                 // x0 = comprimento
    mov     w22, w0
    mov     w0, w19
    mov     w1, w20
    mov     x2, sp
    mov     w3, w21
    bl      draw_text_t
    lsl     w0, w22, #3
    add     sp, sp, #32
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// draw_button/draw_button_c/draw_button2: sistema de botoes
// unico em gui.S (estilos/estados/icones/hover). Assinaturas
// antigas mantidas; ver cabecalho da seccao em gui.S.

// in_rect: w0=px w1=py w2=x w3=y w4=w w5=h -> w0=1 se dentro
in_rect:
    cmp     w0, w2
    b.lt    1f
    add     w6, w2, w4
    cmp     w0, w6
    b.ge    1f
    cmp     w1, w3
    b.lt    1f
    add     w6, w3, w5
    cmp     w1, w6
    b.ge    1f
    mov     w0, #1
    ret
1:  mov     w0, #0
    ret

// ---------- geometria / estado das janelas ----------
// win_cur/win_saved: 16 bytes por app (x,y,w,h). win_min/
// win_max: byte por app. app_geoms = posicao/tamanho inicial.
app_def_geom:                       // w0=id -> x y w h (inicial)
    ldr     x4, =app_geoms
    add     x4, x4, w0, uxtw #4
    ldp     w0, w1, [x4]
    ldp     w2, w3, [x4, #8]
    ret
app_geom:                           // w0=id -> x y w h (atual)
    ldr     x4, =win_cur
    add     x4, x4, w0, uxtw #4
    ldp     w0, w1, [x4]
    ldp     w2, w3, [x4, #8]
    ret
// app_set_geom: w0=id w1=x w2=y w3=w w4=h (com limites/minimos)
app_set_geom:
    cmp     w0, #APP_PIA
    b.ne    1f
    ldr     x5, =pia_wm_min_w       // minimos do desc do app
    ldr     w6, [x5]
    ldr     x5, =pia_wm_min_h
    ldr     w7, [x5]
    b       2f
1:  ldr     x5, =app_mins
    add     x5, x5, w0, uxtw #3
    ldp     w6, w7, [x5]
2:
    cmp     w3, w6
    b.ge    1f
    mov     w3, w6
1:  cmp     w4, w7
    b.ge    1f
    mov     w4, w7
1:  cmp     w3, #1000
    b.le    1f
    mov     w3, #1000
1:  cmp     w4, #662
    b.le    1f
    mov     w4, #662
1:  // manter parte visivel: x em [-w+140, 884], y em [0,640]
    mov     w6, #140
    sub     w6, w6, w3
    cmp     w1, w6
    b.ge    1f
    mov     w1, w6
1:  cmp     w1, #884
    b.le    1f
    mov     w1, #884
1:  cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  cmp     w2, #640
    b.le    1f
    mov     w2, #640
1:  ldr     x5, =win_cur
    add     x5, x5, w0, uxtw #4
    stp     w1, w2, [x5]
    stp     w3, w4, [x5, #8]
    cmp     w0, #APP_PIA
    b.ne    1f
    // redimensionar do .pia: registar e despachar em ponto
    // seguro (tick/mouse_up/maximizar), nao dentro do arrasto
    ldr     x5, =pia_wm_resize_w
    sub     w6, w3, #16
    str     w6, [x5]
    ldr     x5, =pia_wm_resize_h
    sub     w6, w4, #44
    str     w6, [x5]
    ldr     x5, =pia_wm_resize_pending
    mov     w6, #1
    str     w6, [x5]
1:  ret
app_is_open:                        // w0=id -> w0=0/1
    ldr     x1, =app_open
    ldrb    w0, [x1, x0]
    ret
app_is_min:                         // w0=id -> w0=0/1
    ldr     x1, =win_min
    ldrb    w0, [x1, x0]
    ret
app_topmost:                        // -> id visivel do topo ou -1
    ldr     x0, =app_order
    mov     w1, #WIN_COUNT
1:  cbz     w1, 2f
    sub     w1, w1, #1
    ldrb    w2, [x0, x1]
    ldr     x3, =app_open
    ldrb    w4, [x3, x2]
    cbz     w4, 1b
    ldr     x3, =win_min
    ldrb    w4, [x3, x2]
    cbnz    w4, 1b
    mov     w0, w2
    ret
2:  mov     w0, #-1
    ret
// app_raise: w0=id (abre/restaura, topo, foco; anima se nova)
app_raise:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    ldr     x1, =app_open
    ldrb    w2, [x1, x0]
    ldr     x1, =win_min
    ldrb    w3, [x1, x0]
    orr     w2, w2, w3              // w2=1 se ja visivel? (min=1)
    // animar se estava fechada (open=0) ou minimizada (min=1)
    ldr     x1, =app_open
    ldrb    w2, [x1, x19]
    cbz     w2, 1f
    ldr     x1, =win_min
    ldrb    w2, [x1, x19]
    cbz     w2, 2f
1:  mov     w2, #1
    b       3f
2:  mov     w2, #0
3:  str     w2, [sp, #-16]!
    mov     w0, w19
    ldr     x1, =app_open
    mov     w2, #1
    strb    w2, [x1, x0]
    ldr     x1, =win_min
    strb    wzr, [x1, x0]
    ldr     x1, =gui_focus
    str     w0, [x1]
    ldr     x1, =app_order
    mov     w2, #0
    mov     w3, #0
1:  cmp     w2, #WIN_COUNT
    b.ge    2f
    ldrb    w4, [x1, x2]
    cmp     w4, w0
    b.eq    3f
    strb    w4, [x1, x3]
    add     w3, w3, #1
3:  add     w2, w2, #1
    b       1b
2:  strb    w0, [x1, x3]
    ldr     w2, [sp], #16
    cbz     w2, 9f
    ldr     x1, =gui_ready
    ldr     w1, [x1]
    cbz     w1, 9f
    ldr     x1, =launchpad_open
    ldr     w1, [x1]
    cbnz    w1, 9f
    mov     w0, w19
    mov     w1, #-1                  // abrir: sobe de baixo
    bl      wm_animate
9:  ldp     x19, x30, [sp], #16
    ret
// app_close: w0=id
app_close:
    stp     x29, x30, [sp, #-16]!
    ldr     x1, =app_open
    strb    wzr, [x1, x0]
    ldr     x1, =win_min
    strb    wzr, [x1, x0]
    ldr     x1, =win_max
    strb    wzr, [x1, x0]
    bl      app_topmost
    ldr     x1, =gui_focus
    str     w0, [x1]
    ldp     x29, x30, [sp], #16
    ret
// app_minimize: w0=id (anima a descer, some, foco seguinte)
app_minimize:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    ldr     x1, =gui_ready
    ldr     w1, [x1]
    cbz     w1, 1f
    mov     w0, w19
    mov     w1, #1                  // minimizar: desce
    bl      wm_animate
1:  ldr     x1, =win_min
    mov     w2, #1
    strb    w2, [x1, x19]
    bl      app_topmost
    ldr     x1, =gui_focus
    str     w0, [x1]
    ldp     x19, x30, [sp], #16
    ret
// app_toggle_max: w0=id
app_toggle_max:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    ldr     x1, =win_max
    ldrb    w2, [x1, x0]
    cbnz    w2, 1f
    // maximizar: guardar atual, ocupar area util
    bl      app_geom
    ldr     x5, =win_saved
    add     x5, x5, w19, uxtw #4
    stp     w0, w1, [x5]
    stp     w2, w3, [x5, #8]
    ldr     x1, =win_max
    mov     w2, #1
    strb    w2, [x1, x19]
    mov     w0, w19
    mov     w1, #12
    mov     w2, #10
    mov     w3, #1000
    mov     w4, #662
    bl      app_set_geom
    b       9f
1:  // restaurar guardada
    ldr     x1, =win_max
    strb    wzr, [x1, x19]
    ldr     x5, =win_saved
    add     x5, x5, w19, uxtw #4
    ldp     w1, w2, [x5]
    ldp     w3, w4, [x5, #8]
    mov     w0, w19
    bl      app_set_geom
9:  cmp     w19, #APP_PIA
    b.ne    8f
    bl      pia_wm_flush_resize
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret
apps_init_state:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
1:  cmp     w19, #WIN_COUNT
    b.ge    2f
    ldr     x0, =app_order
    strb    w19, [x0, x19]
    ldr     x0, =app_open
    strb    wzr, [x0, x19]
    ldr     x0, =win_min
    strb    wzr, [x0, x19]
    ldr     x0, =win_max
    strb    wzr, [x0, x19]
    mov     w0, w19
    bl      app_def_geom
    ldr     x5, =win_cur
    add     x5, x5, w19, uxtw #4
    stp     w0, w1, [x5]
    stp     w2, w3, [x5, #8]
    ldr     x5, =win_saved
    add     x5, x5, w19, uxtw #4
    stp     w0, w1, [x5]
    stp     w2, w3, [x5, #8]
    add     w19, w19, #1
    b       1b
2:  // v0.6.2: nenhuma app abre sozinha; o dock comeca so com
    // gaveta + relogio (mais os fixados de dock.cfg).
    ldr     x0, =gui_focus
    mov     w1, #-1
    str     w1, [x0]
    bl      dock_load_config
    bl      trash_refresh        // contagem p/ icone da lixeira
    ldr     x0, =ed_filename
    ldrb    w1, [x0]
    cbnz    w1, 3f
    ldr     x1, =str_ed_default
3:  cbz     x1, 4f
    mov     w2, #0
5:  ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    cbz     w3, 4f
    add     w2, w2, #1
    cmp     w2, #31
    b.lt    5b
    strb    wzr, [x0, x2]
4:  ldr     x0, =launchpad_open
    str     wzr, [x0]
    ldr     x0, =launchpad_page
    str     wzr, [x0]
    ldr     x0, =dock_hover
    mov     w1, #-1
    str     w1, [x0]
    ldr     x0, =wm_mode
    str     wzr, [x0]
    ldr     x0, =drag_active
    str     wzr, [x0]
    ldr     x0, =alttab_active
    str     wzr, [x0]
    bl      dock_rebuild
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// v0.7: janela do sistema para apps .pia (pia.S, docs/PIA.md)
// Um app .pia aberto de cada vez (limite v1): slot APP_PIA.
// Titulo/icone de pia_current_info/pia_read_icon, tamanho e
// minimos de pia_current_desc; conteudo via pia_dispatch_draw
// (offset+clip do conteudo sao do pia.S), clique/tecla/
// redimensionar/tick via pia_dispatch_*; retorno 2 ou
// pia_close_requested fecha (pia_dispatch_fechar+pia_unload);
// fechar pela janela respeita o veto do callback fechar.
// Notificacao pendente vira toast simples no topo.
// Credito: tiagoclc (autor do PiOS-ASM).
// ============================================================

// pia_wm_refresh: reler instaladas (pia_list, max PIA_WM_MAX)
// + icones para cache. Chamado ao abrir a gaveta, apos
// instalar/desinstalar. Sem SD/pasta: 0 instaladas.
pia_wm_refresh:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // limpar a lista: entradas velhas nao sobrevivem
    ldr     x0, =pia_wm_list
    mov     w1, #(PIA_WM_MAX*96/8)
1:  str     xzr, [x0], #8
    subs    w1, w1, #1
    b.ne    1b
    ldr     x0, =pia_wm_list
    mov     w1, #PIA_WM_MAX
    bl      pia_list
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, #PIA_WM_MAX
    b.le    1f
    mov     w0, #PIA_WM_MAX
1:  mov     w19, w0                 // n (a validar abaixo)
    // Defesa: sd_send_cmd/sd_read_blocks (sd.S) destroem
    // x20/x21 sem guardar, e pia_list guarda max/contagem
    // nesses registos: sem SD devolve 2 com a lista vazia
    // (visto no QEMU). So contam entradas iniciais com
    // nome nao vazio; o resto e fantasma e fica de fora.
    mov     w20, #0
1:  cmp     w20, w19
    b.ge    2f
    mov     w0, #96
    mul     w0, w20, w0
    ldr     x1, =pia_wm_list
    ldrb    w0, [x1, w0, uxtw]      // nome[0]
    cbz     w0, 2f
    add     w20, w20, #1
    b       1b
2:  mov     w19, w20
    ldr     x0, =pia_wm_count
    str     w19, [x0]
    mov     w20, #0                 // i
1:  cmp     w20, w19
    b.ge    9f
    mov     w0, #96
    mul     w0, w20, w0
    ldr     x21, =pia_wm_list
    add     x21, x21, w0, uxtw      // entrada (nome em +0)
    ldr     w0, [x21, #56]          // icone_w
    cbz     w0, 2f
    mov     x0, x21
    mov     w1, #16384
    mul     w1, w20, w1
    ldr     x22, =pia_wm_icons
    add     x1, x22, w1, uxtw
    mov     w2, #16384
    bl      pia_read_icon           // (w<<16)|h, 0 sem, <0 erro
    cmp     w0, #0
    b.gt    3f
2:  mov     w0, #0
3:  ldr     x1, =pia_wm_icon_dims
    str     w0, [x1, x20, lsl #2]
    add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_wm_total: -> entradas da gaveta (sistema + instaladas)
pia_wm_total:
    ldr     x0, =pia_wm_count
    ldr     w0, [x0]
    add     w0, w0, #APP_COUNT
    ret
// pia_wm_pages: -> paginas da gaveta (4x2 por pagina)
pia_wm_pages:
    stp     x29, x30, [sp, #-16]!
    bl      pia_wm_total
    add     w0, w0, #7
    lsr     w0, w0, #3
    cmp     w0, #1
    b.ge    1f
    mov     w0, #1
1:  ldp     x29, x30, [sp], #16
    ret

// pia_wm_label: w0=indice instalada -> x0=nome Latin-1
// (buffer partilhado: usar ja, nao guardar)
pia_wm_label:
    mov     w1, #96
    mul     w0, w0, w1
    ldr     x1, =pia_wm_list
    add     x0, x1, w0, uxtw
    ldr     x1, =pia_wm_label_buf
    mov     w2, #64
    stp     x29, x30, [sp, #-16]!
    bl      pia_utf8_para_latin1
    ldp     x29, x30, [sp], #16
    ldr     x0, =pia_wm_label_buf
    ret

// pia_wm_is_running_idx: w0=indice -> 1 se e o app aberto
pia_wm_is_running_idx:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 9f
    mov     w0, #96
    mul     w0, w19, w0
    ldr     x1, =pia_wm_list
    add     x0, x1, w0, uxtw
    ldr     x1, =pia_current_info
    bl      strcmp
    cmp     w0, #0
    cset    w0, eq
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_title_ptr: -> titulo da janela/tile (app ou generico)
pia_wm_title_ptr:
    ldr     x0, =pia_wm_title
    ldrb    w1, [x0]
    cbnz    w1, 1f
    ldr     x0, =str_app_pia
1:  ret

// ---- toast simples (notificacoes e erros) ----
// pia_wm_toast: x0=texto Latin-1 (copiado, 4 s no topo)
pia_wm_toast:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    ldr     x1, =pia_wm_toast_buf
    mov     w2, #0
1:  cmp     w2, #127
    b.ge    2f
    ldrb    w3, [x19, x2]
    strb    w3, [x1, x2]
    cbz     w3, 3f
    add     w2, w2, #1
    b       1b
2:  strb    wzr, [x1, #127]
3:  bl      uptime_seconds
    add     x0, x0, #4
    ldr     x1, =pia_wm_toast_until
    str     x0, [x1]
    ldr     x1, =pia_wm_toast_shown
    str     wzr, [x1]
    ldp     x19, x30, [sp], #16
    ret
// pia_wm_toast_error: w0=codigo pia (texto de pia_error_text)
pia_wm_toast_error:
    stp     x29, x30, [sp, #-16]!
    bl      pia_error_text
    bl      pia_wm_toast
    ldp     x29, x30, [sp], #16
    ret
// pia_wm_check_notification: -> 1 se recolheu notificacao
pia_wm_check_notification:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =pia_notification_pending
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     x0, =pia_wm_toast_buf
    mov     w1, #128
    bl      pia_notification_take
    cbz     w0, 9f
    bl      uptime_seconds
    add     x0, x0, #4
    ldr     x1, =pia_wm_toast_until
    str     x0, [x1]
    ldr     x1, =pia_wm_toast_shown
    str     wzr, [x1]
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x29, x30, [sp], #16
    ret
// pia_wm_draw_toast: pilula centrada no topo se ativo
pia_wm_draw_toast:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =pia_wm_toast_buf
    ldrb    w1, [x0]
    cbz     w1, 9f
    bl      uptime_seconds
    ldr     x1, =pia_wm_toast_until
    ldr     x1, [x1]
    cmp     x0, x1
    b.ge    9f
    ldr     x0, =pia_wm_toast_shown
    mov     w1, #1
    str     w1, [x0]
    bl      clip_set_full
    ldr     x0, =pia_wm_toast_buf
    bl      text_width
    mov     w19, w0                 // largura texto
    add     w20, w19, #40           // pilula
    cmp     w20, #920
    b.le    1f
    mov     w20, #920
1:  mov     w0, #1024
    sub     w0, w0, w20
    lsr     w21, w0, #1             // x
    add     w0, w21, #2
    mov     w1, #18
    mov     w2, w20
    mov     w3, #36
    mov     w4, #18
    ldr     w5, =GUI_WIN_SHADOW
    mov     w6, #110
    bl      blend_rounded_rect
    mov     w0, w21
    mov     w1, #14
    mov     w2, w20
    mov     w3, #36
    mov     w4, #18
    ldr     w5, =0x002E8A9E
    ldr     w6, =0x000A2E3A
    bl      gradient_rounded_rect
    add     w0, w21, #1
    mov     w1, #15
    sub     w2, w20, #2
    mov     w3, #34
    mov     w4, #17
    ldr     w5, =0x00113644
    ldr     w6, =0x00072631
    bl      gradient_rounded_rect
    // texto centrado, recortado a pilula
    add     w0, w21, #12
    mov     w1, #14
    add     w2, w21, w20
    sub     w2, w2, #12
    mov     w3, #50
    bl      clip_set
    lsr     w0, w19, #1
    mov     w1, #512
    sub     w0, w1, w0
    mov     w1, #22
    ldr     x2, =pia_wm_toast_buf
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    bl      clip_set_full
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---- icone bitmap ARGB8888 escalado (vizinho mais proximo) ----
// pia_wm_draw_bitmap: x0=buf w1=iw w2=ih w3=x w4=y w5=tamanho
pia_wm_draw_bitmap:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1                 // iw
    mov     w21, w2                 // ih
    mov     w22, w3                 // x
    mov     w23, w4                 // y
    mov     w24, w5                 // tamanho
    cbz     w20, 9f
    cbz     w21, 9f
    cbz     w24, 9f
    mov     w25, #0                 // dy
1:  cmp     w25, w24
    b.ge    9f
    mul     w0, w25, w21
    udiv    w0, w0, w24             // sy
    mul     w26, w0, w20            // sy*iw
    str     w26, [sp, #72]
    mov     w26, #0                 // dx
2:  cmp     w26, w24
    b.ge    3f
    mul     w0, w26, w20
    udiv    w0, w0, w24             // sx
    ldr     w1, [sp, #72]
    add     w0, w0, w1
    ldr     w0, [x19, w0, uxtw #2]  // ARGB
    lsr     w3, w0, #24             // alfa
    cbz     w3, 4f
    and     w2, w0, #0x00FFFFFF
    add     w0, w22, w26
    add     w1, w23, w25
    bl      blend_pixel
4:  add     w26, w26, #1
    b       2b
3:  add     w25, w25, #1
    b       1b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret
// pia_wm_draw_cur_icon: w0=x w1=y w2=tamanho (app aberto)
pia_wm_draw_cur_icon:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    str     w2, [sp, #24]
    ldr     x0, =pia_wm_cur_icon_dims
    ldr     w0, [x0]
    cbz     w0, 9f
    lsr     w1, w0, #16
    and     w2, w0, #0xFFFF
    ldr     x0, =pia_wm_cur_icon
    mov     w3, w19
    mov     w4, w20
    ldr     w5, [sp, #24]
    bl      pia_wm_draw_bitmap
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
// pia_wm_draw_list_icon: w0=idx w1=x w2=y w3=tamanho
pia_wm_draw_list_icon:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    ldr     x0, =pia_wm_icon_dims
    ldr     w0, [x0, x19, lsl #2]
    cbz     w0, 9f
    lsr     w1, w0, #16
    and     w2, w0, #0xFFFF
    mov     w3, #16384
    mul     w3, w19, w3
    ldr     x0, =pia_wm_icons
    add     x0, x0, w3, uxtw
    mov     w3, w20
    mov     w4, w21
    mov     w5, w22
    bl      pia_wm_draw_bitmap
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---- abrir / fechar ----
// pia_wm_open_by_name: x0=nome (UTF-8) -> w0=0 aberto, erro.
// Ja aberto: foca a janela (-11 se for outro app, com aviso).
pia_wm_open_by_name:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // nome
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     x0, x19
    ldr     x1, =pia_current_info
    bl      strcmp
    cbnz    w0, 2f
    mov     w0, #APP_PIA            // mesmo app: focar
    bl      app_raise
    bl      dock_rebuild
    mov     w0, #0
    b       9f
2:  ldr     x0, =str_pia_busy
    bl      pia_wm_toast
    mov     w0, #APP_PIA
    bl      app_raise
    mov     w0, #-11
    b       9f
1:  mov     x0, x19
    bl      pia_launch
    cbnz    w0, 3f
    // titulo Latin-1 de pia_current_info
    ldr     x0, =pia_current_info
    ldr     x1, =pia_wm_title
    mov     w2, #64
    bl      pia_utf8_para_latin1
    // icone do app aberto (se houver)
    ldr     x0, =pia_wm_cur_icon_dims
    str     wzr, [x0]
    mov     x0, x19
    ldr     x1, =pia_wm_cur_icon
    mov     w2, #16384
    bl      pia_read_icon
    cmp     w0, #0
    b.le    4f
    ldr     x1, =pia_wm_cur_icon_dims
    str     w0, [x1]
4:  // tamanho/minimos do desc (conteudo -> janela +16/+44)
    ldr     x20, =pia_current_desc
    ldr     w21, [x20, #4]          // largura inicial
    add     w21, w21, #16
    ldr     w22, [x20, #8]          // altura inicial
    add     w22, w22, #44
    ldr     w0, [x20, #12]          // largura minima
    cmp     w0, #120
    b.ge    5f
    mov     w0, #240
5:  add     w0, w0, #16
    cmp     w0, #1000
    b.le    5f
    mov     w0, #1000
5:  ldr     x1, =pia_wm_min_w
    str     w0, [x1]
    ldr     w0, [x20, #16]          // altura minima
    cmp     w0, #80
    b.ge    5f
    mov     w0, #160
5:  add     w0, w0, #44
    cmp     w0, #662
    b.le    5f
    mov     w0, #662
5:  ldr     x1, =pia_wm_min_h
    str     w0, [x1]
    // janela centrada na area util (acima do dock)
    mov     w0, #1024
    sub     w0, w0, w21
    lsr     w1, w0, #1              // x
    cmp     w1, #0
    b.ge    6f
    mov     w1, #0
6:  mov     w0, #672
    sub     w0, w0, w22
    lsr     w2, w0, #1              // y
    cmp     w2, #8
    b.ge    6f
    mov     w2, #8
6:  ldr     x0, =win_max
    strb    wzr, [x0, #APP_PIA]
    ldr     x0, =win_min
    strb    wzr, [x0, #APP_PIA]
    mov     w0, #APP_PIA
    mov     w3, w21
    mov     w4, w22
    bl      app_set_geom
    ldr     x0, =pia_wm_resize_pending
    str     wzr, [x0]               // tamanho inicial nao e resize
    ldr     x0, =pia_wm_last_tick
    str     xzr, [x0]
    mov     w0, #APP_PIA
    bl      app_raise               // abre/foco/anima/desenha
    bl      dock_rebuild
    bl      pia_wm_check_notification
    mov     w0, #0
    b       9f
3:  str     w0, [sp, #40]
    bl      pia_wm_toast_error
    ldr     w0, [sp, #40]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_wm_open_index: w0=indice na lista da gaveta -> w0=0/erro
pia_wm_open_index:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #0
    b.lt    9f
    ldr     x0, =pia_wm_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    mov     w0, #96
    mul     w0, w19, w0
    ldr     x1, =pia_wm_list
    add     x0, x1, w0, uxtw
    bl      pia_wm_open_by_name
    b       8f
9:  mov     w0, #-9
8:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_close: w0=1 forcado (app pediu sair: fechar e
// descarregar mesmo se o callback vetar); w0=0 pela janela
// (veto respeitado, com aviso). -> w0=1 fechou
pia_wm_close:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      pia_dispatch_fechar
    cbnz    w19, 1f                 // forcado: ignora veto
    cbnz    w0, 1f
    ldr     x0, =pia_close_requested
    ldr     w0, [x0]
    cbnz    w0, 1f
    ldr     x0, =str_pia_veto
    bl      pia_wm_toast
    mov     w0, #0
    b       9f
1:  bl      pia_unload
2:  mov     w0, #APP_PIA
    bl      app_close
    ldr     x0, =pia_wm_title
    strb    wzr, [x0]
    ldr     x0, =pia_wm_cur_icon_dims
    str     wzr, [x0]
    ldr     x0, =pia_wm_resize_pending
    str     wzr, [x0]
    bl      dock_rebuild
    bl      pia_wm_check_notification
    mov     w0, #1
9:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_after_event: w0=retorno do callback -> w0=1 se
// fechou (retorno 2 ou pia_close_requested)
pia_wm_after_event:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      pia_wm_check_notification
    cmp     w19, #2
    b.eq    1f
    ldr     x0, =pia_close_requested
    ldr     w0, [x0]
    cbz     w0, 9f
1:  mov     w0, #1
    bl      pia_wm_close
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_flush_resize: despachar redimensionar pendente
// -> w0=retorno do callback (0 se nada), w1=1 se fechou
pia_wm_flush_resize:
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =pia_wm_resize_pending
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     x0, =pia_wm_resize_pending
    str     wzr, [x0]
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     x0, =pia_wm_resize_w
    ldr     w0, [x0]
    ldr     x1, =pia_wm_resize_h
    ldr     w1, [x1]
    bl      pia_dispatch_redimensionar
    mov     w19, w0
    bl      pia_wm_after_event
    mov     w1, w0
    mov     w0, w19
    b       8f
9:  mov     w0, #0
    mov     w1, #0
8:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_sync_mouse: w0=botoes (posicao absoluta p/ ler_rato)
pia_wm_sync_mouse:
    mov     w2, w0
    ldr     x0, =mouse_x
    ldr     w0, [x0]
    ldr     x1, =mouse_y
    ldr     w1, [x1]
    b       pia_mouse_set

// pia_wm_click_content: w0=lx w1=ly (rel. janela) w2=direito
pia_wm_click_content:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    sub     w19, w0, #8             // rel. conteudo
    sub     w20, w1, #36
    mov     w21, w2
    cmp     w19, #0
    b.lt    9f
    cmp     w20, #0
    b.lt    9f
    mov     w0, #1
    bl      pia_wm_sync_mouse
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #1                  // pressionado
    bl      pia_dispatch_clique
    bl      pia_wm_after_event
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_wm_mouse_release: largar o botao sobre o conteudo
// despacha clique pressionado=0 (se a janela esta no topo)
pia_wm_mouse_release:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 9f
    mov     w0, #APP_PIA
    bl      app_is_open
    cbz     w0, 9f
    mov     w0, #APP_PIA
    bl      app_is_min
    cbnz    w0, 9f
    bl      app_topmost
    cmp     w0, #APP_PIA
    b.ne    9f
    mov     w0, #APP_PIA
    bl      app_geom
    mov     w19, w0                 // x
    mov     w20, w1                 // y
    mov     w21, w2                 // w
    mov     w22, w3                 // h
    ldr     x0, =mouse_x
    ldr     w0, [x0]
    sub     w0, w0, w19
    sub     w0, w0, #8               // rel. conteudo
    cmp     w0, #0
    b.lt    9f
    sub     w1, w21, #16
    cmp     w0, w1
    b.ge    9f
    str     w0, [sp, #40]
    ldr     x0, =mouse_y
    ldr     w0, [x0]
    sub     w0, w0, w20
    sub     w0, w0, #36
    cmp     w0, #0
    b.lt    9f
    sub     w1, w22, #44
    cmp     w0, w1
    b.ge    9f
    mov     w1, w0
    ldr     w0, [sp, #40]
    mov     w2, #0
    mov     w3, #0                  // largado
    bl      pia_dispatch_clique
    bl      pia_wm_after_event
    mov     w0, #0
    bl      pia_wm_sync_mouse
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_wm_dispatch_key: w0=tecla -> w0=retorno, w1=1 fechou.
// Com callback tecla despacha; sem callback, fila ler_tecla.
pia_wm_dispatch_key:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #48]
    cbnz    x0, 1f
    mov     w0, w19
    bl      pia_key_inject
    mov     w0, #0
    mov     w1, #0
    b       9f
1:  mov     w0, w19
    bl      pia_dispatch_tecla
    mov     w19, w0
    bl      pia_wm_after_event
    mov     w1, w0
    mov     w0, w19
9:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_periodic: ~50 ms (wm_periodic_tick) -> w0=acao:
// 0 nada, 1 redesenhar conteudo, 2 redesenho total (toast/
// fechou). Resize pendente, notificacao, tick (flags bit0),
// redesenho pedido. Tick corre mesmo minimizado/sem foco;
// redesenho so se a janela estiver visivel.
pia_wm_periodic:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, #0                 // acao
    bl      pia_wm_check_notification
    cbz     w0, 1f
    mov     w19, #2
1:  // toast expirou e estava visivel: limpar do ecra
    ldr     x0, =pia_wm_toast_buf
    ldrb    w0, [x0]
    cbz     w0, 2f
    bl      uptime_seconds
    ldr     x1, =pia_wm_toast_until
    ldr     x1, [x1]
    cmp     x0, x1
    b.lt    2f
    ldr     x0, =pia_wm_toast_shown
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x0, =pia_wm_toast_buf
    strb    wzr, [x0]
    ldr     x0, =pia_wm_toast_shown
    str     wzr, [x0]
    mov     w19, #2
2:  ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 9f
    bl      pia_wm_flush_resize
    cbnz    w1, 8f                  // fechou no resize
    cmp     w0, #1
    b.ne    3f
    mov     w19, #1
3:  ldr     x0, =pia_current_desc
    ldr     w0, [x0, #20]           // flags
    tst     w0, #1
    b.eq    5f
    // ms desde o ultimo tick (contador do sistema)
    mrs     x0, cntpct_el0
    ldr     x1, =pia_wm_last_tick
    ldr     x2, [x1]
    str     x0, [x1]
    cbz     x2, 4f
    sub     x0, x0, x2
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    mul     x0, x0, x2
    udiv    x0, x0, x1             // ms
    cmp     x0, #1000
    b.le    6f
    mov     x0, #1000
    b       6f
4:  mov     x0, #50
6:  bl      pia_dispatch_tick
    mov     w20, w0
    bl      pia_wm_after_event
    cbnz    w0, 8f
    cmp     w20, #1
    b.ne    5f
    mov     w19, #1
5:  ldr     x0, =pia_redraw_requested
    ldr     w0, [x0]
    cbz     w0, 7f
    cmp     w19, #0
    b.ne    7f
    mov     w19, #1
7:  cmp     w19, #1
    b.ne    9f
    mov     w0, #APP_PIA            // visivel?
    bl      app_is_open
    cbz     w0, 10f
    mov     w0, #APP_PIA
    bl      app_is_min
    cbz     w0, 9f
10: mov     w19, #0                 // minimizada: nao redesenha
    b       9f
8:  mov     w19, #2
9:  mov     w0, w19
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
str_pia_busy:   .asciz "J\341 h\341 um aplicativo .pia aberto (um de cada vez)."
str_pia_veto:   .asciz "O aplicativo recusou fechar."
str_pia_none:   .asciz "Nenhum aplicativo .pia aberto."
.section .data,"aw",@progbits
.align 3
pia_wm_min_w:   .word 256
pia_wm_min_h:   .word 204
.section .bss,"aw",@nobits
.align 3
pia_wm_count:       .word 0
pia_wm_cur_icon_dims: .word 0
pia_wm_resize_pending: .word 0
pia_wm_resize_w:    .word 0
pia_wm_resize_h:    .word 0
pia_wm_close_pending: .word 0
pia_wm_toast_shown: .word 0
pia_wm_suppress_cur_icon: .word 0
pia_wm_last_tick:   .quad 0
pia_wm_toast_until: .quad 0
pia_wm_icon_dims:   .space PIA_WM_MAX*4
pia_wm_title:       .space 64
pia_wm_label_buf:   .space 64
pia_wm_toast_buf:   .space 128
pia_wm_list:        .space PIA_WM_MAX*96
pia_wm_cur_icon:    .space 16384
pia_wm_icons:       .space PIA_WM_MAX*16384
.section .text,"ax",@progbits


// ---------- desenho do ambiente ----------
// Chamado por gui_draw_desktop (gui.S) depois de pintar o fundo.
apps_draw_all:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      clip_set_full
    mov     w19, #0
1:  cmp     w19, #WIN_COUNT
    b.ge    2f
    ldr     x0, =app_order
    ldrb    w20, [x0, x19]
    mov     w0, w20
    bl      app_is_open
    cbz     w0, 3f
    mov     w0, w20
    bl      app_is_min
    cbnz    w0, 3f
    mov     w0, w20
    bl      app_draw_window
3:  add     w19, w19, #1
    b       1b
2:  ldr     x0, =launchpad_open
    ldr     w0, [x0]
    cbz     w0, 4f
    bl      draw_launchpad
    b       5f
4:  bl      draw_dock
5:  bl      clip_set_full
    ldr     x0, =alttab_active
    ldr     w0, [x0]
    cbz     w0, 6f
    bl      draw_alttab
6:  ldr     x0, =wm_mode
    ldr     w0, [x0]
    cbz     w0, 7f
    bl      draw_wm_banner
7:  // app .pia pediu fechar dentro de desenhar: fechar ja
    // com a cena desenhada e redesenhar uma vez sem ele
    ldr     x0, =pia_wm_close_pending
    ldr     w0, [x0]
    cbz     w0, 8f
    ldr     x0, =pia_wm_close_pending
    str     wzr, [x0]
    mov     w0, #1
    bl      pia_wm_close
    bl      gui_draw_desktop
    b       9f
8:  bl      pia_wm_draw_toast
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// dock_rebuild: dock_ids[] = -1 (gaveta), favoritas, abertas
// nao favoritas, e a Lixeira como ultimo item (ponta direita,
// a direita do relogio). Calcula dock_n/spacing/centros.
dock_rebuild:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    ldr     x19, =dock_ids
    mov     w0, #-1
    strb    w0, [x19]
    mov     w20, #1                 // n
    ldr     x21, =dock_favorites
    ldr     x0, =dock_fav_count
    ldr     w22, [x0]
    mov     w23, #0
1:  cmp     w23, w22
    b.ge    2f
    ldrb    w0, [x21, x23]
    cmp     w0, #APP_TRASH
    b.eq    8f                      // lixeira: nunca no meio
    strb    w0, [x19, x20]
    add     w20, w20, #1
8:  add     w23, w23, #1
    b       1b
2:  mov     w21, #0                 // id
3:  cmp     w21, #WIN_COUNT
    b.ge    5f
    cmp     w21, #APP_TRASH
    b.eq    4f                      // lixeira: item final fixo
    mov     w0, w21
    bl      app_is_open
    cbz     w0, 4f
    // ja esta no dock?
    mov     w22, #1
6:  cmp     w22, w20
    b.ge    7f
    ldrb    w0, [x19, x22]
    cmp     w0, w21
    b.eq    4f
    add     w22, w22, #1
    b       6b
7:  strb    w21, [x19, x20]
    add     w20, w20, #1
4:  add     w21, w21, #1
    b       3b
5:  // Lixeira: ultimo item, sozinha a direita do relogio
    mov     w0, #APP_TRASH
    strb    w0, [x19, x20]
    add     w20, w20, #1
    ldr     x0, =dock_n
    str     w20, [x0]
    // espacamento: slots de icone (esquerda + lixeira) cabem
    // em 776 px; o resto e separadores + relogio + margens
    mov     w0, #776
    udiv    w0, w0, w20             // espacamento
    cmp     w0, #62
    b.le    1f
    mov     w0, #62
1:  cmp     w0, #34
    b.ge    1f
    mov     w0, #34
1:  ldr     x1, =dock_spacing
    str     w0, [x1]
    mov     w23, w0                 // spacing
    sub     w21, w20, #1
    mul     w21, w0, w21            // largura dos icones esq.
    // capsula: 12 + icones esq. + 10 + sep/16 + relogio +
    //  10 + sep/16 + slot da lixeira (spacing) + 12
    add     w24, w21, w23
    add     w24, w24, #(12 + 10 + 16 + DOCK_CLOCK_W + 10 + 16 + 12)
    cmp     w24, #980
    b.le    1f
    mov     w24, #980
1:  ldr     x1, =dock_w
    str     w24, [x1]
    mov     w0, #1024
    sub     w0, w0, w24
    lsr     w0, w0, #1              // dock_x centrado
    ldr     x1, =dock_x
    str     w0, [x1]
    add     w2, w0, #12
    lsr     w1, w23, #1
    add     w2, w2, w1              // centro do item 0
    ldr     x1, =dock_start_cx
    str     w2, [x1]
    add     w2, w0, #12
    add     w2, w2, w21
    add     w2, w2, #10             // separador x
    ldr     x1, =dock_sep_x
    str     w2, [x1]
    add     w2, w2, #16             // relogio x
    ldr     x1, =dock_clock_x
    str     w2, [x1]
    add     w2, w2, #(DOCK_CLOCK_W + 10) // separador 2 x
    ldr     x1, =dock_sep2_x
    str     w2, [x1]
    add     w2, w2, #16             // slot da lixeira x
    lsr     w1, w23, #1
    add     w2, w2, w1              // centro da lixeira
    ldr     x1, =dock_trash_cx
    str     w2, [x1]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- dock personalizavel: fixar/desafixar ----------
// dock_is_pinned: w0=id -> w0=1 se fixado
dock_is_pinned:
    ldr     x1, =dock_fav_count
    ldr     w1, [x1]
    ldr     x2, =dock_favorites
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    2f
    ldrb    w4, [x2, x3]
    cmp     w4, w0
    b.eq    3f
    add     w3, w3, #1
    b       1b
3:  mov     w0, #1
    ret
2:  mov     w0, #0
    ret

// dock_toggle_pin: w0=id; fixa no fim ou desafixa (sem fechar
// a app), grava dock.cfg (erro ignorado) e reconstroi o dock.
dock_toggle_pin:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #0
    b.lt    9f
    cmp     w19, #WIN_COUNT
    b.ge    9f
    cmp     w19, #APP_TRASH
    b.eq    9f                      // lixeira: posicao fixa
    ldr     x20, =dock_favorites
    ldr     x0, =dock_fav_count
    ldr     w1, [x0]                // count
    mov     w2, #0                  // i
1:  cmp     w2, w1
    b.ge    3f
    ldrb    w3, [x20, x2]
    cmp     w3, w19
    b.eq    2f
    add     w2, w2, #1
    b       1b
2:  // desafixar: deslocar os seguintes para tras
    add     w3, w2, #1
    cmp     w3, w1
    b.ge    4f
    ldrb    w4, [x20, x3]
    strb    w4, [x20, x2]
    add     w2, w2, #1
    b       2b
4:  sub     w1, w1, #1
    ldr     x0, =dock_fav_count
    str     w1, [x0]
    b       5f
3:  // fixar no fim (se houver espaco)
    cmp     w1, #WIN_COUNT
    b.ge    9f
    strb    w19, [x20, x1]
    add     w1, w1, #1
    ldr     x0, =dock_fav_count
    str     w1, [x0]
5:  bl      dock_save_config
    bl      dock_rebuild
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// dock_load_config: uma vez por arranque, le dock.cfg do
// PiOSFS (IDs decimais separados por espacos/virgulas/linhas).
// Sem ficheiro/SD: padrao Cal/Calc/Terminal. ID da
// Lixeira em dock.cfg antigo e ignorado (posicao fixa).
// Config existente (mesmo vazia) substitui o padrao.
dock_load_config:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =dock_cfg_loaded
    ldr     w1, [x0]
    cbnz    w1, 9f
    mov     w1, #1
    str     w1, [x0]
    // padrao sem dock.cfg: Calendario, Calculadora, Terminal
    // (gaveta, relogio e Lixeira a direita sao sempre do dock)
    ldr     x0, =dock_favorites
    mov     w1, #APP_CAL
    strb    w1, [x0]
    mov     w1, #APP_CALC
    strb    w1, [x0, #1]
    mov     w1, #APP_TERM
    strb    w1, [x0, #2]
    ldr     x0, =dock_fav_count
    mov     w1, #3
    str     w1, [x0]
    ldr     x0, =str_dock_cfg
    ldr     x1, =dock_cfg_buf
    mov     w2, #255
    bl      fs_read_file            // w0=bytes ou -1
    cmp     w0, #0
    b.lt    9f                      // sem config: fica o padrao
    // config existe (mesmo vazia): substitui o padrao
    ldr     x1, =dock_fav_count
    str     wzr, [x1]
    cbz     w0, 9f
    mov     w19, w0                 // comprimento
    ldr     x20, =dock_cfg_buf
    mov     w21, #0                 // pos
    mov     w22, #-1                // numero em curso (-1=nenhum)
1:  cmp     w21, w19
    b.ge    6f
    ldrb    w0, [x20, x21]
    add     w21, w21, #1
    cmp     w0, #'0'
    b.lt    4f
    cmp     w0, #'9'
    b.gt    4f
    sub     w0, w0, #'0'
    cmp     w22, #0
    b.ge    2f
    mov     w22, w0
    b       1b
2:  mov     w1, #10
    mul     w22, w22, w1
    add     w22, w22, w0
    cmp     w22, #1000
    b.le    1b
    mov     w22, #1000              // satura: invalido no fim
    b       1b
4:  cmp     w22, #0
    b.lt    1b
    mov     w0, w22
    mov     w22, #-1
    bl      dock_pin_from_cfg
    b       1b
6:  cmp     w22, #0
    b.lt    9f
    mov     w0, w22
    bl      dock_pin_from_cfg
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// dock_pin_from_cfg: w0=id; acrescenta se valido e nao repetido
dock_pin_from_cfg:
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #WIN_COUNT
    b.ge    9f
    cmp     w0, #APP_TRASH
    b.eq    9f                      // migracao: ID antigo ignorado
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      dock_is_pinned
    cbnz    w0, 8f
    ldr     x0, =dock_fav_count
    ldr     w1, [x0]
    cmp     w1, #WIN_COUNT
    b.ge    8f
    ldr     x2, =dock_favorites
    strb    w19, [x2, x1]
    add     w1, w1, #1
    str     w1, [x0]
8:  ldp     x19, x30, [sp], #16
9:  ret

// dock_save_config: grava "2 4 5\n" em dock.cfg; erro
// (sem SD/PiOSFS v2) e silencioso: os fixados ficam em memoria.
dock_save_config:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x19, =dock_cfg_buf
    mov     w20, #0                 // pos no buffer
    ldr     x0, =dock_fav_count
    ldr     w21, [x0]
    mov     w22, #0                 // i
1:  cmp     w22, w21
    b.ge    4f
    ldr     x0, =dock_favorites
    ldrb    w0, [x0, x22]
    cmp     w0, #10
    b.lt    2f
    mov     w1, #10
    udiv    w2, w0, w1
    msub    w3, w2, w1, w0
    add     w2, w2, #'0'
    strb    w2, [x19, x20]
    add     w20, w20, #1
    add     w3, w3, #'0'
    strb    w3, [x19, x20]
    add     w20, w20, #1
    b       3f
2:  add     w0, w0, #'0'
    strb    w0, [x19, x20]
    add     w20, w20, #1
3:  mov     w0, #' '
    strb    w0, [x19, x20]
    add     w20, w20, #1
    add     w22, w22, #1
    b       1b
4:  mov     w0, #10
    strb    w0, [x19, x20]
    add     w20, w20, #1
    ldr     x0, =str_dock_cfg
    mov     x1, x19
    mov     w2, w20
    bl      fs_write_file           // resultado ignorado
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// launchpad_icon_at: id sob o cursor na gaveta ou -1
launchpad_icon_at:
    stp     x19, x30, [sp, #-16]!
    bl      pia_wm_total
    mov     w19, w0                 // total de entradas
    ldr     x0, =launchpad_page
    ldr     w1, [x0]
    lsl     w1, w1, #3              // primeira entrada da pagina
    ldr     x0, =mouse_x
    ldr     w2, [x0]
    ldr     x0, =mouse_y
    ldr     w3, [x0]
    mov     w4, #0                  // indice na pagina
1:  cmp     w4, #8
    b.ge    9f
    add     w5, w1, w4
    cmp     w5, w19
    b.ge    9f
    and     w6, w4, #3
    mov     w0, #200
    mul     w6, w6, w0
    add     w6, w6, #212            // cx
    lsr     w7, w4, #2
    mov     w0, #220
    mul     w7, w7, w0
    add     w7, w7, #250            // cy
    sub     w0, w2, w6
    cmp     w0, #0
    b.ge    2f
    neg     w0, w0
2:  cmp     w0, #52
    b.gt    3f
    sub     w0, w3, w7
    cmp     w0, #-62
    b.lt    3f
    cmp     w0, #70
    b.gt    3f
    mov     w0, w5
    b       8f
3:  add     w4, w4, #1
    b       1b
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

// dock_center_x: w0=item -> w0=centro x. O ultimo item e a
// Lixeira, sozinha a direita do relogio (dock_trash_cx).
dock_center_x:
    ldr     x1, =dock_n
    ldr     w1, [x1]
    sub     w1, w1, #1
    cmp     w0, w1
    b.ne    1f
    ldr     x1, =dock_trash_cx
    ldr     w0, [x1]
    ret
1:  ldr     x1, =dock_spacing
    ldr     w1, [x1]
    mul     w0, w0, w1
    ldr     x1, =dock_start_cx
    ldr     w1, [x1]
    add     w0, w0, w1
    ret
// dock_item_id: w0=item -> w0=id ou -1 (gaveta)
dock_item_id:
    ldr     x1, =dock_ids
    ldrsb   w0, [x1, x0]
    ret
// dock_hover_at: -> w0=item sob o cursor ou -1
dock_hover_at:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =launchpad_open
    ldr     w0, [x0]
    cbnz    w0, 9f
    ldr     x0, =mouse_y
    ldr     w0, [x0]
    cmp     w0, #DOCK_Y
    b.lt    9f
    cmp     w0, #(DOCK_Y + DOCK_H)
    b.ge    9f
    bl      dock_rebuild
    ldr     x0, =mouse_x
    ldr     w19, [x0]
    ldr     x0, =dock_n
    ldr     w20, [x0]
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    9f
    mov     w0, w21
    bl      dock_center_x
    sub     w0, w19, w0
    cmp     w0, #0
    b.ge    2f
    neg     w0, w0
2:  ldr     x1, =dock_spacing
    ldr     w1, [x1]
    lsr     w1, w1, #1
    cmp     w0, w1
    b.le    3f
    add     w21, w21, #1
    b       1b
3:  mov     w0, w21
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// dock_hover_update: chamado por gui_move depois de mover o
// cursor (fundo ja restaurado). Se o item sob o cursor mudar,
// redesenha a cena (magnificacao) sem o cursor.
dock_hover_update:
    stp     x29, x30, [sp, #-16]!
    bl      dock_hover_at
    ldr     x1, =dock_hover
    ldr     w2, [x1]
    cmp     w0, w2
    b.eq    1f
    str     w0, [x1]
    bl      gui_draw_desktop
1:  ldp     x29, x30, [sp], #16
    ret

// draw_dock_tile: w0=item w1=tamanho
// Icone SSAA (cache por tamanho: magnificacao fluida sem
// redesenhar glifos). Item 0 = gaveta (grelha 3x3 squircle).
draw_dock_tile:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    bl      dock_center_x
    mov     w21, w0
    lsr     w0, w20, #1
    sub     w22, w21, w0            // x
    mov     w23, #DOCK_CY
    sub     w23, w23, w0            // y
    cbz     w19, dock_tile_launchpad
    mov     w0, w19
    bl      dock_item_id
    mov     w19, w0                 // id
    mov     w4, w20                 // glifo = min(56, azulejo)
    cmp     w4, #56
    b.le    1f
    mov     w4, #56
1:  sub     w5, w20, w4
    lsr     w5, w5, #1
    mov     w6, w5
    mov     w0, w19
    mov     w1, w22
    mov     w2, w23
    mov     w3, w20
    mov     w7, #0
    mov     w8, #0
    bl      draw_app_icon_ex
    b       dock_tile_done
dock_tile_launchpad:
    ldr     x0, =icon_req_tile
    str     w20, [x0]
    sub     sp, sp, #64
    str     w22, [sp]
    str     w23, [sp, #4]
    str     w20, [sp, #8]
    str     w20, [sp, #12]
    ldr     x0, =dock_launchpad_cb
    str     x0, [sp, #16]
    str     wzr, [sp, #24]
    str     w20, [sp, #28]
    str     wzr, [sp, #32]
    str     wzr, [sp, #36]
    mov     w0, #6
    str     w0, [sp, #40]
    mov     x0, sp
    bl      ssaa_draw
    add     sp, sp, #64
dock_tile_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// dock_launchpad_cb: callback SSAA do icone da gaveta
dock_launchpad_cb:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    lsr     w19, w1, #8             // SS
    mov     w20, w2                 // origem
    ldr     x0, =icon_req_tile
    ldr     w21, [x0]
    mul     w21, w21, w19           // tamanho hi-res
    mov     w0, w20
    mov     w1, w20
    mov     w2, w21
    mov     w3, #0
    ldr     w4, =COL_TEAL_L
    ldr     w5, =COL_TEAL
    bl      icon_tile
    // grelha 3x3 em caixa logica 56, quadrados squircle
    mov     w22, #0
1:  cmp     w22, #9
    b.ge    9f
    mov     w0, #3
    udiv    w23, w22, w0            // linha
    msub    w24, w23, w0, w22       // coluna
    mov     w0, #14
    mul     w0, w24, w0
    add     w0, w0, #9              // x logico
    mul     w0, w0, w21
    mov     w1, #56
    udiv    w0, w0, w1
    add     w25, w20, w0
    mov     w0, #14
    mul     w0, w23, w0
    add     w0, w0, #9
    mul     w0, w0, w21
    mov     w1, #56
    udiv    w0, w0, w1
    add     w26, w20, w0
    mov     w0, #10
    mul     w0, w0, w21
    mov     w1, #56
    udiv    w0, w0, w1              // tamanho do quadrado
    mov     w2, w0
    mov     w3, w0
    mov     w0, w25
    mov     w1, w26
    lsr     w4, w2, #2
    cmp     w22, #4
    b.eq    2f
    ldr     w5, =GUI_WHITE
    ldr     w6, =0x00C9D4D8
    b       3f
2:  ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
3:  bl      gradient_squircle_rect
    add     w22, w22, #1
    b       1b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret


// ============================================================
// Sistema de icones por codigo (v0.6.2): glifos desenhados
// com primitivos suaves (gradientes arredondados, circulos
// AA, linhas AA, triangulos AA, brilho translucido, sombra)
// numa caixa logica 56x56 escalavel (icon_sc256: 256=dock,
// 384=gaveta, 320=alt+tab). Sem bitmaps nem imagens externas.
// w20=x w21=y w28=escala*256 durante o desenho do glifo.
// ============================================================
.macro GS reg, val
    mov     \reg, #\val
    mul     \reg, \reg, w28
    asr     \reg, \reg, #8
.endm
.macro GX reg, dx
    GS      \reg, \dx
    add     \reg, w20, \reg
.endm
.macro GY reg, dy
    GS      \reg, \dy
    add     \reg, w21, \reg
.endm
.macro GRECT dx, dy, w, h, cor
    GX      w0, \dx
    GY      w1, \dy
    GS      w2, \w
    GS      w3, \h
    ldr     w4, =\cor
    bl      fill_rect
.endm
.macro GRRECT dx, dy, w, h, r, cor
    GX      w0, \dx
    GY      w1, \dy
    GS      w2, \w
    GS      w3, \h
    GS      w4, \r
    ldr     w5, =\cor
    bl      fill_rounded_rect
.endm
.macro GGRAD dx, dy, w, h, r, topo, fundo
    GX      w0, \dx
    GY      w1, \dy
    GS      w2, \w
    GS      w3, \h
    GS      w4, \r
    ldr     w5, =\topo
    ldr     w6, =\fundo
    bl      gradient_rounded_rect
.endm
.macro GBLEND dx, dy, w, h, r, cor, alfa
    GX      w0, \dx
    GY      w1, \dy
    GS      w2, \w
    GS      w3, \h
    GS      w4, \r
    ldr     w5, =\cor
    mov     w6, #\alfa
    bl      blend_rounded_rect
.endm
.macro GCIRC cx, cy, r, cor
    GX      w0, \cx
    GY      w1, \cy
    GS      w2, \r
    ldr     w3, =\cor
    bl      fill_circle
.endm
.macro GLINE x0, y0, x1, y1, cor
    GX      w0, \x0
    GY      w1, \y0
    GX      w2, \x1
    GY      w3, \y1
    ldr     w4, =\cor
    bl      draw_line
.endm
.macro GTRI_R dx, cy, meia, comp, cor
    GX      w0, \dx
    GY      w1, \cy
    GS      w2, \meia
    GS      w3, \comp
    ldr     w4, =\cor
    bl      fill_tri_right
.endm
.macro GTRI_U cx, ytopo, meia, alt, cor
    GX      w0, \cx
    GY      w1, \ytopo
    GS      w2, \meia
    GS      w3, \alt
    ldr     w4, =\cor
    bl      fill_tri_up
.endm
.macro GTRI_D cx, ybase, meia, alt, cor
    GX      w0, \cx
    GY      w1, \ybase
    GS      w2, \meia
    GS      w3, \alt
    ldr     w4, =\cor
    bl      fill_tri_down
.endm
.macro GTEXT dx, dy, str, cor
    // Fonte fixa nao escala no SSAA: durante a renderizacao
    // hi-res o texto e suprimido (icon_suppress_text) e
    // desenhado depois da reducao por draw_app_icon, ja com
    // anti-aliasing da fonte proporcional.
    ldr     x0, =icon_suppress_text
    ldr     w0, [x0]
    cbnz    w0, 2f
    GX      w0, \dx
    GY      w1, \dy
    ldr     x2, =\str
    ldr     w3, =\cor
    mov     w4, #1
    cmp     w28, #340
    b.le    1f
    mov     w4, #2
1:  bl      draw_text_p
2:
.endm

// draw_app_icon_glyph: w0=id w1=x w2=y (caixa 56x56 * escala)
draw_app_icon_glyph:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0                 // id
    mov     w20, w1                 // x
    mov     w21, w2                 // y
    ldr     x0, =icon_sc256
    ldr     w28, [x0]               // escala
    cmp     w19, #APP_TERM
    b.eq    glyph_term
    cmp     w19, #APP_ABOUT
    b.eq    glyph_about
    cmp     w19, #APP_EDITOR
    b.eq    glyph_editor
    cmp     w19, #APP_CAL
    b.eq    glyph_cal
    cmp     w19, #APP_CALC
    b.eq    glyph_calc
    cmp     w19, #APP_CLOCK
    b.eq    glyph_clock
    cmp     w19, #APP_MONITOR
    b.eq    glyph_monitor
    cmp     w19, #APP_MIDI
    b.eq    glyph_midi
    cmp     w19, #APP_IMAGES
    b.eq    glyph_images
    cmp     w19, #APP_MUSIC
    b.eq    glyph_music
    cmp     w19, #APP_EMAIL
    b.eq    glyph_email
    cmp     w19, #APP_MSGS
    b.eq    glyph_msgs
    cmp     w19, #APP_VIDEO
    b.eq    glyph_video
    cmp     w19, #APP_AUDIO
    b.eq    glyph_audio
    cmp     w19, #APP_SHEET
    b.eq    glyph_sheet
    cmp     w19, #APP_SLIDES
    b.eq    glyph_slides
    cmp     w19, #APP_3D
    b.eq    glyph_3d
    cmp     w19, #APP_FILES
    b.eq    glyph_files
    cmp     w19, #APP_TRASH
    b.eq    glyph_trash
    cmp     w19, #APP_SETTINGS
    b.eq    glyph_settings
    cmp     w19, #APP_PIA
    b.eq    glyph_pia
glyph_mines:    // bomba com espigoes, brilho e rastilho
    GLINE   10, 31, 46, 31, GUI_BLACK
    GLINE   26, 15, 26, 47, GUI_BLACK
    GLINE   14, 19, 42, 43, GUI_BLACK
    GLINE   42, 19, 14, 43, GUI_BLACK
    GCIRC   26, 31, 15, GUI_BLACK
    GBLEND  16, 20, 16, 9, 4, GUI_WHITE, 70
    GCIRC   21, 26, 3, GUI_WHITE
    GLINE   26, 17, 36, 9, COL_AMBER
    GLINE   36, 9, 42, 13, COL_AMBER
    GCIRC   43, 12, 3, COL_AMBER_L
    GLINE   43, 5, 43, 19, COL_AMBER_L
    GLINE   36, 12, 50, 12, COL_AMBER_L
    b       glyph_done
glyph_term:
    GGRAD 6, 10, 44, 36, 7, 0x001B3A44, COL_PANEL
    GRECT 6, 10, 44, 1, COL_TEAL
    GCIRC 13, 16, 3, COL_RED
    GCIRC 21, 16, 3, COL_AMBER_L
    GCIRC 29, 16, 3, COL_GREEN
    GTEXT 12, 24, str_glyph_term, COL_PANEL_TX
    GRRECT 30, 36, 10, 4, 2, COL_AMBER
    GBLEND 9, 12, 38, 10, 5, GUI_WHITE, 26
    b       glyph_done
glyph_about:
    GCIRC 28, 28, 19, GUI_WHITE
    GCIRC 28, 28, 16, 0x008E7AA3
    GBLEND 17, 13, 22, 11, 5, GUI_WHITE, 60
    GCIRC 28, 20, 3, GUI_WHITE
    GRRECT 25, 26, 6, 13, 3, GUI_WHITE
    b       glyph_done
glyph_editor:
    GGRAD 14, 6, 28, 44, 4, GUI_WHITE, COL_LIGHT
    GTRI_U 37, 11, 5, 10, COL_GREY
    GRECT 19, 16, 17, 3, 0x00C9D4D8
    GRECT 19, 23, 17, 3, 0x00C9D4D8
    GRECT 19, 30, 12, 3, 0x00C9D4D8
    GLINE 18, 46, 40, 25, COL_AMBER
    GLINE 20, 48, 42, 27, COL_AMBER_L
    GCIRC 18, 47, 2, COL_INK
    GBLEND 16, 8, 24, 9, 4, GUI_WHITE, 50
    b       glyph_done
glyph_cal:
    GGRAD 7, 11, 42, 37, 6, GUI_WHITE, COL_LIGHT
    GGRAD 7, 11, 42, 13, 6, 0x00E86A55, COL_RED
    GRECT 7, 19, 42, 5, COL_RED
    GRRECT 15, 7, 5, 9, 2, COL_GREY
    GRRECT 36, 7, 5, 9, 2, COL_GREY
    GCIRC 16, 32, 3, COL_TEAL_L
    GCIRC 28, 32, 3, COL_TEAL_L
    GCIRC 40, 32, 3, COL_TEAL_L
    GCIRC 16, 42, 3, COL_TEAL_L
    GCIRC 28, 42, 4, COL_AMBER
    GCIRC 40, 42, 3, COL_TEAL_L
    GBLEND 10, 13, 36, 8, 4, GUI_WHITE, 55
    b       glyph_done
glyph_calc:
    GGRAD 12, 6, 32, 44, 7, 0x00334A52, COL_PANEL
    GGRAD 17, 11, 22, 9, 3, 0x00D8EBC8, COL_PANEL_TX
    GTEXT 27, 12, str_glyph_eq, COL_INK
    GRRECT 17, 25, 6, 6, 2, GUI_WHITE
    GRRECT 25, 25, 6, 6, 2, GUI_WHITE
    GRRECT 33, 25, 6, 6, 2, GUI_WHITE
    GRRECT 17, 33, 6, 6, 2, GUI_WHITE
    GRRECT 25, 33, 6, 6, 2, GUI_WHITE
    GRRECT 33, 33, 6, 6, 2, GUI_WHITE
    GRRECT 17, 41, 6, 6, 2, GUI_WHITE
    GRRECT 25, 41, 6, 6, 2, GUI_WHITE
    GRRECT 33, 41, 6, 6, 2, COL_AMBER
    GBLEND 15, 8, 26, 9, 4, GUI_WHITE, 30
    b       glyph_done
glyph_clock:
    GCIRC 28, 28, 20, COL_TEAL
    GCIRC 28, 28, 17, COL_PAPER
    GBLEND 16, 11, 24, 10, 5, GUI_WHITE, 45
    GRECT 27, 13, 2, 5, COL_GREY
    GRECT 27, 38, 2, 5, COL_GREY
    GRECT 13, 27, 5, 2, COL_GREY
    GRECT 38, 27, 5, 2, COL_GREY
    GLINE 28, 28, 20, 35, COL_INK
    GLINE 28, 28, 17, 22, COL_TEAL_L
    GCIRC 28, 28, 3, COL_AMBER
    b       glyph_done
glyph_monitor:
    GGRAD 6, 9, 44, 38, 7, 0x001B3A44, COL_PANEL
    GGRAD 13, 32, 7, 11, 3, COL_TEAL_L, COL_TEAL
    GGRAD 24, 25, 7, 18, 3, COL_AMBER_L, COL_AMBER
    GGRAD 35, 17, 7, 26, 3, 0x0035A468, COL_GREEN
    GLINE 10, 20, 23, 14, COL_AMBER_L
    GLINE 23, 14, 34, 17, COL_AMBER_L
    GLINE 34, 17, 46, 11, COL_AMBER_L
    GCIRC 46, 11, 2, GUI_WHITE
    GBLEND 9, 11, 38, 9, 4, GUI_WHITE, 26
    b       glyph_done
glyph_midi:
    GGRAD 6, 13, 44, 31, 5, GUI_WHITE, COL_LIGHT
    GRECT 6, 38, 44, 6, COL_RED
    GRRECT 12, 13, 5, 19, 2, GUI_BLACK
    GRRECT 20, 13, 5, 19, 2, GUI_BLACK
    GRRECT 28, 13, 5, 19, 2, GUI_BLACK
    GRRECT 36, 13, 5, 19, 2, GUI_BLACK
    GRRECT 44, 13, 5, 19, 2, GUI_BLACK
    GRECT 16, 32, 1, 6, COL_GREY
    GRECT 24, 32, 1, 6, COL_GREY
    GRECT 32, 32, 1, 6, COL_GREY
    GRECT 40, 32, 1, 6, COL_GREY
    GBLEND 9, 15, 38, 8, 4, GUI_WHITE, 50
    b       glyph_done
glyph_images:
    GGRAD 6, 10, 44, 36, 6, 0x00BFE3F2, 0x007FB8D8
    GCIRC 39, 19, 6, COL_AMBER_L
    GBLEND 31, 12, 16, 14, 7, GUI_WHITE, 55
    GTRI_U 20, 24, 13, 22, COL_GREEN
    GTRI_U 36, 29, 11, 17, COL_TEAL
    GBLEND 9, 12, 38, 9, 4, GUI_WHITE, 45
    b       glyph_done
glyph_music:
    GLINE 29, 14, 29, 40, 0x000A2E3A
    GCIRC 22, 42, 8, 0x000A2E3A
    GGRAD 27, 11, 18, 8, 3, COL_AMBER_L, COL_AMBER
    GRECT 27, 14, 4, 27, GUI_WHITE
    GRECT 41, 17, 4, 24, GUI_WHITE
    GCIRC 20, 41, 8, GUI_WHITE
    GCIRC 34, 38, 7, GUI_WHITE
    GBLEND 14, 35, 12, 7, 3, 0x00D95E8E, 90
    GBLEND 29, 32, 10, 6, 3, 0x00D95E8E, 90
    b       glyph_done
glyph_email:
    GGRAD 6, 15, 44, 28, 5, GUI_WHITE, COL_LIGHT
    GLINE 8, 17, 28, 33, COL_RED
    GLINE 48, 17, 28, 33, COL_RED
    GRRECT 40, 8, 10, 12, 2, COL_AMBER_L
    GCIRC 45, 14, 3, GUI_WHITE
    GBLEND 9, 17, 38, 9, 4, GUI_WHITE, 50
    b       glyph_done
glyph_msgs:
    GGRAD 7, 11, 42, 28, 13, 0x0035A468, COL_GREEN
    GTRI_D 20, 37, 8, 11, COL_GREEN
    GCIRC 18, 25, 4, GUI_WHITE
    GCIRC 28, 25, 4, COL_AMBER_L
    GCIRC 38, 25, 4, GUI_WHITE
    GBLEND 12, 13, 32, 10, 5, GUI_WHITE, 55
    b       glyph_done
glyph_video:
    GGRAD 6, 12, 44, 32, 6, 0x00334A52, COL_PANEL
    GTRI_R 23, 28, 9, 15, COL_AMBER_L
    GRECT 11, 38, 34, 3, 0x00334A52
    GRECT 11, 38, 20, 3, COL_AMBER
    GCIRC 31, 39, 3, GUI_WHITE
    GBLEND 9, 14, 38, 9, 4, GUI_WHITE, 28
    b       glyph_done
glyph_audio:
    GGRAD 9, 22, 4, 12, 2, GUI_WHITE, 0x00C9D4D8
    GGRAD 15, 17, 4, 22, 2, GUI_WHITE, 0x00C9D4D8
    GGRAD 21, 12, 4, 32, 2, GUI_WHITE, 0x00C9D4D8
    GGRAD 27, 8, 4, 40, 2, COL_AMBER_L, COL_AMBER
    GGRAD 33, 13, 4, 30, 2, GUI_WHITE, 0x00C9D4D8
    GGRAD 39, 18, 4, 20, 2, GUI_WHITE, 0x00C9D4D8
    GGRAD 45, 21, 4, 14, 2, GUI_WHITE, 0x00C9D4D8
    b       glyph_done
glyph_sheet:
    GGRAD 10, 7, 36, 42, 4, GUI_WHITE, COL_LIGHT
    GGRAD 10, 7, 36, 10, 4, 0x0035A468, COL_GREEN
    GRECT 19, 17, 1, 32, COL_GREY
    GRECT 10, 25, 36, 1, COL_GREY
    GRECT 28, 17, 1, 32, COL_GREY
    GRECT 10, 33, 36, 1, COL_GREY
    GRECT 37, 17, 1, 32, COL_GREY
    GRECT 10, 41, 36, 1, COL_GREY
    GRRECT 29, 33, 8, 7, 2, COL_AMBER
    GTEXT 13, 8, str_glyph_fx, GUI_WHITE
    b       glyph_done
glyph_slides:
    GGRAD 6, 10, 44, 32, 5, GUI_WHITE, COL_LIGHT
    GGRAD 6, 10, 44, 9, 5, 0x003A74B8, COL_BLUE
    GGRAD 14, 31, 6, 8, 2, COL_TEAL_L, COL_TEAL
    GGRAD 25, 26, 6, 13, 2, COL_AMBER_L, COL_AMBER
    GGRAD 36, 21, 6, 18, 2, 0x00E86A55, COL_RED
    GLINE 28, 42, 19, 51, GUI_WHITE
    GLINE 28, 42, 37, 51, GUI_WHITE
    GBLEND 9, 12, 38, 8, 4, GUI_WHITE, 45
    b       glyph_done
glyph_3d:
    GRRECT 13, 21, 24, 24, 3, 0x001B7A8C
    GLINE 24, 11, 47, 11, COL_AMBER_L
    GLINE 47, 11, 47, 34, COL_AMBER_L
    GLINE 13, 21, 24, 11, COL_TEAL_L
    GLINE 37, 21, 47, 11, COL_TEAL_L
    GLINE 37, 45, 47, 34, COL_TEAL_L
    GCIRC 13, 21, 2, GUI_WHITE
    GCIRC 37, 45, 2, GUI_WHITE
    GCIRC 47, 11, 2, COL_AMBER_L
    GBLEND 15, 23, 20, 8, 3, GUI_WHITE, 40
    b       glyph_done
glyph_files:
    GGRAD 7, 15, 22, 10, 4, COL_AMBER, 0x00C05A1E
    GGRAD 12, 20, 32, 18, 3, GUI_WHITE, COL_LIGHT
    GGRAD 7, 24, 42, 23, 6, COL_AMBER_L, COL_AMBER
    GBLEND 10, 26, 36, 9, 4, GUI_WHITE, 55
    GRRECT 14, 38, 18, 4, 2, 0x00C05A1E
    b       glyph_done

glyph_trash:    // lixeira (cheia = papel amachucado a sair)
    bl      trash_count_cached
    mov     w24, w0
    cbz     w24, 1f
    GGRAD   19, 4, 18, 14, 3, GUI_WHITE, COL_LIGHT
    GLINE   23, 8, 33, 12, COL_GREY
    GLINE   33, 7, 24, 13, COL_GREY
1:  GGRAD   13, 14, 30, 6, 3, 0x00C9D4D8, COL_GREY
    GRRECT  23, 9, 10, 6, 3, COL_GREY
    GGRAD   16, 21, 24, 27, 4, GUI_WHITE, 0x00C9D4D8
    GRECT   21, 26, 3, 17, COL_GREY
    GRECT   27, 26, 3, 17, COL_GREY
    GRECT   33, 26, 3, 17, COL_GREY
    GBLEND  18, 23, 20, 8, 3, GUI_WHITE, 60
    b       glyph_done
glyph_settings: // engrenagem (8 dentes, cubo e furo)
    GRRECT  24, 5, 8, 11, 3, 0x00C9D4D8
    GRRECT  24, 40, 8, 11, 3, 0x00C9D4D8
    GRRECT  5, 24, 11, 8, 3, 0x00C9D4D8
    GRRECT  40, 24, 11, 8, 3, 0x00C9D4D8
    GRRECT  11, 11, 9, 9, 3, 0x00C9D4D8
    GRRECT  36, 11, 9, 9, 3, 0x00C9D4D8
    GRRECT  11, 36, 9, 9, 3, 0x00C9D4D8
    GRRECT  36, 36, 9, 9, 3, 0x00C9D4D8
    GCIRC   28, 28, 16, 0x00C9D4D8
    GCIRC   28, 28, 13, 0x009FB0B4
    GBLEND  18, 15, 20, 9, 4, GUI_WHITE, 65
    GCIRC   28, 28, 7, 0x00334A52
    GCIRC   28, 28, 4, COL_AMBER_L
    b       glyph_done
glyph_pia:      // pacote .pia: caixa branca, faixa ambar, play
    GGRAD 8, 10, 40, 38, 7, GUI_WHITE, COL_LIGHT
    GGRAD 8, 10, 40, 11, 5, COL_AMBER_L, COL_AMBER
    GTRI_R 22, 34, 8, 14, COL_TEAL
    GRRECT 14, 44, 28, 3, 2, COL_GREY
    b       glyph_done
glyph_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


// ============================================================
// draw_app_icon_ex: icone de app completo (azulejo squircle
// 22,4% + glifo) com SSAA 3-4x e cache (gui.S ssaa_draw).
//   w0=id w1=x w2=y w3=tamanho do azulejo (0=so glifo)
//   w4=caixa do glifo w5=dx do glifo w6=dy do glifo
//   w7=cor topo w8=cor fundo (0,0=cores da app)
// draw_app_icon: w0=id w1=x w2=y w3=tamanho; glifo a 80%
//   centrado, cores da app. (Dock/gaveta/alt+tab usam a
//   versao _ex para manter as geometrias atuais.)
// O texto dos glifos (terminal/calculadora/folha) e fonte
// fixa: suprimido no render hi-res e desenhado depois da
// reducao, com o AA da fonte proporcional.
// ============================================================
draw_app_icon:
    mov     w4, w3
    lsr     w5, w3, #2
    sub     w4, w4, w5
    add     w4, w4, #2              // glifo ~80%
    sub     w5, w3, w4
    lsr     w5, w5, #1
    mov     w6, w5
    mov     w7, #0
    mov     w8, #0
    b       draw_app_icon_ex

draw_app_icon_ex:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #80]
    mov     w19, w0                 // id
    mov     w20, w1                 // x
    mov     w21, w2                 // y
    mov     w22, w3                 // azulejo
    mov     w23, w4                 // glifo
    mov     w24, w5                 // dx
    mov     w25, w6                 // dy
    mov     w26, w7                 // topo
    str     w8, [sp, #64]           // fundo
    cbz     w26, 1f
    ldr     w0, [sp, #64]
    cbnz    w0, 2f
1:  ldr     x0, =app_colors_light
    ldr     w26, [x0, w19, uxtw #2]
    ldr     x0, =app_colors
    ldr     w0, [x0, w19, uxtw #2]
    str     w0, [sp, #64]
2:  // pedido para o callback (sem reentrancia)
    ldr     x0, =icon_req_tile
    str     w22, [x0]
    ldr     x0, =icon_req_glyph
    str     w23, [x0]
    ldr     x0, =icon_req_dx
    str     w24, [x0]
    ldr     x0, =icon_req_dy
    str     w25, [x0]
    ldr     x0, =icon_req_top
    str     w26, [x0]
    ldr     x0, =icon_req_bottom
    ldr     w1, [sp, #64]
    str     w1, [x0]
    // descritor SSAA na pilha
    sub     sp, sp, #64
    str     w20, [sp]
    str     w21, [sp, #4]
    cbz     w22, 1f
    str     w22, [sp, #8]
    str     w22, [sp, #12]
    b       2f
1:  str     w23, [sp, #8]
    str     w23, [sp, #12]
2:  ldr     x0, =app_icon_ssaa_cb
    str     x0, [sp, #16]
    str     w19, [sp, #24]
    // key0: azulejo|glifo|dx|dy empacotados
    add     w0, w24, #32
    lsl     w0, w0, #16
    add     w1, w25, #32
    lsl     w1, w1, #24
    orr     w0, w0, w1
    lsl     w1, w23, #8
    orr     w0, w0, w1
    orr     w0, w0, w22
    str     w0, [sp, #28]
    str     w26, [sp, #32]          // key1=topo
    ldr     w26, [sp, #64+64]       // fundo (frame acima)
    cmp     w19, #APP_TRASH
    b.ne    1f
    bl      trash_count_cached
    cbz     w0, 1f
    mov     w0, #0x80000000
    orr     w26, w26, w0
1:  str     w26, [sp, #36]          // key2=fundo+lixeira cheia
    // pad conforme tamanho (sombra)
    mov     w0, #4
    cmp     w22, #40
    b.lt    1f
    mov     w0, #6
    cmp     w22, #80
    b.lt    1f
    mov     w0, #8
1:  str     w0, [sp, #40]
    mov     x0, sp
    bl      ssaa_draw
    add     sp, sp, #64
    // texto do glifo depois da reducao
    cmp     w19, #APP_TERM
    b.eq    1f
    cmp     w19, #APP_CALC
    b.eq    2f
    cmp     w19, #APP_SHEET
    b.eq    3f
    b       9f
1:  mov     w24, #12
    mov     w25, #24
    ldr     x26, =str_glyph_term
    ldr     w0, =COL_PANEL_TX
    str     w0, [sp, #68]
    b       4f
2:  mov     w24, #27
    mov     w25, #12
    ldr     x26, =str_glyph_eq
    ldr     w0, =COL_INK
    str     w0, [sp, #68]
    b       4f
3:  mov     w24, #13
    mov     w25, #8
    ldr     x26, =str_glyph_fx
    ldr     w0, =GUI_WHITE
    str     w0, [sp, #68]
4:  mul     w0, w24, w23
    mov     w1, #56
    udiv    w0, w0, w1
    add     w0, w0, w20
    cbz     w22, 1f
    ldr     x1, =icon_req_dx
    ldr     w1, [x1]
    add     w0, w0, w1
1:  str     w0, [sp, #72]
    mul     w0, w25, w23
    mov     w1, #56
    udiv    w0, w0, w1
    add     w0, w0, w21
    cbz     w22, 1f
    ldr     x1, =icon_req_dy
    ldr     w1, [x1]
    add     w0, w0, w1
1:  mov     w1, w0
    ldr     w0, [sp, #72]
    mov     x2, x26
    ldr     w3, [sp, #68]
    mov     w4, #1
    cmp     w23, #74
    b.le    1f
    mov     w4, #2
1:  bl      draw_text_p
9:  cmp     w19, #APP_PIA
    b.ne    8f
    ldr     x0, =pia_wm_suppress_cur_icon
    ldr     w0, [x0]
    cbnz    w0, 8f
    ldr     x0, =pia_wm_cur_icon_dims
    ldr     w0, [x0]
    cbz     w0, 8f
    // icone real centrado a 76% do azulejo (dock/gaveta/alt+tab)
    mov     w0, w22
    cbnz    w0, 2f
    mov     w0, w23
2:  mov     w1, #76
    mul     w0, w0, w1
    mov     w1, #100
    udiv    w24, w0, w1             // tamanho icone
    sub     w0, w22, w24
    cbz     w22, 1f
    lsr     w0, w0, #1
    add     w0, w0, w20
    b       2f
1:  mov     w0, w20
2:  sub     w1, w22, w24
    cbz     w22, 1f
    lsr     w1, w1, #1
    add     w1, w1, w21
    b       2f
1:  mov     w1, w21
2:  mov     w2, w24
    bl      pia_wm_draw_cur_icon
8:  ldr     x30, [sp, #80]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// app_icon_ssaa_cb: w0=id w1=escala*256 w2=origem hi-res
app_icon_ssaa_cb:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // id
    lsr     w20, w1, #8             // SS
    mov     w21, w2                 // origem
    ldr     x0, =icon_req_tile
    ldr     w22, [x0]
    cbz     w22, 1f
    mov     w0, w21
    mov     w1, w21
    mul     w2, w22, w20
    mov     w3, #0                  // raio 22,4% automatico
    ldr     x4, =icon_req_top
    ldr     w4, [x4]
    ldr     x5, =icon_req_bottom
    ldr     w5, [x5]
    bl      icon_tile
1:  ldr     x0, =icon_req_glyph
    ldr     w0, [x0]
    mov     w1, #256
    mul     w0, w0, w1
    mov     w1, #56
    udiv    w0, w0, w1
    mul     w0, w0, w20             // icon_sc256 hi-res
    ldr     x1, =icon_sc256
    str     w0, [x1]
    lsr     w0, w0, #7              // espessura de linha
    cmp     w0, #2
    b.ge    1f
    mov     w0, #2
1:  ldr     x1, =line_thickness
    str     w0, [x1]
    ldr     x1, =icon_suppress_text
    mov     w0, #1
    str     w0, [x1]
    mov     w0, w19
    ldr     x1, =icon_req_dx
    ldr     w1, [x1]
    mul     w1, w1, w20
    add     w1, w1, w21
    ldr     x2, =icon_req_dy
    ldr     w2, [x2]
    mul     w2, w2, w20
    add     w2, w2, w21
    bl      draw_app_icon_glyph
    ldr     x0, =icon_sc256
    mov     w1, #256
    str     w1, [x0]
    ldr     x0, =line_thickness
    str     wzr, [x0]
    ldr     x0, =icon_suppress_text
    str     wzr, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


// draw_dock: capsula centrada (encolhe com poucos icones),
// gaveta+fixadas+abertas temporarias com magnificacao, ponto
// de aberta (ambar; minimizada = ponto pequeno cinzento),
// separador, relogio, separador e a Lixeira sozinha na
// ponta direita.
draw_dock:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      dock_rebuild
    ldr     x0, =dock_x
    ldr     w19, [x0]               // x da capsula (temporario)
    ldr     x0, =dock_w
    ldr     w20, [x0]               // largura da capsula
    add     w0, w19, #2
    mov     w1, #(DOCK_Y + 6)
    mov     w2, w20
    mov     w3, #DOCK_H
    mov     w4, #24
    ldr     w5, =GUI_WIN_SHADOW
    mov     w6, #90
    bl      blend_rounded_rect
    mov     w0, w19
    mov     w1, #DOCK_Y
    mov     w2, w20
    mov     w3, #DOCK_H
    mov     w4, #24
    ldr     w5, =0x002E8A9E
    ldr     w6, =0x000E4A5A
    bl      gradient_rounded_rect
    add     w0, w19, #1
    mov     w1, #(DOCK_Y + 1)
    sub     w2, w20, #2
    mov     w3, #(DOCK_H - 2)
    mov     w4, #23
    ldr     w5, =0x00113644
    ldr     w6, =0x00072631
    bl      gradient_rounded_rect
    // brilho superior em rampa
    add     w0, w19, #16
    mov     w1, #(DOCK_Y + 3)
    sub     w2, w20, #32
    mov     w3, #8
    mov     w4, #4
    ldr     w5, =0x00FFFFFF
    mov     w6, #34
    bl      blend_rounded_rect
    add     w0, w19, #16
    mov     w1, #(DOCK_Y + 11)
    sub     w2, w20, #32
    mov     w3, #8
    mov     w4, #4
    ldr     w5, =0x00FFFFFF
    mov     w6, #16
    bl      blend_rounded_rect
    ldr     x0, =dock_sep_x
    ldr     w0, [x0]
    mov     w1, #(DOCK_Y + 18)
    mov     w2, #2
    mov     w3, #44
    ldr     w4, =GUI_TEAL_L
    bl      fill_rect
    ldr     x0, =dock_sep2_x
    ldr     w0, [x0]
    mov     w1, #(DOCK_Y + 18)
    mov     w2, #2
    mov     w3, #44
    ldr     w4, =GUI_TEAL_L
    bl      fill_rect
    ldr     x0, =dock_hover
    ldr     w21, [x0]
    ldr     x0, =cfg_dock_mag
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w21, #-1
1:  ldr     x0, =dock_n
    ldr     w24, [x0]
    ldr     x0, =dock_spacing
    ldr     w23, [x0]
    sub     w23, w23, #8            // tamanho base
    cmp     w23, #54
    b.le    1f
    mov     w23, #54
1:  mov     w19, #0
1:  cmp     w19, w24
    b.ge    2f
    cmp     w19, w21
    b.eq    3f
    mov     w20, w23
    cmp     w21, #0
    b.lt    4f
    sub     w0, w19, w21
    cmp     w0, #0
    b.ge    5f
    neg     w0, w0
5:  cmp     w0, #1
    b.ne    4f
    sub     w0, w24, #1             // ultimo item = Lixeira:
    cmp     w19, w0                 // sem vizinho atraves do
    b.eq    4f                      // relogio (nem dela nem
    cmp     w21, w0                 // para ela)
    b.eq    4f
    add     w20, w23, #6
4:  mov     w0, w19
    mov     w1, w20
    bl      draw_dock_tile
3:  add     w19, w19, #1
    b       1b
2:  cmp     w21, #0
    b.lt    6f
    cmp     w21, w24
    b.ge    6f
    add     w1, w23, #14
    cmp     w1, #68
    b.le    1f
    mov     w1, #68
1:  mov     w0, w21
    bl      draw_dock_tile
6:  // pontos de app aberta/minimizada
    mov     w19, #1
1:  cmp     w19, w24
    b.ge    2f
    mov     w0, w19
    bl      dock_item_id
    mov     w22, w0
    bl      app_is_open
    cbz     w0, 3f
    mov     w0, w19
    bl      dock_center_x
    mov     w1, #(DOCK_Y + DOCK_H - 8)
    mov     w0, w0
    str     w0, [sp, #-16]!
    mov     w0, w22
    bl      app_is_min
    mov     w22, w0
    ldr     w0, [sp], #16
    cbz     w22, 4f
    mov     w2, #2
    ldr     w3, =COL_GREY
    b       5f
4:  mov     w2, #3
    ldr     w3, =GUI_ACCENT_L
5:  bl      fill_circle
3:  add     w19, w19, #1
    b       1b
2:  bl      gui_draw_clock
    cmp     w21, #0
    b.lt    dock_done
    cmp     w21, w24
    b.ge    dock_done
    cbz     w21, 1f
    mov     w0, w21
    bl      dock_item_id
    cmp     w0, #APP_PIA
    b.ne    3f
    bl      pia_wm_title_ptr
    mov     x22, x0
    b       2f
3:  ldr     x22, =app_short
    ldr     x22, [x22, w0, uxtw #3]
    b       2f
1:  ldr     x22, =str_launchpad
2:  ldr     x0, =cfg_dock_labels
    ldr     w0, [x0]
    cbz     w0, dock_done
    mov     x0, x22
    bl      text_width
    mov     w23, w0
    add     w23, w23, #24
    mov     w0, w21
    bl      dock_center_x
    lsr     w1, w23, #1
    sub     w24, w0, w1
    add     w0, w24, #1
    mov     w1, #(DOCK_Y - 35)
    mov     w2, w23
    mov     w3, #24
    mov     w4, #12
    ldr     w5, =GUI_WIN_SHADOW
    mov     w6, #110
    bl      blend_rounded_rect
    mov     w0, w24
    mov     w1, #(DOCK_Y - 38)
    mov     w2, w23
    mov     w3, #24
    mov     w4, #12
    ldr     w5, =0x002E8A9E
    ldr     w6, =0x000A2E3A
    bl      gradient_rounded_rect
    add     w0, w24, #1
    mov     w1, #(DOCK_Y - 37)
    sub     w2, w23, #2
    mov     w3, #22
    mov     w4, #11
    ldr     w5, =0x00113644
    ldr     w6, =0x000A2E3A
    bl      gradient_rounded_rect
    add     w0, w24, #12
    mov     w1, #(DOCK_Y - 35)
    mov     x2, x22
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
dock_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// draw_launchpad: gaveta em ecra inteiro, grelha 4x2 por
// pagina (18 apps = 3 paginas), pontos indicadores e setas
// clicaveis; ,/. ou setas mudam de pagina (gui_key).
draw_launchpad:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w0, #0
    mov     w1, #0
    mov     w2, #FB_WIDTH
    mov     w3, #FB_HEIGHT
    ldr     w4, =0x000A3542
    ldr     w5, =0x00041C26
    bl      gradient_rect
    mov     w0, #900
    mov     w1, #110
    mov     w2, #190
    ldr     w3, =0x000E3D4C
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #184
    ldr     w3, =0x0008303E
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #150
    ldr     w3, =0x000E3D4C
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #144
    ldr     w3, =0x0008303E
    bl      fill_circle
    mov     w0, #480
    mov     w1, #54
    ldr     x2, =str_launchpad_title
    ldr     w3, =GUI_WHITE
    mov     w4, #2
    bl      draw_text_s
    mov     w0, #292
    mov     w1, #96
    ldr     x2, =str_launchpad_hint
    ldr     w3, =GUI_MUTED
    bl      draw_text_t
    bl      pia_wm_pages
    str     w0, [sp, #76]           // paginas (sistema+instaladas)
    ldr     x0, =launchpad_page
    ldr     w25, [x0]
    ldr     w0, [sp, #76]
    sub     w0, w0, #1
    cmp     w25, w0
    b.le    1f
    mov     w25, w0                 // total encolheu: clamp
    ldr     x0, =launchpad_page
    str     w25, [x0]
1:  cmp     w25, #0
    b.ge    lp_page_ok
    mov     w25, #0
    ldr     x0, =launchpad_page
    str     w25, [x0]
lp_page_ok:
    mov     w19, #0                 // indice na pagina 0..7
lp_entry_loop:
    cmp     w19, #8
    b.ge    9f
    lsl     w26, w25, #3
    add     w26, w26, w19           // entrada (>=21: instalada)
    bl      pia_wm_total
    cmp     w26, w0
    b.ge    9f
    and     w21, w19, #3            // coluna
    lsr     w20, w19, #2            // linha
    mov     w0, #200
    mul     w22, w21, w0
    add     w22, w22, #212          // cx
    mov     w0, #220
    mul     w23, w20, w0
    add     w23, w23, #250          // cy
    // icone SSAA: azulejo 104 squircle raio 23 (22,4%),
    // glifo 84 centrado. Instalada: tile generico .pia +
    // icone proprio (pia_read_icon, cache do refresh) se houver
    cmp     w26, #APP_COUNT
    b.lt    1f
    ldr     x0, =pia_wm_suppress_cur_icon
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #APP_PIA
    b       2f
1:  mov     w0, w26
2:  sub     w1, w22, #52
    sub     w2, w23, #62
    mov     w3, #104
    mov     w4, #84
    mov     w5, #10
    mov     w6, #10
    mov     w7, #0
    mov     w8, #0
    bl      draw_app_icon_ex
    ldr     x0, =pia_wm_suppress_cur_icon
    str     wzr, [x0]
    cmp     w26, #APP_COUNT
    b.lt    1f
    sub     w0, w26, #APP_COUNT
    sub     w1, w22, #39
    sub     w2, w23, #50
    mov     w3, #79
    bl      pia_wm_draw_list_icon
    sub     w0, w26, #APP_COUNT
    bl      pia_wm_label
    mov     x24, x0
    mov     x0, x24
    bl      text_width
    b       lp_label_ok
1:  ldr     x24, =app_titles
    ldr     x24, [x24, w26, uxtw #3]
    mov     x0, x24
    bl      text_width
    cmp     w0, #184
    b.le    lp_label_ok
    ldr     x24, =app_short
    ldr     x24, [x24, w26, uxtw #3]
    mov     x0, x24
    bl      text_width
lp_label_ok:
    lsr     w0, w0, #1
    sub     w0, w22, w0
    add     w1, w23, #55
    mov     x2, x24
    ldr     w3, =GUI_WIN_SHADOW
    bl      draw_text_t
    mov     x0, x24
    bl      text_width
    lsr     w0, w0, #1
    sub     w0, w22, w0
    add     w1, w23, #54
    mov     x2, x24
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    cmp     w26, #APP_COUNT
    b.lt    1f
    sub     w0, w26, #APP_COUNT
    bl      pia_wm_is_running_idx
    b       2f
1:  mov     w0, w26
    bl      app_is_open
2:  cbz     w0, 4f
    mov     w0, w22
    add     w1, w23, #80
    mov     w2, #3
    ldr     w3, =GUI_ACCENT_L
    bl      fill_circle
4:  cmp     w26, #APP_TRASH
    b.eq    7f                      // lixeira: sem distintivo,
                                    // posicao fixa no dock
    // distintivo de fixar: ambar cheio = fixada no dock,
    // contorno com + = nao fixada (clique nele alterna)
    cmp     w26, #APP_COUNT
    b.lt    1f
    mov     w0, #APP_PIA            // fixar = slot generico .pia
    b       2f
1:  mov     w0, w26
2:  bl      dock_is_pinned
    mov     w24, w0
    add     w0, w22, #26
    sub     w1, w23, #64
    mov     w2, #28
    mov     w3, #28
    bl      btn_register
    add     w0, w22, #40
    sub     w1, w23, #49
    mov     w2, #12
    ldr     w3, =GUI_WIN_SHADOW
    bl      fill_circle
    add     w0, w22, #40
    sub     w1, w23, #50
    mov     w2, #12
    ldr     w3, =GUI_TEAL_L
    bl      fill_circle
    add     w0, w22, #40
    sub     w1, w23, #51
    mov     w2, #11
    cbz     w24, 5f
    ldr     w3, =COL_AMBER
    b       6f
5:  ldr     w3, =0x00113644
6:  bl      fill_circle
    add     w0, w22, #40
    sub     w1, w23, #50
    ldr     w2, =GUI_WHITE
    cbz     w24, 5f
    mov     w3, #13                  // certo = fixada
    b       6f
5:  mov     w3, #11                  // mais = fixar
6:  bl      btn_draw_icon
7:  add     w19, w19, #1
    b       lp_entry_loop
9:  // setas de pagina: botoes fantasma circulares (hit-test
    // existente x<96 / x>928, y 320..400)
    cbz     w25, 1f
    mov     w0, #28
    mov     w1, #336
    mov     w2, #48
    mov     w3, #48
    mov     x4, #0
    mov     w5, #BTN_GHOST_DARK
    mov     w6, #BTN_AUTO
    mov     w7, #17
    bl      draw_button2
1:  ldr     w0, [sp, #76]
    sub     w0, w0, #1
    cmp     w25, w0
    b.ge    1f
    mov     w0, #948
    mov     w1, #336
    mov     w2, #48
    mov     w3, #48
    mov     x4, #0
    mov     w5, #BTN_GHOST_DARK
    mov     w6, #BTN_AUTO
    mov     w7, #18
    bl      draw_button2
1:  // pontos indicadores: pilula ambar na pagina atual
    mov     w19, #0
1:  ldr     w0, [sp, #76]
    cmp     w19, w0
    b.ge    2f
    mov     w0, #24
    mul     w0, w19, w0
    ldr     w1, [sp, #76]
    sub     w1, w1, #1
    mov     w2, #12
    mul     w1, w1, w2
    mov     w2, #512
    sub     w2, w2, w1
    add     w0, w0, w2              // centrados conforme paginas
    str     w0, [sp, #72]
    sub     w0, w0, #12
    mov     w1, #678
    mov     w2, #24
    mov     w3, #24
    bl      btn_register
    cmp     w19, w25
    b.eq    3f
    ldr     w0, [sp, #72]
    mov     w1, #690
    mov     w2, #4
    ldr     w3, =COL_MUTED
    bl      fill_circle
    b       4f
3:  ldr     w0, [sp, #72]
    sub     w0, w0, #9
    mov     w1, #686
    mov     w2, #18
    mov     w3, #8
    mov     w4, #4
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_rounded_rect
4:  add     w19, w19, #1
    b       1b
2:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// app_draw_window: w0=id (moldura + conteudo)
app_draw_window:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    bl      clip_set_full
    mov     w0, w19
    bl      app_geom
    mov     w20, w0
    mov     w21, w1
    mov     w22, w2
    mov     w23, w3
    // variaveis expostas p/ media.S/mail.S/monitor/3D
    ldr     x0, =win_cur_id
    str     w19, [x0]
    ldr     x0, =win_cur_x
    str     w20, [x0]
    ldr     x0, =win_cur_y
    str     w21, [x0]
    ldr     x0, =win_cur_w
    str     w22, [x0]
    ldr     x0, =win_cur_h
    str     w23, [x0]
    add     w0, w20, #8
    ldr     x1, =win_content_x
    str     w0, [x1]
    add     w0, w21, #36
    ldr     x1, =win_content_y
    str     w0, [x1]
    sub     w0, w22, #16
    ldr     x1, =win_content_w
    str     w0, [x1]
    sub     w0, w23, #44
    ldr     x1, =win_content_h
    str     w0, [x1]
    ldr     x0, =gui_focus
    ldr     w0, [x0]
    cmp     w0, w19
    cset    w24, eq
    ldr     x0, =win_focused
    str     w24, [x0]
    ldr     x0, =win_max
    ldrb    w0, [x0, x19]
    ldr     x1, =win_draw_max
    str     w0, [x1]
    ldr     x4, =app_titles
    ldr     x4, [x4, w19, uxtw #3]
    ldr     x0, =win_title_dx
    str     wzr, [x0]
    cmp     w19, #APP_PIA
    b.ne    3f
    bl      pia_wm_title_ptr
    mov     x4, x0
    ldr     x0, =pia_wm_cur_icon_dims
    ldr     w0, [x0]
    cbz     w0, 3f
    ldr     x0, =win_title_dx       // titulo depois do icone
    mov     w1, #28
    str     w1, [x0]
3:  cbz     w24, 1f
    ldr     x5, =app_colors
    ldr     w5, [x5, w19, uxtw #2]
    ldr     x6, =app_colors_light
    ldr     w6, [x6, w19, uxtw #2]
    b       2f
1:  ldr     w5, =GUI_WIN_TITLE2
    ldr     w6, =GUI_WIN_TITLE2L
2:  mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, w23
    bl      draw_window
    cmp     w19, #APP_PIA
    b.ne    1f
    add     w0, w20, #10            // icone na barra de titulo
    add     w1, w21, #7
    mov     w2, #20
    bl      pia_wm_draw_cur_icon
1:  mov     w0, w19
    bl      app_draw_content
    bl      clip_set_full
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// app_redraw: w0=id; redesenha so a janela (cursor tratado)
app_redraw:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      cursor_restore
    mov     w0, w19
    bl      app_draw_window
    bl      cursor_draw
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

gui_redraw_all:
    stp     x29, x30, [sp, #-16]!
    bl      gui_draw_desktop
    bl      cursor_draw
    ldp     x29, x30, [sp], #16
    ret

// ---------- clique / rato ----------
// gui_click: clique imediato (serie espaco/Enter).
// gui_mouse_down/up: rato USB (arrastar janelas).
// gui_click_right: botao direito (bandeira Minesweeper).
gui_click:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =cfg_click_snd
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sound_click
1:
    ldp     x29, x30, [sp], #16
    ldr     x0, =mouse_is_down
    str     wzr, [x0]
    mov     w0, #0
    b       gui_click_common
gui_mouse_down:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =cfg_click_snd
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sound_click
1:
    ldp     x29, x30, [sp], #16
    ldr     x0, =mouse_is_down
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       gui_click_common
gui_mouse_up:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =mouse_is_down
    ldr     w1, [x0]
    str     wzr, [x0]
    ldr     x0, =drag_active
    ldr     w2, [x0]
    str     wzr, [x0]
    cbnz    w2, 2f                  // fim de arrasto: sem clique
    cbz     w1, 1f
    bl      pia_wm_mouse_release    // clique largado no .pia
2:  bl      pia_wm_flush_resize     // resize do arrasto/maximizar
    cbz     w1, 1f
    bl      gui_redraw_all          // pressionado -> normal
1:  ldp     x29, x30, [sp], #16
    ret
gui_click_right:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =cfg_click_snd
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sound_click
1:
    ldp     x29, x30, [sp], #16
    mov     w0, #1
    b       gui_click_common

gui_click_common:                   // w0=1 se botao direito
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w23, w0                 // direito?
    ldr     x0, =mouse_x
    ldr     w19, [x0]               // px
    ldr     x0, =mouse_y
    ldr     w20, [x0]               // py
    // alt+tab aberto: clique escolhe pelo icone
    ldr     x0, =alttab_active
    ldr     w0, [x0]
    cbz     w0, click_no_alttab
    bl      alttab_click            // w0=1 se consumiu
    cbnz    w0, click_done2
    ldr     x0, =alttab_active
    str     wzr, [x0]
    b       click_redraw_all
click_no_alttab:
    ldr     x0, =launchpad_open
    ldr     w0, [x0]
    cbz     w0, click_dock
    // pontos de pagina / setas
    cmp     w20, #668
    b.lt    1f
    cmp     w20, #712
    b.ge    1f
    bl      pia_wm_pages
    mov     w25, w0                 // paginas
    sub     w0, w0, #1
    mov     w1, #12
    mul     w0, w0, w1
    mov     w1, #512
    sub     w26, w1, w0             // centro do primeiro ponto
    sub     w0, w26, #12
    cmp     w19, w0
    b.lt    1f
    mov     w0, #24
    mul     w0, w25, w0
    add     w0, w0, w26
    sub     w0, w0, #12
    cmp     w19, w0
    b.ge    1f
    sub     w0, w19, w26
    add     w0, w0, #12
    mov     w1, #24
    udiv    w0, w0, w1
    cmp     w0, w25
    b.ge    click_redraw_all
    ldr     x1, =launchpad_page
    str     w0, [x1]
    b       click_redraw_all
1:  cmp     w19, #96
    b.ge    1f
    cmp     w20, #320
    b.lt    click_launchpad_icons
    cmp     w20, #400
    b.ge    click_launchpad_icons
    ldr     x0, =launchpad_page
    ldr     w1, [x0]
    cbz     w1, click_redraw_all
    sub     w1, w1, #1
    str     w1, [x0]
    b       click_redraw_all
1:  cmp     w19, #928
    b.lt    click_launchpad_icons
    cmp     w20, #320
    b.lt    click_launchpad_icons
    cmp     w20, #400
    b.ge    click_launchpad_icons
    bl      pia_wm_pages
    sub     w0, w0, #1
    ldr     x1, =launchpad_page
    ldr     w1, [x1]
    cmp     w1, w0
    b.ge    click_redraw_all
    add     w1, w1, #1
    ldr     x0, =launchpad_page
    str     w1, [x0]
    b       click_redraw_all
click_launchpad_icons:
    bl      launchpad_icon_at
    cmp     w0, #0
    b.lt    8f
    mov     w22, w0
    cmp     w22, #APP_TRASH
    b.eq    8f                      // lixeira: clique abre
    cbnz    w23, 7f                 // botao direito: fixa/desafixa
    // clique no distintivo (canto sup. direito do icone)?
    and     w1, w22, #3
    // coluna/linha dentro da pagina: id - pagina*8
    ldr     x0, =launchpad_page
    ldr     w0, [x0]
    lsl     w0, w0, #3
    sub     w21, w22, w0            // indice na pagina
    and     w1, w21, #3
    mov     w0, #200
    mul     w1, w1, w0
    add     w1, w1, #212            // cx
    sub     w0, w19, w1
    cmp     w0, #26
    b.lt    8f
    lsr     w1, w21, #2
    mov     w0, #220
    mul     w1, w1, w0
    add     w1, w1, #250            // cy
    sub     w0, w20, w1
    cmp     w0, #-36
    b.gt    8f
7:  cmp     w22, #APP_COUNT
    b.lt    1f
    mov     w0, #APP_PIA            // instalada: slot generico
    b       2f
1:  mov     w0, w22
2:  bl      dock_toggle_pin
    b       click_redraw_all
8:  bl      launchpad_icon_at       // entrada sob o cursor
    mov     w22, w0
    ldr     x0, =launchpad_open
    str     wzr, [x0]
    cmp     w22, #0
    b.lt    click_redraw_all
    cmp     w22, #APP_COUNT
    b.lt    1f
    sub     w0, w22, #APP_COUNT     // instalada .pia: janela
    bl      pia_wm_open_index
    b       click_redraw_all
1:  mov     w0, w22
    bl      app_raise
    mov     w0, w22
    bl      app_on_open
    b       click_redraw_all
click_dock:
    cmp     w20, #DOCK_Y
    b.lt    click_windows
    bl      dock_hover_at
    cmp     w0, #0
    b.lt    click_done2
    cbz     w0, 1f
    bl      dock_item_id
    mov     w21, w0                 // id
    cbz     w23, 3f
    mov     w0, w21                 // direito: fixa/desafixa
    bl      dock_toggle_pin         // (nao fecha a app)
    b       click_redraw_all
3:  cmp     w21, #APP_PIA
    b.ne    4f
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbnz    w0, 4f
    bl      launchpad_open_animate  // generico sem app: gaveta
    b       click_done2
4:  // minimizada -> restaura; focada -> minimiza; senao levanta
    mov     w0, w21
    bl      app_is_min
    cbnz    w0, 2f
    mov     w0, w21
    bl      app_is_open
    cbz     w0, 2f
    ldr     x0, =gui_focus
    ldr     w0, [x0]
    cmp     w0, w21
    b.ne    2f
    mov     w0, w21
    bl      app_minimize
    b       click_redraw_all
2:  mov     w0, w21
    bl      app_raise
    mov     w0, w21
    bl      app_on_open
    b       click_redraw_all
1:  bl      launchpad_open_animate
    b       click_done2
click_windows:
    mov     w21, #WIN_COUNT
click_win_loop:
    cbz     w21, click_desktop
    sub     w21, w21, #1
    ldr     x0, =app_order
    ldrb    w22, [x0, x21]          // id
    mov     w0, w22
    bl      app_is_open
    cbz     w0, click_win_loop
    mov     w0, w22
    bl      app_is_min
    cbnz    w0, click_win_loop
    mov     w0, w22
    bl      app_geom                 // x y w h
    mov     w24, w0
    mov     w25, w1
    mov     w26, w2
    str     w3, [sp, #72]           // h
    sub     w0, w19, w24            // lx
    cmp     w0, #0
    b.lt    click_win_loop
    cmp     w0, w26
    b.ge    click_win_loop
    sub     w1, w20, w25            // ly
    cmp     w1, #0
    b.lt    click_win_loop
    ldr     w2, [sp, #72]
    cmp     w1, w2
    b.ge    click_win_loop
    // dentro da janela w22; lx em w0, ly em w1 (recalcular)
    sub     w24, w19, w24           // lx (w24 era x)
    sub     w25, w20, w25           // ly
    // botoes da barra de titulo (ly<28): fechar/max/min
    cmp     w25, #28
    b.ge    click_not_title_btn
    sub     w0, w26, #28
    cmp     w24, w0
    b.lt    1f
    cmp     w22, #APP_PIA
    b.ne    2f
    mov     w0, #0                  // fechar: callback pode vetar
    bl      pia_wm_close
    b       click_redraw_all
2:  mov     w0, w22
    bl      app_close
    b       click_redraw_all
1:  sub     w0, w26, #56
    cmp     w24, w0
    b.lt    1f
    mov     w0, w22
    bl      app_raise
    mov     w0, w22
    bl      app_toggle_max
    b       click_redraw_all
1:  sub     w0, w26, #84
    cmp     w24, w0
    b.lt    click_title_drag
    mov     w0, w22
    bl      app_minimize
    b       click_redraw_all
click_title_drag:
    mov     w0, w22
    bl      app_raise
    // arrastar se rato premido e nao maximizada
    ldr     x0, =mouse_is_down
    ldr     w0, [x0]
    cbz     w0, click_redraw_all
    ldr     x0, =win_max
    ldrb    w0, [x0, x22]
    cbnz    w0, click_redraw_all
    mov     w0, w22
    mov     w1, #1                  // modo arrastar
    mov     w2, w24                 // dx do cursor a origem
    mov     w3, w25
    bl      drag_start
    b       click_done2
click_not_title_btn:
    // bordas de redimensionar: direita/inferior 10px, canto 18
    ldr     w0, [sp, #72]           // h
    sub     w1, w0, #10
    cmp     w25, w1
    b.ge    click_resize_y
    sub     w1, w26, #10
    cmp     w24, w1
    b.ge    click_resize_x
    b       click_content
click_resize_y:
    sub     w1, w26, #18
    cmp     w24, w1
    b.ge    click_resize_xy
    mov     w24, #2                 // so altura (reusa w24=modo)
    b       click_resize_start
click_resize_x:
    mov     w24, #3                 // so largura
    b       click_resize_start
click_resize_xy:
    mov     w24, #4                 // largura+altura
click_resize_start:
    mov     w0, w22
    bl      app_raise
    ldr     x0, =mouse_is_down
    ldr     w0, [x0]
    cbz     w0, click_redraw_all
    ldr     x0, =win_max
    ldrb    w0, [x0, x22]
    cbnz    w0, click_redraw_all
    mov     w0, w22
    mov     w1, w24
    mov     w2, w19                 // px inicial
    mov     w3, w20                 // py inicial
    bl      drag_start
    b       click_done2
click_content:
    mov     w0, w22
    bl      app_raise
    mov     w0, w22
    mov     w1, w24                 // lx
    mov     w2, w25                 // ly
    mov     w3, w23                 // direito?
    bl      app_content_click
    b       click_redraw_all
click_desktop:
    ldr     x0, =gui_focus
    mov     w1, #-1
    str     w1, [x0]
click_redraw_all:
    bl      gui_redraw_all
click_done2:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// app_on_open: w0=id; inicializacoes preguiçosas
app_on_open:
    stp     x29, x30, [sp, #-16]!
    cmp     w0, #APP_FILES
    b.ne    2f
    bl      files_refresh
    b       1f
2:  cmp     w0, #APP_TRASH
    b.ne    3f
    bl      trash_refresh
    b       1f
3:  cmp     w0, #APP_SETTINGS
    b.ne    3f
    bl      settings_on_open
    b       1f
3:  cmp     w0, #APP_MINES
    b.ne    1f
    ldr     x1, =mines_started
    ldr     w1, [x1]
    cbnz    w1, 1f
    bl      mines_new_game
1:  ldp     x29, x30, [sp], #16
    ret

// ---------- teclas ----------
// gui_key: w0=tecla (ASCII ou 256..259). Devolve w0=1 se sair.
// Ordem: Ctrl-Q; alt+tab; modos mover/redimensionar; gaveta;
// Editor (captura); media/mail com foco; gestor (m/r/z/x/l);
// apps com foco (calc/cal/relogio/minas/monitor/3D); desktop.
gui_key:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #17                // Ctrl-Q sai sempre
    b.eq    key_exit
    ldr     x0, =alttab_active
    ldr     w0, [x0]
    cbz     w0, key_no_alttab
    // alt+tab serie: Tab/espaco avanca, Enter confirma, Esc cancela
    cmp     w19, #9
    b.eq    key_alttab_next
    cmp     w19, #' '
    b.eq    key_alttab_next
    cmp     w19, #KEY_RIGHT
    b.eq    key_alttab_next
    cmp     w19, #KEY_LEFT
    b.eq    key_alttab_prev
    cmp     w19, #13
    b.eq    key_alttab_confirm
    cmp     w19, #10
    b.eq    key_alttab_confirm
    cmp     w19, #27
    b.eq    key_alttab_cancel
    b       key_done
key_alttab_next:
    mov     w0, #1
    bl      alttab_step
    bl      gui_redraw_all
    b       key_done
key_alttab_prev:
    mov     w0, #-1
    bl      alttab_step
    bl      gui_redraw_all
    b       key_done
key_alttab_confirm:
    bl      alttab_confirm
    bl      gui_redraw_all
    b       key_done
key_alttab_cancel:
    ldr     x0, =alttab_active
    str     wzr, [x0]
    bl      gui_redraw_all
    b       key_done
key_no_alttab:
    cmp     w19, #20                // Ctrl-T: alt+tab serie
    b.eq    key_alttab_open
    cmp     w19, #'`'
    b.eq    key_alttab_open
    // modos mover (1) / redimensionar (2)
    ldr     x0, =wm_mode
    ldr     w0, [x0]
    cbz     w0, key_no_mode
    cmp     w19, #13
    b.eq    key_mode_end
    cmp     w19, #10
    b.eq    key_mode_end
    cmp     w19, #27
    b.eq    key_mode_end
    cmp     w19, #'m'
    b.eq    key_mode_end
    cmp     w19, #'r'
    b.eq    key_mode_end
    mov     w0, w19
    bl      wm_mode_key             // setas/wasd
    bl      gui_redraw_all
    b       key_done
key_mode_end:
    ldr     x0, =wm_mode
    str     wzr, [x0]
    bl      pia_wm_flush_resize
    bl      gui_redraw_all
    b       key_done
key_alttab_open:
    mov     w0, #0                  // modo serie
    bl      alttab_open
    bl      gui_redraw_all
    b       key_done
key_no_mode:
    // combos do gestor validos tambem em apps de texto:
    // Ctrl-G mover, Ctrl-B redimensionar, Ctrl-N minimizar,
    // Ctrl-P maximizar/restaurar (m/r/z/x sao isentos em
    // Editor/Email/Mensagens/Folha/Slides - ver abaixo)
    cmp     w19, #7
    b.eq    key_ctrl_move
    cmp     w19, #2
    b.eq    key_ctrl_resize
    cmp     w19, #14
    b.eq    key_ctrl_min
    cmp     w19, #16
    b.eq    key_ctrl_max
    ldr     x0, =launchpad_open
    ldr     w0, [x0]
    cbz     w0, key_no_launchpad
    cmp     w19, #27
    b.eq    key_launchpad_close
    cmp     w19, #'q'
    b.eq    key_launchpad_close
    cmp     w19, #'Q'
    b.eq    key_launchpad_close
    cmp     w19, #'l'
    b.eq    key_launchpad_close
    cmp     w19, #'L'
    b.eq    key_launchpad_close
    cmp     w19, #','
    b.eq    key_page_prev
    cmp     w19, #KEY_LEFT
    b.eq    key_page_prev
    cmp     w19, #'.'
    b.eq    key_page_next
    cmp     w19, #KEY_RIGHT
    b.eq    key_page_next
    cmp     w19, #9
    b.eq    key_page_next
    cmp     w19, #'f'
    b.eq    key_launchpad_pin
    cmp     w19, #'F'
    b.eq    key_launchpad_pin
    b       key_desktop
key_launchpad_pin:
    bl      launchpad_icon_at
    cmp     w0, #0
    b.lt    key_done
    cmp     w0, #APP_COUNT
    b.lt    1f
    mov     w0, #APP_PIA            // instalada: slot generico
1:  bl      dock_toggle_pin
    bl      gui_redraw_all
    b       key_done
key_page_prev:
    ldr     x0, =launchpad_page
    ldr     w1, [x0]
    cbz     w1, key_done
    sub     w1, w1, #1
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_page_next:
    bl      pia_wm_pages
    sub     w0, w0, #1
    ldr     x1, =launchpad_page
    ldr     w1, [x1]
    cmp     w1, w0
    b.ge    key_done
    add     w1, w1, #1
    ldr     x0, =launchpad_page
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_launchpad_close:
    ldr     x0, =launchpad_open
    str     wzr, [x0]
    bl      gui_redraw_all
    b       key_done
key_no_launchpad:
    ldr     x0, =gui_focus
    ldr     w20, [x0]               // foco
    cmp     w19, #'f'
    b.eq    key_maybe_dock_pin
    cmp     w19, #'F'
    b.ne    key_not_dock_pin
key_maybe_dock_pin:
    cmp     w20, #APP_EDITOR
    b.eq    key_not_dock_pin
    cmp     w20, #APP_EMAIL
    b.eq    key_not_dock_pin
    cmp     w20, #APP_MSGS
    b.eq    key_not_dock_pin
    cmp     w20, #APP_SHEET
    b.eq    key_not_dock_pin
    cmp     w20, #APP_SLIDES
    b.eq    key_not_dock_pin
    cmp     w20, #APP_MINES
    b.eq    key_not_dock_pin
    cmp     w20, #APP_PIA
    b.eq    key_not_dock_pin
    bl      dock_hover_at
    cmp     w0, #0
    b.le    key_not_dock_pin
    bl      dock_item_id
    bl      dock_toggle_pin
    bl      gui_redraw_all
    b       key_done
key_not_dock_pin:
    cmp     w20, #APP_EDITOR
    b.ne    key_not_editor
    cmp     w19, #27
    b.eq    key_unfocus
    mov     w0, w19
    bl      editor_key
    b       key_done
key_not_editor:
    cmp     w20, #APP_FILES
    b.eq    key_files
    cmp     w20, #APP_TRASH
    b.eq    key_trash
    cmp     w20, #APP_SETTINGS
    b.eq    key_settings
    cmp     w20, #APP_PIA
    b.eq    key_pia
    cmp     w19, #27
    b.eq    key_unfocus
    // gestor de janelas (precisa de foco valido); apps de
    // texto isentas de m/r/z/x (letras sao texto): Email,
    // Mensagens, Folha, Slides (Editor captura acima).
    // Nelas usa Ctrl-G/B/N/P ou o rato.
    cmp     w20, #APP_EMAIL
    b.eq    key_not_wm
    cmp     w20, #APP_MSGS
    b.eq    key_not_wm
    cmp     w20, #APP_SHEET
    b.eq    key_not_wm
    cmp     w20, #APP_SLIDES
    b.eq    key_not_wm
    cmp     w20, #0
    b.lt    key_not_wm
    cmp     w19, #'m'
    b.eq    key_mode_move
    cmp     w19, #'r'
    b.eq    key_mode_resize
    cmp     w19, #'z'
    b.eq    key_minimize
    cmp     w19, #'x'
    b.eq    key_maximize
key_not_wm:
    // media/mail com foco recebem o resto (ver cabecalho)
    cmp     w20, #APP_MIDI
    b.eq    key_media
    cmp     w20, #APP_IMAGES
    b.eq    key_media
    cmp     w20, #APP_MUSIC
    b.eq    key_media
    cmp     w20, #APP_VIDEO
    b.eq    key_media
    cmp     w20, #APP_AUDIO
    b.eq    key_media
    cmp     w20, #APP_SHEET
    b.eq    key_media
    cmp     w20, #APP_SLIDES
    b.eq    key_media
    cmp     w20, #APP_EMAIL
    b.eq    key_mail
    cmp     w20, #APP_MSGS
    b.eq    key_mail
    cmp     w19, #'l'
    b.eq    key_launchpad_open
    cmp     w19, #'L'
    b.eq    key_launchpad_open
    cmp     w20, #APP_CALC
    b.ne    key_not_calc
    mov     w0, w19
    bl      calc_key
    cbnz    w0, key_done
key_not_calc:
    cmp     w20, #APP_CAL
    b.ne    key_not_cal
    mov     w0, w19
    bl      cal_key
    cbnz    w0, key_done
key_not_cal:
    cmp     w20, #APP_CLOCK
    b.ne    key_not_clock
    mov     w0, w19
    bl      clock_key
    cbnz    w0, key_done
key_not_clock:
    cmp     w20, #APP_3D
    b.ne    key_not_3d
    mov     w0, w19
    bl      cube_key
    cbnz    w0, key_done
key_not_3d:
    cmp     w20, #APP_MINES
    b.ne    key_desktop
    cmp     w19, #'f'
    b.eq    key_mines_flag
    cmp     w19, #'F'
    b.eq    key_mines_flag
    cmp     w19, #'n'
    b.eq    key_mines_new
    cmp     w19, #'N'
    b.eq    key_mines_new
key_desktop:
    cmp     w19, #'q'
    b.eq    key_exit
    cmp     w19, #'Q'
    b.eq    key_exit
    cmp     w19, #' '
    b.eq    key_click
    cmp     w19, #13
    b.eq    key_click
    cmp     w19, #10
    b.eq    key_click
    cmp     w19, #KEY_UP
    b.eq    key_up
    cmp     w19, #KEY_DOWN
    b.eq    key_down
    cmp     w19, #KEY_LEFT
    b.eq    key_left
    cmp     w19, #KEY_RIGHT
    b.eq    key_right
    cmp     w19, #'w'
    b.eq    key_up
    cmp     w19, #'s'
    b.eq    key_down
    cmp     w19, #'a'
    b.eq    key_left
    cmp     w19, #'d'
    b.eq    key_right
    cmp     w19, #'W'
    b.eq    key_up_fast
    cmp     w19, #'S'
    b.eq    key_down_fast
    cmp     w19, #'A'
    b.eq    key_left_fast
    cmp     w19, #'D'
    b.eq    key_right_fast
    b       key_done
key_ctrl_move:
    ldr     x0, =gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    key_done
    b       key_mode_move
key_ctrl_resize:
    ldr     x0, =gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    key_done
    b       key_mode_resize
key_ctrl_min:
    ldr     x0, =gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    key_done
    b       key_minimize
key_ctrl_max:
    ldr     x0, =gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    key_done
    b       key_maximize
key_files:
    cmp     w19, #27
    b.eq    key_unfocus
    cmp     w19, #'l'
    b.eq    key_launchpad_open
    cmp     w19, #'L'
    b.eq    key_launchpad_open
    mov     w0, w19
    bl      files_key
    ldr     x0, =gui_focus
    ldr     w0, [x0]
    cmp     w0, #APP_FILES
    b.ne    key_done
    mov     w0, #APP_FILES
    bl      app_redraw
    b       key_done
key_trash:
    cmp     w19, #27
    b.eq    key_unfocus
    cmp     w19, #'l'
    b.eq    key_launchpad_open
    cmp     w19, #'L'
    b.eq    key_launchpad_open
    mov     w0, w19
    bl      trash_key
    mov     w0, #APP_TRASH
    bl      app_redraw
    b       key_done
key_settings:
    cmp     w19, #27
    b.eq    key_unfocus
    cmp     w19, #'l'
    b.eq    key_launchpad_open
    cmp     w19, #'L'
    b.eq    key_launchpad_open
    mov     w0, w19
    bl      settings_key
    ldr     x0, =gui_focus
    ldr     w0, [x0]
    cmp     w0, #APP_SETTINGS
    b.ne    key_done
    mov     w0, #APP_SETTINGS
    bl      app_redraw
    b       key_done
key_pia:
    // teclas sao do app (incl. Esc/m/r/z/x/l/q); gestor por
    // Ctrl-G/B/N/P, Ctrl-T e rato. Esc ignorado larga o foco.
    mov     w0, w19
    bl      pia_wm_dispatch_key     // w0=retorno w1=fechou
    cbnz    w1, 1f
    cmp     w19, #27
    b.ne    2f
    cbz     w0, key_unfocus
2:  cmp     w0, #1
    b.eq    3f
    ldr     x0, =pia_redraw_requested
    ldr     w0, [x0]
    cbz     w0, key_done
3:  mov     w0, #APP_PIA
    bl      app_redraw
    b       key_done
1:  bl      gui_redraw_all
    b       key_done
key_media:
    mov     w0, w20
    mov     w1, w19
    bl      media_key
    mov     w0, w20
    bl      app_redraw
    b       key_done
key_mail:
    mov     w0, w20
    mov     w1, w19
    bl      mail_key
    mov     w0, w20
    bl      app_redraw
    b       key_done
key_mode_move:
    ldr     x0, =wm_mode
    mov     w1, #1
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_mode_resize:
    ldr     x0, =wm_mode
    mov     w1, #2
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_minimize:
    mov     w0, w20
    bl      app_minimize
    bl      gui_redraw_all
    b       key_done
key_maximize:
    mov     w0, w20
    bl      app_toggle_max
    bl      gui_redraw_all
    b       key_done
key_launchpad_open:
    bl      launchpad_open_animate
    b       key_done
key_unfocus:
    ldr     x0, =gui_focus
    mov     w1, #-1
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_click:
    bl      gui_click
    b       key_done
key_mines_flag:
    bl      mines_flag_at_cursor
    b       key_done
key_mines_new:
    bl      mines_new_game
    mov     w0, #APP_MINES
    bl      app_redraw
    b       key_done
key_up:
    mov     w0, #0
    mov     w1, #-16
    bl      gui_move
    b       key_done
key_down:
    mov     w0, #0
    mov     w1, #16
    bl      gui_move
    b       key_done
key_left:
    mov     w0, #-16
    mov     w1, #0
    bl      gui_move
    b       key_done
key_right:
    mov     w0, #16
    mov     w1, #0
    bl      gui_move
    b       key_done
key_up_fast:
    mov     w0, #0
    mov     w1, #-64
    bl      gui_move
    b       key_done
key_down_fast:
    mov     w0, #0
    mov     w1, #64
    bl      gui_move
    b       key_done
key_left_fast:
    mov     w0, #-64
    mov     w1, #0
    bl      gui_move
    b       key_done
key_right_fast:
    mov     w0, #64
    mov     w1, #0
    bl      gui_move
    b       key_done
key_exit:
    mov     w0, #1
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
key_done:
    mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// apps_tick: 1x/s - relogio do dock + janela do topo se for
// relogio/monitor (atualizacao periodica)
apps_tick:
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =launchpad_open
    ldr     w0, [x0]
    cbnz    w0, 2f
    ldr     x0, =alttab_active
    ldr     w0, [x0]
    cbnz    w0, 2f
    bl      monitor_sample          // CPU% + historico (1x/s)
    bl      cursor_restore
    bl      gui_draw_clock
    bl      app_topmost
    mov     w19, w0
    cmp     w19, #APP_CLOCK
    b.eq    1f
    cmp     w19, #APP_MONITOR
    b.ne    3f
1:  mov     w0, w19
    bl      app_draw_window
3:  bl      cursor_draw
2:  ldp     x19, x30, [sp], #16
    ret

// ---------- conteudo das janelas ----------
// app_redraw_content: w0=id; repinta so o conteudo (sem
// moldura) - tick de animacao/media sem flicker da janela
app_redraw_content:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      app_geom
    ldr     x4, =win_cur_id
    str     w19, [x4]
    ldr     x4, =win_cur_x
    str     w0, [x4]
    ldr     x4, =win_cur_y
    str     w1, [x4]
    ldr     x4, =win_cur_w
    str     w2, [x4]
    ldr     x4, =win_cur_h
    str     w3, [x4]
    add     w0, w0, #8
    add     w1, w1, #36
    sub     w2, w2, #16
    sub     w3, w3, #44
    ldr     x4, =win_content_x
    str     w0, [x4]
    ldr     x4, =win_content_y
    str     w1, [x4]
    ldr     x4, =win_content_w
    str     w2, [x4]
    ldr     x4, =win_content_h
    str     w3, [x4]
    ldr     x4, =gui_focus
    ldr     w0, [x4]
    cmp     w0, w19
    cset    w0, eq
    ldr     x4, =win_focused
    str     w0, [x4]
    ldr     w0, =win_content_x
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
    mov     w0, w19
    bl      app_draw_content
    bl      clip_set_full
    ldp     x19, x30, [sp], #16
    ret

app_draw_content:                   // w0=id
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    cmp     w19, #7
    b.ge    content_new
    // apps 0-6: offset = atual - inicial + centragem, clip
    mov     w0, w19
    bl      app_geom
    mov     w20, w0
    mov     w21, w1
    mov     w22, w2
    mov     w23, w3
    mov     w0, w19
    bl      app_def_geom
    sub     w24, w22, w2
    cmp     w24, #0
    b.ge    1f
    mov     w24, #0
1:  lsr     w24, w24, #1
    sub     w0, w20, w0
    add     w0, w0, w24
    str     w0, [sp, #56]
    sub     w24, w23, w3
    cmp     w24, #0
    b.ge    1f
    mov     w24, #0
1:  lsr     w24, w24, #1
    sub     w1, w21, w1
    add     w1, w1, w24
    ldr     w0, [sp, #56]
    bl      draw_offset_set
    add     w0, w20, #2
    add     w1, w21, #28
    add     w2, w20, w22
    sub     w2, w2, #2
    add     w3, w21, w23
    sub     w3, w3, #2
    bl      clip_set
    cmp     w19, #APP_TERM
    b.eq    draw_term
    cmp     w19, #APP_ABOUT
    b.eq    draw_about
    cmp     w19, #APP_EDITOR
    b.eq    draw_editor
    cmp     w19, #APP_CAL
    b.eq    draw_cal
    cmp     w19, #APP_CALC
    b.eq    draw_calc
    cmp     w19, #APP_CLOCK
    b.eq    draw_clockapp
    bl      mines_draw
    b       content_done
draw_term:
    bl      term_draw
    b       content_done
draw_about:
    bl      about_draw
    b       content_done
draw_editor:
    bl      editor_draw
    b       content_done
draw_cal:
    bl      cal_draw
    b       content_done
draw_calc:
    bl      calc_draw
    b       content_done
draw_clockapp:
    bl      clockapp_draw
    b       content_done
content_new:
    // apps novas: offset 0, clip = area de conteudo
    mov     w0, #0
    mov     w1, #0
    bl      draw_offset_set
    ldr     x0, =win_content_x
    ldr     w0, [x0]
    sub     w0, w0, #6
    ldr     x1, =win_content_y
    ldr     w1, [x1]
    sub     w1, w1, #8
    ldr     x2, =win_cur_x
    ldr     w2, [x2]
    ldr     x3, =win_cur_w
    ldr     w3, [x3]
    add     w2, w2, w3
    sub     w2, w2, #2
    ldr     x3, =win_cur_y
    ldr     w3, [x3]
    ldr     x4, =win_cur_h
    ldr     w4, [x4]
    add     w3, w3, w4
    sub     w3, w3, #2
    bl      clip_set
    cmp     w19, #APP_PIA
    b.eq    draw_pia
    cmp     w19, #APP_FILES
    b.eq    draw_files
    cmp     w19, #APP_TRASH
    b.eq    draw_trash
    cmp     w19, #APP_SETTINGS
    b.eq    draw_settings
    cmp     w19, #APP_MONITOR
    b.eq    draw_monitor
    cmp     w19, #APP_3D
    b.eq    draw_cube
    cmp     w19, #APP_EMAIL
    b.eq    draw_mail
    cmp     w19, #APP_MSGS
    b.eq    draw_mail
    mov     w0, w19
    bl      media_draw_app
    b       content_done
draw_pia:
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x0, =win_content_x
    ldr     w0, [x0]
    ldr     x1, =win_content_y
    ldr     w1, [x1]
    ldr     x2, =win_content_w
    ldr     w2, [x2]
    ldr     x3, =win_content_h
    ldr     w3, [x3]
    bl      pia_dispatch_draw        // offset+clip do conteudo
    cmp     w0, #2
    b.eq    2f
    ldr     x0, =pia_close_requested
    ldr     w0, [x0]
    cbz     w0, content_done
2:  ldr     x0, =pia_wm_close_pending
    mov     w1, #1
    str     w1, [x0]                // apps_draw_all fecha a seguir
    b       content_done
1:  ldr     x0, =win_content_x
    ldr     w0, [x0]
    add     w0, w0, #16
    ldr     x1, =win_content_y
    ldr     w1, [x1]
    add     w1, w1, #16
    ldr     x2, =str_pia_none
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    b       content_done
draw_files:
    bl      files_draw
    b       content_done
draw_trash:
    bl      trash_draw
    b       content_done
draw_settings:
    bl      settings_draw
    b       content_done
draw_monitor:
    bl      monitor_draw
    b       content_done
draw_cube:
    bl      cube_draw
    b       content_done
draw_mail:
    mov     w0, w19
    bl      mail_draw_app
content_done:
    bl      clip_set_full
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

app_content_click:                  // w0=id w1=lx w2=ly w3=direito
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    cmp     w19, #7
    b.ge    click_new
    // descontar centragem do conteudo (ver app_draw_content)
    mov     w0, w19
    bl      app_geom
    mov     w23, w2
    mov     w24, w3
    mov     w0, w19
    bl      app_def_geom
    sub     w0, w23, w2
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  lsr     w0, w0, #1
    sub     w20, w20, w0
    sub     w0, w24, w3
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  lsr     w0, w0, #1
    sub     w21, w21, w0
    cmp     w19, #APP_EDITOR
    b.eq    click_editor
    cmp     w19, #APP_CAL
    b.eq    click_cal
    cmp     w19, #APP_CALC
    b.eq    click_calc
    cmp     w19, #APP_CLOCK
    b.eq    click_clock
    cmp     w19, #APP_MINES
    b.eq    click_mines
    b       content_click_done
click_editor:
    mov     w0, w20
    mov     w1, w21
    bl      editor_click
    b       content_click_done
click_cal:
    mov     w0, w20
    mov     w1, w21
    bl      cal_click
    b       content_click_done
click_calc:
    mov     w0, w20
    mov     w1, w21
    bl      calc_click
    b       content_click_done
click_clock:
    mov     w0, w20
    mov     w1, w21
    bl      clock_click
    b       content_click_done
click_mines:
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      mines_click
    b       content_click_done
click_new:
    cmp     w19, #APP_PIA
    b.eq    click_pia
    cmp     w19, #APP_FILES
    b.eq    click_files
    cmp     w19, #APP_TRASH
    b.eq    click_trash
    cmp     w19, #APP_SETTINGS
    b.eq    click_settings
    cmp     w19, #APP_MONITOR
    b.eq    content_click_done
    cmp     w19, #APP_3D
    b.eq    click_cube
    cmp     w19, #APP_EMAIL
    b.eq    click_mail
    cmp     w19, #APP_MSGS
    b.eq    click_mail
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    bl      media_click
    b       content_click_done
click_pia:
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      pia_wm_click_content
    b       content_click_done
click_files:
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      files_click
    b       content_click_done
click_trash:
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      trash_click
    b       content_click_done
click_settings:
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      settings_click
    b       content_click_done
click_mail:
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    bl      mail_click
    b       content_click_done
click_cube:
    bl      cube_click
content_click_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// texto de ajuda em janela: x0=tabela de strings (0-terminada),
// w1=x, w2=y, w3=cor (transparente, passo 26px)
draw_lines:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    mov     w23, w3
1:  ldr     x22, [x19], #8
    cbz     x22, 9f
    mov     w0, w20
    mov     w1, w21
    mov     x2, x22
    mov     w3, w23
    bl      draw_text_t
    add     w21, w21, #26
    b       1b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

term_draw:
    stp     x29, x30, [sp, #-16]!
    // painel escuro tipo terminal (janela 60,60 460x300)
    mov     w0, #78
    mov     w1, #104
    mov     w2, #424
    mov     w3, #220
    mov     w4, #10
    ldr     w5, =COL_BTN_SHADOW
    bl      fill_rounded_rect
    mov     w0, #76
    mov     w1, #102
    mov     w2, #428
    mov     w3, #220
    mov     w4, #10
    ldr     w5, =COL_PANEL
    bl      fill_rounded_rect
    mov     w0, #76
    mov     w1, #102
    mov     w2, #428
    mov     w3, #6
    mov     w4, #3
    ldr     w5, =COL_TEAL_L
    bl      fill_rounded_rect
    ldr     x0, =term_lines
    mov     w1, #92
    mov     w2, #122
    ldr     w3, =COL_PANEL_TX
    bl      draw_lines
    mov     w0, #92
    mov     w1, #282
    ldr     x2, =str_term_prompt
    ldr     w3, =COL_AMBER_L
    bl      draw_text_t
    ldp     x29, x30, [sp], #16
    ret

about_draw:
    stp     x29, x30, [sp, #-16]!
    // logotipo: circulo ambar com "Pi" (janela 560,140 380x260)
    mov     w0, #603
    mov     w1, #203
    mov     w2, #27
    ldr     w3, =COL_BTN_SHADOW
    bl      fill_circle
    mov     w0, #600
    mov     w1, #200
    mov     w2, #27
    ldr     w3, =COL_AMBER
    bl      fill_circle
    mov     w0, #600
    mov     w1, #192
    mov     w2, #20
    ldr     w3, =COL_AMBER_L
    bl      fill_circle
    mov     w0, #584
    mov     w1, #184
    ldr     x2, =str_about_pi
    ldr     w3, =COL_INK
    mov     w4, #2
    bl      draw_text_s
    mov     w0, #644
    mov     w1, #182
    ldr     x2, =str_about_name
    ldr     w3, =COL_INK
    mov     w4, #2
    bl      draw_text_s
    mov     w0, #644
    mov     w1, #216
    ldr     x2, =str_about_ver
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    mov     w0, #580
    mov     w1, #242
    mov     w2, #340
    mov     w3, #2
    ldr     w4, =COL_BTN_EDGE
    bl      fill_rect
    ldr     x0, =about_lines
    mov     w1, #580
    mov     w2, #256
    ldr     w3, =COL_INK
    bl      draw_lines
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// EDITOR DE TEXTO
// Janela 90,50 700x520. Papel com calha de numeros de linha;
// texto em x+50, 76 colunas de 8px, linhas de 18px.
// Buffer 8192 bytes em memoria.
// Botoes: Abrir / Guardar (ficheiro "nota.txt" no PiOSFS).
// ============================================================
.equ ED_X, 90
.equ ED_Y, 50
.equ ED_TX, 140                     // ED_X+50 (apos a calha)
.equ ED_TY, 118                     // ED_Y+68
.equ ED_COLS, 76
.equ ED_ROWS, 22
.equ ED_LINE_H, 18
.equ ED_BUF_SIZE, 8192

editor_draw:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // barra de botoes
    mov     w0, #(ED_X+16)
    mov     w1, #(ED_Y+34)
    mov     w2, #110
    mov     w3, #30
    ldr     x4, =str_abrir
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, #0
    bl      draw_button2
    mov     w0, #(ED_X+136)
    mov     w1, #(ED_Y+34)
    mov     w2, #110
    mov     w3, #30
    ldr     x4, =str_guardar
    mov     w5, #BTN_ACCENT
    mov     w6, #BTN_AUTO
    mov     w7, #16
    bl      draw_button2
    mov     w0, #(ED_X+260)
    mov     w1, #(ED_Y+41)
    ldr     x2, =ed_status_ptr
    ldr     x2, [x2]
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    // folha: sombra, moldura, papel e calha de numeros
    mov     w0, #(ED_X+14)
    mov     w1, #(ED_Y+67)
    mov     w2, #656
    mov     w3, #(ED_ROWS*ED_LINE_H+8)
    mov     w4, #10
    ldr     w5, =COL_BTN_SHADOW
    bl      fill_rounded_rect
    mov     w0, #(ED_X+12)
    mov     w1, #(ED_Y+64)
    mov     w2, #656
    mov     w3, #(ED_ROWS*ED_LINE_H+8)
    mov     w4, #10
    ldr     w5, =COL_BTN_EDGE
    bl      fill_rounded_rect
    mov     w0, #(ED_X+14)
    mov     w1, #(ED_Y+66)
    mov     w2, #652
    mov     w3, #(ED_ROWS*ED_LINE_H+4)
    mov     w4, #9
    ldr     w5, =COL_PAPER
    bl      fill_rounded_rect
    mov     w0, #(ED_X+14)
    mov     w1, #(ED_Y+66)
    mov     w2, #30
    mov     w3, #(ED_ROWS*ED_LINE_H+4)
    mov     w4, #9
    ldr     w5, =COL_LIGHT
    bl      fill_rounded_rect
    mov     w0, #(ED_X+30)
    mov     w1, #(ED_Y+66)
    mov     w2, #14
    mov     w3, #(ED_ROWS*ED_LINE_H+4)
    ldr     w4, =COL_LIGHT
    bl      fill_rect
    mov     w0, #(ED_X+44)
    mov     w1, #(ED_Y+66)
    mov     w2, #1
    mov     w3, #(ED_ROWS*ED_LINE_H+4)
    ldr     w4, =COL_BTN_EDGE
    bl      fill_rect
    // numeros de linha visiveis (total = quebras + 1)
    ldr     x19, =ed_buffer
    ldr     x0, =ed_len
    ldr     w20, [x0]
    mov     w24, #0                 // i
    mov     w25, #1                 // total de linhas
1:  cmp     w24, w20
    b.ge    2f
    ldrb    w0, [x19, x24]
    cmp     w0, #10
    b.ne    3f
    add     w25, w25, #1
3:  add     w24, w24, #1
    b       1b
2:  ldr     x0, =ed_scroll
    ldr     w22, [x0]
    mov     w26, #0                 // linha visivel
ed_num_loop:
    cmp     w26, #ED_ROWS
    b.ge    ed_num_done
    add     w0, w22, w26
    add     w0, w0, #1              // numero da linha
    cmp     w0, w25
    b.gt    ed_num_done
    mov     w23, w0
    mov     w0, #(ED_X+36)          // fim direito dos numeros
    cmp     w23, #10
    b.lt    4f
    sub     w0, w0, #8
    cmp     w23, #100
    b.lt    4f
    sub     w0, w0, #8
4:  sub     w0, w0, #8
    mov     w1, #ED_LINE_H
    mul     w1, w26, w1
    add     w1, w1, #ED_TY
    mov     w2, w23
    ldr     w3, =COL_MUTED
    bl      draw_dec_t
    add     w26, w26, #1
    b       ed_num_loop
ed_num_done:
    // percorrer buffer, desenhar a partir de ed_scroll (linha)
    ldr     x19, =ed_buffer         // ptr
    ldr     x0, =ed_len
    ldr     w20, [x0]               // len
    ldr     x0, =ed_cursor
    ldr     w21, [x0]               // cursor pos
    ldr     x0, =ed_scroll
    ldr     w22, [x0]               // primeira linha visivel
    mov     w23, #0                 // linha atual (absoluta)
    mov     w24, #0                 // coluna
    mov     w25, #0                 // indice
ed_draw_loop:
    cmp     w25, w20
    b.gt    ed_draw_cursor         // inclui posicao == len (cursor no fim)
1:  cmp     w25, w20
    b.ge    ed_draw_done
    ldrb    w26, [x19, x25]
    cmp     w26, #10
    b.eq    ed_draw_nl
    cmp     w26, #0xC2
    b.lt    ed_draw_char
    cmp     w26, #0xE0
    b.ge    ed_draw_char
    add     w0, w25, #1
    cmp     w0, w20
    b.ge    ed_draw_char
    ldrb    w0, [x19, x0]
    and     w1, w0, #0xC0
    cmp     w1, #0x80
    b.ne    ed_draw_char
    and     w26, w26, #0x1F
    lsl     w26, w26, #6
    and     w0, w0, #0x3F
    orr     w26, w26, w0           // codepoint Latin-1
    add     w25, w25, #1           // byte extra consumido
ed_draw_char:
    // desenhar se visivel
    sub     w0, w23, w22
    cmp     w0, #0
    b.lt    ed_draw_adv
    cmp     w0, #ED_ROWS
    b.ge    ed_draw_adv
    cmp     w24, #ED_COLS
    b.ge    ed_draw_adv
    mov     w1, #8
    mul     w1, w24, w1
    add     w0, w1, #ED_TX
    sub     w1, w23, w22
    mov     w2, #ED_LINE_H
    mul     w1, w1, w2
    add     w1, w1, #ED_TY
    mov     w2, w26
    ldr     w3, =COL_INK
    bl      draw_char_t
ed_draw_adv:
    add     w24, w24, #1
    add     w25, w25, #1
    b       ed_draw_loop
ed_draw_nl:
    add     w23, w23, #1
    mov     w24, #0
    add     w25, w25, #1
    b       ed_draw_loop
ed_draw_cursor:
ed_draw_done:
    // cursor por cima do texto
    bl      ed_line_col
    mov     w23, w0
    mov     w24, w1
    ldr     x0, =ed_scroll
    ldr     w22, [x0]
    bl      ed_draw_cursor_block
    // rodape: separador, bytes e ajuda
    mov     w0, #(ED_X+16)
    mov     w1, #(ED_Y+478)
    mov     w2, #668
    mov     w3, #2
    ldr     w4, =COL_BTN_EDGE
    bl      fill_rect
    mov     w0, #(ED_X+16)
    mov     w1, #(ED_Y+486)
    ldr     x2, =str_bytes
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    ldr     x0, =ed_len
    ldr     w2, [x0]
    mov     w0, #(ED_X+72)
    mov     w1, #(ED_Y+486)
    ldr     w3, =COL_MUTED
    bl      draw_dec_t
    mov     w0, #(ED_X+536)
    mov     w1, #(ED_Y+486)
    ldr     x2, =str_ed_hint
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// bloco do cursor na posicao atual (w23=linha w24=coluna w22=scroll)
ed_draw_cursor_block:
    stp     x29, x30, [sp, #-16]!
    sub     w0, w23, w22
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #ED_ROWS
    b.ge    9f
    cmp     w24, #ED_COLS
    b.ge    9f
    mov     w1, #8
    mul     w0, w24, w1
    add     w0, w0, #ED_TX
    sub     w1, w23, w22
    mov     w2, #ED_LINE_H
    mul     w1, w1, w2
    add     w1, w1, #ED_TY
    mov     w2, #8
    mov     w3, #16
    mov     w4, #3
    ldr     w5, =COL_AMBER_L
    bl      fill_rounded_rect
    // redesenhar o carater sob o cursor, se houver
    ldr     x0, =ed_cursor
    ldr     w0, [x0]
    ldr     x1, =ed_len
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    ldr     x1, =ed_buffer
    ldrb    w2, [x1, x0]
    cmp     w2, #32
    b.lt    9f
    mov     w1, #8
    mul     w0, w24, w1
    add     w0, w0, #ED_TX
    sub     w1, w23, w22
    mov     w3, #ED_LINE_H
    mul     w1, w1, w3
    add     w1, w1, #ED_TY
    ldr     w3, =COL_INK
    bl      draw_char_t
9:  ldp     x29, x30, [sp], #16
    ret

// ed_line_col: -> w0=linha do cursor, w1=coluna
ed_line_col:
    ldr     x0, =ed_buffer
    ldr     x1, =ed_cursor
    ldr     w1, [x1]
    mov     w2, #0                  // linha
    mov     w3, #0                  // coluna
    mov     w4, #0                  // i
1:  cmp     w4, w1
    b.ge    9f
    ldrb    w5, [x0, x4]
    cmp     w5, #10
    b.ne    2f
    add     w2, w2, #1
    mov     w3, #0
    b       3f
2:  and     w6, w5, #0xC0
    cmp     w6, #0x80
    b.eq    3f                     // continuacao UTF-8
    add     w3, w3, #1
3:  add     w4, w4, #1
    b       1b
9:  mov     w0, w2
    mov     w1, w3
    ret

ed_fix_scroll:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      ed_line_col             // w0=linha
    mov     w19, w0
    ldr     x0, =ed_scroll
    ldr     w20, [x0]
    cmp     w19, w20
    b.ge    1f
    mov     w20, w19
    b       2f
1:  add     w1, w20, #ED_ROWS
    cmp     w19, w1
    b.lt    2f
    sub     w20, w19, #(ED_ROWS-1)
2:  ldr     x0, =ed_scroll
    str     w20, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

editor_key:                         // w0=tecla
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    cmp     w19, #KEY_LEFT
    b.eq    ed_left
    cmp     w19, #KEY_RIGHT
    b.eq    ed_right
    cmp     w19, #KEY_UP
    b.eq    ed_up
    cmp     w19, #KEY_DOWN
    b.eq    ed_down
    cmp     w19, #8
    b.eq    ed_bksp
    cmp     w19, #127
    b.eq    ed_bksp
    cmp     w19, #13
    b.eq    ed_enter
    cmp     w19, #10
    b.eq    ed_enter
    cmp     w19, #9                 // tab -> 4 espacos
    b.eq    ed_tab
    cmp     w19, #32
    b.lt    ed_key_done
    cmp     w19, #126
    b.gt    ed_key_done
    mov     w0, w19
    bl      ed_insert
    b       ed_key_redraw
ed_tab:
    mov     w21, #4
1:  mov     w0, #32
    bl      ed_insert
    subs    w21, w21, #1
    b.ne    1b
    b       ed_key_redraw
ed_enter:
    mov     w0, #10
    bl      ed_insert
    b       ed_key_redraw
ed_left:
    ldr     x0, =ed_cursor
    ldr     w1, [x0]
    cbz     w1, ed_key_done
    sub     w1, w1, #1
    str     w1, [x0]
    b       ed_key_redraw
ed_right:
    ldr     x0, =ed_cursor
    ldr     w1, [x0]
    ldr     x2, =ed_len
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    ed_key_done
    add     w1, w1, #1
    str     w1, [x0]
    b       ed_key_redraw
ed_up:
    mov     w0, #-1
    bl      ed_move_line
    b       ed_key_redraw
ed_down:
    mov     w0, #1
    bl      ed_move_line
    b       ed_key_redraw
ed_bksp:
    ldr     x0, =ed_cursor
    ldr     w1, [x0]
    cbz     w1, ed_key_done
    // apagar carater em cursor-1 (sequencia UTF-8 inteira)
    ldr     x2, =ed_buffer
    sub     w3, w1, #1
    ldrb    w6, [x2, x3]
    and     w6, w6, #0xC0
    cmp     w6, #0x80
    b.ne    3f
    cbz     w3, 3f
    sub     w3, w3, #1             // inicio da sequencia
3:  // destino em w3, origem em w1
    mov     w4, w1                  // origem
    ldr     x5, =ed_len
    ldr     w5, [x5]
1:  cmp     w4, w5
    b.ge    2f
    ldrb    w6, [x2, x4]
    strb    w6, [x2, x3]
    add     w3, w3, #1
    add     w4, w4, #1
    b       1b
2:  sub     w6, w1, w3             // bytes apagados
    ldr     x5, =ed_len
    ldr     w4, [x5]
    sub     w4, w4, w6
    str     w4, [x5]
    mov     w1, w3
    ldr     x0, =ed_cursor
    str     w1, [x0]
ed_key_redraw:
    bl      ed_fix_scroll
    mov     w0, #APP_EDITOR
    bl      app_redraw
ed_key_done:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

ed_insert:                          // w0=byte
    ldr     x1, =ed_len
    ldr     w1, [x1]
    ldr     w2, =(ED_BUF_SIZE-1)
    cmp     w1, w2
    b.ge    9f
    ldr     x2, =ed_cursor
    ldr     w2, [x2]
    ldr     x3, =ed_buffer
    // deslocar direita de len-1 ate cursor
    mov     w4, w1
1:  cmp     w4, w2
    b.le    2f
    sub     w5, w4, #1
    ldrb    w6, [x3, x5]
    strb    w6, [x3, x4]
    sub     w4, w4, #1
    b       1b
2:  strb    w0, [x3, x2]
    add     w1, w1, #1
    ldr     x4, =ed_len
    str     w1, [x4]
    add     w2, w2, #1
    ldr     x4, =ed_cursor
    str     w2, [x4]
9:  ret

// ed_move_line: w0 = -1/+1
ed_move_line:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    bl      ed_line_col             // w0=linha w1=coluna
    mov     w20, w1                 // coluna alvo
    add     w21, w0, w19            // linha alvo
    cmp     w21, #0
    b.lt    ed_ml_done
    // encontrar inicio da linha alvo
    ldr     x22, =ed_buffer
    ldr     x0, =ed_len
    ldr     w23, [x0]
    mov     w24, #0                 // linha
    mov     w0, #0                  // i
1:  cmp     w24, w21
    b.ge    3f
    cmp     w0, w23
    b.ge    ed_ml_done              // nao ha essa linha
    ldrb    w1, [x22, x0]
    add     w0, w0, #1
    cmp     w1, #10
    b.ne    1b
    add     w24, w24, #1
    b       1b
3:  // w0 = inicio da linha alvo; avancar ate coluna ou fim de linha
    mov     w1, #0
4:  cmp     w1, w20
    b.ge    5f
    add     w2, w0, w1
    cmp     w2, w23
    b.ge    5f
    ldrb    w3, [x22, x2]
    cmp     w3, #10
    b.eq    5f
    add     w1, w1, #1
    b       4b
5:  add     w0, w0, w1
    ldr     x1, =ed_cursor
    str     w0, [x1]
ed_ml_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

editor_click:                       // w0=lx w1=ly (relativos a janela)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    // botoes y 36..62
    cmp     w20, #36
    b.lt    ed_click_text
    cmp     w20, #62
    b.ge    ed_click_text
    cmp     w19, #16
    b.lt    ed_click_done
    cmp     w19, #126
    b.lt    ed_click_open
    cmp     w19, #136
    b.lt    ed_click_done
    cmp     w19, #246
    b.ge    ed_click_done
    bl      editor_save
    b       ed_click_done
ed_click_open:
    bl      editor_load
    b       ed_click_done
ed_click_text:
    // clique na area de texto: posicionar cursor aprox
    cmp     w20, #68
    b.lt    ed_click_done
    sub     w0, w20, #68
    mov     w1, #ED_LINE_H
    udiv    w0, w0, w1              // linha visivel
    ldr     x1, =ed_scroll
    ldr     w1, [x1]
    add     w0, w0, w1              // linha absoluta
    sub     w1, w19, #50
    cmp     w1, #0
    b.lt    1f
    lsr     w1, w1, #3              // coluna
    b       2f
1:  mov     w1, #0
2:  // reutilizar ed_move_line logica: guardar alvo e saltar
    ldr     x2, =ed_click_line
    str     w0, [x2]
    ldr     x2, =ed_click_col
    str     w1, [x2]
    bl      ed_goto_line_col
ed_click_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

ed_goto_line_col:
    ldr     x0, =ed_click_line
    ldr     w0, [x0]
    ldr     x1, =ed_click_col
    ldr     w1, [x1]
    mov     w2, w1                  // coluna alvo
    mov     w3, w0                  // linha alvo
    ldr     x4, =ed_buffer
    ldr     x5, =ed_len
    ldr     w5, [x5]
    mov     w6, #0                  // linha
    mov     w7, #0                  // i
1:  cmp     w6, w3
    b.ge    3f
    cmp     w7, w5
    b.ge    3f
    ldrb    w8, [x4, x7]
    add     w7, w7, #1
    cmp     w8, #10
    b.ne    1b
    add     w6, w6, #1
    b       1b
3:  mov     w8, #0
4:  cmp     w8, w2
    b.ge    5f
    add     w9, w7, w8
    cmp     w9, w5
    b.ge    5f
    ldrb    w10, [x4, x9]
    cmp     w10, #10
    b.eq    5f
    add     w8, w8, #1
    b       4b
5:  add     w7, w7, w8
    ldr     x0, =ed_cursor
    str     w7, [x0]
    ret

editor_save:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =ed_filename
    ldr     x1, =ed_buffer
    ldr     x2, =ed_len
    ldr     w2, [x2]
    bl      fs_write_file           // w0=0 ok
    cbz     w0, 1f
    ldr     x0, =str_ed_save_err
    b       2f
1:  ldr     x0, =str_ed_saved
2:  ldr     x1, =ed_status_ptr
    str     x0, [x1]
    ldp     x29, x30, [sp], #16
    ret

editor_load:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =ed_filename
    ldr     x1, =ed_buffer
    mov     w2, #(ED_BUF_SIZE-1)
    bl      fs_read_file            // w0=len ou -1
    cmp     w0, #0
    b.lt    1f
    ldr     x1, =ed_len
    str     w0, [x1]
    ldr     x1, =ed_cursor
    str     wzr, [x1]
    ldr     x1, =ed_scroll
    str     wzr, [x1]
    ldr     x0, =str_ed_loaded
    b       2f
1:  ldr     x0, =str_ed_load_err
2:  ldr     x1, =ed_status_ptr
    str     x0, [x1]
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// CALENDARIO
// Janela 180,60 560x480. Data base fixa 2026-12-31 (sem RTC),
// "hoje" = base + uptime/86400. Vista mensal navegavel.
// Botoes: < > mes, << >> ano, Hoje, e ajustar base +1d/+1m/+1a.
// ============================================================
.equ CAL_X, 180
.equ CAL_Y, 60

// is_leap: w0=ano -> w0=0/1
is_leap:
    mov     w1, #4
    udiv    w2, w0, w1
    msub    w2, w2, w1, w0
    cbnz    w2, 1f
    mov     w1, #100
    udiv    w2, w0, w1
    msub    w2, w2, w1, w0
    cbnz    w2, 2f
    mov     w1, #400
    udiv    w2, w0, w1
    msub    w2, w2, w1, w0
    cbnz    w2, 1f
2:  mov     w0, #1
    ret
1:  mov     w0, #0
    ret

// days_in_month: w0=ano w1=mes(1..12) -> w0=dias
days_in_month:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    cmp     w20, #2
    b.ne    1f
    mov     w0, w19
    bl      is_leap
    add     w0, w0, #28
    b       9f
1:  ldr     x0, =month_days
    sub     w1, w20, #1
    ldrb    w0, [x0, x1]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// weekday_first: w0=ano w1=mes -> w0=0..6 (0=domingo) do dia 1
// Conta dias desde 2000-01-01 (sabado = 6).
weekday_first:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #48]
    mov     w19, w0                 // ano
    mov     w20, w1                 // mes
    mov     w21, #6                 // acumulado (2000-01-01 sabado)
    mov     w22, #2000
1:  cmp     w22, w19
    b.ge    2f
    mov     w0, w22
    bl      is_leap
    add     w21, w21, #365
    add     w21, w21, w0
    add     w22, w22, #1
    b       1b
2:  mov     w23, #1
3:  cmp     w23, w20
    b.ge    4f
    mov     w0, w19
    mov     w1, w23
    bl      days_in_month
    add     w21, w21, w0
    add     w23, w23, #1
    b       3b
4:  mov     w1, #7
    udiv    w0, w21, w1
    msub    w0, w0, w1, w21
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// cal_today: -> w0=ano w1=mes w2=dia (base + dias de uptime)
cal_today:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #48]
    bl      uptime_seconds
    ldr     x1, =86400
    udiv    x19, x0, x1             // dias extra
    ldr     x0, =cal_base_year
    ldr     w20, [x0]
    ldr     x0, =cal_base_month
    ldr     w21, [x0]
    ldr     x0, =cal_base_day
    ldr     w22, [x0]
1:  cbz     x19, 9f
    mov     w0, w20
    mov     w1, w21
    bl      days_in_month
    sub     w23, w0, w22            // dias restantes no mes apos hoje
    cmp     x19, x23
    b.le    2f
    sub     x19, x19, x23
    sub     x19, x19, #1
    mov     w22, #1
    add     w21, w21, #1
    cmp     w21, #12
    b.le    1b
    mov     w21, #1
    add     w20, w20, #1
    b       1b
2:  add     w22, w22, w19
9:  mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

cal_draw:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // botoes de navegacao (geometria/hit-test iguais)
    mov     w0, #(CAL_X+16)
    mov     w1, #(CAL_Y+34)
    mov     w2, #48
    mov     w3, #30
    ldr     x4, =str_cal_pp
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+70)
    mov     w1, #(CAL_Y+34)
    mov     w2, #40
    mov     w3, #30
    mov     x4, #0
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #17
    bl      draw_button2
    mov     w0, #(CAL_X+450)
    mov     w1, #(CAL_Y+34)
    mov     w2, #40
    mov     w3, #30
    mov     x4, #0
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #18
    bl      draw_button2
    mov     w0, #(CAL_X+496)
    mov     w1, #(CAL_Y+34)
    mov     w2, #48
    mov     w3, #30
    ldr     x4, =str_cal_nn
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    // titulo "Mes Ano" centrado, negrito por dupla passagem
    ldr     x0, =cal_view_month
    ldr     w19, [x0]               // mes vista
    ldr     x0, =cal_view_year
    ldr     w20, [x0]               // ano vista
    ldr     x21, =month_names
    sub     w0, w19, #1
    ldr     x21, [x21, w0, uxtw #3] // nome do mes
    mov     x0, x21
    bl      text_width
    mov     w24, w0                 // largura proporcional do mes
    add     w0, w24, #46            // + espaco + ano (4 digitos)
    lsr     w0, w0, #1
    mov     w25, #(CAL_X+280)
    sub     w25, w25, w0            // x do titulo
    mov     w0, w25
    mov     w1, #(CAL_Y+41)
    mov     x2, x21
    ldr     w3, =COL_INK
    bl      draw_text_t
    add     w0, w25, w24
    add     w0, w0, #8
    mov     w1, #(CAL_Y+41)
    mov     w2, w20
    ldr     w3, =COL_INK
    bl      draw_dec_t
    mov     w0, #(CAL_X+240)
    mov     w1, #(CAL_Y+60)
    mov     w2, #80
    mov     w3, #3
    ldr     w4, =COL_AMBER
    bl      fill_rect
    // cabecalho dos dias da semana em faixa
    mov     w0, #(CAL_X+16)
    mov     w1, #(CAL_Y+70)
    mov     w2, #512
    mov     w3, #24
    mov     w4, #12
    ldr     w5, =COL_LIGHT
    bl      fill_rounded_rect
    mov     w21, #0
1:  cmp     w21, #7
    b.ge    2f
    mov     w0, #72
    mul     w0, w21, w0
    add     w0, w0, #(CAL_X+40)
    mov     w1, #(CAL_Y+74)
    ldr     x2, =weekday_names
    ldr     x2, [x2, w21, uxtw #3]
    cbz     w21, 3f
    cmp     w21, #6
    b.eq    3f
    ldr     w3, =COL_MUTED
    b       4f
3:  ldr     w3, =COL_RED
4:  bl      draw_text_t
    add     w21, w21, #1
    b       1b
2:  // grelha
    mov     w0, w20
    mov     w1, w19
    bl      weekday_first
    mov     w21, w0                 // coluna do dia 1
    mov     w0, w20
    mov     w1, w19
    bl      days_in_month
    mov     w22, w0                 // dias no mes
    bl      cal_today               // w0 ano w1 mes w2 dia
    mov     w23, #-1                // dia de hoje se neste mes
    cmp     w0, w20
    b.ne    3f
    cmp     w1, w19
    b.ne    3f
    mov     w23, w2
3:  mov     w24, #1                 // dia
cal_day_loop:
    cmp     w24, w22
    b.gt    cal_grid_done
    add     w0, w21, w24
    sub     w0, w0, #1              // celula
    mov     w1, #7
    udiv    w25, w0, w1             // linha
    msub    w26, w25, w1, w0        // coluna
    mov     w0, #72
    mul     w0, w26, w0
    add     w0, w0, #(CAL_X+16)
    str     w0, [sp, #72]           // x celula
    mov     w1, #44
    mul     w1, w25, w1
    add     w1, w1, #(CAL_Y+100)
    str     w1, [sp, #76]           // y celula
    // moldura + interior arredondados; hoje a ambar
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    mov     w2, #68
    mov     w3, #40
    mov     w4, #10
    ldr     w5, =COL_BTN_EDGE
    bl      fill_squircle_rect
    ldr     w0, [sp, #72]
    add     w0, w0, #1
    ldr     w1, [sp, #76]
    add     w1, w1, #1
    mov     w2, #66
    mov     w3, #38
    mov     w4, #9
    cmp     w24, w23
    b.ne    4f
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    b       5f
4:  ldr     w5, =GUI_WHITE
    ldr     w6, =0x00F2EEE2
5:  bl      gradient_squircle_rect
    // numero centrado; fim de semana a coral
    ldr     w0, [sp, #72]
    cmp     w24, #10
    b.lt    6f
    add     w0, w0, #26
    b       7f
6:  add     w0, w0, #30
7:  ldr     w1, [sp, #76]
    add     w1, w1, #12
    mov     w2, w24
    cbz     w26, 8f
    cmp     w26, #6
    b.eq    8f
    ldr     w3, =COL_INK
    b       9f
8:  ldr     w3, =COL_RED
9:  bl      draw_dec_t
    cmp     w24, w23
    b.ne    10f
    // hoje: negrito + ponto sob o numero
    ldr     w0, [sp, #72]
    cmp     w24, #10
    b.lt    11f
    add     w0, w0, #27
    b       12f
11: add     w0, w0, #31
12: ldr     w1, [sp, #76]
    add     w1, w1, #12
    mov     w2, w24
    ldr     w3, =COL_INK
    bl      draw_dec_t
    ldr     w0, [sp, #72]
    add     w0, w0, #34
    ldr     w1, [sp, #76]
    add     w1, w1, #33
    mov     w2, #3
    ldr     w3, =COL_RED
    bl      fill_circle
10: add     w24, w24, #1
    b       cal_day_loop
cal_grid_done:
    // rodape: botoes ajustar base + nota
    mov     w0, #(CAL_X+16)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    ldr     x4, =str_cal_hoje
    mov     w5, #BTN_ACCENT
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+116)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    ldr     x4, =str_cal_d1
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+216)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    ldr     x4, =str_cal_m1
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+316)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    ldr     x4, =str_cal_a1
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+16)
    mov     w1, #(CAL_Y+430)
    ldr     x2, =str_cal_nota
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// cal_shift_view: w0=meses com sinal
cal_shift_view:
    ldr     x1, =cal_view_month
    ldr     w2, [x1]
    ldr     x3, =cal_view_year
    ldr     w4, [x3]
    add     w2, w2, w0
1:  cmp     w2, #1
    b.ge    2f
    add     w2, w2, #12
    sub     w4, w4, #1
    b       1b
2:  cmp     w2, #12
    b.le    3f
    sub     w2, w2, #12
    add     w4, w4, #1
    b       2b
3:  str     w2, [x1]
    str     w4, [x3]
    ret

cal_click:                          // w0=lx w1=ly
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    cmp     w20, #36
    b.lt    cal_click_done
    cmp     w20, #62
    b.lt    cal_nav
    cmp     w20, #392
    b.lt    cal_click_done
    cmp     w20, #418
    b.ge    cal_click_done
    // rodape
    cmp     w19, #106
    b.lt    cal_btn_hoje
    cmp     w19, #206
    b.lt    cal_btn_d1
    cmp     w19, #306
    b.lt    cal_btn_m1
    cmp     w19, #406
    b.ge    cal_click_done
    // +1 ano base
    ldr     x0, =cal_base_year
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       cal_click_done
cal_btn_hoje:
    bl      cal_today
    ldr     x3, =cal_view_year
    str     w0, [x3]
    ldr     x3, =cal_view_month
    str     w1, [x3]
    b       cal_click_done
cal_btn_d1:
    // base +1 dia (com transbordo de mes/ano via cal_today inverso:
    // avancar base diretamente)
    stp     x21, x22, [sp, #-16]!
    ldr     x0, =cal_base_year
    ldr     w21, [x0]
    ldr     x0, =cal_base_month
    ldr     w22, [x0]
    mov     w0, w21
    mov     w1, w22
    bl      days_in_month
    ldr     x1, =cal_base_day
    ldr     w2, [x1]
    add     w2, w2, #1
    cmp     w2, w0
    b.le    1f
    mov     w2, #1
    add     w22, w22, #1
    cmp     w22, #12
    b.le    2f
    mov     w22, #1
    add     w21, w21, #1
2:  ldr     x1, =cal_base_month
    str     w22, [x1]
    ldr     x1, =cal_base_year
    str     w21, [x1]
    ldr     x1, =cal_base_day
1:  str     w2, [x1]
    ldp     x21, x22, [sp], #16
    b       cal_click_done
cal_btn_m1:
    ldr     x0, =cal_base_month
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #12
    b.le    1f
    mov     w1, #1
    ldr     x2, =cal_base_year
    ldr     w3, [x2]
    add     w3, w3, #1
    str     w3, [x2]
1:  str     w1, [x0]
    b       cal_click_done
cal_nav:
    cmp     w19, #64
    b.lt    1f
    cmp     w19, #110
    b.lt    2f
    cmp     w19, #450
    b.lt    cal_click_done
    cmp     w19, #490
    b.lt    3f
    cmp     w19, #544
    b.ge    cal_click_done
    mov     w0, #12
    bl      cal_shift_view
    b       cal_click_done
1:  mov     w0, #-12
    bl      cal_shift_view
    b       cal_click_done
2:  mov     w0, #-1
    bl      cal_shift_view
    b       cal_click_done
3:  mov     w0, #1
    bl      cal_shift_view
cal_click_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

cal_key:                            // w0=tecla -> w0=1 consumiu
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    cmp     w0, #','
    b.eq    1f
    cmp     w0, #KEY_LEFT
    b.eq    1f
    cmp     w0, #'.'
    b.eq    2f
    cmp     w0, #KEY_RIGHT
    b.eq    2f
    mov     w0, #0
    b       9f
1:  mov     w0, #-1
    bl      cal_shift_view
    b       3f
2:  mov     w0, #1
    bl      cal_shift_view
3:  mov     w0, #APP_CAL
    bl      app_redraw
    mov     w0, #1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// CALCULADORA
// Janela 620,80 320x460. Inteiros 64-bit, divisao com resto.
// ============================================================
.equ CALC_X, 620
.equ CALC_Y, 80

calc_draw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    sub     sp, sp, #32             // buffer de formatacao
    // visor escuro arredondado com sombra
    mov     w0, #(CALC_X+18)
    mov     w1, #(CALC_Y+47)
    mov     w2, #288
    mov     w3, #56
    mov     w4, #10
    ldr     w5, =COL_BTN_SHADOW
    bl      fill_rounded_rect
    mov     w0, #(CALC_X+16)
    mov     w1, #(CALC_Y+44)
    mov     w2, #288
    mov     w3, #56
    mov     w4, #12
    ldr     w5, =0x001B3A44
    ldr     w6, =COL_PANEL
    bl      gradient_squircle_rect
    mov     w0, #(CALC_X+16)
    mov     w1, #(CALC_Y+44)
    mov     w2, #288
    mov     w3, #6
    mov     w4, #3
    ldr     w5, =COL_TEAL_L
    bl      fill_rounded_rect
    ldr     x0, =calc_error
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #(CALC_X+28)
    mov     w1, #(CALC_Y+64)
    ldr     x2, =calc_err_ptr
    ldr     x2, [x2]
    ldr     w3, =0x00FF8A75
    bl      draw_text_t
    b       calc_keys_draw
1:  // expressao pendente pequena: "acc op" enquanto se introduz
    ldr     x0, =calc_op
    ldr     w19, [x0]
    cbz     w19, 2f
    ldr     x0, =calc_entering
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x0, =calc_acc
    ldr     x0, [x0]
    mov     x1, sp
    bl      fmt_dec                 // x0 = comprimento
    mov     w20, w0
    mov     w0, #(CALC_X+28)
    mov     w1, #(CALC_Y+52)
    mov     x2, sp
    ldr     w3, =COL_GREY
    bl      draw_text_t
    lsl     w0, w20, #3
    add     w0, w0, #(CALC_X+36)
    mov     w1, #(CALC_Y+52)
    mov     w2, w19
    ldr     w3, =COL_AMBER_L
    bl      draw_char_t
2:  // valor atual grande, alinhado a direita
    bl      calc_display_value      // x0
    mov     x1, sp
    bl      fmt_dec
    mov     w20, w0                 // comprimento
    cmp     w20, #16
    b.gt    3f
    mov     w24, #2                 // escala
    lsl     w0, w20, #4
    mov     w1, #(CALC_Y+62)
    b       4f
3:  mov     w24, #1
    lsl     w0, w20, #3
    mov     w1, #(CALC_Y+70)
4:  mov     w21, #(CALC_X+292)
    sub     w0, w21, w0
    mov     x2, sp
    ldr     w3, =GUI_WHITE
    mov     w4, w24
    bl      draw_text_s
    // resto da divisao, se houver
    ldr     x0, =calc_has_rem
    ldr     w0, [x0]
    cbz     w0, calc_keys_draw
    mov     w0, #(CALC_X+28)
    mov     w1, #(CALC_Y+82)
    ldr     x2, =str_calc_resto
    ldr     w3, =COL_AMBER_L
    bl      draw_text_t
    ldr     x0, =calc_rem
    ldr     x2, [x0]
    mov     w0, #(CALC_X+76)
    mov     w1, #(CALC_Y+82)
    ldr     w3, =COL_AMBER_L
    bl      draw_dec_t
calc_keys_draw:
    // botoes 4 col x 4 linhas, celula 72x72 a partir de y+116
    mov     w19, #0                 // indice
calc_btn_loop:
    cmp     w19, #16
    b.ge    calc_draw_done
    and     w20, w19, #3            // coluna
    lsr     w21, w19, #2            // linha
    mov     w0, #72
    mul     w0, w20, w0
    add     w0, w0, #(CALC_X+16)
    mov     w1, #72
    mul     w1, w21, w1
    add     w1, w1, #(CALC_Y+116)
    mov     w2, #64
    mov     w3, #64
    ldr     x4, =calc_labels
    ldr     x4, [x4, w19, uxtw #3]
    // estilo por funcao: operadores primario, C destrutivo,
    // = destaque, digitos secundario (hover/pressionado auto)
    cmp     w20, #3
    b.eq    5f
    cmp     w19, #12
    b.eq    6f
    cmp     w19, #14
    b.eq    7f
    mov     w5, #BTN_SECONDARY
    b       8f
5:  mov     w5, #BTN_PRIMARY
    b       8f
6:  mov     w5, #BTN_DESTRUCTIVE
    b       8f
7:  mov     w5, #BTN_ACCENT
8:  mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    add     w19, w19, #1
    b       calc_btn_loop
calc_draw_done:
    add     sp, sp, #32
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

calc_display_value:                 // -> x0
    ldr     x0, =calc_entering
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x0, =calc_entry
    ldr     x0, [x0]
    ret
1:  ldr     x0, =calc_acc
    ldr     x0, [x0]
    ret

// calc_apply: aplica operador pendente acc (op) entry -> acc
// define calc_error em divisao por zero / overflow grosseiro
calc_apply:
    ldr     x0, =calc_op
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     x1, =calc_acc
    ldr     x1, [x1]
    ldr     x2, =calc_entry
    ldr     x2, [x2]
    ldr     x3, =calc_has_rem
    str     wzr, [x3]
    cmp     w0, #'+'
    b.eq    calc_add
    cmp     w0, #'-'
    b.eq    calc_sub
    cmp     w0, #'*'
    b.eq    calc_mul
    cmp     w0, #'/'
    b.eq    calc_div
    b       9f
calc_add:
    adds    x1, x1, x2
    b.vs    calc_ovf
    b       calc_store
calc_sub:
    subs    x1, x1, x2
    b.vs    calc_ovf
    b       calc_store
calc_mul:
    // verificar overflow: |a| ou |b| > 3e9 e produto grande
    mul     x4, x1, x2
    smulh   x5, x1, x2
    asr     x6, x4, #63
    cmp     x5, x6
    b.ne    calc_ovf
    mov     x1, x4
    b       calc_store
calc_div:
    cbz     x2, calc_div0
    sdiv    x4, x1, x2
    msub    x5, x4, x2, x1          // resto
    ldr     x3, =calc_rem
    str     x5, [x3]
    ldr     x3, =calc_has_rem
    mov     w6, #1
    str     w6, [x3]
    mov     x1, x4
    b       calc_store
calc_div0:
    ldr     x3, =str_calc_div0
    b       calc_err_set
calc_ovf:
    ldr     x3, =str_calc_ovf
calc_err_set:
    ldr     x4, =calc_error
    mov     w5, #1
    str     w5, [x4]
    ldr     x4, =calc_err_ptr
    str     x3, [x4]
    ret
calc_store:
    ldr     x3, =calc_acc
    str     x1, [x3]
9:  ret

calc_clear_all:
    ldr     x0, =calc_acc
    str     xzr, [x0]
    ldr     x0, =calc_entry
    str     xzr, [x0]
    ldr     x0, =calc_op
    str     wzr, [x0]
    ldr     x0, =calc_entering
    str     wzr, [x0]
    ldr     x0, =calc_error
    str     wzr, [x0]
    ldr     x0, =calc_has_rem
    str     wzr, [x0]
    ret

// calc_input: w0 = carater '0'..'9' '+' '-' '*' '/' '=' 'C' 8
calc_input:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #'C'
    b.eq    calc_in_clear
    cmp     w19, #'c'
    b.eq    calc_in_clear
    // se em erro, qualquer tecla limpa primeiro
    ldr     x0, =calc_error
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      calc_clear_all
1:  cmp     w19, #'0'
    b.lt    calc_in_op
    cmp     w19, #'9'
    b.gt    calc_in_op
    // digito
    ldr     x0, =calc_entering
    ldr     w1, [x0]
    cbnz    w1, 2f
    mov     w1, #1
    str     w1, [x0]
    ldr     x0, =calc_entry
    str     xzr, [x0]
    ldr     x0, =calc_has_rem
    str     wzr, [x0]
2:  ldr     x0, =calc_entry
    ldr     x1, [x0]
    // limite: nao deixar passar de 15 digitos
    ldr     x2, =999999999999999
    cmp     x1, x2
    b.gt    calc_in_done
    mov     x2, #10
    mul     x1, x1, x2
    sub     w19, w19, #'0'
    add     x1, x1, w19, uxtw
    str     x1, [x0]
    b       calc_in_done
calc_in_op:
    cmp     w19, #8
    b.eq    calc_in_bksp
    cmp     w19, #'='
    b.eq    calc_in_eq
    cmp     w19, #13
    b.eq    calc_in_eq
    cmp     w19, #'+'
    b.eq    calc_in_setop
    cmp     w19, #'-'
    b.eq    calc_in_setop
    cmp     w19, #'*'
    b.eq    calc_in_setop
    cmp     w19, #'/'
    b.eq    calc_in_setop
    b       calc_in_done
calc_in_bksp:
    ldr     x0, =calc_entry
    ldr     x1, [x0]
    mov     x2, #10
    udiv    x1, x1, x2
    str     x1, [x0]
    b       calc_in_done
calc_in_eq:
    ldr     x0, =calc_op
    ldr     w0, [x0]
    cbz     w0, calc_in_done
    bl      calc_apply
    ldr     x0, =calc_op
    str     wzr, [x0]
    ldr     x0, =calc_entering
    str     wzr, [x0]
    b       calc_in_done
calc_in_setop:
    ldr     x0, =calc_op
    ldr     w1, [x0]
    cbz     w1, 3f
    // ja ha operador: se esta a introduzir, aplicar primeiro (cadeia)
    ldr     x0, =calc_entering
    ldr     w1, [x0]
    cbz     w1, 4f
    bl      calc_apply
    b       4f
3:  // sem operador: acc = entrada atual (se houver) 
    ldr     x0, =calc_entering
    ldr     w1, [x0]
    cbz     w1, 4f
    ldr     x0, =calc_entry
    ldr     x1, [x0]
    ldr     x0, =calc_acc
    str     x1, [x0]
4:  ldr     x0, =calc_op
    str     w19, [x0]
    ldr     x0, =calc_entering
    str     wzr, [x0]
    b       calc_in_done
calc_in_clear:
    bl      calc_clear_all
calc_in_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

calc_click:                         // w0=lx w1=ly
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    sub     w0, w0, #16
    cmp     w0, #0
    b.lt    calc_click_done
    sub     w1, w1, #116
    cmp     w1, #0
    b.lt    calc_click_done
    mov     w2, #72
    udiv    w19, w0, w2             // coluna
    udiv    w20, w1, w2             // linha
    cmp     w19, #4
    b.ge    calc_click_done
    cmp     w20, #4
    b.ge    calc_click_done
    lsl     w0, w20, #2
    add     w0, w0, w19
    ldr     x1, =calc_keys
    ldrb    w0, [x1, x0]
    bl      calc_input
calc_click_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

calc_key:                           // w0=tecla -> w0=1 consumiu
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #'0'
    b.lt    1f
    cmp     w19, #'9'
    b.le    2f
1:  cmp     w19, #'+'
    b.eq    2f
    cmp     w19, #'-'
    b.eq    2f
    cmp     w19, #'*'
    b.eq    2f
    cmp     w19, #'/'
    b.eq    2f
    cmp     w19, #'='
    b.eq    2f
    cmp     w19, #13
    b.eq    2f
    cmp     w19, #'C'
    b.eq    2f
    cmp     w19, #'c'
    b.eq    2f
    cmp     w19, #8
    b.eq    2f
    cmp     w19, #127
    b.ne    3f
    mov     w19, #8
2:  mov     w0, w19
    bl      calc_input
    mov     w0, #APP_CALC
    bl      app_redraw
    mov     w0, #1
    b       9f
3:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// RELOGIO
// Janela 120,90 420x480. Hora base 20:36:00 + uptime, ajustavel
// com botoes +1h/+1m (offset em segundos). Analogico + digital.
// ============================================================
.equ CLK_X, 120
.equ CLK_Y, 90
.equ CLK_CX, 330                    // CLK_X+210
.equ CLK_CY, 290                    // CLK_Y+200
.equ CLK_R, 150

// clock_now: -> w0=hora w1=min w2=seg
clock_now:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      uptime_seconds
    ldr     x1, =clock_offset
    ldr     x1, [x1]
    add     x0, x0, x1
    ldr     x1, =86400
    udiv    x2, x0, x1
    msub    x0, x2, x1, x0          // segundos do dia
    mov     x1, #3600
    udiv    x19, x0, x1             // hora
    msub    x0, x19, x1, x0
    mov     x1, #60
    udiv    x20, x0, x1             // minuto
    msub    x2, x20, x1, x0         // segundo
    mov     w0, w19
    mov     w1, w20
    // w2 ja e segundo
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// draw_line: w0=x0 w1=y0 w2=x1 w3=y1 w4=cor
// AA estilo Wu simplificado: por passo, pixel central cheio
// (2x2) + vizinhos perpendiculares misturados (blend 110),
// o que suaviza diagonais (ponteiros, icones, cubo 3D).
draw_line:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #96]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    sub     w24, w21, w19
    cmp     w24, #0
    b.ge    1f
    neg     w24, w24
1:  sub     w25, w22, w20
    cmp     w25, #0
    b.ge    2f
    neg     w25, w25
2:  cmp     w24, w25
    b.ge    3f
    mov     w24, w25
3:  // perpendicular dominante: se |dx|>|dy| halo em y, senao x
    sub     w0, w21, w19
    cmp     w0, #0
    b.ge    1f
    neg     w0, w0
1:  sub     w1, w22, w20
    cmp     w1, #0
    b.ge    1f
    neg     w1, w1
1:  cmp     w0, w1
    cset    w28, gt                 // 1 = linha mais horizontal
    cbz     w24, 9f
    mov     w26, #0
line_loop:
    cmp     w26, w24
    b.gt    9f
    sub     w0, w21, w19
    mul     w0, w0, w26
    sdiv    w0, w0, w24
    add     w27, w19, w0            // x
    sub     w1, w22, w20
    mul     w1, w1, w26
    sdiv    w1, w1, w24
    add     w1, w20, w1             // y em w1, guardar:
    str     w1, [sp, #88]
    // espessura global (0=2): escala no SSAA dos icones
    ldr     x0, =line_thickness
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    3f
    mov     w0, #2
3:  str     w0, [sp, #92]
    mov     w0, w27
    ldr     w2, [sp, #92]
    mov     w3, w2
    mov     w4, w23
    bl      fill_rect
    // halo AA dos dois lados
    ldr     w1, [sp, #88]
    cbz     w28, 1f
    mov     w0, w27
    sub     w1, w1, #1
    mov     w2, w23
    mov     w3, #110
    bl      blend_pixel
    ldr     w1, [sp, #88]
    mov     w0, w27
    ldr     w2, [sp, #92]
    add     w1, w1, w2
    mov     w2, w23
    mov     w3, #110
    bl      blend_pixel
    b       2f
1:  sub     w0, w27, #1
    mov     w2, w23
    mov     w3, #110
    bl      blend_pixel
    ldr     w1, [sp, #88]
    ldr     w2, [sp, #92]
    add     w0, w27, w2
    mov     w2, w23
    mov     w3, #110
    bl      blend_pixel
2:  add     w26, w26, #1
    b       line_loop
9:  ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// hand_endpoint: w0=passo 0..59, w1=comprimento -> w0=x w1=y
hand_endpoint:
    ldr     x2, =trig60
    add     x2, x2, w0, uxtw #2
    ldrsh   w3, [x2]                // sin*256
    ldrsh   w4, [x2, #2]            // cos*256
    mul     w3, w3, w1
    asr     w3, w3, #8
    add     w0, w3, #CLK_CX
    mul     w4, w4, w1
    asr     w4, w4, #8
    mov     w1, #CLK_CY
    sub     w1, w1, w4
    ret

clockapp_draw:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    sub     sp, sp, #32
    // mostrador: sombra, aro petroleo, papel, anel interior
    mov     w0, #(CLK_CX+4)
    mov     w1, #(CLK_CY+6)
    mov     w2, #152
    ldr     w3, =COL_BTN_SHADOW
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #152
    ldr     w3, =COL_TEAL
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #144
    ldr     w3, =COL_PAPER
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #138
    ldr     w3, =COL_LIGHT
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #134
    ldr     w3, =COL_PAPER
    bl      fill_circle
    // marcas dos minutos/horas
    mov     w19, #0
1:  cmp     w19, #60
    b.ge    2f
    mov     w0, w19
    mov     w1, #128
    bl      hand_endpoint
    mov     w4, #5
    udiv    w5, w19, w4
    msub    w5, w5, w4, w19
    cbnz    w5, 3f
    mov     w2, #8
    mov     w3, #8
    sub     w0, w0, #2
    sub     w1, w1, #2
    ldr     w4, =COL_INK
    b       4f
3:  mov     w2, #3
    mov     w3, #3
    ldr     w4, =COL_GREY
4:  bl      fill_rect
    add     w19, w19, #1
    b       1b
2:  // numeros 12/3/6/9
    mov     w0, #(CLK_CX-8)
    mov     w1, #(CLK_CY-124)
    ldr     x2, =str_clk_12
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    mov     w0, #(CLK_CX+112)
    mov     w1, #(CLK_CY-8)
    mov     w2, #'3'
    ldr     w3, =COL_MUTED
    bl      draw_char_t
    mov     w0, #(CLK_CX-4)
    mov     w1, #(CLK_CY+108)
    mov     w2, #'6'
    ldr     w3, =COL_MUTED
    bl      draw_char_t
    mov     w0, #(CLK_CX-120)
    mov     w1, #(CLK_CY-8)
    mov     w2, #'9'
    ldr     w3, =COL_MUTED
    bl      draw_char_t
    bl      clock_now               // w0 h w1 m w2 s
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    // ponteiro das horas: passo = (h%12)*5 + m/12
    mov     w0, #12
    udiv    w1, w19, w0
    msub    w0, w1, w0, w19
    mov     w1, #5
    mul     w0, w0, w1
    mov     w1, #12
    udiv    w1, w20, w1
    add     w0, w0, w1
    mov     w1, #82
    bl      hand_endpoint
    mov     w2, w0
    mov     w3, w1
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    ldr     w4, =COL_INK
    bl      draw_line
    // minutos
    mov     w0, w20
    mov     w1, #118
    bl      hand_endpoint
    mov     w2, w0
    mov     w3, w1
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    ldr     w4, =COL_TEAL_L
    bl      draw_line
    // segundos com contrapeso
    add     w0, w21, #30
    cmp     w0, #60
    b.lt    5f
    sub     w0, w0, #60
5:  mov     w1, #26
    bl      hand_endpoint
    mov     w2, w0
    mov     w3, w1
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    ldr     w4, =COL_RED
    bl      draw_line
    mov     w0, w21
    mov     w1, #130
    bl      hand_endpoint
    mov     w2, w0
    mov     w3, w1
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    ldr     w4, =COL_RED
    bl      draw_line
    // centro ambar
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #8
    ldr     w3, =COL_AMBER
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #3
    ldr     w3, =COL_INK
    bl      fill_circle
    // digital HH:MM:SS em capsula escura, escala 2
    mov     x22, sp
    mov     w0, w19
    mov     x1, x22
    bl      fmt_2digit
    mov     w0, #':'
    strb    w0, [x22, #2]
    mov     w0, w20
    add     x1, x22, #3
    bl      fmt_2digit
    mov     w0, #':'
    strb    w0, [x22, #5]
    mov     w0, w21
    add     x1, x22, #6
    bl      fmt_2digit
    strb    wzr, [x22, #8]
    mov     w0, #(CLK_X+142)
    mov     w1, #(CLK_Y+361)
    mov     w2, #140
    mov     w3, #32
    mov     w4, #16
    ldr     w5, =COL_BTN_SHADOW
    bl      fill_rounded_rect
    mov     w0, #(CLK_X+140)
    mov     w1, #(CLK_Y+358)
    mov     w2, #140
    mov     w3, #32
    mov     w4, #16
    ldr     w5, =COL_PANEL
    bl      fill_rounded_rect
    mov     w0, #(CLK_X+146)
    mov     w1, #(CLK_Y+358)
    mov     x2, x22
    ldr     w3, =GUI_WHITE
    mov     w4, #2
    bl      draw_text_s
    // botoes +1h +1m
    mov     w0, #(CLK_X+90)
    mov     w1, #(CLK_Y+398)
    mov     w2, #100
    mov     w3, #34
    ldr     x4, =str_clk_h
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, #11
    bl      draw_button2
    mov     w0, #(CLK_X+230)
    mov     w1, #(CLK_Y+398)
    mov     w2, #100
    mov     w3, #34
    ldr     x4, =str_clk_m
    mov     w5, #BTN_ACCENT
    mov     w6, #BTN_AUTO
    mov     w7, #11
    bl      draw_button2
    add     sp, sp, #32
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fmt_2digit: w0=0..99, x1=buffer (escreve 2 chars, sem zero)
fmt_2digit:
    mov     w2, #10
    udiv    w3, w0, w2
    msub    w4, w3, w2, w0
    add     w3, w3, #'0'
    strb    w3, [x1]
    add     w4, w4, #'0'
    strb    w4, [x1, #1]
    ret

clock_click:                        // w0=lx w1=ly
    cmp     w1, #400
    b.lt    9f
    cmp     w1, #430
    b.ge    9f
    cmp     w0, #90
    b.lt    9f
    cmp     w0, #190
    b.lt    1f
    cmp     w0, #230
    b.lt    9f
    cmp     w0, #330
    b.ge    9f
    mov     x0, #60
    b       2f
1:  mov     x0, #3600
2:  ldr     x1, =clock_offset
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
9:  ret

clock_key:                          // w0=tecla -> w0=1 consumiu
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    cmp     w0, #'h'
    b.eq    1f
    cmp     w0, #'H'
    b.eq    1f
    cmp     w0, #'m'
    b.eq    2f
    cmp     w0, #'M'
    b.eq    2f
    mov     w0, #0
    b       9f
1:  mov     x0, #3600
    b       3f
2:  mov     x0, #60
3:  ldr     x1, =clock_offset
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
    mov     w0, #APP_CLOCK
    bl      app_redraw
    mov     w0, #1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// MINESWEEPER 9x9, 10 minas
// Janela 260,40 460x560. Grelha: origem local (50,84), celula 40.
// Clique esquerdo revela, direito ou tecla f marca bandeira,
// n ou botao = novo jogo. Primeira casa nunca e mina.
// ============================================================
.equ MN_X, 260
.equ MN_Y, 40
.equ MN_GX, 50                      // local
.equ MN_GY, 84
.equ MN_CELL, 40
.equ MN_N, 9
.equ MN_MINES, 10

mines_new_game:
    ldr     x0, =mines_mine
    mov     w1, #0
1:  cmp     w1, #81
    b.ge    2f
    strb    wzr, [x0, x1]
    ldr     x2, =mines_rev
    strb    wzr, [x2, x1]
    ldr     x2, =mines_flag
    strb    wzr, [x2, x1]
    add     w1, w1, #1
    b       1b
2:  ldr     x0, =mines_state
    str     wzr, [x0]               // 0 a jogar, 1 ganhou, 2 perdeu
    ldr     x0, =mines_placed
    str     wzr, [x0]
    ldr     x0, =mines_revealed
    str     wzr, [x0]
    ldr     x0, =mines_flags
    str     wzr, [x0]
    ldr     x0, =mines_started
    mov     w1, #1
    str     w1, [x0]
    ldr     x0, =mines_start_sec
    str     xzr, [x0]
    ret

// mines_rng: -> x0 pseudo-aleatorio (xorshift sobre timer)
mines_rng:
    ldr     x0, =mines_seed
    ldr     x1, [x0]
    cbnz    x1, 1f
    mrs     x1, cntpct_el0
    orr     x1, x1, #1
1:  lsl     x2, x1, #13
    eor     x1, x1, x2
    lsr     x2, x1, #7
    eor     x1, x1, x2
    lsl     x2, x1, #17
    eor     x1, x1, x2
    str     x1, [x0]
    mov     x0, x1
    ret

// mines_place: w0=indice seguro (primeiro clique)
mines_place:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, #0                 // colocadas
1:  cmp     w20, #MN_MINES
    b.ge    9f
    bl      mines_rng
    mov     x1, #81
    udiv    x2, x0, x1
    msub    w21, w2, w1, w0         // candidato 0..80 (w)
    // nao na casa clicada nem vizinhas
    mov     w0, w21
    mov     w1, w19
    bl      mines_adjacent_or_same
    cbnz    w0, 1b
    ldr     x0, =mines_mine
    ldrb    w1, [x0, x21]
    cbnz    w1, 1b
    mov     w1, #1
    strb    w1, [x0, x21]
    add     w20, w20, #1
    b       1b
9:  ldr     x0, =mines_placed
    mov     w1, #1
    str     w1, [x0]
    bl      uptime_seconds
    ldr     x1, =mines_start_sec
    str     x0, [x1]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mines_adjacent_or_same: w0=a w1=b -> w0=1 se vizinhas ou iguais
mines_adjacent_or_same:
    mov     w2, #9
    udiv    w3, w0, w2              // ay
    msub    w4, w3, w2, w0          // ax
    udiv    w5, w1, w2              // by
    msub    w6, w5, w2, w1          // bx
    sub     w3, w3, w5
    cmp     w3, #0
    b.ge    1f
    neg     w3, w3
1:  cmp     w3, #1
    b.gt    2f
    sub     w4, w4, w6
    cmp     w4, #0
    b.ge    3f
    neg     w4, w4
3:  cmp     w4, #1
    b.gt    2f
    mov     w0, #1
    ret
2:  mov     w0, #0
    ret

// mines_count: w0=indice -> w0=minas vizinhas
mines_count:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w2, #9
    udiv    w20, w19, w2            // y
    msub    w21, w20, w2, w19       // x
    mov     w22, #0                 // total
    mov     w23, #-1                // dy
1:  cmp     w23, #1
    b.gt    9f
    mov     w24, #-1                // dx
2:  cmp     w24, #1
    b.gt    3f
    add     w0, w21, w24
    add     w1, w20, w23
    cmp     w0, #0
    b.lt    4f
    cmp     w0, #9
    b.ge    4f
    cmp     w1, #0
    b.lt    4f
    cmp     w1, #9
    b.ge    4f
    mov     w2, #9
    mul     w1, w1, w2
    add     w1, w1, w0
    ldr     x0, =mines_mine
    ldrb    w0, [x0, x1]
    add     w22, w22, w0
4:  add     w24, w24, #1
    b       2b
3:  add     w23, w23, #1
    b       1b
9:  mov     w0, w22
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mines_reveal: w0=indice (flood-fill iterativo)
mines_reveal:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    ldr     x1, =mines_stack
    strb    w0, [x1]
    mov     w19, #1                 // tamanho da pilha
mines_rev_loop:
    cbz     w19, mines_rev_done
    sub     w19, w19, #1
    ldr     x1, =mines_stack
    ldrb    w20, [x1, x19]          // indice
    ldr     x1, =mines_rev
    ldrb    w0, [x1, x20]
    cbnz    w0, mines_rev_loop
    ldr     x1, =mines_flag
    ldrb    w0, [x1, x20]
    cbnz    w0, mines_rev_loop
    ldr     x1, =mines_rev
    mov     w0, #1
    strb    w0, [x1, x20]
    ldr     x1, =mines_revealed
    ldr     w0, [x1]
    add     w0, w0, #1
    str     w0, [x1]
    mov     w0, w20
    bl      mines_count
    cbnz    w0, mines_rev_loop      // numero: nao expande
    // expandir vizinhos
    mov     w2, #9
    udiv    w21, w20, w2            // y
    msub    w22, w21, w2, w20       // x
    mov     w23, #-1
1:  cmp     w23, #1
    b.gt    mines_rev_loop
    mov     w24, #-1
2:  cmp     w24, #1
    b.gt    3f
    add     w0, w22, w24
    add     w1, w21, w23
    cmp     w0, #0
    b.lt    4f
    cmp     w0, #9
    b.ge    4f
    cmp     w1, #0
    b.lt    4f
    cmp     w1, #9
    b.ge    4f
    mov     w2, #9
    mul     w1, w1, w2
    add     w1, w1, w0
    ldr     x0, =mines_rev
    ldrb    w0, [x0, x1]
    cbnz    w0, 4f
    cmp     w19, #200
    b.ge    4f
    ldr     x0, =mines_stack
    strb    w1, [x0, x19]
    add     w19, w19, #1
4:  add     w24, w24, #1
    b       2b
3:  add     w23, w23, #1
    b       1b
mines_rev_done:
    // vitoria? 81-10=71 reveladas
    ldr     x0, =mines_revealed
    ldr     w0, [x0]
    cmp     w0, #71
    b.lt    9f
    ldr     x0, =mines_state
    mov     w1, #1
    str     w1, [x0]
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

mines_click:                        // w0=lx w1=ly w2=direito
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    // botao novo jogo
    cmp     w20, #36
    b.lt    mines_click_done
    cmp     w20, #64
    b.ge    mines_click_grid
    cmp     w19, #50
    b.lt    mines_click_done
    cmp     w19, #190
    b.ge    mines_click_done
    bl      mines_new_game
    b       mines_click_done
mines_click_grid:
    sub     w0, w19, #MN_GX
    cmp     w0, #0
    b.lt    mines_click_done
    sub     w1, w20, #MN_GY
    cmp     w1, #0
    b.lt    mines_click_done
    mov     w2, #MN_CELL
    udiv    w22, w0, w2             // coluna
    udiv    w0, w1, w2              // linha
    cmp     w22, #9
    b.ge    mines_click_done
    cmp     w0, #9
    b.ge    mines_click_done
    mov     w1, #9
    mul     w0, w0, w1
    add     w22, w0, w22            // indice
    ldr     x0, =mines_state
    ldr     w0, [x0]
    cbnz    w0, mines_click_done    // jogo acabado
    cbnz    w21, mines_do_flag
    // revelar
    ldr     x0, =mines_flag
    ldrb    w0, [x0, x22]
    cbnz    w0, mines_click_done
    ldr     x0, =mines_rev
    ldrb    w0, [x0, x22]
    cbnz    w0, mines_click_done
    ldr     x0, =mines_placed
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, w22
    bl      mines_place
1:  ldr     x0, =mines_mine
    ldrb    w0, [x0, x22]
    cbz     w0, 2f
    // pisou mina: revelar todas e perder
    ldr     x0, =mines_state
    mov     w1, #2
    str     w1, [x0]
    ldr     x0, =mines_rev
    mov     w1, #1
    strb    w1, [x0, x22]
    b       mines_click_done
2:  mov     w0, w22
    bl      mines_reveal
    b       mines_click_done
mines_do_flag:
    ldr     x0, =mines_rev
    ldrb    w0, [x0, x22]
    cbnz    w0, mines_click_done
    ldr     x0, =mines_flag
    ldrb    w1, [x0, x22]
    eor     w1, w1, #1
    strb    w1, [x0, x22]
    ldr     x0, =mines_flags
    ldr     w2, [x0]
    cbz     w1, 1f
    add     w2, w2, #1
    b       2f
1:  sub     w2, w2, #1
2:  str     w2, [x0]
mines_click_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mines_flag_at_cursor:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #APP_MINES
    bl      app_geom
    mov     w19, w0
    mov     w20, w1
    // descontar centragem do conteudo
    sub     w2, w2, #460
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  lsr     w2, w2, #1
    add     w19, w19, w2
    sub     w3, w3, #560
    cmp     w3, #0
    b.ge    1f
    mov     w3, #0
1:  lsr     w3, w3, #1
    add     w20, w20, w3
    ldr     x0, =mouse_x
    ldr     w0, [x0]
    sub     w0, w0, w19
    ldr     x1, =mouse_y
    ldr     w1, [x1]
    sub     w1, w1, w20
    mov     w2, #1
    bl      mines_click
    mov     w0, #APP_MINES
    bl      app_redraw
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// draw_flag: w0=x w1=y da casa (38x38) - bandeira coral desenhada
draw_flag:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    add     w0, w19, #17
    add     w1, w20, #8
    mov     w2, #3
    mov     w3, #22
    ldr     w4, =COL_INK
    bl      fill_rect
    add     w0, w19, #20
    add     w1, w20, #8
    mov     w2, #12
    mov     w3, #4
    ldr     w4, =COL_RED
    bl      fill_rect
    add     w0, w19, #20
    add     w1, w20, #12
    mov     w2, #9
    mov     w3, #4
    ldr     w4, =COL_RED
    bl      fill_rect
    add     w0, w19, #20
    add     w1, w20, #16
    mov     w2, #6
    mov     w3, #3
    ldr     w4, =COL_RED
    bl      fill_rect
    add     w0, w19, #12
    add     w1, w20, #30
    mov     w2, #14
    mov     w3, #3
    ldr     w4, =COL_INK
    bl      fill_rect
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// draw_mine: w0=x w1=y da casa (38x38) - bomba desenhada
draw_mine:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    add     w21, w19, #19           // cx
    add     w22, w20, #19           // cy
    sub     w0, w21, #12
    mov     w1, w22
    add     w2, w21, #12
    mov     w3, w22
    ldr     w4, =GUI_BLACK
    bl      draw_line
    mov     w0, w21
    sub     w1, w22, #12
    mov     w2, w21
    add     w3, w22, #12
    ldr     w4, =GUI_BLACK
    bl      draw_line
    sub     w0, w21, #9
    sub     w1, w22, #9
    add     w2, w21, #9
    add     w3, w22, #9
    ldr     w4, =GUI_BLACK
    bl      draw_line
    sub     w0, w21, #9
    add     w1, w22, #9
    add     w2, w21, #9
    sub     w3, w22, #9
    ldr     w4, =GUI_BLACK
    bl      draw_line
    mov     w0, w21
    mov     w1, w22
    mov     w2, #10
    ldr     w3, =GUI_BLACK
    bl      fill_circle
    sub     w0, w21, #4
    sub     w1, w22, #4
    mov     w2, #2
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

mines_draw:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // botao novo jogo + estado + contador em capsula
    mov     w0, #(MN_X+50)
    mov     w1, #(MN_Y+34)
    mov     w2, #140
    mov     w3, #32
    ldr     x4, =str_mn_novo
    mov     w5, #BTN_ACCENT
    mov     w6, #BTN_AUTO
    mov     w7, #3
    bl      draw_button2
    ldr     x0, =mines_state
    ldr     w19, [x0]
    cmp     w19, #1
    b.eq    1f
    cmp     w19, #2
    b.eq    2f
    ldr     x2, =str_mn_jogar
    ldr     w24, =COL_TEAL_L
    b       3f
1:  ldr     x2, =str_mn_ganhou
    ldr     w24, =COL_GREEN
    b       3f
2:  ldr     x2, =str_mn_perdeu
    ldr     w24, =COL_RED
3:  mov     w0, #(MN_X+210)
    mov     w1, #(MN_Y+42)
    mov     w3, w24
    bl      draw_text_t
    mov     w0, #(MN_X+211)
    mov     w1, #(MN_Y+42)
    mov     w3, w24
    bl      draw_text_t
    mov     w0, #(MN_X+338)
    mov     w1, #(MN_Y+36)
    mov     w2, #80
    mov     w3, #28
    mov     w4, #14
    ldr     w5, =COL_PANEL
    bl      fill_rounded_rect
    mov     w0, #(MN_X+346)
    mov     w1, #(MN_Y+42)
    ldr     x2, =str_mn_minas
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    ldr     x0, =mines_flags
    ldr     w2, [x0]
    mov     w0, #10
    sub     w2, w0, w2
    mov     w0, #(MN_X+402)
    mov     w1, #(MN_Y+42)
    ldr     w3, =COL_AMBER_L
    bl      draw_dec_t
    // painel da grelha
    mov     w0, #(MN_X+46)
    mov     w1, #(MN_Y+81)
    mov     w2, #372
    mov     w3, #372
    mov     w4, #12
    ldr     w5, =COL_BTN_SHADOW
    bl      fill_rounded_rect
    mov     w0, #(MN_X+44)
    mov     w1, #(MN_Y+78)
    mov     w2, #372
    mov     w3, #372
    mov     w4, #12
    ldr     w5, =0x00DCD2BC
    bl      fill_rounded_rect
    // grelha
    mov     w19, #0                 // indice
mines_cell_loop:
    cmp     w19, #81
    b.ge    mines_draw_done
    mov     w2, #9
    udiv    w20, w19, w2            // linha
    msub    w21, w20, w2, w19       // coluna
    mov     w0, #MN_CELL
    mul     w22, w21, w0
    add     w22, w22, #(MN_X+MN_GX) // x celula
    mul     w23, w20, w0
    add     w23, w23, #(MN_Y+MN_GY) // y celula
    ldr     x0, =mines_rev
    ldrb    w24, [x0, x19]
    ldr     x0, =mines_mine
    ldrb    w25, [x0, x19]
    ldr     x0, =mines_state
    ldr     w26, [x0]
    // face da casa
    cbnz    w24, 1f
    cmp     w26, #2
    b.ne    2f
    cbz     w25, 2f
    b       mines_face_mine          // mina exposta ao perder
2:  // nao revelada: squircle petroleo em gradiente + brilho
    mov     w0, w22
    mov     w1, w23
    mov     w2, #(MN_CELL-2)
    mov     w3, #(MN_CELL-2)
    mov     w4, #8
    ldr     w5, =0x0035A4BC
    ldr     w6, =COL_TEAL
    bl      gradient_squircle_rect
    add     w0, w22, #3
    add     w1, w23, #2
    mov     w2, #32
    mov     w3, #10
    mov     w4, #5
    ldr     w5, =GUI_WHITE
    mov     w6, #42
    bl      blend_squircle_rect
    b       mines_content
1:  cbz     w25, 4f
mines_face_mine:
    mov     w0, w22
    mov     w1, w23
    mov     w2, #(MN_CELL-2)
    mov     w3, #(MN_CELL-2)
    mov     w4, #8
    ldr     w5, =0x00E87A64
    ldr     w6, =COL_RED
    bl      gradient_squircle_rect
    b       mines_content
4:  // revelada sem mina: papel quente afundado
    mov     w0, w22
    mov     w1, w23
    mov     w2, #(MN_CELL-2)
    mov     w3, #(MN_CELL-2)
    mov     w4, #8
    ldr     w5, =COL_BTN_EDGE
    bl      fill_squircle_rect
    add     w0, w22, #1
    add     w1, w23, #1
    mov     w2, #(MN_CELL-4)
    mov     w3, #(MN_CELL-4)
    mov     w4, #7
    ldr     w5, =0x00F7F2E6
    ldr     w6, =0x00EFE9DA
    bl      gradient_squircle_rect
mines_content:
    ldr     x0, =mines_flag
    ldrb    w0, [x0, x19]
    cbz     w0, 5f
    cbnz    w24, 5f
    mov     w0, w22
    mov     w1, w23
    bl      draw_flag
    b       mines_cell_next
5:  // mina visivel: revelada ou exposta ao perder
    cbz     w25, 6f
    cbnz    w24, 7f
    cmp     w26, #2
    b.ne    mines_cell_next
7:  mov     w0, w22
    mov     w1, w23
    bl      draw_mine
    b       mines_cell_next
6:  cbz     w24, mines_cell_next
    mov     w0, w19
    bl      mines_count
    cbz     w0, mines_cell_next
    mov     w24, w0                 // numero
    add     w2, w0, #'0'
    add     w0, w22, #11
    add     w1, w23, #3
    ldr     x3, =mine_num_colors
    sub     w4, w24, #1
    ldr     w3, [x3, w4, uxtw #2]
    mov     w4, #2
    bl      draw_char_s
mines_cell_next:
    add     w19, w19, #1
    b       mines_cell_loop
mines_draw_done:
    mov     w0, #(MN_X+50)
    mov     w1, #(MN_Y+464)
    ldr     x2, =str_mn_ajuda
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    mov     w0, #(MN_X+50)
    mov     w1, #(MN_Y+488)
    ldr     x2, =str_mn_ajuda2
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret
trig60:  // (sin,cos)*256 para 0..59 passos de 6 graus
    .hword 0, 256
    .hword 27, 255
    .hword 53, 250
    .hword 79, 243
    .hword 104, 234
    .hword 128, 222
    .hword 150, 207
    .hword 171, 190
    .hword 190, 171
    .hword 207, 150
    .hword 222, 128
    .hword 234, 104
    .hword 243, 79
    .hword 250, 53
    .hword 255, 27
    .hword 256, 0
    .hword 255, -27
    .hword 250, -53
    .hword 243, -79
    .hword 234, -104
    .hword 222, -128
    .hword 207, -150
    .hword 190, -171
    .hword 171, -190
    .hword 150, -207
    .hword 128, -222
    .hword 104, -234
    .hword 79, -243
    .hword 53, -250
    .hword 27, -255
    .hword 0, -256
    .hword -27, -255
    .hword -53, -250
    .hword -79, -243
    .hword -104, -234
    .hword -128, -222
    .hword -150, -207
    .hword -171, -190
    .hword -190, -171
    .hword -207, -150
    .hword -222, -128
    .hword -234, -104
    .hword -243, -79
    .hword -250, -53
    .hword -255, -27
    .hword -256, 0
    .hword -255, 27
    .hword -250, 53
    .hword -243, 79
    .hword -234, 104
    .hword -222, 128
    .hword -207, 150
    .hword -190, 171
    .hword -171, 190
    .hword -150, 207
    .hword -128, 222
    .hword -104, 234
    .hword -79, 243
    .hword -53, 250
    .hword -27, 255

// ---------- dados das apps ----------
.section .rodata,"a",@progbits
.align 3
app_geoms:      // x,y,w,h iniciais
    .word 60, 60, 460, 300          // 0 Terminal
    .word 560, 140, 380, 260        // 1 Sobre
    .word 90, 50, 700, 520          // 2 Editor
    .word 180, 60, 560, 480         // 3 Calendario
    .word 620, 80, 320, 460         // 4 Calculadora
    .word 120, 90, 420, 480         // 5 Relogio
    .word 260, 40, 460, 560         // 6 Minesweeper
    .word 240, 70, 560, 480         // 7 Monitor
    .word 200, 80, 620, 460         // 8 MIDI
    .word 140, 60, 720, 520         // 9 Imagens
    .word 260, 90, 520, 440         // 10 Musica
    .word 120, 60, 760, 540         // 11 Email
    .word 300, 70, 460, 520         // 12 Mensagens
    .word 160, 70, 700, 500         // 13 Video
    .word 240, 90, 560, 420         // 14 Audio
    .word 100, 50, 800, 560         // 15 Folha
    .word 140, 60, 740, 520         // 16 Slides
    .word 300, 80, 440, 460         // 17 3D
    .word 150, 60, 720, 520         // 18 Ficheiros
    .word 260, 90, 560, 460         // 19 Lixeira
    .word 130, 50, 760, 540         // 20 Configuracoes
    .word 260, 90, 496, 424         // 21 .pia (desc manda ao abrir)
app_mins:       // largura,altura minimas por app
    .word 340, 240                  // Terminal
    .word 320, 220                  // Sobre
    .word 480, 360                  // Editor
    .word 440, 400                  // Calendario
    .word 300, 420                  // Calculadora
    .word 340, 400                  // Relogio
    .word 440, 520                  // Minesweeper
    .word 420, 380                  // Monitor
    .word 420, 320                  // MIDI
    .word 420, 340                  // Imagens
    .word 380, 320                  // Musica
    .word 480, 360                  // Email
    .word 340, 380                  // Mensagens
    .word 440, 340                  // Video
    .word 420, 320                  // Audio
    .word 520, 380                  // Folha
    .word 480, 360                  // Slides
    .word 320, 340                  // 3D
    .word 480, 360                  // Ficheiros
    .word 420, 320                  // Lixeira
    .word 620, 440                  // Configuracoes
    .word 256, 204                  // .pia (desc manda ao abrir)
app_colors:         // cor escura de cada app (titulo/icone)
    .word 0x000E4A5A, 0x006B5A7A, 0x001E7A4F, 0x007A3E6E
    .word 0x00C05A1E, 0x0020508A, 0x00A93424, 0x00145A5E
    .word 0x005A2E7A, 0x001E6E7A, 0x00A32E5E, 0x0020508A
    .word 0x001E7A4F, 0x007A1E2E, 0x00C05A1E, 0x001E7A4F
    .word 0x00B96A1E, 0x002E3A7A, 0x002E6E8E, 0x005A5A5A
    .word 0x00334A52, 0x007A3E1E
app_colors_light:   // cor clara (topo do gradiente/brilho)
    .word 0x001B7A8C, 0x008E7AA3, 0x0035A468, 0x00A35C93
    .word 0x00E88B3A, 0x003A74B8, 0x00D94F3D, 0x002E8A8E
    .word 0x008E5AA3, 0x0035A4BC, 0x00D95E8E, 0x003A74B8
    .word 0x0035A468, 0x00A35E6E, 0x00E88B3A, 0x0035A468
    .word 0x00E8A83A, 0x005E6EA3, 0x005E9EB8, 0x008A8A8A
    .word 0x005F7A8A, 0x00E88B3A
app_titles:
    .quad gui_str_win1, gui_str_win2, str_app_editor, str_app_cal
    .quad str_app_calc, str_app_clock, str_app_mines
    .quad str_app_monitor, str_app_midi, str_app_images
    .quad str_app_music, str_app_email, str_app_msgs
    .quad str_app_video, str_app_audio, str_app_sheet
    .quad str_app_slides, str_app_3d
    .quad str_app_files, str_app_trash, str_app_settings
    .quad str_app_pia
app_short:
    .quad str_short_term, str_short_about, str_short_editor
    .quad str_short_cal, str_short_calc, str_short_clock
    .quad str_short_mines, str_short_monitor, str_short_midi
    .quad str_short_images, str_short_music, str_short_email
    .quad str_short_msgs, str_short_video, str_short_audio
    .quad str_short_sheet, str_short_slides, str_short_3d
    .quad str_short_files, str_short_trash, str_short_settings
    .quad str_short_pia
glyph_wave_h:   .byte 10,18,26,32,24,16,12
str_app_editor: .asciz "Editor de Texto"
str_app_cal:    .asciz "Calend\341rio"
str_app_calc:   .asciz "Calculadora"
str_app_clock:  .asciz "Rel\363gio"
str_app_mines:  .asciz "Campo Minado"
str_app_monitor:.asciz "Monitor de Recursos"
str_app_midi:   .asciz "MIDI"
str_app_images: .asciz "Imagens"
str_app_music:  .asciz "M\372sica"
str_app_email:  .asciz "E-mail"
str_app_msgs:   .asciz "Mensagens"
str_app_video:  .asciz "V\355deo"
str_app_audio:  .asciz "\301udio"
str_app_sheet:  .asciz "Planilha"
str_app_slides: .asciz "Apresenta\347\365es"
str_app_3d:     .asciz "3D"
str_app_files:  .asciz "Gerenciador de arquivos"
str_app_trash:  .asciz "Lixeira"
str_app_settings: .asciz "Configura\347\365es"
str_app_pia:    .asciz "Aplicativo .pia"
str_short_term:   .asciz "Terminal"
str_short_about:  .asciz "Sobre"
str_short_editor: .asciz "Editor"
str_short_cal:    .asciz "Calend."
str_short_calc:   .asciz "Calc."
str_short_clock:  .asciz "Rel\363gio"
str_short_mines:  .asciz "Minas"
str_short_monitor:.asciz "Monitor"
str_short_midi:   .asciz "MIDI"
str_short_images: .asciz "Imagens"
str_short_music:  .asciz "M\372sica"
str_short_email:  .asciz "E-mail"
str_short_msgs:   .asciz "Mensagens"
str_short_video:  .asciz "V\355deo"
str_short_audio:  .asciz "\301udio"
str_short_sheet:  .asciz "Planilha"
str_short_slides: .asciz "Slides"
str_short_3d:     .asciz "3D"
str_short_files:  .asciz "Arquivos"
str_short_trash:  .asciz "Lixeira"
str_short_settings: .asciz "Configura\347\365es"
str_short_pia:  .asciz "App .pia"
str_glyph_eq: .asciz "="
str_glyph_fx: .asciz "fx"
str_glyph_term:   .asciz ">_"
str_launchpad:    .asciz "Apps"
str_launchpad_title: .asciz "Apps"
str_launchpad_hint:  .asciz "Clique abre - dir./f fixa no dock - .pia instalados no fim"
str_pin_on:  .asciz "v"
str_pin_off: .asciz "+"
str_dock_cfg: .asciz "dock.cfg"
str_page_prev: .asciz "<"
str_page_next: .asciz ">"

term_lines:
    .quad tl1, tl2, tl3, tl4, tl5, 0
tl1: .asciz "PiOS-ASM v0.7 - GUI em assembly"
tl2: .asciz "Dock: dir./f fixa apps. l: gaveta de apps."
tl3: .asciz "m mover - r tamanho - z min - x max"
tl4: .asciz "Ctrl-T alt+tab - espaco: clique - Esc foco"
tl5: .asciz "q ou Ctrl-Q: sair para o shell"
about_lines:
    .quad al1, al2, al3, al4, 0
al1: .asciz "Raspberry Pi 3, AArch64, sem C."
al2: .asciz "21 apps: Arquivos, Lixeira, MIDI,"
al3: .asciz "Email, Video, Folha, Slides, 3D..."
al4: .asciz "SD/PiOSFS e USB: ver shell (help)."
str_term_prompt: .asciz "pios> _"
str_about_pi:    .asciz "Pi"
str_about_name:  .asciz "PiOS-ASM"
str_about_ver:   .asciz "v0.7 - 100% assembly"

str_abrir:      .asciz "Abrir"
str_guardar:    .asciz "Salvar"
str_bytes:      .asciz "Bytes:"
str_ed_hint:    .asciz "Esc solta o foco"

str_ed_default: .asciz "nota.txt"
str_ed_saved:   .asciz "Salvo"
str_ed_save_err:.asciz "Erro ao salvar (SD/PiOSFS?)"
str_ed_loaded:  .asciz "Arquivo aberto"
str_ed_load_err:.asciz "Sem arquivo (ou sem SD)"

month_days: .byte 31,28,31,30,31,30,31,31,30,31,30,31
.align 3
month_names:
    .quad mn1,mn2,mn3,mn4,mn5,mn6,mn7,mn8,mn9,mn10,mn11,mn12
mn1: .asciz "Janeiro"
mn2: .asciz "Fevereiro"
mn3: .asciz "Mar\347o"
mn4: .asciz "Abril"
mn5: .asciz "Maio"
mn6: .asciz "Junho"
mn7: .asciz "Julho"
mn8: .asciz "Agosto"
mn9: .asciz "Setembro"
mn10:.asciz "Outubro"
mn11:.asciz "Novembro"
mn12:.asciz "Dezembro"
weekday_names:
    .quad wd0,wd1,wd2,wd3,wd4,wd5,wd6
wd0: .asciz "Dom"
wd1: .asciz "Seg"
wd2: .asciz "Ter"
wd3: .asciz "Qua"
wd4: .asciz "Qui"
wd5: .asciz "Sex"
wd6: .asciz "S\341b"
str_cal_pp: .asciz "<<"
str_cal_p:  .asciz "<"
str_cal_n:  .asciz ">"
str_cal_nn: .asciz ">>"
str_cal_hoje: .asciz "Hoje"
str_cal_d1:   .asciz "Base +1d"
str_cal_m1:   .asciz "Base +1m"
str_cal_a1:   .asciz "Base +1a"
str_cal_nota: .asciz "Sem RTC: base 2026-12-31 + uptime. ,/. muda mes."

calc_keys: .ascii "789/456*123-C0=+"
.align 3
calc_labels:
    .quad ck7,ck8,ck9,ckdiv,ck4,ck5,ck6,ckmul
    .quad ck1,ck2,ck3,cksub,ckc,ck0,ckeq,ckadd
ck7:.asciz "7"
ck8:.asciz "8"
ck9:.asciz "9"
ckdiv:.asciz "/"
ck4:.asciz "4"
ck5:.asciz "5"
ck6:.asciz "6"
ckmul:.asciz "*"
ck1:.asciz "1"
ck2:.asciz "2"
ck3:.asciz "3"
cksub:.asciz "-"
ckc:.asciz "C"
ck0:.asciz "0"
ckeq:.asciz "="
ckadd:.asciz "+"
str_calc_resto: .asciz "resto"
str_calc_div0:  .asciz "Erro: divis\343o por zero"
str_calc_ovf:   .asciz "Erro: overflow"
str_calc_err:   .asciz "Erro"

str_clk_h: .asciz "+1 hora"
str_clk_12: .asciz "12"
str_clk_m: .asciz "+1 min"

str_mn_novo:   .asciz "Novo jogo"
str_mn_jogar:  .asciz "Jogando"
str_mn_ganhou: .asciz "Voce ganhou!"
str_mn_perdeu: .asciz "Boom! Voce perdeu"
str_mn_minas:  .asciz "Minas:"
str_mn_ajuda:  .asciz "Clique revela. Botao direito ou f: bandeira."
str_mn_ajuda2: .asciz "n: novo jogo. Primeira casa e segura."
mine_num_colors:  // 1..8
    .word 0x0020508A, 0x001E7A4F, 0x00D94F3D, 0x006B5A7A
    .word 0x00C05A1E, 0x0017708A, 0x0017323B, 0x005F747A

.section .data,"aw",@progbits
.align 3
ed_status_ptr:  .quad str_ed_init
str_ed_init:    .asciz "Arquivo: nota.txt"
calc_err_ptr:   .quad str_calc_err
icon_sc256:     .word 256
icon_req_tile:  .word 0
icon_req_glyph: .word 0
icon_req_dx:    .word 0
icon_req_dy:    .word 0
icon_req_top:   .word 0
icon_req_bottom: .word 0
cal_base_year:  .word 2026
cal_base_month: .word 12
cal_base_day:   .word 31
cal_view_year:  .word 2026
cal_view_month: .word 12
clock_offset:   .quad 20*3600+36*60

.section .bss,"aw",@nobits
.align 3
gui_focus:      .word 0
launchpad_open: .word 0
launchpad_page: .word 0
dock_hover:     .word 0
dock_n:         .word 0
dock_spacing:   .word 0
dock_start_cx:  .word 0
dock_x:         .word 0
dock_w:         .word 0
dock_sep_x:     .word 0
dock_clock_x:   .word 0
dock_sep2_x:    .word 0
dock_trash_cx:  .word 0
dock_fav_count: .word 0
dock_cfg_loaded: .word 0
dock_ids:       .space 32
dock_favorites: .space 32
dock_cfg_buf:   .space 256
app_open:       .space 32
app_order:      .space 32
win_min:        .space 32
win_max:        .space 32
.align 3
win_cur:        .space WIN_COUNT*16
win_saved:      .space WIN_COUNT*16
win_cur_id:     .word 0
win_cur_x:      .word 0
win_cur_y:      .word 0
win_cur_w:      .word 0
win_cur_h:      .word 0
win_content_x:  .word 0
win_content_y:  .word 0
win_content_w:  .word 0
win_content_h:  .word 0
win_focused:    .word 0
wm_mode:        .word 0
mouse_is_down:  .word 0
drag_active:    .word 0
drag_id:        .word 0
drag_mode:      .word 0
drag_dx:        .word 0
drag_dy:        .word 0
drag_start_w:   .word 0
drag_start_h:   .word 0
alttab_active:  .word 0
alttab_usb:     .word 0
alttab_sel:     .word 0
alttab_n:       .word 0
alttab_ids:     .space 32
ed_len:         .word 0
ed_cursor:      .word 0
ed_scroll:      .word 0
ed_click_line:  .word 0
ed_click_col:   .word 0
ed_buffer:      .space 8192
ed_filename:    .space 32
calc_acc:       .quad 0
calc_entry:     .quad 0
calc_rem:       .quad 0
calc_op:        .word 0
calc_entering:  .word 0
calc_error:     .word 0
calc_has_rem:   .word 0
mines_state:    .word 0
mines_placed:   .word 0
mines_started:  .word 0
mines_revealed: .word 0
mines_flags:    .word 0
mines_seed:     .quad 0
mines_start_sec:.quad 0
mines_mine:     .space 81
mines_rev:      .space 81
mines_flag:     .space 81
mines_stack:    .space 256

// ============================================================
// v0.6: gestor de janelas (arrastar/animacao/modos), alt+tab,
// tick periodico. Monitor e 3D a seguir.
// ============================================================
.section .text,"ax",@progbits

// wm_delay_ms: w0=ms (espera ativa no contador do sistema)
wm_delay_ms:
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    udiv    x1, x1, x2
    mul     x1, x1, x0
    mrs     x2, cntpct_el0
    add     x1, x1, x2
1:  mrs     x2, cntpct_el0
    cmp     x2, x1
    b.lt    1b
    ret

// wm_animate: w0=id w1=dir (-1 abrir sobe, +1 minimizar desce)
// Transicao suave: 6 fotogramas com ease-out (deslocamento
// decrescente) + fade simulado (veu translucido sobre a
// janela), redesenhando a cena inteira sem lixo.
wm_animate:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    bl      app_geom
    mov     w21, w1                 // y original
    str     w0, [sp, #48]           // x
    str     w2, [sp, #52]           // w
    str     w3, [sp, #56]           // h
    mov     w22, #0                 // passo 0..5
1:  cmp     w22, #6
    b.ge    9f
    ldr     x0, =wm_ease
    ldrb    w23, [x0, x22]          // deslocamento ease-out
    cmp     w20, #0
    b.lt    2f
    mov     w0, #28
    sub     w23, w0, w23            // minimizar: inverso
2:  add     w0, w21, w23
    ldr     x1, =win_cur
    add     x1, x1, w19, uxtw #4
    str     w0, [x1, #4]
    bl      gui_draw_desktop
    // veu de fade: alfa proporcional ao deslocamento
    lsl     w24, w23, #1            // 0..56
    cbz     w24, 3f
    ldr     w0, [sp, #48]
    add     w1, w21, w23
    ldr     w2, [sp, #52]
    ldr     w3, [sp, #56]
    mov     w4, #14
    cmp     w20, #0
    b.lt    4f
    ldr     w5, =0x00041C26
    b       5f
4:  ldr     w5, =0x00FFFFFF
5:  mov     w6, w24
    bl      blend_rounded_rect
3:  mov     w0, #18
    bl      wm_delay_ms
    add     w22, w22, #1
    b       1b
9:  ldr     x1, =win_cur
    add     x1, x1, w19, uxtw #4
    str     w21, [x1, #4]
    ldr     x30, [sp, #64]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// launchpad_open_animate: abre a gaveta com fade em 3 passos
launchpad_open_animate:
    stp     x19, x30, [sp, #-16]!
    bl      pia_wm_refresh          // instaladas + icones atuais
    ldr     x0, =launchpad_open
    mov     w1, #1
    str     w1, [x0]
    mov     w19, #0
1:  cmp     w19, #3
    b.ge    9f
    bl      gui_draw_desktop
    ldr     x0, =wm_fade
    ldrb    w5, [x0, x19]
    cbz     w5, 2f
    mov     w0, #0
    mov     w1, #0
    mov     w2, #FB_WIDTH
    mov     w3, #FB_HEIGHT
    ldr     w4, =0x00041C26
    bl      blend_rect
2:  mov     w0, #22
    bl      wm_delay_ms
    add     w19, w19, #1
    b       1b
9:  bl      gui_draw_desktop
    ldp     x19, x30, [sp], #16
    ret

// drag_start: w0=id w1=modo(1 mover,2 alt,3 larg,4 ambos)
//             w2/w3 = deslocamento (mover) ou px/py (resize)
drag_start:
    ldr     x4, =drag_id
    str     w0, [x4]
    ldr     x4, =drag_mode
    str     w1, [x4]
    ldr     x4, =drag_dx
    str     w2, [x4]
    ldr     x4, =drag_dy
    str     w3, [x4]
    stp     x29, x30, [sp, #-16]!
    bl      app_geom
    ldr     x4, =drag_start_w
    str     w2, [x4]
    ldr     x4, =drag_start_h
    str     w3, [x4]
    ldr     x4, =drag_active
    mov     w0, #1
    str     w0, [x4]
    ldp     x29, x30, [sp], #16
    ret

// wm_mouse_move: chamado por gui_move; -> w0=1 se arrastou
wm_mouse_move:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    ldr     x0, =drag_active
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     x0, =mouse_is_down
    ldr     w0, [x0]
    cbnz    w0, 1f
    ldr     x0, =drag_active
    str     wzr, [x0]
    b       9f
1:  ldr     x0, =drag_id
    ldr     w19, [x0]
    ldr     x0, =drag_mode
    ldr     w20, [x0]
    ldr     x0, =mouse_x
    ldr     w21, [x0]
    ldr     x0, =mouse_y
    ldr     w22, [x0]
    mov     w0, w19
    bl      app_geom
    mov     w23, w0                 // x
    mov     w24, w1                 // y
    str     w2, [sp, #56]           // w
    cmp     w20, #1
    b.ne    2f
    ldr     x0, =drag_dx
    ldr     w0, [x0]
    sub     w23, w21, w0
    ldr     x0, =drag_dy
    ldr     w0, [x0]
    sub     w24, w22, w0
    ldr     w3, [sp, #56]
    // h: reler
    mov     w0, w19
    str     w3, [sp, #56]
    bl      app_geom
    mov     w4, w3
    ldr     w3, [sp, #56]
    mov     w0, w19
    mov     w1, w23
    mov     w2, w24
    bl      app_set_geom
    b       8f
2:  // redimensionar a partir do tamanho inicial
    ldr     x0, =drag_start_w
    ldr     w3, [x0]
    ldr     x0, =drag_start_h
    ldr     w4, [x0]
    cmp     w20, #2
    b.eq    3f
    ldr     x0, =drag_dx
    ldr     w0, [x0]
    sub     w0, w21, w0
    add     w3, w3, w0
3:  cmp     w20, #3
    b.eq    4f
    ldr     x0, =drag_dy
    ldr     w0, [x0]
    sub     w0, w22, w0
    add     w4, w4, w0
4:  mov     w0, w19
    mov     w1, w23
    mov     w2, w24
    bl      app_set_geom
8:  bl      gui_draw_desktop
    mov     w0, #1
    b       10f
9:  mov     w0, #0
10: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wm_mode_key: w0=tecla; move/redimensiona a janela focada
wm_mode_key:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    ldr     x0, =gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    9f
    mov     w21, #16
    cmp     w19, #'A'
    b.lt    1f
    cmp     w19, #'Z'
    b.gt    1f
    mov     w21, #64
    add     w19, w19, #32
1:  mov     w22, #0                 // dx
    mov     w23, #0                 // dy
    cmp     w19, #KEY_LEFT
    b.eq    2f
    cmp     w19, #'a'
    b.ne    3f
2:  neg     w22, w21
    b       6f
3:  cmp     w19, #KEY_RIGHT
    b.eq    2f
    cmp     w19, #'d'
    b.ne    3f
2:  mov     w22, w21
    b       6f
3:  cmp     w19, #KEY_UP
    b.eq    2f
    cmp     w19, #'w'
    b.ne    3f
2:  neg     w23, w21
    b       6f
3:  cmp     w19, #KEY_DOWN
    b.eq    2f
    cmp     w19, #'s'
    b.ne    9f
2:  mov     w23, w21
6:  mov     w0, w20
    bl      app_geom
    mov     w24, w0                 // x
    mov     w25, w1                 // y
    mov     w26, w2                 // w
    str     w3, [sp, #72]           // h
    ldr     x0, =wm_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    7f
    add     w1, w24, w22
    add     w2, w25, w23
    mov     w3, w26
    ldr     w4, [sp, #72]
    b       8f
7:  mov     w1, w24
    mov     w2, w25
    add     w3, w26, w22
    ldr     w4, [sp, #72]
    add     w4, w4, w23
8:  mov     w0, w20
    bl      app_set_geom
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// draw_wm_banner: faixa no topo com o modo ativo
draw_wm_banner:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #332
    mov     w1, #14
    mov     w2, #360
    mov     w3, #30
    mov     w4, #15
    ldr     w5, =GUI_WIN_SHADOW
    mov     w6, #110
    bl      blend_rounded_rect
    mov     w0, #332
    mov     w1, #12
    mov     w2, #360
    mov     w3, #30
    mov     w4, #15
    ldr     w5, =0x002E8A9E
    ldr     w6, =0x000A2E3A
    bl      gradient_rounded_rect
    mov     w0, #333
    mov     w1, #13
    mov     w2, #358
    mov     w3, #28
    mov     w4, #14
    ldr     w5, =0x00113644
    ldr     w6, =0x000A2E3A
    bl      gradient_rounded_rect
    ldr     x0, =wm_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    1f
    ldr     x2, =str_wm_move
    b       2f
1:  ldr     x2, =str_wm_resize
2:  mov     w0, #356
    mov     w1, #19
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    ldp     x19, x30, [sp], #16
    ret

// ---------- alt+tab ----------
// alttab_open: w0=1 se USB (confirmar ao largar Alt)
alttab_open:
    ldr     x1, =alttab_usb
    str     w0, [x1]
    ldr     x1, =alttab_ids
    mov     w2, #0                  // n
    mov     w3, #WIN_COUNT
1:  cbz     w3, 2f
    sub     w3, w3, #1
    ldr     x4, =app_order
    ldrb    w5, [x4, x3]
    ldr     x4, =app_open
    ldrb    w6, [x4, x5]
    cbz     w6, 1b
    strb    w5, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  ldr     x1, =alttab_n
    str     w2, [x1]
    cbz     w2, 9f
    mov     w0, #0
    cmp     w2, #1
    b.le    3f
    mov     w0, #1                  // comecar na anterior
3:  ldr     x1, =alttab_sel
    str     w0, [x1]
    ldr     x1, =alttab_active
    mov     w0, #1
    str     w0, [x1]
9:  ret
alttab_step:                        // w0=+1/-1
    ldr     x1, =alttab_n
    ldr     w1, [x1]
    cbz     w1, 9f
    ldr     x2, =alttab_sel
    ldr     w3, [x2]
    add     w3, w3, w0
    cmp     w3, #0
    b.ge    1f
    sub     w3, w1, #1
1:  cmp     w3, w1
    b.lt    2f
    mov     w3, #0
2:  str     w3, [x2]
9:  ret
alttab_confirm:
    stp     x19, x30, [sp, #-16]!
    ldr     x0, =alttab_active
    str     wzr, [x0]
    ldr     x0, =alttab_n
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     x0, =alttab_sel
    ldr     w0, [x0]
    ldr     x1, =alttab_ids
    ldrb    w19, [x1, x0]
    mov     w0, w19
    bl      app_raise
    mov     w0, w19
    bl      app_on_open
9:  ldp     x19, x30, [sp], #16
    ret
// chamados por usb.S (Alt+Tab HID)
gui_alttab_usb_tab:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =alttab_active
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #1
    bl      alttab_open
    b       2f
1:  mov     w0, #1
    bl      alttab_step
2:  bl      gui_redraw_all
    ldp     x29, x30, [sp], #16
    ret
gui_alttab_usb_release:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =alttab_active
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     x0, =alttab_usb
    ldr     w0, [x0]
    cbz     w0, 9f
    bl      alttab_confirm
    bl      gui_redraw_all
9:  ldp     x29, x30, [sp], #16
    ret
// alttab_panel_geom: -> w0=px w1=py w2=cols w3=rows
alttab_panel_geom:
    ldr     x0, =alttab_n
    ldr     w0, [x0]
    cmp     w0, #9
    b.le    1f
    mov     w2, #9
    b       2f
1:  mov     w2, w0
    cmp     w2, #4
    b.ge    2f
    mov     w2, #4                  // largura minima p/ ajuda
2:  add     w3, w0, w2
    sub     w3, w3, #1
    mov     w4, #9
    udiv    w3, w3, w4
    mov     w4, #96
    mul     w0, w2, w4
    add     w0, w0, #24
    mov     w1, #1024
    sub     w0, w1, w0
    lsr     w0, w0, #1              // px
    mov     w4, #112
    mul     w1, w3, w4
    add     w1, w1, #56
    mov     w4, #768
    sub     w1, w4, w1
    lsr     w1, w1, #1
    sub     w1, w1, #40             // py
    ret
draw_alttab:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    bl      alttab_panel_geom
    mov     w19, w0                 // px
    mov     w20, w1                 // py
    mov     w21, w2                 // cols
    mov     w22, w3                 // rows
    mov     w0, #96
    mul     w23, w21, w0
    add     w23, w23, #24           // pw
    mov     w0, #112
    mul     w24, w22, w0
    add     w24, w24, #56           // ph
    add     w0, w19, #2
    add     w1, w20, #6
    mov     w2, w23
    mov     w3, w24
    mov     w4, #20
    ldr     w5, =GUI_WIN_SHADOW
    mov     w6, #120
    bl      blend_squircle_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, w23
    mov     w3, w24
    mov     w4, #20
    ldr     w5, =0x002E8A9E
    ldr     w6, =0x000E4A5A
    bl      gradient_squircle_rect
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w23, #2
    sub     w3, w24, #2
    mov     w4, #19
    ldr     w5, =0x00113644
    ldr     w6, =0x00072631
    bl      gradient_squircle_rect
    ldr     x0, =alttab_n
    ldr     w25, [x0]
    mov     w26, #0                 // i
1:  cmp     w26, w25
    b.ge    9f
    udiv    w0, w26, w21            // linha
    msub    w1, w0, w21, w26        // coluna
    mov     w2, #96
    mul     w1, w1, w2
    add     w1, w1, w19
    add     w1, w1, #16             // tx
    cmp     w25, w21
    b.ge    3f
    sub     w2, w21, w25
    mov     w3, #48
    mul     w2, w2, w3
    add     w1, w1, w2
3:  str     w1, [sp, #72]
    mov     w2, #112
    mul     w0, w0, w2
    add     w0, w0, w20
    add     w0, w0, #16             // ty
    str     w0, [sp, #76]
    ldr     x0, =alttab_sel
    ldr     w0, [x0]
    cmp     w0, w26
    b.ne    2f
    ldr     w0, [sp, #72]
    sub     w0, w0, #4
    ldr     w1, [sp, #76]
    sub     w1, w1, #4
    mov     w2, #96
    mov     w3, #96
    mov     w4, #21
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_squircle_rect
2:  ldr     x0, =alttab_ids
    ldrb    w0, [x0, x26]           // id
    str     w0, [sp, #80]
    // icone SSAA 88 squircle raio 19 (22,4%), glifo 70
    ldr     w0, [sp, #80]
    ldr     w1, [sp, #72]
    ldr     w2, [sp, #76]
    mov     w3, #88
    mov     w4, #70
    mov     w5, #9
    mov     w6, #6
    mov     w7, #0
    mov     w8, #0
    bl      draw_app_icon_ex
    // nome curto centrado sob o icone (.pia: titulo do app)
    ldr     w1, [sp, #80]
    cmp     w1, #APP_PIA
    b.ne    4f
    bl      pia_wm_title_ptr
    b       5f
4:  ldr     x0, =app_short
    ldr     x0, [x0, w1, uxtw #3]
5:  str     x0, [sp, #56]
    bl      text_width
    lsr     w1, w0, #1
    ldr     w0, [sp, #72]
    add     w0, w0, #44
    sub     w0, w0, w1
    ldr     w1, [sp, #76]
    add     w1, w1, #92
    ldr     x2, [sp, #56]
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    add     w26, w26, #1
    b       1b
9:  // ajuda
    mov     w0, w19
    add     w0, w0, #16
    add     w1, w20, w24
    sub     w1, w1, #24
    ldr     x2, =str_alttab_hint
    ldr     w3, =GUI_MUTED
    bl      draw_text_t
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret
// alttab_click: -> w0=1 se clicou num icone (confirma)
alttab_click:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      alttab_panel_geom
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    ldr     x0, =mouse_x
    ldr     w22, [x0]
    ldr     x0, =mouse_y
    ldr     w23, [x0]
    ldr     x0, =alttab_n
    ldr     w24, [x0]
    mov     w0, #0                  // i (guardar em pilha)
    str     w0, [sp, #56]
1:  ldr     w0, [sp, #56]
    cmp     w0, w24
    b.ge    9f
    udiv    w1, w0, w21
    msub    w2, w1, w21, w0
    mov     w3, #96
    mul     w2, w2, w3
    add     w2, w2, w19
    add     w2, w2, #16             // tx
    cmp     w24, w21
    b.ge    3f
    sub     w3, w21, w24
    mov     w4, #48
    mul     w3, w3, w4
    add     w2, w2, w3
3:  mul     w1, w1, w3
    // ty usa passo 112, nao 96: recalcular
    ldr     w0, [sp, #56]
    udiv    w1, w0, w21
    mov     w3, #112
    mul     w1, w1, w3
    add     w1, w1, w20
    add     w1, w1, #16             // ty
    sub     w3, w22, w2
    cmp     w3, #0
    b.lt    2f
    cmp     w3, #88
    b.ge    2f
    sub     w3, w23, w1
    cmp     w3, #0
    b.lt    2f
    cmp     w3, #104
    b.ge    2f
    ldr     w0, [sp, #56]
    ldr     x1, =alttab_sel
    str     w0, [x1]
    bl      alttab_confirm
    bl      gui_redraw_all
    mov     w0, #1
    b       10f
2:  ldr     w0, [sp, #56]
    add     w0, w0, #1
    str     w0, [sp, #56]
    b       1b
9:  mov     w0, #0
10: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wm_periodic_tick: chamado a CADA iteracao do loop da GUI.
// media_tick/mail_tick bombeiam audio: tem de ser frequente
// (media.S); devolvem w0=1 quando querem redesenho da app
// focada/no topo (limitado aqui a ~4x/s). Cubo anima a 20x/s.
wm_periodic_tick:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      media_tick
    mov     w19, w0
    mrs     x0, cntpct_el0
    ldr     x1, =wm_last_tick
    ldr     x2, [x1]
    mrs     x3, cntfrq_el0
    mov     x4, #20
    udiv    x3, x3, x4
    sub     x4, x0, x2
    cmp     x4, x3
    b.lt    8f
    str     x0, [x1]
    bl      mail_tick               // mail: ~50 ms (nao a cada iteracao)
    orr     w19, w19, w0
    bl      cube_advance
    bl      pia_wm_periodic         // tick/resize/toast do .pia
    str     w0, [sp, #28]           // 0 nada 1 conteudo 2 total
    mov     w20, #1                 // janela do tick 50ms
    b       7f
8:  mov     w20, #0
    str     wzr, [sp, #28]
7:  ldr     x0, =drag_active
    ldr     w0, [x0]
    cbnz    w0, 9f
    ldr     w0, [sp, #28]
    cmp     w0, #2
    b.eq    6f                      // toast/fechou: redesenho total
    ldr     x0, =launchpad_open
    ldr     w0, [x0]
    cbnz    w0, 9f
    ldr     x0, =alttab_active
    ldr     w0, [x0]
    cbnz    w0, 9f
    bl      app_topmost
    str     w0, [sp, #24]
    cmp     w0, #APP_PIA
    b.ne    5f
    ldr     w0, [sp, #28]
    cmp     w0, #1
    b.eq    2f                      // conteudo .pia no topo
    b       9f
5:  ldr     w0, [sp, #28]
    cmp     w0, #1
    b.eq    6f                      // .pia visivel sob outra: total
    ldr     w0, [sp, #24]
    cmp     w0, #APP_3D
    b.eq    1f
    // transicao de toggle nas Configuracoes: redesenhar
    cmp     w0, #APP_SETTINGS
    b.ne    3f
    ldr     x0, =switch_anim_active
    ldr     w0, [x0]
    cbz     w0, 9f
    cbz     w20, 9f
    ldr     x0, =switch_anim_active
    str     wzr, [x0]
    b       2f
3:  // media/mail (apps 8..16): so se tick pediu e 50ms.
    // Outras apps nao redesenham periodicamente (evita
    // frames a meio e gasto de CPU com tick preso).
    cmp     w0, #8
    b.lt    9f
    cmp     w0, #16
    b.gt    9f
    cbz     w19, 9f
    cbz     w20, 9f
    b       2f
1:  cbz     w20, 9f                 // cubo: 20x/s
    b       2f
6:  bl      cursor_restore
    bl      gui_draw_desktop
    bl      cursor_draw
    b       9f
2:  bl      cursor_restore
    ldr     w0, [sp, #24]
    bl      app_redraw_content
    bl      cursor_draw
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.section .rodata,"a",@progbits
wm_ease: .byte 28, 20, 13, 7, 3, 0
wm_fade: .byte 56, 28, 0
str_wm_move:    .asciz "Mover janela: setas/wasd - Enter/Esc termina"
str_wm_resize:  .asciz "Redimensionar: setas/wasd - Enter/Esc termina"
str_alttab_hint:.asciz "Tab avan\347a - Enter confirma - Esc cancela"
.section .bss,"aw",@nobits
.align 3
wm_last_tick:   .quad 0

// ============================================================
// MONITOR DE RECURSOS (app 7)
// CPU: iteracoes ocupadas/total do loop da GUI (gui.S conta
// idle quando nao ha tecla); amostrado 1x/s, historico 60s.
// Memoria: total 1 GB (Pi 3); kernel = __bss_end-0x80000,
// framebuffer 1024x768x4 = 3 MB, resto livre (estimativa,
// sem alocador: nao ha heap). Temperatura: mailbox property
// tag 0x00030006 (GET_TEMPERATURE, id 0), valor em mili-C;
// se o firmware/QEMU nao responder mostra "n/d".
// ============================================================
.section .text,"ax",@progbits

monitor_sample:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =gui_total_iters
    ldr     x19, [x0]
    ldr     x0, =gui_idle_iters
    ldr     x20, [x0]
    ldr     x0, =mon_last_total
    ldr     x1, [x0]
    str     x19, [x0]
    sub     x19, x19, x1            // total no segundo
    ldr     x0, =mon_last_idle
    ldr     x1, [x0]
    str     x20, [x0]
    sub     x20, x20, x1            // idle no segundo
    cbz     x19, 1f
    sub     x1, x19, x20            // ocupadas
    mov     x2, #100
    mul     x1, x1, x2
    udiv    x1, x1, x19
    cmp     x1, #100
    b.le    2f
    mov     x1, #100
2:  ldr     x0, =mon_cpu_pct
    str     w1, [x0]
    // historico: deslocar e acrescentar
    ldr     x0, =mon_hist
    mov     w2, #0
3:  cmp     w2, #59
    b.ge    4f
    add     w3, w2, #1
    ldrb    w4, [x0, x3]
    strb    w4, [x0, x2]
    add     w2, w2, #1
    b       3b
4:  strb    w1, [x0, #59]
1:  // temperatura so com o Monitor aberto (mailbox 1x/s)
    mov     w0, #APP_MONITOR
    bl      app_is_open
    cbz     w0, 9f
    bl      soc_temp_milli
    ldr     x1, =mon_temp_milli
    str     w0, [x1]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// soc_temp_milli: -> w0=mili-C ou -1
soc_temp_milli:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =mon_mbox_msg
    mov     w1, #36
    str     w1, [x0]
    str     wzr, [x0, #4]
    ldr     w1, =0x00030006
    str     w1, [x0, #8]
    mov     w1, #8
    str     w1, [x0, #12]
    str     wzr, [x0, #16]
    str     wzr, [x0, #20]          // id 0 = SoC
    str     wzr, [x0, #24]          // valor (mili-C)
    str     wzr, [x0, #28]
    str     wzr, [x0, #32]
    bl      net_mbox_call
    cbnz    w0, 1f
    ldr     x0, =mon_mbox_msg
    ldr     w0, [x0, #24]
    cmp     w0, #0
    b.le    1f
    ldr     w1, =150000
    cmp     w0, w1
    b.gt    1f
    b       9f
1:  mov     w0, #-1
9:  ldp     x29, x30, [sp], #16
    ret

// mon_label_val: w0=x w1=y x2=rotulo x3=valor w4=cor valor
// desenha "rotulo valor"; devolve w0=x apos valor
mon_draw_bar:                       // w0=x w1=y w2=w w3=pct w4=cor
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #18
    mov     w4, #9
    ldr     w5, =0x00E3DCC8
    bl      fill_rounded_rect
    cmp     w22, #100
    b.le    1f
    mov     w22, #100
1:  mul     w24, w21, w22
    mov     w0, #100
    udiv    w24, w24, w0
    cmp     w24, #18
    b.ge    1f
    cmp     w24, #0
    b.le    9f
    mov     w24, #18
1:  mov     w0, w23
    mov     w1, #36
    bl      col_lighten
    mov     w5, w0
    mov     w6, w23
    mov     w0, w19
    mov     w1, w20
    mov     w2, w24
    mov     w3, #18
    mov     w4, #9
    bl      gradient_rounded_rect
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

monitor_draw:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    ldr     x0, =win_content_x
    ldr     w19, [x0]               // cx
    ldr     x0, =win_content_y
    ldr     w20, [x0]               // cy
    ldr     x0, =win_content_w
    ldr     w21, [x0]               // cw
    add     w22, w19, #8            // x texto
    sub     w23, w21, #16           // largura util
    // --- CPU ---
    mov     w0, w22
    mov     w1, w20
    ldr     x2, =str_mon_cpu
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, =mon_cpu_pct
    ldr     w24, [x0]
    add     w0, w22, #40
    mov     w1, w20
    mov     w2, w24
    ldr     w3, =COL_INK
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #40
    mov     w1, w20
    mov     w2, #'%'
    ldr     w3, =COL_INK
    bl      draw_char_t
    add     w0, w22, #120
    mov     w1, w20
    ldr     x2, =str_mon_cpu_note
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    add     w1, w20, #20
    mov     w0, w22
    mov     w2, w23
    mov     w3, w24
    cmp     w24, #70
    b.ge    1f
    ldr     w4, =COL_GREEN
    b       2f
1:  ldr     w4, =COL_RED
2:  bl      mon_draw_bar
    // --- grafico historico CPU 60s ---
    add     w24, w20, #48           // gy
    mov     w0, w22
    mov     w1, w24
    mov     w2, w23
    mov     w3, #104
    mov     w4, #10
    ldr     w5, =COL_PANEL
    bl      fill_rounded_rect
    // linhas de grelha 25/50/75%
    mov     w25, #1
1:  cmp     w25, #4
    b.ge    2f
    mov     w0, #26
    mul     w0, w25, w0
    add     w1, w24, w0
    add     w0, w22, #6
    sub     w2, w23, #12
    mov     w3, #1
    ldr     w4, =COL_TEAL_L
    bl      fill_rect
    add     w25, w25, #1
    b       1b
2:  sub     w25, w23, #16
    mov     w0, #60
    udiv    w25, w25, w0            // largura por amostra
    cmp     w25, #2
    b.ge    1f
    mov     w25, #2
1:  mov     w26, #0                 // i
1:  cmp     w26, #60
    b.ge    2f
    ldr     x0, =mon_hist
    ldrb    w0, [x0, x26]           // pct
    mov     w1, #96
    mul     w0, w0, w1
    mov     w1, #100
    udiv    w0, w0, w1              // altura
    cmp     w0, #2
    b.ge    3f
    mov     w0, #2
3:  mul     w1, w26, w25
    add     w1, w1, w22
    add     w1, w1, #8              // x barra
    add     w2, w24, #100
    sub     w2, w2, w0              // y barra
    str     w0, [sp, #72]
    mov     w0, w1
    mov     w1, w2
    sub     w2, w25, #1
    ldr     w3, [sp, #72]
    ldr     w4, =COL_AMBER
    bl      fill_rect
    add     w26, w26, #1
    b       1b
2:  add     w0, w22, #8
    add     w1, w24, #86
    ldr     x2, =str_mon_hist
    ldr     w3, =COL_PANEL_TX
    bl      draw_text_t
    // --- linhas de texto ---
    add     w24, w20, #168          // y linhas
    // Memoria
    mov     w0, w22
    mov     w1, w24
    ldr     x2, =str_mon_mem
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, =__bss_end
    mov     x1, #0x80000
    sub     x0, x0, x1
    lsr     x0, x0, #10             // kernel KB
    add     x0, x0, #3072           // + framebuffer 3 MB
    lsr     w25, w0, #10            // MB usados (estimativa)
    add     w0, w22, #88
    mov     w1, w24
    mov     w2, w25
    ldr     w3, =COL_INK
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #88
    mov     w1, w24
    ldr     x2, =str_mon_mem2
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    add     w24, w24, #22
    mov     w0, w22
    mov     w1, w24
    mov     w2, w23
    mov     w3, w25
    lsr     w3, w3, #3              // pct de 1024 ~ MB/10.24
    mov     w0, w22
    mov     w1, w24
    mov     w2, w23
    ldr     w4, =COL_TEAL_L
    bl      mon_draw_bar
    add     w24, w24, #30
    // Uptime
    mov     w0, w22
    mov     w1, w24
    ldr     x2, =str_mon_up
    ldr     w3, =COL_INK
    bl      draw_text_t
    bl      uptime_seconds
    mov     x25, x0
    mov     x0, #3600
    udiv    x26, x25, x0
    msub    x25, x26, x0, x25
    add     w0, w22, #88
    mov     w1, w24
    mov     x2, x26
    ldr     w3, =COL_INK
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #88
    str     w0, [sp, #72]
    mov     w1, w24
    mov     w2, #'h'
    ldr     w3, =COL_INK
    bl      draw_char_t
    ldr     w0, [sp, #72]
    add     w0, w0, #16
    str     w0, [sp, #72]
    mov     x0, #60
    udiv    x26, x25, x0
    msub    x25, x26, x0, x25
    ldr     w0, [sp, #72]
    mov     w1, w24
    mov     x2, x26
    ldr     w3, =COL_INK
    bl      draw_dec_t
    ldr     w1, [sp, #72]
    add     w0, w0, w1
    str     w0, [sp, #72]
    mov     w1, w24
    mov     w2, #'m'
    ldr     w3, =COL_INK
    bl      draw_char_t
    ldr     w0, [sp, #72]
    add     w0, w0, #16
    str     w0, [sp, #72]
    mov     w1, w24
    mov     x2, x25
    ldr     w3, =COL_INK
    bl      draw_dec_t
    ldr     w1, [sp, #72]
    add     w0, w0, w1
    mov     w1, w24
    mov     w2, #'s'
    ldr     w3, =COL_INK
    bl      draw_char_t
    add     w24, w24, #26
    // Temperatura
    mov     w0, w22
    mov     w1, w24
    ldr     x2, =str_mon_temp
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, =mon_temp_milli
    ldr     w25, [x0]
    cmp     w25, #0
    b.lt    1f
    mov     w0, #1000
    udiv    w26, w25, w0
    msub    w25, w26, w0, w25
    add     w0, w22, #88
    mov     w1, w24
    mov     w2, w26
    ldr     w3, =COL_INK
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #88
    str     w0, [sp, #72]
    mov     w1, w24
    mov     w2, #'.'
    ldr     w3, =COL_INK
    bl      draw_char_t
    ldr     w0, [sp, #72]
    add     w0, w0, #8
    mov     w1, #100
    udiv    w2, w25, w1
    add     w2, w2, #'0'
    mov     w1, w24
    ldr     w3, =COL_INK
    bl      draw_char_t
    ldr     w0, [sp, #72]
    add     w0, w0, #16
    mov     w1, w24
    ldr     x2, =str_mon_celsius
    ldr     w3, =COL_INK
    bl      draw_text_t
    b       2f
1:  add     w0, w22, #88
    mov     w1, w24
    ldr     x2, =str_mon_nd
    ldr     w3, =COL_MUTED
    bl      draw_text_t
2:  add     w24, w24, #26
    // SD / USB / Rede
    mov     w0, w22
    mov     w1, w24
    ldr     x2, =str_mon_sd
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, =sd_ready
    ldr     w0, [x0]
    add     w1, w22, #88
    mov     w2, w24
    bl      mon_state_dot
    add     w0, w22, #200
    mov     w1, w24
    ldr     x2, =str_mon_usb
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, =usb_ready
    ldr     w0, [x0]
    add     w1, w22, #248
    mov     w2, w24
    bl      mon_state_dot
    add     w24, w24, #26
    mov     w0, w22
    mov     w1, w24
    ldr     x2, =str_mon_net
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, =net_ready
    ldr     w25, [x0]
    mov     w0, w25
    add     w1, w22, #88
    mov     w2, w24
    bl      mon_state_dot
    cbz     w25, 9f
    // IP a.b.c.d
    add     w26, w22, #120
    mov     w25, #0
1:  cmp     w25, #4
    b.ge    9f
    ldr     x0, =net_ip
    ldrb    w2, [x0, x25]
    mov     w0, w26
    mov     w1, w24
    ldr     w3, =COL_INK
    bl      draw_dec_t
    add     w26, w26, w0
    cmp     w25, #3
    b.ge    2f
    mov     w0, w26
    mov     w1, w24
    mov     w2, #'.'
    ldr     w3, =COL_INK
    bl      draw_char_t
    add     w26, w26, #8
2:  add     w25, w25, #1
    b       1b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret
// mon_state_dot: w0=estado w1=x w2=y (ponto + ok/--)
mon_state_dot:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    add     w0, w20, #6
    add     w1, w21, #8
    mov     w2, #6
    cbz     w19, 1f
    ldr     w3, =COL_GREEN
    b       2f
1:  ldr     w3, =COL_GREY
2:  bl      fill_circle
    add     w0, w20, #18
    mov     w1, w21
    cbz     w19, 1f
    ldr     x2, =str_mon_ok
    ldr     w3, =COL_INK
    b       2f
1:  ldr     x2, =str_mon_off
    ldr     w3, =COL_MUTED
2:  bl      draw_text_t
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
str_mon_cpu:    .asciz "CPU:"
str_mon_cpu_note:.asciz "(estimado, loop da interface)"
str_mon_hist:   .asciz "CPU \372ltimos 60s"
str_mon_mem:    .asciz "Mem\363ria:"
str_mon_mem2:   .asciz " MB usados / 1024 MB (kernel+FB)"
str_mon_up:     .asciz "Uptime:"
str_mon_temp:   .asciz "Temp SoC:"
str_mon_celsius:.asciz " C"
str_mon_nd:     .asciz "n/d (mailbox sem resposta)"
str_mon_sd:     .asciz "SD:"
str_mon_usb:    .asciz "USB:"
str_mon_net:    .asciz "Rede:"
str_mon_ok:     .asciz "ok"
str_mon_off:    .asciz "--"
.section .data,"aw",@progbits
.align 4
mon_mbox_msg:   .space 48
mon_temp_milli: .word -1
.section .bss,"aw",@nobits
.align 3
mon_last_total: .quad 0
mon_last_idle:  .quad 0
mon_cpu_pct:    .word 0
mon_hist:       .space 64

// ============================================================
// 3D (app 17): cubo rotativo por software, projecao
// perspetiva, faces sombreadas (painter + cube_fill_tri
// baricentrico), arestas AA. Anima no wm_periodic_tick.
// Espaco/clique pausa, +/- velocidade.
// ============================================================
.section .text,"ax",@progbits

cube_advance:
    ldr     x0, =cube_paused
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     w0, #APP_3D
    stp     x29, x30, [sp, #-16]!
    bl      app_is_open
    ldp     x29, x30, [sp], #16
    cbz     w0, 9f
    ldr     x0, =cube_speed
    ldr     w1, [x0]
    ldr     x0, =cube_ay
    ldr     w2, [x0]
    add     w2, w2, w1
    str     w2, [x0]
    ldr     x0, =cube_ax
    ldr     w2, [x0]
    add     w2, w2, w1
    str     w2, [x0]
9:  ret
cube_click:
    ldr     x0, =cube_paused
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    ret
cube_key:                           // w0=tecla -> w0=1 consumiu
    cmp     w0, #' '
    b.eq    1f
    cmp     w0, #'p'
    b.eq    1f
    cmp     w0, #'+'
    b.eq    2f
    cmp     w0, #'='
    b.eq    2f
    cmp     w0, #'-'
    b.eq    3f
    mov     w0, #0
    ret
1:  stp     x29, x30, [sp, #-16]!
    bl      cube_click
    mov     w0, #APP_3D
    bl      app_redraw
    ldp     x29, x30, [sp], #16
    mov     w0, #1
    ret
2:  ldr     x0, =cube_speed
    ldr     w1, [x0]
    cmp     w1, #6
    b.ge    4f
    add     w1, w1, #1
    str     w1, [x0]
4:  mov     w0, #1
    ret
3:  ldr     x0, =cube_speed
    ldr     w1, [x0]
    cmp     w1, #1
    b.le    4b
    sub     w1, w1, #1
    str     w1, [x0]
    mov     w0, #1
    ret

// cube_shade_color: w0=cor w1=fator 0..255 -> w0
cube_shade_color:
    mov     w2, #0
    mov     w3, #16
1:  lsr     w4, w0, w3
    and     w4, w4, #255
    mul     w4, w4, w1
    lsr     w4, w4, #8
    cmp     w4, #255
    b.le    2f
    mov     w4, #255
2:  lsl     w4, w4, w3
    orr     w2, w2, w4
    subs    w3, w3, #8
    b.ge    1b
    mov     w0, w2
    ret

// cube_fill_tri: w0=x0 w1=y0 w2=x1 w3=y1 w4=x2 w5=y2 w6=cor
// Baricentrico por funcoes de aresta sobre a caixa envolvente;
// escreve direto no FB respeitando clip (sem offset: so 3D).
cube_fill_tri:
    stp     x19, x20, [sp, #-144]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #96]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    mov     w25, w6
    // area2 = (x1-x0)(y2-y0)-(y1-y0)(x2-x0)
    sub     w0, w21, w19
    sub     w1, w24, w20
    mul     w0, w0, w1
    sub     w1, w22, w20
    sub     w2, w23, w19
    mul     w1, w1, w2
    sub     w26, w0, w1
    cbz     w26, 9f
    // caixa envolvente recortada ao clip/ecra
    mov     w27, w19
    cmp     w21, w27
    b.ge    1f
    mov     w27, w21
1:  cmp     w23, w27
    b.ge    1f
    mov     w27, w23
1:  mov     w28, w19
    cmp     w21, w28
    b.le    1f
    mov     w28, w21
1:  cmp     w23, w28
    b.le    1f
    mov     w28, w23
1:  str     w27, [sp, #88]          // minx
    str     w28, [sp, #92]          // maxx
    mov     w27, w20
    cmp     w22, w27
    b.ge    1f
    mov     w27, w22
1:  cmp     w24, w27
    b.ge    1f
    mov     w27, w24
1:  mov     w28, w20
    cmp     w22, w28
    b.le    1f
    mov     w28, w22
1:  cmp     w24, w28
    b.le    1f
    mov     w28, w24
1:  // w27=miny w28=maxy; recortar
    ldr     x0, =clip_x0
    ldr     w0, [x0]
    ldr     w1, [sp, #88]
    cmp     w1, w0
    b.ge    1f
    str     w0, [sp, #88]
1:  ldr     x0, =clip_x1
    ldr     w0, [x0]
    sub     w0, w0, #1
    ldr     w1, [sp, #92]
    cmp     w1, w0
    b.le    1f
    str     w0, [sp, #92]
1:  ldr     x0, =clip_y0
    ldr     w0, [x0]
    cmp     w27, w0
    b.ge    1f
    mov     w27, w0
1:  ldr     x0, =clip_y1
    ldr     w0, [x0]
    sub     w0, w0, #1
    cmp     w28, w0
    b.le    1f
    mov     w28, w0
1:  cmp     w27, #0
    b.ge    1f
    mov     w27, #0
1:  cmp     w28, #FB_HEIGHT
    b.lt    1f
    mov     w28, #(FB_HEIGHT-1)
1:  ldr     x0, =fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    str     x0, [sp, #80]
    // y em w27..w28 (guardar maxy na pilha reutilizando slot)
    str     w28, [sp, #104]
tri_y:
    ldr     w0, [sp, #104]
    cmp     w27, w0
    b.gt    9f
    ldr     w28, [sp, #88]          // x = minx
    // e0/e1/e2 no inicio da linha; incrementais em x:
    // de0/dx=-(y1-y0), de1/dx=-(y2-y1), de2/dx=-(y0-y2)
    sub     w0, w21, w19
    sub     w1, w27, w20
    mul     w0, w0, w1
    sub     w1, w22, w20
    sub     w2, w28, w19
    mul     w1, w1, w2
    sub     w0, w0, w1
    str     w0, [sp, #108]
    sub     w0, w20, w22
    str     w0, [sp, #120]
    sub     w0, w23, w21
    sub     w1, w27, w22
    mul     w0, w0, w1
    sub     w1, w24, w22
    sub     w2, w28, w21
    mul     w1, w1, w2
    sub     w0, w0, w1
    str     w0, [sp, #112]
    sub     w0, w22, w24
    str     w0, [sp, #124]
    sub     w0, w19, w23
    sub     w1, w27, w24
    mul     w0, w0, w1
    sub     w1, w20, w24
    sub     w2, w28, w23
    mul     w1, w1, w2
    sub     w0, w0, w1
    str     w0, [sp, #116]
    sub     w0, w24, w20
    str     w0, [sp, #128]
tri_x:
    ldr     w0, [sp, #92]
    cmp     w28, w0
    b.gt    tri_next_y
    cmp     w28, #0
    b.lt    tri_next_x
    cmp     w28, #FB_WIDTH
    b.ge    tri_next_x
    ldr     w0, [sp, #108]
    ldr     w1, [sp, #112]
    ldr     w2, [sp, #116]
    cmp     w26, #0
    b.lt    1f
    cmp     w0, #0
    b.lt    tri_next_x
    cmp     w1, #0
    b.lt    tri_next_x
    cmp     w2, #0
    b.lt    tri_next_x
    b       2f
1:  cmp     w0, #0
    b.gt    tri_next_x
    cmp     w1, #0
    b.gt    tri_next_x
    cmp     w2, #0
    b.gt    tri_next_x
2:  ldr     x0, [sp, #80]
    ldr     x1, =fb_pitch
    ldr     w1, [x1]
    mul     w2, w27, w1
    add     x0, x0, x2
    str     w25, [x0, w28, uxtw #2]
tri_next_x:
    ldr     w0, [sp, #108]
    ldr     w1, [sp, #120]
    add     w0, w0, w1
    str     w0, [sp, #108]
    ldr     w0, [sp, #112]
    ldr     w1, [sp, #124]
    add     w0, w0, w1
    str     w0, [sp, #112]
    ldr     w0, [sp, #116]
    ldr     w1, [sp, #128]
    add     w0, w0, w1
    str     w0, [sp, #116]
    add     w28, w28, #1
    b       tri_x
tri_next_y:
    add     w27, w27, #1
    b       tri_y
9:  ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #144
    ret

cube_draw:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    ldr     x0, =win_content_x
    ldr     w19, [x0]
    ldr     x0, =win_content_y
    ldr     w20, [x0]
    ldr     x0, =win_content_w
    ldr     w21, [x0]
    ldr     x0, =win_content_h
    ldr     w22, [x0]
    // fundo escuro com gradiente
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    ldr     w4, =0x0010262F
    ldr     w5, =0x00041C26
    bl      gradient_rect
    // centro e escala
    lsr     w0, w21, #1
    add     w23, w19, w0            // cx
    lsr     w0, w22, #1
    add     w24, w20, w0
    sub     w24, w24, #10           // cy
    cmp     w21, w22
    b.le    1f
    mov     w25, w22
    b       2f
1:  mov     w25, w21
2:  lsl     w25, w25, #1
    mov     w0, #5
    udiv    w25, w25, w0           // escala S ~ min*2/5
    cmp     w25, #40
    b.ge    1f
    mov     w25, #40
1:  // projetar 8 vertices
    mov     w26, #0
1:  cmp     w26, #8
    b.ge    2f
    ldr     x0, =cube_verts
    add     x0, x0, w26, uxtw #2
    add     x0, x0, w26, uxtw #1    // *6 total
    ldrsh   w0, [x0]
    ldr     x1, =cube_verts
    add     x1, x1, w26, uxtw #2
    add     x1, x1, w26, uxtw #1
    ldrsh   w1, [x1, #2]
    ldr     x2, =cube_verts
    add     x2, x2, w26, uxtw #2
    add     x2, x2, w26, uxtw #1
    ldrsh   w2, [x2, #4]
    str     w0, [sp, #72]
    str     w1, [sp, #76]
    str     w2, [sp, #80]
    // rotacao Y: x1=x*cosY+z*sinY, z1=-x*sinY+z*cosY
    ldr     x0, =cube_ay
    ldr     w0, [x0]
    mov     w1, #60
    sdiv    w2, w0, w1
    msub    w0, w2, w1, w0
    cmp     w0, #0
    b.ge    3f
    add     w0, w0, #60
3:  ldr     x1, =trig60
    add     x1, x1, w0, uxtw #2
    ldrsh   w3, [x1]                // sinY
    ldrsh   w4, [x1, #2]            // cosY
    ldr     w0, [sp, #72]
    ldr     w2, [sp, #80]
    mul     w5, w0, w4
    mul     w6, w2, w3
    add     w5, w5, w6
    asr     w5, w5, #8              // x1
    mul     w6, w0, w3
    neg     w6, w6
    mul     w7, w2, w4
    add     w6, w6, w7
    asr     w6, w6, #8              // z1
    str     w5, [sp, #72]
    str     w6, [sp, #80]
    // rotacao X: y2=y*cosX-z1*sinX, z2=y*sinX+z1*cosX
    ldr     x0, =cube_ax
    ldr     w0, [x0]
    mov     w1, #60
    sdiv    w2, w0, w1
    msub    w0, w2, w1, w0
    cmp     w0, #0
    b.ge    3f
    add     w0, w0, #60
3:  ldr     x1, =trig60
    add     x1, x1, w0, uxtw #2
    ldrsh   w3, [x1]                // sinX
    ldrsh   w4, [x1, #2]            // cosX
    ldr     w0, [sp, #76]           // y
    ldr     w2, [sp, #80]           // z1
    mul     w5, w0, w4
    mul     w6, w2, w3
    sub     w5, w5, w6
    asr     w5, w5, #8              // y2
    mul     w6, w0, w3
    mul     w7, w2, w4
    add     w6, w6, w7
    asr     w6, w6, #8              // z2
    // perspetiva: px=cx + x*S/(512+z/2), idem y
    asr     w7, w6, #1
    add     w7, w7, #512            // denominador (perspetiva suave)
    ldr     w0, [sp, #72]
    mul     w0, w0, w25
    sdiv    w0, w0, w7
    add     w0, w23, w0
    ldr     x1, =cube_px
    str     w0, [x1, w26, uxtw #2]
    mul     w0, w5, w25
    sdiv    w0, w0, w7
    add     w0, w24, w0
    ldr     x1, =cube_py
    str     w0, [x1, w26, uxtw #2]
    ldr     x1, =cube_pz
    str     w6, [x1, w26, uxtw #2]
    add     w26, w26, #1
    b       1b
2:  // ordenar faces por z medio descendente (z+ longe primeiro)
    mov     w26, #0
1:  cmp     w26, #6
    b.ge    2f
    ldr     x0, =cube_order
    strb    w26, [x0, x26]
    ldr     x0, =cube_faces
    add     x0, x0, w26, uxtw #2
    mov     w1, #0                  // soma z
    mov     w2, #0
3:  cmp     w2, #4
    b.ge    4f
    ldrb    w3, [x0, x2]
    ldr     x4, =cube_pz
    ldr     w3, [x4, w3, uxtw #2]
    add     w1, w1, w3
    add     w2, w2, #1
    b       3b
4:  ldr     x0, =cube_face_z
    str     w1, [x0, w26, uxtw #2]
    add     w26, w26, #1
    b       1b
2:  mov     w26, #0                 // bubble sort simples
1:  cmp     w26, #5
    b.ge    2f
    mov     w0, #0
3:  mov     w1, #5
    sub     w1, w1, w26
    cmp     w0, w1
    b.ge    4f
    ldr     x1, =cube_order
    ldrb    w2, [x1, x0]
    add     w3, w0, #1
    ldrb    w4, [x1, x3]
    ldr     x5, =cube_face_z
    ldr     w6, [x5, w2, uxtw #2]
    ldr     w7, [x5, w4, uxtw #2]
    cmp     w6, w7
    b.ge    5f                      // descendente: z+ = longe, desenha primeiro
    strb    w4, [x1, x0]
    strb    w2, [x1, x3]
5:  add     w0, w0, #1
    b       3b
4:  add     w26, w26, #1
    b       1b
2:  // desenhar faces
    mov     w26, #0
1:  cmp     w26, #6
    b.ge    9f
    ldr     x0, =cube_order
    ldrb    w0, [x0, x26]           // face
    str     w0, [sp, #72]
    // cor sombreada pelo z medio
    ldr     x1, =cube_face_z
    ldr     w1, [x1, w0, uxtw #2]
    asr     w1, w1, #3              // -128..128 aprox
    add     w1, w1, #170
    cmp     w1, #80
    b.ge    3f
    mov     w1, #80
3:  cmp     w1, #255
    b.le    3f
    mov     w1, #255
3:  ldr     w0, [sp, #72]
    ldr     x2, =cube_face_colors
    ldr     w0, [x2, w0, uxtw #2]
    bl      cube_shade_color
    str     w0, [sp, #76]           // cor final
    // dois triangulos (0,1,2) e (0,2,3) da face
    mov     w0, #0
    str     w0, [sp, #80]
3:  ldr     w0, [sp, #80]
    cmp     w0, #2
    b.ge    4f
    // indices: tri0 = f[0],f[1],f[2]; tri1 = f[0],f[2],f[3]
    ldr     w1, [sp, #72]
    ldr     x2, =cube_faces
    add     x2, x2, w1, uxtw #2
    ldrb    w3, [x2]                // a
    cbz     w0, 5f
    ldrb    w4, [x2, #2]
    ldrb    w5, [x2, #3]
    b       6f
5:  ldrb    w4, [x2, #1]
    ldrb    w5, [x2, #2]
6:  ldr     x2, =cube_px
    ldr     w0, [x2, w3, uxtw #2]
    ldr     x2, =cube_py
    ldr     w1, [x2, w3, uxtw #2]
    ldr     x2, =cube_px
    ldr     w2, [x2, w4, uxtw #2]
    ldr     x6, =cube_py
    ldr     w3, [x6, w4, uxtw #2]
    ldr     x6, =cube_px
    ldr     w4, [x6, w5, uxtw #2]
    ldr     x6, =cube_py
    ldr     w5, [x6, w5, uxtw #2]
    ldr     w6, [sp, #76]
    bl      cube_fill_tri
    ldr     w0, [sp, #80]
    add     w0, w0, #1
    str     w0, [sp, #80]
    b       3b
4:  // arestas AA da face
    mov     w0, #0
    str     w0, [sp, #80]
3:  ldr     w0, [sp, #80]
    cmp     w0, #4
    b.ge    4f
    ldr     w1, [sp, #72]
    ldr     x2, =cube_faces
    add     x2, x2, w1, uxtw #2
    ldrb    w3, [x2, x0]
    add     w0, w0, #1
    and     w0, w0, #3
    ldrb    w4, [x2, x0]
    ldr     x2, =cube_px
    ldr     w0, [x2, w3, uxtw #2]
    ldr     x2, =cube_py
    ldr     w1, [x2, w3, uxtw #2]
    ldr     x2, =cube_px
    ldr     w2, [x2, w4, uxtw #2]
    ldr     x6, =cube_py
    ldr     w3, [x6, w4, uxtw #2]
    ldr     w4, =0x00E8F4F2
    bl      draw_line
    ldr     w0, [sp, #80]
    add     w0, w0, #1
    str     w0, [sp, #80]
    b       3b
4:  add     w26, w26, #1
    b       1b
9:  add     w0, w19, #8
    add     w1, w20, w22
    sub     w1, w1, #22
    ldr     x2, =str_cube_hint
    ldr     w3, =GUI_MUTED
    bl      draw_text_t
    ldr     x0, =cube_paused
    ldr     w0, [x0]
    cbz     w0, 1f
    add     w0, w19, #8
    add     w1, w20, #6
    ldr     x2, =str_cube_paused
    ldr     w3, =COL_AMBER_L
    bl      draw_text_t
1:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

.section .rodata,"a",@progbits
str_cube_hint:  .asciz "Espa\347o/clique: pausa   +/-: velocidade"
str_cube_paused:.asciz "PAUSA"
cube_verts:     // x,y,z em -256/256 (hwords)
    .hword -256,-256,-256
    .hword  256,-256,-256
    .hword  256, 256,-256
    .hword -256, 256,-256
    .hword -256,-256, 256
    .hword  256,-256, 256
    .hword  256, 256, 256
    .hword -256, 256, 256
cube_faces:
    .byte 4,5,6,7                   // frente
    .byte 1,0,3,2                   // tras
    .byte 5,1,2,6                   // direita
    .byte 0,4,7,3                   // esquerda
    .byte 0,1,5,4                   // cima
    .byte 7,6,2,3                   // baixo
cube_face_colors:
    .word 0x001B7A8C, 0x006B5A7A, 0x00E88B3A
    .word 0x001E7A4F, 0x00FFC65C, 0x00D94F3D
.section .data,"aw",@progbits
cube_speed:     .word 1
cube_ax:        .word 7
.section .bss,"aw",@nobits
.align 3
cube_ay:        .word 0
cube_paused:    .word 0
cube_tick_n:    .word 0
cube_px:        .space 32
cube_py:        .space 32
cube_pz:        .space 32
cube_face_z:    .space 24
cube_order:     .space 8
