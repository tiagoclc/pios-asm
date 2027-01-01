// interno.S - corpo do pacote .pia dos aplicativos de
// fabrica que ainda usam um modulo interno do sistema
// (v0.8: ver docs/PIA.md, seccao "Aplicativos de fabrica").
// O pacote e real e desinstalavel; ao abrir pela gaveta ou
// por Configuracoes, o sistema abre o modulo interno com
// todas as funcoes. Este codigo so aparece se o pacote for
// aberto fora desse caminho (ex.: copia restaurada a mao),
// e explica isso sem fingir ser o aplicativo completo.
// Desenvolvido por tiagoclc
.section .text,"ax",@progbits
.global pia_entrada
.include "comum.inc"

pia_entrada:
    mov     w0, #440
    str     w0, [x3, #4]
    mov     w0, #260
    str     w0, [x3, #8]
    mov     w0, #340
    str     w0, [x3, #12]
    mov     w0, #200
    str     w0, [x3, #16]
    adr     x0, interno_desenhar
    str     x0, [x3, #32]
    adr     x0, interno_clique
    str     x0, [x3, #40]
    mov     w0, #0
    ret

interno_desenhar:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    ldr     w0, =COR_PAPEL
    CALLAPI API_LIMPAR
    mov     w0, #16
    mov     w1, #16
    sub     w2, w20, #32
    sub     w3, w21, #32
    CALLAPI API_PAINEL
    mov     w0, #36
    mov     w1, #36
    adr     x2, str_titulo
    ldr     w3, =COR_TINTA
    mov     w4, #TEXTO_TITULO
    CALLAPI API_TEXTO
    mov     w0, #36
    mov     w1, #78
    adr     x2, str_l1
    ldr     w3, =COR_TINTA
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     w0, #36
    mov     w1, #102
    adr     x2, str_l2
    ldr     w3, =COR_TINTA
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     w0, #36
    mov     w1, #126
    adr     x2, str_l3
    ldr     w3, =COR_TINTA
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    mov     w0, #36
    mov     w1, #150
    adr     x2, str_l4
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    // botao Fechar (widget do sistema)
    sub     w0, w20, #156
    sub     w1, w21, #64
    mov     w2, #120
    mov     w3, #36
    adr     x4, str_fechar
    mov     w5, #BOTAO_PRIMARIO
    CALLAPI API_BOTAO
    mov     w0, #0
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// clique: so o botao Fechar (canto inferior direito)
interno_clique:
    cbz     w4, 1f                  // so ao pressionar
    cmp     w3, #0
    b.ne    1f                      // so botao esquerdo
    // sem largura guardada: faixa inferior direita larga
    cmp     w2, #180
    b.lt    1f
    cmp     w1, #260
    b.lt    1f
    mov     w0, #2                  // pedir fechar
    ret
1:  mov     w0, #0
    ret

.section .rodata,"a",@progbits
str_titulo: .asciz "Aplicativo de f\341brica"
str_l1:     .asciz "Este aplicativo ainda usa um m\363dulo"
str_l2:     .asciz "interno do sistema. Abra-o pela gaveta"
str_l3:     .asciz "de aplicativos ou por Configura\347\365es."
str_l4:     .asciz "Desinstalar e restaurar: Configura\347\365es."
str_fechar: .asciz "Fechar"
