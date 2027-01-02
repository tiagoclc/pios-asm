// ============================================================
// html.S - Motor HTML reutilizavel + documento rico (editor)
// PiOS-ASM, 100% assembly AArch64. Desenvolvido por tiagoclc
//
// Serve o leitor de e-mail (mail.S) e, mais tarde, o
// navegador: nao conhece MIME nem a caixa de correio, so
// HTML -> layout/desenho, HTML -> texto e um modelo de
// documento editavel (hdoc_*) que serializa HTML + texto.
//
// SUBCONJUNTO SUPORTADO (honesto, sem fingir navegador):
//   Estrutura: html/head/body (bgcolor/text), title (captura
//     p/ html_title_buf), div/p/section/article/header/
//     footer/main/nav/aside/figure/figcaption/address,
//     blockquote (recuo + barra), center, br, hr, pre.
//   Titulos h1..h6 (3 tamanhos da fonte do sistema:
//     0=pequeno, 1=corpo, 2=titulo; negrito por dupla
//     passagem, italico por inclinacao dos glifos).
//   Inline: b/strong, i/em/cite/dfn/var, u/ins, s/strike/
//     del, small/big/sub/sup, code/tt/kbd/samp (fundo
//     claro), mark, q, abbr, span/font (color, size),
//     a href (caixas clicaveis: html_link_at devolve o URL).
//   Listas ul/ol/li aninhadas (ol start=), dl/dt/dd.
//   Tabelas simples: table/caption/thead/tbody/tfoot/tr/
//     td/th, colspan, align, bgcolor; larguras de coluna
//     estimadas por pre-varredura do conteudo. Sem rowspan,
//     tabelas aninhadas sao achatadas (blocos).
//   Imagens img src/alt/width/height: caixa no fluxo
//     (bloco), descodificacao delegada no gancho
//     html_img_hook (quem chama resolve cid:/data:/http:).
//   Atributos: align, bgcolor, color, style="" com
//     color/background(-color)/font-weight/font-style/
//     text-decoration/font-size/text-align/margin-left/
//     padding-left/display:none (esconde a subarvore).
//   Entidades: nomeadas Latin-1 comuns + amp/lt/gt/quot/
//     apos/nbsp/copy/reg/trade/hellip/mdash/ndash/laquo/
//     raquo/bull/middot/euro/pound/yen/cent/deg/plusmn/
//     times/divide/frac12..., numericas &#NN; e &#xNN;.
//     Fora do Latin-1: pontuacao comum e mapeada para o
//     equivalente da fonte; o resto vira '?'. Texto UTF-8
//     de entrada: Latin-1 desenhado, resto mapeado/'?'.
//   Formularios: button/input/select/textarea viram texto
//     marcador (sem interacao). video/audio/iframe/object/
//     embed/svg/canvas: caixa marcador com alt/src.
// v0.13 (Navegador; so com html_css_enabled/html_forms_enabled,
//   o e-mail mantem o comportamento antigo): CSS de <style>/
//   classes/id/folhas externas via web_css.S (cascata real;
//   flex/grid caem p/ bloco, sem fingir), formularios GET/POST
//   basicos (texto/senha/checkbox/radio/submit/select/
//   textarea/hidden; file desativado, multipart recusado),
//   zoom de texto (html_zoom_pct, 3 tamanhos de fonte),
//   localizar (html_find_set) e ancoras por id.
// FORA (nao fingido): flex/grid/float/position, JavaScript
//   (js.S, executado pelo browser.S), animacoes, fontes web,
//   rowspan, imagens inline no meio da linha (viram bloco).
//
// INTERFACE PUBLICA (ligacao interna; um documento de
// cada vez, como o resto do sistema):
//   html_layout x0=html x1=len(0=strlen) w2=largura px
//     w3=x origem w4=y origem w5=scroll_y w6=desenhar(0/1)
//     -> w0=altura total do documento (px). Regista links
//     e imagens nas coordenadas desenhadas (com scroll).
//   html_measure_height x0 x1 w2 -> w0=altura (sem desenhar)
//   html_draw x0 x1 w2=largura w3=x w4=y w5=scroll -> altura
//   html_link_at w0=x w1=y -> x0=URL ou 0 (coords do desenho)
//   html_link_count -> w0 ; html_image_count -> w0
//   html_image_at w0=i -> x0=src x1=alt w2=x w3=y w4=w w5=h
//   html_to_text x0=html x1=len x2=out w3=cap -> w0=len
//   html_set_base x0=url base (resolve href/src relativos)
//   html_img_hook: .quad ponteiro ou 0. Contrato:
//     medir:  w0=0 x1=src x2=alt -> w0=w w1=h (0=desconhecido)
//     desenhar: w0=1 w1=x w2=y w3=w w4=h x5=src -> w0=0 ok
//   Dependencias do sistema: fill_rect, font_p_tables,
//     fb_ptr/fb_pitch, clip_*/draw_off_* (gui.S/boot.S).
//
// DOCUMENTO RICO (hdoc_*, editor de compor/responder):
//   Modelo: texto UTF-8 (ate 8192 bytes) + atributo por
//   byte (estilo/cor/tamanho/bloco/alinhamento/link).
//   hdoc_clear, hdoc_load_text x0, hdoc_load_html x0 x1=len
//   hdoc_key w0=tecla (ASCII/UTF-8 byte, 8/127 apagar,
//     13 Enter, 256..259 setas, 1=Ctrl-A selecionar tudo,
//     21=Ctrl-U sublinhado) -> w0=1 se mudou
//   hdoc_insert_text x0=str, hdoc_insert_link x0=url
//     (insere o URL como texto ligado, ou liga a selecao)
//   hdoc_toggle w0=bit(1 negrito 2 italico 4 sublinhado
//     8 riscado): selecao se houver, senao estilo de escrita
//   hdoc_set_block w0=0 paragrafo 1..6 titulo 7 item ul
//     8 item ol 9 citacao ; hdoc_set_color w0=cor
//   hdoc_set_align w0=0 esq 1 centro 2 dir
//   hdoc_draw w0=x w1=y w2=largura w3=altura w4=scroll
//     -> w0=altura total, w1=y do cursor (relativo ao doc)
//   hdoc_click w0=x w1=y w2=largura w3=scroll (coords do
//     desenho, origem do ultimo hdoc_draw) -> cursor posto
//   hdoc_serialize_html x0=out w1=cap -> w0=len
//   hdoc_serialize_text x0=out w1=cap -> w0=len
//   hdoc_len/hdoc_cursor/hdoc_style_at_cursor -> w0
// ============================================================

.section .text,"ax",@progbits

.equ HTML_ST_BOLD, 1
.equ HTML_ST_ITALIC, 2
.equ HTML_ST_UNDER, 4
.equ HTML_ST_STRIKE, 8
.equ HTML_ST_CODE, 16
.equ HTML_MAX_LINKS, 64
.equ HTML_MAX_IMAGES, 32
.equ HTML_MAX_TOKENS, 48
.equ HTML_STACK_MAX, 48

// ---------- utilidades ----------
// html_strlen: x0 -> w0
html_strlen:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// html_lower: w0 -> w0
html_lower:
    cmp     w0, #'A'
    b.lt    1f
    cmp     w0, #'Z'
    b.gt    1f
    add     w0, w0, #32
1:  ret

// html_is_space: w0 -> w0=1 se espaco/tab/CR/LF/FF
html_is_space:
    cmp     w0, #' '
    b.eq    1f
    cmp     w0, #9
    b.eq    1f
    cmp     w0, #10
    b.eq    1f
    cmp     w0, #13
    b.eq    1f
    cmp     w0, #12
    b.eq    1f
    mov     w0, #0
    ret
1:  mov     w0, #1
    ret

// html_strcpy: x0=dst x1=src w2=max(incl NUL)
html_strcpy:
    sub     w2, w2, #1
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    cbz     w4, 2f
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  strb    wzr, [x0, x3]
    ret

// html_streq_ci: x0,x1 -> w0=1 se iguais sem caixa
html_streq_ci:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x19], #1
    bl      html_lower
    mov     w2, w0
    ldrb    w0, [x20], #1
    bl      html_lower
    cmp     w2, w0
    b.ne    2f
    cbnz    w2, 1b
    mov     w0, #1
    b       3f
2:  mov     w0, #0
3:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_prefix_ci: x0=str x1=prefixo -> w0=1 se comeca assim
html_prefix_ci:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x20], #1
    cbz     w0, 3f
    bl      html_lower
    mov     w2, w0
    ldrb    w0, [x19], #1
    bl      html_lower
    cmp     w2, w0
    b.ne    2f
    b       1b
2:  mov     w0, #0
    b       4f
3:  mov     w0, #1
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_parse_uint: x0=ptr -> w0=valor w1=digitos consumidos
html_parse_uint:
    mov     x2, x0
    mov     w0, #0
    mov     w1, #0
1:  ldrb    w4, [x2, x1]
    cmp     w4, #'0'
    b.lt    2f
    cmp     w4, #'9'
    b.gt    2f
    mov     w3, #10
    mul     w0, w0, w3
    sub     w4, w4, #'0'
    add     w0, w0, w4
    add     w1, w1, #1
    cmp     w1, #9
    b.lt    1b
2:  ret

// html_hexval: w0 -> w0=0..15 ou -1
html_hexval:
    cmp     w0, #'0'
    b.lt    9f
    cmp     w0, #'9'
    b.le    1f
    cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'f'
    b.gt    9f
    sub     w0, w0, #('a' - 10)
    ret
2:  cmp     w0, #'A'
    b.lt    9f
    cmp     w0, #'F'
    b.gt    9f
    sub     w0, w0, #('A' - 10)
    ret
1:  sub     w0, w0, #'0'
    ret
9:  mov     w0, #-1
    ret

// html_utf8_encode: w0=codepoint x1=dst -> w0=bytes escritos
// (codepoint invalido/fora -> '?', pontuacao comum mapeada)
html_utf8_encode:
    // mapeamentos para o que a fonte Latin-1 tem
    movz    w2, #8216
    cmp     w0, w2
    b.eq    html_enc_apos
    movz    w2, #8217
    cmp     w0, w2
    b.eq    html_enc_apos
    movz    w2, #8220
    cmp     w0, w2
    b.eq    html_enc_quot
    movz    w2, #8221
    cmp     w0, w2
    b.eq    html_enc_quot
    movz    w2, #8211
    cmp     w0, w2
    b.eq    html_enc_dash
    movz    w2, #8212
    cmp     w0, w2
    b.eq    html_enc_dash
    movz    w2, #8230
    cmp     w0, w2
    b.eq    html_enc_ellipsis
    movz    w2, #8226
    cmp     w0, w2
    b.eq    html_enc_bullet
    movz    w2, #8364
    cmp     w0, w2
    b.eq    html_enc_euro
    movz    w2, #10003
    cmp     w0, w2
    b.eq    html_enc_check
    movz    w2, #8594
    cmp     w0, w2
    b.eq    html_enc_arrow
    cmp     w0, #0xA0
    b.eq    html_enc_space
    movz    w2, #8203
    cmp     w0, w2
    b.eq    html_enc_none
    movz    w2, #65279
    cmp     w0, w2
    b.eq    html_enc_none
    cmp     w0, #0x80
    b.lt    html_enc_1
    cmp     w0, #0x800
    b.lt    html_enc_2
    movz    w2, #0
    movk    w2, #1, lsl #16
    cmp     w0, w2
    b.lt    html_enc_3
    // 4 bytes
    lsr     w2, w0, #18
    and     w2, w2, #7
    orr     w2, w2, #0xF0
    strb    w2, [x1]
    lsr     w2, w0, #12
    and     w2, w2, #0x3F
    orr     w2, w2, #0x80
    strb    w2, [x1, #1]
    lsr     w2, w0, #6
    and     w2, w2, #0x3F
    orr     w2, w2, #0x80
    strb    w2, [x1, #2]
    and     w2, w0, #0x3F
    orr     w2, w2, #0x80
    strb    w2, [x1, #3]
    mov     w0, #4
    ret
html_enc_3:
    lsr     w2, w0, #12
    and     w2, w2, #0xF
    orr     w2, w2, #0xE0
    strb    w2, [x1]
    lsr     w2, w0, #6
    and     w2, w2, #0x3F
    orr     w2, w2, #0x80
    strb    w2, [x1, #1]
    and     w2, w0, #0x3F
    orr     w2, w2, #0x80
    strb    w2, [x1, #2]
    mov     w0, #3
    ret
html_enc_2:
    lsr     w2, w0, #6
    and     w2, w2, #0x1F
    orr     w2, w2, #0xC0
    strb    w2, [x1]
    and     w2, w0, #0x3F
    orr     w2, w2, #0x80
    strb    w2, [x1, #1]
    mov     w0, #2
    ret
html_enc_1:
    cmp     w0, #32
    b.ge    1f
    cmp     w0, #10
    b.eq    1f
    cmp     w0, #9
    b.eq    1f
    mov     w0, #'?'
1:  strb    w0, [x1]
    mov     w0, #1
    ret
html_enc_apos:
    mov     w0, #0x27
    b       html_enc_1
html_enc_quot:
    mov     w0, #0x22
    b       html_enc_1
html_enc_dash:
    mov     w0, #'-'
    b       html_enc_1
html_enc_ellipsis:
    mov     w0, #'.'
    strb    w0, [x1]
    strb    w0, [x1, #1]
    strb    w0, [x1, #2]
    mov     w0, #3
    ret
html_enc_bullet:
    mov     w0, #0xB7               // middot Latin-1
    b       html_enc_2
html_enc_euro:
    // fonte sem euro: texto "EUR" seria mentira tipografica;
    // usa-se o sinal mais proximo disponivel e documenta-se
    mov     w0, #0xA4               // currency sign
    b       html_enc_2
html_enc_check:
    mov     w0, #'v'
    b       html_enc_1
html_enc_arrow:
    mov     w0, #'>'
    b       html_enc_1
html_enc_space:
    mov     w0, #' '
    b       html_enc_1
html_enc_none:
    mov     w0, #0
    ret

// html_utf8_decode: x0=ptr x1=fim -> w0=codepoint w1=bytes
// Aceita UTF-8 e Latin-1 cru (byte >=0x80 isolado).
html_utf8_decode:
    ldrb    w2, [x0]
    cmp     w2, #0x80
    b.lt    1f
    cmp     w2, #0xC2
    b.lt    8f                      // Latin-1 cru / continuacao
    cmp     w2, #0xE0
    b.lt    2f
    cmp     w2, #0xF0
    b.lt    3f
    cmp     w2, #0xF5
    b.ge    8f
    // 4 bytes
    add     x3, x0, #4
    cmp     x3, x1
    b.gt    8f
    ldrb    w3, [x0, #1]
    ldrb    w4, [x0, #2]
    ldrb    w5, [x0, #3]
    and     w6, w3, #0xC0
    cmp     w6, #0x80
    b.ne    8f
    and     w6, w4, #0xC0
    cmp     w6, #0x80
    b.ne    8f
    and     w6, w5, #0xC0
    cmp     w6, #0x80
    b.ne    8f
    and     w2, w2, #7
    lsl     w2, w2, #18
    and     w3, w3, #0x3F
    lsl     w3, w3, #12
    orr     w2, w2, w3
    and     w4, w4, #0x3F
    lsl     w4, w4, #6
    orr     w2, w2, w4
    and     w5, w5, #0x3F
    orr     w0, w2, w5
    mov     w1, #4
    ret
3:  add     x3, x0, #3
    cmp     x3, x1
    b.gt    8f
    ldrb    w3, [x0, #1]
    ldrb    w4, [x0, #2]
    and     w6, w3, #0xC0
    cmp     w6, #0x80
    b.ne    8f
    and     w6, w4, #0xC0
    cmp     w6, #0x80
    b.ne    8f
    and     w2, w2, #0xF
    lsl     w2, w2, #12
    and     w3, w3, #0x3F
    lsl     w3, w3, #6
    orr     w2, w2, w3
    and     w4, w4, #0x3F
    orr     w0, w2, w4
    mov     w1, #3
    ret
2:  add     x3, x0, #2
    cmp     x3, x1
    b.gt    8f
    ldrb    w3, [x0, #1]
    and     w6, w3, #0xC0
    cmp     w6, #0x80
    b.ne    8f
    and     w2, w2, #0x1F
    lsl     w2, w2, #6
    and     w3, w3, #0x3F
    orr     w0, w2, w3
    mov     w1, #2
    ret
8:  mov     w0, w2                  // Latin-1 cru
    mov     w1, #1
    ret
1:  mov     w0, w2
    mov     w1, #1
    ret

// html_font_index: w0=codepoint -> w0=indice fonte ou -1
html_font_index:
    cmp     w0, #32
    b.lt    9f
    cmp     w0, #126
    b.gt    1f
    sub     w0, w0, #32
    ret
1:  cmp     w0, #160
    b.lt    9f
    cmp     w0, #255
    b.gt    9f
    sub     w0, w0, #65
    ret
9:  mov     w0, #-1
    ret

// html_line_height: w0=tamanho -> w0=altura linha
html_line_height:
    cmp     w0, #0
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    mov     w0, #22
    ret
1:  mov     w0, #18
    ret
2:  mov     w0, #30
    ret

// html_font_height: w0=tamanho -> w0=altura glifo
html_font_height:
    cmp     w0, #0
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    mov     w0, #18
    ret
1:  mov     w0, #15
    ret
2:  mov     w0, #25
    ret

// html_text_width: x0=str(UTF-8, NUL) w1=tamanho w2=negrito
// -> w0=largura px (negrito soma 1 por palavra desenhada)
html_text_width:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w21, w2
    mov     w0, w1
    bl      font_p_tables           // x0=adv
    mov     x20, x0
    mov     w22, #0
1:  ldrb    w0, [x19]
    cbz     w0, 9f
    mov     x0, x19
    add     x1, x19, #8
    bl      html_utf8_decode
    add     x19, x19, w1, uxtw
    bl      html_font_index
    cmp     w0, #0
    b.lt    1b
    ldrb    w0, [x20, x0]
    add     w22, w22, w0
    b       1b
9:  mov     w0, w22
    cbz     w21, 8f
    cbz     w22, 8f
    add     w0, w0, #1
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// html_draw_text: w0=x w1=y x2=str w3=cor w4=tamanho
// w5=estilo. Glifos AA da fonte proporcional; negrito =
// dupla passagem +1px, italico = inclinacao por linha do
// glifo. Respeita clip_*/draw_off_* como gui.S.
html_draw_text:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #96]
    mov     w19, w0                 // x cursor
    mov     w20, w1                 // y
    mov     x21, x2                 // str
    mov     w22, w3                 // cor
    str     w5, [sp, #80]           // estilo
    mov     w0, w4
    bl      font_p_tables           // adv/off/bmp/h
    mov     x23, x0
    mov     x24, x1
    mov     x25, x2
    mov     w26, w3                 // altura
hdt_char:
    ldrb    w0, [x21]
    cbz     w0, hdt_done
    mov     x0, x21
    add     x1, x21, #8
    bl      html_utf8_decode
    add     x21, x21, w1, uxtw
    bl      html_font_index
    cmp     w0, #0
    b.lt    hdt_char
    mov     w27, w0                 // indice
    ldrb    w28, [x23, x27]         // avanco
    ldr     w0, [x24, x27, lsl #2]
    add     x0, x25, w0, uxtw
    str     x0, [sp, #88]           // bitmap glifo
    str     wzr, [sp, #104]         // passagem (0/1 negrito)
hdt_pass:
    str     wzr, [sp, #108]         // gy
hdt_row:
    ldr     w0, [sp, #108]
    cmp     w0, w26
    b.ge    hdt_pass_next
    mov     w1, #0                  // gx
    str     w1, [sp, #84]
hdt_col:
    ldr     w1, [sp, #84]
    cmp     w1, w28
    b.ge    hdt_row_next
    ldr     w0, [sp, #108]
    mul     w0, w0, w28
    add     w0, w0, w1
    lsr     w2, w0, #1
    ldr     x3, [sp, #88]
    ldrb    w2, [x3, x2]
    tst     w0, #1
    b.ne    1f
    lsr     w2, w2, #4
    b       2f
1:  and     w2, w2, #15
2:  cbz     w2, hdt_skip
    lsl     w3, w2, #4
    orr     w3, w3, w2              // alfa 0..255
    // x destino (+negrito, +inclinacao italico)
    add     w0, w19, w1
    ldr     w4, [sp, #104]
    add     w0, w0, w4
    ldr     w4, [sp, #80]
    tst     w4, #HTML_ST_ITALIC
    b.eq    3f
    ldr     w4, [sp, #108]
    sub     w4, w26, w4
    lsr     w4, w4, #2              // (h-gy)/4
    add     w0, w0, w4
3:  adrp    x4, draw_off_x
    add     x4, x4, :lo12:draw_off_x
    ldr     w4, [x4]
    add     w0, w0, w4
    cmp     w0, #0
    b.lt    hdt_skip
    cmp     w0, #1024
    b.ge    hdt_skip
    ldr     w1, [sp, #108]
    add     w1, w20, w1
    adrp    x4, draw_off_y
    add     x4, x4, :lo12:draw_off_y
    ldr     w4, [x4]
    add     w1, w1, w4
    cmp     w1, #0
    b.lt    hdt_skip
    cmp     w1, #768
    b.ge    hdt_skip
    adrp    x4, clip_on
    add     x4, x4, :lo12:clip_on
    ldr     w4, [x4]
    cbz     w4, 4f
    adrp    x4, clip_x0
    add     x4, x4, :lo12:clip_x0
    ldr     w4, [x4]
    cmp     w0, w4
    b.lt    hdt_skip
    adrp    x4, clip_x1
    add     x4, x4, :lo12:clip_x1
    ldr     w4, [x4]
    cmp     w0, w4
    b.ge    hdt_skip
    adrp    x4, clip_y0
    add     x4, x4, :lo12:clip_y0
    ldr     w4, [x4]
    cmp     w1, w4
    b.lt    hdt_skip
    adrp    x4, clip_y1
    add     x4, x4, :lo12:clip_y1
    ldr     w4, [x4]
    cmp     w1, w4
    b.ge    hdt_skip
4:  adrp    x4, fb_ptr
    add     x4, x4, :lo12:fb_ptr
    ldr     x4, [x4]
    cbz     x4, hdt_skip
    adrp    x5, fb_pitch
    add     x5, x5, :lo12:fb_pitch
    ldr     w5, [x5]
    mul     w6, w1, w5
    add     x4, x4, x6
    add     x4, x4, w0, uxtw #2
    ldr     w5, [x4]                // fundo
    mov     w6, #255
    sub     w6, w6, w3
    mov     w7, #257
    lsr     w8, w22, #16
    and     w8, w8, #255
    mul     w8, w8, w3
    lsr     w9, w5, #16
    and     w9, w9, #255
    mul     w9, w9, w6
    add     w8, w8, w9
    mul     w8, w8, w7
    lsr     w8, w8, #16
    lsl     w8, w8, #16
    lsr     w9, w22, #8
    and     w9, w9, #255
    mul     w9, w9, w3
    lsr     w10, w5, #8
    and     w10, w10, #255
    mul     w10, w10, w6
    add     w9, w9, w10
    mul     w9, w9, w7
    lsr     w9, w9, #16
    lsl     w9, w9, #8
    orr     w8, w8, w9
    and     w9, w22, #255
    mul     w9, w9, w3
    and     w10, w5, #255
    mul     w10, w10, w6
    add     w9, w9, w10
    mul     w9, w9, w7
    lsr     w9, w9, #16
    orr     w8, w8, w9
    str     w8, [x4]
hdt_skip:
    ldr     w1, [sp, #84]
    add     w1, w1, #1
    str     w1, [sp, #84]
    b       hdt_col
hdt_row_next:
    ldr     w0, [sp, #108]
    add     w0, w0, #1
    str     w0, [sp, #108]
    b       hdt_row
hdt_pass_next:
    ldr     w0, [sp, #80]
    tst     w0, #HTML_ST_BOLD
    b.eq    hdt_next
    ldr     w0, [sp, #104]
    cbnz    w0, hdt_next
    mov     w0, #1
    str     w0, [sp, #104]
    b       hdt_pass
hdt_next:
    add     w19, w19, w28
    b       hdt_char
hdt_done:
    ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// html_parse_color: x0=str -> w0=cor 0x00RRGGBB, w1=1 ok
// #rgb #rrggbb rgb(r,g,b) e nomes basicos/comuns.
html_parse_color:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    // saltar espacos
1:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    2f
    add     x19, x19, #1
    b       1b
2:  cmp     w0, #'#'
    b.ne    html_col_rgb
    add     x19, x19, #1
    mov     w20, #0                 // valor
    mov     w21, #0                 // digitos
3:  ldrb    w0, [x19, x21]
    bl      html_hexval
    cmp     w0, #0
    b.lt    4f
    lsl     w20, w20, #4
    orr     w20, w20, w0
    add     w21, w21, #1
    cmp     w21, #8
    b.lt    3b
4:  cmp     w21, #3
    b.eq    5f
    cmp     w21, #6
    b.eq    6f
    cmp     w21, #8
    b.eq    7f
    b       html_col_bad
5:  // #rgb -> #rrggbb
    lsr     w0, w20, #8
    and     w0, w0, #15
    lsl     w1, w0, #4
    orr     w0, w0, w1
    lsl     w22, w0, #16
    lsr     w0, w20, #4
    and     w0, w0, #15
    lsl     w1, w0, #4
    orr     w0, w0, w1
    orr     w22, w22, w0, lsl #8
    and     w0, w20, #15
    lsl     w1, w0, #4
    orr     w0, w0, w1
    orr     w0, w22, w0
    b       html_col_ok
7:  lsr     w20, w20, #8            // #rrggbbaa: ignora alfa
6:  mov     w0, w20
    b       html_col_ok
html_col_rgb:
    mov     x0, x19
    adrp    x1, html_str_rgb
    add     x1, x1, :lo12:html_str_rgb
    bl      html_prefix_ci
    cbz     w0, html_col_name
    add     x19, x19, #3
1:  ldrb    w0, [x19]
    cbz     w0, html_col_bad
    add     x19, x19, #1
    cmp     w0, #'('
    b.ne    1b
    mov     w22, #0                 // resultado
    mov     w21, #0                 // componente
2:  cmp     w21, #3
    b.ge    5f
3:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    4f
    add     x19, x19, #1
    b       3b
4:  mov     x0, x19
    bl      html_parse_uint
    cbz     w1, html_col_bad
    add     x19, x19, w1, uxtw
    cmp     w0, #255
    b.le    6f
    mov     w0, #255
6:  lsl     w22, w22, #8
    orr     w22, w22, w0
    add     w21, w21, #1
    // saltar ate ',' ou ')'
7:  ldrb    w0, [x19]
    cbz     w0, 5f
    add     x19, x19, #1
    cmp     w0, #','
    b.eq    2b
    cmp     w0, #')'
    b.ne    7b
5:  cmp     w21, #3
    b.lt    html_col_bad
    mov     w0, w22
    b       html_col_ok
html_col_name:
    adrp    x20, html_color_names
    add     x20, x20, :lo12:html_color_names
1:  ldr     x1, [x20]
    cbz     x1, html_col_bad
    mov     x0, x19
    // comparar ate fim do nome (ignora lixo a seguir: ; } espaco)
    mov     w21, #0
2:  ldrb    w0, [x1, x21]
    cbz     w0, 3f
    bl      html_lower
    mov     w2, w0
    ldrb    w0, [x19, x21]
    bl      html_lower
    cmp     w2, w0
    b.ne    4f
    add     w21, w21, #1
    b       2b
3:  ldrb    w0, [x19, x21]
    cmp     w0, #'a'
    b.lt    5f
    cmp     w0, #'z'
    b.le    4f
    cmp     w0, #'A'
    b.lt    5f
    cmp     w0, #'Z'
    b.le    4f
5:  ldr     w0, [x20, #8]
    b       html_col_ok
4:  add     x20, x20, #16
    b       1b
html_col_ok:
    mov     w1, #1
    b       html_col_ret
html_col_bad:
    mov     w0, #0
    mov     w1, #0
html_col_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// html_entity: x0=ptr apos '&' x1=fim x2=dst
// -> w0=bytes escritos em dst, w1=consumidos apos '&'
// (0 consumidos = nao e entidade; chamador emite '&')
html_entity:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldrb    w0, [x19]
    cmp     w0, #'#'
    b.eq    html_ent_num
    // nome: letras/digitos ate ';' (max 12)
    mov     w22, #0
1:  add     x0, x19, w22, uxtw
    cmp     x0, x20
    b.ge    html_ent_bad
    ldrb    w0, [x0]
    cmp     w0, #';'
    b.eq    2f
    cmp     w22, #12
    b.ge    html_ent_bad
    // [a-zA-Z0-9]
    cmp     w0, #'0'
    b.lt    html_ent_bad
    cmp     w0, #'9'
    b.le    3f
    cmp     w0, #'A'
    b.lt    html_ent_bad
    cmp     w0, #'Z'
    b.le    3f
    cmp     w0, #'a'
    b.lt    html_ent_bad
    cmp     w0, #'z'
    b.gt    html_ent_bad
3:  add     w22, w22, #1
    b       1b
2:  cbz     w22, html_ent_bad
    // procurar na tabela (nome, codepoint)
    adrp    x23, html_entities
    add     x23, x23, :lo12:html_entities
4:  ldr     x0, [x23]
    cbz     x0, html_ent_bad
    mov     w24, #0
5:  ldrb    w1, [x0, x24]
    cbz     w1, 6f
    cmp     w24, w22
    b.ge    7f
    ldrb    w2, [x19, x24]
    cmp     w1, w2
    b.ne    7f
    add     w24, w24, #1
    b       5b
6:  cmp     w24, w22
    b.ne    7f
    ldr     w0, [x23, #8]
    mov     x1, x21
    bl      html_utf8_encode
    add     w1, w22, #1             // inclui ';'
    b       html_ent_ret
7:  add     x23, x23, #16
    b       4b
html_ent_num:
    add     x19, x19, #1
    mov     w22, #1                 // consumidos (o '#')
    mov     w23, #0                 // valor
    mov     w24, #0                 // digitos
    ldrb    w0, [x19]
    cmp     w0, #'x'
    b.eq    1f
    cmp     w0, #'X'
    b.ne    3f
1:  add     x19, x19, #1
    add     w22, w22, #1
2:  cmp     x19, x20
    b.ge    html_ent_bad
    ldrb    w0, [x19]
    bl      html_hexval
    cmp     w0, #0
    b.lt    5f
    lsl     w23, w23, #4
    orr     w23, w23, w0
    add     x19, x19, #1
    add     w22, w22, #1
    add     w24, w24, #1
    cmp     w24, #6
    b.lt    2b
    b       5f
3:  cmp     x19, x20
    b.ge    html_ent_bad
    ldrb    w0, [x19]
    cmp     w0, #'0'
    b.lt    5f
    cmp     w0, #'9'
    b.gt    5f
    mov     w1, #10
    mul     w23, w23, w1
    sub     w0, w0, #'0'
    add     w23, w23, w0
    add     x19, x19, #1
    add     w22, w22, #1
    add     w24, w24, #1
    cmp     w24, #7
    b.lt    3b
5:  cbz     w24, html_ent_bad
    cmp     x19, x20
    b.ge    6f
    ldrb    w0, [x19]
    cmp     w0, #';'
    b.ne    6f
    add     w22, w22, #1
6:  mov     w0, w23
    mov     x1, x21
    bl      html_utf8_encode
    mov     w1, w22
    b       html_ent_ret
html_ent_bad:
    mov     w0, #0
    mov     w1, #0
html_ent_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- motor de layout ----------
// html_tag_id: x0=nome (minusculas, NUL) -> w0=id
html_tag_id:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x20, html_tag_names
    add     x20, x20, :lo12:html_tag_names
1:  ldr     x1, [x20]
    cbz     x1, 9f
    mov     x0, x19
    bl      html_streq_ci
    cbnz    w0, 8f
    add     x20, x20, #16
    b       1b
8:  ldr     w0, [x20, #8]
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_scan_tag: x0=ptr ('<') x1=fim
// -> w0=tipo: 0 nao-tag 1 abertura 2 fecho 3 comentario/
//    declaracao 4 auto-fecho; w1=id; x2=conteudo (apos '<'
//    e '/'), x3=fim conteudo (antes '>'), x4=proximo ptr
//    nome em html_tag_name (minusculas)
html_scan_tag:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    add     x0, x19, #1
    cmp     x0, x20
    b.ge    html_scan_notag
    ldrb    w0, [x19, #1]
    cmp     w0, #'!'
    b.eq    html_scan_bang
    cmp     w0, #'?'
    b.eq    html_scan_decl
    mov     w21, #1                 // abertura
    add     x22, x19, #1            // conteudo
    cmp     w0, #'/'
    b.ne    1f
    mov     w21, #2
    add     x22, x19, #2
1:  // nome: letra inicial
    cmp     x22, x20
    b.ge    html_scan_notag
    ldrb    w0, [x22]
    bl      html_lower
    cmp     w0, #'a'
    b.lt    html_scan_notag
    cmp     w0, #'z'
    b.gt    html_scan_notag
    adrp    x23, html_tag_name
    add     x23, x23, :lo12:html_tag_name
    mov     w24, #0
2:  add     x0, x22, w24, uxtw
    cmp     x0, x20
    b.ge    3f
    ldrb    w0, [x0]
    cmp     w0, #'a'
    b.lt    4f
    cmp     w0, #'z'
    b.le    5f
4:  cmp     w0, #'A'
    b.lt    6f
    cmp     w0, #'Z'
    b.le    5f
6:  cmp     w0, #'0'
    b.lt    3f
    cmp     w0, #'9'
    b.gt    3f
5:  cmp     w24, #30
    b.ge    3f
    bl      html_lower
    strb    w0, [x23, x24]
    add     w24, w24, #1
    b       2b
3:  strb    wzr, [x23, x24]
    // procurar '>' respeitando aspas
    add     x23, x22, w24, uxtw
    mov     w24, #0                 // aspa aberta
7:  cmp     x23, x20
    b.ge    html_scan_unclosed
    ldrb    w0, [x23]
    cbz     w24, 8f
    cmp     w0, w24
    b.ne    10f
    mov     w24, #0
    b       10f
8:  cmp     w0, #0x22
    b.eq    9f
    cmp     w0, #0x27
    b.ne    11f
9:  mov     w24, w0
    b       10f
11: cmp     w0, #'>'
    b.eq    12f
10: add     x23, x23, #1
    b       7b
12: // auto-fecho se '/' antes de '>' (sem espacos a meio)
    cmp     w21, #1
    b.ne    13f
    sub     x0, x23, #1
    cmp     x0, x22
    b.lt    13f
    ldrb    w0, [x0]
    cmp     w0, #'/'
    b.ne    13f
    mov     w21, #4
13: adrp    x0, html_tag_name
    add     x0, x0, :lo12:html_tag_name
    bl      html_tag_id
    mov     w1, w0
    mov     w0, w21
    mov     x2, x22
    mov     x3, x23
    add     x4, x23, #1
    b       html_scan_ret
html_scan_unclosed:
    // sem '>': trata o resto como tag
    adrp    x0, html_tag_name
    add     x0, x0, :lo12:html_tag_name
    bl      html_tag_id
    mov     w1, w0
    mov     w0, w21
    mov     x2, x22
    mov     x3, x20
    mov     x4, x20
    b       html_scan_ret
html_scan_bang:
    // <!-- comentario --> ou <![CDATA[..]]> ou <!DOCTYPE..>
    add     x0, x19, #4
    cmp     x0, x20
    b.gt    html_scan_decl
    ldrb    w0, [x19, #2]
    cmp     w0, #'-'
    b.ne    1f
    ldrb    w0, [x19, #3]
    cmp     w0, #'-'
    b.ne    html_scan_decl
    add     x22, x19, #4
2:  add     x0, x22, #3
    cmp     x0, x20
    b.gt    3f
    ldrb    w0, [x22]
    cmp     w0, #'-'
    b.ne    4f
    ldrb    w0, [x22, #1]
    cmp     w0, #'-'
    b.ne    4f
    ldrb    w0, [x22, #2]
    cmp     w0, #'>'
    b.eq    5f
4:  add     x22, x22, #1
    b       2b
5:  add     x4, x22, #3
    b       html_scan_comment
3:  mov     x4, x20
    b       html_scan_comment
1:  // CDATA: conteudo e texto (tipo 5, x2..x3 texto)
    mov     x0, x19
    adrp    x1, html_str_cdata
    add     x1, x1, :lo12:html_str_cdata
    bl      html_prefix_ci
    cbz     w0, html_scan_decl
    add     x22, x19, #9
    mov     x23, x22
2:  add     x0, x23, #3
    cmp     x0, x20
    b.gt    3f
    ldrb    w0, [x23]
    cmp     w0, #']'
    b.ne    4f
    ldrb    w0, [x23, #1]
    cmp     w0, #']'
    b.ne    4f
    ldrb    w0, [x23, #2]
    cmp     w0, #'>'
    b.eq    5f
4:  add     x23, x23, #1
    b       2b
5:  mov     w0, #5
    mov     w1, #0
    mov     x2, x22
    mov     x3, x23
    add     x4, x23, #3
    b       html_scan_ret
3:  mov     w0, #5
    mov     w1, #0
    mov     x2, x22
    mov     x3, x20
    mov     x4, x20
    b       html_scan_ret
html_scan_decl:
    mov     x22, x19
1:  cmp     x22, x20
    b.ge    2f
    ldrb    w0, [x22], #1
    cmp     w0, #'>'
    b.ne    1b
2:  mov     x4, x22
html_scan_comment:
    mov     w0, #3
    mov     w1, #0
    mov     x2, x19
    mov     x3, x4
    b       html_scan_ret
html_scan_notag:
    mov     w0, #0
    mov     w1, #0
    mov     x2, x19
    mov     x3, x19
    add     x4, x19, #1
html_scan_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// html_attr: x0=nome -> w0=1 se existe na tag atual
// (h_tag_ptr..h_tag_end); valor descodificado (entidades)
// em html_attr_buf. Sem valor (hidden) -> buf vazio, w0=1.
html_attr:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // nome pedido
    adrp    x0, h_tag_ptr
    add     x0, x0, :lo12:h_tag_ptr
    ldr     x20, [x0]               // cursor
    adrp    x0, h_tag_end
    add     x0, x0, :lo12:h_tag_end
    ldr     x21, [x0]               // fim
    // saltar nome da tag
1:  cmp     x20, x21
    b.ge    html_attr_no
    ldrb    w0, [x20]
    bl      html_is_space
    cbnz    w0, 2f
    ldrb    w0, [x20]
    cmp     w0, #'/'
    b.eq    2f
    add     x20, x20, #1
    b       1b
2:  // ciclo de atributos
    // saltar espacos e '/'
3:  cmp     x20, x21
    b.ge    html_attr_no
    ldrb    w0, [x20]
    bl      html_is_space
    cbnz    w0, 4f
    ldrb    w0, [x20]
    cmp     w0, #'/'
    b.ne    5f
4:  add     x20, x20, #1
    b       3b
5:  mov     x22, x20                // inicio nome
6:  cmp     x20, x21
    b.ge    7f
    ldrb    w0, [x20]
    cmp     w0, #'='
    b.eq    7f
    bl      html_is_space
    cbnz    w0, 7f
    ldrb    w0, [x20]
    cmp     w0, #'/'
    b.eq    7f
    add     x20, x20, #1
    b       6b
7:  sub     x23, x20, x22           // len nome
    cbz     x23, html_attr_no
    // saltar espacos, '=' opcional
8:  cmp     x20, x21
    b.ge    9f
    ldrb    w0, [x20]
    bl      html_is_space
    cbz     w0, 9f
    add     x20, x20, #1
    b       8b
9:  mov     x24, #0                 // valor inicio
    mov     x25, #0                 // valor fim
    cmp     x20, x21
    b.ge    html_attr_cmp
    ldrb    w0, [x20]
    cmp     w0, #'='
    b.ne    html_attr_cmp
    add     x20, x20, #1
10: cmp     x20, x21
    b.ge    html_attr_cmp
    ldrb    w0, [x20]
    bl      html_is_space
    cbz     w0, 11f
    add     x20, x20, #1
    b       10b
11: cmp     x20, x21
    b.ge    html_attr_cmp
    ldrb    w26, [x20]
    cmp     w26, #0x22
    b.eq    12f
    cmp     w26, #0x27
    b.ne    14f
12: add     x20, x20, #1
    mov     x24, x20
13: cmp     x20, x21
    b.ge    15f
    ldrb    w0, [x20]
    cmp     w0, w26
    b.eq    15f
    add     x20, x20, #1
    b       13b
15: mov     x25, x20
    cmp     x20, x21
    b.ge    html_attr_cmp
    add     x20, x20, #1            // aspa final
    b       html_attr_cmp
14: mov     x24, x20
16: cmp     x20, x21
    b.ge    17f
    ldrb    w0, [x20]
    bl      html_is_space
    cbnz    w0, 17f
    add     x20, x20, #1
    b       16b
17: mov     x25, x20
html_attr_cmp:
    // nome casa? (sem caixa, comprimento igual)
    mov     x0, x19
    bl      html_strlen
    cmp     w0, w23
    b.ne    2b                      // proximo atributo
    mov     w0, #0
1:  cmp     w0, w23
    b.ge    html_attr_yes
    ldrb    w1, [x19, x0]
    str     w0, [sp, #72]
    mov     w0, w1
    bl      html_lower
    mov     w1, w0
    ldr     w0, [sp, #72]
    ldrb    w2, [x22, x0]
    str     w0, [sp, #72]
    str     w1, [sp, #76]
    mov     w0, w2
    bl      html_lower
    ldr     w1, [sp, #76]
    cmp     w0, w1
    b.ne    2b
    ldr     w0, [sp, #72]
    add     w0, w0, #1
    b       1b
html_attr_yes:
    // copiar valor descodificando entidades
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    mov     w1, #0                  // escrito
    cbz     x24, 9f
1:  cmp     x24, x25
    b.ge    9f
    cmp     w1, #500
    b.ge    9f
    ldrb    w2, [x24]
    cmp     w2, #'&'
    b.ne    2f
    add     x0, x24, #1
    mov     x1, x25
    adrp    x2, html_attr_buf
    add     x2, x2, :lo12:html_attr_buf
    add     x2, x2, w1, uxtw
    str     w1, [sp, #72]
    bl      html_entity
    cbz     w1, 3f                  // nao entidade: '&' literal
    mov     w3, w1                  // consumidos apos '&'
    b       4f
3:  ldr     w1, [sp, #72]
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    mov     w2, #'&'
    strb    w2, [x0, x1]
    add     w1, w1, #1
    add     x24, x24, #1
    b       1b
4:  // aqui w1=consumidos+bytes, escrito antigo em [sp,72]
    ldr     w2, [sp, #72]
    add     x24, x24, #1
    add     x24, x24, w3, uxtw
    add     w1, w2, w0
    b       1b
2:  adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    strb    w2, [x0, x1]
    add     w1, w1, #1
    add     x24, x24, #1
    b       1b
9:  adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    strb    wzr, [x0, x1]
    mov     w0, #1
    b       html_attr_ret
html_attr_no:
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    strb    wzr, [x0]
    mov     w0, #0
html_attr_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// html_parse_dim: x0=str w1=disponivel -> w0=px ou -1
html_parse_dim:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
1:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    2f
    add     x19, x19, #1
    b       1b
2:  mov     x0, x19
    bl      html_parse_uint
    cbz     w1, 9f
    add     x19, x19, w1, uxtw
    // fracao .NN ignorada (trunca)
    ldrb    w1, [x19]
    cmp     w1, #'.'
    b.ne    3f
    add     x19, x19, #1
4:  ldrb    w1, [x19]
    cmp     w1, #'0'
    b.lt    3f
    cmp     w1, #'9'
    b.gt    3f
    add     x19, x19, #1
    b       4b
3:  ldrb    w1, [x19]
    cmp     w1, #'%'
    b.ne    5f
    mul     w0, w0, w20
    mov     w1, #100
    udiv    w0, w0, w1
    b       8f
5:  cmp     w1, #'p'
    b.ne    6f
    ldrb    w1, [x19, #1]
    cmp     w1, #'t'
    b.ne    8f
    mov     w1, #4                  // pt -> px aprox 4/3
    mul     w0, w0, w1
    mov     w1, #3
    udiv    w0, w0, w1
    b       8f
6:  cmp     w1, #'e'
    b.ne    8f
    mov     w1, #16                 // em/rem
    mul     w0, w0, w1
8:  b       7f
9:  mov     w0, #-1
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_parse_align: x0=str -> w0=0/1/2 ou -1
html_parse_align:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x1, html_str_center
    add     x1, x1, :lo12:html_str_center
    bl      html_prefix_ci
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, html_str_right
    add     x1, x1, :lo12:html_str_right
    bl      html_prefix_ci
    cbnz    w0, 2f
    mov     x0, x19
    adrp    x1, html_str_left
    add     x1, x1, :lo12:html_str_left
    bl      html_prefix_ci
    cbnz    w0, 3f
    mov     x0, x19
    adrp    x1, html_str_justify
    add     x1, x1, :lo12:html_str_justify
    bl      html_prefix_ci
    cbnz    w0, 3f
    mov     w0, #-1
    b       9f
1:  mov     w0, #1
    b       9f
2:  mov     w0, #2
    b       9f
3:  mov     w0, #0
9:  ldp     x19, x30, [sp], #16
    ret

// html_resolve_url: x0=url x1=dst w2=max
// Relativo junta a html_base_buf (se houver); absoluto,
// esquema:, #ancora e //host ficam como estao (// ganha
// o esquema da base ou http:).
html_resolve_url:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    // tem esquema? [a-z][a-z0-9+.-]*:
    ldrb    w0, [x19]
    bl      html_lower
    cmp     w0, #'a'
    b.lt    1f
    cmp     w0, #'z'
    b.gt    1f
    mov     w22, #1
2:  ldrb    w0, [x19, x22]
    cbz     w0, 1f
    cmp     w0, #':'
    b.eq    html_res_copy
    cmp     w0, #'/'
    b.eq    1f
    cmp     w0, #'?'
    b.eq    1f
    cmp     w0, #'#'
    b.eq    1f
    add     w22, w22, #1
    cmp     w22, #32
    b.lt    2b
1:  ldrb    w0, [x19]
    cmp     w0, #'#'
    b.eq    html_res_copy
    adrp    x0, html_base_buf
    add     x0, x0, :lo12:html_base_buf
    ldrb    w0, [x0]
    cbz     w0, html_res_copy
    // //host: esquema da base + resto
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    3f
    ldrb    w0, [x19, #1]
    cmp     w0, #'/'
    b.ne    3f
    adrp    x0, html_base_buf
    add     x0, x0, :lo12:html_base_buf
    mov     w22, #0
4:  ldrb    w1, [x0, x22]
    cbz     w1, html_res_copy
    cmp     w1, #':'
    b.eq    5f
    add     w22, w22, #1
    cmp     w22, #16
    b.lt    4b
    b       html_res_copy
5:  add     w22, w22, #1            // inclui ':'
    mov     w1, #0
6:  cmp     w1, w22
    b.ge    7f
    cmp     w1, w21
    b.ge    9f
    adrp    x0, html_base_buf
    add     x0, x0, :lo12:html_base_buf
    ldrb    w2, [x0, x1]
    strb    w2, [x20, x1]
    add     w1, w1, #1
    b       6b
7:  mov     x0, x20
    add     x0, x0, w1, uxtw
    mov     x1, x19
    sub     w2, w21, w1
    bl      html_strcpy
    b       html_res_ret
3:  // relativo: base ate ultima '/' (ou raiz se url comeca /)
    adrp    x22, html_base_buf
    add     x22, x22, :lo12:html_base_buf
    mov     x0, x22
    bl      html_strlen
    mov     w1, w0                  // len base
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    4f
    // raiz: esquema://host da base
    mov     w2, #0
    mov     w3, #0                  // barras vistas
5:  cmp     w2, w1
    b.ge    6f
    ldrb    w0, [x22, x2]
    cmp     w0, #'/'
    b.ne    7f
    add     w3, w3, #1
    cmp     w3, #3
    b.eq    6f
7:  add     w2, w2, #1
    b       5b
6:  mov     w1, w2                  // prefixo a copiar
    b       8f
4:  // ate ultima '/' inclusive
    mov     w2, w1
5:  cbz     w2, 6f
    sub     w2, w2, #1
    ldrb    w0, [x22, x2]
    cmp     w0, #'/'
    b.ne    5b
    add     w1, w2, #1
    b       8f
6:  mov     w1, #0
8:  mov     w2, #0
1:  cmp     w2, w1
    b.ge    2f
    sub     w0, w21, #1
    cmp     w2, w0
    b.ge    9f
    ldrb    w0, [x22, x2]
    strb    w0, [x20, x2]
    add     w2, w2, #1
    b       1b
2:  add     x0, x20, w2, uxtw
    mov     x1, x19
    sub     w2, w21, w2
    bl      html_strcpy
    b       html_res_ret
html_res_copy:
    mov     x0, x20
    mov     x1, x19
    mov     w2, w21
    bl      html_strcpy
9:  sub     w0, w21, #1
    strb    wzr, [x20, x0]
html_res_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

html_set_base:
    adrp    x1, html_base_buf
    add     x1, x1, :lo12:html_base_buf
    mov     x2, x0
    mov     x0, x1
    mov     x1, x2
    mov     w2, #256
    b       html_strcpy

// ---------- estado/pilha de estilos ----------
// entrada 40B: tag@0 estilo@4 tamanho@5 alinh@6 cor@8
// fundo@12 link@16 recuo@20 aux@24 (contador ol/tipo lista)
html_cur_defaults:
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    str     wzr, [x0]
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, h_align
    add     x0, x0, :lo12:h_align
    str     wzr, [x0]
    adrp    x0, h_color
    add     x0, x0, :lo12:h_color
    movz    w1, #12859
    movk    w1, #23, lsl #16
    str     w1, [x0]
    adrp    x0, h_bg
    add     x0, x0, :lo12:h_bg
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, h_link
    add     x0, x0, :lo12:h_link
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, h_indent
    add     x0, x0, :lo12:h_indent
    str     wzr, [x0]
    ret

// html_push: w0=tag (estado atual ja modificado pelo chamador
// ANTES? nao: empilha copia do atual e devolve ptr da entrada
// para o chamador ajustar entrada+atual em conjunto via
// html_apply_current). Convencao simples: chamador modifica
// h_* primeiro, depois html_push(tag) guarda esse estado.
html_push:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      hcss_push_pending       // slot CSS do nivel atual
    mov     w0, w19
    adrp    x1, h_stack_n
    add     x1, x1, :lo12:h_stack_n
    ldr     w2, [x1]
    cmp     w2, #HTML_STACK_MAX
    b.ge    9f
    adrp    x3, h_stack
    add     x3, x3, :lo12:h_stack
    mov     w4, #40
    mul     w4, w2, w4
    add     x3, x3, w4, uxtw
    str     w0, [x3]
    adrp    x4, h_style
    add     x4, x4, :lo12:h_style
    ldr     w4, [x4]
    strb    w4, [x3, #4]
    adrp    x4, h_size
    add     x4, x4, :lo12:h_size
    ldr     w4, [x4]
    strb    w4, [x3, #5]
    adrp    x4, h_align
    add     x4, x4, :lo12:h_align
    ldr     w4, [x4]
    strb    w4, [x3, #6]
    adrp    x4, h_color
    add     x4, x4, :lo12:h_color
    ldr     w4, [x4]
    str     w4, [x3, #8]
    adrp    x4, h_bg
    add     x4, x4, :lo12:h_bg
    ldr     w4, [x4]
    str     w4, [x3, #12]
    adrp    x4, h_link
    add     x4, x4, :lo12:h_link
    ldr     w4, [x3, #16]
    adrp    x4, h_link
    add     x4, x4, :lo12:h_link
    ldr     w4, [x4]
    str     w4, [x3, #16]
    adrp    x4, h_indent
    add     x4, x4, :lo12:h_indent
    ldr     w4, [x4]
    str     w4, [x3, #20]
    str     wzr, [x3, #24]
    add     w2, w2, #1
    str     w2, [x1]
    mov     x0, x3
    ldp     x19, x30, [sp], #16
    ret
9:  mov     x0, #0
    ldp     x19, x30, [sp], #16
    ret

// html_restore_top: h_* = topo da pilha ou omissoes
html_restore_top:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, h_stack_n
    add     x0, x0, :lo12:h_stack_n
    ldr     w0, [x0]
    cbz     w0, 1f
    sub     w0, w0, #1
    adrp    x1, h_stack
    add     x1, x1, :lo12:h_stack
    mov     w2, #40
    mul     w2, w0, w2
    add     x1, x1, w2, uxtw
    ldrb    w2, [x1, #4]
    adrp    x3, h_style
    add     x3, x3, :lo12:h_style
    str     w2, [x3]
    ldrb    w2, [x1, #5]
    adrp    x3, h_size
    add     x3, x3, :lo12:h_size
    str     w2, [x3]
    ldrb    w2, [x1, #6]
    adrp    x3, h_align
    add     x3, x3, :lo12:h_align
    str     w2, [x3]
    ldr     w2, [x1, #8]
    adrp    x3, h_color
    add     x3, x3, :lo12:h_color
    str     w2, [x3]
    ldr     w2, [x1, #12]
    adrp    x3, h_bg
    add     x3, x3, :lo12:h_bg
    str     w2, [x3]
    ldr     w2, [x1, #16]
    adrp    x3, h_link
    add     x3, x3, :lo12:h_link
    str     w2, [x3]
    ldr     w2, [x1, #20]
    adrp    x3, h_indent
    add     x3, x3, :lo12:h_indent
    str     w2, [x3]
    b       9f
1:  bl      html_cur_defaults
9:  ldp     x29, x30, [sp], #16
    ret

// html_pop_tag: w0=tag; desempilha ate essa tag (inclusive)
// se existir; senao nao faz nada. Devolve w0=1 se desempilhou.
html_pop_tag:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, h_stack_n
    add     x0, x0, :lo12:h_stack_n
    ldr     w20, [x0]
1:  cbz     w20, 8f
    sub     w20, w20, #1
    adrp    x1, h_stack
    add     x1, x1, :lo12:h_stack
    mov     w2, #40
    mul     w2, w20, w2
    ldr     w2, [x1, x2]
    cmp     w2, w19
    b.ne    1b
    // achou em w20: pilha fica com w20 entradas
    adrp    x0, h_stack_n
    add     x0, x0, :lo12:h_stack_n
    str     w20, [x0]
    bl      html_restore_top
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_stack_has: w0=tag -> w0=1 se na pilha
html_stack_has:
    adrp    x1, h_stack_n
    add     x1, x1, :lo12:h_stack_n
    ldr     w1, [x1]
    adrp    x2, h_stack
    add     x2, x2, :lo12:h_stack
1:  cbz     w1, 8f
    sub     w1, w1, #1
    mov     w3, #40
    mul     w3, w1, w3
    ldr     w3, [x2, x3]
    cmp     w3, w0
    b.ne    1b
    mov     w0, #1
    ret
8:  mov     w0, #0
    ret

// html_reset_line_ctx: linha nova no recuo atual
html_reset_line_ctx:
    adrp    x0, h_doc_x
    add     x0, x0, :lo12:h_doc_x
    ldr     w0, [x0]
    adrp    x1, h_indent
    add     x1, x1, :lo12:h_indent
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, h_line_x0
    add     x1, x1, :lo12:h_line_x0
    str     w0, [x1]
    adrp    x1, h_wrap_x0
    add     x1, x1, :lo12:h_wrap_x0
    str     w0, [x1]
    ret

// html_avail_w: -> w0 largura util da linha atual
html_avail_w:
    adrp    x0, h_in_cell
    add     x0, x0, :lo12:h_in_cell
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, h_cell_x
    add     x0, x0, :lo12:h_cell_x
    ldr     w0, [x0]
    adrp    x1, h_cell_w
    add     x1, x1, :lo12:h_cell_w
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #6
    adrp    x1, h_line_x0
    add     x1, x1, :lo12:h_line_x0
    ldr     w1, [x1]
    sub     w0, w0, w1
    ret
1:  adrp    x0, h_doc_x
    add     x0, x0, :lo12:h_doc_x
    ldr     w0, [x0]
    adrp    x1, h_doc_w
    add     x1, x1, :lo12:h_doc_w
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, h_line_x0
    add     x1, x1, :lo12:h_line_x0
    ldr     w1, [x1]
    sub     w0, w0, w1
    ret

// html_screen_y: w0=y documento -> w0=y ecra
html_screen_y:
    adrp    x1, h_doc_y
    add     x1, x1, :lo12:h_doc_y
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, h_scroll
    add     x1, x1, :lo12:h_scroll
    ldr     w1, [x1]
    sub     w0, w0, w1
    ret

// html_visible_y: w0=y ecra w1=h -> w0=1 se vale desenhar
html_visible_y:
    adrp    x2, h_draw
    add     x2, x2, :lo12:h_draw
    ldr     w2, [x2]
    cbz     w2, 8f
    add     w2, w0, w1
    adrp    x3, h_doc_y
    add     x3, x3, :lo12:h_doc_y
    ldr     w3, [x3]
    sub     w3, w3, #64
    cmp     w2, w3
    b.lt    8f
    adrp    x3, html_view_h
    add     x3, x3, :lo12:html_view_h
    ldr     w3, [x3]
    cbz     w3, 7f
    adrp    x4, h_doc_y
    add     x4, x4, :lo12:h_doc_y
    ldr     w4, [x4]
    add     w3, w3, w4
    add     w3, w3, #64
    cmp     w0, w3
    b.gt    8f
7:  mov     w0, #1
    ret
8:  mov     w0, #0
    ret

// ---------- linha de tokens ----------
// token 128B: texto[72]@0 len@72 largura@76 estilo@80
// tamanho@81 cor@84 fundo@88 link@92 espaco_antes@96
html_flush_line:
    // w0=forcar (linha vazia avanca)
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // forcar
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    ldr     w20, [x0]
    cbnz    w20, 1f
    cbz     w19, html_flush_ret
    bl      h_eff_size              // zoom de texto
    mov     w0, w1
    bl      html_line_height
    adrp    x1, h_cur_y
    add     x1, x1, :lo12:h_cur_y
    ldr     w2, [x1]
    add     w2, w2, w0
    str     w2, [x1]
    b       html_flush_ret
1:  adrp    x0, h_line_h
    add     x0, x0, :lo12:h_line_h
    ldr     w21, [x0]               // altura linha
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w22, [x0]               // y documento
    mov     w0, w22
    bl      html_screen_y
    mov     w23, w0                 // y ecra
    // x inicial conforme alinhamento
    adrp    x0, h_line_x0
    add     x0, x0, :lo12:h_line_x0
    ldr     w24, [x0]
    bl      html_avail_w
    mov     w25, w0                 // disponivel
    adrp    x0, h_line_w
    add     x0, x0, :lo12:h_line_w
    ldr     w0, [x0]
    sub     w0, w25, w0             // sobra
    cmp     w0, #0
    b.ge    2f
    mov     w0, #0
2:  adrp    x1, h_line_align
    add     x1, x1, :lo12:h_line_align
    ldr     w1, [x1]
    cmp     w1, #1
    b.ne    3f
    lsr     w0, w0, #1
    add     w24, w24, w0
    b       4f
3:  cmp     w1, #2
    b.ne    4f
    add     w24, w24, w0
4:  // barra de citacao
    adrp    x0, h_quote_depth
    add     x0, x0, :lo12:h_quote_depth
    ldr     w0, [x0]
    cbz     w0, 5f
    mov     w0, w23
    mov     w1, w21
    bl      html_visible_y
    cbz     w0, 5f
    adrp    x0, h_doc_x
    add     x0, x0, :lo12:h_doc_x
    ldr     w0, [x0]
    adrp    x1, h_indent
    add     x1, x1, :lo12:h_indent
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #14
    mov     w1, w23
    mov     w2, #3
    mov     w3, w21
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
5:  bl      html_find_scan_line     // conta/marca ocorrencias
    mov     w26, #0                 // i token
    str     w24, [sp, #72]          // x cursor
html_flush_tok:
    cmp     w26, w20
    b.ge    html_flush_done
    adrp    x19, h_tokens
    add     x19, x19, :lo12:h_tokens
    lsl     w0, w26, #7             // 128B
    add     x19, x19, w0, uxtw
    ldr     w0, [x19, #96]          // espaco antes
    ldr     w1, [sp, #72]
    add     w1, w1, w0
    str     w1, [sp, #72]
    // fundo do token
    ldr     w0, [x19, #88]
    cmp     w0, #0
    b.lt    1f
    mov     w0, w23
    mov     w1, w21
    bl      html_visible_y
    cbz     w0, 1f
    ldr     w0, [sp, #72]
    mov     w1, w23
    ldr     w2, [x19, #76]
    mov     w3, w21
    ldr     w4, [x19, #88]
    bl      fill_rect
1:  // destaque do localizar (ambar atras do token)
    ldr     w0, [x19, #104]
    cbz     w0, 11f
    mov     w0, w23
    mov     w1, w21
    bl      html_visible_y
    cbz     w0, 11f
    ldr     w0, [sp, #72]
    mov     w1, w23
    ldr     w2, [x19, #76]
    mov     w3, w21
    movz    w4, #57482
    movk    w4, #255, lsl #16
    bl      fill_rect
11: // caixa de controlo de formulario (fundo/borda/cursor)
    ldr     w0, [x19, #100]
    cmp     w0, #0
    b.lt    12f
    ldr     w1, [sp, #72]
    mov     w2, w23
    ldr     w3, [x19, #76]
    mov     w4, w21
    bl      html_ctrl_draw_box
12: // texto (base alinhada em baixo da linha)
    ldrb    w0, [x19, #81]
    bl      html_font_height
    sub     w1, w21, w0
    lsr     w1, w1, #1
    add     w1, w23, w1             // y texto
    str     w1, [sp, #76]
    mov     w0, w1
    ldrb    w1, [x19, #81]
    str     w0, [sp, #76]
    mov     w0, w23
    mov     w1, w21
    bl      html_visible_y
    cbz     w0, 2f
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    mov     x2, x19
    ldr     w3, [x19, #84]
    ldrb    w4, [x19, #81]
    ldrb    w5, [x19, #80]
    bl      html_draw_text
    // sublinhado / riscado
    ldrb    w0, [x19, #80]
    tst     w0, #HTML_ST_UNDER
    b.eq    3f
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldrb    w2, [x19, #81]
    str     w0, [sp, #72]
    mov     w0, w2
    bl      html_font_height
    sub     w0, w0, #2
    add     w1, w1, w0
    ldr     w0, [sp, #72]
    ldr     w2, [x19, #76]
    mov     w3, #1
    ldr     w4, [x19, #84]
    bl      fill_rect
3:  ldrb    w0, [x19, #80]
    tst     w0, #HTML_ST_STRIKE
    b.eq    2f
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldrb    w2, [x19, #81]
    mov     w0, w2
    str     w1, [sp, #76]
    bl      html_font_height
    lsr     w0, w0, #1
    ldr     w1, [sp, #76]
    add     w1, w1, w0
    ldr     w0, [sp, #72]
    ldr     w2, [x19, #76]
    mov     w3, #1
    ldr     w4, [x19, #84]
    bl      fill_rect
2:  // caixa de controlo (uniao, p/ clique)
    ldr     w0, [x19, #100]
    cmp     w0, #0
    b.lt    21f
    ldr     w1, [sp, #72]
    mov     w2, w23
    ldr     w3, [x19, #76]
    mov     w4, w21
    bl      html_ctrl_record_box
21: // caixa de link (uniao)
    ldr     w0, [x19, #92]
    cmp     w0, #0
    b.lt    4f
    adrp    x1, html_links
    add     x1, x1, :lo12:html_links
    mov     w2, #224
    mul     w2, w0, w2
    add     x1, x1, w2, uxtw
    ldr     w2, [x1, #192]          // x caixa (-1 vazio)
    cmp     w2, #0
    b.ge    5f
    ldr     w2, [sp, #72]
    str     w2, [x1, #192]
    str     w23, [x1, #196]
    ldr     w2, [x19, #76]
    str     w2, [x1, #200]
    str     w21, [x1, #204]
    b       4f
5:  // unir: x=min, y=min, x2=max, y2=max
    ldr     w2, [x1, #192]
    ldr     w3, [sp, #72]
    cmp     w3, w2
    b.ge    6f
    str     w3, [x1, #192]
    mov     w2, w3
6:  ldr     w3, [x1, #196]
    cmp     w23, w3
    b.ge    7f
    str     w23, [x1, #196]
    mov     w3, w23
7:  ldr     w4, [x1, #200]
    add     w4, w4, w2              // x2 atual (aprox c/ x novo)
    ldr     w5, [sp, #72]
    ldr     w6, [x19, #76]
    add     w5, w5, w6
    cmp     w5, w4
    b.le    8f
    mov     w4, w5
8:  sub     w4, w4, w2
    str     w4, [x1, #200]
    ldr     w4, [x1, #204]
    add     w4, w4, w3
    add     w5, w23, w21
    cmp     w5, w4
    b.le    9f
    mov     w4, w5
9:  sub     w4, w4, w3
    str     w4, [x1, #204]
4:  ldr     w0, [sp, #72]
    ldr     w1, [x19, #76]
    add     w0, w0, w1
    str     w0, [sp, #72]
    add     w26, w26, #1
    b       html_flush_tok
html_flush_done:
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w1, [x0]
    add     w1, w1, w21
    str     w1, [x0]
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    str     wzr, [x0]
    adrp    x0, h_line_w
    add     x0, x0, :lo12:h_line_w
    str     wzr, [x0]
    adrp    x0, h_line_h
    add     x0, x0, :lo12:h_line_h
    str     wzr, [x0]
    // linhas seguintes no recuo de continuacao
    adrp    x0, h_wrap_x0
    add     x0, x0, :lo12:h_wrap_x0
    ldr     w0, [x0]
    adrp    x1, h_line_x0
    add     x1, x1, :lo12:h_line_x0
    str     w0, [x1]
    adrp    x0, h_pending_space
    add     x0, x0, :lo12:h_pending_space
    str     wzr, [x0]
html_flush_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// html_block_break: w0=folga px apos o bloco
html_block_break:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, html_zoom_pct
    add     x0, x0, :lo12:html_zoom_pct      // folga escala com zoom
    ldr     w0, [x0]
    mul     w19, w19, w0
    mov     w0, #100
    udiv    w19, w19, w0
    mov     w0, #0
    bl      html_flush_line
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    cbz     w0, 9f                  // topo: sem folga
    adrp    x0, h_gap_done
    add     x0, x0, :lo12:h_gap_done
    ldr     w1, [x0]
    cmp     w1, w19
    b.ge    9f
    sub     w2, w19, w1
    str     w19, [x0]
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w1, [x0]
    add     w1, w1, w2
    str     w1, [x0]
9:  bl      html_reset_line_ctx
    adrp    x0, h_pending_space
    add     x0, x0, :lo12:h_pending_space
    str     wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

// html_add_token: x0=texto w1=len w2=espaco_antes(0/1)
// w3=largura forcada (-1 medir). Parte palavras longas.
html_add_token:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    cbz     w20, html_tok_ret
    adrp    x0, h_gap_done
    add     x0, x0, :lo12:h_gap_done
    str     wzr, [x0]
html_tok_loop:
    // medir (ou largura forcada so no primeiro pedaco)
    cmp     w22, #0
    b.ge    1f
    mov     x0, x19
    bl      h_eff_size              // w1=tamanho (zoom)
    adrp    x2, h_style
    add     x2, x2, :lo12:h_style
    ldr     w2, [x2]
    and     w2, w2, #HTML_ST_BOLD
    bl      html_text_width
    mov     w23, w0                 // largura palavra
    b       2f
1:  mov     w23, w22
    mov     w22, #-1
2:  // espaco antes (so se linha nao vazia)
    mov     w24, #0
    cbz     w21, 3f
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    ldr     w0, [x0]
    cbz     w0, 3f
    bl      h_eff_size              // zoom de texto
    mov     w0, w1
    cmp     w0, #0
    b.eq    4f
    cmp     w0, #2
    b.eq    5f
    mov     w24, #5
    b       3f
4:  mov     w24, #4
    b       3f
5:  mov     w24, #7
3:  bl      html_avail_w
    mov     w25, w0
    adrp    x0, h_line_w
    add     x0, x0, :lo12:h_line_w
    ldr     w0, [x0]
    add     w1, w0, w24
    add     w1, w1, w23
    cmp     w1, w25
    b.le    html_tok_fit
    // nao cabe: quebrar linha se tiver conteudo
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    ldr     w0, [x0]
    cbz     w0, html_tok_split
    mov     w0, #0
    bl      html_flush_line
    mov     w21, #0
    b       html_tok_loop
html_tok_split:
    // palavra maior que a linha: partir por carateres
    cmp     w23, w25
    b.le    html_tok_fit
    // maior prefixo que cabe (pelo menos 1 carater)
    mov     w26, #0                 // bytes prefixo
    mov     x0, x19
    adrp    x1, h_tok_scratch
    add     x1, x1, :lo12:h_tok_scratch
1:  cmp     w26, w20
    b.ge    2f
    add     x2, x19, w26, uxtw
    add     x3, x2, #8
    mov     x0, x2
    mov     x1, x3
    str     w26, [sp, #72]
    bl      html_utf8_decode
    ldr     w26, [sp, #72]
    add     w26, w26, w1
    // copiar prefixo p/ scratch e medir
    mov     w0, #0
3:  cmp     w0, w26
    b.ge    4f
    ldrb    w1, [x19, x0]
    adrp    x2, h_tok_scratch
    add     x2, x2, :lo12:h_tok_scratch
    strb    w1, [x2, x0]
    add     w0, w0, #1
    b       3b
4:  adrp    x2, h_tok_scratch
    add     x2, x2, :lo12:h_tok_scratch
    strb    wzr, [x2, x26]
    mov     x0, x2
    bl      h_eff_size
    adrp    x2, h_style
    add     x2, x2, :lo12:h_style
    ldr     w2, [x2]
    and     w2, w2, #HTML_ST_BOLD
    bl      html_text_width
    cmp     w0, w25
    b.le    1b
    // passou: recuar um carater (se possivel)
    // encontrar inicio do ultimo carater
    sub     w26, w26, #1
5:  cbz     w26, 2f
    ldrb    w0, [x19, x26]
    and     w0, w0, #0xC0
    cmp     w0, #0x80
    b.ne    2f
    sub     w26, w26, #1
    b       5b
2:  cbz     w26, html_tok_fit       // 1 carater enorme: aceita
    cmp     w26, w20
    b.ge    html_tok_fit
    // emitir prefixo como token e continuar com o resto
    mov     w0, #0
3:  cmp     w0, w26
    b.ge    4f
    ldrb    w1, [x19, x0]
    adrp    x2, h_tok_scratch
    add     x2, x2, :lo12:h_tok_scratch
    strb    w1, [x2, x0]
    add     w0, w0, #1
    b       3b
4:  adrp    x2, h_tok_scratch
    add     x2, x2, :lo12:h_tok_scratch
    strb    wzr, [x2, x26]
    // guardar resto
    add     x19, x19, w26, uxtw
    sub     w20, w20, w26
    str     x19, [sp, #72]
    str     w20, [sp, #76]
    adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     w1, w26
    mov     w2, w21
    mov     w3, #-1
    bl      html_add_token
    ldr     x19, [sp, #72]
    ldr     w20, [sp, #76]
    mov     w21, #0
    mov     w0, #0
    bl      html_flush_line
    b       html_tok_loop
html_tok_fit:
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    ldr     w26, [x0]
    cmp     w26, #HTML_MAX_TOKENS
    b.lt    1f
    mov     w0, #0
    bl      html_flush_line
    mov     w26, #0
    mov     w24, #0
1:  adrp    x0, h_tokens
    add     x0, x0, :lo12:h_tokens
    lsl     w1, w26, #7
    add     x0, x0, w1, uxtw        // token
    mov     w1, #0
2:  cmp     w1, w20
    b.ge    3f
    cmp     w1, #71
    b.ge    3f
    ldrb    w2, [x19, x1]
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       2b
3:  strb    wzr, [x0, x1]
    str     w20, [x0, #72]
    str     w23, [x0, #76]
    adrp    x1, h_style
    add     x1, x1, :lo12:h_style
    ldr     w1, [x1]
    strb    w1, [x0, #80]
    bl      h_eff_size
    strb    w1, [x0, #81]
    adrp    x1, h_color
    add     x1, x1, :lo12:h_color
    ldr     w1, [x1]
    str     w1, [x0, #84]
    adrp    x1, h_bg
    add     x1, x1, :lo12:h_bg
    ldr     w1, [x1]
    // code inline: fundo claro se sem fundo proprio
    adrp    x2, h_style
    add     x2, x2, :lo12:h_style
    ldr     w2, [x2]
    tst     w2, #HTML_ST_CODE
    b.eq    4f
    cmp     w1, #0
    b.ge    4f
    movz    w1, #59094
    movk    w1, #237, lsl #16
4:  str     w1, [x0, #88]
    adrp    x1, h_link
    add     x1, x1, :lo12:h_link
    ldr     w1, [x1]
    str     w1, [x0, #92]
    str     w24, [x0, #96]
    adrp    x1, h_pending_control
    add     x1, x1, :lo12:h_pending_control
    ldr     w1, [x1]
    str     w1, [x0, #100]          // controlo de formulario
    str     wzr, [x0, #104]         // destaque localizar
    // linha: largura/altura/alinhamento
    adrp    x0, h_line_w
    add     x0, x0, :lo12:h_line_w
    ldr     w1, [x0]
    add     w1, w1, w24
    add     w1, w1, w23
    str     w1, [x0]
    bl      h_eff_size              // zoom de texto
    mov     w0, w1
    bl      html_line_height
    adrp    x1, h_line_h
    add     x1, x1, :lo12:h_line_h
    ldr     w2, [x1]
    cmp     w0, w2
    b.le    5f
    str     w0, [x1]
5:  cbz     w26, 6f
    b       7f
6:  adrp    x0, h_align
    add     x0, x0, :lo12:h_align
    ldr     w0, [x0]
    adrp    x1, h_line_align
    add     x1, x1, :lo12:h_line_align
    str     w0, [x1]
7:  add     w26, w26, #1
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    str     w26, [x0]
    adrp    x0, h_pending_space
    add     x0, x0, :lo12:h_pending_space
    str     wzr, [x0]
html_tok_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// html_flush_word: emite h_word_buf como token
html_flush_word:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, h_word_len
    add     x0, x0, :lo12:h_word_len
    ldr     w1, [x0]
    cbz     w1, 9f
    adrp    x0, h_word_buf
    add     x0, x0, :lo12:h_word_buf
    strb    wzr, [x0, x1]
    adrp    x2, h_pending_space
    add     x2, x2, :lo12:h_pending_space
    ldr     w2, [x2]
    mov     w3, #-1
    bl      html_add_token
    adrp    x0, h_word_len
    add     x0, x0, :lo12:h_word_len
    str     wzr, [x0]
9:  ldp     x29, x30, [sp], #16
    ret

// html_word_put: x0=bytes w1=len (acrescenta a palavra;
// parte em tokens se encher)
html_word_put:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, h_word_len
    add     x0, x0, :lo12:h_word_len
    ldr     w1, [x0]
    add     w2, w1, w20
    cmp     w2, #150
    b.lt    1f
    bl      html_flush_word
    mov     w1, #0
1:  adrp    x0, h_word_buf
    add     x0, x0, :lo12:h_word_buf
    add     x0, x0, w1, uxtw
    mov     w2, #0
2:  cmp     w2, w20
    b.ge    3f
    ldrb    w3, [x19, x2]
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       2b
3:  add     w1, w1, w20
    adrp    x0, h_word_len
    add     x0, x0, :lo12:h_word_len
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_add_text: x0=ptr x1=fim (texto entre tags)
// Colapsa espacos (exceto pre), descodifica entidades.
html_add_text:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    // titulo: capturar
    adrp    x0, h_in_title
    add     x0, x0, :lo12:h_in_title
    ldr     w0, [x0]
    cbz     w0, html_text_loop
1:  cmp     x19, x20
    b.ge    html_text_ret
    ldrb    w0, [x19]
    cmp     w0, #'&'
    b.ne    2f
    add     x0, x19, #1
    mov     x1, x20
    adrp    x2, h_ent_buf
    add     x2, x2, :lo12:h_ent_buf
    bl      html_entity
    cbz     w1, 2f
    add     x19, x19, #1
    add     x19, x19, w1, uxtw
    mov     w21, w0
    adrp    x22, h_ent_buf
    add     x22, x22, :lo12:h_ent_buf
    b       3f
2:  mov     x0, x19
    mov     x1, x20
    bl      html_utf8_decode
    mov     w21, w1
    add     x19, x19, w1, uxtw
    // recodificar (normaliza Latin-1 cru p/ UTF-8)
    mov     x1, x22
    adrp    x22, h_ent_buf
    add     x22, x22, :lo12:h_ent_buf
    mov     x1, x22
    bl      html_utf8_encode
    mov     w21, w0
3:  mov     w0, #0
4:  cmp     w0, w21
    b.ge    1b
    adrp    x1, html_title_len
    add     x1, x1, :lo12:html_title_len
    ldr     w2, [x1]
    cmp     w2, #150
    b.ge    1b
    ldrb    w3, [x22, x0]
    adrp    x4, html_title_buf
    add     x4, x4, :lo12:html_title_buf
    strb    w3, [x4, x2]
    add     w2, w2, #1
    str     w2, [x1]
    strb    wzr, [x4, x2]
    add     w0, w0, #1
    b       4b
html_text_loop:
    cmp     x19, x20
    b.ge    html_text_ret
    ldrb    w0, [x19]
    cmp     w0, #'&'
    b.ne    html_text_char
    add     x0, x19, #1
    mov     x1, x20
    adrp    x2, h_ent_buf
    add     x2, x2, :lo12:h_ent_buf
    bl      html_entity
    cbz     w1, html_text_char
    add     x19, x19, #1
    add     x19, x19, w1, uxtw
    // entidade pode ser espaco (nbsp vira espaco)
    adrp    x22, h_ent_buf
    add     x22, x22, :lo12:h_ent_buf
    ldrb    w2, [x22]
    cmp     w2, #' '
    b.ne    1f
    cmp     w0, #1
    b.ne    1f
    b       html_text_space
1:  mov     w1, w0
    mov     x0, x22
    bl      html_word_put
    b       html_text_loop
html_text_char:
    mov     x0, x19
    mov     x1, x20
    bl      html_utf8_decode        // w0=cp w1=bytes
    add     x19, x19, w1, uxtw
    cmp     w0, #10
    b.eq    html_text_newline
    cmp     w0, #13
    b.eq    html_text_loop
    cmp     w0, #' '
    b.eq    html_text_space
    cmp     w0, #9
    b.eq    html_text_space
    cmp     w0, #12
    b.eq    html_text_space
    cmp     w0, #0xA0
    b.eq    html_text_space
    adrp    x22, h_ent_buf
    add     x22, x22, :lo12:h_ent_buf
    mov     x1, x22
    bl      html_utf8_encode
    mov     x1, x22
    mov     w21, w0
    mov     x0, x22
    mov     w1, w21
    bl      html_word_put
    b       html_text_loop
html_text_newline:
    adrp    x0, h_pre_depth
    add     x0, x0, :lo12:h_pre_depth
    ldr     w0, [x0]
    cbz     w0, html_text_space
    bl      html_flush_word
    mov     w0, #1
    bl      html_flush_line
    b       html_text_loop
html_text_space:
    adrp    x0, h_pre_depth
    add     x0, x0, :lo12:h_pre_depth
    ldr     w0, [x0]
    cbz     w0, 1f
    // pre: espacos viram token proprio (largura fixa)
    bl      html_flush_word
    adrp    x0, html_str_space
    add     x0, x0, :lo12:html_str_space
    mov     w1, #1
    mov     w2, #0
    mov     w3, #5
    bl      html_add_token
    b       html_text_loop
1:  bl      html_flush_word
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    ldr     w0, [x0]
    cbz     w0, html_text_loop       // inicio de linha: ignora
    adrp    x0, h_pending_space
    add     x0, x0, :lo12:h_pending_space
    mov     w1, #1
    str     w1, [x0]
    b       html_text_loop
html_text_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- atributos comuns / style="" ----------
// html_apply_style: x0=valor style; ajusta h_* (antes push)
// -> w0=1 se display:none/visibility:hidden
html_apply_style:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w26, #0                 // escondido
html_style_decl:
    // saltar espacos/';'
1:  ldrb    w0, [x19]
    cbz     w0, html_style_done
    cmp     w0, #' '
    b.eq    2f
    cmp     w0, #';'
    b.ne    3f
2:  add     x19, x19, #1
    b       1b
3:  mov     x20, x19                // nome inicio
4:  ldrb    w0, [x19]
    cbz     w0, html_style_done
    cmp     w0, #':'
    b.eq    5f
    cmp     w0, #';'
    b.eq    html_style_decl
    add     x19, x19, #1
    b       4b
5:  mov     x21, x19                // nome fim (excl)
    add     x19, x19, #1
6:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    7f
    add     x19, x19, #1
    b       6b
7:  mov     x22, x19                // valor inicio
8:  ldrb    w0, [x19]
    cbz     w0, 9f
    cmp     w0, #';'
    b.eq    9f
    add     x19, x19, #1
    b       8b
9:  mov     x23, x19                // valor fim
    // copiar nome minusculas p/ h_style_name, valor p/ buf
    adrp    x24, h_style_name
    add     x24, x24, :lo12:h_style_name
    mov     w0, #0
10: add     x1, x20, w0, uxtw
    cmp     x1, x21
    b.ge    11f
    cmp     w0, #30
    b.ge    11f
    ldrb    w1, [x1]
    cmp     w1, #' '
    b.eq    11f
    str     w0, [sp, #72]
    mov     w0, w1
    bl      html_lower
    ldr     w1, [sp, #72]
    strb    w0, [x24, x1]
    add     w0, w1, #1
    b       10b
11: strb    wzr, [x24, x0]
    adrp    x24, h_style_val
    add     x24, x24, :lo12:h_style_val
    mov     w0, #0
12: add     x1, x22, w0, uxtw
    cmp     x1, x23
    b.ge    13f
    cmp     w0, #120
    b.ge    13f
    ldrb    w1, [x1]
    strb    w1, [x24, x0]
    add     w0, w0, #1
    b       12b
13: strb    wzr, [x24, x0]
    // despachar por nome
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_color
    add     x1, x1, :lo12:html_css_color
    bl      html_streq_ci
    cbnz    w0, html_css_do_color
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_bg
    add     x1, x1, :lo12:html_css_bg
    bl      html_streq_ci
    cbnz    w0, html_css_do_bg
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_bg2
    add     x1, x1, :lo12:html_css_bg2
    bl      html_streq_ci
    cbnz    w0, html_css_do_bg
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_weight
    add     x1, x1, :lo12:html_css_weight
    bl      html_streq_ci
    cbnz    w0, html_css_do_weight
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_fstyle
    add     x1, x1, :lo12:html_css_fstyle
    bl      html_streq_ci
    cbnz    w0, html_css_do_fstyle
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_decor
    add     x1, x1, :lo12:html_css_decor
    bl      html_streq_ci
    cbnz    w0, html_css_do_decor
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_fsize
    add     x1, x1, :lo12:html_css_fsize
    bl      html_streq_ci
    cbnz    w0, html_css_do_fsize
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_align
    add     x1, x1, :lo12:html_css_align
    bl      html_streq_ci
    cbnz    w0, html_css_do_align
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_display
    add     x1, x1, :lo12:html_css_display
    bl      html_streq_ci
    cbnz    w0, html_css_do_display
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_vis
    add     x1, x1, :lo12:html_css_vis
    bl      html_streq_ci
    cbnz    w0, html_css_do_vis
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_ml
    add     x1, x1, :lo12:html_css_ml
    bl      html_streq_ci
    cbnz    w0, html_css_do_ml
    adrp    x0, h_style_name
    add     x0, x0, :lo12:h_style_name
    adrp    x1, html_css_pl
    add     x1, x1, :lo12:html_css_pl
    bl      html_streq_ci
    cbnz    w0, html_css_do_ml
    b       html_style_decl
html_css_do_color:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    bl      html_parse_color
    cbz     w1, html_style_decl
    adrp    x1, h_color
    add     x1, x1, :lo12:h_color
    str     w0, [x1]
    b       html_style_decl
html_css_do_bg:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    bl      html_parse_color
    cbz     w1, html_style_decl
    adrp    x1, h_bg
    add     x1, x1, :lo12:h_bg
    str     w0, [x1]
    b       html_style_decl
html_css_do_weight:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_bold
    add     x1, x1, :lo12:html_str_bold
    bl      html_prefix_ci
    cbnz    w0, 1f
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    bl      html_parse_uint
    cmp     w0, #600
    b.lt    html_style_decl
1:  adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
    b       html_style_decl
html_css_do_fstyle:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_italic
    add     x1, x1, :lo12:html_str_italic
    bl      html_prefix_ci
    cbnz    w0, 1f
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_oblique
    add     x1, x1, :lo12:html_str_oblique
    bl      html_prefix_ci
    cbz     w0, html_style_decl
1:  adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_ITALIC
    str     w1, [x0]
    b       html_style_decl
html_css_do_decor:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_underline
    add     x1, x1, :lo12:html_str_underline
    bl      html_prefix_ci
    cbz     w0, 1f
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_UNDER
    str     w1, [x0]
    b       html_style_decl
1:  adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_linethrough
    add     x1, x1, :lo12:html_str_linethrough
    bl      html_prefix_ci
    cbz     w0, html_style_decl
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_STRIKE
    str     w1, [x0]
    b       html_style_decl
html_css_do_fsize:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    mov     w1, #16
    bl      html_parse_dim
    cmp     w0, #0
    b.lt    1f
    cmp     w0, #13
    b.le    2f
    cmp     w0, #20
    b.le    3f
    mov     w0, #2
    b       4f
2:  mov     w0, #0
    b       4f
3:  mov     w0, #1
4:  adrp    x1, h_size
    add     x1, x1, :lo12:h_size
    str     w0, [x1]
    b       html_style_decl
1:  adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_small
    add     x1, x1, :lo12:html_str_small
    bl      html_prefix_ci
    cbz     w0, 5f
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    str     wzr, [x0]
    b       html_style_decl
5:  adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_large
    add     x1, x1, :lo12:html_str_large
    bl      html_prefix_ci
    cbz     w0, html_style_decl
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    mov     w1, #2
    str     w1, [x0]
    b       html_style_decl
html_css_do_align:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    bl      html_parse_align
    cmp     w0, #0
    b.lt    html_style_decl
    adrp    x1, h_align
    add     x1, x1, :lo12:h_align
    str     w0, [x1]
    b       html_style_decl
html_css_do_display:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_none
    add     x1, x1, :lo12:html_str_none
    bl      html_prefix_ci
    cbz     w0, html_style_decl
    mov     w26, #1
    b       html_style_decl
html_css_do_vis:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, html_str_hidden
    add     x1, x1, :lo12:html_str_hidden
    bl      html_prefix_ci
    cbz     w0, html_style_decl
    mov     w26, #1
    b       html_style_decl
html_css_do_ml:
    adrp    x0, h_style_val
    add     x0, x0, :lo12:h_style_val
    adrp    x1, h_doc_w
    add     x1, x1, :lo12:h_doc_w
    ldr     w1, [x1]
    bl      html_parse_dim
    cmp     w0, #0
    b.le    html_style_decl
    cmp     w0, #200
    b.le    1f
    mov     w0, #200
1:  adrp    x1, h_indent
    add     x1, x1, :lo12:h_indent
    ldr     w2, [x1]
    add     w2, w2, w0
    str     w2, [x1]
    b       html_style_decl
html_style_done:
    mov     w0, w26
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// html_apply_common_attrs: align/bgcolor/color/style da tag
// atual sobre h_* -> w0=1 se escondido (display:none etc)
html_apply_common_attrs:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #0
    adrp    x0, html_at_align
    add     x0, x0, :lo12:html_at_align
    bl      html_attr
    cbz     w0, 1f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_align
    cmp     w0, #0
    b.lt    1f
    adrp    x1, h_align
    add     x1, x1, :lo12:h_align
    str     w0, [x1]
1:  adrp    x0, html_at_bgcolor
    add     x0, x0, :lo12:html_at_bgcolor
    bl      html_attr
    cbz     w0, 2f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_color
    cbz     w1, 2f
    adrp    x1, h_bg
    add     x1, x1, :lo12:h_bg
    str     w0, [x1]
2:  adrp    x0, html_at_color
    add     x0, x0, :lo12:html_at_color
    bl      html_attr
    cbz     w0, 3f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_color
    cbz     w1, 3f
    adrp    x1, h_color
    add     x1, x1, :lo12:h_color
    str     w0, [x1]
3:  adrp    x0, html_at_hidden
    add     x0, x0, :lo12:html_at_hidden
    bl      html_attr
    cbz     w0, 4f
    mov     w19, #1
4:  adrp    x0, html_css_enabled
    add     x0, x0, :lo12:html_css_enabled
    ldr     w0, [x0]
    cbnz    w0, 6f                  // CSS: inline vai na cascata
    adrp    x0, html_at_style
    add     x0, x0, :lo12:html_at_style
    bl      html_attr
    cbz     w0, 5f
    // copiar style (html_attr_buf e reutilizado no parse? nao)
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #512
    bl      html_strcpy
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    bl      html_apply_style
    cbz     w0, 5f
    mov     w19, #1
5:  bl      html_anchor_record      // id= p/ #fragmento
    mov     w0, w19
    b       7f
6:  bl      hcss_apply_current      // web_css: cascata+heranca
    orr     w19, w19, w0
    bl      html_anchor_record
    mov     w0, w19
7:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_add_link: x0=url -> w0=indice ou -1
html_add_link:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, html_link_n
    add     x0, x0, :lo12:html_link_n
    ldr     w20, [x0]
    cmp     w20, #HTML_MAX_LINKS
    b.ge    8f
    adrp    x0, html_links
    add     x0, x0, :lo12:html_links
    mov     w1, #224
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, #192
    bl      html_strcpy
    adrp    x0, html_links
    add     x0, x0, :lo12:html_links
    mov     w1, #224
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     w1, #-1
    str     w1, [x0, #192]
    str     wzr, [x0, #196]
    str     wzr, [x0, #200]
    str     wzr, [x0, #204]
    add     w1, w20, #1
    adrp    x0, html_link_n
    add     x0, x0, :lo12:html_link_n
    str     w1, [x0]
    mov     w0, w20
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

html_link_count:
    adrp    x0, html_link_n
    add     x0, x0, :lo12:html_link_n
    ldr     w0, [x0]
    ret

html_image_count:
    adrp    x0, html_image_n
    add     x0, x0, :lo12:html_image_n
    ldr     w0, [x0]
    ret

// html_link_at: w0=x w1=y -> x0=url ou 0
html_link_at:
    adrp    x2, html_link_n
    add     x2, x2, :lo12:html_link_n
    ldr     w2, [x2]
    adrp    x3, html_links
    add     x3, x3, :lo12:html_links
1:  cbz     w2, 8f
    sub     w2, w2, #1
    mov     w4, #224
    mul     w4, w2, w4
    add     x4, x3, w4, uxtw
    ldr     w5, [x4, #192]
    cmp     w5, #0
    b.lt    1b
    cmp     w0, w5
    b.lt    1b
    ldr     w6, [x4, #200]
    add     w6, w6, w5
    cmp     w0, w6
    b.ge    1b
    ldr     w5, [x4, #196]
    cmp     w1, w5
    b.lt    1b
    ldr     w6, [x4, #204]
    add     w6, w6, w5
    cmp     w1, w6
    b.ge    1b
    mov     x0, x4
    ret
8:  mov     x0, #0
    ret

// html_image_at: w0=i -> x0=src x1=alt w2=x w3=y w4=w w5=h
// entrada 384B: src[256]@0 alt[96]@256 x@352 y@356 w@360 h@364
html_image_at:
    adrp    x1, html_image_n
    add     x1, x1, :lo12:html_image_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    8f
    cmp     w0, #0
    b.lt    8f
    adrp    x1, html_images
    add     x1, x1, :lo12:html_images
    mov     w2, #384
    mul     w2, w0, w2
    add     x1, x1, w2, uxtw
    ldr     w2, [x1, #352]
    ldr     w3, [x1, #356]
    ldr     w4, [x1, #360]
    ldr     w5, [x1, #364]
    add     x0, x1, #256
    mov     x6, x1
    mov     x1, x0
    mov     x0, x6
    ret
8:  mov     x0, #0
    mov     x1, #0
    mov     w2, #0
    mov     w3, #0
    mov     w4, #0
    mov     w5, #0
    ret

// html_placeholder_box: x0=rotulo x1=detalhe w2=altura
// Caixa marcador (iframe/video/imagem sem descodificar).
html_placeholder_box:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w0, #6
    bl      html_block_break
    bl      html_avail_w
    mov     w22, w0
    cmp     w22, #420
    b.le    1f
    mov     w22, #420
1:  adrp    x0, h_line_x0
    add     x0, x0, :lo12:h_line_x0
    ldr     w23, [x0]
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    bl      html_screen_y
    mov     w24, w0
    mov     w0, w24
    mov     w1, w21
    bl      html_visible_y
    cbz     w0, 5f
    mov     w0, w23
    mov     w1, w24
    mov     w2, w22
    mov     w3, w21
    movz    w4, #59866
    movk    w4, #239, lsl #16
    bl      fill_rect
    mov     w0, w23
    mov     w1, w24
    mov     w2, w22
    mov     w3, #1
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    mov     w0, w23
    add     w1, w24, w21
    sub     w1, w1, #1
    mov     w2, w22
    mov     w3, #1
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    mov     w0, w23
    mov     w1, w24
    mov     w2, #1
    mov     w3, w21
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    add     w0, w23, w22
    sub     w0, w0, #1
    mov     w1, w24
    mov     w2, #1
    mov     w3, w21
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    add     w0, w23, #10
    add     w1, w24, #8
    mov     x2, x19
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #1
    mov     w5, #HTML_ST_BOLD
    bl      html_draw_text
    cbz     x20, 5f
    ldrb    w0, [x20]
    cbz     w0, 5f
    // detalhe truncado a largura (aprox 7px/car)
    adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     x1, x20
    sub     w2, w22, #20
    mov     w3, #7
    udiv    w2, w2, w3
    cmp     w2, #70
    b.le    6f
    mov     w2, #70
6:  add     w2, w2, #1
    bl      html_strcpy
    add     w0, w23, #10
    add     w1, w24, #30
    adrp    x2, h_tok_scratch
    add     x2, x2, :lo12:h_tok_scratch
    movz    w3, #29818
    movk    w3, #95, lsl #16
    mov     w4, #0
    mov     w5, #0
    bl      html_draw_text
5:  adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w1, [x0]
    add     w1, w1, w21
    add     w1, w1, #6
    str     w1, [x0]
    adrp    x0, h_gap_done
    add     x0, x0, :lo12:h_gap_done
    mov     w1, #6
    str     w1, [x0]
    bl      html_reset_line_ctx
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// html_do_img: tag img atual (h_tag_ptr/end)
html_do_img:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // src/alt/width/height -> buffers proprios
    adrp    x0, html_at_src
    add     x0, x0, :lo12:html_at_src
    bl      html_attr
    adrp    x0, h_img_src
    add     x0, x0, :lo12:h_img_src
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #512
    bl      html_strcpy
    adrp    x0, html_at_alt
    add     x0, x0, :lo12:html_at_alt
    bl      html_attr
    adrp    x0, h_img_alt
    add     x0, x0, :lo12:h_img_alt
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #160
    bl      html_strcpy
    mov     w19, #-1                // w attr
    mov     w20, #-1                // h attr
    adrp    x0, html_at_width
    add     x0, x0, :lo12:html_at_width
    bl      html_attr
    cbz     w0, 1f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_avail_w
    mov     w1, w0
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_dim
    mov     w19, w0
1:  adrp    x0, html_at_height
    add     x0, x0, :lo12:html_at_height
    bl      html_attr
    cbz     w0, 2f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    mov     w1, #480
    bl      html_parse_dim
    mov     w20, w0
2:  // resolver relativo
    adrp    x0, h_img_src
    add     x0, x0, :lo12:h_img_src
    adrp    x1, h_img_url
    add     x1, x1, :lo12:h_img_url
    mov     w2, #512
    bl      html_resolve_url
    // medir pelo gancho
    mov     w21, #0                 // w natural
    mov     w22, #0                 // h natural
    adrp    x0, html_img_hook
    add     x0, x0, :lo12:html_img_hook
    ldr     x0, [x0]
    cbz     x0, 3f
    mov     x23, x0
    mov     w0, #0
    adrp    x1, h_img_url
    add     x1, x1, :lo12:h_img_url
    adrp    x2, h_img_alt
    add     x2, x2, :lo12:h_img_alt
    blr     x23
    mov     w21, w0
    mov     w22, w1
3:  // dimensoes finais
    bl      html_avail_w
    mov     w23, w0                 // disponivel
    cmp     w19, #0
    b.gt    4f
    cmp     w21, #0
    b.gt    5f
    mov     w19, #320
    b       4f
5:  mov     w19, w21
4:  cmp     w19, w23
    b.le    6f
    // escalar altura proporcionalmente
    cmp     w20, #0
    b.gt    7f
    cmp     w22, #0
    b.le    7f
    mul     w20, w22, w23
    udiv    w20, w20, w19
7:  mov     w19, w23
6:  cmp     w20, #0
    b.gt    8f
    cmp     w22, #0
    b.le    9f
    cmp     w21, #0
    b.le    9f
    mul     w20, w22, w19
    udiv    w20, w20, w21
    b       8f
9:  mov     w20, #64                // marcador sem imagem
8:  cmp     w20, #480
    b.le    10f
    mov     w20, #480
10: cmp     w20, #16
    b.ge    11f
    mov     w20, #16
11: cmp     w19, #16
    b.ge    12f
    mov     w19, #16
12: mov     w0, #6
    bl      html_block_break
    bl      html_avail_w
    cmp     w19, w0
    b.le    13f
    mov     w19, w0
13: adrp    x0, h_line_x0
    add     x0, x0, :lo12:h_line_x0
    ldr     w24, [x0]               // x
    // alinhamento da imagem na linha
    adrp    x0, h_align
    add     x0, x0, :lo12:h_align
    ldr     w0, [x0]
    cbz     w0, 14f
    bl      html_avail_w
    sub     w0, w0, w19
    cmp     w0, #0
    b.le    14f
    adrp    x1, h_align
    add     x1, x1, :lo12:h_align
    ldr     w1, [x1]
    cmp     w1, #1
    b.ne    15f
    lsr     w0, w0, #1
15: add     w24, w24, w0
14: adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    bl      html_screen_y
    mov     w25, w0                 // y ecra
    // registar imagem
    adrp    x0, html_image_n
    add     x0, x0, :lo12:html_image_n
    ldr     w26, [x0]
    cmp     w26, #HTML_MAX_IMAGES
    b.ge    16f
    adrp    x0, html_images
    add     x0, x0, :lo12:html_images
    mov     w1, #384
    mul     w1, w26, w1
    add     x0, x0, w1, uxtw
    str     x0, [sp, #72]
    adrp    x1, h_img_url
    add     x1, x1, :lo12:h_img_url
    mov     w2, #256
    bl      html_strcpy
    ldr     x0, [sp, #72]
    add     x0, x0, #256
    adrp    x1, h_img_alt
    add     x1, x1, :lo12:h_img_alt
    mov     w2, #96
    bl      html_strcpy
    ldr     x0, [sp, #72]
    str     w24, [x0, #352]
    str     w25, [x0, #356]
    str     w19, [x0, #360]
    str     w20, [x0, #364]
    add     w26, w26, #1
    adrp    x0, html_image_n
    add     x0, x0, :lo12:html_image_n
    str     w26, [x0]
16: // caixa de link sobre a imagem
    adrp    x0, h_link
    add     x0, x0, :lo12:h_link
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    17f
    adrp    x1, html_links
    add     x1, x1, :lo12:html_links
    mov     w2, #224
    mul     w2, w0, w2
    add     x1, x1, w2, uxtw
    ldr     w2, [x1, #192]
    cmp     w2, #0
    b.ge    17f
    str     w24, [x1, #192]
    str     w25, [x1, #196]
    str     w19, [x1, #200]
    str     w20, [x1, #204]
17: // desenhar
    mov     w0, w25
    mov     w1, w20
    bl      html_visible_y
    cbz     w0, 20f
    adrp    x0, html_img_hook
    add     x0, x0, :lo12:html_img_hook
    ldr     x0, [x0]
    cbz     x0, 18f
    mov     x23, x0
    mov     w0, #1
    mov     w1, w24
    mov     w2, w25
    mov     w3, w19
    mov     w4, w20
    adrp    x5, h_img_url
    add     x5, x5, :lo12:h_img_url
    blr     x23
    cbz     w0, 20f
18: // marcador: moldura + alt/src
    mov     w0, w24
    mov     w1, w25
    mov     w2, w19
    mov     w3, w20
    movz    w4, #59866
    movk    w4, #239, lsl #16
    bl      fill_rect
    mov     w0, w24
    mov     w1, w25
    mov     w2, w19
    mov     w3, #1
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    mov     w0, w24
    add     w1, w25, w20
    sub     w1, w1, #1
    mov     w2, w19
    mov     w3, #1
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    mov     w0, w24
    mov     w1, w25
    mov     w2, #1
    mov     w3, w20
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    add     w0, w24, w19
    sub     w0, w0, #1
    mov     w1, w25
    mov     w2, #1
    mov     w3, w20
    movz    w4, #43144
    movk    w4, #180, lsl #16
    bl      fill_rect
    adrp    x0, h_img_alt
    add     x0, x0, :lo12:h_img_alt
    ldrb    w0, [x0]
    cbz     w0, 19f
    add     w0, w24, #10
    add     w1, w25, #8
    adrp    x2, h_img_alt
    add     x2, x2, :lo12:h_img_alt
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #1
    mov     w5, #0
    bl      html_draw_text
    b       20f
19: add     w0, w24, #10
    add     w1, w25, #8
    adrp    x2, html_str_image
    add     x2, x2, :lo12:html_str_image
    movz    w3, #29818
    movk    w3, #95, lsl #16
    mov     w4, #1
    mov     w5, #0
    bl      html_draw_text
20: adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w1, [x0]
    add     w1, w1, w20
    add     w1, w1, #6
    str     w1, [x0]
    adrp    x0, h_gap_done
    add     x0, x0, :lo12:h_gap_done
    mov     w1, #6
    str     w1, [x0]
    bl      html_reset_line_ctx
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- tabelas ----------
// html_table_prescan: x0=ptr apos <table> x1=fim
// Preenche h_col_w/h_col_n a partir das celulas (texto
// estimado + width= da primeira linha).
html_table_prescan:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // col_len[8] em [sp,88..] nao cabe; usar globais h_col_len
    adrp    x2, h_col_len
    add     x2, x2, :lo12:h_col_len
    mov     w3, #0
1:  cmp     w3, #8
    b.ge    2f
    str     wzr, [x2, w3, uxtw #2]
    adrp    x4, h_col_hint
    add     x4, x4, :lo12:h_col_hint
    str     wzr, [x4, w3, uxtw #2]
    add     w3, w3, #1
    b       1b
2:  mov     x19, x0                 // cursor
    mov     x20, x1                 // fim
    mov     w21, #1                 // profundidade table
    mov     w22, #0                 // colunas max
    mov     w23, #-1                // coluna atual
    mov     w24, #0                 // linha atual (0-based)
    mov     w25, #0                 // celulas nesta linha
html_pre_loop:
    cmp     x19, x20
    b.ge    html_pre_done
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.eq    html_pre_tag
    // texto: contar p/ coluna atual
    cmp     w23, #0
    b.lt    1f
    cmp     w23, #8
    b.ge    1f
    ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    1f
    cmp     w0, #10
    b.eq    1f
    cmp     w0, #13
    b.eq    1f
    cmp     w0, #9
    b.eq    1f
    adrp    x0, h_col_len
    add     x0, x0, :lo12:h_col_len
    ldr     w1, [x0, w23, uxtw #2]
    cmp     w1, #400
    b.ge    1f
    add     w1, w1, #1
    str     w1, [x0, w23, uxtw #2]
1:  add     x19, x19, #1
    b       html_pre_loop
html_pre_tag:
    mov     x0, x19
    mov     x1, x20
    bl      html_scan_tag
    mov     x19, x4
    // guardar tag p/ atributos
    adrp    x4, h_tag_ptr
    add     x4, x4, :lo12:h_tag_ptr
    str     x2, [x4]
    adrp    x4, h_tag_end
    add     x4, x4, :lo12:h_tag_end
    str     x3, [x4]
    cmp     w0, #3
    b.eq    html_pre_loop
    cmp     w0, #5
    b.eq    html_pre_loop
    cmp     w0, #0
    b.eq    html_pre_loop
    cmp     w1, #33                 // table
    b.ne    1f
    cmp     w0, #2
    b.eq    2f
    add     w21, w21, #1
    b       html_pre_loop
2:  sub     w21, w21, #1
    cbz     w21, html_pre_done
    b       html_pre_loop
1:  cmp     w21, #1
    b.gt    html_pre_loop           // tabela aninhada: ignora
    cmp     w1, #34                 // tr
    b.ne    3f
    cmp     w0, #2
    b.eq    html_pre_loop
    add     w24, w24, #1
    mov     w25, #0
    mov     w23, #-1
    b       html_pre_loop
3:  cmp     w1, #35                 // td
    b.eq    4f
    cmp     w1, #36                 // th
    b.ne    html_pre_loop
4:  cmp     w0, #2
    b.ne    5f
    mov     w23, #-1
    b       html_pre_loop
5:  mov     w23, w25
    add     w25, w25, #1
    cmp     w25, w22
    b.le    6f
    mov     w22, w25
6:  // colspan salta colunas
    adrp    x0, html_at_colspan
    add     x0, x0, :lo12:html_at_colspan
    bl      html_attr
    cbz     w0, 7f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_uint
    cmp     w0, #1
    b.le    7f
    cmp     w0, #8
    b.le    8f
    mov     w0, #8
8:  sub     w0, w0, #1
    add     w25, w25, w0
    cmp     w25, w22
    b.le    7f
    mov     w22, w25
7:  // width= na primeira linha vira dica
    cmp     w24, #1
    b.gt    html_pre_loop
    cmp     w23, #8
    b.ge    html_pre_loop
    adrp    x0, html_at_width
    add     x0, x0, :lo12:html_at_width
    bl      html_attr
    cbz     w0, html_pre_loop
    adrp    x0, h_doc_w
    add     x0, x0, :lo12:h_doc_w
    ldr     w1, [x0]
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_dim
    cmp     w0, #24
    b.lt    html_pre_loop
    adrp    x0, h_col_hint
    add     x0, x0, :lo12:h_col_hint
    str     w0, [x0, w23, uxtw #2]
    b       html_pre_loop
html_pre_done:
    cmp     w22, #1
    b.ge    1f
    mov     w22, #1
1:  cmp     w22, #8
    b.le    2f
    mov     w22, #8
2:  adrp    x0, h_col_n
    add     x0, x0, :lo12:h_col_n
    str     w22, [x0]
    // pesos: dica ou 40+min(len,120)*2
    mov     w23, #0                 // soma pesos
    mov     w24, #0
3:  cmp     w24, w22
    b.ge    4f
    adrp    x0, h_col_hint
    add     x0, x0, :lo12:h_col_hint
    ldr     w0, [x0, w24, uxtw #2]
    cbnz    w0, 5f
    adrp    x0, h_col_len
    add     x0, x0, :lo12:h_col_len
    ldr     w0, [x0, w24, uxtw #2]
    cmp     w0, #120
    b.le    6f
    mov     w0, #120
6:  lsl     w0, w0, #1
    add     w0, w0, #40
5:  adrp    x1, h_col_w
    add     x1, x1, :lo12:h_col_w
    str     w0, [x1, w24, uxtw #2]   // peso temporario
    add     w23, w23, w0
    add     w24, w24, #1
    b       3b
4:  bl      html_avail_w
    mov     w25, w0                 // largura tabela
    cmp     w25, #80
    b.ge    7f
    mov     w25, #80
7:  mov     w24, #0
    mov     w26, #0                 // soma atribuida
8:  cmp     w24, w22
    b.ge    9f
    adrp    x0, h_col_w
    add     x0, x0, :lo12:h_col_w
    ldr     w0, [x0, w24, uxtw #2]
    mul     w0, w0, w25
    udiv    w0, w0, w23
    cmp     w0, #44
    b.ge    10f
    mov     w0, #44
10: adrp    x1, h_col_w
    add     x1, x1, :lo12:h_col_w
    str     w0, [x1, w24, uxtw #2]
    add     w26, w26, w0
    add     w24, w24, #1
    b       8b
9:  // ajustar ultima coluna p/ fechar a largura (se sobrar)
    cmp     w26, w25
    b.ge    11f
    sub     w0, w25, w26
    sub     w1, w22, #1
    adrp    x2, h_col_w
    add     x2, x2, :lo12:h_col_w
    ldr     w3, [x2, w1, uxtw #2]
    add     w3, w3, w0
    str     w3, [x2, w1, uxtw #2]
11: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// html_cell_finish: fecha celula aberta (se houver)
html_cell_finish:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, h_in_cell
    add     x0, x0, :lo12:h_in_cell
    ldr     w0, [x0]
    cbz     w0, 9f
    bl      html_flush_word
    mov     w0, #0
    bl      html_flush_line
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    adrp    x1, h_row_y
    add     x1, x1, :lo12:h_row_y
    ldr     w1, [x1]
    sub     w0, w0, w1
    add     w0, w0, #6              // respiro inferior
    cmp     w0, #28
    b.ge    1f
    mov     w0, #28
1:  adrp    x1, h_row_h
    add     x1, x1, :lo12:h_row_h
    ldr     w2, [x1]
    cmp     w0, w2
    b.le    2f
    str     w0, [x1]
2:  adrp    x0, h_in_cell
    add     x0, x0, :lo12:h_in_cell
    str     wzr, [x0]
    adrp    x0, h_row_y
    add     x0, x0, :lo12:h_row_y
    ldr     w0, [x0]
    adrp    x1, h_cur_y
    add     x1, x1, :lo12:h_cur_y
    str     w0, [x1]
9:  ldp     x19, x30, [sp], #16
    ret

// html_row_finish: fecha linha da tabela
html_row_finish:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      html_cell_finish
    adrp    x0, h_row_started
    add     x0, x0, :lo12:h_row_started
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, h_row_y
    add     x0, x0, :lo12:h_row_y
    ldr     w19, [x0]
    adrp    x0, h_row_h
    add     x0, x0, :lo12:h_row_h
    ldr     w20, [x0]
    cmp     w20, #28
    b.ge    1f
    mov     w20, #28
1:  add     w21, w19, w20           // y fim documento
    mov     w0, w19
    bl      html_screen_y
    mov     w22, w0                 // y ecra linha
    mov     w0, w22
    mov     w1, w20
    bl      html_visible_y
    cbz     w0, 5f
    // bordas: horizontal inferior + verticais
    adrp    x0, h_table_x
    add     x0, x0, :lo12:h_table_x
    ldr     w0, [x0]
    add     w1, w22, w20
    sub     w1, w1, #1
    mov     w2, #0
    adrp    x3, h_col_n
    add     x3, x3, :lo12:h_col_n
    ldr     w3, [x3]
    mov     w4, #0
2:  cmp     w4, w3
    b.ge    3f
    adrp    x5, h_col_w
    add     x5, x5, :lo12:h_col_w
    ldr     w5, [x5, w4, uxtw #2]
    add     w2, w2, w5
    add     w4, w4, #1
    b       2b
3:  mov     w3, #1
    movz    w4, #53956
    movk    w4, #216, lsl #16
    str     w2, [sp, #40]
    bl      fill_rect
    // verticais
    adrp    x0, h_table_x
    add     x0, x0, :lo12:h_table_x
    ldr     w19, [x0]
    mov     w20, #0
4:  adrp    x0, h_col_n
    add     x0, x0, :lo12:h_col_n
    ldr     w0, [x0]
    cmp     w20, w0
    b.gt    5f
    mov     w0, w19
    mov     w1, w22
    mov     w2, #1
    adrp    x3, h_row_h
    add     x3, x3, :lo12:h_row_h
    ldr     w3, [x3]
    cmp     w3, #28
    b.ge    6f
    mov     w3, #28
6:  movz    w4, #53956
    movk    w4, #216, lsl #16
    bl      fill_rect
    cmp     w20, #8
    b.ge    5f
    adrp    x0, h_col_w
    add     x0, x0, :lo12:h_col_w
    ldr     w0, [x0, w20, uxtw #2]
    add     w19, w19, w0
    add     w20, w20, #1
    b       4b
5:  adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    str     w21, [x0]
    adrp    x0, h_row_started
    add     x0, x0, :lo12:h_row_started
    str     wzr, [x0]
    adrp    x0, h_col_idx
    add     x0, x0, :lo12:h_col_idx
    str     wzr, [x0]
    adrp    x0, h_row_h
    add     x0, x0, :lo12:h_row_h
    str     wzr, [x0]
    bl      html_reset_line_ctx
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- despacho de tags ----------
html_recount:
    // pre/quote/title/head a partir da pilha
    adrp    x0, h_pre_depth
    add     x0, x0, :lo12:h_pre_depth
    str     wzr, [x0]
    adrp    x0, h_quote_depth
    add     x0, x0, :lo12:h_quote_depth
    str     wzr, [x0]
    adrp    x0, h_in_title
    add     x0, x0, :lo12:h_in_title
    str     wzr, [x0]
    adrp    x0, h_in_head
    add     x0, x0, :lo12:h_in_head
    str     wzr, [x0]
    adrp    x1, h_stack_n
    add     x1, x1, :lo12:h_stack_n
    ldr     w1, [x1]
    adrp    x2, h_stack
    add     x2, x2, :lo12:h_stack
1:  cbz     w1, 9f
    sub     w1, w1, #1
    mov     w3, #40
    mul     w3, w1, w3
    ldr     w3, [x2, x3]
    cmp     w3, #19
    b.ne    2f
    adrp    x0, h_pre_depth
    add     x0, x0, :lo12:h_pre_depth
    ldr     w4, [x0]
    add     w4, w4, #1
    str     w4, [x0]
2:  cmp     w3, #20
    b.ne    3f
    adrp    x0, h_quote_depth
    add     x0, x0, :lo12:h_quote_depth
    ldr     w4, [x0]
    add     w4, w4, #1
    str     w4, [x0]
3:  cmp     w3, #4
    b.ne    4f
    adrp    x0, h_in_title
    add     x0, x0, :lo12:h_in_title
    mov     w4, #1
    str     w4, [x0]
4:  cmp     w3, #2
    b.ne    1b
    adrp    x0, h_in_head
    add     x0, x0, :lo12:h_in_head
    mov     w4, #1
    str     w4, [x0]
    b       1b
9:  ret

// html_is_void: w0=id -> w0=1 se elemento vazio
html_is_void:
    cmp     w0, #39                 // br
    b.eq    1f
    cmp     w0, #40                 // hr
    b.eq    1f
    cmp     w0, #41                 // img
    b.eq    1f
    cmp     w0, #47                 // input
    b.eq    1f
    cmp     w0, #56                 // meta/link/base
    b.eq    1f
    cmp     w0, #57                 // wbr
    b.eq    1f
    mov     w0, #0
    ret
1:  mov     w0, #1
    ret

// html_open_tag: w0=id
html_open_tag:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    bl      html_flush_word
    adrp    x0, hcss_pending_valid
    add     x0, x0, :lo12:hcss_pending_valid
    str     wzr, [x0]
    // voids especiais primeiro
    cmp     w19, #39
    b.eq    html_tag_br
    cmp     w19, #40
    b.eq    html_tag_hr
    cmp     w19, #41
    b.eq    html_tag_img
    cmp     w19, #47
    b.eq    html_tag_input
    cmp     w19, #56
    b.eq    html_tag_meta
    cmp     w19, #57
    b.eq    html_tag_ret
    // saltar subarvore: style/script/select/iframe-like
    cmp     w19, #5
    b.eq    html_tag_skip
    cmp     w19, #6
    b.eq    html_tag_skip
    cmp     w19, #48
    b.eq    html_tag_select
    cmp     w19, #52
    b.eq    html_tag_embed
    // tabela e partes
    cmp     w19, #33
    b.eq    html_tag_table
    cmp     w19, #34
    b.eq    html_tag_tr
    cmp     w19, #35
    b.eq    html_tag_td
    cmp     w19, #36
    b.eq    html_tag_td
    cmp     w19, #37
    b.eq    html_tag_caption
    cmp     w19, #38
    b.eq    html_tag_transparent
    // listas
    cmp     w19, #27
    b.eq    html_tag_list
    cmp     w19, #28
    b.eq    html_tag_list
    cmp     w19, #29
    b.eq    html_tag_li
    // blocos
    cmp     w19, #8
    b.eq    html_tag_block8
    cmp     w19, #7
    b.eq    html_tag_block4
    cmp     w19, #55
    b.eq    html_tag_block4
    cmp     w19, #51
    b.eq    html_tag_form
    cmp     w19, #53
    b.eq    html_tag_block4
    cmp     w19, #54
    b.eq    html_tag_block4
    cmp     w19, #30
    b.eq    html_tag_block8
    cmp     w19, #20
    b.eq    html_tag_quote
    cmp     w19, #19
    b.eq    html_tag_pre
    cmp     w19, #43
    b.eq    html_tag_center
    cmp     w19, #31
    b.eq    html_tag_dt
    cmp     w19, #32
    b.eq    html_tag_dd
    cmp     w19, #49
    b.eq    html_tag_textarea
    cmp     w19, #21
    b.lt    html_tag_inline
    cmp     w19, #26
    b.le    html_tag_heading
html_tag_inline:
    cmp     w19, #46                // button
    b.ne    1f
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      html_form_button
    b       html_tag_skip
1:  // ajustes inline por id
    cmp     w19, #11
    b.ne    1f
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
1:  cmp     w19, #12
    b.ne    2f
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_ITALIC
    str     w1, [x0]
2:  cmp     w19, #13
    b.ne    3f
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_UNDER
    str     w1, [x0]
3:  cmp     w19, #14
    b.ne    4f
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_STRIKE
    str     w1, [x0]
4:  cmp     w19, #15
    b.ne    5f
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    str     wzr, [x0]
5:  cmp     w19, #16
    b.ne    6f
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    mov     w1, #2
    str     w1, [x0]
6:  cmp     w19, #17
    b.ne    7f
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    str     wzr, [x0]
7:  cmp     w19, #18
    b.ne    8f
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_CODE
    str     w1, [x0]
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    str     wzr, [x0]
8:  cmp     w19, #44
    b.ne    9f
    adrp    x0, h_bg
    add     x0, x0, :lo12:h_bg
    movz    w1, #62120
    movk    w1, #255, lsl #16
    str     w1, [x0]
9:  cmp     w19, #3                 // body
    b.ne    10f
    adrp    x0, html_at_bgcolor
    add     x0, x0, :lo12:html_at_bgcolor
    bl      html_attr
    cbz     w0, 11f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_color
    cbz     w1, 11f
    adrp    x1, html_bg_color
    add     x1, x1, :lo12:html_bg_color
    str     w0, [x1]
    adrp    x1, h_bg
    add     x1, x1, :lo12:h_bg
    mov     w0, #-1                 // fundo do doc, nao do texto
    str     w0, [x1]
11: adrp    x0, html_at_text
    add     x0, x0, :lo12:html_at_text
    bl      html_attr
    cbz     w0, 10f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_color
    cbz     w1, 10f
    adrp    x1, h_color
    add     x1, x1, :lo12:h_color
    str     w0, [x1]
10: cmp     w19, #42                // font size=
    b.ne    12f
    adrp    x0, html_at_size
    add     x0, x0, :lo12:html_at_size
    bl      html_attr
    cbz     w0, 12f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    ldrb    w1, [x0]
    cmp     w1, #'+'
    b.eq    12f
    cmp     w1, #'-'
    b.eq    12f
    bl      html_parse_uint
    cmp     w0, #2
    b.le    13f
    cmp     w0, #4
    b.le    14f
    mov     w0, #2
    b       15f
13: mov     w0, #0
    b       15f
14: mov     w0, #1
15: adrp    x1, h_size
    add     x1, x1, :lo12:h_size
    str     w0, [x1]
12: cmp     w19, #10                // a href
    b.ne    16f
    adrp    x0, html_at_href
    add     x0, x0, :lo12:html_at_href
    bl      html_attr
    cbz     w0, 16f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    adrp    x1, h_link_url
    add     x1, x1, :lo12:h_link_url
    mov     w2, #512
    bl      html_resolve_url
    adrp    x0, h_link_url
    add     x0, x0, :lo12:h_link_url
    bl      html_add_link
    adrp    x1, h_link
    add     x1, x1, :lo12:h_link
    str     w0, [x1]
    adrp    x0, h_color
    add     x0, x0, :lo12:h_color
    movz    w1, #23178
    movk    w1, #14, lsl #16
    str     w1, [x0]
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_UNDER
    str     w1, [x0]
16: bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_recount
    cmp     w19, #45                // q: aspas
    b.ne    html_tag_ret
    adrp    x0, html_str_quot
    add     x0, x0, :lo12:html_str_quot
    mov     w1, #1
    bl      html_word_put
    b       html_tag_ret
html_tag_skip_push:
    // display:none etc: nao empilha, salta subarvore
    adrp    x0, h_skip_tag
    add     x0, x0, :lo12:h_skip_tag
    str     w19, [x0]
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    mov     w1, #1
    str     w1, [x0]
    bl      html_restore_top
    b       html_tag_ret
html_tag_block8:
    mov     w20, #8
    b       html_tag_block
html_tag_block4:
    mov     w20, #4
html_tag_block:
    mov     w0, w20
    bl      html_block_break
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_recount
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_transparent:
    bl      html_apply_common_attrs
    mov     w0, w19
    bl      html_push
    b       html_tag_ret
html_tag_quote:
    mov     w0, #8
    bl      html_block_break
    adrp    x0, h_indent
    add     x0, x0, :lo12:h_indent
    ldr     w1, [x0]
    add     w1, w1, #20
    str     w1, [x0]
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_ITALIC
    str     w1, [x0]
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_recount
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_pre:
    mov     w0, #8
    bl      html_block_break
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    str     wzr, [x0]
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_CODE
    str     w1, [x0]
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_recount
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_center:
    mov     w0, #4
    bl      html_block_break
    adrp    x0, h_align
    add     x0, x0, :lo12:h_align
    mov     w1, #1
    str     w1, [x0]
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_dt:
    mov     w0, #4
    bl      html_block_break
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_dd:
    mov     w0, #2
    bl      html_block_break
    adrp    x0, h_indent
    add     x0, x0, :lo12:h_indent
    ldr     w1, [x0]
    add     w1, w1, #24
    str     w1, [x0]
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_textarea:
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      html_form_textarea
    b       html_tag_ret
1:  mov     w0, #6
    bl      html_block_break
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    str     wzr, [x0]
    adrp    x0, h_bg
    add     x0, x0, :lo12:h_bg
    movz    w1, #65012
    movk    w1, #255, lsl #16
    str     w1, [x0]
    mov     w0, w19
    bl      html_push
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_heading:
    mov     w0, #10
    bl      html_block_break
    sub     w20, w19, #20           // nivel 1..6
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
    cmp     w20, #2
    b.le    1f
    cmp     w20, #4
    b.le    2f
    adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    str     wzr, [x0]
    b       3f
1:  adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    mov     w1, #2
    str     w1, [x0]
    b       3f
2:  adrp    x0, h_size
    add     x0, x0, :lo12:h_size
    mov     w1, #1
    str     w1, [x0]
3:  cmp     w20, #6
    b.ne    4f
    adrp    x0, h_color
    add     x0, x0, :lo12:h_color
    movz    w1, #29818
    movk    w1, #95, lsl #16
    str     w1, [x0]
4:  bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_list:
    mov     w0, #6
    bl      html_block_break
    adrp    x0, h_indent
    add     x0, x0, :lo12:h_indent
    ldr     w1, [x0]
    add     w1, w1, #24
    str     w1, [x0]
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    cbz     x0, html_tag_ret
    mov     x20, x0                 // entrada
    cmp     w19, #28
    b.ne    1f
    adrp    x0, html_at_start
    add     x0, x0, :lo12:html_at_start
    bl      html_attr
    cbz     w0, 2f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_uint
    sub     w0, w0, #1
    str     w0, [x20, #24]
    b       1f
2:  str     wzr, [x20, #24]
1:  bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_li:
    mov     w0, #2
    bl      html_block_break
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    // marcador: pai ul/ol mais proximo
    adrp    x0, h_stack_n
    add     x0, x0, :lo12:h_stack_n
    ldr     w20, [x0]
    mov     w21, #0                 // tipo pai
    mov     x22, #0                 // entrada pai
1:  cbz     w20, 2f
    sub     w20, w20, #1
    adrp    x0, h_stack
    add     x0, x0, :lo12:h_stack
    mov     w1, #40
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    ldr     w1, [x0]
    cmp     w1, #27
    b.eq    3f
    cmp     w1, #28
    b.ne    1b
3:  mov     w21, w1
    mov     x22, x0
2:  // geometria: marcador em indent-24, texto indent+4
    adrp    x0, h_doc_x
    add     x0, x0, :lo12:h_doc_x
    ldr     w0, [x0]
    adrp    x1, h_indent
    add     x1, x1, :lo12:h_indent
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #24
    cmp     w21, #0
    b.ne    4f
    add     w0, w0, #24              // li solto
4:  adrp    x1, h_line_x0
    add     x1, x1, :lo12:h_line_x0
    str     w0, [x1]
    add     w0, w0, #28
    adrp    x1, h_wrap_x0
    add     x1, x1, :lo12:h_wrap_x0
    str     w0, [x1]
    cmp     w21, #28
    b.eq    5f
    adrp    x0, html_str_bullet
    add     x0, x0, :lo12:html_str_bullet
    mov     w1, #3                  // bytes UTF-8 do bullet
    mov     w2, #0
    mov     w3, #28
    bl      html_add_token
    b       html_tag_ret
5:  ldr     w0, [x22, #24]
    add     w0, w0, #1
    str     w0, [x22, #24]
    // "N." em h_tok_scratch
    adrp    x1, h_tok_scratch
    add     x1, x1, :lo12:h_tok_scratch
    mov     w2, #0
    // converter (ate 3 digitos chegam; mais trunca visual)
    mov     w3, w0
    cmp     w3, #100
    b.lt    6f
    mov     w4, #100
    udiv    w5, w3, w4
    add     w5, w5, #'0'
    strb    w5, [x1, x2]
    add     w2, w2, #1
    msub    w3, w5, w4, w3
    mov     w4, #4800
    sub     w3, w3, w4           // corrigir digito->valor
    b       7f
6:  cmp     w3, #10
    b.lt    8f
7:  mov     w4, #10
    udiv    w5, w3, w4
    add     w5, w5, #'0'
    strb    w5, [x1, x2]
    add     w2, w2, #1
    sub     w5, w5, #'0'
    msub    w3, w5, w4, w3
8:  add     w3, w3, #'0'
    strb    w3, [x1, x2]
    add     w2, w2, #1
    mov     w3, #'.'
    strb    w3, [x1, x2]
    add     w2, w2, #1
    strb    wzr, [x1, x2]
    adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     w1, w2
    mov     w2, #0
    mov     w3, #28
    bl      html_add_token
    b       html_tag_ret
html_tag_table:
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    ldr     w0, [x0]
    cbnz    w0, html_tag_block4     // aninhada: achata
    mov     w0, #8
    bl      html_block_break
    adrp    x0, h_next_ptr
    add     x0, x0, :lo12:h_next_ptr
    ldr     x0, [x0]
    adrp    x1, h_src_end
    add     x1, x1, :lo12:h_src_end
    ldr     x1, [x1]
    bl      html_table_prescan
    adrp    x0, h_line_x0
    add     x0, x0, :lo12:h_line_x0
    ldr     w0, [x0]
    adrp    x1, h_table_x
    add     x1, x1, :lo12:h_table_x
    str     w0, [x1]
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, h_row_started
    add     x0, x0, :lo12:h_row_started
    str     wzr, [x0]
    adrp    x0, h_in_cell
    add     x0, x0, :lo12:h_in_cell
    str     wzr, [x0]
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    b       html_tag_ret
html_tag_tr:
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    ldr     w0, [x0]
    cbz    w0, html_tag_block4
    bl      html_row_finish
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    adrp    x1, h_row_y
    add     x1, x1, :lo12:h_row_y
    str     w0, [x1]
    adrp    x0, h_row_started
    add     x0, x0, :lo12:h_row_started
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, h_col_idx
    add     x0, x0, :lo12:h_col_idx
    str     wzr, [x0]
    adrp    x0, h_row_h
    add     x0, x0, :lo12:h_row_h
    str     wzr, [x0]
    bl      html_apply_common_attrs
    mov     w0, w19
    bl      html_push
    b       html_tag_ret
html_tag_td:
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    ldr     w0, [x0]
    cbz    w0, html_tag_block4
    adrp    x0, h_row_started
    add     x0, x0, :lo12:h_row_started
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    adrp    x1, h_row_y
    add     x1, x1, :lo12:h_row_y
    str     w0, [x1]
    adrp    x0, h_row_started
    add     x0, x0, :lo12:h_row_started
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, h_col_idx
    add     x0, x0, :lo12:h_col_idx
    str     wzr, [x0]
    adrp    x0, h_row_h
    add     x0, x0, :lo12:h_row_h
    str     wzr, [x0]
1:  bl      html_cell_finish
    // colspan
    mov     w20, #1
    adrp    x0, html_at_colspan
    add     x0, x0, :lo12:html_at_colspan
    bl      html_attr
    cbz     w0, 2f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_uint
    cmp     w0, #1
    b.lt    2f
    cmp     w0, #8
    b.le    3f
    mov     w0, #8
3:  mov     w20, w0
2:  adrp    x0, h_cell_span
    add     x0, x0, :lo12:h_cell_span
    str     w20, [x0]
    adrp    x0, h_col_idx
    add     x0, x0, :lo12:h_col_idx
    ldr     w21, [x0]
    adrp    x0, h_col_n
    add     x0, x0, :lo12:h_col_n
    ldr     w0, [x0]
    cmp     w21, w0
    b.lt    4f
    sub     w21, w0, #1
    cmp     w21, #0
    b.ge    4f
    mov     w21, #0
4:  // cell_x/w somando colunas
    adrp    x0, h_table_x
    add     x0, x0, :lo12:h_table_x
    ldr     w22, [x0]
    mov     w0, #0
5:  cmp     w0, w21
    b.ge    6f
    adrp    x1, h_col_w
    add     x1, x1, :lo12:h_col_w
    ldr     w1, [x1, w0, uxtw #2]
    add     w22, w22, w1
    add     w0, w0, #1
    b       5b
6:  mov     w0, #0                  // largura celula
    mov     w1, w21
7:  cmp     w0, w20
    b.ge    8f
    cmp     w1, #8
    b.ge    8f
    adrp    x2, h_col_w
    add     x2, x2, :lo12:h_col_w
    ldr     w2, [x2, w1, uxtw #2]
    // somar em [sp,40]
    str     w0, [sp, #40]
    ldr     w0, [sp, #44]
    add     w0, w0, w2
    str     w0, [sp, #44]
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    add     w1, w1, #1
    b       7b
8:  ldr     w0, [sp, #44]
    str     wzr, [sp, #44]
    cmp     w0, #44
    b.ge    9f
    mov     w0, #44
9:  adrp    x1, h_cell_x
    add     x1, x1, :lo12:h_cell_x
    str     w22, [x1]
    adrp    x1, h_cell_w
    add     x1, x1, :lo12:h_cell_w
    str     w0, [x1]
    adrp    x1, h_in_cell
    add     x1, x1, :lo12:h_in_cell
    mov     w0, #1
    str     w0, [x1]
    adrp    x0, h_row_y
    add     x0, x0, :lo12:h_row_y
    ldr     w0, [x0]
    add     w0, w0, #4
    adrp    x1, h_cur_y
    add     x1, x1, :lo12:h_cur_y
    str     w0, [x1]
    add     w0, w22, #6
    adrp    x1, h_line_x0
    add     x1, x1, :lo12:h_line_x0
    str     w0, [x1]
    adrp    x1, h_wrap_x0
    add     x1, x1, :lo12:h_wrap_x0
    str     w0, [x1]
    cmp     w19, #36                // th
    b.ne    10f
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
    adrp    x0, h_align
    add     x0, x0, :lo12:h_align
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, h_bg
    add     x0, x0, :lo12:h_bg
    movz    w1, #59094
    movk    w1, #237, lsl #16
    str     w1, [x0]
10: bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, w19
    bl      html_push
    b       html_tag_ret
html_tag_caption:
    mov     w0, #4
    bl      html_block_break
    adrp    x0, h_align
    add     x0, x0, :lo12:h_align
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_ITALIC
    str     w1, [x0]
    bl      html_apply_common_attrs
    mov     w0, w19
    bl      html_push
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_br:
    mov     w0, #1
    bl      html_flush_line
    b       html_tag_ret
html_tag_hr:
    mov     w0, #8
    bl      html_block_break
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    bl      html_screen_y
    mov     w20, w0
    mov     w1, #2
    bl      html_visible_y
    cbz     w0, 1f
    adrp    x0, h_line_x0
    add     x0, x0, :lo12:h_line_x0
    ldr     w0, [x0]
    mov     w1, w20
    bl      html_avail_w
    mov     w2, w0
    adrp    x0, h_line_x0
    add     x0, x0, :lo12:h_line_x0
    ldr     w0, [x0]
    mov     w3, #2
    movz    w4, #53956
    movk    w4, #216, lsl #16
    bl      fill_rect
1:  adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w1, [x0]
    add     w1, w1, #10
    str     w1, [x0]
    bl      html_reset_line_ctx
    b       html_tag_ret
html_tag_img:
    bl      html_do_img
    b       html_tag_ret
html_tag_input:
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      html_form_input
    b       html_tag_ret
1:  adrp    x0, html_at_type
    add     x0, x0, :lo12:html_at_type
    bl      html_attr
    adrp    x0, h_img_alt
    add     x0, x0, :lo12:h_img_alt
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #160
    bl      html_strcpy
    adrp    x0, html_at_value
    add     x0, x0, :lo12:html_at_value
    bl      html_attr
    cbnz    w0, 1f
    adrp    x0, html_at_placeholder
    add     x0, x0, :lo12:html_at_placeholder
    bl      html_attr
1:  adrp    x0, h_img_src
    add     x0, x0, :lo12:h_img_src
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #512
    bl      html_strcpy
    adrp    x0, h_img_alt
    add     x0, x0, :lo12:h_img_alt
    adrp    x1, html_str_checkbox
    add     x1, x1, :lo12:html_str_checkbox
    bl      html_streq_ci
    cbnz    w0, 2f
    adrp    x0, h_img_alt
    add     x0, x0, :lo12:h_img_alt
    adrp    x1, html_str_radio
    add     x1, x1, :lo12:html_str_radio
    bl      html_streq_ci
    cbnz    w0, 3f
    adrp    x0, h_img_alt
    add     x0, x0, :lo12:h_img_alt
    adrp    x1, html_str_hidden
    add     x1, x1, :lo12:html_str_hidden
    bl      html_streq_ci
    cbnz    w0, html_tag_ret
    // "[ valor ]" ou "[________]"
    adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     w1, #'['
    strb    w1, [x0]
    mov     w1, #' '
    strb    w1, [x0, #1]
    adrp    x1, h_img_src
    add     x1, x1, :lo12:h_img_src
    ldrb    w1, [x1]
    cbz     w1, 4f
    add     x0, x0, #2
    adrp    x1, h_img_src
    add     x1, x1, :lo12:h_img_src
    mov     w2, #60
    bl      html_strcpy
    adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    bl      html_strlen
    adrp    x1, h_tok_scratch
    add     x1, x1, :lo12:h_tok_scratch
    mov     w2, #' '
    strb    w2, [x1, x0]
    add     w0, w0, #1
    mov     w2, #']'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
    b       5f
4:  adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    adrp    x1, html_str_inputbox
    add     x1, x1, :lo12:html_str_inputbox
    mov     w2, #72
    bl      html_strcpy
5:  adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    bl      html_strlen
    mov     w1, w0
    adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     w2, #1
    mov     w3, #-1
    bl      html_add_token
    b       html_tag_ret
2:  adrp    x0, html_str_cbbox
    add     x0, x0, :lo12:html_str_cbbox
    mov     w1, #3
    mov     w2, #1
    mov     w3, #-1
    bl      html_add_token
    b       html_tag_ret
3:  adrp    x0, html_str_radiobox
    add     x0, x0, :lo12:html_str_radiobox
    mov     w1, #3
    mov     w2, #1
    mov     w3, #-1
    bl      html_add_token
    b       html_tag_ret
html_tag_meta:
    adrp    x0, html_tag_name
    add     x0, x0, :lo12:html_tag_name
    adrp    x1, html_str_base
    add     x1, x1, :lo12:html_str_base
    bl      html_streq_ci
    cbz     w0, html_tag_ret
    adrp    x0, html_at_href
    add     x0, x0, :lo12:html_at_href
    bl      html_attr
    cbz     w0, html_tag_ret
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_set_base
    b       html_tag_ret
html_tag_select:
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      html_form_select
    b       html_tag_skip
1:  adrp    x0, html_str_selectbox
    add     x0, x0, :lo12:html_str_selectbox
    mov     w1, #12
    mov     w2, #1
    mov     w3, #-1
    bl      html_add_token
    b       html_tag_skip
html_tag_embed:
    adrp    x0, html_at_src
    add     x0, x0, :lo12:html_at_src
    bl      html_attr
    adrp    x0, h_img_src
    add     x0, x0, :lo12:h_img_src
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #512
    bl      html_strcpy
    adrp    x0, html_str_embed
    add     x0, x0, :lo12:html_str_embed
    adrp    x1, h_img_src
    add     x1, x1, :lo12:h_img_src
    mov     w2, #64
    bl      html_placeholder_box
    b       html_tag_skip
html_tag_skip:
    adrp    x0, h_skip_tag
    add     x0, x0, :lo12:h_skip_tag
    str     w19, [x0]
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    mov     w1, #1
    str     w1, [x0]
html_tag_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// html_close_tag: w0=id
html_close_tag:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      html_flush_word
    cmp     w19, #51                // </form>
    b.ne    1f
    adrp    x0, html_cur_form
    add     x0, x0, :lo12:html_cur_form
    mov     w1, #-1
    str     w1, [x0]
1:  cmp     w19, #35
    b.eq    1f
    cmp     w19, #36
    b.ne    2f
1:  adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      html_cell_finish
    adrp    x0, h_col_idx
    add     x0, x0, :lo12:h_col_idx
    ldr     w1, [x0]
    adrp    x2, h_cell_span
    add     x2, x2, :lo12:h_cell_span
    ldr     w2, [x2]
    add     w1, w1, w2
    str     w1, [x0]
2:  cmp     w19, #34
    b.ne    3f
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    ldr     w0, [x0]
    cbz     w0, 3f
    bl      html_row_finish
3:  cmp     w19, #33
    b.ne    4f
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    ldr     w0, [x0]
    cbz     w0, 4f
    bl      html_row_finish
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    str     wzr, [x0]
4:  mov     w0, w19
    bl      html_pop_tag
    bl      html_recount
    // blocos fecham linha
    cmp     w19, #8
    b.eq    5f
    cmp     w19, #7
    b.eq    5f
    cmp     w19, #20
    b.eq    5f
    cmp     w19, #19
    b.eq    5f
    cmp     w19, #29
    b.eq    5f
    cmp     w19, #27
    b.eq    5f
    cmp     w19, #28
    b.eq    5f
    cmp     w19, #30
    b.eq    5f
    cmp     w19, #31
    b.eq    5f
    cmp     w19, #32
    b.eq    5f
    cmp     w19, #33
    b.eq    5f
    cmp     w19, #37
    b.eq    5f
    cmp     w19, #43
    b.eq    5f
    cmp     w19, #49
    b.eq    5f
    cmp     w19, #51
    b.eq    5f
    cmp     w19, #53
    b.eq    5f
    cmp     w19, #54
    b.eq    5f
    cmp     w19, #55
    b.eq    5f
    cmp     w19, #21
    b.lt    6f
    cmp     w19, #26
    b.le    5f
    b       6f
5:  mov     w0, #6
    bl      html_block_break
6:  cmp     w19, #45                // q fecha aspas
    b.ne    7f
    adrp    x0, html_str_quot
    add     x0, x0, :lo12:html_str_quot
    mov     w1, #1
    bl      html_word_put
7:  cmp     w19, #46                // button fecha ]
    b.ne    9f
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, html_str_rbracket
    add     x0, x0, :lo12:html_str_rbracket
    mov     w1, #1
    mov     w2, #1
    mov     w3, #-1
    bl      html_add_token
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_layout: ver cabecalho
html_layout:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // html
    mov     x20, x1                 // len
    cbnz    x20, 1f
    mov     x0, x19
    bl      html_strlen
    mov     x20, x0
1:  add     x20, x19, x20           // fim
    adrp    x0, h_src_end
    add     x0, x0, :lo12:h_src_end
    str     x20, [x0]
    adrp    x0, h_doc_w
    add     x0, x0, :lo12:h_doc_w
    str     w2, [x0]
    adrp    x0, h_doc_x
    add     x0, x0, :lo12:h_doc_x
    str     w3, [x0]
    adrp    x0, h_doc_y
    add     x0, x0, :lo12:h_doc_y
    str     w4, [x0]
    adrp    x0, h_scroll
    add     x0, x0, :lo12:h_scroll
    str     w5, [x0]
    adrp    x0, h_draw
    add     x0, x0, :lo12:h_draw
    str     w6, [x0]
    // estado inicial
    adrp    x0, h_stack_n
    add     x0, x0, :lo12:h_stack_n
    str     wzr, [x0]
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    str     wzr, [x0]
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    str     wzr, [x0]
    adrp    x0, h_line_w
    add     x0, x0, :lo12:h_line_w
    str     wzr, [x0]
    adrp    x0, h_line_h
    add     x0, x0, :lo12:h_line_h
    str     wzr, [x0]
    adrp    x0, h_word_len
    add     x0, x0, :lo12:h_word_len
    str     wzr, [x0]
    adrp    x0, h_pending_space
    add     x0, x0, :lo12:h_pending_space
    str     wzr, [x0]
    adrp    x0, h_gap_done
    add     x0, x0, :lo12:h_gap_done
    str     wzr, [x0]
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    str     wzr, [x0]
    adrp    x0, h_in_table
    add     x0, x0, :lo12:h_in_table
    str     wzr, [x0]
    adrp    x0, h_in_cell
    add     x0, x0, :lo12:h_in_cell
    str     wzr, [x0]
    adrp    x0, h_row_started
    add     x0, x0, :lo12:h_row_started
    str     wzr, [x0]
    adrp    x0, html_link_n
    add     x0, x0, :lo12:html_link_n
    str     wzr, [x0]
    adrp    x0, html_image_n
    add     x0, x0, :lo12:html_image_n
    str     wzr, [x0]
    adrp    x0, html_title_buf
    add     x0, x0, :lo12:html_title_buf
    strb    wzr, [x0]
    adrp    x0, html_title_len
    add     x0, x0, :lo12:html_title_len
    str     wzr, [x0]
    adrp    x0, html_bg_color
    add     x0, x0, :lo12:html_bg_color
    mov     w1, #-1
    str     w1, [x0]
    bl      html_cur_defaults
    bl      html_recount
    bl      html_reset_line_ctx
    bl      html_ext_layout_reset    // find/ancoras/formularios
html_main_loop:
    cmp     x19, x20
    b.ge    html_main_done
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.eq    html_main_tag
    // texto ate '<'
    mov     x21, x19
1:  cmp     x21, x20
    b.ge    2f
    ldrb    w0, [x21]
    cmp     w0, #'<'
    b.eq    2f
    add     x21, x21, #1
    b       1b
2:  adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    ldr     w0, [x0]
    cbnz    w0, 3f
    adrp    x0, h_in_head
    add     x0, x0, :lo12:h_in_head
    ldr     w0, [x0]
    cbz     w0, 4f
    adrp    x0, h_in_title
    add     x0, x0, :lo12:h_in_title
    ldr     w0, [x0]
    cbz     w0, 3f
4:  mov     x0, x19
    mov     x1, x21
    bl      html_add_text
3:  mov     x19, x21
    b       html_main_loop
html_main_tag:
    mov     x0, x19
    mov     x1, x20
    bl      html_scan_tag
    mov     w21, w0                 // tipo
    mov     w22, w1                 // id
    adrp    x0, h_tag_ptr
    add     x0, x0, :lo12:h_tag_ptr
    str     x2, [x0]
    adrp    x0, h_tag_end
    add     x0, x0, :lo12:h_tag_end
    str     x3, [x0]
    adrp    x0, h_next_ptr
    add     x0, x0, :lo12:h_next_ptr
    str     x4, [x0]
    mov     x23, x2
    mov     x24, x3
    mov     x25, x4
    cmp     w21, #0
    b.ne    1f
    // '<' literal
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, html_str_lt
    add     x0, x0, :lo12:html_str_lt
    mov     w1, #1
    bl      html_word_put
9:  mov     x19, x25
    b       html_main_loop
1:  cmp     w21, #3
    b.ne    2f
    mov     x19, x25
    b       html_main_loop
2:  cmp     w21, #5
    b.ne    3f
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     x0, x23
    mov     x1, x24
    bl      html_add_text
9:  mov     x19, x25
    b       html_main_loop
3:  // a saltar subarvore?
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    ldr     w0, [x0]
    cbz     w0, html_main_dispatch
    adrp    x0, h_skip_tag
    add     x0, x0, :lo12:h_skip_tag
    ldr     w0, [x0]
    cmp     w22, w0
    b.ne    9f
    cmp     w21, #2
    b.eq    4f
    cmp     w21, #1
    b.ne    9f
    mov     w0, w22
    bl      html_is_void
    cbnz    w0, 9f
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       9f
4:  adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
9:  mov     x19, x25
    b       html_main_loop
html_main_dispatch:
    cmp     w21, #2
    b.ne    1f
    mov     w0, w22
    bl      html_close_tag
    mov     x19, x25
    b       html_main_loop
1:  // button abre '[' (so marcador, sem formularios)
    cmp     w22, #46
    b.ne    2f
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbnz    w0, 2f
    bl      html_flush_word
    adrp    x0, html_str_lbracket
    add     x0, x0, :lo12:html_str_lbracket
    mov     w1, #1
    mov     w2, #1
    mov     w3, #-1
    bl      html_add_token
2:  mov     w0, w22
    bl      html_open_tag
    cmp     w21, #4                 // auto-fecho
    b.ne    9f
    mov     w0, w22
    bl      html_is_void
    cbnz    w0, 9f
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    ldr     w0, [x0]
    cbnz    w0, 9f                  // ja a saltar (ex select)
    mov     w0, w22
    bl      html_close_tag
9:  mov     x19, x25
    b       html_main_loop
html_main_done:
    bl      html_flush_word
    mov     w0, #0
    bl      html_flush_line
    adrp    x0, h_cur_y
    add     x0, x0, :lo12:h_cur_y
    ldr     w0, [x0]
    cbz     w0, 1f
    add     w0, w0, #8
1:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

html_measure_height:
    // x0 x1 w2 -> altura
    mov     w3, #0
    mov     w4, #0
    mov     w5, #0
    mov     w6, #0
    b       html_layout

html_draw:
    // x0 x1 w2=larg w3=x w4=y w5=scroll -> altura
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    mov     w3, w22
    mov     w4, w23
    mov     w5, w24
    mov     w6, #0
    bl      html_layout             // medir (bg/titulo)
    str     w0, [sp, #56]
    adrp    x0, html_bg_color
    add     x0, x0, :lo12:html_bg_color
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    1f
    mov     w0, w22
    sub     w1, w23, w24
    mov     w2, w21
    ldr     w3, [sp, #56]
    adrp    x4, html_bg_color
    add     x4, x4, :lo12:html_bg_color
    ldr     w4, [x4]
    bl      fill_rect
1:  mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    mov     w3, w22
    mov     w4, w23
    mov     w5, w24
    mov     w6, #1
    bl      html_layout
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- HTML -> texto simples ----------
// ht_putc: w0=byte (respeita cap, conta sempre)
ht_putc:
    adrp    x1, ht_len
    add     x1, x1, :lo12:ht_len
    ldr     w2, [x1]
    adrp    x3, ht_cap
    add     x3, x3, :lo12:ht_cap
    ldr     w3, [x3]
    sub     w3, w3, #1
    cmp     w2, w3
    b.ge    1f
    adrp    x3, ht_out
    add     x3, x3, :lo12:ht_out
    ldr     x3, [x3]
    strb    w0, [x3, x2]
1:  add     w2, w2, #1
    str     w2, [x1]
    ret

ht_puts:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    bl      ht_putc
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ht_newlines: w0=quantas (max total 2 seguidas, nao no inicio)
ht_newlines:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, ht_len
    add     x0, x0, :lo12:ht_len
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    ldr     w1, [x0]
1:  cmp     w1, w19
    b.ge    9f
    cmp     w1, #2
    b.ge    9f
    mov     w0, #10
    bl      ht_putc
    add     w1, w1, #1
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    str     w1, [x0]
    b       1b
9:  adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    str     wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

// ht_word: x0=bytes w1=len (palavra, com espaco pendente)
ht_word:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, ht_len
    add     x0, x0, :lo12:ht_len
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #' '
    bl      ht_putc
1:  adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    str     wzr, [x0]
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    str     wzr, [x0]
    mov     w0, #0
2:  cmp     w0, w20
    b.ge    9f
    ldrb    w1, [x19, x0]
    str     w0, [sp, #24]
    mov     w0, w1
    bl      ht_putc
    ldr     w0, [sp, #24]
    add     w0, w0, #1
    b       2b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

html_to_text:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    cbnz    x20, 1f
    mov     x0, x19
    bl      html_strlen
    mov     x20, x0
1:  add     x20, x19, x20
    adrp    x0, ht_out
    add     x0, x0, :lo12:ht_out
    str     x2, [x0]
    adrp    x0, ht_cap
    add     x0, x0, :lo12:ht_cap
    str     w3, [x0]
    adrp    x0, ht_len
    add     x0, x0, :lo12:ht_len
    str     wzr, [x0]
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    str     wzr, [x0]
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    str     wzr, [x0]
    adrp    x0, ht_skip_tag
    add     x0, x0, :lo12:ht_skip_tag
    str     wzr, [x0]
    adrp    x0, ht_skip_depth
    add     x0, x0, :lo12:ht_skip_depth
    str     wzr, [x0]
    adrp    x0, ht_list_depth
    add     x0, x0, :lo12:ht_list_depth
    str     wzr, [x0]
    adrp    x0, ht_link_href
    add     x0, x0, :lo12:ht_link_href
    strb    wzr, [x0]
    adrp    x0, ht_in_head
    add     x0, x0, :lo12:ht_in_head
    str     wzr, [x0]
ht_loop:
    cmp     x19, x20
    b.ge    ht_done
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.eq    ht_tag
    // texto ate '<'
    mov     x21, x19
1:  cmp     x21, x20
    b.ge    2f
    ldrb    w0, [x21]
    cmp     w0, #'<'
    b.eq    2f
    add     x21, x21, #1
    b       1b
2:  adrp    x0, ht_skip_depth
    add     x0, x0, :lo12:ht_skip_depth
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, ht_in_head
    add     x0, x0, :lo12:ht_in_head
    ldr     w0, [x0]
    cbnz    w0, 9f
    // palavras do trecho
    mov     x22, x19
ht_text_loop:
    cmp     x22, x21
    b.ge    9f
    ldrb    w0, [x22]
    cmp     w0, #'&'
    b.ne    3f
    add     x0, x22, #1
    mov     x1, x21
    adrp    x2, h_ent_buf
    add     x2, x2, :lo12:h_ent_buf
    bl      html_entity
    cbz     w1, 3f
    add     x22, x22, #1
    add     x22, x22, w1, uxtw
    mov     w23, w0                 // bytes da entidade
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    ldrb    w2, [x0]
    cmp     w2, #' '
    b.ne    4f
    cmp     w23, #1
    b.ne    4f
    b       ht_text_space
4:  mov     w1, w23
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    bl      ht_word
    b       ht_text_loop
3:  mov     x0, x22
    mov     x1, x21
    bl      html_utf8_decode
    add     x22, x22, w1, uxtw
    cmp     w0, #' '
    b.eq    ht_text_space
    cmp     w0, #9
    b.eq    ht_text_space
    cmp     w0, #10
    b.eq    ht_text_space
    cmp     w0, #13
    b.eq    ht_text_space
    cmp     w0, #0xA0
    b.eq    ht_text_space
    adrp    x1, h_ent_buf
    add     x1, x1, :lo12:h_ent_buf
    bl      html_utf8_encode
    mov     w1, w0
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    bl      ht_word_cont
    b       ht_text_loop
ht_text_space:
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    mov     w1, #1
    str     w1, [x0]
    b       ht_text_loop
9:  mov     x19, x21
    b       ht_loop
ht_tag:
    mov     x0, x19
    mov     x1, x20
    bl      html_scan_tag
    mov     w21, w0                 // tipo
    mov     w22, w1                 // id
    adrp    x0, h_tag_ptr
    add     x0, x0, :lo12:h_tag_ptr
    str     x2, [x0]
    adrp    x0, h_tag_end
    add     x0, x0, :lo12:h_tag_end
    str     x3, [x0]
    mov     x23, x4                 // proximo
    cmp     w21, #0
    b.ne    1f
    adrp    x0, ht_skip_depth
    add     x0, x0, :lo12:ht_skip_depth
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, html_str_lt
    add     x0, x0, :lo12:html_str_lt
    mov     w1, #1
    bl      ht_word_cont
9:  mov     x19, x23
    b       ht_loop
1:  cmp     w21, #3
    b.eq    9b
    cmp     w21, #5
    b.ne    2f
    mov     x19, x23
    b       ht_loop
2:  adrp    x0, ht_skip_depth
    add     x0, x0, :lo12:ht_skip_depth
    ldr     w0, [x0]
    cbz     w0, ht_dispatch
    adrp    x0, ht_skip_tag
    add     x0, x0, :lo12:ht_skip_tag
    ldr     w0, [x0]
    cmp     w22, w0
    b.ne    9f
    cmp     w21, #2
    b.eq    3f
    cmp     w21, #1
    b.ne    9f
    adrp    x0, ht_skip_depth
    add     x0, x0, :lo12:ht_skip_depth
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       9f
3:  adrp    x0, ht_skip_depth
    add     x0, x0, :lo12:ht_skip_depth
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
9:  mov     x19, x23
    b       ht_loop
ht_dispatch:
    cmp     w21, #2
    b.eq    ht_close
    bl      html_tag_hidden
    cbz     w0, 1f
    mov     w0, w22
    bl      html_is_void
    cbz     w0, ht_skip_start
    b       ht_next
1:
    // abertura
    cmp     w22, #2
    b.ne    1f
    adrp    x0, ht_in_head
    add     x0, x0, :lo12:ht_in_head
    mov     w1, #1
    str     w1, [x0]
    b       ht_next
1:  cmp     w22, #5
    b.eq    ht_skip_start
    cmp     w22, #6
    b.eq    ht_skip_start
    cmp     w22, #48
    b.eq    ht_skip_start
    cmp     w22, #52
    b.eq    ht_skip_start
    cmp     w22, #39                // br
    b.ne    2f
    mov     w0, #1
    bl      ht_newlines
    b       ht_next
2:  cmp     w22, #40                // hr
    b.ne    3f
    mov     w0, #2
    bl      ht_newlines
    adrp    x0, html_str_hrtext
    add     x0, x0, :lo12:html_str_hrtext
    bl      ht_puts
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    str     wzr, [x0]
    mov     w0, #2
    bl      ht_newlines
    b       ht_next
3:  cmp     w22, #41                // img
    b.ne    4f
    adrp    x0, html_at_alt
    add     x0, x0, :lo12:html_at_alt
    bl      html_attr
    adrp    x0, html_str_imgtext
    add     x0, x0, :lo12:html_str_imgtext
    mov     w1, #9
    bl      ht_word
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    ldrb    w0, [x0]
    cbz     w0, 5f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      ht_puts
5:  mov     w0, #']'
    bl      ht_putc
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    mov     w1, #1
    str     w1, [x0]
    b       ht_next
4:  cmp     w22, #10                // a
    b.ne    6f
    adrp    x0, html_at_href
    add     x0, x0, :lo12:html_at_href
    bl      html_attr
    adrp    x0, ht_link_href
    add     x0, x0, :lo12:ht_link_href
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #256
    bl      html_strcpy
    b       ht_next
6:  cmp     w22, #27
    b.eq    ht_list_open
    cmp     w22, #28
    b.eq    ht_list_open
    cmp     w22, #29
    b.eq    ht_li_open
    cmp     w22, #35
    b.eq    ht_cell_open
    cmp     w22, #36
    b.eq    ht_cell_open
    cmp     w22, #34
    b.eq    ht_row_open
    // blocos
    cmp     w22, #8
    b.eq    ht_block2
    cmp     w22, #20
    b.eq    ht_block2
    cmp     w22, #19
    b.eq    ht_block2
    cmp     w22, #33
    b.eq    ht_block2
    cmp     w22, #21
    b.lt    7f
    cmp     w22, #26
    b.le    ht_block2
7:  cmp     w22, #7
    b.eq    ht_block1
    cmp     w22, #55
    b.eq    ht_block1
    cmp     w22, #30
    b.eq    ht_block1
    cmp     w22, #31
    b.eq    ht_block1
    cmp     w22, #32
    b.eq    ht_block1
    cmp     w22, #37
    b.eq    ht_block1
    cmp     w22, #43
    b.eq    ht_block1
    cmp     w22, #51
    b.eq    ht_block1
    cmp     w22, #54
    b.eq    ht_block1
    b       ht_next
ht_block2:
    mov     w0, #2
    bl      ht_newlines
    b       ht_next
ht_block1:
    mov     w0, #1
    bl      ht_newlines
    b       ht_next
ht_list_open:
    mov     w0, #1
    bl      ht_newlines
    adrp    x0, ht_list_depth
    add     x0, x0, :lo12:ht_list_depth
    ldr     w1, [x0]
    cmp     w1, #8
    b.ge    ht_next
    adrp    x0, ht_list_type
    add     x0, x0, :lo12:ht_list_type
    strb    w22, [x0, x1]
    adrp    x0, ht_list_count
    add     x0, x0, :lo12:ht_list_count
    str     wzr, [x0, w1, uxtw #2]
    cmp     w22, #28
    b.ne    1f
    adrp    x0, html_at_start
    add     x0, x0, :lo12:html_at_start
    bl      html_attr
    cbz     w0, 1f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_uint
    sub     w0, w0, #1
    adrp    x1, ht_list_depth
    add     x1, x1, :lo12:ht_list_depth
    ldr     w1, [x1]
    adrp    x2, ht_list_count
    add     x2, x2, :lo12:ht_list_count
    str     w0, [x2, w1, uxtw #2]
1:  adrp    x0, ht_list_depth
    add     x0, x0, :lo12:ht_list_depth
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       ht_next
ht_li_open:
    mov     w0, #1
    bl      ht_newlines
    adrp    x0, ht_list_depth
    add     x0, x0, :lo12:ht_list_depth
    ldr     w24, [x0]
    // recuo
    mov     w25, #1
1:  cmp     w25, w24
    b.ge    2f
    mov     w0, #' '
    bl      ht_putc
    mov     w0, #' '
    bl      ht_putc
    add     w25, w25, #1
    b       1b
2:  cbz     w24, 3f
    sub     w24, w24, #1
    adrp    x0, ht_list_type
    add     x0, x0, :lo12:ht_list_type
    ldrb    w0, [x0, x24]
    cmp     w0, #28
    b.ne    3f
    adrp    x0, ht_list_count
    add     x0, x0, :lo12:ht_list_count
    ldr     w1, [x0, w24, uxtw #2]
    add     w1, w1, #1
    str     w1, [x0, w24, uxtw #2]
    // numero decimal simples
    mov     w0, w1
    bl      ht_put_dec
    mov     w0, #'.'
    bl      ht_putc
    mov     w0, #' '
    bl      ht_putc
    b       4f
3:  mov     w0, #'-'
    bl      ht_putc
    mov     w0, #' '
    bl      ht_putc
4:  adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    str     wzr, [x0]
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    str     wzr, [x0]
    b       ht_next
ht_cell_open:
    adrp    x0, ht_len
    add     x0, x0, :lo12:ht_len
    ldr     w0, [x0]
    cbz     w0, ht_next
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    ldr     w0, [x0]
    cbnz    w0, ht_next
    mov     w0, #9                  // tab entre celulas
    bl      ht_putc
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    str     wzr, [x0]
    b       ht_next
ht_row_open:
    mov     w0, #1
    bl      ht_newlines
    b       ht_next
ht_skip_start:
    adrp    x0, ht_skip_tag
    add     x0, x0, :lo12:ht_skip_tag
    str     w22, [x0]
    adrp    x0, ht_skip_depth
    add     x0, x0, :lo12:ht_skip_depth
    mov     w1, #1
    str     w1, [x0]
    b       ht_next
ht_close:
    cmp     w22, #2
    b.ne    1f
    adrp    x0, ht_in_head
    add     x0, x0, :lo12:ht_in_head
    str     wzr, [x0]
    b       ht_next
1:  cmp     w22, #10
    b.ne    2f
    adrp    x0, ht_link_href
    add     x0, x0, :lo12:ht_link_href
    ldrb    w0, [x0]
    cbz     w0, ht_next
    // " (url)" se nao for ancora/mailto igual ao texto
    adrp    x0, ht_link_href
    add     x0, x0, :lo12:ht_link_href
    ldrb    w0, [x0]
    cmp     w0, #'#'
    b.eq    3f
    mov     w0, #' '
    bl      ht_putc
    mov     w0, #'('
    bl      ht_putc
    adrp    x0, ht_link_href
    add     x0, x0, :lo12:ht_link_href
    bl      ht_puts
    mov     w0, #')'
    bl      ht_putc
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    str     wzr, [x0]
3:  adrp    x0, ht_link_href
    add     x0, x0, :lo12:ht_link_href
    strb    wzr, [x0]
    b       ht_next
2:  cmp     w22, #27
    b.eq    ht_list_close
    cmp     w22, #28
    b.eq    ht_list_close
    cmp     w22, #8
    b.eq    ht_block2
    cmp     w22, #20
    b.eq    ht_block2
    cmp     w22, #19
    b.eq    ht_block2
    cmp     w22, #33
    b.eq    ht_block2
    cmp     w22, #21
    b.lt    4f
    cmp     w22, #26
    b.le    ht_block2
4:  cmp     w22, #7
    b.eq    ht_block1
    cmp     w22, #29
    b.eq    ht_block1
    cmp     w22, #34
    b.eq    ht_block1
    cmp     w22, #55
    b.eq    ht_block1
    cmp     w22, #37
    b.eq    ht_block1
    b       ht_next
ht_list_close:
    adrp    x0, ht_list_depth
    add     x0, x0, :lo12:ht_list_depth
    ldr     w1, [x0]
    cbz     w1, ht_next
    sub     w1, w1, #1
    str     w1, [x0]
    mov     w0, #1
    bl      ht_newlines
    b       ht_next
ht_next:
    cmp     w21, #4
    b.ne    1f
    mov     w0, w22
    bl      html_is_void
    cbnz    w0, 1f
    // auto-fecho de nao-void: fechar ja (so listas/blocos)
    cmp     w22, #27
    b.eq    ht_list_close
    cmp     w22, #28
    b.eq    ht_list_close
1:  mov     x19, x23
    b       ht_loop
ht_done:
    mov     w0, #1
    bl      ht_newlines
    adrp    x0, ht_out
    add     x0, x0, :lo12:ht_out
    ldr     x0, [x0]
    adrp    x1, ht_len
    add     x1, x1, :lo12:ht_len
    ldr     w1, [x1]
    adrp    x2, ht_cap
    add     x2, x2, :lo12:ht_cap
    ldr     w2, [x2]
    sub     w2, w2, #1
    cmp     w1, w2
    b.le    1f
    mov     w1, w2
1:  strb    wzr, [x0, x1]
    mov     w0, w1
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ht_word_cont: como ht_word mas sem espaco (continuacao)
ht_word_cont:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, ht_len
    add     x0, x0, :lo12:ht_len
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #' '
    bl      ht_putc
1:  adrp    x0, ht_pending_space
    add     x0, x0, :lo12:ht_pending_space
    str     wzr, [x0]
    adrp    x0, ht_nl_run
    add     x0, x0, :lo12:ht_nl_run
    str     wzr, [x0]
    mov     w0, #0
2:  cmp     w0, w20
    b.ge    9f
    ldrb    w1, [x19, x0]
    str     w0, [sp, #24]
    mov     w0, w1
    bl      ht_putc
    ldr     w0, [sp, #24]
    add     w0, w0, #1
    b       2b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ht_put_dec: w0=valor
ht_put_dec:
    stp     x19, x30, [sp, #-32]!
    sub     sp, sp, #16
    add     x1, sp, #15
    strb    wzr, [x1]
    cbnz    w0, 1f
    sub     x1, x1, #1
    mov     w2, #'0'
    strb    w2, [x1]
    b       3f
1:  cbz     w0, 3f
    mov     w2, #10
    udiv    w3, w0, w2
    msub    w4, w3, w2, w0
    add     w4, w4, #'0'
    sub     x1, x1, #1
    strb    w4, [x1]
    mov     w0, w3
    b       1b
3:  mov     x0, x1
    bl      ht_puts
    add     sp, sp, #16
    ldp     x19, x30, [sp], #32
    ret


// html_contains_ci: x0=texto x1=agulha -> w0=1 se contem
html_contains_ci:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x20
    bl      html_strlen
    mov     w21, w0
    mov     w22, #0
1:  ldrb    w0, [x19, x22]
    cbz     w0, 8f
    add     x0, x19, w22, uxtw
    mov     x1, x20
    mov     w2, w21
    bl      html_prefix_ci
    cbnz    w0, 9f
    add     w22, w22, #1
    b       1b
8:  mov     w0, #0
    b       10f
9:  mov     w0, #1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// html_tag_hidden: -> w0=1 se style display:none ou
// visibility:hidden ou atributo hidden (tag atual)
html_tag_hidden:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    adrp    x0, html_at_hidden
    add     x0, x0, :lo12:html_at_hidden
    bl      html_attr
    cbnz    w0, 9f
    adrp    x0, html_at_style
    add     x0, x0, :lo12:html_at_style
    bl      html_attr
    cbz     w0, 8f
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #512
    bl      html_strcpy
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    adrp    x1, html_css_display
    add     x1, x1, :lo12:html_css_display
    bl      html_contains_ci
    cbz     w0, 1f
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    adrp    x1, html_str_none
    add     x1, x1, :lo12:html_str_none
    bl      html_contains_ci
    cbnz    w0, 9f
1:  adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    adrp    x1, html_css_vis
    add     x1, x1, :lo12:html_css_vis
    bl      html_contains_ci
    cbz     w0, 8f
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    adrp    x1, html_str_hidden
    add     x1, x1, :lo12:html_str_hidden
    bl      html_contains_ci
    cbnz    w0, 9f
8:  mov     w0, #0
    b       10f
9:  mov     w0, #1
10: ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// ---------- documento rico (hdoc) ----------
// atributo 16B/byte: estilo@0 tamanho@1 bloco@2 alinh@3
// cor@4 link@8(i32,-1 nenhum)
.equ HDOC_MAX, 8192
.equ HDOC_MAX_LINKS, 32

hdoc_clear:
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    str     wzr, [x0]
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     wzr, [x0]
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    str     wzr, [x0]
    adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    str     wzr, [x0]
    adrp    x0, hdoc_cur_align
    add     x0, x0, :lo12:hdoc_cur_align
    str     wzr, [x0]
    adrp    x0, hdoc_cur_color
    add     x0, x0, :lo12:hdoc_cur_color
    movz    w1, #12859
    movk    w1, #23, lsl #16
    str     w1, [x0]
    adrp    x0, hdoc_link_n
    add     x0, x0, :lo12:hdoc_link_n
    str     wzr, [x0]
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    strb    wzr, [x0]
    ret

hdoc_len_fn:
hdoc_get_len:
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    ret

// hdoc_set_cursor: w0=posicao (limitada ao documento)
hdoc_set_cursor:
    adrp    x1, hdoc_len
    add     x1, x1, :lo12:hdoc_len
    ldr     w1, [x1]
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, w1
    b.le    2f
    mov     w0, w1
2:  adrp    x1, hdoc_cursor
    add     x1, x1, :lo12:hdoc_cursor
    str     w0, [x1]
    adrp    x1, hdoc_anchor
    add     x1, x1, :lo12:hdoc_anchor
    mov     w0, #-1
    str     w0, [x1]
    b       hd_sync_cur

hdoc_get_cursor:
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w0, [x0]
    ret

// hd_attr_ptr: w0=pos -> x0=ptr atributo
hd_attr_ptr:
    adrp    x1, hdoc_attr
    add     x1, x1, :lo12:hdoc_attr
    add     x0, x1, w0, uxtw #4
    ret

// hd_write_cur_attr: x0=ptr atributo (estilo de escrita)
hd_write_cur_attr:
    adrp    x1, hdoc_cur_style
    add     x1, x1, :lo12:hdoc_cur_style
    ldr     w1, [x1]
    strb    w1, [x0]
    adrp    x1, hdoc_cur_size
    add     x1, x1, :lo12:hdoc_cur_size
    ldr     w1, [x1]
    strb    w1, [x0, #1]
    adrp    x1, hdoc_cur_block
    add     x1, x1, :lo12:hdoc_cur_block
    ldr     w1, [x1]
    strb    w1, [x0, #2]
    adrp    x1, hdoc_cur_align
    add     x1, x1, :lo12:hdoc_cur_align
    ldr     w1, [x1]
    strb    w1, [x0, #3]
    adrp    x1, hdoc_cur_color
    add     x1, x1, :lo12:hdoc_cur_color
    ldr     w1, [x1]
    str     w1, [x0, #4]
    mov     w1, #-1
    str     w1, [x0, #8]
    str     wzr, [x0, #12]
    ret

// hd_insert: x0=bytes w1=len (no cursor, estilo de escrita)
// -> w0=bytes inseridos
hd_insert:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w21, [x0]
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w22, [x0]
    // limitar ao espaco
    mov     w0, #HDOC_MAX
    sub     w0, w0, w21
    cmp     w20, w0
    b.le    1f
    mov     w20, w0
1:  cmp     w20, #0
    b.le    hd_insert_done
    // deslocar texto e atributos para a frente
    sub     w23, w21, w22           // bytes a mover
    mov     w24, w23
2:  cbz     w24, 3f
    sub     w24, w24, #1
    add     w0, w22, w24
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w2, [x1, x0]
    add     w0, w0, w20
    strb    w2, [x1, x0]
    // atributo 16B
    add     w0, w22, w24
    lsl     w0, w0, #4
    adrp    x1, hdoc_attr
    add     x1, x1, :lo12:hdoc_attr
    add     x1, x1, w0, uxtw
    ldr     x2, [x1]
    ldr     x3, [x1, #8]
    lsl     w0, w20, #4
    add     x1, x1, w0, uxtw
    str     x2, [x1]
    str     x3, [x1, #8]
    b       2b
3:  mov     w24, #0
4:  cmp     w24, w20
    b.ge    5f
    ldrb    w0, [x19, x24]
    add     w1, w22, w24
    adrp    x2, hdoc_text
    add     x2, x2, :lo12:hdoc_text
    strb    w0, [x2, x1]
    add     w0, w22, w24
    bl      hd_attr_ptr
    bl      hd_write_cur_attr
    add     w24, w24, #1
    b       4b
5:  add     w21, w21, w20
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    str     w21, [x0]
    add     w22, w22, w20
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     w22, [x0]
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    strb    wzr, [x0, x21]
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    mov     w1, #-1
    str     w1, [x0]
hd_insert_done:
    mov     w0, w20
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// hd_delete_range: w0=inicio w1=fim (excl)
hd_delete_range:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    cmp     w20, w19
    b.le    9f
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w21, [x0]
    sub     w22, w20, w19           // apagados
    mov     w0, w20
1:  cmp     w0, w21
    b.ge    2f
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w2, [x1, x0]
    sub     w3, w0, w22
    strb    w2, [x1, x3]
    lsl     w3, w0, #4
    adrp    x1, hdoc_attr
    add     x1, x1, :lo12:hdoc_attr
    add     x1, x1, w3, uxtw
    ldr     x2, [x1]
    ldr     x3, [x1, #8]
    lsl     w3, w22, #4
    sub     x1, x1, w3, uxtw
    str     x2, [x1]
    str     x3, [x1, #8]
    add     w0, w0, #1
    b       1b
2:  sub     w21, w21, w22
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    str     w21, [x0]
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    strb    wzr, [x0, x21]
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     w19, [x0]
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    mov     w1, #-1
    str     w1, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// hd_selection: -> w0=inicio w1=fim w2=1 se ha selecao
hd_selection:
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    8f
    adrp    x1, hdoc_cursor
    add     x1, x1, :lo12:hdoc_cursor
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    8f
    b.lt    1f
    mov     w2, w0
    mov     w0, w1
    mov     w1, w2
1:  mov     w2, #1
    ret
8:  adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w0, [x0]
    mov     w1, w0
    mov     w2, #0
    ret

// hd_sync_cur: estilo de escrita = atributo no cursor
// (carater anterior, ou seguinte no inicio)
hd_sync_cur:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w19, [x0]
    cbz     w19, 1f
    sub     w19, w19, #1
1:  adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    cmp     w19, w0
    b.lt    2f
    sub     w19, w0, #1
2:  mov     w0, w19
    bl      hd_attr_ptr
    mov     x19, x0
    ldrb    w1, [x19]
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    str     w1, [x0]
    ldrb    w1, [x19, #1]
    adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    str     w1, [x0]
    ldrb    w1, [x19, #2]
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    str     w1, [x0]
    ldrb    w1, [x19, #3]
    adrp    x0, hdoc_cur_align
    add     x0, x0, :lo12:hdoc_cur_align
    str     w1, [x0]
    ldr     w1, [x19, #4]
    adrp    x0, hdoc_cur_color
    add     x0, x0, :lo12:hdoc_cur_color
    str     w1, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

hdoc_style_at_cursor:
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w0, [x0]
    ret

hdoc_block_at_cursor:
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    ldr     w0, [x0]
    ret

// hdoc_insert_text: x0=str
hdoc_insert_text:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      hd_selection
    cbz     w2, 1f
    bl      hd_delete_range
1:  mov     x0, x19
    bl      html_strlen
    mov     w1, w0
    mov     x0, x19
    bl      hd_insert
    ldp     x19, x30, [sp], #16
    ret

// hdoc_toggle: w0=bit
hdoc_toggle:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    bl      hd_selection
    cbz     w2, 5f
    mov     w20, w0
    mov     w21, w1
    // todos tem o bit? entao tira; senao poe
    mov     w22, #1
    mov     w0, w20
1:  cmp     w0, w21
    b.ge    2f
    str     w0, [sp, #40]
    bl      hd_attr_ptr
    ldrb    w1, [x0]
    tst     w1, w19
    b.ne    3f
    mov     w22, #0
3:  ldr     w0, [sp, #40]
    add     w0, w0, #1
    b       1b
2:  mov     w0, w20
4:  cmp     w0, w21
    b.ge    6f
    str     w0, [sp, #40]
    bl      hd_attr_ptr
    ldrb    w1, [x0]
    cbz     w22, 7f
    bic     w1, w1, w19
    b       8f
7:  orr     w1, w1, w19
8:  strb    w1, [x0]
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    b       4b
6:  bl      hd_sync_cur
    b       9f
5:  adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    eor     w1, w1, w19
    str     w1, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// hd_para_range: -> w0=inicio paragrafo w1=fim (sem \n final)
// (selecao alarga para os paragrafos tocados)
hd_para_range:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      hd_selection
    mov     w19, w0
    mov     w20, w1
    cbz     w2, 1f
    sub     w20, w20, #1
1:  // recuar ate \n
2:  cbz     w19, 3f
    sub     w0, w19, #1
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w0, [x1, x0]
    cmp     w0, #10
    b.eq    3f
    sub     w19, w19, #1
    b       2b
3:  adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w1, [x0]
4:  cmp     w20, w1
    b.ge    5f
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    ldrb    w0, [x0, x20]
    cmp     w0, #10
    b.eq    5f
    add     w20, w20, #1
    b       4b
5:  mov     w0, w19
    mov     w1, w20
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// hdoc_set_block: w0=bloco
hdoc_set_block:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    str     w19, [x0]
    // titulo implica tamanho
    cmp     w19, #1
    b.lt    1f
    cmp     w19, #2
    b.le    2f
    cmp     w19, #4
    b.le    3f
    cmp     w19, #6
    b.le    4f
    b       1f
2:  adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    mov     w1, #2
    str     w1, [x0]
    b       5f
3:  adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    mov     w1, #1
    str     w1, [x0]
    b       5f
4:  adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    str     wzr, [x0]
    b       5f
1:  adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    mov     w1, #1
    str     w1, [x0]
5:  bl      hd_para_range
    mov     w20, w0
    mov     w21, w1
    cmp     w20, w21
    b.ge    9f
6:  cmp     w20, w21
    b.ge    9f
    mov     w0, w20
    bl      hd_attr_ptr
    strb    w19, [x0, #2]
    adrp    x1, hdoc_cur_size
    add     x1, x1, :lo12:hdoc_cur_size
    ldr     w1, [x1]
    strb    w1, [x0, #1]
    cmp     w19, #1
    b.lt    7f
    cmp     w19, #6
    b.gt    7f
    ldrb    w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    strb    w1, [x0]
7:  add     w20, w20, #1
    b       6b
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

hdoc_set_align:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    adrp    x0, hdoc_cur_align
    add     x0, x0, :lo12:hdoc_cur_align
    str     w19, [x0]
    bl      hd_para_range
    mov     w20, w0
    mov     w21, w1
1:  cmp     w20, w21
    b.ge    9f
    mov     w0, w20
    bl      hd_attr_ptr
    strb    w19, [x0, #3]
    add     w20, w20, #1
    b       1b
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

hdoc_set_color:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    adrp    x0, hdoc_cur_color
    add     x0, x0, :lo12:hdoc_cur_color
    str     w19, [x0]
    bl      hd_selection
    cbz     w2, 9f
    mov     w20, w0
    mov     w21, w1
1:  cmp     w20, w21
    b.ge    9f
    mov     w0, w20
    bl      hd_attr_ptr
    str     w19, [x0, #4]
    add     w20, w20, #1
    b       1b
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// hdoc_insert_link: x0=url
hdoc_insert_link:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, hdoc_link_n
    add     x0, x0, :lo12:hdoc_link_n
    ldr     w20, [x0]
    cmp     w20, #HDOC_MAX_LINKS
    b.ge    9f
    adrp    x0, hdoc_links
    add     x0, x0, :lo12:hdoc_links
    mov     w1, #160
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, #160
    bl      html_strcpy
    add     w1, w20, #1
    adrp    x0, hdoc_link_n
    add     x0, x0, :lo12:hdoc_link_n
    str     w1, [x0]
    bl      hd_selection
    cbnz    w2, 1f
    // sem selecao: inserir o URL como texto
    mov     x0, x19
    bl      html_strlen
    mov     w21, w0                 // len
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w22, [x0]               // inicio
    mov     x0, x19
    mov     w1, w21
    bl      hd_insert
    mov     w0, w22
    add     w1, w22, w21
    b       2f
1:  // w0..w1 selecao
2:  mov     w21, w0
    mov     w22, w1
3:  cmp     w21, w22
    b.ge    9f
    mov     w0, w21
    bl      hd_attr_ptr
    str     w20, [x0, #8]
    ldrb    w1, [x0]
    orr     w1, w1, #HTML_ST_UNDER
    strb    w1, [x0]
    movz    w1, #23178
    movk    w1, #14, lsl #16
    str     w1, [x0, #4]
    add     w21, w21, #1
    b       3b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

hdoc_select_all:
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    str     wzr, [x0]
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    adrp    x1, hdoc_cursor
    add     x1, x1, :lo12:hdoc_cursor
    str     w0, [x1]
    ret

// hdoc_key: w0=tecla -> w0=1 se mudou
hdoc_key:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #1                 // Ctrl-A
    b.ne    1f
    bl      hdoc_select_all
    mov     w0, #1
    b       hd_key_ret
1:  cmp     w19, #21                // Ctrl-U
    b.ne    2f
    mov     w0, #HTML_ST_UNDER
    bl      hdoc_toggle
    mov     w0, #1
    b       hd_key_ret
2:  cmp     w19, #8
    b.eq    hd_key_back
    cmp     w19, #127
    b.eq    hd_key_back
    cmp     w19, #13
    b.eq    hd_key_enter
    cmp     w19, #10
    b.eq    hd_key_enter
    cmp     w19, #258               // esquerda
    b.eq    hd_key_left
    cmp     w19, #259               // direita
    b.eq    hd_key_right
    cmp     w19, #256               // cima
    b.eq    hd_key_up
    cmp     w19, #257               // baixo
    b.eq    hd_key_down
    cmp     w19, #32
    b.lt    hd_key_none
    cmp     w19, #255
    b.gt    hd_key_none
    // carater imprimivel (byte ASCII/Latin-1)
    bl      hd_selection
    cbz     w2, 3f
    bl      hd_delete_range
3:  strb    w19, [sp, #32]
    add     x0, sp, #32
    mov     w1, #1
    bl      hd_insert
    mov     w0, #1
    b       hd_key_ret
hd_key_back:
    bl      hd_selection
    cbz     w2, 1f
    bl      hd_delete_range
    bl      hd_sync_cur
    mov     w0, #1
    b       hd_key_ret
1:  adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w20, [x0]
    cbz     w20, hd_key_none
    sub     w0, w20, #1
    // recuar sobre continuacoes UTF-8
2:  cbz     w0, 3f
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w1, [x1, x0]
    and     w1, w1, #0xC0
    cmp     w1, #0x80
    b.ne    3f
    sub     w0, w0, #1
    b       2b
3:  mov     w1, w20
    bl      hd_delete_range
    bl      hd_sync_cur
    mov     w0, #1
    b       hd_key_ret
hd_key_enter:
    bl      hd_selection
    cbz     w2, 1f
    bl      hd_delete_range
1:  mov     w0, #10
    strb    w0, [sp, #32]
    add     x0, sp, #32
    mov     w1, #1
    bl      hd_insert
    // apos titulo/citacao volta a paragrafo; item continua
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    ldr     w1, [x0]
    cmp     w1, #1
    b.lt    2f
    cmp     w1, #6
    b.le    3f
    cmp     w1, #9
    b.ne    2f
3:  str     wzr, [x0]
    adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    mov     w1, #1
    str     w1, [x0]
2:  mov     w0, #1
    b       hd_key_ret
hd_key_left:
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w20, [x0]
    cbz     w20, hd_key_none
    sub     w20, w20, #1
1:  cbz     w20, 2f
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w1, [x1, x20]
    and     w1, w1, #0xC0
    cmp     w1, #0x80
    b.ne    2f
    sub     w20, w20, #1
    b       1b
2:  adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     w20, [x0]
    bl      hd_sync_cur
    mov     w0, #1
    b       hd_key_ret
hd_key_right:
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w20, [x0]
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    hd_key_none
    add     w20, w20, #1
1:  adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    2f
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w1, [x1, x20]
    and     w1, w1, #0xC0
    cmp     w1, #0x80
    b.ne    2f
    add     w20, w20, #1
    b       1b
2:  adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     w20, [x0]
    bl      hd_sync_cur
    mov     w0, #1
    b       hd_key_ret
hd_key_up:
    mov     w20, #-1
    b       hd_key_vert
hd_key_down:
    mov     w20, #1
hd_key_vert:
    // coluna = cursor - inicio da linha; alvo linha +-1
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w21, [x0]
    mov     w0, w21
1:  cbz     w0, 2f
    sub     w1, w0, #1
    adrp    x2, hdoc_text
    add     x2, x2, :lo12:hdoc_text
    ldrb    w1, [x2, x1]
    cmp     w1, #10
    b.eq    2f
    sub     w0, w0, #1
    b       1b
2:  sub     w1, w21, w0             // coluna
    str     w1, [sp, #32]
    cmp     w20, #0
    b.gt    3f
    // cima: inicio da linha anterior
    cbz     w0, hd_key_none
    sub     w0, w0, #1             // o \n
    mov     w21, w0
4:  cbz     w21, 5f
    sub     w1, w21, #1
    adrp    x2, hdoc_text
    add     x2, x2, :lo12:hdoc_text
    ldrb    w1, [x2, x1]
    cmp     w1, #10
    b.eq    5f
    sub     w21, w21, #1
    b       4b
5:  b       6f
3:  // baixo: depois do proximo \n
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    mov     w21, w21
7:  cmp     w21, w0
    b.ge    hd_key_none
    adrp    x2, hdoc_text
    add     x2, x2, :lo12:hdoc_text
    ldrb    w1, [x2, x21]
    add     w21, w21, #1
    cmp     w1, #10
    b.ne    7b
6:  // avancar coluna sem passar fim da linha
    ldr     w1, [sp, #32]
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
8:  cbz     w1, 9f
    cmp     w21, w0
    b.ge    9f
    adrp    x2, hdoc_text
    add     x2, x2, :lo12:hdoc_text
    ldrb    w2, [x2, x21]
    cmp     w2, #10
    b.eq    9f
    add     w21, w21, #1
    sub     w1, w1, #1
    b       8b
9:  adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     w21, [x0]
    bl      hd_sync_cur
    mov     w0, #1
    b       hd_key_ret
hd_key_none:
    mov     w0, #0
hd_key_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- desenho/clique do documento rico ----------
// hd_seg_width: w0=inicio w1=fim -> w0=largura (attr do inicio)
hd_seg_width:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    sub     w2, w20, w19
    cmp     w2, #71
    b.le    1f
    mov     w2, #71
1:  adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     w3, #0
2:  cmp     w3, w2
    b.ge    3f
    add     w4, w19, w3
    adrp    x5, hdoc_text
    add     x5, x5, :lo12:hdoc_text
    ldrb    w4, [x5, x4]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       2b
3:  strb    wzr, [x0, x3]
    mov     w0, w19
    bl      hd_attr_ptr
    ldrb    w21, [x0, #1]           // tamanho
    ldrb    w2, [x0]
    and     w2, w2, #HTML_ST_BOLD
    adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     w1, w21
    bl      html_text_width
    // segmentos longos partidos antes; largura aprox ok
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// hd_next_seg: w0=pos w1=fim paragrafo
// -> w0=inicio(-1 fim) w1=fim w2=espaco_antes w3=proxima pos
hd_next_seg:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, #0                 // espaco antes
1:  cmp     w19, w20
    b.ge    8f
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    ldrb    w0, [x0, x19]
    cmp     w0, #' '
    b.eq    2f
    cmp     w0, #9
    b.ne    3f
2:  mov     w21, #1
    add     w19, w19, #1
    b       1b
3:  mov     w22, w19                // fim segmento
    mov     w0, w19
    bl      hd_attr_ptr
    ldr     x2, [x0]                // estilo/tam/bloco/alinh+cor
    ldr     w3, [x0, #8]            // link
    str     x2, [sp, #40]
    str     w3, [sp, #48]
4:  cmp     w22, w20
    b.ge    7f
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    ldrb    w0, [x0, x22]
    cmp     w0, #' '
    b.eq    7f
    cmp     w0, #9
    b.eq    7f
    mov     w0, w22
    bl      hd_attr_ptr
    ldr     x2, [x0]
    ldr     x3, [sp, #40]
    // comparar estilo/tamanho/cor (bytes 0,1,4..7): mascara
    eor     x2, x2, x3
    movz    x3, #65535
    movk    x3, #65535, lsl #32
    movk    x3, #65535, lsl #48
    tst     x2, x3
    b.ne    7f
    ldr     w2, [x0, #8]
    ldr     w3, [sp, #48]
    cmp     w2, w3
    b.ne    7f
    add     w22, w22, #1
    b       4b
7:  mov     w0, w19
    mov     w1, w22
    mov     w2, w21
    mov     w3, w22
    b       9f
8:  mov     w0, #-1
    mov     w1, w20
    mov     w2, w21
    mov     w3, w20
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// hd_layout: w0=x w1=y w2=largura w3=altura vista w4=scroll
// w5=modo (0 desenhar, 1 clique em hd_click_x/y relativos
// a origem) -> w0=altura total w1=y cursor (documento)
hd_layout:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x6, hd_x
    add     x6, x6, :lo12:hd_x
    str     w0, [x6]
    adrp    x6, hd_y
    add     x6, x6, :lo12:hd_y
    str     w1, [x6]
    adrp    x6, hd_w
    add     x6, x6, :lo12:hd_w
    str     w2, [x6]
    adrp    x6, hd_view_h
    add     x6, x6, :lo12:hd_view_h
    str     w3, [x6]
    adrp    x6, hd_scroll
    add     x6, x6, :lo12:hd_scroll
    str     w4, [x6]
    adrp    x6, hd_mode
    add     x6, x6, :lo12:hd_mode
    str     w5, [x6]
    adrp    x6, hd_cursor_x
    add     x6, x6, :lo12:hd_cursor_x
    str     wzr, [x6]
    adrp    x6, hd_cursor_y
    add     x6, x6, :lo12:hd_cursor_y
    str     wzr, [x6]
    adrp    x6, hd_click_pos
    add     x6, x6, :lo12:hd_click_pos
    adrp    x7, hdoc_cursor
    add     x7, x7, :lo12:hdoc_cursor
    ldr     w7, [x7]
    str     w7, [x6]
    mov     w19, #0                 // pos paragrafo
    mov     w20, #0                 // y documento
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w28, [x0]
hd_para_loop:
    mov     w21, w19
1:  cmp     w21, w28
    b.ge    2f
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    ldrb    w0, [x0, x21]
    cmp     w0, #10
    b.eq    2f
    add     w21, w21, #1
    b       1b
2:  adrp    x0, hd_para_start
    add     x0, x0, :lo12:hd_para_start
    str     w19, [x0]
    adrp    x0, hd_para_end
    add     x0, x0, :lo12:hd_para_end
    str     w21, [x0]
    cmp     w19, w28
    b.lt    3f
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    ldr     w22, [x0]
    adrp    x0, hdoc_cur_align
    add     x0, x0, :lo12:hdoc_cur_align
    ldr     w23, [x0]
    adrp    x0, hdoc_cur_size
    add     x0, x0, :lo12:hdoc_cur_size
    ldr     w24, [x0]
    b       4f
3:  mov     w0, w19
    bl      hd_attr_ptr
    ldrb    w22, [x0, #2]
    ldrb    w23, [x0, #3]
    ldrb    w24, [x0, #1]
4:  adrp    x0, hd_para_block
    add     x0, x0, :lo12:hd_para_block
    str     w22, [x0]
    adrp    x0, hd_para_align
    add     x0, x0, :lo12:hd_para_align
    str     w23, [x0]
    mov     w25, #0
    cmp     w22, #7
    b.eq    5f
    cmp     w22, #8
    b.eq    5f
    cmp     w22, #9
    b.ne    6f
    mov     w25, #20
    b       6f
5:  mov     w25, #28
6:  adrp    x0, hd_para_indent
    add     x0, x0, :lo12:hd_para_indent
    str     w25, [x0]
    // numero ol
    mov     w26, #1
    cmp     w22, #8
    b.ne    7f
    mov     w0, w19
8:  cbz     w0, 7f
    sub     w0, w0, #1
    cbz     w0, 7f
    mov     w1, w0
9:  cbz     w1, 10f
    sub     w2, w1, #1
    adrp    x3, hdoc_text
    add     x3, x3, :lo12:hdoc_text
    ldrb    w2, [x3, x2]
    cmp     w2, #10
    b.eq    10f
    sub     w1, w1, #1
    b       9b
10: str     w0, [sp, #88]
    mov     w0, w1
    bl      hd_attr_ptr
    ldrb    w0, [x0, #2]
    cmp     w0, #8
    b.ne    7f
    add     w26, w26, #1
    mov     w0, w1
    b       8b
7:  adrp    x0, hd_para_num
    add     x0, x0, :lo12:hd_para_num
    str     w26, [x0]
    mov     w27, w19                // pos linha
    mov     w0, #1
    adrp    x1, hd_first_line
    add     x1, x1, :lo12:hd_first_line
    str     w0, [x1]
    cmp     w19, w21
    b.lt    hd_line_loop
    // paragrafo vazio: uma linha
    mov     w0, w24
    bl      html_line_height
    mov     w24, w0
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w0, [x0]
    cmp     w0, w19
    b.ne    11f
    adrp    x0, hd_para_indent
    add     x0, x0, :lo12:hd_para_indent
    ldr     w0, [x0]
    adrp    x1, hd_cursor_x
    add     x1, x1, :lo12:hd_cursor_x
    str     w0, [x1]
    adrp    x1, hd_cursor_y
    add     x1, x1, :lo12:hd_cursor_y
    str     w20, [x1]
11: bl      hd_line_common          // marcador/clique/desenho vazio
    add     w20, w20, w24
    b       hd_para_next
hd_line_loop:
    // medir linha a partir de w27
    adrp    x0, hd_w
    add     x0, x0, :lo12:hd_w
    ldr     w25, [x0]
    adrp    x0, hd_para_indent
    add     x0, x0, :lo12:hd_para_indent
    ldr     w0, [x0]
    sub     w25, w25, w0            // disponivel
    cmp     w25, #40
    b.ge    1f
    mov     w25, #40
1:  mov     w23, #0                 // largura linha
    mov     w24, #0                 // altura linha
    mov     w22, w27                // cursor segmentos
    str     w27, [sp, #88]          // inicio linha
hd_measure_seg:
    mov     w0, w22
    adrp    x1, hd_para_end
    add     x1, x1, :lo12:hd_para_end
    ldr     w1, [x1]
    bl      hd_next_seg
    cmp     w0, #0
    b.lt    hd_measure_done
    str     w0, [sp, #92]           // seg inicio
    str     w1, [sp, #96]           // seg fim
    str     w2, [sp, #100]          // espaco
    bl      hd_seg_width            // w0/w1 ja sao inicio/fim
    mov     w26, w0                 // largura seg
    ldr     w2, [sp, #100]
    mov     w0, #0
    cbz     w2, 2f
    cbz     w23, 2f
    mov     w0, #5
2:  add     w1, w23, w0
    add     w1, w1, w26
    cmp     w1, w25
    b.le    3f
    cbz     w23, 4f                 // primeiro seg: parte
    b       hd_measure_done
4:  // partir segmento longo: maior prefixo que cabe
    ldr     w22, [sp, #92]
    add     w22, w22, #1
5:  ldr     w0, [sp, #96]
    cmp     w22, w0
    b.ge    6f
    ldr     w0, [sp, #92]
    mov     w1, w22
    bl      hd_seg_width
    cmp     w0, w25
    b.gt    6f
    add     w22, w22, #1
    b       5b
6:  sub     w22, w22, #1
    ldr     w0, [sp, #92]
    cmp     w22, w0
    b.gt    7f
    add     w22, w0, #1
7:  str     w22, [sp, #96]          // seg fim partido
    ldr     w0, [sp, #92]
    mov     w1, w22
    bl      hd_seg_width
    mov     w26, w0
    mov     w0, #0
3:  add     w23, w23, w0
    add     w23, w23, w26
    ldr     w0, [sp, #92]
    bl      hd_attr_ptr
    ldrb    w0, [x0, #1]
    bl      html_line_height
    cmp     w0, w24
    b.le    8f
    mov     w24, w0
8:  ldr     w22, [sp, #96]          // proxima pos
    b       hd_measure_seg
hd_measure_done:
    cbz     w24, 1f
    b       2f
1:  mov     w24, #22
2:  adrp    x0, hd_line_start
    add     x0, x0, :lo12:hd_line_start
    ldr     w1, [sp, #88]
    str     w1, [x0]
    adrp    x0, hd_line_end
    add     x0, x0, :lo12:hd_line_end
    str     w22, [x0]
    adrp    x0, hd_line_w
    add     x0, x0, :lo12:hd_line_w
    str     w23, [x0]
    adrp    x0, hd_line_h
    add     x0, x0, :lo12:hd_line_h
    str     w24, [x0]
    adrp    x0, hd_line_y
    add     x0, x0, :lo12:hd_line_y
    str     w20, [x0]
    bl      hd_draw_line
    add     w20, w20, w24
    adrp    x0, hd_first_line
    add     x0, x0, :lo12:hd_first_line
    str     wzr, [x0]
    mov     w27, w22
    adrp    x0, hd_para_end
    add     x0, x0, :lo12:hd_para_end
    ldr     w0, [x0]
    cmp     w27, w0
    b.lt    hd_line_loop
hd_para_next:
    adrp    x0, hd_para_end
    add     x0, x0, :lo12:hd_para_end
    ldr     w19, [x0]
    cmp     w19, w28
    b.ge    hd_layout_done
    add     w19, w19, #1            // saltar \n
    // folga entre paragrafos (nao entre itens)
    adrp    x0, hd_para_block
    add     x0, x0, :lo12:hd_para_block
    ldr     w0, [x0]
    cmp     w0, #7
    b.eq    1f
    cmp     w0, #8
    b.eq    1f
    add     w20, w20, #6
1:  cmp     w19, w28
    b.le    hd_para_loop
hd_layout_done:
    mov     w0, w20
    adrp    x1, hd_cursor_y
    add     x1, x1, :lo12:hd_cursor_y
    ldr     w1, [x1]
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #128
    ret

// hd_line_common: paragrafo vazio (marcador/clique/cursor)
hd_line_common:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, hd_line_start
    add     x0, x0, :lo12:hd_line_start
    adrp    x1, hd_para_start
    add     x1, x1, :lo12:hd_para_start
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, hd_line_end
    add     x0, x0, :lo12:hd_line_end
    str     w1, [x0]
    adrp    x0, hd_line_w
    add     x0, x0, :lo12:hd_line_w
    str     wzr, [x0]
    mov     w0, w24
    adrp    x1, hd_line_h
    add     x1, x1, :lo12:hd_line_h
    str     w0, [x1]
    adrp    x0, hd_line_y
    add     x0, x0, :lo12:hd_line_y
    str     w20, [x0]
    bl      hd_draw_line
    ldp     x19, x30, [sp], #16
    ret

// hd_draw_line: desenha linha medida; trata cursor/clique
hd_draw_line:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, hd_line_y
    add     x0, x0, :lo12:hd_line_y
    ldr     w19, [x0]               // y documento
    adrp    x0, hd_line_h
    add     x0, x0, :lo12:hd_line_h
    ldr     w20, [x0]
    adrp    x0, hd_y
    add     x0, x0, :lo12:hd_y
    ldr     w0, [x0]
    add     w21, w19, w0
    adrp    x0, hd_scroll
    add     x0, x0, :lo12:hd_scroll
    ldr     w0, [x0]
    sub     w21, w21, w0            // y ecra
    // x inicial
    adrp    x0, hd_x
    add     x0, x0, :lo12:hd_x
    ldr     w22, [x0]
    adrp    x0, hd_para_indent
    add     x0, x0, :lo12:hd_para_indent
    ldr     w0, [x0]
    add     w22, w22, w0
    adrp    x0, hd_w
    add     x0, x0, :lo12:hd_w
    ldr     w0, [x0]
    adrp    x1, hd_para_indent
    add     x1, x1, :lo12:hd_para_indent
    ldr     w1, [x1]
    sub     w0, w0, w1
    adrp    x1, hd_line_w
    add     x1, x1, :lo12:hd_line_w
    ldr     w1, [x1]
    sub     w0, w0, w1              // sobra
    cmp     w0, #0
    b.le    1f
    adrp    x1, hd_para_align
    add     x1, x1, :lo12:hd_para_align
    ldr     w1, [x1]
    cmp     w1, #1
    b.ne    2f
    lsr     w0, w0, #1
    add     w22, w22, w0
    b       1f
2:  cmp     w1, #2
    b.ne    1f
    add     w22, w22, w0
1:  str     w22, [sp, #88]          // x inicio texto
    // visivel?
    mov     w23, #0
    adrp    x0, hd_mode
    add     x0, x0, :lo12:hd_mode
    ldr     w0, [x0]
    cbnz    w0, 3f
    add     w0, w21, w20
    adrp    x1, hd_y
    add     x1, x1, :lo12:hd_y
    ldr     w1, [x1]
    sub     w1, w1, #32
    cmp     w0, w1
    b.lt    3f
    adrp    x1, hd_y
    add     x1, x1, :lo12:hd_y
    ldr     w1, [x1]
    adrp    x2, hd_view_h
    add     x2, x2, :lo12:hd_view_h
    ldr     w2, [x2]
    add     w1, w1, w2
    add     w1, w1, #32
    cmp     w21, w1
    b.gt    3f
    mov     w23, #1
3:  // marcador / barra citacao
    cbz     w23, 4f
    adrp    x0, hd_first_line
    add     x0, x0, :lo12:hd_first_line
    ldr     w0, [x0]
    cbz     w0, 5f
    adrp    x0, hd_para_block
    add     x0, x0, :lo12:hd_para_block
    ldr     w24, [x0]
    cmp     w24, #7
    b.eq    6f
    cmp     w24, #8
    b.eq    7f
    b       5f
6:  adrp    x0, hd_x
    add     x0, x0, :lo12:hd_x
    ldr     w0, [x0]
    add     w0, w0, #8
    mov     w1, w21
    adrp    x2, html_str_bullet
    add     x2, x2, :lo12:html_str_bullet
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #1
    mov     w5, #0
    bl      html_draw_text
    b       5f
7:  // "N."
    adrp    x0, hd_para_num
    add     x0, x0, :lo12:hd_para_num
    ldr     w0, [x0]
    adrp    x1, h_tok_scratch
    add     x1, x1, :lo12:h_tok_scratch
    mov     w2, #0
    cmp     w0, #10
    b.lt    8f
    mov     w3, #10
    udiv    w4, w0, w3
    add     w4, w4, #'0'
    strb    w4, [x1, x2]
    add     w2, w2, #1
    sub     w4, w4, #'0'
    msub    w0, w4, w3, w0
8:  add     w0, w0, #'0'
    strb    w0, [x1, x2]
    add     w2, w2, #1
    mov     w0, #'.'
    strb    w0, [x1, x2]
    add     w2, w2, #1
    strb    wzr, [x1, x2]
    adrp    x0, hd_x
    add     x0, x0, :lo12:hd_x
    ldr     w0, [x0]
    add     w0, w0, #4
    mov     w1, w21
    adrp    x2, h_tok_scratch
    add     x2, x2, :lo12:h_tok_scratch
    movz    w3, #12859
    movk    w3, #23, lsl #16
    mov     w4, #1
    mov     w5, #0
    bl      html_draw_text
5:  adrp    x0, hd_para_block
    add     x0, x0, :lo12:hd_para_block
    ldr     w0, [x0]
    cmp     w0, #9
    b.ne    4f
    adrp    x0, hd_x
    add     x0, x0, :lo12:hd_x
    ldr     w0, [x0]
    add     w0, w0, #4
    mov     w1, w21
    mov     w2, #3
    mov     w3, w20
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
4:  // segmentos
    adrp    x0, hd_line_start
    add     x0, x0, :lo12:hd_line_start
    ldr     w24, [x0]               // pos
    mov     w25, w22                // x cursor desenho
hd_draw_seg:
    adrp    x0, hd_line_end
    add     x0, x0, :lo12:hd_line_end
    ldr     w0, [x0]
    cmp     w24, w0
    b.ge    hd_draw_line_end
    mov     w0, w24
    adrp    x1, hd_para_end
    add     x1, x1, :lo12:hd_para_end
    ldr     w1, [x1]
    bl      hd_next_seg
    cmp     w0, #0
    b.lt    hd_draw_line_end
    // limitar ao fim da linha (segmento partido)
    adrp    x3, hd_line_end
    add     x3, x3, :lo12:hd_line_end
    ldr     w3, [x3]
    cmp     w1, w3
    b.le    1f
    mov     w1, w3
1:  str     w0, [sp, #96]           // seg inicio (reusa)
    str     w1, [sp, #88]           // seg fim (x inicio ja usado)
    str     w2, [sp, #92]           // espaco (sobrescreve sel ini - guardado abaixo)
    // espaco antes
    cbz     w2, 2f
    adrp    x0, hd_line_start
    add     x0, x0, :lo12:hd_line_start
    ldr     w0, [x0]
    ldr     w1, [sp, #96]
    cmp     w1, w0
    b.eq    2f
    add     w25, w25, #5
2:  ldr     w0, [sp, #96]
    ldr     w1, [sp, #88]
    bl      hd_seg_width
    mov     w26, w0                 // largura seg
    // cursor dentro/antes deste segmento?
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w27, [x0]
    ldr     w0, [sp, #96]
    cmp     w27, w0
    b.lt    3f
    ldr     w1, [sp, #88]
    cmp     w27, w1
    b.gt    3f
    // cx = w25 + largura prefixo
    cmp     w27, w0
    b.eq    4f
    mov     w1, w27
    bl      hd_seg_width            // w0=inicio w1=cursor
    add     w0, w25, w0
    b       5f
4:  mov     w0, w25
5:  adrp    x1, hd_x
    add     x1, x1, :lo12:hd_x
    ldr     w1, [x1]
    sub     w0, w0, w1
    adrp    x1, hd_cursor_x
    add     x1, x1, :lo12:hd_cursor_x
    str     w0, [x1]
    adrp    x1, hd_cursor_y
    add     x1, x1, :lo12:hd_cursor_y
    str     w19, [x1]
3:  // clique nesta linha/segmento?
    adrp    x0, hd_mode
    add     x0, x0, :lo12:hd_mode
    ldr     w0, [x0]
    cbz    w0, 6f
    adrp    x0, hd_click_y
    add     x0, x0, :lo12:hd_click_y
    ldr     w0, [x0]
    cmp     w0, w19
    b.lt    6f
    add     w1, w19, w20
    cmp     w0, w1
    b.ge    6f
    adrp    x0, hd_click_x
    add     x0, x0, :lo12:hd_click_x
    ldr     w0, [x0]
    adrp    x1, hd_x
    add     x1, x1, :lo12:hd_x
    ldr     w1, [x1]
    add     w0, w0, w1              // x absoluto
    cmp     w0, w25
    b.lt    6f
    add     w1, w25, w26
    cmp     w0, w1
    b.ge    6f
    // posicao proporcional por carateres
    sub     w0, w0, w25
    ldr     w1, [sp, #88]
    ldr     w2, [sp, #96]
    sub     w1, w1, w2              // carateres seg
    mul     w0, w0, w1
    cbz     w26, 7f
    udiv    w0, w0, w26
7:  add     w0, w0, w2
    adrp    x1, hd_click_pos
    add     x1, x1, :lo12:hd_click_pos
    str     w0, [x1]
    adrp    x1, hd_click_found
    add     x1, x1, :lo12:hd_click_found
    mov     w0, #1
    str     w0, [x1]
6:  cbz     w23, 10f
    // fundo selecao
    bl      hd_selection
    cbz     w2, 11f
    ldr     w3, [sp, #88]
    cmp     w3, w0
    b.le    11f
    ldr     w3, [sp, #96]
    cmp     w3, w1
    b.ge    11f
    mov     w0, w25
    mov     w1, w21
    mov     w2, w26
    mov     w3, w20
    movz    w4, #58357
    movk    w4, #207, lsl #16
    bl      fill_rect
11: // texto do segmento
    ldr     w0, [sp, #96]
    ldr     w1, [sp, #88]
    sub     w2, w1, w0
    cmp     w2, #71
    b.le    12f
    mov     w2, #71
12: adrp    x0, h_tok_scratch
    add     x0, x0, :lo12:h_tok_scratch
    mov     w3, #0
13: cmp     w3, w2
    b.ge    14f
    ldr     w4, [sp, #96]
    add     w4, w4, w3
    adrp    x5, hdoc_text
    add     x5, x5, :lo12:hdoc_text
    ldrb    w4, [x5, x4]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       13b
14: strb    wzr, [x0, x3]
    ldr     w0, [sp, #96]
    bl      hd_attr_ptr
    mov     x27, x0
    ldrb    w0, [x27, #1]
    bl      html_font_height
    sub     w1, w20, w0
    lsr     w1, w1, #1
    add     w1, w21, w1
    mov     w0, w25
    adrp    x2, h_tok_scratch
    add     x2, x2, :lo12:h_tok_scratch
    ldr     w3, [x27, #4]
    ldrb    w4, [x27, #1]
    ldrb    w5, [x27]
    str     w1, [sp, #96]           // y texto (seg inicio nao precisa)
    bl      html_draw_text
    ldrb    w0, [x27]
    tst     w0, #HTML_ST_UNDER
    b.eq    15f
    mov     w0, w25
    ldr     w1, [sp, #96]
    ldrb    w2, [x27, #1]
    str     w0, [sp, #96]
    mov     w0, w2
    bl      html_font_height
    sub     w0, w0, #2
    add     w1, w1, w0
    ldr     w0, [sp, #96]
    mov     w2, w26
    mov     w3, #1
    ldr     w4, [x27, #4]
    bl      fill_rect
15: ldrb    w0, [x27]
    tst     w0, #HTML_ST_STRIKE
    b.eq    10f
    mov     w0, w25
    ldr     w1, [sp, #96]
    add     w1, w1, #8
    mov     w2, w26
    mov     w3, #1
    ldr     w4, [x27, #4]
    bl      fill_rect
10: add     w25, w25, w26
    ldr     w24, [sp, #88]
    b       hd_draw_seg
hd_draw_line_end:
    // cursor no fim da linha/paragrafo
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w27, [x0]
    adrp    x0, hd_line_end
    add     x0, x0, :lo12:hd_line_end
    ldr     w0, [x0]
    cmp     w27, w0
    b.ne    1f
    adrp    x0, hd_para_end
    add     x0, x0, :lo12:hd_para_end
    ldr     w0, [x0]
    cmp     w27, w0
    b.ne    1f
    mov     w0, w25
    adrp    x1, hd_x
    add     x1, x1, :lo12:hd_x
    ldr     w1, [x1]
    sub     w0, w0, w1
    adrp    x1, hd_cursor_x
    add     x1, x1, :lo12:hd_cursor_x
    str     w0, [x1]
    adrp    x1, hd_cursor_y
    add     x1, x1, :lo12:hd_cursor_y
    str     w19, [x1]
1:  // clique: linha certa mas x fora dos segmentos
    adrp    x0, hd_mode
    add     x0, x0, :lo12:hd_mode
    ldr     w0, [x0]
    cbz    w0, 9f
    adrp    x0, hd_click_found
    add     x0, x0, :lo12:hd_click_found
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, hd_click_y
    add     x0, x0, :lo12:hd_click_y
    ldr     w0, [x0]
    cmp     w0, w19
    b.lt    9f
    add     w1, w19, w20
    cmp     w0, w1
    b.ge    9f
    adrp    x0, hd_click_x
    add     x0, x0, :lo12:hd_click_x
    ldr     w0, [x0]
    adrp    x1, hd_x
    add     x1, x1, :lo12:hd_x
    ldr     w1, [x1]
    add     w0, w0, w1
    cmp     w0, w25
    b.lt    2f
    adrp    x0, hd_line_end
    add     x0, x0, :lo12:hd_line_end
    ldr     w0, [x0]
    b       3f
2:  adrp    x0, hd_line_start
    add     x0, x0, :lo12:hd_line_start
    ldr     w0, [x0]
3:  adrp    x1, hd_click_pos
    add     x1, x1, :lo12:hd_click_pos
    str     w0, [x1]
    adrp    x1, hd_click_found
    add     x1, x1, :lo12:hd_click_found
    mov     w0, #1
    str     w0, [x1]
9:  // cursor desenhado (modo desenho)
    cbz     w23, 8f
    adrp    x0, hd_cursor_y
    add     x0, x0, :lo12:hd_cursor_y
    ldr     w0, [x0]
    cmp     w0, w19
    b.ne    8f
    adrp    x0, hd_cursor_x
    add     x0, x0, :lo12:hd_cursor_x
    ldr     w0, [x0]
    adrp    x1, hd_x
    add     x1, x1, :lo12:hd_x
    ldr     w1, [x1]
    add     w0, w0, w1
    mov     w1, w21
    mov     w2, #2
    mov     w3, w20
    movz    w4, #12859
    movk    w4, #23, lsl #16
    bl      fill_rect
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

hdoc_draw:
    // w0=x w1=y w2=larg w3=altura w4=scroll
    mov     w5, #0
    b       hd_layout

// hdoc_click: w0=x w1=y (relativos a origem do ultimo
// hdoc_draw, ja com scroll aplicado pelo chamador em y_doc)
// w2=largura w3=scroll; origem guardada de hdoc_draw anterior
// nao existe: chamador passa tambem origem em hd_x/hd_y via
// hdoc_set_origin. Simplificacao: x/y aqui sao relativos e
// a origem e (0,0) com largura w2.
hdoc_click:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    adrp    x4, hd_click_x
    add     x4, x4, :lo12:hd_click_x
    str     w0, [x4]
    adrp    x4, hd_click_y
    add     x4, x4, :lo12:hd_click_y
    add     w1, w1, w3              // y documento = y vista+scroll
    str     w1, [x4]
    mov     w19, w2
    mov     w20, w3
    adrp    x4, hd_click_found
    add     x4, x4, :lo12:hd_click_found
    str     wzr, [x4]
    mov     w0, #0
    mov     w1, #0
    mov     w2, w19
    mov     w3, #10000
    mov     w4, #0
    mov     w5, #1
    bl      hd_layout
    adrp    x0, hd_click_pos
    add     x0, x0, :lo12:hd_click_pos
    ldr     w0, [x0]
    adrp    x1, hdoc_cursor
    add     x1, x1, :lo12:hdoc_cursor
    str     w0, [x1]
    adrp    x1, hdoc_anchor
    add     x1, x1, :lo12:hdoc_anchor
    mov     w0, #-1
    str     w0, [x1]
    bl      hd_sync_cur
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- serializacao do documento rico ----------
// hs_putc/puts com ht_out/ht_cap/ht_len reutilizados
hs_putc:
    b       ht_putc
hs_puts:
    b       ht_puts

// hs_escape_char: w0=codepoint (HTML)
hs_escape_char:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #'&'
    b.ne    1f
    adrp    x0, html_str_amp
    add     x0, x0, :lo12:html_str_amp
    bl      hs_puts
    b       9f
1:  cmp     w19, #'<'
    b.ne    2f
    adrp    x0, html_str_lt_ent
    add     x0, x0, :lo12:html_str_lt_ent
    bl      hs_puts
    b       9f
2:  cmp     w19, #'>'
    b.ne    3f
    adrp    x0, html_str_gt_ent
    add     x0, x0, :lo12:html_str_gt_ent
    bl      hs_puts
    b       9f
3:  cmp     w19, #0x22
    b.ne    4f
    adrp    x0, html_str_quot_ent
    add     x0, x0, :lo12:html_str_quot_ent
    bl      hs_puts
    b       9f
4:  cmp     w19, #128
    b.lt    5f
    // &#NN;
    adrp    x0, html_str_num_ent
    add     x0, x0, :lo12:html_str_num_ent
    bl      hs_puts
    mov     w0, w19
    bl      ht_put_dec
    mov     w0, #';'
    bl      hs_putc
    b       9f
5:  mov     w0, w19
    bl      hs_putc
9:  ldp     x19, x30, [sp], #16
    ret

// hs_put_hex6: w0=cor -> RRGGBB
hs_put_hex6:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, #20
1:  lsr     w0, w19, w20
    and     w0, w0, #15
    cmp     w0, #10
    b.lt    2f
    add     w0, w0, #('a' - 10)
    b       3f
2:  add     w0, w0, #'0'
3:  bl      hs_putc
    sub     w20, w20, #4
    cmp     w20, #0
    b.ge    1b
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// hdoc_serialize_html: x0=out w1=cap -> w0=len
hdoc_serialize_html:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x2, ht_out
    add     x2, x2, :lo12:ht_out
    str     x0, [x2]
    adrp    x2, ht_cap
    add     x2, x2, :lo12:ht_cap
    str     w1, [x2]
    adrp    x2, ht_len
    add     x2, x2, :lo12:ht_len
    str     wzr, [x2]
    adrp    x0, html_str_doc_open
    add     x0, x0, :lo12:html_str_doc_open
    bl      hs_puts
    mov     w19, #0                 // pos
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w28, [x0]
    mov     w27, #0                 // lista aberta 0/7/8
hs_para_loop:
    mov     w21, w19
1:  cmp     w21, w28
    b.ge    2f
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    ldrb    w0, [x0, x21]
    cmp     w0, #10
    b.eq    2f
    add     w21, w21, #1
    b       1b
2:  cmp     w19, w28
    b.lt    3f
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    ldr     w22, [x0]
    adrp    x0, hdoc_cur_align
    add     x0, x0, :lo12:hdoc_cur_align
    ldr     w23, [x0]
    b       4f
3:  mov     w0, w19
    bl      hd_attr_ptr
    ldrb    w22, [x0, #2]
    ldrb    w23, [x0, #3]
4:  // abrir/fechar lista
    cmp     w27, w22
    b.eq    hs_list_done
    cmp     w22, #7
    b.eq    hs_list_want
    cmp     w22, #8
    b.eq    hs_list_want
    cbz     w27, hs_list_done
    // fechar lista aberta, paragrafo normal
    cmp     w27, #7
    b.ne    hs_close_ol1
    adrp    x0, html_str_ul_close
    add     x0, x0, :lo12:html_str_ul_close
    bl      hs_puts
    b       hs_list_clear
hs_close_ol1:
    adrp    x0, html_str_ol_close
    add     x0, x0, :lo12:html_str_ol_close
    bl      hs_puts
hs_list_clear:
    mov     w27, #0
    b       hs_list_done
hs_list_want:
    cbz     w27, hs_list_open
    cmp     w27, #7
    b.ne    hs_close_ol2
    adrp    x0, html_str_ul_close
    add     x0, x0, :lo12:html_str_ul_close
    bl      hs_puts
    b       hs_list_open
hs_close_ol2:
    adrp    x0, html_str_ol_close
    add     x0, x0, :lo12:html_str_ol_close
    bl      hs_puts
hs_list_open:
    cmp     w22, #7
    b.ne    hs_open_ol
    adrp    x0, html_str_ul_open
    add     x0, x0, :lo12:html_str_ul_open
    bl      hs_puts
    b       hs_list_set
hs_open_ol:
    adrp    x0, html_str_ol_open
    add     x0, x0, :lo12:html_str_ol_open
    bl      hs_puts
hs_list_set:
    mov     w27, w22
hs_list_done:
6:  // tag do paragrafo
    cmp     w22, #7
    b.eq    hs_tag_li
    cmp     w22, #8
    b.eq    hs_tag_li
    cmp     w22, #9
    b.eq    hs_tag_quote
    cmp     w22, #1
    b.lt    hs_tag_p
    cmp     w22, #6
    b.gt    hs_tag_p
    adrp    x0, html_str_h_open
    add     x0, x0, :lo12:html_str_h_open
    bl      hs_puts
    add     w0, w22, #'0'
    bl      hs_putc
    b       hs_tag_align
hs_tag_li:
    adrp    x0, html_str_li_open
    add     x0, x0, :lo12:html_str_li_open
    bl      hs_puts
    b       hs_tag_align
hs_tag_quote:
    adrp    x0, html_str_quote_open
    add     x0, x0, :lo12:html_str_quote_open
    bl      hs_puts
    b       hs_tag_align
hs_tag_p:
    adrp    x0, html_str_p_open
    add     x0, x0, :lo12:html_str_p_open
    bl      hs_puts
hs_tag_align:
    cbz     w23, 1f
    adrp    x0, html_str_align_attr
    add     x0, x0, :lo12:html_str_align_attr
    bl      hs_puts
    cmp     w23, #1
    b.ne    2f
    adrp    x0, html_str_center
    add     x0, x0, :lo12:html_str_center
    bl      hs_puts
    b       3f
2:  adrp    x0, html_str_right
    add     x0, x0, :lo12:html_str_right
    bl      hs_puts
3:  mov     w0, #0x22
    bl      hs_putc
1:  mov     w0, #'>'
    bl      hs_putc
    // corridas de estilo
    mov     w24, w19
hs_run_loop:
    cmp     w24, w21
    b.ge    hs_para_close
    mov     w25, w24
    mov     w0, w24
    bl      hd_attr_ptr
    mov     x26, x0
    ldr     x0, [x26]
    str     x0, [sp, #88]
    ldr     w0, [x26, #8]
    str     w0, [sp, #72]
1:  cmp     w25, w21
    b.ge    2f
    mov     w0, w25
    bl      hd_attr_ptr
    ldr     x1, [x0]
    ldr     x2, [sp, #88]
    eor     x1, x1, x2
    movz    x2, #65535
    movk    x2, #65535, lsl #32
    movk    x2, #65535, lsl #48
    tst     x1, x2
    b.ne    2f
    ldr     w1, [x0, #8]
    ldr     w2, [sp, #72]
    cmp     w1, w2
    b.ne    2f
    add     w25, w25, #1
    b       1b
2:  // abrir corrida: a/span/b/i/u/s conforme attr x26
    ldr     w0, [x26, #8]
    cmp     w0, #0
    b.lt    3f
    adrp    x0, html_str_a_open
    add     x0, x0, :lo12:html_str_a_open
    bl      hs_puts
    ldr     w0, [x26, #8]
    adrp    x1, hdoc_links
    add     x1, x1, :lo12:hdoc_links
    mov     w2, #160
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    bl      hs_puts
    adrp    x0, html_str_a_mid
    add     x0, x0, :lo12:html_str_a_mid
    bl      hs_puts
3:  // span se cor nao omissa ou tamanho != 1
    ldr     w0, [x26, #4]
    movz    w1, #12859
    movk    w1, #23, lsl #16
    cmp     w0, w1
    b.ne    4f
    ldrb    w0, [x26, #1]
    cmp     w0, #1
    b.eq    5f
4:  adrp    x0, html_str_span_open
    add     x0, x0, :lo12:html_str_span_open
    bl      hs_puts
    ldr     w0, [x26, #4]
    bl      hs_put_hex6
    ldrb    w0, [x26, #1]
    cmp     w0, #1
    b.eq    6f
    adrp    x0, html_str_fontsize
    add     x0, x0, :lo12:html_str_fontsize
    bl      hs_puts
    ldrb    w0, [x26, #1]
    cbz     w0, 7f
    adrp    x0, html_str_px20
    add     x0, x0, :lo12:html_str_px20
    bl      hs_puts
    b       6f
7:  adrp    x0, html_str_px12
    add     x0, x0, :lo12:html_str_px12
    bl      hs_puts
6:  adrp    x0, html_str_span_mid
    add     x0, x0, :lo12:html_str_span_mid
    bl      hs_puts
5:  ldrb    w0, [x26]
    tst     w0, #HTML_ST_BOLD
    b.eq    8f
    adrp    x0, html_str_b_open
    add     x0, x0, :lo12:html_str_b_open
    bl      hs_puts
8:  ldrb    w0, [x26]
    tst     w0, #HTML_ST_ITALIC
    b.eq    9f
    adrp    x0, html_str_i_open
    add     x0, x0, :lo12:html_str_i_open
    bl      hs_puts
9:  ldrb    w0, [x26]
    tst     w0, #HTML_ST_UNDER
    b.eq    10f
    adrp    x0, html_str_u_open
    add     x0, x0, :lo12:html_str_u_open
    bl      hs_puts
10: ldrb    w0, [x26]
    tst     w0, #HTML_ST_STRIKE
    b.eq    11f
    adrp    x0, html_str_s_open
    add     x0, x0, :lo12:html_str_s_open
    bl      hs_puts
11: // texto da corrida w24..w25
    mov     w0, w24
12: cmp     w0, w25
    b.ge    13f
    str     w0, [sp, #88]
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    add     x0, x1, w0, uxtw
    add     x1, x0, #8
    bl      html_utf8_decode
    ldr     w2, [sp, #88]
    add     w2, w2, w1
    str     w2, [sp, #88]
    bl      hs_escape_char
    ldr     w0, [sp, #88]
    b       12b
13: ldrb    w0, [x26]
    tst     w0, #HTML_ST_STRIKE
    b.eq    14f
    adrp    x0, html_str_s_close
    add     x0, x0, :lo12:html_str_s_close
    bl      hs_puts
14: ldrb    w0, [x26]
    tst     w0, #HTML_ST_UNDER
    b.eq    15f
    adrp    x0, html_str_u_close
    add     x0, x0, :lo12:html_str_u_close
    bl      hs_puts
15: ldrb    w0, [x26]
    tst     w0, #HTML_ST_ITALIC
    b.eq    16f
    adrp    x0, html_str_i_close
    add     x0, x0, :lo12:html_str_i_close
    bl      hs_puts
16: ldrb    w0, [x26]
    tst     w0, #HTML_ST_BOLD
    b.eq    17f
    adrp    x0, html_str_b_close
    add     x0, x0, :lo12:html_str_b_close
    bl      hs_puts
17: ldr     w0, [x26, #4]
    movz    w1, #12859
    movk    w1, #23, lsl #16
    cmp     w0, w1
    b.ne    18f
    ldrb    w0, [x26, #1]
    cmp     w0, #1
    b.eq    19f
18: adrp    x0, html_str_span_close
    add     x0, x0, :lo12:html_str_span_close
    bl      hs_puts
19: ldr     w0, [x26, #8]
    cmp     w0, #0
    b.lt    20f
    adrp    x0, html_str_a_close
    add     x0, x0, :lo12:html_str_a_close
    bl      hs_puts
20: mov     w24, w25
    b       hs_run_loop
hs_para_close:
    cmp     w19, w21
    b.lt    1f
    adrp    x0, html_str_br
    add     x0, x0, :lo12:html_str_br
    bl      hs_puts
1:  cmp     w22, #7
    b.eq    2f
    cmp     w22, #8
    b.eq    2f
    cmp     w22, #9
    b.eq    3f
    cmp     w22, #1
    b.lt    4f
    cmp     w22, #6
    b.gt    4f
    adrp    x0, html_str_h_close
    add     x0, x0, :lo12:html_str_h_close
    bl      hs_puts
    add     w0, w22, #'0'
    bl      hs_putc
    mov     w0, #'>'
    bl      hs_putc
    b       5f
2:  adrp    x0, html_str_li_close
    add     x0, x0, :lo12:html_str_li_close
    bl      hs_puts
    b       5f
3:  adrp    x0, html_str_quote_close
    add     x0, x0, :lo12:html_str_quote_close
    bl      hs_puts
    b       5f
4:  adrp    x0, html_str_p_close
    add     x0, x0, :lo12:html_str_p_close
    bl      hs_puts
5:  mov     w0, #10
    bl      hs_putc
    mov     w19, w21
    cmp     w19, w28
    b.ge    hs_done
    add     w19, w19, #1
    cmp     w19, w28
    b.le    hs_para_loop
hs_done:
    cbz     w27, 1f
    cmp     w27, #7
    b.ne    2f
    adrp    x0, html_str_ul_close
    add     x0, x0, :lo12:html_str_ul_close
    bl      hs_puts
    b       1f
2:  adrp    x0, html_str_ol_close
    add     x0, x0, :lo12:html_str_ol_close
    bl      hs_puts
1:  adrp    x0, html_str_doc_close
    add     x0, x0, :lo12:html_str_doc_close
    bl      hs_puts
    adrp    x0, ht_out
    add     x0, x0, :lo12:ht_out
    ldr     x0, [x0]
    adrp    x1, ht_len
    add     x1, x1, :lo12:ht_len
    ldr     w1, [x1]
    adrp    x2, ht_cap
    add     x2, x2, :lo12:ht_cap
    ldr     w2, [x2]
    sub     w2, w2, #1
    cmp     w1, w2
    b.le    3f
    mov     w1, w2
3:  strb    wzr, [x0, x1]
    mov     w0, w1
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// hdoc_serialize_text: x0=out w1=cap -> w0=len
hdoc_serialize_text:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x2, ht_out
    add     x2, x2, :lo12:ht_out
    str     x0, [x2]
    adrp    x2, ht_cap
    add     x2, x2, :lo12:ht_cap
    str     w1, [x2]
    adrp    x2, ht_len
    add     x2, x2, :lo12:ht_len
    str     wzr, [x2]
    mov     w19, #0
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w26, [x0]
    mov     w25, #0                 // contador ol
hst_para:
    mov     w21, w19
1:  cmp     w21, w26
    b.ge    2f
    adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    ldrb    w0, [x0, x21]
    cmp     w0, #10
    b.eq    2f
    add     w21, w21, #1
    b       1b
2:  cmp     w19, w26
    b.lt    3f
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    ldr     w22, [x0]
    b       4f
3:  mov     w0, w19
    bl      hd_attr_ptr
    ldrb    w22, [x0, #2]
4:  cmp     w22, #7
    b.ne    5f
    adrp    x0, html_str_dash_space
    add     x0, x0, :lo12:html_str_dash_space
    bl      hs_puts
    mov     w25, #0
    b       6f
5:  cmp     w22, #8
    b.ne    7f
    add     w25, w25, #1
    mov     w0, w25
    bl      ht_put_dec
    adrp    x0, html_str_dot_space
    add     x0, x0, :lo12:html_str_dot_space
    bl      hs_puts
    b       6f
7:  mov     w25, #0
    cmp     w22, #9
    b.ne    6f
    adrp    x0, html_str_gt_space
    add     x0, x0, :lo12:html_str_gt_space
    bl      hs_puts
6:  mov     w24, w19
    mov     w23, #-1                // link anterior
hst_char:
    cmp     w24, w21
    b.ge    hst_para_end
    mov     w0, w24
    bl      hd_attr_ptr
    ldr     w0, [x0, #8]
    cmp     w0, w23
    b.eq    1f
    // mudou link: fechar anterior com (url)
    cmp     w23, #0
    b.lt    2f
    adrp    x0, html_str_link_open
    add     x0, x0, :lo12:html_str_link_open
    bl      hs_puts
    adrp    x0, hdoc_links
    add     x0, x0, :lo12:hdoc_links
    mov     w1, #160
    mul     w1, w23, w1
    add     x0, x0, w1, uxtw
    bl      hs_puts
    mov     w0, #')'
    bl      hs_putc
2:  mov     w0, w24
    bl      hd_attr_ptr
    ldr     w23, [x0, #8]
1:  adrp    x0, hdoc_text
    add     x0, x0, :lo12:hdoc_text
    add     x0, x0, w24, uxtw
    add     x1, x0, #8
    bl      html_utf8_decode
    add     w24, w24, w1
    adrp    x1, h_ent_buf
    add     x1, x1, :lo12:h_ent_buf
    bl      html_utf8_encode
    mov     w1, w0
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    mov     w2, #0
3:  cmp     w2, w1
    b.ge    hst_char
    ldrb    w0, [x0, x2]
    str     w2, [sp, #72]
    str     w1, [sp, #76]
    bl      hs_putc
    ldr     w2, [sp, #72]
    ldr     w1, [sp, #76]
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    add     w2, w2, #1
    b       3b
hst_para_end:
    cmp     w23, #0
    b.lt    1f
    adrp    x0, html_str_link_open
    add     x0, x0, :lo12:html_str_link_open
    bl      hs_puts
    adrp    x0, hdoc_links
    add     x0, x0, :lo12:hdoc_links
    mov     w1, #160
    mul     w1, w23, w1
    add     x0, x0, w1, uxtw
    bl      hs_puts
    mov     w0, #')'
    bl      hs_putc
1:  mov     w19, w21
    cmp     w19, w26
    b.ge    hst_done
    mov     w0, #10
    bl      hs_putc
    add     w19, w19, #1
    cmp     w19, w26
    b.le    hst_para
hst_done:
    mov     w0, #10
    bl      hs_putc
    adrp    x0, ht_out
    add     x0, x0, :lo12:ht_out
    ldr     x0, [x0]
    adrp    x1, ht_len
    add     x1, x1, :lo12:ht_len
    ldr     w1, [x1]
    adrp    x2, ht_cap
    add     x2, x2, :lo12:ht_cap
    ldr     w2, [x2]
    sub     w2, w2, #1
    cmp     w1, w2
    b.le    1f
    mov     w1, w2
1:  strb    wzr, [x0, x1]
    mov     w0, w1
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// hdoc_load_text: x0=str
hdoc_load_text:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      hdoc_clear
    mov     x0, x19
    bl      html_strlen
    mov     w20, w0
    cmp     w20, #HDOC_MAX
    b.le    1f
    mov     w20, #HDOC_MAX
1:  mov     x0, x19
    mov     w1, w20
    bl      hd_insert
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     wzr, [x0]
    bl      hd_sync_cur
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// hdoc_load_html: x0=html x1=len (0=strlen)
// Importador do subconjunto (rascunhos/respostas): blocos,
// negrito/italico/sublinhado/riscado, cor, links, listas,
// citacao, tabelas viram texto com tabs/linhas, imagens
// viram "[Imagem: alt]".
hdoc_load_html:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    cbnz    x20, 1f
    mov     x0, x19
    bl      html_strlen
    mov     x20, x0
1:  add     x20, x19, x20
    bl      hdoc_clear
    adrp    x0, hd_imp_list
    add     x0, x0, :lo12:hd_imp_list
    str     wzr, [x0]
    adrp    x0, hd_imp_skip
    add     x0, x0, :lo12:hd_imp_skip
    str     wzr, [x0]
    adrp    x0, hd_imp_skip_tag
    add     x0, x0, :lo12:hd_imp_skip_tag
    str     wzr, [x0]
    adrp    x0, hd_imp_link
    add     x0, x0, :lo12:hd_imp_link
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, hd_imp_pending_nl
    add     x0, x0, :lo12:hd_imp_pending_nl
    str     wzr, [x0]
    adrp    x0, hd_imp_pending_space
    add     x0, x0, :lo12:hd_imp_pending_space
    str     wzr, [x0]
hd_imp_loop:
    cmp     x19, x20
    b.ge    hd_imp_done
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.eq    hd_imp_tag
    mov     x21, x19
1:  cmp     x21, x20
    b.ge    2f
    ldrb    w0, [x21]
    cmp     w0, #'<'
    b.eq    2f
    add     x21, x21, #1
    b       1b
2:  adrp    x0, hd_imp_skip
    add     x0, x0, :lo12:hd_imp_skip
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     x22, x19
hd_imp_text:
    cmp     x22, x21
    b.ge    9f
    ldrb    w0, [x22]
    cmp     w0, #'&'
    b.ne    3f
    add     x0, x22, #1
    mov     x1, x21
    adrp    x2, h_ent_buf
    add     x2, x2, :lo12:h_ent_buf
    bl      html_entity
    cbz     w1, 3f
    add     x22, x22, #1
    add     x22, x22, w1, uxtw
    mov     w23, w0                 // bytes da entidade
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    ldrb    w2, [x0]
    cmp     w2, #' '
    b.ne    4f
    cmp     w23, #1
    b.ne    4f
    b       hd_imp_space
4:  mov     w1, w23
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    bl      hd_imp_word
    b       hd_imp_text
3:  mov     x0, x22
    mov     x1, x21
    bl      html_utf8_decode
    add     x22, x22, w1, uxtw
    cmp     w0, #' '
    b.eq    hd_imp_space
    cmp     w0, #9
    b.eq    hd_imp_space
    cmp     w0, #10
    b.eq    hd_imp_space
    cmp     w0, #13
    b.eq    hd_imp_text
    cmp     w0, #0xA0
    b.eq    hd_imp_space
    adrp    x1, h_ent_buf
    add     x1, x1, :lo12:h_ent_buf
    bl      html_utf8_encode
    mov     w1, w0
    adrp    x0, h_ent_buf
    add     x0, x0, :lo12:h_ent_buf
    bl      hd_imp_word
    b       hd_imp_text
hd_imp_space:
    adrp    x0, hd_imp_pending_space
    add     x0, x0, :lo12:hd_imp_pending_space
    mov     w1, #1
    str     w1, [x0]
    b       hd_imp_text
9:  mov     x19, x21
    b       hd_imp_loop
hd_imp_tag:
    mov     x0, x19
    mov     x1, x20
    bl      html_scan_tag
    mov     w21, w0
    mov     w22, w1
    adrp    x0, h_tag_ptr
    add     x0, x0, :lo12:h_tag_ptr
    str     x2, [x0]
    adrp    x0, h_tag_end
    add     x0, x0, :lo12:h_tag_end
    str     x3, [x0]
    mov     x23, x4
    cmp     w21, #0
    b.ne    1f
    adrp    x0, html_str_lt
    add     x0, x0, :lo12:html_str_lt
    mov     w1, #1
    bl      hd_imp_word
    mov     x19, x23
    b       hd_imp_loop
1:  cmp     w21, #3
    b.eq    9f
    cmp     w21, #5
    b.eq    9f
    adrp    x0, hd_imp_skip
    add     x0, x0, :lo12:hd_imp_skip
    ldr     w0, [x0]
    cbz     w0, hd_imp_dispatch
    adrp    x0, hd_imp_skip_tag
    add     x0, x0, :lo12:hd_imp_skip_tag
    ldr     w0, [x0]
    cmp     w22, w0
    b.ne    9f
    cmp     w21, #2
    b.eq    2f
    cmp     w21, #1
    b.ne    9f
    adrp    x0, hd_imp_skip
    add     x0, x0, :lo12:hd_imp_skip
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       9f
2:  adrp    x0, hd_imp_skip
    add     x0, x0, :lo12:hd_imp_skip
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
9:  mov     x19, x23
    b       hd_imp_loop
hd_imp_dispatch:
    cmp     w21, #2
    b.eq    hd_imp_close
    bl      html_tag_hidden
    cbz     w0, 1f
    mov     w0, w22
    bl      html_is_void
    cbz     w0, hd_imp_skip_start
    b       hd_imp_next
1:
    // abertura
    cmp     w22, #5
    b.eq    hd_imp_skip_start
    cmp     w22, #6
    b.eq    hd_imp_skip_start
    cmp     w22, #2
    b.eq    hd_imp_skip_start
    cmp     w22, #48
    b.eq    hd_imp_skip_start
    cmp     w22, #52
    b.eq    hd_imp_skip_start
    cmp     w22, #39                // br
    b.ne    1f
    bl      hd_imp_newline
    b       hd_imp_next
1:  cmp     w22, #41                // img
    b.ne    2f
    adrp    x0, html_at_alt
    add     x0, x0, :lo12:html_at_alt
    bl      html_attr
    adrp    x0, html_str_imgtext
    add     x0, x0, :lo12:html_str_imgtext
    mov     w1, #9
    bl      hd_imp_word
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_strlen
    mov     w1, w0
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      hd_imp_word
    adrp    x0, html_str_rbracket
    add     x0, x0, :lo12:html_str_rbracket
    mov     w1, #1
    bl      hd_imp_word
    b       hd_imp_next
2:  cmp     w22, #27
    b.eq    3f
    cmp     w22, #28
    b.ne    4f
3:  adrp    x0, hd_imp_list
    add     x0, x0, :lo12:hd_imp_list
    str     w22, [x0]
    bl      hd_imp_newline
    b       hd_imp_next
4:  cmp     w22, #29                // li
    b.ne    5f
    bl      hd_imp_newline
    adrp    x0, hd_imp_list
    add     x0, x0, :lo12:hd_imp_list
    ldr     w0, [x0]
    cmp     w0, #28
    b.eq    6f
    mov     w0, #7
    b       7f
6:  mov     w0, #8
7:  adrp    x1, hdoc_cur_block
    add     x1, x1, :lo12:hdoc_cur_block
    str     w0, [x1]
    b       hd_imp_next
5:  cmp     w22, #21
    b.lt    8f
    cmp     w22, #26
    b.gt    8f
    bl      hd_imp_newline
    sub     w0, w22, #20
    adrp    x1, hdoc_cur_block
    add     x1, x1, :lo12:hdoc_cur_block
    str     w0, [x1]
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
    b       hd_imp_next
8:  cmp     w22, #20                // blockquote
    b.ne    9f
    bl      hd_imp_newline
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    mov     w1, #9
    str     w1, [x0]
    b       hd_imp_next
9:  cmp     w22, #8
    b.eq    hd_imp_para
    cmp     w22, #7
    b.eq    hd_imp_para
    cmp     w22, #55
    b.eq    hd_imp_para
    cmp     w22, #34
    b.eq    hd_imp_para
    cmp     w22, #35
    b.eq    hd_imp_cell
    cmp     w22, #36
    b.eq    hd_imp_cell
    cmp     w22, #11
    b.ne    10f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
    b       hd_imp_next
10: cmp     w22, #12
    b.ne    11f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_ITALIC
    str     w1, [x0]
    b       hd_imp_next
11: cmp     w22, #13
    b.ne    12f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_UNDER
    str     w1, [x0]
    b       hd_imp_next
12: cmp     w22, #14
    b.ne    13f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_STRIKE
    str     w1, [x0]
    b       hd_imp_next
13: cmp     w22, #10                // a
    b.ne    14f
    adrp    x0, html_at_href
    add     x0, x0, :lo12:html_at_href
    bl      html_attr
    adrp    x0, hdoc_link_n
    add     x0, x0, :lo12:hdoc_link_n
    ldr     w24, [x0]
    cmp     w24, #HDOC_MAX_LINKS
    b.ge    hd_imp_next
    adrp    x0, hdoc_links
    add     x0, x0, :lo12:hdoc_links
    mov     w1, #160
    mul     w1, w24, w1
    add     x0, x0, w1, uxtw
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #160
    bl      html_strcpy
    add     w1, w24, #1
    adrp    x0, hdoc_link_n
    add     x0, x0, :lo12:hdoc_link_n
    str     w1, [x0]
    adrp    x0, hd_imp_link
    add     x0, x0, :lo12:hd_imp_link
    str     w24, [x0]
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    orr     w1, w1, #HTML_ST_UNDER
    str     w1, [x0]
    adrp    x0, hdoc_cur_color
    add     x0, x0, :lo12:hdoc_cur_color
    movz    w1, #23178
    movk    w1, #14, lsl #16
    str     w1, [x0]
    b       hd_imp_next
14: // span/font: cor via style/color
    adrp    x0, html_at_color
    add     x0, x0, :lo12:html_at_color
    bl      html_attr
    cbz     w0, 15f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_color
    cbz     w1, 15f
    adrp    x1, hdoc_cur_color
    add     x1, x1, :lo12:hdoc_cur_color
    str     w0, [x1]
15: adrp    x0, html_at_style
    add     x0, x0, :lo12:html_at_style
    bl      html_attr
    cbz     w0, hd_imp_next
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #512
    bl      html_strcpy
    // reutilizar parser CSS sobre h_* e copiar de volta
    bl      html_cur_defaults
    adrp    x0, h_style_copy
    add     x0, x0, :lo12:h_style_copy
    bl      html_apply_style
    adrp    x0, h_color
    add     x0, x0, :lo12:h_color
    ldr     w0, [x0]
    adrp    x1, hdoc_cur_color
    add     x1, x1, :lo12:hdoc_cur_color
    str     w0, [x1]
    adrp    x0, h_style
    add     x0, x0, :lo12:h_style
    ldr     w0, [x0]
    cbz     w0, hd_imp_next
    adrp    x1, hdoc_cur_style
    add     x1, x1, :lo12:hdoc_cur_style
    ldr     w2, [x1]
    orr     w2, w2, w0
    str     w2, [x1]
    b       hd_imp_next
hd_imp_para:
    bl      hd_imp_newline
    adrp    x0, hdoc_cur_block
    add     x0, x0, :lo12:hdoc_cur_block
    str     wzr, [x0]
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    str     wzr, [x0]
    adrp    x0, hdoc_cur_color
    add     x0, x0, :lo12:hdoc_cur_color
    movz    w1, #12859
    movk    w1, #23, lsl #16
    str     w1, [x0]
    b       hd_imp_next
hd_imp_cell:
    adrp    x0, hd_imp_pending_space
    add     x0, x0, :lo12:hd_imp_pending_space
    mov     w1, #1
    str     w1, [x0]
    b       hd_imp_next
hd_imp_skip_start:
    adrp    x0, hd_imp_skip_tag
    add     x0, x0, :lo12:hd_imp_skip_tag
    str     w22, [x0]
    adrp    x0, hd_imp_skip
    add     x0, x0, :lo12:hd_imp_skip
    mov     w1, #1
    str     w1, [x0]
    b       hd_imp_next
hd_imp_close:
    cmp     w22, #11
    b.ne    1f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    bic     w1, w1, #HTML_ST_BOLD
    str     w1, [x0]
    b       hd_imp_next
1:  cmp     w22, #12
    b.ne    2f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    bic     w1, w1, #HTML_ST_ITALIC
    str     w1, [x0]
    b       hd_imp_next
2:  cmp     w22, #13
    b.ne    3f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    bic     w1, w1, #HTML_ST_UNDER
    str     w1, [x0]
    b       hd_imp_next
3:  cmp     w22, #14
    b.ne    4f
    adrp    x0, hdoc_cur_style
    add     x0, x0, :lo12:hdoc_cur_style
    ldr     w1, [x0]
    bic     w1, w1, #HTML_ST_STRIKE
    str     w1, [x0]
    b       hd_imp_next
4:  cmp     w22, #10
    b.ne    5f
    adrp    x0, hd_imp_link
    add     x0, x0, :lo12:hd_imp_link
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, hdoc_cur_color
    add     x0, x0, :lo12:hdoc_cur_color
    movz    w1, #12859
    movk    w1, #23, lsl #16
    str     w1, [x0]
    b       hd_imp_next
5:  cmp     w22, #27
    b.eq    6f
    cmp     w22, #28
    b.ne    7f
6:  adrp    x0, hd_imp_list
    add     x0, x0, :lo12:hd_imp_list
    str     wzr, [x0]
    bl      hd_imp_newline
    b       hd_imp_next
7:  cmp     w22, #8
    b.eq    hd_imp_para
    cmp     w22, #7
    b.eq    hd_imp_para
    cmp     w22, #55
    b.eq    hd_imp_para
    cmp     w22, #20
    b.eq    hd_imp_para
    cmp     w22, #29
    b.eq    hd_imp_para
    cmp     w22, #34
    b.eq    hd_imp_para
    cmp     w22, #21
    b.lt    hd_imp_next
    cmp     w22, #26
    b.le    hd_imp_para
    b       hd_imp_next
hd_imp_next:
    mov     x19, x23
    b       hd_imp_loop
hd_imp_done:
    adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    str     wzr, [x0]
    adrp    x0, hdoc_anchor
    add     x0, x0, :lo12:hdoc_anchor
    mov     w1, #-1
    str     w1, [x0]
    bl      hd_sync_cur
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// hd_imp_newline: marca quebra (aplicada na proxima palavra)
hd_imp_newline:
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, hd_imp_pending_nl
    add     x0, x0, :lo12:hd_imp_pending_nl
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, hd_imp_pending_space
    add     x0, x0, :lo12:hd_imp_pending_space
    str     wzr, [x0]
9:  ret

// hd_imp_word: x0=bytes w1=len
hd_imp_word:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, hd_imp_pending_nl
    add     x0, x0, :lo12:hd_imp_pending_nl
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, hd_imp_pending_nl
    add     x0, x0, :lo12:hd_imp_pending_nl
    str     wzr, [x0]
    // so quebra se ultimo carater nao for \n
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    cbz     w0, 1f
    sub     w0, w0, #1
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w0, [x1, x0]
    cmp     w0, #10
    b.eq    1f
    mov     w0, #10
    strb    w0, [sp, #32]
    add     x0, sp, #32
    mov     w1, #1
    bl      hd_insert
1:  adrp    x0, hd_imp_pending_space
    add     x0, x0, :lo12:hd_imp_pending_space
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, hd_imp_pending_space
    add     x0, x0, :lo12:hd_imp_pending_space
    str     wzr, [x0]
    adrp    x0, hdoc_len
    add     x0, x0, :lo12:hdoc_len
    ldr     w0, [x0]
    cbz     w0, 2f
    sub     w0, w0, #1
    adrp    x1, hdoc_text
    add     x1, x1, :lo12:hdoc_text
    ldrb    w0, [x1, x0]
    cmp     w0, #10
    b.eq    2f
    cmp     w0, #' '
    b.eq    2f
    mov     w0, #' '
    strb    w0, [sp, #32]
    add     x0, sp, #32
    mov     w1, #1
    bl      hd_insert
2:  adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w21, [x0]
    mov     x0, x19
    mov     w1, w20
    bl      hd_insert
    // aplicar link aos bytes inseridos
    adrp    x0, hd_imp_link
    add     x0, x0, :lo12:hd_imp_link
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    str     w0, [sp, #36]
    mov     w1, w21
3:  adrp    x0, hdoc_cursor
    add     x0, x0, :lo12:hdoc_cursor
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    9f
    mov     w0, w1
    str     w1, [sp, #40]
    bl      hd_attr_ptr
    ldr     w1, [sp, #36]
    str     w1, [x0, #8]
    ldr     w1, [sp, #40]
    add     w1, w1, #1
    b       3b
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- dados ----------
.section .rodata,"a",@progbits
.align 3
html_tag_names:
    .quad html_tn_html, 1
    .quad html_tn_head, 2
    .quad html_tn_body, 3
    .quad html_tn_title, 4
    .quad html_tn_style, 5
    .quad html_tn_script, 6
    .quad html_tn_div, 7
    .quad html_tn_p, 8
    .quad html_tn_span, 9
    .quad html_tn_a, 10
    .quad html_tn_b, 11
    .quad html_tn_strong, 11
    .quad html_tn_i, 12
    .quad html_tn_em, 12
    .quad html_tn_cite, 12
    .quad html_tn_dfn, 12
    .quad html_tn_var, 12
    .quad html_tn_u, 13
    .quad html_tn_ins, 13
    .quad html_tn_s, 14
    .quad html_tn_strike, 14
    .quad html_tn_del, 14
    .quad html_tn_small, 15
    .quad html_tn_big, 16
    .quad html_tn_sub, 17
    .quad html_tn_sup, 17
    .quad html_tn_code, 18
    .quad html_tn_tt, 18
    .quad html_tn_kbd, 18
    .quad html_tn_samp, 18
    .quad html_tn_pre, 19
    .quad html_tn_blockquote, 20
    .quad html_tn_h1, 21
    .quad html_tn_h2, 22
    .quad html_tn_h3, 23
    .quad html_tn_h4, 24
    .quad html_tn_h5, 25
    .quad html_tn_h6, 26
    .quad html_tn_ul, 27
    .quad html_tn_ol, 28
    .quad html_tn_li, 29
    .quad html_tn_dl, 30
    .quad html_tn_dt, 31
    .quad html_tn_dd, 32
    .quad html_tn_table, 33
    .quad html_tn_tr, 34
    .quad html_tn_td, 35
    .quad html_tn_th, 36
    .quad html_tn_caption, 37
    .quad html_tn_thead, 38
    .quad html_tn_tbody, 38
    .quad html_tn_tfoot, 38
    .quad html_tn_br, 39
    .quad html_tn_hr, 40
    .quad html_tn_img, 41
    .quad html_tn_font, 42
    .quad html_tn_center, 43
    .quad html_tn_mark, 44
    .quad html_tn_q, 45
    .quad html_tn_button, 46
    .quad html_tn_input, 47
    .quad html_tn_select, 48
    .quad html_tn_textarea, 49
    .quad html_tn_label, 50
    .quad html_tn_form, 51
    .quad html_tn_iframe, 52
    .quad html_tn_video, 52
    .quad html_tn_audio, 52
    .quad html_tn_object, 52
    .quad html_tn_embed, 52
    .quad html_tn_svg, 52
    .quad html_tn_canvas, 52
    .quad html_tn_details, 53
    .quad html_tn_summary, 53
    .quad html_tn_figure, 54
    .quad html_tn_figcaption, 54
    .quad html_tn_section, 55
    .quad html_tn_article, 55
    .quad html_tn_header, 55
    .quad html_tn_footer, 55
    .quad html_tn_main, 55
    .quad html_tn_nav, 55
    .quad html_tn_aside, 55
    .quad html_tn_address, 55
    .quad html_tn_hgroup, 55
    .quad html_tn_fieldset, 55
    .quad html_tn_legend, 55
    .quad html_tn_meta, 56
    .quad html_tn_link, 56
    .quad html_tn_base, 56
    .quad html_tn_wbr, 57
    .quad html_tn_nobr, 9
    .quad html_tn_abbr, 9
    .quad html_tn_time, 9
    .quad html_tn_data, 9
    .quad html_tn_bdi, 9
    .quad html_tn_bdo, 9
    .quad html_tn_ruby, 9
    .quad html_tn_rt, 9
    .quad html_tn_rp, 9
    .quad html_tn_option, 9
    .quad html_tn_optgroup, 9
    .quad html_tn_colgroup, 38
    .quad html_tn_col, 56
    .quad html_tn_area, 56
    .quad html_tn_source, 56
    .quad html_tn_track, 56
    .quad html_tn_picture, 54
    .quad html_tn_menu, 27
    .quad html_tn_search, 55
    .quad html_tn_dialog, 55
    .quad html_tn_template, 5
    .quad html_tn_noscript, 7
    .quad 0, 0
html_tn_html: .asciz "html"
html_tn_head: .asciz "head"
html_tn_body: .asciz "body"
html_tn_title: .asciz "title"
html_tn_style: .asciz "style"
html_tn_script: .asciz "script"
html_tn_div: .asciz "div"
html_tn_p: .asciz "p"
html_tn_span: .asciz "span"
html_tn_a: .asciz "a"
html_tn_b: .asciz "b"
html_tn_strong: .asciz "strong"
html_tn_i: .asciz "i"
html_tn_em: .asciz "em"
html_tn_cite: .asciz "cite"
html_tn_dfn: .asciz "dfn"
html_tn_var: .asciz "var"
html_tn_u: .asciz "u"
html_tn_ins: .asciz "ins"
html_tn_s: .asciz "s"
html_tn_strike: .asciz "strike"
html_tn_del: .asciz "del"
html_tn_small: .asciz "small"
html_tn_big: .asciz "big"
html_tn_sub: .asciz "sub"
html_tn_sup: .asciz "sup"
html_tn_code: .asciz "code"
html_tn_tt: .asciz "tt"
html_tn_kbd: .asciz "kbd"
html_tn_samp: .asciz "samp"
html_tn_pre: .asciz "pre"
html_tn_blockquote: .asciz "blockquote"
html_tn_h1: .asciz "h1"
html_tn_h2: .asciz "h2"
html_tn_h3: .asciz "h3"
html_tn_h4: .asciz "h4"
html_tn_h5: .asciz "h5"
html_tn_h6: .asciz "h6"
html_tn_ul: .asciz "ul"
html_tn_ol: .asciz "ol"
html_tn_li: .asciz "li"
html_tn_dl: .asciz "dl"
html_tn_dt: .asciz "dt"
html_tn_dd: .asciz "dd"
html_tn_table: .asciz "table"
html_tn_tr: .asciz "tr"
html_tn_td: .asciz "td"
html_tn_th: .asciz "th"
html_tn_caption: .asciz "caption"
html_tn_thead: .asciz "thead"
html_tn_tbody: .asciz "tbody"
html_tn_tfoot: .asciz "tfoot"
html_tn_br: .asciz "br"
html_tn_hr: .asciz "hr"
html_tn_img: .asciz "img"
html_tn_font: .asciz "font"
html_tn_center: .asciz "center"
html_tn_mark: .asciz "mark"
html_tn_q: .asciz "q"
html_tn_button: .asciz "button"
html_tn_input: .asciz "input"
html_tn_select: .asciz "select"
html_tn_textarea: .asciz "textarea"
html_tn_label: .asciz "label"
html_tn_form: .asciz "form"
html_tn_iframe: .asciz "iframe"
html_tn_video: .asciz "video"
html_tn_audio: .asciz "audio"
html_tn_object: .asciz "object"
html_tn_embed: .asciz "embed"
html_tn_svg: .asciz "svg"
html_tn_canvas: .asciz "canvas"
html_tn_details: .asciz "details"
html_tn_summary: .asciz "summary"
html_tn_figure: .asciz "figure"
html_tn_figcaption: .asciz "figcaption"
html_tn_section: .asciz "section"
html_tn_article: .asciz "article"
html_tn_header: .asciz "header"
html_tn_footer: .asciz "footer"
html_tn_main: .asciz "main"
html_tn_nav: .asciz "nav"
html_tn_aside: .asciz "aside"
html_tn_address: .asciz "address"
html_tn_hgroup: .asciz "hgroup"
html_tn_fieldset: .asciz "fieldset"
html_tn_legend: .asciz "legend"
html_tn_meta: .asciz "meta"
html_tn_link: .asciz "link"
html_tn_base: .asciz "base"
html_tn_wbr: .asciz "wbr"
html_tn_nobr: .asciz "nobr"
html_tn_abbr: .asciz "abbr"
html_tn_time: .asciz "time"
html_tn_data: .asciz "data"
html_tn_bdi: .asciz "bdi"
html_tn_bdo: .asciz "bdo"
html_tn_ruby: .asciz "ruby"
html_tn_rt: .asciz "rt"
html_tn_rp: .asciz "rp"
html_tn_option: .asciz "option"
html_tn_optgroup: .asciz "optgroup"
html_tn_colgroup: .asciz "colgroup"
html_tn_col: .asciz "col"
html_tn_area: .asciz "area"
html_tn_source: .asciz "source"
html_tn_track: .asciz "track"
html_tn_picture: .asciz "picture"
html_tn_menu: .asciz "menu"
html_tn_search: .asciz "search"
html_tn_dialog: .asciz "dialog"
html_tn_template: .asciz "template"
html_tn_noscript: .asciz "noscript"
.align 3
html_color_names:
    .quad html_cn_black, 0x000000
    .quad html_cn_silver, 0xC0C0C0
    .quad html_cn_gray, 0x808080
    .quad html_cn_grey, 0x808080
    .quad html_cn_white, 0xFFFFFF
    .quad html_cn_maroon, 0x800000
    .quad html_cn_red, 0xFF0000
    .quad html_cn_purple, 0x800080
    .quad html_cn_fuchsia, 0xFF00FF
    .quad html_cn_green, 0x008000
    .quad html_cn_lime, 0x00FF00
    .quad html_cn_olive, 0x808000
    .quad html_cn_yellow, 0xFFFF00
    .quad html_cn_navy, 0x000080
    .quad html_cn_blue, 0x0000FF
    .quad html_cn_teal, 0x008080
    .quad html_cn_aqua, 0x00FFFF
    .quad html_cn_orange, 0xFFA500
    .quad html_cn_pink, 0xFFC0CB
    .quad html_cn_brown, 0xA52A2A
    .quad html_cn_cyan, 0x00FFFF
    .quad html_cn_magenta, 0xFF00FF
    .quad html_cn_gold, 0xFFD700
    .quad html_cn_beige, 0xF5F5DC
    .quad html_cn_ivory, 0xFFFFF0
    .quad html_cn_coral, 0xFF7F50
    .quad html_cn_salmon, 0xFA8072
    .quad html_cn_khaki, 0xF0E68C
    .quad html_cn_lavender, 0xE6E6FA
    .quad html_cn_turquoise, 0x40E0D0
    .quad html_cn_violet, 0xEE82EE
    .quad html_cn_indigo, 0x4B0082
    .quad html_cn_crimson, 0xDC143C
    .quad html_cn_darkblue, 0x00008B
    .quad html_cn_darkgreen, 0x006400
    .quad html_cn_darkgray, 0xA9A9A9
    .quad html_cn_darkgrey, 0xA9A9A9
    .quad html_cn_lightgray, 0xD3D3D3
    .quad html_cn_lightgrey, 0xD3D3D3
    .quad html_cn_lightblue, 0xADD8E6
    .quad html_cn_lightgreen, 0x90EE90
    .quad html_cn_darkred, 0x8B0000
    .quad html_cn_royalblue, 0x4169E1
    .quad html_cn_steelblue, 0x4682B4
    .quad html_cn_seagreen, 0x2E8B57
    .quad html_cn_forestgreen, 0x228B22
    .quad html_cn_slategray, 0x708090
    .quad html_cn_dimgray, 0x696969
    .quad html_cn_whitesmoke, 0xF5F5F5
    .quad html_cn_snow, 0xFFFAFA
    .quad html_cn_transparent, 0xFFFFFF
    .quad html_cn_rebeccapurple, 0x663399
    .quad html_cn_tomato, 0xFF6347
    .quad html_cn_orangered, 0xFF4500
    .quad html_cn_deeppink, 0xFF1493
    .quad html_cn_mediumblue, 0x0000CD
    .quad html_cn_springgreen, 0x00FF7F
    .quad html_cn_skyblue, 0x87CEEB
    .quad html_cn_peru, 0xCD853F
    .quad html_cn_chocolate, 0xD2691E
    .quad html_cn_firebrick, 0xB22222
    .quad html_cn_goldenrod, 0xDAA520
    .quad html_cn_hotpink, 0xFF69B4
    .quad html_cn_limegreen, 0x32CD32
    .quad html_cn_midnightblue, 0x191970
    .quad 0, 0
html_cn_black: .asciz "black"
html_cn_silver: .asciz "silver"
html_cn_gray: .asciz "gray"
html_cn_grey: .asciz "grey"
html_cn_white: .asciz "white"
html_cn_maroon: .asciz "maroon"
html_cn_red: .asciz "red"
html_cn_purple: .asciz "purple"
html_cn_fuchsia: .asciz "fuchsia"
html_cn_green: .asciz "green"
html_cn_lime: .asciz "lime"
html_cn_olive: .asciz "olive"
html_cn_yellow: .asciz "yellow"
html_cn_navy: .asciz "navy"
html_cn_blue: .asciz "blue"
html_cn_teal: .asciz "teal"
html_cn_aqua: .asciz "aqua"
html_cn_orange: .asciz "orange"
html_cn_pink: .asciz "pink"
html_cn_brown: .asciz "brown"
html_cn_cyan: .asciz "cyan"
html_cn_magenta: .asciz "magenta"
html_cn_gold: .asciz "gold"
html_cn_beige: .asciz "beige"
html_cn_ivory: .asciz "ivory"
html_cn_coral: .asciz "coral"
html_cn_salmon: .asciz "salmon"
html_cn_khaki: .asciz "khaki"
html_cn_lavender: .asciz "lavender"
html_cn_turquoise: .asciz "turquoise"
html_cn_violet: .asciz "violet"
html_cn_indigo: .asciz "indigo"
html_cn_crimson: .asciz "crimson"
html_cn_darkblue: .asciz "darkblue"
html_cn_darkgreen: .asciz "darkgreen"
html_cn_darkgray: .asciz "darkgray"
html_cn_darkgrey: .asciz "darkgrey"
html_cn_lightgray: .asciz "lightgray"
html_cn_lightgrey: .asciz "lightgrey"
html_cn_lightblue: .asciz "lightblue"
html_cn_lightgreen: .asciz "lightgreen"
html_cn_darkred: .asciz "darkred"
html_cn_royalblue: .asciz "royalblue"
html_cn_steelblue: .asciz "steelblue"
html_cn_seagreen: .asciz "seagreen"
html_cn_forestgreen: .asciz "forestgreen"
html_cn_slategray: .asciz "slategray"
html_cn_dimgray: .asciz "dimgray"
html_cn_whitesmoke: .asciz "whitesmoke"
html_cn_snow: .asciz "snow"
html_cn_transparent: .asciz "transparent"
html_cn_rebeccapurple: .asciz "rebeccapurple"
html_cn_tomato: .asciz "tomato"
html_cn_orangered: .asciz "orangered"
html_cn_deeppink: .asciz "deeppink"
html_cn_mediumblue: .asciz "mediumblue"
html_cn_springgreen: .asciz "springgreen"
html_cn_skyblue: .asciz "skyblue"
html_cn_peru: .asciz "peru"
html_cn_chocolate: .asciz "chocolate"
html_cn_firebrick: .asciz "firebrick"
html_cn_goldenrod: .asciz "goldenrod"
html_cn_hotpink: .asciz "hotpink"
html_cn_limegreen: .asciz "limegreen"
html_cn_midnightblue: .asciz "midnightblue"
.align 3
html_entities:
    .quad html_en_AElig, 198
    .quad html_en_Aacute, 193
    .quad html_en_Acirc, 194
    .quad html_en_Agrave, 192
    .quad html_en_Alpha, 913
    .quad html_en_Aring, 197
    .quad html_en_Atilde, 195
    .quad html_en_Auml, 196
    .quad html_en_Beta, 914
    .quad html_en_Ccedil, 199
    .quad html_en_Chi, 935
    .quad html_en_Dagger, 8225
    .quad html_en_Delta, 916
    .quad html_en_ETH, 208
    .quad html_en_Eacute, 201
    .quad html_en_Ecirc, 202
    .quad html_en_Egrave, 200
    .quad html_en_Epsilon, 917
    .quad html_en_Eta, 919
    .quad html_en_Euml, 203
    .quad html_en_Gamma, 915
    .quad html_en_Iacute, 205
    .quad html_en_Icirc, 206
    .quad html_en_Igrave, 204
    .quad html_en_Iota, 921
    .quad html_en_Iuml, 207
    .quad html_en_Kappa, 922
    .quad html_en_Lambda, 923
    .quad html_en_Mu, 924
    .quad html_en_Ntilde, 209
    .quad html_en_Nu, 925
    .quad html_en_OElig, 338
    .quad html_en_Oacute, 211
    .quad html_en_Ocirc, 212
    .quad html_en_Ograve, 210
    .quad html_en_Omega, 937
    .quad html_en_Omicron, 927
    .quad html_en_Oslash, 216
    .quad html_en_Otilde, 213
    .quad html_en_Ouml, 214
    .quad html_en_Phi, 934
    .quad html_en_Pi, 928
    .quad html_en_Prime, 8243
    .quad html_en_Psi, 936
    .quad html_en_Rho, 929
    .quad html_en_Scaron, 352
    .quad html_en_Sigma, 931
    .quad html_en_THORN, 222
    .quad html_en_Tau, 932
    .quad html_en_Theta, 920
    .quad html_en_Uacute, 218
    .quad html_en_Ucirc, 219
    .quad html_en_Ugrave, 217
    .quad html_en_Upsilon, 933
    .quad html_en_Uuml, 220
    .quad html_en_Xi, 926
    .quad html_en_Yacute, 221
    .quad html_en_Yuml, 376
    .quad html_en_Zeta, 918
    .quad html_en_aacute, 225
    .quad html_en_acirc, 226
    .quad html_en_acute, 180
    .quad html_en_aelig, 230
    .quad html_en_agrave, 224
    .quad html_en_alefsym, 8501
    .quad html_en_alpha, 945
    .quad html_en_amp, 38
    .quad html_en_and, 8743
    .quad html_en_ang, 8736
    .quad html_en_apos, 39
    .quad html_en_aring, 229
    .quad html_en_asymp, 8776
    .quad html_en_atilde, 227
    .quad html_en_auml, 228
    .quad html_en_bdquo, 8222
    .quad html_en_beta, 946
    .quad html_en_brvbar, 166
    .quad html_en_bull, 8226
    .quad html_en_cap, 8745
    .quad html_en_ccedil, 231
    .quad html_en_cedil, 184
    .quad html_en_cent, 162
    .quad html_en_check, 10003
    .quad html_en_chi, 967
    .quad html_en_circ, 710
    .quad html_en_clubs, 9827
    .quad html_en_cong, 8773
    .quad html_en_copy, 169
    .quad html_en_crarr, 8629
    .quad html_en_cup, 8746
    .quad html_en_curren, 164
    .quad html_en_dArr, 8659
    .quad html_en_dagger, 8224
    .quad html_en_darr, 8595
    .quad html_en_deg, 176
    .quad html_en_delta, 948
    .quad html_en_diams, 9830
    .quad html_en_divide, 247
    .quad html_en_eacute, 233
    .quad html_en_ecirc, 234
    .quad html_en_egrave, 232
    .quad html_en_empty, 8709
    .quad html_en_emsp, 8195
    .quad html_en_ensp, 8194
    .quad html_en_epsilon, 949
    .quad html_en_equiv, 8801
    .quad html_en_eta, 951
    .quad html_en_eth, 240
    .quad html_en_euml, 235
    .quad html_en_euro, 8364
    .quad html_en_exist, 8707
    .quad html_en_fnof, 402
    .quad html_en_forall, 8704
    .quad html_en_frac12, 189
    .quad html_en_frac14, 188
    .quad html_en_frac34, 190
    .quad html_en_frasl, 8260
    .quad html_en_gamma, 947
    .quad html_en_ge, 8805
    .quad html_en_gt, 62
    .quad html_en_hArr, 8660
    .quad html_en_harr, 8596
    .quad html_en_hearts, 9829
    .quad html_en_hellip, 8230
    .quad html_en_iacute, 237
    .quad html_en_icirc, 238
    .quad html_en_iexcl, 161
    .quad html_en_igrave, 236
    .quad html_en_image, 8465
    .quad html_en_infin, 8734
    .quad html_en_int, 8747
    .quad html_en_iota, 953
    .quad html_en_iquest, 191
    .quad html_en_isin, 8712
    .quad html_en_iuml, 239
    .quad html_en_kappa, 954
    .quad html_en_lArr, 8656
    .quad html_en_lambda, 955
    .quad html_en_lang, 9001
    .quad html_en_laquo, 171
    .quad html_en_larr, 8592
    .quad html_en_lceil, 8968
    .quad html_en_ldquo, 8220
    .quad html_en_le, 8804
    .quad html_en_lfloor, 8970
    .quad html_en_lowast, 8727
    .quad html_en_loz, 9674
    .quad html_en_lrm, 8206
    .quad html_en_lsaquo, 8249
    .quad html_en_lsquo, 8216
    .quad html_en_lt, 60
    .quad html_en_macr, 175
    .quad html_en_mdash, 8212
    .quad html_en_micro, 181
    .quad html_en_middot, 183
    .quad html_en_minus, 8722
    .quad html_en_mu, 956
    .quad html_en_nabla, 8711
    .quad html_en_nbsp, 160
    .quad html_en_ndash, 8211
    .quad html_en_ne, 8800
    .quad html_en_ni, 8715
    .quad html_en_not, 172
    .quad html_en_notin, 8713
    .quad html_en_nsub, 8836
    .quad html_en_ntilde, 241
    .quad html_en_nu, 957
    .quad html_en_oacute, 243
    .quad html_en_ocirc, 244
    .quad html_en_oelig, 339
    .quad html_en_ograve, 242
    .quad html_en_oline, 8254
    .quad html_en_omega, 969
    .quad html_en_omicron, 959
    .quad html_en_oplus, 8853
    .quad html_en_or, 8744
    .quad html_en_ordf, 170
    .quad html_en_ordm, 186
    .quad html_en_oslash, 248
    .quad html_en_otilde, 245
    .quad html_en_otimes, 8855
    .quad html_en_ouml, 246
    .quad html_en_para, 182
    .quad html_en_part, 8706
    .quad html_en_permil, 8240
    .quad html_en_perp, 8869
    .quad html_en_phi, 966
    .quad html_en_pi, 960
    .quad html_en_piv, 982
    .quad html_en_plusmn, 177
    .quad html_en_pound, 163
    .quad html_en_prime, 8242
    .quad html_en_prod, 8719
    .quad html_en_prop, 8733
    .quad html_en_psi, 968
    .quad html_en_quot, 34
    .quad html_en_rArr, 8658
    .quad html_en_radic, 8730
    .quad html_en_rang, 9002
    .quad html_en_raquo, 187
    .quad html_en_rarr, 8594
    .quad html_en_rceil, 8969
    .quad html_en_rdquo, 8221
    .quad html_en_real, 8476
    .quad html_en_reg, 174
    .quad html_en_rfloor, 8971
    .quad html_en_rho, 961
    .quad html_en_rlm, 8207
    .quad html_en_rsaquo, 8250
    .quad html_en_rsquo, 8217
    .quad html_en_sbquo, 8218
    .quad html_en_scaron, 353
    .quad html_en_sdot, 8901
    .quad html_en_sect, 167
    .quad html_en_shy, 173
    .quad html_en_sigma, 963
    .quad html_en_sigmaf, 962
    .quad html_en_sim, 8764
    .quad html_en_spades, 9824
    .quad html_en_sub, 8834
    .quad html_en_sube, 8838
    .quad html_en_sum, 8721
    .quad html_en_sup, 8835
    .quad html_en_sup1, 185
    .quad html_en_sup2, 178
    .quad html_en_sup3, 179
    .quad html_en_supe, 8839
    .quad html_en_szlig, 223
    .quad html_en_tau, 964
    .quad html_en_there4, 8756
    .quad html_en_theta, 952
    .quad html_en_thetasym, 977
    .quad html_en_thinsp, 8201
    .quad html_en_thorn, 254
    .quad html_en_tilde, 732
    .quad html_en_times, 215
    .quad html_en_trade, 8482
    .quad html_en_uArr, 8657
    .quad html_en_uacute, 250
    .quad html_en_uarr, 8593
    .quad html_en_ucirc, 251
    .quad html_en_ugrave, 249
    .quad html_en_uml, 168
    .quad html_en_upsih, 978
    .quad html_en_upsilon, 965
    .quad html_en_uuml, 252
    .quad html_en_weierp, 8472
    .quad html_en_xi, 958
    .quad html_en_yacute, 253
    .quad html_en_yen, 165
    .quad html_en_yuml, 255
    .quad html_en_zeta, 950
    .quad html_en_zwj, 8205
    .quad html_en_zwnj, 8204
    .quad 0, 0
html_en_AElig: .asciz "AElig"
html_en_Aacute: .asciz "Aacute"
html_en_Acirc: .asciz "Acirc"
html_en_Agrave: .asciz "Agrave"
html_en_Alpha: .asciz "Alpha"
html_en_Aring: .asciz "Aring"
html_en_Atilde: .asciz "Atilde"
html_en_Auml: .asciz "Auml"
html_en_Beta: .asciz "Beta"
html_en_Ccedil: .asciz "Ccedil"
html_en_Chi: .asciz "Chi"
html_en_Dagger: .asciz "Dagger"
html_en_Delta: .asciz "Delta"
html_en_ETH: .asciz "ETH"
html_en_Eacute: .asciz "Eacute"
html_en_Ecirc: .asciz "Ecirc"
html_en_Egrave: .asciz "Egrave"
html_en_Epsilon: .asciz "Epsilon"
html_en_Eta: .asciz "Eta"
html_en_Euml: .asciz "Euml"
html_en_Gamma: .asciz "Gamma"
html_en_Iacute: .asciz "Iacute"
html_en_Icirc: .asciz "Icirc"
html_en_Igrave: .asciz "Igrave"
html_en_Iota: .asciz "Iota"
html_en_Iuml: .asciz "Iuml"
html_en_Kappa: .asciz "Kappa"
html_en_Lambda: .asciz "Lambda"
html_en_Mu: .asciz "Mu"
html_en_Ntilde: .asciz "Ntilde"
html_en_Nu: .asciz "Nu"
html_en_OElig: .asciz "OElig"
html_en_Oacute: .asciz "Oacute"
html_en_Ocirc: .asciz "Ocirc"
html_en_Ograve: .asciz "Ograve"
html_en_Omega: .asciz "Omega"
html_en_Omicron: .asciz "Omicron"
html_en_Oslash: .asciz "Oslash"
html_en_Otilde: .asciz "Otilde"
html_en_Ouml: .asciz "Ouml"
html_en_Phi: .asciz "Phi"
html_en_Pi: .asciz "Pi"
html_en_Prime: .asciz "Prime"
html_en_Psi: .asciz "Psi"
html_en_Rho: .asciz "Rho"
html_en_Scaron: .asciz "Scaron"
html_en_Sigma: .asciz "Sigma"
html_en_THORN: .asciz "THORN"
html_en_Tau: .asciz "Tau"
html_en_Theta: .asciz "Theta"
html_en_Uacute: .asciz "Uacute"
html_en_Ucirc: .asciz "Ucirc"
html_en_Ugrave: .asciz "Ugrave"
html_en_Upsilon: .asciz "Upsilon"
html_en_Uuml: .asciz "Uuml"
html_en_Xi: .asciz "Xi"
html_en_Yacute: .asciz "Yacute"
html_en_Yuml: .asciz "Yuml"
html_en_Zeta: .asciz "Zeta"
html_en_aacute: .asciz "aacute"
html_en_acirc: .asciz "acirc"
html_en_acute: .asciz "acute"
html_en_aelig: .asciz "aelig"
html_en_agrave: .asciz "agrave"
html_en_alefsym: .asciz "alefsym"
html_en_alpha: .asciz "alpha"
html_en_amp: .asciz "amp"
html_en_and: .asciz "and"
html_en_ang: .asciz "ang"
html_en_apos: .asciz "apos"
html_en_aring: .asciz "aring"
html_en_asymp: .asciz "asymp"
html_en_atilde: .asciz "atilde"
html_en_auml: .asciz "auml"
html_en_bdquo: .asciz "bdquo"
html_en_beta: .asciz "beta"
html_en_brvbar: .asciz "brvbar"
html_en_bull: .asciz "bull"
html_en_cap: .asciz "cap"
html_en_ccedil: .asciz "ccedil"
html_en_cedil: .asciz "cedil"
html_en_cent: .asciz "cent"
html_en_check: .asciz "check"
html_en_chi: .asciz "chi"
html_en_circ: .asciz "circ"
html_en_clubs: .asciz "clubs"
html_en_cong: .asciz "cong"
html_en_copy: .asciz "copy"
html_en_crarr: .asciz "crarr"
html_en_cup: .asciz "cup"
html_en_curren: .asciz "curren"
html_en_dArr: .asciz "dArr"
html_en_dagger: .asciz "dagger"
html_en_darr: .asciz "darr"
html_en_deg: .asciz "deg"
html_en_delta: .asciz "delta"
html_en_diams: .asciz "diams"
html_en_divide: .asciz "divide"
html_en_eacute: .asciz "eacute"
html_en_ecirc: .asciz "ecirc"
html_en_egrave: .asciz "egrave"
html_en_empty: .asciz "empty"
html_en_emsp: .asciz "emsp"
html_en_ensp: .asciz "ensp"
html_en_epsilon: .asciz "epsilon"
html_en_equiv: .asciz "equiv"
html_en_eta: .asciz "eta"
html_en_eth: .asciz "eth"
html_en_euml: .asciz "euml"
html_en_euro: .asciz "euro"
html_en_exist: .asciz "exist"
html_en_fnof: .asciz "fnof"
html_en_forall: .asciz "forall"
html_en_frac12: .asciz "frac12"
html_en_frac14: .asciz "frac14"
html_en_frac34: .asciz "frac34"
html_en_frasl: .asciz "frasl"
html_en_gamma: .asciz "gamma"
html_en_ge: .asciz "ge"
html_en_gt: .asciz "gt"
html_en_hArr: .asciz "hArr"
html_en_harr: .asciz "harr"
html_en_hearts: .asciz "hearts"
html_en_hellip: .asciz "hellip"
html_en_iacute: .asciz "iacute"
html_en_icirc: .asciz "icirc"
html_en_iexcl: .asciz "iexcl"
html_en_igrave: .asciz "igrave"
html_en_image: .asciz "image"
html_en_infin: .asciz "infin"
html_en_int: .asciz "int"
html_en_iota: .asciz "iota"
html_en_iquest: .asciz "iquest"
html_en_isin: .asciz "isin"
html_en_iuml: .asciz "iuml"
html_en_kappa: .asciz "kappa"
html_en_lArr: .asciz "lArr"
html_en_lambda: .asciz "lambda"
html_en_lang: .asciz "lang"
html_en_laquo: .asciz "laquo"
html_en_larr: .asciz "larr"
html_en_lceil: .asciz "lceil"
html_en_ldquo: .asciz "ldquo"
html_en_le: .asciz "le"
html_en_lfloor: .asciz "lfloor"
html_en_lowast: .asciz "lowast"
html_en_loz: .asciz "loz"
html_en_lrm: .asciz "lrm"
html_en_lsaquo: .asciz "lsaquo"
html_en_lsquo: .asciz "lsquo"
html_en_lt: .asciz "lt"
html_en_macr: .asciz "macr"
html_en_mdash: .asciz "mdash"
html_en_micro: .asciz "micro"
html_en_middot: .asciz "middot"
html_en_minus: .asciz "minus"
html_en_mu: .asciz "mu"
html_en_nabla: .asciz "nabla"
html_en_nbsp: .asciz "nbsp"
html_en_ndash: .asciz "ndash"
html_en_ne: .asciz "ne"
html_en_ni: .asciz "ni"
html_en_not: .asciz "not"
html_en_notin: .asciz "notin"
html_en_nsub: .asciz "nsub"
html_en_ntilde: .asciz "ntilde"
html_en_nu: .asciz "nu"
html_en_oacute: .asciz "oacute"
html_en_ocirc: .asciz "ocirc"
html_en_oelig: .asciz "oelig"
html_en_ograve: .asciz "ograve"
html_en_oline: .asciz "oline"
html_en_omega: .asciz "omega"
html_en_omicron: .asciz "omicron"
html_en_oplus: .asciz "oplus"
html_en_or: .asciz "or"
html_en_ordf: .asciz "ordf"
html_en_ordm: .asciz "ordm"
html_en_oslash: .asciz "oslash"
html_en_otilde: .asciz "otilde"
html_en_otimes: .asciz "otimes"
html_en_ouml: .asciz "ouml"
html_en_para: .asciz "para"
html_en_part: .asciz "part"
html_en_permil: .asciz "permil"
html_en_perp: .asciz "perp"
html_en_phi: .asciz "phi"
html_en_pi: .asciz "pi"
html_en_piv: .asciz "piv"
html_en_plusmn: .asciz "plusmn"
html_en_pound: .asciz "pound"
html_en_prime: .asciz "prime"
html_en_prod: .asciz "prod"
html_en_prop: .asciz "prop"
html_en_psi: .asciz "psi"
html_en_quot: .asciz "quot"
html_en_rArr: .asciz "rArr"
html_en_radic: .asciz "radic"
html_en_rang: .asciz "rang"
html_en_raquo: .asciz "raquo"
html_en_rarr: .asciz "rarr"
html_en_rceil: .asciz "rceil"
html_en_rdquo: .asciz "rdquo"
html_en_real: .asciz "real"
html_en_reg: .asciz "reg"
html_en_rfloor: .asciz "rfloor"
html_en_rho: .asciz "rho"
html_en_rlm: .asciz "rlm"
html_en_rsaquo: .asciz "rsaquo"
html_en_rsquo: .asciz "rsquo"
html_en_sbquo: .asciz "sbquo"
html_en_scaron: .asciz "scaron"
html_en_sdot: .asciz "sdot"
html_en_sect: .asciz "sect"
html_en_shy: .asciz "shy"
html_en_sigma: .asciz "sigma"
html_en_sigmaf: .asciz "sigmaf"
html_en_sim: .asciz "sim"
html_en_spades: .asciz "spades"
html_en_sub: .asciz "sub"
html_en_sube: .asciz "sube"
html_en_sum: .asciz "sum"
html_en_sup: .asciz "sup"
html_en_sup1: .asciz "sup1"
html_en_sup2: .asciz "sup2"
html_en_sup3: .asciz "sup3"
html_en_supe: .asciz "supe"
html_en_szlig: .asciz "szlig"
html_en_tau: .asciz "tau"
html_en_there4: .asciz "there4"
html_en_theta: .asciz "theta"
html_en_thetasym: .asciz "thetasym"
html_en_thinsp: .asciz "thinsp"
html_en_thorn: .asciz "thorn"
html_en_tilde: .asciz "tilde"
html_en_times: .asciz "times"
html_en_trade: .asciz "trade"
html_en_uArr: .asciz "uArr"
html_en_uacute: .asciz "uacute"
html_en_uarr: .asciz "uarr"
html_en_ucirc: .asciz "ucirc"
html_en_ugrave: .asciz "ugrave"
html_en_uml: .asciz "uml"
html_en_upsih: .asciz "upsih"
html_en_upsilon: .asciz "upsilon"
html_en_uuml: .asciz "uuml"
html_en_weierp: .asciz "weierp"
html_en_xi: .asciz "xi"
html_en_yacute: .asciz "yacute"
html_en_yen: .asciz "yen"
html_en_yuml: .asciz "yuml"
html_en_zeta: .asciz "zeta"
html_en_zwj: .asciz "zwj"
html_en_zwnj: .asciz "zwnj"
html_str_rgb: .asciz "rgb"
html_str_center: .asciz "center"
html_str_right: .asciz "right"
html_str_left: .asciz "left"
html_str_justify: .asciz "justify"
html_str_bold: .asciz "bold"
html_str_italic: .asciz "italic"
html_str_oblique: .asciz "oblique"
html_str_underline: .asciz "underline"
html_str_linethrough: .asciz "line-through"
html_str_small: .asciz "small"
html_str_large: .asciz "large"
html_str_none: .asciz "none"
html_str_hidden: .asciz "hidden"
html_str_cdata: .asciz "<![CDATA["
html_str_base: .asciz "base"
html_str_space: .asciz " "
html_str_lt: .asciz "<"
html_str_quot: .asciz "\""
html_str_lbracket: .asciz "["
html_str_rbracket: .asciz "]"
html_str_bullet: .asciz "\342\200\242"
html_str_image: .asciz "[Imagem]"
html_str_embed: .asciz "[Conteudo incorporado]"
html_str_checkbox: .asciz "checkbox"
html_str_radio: .asciz "radio"
html_str_cbbox: .asciz "[ ]"
html_str_radiobox: .asciz "( )"
html_str_inputbox: .asciz "[________]"
html_str_selectbox: .asciz "[Selecionar]"
html_str_hrtext: .asciz "---"
html_str_imgtext: .asciz "[Imagem: "
html_str_amp: .asciz "&amp;"
html_str_lt_ent: .asciz "&lt;"
html_str_gt_ent: .asciz "&gt;"
html_str_quot_ent: .asciz "&quot;"
html_str_num_ent: .asciz "&#"
html_str_doc_open: .asciz "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"></head><body>\n"
html_str_doc_close: .asciz "</body></html>\n"
html_str_ul_open: .asciz "<ul>\n"
html_str_ul_close: .asciz "</ul>\n"
html_str_ol_open: .asciz "<ol>\n"
html_str_ol_close: .asciz "</ol>\n"
html_str_li_open: .asciz "<li"
html_str_li_close: .asciz "</li>"
html_str_quote_open: .asciz "<blockquote"
html_str_quote_close: .asciz "</blockquote>"
html_str_p_open: .asciz "<p"
html_str_p_close: .asciz "</p>"
html_str_h_open: .asciz "<h"
html_str_h_close: .asciz "</h"
html_str_align_attr: .asciz " align=\""
html_str_br: .asciz "<br>"
html_str_a_open: .asciz "<a href=\""
html_str_a_mid: .asciz "\">"
html_str_a_close: .asciz "</a>"
html_str_span_open: .asciz "<span style=\"color:#"
html_str_span_mid: .asciz "\">"
html_str_span_close: .asciz "</span>"
html_str_fontsize: .asciz ";font-size:"
html_str_px20: .asciz "20px"
html_str_px12: .asciz "12px"
html_str_b_open: .asciz "<b>"
html_str_b_close: .asciz "</b>"
html_str_i_open: .asciz "<i>"
html_str_i_close: .asciz "</i>"
html_str_u_open: .asciz "<u>"
html_str_u_close: .asciz "</u>"
html_str_s_open: .asciz "<s>"
html_str_s_close: .asciz "</s>"
html_str_dash_space: .asciz "- "
html_str_dot_space: .asciz ". "
html_str_gt_space: .asciz "> "
html_str_link_open: .asciz " ("
html_at_align: .asciz "align"
html_at_bgcolor: .asciz "bgcolor"
html_at_color: .asciz "color"
html_at_hidden: .asciz "hidden"
html_at_style: .asciz "style"
html_at_href: .asciz "href"
html_at_src: .asciz "src"
html_at_alt: .asciz "alt"
html_at_width: .asciz "width"
html_at_height: .asciz "height"
html_at_colspan: .asciz "colspan"
html_at_start: .asciz "start"
html_at_size: .asciz "size"
html_at_type: .asciz "type"
html_at_value: .asciz "value"
html_at_placeholder: .asciz "placeholder"
html_at_text: .asciz "text"
html_css_color: .asciz "color"
html_css_bg: .asciz "background"
html_css_bg2: .asciz "background-color"
html_css_weight: .asciz "font-weight"
html_css_fstyle: .asciz "font-style"
html_css_decor: .asciz "text-decoration"
html_css_fsize: .asciz "font-size"
html_css_align: .asciz "text-align"
html_css_display: .asciz "display"
html_css_vis: .asciz "visibility"
html_css_ml: .asciz "margin-left"
html_css_pl: .asciz "padding-left"
.section .bss,"aw",@nobits
.align 3
html_img_hook: .quad 0
html_view_h: .word 0
html_bg_color: .word 0
html_link_n: .word 0
html_image_n: .word 0
html_title_len: .word 0
h_doc_x: .word 0
h_doc_y: .word 0
h_doc_w: .word 0
h_scroll: .word 0
h_draw: .word 0
h_cur_y: .word 0
h_style: .word 0
h_size: .word 0
h_align: .word 0
h_color: .word 0
h_bg: .word 0
h_link: .word 0
h_indent: .word 0
h_stack_n: .word 0
h_line_n: .word 0
h_line_w: .word 0
h_line_h: .word 0
h_line_x0: .word 0
h_wrap_x0: .word 0
h_line_align: .word 0
h_word_len: .word 0
h_pending_space: .word 0
h_gap_done: .word 0
h_skip_tag: .word 0
h_skip_depth: .word 0
h_pre_depth: .word 0
h_quote_depth: .word 0
h_in_title: .word 0
h_in_head: .word 0
h_in_table: .word 0
h_in_cell: .word 0
h_row_started: .word 0
h_table_x: .word 0
h_col_n: .word 0
h_col_idx: .word 0
h_cell_x: .word 0
h_cell_w: .word 0
h_cell_span: .word 0
h_row_y: .word 0
h_row_h: .word 0
.align 3
h_src_end: .quad 0
h_tag_ptr: .quad 0
h_tag_end: .quad 0
h_next_ptr: .quad 0
ht_out: .quad 0
ht_cap: .word 0
ht_len: .word 0
ht_nl_run: .word 0
ht_pending_space: .word 0
ht_skip_tag: .word 0
ht_skip_depth: .word 0
ht_list_depth: .word 0
ht_in_head: .word 0
hd_x: .word 0
hd_y: .word 0
hd_w: .word 0
hd_view_h: .word 0
hd_scroll: .word 0
hd_mode: .word 0
hd_click_x: .word 0
hd_click_y: .word 0
hd_click_pos: .word 0
hd_click_found: .word 0
hd_cursor_x: .word 0
hd_cursor_y: .word 0
hd_para_start: .word 0
hd_para_end: .word 0
hd_para_block: .word 0
hd_para_align: .word 0
hd_para_indent: .word 0
hd_para_num: .word 0
hd_first_line: .word 0
hd_line_start: .word 0
hd_line_end: .word 0
hd_line_w: .word 0
hd_line_h: .word 0
hd_line_y: .word 0
hdoc_len: .word 0
hdoc_cursor: .word 0
hdoc_anchor: .word 0
hdoc_cur_style: .word 0
hdoc_cur_size: .word 0
hdoc_cur_block: .word 0
hdoc_cur_align: .word 0
hdoc_cur_color: .word 0
hdoc_link_n: .word 0
hd_imp_list: .word 0
hd_imp_skip: .word 0
hd_imp_skip_tag: .word 0
hd_imp_link: .word 0
hd_imp_pending_nl: .word 0
hd_imp_pending_space: .word 0
h_col_w: .space 32
h_col_len: .space 32
h_col_hint: .space 32
ht_list_type: .space 8
.align 2
ht_list_count: .space 32
html_tag_name: .space 32
h_style_name: .space 32
h_ent_buf: .space 16
html_title_buf: .space 160
h_word_buf: .space 160
h_tok_scratch: .space 160
h_img_alt: .space 160
h_style_val: .space 128
html_base_buf: .space 256
ht_link_href: .space 256
html_attr_buf: .space 512
h_style_copy: .space 512
h_img_src: .space 512
h_img_url: .space 512
h_link_url: .space 512
.align 3
h_stack: .space 48*40
h_tokens: .space 48*128
html_links: .space 64*224
html_images: .space 32*384
hdoc_links: .space 32*160
hdoc_text: .space 8193
.align 3
hdoc_attr: .space 8192*16
.section .text,"ax",@progbits


// ============================================================
// Extensao v0.13 (Navegador): CSS via web_css.S, formularios,
// zoom de texto, localizar, ancoras. So ativa com
// html_css_enabled/html_forms_enabled (browser.S liga; o
// e-mail nao, e mantem o comportamento antigo).
// Desenvolvido por tiagoclc.
// ============================================================

.equ HF_MAX_FORMS, 8
.equ HF_MAX_CTRLS, 48
// formulario 288B: action[256]@0 method@256 (0 GET 1 POST)
//   enctype_mau@260 (1=multipart/outro: recusar honesto)
// controlo 640B: kind@0 form@4 checked@8 disabled@12
//   x@16 y@20 w@24 h@28 name[64]@32 value[256]@96
//   label[64]@352 opcoes[192]@416 n_opcoes@608 sel@612
//   maxlength@616
// kinds: 0 texto 1 senha 2 checkbox 3 radio 4 submit
//   5 button 6 reset 7 hidden 8 select 9 textarea
//   10 file (desativado) 11 image (=submit)
.equ HF_K_TEXT, 0
.equ HF_K_PASS, 1
.equ HF_K_CHECK, 2
.equ HF_K_RADIO, 3
.equ HF_K_SUBMIT, 4
.equ HF_K_BUTTON, 5
.equ HF_K_RESET, 6
.equ HF_K_HIDDEN, 7
.equ HF_K_SELECT, 8
.equ HF_K_TEXTAREA, 9
.equ HF_K_FILE, 10
.equ HF_K_IMAGE, 11

// h_eff_size: -> w1 tamanho efetivo (zoom de texto; preserva
// x0/x2). 3 tamanhos de fonte: zoom<=80 desce, >=125 sobe.
h_eff_size:
    adrp    x1, h_size
    add     x1, x1, :lo12:h_size
    ldr     w1, [x1]
    adrp    x3, html_zoom_pct
    add     x3, x3, :lo12:html_zoom_pct
    ldr     w3, [x3]
    cmp     w3, #80
    b.gt    1f
    sub     w1, w1, #1
    b       2f
1:  cmp     w3, #125
    b.lt    2f
    add     w1, w1, #1
2:  cmp     w1, #0
    b.ge    3f
    mov     w1, #0
3:  cmp     w1, #2
    b.le    4f
    mov     w1, #2
4:  ret

// html_ext_layout_reset: inicio de cada html_layout
html_ext_layout_reset:
    adrp    x0, html_find_count
    add     x0, x0, :lo12:html_find_count
    str     wzr, [x0]
    adrp    x0, html_find_n
    add     x0, x0, :lo12:html_find_n
    str     wzr, [x0]
    adrp    x0, h_anchor_n
    add     x0, x0, :lo12:h_anchor_n
    str     wzr, [x0]
    adrp    x0, h_pending_control
    add     x0, x0, :lo12:h_pending_control
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, hcss_pending_valid
    add     x0, x0, :lo12:hcss_pending_valid
    str     wzr, [x0]
    // formularios: guardar valores se mesma geracao de doc
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, html_doc_gen
    add     x0, x0, :lo12:html_doc_gen
    ldr     w0, [x0]
    adrp    x1, hf_last_gen
    add     x1, x1, :lo12:hf_last_gen
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    1f
    // copiar controlos atuais p/ hf_prev (valores editados)
    adrp    x0, html_ctrls
    add     x0, x0, :lo12:html_ctrls
    adrp    x1, hf_prev_ctrls
    add     x1, x1, :lo12:hf_prev_ctrls
    mov     x2, #(HF_MAX_CTRLS*640/8)
2:  ldr     x3, [x0], #8
    str     x3, [x1], #8
    subs    x2, x2, #1
    b.ne    2b
    adrp    x0, html_ctrl_n
    add     x0, x0, :lo12:html_ctrl_n
    ldr     w0, [x0]
    adrp    x1, hf_prev_n
    add     x1, x1, :lo12:hf_prev_n
    str     w0, [x1]
    b       3f
1:  adrp    x0, hf_prev_n
    add     x0, x0, :lo12:hf_prev_n
    str     wzr, [x0]
    adrp    x0, html_doc_gen
    add     x0, x0, :lo12:html_doc_gen
    ldr     w0, [x0]
    adrp    x1, hf_last_gen
    add     x1, x1, :lo12:hf_last_gen
    str     w0, [x1]
3:  adrp    x0, html_form_n
    add     x0, x0, :lo12:html_form_n
    str     wzr, [x0]
    adrp    x0, html_ctrl_n
    add     x0, x0, :lo12:html_ctrl_n
    str     wzr, [x0]
    adrp    x0, html_cur_form
    add     x0, x0, :lo12:html_cur_form
    mov     w1, #-1
    str     w1, [x0]
9:  ret

// ---------- ancoras por id ----------
html_anchor_record:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, html_at_id
    add     x0, x0, :lo12:html_at_id
    bl      html_attr
    cbz     w0, 9f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    ldrb    w0, [x0]
    cbz     w0, 9f
    adrp    x0, h_anchor_n
    add     x0, x0, :lo12:h_anchor_n
    ldr     w19, [x0]
    cmp     w19, #64
    b.ge    9f
    adrp    x0, h_anchors
    add     x0, x0, :lo12:h_anchors
    mov     w1, #72
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #64
    bl      html_strcpy
    adrp    x0, h_anchors
    add     x0, x0, :lo12:h_anchors
    mov     w1, #72
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    adrp    x1, h_cur_y
    add     x1, x1, :lo12:h_cur_y
    ldr     w1, [x1]
    str     w1, [x0, #64]
    adrp    x0, h_anchor_n
    add     x0, x0, :lo12:h_anchor_n
    add     w19, w19, #1
    str     w19, [x0]
9:  ldp     x19, x30, [sp], #16
    ret

// html_anchor_y: x0=nome -> w0=y documento ou -1
html_anchor_y:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, h_anchor_n
    add     x0, x0, :lo12:h_anchor_n
    ldr     w20, [x0]
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    8f
    adrp    x0, h_anchors
    add     x0, x0, :lo12:h_anchors
    mov     w1, #72
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    mov     x1, x19
    bl      html_streq_ci
    cbz     w0, 2f
    adrp    x0, h_anchors
    add     x0, x0, :lo12:h_anchors
    mov     w1, #72
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    ldr     w0, [x0, #64]
    b       9f
2:  add     w21, w21, #1
    b       1b
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- localizar ----------
// html_find_set: x0=termo Latin-1 (ou 0/vazio limpa)
html_find_set:
    adrp    x1, html_find_buf
    add     x1, x1, :lo12:html_find_buf
    mov     w2, #0
    cbz     x0, 9f
1:  ldrb    w3, [x0, x2]
    cbz     w3, 9f
    cmp     w2, #120
    b.ge    9f
    cmp     w3, #0x80
    b.lt    2f
    // Latin-1 -> UTF-8
    lsr     w4, w3, #6
    orr     w4, w4, #0xC0
    strb    w4, [x1], #1
    and     w4, w3, #0x3F
    orr     w4, w4, #0x80
    strb    w4, [x1], #1
    add     w2, w2, #1
    b       1b
2:  strb    w3, [x1], #1
    add     w2, w2, #1
    b       1b
9:  strb    wzr, [x1]
    ret

// hf_contains_ci: x0=texto x1=termo -> w0=1 se contem (ASCII ci)
hf_contains_ci:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, #0                 // pos no texto
1:  ldrb    w0, [x19, x21]
    cbz     w0, 8f
    mov     x22, #0                 // pos no termo
2:  ldrb    w0, [x20, x22]
    cbz     w0, 7f                  // termo inteiro casou
    add     x3, x21, x22
    ldrb    w1, [x19, x3]
    cbz     w1, 8f
    // baixar caixa ASCII dos dois
    cmp     w0, #'A'
    b.lt    3f
    cmp     w0, #'Z'
    b.gt    3f
    add     w0, w0, #32
3:  cmp     w1, #'A'
    b.lt    4f
    cmp     w1, #'Z'
    b.gt    4f
    add     w1, w1, #32
4:  cmp     w0, w1
    b.ne    5f
    add     x22, x22, #1
    b       2b
5:  add     x21, x21, #1
    b       1b
7:  mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// html_find_scan_line: linha atual (tokens) vs termo.
// Conta ocorrencias (frase pode atravessar tokens da linha;
// partida entre linhas nao casa), regista y e marca tokens.
html_find_scan_line:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, html_find_buf
    add     x0, x0, :lo12:html_find_buf
    ldrb    w0, [x0]
    cbz     w0, 9f
    // montar texto da linha: tokens separados por espaco
    adrp    x19, hf_line_text
    add     x19, x19, :lo12:hf_line_text
    mov     w20, #0                 // pos
    mov     w21, #0                 // i token
    adrp    x0, h_line_n
    add     x0, x0, :lo12:h_line_n
    ldr     w22, [x0]
1:  cmp     w21, w22
    b.ge    3f
    cbz     w21, 2f
    cmp     w20, #1000
    b.ge    3f
    mov     w0, #' '
    strb    w0, [x19, x20]
    add     w20, w20, #1
2:  adrp    x0, h_tokens
    add     x0, x0, :lo12:h_tokens
    lsl     w1, w21, #7
    add     x0, x0, w1, uxtw
    mov     w23, #0
21: ldrb    w1, [x0, x23]
    cbz     w1, 22f
    cmp     w20, #1000
    b.ge    22f
    strb    w1, [x19, x20]
    add     w20, w20, #1
    add     w23, w23, #1
    b       21b
22: add     w21, w21, #1
    b       1b
3:  strb    wzr, [x19, x20]
    adrp    x0, hf_line_text
    add     x0, x0, :lo12:hf_line_text
    adrp    x1, html_find_buf
    add     x1, x1, :lo12:html_find_buf
    bl      hf_contains_ci
    cbz     w0, 9f
    // contar ocorrencias nao sobrepostas
    mov     w21, #0                 // pos
    adrp    x0, html_find_buf
    add     x0, x0, :lo12:html_find_buf
    bl      html_strlen
    mov     w23, w0                 // len termo
4:  adrp    x0, hf_line_text
    add     x0, x0, :lo12:hf_line_text
    add     x0, x0, w21, uxtw
    adrp    x1, html_find_buf
    add     x1, x1, :lo12:html_find_buf
    bl      hf_contains_ci
    cbz     w0, 6f
    // achar posicao exata: avancar ate casar no inicio
    mov     w24, w21
41: adrp    x0, hf_line_text
    add     x0, x0, :lo12:hf_line_text
    add     x0, x0, w24, uxtw
    // prefixo casa? comparar w23 bytes ci
    mov     w1, #0
42: cmp     w1, w23
    b.ge    43f
    ldrb    w2, [x0, x1]
    cbz     w2, 6f
    adrp    x3, html_find_buf
    add     x3, x3, :lo12:html_find_buf
    ldrb    w3, [x3, x1]
    cmp     w2, #'A'
    b.lt    44f
    cmp     w2, #'Z'
    b.gt    44f
    add     w2, w2, #32
44: cmp     w3, #'A'
    b.lt    45f
    cmp     w3, #'Z'
    b.gt    45f
    add     w3, w3, #32
45: cmp     w2, w3
    b.ne    46f
    add     w1, w1, #1
    b       42b
46: add     w24, w24, #1
    b       41b
43: // ocorrencia em w24
    adrp    x0, html_find_count
    add     x0, x0, :lo12:html_find_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    adrp    x0, html_find_n
    add     x0, x0, :lo12:html_find_n
    ldr     w1, [x0]
    cmp     w1, #64
    b.ge    47f
    adrp    x2, html_find_ys
    add     x2, x2, :lo12:html_find_ys
    adrp    x3, h_cur_y
    add     x3, x3, :lo12:h_cur_y
    ldr     w3, [x3]
    str     w3, [x2, x1, lsl #2]
    add     w1, w1, #1
    str     w1, [x0]
47: add     w21, w24, w23
    cmp     w23, #0
    b.gt    4b
6:  // marcar tokens: contem termo ou termo contem token
    mov     w21, #0
61: cmp     w21, w22
    b.ge    9f
    adrp    x19, h_tokens
    add     x19, x19, :lo12:h_tokens
    lsl     w0, w21, #7
    add     x19, x19, w0, uxtw
    mov     x0, x19
    adrp    x1, html_find_buf
    add     x1, x1, :lo12:html_find_buf
    bl      hf_contains_ci
    cbnz    w0, 62f
    adrp    x0, html_find_buf
    add     x0, x0, :lo12:html_find_buf
    mov     x1, x19
    bl      hf_contains_ci
    cbz     w0, 63f
62: mov     w0, #1
    str     w0, [x19, #104]
63: add     w21, w21, #1
    b       61b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- CSS (web_css.S) ----------
// Pilha paralela por nivel: tag[32] id[64] class[128]
// estilo wcss_style[104] valido. hcss_apply_current calcula
// o elemento atual (antes do push) e guarda pendente;
// html_push copia o pendente p/ o nivel.
hcss_push_pending:
    adrp    x0, h_stack_n
    add     x0, x0, :lo12:h_stack_n
    ldr     w1, [x0]
    cmp     w1, #HTML_STACK_MAX
    b.ge    9f
    adrp    x2, hcss_valid
    add     x2, x2, :lo12:hcss_valid
    adrp    x3, hcss_pending_valid
    add     x3, x3, :lo12:hcss_pending_valid
    ldr     w3, [x3]
    strb    w3, [x2, x1]
    cbz     w3, 9f
    // tag
    adrp    x0, hcss_tags
    add     x0, x0, :lo12:hcss_tags
    mov     w2, #32
    mul     w2, w1, w2
    add     x0, x0, w2, uxtw
    adrp    x2, hcss_pend_tag
    add     x2, x2, :lo12:hcss_pend_tag
    mov     w3, #0
1:  cmp     w3, #32
    b.ge    2f
    ldrb    w4, [x2, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  adrp    x0, hcss_ids
    add     x0, x0, :lo12:hcss_ids
    mov     w2, #64
    mul     w2, w1, w2
    add     x0, x0, w2, uxtw
    adrp    x2, hcss_pend_id
    add     x2, x2, :lo12:hcss_pend_id
    mov     w3, #0
1:  cmp     w3, #64
    b.ge    2f
    ldrb    w4, [x2, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  adrp    x0, hcss_classes
    add     x0, x0, :lo12:hcss_classes
    mov     w2, #128
    mul     w2, w1, w2
    add     x0, x0, w2, uxtw
    adrp    x2, hcss_pend_class
    add     x2, x2, :lo12:hcss_pend_class
    mov     w3, #0
1:  cmp     w3, #128
    b.ge    2f
    ldrb    w4, [x2, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  adrp    x0, hcss_styles
    add     x0, x0, :lo12:hcss_styles
    mov     w2, #104
    mul     w2, w1, w2
    add     x0, x0, w2, uxtw
    adrp    x2, hcss_pend_style
    add     x2, x2, :lo12:hcss_pend_style
    mov     w3, #0
1:  cmp     w3, #104
    b.ge    9f
    ldrb    w4, [x2, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
9:  adrp    x0, hcss_pending_valid
    add     x0, x0, :lo12:hcss_pending_valid
    str     wzr, [x0]
    ret

// hcss_apply_current: elemento da tag atual -> w0=1 escondido
hcss_apply_current:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // tag/id/class/style -> buffers pendentes
    adrp    x0, hcss_pend_tag
    add     x0, x0, :lo12:hcss_pend_tag
    adrp    x1, html_tag_name
    add     x1, x1, :lo12:html_tag_name
    mov     w2, #32
    bl      html_strcpy
    adrp    x0, html_at_id
    add     x0, x0, :lo12:html_at_id
    bl      html_attr
    adrp    x0, hcss_pend_id
    add     x0, x0, :lo12:hcss_pend_id
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #64
    bl      html_strcpy
    adrp    x0, html_at_class
    add     x0, x0, :lo12:html_at_class
    bl      html_attr
    adrp    x0, hcss_pend_class
    add     x0, x0, :lo12:hcss_pend_class
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #128
    bl      html_strcpy
    adrp    x0, html_at_style
    add     x0, x0, :lo12:html_at_style
    bl      html_attr
    adrp    x0, hcss_pend_inline
    add     x0, x0, :lo12:hcss_pend_inline
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #512
    bl      html_strcpy
    // elem
    adrp    x19, hcss_elem
    add     x19, x19, :lo12:hcss_elem
    adrp    x0, hcss_pend_tag
    add     x0, x0, :lo12:hcss_pend_tag
    str     x0, [x19]
    adrp    x0, hcss_pend_id
    add     x0, x0, :lo12:hcss_pend_id
    ldrb    w1, [x0]
    cbz     w1, 1f
    str     x0, [x19, #8]
    b       2f
1:  str     xzr, [x19, #8]
2:  adrp    x0, hcss_pend_class
    add     x0, x0, :lo12:hcss_pend_class
    ldrb    w1, [x0]
    cbz     w1, 1f
    str     x0, [x19, #16]
    b       2f
1:  str     xzr, [x19, #16]
2:  adrp    x0, hcss_pend_inline
    add     x0, x0, :lo12:hcss_pend_inline
    ldrb    w1, [x0]
    cbz     w1, 1f
    str     x0, [x19, #24]
    b       2f
1:  str     xzr, [x19, #24]
2:  // ancestrais: niveis empilhados validos
    adrp    x0, h_stack_n
    add     x0, x0, :lo12:h_stack_n
    ldr     w20, [x0]               // profundidade
    mov     w21, #0                 // n ancestrais
    mov     w22, #0                 // nivel
3:  cmp     w22, w20
    b.ge    4f
    adrp    x0, hcss_valid
    add     x0, x0, :lo12:hcss_valid
    ldrb    w0, [x0, x22]
    cbz     w0, 31f
    adrp    x23, hcss_ancestors
    add     x23, x23, :lo12:hcss_ancestors
    mov     w0, #32
    mul     w0, w21, w0
    add     x23, x23, w0, uxtw
    adrp    x0, hcss_tags
    add     x0, x0, :lo12:hcss_tags
    mov     w1, #32
    mul     w1, w22, w1
    add     x0, x0, w1, uxtw
    str     x0, [x23]
    adrp    x0, hcss_ids
    add     x0, x0, :lo12:hcss_ids
    mov     w1, #64
    mul     w1, w22, w1
    add     x0, x0, w1, uxtw
    ldrb    w1, [x0]
    cbz     w1, 32f
    str     x0, [x23, #8]
    b       33f
32: str     xzr, [x23, #8]
33: adrp    x0, hcss_classes
    add     x0, x0, :lo12:hcss_classes
    mov     w1, #128
    mul     w1, w22, w1
    add     x0, x0, w1, uxtw
    ldrb    w1, [x0]
    cbz     w1, 34f
    str     x0, [x23, #16]
    b       35f
34: str     xzr, [x23, #16]
35: str     xzr, [x23, #24]
    add     w21, w21, #1
31: add     w22, w22, #1
    b       3b
4:  // font-size do pai
    mov     w24, #16
    cbz     w20, 5f
    sub     w0, w20, #1
    adrp    x1, hcss_valid
    add     x1, x1, :lo12:hcss_valid
    ldrb    w1, [x1, w0, uxtw]
    cbz     w1, 5f
    adrp    x1, hcss_styles
    add     x1, x1, :lo12:hcss_styles
    mov     w2, #104
    mul     w2, w0, w2
    add     x1, x1, w2, uxtw
    ldr     w24, [x1, #12]
    cmp     w24, #6
    b.ge    41f
    mov     w24, #16
41: cmp     w24, #96
    b.le    5f
    mov     w24, #96
5:  mov     x0, x19
    adrp    x1, hcss_ancestors
    add     x1, x1, :lo12:hcss_ancestors
    mov     w2, w21
    adrp    x3, hcss_pend_style
    add     x3, x3, :lo12:hcss_pend_style
    adrp    x4, h_doc_w
    add     x4, x4, :lo12:h_doc_w
    ldr     w4, [x4]
    mov     w5, #0
    mov     w6, w24
    bl      wcss_compute
    // heranca do pai
    cbz     w20, 6f
    sub     w0, w20, #1
    adrp    x1, hcss_valid
    add     x1, x1, :lo12:hcss_valid
    ldrb    w1, [x1, w0, uxtw]
    cbz     w1, 6f
    adrp    x0, hcss_pend_style
    add     x0, x0, :lo12:hcss_pend_style
    sub     w1, w20, #1
    adrp    x2, hcss_styles
    add     x2, x2, :lo12:hcss_styles
    mov     w3, #104
    mul     w3, w1, w3
    add     x1, x2, w3, uxtw
    bl      wcss_inherit
6:  adrp    x0, hcss_pending_valid
    add     x0, x0, :lo12:hcss_pending_valid
    mov     w1, #1
    str     w1, [x0]
    // mapear p/ h_*
    adrp    x19, hcss_pend_style
    add     x19, x19, :lo12:hcss_pend_style
    ldr     w20, [x19]              // mascara
    mov     w21, #0                 // escondido
    // display none (bit6) / visibility hidden (bit7)
    tst     w20, #(1<<6)
    b.eq    61f
    ldr     w0, [x19, #28]
    cmp     w0, #3
    b.ne    61f
    mov     w21, #1
61: tst     w20, #(1<<7)
    b.eq    62f
    ldr     w0, [x19, #32]
    cbz     w0, 62f
    mov     w21, #1
62: cbnz    w21, 9f
    // color (bit0)
    tst     w20, #1
    b.eq    63f
    ldr     w0, [x19, #4]
    lsr     w1, w0, #24
    cbz     w1, 63f                 // transparente: manter
    and     w0, w0, #0xFFFFFF
    adrp    x1, h_color
    add     x1, x1, :lo12:h_color
    str     w0, [x1]
63: // background (bit1)
    tst     w20, #2
    b.eq    64f
    ldr     w0, [x19, #8]
    lsr     w1, w0, #24
    cbz     w1, 64f
    and     w0, w0, #0xFFFFFF
    adrp    x1, hcss_pend_tag
    add     x1, x1, :lo12:hcss_pend_tag
    adrp    x2, html_str_body
    add     x2, x2, :lo12:html_str_body
    mov     x3, x0
    mov     x0, x1
    mov     x1, x2
    str     w3, [sp, #56]
    bl      html_streq_ci
    ldr     w3, [sp, #56]
    cbz     w0, 631f
    adrp    x1, html_bg_color
    add     x1, x1, :lo12:html_bg_color
    str     w3, [x1]
    b       64f
631: adrp    x1, h_bg
    add     x1, x1, :lo12:h_bg
    str     w3, [x1]
64: // font-size (bit2): px -> 3 tamanhos
    tst     w20, #4
    b.eq    65f
    ldr     w0, [x19, #12]
    cmp     w0, #13
    b.ge    641f
    mov     w0, #0
    b       643f
641: cmp     w0, #20
    b.ge    642f
    mov     w0, #1
    b       643f
642: mov     w0, #2
643: adrp    x1, h_size
    add     x1, x1, :lo12:h_size
    str     w0, [x1]
65: // font-weight (bit3)
    tst     w20, #8
    b.eq    66f
    ldr     w0, [x19, #16]
    adrp    x1, h_style
    add     x1, x1, :lo12:h_style
    ldr     w2, [x1]
    cmp     w0, #600
    b.lt    651f
    orr     w2, w2, #HTML_ST_BOLD
    b       652f
651: bic     w2, w2, #HTML_ST_BOLD
652: str     w2, [x1]
66: // font-style (bit4)
    tst     w20, #16
    b.eq    67f
    ldr     w0, [x19, #20]
    adrp    x1, h_style
    add     x1, x1, :lo12:h_style
    ldr     w2, [x1]
    cbz     w0, 661f
    orr     w2, w2, #HTML_ST_ITALIC
    b       662f
661: bic     w2, w2, #HTML_ST_ITALIC
662: str     w2, [x1]
67: // text-align (bit5); justify -> esquerda (honesto)
    tst     w20, #32
    b.eq    68f
    ldr     w0, [x19, #24]
    cmp     w0, #2
    b.le    671f
    mov     w0, #0
671: adrp    x1, h_align
    add     x1, x1, :lo12:h_align
    str     w0, [x1]
68: // text-decoration (bit23)
    mov     w0, #1
    lsl     w0, w0, #23
    tst     w20, w0
    b.eq    69f
    ldr     w0, [x19, #96]
    adrp    x1, h_style
    add     x1, x1, :lo12:h_style
    ldr     w2, [x1]
    tst     w0, #1
    b.eq    681f
    orr     w2, w2, #HTML_ST_UNDER
    b       682f
681: bic     w2, w2, #HTML_ST_UNDER
682: tst     w0, #2
    b.eq    683f
    orr     w2, w2, #HTML_ST_STRIKE
    b       684f
683: bic     w2, w2, #HTML_ST_STRIKE
684: str     w2, [x1]
69: // margin-left (bit11) + padding-left (bit15) -> recuo
    mov     w22, #0
    mov     w0, #1
    lsl     w0, w0, #11
    tst     w20, w0
    b.eq    691f
    ldr     w0, [x19, #48]
    cmp     w0, #0
    b.lt    691f
    add     w22, w22, w0
691: mov     w0, #1
    lsl     w0, w0, #15
    tst     w20, w0
    b.eq    692f
    ldr     w0, [x19, #64]
    cmp     w0, #0
    b.lt    692f
    add     w22, w22, w0
692: cbz     w22, 693f
    cmp     w22, #320
    b.le    694f
    mov     w22, #320
694: adrp    x0, h_indent
    add     x0, x0, :lo12:h_indent
    ldr     w1, [x0]
    add     w1, w1, w22
    cmp     w1, #480
    b.le    695f
    mov     w1, #480
695: str     w1, [x0]
693: // margin-top (bit8): folga se linha vazia
    mov     w0, #1
    lsl     w0, w0, #8
    tst     w20, w0
    b.eq    9f
    ldr     w0, [x19, #36]
    cmp     w0, #0
    b.le    9f
    adrp    x1, h_line_n
    add     x1, x1, :lo12:h_line_n
    ldr     w1, [x1]
    cbnz    w1, 9f
    cmp     w0, #64
    b.le    696f
    mov     w0, #64
696: adrp    x1, h_cur_y
    add     x1, x1, :lo12:h_cur_y
    ldr     w2, [x1]
    cbz     w2, 9f
    add     w2, w2, w0
    str     w2, [x1]
9:  mov     w0, w21
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- formularios ----------
html_tag_form:
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w20, #4
    b       html_tag_block
1:  mov     w0, #4
    bl      html_block_break
    bl      html_apply_common_attrs
    cbnz    w0, html_tag_skip_push
    mov     w0, #51
    bl      html_push
    bl      html_recount
    bl      html_reset_line_ctx
    adrp    x0, html_cur_form
    add     x0, x0, :lo12:html_cur_form
    ldr     w0, [x0]
    cmp     w0, #0
    b.ge    html_tag_ret            // form aninhado: ignorar
    adrp    x0, html_form_n
    add     x0, x0, :lo12:html_form_n
    ldr     w19, [x0]
    cmp     w19, #HF_MAX_FORMS
    b.ge    html_tag_ret
    adrp    x20, html_forms
    add     x20, x20, :lo12:html_forms
    mov     w0, #288
    mul     w0, w19, w0
    add     x20, x20, w0, uxtw
    // action resolvida
    adrp    x0, html_at_action
    add     x0, x0, :lo12:html_at_action
    bl      html_attr
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    add     x1, x20, #0
    mov     w2, #256
    bl      html_resolve_url
    str     wzr, [x20, #256]        // GET
    str     wzr, [x20, #260]
    adrp    x0, html_at_method
    add     x0, x0, :lo12:html_at_method
    bl      html_attr
    cbz     w0, 2f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    adrp    x1, html_str_post
    add     x1, x1, :lo12:html_str_post
    bl      html_streq_ci
    cbz     w0, 2f
    mov     w0, #1
    str     w0, [x20, #256]
2:  adrp    x0, html_at_enctype
    add     x0, x0, :lo12:html_at_enctype
    bl      html_attr
    cbz     w0, 3f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    ldrb    w0, [x0]
    cbz     w0, 3f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    adrp    x1, html_str_urlenc
    add     x1, x1, :lo12:html_str_urlenc
    bl      html_prefix_ci
    cbnz    w0, 3f
    mov     w0, #1                  // multipart/outro: recusar
    str     w0, [x20, #260]
3:  adrp    x0, html_form_n
    add     x0, x0, :lo12:html_form_n
    add     w1, w19, #1
    str     w1, [x0]
    adrp    x0, html_cur_form
    add     x0, x0, :lo12:html_cur_form
    str     w19, [x0]
    b       html_tag_ret

// hf_ctrl_ptr: w0=idx -> x0=entrada
hf_form_ptr:
    adrp    x1, html_forms
    add     x1, x1, :lo12:html_forms
    mov     w2, #288
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    ret
hf_ctrl_ptr:
    adrp    x1, html_ctrls
    add     x1, x1, :lo12:html_ctrls
    mov     w2, #640
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    ret

// hf_new_ctrl: w0=kind, nome em hf_tmp_name -> w0=idx ou -1
// Repoe valor/checked/sel do layout anterior (mesma geracao,
// mesmo indice+nome+kind): editar nao se perde ao redesenhar.
hf_new_ctrl:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, html_ctrl_n
    add     x0, x0, :lo12:html_ctrl_n
    ldr     w20, [x0]
    cmp     w20, #HF_MAX_CTRLS
    b.ge    8f
    mov     w0, w20
    bl      hf_ctrl_ptr
    mov     x21, x0
    mov     w1, #0
1:  cmp     w1, #640
    b.ge    2f
    strb    wzr, [x21, x1]
    add     w1, w1, #1
    b       1b
2:  str     w19, [x21]
    adrp    x0, html_cur_form
    add     x0, x0, :lo12:html_cur_form
    ldr     w0, [x0]
    str     w0, [x21, #4]
    mov     w0, #-1
    str     w0, [x21, #16]
    add     x0, x21, #32
    adrp    x1, hf_tmp_name
    add     x1, x1, :lo12:hf_tmp_name
    mov     w2, #64
    bl      html_strcpy
    // repor do anterior?
    adrp    x0, hf_prev_n
    add     x0, x0, :lo12:hf_prev_n
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    7f
    adrp    x22, hf_prev_ctrls
    add     x22, x22, :lo12:hf_prev_ctrls
    mov     w0, #640
    mul     w0, w20, w0
    add     x22, x22, w0, uxtw
    ldr     w0, [x22]
    cmp     w0, w19
    b.ne    7f
    add     x0, x22, #32
    adrp    x1, hf_tmp_name
    add     x1, x1, :lo12:hf_tmp_name
    bl      html_streq_ci
    cbz     w0, 7f
    ldr     w0, [x22, #8]
    str     w0, [x21, #8]           // checked
    ldr     w0, [x22, #612]
    str     w0, [x21, #612]         // sel
    add     x0, x21, #96
    add     x1, x22, #96
    mov     w2, #256
    bl      html_strcpy             // value editado
    mov     w0, #1
    adrp    x1, hf_restored
    add     x1, x1, :lo12:hf_restored
    str     w0, [x1]
7:  adrp    x0, html_ctrl_n
    add     x0, x0, :lo12:html_ctrl_n
    add     w1, w20, #1
    str     w1, [x0]
    mov     w0, w20
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// hf_ctrl_token: w0=idx x1=texto w2=largura forcada
hf_ctrl_token:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    bl      html_avail_w
    cmp     w21, w0
    b.le    1f
    mov     w21, w0
1:  cmp     w21, #24
    b.ge    2f
    mov     w21, #24
2:  adrp    x0, h_pending_control
    add     x0, x0, :lo12:h_pending_control
    str     w19, [x0]
    mov     x0, x20
    bl      html_strlen
    mov     w1, w0
    mov     x0, x20
    mov     w2, #1
    mov     w3, w21
    bl      html_add_token
    adrp    x0, h_pending_control
    add     x0, x0, :lo12:h_pending_control
    mov     w1, #-1
    str     w1, [x0]
    // altura minima da linha p/ a caixa
    mov     w0, w19
    bl      hf_ctrl_ptr
    ldr     w0, [x0]
    mov     w22, #28
    cmp     w0, #HF_K_TEXTAREA
    b.ne    3f
    mov     w22, #52
3:  adrp    x0, h_line_h
    add     x0, x0, :lo12:h_line_h
    ldr     w1, [x0]
    cmp     w1, w22
    b.ge    9f
    str     w22, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// html_ctrl_record_box: w0=idx w1=x w2=y w3=w w4=h (ecra)
html_ctrl_record_box:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w1
    mov     w20, w2
    str     w3, [sp, #24]
    str     w4, [sp, #28]
    bl      hf_ctrl_ptr
    ldr     w1, [x0, #16]
    cmp     w1, #0
    b.ge    1f
    str     w19, [x0, #16]
    str     w20, [x0, #20]
    ldr     w1, [sp, #24]
    str     w1, [x0, #24]
    ldr     w1, [sp, #28]
    str     w1, [x0, #28]
    b       9f
1:  // unir
    ldr     w1, [x0, #16]
    cmp     w19, w1
    b.ge    2f
    str     w19, [x0, #16]
    mov     w1, w19
2:  ldr     w2, [x0, #20]
    cmp     w20, w2
    b.ge    3f
    str     w20, [x0, #20]
    mov     w2, w20
3:  ldr     w3, [x0, #24]
    add     w3, w3, w1
    ldr     w4, [sp, #24]
    add     w4, w4, w19
    cmp     w4, w3
    b.le    4f
    mov     w3, w4
4:  sub     w3, w3, w1
    str     w3, [x0, #24]
    ldr     w3, [x0, #28]
    add     w3, w3, w2
    ldr     w4, [sp, #28]
    add     w4, w4, w20
    cmp     w4, w3
    b.le    5f
    mov     w3, w4
5:  sub     w3, w3, w2
    str     w3, [x0, #28]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// html_ctrl_at: w0=x w1=y -> w0=idx ou -1
html_ctrl_at:
    adrp    x2, html_ctrl_n
    add     x2, x2, :lo12:html_ctrl_n
    ldr     w2, [x2]
1:  cbz     w2, 8f
    sub     w2, w2, #1
    adrp    x3, html_ctrls
    add     x3, x3, :lo12:html_ctrls
    mov     w4, #640
    mul     w4, w2, w4
    add     x3, x3, w4, uxtw
    ldr     w4, [x3, #16]
    cmp     w4, #0
    b.lt    1b
    cmp     w0, w4
    b.lt    1b
    ldr     w5, [x3, #24]
    add     w5, w5, w4
    cmp     w0, w5
    b.ge    1b
    ldr     w4, [x3, #20]
    cmp     w1, w4
    b.lt    1b
    ldr     w5, [x3, #28]
    add     w5, w5, w4
    cmp     w1, w5
    b.ge    1b
    mov     w0, w2
    ret
8:  mov     w0, #-1
    ret

// html_ctrl_draw_box: w0=idx w1=x w2=y w3=w w4=h
html_ctrl_draw_box:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w0
    str     w20, [sp, #60]          // caixa x (w20 reusado)
    bl      hf_ctrl_ptr
    mov     x19, x0
    ldr     w0, [x19]
    cmp     w0, #HF_K_CHECK
    b.eq    9f
    cmp     w0, #HF_K_RADIO
    b.eq    9f
    cmp     w0, #HF_K_HIDDEN
    b.eq    9f
    mov     w0, w21
    mov     w1, w23
    bl      html_visible_y
    cbz     w0, 9f
    // fundo
    movz    w4, #65535
    movk    w4, #255, lsl #16
    ldr     w0, [x19]
    cmp     w0, #HF_K_SUBMIT
    b.lt    1f
    cmp     w0, #HF_K_RESET
    b.gt    1f
    movz    w4, #59094
    movk    w4, #237, lsl #16
1:  cmp     w0, #HF_K_IMAGE
    b.ne    2f
    movz    w4, #59094
    movk    w4, #237, lsl #16
2:  ldr     w0, [x19, #12]
    cbz     w0, 3f
    movz    w4, #59624
    movk    w4, #232, lsl #16
3:  mov     w0, w20
    mov     w1, w21
    add     w1, w1, #2
    mov     w2, w22
    sub     w3, w23, #4
    bl      fill_rect
    // borda (ambar se foco)
    movz    w4, #43144
    movk    w4, #180, lsl #16
    adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    ldr     w0, [x0]
    cmp     w0, w24
    b.ne    4f
    movz    w4, #35642
    movk    w4, #232, lsl #16
4:  str     w4, [sp, #56]
    mov     w0, w20
    mov     w1, w21
    add     w1, w1, #2
    mov     w2, w22
    mov     w3, #1
    bl      fill_rect
    mov     w0, w20
    add     w1, w21, w23
    sub     w1, w1, #3
    mov     w2, w22
    mov     w3, #1
    ldr     w4, [sp, #56]
    bl      fill_rect
    mov     w0, w20
    mov     w1, w21
    add     w1, w1, #2
    mov     w2, #1
    sub     w3, w23, #4
    ldr     w4, [sp, #56]
    bl      fill_rect
    add     w0, w20, w22
    sub     w0, w0, #1
    mov     w1, w21
    add     w1, w1, #2
    mov     w2, #1
    sub     w3, w23, #4
    ldr     w4, [sp, #56]
    bl      fill_rect
    // cursor de texto
    adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    ldr     w0, [x0]
    cmp     w0, w24
    b.ne    9f
    ldr     w0, [x19]
    cmp     w0, #HF_K_TEXT
    b.eq    5f
    cmp     w0, #HF_K_PASS
    b.eq    5f
    cmp     w0, #HF_K_TEXTAREA
    b.ne    9f
5:  // prefixo ate ao cursor (senha: asteriscos)
    adrp    x0, html_ctrl_cursor
    add     x0, x0, :lo12:html_ctrl_cursor
    ldr     w20, [x0]               // pos bytes (reusa w20? x guardado)
    b       6f
6:  adrp    x0, hf_disp
    add     x0, x0, :lo12:hf_disp
    mov     w1, #0
    ldr     w2, [x19]
    cmp     w2, #HF_K_PASS
    b.eq    7f
61: cmp     w1, w20
    b.ge    8f
    cmp     w1, #200
    b.ge    8f
    add     x2, x19, #96
    ldrb    w3, [x2, x1]
    cbz     w3, 8f
    strb    w3, [x0, x1]
    add     w1, w1, #1
    b       61b
7:  cmp     w1, w20
    b.ge    8f
    cmp     w1, #200
    b.ge    8f
    mov     w3, #'*'
    strb    w3, [x0, x1]
    add     w1, w1, #1
    b       7b
8:  strb    wzr, [x0, x1]
    adrp    x0, hf_disp
    add     x0, x0, :lo12:hf_disp
    mov     w1, #1
    mov     w2, #0
    bl      html_text_width
    // x do cursor = caixa x + 8 + largura (w20 foi reusado:
    // recuperar caixa x do registo)
    ldr     w1, [sp, #60]
81: add     w0, w0, w1
    add     w0, w0, #8
    add     w2, w1, w22
    sub     w2, w2, #6
    cmp     w0, w2
    b.le    82f
    mov     w0, w2
82: add     w1, w21, #6
    mov     w2, #2
    sub     w3, w23, #12
    movz    w4, #12859
    movk    w4, #23, lsl #16
    bl      fill_rect
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// hf_get_name: nome do controlo atual -> hf_tmp_name
hf_get_name:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, html_at_name
    add     x0, x0, :lo12:html_at_name
    bl      html_attr
    adrp    x0, hf_tmp_name
    add     x0, x0, :lo12:hf_tmp_name
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #64
    bl      html_strcpy
    adrp    x0, hf_restored
    add     x0, x0, :lo12:hf_restored
    str     wzr, [x0]
    ldp     x29, x30, [sp], #16
    ret

// hf_finish_ctrl: w0=idx; disabled/checked/maxlength da tag;
// valor inicial (value=) se nao reposto. hf_tmp_value pronto.
hf_finish_ctrl:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      hf_ctrl_ptr
    mov     x20, x0
    adrp    x0, html_at_disabled
    add     x0, x0, :lo12:html_at_disabled
    bl      html_attr
    str     w0, [x20, #12]
    adrp    x0, html_at_checked
    add     x0, x0, :lo12:html_at_checked
    bl      html_attr
    cbz     w0, 1f
    adrp    x0, hf_restored
    add     x0, x0, :lo12:hf_restored
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #1
    str     w0, [x20, #8]
1:  adrp    x0, html_at_maxlength
    add     x0, x0, :lo12:html_at_maxlength
    bl      html_attr
    cbz     w0, 2f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_uint
    str     w0, [x20, #616]
2:  adrp    x0, hf_restored
    add     x0, x0, :lo12:hf_restored
    ldr     w0, [x0]
    cbnz    w0, 9f
    add     x0, x20, #96
    adrp    x1, hf_tmp_value
    add     x1, x1, :lo12:hf_tmp_value
    mov     w2, #256
    bl      html_strcpy
9:  mov     w0, w19
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// hf_disp_text: w0=idx -> hf_disp = texto a mostrar (com
// 2 espacos de margem), w0=largura sugerida
hf_disp_text:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    bl      hf_ctrl_ptr
    mov     x20, x0
    adrp    x21, hf_disp
    add     x21, x21, :lo12:hf_disp
    mov     w0, #' '
    strb    w0, [x21]
    strb    w0, [x21, #1]
    ldr     w0, [x20]
    cmp     w0, #HF_K_CHECK
    b.eq    1f
    cmp     w0, #HF_K_RADIO
    b.eq    2f
    cmp     w0, #HF_K_PASS
    b.eq    3f
    cmp     w0, #HF_K_TEXT
    b.eq    4f
    cmp     w0, #HF_K_TEXTAREA
    b.eq    4f
    cmp     w0, #HF_K_SELECT
    b.eq    5f
    // botoes/file: label
    add     x0, x21, #2
    add     x1, x20, #352
    mov     w2, #62
    bl      html_strcpy
    b       6f
1:  ldr     w0, [x20, #8]
    cbz     w0, 11f
    adrp    x1, html_str_cb_on
    add     x1, x1, :lo12:html_str_cb_on
    b       12f
11: adrp    x1, html_str_cb_off
    add     x1, x1, :lo12:html_str_cb_off
12: add     x0, x21, #2
    mov     w2, #62
    bl      html_strcpy
    mov     w0, #34
    b       9f
2:  ldr     w0, [x20, #8]
    cbz     w0, 21f
    adrp    x1, html_str_rb_on
    add     x1, x1, :lo12:html_str_rb_on
    b       22f
21: adrp    x1, html_str_rb_off
    add     x1, x1, :lo12:html_str_rb_off
22: add     x0, x21, #2
    mov     w2, #62
    bl      html_strcpy
    mov     w0, #34
    b       9f
3:  // senha: asteriscos (ou placeholder)
    add     x0, x20, #96
    bl      html_strlen
    cbz     w0, 4f
    cmp     w0, #40
    b.le    31f
    mov     w0, #40
31: mov     w1, #0
32: cmp     w1, w0
    b.ge    33f
    mov     w2, #'*'
    add     x3, x21, #2
    strb    w2, [x3, x1]
    add     w1, w1, #1
    b       32b
33: add     x3, x21, #2
    strb    wzr, [x3, x1]
    b       6f
4:  // texto/textarea: valor (ultima linha) ou placeholder
    add     x0, x20, #96
    ldrb    w0, [x0]
    cbnz    w0, 41f
    add     x0, x21, #2
    add     x1, x20, #352
    mov     w2, #62
    bl      html_strcpy
    b       6f
41: // ultima linha do valor, cauda se longa
    add     x22, x20, #96
    mov     x0, x22
    bl      html_strlen
    mov     w1, w0                  // fim
42: cbz     w1, 43f
    sub     w1, w1, #1
    ldrb    w2, [x22, x1]
    cmp     w2, #10
    b.ne    42b
    add     w1, w1, #1
43: add     x22, x22, w1, uxtw      // inicio da linha
    mov     x0, x22
    bl      html_strlen
    cmp     w0, #58
    b.le    44f
    sub     w0, w0, #58
    add     x22, x22, w0, uxtw
44: add     x0, x21, #2
    mov     x1, x22
    mov     w2, #62
    bl      html_strcpy
    b       6f
5:  // select: rotulo da opcao escolhida + " v"
    mov     w0, w19
    bl      hf_option_label          // -> hf_tmp_value
    add     x0, x21, #2
    adrp    x1, hf_tmp_value
    add     x1, x1, :lo12:hf_tmp_value
    mov     w2, #56
    bl      html_strcpy
    mov     x0, x21
    bl      html_strlen
    adrp    x1, html_str_sel_arrow
    add     x1, x1, :lo12:html_str_sel_arrow
    add     x0, x21, w0, uxtw
    mov     w2, #8
    bl      html_strcpy
6:  mov     x0, x21
    mov     w1, #1
    mov     w2, #0
    bl      html_text_width
    add     w0, w0, #16
    cmp     w0, #64
    b.ge    9f
    mov     w0, #64
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// hf_option_label: w0=idx -> hf_tmp_value = rotulo sel
hf_option_label:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      hf_ctrl_ptr
    mov     x19, x0
    ldr     w20, [x19, #612]        // sel
    add     x19, x19, #416          // opcoes
    mov     w1, #0                  // i
1:  ldrb    w2, [x19]
    cbz     w2, 8f
    cmp     w1, w20
    b.eq    3f
    // saltar ate \x01
2:  ldrb    w2, [x19], #1
    cbz     w2, 8f
    cmp     w2, #1
    b.ne    2b
    add     w1, w1, #1
    b       1b
3:  // valor \x02 rotulo \x01: rotulo apos \x02 (ou valor)
    mov     x0, x19
4:  ldrb    w2, [x0]
    cbz     w2, 5f
    cmp     w2, #1
    b.eq    5f
    cmp     w2, #2
    b.eq    6f
    add     x0, x0, #1
    b       4b
6:  add     x0, x0, #1
    mov     x19, x0
5:  adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value
    mov     w1, #0
51: cmp     w1, #60
    b.ge    52f
    ldrb    w2, [x19, x1]
    cbz     w2, 52f
    cmp     w2, #1
    b.eq    52f
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       51b
52: strb    wzr, [x0, x1]
    b       9f
8:  adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value
    strb    wzr, [x0]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

html_form_input:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      hf_get_name
    adrp    x0, html_at_type
    add     x0, x0, :lo12:html_at_type
    bl      html_attr
    adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #64
    bl      html_strcpy
    adrp    x0, html_at_value
    add     x0, x0, :lo12:html_at_value
    bl      html_attr
    adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #256
    bl      html_strcpy
    adrp    x0, html_at_placeholder
    add     x0, x0, :lo12:html_at_placeholder
    bl      html_attr
    adrp    x0, hf_tmp_label
    add     x0, x0, :lo12:hf_tmp_label
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #64
    bl      html_strcpy
    // kind pelo type
    mov     w19, #HF_K_TEXT
    adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_password
    add     x1, x1, :lo12:html_str_password
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_PASS
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_checkbox
    add     x1, x1, :lo12:html_str_checkbox
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_CHECK
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_radio
    add     x1, x1, :lo12:html_str_radio
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_RADIO
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_submit
    add     x1, x1, :lo12:html_str_submit
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_SUBMIT
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_image_t
    add     x1, x1, :lo12:html_str_image_t
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_IMAGE
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_button_t
    add     x1, x1, :lo12:html_str_button_t
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_BUTTON
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_reset
    add     x1, x1, :lo12:html_str_reset
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_RESET
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_hidden
    add     x1, x1, :lo12:html_str_hidden
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_HIDDEN
    b       10f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_file
    add     x1, x1, :lo12:html_str_file
    bl      html_streq_ci
    cbz     w0, 10f
    mov     w19, #HF_K_FILE
10: mov     w0, w19
    bl      hf_new_ctrl
    cmp     w0, #0
    b.lt    9f
    mov     w20, w0
    bl      hf_finish_ctrl
    mov     w0, w20
    bl      hf_ctrl_ptr
    mov     x21, x0
    // label: placeholder ou omissao por kind
    add     x0, x21, #352
    adrp    x1, hf_tmp_label
    add     x1, x1, :lo12:hf_tmp_label
    mov     w2, #64
    bl      html_strcpy
    add     x0, x21, #352
    ldrb    w0, [x0]
    cbnz    w0, 11f
    cmp     w19, #HF_K_SUBMIT
    b.eq    12f
    cmp     w19, #HF_K_IMAGE
    b.eq    12f
    cmp     w19, #HF_K_RESET
    b.eq    13f
    cmp     w19, #HF_K_BUTTON
    b.eq    14f
    cmp     w19, #HF_K_FILE
    b.ne    11f
    adrp    x1, html_str_file_label
    add     x1, x1, :lo12:html_str_file_label
    b       15f
12: add     x0, x21, #96
    ldrb    w0, [x0]
    cbz     w0, 121f
    add     x1, x21, #96
    b       15f
121: adrp    x1, html_str_send
    add     x1, x1, :lo12:html_str_send
    b       15f
13: add     x0, x21, #96
    ldrb    w0, [x0]
    cbz     w0, 131f
    add     x1, x21, #96
    b       15f
131: adrp    x1, html_str_clear
    add     x1, x1, :lo12:html_str_clear
    b       15f
14: add     x0, x21, #96
    ldrb    w0, [x0]
    cbz     w0, 141f
    add     x1, x21, #96
    b       15f
141: adrp    x1, html_str_button_label
    add     x1, x1, :lo12:html_str_button_label
15: add     x0, x21, #352
    mov     w2, #64
    bl      html_strcpy
11: cmp     w19, #HF_K_FILE
    b.ne    16f
    mov     w0, #1
    str     w0, [x21, #12]          // file: desativado
16: cmp     w19, #HF_K_HIDDEN
    b.eq    9f
    mov     w0, w20
    bl      hf_disp_text
    mov     w22, w0
    // texto: largura por size= ou 220
    cmp     w19, #HF_K_TEXT
    b.eq    17f
    cmp     w19, #HF_K_PASS
    b.ne    18f
17: mov     w22, #220
    adrp    x0, html_at_size
    add     x0, x0, :lo12:html_at_size
    bl      html_attr
    cbz     w0, 18f
    adrp    x0, html_attr_buf
    add     x0, x0, :lo12:html_attr_buf
    bl      html_parse_uint
    cbz     w0, 18f
    mov     w1, #8
    mul     w22, w0, w1
    add     w22, w22, #16
    cmp     w22, #80
    b.ge    18f
    mov     w22, #80
18: mov     w0, w20
    adrp    x1, hf_disp
    add     x1, x1, :lo12:hf_disp
    mov     w2, w22
    bl      hf_ctrl_token
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

html_form_button:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      hf_get_name
    adrp    x0, html_at_type
    add     x0, x0, :lo12:html_at_type
    bl      html_attr
    adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #64
    bl      html_strcpy
    adrp    x0, html_at_value
    add     x0, x0, :lo12:html_at_value
    bl      html_attr
    adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #256
    bl      html_strcpy
    mov     w19, #HF_K_SUBMIT       // omissao do <button>
    adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_button_t
    add     x1, x1, :lo12:html_str_button_t
    bl      html_streq_ci
    cbz     w0, 1f
    mov     w19, #HF_K_BUTTON
    b       2f
1:  adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_reset
    add     x1, x1, :lo12:html_str_reset
    bl      html_streq_ci
    cbz     w0, 2f
    mov     w19, #HF_K_RESET
2:  mov     w0, w19
    bl      hf_new_ctrl
    cmp     w0, #0
    b.lt    9f
    mov     w20, w0
    bl      hf_finish_ctrl
    mov     w0, w20
    bl      hf_ctrl_ptr
    mov     x21, x0
    // rotulo: texto do conteudo (ate </button) ou value/omissao
    bl      hf_scan_inner_text      // -> hf_tmp_label
    add     x0, x21, #352
    adrp    x1, hf_tmp_label
    add     x1, x1, :lo12:hf_tmp_label
    mov     w2, #64
    bl      html_strcpy
    add     x0, x21, #352
    ldrb    w0, [x0]
    cbnz    w0, 3f
    add     x0, x21, #96
    ldrb    w0, [x0]
    cbz     w0, 4f
    add     x1, x21, #96
    b       5f
4:  adrp    x1, html_str_send
    add     x1, x1, :lo12:html_str_send
5:  add     x0, x21, #352
    mov     w2, #64
    bl      html_strcpy
3:  mov     w0, w20
    bl      hf_disp_text
    mov     w2, w0
    mov     w0, w20
    adrp    x1, hf_disp
    add     x1, x1, :lo12:hf_disp
    bl      hf_ctrl_token
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// hf_scan_inner_text: texto entre a tag atual e o proximo '<'
// (aparado) -> hf_tmp_label. Nao avanca o parser.
hf_scan_inner_text:
    adrp    x0, h_next_ptr
    add     x0, x0, :lo12:h_next_ptr
    ldr     x0, [x0]
    adrp    x1, h_src_end
    add     x1, x1, :lo12:h_src_end
    ldr     x1, [x1]
    adrp    x2, hf_tmp_label
    add     x2, x2, :lo12:hf_tmp_label
    mov     w3, #0
    mov     w4, #0                  // ja escreveu algo
1:  cmp     x0, x1
    b.ge    9f
    ldrb    w5, [x0]
    cmp     w5, #'<'
    b.eq    9f
    add     x0, x0, #1
    cmp     w5, #' '
    b.eq    2f
    cmp     w5, #9
    b.eq    2f
    cmp     w5, #10
    b.eq    2f
    cmp     w5, #13
    b.eq    2f
    mov     w4, #1
    cmp     w3, #60
    b.ge    1b
    strb    w5, [x2, x3]
    add     w3, w3, #1
    b       1b
2:  cbz     w4, 1b
    cmp     w3, #60
    b.ge    1b
    mov     w5, #' '
    strb    w5, [x2, x3]
    add     w3, w3, #1
    b       1b
9:  // aparar espaco final
    cbz     w3, 91f
    sub     w3, w3, #1
    ldrb    w5, [x2, x3]
    cmp     w5, #' '
    b.eq    9b
    add     w3, w3, #1
91: strb    wzr, [x2, x3]
    ret

html_form_textarea:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      hf_get_name
    adrp    x0, html_at_placeholder
    add     x0, x0, :lo12:html_at_placeholder
    bl      html_attr
    adrp    x0, hf_tmp_label
    add     x0, x0, :lo12:hf_tmp_label
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #64
    bl      html_strcpy
    // valor inicial: conteudo ate </textarea (sem entidades)
    adrp    x0, h_next_ptr
    add     x0, x0, :lo12:h_next_ptr
    ldr     x19, [x0]
    adrp    x0, h_src_end
    add     x0, x0, :lo12:h_src_end
    ldr     x20, [x0]
    adrp    x21, hf_tmp_value
    add     x21, x21, :lo12:hf_tmp_value
    mov     w22, #0
    // saltar newline inicial
    cmp     x19, x20
    b.ge    2f
    ldrb    w0, [x19]
    cmp     w0, #10
    b.ne    1f
    add     x19, x19, #1
1:  cmp     x19, x20
    b.ge    2f
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.eq    2f
    cmp     w22, #250
    b.ge    11f
    strb    w0, [x21, x22]
    add     w22, w22, #1
11: add     x19, x19, #1
    b       1b
2:  strb    wzr, [x21, x22]
    mov     w0, #HF_K_TEXTAREA
    bl      hf_new_ctrl
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0
    bl      hf_finish_ctrl
    mov     w0, w19
    bl      hf_ctrl_ptr
    add     x0, x0, #352
    adrp    x1, hf_tmp_label
    add     x1, x1, :lo12:hf_tmp_label
    mov     w2, #64
    bl      html_strcpy
    mov     w0, #6
    bl      html_block_break
    mov     w0, w19
    bl      hf_disp_text
    mov     w0, w19
    adrp    x1, hf_disp
    add     x1, x1, :lo12:hf_disp
    mov     w2, #360
    bl      hf_ctrl_token
9:  // saltar o conteudo (o parser fecha em </textarea)
    adrp    x0, h_skip_tag
    add     x0, x0, :lo12:h_skip_tag
    mov     w1, #49
    str     w1, [x0]
    adrp    x0, h_skip_depth
    add     x0, x0, :lo12:h_skip_depth
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

html_form_select:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      hf_get_name
    adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value
    strb    wzr, [x0]
    mov     w0, #HF_K_SELECT
    bl      hf_new_ctrl
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0
    bl      hf_finish_ctrl
    mov     w0, w19
    bl      hf_ctrl_ptr
    mov     x20, x0                 // controlo
    // varrer opcoes a partir de h_next_ptr
    adrp    x0, h_next_ptr
    add     x0, x0, :lo12:h_next_ptr
    ldr     x21, [x0]               // cursor fonte
    adrp    x0, h_src_end
    add     x0, x0, :lo12:h_src_end
    ldr     x22, [x0]
    mov     w23, #0                 // pos opcoes
    mov     w24, #0                 // n opcoes
    str     wzr, [sp, #56]          // sel da fonte (-1 nenhum)
    mov     w0, #-1
    str     w0, [sp, #56]
1:  cmp     x21, x22
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #'<'
    b.ne    11f
    add     x21, x21, #1
    b       1b
11: add     x21, x21, #1
    str     wzr, [sp, #52]          // fecho?
    cmp     x21, x22
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #'/'
    b.ne    111f
    mov     w0, #1
    str     w0, [sp, #52]
    add     x21, x21, #1
111: // nome da tag
    adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    mov     w1, #0
12: cmp     x21, x22
    b.ge    8f
    ldrb    w2, [x21]
    cmp     w2, #'a'
    b.lt    13f
    cmp     w2, #'z'
    b.le    14f
13: cmp     w2, #'A'
    b.lt    15f
    cmp     w2, #'Z'
    b.gt    15f
14: cmp     w1, #30
    b.ge    15f
    mov     w3, w2
    cmp     w3, #'A'
    b.lt    141f
    cmp     w3, #'Z'
    b.gt    141f
    add     w3, w3, #32
141: strb    w3, [x0, x1]
    add     w1, w1, #1
    add     x21, x21, #1
    b       12b
15: strb    wzr, [x0, x1]
    // fim da tag (respeitar aspas simples)
    mov     x23, x21                // inicio conteudo tag
    mov     w1, #0                  // aspa
16: cmp     x21, x22
    b.ge    8f
    ldrb    w2, [x21]
    cbz     w1, 161f
    cmp     w2, w1
    b.ne    162f
    mov     w1, #0
    b       162f
161: cmp     w2, #0x22
    b.eq    163f
    cmp     w2, #0x27
    b.ne    164f
163: mov     w1, w2
    b       162f
164: cmp     w2, #'>'
    b.eq    17f
162: add     x21, x21, #1
    b       16b
17: // x23..x21 = conteudo; x21 aponta '>'
    adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_select
    add     x1, x1, :lo12:html_str_select
    bl      html_streq_ci
    cbnz    w0, 8f                  // </select> ou select aninhado
    adrp    x0, hf_tmp_type
    add     x0, x0, :lo12:hf_tmp_type
    adrp    x1, html_str_option
    add     x1, x1, :lo12:html_str_option
    bl      html_streq_ci
    cbz     w0, 18f
    // opcao: attrs via html_attr (trocar h_tag_ptr/end)
    adrp    x0, h_tag_ptr
    add     x0, x0, :lo12:h_tag_ptr
    ldr     x1, [x0]
    str     x1, [sp, #64]
    adrp    x0, h_tag_end
    add     x0, x0, :lo12:h_tag_end
    ldr     x1, [x0]
    str     x1, [sp, #72]
    adrp    x0, h_tag_ptr
    add     x0, x0, :lo12:h_tag_ptr
    sub     x1, x23, #6             // "option" antes dos attrs
    str     x1, [x0]
    adrp    x0, h_tag_end
    add     x0, x0, :lo12:h_tag_end
    str     x21, [x0]
    adrp    x0, html_at_value
    add     x0, x0, :lo12:html_at_value
    bl      html_attr
    str     w0, [sp, #60]           // tem value=
    adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value
    adrp    x1, html_attr_buf
    add     x1, x1, :lo12:html_attr_buf
    mov     w2, #128
    bl      html_strcpy
    adrp    x0, html_at_selected
    add     x0, x0, :lo12:html_at_selected
    bl      html_attr
    cbz     w0, 171f
    str     w24, [sp, #56]
171: adrp    x0, h_tag_ptr
    add     x0, x0, :lo12:h_tag_ptr
    ldr     x1, [sp, #64]
    str     x1, [x0]
    adrp    x0, h_tag_end
    add     x0, x0, :lo12:h_tag_end
    ldr     x1, [sp, #72]
    str     x1, [x0]
    // texto ate '<'
    add     x21, x21, #1
    adrp    x0, hf_tmp_label
    add     x0, x0, :lo12:hf_tmp_label
    mov     w1, #0
    mov     w2, #0
172: cmp     x21, x22
    b.ge    173f
    ldrb    w3, [x21]
    cmp     w3, #'<'
    b.eq    173f
    add     x21, x21, #1
    cmp     w3, #' '
    b.eq    174f
    cmp     w3, #9
    b.eq    174f
    cmp     w3, #10
    b.eq    174f
    cmp     w3, #13
    b.eq    174f
    mov     w2, #1
    cmp     w1, #60
    b.ge    172b
    strb    w3, [x0, x1]
    add     w1, w1, #1
    b       172b
174: cbz     w2, 172b
    cmp     w1, #60
    b.ge    172b
    mov     w3, #' '
    strb    w3, [x0, x1]
    add     w1, w1, #1
    b       172b
173: cbz     w1, 175f
    sub     w1, w1, #1
    ldrb    w3, [x0, x1]
    cmp     w3, #' '
    b.eq    173b
    add     w1, w1, #1
175: strb    wzr, [x0, x1]
    // acrescentar "valor\x02rotulo\x01" se couber
    cmp     w24, #24
    b.ge    1b
    ldr     w0, [sp, #60]
    cbnz    w0, 176f
    adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value        // sem value: valor=texto
    adrp    x1, hf_tmp_label
    add     x1, x1, :lo12:hf_tmp_label
    mov     w2, #128
    bl      html_strcpy
176: add     x23, x20, #416
    ldr     w0, [x20, #608]
    // pos = strlen(opcoes)
    mov     x0, x23
    bl      html_strlen
    mov     w23, w0
    adrp    x0, hf_tmp_value
    add     x0, x0, :lo12:hf_tmp_value
    bl      html_strlen
    add     w1, w23, w0
    adrp    x0, hf_tmp_label
    add     x0, x0, :lo12:hf_tmp_label
    bl      html_strlen
    add     w1, w1, w0
    add     w1, w1, #3
    cmp     w1, #190
    b.gt    1b
    add     x0, x20, #416
    add     x0, x0, w23, uxtw
    adrp    x1, hf_tmp_value
    add     x1, x1, :lo12:hf_tmp_value
    mov     w2, #128
    bl      html_strcpy
    add     x0, x20, #416
    bl      html_strlen
    add     x1, x20, #416
    mov     w2, #2
    strb    w2, [x1, x0]
    add     x0, x0, #1
    add     x0, x1, x0
    adrp    x1, hf_tmp_label
    add     x1, x1, :lo12:hf_tmp_label
    mov     w2, #64
    bl      html_strcpy
    add     x0, x20, #416
    bl      html_strlen
    add     x1, x20, #416
    mov     w2, #1
    strb    w2, [x1, x0]
    add     x0, x0, #1
    strb    wzr, [x1, x0]
    add     w24, w24, #1
    b       1b
18: add     x21, x21, #1
    b       1b
8:  str     w24, [x20, #608]
    // sel: reposto > selected da fonte > 0
    adrp    x0, hf_restored
    add     x0, x0, :lo12:hf_restored
    ldr     w0, [x0]
    cbnz    w0, 81f
    ldr     w0, [sp, #56]
    cmp     w0, #0
    b.lt    81f
    str     w0, [x20, #612]
81: ldr     w0, [x20, #612]
    cmp     w0, w24
    b.lt    82f
    str     wzr, [x20, #612]
82: mov     w0, w19
    bl      hf_disp_text
    mov     w2, w0
    cmp     w2, #160
    b.ge    83f
    mov     w2, #160
83: mov     w0, w19
    adrp    x1, hf_disp
    add     x1, x1, :lo12:hf_disp
    bl      hf_ctrl_token
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

.section .rodata,"a",@progbits
html_at_id:      .asciz "id"
html_at_class:   .asciz "class"
html_at_name:    .asciz "name"
html_at_action:  .asciz "action"
html_at_method:  .asciz "method"
html_at_enctype: .asciz "enctype"
html_at_checked: .asciz "checked"
html_at_disabled:.asciz "disabled"
html_at_maxlength:.asciz "maxlength"
html_at_selected:.asciz "selected"
html_str_body:   .asciz "body"
html_str_post:   .asciz "post"
html_str_urlenc: .asciz "application/x-www-form-urlencoded"
html_str_password:.asciz "password"
html_str_submit: .asciz "submit"
html_str_image_t:.asciz "image"
html_str_button_t:.asciz "button"
html_str_reset:  .asciz "reset"
html_str_file:   .asciz "file"
html_str_select: .asciz "select"
html_str_option: .asciz "option"
html_str_send:   .asciz "Enviar"
html_str_clear:  .asciz "Limpar"
html_str_button_label: .asciz "Bot\343o"
html_str_file_label: .asciz "Arquivo (n\343o suportado)"
html_str_cb_off: .asciz "[ ]"
html_str_cb_on:  .asciz "[x]"
html_str_rb_off: .asciz "( )"
html_str_rb_on:  .asciz "(o)"
html_str_sel_arrow: .asciz " v"
.section .data,"aw",@progbits
.align 2
html_zoom_pct:   .word 100
html_doc_gen:    .word 0
hf_last_gen:     .word -1
.section .bss,"aw",@nobits
.align 3
html_css_enabled:   .word 0
html_forms_enabled: .word 0
html_find_count: .word 0
html_find_n:     .word 0
html_find_ys:    .space 64*4
html_find_buf:   .space 256
hf_line_text:    .space 1024
h_anchor_n:      .word 0
h_anchors:       .space 64*72
h_pending_control: .word 0
html_form_n:     .word 0
html_ctrl_n:     .word 0
html_cur_form:   .word 0
html_focus_ctrl: .word 0
html_ctrl_cursor:.word 0
hf_restored:     .word 0
hf_prev_n:       .word 0
html_forms:      .space 8*288
html_ctrls:      .space 48*640
hf_prev_ctrls:   .space 48*640
hf_tmp_name:     .space 64
hf_tmp_type:     .space 64
hf_tmp_label:    .space 64
hf_tmp_value:    .space 256
hf_disp:         .space 256
hcss_pending_valid: .word 0
hcss_pend_tag:   .space 32
hcss_pend_id:    .space 64
hcss_pend_class: .space 128
hcss_pend_inline:.space 512
hcss_elem:       .space 32
hcss_ancestors:  .space 48*32
hcss_pend_style: .space 104
hcss_valid:      .space 48
hcss_tags:       .space 48*32
hcss_ids:        .space 48*64
hcss_classes:    .space 48*128
hcss_styles:     .space 48*104
.section .text,"ax",@progbits
