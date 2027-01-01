.section .text,"ax",@progbits
// ============================================================
// Ficheiros (app 18) + Lixeira (app 19) - v0.6.2
// Lista o PiOSFS (particao 2), abre com a app adequada,
// duplica e apaga para a lixeira. Lixeira: entradas renomeadas
// com prefixo ".lixo/" no PiOSFS v2 (nome original guardado
// no resto do nome; max. 25 carateres de nome original).
// Restaurar = renomear de volta; esvaziar = apagar de vez
// (com confirmacao). Sem pastas: o PiOSFS e plano.
// ============================================================

.equ FM_MAX, 64
.equ FM_ENT, 40                  // nome[32] + tamanho + pad

// fm_refresh/trash_refresh: reler tabela e encher as caches
// (ficheiros normais e .lixo/*), usado/livre. Sem SD: listas
// vazias e fm_ok=0 (a app mostra o erro, nao bloqueia).
files_refresh:
trash_refresh:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    ldr     x0, =fm_count
    str     wzr, [x0]
    ldr     x0, =tr_count
    str     wzr, [x0]
    ldr     x0, =fm_ok
    str     wzr, [x0]
    bl      fs_mount
    cbnz    w0, 9f
    mov     w1, #1
    ldr     x0, =fm_ok
    str     w1, [x0]
    ldr     x19, =fs_table
    ldr     x0, =fs_slots
    ldr     w20, [x0]               // slots restantes
1:  cbz     w20, 5f
    ldrb    w0, [x19]
    cbz     w0, 4f
    mov     x0, x19
    bl      fm_is_trash_name
    cbz     w0, 2f
    ldr     x0, =tr_count
    ldr     w21, [x0]
    cmp     w21, #FM_MAX
    b.ge    4f
    ldr     x22, =tr_entries
    mov     w0, #FM_ENT
    mul     w0, w21, w0
    add     x22, x22, w0, uxtw
    add     w21, w21, #1
    ldr     x0, =tr_count
    str     w21, [x0]
    b       3f
2:  ldr     x0, =fm_count
    ldr     w21, [x0]
    cmp     w21, #FM_MAX
    b.ge    4f
    ldr     x22, =fm_entries
    mov     w0, #FM_ENT
    mul     w0, w21, w0
    add     x22, x22, w0, uxtw
    add     w21, w21, #1
    ldr     x0, =fm_count
    str     w21, [x0]
3:  mov     w0, #0
6:  cmp     w0, #32
    b.ge    7f
    ldrb    w1, [x19, x0]
    strb    w1, [x22, x0]
    add     w0, w0, #1
    b       6b
7:  ldr     w0, [x19, #32]
    str     w0, [x22, #32]
4:  add     x19, x19, #64
    sub     w20, w20, #1
    b       1b
5:  // usado/livre pelo bitmap (v2) em KB
    ldr     x0, =fs_total_blocks
    ldr     w19, [x0]
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    8f
    ldr     x20, =fs_bitmap
    mov     w21, #0                 // blocos usados
    mov     w22, #0                 // bloco i
1:  cmp     w22, w19
    b.ge    2f
    lsr     w0, w22, #3
    ldrb    w0, [x20, x0]
    and     w1, w22, #7
    lsr     w0, w0, w1
    and     w0, w0, #1
    add     w21, w21, w0
    add     w22, w22, #1
    b       1b
2:  lsr     w0, w21, #1
    ldr     x1, =fm_used_kb
    str     w0, [x1]
    sub     w0, w19, w21
    lsr     w0, w0, #1
    ldr     x1, =fm_free_kb
    str     w0, [x1]
    b       9f
8:  ldr     x0, =fm_used_kb
    str     wzr, [x0]
    lsr     w0, w19, #1
    ldr     x1, =fm_free_kb
    str     w0, [x1]
9:  // manter selecoes dentro dos limites
    ldr     x0, =fm_count
    ldr     w0, [x0]
    ldr     x1, =fm_sel
    ldr     w2, [x1]
    cmp     w2, w0
    b.lt    1f
    sub     w2, w0, #1
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  str     w2, [x1]
    ldr     x0, =tr_count
    ldr     w0, [x0]
    ldr     x1, =tr_sel
    ldr     w2, [x1]
    cmp     w2, w0
    b.lt    1f
    sub     w2, w0, #1
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  str     w2, [x1]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fm_is_trash_name: x0=nome -> w0=1 se comeca por ".lixo/"
fm_is_trash_name:
    ldr     x1, =str_trash_prefix
    mov     w2, #0
1:  cmp     w2, #6
    b.ge    2f
    ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    3f
    add     w2, w2, #1
    b       1b
2:  mov     w0, #1
    ret
3:  mov     w0, #0
    ret

trash_count_cached:
    ldr     x0, =tr_count
    ldr     w0, [x0]
    ret

// fm_entry: w0=indice w1=1 lixeira -> x0=entrada ou 0
fm_entry:
    cbz     w1, 1f
    ldr     x2, =tr_count
    ldr     w2, [x2]
    cmp     w0, w2
    b.ge    9f
    ldr     x2, =tr_entries
    b       2f
1:  ldr     x2, =fm_count
    ldr     w2, [x2]
    cmp     w0, w2
    b.ge    9f
    ldr     x2, =fm_entries
2:  mov     w3, #FM_ENT
    mul     w0, w0, w3
    add     x0, x2, w0, uxtw
    ret
9:  mov     x0, #0
    ret

// fm_ext_is: x0=nome x1=extensao (sem ponto) -> w0=1 se igual
// (insensivel a maiusculas)
fm_ext_is:
    mov     x2, #0                  // ultimo ponto
    mov     w3, #0
1:  ldrb    w4, [x0, x3]
    cbz     w4, 2f
    cmp     w4, #'.'
    b.ne    3f
    add     x2, x0, x3
    add     x2, x2, #1
3:  add     w3, w3, #1
    b       1b
2:  cbz     x2, 9f
    mov     w3, #0
4:  ldrb    w4, [x2, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, #'A'
    b.lt    5f
    cmp     w4, #'Z'
    b.gt    5f
    add     w4, w4, #32
5:  cmp     w4, w5
    b.ne    9f
    cbz     w4, 8f
    add     w3, w3, #1
    b       4b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// fm_type: x0=nome -> w0=app para abrir ou -1, x1=tipo (str)
fm_type:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    ldr     x20, =fm_ext_table
1:  ldr     x1, [x20]
    cbz     x1, 9f
    mov     x0, x19
    bl      fm_ext_is
    cbnz    w0, 2f
    add     x20, x20, #24
    b       1b
2:  ldr     w0, [x20, #16]
    ldr     x1, [x20, #8]
    b       8f
9:  mov     w0, #-1
    ldr     x1, =str_type_file
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fm_set_status: x0=string
fm_set_status:
    ldr     x1, =fm_status
    str     x0, [x1]
    ret
tr_set_status:
    ldr     x1, =tr_status
    str     x0, [x1]
    ret

// ---------- desenho partilhado (moderno, v0.6.2) ----------
// fm_kind: x0=nome -> w0=tipo p/ icone (0 desc. 1 texto
// 2 imagem 3 audio 4 midi 5 video 6 folha 7 slides 8 config)
fm_kind:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    ldr     x1, =ext_cfg
    bl      fm_ext_is
    cbnz    w0, 8f
    mov     x0, x19
    bl      fm_type                 // w0=app ou -1
    cmp     w0, #APP_EDITOR
    b.eq    1f
    cmp     w0, #APP_IMAGES
    b.eq    2f
    cmp     w0, #APP_MUSIC
    b.eq    3f
    cmp     w0, #APP_MIDI
    b.eq    4f
    cmp     w0, #APP_VIDEO
    b.eq    5f
    cmp     w0, #APP_SHEET
    b.eq    6f
    cmp     w0, #APP_SLIDES
    b.eq    7f
    mov     w0, #0
    b       9f
1:  mov     w0, #1
    b       9f
2:  mov     w0, #2
    b       9f
3:  mov     w0, #3
    b       9f
4:  mov     w0, #4
    b       9f
5:  mov     w0, #5
    b       9f
6:  mov     w0, #6
    b       9f
7:  mov     w0, #7
    b       9f
8:  mov     w0, #8
9:  ldp     x19, x30, [sp], #16
    ret

// fm_type_icon: w0=x w1=y w2=tipo (22x22, desenhado por codigo)
fm_type_icon:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    ldr     x0, =fm_kind_colors
    ldr     w4, [x0, w21, uxtw #2]
    add     x0, x0, #36
    ldr     w5, [x0, w21, uxtw #2]
    mov     w0, w19
    mov     w1, w20
    mov     w2, #22
    mov     w3, #6
    bl      icon_tile
    add     w22, w19, #11           // cx
    cmp     w21, #1
    b.eq    ft_text
    cmp     w21, #2
    b.eq    ft_image
    cmp     w21, #3
    b.eq    ft_audio
    cmp     w21, #4
    b.eq    ft_midi
    cmp     w21, #5
    b.eq    ft_video
    cmp     w21, #6
    b.eq    ft_sheet
    cmp     w21, #7
    b.eq    ft_slides
    cmp     w21, #8
    b.eq    ft_config
    // desconhecido: ?
    sub     w0, w22, #4
    add     w1, w20, #3
    ldr     x2, =str_fm_q
    ldr     w3, =GUI_WHITE
    bl      draw_text_t
    b       ft_done
ft_text:
    add     w0, w19, #6
    add     w1, w20, #4
    mov     w2, #10
    mov     w3, #14
    mov     w4, #2
    ldr     w5, =GUI_WHITE
    bl      fill_rounded_rect
    add     w0, w19, #8
    add     w1, w20, #7
    mov     w2, #6
    mov     w3, #2
    ldr     w4, =COL_GREY
    bl      fill_rect
    add     w0, w19, #8
    add     w1, w20, #11
    mov     w2, #6
    mov     w3, #2
    ldr     w4, =COL_GREY
    bl      fill_rect
    b       ft_done
ft_image:
    add     w0, w19, #15
    add     w1, w20, #7
    mov     w2, #3
    ldr     w3, =COL_AMBER_L
    bl      fill_circle
    mov     w0, w22
    add     w1, w20, #9
    mov     w2, #7
    mov     w3, #9
    ldr     w4, =GUI_WHITE
    bl      fill_tri_up
    b       ft_done
ft_audio:
    add     w0, w19, #13
    add     w1, w20, #4
    mov     w2, #3
    mov     w3, #11
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    add     w0, w19, #9
    add     w1, w20, #15
    mov     w2, #4
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    add     w0, w19, #13
    add     w1, w20, #4
    add     w2, w19, #18
    add     w3, w20, #7
    ldr     w4, =COL_AMBER_L
    bl      draw_line
    b       ft_done
ft_midi:
    add     w0, w19, #4
    add     w1, w20, #6
    mov     w2, #14
    mov     w3, #10
    mov     w4, #2
    ldr     w5, =GUI_WHITE
    bl      fill_rounded_rect
    add     w0, w19, #7
    add     w1, w20, #6
    mov     w2, #3
    mov     w3, #7
    ldr     w4, =GUI_BLACK
    bl      fill_rect
    add     w0, w19, #12
    add     w1, w20, #6
    mov     w2, #3
    mov     w3, #7
    ldr     w4, =GUI_BLACK
    bl      fill_rect
    b       ft_done
ft_video:
    add     w0, w19, #8
    add     w1, w20, #11
    mov     w2, #5
    mov     w3, #8
    ldr     w4, =GUI_WHITE
    bl      fill_tri_right
    b       ft_done
ft_sheet:
    add     w0, w19, #5
    add     w1, w20, #5
    mov     w2, #12
    mov     w3, #12
    mov     w4, #2
    ldr     w5, =GUI_WHITE
    bl      fill_rounded_rect
    add     w0, w19, #9
    add     w1, w20, #5
    mov     w2, #1
    mov     w3, #12
    ldr     w4, =COL_GREY
    bl      fill_rect
    add     w0, w19, #13
    add     w1, w20, #5
    mov     w2, #1
    mov     w3, #12
    ldr     w4, =COL_GREY
    bl      fill_rect
    add     w0, w19, #5
    add     w1, w20, #9
    mov     w2, #12
    mov     w3, #1
    ldr     w4, =COL_GREY
    bl      fill_rect
    add     w0, w19, #5
    add     w1, w20, #13
    mov     w2, #12
    mov     w3, #1
    ldr     w4, =COL_GREY
    bl      fill_rect
    b       ft_done
ft_slides:
    add     w0, w19, #4
    add     w1, w20, #5
    mov     w2, #14
    mov     w3, #10
    mov     w4, #2
    ldr     w5, =GUI_WHITE
    bl      fill_rounded_rect
    add     w0, w19, #7
    add     w1, w20, #10
    mov     w2, #3
    mov     w3, #4
    ldr     w4, =COL_TEAL_L
    bl      fill_rect
    add     w0, w19, #11
    add     w1, w20, #8
    mov     w2, #3
    mov     w3, #6
    ldr     w4, =COL_AMBER
    bl      fill_rect
    b       ft_done
ft_config:
    mov     w0, w22
    add     w1, w20, #11
    mov     w2, #6
    ldr     w3, =GUI_WHITE
    bl      fill_circle
    mov     w0, w22
    add     w1, w20, #11
    mov     w2, #3
    ldr     x3, =fm_kind_colors
    ldr     w3, [x3, #68]
    bl      fill_circle
    sub     w0, w22, #1
    add     w1, w20, #2
    mov     w2, #2
    mov     w3, #4
    ldr     w4, =GUI_WHITE
    bl      fill_rect
    sub     w0, w22, #1
    add     w1, w20, #16
    mov     w2, #2
    mov     w3, #4
    ldr     w4, =GUI_WHITE
    bl      fill_rect
ft_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fm_toolbar_btn: w0=x w1=y w2=w x3=rotulo w4=icone(0 abrir
// 1 lixo 2 duplicar 3 atualizar 4 restaurar 5 esvaziar)
// w5=primario. Hover real pelo cursor.
fm_toolbar_btn:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     w23, w4
    mov     w24, w5
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #34
    ldr     x4, =mouse_x
    ldr     w4, [x4]
    cmp     w4, w19
    b.lt    1f
    add     w5, w19, w21
    cmp     w4, w5
    b.ge    1f
    ldr     x4, =mouse_y
    ldr     w4, [x4]
    cmp     w4, w20
    b.lt    1f
    add     w5, w20, #34
    cmp     w4, w5
    b.ge    1f
    mov     w0, #1
    b       2f
1:  mov     w0, #0
2:  str     w0, [sp, #56]
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #34
    mov     x4, x22
    cbz     w24, 3f
    ldr     w5, =COL_TEAL_L
    ldr     w6, =0x0035A4BC
    ldr     w7, =GUI_WHITE
    b       4f
3:  ldr     w5, =COL_BTN
    ldr     w6, =COL_BTN_GLOSS
    ldr     w7, =COL_INK
4:  ldr     w0, [sp, #56]
    cbz     w0, 5f
    cbz     w24, 6f
    ldr     w5, =0x002E8A8E
    b       5f
6:  ldr     w5, =0x00F7F2E6
5:  mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #34
    mov     x4, x22
    mov     w8, #1
    bl      draw_button_c
    // icone a esquerda
    add     w19, w19, #12
    add     w20, w20, #17           // cy
    cbz     w24, 7f
    ldr     w24, =GUI_WHITE
    b       8f
7:  ldr     w24, =COL_TEAL
8:  cmp     w23, #0
    b.eq    tb_open
    cmp     w23, #1
    b.eq    tb_trash
    cmp     w23, #2
    b.eq    tb_dup
    cmp     w23, #3
    b.eq    tb_refresh
    cmp     w23, #4
    b.eq    tb_restore
    // esvaziar: X
    sub     w0, w19, #6
    sub     w1, w20, #6
    add     w2, w19, #6
    add     w3, w20, #6
    mov     w4, w24
    bl      draw_line
    add     w0, w19, #6
    sub     w1, w20, #6
    sub     w2, w19, #6
    add     w3, w20, #6
    mov     w4, w24
    bl      draw_line
    b       tb_done
tb_open:    // pasta aberta / seta
    sub     w0, w19, #7
    sub     w1, w20, #5
    mov     w2, #14
    mov     w3, #10
    mov     w4, #3
    mov     w5, w24
    bl      fill_rounded_rect
    b       tb_done
tb_trash:
    sub     w0, w19, #6
    sub     w1, w20, #7
    mov     w2, #12
    mov     w3, #3
    mov     w4, w24
    bl      fill_rect
    sub     w0, w19, #4
    sub     w1, w20, #3
    mov     w2, #8
    mov     w3, #10
    mov     w4, #2
    mov     w5, w24
    bl      fill_rounded_rect
    b       tb_done
tb_dup:
    sub     w0, w19, #6
    sub     w1, w20, #7
    mov     w2, #10
    mov     w3, #12
    mov     w4, #2
    mov     w5, w24
    bl      fill_rounded_rect
    sub     w0, w19, #2
    sub     w1, w20, #3
    mov     w2, #10
    mov     w3, #12
    mov     w4, #2
    ldr     w5, =COL_AMBER
    bl      fill_rounded_rect
    b       tb_done
tb_refresh:
    mov     w0, w19
    mov     w1, w20
    mov     w2, #7
    mov     w3, w24
    bl      fill_circle
    mov     w0, w19
    mov     w1, w20
    mov     w2, #4
    cbz     w23, 1f
    ldr     w3, =COL_BTN
    bl      fill_circle
1:  add     w0, w19, #5
    sub     w1, w20, #8
    mov     w2, #4
    mov     w3, #4
    mov     w4, w24
    bl      fill_tri_right
    b       tb_done
tb_restore: // seta para cima
    mov     w0, w19
    sub     w1, w20, #8
    mov     w2, #6
    mov     w3, #9
    mov     w4, w24
    bl      fill_tri_up
    sub     w0, w19, #2
    add     w1, w20, #1
    mov     w2, #4
    mov     w3, #7
    mov     w4, w24
    bl      fill_rect
tb_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fm_draw_list: w0=1 lixeira
.ltorg
fm_draw_list:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #96]
    mov     w19, w0
    ldr     x0, =win_content_x
    ldr     w20, [x0]
    ldr     x0, =win_content_y
    ldr     w21, [x0]
    ldr     x0, =win_content_w
    ldr     w22, [x0]
    ldr     x0, =win_content_h
    ldr     w23, [x0]
    // barra de ferramentas
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, #42
    mov     w4, #12
    ldr     w5, =0x0017708A
    ldr     w6, =0x000E4A5A
    bl      gradient_rounded_rect
    cbz     w19, 1f
    add     w0, w20, #4
    add     w1, w21, #4
    mov     w2, #130
    ldr     x3, =str_btn_restore
    mov     w4, #4
    mov     w5, #1
    bl      fm_toolbar_btn
    ldr     x0, =tr_confirm
    ldr     w0, [x0]
    cbz     w0, 2f
    ldr     x3, =str_btn_confirm
    b       3f
2:  ldr     x3, =str_btn_empty
3:  add     w0, w20, #142
    add     w1, w21, #4
    mov     w2, #130
    mov     w4, #5
    mov     w5, #0
    bl      fm_toolbar_btn
    add     w0, w20, #280
    add     w1, w21, #4
    mov     w2, #120
    ldr     x3, =str_btn_refresh
    mov     w4, #3
    mov     w5, #0
    bl      fm_toolbar_btn
    b       4f
1:  add     w0, w20, #4
    add     w1, w21, #4
    mov     w2, #100
    ldr     x3, =str_btn_open
    mov     w4, #0
    mov     w5, #1
    bl      fm_toolbar_btn
    add     w0, w20, #112
    add     w1, w21, #4
    mov     w2, #100
    ldr     x3, =str_btn_trash
    mov     w4, #1
    mov     w5, #0
    bl      fm_toolbar_btn
    add     w0, w20, #220
    add     w1, w21, #4
    mov     w2, #120
    ldr     x3, =str_btn_dup
    mov     w4, #2
    mov     w5, #0
    bl      fm_toolbar_btn
    add     w0, w20, #348
    add     w1, w21, #4
    mov     w2, #120
    ldr     x3, =str_btn_refresh
    mov     w4, #3
    mov     w5, #0
    bl      fm_toolbar_btn
4:  // cartao da lista
    mov     w0, w20
    add     w1, w21, #48
    mov     w2, w22
    sub     w3, w23, #112
    mov     w4, #14
    bl      soft_shadow_rounded
    mov     w0, w20
    add     w1, w21, #48
    mov     w2, w22
    sub     w3, w23, #112
    mov     w4, #14
    ldr     w5, =0x00FFFFFF
    ldr     w6, =0x00F2EEE2
    bl      gradient_rounded_rect
    // cabecalho
    add     w0, w20, #44
    add     w1, w21, #52
    ldr     x2, =str_col_name
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    sub     w0, w22, #230
    add     w0, w0, w20
    add     w1, w21, #52
    ldr     x2, =str_col_type
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    ldr     x0, =str_col_size
    mov     w1, #0
    bl      text_width_p
    sub     w1, w22, #18
    add     w1, w1, w20
    sub     w0, w1, w0
    add     w1, w21, #52
    ldr     x2, =str_col_size
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w20, #14
    add     w1, w21, #68
    sub     w2, w22, #28
    mov     w3, #1
    ldr     w4, =0x00E3DCC8
    bl      fill_rect
    cbz     w19, 1f
    ldr     x0, =tr_count
    ldr     w24, [x0]
    ldr     x0, =tr_sel
    ldr     w0, [x0]
    str     w0, [sp, #80]
    b       2f
1:  ldr     x0, =fm_count
    ldr     w24, [x0]
    ldr     x0, =fm_sel
    ldr     w0, [x0]
    str     w0, [sp, #80]
2:  ldr     x0, =fm_ok
    ldr     w0, [x0]
    cbnz    w0, 3f
    // estado de erro cuidado
    add     w0, w20, #60
    add     w1, w21, #120
    sub     w2, w22, #120
    mov     w3, #110
    mov     w4, #16
    ldr     w5, =0x00FBE9E4
    ldr     w6, =0x00F6D8CE
    bl      gradient_rounded_rect
    mov     w0, #APP_TRASH
    lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w1, w1, #28
    add     w2, w21, #128
    bl      draw_app_icon_glyph
    ldr     x0, =str_fm_nosd
    bl      text_width
    lsr     w0, w0, #1
    lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w0, w1, w0
    add     w1, w21, #196
    ldr     x2, =str_fm_nosd
    ldr     w3, =COL_RED
    bl      draw_text_t
    b       fm_draw_footer
3:  cbnz    w24, 3f
    // estado vazio
    mov     w0, #APP_FILES
    cbz     w19, 1f
    mov     w0, #APP_TRASH
1:  lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w1, w1, #28
    add     w2, w21, #130
    bl      draw_app_icon_glyph
    cbz     w19, 1f
    ldr     x0, =str_tr_empty
    b       2f
1:  ldr     x0, =str_fm_empty
2:  str     x0, [sp, #56]
    bl      text_width
    lsr     w0, w0, #1
    lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w0, w1, w0
    add     w1, w21, #204
    ldr     x2, [sp, #56]
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    b       fm_draw_footer
3:  sub     w0, w23, #140
    mov     w1, #26
    udiv    w0, w0, w1
    str     w0, [sp, #84]
    ldr     w1, [sp, #80]
    ldr     x2, =fm_scroll
    cbz     w19, 1f
    ldr     x2, =tr_scroll
1:  ldr     w3, [x2]
    cmp     w1, w3
    b.ge    2f
    mov     w3, w1
2:  add     w4, w3, w0
    cmp     w1, w4
    b.lt    3f
    sub     w3, w1, w0
    add     w3, w3, #1
3:  str     w3, [x2]
    str     w3, [sp, #88]
    mov     w0, w3
    str     w0, [sp, #92]
fm_row_loop:
    ldr     w0, [sp, #92]
    cmp     w0, w24
    b.ge    fm_draw_footer
    ldr     w1, [sp, #88]
    sub     w1, w0, w1
    ldr     w2, [sp, #84]
    cmp     w1, w2
    b.ge    fm_draw_footer
    mov     w2, #26
    mul     w1, w1, w2
    add     w1, w1, w21
    add     w1, w1, #70
    str     w1, [sp, #72]
    // linhas alternadas / selecao
    ldr     w2, [sp, #80]
    cmp     w0, w2
    b.ne    1f
    add     w0, w20, #6
    ldr     w1, [sp, #72]
    sub     w2, w22, #12
    mov     w3, #24
    mov     w4, #8
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_rounded_rect
    b       2f
1:  tst     w0, #1
    b.eq    2f
    add     w0, w20, #6
    ldr     w1, [sp, #72]
    sub     w2, w22, #12
    mov     w3, #24
    mov     w4, #8
    ldr     w5, =0x00F2EEE2
    bl      fill_rounded_rect
2:  ldr     w0, [sp, #92]
    mov     w1, w19
    bl      fm_entry
    str     x0, [sp, #56]
    mov     x2, x0
    cbz     w19, 1f
    add     x2, x2, #6
1:  str     x2, [sp, #64]
    mov     x0, x2
    bl      fm_kind
    add     w1, w20, #12
    ldr     w2, [sp, #72]
    add     w2, w2, #1
    mov     w3, w0
    mov     w0, w1
    mov     w1, w2
    mov     w2, w3
    bl      fm_type_icon
    add     w0, w20, #44
    ldr     w1, [sp, #72]
    add     w1, w1, #4
    ldr     x2, [sp, #64]
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     x0, [sp, #64]
    bl      fm_type
    mov     x2, x1
    sub     w0, w22, #230
    add     w0, w0, w20
    ldr     w1, [sp, #72]
    add     w1, w1, #4
    ldr     w3, =COL_MUTED
    bl      draw_text_t
    ldr     x0, [sp, #56]
    ldr     w0, [x0, #32]
    ldr     x1, =fm_num_buf
    bl      fmt_dec
    ldr     x0, =fm_num_buf
    bl      text_width
    sub     w1, w22, #18
    add     w1, w1, w20
    sub     w0, w1, w0
    ldr     w1, [sp, #72]
    add     w1, w1, #4
    ldr     x2, =fm_num_buf
    ldr     w3, =COL_INK
    bl      draw_text_t
    ldr     w0, [sp, #92]
    add     w0, w0, #1
    str     w0, [sp, #92]
    b       fm_row_loop
fm_draw_footer:
    // usado/livre + barra de ocupacao + estado
    add     w0, w20, #8
    add     w1, w21, w23
    sub     w1, w1, #56
    ldr     x2, =str_fm_used
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w20, #74
    add     w1, w21, w23
    sub     w1, w1, #56
    ldr     x2, =fm_used_kb
    ldr     w2, [x2]
    ldr     w3, =COL_INK
    bl      draw_dec_t
    add     w0, w20, #170
    add     w1, w21, w23
    sub     w1, w1, #56
    ldr     x2, =str_fm_free
    ldr     w3, =COL_MUTED
    bl      draw_text_small
    add     w0, w20, #236
    add     w1, w21, w23
    sub     w1, w1, #56
    ldr     x2, =fm_free_kb
    ldr     w2, [x2]
    ldr     w3, =COL_INK
    bl      draw_dec_t
    // barra
    add     w0, w20, #330
    add     w1, w21, w23
    sub     w1, w1, #54
    sub     w2, w22, #338
    mov     w3, #10
    mov     w4, #5
    ldr     w5, =0x00E3DCC8
    bl      fill_rounded_rect
    ldr     x0, =fm_used_kb
    ldr     w0, [x0]
    ldr     x1, =fm_free_kb
    ldr     w1, [x1]
    add     w2, w0, w1
    cbz     w2, 1f
    sub     w3, w22, #338
    mul     w3, w3, w0
    udiv    w2, w3, w2
    cbz     w2, 1f
    add     w0, w20, #330
    add     w1, w21, w23
    sub     w1, w1, #54
    mov     w3, #10
    mov     w4, #5
    ldr     w5, =COL_AMBER_L
    ldr     w6, =COL_AMBER
    bl      gradient_rounded_rect
1:  add     w0, w20, #8
    add     w1, w21, w23
    sub     w1, w1, #30
    cbz     w19, 1f
    ldr     x2, =tr_status
    b       2f
1:  ldr     x2, =fm_status
2:  ldr     x2, [x2]
    ldr     w3, =COL_TEAL
    bl      draw_text_t
    ldr     x30, [sp, #96]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

files_draw:
    mov     w0, #0
    b       fm_draw_list
trash_draw:
    mov     w0, #1
    b       fm_draw_list

// ---------- acoes ----------
// fm_selected_name: w0=lixeira -> x0=nome ou 0
fm_selected_name:
    cbz     w0, 1f
    ldr     x1, =tr_sel
    ldr     w0, [x1]
    mov     w1, #1
    b       fm_entry
1:  ldr     x1, =fm_sel
    ldr     w0, [x1]
    mov     w1, #0
    b       fm_entry

.ltorg
files_open_selected:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0                 // nome
    bl      fm_type
    cmp     w0, #0
    b.lt    8f
    mov     w20, w0                 // app
    cmp     w20, #APP_EDITOR
    b.ne    1f
    // editor: apontar ed_filename e carregar
    ldr     x0, =ed_filename
    mov     w1, #0
2:  cmp     w1, #31
    b.ge    3f
    ldrb    w2, [x19, x1]
    strb    w2, [x0, x1]
    cbz     w2, 3f
    add     w1, w1, #1
    b       2b
3:  strb    wzr, [x0, x1]
    bl      editor_load
1:  mov     w0, w20
    bl      app_raise
    mov     w0, w20
    bl      app_on_open
    b       9f
8:  ldr     x0, =str_fm_unknown
    bl      fm_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

files_delete_selected:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    // comprimento <= 25 para caber ".lixo/"+nome em 31
    mov     w1, #0
1:  ldrb    w2, [x19, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    cmp     w1, #26
    b.lt    1b
    ldr     x0, =str_fm_long
    bl      fm_set_status
    b       9f
2:  ldr     x20, =fm_name_buf
    ldr     x1, =str_trash_prefix
    mov     w2, #0
3:  cmp     w2, #6
    b.ge    4f
    ldrb    w3, [x1, x2]
    strb    w3, [x20, x2]
    add     w2, w2, #1
    b       3b
4:  mov     w3, #0
5:  ldrb    w4, [x19, x3]
    add     w5, w2, w3
    strb    w4, [x20, x5]
    cbz     w4, 6f
    add     w3, w3, #1
    b       5b
6:  mov     x0, x19
    mov     x1, x20
    bl      fs_rename_file
    cbz     w0, 7f
    ldr     x0, =str_fm_trash_err
    bl      fm_set_status
    b       9f
7:  ldr     x0, =str_fm_trashed
    bl      fm_set_status
    bl      files_refresh
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

files_duplicate_selected:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    ldr     w21, [x19, #32]         // tamanho
    ldr     w0, =524288
    cmp     w21, w0
    b.le    1f
    ldr     x0, =str_fm_big
    bl      fm_set_status
    b       9f
1:  mov     x0, x19
    ldr     x1, =fm_copy_buf
    ldr     w2, =524288
    bl      fs_read_file
    cmp     w0, #0
    b.lt    8f
    mov     w21, w0
    // novo nome "copia-"+nome (truncado a 31)
    ldr     x20, =fm_name_buf
    ldr     x1, =str_copy_prefix
    mov     w2, #0
2:  cmp     w2, #6
    b.ge    3f
    ldrb    w3, [x1, x2]
    strb    w3, [x20, x2]
    add     w2, w2, #1
    b       2b
3:  mov     w3, #0
4:  add     w5, w2, w3
    cmp     w5, #31
    b.ge    5f
    ldrb    w4, [x19, x3]
    strb    w4, [x20, x5]
    cbz     w4, 6f
    add     w3, w3, #1
    b       4b
5:  strb    wzr, [x20, w5, uxtw]
6:  mov     x0, x20
    ldr     x1, =fm_copy_buf
    mov     w2, w21
    bl      fs_write_file
    cbnz    w0, 8f
    ldr     x0, =str_fm_dup_ok
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  ldr     x0, =str_fm_dup_err
    bl      fm_set_status
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.ltorg
trash_restore_selected:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #1
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    add     x1, x19, #6             // nome original
    mov     x0, x19
    bl      fs_rename_file
    cbz     w0, 1f
    ldr     x0, =str_tr_restore_err
    bl      tr_set_status
    b       9f
1:  ldr     x0, =str_tr_restored
    bl      tr_set_status
    bl      trash_refresh
9:  ldp     x19, x30, [sp], #16
    ret

trash_empty:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =tr_confirm
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #1
    ldr     x1, =tr_confirm
    str     w0, [x1]
    ldr     x0, =str_tr_confirm
    bl      tr_set_status
    b       9f
1:  ldr     x0, =tr_confirm
    str     wzr, [x0]
    mov     w19, #0                 // i
2:  ldr     x0, =tr_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    3f
    mov     w0, w19
    mov     w1, #1
    bl      fm_entry
    cbz     x0, 3f
    // copiar nome (a tabela muda ao apagar/montar)
    ldr     x20, =fm_name_buf
    mov     w1, #0
4:  cmp     w1, #32
    b.ge    5f
    ldrb    w2, [x0, x1]
    strb    w2, [x20, x1]
    add     w1, w1, #1
    b       4b
5:  mov     x0, x20
    bl      fs_delete_file
    add     w19, w19, #1
    b       2b
3:  ldr     x0, =str_tr_emptied
    bl      tr_set_status
    bl      trash_refresh
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- teclas / cliques ----------
// fm_move_sel: w0=delta w1=lixeira
fm_move_sel:
    cbz     w1, 1f
    ldr     x2, =tr_sel
    ldr     x3, =tr_count
    b       2f
1:  ldr     x2, =fm_sel
    ldr     x3, =fm_count
2:  ldr     w4, [x2]
    add     w4, w4, w0
    cmp     w4, #0
    b.ge    3f
    mov     w4, #0
3:  ldr     w5, [x3]
    sub     w5, w5, #1
    cmp     w5, #0
    b.ge    4f
    mov     w5, #0
4:  cmp     w4, w5
    b.le    5f
    mov     w4, w5
5:  str     w4, [x2]
    ret

.ltorg
files_key:                          // w0=tecla
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #257
    b.eq    1f
    cmp     w19, #'s'
    b.ne    2f
1:  mov     w0, #1
    mov     w1, #0
    bl      fm_move_sel
    b       9f
2:  cmp     w19, #256
    b.eq    1f
    cmp     w19, #'w'
    b.ne    2f
1:  mov     w0, #-1
    mov     w1, #0
    bl      fm_move_sel
    b       9f
2:  cmp     w19, #13
    b.eq    1f
    cmp     w19, #10
    b.eq    1f
    cmp     w19, #'o'
    b.ne    2f
1:  bl      files_open_selected
    b       9f
2:  cmp     w19, #'d'
    b.eq    1f
    cmp     w19, #127
    b.ne    2f
1:  bl      files_delete_selected
    b       9f
2:  cmp     w19, #'c'
    b.ne    2f
    bl      files_duplicate_selected
    b       9f
2:  cmp     w19, #'u'
    b.ne    9f
    bl      files_refresh
9:  ldp     x19, x30, [sp], #16
    ret

trash_key:                          // w0=tecla
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #257
    b.eq    1f
    cmp     w19, #'s'
    b.ne    2f
1:  mov     w0, #1
    mov     w1, #1
    bl      fm_move_sel
    b       9f
2:  cmp     w19, #256
    b.eq    1f
    cmp     w19, #'w'
    b.ne    2f
1:  mov     w0, #-1
    mov     w1, #1
    bl      fm_move_sel
    b       9f
2:  cmp     w19, #13
    b.eq    1f
    cmp     w19, #10
    b.eq    1f
    cmp     w19, #'r'
    b.ne    2f
1:  bl      trash_restore_selected
    b       9f
2:  cmp     w19, #'e'
    b.ne    2f
    bl      trash_empty
    b       9f
2:  cmp     w19, #'u'
    b.ne    9f
    bl      trash_refresh
9:  ldp     x19, x30, [sp], #16
    ret

// fm_click_common: w0=lx w1=ly w2=direito w3=lixeira
// coordenadas relativas a janela; conteudo comeca em (8,36)
.ltorg
fm_click_common:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    sub     w19, w0, #8             // cx relativo
    sub     w20, w1, #36            // cy relativo
    mov     w21, w3
    cmp     w20, #38
    b.ge    fm_click_rows
    // botoes
    cbz     w21, 1f
    cmp     w19, #134
    b.lt    2f
    cmp     w19, #272
    b.lt    3f
    cmp     w19, #400
    b.lt    4f
    b       9f
2:  bl      trash_restore_selected
    b       9f
3:  bl      trash_empty
    b       9f
4:  bl      trash_refresh
    b       9f
1:  cmp     w19, #104
    b.lt    2f
    cmp     w19, #212
    b.lt    3f
    cmp     w19, #340
    b.lt    4f
    cmp     w19, #468
    b.lt    5f
    b       9f
2:  bl      files_open_selected
    b       9f
3:  bl      files_delete_selected
    b       9f
4:  bl      files_duplicate_selected
    b       9f
5:  bl      files_refresh
    b       9f
fm_click_rows:
    sub     w0, w20, #70
    cmp     w0, #0
    b.lt    9f
    mov     w1, #26
    udiv    w0, w0, w1
    cbz     w21, 1f
    ldr     x1, =tr_scroll
    ldr     w1, [x1]
    add     w0, w0, w1
    ldr     x1, =tr_count
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    ldr     x1, =tr_sel
    str     w0, [x1]
    b       9f
1:  ldr     x1, =fm_scroll
    ldr     w1, [x1]
    add     w0, w0, w1
    ldr     x1, =fm_count
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    ldr     x1, =fm_sel
    str     w0, [x1]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

files_click:                        // w0=lx w1=ly w2=direito
    mov     w3, #0
    b       fm_click_common
trash_click:
    mov     w3, #1
    b       fm_click_common

.ltorg
.section .rodata,"a",@progbits
str_trash_prefix: .asciz ".lixo/"
str_copy_prefix:  .asciz "copia-"
str_btn_open:     .asciz "Abrir"
str_btn_trash:    .asciz "Lixo"
str_btn_dup:      .asciz "Duplicar"
str_btn_refresh:  .asciz "Atualizar"
str_btn_restore:  .asciz "Restaurar"
str_btn_empty:    .asciz "Esvaziar"
str_btn_confirm:  .asciz "Confirmar?"
str_fm_q: .asciz "?"
.align 2
fm_kind_colors:  // topo 9 + fundo 9
    .word 0x009FB0B4, 0x0035A468, 0x0035A4BC, 0x00D95E8E
    .word 0x008E5AA3, 0x00E86A55, 0x0035A468, 0x003A74B8
    .word 0x005F7A8A
    .word 0x005A5A5A, 0x001E7A4F, 0x001E6E7A, 0x00A32E5E
    .word 0x005A2E7A, 0x007A1E2E, 0x001E7A4F, 0x0020508A
    .word 0x00334A52
str_col_name:     .asciz "Nome"
str_col_type:     .asciz "Tipo"
str_col_size:     .asciz "Bytes"
str_fm_used:      .asciz "Usado KB:"
str_fm_free:      .asciz "Livre KB:"
str_fm_nosd:      .asciz "Sem PiOSFS (SD/particao 2?) - Atualizar tenta outra vez"
str_fm_empty:     .asciz "Sem ficheiros."
str_tr_empty:     .asciz "Lixeira vazia."
str_fm_unknown:   .asciz "Tipo desconhecido: sem app para abrir"
str_fm_long:      .asciz "Nome longo demais para a lixeira (max 25)"
str_fm_trash_err: .asciz "Erro ao mover p/ lixeira (ja existe? v2?)"
str_fm_trashed:   .asciz "Movido para a lixeira"
str_fm_big:       .asciz "Grande demais para duplicar (max 512KB)"
str_fm_dup_ok:    .asciz "Duplicado"
str_fm_dup_err:   .asciz "Erro ao duplicar"
str_tr_restore_err: .asciz "Erro ao restaurar (nome ja existe?)"
str_tr_restored:  .asciz "Restaurado"
str_tr_confirm:   .asciz "Esvaziar apaga de vez: clica outra vez p/ confirmar"
str_tr_emptied:   .asciz "Lixeira esvaziada"
str_fm_help:      .asciz "Enter abre - d lixo - c duplica - u atualiza"
str_tr_help:      .asciz "Enter restaura - e esvazia - u atualiza"
str_type_file:    .asciz "Ficheiro"
str_type_text:    .asciz "Texto"
str_type_image:   .asciz "Imagem"
str_type_audio:   .asciz "Audio"
str_type_midi:    .asciz "MIDI"
str_type_video:   .asciz "Video"
str_type_sheet:   .asciz "Folha"
str_type_slides:  .asciz "Slides"
str_type_config:  .asciz "Config"
.align 3
// tabela: extensao, tipo, app (24 bytes/entrada)
fm_ext_table:
    .quad ext_txt, str_type_text, APP_EDITOR
    .quad ext_md, str_type_text, APP_EDITOR
    .quad ext_log, str_type_text, APP_EDITOR
    .quad ext_cfg, str_type_config, APP_EDITOR
    .quad ext_csv, str_type_sheet, APP_SHEET
    .quad ext_prs, str_type_slides, APP_SLIDES
    .quad ext_jpg, str_type_image, APP_IMAGES
    .quad ext_jpeg, str_type_image, APP_IMAGES
    .quad ext_png, str_type_image, APP_IMAGES
    .quad ext_gif, str_type_image, APP_IMAGES
    .quad ext_bmp, str_type_image, APP_IMAGES
    .quad ext_ppm, str_type_image, APP_IMAGES
    .quad ext_svg, str_type_image, APP_IMAGES
    .quad ext_psd, str_type_image, APP_IMAGES
    .quad ext_wav, str_type_audio, APP_MUSIC
    .quad ext_mp3, str_type_audio, APP_MUSIC
    .quad ext_flac, str_type_audio, APP_MUSIC
    .quad ext_aac, str_type_audio, APP_MUSIC
    .quad ext_mid, str_type_midi, APP_MIDI
    .quad ext_midi, str_type_midi, APP_MIDI
    .quad ext_avi, str_type_video, APP_VIDEO
    .quad ext_mov, str_type_video, APP_VIDEO
    .quad ext_mp4, str_type_video, APP_VIDEO
    .quad 0, 0, 0
ext_txt: .asciz "txt"
ext_md: .asciz "md"
ext_log: .asciz "log"
ext_cfg: .asciz "cfg"
ext_csv: .asciz "csv"
ext_prs: .asciz "prs"
ext_jpg: .asciz "jpg"
ext_jpeg: .asciz "jpeg"
ext_png: .asciz "png"
ext_gif: .asciz "gif"
ext_bmp: .asciz "bmp"
ext_ppm: .asciz "ppm"
ext_svg: .asciz "svg"
ext_psd: .asciz "psd"
ext_wav: .asciz "wav"
ext_mp3: .asciz "mp3"
ext_flac: .asciz "flac"
ext_aac: .asciz "aac"
ext_mid: .asciz "mid"
ext_midi: .asciz "midi"
ext_avi: .asciz "avi"
ext_mov: .asciz "mov"
ext_mp4: .asciz "mp4"

.section .data,"aw",@progbits
.align 3
fm_status: .quad str_fm_help
tr_status: .quad str_tr_help

.section .bss,"aw",@nobits
.align 3
fm_count:   .word 0
fm_sel:     .word 0
fm_scroll:  .word 0
fm_ok:      .word 0
fm_used_kb: .word 0
fm_free_kb: .word 0
tr_count:   .word 0
tr_sel:     .word 0
tr_scroll:  .word 0
tr_confirm: .word 0
fm_entries: .space FM_MAX*FM_ENT
tr_entries: .space FM_MAX*FM_ENT
fm_name_buf: .space 64
fm_num_buf:  .space 32
fm_copy_buf: .space 524288

.section .text,"ax",@progbits
