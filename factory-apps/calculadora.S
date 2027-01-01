// calculadora.S - aplicativo de fabrica "Calculadora"
// (.pia, assembly, so API publica). Valores decimais de
// 64 bits (mantissa + expoente decimal ate 6 casas):
// percentagem normal de calculadora (200+10%=220,
// 200-10%=180, 50%=0,5, 200x10%=20), divisao inteira com
// resto, erro em divisao por zero/overflow.
// Desenvolvido por tiagoclc
.section .text,"ax",@progbits
.global pia_entrada
.include "comum.inc"

pia_entrada:
    mov     w0, #304
    str     w0, [x3, #4]
    mov     w0, #416
    str     w0, [x3, #8]
    mov     w0, #284
    str     w0, [x3, #12]
    mov     w0, #376
    str     w0, [x3, #16]
    adr     x0, calc_desenhar
    str     x0, [x3, #32]
    adr     x0, calc_clique
    str     x0, [x3, #40]
    adr     x0, calc_tecla
    str     x0, [x3, #48]
    mov     w0, #0
    ret

// desenhar(api, largura, altura)
calc_desenhar:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    sub     sp, sp, #48             // buffer de formatacao
    mov     x19, x0
    mov     w20, w1                 // largura
    ldr     w0, =COR_PAPEL
    CALLAPI API_LIMPAR
    // visor escuro
    mov     w0, #16
    mov     w1, #12
    sub     w2, w20, #32
    mov     w3, #60
    ldr     w4, =COR_PAINEL_ESCURO
    CALLAPI API_RETANGULO
    mov     w0, #16
    mov     w1, #12
    sub     w2, w20, #32
    mov     w3, #5
    ldr     w4, =COR_PETROLEO_CLARO
    CALLAPI API_RETANGULO
    adr     x0, calc_erro
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #28
    mov     w1, #34
    adr     x2, calc_erro_ptr
    ldr     x2, [x2]
    ldr     w3, =0x00FF8A75
    mov     w4, #TEXTO_CORPO
    CALLAPI API_TEXTO
    b       calc_teclas
1:  // expressao pendente: "acumulador operador"
    adr     x0, calc_operador
    ldr     w21, [x0]
    cbz     w21, 2f
    adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, 2f
    adr     x0, calc_acum
    ldr     x0, [x0]
    adr     x1, calc_acum_exp
    ldr     w1, [x1]
    mov     x2, sp
    bl      calc_fmt_valor
    mov     w0, #28
    mov     w1, #20
    mov     x2, sp
    ldr     w3, =COR_CINZA
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     x0, sp
    bl      ajuda_strlen
    mov     w1, #7
    mul     w0, w0, w1
    add     w0, w0, #36
    strb    w21, [sp]
    strb    wzr, [sp, #1]
    mov     w1, #20
    mov     x2, sp
    ldr     w3, =COR_AMBAR_CLARO
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
2:  // valor atual, alinhado a direita
    adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, 3f
    adr     x0, calc_entrada
    ldr     x0, [x0]
    adr     x1, calc_entrada_exp
    ldr     w1, [x1]
    b       4f
3:  adr     x0, calc_acum
    ldr     x0, [x0]
    adr     x1, calc_acum_exp
    ldr     w1, [x1]
4:  mov     x2, sp
    bl      calc_fmt_valor          // x0=comprimento
    cmp     x0, #15
    b.gt    5f
    mov     w22, #TEXTO_TITULO
    mov     w1, #34
    b       6f
5:  mov     w22, #TEXTO_CORPO
    mov     w1, #42
6:  sub     w0, w20, #28
    mov     x2, sp
    ldr     w3, =COR_BRANCO
    mov     w4, w22
    bl      ajuda_texto_direita
    // resto da divisao, se houver
    adr     x0, calc_tem_resto
    ldr     w0, [x0]
    cbz     w0, calc_teclas
    adr     x0, calc_resto
    ldr     x0, [x0]
    mov     x1, sp
    bl      ajuda_fmt_dec
    mov     w0, #28
    mov     w1, #54
    adr     x2, str_resto
    ldr     w3, =COR_AMBAR_CLARO
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     w0, #72
    mov     w1, #54
    mov     x2, sp
    ldr     w3, =COR_AMBAR_CLARO
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
calc_teclas:
    mov     w21, #0                 // indice 0..19 (4x5)
1:  cmp     w21, #20
    b.ge    9f
    and     w0, w21, #3             // coluna
    mov     w1, #68
    mul     w0, w0, w1
    add     w0, w0, #16             // x
    lsr     w1, w21, #2             // linha
    mov     w2, #58
    mul     w1, w1, w2
    add     w1, w1, #84             // y
    mov     w2, #60
    mov     w3, #52
    adr     x5, calc_teclas_str
    ldrb    w5, [x5, w21, uxtw]     // carater da tecla
    adr     x4, calc_rotulo_buf     // rotulo PIC (sem .quad)
    cmp     w5, #'B'
    b.ne    2f
    mov     w6, #'<'
    strb    w6, [x4]
    mov     w6, #'-'
    strb    w6, [x4, #1]
    strb    wzr, [x4, #2]
    b       3f
2:  cmp     w5, #'N'
    b.ne    2f
    mov     w6, #'+'
    strb    w6, [x4]
    mov     w6, #'/'
    strb    w6, [x4, #1]
    mov     w6, #'-'
    strb    w6, [x4, #2]
    strb    wzr, [x4, #3]
    b       3f
2:  cmp     w5, #'.'
    b.ne    2f
    mov     w6, #','
    strb    w6, [x4]
    strb    wzr, [x4, #1]
    b       3f
2:  strb    w5, [x4]
    strb    wzr, [x4, #1]
3:
    cmp     w5, #'C'
    b.eq    6f                      // C: destrutivo
    cmp     w5, #'='
    b.eq    7f                      // =: destaque
    cmp     w5, #'+'
    b.eq    5f
    cmp     w5, #'-'
    b.eq    5f
    cmp     w5, #'*'
    b.eq    5f
    cmp     w5, #'/'
    b.eq    5f
    cmp     w5, #'%'
    b.eq    5f                      // %: primario, como operadores
    mov     w5, #BOTAO_SECUNDARIO
    b       8f
5:  mov     w5, #BOTAO_PRIMARIO
    b       8f
6:  mov     w5, #BOTAO_DESTRUTIVO
    b       8f
7:  mov     w5, #BOTAO_DESTAQUE
8:  CALLAPI API_BOTAO
    add     w21, w21, #1
    b       1b
9:  mov     w0, #0
    add     sp, sp, #48
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// clique(api, x, y, botao, pressionado)
calc_clique:
    cbz     w4, 9f
    cmp     w3, #0
    b.ne    9f
    cmp     w2, #84
    b.lt    9f
    sub     w2, w2, #84
    mov     w0, #58
    udiv    w2, w2, w0              // linha
    cmp     w2, #5
    b.ge    9f
    cmp     w1, #16
    b.lt    9f
    sub     w1, w1, #16
    mov     w0, #68
    udiv    w1, w1, w0              // coluna
    cmp     w1, #4
    b.ge    9f
    lsl     w2, w2, #2
    add     w2, w2, w1              // indice
    adr     x0, calc_teclas_str
    ldrb    w0, [x0, w2, uxtw]
    b       calc_entrada_tecla
9:  mov     w0, #0
    ret

// tecla(api, tecla)
calc_tecla:
    mov     w0, w1
    cmp     w0, #13
    b.ne    1f
    mov     w0, #'='
    b       calc_entrada_tecla
1:  cmp     w0, #127
    b.ne    calc_entrada_tecla
    mov     w0, #8
    b       calc_entrada_tecla

// calc_entrada_tecla: w0=carater -> w0=1 consumiu/redesenhar
calc_entrada_tecla:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #'C'
    b.eq    calc_limpar_tudo_ret
    cmp     w19, #'c'
    b.eq    calc_limpar_tudo_ret
    adr     x0, calc_erro
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      calc_limpar_tudo        // erro: recomecar limpo
1:  cmp     w19, #'0'
    b.lt    calc_operacao
    cmp     w19, #'9'
    b.gt    calc_operacao
    // digito (apos % comeca um numero novo, como nas
    // calculadoras normais)
    adr     x0, calc_percent_feito
    ldr     w1, [x0]
    cbz     w1, 1f
    str     wzr, [x0]
    adr     x0, calc_digitando
    str     wzr, [x0]
1:  adr     x0, calc_digitando
    ldr     w1, [x0]
    cbnz    w1, 2f
    mov     w1, #1
    str     w1, [x0]
    adr     x0, calc_entrada
    str     xzr, [x0]
    adr     x0, calc_entrada_exp
    str     wzr, [x0]
    adr     x0, calc_decimal
    str     wzr, [x0]
    adr     x0, calc_tem_resto
    str     wzr, [x0]
2:  adr     x0, calc_decimal
    ldr     w1, [x0]
    cbz     w1, 3f
    adr     x0, calc_entrada_exp
    ldr     w1, [x0]
    cmp     w1, #6
    b.ge    calc_feito              // ate 6 casas decimais
    add     w1, w1, #1
    str     w1, [x0]
3:  adr     x0, calc_entrada
    ldr     x1, [x0]
    ldr     x2, =100000000000000000
    cmp     x1, x2
    b.gt    calc_feito              // teto de digitos
    mov     x2, #10
    mul     x1, x1, x2
    sub     w19, w19, #'0'
    add     x1, x1, w19, uxtw
    str     x1, [x0]
    b       calc_feito
calc_operacao:
    cmp     w19, #'%'
    b.eq    calc_percentagem
    cmp     w19, #'.'
    b.eq    calc_ponto_decimal
    cmp     w19, #','
    b.eq    calc_ponto_decimal
    cmp     w19, #'N'
    b.eq    calc_negar
    cmp     w19, #8
    b.eq    calc_apagar_digito
    cmp     w19, #'B'
    b.eq    calc_apagar_digito
    cmp     w19, #'='
    b.eq    calc_igual
    cmp     w19, #'+'
    b.eq    calc_definir_op
    cmp     w19, #'-'
    b.eq    calc_definir_op
    cmp     w19, #'*'
    b.eq    calc_definir_op
    cmp     w19, #'/'
    b.eq    calc_definir_op
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
calc_apagar_digito:
    adr     x0, calc_digitando
    ldr     w1, [x0]
    cbz     w1, calc_feito
    adr     x0, calc_percent_feito
    str     wzr, [x0]
    adr     x0, calc_entrada
    ldr     x1, [x0]
    mov     x2, #10
    sdiv    x1, x1, x2
    str     x1, [x0]
    bl      calc_normalizar_entrada
    b       calc_feito
calc_ponto_decimal:
    adr     x0, calc_percent_feito
    ldr     w1, [x0]
    cbz     w1, 1f
    str     wzr, [x0]
    adr     x0, calc_digitando
    str     wzr, [x0]
1:  adr     x0, calc_digitando
    ldr     w1, [x0]
    cbnz    w1, 2f
    mov     w1, #1
    str     w1, [x0]
    adr     x0, calc_entrada
    str     xzr, [x0]
    adr     x0, calc_entrada_exp
    str     wzr, [x0]
    adr     x0, calc_tem_resto
    str     wzr, [x0]
2:  adr     x0, calc_decimal
    mov     w1, #1
    str     w1, [x0]
    b       calc_feito
calc_negar:
    adr     x0, calc_digitando
    ldr     w1, [x0]
    cbz     w1, 1f
    adr     x0, calc_entrada
    b       2f
1:  adr     x0, calc_acum
2:  ldr     x1, [x0]
    neg     x1, x1
    str     x1, [x0]
    b       calc_feito
// Percentagem normal:
//  200 + 10% -> entrada=20 (10% de 200), = da 220
//  200 - 10% -> entrada=20, = da 180
//  200 x 10% -> entrada=0,1, = da 20 (direta)
//  50%       -> 0,5 (direta, sem operador)
calc_percentagem:
    adr     x0, calc_tem_resto
    str     wzr, [x0]
    adr     x0, calc_decimal
    str     wzr, [x0]
    adr     x0, calc_operador
    ldr     w0, [x0]
    cmp     w0, #'+'
    b.eq    1f
    cmp     w0, #'-'
    b.ne    3f
1:  adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, 3f
    // entrada = acum * entrada / 100
    adr     x0, calc_acum
    ldr     x1, [x0]
    adr     x0, calc_entrada
    ldr     x2, [x0]
    mul     x3, x1, x2
    cbz     x2, 2f
    sdiv    x4, x3, x2
    cmp     x4, x1
    b.ne    calc_percent_overflow
2:  str     x3, [x0]
    adr     x0, calc_acum_exp
    ldr     w1, [x0]
    adr     x0, calc_entrada_exp
    ldr     w2, [x0]
    add     w1, w1, w2
    add     w1, w1, #2
    str     w1, [x0]
    bl      calc_normalizar_entrada
    b       4f
3:  // direta: valor atual / 100
    adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, 5f
    adr     x0, calc_entrada_exp
    b       6f
5:  adr     x0, calc_acum_exp
6:  ldr     w1, [x0]
    add     w1, w1, #2
    str     w1, [x0]
    adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, 7f
    bl      calc_normalizar_entrada
    b       4f
7:  bl      calc_normalizar_acum
4:  adr     x0, calc_percent_feito
    mov     w1, #1
    str     w1, [x0]
    b       calc_feito
calc_percent_overflow:
    adr     x3, str_overflow
    bl      calc_erro_definir
    b       calc_feito
calc_igual:
    adr     x0, calc_percent_feito
    str     wzr, [x0]
    adr     x0, calc_operador
    ldr     w0, [x0]
    cbnz    w0, 1f
    adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, calc_feito
    adr     x0, calc_entrada        // 50% = mostra 0,5
    ldr     x1, [x0]
    adr     x0, calc_acum
    str     x1, [x0]
    adr     x0, calc_entrada_exp
    ldr     w1, [x0]
    adr     x0, calc_acum_exp
    str     w1, [x0]
    adr     x0, calc_digitando
    str     wzr, [x0]
    b       calc_feito
1:  bl      calc_aplicar
    adr     x0, calc_operador
    str     wzr, [x0]
    adr     x0, calc_digitando
    str     wzr, [x0]
    b       calc_feito
calc_definir_op:
    adr     x0, calc_operador
    ldr     w0, [x0]
    cbz     w0, 1f
    adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, 2f                   // so troca o operador
    bl      calc_aplicar            // encadear: acc=acc op entrada
    b       2f
1:  adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, 2f
    adr     x0, calc_entrada         // primeiro numero vira acum.
    ldr     x1, [x0]
    adr     x0, calc_acum
    str     x1, [x0]
    adr     x0, calc_entrada_exp
    ldr     w1, [x0]
    adr     x0, calc_acum_exp
    str     w1, [x0]
2:  adr     x0, calc_operador
    str     w19, [x0]
    adr     x0, calc_digitando
    str     wzr, [x0]
    adr     x0, calc_percent_feito
    str     wzr, [x0]
    adr     x0, calc_decimal
    str     wzr, [x0]
    adr     x0, calc_tem_resto
    str     wzr, [x0]
calc_feito:
    mov     w0, #1
    ldp     x19, x30, [sp], #16
    ret
calc_limpar_tudo_ret:
    bl      calc_limpar_tudo
    b       calc_feito

calc_limpar_tudo:
    adr     x0, calc_acum
    str     xzr, [x0]
    adr     x0, calc_acum_exp
    str     wzr, [x0]
    adr     x0, calc_entrada
    str     xzr, [x0]
    adr     x0, calc_entrada_exp
    str     wzr, [x0]
    adr     x0, calc_decimal
    str     wzr, [x0]
    adr     x0, calc_percent_feito
    str     wzr, [x0]
    adr     x0, calc_resto
    str     xzr, [x0]
    adr     x0, calc_operador
    str     wzr, [x0]
    adr     x0, calc_digitando
    str     wzr, [x0]
    adr     x0, calc_erro
    str     wzr, [x0]
    adr     x0, calc_tem_resto
    str     wzr, [x0]
    ret

// calc_normalizar_entrada/acum: tirar zeros finais da
// mantissa e limitar o expoente a 6 casas (truncando).
calc_normalizar_entrada:
    adr     x0, calc_entrada
    adr     x1, calc_entrada_exp
    b       calc_normalizar
calc_normalizar_acum:
    adr     x0, calc_acum
    adr     x1, calc_acum_exp
calc_normalizar:                    // x0=&mantissa x1=&exp
    ldr     x2, [x0]
    ldr     w3, [x1]
    cbnz    x2, 1f
    mov     w3, #0
    str     w3, [x1]
    ret
1:  cmp     w3, #6
    b.le    2f
    mov     x4, #10
    sdiv    x2, x2, x4
    sub     w3, w3, #1
    b       1b
2:  cbz     w3, 9f
    mov     x4, #10
    sdiv    x5, x2, x4
    msub    x6, x5, x4, x2
    cbnz    x6, 9f
    mov     x2, x5
    sub     w3, w3, #1
    b       2b
9:  str     x2, [x0]
    str     w3, [x1]
    ret

// calc_escalar: x0=mantissa w1=casas a acrescentar
// -> x0=mantissa*10^casas, w1=0 ok / 1 overflow
calc_escalar:
    cbz     w1, 8f
1:  mov     x2, #10
    mul     x3, x0, x2
    sdiv    x4, x3, x2
    cmp     x4, x0
    b.ne    9f
    mov     x0, x3
    sub     w1, w1, #1
    cbnz    w1, 1b
8:  mov     w1, #0
    ret
9:  mov     w1, #1
    ret

// calc_aplicar: acumulador = acumulador operador entrada
// (mantissas com expoente decimal; divisao inteira mantem
// o resto, como na v0.7)
calc_aplicar:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adr     x0, calc_operador
    ldr     w19, [x0]
    adr     x0, calc_acum
    ldr     x20, [x0]               // a mantissa
    adr     x0, calc_acum_exp
    ldr     w21, [x0]               // a exp
    adr     x0, calc_entrada
    ldr     x22, [x0]               // b mantissa
    adr     x0, calc_entrada_exp
    ldr     w23, [x0]               // b exp
    adr     x0, calc_tem_resto
    str     wzr, [x0]
    cmp     w19, #'+'
    b.eq    calc_ap_soma
    cmp     w19, #'-'
    b.eq    calc_ap_soma
    cmp     w19, #'*'
    b.eq    calc_ap_mul
    cmp     w19, #'/'
    b.eq    calc_ap_div
    b       calc_ap_fim
calc_ap_soma:
    // alinhar expoentes no maior
    cmp     w21, w23
    b.ge    1f
    mov     x0, x20
    sub     w1, w23, w21
    bl      calc_escalar
    cbnz    w1, calc_ap_overflow
    mov     x20, x0
    mov     w21, w23
    b       2f
1:  cmp     w23, w21
    b.ge    2f
    mov     x0, x22
    sub     w1, w21, w23
    bl      calc_escalar
    cbnz    w1, calc_ap_overflow
    mov     x22, x0
2:  cmp     w19, #'+'
    b.ne    3f
    adds    x20, x20, x22
    b.vs    calc_ap_overflow
    b       calc_ap_guardar
3:  subs    x20, x20, x22
    b.vs    calc_ap_overflow
    b       calc_ap_guardar
calc_ap_mul:
    mul     x24, x20, x22
    cbz     x22, 1f
    sdiv    x0, x24, x22
    cmp     x0, x20
    b.ne    calc_ap_overflow
1:  mov     x20, x24
    add     w21, w21, w23
    b       calc_ap_guardar
calc_ap_div:
    cbz     x22, calc_ap_div0
    cbnz    w21, 1f
    cbnz    w23, 1f
    // inteira: quociente + resto (v0.7)
    sdiv    x24, x20, x22
    msub    x0, x24, x22, x20
    adr     x1, calc_resto
    str     x0, [x1]
    cbz     x0, 2f
    adr     x1, calc_tem_resto
    mov     w0, #1
    str     w0, [x1]
2:  mov     x20, x24
    mov     w21, #0
    b       calc_ap_guardar
1:  // decimal: resultado com ate 6 casas
    // mantissa = a*10^(b_exp+6) / (b*10^a_exp), cancelando
    add     w24, w23, #6
    cmp     w24, w21
    b.lt    3f
    mov     x0, x20
    sub     w1, w24, w21
    bl      calc_escalar
    cbnz    w1, calc_ap_overflow
    mov     x20, x0
    b       4f
3:  mov     x0, x22
    sub     w1, w21, w24
    bl      calc_escalar
    cbnz    w1, calc_ap_overflow
    mov     x22, x0
4:  sdiv    x20, x20, x22
    mov     w21, #6
calc_ap_guardar:
    adr     x0, calc_acum
    str     x20, [x0]
    adr     x0, calc_acum_exp
    str     w21, [x0]
    bl      calc_normalizar_acum
    b       calc_ap_fim
calc_ap_div0:
    adr     x3, str_div0
    bl      calc_erro_definir
    b       calc_ap_fim
calc_ap_overflow:
    adr     x3, str_overflow
    bl      calc_erro_definir
calc_ap_fim:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// calc_fmt_valor: x0=mantissa w1=exp x2=buffer(>=40)
// -> x0=comprimento. Decimal com virgula (pt-BR):
// 5 exp1 -> "0,5"; 220 exp0 -> "220"; -123 exp2 -> "-1,23".
calc_fmt_valor:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    sub     sp, sp, #48             // digitos temporarios
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2                 // destino
    mov     x0, x19
    mov     x1, sp
    bl      ajuda_fmt_dec
    mov     x22, sp                 // digitos (sem sinal)
    ldrb    w0, [x22]
    cmp     w0, #'-'
    b.ne    1f
    add     x22, x22, #1
1:  mov     x0, x22
    bl      ajuda_strlen
    mov     w23, w0                 // n digitos
    mov     x24, #0                 // pos destino
    cmp     x19, #0
    b.ge    2f
    mov     w0, #'-'
    strb    w0, [x21, x24]
    add     x24, x24, #1
2:  cbz     w20, calc_fmt_inteiro
    sub     w4, w23, w20            // digitos inteiros
    cmp     w4, #0
    b.gt    3f
    mov     w0, #'0'
    strb    w0, [x21, x24]
    add     x24, x24, #1
    b       4f
3:  mov     w5, #0
31: cmp     w5, w4
    b.ge    4f
    ldrb    w0, [x22, x5]
    strb    w0, [x21, x24]
    add     x24, x24, #1
    add     w5, w5, #1
    b       31b
4:  mov     w0, #','
    strb    w0, [x21, x24]
    add     x24, x24, #1
    neg     w4, w4                  // zeros apos a virgula
41: cmp     w4, #0
    b.le    5f
    mov     w0, #'0'
    strb    w0, [x21, x24]
    add     x24, x24, #1
    sub     w4, w4, #1
    b       41b
5:  sub     w5, w23, w20            // primeiro fracionario
    cmp     w5, #0
    b.ge    6f
    mov     w5, #0
6:  cmp     w5, w23
    b.ge    calc_fmt_fim
    ldrb    w0, [x22, x5]
    strb    w0, [x21, x24]
    add     x24, x24, #1
    add     w5, w5, #1
    b       6b
calc_fmt_inteiro:
    mov     w5, #0
1:  cmp     w5, w23
    b.ge    2f
    ldrb    w0, [x22, x5]
    strb    w0, [x21, x24]
    add     x24, x24, #1
    add     w5, w5, #1
    b       1b
2:  adr     x0, calc_decimal        // "0," a digitar decimal
    ldr     w0, [x0]
    cbz     w0, calc_fmt_fim
    adr     x0, calc_digitando
    ldr     w0, [x0]
    cbz     w0, calc_fmt_fim
    mov     w0, #','
    strb    w0, [x21, x24]
    add     x24, x24, #1
calc_fmt_fim:
    strb    wzr, [x21, x24]
    mov     x0, x24
    add     sp, sp, #48
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// calc_erro_definir: x3=texto do erro
calc_erro_definir:
    adr     x4, calc_erro
    mov     w5, #1
    str     w5, [x4]
    adr     x4, calc_erro_ptr
    str     x3, [x4]
    ret

.section .rodata,"a",@progbits
calc_teclas_str: .ascii "C%B/789*456-123+N0.="
.section .bss,"aw",@nobits
calc_rotulo_buf: .space 8
.section .rodata,"a",@progbits
ck7: .asciz "7"
ck8: .asciz "8"
ck9: .asciz "9"
ckdiv: .asciz "/"
ck4: .asciz "4"
ck5: .asciz "5"
ck6: .asciz "6"
ckmul: .asciz "*"
ck1: .asciz "1"
ck2: .asciz "2"
ck3: .asciz "3"
cksub: .asciz "-"
ckc: .asciz "C"
ck0: .asciz "0"
ckeq: .asciz "="
ckadd: .asciz "+"
ckpct: .asciz "%"
ckdel: .asciz "<-"
ckneg: .asciz "+/-"
ckponto: .asciz ","
str_resto:    .asciz "resto"
str_div0:     .asciz "Erro: divis\343o por zero"
str_overflow: .asciz "Erro: overflow"

.section .data,"aw",@progbits
.align 3
calc_erro_ptr: .quad str_div0

.section .bss,"aw",@nobits
.align 3
calc_acum:      .quad 0
calc_entrada:   .quad 0
calc_resto:     .quad 0
calc_acum_exp:  .word 0
calc_entrada_exp: .word 0
calc_operador:  .word 0
calc_digitando: .word 0
calc_decimal:   .word 0
calc_percent_feito: .word 0
calc_erro:      .word 0
calc_tem_resto: .word 0
