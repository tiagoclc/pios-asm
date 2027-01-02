.section .text,"ax",@progbits
// ============================================================
// Ficheiros (app 18) + Lixeira (app 19)
// Lista o PiOSFS v4 (particao 2 inteira, GB conforme o
// cartao), abre com a app adequada, duplica e apaga para
// Sistema/Lixeira (colisao ganha -2..-9).
// Modo escolher plano de fundo (v0.7): fm_pick_wallpaper=1
// (Configuracoes>Aparencia); abrir imagem bmp/png/jpg/gif
// aplica wp_set_file e volta as Configuracoes; q cancela;
// acoes destrutivas ficam bloqueadas durante a escolha.
// Restaurar = renomear de volta; esvaziar = apagar de vez
// (com confirmacao).
// ============================================================

.ifndef APP_BROWSER
.equ APP_BROWSER, 18
.endif
.equ FM_MAX, 64
.equ FM_ENT, 288                 // dirent v4: nome[256] u64 tam@256 id@264 tipo@268 pai@272

// fm_refresh/trash_refresh: reler tabela e encher as caches
// (ficheiros normais e .lixo/*), usado/livre. Sem SD: listas
// vazias e fm_ok=0 (a app mostra o erro, nao bloqueia).
// files_refresh/trash_refresh: PiOSFS v4 via fs_list_dir
// (pastas reais; raiz id=0; .lixo legada escondida).
// Entrada cache = dirent 288B (nome[256], tamanho u64@256,
// id@264, tipo@268, pai@272). Espaco real via fs_space_info
// (u64; rodape mostra MB/GB com fmt_size_kb).
files_refresh:
trash_refresh:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]       // antes de qualquer bl
    // primeira abertura da sessao: pasta do utilizador
    adrp    x0, fm_home_done
    add     x0, x0, :lo12:fm_home_done
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    1f
    adrp    x0, fm_home_done
    add     x0, x0, :lo12:fm_home_done
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, fm_home_buf
    add     x0, x0, :lo12:fm_home_buf
    mov     w1, #128
    bl      users_home_path
    cmp     w0, #0
    b.lt    1f
    adrp    x0, fm_home_buf
    add     x0, x0, :lo12:fm_home_buf
    bl      fs_resolve_path
    cmp     w0, #0
    b.le    1f
    adrp    x1, fm_cur_id
    add     x1, x1, :lo12:fm_cur_id
    str     w0, [x1]
1:
    adrp    x0, fm_count
    add     x0, x0, :lo12:fm_count
    str     wzr, [x0]
    adrp    x0, tr_count
    add     x0, x0, :lo12:tr_count
    str     wzr, [x0]
    adrp    x0, fm_ok
    add     x0, x0, :lo12:fm_ok
    str     wzr, [x0]
    bl      fs_mount
    cbnz    w0, 9f
    mov     w1, #1
    adrp    x0, fm_ok
    add     x0, x0, :lo12:fm_ok
    str     w1, [x0]
    // espaco usado/livre (MB/GB na UI a partir de KB)
    adrp    x0, fm_space_buf
    add     x0, x0, :lo12:fm_space_buf
    bl      fs_space_info
    cbnz    w0, 1f
    adrp    x0, fm_space_buf
    add     x0, x0, :lo12:fm_space_buf
    ldr     x1, [x0, #8]            // usado_bytes u64
    lsr     x1, x1, #10
    adrp    x0, fm_used_kb
    add     x0, x0, :lo12:fm_used_kb
    str     x1, [x0]
    adrp    x0, fm_space_buf
    add     x0, x0, :lo12:fm_space_buf
    ldr     x1, [x0, #16]           // livre_bytes u64
    lsr     x1, x1, #10
    adrp    x0, fm_free_kb
    add     x0, x0, :lo12:fm_free_kb
    str     x1, [x0]
1:  // lista da pasta atual
    adrp    x0, fm_cur_id
    add     x0, x0, :lo12:fm_cur_id
    ldr     w0, [x0]
    adrp    x1, fm_dirents
    add     x1, x1, :lo12:fm_dirents
    mov     w2, #FM_MAX
    bl      fs_list_dir
    cmp     w0, #0
    b.ge    2f
    // pasta atual sumiu: voltar a raiz
    adrp    x0, fm_cur_id
    add     x0, x0, :lo12:fm_cur_id
    str     wzr, [x0]
    mov     w0, #0
    adrp    x1, fm_dirents
    add     x1, x1, :lo12:fm_dirents
    mov     w2, #FM_MAX
    bl      fs_list_dir
    cmp     w0, #0
    b.lt    9f
2:  mov     w19, w0                 // n dirents
    mov     w20, #0                 // i
    mov     w21, #0                 // escritos
3:  cmp     w20, w19
    b.ge    6f
    adrp    x22, fm_dirents
    add     x22, x22, :lo12:fm_dirents
    mov     w0, #FM_ENT
    mul     w0, w20, w0
    add     x22, x22, w0, uxtw
    // esconder .lixo na raiz
    adrp    x0, fm_cur_id
    add     x0, x0, :lo12:fm_cur_id
    ldr     w0, [x0]
    cbnz    w0, 4f
    mov     x0, x22
    adrp    x1, str_lixo_legado
    add     x1, x1, :lo12:str_lixo_legado
    bl      strcmp
    cbz     w0, 5f
4:  adrp    x23, fm_entries
    add     x23, x23, :lo12:fm_entries
    mov     w0, #FM_ENT
    mul     w0, w21, w0
    add     x23, x23, w0, uxtw
    mov     w0, #0
7:  cmp     w0, #FM_ENT
    b.ge    8f
    ldrb    w1, [x22, x0]
    strb    w1, [x23, x0]
    add     w0, w0, #1
    b       7b
8:  add     w21, w21, #1
5:  add     w20, w20, #1
    b       3b
6:  adrp    x0, fm_count
    add     x0, x0, :lo12:fm_count
    str     w21, [x0]
    bl      fm_sort_entries
    // lixeira: listar .lixo se existir
    adrp    x0, str_lixo_name
    add     x0, x0, :lo12:str_lixo_name
    bl      fs_resolve_path
    cmp     w0, #0
    b.le    6f
    adrp    x1, tr_dirents
    add     x1, x1, :lo12:tr_dirents
    mov     w2, #FM_MAX
    bl      fs_list_dir
    cmp     w0, #0
    b.lt    6f
    mov     w19, w0
    mov     w20, #0
3:  cmp     w20, w19
    b.ge    4f
    adrp    x22, tr_dirents
    add     x22, x22, :lo12:tr_dirents
    mov     w0, #FM_ENT
    mul     w0, w20, w0
    add     x22, x22, w0, uxtw
    adrp    x23, tr_entries
    add     x23, x23, :lo12:tr_entries
    mul     w0, w20, w0
    // recomputar destino com FM_ENT
    mov     w0, #FM_ENT
    mul     w0, w20, w0
    add     x23, x23, w0, uxtw
    mov     w0, #0
7:  cmp     w0, #FM_ENT
    b.ge    8f
    ldrb    w1, [x22, x0]
    strb    w1, [x23, x0]
    add     w0, w0, #1
    b       7b
8:  add     w20, w20, #1
    b       3b
4:  adrp    x0, tr_count
    add     x0, x0, :lo12:tr_count
    str     w19, [x0]
6:  adrp    x0, fm_cur_id
    add     x0, x0, :lo12:fm_cur_id
    ldr     w0, [x0]
    adrp    x1, fm_cur_path
    add     x1, x1, :lo12:fm_cur_path
    mov     w2, #1023
    bl      fs_path_of
    cmp     w0, #0
    b.ge    6f
    adrp    x0, fm_cur_path
    add     x0, x0, :lo12:fm_cur_path
    mov     w1, #'/'
    strb    w1, [x0]
    strb    wzr, [x0, #1]
6:  bl      fm_build_tree
9:  // manter selecoes dentro dos limites
    adrp    x0, fm_count
    add     x0, x0, :lo12:fm_count
    ldr     w0, [x0]
    adrp    x1, fm_sel
    add     x1, x1, :lo12:fm_sel
    ldr     w2, [x1]
    cmp     w2, w0
    b.lt    1f
    sub     w2, w0, #1
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  str     w2, [x1]
    adrp    x0, tr_count
    add     x0, x0, :lo12:tr_count
    ldr     w0, [x0]
    adrp    x1, tr_sel
    add     x1, x1, :lo12:tr_sel
    ldr     w2, [x1]
    cmp     w2, w0
    b.lt    1f
    sub     w2, w0, #1
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  str     w2, [x1]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fm_sort_entries: pastas primeiro, depois nome (bolha)
fm_sort_entries:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, fm_count
    add     x0, x0, :lo12:fm_count
    ldr     w19, [x0]
    mov     w20, #0                 // i
1:  add     w0, w20, #1
    cmp     w0, w19
    b.ge    9f
    mov     w21, #0                 // j
2:  sub     w0, w19, #1
    sub     w0, w0, w20
    cmp     w21, w0
    b.ge    3f
    adrp    x22, fm_entries
    add     x22, x22, :lo12:fm_entries
    mov     w0, #FM_ENT
    mul     w0, w21, w0
    add     x22, x22, w0, uxtw      // a
    add     x1, x22, #FM_ENT        // b
    ldr     w2, [x22, #268]
    ldr     w3, [x1, #268]
    cmp     w2, w3
    b.gt    4f                      // pasta antes de arquivo
    b.lt    5f
    mov     x0, x22
    bl      fm_strcmp               // nome a vs b (x1)
    cmp     w0, #0
    b.le    4f
5:  // trocar a<->b via temporario
    adrp    x0, fm_tmp_entry
    add     x0, x0, :lo12:fm_tmp_entry
    mov     w2, #0
6:  cmp     w2, #FM_ENT
    b.ge    7f
    ldrb    w3, [x22, x2]
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       6b
7:  add     x1, x22, #FM_ENT
    mov     w2, #0
6:  cmp     w2, #FM_ENT
    b.ge    7f
    ldrb    w3, [x1, x2]
    strb    w3, [x22, x2]
    add     w2, w2, #1
    b       6b
7:  adrp    x0, fm_tmp_entry
    add     x0, x0, :lo12:fm_tmp_entry
    add     x1, x22, #FM_ENT
    mov     w2, #0
6:  cmp     w2, #FM_ENT
    b.ge    4f
    ldrb    w3, [x0, x2]
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       6b
4:  add     w21, w21, #1
    b       2b
3:  add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fm_strcmp: x0,x1 -> w0 <0,0,>0 (bytes UTF-8)
fm_strcmp:
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    2f
    cbz     w3, 3f
    add     w2, w2, #1
    b       1b
2:  sub     w0, w3, w4
    ret
3:  mov     w0, #0
    ret

// fm_expanded: w0=id -> w0=1 se expandida na arvore
fm_expanded:
    adrp    x1, fm_exp_ids
    add     x1, x1, :lo12:fm_exp_ids
    mov     w2, #0
1:  cmp     w2, #32
    b.ge    9f
    ldr     w3, [x1, x2, lsl #2]
    cmp     w3, w0
    b.eq    8f
    add     w2, w2, #1
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// fm_toggle_expand: w0=id
fm_toggle_expand:
    adrp    x1, fm_exp_ids
    add     x1, x1, :lo12:fm_exp_ids
    mov     w2, #0
1:  cmp     w2, #32
    b.ge    9f
    ldr     w3, [x1, x2, lsl #2]
    cmp     w3, w0
    b.eq    2f
    cbz     w3, 3f
    add     w2, w2, #1
    b       1b
2:  str     wzr, [x1, x2, lsl #2]
    ret
3:  str     w0, [x1, x2, lsl #2]
9:  ret

// fm_build_tree: arvore de pastas (raiz + expandidas)
// fm_tree entrada 48B: nome[32] profundidade@32 id@36
// tem_filhos@40 expandida@44. Recursivo por pilha de ids.
fm_build_tree:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, fm_tree_count
    add     x0, x0, :lo12:fm_tree_count
    str     wzr, [x0]
    // raiz
    adrp    x19, fm_tree
    add     x19, x19, :lo12:fm_tree
    mov     w0, #0
1:  cmp     w0, #FM_ENT
    b.ge    2f
    strb    wzr, [x19, x0]
    add     w0, w0, #1
    b       1b
2:  mov     w0, #'/'
    strb    w0, [x19]
    str     wzr, [x19, #32]
    str     wzr, [x19, #36]
    mov     w0, #1
    str     w0, [x19, #40]
    str     w0, [x19, #44]
    adrp    x0, fm_tree_count
    add     x0, x0, :lo12:fm_tree_count
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    mov     w1, #1
    bl      fm_tree_walk
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fm_tree_walk: w0=id_pasta w1=profundidade dos filhos
fm_tree_walk:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    cmp     w20, #8
    b.gt    9f
    // buffer estatico por profundidade (dirent 288B x64 nao
    // cabe na pilha em recursao)
    sub     w0, w20, #1
    mov     w1, #(FM_MAX*FM_ENT)
    mul     w0, w0, w1
    adrp    x22, fm_tree_bufs
    add     x22, x22, :lo12:fm_tree_bufs
    add     x22, x22, w0, uxtw
    mov     w0, w19
    mov     x1, x22
    mov     w2, #FM_MAX
    bl      fs_list_dir
    cmp     w0, #0
    b.le    9f
    mov     w21, w0                 // n
    mov     w23, #0                 // i
3:  cmp     w23, w21
    b.ge    8f
    mov     w0, #FM_ENT
    mul     w0, w23, w0
    add     x24, x22, w0, uxtw
    ldr     w0, [x24, #268]
    cbz     w0, 7f                  // so pastas
    cbz     w19, 4f
    b       5f
4:  mov     x0, x24
    adrp    x1, str_lixo_legado
    add     x1, x1, :lo12:str_lixo_legado
    bl      strcmp
    cbz     w0, 7f                  // esconder .lixo
5:  adrp    x0, fm_tree_count
    add     x0, x0, :lo12:fm_tree_count
    ldr     w0, [x0]
    cmp     w0, #FM_MAX
    b.ge    8f
    adrp    x1, fm_tree
    add     x1, x1, :lo12:fm_tree
    mov     w2, #48
    mul     w2, w0, w2
    add     x1, x1, w2, uxtw
    str     x1, [sp, #56]           // entrada arvore
    mov     w2, #0
6:  cmp     w2, #31
    b.ge    6f
    ldrb    w3, [x24, x2]
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       6b
6:  strb    wzr, [x1, #31]
    str     w20, [x1, #32]
    ldr     w0, [x24, #264]
    str     w0, [x1, #36]
    // tem filhos-pasta? fs_list_dir max=0 conta; verificar
    // com listagem pequena no buffer partilhado
    str     wzr, [x1, #40]
    ldr     w0, [x24, #264]
    bl      fm_expanded
    ldr     x1, [sp, #56]
    str     w0, [x1, #44]
    mov     w2, #1
    str     w2, [x1, #40]           // assume filhos (setinha)
    adrp    x0, fm_tree_count
    add     x0, x0, :lo12:fm_tree_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ldr     x1, [sp, #56]
    ldr     w0, [x1, #44]
    cbz     w0, 7f
    ldr     w0, [x24, #264]
    add     w1, w20, #1
    bl      fm_tree_walk
7:  add     w23, w23, #1
    b       3b
8:
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret


// fm_is_trash_name: x0=nome -> w0=1 se comeca por ".lixo/"
fm_is_trash_name:
    adrp    x1, str_trash_prefix
    add     x1, x1, :lo12:str_trash_prefix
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
    adrp    x0, tr_count
    add     x0, x0, :lo12:tr_count
    ldr     w0, [x0]
    ret

// fm_entry: w0=indice w1=1 lixeira -> x0=entrada ou 0
fm_entry:
    cbz     w1, 1f
    adrp    x2, tr_count
    add     x2, x2, :lo12:tr_count
    ldr     w2, [x2]
    cmp     w0, w2
    b.ge    9f
    adrp    x2, tr_entries
    add     x2, x2, :lo12:tr_entries
    b       2f
1:  adrp    x2, fm_count
    add     x2, x2, :lo12:fm_count
    ldr     w2, [x2]
    cmp     w0, w2
    b.ge    9f
    adrp    x2, fm_entries
    add     x2, x2, :lo12:fm_entries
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
    bl      fm_is_folder
    cbz     w0, 1f
    mov     w0, #APP_FILES
    adrp    x1, str_type_folder
    add     x1, x1, :lo12:str_type_folder
    b       8f
1:
    adrp    x20, fm_ext_table
    add     x20, x20, :lo12:fm_ext_table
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
    adrp    x1, str_type_file
    add     x1, x1, :lo12:str_type_file
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fm_set_status: x0=string
fm_set_status:
    adrp    x1, fm_status
    add     x1, x1, :lo12:fm_status
    str     x0, [x1]
    ret
tr_set_status:
    adrp    x1, tr_status
    add     x1, x1, :lo12:tr_status
    str     x0, [x1]
    ret

// ---------- desenho partilhado (moderno, v0.6.2) ----------
// fm_kind: x0=nome -> w0=tipo p/ icone (0 desc. 1 texto
// 2 imagem 3 audio 4 midi 5 video 6 folha 7 slides 8 config)
fm_kind:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      fm_is_folder
    cbz     w0, 13f
    adrp    x20, fm_folder_kinds
    add     x20, x20, :lo12:fm_folder_kinds
14: ldr     x1, [x20]
    cbz     x1, 10f
    mov     x0, x19
    bl      strcmp
    cbz     w0, 15f
    add     x20, x20, #16
    b       14b
15: ldr     w0, [x20, #8]
    b       9f
13:
    mov     x0, x19
    adrp    x1, ext_cfg
    add     x1, x1, :lo12:ext_cfg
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
    cmp     w0, #APP_EMAIL
    b.eq    11f
    cmp     w0, #APP_BROWSER
    b.eq    17f
    cmp     w0, #21
    b.eq    12f
    cmp     w0, #22
    b.eq    16f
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
    b       9f
10: mov     w0, #9
    b       9f
11: mov     w0, #10
    b       9f
16: mov     w0, #19
    b       9f
17: mov     w0, #25
    b       9f
12: mov     w0, #11
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fm_type_icon: w0=x w1=y w2=tipo (22x22)
// Icone de tipo squircle (raio 22,4% = 5px) renderizado
// com SSAA 4x e cache por tipo (ssaa_draw em gui.S).
fm_type_icon:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    sub     sp, sp, #64
    str     w19, [sp]
    str     w20, [sp, #4]
    mov     w0, #22
    str     w0, [sp, #8]
    str     w0, [sp, #12]
    adrp    x0, fm_type_icon_cb
    add     x0, x0, :lo12:fm_type_icon_cb
    str     x0, [sp, #16]
    str     w2, [sp, #24]
    str     wzr, [sp, #28]
    str     wzr, [sp, #32]
    str     wzr, [sp, #36]
    mov     w0, #3
    str     w0, [sp, #40]
    mov     x0, sp
    bl      ssaa_draw
    add     sp, sp, #64
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// Macros de escala do icone de tipo: coordenadas logicas
// 22x22 multiplicadas por SS (w22), origem w19/w20.
.macro FMS reg, val
    mov     \reg, #\val
    mul     \reg, \reg, w22
.endm
.macro FMX reg, val
    FMS     \reg, \val
    add     \reg, w19, \reg
.endm
.macro FMY reg, val
    FMS     \reg, \val
    add     \reg, w20, \reg
.endm
.macro FMRECT dx, dy, w, h, cor
    FMX     w0, \dx
    FMY     w1, \dy
    FMS     w2, \w
    FMS     w3, \h
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_rect
.endm
.macro FMRRECT dx, dy, w, h, r, cor
    FMX     w0, \dx
    FMY     w1, \dy
    FMS     w2, \w
    FMS     w3, \h
    FMS     w4, \r
    movz    w5, #(\cor & 0xFFFF)
    movk    w5, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_squircle_rect
.endm
.macro FMCIRC cx, cy, r, cor
    FMX     w0, \cx
    FMY     w1, \cy
    FMS     w2, \r
    movz    w3, #(\cor & 0xFFFF)
    movk    w3, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      fill_circle
.endm
.macro FMLINE x0, y0, x1, y1, cor
    FMX     w0, \x0
    FMY     w1, \y0
    FMX     w2, \x1
    FMY     w3, \y1
    movz    w4, #(\cor & 0xFFFF)
    movk    w4, #((\cor >> 16) & 0xFFFF), lsl #16
    bl      draw_line
.endm

// fm_type_icon_cb: w0=tipo w1=escala*256 w2=origem hi-res
fm_type_icon_cb:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w2                 // ox
    mov     w20, w2                 // oy
    mov     w21, w0                 // tipo
    lsr     w22, w1, #8             // SS
    lsl     w0, w22, #1
    adrp    x1, line_thickness
    add     x1, x1, :lo12:line_thickness
    str     w0, [x1]
    adrp    x0, fm_kind_colors
    add     x0, x0, :lo12:fm_kind_colors
    ldr     w4, [x0, w21, uxtw #2]
    add     x0, x0, #104
    ldr     w5, [x0, w21, uxtw #2]
    mov     w0, w19
    mov     w1, w20
    FMS     w2, 22
    mov     w3, #0                  // raio 22,4% automatico
    bl      icon_tile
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
    cmp     w21, #9
    b.eq    ft_folder
    cmp     w21, #10
    b.eq    ft_email
    cmp     w21, #11
    b.eq    ft_pia
    cmp     w21, #12
    b.eq    ft_sistema
    cmp     w21, #13
    b.eq    ft_usuario
    cmp     w21, #14
    b.eq    ft_text
    cmp     w21, #15
    b.eq    ft_image
    cmp     w21, #16
    b.eq    ft_audio
    cmp     w21, #17
    b.eq    ft_video
    cmp     w21, #18
    b.eq    ft_downloads
    cmp     w21, #19
    b.eq    ft_fontes
    cmp     w21, #20
    b.eq    ft_pia
    cmp     w21, #21
    b.eq    ft_config
    cmp     w21, #22
    b.eq    ft_lixeira
    cmp     w21, #23
    b.eq    ft_dados
    cmp     w21, #24
    b.eq    ft_recup
    cmp     w21, #25
    b.eq    ft_web
    // desconhecido: "?" vetorial (arco de pontos + haste)
    FMCIRC 8, 7, 2, GUI_WHITE
    FMCIRC 11, 5, 2, GUI_WHITE
    FMCIRC 14, 7, 2, GUI_WHITE
    FMCIRC 13, 10, 2, GUI_WHITE
    FMCIRC 11, 12, 2, GUI_WHITE
    FMCIRC 11, 17, 2, GUI_WHITE
    b       ft_done
ft_web:         // globo (pagina web)
    FMCIRC 11, 11, 8, GUI_WHITE
    FMCIRC 11, 11, 6, 0x00BFE3F2
    FMRECT 4, 10, 14, 2, 0x000E5A7A
    FMRECT 10, 4, 2, 14, 0x000E5A7A
    FMCIRC 11, 11, 2, COL_AMBER
    b       ft_done
ft_text:
    FMRRECT 6, 4, 10, 14, 2, GUI_WHITE
    FMRECT 8, 7, 6, 2, COL_GREY
    FMRECT 8, 11, 6, 2, COL_GREY
    FMRECT 8, 15, 4, 2, COL_GREY
    b       ft_done
ft_image:
    FMCIRC 15, 7, 3, COL_AMBER_L
    FMX     w0, 11
    FMY     w1, 9
    FMS     w2, 7
    FMS     w3, 9
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_up
    b       ft_done
ft_audio:
    FMRECT 13, 4, 3, 11, GUI_WHITE
    FMCIRC 9, 15, 4, GUI_WHITE
    FMLINE 13, 4, 18, 7, COL_AMBER_L
    FMLINE 16, 4, 16, 11, GUI_WHITE
    b       ft_done
ft_midi:
    FMRRECT 4, 6, 14, 10, 2, GUI_WHITE
    FMRECT 7, 6, 3, 7, GUI_BLACK
    FMRECT 12, 6, 3, 7, GUI_BLACK
    b       ft_done
ft_video:
    FMX     w0, 8
    FMY     w1, 11
    FMS     w2, 5
    FMS     w3, 8
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_right
    b       ft_done
ft_sheet:
    FMRRECT 5, 5, 12, 12, 2, GUI_WHITE
    FMRECT 9, 5, 1, 12, COL_GREY
    FMRECT 13, 5, 1, 12, COL_GREY
    FMRECT 5, 9, 12, 1, COL_GREY
    FMRECT 5, 13, 12, 1, COL_GREY
    b       ft_done
ft_slides:
    FMRRECT 4, 5, 14, 10, 2, GUI_WHITE
    FMRECT 7, 10, 3, 4, COL_TEAL_L
    FMRECT 11, 8, 3, 6, COL_AMBER
    b       ft_done
ft_config:
    FMCIRC 11, 11, 6, GUI_WHITE
    FMX     w0, 11
    FMY     w1, 11
    FMS     w2, 3
    adrp    x3, fm_kind_colors
    add     x3, x3, :lo12:fm_kind_colors
    ldr     w3, [x3, #136]
    bl      fill_circle
    FMRECT 10, 2, 2, 4, GUI_WHITE
    FMRECT 10, 16, 2, 4, GUI_WHITE
    FMRECT 2, 10, 4, 2, GUI_WHITE
    FMRECT 16, 10, 4, 2, GUI_WHITE
    b       ft_done
ft_folder:
    FMRRECT 3, 5, 8, 4, 1, GUI_WHITE
    FMRRECT 3, 8, 16, 10, 2, GUI_WHITE
    FMRECT 6, 12, 10, 2, COL_AMBER
    b       ft_done
ft_email:
    FMRRECT 3, 6, 16, 11, 2, GUI_WHITE
    FMLINE 4, 7, 11, 12, COL_TEAL_L
    FMLINE 18, 7, 11, 12, COL_TEAL_L
    b       ft_done
ft_pia:
    FMRRECT 4, 4, 6, 6, 2, GUI_WHITE
    FMRRECT 12, 4, 6, 6, 2, COL_AMBER_L
    FMRRECT 4, 12, 6, 6, 2, COL_AMBER_L
    FMRRECT 12, 12, 6, 6, 2, GUI_WHITE
    b       ft_done
ft_sistema:
    FMCIRC 11, 11, 7, GUI_WHITE
    FMCIRC 11, 11, 3, COL_TEAL
    FMRECT 10, 2, 2, 4, GUI_WHITE
    FMRECT 10, 16, 2, 4, GUI_WHITE
    FMRECT 2, 10, 4, 2, GUI_WHITE
    FMRECT 16, 10, 4, 2, GUI_WHITE
    b       ft_done
ft_usuario:
    FMCIRC 11, 8, 4, GUI_WHITE
    FMRRECT 4, 14, 14, 6, 3, GUI_WHITE
    b       ft_done
ft_downloads:
    FMRECT 9, 3, 4, 9, GUI_WHITE
    FMX     w0, 11
    FMY     w1, 12
    FMS     w2, 6
    FMS     w3, 6
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_down
    FMRECT 4, 19, 14, 2, COL_AMBER_L
    b       ft_done
ft_fontes:
    FMLINE 6, 18, 11, 4, GUI_WHITE
    FMLINE 16, 18, 11, 4, GUI_WHITE
    FMRECT 8, 13, 6, 2, COL_AMBER_L
    b       ft_done
ft_lixeira:
    FMRRECT 5, 6, 12, 13, 2, GUI_WHITE
    FMRECT 4, 4, 14, 2, COL_AMBER_L
    FMRECT 8, 9, 2, 7, COL_GREY
    FMRECT 12, 9, 2, 7, COL_GREY
    b       ft_done
ft_dados:
    FMRRECT 4, 4, 14, 5, 2, GUI_WHITE
    FMRRECT 4, 10, 14, 5, 2, COL_AMBER_L
    FMRRECT 4, 16, 14, 4, 2, GUI_WHITE
    b       ft_done
ft_recup:
    FMCIRC 11, 11, 7, GUI_WHITE
    FMCIRC 11, 11, 4, COL_TEAL
    FMRECT 10, 4, 3, 3, COL_AMBER_L
    b       ft_done
ft_done:
    adrp    x0, line_thickness
    add     x0, x0, :lo12:line_thickness
    str     wzr, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


// fm_toolbar_btn: w0=x w1=y w2=w x3=rotulo w4=icone
// (0 abrir 1 lixo 2 duplicar 3 atualizar 4 restaurar
//  5 esvaziar/X - mesmos IDs do sistema de botoes)
// w5=estilo (0 secundario 1 primario 2 destrutivo).
// Altura 34, hover/pressionado automaticos.
fm_toolbar_btn:
    // entrada: w0 x, w1 y, w2 w, x3 rotulo, w4 icone,
    // w5: 0 secundario, 1 primario, 2 destrutivo
    mov     w7, w4
    mov     x4, x3
    mov     w6, #BTN_AUTO
    mov     w3, #34
    cmp     w5, #2
    b.eq    1f
    cmp     w5, #1
    b.eq    2f
    mov     w5, #BTN_SECONDARY
    b       draw_button2
2:  mov     w5, #BTN_PRIMARY
    b       draw_button2
1:  mov     w5, #BTN_DESTRUCTIVE
    b       draw_button2

// Dialogo de instalacao .pia (Sim/Nao): nome/versao via
// pia_info_hook quando existir; tamanho da entrada.
// Confirmar chama pia_install_hook(caminho); sem hook,
// status honesto (carregador ainda nao disponivel).
fm_pia_open_dialog:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                 // entrada
    mov     x0, x19
    adrp    x1, fm_pia_path
    add     x1, x1, :lo12:fm_pia_path
    bl      fm_entry_path
    ldr     x0, [x19, #256]
    adrp    x1, fm_pia_size
    add     x1, x1, :lo12:fm_pia_size
    str     x0, [x1]
    adrp    x0, fm_pia_name
    add     x0, x0, :lo12:fm_pia_name
    mov     x1, x19
    bl      fm_strcpy
    adrp    x0, fm_pia_version
    add     x0, x0, :lo12:fm_pia_version
    adrp    x1, str_pia_version_unknown
    add     x1, x1, :lo12:str_pia_version_unknown
    bl      fm_strcpy
    adrp    x0, pia_info_hook
    add     x0, x0, :lo12:pia_info_hook
    ldr     x0, [x0]
    cbz     x0, 1f
    adrp    x0, fm_pia_path
    add     x0, x0, :lo12:fm_pia_path
    adrp    x1, fm_pia_name
    add     x1, x1, :lo12:fm_pia_name
    adrp    x2, fm_pia_version
    add     x2, x2, :lo12:fm_pia_version
    adrp    x3, pia_info_hook
    add     x3, x3, :lo12:pia_info_hook
    ldr     x3, [x3]
    blr     x3
1:  adrp    x0, fm_pia_dialog
    add     x0, x0, :lo12:fm_pia_dialog
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

fm_pia_confirm:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, fm_pia_dialog
    add     x0, x0, :lo12:fm_pia_dialog
    str     wzr, [x0]
    adrp    x0, pia_install_hook
    add     x0, x0, :lo12:pia_install_hook
    ldr     x0, [x0]
    cbz     x0, 8f
    adrp    x0, fm_pia_path
    add     x0, x0, :lo12:fm_pia_path
    adrp    x1, pia_install_hook
    add     x1, x1, :lo12:pia_install_hook
    ldr     x1, [x1]
    blr     x1
    cbnz    w0, 8f
    bl      pia_wm_refresh          // gaveta com o novo .pia
    adrp    x0, str_pia_installed
    add     x0, x0, :lo12:str_pia_installed
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  adrp    x0, str_pia_unavailable
    add     x0, x0, :lo12:str_pia_unavailable
    bl      fm_set_status
9:  ldp     x19, x30, [sp], #16
    ret

// fm_draw_pia_dialog: w0=cx w1=cy w2=cw w3=ch (conteudo)
fm_draw_pia_dialog:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    // veu
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    movz    w5, #7206
    movk    w5, #4, lsl #16
    mov     w6, #110
    bl      blend_squircle_rect
    // cartao centrado 420x220
    lsr     w0, w21, #1
    add     w0, w19, w0
    sub     w0, w0, #210
    str     w0, [sp, #40]
    lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w1, w1, #110
    str     w1, [sp, #44]
    ldr     w0, [sp, #40]
    ldr     w1, [sp, #44]
    mov     w2, #420
    mov     w3, #220
    mov     w4, #18
    bl      soft_shadow_rounded
    ldr     w0, [sp, #40]
    ldr     w1, [sp, #44]
    mov     w2, #420
    mov     w3, #220
    mov     w4, #18
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #61154
    movk    w6, #242, lsl #16
    bl      gradient_squircle_rect
    ldr     w0, [sp, #40]
    add     w0, w0, #24
    ldr     w1, [sp, #44]
    add     w1, w1, #20
    adrp    x2, str_pia_install_title
    add     x2, x2, :lo12:str_pia_install_title
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_title
    ldr     w0, [sp, #40]
    add     w0, w0, #24
    ldr     w1, [sp, #44]
    add     w1, w1, #62
    mov     w2, #11
    bl      fm_type_icon
    ldr     w0, [sp, #40]
    add     w0, w0, #56
    ldr     w1, [sp, #44]
    add     w1, w1, #64
    adrp    x2, fm_pia_name
    add     x2, x2, :lo12:fm_pia_name
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    ldr     w0, [sp, #40]
    add     w0, w0, #56
    ldr     w1, [sp, #44]
    add     w1, w1, #90
    adrp    x2, fm_pia_version
    add     x2, x2, :lo12:fm_pia_version
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    adrp    x0, fm_pia_size
    add     x0, x0, :lo12:fm_pia_size
    ldr     x0, [x0]
    adrp    x1, fm_num_buf
    add     x1, x1, :lo12:fm_num_buf
    bl      fmt_size_bytes
    ldr     w0, [sp, #40]
    add     w0, w0, #56
    ldr     w1, [sp, #44]
    add     w1, w1, #114
    adrp    x2, fm_num_buf
    add     x2, x2, :lo12:fm_num_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    // botoes Sim / Nao
    ldr     w0, [sp, #40]
    add     w0, w0, #196
    ldr     w1, [sp, #44]
    add     w1, w1, #160
    mov     w2, #96
    mov     w3, #38
    adrp    x4, str_btn_no
    add     x4, x4, :lo12:str_btn_no
    mov     w5, #BTN_SECONDARY
    mov     w6, #BTN_AUTO
    mov     w7, #-1
    bl      draw_button2
    ldr     w0, [sp, #40]
    add     w0, w0, #300
    ldr     w1, [sp, #44]
    add     w1, w1, #160
    mov     w2, #96
    mov     w3, #38
    adrp    x4, str_btn_yes
    add     x4, x4, :lo12:str_btn_yes
    mov     w5, #BTN_PRIMARY
    mov     w6, #BTN_AUTO
    mov     w7, #13
    bl      draw_button2
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fm_draw_tree: w0=x w1=y w2=altura (arvore de pastas)
fm_draw_tree:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    // fundo da arvore
    mov     w0, w19
    mov     w1, w20
    mov     w2, #186
    mov     w3, w21
    mov     w4, #12
    movz    w5, #61938
    movk    w5, #234, lsl #16
    movz    w6, #59626
    movk    w6, #220, lsl #16
    bl      gradient_squircle_rect
    adrp    x0, fm_tree_count
    add     x0, x0, :lo12:fm_tree_count
    ldr     w22, [x0]
    mov     w23, #0                 // i
1:  cmp     w23, w22
    b.ge    9f
    mov     w0, #24
    mul     w0, w23, w0
    add     w0, w0, #28
    cmp     w0, w21
    b.gt    9f
    add     w24, w20, w0
    sub     w24, w24, #24           // y da linha
    adrp    x0, fm_tree
    add     x0, x0, :lo12:fm_tree
    mov     w1, #48
    mul     w1, w23, w1
    add     x0, x0, w1, uxtw
    str     x0, [sp, #56]
    // destaque pasta atual
    ldr     w1, [x0, #36]
    adrp    x2, fm_cur_id
    add     x2, x2, :lo12:fm_cur_id
    ldr     w2, [x2]
    cmp     w1, w2
    b.ne    2f
    add     w0, w19, #4
    mov     w1, w24
    mov     w2, #178
    mov     w3, #24
    mov     w4, #8
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
2:  ldr     x0, [sp, #56]
    ldr     w1, [x0, #32]           // profundidade
    mov     w2, #14
    mul     w1, w1, w2
    add     w1, w1, w19
    str     w1, [sp, #64]           // x base indentado
    // setinha expandir/colapsar
    ldr     x0, [sp, #56]
    ldr     w0, [x0, #44]
    cbz     w0, 3f
    adrp    x2, str_tree_open
    add     x2, x2, :lo12:str_tree_open
    b       4f
3:  adrp    x2, str_tree_closed
    add     x2, x2, :lo12:str_tree_closed
4:  ldr     w0, [sp, #64]
    add     w0, w0, #6
    add     w1, w24, #4
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      draw_text_t
    // icone pasta
    ldr     w0, [sp, #64]
    add     w0, w0, #20
    add     w1, w24, #1
    mov     w2, #9
    bl      fm_type_icon
    // nome
    ldr     w0, [sp, #64]
    add     w0, w0, #46
    add     w1, w24, #4
    ldr     x2, [sp, #56]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w23, w23, #1
    b       1b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fm_draw_list: w0=1 lixeira
fm_draw_list:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #96]
    mov     w19, w0
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w20, [x0]
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w21, [x0]
    adrp    x0, win_content_w
    add     x0, x0, :lo12:win_content_w
    ldr     w22, [x0]
    adrp    x0, win_content_h
    add     x0, x0, :lo12:win_content_h
    ldr     w23, [x0]
    // barra de ferramentas
    mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, #42
    mov     w4, #14
    movz    w5, #31372
    movk    w5, #30, lsl #16
    movz    w6, #19034
    movk    w6, #14, lsl #16
    bl      gradient_squircle_rect
    cbz     w19, 1f
    add     w0, w20, #4
    add     w1, w21, #4
    mov     w2, #130
    adrp    x3, str_btn_restore
    add     x3, x3, :lo12:str_btn_restore
    mov     w4, #4
    mov     w5, #1
    bl      fm_toolbar_btn
    adrp    x0, tr_confirm
    add     x0, x0, :lo12:tr_confirm
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x3, str_btn_confirm
    add     x3, x3, :lo12:str_btn_confirm
    b       3f
2:  adrp    x3, str_btn_empty
    add     x3, x3, :lo12:str_btn_empty
3:  add     w0, w20, #142
    add     w1, w21, #4
    mov     w2, #130
    mov     w4, #5
    mov     w5, #BTN_DESTRUCTIVE
    bl      fm_toolbar_btn
    add     w0, w20, #280
    add     w1, w21, #4
    mov     w2, #120
    adrp    x3, str_btn_refresh
    add     x3, x3, :lo12:str_btn_refresh
    mov     w4, #3
    mov     w5, #0
    bl      fm_toolbar_btn
    b       4f
1:  add     w0, w20, #4
    add     w1, w21, #6
    adrp    x2, fm_menus
    add     x2, x2, :lo12:fm_menus
    mov     w3, #5
    bl      menubar_draw
    add     w0, w20, #470
    add     w1, w21, #4
    mov     w2, #104
    adrp    x3, str_btn_open
    add     x3, x3, :lo12:str_btn_open
    mov     w4, #0
    mov     w5, #1
    bl      fm_toolbar_btn
    add     w0, w20, #582
    add     w1, w21, #4
    mov     w2, #104
    adrp    x3, str_btn_trash
    add     x3, x3, :lo12:str_btn_trash
    mov     w4, #1
    mov     w5, #0
    bl      fm_toolbar_btn
4:  // breadcrumb / entrada de texto (so Arquivos)
    cbnz    w19, 4f
    add     w0, w20, #4
    add     w1, w21, #44
    mov     w2, #84
    adrp    x3, str_btn_back
    add     x3, x3, :lo12:str_btn_back
    mov     w4, #17
    mov     w5, #0
    bl      fm_toolbar_btn
    adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    ldr     w0, [x0]
    cbz     w0, 5f
    add     w0, w20, #96
    add     w1, w21, #48
    cmp     w0, #0
    adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    6f
    adrp    x2, str_input_newfolder
    add     x2, x2, :lo12:str_input_newfolder
    b       7f
6:  adrp    x2, str_input_rename
    add     x2, x2, :lo12:str_input_rename
7:  add     w0, w20, #96
    add     w1, w21, #48
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      draw_text_t
    add     w0, w20, #300
    add     w1, w21, #48
    adrp    x2, fm_input_buf
    add     x2, x2, :lo12:fm_input_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    b       4f
5:  add     w0, w20, #96
    add     w1, w21, #48
    adrp    x2, fm_cur_path
    add     x2, x2, :lo12:fm_cur_path
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      draw_text_t
4:  // cartao da lista
    mov     w0, w20
    add     w1, w21, #76
    mov     w2, w22
    sub     w3, w23, #140
    mov     w4, #14
    bl      soft_shadow_rounded
    mov     w0, w20
    add     w1, w21, #76
    mov     w2, w22
    sub     w3, w23, #140
    mov     w4, #14
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #61154
    movk    w6, #242, lsl #16
    bl      gradient_squircle_rect
    // arvore esquerda + lista deslocada (Arquivos)
    str     w20, [sp, #48]
    str     w22, [sp, #52]
    cbnz    w19, 4f
    add     w0, w20, #194
    str     w0, [sp, #48]
    sub     w0, w22, #194
    str     w0, [sp, #52]
    add     w0, w20, #4
    add     w1, w21, #80
    sub     w2, w23, #148
    bl      fm_draw_tree
4:  // cabecalho
    ldr     w0, [sp, #48]
    add     w0, w0, #44
    add     w1, w21, #80
    adrp    x2, str_col_name
    add     x2, x2, :lo12:str_col_name
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    ldr     w0, [sp, #52]
    sub     w0, w0, #170
    ldr     w1, [sp, #48]
    add     w0, w0, w1
    add     w1, w21, #80
    adrp    x2, str_col_type
    add     x2, x2, :lo12:str_col_type
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    adrp    x0, str_col_size
    add     x0, x0, :lo12:str_col_size
    mov     w1, #0
    bl      text_width_p
    ldr     w1, [sp, #52]
    sub     w1, w1, #18
    ldr     w2, [sp, #48]
    add     w1, w1, w2
    sub     w0, w1, w0
    add     w1, w21, #80
    adrp    x2, str_col_size
    add     x2, x2, :lo12:str_col_size
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    ldr     w0, [sp, #48]
    add     w0, w0, #14
    add     w1, w21, #96
    ldr     w2, [sp, #52]
    sub     w2, w2, #28
    mov     w3, #1
    movz    w4, #56520
    movk    w4, #227, lsl #16
    bl      fill_rect
    cbz     w19, 1f
    adrp    x0, tr_count
    add     x0, x0, :lo12:tr_count
    ldr     w24, [x0]
    adrp    x0, tr_sel
    add     x0, x0, :lo12:tr_sel
    ldr     w0, [x0]
    str     w0, [sp, #80]
    b       2f
1:  adrp    x0, fm_count
    add     x0, x0, :lo12:fm_count
    ldr     w24, [x0]
    adrp    x0, fm_sel
    add     x0, x0, :lo12:fm_sel
    ldr     w0, [x0]
    str     w0, [sp, #80]
2:  adrp    x0, fm_ok
    add     x0, x0, :lo12:fm_ok
    ldr     w0, [x0]
    cbnz    w0, 3f
    // estado de erro cuidado
    add     w0, w20, #60
    add     w1, w21, #120
    sub     w2, w22, #120
    mov     w3, #110
    mov     w4, #16
    movz    w5, #59876
    movk    w5, #251, lsl #16
    movz    w6, #55502
    movk    w6, #246, lsl #16
    bl      gradient_rounded_rect
    mov     w0, #APP_TRASH
    lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w1, w1, #28
    add     w2, w21, #128
    mov     w3, #0
    mov     w4, #56
    mov     w5, #0
    mov     w6, #0
    mov     w7, #0
    mov     w8, #0
    bl      draw_app_icon_ex
    adrp    x0, str_fm_nosd
    add     x0, x0, :lo12:str_fm_nosd
    bl      text_width
    lsr     w0, w0, #1
    lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w0, w1, w0
    add     w1, w21, #196
    adrp    x2, str_fm_nosd
    add     x2, x2, :lo12:str_fm_nosd
    movz    w3, #20285
    movk    w3, #217, lsl #16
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
    mov     w3, #0
    mov     w4, #56
    mov     w5, #0
    mov     w6, #0
    mov     w7, #0
    mov     w8, #0
    bl      draw_app_icon_ex
    cbz     w19, 1f
    adrp    x0, str_tr_empty
    add     x0, x0, :lo12:str_tr_empty
    b       2f
1:  adrp    x0, str_fm_empty
    add     x0, x0, :lo12:str_fm_empty
2:  str     x0, [sp, #56]
    bl      text_width
    lsr     w0, w0, #1
    lsr     w1, w22, #1
    add     w1, w20, w1
    sub     w0, w1, w0
    add     w1, w21, #204
    ldr     x2, [sp, #56]
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    b       fm_draw_footer
3:  sub     w0, w23, #140
    mov     w1, #26
    udiv    w0, w0, w1
    str     w0, [sp, #84]
    ldr     w1, [sp, #80]
    adrp    x2, fm_scroll
    add     x2, x2, :lo12:fm_scroll
    cbz     w19, 1f
    adrp    x2, tr_scroll
    add     x2, x2, :lo12:tr_scroll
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
    add     w1, w1, #98
    str     w1, [sp, #72]
    // linhas alternadas / selecao
    ldr     w2, [sp, #80]
    cmp     w0, w2
    b.ne    1f
    ldr     w0, [sp, #48]
    add     w0, w0, #6
    ldr     w1, [sp, #72]
    ldr     w2, [sp, #52]
    sub     w2, w2, #12
    mov     w3, #24
    mov     w4, #8
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
    b       2f
1:  tst     w0, #1
    b.eq    2f
    ldr     w0, [sp, #48]
    add     w0, w0, #6
    ldr     w1, [sp, #72]
    ldr     w2, [sp, #52]
    sub     w2, w2, #12
    mov     w3, #24
    mov     w4, #8
    movz    w5, #61154
    movk    w5, #242, lsl #16
    bl      fill_squircle_rect
2:  ldr     w0, [sp, #92]
    mov     w1, w19
    bl      fm_entry
    str     x0, [sp, #56]
    mov     x2, x0
    str     x2, [sp, #64]
    ldr     w0, [x0, #268]
    cbnz    w0, 1f
    mov     x0, x2
    bl      fm_kind
    b       2f
1:  mov     w0, #9
2:  ldr     w1, [sp, #48]
    add     w1, w1, #12
    ldr     w2, [sp, #72]
    add     w2, w2, #1
    mov     w3, w0
    mov     w0, w1
    mov     w1, w2
    mov     w2, w3
    bl      fm_type_icon
    ldr     w0, [sp, #48]
    add     w0, w0, #44
    ldr     w1, [sp, #72]
    add     w1, w1, #4
    ldr     x2, [sp, #64]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    ldr     x0, [sp, #56]
    ldr     w0, [x0, #268]
    cbz     w0, 1f
    adrp    x2, str_type_folder
    add     x2, x2, :lo12:str_type_folder
    b       2f
1:  ldr     x0, [sp, #64]
    bl      fm_type
    mov     x2, x1
2:  ldr     w0, [sp, #52]
    sub     w0, w0, #170
    ldr     w1, [sp, #48]
    add     w0, w0, w1
    ldr     w1, [sp, #72]
    add     w1, w1, #4
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    ldr     x0, [sp, #56]
    ldr     w0, [x0, #268]
    cbnz    w0, 1f
    ldr     x0, [sp, #56]
    ldr     x0, [x0, #256]
    adrp    x1, fm_num_buf
    add     x1, x1, :lo12:fm_num_buf
    bl      fmt_size_bytes
    adrp    x0, fm_num_buf
    add     x0, x0, :lo12:fm_num_buf
    bl      text_width
    ldr     w1, [sp, #52]
    sub     w1, w1, #18
    ldr     w2, [sp, #48]
    add     w1, w1, w2
    sub     w0, w1, w0
    ldr     w1, [sp, #72]
    add     w1, w1, #4
    adrp    x2, fm_num_buf
    add     x2, x2, :lo12:fm_num_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
1:  ldr     w0, [sp, #92]
    add     w0, w0, #1
    str     w0, [sp, #92]
    b       fm_row_loop
fm_draw_footer:
    adrp    x0, fm_pia_dialog
    add     x0, x0, :lo12:fm_pia_dialog
    ldr     w0, [x0]
    cbz     w0, 1f
    cbz     w19, 2f
1:  b       fm_footer_body
2:  mov     w0, w20
    mov     w1, w21
    mov     w2, w22
    mov     w3, w23
    bl      fm_draw_pia_dialog
fm_footer_body:
    // usado/livre + barra de ocupacao + estado
    add     w0, w20, #8
    add     w1, w21, w23
    sub     w1, w1, #56
    adrp    x2, str_fm_used
    add     x2, x2, :lo12:str_fm_used
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    adrp    x0, fm_used_kb
    add     x0, x0, :lo12:fm_used_kb
    ldr     x0, [x0]
    adrp    x1, fm_num_buf
    add     x1, x1, :lo12:fm_num_buf
    bl      fmt_size_kb
    add     w0, w20, #58
    add     w1, w21, w23
    sub     w1, w1, #56
    adrp    x2, fm_num_buf
    add     x2, x2, :lo12:fm_num_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w20, #178
    add     w1, w21, w23
    sub     w1, w1, #56
    adrp    x2, str_fm_free
    add     x2, x2, :lo12:str_fm_free
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    adrp    x0, fm_free_kb
    add     x0, x0, :lo12:fm_free_kb
    ldr     x0, [x0]
    adrp    x1, fm_num_buf
    add     x1, x1, :lo12:fm_num_buf
    bl      fmt_size_kb
    add     w0, w20, #220
    add     w1, w21, w23
    sub     w1, w1, #56
    adrp    x2, fm_num_buf
    add     x2, x2, :lo12:fm_num_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    // barra
    add     w0, w20, #330
    add     w1, w21, w23
    sub     w1, w1, #54
    sub     w2, w22, #338
    mov     w3, #10
    mov     w4, #5
    movz    w5, #56520
    movk    w5, #227, lsl #16
    bl      fill_rounded_rect
    adrp    x0, fm_used_kb
    add     x0, x0, :lo12:fm_used_kb
    ldr     x0, [x0]
    adrp    x1, fm_free_kb
    add     x1, x1, :lo12:fm_free_kb
    ldr     x1, [x1]
    add     x2, x0, x1
    cbz     x2, 1f
    sub     w3, w22, #338
    mul     x3, x3, x0
    udiv    x2, x3, x2
    cbz     w2, 1f
    add     w0, w20, #330
    add     w1, w21, w23
    sub     w1, w1, #54
    mov     w3, #10
    mov     w4, #5
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_rounded_rect
1:  add     w0, w20, #8
    add     w1, w21, w23
    sub     w1, w1, #30
    cbz     w19, 1f
    adrp    x2, tr_status
    add     x2, x2, :lo12:tr_status
    b       2f
1:  adrp    x2, fm_status
    add     x2, x2, :lo12:fm_status
2:  ldr     x2, [x2]
    movz    w3, #19034
    movk    w3, #14, lsl #16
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
    adrp    x1, tr_sel
    add     x1, x1, :lo12:tr_sel
    ldr     w0, [x1]
    mov     w1, #1
    b       fm_entry
1:  adrp    x1, fm_sel
    add     x1, x1, :lo12:fm_sel
    ldr     w0, [x1]
    mov     w1, #0
    b       fm_entry

// fm_is_folder: x0=nome -> w0=1 se termina em '/' ou ".."
fm_is_folder:
    ldrb    w1, [x0]
    cmp     w1, #'.'
    b.ne    1f
    ldrb    w1, [x0, #1]
    cmp     w1, #'.'
    b.ne    1f
    ldrb    w1, [x0, #2]
    cbz     w1, 8f
1:  mov     w1, #0
2:  ldrb    w2, [x0, x1]
    cbz     w2, 3f
    add     w1, w1, #1
    b       2b
3:  cbz     w1, 9f
    sub     w1, w1, #1
    ldrb    w2, [x0, x1]
    cmp     w2, #'/'
    b.eq    8f
9:  mov     w0, #0
    ret
8:  mov     w0, #1
    ret

// // fm_sel_entry: w0=lixeira -> x0=entrada ou 0
fm_sel_entry:
    b       fm_selected_name

// fm_entry_path: x0=entrada x1=buf -> caminho completo
fm_entry_path:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x1
    ldr     w0, [x0, #264]
    mov     x1, x19
    mov     w2, #1023
    bl      fs_path_of
    ldp     x19, x30, [sp], #16
    ret

// fm_join_cur: x0=nome x1=buf -> caminho na pasta atual
fm_join_cur:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x20
    adrp    x1, fm_cur_path
    add     x1, x1, :lo12:fm_cur_path
    bl      fm_strcpy
    // se nao termina em '/', acrescentar
    mov     x0, x20
    bl      fm_strlen
    cbz     w0, 1f
    sub     w1, w0, #1
    ldrb    w2, [x20, x1]
    cmp     w2, #'/'
    b.eq    1f
    mov     w2, #'/'
    strb    w2, [x20, x0]
    add     w0, w0, #1
    strb    wzr, [x20, x0]
1:  mov     x0, x20
    bl      fm_strlen
    add     x0, x20, w0, uxtw
    mov     x1, x19
    bl      fm_strcpy
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fm_strcpy:                          // x0=dst x1=src
    mov     w2, #0
1:  ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    cbz     w3, 2f
    add     w2, w2, #1
    b       1b
2:  ret
fm_strlen:                          // x0 -> w0
    mov     x1, x0
    mov     w0, #0
1:  ldrb    w2, [x1, x0]
    cbz     w2, 2f
    add     w0, w0, #1
    b       1b
2:  ret

files_back:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, fm_cur_id
    add     x0, x0, :lo12:fm_cur_id
    ldr     w0, [x0]
    cbz     w0, 9f
    bl      fs_parent_of
    cmp     w0, #0
    b.lt    9f
    adrp    x1, fm_cur_id
    add     x1, x1, :lo12:fm_cur_id
    str     w0, [x1]
    adrp    x0, fm_sel
    add     x0, x0, :lo12:fm_sel
    str     wzr, [x0]
    adrp    x0, fm_scroll
    add     x0, x0, :lo12:fm_scroll
    str     wzr, [x0]
    bl      files_refresh
9:  ldp     x19, x30, [sp], #16
    ret


// fm_pick_apply: x0=entrada; modo plano de fundo
fm_pick_apply:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x0, x19
    adrp    x1, ext_bmp
    add     x1, x1, :lo12:ext_bmp
    bl      fm_ext_is
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, ext_png
    add     x1, x1, :lo12:ext_png
    bl      fm_ext_is
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, ext_jpg
    add     x1, x1, :lo12:ext_jpg
    bl      fm_ext_is
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, ext_jpeg
    add     x1, x1, :lo12:ext_jpeg
    bl      fm_ext_is
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, ext_gif
    add     x1, x1, :lo12:ext_gif
    bl      fm_ext_is
    cbnz    w0, 1f
    adrp    x0, str_fm_pick_bad
    add     x0, x0, :lo12:str_fm_pick_bad
    bl      fm_set_status
    b       9f
1:  mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      wp_set_file
    cbnz    w0, 2f
    adrp    x0, fm_pick_wallpaper
    add     x0, x0, :lo12:fm_pick_wallpaper
    str     wzr, [x0]
    adrp    x0, str_fm_help
    add     x0, x0, :lo12:str_fm_help
    bl      fm_set_status
    adrp    x0, wp_last_save_ok
    add     x0, x0, :lo12:wp_last_save_ok
    ldr     w0, [x0]
    cbz     w0, 3f
    adrp    x0, str_set_wp_applied
    add     x0, x0, :lo12:str_set_wp_applied
    bl      set_set_status
3:  mov     w0, #APP_SETTINGS
    bl      app_raise
    bl      gui_redraw_all
    b       9f
2:  adrp    x0, str_fm_pick_fail
    add     x0, x0, :lo12:str_fm_pick_fail
    bl      fm_set_status
9:  ldp     x19, x30, [sp], #16
    ret

files_open_selected:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0                 // entrada
    ldr     w0, [x19, #268]
    cbz     w0, 1f
    // pasta: entrar
    ldr     w0, [x19, #264]
    adrp    x1, fm_cur_id
    add     x1, x1, :lo12:fm_cur_id
    str     w0, [x1]
    adrp    x0, fm_sel
    add     x0, x0, :lo12:fm_sel
    str     wzr, [x0]
    adrp    x0, fm_scroll
    add     x0, x0, :lo12:fm_scroll
    str     wzr, [x0]
    bl      files_refresh
    b       9f
1:  adrp    x0, fm_pick_wallpaper
    add     x0, x0, :lo12:fm_pick_wallpaper
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     x0, x19
    bl      fm_pick_apply
    b       9f
1:  // arquivo: caminho completo em fm_path_buf, nome base x19
    mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    mov     x0, x19
    bl      fm_type
    cmp     w0, #0
    b.lt    8f
    mov     w20, w0
    cmp     w20, #22
    b.ne    1f
    adrp    x0, fm_pick_font
    add     x0, x0, :lo12:fm_pick_font
    str     wzr, [x0]
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      settings_font_open
    b       9f
1:  cmp     w20, #21
    b.ne    1f
    mov     x0, x19
    bl      fm_pia_open_dialog
    b       9f
1:  mov     w0, w20
    bl      pia_wm_factory_installed
    cbnz    w0, 1f
    adrp    x0, str_fm_app_nao_instalado
    add     x0, x0, :lo12:str_fm_app_nao_instalado
    bl      fm_set_status
    b       9f
1:  cmp     w20, #APP_EDITOR
    b.ne    1f
    // Editor .pia: deixar o caminho no pedido de abertura
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      fm_strlen
    mov     w2, w0
    adrp    x0, str_editor_pedido
    add     x0, x0, :lo12:str_editor_pedido
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fs_write_path
    b       fm_open_raise
1:  cmp     w20, #APP_EMAIL
    b.ne    1f
    mov     x0, x19
    bl      mail_open_eml
    mov     w0, w20
    bl      app_raise
    b       9f
1:  cmp     w20, #APP_BROWSER
    b.ne    1f
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      browser_open_file
    mov     w0, w20
    bl      app_raise
    bl      browser_on_open
    b       9f
1:  cmp     w20, #APP_SHEET
    b.eq    fm_open_sheet
    cmp     w20, #APP_SLIDES
    b.eq    fm_open_slides
    mov     w0, w20
    bl      md_scan
    adrp    x0, md_list_count
    add     x0, x0, :lo12:md_list_count
    ldr     w21, [x0]
    mov     w22, #0
2:  cmp     w22, w21
    b.ge    4f
    adrp    x0, md_list_names
    add     x0, x0, :lo12:md_list_names
    lsl     w1, w22, #5
    add     x0, x0, w1, uxtw
    mov     x1, x19
    bl      strcmp
    cbz     w0, 3f
    add     w22, w22, #1
    b       2b
3:  adrp    x0, md_list_sel
    add     x0, x0, :lo12:md_list_sel
    str     w22, [x0]
    b       5f
4:  // nao esta na lista do app: carregar pelo caminho
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      md_load_name
    cbnz    w0, fm_open_fail
    mov     w0, w20
    bl      md_open_loaded
    str     w0, [sp, #40]
    b       6f
5:  mov     w0, w20
    bl      md_open_current
    str     w0, [sp, #40]
6:  adrp    x0, md_loaded_app
    add     x0, x0, :lo12:md_loaded_app
    str     w20, [x0]
    mov     w0, w20
    bl      app_raise
    ldr     w0, [sp, #40]
    cbnz    w0, 9f
    cmp     w20, #APP_MUSIC
    b.ne    9f
    bl      md_music_play
    b       9f
fm_open_sheet:
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      md_load_name
    cbnz    w0, fm_open_fail
    bl      sh_load_csv
    b       fm_open_media_done
fm_open_slides:
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      md_load_name
    cbnz    w0, fm_open_fail
    bl      sl_load_prs
fm_open_media_done:
    adrp    x0, md_loaded_app
    add     x0, x0, :lo12:md_loaded_app
    str     w20, [x0]
    mov     w0, w20
    bl      md_scan
    b       fm_open_raise
fm_open_fail:
    adrp    x0, str_fm_open_err
    add     x0, x0, :lo12:str_fm_open_err
    bl      fm_set_status
    b       9f
fm_open_raise:
    mov     w0, w20
    bl      app_raise
    mov     w0, w20
    bl      app_on_open
    b       9f
8:  adrp    x0, str_fm_unknown
    add     x0, x0, :lo12:str_fm_unknown
    bl      fm_set_status
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_open_loaded: w0=app; prepara md_file_buf ja carregado
// (mesmos passos de md_open_current sem recarregar selecao)
md_open_loaded:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #APP_MIDI
    b.ne    1f
    bl      midi_stop
    bl      md_midi_load
    b       9f
1:  cmp     w19, #APP_IMAGES
    b.ne    1f
    bl      md_decode_image
    b       9f
1:  cmp     w19, #APP_MUSIC
    b.ne    1f
    bl      sound_audio_stop
    bl      md_music_parse
    b       9f
1:  cmp     w19, #APP_VIDEO
    b.ne    1f
    bl      md_video_open_loaded   // AVI/MP4/MOV/H.264 (media.S)
    b       9f
1:  mov     w0, #-1
9:  ldp     x19, x30, [sp], #16
    ret


// fm_is_protected_entry: x0=entrada -> w0=1 se pasta da
// estrutura v0.8 (caminho completo protegido)
fm_is_protected_entry:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x0, x19
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fm_entry_path
    adrp    x0, fm_path_buf2
    add     x0, x0, :lo12:fm_path_buf2       // app Configuracoes e
    bl      fs_immutable_path       // dados de configuracao:
    cbnz    w0, 7f                  // imutaveis p/ todos
    ldr     w0, [x19, #268]
    cbz     w0, 8f
    adrp    x19, fm_prot_paths
    add     x19, x19, :lo12:fm_prot_paths
1:  ldr     x1, [x19], #8
    cbz     x1, 8f
    adrp    x0, fm_path_buf2
    add     x0, x0, :lo12:fm_path_buf2
    bl      strcmp
    cbnz    w0, 1b
7:  mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldp     x19, x30, [sp], #16
    ret

files_delete_selected:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    mov     x0, x19
    bl      fm_is_protected_entry
    cbz     w0, 1f
    adrp    x0, str_fm_protegida
    add     x0, x0, :lo12:str_fm_protegida
    bl      fm_set_status
    b       9f
1:
    ldr     w0, [x19, #268]
    cbz     w0, 1f
    // pasta: confirmacao (conteudo vai p/ Lixeira)
    adrp    x0, fm_confirm_del
    add     x0, x0, :lo12:fm_confirm_del
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #1
    adrp    x1, fm_confirm_del
    add     x1, x1, :lo12:fm_confirm_del
    str     w0, [x1]
    adrp    x0, str_fm_del_folder_confirm
    add     x0, x0, :lo12:str_fm_del_folder_confirm
    bl      fm_set_status
    b       9f
1:  adrp    x0, fm_confirm_del
    add     x0, x0, :lo12:fm_confirm_del
    str     wzr, [x0]
    mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      fs_trash_path
    cbnz    w0, 8f
    adrp    x0, str_fm_trashed
    add     x0, x0, :lo12:str_fm_trashed
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  adrp    x0, str_fm_trash_err
    add     x0, x0, :lo12:str_fm_trash_err
    bl      fm_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

files_duplicate_selected:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    ldr     w0, [x19, #268]
    cbz     w0, 1f
    adrp    x0, str_fm_dup_folder
    add     x0, x0, :lo12:str_fm_dup_folder
    bl      fm_set_status
    b       9f
1:  mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    // destino: copia-<nome> na mesma pasta
    adrp    x20, fm_name_buf
    add     x20, x20, :lo12:fm_name_buf
    adrp    x1, str_copy_prefix
    add     x1, x1, :lo12:str_copy_prefix
    mov     x0, x20
    bl      fm_strcpy
    mov     x0, x20
    bl      fm_strlen
    add     x0, x20, w0, uxtw
    mov     x1, x19
    bl      fm_strcpy
    mov     x0, x20
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fm_join_cur
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fs_copy_path
    cbnz    w0, 8f
    adrp    x0, str_fm_dup_ok
    add     x0, x0, :lo12:str_fm_dup_ok
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  adrp    x0, str_fm_dup_err
    add     x0, x0, :lo12:str_fm_dup_err
    bl      fm_set_status
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// nova pasta / renomear: entrada de texto
files_new_folder:
    adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, fm_input_buf
    add     x0, x0, :lo12:fm_input_buf
    strb    wzr, [x0]
    ret
files_rename_start:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    mov     x0, x19
    bl      fm_is_protected_entry
    cbz     w0, 1f
    adrp    x0, str_fm_protegida
    add     x0, x0, :lo12:str_fm_protegida
    bl      fm_set_status
    b       9f
1:
    adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    mov     w1, #2
    str     w1, [x0]
    adrp    x0, fm_input_buf
    add     x0, x0, :lo12:fm_input_buf
    mov     x1, x19
    bl      fm_strcpy
9:  ldp     x19, x30, [sp], #16
    ret

files_input_confirm:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    adrp    x0, fm_input_buf
    add     x0, x0, :lo12:fm_input_buf
    ldrb    w0, [x0]
    cbz     w0, 8f
    adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    ldr     w19, [x0]
    str     wzr, [x0]
    cmp     w19, #1
    b.ne    1f
    adrp    x0, fm_input_buf
    add     x0, x0, :lo12:fm_input_buf
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_join_cur
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      fs_mkdir
    cmp     w0, #0
    b.lt    8f
    adrp    x0, str_fm_folder_created
    add     x0, x0, :lo12:str_fm_folder_created
    bl      fm_set_status
    bl      files_refresh
    b       9f
1:  mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    adrp    x0, fm_input_buf
    add     x0, x0, :lo12:fm_input_buf
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fm_join_cur
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fs_move
    cbnz    w0, 8f
    adrp    x0, str_fm_renamed
    add     x0, x0, :lo12:str_fm_renamed
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    str     wzr, [x0]
    adrp    x0, str_fm_op_err
    add     x0, x0, :lo12:str_fm_op_err
    bl      fm_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// mover: recortar selecionado / colar na pasta atual
files_cut_paste:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, fm_cut_active
    add     x0, x0, :lo12:fm_cut_active
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    adrp    x1, fm_cut_path
    add     x1, x1, :lo12:fm_cut_path
    bl      fm_entry_path
    adrp    x0, fm_cut_active
    add     x0, x0, :lo12:fm_cut_active
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, str_fm_cut
    add     x0, x0, :lo12:str_fm_cut
    bl      fm_set_status
    b       9f
1:  adrp    x0, fm_cut_active
    add     x0, x0, :lo12:fm_cut_active
    str     wzr, [x0]
    // nome base do recortado
    adrp    x19, fm_cut_path
    add     x19, x19, :lo12:fm_cut_path
    mov     x0, x19
    bl      fm_strlen
    mov     w1, w0
2:  cbz     w1, 3f
    sub     w1, w1, #1
    ldrb    w2, [x19, x1]
    cmp     w2, #'/'
    b.ne    2b
    add     w1, w1, #1
3:  add     x0, x19, w1, uxtw
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fm_join_cur
    adrp    x0, fm_cut_path
    add     x0, x0, :lo12:fm_cut_path
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fs_move
    cbnz    w0, 8f
    adrp    x0, str_fm_moved
    add     x0, x0, :lo12:str_fm_moved
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  adrp    x0, str_fm_op_err
    add     x0, x0, :lo12:str_fm_op_err
    bl      fm_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

trash_restore_selected:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #1
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    // destino: /Usuario/Documentos/<nome> (ou raiz)
    adrp    x0, fm_path_buf2
    add     x0, x0, :lo12:fm_path_buf2
    adrp    x1, str_restore_dir
    add     x1, x1, :lo12:str_restore_dir
    bl      fm_strcpy
    adrp    x0, fm_path_buf2
    add     x0, x0, :lo12:fm_path_buf2
    bl      fm_strlen
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    add     x0, x1, w0, uxtw
    mov     x1, x19
    bl      fm_strcpy
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    adrp    x1, fm_path_buf2
    add     x1, x1, :lo12:fm_path_buf2
    bl      fs_move
    cbnz    w0, 8f
    adrp    x0, str_tr_restored
    add     x0, x0, :lo12:str_tr_restored
    bl      tr_set_status
    bl      trash_refresh
    b       9f
8:  adrp    x0, str_tr_restore_err
    add     x0, x0, :lo12:str_tr_restore_err
    bl      tr_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

trash_empty:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    adrp    x0, tr_confirm
    add     x0, x0, :lo12:tr_confirm
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #1
    adrp    x1, tr_confirm
    add     x1, x1, :lo12:tr_confirm
    str     w0, [x1]
    adrp    x0, str_tr_confirm
    add     x0, x0, :lo12:str_tr_confirm
    bl      tr_set_status
    b       9f
1:  adrp    x0, tr_confirm
    add     x0, x0, :lo12:tr_confirm
    str     wzr, [x0]
2:  adrp    x0, tr_count
    add     x0, x0, :lo12:tr_count
    ldr     w0, [x0]
    cbz     w0, 3f
    mov     w0, #0
    mov     w1, #1
    bl      fm_entry
    cbz     x0, 3f
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    bl      fs_delete_tree
    cbnz    w0, 3f
    bl      trash_refresh
    b       2b
3:  adrp    x0, str_tr_emptied
    add     x0, x0, :lo12:str_tr_emptied
    bl      tr_set_status
    bl      trash_refresh
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret


// ---------- teclas / cliques ----------
// fm_move_sel: w0=delta w1=lixeira
fm_move_sel:
    cbz     w1, 1f
    adrp    x2, tr_sel
    add     x2, x2, :lo12:tr_sel
    adrp    x3, tr_count
    add     x3, x3, :lo12:tr_count
    b       2f
1:  adrp    x2, fm_sel
    add     x2, x2, :lo12:fm_sel
    adrp    x3, fm_count
    add     x3, x3, :lo12:fm_count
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

files_key:                          // w0=tecla
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, fm_pia_dialog
    add     x0, x0, :lo12:fm_pia_dialog
    ldr     w0, [x0]
    cbz     w0, 1f
    cmp     w19, #13
    b.eq    2f
    cmp     w19, #'s'
    b.ne    3f
2:  bl      fm_pia_confirm
    b       9f
3:  adrp    x0, fm_pia_dialog
    add     x0, x0, :lo12:fm_pia_dialog
    str     wzr, [x0]
    b       9f
1:  adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    ldr     w0, [x0]
    cbz     w0, fm_key_normal
    cmp     w19, #13
    b.eq    1f
    cmp     w19, #10
    b.ne    2f
1:  bl      files_input_confirm
    b       9f
2:  cmp     w19, #27
    b.ne    2f
    adrp    x0, fm_input_mode
    add     x0, x0, :lo12:fm_input_mode
    str     wzr, [x0]
    b       9f
2:  cmp     w19, #8
    b.eq    1f
    cmp     w19, #127
    b.ne    2f
1:  adrp    x0, fm_input_buf
    add     x0, x0, :lo12:fm_input_buf
    bl      fm_strlen
    cbz     w0, 9f
    sub     w0, w0, #1
    adrp    x1, fm_input_buf
    add     x1, x1, :lo12:fm_input_buf
    strb    wzr, [x1, x0]
    b       9f
2:  cmp     w19, #32
    b.lt    9f
    cmp     w19, #255
    b.gt    9f
    adrp    x0, fm_input_buf
    add     x0, x0, :lo12:fm_input_buf
    bl      fm_strlen
    cmp     w0, #31
    b.ge    9f
    adrp    x1, fm_input_buf
    add     x1, x1, :lo12:fm_input_buf
    strb    w19, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
    b       9f
fm_key_normal:
    adrp    x0, fm_pick_wallpaper
    add     x0, x0, :lo12:fm_pick_wallpaper
    ldr     w0, [x0]
    cbz     w0, 1f
    cmp     w19, #'q'
    b.ne    2f
    adrp    x0, fm_pick_wallpaper
    add     x0, x0, :lo12:fm_pick_wallpaper  // q: cancelar a escolha
    str     wzr, [x0]
    adrp    x0, str_fm_help
    add     x0, x0, :lo12:str_fm_help
    bl      fm_set_status
    mov     x0, #0
    bl      set_set_status
    mov     w0, #APP_SETTINGS
    bl      app_raise
    bl      gui_redraw_all
    b       9f
2:  cmp     w19, #'d'               // sem acoes destrutivas
    b.eq    9f
    cmp     w19, #'c'
    b.eq    9f
    cmp     w19, #'n'
    b.eq    9f
    cmp     w19, #'r'
    b.eq    9f
    cmp     w19, #'x'
    b.eq    9f
    cmp     w19, #'v'
    b.eq    9f
    cmp     w19, #127
    b.eq    9f
1:  cmp     w19, #257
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
2:  cmp     w19, #'n'
    b.ne    2f
    bl      files_new_folder
    b       9f
2:  cmp     w19, #'r'
    b.ne    2f
    bl      files_rename_start
    b       9f
2:  cmp     w19, #'x'
    b.eq    1f
    cmp     w19, #'v'
    b.ne    2f
1:  bl      files_cut_paste
    b       9f
2:  cmp     w19, #8
    b.eq    1f
    cmp     w19, #258
    b.ne    2f
1:  bl      files_back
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

fm_click_common:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    sub     w19, w0, #8             // cx relativo
    sub     w20, w1, #36            // cy relativo
    mov     w21, w3
    adrp    x0, fm_pia_dialog
    add     x0, x0, :lo12:fm_pia_dialog
    ldr     w0, [x0]
    cbz     w0, 1f
    cbnz    w21, 1f
    // botoes do dialogo: cartao centrado no conteudo
    // conteudo ~744x496: Sim x 510..606, Nao 406..502,
    // y 298..336 (relativos ao conteudo)
    cmp     w20, #298
    b.lt    9f
    cmp     w20, #336
    b.ge    9f
    cmp     w19, #462
    b.lt    2f
    cmp     w19, #558
    b.ge    9f
    bl      fm_pia_confirm
    b       9f
2:  cmp     w19, #406
    b.lt    9f
    cmp     w19, #454
    b.ge    9f
    adrp    x0, fm_pia_dialog
    add     x0, x0, :lo12:fm_pia_dialog
    str     wzr, [x0]
    b       9f
1:  cmp     w20, #38
    b.ge    fm_click_below
    // botoes da barra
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
1:  adrp    x0, fm_pick_wallpaper
    add     x0, x0, :lo12:fm_pick_wallpaper
    ldr     w0, [x0]
    cbz     w0, 1f
    cmp     w19, #88
    b.lt    1f
    cmp     w19, #600
    b.lt    9f
1:  cmp     w19, #466
    b.ge    2f
    mov     w0, w19
    mov     w1, w20
    adrp    x2, fm_menus
    add     x2, x2, :lo12:fm_menus
    mov     w3, #5
    mov     w4, #1
    mov     w5, #0
    bl      menubar_click
    b       9f
2:  cmp     w19, #578
    b.ge    3f
    bl      files_open_selected
    b       9f
3:  bl      files_delete_selected
    b       9f
fm_click_below:
    cbnz    w21, fm_click_rows
    cmp     w20, #76
    b.ge    fm_click_card
    // breadcrumb: Voltar
    cmp     w19, #88
    b.ge    9f
    bl      files_back
    b       9f
fm_click_card:
    cmp     w19, #194
    b.ge    fm_click_rows
    // arvore: linha de 24px a partir de y=80
    sub     w0, w20, #80
    cmp     w0, #0
    b.lt    9f
    mov     w1, #24
    udiv    w22, w0, w1
    adrp    x0, fm_tree_count
    add     x0, x0, :lo12:fm_tree_count
    ldr     w0, [x0]
    cmp     w22, w0
    b.ge    9f
    adrp    x0, fm_tree
    add     x0, x0, :lo12:fm_tree
    mov     w1, #48
    mul     w1, w22, w1
    add     x0, x0, w1, uxtw
    str     x0, [sp, #40]
    ldr     w1, [x0, #32]           // profundidade
    mov     w2, #14
    mul     w1, w1, w2
    add     w1, w1, #24             // fim da setinha
    cmp     w19, w1
    b.ge    1f
    ldr     w0, [x0, #36]
    cbz     w0, 9f
    bl      fm_toggle_expand
    bl      fm_build_tree
    b       9f
1:  ldr     x0, [sp, #40]
    ldr     w0, [x0, #36]
    adrp    x1, fm_cur_id
    add     x1, x1, :lo12:fm_cur_id
    str     w0, [x1]
    adrp    x0, fm_sel
    add     x0, x0, :lo12:fm_sel
    str     wzr, [x0]
    adrp    x0, fm_scroll
    add     x0, x0, :lo12:fm_scroll
    str     wzr, [x0]
    bl      files_refresh
    b       9f
fm_click_rows:
    sub     w0, w20, #98
    cmp     w0, #0
    b.lt    9f
    mov     w1, #26
    udiv    w0, w0, w1
    cbz     w21, 1f
    adrp    x1, tr_scroll
    add     x1, x1, :lo12:tr_scroll
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, tr_count
    add     x1, x1, :lo12:tr_count
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    adrp    x1, tr_sel
    add     x1, x1, :lo12:tr_sel
    str     w0, [x1]
    adrp    x1, fm_click_direito
    add     x1, x1, :lo12:fm_click_direito
    ldr     w1, [x1]
    cbz     w1, 9f
    bl      fm_open_menu_trash
    b       9f
1:  adrp    x1, fm_scroll
    add     x1, x1, :lo12:fm_scroll
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, fm_count
    add     x1, x1, :lo12:fm_count
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    str     w0, [sp, #40]
    adrp    x1, fm_sel
    add     x1, x1, :lo12:fm_sel
    str     w0, [x1]
    adrp    x1, fm_click_direito
    add     x1, x1, :lo12:fm_click_direito
    ldr     w1, [x1]
    cbz     w1, 3f
    bl      fm_open_menu
    b       9f
3:  // duplo clique: mesmo id em <600ms abre
    mov     w1, #0
    bl      fm_entry
    cbz     x0, 9f
    ldr     w22, [x0, #264]
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    udiv    x1, x1, x2
    udiv    x0, x0, x1              // ms
    adrp    x1, fm_last_click_id
    add     x1, x1, :lo12:fm_last_click_id
    ldr     w2, [x1]
    cmp     w2, w22
    b.ne    2f
    adrp    x1, fm_last_click_ms
    add     x1, x1, :lo12:fm_last_click_ms
    ldr     x1, [x1]
    sub     x1, x0, x1
    cmp     x1, #600
    b.gt    2f
    adrp    x1, fm_last_click_id
    add     x1, x1, :lo12:fm_last_click_id
    str     wzr, [x1]
    bl      files_open_selected
    b       9f
2:  adrp    x1, fm_last_click_id
    add     x1, x1, :lo12:fm_last_click_id
    str     w22, [x1]
    adrp    x1, fm_last_click_ms
    add     x1, x1, :lo12:fm_last_click_ms
    str     x0, [x1]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret


files_click:                        // w0=lx w1=ly w2=direito
    adrp    x3, fm_click_direito
    add     x3, x3, :lo12:fm_click_direito
    str     w2, [x3]
    mov     w3, #0
    b       fm_click_common
trash_click:
    adrp    x3, fm_click_direito
    add     x3, x3, :lo12:fm_click_direito
    str     w2, [x3]
    mov     w3, #1
    b       fm_click_common

.section .rodata,"a",@progbits
str_trash_prefix: .asciz "/Sistema/Lixeira/"
str_trash_prefix_legado: .asciz ".lixo/"
str_lixo_name:    .asciz "/Sistema/Lixeira"
str_lixo_legado:  .asciz ".lixo"
str_copy_prefix:  .asciz "copia-"
str_btn_open:     .asciz "Abrir"
str_btn_newfolder: .asciz "Nova"
str_btn_rename:   .asciz "Renomear"
str_btn_cut:      .asciz "Mover"
str_btn_paste:    .asciz "Colar aqui"
str_btn_back:     .asciz "Voltar"
str_tree_open:    .asciz "v"
str_tree_closed:  .asciz ">"
str_input_newfolder: .asciz "Nova pasta (Enter confirma):"
str_input_rename: .asciz "Renomear para (Enter confirma):"
str_btn_trash:    .asciz "Excluir"
str_btn_dup:      .asciz "Duplicar"
str_btn_refresh:  .asciz "Atualizar"
str_btn_restore:  .asciz "Restaurar"
str_btn_empty:    .asciz "Esvaziar"
str_btn_confirm:  .asciz "Confirmar?"
str_fm_q: .asciz "?"
.align 2
fm_str_sistema: .asciz "Sistema"
fm_str_usuario: .asciz "Usu\303\241rio"
fm_str_docs: .asciz "Documentos"
fm_str_imgs: .asciz "Imagens"
fm_str_mus: .asciz "M\303\272sicas"
fm_str_vids: .asciz "V\303\255deos"
fm_str_down: .asciz "Downloads"
fm_str_fontes: .asciz "Fontes"
fm_str_apps: .asciz "Aplicativos"
fm_str_config: .asciz "Configura\303\247\303\265es"
fm_str_lixeira: .asciz "Lixeira"
fm_str_dados: .asciz "Dados"
fm_str_recup: .asciz "Recupera\303\247\303\243o"
.align 3
fm_folder_kinds:
    .quad fm_str_sistema
    .word 12, 0
    .quad fm_str_usuario
    .word 13, 0
    .quad fm_str_docs
    .word 14, 0
    .quad fm_str_imgs
    .word 15, 0
    .quad fm_str_mus
    .word 16, 0
    .quad fm_str_vids
    .word 17, 0
    .quad fm_str_down
    .word 18, 0
    .quad fm_str_fontes
    .word 19, 0
    .quad fm_str_apps
    .word 20, 0
    .quad fm_str_config
    .word 21, 0
    .quad fm_str_lixeira
    .word 22, 0
    .quad fm_str_dados
    .word 23, 0
    .quad fm_str_recup
    .word 24, 0
    .quad 0
    .word 9, 0
fm_prot_p1: .asciz "/Sistema"
fm_prot_p2: .asciz "/Usu\303\241rio"
fm_prot_p3: .asciz "/Sistema/Configura\303\247\303\265es"
fm_prot_p4: .asciz "/Sistema/Fontes"
fm_prot_p5: .asciz "/Sistema/Aplicativos"
fm_prot_p6: .asciz "/Sistema/Dados"
fm_prot_p7: .asciz "/Sistema/Recupera\303\247\303\243o"
fm_prot_p8: .asciz "/Sistema/Lixeira"
fm_prot_p9: .asciz "/Usu\303\241rio/Documentos"
fm_prot_p10: .asciz "/Usu\303\241rio/Imagens"
fm_prot_p11: .asciz "/Usu\303\241rio/M\303\272sicas"
fm_prot_p12: .asciz "/Usu\303\241rio/V\303\255deos"
fm_prot_p13: .asciz "/Usu\303\241rio/Downloads"
str_fm_protegida: .asciz "Protegido do sistema: n\343o apaga, renomeia nem move."
.align 3
fm_prot_paths:
    .quad fm_prot_p1, fm_prot_p2, fm_prot_p3, fm_prot_p4
    .quad fm_prot_p5, fm_prot_p6, fm_prot_p7, fm_prot_p8
    .quad fm_prot_p9, fm_prot_p10, fm_prot_p11, fm_prot_p12
    .quad fm_prot_p13, 0
fm_kind_colors:  // topo 26 + fundo 26
    .word 0x009FB0B4, 0x0035A468, 0x0035A4BC, 0x00D95E8E
    .word 0x008E5AA3, 0x00E86A55, 0x0035A468, 0x003A74B8
    .word 0x005F7A8A, 0x00FFB35C, 0x0035A4BC, 0x0035A468
    .word 0x002E8A8E, 0x0035A4BC, 0x0035A468, 0x0035A4BC
    .word 0x00D95E8E, 0x00E86A55, 0x003A74B8, 0x008E5AA3
    .word 0x0035A468, 0x005F7A8A, 0x008A8A8A, 0x0035A4BC
    .word 0x002E8A8E, 0x0035A4BC
    .word 0x005A5A5A, 0x001E7A4F, 0x001E6E7A, 0x00A32E5E
    .word 0x005A2E7A, 0x007A1E2E, 0x001E7A4F, 0x0020508A
    .word 0x00334A52, 0x00E88B3A, 0x001E6E7A, 0x001E7A4F
    .word 0x00145A5E, 0x001E6E7A, 0x001E7A4F, 0x001E6E7A
    .word 0x00A32E5E, 0x007A1E2E, 0x0020508A, 0x005A2E7A
    .word 0x001E7A4F, 0x00334A52, 0x005A5A5A, 0x001E6E7A
    .word 0x00145A5E, 0x000E5A7A
str_col_name:     .asciz "Nome"
str_col_type:     .asciz "Tipo"
str_col_size:     .asciz "Tamanho"
str_fm_used:      .asciz "Usado:"
str_fm_free:      .asciz "Livre:"
str_fm_nosd:      .asciz "Sem PiOSFS (SD/parti\347\343o 2?) - Atualizar tenta de novo"
str_fm_empty:     .asciz "Nenhum arquivo."
str_tr_empty:     .asciz "Lixeira vazia."
str_fm_unknown:   .asciz "Tipo desconhecido: sem app para abrir"
str_fm_long:      .asciz "Nome longo demais para a lixeira (m\341x. 25)"
str_fm_trash_err: .asciz "Erro ao mover para a lixeira (j\341 existe? v2?)"
str_fm_trashed:   .asciz "Movido para a lixeira"
str_fm_big:       .asciz "Grande demais para duplicar (m\341x. 512KB)"
str_fm_dup_ok:    .asciz "Duplicado"
str_fm_dup_err:   .asciz "Erro ao duplicar"
str_tr_restore_err: .asciz "Erro ao restaurar (nome j\341 existe?)"
str_tr_restored:  .asciz "Restaurado"
str_tr_confirm:   .asciz "Esvaziar exclui de vez: clique de novo para confirmar"
str_tr_emptied:   .asciz "Lixeira esvaziada"
str_fm_pick_wp:   .asciz "Plano de fundo: abra uma imagem bmp, png, jpg ou gif (q cancela)"
str_fm_pick_bad:  .asciz "Escolha uma imagem bmp, png, jpg ou gif."
str_fm_pick_fail: .asciz "N\343o foi poss\355vel usar essa imagem como fundo."
str_fm_help:      .asciz "Enter abre - n nova pasta - r renomeia - x/v mover - d exclui"
str_fm_del_folder_confirm: .asciz "Excluir a pasta e o conteudo para a Lixeira? Clique de novo."
str_fm_dup_folder: .asciz "Duplicar pasta nao suportado"
str_fm_folder_created: .asciz "Pasta criada"
str_fm_renamed:   .asciz "Renomeado"
str_fm_cut:       .asciz "Recortado: navegue ate a pasta e clique em Colar aqui"
str_fm_moved:     .asciz "Movido"
str_fm_op_err:    .asciz "Operacao nao foi possivel (nome existe? sem espaco?)"
str_tr_help:      .asciz "Enter restaura - e esvazia - u atualiza"
str_type_file:    .asciz "Arquivo"
str_type_text:    .asciz "Texto"
str_type_image:   .asciz "Imagem"
str_type_audio:   .asciz "\301udio"
str_type_midi:    .asciz "MIDI"
str_type_video:   .asciz "V\355deo"
str_type_sheet:   .asciz "Planilha"
str_type_slides:  .asciz "Apresenta\347\343o"
str_type_config:  .asciz "Config"
str_type_folder:  .asciz "Pasta"
str_type_email:   .asciz "E-mail"
str_type_web:     .asciz "P\341gina web"
str_type_pia:     .asciz "Aplicativo"
str_pia_install_title: .asciz "Instalar aplicativo?"
str_pia_version_unknown: .asciz "Versao desconhecida"
str_pia_installed: .asciz "Aplicativo instalado em /Aplicativos"
str_pia_unavailable: .asciz "Instalador .pia ainda nao disponivel nesta versao"
str_btn_yes:      .asciz "Sim"
str_btn_no:       .asciz "Nao"
str_fm_eml:       .asciz "Arquivo .eml: leitor de e-mail ainda nao implementado"
str_fm_folder_del: .asciz "Pasta: exclua os arquivos dentro dela"
str_fm_open_err:  .asciz "Nao foi possivel abrir o arquivo"
str_fm_app_nao_instalado: .asciz "Aplicativo nao instalado: restaure em Configuracoes > Aplicativos"
str_editor_pedido: .asciz "/Sistema/Dados/editor-abrir.txt"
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
    .quad ext_m4a, str_type_audio, APP_MUSIC
    .quad ext_mid, str_type_midi, APP_MIDI
    .quad ext_midi, str_type_midi, APP_MIDI
    .quad ext_avi, str_type_video, APP_VIDEO
    .quad ext_mjpeg, str_type_video, APP_VIDEO
    .quad ext_mov, str_type_video, APP_VIDEO
    .quad ext_mp4, str_type_video, APP_VIDEO
    .quad ext_h264, str_type_video, APP_VIDEO
    .quad ext_264, str_type_video, APP_VIDEO
    .quad ext_odp, str_type_slides, APP_SLIDES
    .quad ext_ppt, str_type_slides, APP_SLIDES
    .quad ext_eml, str_type_email, APP_EMAIL
    .quad ext_html, str_type_web, APP_BROWSER
    .quad ext_htm, str_type_web, APP_BROWSER
    .quad ext_pia, str_type_pia, 21
    .quad ext_ttf, str_type_font, 22
    .quad ext_otf, str_type_font, 22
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
ext_m4a: .asciz "m4a"
ext_mid: .asciz "mid"
ext_midi: .asciz "midi"
ext_avi: .asciz "avi"
ext_mov: .asciz "mov"
ext_mp4: .asciz "mp4"
ext_h264: .asciz "h264"
ext_264: .asciz "264"
ext_mjpeg: .asciz "mjpeg"
ext_odp: .asciz "odp"
ext_ppt: .asciz "ppt"
ext_eml: .asciz "eml"
ext_html: .asciz "html"
ext_htm: .asciz "htm"
ext_pia: .asciz "pia"
ext_ttf: .asciz "ttf"
ext_otf: .asciz "otf"
str_type_font: .asciz "Fonte"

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
fm_used_kb: .quad 0
fm_free_kb: .quad 0
tr_count:   .word 0
tr_sel:     .word 0
tr_scroll:  .word 0
tr_confirm: .word 0
fm_entries: .space FM_MAX*FM_ENT
tr_entries: .space FM_MAX*FM_ENT
fm_name_buf: .space 320
fm_prefix:   .space 32
fm_prefix_len: .word 0
fm_tmp_entry: .space FM_ENT
fm_tmp_entry2: .space FM_ENT
fm_entries2: .space FM_MAX*FM_ENT
fm_dirents:  .space FM_MAX*FM_ENT
tr_dirents:  .space FM_MAX*FM_ENT
fm_tree_bufs: .space 8*FM_MAX*FM_ENT
fm_tree:     .space FM_MAX*48
fm_tree_count: .word 0
fm_cur_id:   .word 0
fm_home_done: .word 0
fm_home_buf: .space 128
fm_exp_ids:  .space 32*4
fm_space_buf: .space 64
fm_path_buf: .space 1024
fm_cur_path: .space 1024
fm_path_buf2: .space 1024
fm_input_buf: .space 288
fm_input_mode: .word 0
fm_confirm_del: .word 0
fm_cut_path: .space 1024
fm_cut_active: .word 0
fm_last_click_id: .word 0
fm_last_click_ms: .quad 0
fm_pia_dialog: .word 0
fm_pick_wallpaper: .word 0
fm_pick_font: .word 0
fm_pia_size:   .quad 0
fm_pia_path:   .space 1024
fm_pia_name:   .space 288
fm_pia_version: .space 64
fm_num_buf:  .space 32
fm_copy_buf: .space 524288

.section .text,"ax",@progbits

.section .text,"ax",@progbits
// ---------- menu contextual do Gerenciador/Lixeira ----------
fm_open_menu:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // protegido? desativa renomear/excluir
    adrp    x0, fm_sel
    add     x0, x0, :lo12:fm_sel
    ldr     w0, [x0]
    mov     w1, #0
    bl      fm_entry
    cbz     x0, 1f
    bl      fm_is_protected_entry
    mov     w21, w0
    b       2f
1:  mov     w21, #0
2:  adrp    x22, fm_menu_items
    add     x22, x22, :lo12:fm_menu_items
    str     w21, [x22, #44]         // renomear (item 2)
    str     w21, [x22, #92]        // excluir (item 5)
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    mov     x2, x22
    mov     w3, #10
    mov     w4, #1
    mov     w5, #0
    bl      menu_ctx_open
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fm_open_menu_trash:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    adrp    x2, fm_menu_trash_items
    add     x2, x2, :lo12:fm_menu_trash_items
    mov     w3, #3
    mov     w4, #1
    mov     w5, #1
    bl      menu_ctx_open
    ldp     x29, x30, [sp], #16
    ret

// fm_menu_action: w0=id
fm_menu_action:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #1
    b.ne    1f
    bl      files_open_selected
    b       9f
1:  cmp     w19, #3
    b.ne    1f
    bl      files_rename_start
    b       9f
1:  cmp     w19, #4
    b.ne    1f
    bl      files_duplicate_selected
    b       9f
1:  cmp     w19, #5
    b.ne    1f
    bl      files_cut_paste
    b       9f
1:  cmp     w19, #6
    b.ne    1f
    bl      files_delete_selected
    b       9f
1:  cmp     w19, #7
    b.ne    1f
    bl      files_new_folder
    b       9f
1:  cmp     w19, #8
    b.ne    1f
    bl      fm_properties
    b       9f
1:  cmp     w19, #11
    b.ne    1f
    bl      trash_restore_selected
    b       9f
1:  cmp     w19, #12
    b.ne    1f
    bl      trash_empty
    b       9f
1:  cmp     w19, #13
    b.ne    1f
    bl      trash_refresh
    b       9f
1:  cmp     w19, #17
    b.ne    1f
    bl      fm_zip_selected
    b       9f
1:  cmp     w19, #18
    b.ne    1f
    bl      fm_unzip_selected
    b       9f
1:  cmp     w19, #14
    b.ne    1f
    bl      files_refresh
    b       9f
1:  cmp     w19, #15
    b.ne    1f
    bl      files_back
    b       9f
1:  cmp     w19, #16
    b.ne    9f
    adrp    x0, fm_str_ajuda
    add     x0, x0, :lo12:fm_str_ajuda
    bl      fm_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fm_properties: estado com nome e tamanho do selecionado
fm_properties:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, fm_sel
    add     x0, x0, :lo12:fm_sel
    ldr     w0, [x0]
    mov     w1, #0
    bl      fm_entry
    cbz     x0, 9f
    mov     x19, x0
    adrp    x20, fm_prop_buf
    add     x20, x20, :lo12:fm_prop_buf
    mov     x21, x20
    adrp    x0, fm_str_prop
    add     x0, x0, :lo12:fm_str_prop
    bl      fm_prop_cat
    mov     x0, x19                 // nome na entrada @0
    bl      fm_prop_cat
    ldr     x0, [x19, #256]         // tamanho u64
    cbz     x0, 1f
    adrp    x0, fm_str_prop_size
    add     x0, x0, :lo12:fm_str_prop_size
    bl      fm_prop_cat
    ldr     x0, [x19, #256]
    bl      fm_prop_num
    adrp    x0, fm_str_prop_bytes
    add     x0, x0, :lo12:fm_str_prop_bytes
    bl      fm_prop_cat
1:  strb    wzr, [x21]
    adrp    x0, fm_status
    add     x0, x0, :lo12:fm_status
    str     x20, [x0]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fm_prop_num:                        // x0=numero; anexa em x21
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    sub     sp, sp, #32
    mov     x19, sp
    mov     w20, #0
    cbnz    x0, 1f
    mov     w1, #'0'
    strb    w1, [x21], #1
    b       3f
1:  cbz     x0, 2f
    mov     x1, #10
    udiv    x2, x0, x1
    msub    x3, x2, x1, x0
    add     w3, w3, #'0'
    strb    w3, [x19, x20]
    add     w20, w20, #1
    mov     x0, x2
    b       1b
2:  cbz     w20, 3f
    sub     w20, w20, #1
    ldrb    w1, [x19, x20]
    strb    w1, [x21], #1
    b       2b
3:  add     sp, sp, #32
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fm_prop_cat:                        // x0=str; anexa em x21
    ldrb    w1, [x0], #1
    cbz     w1, 1f
    strb    w1, [x21], #1
    b       fm_prop_cat
1:  ret

.section .rodata,"a",@progbits
fm_str_prop: .asciz "Propriedades: "
fm_str_prop_size: .asciz " - "
fm_str_prop_bytes: .asciz " bytes"
fm_m_abrir: .asciz "Abrir"
fm_m_abrir_com: .asciz "Abrir com..."
fm_m_renomear: .asciz "Renomear"
fm_m_duplicar: .asciz "Duplicar"
fm_m_mover: .asciz "Mover (recortar)"
fm_m_excluir: .asciz "Excluir"
fm_m_nova: .asciz "Nova pasta"
fm_m_prop: .asciz "Propriedades"
fm_m_zip: .asciz "Compactar (ZIP)"
fm_m_unzip: .asciz "Extrair aqui"
fm_m_restaurar: .asciz "Restaurar"
fm_m_esvaziar: .asciz "Esvaziar lixeira"
fm_m_atualizar: .asciz "Atualizar"
.align 3
fm_menu_items:
    .quad fm_m_abrir
    .word 1, 0
    .quad fm_m_abrir_com
    .word 2, 1
    .quad fm_m_renomear
    .word 3, 0
    .quad fm_m_duplicar
    .word 4, 0
    .quad fm_m_mover
    .word 5, 0
    .quad fm_m_excluir
    .word 6, 0
    .quad fm_m_nova
    .word 7, 0
    .quad fm_m_prop
    .word 8, 0
    .quad fm_m_zip
    .word 17, 0
    .quad fm_m_unzip
    .word 18, 0
fm_menu_trash_items:
    .quad fm_m_restaurar
    .word 11, 0
    .quad fm_m_esvaziar
    .word 12, 0
    .quad fm_m_atualizar
    .word 13, 0
.section .bss,"aw",@nobits
fm_click_direito: .word 0
fm_prop_buf: .space 384
.section .text,"ax",@progbits
.section .rodata,"a",@progbits
fm_m_arquivo: .asciz "Arquivo"
fm_m_editar: .asciz "Editar"
fm_m_ver: .asciz "Ver"
fm_m_ir: .asciz "Ir"
fm_m_ajuda: .asciz "Ajuda"
fm_m_atualizar2: .asciz "Atualizar"
fm_m_voltar: .asciz "Voltar"
fm_m_sobre: .asciz "Sobre o Gerenciador"
.align 3
fm_menu_arquivo:
    .quad fm_m_abrir
    .word 1, 0
    .quad fm_m_nova
    .word 7, 0
    .quad fm_m_prop
    .word 8, 0
fm_menu_editar:
    .quad fm_m_renomear
    .word 3, 0
    .quad fm_m_duplicar
    .word 4, 0
    .quad fm_m_mover
    .word 5, 0
    .quad fm_m_excluir
    .word 6, 0
fm_menu_ver:
    .quad fm_m_atualizar2
    .word 14, 0
fm_menu_ir:
    .quad fm_m_voltar
    .word 15, 0
fm_menu_ajuda:
    .quad fm_m_sobre
    .word 16, 0
fm_menus:
    .quad fm_m_arquivo, fm_menu_arquivo
    .word 3, 0
    .quad fm_m_editar, fm_menu_editar
    .word 4, 0
    .quad fm_m_ver, fm_menu_ver
    .word 1, 0
    .quad fm_m_ir, fm_menu_ir
    .word 1, 0
    .quad fm_m_ajuda, fm_menu_ajuda
    .word 1, 0
.section .text,"ax",@progbits
.section .rodata,"a",@progbits
fm_str_ajuda: .asciz "Gerenciador de arquivos - Desenvolvido por tiagoclc"
.section .text,"ax",@progbits
.section .rodata,"a",@progbits
str_restore_dir: .asciz "/Usu\303\241rio/Documentos/"
.section .text,"ax",@progbits

// ---------- ZIP no Gerenciador ----------
fm_zip_selected:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    // destino: caminho + .zip (pasta: sem '/' final)
    adrp    x0, fm_zip_dst
    add     x0, x0, :lo12:fm_zip_dst
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    mov     w2, #512
    bl      zf_strcpy
    adrp    x0, fm_zip_dst
    add     x0, x0, :lo12:fm_zip_dst
    bl      zf_strlen
    cbz     w0, 9f
    sub     w1, w0, #1
    adrp    x0, fm_zip_dst
    add     x0, x0, :lo12:fm_zip_dst
    ldrb    w2, [x0, x1]
    cmp     w2, #'/'
    b.ne    1f
    strb    wzr, [x0, x1]
1:  adrp    x0, fm_zip_dst
    add     x0, x0, :lo12:fm_zip_dst
    adrp    x1, fm_str_zip_ext
    add     x1, x1, :lo12:fm_str_zip_ext
    mov     w2, #512
    bl      zf_strcat
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    adrp    x1, fm_zip_dst
    add     x1, x1, :lo12:fm_zip_dst
    bl      zf_create_path
    cbnz    w0, 8f
    adrp    x0, fm_str_zipped
    add     x0, x0, :lo12:fm_str_zipped
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  adrp    x0, fm_str_zip_fail
    add     x0, x0, :lo12:fm_str_zip_fail
    bl      fm_set_status
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fm_unzip_selected:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w0, #0
    bl      fm_selected_name
    cbz     x0, 9f
    mov     x19, x0
    mov     x0, x19
    adrp    x1, fm_str_zip
    add     x1, x1, :lo12:fm_str_zip
    bl      fm_ext_is
    cbz     w0, 8f
    mov     x0, x19
    adrp    x1, fm_path_buf
    add     x1, x1, :lo12:fm_path_buf
    bl      fm_entry_path
    adrp    x0, fm_path_buf
    add     x0, x0, :lo12:fm_path_buf
    adrp    x1, fm_cur_path
    add     x1, x1, :lo12:fm_cur_path
    bl      zf_extract_path
    cmp     w0, #0
    b.lt    8f
    adrp    x0, fm_str_unzipped
    add     x0, x0, :lo12:fm_str_unzipped
    bl      fm_set_status
    bl      files_refresh
    b       9f
8:  adrp    x0, fm_str_unzip_fail
    add     x0, x0, :lo12:fm_str_unzip_fail
    bl      fm_set_status
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

    .align 3
fm_zip_dst: .skip 512
fm_str_zip: .asciz "zip"
fm_str_zip_ext: .asciz ".zip"
fm_str_zipped: .asciz "Arquivo ZIP criado (ate 1 MiB)"
fm_str_zip_fail: .asciz "Nao foi possivel compactar (limite 1 MiB/128 arquivos)"
fm_str_unzipped: .asciz "ZIP extraido aqui"
fm_str_unzip_fail: .asciz "ZIP invalido, inseguro ou grande demais"
    .align 2
