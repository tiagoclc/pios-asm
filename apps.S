.section .text,"ax",@progbits
// ============================================================
// Apps v0.6.2 - gestor de janelas + dock/gaveta macOS
// v0.6.2: Lixeira sozinha na ponta direita do dock, a
//  direita do relogio (posicao fixa, fora do fixar/desafixar)
// IDs (fixos, combinados entre frentes):
//  0 Terminal 1 Editor 2 Calendario 3 Calculadora
//  4 Relogio 5 Campo Minado 6 Monitor 7 MIDI 8 Imagens
//  9 Musica 10 Email 11 Video 12 Planilha 13 Apresentacoes
//  14 3D 15 Gerenciador 16 Lixeira 17 Configuracoes
//  18 Navegador (browser.S, v0.13)
//  APP_COUNT=19. 19-22 = janelas genericas .pia (ate 4
//  instancias; pia.S). Na gaveta aparecem so as instaladas
//  (pia_list): fabrica por ID, depois as do utilizador.
//  Fixar no dock fixa esse slot generico (dock.cfg ID 19;
//  dock.cfg antigo sem marcador "#v13" tinha 18 = generico
//  e e migrado 18->19 ao ler, ver dock_load_config),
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
//   12,TOPBAR_H+10 1000x(672-TOPBAR_H-10): abaixo da barra
//   superior fixa (TOPBAR_H px, topbar_draw.S), base em 672
//   (area util acima do dock). Nenhuma janela passa acima
//   da barra: app_set_geom impoe y>=TOPBAR_H em todo caminho
//   (arrasto, teclado, maximizar/restaurar, abertura .pia e
//   geometria inicial de apps_init_state).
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

.equ APP_COUNT, 19
.equ APP_TERM, 0
.equ APP_EDITOR, 1
.equ APP_CAL, 2
.equ APP_CALC, 3
.equ APP_CLOCK, 4
.equ APP_MINES, 5
.equ APP_MONITOR, 6
.equ APP_MIDI, 7
.equ APP_IMAGES, 8
.equ APP_MUSIC, 9
.equ APP_EMAIL, 10
.equ APP_VIDEO, 11
.equ APP_SHEET, 12
.equ APP_SLIDES, 13
.equ APP_3D, 14
.equ APP_FILES, 15
.equ APP_TRASH, 16
.equ APP_SETTINGS, 17
.equ APP_BROWSER, 18
.equ APP_PIA, 19
.equ WIN_COUNT, 23   // slots: 19 fabrica + 4 genericos .pia
.equ PIA_WM_MAX, 40  // instaladas listadas na gaveta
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

// fmt_size_kb: x0=tamanho em KB (u64, area em GB), x1=buffer (>=24)
// Totais sempre em MB/GB com uma casa decimal (virgula
// pt-BR): abaixo de 1 GB -> "512,0 MB"; a partir de
// 1 GB -> "1,5 GB". Devolve x0=comprimento.
fmt_size_kb:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x0                 // KB u64
    mov     x20, x1                 // buffer
    movz    x0, #0
    movk    x0, #16, lsl #16
    cmp     x19, x0
    b.ge    1f
    // MB: decimos = KB*10/1024
    mov     x0, #10
    mul     x0, x19, x0
    lsr     x0, x0, #10
    mov     w2, #'M'
    b       2f
1:  // GB: decimos = KB*10/1048576
    mov     w0, #10
    mul     x0, x19, x0
    lsr     x0, x0, #20
    mov     w2, #'G'
2:  str     w2, [sp, #16]           // letra da unidade
    mov     x1, #10
    udiv    x3, x0, x1              // inteiro
    msub    x4, x3, x1, x0          // decimo
    str     w4, [sp, #20]
    mov     x0, x3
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

// fmt_size_bytes: x0=bytes (u64), x1=buffer (>=24) -> x0=len
// Arquivo pequeno: "512 B" / "24 KB"; grande: MB/GB com
// uma casa decimal (fmt_size_kb).
fmt_size_bytes:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x19, #1024
    b.ge    1f
    mov     x0, x19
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
1:  lsr     x0, x19, #10            // KB
    cmp     x0, #1024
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
2:  lsr     x0, x19, #10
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
    adrp    x4, app_geoms
    add     x4, x4, :lo12:app_geoms
    add     x4, x4, w0, uxtw #4
    ldp     w0, w1, [x4]
    ldp     w2, w3, [x4, #8]
    ret
app_geom:                           // w0=id -> x y w h (atual)
    adrp    x4, win_cur
    add     x4, x4, :lo12:win_cur
    add     x4, x4, w0, uxtw #4
    ldp     w0, w1, [x4]
    ldp     w2, w3, [x4, #8]
    ret
// app_set_geom: w0=id w1=x w2=y w3=w w4=h (limites/minimos)
// Barra superior fixa: y>=TOPBAR_H sempre (a barra e o topo
// da tela para as janelas) e h<=672-TOPBAR_H (base em 672
// quando encostada a barra, como a antiga base 10+662). Os
// tetos vem DEPOIS dos minimos: se min_h passar do espaco
// util abaixo da barra, ganha o limite da barra. y maximo
// fica 640 (672-32: titulo visivel acima do dock): a barra
// so encolhe a area por cima, o dock/base nao mudam, e
// arrastar para baixo nao encolhe a janela (como antes).
app_set_geom:
    stp     x19, x30, [sp, #-48]!
    stp     x20, x21, [sp, #16]
    stp     x22, x23, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    cmp     w0, #APP_PIA
    b.ge    1f
    bl      pia_slot_for_window
    cmp     w0, #0
    b.lt    2f
1:  adrp    x5, pia_wm_min_w_arr
    add     x5, x5, :lo12:pia_wm_min_w_arr
    ldr     w6, [x5, x19, lsl #2]
    adrp    x5, pia_wm_min_h_arr
    add     x5, x5, :lo12:pia_wm_min_h_arr
    ldr     w7, [x5, x19, lsl #2]
    cbnz    w6, 3f
2:  adrp    x5, app_mins
    add     x5, x5, :lo12:app_mins
    add     x5, x5, w19, uxtw #3
    ldp     w6, w7, [x5]
3:  cmp     w22, w6
    b.ge    1f
    mov     w22, w6
1:  cmp     w23, w7
    b.ge    1f
    mov     w23, w7
1:  cmp     w22, #1000
    b.le    1f
    mov     w22, #1000
1:  cmp     w23, #672-TOPBAR_H
    b.le    1f
    mov     w23, #672-TOPBAR_H
1:  mov     w6, #140
    sub     w6, w6, w22
    cmp     w20, w6
    b.ge    1f
    mov     w20, w6
1:  cmp     w20, #884
    b.le    1f
    mov     w20, #884
1:  cmp     w21, #TOPBAR_H
    b.ge    1f
    mov     w21, #TOPBAR_H
1:  cmp     w21, #640
    b.le    1f
    mov     w21, #640
1:  adrp    x5, win_cur
    add     x5, x5, :lo12:win_cur
    add     x5, x5, w19, uxtw #4
    stp     w20, w21, [x5]
    stp     w22, w23, [x5, #8]
    // janela .pia: registar resize p/ despachar em ponto
    // seguro (tick/mouse_up/maximizar), nao no arrasto
    cmp     w19, #APP_PIA
    b.ge    4f
    mov     w0, w19
    bl      pia_slot_for_window
    cmp     w0, #0
    b.lt    9f
4:  adrp    x5, pia_wm_resize_w_arr
    add     x5, x5, :lo12:pia_wm_resize_w_arr
    sub     w6, w22, #16
    str     w6, [x5, x19, lsl #2]
    adrp    x5, pia_wm_resize_h_arr
    add     x5, x5, :lo12:pia_wm_resize_h_arr
    sub     w6, w23, #44
    str     w6, [x5, x19, lsl #2]
    adrp    x5, pia_wm_resize_pending_arr
    add     x5, x5, :lo12:pia_wm_resize_pending_arr
    mov     w6, #1
    str     w6, [x5, x19, lsl #2]
    adrp    x5, pia_wm_resize_w
    add     x5, x5, :lo12:pia_wm_resize_w
    sub     w6, w22, #16
    str     w6, [x5]
    adrp    x5, pia_wm_resize_h
    add     x5, x5, :lo12:pia_wm_resize_h
    sub     w6, w23, #44
    str     w6, [x5]
    adrp    x5, pia_wm_resize_pending
    add     x5, x5, :lo12:pia_wm_resize_pending
    mov     w6, #1
    str     w6, [x5]
9:  ldp     x22, x23, [sp, #32]
    ldp     x20, x21, [sp, #16]
    ldp     x19, x30, [sp], #48
    ret
app_is_open:                        // w0=id -> w0=0/1
    adrp    x1, app_open
    add     x1, x1, :lo12:app_open
    ldrb    w0, [x1, x0]
    ret
app_is_min:                         // w0=id -> w0=0/1
    adrp    x1, win_min
    add     x1, x1, :lo12:win_min
    ldrb    w0, [x1, x0]
    ret
app_topmost:                        // -> id visivel do topo ou -1
    adrp    x0, app_order
    add     x0, x0, :lo12:app_order
    mov     w1, #WIN_COUNT
1:  cbz     w1, 2f
    sub     w1, w1, #1
    ldrb    w2, [x0, x1]
    adrp    x3, app_open
    add     x3, x3, :lo12:app_open
    ldrb    w4, [x3, x2]
    cbz     w4, 1b
    adrp    x3, win_min
    add     x3, x3, :lo12:win_min
    ldrb    w4, [x3, x2]
    cbnz    w4, 1b
    mov     w0, w2
    ret
2:  mov     w0, #-1
    ret
// app_raise: w0=id. Fabrica nao instalada nao abre
// (protegidos abrem sempre: sao o caminho de reparacao);
// fabrica .pia standalone carrega o pacote na sua janela.
app_raise:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #0
    b.lt    9f
    cmp     w19, #WIN_COUNT
    b.ge    9f
    cmp     w19, #APP_COUNT
    b.ge    8f                      // generica: ja lancada
    cmp     w19, #APP_FILES
    b.eq    8f                      // protegidos
    cmp     w19, #APP_TRASH
    b.eq    8f
    cmp     w19, #APP_SETTINGS
    b.eq    8f
    mov     w0, w19
    bl      pia_wm_factory_installed
    cbnz    w0, 1f
    adrp    x0, str_pia_nao_instalado
    add     x0, x0, :lo12:str_pia_nao_instalado
    bl      pia_wm_toast
    b       9f
1:  mov     w0, w19
    bl      pia_wm_factory_entry
    cbz     x0, 8f                  // pre-arranque: direto
    ldr     w1, [x0, #84]           // tipo
    cbnz    w1, 8f                  // interno: direto
    mov     w0, w19
    bl      pia_slot_for_window
    cmp     w0, #0
    b.ge    8f                      // ja aberto: focar
    mov     w0, w19
    bl      pia_wm_factory_entry
    bl      pia_wm_open_by_name      // nome na entrada
    b       9f
8:  mov     w0, w19
    bl      app_raise_raw
9:  ldp     x19, x30, [sp], #16
    ret
// app_raise_raw: abre/restaura, topo, foco; anima se nova
app_raise_raw:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x1, app_open
    add     x1, x1, :lo12:app_open
    ldrb    w2, [x1, x0]
    adrp    x1, win_min
    add     x1, x1, :lo12:win_min
    ldrb    w3, [x1, x0]
    orr     w2, w2, w3              // w2=1 se ja visivel? (min=1)
    // animar se estava fechada (open=0) ou minimizada (min=1)
    adrp    x1, app_open
    add     x1, x1, :lo12:app_open
    ldrb    w2, [x1, x19]
    cbz     w2, 1f
    adrp    x1, win_min
    add     x1, x1, :lo12:win_min
    ldrb    w2, [x1, x19]
    cbz     w2, 2f
1:  mov     w2, #1
    b       3f
2:  mov     w2, #0
3:  str     w2, [sp, #-16]!
    mov     w0, w19
    adrp    x1, app_open
    add     x1, x1, :lo12:app_open
    mov     w2, #1
    strb    w2, [x1, x0]
    adrp    x1, win_min
    add     x1, x1, :lo12:win_min
    strb    wzr, [x1, x0]
    adrp    x1, gui_focus
    add     x1, x1, :lo12:gui_focus
    str     w0, [x1]
    adrp    x1, app_order
    add     x1, x1, :lo12:app_order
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
    adrp    x1, gui_ready
    add     x1, x1, :lo12:gui_ready
    ldr     w1, [x1]
    cbz     w1, 9f
    adrp    x1, launchpad_open
    add     x1, x1, :lo12:launchpad_open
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
    adrp    x1, app_open
    add     x1, x1, :lo12:app_open
    strb    wzr, [x1, x0]
    adrp    x1, win_min
    add     x1, x1, :lo12:win_min
    strb    wzr, [x1, x0]
    adrp    x1, win_max
    add     x1, x1, :lo12:win_max
    strb    wzr, [x1, x0]
    bl      app_topmost
    adrp    x1, gui_focus
    add     x1, x1, :lo12:gui_focus
    str     w0, [x1]
    ldp     x29, x30, [sp], #16
    ret
// app_minimize: w0=id (anima a descer, some, foco seguinte)
app_minimize:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x1, gui_ready
    add     x1, x1, :lo12:gui_ready
    ldr     w1, [x1]
    cbz     w1, 1f
    mov     w0, w19
    mov     w1, #1                  // minimizar: desce
    bl      wm_animate
1:  adrp    x1, win_min
    add     x1, x1, :lo12:win_min
    mov     w2, #1
    strb    w2, [x1, x19]
    bl      app_topmost
    adrp    x1, gui_focus
    add     x1, x1, :lo12:gui_focus
    str     w0, [x1]
    ldp     x19, x30, [sp], #16
    ret
// app_toggle_max: w0=id
app_toggle_max:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x1, win_max
    add     x1, x1, :lo12:win_max
    ldrb    w2, [x1, x0]
    cbnz    w2, 1f
    // maximizar: guardar atual, ocupar area util
    bl      app_geom
    adrp    x5, win_saved
    add     x5, x5, :lo12:win_saved
    add     x5, x5, w19, uxtw #4
    stp     w0, w1, [x5]
    stp     w2, w3, [x5, #8]
    adrp    x1, win_max
    add     x1, x1, :lo12:win_max
    mov     w2, #1
    strb    w2, [x1, x19]
    mov     w0, w19
    mov     w1, #12
    mov     w2, #TOPBAR_H+10       // margem de 10 sob a barra
    mov     w3, #1000
    mov     w4, #672-TOPBAR_H-10   // base continua em 672
    bl      app_set_geom
    b       9f
1:  // restaurar guardada
    adrp    x1, win_max
    add     x1, x1, :lo12:win_max
    strb    wzr, [x1, x19]
    adrp    x5, win_saved
    add     x5, x5, :lo12:win_saved
    add     x5, x5, w19, uxtw #4
    ldp     w1, w2, [x5]
    ldp     w3, w4, [x5, #8]
    mov     w0, w19
    bl      app_set_geom
9:  mov     w0, w19
    bl      pia_wm_is_pia_window
    cbz     w0, 8f
    mov     w0, w19
    bl      pia_wm_flush_resize_window
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret
// app_restore_default: w0=id; volta a posicao/tamanho
// padrao da janela (sai de maximizada/minimizada)
app_restore_default:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x1, win_max
    add     x1, x1, :lo12:win_max
    strb    wzr, [x1, x19]
    adrp    x1, win_min
    add     x1, x1, :lo12:win_min
    strb    wzr, [x1, x19]
    mov     w0, w19
    bl      app_def_geom            // w0=x w1=y w2=w w3=h
    mov     w20, w0
    mov     w21, w1
    mov     w22, w2
    mov     w4, w3
    mov     w3, w22
    mov     w2, w21
    mov     w1, w20
    mov     w0, w19
    bl      app_set_geom
    mov     w0, w19
    bl      pia_wm_is_pia_window
    cbz     w0, 8f
    mov     w0, w19
    bl      pia_wm_flush_resize_window
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

apps_init_state:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
1:  cmp     w19, #WIN_COUNT
    b.ge    2f
    adrp    x0, app_order
    add     x0, x0, :lo12:app_order
    strb    w19, [x0, x19]
    adrp    x0, app_open
    add     x0, x0, :lo12:app_open
    strb    wzr, [x0, x19]
    adrp    x0, win_min
    add     x0, x0, :lo12:win_min
    strb    wzr, [x0, x19]
    adrp    x0, win_max
    add     x0, x0, :lo12:win_max
    strb    wzr, [x0, x19]
    // geometria inicial tambem clampada (barra superior
    // incluida): app_geoms futuras nao nascem sob a barra
    mov     w0, w19
    bl      app_def_geom            // w0=x w1=y w2=w w3=h
    mov     w4, w3
    mov     w3, w2
    mov     w2, w1
    mov     w1, w0
    mov     w0, w19
    bl      app_set_geom            // escreve win_cur clampado
    mov     w0, w19
    bl      app_geom                // reler ja clampado
    adrp    x5, win_saved
    add     x5, x5, :lo12:win_saved
    add     x5, x5, w19, uxtw #4
    stp     w0, w1, [x5]
    stp     w2, w3, [x5, #8]
    // app_set_geom marca resize pendente nas genericas .pia;
    // no arranque nenhuma esta aberta, limpar o aviso
    adrp    x5, pia_wm_resize_pending_arr
    add     x5, x5, :lo12:pia_wm_resize_pending_arr
    str     wzr, [x5, x19, lsl #2]
    adrp    x5, pia_wm_resize_pending
    add     x5, x5, :lo12:pia_wm_resize_pending
    str     wzr, [x5]
    add     w19, w19, #1
    b       1b
2:  // v0.8: provisionar apps de fabrica (1a vez) e ler a
    // lista instalada antes do dock/gaveta.
    bl      pia_factory_ensure
    bl      pia_wm_refresh
    adrp    x0, pia_wm_ready
    add     x0, x0, :lo12:pia_wm_ready
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    mov     w1, #-1
    str     w1, [x0]
    bl      dock_load_config
    bl      trash_refresh        // contagem p/ icone da lixeira
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    str     wzr, [x0]
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    str     wzr, [x0]
    adrp    x0, dock_hover
    add     x0, x0, :lo12:dock_hover
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
    str     wzr, [x0]
    adrp    x0, drag_active
    add     x0, x0, :lo12:drag_active
    str     wzr, [x0]
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    str     wzr, [x0]
    bl      dock_rebuild
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// v0.8: janelas do sistema para apps .pia (pia.S,
// docs/PIA.md). Ate 4 instancias abertas; fabrica .pia
// usa a janela do seu id, utilizador janelas genericas
// 21..24. A gaveta lista so o instalado (pia_wm_list).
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
// + icones para cache. A lista e a gaveta: apps de fabrica
// instalados (por id) e depois os do utilizador. Chamado
// no arranque (apos pia_factory_ensure), ao abrir a gaveta
// e apos instalar/desinstalar/restaurar.
pia_wm_refresh:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, pia_wm_list
    add     x0, x0, :lo12:pia_wm_list
    mov     w1, #(PIA_WM_MAX*96/8)
1:  str     xzr, [x0], #8
    subs    w1, w1, #1
    b.ne    1b
    adrp    x0, pia_wm_list
    add     x0, x0, :lo12:pia_wm_list
    mov     w1, #PIA_WM_MAX
    bl      pia_list
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, #PIA_WM_MAX
    b.le    1f
    mov     w0, #PIA_WM_MAX
1:  mov     w19, w0
    // Defesa (v0.7): sem SD, sd.S pode devolver contagem
    // fantasma com a lista vazia; so contam entradas
    // iniciais com nome nao vazio.
    mov     w20, #0
1:  cmp     w20, w19
    b.ge    2f
    mov     w0, #96
    mul     w0, w20, w0
    adrp    x1, pia_wm_list
    add     x1, x1, :lo12:pia_wm_list
    ldrb    w0, [x1, w0, uxtw]
    cbz     w0, 2f
    add     w20, w20, #1
    b       1b
2:  mov     w19, w20
    adrp    x0, pia_wm_count
    add     x0, x0, :lo12:pia_wm_count
    str     w19, [x0]
    mov     w20, #0
1:  cmp     w20, w19
    b.ge    9f
    mov     w0, #96
    mul     w0, w20, w0
    adrp    x21, pia_wm_list
    add     x21, x21, :lo12:pia_wm_list
    add     x21, x21, w0, uxtw
    ldr     w0, [x21, #56]          // icone_w
    cbz     w0, 2f
    mov     x0, x21
    mov     w1, #16384
    mul     w1, w20, w1
    adrp    x22, pia_wm_icons
    add     x22, x22, :lo12:pia_wm_icons
    add     x1, x22, w1, uxtw
    mov     w2, #16384
    bl      pia_read_icon
    cmp     w0, #0
    b.gt    3f
2:  mov     w0, #0
3:  adrp    x1, pia_wm_icon_dims
    add     x1, x1, :lo12:pia_wm_icon_dims
    str     w0, [x1, x20, lsl #2]
    add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_wm_total: entradas da gaveta (instaladas)
pia_wm_total:
    adrp    x0, pia_wm_count
    add     x0, x0, :lo12:pia_wm_count
    ldr     w0, [x0]
    ret
// pia_wm_pages: paginas da gaveta (4x2 por pagina)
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

// pia_wm_entry: w0=indice -> x0=entrada da lista ou 0
pia_wm_entry:
    cmp     w0, #0
    b.lt    9f
    adrp    x1, pia_wm_count
    add     x1, x1, :lo12:pia_wm_count
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    mov     w1, #96
    mul     w0, w0, w1
    adrp    x1, pia_wm_list
    add     x1, x1, :lo12:pia_wm_list
    add     x0, x1, w0, uxtw
    ret
9:  mov     x0, #0
    ret

// pia_wm_factory_entry: w0=id do sistema -> x0=entrada/0
pia_wm_factory_entry:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, #0
1:  adrp    x0, pia_wm_count
    add     x0, x0, :lo12:pia_wm_count
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    9f
    mov     w0, w20
    bl      pia_wm_entry
    ldr     w1, [x0, #72]           // origem
    cmp     w1, #1
    b.ne    2f
    ldr     w1, [x0, #76]           // id_sistema
    cmp     w1, w19
    b.eq    8f
2:  add     w20, w20, #1
    b       1b
9:  mov     x0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// pia_wm_factory_installed: w0=id -> w0=1 instalado.
// Antes do arranque da GUI (pia_wm_ready=0) nao bloqueia.
pia_wm_factory_installed:
    stp     x29, x30, [sp, #-16]!
    adrp    x1, pia_wm_ready
    add     x1, x1, :lo12:pia_wm_ready
    ldr     w1, [x1]
    cbz     w1, 8f
    bl      pia_wm_factory_entry
    cmp     x0, #0
    cset    w0, ne
    b       9f
8:  mov     w0, #1
9:  ldp     x29, x30, [sp], #16
    ret

// pia_wm_entry_pin_id: w0=indice -> id p/ fixar no dock
// (fabrica: o id do sistema; utilizador: slot generico)
pia_wm_entry_pin_id:
    stp     x29, x30, [sp, #-16]!
    bl      pia_wm_entry
    cbz     x0, 9f
    ldr     w1, [x0, #72]
    cmp     w1, #1
    b.ne    9f
    ldr     w0, [x0, #76]
    b       8f
9:  mov     w0, #APP_PIA
8:  ldp     x29, x30, [sp], #16
    ret

// pia_wm_is_pia_window: w0=janela -> 1 se conteudo .pia
// (generica 21..24 ou de fabrica standalone aberta)
pia_wm_is_pia_window:
    cmp     w0, #APP_PIA
    b.ge    8f
    stp     x29, x30, [sp, #-16]!
    bl      pia_slot_for_window
    cmp     w0, #0
    cset    w0, ge
    ldp     x29, x30, [sp], #16
    ret
8:  mov     w0, #1
    ret

// pia_wm_select_window: w0=janela -> w0=slot ou -1
// (seleciona a instancia: espelho pia_current_*)
pia_wm_select_window:
    stp     x29, x30, [sp, #-32]!
    bl      pia_slot_for_window
    cmp     w0, #0
    b.lt    9f
    str     w0, [sp, #16]
    bl      pia_select_slot
    ldr     w0, [sp, #16]
9:  ldp     x29, x30, [sp], #32
    ret

// pia_wm_label: w0=indice -> x0=nome Latin-1 (buffer unico)
pia_wm_label:
    stp     x29, x30, [sp, #-16]!
    bl      pia_wm_entry
    cbz     x0, 9f
    adrp    x1, pia_wm_label_buf
    add     x1, x1, :lo12:pia_wm_label_buf
    mov     w2, #64
    bl      pia_utf8_para_latin1
    adrp    x0, pia_wm_label_buf
    add     x0, x0, :lo12:pia_wm_label_buf
    b       8f
9:  adrp    x0, str_app_pia
    add     x0, x0, :lo12:str_app_pia
8:  ldp     x29, x30, [sp], #16
    ret

// pia_wm_is_running_idx: w0=indice -> 1 se aberto
pia_wm_is_running_idx:
    stp     x19, x30, [sp, #-16]!
    bl      pia_wm_entry
    cbz     x0, 9f
    mov     x19, x0
    ldr     w0, [x19, #72]
    cmp     w0, #1
    b.ne    1f
    ldr     w0, [x19, #76]
    bl      app_is_open
    cbnz    w0, 8f
1:  mov     x0, x19
    bl      pia_find_running
    cmp     w0, #0
    cset    w0, ge
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_title_ptr_win: w0=janela -> titulo Latin-1
pia_wm_title_ptr_win:
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #WIN_COUNT
    b.ge    9f
    adrp    x1, pia_wm_titles
    add     x1, x1, :lo12:pia_wm_titles
    mov     w2, #64
    mul     w0, w0, w2
    add     x0, x1, w0, uxtw
    ldrb    w1, [x0]
    cbnz    w1, 8f
9:  adrp    x0, str_app_pia
    add     x0, x0, :lo12:str_app_pia
8:  ret
// pia_wm_title_ptr: titulo do app .pia selecionado
pia_wm_title_ptr:
    adrp    x0, pia_wm_title
    add     x0, x0, :lo12:pia_wm_title
    ldrb    w1, [x0]
    cbnz    w1, 1f
    adrp    x0, str_app_pia
    add     x0, x0, :lo12:str_app_pia
1:  ret

// ---- toast simples (notificacoes e erros) ----
pia_wm_toast:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x1, pia_wm_toast_buf
    add     x1, x1, :lo12:pia_wm_toast_buf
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
    adrp    x1, pia_wm_toast_until
    add     x1, x1, :lo12:pia_wm_toast_until
    str     x0, [x1]
    adrp    x1, pia_wm_toast_shown
    add     x1, x1, :lo12:pia_wm_toast_shown
    str     wzr, [x1]
    ldp     x19, x30, [sp], #16
    ret
pia_wm_toast_error:
    stp     x29, x30, [sp, #-16]!
    bl      pia_error_text
    bl      pia_wm_toast
    ldp     x29, x30, [sp], #16
    ret
pia_wm_check_notification:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, pia_notification_pending
    add     x0, x0, :lo12:pia_notification_pending
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, pia_wm_toast_buf
    add     x0, x0, :lo12:pia_wm_toast_buf
    mov     w1, #128
    bl      pia_notification_take
    cbz     w0, 9f
    bl      uptime_seconds
    add     x0, x0, #4
    adrp    x1, pia_wm_toast_until
    add     x1, x1, :lo12:pia_wm_toast_until
    str     x0, [x1]
    adrp    x1, pia_wm_toast_shown
    add     x1, x1, :lo12:pia_wm_toast_shown
    str     wzr, [x1]
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x29, x30, [sp], #16
    ret
pia_wm_draw_toast:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, pia_wm_toast_buf
    add     x0, x0, :lo12:pia_wm_toast_buf
    ldrb    w1, [x0]
    cbz     w1, 9f
    bl      uptime_seconds
    adrp    x1, pia_wm_toast_until
    add     x1, x1, :lo12:pia_wm_toast_until
    ldr     x1, [x1]
    cmp     x0, x1
    b.ge    9f
    adrp    x0, pia_wm_toast_shown
    add     x0, x0, :lo12:pia_wm_toast_shown
    mov     w1, #1
    str     w1, [x0]
    bl      clip_set_full
    adrp    x0, pia_wm_toast_buf
    add     x0, x0, :lo12:pia_wm_toast_buf
    bl      text_width
    mov     w19, w0
    add     w20, w19, #40
    cmp     w20, #920
    b.le    1f
    mov     w20, #920
1:  mov     w0, #1024
    sub     w0, w0, w20
    lsr     w21, w0, #1
    add     w0, w21, #2
    mov     w1, #18
    mov     w2, w20
    mov     w3, #36
    mov     w4, #18
    movz    w5, #8235
    movk    w5, #4, lsl #16
    mov     w6, #110
    bl      blend_rounded_rect
    mov     w0, w21
    mov     w1, #14
    mov     w2, w20
    mov     w3, #36
    mov     w4, #18
    movz    w5, #35486
    movk    w5, #46, lsl #16
    movz    w6, #11834
    movk    w6, #10, lsl #16
    bl      gradient_rounded_rect
    add     w0, w21, #1
    mov     w1, #15
    sub     w2, w20, #2
    mov     w3, #34
    mov     w4, #17
    movz    w5, #13892
    movk    w5, #17, lsl #16
    movz    w6, #9777
    movk    w6, #7, lsl #16
    bl      gradient_rounded_rect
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
    adrp    x2, pia_wm_toast_buf
    add     x2, x2, :lo12:pia_wm_toast_buf
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_t
    bl      clip_set_full
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---- icone bitmap ARGB8888 escalado ----
pia_wm_draw_bitmap:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    cbz     w20, 9f
    cbz     w21, 9f
    cbz     w24, 9f
    mov     w25, #0
1:  cmp     w25, w24
    b.ge    9f
    mul     w0, w25, w21
    udiv    w0, w0, w24
    mul     w26, w0, w20
    str     w26, [sp, #72]
    mov     w26, #0
2:  cmp     w26, w24
    b.ge    3f
    mul     w0, w26, w20
    udiv    w0, w0, w24
    ldr     w1, [sp, #72]
    add     w0, w0, w1
    ldr     w0, [x19, w0, uxtw #2]
    lsr     w3, w0, #24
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
// pia_wm_draw_win_icon: w0=janela w1=x w2=y w3=tamanho
pia_wm_draw_win_icon:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    cmp     w19, #APP_PIA
    b.lt    9f
    cmp     w19, #WIN_COUNT
    b.ge    9f
    adrp    x0, pia_wm_win_icon_dims
    add     x0, x0, :lo12:pia_wm_win_icon_dims
    ldr     w0, [x0, x19, lsl #2]
    cbz     w0, 9f
    lsr     w1, w0, #16
    and     w2, w0, #0xFFFF
    sub     w0, w19, #APP_PIA
    mov     w3, #16384
    mul     w0, w0, w3
    adrp    x3, pia_wm_win_icons
    add     x3, x3, :lo12:pia_wm_win_icons
    add     x0, x3, w0, uxtw
    mov     w3, w20
    mov     w4, w21
    mov     w5, w22
    bl      pia_wm_draw_bitmap
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret
// pia_wm_draw_cur_icon: w0=x w1=y w2=tamanho (selecionado)
pia_wm_draw_cur_icon:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    str     w2, [sp, #24]
    adrp    x0, pia_wm_cur_icon_dims
    add     x0, x0, :lo12:pia_wm_cur_icon_dims
    ldr     w0, [x0]
    cbz     w0, 9f
    lsr     w1, w0, #16
    and     w2, w0, #0xFFFF
    adrp    x0, pia_wm_cur_icon
    add     x0, x0, :lo12:pia_wm_cur_icon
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
    adrp    x0, pia_wm_icon_dims
    add     x0, x0, :lo12:pia_wm_icon_dims
    ldr     w0, [x0, x19, lsl #2]
    cbz     w0, 9f
    lsr     w1, w0, #16
    and     w2, w0, #0xFFFF
    mov     w3, #16384
    mul     w3, w19, w3
    adrp    x0, pia_wm_icons
    add     x0, x0, :lo12:pia_wm_icons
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
// Fabrica interno: abre o modulo interno. Fabrica .pia:
// janela do seu id. Utilizador: janela generica livre.
// Ja aberto: foca. Ate 4 instancias .pia ao mesmo tempo.
pia_wm_open_by_name:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // nome
    bl      pia_find_running
    cmp     w0, #0
    b.lt    1f
    bl      pia_slot_window_id
    cmp     w0, #0
    b.lt    1f
    bl      app_raise_raw
    bl      dock_rebuild
    mov     w0, #0
    b       9f
1:  // entrada na lista (fabrica/utilizador, tipo, id)
    mov     x20, #0                 // entrada
    mov     w21, #0                 // i
2:  adrp    x0, pia_wm_count
    add     x0, x0, :lo12:pia_wm_count
    ldr     w0, [x0]
    cmp     w21, w0
    b.ge    3f
    mov     w0, w21
    bl      pia_wm_entry
    mov     x20, x0
    mov     x1, x19
    bl      strcmp
    cbz     w0, 3f
    mov     x20, #0
    add     w21, w21, #1
    b       2b
3:  cbz     x20, 4f
    ldr     w0, [x20, #72]
    cmp     w0, #1
    b.ne    4f
    ldr     w0, [x20, #84]          // tipo interno?
    cmp     w0, #1
    b.ne    4f
    ldr     w21, [x20, #76]         // id do sistema
    mov     w0, w21
    bl      app_raise_raw
    mov     w0, w21
    bl      app_on_open
    bl      dock_rebuild
    mov     w0, #0
    b       9f
4:  mov     x0, x19
    bl      pia_launch
    cbnz    w0, 8f
    bl      pia_current_slot_get
    mov     w22, w0                 // slot
    // janela: fabrica .pia usa o id; resto generica livre
    mov     w23, #-1                // janela
    cbz     x20, 5f
    ldr     w0, [x20, #72]
    cmp     w0, #1
    b.ne    5f
    ldr     w23, [x20, #76]
    b       6f
5:  mov     w23, #APP_PIA
51: cmp     w23, #WIN_COUNT
    b.ge    52f
    mov     w0, w23
    bl      pia_slot_for_window
    cmp     w0, #0
    b.lt    6f
    add     w23, w23, #1
    b       51b
52: bl      pia_unload
    mov     w0, #-11
    b       8f
6:  mov     w0, w22
    mov     w1, w23
    bl      pia_set_window_id
    // titulo Latin-1 (janela + espelho)
    adrp    x0, pia_current_info
    add     x0, x0, :lo12:pia_current_info
    adrp    x1, pia_wm_titles
    add     x1, x1, :lo12:pia_wm_titles
    mov     w2, #64
    mul     w2, w23, w2
    add     x1, x1, w2, uxtw
    mov     w2, #64
    bl      pia_utf8_para_latin1
    adrp    x0, pia_current_info
    add     x0, x0, :lo12:pia_current_info
    adrp    x1, pia_wm_title
    add     x1, x1, :lo12:pia_wm_title
    mov     w2, #64
    bl      pia_utf8_para_latin1
    // icone (generica: cache por janela; espelho sempre)
    adrp    x0, pia_wm_win_icon_dims
    add     x0, x0, :lo12:pia_wm_win_icon_dims
    str     wzr, [x0, x23, lsl #2]
    adrp    x0, pia_wm_cur_icon_dims
    add     x0, x0, :lo12:pia_wm_cur_icon_dims
    str     wzr, [x0]
    mov     x0, x19
    adrp    x1, pia_wm_cur_icon
    add     x1, x1, :lo12:pia_wm_cur_icon
    mov     w2, #16384
    bl      pia_read_icon
    cmp     w0, #0
    b.le    61f
    adrp    x1, pia_wm_cur_icon_dims
    add     x1, x1, :lo12:pia_wm_cur_icon_dims
    str     w0, [x1]
    cmp     w23, #APP_PIA
    b.lt    61f
    adrp    x1, pia_wm_win_icon_dims
    add     x1, x1, :lo12:pia_wm_win_icon_dims
    str     w0, [x1, x23, lsl #2]
    sub     w0, w23, #APP_PIA
    mov     w1, #16384
    mul     w0, w0, w1
    adrp    x1, pia_wm_win_icons
    add     x1, x1, :lo12:pia_wm_win_icons
    add     x0, x1, w0, uxtw
    adrp    x1, pia_wm_cur_icon
    add     x1, x1, :lo12:pia_wm_cur_icon
    mov     x2, #16384
    bl      pia_memcpy
61: // tamanho/minimos do desc (conteudo -> janela +16/+44)
    adrp    x24, pia_current_desc
    add     x24, x24, :lo12:pia_current_desc
    ldr     w21, [x24, #4]
    add     w21, w21, #16           // largura janela
    str     w21, [sp, #56]
    ldr     w21, [x24, #8]
    add     w21, w21, #44           // altura janela
    str     w21, [sp, #60]
    ldr     w0, [x24, #12]
    cmp     w0, #120
    b.ge    62f
    mov     w0, #240
62: add     w0, w0, #16
    cmp     w0, #1000
    b.le    62f
    mov     w0, #1000
62: adrp    x1, pia_wm_min_w_arr
    add     x1, x1, :lo12:pia_wm_min_w_arr
    str     w0, [x1, x23, lsl #2]
    adrp    x1, pia_wm_min_w
    add     x1, x1, :lo12:pia_wm_min_w
    str     w0, [x1]
    ldr     w0, [x24, #16]
    cmp     w0, #80
    b.ge    62f
    mov     w0, #160
62: add     w0, w0, #44
    cmp     w0, #672-TOPBAR_H      // min_h cabe sob a barra
    b.le    62f
    mov     w0, #672-TOPBAR_H
62: adrp    x1, pia_wm_min_h_arr
    add     x1, x1, :lo12:pia_wm_min_h_arr
    str     w0, [x1, x23, lsl #2]
    adrp    x1, pia_wm_min_h
    add     x1, x1, :lo12:pia_wm_min_h
    str     w0, [x1]
    // posicao: fabrica na geometria inicial do id;
    // generica centrada com cascata por slot
    cmp     w23, #APP_PIA
    b.ge    63f
    mov     w0, w23
    bl      app_def_geom            // x y w h (so x,y)
    mov     w2, w1                  // y
    mov     w1, w0                  // x
    b       64f
63: ldr     w21, [sp, #56]
    mov     w0, #1024
    sub     w0, w0, w21
    lsr     w1, w0, #1
    mov     w0, #28
    mul     w0, w22, w0
    add     w1, w1, w0
    ldr     w21, [sp, #60]
    mov     w0, #672-TOPBAR_H      // centrar entre barra e dock
    sub     w0, w0, w21
    asr     w2, w0, #1             // com sinal: alta demais -> topo
    add     w2, w2, #TOPBAR_H
    mov     w0, #22
    mul     w0, w22, w0
    add     w2, w2, w0
    cmp     w2, #TOPBAR_H
    b.ge    64f
    mov     w2, #TOPBAR_H
64: adrp    x0, win_max
    add     x0, x0, :lo12:win_max
    strb    wzr, [x0, x23]
    adrp    x0, win_min
    add     x0, x0, :lo12:win_min
    strb    wzr, [x0, x23]
    mov     w0, w23
    ldr     w3, [sp, #56]
    ldr     w4, [sp, #60]
    bl      app_set_geom
    adrp    x0, pia_wm_resize_pending_arr
    add     x0, x0, :lo12:pia_wm_resize_pending_arr
    str     wzr, [x0, x23, lsl #2]
    adrp    x0, pia_wm_resize_pending
    add     x0, x0, :lo12:pia_wm_resize_pending
    str     wzr, [x0]
    adrp    x0, pia_wm_last_tick_arr
    add     x0, x0, :lo12:pia_wm_last_tick_arr
    str     xzr, [x0, x22, lsl #3]
    adrp    x0, pia_wm_last_tick
    add     x0, x0, :lo12:pia_wm_last_tick
    str     xzr, [x0]
    mov     w0, w23
    bl      app_raise_raw
    bl      dock_rebuild
    bl      pia_wm_check_notification
    mov     w0, #0
    b       9f
8:  str     w0, [sp, #64]
    bl      pia_wm_toast_error
    ldr     w0, [sp, #64]
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// pia_wm_open_index: w0=indice da gaveta -> w0=0/erro
pia_wm_open_index:
    stp     x19, x30, [sp, #-16]!
    bl      pia_wm_entry
    cbz     x0, 9f
    bl      pia_wm_open_by_name
    b       8f
9:  mov     w0, #-9
8:  ldp     x19, x30, [sp], #16
    ret

// pia_wm_close_window: w0=janela w1=1 forcado -> w0=1 fechou
pia_wm_close_window:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0                 // janela
    mov     w20, w1                 // forcado
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    2f                      // sem instancia: so janela
    bl      pia_dispatch_fechar
    cbnz    w20, 1f
    cbnz    w0, 1f
    adrp    x0, pia_close_requested
    add     x0, x0, :lo12:pia_close_requested
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, str_pia_veto
    add     x0, x0, :lo12:str_pia_veto
    bl      pia_wm_toast
    mov     w0, #0
    b       9f
1:  bl      pia_unload
2:  mov     w0, w19
    bl      app_close
    adrp    x0, pia_wm_titles
    add     x0, x0, :lo12:pia_wm_titles
    mov     w1, #64
    mul     w1, w19, w1
    strb    wzr, [x0, w1, uxtw]
    adrp    x0, pia_wm_win_icon_dims
    add     x0, x0, :lo12:pia_wm_win_icon_dims
    str     wzr, [x0, x19, lsl #2]
    adrp    x0, pia_wm_resize_pending_arr
    add     x0, x0, :lo12:pia_wm_resize_pending_arr
    str     wzr, [x0, x19, lsl #2]
    bl      dock_rebuild
    bl      pia_wm_check_notification
    mov     w0, #1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// pia_wm_close: w0=1 forcado; fecha a instancia selecionada
pia_wm_close:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      pia_current_slot_get
    bl      pia_slot_window_id
    cmp     w0, #0
    b.ge    1f
    mov     w0, #APP_PIA
1:  mov     w1, w19
    bl      pia_wm_close_window
    ldp     x19, x30, [sp], #16
    ret

// pia_wm_after_event_window: w0=janela w1=retorno -> 1 fechou
pia_wm_after_event_window:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    bl      pia_wm_check_notification
    cmp     w20, #2
    b.eq    1f
    mov     w0, w19
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    9f
    adrp    x0, pia_close_requested
    add     x0, x0, :lo12:pia_close_requested
    ldr     w0, [x0]
    cbz     w0, 9f
1:  mov     w0, w19
    mov     w1, #1
    bl      pia_wm_close_window
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
  ldp     x19, x20, [sp], #32
    ret
// pia_wm_after_event: w0=retorno (janela selecionada)
pia_wm_after_event:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      pia_current_slot_get
    bl      pia_slot_window_id
    cmp     w0, #0
    b.ge    1f
    mov     w0, #APP_PIA
1:  mov     w1, w19
    bl      pia_wm_after_event_window
    ldp     x19, x30, [sp], #16
    ret

// pia_wm_flush_resize_window: w0=janela -> w0=ret w1=fechou
pia_wm_flush_resize_window:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, pia_wm_resize_pending_arr
    add     x0, x0, :lo12:pia_wm_resize_pending_arr
    ldr     w0, [x0, x19, lsl #2]
    cbz     w0, 9f
    adrp    x0, pia_wm_resize_pending_arr
    add     x0, x0, :lo12:pia_wm_resize_pending_arr
    str     wzr, [x0, x19, lsl #2]
    mov     w0, w19
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    9f
    adrp    x0, pia_wm_resize_w_arr
    add     x0, x0, :lo12:pia_wm_resize_w_arr
    ldr     w0, [x0, x19, lsl #2]
    adrp    x1, pia_wm_resize_h_arr
    add     x1, x1, :lo12:pia_wm_resize_h_arr
    ldr     w1, [x1, x19, lsl #2]
    bl      pia_dispatch_redimensionar
    mov     w20, w0
    mov     w0, w19
    mov     w1, w20
    bl      pia_wm_after_event_window
    mov     w1, w0
    mov     w0, w20
    b       8f
9:  mov     w0, #0
    mov     w1, #0
8:  ldr     x30, [sp, #16]
     ldp     x19, x20, [sp], #32
    ret
// pia_wm_flush_resize: todas as janelas .pia
pia_wm_flush_resize:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, #0                 // janela
    mov     w20, #0                 // retorno
    mov     w21, #0                 // fechou
1:  cmp     w19, #WIN_COUNT
    b.ge    9f
    mov     w0, w19
    bl      pia_wm_flush_resize_window
    cbz     w0, 2f
    mov     w20, w0
2:  cbz     w1, 3f
    mov     w21, #1
3:  add     w19, w19, #1
    b       1b
9:  mov     w0, w20
    mov     w1, w21
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

pia_wm_sync_mouse:
    mov     w2, w0
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    b       pia_mouse_set

// pia_wm_click_content_window: w0=janela w1=lx w2=ly w3=dir
pia_wm_click_content_window:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    sub     w20, w1, #8
    sub     w21, w2, #36
    mov     w22, w3
    cmp     w20, #0
    b.lt    9f
    cmp     w21, #0
    b.lt    9f
    mov     w0, w19
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    9f
    mov     w0, #1
    bl      pia_wm_sync_mouse
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, #1
    bl      pia_dispatch_clique
    mov     w1, w0
    mov     w0, w19
    bl      pia_wm_after_event_window
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret
// pia_wm_click_content: w0=lx w1=ly w2=direito (foco)
pia_wm_click_content:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w0, [x0]
    mov     w1, w19
    mov     w2, w20
    mov     w3, w21
    bl      pia_wm_click_content_window
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_wm_wheel_window: w0=janela w1=lx w2=ly (conteudo)
// w3=delta da roda. Callback roda do app ou setas.
pia_wm_wheel_window:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    9f
    mov     w0, #0
    bl      pia_wm_sync_mouse
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      pia_dispatch_roda
    mov     w1, w0
    mov     w0, w19
    bl      pia_wm_after_event_window
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_wm_mouse_release: largar sobre a janela .pia do topo
pia_wm_mouse_release:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      app_topmost
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0                 // janela do topo
    bl      pia_wm_is_pia_window
    cbz     w0, 9f
    mov     w0, w19
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    9f
    mov     w0, w19
    bl      app_geom
    mov     w20, w0                 // x
    mov     w21, w1                 // y
    str     w2, [sp, #40]           // w
    str     w3, [sp, #44]           // h
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    sub     w0, w0, w20
    sub     w0, w0, #8
    cmp     w0, #0
    b.lt    9f
    ldr     w1, [sp, #40]
    sub     w1, w1, #16
    cmp     w0, w1
    b.ge    9f
    str     w0, [sp, #48]
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w0, [x0]
    sub     w0, w0, w21
    sub     w0, w0, #36
    cmp     w0, #0
    b.lt    9f
    ldr     w1, [sp, #44]
    sub     w1, w1, #44
    cmp     w0, w1
    b.ge    9f
    mov     w1, w0
    ldr     w0, [sp, #48]
    mov     w2, #0
    mov     w3, #0
    bl      pia_dispatch_clique
    mov     w1, w0
    mov     w0, w19
    bl      pia_wm_after_event_window
    mov     w0, #0
    bl      pia_wm_sync_mouse
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_wm_dispatch_key_window: w0=janela w1=tecla
// -> w0=retorno w1=1 fechou
pia_wm_dispatch_key_window:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    9f
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #48]
    cbnz    x0, 1f
    mov     w0, w20
    bl      pia_key_inject
    mov     w0, #0
    mov     w1, #0
    b       8f
1:  mov     w0, w20
    bl      pia_dispatch_tecla
    mov     w20, w0
    mov     w0, w19
    mov     w1, w20
    bl      pia_wm_after_event_window
    mov     w1, w0
    mov     w0, w20
    b       8f
9:  mov     w0, #0
    mov     w1, #0
8:  ldr     x30, [sp, #16]
     ldp     x19, x20, [sp], #32
    ret
// pia_wm_dispatch_key: w0=tecla (janela com foco)
pia_wm_dispatch_key:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w0, [x0]
    mov     w1, w19
    bl      pia_wm_dispatch_key_window
    ldp     x19, x30, [sp], #16
    ret

// pia_wm_periodic: ~50 ms -> 0 nada, 1 conteudo, 2 total.
// Tick/resize/redesenho de cada instancia aberta.
pia_wm_periodic:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // acao
    bl      pia_wm_check_notification
    cbz     w0, 1f
    mov     w19, #2
1:  adrp    x0, pia_wm_toast_buf
    add     x0, x0, :lo12:pia_wm_toast_buf
    ldrb    w0, [x0]
    cbz     w0, 2f
    bl      uptime_seconds
    adrp    x1, pia_wm_toast_until
    add     x1, x1, :lo12:pia_wm_toast_until
    ldr     x1, [x1]
    cmp     x0, x1
    b.lt    2f
    adrp    x0, pia_wm_toast_shown
    add     x0, x0, :lo12:pia_wm_toast_shown
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, pia_wm_toast_buf
    add     x0, x0, :lo12:pia_wm_toast_buf
    strb    wzr, [x0]
    adrp    x0, pia_wm_toast_shown
    add     x0, x0, :lo12:pia_wm_toast_shown
    str     wzr, [x0]
    mov     w19, #2
2:  mov     w20, #0                 // slot
pia_wm_per_loop:
    cmp     w20, #4
    b.ge    pia_wm_per_done
    mov     w0, w20
    bl      pia_slot_window_id
    cmp     w0, #0
    b.lt    pia_wm_per_next
    mov     w21, w0                 // janela
    mov     w0, w21
    bl      pia_wm_flush_resize_window
    cbnz    w1, pia_wm_per_closed
    cmp     w0, #1
    b.ne    3f
    mov     w19, #1
3:  mov     w0, w20
    bl      pia_slot_wants_tick
    cbz     w0, 5f
    mov     w0, w21
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    pia_wm_per_next
    mrs     x0, cntpct_el0
    adrp    x1, pia_wm_last_tick_arr
    add     x1, x1, :lo12:pia_wm_last_tick_arr
    ldr     x2, [x1, x20, lsl #3]
    str     x0, [x1, x20, lsl #3]
    cbz     x2, 4f
    sub     x0, x0, x2
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    mul     x0, x0, x2
    udiv    x0, x0, x1
    cmp     x0, #1000
    b.le    6f
    mov     x0, #1000
    b       6f
4:  mov     x0, #50
6:  bl      pia_dispatch_tick
    mov     w22, w0
    mov     w0, w21
    mov     w1, w22
    bl      pia_wm_after_event_window
    cbnz    w0, pia_wm_per_closed
    cmp     w22, #1
    b.ne    5f
    mov     w19, #1
5:  mov     w0, w21
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    pia_wm_per_next
    adrp    x0, pia_redraw_requested
    add     x0, x0, :lo12:pia_redraw_requested
    ldr     w0, [x0]
    cbz     w0, pia_wm_per_next
    cmp     w19, #0
    b.ne    pia_wm_per_next
    mov     w0, w21
    bl      app_is_open
    cbz     w0, pia_wm_per_next
    mov     w0, w21
    bl      app_is_min
    cbnz    w0, pia_wm_per_next
    mov     w19, #1
    b       pia_wm_per_next
pia_wm_per_closed:
    mov     w19, #2
pia_wm_per_next:
    add     w20, w20, #1
    b       pia_wm_per_loop
pia_wm_per_done:
    mov     w0, w19
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

.section .rodata,"a",@progbits
str_pia_busy:   .asciz "Limite de aplicativos .pia abertos (4)."
str_pia_nao_instalado: .asciz "Aplicativo n\343o instalado. Restaure em Configura\347\365es > Aplicativos."
str_pia_veto:   .asciz "O aplicativo recusou fechar."
str_pia_none:   .asciz "Nenhum aplicativo .pia aberto."
.section .data,"aw",@progbits
.align 3
pia_wm_min_w:   .word 256
pia_wm_min_h:   .word 204
.section .bss,"aw",@nobits
.align 3
pia_wm_count:       .word 0
pia_wm_ready:       .word 0
pia_wm_cur_icon_dims: .word 0
pia_wm_resize_pending: .word 0
pia_wm_resize_w:    .word 0
pia_wm_resize_h:    .word 0
pia_wm_close_pending: .word 0
pia_wm_close_pending_win: .word 0
pia_wm_toast_shown: .word 0
pia_wm_suppress_cur_icon: .word 0
pia_wm_last_tick:   .quad 0
pia_wm_toast_until: .quad 0
pia_wm_icon_dims:   .space PIA_WM_MAX*4
pia_wm_win_icon_dims: .space WIN_COUNT*4
pia_wm_min_w_arr:   .space WIN_COUNT*4
pia_wm_min_h_arr:   .space WIN_COUNT*4
pia_wm_resize_pending_arr: .space WIN_COUNT*4
pia_wm_resize_w_arr: .space WIN_COUNT*4
pia_wm_resize_h_arr: .space WIN_COUNT*4
pia_wm_last_tick_arr: .space 4*8
pia_wm_title:       .space 64
pia_wm_titles:      .space WIN_COUNT*64
pia_wm_label_buf:   .space 64
pia_wm_toast_buf:   .space 128
pia_wm_list:        .space PIA_WM_MAX*96
pia_wm_cur_icon:    .space 16384
pia_wm_win_icons:   .space 4*16384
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
    adrp    x0, app_order
    add     x0, x0, :lo12:app_order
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
2:  adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    ldr     w0, [x0]
    cbz     w0, 4f
    bl      draw_launchpad
    b       5f
4:  bl      draw_dock
5:  bl      clip_set_full
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    ldr     w0, [x0]
    cbz     w0, 6f
    bl      draw_alttab
6:  adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
    ldr     w0, [x0]
    cbz     w0, 7f
    bl      draw_wm_banner
7:  // app .pia pediu fechar dentro de desenhar: fechar ja
    // com a cena desenhada e redesenhar uma vez sem ele
    adrp    x0, pia_wm_close_pending_win
    add     x0, x0, :lo12:pia_wm_close_pending_win
    ldr     w0, [x0]
    cbz     w0, 8f
    sub     w0, w0, #1
    adrp    x1, pia_wm_close_pending_win
    add     x1, x1, :lo12:pia_wm_close_pending_win
    str     wzr, [x1]
    mov     w1, #1
    bl      pia_wm_close_window
    bl      gui_draw_desktop
    b       9f
8:  bl      pia_wm_draw_toast
    bl      clip_set_full           // barra/menu sem clip de janela
    bl      topbar_draw             // barra superior translucida
    bl      topbar_menu_draw        // menu sobre qualquer janela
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
    adrp    x19, dock_ids
    add     x19, x19, :lo12:dock_ids
    mov     w0, #-1
    strb    w0, [x19]
    mov     w20, #1                 // n
    adrp    x21, dock_favorites
    add     x21, x21, :lo12:dock_favorites
    adrp    x0, dock_fav_count
    add     x0, x0, :lo12:dock_fav_count
    ldr     w22, [x0]
    mov     w23, #0
1:  cmp     w23, w22
    b.ge    2f
    ldrb    w0, [x21, x23]
    cmp     w0, #APP_TRASH
    b.eq    8f                      // lixeira: nunca no meio
    cmp     w0, #APP_PIA
    b.gt    8f                      // genericas 22+ nao fixam
    cmp     w0, #APP_COUNT
    b.ge    7f                      // generico: fica
    str     w0, [sp, #56]
    bl      pia_wm_factory_installed
    cbz     w0, 8f                   // desinstalada: some
    ldr     w0, [sp, #56]
7:  strb    w0, [x19, x20]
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
    adrp    x0, dock_n
    add     x0, x0, :lo12:dock_n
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
1:  adrp    x1, dock_spacing
    add     x1, x1, :lo12:dock_spacing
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
1:  adrp    x1, dock_w
    add     x1, x1, :lo12:dock_w
    str     w24, [x1]
    mov     w0, #1024
    sub     w0, w0, w24
    lsr     w0, w0, #1              // dock_x centrado
    adrp    x1, dock_x
    add     x1, x1, :lo12:dock_x
    str     w0, [x1]
    add     w2, w0, #12
    lsr     w1, w23, #1
    add     w2, w2, w1              // centro do item 0
    adrp    x1, dock_start_cx
    add     x1, x1, :lo12:dock_start_cx
    str     w2, [x1]
    add     w2, w0, #12
    add     w2, w2, w21
    add     w2, w2, #10             // separador x
    adrp    x1, dock_sep_x
    add     x1, x1, :lo12:dock_sep_x
    str     w2, [x1]
    add     w2, w2, #16             // relogio x
    adrp    x1, dock_clock_x
    add     x1, x1, :lo12:dock_clock_x
    str     w2, [x1]
    add     w2, w2, #(DOCK_CLOCK_W + 10) // separador 2 x
    adrp    x1, dock_sep2_x
    add     x1, x1, :lo12:dock_sep2_x
    str     w2, [x1]
    add     w2, w2, #16             // slot da lixeira x
    lsr     w1, w23, #1
    add     w2, w2, w1              // centro da lixeira
    adrp    x1, dock_trash_cx
    add     x1, x1, :lo12:dock_trash_cx
    str     w2, [x1]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- dock personalizavel: fixar/desafixar ----------
// dock_is_pinned: w0=id -> w0=1 se fixado
dock_is_pinned:
    adrp    x1, dock_fav_count
    add     x1, x1, :lo12:dock_fav_count
    ldr     w1, [x1]
    adrp    x2, dock_favorites
    add     x2, x2, :lo12:dock_favorites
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
    adrp    x20, dock_favorites
    add     x20, x20, :lo12:dock_favorites
    adrp    x0, dock_fav_count
    add     x0, x0, :lo12:dock_fav_count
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
    adrp    x0, dock_fav_count
    add     x0, x0, :lo12:dock_fav_count
    str     w1, [x0]
    b       5f
3:  // fixar no fim (se houver espaco)
    cmp     w1, #WIN_COUNT
    b.ge    9f
    strb    w19, [x20, x1]
    add     w1, w1, #1
    adrp    x0, dock_fav_count
    add     x0, x0, :lo12:dock_fav_count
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
    adrp    x0, dock_cfg_loaded
    add     x0, x0, :lo12:dock_cfg_loaded
    ldr     w1, [x0]
    cbnz    w1, 9f
    mov     w1, #1
    str     w1, [x0]
    // padrao sem dock.cfg: Navegador, Calendario,
    // Calculadora, Terminal (gaveta, relogio e Lixeira a
    // direita sao sempre do dock)
    adrp    x0, dock_favorites
    add     x0, x0, :lo12:dock_favorites
    mov     w1, #APP_BROWSER
    strb    w1, [x0]
    mov     w1, #APP_CAL
    strb    w1, [x0, #1]
    mov     w1, #APP_CALC
    strb    w1, [x0, #2]
    mov     w1, #APP_TERM
    strb    w1, [x0, #3]
    adrp    x0, dock_fav_count
    add     x0, x0, :lo12:dock_fav_count
    mov     w1, #4
    str     w1, [x0]
    adrp    x0, str_dock_cfg
    add     x0, x0, :lo12:str_dock_cfg
    adrp    x1, dock_cfg_buf
    add     x1, x1, :lo12:dock_cfg_buf
    mov     w2, #255
    bl      fs_read_file            // w0=bytes ou -1
    cmp     w0, #0
    b.ge    1f
    adrp    x0, str_dock_legado
    add     x0, x0, :lo12:str_dock_legado     // compat: raiz antiga
    adrp    x1, dock_cfg_buf
    add     x1, x1, :lo12:dock_cfg_buf
    mov     w2, #255
    bl      fs_read_file
    cmp     w0, #0
    b.lt    9f                      // sem config: fica o padrao
1:
    // config existe (mesmo vazia): substitui o padrao
    adrp    x1, dock_fav_count
    add     x1, x1, :lo12:dock_fav_count
    str     wzr, [x1]
    cbz     w0, 9f
    mov     w19, w0                 // comprimento
    adrp    x20, dock_cfg_buf
    add     x20, x20, :lo12:dock_cfg_buf
    // migracao v0.13: "#v13" = ids atuais (18=Navegador,
    // 19=generico .pia). Sem marcador, 18 era o generico.
    adrp    x1, dock_cfg_v13
    add     x1, x1, :lo12:dock_cfg_v13
    str     wzr, [x1]
    cmp     w19, #4
    b.lt    7f
    ldrb    w1, [x20]
    cmp     w1, #'#'
    b.ne    7f
    ldrb    w1, [x20, #1]
    cmp     w1, #'v'
    b.ne    7f
    ldrb    w1, [x20, #2]
    cmp     w1, #'1'
    b.ne    7f
    ldrb    w1, [x20, #3]
    cmp     w1, #'3'
    b.ne    7f
    adrp    x1, dock_cfg_v13
    add     x1, x1, :lo12:dock_cfg_v13
    mov     w2, #1
    str     w2, [x1]
7:  mov     w21, #0                 // pos
    mov     w22, #-1                // numero em curso (-1=nenhum)
    adrp    x1, dock_cfg_v13
    add     x1, x1, :lo12:dock_cfg_v13
    ldr     w1, [x1]
    cbz     w1, 1f
    mov     w21, #4                 // saltar "#v13"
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
    // migracao: cfg antigo (sem #v13) 18 = generico .pia
    adrp    x1, dock_cfg_v13
    add     x1, x1, :lo12:dock_cfg_v13
    ldr     w1, [x1]
    cbnz    w1, 1f
    cmp     w0, #18
    b.ne    1f
    mov     w0, #APP_PIA
1:  cmp     w0, #0
    b.lt    9f
    cmp     w0, #WIN_COUNT
    b.ge    9f
    cmp     w0, #APP_TRASH
    b.eq    9f                      // migracao: ID antigo ignorado
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      dock_is_pinned
    cbnz    w0, 8f
    adrp    x0, dock_fav_count
    add     x0, x0, :lo12:dock_fav_count
    ldr     w1, [x0]
    cmp     w1, #WIN_COUNT
    b.ge    8f
    adrp    x2, dock_favorites
    add     x2, x2, :lo12:dock_favorites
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
    adrp    x19, dock_cfg_buf
    add     x19, x19, :lo12:dock_cfg_buf
    mov     w20, #0                 // pos no buffer
    // marcador de versao dos ids (migracao v0.13)
    mov     w0, #'#'
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #'v'
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #'1'
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #'3'
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #10
    strb    w0, [x19, x20]
    add     w20, w20, #1
    adrp    x0, dock_fav_count
    add     x0, x0, :lo12:dock_fav_count
    ldr     w21, [x0]
    mov     w22, #0                 // i
1:  cmp     w22, w21
    b.ge    4f
    adrp    x0, dock_favorites
    add     x0, x0, :lo12:dock_favorites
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
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal     // sistema guarda o dock
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, str_dock_cfg
    add     x0, x0, :lo12:str_dock_cfg
    mov     x1, x19
    mov     w2, w20
    bl      fs_write_file           // resultado ignorado
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    str     wzr, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// launchpad_icon_at: id sob o cursor na gaveta ou -1
launchpad_icon_at:
    stp     x19, x30, [sp, #-16]!
    bl      pia_wm_total
    mov     w19, w0                 // total de entradas
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    ldr     w1, [x0]
    lsl     w1, w1, #3              // primeira entrada da pagina
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w2, [x0]
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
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
    adrp    x1, dock_n
    add     x1, x1, :lo12:dock_n
    ldr     w1, [x1]
    sub     w1, w1, #1
    cmp     w0, w1
    b.ne    1f
    adrp    x1, dock_trash_cx
    add     x1, x1, :lo12:dock_trash_cx
    ldr     w0, [x1]
    ret
1:  adrp    x1, dock_spacing
    add     x1, x1, :lo12:dock_spacing
    ldr     w1, [x1]
    mul     w0, w0, w1
    adrp    x1, dock_start_cx
    add     x1, x1, :lo12:dock_start_cx
    ldr     w1, [x1]
    add     w0, w0, w1
    ret
// dock_item_id: w0=item -> w0=id ou -1 (gaveta)
dock_item_id:
    adrp    x1, dock_ids
    add     x1, x1, :lo12:dock_ids
    ldrsb   w0, [x1, x0]
    ret
// dock_hover_at: -> w0=item sob o cursor ou -1
dock_hover_at:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w0, [x0]
    cmp     w0, #DOCK_Y
    b.lt    9f
    cmp     w0, #(DOCK_Y + DOCK_H)
    b.ge    9f
    bl      dock_rebuild
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w19, [x0]
    adrp    x0, dock_n
    add     x0, x0, :lo12:dock_n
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
2:  adrp    x1, dock_spacing
    add     x1, x1, :lo12:dock_spacing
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
    adrp    x1, dock_hover
    add     x1, x1, :lo12:dock_hover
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
    adrp    x0, icon_req_tile
    add     x0, x0, :lo12:icon_req_tile
    str     w20, [x0]
    sub     sp, sp, #64
    str     w22, [sp]
    str     w23, [sp, #4]
    str     w20, [sp, #8]
    str     w20, [sp, #12]
    adrp    x0, dock_launchpad_cb
    add     x0, x0, :lo12:dock_launchpad_cb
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
    adrp    x0, icon_req_tile
    add     x0, x0, :lo12:icon_req_tile
    ldr     w21, [x0]
    mul     w21, w21, w19           // tamanho hi-res
    mov     w0, w20
    mov     w1, w20
    mov     w2, w21
    mov     w3, #0
    movz    w4, #28810
    movk    w4, #23, lsl #16
    movz    w5, #19034
    movk    w5, #14, lsl #16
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
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #54488
    movk    w6, #201, lsl #16
    b       3f
2:  movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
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
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_rect
.endm
.macro GRRECT dx, dy, w, h, r, cor
    GX      w0, \dx
    GY      w1, \dy
    GS      w2, \w
    GS      w3, \h
    GS      w4, \r
    movz    w5, #(\cor & 0xFFFF)
    movk    w5, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_rounded_rect
.endm
.macro GGRAD dx, dy, w, h, r, topo, fundo
    GX      w0, \dx
    GY      w1, \dy
    GS      w2, \w
    GS      w3, \h
    GS      w4, \r
    movz    w5, #(\topo & 0xFFFF)
    movk    w5, #((\topo >> 16) & 0xFFFF), lsl #16
    movz    w6, #(\fundo & 0xFFFF)
    movk    w6, #((\fundo >> 16) & 0xFFFF), lsl #16
    bl      gradient_rounded_rect
.endm
.macro GBLEND dx, dy, w, h, r, cor, alfa
    GX      w0, \dx
    GY      w1, \dy
    GS      w2, \w
    GS      w3, \h
    GS      w4, \r
    movz    w5, #(\cor & 0xFFFF)
    movk    w5, #((\cor >> 16) & 0xFFFF), lsl #16
    mov     w6, #\alfa
    bl      blend_rounded_rect
.endm
.macro GCIRC cx, cy, r, cor
    GX      w0, \cx
    GY      w1, \cy
    GS      w2, \r
    movz    w3, #(\cor & 0xFFFF)
    movk    w3, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_circle
.endm
.macro GLINE x0, y0, x1, y1, cor
    GX      w0, \x0
    GY      w1, \y0
    GX      w2, \x1
    GY      w3, \y1
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      draw_line
.endm
.macro GTRI_R dx, cy, meia, comp, cor
    GX      w0, \dx
    GY      w1, \cy
    GS      w2, \meia
    GS      w3, \comp
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_tri_right
.endm
.macro GTRI_U cx, ytopo, meia, alt, cor
    GX      w0, \cx
    GY      w1, \ytopo
    GS      w2, \meia
    GS      w3, \alt
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_tri_up
.endm
.macro GTRI_D cx, ybase, meia, alt, cor
    GX      w0, \cx
    GY      w1, \ybase
    GS      w2, \meia
    GS      w3, \alt
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_tri_down
.endm
.macro GTEXT dx, dy, str, cor
    // Fonte fixa nao escala no SSAA: durante a renderizacao
    // hi-res o texto e suprimido (icon_suppress_text) e
    // desenhado depois da reducao por draw_app_icon, ja com
    // anti-aliasing da fonte proporcional.
    adrp    x0, icon_suppress_text
    add     x0, x0, :lo12:icon_suppress_text
    ldr     w0, [x0]
    cbnz    w0, 2f
    GX      w0, \dx
    GY      w1, \dy
    adrp    x2, \str
    add     x2, x2, :lo12:\str
    movz    w3, #(\cor & 0xFFFF)
    movk    w3, #((\cor >> 16) & 0xFFFF), lsl #16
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
    adrp    x0, icon_sc256
    add     x0, x0, :lo12:icon_sc256
    ldr     w28, [x0]               // escala
    cmp     w19, #APP_TERM
    b.eq    glyph_term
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
    cmp     w19, #APP_VIDEO
    b.eq    glyph_video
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
    cmp     w19, #APP_BROWSER
    b.eq    glyph_browser
    cmp     w19, #APP_PIA
    b.ge    glyph_pia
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
glyph_video:
    GGRAD 6, 12, 44, 32, 6, 0x00334A52, COL_PANEL
    GTRI_R 23, 28, 9, 15, COL_AMBER_L
    GRECT 11, 38, 34, 3, 0x00334A52
    GRECT 11, 38, 20, 3, COL_AMBER
    GCIRC 31, 39, 3, GUI_WHITE
    GBLEND 9, 14, 38, 9, 4, GUI_WHITE, 28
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
glyph_browser:  // globo com meridianos/paralelos e agulha
    GCIRC   28, 28, 20, 0x0035A4BC
    GCIRC   28, 28, 17, 0x00BFE3F2
    GBLEND  16, 11, 24, 10, 5, GUI_WHITE, 55
    GLINE   11, 28, 45, 28, COL_TEAL_L
    GLINE   14, 19, 42, 19, COL_TEAL_L
    GLINE   14, 37, 42, 37, COL_TEAL_L
    GLINE   28, 11, 28, 45, COL_TEAL_L
    GLINE   20, 14, 20, 42, COL_TEAL_L
    GLINE   36, 14, 36, 42, COL_TEAL_L
    GTRI_R  28, 28, 5, 13, COL_AMBER
    GTRI_U  28, 15, 5, 13, COL_RED
    GCIRC   28, 28, 3, GUI_WHITE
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
1:  adrp    x0, app_colors_light
    add     x0, x0, :lo12:app_colors_light
    ldr     w26, [x0, w19, uxtw #2]
    adrp    x0, app_colors
    add     x0, x0, :lo12:app_colors
    ldr     w0, [x0, w19, uxtw #2]
    str     w0, [sp, #64]
2:  // pedido para o callback (sem reentrancia)
    adrp    x0, icon_req_tile
    add     x0, x0, :lo12:icon_req_tile
    str     w22, [x0]
    adrp    x0, icon_req_glyph
    add     x0, x0, :lo12:icon_req_glyph
    str     w23, [x0]
    adrp    x0, icon_req_dx
    add     x0, x0, :lo12:icon_req_dx
    str     w24, [x0]
    adrp    x0, icon_req_dy
    add     x0, x0, :lo12:icon_req_dy
    str     w25, [x0]
    adrp    x0, icon_req_top
    add     x0, x0, :lo12:icon_req_top
    str     w26, [x0]
    adrp    x0, icon_req_bottom
    add     x0, x0, :lo12:icon_req_bottom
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
2:  adrp    x0, app_icon_ssaa_cb
    add     x0, x0, :lo12:app_icon_ssaa_cb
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
    adrp    x26, str_glyph_term
    add     x26, x26, :lo12:str_glyph_term
    movz    w0, #58312
    movk    w0, #191, lsl #16
    str     w0, [sp, #68]
    b       4f
2:  mov     w24, #27
    mov     w25, #12
    adrp    x26, str_glyph_eq
    add     x26, x26, :lo12:str_glyph_eq
    movz    w0, #12859
    movk    w0, #23, lsl #16
    str     w0, [sp, #68]
    b       4f
3:  mov     w24, #13
    mov     w25, #8
    adrp    x26, str_glyph_fx
    add     x26, x26, :lo12:str_glyph_fx
    movz    w0, #65535
    movk    w0, #255, lsl #16
    str     w0, [sp, #68]
4:  mul     w0, w24, w23
    mov     w1, #56
    udiv    w0, w0, w1
    add     w0, w0, w20
    cbz     w22, 1f
    adrp    x1, icon_req_dx
    add     x1, x1, :lo12:icon_req_dx
    ldr     w1, [x1]
    add     w0, w0, w1
1:  str     w0, [sp, #72]
    mul     w0, w25, w23
    mov     w1, #56
    udiv    w0, w0, w1
    add     w0, w0, w21
    cbz     w22, 1f
    adrp    x1, icon_req_dy
    add     x1, x1, :lo12:icon_req_dy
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
    b.lt    8f
    adrp    x0, pia_wm_suppress_cur_icon
    add     x0, x0, :lo12:pia_wm_suppress_cur_icon
    ldr     w0, [x0]
    cbnz    w0, 8f
    adrp    x0, pia_wm_win_icon_dims
    add     x0, x0, :lo12:pia_wm_win_icon_dims
    ldr     w0, [x0, x19, lsl #2]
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
2:  mov     w3, w24
    mov     w2, w1
    mov     w1, w0
    mov     w0, w19
    bl      pia_wm_draw_win_icon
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
    adrp    x0, icon_req_tile
    add     x0, x0, :lo12:icon_req_tile
    ldr     w22, [x0]
    cbz     w22, 1f
    mov     w0, w21
    mov     w1, w21
    mul     w2, w22, w20
    mov     w3, #0                  // raio 22,4% automatico
    adrp    x4, icon_req_top
    add     x4, x4, :lo12:icon_req_top
    ldr     w4, [x4]
    adrp    x5, icon_req_bottom
    add     x5, x5, :lo12:icon_req_bottom
    ldr     w5, [x5]
    bl      icon_tile
1:  adrp    x0, icon_req_glyph
    add     x0, x0, :lo12:icon_req_glyph
    ldr     w0, [x0]
    mov     w1, #256
    mul     w0, w0, w1
    mov     w1, #56
    udiv    w0, w0, w1
    mul     w0, w0, w20             // icon_sc256 hi-res
    adrp    x1, icon_sc256
    add     x1, x1, :lo12:icon_sc256
    str     w0, [x1]
    lsr     w0, w0, #7              // espessura de linha
    cmp     w0, #2
    b.ge    1f
    mov     w0, #2
1:  adrp    x1, line_thickness
    add     x1, x1, :lo12:line_thickness
    str     w0, [x1]
    adrp    x1, icon_suppress_text
    add     x1, x1, :lo12:icon_suppress_text
    mov     w0, #1
    str     w0, [x1]
    mov     w0, w19
    adrp    x1, icon_req_dx
    add     x1, x1, :lo12:icon_req_dx
    ldr     w1, [x1]
    mul     w1, w1, w20
    add     w1, w1, w21
    adrp    x2, icon_req_dy
    add     x2, x2, :lo12:icon_req_dy
    ldr     w2, [x2]
    mul     w2, w2, w20
    add     w2, w2, w21
    bl      draw_app_icon_glyph
    adrp    x0, icon_sc256
    add     x0, x0, :lo12:icon_sc256
    mov     w1, #256
    str     w1, [x0]
    adrp    x0, line_thickness
    add     x0, x0, :lo12:line_thickness
    str     wzr, [x0]
    adrp    x0, icon_suppress_text
    add     x0, x0, :lo12:icon_suppress_text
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
    adrp    x0, dock_x
    add     x0, x0, :lo12:dock_x
    ldr     w19, [x0]               // x da capsula (temporario)
    adrp    x0, dock_w
    add     x0, x0, :lo12:dock_w
    ldr     w20, [x0]               // largura da capsula
    add     w0, w19, #2
    mov     w1, #(DOCK_Y + 6)
    mov     w2, w20
    mov     w3, #DOCK_H
    mov     w4, #24
    movz    w5, #8235
    movk    w5, #4, lsl #16
    mov     w6, #90
    bl      blend_rounded_rect
    mov     w0, w19
    mov     w1, #DOCK_Y
    mov     w2, w20
    mov     w3, #DOCK_H
    mov     w4, #24
    movz    w5, #35486
    movk    w5, #46, lsl #16
    movz    w6, #19034
    movk    w6, #14, lsl #16
    bl      gradient_rounded_rect
    add     w0, w19, #1
    mov     w1, #(DOCK_Y + 1)
    sub     w2, w20, #2
    mov     w3, #(DOCK_H - 2)
    mov     w4, #23
    movz    w5, #13892
    movk    w5, #17, lsl #16
    movz    w6, #9777
    movk    w6, #7, lsl #16
    bl      gradient_rounded_rect
    // brilho superior em rampa
    add     w0, w19, #16
    mov     w1, #(DOCK_Y + 3)
    sub     w2, w20, #32
    mov     w3, #8
    mov     w4, #4
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #34
    bl      blend_rounded_rect
    add     w0, w19, #16
    mov     w1, #(DOCK_Y + 11)
    sub     w2, w20, #32
    mov     w3, #8
    mov     w4, #4
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #16
    bl      blend_rounded_rect
    adrp    x0, dock_sep_x
    add     x0, x0, :lo12:dock_sep_x
    ldr     w0, [x0]
    mov     w1, #(DOCK_Y + 18)
    mov     w2, #2
    mov     w3, #44
    movz    w4, #28810
    movk    w4, #23, lsl #16
    bl      fill_rect
    adrp    x0, dock_sep2_x
    add     x0, x0, :lo12:dock_sep2_x
    ldr     w0, [x0]
    mov     w1, #(DOCK_Y + 18)
    mov     w2, #2
    mov     w3, #44
    movz    w4, #28810
    movk    w4, #23, lsl #16
    bl      fill_rect
    adrp    x0, dock_hover
    add     x0, x0, :lo12:dock_hover
    ldr     w21, [x0]
    adrp    x0, cfg_dock_mag
    add     x0, x0, :lo12:cfg_dock_mag
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w21, #-1
1:  adrp    x0, dock_n
    add     x0, x0, :lo12:dock_n
    ldr     w24, [x0]
    adrp    x0, dock_spacing
    add     x0, x0, :lo12:dock_spacing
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
    movz    w3, #45236
    movk    w3, #159, lsl #16
    b       5f
4:  mov     w2, #3
    movz    w3, #45916
    movk    w3, #255, lsl #16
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
    b.lt    3f
    bl      pia_wm_title_ptr_win
    mov     x22, x0
    b       2f
3:  bl      app_short_ptr
    mov     x22, x0
    b       2f
1:  adrp    x22, str_launchpad
    add     x22, x22, :lo12:str_launchpad
2:  adrp    x0, cfg_dock_labels
    add     x0, x0, :lo12:cfg_dock_labels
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
    movz    w5, #8235
    movk    w5, #4, lsl #16
    mov     w6, #110
    bl      blend_rounded_rect
    mov     w0, w24
    mov     w1, #(DOCK_Y - 38)
    mov     w2, w23
    mov     w3, #24
    mov     w4, #12
    movz    w5, #35486
    movk    w5, #46, lsl #16
    movz    w6, #11834
    movk    w6, #10, lsl #16
    bl      gradient_rounded_rect
    add     w0, w24, #1
    mov     w1, #(DOCK_Y - 37)
    sub     w2, w23, #2
    mov     w3, #22
    mov     w4, #11
    movz    w5, #13892
    movk    w5, #17, lsl #16
    movz    w6, #11834
    movk    w6, #10, lsl #16
    bl      gradient_rounded_rect
    add     w0, w24, #12
    mov     w1, #(DOCK_Y - 35)
    mov     x2, x22
    movz    w3, #65535
    movk    w3, #255, lsl #16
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
    SCR_W     w2
    SCR_H     w3
    movz    w4, #13634
    movk    w4, #10, lsl #16
    movz    w5, #7206
    movk    w5, #4, lsl #16
    bl      gradient_rect
    mov     w0, #900
    mov     w1, #110
    mov     w2, #190
    movz    w3, #15692
    movk    w3, #14, lsl #16
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #184
    movz    w3, #12350
    movk    w3, #8, lsl #16
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #150
    movz    w3, #15692
    movk    w3, #14, lsl #16
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #144
    movz    w3, #12350
    movk    w3, #8, lsl #16
    bl      fill_circle
    mov     w0, #480
    mov     w1, #54
    adrp    x2, str_launchpad_title
    add     x2, x2, :lo12:str_launchpad_title
    movz    w3, #65535
    movk    w3, #255, lsl #16
    mov     w4, #2
    bl      draw_text_s
    mov     w0, #292
    mov     w1, #96
    adrp    x0, str_launchpad_hint
    add     x0, x0, :lo12:str_launchpad_hint
    adrp    x1, str_launchpad_hint_en
    add     x1, x1, :lo12:str_launchpad_hint_en
    bl      tr_pick
    mov     x2, x0
    movz    w3, #47294
    movk    w3, #159, lsl #16
    bl      draw_text_t
    bl      pia_wm_pages
    str     w0, [sp, #76]           // paginas (sistema+instaladas)
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    ldr     w25, [x0]
    ldr     w0, [sp, #76]
    sub     w0, w0, #1
    cmp     w25, w0
    b.le    1f
    mov     w25, w0                 // total encolheu: clamp
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    str     w25, [x0]
1:  cmp     w25, #0
    b.ge    lp_page_ok
    mov     w25, #0
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    str     w25, [x0]
lp_page_ok:
    mov     w19, #0                 // indice na pagina 0..7
lp_entry_loop:
    cmp     w19, #8
    b.ge    9f
    lsl     w26, w25, #3
    add     w26, w26, w19           // entrada instalada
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
    // glifo 84 centrado. Fabrica: icone do sistema pelo
    // id. Utilizador: tile generico + icone do pacote.
    mov     w0, w26
    bl      pia_wm_entry
    ldr     w1, [x0, #72]           // origem
    cmp     w1, #1
    b.ne    1f
    ldr     w0, [x0, #76]           // id do sistema
    str     w0, [sp, #72]
    b       2f
1:  mov     w0, #-1
    str     w0, [sp, #72]
    adrp    x0, pia_wm_suppress_cur_icon
    add     x0, x0, :lo12:pia_wm_suppress_cur_icon
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #APP_PIA
2:  sub     w1, w22, #52
    sub     w2, w23, #62
    mov     w3, #104
    mov     w4, #84
    mov     w5, #10
    mov     w6, #10
    mov     w7, #0
    mov     w8, #0
    bl      draw_app_icon_ex
    adrp    x0, pia_wm_suppress_cur_icon
    add     x0, x0, :lo12:pia_wm_suppress_cur_icon
    str     wzr, [x0]
    ldr     w0, [sp, #72]
    cmp     w0, #0
    b.ge    1f
    mov     w0, w26
    sub     w1, w22, #39
    sub     w2, w23, #50
    mov     w3, #79
    bl      pia_wm_draw_list_icon
    mov     w0, w26
    bl      pia_wm_label
    mov     x24, x0
    mov     x0, x24
    bl      text_width
    b       lp_label_ok
1:  ldr     w0, [sp, #72]
    bl      app_title_ptr
    mov     x24, x0
    mov     x0, x24
    bl      text_width
    cmp     w0, #184
    b.le    lp_label_ok
    ldr     w0, [sp, #72]
    bl      app_short_ptr
    mov     x24, x0
    mov     x0, x24
    bl      text_width
lp_label_ok:
    lsr     w0, w0, #1
    sub     w0, w22, w0
    add     w1, w23, #55
    mov     x2, x24
    movz    w3, #8235
    movk    w3, #4, lsl #16
    bl      draw_text_t
    mov     x0, x24
    bl      text_width
    lsr     w0, w0, #1
    sub     w0, w22, w0
    add     w1, w23, #54
    mov     x2, x24
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_t
    mov     w0, w26
    bl      pia_wm_is_running_idx
    cbz     w0, 4f
    mov     w0, w22
    add     w1, w23, #80
    mov     w2, #3
    movz    w3, #45916
    movk    w3, #255, lsl #16
    bl      fill_circle
4:  ldr     w0, [sp, #72]
    cmp     w0, #APP_TRASH
    b.eq    7f                      // lixeira: sem distintivo
    mov     w0, w26
    bl      pia_wm_entry_pin_id
    bl      dock_is_pinned
    mov     w24, w0
    add     w0, w22, #26
    sub     w1, w23, #64
    mov     w2, #28
    mov     w3, #28
    bl      btn_register
    add     w0, w22, #40
    sub     w1, w23, #49
    mov     w2, #12
    movz    w3, #8235
    movk    w3, #4, lsl #16
    bl      fill_circle
    add     w0, w22, #40
    sub     w1, w23, #50
    mov     w2, #12
    movz    w3, #28810
    movk    w3, #23, lsl #16
    bl      fill_circle
    add     w0, w22, #40
    sub     w1, w23, #51
    mov     w2, #11
    cbz     w24, 5f
    movz    w3, #35642
    movk    w3, #232, lsl #16
    b       6f
5:  movz    w3, #13892
    movk    w3, #17, lsl #16
6:  bl      fill_circle
    add     w0, w22, #40
    sub     w1, w23, #50
    movz    w2, #65535
    movk    w2, #255, lsl #16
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
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      fill_circle
    b       4f
3:  ldr     w0, [sp, #72]
    sub     w0, w0, #9
    mov     w1, #686
    mov     w2, #18
    mov     w3, #8
    mov     w4, #4
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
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
    adrp    x0, win_cur_id
    add     x0, x0, :lo12:win_cur_id
    str     w19, [x0]
    adrp    x0, win_cur_x
    add     x0, x0, :lo12:win_cur_x
    str     w20, [x0]
    adrp    x0, win_cur_y
    add     x0, x0, :lo12:win_cur_y
    str     w21, [x0]
    adrp    x0, win_cur_w
    add     x0, x0, :lo12:win_cur_w
    str     w22, [x0]
    adrp    x0, win_cur_h
    add     x0, x0, :lo12:win_cur_h
    str     w23, [x0]
    add     w0, w20, #8
    adrp    x1, win_content_x
    add     x1, x1, :lo12:win_content_x
    str     w0, [x1]
    add     w0, w21, #36
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    str     w0, [x1]
    sub     w0, w22, #16
    adrp    x1, win_content_w
    add     x1, x1, :lo12:win_content_w
    str     w0, [x1]
    sub     w0, w23, #44
    adrp    x1, win_content_h
    add     x1, x1, :lo12:win_content_h
    str     w0, [x1]
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w0, [x0]
    cmp     w0, w19
    cset    w24, eq
    adrp    x0, win_focused
    add     x0, x0, :lo12:win_focused
    str     w24, [x0]
    adrp    x0, win_max
    add     x0, x0, :lo12:win_max
    ldrb    w0, [x0, x19]
    adrp    x1, win_draw_max
    add     x1, x1, :lo12:win_draw_max
    str     w0, [x1]
    mov     w0, w19
    bl      app_title_ptr
    mov     x4, x0
    adrp    x0, win_title_dx
    add     x0, x0, :lo12:win_title_dx
    str     wzr, [x0]
    cmp     w19, #APP_PIA
    b.lt    3f
    mov     w0, w19
    bl      pia_wm_title_ptr_win
    mov     x4, x0
    adrp    x0, pia_wm_win_icon_dims
    add     x0, x0, :lo12:pia_wm_win_icon_dims
    ldr     w0, [x0, x19, lsl #2]
    cbz     w0, 3f
    adrp    x0, win_title_dx
    add     x0, x0, :lo12:win_title_dx       // titulo depois do icone
    mov     w1, #28
    str     w1, [x0]
3:  cbz     w24, 1f
    adrp    x5, app_colors
    add     x5, x5, :lo12:app_colors
    ldr     w5, [x5, w19, uxtw #2]
    adrp    x6, app_colors_light
    add     x6, x6, :lo12:app_colors_light
    ldr     w6, [x6, w19, uxtw #2]
    b       2f
1:  movz    w5, #27504
    movk    w5, #90, lsl #16
    movz    w6, #37526
    movk    w6, #126, lsl #16
2:  mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, w23
    bl      draw_window
    cmp     w19, #APP_PIA
    b.lt    1f
    mov     w0, w19
    add     w1, w20, #10            // icone na barra de titulo
    add     w2, w21, #7
    mov     w3, #20
    bl      pia_wm_draw_win_icon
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
    bl      menu_ctx_draw
    bl      cursor_draw
    ldp     x29, x30, [sp], #16
    ret

// gui_mouse_wheel: w0=delta da roda (positivo = para cima).
// Entrega a janela SOB O CURSOR (sem roubar o foco): gaveta
// muda de pagina, Alt+Tab avanca, apps .pia recebem o
// callback roda (desc+80) ou setas sintetizadas, apps
// internas rolam listas/textos (3 linhas por clique da roda,
// como nos sistemas de secretária). Redesenha so a janela.
gui_mouse_wheel:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0                 // delta
    cbz     w19, wheel_done
    // ratos de alta resolucao reportam ~120 por clique
    cmp     w19, #60
    b.lt    1f
    mov     w0, #120
    sdiv    w19, w19, w0
    cbnz    w19, 2f
    mov     w19, #1
    b       2f
1:  cmp     w19, #-60
    b.gt    2f
    mov     w0, #120
    sdiv    w19, w19, w0
    cbnz    w19, 2f
    mov     w19, #-1
2:  cmp     w19, #5
    b.le    3f
    mov     w19, #5
3:  cmp     w19, #-5
    b.ge    4f
    mov     w19, #-5
4:  bl      menu_ctx_is_open
    cbnz    w0, wheel_done          // menu aberto: nao rola atras
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    ldr     w0, [x0]
    cbz     w0, wheel_no_alttab
    cmp     w19, #0
    b.gt    1f
    mov     w0, #1                  // roda p/ baixo: seguinte
    b       2f
1:  mov     w0, #-1
2:  bl      alttab_step
    bl      gui_redraw_all
    b       wheel_done
wheel_no_alttab:
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    ldr     w0, [x0]
    cbz     w0, wheel_windows
    bl      pia_wm_pages
    mov     w20, w0                 // paginas
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    ldr     w1, [x0]
    cmp     w19, #0
    b.gt    1f
    add     w1, w1, #1              // baixo: pagina seguinte
    b       2f
1:  sub     w1, w1, #1
2:  cmp     w1, #0
    b.lt    wheel_done
    cmp     w1, w20
    b.ge    wheel_done
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    str     w1, [x0]
    bl      gui_redraw_all
    b       wheel_done
wheel_windows:
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w21, [x0]               // px
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w22, [x0]               // py
    mov     w20, #WIN_COUNT
wheel_win_loop:
    cbz     w20, wheel_done
    sub     w20, w20, #1
    adrp    x0, app_order
    add     x0, x0, :lo12:app_order
    ldrb    w23, [x0, x20]          // id (topo primeiro)
    mov     w0, w23
    bl      app_is_open
    cbz     w0, wheel_win_loop
    mov     w0, w23
    bl      app_is_min
    cbnz    w0, wheel_win_loop
    mov     w0, w23
    bl      app_geom                // x y w h
    sub     w24, w21, w0            // lx
    cmp     w24, #0
    b.lt    wheel_win_loop
    cmp     w24, w2
    b.ge    wheel_win_loop
    sub     w0, w22, w1             // ly
    cmp     w0, #0
    b.lt    wheel_win_loop
    cmp     w0, w3
    b.ge    wheel_win_loop
    str     w0, [sp, #56]           // ly
    // janela w23 sob o cursor
    mov     w0, w23
    bl      pia_wm_is_pia_window
    cbz     w0, wheel_internal
    mov     w0, w23
    sub     w1, w24, #8             // rel. conteudo
    ldr     w2, [sp, #56]
    sub     w2, w2, #36
    mov     w3, w19                 // delta
    bl      pia_wm_wheel_window
    mov     w0, w23
    bl      app_redraw
    b       wheel_done
wheel_internal:
    // tecla de seta: baixo se delta<0, cima se delta>0;
    // repetir 3*|delta| vezes (linhas por clique)
    cmp     w19, #0
    b.gt    1f
    mov     w21, #KEY_DOWN
    neg     w22, w19
    b       2f
1:  mov     w21, #KEY_UP
    mov     w22, w19
2:  mov     w0, #3
    mul     w22, w22, w0            // repeticoes
    cmp     w23, #APP_SETTINGS
    b.eq    wheel_settings
    cmp     w23, #APP_CAL
    b.eq    wheel_cal
    cmp     w23, #APP_BROWSER
    b.eq    wheel_browser
    cmp     w23, #APP_TERM
    b.eq    wheel_term
wheel_repeat:
    cbz     w22, wheel_redraw
    sub     w22, w22, #1
    cmp     w23, #APP_FILES
    b.eq    1f
    cmp     w23, #APP_TRASH
    b.eq    2f
    cmp     w23, #APP_EMAIL
    b.eq    3f
    cmp     w23, #APP_CLOCK
    b.eq    4f
    cmp     w23, #APP_MIDI
    b.lt    wheel_redraw            // terminal/monitor: sem rolagem
    cmp     w23, #APP_SLIDES
    b.gt    wheel_redraw
    mov     w0, w23                 // media: lista/selecao
    bl      media_id_traduz
    mov     w1, w21
    bl      media_key
    b       wheel_repeat
1:  mov     w0, w21
    bl      files_key
    b       wheel_repeat
2:  mov     w0, w21
    bl      trash_key
    b       wheel_repeat
3:  mov     w0, #11
    mov     w1, w21
    bl      mail_key
    b       wheel_repeat
4:  mov     w0, w21
    bl      clock_key
    b       wheel_repeat
wheel_browser:
    mov     w0, w19
    bl      browser_wheel
    b       wheel_redraw
wheel_term:
    mov     w0, w19
    bl      term_wheel
    b       wheel_redraw
wheel_cal:
    // calendario: roda muda o mes (baixo=seguinte)
    cmp     w19, #0
    b.gt    1f
    mov     w0, #KEY_RIGHT
    b       2f
1:  mov     w0, #KEY_LEFT
2:  bl      cal_key
    b       wheel_done
wheel_settings:
    cmp     w24, #238               // barra lateral (conteudo+8)
    b.ge    1f
    // lateral: seccao seguinte/anterior (14 seccoes, com volta)
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w1, [x0]
    cmp     w19, #0
    b.gt    2f
    add     w1, w1, #1
    cmp     w1, #14
    b.lt    3f
    mov     w1, #0
    b       3f
2:  sub     w1, w1, #1
    cmp     w1, #0
    b.ge    3f
    mov     w1, #13
3:  str     w1, [x0]
    b       wheel_redraw
1:  // conteudo: Aplicativos pagina, Fontes lista; resto: setas
    adrp    x0, set_section
    add     x0, x0, :lo12:set_section
    ldr     w0, [x0]
    cmp     w0, #1                  // Wi-Fi: rola a lista
    b.eq    8f
    cmp     w0, #7                  // Aplicativos
    b.eq    4f
    cmp     w0, #8                  // Fontes
    b.eq    5f
    b       wheel_repeat
4:  adrp    x0, set_apps_page
    add     x0, x0, :lo12:set_apps_page
    ldr     w1, [x0]
    cmp     w19, #0
    b.gt    6f
    add     w1, w1, #1
    cmp     w1, #2
    b.le    7f
    mov     w1, #2
    b       7f
6:  sub     w1, w1, #1
    cmp     w1, #0
    b.ge    7f
    mov     w1, #0
7:  str     w1, [x0]
    b       wheel_redraw
5:  adrp    x0, set_font_first
    add     x0, x0, :lo12:set_font_first
    ldr     w1, [x0]
    cmp     w19, #0
    b.gt    6f
    add     w1, w1, #3
    cmp     w1, #11
    b.le    7f
    mov     w1, #11
    b       7f
6:  sub     w1, w1, #3
    cmp     w1, #0
    b.ge    7f
    mov     w1, #0
7:  str     w1, [x0]
8:  adrp    x0, wifi_list_first
    add     x0, x0, :lo12:wifi_list_first
    ldr     w1, [x0]
    cmp     w19, #0
    b.gt    6f
    add     w1, w1, #3
    b       7f
6:  sub     w1, w1, #3
7:  cmp     w1, #0
    b.ge    6f
    mov     w1, #0
6:  adrp    x0, wifi_scan_n
    add     x0, x0, :lo12:wifi_scan_n
    ldr     w2, [x0]
    sub     w2, w2, #5
    cmp     w2, #0
    b.ge    6f
    mov     w2, #0
6:  cmp     w1, w2
    b.le    6f
    mov     w1, w2
6:  adrp    x0, wifi_list_first
    add     x0, x0, :lo12:wifi_list_first
    str     w1, [x0]
    b       wheel_redraw
wheel_redraw:
    mov     w0, w23
    bl      app_redraw
wheel_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- clique / rato ----------
// gui_click: clique imediato (serie espaco/Enter).
// gui_mouse_down/up: rato USB (arrastar janelas).
// gui_click_right: botao direito (bandeira Minesweeper).
gui_click:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, cfg_click_snd
    add     x0, x0, :lo12:cfg_click_snd
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sound_click
1:
    ldp     x29, x30, [sp], #16
    adrp    x0, mouse_is_down
    add     x0, x0, :lo12:mouse_is_down
    str     wzr, [x0]
    mov     w0, #0
    b       gui_click_common
gui_mouse_down:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, cfg_click_snd
    add     x0, x0, :lo12:cfg_click_snd
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sound_click
1:
    ldp     x29, x30, [sp], #16
    adrp    x0, mouse_is_down
    add     x0, x0, :lo12:mouse_is_down
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       gui_click_common
gui_mouse_up:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mouse_is_down
    add     x0, x0, :lo12:mouse_is_down
    ldr     w1, [x0]
    str     wzr, [x0]
    adrp    x0, drag_active
    add     x0, x0, :lo12:drag_active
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
    adrp    x0, cfg_click_snd
    add     x0, x0, :lo12:cfg_click_snd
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
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w19, [x0]               // px
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w20, [x0]               // py
    adrp    x0, login_active
    add     x0, x0, :lo12:login_active
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, w19
    mov     w1, w20
    bl      login_click
    bl      cursor_draw
    b       click_done2
1:
    // alt+tab aberto: clique escolhe pelo icone
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    ldr     w0, [x0]
    cbz     w0, click_no_alttab
    bl      alttab_click            // w0=1 se consumiu
    cbnz    w0, click_done2
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    str     wzr, [x0]
    b       click_redraw_all
click_no_alttab:
    // barra superior: icone abre/troca/fecha o menu;
    // menu aberto consome cliques (fora fecha)
    mov     w0, w19
    mov     w1, w20
    bl      topbar_hit
    cmp     w0, #0
    b.lt    1f
    bl      topbar_menu_open        // toggle/troca
    b       click_redraw_all
1:  bl      topbar_menu_is_open
    cbz     w0, 2f
    mov     w0, w19
    mov     w1, w20
    bl      topbar_menu_click       // dentro age; fora fecha
    b       click_redraw_all
2:  cmp     w20, #TOPBAR_H
    b.lt    click_done2             // barra sem icone: consome
    bl      menu_ctx_is_open
    cbz     w0, click_no_menu
    mov     w0, w19
    mov     w1, w20
    bl      menu_ctx_click
    cmp     w0, #0
    b.lt    click_redraw_all
    bl      menu_ctx_dispatch        // w0=id escolhido
    b       click_redraw_all
click_no_menu:
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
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
    adrp    x1, launchpad_page
    add     x1, x1, :lo12:launchpad_page
    str     w0, [x1]
    b       click_redraw_all
1:  cmp     w19, #96
    b.ge    1f
    cmp     w20, #320
    b.lt    click_launchpad_icons
    cmp     w20, #400
    b.ge    click_launchpad_icons
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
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
    adrp    x1, launchpad_page
    add     x1, x1, :lo12:launchpad_page
    ldr     w1, [x1]
    cmp     w1, w0
    b.ge    click_redraw_all
    add     w1, w1, #1
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    str     w1, [x0]
    b       click_redraw_all
click_launchpad_icons:
    bl      launchpad_icon_at
    cmp     w0, #0
    b.lt    8f
    mov     w22, w0
    bl      pia_wm_entry_pin_id
    cmp     w0, #APP_TRASH
    b.eq    8f                      // lixeira: clique abre
    cbnz    w23, 7f                 // botao direito: fixa/desafixa
    // clique no distintivo (canto sup. direito do icone)?
    and     w1, w22, #3
    // coluna/linha dentro da pagina: id - pagina*8
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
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
7:  mov     w0, w22
    bl      pia_wm_entry_pin_id
    mov     w2, w0
    mov     w0, w19
    mov     w1, w20
    bl      menu_open_app
    b       click_redraw_all
8:  bl      launchpad_icon_at       // entrada sob o cursor
    mov     w22, w0
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    str     wzr, [x0]
    cmp     w22, #0
    b.lt    click_redraw_all
    mov     w0, w22
    bl      pia_wm_open_index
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
    mov     w2, w21                 // direito: menu contextual
    mov     w0, w19
    mov     w1, w20
    bl      menu_open_app
    b       click_redraw_all
3:  cmp     w21, #APP_PIA
    b.lt    4f
    mov     w0, w21
    bl      pia_slot_for_window
    cmp     w0, #0
    b.ge    4f
    bl      launchpad_open_animate  // generico sem app: gaveta
    b       click_done2
4:  // minimizada -> restaura; focada -> minimiza; senao levanta
    mov     w0, w21
    bl      app_is_min
    cbnz    w0, 2f
    mov     w0, w21
    bl      app_is_open
    cbz     w0, 2f
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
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
    adrp    x0, app_order
    add     x0, x0, :lo12:app_order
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
    // botoes da barra de titulo (ly<28): fechar a direita,
    // minimizar/padrao/maximizar a esquerda
    cmp     w25, #28
    b.ge    click_not_title_btn
    sub     w0, w26, #32
    cmp     w24, w0
    b.lt    1f
    mov     w0, w22
    bl      pia_wm_is_pia_window
    cbz     w0, 2f
    mov     w0, w22
    mov     w1, #0
    bl      pia_wm_close_window
    b       click_redraw_all
2:  mov     w0, w22
    bl      app_close
    b       click_redraw_all
1:  cmp     w24, #32
    b.ge    1f
    mov     w0, w22
    bl      app_minimize
    b       click_redraw_all
1:  cmp     w24, #60
    b.ge    1f
    mov     w0, w22
    bl      app_raise
    mov     w0, w22
    bl      app_restore_default
    b       click_redraw_all
1:  cmp     w24, #88
    b.ge    click_title_drag
    mov     w0, w22
    bl      app_raise
    mov     w0, w22
    bl      app_toggle_max
    b       click_redraw_all
click_title_drag:
    mov     w0, w22
    bl      app_raise
    // arrastar se rato premido e nao maximizada
    adrp    x0, mouse_is_down
    add     x0, x0, :lo12:mouse_is_down
    ldr     w0, [x0]
    cbz     w0, click_redraw_all
    adrp    x0, win_max
    add     x0, x0, :lo12:win_max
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
    adrp    x0, mouse_is_down
    add     x0, x0, :lo12:mouse_is_down
    ldr     w0, [x0]
    cbz     w0, click_redraw_all
    adrp    x0, win_max
    add     x0, x0, :lo12:win_max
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
    cbz     w23, 1f
    mov     w0, w19
    mov     w1, w20
    adrp    x2, menu_desktop_items
    add     x2, x2, :lo12:menu_desktop_items
    mov     w3, #3
    mov     w4, #2
    mov     w5, #0
    bl      menu_ctx_open
    b       click_redraw_all
1:  adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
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
    b.ne    4f
    bl      settings_on_open
    b       1f
4:  cmp     w0, #APP_BROWSER
    b.ne    5f
    bl      browser_on_open
    b       1f
5:  cmp     w0, #APP_TERM
    b.ne    1f
    bl      term_on_open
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
    adrp    x0, login_active
    add     x0, x0, :lo12:login_active
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, w19
    bl      login_key
    b       key_done
1:
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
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
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    str     wzr, [x0]
    bl      gui_redraw_all
    b       key_done
key_no_alttab:
    mov     w0, w19
    bl      topbar_menu_key         // Esc fecha menu da barra
    cbz     w0, 1f
    bl      gui_redraw_all
    b       key_done
1:  cmp     w19, #27                // Esc fecha menu contextual
    b.ne    1f
    bl      menu_ctx_is_open
    cbz     w0, 1f
    bl      menu_ctx_close
    bl      gui_redraw_all
    b       key_done
    // Navegador/Terminal com foco recebem as teclas primeiro
    // (Ctrl-T novo separador, Ctrl-C/D/Z/R no pish, texto sem
    // o gestor roubar f/m/r/z/x/q). Ctrl-Q e Alt+Tab USB
    // continuam globais; combos Ctrl-G/B/N/P do gestor nao
    // atuam nestas duas apps (documentado no browser/term).
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w0, [x0]
    cmp     w0, #APP_BROWSER
    b.eq    key_browser
    cmp     w0, #APP_TERM
    b.ne    1f
    mov     w0, w19
    bl      term_key
    cbz     w0, 1f
    mov     w0, #APP_TERM
    bl      app_redraw_content
    b       key_done
key_browser:
    mov     w0, w19
    bl      browser_key
    cbz     w0, 1f
    mov     w0, #APP_BROWSER
    bl      app_redraw_content
    b       key_done
1:  cmp     w19, #20                // Ctrl-T: alt+tab serie
    b.eq    key_alttab_open
    cmp     w19, #'`'
    b.eq    key_alttab_open
    // modos mover (1) / redimensionar (2)
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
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
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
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
    // Editor/Email/Folha/Slides - ver abaixo)
    cmp     w19, #7
    b.eq    key_ctrl_move
    cmp     w19, #2
    b.eq    key_ctrl_resize
    cmp     w19, #14
    b.eq    key_ctrl_min
    cmp     w19, #16
    b.eq    key_ctrl_max
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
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
    bl      pia_wm_entry_pin_id
    bl      dock_toggle_pin
    bl      gui_redraw_all
    b       key_done
key_page_prev:
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    ldr     w1, [x0]
    cbz     w1, key_done
    sub     w1, w1, #1
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_page_next:
    bl      pia_wm_pages
    sub     w0, w0, #1
    adrp    x1, launchpad_page
    add     x1, x1, :lo12:launchpad_page
    ldr     w1, [x1]
    cmp     w1, w0
    b.ge    key_done
    add     w1, w1, #1
    adrp    x0, launchpad_page
    add     x0, x0, :lo12:launchpad_page
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_launchpad_close:
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    str     wzr, [x0]
    bl      gui_redraw_all
    b       key_done
key_no_launchpad:
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w20, [x0]               // foco
    cmp     w20, #0
    b.lt    1f
    mov     w0, w20
    bl      pia_wm_is_pia_window
    cbnz    w0, key_pia
1:
    cmp     w19, #'f'
    b.eq    key_maybe_dock_pin
    cmp     w19, #'F'
    b.ne    key_not_dock_pin
key_maybe_dock_pin:
    cmp     w20, #APP_EDITOR
    b.eq    key_not_dock_pin
    cmp     w20, #APP_EMAIL
    b.eq    key_not_dock_pin
    cmp     w20, #APP_SHEET
    b.eq    key_not_dock_pin
    cmp     w20, #APP_SLIDES
    b.eq    key_not_dock_pin
    cmp     w20, #APP_MINES
    b.eq    key_not_dock_pin
    cmp     w20, #APP_PIA
    b.ge    key_not_dock_pin
    bl      dock_hover_at
    cmp     w0, #0
    b.le    key_not_dock_pin
    bl      dock_item_id
    bl      dock_toggle_pin
    bl      gui_redraw_all
    b       key_done
key_not_dock_pin:
    cmp     w20, #APP_FILES
    b.eq    key_files
    cmp     w20, #APP_TRASH
    b.eq    key_trash
    cmp     w20, #APP_SETTINGS
    b.eq    key_settings
    cmp     w19, #27
    b.eq    key_unfocus
    // gestor de janelas (precisa de foco valido); apps de
    // texto isentas de m/r/z/x (letras sao texto): Email,
    // Folha, Slides (Editor captura acima).
    // Nelas usa Ctrl-G/B/N/P ou o rato.
    cmp     w20, #APP_EMAIL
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
    cmp     w20, #APP_SHEET
    b.eq    key_media
    cmp     w20, #APP_SLIDES
    b.eq    key_media
    cmp     w20, #APP_EMAIL
    b.eq    key_mail
    cmp     w19, #'l'
    b.eq    key_launchpad_open
    cmp     w19, #'L'
    b.eq    key_launchpad_open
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
    b       key_desktop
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
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    key_done
    b       key_mode_move
key_ctrl_resize:
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    key_done
    b       key_mode_resize
key_ctrl_min:
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w20, [x0]
    cmp     w20, #0
    b.lt    key_done
    b       key_minimize
key_ctrl_max:
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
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
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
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
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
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
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w0, [x0]
    bl      pia_wm_select_window
    adrp    x0, pia_redraw_requested
    add     x0, x0, :lo12:pia_redraw_requested
    ldr     w0, [x0]
    cbz     w0, key_done
3:  adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    ldr     w0, [x0]
    bl      app_redraw
    b       key_done
1:  bl      gui_redraw_all
    b       key_done
key_media:
    mov     w0, w20
    bl      media_id_traduz
    mov     w1, w19
    bl      media_key
    mov     w0, w20
    bl      app_redraw
    b       key_done
key_mail:
    mov     w0, #11
    mov     w1, w19
    bl      mail_key
    mov     w0, w20
    bl      app_redraw
    b       key_done
key_mode_move:
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
    mov     w1, #1
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_mode_resize:
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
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
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
    mov     w1, #-1
    str     w1, [x0]
    bl      gui_redraw_all
    b       key_done
key_click:
    bl      gui_click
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
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    ldr     w0, [x0]
    cbnz    w0, 2f
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    ldr     w0, [x0]
    cbnz    w0, 2f
    bl      monitor_sample          // CPU% + historico (1x/s)
    bl      clock_service_tick
    bl      cursor_restore
    bl      gui_draw_desktop        // inclui barra/menu (relogio 1s)
    bl      menu_ctx_draw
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
    adrp    x4, win_cur_id
    add     x4, x4, :lo12:win_cur_id
    str     w19, [x4]
    adrp    x4, win_cur_x
    add     x4, x4, :lo12:win_cur_x
    str     w0, [x4]
    adrp    x4, win_cur_y
    add     x4, x4, :lo12:win_cur_y
    str     w1, [x4]
    adrp    x4, win_cur_w
    add     x4, x4, :lo12:win_cur_w
    str     w2, [x4]
    adrp    x4, win_cur_h
    add     x4, x4, :lo12:win_cur_h
    str     w3, [x4]
    add     w0, w0, #8
    add     w1, w1, #36
    sub     w2, w2, #16
    sub     w3, w3, #44
    adrp    x4, win_content_x
    add     x4, x4, :lo12:win_content_x
    str     w0, [x4]
    adrp    x4, win_content_y
    add     x4, x4, :lo12:win_content_y
    str     w1, [x4]
    adrp    x4, win_content_w
    add     x4, x4, :lo12:win_content_w
    str     w2, [x4]
    adrp    x4, win_content_h
    add     x4, x4, :lo12:win_content_h
    str     w3, [x4]
    adrp    x4, gui_focus
    add     x4, x4, :lo12:gui_focus
    ldr     w0, [x4]
    cmp     w0, w19
    cset    w0, eq
    adrp    x4, win_focused
    add     x4, x4, :lo12:win_focused
    str     w0, [x4]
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
    bl      pia_wm_is_pia_window
    cbnz    w0, content_new
    cmp     w19, #APP_TERM
    b.eq    content_new             // Terminal pish (v0.13)
    cmp     w19, #7
    b.ge    content_new
    // apps internas 0-6: offset centrado, clip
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
    cmp     w19, #APP_CAL
    b.eq    draw_cal
    cmp     w19, #APP_CLOCK
    b.eq    draw_clockapp
    cmp     w19, #APP_MONITOR
    b.eq    draw_monitor_legacy
    b       content_done
draw_monitor_legacy:
    mov     w0, #0
    mov     w1, #0
    bl      draw_offset_set
    bl      monitor_draw
    b       content_done
draw_cal:
    bl      cal_draw
    b       content_done
draw_clockapp:
    bl      clockapp_draw
    b       content_done
content_new:
    // apps novas: offset 0, clip = area de conteudo
    mov     w0, #0
    mov     w1, #0
    bl      draw_offset_set
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w0, [x0]
    sub     w0, w0, #6
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    sub     w1, w1, #8
    adrp    x2, win_cur_x
    add     x2, x2, :lo12:win_cur_x
    ldr     w2, [x2]
    adrp    x3, win_cur_w
    add     x3, x3, :lo12:win_cur_w
    ldr     w3, [x3]
    add     w2, w2, w3
    sub     w2, w2, #2
    adrp    x3, win_cur_y
    add     x3, x3, :lo12:win_cur_y
    ldr     w3, [x3]
    adrp    x4, win_cur_h
    add     x4, x4, :lo12:win_cur_h
    ldr     w4, [x4]
    add     w3, w3, w4
    sub     w3, w3, #2
    bl      clip_set
    mov     w0, w19
    bl      pia_wm_is_pia_window
    cbnz    w0, draw_pia
    cmp     w19, #APP_FILES
    b.eq    draw_files
    cmp     w19, #APP_TRASH
    b.eq    draw_trash
    cmp     w19, #APP_SETTINGS
    b.eq    draw_settings
    cmp     w19, #APP_MONITOR
    b.eq    draw_monitor
    cmp     w19, #APP_EMAIL
    b.eq    draw_mail
    cmp     w19, #APP_BROWSER
    b.eq    draw_browser
    cmp     w19, #APP_TERM
    b.eq    draw_term
    mov     w0, w19
    bl      media_id_traduz
    bl      media_draw_app
    b       content_done
draw_pia:
    mov     w0, w19
    bl      pia_wm_select_window
    cmp     w0, #0
    b.lt    1f
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w0, [x0]
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    adrp    x2, win_content_w
    add     x2, x2, :lo12:win_content_w
    ldr     w2, [x2]
    adrp    x3, win_content_h
    add     x3, x3, :lo12:win_content_h
    ldr     w3, [x3]
    bl      pia_dispatch_draw        // offset+clip do conteudo
    cmp     w0, #2
    b.eq    2f
    adrp    x0, pia_close_requested
    add     x0, x0, :lo12:pia_close_requested
    ldr     w0, [x0]
    cbz     w0, content_done
2:  adrp    x0, pia_wm_close_pending_win
    add     x0, x0, :lo12:pia_wm_close_pending_win
    add     w1, w19, #1
    str     w1, [x0]                // apps_draw_all fecha a seguir
    b       content_done
1:  adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w0, [x0]
    add     w0, w0, #16
    adrp    x1, win_content_y
    add     x1, x1, :lo12:win_content_y
    ldr     w1, [x1]
    add     w1, w1, #16
    adrp    x2, str_pia_none
    add     x2, x2, :lo12:str_pia_none
    movz    w3, #29818
    movk    w3, #95, lsl #16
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
draw_mail:
    mov     w0, #11
    bl      mail_draw_app
    b       content_done
draw_browser:
    bl      browser_draw
    b       content_done
draw_term:
    bl      term_draw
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
    mov     w0, w19
    bl      pia_wm_is_pia_window
    cbnz    w0, click_new
    cmp     w19, #APP_TERM
    b.eq    click_new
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
    cmp     w19, #APP_CAL
    b.eq    click_cal
    cmp     w19, #APP_CLOCK
    b.eq    click_clock
    b       content_click_done
click_cal:
    mov     w0, w20
    mov     w1, w21
    bl      cal_click
    b       content_click_done
click_clock:
    mov     w0, w20
    mov     w1, w21
    bl      clock_click
    b       content_click_done
click_new:
    mov     w0, w19
    bl      pia_wm_is_pia_window
    cbnz    w0, click_pia
    cmp     w19, #APP_FILES
    b.eq    click_files
    cmp     w19, #APP_TRASH
    b.eq    click_trash
    cmp     w19, #APP_SETTINGS
    b.eq    click_settings
    cmp     w19, #APP_MONITOR
    b.eq    content_click_done
    cmp     w19, #APP_EMAIL
    b.eq    click_mail
    cmp     w19, #APP_BROWSER
    b.eq    click_browser
    cmp     w19, #APP_TERM
    b.eq    click_term
    mov     w0, w19
    bl      media_id_traduz
    mov     w1, w20
    mov     w2, w21
    bl      media_click
    b       content_click_done
click_pia:
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    bl      pia_wm_click_content_window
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
    mov     w0, #11
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22                 // direito: menu contextual
    bl      mail_click
    b       content_click_done
click_browser:
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      browser_click
    b       content_click_done
click_term:
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    bl      term_click
    b       content_click_done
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
1:  adrp    x0, month_days
    add     x0, x0, :lo12:month_days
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
    movz    x1, #20864
    movk    x1, #1, lsl #16
    udiv    x19, x0, x1             // dias extra
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w20, [x0]
    adrp    x0, cal_base_month
    add     x0, x0, :lo12:cal_base_month
    ldr     w21, [x0]
    adrp    x0, cal_base_day
    add     x0, x0, :lo12:cal_base_day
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
    adrp    x4, str_cal_pp
    add     x4, x4, :lo12:str_cal_pp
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
    adrp    x4, str_cal_nn
    add     x4, x4, :lo12:str_cal_nn
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    // titulo "Mes Ano" centrado, negrito por dupla passagem
    adrp    x0, cal_view_month
    add     x0, x0, :lo12:cal_view_month
    ldr     w19, [x0]               // mes vista
    adrp    x0, cal_view_year
    add     x0, x0, :lo12:cal_view_year
    ldr     w20, [x0]               // ano vista
    adrp    x21, month_names
    add     x21, x21, :lo12:month_names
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
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w25, w24
    add     w0, w0, #8
    mov     w1, #(CAL_Y+41)
    mov     w2, w20
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    mov     w0, #(CAL_X+240)
    mov     w1, #(CAL_Y+60)
    mov     w2, #80
    mov     w3, #3
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
    // cabecalho dos dias da semana em faixa
    mov     w0, #(CAL_X+16)
    mov     w1, #(CAL_Y+70)
    mov     w2, #512
    mov     w3, #24
    mov     w4, #12
    movz    w5, #59866
    movk    w5, #239, lsl #16
    bl      fill_rounded_rect
    mov     w21, #0
1:  cmp     w21, #7
    b.ge    2f
    mov     w0, #72
    mul     w0, w21, w0
    add     w0, w0, #(CAL_X+40)
    mov     w1, #(CAL_Y+74)
    adrp    x2, weekday_names
    add     x2, x2, :lo12:weekday_names
    ldr     x2, [x2, w21, uxtw #3]
    cbz     w21, 3f
    cmp     w21, #6
    b.eq    3f
    movz    w3, #29818
    movk    w3, #95, lsl #16
    b       4f
3:  movz    w3, #20285
    movk    w3, #217, lsl #16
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
    movz    w5, #43144
    movk    w5, #180, lsl #16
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
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    b       5f
4:  movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #61154
    movk    w6, #242, lsl #16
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
    movz    w3, #12859
    movk    w3, #23, lsl #16
    b       9f
8:  movz    w3, #20285
    movk    w3, #217, lsl #16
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
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    ldr     w0, [sp, #72]
    add     w0, w0, #34
    ldr     w1, [sp, #76]
    add     w1, w1, #33
    mov     w2, #3
    movz    w3, #20285
    movk    w3, #217, lsl #16
    bl      fill_circle
10: add     w24, w24, #1
    b       cal_day_loop
cal_grid_done:
    // rodape: botoes ajustar base + nota
    mov     w0, #(CAL_X+16)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    adrp    x4, str_cal_hoje
    add     x4, x4, :lo12:str_cal_hoje
    mov     w5, #BTN_ACCENT
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+116)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    adrp    x4, str_cal_d1
    add     x4, x4, :lo12:str_cal_d1
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+216)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    adrp    x4, str_cal_m1
    add     x4, x4, :lo12:str_cal_m1
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+316)
    mov     w1, #(CAL_Y+390)
    mov     w2, #90
    mov     w3, #30
    adrp    x4, str_cal_a1
    add     x4, x4, :lo12:str_cal_a1
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    mov     w0, #(CAL_X+16)
    mov     w1, #(CAL_Y+430)
    adrp    x2, str_cal_nota
    add     x2, x2, :lo12:str_cal_nota
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// cal_shift_view: w0=meses com sinal
cal_shift_view:
    adrp    x1, cal_view_month
    add     x1, x1, :lo12:cal_view_month
    ldr     w2, [x1]
    adrp    x3, cal_view_year
    add     x3, x3, :lo12:cal_view_year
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
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       cal_click_done
cal_btn_hoje:
    bl      cal_today
    adrp    x3, cal_view_year
    add     x3, x3, :lo12:cal_view_year
    str     w0, [x3]
    adrp    x3, cal_view_month
    add     x3, x3, :lo12:cal_view_month
    str     w1, [x3]
    b       cal_click_done
cal_btn_d1:
    // base +1 dia (com transbordo de mes/ano via cal_today inverso:
    // avancar base diretamente)
    stp     x21, x22, [sp, #-16]!
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w21, [x0]
    adrp    x0, cal_base_month
    add     x0, x0, :lo12:cal_base_month
    ldr     w22, [x0]
    mov     w0, w21
    mov     w1, w22
    bl      days_in_month
    adrp    x1, cal_base_day
    add     x1, x1, :lo12:cal_base_day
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
2:  adrp    x1, cal_base_month
    add     x1, x1, :lo12:cal_base_month
    str     w22, [x1]
    adrp    x1, cal_base_year
    add     x1, x1, :lo12:cal_base_year
    str     w21, [x1]
    adrp    x1, cal_base_day
    add     x1, x1, :lo12:cal_base_day
1:  str     w2, [x1]
    ldp     x21, x22, [sp], #16
    b       cal_click_done
cal_btn_m1:
    adrp    x0, cal_base_month
    add     x0, x0, :lo12:cal_base_month
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #12
    b.le    1f
    mov     w1, #1
    adrp    x2, cal_base_year
    add     x2, x2, :lo12:cal_base_year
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
// RELOGIO
// Janela 90,30 560x640 (centro x=370). Grade unica de 4
// colunas de 108 px com passo 116 a partir de CLK_X=142:
// 142/258/374/490, bloco 142..598 centrado na janela.
// Abas, estilo e +1 hora/+1 min partilham colunas/larguras;
// mostrador e pilula digital centrados em CLK_CX=370.
// ============================================================
.equ CLK_X, 142
.equ CLK_Y, 90
.equ CLK_CX, 370                    // CLK_X+228 = centro janela
.equ CLK_CY, 290                    // CLK_Y+200
.equ CLK_R, 150

// clock_now: -> w0=hora w1=min w2=seg
clock_now:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      uptime_seconds
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x1, [x1]
    add     x0, x0, x1
    movz    x1, #20864
    movk    x1, #1, lsl #16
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
    adrp    x0, line_thickness
    add     x0, x0, :lo12:line_thickness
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
    adrp    x2, trig60
    add     x2, x2, :lo12:trig60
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
    movz    w3, #50868
    movk    w3, #207, lsl #16
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #152
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #144
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #138
    movz    w3, #59866
    movk    w3, #239, lsl #16
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #134
    movz    w3, #65535
    movk    w3, #255, lsl #16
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
    movz    w4, #12859
    movk    w4, #23, lsl #16
    b       4f
3:  mov     w2, #3
    mov     w3, #3
    movz    w4, #45236
    movk    w4, #159, lsl #16
4:  bl      fill_rect
    add     w19, w19, #1
    b       1b
2:  // numeros 12/3/6/9
    mov     w0, #(CLK_CX-8)
    mov     w1, #(CLK_CY-124)
    adrp    x2, str_clk_12
    add     x2, x2, :lo12:str_clk_12
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    mov     w0, #(CLK_CX+112)
    mov     w1, #(CLK_CY-8)
    mov     w2, #'3'
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_char_t
    mov     w0, #(CLK_CX-4)
    mov     w1, #(CLK_CY+108)
    mov     w2, #'6'
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_char_t
    mov     w0, #(CLK_CX-120)
    mov     w1, #(CLK_CY-8)
    mov     w2, #'9'
    movz    w3, #29818
    movk    w3, #95, lsl #16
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
    movz    w4, #12859
    movk    w4, #23, lsl #16
    bl      draw_line
    // minutos
    mov     w0, w20
    mov     w1, #118
    bl      hand_endpoint
    mov     w2, w0
    mov     w3, w1
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    movz    w4, #28810
    movk    w4, #23, lsl #16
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
    movz    w4, #20285
    movk    w4, #217, lsl #16
    bl      draw_line
    mov     w0, w21
    mov     w1, #130
    bl      hand_endpoint
    mov     w2, w0
    mov     w3, w1
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    movz    w4, #20285
    movk    w4, #217, lsl #16
    bl      draw_line
    // centro ambar
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #8
    movz    w3, #35642
    movk    w3, #232, lsl #16
    bl      fill_circle
    mov     w0, #CLK_CX
    mov     w1, #CLK_CY
    mov     w2, #3
    movz    w3, #12859
    movk    w3, #23, lsl #16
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
    mov     w0, #(CLK_X+150)
    mov     w1, #(CLK_Y+361)
    mov     w2, #160
    mov     w3, #32
    mov     w4, #16
    movz    w5, #50868
    movk    w5, #207, lsl #16
    bl      fill_rounded_rect
    mov     w0, #(CLK_CX-80)
    mov     w1, #(CLK_Y+358)
    mov     w2, #160
    mov     w3, #32
    mov     w4, #16
    movz    w5, #9775
    movk    w5, #16, lsl #16
    bl      fill_rounded_rect
    // digital centrado ao pixel na pilula (medido na fonte)
    mov     x0, x22
    mov     w1, #2
    bl      text_width_p
    lsr     w0, w0, #1
    mov     w1, #CLK_CX
    sub     w0, w1, w0
    mov     w1, #(CLK_Y+363)
    mov     x2, x22
    movz    w3, #65535
    movk    w3, #255, lsl #16
    mov     w4, #2
    bl      draw_text_s
    // botoes +1h +1m
    mov     w0, #(CLK_X+116)
    mov     w1, #(CLK_Y+398)
    mov     w2, #108
    mov     w3, #34
    adrp    x4, str_clk_h
    add     x4, x4, :lo12:str_clk_h
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, #11
    bl      draw_button2
    mov     w0, #(CLK_X+232)
    mov     w1, #(CLK_Y+398)
    mov     w2, #108
    mov     w3, #34
    adrp    x4, str_clk_m
    add     x4, x4, :lo12:str_clk_m
    mov     w5, #BTN_ACCENT
    mov     w6, #BTN_AUTO
    mov     w7, #11
    bl      draw_button2
    bl      clock_tabs_draw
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
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      clock_click_new
    cbz     w0, clock_click_old
    ldp     x19, x30, [sp], #16
    ret
clock_click_old:
    mov     w0, w19
    ldp     x19, x30, [sp], #16
    cmp     w1, #458
    b.lt    9f
    cmp     w1, #492
    b.ge    9f
    cmp     w0, #168
    b.lt    9f
    cmp     w0, #276
    b.lt    1f
    cmp     w0, #284
    b.lt    9f
    cmp     w0, #392
    b.ge    9f
    mov     x0, #60
    b       2f
1:  mov     x0, #3600
2:  adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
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
3:  adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
    mov     w0, #APP_CLOCK
    bl      app_redraw
    mov     w0, #1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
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

// ---------- idioma (v0.8: titulos/menus principais) ----------
.section .text,"ax",@progbits
// tr_pick: x0=pt-BR x1=English -> x0 conforme cfg_idioma
tr_pick:
    adrp    x2, cfg_idioma
    add     x2, x2, :lo12:cfg_idioma
    ldr     w2, [x2]
    cbz     w2, 1f
    mov     x0, x1
1:  ret
// app_title_ptr/app_short_ptr: w0=app -> x0 nome no idioma
app_title_ptr:
    adrp    x1, cfg_idioma
    add     x1, x1, :lo12:cfg_idioma
    ldr     w1, [x1]
    adrp    x2, app_titles
    add     x2, x2, :lo12:app_titles
    cbz     w1, 1f
    adrp    x2, app_titles_en
    add     x2, x2, :lo12:app_titles_en
1:  ldr     x0, [x2, w0, uxtw #3]
    ret
app_short_ptr:
    adrp    x1, cfg_idioma
    add     x1, x1, :lo12:cfg_idioma
    ldr     w1, [x1]
    adrp    x2, app_short
    add     x2, x2, :lo12:app_short
    cbz     w1, 1f
    adrp    x2, app_short_en
    add     x2, x2, :lo12:app_short_en
1:  ldr     x0, [x2, w0, uxtw #3]
    ret
// ---------- dados das apps ----------
.section .rodata,"a",@progbits
.align 3
app_geoms:      // x,y,w,h iniciais
    .word 60, 60, 460, 300          // 0 Terminal
    .word 90, 50, 700, 520          // 2 Editor
    .word 180, 60, 560, 480         // 3 Calendario
    .word 620, 80, 320, 460         // 4 Calculadora
    .word 90, 30, 560, 640          // 5 Relogio
    .word 260, 40, 460, 560         // 6 Minesweeper
    .word 240, 70, 560, 480         // 7 Monitor
    .word 200, 80, 620, 460         // 8 MIDI
    .word 140, 60, 720, 520         // 9 Imagens
    .word 260, 90, 520, 440         // 10 Musica
    .word 120, 60, 760, 540         // 11 Email
    .word 160, 70, 700, 500         // 12 Video
    .word 100, 50, 800, 560         // 14 Folha
    .word 140, 60, 740, 520         // 15 Slides
    .word 300, 80, 440, 460         // 16 3D
    .word 150, 60, 720, 520         // 17 Ficheiros
    .word 260, 90, 560, 460         // 18 Lixeira
    .word 130, 50, 760, 540         // 17 Configuracoes
    .word 110, 40, 820, 560         // 18 Navegador
    .word 260, 90, 496, 424         // 19 .pia (desc manda ao abrir)
    .word 288, 112, 496, 424        // 20 .pia
    .word 316, 134, 496, 424        // 21 .pia
    .word 344, 156, 496, 424        // 22 .pia
app_mins:       // largura,altura minimas por app
    .word 340, 240                  // Terminal
    .word 480, 360                  // Editor
    .word 440, 400                  // Calendario
    .word 300, 420                  // Calculadora
    .word 460, 560                  // Relogio
    .word 440, 520                  // Minesweeper
    .word 420, 380                  // Monitor
    .word 420, 320                  // MIDI
    .word 420, 340                  // Imagens
    .word 380, 320                  // Musica
    .word 480, 360                  // Email
    .word 440, 340                  // Video
    .word 520, 380                  // Folha
    .word 480, 360                  // Slides
    .word 320, 340                  // 3D
    .word 480, 360                  // Ficheiros
    .word 420, 320                  // Lixeira
    .word 620, 440                  // Configuracoes
    .word 560, 420                  // Navegador
    .word 256, 204                  // .pia (desc manda ao abrir)
    .word 256, 204
    .word 256, 204
    .word 256, 204
app_colors:
    .word 0x000E4A5A, 0x001E7A4F, 0x007A3E6E, 0x00C05A1E
    .word 0x0020508A, 0x00A93424, 0x00145A5E, 0x005A2E7A
    .word 0x001E6E7A, 0x00A32E5E, 0x0020508A, 0x001E7A4F
    .word 0x00C05A1E, 0x001E7A4F, 0x00B96A1E, 0x002E3A7A
    .word 0x002E6E8E, 0x005A5A5A, 0x00334A52, 0x000E5A7A
    .word 0x007A3E1E, 0x007A3E1E, 0x007A3E1E, 0x007A3E1E
app_colors_light:
    .word 0x001B7A8C, 0x0035A468, 0x00A35C93, 0x00E88B3A
    .word 0x003A74B8, 0x00D94F3D, 0x002E8A8E, 0x008E5AA3
    .word 0x0035A4BC, 0x00D95E8E, 0x003A74B8, 0x0035A468
    .word 0x00E88B3A, 0x0035A468, 0x00E8A83A, 0x005E6EA3
    .word 0x005E9EB8, 0x008A8A8A, 0x005F7A8A, 0x0035A4BC
    .word 0x00E88B3A, 0x00E88B3A, 0x00E88B3A, 0x00E88B3A
app_titles:
    .quad gui_str_win1, str_app_editor, str_app_cal
    .quad str_app_calc, str_app_clock, str_app_mines
    .quad str_app_monitor, str_app_midi, str_app_images
    .quad str_app_music, str_app_email
    .quad str_app_video, str_app_sheet
    .quad str_app_slides, str_app_3d
    .quad str_app_files, str_app_trash, str_app_settings
    .quad str_app_browser
    .quad str_app_pia, str_app_pia, str_app_pia, str_app_pia
app_short:
    .quad str_short_term, str_short_editor
    .quad str_short_cal, str_short_calc, str_short_clock
    .quad str_short_mines, str_short_monitor, str_short_midi
    .quad str_short_images, str_short_music, str_short_email
    .quad str_short_video
    .quad str_short_sheet, str_short_slides, str_short_3d
    .quad str_short_files, str_short_trash, str_short_settings
    .quad str_short_browser
    .quad str_short_pia, str_short_pia, str_short_pia, str_short_pia
app_titles_en:
    .quad str_en_term, str_en_editor, str_en_cal
    .quad str_en_calc, str_en_clock, str_en_mines
    .quad str_en_monitor, str_app_midi, str_en_images
    .quad str_en_music, str_app_email
    .quad str_en_video, str_en_sheet
    .quad str_en_slides, str_app_3d
    .quad str_en_files, str_en_trash, str_en_settings
    .quad str_en_browser
    .quad str_en_pia, str_en_pia, str_en_pia, str_en_pia
app_short_en:
    .quad str_en_term, str_short_editor
    .quad str_en_cal_s, str_en_calc_s, str_en_clock
    .quad str_en_mines_s, str_short_monitor, str_app_midi
    .quad str_en_images, str_en_music, str_app_email
    .quad str_en_video
    .quad str_en_sheet, str_short_slides, str_app_3d
    .quad str_en_files_s, str_en_trash, str_en_settings
    .quad str_en_browser
    .quad str_short_pia, str_short_pia, str_short_pia, str_short_pia
str_en_term:    .asciz "Terminal"
str_en_editor:  .asciz "Text Editor"
str_en_cal:     .asciz "Calendar"
str_en_calc:    .asciz "Calculator"
str_en_clock:   .asciz "Clock"
str_en_mines:   .asciz "Minesweeper"
str_en_monitor: .asciz "Resource Monitor"
str_en_images:  .asciz "Images"
str_en_music:   .asciz "Music"
str_en_video:   .asciz "Video"
str_en_sheet:   .asciz "Spreadsheet"
str_en_slides:  .asciz "Presentations"
str_en_files:   .asciz "File Manager"
str_en_trash:   .asciz "Trash"
str_en_settings:.asciz "Settings"
str_en_browser: .asciz "Browser"
str_en_pia:     .asciz ".pia App"
str_en_cal_s:   .asciz "Calendar"
str_en_calc_s:  .asciz "Calc."
str_en_mines_s: .asciz "Mines"
str_en_files_s: .asciz "Files"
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
str_app_video:  .asciz "V\355deo"
str_app_audio:  .asciz "\301udio"
str_app_sheet:  .asciz "Planilha"
str_app_slides: .asciz "Apresenta\347\365es"
str_app_3d:     .asciz "3D"
str_app_files:  .asciz "Gerenciador de arquivos"
str_app_trash:  .asciz "Lixeira"
str_app_settings: .asciz "Configura\347\365es"
str_app_browser: .asciz "Navegador"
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
str_short_video:  .asciz "V\355deo"
str_short_audio:  .asciz "\301udio"
str_short_sheet:  .asciz "Planilha"
str_short_slides: .asciz "Slides"
str_short_3d:     .asciz "3D"
str_short_files:  .asciz "Arquivos"
str_short_trash:  .asciz "Lixeira"
str_short_settings: .asciz "Configura\347\365es"
str_short_browser: .asciz "Navegador"
str_short_pia:  .asciz "App .pia"
str_glyph_eq: .asciz "="
str_glyph_fx: .asciz "fx"
str_glyph_term:   .asciz ">_"
str_launchpad:    .asciz "Apps"
str_launchpad_title: .asciz "Apps"
str_launchpad_hint:  .asciz "Clique abre - dir./f fixa no dock - so instalados"
str_launchpad_hint_en: .asciz "Click opens - right-click/f pins to dock - installed only"
str_pin_on:  .asciz "v"
str_pin_off: .asciz "+"
str_dock_cfg: .asciz "/Sistema/Configura\303\247\303\265es/dock.cfg"
str_dock_legado: .asciz "dock.cfg"
str_page_prev: .asciz "<"
str_page_next: .asciz ">"

term_lines:
    .quad tl1, tl2, tl3, tl4, tl5, 0
tl1: .asciz "PiOS-ASM v0.13 - GUI em assembly"
tl2: .asciz "Dock: dir./f fixa apps. l: gaveta de apps."
tl3: .asciz "m mover - r tamanho - z min - x max"
tl4: .asciz "Ctrl-T alt+tab - espaco: clique - Esc foco"
tl5: .asciz "q ou Ctrl-Q: sair para o shell"
str_term_prompt: .asciz "pios> _"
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

str_clk_h: .asciz "+1 hora"
str_clk_12: .asciz "12"
str_clk_m: .asciz "+1 min"

.section .data,"aw",@progbits
.align 3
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
dock_cfg_v13:    .word 0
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
    mov     w5, #TOPBAR_H           // nunca animar sob a barra:
    cmp     w21, w5                 // escreve win_cur direto,
    csel    w21, w21, w5, ge        // fora de app_set_geom
    str     w0, [sp, #48]           // x
    str     w2, [sp, #52]           // w
    str     w3, [sp, #56]           // h
    mov     w22, #0                 // passo 0..5
1:  cmp     w22, #6
    b.ge    9f
    adrp    x0, wm_ease
    add     x0, x0, :lo12:wm_ease
    ldrb    w23, [x0, x22]          // deslocamento ease-out
    cmp     w20, #0
    b.lt    2f
    mov     w0, #28
    sub     w23, w0, w23            // minimizar: inverso
2:  add     w0, w21, w23
    adrp    x1, win_cur
    add     x1, x1, :lo12:win_cur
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
    movz    w5, #7206
    movk    w5, #4, lsl #16
    b       5f
4:  movz    w5, #65535
    movk    w5, #255, lsl #16
5:  mov     w6, w24
    bl      blend_rounded_rect
3:  mov     w0, #18
    bl      wm_delay_ms
    add     w22, w22, #1
    b       1b
9:  adrp    x1, win_cur
    add     x1, x1, :lo12:win_cur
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
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    mov     w1, #1
    str     w1, [x0]
    mov     w19, #0
1:  cmp     w19, #3
    b.ge    9f
    bl      gui_draw_desktop
    adrp    x0, wm_fade
    add     x0, x0, :lo12:wm_fade
    ldrb    w5, [x0, x19]
    cbz     w5, 2f
    mov     w0, #0
    mov     w1, #0
    SCR_W     w2
    SCR_H     w3
    movz    w4, #7206
    movk    w4, #4, lsl #16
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
    adrp    x4, drag_id
    add     x4, x4, :lo12:drag_id
    str     w0, [x4]
    adrp    x4, drag_mode
    add     x4, x4, :lo12:drag_mode
    str     w1, [x4]
    adrp    x4, drag_dx
    add     x4, x4, :lo12:drag_dx
    str     w2, [x4]
    adrp    x4, drag_dy
    add     x4, x4, :lo12:drag_dy
    str     w3, [x4]
    stp     x29, x30, [sp, #-16]!
    bl      app_geom
    adrp    x4, drag_start_w
    add     x4, x4, :lo12:drag_start_w
    str     w2, [x4]
    adrp    x4, drag_start_h
    add     x4, x4, :lo12:drag_start_h
    str     w3, [x4]
    adrp    x4, drag_active
    add     x4, x4, :lo12:drag_active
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
    adrp    x0, drag_active
    add     x0, x0, :lo12:drag_active
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, mouse_is_down
    add     x0, x0, :lo12:mouse_is_down
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, drag_active
    add     x0, x0, :lo12:drag_active
    str     wzr, [x0]
    b       9f
1:  adrp    x0, drag_id
    add     x0, x0, :lo12:drag_id
    ldr     w19, [x0]
    adrp    x0, drag_mode
    add     x0, x0, :lo12:drag_mode
    ldr     w20, [x0]
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w21, [x0]
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w22, [x0]
    mov     w0, w19
    bl      app_geom
    mov     w23, w0                 // x
    mov     w24, w1                 // y
    str     w2, [sp, #56]           // w
    cmp     w20, #1
    b.ne    2f
    adrp    x0, drag_dx
    add     x0, x0, :lo12:drag_dx
    ldr     w0, [x0]
    sub     w23, w21, w0
    adrp    x0, drag_dy
    add     x0, x0, :lo12:drag_dy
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
    adrp    x0, drag_start_w
    add     x0, x0, :lo12:drag_start_w
    ldr     w3, [x0]
    adrp    x0, drag_start_h
    add     x0, x0, :lo12:drag_start_h
    ldr     w4, [x0]
    cmp     w20, #2
    b.eq    3f
    adrp    x0, drag_dx
    add     x0, x0, :lo12:drag_dx
    ldr     w0, [x0]
    sub     w0, w21, w0
    add     w3, w3, w0
3:  cmp     w20, #3
    b.eq    4f
    adrp    x0, drag_dy
    add     x0, x0, :lo12:drag_dy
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
    adrp    x0, gui_focus
    add     x0, x0, :lo12:gui_focus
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
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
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

// draw_wm_banner: faixa com o modo ativo, abaixo da barra
// superior (margem de 12 como antes, agora sob a barra)
draw_wm_banner:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #332
    mov     w1, #TOPBAR_H+14
    mov     w2, #360
    mov     w3, #30
    mov     w4, #15
    movz    w5, #8235
    movk    w5, #4, lsl #16
    mov     w6, #110
    bl      blend_rounded_rect
    mov     w0, #332
    mov     w1, #TOPBAR_H+12
    mov     w2, #360
    mov     w3, #30
    mov     w4, #15
    movz    w5, #35486
    movk    w5, #46, lsl #16
    movz    w6, #11834
    movk    w6, #10, lsl #16
    bl      gradient_rounded_rect
    mov     w0, #333
    mov     w1, #TOPBAR_H+13
    mov     w2, #358
    mov     w3, #28
    mov     w4, #14
    movz    w5, #13892
    movk    w5, #17, lsl #16
    movz    w6, #11834
    movk    w6, #10, lsl #16
    bl      gradient_rounded_rect
    adrp    x0, wm_mode
    add     x0, x0, :lo12:wm_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    1f
    adrp    x2, str_wm_move
    add     x2, x2, :lo12:str_wm_move
    b       2f
1:  adrp    x2, str_wm_resize
    add     x2, x2, :lo12:str_wm_resize
2:  mov     w0, #356
    mov     w1, #TOPBAR_H+19
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_t
    ldp     x19, x30, [sp], #16
    ret

// ---------- alt+tab ----------
// alttab_open: w0=1 se USB (confirmar ao largar Alt)
alttab_open:
    adrp    x1, alttab_usb
    add     x1, x1, :lo12:alttab_usb
    str     w0, [x1]
    adrp    x1, alttab_ids
    add     x1, x1, :lo12:alttab_ids
    mov     w2, #0                  // n
    mov     w3, #WIN_COUNT
1:  cbz     w3, 2f
    sub     w3, w3, #1
    adrp    x4, app_order
    add     x4, x4, :lo12:app_order
    ldrb    w5, [x4, x3]
    adrp    x4, app_open
    add     x4, x4, :lo12:app_open
    ldrb    w6, [x4, x5]
    cbz     w6, 1b
    strb    w5, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  adrp    x1, alttab_n
    add     x1, x1, :lo12:alttab_n
    str     w2, [x1]
    cbz     w2, 9f
    mov     w0, #0
    cmp     w2, #1
    b.le    3f
    mov     w0, #1                  // comecar na anterior
3:  adrp    x1, alttab_sel
    add     x1, x1, :lo12:alttab_sel
    str     w0, [x1]
    adrp    x1, alttab_active
    add     x1, x1, :lo12:alttab_active
    mov     w0, #1
    str     w0, [x1]
9:  ret
alttab_step:                        // w0=+1/-1
    adrp    x1, alttab_n
    add     x1, x1, :lo12:alttab_n
    ldr     w1, [x1]
    cbz     w1, 9f
    adrp    x2, alttab_sel
    add     x2, x2, :lo12:alttab_sel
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
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    str     wzr, [x0]
    adrp    x0, alttab_n
    add     x0, x0, :lo12:alttab_n
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, alttab_sel
    add     x0, x0, :lo12:alttab_sel
    ldr     w0, [x0]
    adrp    x1, alttab_ids
    add     x1, x1, :lo12:alttab_ids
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
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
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
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, alttab_usb
    add     x0, x0, :lo12:alttab_usb
    ldr     w0, [x0]
    cbz     w0, 9f
    bl      alttab_confirm
    bl      gui_redraw_all
9:  ldp     x29, x30, [sp], #16
    ret
// alttab_panel_geom: -> w0=px w1=py w2=cols w3=rows
alttab_panel_geom:
    adrp    x0, alttab_n
    add     x0, x0, :lo12:alttab_n
    ldr     w0, [x0]
    cmp     w0, #7
    b.le    1f
    mov     w2, #7
    b       2f
1:  mov     w2, w0
    cmp     w2, #4
    b.ge    2f
    mov     w2, #4                  // largura minima p/ ajuda
2:  add     w3, w0, w2
    sub     w3, w3, #1
    udiv    w3, w3, w2             // linhas = ceil(n/cols)
    mov     w4, #120
    mul     w0, w2, w4
    add     w0, w0, #24
    mov     w1, #1024
    sub     w0, w1, w0
    lsr     w0, w0, #1              // px
    mov     w4, #112
    mul     w1, w3, w4
    add     w1, w1, #104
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
    mov     w0, #120
    mul     w23, w21, w0
    add     w23, w23, #24           // pw
    mov     w0, #112
    mul     w24, w22, w0
    add     w24, w24, #104           // ph: icones+rotulos+ajuda
    add     w0, w19, #2
    add     w1, w20, #6
    mov     w2, w23
    mov     w3, w24
    mov     w4, #20
    movz    w5, #8235
    movk    w5, #4, lsl #16
    mov     w6, #120
    bl      blend_squircle_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, w23
    mov     w3, w24
    mov     w4, #20
    movz    w5, #35486
    movk    w5, #46, lsl #16
    movz    w6, #19034
    movk    w6, #14, lsl #16
    bl      gradient_squircle_rect
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w23, #2
    sub     w3, w24, #2
    mov     w4, #19
    movz    w5, #13892
    movk    w5, #17, lsl #16
    movz    w6, #9777
    movk    w6, #7, lsl #16
    bl      gradient_squircle_rect
    adrp    x0, alttab_n
    add     x0, x0, :lo12:alttab_n
    ldr     w25, [x0]
    mov     w26, #0                 // i
1:  cmp     w26, w25
    b.ge    9f
    udiv    w0, w26, w21            // linha
    msub    w1, w0, w21, w26        // coluna
    mov     w2, #120
    mul     w1, w1, w2
    add     w1, w1, w19
    add     w1, w1, #16             // tx
    cmp     w25, w21
    b.ge    3f
    sub     w2, w21, w25
    mov     w3, #60
    mul     w2, w2, w3
    add     w1, w1, w2
3:  str     w1, [sp, #72]
    mov     w2, #112
    mul     w0, w0, w2
    add     w0, w0, w20
    add     w0, w0, #16             // ty
    str     w0, [sp, #76]
    adrp    x0, alttab_sel
    add     x0, x0, :lo12:alttab_sel
    ldr     w0, [x0]
    cmp     w0, w26
    b.ne    2f
    ldr     w0, [sp, #72]
    add     w0, w0, #8
    ldr     w1, [sp, #76]
    sub     w1, w1, #4
    mov     w2, #96
    mov     w3, #96
    mov     w4, #21
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
2:  adrp    x0, alttab_ids
    add     x0, x0, :lo12:alttab_ids
    ldrb    w0, [x0, x26]           // id
    str     w0, [sp, #80]
    // icone SSAA 88 squircle raio 19 (22,4%), glifo 70
    ldr     w0, [sp, #80]
    ldr     w1, [sp, #72]
    add     w1, w1, #12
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
    b.lt    4f
    mov     w0, w1
    bl      pia_wm_title_ptr_win
    b       5f
4:  mov     w0, w1
    bl      app_short_ptr
5:  str     x0, [sp, #56]
    mov     w1, #0
    bl      text_width_p
    lsr     w1, w0, #1
    ldr     w0, [sp, #72]
    add     w0, w0, #56
    sub     w0, w0, w1
    ldr     w1, [sp, #76]
    add     w1, w1, #92
    ldr     x2, [sp, #56]
    movz    w3, #65535
    movk    w3, #255, lsl #16
    mov     w4, #0
    bl      draw_text_p
    add     w26, w26, #1
    b       1b
9:  // ajuda centrada na faixa inferior propria
    adrp    x0, str_alttab_hint
    add     x0, x0, :lo12:str_alttab_hint
    bl      text_width
    mov     w2, w0
    lsr     w1, w23, #1
    add     w0, w19, w1
    lsr     w2, w2, #1
    sub     w0, w0, w2
    add     w1, w20, w24
    sub     w1, w1, #34
    adrp    x2, str_alttab_hint
    add     x2, x2, :lo12:str_alttab_hint
    movz    w3, #47294
    movk    w3, #159, lsl #16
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
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w22, [x0]
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w23, [x0]
    adrp    x0, alttab_n
    add     x0, x0, :lo12:alttab_n
    ldr     w24, [x0]
    mov     w0, #0                  // i (guardar em pilha)
    str     w0, [sp, #56]
1:  ldr     w0, [sp, #56]
    cmp     w0, w24
    b.ge    9f
    udiv    w1, w0, w21
    msub    w2, w1, w21, w0
    mov     w3, #120
    mul     w2, w2, w3
    add     w2, w2, w19
    add     w2, w2, #16             // tx
    cmp     w24, w21
    b.ge    3f
    sub     w3, w21, w24
    mov     w4, #60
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
    adrp    x1, alttab_sel
    add     x1, x1, :lo12:alttab_sel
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
    adrp    x1, wm_last_tick
    add     x1, x1, :lo12:wm_last_tick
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
    bl      browser_tick            // timers JS/cursor (v0.13)
    orr     w19, w19, w0
    bl      term_tick               // jobs pish/cursor (v0.13)
    orr     w19, w19, w0
    bl      pia_wm_periodic         // tick/resize/toast do .pia
    str     w0, [sp, #28]           // 0 nada 1 conteudo 2 total
    mov     w20, #1                 // janela do tick 50ms
    b       7f
8:  mov     w20, #0
    str     wzr, [sp, #28]
7:  adrp    x0, drag_active
    add     x0, x0, :lo12:drag_active
    ldr     w0, [x0]
    cbnz    w0, 9f
    ldr     w0, [sp, #28]
    cmp     w0, #2
    b.eq    6f                      // toast/fechou: redesenho total
    adrp    x0, launchpad_open
    add     x0, x0, :lo12:launchpad_open
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, alttab_active
    add     x0, x0, :lo12:alttab_active
    ldr     w0, [x0]
    cbnz    w0, 9f
    bl      app_topmost
    str     w0, [sp, #24]
    cmp     w0, #0
    b.lt    5f
    bl      pia_wm_is_pia_window
    cbz     w0, 5f
    ldr     w0, [sp, #28]
    cmp     w0, #1
    b.eq    2f                      // conteudo .pia no topo
    b       9f
5:  ldr     w0, [sp, #28]
    cmp     w0, #1
    b.eq    6f                      // .pia visivel sob outra: total
    ldr     w0, [sp, #24]
    // transicao de toggle nas Configuracoes: redesenhar
    cmp     w0, #APP_SETTINGS
    b.ne    3f
    adrp    x0, switch_anim_active
    add     x0, x0, :lo12:switch_anim_active
    ldr     w0, [x0]
    cbz     w0, 9f
    cbz     w20, 9f
    adrp    x0, switch_anim_active
    add     x0, x0, :lo12:switch_anim_active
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
    adrp    x0, gui_total_iters
    add     x0, x0, :lo12:gui_total_iters
    ldr     x19, [x0]
    adrp    x0, gui_idle_iters
    add     x0, x0, :lo12:gui_idle_iters
    ldr     x20, [x0]
    adrp    x0, mon_last_total
    add     x0, x0, :lo12:mon_last_total
    ldr     x1, [x0]
    str     x19, [x0]
    sub     x19, x19, x1            // total no segundo
    adrp    x0, mon_last_idle
    add     x0, x0, :lo12:mon_last_idle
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
2:  adrp    x0, mon_cpu_pct
    add     x0, x0, :lo12:mon_cpu_pct
    str     w1, [x0]
    // historico: deslocar e acrescentar
    adrp    x0, mon_hist
    add     x0, x0, :lo12:mon_hist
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
    adrp    x1, mon_temp_milli
    add     x1, x1, :lo12:mon_temp_milli
    str     w0, [x1]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// soc_temp_milli: -> w0=mili-C ou -1
soc_temp_milli:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mon_mbox_msg
    add     x0, x0, :lo12:mon_mbox_msg
    mov     w1, #36
    str     w1, [x0]
    str     wzr, [x0, #4]
    movz    w1, #6
    movk    w1, #3, lsl #16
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
    adrp    x0, mon_mbox_msg
    add     x0, x0, :lo12:mon_mbox_msg
    ldr     w0, [x0, #24]
    cmp     w0, #0
    b.le    1f
    movz    w1, #18928
    movk    w1, #2, lsl #16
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
    movz    w5, #56520
    movk    w5, #227, lsl #16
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
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w19, [x0]               // cx
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]               // cy
    adrp    x0, win_content_w
    add     x0, x0, :lo12:win_content_w
    ldr     w21, [x0]               // cw
    add     w22, w19, #8            // x texto
    sub     w23, w21, #16           // largura util
    // --- CPU ---
    mov     w0, w22
    mov     w1, w20
    adrp    x2, str_mon_cpu
    add     x2, x2, :lo12:str_mon_cpu
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    adrp    x0, mon_cpu_pct
    add     x0, x0, :lo12:mon_cpu_pct
    ldr     w24, [x0]
    add     w0, w22, #40
    mov     w1, w20
    mov     w2, w24
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #40
    mov     w1, w20
    mov     w2, #'%'
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_char_t
    add     w0, w22, #120
    mov     w1, w20
    adrp    x2, str_mon_cpu_note
    add     x2, x2, :lo12:str_mon_cpu_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w1, w20, #20
    mov     w0, w22
    mov     w2, w23
    mov     w3, w24
    cmp     w24, #70
    b.ge    1f
    movz    w4, #31311
    movk    w4, #30, lsl #16
    b       2f
1:  movz    w4, #20285
    movk    w4, #217, lsl #16
2:  bl      mon_draw_bar
    // --- grafico historico CPU 60s ---
    add     w24, w20, #48           // gy
    mov     w0, w22
    mov     w1, w24
    mov     w2, w23
    mov     w3, #104
    mov     w4, #10
    movz    w5, #9775
    movk    w5, #16, lsl #16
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
    movz    w4, #28810
    movk    w4, #23, lsl #16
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
    adrp    x0, mon_hist
    add     x0, x0, :lo12:mon_hist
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
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
    add     w26, w26, #1
    b       1b
2:  add     w0, w22, #8
    add     w1, w24, #86
    adrp    x2, str_mon_hist
    add     x2, x2, :lo12:str_mon_hist
    movz    w3, #58312
    movk    w3, #191, lsl #16
    bl      draw_text_t
    // --- linhas de texto ---
    add     w24, w20, #168          // y linhas
    // Memoria
    mov     w0, w22
    mov     w1, w24
    adrp    x2, str_mon_mem
    add     x2, x2, :lo12:str_mon_mem
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    adrp    x0, __bss_end
    add     x0, x0, :lo12:__bss_end
    mov     x1, #0x80000
    sub     x0, x0, x1
    lsr     x0, x0, #10             // kernel KB
    add     x0, x0, #3072           // + framebuffer 3 MB
    lsr     w25, w0, #10            // MB usados (estimativa)
    add     w0, w22, #88
    mov     w1, w24
    mov     w2, w25
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #88
    mov     w1, w24
    adrp    x2, str_mon_mem2
    add     x2, x2, :lo12:str_mon_mem2
    movz    w3, #29818
    movk    w3, #95, lsl #16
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
    movz    w4, #28810
    movk    w4, #23, lsl #16
    bl      mon_draw_bar
    add     w24, w24, #30
    // Uptime
    mov     w0, w22
    mov     w1, w24
    adrp    x2, str_mon_up
    add     x2, x2, :lo12:str_mon_up
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    bl      uptime_seconds
    mov     x25, x0
    mov     x0, #3600
    udiv    x26, x25, x0
    msub    x25, x26, x0, x25
    add     w0, w22, #88
    mov     w1, w24
    mov     x2, x26
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #88
    str     w0, [sp, #72]
    mov     w1, w24
    mov     w2, #'h'
    movz    w3, #12859
    movk    w3, #23, lsl #16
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
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    ldr     w1, [sp, #72]
    add     w0, w0, w1
    str     w0, [sp, #72]
    mov     w1, w24
    mov     w2, #'m'
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_char_t
    ldr     w0, [sp, #72]
    add     w0, w0, #16
    str     w0, [sp, #72]
    mov     w1, w24
    mov     x2, x25
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    ldr     w1, [sp, #72]
    add     w0, w0, w1
    mov     w1, w24
    mov     w2, #'s'
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_char_t
    add     w24, w24, #26
    // Temperatura
    mov     w0, w22
    mov     w1, w24
    adrp    x2, str_mon_temp
    add     x2, x2, :lo12:str_mon_temp
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    adrp    x0, mon_temp_milli
    add     x0, x0, :lo12:mon_temp_milli
    ldr     w25, [x0]
    cmp     w25, #0
    b.lt    1f
    mov     w0, #1000
    udiv    w26, w25, w0
    msub    w25, w26, w0, w25
    add     w0, w22, #88
    mov     w1, w24
    mov     w2, w26
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    add     w0, w0, w22
    add     w0, w0, #88
    str     w0, [sp, #72]
    mov     w1, w24
    mov     w2, #'.'
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_char_t
    ldr     w0, [sp, #72]
    add     w0, w0, #8
    mov     w1, #100
    udiv    w2, w25, w1
    add     w2, w2, #'0'
    mov     w1, w24
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_char_t
    ldr     w0, [sp, #72]
    add     w0, w0, #16
    mov     w1, w24
    adrp    x2, str_mon_celsius
    add     x2, x2, :lo12:str_mon_celsius
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    b       2f
1:  add     w0, w22, #88
    mov     w1, w24
    adrp    x2, str_mon_nd
    add     x2, x2, :lo12:str_mon_nd
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
2:  add     w24, w24, #26
    // SD / USB / Rede
    mov     w0, w22
    mov     w1, w24
    adrp    x2, str_mon_sd
    add     x2, x2, :lo12:str_mon_sd
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    adrp    x0, sd_ready
    add     x0, x0, :lo12:sd_ready
    ldr     w0, [x0]
    add     w1, w22, #88
    mov     w2, w24
    bl      mon_state_dot
    add     w0, w22, #200
    mov     w1, w24
    adrp    x2, str_mon_usb
    add     x2, x2, :lo12:str_mon_usb
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    adrp    x0, usb_ready
    add     x0, x0, :lo12:usb_ready
    ldr     w0, [x0]
    add     w1, w22, #248
    mov     w2, w24
    bl      mon_state_dot
    add     w24, w24, #26
    mov     w0, w22
    mov     w1, w24
    adrp    x2, str_mon_net
    add     x2, x2, :lo12:str_mon_net
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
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
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    ldrb    w2, [x0, x25]
    mov     w0, w26
    mov     w1, w24
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    add     w26, w26, w0
    cmp     w25, #3
    b.ge    2f
    mov     w0, w26
    mov     w1, w24
    mov     w2, #'.'
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_char_t
    add     w26, w26, #8
2:  add     w25, w25, #1
    b       1b
9:  mov     w0, w22
    add     w1, w24, #30
    bl      monitor_extra_draw
    ldr     x30, [sp, #64]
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
    movz    w3, #31311
    movk    w3, #30, lsl #16
    b       2f
1:  movz    w3, #45236
    movk    w3, #159, lsl #16
2:  bl      fill_circle
    add     w0, w20, #18
    mov     w1, w21
    cbz     w19, 1f
    adrp    x2, str_mon_ok
    add     x2, x2, :lo12:str_mon_ok
    movz    w3, #12859
    movk    w3, #23, lsl #16
    b       2f
1:  adrp    x2, str_mon_off
    add     x2, x2, :lo12:str_mon_off
    movz    w3, #29818
    movk    w3, #95, lsl #16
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


.section .text,"ax",@progbits
// menu_open_app: w0=x w1=y w2=id do app (dock/gaveta)
menu_open_app:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    adrp    x22, menu_dyn_items
    add     x22, x22, :lo12:menu_dyn_items
    adrp    x0, menu_str_abrir
    add     x0, x0, :lo12:menu_str_abrir
    str     x0, [x22]
    mov     w0, #1
    str     w0, [x22, #8]
    str     wzr, [x22, #12]
    mov     w0, w21
    bl      dock_is_pinned
    cbz     w0, 1f
    adrp    x0, menu_str_desafixar
    add     x0, x0, :lo12:menu_str_desafixar
    b       2f
1:  adrp    x0, menu_str_fixar
    add     x0, x0, :lo12:menu_str_fixar
2:  str     x0, [x22, #16]
    mov     w0, #2
    str     w0, [x22, #24]
    str     wzr, [x22, #28]
    adrp    x0, menu_str_desinstalar
    add     x0, x0, :lo12:menu_str_desinstalar
    str     x0, [x22, #32]
    mov     w0, #3
    str     w0, [x22, #40]
    // desativado: protegido (17/18/19) ou generico (>=20)
    mov     w0, #0
    cmp     w21, #15
    b.lt    1f
    mov     w0, #1
1:  str     w0, [x22, #44]
    mov     w0, w19
    mov     w1, w20
    mov     x2, x22
    mov     w3, #3
    mov     w4, #3
    mov     w5, w21
    bl      menu_ctx_open
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// menu_ctx_dispatch: w0=id; contexto em menu_ctx_ctx/arg
// 1=Gerenciador 2=desktop 3=app 4=.pia 5=E-mail (mail.S)
menu_ctx_dispatch:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, menu_ctx_ctx
    add     x0, x0, :lo12:menu_ctx_ctx
    ldr     w20, [x0]
    adrp    x0, menu_ctx_arg
    add     x0, x0, :lo12:menu_ctx_arg
    ldr     w21, [x0]
    cmp     w20, #1
    b.ne    1f
    mov     w0, w19
    bl      fm_menu_action
    b       9f
1:  cmp     w20, #5
    b.ne    1f
    mov     w0, w19
    bl      mail_menu_action
    b       9f
1:  cmp     w20, #4
    b.ne    1f
    mov     w0, w19
    mov     w1, w21
    bl      pia_menu_dispatch
    b       9f
1:  cmp     w20, #2
    b.ne    5f
    cmp     w19, #1
    b.ne    2f
    mov     w0, #0                  // Aparencia (plano de fundo)
    bl      settings_open_section
    b       9f
2:  cmp     w19, #2
    b.ne    3f
    mov     w0, #19
    bl      app_raise
    b       9f
3:  bl      launchpad_open_animate
    b       9f
5:  cmp     w20, #3
    b.ne    9f
    cmp     w19, #1
    b.ne    6f
    mov     w0, w21
    bl      app_raise
    b       9f
6:  cmp     w19, #2
    b.ne    7f
    mov     w0, w21
    bl      dock_toggle_pin
    b       9f
7:  cmp     w19, #3
    b.ne    9f
    cmp     w21, #18
    b.ge    9f
    // desinstalar de fabrica pelo nome do catalogo
    mov     w0, w21
    mov     w1, #1
    bl      pia_wm_close_window
    adrp    x0, app_titles
    add     x0, x0, :lo12:app_titles
    ldr     x0, [x0, x21, lsl #3]
    bl      pia_uninstall
    bl      pia_wm_refresh
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
menu_str_abrir: .asciz "Abrir"
menu_str_fixar: .asciz "Fixar no dock"
menu_str_desafixar: .asciz "Desafixar do dock"
menu_str_desinstalar: .asciz "Desinstalar"
menu_str_fundo: .asciz "Plano de fundo..."
menu_str_config: .asciz "Configura\303\247\303\265es"
menu_str_gaveta: .asciz "Todos os aplicativos"
.align 3
menu_desktop_items:
    .quad menu_str_fundo
    .word 1, 0
    .quad menu_str_config
    .word 2, 0
    .quad menu_str_gaveta
    .word 3, 0
.section .bss,"aw",@nobits
.align 3
menu_dyn_items: .space 4*16
.section .text,"ax",@progbits

// editor_load/ed_filename: gancho do E-mail (anexo de texto)
// para o Editor .pia via pedido em /Sistema/Dados.
editor_load:
    stp     x19, x30, [sp, #-16]!
    adrp    x19, ed_filename
    add     x19, x19, :lo12:ed_filename
    mov     x0, x19
    bl      fm_strlen
    mov     w2, w0
    adrp    x0, str_editor_pedido_apps
    add     x0, x0, :lo12:str_editor_pedido_apps
    mov     x1, x19
    bl      fs_write_path
    ldp     x19, x30, [sp], #16
    ret
.section .rodata,"a",@progbits
str_editor_pedido_apps: .asciz "/Sistema/Dados/editor-abrir.txt"
.section .bss,"aw",@nobits
ed_filename: .space 128
.section .text,"ax",@progbits

// ---------- Relogio v0.8: abas/alarme/crono/timer ----------
// Abas no topo do conteudo; servico em apps_tick dispara
// alarme/timer mesmo com o app fechado/minimizado.
// Persistencia: /Sistema/Dados/relogio.cfg (texto simples).
// Som: MP3 padrao /Sistema/Sons/alarme.mp3 via md_load_name
// + gancho fraco md_play_loaded; sem motor, beep do sistema.
.weak md_play_loaded, ntp_start_query

clock_tabs_draw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      clock_load_once
    // faixa das abas (conteudo comeca ~x128 y126 abs? usa
    // coordenadas do desenho do relogio: CLK_X/CLK_Y)
    mov     w19, #0
1:  cmp     w19, #4
    b.ge    2f
    mov     w0, #116
    mul     w0, w19, w0
    add     w0, w0, #CLK_X
    mov     w1, #CLK_Y
    sub     w1, w1, #20
    mov     w2, #108
    mov     w3, #34
    adrp    x4, clock_tab_names
    add     x4, x4, :lo12:clock_tab_names
    ldr     x4, [x4, w19, uxtw #3]
    adrp    x0, clock_tab
    add     x0, x0, :lo12:clock_tab
    ldr     w0, [x0]
    cmp     w0, w19
    mov     w5, #BTN_SECONDARY
    b.ne    3f
    mov     w5, #BTN_PRIMARY
3:  mov     w0, #116
    mul     w0, w19, w0
    add     w0, w0, #CLK_X
    mov     w1, #CLK_Y
    sub     w1, w1, #20
    mov     w2, #108
    mov     w3, #34
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: texto centrado
    bl      draw_button2
    add     w19, w19, #1
    b       1b
2:  adrp    x0, clock_tab
    add     x0, x0, :lo12:clock_tab
    ldr     w0, [x0]
    cbz     w0, clock_tab_relogio
    cmp     w0, #1
    b.eq    clock_tab_alarme
    cmp     w0, #2
    b.eq    clock_tab_crono
    b       clock_tab_timer

clock_tab_relogio:
    // estilo: Ambos/Analogico/Digital + NTP + seletor hora
    mov     w0, #CLK_X
    add     w1, w0, #0
    mov     w0, #(CLK_X)
    mov     w1, #(CLK_Y+452)
    adrp    x2, str_clk_estilo
    add     x2, x2, :lo12:str_clk_estilo
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    mov     w19, #0
1:  cmp     w19, #3
    b.ge    2f
    mov     w0, #116
    mul     w0, w19, w0
    add     w0, w0, #(CLK_X+116)
    mov     w1, #(CLK_Y+446)
    mov     w2, #108
    mov     w3, #32
    adrp    x4, clock_style_names
    add     x4, x4, :lo12:clock_style_names
    ldr     x4, [x4, w19, uxtw #3]
    adrp    x0, clock_style
    add     x0, x0, :lo12:clock_style
    ldr     w0, [x0]
    cmp     w0, w19
    mov     w5, #BTN_SECONDARY
    b.ne    3f
    mov     w5, #BTN_PRIMARY
3:  mov     w0, #116
    mul     w0, w19, w0
    add     w0, w0, #(CLK_X+116)
    mov     w1, #(CLK_Y+446)
    mov     w2, #108
    mov     w3, #32
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: texto centrado
    bl      draw_button2
    add     w19, w19, #1
    b       1b
2:  // digital grande se estilo digital (cobre analogico)
    adrp    x0, clock_style
    add     x0, x0, :lo12:clock_style
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    3f
    mov     w0, #(CLK_CX-170)
    mov     w1, #(CLK_Y+120)
    mov     w2, #340
    mov     w3, #180
    mov     w4, #24
    movz    w5, #9775
    movk    w5, #16, lsl #16
    bl      fill_rounded_rect
    bl      clock_now
    sub     sp, sp, #32
    mov     x22, sp
    bl      fmt_hora_buf            // w0 h w1 m w2 s x22 buf
    mov     x0, x22
    mov     w1, #2
    bl      text_width_p
    lsr     w0, w0, #1
    mov     w1, #CLK_CX
    sub     w0, w1, w0
    mov     w1, #(CLK_Y+185)
    mov     x2, x22
    movz    w3, #65535
    movk    w3, #255, lsl #16
    mov     w4, #2
    bl      draw_text_s
    add     sp, sp, #32
3:  // NTP: toggle + atualizar agora + estado
    mov     w0, #CLK_X
    mov     w1, #(CLK_Y+488)
    adrp    x2, str_clk_ntp
    add     x2, x2, :lo12:str_clk_ntp
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    mov     w0, #CLK_X
    mov     w1, #(CLK_Y+514)
    mov     w2, #108
    mov     w3, #32
    adrp    x0, clock_ntp_on
    add     x0, x0, :lo12:clock_ntp_on
    ldr     w0, [x0]
    adrp    x4, str_off
    add     x4, x4, :lo12:str_off
    cbz     w0, 4f
    adrp    x4, str_on
    add     x4, x4, :lo12:str_on
4:  mov     w0, #CLK_X
    mov     w1, #(CLK_Y+514)
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: texto centrado
    bl      draw_button2
    mov     w0, #(CLK_X+116)
    mov     w1, #(CLK_Y+514)
    mov     w2, #224
    mov     w3, #32
    adrp    x4, str_clk_ntp_now
    add     x4, x4, :lo12:str_clk_ntp_now
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: texto centrado
    bl      draw_button2
    mov     w0, #CLK_X
    mov     w1, #(CLK_Y+558)
    adrp    x2, clock_ntp_status
    add     x2, x2, :lo12:clock_ntp_status
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       clock_tabs_done

clock_tab_alarme:
    // cobre o mostrador com painel da lista
    mov     w0, #(CLK_X-10)
    mov     w1, #(CLK_Y+24)
    mov     w2, #440
    mov     w3, #532
    mov     w4, #18
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_rounded_rect
    mov     w19, #0
1:  cmp     w19, #3
    b.ge    clock_tabs_done
    mov     w0, #64
    mul     w20, w19, w0            // offset alarme
    mov     w0, #150
    mul     w21, w19, w0
    add     w21, w21, #(CLK_Y+44)   // y linha
    mov     w0, #(CLK_X+8)
    mov     w1, w21
    adrp    x2, str_clk_alarme
    add     x2, x2, :lo12:str_clk_alarme
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // hora:minuto grandes + botoes -/+
    sub     sp, sp, #32
    adrp    x0, clock_alarms
    add     x0, x0, :lo12:clock_alarms
    add     x0, x0, w20, uxtw
    ldr     w0, [x0]                // hora
    mov     x1, sp
    bl      fmt_2digit
    mov     w0, #':'
    strb    w0, [sp, #2]
    adrp    x0, clock_alarms
    add     x0, x0, :lo12:clock_alarms
    add     x0, x0, w20, uxtw
    ldr     w0, [x0, #4]
    add     x1, sp, #3
    bl      fmt_2digit
    strb    wzr, [sp, #5]
    mov     w0, #(CLK_X+110)
    mov     w1, w21
    mov     x2, sp
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #2
    bl      draw_text_s
    add     sp, sp, #32
    // - hora + / - min +
    mov     w22, #0
2:  cmp     w22, #4
    b.ge    3f
    mov     w0, #52
    mul     w0, w22, w0
    add     w0, w0, #(CLK_X+210)
    mov     w1, w21
    mov     w2, #44
    mov     w3, #32
    adrp    x4, clock_pm_names
    add     x4, x4, :lo12:clock_pm_names
    ldr     x4, [x4, w22, uxtw #3]
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: rotulo
    mov     w0, #52
    mul     w0, w22, w0
    add     w0, w0, #(CLK_X+210)
    bl      draw_button2
    add     w22, w22, #1
    b       2b
3:  // dias D S T Q Q S S + ligado + soneca
    mov     w22, #0
2:  cmp     w22, #7
    b.ge    3f
    mov     w0, #44
    mul     w0, w22, w0
    add     w0, w0, #(CLK_X+8)
    add     w1, w21, #48
    mov     w2, #36
    mov     w3, #30
    adrp    x4, clock_day_names
    add     x4, x4, :lo12:clock_day_names
    ldr     x4, [x4, w22, uxtw #3]
    adrp    x0, clock_alarms
    add     x0, x0, :lo12:clock_alarms
    add     x0, x0, w20, uxtw
    ldr     w0, [x0, #8]            // mascara dias
    mov     w5, #1
    lsl     w5, w5, w22
    tst     w0, w5
    mov     w5, #BTN_SECONDARY
    b.eq    4f
    mov     w5, #BTN_PRIMARY
4:  mov     w0, #44
    mul     w0, w22, w0
    add     w0, w0, #(CLK_X+8)
    add     w1, w21, #48
    mov     w2, #36
    mov     w3, #30
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: rotulo
    bl      draw_button2
    add     w22, w22, #1
    b       2b
3:  mov     w0, #(CLK_X+8)
    add     w1, w21, #92
    mov     w2, #130
    mov     w3, #32
    adrp    x0, clock_alarms
    add     x0, x0, :lo12:clock_alarms
    add     x0, x0, w20, uxtw
    ldr     w0, [x0, #12]
    adrp    x4, str_off
    add     x4, x4, :lo12:str_off
    cbz     w0, 4f
    adrp    x4, str_on
    add     x4, x4, :lo12:str_on
4:  mov     w0, #(CLK_X+8)
    add     w1, w21, #92
    mov     w5, #BTN_ACCENT
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: rotulo
    bl      draw_button2
    mov     w0, #(CLK_X+150)
    add     w1, w21, #92
    adrp    x2, str_clk_som
    add     x2, x2, :lo12:str_clk_som
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w19, w19, #1
    b       1b

clock_tab_crono:
    mov     w0, #(CLK_X-10)
    mov     w1, #(CLK_Y+24)
    mov     w2, #440
    mov     w3, #532
    mov     w4, #18
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_rounded_rect
    bl      clock_crono_ms
    sub     sp, sp, #48
    mov     x1, sp
    bl      fmt_ms_buf
    mov     w0, #(CLK_X+70)
    mov     w1, #(CLK_Y+108)
    mov     x2, sp
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #2
    bl      draw_text_s
    add     sp, sp, #48
    mov     w19, #0
1:  cmp     w19, #3
    b.ge    2f
    mov     w0, #140
    mul     w0, w19, w0
    add     w0, w0, #(CLK_X+8)
    mov     w1, #(CLK_Y+178)
    mov     w2, #128
    mov     w3, #36
    adrp    x4, clock_crono_names
    add     x4, x4, :lo12:clock_crono_names
    ldr     x4, [x4, w19, uxtw #3]
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: rotulo
    mov     w0, #140
    mul     w0, w19, w0
    add     w0, w0, #(CLK_X+8)
    bl      draw_button2
    add     w19, w19, #1
    b       1b
2:  mov     w0, #CLK_X
    mov     w1, #(CLK_Y+238)
    adrp    x2, str_clk_voltas
    add     x2, x2, :lo12:str_clk_voltas
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    mov     w19, #0
1:  adrp    x0, clock_laps_n
    add     x0, x0, :lo12:clock_laps_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    clock_tabs_done
    cmp     w19, #8
    b.ge    clock_tabs_done
    adrp    x0, clock_laps
    add     x0, x0, :lo12:clock_laps
    ldr     w0, [x0, w19, uxtw #2]
    sub     sp, sp, #48
    mov     x1, sp
    bl      fmt_ms_buf
    mov     w0, #CLK_X
    mov     w1, #30
    mul     w1, w19, w1
    add     w1, w1, #(CLK_Y+272)
    mov     x2, sp
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     sp, sp, #48
    add     w19, w19, #1
    b       1b

clock_tab_timer:
    mov     w0, #(CLK_X-10)
    mov     w1, #(CLK_Y+24)
    mov     w2, #440
    mov     w3, #532
    mov     w4, #18
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_rounded_rect
    adrp    x0, clock_timer_left
    add     x0, x0, :lo12:clock_timer_left
    ldr     w0, [x0]
    sub     sp, sp, #48
    mov     x1, sp
    bl      fmt_ms_buf
    mov     w0, #(CLK_X+70)
    mov     w1, #(CLK_Y+108)
    mov     x2, sp
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #2
    bl      draw_text_s
    add     sp, sp, #48
    mov     w19, #0
1:  cmp     w19, #4
    b.ge    2f
    mov     w0, #116
    mul     w0, w19, w0
    add     w0, w0, #CLK_X
    mov     w1, #(CLK_Y+178)
    mov     w2, #108
    mov     w3, #36
    adrp    x4, clock_timer_names
    add     x4, x4, :lo12:clock_timer_names
    ldr     x4, [x4, w19, uxtw #3]
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1               // sem icone: rotulo
    mov     w0, #116
    mul     w0, w19, w0
    add     w0, w0, #CLK_X
    bl      draw_button2
    add     w19, w19, #1
    b       1b
2:  mov     w0, #CLK_X
    mov     w1, #(CLK_Y+248)
    adrp    x2, str_clk_timer_nota
    add     x2, x2, :lo12:str_clk_timer_nota
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    b       clock_tabs_done

clock_tabs_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fmt_hora_buf: w0 h w1 m w2 s x22 buf; respeita 12/24h
fmt_hora_buf:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    str     w2, [sp, #24]
    adrp    x0, cfg_hora12
    add     x0, x0, :lo12:cfg_hora12
    ldr     w0, [x0]
    cbz     w0, 1f
    cmp     w19, #12
    b.lt    2f
    sub     w19, w19, #12
2:  cbnz    w19, 1f
    mov     w19, #12
1:  mov     w0, w19
    mov     x1, x22
    bl      fmt_2digit
    mov     w0, #':'
    strb    w0, [x22, #2]
    mov     w0, w20
    add     x1, x22, #3
    bl      fmt_2digit
    mov     w0, #':'
    strb    w0, [x22, #5]
    ldr     w0, [sp, #24]
    add     x1, x22, #6
    bl      fmt_2digit
    strb    wzr, [x22, #8]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fmt_ms_buf: w0=ms x1=buf -> "MM:SS.d"
fmt_ms_buf:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    mov     w1, #60000
    udiv    w0, w19, w1
    cmp     w0, #99
    b.le    1f
    mov     w0, #99
1:  mov     x1, x20
    bl      fmt_2digit
    mov     w0, #':'
    strb    w0, [x20, #2]
    mov     w1, #60000
    udiv    w0, w19, w1
    msub    w0, w0, w1, w19
    mov     w1, #1000
    udiv    w0, w0, w1
    add     x1, x20, #3
    bl      fmt_2digit
    mov     w0, #'.'
    strb    w0, [x20, #5]
    mov     w1, #1000
    udiv    w0, w19, w1
    msub    w0, w0, w1, w19
    mov     w1, #100
    udiv    w0, w0, w1
    add     w0, w0, #'0'
    strb    w0, [x20, #6]
    strb    wzr, [x20, #7]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

clock_crono_ms:
    adrp    x0, clock_crono_acc
    add     x0, x0, :lo12:clock_crono_acc
    ldr     w0, [x0]
    adrp    x1, clock_crono_run
    add     x1, x1, :lo12:clock_crono_run
    ldr     w1, [x1]
    cbz     w1, 9f
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      uptime_ms
    adrp    x1, clock_crono_start
    add     x1, x1, :lo12:clock_crono_start
    ldr     w1, [x1]
    sub     w0, w0, w1
    add     w0, w0, w19
    ldp     x19, x30, [sp], #16
9:  ret

// clock_service_tick: 1x/s de apps_tick (app fechado tambem)
clock_service_tick:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      clock_load_once
    // timer
    adrp    x0, clock_timer_run
    add     x0, x0, :lo12:clock_timer_run
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, clock_timer_left
    add     x0, x0, :lo12:clock_timer_left
    ldr     w0, [x0]
    sub     w0, w0, #1000
    cmp     w0, #0
    b.gt    2f
    mov     w0, #0
    adrp    x1, clock_timer_left
    add     x1, x1, :lo12:clock_timer_left
    str     w0, [x1]
    adrp    x1, clock_timer_run
    add     x1, x1, :lo12:clock_timer_run
    str     wzr, [x1]
    bl      clock_alarm_fire
    b       1f
2:  adrp    x1, clock_timer_left
    add     x1, x1, :lo12:clock_timer_left
    str     w0, [x1]
1:  // alarmes: hora:minuto atuais, dias, 1x por minuto
    bl      clock_now
    mov     w19, w0
    mov     w20, w1
    cmp     w2, #5
    b.gt    9f
    bl      cal_today
    mov     w21, w0
    mov     w22, w1
    mov     w0, w21
    mov     w1, w22
    bl      weekday_first
    // dia da semana = (primeiro + dia-1) % 7; dia em stack?
    mov     w21, w0
    bl      cal_today
    sub     w2, w2, #1
    add     w21, w21, w2
    mov     w0, #7
    udiv    w1, w21, w0
    msub    w21, w1, w0, w21        // 0=domingo
    mov     w22, #0
1:  cmp     w22, #3
    b.ge    9f
    mov     w0, #64
    mul     w0, w22, w0
    adrp    x1, clock_alarms
    add     x1, x1, :lo12:clock_alarms
    add     x1, x1, w0, uxtw
    ldr     w0, [x1, #12]
    cbz     w0, 8f
    ldr     w0, [x1]
    cmp     w0, w19
    b.ne    8f
    ldr     w0, [x1, #4]
    cmp     w0, w20
    b.ne    8f
    ldr     w0, [x1, #8]
    mov     w2, #1
    lsl     w2, w2, w21
    tst     w0, w2
    b.eq    8f
    // nao repetir no mesmo minuto
    adrp    x0, clock_alarm_last
    add     x0, x0, :lo12:clock_alarm_last
    ldr     w0, [x0, w22, uxtw #2]
    mov     w2, #60
    mul     w2, w19, w2
    add     w2, w2, w20
    cmp     w0, w2
    b.eq    8f
    adrp    x0, clock_alarm_last
    add     x0, x0, :lo12:clock_alarm_last
    str     w2, [x0, w22, uxtw #2]
    bl      clock_alarm_fire
8:  add     w22, w22, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

clock_alarm_fire:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, clock_alarm_ringing
    add     x0, x0, :lo12:clock_alarm_ringing
    mov     w1, #1
    str     w1, [x0]
    ldr     x0, =md_play_loaded  // fraco: 0 se ausente
    cbz     x0, 1f
    adrp    x0, str_alarme_som
    add     x0, x0, :lo12:str_alarme_som
    bl      md_load_name
    cbnz    w0, 1f
    bl      md_play_loaded
    b       9f
1:  adrp    x0, snd_ready
    add     x0, x0, :lo12:snd_ready
    ldr     w0, [x0]
    cbz     w0, 9f
    mov     w0, #880
    mov     w1, #600
    bl      sound_beep
9:  ldp     x19, x30, [sp], #16
    ret
    .ltorg

clock_load_once:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, clock_loaded
    add     x0, x0, :lo12:clock_loaded
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     w0, #1
    adrp    x1, clock_loaded
    add     x1, x1, :lo12:clock_loaded
    str     w0, [x1]
    adrp    x1, clock_timer_left
    add     x1, x1, :lo12:clock_timer_left
    ldr     w0, [x1]
    cbnz    w0, 1f
    movz    w0, #37856
    movk    w0, #4, lsl #16
    str     w0, [x1]
1:
    adrp    x0, str_relogio_cfg
    add     x0, x0, :lo12:str_relogio_cfg
    adrp    x1, clock_cfg_buf
    add     x1, x1, :lo12:clock_cfg_buf
    mov     w2, #500
    bl      fs_read_path
    cmp     w0, #0
    b.le    9f
    adrp    x19, clock_cfg_buf
    add     x19, x19, :lo12:clock_cfg_buf
    strb    wzr, [x19, w0, uxtw]
    // formato: estilo ntp a1h a1m dias on a2... (numeros)
    mov     x0, x19
    adrp    x1, clock_cfg_vals
    add     x1, x1, :lo12:clock_cfg_vals
    mov     w2, #0
1:  cmp     w2, #14
    b.ge    2f
    bl      clock_parse_num
    str     w0, [x1, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  adrp    x1, clock_cfg_vals
    add     x1, x1, :lo12:clock_cfg_vals
    ldr     w0, [x1]
    adrp    x2, clock_style
    add     x2, x2, :lo12:clock_style
    str     w0, [x2]
    ldr     w0, [x1, #4]
    adrp    x2, clock_ntp_on
    add     x2, x2, :lo12:clock_ntp_on
    str     w0, [x2]
    mov     w2, #0
3:  cmp     w2, #3
    b.ge    9f
    mov     w0, #16
    mul     w0, w2, w0
    add     x0, x1, w0, uxtw
    add     x0, x0, #8
    mov     w3, #64
    mul     w3, w2, w3
    adrp    x4, clock_alarms
    add     x4, x4, :lo12:clock_alarms
    add     x4, x4, w3, uxtw
    ldp     w5, w6, [x0]
    stp     w5, w6, [x4]
    ldp     w5, w6, [x0, #8]
    stp     w5, w6, [x4, #8]
    add     w2, w2, #1
    b       3b
9:  ldp     x19, x30, [sp], #16
    ret

// clock_parse_num: x0=ptr (avanca global) -> w0 valor
clock_parse_num:
    adrp    x1, clock_parse_ptr
    add     x1, x1, :lo12:clock_parse_ptr
    ldr     x2, [x1]
    cbnz    x2, 1f
    mov     x2, x0
1:  ldrb    w3, [x2]
    cbz     w3, 9f
    cmp     w3, #'0'
    b.lt    2f
    cmp     w3, #'9'
    b.le    3f
2:  add     x2, x2, #1
    b       1b
3:  mov     w0, #0
4:  ldrb    w3, [x2]
    cmp     w3, #'0'
    b.lt    5f
    cmp     w3, #'9'
    b.gt    5f
    sub     w3, w3, #'0'
    mov     w4, #10
    mul     w0, w0, w4
    add     w0, w0, w3
    add     x2, x2, #1
    b       4b
5:  adrp    x1, clock_parse_ptr
    add     x1, x1, :lo12:clock_parse_ptr
    str     x2, [x1]
    ret
9:  mov     w0, #0
    ret

clock_save:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    adrp    x19, clock_cfg_buf
    add     x19, x19, :lo12:clock_cfg_buf
    mov     x20, x19
    adrp    x0, clock_style
    add     x0, x0, :lo12:clock_style
    ldr     w0, [x0]
    bl      clock_cat_num
    adrp    x0, clock_ntp_on
    add     x0, x0, :lo12:clock_ntp_on
    ldr     w0, [x0]
    bl      clock_cat_num
    mov     w19, #0
1:  cmp     w19, #3
    b.ge    2f
    mov     w0, #64
    mul     w0, w19, w0
    adrp    x1, clock_alarms
    add     x1, x1, :lo12:clock_alarms
    add     x1, x1, w0, uxtw
    str     x1, [sp, #24]
    mov     w20, #0
3:  cmp     w20, #4
    b.ge    4f
    ldr     x1, [sp, #24]
    ldr     w0, [x1, w20, uxtw #2]
    str     w20, [sp, #32]
    bl      clock_cat_num
    ldr     w20, [sp, #32]
    add     w20, w20, #1
    b       3b
4:  add     w19, w19, #1
    b       1b
2:  adrp    x0, str_relogio_cfg
    add     x0, x0, :lo12:str_relogio_cfg
    adrp    x1, clock_cfg_buf
    add     x1, x1, :lo12:clock_cfg_buf
    sub     x2, x20, x1
    bl      fs_write_path
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// clock_cat_num: w0=num; anexa "num " em x20 (preserva x19)
clock_cat_num:
    stp     x21, x30, [sp, #-32]!
    sub     sp, sp, #16
    mov     x21, sp
    mov     w1, #0
    cbnz    w0, 1f
    mov     w2, #'0'
    strb    w2, [x20], #1
    b       3f
1:  cbz     w0, 2f
    mov     w2, #10
    udiv    w3, w0, w2
    msub    w4, w3, w2, w0
    add     w4, w4, #'0'
    strb    w4, [x21, x1]
    add     w1, w1, #1
    mov     w0, w3
    b       1b
2:  cbz     w1, 3f
    sub     w1, w1, #1
    ldrb    w2, [x21, x1]
    strb    w2, [x20], #1
    b       2b
3:  mov     w2, #' '
    strb    w2, [x20], #1
    add     sp, sp, #16
    ldp     x21, x30, [sp], #32
    ret

.section .rodata,"a",@progbits
str_clk_estilo: .asciz "Estilo:"
str_clk_ntp: .asciz "Atualizar pela rede (NTP):"
str_clk_ntp_now: .asciz "Atualizar agora"
str_clk_alarme: .asciz "Alarme"
str_clk_som: .asciz "Som: alarme.mp3 (Sistema/Sons)"
str_clk_voltas: .asciz "Voltas:"
str_clk_timer_nota: .asciz "Aviso sonoro e visual ao terminar."
str_alarme_som: .asciz "/Sistema/Sons/alarme.mp3"
str_relogio_cfg: .asciz "/Sistema/Dados/relogio.cfg"
str_on: .asciz "Ligado"
str_off: .asciz "Desligado"
clock_ntp_status: .asciz "Ultima sincronizacao: ainda nao nesta sessao."
.align 3
clock_tab_names:
    .quad str_tab_relogio, str_tab_alarme, str_tab_crono, str_tab_timer
str_tab_relogio: .asciz "Relogio"
str_tab_alarme: .asciz "Alarme"
str_tab_crono: .asciz "Cronometro"
str_tab_timer: .asciz "Timer"
clock_style_names:
    .quad str_est_ambos, str_est_analog, str_est_digital
str_est_ambos: .asciz "Ambos"
str_est_analog: .asciz "Analogico"
str_est_digital: .asciz "Digital"
clock_pm_names:
    .quad str_pm_hm, str_pm_hp, str_pm_mm, str_pm_mp
str_pm_hm: .asciz "- h"
str_pm_hp: .asciz "+ h"
str_pm_mm: .asciz "- m"
str_pm_mp: .asciz "+ m"
clock_day_names:
    .quad str_d0, str_d1, str_d2, str_d3, str_d4, str_d5, str_d6
str_d0: .asciz "D"
str_d1: .asciz "S"
str_d2: .asciz "T"
str_d3: .asciz "Q"
str_d4: .asciz "Q"
str_d5: .asciz "S"
str_d6: .asciz "S"
clock_crono_names:
    .quad str_crono_start, str_crono_lap, str_crono_reset
str_crono_start: .asciz "Iniciar/Pausar"
str_crono_lap: .asciz "Volta"
str_crono_reset: .asciz "Zerar"
clock_timer_names:
    .quad str_timer_m5, str_timer_p5, str_timer_start, str_timer_reset
str_timer_m5: .asciz "-5 min"
str_timer_p5: .asciz "+5 min"
str_timer_start: .asciz "Iniciar/Pausar"
str_timer_reset: .asciz "Zerar"
.section .bss,"aw",@nobits
.align 3
clock_tab: .word 0
clock_style: .word 0
clock_ntp_on: .word 0
clock_loaded: .word 0
clock_alarm_ringing: .word 0
clock_crono_run: .word 0
clock_crono_acc: .word 0
clock_crono_start: .word 0
clock_laps_n: .word 0
clock_laps: .space 8*4
clock_timer_run: .word 0
clock_timer_left: .word 0
clock_alarm_last: .space 3*4
clock_alarms: .space 3*64
clock_cfg_vals: .space 14*4
clock_cfg_buf: .space 512
clock_parse_ptr: .quad 0
cfg_hora12: .word 0
.section .text,"ax",@progbits
uptime_ms:
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    udiv    x1, x1, x2
    udiv    x0, x0, x1
    ret

// clock_click_new: w0=lx w1=ly (coords conteudo) -> w0=1
// Conteudo relogio: CLK_X/Y sao coords de desenho; clique
// chega relativo ao conteudo (desconto centragem feito).
clock_click_new:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    // abas: desenho x142/258/374/490 y70..104; rel. janela
    // x52 passo116, y40..74 (grade unica do relogio)
    cmp     w20, #40
    b.lt    9f
    cmp     w20, #74
    b.ge    1f
    cmp     w19, #52
    b.lt    9f
    sub     w0, w19, #52
    mov     w1, #116
    udiv    w0, w0, w1
    cmp     w0, #4
    b.ge    9f
    adrp    x1, clock_tab
    add     x1, x1, :lo12:clock_tab
    str     w0, [x1]
    b       8f
1:  adrp    x0, clock_tab
    add     x0, x0, :lo12:clock_tab
    ldr     w21, [x0]
    cbz     w21, clock_click_relogio
    cmp     w21, #1
    b.eq    clock_click_alarme
    cmp     w21, #2
    b.eq    clock_click_crono
    // timer botoes (relativo a janela)
    cmp     w20, #210
    b.lt    9f
    cmp     w20, #250
    b.ge    9f
    sub     w0, w19, #52
    cmp     w0, #0
    b.lt    9f
    mov     w1, #116
    udiv    w0, w0, w1
    cmp     w0, #0
    b.eq    2f
    cmp     w0, #1
    b.eq    3f
    cmp     w0, #2
    b.eq    4f
    cmp     w0, #3
    b.ne    9f
    adrp    x0, clock_timer_run
    add     x0, x0, :lo12:clock_timer_run
    str     wzr, [x0]
    adrp    x0, clock_timer_left
    add     x0, x0, :lo12:clock_timer_left
    movz    w1, #37856
    movk    w1, #4, lsl #16
    str     w1, [x0]
    b       8f
2:  adrp    x0, clock_timer_left
    add     x0, x0, :lo12:clock_timer_left
    ldr     w1, [x0]
    movz    w2, #37856
    movk    w2, #4, lsl #16
    sub     w1, w1, w2
    cmp     w1, #0
    b.ge    5f
    mov     w1, #0
5:  str     w1, [x0]
    b       8f
3:  adrp    x0, clock_timer_left
    add     x0, x0, :lo12:clock_timer_left
    ldr     w1, [x0]
    movz    w2, #37856
    movk    w2, #4, lsl #16
    add     w1, w1, w2
    str     w1, [x0]
    b       8f
4:  adrp    x0, clock_timer_run
    add     x0, x0, :lo12:clock_timer_run
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    b       8f
clock_click_crono:
    cmp     w20, #210
    b.lt    9f
    cmp     w20, #250
    b.ge    9f
    sub     w0, w19, #60
    cmp     w0, #0
    b.lt    9f
    mov     w1, #140
    udiv    w0, w0, w1
    cmp     w0, #0
    b.eq    2f
    cmp     w0, #1
    b.eq    3f
    cmp     w0, #2
    b.ne    9f
    adrp    x0, clock_crono_run
    add     x0, x0, :lo12:clock_crono_run
    str     wzr, [x0]
    adrp    x0, clock_crono_acc
    add     x0, x0, :lo12:clock_crono_acc
    str     wzr, [x0]
    adrp    x0, clock_laps_n
    add     x0, x0, :lo12:clock_laps_n
    str     wzr, [x0]
    b       8f
2:  adrp    x0, clock_crono_run
    add     x0, x0, :lo12:clock_crono_run
    ldr     w1, [x0]
    cbz     w1, 4f
    bl      clock_crono_ms
    adrp    x1, clock_crono_acc
    add     x1, x1, :lo12:clock_crono_acc
    str     w0, [x1]
    adrp    x0, clock_crono_run
    add     x0, x0, :lo12:clock_crono_run
    str     wzr, [x0]
    b       8f
4:  bl      uptime_ms
    adrp    x1, clock_crono_start
    add     x1, x1, :lo12:clock_crono_start
    str     w0, [x1]
    adrp    x0, clock_crono_run
    add     x0, x0, :lo12:clock_crono_run
    mov     w1, #1
    str     w1, [x0]
    b       8f
3:  bl      clock_crono_ms
    adrp    x1, clock_laps_n
    add     x1, x1, :lo12:clock_laps_n
    ldr     w2, [x1]
    cmp     w2, #8
    b.ge    8f
    adrp    x1, clock_laps
    add     x1, x1, :lo12:clock_laps
    str     w0, [x1, w2, uxtw #2]
    add     w2, w2, #1
    adrp    x1, clock_laps_n
    add     x1, x1, :lo12:clock_laps_n
    str     w2, [x1]
    b       8f
clock_click_relogio:
    // estilo y~536, NTP y~578 (desenho CLK_Y+446/488)
    cmp     w20, #506
    b.lt    9f
    cmp     w20, #542
    b.ge    1f
    sub     w0, w19, #168
    cmp     w0, #0
    b.lt    9f
    mov     w1, #116
    udiv    w0, w0, w1
    cmp     w0, #3
    b.ge    9f
    adrp    x1, clock_style
    add     x1, x1, :lo12:clock_style
    str     w0, [x1]
    bl      clock_save
    b       8f
1:  cmp     w20, #570
    b.lt    9f
    cmp     w20, #612
    b.ge    9f
    cmp     w19, #52
    b.lt    9f
    cmp     w19, #392
    b.ge    9f
    cmp     w19, #168
    b.ge    2f
    adrp    x0, clock_ntp_on
    add     x0, x0, :lo12:clock_ntp_on
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    bl      clock_save
    b       8f
2:  ldr     x0, =ntp_start_query  // fraco: 0 se ausente
    cbz     x0, 8f
    bl      ntp_start_query
    b       8f
    .ltorg
clock_click_alarme:
    // linhas y 106.. cada 150; botoes hora/min, dias, on
    sub     w0, w20, #76
    cmp     w0, #0
    b.lt    9f
    mov     w1, #150
    udiv    w21, w0, w1             // alarme
    cmp     w21, #3
    b.ge    9f
    msub    w22, w21, w1, w0        // dy na linha
    mov     w0, #64
    mul     w0, w21, w0
    adrp    x1, clock_alarms
    add     x1, x1, :lo12:clock_alarms
    add     x1, x1, w0, uxtw
    str     x1, [sp, #40]
    cmp     w22, #44
    b.ge    1f
    sub     w0, w19, #262
    cmp     w0, #0
    b.lt    9f
    mov     w1, #52
    udiv    w0, w0, w1
    cmp     w0, #4
    b.ge    9f
    ldr     x1, [sp, #40]
    cmp     w0, #0
    b.eq    2f
    cmp     w0, #1
    b.eq    3f
    cmp     w0, #2
    b.eq    4f
    ldr     w2, [x1, #4]
    add     w2, w2, #1
    cmp     w2, #60
    b.lt    5f
    mov     w2, #0
5:  str     w2, [x1, #4]
    b       7f
4:  ldr     w2, [x1, #4]
    sub     w2, w2, #1
    cmp     w2, #0
    b.ge    5b
    mov     w2, #59
    b       5b
3:  ldr     w2, [x1]
    add     w2, w2, #1
    cmp     w2, #24
    b.lt    5f
    mov     w2, #0
5:  str     w2, [x1]
    b       7f
2:  ldr     w2, [x1]
    sub     w2, w2, #1
    cmp     w2, #0
    b.ge    5b
    mov     w2, #23
    b       5b
1:  cmp     w22, #88
    b.ge    1f
    sub     w0, w19, #60
    cmp     w0, #0
    b.lt    9f
    mov     w1, #44
    udiv    w0, w0, w1
    cmp     w0, #7
    b.ge    9f
    mov     w2, #1
    lsl     w2, w2, w0
    ldr     x1, [sp, #40]
    ldr     w3, [x1, #8]
    eor     w3, w3, w2
    str     w3, [x1, #8]
    b       7f
1:  cmp     w22, #132
    b.ge    9f
    ldr     x1, [sp, #40]
    ldr     w2, [x1, #12]
    eor     w2, w2, #1
    str     w2, [x1, #12]
7:  bl      clock_save
8:  mov     w0, #APP_CLOCK
    bl      app_redraw
    mov     w0, #1
    b       10f
9:  mov     w0, #0
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// media_id_traduz: ID v0.8 -> ID interno media.S (legado)
media_id_traduz:
    cmp     w0, #7
    b.ne    1f
    mov     w0, #8
    ret
1:  cmp     w0, #8
    b.ne    1f
    mov     w0, #9
    ret
1:  cmp     w0, #9
    b.ne    1f
    mov     w0, #10
    ret
1:  cmp     w0, #11
    b.ne    1f
    mov     w0, #13
    ret
1:  cmp     w0, #12
    b.ne    1f
    mov     w0, #15
    ret
1:  cmp     w0, #13
    b.ne    1f
    mov     w0, #16
    ret
1:  ret

// monitor_extra_draw: w0=x w1=y; nucleos/armazenamento/apps
monitor_extra_draw:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w0, w19
    mov     w1, w20
    adrp    x2, str_mon_cores
    add     x2, x2, :lo12:str_mon_cores
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w20, w20, #26
    mov     w0, w19
    mov     w1, w20
    adrp    x2, str_mon_store
    add     x2, x2, :lo12:str_mon_store
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     x0, sp, #48
    bl      fs_stats
    ldr     w21, [sp, #48]          // arquivos
    ldr     x22, [sp, #56]          // bytes total (@8)
    add     w0, w19, #150
    mov     w1, w20
    mov     w2, w21
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    add     w0, w0, w19
    add     w0, w0, #150
    mov     w1, w20
    adrp    x2, str_mon_files
    add     x2, x2, :lo12:str_mon_files
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w20, w20, #26
    mov     w0, w19
    mov     w1, w20
    adrp    x2, str_mon_apps
    add     x2, x2, :lo12:str_mon_apps
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    mov     w21, #0
    mov     w22, #0
1:  cmp     w22, #22
    b.ge    2f
    adrp    x0, app_open
    add     x0, x0, :lo12:app_open
    ldrb    w0, [x0, x22]
    cbz     w0, 3f
    add     w21, w21, #1
3:  add     w22, w22, #1
    b       1b
2:  add     w0, w19, #150
    mov     w1, w20
    mov     w2, w21
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_dec_t
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

.section .rodata,"a",@progbits
str_mon_cores: .asciz "Nucleos: 1 ativo (kernel unicore; restantes parados)"
str_mon_store: .asciz "Armazenamento:"
str_mon_files: .asciz " arquivos no PiOSFS"
str_mon_apps:  .asciz "Apps abertos:"
.section .text,"ax",@progbits
