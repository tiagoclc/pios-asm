// campo-minado.S - aplicativo de fabrica "Campo Minado"
// (.pia, assembly, so API publica). 9x9, 10 minas, primeira
// casa segura, clique revela, botao direito ou f marca
// bandeira na casa sob o rato, n ou botao = novo jogo:
// mesmo comportamento do modulo interno da v0.7.
// Desenvolvido por tiagoclc
.section .text,"ax",@progbits
.global pia_entrada
.include "comum.inc"

.equ MN_GX, 42                      // origem da grelha
.equ MN_GY, 64
.equ MN_CELULA, 40
.equ MN_MINAS, 10

pia_entrada:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     w0, #444
    str     w0, [x3, #4]
    mov     w0, #516
    str     w0, [x3, #8]
    mov     w0, #424
    str     w0, [x3, #12]
    mov     w0, #476
    str     w0, [x3, #16]
    adr     x0, mn_desenhar
    str     x0, [x3, #32]
    adr     x0, mn_clique
    str     x0, [x3, #40]
    adr     x0, mn_tecla
    str     x0, [x3, #48]
    // semente do gerador: tempo de atividade (API publica)
    CALLAPI API_TEMPO_MS
    orr     x0, x0, #1
    adr     x1, mn_semente
    str     x0, [x1]
    bl      mn_novo_jogo
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

mn_novo_jogo:
    adr     x0, mn_mina
    mov     w1, #0
1:  cmp     w1, #81
    b.ge    2f
    strb    wzr, [x0, x1]
    adr     x2, mn_revelada
    strb    wzr, [x2, x1]
    adr     x2, mn_bandeira
    strb    wzr, [x2, x1]
    add     w1, w1, #1
    b       1b
2:  adr     x0, mn_estado
    str     wzr, [x0]               // 0 jogando 1 ganhou 2 perdeu
    adr     x0, mn_colocadas
    str     wzr, [x0]
    adr     x0, mn_reveladas
    str     wzr, [x0]
    adr     x0, mn_bandeiras
    str     wzr, [x0]
    ret

// mn_aleatorio: xorshift64 sobre a semente -> x0
mn_aleatorio:
    adr     x0, mn_semente
    ldr     x1, [x0]
    cbnz    x1, 1f
    ldr     x1, =0x9E3779B97F4A7C15
1:  lsl     x2, x1, #13
    eor     x1, x1, x2
    lsr     x2, x1, #7
    eor     x1, x1, x2
    lsl     x2, x1, #17
    eor     x1, x1, x2
    str     x1, [x0]
    mov     x0, x1
    ret

// mn_vizinha_ou_igual: w0,w1 indices -> w0=1 se vizinhas/igual
mn_vizinha_ou_igual:
    mov     w2, #9
    udiv    w3, w0, w2
    msub    w4, w3, w2, w0          // x0,y0 = w4,w3
    udiv    w5, w1, w2
    msub    w6, w5, w2, w1          // x1,y1 = w6,w5
    sub     w4, w4, w6
    cmp     w4, #0
    b.ge    1f
    neg     w4, w4
1:  cmp     w4, #1
    b.gt    2f
    sub     w3, w3, w5
    cmp     w3, #0
    b.ge    3f
    neg     w3, w3
3:  cmp     w3, #1
    b.gt    2f
    mov     w0, #1
    ret
2:  mov     w0, #0
    ret

// mn_colocar: w0=indice seguro (primeiro clique)
mn_colocar:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     w20, #0
1:  cmp     w20, #MN_MINAS
    b.ge    9f
    bl      mn_aleatorio
    mov     x1, #81
    udiv    x2, x0, x1
    msub    w21, w2, w1, w0         // candidato 0..80
    mov     w0, w21
    mov     w1, w19
    bl      mn_vizinha_ou_igual
    cbnz    w0, 1b
    adr     x0, mn_mina
    ldrb    w1, [x0, x21]
    cbnz    w1, 1b
    mov     w1, #1
    strb    w1, [x0, x21]
    add     w20, w20, #1
    b       1b
9:  adr     x0, mn_colocadas
    mov     w1, #1
    str     w1, [x0]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mn_contar: w0=indice -> w0=minas vizinhas
mn_contar:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w2, #9
    udiv    w20, w19, w2            // linha
    msub    w21, w20, w2, w19       // coluna
    mov     w22, #0
    mov     w23, #-1
1:  cmp     w23, #1
    b.gt    9f
    mov     w24, #-1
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
    adr     x0, mn_mina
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

// mn_revelar: w0=indice, expansao iterativa das casas vazias
mn_revelar:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adr     x1, mn_pilha
    strb    w0, [x1]
    mov     w19, #1
mn_revelar_ciclo:
    cbz     w19, mn_revelar_fim
    sub     w19, w19, #1
    adr     x1, mn_pilha
    ldrb    w20, [x1, x19]
    adr     x1, mn_revelada
    ldrb    w0, [x1, x20]
    cbnz    w0, mn_revelar_ciclo
    adr     x1, mn_bandeira
    ldrb    w0, [x1, x20]
    cbnz    w0, mn_revelar_ciclo
    adr     x1, mn_revelada
    mov     w0, #1
    strb    w0, [x1, x20]
    adr     x1, mn_reveladas
    ldr     w0, [x1]
    add     w0, w0, #1
    str     w0, [x1]
    mov     w0, w20
    bl      mn_contar
    cbnz    w0, mn_revelar_ciclo
    mov     w2, #9
    udiv    w21, w20, w2
    msub    w22, w21, w2, w20
    mov     w23, #-1
1:  cmp     w23, #1
    b.gt    mn_revelar_ciclo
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
    adr     x0, mn_revelada
    ldrb    w0, [x0, x1]
    cbnz    w0, 4f
    cmp     w19, #200
    b.ge    4f
    adr     x0, mn_pilha
    strb    w1, [x0, x19]
    add     w19, w19, #1
4:  add     w24, w24, #1
    b       2b
3:  add     w23, w23, #1
    b       1b
mn_revelar_fim:
    adr     x0, mn_reveladas
    ldr     w0, [x0]
    cmp     w0, #71                 // 81-10
    b.lt    9f
    adr     x0, mn_estado
    mov     w1, #1
    str     w1, [x0]
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mn_casa: w0=x w1=y (conteudo) -> w0=indice ou -1
mn_casa:
    sub     w0, w0, #MN_GX
    cmp     w0, #0
    b.lt    9f
    sub     w1, w1, #MN_GY
    cmp     w1, #0
    b.lt    9f
    mov     w2, #MN_CELULA
    udiv    w0, w0, w2
    udiv    w1, w1, w2
    cmp     w0, #9
    b.ge    9f
    cmp     w1, #9
    b.ge    9f
    mov     w2, #9
    mul     w1, w1, w2
    add     w0, w1, w0
    ret
9:  mov     w0, #-1
    ret

// mn_jogar: w0=indice w1=direito(1=bandeira)
mn_jogar:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adr     x0, mn_estado
    ldr     w0, [x0]
    cbnz    w0, 9f                  // jogo acabado
    cbnz    w20, mn_bandeira_alternar
    adr     x0, mn_bandeira
    ldrb    w0, [x0, x19]
    cbnz    w0, 9f
    adr     x0, mn_revelada
    ldrb    w0, [x0, x19]
    cbnz    w0, 9f
    adr     x0, mn_colocadas
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, w19
    bl      mn_colocar
1:  adr     x0, mn_mina
    ldrb    w0, [x0, x19]
    cbz     w0, 2f
    adr     x0, mn_estado
    mov     w1, #2
    str     w1, [x0]
    adr     x0, mn_revelada
    mov     w1, #1
    strb    w1, [x0, x19]
    b       9f
2:  mov     w0, w19
    bl      mn_revelar
    b       9f
mn_bandeira_alternar:
    adr     x0, mn_revelada
    ldrb    w0, [x0, x19]
    cbnz    w0, 9f
    adr     x0, mn_bandeira
    ldrb    w1, [x0, x19]
    eor     w1, w1, #1
    strb    w1, [x0, x19]
    adr     x0, mn_bandeiras
    ldr     w2, [x0]
    cbz     w1, 1f
    add     w2, w2, #1
    b       2f
1:  sub     w2, w2, #1
2:  str     w2, [x0]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// clique(api, x, y, botao, pressionado)
mn_clique:
    stp     x19, x30, [sp, #-32]!
    str     w3, [sp, #16]           // botao
    cbz     w4, 9f
    // botao Novo jogo: (38,14) 132x36, alinhado ao painel
    cmp     w2, #14
    b.lt    1f
    cmp     w2, #50
    b.ge    1f
    cmp     w1, #38
    b.lt    9f
    cmp     w1, #170
    b.ge    9f
    bl      mn_novo_jogo
    mov     w0, #1
    b       8f
1:  mov     w0, w1
    mov     w1, w2
    bl      mn_casa
    cmp     w0, #0
    b.lt    9f
    adr     x1, mn_ultima_casa
    str     w0, [x1]
    ldr     w1, [sp, #16]
    cmp     w1, #0
    cset    w1, ne                  // direito = bandeira
    bl      mn_jogar
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #32
    ret

// tecla(api, tecla): n novo jogo, f bandeira sob o rato
mn_tecla:
    stp     x19, x30, [sp, #-48]!
    mov     x19, x0
    cmp     w1, #'n'
    b.eq    1f
    cmp     w1, #'N'
    b.ne    2f
1:  bl      mn_novo_jogo
    mov     w0, #1
    b       9f
2:  cmp     w1, #'f'
    b.eq    3f
    cmp     w1, #'F'
    b.ne    8f
3:  // casa sob o rato: rato absoluto - origem do conteudo
    sub     sp, sp, #32
    mov     x0, sp
    CALLAPI API_LER_RATO            // x,y,botoes absolutos
    add     x0, sp, #16
    CALLAPI API_JANELA_ORIGEM       // origem do conteudo
    ldr     w0, [sp]
    ldr     w1, [sp, #16]
    sub     w0, w0, w1
    ldr     w1, [sp, #4]
    ldr     w2, [sp, #20]
    sub     w1, w1, w2
    add     sp, sp, #32
    bl      mn_casa
    cmp     w0, #0
    b.ge    4f
    adr     x0, mn_ultima_casa      // fora da grelha: ultima
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    8f
4:
    mov     w1, #1
    bl      mn_jogar
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldp     x19, x30, [sp], #48
    ret

// desenhar(api, largura, altura)
mn_desenhar:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    sub     sp, sp, #32
    mov     x19, x0
    ldr     w0, =COR_PAPEL
    CALLAPI API_LIMPAR
    // Cabecalho alinhado ao painel da grelha (38..406):
    // [Novo jogo] estado centrado no espaco livre [Minas: N]
    // Larguras medidas pelo texto real (API_LARGURA_TEXTO),
    // nunca fixas: nada sobreposto nem colado as bordas.
    mov     w0, #38
    mov     w1, #14
    mov     w2, #132
    mov     w3, #36
    adr     x4, str_novo
    mov     w5, #BOTAO_DESTAQUE
    CALLAPI API_BOTAO
    // capsula das minas: largura = "Minas:" + "10" + respiro
    adr     x0, str_minas
    mov     w1, #TEXTO_CORPO
    CALLAPI API_LARGURA_TEXTO
    str     w0, [sp, #16]           // largura "Minas:"
    adr     x0, str_dez
    mov     w1, #TEXTO_CORPO
    CALLAPI API_LARGURA_TEXTO
    str     w0, [sp, #20]           // largura "10"
    ldr     w1, [sp, #16]
    add     w0, w0, w1
    add     w0, w0, #36             // 12+8+16 de respiro
    str     w0, [sp, #24]           // largura capsula
    mov     w1, #406
    sub     w0, w1, w0
    str     w0, [sp, #28]           // x capsula
    mov     w1, #14
    ldr     w2, [sp, #24]
    mov     w3, #36
    ldr     w4, =COR_PAINEL_ESCURO
    CALLAPI API_RETANGULO
    ldr     w0, [sp, #28]
    add     w0, w0, #12
    mov     w1, #23
    adr     x2, str_minas
    ldr     w3, =COR_BRANCO
    mov     w4, #TEXTO_CORPO
    CALLAPI API_TEXTO
    adr     x0, mn_bandeiras
    ldr     w0, [x0]
    mov     w1, #MN_MINAS
    sub     w0, w1, w0
    sxtw    x0, w0
    mov     x1, sp
    bl      ajuda_fmt_dec
    mov     w0, #394                // direita, 12 de respiro
    mov     w1, #23
    mov     x2, sp
    ldr     w3, =COR_AMBAR_CLARO
    mov     w4, #TEXTO_CORPO
    bl      ajuda_texto_direita
    // estado: centrado entre o botao e a capsula; se nao
    // couber em corpo, desce para pequeno (sem sobrepor)
    adr     x0, mn_estado
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    adr     x2, str_jogando
    ldr     w24, =COR_PETROLEO_CLARO
    b       3f
1:  adr     x2, str_ganhou
    ldr     w24, =COR_VERDE
    b       3f
2:  adr     x2, str_perdeu
    ldr     w24, =COR_CORAL
3:  str     x2, [sp, #8]           // texto do estado
    mov     x0, x2
    mov     w1, #TEXTO_CORPO
    CALLAPI API_LARGURA_TEXTO
    ldr     w1, [sp, #28]           // x capsula
    sub     w1, w1, #182            // espaco livre (170+12)
    add     w0, w0, #16             // margem: medida subestima
    cmp     w0, w1
    b.le    4f
    ldr     x0, [sp, #8]
    mov     w1, #TEXTO_PEQUENO
    CALLAPI API_LARGURA_TEXTO
    mov     w4, #TEXTO_PEQUENO
    mov     w1, #25
    b       5f
4:  mov     w4, #TEXTO_CORPO
    mov     w1, #23
5:  ldr     w2, [sp, #28]
    sub     w2, w2, #182            // espaco livre
    sub     w2, w2, w0
    asr     w2, w2, #1
    add     w0, w2, #182            // x centrado
    ldr     x2, [sp, #8]
    mov     w3, w24
    CALLAPI API_TEXTO
    // painel da grelha
    mov     w0, #38
    mov     w1, #60
    mov     w2, #368
    mov     w3, #368
    CALLAPI API_PAINEL
    mov     w20, #0                 // indice
mn_celula_ciclo:
    cmp     w20, #81
    b.ge    mn_desenhar_fim
    mov     w2, #9
    udiv    w21, w20, w2            // linha
    msub    w22, w21, w2, w20       // coluna
    mov     w0, #MN_CELULA
    mul     w23, w22, w0
    add     w23, w23, #MN_GX        // x
    mul     w24, w21, w0
    add     w24, w24, #MN_GY        // y
    adr     x0, mn_revelada
    ldrb    w25, [x0, x20]
    adr     x0, mn_mina
    ldrb    w26, [x0, x20]
    // face da casa
    cbnz    w25, 1f
    adr     x0, mn_estado
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    2f
    cbz     w26, 2f
    b       mn_face_mina
2:  mov     w0, w23
    mov     w1, w24
    mov     w2, #38
    mov     w3, #38
    ldr     w4, =COR_PETROLEO
    CALLAPI API_RETANGULO
    add     w0, w23, #3
    add     w1, w24, #2
    mov     w2, #32
    mov     w3, #9
    ldr     w4, =COR_PETROLEO_CLARO
    CALLAPI API_RETANGULO
    b       mn_conteudo
1:  cbz     w26, 4f
mn_face_mina:
    mov     w0, w23
    mov     w1, w24
    mov     w2, #38
    mov     w3, #38
    ldr     w4, =COR_CORAL
    CALLAPI API_RETANGULO
    b       mn_conteudo
4:  mov     w0, w23
    mov     w1, w24
    mov     w2, #38
    mov     w3, #38
    ldr     w4, =0x00EFE9DA
    CALLAPI API_RETANGULO
mn_conteudo:
    adr     x0, mn_bandeira
    ldrb    w0, [x0, x20]
    cbz     w0, 5f
    cbnz    w25, 5f
    mov     w0, w23
    mov     w1, w24
    bl      mn_desenhar_bandeira
    b       mn_celula_seguinte
5:  cbz     w26, 6f
    cbnz    w25, 7f
    adr     x0, mn_estado
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    mn_celula_seguinte
7:  mov     w0, w23
    mov     w1, w24
    bl      mn_desenhar_mina
    b       mn_celula_seguinte
6:  cbz     w25, mn_celula_seguinte
    mov     w0, w20
    bl      mn_contar
    cbz     w0, mn_celula_seguinte
    str     w0, [sp, #24]
    add     w0, w0, #'0'
    strb    w0, [sp]
    strb    wzr, [sp, #1]
    add     w0, w23, #19
    add     w1, w24, #9
    mov     x2, sp
    ldr     w0, [sp, #24]
    adr     x3, mn_cores_numero
    sub     w4, w0, #1
    ldr     w3, [x3, w4, uxtw #2]
    add     w0, w23, #19
    mov     w4, #TEXTO_TITULO
    bl      ajuda_texto_centrado
mn_celula_seguinte:
    add     w20, w20, #1
    b       mn_celula_ciclo
mn_desenhar_fim:
    mov     w0, #38
    mov     w1, #440
    adr     x2, str_ajuda
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     w0, #38
    mov     w1, #462
    adr     x2, str_ajuda2
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     w0, #0
    add     sp, sp, #32
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mn_desenhar_bandeira: w0=x w1=y da casa; x19=api
mn_desenhar_bandeira:
    stp     x20, x21, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w20, w0
    mov     w21, w1
    add     w0, w20, #17
    add     w1, w21, #8
    mov     w2, #3
    mov     w3, #22
    ldr     w4, =COR_TINTA
    CALLAPI API_RETANGULO
    add     w0, w20, #20
    add     w1, w21, #8
    mov     w2, #12
    mov     w3, #4
    ldr     w4, =COR_CORAL
    CALLAPI API_RETANGULO
    add     w0, w20, #20
    add     w1, w21, #12
    mov     w2, #9
    mov     w3, #4
    ldr     w4, =COR_CORAL
    CALLAPI API_RETANGULO
    add     w0, w20, #20
    add     w1, w21, #16
    mov     w2, #6
    mov     w3, #3
    ldr     w4, =COR_CORAL
    CALLAPI API_RETANGULO
    add     w0, w20, #12
    add     w1, w21, #30
    mov     w2, #14
    mov     w3, #3
    ldr     w4, =COR_TINTA
    CALLAPI API_RETANGULO
    ldr     x30, [sp, #16]
    ldp     x20, x21, [sp], #32
    ret

// mn_desenhar_mina: w0=x w1=y da casa; x19=api
mn_desenhar_mina:
    stp     x20, x21, [sp, #-48]!
    stp     x22, x23, [sp, #16]
    str     x30, [sp, #32]
    add     w20, w0, #19            // cx
    add     w21, w1, #19            // cy
    sub     w0, w20, #12
    mov     w1, w21
    add     w2, w20, #12
    mov     w3, w21
    mov     w4, #0
    mov     w5, #2
    bl      ajuda_linha
    mov     w0, w20
    sub     w1, w21, #12
    mov     w2, w20
    add     w3, w21, #12
    mov     w4, #0
    mov     w5, #2
    bl      ajuda_linha
    sub     w0, w20, #9
    sub     w1, w21, #9
    add     w2, w20, #9
    add     w3, w21, #9
    mov     w4, #0
    mov     w5, #2
    bl      ajuda_linha
    sub     w0, w20, #9
    add     w1, w21, #9
    add     w2, w20, #9
    sub     w3, w21, #9
    mov     w4, #0
    mov     w5, #2
    bl      ajuda_linha
    mov     w0, w20
    mov     w1, w21
    mov     w2, #10
    mov     w3, #0
    bl      ajuda_circulo
    sub     w0, w20, #4
    sub     w1, w21, #4
    mov     w2, #2
    ldr     w3, =COR_BRANCO
    bl      ajuda_circulo
    ldr     x30, [sp, #32]
    ldp     x22, x23, [sp, #16]
    ldp     x20, x21, [sp], #48
    ret

.section .rodata,"a",@progbits
str_novo:    .asciz "Novo jogo"
str_jogando: .asciz "Jogando"
str_ganhou:  .asciz "Voc\352 ganhou!"
str_perdeu:  .asciz "Boom! Voc\352 perdeu"
str_minas:   .asciz "Minas:"
str_dez:     .asciz "10"
str_ajuda:   .asciz "Clique revela. Bot\343o direito: bandeira."
str_ajuda2:  .asciz "n: novo jogo. Primeira casa \351 segura."
.align 2
mn_cores_numero:                    // 1..8
    .word 0x0020508A, 0x001E7A4F, 0x00D94F3D, 0x005A2E7A
    .word 0x00A93424, 0x001E6E7A, 0x0017323B, 0x005F747A

.section .data,"aw",@progbits
.align 2
mn_ultima_casa: .word -1

.section .bss,"aw",@nobits
.align 3
mn_semente:    .quad 0
mn_estado:     .word 0
mn_colocadas:  .word 0
mn_reveladas:  .word 0
mn_bandeiras:  .word 0
mn_mina:       .space 81
mn_revelada:   .space 81
mn_bandeira:   .space 81
mn_pilha:      .space 256
