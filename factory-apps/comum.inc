// comum.inc - base partilhada dos aplicativos de fabrica
// .pia do PiOS-ASM. Tudo assembly AArch64, so a API publica
// (docs/PIA.md): nenhum acesso a simbolos do kernel.
// Convencao local: x19 = tabela API dentro dos callbacks.
// Textos desenhados em Latin-1 (fonte do sistema).
// Desenvolvido por tiagoclc

.equ API_SAIR, 16
.equ API_REDIMENSAO_PEDIR, 24
.equ API_RETANGULO, 32
.equ API_PIXEL, 40
.equ API_TEXTO, 48
.equ API_LIMPAR, 56
.equ API_BOTAO, 64
.equ API_ALTERNADOR, 72
.equ API_DESLIZANTE, 80
.equ API_PROGRESSO, 88
.equ API_PAINEL, 96
.equ API_LARGURA_TEXTO, 104
.equ API_LER_TECLA, 112
.equ API_LER_RATO, 120
.equ API_ARQUIVO_LER, 128
.equ API_ARQUIVO_GRAVAR, 136
.equ API_ARQUIVO_APAGAR, 144
.equ API_PASTA_CRIAR, 152
.equ API_LISTAR_PASTA, 160
.equ API_ARQUIVO_INFO, 168
.equ API_SOM_TOM, 176
.equ API_SOM_CLIQUE, 184
.equ API_VOLUME_DEFINIR, 192
.equ API_VOLUME_OBTER, 200
.equ API_NOTA_LIGAR, 208
.equ API_NOTA_DESLIGAR, 216
.equ API_SOM_AMOSTRAS, 224
.equ API_SOM_PARAR, 232
.equ API_TEMPO_MS, 240
.equ API_DORMIR_MS, 248
.equ API_RELOGIO, 256
.equ API_REDE_ESTADO, 264
.equ API_NOTIFICACAO, 352
.equ API_JANELA_ORIGEM, 360
.equ API_RELOGIO_AJUSTAR, 368
.equ API_DATA_OBTER, 376
.equ API_DATA_DEFINIR_BASE, 384
.equ API_MENU_CONTEXTUAL, 392
.equ API_COPIAR_TEXTO, 400
.equ API_COLAR_TEXTO, 408

.equ COR_TINTA, 0x0017323B
.equ COR_SUAVE, 0x005F747A
.equ COR_PAPEL, 0x00F2EDE3
.equ COR_BRANCO, 0x00FFFFFF
.equ COR_PETROLEO, 0x000E4A5A
.equ COR_PETROLEO_CLARO, 0x0017708A
.equ COR_AMBAR, 0x00E88B3A
.equ COR_AMBAR_CLARO, 0x00FFC65C
.equ COR_VERDE, 0x001E7A4F
.equ COR_CORAL, 0x00D94F3D
.equ COR_PAINEL_ESCURO, 0x0010262F
.equ COR_BORDA, 0x00D8D2C4
.equ COR_CINZA, 0x009FB0B4

.equ TEXTO_PEQUENO, 0
.equ TEXTO_CORPO, 1
.equ TEXTO_TITULO, 2

.equ BOTAO_PRIMARIO, 0
.equ BOTAO_SECUNDARIO, 1
.equ BOTAO_DESTRUTIVO, 2
.equ BOTAO_DESTAQUE, 3
.equ BOTAO_FANTASMA_ESCURO, 4
.equ BOTAO_FANTASMA_CLARO, 5

.macro CALLAPI offset
    ldr     x9, [x19, #\offset]
    blr     x9
.endm

// ajuda_fmt_dec: x0=valor com sinal, x1=buffer (>=24)
// -> x0=comprimento. Sem chamar a API.
ajuda_fmt_dec:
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
4:  mov     x0, #0
5:  ldrb    w5, [x3, x0]
    strb    w5, [x1, x0]
    cbz     w5, 6f
    add     x0, x0, #1
    b       5b
6:  ret

// ajuda_strlen: x0=str -> x0=comprimento
ajuda_strlen:
    mov     x1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     x1, x1, #1
    b       1b
2:  mov     x0, x1
    ret

// ajuda_texto_centrado: w0=centro_x w1=y x2=str w3=cor
// w4=tamanho; x19=api. Preserva x19-x28.
ajuda_texto_centrado:
    stp     x20, x21, [sp, #-48]!
    stp     x22, x23, [sp, #16]
    str     x30, [sp, #32]
    mov     w20, w0
    mov     w21, w1
    mov     x22, x2
    mov     w23, w3
    str     w4, [sp, #40]
    mov     x0, x2
    mov     w1, w4
    CALLAPI API_LARGURA_TEXTO
    lsr     w0, w0, #1
    sub     w0, w20, w0
    mov     w1, w21
    mov     x2, x22
    mov     w3, w23
    ldr     w4, [sp, #40]
    CALLAPI API_TEXTO
    ldp     x22, x23, [sp, #16]
    ldr     x30, [sp, #32]
    ldp     x20, x21, [sp], #48
    ret

// ajuda_texto_direita: w0=direita_x w1=y x2=str w3=cor
// w4=tamanho; x19=api.
ajuda_texto_direita:
    stp     x20, x21, [sp, #-48]!
    stp     x22, x23, [sp, #16]
    str     x30, [sp, #32]
    mov     w20, w0
    mov     w21, w1
    mov     x22, x2
    mov     w23, w3
    str     w4, [sp, #40]
    mov     x0, x2
    mov     w1, w4
    CALLAPI API_LARGURA_TEXTO
    sub     w0, w20, w0
    mov     w1, w21
    mov     x2, x22
    mov     w3, w23
    ldr     w4, [sp, #40]
    CALLAPI API_TEXTO
    ldp     x22, x23, [sp, #16]
    ldr     x30, [sp, #32]
    ldp     x20, x21, [sp], #48
    ret

// ajuda_circulo: w0=cx w1=cy w2=raio w3=cor; x19=api.
// A API publica nao tem circulo: desenha por linhas com
// retangulos (sem serrilha grosseira: meia-largura por
// linha via raiz inteira aproximada por busca).
ajuda_circulo:
    stp     x20, x21, [sp, #-64]!
    stp     x22, x23, [sp, #16]
    stp     x24, x25, [sp, #32]
    str     x30, [sp, #48]
    mov     w20, w0                 // cx
    mov     w21, w1                 // cy
    mov     w22, w2                 // r
    mov     w23, w3                 // cor
    neg     w24, w22                // dy
1:  cmp     w24, w22
    b.gt    9f
    mul     w0, w22, w22
    mul     w1, w24, w24
    sub     w0, w0, w1              // r^2-dy^2
    // dx = maior valor com dx*dx <= w0 (busca a partir de r)
    mov     w25, w22
2:  mul     w1, w25, w25
    cmp     w1, w0
    b.le    3f
    sub     w25, w25, #1
    b       2b
3:  sub     w0, w20, w25
    add     w1, w21, w24
    lsl     w2, w25, #1
    add     w2, w2, #1
    mov     w3, #1
    mov     w4, w23
    CALLAPI API_RETANGULO
    add     w24, w24, #1
    b       1b
9:  ldr     x30, [sp, #48]
    ldp     x24, x25, [sp, #32]
    ldp     x22, x23, [sp, #16]
    ldp     x20, x21, [sp], #64
    ret

// ajuda_linha: w0=x0 w1=y0 w2=x1 w3=y1 w4=cor w5=espessura
// (1..4); x19=api. Bresenham com quadrados pequenos.
ajuda_linha:
    stp     x20, x21, [sp, #-96]!
    stp     x22, x23, [sp, #16]
    stp     x24, x25, [sp, #32]
    stp     x26, x27, [sp, #48]
    str     x30, [sp, #64]
    mov     w20, w0                 // x
    mov     w21, w1                 // y
    mov     w22, w2                 // x1
    mov     w23, w3                 // y1
    mov     w24, w4                 // cor
    mov     w25, w5                 // espessura
    sub     w0, w22, w20
    cmp     w0, #0
    b.ge    1f
    neg     w0, w0
    mov     w26, #-1                // sx
    b       2f
1:  mov     w26, #1
2:  str     w0, [sp, #72]           // dx
    sub     w0, w23, w21
    cmp     w0, #0
    b.ge    1f
    neg     w0, w0
    mov     w27, #-1                // sy
    b       2f
1:  mov     w27, #1
2:  neg     w0, w0                  // -dy
    ldr     w1, [sp, #72]
    add     w1, w1, w0              // erro = dx-dy
    str     w1, [sp, #76]
    str     w0, [sp, #72]           // guarda -dy (dx relido)
    // dx fica em registo dedicado via pilha extra:
    sub     w0, w22, w20
    cmp     w0, #0
    b.ge    1f
    neg     w0, w0
1:  str     w0, [sp, #80]           // dx (fora do x30@64)
ajuda_linha_loop:
    lsr     w0, w25, #1
    sub     w0, w20, w0
    lsr     w1, w25, #1
    sub     w1, w21, w1
    mov     w2, w25
    mov     w3, w25
    mov     w4, w24
    CALLAPI API_RETANGULO
    cmp     w20, w22
    b.ne    1f
    cmp     w21, w23
    b.eq    9f
1:  ldr     w0, [sp, #76]           // erro
    lsl     w1, w0, #1              // e2
    ldr     w2, [sp, #72]           // -dy
    cmp     w1, w2
    b.le    2f
    add     w0, w0, w2
    str     w0, [sp, #76]
    add     w20, w20, w26
2:  ldr     w2, [sp, #80]           // dx
    cmp     w1, w2
    b.ge    ajuda_linha_loop
    ldr     w0, [sp, #76]
    add     w0, w0, w2
    str     w0, [sp, #76]
    add     w21, w21, w27
    b       ajuda_linha_loop
9:  ldr     x30, [sp, #64]
    ldp     x26, x27, [sp, #48]
    ldp     x24, x25, [sp, #32]
    ldp     x22, x23, [sp, #16]
    ldp     x20, x21, [sp], #96
    ret
