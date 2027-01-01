// editor.S - aplicativo de fabrica "Editor de Texto"
// (.pia, assembly, so API publica). Buffer de 8192 bytes,
// numeros de linha, cursor, rolagem, Abrir/Salvar no
// arquivo atual (padrao nota.txt). O Gerenciador de
// arquivos pede a abertura de um arquivo gravando o
// caminho em /.editor-abrir.txt; o editor le esse pedido
// ao abrir e a cada segundo (tick), como fazia o modulo
// interno da v0.7 ao receber o arquivo do gerenciador.
// Desenvolvido por tiagoclc
.section .text,"ax",@progbits
.global pia_entrada
.include "comum.inc"

.equ ED_TAM_BUFFER, 8192
.equ ED_X_TEXTO, 56
.equ ED_Y_TEXTO, 56
.equ ED_ALT_LINHA, 18

pia_entrada:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w0, #684
    str     w0, [x3, #4]
    mov     w0, #476
    str     w0, [x3, #8]
    mov     w0, #464
    str     w0, [x3, #12]
    mov     w0, #316
    str     w0, [x3, #16]
    mov     w0, #1
    str     w0, [x3, #20]           // tick (pedidos de abertura)
    adr     x0, ed_desenhar
    str     x0, [x3, #32]
    adr     x0, ed_clique
    str     x0, [x3, #40]
    adr     x0, ed_tecla
    str     x0, [x3, #48]
    adr     x0, ed_tick
    str     x0, [x3, #72]
    adr     x0, ed_roda
    str     x0, [x3, #80]           // roda do mouse
    // arquivo padrao
    adr     x0, ed_arquivo
    adr     x1, str_padrao
    bl      ed_copiar
    adr     x0, str_status_inicial
    adr     x1, ed_status
    str     x0, [x1]
    bl      ed_verificar_pedido     // pode trocar o arquivo
    mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ed_copiar: x0=destino(>=128) x1=origem
ed_copiar:
    mov     x2, #0
1:  cmp     x2, #127
    b.ge    2f
    ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    cbz     w3, 3f
    add     x2, x2, #1
    b       1b
2:  strb    wzr, [x0, x2]
3:  ret

// ed_igual: x0,x1 strings -> w0=1 se iguais
ed_igual:
    mov     x2, #0
1:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    2f
    cbz     w3, 3f
    add     x2, x2, #1
    b       1b
3:  mov     w0, #1
    ret
2:  mov     w0, #0
    ret

// ed_verificar_pedido: x19=api -> w0=1 se abriu arquivo novo
ed_verificar_pedido:
    stp     x20, x30, [sp, #-16]!
    adr     x0, str_pedido
    adr     x1, ed_pedido_buf
    mov     w2, #127
    CALLAPI API_ARQUIVO_LER
    cmp     w0, #0
    b.le    9f
    cmp     w0, #127
    b.le    1f
    mov     w0, #127
1:  adr     x1, ed_pedido_buf
    strb    wzr, [x1, x0]
    // tirar quebra de linha final
    cbz     w0, 9f
    sub     w0, w0, #1
    ldrb    w2, [x1, x0]
    cmp     w2, #10
    b.ne    2f
    strb    wzr, [x1, x0]
2:  adr     x0, str_pedido
    CALLAPI API_ARQUIVO_APAGAR      // pedido consumido
    adr     x0, ed_pedido_buf
    ldrb    w0, [x0]
    cbz     w0, 9f
    adr     x0, ed_pedido_buf
    adr     x1, ed_ultimo_pedido
    bl      ed_igual
    cbnz    w0, 9f                  // mesmo pedido: nada a fazer
    adr     x0, ed_ultimo_pedido
    adr     x1, ed_pedido_buf
    bl      ed_copiar
    adr     x0, ed_arquivo
    adr     x1, ed_pedido_buf
    bl      ed_copiar
    bl      ed_abrir
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x20, x30, [sp], #16
    ret

// tick: verificar pedido de abertura ~1x/s
ed_tick:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adr     x0, ed_tick_n
    ldr     w1, [x0]
    add     w1, w1, #1
    cmp     w1, #20
    b.lt    1f
    str     wzr, [x0]
    bl      ed_verificar_pedido
    b       2f
1:  str     w1, [x0]
    mov     w0, #0
2:  ldp     x19, x30, [sp], #16
    ret

// ed_abrir: ler ed_arquivo para o buffer; x19=api
ed_abrir:
    stp     x30, xzr, [sp, #-16]!
    adr     x0, ed_arquivo
    adr     x1, ed_buffer
    mov     w2, #(ED_TAM_BUFFER-1)
    CALLAPI API_ARQUIVO_LER
    cmp     w0, #0
    b.lt    1f
    adr     x1, ed_tamanho
    str     w0, [x1]
    adr     x1, ed_cursor
    str     wzr, [x1]
    adr     x1, ed_rolagem
    str     wzr, [x1]
    adr     x0, str_aberto
    b       2f
1:  adr     x0, str_erro_abrir
2:  adr     x1, ed_status
    str     x0, [x1]
    ldp     x30, xzr, [sp], #16
    ret

// ed_salvar: gravar buffer em ed_arquivo; x19=api
ed_salvar:
    stp     x30, xzr, [sp, #-16]!
    adr     x0, ed_arquivo
    adr     x1, ed_buffer
    adr     x2, ed_tamanho
    ldr     w2, [x2]
    CALLAPI API_ARQUIVO_GRAVAR
    cbz     w0, 1f
    adr     x0, str_erro_salvar
    b       2f
1:  adr     x0, str_salvo
2:  adr     x1, ed_status
    str     x0, [x1]
    ldp     x30, xzr, [sp], #16
    ret

// ed_linha_coluna: -> w0=linha w1=coluna (em caracteres)
ed_linha_coluna:
    adr     x2, ed_buffer
    adr     x3, ed_cursor
    ldr     w3, [x3]
    mov     w0, #0
    mov     w1, #0
    mov     w4, #0
1:  cmp     w4, w3
    b.ge    9f
    ldrb    w5, [x2, x4]
    add     w4, w4, #1
    cmp     w5, #10
    b.ne    2f
    add     w0, w0, #1
    mov     w1, #0
    b       1b
2:  // byte de continuacao UTF-8 nao conta coluna
    and     w6, w5, #0xC0
    cmp     w6, #0x80
    b.eq    1b
    add     w1, w1, #1
    b       1b
9:  ret

// ed_ajustar_rolagem: cursor visivel
ed_ajustar_rolagem:
    stp     x30, xzr, [sp, #-16]!
    bl      ed_linha_coluna
    adr     x1, ed_rolagem
    ldr     w2, [x1]
    cmp     w0, w2
    b.ge    1f
    str     w0, [x1]
    b       9f
1:  adr     x3, ed_linhas_visiveis
    ldr     w3, [x3]
    cbz     w3, 9f
    add     w2, w2, w3
    cmp     w0, w2
    b.lt    9f
    sub     w0, w0, w3
    add     w0, w0, #1
    str     w0, [x1]
9:  ldp     x30, xzr, [sp], #16
    ret

// ed_inserir: w0=byte
ed_inserir:
    adr     x1, ed_tamanho
    ldr     w1, [x1]
    mov     w2, #(ED_TAM_BUFFER-1)
    cmp     w1, w2
    b.ge    9f
    adr     x2, ed_cursor
    ldr     w2, [x2]
    adr     x3, ed_buffer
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
    adr     x4, ed_tamanho
    str     w1, [x4]
    add     w2, w2, #1
    adr     x4, ed_cursor
    str     w2, [x4]
9:  ret

// ed_mover_linha: w0=-1/+1
ed_mover_linha:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    bl      ed_linha_coluna
    mov     w20, w1
    add     w21, w0, w19
    cmp     w21, #0
    b.lt    9f
    adr     x22, ed_buffer
    adr     x0, ed_tamanho
    ldr     w23, [x0]
    mov     w24, #0
    mov     w0, #0
1:  cmp     w24, w21
    b.ge    3f
    cmp     w0, w23
    b.ge    9f
    ldrb    w1, [x22, x0]
    add     w0, w0, #1
    cmp     w1, #10
    b.ne    1b
    add     w24, w24, #1
    b       1b
3:  mov     w1, #0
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
    adr     x1, ed_cursor
    str     w0, [x1]
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tecla(api, tecla)
ed_tecla:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w1
    cmp     w19, #256
    b.eq    1f
    cmp     w19, #257
    b.eq    2f
    cmp     w19, #258
    b.eq    3f
    cmp     w19, #259
    b.eq    4f
    cmp     w19, #8
    b.eq    5f
    cmp     w19, #127
    b.eq    5f
    cmp     w19, #13
    b.eq    6f
    cmp     w19, #10
    b.eq    6f
    cmp     w19, #9
    b.eq    7f
    cmp     w19, #32
    b.lt    8f
    cmp     w19, #126
    b.gt    8f
    mov     w0, w19
    bl      ed_inserir
    b       ed_tecla_fim
1:  mov     w0, #-1
    bl      ed_mover_linha
    b       ed_tecla_fim
2:  mov     w0, #1
    bl      ed_mover_linha
    b       ed_tecla_fim
3:  adr     x0, ed_cursor
    ldr     w1, [x0]
    cbz     w1, ed_tecla_fim
    sub     w1, w1, #1
    str     w1, [x0]
    b       ed_tecla_fim
4:  adr     x0, ed_cursor
    ldr     w1, [x0]
    adr     x2, ed_tamanho
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    ed_tecla_fim
    add     w1, w1, #1
    str     w1, [x0]
    b       ed_tecla_fim
5:  // apagar para tras (sequencia UTF-8 inteira)
    adr     x0, ed_cursor
    ldr     w1, [x0]
    cbz     w1, ed_tecla_fim
    adr     x2, ed_buffer
    sub     w3, w1, #1
    ldrb    w6, [x2, x3]
    and     w6, w6, #0xC0
    cmp     w6, #0x80
    b.ne    10f
    cbz     w3, 10f
    sub     w3, w3, #1
10: mov     w4, w1
    adr     x5, ed_tamanho
    ldr     w5, [x5]
11: cmp     w4, w5
    b.ge    12f
    ldrb    w6, [x2, x4]
    strb    w6, [x2, x3]
    add     w3, w3, #1
    add     w4, w4, #1
    b       11b
12: sub     w6, w1, w3
    adr     x5, ed_tamanho
    ldr     w4, [x5]
    sub     w4, w4, w6
    str     w4, [x5]
    adr     x0, ed_cursor
    str     w3, [x0]
    b       ed_tecla_fim
6:  mov     w0, #10
    bl      ed_inserir
    b       ed_tecla_fim
7:  mov     w20, #4
13: mov     w0, #32
    bl      ed_inserir
    subs    w20, w20, #1
    b.ne    13b
ed_tecla_fim:
    bl      ed_ajustar_rolagem
    mov     w0, #1
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
8:  mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// roda(api, x, y, delta): rola o texto 3 linhas por clique
// (positivo = para cima), sem mover o cursor.
ed_roda:
    adr     x0, ed_rolagem
    ldr     w1, [x0]
    mov     w2, #3
    mul     w3, w3, w2
    sub     w1, w1, w3
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  str     w1, [x0]
    mov     w0, #1
    ret

// clique(api, x, y, botao, pressionado)
ed_clique:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    cmp     w21, #-2                // escolha do menu contextual
    b.eq    ed_menu_escolha
    cbz     w4, 9f
    cmp     w3, #1                  // botao direito: menu
    b.ne    5f
    bl      ed_menu_montar
    adr     x0, ed_menu_itens
    mov     w1, #4
    CALLAPI API_MENU_CONTEXTUAL
    mov     w0, #1
    b       8f
5:  cmp     w3, #0
    b.ne    9f
    cmp     w21, #8
    b.lt    9f
    cmp     w21, #44
    b.ge    1f
    cmp     w20, #16
    b.lt    9f
    cmp     w20, #126
    b.lt    2f
    cmp     w20, #136
    b.lt    9f
    cmp     w20, #246
    b.ge    9f
    bl      ed_salvar
    mov     w0, #1
    b       8f
2:  bl      ed_abrir
    mov     w0, #1
    b       8f
1:  // area de texto: posicionar cursor
    cmp     w21, #ED_Y_TEXTO
    b.lt    9f
    sub     w0, w21, #ED_Y_TEXTO
    mov     w1, #ED_ALT_LINHA
    udiv    w0, w0, w1
    adr     x1, ed_rolagem
    ldr     w1, [x1]
    add     w0, w0, w1              // linha alvo
    // coluna aproximada: (x-56)/7
    sub     w1, w20, #ED_X_TEXTO
    cmp     w1, #0
    b.ge    3f
    mov     w1, #0
    b       4f
3:  mov     w2, #7
    udiv    w1, w1, w2
4:  bl      ed_ir_linha_coluna
    bl      ed_ajustar_rolagem
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ed_ir_linha_coluna: w0=linha w1=coluna
ed_ir_linha_coluna:
    adr     x4, ed_buffer
    adr     x5, ed_tamanho
    ldr     w5, [x5]
    mov     w6, #0
    mov     w7, #0
1:  cmp     w6, w0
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
4:  cmp     w8, w1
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
    adr     x0, ed_cursor
    str     w7, [x0]
    ret

ed_menu_montar:                     // PIC: rotulos via adr
    adr     x0, ed_menu_itens
    adr     x1, ed_m_copiar
    str     x1, [x0]
    mov     w1, #1
    str     w1, [x0, #8]
    str     wzr, [x0, #12]
    adr     x1, ed_m_colar
    str     x1, [x0, #16]
    mov     w1, #2
    str     w1, [x0, #24]
    str     wzr, [x0, #28]
    adr     x1, ed_m_sel
    str     x1, [x0, #32]
    mov     w1, #3
    str     w1, [x0, #40]
    str     wzr, [x0, #44]
    adr     x1, ed_m_fonte
    str     x1, [x0, #48]
    mov     w1, #4
    str     w1, [x0, #56]
    mov     w1, #1
    str     w1, [x0, #60]
    ret

ed_menu_escolha:                    // w20=id
    cmp     w20, #1
    b.eq    1f
    cmp     w20, #3
    b.ne    2f
1:  adr     x0, ed_buffer           // copiar tudo/selecionar tudo
    adr     x1, ed_tamanho
    ldr     w1, [x1]
    strb    wzr, [x0, x1]
    CALLAPI API_COPIAR_TEXTO
    cmp     w20, #3
    b.ne    4f
    adr     x0, ed_tamanho
    ldr     w0, [x0]
    adr     x1, ed_cursor
    str     w0, [x1]
    b       4f
2:  cmp     w20, #2
    b.ne    4f
    adr     x0, ed_colar_buf        // colar no cursor
    mov     w1, #2048
    CALLAPI API_COLAR_TEXTO
    cmp     w0, #0
    b.le    4f
    adr     x1, ed_colar_buf
    mov     w2, #0
3:  ldrb    w0, [x1, x2]
    cbz     w0, 4f
    stp     x1, x2, [sp, #-16]!
    bl      ed_inserir
    ldp     x1, x2, [sp], #16
    add     w2, w2, #1
    b       3b
4:  mov     w0, #1
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// desenhar(api, largura, altura)
ed_desenhar:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    sub     sp, sp, #64
    mov     x19, x0
    mov     w20, w1                 // largura
    mov     w21, w2                 // altura
    ldr     w0, =COR_PAPEL
    CALLAPI API_LIMPAR
    // botoes Abrir/Salvar (widgets do sistema)
    mov     w0, #16
    mov     w1, #8
    mov     w2, #110
    mov     w3, #36
    adr     x4, str_abrir
    mov     w5, #BOTAO_PRIMARIO
    CALLAPI API_BOTAO
    mov     w0, #136
    mov     w1, #8
    mov     w2, #110
    mov     w3, #36
    adr     x4, str_salvar
    mov     w5, #BOTAO_DESTAQUE
    CALLAPI API_BOTAO
    // estado + arquivo: direita, pequeno, com respiro
    sub     w0, w20, #16
    mov     w1, #20
    adr     x2, ed_status
    ldr     x2, [x2]
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    bl      ajuda_texto_direita
    // folha
    mov     w0, #12
    mov     w1, #50
    sub     w2, w20, #24
    sub     w3, w21, #84
    CALLAPI API_PAINEL
    // calha de numeros
    mov     w0, #14
    mov     w1, #52
    mov     w2, #34
    sub     w3, w21, #88
    ldr     w4, =0x00EFE9DA
    CALLAPI API_RETANGULO
    // linhas visiveis
    sub     w0, w21, #84
    mov     w1, #ED_ALT_LINHA
    udiv    w22, w0, w1
    cmp     w22, #1
    b.ge    1f
    mov     w22, #1
1:  adr     x0, ed_linhas_visiveis
    str     w22, [x0]
    // total de linhas
    adr     x23, ed_buffer
    adr     x0, ed_tamanho
    ldr     w24, [x0]
    mov     w25, #1
    mov     w0, #0
1:  cmp     w0, w24
    b.ge    2f
    ldrb    w1, [x23, x0]
    cmp     w1, #10
    b.ne    3f
    add     w25, w25, #1
3:  add     w0, w0, #1
    b       1b
2:  adr     x0, ed_rolagem
    ldr     w26, [x0]               // primeira linha visivel
    // numeros de linha
    mov     w0, #0
    str     w0, [sp, #56]
ed_num_ciclo:
    ldr     w0, [sp, #56]
    cmp     w0, w22
    b.ge    ed_texto
    add     w1, w26, w0
    add     w1, w1, #1
    cmp     w1, w25
    b.gt    ed_texto
    sxtw    x0, w1
    mov     x1, sp
    bl      ajuda_fmt_dec
    mov     w0, #44
    ldr     w1, [sp, #56]
    mov     w2, #ED_ALT_LINHA
    mul     w1, w1, w2
    add     w1, w1, #ED_Y_TEXTO
    mov     x2, sp
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    bl      ajuda_texto_direita
    ldr     w0, [sp, #56]
    add     w0, w0, #1
    str     w0, [sp, #56]
    b       ed_num_ciclo
ed_texto:
    // cursor (antes do texto, bloco ambar)
    bl      ed_linha_coluna         // w0 linha w1 coluna
    sub     w0, w0, w26
    cmp     w0, #0
    b.lt    ed_linhas
    cmp     w0, w22
    b.ge    ed_linhas
    str     w0, [sp, #56]
    str     w1, [sp, #60]
    // largura do prefixo da linha do cursor
    bl      ed_prefixo_cursor       // -> ed_linha_buf prefixo
    adr     x0, ed_linha_buf
    mov     w1, #TEXTO_CORPO
    CALLAPI API_LARGURA_TEXTO
    add     w0, w0, #ED_X_TEXTO
    ldr     w1, [sp, #56]
    mov     w2, #ED_ALT_LINHA
    mul     w1, w1, w2
    add     w1, w1, #ED_Y_TEXTO
    sub     w1, w1, #1
    mov     w2, #8
    mov     w3, #16
    ldr     w4, =COR_AMBAR_CLARO
    CALLAPI API_RETANGULO
ed_linhas:
    // desenhar linhas visiveis, uma a uma
    mov     w0, #0
    str     w0, [sp, #56]           // linha visivel
    // encontrar inicio da primeira linha visivel
    mov     w23, #0                 // indice no buffer
    mov     w24, #0                 // linha absoluta
1:  cmp     w24, w26
    b.ge    ed_linha_ciclo
    adr     x0, ed_tamanho
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    ed_linha_ciclo
    adr     x0, ed_buffer
    ldrb    w1, [x0, x23]
    add     w23, w23, #1
    cmp     w1, #10
    b.ne    1b
    add     w24, w24, #1
    b       1b
ed_linha_ciclo:
    ldr     w0, [sp, #56]
    cmp     w0, w22
    b.ge    ed_rodape
    adr     x0, ed_tamanho
    ldr     w0, [x0]
    cmp     w23, w0
    b.gt    ed_rodape
    // montar a linha em ed_linha_buf (Latin-1)
    adr     x24, ed_linha_buf
    mov     w25, #0                 // bytes na linha
1:  adr     x0, ed_tamanho
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    2f
    adr     x0, ed_buffer
    ldrb    w1, [x0, x23]
    cmp     w1, #10
    b.eq    3f
    // UTF-8 de 2 bytes -> Latin-1
    cmp     w1, #0xC2
    b.lt    4f
    cmp     w1, #0xE0
    b.ge    4f
    add     w2, w23, #1
    adr     x0, ed_tamanho
    ldr     w0, [x0]
    cmp     w2, w0
    b.ge    4f
    adr     x0, ed_buffer
    ldrb    w2, [x0, w2, uxtw]
    and     w3, w2, #0xC0
    cmp     w3, #0x80
    b.ne    4f
    and     w1, w1, #0x1F
    lsl     w1, w1, #6
    and     w2, w2, #0x3F
    orr     w1, w1, w2
    add     w23, w23, #1
4:  cmp     w25, #200
    b.ge    5f
    strb    w1, [x24, x25]
    add     w25, w25, #1
5:  add     w23, w23, #1
    b       1b
3:  add     w23, w23, #1            // consumir quebra
2:  strb    wzr, [x24, x25]
    mov     w0, #ED_X_TEXTO
    ldr     w1, [sp, #56]
    mov     w2, #ED_ALT_LINHA
    mul     w1, w1, w2
    add     w1, w1, #ED_Y_TEXTO
    adr     x2, ed_linha_buf
    ldr     w3, =COR_TINTA
    mov     w4, #TEXTO_CORPO
    CALLAPI API_TEXTO
    ldr     w0, [sp, #56]
    add     w0, w0, #1
    str     w0, [sp, #56]
    // se era a ultima linha sem quebra, parar
    adr     x0, ed_tamanho
    ldr     w0, [x0]
    cmp     w23, w0
    b.le    ed_linha_ciclo
ed_rodape:
    mov     w0, #16
    sub     w1, w21, #28
    sub     w2, w20, #32
    mov     w3, #2
    ldr     w4, =COR_BORDA
    CALLAPI API_RETANGULO
    adr     x0, ed_tamanho
    ldr     w0, [x0]
    sxtw    x0, w0
    mov     x1, sp
    bl      ajuda_fmt_dec
    mov     w0, #16
    sub     w1, w21, #20
    adr     x2, str_bytes
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     w0, #62
    sub     w1, w21, #20
    mov     x2, sp
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    // arquivo atual a direita
    sub     w0, w20, #16
    sub     w1, w21, #20
    adr     x2, ed_arquivo
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    bl      ajuda_texto_direita
    mov     w0, #0
    add     sp, sp, #64
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ed_prefixo_cursor: monta em ed_linha_buf o texto da
// linha do cursor antes do cursor (Latin-1)
ed_prefixo_cursor:
    adr     x0, ed_cursor
    ldr     w1, [x0]                // cursor
    adr     x2, ed_buffer
    mov     w3, w1                  // inicio da linha
1:  cbz     w3, 2f
    sub     w4, w3, #1
    ldrb    w5, [x2, x4]
    cmp     w5, #10
    b.eq    2f
    mov     w3, w4
    b       1b
2:  adr     x6, ed_linha_buf
    mov     w7, #0
3:  cmp     w3, w1
    b.ge    9f
    ldrb    w5, [x2, x3]
    cmp     w5, #0xC2
    b.lt    4f
    cmp     w5, #0xE0
    b.ge    4f
    add     w4, w3, #1
    cmp     w4, w1
    b.ge    4f
    ldrb    w4, [x2, x4]
    and     w8, w4, #0xC0
    cmp     w8, #0x80
    b.ne    4f
    and     w5, w5, #0x1F
    lsl     w5, w5, #6
    and     w4, w4, #0x3F
    orr     w5, w5, w4
    add     w3, w3, #1
4:  cmp     w7, #200
    b.ge    5f
    strb    w5, [x6, x7]
    add     w7, w7, #1
5:  add     w3, w3, #1
    b       3b
9:  strb    wzr, [x6, x7]
    ret

.section .rodata,"a",@progbits
str_abrir:          .asciz "Abrir"
str_salvar:         .asciz "Salvar"
str_bytes:          .asciz "Bytes:"
str_padrao:         .asciz "/Usu\303\241rio/Documentos/nota.txt"
str_pedido:         .asciz "/Sistema/Dados/editor-abrir.txt"
str_status_inicial: .asciz "Arquivo: Documentos/nota.txt"
str_aberto:         .asciz "Arquivo aberto"
str_erro_abrir:     .asciz "Sem arquivo (ou sem SD)"
str_salvo:          .asciz "Salvo"
str_erro_salvar:    .asciz "Erro ao salvar (SD/PiOSFS?)"

.section .data,"aw",@progbits
.align 3
ed_status: .quad str_status_inicial
ed_linhas_visiveis: .word 21

.section .bss,"aw",@nobits
.align 3
ed_tamanho:         .word 0
ed_cursor:          .word 0
ed_rolagem:         .word 0
ed_tick_n:          .word 0
ed_arquivo:         .space 128
ed_ultimo_pedido:   .space 128
ed_pedido_buf:      .space 128
ed_linha_buf:       .space 208
ed_buffer:          .space ED_TAM_BUFFER

.section .rodata,"a",@progbits
ed_m_copiar: .asciz "Copiar tudo"
ed_m_colar: .asciz "Colar"
ed_m_sel: .asciz "Selecionar tudo"
ed_m_fonte: .asciz "Fonte (Configura\303\247\303\265es > Fontes)"
.section .bss,"aw",@nobits
.align 3
ed_menu_itens: .space 4*16
ed_colar_buf: .space 2048
