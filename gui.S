.section .text,"ax",@progbits
// ============================================================
// GUI v0.6.2 - ambiente grafico em framebuffer 1024x768
// v0.6: gestor de janelas (arrastar/min/max/redimensionar,
// apps.S), alt+tab, AA (circulos/cantos/linhas/cursor),
// offset+clip de desenho para conteudo de janelas moveis.
// Janelas, dock inferior estilo macOS (apps.S), cursor
// com save/restore. Ambiente limpo, sem icones no desktop.
// Entrada provisoria: UART (w/a/s/d, setas, espaco/enter, q).
// Se o USB tiver sido inicializado com sucesso (comando usb),
// usb_poll_gui() tambem move o cursor / gera cliques / teclas.
//
// Paleta (azul-petroleo profundo + ambar + papel quente):
//   ambiente  gradiente #0E4A5A -> #052633, aneis #146173
//   dock      capsula #0A2E3A, moldura/brilho #17708A/#14424F
//   janela    corpo #F2EDE3, moldura #0B2E3A, sombra #04202B
//   titulo    gradiente claro->cor da app (apps.S), inativo
//             #7E9296 -> #5A6B70; fechar coral #D94F3D
//   destaque  ambar #E88B3A / claro #FFB35C
// tools/render_screens.py usa exatamente estas constantes.
// ============================================================

.equ GUI_DESKTOP, 0x000C4353
.equ GUI_DESK_TOP, 0x000E4A5A
.equ GUI_DESK_BOT, 0x00052633
.equ GUI_DESK_RING, 0x00146173
.equ GUI_DESK_DISC, 0x000B3D4C
.equ GUI_TASKBAR, 0x0009303E
.equ GUI_TASK_TOP, 0x000E3D4C
.equ GUI_TASK_BOT, 0x00072631
.equ GUI_WIN_BODY, 0x00F2EDE3
.equ GUI_WIN_BG, 0x00F2EDE3
.equ GUI_WIN_BORDER, 0x000B2E3A
.equ GUI_WIN_SHADOW, 0x0004202B
.equ GUI_WIN_TITLE, 0x000E4A5A
.equ GUI_WIN_TITLE_L, 0x001B7A8C
.equ GUI_WIN_TITLE2, 0x005A6B70
.equ GUI_WIN_TITLE2L, 0x007E9296
.equ GUI_CLOSE, 0x00D94F3D
.equ GUI_CLOSE_DARK, 0x00A93424
.equ GUI_WHITE, 0x00FFFFFF
.equ GUI_BLACK, 0x00101E24
.equ GUI_ACCENT2, 0x00E88B3A
.equ GUI_ACCENT_L, 0x00FFB35C
.equ GUI_MUTED, 0x009FB8BE
.equ GUI_TEAL_L, 0x0017708A
.equ TOPBAR_H, 30               // barra superior (topbar_draw.S)

// Resolucao real do framebuffer (fb_width/fb_height, hal.S):
// as primitivas recortam por ela, nao pela constante do
// pedido inicial - caminho pronto p/ 1920x1080 e 3840x2160
// (hal_layout da as metricas escaladas). x16/x17 = scratch
// livres neste ficheiro e em apps.S.
.macro SCR_W r
    adrp    x16, fb_width
    add     x16, x16, :lo12:fb_width
    ldr     \r, [x16]
.endm
.macro SCR_H r
    adrp    x16, fb_height
    add     x16, x16, :lo12:fb_height
    ldr     \r, [x16]
.endm
.macro CMP_SCR_W r
    SCR_W   w17
    cmp     \r, w17
.endm
.macro CMP_SCR_H r
    SCR_H   w17
    cmp     \r, w17
.endm

// Offset/clip globais de desenho (conteudo das janelas):
// draw_off_x/y somam-se a todas as coordenadas das primitivas
// (fill_rect/fill_circle/texto/linhas/blend); clip_* recorta
// quando clip_on!=0. Fora do conteudo: offset 0, clip off
// (clip_set_full). E assim que apps antigas desenhadas em
// coordenadas absolutas acompanham a janela ao mover/maximizar,
// centradas e recortadas sem reescrever cada app.
clip_set_full:
    // rectangulo tambem a tela toda: btn_label intersecta
    // clip_x1 mesmo com clip_on=0 (rotulos cortados fora
    // de janelas, ex. menu da barra superior)
    adrp    x0, clip_x0
    add     x0, x0, :lo12:clip_x0
    str     wzr, [x0]
    adrp    x0, clip_y0
    add     x0, x0, :lo12:clip_y0
    str     wzr, [x0]
    adrp    x0, fb_width
    add     x0, x0, :lo12:fb_width
    ldr     w1, [x0]
    adrp    x0, clip_x1
    add     x0, x0, :lo12:clip_x1
    str     w1, [x0]
    adrp    x0, fb_height
    add     x0, x0, :lo12:fb_height
    ldr     w1, [x0]
    adrp    x0, clip_y1
    add     x0, x0, :lo12:clip_y1
    str     w1, [x0]
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    str     wzr, [x0]
    adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    str     wzr, [x0]
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    str     wzr, [x0]
    ret
// clip_set: w0=x0 w1=y0 w2=x1 w3=y1 (absolutos, x1/y1 exclusivos)
clip_set:
    adrp    x4, clip_x0
    add     x4, x4, :lo12:clip_x0
    str     w0, [x4]
    adrp    x4, clip_y0
    add     x4, x4, :lo12:clip_y0
    str     w1, [x4]
    adrp    x4, clip_x1
    add     x4, x4, :lo12:clip_x1
    str     w2, [x4]
    adrp    x4, clip_y1
    add     x4, x4, :lo12:clip_y1
    str     w3, [x4]
    adrp    x4, clip_on
    add     x4, x4, :lo12:clip_on
    mov     w0, #1
    str     w0, [x4]
    ret
// draw_offset_set: w0=dx w1=dy
draw_offset_set:
    adrp    x2, draw_off_x
    add     x2, x2, :lo12:draw_off_x
    str     w0, [x2]
    adrp    x2, draw_off_y
    add     x2, x2, :lo12:draw_off_y
    str     w1, [x2]
    ret

// fill_rect: w0=x w1=y w2=w w3=h w4=cor (offset+clip+ecra)
fill_rect:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    ldr     w0, [x0]
    add     w19, w19, w0
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    ldr     w0, [x0]
    add     w20, w20, w0
    cmp     w21, #0
    b.le    fill_done
    cmp     w22, #0
    b.le    fill_done
    // limites: ecra, intersectado com clip se ativo
    mov     w24, #0                 // lim x0
    mov     w25, #0                 // lim y0
    SCR_W     w26          // lim x1
    // y1 em pilha
    SCR_H     w0
    str     w0, [sp, #72]
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, clip_x0
    add     x0, x0, :lo12:clip_x0
    ldr     w24, [x0]
    adrp    x0, clip_y0
    add     x0, x0, :lo12:clip_y0
    ldr     w25, [x0]
    adrp    x0, clip_x1
    add     x0, x0, :lo12:clip_x1
    ldr     w26, [x0]
    adrp    x0, clip_y1
    add     x0, x0, :lo12:clip_y1
    ldr     w0, [x0]
    str     w0, [sp, #72]
1:  cmp     w24, #0
    b.ge    1f
    mov     w24, #0
1:  cmp     w25, #0
    b.ge    1f
    mov     w25, #0
1:  CMP_SCR_W     w26
    b.le    1f
    SCR_W     w26
1:  ldr     w0, [sp, #72]
    CMP_SCR_H     w0
    b.le    1f
    SCR_H     w0
    str     w0, [sp, #72]
1:  // recortar esquerda/cima
    cmp     w19, w24
    b.ge    1f
    sub     w0, w24, w19
    sub     w21, w21, w0
    mov     w19, w24
1:  cmp     w20, w25
    b.ge    1f
    sub     w0, w25, w20
    sub     w22, w22, w0
    mov     w20, w25
1:  cmp     w21, #0
    b.le    fill_done
    cmp     w22, #0
    b.le    fill_done
    add     w0, w19, w21
    cmp     w0, w26
    b.le    1f
    sub     w21, w26, w19
1:  ldr     w0, [sp, #72]
    add     w1, w20, w22
    cmp     w1, w0
    b.le    1f
    sub     w22, w0, w20
1:  cmp     w21, #0
    b.le    fill_done
    cmp     w22, #0
    b.le    fill_done
    adrp    x24, fb_ptr
    add     x24, x24, :lo12:fb_ptr
    ldr     x24, [x24]
    cbz     x24, fill_done
    adrp    x0, fb_pitch
    add     x0, x0, :lo12:fb_pitch
    ldr     w25, [x0]
    mul     w0, w20, w25
    add     x24, x24, x0
    add     x24, x24, w19, uxtw #2
    mov     w26, #0
fill_row:
    cmp     w26, w22
    b.ge    fill_done
    mov     x0, x24
    mov     w1, #0
fill_col:
    cmp     w1, w21
    b.ge    fill_next
    str     w23, [x0], #4
    add     w1, w1, #1
    b       fill_col
fill_next:
    add     x24, x24, x25
    add     w26, w26, #1
    b       fill_row
fill_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// blend_pixel: w0=x w1=y w2=cor w3=alpha 0..255 (AA)
// Respeita offset+clip+ecra. Mistura com o pixel existente.
blend_pixel:
    adrp    x4, draw_off_x
    add     x4, x4, :lo12:draw_off_x
    ldr     w4, [x4]
    add     w0, w0, w4
    adrp    x4, draw_off_y
    add     x4, x4, :lo12:draw_off_y
    ldr     w4, [x4]
    add     w1, w1, w4
    cmp     w0, #0
    b.lt    9f
    CMP_SCR_W     w0
    b.ge    9f
    cmp     w1, #0
    b.lt    9f
    CMP_SCR_H     w1
    b.ge    9f
    adrp    x4, clip_on
    add     x4, x4, :lo12:clip_on
    ldr     w4, [x4]
    cbz     w4, 1f
    adrp    x4, clip_x0
    add     x4, x4, :lo12:clip_x0
    ldr     w4, [x4]
    cmp     w0, w4
    b.lt    9f
    adrp    x4, clip_x1
    add     x4, x4, :lo12:clip_x1
    ldr     w4, [x4]
    cmp     w0, w4
    b.ge    9f
    adrp    x4, clip_y0
    add     x4, x4, :lo12:clip_y0
    ldr     w4, [x4]
    cmp     w1, w4
    b.lt    9f
    adrp    x4, clip_y1
    add     x4, x4, :lo12:clip_y1
    ldr     w4, [x4]
    cmp     w1, w4
    b.ge    9f
1:  cmp     w3, #0
    b.le    9f
    cmp     w3, #255
    b.le    2f
    mov     w3, #255
2:  adrp    x4, fb_ptr
    add     x4, x4, :lo12:fb_ptr
    ldr     x4, [x4]
    cbz     x4, 9f
    adrp    x5, fb_pitch
    add     x5, x5, :lo12:fb_pitch
    ldr     w5, [x5]
    mul     w6, w1, w5
    add     x4, x4, x6
    add     x4, x4, w0, uxtw #2
    ldr     w5, [x4]                // fundo
    // canal a canal: out = (fg*a + bg*(255-a))/255
    mov     w6, #255
    sub     w6, w6, w3              // 255-a
    mov     w7, #0                  // resultado
    mov     w8, #16
3:  lsr     w9, w2, w8
    and     w9, w9, #255
    mul     w9, w9, w3
    lsr     w10, w5, w8
    and     w10, w10, #255
    mul     w10, w10, w6
    add     w9, w9, w10
    mov     w10, #257
    mul     w9, w9, w10
    lsr     w9, w9, #16             // ~ /255 sem udiv
    lsl     w9, w9, w8
    orr     w7, w7, w9
    subs    w8, w8, #8
    b.ge    3b
    str     w7, [x4]
9:  ret

// isqrt: w0=n -> w0=floor(sqrt(n)) (n>=0)
isqrt:
    mov     w1, #0                  // resultado
    mov     w2, #0x4000
    lsl     w2, w2, #16             // 1<<30
1:  cmp     w2, w0
    b.le    2f
    lsr     w2, w2, #2
    b       1b
2:  cbz     w2, 9f
    add     w3, w1, w2
    cmp     w0, w3
    b.lt    3f
    sub     w0, w0, w3
    lsr     w1, w1, #1
    add     w1, w1, w2
    b       4f
3:  lsr     w1, w1, #1
4:  lsr     w2, w2, #2
    b       2b
9:  mov     w0, w1
    ret

// fill_circle: w0=cx w1=cy w2=raio w3=cor
// AA: por linha, dx exato em ponto fixo (sqrt escalado x16);
// o pixel de cada extremidade e misturado (blend) com alpha
// proporcional a fracao coberta. Cantos arredondados herdam.
fill_circle:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0                 // cx
    mov     w20, w1                 // cy
    mov     w21, w2                 // r
    mov     w22, w3                 // cor
    cmp     w21, #0
    b.lt    fc_done
    neg     w23, w21                // dy = -r
fc_row:
    cmp     w23, w21
    b.gt    fc_done
    mul     w24, w21, w21
    mul     w0, w23, w23
    sub     w24, w24, w0            // r*r-dy*dy
    lsl     w0, w24, #8             // x256 p/ sqrt x16
    bl      isqrt                   // w0 = dx*16
    mov     w25, w0
    lsr     w26, w25, #4            // dx inteiro
    and     w27, w25, #15           // fracao 0..15
    // faixa solida cx-dx .. cx+dx
    sub     w0, w19, w26
    add     w1, w20, w23
    lsl     w2, w26, #1
    add     w2, w2, #1
    mov     w3, #1
    mov     w4, w22
    bl      fill_rect
    // pixels AA nas extremidades (alpha = fracao/16*255)
    cbz     w27, fc_next
    lsl     w28, w27, #4
    sub     w28, w28, w27           // frac*15 ~= frac/16*240
    sub     w0, w19, w26
    sub     w0, w0, #1
    add     w1, w20, w23
    mov     w2, w22
    mov     w3, w28
    bl      blend_pixel
    add     w0, w19, w26
    add     w0, w0, #1
    add     w1, w20, w23
    mov     w2, w22
    mov     w3, w28
    bl      blend_pixel
fc_next:
    add     w23, w23, #1
    b       fc_row
fc_done:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// fill_rounded_rect: w0=x w1=y w2=w w3=h w4=raio w5=cor
// Cantos circulares com cobertura fracionaria por linha
// (gradient_shape_rect, mais abaixo).
fill_rounded_rect:
    mov     w6, w5
    mov     w7, #0
    b       gradient_shape_rect

// grad_chan: w0=topo w1=fundo w2=i w3=den w4=shift -> w0=canal
grad_chan:
    lsr     w5, w0, w4
    and     w5, w5, #255
    lsr     w6, w1, w4
    and     w6, w6, #255
    sub     w6, w6, w5
    mul     w6, w6, w2
    sdiv    w6, w6, w3
    add     w0, w5, w6
    ret

// gradient_rect: w0=x w1=y w2=w w3=h w4=cor topo w5=cor fundo
// Gradiente vertical com dither Bayer (sem bandas).
gradient_rect:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    sub     w26, w22, #1
    cmp     w26, #1
    b.ge    1f
    mov     w26, #1
1:  mov     w25, #0
gr_row:
    cmp     w25, w22
    b.ge    gr_done
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    mov     w3, w26
    mov     w4, #16
    bl      grad_chan_fp
    str     w0, [sp, #64]
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    mov     w3, w26
    mov     w4, #8
    bl      grad_chan_fp
    str     w0, [sp, #68]
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    mov     w3, w26
    mov     w4, #0
    bl      grad_chan_fp
    mov     w5, w0
    ldr     w3, [sp, #64]
    ldr     w4, [sp, #68]
    mov     w0, w19
    add     w1, w20, w25
    mov     w2, w21
    bl      grad_row_fill
    add     w25, w25, #1
    b       gr_row
gr_done:
    ldr     x30, [sp, #80]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret


// ============================================================
// Primitivos suaves p/ icones e controlos modernos (v0.6.2):
// tudo desenhado por codigo, sem bitmaps. Respeitam offset,
// clip e ecra (via fill_rect/blend_pixel) e preservam
// x19-x28 (os chamadores de icones guardam estado ai).
// ============================================================

// rr_inset: w0=dy (distancia a borda horiz.) w1=raio -> w0=inset
// inset = r - sqrt(r*r - (r-dy)^2), dy<r; senao 0.
rr_inset:
    cmp     w0, w1
    b.ge    9f
    sub     w2, w1, w0
    mul     w3, w1, w1
    mul     w2, w2, w2
    sub     w0, w3, w2
    stp     x29, x30, [sp, #-16]!
    bl      isqrt
    ldp     x29, x30, [sp], #16
    sub     w0, w1, w0
    ret
9:  mov     w0, #0
    ret

// blend_rect: w0=x w1=y w2=w w3=h w4=cor w5=alpha 0..255
// Caminho rapido: clip uma vez, mistura inline direta no FB
// (sem chamada por pixel) - sombras/veu/translucidez grandes.
blend_rect:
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
    mov     w23, w4                 // cor
    mov     w24, w5                 // alpha
    cmp     w24, #0
    b.le    9f
    cmp     w24, #255
    b.le    1f
    mov     w24, #255
1:  adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    ldr     w0, [x0]
    add     w19, w19, w0
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    ldr     w0, [x0]
    add     w20, w20, w0
    cmp     w21, #0
    b.le    9f
    cmp     w22, #0
    b.le    9f
    mov     w25, #0
    mov     w26, #0
    SCR_W     w27
    SCR_H     w28
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, clip_x0
    add     x0, x0, :lo12:clip_x0
    ldr     w25, [x0]
    adrp    x0, clip_y0
    add     x0, x0, :lo12:clip_y0
    ldr     w26, [x0]
    adrp    x0, clip_x1
    add     x0, x0, :lo12:clip_x1
    ldr     w27, [x0]
    adrp    x0, clip_y1
    add     x0, x0, :lo12:clip_y1
    ldr     w28, [x0]
2:  cmp     w25, #0
    csel    w25, wzr, w25, lt
    cmp     w26, #0
    csel    w26, wzr, w26, lt
    CMP_SCR_W     w27
    SCR_W     w0
    csel    w27, w0, w27, gt
    CMP_SCR_H     w28
    SCR_H     w0
    csel    w28, w0, w28, gt
    cmp     w19, w25
    b.ge    3f
    sub     w0, w25, w19
    sub     w21, w21, w0
    mov     w19, w25
3:  cmp     w20, w26
    b.ge    4f
    sub     w0, w26, w20
    sub     w22, w22, w0
    mov     w20, w26
4:  add     w0, w19, w21
    cmp     w0, w27
    b.le    5f
    sub     w21, w27, w19
5:  add     w0, w20, w22
    cmp     w0, w28
    b.le    6f
    sub     w22, w28, w20
6:  cmp     w21, #0
    b.le    9f
    cmp     w22, #0
    b.le    9f
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    str     x0, [sp, #80]
    adrp    x0, fb_pitch
    add     x0, x0, :lo12:fb_pitch
    ldr     w0, [x0]
    str     w0, [sp, #88]
    // pre-calcular fg*a por canal e 255-a
    mov     w25, #255
    sub     w25, w25, w24           // 255-a
    lsr     w26, w23, #16
    and     w26, w26, #255
    mul     w26, w26, w24           // R*a
    lsr     w27, w23, #8
    and     w27, w27, #255
    mul     w27, w27, w24           // G*a
    and     w28, w23, #255
    mul     w28, w28, w24           // B*a
    mov     w23, #257
    // linhas
    mov     w24, #0                 // dy
7:  cmp     w24, w22
    b.ge    9f
    ldr     x0, [sp, #80]
    add     w1, w20, w24
    ldr     w2, [sp, #88]
    mul     w1, w1, w2
    add     x0, x0, x1
    add     x0, x0, w19, uxtw #2    // ptr da linha
    mov     w1, #0                  // dx
8:  cmp     w1, w21
    b.ge    10f
    ldr     w2, [x0]
    lsr     w3, w2, #16
    and     w3, w3, #255
    mul     w3, w3, w25
    add     w3, w3, w26
    mul     w3, w3, w23
    lsr     w3, w3, #16
    lsl     w3, w3, #16
    lsr     w4, w2, #8
    and     w4, w4, #255
    mul     w4, w4, w25
    add     w4, w4, w27
    mul     w4, w4, w23
    lsr     w4, w4, #16
    lsl     w4, w4, #8
    orr     w3, w3, w4
    and     w4, w2, #255
    mul     w4, w4, w25
    add     w4, w4, w28
    mul     w4, w4, w23
    lsr     w4, w4, #16
    orr     w3, w3, w4
    str     w3, [x0], #4
    add     w1, w1, #1
    b       8b
10: add     w24, w24, #1
    b       7b
9:  ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// blend_rounded_rect: w0=x w1=y w2=w w3=h w4=raio w5=cor w6=alpha
// Bordas com cobertura fracionaria (blend_shape_rect).
blend_rounded_rect:
    mov     w7, #0
    b       blend_shape_rect

// gradient_rounded_rect: w0=x w1=y w2=w w3=h w4=raio
//                        w5=cor topo w6=cor fundo
// Gradiente com dither + cantos com cobertura fracionaria.
gradient_rounded_rect:
    mov     w7, #0
    b       gradient_shape_rect

// fill_tri_right: w0=x (base) w1=cy w2=meia-altura w3=comprimento
//                 w4=cor. Triangulo a apontar p/ a direita, ponta
//                 e diagonais com AA por fracao de pixel.
fill_tri_right:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    neg     w24, w21                // dy
1:  cmp     w24, w21
    b.gt    9f
    cmp     w24, #0
    cneg    w0, w24, lt             // |dy|
    sub     w0, w21, w0             // meia-altura restante
    lsl     w0, w0, #8
    mul     w0, w0, w22
    udiv    w0, w0, w21             // x_end relativo *256
    lsr     w25, w0, #8             // parte inteira
    and     w26, w0, #255           // fracao
    cbz     w25, 2f
    mov     w0, w19
    add     w1, w20, w24
    mov     w2, w25
    mov     w3, #1
    mov     w4, w23
    bl      fill_rect
2:  cbz     w26, 3f
    add     w0, w19, w25
    add     w1, w20, w24
    mov     w2, w23
    mov     w3, w26
    bl      blend_pixel
3:  add     w24, w24, #1
    b       1b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fill_tri_left: w0=x (ponta) w1=cy w2=meia-altura w3=comprimento
//                w4=cor. Espelho do anterior.
fill_tri_left:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    neg     w24, w21
1:  cmp     w24, w21
    b.gt    9f
    cmp     w24, #0
    cneg    w0, w24, lt
    sub     w0, w21, w0
    lsl     w0, w0, #8
    mul     w0, w0, w22
    udiv    w0, w0, w21
    lsr     w25, w0, #8
    and     w26, w0, #255
    cbz     w25, 2f
    add     w0, w19, w22
    sub     w0, w0, w25
    add     w1, w20, w24
    mov     w2, w25
    mov     w3, #1
    mov     w4, w23
    bl      fill_rect
2:  cbz     w26, 3f
    add     w0, w19, w22
    sub     w0, w0, w25
    sub     w0, w0, #1
    add     w1, w20, w24
    mov     w2, w23
    mov     w3, w26
    bl      blend_pixel
3:  add     w24, w24, #1
    b       1b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret


// fill_tri_up: w0=cx w1=y_topo w2=meia-largura base w3=altura w4=cor
fill_tri_up:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, #0                 // dy
1:  cmp     w24, w22
    b.gt    9f
    lsl     w0, w24, #8
    mul     w0, w0, w21
    udiv    w0, w0, w22             // meia-largura*256
    lsr     w25, w0, #8
    and     w26, w0, #255
    sub     w0, w19, w25
    add     w1, w20, w24
    lsl     w2, w25, #1
    add     w2, w2, #1
    mov     w3, #1
    mov     w4, w23
    bl      fill_rect
    cbz     w26, 2f
    sub     w0, w19, w25
    sub     w0, w0, #1
    add     w1, w20, w24
    mov     w2, w23
    mov     w3, w26
    bl      blend_pixel
    add     w0, w19, w25
    add     w0, w0, #1
    add     w1, w20, w24
    mov     w2, w23
    mov     w3, w26
    bl      blend_pixel
2:  add     w24, w24, #1
    b       1b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fill_tri_down: w0=cx w1=y_base w2=meia-largura w3=altura w4=cor
fill_tri_down:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, #0
1:  cmp     w24, w22
    b.gt    9f
    sub     w0, w22, w24
    lsl     w0, w0, #8
    mul     w0, w0, w21
    udiv    w0, w0, w22
    lsr     w25, w0, #8
    and     w26, w0, #255
    sub     w0, w19, w25
    add     w1, w20, w24
    lsl     w2, w25, #1
    add     w2, w2, #1
    mov     w3, #1
    mov     w4, w23
    bl      fill_rect
    cbz     w26, 2f
    sub     w0, w19, w25
    sub     w0, w0, #1
    add     w1, w20, w24
    mov     w2, w23
    mov     w3, w26
    bl      blend_pixel
    add     w0, w19, w25
    add     w0, w0, #1
    add     w1, w20, w24
    mov     w2, w23
    mov     w3, w26
    bl      blend_pixel
2:  add     w24, w24, #1
    b       1b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// soft_shadow_rounded: w0=x w1=y w2=w w3=h w4=raio
// Sombra suave em tres camadas translucidas deslocadas
// (queda gradual, sem degrau visivel).
soft_shadow_rounded:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    sub     w0, w19, #2
    add     w1, w20, #7
    add     w2, w21, #4
    mov     w3, w22
    add     w4, w23, #2
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #14
    bl      blend_rounded_rect
    sub     w0, w19, #1
    add     w1, w20, #5
    add     w2, w21, #2
    mov     w3, w22
    add     w4, w23, #1
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #22
    bl      blend_rounded_rect
    mov     w0, w19
    add     w1, w20, #3
    mov     w2, w21
    mov     w3, w22
    mov     w4, w23
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #30
    bl      blend_rounded_rect
    ldr     x30, [sp, #64]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// icon_tile: w0=x w1=y w2=tamanho w3=raio (0=automatico
// 22,4% do lado, proporcao macOS) w4=cor topo w5=cor fundo
// Azulejo de icone squircle: sombra suave em camadas,
// gradiente vertical com dither, brilho superior e sombra
// inferior em rampas de alpha (sem bandas duras), fio de
// luz no topo. Desenhado a 3-4x pelo SSAA nos icones de
// app; direto continua suave pelas bordas fracionarias.
icon_tile:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    cbnz    w22, 1f
    mov     w0, w21
    bl      squircle_radius
    mov     w22, w0
1:  // sombra (tres camadas, forma squircle)
    sub     w0, w19, #2
    mov     w1, #18
    udiv    w1, w21, w1
    cmp     w1, #2
    b.ge    1f
    mov     w1, #2
1:  add     w1, w20, w1
    add     w1, w1, #4
    add     w2, w21, #4
    mov     w3, w21
    add     w4, w22, #2
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #16
    bl      blend_squircle_rect
    sub     w0, w19, #1
    mov     w1, #18
    udiv    w1, w21, w1
    cmp     w1, #2
    b.ge    1f
    mov     w1, #2
1:  add     w1, w20, w1
    add     w1, w1, #2
    add     w2, w21, #2
    mov     w3, w21
    add     w4, w22, #1
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #26
    bl      blend_squircle_rect
    mov     w0, w19
    mov     w1, #18
    udiv    w1, w21, w1
    cmp     w1, #2
    b.ge    1f
    mov     w1, #2
1:  add     w1, w20, w1
    mov     w2, w21
    mov     w3, w21
    mov     w4, w22
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #34
    bl      blend_squircle_rect
    // corpo gradiente squircle
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w21
    mov     w4, w22
    mov     w5, w23
    mov     w6, w24
    bl      gradient_squircle_rect
    // brilho superior: rampa de 8 faixas, alpha 46 -> 0
    mov     w25, #0
1:  cmp     w25, #8
    b.ge    2f
    lsr     w0, w21, #1
    mul     w0, w25, w0
    lsr     w26, w0, #3             // dy
    add     w0, w26, #1
    mov     w1, w22
    mov     w2, #1
    bl      shape_inset_fp
    lsr     w0, w0, #8
    add     w27, w0, #1             // inset
    add     w0, w19, w27
    add     w1, w20, w26
    add     w1, w1, #1
    sub     w2, w21, w27
    sub     w2, w2, w27
    lsr     w3, w21, #4
    add     w3, w3, #1
    movz    w4, #65535
    movk    w4, #255, lsl #16
    mov     w5, #46
    mov     w6, #6
    mul     w6, w25, w6
    sub     w5, w5, w6
    bl      blend_rect
    add     w25, w25, #1
    b       1b
2:  // sombra interior inferior: rampa 0 -> 30
    mov     w25, #0
1:  cmp     w25, #6
    b.ge    2f
    mov     w0, #3
    udiv    w0, w21, w0             // terco inferior
    mul     w0, w25, w0
    mov     w1, #6
    udiv    w26, w0, w1             // dy dentro do terco
    mov     w0, #3
    udiv    w0, w21, w0
    sub     w0, w0, w26
    mov     w1, w22
    mov     w2, #1
    bl      shape_inset_fp
    lsr     w0, w0, #8
    add     w27, w0, #1
    add     w0, w19, w27
    add     w1, w20, w21
    mov     w3, #3
    udiv    w3, w21, w3
    sub     w1, w1, w3
    add     w1, w1, w26
    sub     w2, w21, w27
    sub     w2, w2, w27
    mov     w3, #18
    udiv    w3, w21, w3
    add     w3, w3, #1
    movz    w4, #0
    mov     w5, #5
    mul     w5, w25, w5
    add     w5, w5, #5
    bl      blend_rect
    add     w25, w25, #1
    b       1b
2:  // fio de luz no topo + fio escuro na base
    add     w0, w19, w22
    add     w1, w20, #1
    sub     w2, w21, w22
    sub     w2, w2, w22
    mov     w3, #1
    movz    w4, #65535
    movk    w4, #255, lsl #16
    mov     w5, #100
    bl      blend_rect
    add     w0, w19, w22
    add     w1, w20, w21
    sub     w1, w1, #2
    sub     w2, w21, w22
    sub     w2, w2, w22
    mov     w3, #1
    movz    w4, #0
    mov     w5, #60
    bl      blend_rect
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ring_circle: w0=cx w1=cy w2=raio ext. w3=espessura w4=cor
//              w5=cor interior (o que fica dentro do anel)
ring_circle:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w23
    bl      fill_circle
    mov     w0, w19
    mov     w1, w20
    sub     w2, w21, w22
    mov     w3, w24
    bl      fill_circle
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


// ============================================================
// Formas suaves + gradientes com dither (melhoria visual):
// - cantos circulares com cobertura fracionaria por linha
//   (inset em ponto fixo 8.8, pixel de borda misturado com
//   alpha = cobertura real, nao um valor fixo);
// - cantos "squircle" estilo macOS: raio de canto de
//   22,4% do lado do icone (56px -> 12,5px; 104px -> 23px)
//   e curva de superelipse de expoente 3 no quadrante do
//   canto: inset/r = 1-(1-(1-dy/r)^3)^(1/3), tabela de 65
//   passos com interpolacao. Curvatura continua (sem o
//   salto tangente->arco do retangulo arredondado simples),
//   lados retos como nos icones do macOS;
// - gradientes verticais com dither ordenado Bayer 4x4
//   sobre a parte fracionaria de cada canal: acaba com as
//   bandas horizontais visiveis em gradientes suaves
//   (ambiente, azulejos da gaveta, botoes).
// Todas respeitam draw_off/clip/ecra e fb_ptr/fb_pitch
// (funcionam sobre o buffer fora do ecra do SSAA) e
// preservam x19-x28.
// ============================================================

// col_mix: w0=cor1 w1=cor2 w2=t 0..255 -> w0=mistura
col_mix:
    mov     w3, #255
    sub     w3, w3, w2              // 255-t
    mov     w4, #0                  // resultado
    mov     w5, #16                 // shift
1:  lsr     w6, w0, w5
    and     w6, w6, #255
    mul     w6, w6, w3
    lsr     w7, w1, w5
    and     w7, w7, #255
    mul     w7, w7, w2
    add     w6, w6, w7
    mov     w7, #257
    mul     w6, w6, w7
    lsr     w6, w6, #16
    lsl     w6, w6, w5
    orr     w4, w4, w6
    subs    w5, w5, #8
    b.ge    1b
    mov     w0, w4
    ret
// col_lighten: w0=cor w1=quantidade 0..255 -> w0 (para branco)
col_lighten:
    mov     w2, w1
    movz    w1, #65535
    movk    w1, #255, lsl #16
    b       col_mix
// col_darken: w0=cor w1=quantidade 0..255 -> w0 (para preto)
col_darken:
    mov     w2, w1
    mov     w1, #0
    b       col_mix

// shape_inset_fp: w0=dy (distancia a borda horizontal)
//                 w1=raio w2=0 circulo / 1 squircle
//                 -> w0=inset*256
shape_inset_fp:
    cmp     w1, #0
    b.le    9f
    cmp     w0, w1
    b.ge    9f
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cbnz    w2, 5f
    // circulo: inset = r - sqrt(r*r-(r-dy)^2)
    sub     w3, w1, w0
    mul     w4, w1, w1
    mul     w3, w3, w3
    sub     w4, w4, w3              // v
    mov     w5, w1                  // raio (isqrt destroi w1-w3)
    cmp     w1, #128
    b.gt    3f
    lsl     w0, w4, #16
    stp     x29, x30, [sp, #-16]!
    bl      isqrt                   // sqrt(v)*256
    ldp     x29, x30, [sp], #16
    lsl     w5, w5, #8
    sub     w0, w5, w0
    ret
3:  mov     w0, w4
    stp     x29, x30, [sp, #-16]!
    bl      isqrt
    ldp     x29, x30, [sp], #16
    sub     w0, w5, w0
    lsl     w0, w0, #8
    ret
5:  // squircle: idx = dy*64/r com resto p/ interpolar
    lsl     w3, w0, #6              // dy*64
    udiv    w4, w3, w1              // idx 0..63
    msub    w5, w4, w1, w3          // resto
    adrp    x6, squircle_table
    add     x6, x6, :lo12:squircle_table
    ldrh    w7, [x6, w4, uxtw #1]   // tabela[idx]
    add     w4, w4, #1
    ldrh    w8, [x6, w4, uxtw #1]   // tabela[idx+1]
    sub     w8, w8, w7
    mul     w8, w8, w5
    sdiv    w8, w8, w1
    add     w7, w7, w8              // inset/r*256 interpolado
    mul     w0, w7, w1              // inset*256
    ret
9:  mov     w0, #0
    ret

// grad_chan_fp: w0=topo w1=fundo w2=i w3=den w4=shift
//               -> w0=canal*256 (ponto fixo p/ dither)
grad_chan_fp:
    lsr     w5, w0, w4
    and     w5, w5, #255
    lsr     w6, w1, w4
    and     w6, w6, #255
    sub     w6, w6, w5
    lsl     w5, w5, #8
    lsl     w6, w6, #8
    mul     w6, w6, w2
    sdiv    w6, w6, w3
    add     w0, w5, w6
    ret

// grad_row_fill: w0=x w1=y w2=largura w3=R*256 w4=G*256 w5=B*256
// Linha horizontal com dither Bayer; respeita offset/clip/ecra.
grad_row_fill:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // x
    mov     w20, w1                 // y
    mov     w21, w2                 // largura
    mov     w22, w3                 // Rfp
    mov     w23, w4                 // Gfp
    mov     w24, w5                 // Bfp
    adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    ldr     w0, [x0]
    add     w19, w19, w0
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    ldr     w0, [x0]
    add     w20, w20, w0
    cmp     w21, #0
    b.le    9f
    cmp     w20, #0
    b.lt    9f
    CMP_SCR_H     w20
    b.ge    9f
    mov     w25, #0                 // lim x0
    SCR_W     w26          // lim x1
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, clip_y0
    add     x0, x0, :lo12:clip_y0
    ldr     w0, [x0]
    cmp     w20, w0
    b.lt    9f
    adrp    x0, clip_y1
    add     x0, x0, :lo12:clip_y1
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    9f
    adrp    x0, clip_x0
    add     x0, x0, :lo12:clip_x0
    ldr     w25, [x0]
    adrp    x0, clip_x1
    add     x0, x0, :lo12:clip_x1
    ldr     w26, [x0]
1:  cmp     w25, #0
    csel    w25, wzr, w25, lt
    CMP_SCR_W     w26
    SCR_W     w0
    csel    w26, w0, w26, gt
    cmp     w19, w25
    b.ge    2f
    sub     w0, w25, w19
    sub     w21, w21, w0
    mov     w19, w25
2:  add     w0, w19, w21
    cmp     w0, w26
    b.le    3f
    sub     w21, w26, w19
3:  cmp     w21, #0
    b.le    9f
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    ldr     w1, [x1]
    mul     w2, w20, w1
    add     x0, x0, x2
    add     x0, x0, w19, uxtw #2    // ptr
    and     w1, w20, #3
    lsl     w1, w1, #2              // linha da matriz Bayer
    mov     w2, #0                  // i
4:  cmp     w2, w21
    b.ge    9f
    add     w3, w19, w2
    and     w3, w3, #3
    orr     w3, w3, w1
    adrp    x4, bayer4
    add     x4, x4, :lo12:bayer4
    ldrb    w3, [x4, x3]
    lsl     w3, w3, #4
    add     w3, w3, #8              // limiar de dither
    add     w4, w22, w3
    lsr     w4, w4, #8
    cmp     w4, #255
    mov     w5, #255
    csel    w4, w5, w4, gt
    lsl     w4, w4, #16
    add     w5, w23, w3
    lsr     w5, w5, #8
    cmp     w5, #255
    mov     w6, #255
    csel    w5, w6, w5, gt
    lsl     w5, w5, #8
    orr     w4, w4, w5
    add     w5, w24, w3
    lsr     w5, w5, #8
    cmp     w5, #255
    mov     w6, #255
    csel    w5, w6, w5, gt
    orr     w4, w4, w5
    str     w4, [x0], #4
    add     w2, w2, #1
    b       4b
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// gradient_shape_rect: w0=x w1=y w2=w w3=h w4=raio
//   w5=cor topo w6=cor fundo w7=0 circulo / 1 squircle
gradient_shape_rect:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #112]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    mov     w25, w6
    str     w7, [sp, #80]           // kind
    cmp     w21, #0
    b.le    9f
    cmp     w22, #0
    b.le    9f
    lsr     w0, w21, #1
    cmp     w23, w0
    b.le    1f
    mov     w23, w0
1:  lsr     w0, w22, #1
    cmp     w23, w0
    b.le    1f
    mov     w23, w0
1:  mov     w26, #0                 // dy
2:  cmp     w26, w22
    b.ge    9f
    // canais da linha em ponto fixo -> pilha 84/88/92
    sub     w28, w22, #1
    cmp     w28, #1
    b.ge    3f
    mov     w28, #1
3:  mov     w0, w24
    mov     w1, w25
    mov     w2, w26
    mov     w3, w28
    mov     w4, #16
    bl      grad_chan_fp
    str     w0, [sp, #84]
    mov     w0, w24
    mov     w1, w25
    mov     w2, w26
    mov     w3, w28
    mov     w4, #8
    bl      grad_chan_fp
    str     w0, [sp, #88]
    mov     w0, w24
    mov     w1, w25
    mov     w2, w26
    mov     w3, w28
    mov     w4, #0
    bl      grad_chan_fp
    str     w0, [sp, #92]
    // inset fracionario
    sub     w0, w22, #1
    sub     w0, w0, w26
    cmp     w26, w0
    csel    w0, w26, w0, lt
    mov     w1, w23
    ldr     w2, [sp, #80]
    bl      shape_inset_fp          // w0=inset*256
    mov     w27, w0
    lsl     w0, w19, #8
    add     w0, w0, w27             // L*256
    add     w1, w19, w21
    lsl     w1, w1, #8
    sub     w1, w1, w27             // R*256
    add     w2, w0, #255
    asr     w2, w2, #8              // li (primeiro solido)
    asr     w3, w1, #8              // ri (fim solido, excl.)
    str     w0, [sp, #96]           // L
    str     w1, [sp, #100]           // R
    cmp     w3, w2
    b.le    4f
    mov     w0, w2
    add     w1, w20, w26
    sub     w2, w3, w2
    ldr     w3, [sp, #84]
    ldr     w4, [sp, #88]
    ldr     w5, [sp, #92]
    bl      grad_row_fill
4:  // bordas com cobertura real
    ldr     w0, [sp, #96]
    and     w1, w0, #255
    cbz     w1, 5f
    mov     w3, #256
    sub     w3, w3, w1              // cobertura 1..255
    asr     w0, w0, #8              // pixel da borda esquerda
    add     w1, w20, w26
    ldr     w2, [sp, #84]
    add     w2, w2, #128
    lsr     w2, w2, #8
    lsl     w2, w2, #16
    ldr     w4, [sp, #88]
    add     w4, w4, #128
    lsr     w4, w4, #8
    lsl     w4, w4, #8
    orr     w2, w2, w4
    ldr     w4, [sp, #92]
    add     w4, w4, #128
    lsr     w4, w4, #8
    orr     w2, w2, w4
    bl      blend_pixel
5:  ldr     w0, [sp, #100]
    and     w1, w0, #255
    cbz     w1, 6f
    mov     w3, w1                  // cobertura
    asr     w0, w0, #8
    add     w1, w20, w26
    ldr     w2, [sp, #84]
    add     w2, w2, #128
    lsr     w2, w2, #8
    lsl     w2, w2, #16
    ldr     w4, [sp, #88]
    add     w4, w4, #128
    lsr     w4, w4, #8
    lsl     w4, w4, #8
    orr     w2, w2, w4
    ldr     w4, [sp, #92]
    add     w4, w4, #128
    lsr     w4, w4, #8
    orr     w2, w2, w4
    bl      blend_pixel
6:  add     w26, w26, #1
    b       2b
9:  ldr     x30, [sp, #112]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #128
    ret

// blend_shape_rect: w0=x w1=y w2=w w3=h w4=raio w5=cor
//                   w6=alpha w7=0 circulo / 1 squircle
blend_shape_rect:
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
    mov     w24, w5
    mov     w25, w6
    str     w7, [sp, #88]
    cmp     w21, #0
    b.le    9f
    cmp     w22, #0
    b.le    9f
    cmp     w25, #0
    b.le    9f
    lsr     w0, w21, #1
    cmp     w23, w0
    b.le    1f
    mov     w23, w0
1:  lsr     w0, w22, #1
    cmp     w23, w0
    b.le    1f
    mov     w23, w0
1:  mov     w26, #0
2:  cmp     w26, w22
    b.ge    9f
    sub     w0, w22, #1
    sub     w0, w0, w26
    cmp     w26, w0
    csel    w0, w26, w0, lt
    mov     w1, w23
    ldr     w2, [sp, #88]
    bl      shape_inset_fp
    mov     w27, w0
    lsl     w0, w19, #8
    add     w0, w0, w27
    add     w1, w19, w21
    lsl     w1, w1, #8
    sub     w1, w1, w27
    str     w0, [sp, #80]
    str     w1, [sp, #84]
    add     w2, w0, #255
    asr     w2, w2, #8
    asr     w3, w1, #8
    cmp     w3, w2
    b.le    4f
    mov     w0, w2
    add     w1, w20, w26
    sub     w2, w3, w2
    mov     w3, #1
    mov     w4, w24
    mov     w5, w25
    bl      blend_rect
4:  ldr     w0, [sp, #80]
    and     w1, w0, #255
    cbz     w1, 5f
    mov     w3, #256
    sub     w3, w3, w1
    mul     w3, w3, w25
    lsr     w3, w3, #8
    asr     w0, w0, #8
    add     w1, w20, w26
    mov     w2, w24
    bl      blend_pixel
5:  ldr     w0, [sp, #84]
    and     w1, w0, #255
    cbz     w1, 6f
    mul     w3, w1, w25
    lsr     w3, w3, #8
    asr     w0, w0, #8
    add     w1, w20, w26
    mov     w2, w24
    bl      blend_pixel
6:  add     w26, w26, #1
    b       2b
9:  ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// gradient_squircle_rect / blend_squircle_rect /
// fill_squircle_rect: mesmas assinaturas das versoes
// arredondadas, cantos squircle (superelipse n=3).
gradient_squircle_rect:
    mov     w7, #1
    b       gradient_shape_rect
blend_squircle_rect:
    mov     w7, #1
    b       blend_shape_rect
// fill_squircle_rect: w0=x w1=y w2=w w3=h w4=raio w5=cor
fill_squircle_rect:
    mov     w6, w5
    mov     w7, #1
    b       gradient_shape_rect
// squircle_radius: w0=lado -> w0=raio 22,4% do lado
// (proporcao dos icones do macOS: 56->12, 104->23)
squircle_radius:
    mov     w1, #224
    mul     w0, w0, w1
    mov     w1, #1000
    udiv    w0, w0, w1
    cmp     w0, #2
    b.ge    1f
    mov     w0, #2
1:  ret

.section .rodata,"a",@progbits
.align 1
// inset/r*256 para dy/r = i/64, superelipse n=3:
// 1-(1-(1-i/64)^3)^(1/3)
squircle_table:
    .hword 256, 164, 141, 125, 113, 102, 94, 86
    .hword 79, 73, 67, 62, 58, 54, 50, 46
    .hword 43, 40, 37, 34, 31, 29, 27, 25
    .hword 23, 21, 19, 18, 16, 15, 13, 12
    .hword 11, 10, 9, 8, 7, 7, 6, 5
    .hword 5, 4, 4, 3, 3, 2, 2, 2
    .hword 1, 1, 1, 1, 1, 0, 0, 0
    .hword 0, 0, 0, 0, 0, 0, 0, 0
    .hword 0
bayer4:
    .byte 0, 8, 2, 10
    .byte 12, 4, 14, 6
    .byte 3, 11, 1, 9
    .byte 15, 7, 13, 5
.section .text,"ax",@progbits


// ============================================================
// SSAA de icones: supersampling real com cache.
//
// ssaa_draw: x0 = descritor (na pilha do chamador):
//   +0  w x        (canto do icone, sem margem)
//   +4  w y
//   +8  w largura  (do icone)
//   +12 w altura
//   +16 x callback
//   +24 w arg      (ex.: id da app / tipo / seccao)
//   +28 w key0     (chaves extra da cache: geometria/cores/
//   +32 w key1      estado de que o desenho depende)
//   +36 w key2
//   +40 w pad      (margem transparente p/ sombra, px finais)
// O icone e desenhado pelo callback a 4x (3x se a tela
// passar de 80px) num buffer fora do ecra, duas vezes:
// sobre preto e sobre branco. Do preto sai a cor
// premultiplicada (C*a); da diferenca branco-preto sai o
// alpha por pixel (a = 255-(Cw-Cb)). A reducao e media de
// caixa SSxSS de cor premultiplicada + alpha, guardada em
// cache LRU de 64 entradas chaveada por (callback, arg,
// tamanho, pad, key0..2): redesenhos e a magnificacao do
// dock (tamanhos discretos) sao blits com alpha, sem
// redesenhar o glifo. O blit respeita draw_off/clip/ecra.
// Callback: w0=arg w1=escala*256 (SS*256) w2=origem hi-res
// (pad*SS); desenha com as primitivas normais a partir de
// (origem,origem), tamanho_final*SS. Nao pode depender de
// rato/hover nem de texto de fonte fixa (ver GTEXT em
// apps.S: texto do glifo e desenhado depois da reducao).
// Tela maxima 128x128 (icone+2*pad).
// ============================================================
.equ SSAA_SLOTS, 64
.equ SSAA_SLOT_STRIDE, 65664
.equ SSAA_HI_PITCH, 1536

// ssaa_draw: x0=descritor
ssaa_draw:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #112]
    mov     x19, x0                 // descritor
    ldr     w20, [x19, #8]          // w
    ldr     w21, [x19, #12]         // h
    ldr     w22, [x19, #40]         // pad
    add     w23, w20, w22
    add     w23, w23, w22           // canvas w
    add     w24, w21, w22
    add     w24, w24, w22           // canvas h
    cmp     w23, #128
    b.gt    ssaa_done
    cmp     w24, #128
    b.gt    ssaa_done
    cmp     w20, #0
    b.le    ssaa_done
    cmp     w21, #0
    b.le    ssaa_done
    // SS: 4x ate 80px de tela, 3x acima
    mov     w25, #4
    cmp     w23, #80
    b.gt    1f
    cmp     w24, #80
    b.le    2f
1:  mov     w25, #3
2:  // procurar na cache
    adrp    x0, ssaa_tick
    add     x0, x0, :lo12:ssaa_tick
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    str     w1, [sp, #80]           // tick atual
    mov     x26, #0                 // slot escolhido (0=nenhum)
    mov     w27, #0                 // i
    mov     w28, #-1                // tick minimo (LRU)
    str     xzr, [sp, #88]          // slot LRU
    str     wzr, [sp, #92]          // hit=0
ssaa_find:
    cmp     w27, #SSAA_SLOTS
    b.ge    ssaa_found
    adrp    x0, ssaa_cache
    add     x0, x0, :lo12:ssaa_cache
    movz    w1, #128
    movk    w1, #1, lsl #16
    mul     w1, w27, w1
    add     x0, x0, w1, uxtw        // slot
    ldr     w1, [x0]                // valid
    cbz     w1, ssaa_empty
    // comparar chave
    ldr     x1, [x19, #16]
    ldr     x2, [x0, #32]
    cmp     x1, x2
    b.ne    ssaa_next
    ldr     w1, [x19, #24]
    ldr     w2, [x0, #4]
    cmp     w1, w2
    b.ne    ssaa_next
    ldr     w1, [x0, #8]
    cmp     w1, w20
    b.ne    ssaa_next
    ldr     w1, [x0, #12]
    cmp     w1, w21
    b.ne    ssaa_next
    ldr     w1, [x0, #16]
    cmp     w1, w22
    b.ne    ssaa_next
    ldr     w1, [x19, #28]
    ldr     w2, [x0, #20]
    cmp     w1, w2
    b.ne    ssaa_next
    ldr     w1, [x19, #32]
    ldr     w2, [x0, #24]
    cmp     w1, w2
    b.ne    ssaa_next
    ldr     w1, [x19, #36]
    ldr     w2, [x0, #28]
    cmp     w1, w2
    b.ne    ssaa_next
    mov     x26, x0                 // hit
    mov     w0, #1
    str     w0, [sp, #92]
    b       ssaa_found
ssaa_empty:
    cbz     x26, 1f
    b       ssaa_next
1:  mov     x26, x0                 // primeiro vazio (provisorio)
    b       ssaa_next
ssaa_next:
    // registar LRU entre os ocupados
    ldr     w1, [x0]
    cbz     w1, 1f
    ldr     w1, [x0, #40]           // tick do slot
    cmp     w28, #0
    b.lt    2f
    cmp     w1, w28
    b.ge    1f
2:  mov     w28, w1
    str     x0, [sp, #88]
1:  add     w27, w27, #1
    b       ssaa_find
ssaa_found:
    cbnz    x26, 1f
    ldr     x26, [sp, #88]          // despejar LRU
1:  ldr     w0, [sp, #80]
    str     w0, [x26, #40]          // tick
    ldr     w0, [sp, #92]
    cbnz    w0, ssaa_blit           // hit: so blit (despejo LRU nao e hit)
    // ---- miss: renderizar preto + branco ----
    str     w23, [sp, #96]          // canvas w
    str     w24, [sp, #100]         // canvas h
    str     w25, [sp, #104]         // SS
    // guardar estado de desenho
    // Estado guardado em variaveis ssaa_save_* (sem reentrancia:
    // callbacks de icone nao chamam ssaa_draw).
    adrp    x0, ssaa_save_fb
    add     x0, x0, :lo12:ssaa_save_fb
    adrp    x1, fb_ptr
    add     x1, x1, :lo12:fb_ptr
    ldr     x1, [x1]
    str     x1, [x0]
    adrp    x0, ssaa_save_pitch
    add     x0, x0, :lo12:ssaa_save_pitch
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, ssaa_save_offx
    add     x0, x0, :lo12:ssaa_save_offx
    adrp    x1, draw_off_x
    add     x1, x1, :lo12:draw_off_x
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, ssaa_save_offy
    add     x0, x0, :lo12:ssaa_save_offy
    adrp    x1, draw_off_y
    add     x1, x1, :lo12:draw_off_y
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, ssaa_save_clip
    add     x0, x0, :lo12:ssaa_save_clip
    adrp    x1, clip_on
    add     x1, x1, :lo12:clip_on
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, ssaa_save_cx0
    add     x0, x0, :lo12:ssaa_save_cx0
    adrp    x1, clip_x0
    add     x1, x1, :lo12:clip_x0
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, ssaa_save_cy0
    add     x0, x0, :lo12:ssaa_save_cy0
    adrp    x1, clip_y0
    add     x1, x1, :lo12:clip_y0
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, ssaa_save_cx1
    add     x0, x0, :lo12:ssaa_save_cx1
    adrp    x1, clip_x1
    add     x1, x1, :lo12:clip_x1
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x0, ssaa_save_cy1
    add     x0, x0, :lo12:ssaa_save_cy1
    adrp    x1, clip_y1
    add     x1, x1, :lo12:clip_y1
    ldr     w1, [x1]
    str     w1, [x0]
    mov     w27, #0                 // passagem 0=preto 1=branco
ssaa_pass:
    cmp     w27, #2
    b.ge    ssaa_reduce
    cbz     w27, 1f
    adrp    x0, ssaa_buf_white
    add     x0, x0, :lo12:ssaa_buf_white
    b       2f
1:  adrp    x0, ssaa_buf_black
    add     x0, x0, :lo12:ssaa_buf_black
2:  adrp    x1, fb_ptr
    add     x1, x1, :lo12:fb_ptr
    str     x0, [x1]
    mov     w0, #SSAA_HI_PITCH
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    str     w0, [x1]
    adrp    x1, draw_off_x
    add     x1, x1, :lo12:draw_off_x
    str     wzr, [x1]
    adrp    x1, draw_off_y
    add     x1, x1, :lo12:draw_off_y
    str     wzr, [x1]
    ldr     w0, [sp, #96]
    ldr     w1, [sp, #104]
    mul     w2, w0, w1              // hi w
    ldr     w0, [sp, #100]
    mul     w3, w0, w1              // hi h
    mov     w0, #0
    mov     w1, #0
    bl      clip_set
    ldr     w2, [sp, #96]
    ldr     w1, [sp, #104]
    mul     w2, w2, w1
    ldr     w3, [sp, #100]
    mul     w3, w3, w1
    mov     w0, #0
    mov     w1, #0
    cbz     w27, 1f
    movz    w4, #65535
    movk    w4, #255, lsl #16
    b       2f
1:  mov     w4, #0
2:  bl      fill_rect
    ldr     w0, [x19, #24]          // arg
    ldr     w1, [sp, #104]
    lsl     w1, w1, #8              // escala*256
    mul     w2, w22, w25            // origem = pad*SS
    ldr     x3, [x19, #16]
    blr     x3
    add     w27, w27, #1
    b       ssaa_pass
ssaa_reduce:
    // repor estado de desenho
    adrp    x0, ssaa_save_fb
    add     x0, x0, :lo12:ssaa_save_fb
    ldr     x0, [x0]
    adrp    x1, fb_ptr
    add     x1, x1, :lo12:fb_ptr
    str     x0, [x1]
    adrp    x0, ssaa_save_pitch
    add     x0, x0, :lo12:ssaa_save_pitch
    ldr     w0, [x0]
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    str     w0, [x1]
    adrp    x0, ssaa_save_offx
    add     x0, x0, :lo12:ssaa_save_offx
    ldr     w0, [x0]
    adrp    x1, draw_off_x
    add     x1, x1, :lo12:draw_off_x
    str     w0, [x1]
    adrp    x0, ssaa_save_offy
    add     x0, x0, :lo12:ssaa_save_offy
    ldr     w0, [x0]
    adrp    x1, draw_off_y
    add     x1, x1, :lo12:draw_off_y
    str     w0, [x1]
    adrp    x0, ssaa_save_clip
    add     x0, x0, :lo12:ssaa_save_clip
    ldr     w0, [x0]
    adrp    x1, clip_on
    add     x1, x1, :lo12:clip_on
    str     w0, [x1]
    adrp    x0, ssaa_save_cx0
    add     x0, x0, :lo12:ssaa_save_cx0
    ldr     w0, [x0]
    adrp    x1, clip_x0
    add     x1, x1, :lo12:clip_x0
    str     w0, [x1]
    adrp    x0, ssaa_save_cy0
    add     x0, x0, :lo12:ssaa_save_cy0
    ldr     w0, [x0]
    adrp    x1, clip_y0
    add     x1, x1, :lo12:clip_y0
    str     w0, [x1]
    adrp    x0, ssaa_save_cx1
    add     x0, x0, :lo12:ssaa_save_cx1
    ldr     w0, [x0]
    adrp    x1, clip_x1
    add     x1, x1, :lo12:clip_x1
    str     w0, [x1]
    adrp    x0, ssaa_save_cy1
    add     x0, x0, :lo12:ssaa_save_cy1
    ldr     w0, [x0]
    adrp    x1, clip_y1
    add     x1, x1, :lo12:clip_y1
    str     w0, [x1]
    // cabecalho do slot
    mov     w0, #1
    str     w0, [x26]
    ldr     w0, [x19, #24]
    str     w0, [x26, #4]
    str     w20, [x26, #8]
    str     w21, [x26, #12]
    str     w22, [x26, #16]
    ldr     w0, [x19, #28]
    str     w0, [x26, #20]
    ldr     w0, [x19, #32]
    str     w0, [x26, #24]
    ldr     w0, [x19, #36]
    str     w0, [x26, #28]
    ldr     x0, [x19, #16]
    str     x0, [x26, #32]
    ldr     w0, [sp, #104]
    str     w0, [x26, #44]
    ldr     w0, [sp, #96]
    str     w0, [x26, #48]
    ldr     w0, [sp, #100]
    str     w0, [x26, #52]
    // reducao caixa SSxSS -> pixels premultiplicados+alpha
    // x27=cy, usa pilha: 80=tick (morto), 84=divisor/2 etc.
    ldr     w0, [sp, #104]
    mul     w0, w0, w0              // SS*SS
    str     w0, [sp, #84]           // n
    mov     w27, #0                 // cy
ssaa_red_row:
    ldr     w0, [sp, #100]
    cmp     w27, w0
    b.ge    ssaa_blit
    mov     w28, #0                 // cx
ssaa_red_col:
    ldr     w0, [sp, #96]
    cmp     w28, w0
    b.ge    ssaa_red_next
    // somas em registos temporarios via pilha 56..71 livres?
    // frame: 0-63 regs, 64-79 x27/x28+livre, 80 tick,84 n,
    // 88 lru, 96/100/104 canvas/ss, 112 x30. Usar x9-x15.
    mov     w9, #0                  // soma R premult
    mov     w10, #0                 // soma G
    mov     w11, #0                 // soma B
    mov     w12, #0                 // soma alpha
    ldr     w13, [sp, #104]         // SS
    mul     w14, w27, w13           // hi y base
    mul     w15, w28, w13           // hi x base
    mov     w0, #0                  // sy
ssaa_red_sy:
    cmp     w0, w13
    b.ge    ssaa_red_store
    mov     w1, #0                  // sx
ssaa_red_sx:
    cmp     w1, w13
    b.ge    ssaa_red_sy_next
    add     w2, w14, w0
    mov     w3, #SSAA_HI_PITCH
    mul     w2, w2, w3
    add     w3, w15, w1
    add     w2, w2, w3, lsl #2      // offset bytes
    adrp    x3, ssaa_buf_black
    add     x3, x3, :lo12:ssaa_buf_black
    ldr     w4, [x3, x2]            // Cb (premultiplicado)
    adrp    x3, ssaa_buf_white
    add     x3, x3, :lo12:ssaa_buf_white
    ldr     w5, [x3, x2]            // Cw
    lsr     w6, w4, #16
    and     w6, w6, #255
    add     w9, w9, w6
    lsr     w6, w5, #16
    and     w6, w6, #255
    lsr     w7, w4, #16
    and     w7, w7, #255
    sub     w6, w6, w7              // diff R
    mov     w7, #255
    sub     w7, w7, w6
    add     w12, w12, w7            // alpha (canal R; os tres
                                    // canais dao o mesmo a menos
                                    // de arredondamento)
    lsr     w6, w4, #8
    and     w6, w6, #255
    add     w10, w10, w6
    and     w6, w4, #255
    add     w11, w11, w6
    add     w1, w1, #1
    b       ssaa_red_sx
ssaa_red_sy_next:
    add     w0, w0, #1
    b       ssaa_red_sy
ssaa_red_store:
    ldr     w13, [sp, #84]          // n
    lsr     w14, w13, #1            // arredondamento
    add     w9, w9, w14
    udiv    w9, w9, w13
    add     w10, w10, w14
    udiv    w10, w10, w13
    add     w11, w11, w14
    udiv    w11, w11, w13
    add     w12, w12, w14
    udiv    w12, w12, w13
    cmp     w12, #255
    b.le    1f
    mov     w12, #255
1:  cmp     w9, w12
    csel    w9, w12, w9, gt
    cmp     w10, w12
    csel    w10, w12, w10, gt
    cmp     w11, w12
    csel    w11, w12, w11, gt
    lsl     w0, w12, #24
    lsl     w9, w9, #16
    orr     w0, w0, w9
    lsl     w10, w10, #8
    orr     w0, w0, w10
    orr     w0, w0, w11
    ldr     w1, [sp, #96]
    mul     w1, w27, w1
    add     w1, w1, w28
    add     x2, x26, #64
    str     w0, [x2, w1, uxtw #2]
    add     w28, w28, #1
    b       ssaa_red_col
ssaa_red_next:
    add     w27, w27, #1
    b       ssaa_red_row
ssaa_blit:
    // destino: (x-pad+offx, y-pad+offy), canvas w/h do slot
    ldr     w23, [x26, #48]
    ldr     w24, [x26, #52]
    ldr     w0, [x19]
    sub     w0, w0, w22
    adrp    x1, draw_off_x
    add     x1, x1, :lo12:draw_off_x
    ldr     w1, [x1]
    add     w20, w0, w1             // dx absoluto
    ldr     w0, [x19, #4]
    sub     w0, w0, w22
    adrp    x1, draw_off_y
    add     x1, x1, :lo12:draw_off_y
    ldr     w1, [x1]
    add     w21, w0, w1             // dy absoluto
    // limites
    mov     w27, #0                 // lim x0
    mov     w28, #0                 // lim y0
    str     wzr, [sp, #80]
    SCR_W     w0
    str     w0, [sp, #84]           // lim x1
    SCR_H     w0
    str     w0, [sp, #88]           // lim y1
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, clip_x0
    add     x0, x0, :lo12:clip_x0
    ldr     w27, [x0]
    adrp    x0, clip_y0
    add     x0, x0, :lo12:clip_y0
    ldr     w28, [x0]
    adrp    x0, clip_x1
    add     x0, x0, :lo12:clip_x1
    ldr     w0, [x0]
    str     w0, [sp, #84]
    adrp    x0, clip_y1
    add     x0, x0, :lo12:clip_y1
    ldr     w0, [x0]
    str     w0, [sp, #88]
1:  cmp     w27, #0
    csel    w27, wzr, w27, lt
    cmp     w28, #0
    csel    w28, wzr, w28, lt
    ldr     w0, [sp, #84]
    CMP_SCR_W     w0
    b.le    1f
    SCR_W     w0
    str     w0, [sp, #84]
1:  ldr     w0, [sp, #88]
    CMP_SCR_H     w0
    b.le    1f
    SCR_H     w0
    str     w0, [sp, #88]
1:  adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, ssaa_done
    str     x0, [sp, #96]           // fb (reutiliza area)
    adrp    x0, fb_pitch
    add     x0, x0, :lo12:fb_pitch
    ldr     w0, [x0]
    str     w0, [sp, #108]          // pitch (fb ocupa 96..103)
    mov     w25, #0                 // cy
ssaa_blit_row:
    cmp     w25, w24
    b.ge    ssaa_done
    add     w0, w21, w25            // y absoluto
    cmp     w0, w28
    b.lt    ssaa_blit_next
    ldr     w1, [sp, #88]
    cmp     w0, w1
    b.ge    ssaa_done
    mov     w1, #0                  // cx em w1? usar x9 loop
    mov     x9, #0                  // cx
ssaa_blit_col:
    cmp     x9, w23, uxtw
    b.ge    ssaa_blit_next
    add     w2, w20, w9             // x absoluto (w9 baixo)
    cmp     w2, w27
    b.lt    ssaa_blit_skip
    ldr     w3, [sp, #84]
    cmp     w2, w3
    b.ge    ssaa_blit_next
    mul     w3, w25, w23
    add     w3, w3, w9
    add     x4, x26, #64
    ldr     w4, [x4, w3, uxtw #2]   // ARGB premult
    lsr     w5, w4, #24             // alpha
    cbz     w5, ssaa_blit_skip
    ldr     x6, [sp, #96]
    ldr     w7, [sp, #108]
    add     w8, w21, w25
    mul     w8, w8, w7
    add     x6, x6, x8
    add     x6, x6, w2, uxtw #2     // ptr destino
    cmp     w5, #255
    b.ge    1f
    ldr     w7, [x6]                // fundo
    mov     w8, #255
    sub     w8, w8, w5              // 255-a
    // R: premult + bg*(255-a)/255
    lsr     w10, w4, #16
    and     w10, w10, #255
    lsr     w11, w7, #16
    and     w11, w11, #255
    mul     w11, w11, w8
    mov     w12, #257
    mul     w11, w11, w12
    lsr     w11, w11, #16
    add     w10, w10, w11
    cmp     w10, #255
    mov     w11, #255
    csel    w10, w11, w10, gt
    lsl     w10, w10, #16
    lsr     w11, w4, #8
    and     w11, w11, #255
    lsr     w12, w7, #8
    and     w12, w12, #255
    mul     w12, w12, w8
    mov     w13, #257
    mul     w12, w12, w13
    lsr     w12, w12, #16
    add     w11, w11, w12
    cmp     w11, #255
    mov     w12, #255
    csel    w11, w12, w11, gt
    lsl     w11, w11, #8
    orr     w10, w10, w11
    and     w11, w4, #255
    and     w12, w7, #255
    mul     w12, w12, w8
    mov     w13, #257
    mul     w12, w12, w13
    lsr     w12, w12, #16
    add     w11, w11, w12
    cmp     w11, #255
    mov     w12, #255
    csel    w11, w12, w11, gt
    orr     w4, w10, w11
    b       2f
1:  and     w4, w4, #0xFFFFFF
2:  str     w4, [x6]
ssaa_blit_skip:
    add     x9, x9, #1
    b       ssaa_blit_col
ssaa_blit_next:
    add     w25, w25, #1
    b       ssaa_blit_row
ssaa_done:
    ldr     x30, [sp, #112]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #128
    ret

// ssaa_invalidate_all: limpa a cache (ex.: tema/cores mudam)
ssaa_invalidate_all:
    adrp    x0, ssaa_cache
    add     x0, x0, :lo12:ssaa_cache
    mov     w1, #0
1:  cmp     w1, #SSAA_SLOTS
    b.ge    2f
    movz    w2, #128
    movk    w2, #1, lsl #16
    mul     w2, w1, w2
    str     wzr, [x0, x2]
    add     w1, w1, #1
    b       1b
2:  ret


// ============================================================
// Sistema de botoes unico (desenhado por codigo).
//
// draw_button2: w0=x w1=y w2=w w3=h x4=rotulo (0=sem texto)
//               w5=estilo w6=estado w7=icone (-1=nenhum)
//   Estilos: 0 primario (petroleo)  1 secundario (papel)
//            2 destrutivo (coral)   3 destaque (ambar)
//            4 fantasma escuro (sobre fundo escuro)
//            5 fantasma claro (sobre fundo claro)
//   Estados: 0 normal 1 hover 2 pressionado 3 desativado
//            4 automatico (hover/pressionado pelo cursor e
//              mouse_is_down; e o recomendado)
//            +8 = selecionado (anel ambar), combinavel.
//   Icones: 0 pasta 1 lixo 2 duplicar 3 atualizar
//           4 restaurar/seta-cima 5 fechar/X 6 play 7 pausa
//           8 anterior 9 seguinte 10 parar 11 mais 12 menos
//           13 certo 14 enviar 15 editar 16 guardar
//           17 chevron-esq 18 chevron-dir 19 pesquisar
//           20 baixar 21 enviar-ficheiro 22 nota musical
//           23 imagem 24 email 25 ajustes (sliders)
//           26 volume- 27 volume+ 28 tela cheia 29 rodar
//           30 apresentacao 31 cinza 32 frame 33 juntar
//           34 cadeado 35 estrela 36 casa 37 globo
//           38 historico 39 livro (Navegador, v0.13)
//   Tamanhos consistentes: altura 36 (padrao), 30/26
//   (compacto), >=48 (grande, fonte titulo); raio squircle
//   ~30% da altura (max 16), gradiente subtil com dither,
//   brilho superior em rampa, sombra leve, borda de 1px,
//   icone+texto centrados como grupo. Hover clareia e
//   levanta a sombra; pressionado escurece e desce 1px;
//   desativado fica cinzento sem sombra. Geometria/hit-test
//   sao sempre o retangulo w0..w3 (o visual nunca o excede
//   alem da sombra). Respeita draw_off/clip.
// Compatibilidade (assinaturas antigas, visual novo):
//   draw_button:   w0=x w1=y w2=w w3=h x4=rotulo
//   draw_button_c: w0=x w1=y w2=w w3=h x4=rotulo w5=face
//                  w6=brilho w7=cor texto w8=escala (1/2)
// Hover real: cada botao desenhado regista o retangulo;
// gui_move chama btn_hover_update e redesenha quando o
// botao sob o cursor muda.
// ============================================================
.equ BTN_PRIMARY, 0
.equ BTN_SECONDARY, 1
.equ BTN_DESTRUCTIVE, 2
.equ BTN_ACCENT, 3
.equ BTN_GHOST_DARK, 4
.equ BTN_GHOST_LIGHT, 5
.equ BTN_NORMAL, 0
.equ BTN_HOVER, 1
.equ BTN_PRESSED, 2
.equ BTN_DISABLED, 3
.equ BTN_AUTO, 4
.equ BTN_SELECTED, 8

// btn_register: w0=x w1=y w2=w w3=h (coords de desenho)
btn_register:
    adrp    x4, btn_reg_n
    add     x4, x4, :lo12:btn_reg_n
    ldr     w5, [x4]
    cmp     w5, #128
    b.ge    9f
    adrp    x6, draw_off_x
    add     x6, x6, :lo12:draw_off_x
    ldr     w6, [x6]
    add     w0, w0, w6
    adrp    x6, draw_off_y
    add     x6, x6, :lo12:draw_off_y
    ldr     w6, [x6]
    add     w1, w1, w6
    adrp    x6, btn_reg
    add     x6, x6, :lo12:btn_reg
    add     x6, x6, w5, uxtw #4
    str     w0, [x6]
    str     w1, [x6, #4]
    str     w2, [x6, #8]
    str     w3, [x6, #12]
    add     w5, w5, #1
    str     w5, [x4]
9:  ret

btn_registry_clear:
    adrp    x0, btn_reg_n
    add     x0, x0, :lo12:btn_reg_n
    str     wzr, [x0]
    ret

// btn_hover_update: -> w0=1 se o botao sob o cursor mudou
btn_hover_update:
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    adrp    x2, btn_reg
    add     x2, x2, :lo12:btn_reg
    adrp    x3, btn_reg_n
    add     x3, x3, :lo12:btn_reg_n
    ldr     w3, [x3]
    mov     w4, #0                  // i
    mov     w5, #0                  // assinatura
1:  cmp     w4, w3
    b.ge    2f
    add     x6, x2, w4, uxtw #4
    ldr     w7, [x6]
    cmp     w0, w7
    b.lt    3f
    ldr     w8, [x6, #8]
    add     w7, w7, w8
    cmp     w0, w7
    b.ge    3f
    ldr     w7, [x6, #4]
    cmp     w1, w7
    b.lt    3f
    ldr     w8, [x6, #12]
    add     w7, w7, w8
    cmp     w1, w7
    b.ge    3f
    add     w5, w4, #1
    b       2f
3:  add     w4, w4, #1
    b       1b
2:  adrp    x0, btn_hover_sig
    add     x0, x0, :lo12:btn_hover_sig
    ldr     w1, [x0]
    cmp     w1, w5
    b.eq    9f
    str     w5, [x0]
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// btn_auto_state: w0=x w1=y w2=w w3=h -> w0=estado 0/1/2
btn_auto_state:
    adrp    x4, draw_off_x
    add     x4, x4, :lo12:draw_off_x
    ldr     w4, [x4]
    add     w0, w0, w4
    adrp    x4, draw_off_y
    add     x4, x4, :lo12:draw_off_y
    ldr     w4, [x4]
    add     w1, w1, w4
    adrp    x4, mouse_x
    add     x4, x4, :lo12:mouse_x
    ldr     w4, [x4]
    cmp     w4, w0
    b.lt    9f
    add     w5, w0, w2
    cmp     w4, w5
    b.ge    9f
    adrp    x4, mouse_y
    add     x4, x4, :lo12:mouse_y
    ldr     w4, [x4]
    cmp     w4, w1
    b.lt    9f
    add     w5, w1, w3
    cmp     w4, w5
    b.ge    9f
    adrp    x4, mouse_is_down
    add     x4, x4, :lo12:mouse_is_down
    ldr     w4, [x4]
    cbz     w4, 1f
    mov     w0, #BTN_PRESSED
    ret
1:  mov     w0, #BTN_HOVER
    ret
9:  mov     w0, #BTN_NORMAL
    ret

// btn_draw_icon: w0=cx w1=cy w2=cor w3=icone (caixa 18x18)
btn_draw_icon:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    cmp     w22, #0
    b.lt    bi_done
    cmp     w22, #0
    b.eq    bi_folder
    cmp     w22, #1
    b.eq    bi_trash
    cmp     w22, #2
    b.eq    bi_dup
    cmp     w22, #3
    b.eq    bi_refresh
    cmp     w22, #4
    b.eq    bi_up
    cmp     w22, #5
    b.eq    bi_close
    cmp     w22, #6
    b.eq    bi_play
    cmp     w22, #7
    b.eq    bi_pause
    cmp     w22, #8
    b.eq    bi_prev
    cmp     w22, #9
    b.eq    bi_next
    cmp     w22, #10
    b.eq    bi_stop
    cmp     w22, #11
    b.eq    bi_plus
    cmp     w22, #12
    b.eq    bi_minus
    cmp     w22, #13
    b.eq    bi_check
    cmp     w22, #14
    b.eq    bi_send
    cmp     w22, #15
    b.eq    bi_edit
    cmp     w22, #16
    b.eq    bi_save
    cmp     w22, #17
    b.eq    bi_chev_l
    cmp     w22, #18
    b.eq    bi_chev_r
    cmp     w22, #19
    b.eq    bi_search
    cmp     w22, #20
    b.eq    bi_download
    cmp     w22, #21
    b.eq    bi_upload
    cmp     w22, #22
    b.eq    bi_music
    cmp     w22, #23
    b.eq    bi_image
    cmp     w22, #24
    b.eq    bi_mail
    cmp     w22, #25
    b.eq    bi_sliders
    cmp     w22, #26
    b.eq    bi_vol_down
    cmp     w22, #27
    b.eq    bi_vol_up
    cmp     w22, #28
    b.eq    bi_fullscreen
    cmp     w22, #29
    b.eq    bi_rotate
    cmp     w22, #30
    b.eq    bi_slideshow
    cmp     w22, #31
    b.eq    bi_grayscale
    cmp     w22, #32
    b.eq    bi_frame
    cmp     w22, #33
    b.eq    bi_join
    cmp     w22, #34
    b.eq    bi_lock
    cmp     w22, #35
    b.eq    bi_star
    cmp     w22, #36
    b.eq    bi_home
    cmp     w22, #37
    b.eq    bi_globe
    cmp     w22, #38
    b.eq    bi_history
    cmp     w22, #39
    b.eq    bi_book
    b       bi_done
bi_folder:
    sub     w0, w19, #8
    sub     w1, w20, #6
    mov     w2, #8
    mov     w3, #4
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    sub     w0, w19, #8
    sub     w1, w20, #3
    mov     w2, #16
    mov     w3, #10
    mov     w4, #3
    mov     w5, w21
    bl      fill_squircle_rect
    b       bi_done
bi_trash:
    sub     w0, w19, #7
    sub     w1, w20, #7
    mov     w2, #14
    mov     w3, #3
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #2
    sub     w1, w20, #9
    mov     w2, #4
    mov     w3, #2
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #5
    sub     w1, w20, #3
    mov     w2, #10
    mov     w3, #11
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    b       bi_done
bi_dup:
    sub     w0, w19, #7
    sub     w1, w20, #8
    mov     w2, #11
    mov     w3, #13
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    sub     w0, w19, #3
    sub     w1, w20, #4
    mov     w2, #11
    mov     w3, #13
    mov     w4, #2
    movz    w5, #35642
    movk    w5, #232, lsl #16
    bl      fill_squircle_rect
    b       bi_done
bi_refresh:
    // arco octogonal + ponta de seta
    sub     w0, w19, #6
    sub     w1, w20, #3
    sub     w2, w19, #3
    sub     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #3
    sub     w1, w20, #7
    add     w2, w19, #4
    sub     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #4
    sub     w1, w20, #7
    add     w2, w19, #7
    sub     w3, w20, #3
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #7
    sub     w1, w20, #3
    add     w2, w19, #7
    add     w3, w20, #4
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #7
    add     w1, w20, #4
    add     w2, w19, #3
    add     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #3
    add     w1, w20, #7
    sub     w2, w19, #4
    add     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #4
    add     w1, w20, #7
    sub     w2, w19, #7
    add     w3, w20, #3
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #2
    sub     w1, w20, #9
    mov     w2, #5
    mov     w3, #6
    mov     w4, w21
    bl      fill_tri_right
    b       bi_done
bi_up:
    mov     w0, w19
    sub     w1, w20, #8
    mov     w2, #6
    mov     w3, #9
    mov     w4, w21
    bl      fill_tri_up
    sub     w0, w19, #2
    add     w1, w20, #1
    mov     w2, #4
    mov     w3, #7
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_close:
    sub     w0, w19, #6
    sub     w1, w20, #6
    add     w2, w19, #6
    add     w3, w20, #6
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #6
    sub     w1, w20, #6
    sub     w2, w19, #6
    add     w3, w20, #6
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_play:
    sub     w0, w19, #5
    mov     w1, w20
    mov     w2, #7
    mov     w3, #12
    mov     w4, w21
    bl      fill_tri_right
    b       bi_done
bi_pause:
    sub     w0, w19, #6
    sub     w1, w20, #7
    mov     w2, #4
    mov     w3, #14
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    add     w0, w19, #2
    sub     w1, w20, #7
    mov     w2, #4
    mov     w3, #14
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    b       bi_done
bi_prev:
    sub     w0, w19, #8
    sub     w1, w20, #7
    mov     w2, #3
    mov     w3, #14
    mov     w4, w21
    bl      fill_rect
    add     w0, w19, #7
    mov     w1, w20
    mov     w2, #7
    mov     w3, #12
    mov     w4, w21
    // triangulo para a esquerda: ponta em cx-4
    sub     w0, w19, #4
    bl      fill_tri_left
    b       bi_done
bi_next:
    add     w0, w19, #5
    sub     w1, w20, #7
    mov     w2, #3
    mov     w3, #14
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #7
    mov     w1, w20
    mov     w2, #7
    mov     w3, #12
    mov     w4, w21
    bl      fill_tri_right
    b       bi_done
bi_stop:
    sub     w0, w19, #6
    sub     w1, w20, #6
    mov     w2, #12
    mov     w3, #12
    mov     w4, #3
    mov     w5, w21
    bl      fill_squircle_rect
    b       bi_done
bi_plus:
    sub     w0, w19, #7
    sub     w1, w20, #2
    mov     w2, #14
    mov     w3, #4
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #2
    sub     w1, w20, #7
    mov     w2, #4
    mov     w3, #14
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_minus:
    sub     w0, w19, #7
    sub     w1, w20, #2
    mov     w2, #14
    mov     w3, #4
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_check:
    sub     w0, w19, #7
    mov     w1, w20
    sub     w2, w19, #2
    add     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #2
    add     w1, w20, #5
    add     w2, w19, #7
    sub     w3, w20, #6
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_send:
    sub     w0, w19, #8
    mov     w1, w20
    mov     w2, #8
    mov     w3, #15
    mov     w4, w21
    bl      fill_tri_right
    b       bi_done
bi_edit:
    sub     w0, w19, #6
    add     w1, w20, #6
    add     w2, w19, #5
    sub     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #3
    add     w1, w20, #8
    add     w2, w19, #8
    sub     w3, w20, #4
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    add     w1, w20, #8
    mov     w2, #6
    mov     w3, #2
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_save:
    sub     w0, w19, #7
    sub     w1, w20, #8
    mov     w2, #14
    mov     w3, #16
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    sub     w0, w19, #4
    sub     w1, w20, #8
    mov     w2, #8
    mov     w3, #6
    movz    w4, #65535
    movk    w4, #255, lsl #16
    mov     w5, #120
    bl      blend_rect
    b       bi_done
bi_chev_l:
    add     w0, w19, #4
    sub     w1, w20, #7
    sub     w2, w19, #4
    mov     w3, w20
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #4
    mov     w1, w20
    add     w2, w19, #4
    add     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_chev_r:
    sub     w0, w19, #4
    sub     w1, w20, #7
    add     w2, w19, #4
    mov     w3, w20
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #4
    mov     w1, w20
    sub     w2, w19, #4
    add     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_search:
    // aro de pontos (sem precisar da cor interior) + cabo
    sub     w0, w19, #2
    sub     w1, w20, #8
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    add     w0, w19, #3
    sub     w1, w20, #6
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    add     w0, w19, #4
    sub     w1, w20, #2
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    add     w0, w19, #3
    add     w1, w20, #3
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    sub     w0, w19, #2
    add     w1, w20, #4
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    sub     w0, w19, #7
    add     w1, w20, #3
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    sub     w0, w19, #8
    sub     w1, w20, #2
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    sub     w0, w19, #7
    sub     w1, w20, #6
    mov     w2, #2
    mov     w3, w21
    bl      fill_circle
    add     w0, w19, #3
    add     w1, w20, #3
    add     w2, w19, #8
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_download:
    mov     w0, w19
    add     w1, w20, #6
    mov     w2, #6
    mov     w3, #9
    mov     w4, w21
    bl      fill_tri_down
    sub     w0, w19, #2
    sub     w1, w20, #8
    mov     w2, #4
    mov     w3, #7
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #8
    add     w1, w20, #8
    mov     w2, #16
    mov     w3, #2
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_upload:
    mov     w0, w19
    sub     w1, w20, #8
    mov     w2, #6
    mov     w3, #9
    mov     w4, w21
    bl      fill_tri_up
    sub     w0, w19, #2
    sub     w1, w20, #1
    mov     w2, #4
    mov     w3, #7
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #8
    add     w1, w20, #8
    mov     w2, #16
    mov     w3, #2
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_music:
    add     w0, w19, #3
    sub     w1, w20, #8
    mov     w2, #3
    mov     w3, #13
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #2
    add     w1, w20, #5
    mov     w2, #6
    mov     w3, w21
    bl      fill_circle
    add     w0, w19, #3
    sub     w1, w20, #8
    mov     w2, #8
    mov     w3, #4
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    b       bi_done
bi_image:
    sub     w0, w19, #8
    sub     w1, w20, #7
    mov     w2, #16
    mov     w3, #14
    mov     w4, #3
    mov     w5, w21
    bl      fill_squircle_rect
    add     w0, w19, #4
    sub     w1, w20, #3
    mov     w2, #3
    movz    w3, #45916
    movk    w3, #255, lsl #16
    bl      fill_circle
    sub     w0, w19, #2
    add     w1, w20, #1
    mov     w2, #6
    mov     w3, #6
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_up
    b       bi_done
bi_mail:
    sub     w0, w19, #8
    sub     w1, w20, #6
    mov     w2, #16
    mov     w3, #12
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    sub     w0, w19, #7
    sub     w1, w20, #5
    mov     w2, w19
    add     w3, w20, #2
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      draw_line
    add     w0, w19, #7
    sub     w1, w20, #5
    mov     w2, w19
    add     w3, w20, #2
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      draw_line
    b       bi_done
bi_sliders:
    sub     w0, w19, #8
    sub     w1, w20, #6
    add     w2, w19, #8
    sub     w3, w20, #6
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    mov     w1, w20
    add     w2, w19, #8
    mov     w3, w20
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    add     w1, w20, #6
    add     w2, w19, #8
    add     w3, w20, #6
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #3
    sub     w1, w20, #6
    mov     w2, #4
    mov     w3, w21
    bl      fill_circle
    sub     w0, w19, #4
    mov     w1, w20
    mov     w2, #4
    mov     w3, w21
    bl      fill_circle
    add     w0, w19, #5
    add     w1, w20, #6
    mov     w2, #4
    mov     w3, w21
    bl      fill_circle
bi_vol_down:
    // alto-falante simples + sinal de menos ao lado
    sub     w0, w19, #9
    sub     w1, w20, #3
    mov     w2, #4
    mov     w3, #6
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #6
    mov     w1, w20
    mov     w2, #7
    mov     w3, #6
    mov     w4, w21
    bl      fill_tri_left
    add     w0, w19, #2
    sub     w1, w20, #1
    mov     w2, #7
    mov     w3, #3
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_vol_up:
    // alto-falante simples + sinal de mais ao lado
    sub     w0, w19, #9
    sub     w1, w20, #3
    mov     w2, #4
    mov     w3, #6
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #6
    mov     w1, w20
    mov     w2, #7
    mov     w3, #6
    mov     w4, w21
    bl      fill_tri_left
    add     w0, w19, #2
    sub     w1, w20, #1
    mov     w2, #7
    mov     w3, #3
    mov     w4, w21
    bl      fill_rect
    add     w0, w19, #4
    sub     w1, w20, #4
    mov     w2, #3
    mov     w3, #9
    mov     w4, w21
    bl      fill_rect
    b       bi_done
bi_fullscreen:
    // quatro cantos
    sub     w0, w19, #8
    sub     w1, w20, #8
    add     w2, w19, #8
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    add     w1, w20, #8
    add     w2, w19, #8
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    sub     w1, w20, #8
    sub     w2, w19, #8
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #8
    sub     w1, w20, #8
    add     w2, w19, #8
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #3
    sub     w1, w20, #3
    mov     w2, #6
    mov     w3, #6
    mov     w4, w21
    bl      fill_tri_right
    b       bi_done
bi_rotate:
    // arco + ponta (como atualizar, seta maior)
    sub     w0, w19, #7
    sub     w1, w20, #4
    sub     w2, w19, #4
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #4
    sub     w1, w20, #8
    add     w2, w19, #5
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #5
    sub     w1, w20, #8
    add     w2, w19, #8
    sub     w3, w20, #4
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #8
    sub     w1, w20, #4
    add     w2, w19, #8
    add     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #8
    add     w1, w20, #5
    add     w2, w19, #4
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #4
    add     w1, w20, #8
    sub     w2, w19, #5
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #5
    add     w1, w20, #8
    sub     w2, w19, #8
    add     w3, w20, #4
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #3
    sub     w1, w20, #10
    mov     w2, #6
    mov     w3, #7
    mov     w4, w21
    bl      fill_tri_right
    b       bi_done
bi_slideshow:
    // ecra + play
    sub     w0, w19, #9
    sub     w1, w20, #7
    mov     w2, #18
    mov     w3, #14
    mov     w4, #3
    mov     w5, w21
    bl      fill_squircle_rect
    sub     w0, w19, #3
    mov     w1, w20
    mov     w2, #7
    mov     w3, #10
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_right
    b       bi_done
bi_grayscale:
    // circulo metade cheia
    mov     w0, w19
    mov     w1, w20
    mov     w2, #8
    mov     w3, w21
    bl      fill_circle
    mov     w0, w19
    sub     w1, w20, #8
    mov     w2, #8
    mov     w3, #16
    movz    w4, #65535
    movk    w4, #255, lsl #16
    mov     w5, #110
    bl      blend_rect
    b       bi_done
bi_frame:
    // moldura de frame + ponto central
    sub     w0, w19, #9
    sub     w1, w20, #7
    mov     w2, #18
    mov     w3, #3
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #9
    add     w1, w20, #4
    mov     w2, #18
    mov     w3, #3
    mov     w4, w21
    bl      fill_rect
    sub     w0, w19, #9
    sub     w1, w20, #7
    mov     w2, #3
    mov     w3, #14
    mov     w4, w21
    bl      fill_rect
    add     w0, w19, #6
    sub     w1, w20, #7
    mov     w2, #3
    mov     w3, #14
    mov     w4, w21
    bl      fill_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, #3
    mov     w3, w21
    bl      fill_circle
    b       bi_done
bi_join:
    // dois blocos ligados
    sub     w0, w19, #9
    sub     w1, w20, #7
    mov     w2, #10
    mov     w3, #10
    mov     w4, #3
    mov     w5, w21
    bl      fill_squircle_rect
    sub     w0, w19, #1
    sub     w1, w20, #3
    mov     w2, #10
    mov     w3, #10
    mov     w4, #3
    movz    w5, #35642
    movk    w5, #232, lsl #16
    bl      fill_squircle_rect
    b       bi_done
bi_lock:        // cadeado: arco + corpo + buraco
    sub     w0, w19, #4
    sub     w1, w20, #1
    sub     w2, w19, #4
    sub     w3, w20, #6
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #4
    sub     w1, w20, #6
    sub     w2, w19, #2
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #2
    sub     w1, w20, #8
    add     w2, w19, #2
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #2
    sub     w1, w20, #8
    add     w2, w19, #4
    sub     w3, w20, #6
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #4
    sub     w1, w20, #6
    add     w2, w19, #4
    sub     w3, w20, #1
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #7
    sub     w1, w20, #1
    mov     w2, #14
    mov     w3, #9
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    mov     w0, w19
    add     w1, w20, #3
    mov     w2, #2
    movz    x3, #0xEDE3
    movk    x3, #0x00F2, lsl #16
    bl      fill_circle
    b       bi_done
bi_star:        // estrela de favorito (contorno)
    mov     w0, w19
    sub     w1, w20, #8
    sub     w2, w19, #2
    sub     w3, w20, #3
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #2
    sub     w1, w20, #3
    sub     w2, w19, #8
    sub     w3, w20, #3
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    sub     w1, w20, #3
    sub     w2, w19, #4
    add     w3, w20, #1
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #4
    add     w1, w20, #1
    sub     w2, w19, #6
    add     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #6
    add     w1, w20, #7
    mov     w2, w19
    add     w3, w20, #3
    mov     w4, w21
    bl      draw_line
    mov     w0, w19
    add     w1, w20, #3
    add     w2, w19, #6
    add     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #6
    add     w1, w20, #7
    add     w2, w19, #4
    add     w3, w20, #1
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #4
    add     w1, w20, #1
    add     w2, w19, #8
    sub     w3, w20, #3
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #8
    sub     w1, w20, #3
    add     w2, w19, #2
    sub     w3, w20, #3
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #2
    sub     w1, w20, #3
    mov     w2, w19
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_home:        // casa (pagina inicial)
    mov     w0, w19
    sub     w1, w20, #8
    mov     w2, #8
    mov     w3, #7
    mov     w4, w21
    bl      fill_tri_up
    sub     w0, w19, #6
    sub     w1, w20, #2
    mov     w2, #12
    mov     w3, #10
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    sub     w0, w19, #2
    add     w1, w20, #3
    mov     w2, #4
    mov     w3, #5
    movz    x4, #0xEDE3
    movk    x4, #0x00F2, lsl #16
    bl      fill_rect
    b       bi_done
bi_globe:       // globo: circulo + meridiano + paralelos
    sub     w0, w19, #5
    sub     w1, w20, #8
    add     w2, w19, #5
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #5
    sub     w1, w20, #8
    add     w2, w19, #8
    sub     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #8
    sub     w1, w20, #5
    add     w2, w19, #8
    add     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #8
    add     w1, w20, #5
    add     w2, w19, #5
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #5
    add     w1, w20, #8
    sub     w2, w19, #5
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #5
    add     w1, w20, #8
    sub     w2, w19, #8
    add     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    add     w1, w20, #5
    sub     w2, w19, #8
    sub     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    sub     w1, w20, #5
    sub     w2, w19, #5
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    mov     w0, w19
    sub     w1, w20, #8
    mov     w2, w19
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    mov     w1, w20
    add     w2, w19, #8
    mov     w3, w20
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #6
    sub     w1, w20, #4
    add     w2, w19, #6
    sub     w3, w20, #4
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #6
    add     w1, w20, #4
    add     w2, w19, #6
    add     w3, w20, #4
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_history:     // relogio com seta (historico)
    sub     w0, w19, #2
    sub     w1, w20, #8
    add     w2, w19, #5
    sub     w3, w20, #7
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #5
    sub     w1, w20, #7
    add     w2, w19, #8
    sub     w3, w20, #2
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #8
    sub     w1, w20, #2
    add     w2, w19, #7
    add     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #7
    add     w1, w20, #5
    add     w2, w19, #1
    add     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    add     w0, w19, #1
    add     w1, w20, #8
    sub     w2, w19, #6
    add     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #6
    add     w1, w20, #5
    sub     w2, w19, #8
    sub     w3, w20, #2
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    sub     w1, w20, #2
    sub     w2, w19, #8
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    sub     w0, w19, #8
    sub     w1, w20, #8
    sub     w2, w19, #2
    sub     w3, w20, #8
    mov     w4, w21
    bl      draw_line
    mov     w0, w19
    mov     w1, w20
    mov     w2, w19
    sub     w3, w20, #5
    mov     w4, w21
    bl      draw_line
    mov     w0, w19
    mov     w1, w20
    add     w2, w19, #4
    add     w3, w20, #2
    mov     w4, w21
    bl      draw_line
    b       bi_done
bi_book:        // livro (favoritos)
    sub     w0, w19, #7
    sub     w1, w20, #8
    mov     w2, #14
    mov     w3, #16
    mov     w4, #2
    mov     w5, w21
    bl      fill_squircle_rect
    mov     w0, w19
    sub     w1, w20, #8
    mov     w2, w19
    add     w3, w20, #8
    movz    x4, #0xEDE3
    movk    x4, #0x00F2, lsl #16
    bl      draw_line
    b       bi_done
bi_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// btn_render: x0=descritor (ver draw_button2/draw_button_c)
//   +0 x +4 y +8 w +12 h +16 rotulo +24 topo +28 fundo
//   +32 texto +36 icone +40 estado +44 estilo +48 fonte
//   (-1 auto, 0/1/2) +52 custom (1=cores dadas)
btn_render:
    stp     x19, x20, [sp, #-144]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #96]
    mov     x19, x0
    // clip de entrada guardado e reposto em btn_done: a face
    // (SSAA) e o rotulo nao podem deixar clip residual nem
    // pisar os registos guardados do chamador
    adrp    x1, clip_on
    add     x1, x1, :lo12:clip_on
    ldr     w1, [x1]
    str     w1, [sp, #112]
    adrp    x1, clip_x0
    add     x1, x1, :lo12:clip_x0
    ldr     w1, [x1]
    str     w1, [sp, #116]
    adrp    x1, clip_y0
    add     x1, x1, :lo12:clip_y0
    ldr     w1, [x1]
    str     w1, [sp, #120]
    adrp    x1, clip_x1
    add     x1, x1, :lo12:clip_x1
    ldr     w1, [x1]
    str     w1, [sp, #124]
    adrp    x1, clip_y1
    add     x1, x1, :lo12:clip_y1
    ldr     w1, [x1]
    str     w1, [sp, #128]
    ldr     w20, [x19]              // x
    ldr     w21, [x19, #4]          // y
    ldr     w22, [x19, #8]          // w
    ldr     w23, [x19, #12]         // h
    cmp     w22, #8
    b.lt    btn_done
    cmp     w23, #8
    b.lt    btn_done
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, w23
    bl      btn_register
    ldr     w24, [x19, #40]         // estado
    and     w25, w24, #8            // selecionado
    and     w24, w24, #7
    cmp     w24, #BTN_AUTO
    b.ne    1f
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, w23
    bl      btn_auto_state
    mov     w24, w0
1:  str     w24, [sp, #80]          // estado resolvido
    str     w25, [sp, #84]          // selecionado
    // cores base por estilo (se nao custom)
    ldr     w0, [x19, #52]
    cbnz    w0, btn_colors_done
    ldr     w26, [x19, #44]         // estilo
    cmp     w26, #BTN_SECONDARY
    b.eq    2f
    cmp     w26, #BTN_DESTRUCTIVE
    b.eq    3f
    cmp     w26, #BTN_ACCENT
    b.eq    4f
    cmp     w26, #BTN_GHOST_DARK
    b.eq    5f
    cmp     w26, #BTN_GHOST_LIGHT
    b.eq    6f
    // primario
    movz    w0, #43460
    movk    w0, #63, lsl #16
    str     w0, [x19, #24]
    movz    w0, #28810
    movk    w0, #23, lsl #16
    str     w0, [x19, #28]
    movz    w0, #65535
    movk    w0, #255, lsl #16
    str     w0, [x19, #32]
    b       btn_colors_done
2:  movz    w0, #65535
    movk    w0, #255, lsl #16
    str     w0, [x19, #24]
    movz    w0, #57294
    movk    w0, #231, lsl #16
    str     w0, [x19, #28]
    movz    w0, #12859
    movk    w0, #23, lsl #16
    str     w0, [x19, #32]
    b       btn_colors_done
3:  movz    w0, #31332
    movk    w0, #232, lsl #16
    str     w0, [x19, #24]
    movz    w0, #15915
    movk    w0, #201, lsl #16
    str     w0, [x19, #28]
    movz    w0, #65535
    movk    w0, #255, lsl #16
    str     w0, [x19, #32]
    b       btn_colors_done
4:  movz    w0, #50780
    movk    w0, #255, lsl #16
    str     w0, [x19, #24]
    movz    w0, #35642
    movk    w0, #232, lsl #16
    str     w0, [x19, #28]
    movz    w0, #9224
    movk    w0, #58, lsl #16
    str     w0, [x19, #32]
    b       btn_colors_done
5:  movz    w0, #65535
    movk    w0, #255, lsl #16
    str     w0, [x19, #24]
    str     w0, [x19, #28]
    str     w0, [x19, #32]
    b       btn_colors_done
6:  movz    w0, #12859
    movk    w0, #23, lsl #16
    str     w0, [x19, #24]
    str     w0, [x19, #28]
    str     w0, [x19, #32]
btn_colors_done:
    // ajustar por estado
    ldr     w24, [sp, #80]
    cmp     w24, #BTN_HOVER
    b.eq    1f
    cmp     w24, #BTN_PRESSED
    b.eq    2f
    cmp     w24, #BTN_DISABLED
    b.eq    3f
    b       4f
1:  ldr     w0, [x19, #24]
    mov     w1, #26
    bl      col_lighten
    str     w0, [x19, #24]
    ldr     w0, [x19, #28]
    mov     w1, #18
    bl      col_lighten
    str     w0, [x19, #28]
    b       4f
2:  ldr     w0, [x19, #24]
    mov     w1, #30
    bl      col_darken
    str     w0, [x19, #24]
    ldr     w0, [x19, #28]
    mov     w1, #36
    bl      col_darken
    str     w0, [x19, #28]
    b       4f
3:  ldr     w0, [x19, #24]
    movz    w1, #51384
    movk    w1, #207, lsl #16
    mov     w2, #170
    bl      col_mix
    str     w0, [x19, #24]
    ldr     w0, [x19, #28]
    movz    w1, #45732
    movk    w1, #185, lsl #16
    mov     w2, #170
    bl      col_mix
    str     w0, [x19, #28]
    movz    w0, #35470
    movk    w0, #122, lsl #16
    str     w0, [x19, #32]
4:  // raio squircle ~30% da altura, 6..16
    mov     w0, #30
    mul     w0, w23, w0
    mov     w1, #100
    udiv    w26, w0, w1
    cmp     w26, #6
    b.ge    1f
    mov     w26, #6
1:  cmp     w26, #16
    b.le    1f
    mov     w26, #16
1:  str     w26, [sp, #88]          // raio
    // deslocamento pressionado
    mov     w27, #0
    ldr     w24, [sp, #80]
    cmp     w24, #BTN_PRESSED
    b.ne    1f
    mov     w27, #1
1:  str     w27, [sp, #92]          // dy
    // anel de selecionado
    ldr     w0, [sp, #84]
    cbz     w0, 1f
    sub     w0, w20, #2
    add     w1, w21, w27
    sub     w1, w1, #2
    add     w2, w22, #4
    add     w3, w23, #4
    add     w4, w26, #2
    movz    w5, #35642
    movk    w5, #232, lsl #16
    bl      fill_squircle_rect
1:  // sombra leve
    ldr     w24, [sp, #80]
    cmp     w24, #BTN_DISABLED
    b.eq    btn_face
    ldr     w0, [x19, #44]
    cmp     w0, #BTN_GHOST_DARK
    b.eq    btn_face
    cmp     w0, #BTN_GHOST_LIGHT
    b.eq    btn_face
    mov     w0, w20
    add     w1, w21, w27
    add     w1, w1, #3
    cmp     w24, #BTN_HOVER
    b.ne    1f
    add     w1, w1, #1
1:  cmp     w24, #BTN_PRESSED
    b.ne    1f
    sub     w1, w1, #2
1:  mov     w2, w22
    mov     w3, w23
    mov     w4, w26
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #36
    cmp     w24, #BTN_HOVER
    b.ne    1f
    mov     w6, #44
1:  cmp     w24, #BTN_PRESSED
    b.ne    1f
    mov     w6, #22
1:  bl      blend_squircle_rect
btn_face:
    ldr     w0, [x19, #44]
    cmp     w0, #BTN_GHOST_DARK
    b.eq    btn_ghost
    cmp     w0, #BTN_GHOST_LIGHT
    b.eq    btn_ghost
    // borda (fundo escurecido) + face gradiente inset 1
    ldr     w0, [x19, #28]
    mov     w1, #70
    bl      col_darken
    mov     w28, w0
    mov     w0, w20
    add     w1, w21, w27
    mov     w2, w22
    mov     w3, w23
    mov     w4, w26
    mov     w5, w28
    bl      fill_squircle_rect
    add     w0, w20, #1
    add     w1, w21, w27
    add     w1, w1, #1
    sub     w2, w22, #2
    sub     w3, w23, #2
    sub     w4, w26, #1
    ldr     w5, [x19, #24]
    ldr     w6, [x19, #28]
    bl      gradient_squircle_rect
    // brilho superior em rampa (sem banda dura)
    mov     w28, #0                 // i
1:  cmp     w28, #6
    b.ge    2f
    lsr     w0, w23, #1
    mul     w0, w28, w0
    mov     w1, #6
    udiv    w24, w0, w1             // dy da faixa
    mov     w0, #54
    mov     w1, #9
    mul     w1, w28, w1
    sub     w25, w0, w1             // alpha 54..9
    add     w0, w24, #2
    mov     w1, w26
    mov     w2, #1
    bl      shape_inset_fp
    lsr     w0, w0, #8
    add     w0, w0, #2              // inset
    add     w1, w21, w27
    add     w1, w1, w24
    add     w1, w1, #2              // y da faixa
    sub     w2, w22, w0
    sub     w2, w2, w0              // largura
    add     w0, w20, w0             // x
    lsr     w3, w23, #1
    mov     w4, #6
    udiv    w3, w3, w4
    add     w3, w3, #1              // altura da faixa
    movz    w4, #65535
    movk    w4, #255, lsl #16
    mov     w5, w25
    bl      blend_rect
    add     w28, w28, #1
    b       1b
2:  b       btn_label
btn_ghost:
    // fundo translucido + borda translucida
    ldr     w24, [sp, #80]
    mov     w28, #26
    cmp     w24, #BTN_HOVER
    b.ne    1f
    mov     w28, #46
1:  cmp     w24, #BTN_PRESSED
    b.ne    1f
    mov     w28, #62
1:  cmp     w24, #BTN_DISABLED
    b.ne    1f
    mov     w28, #14
1:  mov     w0, w20
    add     w1, w21, w27
    mov     w2, w22
    mov     w3, w23
    mov     w4, w26
    ldr     w5, [x19, #24]
    mov     w6, #90
    bl      blend_squircle_rect
    add     w0, w20, #1
    add     w1, w21, w27
    add     w1, w1, #1
    sub     w2, w22, #2
    sub     w3, w23, #2
    sub     w4, w26, #1
    ldr     w5, [x19, #24]
    mov     w6, w28
    bl      blend_squircle_rect
btn_label:
    // fonte: auto por altura ou forcada
    ldr     w24, [x19, #48]
    cmp     w24, #0
    b.ge    1f
    mov     w24, #1
    cmp     w23, #48
    b.lt    2f
    mov     w24, #2
    b       1f
2:  cmp     w23, #24
    b.gt    1f
    mov     w24, #0
1:  // largura do rotulo; se nao couber com respiro (8+8),
    // encolher a fonte ate caber (nunca transbordar)
btn_label_fit:
    str     w24, [sp, #80]          // fonte (reutiliza)
    ldr     x0, [x19, #16]
    cbz     x0, 1f
    mov     w1, w24
    bl      text_width_p
    b       2f
1:  mov     w0, #0
2:  mov     w25, w0                 // largura texto
    ldr     w26, [x19, #36]         // icone (descritor +36)
    mov     w28, w25
    cmp     w26, #0
    b.lt    3f
    add     w28, w28, #18
    cbz     w25, 3f
    add     w28, w28, #7
3:  sub     w0, w22, #16            // largura util
    cmp     w28, w0
    b.le    btn_label_ok
    cbz     w24, btn_label_ok       // fonte minima: recorta
    sub     w24, w24, #1
    b       btn_label_fit
btn_label_ok:
    sub     w0, w22, w28
    asr     w0, w0, #1
    cmp     w0, #8
    b.ge    1f
    mov     w0, #8                  // respiro minimo a esquerda
1:  add     w27, w20, w0            // x do grupo (w27 livre)
    ldr     w0, [sp, #92]
    add     w0, w0, w21
    lsr     w1, w23, #1
    add     w28, w0, w1             // cy
    cmp     w26, #0
    b.lt    1f
    add     w0, w27, #9
    mov     w1, w28
    ldr     w2, [x19, #32]
    mov     w3, w26
    bl      btn_draw_icon
    add     w27, w27, #18
    cbz     w25, btn_done
    add     w27, w27, #7
1:  cbz     w25, btn_done
    // y do texto centrado pela altura da fonte
    ldr     w24, [sp, #80]
    mov     w1, #18
    cmp     w24, #2
    b.ne    2f
    mov     w1, #25
    b       3f
2:  cmp     w24, #0
    b.ne    3f
    mov     w1, #15
3:  sub     w1, w23, w1
    asr     w1, w1, #1
    add     w1, w1, w21
    ldr     w0, [sp, #92]
    add     w1, w1, w0
    // recortar o rotulo ao interior do botao (respiro 8),
    // intersectando com o clip atual e repondo-o no fim
    str     w1, [sp, #132]          // y do texto
    add     w0, w20, #8
    adrp    x1, draw_off_x
    add     x1, x1, :lo12:draw_off_x         // clip e absoluto; botao
    ldr     w1, [x1]                // pode ser relativo (.pia)
    add     w0, w0, w1
    ldr     w1, [sp, #116]
    cmp     w0, w1
    b.ge    1f
    mov     w0, w1
1:  mov     w1, w21
    adrp    x2, draw_off_y
    add     x2, x2, :lo12:draw_off_y
    ldr     w2, [x2]
    add     w1, w1, w2
    ldr     w2, [sp, #120]
    cmp     w1, w2
    b.ge    1f
    mov     w1, w2
1:  add     w2, w20, w22
    sub     w2, w2, #8
    adrp    x3, draw_off_x
    add     x3, x3, :lo12:draw_off_x
    ldr     w3, [x3]
    add     w2, w2, w3
    ldr     w3, [sp, #124]
    cmp     w2, w3
    b.le    1f
    mov     w2, w3
1:  add     w3, w21, w23
    adrp    x4, draw_off_y
    add     x4, x4, :lo12:draw_off_y
    ldr     w4, [x4]
    add     w3, w3, w4
    ldr     w4, [sp, #128]
    cmp     w3, w4
    b.le    1f
    mov     w3, w4
1:  bl      clip_set
    mov     w0, w27
    ldr     w1, [sp, #132]
    ldr     x2, [x19, #16]
    ldr     w3, [x19, #32]
    mov     w4, w24
    bl      draw_text_p
btn_done:
    // repor clip de entrada (rectangulo + ligado/desligado)
    ldr     w0, [sp, #116]
    adrp    x1, clip_x0
    add     x1, x1, :lo12:clip_x0
    str     w0, [x1]
    ldr     w0, [sp, #120]
    adrp    x1, clip_y0
    add     x1, x1, :lo12:clip_y0
    str     w0, [x1]
    ldr     w0, [sp, #124]
    adrp    x1, clip_x1
    add     x1, x1, :lo12:clip_x1
    str     w0, [x1]
    ldr     w0, [sp, #128]
    adrp    x1, clip_y1
    add     x1, x1, :lo12:clip_y1
    str     w0, [x1]
    ldr     w0, [sp, #112]
    adrp    x1, clip_on
    add     x1, x1, :lo12:clip_on
    str     w0, [x1]
    ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #144
    ret

// draw_button2: ver cabecalho da seccao
draw_button2:
    sub     sp, sp, #80
    str     w0, [sp]
    str     w1, [sp, #4]
    str     w2, [sp, #8]
    str     w3, [sp, #12]
    str     x4, [sp, #16]
    str     wzr, [sp, #24]
    str     wzr, [sp, #28]
    str     wzr, [sp, #32]
    str     w7, [sp, #36]
    str     w6, [sp, #40]
    str     w5, [sp, #44]
    mov     w0, #-1
    str     w0, [sp, #48]
    str     wzr, [sp, #52]
    mov     x0, sp
    stp     x29, x30, [sp, #-16]!
    bl      btn_render
    ldp     x29, x30, [sp], #16
    add     sp, sp, #80
    ret

// draw_button: compatibilidade (secundario, automatico)
draw_button:
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    b       draw_button2

// draw_button_c: compatibilidade com cores personalizadas
draw_button_c:
    sub     sp, sp, #80
    str     w0, [sp]
    str     w1, [sp, #4]
    str     w2, [sp, #8]
    str     w3, [sp, #12]
    str     x4, [sp, #16]
    str     w6, [sp, #24]           // topo = brilho
    str     w5, [sp, #28]           // fundo = face
    str     w7, [sp, #32]
    mov     w0, #-1
    str     w0, [sp, #36]
    mov     w0, #BTN_AUTO
    str     w0, [sp, #40]
    mov     w0, #BTN_PRIMARY
    str     w0, [sp, #44]
    // escala antiga 1=corpo 2=titulo
    cmp     w8, #2
    b.ge    1f
    mov     w0, #1
    b       2f
1:  mov     w0, #2
2:  str     w0, [sp, #48]
    mov     w0, #1
    str     w0, [sp, #52]
    mov     x0, sp
    stp     x29, x30, [sp, #-16]!
    bl      btn_render
    ldp     x29, x30, [sp], #16
    add     sp, sp, #80
    ret


// draw_text_xy: w0=x w1=y x2=string w3=cor w4=fundo (escala 1, 8x16)

// ============================================================
// Tipografia moderna (v0.6.2): DejaVu Sans proporcional com
// anti-aliasing (font_prop.inc, gerado por tools/make_font.py;
// licenca em licences/DejaVu-LICENSE.txt). Tamanhos:
// 0=pequeno 12px, 1=corpo 15px, 2=titulo 21px Bold.
// ASCII + Latin-1 (acentos). A fonte bitmap 8x16 fica so
// para terminal/editor (draw_text_mono_*).
// ============================================================
// Interruptor (toggle) em pilula, SSAA com cache:
// ============================================================
// Integracao .pia (v0.7): hooks registados pelo carregador
// pia.S (pia_init_hooks no arranque). Ponteiros em BSS:
//   pia_install_hook    x0=caminho .pia -> w0=0 ok
//   pia_uninstall_hook  x0=caminho instalado -> w0=0 ok
//   pia_info_hook       x0=caminho x1=buf_nome x2=buf_versao
//                       -> w0=0 ok (dialogo de instalacao)
//   pia_app_count_hook  -> w0=n apps instaladas (gaveta/dock)
//   pia_app_open_hook   w0=indice -> so carrega (pia.S); a
//                       janela e criada pelo gestor (apps.S:
//                       pia_wm_open_index/by_name, slot 21)
// Apps instaladas usam a janela do gestor (titulo/icone/
// sombra/arrastar/redimensionar/Alt+Tab/dock), aparecem na
// gaveta depois das do sistema e usam os widgets do sistema:
// draw_button2, draw_switch_pill, draw_slider.
// ============================================================
// draw_slider: w0=x w1=y w2=largura w3=frac 0..256 w4=hover
// Trilho em pilula, preenchimento ambar, manípulo circular
// com sombra/brilho (AA analitico das primitivas squircle).
draw_slider:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    cmp     w3, #0
    b.ge    1f
    mov     w3, #0
1:  cmp     w3, #256
    b.le    1f
    mov     w3, #256
1:  mov     w22, w3
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #34
    bl      btn_register
    // trilho
    mov     w0, w19
    add     w1, w20, #12
    mov     w2, w21
    mov     w3, #10
    mov     w4, #5
    movz    w5, #57054
    movk    w5, #216, lsl #16
    movz    w6, #50889
    movk    w6, #185, lsl #16
    bl      gradient_rounded_rect
    // preenchimento
    sub     w0, w21, #20
    mul     w0, w0, w22
    lsr     w0, w0, #8
    add     w0, w0, #10
    str     w0, [sp, #40]           // largura cheia
    mov     w2, w0
    mov     w0, w19
    add     w1, w20, #12
    mov     w3, #10
    mov     w4, #5
    movz    w5, #45916
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_rounded_rect
    // manipulo
    ldr     w0, [sp, #40]
    add     w0, w19, w0
    sub     w0, w0, #2
    add     w1, w20, #19
    mov     w2, #13
    movz    w3, #7206
    movk    w3, #4, lsl #16
    bl      fill_circle
    ldr     w0, [sp, #40]
    add     w0, w19, w0
    sub     w0, w0, #2
    add     w1, w20, #17
    mov     w2, #13
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    ldr     w0, [sp, #40]
    add     w0, w19, w0
    sub     w0, w0, #6
    add     w1, w20, #12
    mov     w2, #5
    movz    w3, #62194
    movk    w3, #242, lsl #16
    bl      fill_circle
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// draw_switch_pill: w0=x w1=y w2=frac 0..256 (0 desligado,
//   256 ligado; valores intermédios = transicao) w3=hover
// Trilho 52x30 totalmente arredondado (raio = metade da
// altura = 15), botao circular branco com sombra suave e
// brilho, cores interpoladas desligado (cinzento) -> ligado
// (verde). Renderizado a 4x via ssaa_draw e guardado em
// cache por (frac,hover): a transicao anima frac em passos
// e cada passo e um blit da cache, sem serrilha.
// ============================================================
draw_switch_pill:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  cmp     w2, #256
    b.le    1f
    mov     w2, #256
1:  // quantizar frac em passos de 16 (17 posicoes em cache)
    add     w2, w2, #8
    and     w2, w2, #~15
    cmp     w2, #256
    b.le    1f
    mov     w2, #256
1:  orr     w2, w2, w3, lsl #9      // arg = frac | hover<<9
    sub     sp, sp, #64
    str     w19, [sp]
    str     w20, [sp, #4]
    mov     w0, #52
    str     w0, [sp, #8]
    mov     w0, #30
    str     w0, [sp, #12]
    adrp    x0, switch_pill_cb
    add     x0, x0, :lo12:switch_pill_cb
    str     x0, [sp, #16]
    str     w2, [sp, #24]
    str     wzr, [sp, #28]
    str     wzr, [sp, #32]
    str     wzr, [sp, #36]
    mov     w0, #4
    str     w0, [sp, #40]
    mov     x0, sp
    bl      ssaa_draw
    add     sp, sp, #64
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// switch_pill_cb: w0=arg(frac|hover<<9) w1=escala*256
//                 w2=origem hi-res
switch_pill_cb:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    and     w19, w0, #511           // frac 0..256
    lsr     w20, w0, #9             // hover
    lsr     w21, w1, #8             // SS
    mov     w22, w2                 // origem
    // cores do trilho interpoladas
    movz    w0, #54488
    movk    w0, #201, lsl #16
    movz    w1, #42088
    movk    w1, #53, lsl #16
    mov     w2, w19
    cmp     w2, #255
    b.le    1f
    mov     w2, #255
1:  bl      col_mix
    mov     w23, w0                 // topo
    movz    w0, #45236
    movk    w0, #159, lsl #16
    movz    w1, #31311
    movk    w1, #30, lsl #16
    mov     w2, w19
    cmp     w2, #255
    b.le    1f
    mov     w2, #255
1:  bl      col_mix
    mov     w24, w0                 // fundo
    // anel de hover atras do trilho
    cbz     w20, 1f
    sub     w0, w22, w21, lsl #1
    sub     w1, w22, w21, lsl #1
    mov     w2, #56
    mul     w2, w2, w21
    mov     w3, #34
    mul     w3, w3, w21
    mov     w4, #17
    mul     w4, w4, w21
    movz    w5, #45916
    movk    w5, #255, lsl #16
    mov     w6, #80
    bl      blend_squircle_rect
1:  // sombra suave do trilho
    mov     w0, w22
    add     w1, w22, w21, lsl #1
    mov     w2, #52
    mul     w2, w2, w21
    mov     w3, #30
    mul     w3, w3, w21
    mov     w4, #15
    mul     w4, w4, w21
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #36
    bl      blend_squircle_rect
    // trilho pilula: raio = metade da altura
    mov     w0, w22
    mov     w1, w22
    mov     w2, #52
    mul     w2, w2, w21
    mov     w3, #30
    mul     w3, w3, w21
    mov     w4, #15
    mul     w4, w4, w21
    mov     w5, w23
    mov     w6, w24
    bl      gradient_rounded_rect
    // botao circular: cx = 15 + 22*frac/256
    mov     w0, #22
    mul     w0, w0, w19
    lsr     w0, w0, #8
    add     w0, w0, #15
    mul     w25, w0, w21
    add     w25, w25, w22           // cx hi-res
    mov     w0, #15
    mul     w26, w0, w21
    add     w26, w26, w22           // cy hi-res
    // sombra do botao
    mov     w0, w25
    add     w1, w26, w21, lsl #1
    mov     w2, #12
    mul     w2, w2, w21
    movz    w3, #7206
    movk    w3, #4, lsl #16
    bl      fill_circle
    // botao branco
    mov     w0, w25
    mov     w1, w26
    mov     w2, #12
    mul     w2, w2, w21
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    // brilho do botao
    sub     w0, w25, w21, lsl #2
    sub     w1, w26, w21, lsl #2
    sub     w1, w1, w21
    mov     w2, #5
    mul     w2, w2, w21
    movz    w3, #62194
    movk    w3, #242, lsl #16
    bl      fill_circle
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ============================================================
// font_p_tables: w0=tamanho -> x0=adv x1=off x2=bmp w3=altura
font_p_tables:
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    adrp    x0, font_p0_adv
    add     x0, x0, :lo12:font_p0_adv
    adrp    x1, font_p0_off
    add     x1, x1, :lo12:font_p0_off
    adrp    x2, font_p0_bmp
    add     x2, x2, :lo12:font_p0_bmp
    adrp    x3, font_p0_h
    add     x3, x3, :lo12:font_p0_h
    ldr     w3, [x3]
    ret
1:  adrp    x0, font_p1_adv
    add     x0, x0, :lo12:font_p1_adv
    adrp    x1, font_p1_off
    add     x1, x1, :lo12:font_p1_off
    adrp    x2, font_p1_bmp
    add     x2, x2, :lo12:font_p1_bmp
    adrp    x3, font_p1_h
    add     x3, x3, :lo12:font_p1_h
    ldr     w3, [x3]
    ret
2:  adrp    x0, font_p2_adv
    add     x0, x0, :lo12:font_p2_adv
    adrp    x1, font_p2_off
    add     x1, x1, :lo12:font_p2_off
    adrp    x2, font_p2_bmp
    add     x2, x2, :lo12:font_p2_bmp
    adrp    x3, font_p2_h
    add     x3, x3, :lo12:font_p2_h
    ldr     w3, [x3]
    ret

// font_p_index: w0=byte -> w0=indice ou -1
font_p_index:
    cmp     w0, #32
    b.lt    9f
    cmp     w0, #126
    b.gt    1f
    sub     w0, w0, #32
    ret
1:  cmp     w0, #160
    b.lt    9f
    sub     w0, w0, #65             // 160->95
    ret
9:  mov     w0, #-1
    ret


// utf8_next_index: x0=ptr -> w0=indice na fonte ou -1,
// x1=bytes consumidos (0 se NUL). Aceita ASCII, Latin-1 cru
// (strings internas com escapes) e UTF-8 de 2 bytes para
// U+00A0..U+00FF (acentos pt-BR); sequencias maiores sao
// saltadas sem desenhar.
utf8_next_index:
    ldrb    w2, [x0]
    cbz     w2, 9f
    cmp     w2, #0xC2
    b.lt    8f                     // ASCII ou Latin-1 cru
    cmp     w2, #0xE0
    b.ge    5f                     // 3+ bytes ou Latin-1 cru
    ldrb    w3, [x0, #1]
    and     w4, w3, #0xC0
    cmp     w4, #0x80
    b.ne    8f                     // nao e continuacao: Latin-1
    and     w2, w2, #0x1F
    lsl     w2, w2, #6
    and     w3, w3, #0x3F
    orr     w0, w2, w3             // codepoint 128..2047
    mov     x1, #2
    cmp     w0, #160
    b.lt    7f
    cmp     w0, #255
    b.gt    7f
    sub     w0, w0, #65
    ret
5:  cmp     w2, #0xF0
    b.ge    8f                     // Latin-1 cru (ex. \360)
    ldrb    w3, [x0, #1]
    and     w4, w3, #0xC0
    cmp     w4, #0x80
    b.ne    8f
    ldrb    w3, [x0, #2]
    and     w4, w3, #0xC0
    cmp     w4, #0x80
    b.ne    8f
    mov     x1, #3                 // UTF-8 3 bytes: saltar
7:  mov     w0, #-1
    ret
8:  mov     x1, #1
    mov     w0, w2
    b       font_p_index
9:  mov     w0, #-1
    mov     x1, #0
    ret

// text_width_p: x0=str w1=tamanho (0/1/2) -> w0=largura px
// v0.8: mede na fonte da interface (fonts.S, familia/tamanho
// das Configuracoes); o legado proporcional fica de reserva.
text_width_p:
    cmp     w1, #0
    b.eq    font_width_ui_small
    cmp     w1, #2
    b.ge    font_width_ui_title
    b       font_width_ui_body
text_width_p_legado:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w0, w1
    bl      font_p_tables
    mov     x20, x0                 // adv
    mov     w21, #0                 // total
1:  ldrb    w0, [x19]
    cbz     w0, 9f
    mov     x0, x19
    bl      utf8_next_index
    add     x19, x19, x1
    cmp     w0, #0
    b.lt    1b
    ldrb    w0, [x20, x0]
    add     w21, w21, w0
    b       1b
9:  mov     w0, w21
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// text_width: x0=str -> w0 largura no corpo (15px)
text_width:
    mov     w1, #1
    b       text_width_p

// draw_text_p: w0=x w1=y x2=str w3=cor w4=tamanho (0/1/2)
// y = topo da caixa de ascendente. v0.8: desenha na fonte
// da interface (fonts.S); legado proporcional de reserva.
draw_text_p:
    cmp     w4, #0
    b.eq    font_draw_ui_small
    cmp     w4, #2
    b.ge    font_draw_ui_title
    b       font_draw_ui_body
draw_text_p_legado:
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
    mov     w0, w4
    bl      font_p_tables
    mov     x23, x0                 // adv
    mov     x24, x1                 // off
    mov     x25, x2                 // bmp
    mov     w26, w3                 // altura
dtp_char:
    ldrb    w0, [x21]
    cbz     w0, dtp_done
    mov     x0, x21
    bl      utf8_next_index
    add     x21, x21, x1
    cmp     w0, #0
    b.lt    dtp_char
    mov     w27, w0                 // indice
    ldrb    w28, [x23, x27]         // avanco/largura
    ldr     w0, [x24, x27, lsl #2]
    add     x0, x25, w0, uxtw
    str     x0, [sp, #80]           // ptr bitmap do glifo
    str     wzr, [sp, #88]          // gy
dtp_row:
    ldr     w0, [sp, #88]
    cmp     w0, w26
    b.ge    dtp_next
    mov     w1, #0                  // gx
    str     w1, [sp, #92]
dtp_col:
    ldr     w1, [sp, #92]
    cmp     w1, w28
    b.ge    dtp_row_next
    ldr     w0, [sp, #88]
    mul     w0, w0, w28
    add     w0, w0, w1              // indice do pixel
    lsr     w2, w0, #1
    ldr     x3, [sp, #80]
    ldrb    w2, [x3, x2]
    tst     w0, #1
    b.ne    1f
    lsr     w2, w2, #4
    b       2f
1:  and     w2, w2, #15
2:  cbz     w2, dtp_skip
    lsl     w3, w2, #4
    orr     w3, w3, w2              // alfa 0..255 (n*17)
    add     w0, w19, w1
    adrp    x4, draw_off_x
    add     x4, x4, :lo12:draw_off_x
    ldr     w4, [x4]
    add     w0, w0, w4
    cmp     w0, #0
    b.lt    dtp_skip
    CMP_SCR_W     w0
    b.ge    dtp_skip
    ldr     w1, [sp, #88]
    add     w1, w20, w1
    adrp    x4, draw_off_y
    add     x4, x4, :lo12:draw_off_y
    ldr     w4, [x4]
    add     w1, w1, w4
    cmp     w1, #0
    b.lt    dtp_skip
    CMP_SCR_H     w1
    b.ge    dtp_skip
    adrp    x4, clip_on
    add     x4, x4, :lo12:clip_on
    ldr     w4, [x4]
    cbz     w4, 3f
    adrp    x4, clip_x0
    add     x4, x4, :lo12:clip_x0
    ldr     w4, [x4]
    cmp     w0, w4
    b.lt    dtp_skip
    adrp    x4, clip_x1
    add     x4, x4, :lo12:clip_x1
    ldr     w4, [x4]
    cmp     w0, w4
    b.ge    dtp_skip
    adrp    x4, clip_y0
    add     x4, x4, :lo12:clip_y0
    ldr     w4, [x4]
    cmp     w1, w4
    b.lt    dtp_skip
    adrp    x4, clip_y1
    add     x4, x4, :lo12:clip_y1
    ldr     w4, [x4]
    cmp     w1, w4
    b.ge    dtp_skip
3:  adrp    x4, fb_ptr
    add     x4, x4, :lo12:fb_ptr
    ldr     x4, [x4]
    cbz     x4, dtp_skip
    adrp    x5, fb_pitch
    add     x5, x5, :lo12:fb_pitch
    ldr     w5, [x5]
    mul     w6, w1, w5
    add     x4, x4, x6
    add     x4, x4, w0, uxtw #2
    ldr     w5, [x4]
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
dtp_skip:
    ldr     w1, [sp, #92]
    add     w1, w1, #1
    str     w1, [sp, #92]
    b       dtp_col
dtp_row_next:
    ldr     w0, [sp, #88]
    add     w0, w0, #1
    str     w0, [sp, #88]
    b       dtp_row
dtp_next:
    add     w19, w19, w28
    b       dtp_char
dtp_done:
    ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// draw_text_t: corpo proporcional 15px (transparente)
draw_text_t:
    mov     w4, #1
    b       draw_text_p
draw_text_small:
    mov     w4, #0
    b       draw_text_p
draw_text_title:
    mov     w4, #2
    b       draw_text_p
// draw_text_s: compatibilidade - escala 1=corpo, 2=titulo
draw_text_s:
    cmp     w4, #2
    b.ge    draw_text_title
    b       draw_text_t
draw_char_t:
    sub     sp, sp, #16
    strb    w2, [sp]
    strb    wzr, [sp, #1]
    mov     x2, sp
    stp     x29, x30, [sp, #-16]!
    bl      draw_text_t
    ldp     x29, x30, [sp], #16
    add     sp, sp, #16
    ret
// draw_text_xy: w0=x w1=y x2=str w3=cor w4=fundo (corpo)
draw_text_xy:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    mov     w23, w4
    mov     x0, x21
    bl      text_width
    mov     w2, w0
    mov     w0, w19
    mov     w1, w20
    mov     w3, #18
    mov     w4, w23
    bl      fill_rect
    mov     w0, w19
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    bl      draw_text_t
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

draw_text_mono_xy:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // x
    mov     w20, w1                 // y
    adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    ldr     w0, [x0]
    add     w19, w19, w0
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    ldr     w0, [x0]
    add     w20, w20, w0
    mov     x21, x2                 // str
    mov     w22, w3                 // cor
    mov     w23, w4                 // fundo
draw_text_loop:
    ldrb    w24, [x21], #1
    cbz     w24, draw_text_done
    cmp     w24, #32
    b.lt    draw_text_loop
    cmp     w24, #126
    b.gt    draw_text_loop
    sub     w0, w24, #32
    adrp    x25, font_data
    add     x25, x25, :lo12:font_data
    add     x25, x25, x0, lsl #4
    mov     w26, #0                 // gy
draw_glyph_row:
    cmp     w26, #16
    b.ge    draw_glyph_done
    ldrb    w0, [x25, x26]
    mov     w1, #0                  // gx
draw_glyph_col:
    cmp     w1, #8
    b.ge    draw_glyph_next
    mov     w2, #7
    sub     w2, w2, w1
    lsr     w3, w0, w2
    and     w3, w3, #1
    cbz     w3, 1f
    mov     w4, w22
    b       2f
1:  mov     w4, w23
2:  // endereco do pixel (com recorte ecra+clip)
    add     w7, w19, w1
    cmp     w7, #0
    b.lt    3f
    CMP_SCR_W     w7
    b.ge    3f
    add     w7, w20, w26
    cmp     w7, #0
    b.lt    3f
    CMP_SCR_H     w7
    b.ge    3f
    adrp    x5, clip_on
    add     x5, x5, :lo12:clip_on
    ldr     w5, [x5]
    cbz     w5, 4f
    add     w7, w19, w1
    adrp    x5, clip_x0
    add     x5, x5, :lo12:clip_x0
    ldr     w5, [x5]
    cmp     w7, w5
    b.lt    3f
    adrp    x5, clip_x1
    add     x5, x5, :lo12:clip_x1
    ldr     w5, [x5]
    cmp     w7, w5
    b.ge    3f
    add     w7, w20, w26
    adrp    x5, clip_y0
    add     x5, x5, :lo12:clip_y0
    ldr     w5, [x5]
    cmp     w7, w5
    b.lt    3f
    adrp    x5, clip_y1
    add     x5, x5, :lo12:clip_y1
    ldr     w5, [x5]
    cmp     w7, w5
    b.ge    3f
4:  adrp    x5, fb_ptr
    add     x5, x5, :lo12:fb_ptr
    ldr     x5, [x5]
    cbz     x5, draw_text_done
    adrp    x6, fb_pitch
    add     x6, x6, :lo12:fb_pitch
    ldr     w6, [x6]
    add     w7, w20, w26
    mul     w7, w7, w6
    add     x5, x5, x7
    add     w7, w19, w1
    add     x5, x5, w7, uxtw #2
    str     w4, [x5]
3:  add     w1, w1, #1
    b       draw_glyph_col
draw_glyph_next:
    add     w26, w26, #1
    b       draw_glyph_row
draw_glyph_done:
    add     w19, w19, #8
    b       draw_text_loop
draw_text_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// draw_text_mono_s: bitmap 8x16 escala 1/2 (terminal/editor)
// Transparente: so pinta os pixels do glifo (sobre gradientes).
draw_text_mono_s:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0                 // x
    mov     w20, w1                 // y
    mov     x21, x2                 // str
    mov     w22, w3                 // cor
    mov     w23, w4                 // escala
dts_loop:
    ldrb    w24, [x21], #1
    cbz     w24, dts_done
    cmp     w24, #32
    b.lt    dts_loop
    cmp     w24, #126
    b.gt    dts_loop
    sub     w0, w24, #32
    adrp    x25, font_data
    add     x25, x25, :lo12:font_data
    add     x25, x25, x0, lsl #4
    mov     w26, #0                 // gy
dts_row:
    cmp     w26, #16
    b.ge    dts_next_char
    ldrb    w27, [x25, x26]
    mov     w28, #0                 // gx
dts_col:
    cmp     w28, #8
    b.ge    dts_next_row
    mov     w0, #7
    sub     w0, w0, w28
    lsr     w1, w27, w0
    and     w1, w1, #1
    cbz     w1, dts_skip
    mul     w0, w28, w23
    add     w0, w19, w0
    mul     w1, w26, w23
    add     w1, w20, w1
    mov     w2, w23
    mov     w3, w23
    mov     w4, w22
    bl      fill_rect
dts_skip:
    add     w28, w28, #1
    b       dts_col
dts_next_row:
    add     w26, w26, #1
    b       dts_row
dts_next_char:
    lsl     w0, w23, #3
    add     w19, w19, w0
    b       dts_loop
dts_done:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// draw_text_mono: bitmap 8x16 (terminal/editor)
draw_text_mono:
    mov     w4, #1
    b       draw_text_mono_s
draw_char_mono:
    sub     sp, sp, #16
    strb    w2, [sp]
    strb    wzr, [sp, #1]
    mov     x2, sp
    stp     x29, x30, [sp, #-16]!
    bl      draw_text_mono
    ldp     x29, x30, [sp], #16
    add     sp, sp, #16
    ret

// draw_win_button: w0=cx w1=cy w2=0 min / 1 max-restaurar /
// 2 fechar, w3=cor base, w4=cor escura (aro/sombra).
// Circulo com gradiente aproximado (aro escuro, base, brilho
// superior translucido), simbolo branco AA, hover clareia,
// pressionado escurece, janela sem foco fica cinzenta.
// Hit-test continua 28x28 (registado p/ hover redesenhar).
draw_win_button:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    sub     w0, w19, #14
    sub     w1, w20, #14
    mov     w2, #28
    mov     w3, #28
    bl      btn_register
    sub     w0, w19, #14
    sub     w1, w20, #14
    mov     w2, #28
    mov     w3, #28
    bl      btn_auto_state
    mov     w24, w0                 // estado
    adrp    x0, win_focused
    add     x0, x0, :lo12:win_focused
    ldr     w25, [x0]
    cbnz    w25, 1f
    mov     w0, w22
    movz    w1, #45236
    movk    w1, #159, lsl #16
    mov     w2, #200
    bl      col_mix
    mov     w22, w0
    mov     w0, w23
    movz    w1, #37526
    movk    w1, #126, lsl #16
    mov     w2, #200
    bl      col_mix
    mov     w23, w0
    mov     w24, #0
1:  cmp     w24, #BTN_HOVER
    b.ne    1f
    mov     w0, w22
    mov     w1, #40
    bl      col_lighten
    mov     w22, w0
1:  cmp     w24, #BTN_PRESSED
    b.ne    1f
    mov     w0, w22
    mov     w1, #45
    bl      col_darken
    mov     w22, w0
1:  // sombra + aro + base + brilho
    mov     w0, w19
    add     w1, w20, #2
    mov     w2, #11
    movz    w3, #7206
    movk    w3, #4, lsl #16
    bl      fill_circle
    mov     w0, w19
    mov     w1, w20
    mov     w2, #11
    mov     w3, w23
    bl      fill_circle
    mov     w0, w19
    sub     w1, w20, #1
    mov     w2, #10
    mov     w3, w22
    bl      fill_circle
    sub     w0, w19, #6
    sub     w1, w20, #9
    mov     w2, #12
    mov     w3, #7
    mov     w4, #3
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #70
    bl      blend_squircle_rect
    // simbolo
    cmp     w21, #0
    b.eq    dwb_min
    cmp     w21, #2
    b.eq    dwb_close
    cmp     w21, #3
    b.eq    dwb_default
    adrp    x0, win_draw_max
    add     x0, x0, :lo12:win_draw_max
    ldr     w0, [x0]
    cbnz    w0, dwb_restore
    // maximizar: quadrado oco arredondado
    sub     w0, w19, #5
    sub     w1, w20, #5
    mov     w2, #10
    mov     w3, #10
    mov     w4, #2
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    sub     w0, w19, #3
    sub     w1, w20, #3
    mov     w2, #6
    mov     w3, #6
    mov     w4, #1
    mov     w5, w22
    bl      fill_squircle_rect
    b       dwb_done
dwb_restore:
    sub     w0, w19, #1
    sub     w1, w20, #6
    mov     w2, #7
    mov     w3, #7
    mov     w4, #2
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    sub     w0, w19, #6
    sub     w1, w20, #1
    mov     w2, #7
    mov     w3, #7
    mov     w4, #2
    mov     w5, w22
    bl      fill_squircle_rect
    sub     w0, w19, #6
    sub     w1, w20, #1
    mov     w2, #7
    mov     w3, #7
    mov     w4, #2
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    sub     w0, w19, #4
    add     w1, w20, #1
    mov     w2, #3
    mov     w3, #3
    mov     w5, w22
    bl      fill_rect
    b       dwb_done
dwb_default:                        // tamanho padrao: anel+ponto
    mov     w0, w19
    mov     w1, w20
    mov     w2, #6
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    mov     w0, w19
    mov     w1, w20
    mov     w2, #4
    mov     w3, w22
    bl      fill_circle
    mov     w0, w19
    mov     w1, w20
    mov     w2, #2
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    b       dwb_done
dwb_min:
    sub     w0, w19, #5
    add     w1, w20, #2
    mov     w2, #10
    mov     w3, #3
    mov     w4, #1
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    b       dwb_done
dwb_close:
    sub     w0, w19, #4
    sub     w1, w20, #4
    add     w2, w19, #4
    add     w3, w20, #4
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      draw_line
    add     w0, w19, #4
    sub     w1, w20, #4
    sub     w2, w19, #4
    add     w3, w20, #4
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      draw_line
dwb_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// draw_window: w0=x w1=y w2=w w3=h x4=titulo w5=cor titulo
//              w6=cor clara do titulo (gradiente claro -> w5)
// Moldura/corpo/titulo squircle suaves, sombra em camadas,
// botoes circulares com hover/pressionado/inativo.
draw_window:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     x23, x4
    mov     w24, w5
    mov     w25, w6
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    bl      soft_shadow_rounded
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    movz    w5, #11834
    movk    w5, #11, lsl #16
    bl      fill_squircle_rect
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w21, #2
    sub     w3, w22, #2
    mov     w4, #13
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #60899
    movk    w6, #242, lsl #16
    bl      gradient_squircle_rect
    // barra de titulo
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w21, #2
    mov     w3, #34
    mov     w4, #13
    mov     w5, w25
    mov     w6, w24
    bl      gradient_squircle_rect
    add     w0, w19, #1
    add     w1, w20, #27
    sub     w2, w21, #2
    mov     w3, #8
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_rect
    // brilho do titulo em rampa + separador ambar
    mov     w26, #0
1:  cmp     w26, #4
    b.ge    2f
    add     w0, w19, #10
    add     w1, w20, #2
    lsl     w2, w26, #2
    add     w1, w1, w2
    sub     w2, w21, #20
    mov     w3, #4
    movz    w4, #65535
    movk    w4, #255, lsl #16
    mov     w5, #36
    mov     w6, #9
    mul     w6, w26, w6
    sub     w5, w5, w6
    bl      blend_rect
    add     w26, w26, #1
    b       1b
2:  add     w0, w19, #1
    add     w1, w20, #27
    sub     w2, w21, #2
    mov     w3, #1
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
    // titulo (win_title_dx: deslocamento p/ icone .pia)
    add     w0, w19, #93
    adrp    x1, win_title_dx
    add     x1, x1, :lo12:win_title_dx
    ldr     w1, [x1]
    add     w0, w0, w1
    add     w1, w20, #6
    mov     x2, x23
    movz    w3, #11834
    movk    w3, #11, lsl #16
    mov     w4, #90
    // sombra do titulo via texto escuro deslocado (blend nao
    // se aplica a texto; cor escura translucida aproximada)
    movz    w3, #11834
    movk    w3, #11, lsl #16
    bl      draw_text_t
    add     w0, w19, #92
    adrp    x1, win_title_dx
    add     x1, x1, :lo12:win_title_dx
    ldr     w1, [x1]
    add     w0, w0, w1
    add     w1, w20, #5
    mov     x2, x23
    adrp    x3, win_focused
    add     x3, x3, :lo12:win_focused
    ldr     w3, [x3]
    cbz     w3, 1f
    movz    w3, #65535
    movk    w3, #255, lsl #16
    b       2f
1:  movz    w3, #58084
    movk    w3, #216, lsl #16
2:  bl      draw_text_t
    // botoes: esquerda min/padrao/max, direita fechar
    add     w27, w20, #14
    add     w0, w19, #18
    mov     w1, w27
    mov     w2, #0
    movz    w3, #35642
    movk    w3, #232, lsl #16
    movz    w4, #27166
    movk    w4, #185, lsl #16
    bl      draw_win_button
    add     w0, w19, #46
    mov     w1, w27
    mov     w2, #3
    movz    w3, #42172
    movk    w3, #53, lsl #16
    movz    w4, #28282
    movk    w4, #30, lsl #16
    bl      draw_win_button
    add     w0, w19, #74
    mov     w1, w27
    mov     w2, #1
    movz    w3, #31311
    movk    w3, #30, lsl #16
    movz    w4, #23098
    movk    w4, #20, lsl #16
    bl      draw_win_button
    add     w0, w19, w21
    sub     w0, w0, #18
    mov     w1, w27
    mov     w2, #2
    movz    w3, #20285
    movk    w3, #217, lsl #16
    movz    w4, #13348
    movk    w4, #169, lsl #16
    bl      draw_win_button
    // grip de redimensionar
    mov     w26, #0
1:  cmp     w26, #3
    b.ge    2f
    lsl     w0, w26, #2
    add     w0, w19, w0
    add     w0, w0, w21
    sub     w0, w0, #14
    add     w1, w20, w22
    sub     w1, w1, #4
    add     w2, w19, w21
    sub     w2, w2, #4
    lsl     w3, w26, #2
    add     w3, w20, w3
    add     w3, w3, w22
    sub     w3, w3, #14
    movz    w4, #45236
    movk    w4, #159, lsl #16
    bl      draw_line
    add     w26, w26, #1
    b       1b
2:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ============================================================
// Plano de fundo do desktop (v0.7)
//   wp_kind: 0 = padrao (gradiente do tema, como antes)
//            1 = fundo incluido (wp_builtin 0..3)
//            2 = imagem de arquivo do PiOSFS (wp_path)
// O fundo incluido/imagem e renderizado UMA vez para
// wp_cache (1024x768) e gui_draw_desktop so faz o blit da
// cache: dock/janelas por cima nao pagam a escala por frame.
// Imagem: fs_read_file -> md_decode_image (media.S, buffers
// md_file_buf/md_img_buf) -> escala "preencher" (cover, corte
// centrado) bilinear; em reducao media 4 amostras bilinear
// deslocadas de 1/4 do passo (anti-serrilha). Vinheta suave
// em cima/baixo vai cozida na cache (contraste do dock/marca).
// Persistencia em settings.cfg (settings.S): fundo=padrao |
// incluido:N | arquivo:/caminho. wp_set_* gravam via
// settings_save, exceto durante wp_restore (arranque); se o
// arquivo sumiu, wp_restore volta ao padrao sem crash.
// NOTA: descodificar usa os buffers da app Imagens; depois de
// aplicar um arquivo md_img_ok=0 (a app pede nova selecao em
// vez de mostrar a imagem errada). wp_set_current_image usa a
// imagem ja descodificada e nao a invalida.
// ============================================================
.equ WP_BUILTIN_N, 4

// wp_strcpy255: x0=dst x1=src (max 255 + NUL)
wp_strcpy255:
    mov     w2, #0
1:  cmp     w2, #255
    b.ge    2f
    ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    cbz     w3, 3f
    add     w2, w2, #1
    b       1b
2:  strb    wzr, [x0, #255]
3:  ret

wp_maybe_save:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, wp_restoring
    add     x0, x0, :lo12:wp_restoring
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #1
    adrp    x1, wp_last_save_ok
    add     x1, x1, :lo12:wp_last_save_ok
    str     w0, [x1]
    b       2f
1:  bl      settings_save           // w0=0 se gravou
    cmp     w0, #0
    cset    w0, eq
    adrp    x1, wp_last_save_ok
    add     x1, x1, :lo12:wp_last_save_ok
    str     w0, [x1]
2:  ldp     x29, x30, [sp], #16
    ret

// wp_mix: w0=p00 w1=p10 w2=p01 w3=p11 w4=fx w5=fy (0..256)
wp_mix:
    mov     w6, #0                  // resultado
    mov     w7, #16                 // shift do canal
1:  lsr     w8, w0, w7
    and     w8, w8, #255
    lsr     w9, w1, w7
    and     w9, w9, #255
    lsr     w10, w2, w7
    and     w10, w10, #255
    lsr     w11, w3, w7
    and     w11, w11, #255
    mov     w12, #256
    sub     w12, w12, w4
    mul     w8, w8, w12
    mul     w9, w9, w4
    add     w8, w8, w9              // topo * 256
    mul     w10, w10, w12
    mul     w11, w11, w4
    add     w10, w10, w11           // baixo * 256
    mov     w12, #256
    sub     w12, w12, w5
    mul     w8, w8, w12
    mul     w10, w10, w5
    add     w8, w8, w10
    lsr     w8, w8, #16
    lsl     w8, w8, w7
    orr     w6, w6, w8
    subs    w7, w7, #8
    b.ge    1b
    mov     w0, w6
    ret

// wp_clamp: w0=coord w1=max -> w0 em [0,max]
wp_clamp:
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
    ret
1:  cmp     w0, w1
    b.le    2f
    mov     w0, w1
2:  ret

// wp_px: w0=x w1=y (ja clampados) -> w0=cor de md_img_buf
wp_px:
    adrp    x2, md_img_w
    add     x2, x2, :lo12:md_img_w
    ldr     w2, [x2]
    mul     w1, w1, w2
    add     w1, w1, w0
    adrp    x2, md_img_buf
    add     x2, x2, :lo12:md_img_buf
    ldr     w0, [x2, w1, uxtw #2]
    ret

// wp_sample: w0=sx16 w1=sy16 (16.16) -> w0=cor bilinear
wp_sample:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    asr     w19, w0, #16            // x0
    lsr     w21, w0, #8
    and     w21, w21, #255          // fx
    asr     w20, w1, #16            // y0
    lsr     w22, w1, #8
    and     w22, w22, #255          // fy
    // p00
    mov     w0, w19
    adrp    x1, md_img_w
    add     x1, x1, :lo12:md_img_w
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    str     w0, [sp, #72]           // cx0
    mov     w0, w20
    adrp    x1, md_img_h
    add     x1, x1, :lo12:md_img_h
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    mov     w1, w0
    ldr     w0, [sp, #72]
    bl      wp_px
    mov     w23, w0                 // p00
    // p10
    add     w0, w19, #1
    adrp    x1, md_img_w
    add     x1, x1, :lo12:md_img_w
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    str     w0, [sp, #72]
    mov     w0, w20
    adrp    x1, md_img_h
    add     x1, x1, :lo12:md_img_h
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    mov     w1, w0
    ldr     w0, [sp, #72]
    bl      wp_px
    mov     w24, w0                 // p10
    // p01
    mov     w0, w19
    adrp    x1, md_img_w
    add     x1, x1, :lo12:md_img_w
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    str     w0, [sp, #72]
    add     w0, w20, #1
    adrp    x1, md_img_h
    add     x1, x1, :lo12:md_img_h
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    mov     w1, w0
    ldr     w0, [sp, #72]
    bl      wp_px
    mov     w25, w0                 // p01
    // p11
    add     w0, w19, #1
    adrp    x1, md_img_w
    add     x1, x1, :lo12:md_img_w
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    str     w0, [sp, #72]
    add     w0, w20, #1
    adrp    x1, md_img_h
    add     x1, x1, :lo12:md_img_h
    ldr     w1, [x1]
    sub     w1, w1, #1
    bl      wp_clamp
    mov     w1, w0
    ldr     w0, [sp, #72]
    bl      wp_px
    mov     w26, w0                 // p11
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    mov     w3, w26
    mov     w4, w21
    mov     w5, w22
    bl      wp_mix
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// wp_scale_cover: md_img_buf (md_img_w x md_img_h) -> wp_cache
// Preencher 1024x768 com corte centrado; vinheta cozida.
wp_scale_cover:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, md_img_w
    add     x0, x0, :lo12:md_img_w
    ldr     w27, [x0]               // sw
    adrp    x0, md_img_h
    add     x0, x0, :lo12:md_img_h
    ldr     w28, [x0]               // sh
    // passo (px fonte por px destino, 16.16) = min(sw/1024, sh/768)
    lsl     w0, w27, #6             // sw*65536/1024
    lsl     w1, w28, #16
    mov     w2, #768
    udiv    w1, w1, w2
    cmp     w0, w1
    b.le    1f
    mov     w0, w1
1:  cmp     w0, #1
    b.ge    1f
    mov     w0, #1
1:  mov     w21, w0                 // passo
    // origem centrada (16.16): (sw - 1024*passo)/2 idem altura
    lsl     w0, w27, #16
    lsl     w1, w21, #10
    sub     w0, w0, w1
    asr     w22, w0, #1             // ox
    lsl     w0, w28, #16
    mov     w1, #768
    mul     w1, w21, w1
    sub     w0, w0, w1
    asr     w23, w0, #1             // oy
    // centro do primeiro pixel destino
    lsr     w0, w21, #1
    add     w22, w22, w0
    sub     w22, w22, #32768         // sx inicial
    add     w23, w23, w0
    sub     w23, w23, #32768         // sy inicial (corrente)
    adrp    x19, wp_cache
    add     x19, x19, :lo12:wp_cache          // destino
    mov     w20, #0                 // y
wp_sc_row:
    cmp     w20, #768
    b.ge    wp_sc_done
    // fator de vinheta da linha (255 = sem escurecer)
    mov     w24, #255
    cmp     w20, #96
    b.ge    1f
    mov     w0, #96
    sub     w0, w0, w20
    mov     w1, #28
    mul     w0, w0, w1
    mov     w1, #96
    udiv    w0, w0, w1
    sub     w24, w24, w0
    b       2f
1:  cmp     w20, #560
    b.le    2f
    sub     w0, w20, #560
    mov     w1, #52
    mul     w0, w0, w1
    mov     w1, #208
    udiv    w0, w0, w1
    sub     w24, w24, w0
2:  mov     w25, #0                 // x
    mov     w26, w22                // sx corrente
wp_sc_col:
    cmp     w25, #1024
    b.ge    wp_sc_row_next
    mov     w0, #65536
    cmp     w21, w0
    b.gt    wp_sc_taps4
    mov     w0, w26
    mov     w1, w23
    bl      wp_sample
    str     w0, [sp, #96]
    mov     w0, #8                  // shift final (1 amostra)
    str     w0, [sp, #112]
    b       wp_sc_store
wp_sc_taps4:
    // reducao: media de 4 amostras bilinear a +-passo/4
    lsr     w27, w21, #2            // deslocamento
    sub     w0, w26, w27
    sub     w1, w23, w27
    bl      wp_sample
    str     w0, [sp, #96]
    add     w0, w26, w27
    sub     w1, w23, w27
    bl      wp_sample
    str     w0, [sp, #100]
    sub     w0, w26, w27
    add     w1, w23, w27
    bl      wp_sample
    str     w0, [sp, #104]
    add     w0, w26, w27
    add     w1, w23, w27
    bl      wp_sample
    str     w0, [sp, #108]
    mov     w0, #10                 // /4 amostras e /256 fator
    str     w0, [sp, #112]
wp_sc_store:
    // canais: soma das amostras * fator >> shift
    mov     w9, #0                  // cor final
    mov     w10, #16                // shift do canal
1:  ldr     w11, [sp, #96]
    lsr     w11, w11, w10
    and     w11, w11, #255
    ldr     w0, [sp, #112]
    cmp     w0, #10
    b.ne    2f
    ldr     w12, [sp, #100]
    lsr     w12, w12, w10
    and     w12, w12, #255
    add     w11, w11, w12
    ldr     w12, [sp, #104]
    lsr     w12, w12, w10
    and     w12, w12, #255
    add     w11, w11, w12
    ldr     w12, [sp, #108]
    lsr     w12, w12, w10
    and     w12, w12, #255
    add     w11, w11, w12
2:  mul     w11, w11, w24
    ldr     w0, [sp, #112]
    lsr     w11, w11, w0
    cmp     w11, #255
    b.le    3f
    mov     w11, #255
3:  lsl     w11, w11, w10
    orr     w9, w9, w11
    subs    w10, w10, #8
    b.ge    1b
    str     w9, [x19], #4
    add     w26, w26, w21
    add     w25, w25, #1
    b       wp_sc_col
wp_sc_row_next:
    add     w23, w23, w21
    add     w20, w20, #1
    b       wp_sc_row
wp_sc_done:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #128
    ret

// wp_load_scale: x0=caminho w1=1 permite exemplo embutido
// (md_load_name) / 0 so PiOSFS (fs_read_file) -> w0=0/-1
wp_load_scale:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    cbz     w20, 1f
    mov     x0, x19
    bl      md_load_name
    cbnz    w0, wp_ls_fail
    b       2f
1:  mov     x0, x19
    adrp    x1, md_file_buf
    add     x1, x1, :lo12:md_file_buf
    movz    w2, #0
    movk    w2, #32, lsl #16
    bl      fs_read_file
    cmp     w0, #0
    b.le    wp_ls_fail
    adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w0, [x1]
2:  bl      md_decode_image
    cbnz    w0, wp_ls_fail
    adrp    x0, md_img_w
    add     x0, x0, :lo12:md_img_w
    ldr     w0, [x0]
    cmp     w0, #1
    b.lt    wp_ls_fail
    cmp     w0, #1024
    b.gt    wp_ls_fail
    adrp    x0, md_img_h
    add     x0, x0, :lo12:md_img_h
    ldr     w0, [x0]
    cmp     w0, #1
    b.lt    wp_ls_fail
    cmp     w0, #768
    b.gt    wp_ls_fail
    bl      wp_scale_cover
    adrp    x0, md_img_ok
    add     x0, x0, :lo12:md_img_ok
    str     wzr, [x0]               // buffers da app Imagens usados
    mov     w0, #0
    b       wp_ls_ret
wp_ls_fail:
    mov     w0, #-1
wp_ls_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wp_render_builtin: w0=id 0..3 -> w0=0/-1 (cache pronta)
// 0 Ondas / 1 Noite / 2 Ambar: gradiente+discos desenhados
// com as primitivas da GUI apontando fb_ptr para a cache.
// 3 Foto de exemplo: img.jpg embutida (media.S) descodificada
// e escalada pelo mesmo caminho de uma imagem de arquivo.
wp_render_builtin:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    cmp     w0, #3
    b.ne    1f
    adrp    x0, wp_str_exemplo
    add     x0, x0, :lo12:wp_str_exemplo
    mov     w1, #1
    bl      wp_load_scale
    b       wp_rb_ret
1:  adrp    x1, wp_builtin_table
    add     x1, x1, :lo12:wp_builtin_table
    mov     w2, #24
    mul     w2, w0, w2
    add     x1, x1, w2, uxtw
    ldr     w21, [x1]               // topo
    ldr     w22, [x1, #4]           // fundo
    ldr     w23, [x1, #8]           // disco
    ldr     w24, [x1, #12]          // anel
    ldr     w25, [x1, #16]          // destaque
    ldr     w26, [x1, #20]          // estilo
    // guardar fb/offset/clip e apontar para a cache
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    str     x0, [sp, #72]
    adrp    x0, fb_pitch
    add     x0, x0, :lo12:fb_pitch
    ldr     w0, [x0]
    str     w0, [sp, #80]
    adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    ldr     w0, [x0]
    str     w0, [sp, #84]
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    ldr     w0, [x0]
    str     w0, [sp, #88]
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    ldr     w0, [x0]
    str     w0, [sp, #92]
    adrp    x0, fb_width
    add     x0, x0, :lo12:fb_width
    ldr     w0, [x0]
    str     w0, [sp, #96]
    adrp    x0, fb_height
    add     x0, x0, :lo12:fb_height
    ldr     w0, [x0]
    str     w0, [sp, #100]
    mov     w0, #1024               // cache desenhada a 1024x768
    adrp    x1, fb_width
    add     x1, x1, :lo12:fb_width           // (buffer ja dimensionado 4K)
    str     w0, [x1]
    mov     w0, #768
    adrp    x1, fb_height
    add     x1, x1, :lo12:fb_height
    str     w0, [x1]
    adrp    x0, wp_cache
    add     x0, x0, :lo12:wp_cache
    adrp    x1, fb_ptr
    add     x1, x1, :lo12:fb_ptr
    str     x0, [x1]
    mov     w0, #4096
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    str     w0, [x1]
    bl      clip_set_full
    mov     w0, #0
    mov     w1, #0
    mov     w2, #1024
    mov     w3, #768
    mov     w4, w21
    mov     w5, w22
    bl      gradient_rect
    cmp     w26, #1
    b.eq    wp_rb_noite
    cmp     w26, #2
    b.eq    wp_rb_ambar
    // Ondas: aneis como o desktop padrao, mais presentes
    mov     w0, #900
    mov     w1, #110
    mov     w2, #210
    mov     w3, w24
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #202
    mov     w3, w23
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #132
    mov     w3, w24
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #124
    mov     w3, w23
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #170
    mov     w3, w24
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #162
    mov     w3, w23
    bl      fill_circle
    mov     w0, #760
    mov     w1, #250
    mov     w2, #5
    mov     w3, w25
    bl      fill_circle
    mov     w0, #820
    mov     w1, #330
    mov     w2, #3
    mov     w3, w25
    bl      fill_circle
    mov     w0, #180
    mov     w1, #640
    mov     w2, #4
    mov     w3, w25
    bl      fill_circle
    b       wp_rb_vinheta
wp_rb_noite:
    // lua crescente + estrelas deterministicas + anel baixo
    mov     w0, #852
    mov     w1, #126
    mov     w2, #54
    mov     w3, w25
    bl      fill_circle
    mov     w0, #828
    mov     w1, #112
    mov     w2, #48
    mov     w3, w21
    bl      fill_circle
    mov     w19, #0                 // i
1:  cmp     w19, #110
    b.ge    2f
    mov     w0, #173
    mul     w0, w19, w0
    mov     w1, #997
    udiv    w2, w0, w1
    msub    w0, w2, w1, w0
    add     w0, w0, #12             // x
    mov     w1, #97
    mul     w1, w19, w1
    mov     w2, #521
    udiv    w3, w1, w2
    msub    w1, w3, w2, w1
    add     w1, w1, #10             // y
    and     w2, w19, #3
    cmp     w2, #0
    b.ne    3f
    mov     w2, #2
    b       4f
3:  mov     w2, #1
4:  movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    add     w19, w19, #1
    b       1b
2:  mov     w0, #110
    mov     w1, #680
    mov     w2, #190
    mov     w3, w24
    bl      fill_circle
    mov     w0, #110
    mov     w1, #680
    mov     w2, #182
    mov     w3, w23
    bl      fill_circle
    b       wp_rb_vinheta
wp_rb_ambar:
    // sol com halo + colinas
    mov     w0, #512
    mov     w1, #408
    mov     w2, #158
    mov     w3, w24
    bl      fill_circle
    mov     w0, #512
    mov     w1, #408
    mov     w2, #132
    mov     w3, w25
    bl      fill_circle
    mov     w0, #512
    mov     w1, #408
    mov     w2, #112
    movz    w3, #55712
    movk    w3, #255, lsl #16
    bl      fill_circle
    mov     w0, #170
    mov     w1, #830
    mov     w2, #330
    mov     w3, w23
    bl      fill_circle
    mov     w0, #870
    mov     w1, #850
    mov     w2, #370
    mov     w3, w24
    bl      fill_circle
wp_rb_vinheta:
    mov     w19, #0                 // vinheta em bandas suaves
1:  cmp     w19, #8
    b.ge    2f
    mov     w0, #0
    mov     w1, #26
    mul     w1, w19, w1
    add     w1, w1, #560
    mov     w2, #1024
    mov     w3, #26
    mov     w4, #0
    lsl     w5, w19, #2
    add     w5, w5, #4              // alpha 4..32
    bl      blend_rect
    add     w19, w19, #1
    b       1b
2:
    // restaurar fb/offset/clip
    ldr     x0, [sp, #72]
    adrp    x1, fb_ptr
    add     x1, x1, :lo12:fb_ptr
    str     x0, [x1]
    ldr     w0, [sp, #80]
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    str     w0, [x1]
    ldr     w0, [sp, #84]
    adrp    x1, draw_off_x
    add     x1, x1, :lo12:draw_off_x
    str     w0, [x1]
    ldr     w0, [sp, #88]
    adrp    x1, draw_off_y
    add     x1, x1, :lo12:draw_off_y
    str     w0, [x1]
    ldr     w0, [sp, #92]
    adrp    x1, clip_on
    add     x1, x1, :lo12:clip_on
    str     w0, [x1]
    ldr     w0, [sp, #96]
    adrp    x1, fb_width
    add     x1, x1, :lo12:fb_width
    str     w0, [x1]
    ldr     w0, [sp, #100]
    adrp    x1, fb_height
    add     x1, x1, :lo12:fb_height
    str     w0, [x1]
    mov     w0, #0
wp_rb_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// wp_blit_cache: cache -> framebuffer (pitch real)
wp_blit_cache:
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    ldr     w1, [x1]
    adrp    x2, wp_cache
    add     x2, x2, :lo12:wp_cache
    mov     w3, #0                  // linha
1:  cmp     w3, #768
    b.ge    9f
    mov     w4, #0                  // palavras/8
2:  cmp     w4, #128
    b.ge    3f
    ldp     x5, x6, [x2], #16
    ldp     x7, x8, [x2], #16
    ldp     x9, x10, [x2], #16
    ldp     x11, x12, [x2], #16
    stp     x5, x6, [x0], #16
    stp     x7, x8, [x0], #16
    stp     x9, x10, [x0], #16
    stp     x11, x12, [x0], #16
    add     w4, w4, #1
    b       2b
3:  sub     x0, x0, #4096
    add     x0, x0, x1
    add     w3, w3, #1
    b       1b
9:  ret

// wp_set_default: voltar ao fundo padrao (tema). -> w0=0
wp_set_default:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind
    str     wzr, [x0]
    adrp    x0, wp_cache_valid
    add     x0, x0, :lo12:wp_cache_valid
    str     wzr, [x0]
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    strb    wzr, [x0]
    bl      wp_maybe_save
    mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// wp_set_builtin: w0=id 0..3 -> w0=0/-1
wp_set_builtin:
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #0
    b.lt    8f
    cmp     w0, #WP_BUILTIN_N
    b.ge    8f
    mov     w19, w0
    bl      wp_render_builtin
    cbnz    w0, 8f
    mov     w0, #1
    adrp    x1, wp_kind
    add     x1, x1, :lo12:wp_kind
    str     w0, [x1]
    adrp    x1, wp_builtin
    add     x1, x1, :lo12:wp_builtin
    str     w19, [x1]
    adrp    x1, wp_cache_valid
    add     x1, x1, :lo12:wp_cache_valid
    str     w0, [x1]
    adrp    x1, wp_path
    add     x1, x1, :lo12:wp_path
    strb    wzr, [x1]
    bl      wp_maybe_save
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldp     x19, x30, [sp], #16
    ret

// wp_set_file: x0=caminho PiOSFS (bmp/png/jpg/gif/...) -> w0=0/-1
// Em falha mantem o fundo anterior (cache intacta).
wp_set_file:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, wp_tmp_path
    add     x1, x1, :lo12:wp_tmp_path
    mov     x19, x0
    mov     x0, x1
    mov     x1, x19
    bl      wp_strcpy255
    adrp    x0, wp_tmp_path
    add     x0, x0, :lo12:wp_tmp_path
    ldrb    w0, [x0]
    cbz     w0, 8f
    adrp    x0, wp_tmp_path
    add     x0, x0, :lo12:wp_tmp_path
    mov     w1, #0                  // so PiOSFS, sem embutido
    bl      wp_load_scale
    cbnz    w0, 8f
    mov     w0, #2
    adrp    x1, wp_kind
    add     x1, x1, :lo12:wp_kind
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, wp_cache_valid
    add     x1, x1, :lo12:wp_cache_valid
    str     w0, [x1]
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    adrp    x1, wp_tmp_path
    add     x1, x1, :lo12:wp_tmp_path
    bl      wp_strcpy255
    bl      wp_maybe_save
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldp     x19, x30, [sp], #16
    ret

// wp_set_current_image: imagem ja descodificada na app
// Imagens (md_img_buf/md_file_name) -> fundo. -> w0=0/-1
// Hook para media.S: botao "Definir como plano de fundo" chama
// isto (ou wp_set_file com o caminho completo, preferivel
// quando a imagem veio de uma pasta).
wp_set_current_image:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, md_img_ok
    add     x0, x0, :lo12:md_img_ok
    ldr     w0, [x0]
    cbz     w0, 8f
    adrp    x0, md_img_w
    add     x0, x0, :lo12:md_img_w
    ldr     w0, [x0]
    cmp     w0, #1
    b.lt    8f
    adrp    x0, md_img_h
    add     x0, x0, :lo12:md_img_h
    ldr     w0, [x0]
    cmp     w0, #1
    b.lt    8f
    bl      wp_scale_cover
    mov     w0, #2
    adrp    x1, wp_kind
    add     x1, x1, :lo12:wp_kind
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, wp_cache_valid
    add     x1, x1, :lo12:wp_cache_valid
    str     w0, [x1]
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    adrp    x1, md_file_name
    add     x1, x1, :lo12:md_file_name
    bl      wp_strcpy255
    bl      wp_maybe_save
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldp     x29, x30, [sp], #16
    ret

// wp_restore: aplicar wp_kind/wp_builtin/wp_path lidos de
// settings.cfg (settings_load). Falha -> padrao, sem gravar.
wp_restore:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind
    ldr     w19, [x0]
    adrp    x0, wp_builtin
    add     x0, x0, :lo12:wp_builtin
    ldr     w20, [x0]
    mov     w0, #1
    adrp    x1, wp_restoring
    add     x1, x1, :lo12:wp_restoring
    str     w0, [x1]
    adrp    x1, wp_kind
    add     x1, x1, :lo12:wp_kind
    str     wzr, [x1]
    adrp    x1, wp_cache_valid
    add     x1, x1, :lo12:wp_cache_valid
    str     wzr, [x1]
    cmp     w19, #1
    b.ne    1f
    mov     w0, w20
    bl      wp_set_builtin
    cbnz    w0, 3f
    b       9f
1:  cmp     w19, #2
    b.ne    3f
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    bl      wp_set_file
    cbnz    w0, 3f
    b       9f
3:  // padrao (inclui arquivo que sumiu)
    adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind
    str     wzr, [x0]
    adrp    x0, wp_cache_valid
    add     x0, x0, :lo12:wp_cache_valid
    str     wzr, [x0]
    adrp    x0, wp_path
    add     x0, x0, :lo12:wp_path
    strb    wzr, [x0]
9:  adrp    x0, wp_restoring
    add     x0, x0, :lo12:wp_restoring
    str     wzr, [x0]
    ldp     x19, x20, [sp], #32
    ldr     x30, [sp, #-16]
    ret

// wp_builtin_name: w0=id -> x0=nome
wp_builtin_name:
    cmp     w0, #0
    b.lt    1f
    cmp     w0, #WP_BUILTIN_N
    b.lt    2f
1:  mov     w0, #0
2:  adrp    x1, wp_builtin_names
    add     x1, x1, :lo12:wp_builtin_names
    ldr     x0, [x1, w0, uxtw #3]
    ret


gui_draw_desktop:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // plano de fundo incluido/imagem: blit da cache (v0.7)
    adrp    x0, wp_kind
    add     x0, x0, :lo12:wp_kind
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, wp_cache_valid
    add     x0, x0, :lo12:wp_cache_valid
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      wp_blit_cache
    b       gui_desk_brand
1:  // gradiente vertical conforme o tema (Configuracoes>Aspeto)
    adrp    x0, cfg_theme
    add     x0, x0, :lo12:cfg_theme
    ldr     w0, [x0]
    cmp     w0, #2
    b.le    1f
    mov     w0, #0
1:  adrp    x1, desk_themes
    add     x1, x1, :lo12:desk_themes
    lsl     w0, w0, #4
    add     x1, x1, w0, uxtw
    ldr     w19, [x1]               // topo
    ldr     w20, [x1, #4]           // fundo
    ldr     w21, [x1, #8]           // anel
    ldr     w22, [x1, #12]          // disco
    mov     w0, #0
    mov     w1, #0
    SCR_W     w2
    SCR_H     w3
    mov     w4, w19
    mov     w5, w20
    bl      gradient_rect
    // aneis decorativos subtis (disco + anel + disco interior)
    mov     w0, #900
    mov     w1, #110
    mov     w2, #190
    mov     w3, w21
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #184
    mov     w3, w22
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #120
    mov     w3, w21
    bl      fill_circle
    mov     w0, #900
    mov     w1, #110
    mov     w2, #115
    mov     w3, w22
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #150
    mov     w3, w21
    bl      fill_circle
    mov     w0, #60
    mov     w1, #700
    mov     w2, #144
    mov     w3, w22
    bl      fill_circle
    // pontos ambar decorativos
    mov     w0, #760
    mov     w1, #250
    mov     w2, #5
    movz    w3, #35642
    movk    w3, #232, lsl #16
    bl      fill_circle
    mov     w0, #820
    mov     w1, #330
    mov     w2, #3
    movz    w3, #45916
    movk    w3, #255, lsl #16
    bl      fill_circle
    mov     w0, #180
    mov     w1, #640
    mov     w2, #4
    movz    w3, #35642
    movk    w3, #232, lsl #16
    bl      fill_circle
    // vinheta suave em baixo (profundidade sem bandas)
    mov     w0, #0
    mov     w1, #560
    SCR_W     w2
    mov     w3, #208
    movz    w4, #0
    mov     w5, #26
    bl      blend_rect
gui_desk_brand:
    // marca vive na barra superior (topbar_draw.S)
    bl      btn_registry_clear
    bl      apps_draw_all
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// Relogio = hora normal HH:MM em capsula no dock (apps.S).
// Nunca uptime/debug: a hora vem de clock_now (base + NTP/
// acerto manual), respeitando o formato 12/24 das Configuracoes.
gui_draw_clock:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #32]
    str     x30, [sp, #48]
    sub     sp, sp, #32
    bl      uptime_seconds          // x0 (so p/ o tick de 1 s)
    adrp    x1, gui_last_clock
    add     x1, x1, :lo12:gui_last_clock
    str     w0, [x1]
    bl      clock_now               // w0=hora w1=min w2=seg
    mov     w19, w0                 // hora
    mov     w22, w1                 // minuto
    adrp    x0, cfg_hora12
    add     x0, x0, :lo12:cfg_hora12
    ldr     w0, [x0]
    cbz     w0, 1f
    cmp     w19, #12
    b.lt    2f
    sub     w19, w19, #12
2:  cbnz    w19, 1f
    mov     w19, #12
1:
    // capsula do relogio a direita dentro do dock
    // (x calculado por dock_rebuild: dock_clock_x)
    adrp    x0, dock_clock_x
    add     x0, x0, :lo12:dock_clock_x
    ldr     w23, [x0]
    mov     w0, w23
    mov     w1, #700
    mov     w2, #128
    mov     w3, #44
    mov     w4, #22
    movz    w5, #28810
    movk    w5, #23, lsl #16
    movz    w6, #13634
    movk    w6, #11, lsl #16
    bl      gradient_rounded_rect
    add     w0, w23, #2
    mov     w1, #702
    mov     w2, #124
    mov     w3, #40
    mov     w4, #20
    movz    w5, #11834
    movk    w5, #10, lsl #16
    movz    w6, #9777
    movk    w6, #7, lsl #16
    bl      gradient_rounded_rect
    add     w0, w23, #14
    mov     w1, #704
    mov     w2, #100
    mov     w3, #10
    mov     w4, #5
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #30
    bl      blend_rounded_rect
    // construir "HH:MM" em sp
    mov     x20, sp
    mov     x0, #10
    udiv    x1, x19, x0
    msub    x2, x1, x0, x19
    add     w1, w1, #'0'
    strb    w1, [x20]
    add     w2, w2, #'0'
    strb    w2, [x20, #1]
    mov     w0, #':'
    strb    w0, [x20, #2]
    mov     x0, #10
    udiv    x1, x22, x0
    msub    x2, x1, x0, x22
    add     w1, w1, #'0'
    strb    w1, [x20, #3]
    add     w2, w2, #'0'
    strb    w2, [x20, #4]
    strb    wzr, [x20, #5]
    mov     x0, x20
    bl      text_width
    mov     w1, #128
    sub     w1, w1, w0
    lsr     w1, w1, #1
    add     w0, w23, w1
    mov     w1, #714
    mov     x2, x20
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_t
    add     sp, sp, #32
    ldr     x30, [sp, #48]
    ldr     x23, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---- Cursor: bitmap 12x19, save/restore 16x24 ----
cursor_save:
    // guarda fundo sob (mouse_x,mouse_y) em cursor_bg
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    ldr     w1, [x1]
    adrp    x2, mouse_y
    add     x2, x2, :lo12:mouse_y
    ldr     w2, [x2]
    mul     w2, w2, w1
    add     x0, x0, x2
    adrp    x2, mouse_x
    add     x2, x2, :lo12:mouse_x
    ldr     w2, [x2]
    add     x0, x0, w2, uxtw #2
    adrp    x3, cursor_bg
    add     x3, x3, :lo12:cursor_bg
    mov     w4, #0
1:  cmp     w4, #24
    b.ge    9f
    mov     w5, #0
2:  cmp     w5, #16
    b.ge    3f
    ldr     w6, [x0, w5, uxtw #2]
    str     w6, [x3], #4
    add     w5, w5, #1
    b       2b
3:  add     x0, x0, x1
    add     w4, w4, #1
    b       1b
9:  ret

cursor_restore:
    adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    ldr     w1, [x1]
    adrp    x2, cursor_saved_y
    add     x2, x2, :lo12:cursor_saved_y
    ldr     w2, [x2]
    mul     w2, w2, w1
    add     x0, x0, x2
    adrp    x2, cursor_saved_x
    add     x2, x2, :lo12:cursor_saved_x
    ldr     w2, [x2]
    add     x0, x0, w2, uxtw #2
    adrp    x3, cursor_bg
    add     x3, x3, :lo12:cursor_bg
    mov     w4, #0
1:  cmp     w4, #24
    b.ge    9f
    mov     w5, #0
2:  cmp     w5, #16
    b.ge    3f
    ldr     w6, [x3], #4
    str     w6, [x0, w5, uxtw #2]
    add     w5, w5, #1
    b       2b
3:  add     x0, x0, x1
    add     w4, w4, #1
    b       1b
9:  ret

cursor_draw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      cursor_save
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    adrp    x1, cursor_saved_x
    add     x1, x1, :lo12:cursor_saved_x
    str     w0, [x1]
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w0, [x0]
    adrp    x1, cursor_saved_y
    add     x1, x1, :lo12:cursor_saved_y
    str     w0, [x1]
    // sombra suave AA (blend) deslocada 2px
    mov     w22, #0
1:  cmp     w22, #19
    b.ge    2f
    adrp    x21, cursor_bitmap
    add     x21, x21, :lo12:cursor_bitmap
    ldrh    w23, [x21, w22, uxtw #1]
    mov     w24, #0
3:  cmp     w24, #12
    b.ge    4f
    mov     w0, #11
    sub     w0, w0, w24
    lsr     w1, w23, w0
    and     w1, w1, #1
    cbz     w1, 5f
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    add     w0, w0, w24
    add     w0, w0, #2
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    add     w1, w1, w22
    add     w1, w1, #2
    movz    w2, #8235
    movk    w2, #4, lsl #16
    mov     w3, #110
    bl      blend_pixel
5:  add     w24, w24, #1
    b       3b
4:  add     w22, w22, #1
    b       1b
2:  // desenhar seta: cada linha, mascara de 12 bits (bit11 = esquerda)
    adrp    x19, fb_ptr
    add     x19, x19, :lo12:fb_ptr
    ldr     x19, [x19]
    cbz     x19, cursor_draw_done
    adrp    x0, fb_pitch
    add     x0, x0, :lo12:fb_pitch
    ldr     w20, [x0]
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w0, [x0]
    mul     w0, w0, w20
    add     x19, x19, x0
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    add     x19, x19, w0, uxtw #2
    adrp    x21, cursor_bitmap
    add     x21, x21, :lo12:cursor_bitmap
    mov     w22, #0                 // linha
cursor_row:
    cmp     w22, #19
    b.ge    cursor_draw_done
    ldrh    w23, [x21, w22, uxtw #1]
    mov     w24, #0                 // coluna
cursor_col:
    cmp     w24, #12
    b.ge    cursor_next
    mov     w0, #11
    sub     w0, w0, w24
    lsr     w1, w23, w0
    and     w1, w1, #1
    cbz     w1, cursor_skip
    // bordo escuro se algum vizinho (4-dir) estiver fora da
    // mascara, interior branco: contorno limpo em toda a seta
    mov     w0, #11
    sub     w0, w0, w24             // bit desta coluna
    // esquerda/direita na mesma linha
    add     w1, w0, #1
    cmp     w1, #12
    b.ge    cursor_black
    lsr     w2, w23, w1
    and     w2, w2, #1
    cbz     w2, cursor_black
    sub     w1, w0, #1
    cmp     w1, #0
    b.lt    cursor_black
    lsr     w2, w23, w1
    and     w2, w2, #1
    cbz     w2, cursor_black
    // linha acima
    cbz     w22, cursor_black
    sub     w1, w22, #1
    ldrh    w2, [x21, w1, uxtw #1]
    lsr     w2, w2, w0
    and     w2, w2, #1
    cbz     w2, cursor_black
    // linha abaixo
    cmp     w22, #18
    b.ge    cursor_black
    add     w1, w22, #1
    ldrh    w2, [x21, w1, uxtw #1]
    lsr     w2, w2, w0
    and     w2, w2, #1
    cbz     w2, cursor_black
    movz    w2, #65535
    movk    w2, #255, lsl #16
    b       cursor_px
cursor_black:
    movz    w2, #7716
    movk    w2, #16, lsl #16
cursor_px:
    str     w2, [x19, w24, uxtw #2]
cursor_skip:
    add     w24, w24, #1
    b       cursor_col
cursor_next:
    add     x19, x19, x20
    add     w22, w22, #1
    b       cursor_row
cursor_draw_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// gui_move: w0=dx w1=dy (com sinal)
gui_move:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    mov     w20, w1
    bl      cursor_restore
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w1, [x0]
    add     w1, w1, w19
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  cmp     w1, #1008
    b.le    1f
    mov     w1, #1008
1:  str     w1, [x0]
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w1, [x0]
    add     w1, w1, w20
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  cmp     w1, #744
    b.le    1f
    mov     w1, #744
1:  str     w1, [x0]
    adrp    x0, mouse_is_down
    add     x0, x0, :lo12:mouse_is_down
    ldr     w0, [x0]
    bl      pia_wm_sync_mouse       // posicao p/ ler_rato (.pia)
    bl      wm_mouse_move           // arrastar/redimensionar?
    cbnz    w0, 1f
    bl      dock_hover_update       // magnificacao estilo macOS
    bl      btn_hover_update        // hover de botoes
    cbnz    w0, 2f
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    ldr     w0, [x0]
    cmp     w0, #TOPBAR_H
    b.ge    1f                      // fora da barra: sem redesenho
2:  bl      gui_draw_desktop
1:  bl      cursor_draw
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

gui_main:
    stp     x29, x30, [sp, #-32]!
    str     x19, [sp, #16]
    adrp    x0, gui_active
    add     x0, x0, :lo12:gui_active
    mov     w1, #1
    str     w1, [x0]
    bl      apps_init_state
    mov     w1, #512
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    str     w1, [x0]
    mov     w1, #384
    adrp    x0, mouse_y
    add     x0, x0, :lo12:mouse_y
    str     w1, [x0]
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.ge    1f
    bl      login_begin             // sem sessao: so o ecra dela
    b       2f
1:  bl      gui_draw_desktop
2:  bl      cursor_draw
    adrp    x0, gui_ready
    add     x0, x0, :lo12:gui_ready
    mov     w1, #1
    str     w1, [x0]
gui_loop:
    // contadores p/ estimativa de CPU do Monitor (apps.S):
    // total de iteracoes vs iteracoes sem trabalho (idle)
    adrp    x0, gui_total_iters
    add     x0, x0, :lo12:gui_total_iters
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    adrp    x0, login_active
    add     x0, x0, :lo12:login_active
    ldr     w0, [x0]
    cbnz    w0, gui_input           // login: nada por cima/baixo
    bl      wm_periodic_tick        // media/mail tick + animacao
    bl      uptime_seconds
    adrp    x1, gui_last_clock
    add     x1, x1, :lo12:gui_last_clock
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    gui_input
    bl      apps_tick
gui_input:
    adrp    x0, cfg_net_on
    add     x0, x0, :lo12:cfg_net_on
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      net_poll
1:  bl      usb_poll_gui
    bl      uart_try_getc
    cmp     w0, #0
    b.ge    1f
    adrp    x0, gui_idle_iters
    add     x0, x0, :lo12:gui_idle_iters
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    b       gui_loop
1:
    cmp     w0, #27
    b.eq    gui_escape
    bl      gui_key
    cbnz    w0, gui_exit
    b       gui_loop
gui_escape:
    // ESC [ A/B/C/D = setas; ESC sozinho = largar foco
    movz    x19, #3392
    movk    x19, #3, lsl #16
1:  bl      uart_try_getc
    cmp     w0, #0
    b.ge    2f
    subs    x19, x19, #1
    b.ne    1b
    mov     w0, #27
    bl      gui_key
    b       gui_loop
2:  cmp     w0, #'['
    b.eq    8f
    // ESC + letra = Alt+letra (300+letra, pish/browser)
    cmp     w0, #'a'
    b.lt    gui_loop
    cmp     w0, #'z'
    b.gt    gui_loop
    add     w0, w0, #300
    bl      gui_key
    b       gui_loop
8:  movz    x19, #3392
    movk    x19, #3, lsl #16
1:  bl      uart_try_getc
    cmp     w0, #0
    b.ge    2f
    subs    x19, x19, #1
    b.ne    1b
    b       gui_loop
2:  cmp     w0, #'A'
    b.eq    3f
    cmp     w0, #'B'
    b.eq    4f
    cmp     w0, #'C'
    b.eq    5f
    cmp     w0, #'D'
    b.eq    6f
    cmp     w0, #'H'
    b.eq    10f
    cmp     w0, #'F'
    b.eq    11f
    // CSI numerico: 1~/2~/3~/4~/5~/6~/7~/8~ e
    // 1;5C/D (Ctrl+setas), 1;3C/D (Alt+setas -> Ctrl+setas)
    cmp     w0, #'1'
    b.lt    gui_loop
    cmp     w0, #'8'
    b.gt    gui_loop
    sub     w19, w0, #'0'           // primeiro digito
    movz    x20, #3392
    movk    x20, #3, lsl #16
12: bl      uart_try_getc
    cmp     w0, #0
    b.ge    13f
    subs    x20, x20, #1
    b.ne    12b
    b       gui_loop
13: cmp     w0, #'~'
    b.eq    14f
    cmp     w0, #';'
    b.ne    gui_loop
    // modificador: ler digito + letra final
    movz    x20, #3392
    movk    x20, #3, lsl #16
12: bl      uart_try_getc
    cmp     w0, #0
    b.ge    13f
    subs    x20, x20, #1
    b.ne    12b
    b       gui_loop
13: movz    x20, #3392
    movk    x20, #3, lsl #16
12: bl      uart_try_getc
    cmp     w0, #0
    b.ge    13f
    subs    x20, x20, #1
    b.ne    12b
    b       gui_loop
13: cmp     w0, #'C'
    b.eq    15f
    cmp     w0, #'D'
    b.eq    16f
    cmp     w0, #'A'
    b.eq    3f
    cmp     w0, #'B'
    b.eq    4f
    cmp     w0, #'H'
    b.eq    10f
    cmp     w0, #'F'
    b.eq    11f
    b       gui_loop
15: mov     w0, #271                // Ctrl+direita
    b       7f
16: mov     w0, #270                // Ctrl+esquerda
    b       7f
14: cmp     w19, #3
    b.eq    17f
    cmp     w19, #5
    b.eq    18f
    cmp     w19, #6
    b.eq    19f
    cmp     w19, #2
    b.eq    gui_loop                // Insert: sem acao
    cmp     w19, #4
    b.eq    11f
    cmp     w19, #8
    b.eq    11f
    b       10f                      // 1~/7~ Home
17: mov     w0, #262                // Delete
    b       7f
18: mov     w0, #263                // PgUp
    b       7f
19: mov     w0, #264                // PgDn
    b       7f
10: mov     w0, #260                // Home
    b       7f
11: mov     w0, #261                // End
    b       7f
3:  mov     w0, #256
    b       7f
4:  mov     w0, #257
    b       7f
5:  mov     w0, #259
    b       7f
6:  mov     w0, #258
7:  bl      gui_key
    b       gui_loop
gui_exit:
    adrp    x0, gui_ready
    add     x0, x0, :lo12:gui_ready
    str     wzr, [x0]
    adrp    x0, gui_active
    add     x0, x0, :lo12:gui_active
    str     wzr, [x0]
    bl      fb_clear
    ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

.section .rodata,"a",@progbits
gui_str_x:      .asciz "X"
gui_str_win1:   .asciz "Terminal"
gui_str_win1a:  .asciz "PiOS-ASM v0.13 - GUI em assembly"
gui_str_win1b:  .asciz "m mover janela - r redimensionar - z min - x max"
gui_str_win1c:  .asciz "Ctrl-T ou ` : alternar apps (alt+tab serie)"
gui_str_win1d:  .asciz "Dock embaixo; l gaveta; espaco: clique; q sai."
gui_str_win2:   .asciz "Sobre"
gui_str_win2a:  .asciz "Raspberry Pi 3, AArch64, sem C."
gui_str_win2b:  .asciz "SD + sistema de arquivos: sdinfo,"
gui_str_win2c:  .asciz "mbr, ls, cat.  USB: comando usb."
gui_str_start:  .asciz "PiOS"
desk_themes:    // topo, fundo, anel, disco por tema
    .word 0x000E4A5A, 0x00041C26, 0x00155E70, 0x000A3542
    .word 0x0014203A, 0x00060A18, 0x00223A5E, 0x000E1A30
    .word 0x005A3410, 0x00240F04, 0x007A4A1E, 0x003E2208
wp_builtin_table: // topo, fundo, disco, anel, destaque, estilo
    .word 0x000E4A5A, 0x00041C26, 0x000A3542, 0x00155E70, 0x00E88B3A, 0
    .word 0x001B2A5E, 0x00050818, 0x00101E42, 0x002E4478, 0x00FFC65C, 1
    .word 0x00F0A04A, 0x005A2410, 0x003E1A08, 0x00B96A1E, 0x00FFB35C, 2
    .word 0x007AC5D8, 0x001E6E7A, 0x00146070, 0x0035A4BC, 0x00FFC65C, 3
.align 3
wp_builtin_names:
    .quad wp_name_ondas, wp_name_noite, wp_name_ambar, wp_name_foto
wp_name_ondas: .asciz "Ondas"
wp_name_noite: .asciz "Noite"
wp_name_ambar: .asciz "\302mbar"
wp_name_foto:  .asciz "Foto exemplo"
wp_str_exemplo: .asciz "img.jpg"
gui_str_brand:  .asciz "PiOS-ASM"
gui_str_brand2: .asciz "100% assembly AArch64"
gui_str_hint:   .asciz "m mover - r tamanho - Ctrl-T apps - l gaveta - q sai"
cursor_bitmap:
    .hword 0b100000000000
    .hword 0b110000000000
    .hword 0b111000000000
    .hword 0b111100000000
    .hword 0b111110000000
    .hword 0b111111000000
    .hword 0b111111100000
    .hword 0b111111110000
    .hword 0b111111111000
    .hword 0b111111111100
    .hword 0b111111000000
    .hword 0b111011100000
    .hword 0b110001110000
    .hword 0b100000111000
    .hword 0b000000111000
    .hword 0b000000011100
    .hword 0b000000011100
    .hword 0b000000001100
    .hword 0b000000000000

.section .bss,"aw",@nobits
pia_install_hook:   .quad 0
pia_uninstall_hook: .quad 0
pia_info_hook:      .quad 0
pia_app_count_hook: .quad 0
pia_app_open_hook:  .quad 0
.align 3
gui_active:     .word 0
gui_win1_open:  .word 0
gui_win2_open:  .word 0
gui_last_clock: .word 0
mouse_x:        .word 0
mouse_y:        .word 0
cursor_saved_x: .word 0
cursor_saved_y: .word 0
cursor_bg:      .space 16*24*4
draw_off_x:     .word 0
draw_off_y:     .word 0
clip_on:        .word 0
clip_x0:        .word 0
clip_y0:        .word 0
clip_x1:        .word 0
clip_y1:        .word 0
win_draw_max:   .word 0
win_title_dx:   .word 0
gui_ready:      .word 0
.align 3
gui_total_iters: .quad 0
gui_idle_iters:  .quad 0
// SSAA/botoes: cache de icones, buffers hi-res, registo hover
icon_suppress_text: .word 0
line_thickness:     .word 0
btn_reg_n:          .word 0
btn_hover_sig:      .word 0
ssaa_tick:          .word 0
ssaa_save_pitch:    .word 0
ssaa_save_offx:     .word 0
ssaa_save_offy:     .word 0
ssaa_save_clip:     .word 0
ssaa_save_cx0:      .word 0
ssaa_save_cy0:      .word 0
ssaa_save_cx1:      .word 0
ssaa_save_cy1:      .word 0
.align 3
ssaa_save_fb:       .quad 0
btn_reg:            .space 128*16
ssaa_buf_black:     .space 384*384*4
ssaa_buf_white:     .space 384*384*4
ssaa_cache:         .space 64*65664

// Plano de fundo (v0.7): estado + cache renderizada
.align 3
wp_kind:        .word 0
wp_builtin:     .word 0
wp_cache_valid: .word 0
wp_restoring:   .word 0
wp_last_save_ok: .word 0
wp_path:        .space 256
wp_tmp_path:    .space 256
.align 3
wp_cache:       .space FB_MAX_W*FB_MAX_H*4  // ate 4K no Pi4/Pi5
.section .text,"ax",@progbits

// ---------- menu contextual (botao direito) v0.8 ----------
// Item: 16 bytes {x0 rotulo, w8 id, w12 flags(1=desativado)}
// menu_ctx_open: w0=x w1=y x2=itens w3=contagem w4=contexto
//   w5=argumento do contexto. Largura pelo texto real,
//   dentro da tela (1024x768), sombra, cantos redondos.
// menu_ctx_click: w0=px w1=py -> w0=id escolhido, -2 fora/
//   desativado (fecha), -1 sem menu. Contexto em menu_ctx_ctx.
menu_ctx_open:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    cmp     w22, #12
    b.le    1f
    mov     w22, #12
1:  cmp     w22, #1
    b.ge    1f
    mov     w22, #1
1:  adrp    x0, menu_ctx_items
    add     x0, x0, :lo12:menu_ctx_items
    str     x21, [x0]
    adrp    x0, menu_ctx_n
    add     x0, x0, :lo12:menu_ctx_n
    str     w22, [x0]
    adrp    x0, menu_ctx_ctx
    add     x0, x0, :lo12:menu_ctx_ctx
    str     w4, [x0]
    adrp    x0, menu_ctx_arg
    add     x0, x0, :lo12:menu_ctx_arg
    str     w5, [x0]
    mov     w25, #180               // largura minima
    mov     w26, #0
1:  cmp     w26, w22
    b.ge    2f
    mov     w0, #16
    mul     w0, w26, w0
    ldr     x0, [x21, x0]
    bl      text_width
    add     w0, w0, #40
    cmp     w0, w25
    b.le    3f
    mov     w25, w0
3:  add     w26, w26, #1
    b       1b
2:  cmp     w25, #340
    b.le    1f
    mov     w25, #340
1:  mov     w0, #30
    mul     w0, w22, w0
    add     w0, w0, #12             // altura
    adrp    x1, menu_ctx_h
    add     x1, x1, :lo12:menu_ctx_h
    str     w0, [x1]
    add     w1, w19, w25
    cmp     w1, #1016
    b.le    1f
    mov     w1, #1016
    sub     w19, w1, w25
1:  cmp     w19, #8
    b.ge    1f
    mov     w19, #8
1:  add     w1, w20, w0
    cmp     w1, #760
    b.le    1f
    mov     w1, #760
    sub     w20, w1, w0
1:  cmp     w20, #8
    b.ge    1f
    mov     w20, #8
1:  adrp    x0, menu_ctx_x
    add     x0, x0, :lo12:menu_ctx_x
    str     w19, [x0]
    adrp    x0, menu_ctx_y
    add     x0, x0, :lo12:menu_ctx_y
    str     w20, [x0]
    adrp    x0, menu_ctx_w
    add     x0, x0, :lo12:menu_ctx_w
    str     w25, [x0]
    adrp    x0, menu_ctx_open_flag
    add     x0, x0, :lo12:menu_ctx_open_flag
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

menu_ctx_close:
    adrp    x0, menu_ctx_open_flag
    add     x0, x0, :lo12:menu_ctx_open_flag
    str     wzr, [x0]
    ret

menu_ctx_is_open:
    adrp    x0, menu_ctx_open_flag
    add     x0, x0, :lo12:menu_ctx_open_flag
    ldr     w0, [x0]
    ret

menu_ctx_click:                     // w0=px w1=py -> id/-2/-1
    adrp    x2, menu_ctx_open_flag
    add     x2, x2, :lo12:menu_ctx_open_flag
    ldr     w2, [x2]
    cbz     w2, 9f
    adrp    x2, menu_ctx_x
    add     x2, x2, :lo12:menu_ctx_x
    ldr     w2, [x2]
    sub     w0, w0, w2
    cmp     w0, #0
    b.lt    8f
    adrp    x2, menu_ctx_w
    add     x2, x2, :lo12:menu_ctx_w
    ldr     w2, [x2]
    cmp     w0, w2
    b.ge    8f
    adrp    x2, menu_ctx_y
    add     x2, x2, :lo12:menu_ctx_y
    ldr     w2, [x2]
    sub     w1, w1, w2
    sub     w1, w1, #6
    cmp     w1, #0
    b.lt    8f
    mov     w2, #30
    udiv    w1, w1, w2
    adrp    x2, menu_ctx_n
    add     x2, x2, :lo12:menu_ctx_n
    ldr     w2, [x2]
    cmp     w1, w2
    b.ge    8f
    mov     w2, #16
    mul     w2, w1, w2
    adrp    x3, menu_ctx_items
    add     x3, x3, :lo12:menu_ctx_items
    ldr     x3, [x3]
    add     x3, x3, w2, uxtw
    ldr     w2, [x3, #12]           // desativado?
    cbnz    w2, 8f
    ldr     w0, [x3, #8]
    b       7f
8:  mov     w0, #-2
7:  adrp    x2, menu_ctx_open_flag
    add     x2, x2, :lo12:menu_ctx_open_flag
    str     wzr, [x2]
    ret
9:  mov     w0, #-1
    ret

menu_ctx_draw:
    adrp    x0, menu_ctx_open_flag
    add     x0, x0, :lo12:menu_ctx_open_flag
    ldr     w0, [x0]
    cbz     w0, 9f
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x0, menu_ctx_open_flag
    add     x0, x0, :lo12:menu_ctx_open_flag
    ldr     w0, [x0]
    cbz     w0, 9f
    // offset zero (coordenadas absolutas)
    adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    ldr     w25, [x0]
    str     wzr, [x0]
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    ldr     w26, [x0]
    str     wzr, [x0]
    str     w25, [sp, #80]
    str     w26, [sp, #84]
    adrp    x0, menu_ctx_x
    add     x0, x0, :lo12:menu_ctx_x
    ldr     w19, [x0]
    adrp    x0, menu_ctx_y
    add     x0, x0, :lo12:menu_ctx_y
    ldr     w20, [x0]
    adrp    x0, menu_ctx_w
    add     x0, x0, :lo12:menu_ctx_w
    ldr     w21, [x0]
    adrp    x0, menu_ctx_h
    add     x0, x0, :lo12:menu_ctx_h
    ldr     w22, [x0]
    // sombra + cartao
    add     w0, w19, #4
    add     w1, w20, #6
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    movz    w5, #8235
    movk    w5, #4, lsl #16
    bl      fill_rounded_rect
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    movz    w5, #60899
    movk    w5, #242, lsl #16
    bl      fill_rounded_rect
    adrp    x0, menu_ctx_items
    add     x0, x0, :lo12:menu_ctx_items
    ldr     x23, [x0]
    adrp    x0, menu_ctx_n
    add     x0, x0, :lo12:menu_ctx_n
    ldr     w24, [x0]
    mov     w25, #0                 // i
1:  cmp     w25, w24
    b.ge    8f
    mov     w0, #16
    mul     w0, w25, w0
    add     x0, x23, w0, uxtw
    str     x0, [sp, #72]
    // realce sob o rato
    adrp    x1, mouse_x
    add     x1, x1, :lo12:mouse_x
    ldr     w1, [x1]
    sub     w1, w1, w19
    cmp     w1, #0
    b.lt    2f
    cmp     w1, w21
    b.ge    2f
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    sub     w1, w1, w20
    sub     w1, w1, #6
    mov     w2, #30
    mul     w2, w25, w2
    cmp     w1, w2
    b.lt    2f
    add     w2, w2, #30
    cmp     w1, w2
    b.ge    2f
    ldr     x0, [sp, #72]
    ldr     w0, [x0, #12]
    cbnz    w0, 2f
    add     w0, w19, #6
    mov     w1, #30
    mul     w1, w25, w1
    add     w1, w1, w20
    add     w1, w1, #6
    sub     w2, w21, #12
    mov     w3, #30
    mov     w4, #9
    movz    w5, #55736
    movk    w5, #246, lsl #16
    bl      fill_rounded_rect
2:  ldr     x0, [sp, #72]
    ldr     w3, [x0, #12]
    cbz     w3, 3f
    movz    w3, #42408
    movk    w3, #154, lsl #16
    b       4f
3:  movz    w3, #12859
    movk    w3, #23, lsl #16
4:  add     w0, w19, #18
    mov     w1, #30
    mul     w1, w25, w1
    add     w1, w1, w20
    add     w1, w1, #12
    ldr     x2, [sp, #72]
    ldr     x2, [x2]
    mov     w4, #1
    bl      draw_text_p
    add     w25, w25, #1
    b       1b
8:  ldr     w0, [sp, #80]
    adrp    x1, draw_off_x
    add     x1, x1, :lo12:draw_off_x
    str     w0, [x1]
    ldr     w0, [sp, #84]
    adrp    x1, draw_off_y
    add     x1, x1, :lo12:draw_off_y
    str     w0, [x1]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
9:  ret

.section .bss,"aw",@nobits
.align 3
menu_ctx_items: .quad 0
menu_ctx_x: .word 0
menu_ctx_y: .word 0
menu_ctx_w: .word 0
menu_ctx_h: .word 0
menu_ctx_n: .word 0
menu_ctx_ctx: .word 0
menu_ctx_arg: .word 0
menu_ctx_open_flag: .word 0
// area de transferencia de texto (copiar/colar)
clipboard_buf: .space 8192
clipboard_len: .word 0
.section .text,"ax",@progbits

// ---------- barra de menus do sistema ----------
// menubar_draw: w0=x w1=y x2=menus w3=n; menu={rotulo,itens,
//   n_itens} 24B. Altura 30. Rotulos medidos, respiro 12+12.
menubar_draw:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    mov     w23, #0
    add     w24, w19, #6
1:  cmp     w23, w22
    b.ge    9f
    mov     w0, #24
    mul     w0, w23, w0
    ldr     x0, [x21, x0]
    str     x0, [sp, #56]
    bl      text_width
    add     w0, w0, #24
    str     w0, [sp, #64]
    add     w0, w24, #12
    add     w1, w20, #7
    ldr     x2, [sp, #56]
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      draw_text_t
    ldr     w0, [sp, #64]
    add     w24, w24, w0
    add     w23, w23, #1
    b       1b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// menubar_click: w0=lx w1=ly x2=menus w3=n w4=ctx w5=arg
//   -> w0=1 se abriu dropdown (itens via menu_ctx)
menubar_click:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    cmp     w1, #30
    b.ge    9f
    mov     w19, w0
    mov     x21, x2
    mov     w22, w3
    mov     w25, w4
    mov     w26, w5
    mov     w23, #6                 // x acumulado
    mov     w24, #0
1:  cmp     w24, w22
    b.ge    9f
    mov     w0, #24
    mul     w0, w24, w0
    ldr     x0, [x21, x0]
    bl      text_width
    add     w0, w0, #24
    add     w1, w23, w0
    cmp     w19, w23
    b.lt    2f
    cmp     w19, w1
    b.ge    2f
    // abrir dropdown sob o rotulo (coords absolutas rato)
    mov     w0, #24
    mul     w0, w24, w0
    add     x0, x21, w0, uxtw
    ldr     x2, [x0, #8]
    ldr     w3, [x0, #16]
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    sub     w0, w0, w19
    add     w0, w0, w23
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    add     w1, w1, #24
    mov     w4, w25
    mov     w5, w26
    bl      menu_ctx_open
    mov     w0, #1
    b       8f
2:  mov     w23, w1
    add     w24, w24, #1
    b       1b
9:  mov     w0, #0
8:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret
