// ola.S - exemplo .pia em assembly (docs/PIA.md)
// Janela do sistema a volta, widgets do sistema dentro,
// zero codigo de janela: o app so regista callbacks e
// desenha na area de conteudo. Textos em Latin-1.
.section .text,"ax",@progbits
.global pia_entrada

.equ API_SAIR, 16
.equ API_TEXTO, 48
.equ API_LIMPAR, 56
.equ API_BOTAO, 64
.equ API_ALTERNADOR, 72
.equ API_DESLIZANTE, 80
.equ API_PAINEL, 96
.equ API_SOM_TOM, 176
.equ API_VOLUME, 192
.equ API_SOM_PARAR, 232
.equ API_HTTP_GET, 320

.macro CALLAPI offset
    ldr     x9, [x19, #\offset]
    blr     x9
.endm

// pia_entrada(x0=api x1=base w2=codigo_tam x3=desc) -> 0
pia_entrada:
    mov     w0, #520
    str     w0, [x3, #4]            // largura inicial
    mov     w0, #380
    str     w0, [x3, #8]            // altura inicial
    mov     w0, #420
    str     w0, [x3, #12]           // largura minima
    mov     w0, #320
    str     w0, [x3, #16]           // altura minima
    adr     x0, ola_desenhar
    str     x0, [x3, #32]
    adr     x0, ola_clique
    str     x0, [x3, #40]
    adr     x0, ola_tecla
    str     x0, [x3, #48]
    adr     x0, ola_redimensionar
    str     x0, [x3, #56]
    adr     x0, ola_fechar
    str     x0, [x3, #64]
    mov     w0, #0
    ret

// desenhar(api, largura, altura)
ola_desenhar:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    ldr     w0, =0x00F2EDE3         // papel
    CALLAPI API_LIMPAR
    mov     w0, #24
    mov     w1, #20
    adr     x2, str_titulo
    ldr     w3, =0x0017323B
    mov     w4, #2                  // titulo
    CALLAPI API_TEXTO
    mov     w0, #24
    mov     w1, #54
    adr     x2, str_subtitulo
    ldr     w3, =0x005F747A
    mov     w4, #1
    CALLAPI API_TEXTO
    mov     w0, #24
    mov     w1, #84
    mov     w2, #472
    mov     w3, #120
    CALLAPI API_PAINEL
    mov     w0, #44
    mov     w1, #104
    mov     w2, #180
    mov     w3, #40
    adr     x4, str_tocar
    mov     w5, #3                  // destaque
    CALLAPI API_BOTAO
    mov     w0, #44
    mov     w1, #160
    adr     x2, ola_ligado
    ldr     w2, [x2]
    CALLAPI API_ALTERNADOR
    mov     w0, #108
    mov     w1, #166
    adr     x2, str_som_ligado
    ldr     w3, =0x0017323B
    mov     w4, #1
    CALLAPI API_TEXTO
    // "Cliques: N"
    adr     x0, ola_num_buf
    adr     x1, str_cliques
    bl      ola_copia
    adr     x1, ola_cliques
    ldr     w1, [x1]
    bl      ola_numero
    strb    wzr, [x0]
    mov     w0, #320
    mov     w1, #166
    adr     x2, ola_num_buf
    ldr     w3, =0x005F747A
    mov     w4, #1
    CALLAPI API_TEXTO
    mov     w0, #44
    mov     w1, #224
    mov     w2, #300
    adr     x3, ola_volume
    ldr     w3, [x3]
    CALLAPI API_DESLIZANTE
    adr     x0, ola_num_buf
    adr     x1, str_volume
    bl      ola_copia
    adr     x1, ola_volume
    ldr     w1, [x1]
    bl      ola_numero
    strb    wzr, [x0]
    mov     w0, #364
    mov     w1, #230
    adr     x2, ola_num_buf
    ldr     w3, =0x0017323B
    mov     w4, #1
    CALLAPI API_TEXTO
    mov     w0, #44
    mov     w1, #288
    mov     w2, #180
    mov     w3, #40
    adr     x4, str_rede
    mov     w5, #0                  // primario
    CALLAPI API_BOTAO
    mov     w0, #240
    mov     w1, #298
    adr     x2, ola_estado
    ldr     w3, =0x005F747A
    mov     w4, #1
    CALLAPI API_TEXTO
    mov     w0, #24
    mov     w1, #344
    adr     x2, str_ajuda
    ldr     w3, =0x005F747A
    mov     w4, #0                  // pequeno
    CALLAPI API_TEXTO
    mov     w0, #1
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// clique(api, x, y, botao, pressionado) -> 0/1
ola_clique:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1                  // x
    mov     w21, w2                 // y
    cbnz    w3, ola_clique_nao      // so botao esquerdo
    cbz     w4, ola_clique_nao      // so ao pressionar
    // botao Tocar som: 44,104 180x40
    cmp     w20, #44
    b.lt    ola_clique_alt
    cmp     w20, #224
    b.ge    ola_clique_alt
    cmp     w21, #104
    b.lt    ola_clique_alt
    cmp     w21, #144
    b.ge    ola_clique_alt
    adr     x0, ola_cliques
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    adr     x0, ola_ligado
    ldr     w0, [x0]
    cbz     w0, ola_clique_sim
    mov     w0, #880
    mov     w1, #150
    CALLAPI API_SOM_TOM
    b       ola_clique_sim
ola_clique_alt:
    // alternador: 44,160 52x30
    cmp     w20, #44
    b.lt    ola_clique_desl
    cmp     w20, #96
    b.ge    ola_clique_desl
    cmp     w21, #160
    b.lt    ola_clique_desl
    cmp     w21, #190
    b.ge    ola_clique_desl
    adr     x0, ola_ligado
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    b       ola_clique_sim
ola_clique_desl:
    // deslizante: 44,224 largura 300 altura 30
    cmp     w20, #44
    b.lt    ola_clique_rede
    cmp     w20, #344
    b.ge    ola_clique_rede
    cmp     w21, #224
    b.lt    ola_clique_rede
    cmp     w21, #254
    b.ge    ola_clique_rede
    sub     w0, w20, #44
    mov     w1, #100
    mul     w0, w0, w1
    mov     w1, #300
    udiv    w0, w0, w1
    cmp     w0, #100
    b.le    1f
    mov     w0, #100
1:  adr     x1, ola_volume
    str     w0, [x1]
    CALLAPI API_VOLUME
    b       ola_clique_sim
ola_clique_rede:
    // botao Testar rede: 44,288 180x40
    cmp     w20, #44
    b.lt    ola_clique_nao
    cmp     w20, #224
    b.ge    ola_clique_nao
    cmp     w21, #288
    b.lt    ola_clique_nao
    cmp     w21, #328
    b.ge    ola_clique_nao
    adr     x0, str_url
    adr     x1, ola_rede_buf
    mov     w2, #2048
    ldr     w3, =8000
    CALLAPI API_HTTP_GET
    mov     w22, w0
    adr     x0, ola_estado
    cmp     w22, #0
    b.lt    1f
    adr     x1, str_rede_ok
    bl      ola_copia
    mov     w1, w22
    bl      ola_numero
    adr     x1, str_bytes
    bl      ola_copia
    strb    wzr, [x0]
    b       ola_clique_sim
1:  adr     x1, str_rede_erro
    bl      ola_copia
    neg     w1, w22
    bl      ola_numero
    strb    wzr, [x0]
ola_clique_sim:
    mov     w0, #1
    b       ola_clique_ret
ola_clique_nao:
    mov     w0, #0
ola_clique_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tecla(api, tecla) -> 0/1 (q/Esc sai, +/- volume)
ola_tecla:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    cmp     w1, #'q'
    b.eq    ola_tecla_sair
    cmp     w1, #27
    b.eq    ola_tecla_sair
    cmp     w1, #'+'
    b.eq    ola_tecla_mais
    cmp     w1, #'-'
    b.eq    ola_tecla_menos
    mov     w0, #0
    b       ola_tecla_ret
ola_tecla_sair:
    mov     w0, #0
    CALLAPI API_SAIR                // nao retorna
    mov     w0, #2
    b       ola_tecla_ret
ola_tecla_mais:
    adr     x0, ola_volume
    ldr     w1, [x0]
    add     w1, w1, #10
    cmp     w1, #100
    b.le    1f
    mov     w1, #100
1:  str     w1, [x0]
    mov     w0, w1
    CALLAPI API_VOLUME
    mov     w0, #1
    b       ola_tecla_ret
ola_tecla_menos:
    adr     x0, ola_volume
    ldr     w1, [x0]
    sub     w1, w1, #10
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  str     w1, [x0]
    mov     w0, w1
    CALLAPI API_VOLUME
    mov     w0, #1
ola_tecla_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

ola_redimensionar:
    mov     w0, #1
    ret

// fechar(api) -> 1 pode fechar
ola_fechar:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    CALLAPI API_SOM_PARAR
    mov     w0, #1
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// ola_copia: x0=dst(fim) x1=str -> x0=novo fim
ola_copia:
1:  ldrb    w2, [x1], #1
    cbz     w2, 2f
    strb    w2, [x0], #1
    b       1b
2:  ret

// ola_numero: x0=dst(fim) w1=valor>=0 -> x0=novo fim
ola_numero:
    sub     sp, sp, #32
    add     x2, sp, #31
    strb    wzr, [x2]
    cbnz    w1, 1f
    sub     x2, x2, #1
    mov     w3, #'0'
    strb    w3, [x2]
    b       3f
1:  cbz     w1, 3f
    mov     w3, #10
    udiv    w4, w1, w3
    msub    w5, w4, w3, w1
    add     w5, w5, #'0'
    sub     x2, x2, #1
    strb    w5, [x2]
    mov     w1, w4
    b       1b
3:  mov     x1, x2
    stp     x29, x30, [sp, #-16]!
    bl      ola_copia
    ldp     x29, x30, [sp], #16
    add     sp, sp, #32
    ret

.section .rodata,"a",@progbits
str_titulo:    .asciz "Ol\341, PiOS!"
str_subtitulo: .asciz "Janela e widgets do sistema, sem c\363digo de janela."
str_tocar:     .asciz "Tocar som"
str_som_ligado: .asciz "Som ligado"
str_cliques:   .asciz "Cliques: "
str_volume:    .asciz "Volume "
str_rede:      .asciz "Testar rede"
str_url:       .asciz "http://example.com/"
str_rede_ok:   .asciz "Rede: OK, "
str_bytes:     .asciz " bytes"
str_rede_erro: .asciz "Rede: erro -"
str_ajuda:     .asciz "Teclas: q sai, + e - ajustam o volume."
str_estado_ini: .asciz "Rede: n\343o testada"

.section .data,"aw",@progbits
.align 3
ola_ligado:  .word 1
ola_volume:  .word 80
ola_cliques: .word 0
ola_estado:  .asciz "Rede: n\343o testada"
             .space 44
.section .bss,"aw",@nobits
.align 3
ola_num_buf:  .space 64
ola_rede_buf: .space 2048
