.section .text,"ax",@progbits
// ============================================================
// Fontes selecionaveis + instalacao de fontes TTF/OTF (v0.8)
// Desenvolvido por tiagoclc.
//
// 10 familias livres incluidas (fonts_data.inc, gerado por
// tools/make_fonts.py; licencas em licences/): DejaVu Sans
// (padrao), Carlito (metrica da Calibri), Liberation Sans
// (Arial), Liberation Serif (Times), DejaVu Serif, DejaVu
// Sans Mono, Liberation Mono, Noto Sans, Noto Serif, Lato.
// Cada estilo e um subset TrueType (glyf) latino + acentos
// pt-BR; o mesmo parser/rasterizador serve as fontes
// instaladas pelo utilizador. Tamanhos 8..64 px (em),
// metricas reais por glifo (hmtx), anti-serrilha por
// cobertura de varredura (4 sub-linhas, cobertura horizontal
// exata) e cache de glifos rasterizados (arena 1 MiB, 320
// posicoes; ao encher, a arena reinicia e a cache invalida).
//
// Negrito/italico: reais quando a familia tem o estilo.
// DejaVu Sans e DejaVu Serif nao tem italico no ambiente:
// italico sintetizado por inclinacao (shear de 1/4) e
// marcado como sintetico em font_has_style. Fonte instalada
// de um so estilo: negrito sintetizado por dilatacao
// horizontal de 1 px, italico por inclinacao.
//
// Fontes instaladas: arquivos .ttf/.otf com contornos glyf
// (TrueType e OpenType-glyf) em /Sistema/Fontes, ate 8
// residentes (arquivo ate 1 MiB, pool de 4 MiB em BSS).
// OTF/CFF (contornos CFF/CFF2), TTC e WOFF/WOFF2 NAO sao
// suportados: o parser devolve erro claro (font_error_str)
// e nada e instalado nem desenhado fingindo suporte.
// cmap formatos 4 e 12; glifos simples e compostos
// (escala, escala X/Y, matriz 2x2, deslocamento XY).
// Sem hinting (instrucoes TrueType ignoradas), sem kerning
// nem ligaduras: avancos sao os de hmtx.
//
// ------------------------------------------------------------
// API PUBLICA (integracao: gui.S/apps.S/settings.S/files.S)
//
// Identificacao: id 0..9 = incluidas; id >=10 = instaladas
// (ordem da varredura de /Sistema/Fontes; ids de instaladas
// podem mudar apos instalar/remover - guarde o NOME, nao o
// id, nas preferencias). Estilo: bit0 negrito, bit1 italico.
// Tamanho: px do em (12 pequeno, 15 corpo, 21 titulo sao
// os papeis da interface atual). Texto: ASCII, Latin-1 cru
// ou UTF-8 (2-4 bytes) - acentos pt-BR nos tres formatos.
//
//   font_count            -> w0 total (incluidas+instaladas)
//   font_name             w0=id -> x0 nome da familia
//   font_style_name       w0=id -> x0 estilo ("Bold", ...;
//                           incluidas: resumo dos estilos)
//   font_licence_name     w0=id -> x0 licenca/resumo
//   font_is_mono          w0=id -> w0 0/1
//   font_is_installed     w0=id -> w0 0/1
//   font_has_style        w0=id w1=estilo -> w0 2 real,
//                           1 sintetizado, 0 nao tem
//   font_measure          x0=str w1=id w2=tam w3=estilo
//                           -> w0 largura px (metricas reais)
//   font_ascent           w0=id w1=tam w2=estilo -> w0 px
//   font_line_height      w0=id w1=tam w2=estilo -> w0 px
//   font_draw             w0=x w1=y(topo) x2=str w3=cor
//                           w4=id w5=tam w6=estilo -> w0 largura
//   font_draw_baseline    igual, w1 = linha de base
//   font_draw_fit         como font_draw + w7=largura max;
//                           corta com reticencias se nao couber
//                           (layouts nao quebram com fonte larga)
//   font_render_glyph     w0=id w1=tam w2=estilo w3=codepoint
//                           x4=buf alfa w5=max -> w0=w w1=h
//                           w2=avanco*256 w3=xoff w4=ytopo
//                           (relativo a linha de base)
//   font_draw_preview     w0=x w1=y w2=id w3=cor -> previa
//                           "Ag" + acentos + digitos a 15px
//   font_draw_selector    w0=x w1=y w2=largura w3=id sel.
//                           w4=primeira linha w5=linhas
//                           -> w0 altura total (linhas de 34px;
//                           clique: linha=(my-y)/34 + primeira)
//   font_cache_clear / font_cache_stats x0=out(4 words)
//
// Fonte da interface (Configuracoes > Aparencia):
//   font_ui_id (word), font_ui_set w0=id, font_ui_get -> w0
//   font_ui_set_by_name   x0=nome -> w0=id ou -1 (fica 0)
//   font_ui_set_size      w0=corpo 12..18 (pequeno=corpo-3,
//                           titulo=corpo+6 negrito)
//   font_entry_info       w0=id x1=info -> enumeracao p/ UI
//   font_ui_name          -> x0 nome atual (para settings.cfg:
//                           gravar "fonte_ui=<nome>")
//   font_draw_ui_small/body/title  w0=x w1=y x2=str w3=cor
//                           (mesma assinatura de draw_text_small/
//                           draw_text_t/draw_text_title: 12/15/
//                           21-negrito na fonte da interface)
//   font_width_ui_small/body/title x0=str -> w0 largura
//   font_ui_line_height   w0=papel 0/1/2 -> w0 px
//
// Parser/instalador (Gerenciador: duplo clique .ttf/.otf):
//   font_parse_info       x0=dados x1=tamanho x2=info(128B)
//                           -> w0 codigo de erro (0=ok)
//   font_install_info     x0=caminho x1=info -> w0 erro
//                           (dialogo: familia/estilo lidos da
//                           fonte, sem instalar ainda)
//   font_install_file     x0=caminho -> w0=id novo ou -erro;
//                           cria /Sistema/Fontes se preciso,
//                           copia o arquivo e regista
//   font_scan_installed   -> w0 total; (re)le /Sistema/Fontes
//                           (arranque e apos instalar/remover;
//                           preserva a fonte da interface pelo
//                           nome, com queda para DejaVu Sans)
//   font_remove_installed w0=id -> w0 0 ou -erro (apaga o
//                           arquivo e re-varre)
//   font_installed_path   w0=id -> x0 caminho ou 0
//   font_entry_error      w0=id -> w0 erro da entrada (0=ok;
//                           ex.: CFF listado p/ poder remover)
//   font_error_str        w0=codigo -> x0 mensagem pt-BR
// Info (128B): familia[48]@0 estilo[32]@48 peso@80 italico@84
//   negrito@88 upem@92 num_glifos@96 asc@100 desc@104
//   mono@108 erro@112
// Erros: 1 formato nao reconhecido (TTC/WOFF/lixo), 2 CFF/
//   OTF sem glyf, 3 corrompido/tabelas em falta, 4 cmap nao
//   suportado, 5 arquivo grande demais (>1 MiB), 6 registro/
//   pool cheio, 7 erro de arquivo, 9 id invalido.
//
// INTEGRACAO (ganchos exatos; ver relatorio da tarefa):
//  - boot.S: .include "fonts.S" DEPOIS de gui.S (usa fb_ptr,
//    clip_*, draw_off_*, fill_rect) e depois de fs.S
//    (fs_read_path/fs_write_path/fs_mkdir/fs_list_path/
//    fs_delete_tree); chamar font_scan_installed no arranque
//    depois de fs_mount e settings_load aplicar fonte_ui.
//  - Makefile: fonts.S fonts_data.inc nas dependencias.
//  - gui.S: trocar draw_text_small/t/title e text_width*
//    pelos font_draw_ui_*/font_width_ui_* (mesma assinatura)
//    ou fazer os antigos chamarem estes; font_prop.inc pode
//    sair quando nada mais usar font_p*.
//  - Editor/Planilha/Apresentacoes: seletor com
//    font_draw_selector + tamanho (8..64) + botoes N/I;
//    desenhar/medir com font_draw/font_measure (id, tam,
//    estilo por documento/celula/slide).
//  - settings.S: seccao nova "Fontes" (sem app separado na
//    gaveta): lista incluidas+instaladas com
//    font_draw_selector/font_entry_info (origem via
//    font_is_installed), previa font_draw_preview, botao
//    "Instalar fonte" com seletor de arquivo .ttf/.otf ->
//    font_install_info mostra familia/estilo e pergunta;
//    so no Sim chama font_install_file. Remover so
//    instaladas (font_remove_installed recusa incluidas).
//    Aparencia: fonte da interface (incluidas+instaladas)
//    com previa e tamanho (font_ui_set/font_ui_set_size),
//    gravada em settings.cfg como fonte_ui=<nome> e
//    fonte_ui_tamanho=<n>, aplicada com font_ui_set_by_name
//    + font_ui_set_size; layouts usam font_measure/
//    font_draw_fit/font_ui_line_height p/ nao quebrar.
//  - files.S: extensoes ttf/otf na fm_ext_table com tipo
//    "Fonte"; duplo clique NAO instala direto: abre
//    Configuracoes > Fontes com o dialogo de instalacao
//    (font_install_info; erro mostra font_error_str).
// ============================================================

.equ FONT_BUILTIN_N, 10
.equ FONT_MAX_INSTALLED, 8
.equ FONT_POOL_SIZE, 4194304
.equ FONT_FILE_MAX, 1048576
.equ FONT_CACHE_SLOTS, 320
.equ FONT_ARENA_SIZE, 1048576
.equ FONT_BOLD, 1
.equ FONT_ITALIC, 2

// ---------- leituras big-endian ----------
fnt_be16:                           // x0=ptr -> w0
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    orr     w0, w2, w1, lsl #8
    ret
fnt_be16s:                          // x0=ptr -> w0 com sinal
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    orr     w0, w2, w1, lsl #8
    sxtw    x0, w0
    sxth    x0, w0
    ret
fnt_be32:                           // x0=ptr -> w0
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    ldrb    w3, [x0, #2]
    ldrb    w4, [x0, #3]
    orr     w0, w4, w3, lsl #8
    orr     w0, w0, w2, lsl #16
    orr     w0, w0, w1, lsl #24
    ret

// fnt_tag_eq: x0=ptr4 x1=tag(4 chars em w) -> w0 0/1
// tag empacotada: primeiro char no byte mais alto.
fnt_tag_eq:
    ldrb    w2, [x0]
    lsr     w3, w1, #24
    cmp     w2, w3
    b.ne    9f
    ldrb    w2, [x0, #1]
    lsr     w3, w1, #16
    and     w3, w3, #255
    cmp     w2, w3
    b.ne    9f
    ldrb    w2, [x0, #2]
    lsr     w3, w1, #8
    and     w3, w3, #255
    cmp     w2, w3
    b.ne    9f
    ldrb    w2, [x0, #3]
    and     w3, w1, #255
    cmp     w2, w3
    b.ne    9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// fnt_find_table: x0=dados w1=tamanho w2=tag -> x0=ptr ou 0,
// w1=comprimento da tabela. Percorre o diretorio sfnt.
fnt_find_table:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #32]
    str     x30, [sp, #40]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    cmp     w20, #12
    b.lt    9f
    add     x0, x19, #4
    bl      fnt_be16                // numTables
    mov     w22, w0
    cmp     w22, #64
    b.gt    9f
    mov     w23, #0                 // i
1:  cmp     w23, w22
    b.ge    9f
    mov     w4, #16
    mul     w4, w23, w4
    add     x0, x19, #12
    add     x0, x0, w4, uxtw        // entrada
    str     x0, [sp, #48]
    mov     w1, w21
    bl      fnt_tag_eq
    cbz     w0, 2f
    ldr     x0, [sp, #48]
    add     x0, x0, #8
    bl      fnt_be32                // offset
    mov     w23, w0                 // (be32 destroi w1-w4)
    ldr     x0, [sp, #48]
    add     x0, x0, #12
    bl      fnt_be32                // length
    mov     w1, w0
    add     w5, w23, w1
    cmp     w5, w20
    b.gt    9f                      // fora do arquivo
    add     x0, x19, w23, uxtw
    b       8f
2:  add     w23, w23, #1
    b       1b
9:  mov     x0, #0
    mov     w1, #0
8:  ldr     x30, [sp, #40]
    ldr     x23, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fnt_face_parse: x0=dados w1=tamanho -> w0 erro (0 ok).
// Preenche fnt_face_* (upem, asc, desc, tabelas, cmap).
fnt_face_parse:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, fnt_data
    add     x0, x0, :lo12:fnt_data
    str     x19, [x0]
    adrp    x0, fnt_len
    add     x0, x0, :lo12:fnt_len
    str     w20, [x0]
    cmp     w20, #12
    b.lt    ffp_bad
    // assinatura sfnt
    mov     x0, x19
    bl      fnt_be32
    mov     w21, w0
    movz    w1, #0         // TrueType 1.0
    movk    w1, #1, lsl #16
    cmp     w21, w1
    b.eq    ffp_sig_ok
    movz    w1, #30053         // 'true'
    movk    w1, #29810, lsl #16
    cmp     w21, w1
    b.eq    ffp_sig_ok
    movz    w1, #28721         // 'typ1'
    movk    w1, #29817, lsl #16
    cmp     w21, w1
    b.eq    ffp_sig_ok
    movz    w1, #21583         // 'OTTO' = CFF
    movk    w1, #20308, lsl #16
    cmp     w21, w1
    b.eq    ffp_cff
    b       ffp_bad                 // TTC/WOFF/lixo
ffp_cff:
    mov     w0, #2
    b       ffp_ret
ffp_bad:
    mov     w0, #1
    b       ffp_ret
ffp_sig_ok:
    // tabela CFF presente sem glyf tambem e erro 2 (abaixo)
    // head: unitsPerEm@18, indexToLocFormat@50, macStyle@44
    mov     x0, x19
    mov     w1, w20
    movz    w2, #24932         // head
    movk    w2, #26725, lsl #16
    bl      fnt_find_table
    cbz     x0, ffp_corrupt
    mov     x21, x0
    add     x0, x21, #18
    bl      fnt_be16
    cbz     w0, ffp_corrupt
    adrp    x1, fnt_upem
    add     x1, x1, :lo12:fnt_upem
    str     w0, [x1]
    add     x0, x21, #50
    bl      fnt_be16s
    adrp    x1, fnt_loca_fmt
    add     x1, x1, :lo12:fnt_loca_fmt
    str     w0, [x1]
    add     x0, x21, #44
    bl      fnt_be16
    adrp    x1, fnt_mac_style
    add     x1, x1, :lo12:fnt_mac_style
    str     w0, [x1]
    // maxp: numGlyphs@4
    mov     x0, x19
    mov     w1, w20
    movz    w2, #30832         // maxp
    movk    w2, #28001, lsl #16
    bl      fnt_find_table
    cbz     x0, ffp_corrupt
    add     x0, x0, #4
    bl      fnt_be16
    adrp    x1, fnt_num_glyphs
    add     x1, x1, :lo12:fnt_num_glyphs
    str     w0, [x1]
    // hhea: ascender@4 descender@6 numberOfHMetrics@34
    mov     x0, x19
    mov     w1, w20
    movz    w2, #25953         // hhea
    movk    w2, #26728, lsl #16
    bl      fnt_find_table
    cbz     x0, ffp_corrupt
    mov     x21, x0
    add     x0, x21, #4
    bl      fnt_be16s
    adrp    x1, fnt_asc
    add     x1, x1, :lo12:fnt_asc
    str     w0, [x1]
    add     x0, x21, #6
    bl      fnt_be16s
    adrp    x1, fnt_desc
    add     x1, x1, :lo12:fnt_desc
    str     w0, [x1]
    add     x0, x21, #34
    bl      fnt_be16
    adrp    x1, fnt_num_hmetrics
    add     x1, x1, :lo12:fnt_num_hmetrics
    str     w0, [x1]
    // hmtx, loca, glyf
    mov     x0, x19
    mov     w1, w20
    movz    w2, #29816         // hmtx
    movk    w2, #26733, lsl #16
    bl      fnt_find_table
    cbz     x0, ffp_corrupt
    adrp    x1, fnt_hmtx
    add     x1, x1, :lo12:fnt_hmtx
    str     x0, [x1]
    mov     x0, x19
    mov     w1, w20
    movz    w2, #25441         // loca
    movk    w2, #27759, lsl #16
    bl      fnt_find_table
    cbz     x0, ffp_corrupt
    adrp    x1, fnt_loca
    add     x1, x1, :lo12:fnt_loca
    str     x0, [x1]
    mov     x0, x19
    mov     w1, w20
    movz    w2, #31078         // glyf
    movk    w2, #26476, lsl #16
    bl      fnt_find_table
    cbnz    x0, 1f
    // sem glyf: se tem CFF/CFF2, erro claro de CFF
    mov     x0, x19
    mov     w1, w20
    movz    w2, #17952         // 'CFF '
    movk    w2, #17222, lsl #16
    bl      fnt_find_table
    cbnz    x0, ffp_cff
    mov     x0, x19
    mov     w1, w20
    movz    w2, #17970         // 'CFF2'
    movk    w2, #17222, lsl #16
    bl      fnt_find_table
    cbnz    x0, ffp_cff
    b       ffp_corrupt
1:  mov     w2, w1
    adrp    x1, fnt_glyf
    add     x1, x1, :lo12:fnt_glyf
    str     x0, [x1]
    adrp    x1, fnt_glyf_len
    add     x1, x1, :lo12:fnt_glyf_len
    str     w2, [x1]
    // cmap: escolher sub-tabela formato 12 ou 4
    mov     x0, x19
    mov     w1, w20
    movz    w2, #24944         // cmap
    movk    w2, #25453, lsl #16
    bl      fnt_find_table
    cbz     x0, ffp_corrupt
    mov     x21, x0                 // cmap base
    mov     w22, w1                 // cmap len
    add     x0, x21, #2
    bl      fnt_be16                // numTables
    mov     w3, w0
    cmp     w3, #32
    b.gt    ffp_corrupt
    adrp    x0, fnt_cmap_sub
    add     x0, x0, :lo12:fnt_cmap_sub
    str     xzr, [x0]
    adrp    x0, fnt_cmap_fmt
    add     x0, x0, :lo12:fnt_cmap_fmt
    str     wzr, [x0]
    str     wzr, [sp, #44]          // i
    str     w3, [sp, #40]
ffp_cmap_loop:
    ldr     w3, [sp, #40]
    ldr     w4, [sp, #44]
    cmp     w4, w3
    b.ge    ffp_cmap_done
    mov     w5, #8
    mul     w5, w4, w5
    add     x0, x21, #4
    add     x0, x0, w5, uxtw        // registro
    str     x0, [sp, #48]
    bl      fnt_be16                // platformID
    mov     w6, w0
    ldr     x0, [sp, #48]
    add     x0, x0, #2
    bl      fnt_be16                // encodingID
    mov     w7, w0
    ldr     x0, [sp, #48]
    add     x0, x0, #4
    bl      fnt_be32                // offset
    cmp     w0, w22
    b.ge    ffp_cmap_next
    add     x8, x21, w0, uxtw       // sub-tabela
    str     x8, [sp, #56]
    mov     x0, x8
    bl      fnt_be16                // formato
    cmp     w0, #12
    b.eq    ffp_cmap_take12
    cmp     w0, #4
    b.ne    ffp_cmap_next
    // formato 4: aceitar (3,1) ou (0,*); guardar se nao houver
    cmp     w6, #3
    b.eq    1f
    cbnz    w6, ffp_cmap_next
1:  adrp    x0, fnt_cmap_fmt
    add     x0, x0, :lo12:fnt_cmap_fmt
    ldr     w0, [x0]
    cbnz    w0, ffp_cmap_next       // ja temos uma
    adrp    x0, fnt_cmap_sub
    add     x0, x0, :lo12:fnt_cmap_sub
    ldr     x8, [sp, #56]
    str     x8, [x0]
    adrp    x0, fnt_cmap_fmt
    add     x0, x0, :lo12:fnt_cmap_fmt
    mov     w1, #4
    str     w1, [x0]
    b       ffp_cmap_next
ffp_cmap_take12:
    cmp     w6, #3
    b.eq    1f
    cbnz    w6, ffp_cmap_next
1:  adrp    x0, fnt_cmap_sub
    add     x0, x0, :lo12:fnt_cmap_sub
    ldr     x8, [sp, #56]
    str     x8, [x0]
    adrp    x0, fnt_cmap_fmt
    add     x0, x0, :lo12:fnt_cmap_fmt
    mov     w1, #12
    str     w1, [x0]
    b       ffp_cmap_done           // formato 12 e o melhor
ffp_cmap_next:
    ldr     w4, [sp, #44]
    add     w4, w4, #1
    str     w4, [sp, #44]
    b       ffp_cmap_loop
ffp_cmap_done:
    adrp    x0, fnt_cmap_fmt
    add     x0, x0, :lo12:fnt_cmap_fmt
    ldr     w0, [x0]
    cbz     w0, ffp_cmap_err
    mov     w0, #0
    b       ffp_ret
ffp_cmap_err:
    mov     w0, #4
    b       ffp_ret
ffp_corrupt:
    mov     w0, #3
ffp_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fnt_cmap_lookup: w0=codepoint -> w0=gid (0 se nao houver)
// Requer fnt_face_parse feito.
fnt_cmap_lookup:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, fnt_cmap_sub
    add     x0, x0, :lo12:fnt_cmap_sub
    ldr     x20, [x0]
    cbz     x20, fcl_zero
    adrp    x0, fnt_cmap_fmt
    add     x0, x0, :lo12:fnt_cmap_fmt
    ldr     w0, [x0]
    cmp     w0, #12
    b.eq    fcl_12
    // ---- formato 4 ----
    mov     w9, #0xFFFF
    cmp     w19, w9
    b.gt    fcl_zero
    add     x0, x20, #6
    bl      fnt_be16                // segCountX2
    lsr     w21, w0, #1             // segCount
    // endCode @14, reserved, startCode, idDelta, idRangeOffset
    mov     w3, #0                  // i
fcl4_loop:
    cmp     w3, w21
    b.ge    fcl_zero
    add     x0, x20, #14
    add     x0, x0, w3, uxtw #1
    bl      fnt_be16                // endCode[i]
    cmp     w19, w0
    b.le    fcl4_found
    add     w3, w3, #1
    b       fcl4_loop
fcl4_found:
    // startCode = 14 + 2*seg + 2
    mov     w4, #14
    add     w4, w4, w21, lsl #1
    add     w4, w4, #2
    add     x0, x20, w4, uxtw
    add     x0, x0, w3, uxtw #1
    bl      fnt_be16                // startCode[i]
    cmp     w19, w0
    b.lt    fcl_zero
    mov     w22, w0                 // start
    // idDelta = startCode + 2*seg
    add     w4, w4, w21, lsl #1
    add     x0, x20, w4, uxtw
    add     x0, x0, w3, uxtw #1
    str     x0, [sp, #40]
    bl      fnt_be16s               // idDelta[i]
    mov     w5, w0
    // idRangeOffset = idDelta + 2*seg
    add     w4, w4, w21, lsl #1
    add     x0, x20, w4, uxtw
    add     x0, x0, w3, uxtw #1
    str     x0, [sp, #40]           // &idRangeOffset[i]
    bl      fnt_be16
    cbz     w0, fcl4_delta
    // gid = *(idRangeOffset[i] + 2*(cp-start) + &idRangeOffset[i])
    sub     w6, w19, w22
    add     w0, w0, w6, lsl #1
    ldr     x1, [sp, #40]
    add     x0, x1, w0, uxtw
    bl      fnt_be16
    cbz     w0, fcl_zero
    add     w0, w0, w5
    and     w0, w0, #0xFFFF
    b       fcl_ret
fcl4_delta:
    add     w0, w19, w5
    and     w0, w0, #0xFFFF
    b       fcl_ret
    // ---- formato 12 ----
fcl_12:
    add     x0, x20, #12
    bl      fnt_be32                // nGroups
    str     wzr, [sp, #40]          // lo
    sub     w0, w0, #1
    str     w0, [sp, #44]           // hi
fcl12_loop:
    ldr     w3, [sp, #40]
    ldr     w4, [sp, #44]
    cmp     w3, w4
    b.gt    fcl_zero
    add     w5, w3, w4
    lsr     w5, w5, #1              // mid
    str     w5, [sp, #48]
    mov     w6, #12
    mul     w6, w5, w6
    add     x21, x20, #16
    add     x21, x21, w6, uxtw      // grupo
    mov     x0, x21
    bl      fnt_be32                // startCharCode
    cmp     w19, w0
    b.lt    fcl12_left
    mov     w22, w0
    add     x0, x21, #4
    bl      fnt_be32                // endCharCode
    cmp     w19, w0
    b.gt    fcl12_right
    add     x0, x21, #8
    bl      fnt_be32                // startGlyphID
    sub     w1, w19, w22
    add     w0, w0, w1
    b       fcl_ret
fcl12_left:
    ldr     w5, [sp, #48]
    sub     w5, w5, #1
    str     w5, [sp, #44]
    b       fcl12_loop
fcl12_right:
    ldr     w5, [sp, #48]
    add     w5, w5, #1
    str     w5, [sp, #40]
    b       fcl12_loop
fcl_zero:
    mov     w0, #0
fcl_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fnt_adv_units: w0=gid -> w0 avanco em unidades da fonte
fnt_adv_units:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, fnt_num_hmetrics
    add     x0, x0, :lo12:fnt_num_hmetrics
    ldr     w0, [x0]
    cmp     w19, w0
    b.lt    1f
    sub     w19, w0, #1
    cmp     w19, #0
    b.ge    1f
    mov     w19, #0
1:  adrp    x0, fnt_hmtx
    add     x0, x0, :lo12:fnt_hmtx
    ldr     x0, [x0]
    add     x0, x0, w19, uxtw #2
    bl      fnt_be16
    ldp     x19, x30, [sp], #16
    ret

// fnt_scale256: w0=unidades w1=tamanho -> w0 px*256
// (unidades * tamanho * 256 / upem, arredondado)
fnt_scale256:
    adrp    x2, fnt_upem
    add     x2, x2, :lo12:fnt_upem
    ldr     w2, [x2]
    sxtw    x0, w0
    uxtw    x4, w1
    mul     x0, x0, x4
    lsl     x0, x0, #8
    // arredondar: somar upem/2 com o sinal de x0
    lsr     w3, w2, #1
    cmp     x0, #0
    b.ge    1f
    sub     x0, x0, w3, uxtw
    b       2f
1:  add     x0, x0, w3, uxtw
2:  uxtw    x2, w2
    sdiv    x0, x0, x2
    ret

// fnt_next_cp: x0=ptr -> w0=codepoint ou -1, x1=bytes (0=NUL)
// ASCII, Latin-1 cru e UTF-8 de 2/3/4 bytes.
fnt_next_cp:
    ldrb    w2, [x0]
    cbz     w2, 9f
    cmp     w2, #0xC2
    b.lt    8f                      // ASCII ou Latin-1 cru
    cmp     w2, #0xE0
    b.lt    2f                      // 2 bytes
    cmp     w2, #0xF0
    b.lt    3f                      // 3 bytes
    cmp     w2, #0xF8
    b.ge    8f                      // Latin-1 cru (ex.: \360)
    // 4 bytes
    ldrb    w3, [x0, #1]
    and     w4, w3, #0xC0
    cmp     w4, #0x80
    b.ne    8f
    ldrb    w4, [x0, #2]
    and     w5, w4, #0xC0
    cmp     w5, #0x80
    b.ne    8f
    ldrb    w5, [x0, #3]
    and     w6, w5, #0xC0
    cmp     w6, #0x80
    b.ne    8f
    and     w2, w2, #7
    lsl     w2, w2, #18
    and     w3, w3, #0x3F
    lsl     w3, w3, #12
    orr     w2, w2, w3
    and     w4, w4, #0x3F
    lsl     w4, w4, #6
    orr     w2, w2, w4
    and     w5, w5, #0x3F
    orr     w0, w2, w5
    mov     x1, #4
    ret
3:  ldrb    w3, [x0, #1]
    and     w4, w3, #0xC0
    cmp     w4, #0x80
    b.ne    8f
    ldrb    w4, [x0, #2]
    and     w5, w4, #0xC0
    cmp     w5, #0x80
    b.ne    8f
    and     w2, w2, #0x0F
    lsl     w2, w2, #12
    and     w3, w3, #0x3F
    lsl     w3, w3, #6
    orr     w2, w2, w3
    and     w4, w4, #0x3F
    orr     w0, w2, w4
    mov     x1, #3
    ret
2:  ldrb    w3, [x0, #1]
    and     w4, w3, #0xC0
    cmp     w4, #0x80
    b.ne    8f
    and     w2, w2, #0x1F
    lsl     w2, w2, #6
    and     w3, w3, #0x3F
    orr     w0, w2, w3
    mov     x1, #2
    ret
8:  mov     w0, w2
    mov     x1, #1
    ret
9:  mov     w0, #-1
    mov     x1, #0
    ret

// ---------- registro de instaladas / resolucao ----------
// Entrada instalada (160B): +0 quad dados +8 word tamanho
// +12 word flags (1 residente, 4 negrito, 8 italico, 16 mono)
// +16 word erro +20 word peso +24 familia[48] +72 estilo[32]
// +104 caminho[56]
fnt_inst_entry:                     // w0=id -> x0 entrada ou 0
    cmp     w0, #FONT_BUILTIN_N
    b.lt    9f
    sub     w0, w0, #FONT_BUILTIN_N
    cmp     w0, #FONT_MAX_INSTALLED
    b.ge    9f
    adrp    x1, font_installed_n
    add     x1, x1, :lo12:font_installed_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    mov     w1, #160
    mul     w0, w0, w1
    adrp    x1, font_installed
    add     x1, x1, :lo12:font_installed
    add     x0, x1, w0, uxtw
    ret
9:  mov     x0, #0
    ret

fnt_builtin_entry:                  // w0=id -> x0 entrada ou 0
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #FONT_BUILTIN_N
    b.ge    9f
    mov     w1, #88
    mul     w0, w0, w1
    adrp    x1, font_builtin_table
    add     x1, x1, :lo12:font_builtin_table
    add     x0, x1, w0, uxtw
    ret
9:  mov     x0, #0
    ret

// fnt_resolve: w0=id w1=estilo -> w0 erro (0 ok).
// Escolhe a face (estilo real ou base+sintese) e faz parse.
fnt_resolve:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // id
    and     w20, w1, #3             // estilo
    adrp    x0, fnt_shear
    add     x0, x0, :lo12:fnt_shear
    str     wzr, [x0]
    adrp    x0, fnt_fake_bold
    add     x0, x0, :lo12:fnt_fake_bold
    str     wzr, [x0]
    cmp     w19, #FONT_BUILTIN_N
    b.ge    fr_installed
    mov     w0, w19
    bl      fnt_builtin_entry
    cbz     x0, fr_bad_id
    mov     x21, x0
    // indice do estilo: 0 R, 1 B, 2 I, 3 BI
    mov     w22, w20
    add     x0, x21, #24
    add     x0, x0, w22, uxtw #4
    ldr     x1, [x0]                // ptr da face
    cbnz    x1, fr_face
    // sintetizar: BI->B+inclinacao, I->R+inclinacao, B->R+dilatacao
    cmp     w22, #3
    b.ne    1f
    adrp    x0, fnt_shear
    add     x0, x0, :lo12:fnt_shear
    mov     w1, #1
    str     w1, [x0]
    mov     w22, #1
    b       fr_pick
1:  cmp     w22, #2
    b.ne    2f
    adrp    x0, fnt_shear
    add     x0, x0, :lo12:fnt_shear
    mov     w1, #1
    str     w1, [x0]
    mov     w22, #0
    b       fr_pick
2:  adrp    x0, fnt_fake_bold
    add     x0, x0, :lo12:fnt_fake_bold
    mov     w1, #1
    str     w1, [x0]
    mov     w22, #0
fr_pick:
    add     x0, x21, #24
    add     x0, x0, w22, uxtw #4
fr_face:
    ldr     x1, [x0]
    ldr     w2, [x0, #8]
    mov     x0, x1
    mov     w1, w2
    bl      fnt_face_parse
    b       fr_ret
fr_installed:
    mov     w0, w19
    bl      fnt_inst_entry
    cbz     x0, fr_bad_id
    mov     x21, x0
    ldr     w0, [x21, #16]          // erro da entrada
    cbnz    w0, fr_ret
    ldr     w0, [x21, #12]          // flags
    tst     w0, #1
    b.eq    fr_bad_id               // nao residente
    // sintese conforme o estilo da face instalada
    tst     w20, #FONT_ITALIC
    b.eq    1f
    tst     w0, #8
    b.ne    1f
    adrp    x1, fnt_shear
    add     x1, x1, :lo12:fnt_shear
    mov     w2, #1
    str     w2, [x1]
1:  tst     w20, #FONT_BOLD
    b.eq    2f
    tst     w0, #4
    b.ne    2f
    adrp    x1, fnt_fake_bold
    add     x1, x1, :lo12:fnt_fake_bold
    mov     w2, #1
    str     w2, [x1]
2:  ldr     x0, [x21]
    ldr     w1, [x21, #8]
    bl      fnt_face_parse
    b       fr_ret
fr_bad_id:
    mov     w0, #9
fr_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- descodificar contornos glyf ----------
// Pontos em unidades da fonte (transformados), contornos
// como intervalos. fnt_decode_glyph: w0=gid, matriz
// w1=a w2=b w3=c w4=d (F2DOT14), w5=dx w6=dy, w7=profund.
fnt_decode_glyph:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // gid
    mov     w20, w1                 // a
    mov     w21, w2                 // b
    mov     w22, w3                 // c
    mov     w23, w4                 // d
    mov     w24, w5                 // dx
    mov     w25, w6                 // dy
    mov     w26, w7                 // profundidade
    cmp     w26, #4
    b.gt    fdg_ret
    adrp    x0, fnt_num_glyphs
    add     x0, x0, :lo12:fnt_num_glyphs
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    fdg_ret
    // offsets loca[gid], loca[gid+1]
    adrp    x0, fnt_loca
    add     x0, x0, :lo12:fnt_loca
    ldr     x0, [x0]
    adrp    x1, fnt_loca_fmt
    add     x1, x1, :lo12:fnt_loca_fmt
    ldr     w1, [x1]
    cbnz    w1, 1f
    add     x0, x0, w19, uxtw #1
    str     x0, [sp, #72]
    bl      fnt_be16
    lsl     w0, w0, #1
    str     w0, [sp, #80]           // inicio
    ldr     x0, [sp, #72]
    add     x0, x0, #2
    bl      fnt_be16
    lsl     w0, w0, #1
    str     w0, [sp, #84]           // fim
    b       2f
1:  add     x0, x0, w19, uxtw #2
    str     x0, [sp, #72]
    bl      fnt_be32
    str     w0, [sp, #80]
    ldr     x0, [sp, #72]
    add     x0, x0, #4
    bl      fnt_be32
    str     w0, [sp, #84]
2:  ldr     w0, [sp, #80]
    ldr     w1, [sp, #84]
    cmp     w0, w1
    b.ge    fdg_ret                 // glifo vazio (espaco)
    adrp    x2, fnt_glyf_len
    add     x2, x2, :lo12:fnt_glyf_len
    ldr     w2, [x2]
    cmp     w1, w2
    b.gt    fdg_ret                 // corrompido: nao desenha
    adrp    x0, fnt_glyf
    add     x0, x0, :lo12:fnt_glyf
    ldr     x0, [x0]
    ldr     w1, [sp, #80]
    add     x19, x0, w1, uxtw       // ptr do glifo
    mov     x0, x19
    bl      fnt_be16s               // numberOfContours
    cmp     w0, #0
    b.lt    fdg_composite
    // ---- glifo simples ----
    adrp    x1, fnt_tmp_ncont
    add     x1, x1, :lo12:fnt_tmp_ncont
    str     w0, [x1]
    cbz     w0, fdg_ret
    cmp     w0, #64
    b.gt    fdg_ret
    add     x0, x19, #10
    adrp    x1, fnt_tmp_ncont
    add     x1, x1, :lo12:fnt_tmp_ncont
    ldr     w3, [x1]
    add     x0, x0, w3, uxtw #1
    sub     x0, x0, #2
    bl      fnt_be16                // ultimo endPt
    add     w0, w0, #1
    adrp    x1, fnt_tmp_total
    add     x1, x1, :lo12:fnt_tmp_total
    str     w0, [x1]
    cmp     w0, #2048
    b.gt    fdg_ret
    adrp    x0, fnt_npts
    add     x0, x0, :lo12:fnt_npts
    ldr     w0, [x0]
    adrp    x1, fnt_tmp_total
    add     x1, x1, :lo12:fnt_tmp_total
    ldr     w1, [x1]
    add     w0, w0, w1
    cmp     w0, #2048
    b.gt    fdg_ret
    // instructionLength depois dos endPts
    adrp    x1, fnt_tmp_ncont
    add     x1, x1, :lo12:fnt_tmp_ncont
    ldr     w3, [x1]
    add     x0, x19, #10
    add     x0, x0, w3, uxtw #1
    str     x0, [sp, #72]
    bl      fnt_be16
    ldr     x1, [sp, #72]
    add     x1, x1, #2
    add     x1, x1, w0, uxtw        // flags
    adrp    x2, fnt_tmp_flags
    add     x2, x2, :lo12:fnt_tmp_flags
    mov     w3, #0
    adrp    x0, fnt_tmp_total
    add     x0, x0, :lo12:fnt_tmp_total
    ldr     w4, [x0]
fdg_flags:
    cmp     w3, w4
    b.ge    fdg_flags_done
    ldrb    w5, [x1], #1
    strb    w5, [x2, x3]
    add     w3, w3, #1
    tst     w5, #8                  // REPEAT_FLAG
    b.eq    fdg_flags
    ldrb    w6, [x1], #1
fdg_flags_rep:
    cbz     w6, fdg_flags
    cmp     w3, w4
    b.ge    fdg_flags_done
    strb    w5, [x2, x3]
    add     w3, w3, #1
    sub     w6, w6, #1
    b       fdg_flags_rep
fdg_flags_done:
    // coordenadas X (bit1 short, bit4 mesmo/positivo)
    adrp    x2, fnt_tmp_flags
    add     x2, x2, :lo12:fnt_tmp_flags
    adrp    x3, fnt_tmp_x
    add     x3, x3, :lo12:fnt_tmp_x
    mov     w4, #0
    mov     w5, #0
fdg_x:
    adrp    x0, fnt_tmp_total
    add     x0, x0, :lo12:fnt_tmp_total
    ldr     w6, [x0]
    cmp     w4, w6
    b.ge    fdg_x_done
    ldrb    w7, [x2, x4]
    tst     w7, #2
    b.eq    1f
    ldrb    w8, [x1], #1
    tst     w7, #16
    b.ne    2f
    neg     w8, w8
2:  add     w5, w5, w8
    b       3f
1:  tst     w7, #16
    b.ne    3f
    mov     x0, x1
    str     x1, [sp, #72]
    str     w4, [sp, #80]
    str     w5, [sp, #84]
    bl      fnt_be16s
    mov     w8, w0
    ldr     x1, [sp, #72]
    ldr     w4, [sp, #80]
    ldr     w5, [sp, #84]
    add     x1, x1, #2
    add     w5, w5, w8
    adrp    x2, fnt_tmp_flags
    add     x2, x2, :lo12:fnt_tmp_flags
    adrp    x3, fnt_tmp_x
    add     x3, x3, :lo12:fnt_tmp_x
3:  str     w5, [x3, x4, lsl #2]
    add     w4, w4, #1
    b       fdg_x
fdg_x_done:
    // coordenadas Y (bit2 short, bit5 mesmo/positivo)
    adrp    x2, fnt_tmp_flags
    add     x2, x2, :lo12:fnt_tmp_flags
    adrp    x3, fnt_tmp_y
    add     x3, x3, :lo12:fnt_tmp_y
    mov     w4, #0
    mov     w5, #0
fdg_y:
    adrp    x0, fnt_tmp_total
    add     x0, x0, :lo12:fnt_tmp_total
    ldr     w6, [x0]
    cmp     w4, w6
    b.ge    fdg_y_done
    ldrb    w7, [x2, x4]
    tst     w7, #4
    b.eq    1f
    ldrb    w8, [x1], #1
    tst     w7, #32
    b.ne    2f
    neg     w8, w8
2:  add     w5, w5, w8
    b       3f
1:  tst     w7, #32
    b.ne    3f
    mov     x0, x1
    str     x1, [sp, #72]
    str     w4, [sp, #80]
    str     w5, [sp, #84]
    bl      fnt_be16s
    mov     w8, w0
    ldr     x1, [sp, #72]
    ldr     w4, [sp, #80]
    ldr     w5, [sp, #84]
    add     x1, x1, #2
    add     w5, w5, w8
    adrp    x2, fnt_tmp_flags
    add     x2, x2, :lo12:fnt_tmp_flags
    adrp    x3, fnt_tmp_y
    add     x3, x3, :lo12:fnt_tmp_y
3:  str     w5, [x3, x4, lsl #2]
    add     w4, w4, #1
    b       fdg_y
fdg_y_done:
    // acrescentar pontos transformados + contornos
    adrp    x0, fnt_npts
    add     x0, x0, :lo12:fnt_npts
    ldr     w9, [x0]                // base
    mov     w4, #0
fdg_append:
    adrp    x0, fnt_tmp_total
    add     x0, x0, :lo12:fnt_tmp_total
    ldr     w6, [x0]
    cmp     w4, w6
    b.ge    fdg_append_done
    adrp    x2, fnt_tmp_x
    add     x2, x2, :lo12:fnt_tmp_x
    ldr     w7, [x2, x4, lsl #2]    // x
    adrp    x2, fnt_tmp_y
    add     x2, x2, :lo12:fnt_tmp_y
    ldr     w8, [x2, x4, lsl #2]    // y
    // X = (a*x + b*y)>>14 + dx ; Y = (c*x + d*y)>>14 + dy
    sxtw    x10, w7
    sxtw     x17, w20
    mul     x10, x10, x17
    sxtw    x11, w8
    sxtw     x17, w21
    mul     x11, x11, x17
    add     x10, x10, x11
    asr     x10, x10, #14
    add     w10, w10, w24
    sxtw    x11, w7
    sxtw     x17, w22
    mul     x11, x11, x17
    sxtw    x12, w8
    sxtw     x17, w23
    mul     x12, x12, x17
    add     x11, x11, x12
    asr     x11, x11, #14
    add     w11, w11, w25
    add     w12, w9, w4
    adrp    x2, fnt_pts_x
    add     x2, x2, :lo12:fnt_pts_x
    str     w10, [x2, x12, lsl #2]
    adrp    x2, fnt_pts_y
    add     x2, x2, :lo12:fnt_pts_y
    str     w11, [x2, x12, lsl #2]
    adrp    x2, fnt_tmp_flags
    add     x2, x2, :lo12:fnt_tmp_flags
    ldrb    w7, [x2, x4]
    and     w7, w7, #1              // on-curve
    adrp    x2, fnt_pts_on
    add     x2, x2, :lo12:fnt_pts_on
    strb    w7, [x2, x12]
    add     w4, w4, #1
    b       fdg_append
fdg_append_done:
    // contornos a partir dos endPts
    mov     w4, #0                  // i contorno
    mov     w5, #0                  // inicio relativo
fdg_cont:
    adrp    x0, fnt_tmp_ncont
    add     x0, x0, :lo12:fnt_tmp_ncont
    ldr     w6, [x0]
    cmp     w4, w6
    b.ge    fdg_cont_done
    add     x0, x19, #10
    add     x0, x0, w4, uxtw #1
    str     w4, [sp, #76]
    str     w5, [sp, #80]
    str     w9, [sp, #84]
    bl      fnt_be16                // endPt
    ldr     w4, [sp, #76]
    ldr     w5, [sp, #80]
    ldr     w9, [sp, #84]
    sub     w7, w0, w5
    add     w7, w7, #1              // pontos no contorno
    adrp    x2, fnt_ncont
    add     x2, x2, :lo12:fnt_ncont
    ldr     w8, [x2]
    cmp     w8, #64
    b.ge    fdg_cont_done
    adrp    x2, fnt_cont_start
    add     x2, x2, :lo12:fnt_cont_start
    add     w10, w9, w5
    str     w10, [x2, x8, lsl #2]
    adrp    x2, fnt_cont_count
    add     x2, x2, :lo12:fnt_cont_count
    str     w7, [x2, x8, lsl #2]
    adrp    x2, fnt_ncont
    add     x2, x2, :lo12:fnt_ncont
    add     w8, w8, #1
    str     w8, [x2]
    add     w5, w0, #1
    add     w4, w4, #1
    b       fdg_cont
fdg_cont_done:
    adrp    x0, fnt_npts
    add     x0, x0, :lo12:fnt_npts
    adrp    x1, fnt_tmp_total
    add     x1, x1, :lo12:fnt_tmp_total
    ldr     w1, [x1]
    add     w9, w9, w1
    str     w9, [x0]
    b       fdg_ret
    // ---- glifo composto ----
fdg_composite:
    add     x19, x19, #10           // componentes
fdg_comp_loop:
    mov     x0, x19
    bl      fnt_be16                // flags
    mov     w3, w0
    add     x0, x19, #2
    str     w3, [sp, #80]
    bl      fnt_be16                // gid do componente
    ldr     w3, [sp, #80]
    str     w0, [sp, #84]           // comp gid
    add     x19, x19, #4
    mov     w4, #0                  // dx comp
    mov     w5, #0                  // dy comp
    tst     w3, #1                  // ARG_1_AND_2_ARE_WORDS
    b.eq    fdg_comp_bytes
    mov     x0, x19
    str     w3, [sp, #80]
    bl      fnt_be16s
    mov     w4, w0
    add     x0, x19, #2
    bl      fnt_be16s
    mov     w5, w0
    ldr     w3, [sp, #80]
    add     x19, x19, #4
    b       fdg_comp_args_done
fdg_comp_bytes:
    ldrsb   w4, [x19]
    ldrsb   w5, [x19, #1]
    add     x19, x19, #2
fdg_comp_args_done:
    tst     w3, #2                  // ARGS_ARE_XY_VALUES
    b.ne    1f
    mov     w4, #0                  // emparelhamento de pontos:
    mov     w5, #0                  // nao suportado (ver cabecalho)
1:  str     w3, [sp, #80]
    str     w4, [sp, #88]           // dx
    str     w5, [sp, #92]           // dy
    // matriz do componente (identidade por omissao)
    mov     w6, #16384              // ma
    mov     w7, #0                  // mb
    mov     w8, #0                  // mc
    mov     w9, #16384              // md
    tst     w3, #8                  // WE_HAVE_A_SCALE
    b.eq    fdg_comp_xy_scale
    mov     x0, x19
    str     w3, [sp, #80]
    bl      fnt_be16s
    mov     w6, w0
    mov     w9, w0
    ldr     w3, [sp, #80]
    add     x19, x19, #2
    b       fdg_comp_matrix_done
fdg_comp_xy_scale:
    tst     w3, #64                 // WE_HAVE_AN_X_AND_Y_SCALE
    b.eq    fdg_comp_2x2
    mov     x0, x19
    str     w3, [sp, #80]
    bl      fnt_be16s
    mov     w6, w0
    add     x0, x19, #2
    bl      fnt_be16s
    mov     w9, w0
    ldr     w3, [sp, #80]
    add     x19, x19, #4
    b       fdg_comp_matrix_done
fdg_comp_2x2:
    tst     w3, #128                // WE_HAVE_A_TWO_BY_TWO
    b.eq    fdg_comp_matrix_done
    mov     x0, x19
    str     w3, [sp, #80]
    bl      fnt_be16s
    mov     w6, w0                  // xscale
    add     x0, x19, #2
    bl      fnt_be16s
    mov     w7, w0                  // scale01
    add     x0, x19, #4
    bl      fnt_be16s
    mov     w8, w0                  // scale10
    add     x0, x19, #6
    bl      fnt_be16s
    mov     w9, w0                  // yscale
    ldr     w3, [sp, #80]
    add     x19, x19, #8
fdg_comp_matrix_done:
    // compor: nova = pai * componente
    // a'=(a*ma+b*mc)>>14 b'=(a*mb+b*md)>>14
    // c'=(c*ma+d*mc)>>14 d'=(c*mb+d*md)>>14
    // dx'=(a*dx+b*dy)>>14+dx_pai  dy'=(c*dx+d*dy)>>14+dy_pai
    str     x19, [sp, #72]
    sxtw    x10, w20
    sxtw     x17, w6
    mul     x10, x10, x17
    sxtw    x11, w21
    sxtw     x17, w8
    mul     x11, x11, x17
    add     x10, x10, x11
    asr     w10, w10, #14
    sxtw    x11, w20
    sxtw     x17, w7
    mul     x11, x11, x17
    sxtw    x12, w21
    sxtw     x17, w9
    mul     x12, x12, x17
    add     x11, x11, x12
    asr     w11, w11, #14
    sxtw    x12, w22
    sxtw     x17, w6
    mul     x12, x12, x17
    sxtw    x13, w23
    sxtw     x17, w8
    mul     x13, x13, x17
    add     x12, x12, x13
    asr     w12, w12, #14
    sxtw    x13, w22
    sxtw     x17, w7
    mul     x13, x13, x17
    sxtw    x14, w23
    sxtw     x17, w9
    mul     x14, x14, x17
    add     x13, x13, x14
    asr     w13, w13, #14
    ldr     w4, [sp, #88]
    ldr     w5, [sp, #92]
    sxtw    x14, w20
    sxtw     x17, w4
    mul     x14, x14, x17
    sxtw    x15, w21
    sxtw     x17, w5
    mul     x15, x15, x17
    add     x14, x14, x15
    asr     w14, w14, #14
    add     w14, w14, w24
    sxtw    x15, w22
    sxtw     x17, w4
    mul     x15, x15, x17
    sxtw    x16, w23
    sxtw     x17, w5
    mul     x16, x16, x17
    add     x15, x15, x16
    asr     w15, w15, #14
    add     w15, w15, w25
    ldr     w0, [sp, #84]           // gid componente
    mov     w1, w10
    mov     w2, w11
    mov     w3, w12
    mov     w4, w13
    mov     w5, w14
    mov     w6, w15
    add     w7, w26, #1
    bl      fnt_decode_glyph
    ldr     x19, [sp, #72]
    ldr     w3, [sp, #80]
    tst     w3, #32                 // MORE_COMPONENTS
    b.ne    fdg_comp_loop
    b       fdg_ret
fdg_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- achatar contornos e rasterizar ----------
// Pontos achatados em unidades*2 (meios pontos exatos).
// Arestas em px*256, y para baixo a partir da linha de base.
// fnt_pt2: w0=indice -> w0=x*2 w1=y*2
fnt_pt2:
    adrp    x2, fnt_pts_x
    add     x2, x2, :lo12:fnt_pts_x
    ldr     w2, [x2, x0, lsl #2]
    adrp    x3, fnt_pts_y
    add     x3, x3, :lo12:fnt_pts_y
    ldr     w3, [x3, x0, lsl #2]
    lsl     w0, w2, #1
    lsl     w1, w3, #1
    ret

// fnt_to_px: w0=x*2 w1=y*2 w2=tamanho -> w0=px*256 w1=py*256
// Aplica inclinacao sintetica se fnt_shear.
fnt_to_px:
    adrp    x3, fnt_shear
    add     x3, x3, :lo12:fnt_shear
    ldr     w3, [x3]
    cbz     w3, 1f
    asr     w3, w1, #2              // x += y/4
    add     w0, w0, w3
1:  adrp    x3, fnt_upem
    add     x3, x3, :lo12:fnt_upem
    ldr     w3, [x3]
    sxtw    x0, w0
    uxtw    x4, w2
    mul     x0, x0, x4
    lsl     x0, x0, #7              // *128 (coord*2 -> px*256)
    uxtw    x3, w3
    sdiv    x0, x0, x3
    sxtw    x1, w1
    mul     x1, x1, x4
    lsl     x1, x1, #7
    sdiv    x1, x1, x3
    neg     w1, w1                  // y da fonte sobe; ecra desce
    ret

// fnt_emit_edge: w0=x0 w1=y0 w2=x1 w3=y1 (px*256)
fnt_emit_edge:
    cmp     w1, w3
    b.eq    9f                      // horizontal: sem cobertura
    adrp    x4, fnt_nedges
    add     x4, x4, :lo12:fnt_nedges
    ldr     w5, [x4]
    cmp     w5, #4096
    b.ge    9f
    adrp    x6, fnt_edges
    add     x6, x6, :lo12:fnt_edges
    add     x6, x6, w5, uxtw #4
    str     w0, [x6]
    str     w1, [x6, #4]
    str     w2, [x6, #8]
    str     w3, [x6, #12]
    add     w5, w5, #1
    str     w5, [x4]
9:  ret

// Estado do achatamento (globais p/ nao esgotar registos):
// fnt_flat_cur_x/y (unidades*2), fnt_flat_size
// fnt_flat_line: w0=x*2 w1=y*2 (ponto final on-curve)
fnt_flat_line:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adrp    x0, fnt_flat_cur_x
    add     x0, x0, :lo12:fnt_flat_cur_x
    ldr     w0, [x0]
    adrp    x1, fnt_flat_cur_y
    add     x1, x1, :lo12:fnt_flat_cur_y
    ldr     w1, [x1]
    adrp    x2, fnt_flat_size
    add     x2, x2, :lo12:fnt_flat_size
    ldr     w2, [x2]
    bl      fnt_to_px
    str     w0, [sp, #24]
    str     w1, [sp, #28]
    mov     w0, w19
    mov     w1, w20
    adrp    x2, fnt_flat_size
    add     x2, x2, :lo12:fnt_flat_size
    ldr     w2, [x2]
    bl      fnt_to_px
    mov     w2, w0
    mov     w3, w1
    ldr     w0, [sp, #24]
    ldr     w1, [sp, #28]
    bl      fnt_emit_edge
    adrp    x0, fnt_flat_cur_x
    add     x0, x0, :lo12:fnt_flat_cur_x
    str     w19, [x0]
    adrp    x0, fnt_flat_cur_y
    add     x0, x0, :lo12:fnt_flat_cur_y
    str     w20, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fnt_flat_quad: w0=ctrlx*2 w1=ctrly*2 w2=endx*2 w3=endy*2
// Subdivide em 8 segmentos.
fnt_flat_quad:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0                 // ctrl x
    mov     w20, w1                 // ctrl y
    mov     w21, w2                 // end x
    mov     w22, w3                 // end y
    adrp    x0, fnt_flat_cur_x
    add     x0, x0, :lo12:fnt_flat_cur_x
    ldr     w23, [x0]               // start x
    adrp    x0, fnt_flat_cur_y
    add     x0, x0, :lo12:fnt_flat_cur_y
    ldr     w24, [x0]               // start y
    mov     w9, #1                  // j=1..8
1:  cmp     w9, #8
    b.gt    2f
    mov     w10, #8
    sub     w10, w10, w9            // 8-j
    mul     w11, w10, w10           // a=(8-j)^2
    mul     w12, w10, w9
    lsl     w12, w12, #1            // b=2(8-j)j
    mul     w13, w9, w9             // c=j^2
    mul     w14, w11, w23
    mul     w15, w12, w19
    add     w14, w14, w15
    mul     w15, w13, w21
    add     w14, w14, w15
    asr     w14, w14, #6            // x*2 (denominador 64)
    mul     w15, w11, w24
    mul     w16, w12, w20
    add     w15, w15, w16
    mul     w16, w13, w22
    add     w15, w15, w16
    asr     w15, w15, #6            // y*2
    mov     w0, w14
    mov     w1, w15
    str     w9, [sp, #56]
    bl      fnt_flat_line
    ldr     w9, [sp, #56]
    add     w9, w9, #1
    b       1b
2:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fnt_flatten: w0=tamanho. Contornos -> arestas px*256.
// Slots: k@72 px@76 py@80 on@84 idx@88
fnt_flatten:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x1, fnt_flat_size
    add     x1, x1, :lo12:fnt_flat_size
    str     w0, [x1]
    adrp    x1, fnt_nedges
    add     x1, x1, :lo12:fnt_nedges
    str     wzr, [x1]
    mov     w19, #0                 // contorno i
ff_cont:
    adrp    x0, fnt_ncont
    add     x0, x0, :lo12:fnt_ncont
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    ff_done
    adrp    x0, fnt_cont_start
    add     x0, x0, :lo12:fnt_cont_start
    ldr     w20, [x0, x19, lsl #2]
    adrp    x0, fnt_cont_count
    add     x0, x0, :lo12:fnt_cont_count
    ldr     w21, [x0, x19, lsl #2]
    cmp     w21, #2
    b.lt    ff_next
    add     w22, w20, w21
    sub     w22, w22, #1            // ultimo
    adrp    x0, fnt_pts_on
    add     x0, x0, :lo12:fnt_pts_on
    ldrb    w0, [x0, x20]
    cbnz    w0, ff_start_first
    adrp    x0, fnt_pts_on
    add     x0, x0, :lo12:fnt_pts_on
    ldrb    w0, [x0, x22]
    cbnz    w0, ff_start_last
    mov     w0, w20
    bl      fnt_pt2
    mov     w23, w0
    mov     w24, w1
    mov     w0, w22
    bl      fnt_pt2
    add     w0, w0, w23
    asr     w0, w0, #1
    add     w1, w1, w24
    asr     w1, w1, #1
    mov     w23, #0
    b       ff_set_start
ff_start_first:
    mov     w0, w20
    bl      fnt_pt2
    mov     w23, #1
    b       ff_set_start
ff_start_last:
    mov     w0, w22
    bl      fnt_pt2
    mov     w23, #0
ff_set_start:
    adrp    x2, fnt_flat_cur_x
    add     x2, x2, :lo12:fnt_flat_cur_x
    str     w0, [x2]
    adrp    x2, fnt_flat_cur_y
    add     x2, x2, :lo12:fnt_flat_cur_y
    str     w1, [x2]
    adrp    x2, fnt_flat_start_x
    add     x2, x2, :lo12:fnt_flat_start_x
    str     w0, [x2]
    adrp    x2, fnt_flat_start_y
    add     x2, x2, :lo12:fnt_flat_start_y
    str     w1, [x2]
    mov     w24, #0                 // ctrl pendente?
    mov     w25, #0
    mov     w26, #0
    str     wzr, [sp, #72]          // k=0
ff_walk:
    ldr     w9, [sp, #72]
    cmp     w9, w21
    b.ge    ff_close
    add     w10, w23, w9
    cmp     w10, w21
    b.lt    1f
    sub     w10, w10, w21
1:  add     w10, w20, w10
    str     w10, [sp, #88]
    mov     w0, w10
    bl      fnt_pt2
    str     w0, [sp, #76]           // px*2
    str     w1, [sp, #80]           // py*2
    ldr     w10, [sp, #88]
    adrp    x0, fnt_pts_on
    add     x0, x0, :lo12:fnt_pts_on
    ldrb    w0, [x0, x10]
    cbz     w0, ff_off
    cbz     w24, 2f
    mov     w0, w25
    mov     w1, w26
    ldr     w2, [sp, #76]
    ldr     w3, [sp, #80]
    bl      fnt_flat_quad
    mov     w24, #0
    b       ff_walk_next
2:  ldr     w0, [sp, #76]
    ldr     w1, [sp, #80]
    bl      fnt_flat_line
    b       ff_walk_next
ff_off:
    cbz     w24, 3f
    ldr     w11, [sp, #76]
    ldr     w12, [sp, #80]
    add     w14, w25, w11
    asr     w14, w14, #1
    add     w15, w26, w12
    asr     w15, w15, #1
    mov     w0, w25
    mov     w1, w26
    mov     w2, w14
    mov     w3, w15
    bl      fnt_flat_quad
3:  ldr     w25, [sp, #76]
    ldr     w26, [sp, #80]
    mov     w24, #1
ff_walk_next:
    ldr     w9, [sp, #72]
    add     w9, w9, #1
    str     w9, [sp, #72]
    b       ff_walk
ff_close:
    adrp    x0, fnt_flat_start_x
    add     x0, x0, :lo12:fnt_flat_start_x
    ldr     w11, [x0]
    adrp    x0, fnt_flat_start_y
    add     x0, x0, :lo12:fnt_flat_start_y
    ldr     w12, [x0]
    cbz     w24, 4f
    mov     w0, w25
    mov     w1, w26
    mov     w2, w11
    mov     w3, w12
    bl      fnt_flat_quad
    b       ff_next
4:  mov     w0, w11
    mov     w1, w12
    bl      fnt_flat_line
ff_next:
    add     w19, w19, #1
    b       ff_cont
ff_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// fnt_rasterize: rasteriza as arestas p/ fnt_bmp_scratch.
// Define fnt_bmp_w/h/xoff/ytop (ytop relativo a linha de
// base, negativo para cima). Alfa 0..255 por pixel.
fnt_rasterize:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x0, fnt_nedges
    add     x0, x0, :lo12:fnt_nedges
    ldr     w0, [x0]
    cbz     w0, frz_empty
    // caixa envolvente das arestas
    adrp    x19, fnt_edges
    add     x19, x19, :lo12:fnt_edges
    ldr     w20, [x19]              // minx
    ldr     w21, [x19, #4]          // miny
    mov     w22, w20                // maxx
    mov     w23, w21                // maxy
    mov     w9, #0
1:  adrp    x0, fnt_nedges
    add     x0, x0, :lo12:fnt_nedges
    ldr     w0, [x0]
    cmp     w9, w0
    b.ge    2f
    add     x10, x19, w9, uxtw #4
    ldr     w11, [x10]
    cmp     w11, w20
    csel    w20, w11, w20, lt
    cmp     w11, w22
    csel    w22, w11, w22, gt
    ldr     w11, [x10, #8]
    cmp     w11, w20
    csel    w20, w11, w20, lt
    cmp     w11, w22
    csel    w22, w11, w22, gt
    ldr     w11, [x10, #4]
    cmp     w11, w21
    csel    w21, w11, w21, lt
    cmp     w11, w23
    csel    w23, w11, w23, gt
    ldr     w11, [x10, #12]
    cmp     w11, w21
    csel    w21, w11, w21, lt
    cmp     w11, w23
    csel    w23, w11, w23, gt
    add     w9, w9, #1
    b       1b
2:  asr     w20, w20, #8            // xoff = floor(minx/256)
    asr     w21, w21, #8            // ytop
    add     w22, w22, #255
    asr     w22, w22, #8            // ceil(maxx/256)
    add     w23, w23, #255
    asr     w23, w23, #8
    sub     w24, w22, w20           // w
    sub     w25, w23, w21           // h
    cmp     w24, #0
    b.le    frz_empty
    cmp     w25, #0
    b.le    frz_empty
    cmp     w24, #160
    b.le    3f
    mov     w24, #160
3:  cmp     w25, #160
    b.le    4f
    mov     w25, #160
4:  adrp    x0, fnt_bmp_w
    add     x0, x0, :lo12:fnt_bmp_w
    str     w24, [x0]
    adrp    x0, fnt_bmp_h
    add     x0, x0, :lo12:fnt_bmp_h
    str     w25, [x0]
    adrp    x0, fnt_bmp_xoff
    add     x0, x0, :lo12:fnt_bmp_xoff
    str     w20, [x0]
    adrp    x0, fnt_bmp_ytop
    add     x0, x0, :lo12:fnt_bmp_ytop
    str     w21, [x0]
    // limpar scratch
    adrp    x26, fnt_bmp_scratch
    add     x26, x26, :lo12:fnt_bmp_scratch
    mul     w9, w24, w25
    mov     w10, #0
5:  cmp     w10, w9
    b.ge    6f
    strb    wzr, [x26, x10]
    add     w10, w10, #1
    b       5b
6:  // linhas e sub-linhas
    str     wzr, [sp, #72]          // row
frz_row:
    ldr     w9, [sp, #72]
    cmp     w9, w25
    b.ge    frz_bold
    str     wzr, [sp, #76]          // sub 0..3
frz_sub:
    ldr     w10, [sp, #76]
    cmp     w10, #4
    b.ge    frz_row_next
    // sy = (ytop+row)*256 + 32 + sub*64
    ldr     w9, [sp, #72]
    add     w11, w21, w9
    lsl     w11, w11, #8
    add     w11, w11, #32
    add     w11, w11, w10, lsl #6
    str     w11, [sp, #80]          // sy
    // intersecoes das arestas com a sub-linha
    str     wzr, [sp, #84]          // n inter
    mov     w12, #0                 // i aresta
frz_edge:
    adrp    x0, fnt_nedges
    add     x0, x0, :lo12:fnt_nedges
    ldr     w0, [x0]
    cmp     w12, w0
    b.ge    frz_sort
    add     x13, x19, w12, uxtw #4
    ldr     w14, [x13, #4]          // y0
    ldr     w15, [x13, #12]         // y1
    ldr     w11, [sp, #80]
    cmp     w14, w15
    b.lt    1f
    // y1 < y0: cruza se y1 <= sy < y0, delta -1
    cmp     w11, w15
    b.lt    frz_edge_next
    cmp     w11, w14
    b.ge    frz_edge_next
    mov     w16, #-1
    b       2f
1:  cmp     w11, w14
    b.lt    frz_edge_next
    cmp     w11, w15
    b.ge    frz_edge_next
    mov     w16, #1
2:  // x = x0 + (sy-y0)*(x1-x0)/(y1-y0)
    ldr     w10, [x13]              // x0
    ldr     w18, [x13, #8]          // x1
    sub     w18, w18, w10
    sub     w11, w11, w14
    sxtw    x11, w11
    sxtw     x17, w18
    mul     x11, x11, x17
    sub     w15, w15, w14
    sxtw    x17, w15
    sdiv    x11, x11, x17
    add     w11, w10, w11
    ldr     w17, [sp, #84]
    cmp     w17, #256
    b.ge    frz_edge_next
    adrp    x18, fnt_inter
    add     x18, x18, :lo12:fnt_inter
    add     x18, x18, w17, uxtw #3
    str     w11, [x18]
    str     w16, [x18, #4]
    add     w17, w17, #1
    str     w17, [sp, #84]
frz_edge_next:
    add     w12, w12, #1
    b       frz_edge
frz_sort:
    // ordenacao por insercao (poucas intersecoes por linha)
    mov     w12, #1
1:  ldr     w0, [sp, #84]
    cmp     w12, w0
    b.ge    frz_spans
    adrp    x13, fnt_inter
    add     x13, x13, :lo12:fnt_inter
    add     x13, x13, w12, uxtw #3
    ldr     w14, [x13]              // x chave
    ldr     w15, [x13, #4]          // delta chave
    sub     w16, w12, #1
2:  cmp     w16, #0
    b.lt    3f
    adrp    x13, fnt_inter
    add     x13, x13, :lo12:fnt_inter
    add     x13, x13, w16, uxtw #3
    ldr     w17, [x13]
    cmp     w17, w14
    b.le    3f
    str     w17, [x13, #8]
    ldr     w17, [x13, #4]
    str     w17, [x13, #12]
    sub     w16, w16, #1
    b       2b
3:  add     w16, w16, #1
    adrp    x13, fnt_inter
    add     x13, x13, :lo12:fnt_inter
    add     x13, x13, w16, uxtw #3
    str     w14, [x13]
    str     w15, [x13, #4]
    add     w12, w12, #1
    b       1b
frz_spans:
    // varrer com winding nao-zero
    mov     w12, #0                 // i
    mov     w13, #0                 // winding
frz_span_loop:
    ldr     w0, [sp, #84]
    sub     w0, w0, #1
    cmp     w12, w0
    b.ge    frz_sub_next
    adrp    x14, fnt_inter
    add     x14, x14, :lo12:fnt_inter
    add     x14, x14, w12, uxtw #3
    ldr     w15, [x14, #4]
    add     w13, w13, w15           // winding apos i
    cbz     w13, frz_span_next
    ldr     w15, [x14]              // xa
    ldr     w16, [x14, #8]          // xb
    cmp     w16, w15
    b.le    frz_span_next
    // pixels de floor(xa/256)-xoff a ceil(xb/256)-1-xoff
    asr     w17, w15, #8
    sub     w17, w17, w20
    add     w18, w16, #255
    asr     w18, w18, #8
    sub     w18, w18, w20
    sub     w18, w18, #1
    cmp     w17, #0
    b.ge    1f
    mov     w17, #0
1:  sub     w0, w24, #1
    cmp     w18, w0
    b.le    2f
    mov     w18, w0
2:  str     w12, [sp, #88]
    str     w13, [sp, #92]
frz_px:
    cmp     w17, w18
    b.gt    frz_px_done
    // cobertura horizontal: sobreposicao [xa,xb] com o pixel
    add     w0, w20, w17
    lsl     w0, w0, #8              // pixel x0*256
    add     w1, w0, #256            // pixel x1*256
    cmp     w15, w0
    csel    w2, w15, w0, gt         // max(xa,px0)
    cmp     w16, w1
    csel    w3, w16, w1, lt         // min(xb,px1)
    sub     w3, w3, w2
    cmp     w3, #0
    b.le    frz_px_next
    lsr     w3, w3, #2              // 0..64 por sub-linha
    ldr     w9, [sp, #72]
    mul     w9, w9, w24
    add     w9, w9, w17
    ldrb    w10, [x26, x9]
    add     w10, w10, w3
    cmp     w10, #255
    b.le    3f
    mov     w10, #255
3:  strb    w10, [x26, x9]
frz_px_next:
    add     w17, w17, #1
    b       frz_px
frz_px_done:
    ldr     w12, [sp, #88]
    ldr     w13, [sp, #92]
frz_span_next:
    add     w12, w12, #1
    b       frz_span_loop
frz_sub_next:
    ldr     w10, [sp, #76]
    add     w10, w10, #1
    str     w10, [sp, #76]
    b       frz_sub
frz_row_next:
    ldr     w9, [sp, #72]
    add     w9, w9, #1
    str     w9, [sp, #72]
    b       frz_row
frz_bold:
    adrp    x0, fnt_fake_bold
    add     x0, x0, :lo12:fnt_fake_bold
    ldr     w0, [x0]
    cbz     w0, frz_done
    // dilatacao horizontal de 1px (negrito sintetizado)
    mov     w9, #0                  // row
1:  cmp     w9, w25
    b.ge    frz_done
    mul     w10, w9, w24
    mov     w11, #0                 // anterior original
    mov     w12, #0                 // col
2:  cmp     w12, w24
    b.ge    3f
    add     w13, w10, w12
    ldrb    w14, [x26, x13]
    cmp     w11, w14
    b.le    4f
    strb    w11, [x26, x13]
4:  mov     w11, w14
    add     w12, w12, #1
    b       2b
3:  add     w9, w9, #1
    b       1b
frz_empty:
    adrp    x0, fnt_bmp_w
    add     x0, x0, :lo12:fnt_bmp_w
    str     wzr, [x0]
    adrp    x0, fnt_bmp_h
    add     x0, x0, :lo12:fnt_bmp_h
    str     wzr, [x0]
    adrp    x0, fnt_bmp_xoff
    add     x0, x0, :lo12:fnt_bmp_xoff
    str     wzr, [x0]
    adrp    x0, fnt_bmp_ytop
    add     x0, x0, :lo12:fnt_bmp_ytop
    str     wzr, [x0]
frz_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- cache de glifos ----------
// Posicao (32B): +0 chave(id<<16|tam<<8|estilo) +4 codepoint
// +8 w +12 h +16 xoff +20 ytop +24 avanco*256 +28 arena_off
font_cache_clear:
    adrp    x0, fnt_cache
    add     x0, x0, :lo12:fnt_cache
    mov     w1, #0
1:  cmp     w1, #FONT_CACHE_SLOTS
    b.ge    2f
    lsl     w1, w1, #5
    add     x2, x0, w1, uxtw
    mov     w3, #-1
    str     w3, [x2]
    add     w1, w1, #1
    b       1b
2:  adrp    x0, fnt_arena_used
    add     x0, x0, :lo12:fnt_arena_used
    str     wzr, [x0]
    adrp    x0, fnt_cache_next
    add     x0, x0, :lo12:fnt_cache_next
    str     wzr, [x0]
    ret

// font_cache_stats: x0=out (hits, misses, arena_usada, slots)
font_cache_stats:
    adrp    x1, fnt_cache_hits
    add     x1, x1, :lo12:fnt_cache_hits
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, fnt_cache_misses
    add     x1, x1, :lo12:fnt_cache_misses
    ldr     w1, [x1]
    str     w1, [x0, #4]
    adrp    x1, fnt_arena_used
    add     x1, x1, :lo12:fnt_arena_used
    ldr     w1, [x1]
    str     w1, [x0, #8]
    mov     w1, #FONT_CACHE_SLOTS
    str     w1, [x0, #12]
    ret

// fnt_glyph_slot: w0=id w1=tam w2=estilo w3=codepoint
// -> x0 posicao da cache ou 0 (erro de fonte/id)
fnt_glyph_slot:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // id
    mov     w20, w1                 // tamanho
    and     w21, w2, #3             // estilo
    mov     w22, w3                 // codepoint
    cmp     w20, #8
    b.ge    1f
    mov     w20, #8
1:  cmp     w20, #64
    b.le    2f
    mov     w20, #64
2:  lsl     w9, w19, #16
    orr     w9, w9, w20, lsl #8
    orr     w9, w9, w21
    str     w9, [sp, #40]           // chave
    adrp    x10, fnt_cache
    add     x10, x10, :lo12:fnt_cache
    mov     w11, #0
3:  cmp     w11, #FONT_CACHE_SLOTS
    b.ge    fgs_miss
    lsl     w11, w11, #5
    add     x12, x10, w11, uxtw
    ldr     w13, [x12]
    cmp     w13, w9
    b.ne    4f
    ldr     w13, [x12, #4]
    cmp     w13, w22
    b.eq    fgs_hit
4:  add     w11, w11, #1
    b       3b
fgs_hit:
    adrp    x0, fnt_cache_hits
    add     x0, x0, :lo12:fnt_cache_hits
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     x0, x12
    b       fgs_ret
fgs_miss:
    adrp    x0, fnt_cache_misses
    add     x0, x0, :lo12:fnt_cache_misses
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, w19
    mov     w1, w21
    bl      fnt_resolve
    cbnz    w0, fgs_fail
    mov     w0, w22
    bl      fnt_cmap_lookup
    str     w0, [sp, #44]           // gid
    bl      fnt_adv_units
    mov     w1, w20
    bl      fnt_scale256
    str     w0, [sp, #48]           // avanco*256
    // descodificar + achatar + rasterizar
    adrp    x0, fnt_npts
    add     x0, x0, :lo12:fnt_npts
    str     wzr, [x0]
    adrp    x0, fnt_ncont
    add     x0, x0, :lo12:fnt_ncont
    str     wzr, [x0]
    ldr     w0, [sp, #44]
    mov     w1, #16384
    mov     w2, #0
    mov     w3, #0
    mov     w4, #16384
    mov     w5, #0
    mov     w6, #0
    mov     w7, #0
    bl      fnt_decode_glyph
    mov     w0, w20
    bl      fnt_flatten
    bl      fnt_rasterize
    // copiar p/ arena (reinicia se nao couber)
    adrp    x0, fnt_bmp_w
    add     x0, x0, :lo12:fnt_bmp_w
    ldr     w9, [x0]
    adrp    x0, fnt_bmp_h
    add     x0, x0, :lo12:fnt_bmp_h
    ldr     w10, [x0]
    mul     w11, w9, w10            // bytes
    adrp    x0, fnt_arena_used
    add     x0, x0, :lo12:fnt_arena_used
    ldr     w12, [x0]
    add     w13, w12, w11
    cmp     w13, #FONT_ARENA_SIZE
    b.le    5f
    bl      font_cache_clear
    mov     w12, #0
    add     w13, w12, w11
5:  adrp    x14, fnt_arena
    add     x14, x14, :lo12:fnt_arena
    add     x14, x14, w12, uxtw
    adrp    x15, fnt_bmp_scratch
    add     x15, x15, :lo12:fnt_bmp_scratch
    mov     w16, #0
6:  cmp     w16, w11
    b.ge    7f
    ldrb    w17, [x15, x16]
    strb    w17, [x14, x16]
    add     w16, w16, #1
    b       6b
7:  adrp    x0, fnt_arena_used
    add     x0, x0, :lo12:fnt_arena_used
    str     w13, [x0]
    // posicao vitima (round-robin)
    adrp    x0, fnt_cache_next
    add     x0, x0, :lo12:fnt_cache_next
    ldr     w16, [x0]
    add     w17, w16, #1
    cmp     w17, #FONT_CACHE_SLOTS
    b.lt    8f
    mov     w17, #0
8:  str     w17, [x0]
    adrp    x10, fnt_cache
    add     x10, x10, :lo12:fnt_cache
    lsl     w16, w16, #5
    add     x12, x10, w16, uxtw
    ldr     w9, [sp, #40]
    str     w9, [x12]
    str     w22, [x12, #4]
    adrp    x0, fnt_bmp_w
    add     x0, x0, :lo12:fnt_bmp_w
    ldr     w0, [x0]
    str     w0, [x12, #8]
    adrp    x0, fnt_bmp_h
    add     x0, x0, :lo12:fnt_bmp_h
    ldr     w0, [x0]
    str     w0, [x12, #12]
    adrp    x0, fnt_bmp_xoff
    add     x0, x0, :lo12:fnt_bmp_xoff
    ldr     w0, [x0]
    str     w0, [x12, #16]
    adrp    x0, fnt_bmp_ytop
    add     x0, x0, :lo12:fnt_bmp_ytop
    ldr     w0, [x0]
    str     w0, [x12, #20]
    ldr     w0, [sp, #48]
    str     w0, [x12, #24]
    adrp    x0, fnt_arena_used
    add     x0, x0, :lo12:fnt_arena_used
    ldr     w0, [x0]
    sub     w0, w0, w11
    str     w0, [x12, #28]
    mov     x0, x12
    b       fgs_ret
fgs_fail:
    mov     x0, #0
fgs_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- API publica: enumeracao e metricas ----------
font_count:
    adrp    x0, font_installed_n
    add     x0, x0, :lo12:font_installed_n
    ldr     w0, [x0]
    add     w0, w0, #FONT_BUILTIN_N
    ret

font_name:                          // w0=id -> x0 nome
    cmp     w0, #FONT_BUILTIN_N
    b.ge    1f
    stp     x19, x30, [sp, #-16]!
    bl      fnt_builtin_entry
    cbz     x0, 2f
    ldr     x0, [x0]
    ldp     x19, x30, [sp], #16
    ret
2:  adrp    x0, str_font_unknown
    add     x0, x0, :lo12:str_font_unknown
    ldp     x19, x30, [sp], #16
    ret
1:  stp     x19, x30, [sp, #-16]!
    bl      fnt_inst_entry
    cbz     x0, 2b
    add     x0, x0, #24             // familia
    ldp     x19, x30, [sp], #16
    ret

font_style_name:                    // w0=id -> x0 estilo
    cmp     w0, #FONT_BUILTIN_N
    b.ge    1f
    stp     x19, x30, [sp, #-16]!
    bl      fnt_builtin_entry
    cbz     x0, 2f
    ldr     w0, [x0, #16]           // flags
    tst     w0, #4
    b.eq    3f
    adrp    x0, str_font_styles4
    add     x0, x0, :lo12:str_font_styles4
    b       4f
3:  adrp    x0, str_font_styles_synth
    add     x0, x0, :lo12:str_font_styles_synth
4:  ldp     x19, x30, [sp], #16
    ret
2:  adrp    x0, str_font_unknown
    add     x0, x0, :lo12:str_font_unknown
    ldp     x19, x30, [sp], #16
    ret
1:  stp     x19, x30, [sp, #-16]!
    bl      fnt_inst_entry
    cbz     x0, 2b
    add     x0, x0, #72             // estilo
    ldp     x19, x30, [sp], #16
    ret

font_licence_name:                  // w0=id -> x0 licenca
    cmp     w0, #FONT_BUILTIN_N
    b.ge    1f
    stp     x19, x30, [sp, #-16]!
    bl      fnt_builtin_entry
    cbz     x0, 2f
    ldr     x0, [x0, #8]
    ldp     x19, x30, [sp], #16
    ret
2:  adrp    x0, str_font_unknown
    add     x0, x0, :lo12:str_font_unknown
    ldp     x19, x30, [sp], #16
    ret
1:  adrp    x0, str_font_installed_lic
    add     x0, x0, :lo12:str_font_installed_lic
    ret

font_is_installed:
    cmp     w0, #FONT_BUILTIN_N
    cset    w0, ge
    ret

font_is_mono:                       // w0=id -> w0 0/1
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #FONT_BUILTIN_N
    b.ge    1f
    bl      fnt_builtin_entry
    cbz     x0, 9f
    ldr     w0, [x0, #16]
    and     w0, w0, #1
    b       8f
1:  bl      fnt_inst_entry
    cbz     x0, 9f
    ldr     w0, [x0, #12]
    tst     w0, #16
    cset    w0, ne
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret

// font_has_style: w0=id w1=estilo -> 2 real, 1 sintetizado
font_has_style:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    and     w20, w1, #3
    cmp     w19, #FONT_BUILTIN_N
    b.ge    1f
    mov     w0, w19
    bl      fnt_builtin_entry
    cbz     x0, 9f
    add     x0, x0, #24
    add     x0, x0, w20, uxtw #4
    ldr     x0, [x0]
    cbz     x0, 2f
    mov     w0, #2
    b       8f
2:  mov     w0, #1
    b       8f
1:  mov     w0, w19
    bl      fnt_inst_entry
    cbz     x0, 9f
    ldr     w9, [x0, #16]
    cbnz    w9, 9f                  // entrada com erro
    ldr     w0, [x0, #12]           // flags da face
    mov     w2, #0
    tst     w0, #4
    b.eq    3f
    orr     w2, w2, #FONT_BOLD
3:  tst     w0, #8
    b.eq    4f
    orr     w2, w2, #FONT_ITALIC
4:  cmp     w2, w20
    b.eq    5f
    mov     w0, #1
    b       8f
5:  mov     w0, #2
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// font_entry_info: w0=id x1=out(128B, formato do info do
// parser) -> w0 erro. Enumeracao completa p/ a interface:
// familia, estilo, peso, italico, negrito, mono, erro.
font_entry_info:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    // limpar out
    mov     w9, #0
1:  cmp     w9, #128
    b.ge    2f
    strb    wzr, [x20, x9]
    add     w9, w9, #1
    b       1b
2:  mov     w0, w19
    bl      font_name
    mov     x1, x0
    mov     x0, x20
    mov     w2, #47
    bl      fnt_strcpy_lim
    mov     w0, w19
    bl      font_style_name
    mov     x1, x0
    add     x0, x20, #48
    mov     w2, #31
    bl      fnt_strcpy_lim
    mov     w0, w19
    bl      font_is_mono
    str     w0, [x20, #108]
    cmp     w19, #FONT_BUILTIN_N
    b.ge    3f
    mov     w0, w19
    bl      fnt_builtin_entry
    cbz     x0, 9f
    mov     w0, #400
    str     w0, [x20, #80]
    mov     w0, #0
    b       8f
3:  mov     w0, w19
    bl      fnt_inst_entry
    cbz     x0, 9f
    mov     x21, x0
    ldr     w0, [x21, #20]
    str     w0, [x20, #80]          // peso
    ldr     w0, [x21, #12]
    tst     w0, #8
    cset    w1, ne
    str     w1, [x20, #84]          // italico
    tst     w0, #4
    cset    w1, ne
    str     w1, [x20, #88]          // negrito
    ldr     w0, [x21, #16]
    str     w0, [x20, #112]         // erro
    b       8f
9:  mov     w0, #9
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fnt_strcpy_lim: x0=dst x1=src w2=max (sem NUL)
fnt_strcpy_lim:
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

fnt_strlen:                         // x0=str -> w0
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

fnt_clamp_size:                     // w0 -> 8..64
    cmp     w0, #8
    b.ge    1f
    mov     w0, #8
1:  cmp     w0, #64
    b.le    2f
    mov     w0, #64
2:  ret

// font_ascent / font_line_height: w0=id w1=tam w2=estilo
font_ascent:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w1
    mov     w1, w2
    bl      fnt_resolve
    cbnz    w0, 9f
    mov     w0, w19
    bl      fnt_clamp_size
    mov     w19, w0
    adrp    x0, fnt_asc
    add     x0, x0, :lo12:fnt_asc
    ldr     w0, [x0]
    mov     w1, w19
    bl      fnt_scale256
    add     w0, w0, #255
    asr     w0, w0, #8
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

font_line_height:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w1
    mov     w1, w2
    bl      fnt_resolve
    cbnz    w0, 9f
    mov     w0, w19
    bl      fnt_clamp_size
    mov     w19, w0
    adrp    x0, fnt_asc
    add     x0, x0, :lo12:fnt_asc
    ldr     w0, [x0]
    adrp    x1, fnt_desc
    add     x1, x1, :lo12:fnt_desc
    ldr     w1, [x1]
    sub     w0, w0, w1              // asc - desc
    mov     w1, w19
    bl      fnt_scale256
    add     w0, w0, #255
    asr     w0, w0, #8
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fnt_measure256: x0=str w1=id w2=tam w3=estilo -> w0 px*256
fnt_measure256:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // str
    mov     w20, w2                 // tamanho
    mov     w0, w1
    mov     w1, w3
    bl      fnt_resolve
    cbnz    w0, 9f
    mov     w0, w20
    bl      fnt_clamp_size
    mov     w20, w0
    mov     w21, #0                 // total*256
    mov     x22, x19
1:  mov     x0, x22
    bl      fnt_next_cp
    cbz     x1, 2f
    add     x22, x22, x1
    cmp     w0, #0
    b.lt    1b
    bl      fnt_cmap_lookup
    bl      fnt_adv_units
    mov     w1, w20
    bl      fnt_scale256
    add     w21, w21, w0
    b       1b
2:  mov     w0, w21
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// font_measure: x0=str w1=id w2=tam w3=estilo -> w0 px
font_measure:
    stp     x19, x30, [sp, #-16]!
    bl      fnt_measure256
    add     w0, w0, #128
    asr     w0, w0, #8
    ldp     x19, x30, [sp], #16
    ret

// font_render_glyph: w0=id w1=tam w2=estilo w3=codepoint
// x4=buf w5=max -> w0=w w1=h w2=avanco*256 w3=xoff w4=ytop
font_render_glyph:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x4
    mov     w20, w5
    bl      fnt_glyph_slot
    cbz     x0, 9f
    mov     x21, x0
    ldr     w9, [x21, #8]
    ldr     w10, [x21, #12]
    mul     w11, w9, w10
    cmp     w11, w20
    b.le    1f
    mov     w11, w20
1:  ldr     w12, [x21, #28]
    adrp    x13, fnt_arena
    add     x13, x13, :lo12:fnt_arena
    add     x13, x13, w12, uxtw
    mov     w14, #0
2:  cmp     w14, w11
    b.ge    3f
    ldrb    w15, [x13, x14]
    strb    w15, [x19, x14]
    add     w14, w14, #1
    b       2b
3:  ldr     w0, [x21, #8]
    ldr     w1, [x21, #12]
    ldr     w2, [x21, #24]
    ldr     w3, [x21, #16]
    ldr     w4, [x21, #20]
    b       8f
9:  mov     w0, #0
    mov     w1, #0
    mov     w2, #0
    mov     w3, #0
    mov     w4, #0
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- desenho de texto ----------
// fnt_blit_glyph: x0=posicao cache, w1=x px, w2=baseline,
// w3=cor. Respeita draw_off_*, clip_* e limites do ecra.
fnt_blit_glyph:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    ldr     w20, [x19, #16]
    add     w20, w20, w1            // x do bitmap
    adrp    x0, draw_off_x
    add     x0, x0, :lo12:draw_off_x
    ldr     w0, [x0]
    add     w20, w20, w0
    ldr     w21, [x19, #20]
    add     w21, w21, w2            // y do bitmap
    adrp    x0, draw_off_y
    add     x0, x0, :lo12:draw_off_y
    ldr     w0, [x0]
    add     w21, w21, w0
    mov     w22, w3                 // cor
    ldr     w23, [x19, #8]          // w
    ldr     w24, [x19, #12]         // h
    ldr     w9, [x19, #28]
    adrp    x10, fnt_arena
    add     x10, x10, :lo12:fnt_arena
    add     x10, x10, w9, uxtw
    str     x10, [sp, #56]          // alfa
    mov     w11, #0                 // gy
fbg_row:
    cmp     w11, w24
    b.ge    fbg_done
    add     w12, w21, w11           // y ecra
    cmp     w12, #0
    b.lt    fbg_row_next
    adrp    x10, fb_height
    add     x10, x10, :lo12:fb_height
    ldr     w10, [x10]
    cmp     w12, w10
    b.ge    fbg_row_next
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, clip_y0
    add     x0, x0, :lo12:clip_y0
    ldr     w0, [x0]
    cmp     w12, w0
    b.lt    fbg_row_next
    adrp    x0, clip_y1
    add     x0, x0, :lo12:clip_y1
    ldr     w0, [x0]
    cmp     w12, w0
    b.ge    fbg_row_next
1:  mov     w13, #0                 // gx
fbg_col:
    cmp     w13, w23
    b.ge    fbg_row_next
    mul     w14, w11, w23
    add     w14, w14, w13
    ldr     x10, [sp, #56]
    ldrb    w14, [x10, x14]         // alfa
    cbz     w14, fbg_col_next
    add     w15, w20, w13           // x ecra
    cmp     w15, #0
    b.lt    fbg_col_next
    adrp    x10, fb_width
    add     x10, x10, :lo12:fb_width
    ldr     w10, [x10]
    cmp     w15, w10
    b.ge    fbg_col_next
    adrp    x0, clip_on
    add     x0, x0, :lo12:clip_on
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, clip_x0
    add     x0, x0, :lo12:clip_x0
    ldr     w0, [x0]
    cmp     w15, w0
    b.lt    fbg_col_next
    adrp    x0, clip_x1
    add     x0, x0, :lo12:clip_x1
    ldr     w0, [x0]
    cmp     w15, w0
    b.ge    fbg_col_next
2:  adrp    x0, fb_ptr
    add     x0, x0, :lo12:fb_ptr
    ldr     x0, [x0]
    cbz     x0, fbg_done
    adrp    x1, fb_pitch
    add     x1, x1, :lo12:fb_pitch
    ldr     w1, [x1]
    mul     w16, w12, w1
    add     x0, x0, w16, uxtw
    add     x0, x0, w15, uxtw #2
    ldr     w16, [x0]               // fundo
    mov     w17, #255
    sub     w17, w17, w14           // 255-alfa
    // R
    lsr     w18, w22, #16
    and     w18, w18, #255
    mul     w18, w18, w14
    lsr     w9, w16, #16
    and     w9, w9, #255
    mul     w9, w9, w17
    add     w18, w18, w9
    mov     w9, #257
    mul     w18, w18, w9
    lsr     w18, w18, #16
    lsl     w18, w18, #16
    // G
    lsr     w9, w22, #8
    and     w9, w9, #255
    mul     w9, w9, w14
    lsr     w10, w16, #8
    and     w10, w10, #255
    mul     w10, w10, w17
    add     w9, w9, w10
    mov     w10, #257
    mul     w9, w9, w10
    lsr     w9, w9, #16
    lsl     w9, w9, #8
    orr     w18, w18, w9
    // B
    and     w9, w22, #255
    mul     w9, w9, w14
    and     w10, w16, #255
    mul     w10, w10, w17
    add     w9, w9, w10
    mov     w10, #257
    mul     w9, w9, w10
    lsr     w9, w9, #16
    orr     w18, w18, w9
    str     w18, [x0]
fbg_col_next:
    add     w13, w13, #1
    b       fbg_col
fbg_row_next:
    add     w11, w11, #1
    b       fbg_row
fbg_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// font_draw_baseline: w0=x w1=baseline x2=str w3=cor
// w4=id w5=tam w6=estilo -> w0 largura px
font_draw_baseline:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // x
    mov     w20, w1                 // baseline
    mov     x21, x2                 // str
    mov     w22, w3                 // cor
    mov     w23, w4                 // id
    mov     w24, w5                 // tamanho
    and     w25, w6, #3             // estilo
    lsl     w26, w19, #8            // cursor*256
    str     wzr, [sp, #72]          // largura total*256
1:  mov     x0, x21
    bl      fnt_next_cp
    cbz     x1, 9f
    add     x21, x21, x1
    cmp     w0, #0
    b.lt    1b
    mov     w3, w0
    mov     w0, w23
    mov     w1, w24
    mov     w2, w25
    bl      fnt_glyph_slot
    cbz     x0, 1b
    str     x0, [sp, #76]
    asr     w1, w26, #8
    mov     w2, w20
    mov     w3, w22
    bl      fnt_blit_glyph
    ldr     x0, [sp, #76]
    ldr     w0, [x0, #24]            // avanco*256
    add     w26, w26, w0
    ldr     w1, [sp, #72]
    add     w1, w1, w0
    str     w1, [sp, #72]
    b       1b
9:  ldr     w0, [sp, #72]
    add     w0, w0, #128
    asr     w0, w0, #8
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// font_draw: w0=x w1=y(topo da caixa) x2=str w3=cor w4=id
// w5=tam w6=estilo -> w0 largura. Mesma convencao de y que
// draw_text_p (topo do ascendente).
font_draw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    str     w3, [sp, #40]
    str     w4, [sp, #44]
    str     w5, [sp, #48]
    str     w6, [sp, #52]
    mov     w0, w4
    mov     w1, w5
    mov     w2, w6
    bl      font_ascent
    add     w20, w20, w0            // baseline = topo+asc
    mov     w0, w19
    mov     w1, w20
    mov     x2, x21
    ldr     w3, [sp, #40]
    ldr     w4, [sp, #44]
    ldr     w5, [sp, #48]
    ldr     w6, [sp, #52]
    bl      font_draw_baseline
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// font_draw_fit: como font_draw + w7=largura maxima.
// Se nao couber, corta em fronteira de caractere e junta
// reticencias. -> w0 largura desenhada (<= max, salvo max
// menor que as proprias reticencias).
font_draw_fit:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    mov     w23, w4
    mov     w24, w5
    and     w25, w6, #3
    mov     w26, w7                 // max
    mov     x0, x21
    mov     w1, w23
    mov     w2, w24
    mov     w3, w25
    bl      font_measure
    cmp     w0, w26
    b.gt    fdf_cut
    mov     w0, w19
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    mov     w4, w23
    mov     w5, w24
    mov     w6, w25
    bl      font_draw
    b       fdf_ret
fdf_cut:
    // largura das reticencias
    adrp    x0, str_font_ellipsis
    add     x0, x0, :lo12:str_font_ellipsis
    mov     w1, w23
    mov     w2, w24
    mov     w3, w25
    bl      fnt_measure256
    str     w0, [sp, #72]           // larg. reticencias*256
    lsl     w26, w26, #8
    sub     w26, w26, w0            // orcamento do prefixo*256
    cmp     w26, #0
    b.ge    1f
    mov     w26, #0
1:  // copiar prefixo que cabe p/ fnt_fit_buf
    adrp    x9, fnt_fit_buf
    add     x9, x9, :lo12:fnt_fit_buf
    mov     x10, x21                // src
    mov     w11, #0                 // bytes copiados
    str     wzr, [sp, #76]          // largura do prefixo
    adrp    x9, fnt_fit_len
    add     x9, x9, :lo12:fnt_fit_len
    str     wzr, [x9]
fdf_copy:
    cmp     w11, #240
    b.ge    fdf_copy_done
    mov     x0, x10
    str     x10, [sp, #80]
    str     w11, [sp, #88]
    bl      fnt_next_cp
    cbz     x1, fdf_copy_done
    mov     w12, w0                 // cp
    mov     w13, w1                 // bytes
    // medir este caractere sozinho via buffer temporario
    adrp    x14, fnt_cp_buf
    add     x14, x14, :lo12:fnt_cp_buf
    ldr     x10, [sp, #80]
    mov     w15, #0
2:  cmp     w15, w13
    b.ge    3f
    ldrb    w16, [x10, x15]
    strb    w16, [x14, x15]
    add     w15, w15, #1
    b       2b
3:  strb    wzr, [x14, x15]
    mov     x0, x14
    mov     w1, w23
    mov     w2, w24
    mov     w3, w25
    str     w13, [sp, #92]
    bl      fnt_measure256
    ldr     w1, [sp, #76]
    add     w1, w1, w0
    cmp     w1, w26
    b.gt    fdf_copy_done
    str     w1, [sp, #76]
    ldr     x10, [sp, #80]
    ldr     w11, [sp, #88]
    ldr     w13, [sp, #92]
    adrp    x9, fnt_fit_buf
    add     x9, x9, :lo12:fnt_fit_buf
    mov     w15, #0
4:  cmp     w15, w13
    b.ge    5f
    ldrb    w16, [x10, x15]
    add     w17, w11, w15
    strb    w16, [x9, x17]
    add     w15, w15, #1
    b       4b
5:  add     w11, w11, w13
    adrp    x9, fnt_fit_len
    add     x9, x9, :lo12:fnt_fit_len
    str     w11, [x9]
    add     x10, x10, w13, uxtw
    b       fdf_copy
fdf_copy_done:
    adrp    x9, fnt_fit_len
    add     x9, x9, :lo12:fnt_fit_len
    ldr     w11, [x9]
    adrp    x9, fnt_fit_buf
    add     x9, x9, :lo12:fnt_fit_buf
    // juntar reticencias UTF-8 E2 80 A6 + NUL
    mov     w12, #0xE2
    strb    w12, [x9, x11]
    add     w11, w11, #1
    mov     w12, #0x80
    strb    w12, [x9, x11]
    add     w11, w11, #1
    mov     w12, #0xA6
    strb    w12, [x9, x11]
    add     w11, w11, #1
    strb    wzr, [x9, x11]
    mov     w0, w19
    mov     w1, w20
    adrp    x2, fnt_fit_buf
    add     x2, x2, :lo12:fnt_fit_buf
    mov     w3, w22
    mov     w4, w23
    mov     w5, w24
    mov     w6, w25
    bl      font_draw
fdf_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// font_draw_preview: w0=x w1=y w2=id w3=cor -> w0 largura
font_draw_preview:
    mov     w4, w2
    mov     w5, #15
    mov     w6, #0
    adrp    x2, str_font_preview
    add     x2, x2, :lo12:str_font_preview
    b       font_draw

// font_draw_selector: w0=x w1=y w2=largura w3=id selecionado
// w4=primeira linha w5=linhas visiveis -> w0 altura (34/linha)
// Cada linha: nome desenhado na propria fonte (15px) +
// previa curta a direita; selecionada com fundo de destaque.
font_draw_selector:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // x
    mov     w20, w1                 // y
    mov     w21, w2                 // largura
    mov     w22, w3                 // selecionado
    mov     w23, w4                 // primeira
    mov     w24, w5                 // linhas
    mov     w25, #0                 // i
fds_loop:
    cmp     w25, w24
    b.ge    fds_done
    add     w26, w23, w25           // id
    bl      font_count
    cmp     w26, w0
    b.ge    fds_done
    mov     w9, #34
    mul     w9, w25, w9
    add     w9, w20, w9             // y da linha
    str     w9, [sp, #72]
    cmp     w26, w22
    b.ne    1f
    mov     w0, w19
    mov     w1, w9
    mov     w2, w21
    mov     w3, #32
    movz    w4, #35642         // ambar do tema
    movk    w4, #232, lsl #16
    bl      fill_rect
1:  // nome na propria fonte, cortado a largura util
    mov     w0, w26
    bl      font_name
    mov     x2, x0
    add     w0, w19, #10
    ldr     w1, [sp, #72]
    add     w1, w1, #7
    cmp     w26, w22
    b.eq    2f
    movz    w3, #7716
    movk    w3, #16, lsl #16
    b       3f
2:  movz    w3, #65535
    movk    w3, #255, lsl #16
3:  mov     w4, w26
    mov     w5, #15
    mov     w6, #0
    sub     w7, w21, #130
    bl      font_draw_fit
    // previa curta a direita, na propria fonte
    add     w0, w19, w21
    sub     w0, w0, #110
    ldr     w1, [sp, #72]
    add     w1, w1, #7
    adrp    x2, str_font_preview_short
    add     x2, x2, :lo12:str_font_preview_short
    cmp     w26, w22
    b.eq    4f
    movz    w3, #27504
    movk    w3, #90, lsl #16
    b       5f
4:  movz    w3, #65535
    movk    w3, #255, lsl #16
5:  mov     w4, w26
    mov     w5, #15
    mov     w6, #0
    bl      font_draw
    add     w25, w25, #1
    b       fds_loop
fds_done:
    mov     w0, #34
    mul     w0, w25, w0
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- fonte da interface ----------
// font_ui_id (familia) + font_ui_size (corpo, 12..18; pequeno
// = corpo-3, titulo = corpo+6 em negrito). Guardar nas
// preferencias pelo NOME + tamanho: fonte_ui=<nome>,
// fonte_ui_tamanho=<n> em settings.cfg.
font_ui_get:
    adrp    x0, font_ui_id
    add     x0, x0, :lo12:font_ui_id
    ldr     w0, [x0]
    ret
font_ui_size_get:
    adrp    x0, font_ui_size
    add     x0, x0, :lo12:font_ui_size
    ldr     w0, [x0]
    ret
font_ui_set:                        // w0=id
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      font_count
    cmp     w19, w0
    b.lt    1f
    mov     w19, #0
1:  cmp     w19, #0
    b.ge    2f
    mov     w19, #0
2:  adrp    x0, font_ui_id
    add     x0, x0, :lo12:font_ui_id
    str     w19, [x0]
    mov     w0, w19
    bl      font_name
    mov     x1, x0
    adrp    x0, font_ui_name_buf
    add     x0, x0, :lo12:font_ui_name_buf
    mov     w2, #63
    bl      fnt_strcpy_lim
    bl      font_cache_clear
    ldp     x19, x30, [sp], #16
    ret
font_ui_set_size:                   // w0=12..18
    cmp     w0, #12
    b.ge    1f
    mov     w0, #12
1:  cmp     w0, #18
    b.le    2f
    mov     w0, #18
2:  adrp    x1, font_ui_size
    add     x1, x1, :lo12:font_ui_size
    str     w0, [x1]
    ret
font_ui_name:
    adrp    x0, font_ui_name_buf
    add     x0, x0, :lo12:font_ui_name_buf
    ret

// font_ui_set_by_name: x0=nome -> w0=id ou -1 (fica padrao)
font_ui_set_by_name:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, #0
1:  bl      font_count
    cmp     w20, w0
    b.ge    9f
    mov     w0, w20
    bl      font_name
    mov     x21, x0
    mov     w22, #0
2:  ldrb    w9, [x19, x22]
    ldrb    w10, [x21, x22]
    cmp     w9, w10
    b.ne    3f
    cbz     w9, 4f
    add     w22, w22, #1
    b       2b
3:  add     w20, w20, #1
    b       1b
4:  mov     w0, w20
    bl      font_ui_set
    mov     w0, w20
    b       8f
9:  mov     w0, #0
    bl      font_ui_set
    mov     w0, #-1
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// papeis: 0 pequeno, 1 corpo, 2 titulo -> tamanho/estilo
fnt_ui_role:                        // w0=papel -> w0 tam w1 estilo
    adrp    x1, font_ui_size
    add     x1, x1, :lo12:font_ui_size
    ldr     w1, [x1]
    cmp     w0, #0
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    mov     w0, w1
    mov     w1, #0
    ret
1:  sub     w0, w1, #3
    mov     w1, #0
    ret
2:  add     w0, w1, #6
    mov     w1, #FONT_BOLD
    ret

font_ui_line_height:                // w0=papel -> w0 px
    stp     x19, x30, [sp, #-16]!
    bl      fnt_ui_role
    mov     w2, w1
    mov     w1, w0
    adrp    x0, font_ui_id
    add     x0, x0, :lo12:font_ui_id
    ldr     w0, [x0]
    bl      font_line_height
    ldp     x19, x30, [sp], #16
    ret

// font_draw_ui_*: w0=x w1=y x2=str w3=cor (como draw_text_*)
font_draw_ui_small:
    mov     w4, #0
    b       fnt_draw_ui
font_draw_ui_body:
    mov     w4, #1
    b       fnt_draw_ui
font_draw_ui_title:
    mov     w4, #2
    b       fnt_draw_ui
fnt_draw_ui:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    mov     w0, w4
    bl      fnt_ui_role
    str     w0, [sp, #40]
    str     w1, [sp, #44]
    mov     w0, w19
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    adrp    x4, font_ui_id
    add     x4, x4, :lo12:font_ui_id
    ldr     w4, [x4]
    ldr     w5, [sp, #40]
    ldr     w6, [sp, #44]
    bl      font_draw
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

font_width_ui_small:
    mov     w1, #0
    b       fnt_width_ui
font_width_ui_body:
    mov     w1, #1
    b       fnt_width_ui
font_width_ui_title:
    mov     w1, #2
    b       fnt_width_ui
fnt_width_ui:                       // x0=str w1=papel
    stp     x19, x30, [sp, #-32]!
    str     x0, [sp, #16]
    mov     w0, w1
    bl      fnt_ui_role
    mov     w2, w0
    mov     w3, w1
    ldr     x0, [sp, #16]
    adrp    x1, font_ui_id
    add     x1, x1, :lo12:font_ui_id
    ldr     w1, [x1]
    bl      font_measure
    ldp     x19, x30, [sp], #32
    ret

// ---------- parser de informacoes (nome/estilo) ----------
// fnt_name_str: x0=dados w1=tamanho w2=nameID x3=dst w4=max
// -> w0=1 se encontrou. Prefere (3,1) UTF-16BE, depois (0,*),
// depois (1,0) Mac ASCII.
// Slots: pass@72 i@76 platform@80 len@84
fnt_name_str:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // dados
    mov     w20, w1                 // tamanho
    mov     w21, w2                 // nameID
    mov     x22, x3                 // dst
    mov     w23, w4                 // max
    movz    w2, #28005         // name
    movk    w2, #28257, lsl #16
    bl      fnt_find_table
    cbz     x0, fns_no
    mov     x24, x0                 // tabela name
    mov     w25, w1                 // comprimento
    add     x0, x24, #2
    bl      fnt_be16                // count
    mov     w26, w0
    str     wzr, [sp, #72]          // pass=0
fns_pass:
    ldr     w9, [sp, #72]
    cmp     w9, #3
    b.ge    fns_no
    str     wzr, [sp, #76]          // i=0
fns_loop:
    ldr     w10, [sp, #76]
    cmp     w10, w26
    b.ge    fns_pass_next
    mov     w11, #12
    mul     w11, w10, w11
    add     x12, x24, #6
    add     x12, x12, w11, uxtw     // registro
    mov     x0, x12
    bl      fnt_be16                // platformID
    str     w0, [sp, #80]
    ldr     w10, [sp, #76]
    mov     w11, #12
    mul     w11, w10, w11
    add     x12, x24, #6
    add     x12, x12, w11, uxtw
    add     x0, x12, #6
    bl      fnt_be16                // nameID do registro
    cmp     w0, w21
    b.ne    fns_next
    ldr     w13, [sp, #80]          // platform
    ldr     w9, [sp, #72]           // pass
    cmp     w9, #0
    b.ne    1f
    cmp     w13, #3
    b.ne    fns_next
    b       fns_take
1:  cmp     w9, #1
    b.ne    2f
    cbnz    w13, fns_next
    b       fns_take
2:  cmp     w13, #1
    b.ne    fns_next
fns_take:
    ldr     w10, [sp, #76]
    mov     w11, #12
    mul     w11, w10, w11
    add     x12, x24, #6
    add     x12, x12, w11, uxtw
    add     x0, x12, #8
    bl      fnt_be16                // length
    str     w0, [sp, #84]
    ldr     w10, [sp, #76]
    mov     w11, #12
    mul     w11, w10, w11
    add     x12, x24, #6
    add     x12, x12, w11, uxtw
    add     x0, x12, #10
    bl      fnt_be16                // offset
    mov     w15, w0
    add     x0, x24, #4
    str     w15, [sp, #88]
    bl      fnt_be16                // stringOffset
    ldr     w15, [sp, #88]
    add     w0, w0, w15
    cmp     w0, w25
    b.ge    fns_next
    add     x16, x24, w0, uxtw      // ptr da string
    ldr     w14, [sp, #84]          // length
    ldr     w13, [sp, #80]          // platform
    cmp     w13, #1
    b.eq    fns_mac
    mov     w17, #0
    mov     w18, #0
1:  add     w0, w17, #1
    cmp     w0, w14
    b.ge    2f
    cmp     w18, w23
    b.ge    2f
    ldrb    w0, [x16, x17]
    add     w17, w17, #1
    ldrb    w1, [x16, x17]
    add     w17, w17, #1
    cbnz    w0, 3f
    mov     w0, w1
    b       4f
3:  mov     w0, #'?'
4:  cbz     w0, 1b
    strb    w0, [x22, x18]
    add     w18, w18, #1
    b       1b
2:  strb    wzr, [x22, x18]
    cbz     w18, fns_next
    mov     w0, #1
    b       fns_ret
fns_mac:
    mov     w17, #0
1:  cmp     w17, w14
    b.ge    2f
    cmp     w17, w23
    b.ge    2f
    ldrb    w0, [x16, x17]
    strb    w0, [x22, x17]
    add     w17, w17, #1
    b       1b
2:  strb    wzr, [x22, x17]
    cbz     w17, fns_next
    mov     w0, #1
    b       fns_ret
fns_next:
    ldr     w10, [sp, #76]
    add     w10, w10, #1
    str     w10, [sp, #76]
    b       fns_loop
fns_pass_next:
    ldr     w9, [sp, #72]
    add     w9, w9, #1
    str     w9, [sp, #72]
    b       fns_pass
fns_no:
    strb    wzr, [x22]
    mov     w0, #0
fns_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// font_parse_info: x0=dados x1=tamanho x2=info(128B)
// -> w0 erro (0 ok). Familia/estilo lidos da tabela name.
font_parse_info:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w9, #0
1:  cmp     w9, #128
    b.ge    2f
    strb    wzr, [x21, x9]
    add     w9, w9, #1
    b       1b
2:  mov     x0, x19
    mov     w1, w20
    bl      fnt_face_parse
    str     w0, [x21, #112]
    cbnz    w0, fpi_ret
    adrp    x0, fnt_upem
    add     x0, x0, :lo12:fnt_upem
    ldr     w0, [x0]
    str     w0, [x21, #92]
    adrp    x0, fnt_num_glyphs
    add     x0, x0, :lo12:fnt_num_glyphs
    ldr     w0, [x0]
    str     w0, [x21, #96]
    adrp    x0, fnt_asc
    add     x0, x0, :lo12:fnt_asc
    ldr     w0, [x0]
    str     w0, [x21, #100]
    adrp    x0, fnt_desc
    add     x0, x0, :lo12:fnt_desc
    ldr     w0, [x0]
    str     w0, [x21, #104]
    // familia: nameID 16 (tipografica) ou 1
    mov     x0, x19
    mov     w1, w20
    mov     w2, #16
    mov     x3, x21
    mov     w4, #47
    bl      fnt_name_str
    cbnz    w0, 3f
    mov     x0, x19
    mov     w1, w20
    mov     w2, #1
    mov     x3, x21
    mov     w4, #47
    bl      fnt_name_str
3:  // estilo: nameID 17 ou 2
    mov     x0, x19
    mov     w1, w20
    mov     w2, #17
    add     x3, x21, #48
    mov     w4, #31
    bl      fnt_name_str
    cbnz    w0, 4f
    mov     x0, x19
    mov     w1, w20
    mov     w2, #2
    add     x3, x21, #48
    mov     w4, #31
    bl      fnt_name_str
4:  // OS/2: peso@4, fsSelection@62 (bit0 italico, bit5 negrito)
    mov     x0, x19
    mov     w1, w20
    movz    w2, #12082         // OS/2
    movk    w2, #20307, lsl #16
    bl      fnt_find_table
    cbz     x0, fpi_macstyle
    mov     x22, x0
    add     x0, x22, #4
    bl      fnt_be16
    str     w0, [x21, #80]
    add     x0, x22, #62
    bl      fnt_be16
    tst     w0, #1
    cset    w1, ne
    str     w1, [x21, #84]
    tst     w0, #32
    cset    w1, ne
    str     w1, [x21, #88]
fpi_macstyle:
    // head.macStyle como reserva (bit0 negrito, bit1 italico)
    adrp    x0, fnt_mac_style
    add     x0, x0, :lo12:fnt_mac_style
    ldr     w0, [x0]
    tst     w0, #1
    b.eq    5f
    mov     w1, #1
    str     w1, [x21, #88]
5:  tst     w0, #2
    b.eq    6f
    mov     w1, #1
    str     w1, [x21, #84]
6:  // peso >=600 conta como negrito se nada disse
    ldr     w0, [x21, #80]
    cmp     w0, #600
    b.lt    7f
    mov     w1, #1
    str     w1, [x21, #88]
7:  // post.isFixedPitch@12 -> mono
    mov     x0, x19
    mov     w1, w20
    movz    w2, #29556         // post
    movk    w2, #28783, lsl #16
    bl      fnt_find_table
    cbz     x0, fpi_done
    add     x0, x0, #12
    bl      fnt_be32
    cmp     w0, #0
    cset    w0, ne
    str     w0, [x21, #108]
fpi_done:
    mov     w0, #0
fpi_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

font_error_str:                     // w0=codigo -> x0 mensagem
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #3
    b.eq    3f
    cmp     w0, #4
    b.eq    4f
    cmp     w0, #5
    b.eq    5f
    cmp     w0, #6
    b.eq    6f
    cmp     w0, #7
    b.eq    7f
    cmp     w0, #9
    b.eq    9f
    adrp    x0, str_font_err0
    add     x0, x0, :lo12:str_font_err0
    ret
1:  adrp    x0, str_font_err1
    add     x0, x0, :lo12:str_font_err1
    ret
2:  adrp    x0, str_font_err2
    add     x0, x0, :lo12:str_font_err2
    ret
3:  adrp    x0, str_font_err3
    add     x0, x0, :lo12:str_font_err3
    ret
4:  adrp    x0, str_font_err4
    add     x0, x0, :lo12:str_font_err4
    ret
5:  adrp    x0, str_font_err5
    add     x0, x0, :lo12:str_font_err5
    ret
6:  adrp    x0, str_font_err6
    add     x0, x0, :lo12:str_font_err6
    ret
7:  adrp    x0, str_font_err7
    add     x0, x0, :lo12:str_font_err7
    ret
9:  adrp    x0, str_font_err9
    add     x0, x0, :lo12:str_font_err9
    ret

// ---------- instalacao em /Sistema/Fontes ----------
// font_install_info: x0=caminho x1=info -> w0 erro.
// Le e analisa sem instalar (dialogo de confirmacao).
font_install_info:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    adrp    x1, font_stage
    add     x1, x1, :lo12:font_stage
    mov     w2, #FONT_FILE_MAX
    bl      fs_read_path
    cmp     w0, #0
    b.le    7f
    mov     w1, w0
    adrp    x0, font_stage
    add     x0, x0, :lo12:font_stage
    mov     x2, x20
    bl      font_parse_info
    b       8f
7:  mov     w0, #7
    str     w0, [x20, #112]
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fnt_basename: x0=caminho -> x0 nome base
fnt_basename:
    mov     x1, x0
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    cbz     w3, 2f
    cmp     w3, #'/'
    b.ne    3f
    add     x1, x0, x2
    add     x1, x1, #1
3:  add     w2, w2, #1
    b       1b
2:  mov     x0, x1
    ret

// fnt_has_font_ext: x0=nome -> w0 1 se .ttf/.otf (sem caixa)
fnt_has_font_ext:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fnt_strlen
    cmp     w0, #5
    b.lt    9f
    sub     w0, w0, #4
    add     x19, x19, w0, uxtw      // ".ttf"
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.ne    9f
    ldrb    w0, [x19, #1]
    orr     w0, w0, #32
    cmp     w0, #'t'
    b.eq    1f
    cmp     w0, #'o'
    b.ne    9f
1:  ldrb    w0, [x19, #2]
    orr     w0, w0, #32
    cmp     w0, #'t'
    b.ne    9f
    ldrb    w0, [x19, #3]
    orr     w0, w0, #32
    cmp     w0, #'f'
    b.ne    9f
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x19, x30, [sp], #16
    ret

// font_install_file: x0=caminho -> w0=id ou -erro.
// So deve ser chamado depois da confirmacao do utilizador
// (Configuracoes > Fontes pergunta antes; duplo clique no
// Gerenciador abre essa seccao/dialogo, nao instala direto).
font_install_file:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // caminho origem
    // ler + analisar primeiro (nada fica instalado se falhar)
    adrp    x1, font_stage
    add     x1, x1, :lo12:font_stage
    mov     w2, #FONT_FILE_MAX
    bl      fs_read_path
    cmp     w0, #0
    b.le    fif_fs_err
    cmp     w0, #FONT_FILE_MAX
    b.ge    fif_big
    mov     w20, w0                 // tamanho
    adrp    x0, font_stage
    add     x0, x0, :lo12:font_stage
    mov     w1, w20
    adrp    x2, fnt_info_scratch
    add     x2, x2, :lo12:fnt_info_scratch
    bl      font_parse_info
    cbnz    w0, fif_neg
    // destino /Sistema/Fontes/<base>
    mov     x0, x19
    bl      fnt_basename
    mov     x21, x0
    adrp    x0, fnt_dest_path
    add     x0, x0, :lo12:fnt_dest_path
    adrp    x1, str_font_dir_slash
    add     x1, x1, :lo12:str_font_dir_slash
    mov     w2, #100
    bl      fnt_strcpy_lim
    adrp    x0, fnt_dest_path
    add     x0, x0, :lo12:fnt_dest_path
    bl      fnt_strlen
    adrp    x1, fnt_dest_path
    add     x1, x1, :lo12:fnt_dest_path
    add     x0, x1, w0, uxtw
    mov     x1, x21
    mov     w2, #55
    bl      fnt_strcpy_lim
    // ja esta em /Sistema/Fontes? entao so registar
    mov     x0, x19
    adrp    x1, fnt_dest_path
    add     x1, x1, :lo12:fnt_dest_path
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    fif_copy
    cbz     w3, fif_scan
    add     w2, w2, #1
    b       1b
fif_copy:
    adrp    x0, str_font_sistema
    add     x0, x0, :lo12:str_font_sistema
    bl      fs_mkdir                // pode ja existir: ignorar
    adrp    x0, str_font_dir
    add     x0, x0, :lo12:str_font_dir
    bl      fs_mkdir
    adrp    x0, fnt_dest_path
    add     x0, x0, :lo12:fnt_dest_path
    adrp    x1, font_stage
    add     x1, x1, :lo12:font_stage
    mov     w2, w20
    bl      fs_write_path
    cbnz    w0, fif_fs_err
fif_scan:
    bl      font_scan_installed
    // encontrar o id pelo caminho de destino
    mov     w21, #FONT_BUILTIN_N
1:  bl      font_count
    cmp     w21, w0
    b.ge    fif_full
    mov     w0, w21
    bl      font_installed_path
    cbz     x0, 2f
    mov     x22, x0
    adrp    x1, fnt_dest_path
    add     x1, x1, :lo12:fnt_dest_path
    mov     w2, #0
3:  ldrb    w3, [x22, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    2f
    cbz     w3, 4f
    add     w2, w2, #1
    b       3b
4:  mov     w0, w21
    b       fif_ret
2:  add     w21, w21, #1
    b       1b
fif_full:
    mov     w0, #-6
    b       fif_ret
fif_big:
    mov     w0, #-5
    b       fif_ret
fif_fs_err:
    mov     w0, #-7
    b       fif_ret
fif_neg:
    neg     w0, w0
fif_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

font_installed_path:                // w0=id -> x0 caminho ou 0
    stp     x19, x30, [sp, #-16]!
    bl      fnt_inst_entry
    cbz     x0, 9f
    add     x0, x0, #104
    b       8f
9:  mov     x0, #0
8:  ldp     x19, x30, [sp], #16
    ret

font_entry_error:                   // w0=id -> w0 erro
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #FONT_BUILTIN_N
    b.ge    1f
    mov     w0, #0
    b       8f
1:  bl      fnt_inst_entry
    cbz     x0, 9f
    ldr     w0, [x0, #16]
    b       8f
9:  mov     w0, #9
8:  ldp     x19, x30, [sp], #16
    ret

// font_remove_installed: w0=id -> w0 0 ou -erro.
// So instaladas: as incluidas/padrao sao protegidas (-9).
font_remove_installed:
    stp     x19, x30, [sp, #-32]!
    str     x0, [sp, #16]
    cmp     w0, #FONT_BUILTIN_N
    b.lt    9f
    bl      fnt_inst_entry
    cbz     x0, 9f
    add     x0, x0, #104            // caminho
    // copiar caminho (a re-varredura apaga o registro)
    mov     x1, x0
    adrp    x0, fnt_dest_path
    add     x0, x0, :lo12:fnt_dest_path
    mov     w2, #100
    bl      fnt_strcpy_lim
    adrp    x0, fnt_dest_path
    add     x0, x0, :lo12:fnt_dest_path
    bl      fs_delete_tree
    cbnz    w0, 7f
    bl      font_scan_installed
    mov     w0, #0
    b       8f
7:  mov     w0, #-7
    b       8f
9:  mov     w0, #-9
8:  ldp     x19, x30, [sp], #32
    ret

// font_scan_installed: (re)le /Sistema/Fontes p/ o registro.
// Entradas com erro (ex.: CFF) ficam listadas com o nome do
// arquivo e font_entry_error != 0, para poderem ser
// removidas em Configuracoes > Fontes; nao desenham.
// -> w0 total de fontes (incluidas + instaladas)
font_scan_installed:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // guardar nome da fonte da interface p/ restaurar
    adrp    x0, fnt_ui_saved_name
    add     x0, x0, :lo12:fnt_ui_saved_name
    adrp    x1, font_ui_name_buf
    add     x1, x1, :lo12:font_ui_name_buf
    mov     w2, #63
    bl      fnt_strcpy_lim
    adrp    x0, font_installed_n
    add     x0, x0, :lo12:font_installed_n
    str     wzr, [x0]
    adrp    x0, fnt_pool_used
    add     x0, x0, :lo12:fnt_pool_used
    str     wzr, [x0]
    adrp    x0, str_font_dir
    add     x0, x0, :lo12:str_font_dir
    adrp    x1, fnt_dirents
    add     x1, x1, :lo12:fnt_dirents
    mov     w2, #32
    bl      fs_list_path
    cmp     w0, #0
    b.le    fsi_done
    mov     w19, w0                 // n entradas
    mov     w20, #0                 // i
fsi_loop:
    cmp     w20, w19
    b.ge    fsi_done
    adrp    x0, font_installed_n
    add     x0, x0, :lo12:font_installed_n
    ldr     w0, [x0]
    cmp     w0, #FONT_MAX_INSTALLED
    b.ge    fsi_done
    mov     w9, #288
    mul     w9, w20, w9
    adrp    x21, fnt_dirents
    add     x21, x21, :lo12:fnt_dirents
    add     x21, x21, w9, uxtw      // dirent v4: nome[256] tam@256 tipo@268
    ldr     w9, [x21, #268]
    cbnz    w9, fsi_next            // pasta: ignorar
    mov     x0, x21
    bl      fnt_has_font_ext
    cbz     w0, fsi_next
    // entrada do registro
    adrp    x0, font_installed_n
    add     x0, x0, :lo12:font_installed_n
    ldr     w22, [x0]               // indice
    mov     w9, #160
    mul     w9, w22, w9
    adrp    x23, font_installed
    add     x23, x23, :lo12:font_installed
    add     x23, x23, w9, uxtw
    mov     w9, #0
1:  cmp     w9, #160
    b.ge    2f
    strb    wzr, [x23, x9]
    add     w9, w9, #1
    b       1b
2:  // caminho completo na entrada (+104)
    add     x0, x23, #104
    adrp    x1, str_font_dir_slash
    add     x1, x1, :lo12:str_font_dir_slash
    mov     w2, #20
    bl      fnt_strcpy_lim
    add     x0, x23, #104
    bl      fnt_strlen
    mov     w9, w0
    add     x0, x23, #104
    add     x0, x0, w9, uxtw
    mov     x1, x21
    mov     w2, #31
    bl      fnt_strcpy_lim
    // familia provisoria = nome do arquivo (se der erro)
    add     x0, x23, #24
    mov     x1, x21
    mov     w2, #47
    bl      fnt_strcpy_lim
    // tamanho e espaco no pool
    ldr     x24, [x21, #256]        // tamanho u64
    mov     x9, #1048576
    cmp     x24, x9
    b.gt    fsi_too_big
    mov     w24, w24
    adrp    x0, fnt_pool_used
    add     x0, x0, :lo12:fnt_pool_used
    ldr     w9, [x0]
    add     w10, w9, w24
    cmp     w10, #FONT_POOL_SIZE
    b.gt    fsi_full
    str     w9, [sp, #56]           // offset no pool
    adrp    x0, font_pool
    add     x0, x0, :lo12:font_pool
    add     x0, x0, w9, uxtw
    str     x0, [x23]               // dados residentes
    // ler arquivo p/ o pool
    add     x0, x23, #104
    ldr     x1, [x23]
    mov     w2, #FONT_FILE_MAX
    bl      fs_read_path
    cmp     w0, #0
    b.le    fsi_fs_err
    str     w0, [x23, #8]           // tamanho lido
    mov     w24, w0
    ldr     x0, [x23]
    mov     w1, w24
    adrp    x2, fnt_info_scratch
    add     x2, x2, :lo12:fnt_info_scratch
    bl      font_parse_info
    cbnz    w0, fsi_parse_err
    // preencher registro a partir do info
    adrp    x9, fnt_info_scratch
    add     x9, x9, :lo12:fnt_info_scratch
    add     x0, x23, #24
    mov     x1, x9
    mov     w2, #47
    bl      fnt_strcpy_lim
    adrp    x9, fnt_info_scratch
    add     x9, x9, :lo12:fnt_info_scratch
    add     x0, x23, #72
    add     x1, x9, #48
    mov     w2, #31
    bl      fnt_strcpy_lim
    adrp    x9, fnt_info_scratch
    add     x9, x9, :lo12:fnt_info_scratch
    ldr     w0, [x9, #80]
    str     w0, [x23, #20]          // peso
    mov     w10, #1                 // residente
    ldr     w0, [x9, #88]
    cbz     w0, 3f
    orr     w10, w10, #4
3:  ldr     w0, [x9, #84]
    cbz     w0, 4f
    orr     w10, w10, #8
4:  ldr     w0, [x9, #108]
    cbz     w0, 5f
    orr     w10, w10, #16
5:  str     w10, [x23, #12]
    str     wzr, [x23, #16]
    // confirmar consumo do pool (alinhado a 4)
    ldr     w9, [sp, #56]
    add     w9, w9, w24
    add     w9, w9, #3
    and     w9, w9, #~3
    adrp    x0, fnt_pool_used
    add     x0, x0, :lo12:fnt_pool_used
    str     w9, [x0]
    b       fsi_register
fsi_too_big:
    mov     w0, #5
    str     w0, [x23, #16]
    b       fsi_register
fsi_full:
    mov     w0, #6
    str     w0, [x23, #16]
    b       fsi_register
fsi_fs_err:
    mov     w0, #7
    str     w0, [x23, #16]
    b       fsi_register
fsi_parse_err:
    str     w0, [x23, #16]          // ex.: 2 = CFF
    str     xzr, [x23]
    str     wzr, [x23, #8]
    // pool nao consumido (offset nao confirmado)
fsi_register:
    adrp    x0, font_installed_n
    add     x0, x0, :lo12:font_installed_n
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, font_installed_n
    add     x1, x1, :lo12:font_installed_n
    str     w0, [x1]
fsi_next:
    add     w20, w20, #1
    b       fsi_loop
fsi_done:
    bl      font_cache_clear
    adrp    x0, fnt_ui_saved_name
    add     x0, x0, :lo12:fnt_ui_saved_name
    bl      font_ui_set_by_name
    bl      font_count
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- textos e dados ----------
.section .rodata,"a",@progbits
str_font_unknown:   .asciz "?"
str_font_styles4:   .asciz "Regular, Negrito, Italico, Negrito Italico"
str_font_styles_synth: .asciz "Regular, Negrito (italico sintetizado)"
str_font_installed_lic: .asciz "instalada pelo utilizador"
str_font_preview:   .asciz "Ag \341\351\355\363\372 \343\365\347 123"
str_font_preview_short: .asciz "Ag \341\347\343o"
str_font_ellipsis:  .asciz "\342\200\246"
str_font_sistema:   .asciz "/Sistema"
str_font_dir:       .asciz "/Sistema/Fontes"
str_font_dir_slash: .asciz "/Sistema/Fontes/"
str_font_err0: .asciz "Fonte OK."
str_font_err1: .asciz "Formato nao reconhecido: nao e uma fonte TrueType/OpenType (TTC e WOFF nao sao suportados)."
str_font_err2: .asciz "Fonte OTF/CFF nao suportada: so fontes com contornos TrueType (glyf). Converta para TTF e tente de novo."
str_font_err3: .asciz "Fonte corrompida ou com tabelas em falta."
str_font_err4: .asciz "Mapa de caracteres (cmap) nao suportado."
str_font_err5: .asciz "Fonte grande demais (limite de 1 MiB por arquivo)."
str_font_err6: .asciz "Sem espaco para mais fontes instaladas."
str_font_err7: .asciz "Nao foi possivel ler ou gravar o arquivo da fonte."
str_font_err9: .asciz "Fonte nao encontrada ou protegida (as incluidas nao podem ser removidas)."

.section .data,"aw",@progbits
.align 2
font_ui_id:     .word 0
font_ui_size:   .word 15

.section .bss,"aw",@nobits
.align 3
font_ui_name_buf: .space 64
fnt_ui_saved_name: .space 64
font_installed_n: .word 0
fnt_pool_used:  .word 0
font_installed: .space FONT_MAX_INSTALLED*160
font_pool:      .space FONT_POOL_SIZE
font_stage:     .space FONT_FILE_MAX
fnt_info_scratch: .space 128
fnt_dest_path:  .space 128
fnt_dirents:    .space 32*288
fnt_data:       .quad 0
fnt_len:        .word 0
fnt_upem:       .word 0
fnt_asc:        .word 0
fnt_desc:       .word 0
fnt_num_glyphs: .word 0
fnt_num_hmetrics: .word 0
fnt_loca_fmt:   .word 0
fnt_mac_style:  .word 0
fnt_hmtx:       .quad 0
fnt_loca:       .quad 0
fnt_glyf:       .quad 0
fnt_glyf_len:   .word 0
fnt_cmap_sub:   .quad 0
fnt_cmap_fmt:   .word 0
fnt_shear:      .word 0
fnt_fake_bold:  .word 0
fnt_tmp_ncont:  .word 0
fnt_tmp_total:  .word 0
fnt_npts:       .word 0
fnt_ncont:      .word 0
fnt_pts_x:      .space 2048*4
fnt_pts_y:      .space 2048*4
fnt_pts_on:     .space 2048
fnt_cont_start: .space 64*4
fnt_cont_count: .space 64*4
fnt_tmp_flags:  .space 2048
fnt_tmp_x:      .space 2048*4
fnt_tmp_y:      .space 2048*4
fnt_flat_size:  .word 0
fnt_flat_cur_x: .word 0
fnt_flat_cur_y: .word 0
fnt_flat_start_x: .word 0
fnt_flat_start_y: .word 0
fnt_nedges:     .word 0
fnt_edges:      .space 4096*16
fnt_inter:      .space 256*8
fnt_bmp_w:      .word 0
fnt_bmp_h:      .word 0
fnt_bmp_xoff:   .word 0
fnt_bmp_ytop:   .word 0
fnt_bmp_scratch: .space 160*160
fnt_cache:      .space FONT_CACHE_SLOTS*32
fnt_cache_next: .word 0
fnt_cache_hits: .word 0
fnt_cache_misses: .word 0
fnt_arena_used: .word 0
fnt_arena:      .space FONT_ARENA_SIZE
fnt_fit_buf:    .space 256
fnt_fit_len:    .word 0
fnt_cp_buf:     .space 8

// Dados das 10 familias incluidas (subsets TrueType).
.include "fonts_data.inc"
.section .text,"ax",@progbits
