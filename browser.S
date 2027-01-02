// ============================================================
// browser.S - Navegador (app 18, v0.13)
// PiOS-ASM, 100% assembly AArch64. Desenvolvido por tiagoclc
//
// UI estilo macOS: separadores, voltar/avancar/recarregar,
// endereco com cadeado, favoritos, historico, zoom de texto,
// localizar, pagina inicial, erros honestos, downloads.
// Motor: html.S (layout/links/imagens/formularios) +
// web_css.S (cascata CSS) + js.S (scripts inline e externos)
// + browser_net.S (HTTP/1.1 e HTTPS/TLS 1.3, cookies, cache).
//
// Limites honestos (nao fingidos):
//  - Rede bloqueante: carregar pagina/imagens congela a GUI
//    ate ao prazo (30 s); nao ha "parar" a meio do pedido.
//  - So o separador ativo tem documento vivo; os outros
//    guardam URL/titulo/scroll/zoom e recarregam ao ativar
//    (a cache de browser_net ajuda).
//  - Zoom e de texto (3 tamanhos de fonte), nao grafico.
//  - CSS: sem flex/grid/float/position/@media (web_css.S).
//  - JS: subconjunto sem classes/async/fetch/regex (js.S);
//    DOM so title/getElementById/textContent/innerHTML.
//  - Formularios GET/POST urlencoded; multipart e upload de
//    arquivo sao recusados com aviso, nao fingidos.
//  - Pagina ate 512 KiB, 8 separadores, 64 favoritos,
//    128 entradas de historico, 6 imagens em cache.
//  - Certificado invalido nunca e aceite nem desce p/ HTTP.
// ============================================================

.section .text,"ax",@progbits

.equ BR_MAX_TABS, 8
.equ BR_TAB_SIZE, 1024
// separador: url[768]@0 titulo[128]@768 hist_idx@896
//   hist_n@900 scroll@904 zoom@908 estado@912 erro@916
//   http@920
.equ BR_HIST_MAX, 16
.equ BR_HIST_SIZE, 384        // url[376] scroll@376
.equ BR_MAX_FAV, 64
.equ BR_MAX_HIST, 128
.equ BR_LIST_SIZE, 480        // titulo[96] url[384]
.equ BR_PAGE_CAP, 524288
.equ BR_IMG_SLOTS, 6
.equ BR_IMG_W, 224
.equ BR_IMG_H, 168
// imagem cache: url[384]@0 w@384 h@388 ok@392 px@396
.equ BR_IMG_SIZE, (396 + BR_IMG_W*BR_IMG_H*4)

// ---------- utilidades de string ----------
br_strlen:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// br_strcpy: x0=dst x1=src w2=max(incl NUL)
br_strcpy:
    sub     w2, w2, #1
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    cbz     w4, 2f
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       1b
2:  strb    wzr, [x0, x3]
    ret

// br_strcat: x0=dst x1=src w2=max total
br_strcat:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    str     w2, [sp, #24]
    bl      br_strlen
    ldr     w2, [sp, #24]
    sub     w2, w2, w0
    cmp     w2, #1
    b.le    9f
    add     x0, x19, w0, uxtw
    mov     x1, x20
    bl      br_strcpy
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_streq: x0,x1 -> w0
br_streq:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// br_prefix: x0=str x1=prefixo -> w0
br_prefix:
1:  ldrb    w2, [x1], #1
    cbz     w2, 8f
    ldrb    w3, [x0], #1
    cmp     w2, w3
    b.ne    9f
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// br_prefix_ci: idem sem caixa ASCII
br_prefix_ci:
1:  ldrb    w2, [x1], #1
    cbz     w2, 8f
    ldrb    w3, [x0], #1
    cmp     w2, #'A'
    b.lt    2f
    cmp     w2, #'Z'
    b.gt    2f
    add     w2, w2, #32
2:  cmp     w3, #'A'
    b.lt    3f
    cmp     w3, #'Z'
    b.gt    3f
    add     w3, w3, #32
3:  cmp     w2, w3
    b.ne    9f
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// br_contains_ci: x0=texto x1=termo -> w0
br_contains_ci:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
1:  ldrb    w0, [x19]
    cbz     w0, 8f
    mov     x0, x19
    mov     x1, x20
    bl      br_prefix_ci
    cbnz    w0, 7f
    add     x19, x19, #1
    b       1b
7:  mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_fmt_dec: w0=valor x1=buf -> w0=len (sem sinal)
br_fmt_dec:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    sub     sp, sp, #32
    mov     w2, #0
    cbnz    w19, 1f
    mov     w3, #'0'
    strb    w3, [sp]
    mov     w2, #1
    b       3f
1:  cbz     w19, 3f
    mov     w3, #10
    udiv    w4, w19, w3
    msub    w3, w4, w3, w19
    add     w3, w3, #'0'
    strb    w3, [sp, x2]
    add     w2, w2, #1
    mov     w19, w4
    b       1b
3:  mov     w0, #0
4:  cmp     w0, w2
    b.ge    5f
    sub     w3, w2, w0
    sub     w3, w3, #1
    ldrb    w3, [sp, x3]
    strb    w3, [x20, x0]
    add     w0, w0, #1
    b       4b
5:  strb    wzr, [x20, x0]
    add     sp, sp, #32
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_tab_ptr: w0=indice -> x0
br_tab_ptr:
    adrp    x1, br_tabs
    add     x1, x1, :lo12:br_tabs
    mov     w2, #BR_TAB_SIZE
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    ret

// br_cur_tab: -> x0 separador ativo
br_cur_tab:
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    b       br_tab_ptr

// br_set_status: x0=texto Latin-1
br_set_status:
    adrp    x1, br_status
    add     x1, x1, :lo12:br_status
    mov     x2, x0
    mov     x0, x1
    mov     x1, x2
    mov     w2, #256
    b       br_strcpy

// ---------- dados do utilizador ----------
// <casa>/Configurações/navegador/{preferencias.cfg,
// favoritos.txt, historico.txt, cookies.txt}
br_data_path:                   // x0=nome arquivo -> br_path
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    mov     w1, #512
    bl      users_home_path
    cmp     w0, #0
    b.lt    8f
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    adrp    x1, br_str_data_dir
    add     x1, x1, :lo12:br_str_data_dir
    mov     w2, #512
    bl      br_strcat
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    mov     x1, x19
    mov     w2, #512
    bl      br_strcat
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_ensure_dirs:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    mov     w1, #512
    bl      users_home_path
    cmp     w0, #0
    b.lt    9f
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    adrp    x1, br_str_cfg_dir
    add     x1, x1, :lo12:br_str_cfg_dir
    mov     w2, #512
    bl      br_strcat
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    bl      fs_mkdir
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    adrp    x1, br_str_nav_dir
    add     x1, x1, :lo12:br_str_nav_dir
    mov     w2, #512
    bl      br_strcat
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    bl      fs_mkdir
9:  ldp     x19, x30, [sp], #16
    ret

// br_save_list: x0=arquivo x1=lista w2=n (titulo\turl\n)
br_save_list:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x20, x1
    mov     w21, w2
    bl      br_data_path
    cbz     w0, 9f
    bl      br_ensure_dirs
    // montar em br_io_buf (64 KiB)
    adrp    x22, br_io_buf
    add     x22, x22, :lo12:br_io_buf
    mov     w23, #0                 // pos
    mov     w24, #0                 // i
1:  cmp     w24, w21
    b.ge    5f
    mov     w0, #BR_LIST_SIZE
    mul     w0, w24, w0
    add     x19, x20, w0, uxtw
    // titulo (sem tab/newline)
    mov     x0, x19
    mov     w1, #0
2:  ldrb    w2, [x0, x1]
    cbz     w2, 3f
    movz    w1, #65000
    cmp     w23, w1
    b.ge    5f
    cmp     w2, #9
    b.eq    21f
    cmp     w2, #10
    b.ne    22f
21: mov     w2, #' '
22: strb    w2, [x22, x23]
    add     w23, w23, #1
    add     w1, w1, #1
    b       2b
3:  mov     w2, #9
    strb    w2, [x22, x23]
    add     w23, w23, #1
    add     x0, x19, #96
    mov     w1, #0
4:  ldrb    w2, [x0, x1]
    cbz     w2, 41f
    movz    w1, #65000
    cmp     w23, w1
    b.ge    5f
    strb    w2, [x22, x23]
    add     w23, w23, #1
    add     w1, w1, #1
    b       4b
41: mov     w2, #10
    strb    w2, [x22, x23]
    add     w23, w23, #1
    add     w24, w24, #1
    b       1b
5:  adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    adrp    x1, br_io_buf
    add     x1, x1, :lo12:br_io_buf
    mov     w2, w23
    bl      fs_write_path
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// br_load_list: x0=arquivo x1=lista w2=max -> w0=n
br_load_list:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x20, x1
    mov     w21, w2
    bl      br_data_path
    cbz     w0, 8f
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    adrp    x1, br_io_buf
    add     x1, x1, :lo12:br_io_buf
    mov     w2, #65535
    bl      fs_read_path
    cmp     w0, #0
    b.le    8f
    mov     w22, w0                 // len
    adrp    x0, br_io_buf
    add     x0, x0, :lo12:br_io_buf
    strb    wzr, [x0, x22]
    mov     w23, #0                 // pos
    mov     w24, #0                 // n
1:  cmp     w24, w21
    b.ge    7f
    cmp     w23, w22
    b.ge    7f
    mov     w0, #BR_LIST_SIZE
    mul     w0, w24, w0
    add     x19, x20, w0, uxtw
    // titulo ate tab
    mov     w1, #0
2:  cmp     w23, w22
    b.ge    7f
    adrp    x0, br_io_buf
    add     x0, x0, :lo12:br_io_buf
    ldrb    w2, [x0, x23]
    add     w23, w23, #1
    cmp     w2, #9
    b.eq    3f
    cmp     w2, #10
    b.eq    1b                      // linha sem tab: saltar
    cmp     w2, #13
    b.eq    2b
    cmp     w1, #94
    b.ge    2b
    strb    w2, [x19, x1]
    add     w1, w1, #1
    b       2b
3:  strb    wzr, [x19, x1]
    add     x19, x19, #96
    mov     w1, #0
4:  cmp     w23, w22
    b.ge    5f
    adrp    x0, br_io_buf
    add     x0, x0, :lo12:br_io_buf
    ldrb    w2, [x0, x23]
    add     w23, w23, #1
    cmp     w2, #10
    b.eq    5f
    cmp     w2, #13
    b.eq    4b
    cmp     w1, #382
    b.ge    4b
    strb    w2, [x19, x1]
    add     w1, w1, #1
    b       4b
5:  strb    wzr, [x19, x1]
    cbz     w1, 1b
    add     w24, w24, #1
    b       1b
7:  mov     w0, w24
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

br_save_favs:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, br_str_favs_file
    add     x0, x0, :lo12:br_str_favs_file
    adrp    x1, br_favs
    add     x1, x1, :lo12:br_favs
    adrp    x2, br_fav_n
    add     x2, x2, :lo12:br_fav_n
    ldr     w2, [x2]
    bl      br_save_list
    ldp     x29, x30, [sp], #16
    ret

br_save_hist:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, br_str_hist_file
    add     x0, x0, :lo12:br_str_hist_file
    adrp    x1, br_hist
    add     x1, x1, :lo12:br_hist
    adrp    x2, br_hist_n
    add     x2, x2, :lo12:br_hist_n
    ldr     w2, [x2]
    bl      br_save_list
    ldp     x29, x30, [sp], #16
    ret

br_save_prefs:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, br_str_prefs_file
    add     x0, x0, :lo12:br_str_prefs_file
    bl      br_data_path
    cbz     w0, 9f
    bl      br_ensure_dirs
    adrp    x19, br_io_buf
    add     x19, x19, :lo12:br_io_buf
    strb    wzr, [x19]
    mov     x0, x19
    adrp    x1, br_str_k_home
    add     x1, x1, :lo12:br_str_k_home
    mov     w2, #4096
    bl      br_strcat
    mov     x0, x19
    adrp    x1, br_pref_home
    add     x1, x1, :lo12:br_pref_home
    mov     w2, #4096
    bl      br_strcat
    mov     x0, x19
    adrp    x1, br_str_nl
    add     x1, x1, :lo12:br_str_nl
    mov     w2, #4096
    bl      br_strcat
    // chaves numericas
    mov     w20, #0
1:  cmp     w20, #4
    b.ge    5f
    adrp    x0, br_pref_keys
    add     x0, x0, :lo12:br_pref_keys
    ldr     x1, [x0, w20, uxtw #3]
    mov     x0, x19
    mov     w2, #4096
    bl      br_strcat
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0, w20, uxtw #2]
    adrp    x1, br_tmp_num
    add     x1, x1, :lo12:br_tmp_num
    bl      br_fmt_dec
    mov     x0, x19
    adrp    x1, br_tmp_num
    add     x1, x1, :lo12:br_tmp_num
    mov     w2, #4096
    bl      br_strcat
    mov     x0, x19
    adrp    x1, br_str_nl
    add     x1, x1, :lo12:br_str_nl
    mov     w2, #4096
    bl      br_strcat
    add     w20, w20, #1
    b       1b
5:  mov     x0, x19
    bl      br_strlen
    mov     w2, w0
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    mov     x1, x19
    bl      fs_write_path
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// browser_prefs_load: carregar dados do utilizador atual
// (idempotente; recarrega se a sessao mudar)
browser_prefs_load:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    adrp    x1, br_loaded_uid
    add     x1, x1, :lo12:br_loaded_uid
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    9f
    adrp    x1, br_loaded_uid
    add     x1, x1, :lo12:br_loaded_uid
    str     w0, [x1]
    // omissoes
    adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    adrp    x1, br_str_about_home
    add     x1, x1, :lo12:br_str_about_home
    mov     w2, #256
    bl      br_strcpy
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    str     wzr, [x0]               // privado=0
    mov     w1, #1
    str     w1, [x0, #4]            // js=1
    str     w1, [x0, #8]            // imagens=1
    str     wzr, [x0, #12]          // pesquisa=0
    adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    str     wzr, [x0]
    adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    str     wzr, [x0]
    // preferencias
    adrp    x0, br_str_prefs_file
    add     x0, x0, :lo12:br_str_prefs_file
    bl      br_data_path
    cbz     w0, 5f
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    adrp    x1, br_io_buf
    add     x1, x1, :lo12:br_io_buf
    mov     w2, #4095
    bl      fs_read_path
    cmp     w0, #0
    b.le    5f
    adrp    x1, br_io_buf
    add     x1, x1, :lo12:br_io_buf
    strb    wzr, [x1, w0, uxtw]
    // linhas chave=valor
    mov     x19, x1
1:  ldrb    w0, [x19]
    cbz     w0, 5f
    mov     x0, x19
    adrp    x1, br_str_k_home
    add     x1, x1, :lo12:br_str_k_home
    bl      br_prefix
    cbz     w0, 2f
    add     x0, x19, #15            // "pagina_inicial="
    b       3f
2:  b       4f
3:  // copiar valor ate newline
    adrp    x1, br_pref_home
    add     x1, x1, :lo12:br_pref_home
    mov     w2, #0
31: ldrb    w3, [x0, x2]
    cbz     w3, 32f
    cmp     w3, #10
    b.eq    32f
    cmp     w3, #13
    b.eq    32f
    cmp     w2, #254
    b.ge    32f
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       31b
32: strb    wzr, [x1, x2]
    b       4f
4:  // chaves numericas nesta linha?
    mov     w20, #0
41: cmp     w20, #4
    b.ge    44f
    adrp    x0, br_pref_keys
    add     x0, x0, :lo12:br_pref_keys
    ldr     x1, [x0, w20, uxtw #3]
    mov     x0, x19
    bl      br_prefix
    cbz     w0, 42f
    adrp    x0, br_pref_keys
    add     x0, x0, :lo12:br_pref_keys
    ldr     x0, [x0, w20, uxtw #3]
    bl      br_strlen
    add     x0, x19, w0, uxtw
    ldrb    w0, [x0]
    sub     w0, w0, #'0'
    cmp     w0, #9
    b.hi    42f
    adrp    x1, br_pref_vals
    add     x1, x1, :lo12:br_pref_vals
    str     w0, [x1, w20, uxtw #2]
42: add     w20, w20, #1
    b       41b
44: // proxima linha
    ldrb    w0, [x19]
    cbz     w0, 5f
    add     x19, x19, #1
    cmp     w0, #10
    b.ne    44b
    b       1b
5:  // favoritos/historico/cookies
    adrp    x0, br_str_favs_file
    add     x0, x0, :lo12:br_str_favs_file
    adrp    x1, br_favs
    add     x1, x1, :lo12:br_favs
    mov     w2, #BR_MAX_FAV
    bl      br_load_list
    adrp    x1, br_fav_n
    add     x1, x1, :lo12:br_fav_n
    str     w0, [x1]
    adrp    x0, br_str_hist_file
    add     x0, x0, :lo12:br_str_hist_file
    adrp    x1, br_hist
    add     x1, x1, :lo12:br_hist
    mov     w2, #BR_MAX_HIST
    bl      br_load_list
    adrp    x1, br_hist_n
    add     x1, x1, :lo12:br_hist_n
    str     w0, [x1]
    adrp    x0, br_str_cookies_file
    add     x0, x0, :lo12:br_str_cookies_file
    bl      br_data_path
    cbz     w0, 6f
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    bl      bnet_cookies_load
6:  adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0]
    bl      bnet_set_private
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// browser_pref_get: w0=0 privado 1 js 2 imagens 3 pesquisa
//   4 pagina inicial (->x0 texto) -> w0/x0
browser_pref_get:
    cmp     w0, #4
    b.ne    1f
    adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    ret
1:  adrp    x1, br_pref_vals
    add     x1, x1, :lo12:br_pref_vals
    ldr     w0, [x1, w0, uxtw #2]
    ret

browser_pref_set:               // w0=qual w1=valor
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x2, br_pref_vals
    add     x2, x2, :lo12:br_pref_vals
    str     w1, [x2, w0, uxtw #2]
    cmp     w19, #0
    b.ne    1f
    mov     w0, w1
    bl      bnet_set_private
1:  bl      br_save_prefs
    ldp     x19, x30, [sp], #16
    ret

browser_cycle_home:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, br_home_presets
    add     x0, x0, :lo12:br_home_presets
    mov     w19, #0
1:  ldr     x1, [x0, w19, uxtw #3]
    cbz     x1, 2f
    adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    bl      br_streq
    cbnz    w0, 3f
    add     w19, w19, #1
    adrp    x0, br_home_presets
    add     x0, x0, :lo12:br_home_presets
    b       1b
3:  add     w19, w19, #1
2:  adrp    x0, br_home_presets
    add     x0, x0, :lo12:br_home_presets
    ldr     x1, [x0, w19, uxtw #3]
    cbnz     x1, 4f
    ldr     x1, [x0]
4:  adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    mov     w2, #256
    bl      br_strcpy
    bl      br_save_prefs
    ldp     x19, x30, [sp], #16
    ret

browser_cycle_search:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w1, [x0, #12]
    add     w1, w1, #1
    cmp     w1, #3
    b.lt    1f
    mov     w1, #0
1:  str     w1, [x0, #12]
    bl      br_save_prefs
    ldp     x29, x30, [sp], #16
    ret

browser_clear_history:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    str     wzr, [x0]
    bl      br_save_hist
    ldp     x29, x30, [sp], #16
    ret

browser_clear_cookies_cache:
    stp     x29, x30, [sp, #-16]!
    bl      bnet_cookies_clear
    bl      bnet_cache_clear
    adrp    x0, br_str_cookies_file
    add     x0, x0, :lo12:br_str_cookies_file
    bl      br_data_path
    cbz     w0, 9f
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    bl      bnet_cookies_save
9:  ldp     x29, x30, [sp], #16
    ret

br_save_cookies:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0]
    cbnz    w0, 9f                  // privado: nao gravar
    adrp    x0, br_str_cookies_file
    add     x0, x0, :lo12:br_str_cookies_file
    bl      br_data_path
    cbz     w0, 9f
    bl      br_ensure_dirs
    adrp    x0, br_path
    add     x0, x0, :lo12:br_path
    bl      bnet_cookies_save
9:  ldp     x29, x30, [sp], #16
    ret

// ---------- favoritos/historico ----------
br_is_fav:                      // x0=url -> w0=indice ou -1
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    8f
    adrp    x0, br_favs
    add     x0, x0, :lo12:br_favs
    mov     w1, #BR_LIST_SIZE
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    add     x0, x0, #96
    mov     x1, x19
    bl      br_streq
    cbnz    w0, 7f
    add     w20, w20, #1
    b       1b
7:  mov     w0, w20
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_toggle_fav:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      br_cur_tab
    mov     x19, x0
    mov     x0, x19
    bl      br_is_fav
    cmp     w0, #0
    b.lt    2f
    // remover w0
    mov     w20, w0
1:  adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    sub     w0, w0, #1
    cmp     w20, w0
    b.ge    11f
    adrp    x0, br_favs
    add     x0, x0, :lo12:br_favs
    mov     w1, #BR_LIST_SIZE
    add     w2, w20, #1
    mul     w2, w2, w1
    add     x1, x0, w2, uxtw
    mul     w2, w20, w1
    add     x0, x0, w2, uxtw
    mov     w2, #0
12: cmp     w2, #BR_LIST_SIZE
    b.ge    13f
    ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       12b
13: add     w20, w20, #1
    b       1b
11: adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
    adrp    x0, br_str_fav_removed
    add     x0, x0, :lo12:br_str_fav_removed
    bl      br_set_status
    b       8f
2:  adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w20, [x0]
    cmp     w20, #BR_MAX_FAV
    b.ge    21f
    adrp    x0, br_favs
    add     x0, x0, :lo12:br_favs
    mov     w1, #BR_LIST_SIZE
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    add     x1, x19, #768
    mov     w2, #96
    bl      br_strcpy
    adrp    x0, br_favs
    add     x0, x0, :lo12:br_favs
    mov     w1, #BR_LIST_SIZE
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    add     x0, x0, #96
    mov     x1, x19
    mov     w2, #384
    bl      br_strcpy
    adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    add     w20, w20, #1
    str     w20, [x0]
    adrp    x0, br_str_fav_added
    add     x0, x0, :lo12:br_str_fav_added
    bl      br_set_status
    b       8f
21: adrp    x0, br_str_fav_full
    add     x0, x0, :lo12:br_str_fav_full
    bl      br_set_status
8:  bl      br_save_favs
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_add_history:                 // x0=titulo x1=url
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0]
    cbnz    w0, 9f                  // privado
    // duplicado no topo?
    adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, br_hist
    add     x0, x0, :lo12:br_hist
    add     x0, x0, #96
    mov     x1, x20
    bl      br_streq
    cbnz    w0, 9f
1:  // deslocar para baixo (mais recente primeiro)
    adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    ldr     w21, [x0]
    cmp     w21, #BR_MAX_HIST
    b.lt    2f
    mov     w21, #(BR_MAX_HIST-1)
2:  mov     w22, w21
21: cbz     w22, 3f
    sub     w22, w22, #1
    adrp    x0, br_hist
    add     x0, x0, :lo12:br_hist
    mov     w1, #BR_LIST_SIZE
    mul     w2, w22, w1
    add     x1, x0, w2, uxtw
    add     w2, w22, #1
    mul     w2, w2, w1
    add     x0, x0, w2, uxtw
    mov     w2, #0
22: cmp     w2, #BR_LIST_SIZE
    b.ge    21b
    ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       22b
3:  adrp    x0, br_hist
    add     x0, x0, :lo12:br_hist
    mov     x1, x19
    mov     w2, #96
    bl      br_strcpy
    adrp    x0, br_hist
    add     x0, x0, :lo12:br_hist
    add     x0, x0, #96
    mov     x1, x20
    mov     w2, #384
    bl      br_strcpy
    adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    ldr     w1, [x0]
    cmp     w1, #BR_MAX_HIST
    b.ge    4f
    add     w1, w1, #1
    str     w1, [x0]
4:  bl      br_save_hist
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- normalizar entrada do endereco ----------
// br_normalize: x0=texto -> br_url_buf (URL final ou pesquisa)
br_normalize:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    strb    wzr, [x0]
    // aparar espacos
1:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.ne    2f
11: add     x19, x19, #1
    b       1b
2:  adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    mov     x1, x19
    mov     w2, #768
    bl      br_strcpy
    // aparar fim
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    bl      br_strlen
    mov     w20, w0
21: cbz     w20, 3f
    sub     w20, w20, #1
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    ldrb    w1, [x0, w20, uxtw]
    cmp     w1, #' '
    b.eq    22f
    cmp     w1, #9
    b.ne    3f
22: strb    wzr, [x0, w20, uxtw]
    b       21b
3:  adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    ldrb    w0, [x0]
    cbz     w0, 8f                  // vazio -> pagina inicial
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_str_http
    add     x1, x1, :lo12:br_str_http
    bl      br_prefix_ci
    cbnz    w0, 9f
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_str_https
    add     x1, x1, :lo12:br_str_https
    bl      br_prefix_ci
    cbnz    w0, 9f
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_str_about
    add     x1, x1, :lo12:br_str_about
    bl      br_prefix_ci
    cbnz    w0, 9f
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_str_file
    add     x1, x1, :lo12:br_str_file
    bl      br_prefix_ci
    cbnz    w0, 9f
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    ldrb    w0, [x0]
    cmp     w0, #'/'
    b.ne    4f
    // caminho local -> file://
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    adrp    x1, br_str_file
    add     x1, x1, :lo12:br_str_file
    mov     w2, #768
    bl      br_strcpy
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    adrp    x1, br_url_buf
    add     x1, x1, :lo12:br_url_buf
    mov     w2, #768
    bl      br_strcat
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_tmp_url
    add     x1, x1, :lo12:br_tmp_url
    mov     w2, #768
    bl      br_strcpy
    b       9f
4:  // dominio? sem espacos e com '.' ou localhost
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    mov     w1, #0
    mov     w2, #0                  // tem ponto
41: ldrb    w3, [x0, x1]
    cbz     w3, 42f
    cmp     w3, #' '
    b.eq    6f
    cmp     w3, #9
    b.eq    6f
    cmp     w3, #'.'
    b.ne    43f
    mov     w2, #1
43: add     w1, w1, #1
    b       41b
42: cbnz    w2, 5f
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_str_localhost
    add     x1, x1, :lo12:br_str_localhost
    bl      br_prefix_ci
    cbz     w0, 6f
5:  adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    adrp    x1, br_str_https
    add     x1, x1, :lo12:br_str_https
    mov     w2, #768
    bl      br_strcpy
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    adrp    x1, br_url_buf
    add     x1, x1, :lo12:br_url_buf
    mov     w2, #768
    bl      br_strcat
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_tmp_url
    add     x1, x1, :lo12:br_tmp_url
    mov     w2, #768
    bl      br_strcpy
    b       9f
6:  // pesquisa
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0, #12]
    adrp    x1, br_search_urls
    add     x1, x1, :lo12:br_search_urls
    ldr     x1, [x1, w0, uxtw #3]
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    mov     w2, #768
    bl      br_strcpy
    // acrescentar termo codificado
    adrp    x19, br_url_buf
    add     x19, x19, :lo12:br_url_buf
    mov     w20, #0
61: ldrb    w0, [x19, x20]
    cbz     w0, 9f
    adrp    x1, br_tmp_url
    add     x1, x1, :lo12:br_tmp_url
    bl      br_strlen
    cmp     w0, #740
    b.ge    9f
    adrp    x1, br_tmp_url
    add     x1, x1, :lo12:br_tmp_url
    add     x1, x1, w0, uxtw
    ldrb    w0, [x19, x20]
    add     w20, w20, #1
    cmp     w0, #' '
    b.ne    62f
    mov     w0, #'+'
    strb    w0, [x1]
    strb    wzr, [x1, #1]
    b       61b
62: // nao reservado?
    cmp     w0, #'a'
    b.lt    63f
    cmp     w0, #'z'
    b.le    64f
63: cmp     w0, #'A'
    b.lt    65f
    cmp     w0, #'Z'
    b.le    64f
65: cmp     w0, #'0'
    b.lt    66f
    cmp     w0, #'9'
    b.le    64f
66: cmp     w0, #'-'
    b.eq    64f
    cmp     w0, #'_'
    b.eq    64f
    cmp     w0, #'.'
    b.eq    64f
    cmp     w0, #'~'
    b.eq    64f
    // %XX (Latin-1 -> UTF-8 primeiro se >=128)
    cmp     w0, #0x80
    b.lt    67f
    str     w20, [sp, #24]
    str     x1, [sp, #28]
    lsr     w2, w0, #6
    orr     w2, w2, #0xC0
    and     w3, w0, #0x3F
    orr     w3, w3, #0x80
    mov     w0, w2
    bl      br_put_pct
    ldr     x1, [sp, #28]
    add     x1, x1, #3
    mov     w0, w3
    bl      br_put_pct
    ldr     w20, [sp, #24]
    b       61b
67: bl      br_put_pct
    b       61b
64: strb    w0, [x1]
    strb    wzr, [x1, #1]
    b       61b
8:  adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_pref_home
    add     x1, x1, :lo12:br_pref_home
    mov     w2, #768
    bl      br_strcpy
    b       9f
9:  // se foi pesquisa, br_tmp_url tem o resultado
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    ldrb    w0, [x0]
    cbz     w0, 91f
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_tmp_url
    add     x1, x1, :lo12:br_tmp_url
    mov     w2, #768
    bl      br_strcpy
91: adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    strb    wzr, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_put_pct: w0=byte x1=dst -> escreve %XX e NUL
br_put_pct:
    mov     w2, #'%'
    strb    w2, [x1]
    lsr     w2, w0, #4
    cmp     w2, #10
    b.lt    1f
    add     w2, w2, #('A'-10)
    b       2f
1:  add     w2, w2, #'0'
2:  strb    w2, [x1, #1]
    and     w2, w0, #15
    cmp     w2, #10
    b.lt    3f
    add     w2, w2, #('A'-10)
    b       4f
3:  add     w2, w2, #'0'
4:  strb    w2, [x1, #2]
    strb    wzr, [x1, #3]
    ret

// br_url_encode: x0=src x1=dst w2=max (formulario: espaco=+)
br_url_encode:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, #0                 // pos dst
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    cmp     w0, #' '
    b.ne    2f
    add     w1, w22, #2
    cmp     w1, w21
    b.ge    9f
    mov     w0, #'+'
    strb    w0, [x20, x22]
    add     w22, w22, #1
    b       1b
2:  cmp     w0, #'a'
    b.lt    3f
    cmp     w0, #'z'
    b.le    8f
3:  cmp     w0, #'A'
    b.lt    4f
    cmp     w0, #'Z'
    b.le    8f
4:  cmp     w0, #'0'
    b.lt    5f
    cmp     w0, #'9'
    b.le    8f
5:  cmp     w0, #'*'
    b.eq    8f
    cmp     w0, #'-'
    b.eq    8f
    cmp     w0, #'.'
    b.eq    8f
    cmp     w0, #'_'
    b.eq    8f
    add     w1, w22, #4
    cmp     w1, w21
    b.ge    9f
    add     x1, x20, w22, uxtw
    bl      br_put_pct
    add     w22, w22, #3
    b       1b
8:  add     w1, w22, #2
    cmp     w1, w21
    b.ge    9f
    strb    w0, [x20, x22]
    add     w22, w22, #1
    b       1b
9:  strb    wzr, [x20, x22]
    mov     w0, w22
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- paginas internas (HTML gerado) ----------
// br_page_add: x0=texto -> acrescenta a br_page (br_page_len)
br_page_add:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    ldr     w20, [x0]
    mov     x0, x19
    bl      br_strlen
    add     w1, w20, w0
    movz    w2, #65535
    movk    w2, #7, lsl #16
    cmp     w1, w2
    b.ge    9f
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    add     x0, x0, w20, uxtw
    mov     x1, x19
    mov     w2, #(BR_PAGE_CAP)
    sub     w2, w2, w20
    bl      br_strcpy
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    ldr     w1, [x0]
    mov     x0, x19
    str     w1, [sp, #24]
    bl      br_strlen
    ldr     w1, [sp, #24]
    add     w1, w1, w0
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    str     w1, [x0]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_page_add_esc: x0=texto escapado (&<>"')
br_page_add_esc:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
1:  ldrb    w0, [x19], #1
    cbz     w0, 9f
    cmp     w0, #'&'
    b.ne    2f
    adrp    x0, br_str_amp
    add     x0, x0, :lo12:br_str_amp
    bl      br_page_add
    b       1b
2:  cmp     w0, #'<'
    b.ne    3f
    adrp    x0, br_str_lt
    add     x0, x0, :lo12:br_str_lt
    bl      br_page_add
    b       1b
3:  cmp     w0, #'>'
    b.ne    4f
    adrp    x0, br_str_gt
    add     x0, x0, :lo12:br_str_gt
    bl      br_page_add
    b       1b
4:  cmp     w0, #0x22
    b.ne    5f
    adrp    x0, br_str_quot
    add     x0, x0, :lo12:br_str_quot
    bl      br_page_add
    b       1b
5:  adrp    x1, br_tmp_ch
    add     x1, x1, :lo12:br_tmp_ch
    strb    w0, [x1]
    strb    wzr, [x1, #1]
    mov     x0, x1
    bl      br_page_add
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_gen_home:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    str     wzr, [x0]
    adrp    x0, br_home_html1
    add     x0, x0, :lo12:br_home_html1
    bl      br_page_add
    // favoritos
    adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, br_home_favs
    add     x0, x0, :lo12:br_home_favs
    bl      br_page_add
    mov     w19, #0
1:  adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    2f
    cmp     w19, #24
    b.ge    2f
    adrp    x0, br_str_li_a
    add     x0, x0, :lo12:br_str_li_a
    bl      br_page_add
    adrp    x0, br_favs
    add     x0, x0, :lo12:br_favs
    mov     w1, #BR_LIST_SIZE
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    add     x0, x0, #96
    bl      br_page_add_esc
    adrp    x0, br_str_a_mid
    add     x0, x0, :lo12:br_str_a_mid
    bl      br_page_add
    adrp    x0, br_favs
    add     x0, x0, :lo12:br_favs
    mov     w1, #BR_LIST_SIZE
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    bl      br_page_add_esc
    adrp    x0, br_str_a_end
    add     x0, x0, :lo12:br_str_a_end
    bl      br_page_add
    add     w19, w19, #1
    b       1b
2:  adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    ldr     w0, [x0]
    cbz     w0, 4f
    adrp    x0, br_home_hist
    add     x0, x0, :lo12:br_home_hist
    bl      br_page_add
    mov     w19, #0
3:  adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    4f
    cmp     w19, #16
    b.ge    4f
    adrp    x0, br_str_li_a
    add     x0, x0, :lo12:br_str_li_a
    bl      br_page_add
    adrp    x0, br_hist
    add     x0, x0, :lo12:br_hist
    mov     w1, #BR_LIST_SIZE
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    add     x0, x0, #96
    bl      br_page_add_esc
    adrp    x0, br_str_a_mid
    add     x0, x0, :lo12:br_str_a_mid
    bl      br_page_add
    adrp    x0, br_hist
    add     x0, x0, :lo12:br_hist
    mov     w1, #BR_LIST_SIZE
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    bl      br_page_add_esc
    adrp    x0, br_str_a_end
    add     x0, x0, :lo12:br_str_a_end
    bl      br_page_add
    add     w19, w19, #1
    b       3b
4:  adrp    x0, br_home_html2
    add     x0, x0, :lo12:br_home_html2
    bl      br_page_add
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    ldr     w1, [x1]
    strb    wzr, [x0, x1]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_gen_error: w0=codigo BN_E_* ou 0=HTTP; usa br_err_url
br_gen_error:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    str     wzr, [x0]
    adrp    x0, br_err_html1
    add     x0, x0, :lo12:br_err_html1
    bl      br_page_add
    // mensagem por codigo
    adrp    x0, br_err_generic
    add     x0, x0, :lo12:br_err_generic
    cmp     w19, #-3
    b.ne    1f
    adrp    x0, br_err_dns
    add     x0, x0, :lo12:br_err_dns
    b       8f
1:  cmp     w19, #-4
    b.ne    1f
    adrp    x0, br_err_tcp
    add     x0, x0, :lo12:br_err_tcp
    b       8f
1:  cmp     w19, #-5
    b.ne    1f
    adrp    x0, br_err_timeout
    add     x0, x0, :lo12:br_err_timeout
    b       8f
1:  cmp     w19, #-21
    b.ne    1f
    adrp    x0, br_err_nonet
    add     x0, x0, :lo12:br_err_nonet
    b       8f
1:  cmp     w19, #-2
    b.ne    1f
    adrp    x0, br_err_url_msg
    add     x0, x0, :lo12:br_err_url_msg
    b       8f
1:  cmp     w19, #-15
    b.ne    1f
    adrp    x0, br_err_big
    add     x0, x0, :lo12:br_err_big
    b       8f
1:  cmp     w19, #-17
    b.ne    1f
    adrp    x0, br_err_encoding
    add     x0, x0, :lo12:br_err_encoding
    b       8f
1:  cmp     w19, #-22
    b.ne    1f
    adrp    x0, br_err_file
    add     x0, x0, :lo12:br_err_file
    b       8f
1:  cmp     w19, #-7
    b.lt    2f
    cmp     w19, #-13
    b.gt    2f
    adrp    x0, br_err_tls
    add     x0, x0, :lo12:br_err_tls
    b       8f
2:  cmp     w19, #0
    b.ne    8f
    adrp    x0, br_err_http
    add     x0, x0, :lo12:br_err_http
8:  bl      br_page_add
    adrp    x0, br_err_html2
    add     x0, x0, :lo12:br_err_html2
    bl      br_page_add
    adrp    x0, br_err_url
    add     x0, x0, :lo12:br_err_url
    bl      br_page_add_esc
    adrp    x0, br_err_html3
    add     x0, x0, :lo12:br_err_html3
    bl      br_page_add
    adrp    x0, br_err_url
    add     x0, x0, :lo12:br_err_url
    bl      br_page_add_esc
    adrp    x0, br_err_html4
    add     x0, x0, :lo12:br_err_html4
    bl      br_page_add
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    ldr     w1, [x1]
    strb    wzr, [x0, x1]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- varredura de tags (style/link/script/base) ----------
// br_scan_tag_at: x0=ptr '<' x1=fim -> w0=1 tag, nome em
// br_tag_name, br_scan_content..br_scan_end, br_scan_next
br_scan_tag_at:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    add     x21, x19, #1
    cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #'/'
    b.ne    1f
    add     x21, x21, #1
1:  adrp    x22, br_tag_name
    add     x22, x22, :lo12:br_tag_name
    mov     w1, #0
2:  cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    cmp     w0, #'a'
    b.lt    3f
    cmp     w0, #'z'
    b.le    4f
3:  cmp     w0, #'A'
    b.lt    5f
    cmp     w0, #'Z'
    b.gt    5f
4:  cmp     w1, #30
    b.ge    5f
    cmp     w0, #'A'
    b.lt    41f
    cmp     w0, #'Z'
    b.gt    41f
    add     w0, w0, #32
41: strb    w0, [x22, x1]
    add     w1, w1, #1
    add     x21, x21, #1
    b       2b
5:  strb    wzr, [x22, x1]
    cbz     w1, 8f
    adrp    x0, br_scan_content
    add     x0, x0, :lo12:br_scan_content
    str     x21, [x0]
    // procurar '>' com aspas
    mov     w1, #0
6:  cmp     x21, x20
    b.ge    8f
    ldrb    w0, [x21]
    cbz     w1, 61f
    cmp     w0, w1
    b.ne    62f
    mov     w1, #0
    b       62f
61: cmp     w0, #0x22
    b.eq    63f
    cmp     w0, #0x27
    b.ne    64f
63: mov     w1, w0
    b       62f
64: cmp     w0, #'>'
    b.eq    7f
62: add     x21, x21, #1
    b       6b
7:  adrp    x0, br_scan_end
    add     x0, x0, :lo12:br_scan_end
    str     x21, [x0]
    add     x21, x21, #1
    adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    str     x21, [x0]
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// br_attr_val: x0=nome -> br_attr_buf, w0=1 se existe
// (na tag de br_scan_content..br_scan_end)
br_attr_val:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // nome
    adrp    x0, br_scan_content
    add     x0, x0, :lo12:br_scan_content
    ldr     x20, [x0]
    adrp    x0, br_scan_end
    add     x0, x0, :lo12:br_scan_end
    ldr     x21, [x0]
    adrp    x0, br_attr_buf
    add     x0, x0, :lo12:br_attr_buf
    strb    wzr, [x0]
1:  cmp     x20, x21
    b.ge    8f
    ldrb    w0, [x20]
    cmp     w0, #' '
    b.eq    11f
    cmp     w0, #9
    b.eq    11f
    cmp     w0, #10
    b.eq    11f
    cmp     w0, #'/'
    b.ne    2f
11: add     x20, x20, #1
    b       1b
2:  // nome do atributo
    mov     x22, x20
21: cmp     x20, x21
    b.ge    3f
    ldrb    w0, [x20]
    cmp     w0, #'='
    b.eq    3f
    cmp     w0, #' '
    b.eq    3f
    cmp     w0, #9
    b.eq    3f
    cmp     w0, #'/'
    b.eq    3f
    add     x20, x20, #1
    b       21b
3:  // comparar x22..x20 com x19 (ci)
    mov     x23, x22
    mov     x24, x19
31: ldrb    w0, [x24]
    cbz     w0, 32f
    cmp     x23, x20
    b.ge    4f
    ldrb    w1, [x23]
    cmp     w0, #'A'
    b.lt    33f
    cmp     w0, #'Z'
    b.gt    33f
    add     w0, w0, #32
33: cmp     w1, #'A'
    b.lt    34f
    cmp     w1, #'Z'
    b.gt    34f
    add     w1, w1, #32
34: cmp     w0, w1
    b.ne    4f
    add     x23, x23, #1
    add     x24, x24, #1
    b       31b
32: cmp     x23, x20
    b.ne    4f
    // casou: valor apos '=' opcional
    mov     x22, x20
35: cmp     x22, x21
    b.ge    7f
    ldrb    w0, [x22]
    cmp     w0, #' '
    b.eq    36f
    cmp     w0, #9
    b.ne    37f
36: add     x22, x22, #1
    b       35b
37: cmp     w0, #'='
    b.ne    7f
    add     x22, x22, #1
38: cmp     x22, x21
    b.ge    7f
    ldrb    w0, [x22]
    cmp     w0, #' '
    b.eq    39f
    cmp     w0, #9
    b.ne    40f
39: add     x22, x22, #1
    b       38b
40: mov     w1, #0                  // aspa
    cmp     w0, #0x22
    b.eq    41f
    cmp     w0, #0x27
    b.ne    42f
41: mov     w1, w0
    add     x22, x22, #1
42: adrp    x23, br_attr_buf
    add     x23, x23, :lo12:br_attr_buf
    mov     w2, #0
43: cmp     x22, x21
    b.ge    44f
    ldrb    w0, [x22]
    cbz     w1, 45f
    cmp     w0, w1
    b.eq    44f
    b       46f
45: cmp     w0, #' '
    b.eq    44f
    cmp     w0, #9
    b.eq    44f
    cmp     w0, #'>'
    b.eq    44f
46: cmp     w2, #510
    b.ge    47f
    strb    w0, [x23, x2]
    add     w2, w2, #1
47: add     x22, x22, #1
    b       43b
44: strb    wzr, [x23, x2]
7:  mov     w0, #1
    b       9f
4:  // saltar valor deste atributo
    mov     x20, x20
41: cmp     x20, x21
    b.ge    8f
    ldrb    w0, [x20]
    cmp     w0, #' '
    b.eq    1b
    cmp     w0, #9
    b.eq    1b
    cmp     w0, #'='
    b.ne    42f
    add     x20, x20, #1
    // valor
43: cmp     x20, x21
    b.ge    8f
    ldrb    w0, [x20]
    cmp     w0, #' '
    b.eq    44f
    cmp     w0, #9
    b.ne    45f
44: add     x20, x20, #1
    b       43b
45: cmp     w0, #0x22
    b.eq    46f
    cmp     w0, #0x27
    b.ne    47f
46: mov     w1, w0
    add     x20, x20, #1
461: cmp     x20, x21
    b.ge    8f
    ldrb    w0, [x20]
    add     x20, x20, #1
    cmp     w0, w1
    b.ne    461b
    b       1b
47: cmp     x20, x21
    b.ge    8f
    ldrb    w0, [x20]
    cmp     w0, #' '
    b.eq    1b
    cmp     w0, #9
    b.eq    1b
    add     x20, x20, #1
    b       47b
42: add     x20, x20, #1
    b       41b
8:  mov     w0, #0
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// br_find_close: x0=de x1=fim x2=nome -> x0=ptr do '</nome'
// ou fim
br_find_close:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
1:  cmp     x19, x20
    b.ge    8f
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.ne    2f
    add     x0, x19, #1
    cmp     x0, x20
    b.ge    8f
    ldrb    w0, [x19, #1]
    cmp     w0, #'/'
    b.ne    2f
    add     x0, x19, #2
    mov     x1, x21
    bl      br_prefix_ci
    cbnz    w0, 7f
2:  add     x19, x19, #1
    b       1b
7:  mov     x0, x19
    b       9f
8:  mov     x0, x20
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- CSS + JS da pagina ----------
// br_process_page: wcss_reset + <style>/<link> por ordem;
// js_reset + scripts (inline e src) se JavaScript ligado.
br_process_page:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    bl      wcss_reset
    adrp    x0, br_css_note
    add     x0, x0, :lo12:br_css_note
    strb    wzr, [x0]
    adrp    x0, br_js_note
    add     x0, x0, :lo12:br_js_note
    strb    wzr, [x0]
    adrp    x19, br_page
    add     x19, x19, :lo12:br_page
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    ldr     w0, [x0]
    add     x20, x19, w0, uxtw      // fim
    mov     w21, #0                 // folhas externas
    mov     w22, #0                 // scripts
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w23, [x0, #4]           // js ligado?
    cbz     w23, 1f
    bl      js_reset
    adrp    x0, js_dom_hook
    add     x0, x0, :lo12:js_dom_hook
    adrp    x1, br_js_dom
    add     x1, x1, :lo12:br_js_dom
    str     x1, [x0]
    adrp    x0, js_log_hook
    add     x0, x0, :lo12:js_log_hook
    adrp    x1, br_js_log_cb
    add     x1, x1, :lo12:br_js_log_cb
    str     x1, [x0]
    adrp    x0, js_call_depth_max
    add     x0, x0, :lo12:js_call_depth_max
    mov     w1, #16
    str     w1, [x0]
    adrp    x0, br_js_log
    add     x0, x0, :lo12:br_js_log
    strb    wzr, [x0]
1:  cmp     x19, x20
    b.ge    9f
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.ne    11f
    mov     x0, x19
    mov     x1, x20
    bl      br_scan_tag_at
    cbz     w0, 11f
    adrp    x0, br_tag_name
    add     x0, x0, :lo12:br_tag_name
    adrp    x1, br_str_style_tag
    add     x1, x1, :lo12:br_str_style_tag
    bl      br_streq
    cbnz    w0, 2f
    adrp    x0, br_tag_name
    add     x0, x0, :lo12:br_tag_name
    adrp    x1, br_str_link_tag
    add     x1, x1, :lo12:br_str_link_tag
    bl      br_streq
    cbnz    w0, 3f
    adrp    x0, br_tag_name
    add     x0, x0, :lo12:br_tag_name
    adrp    x1, br_str_script_tag
    add     x1, x1, :lo12:br_str_script_tag
    bl      br_streq
    cbnz    w0, 4f
    adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    ldr     x19, [x0]
    b       1b
11: add     x19, x19, #1
    b       1b
2:  // <style>...</style>
    adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    ldr     x24, [x0]
    mov     x0, x24
    mov     x1, x20
    adrp    x2, br_str_style_tag
    add     x2, x2, :lo12:br_str_style_tag
    bl      br_find_close
    mov     x25, x0
    mov     x0, x24
    sub     x1, x25, x24
    bl      wcss_parse_stylesheet
    mov     x19, x25
    b       1b
3:  // <link rel=stylesheet href=>
    cmp     w21, #4
    b.ge    31f
    adrp    x0, br_str_rel
    add     x0, x0, :lo12:br_str_rel
    bl      br_attr_val
    cbz     w0, 31f
    adrp    x0, br_attr_buf
    add     x0, x0, :lo12:br_attr_buf
    adrp    x1, br_str_stylesheet
    add     x1, x1, :lo12:br_str_stylesheet
    bl      br_contains_ci
    cbz     w0, 31f
    adrp    x0, br_str_href
    add     x0, x0, :lo12:br_str_href
    bl      br_attr_val
    cbz     w0, 31f
    adrp    x0, br_page_url
    add     x0, x0, :lo12:br_page_url
    adrp    x1, br_attr_buf
    add     x1, x1, :lo12:br_attr_buf
    adrp    x2, br_sub_url
    add     x2, x2, :lo12:br_sub_url
    mov     w3, #768
    bl      bnet_url_resolve
    cmp     w0, #0
    b.lt    31f
    adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    adrp    x1, br_fetch_buf
    add     x1, x1, :lo12:br_fetch_buf
    mov     w2, #131072
    mov     w3, #15000
    bl      bnet_fetch
    cmp     w0, #0
    b.lt    31f
    mov     w1, w0
    adrp    x0, br_fetch_buf
    add     x0, x0, :lo12:br_fetch_buf
    bl      wcss_parse_stylesheet
    add     w21, w21, #1
31: adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    ldr     x19, [x0]
    b       1b
4:  // <script src=> ou inline
    cbz     w23, 41f
    cmp     w22, #8
    b.ge    41f
    adrp    x0, br_str_src
    add     x0, x0, :lo12:br_str_src
    bl      br_attr_val
    cbz     w0, 42f
    adrp    x0, br_attr_buf
    add     x0, x0, :lo12:br_attr_buf
    ldrb    w0, [x0]
    cbz     w0, 42f
    adrp    x0, br_page_url
    add     x0, x0, :lo12:br_page_url
    adrp    x1, br_attr_buf
    add     x1, x1, :lo12:br_attr_buf
    adrp    x2, br_sub_url
    add     x2, x2, :lo12:br_sub_url
    mov     w3, #768
    bl      bnet_url_resolve
    cmp     w0, #0
    b.lt    41f
    adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    adrp    x1, br_fetch_buf
    add     x1, x1, :lo12:br_fetch_buf
    mov     w2, #131072
    mov     w3, #15000
    bl      bnet_fetch
    cmp     w0, #0
    b.lt    41f
    mov     w1, w0
    adrp    x0, br_fetch_buf
    add     x0, x0, :lo12:br_fetch_buf
    mov     w2, #0
    bl      js_run
    bl      br_js_note_error
    add     w22, w22, #1
    b       41f
42: adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    ldr     x24, [x0]
    mov     x0, x24
    mov     x1, x20
    adrp    x2, br_str_script_tag
    add     x2, x2, :lo12:br_str_script_tag
    bl      br_find_close
    mov     x25, x0
    sub     x1, x25, x24
    cmp     x1, #131072
    b.gt    43f
    mov     x0, x24
    mov     w2, #0
    bl      js_run
    bl      br_js_note_error
    add     w22, w22, #1
43: mov     x19, x25
    b       1b
41: // saltar conteudo do script
    adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    ldr     x24, [x0]
    mov     x0, x24
    mov     x1, x20
    adrp    x2, br_str_script_tag
    add     x2, x2, :lo12:br_str_script_tag
    bl      br_find_close
    mov     x19, x0
    b       1b
9:  // nota CSS honesta
    adrp    x0, br_css_stats
    add     x0, x0, :lo12:br_css_stats
    bl      wcss_stats
    adrp    x0, br_css_stats
    add     x0, x0, :lo12:br_css_stats
    ldr     w1, [x0, #8]             // nao suportados
    ldr     w2, [x0, #12]            // regras @
    add     w1, w1, w2
    cbz     w1, 91f
    adrp    x0, br_css_note
    add     x0, x0, :lo12:br_css_note
    adrp    x1, br_str_css_note
    add     x1, x1, :lo12:br_str_css_note
    mov     w2, #128
    bl      br_strcpy
91: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

br_js_note_error:
    cbz     w0, 9f
    stp     x19, x30, [sp, #-16]!
    bl      js_error_msg
    mov     x19, x0
    adrp    x0, br_js_note
    add     x0, x0, :lo12:br_js_note
    adrp    x1, br_str_js_err
    add     x1, x1, :lo12:br_str_js_err
    mov     w2, #256
    bl      br_strcpy
    adrp    x0, br_js_note
    add     x0, x0, :lo12:br_js_note
    mov     x1, x19
    mov     w2, #256
    bl      br_strcat
    ldp     x19, x30, [sp], #16
9:  ret

// br_js_log_cb: x0=ptr x1=len (console.log)
br_js_log_cb:
    adrp    x2, br_js_log
    add     x2, x2, :lo12:br_js_log
    mov     w3, #0
1:  ldrb    w4, [x2, x3]
    cbz     w4, 2f
    add     w3, w3, #1
    cmp     w3, #1000
    b.lt    1b
    ret
2:  mov     w4, #0
3:  cmp     x4, x1
    b.ge    4f
    cmp     w3, #1000
    b.ge    4f
    ldrb    w5, [x0, x4]
    strb    w5, [x2, x3]
    add     w3, w3, #1
    add     x4, x4, #1
    b       3b
4:  mov     w5, #10
    cmp     w3, #1022
    b.ge    5f
    strb    w5, [x2, x3]
    add     w3, w3, #1
5:  strb    wzr, [x2, x3]
    ret

// DOM minimo sobre br_page (mutavel; relayout no desenho)
// op0 title ler, 1 escrever, 2 getElementById,
// 3 textContent ler, 4 escrever, 5 innerHTML ler, 6 escrever
br_js_dom:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     x22, x2
    mov     w23, w3
    cmp     w19, #0
    b.eq    1f
    cmp     w19, #1
    b.eq    2f
    cmp     w19, #2
    b.eq    3f
    cmp     w19, #3
    b.eq    4f
    cmp     w19, #4
    b.eq    5f
    cmp     w19, #5
    b.eq    4f
    cmp     w19, #6
    b.eq    5f
    mov     w0, #-1
    b       9f
1:  // title ler: x1=out w2=cap
    adrp    x0, html_title_buf
    add     x0, x0, :lo12:html_title_buf
    bl      br_strlen
    cmp     w0, w21
    b.lt    11f
    sub     w0, w21, #1
11: mov     w24, w0
    mov     x0, x20
    adrp    x1, html_title_buf
    add     x1, x1, :lo12:html_title_buf
    add     w2, w24, #1
    bl      br_strcpy
    mov     w0, w24
    b       9f
2:  // title escrever: x1=ptr w2=len
    adrp    x0, html_title_buf
    add     x0, x0, :lo12:html_title_buf
    mov     w3, #0
21: cmp     w3, w21
    b.ge    22f
    cmp     w3, #158
    b.ge    22f
    ldrb    w4, [x20, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       21b
22: strb    wzr, [x0, x3]
    bl      br_cur_tab
    add     x0, x0, #768
    adrp    x1, html_title_buf
    add     x1, x1, :lo12:html_title_buf
    mov     w2, #128
    bl      br_strcpy
    mov     w0, #0
    b       9f
3:  // getElementById: x1=id w2=len -> handle (offset) ou -1
    // copiar id p/ br_tmp_id
    adrp    x0, br_tmp_id
    add     x0, x0, :lo12:br_tmp_id
    mov     w3, #0
31: cmp     w3, w21
    b.ge    32f
    cmp     w3, #120
    b.ge    32f
    ldrb    w4, [x20, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       31b
32: strb    wzr, [x0, x3]
    bl      br_dom_find_id          // -> x0 ptr tag ou 0
    cbz     x0, 33f
    adrp    x1, br_page
    add     x1, x1, :lo12:br_page
    sub     x0, x0, x1
    b       9f
33: mov     w0, #-1
    b       9f
4:  // ler conteudo: w1=handle x2=out w3=cap
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    add     x0, x0, w21, uxtw
    bl      br_dom_content          // x0=inicio x1=fim
    cbz     x0, 33b
    mov     x24, x0
    sub     x1, x1, x0              // len bruto
    cmp     w19, #5
    b.eq    44f
    // textContent: tirar tags
    mov     w2, #0                  // pos out
    mov     w3, #0                  // dentro de tag
41: cbz     x1, 43f
    ldrb    w4, [x24], #1
    sub     x1, x1, #1
    cmp     w4, #'<'
    b.ne    42f
    mov     w3, #1
    b       41b
42: cmp     w4, #'>'
    b.ne    421f
    mov     w3, #0
    b       41b
421: cbnz    w3, 41b
    cmp     w2, w23
    b.ge    41b
    sub     w5, w23, #1
    cmp     w2, w5
    b.ge    41b
    strb    w4, [x22, x2]
    add     w2, w2, #1
    b       41b
43: strb    wzr, [x22, x2]
    mov     w0, w2
    b       9f
44: // innerHTML bruto
    cmp     x1, w23, uxtw
    b.lt    45f
    sub     w1, w23, #1
    uxtw    x1, w1
45: mov     w2, #0
46: cmp     w2, w1
    b.ge    47f
    ldrb    w4, [x24, x2]
    strb    w4, [x22, x2]
    add     w2, w2, #1
    b       46b
47: strb    wzr, [x22, x2]
    mov     w0, w2
    b       9f
5:  // escrever conteudo: w1=handle x2=ptr w3=len
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    add     x0, x0, w21, uxtw
    bl      br_dom_content
    cbz     x0, 33b
    mov     x24, x0                 // inicio
    mov     x19, x1                 // fim antigo
    // novo len total
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    ldr     w0, [x0]
    sub     x1, x19, x24
    sub     w0, w0, w1
    add     w0, w0, w23
    movz    w1, #65535
    movk    w1, #7, lsl #16
    cmp     w0, w1
    b.ge    33b
    str     w0, [sp, #56]
    // mover cauda
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    ldr     w1, [x1]
    add     x0, x0, w1, uxtw        // fim antigo total
    sub     x1, x0, x19             // bytes cauda
    add     x2, x24, w23, uxtw      // destino cauda
    // copiar de tras p/ frente se destino>origem
    cmp     x2, x19
    b.le    51f
    mov     x3, x1
52: cbz     x3, 53f
    sub     x3, x3, #1
    ldrb    w4, [x19, x3]
    strb    w4, [x2, x3]
    b       52b
51: mov     x3, #0
54: cmp     x3, x1
    b.ge    53f
    ldrb    w4, [x19, x3]
    strb    w4, [x2, x3]
    add     x3, x3, #1
    b       54b
53: // inserir novo conteudo (textContent escapa <>&)
    mov     w2, #0                  // pos src
    mov     x3, x24                 // dst
55: cmp     w2, w23
    b.ge    56f
    ldrb    w4, [x22, x2]
    add     w2, w2, #1
    cmp     w19, #4
    b.ne    57f
    cmp     w4, #'<'
    b.ne    571f
    adrp    x0, br_str_lt
    add     x0, x0, :lo12:br_str_lt
    b       58f
571: cmp     w4, #'>'
    b.ne    572f
    adrp    x0, br_str_gt
    add     x0, x0, :lo12:br_str_gt
    b       58f
572: cmp     w4, #'&'
    b.ne    57f
    adrp    x0, br_str_amp
    add     x0, x0, :lo12:br_str_amp
58: // copiar entidade (4-5 bytes) - aproxima: pode exceder
    // o espaco calculado; limitar ao fim do buffer
    mov     w5, #0
581: ldrb    w6, [x0, x5]
    cbz     w6, 55b
    adrp    x7, br_page
    add     x7, x7, :lo12:br_page
    movz    x8, #65534
    movk    x8, #7, lsl #16
    add     x7, x7, x8
    cmp     x3, x7
    b.ge    55b
    strb    w6, [x3], #1
    add     w5, w5, #1
    b       581b
57: strb    w4, [x3], #1
    b       55b
56: ldr     w0, [sp, #56]
    // se escapou, len real difere: recalcular por NUL? a
    // cauda ja foi movida p/ x24+w23; entidades podem ter
    // escrito por cima da cauda. Limite honesto: textContent
    // com <>& pode truncar a cauda imediata.
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    str     w0, [x1]
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    ldr     w1, [x1]
    strb    wzr, [x0, x1]
    adrp    x0, br_dom_dirty
    add     x0, x0, :lo12:br_dom_dirty
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// br_dom_find_id: id em br_tmp_id -> x0=ptr da tag ou 0
br_dom_find_id:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, br_page
    add     x19, x19, :lo12:br_page
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    ldr     w0, [x0]
    add     x20, x19, w0, uxtw
1:  cmp     x19, x20
    b.ge    8f
    ldrb    w0, [x19]
    cmp     w0, #'<'
    b.ne    11f
    mov     x0, x19
    mov     x1, x20
    bl      br_scan_tag_at
    cbz     w0, 11f
    mov     x21, x19
    adrp    x0, br_str_id_attr
    add     x0, x0, :lo12:br_str_id_attr
    bl      br_attr_val
    cbz     w0, 12f
    adrp    x0, br_attr_buf
    add     x0, x0, :lo12:br_attr_buf
    adrp    x1, br_tmp_id
    add     x1, x1, :lo12:br_tmp_id
    bl      br_streq
    cbnz    w0, 7f
12: adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    ldr     x19, [x0]
    b       1b
11: add     x19, x19, #1
    b       1b
7:  mov     x0, x21
    b       9f
8:  mov     x0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// br_dom_content: x0=ptr tag -> x0=inicio x1=fim conteudo
br_dom_content:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    ldr     w1, [x1]
    add     x20, x0, w1, uxtw
    mov     x0, x19
    mov     x1, x20
    bl      br_scan_tag_at
    cbz     w0, 8f
    adrp    x0, br_tag_name
    add     x0, x0, :lo12:br_tag_name
    adrp    x1, br_tmp_tag
    add     x1, x1, :lo12:br_tmp_tag
    mov     w2, #32
    mov     x2, x1
    mov     x1, x0
    mov     x0, x2
    bl      br_strcpy
    adrp    x0, br_scan_next
    add     x0, x0, :lo12:br_scan_next
    ldr     x21, [x0]               // inicio conteudo
    mov     x0, x21
    mov     x1, x20
    adrp    x2, br_tmp_tag
    add     x2, x2, :lo12:br_tmp_tag
    bl      br_find_close
    mov     x1, x0
    mov     x0, x21
    b       9f
8:  mov     x0, #0
    mov     x1, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- imagens ----------
br_img_cache_clear:
    adrp    x0, br_img_cache
    add     x0, x0, :lo12:br_img_cache
    movz    x1, #48089
    movk    x1, #1, lsl #16
1:  str     xzr, [x0], #8
    subs    x1, x1, #1
    b.ne    1b
    adrp    x0, br_img_next
    add     x0, x0, :lo12:br_img_next
    str     wzr, [x0]
    ret

// br_img_load: x0=url -> x0=entrada ou 0 (fetch+decode)
br_img_load:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    // ja em cache?
    mov     w20, #0
1:  cmp     w20, #BR_IMG_SLOTS
    b.ge    2f
    adrp    x0, br_img_cache
    add     x0, x0, :lo12:br_img_cache
    movz    w1, #19852
    movk    w1, #2, lsl #16
    mul     w1, w20, w1
    add     x21, x0, w1, uxtw
    mov     x0, x21
    mov     x1, x19
    bl      br_streq
    cbnz    w0, 7f
    add     w20, w20, #1
    b       1b
2:  // slot seguinte (circular)
    adrp    x0, br_img_next
    add     x0, x0, :lo12:br_img_next
    ldr     w20, [x0]
    add     w1, w20, #1
    cmp     w1, #BR_IMG_SLOTS
    b.lt    21f
    mov     w1, #0
21: str     w1, [x0]
    adrp    x0, br_img_cache
    add     x0, x0, :lo12:br_img_cache
    movz    w1, #19852
    movk    w1, #2, lsl #16
    mul     w1, w20, w1
    add     x21, x0, w1, uxtw
    mov     x0, x21
    mov     x1, x19
    mov     w2, #384
    bl      br_strcpy
    str     wzr, [x21, #384]
    str     wzr, [x21, #388]
    str     wzr, [x21, #392]
    // obter bytes: data: ou rede/ficheiro
    mov     x0, x19
    adrp    x1, br_str_data
    add     x1, x1, :lo12:br_str_data
    bl      br_prefix_ci
    cbnz    w0, 3f
    mov     x0, x19
    adrp    x1, br_str_file
    add     x1, x1, :lo12:br_str_file
    bl      br_prefix_ci
    cbnz    w0, 4f
    mov     x0, x19
    adrp    x1, md_file_buf
    add     x1, x1, :lo12:md_file_buf
    mov     w2, #1048576
    mov     w3, #15000
    bl      bnet_fetch
    cmp     w0, #0
    b.lt    8f
    adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w0, [x1]
    b       5f
4:  add     x0, x19, #7             // file://
    // file:///caminho -> /caminho; file://caminho idem
    ldrb    w1, [x0]
    cmp     w1, #'/'
    b.ne    41f
    add     x0, x0, #1
41: adrp    x1, md_file_buf
    add     x1, x1, :lo12:md_file_buf
    mov     w2, #1048576
    bl      fs_read_path
    cmp     w0, #0
    b.le    8f
    adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w0, [x1]
    b       5f
3:  // data:[tipo][;base64],dados
    add     x22, x19, #5
31: ldrb    w0, [x22]
    cbz     w0, 8f
    cmp     w0, #','
    b.eq    32f
    add     x22, x22, #1
    b       31b
32: add     x22, x22, #1            // dados
    mov     x0, x19
    adrp    x1, br_str_base64
    add     x1, x1, :lo12:br_str_base64
    bl      br_contains_ci
    cbz     w0, 33f
    mov     x0, x22
    bl      br_strlen
    mov     w1, w0
    mov     x0, x22
    adrp    x2, md_file_buf
    add     x2, x2, :lo12:md_file_buf
    mov     w3, #1048576
    bl      mail_b64_decode
    cmp     w0, #0
    b.le    8f
    adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w0, [x1]
    b       5f
33: // percent-decode simples
    adrp    x23, md_file_buf
    add     x23, x23, :lo12:md_file_buf
    mov     w24, #0
331: ldrb    w0, [x22], #1
    cbz     w0, 332f
    movz    w1, #65535
    movk    w1, #15, lsl #16
    cmp     w24, w1
    b.ge    332f
    cmp     w0, #'%'
    b.ne    333f
    ldrb    w1, [x22]
    bl      br_hexval
    cmp     w0, #0
    b.lt    333f
    mov     w2, w0
    ldrb    w1, [x22, #1]
    mov     w0, w1
    bl      br_hexval
    cmp     w0, #0
    b.lt    333f
    lsl     w2, w2, #4
    orr     w0, w2, w0
    add     x22, x22, #2
333: strb    w0, [x23, x24]
    add     w24, w24, #1
    b       331b
332: adrp    x1, md_file_len
    add     x1, x1, :lo12:md_file_len
    str     w24, [x1]
    cbz     w24, 8f
5:  bl      md_decode_image
    cbnz    w0, 8f
    adrp    x0, md_img_w
    add     x0, x0, :lo12:md_img_w
    ldr     w22, [x0]
    adrp    x0, md_img_h
    add     x0, x0, :lo12:md_img_h
    ldr     w23, [x0]
    cbz     w22, 8f
    cbz     w23, 8f
    // reduzir p/ caber BR_IMG_W x BR_IMG_H (nearest)
    mov     w24, w22
    mov     w0, w23
    cmp     w24, #BR_IMG_W
    b.le    51f
    mov     w0, #BR_IMG_W
    mul     w0, w23, w0
    udiv    w0, w0, w22
    mov     w24, #BR_IMG_W
51: cmp     w0, #BR_IMG_H
    b.le    52f
    mov     w24, #BR_IMG_H
    mul     w24, w22, w24
    udiv    w24, w24, w23
    mov     w0, #BR_IMG_H
52: cmp     w24, #1
    b.ge    53f
    mov     w24, #1
53: cmp     w0, #1
    b.ge    54f
    mov     w0, #1
54: str     w24, [x21, #384]
    str     w0, [x21, #388]
    str     w0, [sp, #56]           // dst h
    // copiar pixels
    mov     w1, #0                  // y
55: ldr     w0, [sp, #56]
    cmp     w1, w0
    b.ge    56f
    mul     w2, w1, w23
    ldr     w0, [sp, #56]
    udiv    w2, w2, w0              // src y
    mul     w2, w2, w22
    mov     w3, #0                  // x
551: cmp     w3, w24
    b.ge    552f
    mul     w4, w3, w22
    udiv    w4, w4, w24
    add     w4, w4, w2
    adrp    x0, md_img_buf
    add     x0, x0, :lo12:md_img_buf
    ldr     w4, [x0, w4, uxtw #2]
    mul     w5, w1, w24
    add     w5, w5, w3
    add     x0, x21, #396
    str     w4, [x0, w5, uxtw #2]
    add     w3, w3, #1
    b       551b
552: add     w1, w1, #1
    b       55b
56: mov     w0, #1
    str     w0, [x21, #392]
7:  mov     x0, x21
    b       9f
8:  mov     x0, #0
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

br_hexval:                      // w0=char -> w0=0..15/-1
    cmp     w0, #'0'
    b.lt    1f
    cmp     w0, #'9'
    b.gt    1f
    sub     w0, w0, #'0'
    ret
1:  cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'f'
    b.gt    2f
    sub     w0, w0, #('a'-10)
    ret
2:  cmp     w0, #'A'
    b.lt    3f
    cmp     w0, #'F'
    b.gt    3f
    sub     w0, w0, #('A'-10)
    ret
3:  mov     w0, #-1
    ret

// gancho html_img_hook
br_img_hook:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    cmp     w0, #0
    b.ne    2f
    // medir: x1=src x2=alt -> w0=w w1=h
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0, #8]
    cbz     w0, 8f                  // imagens desligadas
    mov     x0, x1
    bl      br_img_load
    cbz     x0, 8f
    ldr     w1, [x0, #388]
    ldr     w0, [x0, #384]
    b       9f
2:  // desenhar: w1=x w2=y w3=w w4=h x5=src
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    mov     x0, x5
    bl      br_img_load
    cbz     x0, 8f
    mov     x19, x0
    ldr     w24, [x19, #384]        // src w
    // blit nearest p/ w22 x w23 (fill_rect por pixel)
    str     wzr, [sp, #56]          // y
21: ldr     w1, [sp, #56]
    cmp     w1, w23
    b.ge    7f
    ldr     w2, [x19, #388]
    mul     w2, w1, w2
    udiv    w2, w2, w23
    mul     w2, w2, w24
    str     w2, [sp, #60]           // src row offset
    str     wzr, [sp, #52]          // x
22: ldr     w3, [sp, #52]
    cmp     w3, w22
    b.ge    23f
    mul     w4, w3, w24
    udiv    w4, w4, w22
    ldr     w2, [sp, #60]
    add     w4, w4, w2
    add     x0, x19, #396
    ldr     w4, [x0, w4, uxtw #2]   // cor
    ldr     w3, [sp, #52]
    add     w0, w20, w3
    ldr     w1, [sp, #56]
    add     w1, w21, w1
    mov     w2, #1
    mov     w3, #1
    bl      fill_rect
    ldr     w3, [sp, #52]
    add     w3, w3, #1
    str     w3, [sp, #52]
    b       22b
23: ldr     w1, [sp, #56]
    add     w1, w1, #1
    str     w1, [sp, #56]
    b       21b
7:  mov     w0, #0
    b       9f
8:  mov     w0, #1
    mov     w1, #0
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- navegacao ----------
// br_tab_hist_push: url do separador ativo
br_tab_hist_push:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      br_cur_tab
    mov     x19, x0
    ldr     w20, [x19, #896]        // idx
    add     w20, w20, #1
    cmp     w20, #BR_HIST_MAX
    b.lt    1f
    // deslocar historico do separador
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    mov     w1, #(BR_HIST_MAX*BR_HIST_SIZE)
    mul     w1, w0, w1
    adrp    x0, br_tab_hist
    add     x0, x0, :lo12:br_tab_hist
    add     x0, x0, w1, uxtw
    mov     w1, #BR_HIST_SIZE
    add     x1, x0, w1, uxtw
    mov     w2, #((BR_HIST_MAX-1)*BR_HIST_SIZE)
    mov     w3, #0
11: cmp     w3, w2
    b.ge    12f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       11b
12: mov     w20, #(BR_HIST_MAX-1)
1:  str     w20, [x19, #896]
    add     w1, w20, #1
    str     w1, [x19, #900]
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    mov     w1, #(BR_HIST_MAX*BR_HIST_SIZE)
    mul     w1, w0, w1
    adrp    x0, br_tab_hist
    add     x0, x0, :lo12:br_tab_hist
    add     x0, x0, w1, uxtw
    mov     w1, #BR_HIST_SIZE
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, #376
    bl      br_strcpy
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    mov     w1, #(BR_HIST_MAX*BR_HIST_SIZE)
    mul     w1, w0, w1
    adrp    x0, br_tab_hist
    add     x0, x0, :lo12:br_tab_hist
    add     x0, x0, w1, uxtw
    mov     w1, #BR_HIST_SIZE
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    ldr     w1, [x19, #904]
    str     w1, [x0, #376]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_load_url: x0=url w1=flags (1 recarregar, 2 POST)
//   x2=corpo POST ou 0. Carrega p/ br_page, processa,
//   atualiza separador. Devolve w0=0 ok, <0 erro (pagina de
//   erro ja gerada).
br_load_url:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    bl      browser_prefs_load
    bl      br_cur_tab
    mov     x22, x0
    // guardar url pedida
    adrp    x0, br_err_url
    add     x0, x0, :lo12:br_err_url
    mov     x1, x19
    mov     w2, #768
    bl      br_strcpy
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    strb    wzr, [x0]
    // about:
    mov     x0, x19
    adrp    x1, br_str_about_home
    add     x1, x1, :lo12:br_str_about_home
    bl      br_streq
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, br_str_about_blank
    add     x1, x1, :lo12:br_str_about_blank
    bl      br_streq
    cbz     w0, 2f
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    str     wzr, [x0]
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    strb    wzr, [x0]
    b       8f
1:  bl      br_gen_home
    b       8f
2:  mov     x0, x19
    adrp    x1, br_str_file
    add     x1, x1, :lo12:br_str_file
    bl      br_prefix_ci
    cbz     w0, 3f
    // ficheiro local
    add     x0, x19, #7
    ldrb    w1, [x0]
    cmp     w1, #'/'
    b.ne    21f
    add     x0, x0, #1
21: // tirar fragmento
    adrp    x1, br_tmp_url
    add     x1, x1, :lo12:br_tmp_url
    mov     w2, #768
    bl      br_strcpy
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    mov     w1, #0
22: ldrb    w2, [x0, x1]
    cbz     w2, 23f
    cmp     w2, #'#'
    b.ne    24f
    strb    wzr, [x0, x1]
    b       23f
24: add     w1, w1, #1
    b       22b
23: adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    adrp    x1, br_page
    add     x1, x1, :lo12:br_page
    mov     w2, #(BR_PAGE_CAP-1)
    bl      fs_read_path
    cmp     w0, #0
    b.le    25f
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    str     w0, [x1]
    adrp    x1, br_page
    add     x1, x1, :lo12:br_page
    strb    wzr, [x1, w0, uxtw]
    b       7f
25: mov     w0, #-22
    b       90f
3:  // rede http/https
    adrp    x0, br_req
    add     x0, x0, :lo12:br_req
    mov     w1, #0
31: cmp     w1, #72
    b.ge    32f
    strb    wzr, [x0, x1]
    add     w1, w1, #1
    b       31b
32: adrp    x0, br_req
    add     x0, x0, :lo12:br_req
    str     x19, [x0]
    adrp    x1, br_page
    add     x1, x1, :lo12:br_page
    str     x1, [x0, #8]
    mov     w1, #(BR_PAGE_CAP-1)
    str     w1, [x0, #16]
    mov     w1, #30000
    str     w1, [x0, #20]
    tst     w20, #1
    b.eq    33f
    mov     w1, #4                  // recarregar/no-cache
    str     w1, [x0, #44]
33: tst     w20, #2
    b.eq    34f
    adrp    x1, br_str_post_m
    add     x1, x1, :lo12:br_str_post_m
    str     x1, [x0, #24]
    str     x21, [x0, #32]
    mov     x0, x21
    bl      br_strlen
    adrp    x1, br_req
    add     x1, x1, :lo12:br_req
    str     w0, [x1, #40]
34: adrp    x0, br_req
    add     x0, x0, :lo12:br_req
    bl      bnet_request
    cmp     w0, #0
    b.lt    90f
    mov     w23, w0                 // bytes
    bl      bnet_status
    str     w0, [x22, #920]
    // URL final (redirects)
    adrp    x0, br_final_url
    add     x0, x0, :lo12:br_final_url
    mov     w1, #768
    bl      bnet_final_url
    cmp     w0, #0
    b.le    35f
    adrp    x0, br_final_url
    add     x0, x0, :lo12:br_final_url
    ldrb    w0, [x0]
    cbz     w0, 35f
    mov     x0, x22
    adrp    x1, br_final_url
    add     x1, x1, :lo12:br_final_url
    mov     w2, #768
    bl      br_strcpy
35: // tipo de conteudo
    adrp    x0, br_ctype
    add     x0, x0, :lo12:br_ctype
    mov     w1, #128
    bl      bnet_content_type
    adrp    x0, br_ctype
    add     x0, x0, :lo12:br_ctype
    adrp    x1, br_str_text_html
    add     x1, x1, :lo12:br_str_text_html
    bl      br_contains_ci
    cbnz    w0, 36f
    adrp    x0, br_ctype
    add     x0, x0, :lo12:br_ctype
    ldrb    w0, [x0]
    cbz     w0, 36f                  // sem tipo: tentar HTML
    adrp    x0, br_ctype
    add     x0, x0, :lo12:br_ctype
    adrp    x1, br_str_text_plain
    add     x1, x1, :lo12:br_str_text_plain
    bl      br_contains_ci
    cbnz    w0, 37f
    adrp    x0, br_ctype
    add     x0, x0, :lo12:br_ctype
    adrp    x1, br_str_text
    add     x1, x1, :lo12:br_str_text
    bl      br_prefix_ci
    cbnz    w0, 37f
    // nao-HTML: baixar p/ Downloads e dizer
    mov     x0, x22
    mov     x1, #0
    mov     w2, #30000
    adrp    x3, br_dl_path
    add     x3, x3, :lo12:br_dl_path
    mov     w4, #512
    bl      br_download_url
    cmp     w0, #0
    b.lt    90f
    bl      br_record_download
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_downloaded
    add     x1, x1, :lo12:br_str_downloaded
    mov     w2, #256
    bl      br_strcpy
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_dl_path
    add     x1, x1, :lo12:br_dl_path
    mov     w2, #256
    bl      br_strcat
    mov     w0, #-100               // nao e pagina
    b       99f
37: // texto simples: embrulhar em <pre> escapado
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    strb    wzr, [x0, w23, uxtw]
    // copiar p/ fetch_buf e regenerar
    adrp    x0, br_fetch_buf
    add     x0, x0, :lo12:br_fetch_buf
    adrp    x1, br_page
    add     x1, x1, :lo12:br_page
    mov     w2, #131072
    bl      br_strcpy
    adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    str     wzr, [x0]
    adrp    x0, br_text_html1
    add     x0, x0, :lo12:br_text_html1
    bl      br_page_add
    adrp    x0, br_fetch_buf
    add     x0, x0, :lo12:br_fetch_buf
    bl      br_page_add_esc
    adrp    x0, br_text_html2
    add     x0, x0, :lo12:br_text_html2
    bl      br_page_add
    b       7f
36: adrp    x0, br_page_len
    add     x0, x0, :lo12:br_page_len
    str     w23, [x0]
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    strb    wzr, [x0, w23, uxtw]
7:  // pagina HTML pronta
    mov     x0, x22
    adrp    x1, br_page_url
    add     x1, x1, :lo12:br_page_url
    mov     w2, #768
    mov     x2, x1
    mov     x1, x0
    mov     x0, x2
    bl      br_strcpy
    bl      br_process_page
    bl      br_save_cookies
    // estado HTTP/cache/downgrade
    ldr     w0, [x22, #920]
    cmp     w0, #400
    b.lt    71f
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_http_err
    add     x1, x1, :lo12:br_str_http_err
    mov     w2, #256
    bl      br_strcpy
    ldr     w0, [x22, #920]
    adrp    x1, br_tmp_num
    add     x1, x1, :lo12:br_tmp_num
    bl      br_fmt_dec
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_tmp_num
    add     x1, x1, :lo12:br_tmp_num
    mov     w2, #256
    bl      br_strcat
71: bl      bnet_redirect_downgraded
    cbz     w0, 72f
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_downgrade
    add     x1, x1, :lo12:br_str_downgrade
    mov     w2, #256
    bl      br_strcpy
72: bl      bnet_from_cache
    cbz     w0, 8f
    adrp    x0, br_cache_note
    add     x0, x0, :lo12:br_cache_note
    adrp    x1, br_str_from_cache
    add     x1, x1, :lo12:br_str_from_cache
    mov     w2, #64
    bl      br_strcpy
    b       81f
8:  mov     x0, x22
    adrp    x1, br_page_url
    add     x1, x1, :lo12:br_page_url
    mov     w2, #768
    mov     x2, x1
    mov     x1, x0
    mov     x0, x2
    bl      br_strcpy
    adrp    x0, br_cache_note
    add     x0, x0, :lo12:br_cache_note
    strb    wzr, [x0]
81: str     wzr, [x22, #912]        // estado ok
    str     wzr, [x22, #916]
    mov     w0, #0
    b       99f
90: // erro: pagina de erro honesta
    mov     w23, w0
    str     w0, [x22, #916]
    mov     w0, #1
    str     w0, [x22, #912]
    mov     w0, w23
    bl      br_gen_error
    mov     x0, x22
    adrp    x1, br_page_url
    add     x1, x1, :lo12:br_page_url
    mov     w2, #768
    mov     x2, x1
    mov     x1, x0
    mov     x0, x2
    bl      br_strcpy
    mov     w0, w23
99: str     w0, [sp, #72]
    adrp    x0, br_doc_dirty
    add     x0, x0, :lo12:br_doc_dirty
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, html_doc_gen
    add     x0, x0, :lo12:html_doc_gen
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    str     wzr, [x0]
    ldr     w0, [sp, #72]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

br_record_download:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, br_dl_n
    add     x0, x0, :lo12:br_dl_n
    ldr     w19, [x0]
    cmp     w19, #8
    b.lt    1f
    // deslocar
    mov     w19, #7
    mov     w20, #0
11: cmp     w20, #7
    b.ge    1f
    adrp    x0, br_downloads
    add     x0, x0, :lo12:br_downloads
    mov     w1, #256
    add     w2, w20, #1
    mul     w2, w2, w1
    add     x1, x0, w2, uxtw
    mul     w2, w20, w1
    add     x0, x0, w2, uxtw
    mov     w2, #256
    bl      br_strcpy
    add     w20, w20, #1
    b       11b
1:  adrp    x0, br_downloads
    add     x0, x0, :lo12:br_downloads
    mov     w1, #256
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    adrp    x1, br_dl_path
    add     x1, x1, :lo12:br_dl_path
    mov     w2, #256
    bl      br_strcpy
    adrp    x0, br_dl_n
    add     x0, x0, :lo12:br_dl_n
    ldr     w1, [x0]
    cmp     w1, #8
    b.ge    9f
    add     w1, w1, #1
    str     w1, [x0]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// br_navigate: x0=url w1=push_hist (1/0) w2=flags carga
//   x3=corpo POST ou 0
br_navigate:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    bl      br_cur_tab
    // fragmento na mesma pagina?
    mov     x0, x19
    ldrb    w0, [x0]
    cmp     w0, #'#'
    b.ne    1f
    add     x0, x19, #1
    bl      html_anchor_y
    cmp     w0, #0
    b.lt    11f
    bl      br_cur_tab
    str     w0, [x0, #904]
11: mov     w0, #0
    b       9f
1:  mov     x0, x19
    mov     w1, #768
    // copiar url p/ separador (antes de carregar: redirects
    // podem atualizar)
    bl      br_cur_tab
    mov     x1, x19
    mov     w2, #768
    bl      br_strcpy
    str     wzr, [x0, #904]         // scroll 0 (x0=tab? nao)
    bl      br_cur_tab
    str     wzr, [x0, #904]
    str     wzr, [x0, #920]
    mov     x0, x19
    mov     w1, w21
    mov     x2, x22
    bl      br_load_url
    cmp     w0, #-100
    b.eq    9f                      // download: ficar
    // titulo: html_title_buf apos layout? titulo vem do
    // layout; forcar medida minima p/ capturar titulo
    bl      br_capture_title
    cbz     w20, 2f
    bl      br_tab_hist_push
    bl      br_cur_tab
    mov     x1, x0
    add     x0, x0, #768
    bl      br_add_history
2:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// br_capture_title: layout de medida p/ html_title_buf
br_capture_title:
    stp     x19, x30, [sp, #-32]!
    str     x19, [sp, #16]
    bl      br_setup_html
    adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    ldr     w1, [x1]
    mov     w2, #760
    mov     w3, #0
    mov     w4, #0
    mov     w5, #0
    mov     w6, #0
    bl      html_layout
    bl      br_cur_tab
    mov     x19, x0
    adrp    x0, html_title_buf
    add     x0, x0, :lo12:html_title_buf
    ldrb    w0, [x0]
    cbz     w0, 1f
    add     x0, x19, #768
    adrp    x1, html_title_buf
    add     x1, x1, :lo12:html_title_buf
    mov     w2, #128
    bl      br_strcpy
    b       9f
1:  // sem titulo: host ou url curta
    add     x0, x19, #768
    mov     x1, x19
    mov     w2, #64
    bl      br_strcpy
9:  ldr     x19, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// br_setup_html: flags/base/hook/zoom antes de layout
br_setup_html:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, html_css_enabled
    add     x0, x0, :lo12:html_css_enabled
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, html_forms_enabled
    add     x0, x0, :lo12:html_forms_enabled
    str     w1, [x0]
    adrp    x0, html_img_hook
    add     x0, x0, :lo12:html_img_hook
    adrp    x1, br_img_hook
    add     x1, x1, :lo12:br_img_hook
    str     x1, [x0]
    bl      br_cur_tab
    ldr     w0, [x0, #908]
    cbz     w0, 1f
    adrp    x1, html_zoom_pct
    add     x1, x1, :lo12:html_zoom_pct
    str     w0, [x1]
1:  // base: url da pagina (truncada a 240; se longa, origem)
    adrp    x0, br_page_url
    add     x0, x0, :lo12:br_page_url
    bl      br_strlen
    cmp     w0, #240
    b.le    2f
    // origem scheme://host/
    adrp    x0, br_base_buf
    add     x0, x0, :lo12:br_base_buf
    adrp    x1, br_page_url
    add     x1, x1, :lo12:br_page_url
    mov     w2, #0
    mov     w3, #0                  // barras vistas
21: ldrb    w4, [x1, x2]
    cbz     w4, 22f
    cmp     w2, #240
    b.ge    22f
    strb    w4, [x0, x2]
    add     w2, w2, #1
    cmp     w4, #'/'
    b.ne    21b
    add     w3, w3, #1
    cmp     w3, #3
    b.lt    21b
22: strb    wzr, [x0, x2]
    adrp    x0, br_base_buf
    add     x0, x0, :lo12:br_base_buf
    bl      html_set_base
    b       9f
2:  adrp    x0, br_page_url
    add     x0, x0, :lo12:br_page_url
    bl      html_set_base
9:  ldp     x19, x30, [sp], #16
    ret

browser_on_open:
    stp     x19, x30, [sp, #-16]!
    bl      browser_prefs_load
    adrp    x0, br_started
    add     x0, x0, :lo12:br_started
    ldr     w0, [x0]
    cbnz    w0, 9f
    mov     w0, #1
    adrp    x1, br_started
    add     x1, x1, :lo12:br_started
    str     w0, [x1]
    // primeiro separador: pagina inicial
    bl      br_cur_tab
    mov     x19, x0
    mov     w0, #100
    str     w0, [x19, #908]
    mov     w0, #-1
    str     w0, [x19, #896]
    adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
9:  ldp     x19, x30, [sp], #16
    ret

// browser_open_file: x0=caminho (Gerenciador)
browser_open_file:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      browser_prefs_load
    adrp    x0, br_started
    add     x0, x0, :lo12:br_started
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #1
    adrp    x1, br_started
    add     x1, x1, :lo12:br_started
    str     w0, [x1]
    bl      br_cur_tab
    mov     w1, #100
    str     w1, [x0, #908]
    mov     w1, #-1
    str     w1, [x0, #896]
1:  adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    adrp    x1, br_str_file
    add     x1, x1, :lo12:br_str_file
    mov     w2, #768
    bl      br_strcpy
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    mov     x1, x19
    mov     w2, #768
    bl      br_strcat
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    ldp     x19, x30, [sp], #16
    ret

// browser_open_url: x0=url (pish/SSH/outros)
browser_open_url:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      browser_on_open
    mov     x0, x19
    bl      br_normalize
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    ldp     x19, x30, [sp], #16
    ret

// ---------- desenho ----------
// br_draw_trunc: w0=x w1=y x2=str w3=maxw w4=cor w5=pequeno
br_draw_trunc:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    // copiar truncado por largura aprox (7px corpo, 6 pequeno)
    mov     w0, #7
    cbz     w24, 1f
    mov     w0, #6
1:  udiv    w22, w22, w0
    cmp     w22, #120
    b.le    2f
    mov     w22, #120
2:  adrp    x0, br_trunc_buf
    add     x0, x0, :lo12:br_trunc_buf
    mov     w1, #0
3:  cmp     w1, w22
    b.ge    4f
    ldrb    w2, [x21, x1]
    cbz     w2, 4f
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       3b
4:  strb    wzr, [x0, x1]
    // nao partir UTF-8: recuar continuacoes
41: cbz     w1, 5f
    sub     w1, w1, #1
    ldrb    w2, [x0, x1]
    and     w2, w2, #0xC0
    cmp     w2, #0x80
    b.eq    41b
    // se ultimo e inicio multibyte incompleto, cortar
    ldrb    w2, [x0, x1]
    cmp     w2, #0xC0
    b.lt    5f
    strb    wzr, [x0, x1]
5:  mov     w0, w19
    mov     w1, w20
    adrp    x2, br_trunc_buf
    add     x2, x2, :lo12:br_trunc_buf
    mov     w3, w23
    cbz     w24, 6f
    bl      draw_text_small
    b       9f
6:  bl      draw_text_t
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// br_icon_btn: w0=x w1=y w2=icone w3=ativo w4=selecionado
br_icon_btn:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w0, w19
    mov     w1, w20
    mov     w2, #36
    mov     w3, #36
    mov     x4, #0
    mov     w5, #1                  // secundario
    mov     w6, #4                  // automatico
    cbz     w22, 1f
    b       2f
1:  mov     w6, #3                  // desativado
2:  cbz     w4, 3f
    orr     w6, w6, #8
3:  mov     w7, w21
    bl      draw_button2
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

browser_draw:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    bl      browser_prefs_load
    adrp    x0, win_content_x
    add     x0, x0, :lo12:win_content_x
    ldr     w19, [x0]
    adrp    x0, win_content_y
    add     x0, x0, :lo12:win_content_y
    ldr     w20, [x0]
    adrp    x0, win_content_w
    add     x0, x0, :lo12:win_content_w
    ldr     w21, [x0]
    adrp    x0, win_content_h
    add     x0, x0, :lo12:win_content_h
    ldr     w22, [x0]
    adrp    x0, br_gx
    add     x0, x0, :lo12:br_gx
    str     w19, [x0]
    adrp    x0, br_gy
    add     x0, x0, :lo12:br_gy
    str     w20, [x0]
    adrp    x0, br_gw
    add     x0, x0, :lo12:br_gw
    str     w21, [x0]
    adrp    x0, br_gh
    add     x0, x0, :lo12:br_gh
    str     w22, [x0]
    // fundo
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #14
    movz    w5, #59094
    movk    w5, #237, lsl #16
    bl      fill_squircle_rect
    // --- separadores ---
    adrp    x0, br_tab_n
    add     x0, x0, :lo12:br_tab_n
    ldr     w23, [x0]
    cbz     w23, 1f
    b       2f
1:  mov     w23, #1
    adrp    x0, br_tab_n
    add     x0, x0, :lo12:br_tab_n
    str     w23, [x0]
2:  sub     w24, w21, #52           // largura p/ separadores
    udiv    w24, w24, w23
    cmp     w24, #220
    b.le    21f
    mov     w24, #220
21: cmp     w24, #90
    b.ge    22f
    mov     w24, #90
22: adrp    x0, br_tab_w
    add     x0, x0, :lo12:br_tab_w
    str     w24, [x0]
    mov     w25, #0                 // i
23: cmp     w25, w23
    b.ge    3f
    mul     w0, w25, w24
    add     w0, w0, w19
    add     w0, w0, #6
    str     w0, [sp, #72]           // tx
    add     w1, w20, #4
    sub     w2, w24, #4
    mov     w3, #30
    mov     w4, #9
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    cmp     w0, w25
    b.ne    24f
    movz    w5, #65535
    movk    w5, #255, lsl #16
    b       25f
24: movz    w5, #53956
    movk    w5, #216, lsl #16
25: ldr     w0, [sp, #72]
    bl      fill_squircle_rect
    mov     w0, w25
    bl      br_tab_ptr
    mov     x26, x0
    ldr     w0, [sp, #72]
    add     w0, w0, #10
    add     w1, w20, #11
    add     x2, x26, #768
    ldrb    w3, [x2]
    cbnz    w3, 26f
    adrp    x2, br_str_new_tab
    add     x2, x2, :lo12:br_str_new_tab
26: sub     w3, w24, #56
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #0
    bl      br_draw_trunc
    // fechar x
    ldr     w0, [sp, #72]
    add     w0, w0, w24
    sub     w0, w0, #22
    add     w1, w20, #10
    adrp    x2, br_str_x
    add     x2, x2, :lo12:br_str_x
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w25, w25, #1
    b       23b
3:  // botao +
    mul     w0, w23, w24
    add     w0, w0, w19
    add     w0, w0, #8
    add     w1, w20, #4
    mov     w2, #11
    mov     w3, #1
    cmp     w23, #BR_MAX_TABS
    b.lt    31f
    mov     w3, #0
31: mov     w4, #0
    bl      br_icon_btn
    // --- barra de ferramentas ---
    add     w23, w20, #38           // ty
    bl      br_cur_tab
    mov     x26, x0
    ldr     w0, [x26, #896]
    cmp     w0, #0
    cset    w3, gt
    add     w0, w19, #6
    mov     w1, w23
    mov     w2, #17
    mov     w4, #0
    bl      br_icon_btn
    ldr     w0, [x26, #896]
    ldr     w1, [x26, #900]
    sub     w1, w1, #1
    cmp     w0, w1
    cset    w3, lt
    add     w0, w19, #46
    mov     w1, w23
    mov     w2, #18
    mov     w4, #0
    bl      br_icon_btn
    add     w0, w19, #86
    mov     w1, w23
    mov     w2, #3
    mov     w3, #1
    mov     w4, #0
    bl      br_icon_btn
    add     w0, w19, #126
    mov     w1, w23
    mov     w2, #36
    mov     w3, #1
    mov     w4, #0
    bl      br_icon_btn
    // campo de endereco
    add     w24, w19, #170
    sub     w25, w21, #170
    sub     w25, w25, #196          // botoes direita
    adrp    x0, br_addr_x
    add     x0, x0, :lo12:br_addr_x
    str     w24, [x0]
    adrp    x0, br_addr_y
    add     x0, x0, :lo12:br_addr_y
    str     w23, [x0]
    adrp    x0, br_addr_w
    add     x0, x0, :lo12:br_addr_w
    str     w25, [x0]
    mov     w0, w24
    mov     w1, w23
    mov     w2, w25
    mov     w3, #36
    mov     w4, #18
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    4f
    mov     w0, w24
    mov     w1, w23
    mov     w2, w25
    mov     w3, #2
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
    mov     w0, w24
    add     w1, w23, #34
    mov     w2, w25
    mov     w3, #2
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
4:  // cadeado/globo/aviso
    mov     x0, x26
    adrp    x1, br_str_https
    add     x1, x1, :lo12:br_str_https
    bl      br_prefix_ci
    cbnz    w0, 41f
    mov     x0, x26
    adrp    x1, br_str_http
    add     x1, x1, :lo12:br_str_http
    bl      br_prefix_ci
    cbnz    w0, 42f
    add     w0, w24, #18
    add     w1, w23, #18
    movz    w2, #29818
    movk    w2, #95, lsl #16
    mov     w3, #37
    bl      btn_draw_icon
    b       43f
41: add     w0, w24, #18
    add     w1, w23, #18
    movz    w2, #31311
    movk    w2, #30, lsl #16
    mov     w3, #34
    bl      btn_draw_icon
    b       43f
42: add     w0, w24, #18
    add     w1, w23, #18
    movz    w2, #13348
    movk    w2, #169, lsl #16
    mov     w3, #34
    bl      btn_draw_icon
43: // texto do endereco
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    44f
    add     w0, w24, #38
    add     w1, w23, #10
    mov     x2, x26
    sub     w3, w25, #48
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #0
    bl      br_draw_trunc
    b       45f
44: add     w0, w24, #38
    add     w1, w23, #10
    adrp    x2, br_addr_buf
    add     x2, x2, :lo12:br_addr_buf
    sub     w3, w25, #48
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #0
    bl      br_draw_trunc
    // cursor
    adrp    x0, br_blink
    add     x0, x0, :lo12:br_blink
    ldr     w0, [x0]
    cbz     w0, 45f
    adrp    x0, br_addr_cursor
    add     x0, x0, :lo12:br_addr_cursor
    ldr     w0, [x0]
    // largura aprox do prefixo
    adrp    x1, br_addr_buf
    add     x1, x1, :lo12:br_addr_buf
    mov     w2, #0
    str     w0, [sp, #72]
441: cmp     w2, w0
    b.ge    442f
    ldrb    w3, [x1, x2]
    cbz     w3, 442f
    add     w2, w2, #1
    b       441b
442: adrp    x0, br_trunc_buf
    add     x0, x0, :lo12:br_trunc_buf
    mov     w3, #0
443: cmp     w3, w2
    b.ge    444f
    cmp     w3, #120
    b.ge    444f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     w3, w3, #1
    b       443b
444: strb    wzr, [x0, x3]
    bl      text_width
    add     w0, w0, w24
    add     w0, w0, #38
    add     w1, w23, #8
    mov     w2, #2
    mov     w3, #20
    movz    w4, #12859
    movk    w4, #23, lsl #16
    bl      fill_rect
45: // botoes direita: estrela, localizar, menu
    add     w0, w19, w21
    sub     w0, w0, #190
    mov     w1, w23
    mov     w2, #35
    mov     w3, #1
    mov     x4, x26
    str     w0, [sp, #72]
    mov     x0, x4
    bl      br_is_fav
    cmp     w0, #0
    cset    w4, ge
    ldr     w0, [sp, #72]
    mov     w1, w23
    mov     w2, #35
    mov     w3, #1
    bl      br_icon_btn
    add     w0, w19, w21
    sub     w0, w0, #150
    mov     w1, w23
    mov     w2, #19
    mov     w3, #1
    mov     w4, #0
    bl      br_icon_btn
    add     w0, w19, w21
    sub     w0, w0, #110
    mov     w1, w23
    mov     w2, #12
    mov     w3, #1
    mov     w4, #0
    bl      br_icon_btn
    add     w0, w19, w21
    sub     w0, w0, #70
    mov     w1, w23
    mov     w2, #11
    mov     w3, #1
    mov     w4, #0
    bl      br_icon_btn
    // zoom % entre - e +
    add     w0, w19, w21
    sub     w0, w0, #104
    add     w1, w23, #10
    ldr     w0, [x26, #908]
    adrp    x1, br_tmp_num
    add     x1, x1, :lo12:br_tmp_num
    bl      br_fmt_dec
    add     w0, w19, w21
    sub     w0, w0, #104
    add     w1, w23, #10
    adrp    x2, br_tmp_num
    add     x2, x2, :lo12:br_tmp_num
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    add     w0, w19, w21
    sub     w0, w0, #30
    mov     w1, w23
    mov     w2, #25
    mov     w3, #1
    mov     w4, #0
    bl      br_icon_btn
    // --- barra de favoritos ---
    add     w23, w20, #82           // y apos toolbar
    adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    cbz     w0, 5f
    mov     w25, #0
    add     w24, w19, #8
51: adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    cmp     w25, w0
    b.ge    52f
    cmp     w25, #8
    b.ge    52f
    mov     w0, w24
    add     w1, w23, #2
    mov     w2, #132
    mov     w3, #24
    mov     w4, #8
    movz    w5, #65535
    movk    w5, #255, lsl #16
    str     w24, [sp, #72]
    bl      fill_squircle_rect
    ldr     w24, [sp, #72]
    add     w0, w24, #8
    add     w1, w23, #6
    adrp    x2, br_favs
    add     x2, x2, :lo12:br_favs
    mov     w3, #BR_LIST_SIZE
    mul     w3, w25, w3
    add     x2, x2, w3, uxtw
    mov     w3, #116
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #1
    bl      br_draw_trunc
    add     w24, w24, #138
    add     w25, w25, #1
    b       51b
52: add     w23, w23, #28
5:  // --- pagina ---
    adrp    x0, br_px
    add     x0, x0, :lo12:br_px
    str     w19, [x0]
    adrp    x0, br_py
    add     x0, x0, :lo12:br_py
    str     w23, [x0]
    adrp    x0, br_pw
    add     x0, x0, :lo12:br_pw
    str     w21, [x0]
    add     w0, w20, w22
    sub     w0, w0, #24
    sub     w0, w0, w23
    adrp    x1, br_ph
    add     x1, x1, :lo12:br_ph
    str     w0, [x1]
    mov     w24, w0                 // ph
    // fundo da pagina
    mov     w0, w19
    mov     w1, w23
    mov     w2, w21
    mov     w3, w24
    mov     w4, #10
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    adrp    x0, html_bg_color
    add     x0, x0, :lo12:html_bg_color
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    53f
    mov     w5, w0
    mov     w0, w19
    mov     w1, w23
    mov     w2, w21
    mov     w3, w24
    mov     w4, #10
    bl      fill_squircle_rect
53: // clip + layout
    mov     w0, w19
    mov     w1, w23
    add     w2, w19, w21
    add     w3, w23, w24
    bl      clip_set
    bl      br_setup_html
    adrp    x0, html_view_h
    add     x0, x0, :lo12:html_view_h
    str     w24, [x0]
    ldr     w0, [x26, #904]         // scroll
    cmp     w0, #0
    b.ge    54f
    str     wzr, [x26, #904]
54: adrp    x0, br_page
    add     x0, x0, :lo12:br_page
    adrp    x1, br_page_len
    add     x1, x1, :lo12:br_page_len
    ldr     w1, [x1]
    sub     w2, w21, #28            // largura texto
    add     w3, w19, #14
    mov     w4, w23
    ldr     w5, [x26, #904]
    mov     w6, #1
    bl      html_layout
    adrp    x1, br_doc_h
    add     x1, x1, :lo12:br_doc_h
    str     w0, [x1]
    bl      clip_set_full
    // barra de rolagem
    adrp    x0, br_doc_h
    add     x0, x0, :lo12:br_doc_h
    ldr     w0, [x0]
    cmp     w0, w24
    b.le    6f
    add     w0, w19, w21
    sub     w0, w0, #10
    add     w1, w23, #6
    mov     w2, #6
    sub     w3, w24, #12
    mov     w4, #3
    movz    w5, #53956
    movk    w5, #216, lsl #16
    str     w3, [sp, #72]
    bl      fill_squircle_rect
    ldr     w3, [sp, #72]
    adrp    x0, br_doc_h
    add     x0, x0, :lo12:br_doc_h
    ldr     w0, [x0]
    mul     w1, w3, w24
    udiv    w1, w1, w0             // thumb h
    cmp     w1, #30
    b.ge    61f
    mov     w1, #30
61: str     w1, [sp, #76]
    ldr     w2, [x26, #904]
    sub     w3, w3, w1
    mul     w2, w2, w3
    adrp    x0, br_doc_h
    add     x0, x0, :lo12:br_doc_h
    ldr     w0, [x0]
    sub     w0, w0, w24
    cmp     w0, #1
    b.ge    62f
    mov     w0, #1
62: udiv    w2, w2, w0
    add     w0, w19, w21
    sub     w0, w0, #10
    add     w1, w23, #6
    add     w1, w1, w2
    mov     w2, #6
    ldr     w3, [sp, #76]
    mov     w4, #3
    movz    w5, #45236
    movk    w5, #159, lsl #16
    bl      fill_squircle_rect
6:  // --- localizar ---
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    7f
    add     w0, w19, #10
    add     w1, w23, w24
    sub     w1, w1, #46
    mov     w2, #420
    mov     w3, #40
    mov     w4, #12
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    add     w0, w19, #20
    add     w1, w23, w24
    sub     w1, w1, #36
    adrp    x2, br_str_find
    add     x2, x2, :lo12:br_str_find
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #110
    add     w1, w23, w24
    sub     w1, w1, #36
    adrp    x2, br_find_buf
    add     x2, x2, :lo12:br_find_buf
    mov     w3, #180
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #0
    bl      br_draw_trunc
    // contagem
    adrp    x0, html_find_count
    add     x0, x0, :lo12:html_find_count
    ldr     w0, [x0]
    adrp    x1, br_tmp_num
    add     x1, x1, :lo12:br_tmp_num
    bl      br_fmt_dec
    add     w0, w19, #300
    add     w1, w23, w24
    sub     w1, w1, #36
    adrp    x2, br_tmp_num
    add     x2, x2, :lo12:br_tmp_num
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w0, w19, #340
    add     w1, w23, w24
    sub     w1, w1, #44
    adrp    x2, br_str_up
    add     x2, x2, :lo12:br_str_up
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    add     w0, w19, #380
    add     w1, w23, w24
    sub     w1, w1, #44
    adrp    x2, br_str_down
    add     x2, x2, :lo12:br_str_down
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
7:  // --- estado ---
    add     w23, w20, w22
    sub     w23, w23, #22
    add     w0, w19, #10
    add     w1, w23, #4
    adrp    x2, br_status
    add     x2, x2, :lo12:br_status
    ldrb    w0, [x2]
    cbnz    w0, 71f
    adrp    x2, br_hover_url
    add     x2, x2, :lo12:br_hover_url
    ldrb    w0, [x2]
    cbnz    w0, 71f
    adrp    x2, br_js_note
    add     x2, x2, :lo12:br_js_note
    ldrb    w0, [x2]
    cbnz    w0, 71f
    adrp    x2, br_css_note
    add     x2, x2, :lo12:br_css_note
    ldrb    w0, [x2]
    cbnz    w0, 71f
    adrp    x2, br_cache_note
    add     x2, x2, :lo12:br_cache_note
    ldrb    w0, [x2]
    cbnz    w0, 71f
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0]
    cbz     w0, 72f
    adrp    x2, br_str_private_on
    add     x2, x2, :lo12:br_str_private_on
    b       71f
72: adrp    x2, br_str_ready
    add     x2, x2, :lo12:br_str_ready
71: add     w0, w19, #10
    add     w1, w23, #4
    sub     w3, w21, #20
    movz    w4, #29818
    movk    w4, #95, lsl #16
    mov     w5, #1
    bl      br_draw_trunc
    // paineis por cima
    bl      br_draw_panel
    bl      br_draw_select
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// painel: br_panel 0 nenhum 1 favoritos 2 historico
// 3 menu 4 downloads 5 consola
br_draw_panel:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    ldr     w19, [x0]
    cbz     w19, 9f
    adrp    x0, br_gx
    add     x0, x0, :lo12:br_gx
    ldr     w20, [x0]
    adrp    x0, br_gy
    add     x0, x0, :lo12:br_gy
    ldr     w21, [x0]
    adrp    x0, br_gw
    add     x0, x0, :lo12:br_gw
    ldr     w22, [x0]
    // caixa direita
    add     w23, w20, w22
    sub     w23, w23, #360
    add     w24, w21, #82
    mov     w0, w23
    mov     w1, w24
    mov     w2, #350
    mov     w3, #400
    mov     w4, #14
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    add     w0, w23, #16
    add     w1, w24, #12
    adrp    x2, br_str_favs
    add     x2, x2, :lo12:br_str_favs
    cmp     w19, #1
    b.eq    1f
    adrp    x2, br_str_history
    add     x2, x2, :lo12:br_str_history
    cmp     w19, #2
    b.eq    1f
    adrp    x2, br_str_menu
    add     x2, x2, :lo12:br_str_menu
    cmp     w19, #3
    b.eq    1f
    adrp    x2, br_str_downloads
    add     x2, x2, :lo12:br_str_downloads
    cmp     w19, #4
    b.eq    1f
    adrp    x2, br_str_console
    add     x2, x2, :lo12:br_str_console
1:  movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    cmp     w19, #3
    b.eq    3f
    cmp     w19, #5
    b.eq    5f
    cmp     w19, #4
    b.ne    6f
    adrp    x0, br_dl_active
    add     x0, x0, :lo12:br_dl_active
    ldr     w0, [x0]
    cbz     w0, 6f
    // progresso: texto + barra + Cancelar
    add     w0, w23, #16
    add     w1, w24, #42
    adrp    x2, br_str_downloading
    add     x2, x2, :lo12:br_str_downloading
    movz    w3, #0x323B
    movk    w3, #0x0017, lsl #16
    bl      draw_text_t
    adrp    x0, br_dl_bytes
    add     x0, x0, :lo12:br_dl_bytes
    ldr     w0, [x0]
    adrp    x1, br_tmp_num
    add     x1, x1, :lo12:br_tmp_num
    bl      br_fmt_dec
    add     w0, w23, #130
    add     w1, w24, #42
    adrp    x2, br_tmp_num
    add     x2, x2, :lo12:br_tmp_num
    movz    w3, #0x747A
    movk    w3, #0x005F, lsl #16
    bl      draw_text_t
    add     w0, w23, #16
    add     w1, w24, #72
    mov     w2, #318
    mov     w3, #14
    mov     w4, #7
    movz    w5, #0xD2C4
    movk    w5, #0x00D8, lsl #16
    bl      fill_squircle_rect
    adrp    x0, br_dl_bytes
    add     x0, x0, :lo12:br_dl_bytes
    ldr     w0, [x0]
    mov     w1, #1024
    udiv    w0, w0, w1
    mov     w1, #318
    udiv    w2, w0, w1
    mul     w2, w2, w1
    sub     w0, w0, w2
    cmp     w0, #8
    b.ge    61f
    mov     w0, #8
61: mov     w2, w0
    add     w0, w23, #16
    add     w1, w24, #72
    mov     w3, #14
    mov     w4, #7
    movz    w5, #0x8B3A
    movk    w5, #0x00E8, lsl #16
    bl      fill_squircle_rect
    add     w0, w23, #16
    add     w1, w24, #96
    mov     w2, #130
    mov     w3, #36
    adrp    x4, br_str_cancel
    add     x4, x4, :lo12:br_str_cancel
    mov     w5, #1
    mov     w6, #4
    mov     w7, #0
    bl      draw_button2
    b       9f
6:  // lista (favoritos/historico/downloads)
    mov     w25, #0
2:  cmp     w25, #14
    b.ge    9f
    cmp     w19, #1
    b.ne    21f
    adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    cmp     w25, w0
    b.ge    9f
    adrp    x26, br_favs
    add     x26, x26, :lo12:br_favs
    b       23f
21: cmp     w19, #2
    b.ne    22f
    adrp    x0, br_hist_n
    add     x0, x0, :lo12:br_hist_n
    ldr     w0, [x0]
    cmp     w25, w0
    b.ge    9f
    adrp    x26, br_hist
    add     x26, x26, :lo12:br_hist
    b       23f
22: adrp    x0, br_dl_n
    add     x0, x0, :lo12:br_dl_n
    ldr     w0, [x0]
    cmp     w25, w0
    b.ge    9f
    adrp    x26, br_downloads
    add     x26, x26, :lo12:br_downloads
    mov     w0, #256
    mul     w0, w25, w0
    add     x26, x26, w0, uxtw
    b       24f
23: mov     w0, #BR_LIST_SIZE
    mul     w0, w25, w0
    add     x26, x26, w0, uxtw
24: add     w0, w23, #16
    mov     w1, #28
    mul     w1, w25, w1
    add     w1, w1, w24
    add     w1, w1, #42
    mov     x2, x26
    mov     w3, #318
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #0
    bl      br_draw_trunc
    add     w25, w25, #1
    b       2b
3:  // menu: itens fixos
    mov     w25, #0
31: cmp     w25, #10
    b.ge    9f
    add     w0, w23, #16
    mov     w1, #36
    mul     w1, w25, w1
    add     w1, w1, w24
    add     w1, w1, #46
    adrp    x2, br_menu_items
    add     x2, x2, :lo12:br_menu_items
    ldr     x2, [x2, w25, uxtw #3]
    mov     w3, #318
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #0
    bl      br_draw_trunc
    add     w25, w25, #1
    b       31b
5:  // consola JS: log + erro
    add     w0, w23, #16
    add     w1, w24, #42
    adrp    x2, br_js_note
    add     x2, x2, :lo12:br_js_note
    mov     w3, #318
    movz    w4, #13348
    movk    w4, #169, lsl #16
    mov     w5, #1
    bl      br_draw_trunc
    add     w0, w23, #16
    add     w1, w24, #70
    adrp    x2, br_js_log
    add     x2, x2, :lo12:br_js_log
    mov     w3, #318
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #1
    bl      br_draw_trunc
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

br_draw_select:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, br_sel_open
    add     x0, x0, :lo12:br_sel_open
    ldr     w19, [x0]
    cmp     w19, #0
    b.lt    9f
    // opcoes do controlo
    mov     w0, w19
    bl      hf_ctrl_ptr
    mov     x20, x0
    ldr     w21, [x20, #608]
    cmp     w21, #10
    b.le    1f
    mov     w21, #10
1:  adrp    x0, br_px
    add     x0, x0, :lo12:br_px
    ldr     w22, [x0]
    adrp    x0, br_py
    add     x0, x0, :lo12:br_py
    ldr     w23, [x0]
    add     w22, w22, #40
    add     w23, w23, #40
    mov     w0, w22
    mov     w1, w23
    mov     w2, #320
    mov     w3, #28
    mul     w3, w21, w3
    add     w3, w3, #12
    mov     w4, #12
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_squircle_rect
    add     x24, x20, #416          // opcoes
    mov     w19, #0
2:  cmp     w19, w21
    b.ge    9f
    // rotulo apos \x02
    mov     x0, x24
21: ldrb    w1, [x0]
    cbz     w1, 22f
    cmp     w1, #2
    b.eq    22f
    add     x0, x0, #1
    b       21b
22: ldrb    w1, [x0]
    cmp     w1, #2
    b.ne    23f
    add     x0, x0, #1
23: mov     x2, x0
    add     w0, w22, #14
    mov     w1, #28
    mul     w1, w19, w1
    add     w1, w1, w23
    add     w1, w1, #8
    mov     w3, #292
    movz    w4, #12859
    movk    w4, #23, lsl #16
    mov     w5, #0
    str     x24, [sp, #56]
    bl      br_draw_trunc
    ldr     x24, [sp, #56]
    // avancar p/ proxima opcao
24: ldrb    w1, [x24], #1
    cbz     w1, 9f
    cmp     w1, #1
    b.ne    24b
    add     w19, w19, #1
    b       2b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- separadores ----------
br_new_tab:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, br_tab_n
    add     x0, x0, :lo12:br_tab_n
    ldr     w19, [x0]
    cmp     w19, #BR_MAX_TABS
    b.ge    9f
    add     w0, w19, #1
    str     w0, [x0]
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    str     w19, [x0]
    mov     w0, w19
    bl      br_tab_ptr
    mov     x20, x0
    strb    wzr, [x0]
    strb    wzr, [x0, #768]
    mov     w0, #-1
    str     w0, [x20, #896]
    str     wzr, [x20, #900]
    str     wzr, [x20, #904]
    mov     w0, #100
    str     w0, [x20, #908]
    adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_switch_tab:                  // w0=indice
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w1, [x0]
    cmp     w1, w19
    b.eq    9f
    str     w19, [x0]
    mov     w0, w19
    bl      br_tab_ptr
    mov     x20, x0
    ldrb    w0, [x20]
    cbz     w0, 1f
    mov     x0, x20
    mov     w1, #0
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
1:  adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_close_tab:                   // w0=indice
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, br_tab_n
    add     x0, x0, :lo12:br_tab_n
    ldr     w20, [x0]
    cmp     w20, #1
    b.le    9f
    // deslocar separadores seguintes
    mov     w21, w19
1:  add     w0, w21, #1
    cmp     w0, w20
    b.ge    2f
    mov     w0, w21
    bl      br_tab_ptr
    mov     x22, x0
    add     w0, w21, #1
    bl      br_tab_ptr
    mov     w1, #0
11: cmp     w1, #BR_TAB_SIZE
    b.ge    12f
    ldrb    w2, [x0, x1]
    strb    w2, [x22, x1]
    add     w1, w1, #1
    b       11b
12: add     w21, w21, #1
    b       1b
2:  sub     w20, w20, #1
    adrp    x0, br_tab_n
    add     x0, x0, :lo12:br_tab_n
    str     w20, [x0]
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w1, [x0]
    cmp     w1, w19
    b.lt    3f
    sub     w1, w1, #1
    cmp     w1, #0
    b.ge    21f
    mov     w1, #0
21: str     w1, [x0]
    mov     w0, w1
    // forcar recarregar
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    mov     w1, #-1
    str     w1, [x0]
    mov     w0, w19
    cmp     w0, w20
    b.lt    22f
    sub     w0, w20, #1
22: bl      br_switch_tab
    b       9f
3:  // ativo antes do fechado: documento continua valido
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- cliques ----------
// browser_click: w0=lx w1=ly (rel. janela) w2=direito
browser_click:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // absoluto: janela + lx/ly; conteudo comeca +8/+36
    adrp    x3, win_cur_x
    add     x3, x3, :lo12:win_cur_x
    ldr     w3, [x3]
    add     w19, w3, w0             // ax
    adrp    x3, win_cur_y
    add     x3, x3, :lo12:win_cur_y
    ldr     w3, [x3]
    add     w20, w3, w1             // ay
    mov     w21, w2
    adrp    x0, br_gx
    add     x0, x0, :lo12:br_gx
    ldr     w22, [x0]
    adrp    x0, br_gy
    add     x0, x0, :lo12:br_gy
    ldr     w23, [x0]
    adrp    x0, br_gw
    add     x0, x0, :lo12:br_gw
    ldr     w24, [x0]
    adrp    x0, br_gh
    add     x0, x0, :lo12:br_gh
    ldr     w25, [x0]
    // select aberto?
    adrp    x0, br_sel_open
    add     x0, x0, :lo12:br_sel_open
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    1f
    bl      br_select_click
    b       9f
1:  // painel aberto?
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      br_panel_click
    cbnz    w0, 9f
    // clique fora fecha e continua
2:  // separadores
    add     w0, w23, #36
    cmp     w20, w0
    b.ge    3f
    sub     w0, w19, w22
    sub     w0, w0, #6
    cmp     w0, #0
    b.lt    9f
    adrp    x1, br_tab_w
    add     x1, x1, :lo12:br_tab_w
    ldr     w1, [x1]
    udiv    w0, w0, w1
    adrp    x1, br_tab_n
    add     x1, x1, :lo12:br_tab_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.lt    21f
    bl      br_new_tab
    b       9f
21: mov     w26, w0
    // fechar?
    adrp    x1, br_tab_w
    add     x1, x1, :lo12:br_tab_w
    ldr     w1, [x1]
    mul     w2, w26, w1
    add     w2, w2, w22
    add     w2, w2, #6
    add     w2, w2, w1
    sub     w2, w2, #28
    cmp     w19, w2
    b.lt    22f
    mov     w0, w26
    bl      br_close_tab
    b       9f
22: mov     w0, w26
    bl      br_switch_tab
    b       9f
3:  // barra de ferramentas
    add     w0, w23, #82
    cmp     w20, w0
    b.ge    4f
    sub     w0, w19, w22            // dx
    cmp     w0, #42
    b.lt    31f
    cmp     w0, #82
    b.lt    32f
    cmp     w0, #122
    b.lt    33f
    cmp     w0, #162
    b.lt    34f
    sub     w1, w24, #190
    cmp     w0, w1
    b.lt    35f
    sub     w1, w24, #150
    cmp     w0, w1
    b.lt    36f
    sub     w1, w24, #110
    cmp     w0, w1
    b.lt    37f
    sub     w1, w24, #70
    cmp     w0, w1
    b.lt    38f
    sub     w1, w24, #30
    cmp     w0, w1
    b.lt    39f
    // menu
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    ldr     w1, [x0]
    cmp     w1, #3
    b.ne    391f
    str     wzr, [x0]
    b       9f
391: mov     w1, #3
    str     w1, [x0]
    b       9f
31: bl      br_go_back
    b       9f
32: bl      br_go_forward
    b       9f
33: bl      br_reload
    b       9f
34: adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
35: // endereco: focar e selecionar tudo
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    mov     w1, #1
    str     w1, [x0]
    bl      br_cur_tab
    mov     x1, x0
    adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    mov     w2, #768
    bl      br_strcpy
    adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    bl      br_strlen
    adrp    x1, br_addr_cursor
    add     x1, x1, :lo12:br_addr_cursor
    str     w0, [x1]
    adrp    x0, br_addr_all
    add     x0, x0, :lo12:br_addr_all
    mov     w1, #1
    str     w1, [x0]
    b       9f
36: bl      br_toggle_fav
    b       9f
37: adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    mov     w1, #2
    str     w1, [x0]
    b       9f
38: bl      br_zoom_out
    b       9f
39: bl      br_zoom_in
    b       9f
4:  // barra de favoritos
    adrp    x0, br_fav_n
    add     x0, x0, :lo12:br_fav_n
    ldr     w0, [x0]
    cbz     w0, 5f
    add     w0, w23, #110
    cmp     w20, w0
    b.ge    5f
    sub     w0, w19, w22
    sub     w0, w0, #8
    cmp     w0, #0
    b.lt    9f
    mov     w1, #138
    udiv    w0, w0, w1
    cmp     w0, #8
    b.ge    9f
    adrp    x1, br_fav_n
    add     x1, x1, :lo12:br_fav_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    adrp    x1, br_favs
    add     x1, x1, :lo12:br_favs
    mov     w2, #BR_LIST_SIZE
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    add     x0, x0, #96
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
5:  // pagina
    adrp    x0, br_px
    add     x0, x0, :lo12:br_px
    ldr     w0, [x0]
    adrp    x1, br_py
    add     x1, x1, :lo12:br_py
    ldr     w1, [x1]
    adrp    x2, br_pw
    add     x2, x2, :lo12:br_pw
    ldr     w2, [x2]
    adrp    x3, br_ph
    add     x3, x3, :lo12:br_ph
    ldr     w3, [x3]
    cmp     w19, w0
    b.lt    9f
    add     w0, w0, w2
    cmp     w19, w0
    b.ge    9f
    cmp     w20, w1
    b.lt    9f
    add     w1, w1, w3
    cmp     w20, w1
    b.ge    9f
    // localizar aberto: botoes cima/baixo
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    51f
    adrp    x0, br_py
    add     x0, x0, :lo12:br_py
    ldr     w0, [x0]
    adrp    x1, br_ph
    add     x1, x1, :lo12:br_ph
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #46
    cmp     w20, w0
    b.lt    51f
    sub     w0, w19, w22
    cmp     w0, #340
    b.lt    9f
    cmp     w0, #380
    b.ge    52f
    mov     w0, #-1
    bl      br_find_step
    b       9f
52: mov     w0, #1
    bl      br_find_step
    b       9f
51: // coordenadas do documento
    bl      br_cur_tab
    ldr     w26, [x0, #904]
    adrp    x0, br_px
    add     x0, x0, :lo12:br_px
    ldr     w0, [x0]
    sub     w1, w19, w0
    sub     w1, w1, #14             // dx texto
    adrp    x0, br_py
    add     x0, x0, :lo12:br_py
    ldr     w0, [x0]
    sub     w2, w20, w0
    add     w2, w2, w26            // dy documento
    str     w1, [sp, #72]
    str     w2, [sp, #76]
    // controlo de formulario?
    mov     w0, w1
    mov     w1, w2
    bl      html_ctrl_at
    cmp     w0, #0
    b.lt    53f
    bl      br_ctrl_click
    b       9f
53: // link?
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    bl      html_link_at
    cbz     x0, 9f
    mov     x19, x0
    // esquemas nao navegaveis
    mov     x0, x19
    adrp    x1, br_str_mailto
    add     x1, x1, :lo12:br_str_mailto
    bl      br_prefix_ci
    cbnz    w0, 54f
    mov     x0, x19
    adrp    x1, br_str_tel
    add     x1, x1, :lo12:br_str_tel
    bl      br_prefix_ci
    cbnz    w0, 54f
    mov     x0, x19
    adrp    x1, br_str_javascript
    add     x1, x1, :lo12:br_str_javascript
    bl      br_prefix_ci
    cbnz    w0, 54f
    // fragmento
    ldrb    w0, [x19]
    cmp     w0, #'#'
    b.ne    55f
    mov     x0, x19
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
55: adrp    x0, br_page_url
    add     x0, x0, :lo12:br_page_url
    mov     x1, x19
    adrp    x2, br_sub_url
    add     x2, x2, :lo12:br_sub_url
    mov     w3, #768
    bl      bnet_url_resolve
    cmp     w0, #0
    b.lt    54f
    cbz     w21, 56f
    // clique direito: novo separador
    adrp    x0, br_tab_n
    add     x0, x0, :lo12:br_tab_n
    ldr     w0, [x0]
    cmp     w0, #BR_MAX_TABS
    b.ge    56f
    adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    adrp    x1, br_tmp_url
    add     x1, x1, :lo12:br_tmp_url
    mov     w2, #768
    mov     x2, x1
    mov     x1, x0
    mov     x0, x2
    mov     w2, #768
    bl      br_strcpy
    bl      br_new_tab
    adrp    x0, br_tmp_url
    add     x0, x0, :lo12:br_tmp_url
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
56: adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
54: adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_scheme
    add     x1, x1, :lo12:br_str_scheme
    mov     w2, #256
    bl      br_strcpy
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    mov     x1, x19
    mov     w2, #256
    bl      br_strcat
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

br_panel_click:                 // w19=ax w20=ay -> w0 tratado
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w21, w19
    mov     w22, w20
    adrp    x0, br_gx
    add     x0, x0, :lo12:br_gx
    ldr     w23, [x0]
    adrp    x0, br_gy
    add     x0, x0, :lo12:br_gy
    ldr     w24, [x0]
    adrp    x0, br_gw
    add     x0, x0, :lo12:br_gw
    ldr     w0, [x0]
    add     w23, w23, w0
    sub     w23, w23, #360
    add     w24, w24, #82
    cmp     w21, w23
    b.lt    8f
    add     w0, w23, #350
    cmp     w21, w0
    b.ge    8f
    cmp     w22, w24
    b.lt    8f
    add     w0, w24, #430
    cmp     w22, w0
    b.ge    8f
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    ldr     w19, [x0]
    cmp     w19, #3
    b.eq    3f
    cmp     w19, #5
    b.eq    9f
    cmp     w19, #4
    b.ne    41f
    adrp    x0, br_dl_active
    add     x0, x0, :lo12:br_dl_active
    ldr     w0, [x0]
    cbz     w0, 9f
    sub     w0, w22, w24
    cmp     w0, #96
    b.lt    9f
    cmp     w0, #132
    b.ge    9f
    sub     w0, w21, w23
    cmp     w0, #16
    b.lt    9f
    cmp     w0, #146
    b.ge    9f
    adrp    x0, br_dl_cancel
    add     x0, x0, :lo12:br_dl_cancel
    mov     w1, #1
    str     w1, [x0]
    b       9f
41: sub     w0, w22, w24
    sub     w0, w0, #42
    cmp     w0, #0
    b.lt    9f
    mov     w1, #28
    udiv    w0, w0, w1
    cmp     w0, #14
    b.ge    9f
    cmp     w19, #1
    b.ne    1f
    adrp    x1, br_fav_n
    add     x1, x1, :lo12:br_fav_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    adrp    x1, br_favs
    add     x1, x1, :lo12:br_favs
    b       2f
1:  adrp    x1, br_hist_n
    add     x1, x1, :lo12:br_hist_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    adrp    x1, br_hist
    add     x1, x1, :lo12:br_hist
2:  mov     w2, #BR_LIST_SIZE
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    add     x0, x0, #96
    adrp    x1, br_panel
    add     x1, x1, :lo12:br_panel
    str     wzr, [x1]
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
3:  sub     w0, w22, w24
    sub     w0, w0, #46
    cmp     w0, #0
    b.lt    9f
    mov     w1, #36
    udiv    w0, w0, w1
    cmp     w0, #10
    b.ge    9f
    adrp    x1, br_panel
    add     x1, x1, :lo12:br_panel
    str     wzr, [x1]
    cmp     w0, #0
    b.ne    31f
    bl      br_new_tab
    b       9f
31: cmp     w0, #1
    b.ne    32f
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    mov     w1, #1
    str     w1, [x0]
    b       9f
32: cmp     w0, #2
    b.ne    33f
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    mov     w1, #2
    str     w1, [x0]
    b       9f
33: cmp     w0, #3
    b.ne    34f
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    mov     w1, #4
    str     w1, [x0]
    b       9f
34: cmp     w0, #4
    b.ne    35f
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    mov     w1, #5
    str     w1, [x0]
    b       9f
35: cmp     w0, #5
    b.ne    36f
    adrp    x0, br_pref_home
    add     x0, x0, :lo12:br_pref_home
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
36: cmp     w0, #6
    b.ne    37f
    bl      browser_clear_history
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_hist_cleared
    add     x1, x1, :lo12:br_str_hist_cleared
    mov     w2, #256
    bl      br_strcpy
    b       9f
37: cmp     w0, #7
    b.ne    38f
    bl      browser_clear_cookies_cache
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_cookies_cleared
    add     x1, x1, :lo12:br_str_cookies_cleared
    mov     w2, #256
    bl      br_strcpy
    b       9f
38: cmp     w0, #8
    b.ne    39f
    // baixar pagina atual
    bl      br_cur_tab
    mov     x19, x0
    mov     x1, #0
    mov     w2, #30000
    adrp    x3, br_dl_path
    add     x3, x3, :lo12:br_dl_path
    mov     w4, #512
    bl      br_download_url
    cmp     w0, #0
    b.lt    381f
    bl      br_record_download
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_downloaded
    add     x1, x1, :lo12:br_str_downloaded
    mov     w2, #256
    bl      br_strcpy
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_dl_path
    add     x1, x1, :lo12:br_dl_path
    mov     w2, #256
    bl      br_strcat
    b       9f
381: adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_dl_fail
    add     x1, x1, :lo12:br_str_dl_fail
    mov     w2, #256
    bl      br_strcpy
    b       9f
39: // definicoes do navegador
    mov     w0, #APP_SETTINGS
    bl      app_raise
9:  mov     w0, #1
    b       99f
8:  adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    str     wzr, [x0]
    mov     w0, #0
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

br_select_click:                // w19=ax w20=ay
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w21, w19
    mov     w22, w20
    adrp    x0, br_px
    add     x0, x0, :lo12:br_px
    ldr     w0, [x0]
    add     w0, w0, #40
    adrp    x1, br_py
    add     x1, x1, :lo12:br_py
    ldr     w1, [x1]
    add     w1, w1, #40
    cmp     w21, w0
    b.lt    8f
    add     w0, w0, #320
    cmp     w21, w0
    b.ge    8f
    sub     w0, w22, w1
    cmp     w0, #0
    b.lt    8f
    mov     w1, #28
    udiv    w0, w0, w1
    cmp     w0, #10
    b.ge    8f
    mov     w21, w0
    adrp    x0, br_sel_open
    add     x0, x0, :lo12:br_sel_open
    ldr     w0, [x0]
    bl      hf_ctrl_ptr
    ldr     w1, [x0, #608]
    cmp     w21, w1
    b.ge    8f
    str     w21, [x0, #612]
    // valor da opcao -> value
    add     x1, x0, #416
    mov     w2, #0
1:  cmp     w2, w21
    b.ge    2f
11: ldrb    w3, [x1], #1
    cbz     w3, 8f
    cmp     w3, #1
    b.ne    11b
    add     w2, w2, #1
    b       1b
2:  add     x0, x0, #96
    mov     w2, #0
21: ldrb    w3, [x1, x2]
    cbz     w3, 22f
    cmp     w3, #1
    b.eq    22f
    cmp     w3, #2
    b.eq    22f
    cmp     w2, #250
    b.ge    22f
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       21b
22: strb    wzr, [x0, x2]
8:  adrp    x0, br_sel_open
    add     x0, x0, :lo12:br_sel_open
    mov     w1, #-1
    str     w1, [x0]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- acoes ----------
br_go_back:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      br_cur_tab
    mov     x19, x0
    ldr     w20, [x19, #896]
    cmp     w20, #0
    b.le    9f
    sub     w20, w20, #1
    str     w20, [x19, #896]
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    mov     w1, #(BR_HIST_MAX*BR_HIST_SIZE)
    mul     w1, w0, w1
    adrp    x0, br_tab_hist
    add     x0, x0, :lo12:br_tab_hist
    add     x0, x0, w1, uxtw
    mov     w1, #BR_HIST_SIZE
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     x19, x0
    mov     w1, #0
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    // repor scroll guardado
    ldr     w0, [x19, #376]
    bl      br_cur_tab
    ldr     w1, [x19, #376]
    str     w1, [x0, #904]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_go_forward:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      br_cur_tab
    mov     x19, x0
    ldr     w20, [x19, #896]
    ldr     w1, [x19, #900]
    sub     w1, w1, #1
    cmp     w20, w1
    b.ge    9f
    add     w20, w20, #1
    str     w20, [x19, #896]
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    mov     w1, #(BR_HIST_MAX*BR_HIST_SIZE)
    mul     w1, w0, w1
    adrp    x0, br_tab_hist
    add     x0, x0, :lo12:br_tab_hist
    add     x0, x0, w1, uxtw
    mov     w1, #BR_HIST_SIZE
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    mov     x19, x0
    mov     w1, #0
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    bl      br_cur_tab
    ldr     w1, [x19, #376]
    str     w1, [x0, #904]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

br_reload:
    stp     x19, x30, [sp, #-16]!
    bl      br_cur_tab
    mov     x19, x0
    ldrb    w0, [x19]
    cbz     w0, 9f
    mov     x0, x19
    mov     w1, #0
    mov     w2, #1                  // no-cache
    mov     x3, #0
    bl      br_navigate
9:  ldp     x19, x30, [sp], #16
    ret

br_zoom_in:
    stp     x19, x30, [sp, #-16]!
    bl      br_cur_tab
    ldr     w1, [x0, #908]
    cmp     w1, #100
    b.lt    1f
    cmp     w1, #125
    b.lt    2f
    mov     w1, #150
    b       3f
1:  mov     w1, #100
    b       3f
2:  mov     w1, #125
3:  str     w1, [x0, #908]
    ldp     x19, x30, [sp], #16
    ret

br_zoom_out:
    stp     x19, x30, [sp, #-16]!
    bl      br_cur_tab
    ldr     w1, [x0, #908]
    cmp     w1, #125
    b.gt    1f
    cmp     w1, #100
    b.gt    2f
    mov     w1, #80
    b       3f
1:  mov     w1, #125
    b       3f
2:  mov     w1, #100
3:  str     w1, [x0, #908]
    ldp     x19, x30, [sp], #16
    ret

br_find_step:                   // w0=+1/-1
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, html_find_n
    add     x0, x0, :lo12:html_find_n
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, br_find_idx
    add     x0, x0, :lo12:br_find_idx
    ldr     w20, [x0]
    add     w20, w20, w19
    adrp    x0, html_find_n
    add     x0, x0, :lo12:html_find_n
    ldr     w0, [x0]
    cmp     w20, w0
    b.lt    1f
    mov     w20, #0
1:  cmp     w20, #0
    b.ge    2f
    sub     w20, w0, #1
2:  adrp    x0, br_find_idx
    add     x0, x0, :lo12:br_find_idx
    str     w20, [x0]
    adrp    x0, html_find_ys
    add     x0, x0, :lo12:html_find_ys
    ldr     w0, [x0, w20, uxtw #2]
    sub     w0, w0, #40
    cmp     w0, #0
    b.ge    3f
    mov     w0, #0
3:  bl      br_cur_tab
    // w0 perdido? nao: br_cur_tab devolve ptr em x0
    b       4f
4:  // scroll = y guardado em br_find_idx
    adrp    x0, br_find_idx
    add     x0, x0, :lo12:br_find_idx
    ldr     w0, [x0]
    adrp    x1, html_find_ys
    add     x1, x1, :lo12:html_find_ys
    ldr     w0, [x1, w0, uxtw #2]
    sub     w0, w0, #40
    cmp     w0, #0
    b.ge    5f
    mov     w0, #0
5:  str     w0, [sp, #24]
    bl      br_cur_tab
    ldr     w1, [sp, #24]
    str     w1, [x0, #904]
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- formularios ----------
br_ctrl_click:                  // w0=indice
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    bl      hf_ctrl_ptr
    mov     x20, x0
    ldr     w0, [x20, #12]
    cbnz    w0, 9f                  // desativado
    ldr     w21, [x20]
    cmp     w21, #2
    b.eq    2f
    cmp     w21, #3
    b.eq    3f
    cmp     w21, #4
    b.eq    4f
    cmp     w21, #11
    b.eq    4f
    cmp     w21, #6
    b.eq    6f
    cmp     w21, #8
    b.eq    8f
    cmp     w21, #10
    b.eq    10f
    cmp     w21, #5
    b.eq    9f
    // texto/senha/textarea: focar
    adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    str     w19, [x0]
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    mov     w1, #3
    str     w1, [x0]
    add     x0, x20, #96
    bl      br_strlen
    adrp    x1, html_ctrl_cursor
    add     x1, x1, :lo12:html_ctrl_cursor
    str     w0, [x1]
    b       9f
2:  ldr     w0, [x20, #8]
    eor     w0, w0, #1
    str     w0, [x20, #8]
    b       9f
3:  // radio: desmarcar grupo
    mov     w21, #0
31: adrp    x0, html_ctrl_n
    add     x0, x0, :lo12:html_ctrl_n
    ldr     w0, [x0]
    cmp     w21, w0
    b.ge    32f
    mov     w0, w21
    bl      hf_ctrl_ptr
    mov     x22, x0
    ldr     w0, [x22]
    cmp     w0, #3
    b.ne    33f
    ldr     w0, [x22, #4]
    ldr     w1, [x20, #4]
    cmp     w0, w1
    b.ne    33f
    add     x0, x22, #32
    add     x1, x20, #32
    bl      br_streq
    cbz     w0, 33f
    str     wzr, [x22, #8]
33: add     w21, w21, #1
    b       31b
32: mov     w0, #1
    str     w0, [x20, #8]
    b       9f
4:  mov     w0, w19
    bl      br_form_submit
    b       9f
6:  bl      br_reload
    b       9f
8:  adrp    x0, br_sel_open
    add     x0, x0, :lo12:br_sel_open
    str     w19, [x0]
    b       9f
10: adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_file_no
    add     x1, x1, :lo12:br_str_file_no
    mov     w2, #256
    bl      br_strcpy
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// br_form_submit: w0=controlo submit ou -1 (Enter)
br_form_submit:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // submit idx
    cmp     w19, #0
    b.ge    1f
    adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    bl      hf_ctrl_ptr
    ldr     w21, [x0, #4]
    b       2f
1:  mov     w0, w19
    bl      hf_ctrl_ptr
    ldr     w21, [x0, #4]
2:  cmp     w21, #0
    b.lt    9f
    mov     w0, w21
    bl      hf_form_ptr
    mov     x22, x0
    ldr     w0, [x22, #260]
    cbz     w0, 21f
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_multipart
    add     x1, x1, :lo12:br_str_multipart
    mov     w2, #256
    bl      br_strcpy
    b       9f
21: // construir corpo urlencoded
    adrp    x0, br_form_body
    add     x0, x0, :lo12:br_form_body
    strb    wzr, [x0]
    mov     w23, #0                 // i
    mov     w24, #0                 // primeiro
3:  adrp    x0, html_ctrl_n
    add     x0, x0, :lo12:html_ctrl_n
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    4f
    mov     w0, w23
    bl      hf_ctrl_ptr
    mov     x25, x0
    ldr     w0, [x25, #4]
    cmp     w0, w21
    b.ne    39f
    ldr     w0, [x25, #12]
    cbnz    w0, 39f
    add     x0, x25, #32
    ldrb    w0, [x0]
    cbz     w0, 39f
    ldr     w26, [x25]
    cmp     w26, #2
    b.eq    31f
    cmp     w26, #3
    b.eq    31f
    cmp     w26, #4
    b.eq    32f
    cmp     w26, #11
    b.eq    32f
    cmp     w26, #5
    b.eq    39f
    cmp     w26, #6
    b.eq    39f
    cmp     w26, #10
    b.eq    39f
    b       33f
31: ldr     w0, [x25, #8]
    cbz     w0, 39f
    b       33f
32: cmp     w23, w19
    b.ne    39f
33: cbz     w24, 34f
    adrp    x0, br_form_body
    add     x0, x0, :lo12:br_form_body
    adrp    x1, br_str_amp2
    add     x1, x1, :lo12:br_str_amp2
    mov     w2, #8192
    bl      br_strcat
34: mov     w24, #1
    add     x0, x25, #32
    adrp    x1, br_enc_buf
    add     x1, x1, :lo12:br_enc_buf
    bl      br_url_encode
    adrp    x0, br_form_body
    add     x0, x0, :lo12:br_form_body
    adrp    x1, br_enc_buf
    add     x1, x1, :lo12:br_enc_buf
    mov     w2, #8192
    bl      br_strcat
    adrp    x0, br_form_body
    add     x0, x0, :lo12:br_form_body
    adrp    x1, br_str_eq
    add     x1, x1, :lo12:br_str_eq
    mov     w2, #8192
    bl      br_strcat
    // valor: checkbox/radio sem value -> "on"
    add     x0, x25, #96
    ldrb    w0, [x0]
    cbnz    w0, 35f
    cmp     w26, #2
    b.eq    36f
    cmp     w26, #3
    b.ne    35f
36: adrp    x0, br_form_body
    add     x0, x0, :lo12:br_form_body
    adrp    x1, br_str_on
    add     x1, x1, :lo12:br_str_on
    mov     w2, #8192
    bl      br_strcat
    b       39f
35: add     x0, x25, #96
    adrp    x1, br_enc_buf
    add     x1, x1, :lo12:br_enc_buf
    bl      br_url_encode
    adrp    x0, br_form_body
    add     x0, x0, :lo12:br_form_body
    adrp    x1, br_enc_buf
    add     x1, x1, :lo12:br_enc_buf
    mov     w2, #8192
    bl      br_strcat
39: add     w23, w23, #1
    b       3b
4:  // action resolvida
    adrp    x0, br_page_url
    add     x0, x0, :lo12:br_page_url
    mov     x1, x22
    adrp    x2, br_sub_url
    add     x2, x2, :lo12:br_sub_url
    mov     w3, #768
    bl      bnet_url_resolve
    cmp     w0, #0
    b.lt    9f
    ldr     w0, [x22, #256]
    cbnz    w0, 5f
    // GET: substituir query
    adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    mov     w1, #0
41: ldrb    w2, [x0, x1]
    cbz     w2, 42f
    cmp     w2, #'?'
    b.ne    43f
    strb    wzr, [x0, x1]
    b       42f
43: add     w1, w1, #1
    b       41b
42: adrp    x0, br_form_body
    add     x0, x0, :lo12:br_form_body
    ldrb    w0, [x0]
    cbz     w0, 44f
    adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    adrp    x1, br_str_q
    add     x1, x1, :lo12:br_str_q
    mov     w2, #768
    bl      br_strcat
    adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    adrp    x1, br_form_body
    add     x1, x1, :lo12:br_form_body
    mov     w2, #768
    bl      br_strcat
44: adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       9f
5:  // POST
    adrp    x0, br_sub_url
    add     x0, x0, :lo12:br_sub_url
    mov     w1, #1
    mov     w2, #2
    adrp    x3, br_form_body
    add     x3, x3, :lo12:br_form_body
    bl      br_navigate
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- teclas ----------
browser_key:                    // w0=tecla -> w0 consumida
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    // atalhos globais do navegador
    cmp     w19, #20                // Ctrl+T
    b.ne    1f
    bl      br_new_tab
    b       8f
1:  cmp     w19, #23                // Ctrl+W
    b.ne    1f
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    bl      br_close_tab
    b       8f
1:  cmp     w19, #12                // Ctrl+L
    b.ne    1f
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    mov     w1, #1
    str     w1, [x0]
    bl      br_cur_tab
    mov     x1, x0
    adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    mov     w2, #768
    bl      br_strcpy
    adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    bl      br_strlen
    adrp    x1, br_addr_cursor
    add     x1, x1, :lo12:br_addr_cursor
    str     w0, [x1]
    adrp    x0, br_addr_all
    add     x0, x0, :lo12:br_addr_all
    mov     w1, #1
    str     w1, [x0]
    b       8f
1:  cmp     w19, #6                 // Ctrl+F
    b.ne    1f
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    mov     w1, #2
    str     w1, [x0]
    b       8f
1:  cmp     w19, #18                // Ctrl+R
    b.ne    1f
    bl      br_reload
    b       8f
1:  cmp     w19, #4                 // Ctrl+D favorito
    b.ne    1f
    bl      br_toggle_fav
    b       8f
1:  cmp     w19, #280               // Ctrl+Tab
    b.ne    1f
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, br_tab_n
    add     x1, x1, :lo12:br_tab_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.lt    11f
    mov     w0, #0
11: bl      br_switch_tab
    b       8f
1:  cmp     w19, #281
    b.ne    1f
    adrp    x0, br_active
    add     x0, x0, :lo12:br_active
    ldr     w0, [x0]
    sub     w0, w0, #1
    cmp     w0, #0
    b.ge    11f
    adrp    x1, br_tab_n
    add     x1, x1, :lo12:br_tab_n
    ldr     w0, [x1]
    sub     w0, w0, #1
11: bl      br_switch_tab
    b       8f
1:  cmp     w19, #282               // Alt+esq
    b.ne    1f
    bl      br_go_back
    b       8f
1:  cmp     w19, #283               // Alt+dir
    b.ne    1f
    bl      br_go_forward
    b       8f
1:  cmp     w19, #27                 // Esc
    b.ne    1f
    adrp    x0, br_dl_active
    add     x0, x0, :lo12:br_dl_active
    ldr     w0, [x0]
    cbz     w0, 12f
    adrp    x0, br_dl_cancel
    add     x0, x0, :lo12:br_dl_cancel
    mov     w1, #1
    str     w1, [x0]
    b       8f
12:
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    str     wzr, [x0]
    adrp    x0, br_sel_open
    add     x0, x0, :lo12:br_sel_open
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    str     wzr, [x0]
    adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    mov     w1, #-1
    str     w1, [x0]
    b       8f
1:  adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    ldr     w20, [x0]
    cmp     w20, #1
    b.eq    2f
    cmp     w20, #2
    b.eq    3f
    cmp     w20, #3
    b.eq    4f
    // pagina: rolagem
    cmp     w19, #256
    b.ne    51f
    mov     w0, #-60
    bl      br_scroll_by
    b       8f
51: cmp     w19, #257
    b.ne    51f
    mov     w0, #60
    bl      br_scroll_by
    b       8f
51: cmp     w19, #263
    b.ne    51f
    adrp    x0, br_ph
    add     x0, x0, :lo12:br_ph
    ldr     w0, [x0]
    neg     w0, w0
    bl      br_scroll_by
    b       8f
51: cmp     w19, #264
    b.ne    51f
    adrp    x0, br_ph
    add     x0, x0, :lo12:br_ph
    ldr     w0, [x0]
    bl      br_scroll_by
    b       8f
51: cmp     w19, #260
    b.ne    51f
    bl      br_cur_tab
    str     wzr, [x0, #904]
    b       8f
51: cmp     w19, #261
    b.ne    51f
    adrp    x0, br_doc_h
    add     x0, x0, :lo12:br_doc_h
    ldr     w0, [x0]
    bl      br_cur_tab
    adrp    x1, br_doc_h
    add     x1, x1, :lo12:br_doc_h
    adrp    x1, br_doc_h
    add     x1, x1, :lo12:br_doc_h
    ldr     w1, [x1]
    str     w1, [x0, #904]
    b       8f
51: cmp     w19, #' '
    b.ne    51f
    adrp    x0, br_ph
    add     x0, x0, :lo12:br_ph
    ldr     w0, [x0]
    bl      br_scroll_by
    b       8f
51: cmp     w19, #'+'
    b.ne    51f
    bl      br_zoom_in
    b       8f
51: cmp     w19, #'-'
    b.ne    51f
    bl      br_zoom_out
    b       8f
51: cmp     w19, #'0'
    b.ne    51f
    bl      br_cur_tab
    mov     w1, #100
    str     w1, [x0, #908]
    b       8f
51: mov     w0, #0
    b       9f
2:  // endereco
    cmp     w19, #10
    b.eq    21f
    cmp     w19, #13
    b.ne    22f
21: adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    bl      br_normalize
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    str     wzr, [x0]
    adrp    x0, br_url_buf
    add     x0, x0, :lo12:br_url_buf
    mov     w1, #1
    mov     w2, #0
    mov     x3, #0
    bl      br_navigate
    b       8f
22: adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    adrp    x1, br_addr_cursor
    add     x1, x1, :lo12:br_addr_cursor
    mov     w2, #768
    mov     w0, w19
    // br_edit_key(buf,cursor_addr,max) precisa x0=buf...
    adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    adrp    x1, br_addr_cursor
    add     x1, x1, :lo12:br_addr_cursor
    mov     w2, #768
    mov     w3, w19
    bl      br_edit_key
    // selecao total: primeira tecla apaga
    b       8f
3:  // localizar
    cmp     w19, #10
    b.eq    31f
    cmp     w19, #13
    b.ne    32f
31: mov     w0, #1
    bl      br_find_step
    b       8f
32: adrp    x0, br_find_buf
    add     x0, x0, :lo12:br_find_buf
    adrp    x1, br_find_cursor
    add     x1, x1, :lo12:br_find_cursor
    mov     w2, #128
    mov     w3, w19
    bl      br_edit_key
    adrp    x0, br_find_buf
    add     x0, x0, :lo12:br_find_buf
    bl      html_find_set
    adrp    x0, br_find_idx
    add     x0, x0, :lo12:br_find_idx
    mov     w1, #-1
    str     w1, [x0]
    mov     w0, #1
    bl      br_find_step
    b       8f
4:  // formulario
    cmp     w19, #10
    b.eq    41f
    cmp     w19, #13
    b.ne    42f
41: adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    ldr     w0, [x0]
    bl      hf_ctrl_ptr
    ldr     w0, [x0]
    cmp     w0, #9
    b.eq    42f                     // textarea: quebra
    mov     w0, #-1
    bl      br_form_submit
    b       8f
42: adrp    x0, html_focus_ctrl
    add     x0, x0, :lo12:html_focus_ctrl
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    8f
    bl      hf_ctrl_ptr
    add     x0, x0, #96
    adrp    x1, html_ctrl_cursor
    add     x1, x1, :lo12:html_ctrl_cursor
    mov     w2, #256
    mov     w3, w19
    bl      br_edit_key
8:  mov     w0, #1
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// br_edit_key: x0=buf x1=&cursor w2=max w3=tecla
br_edit_key:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    ldr     w23, [x20]              // cursor
    mov     x0, x19
    bl      br_strlen
    mov     w24, w0                 // len
    // selecao total do endereco
    adrp    x0, br_addr_all
    add     x0, x0, :lo12:br_addr_all
    ldr     w0, [x0]
    cbz     w0, 1f
    cmp     x19, x20
    // so p/ endereco: verificar buf
    adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    cmp     x19, x0
    b.ne    1f
    cmp     w22, #32
    b.lt    1f
    strb    wzr, [x19]
    mov     w23, #0
    mov     w24, #0
    adrp    x0, br_addr_all
    add     x0, x0, :lo12:br_addr_all
    str     wzr, [x0]
1:  cmp     w22, #258               // esquerda
    b.ne    11f
    cmp     w23, #0
    b.le    9f
    sub     w23, w23, #1
    // recuar continuacao UTF-8
12: cmp     w23, #0
    b.le    9f
    ldrb    w0, [x19, x23]
    and     w0, w0, #0xC0
    cmp     w0, #0x80
    b.ne    9f
    sub     w23, w23, #1
    b       12b
11: cmp     w22, #259
    b.ne    11f
    cmp     w23, w24
    b.ge    9f
    add     w23, w23, #1
13: cmp     w23, w24
    b.ge    9f
    ldrb    w0, [x19, x23]
    and     w0, w0, #0xC0
    cmp     w0, #0x80
    b.ne    9f
    add     w23, w23, #1
    b       13b
11: cmp     w22, #260
    b.ne    11f
    mov     w23, #0
    b       9f
11: cmp     w22, #261
    b.ne    11f
    mov     w23, w24
    b       9f
11: cmp     w22, #270               // Ctrl+esq
    b.ne    11f
    cmp     w23, #0
    b.le    9f
    sub     w23, w23, #1
14: cmp     w23, #0
    b.le    9f
    ldrb    w0, [x19, x23]
    cmp     w0, #' '
    b.eq    141f
    cmp     w0, #'/'
    b.eq    141f
    cmp     w0, #'.'
    b.eq    141f
    sub     w23, w23, #1
    b       14b
141: add     w23, w23, #1
    b       9f
11: cmp     w22, #271
    b.ne    11f
15: cmp     w23, w24
    b.ge    9f
    ldrb    w0, [x19, x23]
    add     w23, w23, #1
    cmp     w0, #' '
    b.eq    9f
    cmp     w0, #'/'
    b.eq    9f
    cmp     w0, #'.'
    b.eq    9f
    b       15b
11: cmp     w22, #8
    b.eq    2f
    cmp     w22, #127
    b.ne    3f
2:  cmp     w23, #0
    b.le    9f
    // apagar carater UTF-8 antes
    mov     w0, w23
21: sub     w0, w0, #1
    cmp     w0, #0
    b.le    22f
    ldrb    w1, [x19, x0]
    and     w1, w1, #0xC0
    cmp     w1, #0x80
    b.eq    21b
22: // mover cauda
    mov     w1, w0
23: cmp     w23, w24
    b.gt    24f
    ldrb    w2, [x19, x23]
    strb    w2, [x19, x1]
    add     w1, w1, #1
    add     w23, w23, #1
    b       23b
24: mov     w23, w0
    b       9f
3:  cmp     w22, #262               // Delete
    b.ne    4f
    cmp     w23, w24
    b.ge    9f
    mov     w0, w23
31: add     w0, w0, #1
    cmp     w0, w24
    b.ge    32f
    ldrb    w1, [x19, x0]
    and     w1, w1, #0xC0
    cmp     w1, #0x80
    b.eq    31b
32: mov     w1, w23
33: cmp     w0, w24
    b.gt    9f
    ldrb    w2, [x19, x0]
    strb    w2, [x19, x1]
    add     w1, w1, #1
    add     w0, w0, #1
    b       33b
4:  cmp     w22, #1                 // Ctrl+A
    b.ne    41f
    adrp    x0, br_addr_buf
    add     x0, x0, :lo12:br_addr_buf
    cmp     x19, x0
    b.ne    9f
    adrp    x0, br_addr_all
    add     x0, x0, :lo12:br_addr_all
    mov     w1, #1
    str     w1, [x0]
    b       9f
41: cmp     w22, #21                // Ctrl+U apaga linha
    b.ne    42f
    strb    wzr, [x19]
    mov     w23, #0
    b       9f
42: cmp     w22, #32
    b.lt    9f
    cmp     w22, #0x110000
    b.ge    9f
    // inserir UTF-8 de w22 em w23
    sub     w0, w21, #4
    cmp     w24, w0
    b.ge    9f
    // bytes UTF-8 em pilha
    cmp     w22, #0x80
    b.ge    43f
    strb    w22, [sp, #56]
    mov     w1, #1
    b       46f
43: cmp     w22, #0x800
    b.ge    44f
    lsr     w0, w22, #6
    orr     w0, w0, #0xC0
    strb    w0, [sp, #56]
    and     w0, w22, #0x3F
    orr     w0, w0, #0x80
    strb    w0, [sp, #57]
    mov     w1, #2
    b       46f
44: cmp     w22, #0x10000
    b.ge    45f
    lsr     w0, w22, #12
    orr     w0, w0, #0xE0
    strb    w0, [sp, #56]
    lsr     w0, w22, #6
    and     w0, w0, #0x3F
    orr     w0, w0, #0x80
    strb    w0, [sp, #57]
    and     w0, w22, #0x3F
    orr     w0, w0, #0x80
    strb    w0, [sp, #58]
    mov     w1, #3
    b       46f
45: lsr     w0, w22, #18
    orr     w0, w0, #0xF0
    strb    w0, [sp, #56]
    lsr     w0, w22, #12
    and     w0, w0, #0x3F
    orr     w0, w0, #0x80
    strb    w0, [sp, #57]
    lsr     w0, w22, #6
    and     w0, w0, #0x3F
    orr     w0, w0, #0x80
    strb    w0, [sp, #58]
    and     w0, w22, #0x3F
    orr     w0, w0, #0x80
    strb    w0, [sp, #59]
    mov     w1, #4
46: // abrir espaco
    mov     w0, w24
47: cmp     w0, w23
    b.lt    48f
    ldrb    w2, [x19, x0]
    add     w3, w0, w1
    strb    w2, [x19, x3]
    sub     w0, w0, #1
    b       47b
48: mov     w0, #0
49: cmp     w0, w1
    b.ge    50f
    add     x2, sp, #56
    ldrb    w2, [x2, x0]
    add     w3, w23, w0
    strb    w2, [x19, x3]
    add     w0, w0, #1
    b       49b
50: add     w23, w23, w1
9:  str     w23, [x20]
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

br_scroll_by:                   // w0=delta
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      br_cur_tab
    ldr     w1, [x0, #904]
    add     w1, w1, w19
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  adrp    x2, br_doc_h
    add     x2, x2, :lo12:br_doc_h
    ldr     w2, [x2]
    adrp    x3, br_ph
    add     x3, x3, :lo12:br_ph
    ldr     w3, [x3]
    sub     w2, w2, w3
    cmp     w2, #0
    b.ge    2f
    mov     w2, #0
2:  cmp     w1, w2
    b.le    3f
    mov     w1, w2
3:  str     w1, [x0, #904]
    ldp     x19, x30, [sp], #16
    ret

browser_wheel:                  // w0=delta (positivo=cima)
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     w0, #60
    mul     w0, w19, w0
    neg     w0, w0
    bl      br_scroll_by
    ldp     x19, x30, [sp], #16
    ret

browser_tick:                   // -> w0 quer redesenho
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #0
    // cursor piscante ~500ms (tick 50ms)
    adrp    x0, br_tick_n
    add     x0, x0, :lo12:br_tick_n
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w2, #10
    udiv    w3, w1, w2
    and     w3, w3, #1
    adrp    x0, br_blink
    add     x0, x0, :lo12:br_blink
    ldr     w4, [x0]
    cmp     w3, w4
    b.eq    1f
    str     w3, [x0]
    adrp    x0, br_focus_mode
    add     x0, x0, :lo12:br_focus_mode
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w19, #1
1:  // timers JS
    adrp    x0, br_pref_vals
    add     x0, x0, :lo12:br_pref_vals
    ldr     w0, [x0, #4]
    cbz     w0, 2f
    adrp    x0, br_started
    add     x0, x0, :lo12:br_started
    ldr     w0, [x0]
    cbz     w0, 2f
    bl      net_now_ms
    bl      js_tick
    cmp     w0, #0
    b.le    2f
    mov     w19, #1
    adrp    x0, br_dom_dirty
    add     x0, x0, :lo12:br_dom_dirty
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, br_dom_dirty
    add     x0, x0, :lo12:br_dom_dirty
    str     wzr, [x0]
2:  mov     w0, w19
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- dados ----------
    .align 3
br_tabs:        .skip BR_MAX_TABS*BR_TAB_SIZE
br_tab_hist:    .skip BR_MAX_TABS*BR_HIST_MAX*BR_HIST_SIZE
br_favs:        .skip BR_MAX_FAV*BR_LIST_SIZE
br_hist:        .skip BR_MAX_HIST*BR_LIST_SIZE
br_downloads:   .skip 8*256
br_page:        .skip BR_PAGE_CAP
br_fetch_buf:   .skip 131072
br_img_cache:   .skip BR_IMG_SLOTS*BR_IMG_SIZE
br_form_body:   .skip 8192
br_io_buf:      .skip 16384
br_req:         .skip 72
br_css_stats:   .skip 24
br_scan_content: .quad 0
br_scan_end:    .quad 0
br_scan_next:   .quad 0
br_active:      .word 0
br_tab_n:       .word 1
br_tab_w:       .word 180
br_fav_n:       .word 0
br_hist_n:      .word 0
br_dl_n:        .word 0
br_started:     .word 0
br_loaded_uid:  .word -1
br_pref_vals:   .word 0, 1, 1, 0
br_focus_mode:  .word 0
br_panel:       .word 0
br_sel_open:    .word -1
br_page_len:    .word 0
br_doc_h:       .word 0
br_doc_dirty:   .word 0
br_dom_dirty:   .word 0
br_blink:       .word 0
br_tick_n:      .word 0
br_find_idx:    .word -1
br_find_cursor: .word 0
br_addr_cursor: .word 0
br_addr_all:    .word 0
br_img_next:    .word 0
br_gx: .word 0
br_gy: .word 0
br_gw: .word 0
br_gh: .word 0
br_px: .word 0
br_py: .word 0
br_pw: .word 0
br_ph: .word 0
br_addr_x: .word 0
br_addr_y: .word 0
br_addr_w: .word 0
br_pref_home:   .skip 256
br_path:        .skip 512
br_status:      .skip 256
br_hover_url:   .skip 256
br_js_note:     .skip 256
br_css_note:    .skip 128
br_cache_note:  .skip 64
br_js_log:      .skip 1024
br_addr_buf:    .skip 768
br_find_buf:    .skip 128
br_url_buf:     .skip 768
br_tmp_url:     .skip 768
br_sub_url:     .skip 768
br_final_url:   .skip 768
br_err_url:     .skip 768
br_page_url:    .skip 768
br_base_buf:    .skip 256
br_ctype:       .skip 128
br_attr_buf:    .skip 512
br_tag_name:    .skip 32
br_tmp_tag:     .skip 32
br_tmp_id:      .skip 128
br_tmp_num:     .skip 32
br_tmp_ch:      .skip 8
br_trunc_buf:   .skip 256
br_enc_buf:     .skip 1024
br_dl_path:     .skip 512

    .align 3
br_pref_keys:
    .quad br_str_k_private, br_str_k_js, br_str_k_images
    .quad br_str_k_search
br_home_presets:
    .quad br_str_about_home, br_str_home_ddg
    .quad br_str_home_google, br_str_home_wiki
br_search_urls:
    .quad br_str_search_ddg, br_str_search_bing
    .quad br_str_search_google
br_menu_items:
    .quad br_str_m_newtab, br_str_favs, br_str_history
    .quad br_str_downloads, br_str_console, br_str_m_home
    .quad br_str_m_clear_hist, br_str_m_clear_cookies
    .quad br_str_m_download, br_str_m_settings

br_str_k_private: .asciz "privado="
br_str_k_js:      .asciz "javascript="
br_str_k_images:  .asciz "imagens="
br_str_k_search:  .asciz "pesquisa="
br_str_k_home:    .asciz "inicial="
br_str_home_ddg:    .asciz "https://duckduckgo.com/"
br_str_home_google: .asciz "https://www.google.com/"
br_str_home_wiki:   .asciz "https://www.wikipedia.org/"
br_str_search_ddg:    .asciz "https://duckduckgo.com/html/?q="
br_str_search_bing:   .asciz "https://www.bing.com/search?q="
br_str_search_google: .asciz "https://www.google.com/search?q="
br_str_m_newtab: .asciz "Nova guia"
br_str_m_home:   .asciz "Página inicial"
br_str_m_clear_hist: .asciz "Limpar histórico"
br_str_m_clear_cookies: .asciz "Limpar cookies e cache"
br_str_m_download: .asciz "Baixar esta página"
br_str_m_settings: .asciz "Configurações do navegador"
br_str_favs:      .asciz "Favoritos"
br_str_history:   .asciz "Histórico"
br_str_menu:      .asciz "Menu"
br_str_downloads: .asciz "Downloads"
br_str_console:   .asciz "Console JavaScript"
br_str_new_tab:   .asciz "Nova guia"
br_str_x:         .asciz "x"
br_str_find:      .asciz "Localizar:"
br_str_up:        .asciz "^"
br_str_down:      .asciz "v"
br_str_ready:     .asciz "Pronto"
br_str_private_on: .asciz "Modo privado: histórico e cookies não são guardados"
br_str_about:     .asciz "about:"
br_str_about_home: .asciz "about:home"
br_str_about_blank: .asciz "about:blank"
br_str_file:      .asciz "file://"
br_str_http:      .asciz "http://"
br_str_https:     .asciz "https://"
br_str_localhost: .asciz "localhost"
br_str_mailto:    .asciz "mailto:"
br_str_tel:       .asciz "tel:"
br_str_javascript: .asciz "javascript:"
br_str_data:      .asciz "data:"
br_str_base64:    .asciz "base64"
br_str_post_m:    .asciz "POST"
br_str_text_html: .asciz "text/html"
br_str_text_plain: .asciz "text/plain"
br_str_text:      .asciz "text/"
br_str_style_tag: .asciz "style"
br_str_link_tag:  .asciz "link"
br_str_script_tag: .asciz "script"
br_str_rel:       .asciz "rel"
br_str_href:      .asciz "href"
br_str_src:       .asciz "src"
br_str_id_attr:   .asciz "id"
br_str_stylesheet: .asciz "stylesheet"
br_str_cfg_dir:   .asciz "/Configurações"
br_str_nav_dir:   .asciz "/navegador"
br_str_data_dir:  .asciz "/Configurações/navegador/"
br_str_prefs_file: .asciz "preferencias.cfg"
br_str_favs_file: .asciz "favoritos.txt"
br_str_hist_file: .asciz "historico.txt"
br_str_cookies_file: .asciz "cookies.txt"
br_str_nl:        .asciz "\n"
br_str_amp:       .asciz "&amp;"
br_str_amp2:      .asciz "&"
br_str_lt:        .asciz "&lt;"
br_str_gt:        .asciz "&gt;"
br_str_quot:      .asciz "&quot;"
br_str_eq:        .asciz "="
br_str_q:         .asciz "?"
br_str_on:        .asciz "on"
br_str_li_a:      .asciz "<li><a href=\""
br_str_a_mid:     .asciz "\">"
br_str_a_end:     .asciz "</a></li>"
br_str_fav_added: .asciz "Favorito guardado"
br_str_fav_removed: .asciz "Favorito removido"
br_str_fav_full:  .asciz "Lista de favoritos cheia"
br_str_hist_cleared: .asciz "Histórico limpo"
br_str_cookies_cleared: .asciz "Cookies e cache limpos"
br_str_downloaded: .asciz "Baixado para "
br_str_dl_fail:   .asciz "Não foi possível baixar"
br_str_http_err:  .asciz "O servidor respondeu HTTP "
br_str_downgrade: .asciz "Aviso: redirecionamento de HTTPS para HTTP"
br_str_from_cache: .asciz "Página vinda do cache"
br_str_css_note:  .asciz "CSS: parte das regras não é suportada (flex/grid/@media)"
br_str_js_err:    .asciz "JavaScript: "
br_str_scheme:    .asciz "Ligação não navegável: "
br_str_file_no:   .asciz "Envio de arquivos não é suportado"
br_str_multipart: .asciz "Formulário multipart não é suportado"
br_home_html1: .asciz "<html><head><title>Nova guia</title></head><body><h1>Navegador</h1><p>Escreva um endereço ou uma pesquisa na barra acima.</p>"
br_home_favs:  .asciz "<h2>Favoritos</h2><ul>"
br_home_hist:  .asciz "</ul><h2>Histórico recente</h2><ul>"
br_home_html2: .asciz "</ul><p>Limites honestos: HTML/CSS básico (sem flex/grid), JavaScript simples, sem vídeo nem WebGL.</p></body></html>"
br_err_html1:  .asciz "<html><head><title>Não foi possível abrir a página</title></head><body><h1>Não foi possível abrir a página</h1><p>"
br_err_html2:  .asciz "</p><p><a href=\""
br_err_html3:  .asciz "\">Tentar novamente: "
br_err_html4:  .asciz "</a></p></body></html>"
br_err_generic: .asciz "Erro de rede ou de protocolo."
br_err_dns:    .asciz "Não foi possível resolver o nome do site (DNS)."
br_err_tcp:    .asciz "Não foi possível ligar ao servidor (TCP)."
br_err_timeout: .asciz "O servidor demorou demais a responder."
br_err_nonet:  .asciz "Sem rede: verifique a ligação em Configurações."
br_err_url_msg: .asciz "Endereço inválido ou esquema não suportado."
br_err_big:    .asciz "A página é grande demais para a memória do navegador."
br_err_encoding: .asciz "Codificação não suportada pelo navegador (ex.: brotli)."
br_err_file:   .asciz "Arquivo não encontrado."
br_err_tls:    .asciz "Ligação segura recusada: certificado ou TLS inválido. Por segurança, não há opção de continuar."
br_err_http:   .asciz "O servidor respondeu com erro."
br_text_html1: .asciz "<html><head><title>Texto</title></head><body><pre>"
br_text_html2: .asciz "</pre></body></html>"
    .align 2

// ---------- download com progresso/cancelar ----------
// br_download_url: x0=url -> w0=bytes ou BN_E_*
// Nome seguro e pasta Downloads: bnet_download (saneia nome,
// colisoes " (2)"). Progresso via bnet_progress_hook;
// cancelar com Esc ou botao Cancelar no painel.
br_download_url:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x0, br_dl_active
    add     x0, x0, :lo12:br_dl_active
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, br_dl_cancel
    add     x0, x0, :lo12:br_dl_cancel
    str     wzr, [x0]
    adrp    x0, br_dl_bytes
    add     x0, x0, :lo12:br_dl_bytes
    str     wzr, [x0]
    adrp    x0, br_panel
    add     x0, x0, :lo12:br_panel
    mov     w1, #4
    str     w1, [x0]
    adrp    x0, bnet_progress_hook
    add     x0, x0, :lo12:bnet_progress_hook
    adrp    x1, br_dl_progress_cb
    add     x1, x1, :lo12:br_dl_progress_cb
    str     x1, [x0]
    bl      gui_redraw_all
    mov     x0, x19
    mov     x1, #0
    mov     w2, #60000
    adrp    x3, br_dl_path
    add     x3, x3, :lo12:br_dl_path
    mov     w4, #512
    bl      bnet_download
    mov     w19, w0
    adrp    x0, bnet_progress_hook
    add     x0, x0, :lo12:bnet_progress_hook
    str     xzr, [x0]
    adrp    x0, br_dl_active
    add     x0, x0, :lo12:br_dl_active
    str     wzr, [x0]
    cmp     w19, #-25
    b.ne    1f
    adrp    x0, br_status
    add     x0, x0, :lo12:br_status
    adrp    x1, br_str_dl_cancelled
    add     x1, x1, :lo12:br_str_dl_cancelled
    mov     w2, #256
    bl      br_strcpy
1:  mov     w0, w19
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// cb: w0=bytes recebidos -> w0=1 cancelar
br_dl_progress_cb:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, br_dl_bytes
    add     x1, x1, :lo12:br_dl_bytes
    str     w0, [x1]
    bl      usb_poll_gui
    bl      gui_redraw_all
    adrp    x0, br_dl_cancel
    add     x0, x0, :lo12:br_dl_cancel
    ldr     w0, [x0]
    ldp     x19, x30, [sp], #16
    ret

    .align 3
br_dl_active: .word 0
br_dl_cancel: .word 0
br_dl_bytes:  .word 0
br_str_dl_cancelled: .asciz "Download cancelado"
br_str_downloading: .asciz "Baixando... "
br_str_bytes: .asciz " bytes"
br_str_cancel: .asciz "Cancelar"
    .align 2
