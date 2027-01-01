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

// Offset/clip globais de desenho (conteudo das janelas):
// draw_off_x/y somam-se a todas as coordenadas das primitivas
// (fill_rect/fill_circle/texto/linhas/blend); clip_* recorta
// quando clip_on!=0. Fora do conteudo: offset 0, clip off
// (clip_set_full). E assim que apps antigas desenhadas em
// coordenadas absolutas acompanham a janela ao mover/maximizar,
// centradas e recortadas sem reescrever cada app.
clip_set_full:
    ldr     x0, =clip_on
    str     wzr, [x0]
    ldr     x0, =draw_off_x
    str     wzr, [x0]
    ldr     x0, =draw_off_y
    str     wzr, [x0]
    ret
// clip_set: w0=x0 w1=y0 w2=x1 w3=y1 (absolutos, x1/y1 exclusivos)
clip_set:
    ldr     x4, =clip_x0
    str     w0, [x4]
    ldr     x4, =clip_y0
    str     w1, [x4]
    ldr     x4, =clip_x1
    str     w2, [x4]
    ldr     x4, =clip_y1
    str     w3, [x4]
    ldr     x4, =clip_on
    mov     w0, #1
    str     w0, [x4]
    ret
// draw_offset_set: w0=dx w1=dy
draw_offset_set:
    ldr     x2, =draw_off_x
    str     w0, [x2]
    ldr     x2, =draw_off_y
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
    ldr     x0, =draw_off_x
    ldr     w0, [x0]
    add     w19, w19, w0
    ldr     x0, =draw_off_y
    ldr     w0, [x0]
    add     w20, w20, w0
    cmp     w21, #0
    b.le    fill_done
    cmp     w22, #0
    b.le    fill_done
    // limites: ecra, intersectado com clip se ativo
    mov     w24, #0                 // lim x0
    mov     w25, #0                 // lim y0
    mov     w26, #FB_WIDTH          // lim x1
    // y1 em pilha
    mov     w0, #FB_HEIGHT
    str     w0, [sp, #72]
    ldr     x0, =clip_on
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x0, =clip_x0
    ldr     w24, [x0]
    ldr     x0, =clip_y0
    ldr     w25, [x0]
    ldr     x0, =clip_x1
    ldr     w26, [x0]
    ldr     x0, =clip_y1
    ldr     w0, [x0]
    str     w0, [sp, #72]
1:  cmp     w24, #0
    b.ge    1f
    mov     w24, #0
1:  cmp     w25, #0
    b.ge    1f
    mov     w25, #0
1:  cmp     w26, #FB_WIDTH
    b.le    1f
    mov     w26, #FB_WIDTH
1:  ldr     w0, [sp, #72]
    cmp     w0, #FB_HEIGHT
    b.le    1f
    mov     w0, #FB_HEIGHT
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
    ldr     x24, =fb_ptr
    ldr     x24, [x24]
    cbz     x24, fill_done
    ldr     x0, =fb_pitch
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
    ldr     x4, =draw_off_x
    ldr     w4, [x4]
    add     w0, w0, w4
    ldr     x4, =draw_off_y
    ldr     w4, [x4]
    add     w1, w1, w4
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #FB_WIDTH
    b.ge    9f
    cmp     w1, #0
    b.lt    9f
    cmp     w1, #FB_HEIGHT
    b.ge    9f
    ldr     x4, =clip_on
    ldr     w4, [x4]
    cbz     w4, 1f
    ldr     x4, =clip_x0
    ldr     w4, [x4]
    cmp     w0, w4
    b.lt    9f
    ldr     x4, =clip_x1
    ldr     w4, [x4]
    cmp     w0, w4
    b.ge    9f
    ldr     x4, =clip_y0
    ldr     w4, [x4]
    cmp     w1, w4
    b.lt    9f
    ldr     x4, =clip_y1
    ldr     w4, [x4]
    cmp     w1, w4
    b.ge    9f
1:  cmp     w3, #0
    b.le    9f
    cmp     w3, #255
    b.le    2f
    mov     w3, #255
2:  ldr     x4, =fb_ptr
    ldr     x4, [x4]
    cbz     x4, 9f
    ldr     x5, =fb_pitch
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
// (retangulos centrais + 4 circulos nos cantos)
fill_rounded_rect:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4                 // r
    mov     w24, w5                 // cor
    lsr     w0, w21, #1
    cmp     w23, w0
    b.le    1f
    mov     w23, w0
1:  lsr     w0, w22, #1
    cmp     w23, w0
    b.le    1f
    mov     w23, w0
1:  // faixa central vertical
    add     w0, w19, w23
    mov     w1, w20
    sub     w2, w21, w23
    sub     w2, w2, w23
    mov     w3, w22
    mov     w4, w24
    bl      fill_rect
    // laterais
    mov     w0, w19
    add     w1, w20, w23
    mov     w2, w23
    sub     w3, w22, w23
    sub     w3, w3, w23
    mov     w4, w24
    bl      fill_rect
    add     w0, w19, w21
    sub     w0, w0, w23
    add     w1, w20, w23
    mov     w2, w23
    sub     w3, w22, w23
    sub     w3, w3, w23
    mov     w4, w24
    bl      fill_rect
    // cantos: centros (x+r,y+r) (x+w-r-1,y+r) (x+r,y+h-r-1) ...
    add     w25, w19, w23           // cx esquerdo
    add     w26, w19, w21
    sub     w26, w26, w23
    sub     w26, w26, #1            // cx direito
    mov     w0, w25
    add     w1, w20, w23
    mov     w2, w23
    mov     w3, w24
    bl      fill_circle
    mov     w0, w26
    add     w1, w20, w23
    mov     w2, w23
    mov     w3, w24
    bl      fill_circle
    mov     w0, w25
    add     w1, w20, w22
    sub     w1, w1, w23
    sub     w1, w1, #1
    mov     w2, w23
    mov     w3, w24
    bl      fill_circle
    mov     w0, w26
    add     w1, w20, w22
    sub     w1, w1, w23
    sub     w1, w1, #1
    mov     w2, w23
    mov     w3, w24
    bl      fill_circle
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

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
// (interpolacao linear por linha, canal a canal)
gradient_rect:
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
    mov     w23, w4                 // topo
    mov     w24, w5                 // fundo
    sub     w26, w22, #1            // den = h-1
    cmp     w26, #1
    b.ge    1f
    mov     w26, #1
1:  mov     w25, #0                 // i
gr_row:
    cmp     w25, w22
    b.ge    gr_done
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    mov     w3, w26
    mov     w4, #16
    bl      grad_chan
    mov     w27, w0
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    mov     w3, w26
    mov     w4, #8
    bl      grad_chan
    mov     w28, w0
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    mov     w3, w26
    mov     w4, #0
    bl      grad_chan
    lsl     w27, w27, #16
    lsl     w28, w28, #8
    orr     w27, w27, w28
    orr     w4, w27, w0             // cor da linha
    mov     w0, w19
    add     w1, w20, w25
    mov     w2, w21
    mov     w3, #1
    bl      fill_rect
    add     w25, w25, #1
    b       gr_row
gr_done:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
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
1:  ldr     x0, =draw_off_x
    ldr     w0, [x0]
    add     w19, w19, w0
    ldr     x0, =draw_off_y
    ldr     w0, [x0]
    add     w20, w20, w0
    cmp     w21, #0
    b.le    9f
    cmp     w22, #0
    b.le    9f
    mov     w25, #0
    mov     w26, #0
    mov     w27, #FB_WIDTH
    mov     w28, #FB_HEIGHT
    ldr     x0, =clip_on
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x0, =clip_x0
    ldr     w25, [x0]
    ldr     x0, =clip_y0
    ldr     w26, [x0]
    ldr     x0, =clip_x1
    ldr     w27, [x0]
    ldr     x0, =clip_y1
    ldr     w28, [x0]
2:  cmp     w25, #0
    csel    w25, wzr, w25, lt
    cmp     w26, #0
    csel    w26, wzr, w26, lt
    cmp     w27, #FB_WIDTH
    mov     w0, #FB_WIDTH
    csel    w27, w0, w27, gt
    cmp     w28, #FB_HEIGHT
    mov     w0, #FB_HEIGHT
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
    ldr     x0, =fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    str     x0, [sp, #80]
    ldr     x0, =fb_pitch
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
// Linhas com inset circular; pixel de cada extremidade com
// metade do alpha (borda suave).
blend_rounded_rect:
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
    mov     w25, w6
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
    sub     w0, w22, #1
    sub     w0, w0, w26
    cmp     w26, w0
    csel    w0, w26, w0, lt         // dist. a borda mais perto
    mov     w1, w23
    bl      rr_inset
    mov     w27, w0                 // inset
    sub     w28, w21, w27
    sub     w28, w28, w27           // largura da linha
    cmp     w28, #0
    b.le    3f
    add     w0, w19, w27
    add     w1, w20, w26
    mov     w2, w28
    mov     w3, #1
    mov     w4, w24
    mov     w5, w25
    bl      blend_rect
    cbz     w27, 3f
    lsr     w3, w25, #1
    add     w0, w19, w27
    sub     w0, w0, #1
    add     w1, w20, w26
    mov     w2, w24
    bl      blend_pixel
    add     w0, w19, w21
    sub     w0, w0, w27
    add     w1, w20, w26
    mov     w2, w24
    lsr     w3, w25, #1
    bl      blend_pixel
3:  add     w26, w26, #1
    b       2b
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// gradient_rounded_rect: w0=x w1=y w2=w w3=h w4=raio
//                        w5=cor topo w6=cor fundo
// Gradiente vertical linha a linha com cantos circulares e
// extremidades misturadas (AA).
gradient_rounded_rect:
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
    // cor da linha (grad_chan por canal)
    sub     w28, w22, #1
    cmp     w28, #1
    b.ge    3f
    mov     w28, #1
3:  mov     w0, w24
    mov     w1, w25
    mov     w2, w26
    mov     w3, w28
    mov     w4, #16
    bl      grad_chan
    lsl     w0, w0, #16
    str     w0, [sp, #80]
    mov     w0, w24
    mov     w1, w25
    mov     w2, w26
    mov     w3, w28
    mov     w4, #8
    bl      grad_chan
    lsl     w0, w0, #8
    ldr     w1, [sp, #80]
    orr     w0, w0, w1
    str     w0, [sp, #80]
    mov     w0, w24
    mov     w1, w25
    mov     w2, w26
    mov     w3, w28
    mov     w4, #0
    bl      grad_chan
    ldr     w1, [sp, #80]
    orr     w27, w0, w1             // cor da linha
    sub     w0, w22, #1
    sub     w0, w0, w26
    cmp     w26, w0
    csel    w0, w26, w0, lt
    mov     w1, w23
    bl      rr_inset
    str     w0, [sp, #84]           // inset
    sub     w2, w21, w0
    sub     w2, w2, w0
    cmp     w2, #0
    b.le    4f
    add     w0, w19, w0
    add     w1, w20, w26
    mov     w3, #1
    mov     w4, w27
    bl      fill_rect
    ldr     w0, [sp, #84]
    cbz     w0, 4f
    add     w0, w19, w0
    sub     w0, w0, #1
    add     w1, w20, w26
    mov     w2, w27
    mov     w3, #120
    bl      blend_pixel
    ldr     w0, [sp, #84]
    add     w0, w19, w21
    ldr     w1, [sp, #84]
    sub     w0, w0, w1
    add     w1, w20, w26
    mov     w2, w27
    mov     w3, #120
    bl      blend_pixel
4:  add     w26, w26, #1
    b       2b
9:  ldr     x30, [sp, #96]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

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
// Sombra suave em duas camadas translucidas deslocadas.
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
    add     w0, w19, #1
    add     w1, w20, #5
    add     w2, w21, #2
    mov     w3, w22
    mov     w4, w23
    ldr     w5, =0x00041C26
    mov     w6, #18
    bl      blend_rounded_rect
    add     w0, w19, #1
    add     w1, w20, #3
    mov     w2, w21
    mov     w3, w22
    mov     w4, w23
    ldr     w5, =0x00041C26
    mov     w6, #32
    bl      blend_rounded_rect
    ldr     x30, [sp, #64]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// icon_tile: w0=x w1=y w2=tamanho w3=raio w4=cor topo w5=cor fundo
// Azulejo de icone moderno: sombra suave + gradiente vertical
// arredondado + brilho superior translucido + sombra inferior
// interior + fio de luz no topo.
icon_tile:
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
    mov     w24, w5
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w21
    mov     w4, w22
    bl      soft_shadow_rounded
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w21
    mov     w4, w22
    mov     w5, w23
    mov     w6, w24
    bl      gradient_rounded_rect
    // brilho superior (metade de cima, branco translucido)
    add     w0, w19, #3
    add     w1, w20, #2
    sub     w2, w21, #6
    lsr     w3, w21, #1
    sub     w3, w3, #4
    sub     w4, w22, #3
    ldr     w5, =0x00FFFFFF
    mov     w6, #44
    bl      blend_rounded_rect
    // sombra interior inferior
    add     w0, w19, #4
    add     w1, w20, w21
    lsr     w3, w21, #2
    sub     w1, w1, w3
    sub     w1, w1, #2
    sub     w2, w21, #8
    sub     w4, w22, #4
    ldr     w5, =0x00000000
    mov     w6, #30
    bl      blend_rounded_rect
    // fio de luz no topo
    add     w0, w19, w22
    add     w1, w20, #1
    sub     w2, w21, w22
    sub     w2, w2, w22
    mov     w3, #1
    ldr     w4, =0x00FFFFFF
    mov     w5, #90
    bl      blend_rect
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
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

// draw_text_xy: w0=x w1=y x2=string w3=cor w4=fundo (escala 1, 8x16)

// ============================================================
// Tipografia moderna (v0.6.2): DejaVu Sans proporcional com
// anti-aliasing (font_prop.inc, gerado por tools/make_font.py;
// licenca em licences/DejaVu-LICENSE.txt). Tamanhos:
// 0=pequeno 12px, 1=corpo 15px, 2=titulo 21px Bold.
// ASCII + Latin-1 (acentos). A fonte bitmap 8x16 fica so
// para terminal/editor (draw_text_mono_*).
// ============================================================
// font_p_tables: w0=tamanho -> x0=adv x1=off x2=bmp w3=altura
font_p_tables:
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    ldr     x0, =font_p0_adv
    ldr     x1, =font_p0_off
    ldr     x2, =font_p0_bmp
    ldr     x3, =font_p0_h
    ldr     w3, [x3]
    ret
1:  ldr     x0, =font_p1_adv
    ldr     x1, =font_p1_off
    ldr     x2, =font_p1_bmp
    ldr     x3, =font_p1_h
    ldr     w3, [x3]
    ret
2:  ldr     x0, =font_p2_adv
    ldr     x1, =font_p2_off
    ldr     x2, =font_p2_bmp
    ldr     x3, =font_p2_h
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

// text_width_p: x0=str w1=tamanho -> w0=largura px
text_width_p:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w0, w1
    bl      font_p_tables
    mov     x20, x0                 // adv
    mov     w21, #0                 // total
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    bl      font_p_index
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
// y = topo da caixa de ascendente. Alfa por pixel (blend).
draw_text_p:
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
    ldrb    w0, [x21], #1
    cbz     w0, dtp_done
    bl      font_p_index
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
    ldr     x4, =draw_off_x
    ldr     w4, [x4]
    add     w0, w0, w4
    cmp     w0, #0
    b.lt    dtp_skip
    cmp     w0, #FB_WIDTH
    b.ge    dtp_skip
    ldr     w1, [sp, #88]
    add     w1, w20, w1
    ldr     x4, =draw_off_y
    ldr     w4, [x4]
    add     w1, w1, w4
    cmp     w1, #0
    b.lt    dtp_skip
    cmp     w1, #FB_HEIGHT
    b.ge    dtp_skip
    ldr     x4, =clip_on
    ldr     w4, [x4]
    cbz     w4, 3f
    ldr     x4, =clip_x0
    ldr     w4, [x4]
    cmp     w0, w4
    b.lt    dtp_skip
    ldr     x4, =clip_x1
    ldr     w4, [x4]
    cmp     w0, w4
    b.ge    dtp_skip
    ldr     x4, =clip_y0
    ldr     w4, [x4]
    cmp     w1, w4
    b.lt    dtp_skip
    ldr     x4, =clip_y1
    ldr     w4, [x4]
    cmp     w1, w4
    b.ge    dtp_skip
3:  ldr     x4, =fb_ptr
    ldr     x4, [x4]
    cbz     x4, dtp_skip
    ldr     x5, =fb_pitch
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
    ldr     x0, =draw_off_x
    ldr     w0, [x0]
    add     w19, w19, w0
    ldr     x0, =draw_off_y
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
    ldr     x25, =font_data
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
    cmp     w7, #FB_WIDTH
    b.ge    3f
    add     w7, w20, w26
    cmp     w7, #0
    b.lt    3f
    cmp     w7, #FB_HEIGHT
    b.ge    3f
    ldr     x5, =clip_on
    ldr     w5, [x5]
    cbz     w5, 4f
    add     w7, w19, w1
    ldr     x5, =clip_x0
    ldr     w5, [x5]
    cmp     w7, w5
    b.lt    3f
    ldr     x5, =clip_x1
    ldr     w5, [x5]
    cmp     w7, w5
    b.ge    3f
    add     w7, w20, w26
    ldr     x5, =clip_y0
    ldr     w5, [x5]
    cmp     w7, w5
    b.lt    3f
    ldr     x5, =clip_y1
    ldr     w5, [x5]
    cmp     w7, w5
    b.ge    3f
4:  ldr     x5, =fb_ptr
    ldr     x5, [x5]
    cbz     x5, draw_text_done
    ldr     x6, =fb_pitch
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
    ldr     x25, =font_data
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

// draw_window: w0=x w1=y w2=w w3=h x4=titulo w5=cor titulo
//              w6=cor clara do titulo (gradiente claro -> w5)
draw_window:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0                 // x
    mov     w20, w1                 // y
    mov     w21, w2                 // w
    mov     w22, w3                 // h
    mov     x23, x4                 // titulo
    mov     w24, w5                 // cor titulo (escura)
    mov     w25, w6                 // cor titulo (clara)
    // sombra suave em camadas
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    bl      soft_shadow_rounded
    // moldura
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    ldr     w5, =GUI_WIN_BORDER
    bl      fill_rounded_rect
    // corpo
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w21, #2
    sub     w3, w22, #2
    mov     w4, #13
    ldr     w5, =GUI_WIN_BODY
    bl      fill_rounded_rect
    // barra de titulo em gradiente (cantos superiores)
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w21, #2
    mov     w3, #34
    mov     w4, #13
    mov     w5, w25
    mov     w6, w24
    bl      gradient_rounded_rect
    add     w0, w19, #1
    add     w1, w20, #27
    sub     w2, w21, #2
    mov     w3, #8
    ldr     w4, =GUI_WIN_BODY
    bl      fill_rect
    // brilho superior + separador fino ambar
    add     w0, w19, #8
    add     w1, w20, #2
    sub     w2, w21, #16
    mov     w3, #12
    mov     w4, #6
    ldr     w5, =0x00FFFFFF
    mov     w6, #34
    bl      blend_rounded_rect
    add     w0, w19, #1
    add     w1, w20, #27
    sub     w2, w21, #2
    mov     w3, #1
    ldr     w4, =GUI_ACCENT2
    bl      fill_rect
    // titulo (sombra + branco, transparente sobre o gradiente)
    add     w0, w19, #17
    add     w1, w20, #6
    mov     x2, x23
    ldr     w3, =GUI_WIN_BORDER
    bl      draw_text_t
    add     w0, w19, #16
    add     w1, w20, #5
    mov     x2, x23
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    // botoes circulares: minimizar (ambar, -), maximizar/
    // restaurar (verde, quadrado), fechar (coral, X).
    // Hit-test 28x28 cada, da direita: fechar/max/min.
    // win_draw_max!=0 desenha icone de restaurar.
    add     w27, w20, #14           // cy
    // minimizar
    add     w26, w19, w21
    sub     w26, w26, #70
    mov     w0, w26
    add     w1, w27, #1
    mov     w2, #11
    ldr     w3, =0x00B96A1E
    bl      fill_circle
    mov     w0, w26
    mov     w1, w27
    mov     w2, #11
    ldr     w3, =GUI_ACCENT2
    bl      fill_circle
    sub     w0, w26, #5
    add     w1, w27, #3
    mov     w2, #10
    mov     w3, #3
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    // maximizar / restaurar
    add     w26, w19, w21
    sub     w26, w26, #42
    mov     w0, w26
    add     w1, w27, #1
    mov     w2, #11
    ldr     w3, =0x00145A3A
    bl      fill_circle
    mov     w0, w26
    mov     w1, w27
    mov     w2, #11
    ldr     w3, =0x001E7A4F
    bl      fill_circle
    ldr     x0, =win_draw_max
    ldr     w0, [x0]
    cbnz    w0, 1f
    sub     w0, w26, #5
    sub     w1, w27, #5
    mov     w2, #10
    mov     w3, #10
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    sub     w0, w26, #3
    sub     w1, w27, #3
    mov     w2, #6
    mov     w3, #6
    ldr     w4, =0x001E7A4F
    bl      fill_rect
    b       2f
1:  // restaurar: dois quadrados sobrepostos
    sub     w0, w26, #2
    sub     w1, w27, #6
    mov     w2, #8
    mov     w3, #8
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    sub     w0, w26, #6
    sub     w1, w27, #2
    mov     w2, #8
    mov     w3, #8
    ldr     w4, =0x001E7A4F
    bl      fill_rect
    sub     w0, w26, #6
    sub     w1, w27, #2
    mov     w2, #8
    mov     w3, #2
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    sub     w0, w26, #6
    add     w1, w27, #4
    mov     w2, #8
    mov     w3, #2
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    sub     w0, w26, #6
    sub     w1, w27, #2
    mov     w2, #2
    mov     w3, #8
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    add     w0, w26, #0
    sub     w1, w27, #2
    mov     w2, #2
    mov     w3, #8
    ldr     w4, =GUI_WHITE
    bl      fill_rect
2:  // fechar
    add     w26, w19, w21
    sub     w26, w26, #14           // cx
    mov     w0, w26
    add     w1, w27, #1
    mov     w2, #11
    ldr     w3, =GUI_CLOSE_DARK
    bl      fill_circle
    mov     w0, w26
    mov     w1, w27
    mov     w2, #11
    ldr     w3, =GUI_CLOSE
    bl      fill_circle
    mov     w0, w26
    sub     w1, w27, #5
    mov     w2, #5
    ldr     w3, =0x00E87A64
    bl      fill_circle
    sub     w0, w26, #4
    sub     w1, w27, #8
    ldr     x2, =gui_str_x
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    // grip de redimensionar: 3 diagonais no canto inferior direito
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
    ldr     w4, =0x009FB0B4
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

gui_draw_desktop:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // gradiente vertical conforme o tema (Configuracoes>Aspeto)
    ldr     x0, =cfg_theme
    ldr     w0, [x0]
    cmp     w0, #2
    b.le    1f
    mov     w0, #0
1:  ldr     x1, =desk_themes
    lsl     w0, w0, #4
    add     x1, x1, w0, uxtw
    ldr     w19, [x1]               // topo
    ldr     w20, [x1, #4]           // fundo
    ldr     w21, [x1, #8]           // anel
    ldr     w22, [x1, #12]          // disco
    mov     w0, #0
    mov     w1, #0
    mov     w2, #FB_WIDTH
    mov     w3, #FB_HEIGHT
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
    ldr     w3, =GUI_ACCENT2
    bl      fill_circle
    mov     w0, #820
    mov     w1, #330
    mov     w2, #3
    ldr     w3, =GUI_ACCENT_L
    bl      fill_circle
    mov     w0, #180
    mov     w1, #640
    mov     w2, #4
    ldr     w3, =GUI_ACCENT2
    bl      fill_circle
    // marca no canto superior direito
    ldr     x0, =gui_str_brand
    mov     w1, #2
    bl      text_width_p
    mov     w1, #992
    sub     w0, w1, w0
    mov     w1, #30
    ldr     x2, =gui_str_brand
    ldr     w3, =GUI_WHITE
    bl      draw_text_title
    ldr     x0, =gui_str_brand2
    bl      text_width
    mov     w1, #992
    sub     w0, w1, w0
    mov     w1, #62
    ldr     x2, =gui_str_brand2
    ldr     w3, =GUI_MUTED
    bl      draw_text_t
    bl      apps_draw_all
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// Relogio = uptime mm:ss em capsula no dock (apps.S)
gui_draw_clock:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #32]
    str     x30, [sp, #48]
    sub     sp, sp, #32
    bl      uptime_seconds          // x0
    mov     x19, x0
    ldr     x0, =gui_last_clock
    str     w19, [x0]
    // capsula do relogio a direita dentro do dock
    // (x calculado por dock_rebuild: dock_clock_x)
    ldr     x0, =dock_clock_x
    ldr     w23, [x0]
    mov     w0, w23
    mov     w1, #700
    mov     w2, #128
    mov     w3, #44
    mov     w4, #22
    ldr     w5, =GUI_TEAL_L
    bl      fill_rounded_rect
    add     w0, w23, #2
    mov     w1, #702
    mov     w2, #124
    mov     w3, #40
    mov     w4, #20
    ldr     w5, =0x000B3542
    bl      fill_rounded_rect
    // construir "UP mm:ss" em sp
    mov     x20, sp
    mov     w0, #'U'
    strb    w0, [x20]
    mov     w0, #'P'
    strb    w0, [x20, #1]
    mov     w0, #' '
    strb    w0, [x20, #2]
    mov     x0, #60
    udiv    x21, x19, x0            // minutos
    msub    x22, x21, x0, x19       // segundos
    mov     x0, #10
    udiv    x1, x21, x0
    msub    x2, x1, x0, x21
    add     w1, w1, #'0'
    strb    w1, [x20, #3]
    add     w2, w2, #'0'
    strb    w2, [x20, #4]
    mov     w0, #':'
    strb    w0, [x20, #5]
    mov     x0, #10
    udiv    x1, x22, x0
    msub    x2, x1, x0, x22
    add     w1, w1, #'0'
    strb    w1, [x20, #6]
    add     w2, w2, #'0'
    strb    w2, [x20, #7]
    strb    wzr, [x20, #8]
    add     w0, w23, #28
    mov     w1, #714
    mov     x2, x20
    ldr     w3, =GUI_WHITE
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
    ldr     x0, =fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    ldr     x1, =fb_pitch
    ldr     w1, [x1]
    ldr     x2, =mouse_y
    ldr     w2, [x2]
    mul     w2, w2, w1
    add     x0, x0, x2
    ldr     x2, =mouse_x
    ldr     w2, [x2]
    add     x0, x0, w2, uxtw #2
    ldr     x3, =cursor_bg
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
    ldr     x0, =fb_ptr
    ldr     x0, [x0]
    cbz     x0, 9f
    ldr     x1, =fb_pitch
    ldr     w1, [x1]
    ldr     x2, =cursor_saved_y
    ldr     w2, [x2]
    mul     w2, w2, w1
    add     x0, x0, x2
    ldr     x2, =cursor_saved_x
    ldr     w2, [x2]
    add     x0, x0, w2, uxtw #2
    ldr     x3, =cursor_bg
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
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #32]
    bl      cursor_save
    ldr     x0, =mouse_x
    ldr     w0, [x0]
    ldr     x1, =cursor_saved_x
    str     w0, [x1]
    ldr     x0, =mouse_y
    ldr     w0, [x0]
    ldr     x1, =cursor_saved_y
    str     w0, [x1]
    // sombra suave AA (blend) deslocada 2px
    mov     w22, #0
1:  cmp     w22, #19
    b.ge    2f
    ldr     x21, =cursor_bitmap
    ldrh    w23, [x21, w22, uxtw #1]
    mov     w24, #0
3:  cmp     w24, #12
    b.ge    4f
    mov     w0, #11
    sub     w0, w0, w24
    lsr     w1, w23, w0
    and     w1, w1, #1
    cbz     w1, 5f
    ldr     x0, =mouse_x
    ldr     w0, [x0]
    add     w0, w0, w24
    add     w0, w0, #2
    ldr     x1, =mouse_y
    ldr     w1, [x1]
    add     w1, w1, w22
    add     w1, w1, #2
    ldr     w2, =GUI_WIN_SHADOW
    mov     w3, #110
    bl      blend_pixel
5:  add     w24, w24, #1
    b       3b
4:  add     w22, w22, #1
    b       1b
2:  // desenhar seta: cada linha, mascara de 12 bits (bit11 = esquerda)
    ldr     x19, =fb_ptr
    ldr     x19, [x19]
    cbz     x19, cursor_draw_done
    ldr     x0, =fb_pitch
    ldr     w20, [x0]
    ldr     x0, =mouse_y
    ldr     w0, [x0]
    mul     w0, w0, w20
    add     x19, x19, x0
    ldr     x0, =mouse_x
    ldr     w0, [x0]
    add     x19, x19, w0, uxtw #2
    ldr     x21, =cursor_bitmap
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
    // bordo preto se vizinho fora da mascara, senao branco:
    // simplificacao: primeira coluna/linha a preto
    cbz     w24, cursor_black
    cbz     w22, cursor_black
    ldr     w2, =GUI_WHITE
    b       cursor_px
cursor_black:
    ldr     w2, =GUI_BLACK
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
    ldr     x30, [sp, #32]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// gui_move: w0=dx w1=dy (com sinal)
gui_move:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    mov     w20, w1
    bl      cursor_restore
    ldr     x0, =mouse_x
    ldr     w1, [x0]
    add     w1, w1, w19
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  cmp     w1, #1008
    b.le    1f
    mov     w1, #1008
1:  str     w1, [x0]
    ldr     x0, =mouse_y
    ldr     w1, [x0]
    add     w1, w1, w20
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  cmp     w1, #744
    b.le    1f
    mov     w1, #744
1:  str     w1, [x0]
    bl      wm_mouse_move           // arrastar/redimensionar?
    cbnz    w0, 1f
    bl      dock_hover_update       // magnificacao estilo macOS
1:  bl      cursor_draw
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

gui_main:
    stp     x29, x30, [sp, #-32]!
    str     x19, [sp, #16]
    ldr     x0, =gui_active
    mov     w1, #1
    str     w1, [x0]
    bl      apps_init_state
    mov     w1, #512
    ldr     x0, =mouse_x
    str     w1, [x0]
    mov     w1, #384
    ldr     x0, =mouse_y
    str     w1, [x0]
    bl      gui_draw_desktop
    bl      cursor_draw
    ldr     x0, =gui_ready
    mov     w1, #1
    str     w1, [x0]
gui_loop:
    // contadores p/ estimativa de CPU do Monitor (apps.S):
    // total de iteracoes vs iteracoes sem trabalho (idle)
    ldr     x0, =gui_total_iters
    ldr     x1, [x0]
    add     x1, x1, #1
    str     x1, [x0]
    bl      wm_periodic_tick        // media/mail tick + animacao
    bl      uptime_seconds
    ldr     x1, =gui_last_clock
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    gui_input
    bl      apps_tick
gui_input:
    ldr     x0, =cfg_net_on
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      net_poll
1:  bl      usb_poll_gui
    bl      uart_try_getc
    cmp     w0, #0
    b.ge    1f
    ldr     x0, =gui_idle_iters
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
    ldr     x19, =200000
1:  bl      uart_try_getc
    cmp     w0, #0
    b.ge    2f
    subs    x19, x19, #1
    b.ne    1b
    mov     w0, #27
    bl      gui_key
    b       gui_loop
2:  cmp     w0, #'['
    b.ne    gui_loop
    ldr     x19, =200000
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
    b       gui_loop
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
    ldr     x0, =gui_ready
    str     wzr, [x0]
    ldr     x0, =gui_active
    str     wzr, [x0]
    bl      fb_clear
    ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

.section .rodata,"a",@progbits
gui_str_x:      .asciz "X"
gui_str_win1:   .asciz "Terminal"
gui_str_win1a:  .asciz "PiOS-ASM v0.6.2 - GUI em assembly"
gui_str_win1b:  .asciz "m mover janela - r redimensionar - z min - x max"
gui_str_win1c:  .asciz "Ctrl-T ou ` : alternar apps (alt+tab serie)"
gui_str_win1d:  .asciz "Dock em baixo; l gaveta; espaco clica; q sai."
gui_str_win2:   .asciz "Sobre"
gui_str_win2a:  .asciz "Raspberry Pi 3, AArch64, sem C."
gui_str_win2b:  .asciz "SD + sistema de ficheiros: sdinfo,"
gui_str_win2c:  .asciz "mbr, ls, cat.  USB: comando usb."
gui_str_start:  .asciz "PiOS"
desk_themes:    // topo, fundo, anel, disco por tema
    .word 0x000E4A5A, 0x00041C26, 0x00155E70, 0x000A3542
    .word 0x0014203A, 0x00060A18, 0x00223A5E, 0x000E1A30
    .word 0x005A3410, 0x00240F04, 0x007A4A1E, 0x003E2208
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
gui_ready:      .word 0
.align 3
gui_total_iters: .quad 0
gui_idle_iters:  .quad 0
