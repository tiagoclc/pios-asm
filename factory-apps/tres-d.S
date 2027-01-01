// tres-d.S - aplicativo de fabrica "3D" (.pia, assembly,
// so API publica). Cubo rotativo com faces sombreadas
// (painter), pausa com espaco/clique, +/- velocidade:
// mesmo comportamento do modulo interno da v0.7.
// Desenvolvido por tiagoclc
.section .text,"ax",@progbits
.global pia_entrada
.include "comum.inc"

pia_entrada:
    mov     w0, #424
    str     w0, [x3, #4]
    mov     w0, #416
    str     w0, [x3, #8]
    mov     w0, #304
    str     w0, [x3, #12]
    mov     w0, #296
    str     w0, [x3, #16]
    mov     w0, #1
    str     w0, [x3, #20]           // quer tick
    adr     x0, cubo_desenhar
    str     x0, [x3, #32]
    adr     x0, cubo_clique
    str     x0, [x3, #40]
    adr     x0, cubo_tecla
    str     x0, [x3, #48]
    adr     x0, cubo_tick
    str     x0, [x3, #72]
    mov     w0, #0
    ret

cubo_clique:
    cbz     w4, 1f
    cmp     w3, #0
    b.ne    1f
    adr     x0, cubo_pausado
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    mov     w0, #1
    ret
1:  mov     w0, #0
    ret

cubo_tecla:
    cmp     w1, #' '
    b.eq    1f
    cmp     w1, #'+'
    b.eq    2f
    cmp     w1, #'='
    b.eq    2f
    cmp     w1, #'-'
    b.eq    3f
    mov     w0, #0
    ret
1:  adr     x0, cubo_pausado
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    mov     w0, #1
    ret
2:  adr     x0, cubo_velocidade
    ldr     w1, [x0]
    cmp     w1, #8
    b.ge    4f
    add     w1, w1, #1
    str     w1, [x0]
4:  mov     w0, #1
    ret
3:  adr     x0, cubo_velocidade
    ldr     w1, [x0]
    cmp     w1, #1
    b.le    4b
    sub     w1, w1, #1
    str     w1, [x0]
    mov     w0, #1
    ret

// tick(api, ms): avancar angulos ~20x/s (o gestor chama
// a cada ~50 ms); devolver 1 pede redesenho.
cubo_tick:
    adr     x0, cubo_pausado
    ldr     w0, [x0]
    cbnz    w0, 1f
    adr     x0, cubo_velocidade
    ldr     w0, [x0]
    adr     x1, cubo_ay
    ldr     w2, [x1]
    add     w2, w2, w0
    str     w2, [x1]
    adr     x1, cubo_ax
    ldr     w2, [x1]
    // ax avanca metade (acumulador simples)
    adr     x1, cubo_tick_n
    ldr     w3, [x1]
    add     w3, w3, w0
    cmp     w3, #2
    b.lt    2f
    sub     w3, w3, #2
    adr     x1, cubo_ax
    ldr     w2, [x1]
    add     w2, w2, #1
    str     w2, [x1]
    adr     x1, cubo_tick_n
2:  str     w3, [x1]
    mov     w0, #1
    ret
1:  mov     w0, #0
    ret

// cubo_sombra: w0=cor w1=fator 0..255 -> w0 cor escalada
cubo_sombra:
    and     w2, w0, #0xFF
    mul     w2, w2, w1
    lsr     w2, w2, #8
    lsr     w3, w0, #8
    and     w3, w3, #0xFF
    mul     w3, w3, w1
    lsr     w3, w3, #8
    lsl     w3, w3, #8
    orr     w2, w2, w3
    lsr     w3, w0, #16
    and     w3, w3, #0xFF
    mul     w3, w3, w1
    lsr     w3, w3, #8
    lsl     w3, w3, #16
    orr     w0, w2, w3
    ret

// cubo_triangulo: w0=x0 w1=y0 w2=x1 w3=y1 w4=x2 w5=y2
// w6=cor; x19=api. Preenchimento por linhas de varredura.
cubo_triangulo:
    stp     x20, x21, [sp, #-80]!
    stp     x22, x23, [sp, #16]
    stp     x24, x25, [sp, #32]
    stp     x26, x27, [sp, #48]
    str     x30, [sp, #64]
    // guardar vertices em cubo_tri (6 palavras)
    adr     x7, cubo_tri
    str     w0, [x7]
    str     w1, [x7, #4]
    str     w2, [x7, #8]
    str     w3, [x7, #12]
    str     w4, [x7, #16]
    str     w5, [x7, #20]
    mov     w20, w6                 // cor
    // y_min/y_max
    mov     w21, w1
    cmp     w3, w21
    b.ge    1f
    mov     w21, w3
1:  cmp     w5, w21
    b.ge    1f
    mov     w21, w5
1:  mov     w22, w1
    cmp     w3, w22
    b.le    1f
    mov     w22, w3
1:  cmp     w5, w22
    b.le    1f
    mov     w22, w5
1:  mov     w23, w21                // y atual
cubo_tri_linha:
    cmp     w23, w22
    b.gt    9f
    ldr     w24, =100000            // x_min
    ldr     w25, =-100000           // x_max
    mov     w26, #0                 // aresta 0..2
1:  cmp     w26, #3
    b.ge    5f
    adr     x7, cubo_tri
    lsl     w0, w26, #3
    ldr     w1, [x7, w0, uxtw]      // xa
    add     w0, w0, #4
    ldr     w2, [x7, w0, uxtw]      // ya
    add     w0, w26, #1
    cmp     w0, #3
    b.lt    2f
    mov     w0, #0
2:  lsl     w0, w0, #3
    ldr     w3, [x7, w0, uxtw]      // xb
    add     w0, w0, #4
    ldr     w4, [x7, w0, uxtw]      // yb
    // a linha y cruza a aresta? (ya<=y<yb ou yb<=y<ya)
    cmp     w2, w4
    b.eq    4f
    cmp     w2, w23
    b.gt    3f
    cmp     w23, w4
    b.ge    4f
    b       6f
3:  cmp     w4, w23
    b.gt    4f
    cmp     w23, w2
    b.ge    4f
6:  // x = xa + (y-ya)*(xb-xa)/(yb-ya)
    sub     w5, w23, w2
    sub     w6, w3, w1
    mul     w5, w5, w6
    sub     w6, w4, w2
    sdiv    w5, w5, w6
    add     w5, w1, w5
    cmp     w5, w24
    b.ge    7f
    mov     w24, w5
7:  cmp     w5, w25
    b.le    4f
    mov     w25, w5
4:  add     w26, w26, #1
    b       1b
5:  cmp     w25, w24
    b.lt    8f
    mov     w0, w24
    mov     w1, w23
    sub     w2, w25, w24
    add     w2, w2, #1
    mov     w3, #1
    mov     w4, w20
    CALLAPI API_RETANGULO
8:  add     w23, w23, #1
    b       cubo_tri_linha
9:  ldr     x30, [sp, #64]
    ldp     x26, x27, [sp, #48]
    ldp     x24, x25, [sp, #32]
    ldp     x22, x23, [sp, #16]
    ldp     x20, x21, [sp], #80
    ret

// desenhar(api, largura, altura)
cubo_desenhar:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1                 // largura
    mov     w21, w2                 // altura
    ldr     w0, =0x00041C26
    CALLAPI API_LIMPAR
    lsr     w22, w20, #1            // cx
    lsr     w23, w21, #1
    sub     w23, w23, #10           // cy
    cmp     w20, w21
    b.le    1f
    mov     w24, w21
    b       2f
1:  mov     w24, w20
2:  lsl     w24, w24, #1
    mov     w0, #5
    udiv    w24, w24, w0           // escala
    cmp     w24, #40
    b.ge    1f
    mov     w24, #40
1:  // projetar 8 vertices
    mov     w25, #0
cubo_vertice:
    cmp     w25, #8
    b.ge    cubo_ordenar
    adr     x0, cubo_vertices
    mov     w1, #6
    mul     w1, w25, w1
    add     x0, x0, w1, uxtw
    ldrsh   w0, [x0]
    str     w0, [sp, #80]           // x
    adr     x0, cubo_vertices
    add     x0, x0, w1, uxtw
    ldrsh   w0, [x0, #2]
    str     w0, [sp, #84]           // y
    adr     x0, cubo_vertices
    add     x0, x0, w1, uxtw
    ldrsh   w0, [x0, #4]
    str     w0, [sp, #88]           // z
    // rotacao Y
    adr     x0, cubo_ay
    ldr     w0, [x0]
    bl      cubo_sin_cos            // w3=sin w4=cos
    ldr     w0, [sp, #80]
    ldr     w2, [sp, #88]
    mul     w5, w0, w4
    mul     w6, w2, w3
    add     w5, w5, w6
    asr     w5, w5, #8
    str     w5, [sp, #80]           // x1
    mul     w6, w0, w3
    neg     w6, w6
    mul     w7, w2, w4
    add     w6, w6, w7
    asr     w6, w6, #8
    str     w6, [sp, #88]           // z1
    // rotacao X
    adr     x0, cubo_ax
    ldr     w0, [x0]
    bl      cubo_sin_cos
    ldr     w0, [sp, #84]
    ldr     w2, [sp, #88]
    mul     w5, w0, w4
    mul     w6, w2, w3
    sub     w5, w5, w6
    asr     w5, w5, #8              // y2
    mul     w6, w0, w3
    mul     w7, w2, w4
    add     w6, w6, w7
    asr     w6, w6, #8              // z2
    adr     x0, cubo_pz
    str     w6, [x0, w25, uxtw #2]
    asr     w7, w6, #1
    add     w7, w7, #512
    ldr     w0, [sp, #80]
    mul     w0, w0, w24
    sdiv    w0, w0, w7
    add     w0, w22, w0
    adr     x1, cubo_px
    str     w0, [x1, w25, uxtw #2]
    mul     w0, w5, w24
    sdiv    w0, w0, w7
    add     w0, w23, w0
    adr     x1, cubo_py
    str     w0, [x1, w25, uxtw #2]
    add     w25, w25, #1
    b       cubo_vertice
cubo_ordenar:
    // z medio por face + ordem inicial
    mov     w25, #0
1:  cmp     w25, #6
    b.ge    2f
    adr     x0, cubo_ordem
    strb    w25, [x0, x25]
    adr     x0, cubo_faces
    add     x0, x0, w25, uxtw #2
    mov     w1, #0
    mov     w2, #0
3:  cmp     w2, #4
    b.ge    4f
    ldrb    w3, [x0, x2]
    adr     x4, cubo_pz
    ldr     w3, [x4, w3, uxtw #2]
    add     w1, w1, w3
    add     w2, w2, #1
    b       3b
4:  adr     x0, cubo_face_z
    str     w1, [x0, w25, uxtw #2]
    add     w25, w25, #1
    b       1b
2:  mov     w25, #0                 // bubble sort descendente
1:  cmp     w25, #5
    b.ge    cubo_faces_desenhar
    mov     w0, #0
3:  mov     w1, #5
    sub     w1, w1, w25
    cmp     w0, w1
    b.ge    4f
    adr     x1, cubo_ordem
    ldrb    w2, [x1, x0]
    add     w3, w0, #1
    ldrb    w4, [x1, x3]
    adr     x5, cubo_face_z
    ldr     w6, [x5, w2, uxtw #2]
    ldr     w7, [x5, w4, uxtw #2]
    cmp     w6, w7
    b.ge    5f
    strb    w4, [x1, x0]
    strb    w2, [x1, x3]
5:  add     w0, w0, #1
    b       3b
4:  add     w25, w25, #1
    b       1b
cubo_faces_desenhar:
    mov     w25, #0
cubo_face_ciclo:
    cmp     w25, #6
    b.ge    cubo_fim
    adr     x0, cubo_ordem
    ldrb    w26, [x0, x25]          // face
    adr     x1, cubo_face_z
    ldr     w1, [x1, w26, uxtw #2]
    asr     w1, w1, #3
    add     w1, w1, #170
    cmp     w1, #80
    b.ge    3f
    mov     w1, #80
3:  cmp     w1, #255
    b.le    3f
    mov     w1, #255
3:  adr     x2, cubo_cores
    ldr     w0, [x2, w26, uxtw #2]
    bl      cubo_sombra
    str     w0, [sp, #80]           // cor final
    // dois triangulos
    mov     w0, #0
    str     w0, [sp, #84]
3:  ldr     w0, [sp, #84]
    cmp     w0, #2
    b.ge    4f
    adr     x2, cubo_faces
    add     x2, x2, w26, uxtw #2
    ldrb    w3, [x2]
    cbz     w0, 5f
    ldrb    w4, [x2, #2]
    ldrb    w5, [x2, #3]
    b       6f
5:  ldrb    w4, [x2, #1]
    ldrb    w5, [x2, #2]
6:  adr     x2, cubo_px
    ldr     w0, [x2, w3, uxtw #2]
    adr     x2, cubo_py
    ldr     w1, [x2, w3, uxtw #2]
    adr     x2, cubo_px
    ldr     w2, [x2, w4, uxtw #2]
    adr     x6, cubo_py
    ldr     w3, [x6, w4, uxtw #2]
    adr     x6, cubo_px
    ldr     w4, [x6, w5, uxtw #2]
    adr     x6, cubo_py
    ldr     w5, [x6, w5, uxtw #2]
    ldr     w6, [sp, #80]
    bl      cubo_triangulo
    ldr     w0, [sp, #84]
    add     w0, w0, #1
    str     w0, [sp, #84]
    b       3b
4:  // arestas
    mov     w0, #0
    str     w0, [sp, #84]
3:  ldr     w0, [sp, #84]
    cmp     w0, #4
    b.ge    4f
    adr     x2, cubo_faces
    add     x2, x2, w26, uxtw #2
    ldrb    w3, [x2, x0]
    add     w0, w0, #1
    and     w0, w0, #3
    ldrb    w4, [x2, x0]
    adr     x2, cubo_px
    ldr     w0, [x2, w3, uxtw #2]
    adr     x2, cubo_py
    ldr     w1, [x2, w3, uxtw #2]
    adr     x2, cubo_px
    ldr     w2, [x2, w4, uxtw #2]
    adr     x6, cubo_py
    ldr     w3, [x6, w4, uxtw #2]
    ldr     w4, =0x00E8F4F2
    mov     w5, #1
    bl      ajuda_linha
    ldr     w0, [sp, #84]
    add     w0, w0, #1
    str     w0, [sp, #84]
    b       3b
4:  add     w25, w25, #1
    b       cubo_face_ciclo
cubo_fim:
    mov     w0, #8
    sub     w1, w21, #22
    adr     x2, str_ajuda
    ldr     w3, =COR_SUAVE
    mov     w4, #TEXTO_PEQUENO
    CALLAPI API_TEXTO
    adr     x0, cubo_pausado
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #8
    mov     w1, #6
    adr     x2, str_pausa
    ldr     w3, =COR_AMBAR_CLARO
    mov     w4, #TEXTO_CORPO
    CALLAPI API_TEXTO
1:  mov     w0, #0
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// cubo_sin_cos: w0=passos de 6 graus -> w3=sin*256 w4=cos*256
cubo_sin_cos:
    mov     w1, #60
    sdiv    w2, w0, w1
    msub    w0, w2, w1, w0
    cmp     w0, #0
    b.ge    1f
    add     w0, w0, #60
1:  adr     x1, cubo_trig60
    add     x1, x1, w0, uxtw #2
    ldrsh   w3, [x1]
    ldrsh   w4, [x1, #2]
    ret

.section .rodata,"a",@progbits
str_ajuda: .asciz "Espa\347o/clique: pausa   +/-: velocidade"
str_pausa: .asciz "PAUSA"
.align 1
cubo_vertices:
    .hword -256,-256,-256
    .hword  256,-256,-256
    .hword  256, 256,-256
    .hword -256, 256,-256
    .hword -256,-256, 256
    .hword  256,-256, 256
    .hword  256, 256, 256
    .hword -256, 256, 256
cubo_faces:
    .byte 4,5,6,7
    .byte 1,0,3,2
    .byte 5,1,2,6
    .byte 0,4,7,3
    .byte 0,1,5,4
    .byte 7,6,2,3
.align 2
cubo_cores:
    .word 0x001B7A8C, 0x006B5A7A, 0x00E88B3A
    .word 0x001E7A4F, 0x00FFC65C, 0x00D94F3D
cubo_trig60:  // (sin,cos)*256, passos de 6 graus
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

.section .data,"aw",@progbits
.align 2
cubo_velocidade: .word 1
cubo_ax:         .word 7

.section .bss,"aw",@nobits
.align 3
cubo_ay:      .word 0
cubo_pausado: .word 0
cubo_tick_n:  .word 0
cubo_px:      .space 32
cubo_py:      .space 32
cubo_pz:      .space 32
cubo_face_z:  .space 24
cubo_ordem:   .space 8
cubo_tri:     .space 24
