// ============================================================
// web_css.S - Parser CSS + cascata p/ o navegador (v0.13)
// PiOS-ASM, 100% assembly AArch64. Desenvolvido por tiagoclc
//
// Motor CSS proprio e autonomo (sem dependencias de html.S,
// gui.S ou boot.S): le folhas de estilo de <style> (e, no
// futuro, folhas externas ja descarregadas pelo chamador) e
// o atributo style="" inline, e calcula o estilo de um
// elemento. Quem desenha/layout continua a ser o html.S;
// este ficheiro so responde "que estilo tem este elemento?".
//
// ------------------------------------------------------------
// API PUBLICA (ligacao interna; uma folha/documento de cada
// vez, como o resto do sistema). Todos os ponteiros sao
// para texto UTF-8/ASCII terminado em NUL, salvo len dado.
//
//   wcss_reset
//     Apaga todas as regras e estatisticas. Chamar no inicio
//     de cada documento (antes de parsear os <style> dele).
//
//   wcss_parse_stylesheet x0=css x1=len (0 = strlen)
//     -> w0 = regras acrescentadas nesta chamada
//     Acrescenta regras as ja existentes (varios <style> e/ou
//     folhas externas acumulam; a ordem de parse e a ordem da
//     cascata). O texto NAO precisa de viver depois da chamada:
//     seletores e declaracoes sao copiados para tabelas internas.
//
//   wcss_rule_count -> w0 = regras guardadas
//   wcss_stats x0=out (6 .word): regras, declaracoes,
//     propriedades/valores nao suportados, regras @ ignoradas,
//     regras/declaracoes descartadas por limite, erros de
//     sintaxe recuperados. Serve p/ relatar honestamente o
//     que a pagina tinha e nao foi aplicado.
//
//   Elemento (wcss_elem, 32 bytes, construido pelo chamador,
//   ex. a partir da pilha de tags abertas do html.S):
//     +0  .quad tag    asciz, ex. "p" (maiusculas ok) ou 0
//     +8  .quad id     asciz do atributo id, ou 0
//     +16 .quad class  asciz do atributo class (lista separada
//                      por espacos), ou 0
//     +24 .quad style  asciz do atributo style="", ou 0
//   Ancestrais: vetor de wcss_elem da raiz ate ao pai
//   (o campo style dos ancestrais e ignorado).
//
//   wcss_compute x0=elem x1=ancestrais w2=n_ancestrais
//                x3=out (wcss_style, 104 bytes)
//                w4=largura do contentor px (p/ %; 0 = sem %)
//                w5=altura do contentor px (p/ height %; 0 =
//                   height % fica -2, nao resolvido)
//                w6=font-size do pai px (0 = 16; p/ em/%/smaller)
//     -> w0 = mascara de propriedades definidas (a mesma de
//             out+0). Aplica cascata completa: especificidade,
//             ordem, style inline e !important (ver abaixo).
//             NAO herda: chamar wcss_inherit a seguir se o
//             chamador tiver o estilo calculado do pai.
//
//   wcss_style_init x0=out
//     out com valores por omissao e mascara 0 (nada definido).
//   wcss_inherit x0=filho x1=pai (ambos wcss_style)
//     Preenche no filho, a partir do pai, as propriedades
//     herdaveis ainda nao definidas: color, font-size,
//     font-weight, font-style, text-align, visibility,
//     line-height. Fundo/margens/etc. nao herdam (como no CSS).
//   wcss_apply_inline x0=style x1=out w2=largura contentor
//                     w3=font-size atual px (0 = 16)
//     Aplica so um style="" por cima de out (respeita
//     !important dentro do proprio style). Util p/ quem ja
//     tem estilo calculado e quer sobrepor o inline; o caminho
//     normal e wcss_compute, que ja inclui o inline.
//   wcss_parse_color x0=asciz -> w0=cor 0xAARRGGBB w1=1 ok
//   wcss_parse_length x0=asciz w1=base % px w2=font px
//     -> w0=px w1=1 ok (px/pt/em/rem/%/in/cm/mm)
//
//   wcss_style (out, 104 bytes; tudo .word com sinal):
//     +0   mascara: bit N = propriedade N definida (abaixo)
//     +4   0  color            0xAARRGGBB (AA=FF opaco,
//                              00 = transparent)
//     +8   1  background-color 0xAARRGGBB
//     +12  2  font-size        px
//     +16  3  font-weight      100..900 (normal 400, bold 700)
//     +20  4  font-style       0 normal, 1 italic/oblique
//     +24  5  text-align       0 esq, 1 centro, 2 dir, 3 justify
//     +28  6  display          0 block, 1 inline, 2 inline-block,
//                              3 none, 4 list-item, 5 table,
//                              6 table-row, 7 table-cell,
//                              90 flex, 91 grid, 92 inline-flex,
//                              93 inline-grid  <-- 90..93 sao
//                              RECONHECIDOS mas NAO implementados
//                              (sem layout flex/grid; o chamador
//                              deve cair p/ block e nao fingir)
//     +32  7  visibility       0 visible, 1 hidden/collapse
//     +36  8  margin-top       px (-3 = auto)
//     +40  9  margin-right     px (-3 = auto)
//     +44  10 margin-bottom    px (-3 = auto)
//     +48  11 margin-left      px (-3 = auto)
//     +52  12 padding-top      px
//     +56  13 padding-right    px
//     +60  14 padding-bottom   px
//     +64  15 padding-left     px
//     +68  16 width            px (-1 = auto)
//     +72  17 height           px (-1 = auto, -2 = % sem altura
//                              do contentor)
//     +76  18 min-width        px
//     +80  19 max-width        px (-1 = none)
//     +84  20 border-width     px (uniforme nos 4 lados)
//     +88  21 border-color     0xAARRGGBB
//     +92  22 border-style     0 none, 1 solid, 2 dashed,
//                              3 dotted, 4 double, 5 groove,
//                              6 ridge, 7 inset, 8 outset
//     +96  23 text-decoration  bits: 1 underline, 2 line-through,
//                              4 overline (0 = none)
//     +100 24 line-height      px (-1 = normal)
//   Sem bit na mascara, o valor e o por omissao de
//   wcss_style_init e nao deve ser tratado como especificado
//   (display por omissao = 1 inline, o initial do CSS; quem
//   chama decide o display de bloco pela tag se nao houver bit).
//
// ------------------------------------------------------------
// SUBCONJUNTO SUPORTADO (honesto):
//   Seletores: tag, *, .classe, #id, compostos (p.x#i, .a.b),
//     listas com virgulas, descendente (div p) e filho direto
//     (div > p), cadeias ate 4 compostos. Tag sem caixa;
//     classe/id com caixa (como no HTML).
//   Cascata: especificidade (ids, classes, tags), ordem de
//     aparicao, style inline acima das folhas, !important
//     acima do inline normal, inline !important acima de tudo.
//     inherit/initial/unset reconhecidos.
//   Propriedades: color, background-color, background (so a
//     cor; url()/gradientes contam como nao suportados e o
//     fundo fica transparente se nao houver cor), font-size
//     (px/pt/em/rem/%/palavras-chave/smaller/larger),
//     font-weight (normal/bold/bolder/lighter/100..900),
//     font-style, text-align (start/end = esq/dir, LTR),
//     display (valores acima), visibility, margin/padding
//     (atalho 1..4 valores + lados; margin auto), width/height/
//     min-width/max-width, border (atalho qualquer ordem),
//     border-width (uniforme; thin/medium/thick), border-color,
//     border-style, text-decoration, line-height (numero,
//     comprimento, normal) e font (atalho basico: estilo/peso/
//     tamanho[/linha]; a familia e ignorada).
//   Valores: cores #rgb/#rrggbb/#rrggbbaa, rgb()/rgba()
//     (alfa de rgba ignorado, fica opaco), ~50 nomes de cor,
//     transparent; comprimentos decimais e negativos (margens)
//     em px/pt/em/rem/%/in/cm/mm. Comentarios /* */ em todo o
//     lado. Erros de sintaxe recuperam na declaracao/regra
//     seguinte, sem abortar a folha.
//
// FORA (nao fingido; contado em wcss_stats quando aparece):
//   flex/grid (display 90..93, sem layout), float/position/
//   transform/animation/transition, @media/@supports/@import/
//   @font-face e outras regras @ (bloco saltado inteiro; logo
//   regras dentro de @media NAO se aplicam), pseudo-classes/
//   elementos (:hover, ::before), seletores de atributo
//   [href], irmaos (+ ~), variaveis var()/calc(), font-family
//   (nao guardada), border-radius, opacity, z-index, etc.
//   Limites: 128 regras, 32 declaracoes por regra (apos
//   expandir atalhos), 8 seletores por lista, 4 compostos por
//   seletor, 3 classes por composto, tag ate 19 chars, id ate
//   27, classe ate 23, valor ate 159 chars; excesso descartado
//   e contado. bolder/lighter sao aproximados (700/300).
//   em em margin/padding/width resolve contra o font-size
//   calculado do proprio elemento; % de margin/padding contra
//   a LARGURA do contentor (como no CSS).
//
// INTEGRACAO com html.S (a fazer pelo integrador; este
// ficheiro nao edita html.S nem boot.S):
//   1. .include "web_css.S" no boot.S (antes ou depois de
//      html.S; sem dependencias) e acrescentar ao SRC do
//      Makefile.
//   2. No inicio de cada documento: wcss_reset; ao encontrar
//      <style>...</style>, passar o conteudo a
//      wcss_parse_stylesheet (hoje o html.S salta a subarvore
//      style; passa a entregar o texto em vez de o deitar fora).
//      Folhas <link rel=stylesheet> externas: descarregar com
//      o motor HTTP existente e parsear da mesma forma, na
//      ordem do documento.
//   3. Por elemento, montar wcss_elem (tag/id/class/style dos
//      atributos) + vetor de ancestrais a partir da pilha de
//      tags abertas, wcss_compute + wcss_inherit com o estilo
//      do pai, e mapear: color/background -> h_color/h_bg
//      (mascarar alfa: cor & 0xFFFFFF; AA=00 = sem fundo),
//      font-weight>=600 -> negrito, font-style 1 -> italico,
//      font-size px -> tamanho da fonte do sistema mais
//      proximo, text-align -> h_align (justify cai p/ esq),
//      display 3/visibility 1 -> esconder subarvore,
//      display 90..93 -> tratar como block (nao fingir),
//      margin/padding/width/height/border -> layout de bloco.
// ============================================================

.section .text,"ax",@progbits

.equ WCSS_MAX_RULES, 128
.equ WCSS_MAX_DECLS, 32          // por regra
.equ WCSS_MAX_TMP_DECLS, 32      // inline / bloco em parse
.equ WCSS_MAX_SEL, 8             // seletores por lista
.equ WCSS_MAX_COMPOUND, 4
.equ WCSS_NPROP, 25
.equ WCSS_STYLE_SIZE, 104
// deslocamentos internos
.equ WCSS_COMPOUND_SIZE, 128
.equ WCSS_RULE_DECLS, 528        // 4*128 + 16
.equ WCSS_RULE_SIZE, 1040        // 528 + 32*16
.equ WCSS_SEL_SIZE, 528
// tipos de declaracao
.equ WCSS_K_LENGTH, 0
.equ WCSS_K_COLOR, 1
.equ WCSS_K_ENUM, 2
.equ WCSS_K_KEYWORD, 3           // valor: 1 inherit, 2 initial
.equ WCSS_K_AUTO, 4              // valor: -1 auto/none, -3 margin auto
.equ WCSS_K_NUMBER, 5            // valor: milesimos (line-height)
// unidades de comprimento
.equ WCSS_U_PX, 0
.equ WCSS_U_PT, 1
.equ WCSS_U_EM, 2
.equ WCSS_U_REM, 3
.equ WCSS_U_PCT, 4

// ---------- utilidades ----------
// wcss_lower: w0 -> w0
wcss_lower:
    cmp     w0, #'A'
    b.lt    1f
    cmp     w0, #'Z'
    b.gt    1f
    add     w0, w0, #32
1:  ret

// wcss_is_space: w0 -> w0=1 se espaco/tab/CR/LF/FF
wcss_is_space:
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

// wcss_is_ident: w0 -> w0=1 se [a-zA-Z0-9_-] ou >=128
wcss_is_ident:
    cmp     w0, #128
    b.ge    1f
    cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'z'
    b.le    1f
    b       3f
2:  cmp     w0, #'A'
    b.lt    3f
    cmp     w0, #'Z'
    b.le    1f
3:  cmp     w0, #'0'
    b.lt    4f
    cmp     w0, #'9'
    b.le    1f
4:  cmp     w0, #'-'
    b.eq    1f
    cmp     w0, #'_'
    b.eq    1f
    mov     w0, #0
    ret
1:  mov     w0, #1
    ret

// wcss_strlen: x0 -> w0
wcss_strlen:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// wcss_skip_ws: x0=ptr x1=fim -> x0 (espacos e /* */)
wcss_skip_ws:
1:  cmp     x0, x1
    b.ge    9f
    ldrb    w2, [x0]
    cmp     w2, #' '
    b.eq    2f
    cmp     w2, #9
    b.eq    2f
    cmp     w2, #10
    b.eq    2f
    cmp     w2, #13
    b.eq    2f
    cmp     w2, #12
    b.eq    2f
    cmp     w2, #'/'
    b.ne    9f
    add     x3, x0, #1
    cmp     x3, x1
    b.ge    9f
    ldrb    w2, [x3]
    cmp     w2, #'*'
    b.ne    9f
    add     x0, x0, #2
3:  add     x3, x0, #1
    cmp     x3, x1
    b.ge    8f
    ldrb    w2, [x0]
    cmp     w2, #'*'
    b.ne    4f
    ldrb    w2, [x3]
    cmp     w2, #'/'
    b.eq    5f
4:  add     x0, x0, #1
    b       3b
5:  add     x0, x0, #2
    b       1b
8:  mov     x0, x1                  // comentario sem fim: ate ao fim
    ret
2:  add     x0, x0, #1
    b       1b
9:  ret

// wcss_streq_ci: x0,x1 asciz -> w0=1 se iguais sem caixa
wcss_streq_ci:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x19], #1
    bl      wcss_lower
    mov     w2, w0
    ldrb    w0, [x20], #1
    bl      wcss_lower
    cmp     w2, w0
    b.ne    2f
    cbnz    w2, 1b
    mov     w0, #1
    b       3f
2:  mov     w0, #0
3:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wcss_streq: x0,x1 asciz -> w0=1 se iguais (com caixa)
wcss_streq:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    2f
    cbnz    w2, 1b
    mov     w0, #1
    ret
2:  mov     w0, #0
    ret

// wcss_word_eq_ci: x0=buf x1=palavra -> w0=1 se buf comeca
// pela palavra e o char seguinte nao e de identificador
// (fim, espaco, ';', '(', '/', etc.)
wcss_word_eq_ci:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x20], #1
    cbz     w0, 2f
    bl      wcss_lower
    mov     w2, w0
    ldrb    w0, [x19], #1
    bl      wcss_lower
    cmp     w2, w0
    b.ne    3f
    b       1b
2:  ldrb    w0, [x19]
    bl      wcss_is_ident
    eor     w0, w0, #1
    b       4f
3:  mov     w0, #0
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wcss_copy_ident: x0=dst w1=max(incl NUL) x2=src x3=fim
// w4=1 baixar caixa -> x0=novo src, w1=chars copiados
// Consome o identificador inteiro mesmo se truncar.
wcss_copy_ident:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // dst
    sub     w20, w1, #1             // max chars
    mov     x21, x2                 // src
    mov     x22, x3                 // fim
    mov     w5, w4                  // lower?
    mov     w6, #0                  // copiados
1:  cmp     x21, x22
    b.ge    3f
    ldrb    w0, [x21]
    str     w5, [sp, #40]
    str     w6, [sp, #44]
    bl      wcss_is_ident
    ldr     w5, [sp, #40]
    ldr     w6, [sp, #44]
    cbz     w0, 3f
    cmp     w6, w20
    b.ge    2f
    ldrb    w0, [x21]
    cbz     w5, 4f
    str     w5, [sp, #40]
    str     w6, [sp, #44]
    bl      wcss_lower
    ldr     w5, [sp, #40]
    ldr     w6, [sp, #44]
4:  strb    w0, [x19, x6]
    add     w6, w6, #1
2:  add     x21, x21, #1
    b       1b
3:  strb    wzr, [x19, x6]
    mov     x0, x21
    mov     w1, w6
    ldp     x21, x22, [sp, #16]
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// wcss_parse_number: x0=ptr x1=fim -> w0=milesimos (com
// sinal), w1=1 ok, x2=novo ptr. Aceita "12", "-3.5", ".5".
wcss_parse_number:
    mov     x2, x0
    mov     w3, #1                  // sinal
    mov     w4, #0                  // parte inteira
    mov     w5, #0                  // digitos
    cmp     x2, x1
    b.ge    9f
    ldrb    w6, [x2]
    cmp     w6, #'-'
    b.ne    1f
    mov     w3, #-1
    add     x2, x2, #1
    b       2f
1:  cmp     w6, #'+'
    b.ne    2f
    add     x2, x2, #1
2:  cmp     x2, x1
    b.ge    5f
    ldrb    w6, [x2]
    cmp     w6, #'0'
    b.lt    5f
    cmp     w6, #'9'
    b.gt    5f
    mov     w7, #10
    mul     w4, w4, w7
    sub     w6, w6, #'0'
    add     w4, w4, w6
    add     w5, w5, #1
    add     x2, x2, #1
    cmp     w5, #7
    b.lt    2b
    // digitos a mais: consome sem somar
3:  cmp     x2, x1
    b.ge    5f
    ldrb    w6, [x2]
    cmp     w6, #'0'
    b.lt    5f
    cmp     w6, #'9'
    b.gt    5f
    add     x2, x2, #1
    b       3b
5:  mov     w7, #1000
    mul     w4, w4, w7              // milesimos da parte inteira
    cmp     x2, x1
    b.ge    8f
    ldrb    w6, [x2]
    cmp     w6, #'.'
    b.ne    8f
    add     x8, x2, #1              // x8, nao x3: w3 e o sinal
    cmp     x8, x1
    b.ge    8f
    ldrb    w6, [x8]
    cmp     w6, #'0'
    b.lt    8f
    cmp     w6, #'9'
    b.gt    8f
    add     x2, x2, #1              // consome '.'
    mov     w7, #100               // casa decimal atual
6:  cmp     x2, x1
    b.ge    8f
    ldrb    w6, [x2]
    cmp     w6, #'0'
    b.lt    8f
    cmp     w6, #'9'
    b.gt    8f
    sub     w6, w6, #'0'
    mul     w6, w6, w7
    add     w4, w4, w6
    add     w5, w5, #1
    add     x2, x2, #1
    mov     w6, #10
    udiv    w7, w7, w6
    cbnz    w7, 6b
    // fracao a mais: consome
7:  cmp     x2, x1
    b.ge    8f
    ldrb    w6, [x2]
    cmp     w6, #'0'
    b.lt    8f
    cmp     w6, #'9'
    b.gt    8f
    add     x2, x2, #1
    b       7b
8:  cbz     w5, 9f
    mul     w0, w4, w3
    mov     w1, #1
    ret
9:  mov     w0, #0
    mov     w1, #0
    mov     x2, x0
    ret

// wcss_hexval: w0 -> w0=0..15 ou -1
wcss_hexval:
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

// ---------- cores ----------
// wcss_parse_color: x0=asciz -> w0=0xAARRGGBB w1=1 ok
// #rgb #rgba #rrggbb #rrggbbaa, rgb()/rgba() (alfa de rgba
// ignorado), transparent, nomes da tabela. currentcolor: nao.
wcss_parse_color:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
1:  ldrb    w0, [x19]               // saltar espacos
    cmp     w0, #' '
    b.ne    2f
    add     x19, x19, #1
    b       1b
2:  cmp     w0, #'#'
    b.ne    wcss_col_rgb
    add     x19, x19, #1
    mov     w20, #0                 // valor
    mov     w21, #0                 // digitos
3:  ldrb    w0, [x19, x21]
    bl      wcss_hexval
    cmp     w0, #0
    b.lt    4f
    lsl     w20, w20, #4
    orr     w20, w20, w0
    add     w21, w21, #1
    cmp     w21, #8
    b.lt    3b
4:  cmp     w21, #3
    b.eq    5f
    cmp     w21, #4
    b.eq    6f
    cmp     w21, #6
    b.eq    7f
    cmp     w21, #8
    b.eq    8f
    b       wcss_col_bad
5:  // #rgb -> FFrrggbb (cada digito duplicado)
    lsr     w0, w20, #8
    and     w0, w0, #15
    orr     w0, w0, w0, lsl #4
    lsl     w22, w0, #16
    lsr     w0, w20, #4
    and     w0, w0, #15
    orr     w0, w0, w0, lsl #4
    orr     w22, w22, w0, lsl #8
    and     w0, w20, #15
    orr     w0, w0, w0, lsl #4
    orr     w0, w22, w0
    mov     w1, #0xFF000000
    orr     w0, w0, w1
    b       wcss_col_ok
6:  // #rgba
    lsr     w0, w20, #12
    and     w0, w0, #15
    orr     w0, w0, w0, lsl #4
    lsl     w22, w0, #16
    lsr     w0, w20, #8
    and     w0, w0, #15
    orr     w0, w0, w0, lsl #4
    orr     w22, w22, w0, lsl #8
    lsr     w0, w20, #4
    and     w0, w0, #15
    orr     w0, w0, w0, lsl #4
    orr     w22, w22, w0
    and     w0, w20, #15
    orr     w0, w0, w0, lsl #4
    orr     w0, w22, w0, lsl #24
    b       wcss_col_ok
7:  mov     w1, #0xFF000000
    orr     w0, w20, w1
    b       wcss_col_ok
8:  // #rrggbbaa -> AArrggbb
    and     w0, w20, #0xFF
    lsl     w0, w0, #24
    lsr     w1, w20, #8
    orr     w0, w0, w1
    b       wcss_col_ok
wcss_col_rgb:
    mov     x0, x19
    adrp    x1, wcss_str_rgb
    add     x1, x1, :lo12:wcss_str_rgb
    bl      wcss_word_eq_ci
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, wcss_str_rgba
    add     x1, x1, :lo12:wcss_str_rgba
    bl      wcss_word_eq_ci
    cbz     w0, wcss_col_name
1:  // procurar '('
2:  ldrb    w0, [x19]
    cbz     w0, wcss_col_bad
    add     x19, x19, #1
    cmp     w0, #'('
    b.ne    2b
    mov     w22, #0                 // rrggbb acumulado
    mov     w21, #0                 // componente
3:  cmp     w21, #3
    b.ge    8f
4:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    5f
    cmp     w0, #','
    b.ne    6f
5:  add     x19, x19, #1
    b       4b
6:  // numero (inteiro ou %) ate ao fim do buffer
    mov     x0, x19
    bl      wcss_strlen
    add     x1, x19, w0, uxtw
    mov     x0, x19
    bl      wcss_parse_number       // w0=milesimos x2=novo
    cbz     w1, wcss_col_bad
    mov     x19, x2
    mov     w20, w0
    ldrb    w0, [x19]
    cmp     w0, #'%'
    b.ne    7f
    add     x19, x19, #1
    mov     w0, #255
    mul     w20, w20, w0            // % de 255 (milesimos*255)
    movz    w0, #34464
    movk    w0, #1, lsl #16
    sdiv    w20, w20, w0
    b       9f
7:  mov     w0, #1000
    sdiv    w20, w20, w0
9:  cmp     w20, #0
    b.ge    10f
    mov     w20, #0
10: cmp     w20, #255
    b.le    11f
    mov     w20, #255
11: lsl     w22, w22, #8
    orr     w22, w22, w20
    add     w21, w21, #1
    b       3b
8:  mov     w1, #0xFF000000
    orr     w0, w22, w1
    b       wcss_col_ok
wcss_col_name:
    mov     x0, x19
    adrp    x1, wcss_str_transparent
    add     x1, x1, :lo12:wcss_str_transparent
    bl      wcss_word_eq_ci
    cbz     w0, 1f
    mov     w0, #0                  // AA=00
    b       wcss_col_ok
1:  adrp    x20, wcss_color_names
    add     x20, x20, :lo12:wcss_color_names
2:  ldr     x1, [x20]
    cbz     x1, wcss_col_bad
    mov     x0, x19
    bl      wcss_word_eq_ci
    cbz     w0, 3f
    ldr     w0, [x20, #8]
    b       wcss_col_ok
3:  add     x20, x20, #16
    b       2b
wcss_col_ok:
    mov     w1, #1
    b       wcss_col_ret
wcss_col_bad:
    mov     w0, #0
    mov     w1, #0
wcss_col_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- comprimentos ----------
// wcss_parse_length_val: x0=asciz -> w0=milesimos w1=unidade
// w2=1 ok. Unidades px/pt/em/rem/% (+ in/cm/mm convertidos
// ja p/ px). Sem unidade: so o zero e valido.
wcss_parse_length_val:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
1:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    2f
    add     x19, x19, #1
    b       1b
2:  mov     x0, x19
    bl      wcss_strlen
    add     x1, x19, w0, uxtw
    mov     x20, x1                 // fim
    mov     x0, x19
    bl      wcss_parse_number
    cbz     w1, wcss_len_bad
    mov     w21, w0                 // milesimos
    mov     x19, x2                 // resto (unidade)
    ldrb    w0, [x19]
    cbz     w0, 3f
    cmp     w0, #' '
    b.eq    3f
    cmp     w0, #';'
    b.eq    3f
    cmp     w0, #'/'
    b.eq    3f
    cmp     w0, #'%'
    b.ne    4f
    mov     w0, w21
    mov     w1, #WCSS_U_PCT
    mov     w2, #1
    b       wcss_len_ret
3:  cbnz    w21, wcss_len_bad       // sem unidade e nao-zero
    mov     w0, #0
    mov     w1, #WCSS_U_PX
    mov     w2, #1
    b       wcss_len_ret
4:  // unidade: copiar p/ scratch minusculas
    adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    mov     w1, #8
    mov     x2, x19
    mov     x3, x20
    mov     w4, #1
    bl      wcss_copy_ident
    adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    adrp    x1, wcss_u_px
    add     x1, x1, :lo12:wcss_u_px
    bl      wcss_streq
    cbnz    w0, wcss_len_px
    adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    adrp    x1, wcss_u_pt
    add     x1, x1, :lo12:wcss_u_pt
    bl      wcss_streq
    cbz     w0, 5f
    mov     w0, w21
    mov     w1, #WCSS_U_PT
    mov     w2, #1
    b       wcss_len_ret
5:  adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    adrp    x1, wcss_u_em
    add     x1, x1, :lo12:wcss_u_em
    bl      wcss_streq
    cbz     w0, 6f
    mov     w0, w21
    mov     w1, #WCSS_U_EM
    mov     w2, #1
    b       wcss_len_ret
6:  adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    adrp    x1, wcss_u_rem
    add     x1, x1, :lo12:wcss_u_rem
    bl      wcss_streq
    cbz     w0, 7f
    mov     w0, w21
    mov     w1, #WCSS_U_REM
    mov     w2, #1
    b       wcss_len_ret
7:  adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    adrp    x1, wcss_u_in
    add     x1, x1, :lo12:wcss_u_in
    bl      wcss_streq
    cbz     w0, 8f
    mov     w0, #96                 // 1in = 96px
    mul     w21, w21, w0
    b       wcss_len_px
8:  adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    adrp    x1, wcss_u_cm
    add     x1, x1, :lo12:wcss_u_cm
    bl      wcss_streq
    cbz     w0, 9f
    movz    w0, #3780               // 1cm = 37.8px (x100)
    mul     w21, w21, w0
    mov     w0, #100
    sdiv    w21, w21, w0
    b       wcss_len_px
9:  adrp    x0, wcss_unit_buf
    add     x0, x0, :lo12:wcss_unit_buf
    adrp    x1, wcss_u_mm
    add     x1, x1, :lo12:wcss_u_mm
    bl      wcss_streq
    cbz     w0, wcss_len_bad
    mov     w0, #378                // 1mm = 3.78px (x100)
    mul     w21, w21, w0
    mov     w0, #100
    sdiv    w21, w21, w0
wcss_len_px:
    mov     w0, w21
    mov     w1, #WCSS_U_PX
    mov     w2, #1
    b       wcss_len_ret
wcss_len_bad:
    mov     w0, #0
    mov     w1, #0
    mov     w2, #0
wcss_len_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wcss_resolve_length: w0=milesimos w1=unidade w2=base % px
// w3=font px (em) -> w0=px (arredonda ao mais proximo)
wcss_resolve_length:
    cmp     w1, #WCSS_U_PT
    b.eq    1f
    cmp     w1, #WCSS_U_EM
    b.eq    2f
    cmp     w1, #WCSS_U_REM
    b.eq    3f
    cmp     w1, #WCSS_U_PCT
    b.eq    4f
    // px: milesimos/1000 arredondado
    cmp     w0, #0
    b.lt    5f
    add     w0, w0, #500
    b       6f
5:  sub     w0, w0, #500
6:  mov     w1, #1000
    sdiv    w0, w0, w1
    ret
1:  mov     w1, #4                  // pt -> px 4/3
    mul     w0, w0, w1
    movz    w1, #3000
    sdiv    w0, w0, w1
    ret
2:  mul     w0, w0, w3
    movz    w1, #1000
    sdiv    w0, w0, w1
    ret
3:  mov     w1, #16                 // rem = 16px
    mul     w0, w0, w1
    movz    w1, #1000
    sdiv    w0, w0, w1
    ret
4:  mul     w0, w0, w2
    movz    w1, #34464
    movk    w1, #1, lsl #16
    sdiv    w0, w0, w1
    ret

// wcss_parse_length (publico): x0=asciz w1=base% w2=font
// -> w0=px w1=1 ok
wcss_parse_length:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w1
    mov     w20, w2
    bl      wcss_parse_length_val
    cbz     w2, 1f
    mov     w2, w19
    mov     w3, w20
    cbnz    w3, 2f
    mov     w3, #16
2:  bl      wcss_resolve_length
    mov     w1, #1
    b       3f
1:  mov     w0, #0
    mov     w1, #0
3:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- tokens de um valor ----------
// wcss_split_tokens: x0=buf -> w0=n tokens (max 8, 63 chars)
// Separa por espacos fora de parenteses/aspas; virgulas fora
// de parenteses tambem separam (font-family etc.).
wcss_split_tokens:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // src
    mov     w20, #0                 // n tokens
wcss_tok_next:
    // saltar separadores
1:  ldrb    w0, [x19]
    cbz     w0, wcss_tok_done
    cmp     w0, #' '
    b.eq    2f
    cmp     w0, #9
    b.eq    2f
    cmp     w0, #','
    b.ne    3f
2:  add     x19, x19, #1
    b       1b
3:  cmp     w20, #8
    b.ge    wcss_tok_done
    adrp    x21, wcss_tokens
    add     x21, x21, :lo12:wcss_tokens
    mov     w0, #64
    mul     w0, w20, w0
    add     x21, x21, w0, uxtw      // dst
    mov     w22, #0                 // copiados
    mov     w3, #0                  // profundidade ()
    mov     w4, #0                  // aspas (0 ou char)
4:  ldrb    w0, [x19]
    cbz     w0, 8f
    cbnz    w4, 6f
    cmp     w0, #'"'
    b.eq    5f
    cmp     w0, #39                 // '
    b.ne    7f
5:  mov     w4, w0
    b       10f
6:  cmp     w0, w4
    b.ne    10f
    mov     w4, #0
    b       10f
7:  cmp     w0, #'('
    b.ne    11f
    add     w3, w3, #1
    b       10f
11: cmp     w0, #')'
    b.ne    12f
    cbz     w3, 10f
    sub     w3, w3, #1
    b       10f
12: cbnz    w3, 10f
    cmp     w0, #' '
    b.eq    8f
    cmp     w0, #9
    b.eq    8f
    cmp     w0, #','
    b.eq    8f
10: cmp     w22, #63
    b.ge    13f
    strb    w0, [x21, x22]
    add     w22, w22, #1
13: add     x19, x19, #1
    b       4b
8:  strb    wzr, [x21, x22]
    add     w20, w20, #1
    b       wcss_tok_next
wcss_tok_done:
    adrp    x0, wcss_ntokens
    add     x0, x0, :lo12:wcss_ntokens
    str     w20, [x0]
    mov     w0, w20
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wcss_token: w0=i -> x0=ptr do token i
wcss_token:
    adrp    x1, wcss_tokens
    add     x1, x1, :lo12:wcss_tokens
    mov     w2, #64
    mul     w0, w0, w2
    add     x0, x1, w0, uxtw
    ret

// ---------- declaracoes temporarias ----------
// wcss_add_decl: w0=prop w1=tipo w2=unidade w3=valor
// w4=cor w5=important. Acrescenta a wcss_tmp_decls.
wcss_add_decl:
    adrp    x6, wcss_tmp_ndecl
    add     x6, x6, :lo12:wcss_tmp_ndecl
    ldr     w7, [x6]
    adrp    x8, wcss_tmp_maxdecl
    add     x8, x8, :lo12:wcss_tmp_maxdecl
    ldr     w8, [x8]
    cmp     w7, w8
    b.lt    1f
    adrp    x6, wcss_stat_dropped
    add     x6, x6, :lo12:wcss_stat_dropped
    ldr     w7, [x6]
    add     w7, w7, #1
    str     w7, [x6]
    ret
1:  adrp    x8, wcss_tmp_decls
    add     x8, x8, :lo12:wcss_tmp_decls
    mov     w9, #16
    mul     w9, w7, w9
    add     x8, x8, w9, uxtw
    strb    w0, [x8]
    strb    w5, [x8, #1]
    strb    w1, [x8, #2]
    strb    w2, [x8, #3]
    str     w3, [x8, #4]
    str     w4, [x8, #8]
    adrp    x9, wcss_seq
    add     x9, x9, :lo12:wcss_seq
    ldr     w10, [x9]
    str     w10, [x8, #12]          // ordem global
    add     w10, w10, #1
    str     w10, [x9]
    add     w7, w7, #1
    str     w7, [x6]
    adrp    x6, wcss_stat_decls
    add     x6, x6, :lo12:wcss_stat_decls
    ldr     w7, [x6]
    add     w7, w7, #1
    str     w7, [x6]
    ret

// wcss_unsupported: conta 1 nao suportado
wcss_unsupported:
    adrp    x0, wcss_stat_unsupported
    add     x0, x0, :lo12:wcss_stat_unsupported
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ret

// ---------- despacho de declaracoes ----------
// wcss_enum_lookup: x0=buf x1=tabela (.quad nome,.word valor,
// .word 0; termina nome=0) -> w0=valor w1=1 ok
wcss_enum_lookup:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  ldr     x1, [x20]
    cbz     x1, 3f
    mov     x0, x19
    bl      wcss_word_eq_ci
    cbz     w0, 2f
    ldr     w0, [x20, #8]
    mov     w1, #1
    b       4f
2:  add     x20, x20, #16
    b       1b
3:  mov     w0, #0
    mov     w1, #0
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wcss_value_keyword: x0=buf -> w0=0 nenhum,1 inherit,
// 2 initial,3 unset
wcss_value_keyword:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x1, wcss_str_inherit
    add     x1, x1, :lo12:wcss_str_inherit
    bl      wcss_word_eq_ci
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, wcss_str_initial
    add     x1, x1, :lo12:wcss_str_initial
    bl      wcss_word_eq_ci
    cbnz    w0, 2f
    mov     x0, x19
    adrp    x1, wcss_str_unset
    add     x1, x1, :lo12:wcss_str_unset
    bl      wcss_word_eq_ci
    cbnz    w0, 3f
    mov     w0, #0
    b       9f
1:  mov     w0, #1
    b       9f
2:  mov     w0, #2
    b       9f
3:  mov     w0, #3
9:  ldp     x19, x30, [sp], #16
    ret

// wcss_add_keyword_decl: w0=prop w1=keyword(1/2/3) w2=imp
wcss_add_keyword_decl:
    cmp     w1, #3
    b.ne    1f
    // unset: inherit se herdavel, senao initial
    adrp    x3, wcss_inheritable
    add     x3, x3, :lo12:wcss_inheritable
    ldrb    w3, [x3, x0]
    cbz     w3, 2f
    mov     w1, #1
    b       1f
2:  mov     w1, #2
1:  mov     w3, w1                  // valor
    mov     w5, w2                  // important
    mov     w1, #WCSS_K_KEYWORD
    mov     w2, #0
    mov     w4, #0
    b       wcss_add_decl

// wcss_add_color_decl: w0=prop x1=buf w2=imp -> w0=1 ok
wcss_add_color_decl:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w2
    mov     x0, x1
    bl      wcss_parse_color
    cbz     w1, 1f
    mov     w4, w0                  // cor
    mov     w0, w19
    mov     w1, #WCSS_K_COLOR
    mov     w2, #0
    mov     w3, #0
    mov     w5, w20
    bl      wcss_add_decl
    mov     w0, #1
    b       2f
1:  mov     w0, #0
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wcss_add_length_decl: w0=prop x1=buf w2=imp w3=flags
// flags: 1=auto(-1) 2=auto margem(-3) 4=none(-1) 8=min auto(0)
// -> w0=1 ok
wcss_add_length_decl:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // prop
    mov     x20, x1                 // buf
    mov     w21, w2                 // imp
    mov     w22, w3                 // flags
    mov     x0, x20
    adrp    x1, wcss_str_auto
    add     x1, x1, :lo12:wcss_str_auto
    bl      wcss_word_eq_ci
    cbz     w0, 1f
    tbz     w22, #1, 2f             // flag 2: margin auto
    mov     w3, #-3
    b       5f
2:  tbz     w22, #0, 3f             // flag 1: auto -1
    mov     w3, #-1
    b       5f
3:  tbz     w22, #3, wcss_ald_bad   // flag 8: min-width auto=0
    mov     w3, #0
5:  mov     w0, w19
    mov     w1, #WCSS_K_AUTO
    mov     w2, #0
    mov     w4, #0
    mov     w5, w21
    bl      wcss_add_decl
    mov     w0, #1
    b       wcss_ald_ret
1:  mov     x0, x20
    adrp    x1, wcss_str_none
    add     x1, x1, :lo12:wcss_str_none
    bl      wcss_word_eq_ci
    cbz     w0, 4f
    tbz     w22, #2, wcss_ald_bad   // flag 4: none -1
    mov     w3, #-1
    b       5b
4:  mov     x0, x20
    bl      wcss_parse_length_val    // w0=milli w1=unid w2=ok
    cbz     w2, wcss_ald_bad
    mov     w3, w0
    mov     w2, w1
    mov     w0, w19
    mov     w1, #WCSS_K_LENGTH
    mov     w4, #0
    mov     w5, w21
    bl      wcss_add_decl
    mov     w0, #1
    b       wcss_ald_ret
wcss_ald_bad:
    mov     w0, #0
wcss_ald_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wcss_dispatch_decl: w0=important; usa wcss_name_buf e
// wcss_value_buf. Propriedade desconhecida/invalida conta
// como nao suportada e nao gera declaracao.
wcss_dispatch_decl:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0                 // important
    // procurar nome na tabela
    adrp    x20, wcss_prop_names
    add     x20, x20, :lo12:wcss_prop_names
1:  ldr     x1, [x20]
    cbz     x1, wcss_disp_unsupported
    adrp    x0, wcss_name_buf
    add     x0, x0, :lo12:wcss_name_buf
    bl      wcss_streq_ci
    cbnz    w0, 2f
    add     x20, x20, #16
    b       1b
2:  ldr     w21, [x20, #8]          // codigo
    // inherit/initial/unset?
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_value_keyword
    cbz     w0, wcss_disp_switch
    mov     w22, w0                 // keyword
    cmp     w21, #32
    b.eq    wcss_disp_kw_margin
    cmp     w21, #33
    b.eq    wcss_disp_kw_padding
    cmp     w21, #34
    b.eq    wcss_disp_kw_bg
    cmp     w21, #35
    b.eq    wcss_disp_kw_border
    cmp     w21, #36
    b.eq    wcss_disp_kw_bw
    cmp     w21, #37
    b.eq    wcss_disp_kw_font
    mov     w0, w21
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    b       wcss_disp_ret
wcss_disp_kw_margin:
    mov     w23, #8
    b       wcss_disp_kw_4
wcss_disp_kw_padding:
    mov     w23, #12
wcss_disp_kw_4:
    mov     w24, #0
1:  add     w0, w23, w24
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    add     w24, w24, #1
    cmp     w24, #4
    b.lt    1b
    b       wcss_disp_ret
wcss_disp_kw_bg:
    mov     w0, #1
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    b       wcss_disp_ret
wcss_disp_kw_bw:
    mov     w0, #20
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    b       wcss_disp_ret
wcss_disp_kw_border:
    mov     w0, #20
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    mov     w0, #21
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    mov     w0, #22
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    b       wcss_disp_ret
wcss_disp_kw_font:
    mov     w0, #2
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    mov     w0, #3
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    mov     w0, #4
    mov     w1, w22
    mov     w2, w19
    bl      wcss_add_keyword_decl
    b       wcss_disp_ret
wcss_disp_switch:
    cmp     w21, #0
    b.eq    wcss_disp_color
    cmp     w21, #1
    b.eq    wcss_disp_color
    cmp     w21, #21
    b.eq    wcss_disp_color
    cmp     w21, #2
    b.eq    wcss_disp_fsize
    cmp     w21, #3
    b.eq    wcss_disp_weight
    cmp     w21, #4
    b.eq    wcss_disp_fstyle
    cmp     w21, #5
    b.eq    wcss_disp_align
    cmp     w21, #6
    b.eq    wcss_disp_display
    cmp     w21, #7
    b.eq    wcss_disp_vis
    cmp     w21, #22
    b.eq    wcss_disp_bstyle
    cmp     w21, #23
    b.eq    wcss_disp_decor
    cmp     w21, #24
    b.eq    wcss_disp_lheight
    cmp     w21, #32
    b.eq    wcss_disp_margin
    cmp     w21, #33
    b.eq    wcss_disp_padding
    cmp     w21, #34
    b.eq    wcss_disp_background
    cmp     w21, #35
    b.eq    wcss_disp_border
    cmp     w21, #36
    b.eq    wcss_disp_bwidth
    cmp     w21, #37
    b.eq    wcss_disp_font
    cmp     w21, #8
    b.lt    wcss_disp_unsupported
    cmp     w21, #20
    b.gt    wcss_disp_unsupported
    // comprimentos simples 8..20 (20 tratado em bwidth)
    cmp     w21, #20
    b.eq    wcss_disp_bwidth
    mov     w3, #0                  // flags
    cmp     w21, #11
    b.gt    1f
    mov     w3, #2                  // margens: auto -3
    b       2f
1:  cmp     w21, #16
    b.eq    3f
    cmp     w21, #17
    b.eq    3f
    cmp     w21, #18
    b.ne    4f
    mov     w3, #8                  // min-width auto=0
    b       2f
4:  cmp     w21, #19
    b.ne    2f
    mov     w3, #4                  // max-width none
    b       2f
3:  mov     w3, #1                  // width/height auto
2:  mov     w0, w21
    adrp    x1, wcss_value_buf
    add     x1, x1, :lo12:wcss_value_buf
    mov     w2, w19
    bl      wcss_add_length_decl
    cbz     w0, wcss_disp_unsupported
    b       wcss_disp_ret
wcss_disp_color:
    mov     w0, w21
    adrp    x1, wcss_value_buf
    add     x1, x1, :lo12:wcss_value_buf
    mov     w2, w19
    bl      wcss_add_color_decl
    cbz     w0, wcss_disp_unsupported
    b       wcss_disp_ret
wcss_disp_fsize:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    adrp    x1, wcss_fsize_names
    add     x1, x1, :lo12:wcss_fsize_names
    bl      wcss_enum_lookup        // px ou -1 smaller -2 larger
    cbz     w1, 1f
    mov     w3, w0
    mov     w0, #2
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
1:  mov     w0, #2
    adrp    x1, wcss_value_buf
    add     x1, x1, :lo12:wcss_value_buf
    mov     w2, w19
    mov     w3, #0
    bl      wcss_add_length_decl
    cbz     w0, wcss_disp_unsupported
    b       wcss_disp_ret
wcss_disp_weight:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    adrp    x1, wcss_weight_names
    add     x1, x1, :lo12:wcss_weight_names
    bl      wcss_enum_lookup
    cbnz     w1, 1f
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_strlen
    adrp    x1, wcss_value_buf
    add     x1, x1, :lo12:wcss_value_buf
    add     x1, x1, w0, uxtw
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_parse_number
    cbz     w1, wcss_disp_unsupported
    mov     w1, #1000
    sdiv    w0, w0, w1
    cmp     w0, #1
    b.lt    wcss_disp_unsupported
    cmp     w0, #1000
    b.le    1f
    mov     w0, #1000
1:  mov     w3, w0
    mov     w0, #3
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
wcss_disp_fstyle:
    adrp    x1, wcss_fstyle_names
    add     x1, x1, :lo12:wcss_fstyle_names
    b       wcss_disp_enum
wcss_disp_align:
    adrp    x1, wcss_align_names
    add     x1, x1, :lo12:wcss_align_names
    b       wcss_disp_enum
wcss_disp_display:
    adrp    x1, wcss_display_names
    add     x1, x1, :lo12:wcss_display_names
    b       wcss_disp_enum
wcss_disp_vis:
    adrp    x1, wcss_vis_names
    add     x1, x1, :lo12:wcss_vis_names
    b       wcss_disp_enum
wcss_disp_bstyle:
    adrp    x1, wcss_bstyle_names
    add     x1, x1, :lo12:wcss_bstyle_names
wcss_disp_enum:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_enum_lookup
    cbz     w1, wcss_disp_unsupported
    mov     w3, w0
    mov     w0, w21
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
wcss_disp_decor:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_split_tokens
    mov     w22, #0                 // bits
    mov     w23, #0                 // i
    mov     w24, #0                 // viu none
1:  adrp    x0, wcss_ntokens
    add     x0, x0, :lo12:wcss_ntokens
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    5f
    mov     w0, w23
    bl      wcss_token
    mov     x20, x0
    adrp    x1, wcss_str_underline
    add     x1, x1, :lo12:wcss_str_underline
    bl      wcss_word_eq_ci
    cbz     w0, 2f
    orr     w22, w22, #1
    b       4f
2:  mov     x0, x20
    adrp    x1, wcss_str_linethrough
    add     x1, x1, :lo12:wcss_str_linethrough
    bl      wcss_word_eq_ci
    cbz     w0, 3f
    orr     w22, w22, #2
    b       4f
3:  mov     x0, x20
    adrp    x1, wcss_str_overline
    add     x1, x1, :lo12:wcss_str_overline
    bl      wcss_word_eq_ci
    cbz     w0, 6f
    orr     w22, w22, #4
    b       4f
6:  mov     x0, x20
    adrp    x1, wcss_str_none
    add     x1, x1, :lo12:wcss_str_none
    bl      wcss_word_eq_ci
    cbz     w0, 7f
    mov     w24, #1
    b       4f
7:  bl      wcss_unsupported
4:  add     w23, w23, #1
    b       1b
5:  cbnz    w22, 8f
    cbz     w24, wcss_disp_unsupported
8:  mov     w3, w22
    mov     w0, #23
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
wcss_disp_lheight:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    adrp    x1, wcss_str_normal
    add     x1, x1, :lo12:wcss_str_normal
    bl      wcss_word_eq_ci
    cbz     w0, 1f
    mov     w3, #-1
    mov     w0, #24
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
1:  // numero puro (multiplicador) ou comprimento
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_strlen
    adrp    x1, wcss_value_buf
    add     x1, x1, :lo12:wcss_value_buf
    add     x1, x1, w0, uxtw
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_parse_number
    cbz     w1, 2f
    ldrb    w1, [x2]                // resto apos numero
    cbnz    w1, 2f
    mov     w3, w0                  // milesimos
    mov     w0, #24
    mov     w1, #WCSS_K_NUMBER
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
2:  mov     w0, #24
    adrp    x1, wcss_value_buf
    add     x1, x1, :lo12:wcss_value_buf
    mov     w2, w19
    mov     w3, #0
    bl      wcss_add_length_decl
    cbz     w0, wcss_disp_unsupported
    b       wcss_disp_ret
wcss_disp_margin:
    mov     w22, #8                 // primeira prop
    mov     w23, #2                 // flags auto margem
    b       wcss_disp_box
wcss_disp_padding:
    mov     w22, #12
    mov     w23, #0
wcss_disp_box:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_split_tokens
    cbz     w0, wcss_disp_unsupported
    cmp     w0, #4
    b.gt    wcss_disp_unsupported
    mov     w24, w0                 // n tokens
    // analisar cada token p/ wcss_box_tmp[i]=(tipo,unid,valor)
    mov     w20, #0
1:  cmp     w20, w24
    b.ge    6f
    mov     w0, w20
    bl      wcss_token
    mov     x21, x0
    adrp    x1, wcss_str_auto
    add     x1, x1, :lo12:wcss_str_auto
    bl      wcss_word_eq_ci
    cbz     w0, 2f
    tbz     w23, #1, wcss_disp_unsupported
    adrp    x0, wcss_box_tmp
    add     x0, x0, :lo12:wcss_box_tmp
    mov     w1, #12
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     w1, #WCSS_K_AUTO
    str     w1, [x0]
    str     wzr, [x0, #4]
    mov     w1, #-3
    str     w1, [x0, #8]
    b       5f
2:  mov     x0, x21
    bl      wcss_parse_length_val
    cbz     w2, wcss_disp_unsupported
    adrp    x3, wcss_box_tmp
    add     x3, x3, :lo12:wcss_box_tmp
    mov     w4, #12
    mul     w4, w20, w4
    add     x3, x3, w4, uxtw
    mov     w4, #WCSS_K_LENGTH
    str     w4, [x3]
    str     w1, [x3, #4]
    str     w0, [x3, #8]
5:  add     w20, w20, #1
    b       1b
6:  // expandir t r b l: indices por n
    mov     w20, #0                 // lado
7:  cmp     w20, #4
    b.ge    wcss_disp_ret
    // indice do token p/ este lado
    cmp     w24, #1
    b.eq    8f
    cmp     w24, #2
    b.eq    9f
    cmp     w24, #3
    b.eq    10f
    mov     w21, w20                // 4: lado
    b       11f
8:  mov     w21, #0
    b       11f
9:  and     w21, w20, #1            // 2: t/b=0 r/l=1
    b       11f
10: cmp     w20, #3
    b.ne    12f
    mov     w21, #1                 // 3: l = r
    b       11f
12: mov     w21, w20
11: adrp    x0, wcss_box_tmp
    add     x0, x0, :lo12:wcss_box_tmp
    mov     w1, #12
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    ldr     w1, [x0]                // tipo
    ldr     w2, [x0, #4]            // unidade
    ldr     w3, [x0, #8]            // valor
    add     w0, w22, w20            // prop
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    add     w20, w20, #1
    b       7b
wcss_disp_background:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_split_tokens
    cbz     w0, wcss_disp_unsupported
    mov     w22, #0                 // cor encontrada?
    mov     w23, #0                 // i
    mov     w24, #0                 // cor
1:  adrp    x0, wcss_ntokens
    add     x0, x0, :lo12:wcss_ntokens
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    6f
    mov     w0, w23
    bl      wcss_token
    mov     x20, x0
    adrp    x1, wcss_str_url
    add     x1, x1, :lo12:wcss_str_url
    bl      wcss_word_eq_ci
    cbnz    w0, 5f
    mov     x0, x20
    adrp    x1, wcss_str_gradient
    add     x1, x1, :lo12:wcss_str_gradient
    bl      wcss_word_eq_ci
    cbnz    w0, 5f
    mov     x0, x20
    adrp    x1, wcss_str_lgradient
    add     x1, x1, :lo12:wcss_str_lgradient
    bl      wcss_word_eq_ci
    cbnz    w0, 5f
    mov     x0, x20
    adrp    x1, wcss_str_rgradient
    add     x1, x1, :lo12:wcss_str_rgradient
    bl      wcss_word_eq_ci
    cbnz    w0, 5f
    mov     x0, x20
    bl      wcss_parse_color
    cbz     w1, 4f
    mov     w24, w0
    mov     w22, #1
    b       4f
5:  bl      wcss_unsupported         // imagem/gradiente: nao fingido
4:  add     w23, w23, #1
    b       1b
6:  // atalho repoe o fundo: sem cor = transparente
    mov     w0, #1
    mov     w1, #WCSS_K_COLOR
    mov     w2, #0
    mov     w3, #0
    mov     w4, w24
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
wcss_disp_bwidth:
    // border-width: uniforme = primeiro token
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_split_tokens
    cbz     w0, wcss_disp_unsupported
    mov     w0, #0
    bl      wcss_token
    mov     x20, x0
    adrp    x1, wcss_bwidth_names
    add     x1, x1, :lo12:wcss_bwidth_names
    bl      wcss_enum_lookup
    cbz     w1, 1f
    mov     w3, w0
    mov     w0, #20
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
1:  mov     w0, #20
    mov     x1, x20
    mov     w2, w19
    mov     w3, #0
    bl      wcss_add_length_decl
    cbz     w0, wcss_disp_unsupported
    b       wcss_disp_ret
wcss_disp_border:
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_split_tokens
    cbz     w0, wcss_disp_unsupported
    // omissoes do atalho: largura medium(3), estilo none(0),
    // cor initial (keyword) - guardadas em wcss_border_tmp
    adrp    x0, wcss_border_tmp
    add     x0, x0, :lo12:wcss_border_tmp
    mov     w1, #WCSS_K_ENUM
    str     w1, [x0]                // tipo largura
    str     wzr, [x0, #4]           // unidade
    mov     w1, #3
    str     w1, [x0, #8]            // valor largura
    str     wzr, [x0, #12]          // estilo
    mov     w1, #WCSS_K_KEYWORD
    str     w1, [x0, #16]           // tipo cor
    mov     w1, #2
    str     w1, [x0, #20]           // initial
    str     wzr, [x0, #24]          // cor
    mov     w22, #0                 // reconheceu algo?
    mov     w23, #0                 // i
1:  adrp    x0, wcss_ntokens
    add     x0, x0, :lo12:wcss_ntokens
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    9f
    mov     w0, w23
    bl      wcss_token
    mov     x20, x0
    adrp    x1, wcss_bstyle_names
    add     x1, x1, :lo12:wcss_bstyle_names
    bl      wcss_enum_lookup
    cbz     w1, 2f
    adrp    x1, wcss_border_tmp
    add     x1, x1, :lo12:wcss_border_tmp
    str     w0, [x1, #12]
    mov     w22, #1
    b       8f
2:  mov     x0, x20
    adrp    x1, wcss_bwidth_names
    add     x1, x1, :lo12:wcss_bwidth_names
    bl      wcss_enum_lookup
    cbz     w1, 3f
    adrp    x1, wcss_border_tmp
    add     x1, x1, :lo12:wcss_border_tmp
    mov     w2, #WCSS_K_ENUM
    str     w2, [x1]
    str     wzr, [x1, #4]
    str     w0, [x1, #8]
    mov     w22, #1
    b       8f
3:  mov     x0, x20
    bl      wcss_parse_length_val
    cbz     w2, 4f
    adrp    x3, wcss_border_tmp
    add     x3, x3, :lo12:wcss_border_tmp
    mov     w4, #WCSS_K_LENGTH
    str     w4, [x3]
    str     w1, [x3, #4]
    str     w0, [x3, #8]
    mov     w22, #1
    b       8f
4:  mov     x0, x20
    bl      wcss_parse_color
    cbz     w1, 5f
    adrp    x1, wcss_border_tmp
    add     x1, x1, :lo12:wcss_border_tmp
    mov     w2, #WCSS_K_COLOR
    str     w2, [x1, #16]
    str     wzr, [x1, #20]
    str     w0, [x1, #24]
    mov     w22, #1
    b       8f
5:  bl      wcss_unsupported
8:  add     w23, w23, #1
    b       1b
9:  cbz     w22, wcss_disp_unsupported
    adrp    x20, wcss_border_tmp
    add     x20, x20, :lo12:wcss_border_tmp
    mov     w0, #20                 // border-width
    ldr     w1, [x20]
    ldr     w2, [x20, #4]
    ldr     w3, [x20, #8]
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    mov     w0, #22                 // border-style
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    ldr     w3, [x20, #12]
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    mov     w0, #21                 // border-color
    ldr     w1, [x20, #16]
    mov     w2, #0
    ldr     w3, [x20, #20]
    ldr     w4, [x20, #24]
    mov     w5, w19
    bl      wcss_add_decl
    b       wcss_disp_ret
wcss_disp_font:
    // font: [italic] [bold] tamanho[/linha] familia...
    adrp    x0, wcss_value_buf
    add     x0, x0, :lo12:wcss_value_buf
    bl      wcss_split_tokens
    cbz     w0, wcss_disp_unsupported
    mov     w22, #0                 // viu tamanho?
    mov     w23, #0                 // i
1:  adrp    x0, wcss_ntokens
    add     x0, x0, :lo12:wcss_ntokens
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    9f
    mov     w0, w23
    bl      wcss_token
    mov     x20, x0
    adrp    x1, wcss_fstyle_names
    add     x1, x1, :lo12:wcss_fstyle_names
    bl      wcss_enum_lookup
    cbz     w1, 2f
    cbnz    w22, 8f                 // depois do tamanho = familia
    mov     w3, w0
    mov     w0, #4
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       8f
2:  mov     x0, x20
    adrp    x1, wcss_weight_names
    add     x1, x1, :lo12:wcss_weight_names
    bl      wcss_enum_lookup
    cbz     w1, 3f
    cbnz    w22, 8f
    mov     w3, w0
    mov     w0, #3
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       8f
3:  cbnz    w22, 8f                 // familia: ignorada
    mov     x0, x20
    adrp    x1, wcss_fsize_names
    add     x1, x1, :lo12:wcss_fsize_names
    bl      wcss_enum_lookup
    cbz     w1, 4f
    mov     w3, w0
    mov     w0, #2
    mov     w1, #WCSS_K_ENUM
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    mov     w22, #1
    b       8f
4:  mov     x0, x20
    bl      wcss_parse_length_val
    cbz     w2, 8f
    mov     w3, w0
    mov     w2, w1
    mov     w0, #2
    mov     w1, #WCSS_K_LENGTH
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    mov     w22, #1
    // line-height apos '/' no mesmo token?
    mov     x0, x20
5:  ldrb    w1, [x0]                // w1, nao w0: x0 e o ptr
    cbz     w1, 8f
    add     x0, x0, #1
    cmp     w1, #'/'
    b.ne    5b
    mov     x21, x0                 // apos '/'
    bl      wcss_strlen
    add     x1, x21, w0, uxtw
    mov     x0, x21
    bl      wcss_parse_number
    cbz     w1, 8f
    ldrb    w1, [x2]
    cbnz    w1, 6f
    mov     w3, w0
    mov     w0, #24
    mov     w1, #WCSS_K_NUMBER
    mov     w2, #0
    mov     w4, #0
    mov     w5, w19
    bl      wcss_add_decl
    b       8f
6:  mov     w0, #24
    mov     x1, x21
    mov     w2, w19
    mov     w3, #0
    bl      wcss_add_length_decl
8:  add     w23, w23, #1
    b       1b
9:  cbz     w22, wcss_disp_unsupported
    bl      wcss_unsupported         // familia nao guardada
    b       wcss_disp_ret
wcss_disp_unsupported:
    bl      wcss_unsupported
wcss_disp_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- bloco de declaracoes ----------
// wcss_parse_decl_block: x0=ptr x1=fim w2=1 inline (para no
// fim) / 0 folha (para e consome '}') -> x0=novo ptr.
// Declaracoes vao p/ wcss_tmp_decls (chamador poe ndecl/max).
wcss_parse_decl_block:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // ptr
    mov     x20, x1                 // fim
    mov     w21, w2                 // inline?
wcss_decl_loop:
    mov     x0, x19
    mov     x1, x20
    bl      wcss_skip_ws
    mov     x19, x0
    cmp     x19, x20
    b.ge    wcss_decl_done
    ldrb    w0, [x19]
    cbz     w0, wcss_decl_done
    cmp     w0, #';'
    b.ne    1f
    add     x19, x19, #1
    b       wcss_decl_loop
1:  cmp     w0, #'}'
    b.ne    2f
    cbnz    w21, wcss_decl_done     // inline: '}' estranho, para
    add     x19, x19, #1
    b       wcss_decl_done
2:  // nome da propriedade
    adrp    x0, wcss_name_buf
    add     x0, x0, :lo12:wcss_name_buf
    mov     w1, #40
    mov     x2, x19
    mov     x3, x20
    mov     w4, #1
    bl      wcss_copy_ident
    mov     x19, x0
    cbz     w1, wcss_decl_recover
    mov     x0, x19
    mov     x1, x20
    bl      wcss_skip_ws
    mov     x19, x0
    cmp     x19, x20
    b.ge    wcss_decl_done
    ldrb    w0, [x19]
    cmp     w0, #':'
    b.ne    wcss_decl_recover
    add     x19, x19, #1
    // valor: ate ';' ou '}' fora de ()/aspas; comentarios->espaco
    adrp    x22, wcss_value_buf
    add     x22, x22, :lo12:wcss_value_buf
    mov     w23, #0                 // copiados
    mov     w24, #0                 // profundidade ()
    str     wzr, [sp, #56]          // aspas
wcss_decl_val:
    cmp     x19, x20
    b.ge    wcss_decl_val_done
    ldrb    w0, [x19]
    cbz     w0, wcss_decl_val_done
    ldr     w1, [sp, #56]
    cbnz    w1, 3f
    cmp     w0, #'"'
    b.eq    4f
    cmp     w0, #39
    b.ne    5f
4:  str     w0, [sp, #56]
    b       10f
3:  cmp     w0, w1
    b.ne    10f
    str     wzr, [sp, #56]
    b       10f
5:  cmp     w0, #'('
    b.ne    6f
    add     w24, w24, #1
    b       10f
6:  cmp     w0, #')'
    b.ne    7f
    cbz     w24, 10f
    sub     w24, w24, #1
    b       10f
7:  cbnz    w24, 10f
    cmp     w0, #';'
    b.eq    wcss_decl_val_done
    cmp     w0, #'}'
    b.eq    wcss_decl_val_done
    cmp     w0, #'/'
    b.ne    10f
    add     x1, x19, #1
    cmp     x1, x20
    b.ge    10f
    ldrb    w1, [x1]
    cmp     w1, #'*'
    b.ne    10f
    // comentario dentro do valor: salta, deixa 1 espaco
    mov     x0, x19
    mov     x1, x20
    bl      wcss_skip_ws
    mov     x19, x0
    mov     w0, #' '
    cmp     w23, #159
    b.ge    wcss_decl_val
    strb    w0, [x22, x23]
    add     w23, w23, #1
    b       wcss_decl_val
10: cmp     w23, #159
    b.ge    11f
    strb    w0, [x22, x23]
    add     w23, w23, #1
11: add     x19, x19, #1
    b       wcss_decl_val
wcss_decl_val_done:
    // aparar espacos finais e inicio (desloca se preciso)
    strb    wzr, [x22, x23]
1:  cbz     w23, 2f
    sub     w0, w23, #1
    ldrb    w1, [x22, x0]
    cmp     w1, #' '
    b.eq    3f
    cmp     w1, #9
    b.ne    2f
3:  mov     w23, w0
    strb    wzr, [x22, x23]
    b       1b
2:  // !important no fim?
    mov     w24, #0                 // important
    mov     w0, #0                  // i
    mov     w1, #-1                 // ultimo '!'
4:  cmp     w0, w23
    b.ge    5f
    ldrb    w2, [x22, x0]
    cmp     w2, #'!'
    b.ne    6f
    mov     w1, w0
6:  add     w0, w0, #1
    b       4b
5:  cmp     w1, #0
    b.lt    9f
    add     x0, x22, w1, uxtw
    add     x0, x0, #1
7:  ldrb    w2, [x0]                // espacos apos '!'
    cmp     w2, #' '
    b.ne    8f
    add     x0, x0, #1
    b       7b
8:  adrp    x3, wcss_str_important
    add     x3, x3, :lo12:wcss_str_important
    str     w1, [sp, #56]
    mov     x1, x3
    bl      wcss_word_eq_ci
    ldr     w1, [sp, #56]
    cbz     w0, 9f
    mov     w24, #1
    mov     w23, w1                 // trunca no '!'
    strb    wzr, [x22, x23]
    // aparar espacos antes do '!'
10: cbz     w23, 9f
    sub     w0, w23, #1
    ldrb    w2, [x22, x0]
    cmp     w2, #' '
    b.ne    9f
    mov     w23, w0
    strb    wzr, [x22, x23]
    b       10b
9:  // consumir ';' se presente
    cmp     x19, x20
    b.ge    11f
    ldrb    w0, [x19]
    cmp     w0, #';'
    b.ne    11f
    add     x19, x19, #1
11: mov     w0, w24
    bl      wcss_dispatch_decl
    b       wcss_decl_loop
wcss_decl_recover:
    adrp    x0, wcss_stat_errors
    add     x0, x0, :lo12:wcss_stat_errors
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
1:  cmp     x19, x20
    b.ge    wcss_decl_done
    ldrb    w0, [x19]
    cbz     w0, wcss_decl_done
    cmp     w0, #';'
    b.eq    2f
    cmp     w0, #'}'
    b.eq    wcss_decl_loop
    add     x19, x19, #1
    b       1b
2:  add     x19, x19, #1
    b       wcss_decl_loop
wcss_decl_done:
    mov     x0, x19
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- seletores ----------
// wcss_sel_ptr: w0=indice -> x0
wcss_sel_ptr:
    adrp    x1, wcss_tmp_sels
    add     x1, x1, :lo12:wcss_tmp_sels
    mov     w2, #WCSS_SEL_SIZE
    mul     w0, w0, w2
    add     x0, x1, w0, uxtw
    ret

// wcss_parse_selector_list: usa wcss_p/wcss_end.
// -> w0=n seletores guardados, w1=1 se achou '{' (consumido)
wcss_parse_selector_list:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // limpar seletores temporarios
    adrp    x0, wcss_tmp_sels
    add     x0, x0, :lo12:wcss_tmp_sels
    mov     w1, #(WCSS_MAX_SEL * WCSS_SEL_SIZE / 8)
1:  str     xzr, [x0], #8
    sub     w1, w1, #1
    cbnz    w1, 1b
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    ldr     x19, [x0]               // ptr
    adrp    x0, wcss_end
    add     x0, x0, :lo12:wcss_end
    ldr     x20, [x0]               // fim
    mov     w21, #0                 // seletor atual (indice real)
    mov     w25, #0                 // guardados
wcss_sel_start:
    mov     w22, #0                 // composto atual
    mov     w23, #0                 // combinador pendente
    // seletor de trabalho: min(w21, 7)
    mov     w0, w21
    cmp     w0, #WCSS_MAX_SEL
    b.lt    1f
    mov     w0, #(WCSS_MAX_SEL - 1)
1:  bl      wcss_sel_ptr
    mov     x24, x0                 // sel
    // limpar este seletor (pode ser reutilizado por excesso)
    mov     x0, x24
    mov     w1, #(WCSS_SEL_SIZE / 8)
2:  str     xzr, [x0], #8
    sub     w1, w1, #1
    cbnz    w1, 2b
    mov     w0, #1
    str     w0, [x24, #520]         // valid=1
wcss_compound_start:
    mov     x0, x19
    mov     x1, x20
    bl      wcss_skip_ws
    mov     x19, x0
    // composto de trabalho: min(w22,3)
    mov     w0, w22
    cmp     w0, #WCSS_MAX_COMPOUND
    b.lt    1f
    mov     w0, #(WCSS_MAX_COMPOUND - 1)
    str     wzr, [x24, #520]        // compostos a mais: invalido
1:  mov     w1, #WCSS_COMPOUND_SIZE
    mul     w0, w0, w1
    add     x26, x24, w0, uxtw      // composto
    strb    w23, [x26, #120]        // combinador
    mov     w23, #0
    cmp     x19, x20
    b.ge    wcss_sel_eof
    ldrb    w0, [x19]
    cmp     w0, #'*'
    b.ne    2f
    add     x19, x19, #1
    mov     w0, #'*'
    strb    w0, [x26]
    strb    wzr, [x26, #1]
    b       wcss_compound_rest
2:  // tag? comeca por letra/_/-/>=128
    bl      wcss_is_ident
    cbz     w0, wcss_compound_rest
    ldrb    w0, [x19]
    cmp     w0, #'0'
    b.lt    3f
    cmp     w0, #'9'
    b.le    wcss_compound_rest      // digito: nao e tag
3:  mov     x0, x26                 // tag em +0 (max 20)
    mov     w1, #20
    mov     x2, x19
    mov     x3, x20
    mov     w4, #1
    bl      wcss_copy_ident
    mov     x19, x0
    // especificidade: +1 tag
    ldr     w0, [x24, #516]
    add     w0, w0, #1
    str     w0, [x24, #516]
wcss_compound_rest:
    cmp     x19, x20
    b.ge    wcss_compound_done
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.eq    wcss_compound_class
    cmp     w0, #'#'
    b.eq    wcss_compound_id
    cmp     w0, #':'
    b.eq    wcss_compound_bad
    cmp     w0, #'['
    b.eq    wcss_compound_bad
    cmp     w0, #'+'
    b.eq    wcss_compound_bad
    cmp     w0, #'~'
    b.eq    wcss_compound_bad
    b       wcss_compound_done
wcss_compound_class:
    add     x19, x19, #1
    ldrb    w0, [x26, #121]         // nclass
    cmp     w0, #3
    b.ge    1f
    mov     w1, #24
    mul     w1, w0, w1
    add     x0, x26, #48
    add     x0, x0, w1, uxtw
    mov     w1, #24
    mov     x2, x19
    mov     x3, x20
    mov     w4, #0                  // classe com caixa
    bl      wcss_copy_ident
    mov     x19, x0
    cbz     w1, wcss_compound_bad2
    ldrb    w0, [x26, #121]
    add     w0, w0, #1
    strb    w0, [x26, #121]
    ldr     w0, [x24, #516]
    add     w0, w0, #256            // +1 classe
    str     w0, [x24, #516]
    b       wcss_compound_rest
1:  // classes a mais: invalido (nao alargar o casamento)
    str     wzr, [x24, #520]
    adrp    x0, wcss_scratch_buf
    add     x0, x0, :lo12:wcss_scratch_buf
    mov     w1, #64
    mov     x2, x19
    mov     x3, x20
    mov     w4, #0
    bl      wcss_copy_ident
    mov     x19, x0
    b       wcss_compound_rest
wcss_compound_id:
    add     x19, x19, #1
    ldrb    w0, [x26, #122]         // has_id
    cbz     w0, 1f
    str     wzr, [x24, #520]        // dois ids: invalido
1:  add     x0, x26, #20            // id em +20 (max 28)
    mov     w1, #28
    mov     x2, x19
    mov     x3, x20
    mov     w4, #0
    bl      wcss_copy_ident
    mov     x19, x0
    cbz     w1, wcss_compound_bad2
    mov     w0, #1
    strb    w0, [x26, #122]
    ldr     w0, [x24, #516]
    movz    w1, #0
    movk    w1, #1, lsl #16
    add     w0, w0, w1              // +1 id
    str     w0, [x24, #516]
    b       wcss_compound_rest
wcss_compound_bad:
    // pseudo/atributo/irmao: seletor nao suportado
    str     wzr, [x24, #520]
    bl      wcss_unsupported
wcss_compound_bad2:
    str     wzr, [x24, #520]
    // saltar ate separador (respeita () e [])
    mov     w0, #0                  // profundidade
1:  cmp     x19, x20
    b.ge    wcss_compound_done
    ldrb    w1, [x19]
    cmp     w1, #'('
    b.eq    2f
    cmp     w1, #'['
    b.eq    2f
    cmp     w1, #')'
    b.eq    3f
    cmp     w1, #']'
    b.eq    3f
    cbnz    w0, 4f
    cmp     w1, #' '
    b.eq    wcss_compound_done
    cmp     w1, #9
    b.eq    wcss_compound_done
    cmp     w1, #10
    b.eq    wcss_compound_done
    cmp     w1, #','
    b.eq    wcss_compound_done
    cmp     w1, #'{'
    b.eq    wcss_compound_done
    cmp     w1, #'>'
    b.eq    wcss_compound_done
    cmp     w1, #'}'
    b.eq    wcss_compound_done
    b       4f
2:  add     w0, w0, #1
    b       4f
3:  cbz     w0, 4f
    sub     w0, w0, #1
4:  add     x19, x19, #1
    b       1b
wcss_compound_done:
    // composto vazio?
    ldrb    w0, [x26]
    cbnz    w0, 1f
    ldrb    w0, [x26, #121]
    cbnz    w0, 1f
    ldrb    w0, [x26, #122]
    cbnz    w0, 1f
    str     wzr, [x24, #520]
1:  add     w22, w22, #1
    // o que segue: espacos? ','? '{'? '>'? outro composto?
    mov     x0, x19
    mov     x1, x20
    bl      wcss_skip_ws
    cmp     x0, x19
    cset    w1, ne                  // houve espaco/comentario
    mov     x19, x0
    cmp     x19, x20
    b.ge    wcss_sel_eof
    ldrb    w0, [x19]
    cmp     w0, #','
    b.eq    wcss_sel_comma
    cmp     w0, #'{'
    b.eq    wcss_sel_brace
    cmp     w0, #'>'
    b.eq    wcss_sel_child
    cmp     w0, #'}'
    b.eq    wcss_sel_eof
    cbz     w1, 2f                  // colado e estranho: invalido
    mov     w23, #0                 // descendente
    b       wcss_compound_start
2:  str     wzr, [x24, #520]
    add     x19, x19, #1
    b       wcss_compound_start
wcss_sel_child:
    add     x19, x19, #1
    mov     w23, #1
    b       wcss_compound_start
wcss_sel_comma:
    add     x19, x19, #1
    // fechar seletor
    mov     w0, w22
    cmp     w0, #WCSS_MAX_COMPOUND
    b.le    1f
    mov     w0, #WCSS_MAX_COMPOUND
1:  str     w0, [x24, #512]         // ncomp
    cmp     w21, #WCSS_MAX_SEL
    b.ge    2f
    add     w25, w25, #1
    b       3f
2:  adrp    x0, wcss_stat_dropped
    add     x0, x0, :lo12:wcss_stat_dropped
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
3:  add     w21, w21, #1
    b       wcss_sel_start
wcss_sel_brace:
    add     x19, x19, #1
    mov     w0, w22
    cmp     w0, #WCSS_MAX_COMPOUND
    b.le    1f
    mov     w0, #WCSS_MAX_COMPOUND
1:  str     w0, [x24, #512]
    cmp     w21, #WCSS_MAX_SEL
    b.ge    2f
    add     w25, w25, #1
    b       3f
2:  adrp    x0, wcss_stat_dropped
    add     x0, x0, :lo12:wcss_stat_dropped
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
3:  adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    str     x19, [x0]
    mov     w0, w25
    mov     w1, #1
    b       wcss_sel_ret
wcss_sel_eof:
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    str     x19, [x0]
    mov     w0, #0
    mov     w1, #0
wcss_sel_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// wcss_skip_at_rule: wcss_p esta apos '@nome'; salta ate ';'
// ou bloco {...} equilibrado. Atualiza wcss_p.
wcss_skip_at_rule:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    ldr     x19, [x0]
    adrp    x0, wcss_end
    add     x0, x0, :lo12:wcss_end
    ldr     x20, [x0]
    mov     w2, #0                  // profundidade {}
    mov     w3, #0                  // aspas
1:  cmp     x19, x20
    b.ge    9f
    ldrb    w0, [x19]
    cbz     w0, 9f
    cbnz    w3, 2f
    cmp     w0, #'"'
    b.eq    3f
    cmp     w0, #39
    b.ne    4f
3:  mov     w3, w0
    b       8f
2:  cmp     w0, w3
    b.ne    8f
    mov     w3, #0
    b       8f
4:  cmp     w0, #'/'
    b.ne    5f
    add     x1, x19, #1
    cmp     x1, x20
    b.ge    8f
    ldrb    w1, [x1]
    cmp     w1, #'*'
    b.ne    8f
    mov     x0, x19
    mov     x1, x20
    bl      wcss_skip_ws
    mov     x19, x0
    b       1b
5:  cmp     w0, #'{'
    b.ne    6f
    add     w2, w2, #1
    b       8f
6:  cmp     w0, #'}'
    b.ne    7f
    cbz     w2, 9f                  // '}' de fora: nao consumir
    sub     w2, w2, #1
    add     x19, x19, #1
    cbz     w2, 9f
    b       1b
7:  cmp     w0, #';'
    b.ne    8f
    cbnz    w2, 8f
    add     x19, x19, #1
    b       9f
8:  add     x19, x19, #1
    b       1b
9:  adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    str     x19, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- folha de estilo ----------
// wcss_reset
wcss_reset:
    adrp    x0, wcss_nrules
    add     x0, x0, :lo12:wcss_nrules
    str     wzr, [x0]
    adrp    x0, wcss_seq
    add     x0, x0, :lo12:wcss_seq
    str     wzr, [x0]
    adrp    x0, wcss_stat_decls
    add     x0, x0, :lo12:wcss_stat_decls
    str     wzr, [x0]
    adrp    x0, wcss_stat_unsupported
    add     x0, x0, :lo12:wcss_stat_unsupported
    str     wzr, [x0]
    adrp    x0, wcss_stat_at
    add     x0, x0, :lo12:wcss_stat_at
    str     wzr, [x0]
    adrp    x0, wcss_stat_dropped
    add     x0, x0, :lo12:wcss_stat_dropped
    str     wzr, [x0]
    adrp    x0, wcss_stat_errors
    add     x0, x0, :lo12:wcss_stat_errors
    str     wzr, [x0]
    ret

// wcss_rule_count -> w0
wcss_rule_count:
    adrp    x0, wcss_nrules
    add     x0, x0, :lo12:wcss_nrules
    ldr     w0, [x0]
    ret

// wcss_stats: x0=out 6 words
wcss_stats:
    adrp    x1, wcss_nrules
    add     x1, x1, :lo12:wcss_nrules
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, wcss_stat_decls
    add     x1, x1, :lo12:wcss_stat_decls
    ldr     w1, [x1]
    str     w1, [x0, #4]
    adrp    x1, wcss_stat_unsupported
    add     x1, x1, :lo12:wcss_stat_unsupported
    ldr     w1, [x1]
    str     w1, [x0, #8]
    adrp    x1, wcss_stat_at
    add     x1, x1, :lo12:wcss_stat_at
    ldr     w1, [x1]
    str     w1, [x0, #12]
    adrp    x1, wcss_stat_dropped
    add     x1, x1, :lo12:wcss_stat_dropped
    ldr     w1, [x1]
    str     w1, [x0, #16]
    adrp    x1, wcss_stat_errors
    add     x1, x1, :lo12:wcss_stat_errors
    ldr     w1, [x1]
    str     w1, [x0, #20]
    ret

// wcss_parse_stylesheet: x0=css x1=len(0=strlen)
// -> w0=regras acrescentadas
wcss_parse_stylesheet:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    cbz     x0, wcss_sheet_zero
    mov     x19, x0
    cbnz    x1, 1f
    bl      wcss_strlen
    mov     x1, x0
1:  add     x20, x19, x1            // fim
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    str     x19, [x0]
    adrp    x0, wcss_end
    add     x0, x0, :lo12:wcss_end
    str     x20, [x0]
    mov     w21, #0                 // acrescentadas
wcss_sheet_loop:
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    ldr     x19, [x0]
    mov     x0, x19
    mov     x1, x20
    bl      wcss_skip_ws
    mov     x19, x0
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    str     x19, [x0]
    cmp     x19, x20
    b.ge    wcss_sheet_done
    ldrb    w0, [x19]
    cbz     w0, wcss_sheet_done
    cmp     w0, #'}'
    b.ne    1f
    add     x19, x19, #1            // '}' solto: erro, continua
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    str     x19, [x0]
    adrp    x0, wcss_stat_errors
    add     x0, x0, :lo12:wcss_stat_errors
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       wcss_sheet_loop
1:  cmp     w0, #'@'
    b.ne    wcss_sheet_rule
    // regra @: nao suportada, saltar inteira
    add     x19, x19, #1
    adrp    x0, wcss_scratch_buf
    add     x0, x0, :lo12:wcss_scratch_buf
    mov     w1, #64
    mov     x2, x19
    mov     x3, x20
    mov     w4, #1
    bl      wcss_copy_ident
    adrp    x1, wcss_p
    add     x1, x1, :lo12:wcss_p
    str     x0, [x1]
    adrp    x0, wcss_stat_at
    add     x0, x0, :lo12:wcss_stat_at
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    bl      wcss_skip_at_rule
    b       wcss_sheet_loop
wcss_sheet_rule:
    bl      wcss_parse_selector_list
    cbz     w1, wcss_sheet_done     // sem '{': fim/lixo
    mov     w22, w0                 // n seletores
    adrp    x0, wcss_tmp_ndecl
    add     x0, x0, :lo12:wcss_tmp_ndecl
    str     wzr, [x0]
    adrp    x0, wcss_tmp_maxdecl
    add     x0, x0, :lo12:wcss_tmp_maxdecl
    mov     w1, #WCSS_MAX_DECLS
    str     w1, [x0]
    adrp    x0, wcss_p
    add     x0, x0, :lo12:wcss_p
    ldr     x0, [x0]
    mov     x1, x20
    mov     w2, #0
    bl      wcss_parse_decl_block
    adrp    x1, wcss_p
    add     x1, x1, :lo12:wcss_p
    str     x0, [x1]
    // uma regra por seletor valido
    mov     w23, #0                 // i
1:  cmp     w23, w22
    b.ge    wcss_sheet_loop
    mov     w0, w23
    bl      wcss_sel_ptr
    mov     x24, x0                 // sel
    ldr     w0, [x24, #520]
    cbnz    w0, 2f
    adrp    x0, wcss_stat_errors
    add     x0, x0, :lo12:wcss_stat_errors
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       5f
2:  adrp    x0, wcss_nrules
    add     x0, x0, :lo12:wcss_nrules
    ldr     w1, [x0]
    cmp     w1, #WCSS_MAX_RULES
    b.lt    3f
    adrp    x0, wcss_stat_dropped
    add     x0, x0, :lo12:wcss_stat_dropped
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    b       5f
3:  adrp    x2, wcss_rules
    add     x2, x2, :lo12:wcss_rules
    mov     w3, #WCSS_RULE_SIZE
    mul     w3, w1, w3
    add     x2, x2, w3, uxtw        // regra destino
    // copiar cabeca do seletor (528 bytes)
    mov     x0, x2
    mov     x1, x24
    mov     w3, #(WCSS_SEL_SIZE / 8)
4:  ldr     x4, [x1], #8
    str     x4, [x0], #8
    sub     w3, w3, #1
    cbnz    w3, 4b
    // ndecl + declaracoes
    adrp    x0, wcss_tmp_ndecl
    add     x0, x0, :lo12:wcss_tmp_ndecl
    ldr     w3, [x0]
    str     w3, [x2, #520]
    add     x0, x2, #WCSS_RULE_DECLS
    adrp    x1, wcss_tmp_decls
    add     x1, x1, :lo12:wcss_tmp_decls
    mov     w4, #16
    mul     w4, w3, w4
    cbz     w4, 6f
7:  ldrb    w5, [x1], #1
    strb    w5, [x0], #1
    sub     w4, w4, #1
    cbnz    w4, 7b
6:  adrp    x0, wcss_nrules
    add     x0, x0, :lo12:wcss_nrules
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    add     w21, w21, #1
5:  add     w23, w23, #1
    b       1b
wcss_sheet_done:
    mov     w0, w21
    b       wcss_sheet_ret
wcss_sheet_zero:
    mov     w0, #0
wcss_sheet_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- casamento de seletores ----------
// wcss_class_in_list: x0=classe asciz x1=lista asciz ou 0
// -> w0=1 se a classe esta na lista (com caixa)
wcss_class_in_list:
    cbz     x1, 9f
    mov     x2, x1                  // ptr lista
1:  ldrb    w3, [x2]                // saltar espacos
    cmp     w3, #' '
    b.eq    2f
    cmp     w3, #9
    b.ne    3f
2:  add     x2, x2, #1
    b       1b
3:  cbz     w3, 9f
    mov     x4, x2                  // inicio token
4:  ldrb    w3, [x2]
    cbz     w3, 5f
    cmp     w3, #' '
    b.eq    5f
    cmp     w3, #9
    b.eq    5f
    add     x2, x2, #1
    b       4b
5:  // comparar [x4,x2) com x0
    mov     x5, x0
    mov     x6, x4
6:  cmp     x6, x2
    b.ge    7f
    ldrb    w3, [x5]
    cbz     w3, 8f
    ldrb    w7, [x6]
    cmp     w3, w7
    b.ne    8f
    add     x5, x5, #1
    add     x6, x6, #1
    b       6b
7:  ldrb    w3, [x5]
    cbz     w3, 10f
8:  b       1b
10: mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// wcss_match_compound: x0=composto x1=elem -> w0=1 casa
wcss_match_compound:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    ldrb    w0, [x19]               // tag
    cbz     w0, 2f
    cmp     w0, #'*'
    b.eq    2f
    ldr     x1, [x20]               // elem.tag
    cbz     x1, wcss_mc_no
    mov     x0, x19
    bl      wcss_streq_ci
    cbz     w0, wcss_mc_no
2:  ldrb    w0, [x19, #122]         // has_id
    cbz     w0, 3f
    ldr     x1, [x20, #8]           // elem.id
    cbz     x1, wcss_mc_no
    add     x0, x19, #20
    bl      wcss_streq
    cbz     w0, wcss_mc_no
3:  ldrb    w21, [x19, #121]        // nclass
    mov     w22, #0
4:  cmp     w22, w21
    b.ge    wcss_mc_yes
    mov     w3, #24
    mul     w3, w22, w3
    add     x0, x19, #48
    add     x0, x0, w3, uxtw
    ldr     x1, [x20, #16]          // elem.class
    bl      wcss_class_in_list
    cbz     w0, wcss_mc_no
    add     w22, w22, #1
    b       4b
wcss_mc_yes:
    mov     w0, #1
    b       wcss_mc_ret
wcss_mc_no:
    mov     w0, #0
wcss_mc_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wcss_match_from: x0=regra w1=indice composto x2=elem
// x3=ancestrais w4=n_ancestrais -> w0=1 casa (recursivo)
wcss_match_from:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // regra
    mov     w20, w1                 // indice
    mov     x21, x2                 // elem
    mov     x22, x3                 // ancestrais
    mov     w23, w4                 // n ancestrais
    mov     w0, #WCSS_COMPOUND_SIZE
    mul     w0, w20, w0
    add     x24, x19, w0, uxtw      // composto
    mov     x0, x24
    mov     x1, x21
    bl      wcss_match_compound
    cbz     w0, wcss_mf_no
    cbz     w20, wcss_mf_yes
    ldrb    w0, [x24, #120]         // combinador
    cbnz    w0, wcss_mf_child
    // descendente: algum ancestral casa o resto
    sub     w24, w23, #1            // k
1:  cmp     w24, #0
    b.lt    wcss_mf_no
    mov     x0, x19
    sub     w1, w20, #1
    mov     w2, #32
    mul     w2, w24, w2
    add     x2, x22, w2, uxtw
    mov     x3, x22
    mov     w4, w24
    bl      wcss_match_from
    cbnz    w0, wcss_mf_yes
    sub     w24, w24, #1
    b       1b
wcss_mf_child:
    cbz     w23, wcss_mf_no
    mov     x0, x19
    sub     w1, w20, #1
    sub     w2, w23, #1
    mov     w3, #32
    mul     w3, w2, w3
    add     x2, x22, w3, uxtw
    mov     x3, x22
    sub     w4, w23, #1
    bl      wcss_match_from
    b       wcss_mf_ret
wcss_mf_yes:
    mov     w0, #1
    b       wcss_mf_ret
wcss_mf_no:
    mov     w0, #0
wcss_mf_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- cascata ----------
// wcss_clear_best
wcss_clear_best:
    adrp    x0, wcss_best_key
    add     x0, x0, :lo12:wcss_best_key
    mov     w1, #(WCSS_NPROP * 2)
1:  str     xzr, [x0], #8
    sub     w1, w1, #1
    cbnz    w1, 1b
    ret

// wcss_consider: x0=decl w1=inline w2=especificidade
// Chave: important<<62 | inline<<61 | espec<<32 | ordem
wcss_consider:
    ldrb    w3, [x0]                // prop
    cmp     w3, #WCSS_NPROP
    b.ge    9f
    ldrb    w4, [x0, #1]            // important
    lsl     x4, x4, #62
    lsl     x1, x1, #61
    orr     x4, x4, x1
    lsl     x2, x2, #32
    orr     x4, x4, x2
    ldr     w5, [x0, #12]           // ordem
    orr     x4, x4, x5
    adrp    x6, wcss_best_decl
    add     x6, x6, :lo12:wcss_best_decl
    ldr     x7, [x6, x3, lsl #3]
    cbz     x7, 1f
    adrp    x6, wcss_best_key
    add     x6, x6, :lo12:wcss_best_key
    ldr     x7, [x6, x3, lsl #3]
    cmp     x4, x7
    b.ls    9f                      // empate: fica o primeiro
1:  adrp    x6, wcss_best_key
    add     x6, x6, :lo12:wcss_best_key
    str     x4, [x6, x3, lsl #3]
    adrp    x6, wcss_best_decl
    add     x6, x6, :lo12:wcss_best_decl
    str     x0, [x6, x3, lsl #3]
9:  ret

// wcss_style_init: x0=out
wcss_style_init:
    mov     x1, x0
    mov     w2, #(WCSS_STYLE_SIZE / 8)
1:  str     xzr, [x1], #8
    sub     w2, w2, #1
    cbnz    w2, 1b
    adrp    x1, wcss_prop_default
    add     x1, x1, :lo12:wcss_prop_default
    mov     w2, #0
2:  cmp     w2, #WCSS_NPROP
    b.ge    3f
    ldr     w3, [x1, x2, lsl #2]
    add     x4, x0, #4
    str     w3, [x4, x2, lsl #2]
    add     w2, w2, #1
    b       2b
3:  ret

// wcss_inherit: x0=filho x1=pai
wcss_inherit:
    ldr     w2, [x0]                // mascara filho
    ldr     w3, [x1]                // mascara pai
    adrp    x4, wcss_inheritable
    add     x4, x4, :lo12:wcss_inheritable
    mov     w5, #0
1:  cmp     w5, #WCSS_NPROP
    b.ge    4f
    ldrb    w6, [x4, x5]
    cbz     w6, 3f
    mov     w6, #1
    lsl     w6, w6, w5
    tst     w3, w6
    b.eq    3f
    tst     w2, w6
    b.ne    3f
    add     x7, x1, #4
    ldr     w7, [x7, x5, lsl #2]
    add     x8, x0, #4
    str     w7, [x8, x5, lsl #2]
    orr     w2, w2, w6
3:  add     w5, w5, #1
    b       1b
4:  str     w2, [x0]
    ret

// wcss_resolve_prop: w0=prop -> w0=valor w1=1 definido
// Usa globais wcss_r_contw/conth/parentfont/em/curcolor.
wcss_resolve_prop:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0                 // prop
    adrp    x0, wcss_best_decl
    add     x0, x0, :lo12:wcss_best_decl
    ldr     x20, [x0, x19, lsl #3]  // decl vencedora
    cbz     x20, wcss_rp_undef
    ldrb    w1, [x20, #2]           // tipo
    cmp     w1, #WCSS_K_KEYWORD
    b.eq    wcss_rp_keyword
    cmp     w1, #WCSS_K_COLOR
    b.eq    wcss_rp_color
    cmp     w1, #WCSS_K_ENUM
    b.eq    wcss_rp_enum
    cmp     w1, #WCSS_K_AUTO
    b.eq    wcss_rp_value
    cmp     w1, #WCSS_K_NUMBER
    b.eq    wcss_rp_number
    // comprimento
    ldr     w0, [x20, #4]           // milesimos
    ldrb    w1, [x20, #3]           // unidade
    // base % e font em por propriedade
    cmp     w19, #2
    b.eq    wcss_rp_fsize_len
    cmp     w19, #24
    b.eq    wcss_rp_lh_len
    cmp     w19, #17
    b.eq    wcss_rp_height_len
    adrp    x2, wcss_r_contw
    add     x2, x2, :lo12:wcss_r_contw
    ldr     w2, [x2]
    adrp    x3, wcss_r_em
    add     x3, x3, :lo12:wcss_r_em
    ldr     w3, [x3]
    b       wcss_rp_len
wcss_rp_fsize_len:
    adrp    x2, wcss_r_parentfont
    add     x2, x2, :lo12:wcss_r_parentfont
    ldr     w2, [x2]
    mov     w3, w2                  // em/% do pai
    b       wcss_rp_len
wcss_rp_lh_len:
    adrp    x2, wcss_r_em
    add     x2, x2, :lo12:wcss_r_em
    ldr     w2, [x2]
    mov     w3, w2
    b       wcss_rp_len
wcss_rp_height_len:
    adrp    x2, wcss_r_conth
    add     x2, x2, :lo12:wcss_r_conth
    ldr     w2, [x2]
    adrp    x3, wcss_r_em
    add     x3, x3, :lo12:wcss_r_em
    ldr     w3, [x3]
wcss_rp_len:
    cmp     w1, #WCSS_U_PCT
    b.ne    1f
    cbz     w2, wcss_rp_unresolved
1:  bl      wcss_resolve_length
    b       wcss_rp_clamp
wcss_rp_unresolved:
    mov     w0, #-2                 // % sem base: nao resolvido
    mov     w1, #1
    b       wcss_rp_ret
wcss_rp_keyword:
    ldr     w0, [x20, #4]
    cmp     w0, #1
    b.eq    wcss_rp_undef           // inherit: fica p/ wcss_inherit
    // initial
    cmp     w19, #21
    b.ne    1f
    adrp    x0, wcss_r_curcolor_ok
    add     x0, x0, :lo12:wcss_r_curcolor_ok
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, wcss_r_curcolor
    add     x0, x0, :lo12:wcss_r_curcolor
    ldr     w0, [x0]                // border-color initial=currentcolor
    mov     w1, #1
    b       wcss_rp_ret
1:  adrp    x0, wcss_prop_default
    add     x0, x0, :lo12:wcss_prop_default
    ldr     w0, [x0, x19, lsl #2]
    mov     w1, #1
    b       wcss_rp_ret
wcss_rp_color:
    ldr     w0, [x20, #8]
    mov     w1, #1
    b       wcss_rp_ret
wcss_rp_enum:
    ldr     w0, [x20, #4]
    cmp     w19, #2
    b.ne    3f
    cmp     w0, #-1
    b.eq    1f                      // smaller
    cmp     w0, #-2
    b.eq    2f                      // larger
    b       3f
1:  adrp    x0, wcss_r_parentfont
    add     x0, x0, :lo12:wcss_r_parentfont
    ldr     w0, [x0]
    mov     w1, #5
    mul     w0, w0, w1
    mov     w1, #6
    sdiv    w0, w0, w1
    cmp     w0, #1
    b.ge    3f
    mov     w0, #1
    b       3f
2:  adrp    x0, wcss_r_parentfont
    add     x0, x0, :lo12:wcss_r_parentfont
    ldr     w0, [x0]
    mov     w1, #6
    mul     w0, w0, w1
    mov     w1, #5
    sdiv    w0, w0, w1
3:  mov     w1, #1
    b       wcss_rp_ret
wcss_rp_value:
    ldr     w0, [x20, #4]
    mov     w1, #1
    b       wcss_rp_ret
wcss_rp_number:
    ldr     w0, [x20, #4]           // milesimos do multiplicador
    adrp    x1, wcss_r_em
    add     x1, x1, :lo12:wcss_r_em
    ldr     w1, [x1]
    mul     w0, w0, w1
    movz    w1, #1000
    sdiv    w0, w0, w1
    mov     w1, #1
    b       wcss_rp_ret
wcss_rp_clamp:
    // negativos invalidos fora das margens (8..11)
    cmp     w19, #8
    b.lt    1f
    cmp     w19, #11
    b.le    2f
1:  cmp     w0, #0
    b.ge    2f
    mov     w0, #0
2:  mov     w1, #1
    b       wcss_rp_ret
wcss_rp_undef:
    mov     w0, #0
    mov     w1, #0
wcss_rp_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wcss_resolve: x0=out w1=contw w2=conth w3=parentfont
// -> w0=mascara. Resolve best_* p/ out.
wcss_resolve:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, wcss_r_contw
    add     x0, x0, :lo12:wcss_r_contw
    str     w1, [x0]
    adrp    x0, wcss_r_conth
    add     x0, x0, :lo12:wcss_r_conth
    str     w2, [x0]
    cbnz    w3, 1f
    mov     w3, #16
1:  adrp    x0, wcss_r_parentfont
    add     x0, x0, :lo12:wcss_r_parentfont
    str     w3, [x0]
    adrp    x0, wcss_r_em
    add     x0, x0, :lo12:wcss_r_em
    str     w3, [x0]
    adrp    x0, wcss_r_curcolor_ok
    add     x0, x0, :lo12:wcss_r_curcolor_ok
    str     wzr, [x0]
    mov     x0, x19
    bl      wcss_style_init
    mov     w20, #0                 // mascara
    // 1) font-size (define o em das outras)
    mov     w0, #2
    bl      wcss_resolve_prop
    cbz     w1, 2f
    str     w0, [x19, #12]
    orr     w20, w20, #4
    cmp     w0, #0
    b.le    2f
    adrp    x1, wcss_r_em
    add     x1, x1, :lo12:wcss_r_em
    str     w0, [x1]
2:  // 2) color (p/ border-color initial)
    mov     w0, #0
    bl      wcss_resolve_prop
    cbz     w1, 3f
    str     w0, [x19, #4]
    orr     w20, w20, #1
    adrp    x1, wcss_r_curcolor
    add     x1, x1, :lo12:wcss_r_curcolor
    str     w0, [x1]
    adrp    x1, wcss_r_curcolor_ok
    add     x1, x1, :lo12:wcss_r_curcolor_ok
    mov     w0, #1
    str     w0, [x1]
3:  // 3) restantes
    mov     w21, #0
4:  cmp     w21, #WCSS_NPROP
    b.ge    6f
    cmp     w21, #0
    b.eq    5f
    cmp     w21, #2
    b.eq    5f
    mov     w0, w21
    bl      wcss_resolve_prop
    cbz     w1, 5f
    add     x1, x19, #4
    str     w0, [x1, x21, lsl #2]
    mov     w0, #1
    lsl     w0, w0, w21
    orr     w20, w20, w0
5:  add     w21, w21, #1
    b       4b
6:  str     w20, [x19]
    mov     w0, w20
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wcss_parse_inline_tmp: x0=style asciz; parse p/ tmp_decls
// sem poluir estatisticas/sequencia da folha.
wcss_parse_inline_tmp:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    // guardar contadores
    adrp    x0, wcss_seq
    add     x0, x0, :lo12:wcss_seq
    ldr     w20, [x0]
    adrp    x0, wcss_stat_decls
    add     x0, x0, :lo12:wcss_stat_decls
    ldr     w21, [x0]
    adrp    x0, wcss_stat_unsupported
    add     x0, x0, :lo12:wcss_stat_unsupported
    ldr     w22, [x0]
    adrp    x0, wcss_stat_dropped
    add     x0, x0, :lo12:wcss_stat_dropped
    ldr     w23, [x0]
    adrp    x0, wcss_stat_errors
    add     x0, x0, :lo12:wcss_stat_errors
    ldr     w24, [x0]
    str     w20, [sp, #56]
    adrp    x0, wcss_tmp_ndecl
    add     x0, x0, :lo12:wcss_tmp_ndecl
    str     wzr, [x0]
    adrp    x0, wcss_tmp_maxdecl
    add     x0, x0, :lo12:wcss_tmp_maxdecl
    mov     w1, #WCSS_MAX_TMP_DECLS
    str     w1, [x0]
    mov     x0, x19
    bl      wcss_strlen
    add     x1, x19, w0, uxtw
    mov     x0, x19
    mov     w2, #1
    bl      wcss_parse_decl_block
    // repor contadores (ordem inline continua apos a folha
    // porque seq guardada e a da folha e as decls inline
    // receberam ordens a partir dela)
    ldr     w20, [sp, #56]
    adrp    x0, wcss_seq
    add     x0, x0, :lo12:wcss_seq
    str     w20, [x0]
    adrp    x0, wcss_stat_decls
    add     x0, x0, :lo12:wcss_stat_decls
    str     w21, [x0]
    adrp    x0, wcss_stat_unsupported
    add     x0, x0, :lo12:wcss_stat_unsupported
    str     w22, [x0]
    adrp    x0, wcss_stat_dropped
    add     x0, x0, :lo12:wcss_stat_dropped
    str     w23, [x0]
    adrp    x0, wcss_stat_errors
    add     x0, x0, :lo12:wcss_stat_errors
    str     w24, [x0]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// wcss_compute: x0=elem x1=ancestrais w2=n_anc x3=out
// w4=contw w5=conth w6=parentfont -> w0=mascara
wcss_compute:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // elem
    mov     x20, x1                 // ancestrais
    mov     w21, w2                 // n anc
    mov     x22, x3                 // out
    mov     w23, w4                 // contw
    mov     w24, w5                 // conth
    mov     w25, w6                 // parentfont
    bl      wcss_clear_best
    mov     w26, #0                 // regra i
1:  adrp    x0, wcss_nrules
    add     x0, x0, :lo12:wcss_nrules
    ldr     w0, [x0]
    cmp     w26, w0
    b.ge    wcss_compute_inline
    adrp    x0, wcss_rules
    add     x0, x0, :lo12:wcss_rules
    mov     w1, #WCSS_RULE_SIZE
    mul     w1, w26, w1
    add     x0, x0, w1, uxtw        // regra
    str     x0, [sp, #72]
    ldr     w1, [x0, #512]
    sub     w1, w1, #1              // ultimo composto
    mov     x2, x19
    mov     x3, x20
    mov     w4, w21
    bl      wcss_match_from
    cbz     w0, 3f
    ldr     x0, [sp, #72]
    ldr     w1, [x0, #520]          // ndecl
    str     w1, [sp, #80]
    ldr     w2, [x0, #516]          // especificidade
    str     w2, [sp, #84]
    mov     w0, #0                  // decl j
2:  ldr     w1, [sp, #80]
    cmp     w0, w1
    b.ge    3f
    str     w0, [sp, #88]
    ldr     x1, [sp, #72]
    add     x1, x1, #WCSS_RULE_DECLS
    mov     w2, #16
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    mov     w1, #0                  // nao inline
    ldr     w2, [sp, #84]
    bl      wcss_consider
    ldr     w0, [sp, #88]
    add     w0, w0, #1
    b       2b
3:  add     w26, w26, #1
    b       1b
wcss_compute_inline:
    ldr     x0, [x19, #24]          // elem.style
    cbz     x0, wcss_compute_resolve
    bl      wcss_parse_inline_tmp
    mov     w26, #0
1:  adrp    x0, wcss_tmp_ndecl
    add     x0, x0, :lo12:wcss_tmp_ndecl
    ldr     w0, [x0]
    cmp     w26, w0
    b.ge    wcss_compute_resolve
    adrp    x0, wcss_tmp_decls
    add     x0, x0, :lo12:wcss_tmp_decls
    mov     w1, #16
    mul     w1, w26, w1
    add     x0, x0, w1, uxtw
    mov     w1, #1                  // inline
    mov     w2, #0
    bl      wcss_consider
    add     w26, w26, #1
    b       1b
wcss_compute_resolve:
    mov     x0, x22
    mov     w1, w23
    mov     w2, w24
    mov     w3, w25
    bl      wcss_resolve
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// wcss_apply_inline: x0=style x1=out w2=contw w3=font
// -> w0=mascara de out apos aplicar
wcss_apply_inline:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    cbz     x19, 9f
    bl      wcss_clear_best
    mov     x0, x19
    bl      wcss_parse_inline_tmp
    mov     w19, #0
1:  adrp    x0, wcss_tmp_ndecl
    add     x0, x0, :lo12:wcss_tmp_ndecl
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    2f
    adrp    x0, wcss_tmp_decls
    add     x0, x0, :lo12:wcss_tmp_decls
    mov     w1, #16
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    mov     w1, #1
    mov     w2, #0
    bl      wcss_consider
    add     w19, w19, #1
    b       1b
2:  adrp    x0, wcss_scratch_style
    add     x0, x0, :lo12:wcss_scratch_style
    mov     w1, w21
    mov     w2, #0
    mov     w3, w22
    bl      wcss_resolve            // w0=mascara scratch
    mov     w21, w0
    ldr     w22, [x20]              // mascara out
    mov     w19, #0
3:  cmp     w19, #WCSS_NPROP
    b.ge    5f
    mov     w0, #1
    lsl     w0, w0, w19
    tst     w21, w0
    b.eq    4f
    adrp    x1, wcss_scratch_style
    add     x1, x1, :lo12:wcss_scratch_style
    add     x1, x1, #4
    ldr     w1, [x1, x19, lsl #2]
    add     x2, x20, #4
    str     w1, [x2, x19, lsl #2]
    orr     w22, w22, w0
4:  add     w19, w19, #1
    b       3b
5:  str     w22, [x20]
    mov     w0, w22
    b       10f
9:  ldr     w0, [x20]
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- tabelas ----------
.section .rodata,"a",@progbits
.align 3
// valores por omissao/initial por propriedade (ordem da API)
wcss_prop_default:
    .word 0xFF000000                // 0 color
    .word 0x00000000                // 1 background transparent
    .word 16                        // 2 font-size
    .word 400                       // 3 font-weight
    .word 0                         // 4 font-style
    .word 0                         // 5 text-align
    .word 1                         // 6 display (initial: inline)
    .word 0                         // 7 visibility
    .word 0, 0, 0, 0                // 8..11 margin
    .word 0, 0, 0, 0                // 12..15 padding
    .word -1                        // 16 width auto
    .word -1                        // 17 height auto
    .word 0                         // 18 min-width
    .word -1                        // 19 max-width none
    .word 3                         // 20 border-width medium
    .word 0xFF000000                // 21 border-color
    .word 0                         // 22 border-style none
    .word 0                         // 23 text-decoration
    .word -1                        // 24 line-height normal
// herdaveis: color, font-*, text-align, visibility, line-height
wcss_inheritable:
    .byte 1, 0, 1, 1, 1, 1, 0, 0
    .byte 0, 0, 0, 0, 0, 0, 0, 0
    .byte 0, 0, 0, 0, 0, 0, 0, 0
    .byte 1
.align 3
// nome -> codigo (0..24 propriedade, 32..37 atalhos)
wcss_prop_names:
    .quad wcss_pn_color, 0
    .quad wcss_pn_bgcolor, 1
    .quad wcss_pn_fsize, 2
    .quad wcss_pn_weight, 3
    .quad wcss_pn_fstyle, 4
    .quad wcss_pn_align, 5
    .quad wcss_pn_display, 6
    .quad wcss_pn_vis, 7
    .quad wcss_pn_mt, 8
    .quad wcss_pn_mr, 9
    .quad wcss_pn_mb, 10
    .quad wcss_pn_ml, 11
    .quad wcss_pn_pt, 12
    .quad wcss_pn_pr, 13
    .quad wcss_pn_pb, 14
    .quad wcss_pn_pl, 15
    .quad wcss_pn_width, 16
    .quad wcss_pn_height, 17
    .quad wcss_pn_minw, 18
    .quad wcss_pn_maxw, 19
    .quad wcss_pn_bwidth, 36
    .quad wcss_pn_bcolor, 21
    .quad wcss_pn_bstyle, 22
    .quad wcss_pn_decor, 23
    .quad wcss_pn_lheight, 24
    .quad wcss_pn_margin, 32
    .quad wcss_pn_padding, 33
    .quad wcss_pn_background, 34
    .quad wcss_pn_border, 35
    .quad wcss_pn_border_t, 35
    .quad wcss_pn_border_r, 35
    .quad wcss_pn_border_b, 35
    .quad wcss_pn_border_l, 35
    .quad wcss_pn_font, 37
    .quad 0, 0
wcss_pn_color: .asciz "color"
wcss_pn_bgcolor: .asciz "background-color"
wcss_pn_fsize: .asciz "font-size"
wcss_pn_weight: .asciz "font-weight"
wcss_pn_fstyle: .asciz "font-style"
wcss_pn_align: .asciz "text-align"
wcss_pn_display: .asciz "display"
wcss_pn_vis: .asciz "visibility"
wcss_pn_mt: .asciz "margin-top"
wcss_pn_mr: .asciz "margin-right"
wcss_pn_mb: .asciz "margin-bottom"
wcss_pn_ml: .asciz "margin-left"
wcss_pn_pt: .asciz "padding-top"
wcss_pn_pr: .asciz "padding-right"
wcss_pn_pb: .asciz "padding-bottom"
wcss_pn_pl: .asciz "padding-left"
wcss_pn_width: .asciz "width"
wcss_pn_height: .asciz "height"
wcss_pn_minw: .asciz "min-width"
wcss_pn_maxw: .asciz "max-width"
wcss_pn_bwidth: .asciz "border-width"
wcss_pn_bcolor: .asciz "border-color"
wcss_pn_bstyle: .asciz "border-style"
wcss_pn_decor: .asciz "text-decoration"
wcss_pn_lheight: .asciz "line-height"
wcss_pn_margin: .asciz "margin"
wcss_pn_padding: .asciz "padding"
wcss_pn_background: .asciz "background"
wcss_pn_border: .asciz "border"
wcss_pn_border_t: .asciz "border-top"
wcss_pn_border_r: .asciz "border-right"
wcss_pn_border_b: .asciz "border-bottom"
wcss_pn_border_l: .asciz "border-left"
wcss_pn_font: .asciz "font"
.align 3
wcss_fsize_names:
    .quad wcss_str_xxsmall, 9
    .quad wcss_str_xsmall, 10
    .quad wcss_str_small, 13
    .quad wcss_str_medium, 16
    .quad wcss_str_large, 18
    .quad wcss_str_xlarge, 24
    .quad wcss_str_xxlarge, 32
    .quad wcss_str_smaller, -1
    .quad wcss_str_larger, -2
    .quad 0, 0
wcss_weight_names:
    .quad wcss_str_normal, 400
    .quad wcss_str_bold, 700
    .quad wcss_str_bolder, 700
    .quad wcss_str_lighter, 300
    .quad 0, 0
wcss_fstyle_names:
    .quad wcss_str_normal, 0
    .quad wcss_str_italic, 1
    .quad wcss_str_oblique, 1
    .quad 0, 0
wcss_align_names:
    .quad wcss_str_left, 0
    .quad wcss_str_start, 0
    .quad wcss_str_center, 1
    .quad wcss_str_right, 2
    .quad wcss_str_end, 2
    .quad wcss_str_justify, 3
    .quad 0, 0
wcss_display_names:
    .quad wcss_str_block, 0
    .quad wcss_str_inline, 1
    .quad wcss_str_inline_block, 2
    .quad wcss_str_none, 3
    .quad wcss_str_list_item, 4
    .quad wcss_str_table, 5
    .quad wcss_str_table_row, 6
    .quad wcss_str_table_cell, 7
    .quad wcss_str_contents, 1
    .quad wcss_str_flex, 90
    .quad wcss_str_grid, 91
    .quad wcss_str_inline_flex, 92
    .quad wcss_str_inline_grid, 93
    .quad 0, 0
wcss_vis_names:
    .quad wcss_str_visible, 0
    .quad wcss_str_hidden, 1
    .quad wcss_str_collapse, 1
    .quad 0, 0
wcss_bstyle_names:
    .quad wcss_str_none, 0
    .quad wcss_str_hidden, 0
    .quad wcss_str_solid, 1
    .quad wcss_str_dashed, 2
    .quad wcss_str_dotted, 3
    .quad wcss_str_double, 4
    .quad wcss_str_groove, 5
    .quad wcss_str_ridge, 6
    .quad wcss_str_inset, 7
    .quad wcss_str_outset, 8
    .quad 0, 0
wcss_bwidth_names:
    .quad wcss_str_thin, 1
    .quad wcss_str_medium, 3
    .quad wcss_str_thick, 5
    .quad 0, 0
wcss_str_xxsmall: .asciz "xx-small"
wcss_str_xsmall: .asciz "x-small"
wcss_str_small: .asciz "small"
wcss_str_medium: .asciz "medium"
wcss_str_large: .asciz "large"
wcss_str_xlarge: .asciz "x-large"
wcss_str_xxlarge: .asciz "xx-large"
wcss_str_smaller: .asciz "smaller"
wcss_str_larger: .asciz "larger"
wcss_str_normal: .asciz "normal"
wcss_str_bold: .asciz "bold"
wcss_str_bolder: .asciz "bolder"
wcss_str_lighter: .asciz "lighter"
wcss_str_italic: .asciz "italic"
wcss_str_oblique: .asciz "oblique"
wcss_str_left: .asciz "left"
wcss_str_start: .asciz "start"
wcss_str_center: .asciz "center"
wcss_str_right: .asciz "right"
wcss_str_end: .asciz "end"
wcss_str_justify: .asciz "justify"
wcss_str_block: .asciz "block"
wcss_str_inline: .asciz "inline"
wcss_str_inline_block: .asciz "inline-block"
wcss_str_none: .asciz "none"
wcss_str_list_item: .asciz "list-item"
wcss_str_table: .asciz "table"
wcss_str_table_row: .asciz "table-row"
wcss_str_table_cell: .asciz "table-cell"
wcss_str_contents: .asciz "contents"
wcss_str_flex: .asciz "flex"
wcss_str_grid: .asciz "grid"
wcss_str_inline_flex: .asciz "inline-flex"
wcss_str_inline_grid: .asciz "inline-grid"
wcss_str_visible: .asciz "visible"
wcss_str_hidden: .asciz "hidden"
wcss_str_collapse: .asciz "collapse"
wcss_str_solid: .asciz "solid"
wcss_str_dashed: .asciz "dashed"
wcss_str_dotted: .asciz "dotted"
wcss_str_double: .asciz "double"
wcss_str_groove: .asciz "groove"
wcss_str_ridge: .asciz "ridge"
wcss_str_inset: .asciz "inset"
wcss_str_outset: .asciz "outset"
wcss_str_thin: .asciz "thin"
wcss_str_thick: .asciz "thick"
wcss_str_auto: .asciz "auto"
wcss_str_inherit: .asciz "inherit"
wcss_str_initial: .asciz "initial"
wcss_str_unset: .asciz "unset"
wcss_str_important: .asciz "important"
wcss_str_underline: .asciz "underline"
wcss_str_linethrough: .asciz "line-through"
wcss_str_overline: .asciz "overline"
wcss_str_url: .asciz "url"
wcss_str_gradient: .asciz "gradient"
wcss_str_lgradient: .asciz "linear-gradient"
wcss_str_rgradient: .asciz "radial-gradient"
wcss_str_rgb: .asciz "rgb"
wcss_str_rgba: .asciz "rgba"
wcss_str_transparent: .asciz "transparent"
wcss_u_px: .asciz "px"
wcss_u_pt: .asciz "pt"
wcss_u_em: .asciz "em"
wcss_u_rem: .asciz "rem"
wcss_u_in: .asciz "in"
wcss_u_cm: .asciz "cm"
wcss_u_mm: .asciz "mm"
.align 3
wcss_color_names:
    .quad wcss_cn_black, 0xFF000000
    .quad wcss_cn_silver, 0xFFC0C0C0
    .quad wcss_cn_gray, 0xFF808080
    .quad wcss_cn_grey, 0xFF808080
    .quad wcss_cn_white, 0xFFFFFFFF
    .quad wcss_cn_maroon, 0xFF800000
    .quad wcss_cn_red, 0xFFFF0000
    .quad wcss_cn_purple, 0xFF800080
    .quad wcss_cn_fuchsia, 0xFFFF00FF
    .quad wcss_cn_green, 0xFF008000
    .quad wcss_cn_lime, 0xFF00FF00
    .quad wcss_cn_olive, 0xFF808000
    .quad wcss_cn_yellow, 0xFFFFFF00
    .quad wcss_cn_navy, 0xFF000080
    .quad wcss_cn_blue, 0xFF0000FF
    .quad wcss_cn_teal, 0xFF008080
    .quad wcss_cn_aqua, 0xFF00FFFF
    .quad wcss_cn_orange, 0xFFFFA500
    .quad wcss_cn_pink, 0xFFFFC0CB
    .quad wcss_cn_brown, 0xFFA52A2A
    .quad wcss_cn_cyan, 0xFF00FFFF
    .quad wcss_cn_magenta, 0xFFFF00FF
    .quad wcss_cn_gold, 0xFFFFD700
    .quad wcss_cn_beige, 0xFFF5F5DC
    .quad wcss_cn_ivory, 0xFFFFFFF0
    .quad wcss_cn_coral, 0xFFFF7F50
    .quad wcss_cn_salmon, 0xFFFA8072
    .quad wcss_cn_khaki, 0xFFF0E68C
    .quad wcss_cn_lavender, 0xFFE6E6FA
    .quad wcss_cn_turquoise, 0xFF40E0D0
    .quad wcss_cn_violet, 0xFFEE82EE
    .quad wcss_cn_indigo, 0xFF4B0082
    .quad wcss_cn_crimson, 0xFFDC143C
    .quad wcss_cn_darkblue, 0xFF00008B
    .quad wcss_cn_darkgreen, 0xFF006400
    .quad wcss_cn_darkgray, 0xFFA9A9A9
    .quad wcss_cn_darkgrey, 0xFFA9A9A9
    .quad wcss_cn_lightgray, 0xFFD3D3D3
    .quad wcss_cn_lightgrey, 0xFFD3D3D3
    .quad wcss_cn_lightblue, 0xFFADD8E6
    .quad wcss_cn_lightgreen, 0xFF90EE90
    .quad wcss_cn_darkred, 0xFF8B0000
    .quad wcss_cn_royalblue, 0xFF4169E1
    .quad wcss_cn_steelblue, 0xFF4682B4
    .quad wcss_cn_seagreen, 0xFF2E8B57
    .quad wcss_cn_forestgreen, 0xFF228B22
    .quad wcss_cn_slategray, 0xFF708090
    .quad wcss_cn_dimgray, 0xFF696969
    .quad wcss_cn_whitesmoke, 0xFFF5F5F5
    .quad wcss_cn_snow, 0xFFFFFAFA
    .quad wcss_cn_rebeccapurple, 0xFF663399
    .quad wcss_cn_tomato, 0xFFFF6347
    .quad wcss_cn_orangered, 0xFFFF4500
    .quad wcss_cn_deeppink, 0xFFFF1493
    .quad wcss_cn_mediumblue, 0xFF0000CD
    .quad wcss_cn_springgreen, 0xFF00FF7F
    .quad wcss_cn_skyblue, 0xFF87CEEB
    .quad wcss_cn_peru, 0xFFCD853F
    .quad wcss_cn_chocolate, 0xFFD2691E
    .quad wcss_cn_firebrick, 0xFFB22222
    .quad wcss_cn_goldenrod, 0xFFDAA520
    .quad wcss_cn_hotpink, 0xFFFF69B4
    .quad wcss_cn_limegreen, 0xFF32CD32
    .quad wcss_cn_midnightblue, 0xFF191970
    .quad 0, 0
wcss_cn_black: .asciz "black"
wcss_cn_silver: .asciz "silver"
wcss_cn_gray: .asciz "gray"
wcss_cn_grey: .asciz "grey"
wcss_cn_white: .asciz "white"
wcss_cn_maroon: .asciz "maroon"
wcss_cn_red: .asciz "red"
wcss_cn_purple: .asciz "purple"
wcss_cn_fuchsia: .asciz "fuchsia"
wcss_cn_green: .asciz "green"
wcss_cn_lime: .asciz "lime"
wcss_cn_olive: .asciz "olive"
wcss_cn_yellow: .asciz "yellow"
wcss_cn_navy: .asciz "navy"
wcss_cn_blue: .asciz "blue"
wcss_cn_teal: .asciz "teal"
wcss_cn_aqua: .asciz "aqua"
wcss_cn_orange: .asciz "orange"
wcss_cn_pink: .asciz "pink"
wcss_cn_brown: .asciz "brown"
wcss_cn_cyan: .asciz "cyan"
wcss_cn_magenta: .asciz "magenta"
wcss_cn_gold: .asciz "gold"
wcss_cn_beige: .asciz "beige"
wcss_cn_ivory: .asciz "ivory"
wcss_cn_coral: .asciz "coral"
wcss_cn_salmon: .asciz "salmon"
wcss_cn_khaki: .asciz "khaki"
wcss_cn_lavender: .asciz "lavender"
wcss_cn_turquoise: .asciz "turquoise"
wcss_cn_violet: .asciz "violet"
wcss_cn_indigo: .asciz "indigo"
wcss_cn_crimson: .asciz "crimson"
wcss_cn_darkblue: .asciz "darkblue"
wcss_cn_darkgreen: .asciz "darkgreen"
wcss_cn_darkgray: .asciz "darkgray"
wcss_cn_darkgrey: .asciz "darkgrey"
wcss_cn_lightgray: .asciz "lightgray"
wcss_cn_lightgrey: .asciz "lightgrey"
wcss_cn_lightblue: .asciz "lightblue"
wcss_cn_lightgreen: .asciz "lightgreen"
wcss_cn_darkred: .asciz "darkred"
wcss_cn_royalblue: .asciz "royalblue"
wcss_cn_steelblue: .asciz "steelblue"
wcss_cn_seagreen: .asciz "seagreen"
wcss_cn_forestgreen: .asciz "forestgreen"
wcss_cn_slategray: .asciz "slategray"
wcss_cn_dimgray: .asciz "dimgray"
wcss_cn_whitesmoke: .asciz "whitesmoke"
wcss_cn_snow: .asciz "snow"
wcss_cn_rebeccapurple: .asciz "rebeccapurple"
wcss_cn_tomato: .asciz "tomato"
wcss_cn_orangered: .asciz "orangered"
wcss_cn_deeppink: .asciz "deeppink"
wcss_cn_mediumblue: .asciz "mediumblue"
wcss_cn_springgreen: .asciz "springgreen"
wcss_cn_skyblue: .asciz "skyblue"
wcss_cn_peru: .asciz "peru"
wcss_cn_chocolate: .asciz "chocolate"
wcss_cn_firebrick: .asciz "firebrick"
wcss_cn_goldenrod: .asciz "goldenrod"
wcss_cn_hotpink: .asciz "hotpink"
wcss_cn_limegreen: .asciz "limegreen"
wcss_cn_midnightblue: .asciz "midnightblue"

// ---------- estado ----------
.section .bss,"aw",@nobits
.align 3
wcss_rules: .skip WCSS_MAX_RULES * WCSS_RULE_SIZE
wcss_tmp_sels: .skip WCSS_MAX_SEL * WCSS_SEL_SIZE
wcss_tmp_decls: .skip WCSS_MAX_TMP_DECLS * 16
wcss_best_key: .skip WCSS_NPROP * 8
wcss_best_decl: .skip WCSS_NPROP * 8
wcss_tokens: .skip 8 * 64
wcss_scratch_style: .skip WCSS_STYLE_SIZE
.align 3
wcss_p: .skip 8
wcss_end: .skip 8
wcss_nrules: .skip 4
wcss_seq: .skip 4
wcss_tmp_ndecl: .skip 4
wcss_tmp_maxdecl: .skip 4
wcss_ntokens: .skip 4
wcss_stat_decls: .skip 4
wcss_stat_unsupported: .skip 4
wcss_stat_at: .skip 4
wcss_stat_dropped: .skip 4
wcss_stat_errors: .skip 4
wcss_r_contw: .skip 4
wcss_r_conth: .skip 4
wcss_r_parentfont: .skip 4
wcss_r_em: .skip 4
wcss_r_curcolor: .skip 4
wcss_r_curcolor_ok: .skip 4
wcss_box_tmp: .skip 4 * 12
wcss_border_tmp: .skip 28
wcss_name_buf: .skip 40
wcss_value_buf: .skip 160
wcss_unit_buf: .skip 8
wcss_scratch_buf: .skip 64

// voltar a .text p/ quem inclui a seguir
.section .text,"ax",@progbits
