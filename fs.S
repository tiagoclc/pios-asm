.section .text,"ax",@progbits
// ============================================================
// PiOSFS v4 - sistema de arquivos, leitura e escrita, particao 2.
// So o formato atual v4 (PIOSFS04), ligado ao kernel atras da
// API publica de sempre (dirent alargado, ver abaixo).
// Formatos antigos nao sao lidos nem convertidos: nunca foram
// instalados em maquina real, sem compatibilidade a manter.
// Formato completo em docs/PIOSFS-V4-E-USUARIOS.md e no modelo
// executavel tools/piosfs4.py; nucleo CRC/nomes/diario em fs4.S.
//
// FORMATO v4 (blocos de 512B, relativos ao inicio da particao):
//   bloco 0/1   superbloco + copia de reserva (CRC32 @88)
//   tabela      max_entries blocos, 1 entrada de 512B/bloco:
//               nome[256] UTF-8 (ate 255B), u64 tamanho @256,
//               u32 pai @264, u8 tipo @268, u8 flags @269
//               (bit0=sistema), u16 dono @270, u16 modo @272,
//               u32 n_extents @276, extents[16] @280
//               {u32 inicio, u32 n}, u32 overflow @408,
//               u64 seq @416, u32 crc32 dados @424
//   bitmap      1 bit/bloco; area gerida = particao inteira
//               (GB conforme o cartao; mkfs dimensiona)
//   diario      transacoes de metadados (max 64 blocos: o
//               bloco de alvos guarda 64 LBAs u64)
//   dados       extents copy-on-write (sem FAT/contiguidade)
// Superbloco @92: u64 data_min = primeiro bloco que pode ser
// dado (0 = data_start, imagens nunca expandidas). Depois de
// uma expansao a tabela/bitmap/diario novos vivem na area
// acrescentada (table_lba > data_min) e os extents antigos
// continuam validos a partir de data_min; o alocador varre de
// data_min e o bitmap marca os metadados onde estiverem.
// EXPANSAO P/ O CARTAO INTEIRO (fs_expand_if_needed, no
// fs_mount apos recuperar o diario): o sd.S le o CSD (CMD9)
// p/ sd_card_sectors; se o cartao for maior que a particao/
// FS (imagem pequena gravada num cartao de 16/32/64/128 GB),
// 1) alarga a particao 2 no MBR, 2) constroi tabela maior
// (entradas conforme o tamanho, teto 65536), bitmap novo e
// diario zerado NA AREA ACRESCENTADA, copiando tabela/bitmap
// antigos (arquivos e extents intactos, nada se move),
// 3) flush, 4) superbloco novo no bloco 1 (reserva), flush,
// 5) superbloco novo no bloco 0, flush. Corte em qualquer
// ponto: antes do passo 5 monta o layout antigo e o arranque
// seguinte repete (idempotente, sobrescreve a area nova);
// bloco 0 rasgado no passo 5 repoe-se da reserva nova. Erro
// de IO a meio nao impede montar o layout antigo.
// O id de uma entrada e slot+1; a raiz e o id 0 (sintetica).
// Entradas: 1024..65536 conforme a area (2 GB -> 8192).
// Nome ate 255 bytes UTF-8 validado, profundidade ate 32,
// caminho ate 1023 bytes, arquivo com tamanho u64 (API de
// leitura/escrita por buffer continua u32; copia em streaming
// nao tem esse limite).
//
// CACHE: a tabela vive em RAM como dirents de 288B
// (fs_table, max 65536 entradas = 18,9 MB de .bss; o teto e
// o PIA_BASE de 256 MiB, ver linker.ld). fs_mount relê MBR +
// superbloco + cabecalho do diario em cada chamada e so
// recarrega tabela+bitmap se o seq/layout mudou (as escritas
// proprias atualizam a cache e o seq). Bitmap nao vive inteiro
// em RAM: janela por bloco nas alocacoes/libertacoes e
// contagem de livres mantida em RAM (varrida na montagem).
// Trocar o cartao por outro com superbloco identico (mesmo
// seq/layout) sem reiniciar nao e detetado: limite dito.
//
// ESCRITA TRANSACIONAL (diario, como o modelo): dados novos
// copy-on-write -> metadados encenados (bitmap, entrada,
// libertacao dos antigos; alvos repetidos fundem-se) ->
// diario payload/alvos/cabecalho -> flush -> confirmacao ->
// flush (ponto atomico) -> checkpoint -> limpar diario.
// Se os metadados passarem de 62 blocos (arquivo grande ou
// muito fragmentado), o bitmap confirma em lotes antes/depois
// da entrada: corte entre fases vaza blocos (fsck acusa),
// nunca corrompe nem atribui o mesmo bloco duas vezes.
// Recuperacao na montagem: confirmacao valida reaplica;
// invalida/rasgada descarta (CRC do diario, fs4.S).
// Barreira: sd_flush espera o cartao ficar pronto entre
// fases; flush de cache interno do cartao nao existe ligado
// (limite dito em sd.S/docs; garantia em hardware por provar).
//
// PERMISSOES: as regras ligadas continuam as de caminho
// (users.S users_perm_path/fs_immutable_path nos wrappers:
// ocultacao da pasta alheia, sistema so admin/guard escreve,
// imutaveis para todos). Dono/modo/flags gravam-se por
// entrada (dono=sessao, modo pasta 755/arquivo 644/.pia 755/
// usuarios.db 600, flag sistema sob Sistema/) mas o modo nao
// e imposto alem das regras de caminho nesta fase: impor o
// modo partiria pastas criadas pelo admin para o utilizador.
//
// API PUBLICA (todas montam primeiro; fs_last_error: 0 ok,
// 1 SD/sem FS, 2 nao encontrado, 3 ja existe, 4 nome/caminho
// invalido, 6 sem espaco/tabela cheia/fragmentacao extrema,
// 7 nao e pasta / e pasta, 8 profundidade/ciclo,
// 9 destino dentro da origem, 10 permissao/protegido):
//   fs_mount            -> w0=0 ok, 1 erro SD/MBR/corrupcao,
//                          2 sem magic v4
//   fs_resolve_path     x0=caminho -> w0=id (0=raiz) ou -1
//   fs_stat_id          w0=id x1=out288 -> w0=0/-1
//   fs_stat_path        x0=caminho x1=out288 -> w0=0/-1
//     out288 (dirent): nome[256], u64 tamanho @256,
//     u32 id @264, u32 tipo @268 (0 arquivo, 1 pasta),
//     i32 pai @272, u16 dono @276, u16 modo @278,
//     u32 flags @280, u32 reservado @284
//     (raiz: nome "/", id 0, tipo 1, pai -1)
//   fs_list_dir         w0=id_pasta x1=out w2=max -> w0=n
//     escritos (dirents de 288B, ordem de slot; max=0 conta)
//   fs_list_path        x0=caminho x1=out w2=max -> w0=n/-1
//   fs_mkdir            x0=caminho -> w0=id/-1
//   fs_mkdir_id         w0=id_pai x1=nome -> w0=id/-1
//   fs_create_file      x0=caminho -> w0=id/-1 (vazio)
//   fs_read_path        x0=caminho x1=buf w2=max -> w0=bytes/-1
//   fs_read_at          x0=caminho x1=buf w2=max w3=offset
//   fs_write_path       x0=caminho x1=buf w2=tamanho -> w0=0/1
//   fs_move             x0=origem x1=destino -> w0=0/-1
//   fs_rename_path      alias de fs_move
//   fs_delete_tree      x0=caminho -> w0=0/-1 (recursivo em
//                       lotes; recusa raiz, Lixeira e pastas
//                       da estrutura)
//   fs_delete_tree_id   w0=id -> w0=0/-1
//   fs_trash_path       x0=caminho -> w0=0/-1 (move para
//                       Sistema/Lixeira; colisao ganha -2..-9)
//   fs_space_info       x0=out64 -> w0=0/-1: u64 total_bytes
//     @0, usado_bytes @8, livre_bytes @16, u32 entradas @24,
//     max_entradas @28, versao @32, tamanho_bloco @36,
//     u64 livre_blocos @40, total_blocos @48, reservado @56
//   fs_path_of          w0=id x1=buf w2=max -> w0=bytes/-1
//   fs_parent_of        w0=id -> w0=id_pai ou -1
//   fs_copy_path        x0=origem x1=destino -> w0=0/-1
//                       (streaming, sem limite de buffer)
//   fs_stats            x0=out56: u32 arquivos @0, pastas @4,
//     u64 bytes @8, .pia @16, imagens @24, audio @32,
//     video @40, documentos @48
// Caminhos: "Documentos/nota.txt", "/Documentos/nota.txt",
// "" e "/" = raiz; "." ignorado, ".." sobe; '/' final ignorado.
//
// API LEGADA (assinaturas como antes): fs_read_file (nome
// simples cai para o primeiro arquivo com esse nome base fora
// da lixeira), fs_write_file, fs_delete_file, fs_rename_file
// (destino ".lixo/<nome>" cria Sistema/Lixeira se preciso).
// Globais: fs_table (cache dirent 288B; nome @0, tipo @268,
// pai @272), fs_slots (=max_entries), fs_version (=4),
// fs_file_count, fs_total_blocks (u64), fs_data_start (u64),
// fs_last_error, fs_entry_id (entrada da cache -> id).
// Limites do kernel ditos: extents por arquivo ate 8192 na
// escrita/copia/apagar (leitura em streaming sem esse teto);
// arquivo ultra-fragmentado alem disso devolve erro 6.
// Desenvolvido por tiagoclc.
// ============================================================

.equ FS_DIRENT_SIZE, 288
.equ FS_MAX_ENTRIES, 65536
.equ FS_PATH_MAX, 1024
.equ FS_MAX_DEPTH, 32
.equ FS_TXN_MAX, 64
.equ FS_EXT_MAX, 8192
.equ FS_OV_MAX, 160
.equ FS_STAGE_BLOCKS, 128

// ------------------------------------------------------------
// Utilitarios minimos (preservam x19-x28)
// ------------------------------------------------------------
fs_fail:                            // w0=codigo -> w0=-1
    adrp    x1, fs_last_error
    add     x1, x1, :lo12:fs_last_error
    str     w0, [x1]
    mov     w0, #-1
    ret

fs_memcpy:                          // x0=dst x1=src x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

fs_memset:                          // x0=dst w1=val x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    strb    w1, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

fs_memzero:                         // x0=dst x1=len
    mov     x2, x1
    mov     w1, #0
    b       fs_memset

fs_strlen:                          // x0=str -> w0=len
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// fs_blk_read/write: x0=lba relativo a particao w1=n x2=buf
// -> w0=0/-1 (erro 1 registado)
fs_blk_read:
    stp     x19, x30, [sp, #-16]!
    adrp    x19, part2_lba
    add     x19, x19, :lo12:part2_lba
    ldr     w19, [x19]
    add     x0, x0, x19
    bl      sd_read_blocks
    cbz     w0, 1f
    mov     w0, #1
    bl      fs_fail
1:  ldp     x19, x30, [sp], #16
    ret

fs_blk_write:
    stp     x19, x30, [sp, #-16]!
    adrp    x19, part2_lba
    add     x19, x19, :lo12:part2_lba
    ldr     w19, [x19]
    add     x0, x0, x19
    bl      sd_write_blocks
    cbz     w0, 1f
    mov     w0, #1
    bl      fs_fail
1:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Superbloco: construir (fs_super_build) e analisar
// ------------------------------------------------------------
// fs_super_build: x0=buf512 x1=seq w2=n_entradas
// (layout dos globais fs_total_blocks/fs_table_lba/...)
fs_super_build:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     x1, #512
    bl      fs_memzero
    movz    x0, #18768   // "PIOSFS04"
    movk    x0, #21327, lsl #16
    movk    x0, #21318, lsl #32
    movk    x0, #13360, lsl #48
    str     x0, [x19]
    mov     w0, #4
    str     w0, [x19, #8]
    mov     w0, #512
    str     w0, [x19, #12]
    str     w0, [x19, #52]          // entry_size
    adrp    x0, fs_total_blocks
    add     x0, x0, :lo12:fs_total_blocks
    ldr     x0, [x0]
    str     x0, [x19, #16]
    adrp    x0, fs_table_lba
    add     x0, x0, :lo12:fs_table_lba
    ldr     x0, [x0]
    str     x0, [x19, #24]
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w0, [x0]
    str     w0, [x19, #32]          // table_blocks
    str     w0, [x19, #36]          // max_entries
    adrp    x0, fs_bitmap_lba
    add     x0, x0, :lo12:fs_bitmap_lba
    ldr     x0, [x0]
    str     x0, [x19, #40]
    adrp    x0, fs_bitmap_blocks
    add     x0, x0, :lo12:fs_bitmap_blocks
    ldr     w0, [x0]
    str     w0, [x19, #48]
    adrp    x0, fs_journal_lba
    add     x0, x0, :lo12:fs_journal_lba
    ldr     x0, [x0]
    str     x0, [x19, #56]
    adrp    x0, fs_journal_blocks
    add     x0, x0, :lo12:fs_journal_blocks
    ldr     w0, [x0]
    str     w0, [x19, #64]
    str     x20, [x19, #72]         // seq
    str     w21, [x19, #80]         // n_entradas
    adrp    x0, fs_data_min
    add     x0, x0, :lo12:fs_data_min
    ldr     x0, [x0]
    str     x0, [x19, #92]          // data_min (0=data_start)
    mov     x0, x19
    mov     x1, #512
    bl      fs4_crc32               // crc com campo a zero
    str     w0, [x19, #88]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_super_parse: x0=bloco -> w0=0 ok/-1 layout invalido.
// Guarda candidatos em fs_cand_* (nao toca nos globais vivos
// ate a montagem decidir recarregar).
fs_super_parse:
    ldr     x1, [x0, #16]           // total
    cbz     x1, 9f
    movz    x2, #65535
    movk    x2, #65535, lsl #16
    cmp     x1, x2
    b.hi    9f                      // LBA SD e u32
    adrp    x3, fs_cand_total
    add     x3, x3, :lo12:fs_cand_total
    str     x1, [x3]
    ldr     x1, [x0, #24]           // table_lba
    cmp     x1, #2
    b.lo    9f
    adrp    x3, fs_cand_table_lba
    add     x3, x3, :lo12:fs_cand_table_lba
    str     x1, [x3]
    ldr     w1, [x0, #36]           // max_entries
    cbz     w1, 9f
    cmp     w1, #FS_MAX_ENTRIES
    b.hi    9f
    ldr     w2, [x0, #32]           // table_blocks
    cmp     w2, w1
    b.ne    9f
    adrp    x3, fs_cand_max_entries
    add     x3, x3, :lo12:fs_cand_max_entries
    str     w1, [x3]
    ldr     x2, [x0, #40]           // bitmap_lba
    adrp    x3, fs_cand_table_lba
    add     x3, x3, :lo12:fs_cand_table_lba
    ldr     x3, [x3]
    add     x3, x3, w1, uxtw
    cmp     x2, x3
    b.ne    9f
    adrp    x3, fs_cand_bitmap_lba
    add     x3, x3, :lo12:fs_cand_bitmap_lba
    str     x2, [x3]
    ldr     w1, [x0, #48]           // bitmap_blocks
    cbz     w1, 9f
    adrp    x3, fs_cand_total
    add     x3, x3, :lo12:fs_cand_total
    ldr     x3, [x3]
    add     x3, x3, #4095
    lsr     x3, x3, #12
    cmp     x1, x3
    b.ne    9f
    adrp    x3, fs_cand_bitmap_blocks
    add     x3, x3, :lo12:fs_cand_bitmap_blocks
    str     w1, [x3]
    ldr     x2, [x0, #56]           // journal_lba
    adrp    x3, fs_cand_bitmap_lba
    add     x3, x3, :lo12:fs_cand_bitmap_lba
    ldr     x3, [x3]
    add     x3, x3, w1, uxtw
    cmp     x2, x3
    b.ne    9f
    adrp    x3, fs_cand_journal_lba
    add     x3, x3, :lo12:fs_cand_journal_lba
    str     x2, [x3]
    ldr     w1, [x0, #64]           // journal_blocks
    cmp     w1, #67                 // hdr+alvos+64 payload+commit
    b.lo    9f
    adrp    x3, fs_cand_journal_blocks
    add     x3, x3, :lo12:fs_cand_journal_blocks
    str     w1, [x3]
    add     x2, x2, w1, uxtw         // data_start
    adrp    x3, fs_cand_data_start
    add     x3, x3, :lo12:fs_cand_data_start
    str     x2, [x3]
    adrp    x3, fs_cand_total
    add     x3, x3, :lo12:fs_cand_total
    ldr     x3, [x3]
    cmp     x2, x3
    b.hs    9f
    // data_min @92: 0 (nunca expandido) = data_start; senao
    // tem de ser um bloco de dados plausivel do layout antigo
    ldr     x1, [x0, #92]
    cbz     x1, 2f
    cmp     x1, #2
    b.lo    9f
    cmp     x1, x2                  // data_min <= data_start
    b.hi    9f
    b       3f
2:  mov     x1, x2
3:  adrp    x3, fs_cand_data_min
    add     x3, x3, :lo12:fs_cand_data_min
    str     x1, [x3]
    ldr     x1, [x0, #72]           // seq
    adrp    x3, fs_cand_seq
    add     x3, x3, :lo12:fs_cand_seq
    str     x1, [x3]
    ldr     w1, [x0, #80]           // n_entradas
    adrp    x3, fs_cand_n_entries
    add     x3, x3, :lo12:fs_cand_n_entries
    str     w1, [x3]
    ldr     w1, [x0, #88]           // crc
    adrp    x3, fs_cand_super_crc
    add     x3, x3, :lo12:fs_cand_super_crc
    str     w1, [x3]
    // particao tem de caber no MBR e nos LBA u32
    adrp    x1, part2_sectors
    add     x1, x1, :lo12:part2_sectors
    ldr     w1, [x1]
    cbz     w1, 1f
    adrp    x2, fs_cand_total
    add     x2, x2, :lo12:fs_cand_total
    ldr     x2, [x2]
    cmp     x2, x1
    b.hi    9f
1:  adrp    x1, part2_lba
    add     x1, x1, :lo12:part2_lba
    ldr     w1, [x1]
    adrp    x2, fs_cand_total
    add     x2, x2, :lo12:fs_cand_total
    ldr     x2, [x2]
    add     x1, x1, x2
    movz    x2, #0
    movk    x2, #1, lsl #32
    cmp     x1, x2
    b.hi    9f
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

// fs_journal_recover: -> w0=0 sem diario/nao confirmado,
// 1 recuperado, -1 erro IO. Usa fs_cand_journal_lba.
fs_journal_recover:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, fs_cand_journal_lba
    add     x0, x0, :lo12:fs_cand_journal_lba
    ldr     x19, [x0]               // journal_lba
    mov     x0, x19
    mov     w1, #1
    adrp    x2, fs_txn_hdr
    add     x2, x2, :lo12:fs_txn_hdr
    bl      fs_blk_read
    cbnz    w0, jr_io
    adrp    x0, fs_txn_hdr
    add     x0, x0, :lo12:fs_txn_hdr
    ldr     x0, [x0]
    movz    x1, #18768   // "PIOSJR04"
    movk    x1, #21327, lsl #16
    movk    x1, #21066, lsl #32
    movk    x1, #13360, lsl #48
    cmp     x0, x1
    b.ne    jr_none
    adrp    x0, fs_txn_hdr
    add     x0, x0, :lo12:fs_txn_hdr
    ldr     w20, [x0, #16]          // n
    cbz     w20, jr_none
    cmp     w20, #FS_TXN_MAX
    b.hi    jr_none
    add     x0, x19, #1
    mov     w1, #1
    adrp    x2, fs_txn_tgtblk
    add     x2, x2, :lo12:fs_txn_tgtblk
    bl      fs_blk_read
    cbnz    w0, jr_io
    add     x0, x19, #2
    mov     w1, w20
    adrp    x2, fs_txn_payload
    add     x2, x2, :lo12:fs_txn_payload
    bl      fs_blk_read
    cbnz    w0, jr_io
    add     x0, x19, #2
    add     x0, x0, w20, uxtw
    mov     w1, #1
    adrp    x2, fs_txn_commit_blk
    add     x2, x2, :lo12:fs_txn_commit_blk
    bl      fs_blk_read
    cbnz    w0, jr_io
    adrp    x0, fs_txn_hdr
    add     x0, x0, :lo12:fs_txn_hdr
    adrp    x1, fs_txn_tgtblk
    add     x1, x1, :lo12:fs_txn_tgtblk
    adrp    x2, fs_txn_payload
    add     x2, x2, :lo12:fs_txn_payload
    mov     w3, w20
    adrp    x4, fs_txn_commit_blk
    add     x4, x4, :lo12:fs_txn_commit_blk
    bl      fs4_journal_valid
    cbz     w0, jr_none             // rasgada: descarta
    // reaplicar payload nos alvos (idempotente)
    mov     w21, #0
jr_apply:
    cmp     w21, w20
    b.ge    jr_clear
    adrp    x0, fs_txn_tgtblk
    add     x0, x0, :lo12:fs_txn_tgtblk
    ldr     x0, [x0, w21, uxtw #3]  // alvo relativo
    adrp    x1, fs_cand_total
    add     x1, x1, :lo12:fs_cand_total
    ldr     x1, [x1]
    cmp     x0, x1
    b.hs    jr_io                   // alvo fora da area
    mov     w1, #1
    adrp    x2, fs_txn_payload
    add     x2, x2, :lo12:fs_txn_payload
    mov     w3, #512
    mul     w3, w21, w3
    add     x2, x2, w3, uxtw
    bl      fs_blk_write
    cbnz    w0, jr_io
    add     w21, w21, #1
    b       jr_apply
jr_clear:
    bl      sd_flush
    cbnz    w0, jr_io
    adrp    x0, fs_zero_blk
    add     x0, x0, :lo12:fs_zero_blk
    mov     x1, #512
    bl      fs_memzero
    add     x0, x19, #2
    add     x0, x0, w20, uxtw
    mov     w1, #1
    adrp    x2, fs_zero_blk
    add     x2, x2, :lo12:fs_zero_blk
    bl      fs_blk_write
    cbnz    w0, jr_io
    mov     x0, x19
    mov     w1, #1
    adrp    x2, fs_zero_blk
    add     x2, x2, :lo12:fs_zero_blk
    bl      fs_blk_write
    cbnz    w0, jr_io
    bl      sd_flush
    cbnz    w0, jr_io
    mov     w0, #1
    b       jr_done
jr_none:
    mov     w0, #0
    b       jr_done
jr_io:
    mov     w0, #-1
jr_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_cache_load: candidatos -> globais + tabela/bitmap em RAM.
// -> w0=0/-1
fs_cache_load:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // globais a partir dos candidatos
    adrp    x0, fs_cand_total
    add     x0, x0, :lo12:fs_cand_total
    ldr     x0, [x0]
    adrp    x1, fs_total_blocks
    add     x1, x1, :lo12:fs_total_blocks
    str     x0, [x1]
    adrp    x0, fs_cand_table_lba
    add     x0, x0, :lo12:fs_cand_table_lba
    ldr     x0, [x0]
    adrp    x1, fs_table_lba
    add     x1, x1, :lo12:fs_table_lba
    str     x0, [x1]
    adrp    x0, fs_cand_bitmap_lba
    add     x0, x0, :lo12:fs_cand_bitmap_lba
    ldr     x0, [x0]
    adrp    x1, fs_bitmap_lba
    add     x1, x1, :lo12:fs_bitmap_lba
    str     x0, [x1]
    adrp    x0, fs_cand_journal_lba
    add     x0, x0, :lo12:fs_cand_journal_lba
    ldr     x0, [x0]
    adrp    x1, fs_journal_lba
    add     x1, x1, :lo12:fs_journal_lba
    str     x0, [x1]
    adrp    x0, fs_cand_data_start
    add     x0, x0, :lo12:fs_cand_data_start
    ldr     x0, [x0]
    adrp    x1, fs_data_start
    add     x1, x1, :lo12:fs_data_start
    str     x0, [x1]
    adrp    x0, fs_cand_data_min
    add     x0, x0, :lo12:fs_cand_data_min
    ldr     x0, [x0]
    adrp    x1, fs_data_min
    add     x1, x1, :lo12:fs_data_min
    str     x0, [x1]
    adrp    x0, fs_cand_max_entries
    add     x0, x0, :lo12:fs_cand_max_entries
    ldr     w0, [x0]
    adrp    x1, fs_slots
    add     x1, x1, :lo12:fs_slots
    str     w0, [x1]
    adrp    x0, fs_cand_bitmap_blocks
    add     x0, x0, :lo12:fs_cand_bitmap_blocks
    ldr     w0, [x0]
    adrp    x1, fs_bitmap_blocks
    add     x1, x1, :lo12:fs_bitmap_blocks
    str     w0, [x1]
    adrp    x0, fs_cand_journal_blocks
    add     x0, x0, :lo12:fs_cand_journal_blocks
    ldr     w0, [x0]
    adrp    x1, fs_journal_blocks
    add     x1, x1, :lo12:fs_journal_blocks
    str     w0, [x1]
    adrp    x0, fs_cand_seq
    add     x0, x0, :lo12:fs_cand_seq
    ldr     x0, [x0]
    adrp    x1, fs_seq
    add     x1, x1, :lo12:fs_seq
    str     x0, [x1]
    adrp    x0, fs_cand_super_crc
    add     x0, x0, :lo12:fs_cand_super_crc
    ldr     w0, [x0]
    adrp    x1, fs_super_crc
    add     x1, x1, :lo12:fs_super_crc
    str     w0, [x1]
    adrp    x0, part2_lba
    add     x0, x0, :lo12:part2_lba
    ldr     w0, [x0]
    adrp    x1, fs_cached_part2
    add     x1, x1, :lo12:fs_cached_part2
    str     w0, [x1]
    // tabela em blocos de FS_STAGE_BLOCKS entradas
    mov     w19, #0                 // slot
    mov     w20, #0                 // usadas
cl_table:
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    cl_bitmap
    sub     w21, w0, w19
    cmp     w21, #FS_STAGE_BLOCKS
    b.le    1f
    mov     w21, #FS_STAGE_BLOCKS
1:  adrp    x0, fs_table_lba
    add     x0, x0, :lo12:fs_table_lba
    ldr     x0, [x0]
    add     x0, x0, w19, uxtw
    mov     w1, w21
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_read
    cbnz    w0, cl_fail
    mov     w22, #0                 // i no bloco
cl_entry:
    cmp     w22, w21
    b.ge    cl_next_chunk
    // destino cache
    add     w23, w19, w22           // slot
    mov     w0, #FS_DIRENT_SIZE
    mul     w0, w23, w0
    adrp    x24, fs_table
    add     x24, x24, :lo12:fs_table
    add     x24, x24, w0, uxtw
    mov     x0, x24
    mov     x1, #FS_DIRENT_SIZE
    bl      fs_memzero
    mov     w0, #512
    mul     w0, w22, w0
    adrp    x1, fs_stage
    add     x1, x1, :lo12:fs_stage
    add     x1, x1, w0, uxtw         // entrada no disco
    str     x1, [sp, #64]
    ldrb    w0, [x1]
    cbz     w0, cl_entry_next       // slot livre
    add     w20, w20, #1
    mov     x0, x24
    mov     x2, #256
    bl      fs_memcpy               // nome[256]
    ldr     x1, [sp, #64]
    ldr     x0, [x1, #256]
    str     x0, [x24, #256]         // tamanho u64
    add     w0, w23, #1
    str     w0, [x24, #264]         // id
    ldrb    w0, [x1, #268]
    str     w0, [x24, #268]         // tipo
    ldr     w0, [x1, #264]
    str     w0, [x24, #272]         // pai
    ldrh    w0, [x1, #270]
    strh    w0, [x24, #276]         // dono
    ldrh    w0, [x1, #272]
    strh    w0, [x24, #278]         // modo
    ldrb    w0, [x1, #269]
    str     w0, [x24, #280]         // flags
cl_entry_next:
    add     w22, w22, #1
    b       cl_entry
cl_next_chunk:
    add     w19, w19, w21
    b       cl_table
cl_bitmap:
    adrp    x0, fs_file_count
    add     x0, x0, :lo12:fs_file_count
    str     w20, [x0]               // contagem real da tabela
    // livres pelo bitmap (so bits < total)
    mov     x19, #0                 // bloco bitmap
    mov     x20, #0                 // usados
cl_bmp_chunk:
    adrp    x0, fs_bitmap_blocks
    add     x0, x0, :lo12:fs_bitmap_blocks
    ldr     w0, [x0]
    cmp     x19, x0
    b.ge    cl_done
    sub     x21, x0, x19
    cmp     x21, #FS_STAGE_BLOCKS
    b.le    1f
    mov     x21, #FS_STAGE_BLOCKS
1:  adrp    x0, fs_bitmap_lba
    add     x0, x0, :lo12:fs_bitmap_lba
    ldr     x0, [x0]
    add     x0, x0, x19
    mov     w1, w21
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_read
    cbnz    w0, cl_fail
    // bits validos neste troco: [x19*4096, min(total,...))
    lsl     x22, x19, #12           // primeiro bloco coberto
    add     x23, x21, x19
    lsl     x23, x23, #12           // fim (exclusivo) nominal
    adrp    x0, fs_total_blocks
    add     x0, x0, :lo12:fs_total_blocks
    ldr     x0, [x0]
    cmp     x23, x0
    b.le    2f
    mov     x23, x0
2:  sub     x23, x23, x22           // n bits validos
    mov     x24, #0                 // bit i
cl_bit:
    cmp     x24, x23
    b.ge    cl_bmp_next
    // palavra de 64 bits de cada vez quando alinhado
    tst     x24, #63
    b.ne    cl_bit1
    add     x0, x24, #64
    cmp     x0, x23
    b.gt    cl_bit1
    adrp    x1, fs_stage
    add     x1, x1, :lo12:fs_stage
    lsr     x2, x24, #3
    ldr     x1, [x1, x2]
    // popcount por software (SWAR)
    mov     x2, x1
    lsr     x3, x2, #1
    movz    x4, #21845
    movk    x4, #21845, lsl #16
    movk    x4, #21845, lsl #32
    movk    x4, #21845, lsl #48
    and     x3, x3, x4
    sub     x2, x2, x3
    movz    x4, #13107
    movk    x4, #13107, lsl #16
    movk    x4, #13107, lsl #32
    movk    x4, #13107, lsl #48
    and     x3, x2, x4
    lsr     x2, x2, #2
    and     x2, x2, x4
    add     x2, x2, x3
    lsr     x3, x2, #4
    add     x2, x2, x3
    movz    x4, #3855
    movk    x4, #3855, lsl #16
    movk    x4, #3855, lsl #32
    movk    x4, #3855, lsl #48
    and     x2, x2, x4
    movz    x4, #257
    movk    x4, #257, lsl #16
    movk    x4, #257, lsl #32
    movk    x4, #257, lsl #48
    mul     x2, x2, x4
    lsr     x2, x2, #56
    add     x20, x20, x2
    add     x24, x24, #64
    b       cl_bit
cl_bit1:
    adrp    x1, fs_stage
    add     x1, x1, :lo12:fs_stage
    lsr     x2, x24, #3
    ldrb    w2, [x1, x2]
    and     x3, x24, #7
    lsr     w2, w2, w3
    and     w2, w2, #1
    add     x20, x20, x2
    add     x24, x24, #1
    b       cl_bit
cl_bmp_next:
    add     x19, x19, x21
    b       cl_bmp_chunk
cl_done:
    adrp    x0, fs_total_blocks
    add     x0, x0, :lo12:fs_total_blocks
    ldr     x0, [x0]
    sub     x0, x0, x20
    adrp    x1, fs_free_blocks
    add     x1, x1, :lo12:fs_free_blocks
    str     x0, [x1]
    mov     w0, #4
    adrp    x1, fs_version
    add     x1, x1, :lo12:fs_version
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, fs_cache_valid
    add     x1, x1, :lo12:fs_cache_valid
    str     w0, [x1]
    mov     w0, #0
    b       cl_ret
cl_fail:
    adrp    x0, fs_cache_valid
    add     x0, x0, :lo12:fs_cache_valid
    str     wzr, [x0]
    adrp    x0, fs_version
    add     x0, x0, :lo12:fs_version
    str     wzr, [x0]
    mov     w0, #-1
cl_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fs_bmp_range: x0=buf512 x1=indice do bloco do bitmap
// x2=inicio x3=fim (blocos, exclusivo) w4=1 marca/0 limpa.
// So toca nos bits de [inicio,fim) dentro deste bloco.
fs_bmp_range:
    lsl     x5, x1, #12             // primeiro bloco coberto
    cmp     x2, x5
    b.hs    1f
    mov     x2, x5
1:  add     x6, x5, #4096
    cmp     x3, x6
    b.ls    2f
    mov     x3, x6
2:  cmp     x2, x3
    b.hs    9f
    mov     x7, x2
3:  and     x8, x7, #4095
    lsr     x9, x8, #3
    and     x8, x8, #7
    ldrb    w10, [x0, x9]
    mov     w11, #1
    lsl     w11, w11, w8
    cbz     w4, 4f
    orr     w10, w10, w11
    b       5f
4:  bic     w10, w10, w11
5:  strb    w10, [x0, x9]
    add     x7, x7, #1
    cmp     x7, x3
    b.lo    3b
9:  ret

// fs_expand_if_needed: expandir particao 2 + PiOSFS p/ o
// resto do cartao real (sd_card_sectors do CSD), se for
// maior que o FS atual (fs_cand_* = layout montado, diario
// ja recuperado). -> w0=1 expandiu (remontar layout),
// 0 nada a fazer ou falhou com o layout antigo intacto
// (tenta outra vez no arranque/montagem seguinte).
// Protocolo e seguranca no cabecalho deste arquivo.
fs_expand_if_needed:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // alvo = setores do cartao - inicio da particao 2
    adrp    x0, sd_card_sectors
    add     x0, x0, :lo12:sd_card_sectors
    ldr     x19, [x0]
    cbz     x19, ex_none            // desconhecido (sem CSD)
    adrp    x0, part2_lba
    add     x0, x0, :lo12:part2_lba
    ldr     w1, [x0]
    cmp     x19, x1
    b.ls    ex_none
    sub     x19, x19, x1            // x19 = alvo (blocos)
    // teto do formato/MBR/LBA u32: inicio+alvo <= 2^32 (2 TiB)
    movz    x2, #0
    movk    x2, #1, lsl #32
    sub     x2, x2, x1
    cmp     x19, x2
    b.ls    1f
    mov     x19, x2
1:  // nunca por cima de outra particao a seguir a 2
    mov     x9, #0
ex_part_loop:
    cmp     x9, #4
    b.hs    ex_part_done
    cmp     x9, #1
    b.eq    ex_part_next
    adrp    x10, sector_buf
    add     x10, x10, :lo12:sector_buf
    add     x10, x10, #446
    add     x10, x10, x9, lsl #4
    ldrb    w11, [x10, #4]          // tipo
    cbz     w11, ex_part_next
    ldr     w11, [x10, #8]          // LBA inicial
    adrp    x12, part2_lba
    add     x12, x12, :lo12:part2_lba
    ldr     w12, [x12]
    cmp     x11, x12
    b.ls    ex_part_next
    sub     x11, x11, x12
    cmp     x19, x11
    b.ls    ex_part_next
    mov     x19, x11
ex_part_next:
    add     x9, x9, #1
    b       ex_part_loop
ex_part_done:
    adrp    x20, fs_cand_total
    add     x20, x20, :lo12:fs_cand_total
    ldr     x20, [x20]              // x20 = total antigo
    cmp     x19, x20
    b.ls    ex_none                 // cartao nao e maior
    // entradas conforme o tamanho (como o mkfs: total/512,
    // 1024..65536), nunca menos que as atuais
    lsr     x21, x19, #9
    cmp     x21, #FS_MAX_ENTRIES
    b.ls    2f
    mov     x21, #FS_MAX_ENTRIES
2:  adrp    x0, fs_cand_max_entries
    add     x0, x0, :lo12:fs_cand_max_entries
    ldr     w0, [x0]
    cmp     x21, x0
    b.hs    3f
    mov     x21, x0                 // x21 = max_entries novo
3:  add     x22, x19, #4095
    lsr     x22, x22, #12           // x22 = blocos de bitmap
    // metadados novos na area acrescentada, logo apos o FS
    // antigo: tabela, bitmap, diario (dados antigos intactos)
    mov     x23, x20                // tabela nova
    add     x24, x23, x21           // bitmap novo
    add     x25, x24, x22           // diario novo
    adrp    x0, fs_cand_journal_blocks
    add     x0, x0, :lo12:fs_cand_journal_blocks
    ldr     w0, [x0]
    add     x26, x25, x0            // data_start novo
    mov     x0, #1
    str     x0, [sp, #112]          // expandir FS: sim
    cmp     x26, x19
    b.lo    ex_mbr
    str     xzr, [sp, #112]         // ganho nao chega p/ os
                                    // metadados: so o MBR
ex_mbr:
    // 1) alargar a particao 2 no MBR (so o campo de setores;
    // corte aqui = MBR maior + FS antigo, repete no arranque)
    adrp    x0, part2_sectors
    add     x0, x0, :lo12:part2_sectors
    ldr     w0, [x0]
    cmp     x19, x0
    b.ls    ex_after_mbr
    adrp    x0, sector_buf
    add     x0, x0, :lo12:sector_buf
    add     x0, x0, #462            // entrada 2 do MBR
    str     w19, [x0, #12]          // setores da particao
    mov     x0, #0
    mov     w1, #1
    adrp    x2, sector_buf
    add     x2, x2, :lo12:sector_buf
    bl      sd_write_blocks
    cbnz    w0, ex_none
    bl      sd_flush
    cbnz    w0, ex_none
    adrp    x0, part2_sectors
    add     x0, x0, :lo12:part2_sectors
    str     w19, [x0]
ex_after_mbr:
    ldr     x0, [sp, #112]
    cbz     x0, ex_none
    // 2a) copiar a tabela antiga e zerar as entradas novas
    mov     x27, #0
    adrp    x28, fs_cand_max_entries
    add     x28, x28, :lo12:fs_cand_max_entries
    ldr     w28, [x28]
ex_tab_copy:
    cmp     x27, x28
    b.hs    ex_tab_zero
    sub     x0, x28, x27
    cmp     x0, #FS_STAGE_BLOCKS
    b.ls    1f
    mov     x0, #FS_STAGE_BLOCKS
1:  str     x0, [sp, #88]
    adrp    x0, fs_cand_table_lba
    add     x0, x0, :lo12:fs_cand_table_lba
    ldr     x0, [x0]
    add     x0, x0, x27
    ldr     w1, [sp, #88]
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_read
    cbnz    w0, ex_fail
    add     x0, x23, x27
    ldr     w1, [sp, #88]
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_write
    cbnz    w0, ex_fail
    ldr     x0, [sp, #88]
    add     x27, x27, x0
    b       ex_tab_copy
ex_tab_zero:
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    mov     x1, #(FS_STAGE_BLOCKS*512)
    bl      fs_memzero
    mov     x27, x28
ex_tab_zero_loop:
    cmp     x27, x21
    b.hs    ex_bmp_start
    sub     x0, x21, x27
    cmp     x0, #FS_STAGE_BLOCKS
    b.ls    1f
    mov     x0, #FS_STAGE_BLOCKS
1:  str     x0, [sp, #88]
    add     x0, x23, x27
    ldr     w1, [sp, #88]
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_write
    cbnz    w0, ex_fail
    ldr     x0, [sp, #88]
    add     x27, x27, x0
    b       ex_tab_zero_loop
    // 2b) bitmap novo: copia do antigo + metadados novos
    // marcados, metadados antigos libertados (a parte que
    // pode ser dado, >= data_min) e cauda alem do total
ex_bmp_start:
    mov     x27, #0                 // bloco do bitmap
ex_bmp_loop:
    cmp     x27, x22
    b.hs    ex_journal
    sub     x0, x22, x27
    cmp     x0, #FS_STAGE_BLOCKS
    b.ls    1f
    mov     x0, #FS_STAGE_BLOCKS
1:  str     x0, [sp, #88]           // blocos neste troco
    adrp    x0, fs_cand_bitmap_blocks
    add     x0, x0, :lo12:fs_cand_bitmap_blocks
    ldr     w0, [x0]
    cmp     x27, x0
    b.hs    ex_bmp_zero_all
    sub     x1, x0, x27             // troco que vem do antigo
    ldr     x2, [sp, #88]
    cmp     x1, x2
    b.ls    2f
    mov     x1, x2
2:  str     x1, [sp, #96]           // read_n
    adrp    x0, fs_cand_bitmap_lba
    add     x0, x0, :lo12:fs_cand_bitmap_lba
    ldr     x0, [x0]
    add     x0, x0, x27
    // w1 = read_n (parte baixa de x1)
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_read
    cbnz    w0, ex_fail
    ldr     x1, [sp, #96]
    ldr     x2, [sp, #88]
    cmp     x1, x2
    b.hs    ex_bmp_apply
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    add     x0, x0, x1, lsl #9
    sub     x1, x2, x1
    lsl     x1, x1, #9
    bl      fs_memzero
    b       ex_bmp_apply
ex_bmp_zero_all:
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    ldr     x1, [sp, #88]
    lsl     x1, x1, #9
    bl      fs_memzero
ex_bmp_apply:
    str     xzr, [sp, #104]         // j no troco
ex_bmp_block:
    ldr     x0, [sp, #104]
    ldr     x1, [sp, #88]
    cmp     x0, x1
    b.hs    ex_bmp_write
    // libertar metadados antigos reutilizaveis
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    ldr     x9, [sp, #104]
    add     x0, x0, x9, lsl #9
    add     x1, x27, x9
    adrp    x2, fs_cand_table_lba
    add     x2, x2, :lo12:fs_cand_table_lba
    ldr     x2, [x2]
    adrp    x3, fs_cand_data_min
    add     x3, x3, :lo12:fs_cand_data_min
    ldr     x3, [x3]
    cmp     x2, x3
    b.hs    1f
    mov     x2, x3
1:  adrp    x3, fs_cand_data_start
    add     x3, x3, :lo12:fs_cand_data_start
    ldr     x3, [x3]
    mov     w4, #0
    bl      fs_bmp_range
    // marcar metadados novos
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    ldr     x9, [sp, #104]
    add     x0, x0, x9, lsl #9
    add     x1, x27, x9
    mov     x2, x23
    mov     x3, x26
    mov     w4, #1
    bl      fs_bmp_range
    // marcar cauda alem do total novo
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    ldr     x9, [sp, #104]
    add     x0, x0, x9, lsl #9
    add     x1, x27, x9
    mov     x2, x19
    lsl     x3, x22, #12
    mov     w4, #1
    bl      fs_bmp_range
    ldr     x0, [sp, #104]
    add     x0, x0, #1
    str     x0, [sp, #104]
    b       ex_bmp_block
ex_bmp_write:
    add     x0, x24, x27
    ldr     w1, [sp, #88]
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_write
    cbnz    w0, ex_fail
    ldr     x0, [sp, #88]
    add     x27, x27, x0
    b       ex_bmp_loop
    // 2c) diario novo zerado (sem transacao pendente)
ex_journal:
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    mov     x1, #(FS_STAGE_BLOCKS*512)
    bl      fs_memzero
    mov     x27, #0
    adrp    x28, fs_cand_journal_blocks
    add     x28, x28, :lo12:fs_cand_journal_blocks
    ldr     w28, [x28]
ex_journal_loop:
    cmp     x27, x28
    b.hs    ex_super
    sub     x0, x28, x27
    cmp     x0, #FS_STAGE_BLOCKS
    b.ls    1f
    mov     x0, #FS_STAGE_BLOCKS
1:  str     x0, [sp, #88]
    add     x0, x25, x27
    ldr     w1, [sp, #88]
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_write
    cbnz    w0, ex_fail
    ldr     x0, [sp, #88]
    add     x27, x27, x0
    b       ex_journal_loop
ex_super:
    bl      sd_flush
    cbnz    w0, ex_fail
    // 3) superbloco novo: reserva (bloco 1) primeiro, flush,
    // principal (bloco 0) depois. Corte no principal rasga
    // o CRC e a montagem repoe da reserva nova.
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    mov     x1, #512
    bl      fs_memzero
    adrp    x9, fs_super_blk
    add     x9, x9, :lo12:fs_super_blk
    movz    x0, #18768   // "PIOSFS04"
    movk    x0, #21327, lsl #16
    movk    x0, #21318, lsl #32
    movk    x0, #13360, lsl #48
    str     x0, [x9]
    mov     w0, #4
    str     w0, [x9, #8]
    mov     w0, #512
    str     w0, [x9, #12]
    str     w0, [x9, #52]           // entry_size
    str     x19, [x9, #16]          // total novo
    str     x23, [x9, #24]          // table_lba novo
    str     w21, [x9, #32]          // table_blocks
    str     w21, [x9, #36]          // max_entries
    str     x24, [x9, #40]          // bitmap_lba novo
    str     w22, [x9, #48]          // bitmap_blocks
    str     x25, [x9, #56]          // journal_lba novo
    adrp    x0, fs_cand_journal_blocks
    add     x0, x0, :lo12:fs_cand_journal_blocks
    ldr     w0, [x0]
    str     w0, [x9, #64]
    adrp    x0, fs_cand_seq
    add     x0, x0, :lo12:fs_cand_seq
    ldr     x0, [x0]
    add     x0, x0, #1
    str     x0, [x9, #72]           // seq+1
    adrp    x0, fs_cand_n_entries
    add     x0, x0, :lo12:fs_cand_n_entries
    ldr     w0, [x0]
    str     w0, [x9, #80]
    adrp    x0, fs_cand_data_min
    add     x0, x0, :lo12:fs_cand_data_min
    ldr     x0, [x0]
    str     x0, [x9, #92]           // data_min antigo
    mov     x0, x9
    mov     x1, #512
    bl      fs4_crc32
    adrp    x9, fs_super_blk
    add     x9, x9, :lo12:fs_super_blk
    str     w0, [x9, #88]
    mov     x0, #1                  // reserva primeiro
    mov     w1, #1
    adrp    x2, fs_super_blk
    add     x2, x2, :lo12:fs_super_blk
    bl      fs_blk_write
    cbnz    w0, ex_fail             // principal antigo intacto
    bl      sd_flush
    cbnz    w0, ex_fail
    mov     x0, #0                  // principal: ponto de viragem
    mov     w1, #1
    adrp    x2, fs_super_blk
    add     x2, x2, :lo12:fs_super_blk
    bl      fs_blk_write             // erro aqui: a reserva
    bl      sd_flush                // nova repoe na remontagem
    mov     w0, #1
    adrp    x1, fs_expanded
    add     x1, x1, :lo12:fs_expanded
    str     w0, [x1]
    adrp    x0, msg_fs_expand
    add     x0, x0, :lo12:msg_fs_expand
    bl      print_string
    lsr     x0, x19, #11            // blocos -> MiB
    bl      print_dec
    adrp    x0, msg_fs_expand2
    add     x0, x0, :lo12:msg_fs_expand2
    bl      print_string
    mov     w0, #1
    b       ex_ret
ex_fail:
    // layout antigo continua montavel; repetir no proximo
    // arranque (a area nova sobrescreve-se, idempotente)
ex_none:
    mov     w0, #0
ex_ret:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #128
    ret

// fs_mount: MBR + superbloco (reserva se preciso) + diario +
// cache. -> w0=0 ok, 1 erro, 2 sem magic v4
fs_mount:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x0, #0
    mov     w1, #1
    adrp    x2, sector_buf
    add     x2, x2, :lo12:sector_buf
    bl      sd_read_blocks
    cbnz    w0, mount_fail
    adrp    x19, sector_buf
    add     x19, x19, :lo12:sector_buf
    ldrb    w0, [x19, #510]
    cmp     w0, #0x55
    b.ne    mount_fail
    ldrb    w0, [x19, #511]
    cmp     w0, #0xAA
    b.ne    mount_fail
    add     x20, x19, #462          // entrada 2 do MBR
    ldrb    w2, [x20, #4]           // tipo
    cbz     w2, mount_fail
    ldr     w0, [x20, #8]           // LBA
    adrp    x1, part2_lba
    add     x1, x1, :lo12:part2_lba
    str     w0, [x1]
    ldr     w0, [x20, #12]          // setores
    adrp    x1, part2_sectors
    add     x1, x1, :lo12:part2_sectors
    str     w0, [x1]
mount_super:
    // superbloco principal
    mov     x0, #0
    mov     w1, #1
    adrp    x2, fs_super_blk
    add     x2, x2, :lo12:fs_super_blk
    bl      fs_blk_read
    cbnz    w0, mount_fail
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    bl      fs4_super_validate
    cbnz    w0, mount_parse
    // reserva (bloco 1); repor o principal se a reserva valer
    mov     x0, #1
    mov     w1, #1
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_read
    cbnz    w0, mount_fail
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    bl      fs4_super_validate
    cbz     w0, mount_badmagic
    mov     x0, #0
    mov     w1, #1
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_write
    cbnz    w0, mount_fail
    bl      sd_flush
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    adrp    x1, fs_stage
    add     x1, x1, :lo12:fs_stage
    mov     x2, #512
    bl      fs_memcpy
mount_parse:
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    bl      fs_super_parse
    cbnz    w0, mount_fail
    bl      fs_journal_recover
    cmp     w0, #0
    b.lt    mount_fail
    cbz     w0, mount_expand
    // recuperou: super pode ter mudado (checkpoint); reler
    mov     x0, #0
    mov     w1, #1
    adrp    x2, fs_super_blk
    add     x2, x2, :lo12:fs_super_blk
    bl      fs_blk_read
    cbnz    w0, mount_fail
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    bl      fs4_super_validate
    cbz     w0, mount_fail
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    bl      fs_super_parse
    cbnz    w0, mount_fail
    adrp    x0, fs_cache_valid
    add     x0, x0, :lo12:fs_cache_valid
    str     wzr, [x0]
mount_expand:
    // diario recuperado e layout estavel: se o cartao real
    // for maior que a imagem, expandir p/ o resto do cartao
    // (1o arranque; nos seguintes e so uma comparacao).
    // w0=1 expandiu: reler superbloco/layout do zero.
    bl      fs_expand_if_needed
    cmp     w0, #1
    b.ne    mount_cache_check
    adrp    x0, fs_cache_valid
    add     x0, x0, :lo12:fs_cache_valid
    str     wzr, [x0]
    b       mount_super
mount_cache_check:
    adrp    x0, fs_cache_valid
    add     x0, x0, :lo12:fs_cache_valid
    ldr     w0, [x0]
    cbz     w0, mount_load
    adrp    x0, part2_lba
    add     x0, x0, :lo12:part2_lba
    ldr     w0, [x0]
    adrp    x1, fs_cached_part2
    add     x1, x1, :lo12:fs_cached_part2
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    mount_load
    adrp    x0, fs_cand_seq
    add     x0, x0, :lo12:fs_cand_seq
    ldr     x0, [x0]
    adrp    x1, fs_seq
    add     x1, x1, :lo12:fs_seq
    ldr     x1, [x1]
    cmp     x0, x1
    b.ne    mount_load
    adrp    x0, fs_cand_total
    add     x0, x0, :lo12:fs_cand_total
    ldr     x0, [x0]
    adrp    x1, fs_total_blocks
    add     x1, x1, :lo12:fs_total_blocks
    ldr     x1, [x1]
    cmp     x0, x1
    b.ne    mount_load
    adrp    x0, fs_cand_max_entries
    add     x0, x0, :lo12:fs_cand_max_entries
    ldr     w0, [x0]
    adrp    x1, fs_slots
    add     x1, x1, :lo12:fs_slots
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    mount_load
    adrp    x0, fs_cand_table_lba
    add     x0, x0, :lo12:fs_cand_table_lba
    ldr     x0, [x0]
    adrp    x1, fs_table_lba
    add     x1, x1, :lo12:fs_table_lba
    ldr     x1, [x1]
    cmp     x0, x1
    b.ne    mount_load
    adrp    x0, fs_cand_journal_lba
    add     x0, x0, :lo12:fs_cand_journal_lba
    ldr     x0, [x0]
    adrp    x1, fs_journal_lba
    add     x1, x1, :lo12:fs_journal_lba
    ldr     x1, [x1]
    cmp     x0, x1
    b.ne    mount_load
    adrp    x0, fs_cand_data_min
    add     x0, x0, :lo12:fs_cand_data_min
    ldr     x0, [x0]
    adrp    x1, fs_data_min
    add     x1, x1, :lo12:fs_data_min
    ldr     x1, [x1]
    cmp     x0, x1
    b.ne    mount_load
    mov     w0, #4
    adrp    x1, fs_version
    add     x1, x1, :lo12:fs_version
    str     w0, [x1]
    mov     w0, #0
    b       mount_done
mount_load:
    bl      fs_cache_load
    cbnz    w0, mount_fail
    mov     w0, #0
    b       mount_done
mount_badmagic:
    // sem magic v4 em nenhum dos superblocos: formato antigo
    // ou sem FS (nao se le nem converte)
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    ldr     x0, [x0]
    movz    x1, #18768
    movk    x1, #21327, lsl #16
    movk    x1, #21318, lsl #32
    movk    x1, #13360, lsl #48
    cmp     x0, x1
    b.eq    mount_fail              // magic certo, CRC errado
    adrp    x0, fs_stage
    add     x0, x0, :lo12:fs_stage
    ldr     x0, [x0]
    cmp     x0, x1
    b.eq    mount_fail
    mov     w20, #2
    b       mount_err
mount_fail:
    mov     w20, #1
mount_err:
    adrp    x0, fs_cache_valid
    add     x0, x0, :lo12:fs_cache_valid
    str     wzr, [x0]
    adrp    x0, fs_version
    add     x0, x0, :lo12:fs_version
    str     wzr, [x0]
    adrp    x0, fs_last_error
    add     x0, x0, :lo12:fs_last_error
    mov     w1, #1
    str     w1, [x0]
    mov     w0, w20
mount_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_report_error:
    stp     x29, x30, [sp, #-16]!
    cmp     w0, #2
    b.eq    1f
    adrp    x0, msg_fs_fail
    add     x0, x0, :lo12:msg_fs_fail
    bl      print_string
    b       2f
1:  adrp    x0, msg_fs_magic
    add     x0, x0, :lo12:msg_fs_magic
    bl      print_string
2:  ldp     x29, x30, [sp], #16
    ret

// cmd_ls: filhos da raiz; pastas com '/' no fim.
cmd_ls:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    bl      fs_mount
    cbnz    w0, ls_err
    adrp    x19, fs_table
    add     x19, x19, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w20, [x0]
    mov     w21, #0
ls_loop:
    cbz     w20, ls_check_empty
    ldrb    w0, [x19]
    cbz     w0, ls_next
    ldr     w0, [x19, #272]         // pai
    cbnz    w0, ls_next
    ldr     w0, [x19, #264]         // id
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, ls_next
    add     w21, w21, #1
    mov     x0, x19
    bl      print_string
    ldr     w0, [x19, #268]         // tipo
    cbz     w0, 1f
    mov     w0, #'/'
    bl      putc
    mov     w0, #'\n'
    bl      putc
    b       ls_next
1:  adrp    x0, msg_fs_tab
    add     x0, x0, :lo12:msg_fs_tab
    bl      print_string
    ldr     x0, [x19, #256]         // tamanho u64
    bl      print_dec
    adrp    x0, msg_fs_bytes
    add     x0, x0, :lo12:msg_fs_bytes
    bl      print_string
ls_next:
    add     x19, x19, #FS_DIRENT_SIZE
    sub     w20, w20, #1
    b       ls_loop
ls_check_empty:
    cbnz    w21, ls_done
    adrp    x0, msg_fs_empty
    add     x0, x0, :lo12:msg_fs_empty
    bl      print_string
ls_done:
    mov     w0, #0
    b       ls_ret
ls_err:
    bl      fs_report_error
ls_ret:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// cmd_cat: caminho em line_buffer+4
cmd_cat:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    bl      fs_mount
    cbnz    w0, cat_err
    adrp    x19, line_buffer
    add     x19, x19, :lo12:line_buffer
    add     x19, x19, #4
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, cat_notfound
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.le    cat_notfound
    mov     w20, #0
cat_chunk:
    mov     x0, x19
    adrp    x1, fs_scratch
    add     x1, x1, :lo12:fs_scratch
    mov     w2, #512
    mov     w3, w20
    mov     w4, #1
    bl      fs_read_impl
    cmp     w0, #0
    b.lt    cat_read_err
    cbz     w0, cat_done
    mov     w21, w0
    add     w20, w20, w0
    adrp    x0, fs_scratch
    add     x0, x0, :lo12:fs_scratch
    mov     w1, #0
cat_byte:
    cmp     w1, w21
    b.ge    cat_chunk
    ldrb    w2, [x0, x1]
    cmp     w2, #'\n'
    b.eq    cat_print
    cmp     w2, #32
    b.lt    cat_dot
    cmp     w2, #127
    b.lt    cat_print
cat_dot:
    mov     w2, #'.'
cat_print:
    str     x0, [sp, #40]
    str     w1, [sp, #24]
    mov     w0, w2
    bl      putc
    ldr     x0, [sp, #40]
    ldr     w1, [sp, #24]
    add     w1, w1, #1
    b       cat_byte
cat_done:
    mov     w0, #'\n'
    bl      putc
    mov     w0, #0
    b       cat_ret
cat_notfound:
    adrp    x0, msg_fs_notfound
    add     x0, x0, :lo12:msg_fs_notfound
    bl      print_string
    mov     w0, #0
    b       cat_ret
cat_read_err:
    adrp    x0, msg_fs_readerr
    add     x0, x0, :lo12:msg_fs_readerr
    bl      print_string
    mov     w0, #0
    b       cat_ret
cat_err:
    bl      fs_report_error
cat_ret:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
msg_fs_fail:    .asciz "FS: nao foi possivel ler a particao 2 (SD/MBR).\n"
msg_fs_magic:   .asciz "FS: superbloco PiOSFS v4 nao encontrado na particao 2.\n"
msg_fs_expand:  .asciz "PiOSFS: expandido para o cartao inteiro ("
msg_fs_expand2: .asciz " MiB na particao 2).\n"
msg_fs_empty:   .asciz "(sem arquivos)\n"
msg_fs_tab:     .asciz "  "
msg_fs_bytes:   .asciz " bytes\n"
msg_fs_notfound: .asciz "FS: arquivo nao encontrado.\n"
msg_fs_readerr: .asciz "FS: erro de leitura do SD.\n"
str_fs_lixo:    .asciz ".lixo"
str_fs_sistema: .asciz "Sistema"
str_fs_usuario: .asciz "Usu\303\241rio"
str_fs_lixeira: .asciz "Lixeira"
str_fs_config:  .asciz "Configura\303\247\303\265es"
str_fs_fontes:  .asciz "Fontes"
str_fs_apps:    .asciz "Aplicativos"
str_fs_dados:   .asciz "Dados"
str_fs_recup:   .asciz "Recupera\303\247\303\243o"
str_fs_docs:    .asciz "Documentos"
str_fs_imgs:    .asciz "Imagens"
str_fs_mus:     .asciz "M\303\272sicas"
str_fs_vids:    .asciz "V\303\255deos"
str_fs_down:    .asciz "Downloads"
.align 3
fs_prot_names:
    .quad str_fs_sistema, str_fs_usuario, str_fs_lixeira
    .quad str_fs_config, str_fs_fontes, str_fs_apps
    .quad str_fs_dados, str_fs_recup, str_fs_docs
    .quad str_fs_imgs, str_fs_mus, str_fs_vids
    .quad str_fs_down, 0
str_fs_lixo_slash: .asciz ".lixo/"
str_fs_root:    .asciz "/"

.section .bss,"aw",@nobits
.align 3
fs_version:     .word 0
fs_slots:       .word 0
fs_file_count:  .word 0
fs_last_error:  .word 0
fs_cache_valid: .word 0
fs_cached_part2: .word 0
fs_bitmap_blocks: .word 0
fs_journal_blocks: .word 0
fs_super_crc:   .word 0
fs_txn_n:       .word 0
fs_txn_delta:   .word 0
fs_ext_new_n:   .word 0
fs_ext_old_n:   .word 0
fs_ov_new_n:    .word 0
fs_ov_old_n:    .word 0
fs_coll_ext_n:  .word 0
fs_coll_ov_n:   .word 0
fs_new_overflow: .word 0
fs_new_crc:     .word 0
.align 3
fs_total_blocks: .quad 0
fs_table_lba:   .quad 0
fs_bitmap_lba:  .quad 0
fs_journal_lba: .quad 0
fs_data_start:  .quad 0
fs_data_min:    .quad 0
fs_seq:         .quad 0
fs_free_blocks: .quad 0
fs_expanded:    .word 0             // 1 se expandiu neste arranque
fs_cand_total:  .quad 0
fs_cand_table_lba: .quad 0
fs_cand_bitmap_lba: .quad 0
fs_cand_journal_lba: .quad 0
fs_cand_data_start: .quad 0
fs_cand_data_min: .quad 0
// Tamanho real do cartao (setores, do CSD/CMD9 no sd.S) e
// CSD bruto. Definidos aqui p/ o harness do fs.S sem sd.S
// ligar: 0 = desconhecido, sem expansao.
sd_card_sectors: .quad 0
sd_csd:         .space 16
fs_cand_seq:    .quad 0
fs_cand_max_entries: .word 0
fs_cand_bitmap_blocks: .word 0
fs_cand_journal_blocks: .word 0
fs_cand_n_entries: .word 0
fs_cand_super_crc: .word 0
.align 3
fs_super_blk:   .space 512
fs_zero_blk:    .space 512
fs_entry_blk:   .space 512
fs_new_entry_blk: .space 512
fs_ov_blk:      .space 512
fs_bmp_blk:     .space 512
fs_txn_hdr:     .space 512
fs_txn_tgtblk:  .space 512
fs_txn_commit_blk: .space 512
fs_txn_targets: .space FS_TXN_MAX*8
fs_txn_payload: .space FS_TXN_MAX*512
fs_stage:       .space FS_STAGE_BLOCKS*512
fs_ext_new:     .space FS_EXT_MAX*8
fs_ext_old:     .space FS_EXT_MAX*8
fs_ov_new:      .space FS_OV_MAX*4
fs_ov_old:      .space FS_OV_MAX*4
fs_del_mark:    .space FS_MAX_ENTRIES
fs_del_ids:     .space FS_MAX_ENTRIES*4
fs_del_blks:    .space 48*512
fs_perm_buf:    .space 1024
fs_scratch:     .space 1024
.align 3
fs_table:       .space FS_MAX_ENTRIES*FS_DIRENT_SIZE

.section .text,"ax",@progbits

// ============================================================
// Transacoes (diario)
// ============================================================
fs_txn_begin:
    adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    str     wzr, [x0]
    adrp    x0, fs_txn_delta
    add     x0, x0, :lo12:fs_txn_delta
    str     wzr, [x0]
    ret

// fs_txn_staged: x0=alvo relativo -> x0=payload encenado ou 0
fs_txn_staged:
    adrp    x1, fs_txn_n
    add     x1, x1, :lo12:fs_txn_n
    ldr     w1, [x1]
    mov     w2, #0
1:  cmp     w2, w1
    b.ge    2f
    adrp    x3, fs_txn_targets
    add     x3, x3, :lo12:fs_txn_targets
    ldr     x3, [x3, w2, uxtw #3]
    cmp     x3, x0
    b.eq    3f
    add     w2, w2, #1
    b       1b
3:  adrp    x0, fs_txn_payload
    add     x0, x0, :lo12:fs_txn_payload
    mov     w3, #512
    mul     w3, w2, w3
    add     x0, x0, w3, uxtw
    ret
2:  mov     x0, #0
    ret

// fs_txn_add: x0=alvo x1=payload512 -> w0=0/-1. Alvo repetido
// substitui; cheio (62 + 2 superblocos) confirma e continua.
fs_txn_add:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      fs_txn_staged
    cbz     x0, 1f
    mov     x1, x20
    mov     x2, #512
    bl      fs_memcpy
    mov     w0, #0
    b       9f
1:  adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    ldr     w0, [x0]
    cmp     w0, #(FS_TXN_MAX-2)
    b.lo    2f
    bl      fs_txn_commit_inner
    cbnz    w0, 9f
2:  adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    ldr     w2, [x0]
    adrp    x3, fs_txn_targets
    add     x3, x3, :lo12:fs_txn_targets
    str     x19, [x3, w2, uxtw #3]
    adrp    x0, fs_txn_payload
    add     x0, x0, :lo12:fs_txn_payload
    mov     w3, #512
    mul     w3, w2, w3
    add     x0, x0, w3, uxtw
    mov     x1, x20
    mov     x2, #512
    bl      fs_memcpy
    adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    ldr     w2, [x0]
    add     w2, w2, #1
    str     w2, [x0]
    mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_txn_commit:
    adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    ldr     w0, [x0]
    cbz     w0, 1f
    b       fs_txn_commit_inner
1:  mov     w0, #0
    ret

// Confirmar: acrescenta os 2 superblocos, escreve diario,
// confirmacao (ponto atomico), checkpoint, limpa diario.
fs_txn_commit_inner:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    ldr     w19, [x0]               // n encenados
    cbz     w19, ci_ok
    // superbloco novo (seq+1, n_entradas+delta)
    adrp    x0, fs_seq
    add     x0, x0, :lo12:fs_seq
    ldr     x20, [x0]
    add     x20, x20, #1            // seq novo
    adrp    x0, fs_file_count
    add     x0, x0, :lo12:fs_file_count
    ldr     w21, [x0]
    adrp    x0, fs_txn_delta
    add     x0, x0, :lo12:fs_txn_delta
    ldr     w0, [x0]
    add     w21, w21, w0
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    mov     x1, x20
    mov     w2, w21
    bl      fs_super_build
    // encenar superblocos nos alvos 0 e 1 (direto, sem auto)
    adrp    x0, fs_txn_targets
    add     x0, x0, :lo12:fs_txn_targets
    str     xzr, [x0, w19, uxtw #3]
    mov     x1, #1
    add     w2, w19, #1
    str     x1, [x0, w2, uxtw #3]
    adrp    x0, fs_txn_payload
    add     x0, x0, :lo12:fs_txn_payload
    mov     w1, #512
    mul     w1, w19, w1
    add     x0, x0, w1, uxtw
    adrp    x1, fs_super_blk
    add     x1, x1, :lo12:fs_super_blk
    mov     x2, #512
    bl      fs_memcpy
    adrp    x0, fs_txn_payload
    add     x0, x0, :lo12:fs_txn_payload
    add     w1, w19, #1
    mov     w2, #512
    mul     w1, w1, w2
    add     x0, x0, w1, uxtw
    adrp    x1, fs_super_blk
    add     x1, x1, :lo12:fs_super_blk
    mov     x2, #512
    bl      fs_memcpy
    add     w19, w19, #2            // total com superblocos
    // cabecalho + alvos
    adrp    x0, fs_txn_hdr
    add     x0, x0, :lo12:fs_txn_hdr
    mov     x1, #512
    bl      fs_memzero
    adrp    x0, fs_txn_tgtblk
    add     x0, x0, :lo12:fs_txn_tgtblk
    mov     x1, #512
    bl      fs_memzero
    movz    x0, #18768   // "PIOSJR04"
    movk    x0, #21327, lsl #16
    movk    x0, #21066, lsl #32
    movk    x0, #13360, lsl #48
    adrp    x1, fs_txn_hdr
    add     x1, x1, :lo12:fs_txn_hdr
    str     x0, [x1]
    str     x20, [x1, #8]
    str     w19, [x1, #16]
    mov     w0, #1
    str     w0, [x1, #20]
    adrp    x0, fs_txn_tgtblk
    add     x0, x0, :lo12:fs_txn_tgtblk
    adrp    x1, fs_txn_targets
    add     x1, x1, :lo12:fs_txn_targets
    mov     w2, #8
    mul     w2, w19, w2
    bl      fs_memcpy
    // crc do diario: hdr + alvos + payload
    // (fs4_crc32_update: w0=crc x1=buf x2=len)
    mov     w0, #-1
    adrp    x1, fs_txn_hdr
    add     x1, x1, :lo12:fs_txn_hdr
    mov     x2, #512
    bl      fs4_crc32_update
    adrp    x1, fs_txn_tgtblk
    add     x1, x1, :lo12:fs_txn_tgtblk
    mov     x2, #512
    bl      fs4_crc32_update
    adrp    x1, fs_txn_payload
    add     x1, x1, :lo12:fs_txn_payload
    mov     w2, #512
    mul     w2, w19, w2
    bl      fs4_crc32_update
    mov     w22, w0
    mvn     w22, w0
    // escrever payload, alvos, cabecalho
    adrp    x0, fs_journal_lba
    add     x0, x0, :lo12:fs_journal_lba
    ldr     x21, [x0]
    add     x0, x21, #2
    mov     w1, w19
    adrp    x2, fs_txn_payload
    add     x2, x2, :lo12:fs_txn_payload
    bl      fs_blk_write
    cbnz    w0, ci_fail
    add     x0, x21, #1
    mov     w1, #1
    adrp    x2, fs_txn_tgtblk
    add     x2, x2, :lo12:fs_txn_tgtblk
    bl      fs_blk_write
    cbnz    w0, ci_fail
    mov     x0, x21
    mov     w1, #1
    adrp    x2, fs_txn_hdr
    add     x2, x2, :lo12:fs_txn_hdr
    bl      fs_blk_write
    cbnz    w0, ci_fail
    bl      sd_flush
    cbnz    w0, ci_fail_io
    // confirmacao = ponto atomico
    adrp    x0, fs_txn_commit_blk
    add     x0, x0, :lo12:fs_txn_commit_blk
    mov     x1, #512
    bl      fs_memzero
    movz    x0, #18768   // "PIOSJC04"
    movk    x0, #21327, lsl #16
    movk    x0, #17226, lsl #32
    movk    x0, #13360, lsl #48
    adrp    x1, fs_txn_commit_blk
    add     x1, x1, :lo12:fs_txn_commit_blk
    str     x0, [x1]
    str     x20, [x1, #8]
    str     w22, [x1, #16]
    add     x0, x21, #2
    add     x0, x0, w19, uxtw
    mov     w1, #1
    adrp    x2, fs_txn_commit_blk
    add     x2, x2, :lo12:fs_txn_commit_blk
    bl      fs_blk_write
    cbnz    w0, ci_fail
    bl      sd_flush
    cbnz    w0, ci_fail_io
    // checkpoint nos destinos
    mov     w22, #0
ci_apply:
    cmp     w22, w19
    b.ge    ci_clear
    adrp    x0, fs_txn_targets
    add     x0, x0, :lo12:fs_txn_targets
    ldr     x0, [x0, w22, uxtw #3]
    mov     w1, #1
    adrp    x2, fs_txn_payload
    add     x2, x2, :lo12:fs_txn_payload
    mov     w3, #512
    mul     w3, w22, w3
    add     x2, x2, w3, uxtw
    bl      fs_blk_write
    cbnz    w0, ci_fail
    add     w22, w22, #1
    b       ci_apply
ci_clear:
    bl      sd_flush
    cbnz    w0, ci_fail_io
    adrp    x0, fs_zero_blk
    add     x0, x0, :lo12:fs_zero_blk
    mov     x1, #512
    bl      fs_memzero
    add     x0, x21, #2
    add     x0, x0, w19, uxtw
    mov     w1, #1
    adrp    x2, fs_zero_blk
    add     x2, x2, :lo12:fs_zero_blk
    bl      fs_blk_write
    cbnz    w0, ci_fail
    mov     x0, x21
    mov     w1, #1
    adrp    x2, fs_zero_blk
    add     x2, x2, :lo12:fs_zero_blk
    bl      fs_blk_write
    cbnz    w0, ci_fail
    bl      sd_flush
    cbnz    w0, ci_fail_io
    // sucesso: seq/contagem/crc vivos
    adrp    x0, fs_seq
    add     x0, x0, :lo12:fs_seq
    str     x20, [x0]
    adrp    x0, fs_file_count
    add     x0, x0, :lo12:fs_file_count
    ldr     w1, [x0]
    adrp    x2, fs_txn_delta
    add     x2, x2, :lo12:fs_txn_delta
    ldr     w2, [x2]
    add     w1, w1, w2
    str     w1, [x0]
    adrp    x0, fs_super_blk
    add     x0, x0, :lo12:fs_super_blk
    ldr     w0, [x0, #88]
    adrp    x1, fs_super_crc
    add     x1, x1, :lo12:fs_super_crc
    str     w0, [x1]
ci_ok:
    adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    str     wzr, [x0]
    adrp    x0, fs_txn_delta
    add     x0, x0, :lo12:fs_txn_delta
    str     wzr, [x0]
    mov     w0, #0
    b       ci_ret
ci_fail_io:
    mov     w0, #1
    bl      fs_fail
ci_fail:
    // estado no disco pode ser qualquer fase: forcar remontagem
    adrp    x0, fs_cache_valid
    add     x0, x0, :lo12:fs_cache_valid
    str     wzr, [x0]
    adrp    x0, fs_txn_n
    add     x0, x0, :lo12:fs_txn_n
    str     wzr, [x0]
    adrp    x0, fs_txn_delta
    add     x0, x0, :lo12:fs_txn_delta
    str     wzr, [x0]
    mov     w0, #-1
ci_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ============================================================
// Bitmap: aplicar marcar/limpar sobre extents, encenado na
// transacao corrente (funde com payload ja encenado do mesmo
// bloco; auto-confirma em lotes se encher).
// fs_bmp_apply: x0=extents w1=n w2=modo(1 marca,0 limpa)
// ============================================================
fs_bmp_apply:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // extents
    mov     w20, w1                 // n
    mov     w21, w2                 // modo
    mov     w22, #0                 // i extent
    mov     x23, #-1                // bloco bitmap na janela
    mov     w24, #0                 // janela suja
ba_ext:
    cmp     w22, w20
    b.ge    ba_flush
    add     x0, x19, w22, uxtw #3
    ldr     w25, [x0]               // inicio
    ldr     w26, [x0, #4]           // n blocos
    add     w26, w25, w26           // fim exclusivo
ba_seg:
    cmp     w25, w26
    b.ge    ba_ext_next
    lsr     w0, w25, #12            // bloco do bitmap
    cmp     x0, x23
    b.eq    ba_bits
    // trocar de janela: encenar anterior suja
    cbz     w24, ba_load
    adrp    x0, fs_bitmap_lba
    add     x0, x0, :lo12:fs_bitmap_lba
    ldr     x0, [x0]
    add     x0, x0, x23
    adrp    x1, fs_bmp_blk
    add     x1, x1, :lo12:fs_bmp_blk
    bl      fs_txn_add
    cbnz    w0, ba_fail
    mov     w24, #0
ba_load:
    lsr     w23, w25, #12
    adrp    x0, fs_bitmap_lba
    add     x0, x0, :lo12:fs_bitmap_lba
    ldr     x0, [x0]
    add     x0, x0, x23
    mov     x25, x25                // (preservar inicio)
    str     x0, [sp, #72]
    bl      fs_txn_staged
    cbz     x0, ba_load_disk
    mov     x1, x0
    adrp    x0, fs_bmp_blk
    add     x0, x0, :lo12:fs_bmp_blk
    mov     x2, #512
    bl      fs_memcpy
    b       ba_bits
ba_load_disk:
    ldr     x0, [sp, #72]
    mov     w1, #1
    adrp    x2, fs_bmp_blk
    add     x2, x2, :lo12:fs_bmp_blk
    bl      fs_blk_read
    cbnz    w0, ba_fail
ba_bits:
    // segmento dentro deste bloco do bitmap
    lsl     w0, w23, #12
    add     w0, w0, #4096           // fim do bloco
    cmp     w26, w0
    b.le    1f
    mov     w1, w0                  // seg_end
    b       2f
1:  mov     w1, w26
2:  // bits [w25, w1) na janela
    str     w1, [sp, #72]
ba_bit:
    cmp     w25, w1
    b.ge    ba_seg
    and     w2, w25, #4095
    lsr     w3, w2, #3
    and     w2, w2, #7
    adrp    x4, fs_bmp_blk
    add     x4, x4, :lo12:fs_bmp_blk
    ldrb    w5, [x4, x3]
    mov     w6, #1
    lsl     w6, w6, w2
    cbz     w21, 3f
    orr     w5, w5, w6
    b       4f
3:  bic     w5, w5, w6
4:  strb    w5, [x4, x3]
    mov     w24, #1
    add     w25, w25, #1
    ldr     w1, [sp, #72]
    b       ba_bit
ba_ext_next:
    add     w22, w22, #1
    b       ba_ext
ba_flush:
    cbz     w24, ba_ok
    adrp    x0, fs_bitmap_lba
    add     x0, x0, :lo12:fs_bitmap_lba
    ldr     x0, [x0]
    add     x0, x0, x23
    adrp    x1, fs_bmp_blk
    add     x1, x1, :lo12:fs_bmp_blk
    bl      fs_txn_add
    cbnz    w0, ba_fail
ba_ok:
    mov     w0, #0
    b       ba_ret
ba_fail:
    mov     w0, #-1
ba_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fs_bmp_apply_ov: x0=blocos overflow (u32[]) w1=n w2=modo
fs_bmp_apply_ov:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    mov     w22, #0
1:  cmp     w22, w20
    b.ge    2f
    ldr     w0, [x19, w22, uxtw #2]
    str     w0, [sp, #48]
    mov     w0, #1
    str     w0, [sp, #52]
    add     x0, sp, #48
    mov     w1, #1
    mov     w2, w21
    bl      fs_bmp_apply
    cbnz    w0, 3f
    add     w22, w22, #1
    b       1b
2:  mov     w0, #0
3:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_extents_blocks: x0=extents w1=n -> x0=blocos
fs_extents_blocks:
    mov     x2, #0
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    2f
    add     x4, x0, w3, uxtw #3
    ldr     w4, [x4, #4]
    add     x2, x2, x4
    add     w3, w3, #1
    b       1b
2:  mov     x0, x2
    ret

// ============================================================
// Alocacao: fs_alloc_plan w0=n_blocos -> w0=0/-1 (erro 6).
// Preenche fs_ext_new/fs_ext_new_n com runs livres crescentes.
// ============================================================
fs_alloc_plan:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // restantes
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    str     wzr, [x0]
    cbz     w19, ap_ok
    adrp    x0, fs_free_blocks
    add     x0, x0, :lo12:fs_free_blocks
    ldr     x0, [x0]
    cmp     x19, x0
    b.hi    ap_full
    // varrer de data_min (apos expansao ha dados livres do
    // layout antigo antes dos metadados novos; o bitmap
    // marca os metadados, onde quer que estejam)
    adrp    x0, fs_data_min
    add     x0, x0, :lo12:fs_data_min
    ldr     x20, [x0]               // bloco corrente
    cbnz    x20, 1f
    adrp    x0, fs_data_start
    add     x0, x0, :lo12:fs_data_start
    ldr     x20, [x0]
1:  mov     x21, #-1                // inicio do run livre
    mov     x22, #0                 // comprimento do run
ap_word:
    adrp    x0, fs_total_blocks
    add     x0, x0, :lo12:fs_total_blocks
    ldr     x0, [x0]
    cmp     x20, x0
    b.ge    ap_tail
    // ler troco do bitmap se preciso (janela fs_stage)
    lsr     x23, x20, #12           // bloco bitmap
    adrp    x0, fs_alloc_bmp_base
    add     x0, x0, :lo12:fs_alloc_bmp_base
    ldr     x1, [x0]
    cmp     x23, x1
    b.lo    ap_reload
    adrp    x0, fs_alloc_bmp_count
    add     x0, x0, :lo12:fs_alloc_bmp_count
    ldr     w0, [x0]
    add     x0, x1, x0
    cmp     x23, x0
    b.lo    ap_have
ap_reload:
    adrp    x0, fs_bitmap_blocks
    add     x0, x0, :lo12:fs_bitmap_blocks
    ldr     w0, [x0]
    sub     x24, x0, x23
    cmp     x24, #FS_STAGE_BLOCKS
    b.le    1f
    mov     x24, #FS_STAGE_BLOCKS
1:  adrp    x0, fs_bitmap_lba
    add     x0, x0, :lo12:fs_bitmap_lba
    ldr     x0, [x0]
    add     x0, x0, x23
    mov     w1, w24
    adrp    x2, fs_stage
    add     x2, x2, :lo12:fs_stage
    bl      fs_blk_read
    cbnz    w0, ap_fail
    adrp    x0, fs_alloc_bmp_base
    add     x0, x0, :lo12:fs_alloc_bmp_base
    str     x23, [x0]
    adrp    x0, fs_alloc_bmp_count
    add     x0, x0, :lo12:fs_alloc_bmp_count
    str     w24, [x0]
ap_have:
    // palavra de 64 bits em x20 (alinhar para baixo)
    and     x24, x20, #~63          // base da palavra
    lsr     x0, x24, #12
    adrp    x1, fs_alloc_bmp_base
    add     x1, x1, :lo12:fs_alloc_bmp_base
    ldr     x1, [x1]
    sub     x0, x0, x1              // bloco bitmap no troco
    lsl     x0, x0, #9
    and     x1, x24, #4095
    lsr     x1, x1, #3
    add     x0, x0, x1
    adrp    x1, fs_stage
    add     x1, x1, :lo12:fs_stage
    ldr     x25, [x1, x0]           // palavra bitmap
    // mascarar bits < x20 e >= total como usados
    and     x0, x20, #63
    cbz     x0, 2f
    mov     x1, #1
    lsl     x1, x1, x0
    sub     x1, x1, #1
    orr     x25, x25, x1
2:  add     x0, x24, #64
    adrp    x1, fs_total_blocks
    add     x1, x1, :lo12:fs_total_blocks
    ldr     x1, [x1]
    cmp     x0, x1
    b.le    3f
    sub     x0, x0, x1              // bits alem do total
    mov     x1, #64
    sub     x1, x1, x0
    mov     x2, #-1
    lsl     x2, x2, x1
    orr     x25, x25, x2
3:  cmp     x25, #-1
    b.eq    ap_used_word
    cbz     x25, ap_free_word
    // palavra mista: bit a bit
    mov     x26, x24
ap_bit:
    add     x0, x24, #64
    cmp     x26, x0
    b.ge    ap_word_next
    cmp     x26, x20
    b.lo    ap_bit_next
    and     x0, x26, #63
    mov     x1, #1
    lsl     x1, x1, x0
    tst     x25, x1
    b.ne    ap_bit_used
    cmp     x21, #0
    b.ge    4f
    mov     x21, x26
    mov     x22, #0
4:  add     x22, x22, #1
    b       ap_bit_next
ap_bit_used:
    bl      ap_close_run
    cbnz    w0, ap_fail
    cbz     w19, ap_ok
ap_bit_next:
    add     x26, x26, #1
    b       ap_bit
ap_free_word:
    cmp     x21, #0
    b.ge    5f
    mov     x21, x20
    mov     x22, #0
5:  and     x0, x20, #63
    mov     x1, #64
    sub     x1, x1, x0
    add     x22, x22, x1
    b       ap_word_next
ap_used_word:
    bl      ap_close_run
    cbnz    w0, ap_fail
    cbz     w19, ap_ok
ap_word_next:
    and     x20, x20, #~63
    add     x20, x20, #64
    b       ap_word
ap_tail:
    bl      ap_close_run
    cbnz    w0, ap_fail
    cbz     w19, ap_ok
ap_full:
    mov     w0, #6
    bl      fs_fail
    b       ap_ret
ap_fail:
    mov     w0, #-1
    b       ap_ret
ap_ok:
    mov     w0, #0
ap_ret:
    adrp    x9, fs_alloc_bmp_base
    add     x9, x9, :lo12:fs_alloc_bmp_base
    mov     x10, #-1
    str     x10, [x9]
    adrp    x9, fs_alloc_bmp_count
    add     x9, x9, :lo12:fs_alloc_bmp_count
    str     wzr, [x9]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ap_close_run: fecha run [x21, x21+x22) para fs_ext_new,
// tirando no maximo w19 blocos. -> w0=0/-1 (erro 6 se
// extents estourarem). Preserva x19-x26 (atualiza w19/x21/x22).
ap_close_run:
    cmp     x21, #0
    b.lt    9f
    cbz     x22, 8f
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    ldr     w1, [x0]
    cmp     w1, #FS_EXT_MAX
    b.ge    7f
    cmp     x22, x19
    b.le    1f
    mov     x22, x19
1:  adrp    x2, fs_ext_new
    add     x2, x2, :lo12:fs_ext_new
    add     x2, x2, w1, uxtw #3
    str     w21, [x2]
    str     w22, [x2, #4]
    add     w1, w1, #1
    str     w1, [x0]
    sub     w19, w19, w22
8:  mov     x21, #-1
    mov     x22, #0
9:  mov     w0, #0
    ret
7:  mov     w0, #6
    stp     x29, x30, [sp, #-16]!
    bl      fs_fail
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Extents de uma entrada: fs_collect_extents
//   x0=bloco entrada x1=buf extents x2=buf overflow
//   -> w0=0/-1; contagens em fs_coll_ext_n/fs_coll_ov_n
// ============================================================
fs_collect_extents:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // entrada
    mov     x20, x1                 // extents out
    mov     x21, x2                 // overflow out
    ldr     w22, [x19, #276]        // n_extents
    cmp     w22, #FS_EXT_MAX
    b.hi    ce_bad
    adrp    x0, fs_coll_ext_n
    add     x0, x0, :lo12:fs_coll_ext_n
    str     w22, [x0]
    adrp    x0, fs_coll_ov_n
    add     x0, x0, :lo12:fs_coll_ov_n
    str     wzr, [x0]
    mov     w23, #0                 // copiados
    mov     w24, #0                 // overflow visitados
    // inline (ate 16)
    mov     w0, w22
    cmp     w0, #16
    b.le    1f
    mov     w0, #16
1:  add     x0, x19, #280
    mov     x1, x20
    // copiar w0 extents: memcpy com len em x2
    ldr     w2, [x19, #276]
    cmp     w2, #16
    b.le    2f
    mov     w2, #16
2:  lsl     x2, x2, #3
    mov     x1, x0
    mov     x0, x20
    bl      fs_memcpy
    ldr     w23, [x19, #276]
    cmp     w23, #16
    b.le    3f
    mov     w23, #16
3:  cmp     w23, w22
    b.ge    ce_validate
    ldr     w0, [x19, #408]         // overflow
ce_ov:
    cbz     w0, ce_bad              // faltam extents
    cmp     w24, #FS_OV_MAX
    b.ge    ce_bad
    str     w0, [x21, w24, uxtw #2]
    add     w24, w24, #1
    mov     w1, #1
    adrp    x2, fs_ov_blk
    add     x2, x2, :lo12:fs_ov_blk
    bl      fs_blk_read             // x0 = bloco (uxtw)
    cbnz    w0, ce_fail
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    ldr     w1, [x0, #4]            // n neste bloco
    cmp     w1, #63
    b.hi    ce_bad
    add     w2, w23, w1
    cmp     w2, w22
    b.hi    ce_bad
    add     x0, x20, w23, uxtw #3
    adrp    x1, fs_ov_blk
    add     x1, x1, :lo12:fs_ov_blk
    add     x1, x1, #8
    lsl     x2, x1, #0
    adrp    x3, fs_ov_blk
    add     x3, x3, :lo12:fs_ov_blk
    ldr     w2, [x3, #4]
    lsl     x2, x2, #3
    bl      fs_memcpy
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    ldr     w1, [x0, #4]
    add     w23, w23, w1
    ldr     w0, [x0]                // seguinte
    cmp     w23, w22
    b.lt    ce_ov
ce_validate:
    adrp    x0, fs_coll_ov_n
    add     x0, x0, :lo12:fs_coll_ov_n
    str     w24, [x0]
    // extents dentro da area de dados
    mov     w23, #0
4:  cmp     w23, w22
    b.ge    ce_ok
    add     x0, x20, w23, uxtw #3
    ldr     w1, [x0]
    ldr     w2, [x0, #4]
    cbz     w2, ce_bad
    adrp    x3, fs_data_min
    add     x3, x3, :lo12:fs_data_min
    ldr     x3, [x3]
    cbnz    x3, 5f
    adrp    x3, fs_data_start
    add     x3, x3, :lo12:fs_data_start
    ldr     x3, [x3]
5:  cmp     x1, x3
    b.lo    ce_bad
    add     x1, x1, x2
    adrp    x3, fs_total_blocks
    add     x3, x3, :lo12:fs_total_blocks
    ldr     x3, [x3]
    cmp     x1, x3
    b.hi    ce_bad
    add     w23, w23, #1
    b       4b
ce_ok:
    mov     w0, #0
    b       ce_ret
ce_bad:
    mov     w0, #1
    bl      fs_fail
    b       ce_ret
ce_fail:
    mov     w0, #-1
ce_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fs_read_entry_blk: w0=id x1=buf512 -> w0=0/-1
fs_read_entry_blk:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x1
    adrp    x1, fs_table_lba
    add     x1, x1, :lo12:fs_table_lba
    ldr     x1, [x1]
    sub     w0, w0, #1
    add     x0, x1, w0, uxtw
    mov     w1, #1
    mov     x2, x19
    bl      fs_blk_read
    ldp     x19, x30, [sp], #16
    ret

// fs_build_entry_blk: monta fs_new_entry_blk.
//   x0=nome (NUL) w1=pai w2=tipo w3=flags w4=dono w5=modo
//   x6=tamanho; extents de fs_ext_new/fs_ext_new_n,
//   overflow fs_new_overflow, crc fs_new_crc.
fs_build_entry_blk:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    str     w2, [sp, #40]
    str     w3, [sp, #44]
    str     w4, [sp, #48]
    str     w5, [sp, #52]
    mov     x21, x6
    adrp    x0, fs_new_entry_blk
    add     x0, x0, :lo12:fs_new_entry_blk
    mov     x1, #512
    bl      fs_memzero
    mov     x0, x19
    bl      fs_strlen
    cmp     w0, #255
    b.le    1f
    mov     w0, #255
1:  adrp    x1, fs_new_entry_blk
    add     x1, x1, :lo12:fs_new_entry_blk
    mov     x2, x0
    mov     x0, x1
    mov     x1, x19
    bl      fs_memcpy
    adrp    x22, fs_new_entry_blk
    add     x22, x22, :lo12:fs_new_entry_blk
    str     x21, [x22, #256]
    str     w20, [x22, #264]
    ldr     w0, [sp, #40]
    strb    w0, [x22, #268]
    ldr     w0, [sp, #44]
    strb    w0, [x22, #269]
    ldr     w0, [sp, #48]
    strh    w0, [x22, #270]
    ldr     w0, [sp, #52]
    strh    w0, [x22, #272]
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    ldr     w0, [x0]
    str     w0, [x22, #276]
    cmp     w0, #16
    b.le    2f
    mov     w0, #16
2:  add     x0, x22, #280
    adrp    x1, fs_ext_new
    add     x1, x1, :lo12:fs_ext_new
    adrp    x2, fs_ext_new_n
    add     x2, x2, :lo12:fs_ext_new_n
    ldr     w2, [x2]
    cmp     w2, #16
    b.le    3f
    mov     w2, #16
3:  lsl     x2, x2, #3
    bl      fs_memcpy
    adrp    x0, fs_new_overflow
    add     x0, x0, :lo12:fs_new_overflow
    ldr     w0, [x0]
    str     w0, [x22, #408]
    adrp    x0, fs_seq
    add     x0, x0, :lo12:fs_seq
    ldr     x0, [x0]
    add     x0, x0, #1
    str     x0, [x22, #416]
    adrp    x0, fs_new_crc
    add     x0, x0, :lo12:fs_new_crc
    ldr     w0, [x0]
    str     w0, [x22, #424]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_cache_set: w0=id x1=nome w2=pai w3=tipo w4=flags
//               w5=dono w6=modo x7=tamanho
fs_cache_set:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    sub     w0, w0, #1
    mov     w19, #FS_DIRENT_SIZE
    mul     w0, w0, w19
    adrp    x19, fs_table
    add     x19, x19, :lo12:fs_table
    add     x19, x19, w0, uxtw
    mov     x20, x1
    str     w2, [sp, #40]
    str     w3, [sp, #44]
    str     w4, [sp, #48]
    str     w5, [sp, #52]
    str     w6, [sp, #56]
    mov     x21, x7
    mov     x0, x19
    mov     x1, #FS_DIRENT_SIZE
    bl      fs_memzero
    mov     x0, x20
    bl      fs_strlen
    cmp     w0, #255
    b.le    1f
    mov     w0, #255
1:  mov     x2, x0
    mov     x0, x19
    mov     x1, x20
    bl      fs_memcpy
    str     x21, [x19, #256]
    adrp    x0, fs_table
    add     x0, x0, :lo12:fs_table
    sub     x0, x19, x0
    mov     x1, #FS_DIRENT_SIZE
    udiv    x0, x0, x1
    add     w0, w0, #1
    str     w0, [x19, #264]
    ldr     w0, [sp, #44]
    str     w0, [x19, #268]
    ldr     w0, [sp, #40]
    str     w0, [x19, #272]
    ldr     w0, [sp, #52]
    strh    w0, [x19, #276]
    ldr     w0, [sp, #56]
    strh    w0, [x19, #278]
    ldr     w0, [sp, #48]
    str     w0, [x19, #280]
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_cache_clear: w0=id
fs_cache_clear:
    sub     w0, w0, #1
    mov     w1, #FS_DIRENT_SIZE
    mul     w0, w0, w1
    adrp    x1, fs_table
    add     x1, x1, :lo12:fs_table
    add     x0, x1, w0, uxtw
    mov     x1, #FS_DIRENT_SIZE
    b       fs_memzero

// fs_entry_ptr: w0=id -> x0=entrada cache ou 0
fs_entry_ptr:
    cbz     w0, 1f
    adrp    x1, fs_slots
    add     x1, x1, :lo12:fs_slots
    ldr     w1, [x1]
    cmp     w0, w1
    b.hi    1f
    sub     w0, w0, #1
    mov     w1, #FS_DIRENT_SIZE
    mul     w0, w0, w1
    adrp    x1, fs_table
    add     x1, x1, :lo12:fs_table
    add     x0, x1, w0, uxtw
    ldrb    w1, [x0]
    cbz     w1, 1f
    ret
1:  mov     x0, #0
    ret

// fs_entry_id: x0=entrada cache -> w0=id (campo @264)
fs_entry_id:
    ldr     w0, [x0, #264]
    ret

// fs_free_slot -> w0=id livre ou -1 (erro 6)
fs_free_slot:
    adrp    x0, fs_table
    add     x0, x0, :lo12:fs_table
    adrp    x1, fs_slots
    add     x1, x1, :lo12:fs_slots
    ldr     w1, [x1]
    mov     w2, #0
1:  cmp     w2, w1
    b.ge    2f
    mov     w3, #FS_DIRENT_SIZE
    mul     w3, w2, w3
    ldrb    w3, [x0, x3]
    cbz     w3, 3f
    add     w2, w2, #1
    b       1b
3:  add     w0, w2, #1
    ret
2:  stp     x29, x30, [sp, #-16]!
    mov     w0, #6
    bl      fs_fail
    ldp     x29, x30, [sp], #16
    ret

// fs_name_eq: x0=entrada x1=nome w2=len -> w0=1/0
fs_name_eq:
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    3f
    add     w3, w3, #1
    b       1b
2:  ldrb    w4, [x0, x3]
    cbz     w4, 4f
3:  mov     w0, #0
    ret
4:  mov     w0, #1
    ret

// fs_find_child: w0=pai x1=nome w2=len -> x0=entrada/0
fs_find_child:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    adrp    x22, fs_table
    add     x22, x22, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w0, [x0]
    str     w0, [sp, #40]
fsfc_loop:
    ldr     w0, [sp, #40]
    cbz     w0, fsfc_none
    ldrb    w0, [x22]
    cbz     w0, fsfc_next
    ldr     w0, [x22, #272]
    cmp     w0, w19
    b.ne    fsfc_next
    mov     x0, x22
    mov     x1, x20
    mov     w2, w21
    bl      fs_name_eq
    cbnz    w0, fsfc_found
fsfc_next:
    add     x22, x22, #FS_DIRENT_SIZE
    ldr     w0, [sp, #40]
    sub     w0, w0, #1
    str     w0, [sp, #40]
    b       fsfc_loop
fsfc_found:
    mov     x0, x22
    b       fsfc_ret
fsfc_none:
    mov     x0, #0
fsfc_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_depth_id: w0=id -> w0=profundidade (raiz 0) ou -1 ciclo
fs_depth_id:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
1:  cbz     w0, 2f
    cmp     w19, #FS_MAX_DEPTH
    b.gt    3f
    bl      fs_entry_ptr
    cbz     x0, 3f
    ldr     w0, [x0, #272]
    add     w19, w19, #1
    b       1b
2:  mov     w0, w19
    b       4f
3:  mov     w0, #-1
4:  ldp     x19, x30, [sp], #16
    ret

// fs_is_desc_or_self: w0=id w1=ancestral -> w0=1/0
fs_is_desc_or_self:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w1
    mov     w20, #0
    cbz     w19, 3f                 // raiz nao e descendente
1:  cmp     w0, w19
    b.eq    2f
    cbz     w0, 3f
    cmp     w20, #FS_MAX_DEPTH
    b.gt    3f
    bl      fs_entry_ptr
    cbz     x0, 3f
    ldr     w0, [x0, #272]
    add     w20, w20, #1
    b       1b
2:  mov     w0, #1
    b       4f
3:  mov     w0, #0
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fs_subtree_height: w0=id -> w0=altura (0 folha)
fs_subtree_height:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, #0                 // max filho
    adrp    x21, fs_table
    add     x21, x21, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w22, [x0]
sh_loop:
    cbz     w22, sh_done
    ldrb    w0, [x21]
    cbz     w0, sh_next
    ldr     w0, [x21, #272]
    cmp     w0, w19
    b.ne    sh_next
    ldr     w0, [x21, #264]
    bl      fs_subtree_height
    add     w0, w0, #1
    cmp     w0, w20
    b.le    sh_next
    mov     w20, w0
sh_next:
    add     x21, x21, #FS_DIRENT_SIZE
    sub     w22, w22, #1
    b       sh_loop
sh_done:
    mov     w0, w20
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_in_trash: w0=id -> w0=1 se dentro de Sistema/Lixeira
fs_in_trash:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, #0
1:  cbz     w19, 4f
    cmp     w20, #FS_MAX_DEPTH
    b.gt    4f
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 4f
    mov     x19, x0
    ldr     w0, [x19, #272]         // pai
    cbz     w0, 4f
    bl      fs_entry_ptr
    cbz     x0, 4f
    // pai chama-se Sistema e entrada Lixeira?
    mov     x1, x19
    adrp    x2, str_fs_lixeira
    add     x2, x2, :lo12:str_fs_lixeira
    mov     w3, #0
2:  ldrb    w4, [x2, x3]
    cbz     w4, 3f
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    5f
    add     w3, w3, #1
    b       2b
3:  ldrb    w5, [x1, x3]
    cbnz    w5, 5f
    // entrada e Lixeira; pai e Sistema?
    adrp    x2, str_fs_sistema
    add     x2, x2, :lo12:str_fs_sistema
    mov     w3, #0
6:  ldrb    w4, [x2, x3]
    cbz     w4, 7f
    ldrb    w5, [x0, x3]
    cmp     w4, w5
    b.ne    5f
    add     w3, w3, #1
    b       6b
7:  ldrb    w5, [x0, x3]
    cbnz    w5, 5f
    ldr     w0, [x0, #272]
    cbnz    w0, 5f
    mov     w0, #1
    b       9f
5:  ldr     w19, [x19, #272]
    add     w20, w20, #1
    b       1b
4:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_validate_name: x0=nome w1=len -> w0=0/-1 (erro 4)
fs_validate_name:
    stp     x29, x30, [sp, #-16]!
    bl      fs4_name_validate
    cbnz    w0, 1f
    mov     w0, #4
    bl      fs_fail
    b       2f
1:  mov     w0, #0
2:  ldp     x29, x30, [sp], #16
    ret

// fs_owner_mode: x0=caminho x1=nome w2=tipo
//   -> w0=dono w1=modo w2=flags(sistema se sob Sistema/)
fs_owner_mode:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    str     w2, [sp, #24]
    // flags: caminho comeca "Sistema/" ou e "Sistema"
    mov     w2, #0
    adrp    x0, str_fs_sistema
    add     x0, x0, :lo12:str_fs_sistema
    mov     w3, #0
1:  ldrb    w4, [x0, x3]
    cbz     w4, 2f
    ldrb    w5, [x19, x3]
    cmp     w4, w5
    b.ne    3f
    add     w3, w3, #1
    b       1b
2:  ldrb    w5, [x19, x3]
    cbz     w5, 4f
    cmp     w5, #'/'
    b.ne    3f
4:  mov     w2, #1
3:  str     w2, [sp, #28]
    // dono = sessao (0 se invalido)
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.ge    5f
    mov     w0, #0
5:  str     w0, [sp, #32]
    // modo
    ldr     w2, [sp, #24]
    cbnz    w2, om_dir
    // usuarios.db -> 600
    mov     x0, x20
    adrp    x1, str_fs_usuarios_db
    add     x1, x1, :lo12:str_fs_usuarios_db
    bl      fs_str_eq
    cbnz    w0, om_600
    // .pia -> 755
    mov     x0, x20
    bl      fs_strlen
    cmp     w0, #4
    b.lt    om_file
    add     x1, x20, w0, uxtw
    ldrb    w2, [x1, #-4]
    cmp     w2, #'.'
    b.ne    om_file
    ldrb    w2, [x1, #-3]
    cmp     w2, #'p'
    b.ne    om_file
    ldrb    w2, [x1, #-2]
    cmp     w2, #'i'
    b.ne    om_file
    ldrb    w2, [x1, #-1]
    cmp     w2, #'a'
    b.ne    om_file
om_dir:
    mov     w1, #((7<<6)|5)
    b       om_done
om_600:
    mov     w1, #(6<<6)
    b       om_done
om_file:
    mov     w1, #((6<<6)|4)
om_done:
    ldr     w0, [sp, #32]
    ldr     w2, [sp, #28]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_str_eq:                           // x0,x1 -> w0=1/0
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    2f
    cbz     w3, 3f
    add     w2, w2, #1
    b       1b
2:  mov     w0, #0
    ret
3:  mov     w0, #1
    ret

.section .rodata,"a",@progbits
str_fs_usuarios_db: .asciz "usuarios.db"
.section .bss,"aw",@nobits
.align 3
fs_alloc_bmp_base: .quad 0
fs_alloc_bmp_count: .word 0
.section .text,"ax",@progbits

// ============================================================
// Caminhos
// ============================================================
// fs_resolve_impl: x0=caminho -> w0=id (0 raiz) ou -1
fs_resolve_impl:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    bl      fs_strlen
    cmp     w0, #(FS_PATH_MAX-1)
    b.hi    ri_invalid
    mov     w20, #0                 // id corrente
    mov     w21, #0                 // profundidade
ri_comp:
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    1f
    add     x19, x19, #1
    b       ri_comp
1:  cbz     w0, ri_done
    mov     x22, x19                // inicio componente
ri_scan:
    ldrb    w0, [x19]
    cbz     w0, ri_have
    cmp     w0, #'/'
    b.eq    ri_have
    add     x19, x19, #1
    b       ri_scan
ri_have:
    sub     x2, x19, x22            // len
    cbz     x2, ri_comp
    cmp     x2, #1
    b.ne    2f
    ldrb    w0, [x22]
    cmp     w0, #'.'
    b.eq    ri_comp
2:  cmp     x2, #2
    b.ne    ri_lookup
    ldrb    w0, [x22]
    cmp     w0, #'.'
    b.ne    ri_lookup
    ldrb    w0, [x22, #1]
    cmp     w0, #'.'
    b.ne    ri_lookup
    cbz     w20, ri_comp            // .. na raiz fica
    mov     w0, w20
    bl      fs_entry_ptr
    cbz     x0, ri_notfound
    ldr     w20, [x0, #272]
    sub     w21, w21, #1
    b       ri_comp
ri_lookup:
    add     w21, w21, #1
    cmp     w21, #FS_MAX_DEPTH
    b.gt    ri_depth
    cbz     w20, 3f
    mov     w0, w20
    bl      fs_entry_ptr
    cbz     x0, ri_notfound
    ldr     w0, [x0, #268]
    cbz     w0, ri_notdir
3:  mov     w0, w20
    mov     x1, x22
    sub     x2, x19, x22
    bl      fs_find_child
    cbz     x0, ri_notfound
    ldr     w20, [x0, #264]
    b       ri_comp
ri_done:
    mov     w0, w20
    adrp    x0, fs_last_error
    add     x0, x0, :lo12:fs_last_error
    str     wzr, [x0]
    mov     w0, w20
    b       ri_ret
ri_notfound:
    mov     w0, #2
    bl      fs_fail
    b       ri_ret
ri_notdir:
    mov     w0, #7
    bl      fs_fail
    b       ri_ret
ri_depth:
    mov     w0, #8
    bl      fs_fail
    b       ri_ret
ri_invalid:
    mov     w0, #4
    bl      fs_fail
ri_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_parse_parent: x0=caminho x1=buf_nome256
//   -> w0=id_pai ou -1; nome final em buf (NUL)
fs_parse_parent:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    bl      fs_strlen
    cmp     w0, #(FS_PATH_MAX-1)
    b.hi    pp_invalid
    cbz     w0, pp_invalid
    // ultimo '/' nao final
    mov     w21, w0                 // len
    mov     w22, #-1                // pos ultimo '/'
    mov     w23, #0
1:  cmp     w23, w21
    b.ge    2f
    ldrb    w0, [x19, x23]
    cmp     w0, #'/'
    b.ne    3f
    // '/' final (so barras depois) nao conta
    add     w24, w23, #1
4:  cmp     w24, w21
    b.ge    3f
    ldrb    w0, [x19, x24]
    cmp     w0, #'/'
    b.ne    5f
    add     w24, w24, #1
    b       4b
5:  mov     w22, w23
3:  add     w23, w23, #1
    b       1b
2:  cmp     w22, #0
    b.lt    pp_root
    // pai = caminho ate w22 (copiar para stack)
    sub     sp, sp, #1024
    mov     x0, sp
    mov     x1, x19
    mov     w2, w22
    cbz     w2, 6f                  // "/nome": pai raiz
    bl      fs_memcpy
    strb    wzr, [sp, x22]
    mov     x0, sp
    bl      fs_resolve_impl
    mov     w23, w0
    add     sp, sp, #1024
    cmp     w23, #0
    b.lt    pp_fail_keep
    add     w22, w22, #1            // inicio do nome
    b       pp_name
6:  add     sp, sp, #1024
pp_root:
    mov     w23, #0
    mov     w22, #0
    // saltar barras iniciais
7:  ldrb    w0, [x19, x22]
    cmp     w0, #'/'
    b.ne    pp_name
    add     w22, w22, #1
    b       7b
pp_name:
    mov     w24, #0                 // len nome
8:  add     w0, w22, w24
    cmp     w0, w21
    b.ge    9f
    ldrb    w0, [x19, x0]
    cmp     w0, #'/'
    b.eq    9f
    cmp     w24, #255
    b.ge    pp_invalid
    strb    w0, [x20, x24]
    add     w24, w24, #1
    b       8b
9:  strb    wzr, [x20, x24]
    cbz     w24, pp_invalid
    cmp     w24, #1
    b.ne    10f
    ldrb    w0, [x20]
    cmp     w0, #'.'
    b.eq    pp_invalid
10: cmp     w24, #2
    b.ne    11f
    ldrb    w0, [x20]
    cmp     w0, #'.'
    b.ne    11f
    ldrb    w0, [x20, #1]
    cmp     w0, #'.'
    b.eq    pp_invalid
11: mov     x0, x20
    mov     w1, w24
    bl      fs_validate_name
    cbnz    w0, pp_fail_keep
    // pai tem de ser pasta e profundidade caber
    cbz     w23, pp_ok
    mov     w0, w23
    bl      fs_entry_ptr
    cbz     x0, pp_notfound
    ldr     w0, [x0, #268]
    cbz     w0, pp_notdir
    mov     w0, w23
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    pp_depth
    cmp     w0, #(FS_MAX_DEPTH-1)
    b.gt    pp_depth
pp_ok:
    mov     w0, w23
    b       pp_ret
pp_notfound:
    mov     w0, #2
    bl      fs_fail
    b       pp_ret
pp_notdir:
    mov     w0, #7
    bl      fs_fail
    b       pp_ret
pp_depth:
    mov     w0, #8
    bl      fs_fail
    b       pp_ret
pp_invalid:
    mov     w0, #4
    bl      fs_fail
    b       pp_ret
pp_fail_keep:
    mov     w0, #-1
pp_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fs_protected_id: w0=id -> w0=1 se pasta da estrutura
// (profundidade <=2 e nome conhecido, ou Sistema/Usuário)
fs_protected_id:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    cbz     w0, prot_yes
    bl      fs_entry_ptr
    cbz     x0, prot_no
    mov     x20, x0
    ldr     w0, [x20, #268]
    cbz     w0, prot_no
    mov     w0, w19
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    prot_no
    cmp     w0, #2
    b.gt    prot_no
    adrp    x19, fs_prot_names
    add     x19, x19, :lo12:fs_prot_names
1:  ldr     x0, [x19], #8
    cbz     x0, prot_no
    mov     x1, x20
    // comparar x0 (const) com nome da entrada x1
    mov     w2, #0
2:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    1b
    cbz     w3, prot_yes
    add     w2, w2, #1
    b       2b
prot_yes:
    mov     w0, #1
    b       prot_ret
prot_no:
    mov     w0, #0
prot_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_ensure_lixeira -> w0=id Sistema/Lixeira ou -1
// (cria Sistema/Lixeira em transacoes se faltarem)
fs_ensure_lixeira:
    stp     x19, x30, [sp, #-32]!
    adrp    x0, str_fs_path_lixeira
    add     x0, x0, :lo12:str_fs_path_lixeira
    bl      fs_resolve_impl
    cmp     w0, #0
    b.gt    9f
    adrp    x0, str_fs_sistema
    add     x0, x0, :lo12:str_fs_sistema
    bl      fs_resolve_impl
    cmp     w0, #0
    b.gt    1f
    mov     w0, #0
    adrp    x1, str_fs_sistema
    add     x1, x1, :lo12:str_fs_sistema
    bl      fs_mkdir_id_impl
    cmp     w0, #0
    b.lt    9f
1:  mov     w19, w0
    mov     x1, x19
    mov     w0, w19
    adrp    x1, str_fs_lixeira
    add     x1, x1, :lo12:str_fs_lixeira
    bl      fs_mkdir_id_impl
9:  ldp     x19, x30, [sp], #32
    ret

.section .rodata,"a",@progbits
str_fs_path_lixeira: .asciz "Sistema/Lixeira"
.section .text,"ax",@progbits

// ============================================================
// Escrita de arquivo (impl, sem wrappers de permissao)
// fs_write_impl: x0=caminho x1=buf w2=tamanho -> w0=0/-1
// ============================================================
fs_write_impl:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // caminho
    mov     x20, x1                 // buf
    mov     w21, w2                 // tamanho
    sub     sp, sp, #320            // nome[256] + folga
    mov     x0, x19
    mov     x1, sp
    bl      fs_parse_parent
    cmp     w0, #0
    b.lt    wi_fail
    mov     w22, w0                 // pai
    mov     x0, sp
    bl      fs_strlen
    mov     w0, w22
    mov     x1, sp
    mov     w2, w0
    // len certo:
    mov     x0, sp
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w22
    mov     x1, sp
    bl      fs_find_child
    mov     x23, x0                 // entrada existente ou 0
    mov     w24, #0                 // id destino
    mov     w25, #0                 // dono
    mov     w26, #0                 // modo/flags empacotados
    cbz     x23, wi_new
    ldr     w0, [x23, #268]
    cbnz    w0, wi_isdir
    ldr     w24, [x23, #264]
    ldrh    w25, [x23, #276]
    ldrh    w0, [x23, #278]
    ldr     w1, [x23, #280]
    orr     w26, w0, w1, lsl #16
    // extents antigos
    mov     w0, w24
    adrp    x1, fs_entry_blk
    add     x1, x1, :lo12:fs_entry_blk
    bl      fs_read_entry_blk
    cbnz    w0, wi_fail
    adrp    x0, fs_entry_blk
    add     x0, x0, :lo12:fs_entry_blk
    adrp    x1, fs_ext_old
    add     x1, x1, :lo12:fs_ext_old
    adrp    x2, fs_ov_old
    add     x2, x2, :lo12:fs_ov_old
    bl      fs_collect_extents
    cbnz    w0, wi_fail
    adrp    x0, fs_coll_ext_n
    add     x0, x0, :lo12:fs_coll_ext_n
    ldr     w0, [x0]
    adrp    x1, fs_ext_old_n
    add     x1, x1, :lo12:fs_ext_old_n
    str     w0, [x1]
    adrp    x0, fs_coll_ov_n
    add     x0, x0, :lo12:fs_coll_ov_n
    ldr     w0, [x0]
    adrp    x1, fs_ov_old_n
    add     x1, x1, :lo12:fs_ov_old_n
    str     w0, [x1]
    b       wi_plan
wi_new:
    bl      fs_free_slot
    cmp     w0, #0
    b.lt    wi_fail
    mov     w24, w0
    adrp    x0, fs_ext_old_n
    add     x0, x0, :lo12:fs_ext_old_n
    str     wzr, [x0]
    adrp    x0, fs_ov_old_n
    add     x0, x0, :lo12:fs_ov_old_n
    str     wzr, [x0]
    mov     x0, x19
    mov     x1, sp
    mov     w2, #0
    bl      fs_owner_mode
    mov     w25, w0
    orr     w26, w1, w2, lsl #16
wi_plan:
    // guardar dono/pai/modo/flags/novo (registos reusados)
    str     w25, [sp, #296]         // dono
    str     w22, [sp, #300]         // pai
    and     w0, w26, #0xFFFF
    str     w0, [sp, #304]          // modo
    lsr     w0, w26, #16
    str     w0, [sp, #308]          // flags
    cmp     x23, #0
    cset    w0, eq
    str     w0, [sp, #312]          // novo?
    // blocos de dados + estimativa de overflow
    add     w0, w21, #511
    lsr     w0, w0, #9
    str     w0, [sp, #256]          // n_dados
    mov     w1, #0                  // overflow estimado
    cbz     w0, wi_alloc
    // extents no pior caso: min(n_dados, FS_EXT_MAX)
    mov     w1, w0
    cmp     w1, #FS_EXT_MAX
    b.le    1f
    mov     w1, #FS_EXT_MAX
1:  cmp     w1, #16
    b.le    2f
    sub     w1, w1, #16
    add     w1, w1, #62
    mov     w2, #63
    udiv    w1, w1, w2
    b       3f
2:  mov     w1, #0
3:  str     w1, [sp, #260]          // ov estimado
    add     w0, w0, w1
wi_alloc:
    str     wzr, [sp, #264]         // tentou exato?
wi_alloc_try:
    bl      fs_alloc_plan
    cbz     w0, wi_have_plan
    ldr     w0, [sp, #260]
    cbz     w0, wi_fail
    ldr     w0, [sp, #264]
    cbnz    w0, wi_fail
    mov     w0, #1
    str     w0, [sp, #264]
    str     wzr, [sp, #260]
    ldr     w0, [sp, #256]
    b       wi_alloc_try
wi_have_plan:
    // separar dados/overflow: extents ate cobrir n_dados;
    // a cauda do ultimo extent vira pool de overflow
    ldr     w0, [sp, #256]
    cbz     w0, wi_no_data
    adrp    x1, fs_ext_new_n
    add     x1, x1, :lo12:fs_ext_new_n
    ldr     w1, [x1]
    mov     w2, #0                  // i
    mov     w3, #0                  // acumulado
wi_split:
    cmp     w2, w1
    b.ge    wi_split_done
    adrp    x4, fs_ext_new
    add     x4, x4, :lo12:fs_ext_new
    add     x4, x4, w2, uxtw #3
    ldr     w5, [x4, #4]
    add     w3, w3, w5
    cmp     w3, w0
    b.lt    wi_split_next
    // este extent fecha os dados; cauda = pool
    sub     w6, w3, w0              // cauda
    sub     w5, w5, w6
    str     w5, [x4, #4]
    ldr     w7, [x4]
    add     w7, w7, w5              // inicio do pool
    str     w7, [sp, #268]          // pool inicio
    str     w6, [sp, #272]          // pool n
    add     w2, w2, #1
    adrp    x4, fs_ext_new_n
    add     x4, x4, :lo12:fs_ext_new_n
    str     w2, [x4]
    b       wi_ov_need
wi_split_next:
    add     w2, w2, #1
    b       wi_split
wi_split_done:
    str     wzr, [sp, #272]
wi_ov_need:
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    ldr     w0, [x0]
    cmp     w0, #16
    b.le    wi_ov_none
    sub     w0, w0, #16
    add     w0, w0, #62
    mov     w1, #63
    udiv    w0, w0, w1              // blocos overflow precisos
    ldr     w1, [sp, #272]
    cmp     w0, w1
    b.gt    wi_full
    str     w0, [sp, #276]
    // lista de blocos overflow = pool[0..n)
    mov     w2, #0
4:  cmp     w2, w0
    b.ge    wi_write_data
    ldr     w3, [sp, #268]
    add     w3, w3, w2
    adrp    x4, fs_ov_new
    add     x4, x4, :lo12:fs_ov_new
    str     w3, [x4, w2, uxtw #2]
    add     w2, w2, #1
    b       4b
wi_ov_none:
    str     wzr, [sp, #276]
    b       wi_write_data
wi_no_data:
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    str     wzr, [x0]
    str     wzr, [sp, #276]
wi_write_data:
    ldr     w0, [sp, #276]
    adrp    x1, fs_ov_new_n
    add     x1, x1, :lo12:fs_ov_new_n
    str     w0, [x1]
    cbz     w0, 5f
    adrp    x0, fs_ov_new
    add     x0, x0, :lo12:fs_ov_new
    ldr     w0, [x0]
    adrp    x1, fs_new_overflow
    add     x1, x1, :lo12:fs_new_overflow
    str     w0, [x1]
    b       6f
5:  adrp    x0, fs_new_overflow
    add     x0, x0, :lo12:fs_new_overflow
    str     wzr, [x0]
6:  // escrever dados copy-on-write nos extents
    mov     w22, #0                 // offset no buf (reusa w22)
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    ldr     w23, [x0]               // n extents (reusa x23)
    mov     w24, w24                // id destino mantem
    str     w24, [sp, #280]
    mov     w24, #0                 // i extent
wi_data_ext:
    cmp     w24, w23
    b.ge    wi_data_done
    adrp    x0, fs_ext_new
    add     x0, x0, :lo12:fs_ext_new
    add     x0, x0, w24, uxtw #3
    ldr     w25, [x0]               // inicio (reusa w25: dono guardado)
    str     w25, [sp, #284]
    ldr     w26, [x0, #4]           // n blocos
    str     w26, [sp, #288]
    // dono/modo estavam em w25/w26: recuperar de stack
    b       wi_data_blocks
wi_data_blocks:
    ldr     w0, [sp, #288]
    cbz     w0, wi_data_ext_next
    // bloco a bloco (ultimo parcial com zeros)
    mov     w0, #512
    // bytes neste bloco
    sub     w1, w21, w22
    cmp     w1, #512
    b.ge    wi_full_block
    // parcial: montar em fs_scratch
    adrp    x0, fs_scratch
    add     x0, x0, :lo12:fs_scratch
    mov     x1, #512
    bl      fs_memzero
    adrp    x0, fs_scratch
    add     x0, x0, :lo12:fs_scratch
    add     x1, x20, w22, uxtw
    sub     w2, w21, w22
    bl      fs_memcpy
    ldr     w0, [sp, #284]
    mov     w1, #1
    adrp    x2, fs_scratch
    add     x2, x2, :lo12:fs_scratch
    bl      fs_blk_write
    cbnz    w0, wi_fail
    add     w22, w22, #512
    b       wi_data_block_next
wi_full_block:
    // quantos blocos inteiros restam neste extent?
    ldr     w0, [sp, #288]
    sub     w1, w21, w22
    lsr     w1, w1, #9
    cmp     w1, w0
    b.le    7f
    mov     w1, w0
7:  ldr     w0, [sp, #284]
    add     x2, x20, w22, uxtw
    str     w1, [sp, #292]
    bl      fs_blk_write
    cbnz    w0, wi_fail
    ldr     w1, [sp, #292]
    lsl     w0, w1, #9
    add     w22, w22, w0
    ldr     w0, [sp, #284]
    add     w0, w0, w1
    str     w0, [sp, #284]
    ldr     w0, [sp, #288]
    sub     w0, w0, w1
    str     w0, [sp, #288]
    b       wi_data_blocks
wi_data_block_next:
    ldr     w0, [sp, #284]
    add     w0, w0, #1
    str     w0, [sp, #284]
    ldr     w0, [sp, #288]
    sub     w0, w0, #1
    str     w0, [sp, #288]
    b       wi_data_blocks
wi_data_ext_next:
    add     w24, w24, #1
    b       wi_data_ext
wi_data_done:
    // blocos de overflow
    ldr     w0, [sp, #276]
    cbz     w0, wi_crc
    mov     w22, #0                 // i overflow
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    ldr     w23, [x0]
    sub     w23, w23, #16           // extents alem dos inline
wi_ov_write:
    ldr     w0, [sp, #276]
    cmp     w22, w0
    b.ge    wi_crc
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    mov     x1, #512
    bl      fs_memzero
    mov     w0, w22
    mov     w1, #63
    mul     w0, w0, w1
    sub     w1, w23, w0
    cmp     w1, #63
    b.le    8f
    mov     w1, #63
8:  str     w1, [sp, #292]          // n neste bloco
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    str     w1, [x0, #4]
    add     w0, w22, #1
    ldr     w1, [sp, #276]
    cmp     w0, w1
    b.ge    9f
    adrp    x1, fs_ov_new
    add     x1, x1, :lo12:fs_ov_new
    ldr     w0, [x1, w0, uxtw #2]
    adrp    x1, fs_ov_blk
    add     x1, x1, :lo12:fs_ov_blk
    str     w0, [x1]
9:  mov     w0, w22
    mov     w1, #63
    mul     w0, w0, w1
    add     w0, w0, #16
    adrp    x1, fs_ext_new
    add     x1, x1, :lo12:fs_ext_new
    add     x1, x1, w0, uxtw #3
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    add     x0, x0, #8
    ldr     w2, [sp, #292]
    lsl     x2, x2, #3
    bl      fs_memcpy
    adrp    x0, fs_ov_new
    add     x0, x0, :lo12:fs_ov_new
    ldr     w0, [x0, w22, uxtw #2]
    mov     w1, #1
    adrp    x2, fs_ov_blk
    add     x2, x2, :lo12:fs_ov_blk
    bl      fs_blk_write
    cbnz    w0, wi_fail
    add     w22, w22, #1
    b       wi_ov_write
wi_crc:
    mov     x0, x20
    mov     w1, w21
    bl      fs4_crc32
    adrp    x1, fs_new_crc
    add     x1, x1, :lo12:fs_new_crc
    str     w0, [x1]
    bl      sd_flush
    cbnz    w0, wi_io
    // transacao: marcar novos, entrada, libertar antigos
    bl      fs_txn_begin
    adrp    x0, fs_ext_new
    add     x0, x0, :lo12:fs_ext_new
    adrp    x1, fs_ext_new_n
    add     x1, x1, :lo12:fs_ext_new_n
    ldr     w1, [x1]
    mov     w2, #1
    bl      fs_bmp_apply
    cbnz    w0, wi_fail
    adrp    x0, fs_ov_new
    add     x0, x0, :lo12:fs_ov_new
    adrp    x1, fs_ov_new_n
    add     x1, x1, :lo12:fs_ov_new_n
    ldr     w1, [x1]
    mov     w2, #1
    bl      fs_bmp_apply_ov
    cbnz    w0, wi_fail
    // entrada nova (dono/modo/flags guardados em wi_plan)
    mov     x0, sp
    ldr     w1, [sp, #300]          // pai
    mov     w2, #0
    ldr     w3, [sp, #308]          // flags
    ldr     w4, [sp, #296]          // dono
    ldr     w5, [sp, #304]          // modo
    mov     w6, w21
    bl      fs_build_entry_blk
    adrp    x0, fs_table_lba
    add     x0, x0, :lo12:fs_table_lba
    ldr     x0, [x0]
    ldr     w1, [sp, #280]
    sub     w1, w1, #1
    add     x0, x0, w1, uxtw
    adrp    x1, fs_new_entry_blk
    add     x1, x1, :lo12:fs_new_entry_blk
    bl      fs_txn_add
    cbnz    w0, wi_fail
    // delta de entradas se for novo
    ldr     w0, [sp, #312]
    cbz     w0, 10f
    adrp    x0, fs_txn_delta
    add     x0, x0, :lo12:fs_txn_delta
    mov     w1, #1
    str     w1, [x0]
10: adrp    x0, fs_ext_old
    add     x0, x0, :lo12:fs_ext_old
    adrp    x1, fs_ext_old_n
    add     x1, x1, :lo12:fs_ext_old_n
    ldr     w1, [x1]
    mov     w2, #0
    bl      fs_bmp_apply
    cbnz    w0, wi_fail
    adrp    x0, fs_ov_old
    add     x0, x0, :lo12:fs_ov_old
    adrp    x1, fs_ov_old_n
    add     x1, x1, :lo12:fs_ov_old_n
    ldr     w1, [x1]
    mov     w2, #0
    bl      fs_bmp_apply_ov
    cbnz    w0, wi_fail
    bl      fs_txn_commit
    cbnz    w0, wi_fail
    // livres e cache
    adrp    x0, fs_ext_new
    add     x0, x0, :lo12:fs_ext_new
    adrp    x1, fs_ext_new_n
    add     x1, x1, :lo12:fs_ext_new_n
    ldr     w1, [x1]
    bl      fs_extents_blocks
    adrp    x1, fs_ov_new_n
    add     x1, x1, :lo12:fs_ov_new_n
    ldr     w1, [x1]
    add     x0, x0, x1
    adrp    x1, fs_free_blocks
    add     x1, x1, :lo12:fs_free_blocks
    ldr     x2, [x1]
    sub     x2, x2, x0
    str     x2, [x1]
    adrp    x0, fs_ext_old
    add     x0, x0, :lo12:fs_ext_old
    adrp    x1, fs_ext_old_n
    add     x1, x1, :lo12:fs_ext_old_n
    ldr     w1, [x1]
    bl      fs_extents_blocks
    adrp    x1, fs_ov_old_n
    add     x1, x1, :lo12:fs_ov_old_n
    ldr     w1, [x1]
    add     x0, x0, x1
    adrp    x1, fs_free_blocks
    add     x1, x1, :lo12:fs_free_blocks
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
    ldr     w0, [sp, #280]
    mov     x1, sp
    ldr     w2, [sp, #300]
    mov     w3, #0
    ldr     w4, [sp, #308]
    ldr     w5, [sp, #296]
    ldr     w6, [sp, #304]
    mov     w7, w21
    bl      fs_cache_set
    mov     w0, #0
    b       wi_ret
wi_isdir:
    mov     w0, #7
    bl      fs_fail
    b       wi_ret
wi_full:
    mov     w0, #6
    bl      fs_fail
    b       wi_ret
wi_io:
    mov     w0, #1
    bl      fs_fail
    b       wi_ret
wi_fail:
    mov     w0, #-1
wi_ret:
    add     sp, sp, #320
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// ============================================================
// Leitura (impl): fs_read_impl
//   x0=caminho x1=buf w2=max w3=offset w4=fallback_nome_base
//   -> w0=bytes lidos ou -1
// ============================================================
fs_read_impl:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    str     w4, [sp, #72]
    bl      fs_resolve_impl
    cmp     w0, #0
    b.gt    rd_have_id
    // fallback: nome simples -> primeiro com esse nome base
    ldr     w0, [sp, #72]
    cbz     w0, rd_fail
    mov     x0, x19
    bl      fs_strlen
    mov     w23, w0
    mov     w0, #0
1:  cmp     w0, w23
    b.ge    2f
    ldrb    w1, [x19, x0]
    cmp     w1, #'/'
    b.eq    rd_fail
    add     w0, w0, #1
    b       1b
2:  adrp    x24, fs_table
    add     x24, x24, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w25, [x0]
rd_scan:
    cbz     w25, rd_notfound
    ldrb    w0, [x24]
    cbz     w0, rd_scan_next
    ldr     w0, [x24, #268]
    cbnz    w0, rd_scan_next
    mov     x0, x24
    mov     x1, x19
    mov     w2, w23
    bl      fs_name_eq
    cbz     w0, rd_scan_next
    ldr     w0, [x24, #264]
    str     w0, [sp, #76]
    bl      fs_in_trash
    cbnz    w0, rd_scan_next
    ldr     w0, [sp, #76]
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, rd_scan_next
    ldr     w0, [sp, #76]
    b       rd_have_id
rd_scan_next:
    add     x24, x24, #FS_DIRENT_SIZE
    sub     w25, w25, #1
    b       rd_scan
rd_have_id:
    mov     w23, w0                 // id
    bl      fs_entry_ptr
    cbz     x0, rd_notfound
    ldr     w1, [x0, #268]
    cbnz    w1, rd_isdir
    ldr     x24, [x0, #256]         // tamanho u64
    cmp     x22, x24
    b.hs    rd_zero
    sub     x0, x24, x22
    cmp     x0, x21
    b.le    3f
    mov     x0, x21
3:  mov     w21, w0                 // a ler
    mov     w0, w23
    adrp    x1, fs_entry_blk
    add     x1, x1, :lo12:fs_entry_blk
    bl      fs_read_entry_blk
    cbnz    w0, rd_fail
    adrp    x0, fs_entry_blk
    add     x0, x0, :lo12:fs_entry_blk
    adrp    x1, fs_ext_old
    add     x1, x1, :lo12:fs_ext_old
    adrp    x2, fs_ov_old
    add     x2, x2, :lo12:fs_ov_old
    bl      fs_collect_extents
    cbnz    w0, rd_fail
    // percorrer extents em streaming
    mov     w23, #0                 // lidos
    mov     x24, #0                 // posicao no arquivo (blocos*512 aprox via bytes)
    adrp    x0, fs_coll_ext_n
    add     x0, x0, :lo12:fs_coll_ext_n
    ldr     w25, [x0]
    mov     w26, #0                 // i extent
rd_ext:
    cmp     w26, w25
    b.ge    rd_done
    cmp     w23, w21
    b.ge    rd_done
    adrp    x0, fs_ext_old
    add     x0, x0, :lo12:fs_ext_old
    add     x0, x0, w26, uxtw #3
    ldr     w1, [x0]                // inicio
    ldr     w2, [x0, #4]            // n blocos
    str     w1, [sp, #76]
    str     w2, [sp, #80]
    lsl     x3, x2, #9              // bytes do extent
    add     x4, x24, x3             // fim
    cmp     x4, x22
    b.le    rd_ext_skip            // antes do offset
    // primeiro bloco util dentro do extent
    mov     x5, #0                  // skip bytes no extent
    cmp     x24, x22
    b.ge    4f
    sub     x5, x22, x24
4:  str     x5, [sp, #88]
rd_block:
    cmp     w23, w21
    b.ge    rd_done
    ldr     x5, [sp, #88]
    ldr     w2, [sp, #80]
    lsl     x3, x2, #9
    cmp     x5, x3
    b.ge    rd_ext_next
    lsr     x6, x5, #9              // bloco dentro do extent
    and     x7, x5, #511            // offset no bloco
    ldr     w0, [sp, #76]
    add     x0, x0, x6
    str     x7, [sp, #96]
    // ler bloco (direto se alinhado e couber inteiro)
    cbz     x7, 5f
    b       rd_partial
5:  sub     w1, w21, w23
    cmp     w1, #512
    b.lt    rd_partial
    // quantos blocos inteiros seguidos?
    ldr     w2, [sp, #80]
    sub     x2, x2, x6
    sub     w1, w21, w23
    lsr     w1, w1, #9
    cmp     w1, w2
    b.le    6f
    mov     w1, w2
6:  add     x2, x20, w23, uxtw
    str     w1, [sp, #104]
    bl      fs_blk_read
    cbnz    w0, rd_fail
    ldr     w1, [sp, #104]
    lsl     w0, w1, #9
    add     w23, w23, w0
    ldr     x5, [sp, #88]
    add     x5, x5, x0
    str     x5, [sp, #88]
    b       rd_block
rd_partial:
    mov     w1, #1
    adrp    x2, fs_scratch
    add     x2, x2, :lo12:fs_scratch
    bl      fs_blk_read
    cbnz    w0, rd_fail
    ldr     x7, [sp, #96]
    mov     w0, #512
    sub     w0, w0, w7
    sub     w1, w21, w23
    cmp     w0, w1
    b.le    7f
    mov     w0, w1
7:  add     x0, x20, w23, uxtw
    adrp    x1, fs_scratch
    add     x1, x1, :lo12:fs_scratch
    add     x1, x1, x7
    sub     w2, w21, w23
    mov     w3, #512
    sub     w3, w3, w7
    cmp     w3, w2
    b.le    8f
    mov     w3, w2
8:  mov     x2, x3
    str     w3, [sp, #104]
    bl      fs_memcpy
    ldr     w3, [sp, #104]
    add     w23, w23, w3
    ldr     x5, [sp, #88]
    add     x5, x5, x3
    str     x5, [sp, #88]
    b       rd_block
rd_ext_skip:
    mov     x24, x4
    add     w26, w26, #1
    b       rd_ext
rd_ext_next:
    ldr     w2, [sp, #80]
    lsl     x3, x2, #9
    add     x24, x24, x3
    add     w26, w26, #1
    b       rd_ext
rd_done:
    mov     w0, w23
    b       rd_ret
rd_zero:
    mov     w0, #0
    b       rd_ret
rd_notfound:
    mov     w0, #2
    bl      fs_fail
    b       rd_ret
rd_isdir:
    mov     w0, #7
    bl      fs_fail
    b       rd_ret
rd_fail:
    mov     w0, #-1
rd_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #128
    ret

// ============================================================
// mkdir / criar vazio (impl)
// fs_mkdir_id_impl: w0=pai x1=nome -> w0=id/-1
// ============================================================
fs_mkdir_id_impl:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     x0, x1
    bl      fs_strlen
    mov     w21, w0
    mov     x0, x20
    mov     w1, w21
    bl      fs_validate_name
    cbnz    w0, mk_fail
    cbz     w19, 1f
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, mk_notfound
    ldr     w0, [x0, #268]
    cbz     w0, mk_notdir
    mov     w0, w19
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    mk_depth
    cmp     w0, #(FS_MAX_DEPTH-1)
    b.gt    mk_depth
1:  mov     w0, w19
    mov     x1, x20
    mov     w2, w21
    bl      fs_find_child
    cbnz     x0, mk_exists
    bl      fs_free_slot
    cmp     w0, #0
    b.lt    mk_fail
    mov     w22, w0
    // dono/modo/flags pelo caminho do pai (aprox: nome Sistema?)
    mov     x0, x20
    mov     x1, x20
    mov     w2, #1
    bl      fs_owner_mode
    str     w0, [sp, #40]
    str     w1, [sp, #44]
    str     w2, [sp, #48]
    // flag sistema se pai sob Sistema ou nome Sistema na raiz
    cbz     w19, mk_entry
    mov     w0, w19
    bl      fs_entry_ptr
    ldr     w0, [x0, #280]
    and     w0, w0, #1
    cbz     w0, mk_entry
    mov     w0, #1
    str     w0, [sp, #48]
mk_entry:
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    str     wzr, [x0]
    adrp    x0, fs_new_overflow
    add     x0, x0, :lo12:fs_new_overflow
    str     wzr, [x0]
    adrp    x0, fs_new_crc
    add     x0, x0, :lo12:fs_new_crc
    str     wzr, [x0]
    mov     x0, x20
    mov     w1, w19
    mov     w2, #1
    ldr     w3, [sp, #48]
    ldr     w4, [sp, #40]
    ldr     w5, [sp, #44]
    mov     x6, #0
    bl      fs_build_entry_blk
    bl      fs_txn_begin
    adrp    x0, fs_table_lba
    add     x0, x0, :lo12:fs_table_lba
    ldr     x0, [x0]
    sub     w1, w22, #1
    add     x0, x0, w1, uxtw
    adrp    x1, fs_new_entry_blk
    add     x1, x1, :lo12:fs_new_entry_blk
    bl      fs_txn_add
    cbnz    w0, mk_fail
    adrp    x0, fs_txn_delta
    add     x0, x0, :lo12:fs_txn_delta
    mov     w1, #1
    str     w1, [x0]
    bl      fs_txn_commit
    cbnz    w0, mk_fail
    mov     w0, w22
    mov     x1, x20
    mov     w2, w19
    mov     w3, #1
    ldr     w4, [sp, #48]
    ldr     w5, [sp, #40]
    ldr     w6, [sp, #44]
    mov     x7, #0
    bl      fs_cache_set
    mov     w0, w22
    b       mk_ret
mk_notfound:
    mov     w0, #2
    bl      fs_fail
    b       mk_ret
mk_notdir:
    mov     w0, #7
    bl      fs_fail
    b       mk_ret
mk_depth:
    mov     w0, #8
    bl      fs_fail
    b       mk_ret
mk_exists:
    mov     w0, #3
    bl      fs_fail
    b       mk_ret
mk_fail:
    mov     w0, #-1
mk_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

fs_mkdir_impl:                      // x0=caminho -> w0=id/-1
    stp     x19, x30, [sp, #-16]!
    sub     sp, sp, #320
    mov     x19, x0
    mov     x1, sp
    bl      fs_parse_parent
    cmp     w0, #0
    b.lt    1f
    mov     x1, sp
    bl      fs_mkdir_id_impl
1:  add     sp, sp, #320
    ldp     x19, x30, [sp], #16
    ret

// ============================================================
// Mover/renomear (impl): fs_move_impl x0=origem x1=destino
// ============================================================
fs_move_impl:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    sub     sp, sp, #320            // nome destino
    bl      fs_resolve_impl         // origem (x0 ja)
    cmp     w0, #0
    b.le    mv_fail
    mov     w21, w0                 // id origem
    mov     x0, x20
    mov     x1, sp
    bl      fs_parse_parent
    cmp     w0, #0
    b.lt    mv_fail
    mov     w22, w0                 // pai destino
    mov     x0, sp
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w22
    mov     x1, sp
    bl      fs_find_child
    cbz     x0, mv_free
    ldr     w0, [x0, #264]
    cmp     w0, w21
    b.eq    mv_ok                   // mesmo lugar: ok
    mov     w0, #3
    bl      fs_fail
    b       mv_ret
mv_free:
    mov     w0, w22                 // pai destino
    mov     w1, w21                 // dentro da origem?
    bl      fs_is_desc_or_self
    cbnz    w0, mv_inside
    mov     w0, w22
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    mv_depth
    mov     w23, w0
    mov     w0, w21
    bl      fs_subtree_height
    add     w0, w0, w23
    add     w0, w0, #1
    cmp     w0, #FS_MAX_DEPTH
    b.gt    mv_depth
    // reler entrada, trocar nome/pai/seq, transacao
    mov     w0, w21
    adrp    x1, fs_entry_blk
    add     x1, x1, :lo12:fs_entry_blk
    bl      fs_read_entry_blk
    cbnz    w0, mv_fail
    adrp    x0, fs_entry_blk
    add     x0, x0, :lo12:fs_entry_blk
    mov     x1, #256
    bl      fs_memzero
    mov     x0, sp
    bl      fs_strlen
    mov     x2, x0
    adrp    x0, fs_entry_blk
    add     x0, x0, :lo12:fs_entry_blk
    mov     x1, sp
    bl      fs_memcpy
    adrp    x0, fs_entry_blk
    add     x0, x0, :lo12:fs_entry_blk
    str     w22, [x0, #264]
    adrp    x1, fs_seq
    add     x1, x1, :lo12:fs_seq
    ldr     x1, [x1]
    add     x1, x1, #1
    str     x1, [x0, #416]
    bl      fs_txn_begin
    adrp    x0, fs_table_lba
    add     x0, x0, :lo12:fs_table_lba
    ldr     x0, [x0]
    sub     w1, w21, #1
    add     x0, x0, w1, uxtw
    adrp    x1, fs_entry_blk
    add     x1, x1, :lo12:fs_entry_blk
    bl      fs_txn_add
    cbnz    w0, mv_fail
    bl      fs_txn_commit
    cbnz    w0, mv_fail
    // cache: nome/pai (resto preservado)
    mov     w0, w21
    bl      fs_entry_ptr
    mov     x23, x0
    mov     x0, x23
    mov     x1, #256
    bl      fs_memzero
    mov     x0, sp
    bl      fs_strlen
    mov     x2, x0
    mov     x0, x23
    mov     x1, sp
    bl      fs_memcpy
    str     w22, [x23, #272]
mv_ok:
    mov     w0, #0
    b       mv_ret
mv_inside:
    mov     w0, #9
    bl      fs_fail
    b       mv_ret
mv_depth:
    mov     w0, #8
    bl      fs_fail
    b       mv_ret
mv_fail:
    mov     w0, #-1
mv_ret:
    add     sp, sp, #320
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ============================================================
// Apagar arvore (impl): fs_delete_tree_id_impl w0=id
// Lotes de 48 entradas; marca subarvore por passes.
// ============================================================
fs_delete_tree_id_impl:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    cbz     w0, dt_protected
    bl      fs_entry_ptr
    cbz     x0, dt_notfound
    mov     w0, w19
    bl      fs_protected_id
    cbnz    w0, dt_protected
    // nao apagar a propria Lixeira
    mov     w0, w19
    bl      fs_in_trash
    cbz     w0, dt_mark
    mov     w0, w19
    bl      fs_entry_ptr
    mov     x1, x0
    adrp    x0, str_fs_lixeira
    add     x0, x0, :lo12:str_fs_lixeira
    bl      fs_str_eq
    cbnz    w0, dt_protected
dt_mark:
    adrp    x0, fs_del_mark
    add     x0, x0, :lo12:fs_del_mark
    mov     x1, #FS_MAX_ENTRIES
    bl      fs_memzero
    adrp    x0, fs_del_mark
    add     x0, x0, :lo12:fs_del_mark
    sub     w1, w19, #1
    mov     w2, #1
    strb    w2, [x0, x1]
    mov     w20, #0                 // passes
dt_pass:
    cmp     w20, #FS_MAX_DEPTH
    b.ge    dt_collect
    mov     w21, #0                 // mudou
    adrp    x22, fs_table
    add     x22, x22, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w23, [x0]
    mov     w24, #0                 // slot
dt_scan:
    cbz     w23, dt_pass_end
    ldrb    w0, [x22]
    cbz     w0, dt_scan_next
    adrp    x0, fs_del_mark
    add     x0, x0, :lo12:fs_del_mark
    ldrb    w0, [x0, x24]
    cbnz    w0, dt_scan_next
    ldr     w0, [x22, #272]         // pai
    cbz     w0, dt_scan_next
    sub     w0, w0, #1
    adrp    x1, fs_del_mark
    add     x1, x1, :lo12:fs_del_mark
    ldrb    w0, [x1, x0]
    cbz     w0, dt_scan_next
    adrp    x0, fs_del_mark
    add     x0, x0, :lo12:fs_del_mark
    mov     w1, #1
    strb    w1, [x0, x24]
    mov     w21, #1
dt_scan_next:
    add     x22, x22, #FS_DIRENT_SIZE
    add     w24, w24, #1
    sub     w23, w23, #1
    b       dt_scan
dt_pass_end:
    cbz     w21, dt_collect
    add     w20, w20, #1
    b       dt_pass
dt_collect:
    // ids marcados (ordem de slot; apagar em lotes)
    mov     w20, #0                 // n ids
    mov     w24, #0
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w23, [x0]
1:  cmp     w24, w23
    b.ge    dt_batches
    adrp    x0, fs_del_mark
    add     x0, x0, :lo12:fs_del_mark
    ldrb    w0, [x0, x24]
    cbz     w0, 2f
    adrp    x0, fs_del_ids
    add     x0, x0, :lo12:fs_del_ids
    add     w1, w24, #1
    str     w1, [x0, w20, uxtw #2]
    add     w20, w20, #1
2:  add     w24, w24, #1
    b       1b
dt_batches:
    mov     w21, #0                 // indice no lote geral
dt_batch:
    cmp     w21, w20
    b.ge    dt_ok
    sub     w22, w20, w21
    cmp     w22, #48
    b.le    3f
    mov     w22, #48
3:  // guardar blocos de entrada do lote
    mov     w23, #0
dt_save:
    cmp     w23, w22
    b.ge    dt_txn
    add     w0, w21, w23
    adrp    x1, fs_del_ids
    add     x1, x1, :lo12:fs_del_ids
    ldr     w0, [x1, w0, uxtw #2]
    mov     w1, #512
    mul     w1, w23, w1
    adrp    x2, fs_del_blks
    add     x2, x2, :lo12:fs_del_blks
    add     x1, x2, w1, uxtw
    bl      fs_read_entry_blk
    cbnz    w0, dt_fail
    add     w23, w23, #1
    b       dt_save
dt_txn:
    bl      fs_txn_begin
    adrp    x0, fs_zero_blk
    add     x0, x0, :lo12:fs_zero_blk
    mov     x1, #512
    bl      fs_memzero
    mov     w23, #0
dt_zero:
    cmp     w23, w22
    b.ge    dt_delta
    add     w0, w21, w23
    adrp    x1, fs_del_ids
    add     x1, x1, :lo12:fs_del_ids
    ldr     w0, [x1, w0, uxtw #2]
    sub     w0, w0, #1
    adrp    x1, fs_table_lba
    add     x1, x1, :lo12:fs_table_lba
    ldr     x1, [x1]
    add     x0, x1, w0, uxtw
    adrp    x1, fs_zero_blk
    add     x1, x1, :lo12:fs_zero_blk
    bl      fs_txn_add
    cbnz    w0, dt_fail
    add     w23, w23, #1
    b       dt_zero
dt_delta:
    neg     w0, w22
    adrp    x1, fs_txn_delta
    add     x1, x1, :lo12:fs_txn_delta
    str     w0, [x1]
    // libertar extents/overflow de cada arquivo do lote
    mov     w23, #0
dt_free:
    cmp     w23, w22
    b.ge    dt_commit
    mov     w0, #512
    mul     w0, w23, w0
    adrp    x24, fs_del_blks
    add     x24, x24, :lo12:fs_del_blks
    add     x24, x24, w0, uxtw
    ldrb    w0, [x24, #268]
    cbnz    w0, dt_free_next        // pasta: sem extents
    mov     x0, x24
    adrp    x1, fs_ext_old
    add     x1, x1, :lo12:fs_ext_old
    adrp    x2, fs_ov_old
    add     x2, x2, :lo12:fs_ov_old
    bl      fs_collect_extents
    cbnz    w0, dt_free_next        // ultra-fragmentado: vaza
    adrp    x0, fs_ext_old
    add     x0, x0, :lo12:fs_ext_old
    adrp    x1, fs_coll_ext_n
    add     x1, x1, :lo12:fs_coll_ext_n
    ldr     w1, [x1]
    str     w1, [sp, #56]
    mov     w2, #0
    bl      fs_bmp_apply
    cbnz    w0, dt_fail
    adrp    x0, fs_ov_old
    add     x0, x0, :lo12:fs_ov_old
    adrp    x1, fs_coll_ov_n
    add     x1, x1, :lo12:fs_coll_ov_n
    ldr     w1, [x1]
    str     w1, [sp, #60]
    mov     w2, #0
    bl      fs_bmp_apply_ov
    cbnz    w0, dt_fail
    // livres += blocos libertados (apos commit seria tarde
    // para o lote seguinte? nao: so contagem em RAM; se o
    // commit falhar a cache invalida e reconta)
    adrp    x0, fs_ext_old
    add     x0, x0, :lo12:fs_ext_old
    ldr     w1, [sp, #56]
    bl      fs_extents_blocks
    ldr     w1, [sp, #60]
    add     x0, x0, x1
    adrp    x1, fs_free_blocks
    add     x1, x1, :lo12:fs_free_blocks
    ldr     x2, [x1]
    add     x2, x2, x0
    str     x2, [x1]
dt_free_next:
    add     w23, w23, #1
    b       dt_free
dt_commit:
    bl      fs_txn_commit
    cbnz    w0, dt_fail
    mov     w23, #0
4:  cmp     w23, w22
    b.ge    5f
    add     w0, w21, w23
    adrp    x1, fs_del_ids
    add     x1, x1, :lo12:fs_del_ids
    ldr     w0, [x1, w0, uxtw #2]
    bl      fs_cache_clear
    add     w23, w23, #1
    b       4b
5:  add     w21, w21, w22
    b       dt_batch
dt_ok:
    mov     w0, #0
    b       dt_ret
dt_notfound:
    mov     w0, #2
    bl      fs_fail
    b       dt_ret
dt_protected:
    mov     w0, #10
    bl      fs_fail
    b       dt_ret
dt_fail:
    mov     w0, #-1
dt_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ============================================================
// Lixeira (impl): fs_trash_impl x0=caminho -> w0=0/-1
// ============================================================
fs_trash_impl:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    bl      fs_resolve_impl
    cmp     w0, #0
    b.le    tr_fail
    mov     w20, w0
    mov     w0, w20
    bl      fs_protected_id
    cbnz    w0, tr_protected
    mov     w0, w20
    bl      fs_in_trash
    cbnz    w0, tr_protected       // ja esta na lixeira
    bl      fs_ensure_lixeira
    cmp     w0, #0
    b.lt    tr_fail
    mov     w21, w0                 // id lixeira
    sub     sp, sp, #1088           // nome[256] cand[256] caminho[576]
    mov     w0, w20
    bl      fs_entry_ptr
    mov     x1, x0
    mov     x0, sp
    mov     x2, #256
    bl      fs_memcpy               // nome (com NUL)
    mov     w22, #1                 // tentativa 1..9
tr_try:
    cmp     w22, #9
    b.gt    tr_exists
    // candidato = nome ou nome-N (truncar sem partir UTF-8)
    add     x0, sp, #256
    mov     x1, sp
    mov     x2, #256
    bl      fs_memcpy
    cmp     w22, #1
    b.eq    tr_check
    add     x0, sp, #256
    bl      fs_strlen
    cmp     w0, #253
    b.le    1f
    mov     w0, #253
    // recuar ate fronteira UTF-8 (byte nao 10xxxxxx)
2:  add     x1, sp, #256
    ldrb    w2, [x1, x0]
    and     w2, w2, #0xC0
    cmp     w2, #0x80
    b.ne    1f
    sub     w0, w0, #1
    b       2b
1:  add     x1, sp, #256
    mov     w2, #'-'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    add     w2, w22, #'0'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
tr_check:
    add     x0, sp, #256
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w21
    add     x1, sp, #256
    bl      fs_find_child
    cbz     x0, tr_move
    add     w22, w22, #1
    b       tr_try
tr_move:
    // caminho destino Sistema/Lixeira/<candidato>
    add     x0, sp, #512
    adrp    x1, str_fs_path_lixeira
    add     x1, x1, :lo12:str_fs_path_lixeira
    mov     x2, #16
    bl      fs_memcpy
    add     x0, sp, #512
    mov     w1, #'/'
    strb    w1, [x0, #15]
    add     x0, sp, #512+16
    add     x1, sp, #256
    mov     x2, #256
    bl      fs_memcpy
    mov     x0, x19
    add     x1, sp, #512
    bl      fs_move_impl
    add     sp, sp, #1088
    b       tr_ret
tr_exists:
    add     sp, sp, #1088
    mov     w0, #3
    bl      fs_fail
    b       tr_ret
tr_protected:
    mov     w0, #10
    bl      fs_fail
    b       tr_ret
tr_fail:
    mov     w0, #-1
tr_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ============================================================
// Copia em streaming (impl): fs_copy_impl x0=origem x1=destino
// ============================================================
fs_copy_impl:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    sub     sp, sp, #320            // nome destino
    bl      fs_resolve_impl
    cmp     w0, #0
    b.le    cp_fail
    mov     w21, w0                 // id origem
    bl      fs_entry_ptr
    cbz     x0, cp_notfound
    ldr     w1, [x0, #268]
    cbnz    w1, cp_isdir
    ldr     x22, [x0, #256]         // tamanho
    ldrh    w0, [x0, #278]
    str     w0, [sp, #256]          // modo origem
    mov     x0, x20
    mov     x1, sp
    bl      fs_parse_parent
    cmp     w0, #0
    b.lt    cp_fail
    mov     w23, w0                 // pai destino
    mov     x0, sp
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w23
    mov     x1, sp
    bl      fs_find_child
    cbnz     x0, cp_exists
    bl      fs_free_slot
    cmp     w0, #0
    b.lt    cp_fail
    mov     w24, w0                 // id destino
    // extents origem
    mov     w0, w21
    adrp    x1, fs_entry_blk
    add     x1, x1, :lo12:fs_entry_blk
    bl      fs_read_entry_blk
    cbnz    w0, cp_fail
    adrp    x0, fs_entry_blk
    add     x0, x0, :lo12:fs_entry_blk
    adrp    x1, fs_ext_old
    add     x1, x1, :lo12:fs_ext_old
    adrp    x2, fs_ov_old
    add     x2, x2, :lo12:fs_ov_old
    bl      fs_collect_extents
    cbnz    w0, cp_fail
    adrp    x0, fs_coll_ext_n
    add     x0, x0, :lo12:fs_coll_ext_n
    ldr     w0, [x0]
    str     w0, [sp, #260]
    // planear destino (dados + overflow estimado)
    add     x0, x22, #511
    lsr     x0, x0, #9
    str     w0, [sp, #264]          // n_dados (cabe u32: area)
    mov     w1, #0
    cmp     x0, #16
    b.le    1f
    mov     x1, x0
    cmp     x1, #FS_EXT_MAX
    b.le    2f
    mov     x1, #FS_EXT_MAX
2:  sub     x1, x1, #16
    add     x1, x1, #62
    mov     x2, #63
    udiv    x1, x1, x2
1:  str     w1, [sp, #268]
    add     w0, w0, w1
    str     wzr, [sp, #272]
cp_alloc:
    bl      fs_alloc_plan
    cbz     w0, cp_split
    ldr     w0, [sp, #268]
    cbz     w0, cp_fail
    ldr     w0, [sp, #272]
    cbnz    w0, cp_fail
    mov     w0, #1
    str     w0, [sp, #272]
    str     wzr, [sp, #268]
    ldr     w0, [sp, #264]
    b       cp_alloc
cp_split:
    ldr     w0, [sp, #264]
    cbz     w0, cp_no_data
    adrp    x1, fs_ext_new_n
    add     x1, x1, :lo12:fs_ext_new_n
    ldr     w1, [x1]
    mov     w2, #0
    mov     w3, #0
3:  cmp     w2, w1
    b.ge    4f
    adrp    x4, fs_ext_new
    add     x4, x4, :lo12:fs_ext_new
    add     x4, x4, w2, uxtw #3
    ldr     w5, [x4, #4]
    add     w3, w3, w5
    cmp     w3, w0
    b.lt    5f
    sub     w6, w3, w0
    sub     w5, w5, w6
    str     w5, [x4, #4]
    ldr     w7, [x4]
    add     w7, w7, w5
    str     w7, [sp, #276]
    str     w6, [sp, #280]
    add     w2, w2, #1
    adrp    x4, fs_ext_new_n
    add     x4, x4, :lo12:fs_ext_new_n
    str     w2, [x4]
    b       cp_ov_need
5:  add     w2, w2, #1
    b       3b
4:  str     wzr, [sp, #280]
cp_ov_need:
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    ldr     w0, [x0]
    cmp     w0, #16
    b.le    cp_ov_none
    sub     w0, w0, #16
    add     w0, w0, #62
    mov     w1, #63
    udiv    w0, w0, w1
    ldr     w1, [sp, #280]
    cmp     w0, w1
    b.gt    cp_full
    str     w0, [sp, #284]
    mov     w2, #0
6:  cmp     w2, w0
    b.ge    cp_stream
    ldr     w3, [sp, #276]
    add     w3, w3, w2
    adrp    x4, fs_ov_new
    add     x4, x4, :lo12:fs_ov_new
    str     w3, [x4, w2, uxtw #2]
    add     w2, w2, #1
    b       6b
cp_ov_none:
    str     wzr, [sp, #284]
    b       cp_stream
cp_no_data:
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    str     wzr, [x0]
    str     wzr, [sp, #284]
cp_stream:
    ldr     w0, [sp, #284]
    adrp    x1, fs_ov_new_n
    add     x1, x1, :lo12:fs_ov_new_n
    str     w0, [x1]
    cbz     w0, 7f
    adrp    x0, fs_ov_new
    add     x0, x0, :lo12:fs_ov_new
    ldr     w0, [x0]
    adrp    x1, fs_new_overflow
    add     x1, x1, :lo12:fs_new_overflow
    str     w0, [x1]
    b       8f
7:  adrp    x0, fs_new_overflow
    add     x0, x0, :lo12:fs_new_overflow
    str     wzr, [x0]
8:  // streaming bloco a bloco origem -> destino + CRC
    movz    w25, #65535        // crc corrente
    movk    w25, #65535, lsl #16
    mov     x26, #0                 // bytes copiados
    str     wzr, [sp, #288]         // i extent origem
    str     wzr, [sp, #292]         // bloco no extent origem
    str     wzr, [sp, #296]         // i extent destino
    str     wzr, [sp, #300]         // bloco no extent destino
cp_block:
    cmp     x26, x22
    b.ge    cp_pad
    // bloco origem
    ldr     w0, [sp, #288]
    ldr     w1, [sp, #260]
    cmp     w0, w1
    b.ge    cp_pad
    adrp    x0, fs_ext_old
    add     x0, x0, :lo12:fs_ext_old
    ldr     w1, [sp, #288]
    add     x0, x0, w1, uxtw #3
    ldr     w1, [x0]
    ldr     w2, [sp, #292]
    add     w0, w1, w2
    mov     w1, #1
    adrp    x2, fs_scratch
    add     x2, x2, :lo12:fs_scratch
    bl      fs_blk_read
    cbnz    w0, cp_fail
    // bytes validos neste bloco
    sub     x0, x22, x26
    cmp     x0, #512
    b.le    9f
    mov     x0, #512
9:  str     w0, [sp, #304]
    mov     w0, w25
    adrp    x1, fs_scratch
    add     x1, x1, :lo12:fs_scratch
    ldr     w2, [sp, #304]
    bl      fs4_crc32_update
    mov     w25, w0
    ldr     w0, [sp, #304]
    cmp     w0, #512
    b.ge    10f
    adrp    x0, fs_scratch
    add     x0, x0, :lo12:fs_scratch
    ldr     w1, [sp, #304]
    add     x0, x0, w1, uxtw
    mov     w1, #512
    ldr     w2, [sp, #304]
    sub     x1, x1, x2
    bl      fs_memzero
10: adrp    x0, fs_ext_new
    add     x0, x0, :lo12:fs_ext_new
    ldr     w1, [sp, #296]
    add     x0, x0, w1, uxtw #3
    ldr     w1, [x0]
    ldr     w2, [sp, #300]
    add     w0, w1, w2
    mov     w1, #1
    adrp    x2, fs_scratch
    add     x2, x2, :lo12:fs_scratch
    bl      fs_blk_write
    cbnz    w0, cp_fail
    ldr     w0, [sp, #304]
    add     x26, x26, x0
    // avancar origem
    ldr     w0, [sp, #292]
    add     w0, w0, #1
    str     w0, [sp, #292]
    adrp    x0, fs_ext_old
    add     x0, x0, :lo12:fs_ext_old
    ldr     w1, [sp, #288]
    add     x0, x0, w1, uxtw #3
    ldr     w0, [x0, #4]
    ldr     w1, [sp, #292]
    cmp     w1, w0
    b.lt    11f
    ldr     w0, [sp, #288]
    add     w0, w0, #1
    str     w0, [sp, #288]
    str     wzr, [sp, #292]
11: ldr     w0, [sp, #300]
    add     w0, w0, #1
    str     w0, [sp, #300]
    adrp    x0, fs_ext_new
    add     x0, x0, :lo12:fs_ext_new
    ldr     w1, [sp, #296]
    add     x0, x0, w1, uxtw #3
    ldr     w0, [x0, #4]
    ldr     w1, [sp, #300]
    cmp     w1, w0
    b.lt    cp_block
    ldr     w0, [sp, #296]
    add     w0, w0, #1
    str     w0, [sp, #296]
    str     wzr, [sp, #300]
    b       cp_block
cp_pad:
    mvn     w25, w25
    adrp    x0, fs_new_crc
    add     x0, x0, :lo12:fs_new_crc
    str     w25, [x0]
    // overflow destino (como na escrita)
    ldr     w0, [sp, #284]
    cbz     w0, cp_txn
    mov     w25, #0
    adrp    x0, fs_ext_new_n
    add     x0, x0, :lo12:fs_ext_new_n
    ldr     w26, [x0]
    sub     w26, w26, #16
cp_ov_write:
    ldr     w0, [sp, #284]
    cmp     w25, w0
    b.ge    cp_txn
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    mov     x1, #512
    bl      fs_memzero
    mov     w0, w25
    mov     w1, #63
    mul     w0, w0, w1
    sub     w1, w26, w0
    cmp     w1, #63
    b.le    12f
    mov     w1, #63
12: str     w1, [sp, #304]
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    str     w1, [x0, #4]
    add     w0, w25, #1
    ldr     w1, [sp, #284]
    cmp     w0, w1
    b.ge    13f
    adrp    x1, fs_ov_new
    add     x1, x1, :lo12:fs_ov_new
    ldr     w0, [x1, w0, uxtw #2]
    adrp    x1, fs_ov_blk
    add     x1, x1, :lo12:fs_ov_blk
    str     w0, [x1]
13: mov     w0, w25
    mov     w1, #63
    mul     w0, w0, w1
    add     w0, w0, #16
    adrp    x1, fs_ext_new
    add     x1, x1, :lo12:fs_ext_new
    add     x1, x1, w0, uxtw #3
    adrp    x0, fs_ov_blk
    add     x0, x0, :lo12:fs_ov_blk
    add     x0, x0, #8
    ldr     w2, [sp, #304]
    lsl     x2, x2, #3
    bl      fs_memcpy
    adrp    x0, fs_ov_new
    add     x0, x0, :lo12:fs_ov_new
    ldr     w0, [x0, w25, uxtw #2]
    mov     w1, #1
    adrp    x2, fs_ov_blk
    add     x2, x2, :lo12:fs_ov_blk
    bl      fs_blk_write
    cbnz    w0, cp_fail
    add     w25, w25, #1
    b       cp_ov_write
cp_txn:
    bl      sd_flush
    cbnz    w0, cp_io
    mov     x0, x20
    mov     x1, sp
    mov     w2, #0
    bl      fs_owner_mode
    str     w0, [sp, #308]          // dono
    str     w2, [sp, #312]          // flags
    bl      fs_txn_begin
    adrp    x0, fs_ext_new
    add     x0, x0, :lo12:fs_ext_new
    adrp    x1, fs_ext_new_n
    add     x1, x1, :lo12:fs_ext_new_n
    ldr     w1, [x1]
    mov     w2, #1
    bl      fs_bmp_apply
    cbnz    w0, cp_fail
    adrp    x0, fs_ov_new
    add     x0, x0, :lo12:fs_ov_new
    adrp    x1, fs_ov_new_n
    add     x1, x1, :lo12:fs_ov_new_n
    ldr     w1, [x1]
    mov     w2, #1
    bl      fs_bmp_apply_ov
    cbnz    w0, cp_fail
    mov     x0, sp
    mov     w1, w23
    mov     w2, #0
    ldr     w3, [sp, #312]
    ldr     w4, [sp, #308]
    ldr     w5, [sp, #256]          // modo origem
    mov     x6, x22
    bl      fs_build_entry_blk
    adrp    x0, fs_table_lba
    add     x0, x0, :lo12:fs_table_lba
    ldr     x0, [x0]
    sub     w1, w24, #1
    add     x0, x0, w1, uxtw
    adrp    x1, fs_new_entry_blk
    add     x1, x1, :lo12:fs_new_entry_blk
    bl      fs_txn_add
    cbnz    w0, cp_fail
    adrp    x0, fs_txn_delta
    add     x0, x0, :lo12:fs_txn_delta
    mov     w1, #1
    str     w1, [x0]
    bl      fs_txn_commit
    cbnz    w0, cp_fail
    adrp    x0, fs_ext_new
    add     x0, x0, :lo12:fs_ext_new
    adrp    x1, fs_ext_new_n
    add     x1, x1, :lo12:fs_ext_new_n
    ldr     w1, [x1]
    bl      fs_extents_blocks
    adrp    x1, fs_ov_new_n
    add     x1, x1, :lo12:fs_ov_new_n
    ldr     w1, [x1]
    add     x0, x0, x1
    adrp    x1, fs_free_blocks
    add     x1, x1, :lo12:fs_free_blocks
    ldr     x2, [x1]
    sub     x2, x2, x0
    str     x2, [x1]
    mov     w0, w24
    mov     x1, sp
    mov     w2, w23
    mov     w3, #0
    ldr     w4, [sp, #312]
    ldr     w5, [sp, #308]
    ldr     w6, [sp, #256]
    mov     x7, x22
    bl      fs_cache_set
    mov     w0, #0
    b       cp_ret
cp_notfound:
    mov     w0, #2
    bl      fs_fail
    b       cp_ret
cp_isdir:
    mov     w0, #7
    bl      fs_fail
    b       cp_ret
cp_exists:
    mov     w0, #3
    bl      fs_fail
    b       cp_ret
cp_full:
    mov     w0, #6
    bl      fs_fail
    b       cp_ret
cp_io:
    mov     w0, #1
    bl      fs_fail
    b       cp_ret
cp_fail:
    mov     w0, #-1
cp_ret:
    add     sp, sp, #320
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// ============================================================
// Dirent, permissoes por id, wrappers publicos
// ============================================================
// fs_fill_dirent: w0=id x1=out288 -> w0=0/-1
fs_fill_dirent:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x1
    cbz     w0, fd_root
    bl      fs_entry_ptr
    cbz     x0, fd_fail
    mov     x1, x0
    mov     x0, x19
    mov     x2, #FS_DIRENT_SIZE
    bl      fs_memcpy
    mov     w0, #0
    b       fd_ret
fd_root:
    mov     x0, x19
    mov     x1, #FS_DIRENT_SIZE
    bl      fs_memzero
    mov     w0, #'/'
    strb    w0, [x19]
    mov     w0, #1
    str     w0, [x19, #268]
    mov     w0, #-1
    str     w0, [x19, #272]
    mov     w0, #((7<<6)|5)
    strh    w0, [x19, #278]
    mov     w0, #1
    str     w0, [x19, #280]
    mov     w0, #0
    b       fd_ret
fd_fail:
    mov     w0, #2
    bl      fs_fail
fd_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fs_perm_id: w0=id w1=escrita(0/1) -> w0=1 permitido/0 nao.
// Constroi caminho com os 3 primeiros componentes (chega para
// as regras: Sistema/..., Usuário/<login>/...) e pergunta a
// users_perm_path. Raiz: permitido ler.
fs_perm_id:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    cbz     w19, pi_root
    // recolher ancestrais (max 32) e usar os 3 primeiros
    // a partir da raiz para as regras de caminho
    sub     sp, sp, #160
    mov     w21, #0
    mov     w22, w19
1:  cbz     w22, 2f
    cmp     w21, #32
    b.ge    2f
    str     w22, [sp, w21, uxtw #2]
    add     w21, w21, #1
    mov     w0, w22
    bl      fs_entry_ptr
    cbz     x0, pi_bad_stack
    ldr     w22, [x0, #272]
    b       1b
2:  // escrever componentes da raiz (indice alto) ate 3
    adrp    x19, fs_perm_buf
    add     x19, x19, :lo12:fs_perm_buf
    mov     w20, w20                // escrita mantem
    str     w20, [sp, #140]
    mov     x22, #0                 // pos no buf
    mov     w20, #0                 // escritos
pi_comp:
    cmp     w20, #3
    b.ge    pi_done_build
    sub     w0, w21, w20
    sub     w0, w0, #1
    cmp     w0, #0
    b.lt    pi_done_build
    ldr     w0, [sp, w0, uxtw #2]
    bl      fs_entry_ptr
    cbz     x0, pi_bad_stack
    cbz     w20, 3f
    mov     w1, #'/'
    strb    w1, [x19, x22]
    add     x22, x22, #1
3:  mov     w1, #0
4:  ldrb    w2, [x0, x1]
    cbz     w2, 5f
    cmp     x22, #1000
    b.ge    5f
    strb    w2, [x19, x22]
    add     x22, x22, #1
    add     w1, w1, #1
    b       4b
5:  add     w20, w20, #1
    b       pi_comp
pi_done_build:
    strb    wzr, [x19, x22]
    ldr     w1, [sp, #140]
    add     sp, sp, #160
    mov     x0, x19
    bl      users_perm_path
    b       pi_ret
pi_bad_stack:
    add     sp, sp, #160
    mov     w0, #0
    b       pi_ret
pi_root:
    cbz     w20, pi_yes
    adrp    x0, str_fs_root
    add     x0, x0, :lo12:str_fs_root
    mov     w1, w20
    bl      users_perm_path
    b       pi_ret
pi_yes:
    mov     w0, #1
pi_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// --- wrappers (montam + permissoes/imutaveis) ---
fs_resolve_path:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_resolve_impl
    b       2f
1:  mov     w0, #1
    bl      fs_fail
2:  ldp     x19, x30, [sp], #16
    ret

fs_stat_id:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    bl      fs_mount
    cbnz    w0, 1f
    mov     w0, w19
    mov     x1, x20
    bl      fs_fill_dirent
    b       2f
1:  mov     w0, #1
    bl      fs_fail
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_stat_path:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    4f
    mov     x1, x20
    bl      fs_fill_dirent
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #2
    bl      fs_fail
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fs_list_dir: w0=pai x1=out w2=max -> w0=n escritos
// (max=0: so conta visiveis)
fs_list_dir:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    bl      fs_mount
    cbnz    w0, fld_fail
    mov     w22, #0                 // escritos/contados
    adrp    x23, fs_table
    add     x23, x23, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w24, [x0]
fld_loop:
    cbz     w24, fld_done
    ldrb    w0, [x23]
    cbz     w0, fld_next
    ldr     w0, [x23, #272]
    cmp     w0, w19
    b.ne    fld_next
    ldr     w0, [x23, #264]
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, fld_next
    cbz     w21, fld_count
    cmp     w22, w21
    b.ge    fld_done
    mov     w0, #FS_DIRENT_SIZE
    mul     w0, w22, w0
    add     x0, x20, w0, uxtw
    mov     x1, x23
    mov     x2, #FS_DIRENT_SIZE
    bl      fs_memcpy
fld_count:
    add     w22, w22, #1
fld_next:
    add     x23, x23, #FS_DIRENT_SIZE
    sub     w24, w24, #1
    b       fld_loop
fld_done:
    mov     w0, w22
    b       fld_ret
fld_fail:
    mov     w0, #1
    bl      fs_fail
fld_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

fs_list_path:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    4f
    mov     x1, x20
    mov     w2, w21
    bl      fs_list_dir
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #2
    bl      fs_fail
4:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_mkdir:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x19
    bl      fs_mkdir_impl
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldp     x19, x30, [sp], #16
    ret

fs_mkdir_id:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    bl      fs_mount
    cbnz    w0, 2f
    mov     w0, w19
    mov     w1, #1
    bl      fs_perm_id
    cbz     w0, 3f
    mov     w0, w19
    mov     x1, x20
    bl      fs_mkdir_id_impl
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_create_file:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.ge    5f
    mov     x0, x19
    adrp    x1, fs_scratch
    add     x1, x1, :lo12:fs_scratch
    mov     w2, #0
    bl      fs_write_impl
    cbnz    w0, 4f
    mov     x0, x19
    bl      fs_resolve_impl
    b       4f
5:  mov     w0, #3
    bl      fs_fail
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldp     x19, x30, [sp], #16
    ret

fs_read_path:
    mov     w3, #0
    mov     w4, #0
    b       fs_read_wrap
fs_read_at:
    mov     w4, #0
    b       fs_read_wrap
fs_read_file:                       // legado c/ fallback base
    mov     w3, #0
    mov     w4, #1
    b       fs_read_wrap
fs_read_wrap:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    str     w3, [sp, #40]
    str     w4, [sp, #44]
    bl      fs_mount
    cbnz    w0, 2f
    ldr     w0, [sp, #44]
    cbnz    w0, 1f                  // fallback filtra por id
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
1:  mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    ldr     w3, [sp, #40]
    ldr     w4, [sp, #44]
    bl      fs_read_impl
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #2
    bl      fs_fail
4:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

fs_write_path:
    b       fs_write_wrap
fs_write_file:
    b       fs_write_wrap
fs_write_wrap:                      // -> w0=0 ok, 1 falha
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      fs_write_impl
    cbz     w0, 4f
    mov     w0, #1
    b       4f
3:  mov     w0, #10
    bl      fs_fail
    mov     w0, #1
    b       4f
2:  mov     w0, #1
    adrp    x1, fs_last_error
    add     x1, x1, :lo12:fs_last_error
    str     w0, [x1]
4:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_move:
    b       fs_move_wrap
fs_rename_path:
    b       fs_move_wrap
fs_move_wrap:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x20
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x20
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x19
    mov     x1, x20
    bl      fs_move_impl
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// legado: destino ".lixo/<nome>" vai para Sistema/Lixeira
fs_rename_file:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    // prefixo ".lixo/"?
    adrp    x0, str_fs_lixo_slash
    add     x0, x0, :lo12:str_fs_lixo_slash
    mov     w1, #0
1:  cmp     w1, #6
    b.ge    2f
    ldrb    w2, [x0, x1]
    ldrb    w3, [x20, x1]
    cmp     w2, w3
    b.ne    3f
    add     w1, w1, #1
    b       1b
2:  bl      fs_mount
    cbnz    w0, 4f
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 5f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 5f
    bl      fs_ensure_lixeira
    cmp     w0, #0
    b.lt    6f
    sub     sp, sp, #576
    mov     x0, sp
    adrp    x1, str_fs_path_lixeira
    add     x1, x1, :lo12:str_fs_path_lixeira
    mov     x2, #15
    bl      fs_memcpy
    mov     w0, #'/'
    strb    w0, [sp, #15]
    add     x0, sp, #16
    add     x1, x20, #6
    mov     x2, #256
    bl      fs_memcpy
    mov     x0, x19
    mov     x1, sp
    bl      fs_move_impl
    add     sp, sp, #576
    b       7f
3:  mov     x0, x19
    mov     x1, x20
    bl      fs_move_wrap
    b       7f
4:  mov     w0, #1
    bl      fs_fail
    b       7f
5:  mov     w0, #10
    bl      fs_fail
    b       7f
6:  mov     w0, #-1
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_delete_tree:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.le    4f
    bl      fs_delete_tree_id_impl
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldp     x19, x30, [sp], #16
    ret

fs_delete_file:
    b       fs_delete_tree

fs_delete_tree_id:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      fs_mount
    cbnz    w0, 2f
    mov     w0, w19
    mov     w1, #1
    bl      fs_perm_id
    cbz     w0, 3f
    sub     sp, sp, #1024
    mov     w0, w19
    mov     x1, sp
    mov     w2, #1024
    bl      fs_path_of_impl
    cmp     w0, #0
    b.lt    5f
    mov     x0, sp
    bl      fs_immutable_path
    cbnz    w0, 6f
    add     sp, sp, #1024
    mov     w0, w19
    bl      fs_delete_tree_id_impl
    b       4f
6:  add     sp, sp, #1024
    b       3f
5:  add     sp, sp, #1024
    mov     w0, #-1
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldp     x19, x30, [sp], #16
    ret

fs_trash_path:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x19
    bl      fs_trash_impl
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldp     x19, x30, [sp], #16
    ret

fs_copy_path:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x20
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x20
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x19
    mov     x1, x20
    bl      fs_copy_impl
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #10
    bl      fs_fail
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// Espaco, caminho de id, estatisticas
// ============================================================
fs_space_info:                      // x0=out64 -> w0=0/-1
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, 2f
    mov     x0, x19
    mov     x1, #64
    bl      fs_memzero
    adrp    x0, fs_total_blocks
    add     x0, x0, :lo12:fs_total_blocks
    ldr     x0, [x0]
    str     x0, [x19, #48]
    lsl     x0, x0, #9
    str     x0, [x19]               // total_bytes
    adrp    x0, fs_free_blocks
    add     x0, x0, :lo12:fs_free_blocks
    ldr     x0, [x0]
    str     x0, [x19, #40]
    lsl     x1, x0, #9
    str     x1, [x19, #16]          // livre_bytes
    ldr     x0, [x19]
    sub     x0, x0, x1
    str     x0, [x19, #8]           // usado_bytes
    adrp    x0, fs_file_count
    add     x0, x0, :lo12:fs_file_count
    ldr     w0, [x0]
    str     w0, [x19, #24]
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w0, [x0]
    str     w0, [x19, #28]
    mov     w0, #4
    str     w0, [x19, #32]
    mov     w0, #512
    str     w0, [x19, #36]
    mov     w0, #0
    b       3f
2:  mov     w0, #1
    bl      fs_fail
3:  ldp     x19, x30, [sp], #16
    ret

// fs_path_of_impl: w0=id x1=buf w2=max -> w0=bytes/-1
fs_path_of_impl:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    cbz     w19, po_root
    sub     sp, sp, #160
    mov     w22, #0
    mov     w0, w19
1:  cbz     w0, 2f
    cmp     w22, #32
    b.ge    po_fail_stack
    str     w0, [sp, w22, uxtw #2]
    add     w22, w22, #1
    bl      fs_entry_ptr
    cbz     x0, po_fail_stack
    ldr     w0, [x0, #272]
    b       1b
2:  mov     w0, #'/'
    strb    w0, [x20]
    mov     x19, #1                 // pos (barra inicial)
po_comp:
    cbz     w22, po_done_stack
    sub     w22, w22, #1
    ldr     w0, [sp, w22, uxtw #2]
    bl      fs_entry_ptr
    cbz     x0, po_fail_stack
    cmp     x19, #1
    b.le    3f
    cmp     x19, x21
    b.ge    po_fail_stack
    mov     w1, #'/'
    strb    w1, [x20, x19]
    add     x19, x19, #1
3:  mov     w1, #0
4:  ldrb    w2, [x0, x1]
    cbz     w2, po_comp
    cmp     x19, x21
    b.ge    po_fail_stack
    strb    w2, [x20, x19]
    add     x19, x19, #1
    add     w1, w1, #1
    b       4b
po_done_stack:
    add     sp, sp, #160
    cmp     x19, x21
    b.ge    po_fail
    strb    wzr, [x20, x19]
    mov     w0, w19
    b       po_ret
po_fail_stack:
    add     sp, sp, #160
po_fail:
    mov     w0, #4
    bl      fs_fail
    b       po_ret
po_root:
    cmp     w21, #2
    b.lt    po_fail
    mov     w0, #'/'
    strb    w0, [x20]
    strb    wzr, [x20, #1]
    mov     w0, #1
po_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

fs_path_of:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    bl      fs_mount
    cbnz    w0, 1f
    mov     w0, w19
    mov     x1, x20
    mov     w2, w21
    bl      fs_path_of_impl
    b       2f
1:  mov     w0, #1
    bl      fs_fail
2:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_parent_of:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      fs_mount
    cbnz    w0, 2f
    cbz     w19, 3f
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 3f
    ldr     w0, [x0, #272]
    b       4f
2:  mov     w0, #1
    bl      fs_fail
    b       4f
3:  mov     w0, #-1
4:  ldp     x19, x30, [sp], #16
    ret

// fs_stats: x0=out56 (ver cabecalho)
fs_stats:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, st_fail
    mov     x0, x19
    mov     x1, #56
    bl      fs_memzero
    adrp    x20, fs_table
    add     x20, x20, :lo12:fs_table
    adrp    x0, fs_slots
    add     x0, x0, :lo12:fs_slots
    ldr     w21, [x0]
st_loop:
    cbz     w21, st_done
    ldrb    w0, [x20]
    cbz     w0, st_next
    ldr     w0, [x20, #268]
    cbnz    w0, st_dir
    ldr     w0, [x19]
    add     w0, w0, #1
    str     w0, [x19]
    ldr     x0, [x20, #256]
    ldr     x1, [x19, #8]
    add     x1, x1, x0
    str     x1, [x19, #8]
    // categoria por extensao (minusculas)
    mov     x0, x20
    bl      fs_ext_category
    cbz     w0, st_next
    ldr     x1, [x20, #256]
    ldr     x2, [x19, w0, uxtw]
    add     x2, x2, x1
    str     x2, [x19, w0, uxtw]
    b       st_next
st_dir:
    ldr     w0, [x19, #4]
    add     w0, w0, #1
    str     w0, [x19, #4]
st_next:
    add     x20, x20, #FS_DIRENT_SIZE
    sub     w21, w21, #1
    b       st_loop
st_done:
    mov     w0, #0
    b       st_ret
st_fail:
    mov     w0, #1
    bl      fs_fail
st_ret:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_ext_category: x0=nome -> w0=offset em fs_stats ou 0
fs_ext_category:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      fs_strlen
    mov     w20, w0
    // achar ultimo '.'
    mov     w1, #-1
    mov     w2, #0
1:  cmp     w2, w20
    b.ge    2f
    ldrb    w3, [x19, x2]
    cmp     w3, #'.'
    b.ne    3f
    mov     w1, w2
3:  add     w2, w2, #1
    b       1b
2:  cmp     w1, #0
    b.lt    ec_none
    add     x19, x19, w1, uxtw      // ".ext"
    adrp    x20, fs_ext_table
    add     x20, x20, :lo12:fs_ext_table
ec_loop:
    ldr     x0, [x20]
    cbz     x0, ec_none
    mov     x1, x19
    // comparar sem caixa
    mov     w2, #0
4:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w4, #'A'
    b.lt    5f
    cmp     w4, #'Z'
    b.gt    5f
    add     w4, w4, #32
5:  cmp     w3, w4
    b.ne    6f
    cbz     w3, 7f
    add     w2, w2, #1
    b       4b
7:  ldr     w0, [x20, #8]
    b       ec_ret
6:  add     x20, x20, #16
    b       ec_loop
ec_none:
    mov     w0, #0
ec_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
str_ext_pia: .asciz ".pia"
str_ext_png: .asciz ".png"
str_ext_jpg: .asciz ".jpg"
str_ext_jpeg: .asciz ".jpeg"
str_ext_bmp: .asciz ".bmp"
str_ext_gif: .asciz ".gif"
str_ext_svg: .asciz ".svg"
str_ext_wav: .asciz ".wav"
str_ext_mp3: .asciz ".mp3"
str_ext_flac: .asciz ".flac"
str_ext_aac: .asciz ".aac"
str_ext_m4a: .asciz ".m4a"
str_ext_ogg: .asciz ".ogg"
str_ext_mid: .asciz ".mid"
str_ext_midi: .asciz ".midi"
str_ext_avi: .asciz ".avi"
str_ext_mp4: .asciz ".mp4"
str_ext_mkv: .asciz ".mkv"
str_ext_mov: .asciz ".mov"
str_ext_txt: .asciz ".txt"
str_ext_md: .asciz ".md"
str_ext_csv: .asciz ".csv"
str_ext_prs: .asciz ".prs"
str_ext_doc: .asciz ".doc"
str_ext_rtf: .asciz ".rtf"
.align 3
fs_ext_table:
    .quad str_ext_pia;  .word 16, 0
    .quad str_ext_png;  .word 24, 0
    .quad str_ext_jpg;  .word 24, 0
    .quad str_ext_jpeg; .word 24, 0
    .quad str_ext_bmp;  .word 24, 0
    .quad str_ext_gif;  .word 24, 0
    .quad str_ext_svg;  .word 24, 0
    .quad str_ext_wav;  .word 32, 0
    .quad str_ext_mp3;  .word 32, 0
    .quad str_ext_flac; .word 32, 0
    .quad str_ext_aac;  .word 32, 0
    .quad str_ext_m4a;  .word 32, 0
    .quad str_ext_ogg;  .word 32, 0
    .quad str_ext_mid;  .word 32, 0
    .quad str_ext_midi; .word 32, 0
    .quad str_ext_avi;  .word 40, 0
    .quad str_ext_mp4;  .word 40, 0
    .quad str_ext_mkv;  .word 40, 0
    .quad str_ext_mov;  .word 40, 0
    .quad str_ext_txt;  .word 48, 0
    .quad str_ext_md;   .word 48, 0
    .quad str_ext_csv;  .word 48, 0
    .quad str_ext_prs;  .word 48, 0
    .quad str_ext_doc;  .word 48, 0
    .quad str_ext_rtf;  .word 48, 0
    .quad 0;            .word 0, 0
.section .text,"ax",@progbits

// ============================================================
// Comandos da shell: write / rm / sdtest
// ============================================================
cmd_write:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    bl      fs_mount
    cbnz    w0, wr_err
    adrp    x19, line_buffer
    add     x19, x19, :lo12:line_buffer
    add     x19, x19, #6            // depois de "write "
    sub     sp, sp, #320
    mov     w0, #0
1:  ldrb    w1, [x19, x0]
    cbz     w1, wr_usage_stack
    cmp     w1, #' '
    b.eq    2f
    cmp     w0, #255
    b.ge    wr_usage_stack
    strb    w1, [sp, x0]
    add     w0, w0, #1
    b       1b
2:  strb    wzr, [sp, x0]
    add     x20, x19, x0
    add     x20, x20, #1            // texto
    mov     x0, x20
    bl      fs_strlen
    mov     w2, w0
    mov     x0, sp
    mov     x1, x20
    bl      fs_write_wrap
    add     sp, sp, #320
    cbnz    w0, wr_fail
    adrp    x0, msg_fs_written
    add     x0, x0, :lo12:msg_fs_written
    bl      print_string
    mov     w0, #0
    b       wr_ret
wr_usage_stack:
    add     sp, sp, #320
    adrp    x0, msg_fs_write_usage
    add     x0, x0, :lo12:msg_fs_write_usage
    bl      print_string
    mov     w0, #0
    b       wr_ret
wr_fail:
    adrp    x0, msg_fs_write_fail
    add     x0, x0, :lo12:msg_fs_write_fail
    bl      print_string
    mov     w0, #0
    b       wr_ret
wr_err:
    bl      fs_report_error
wr_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

cmd_rm:
    stp     x19, x30, [sp, #-16]!
    bl      fs_mount
    cbnz    w0, rm_err
    adrp    x19, line_buffer
    add     x19, x19, :lo12:line_buffer
    add     x19, x19, #3            // depois de "rm "
    mov     x0, x19
    bl      fs_trash_path
    cbnz    w0, rm_fail
    adrp    x0, msg_fs_trashed
    add     x0, x0, :lo12:msg_fs_trashed
    bl      print_string
    mov     w0, #0
    b       rm_ret
rm_fail:
    adrp    x0, msg_fs_notfound
    add     x0, x0, :lo12:msg_fs_notfound
    bl      print_string
    mov     w0, #0
    b       rm_ret
rm_err:
    bl      fs_report_error
rm_ret:
    ldp     x19, x30, [sp], #16
    ret

// cmd_sdtest: escreve/le bloco 70000 SO se fora da area gerida
cmd_sdtest:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    bl      fs_mount
    cbnz    w0, sd_err
    adrp    x0, fs_total_blocks
    add     x0, x0, :lo12:fs_total_blocks
    ldr     x0, [x0]
    mov     x1, #0x1170
    movk    x1, #1, lsl #16
    cmp     x0, x1
    b.hi    sd_refuse
    adrp    x0, part2_sectors
    add     x0, x0, :lo12:part2_sectors
    ldr     w0, [x0]
    mov     w1, #0x1171
    movk    w1, #1, lsl #16
    cmp     w0, w1
    b.lo    sd_refuse
    adrp    x0, fs_scratch
    add     x0, x0, :lo12:fs_scratch
    mov     w1, #0xA5
    mov     x2, #512
    bl      fs_memset
    mov     x0, #0x1170
    movk    x0, #1, lsl #16         // 70000
    mov     w1, #1
    adrp    x2, fs_scratch
    add     x2, x2, :lo12:fs_scratch
    bl      fs_blk_write
    cbnz    w0, sd_fail
    adrp    x0, fs_scratch
    add     x0, x0, :lo12:fs_scratch
    mov     x1, #512
    bl      fs_memzero
    mov     x0, #0x1170
    movk    x0, #1, lsl #16         // 70000
    mov     w1, #1
    adrp    x2, fs_scratch
    add     x2, x2, :lo12:fs_scratch
    bl      fs_blk_read
    cbnz    w0, sd_fail
    adrp    x0, fs_scratch
    add     x0, x0, :lo12:fs_scratch
    ldrb    w0, [x0]
    cmp     w0, #0xA5
    b.ne    sd_fail
    adrp    x0, msg_fs_sd_ok
    add     x0, x0, :lo12:msg_fs_sd_ok
    bl      print_string
    mov     w0, #0
    b       sd_ret
sd_refuse:
    adrp    x0, msg_fs_sd_refuse
    add     x0, x0, :lo12:msg_fs_sd_refuse
    bl      print_string
    mov     w0, #0
    b       sd_ret
sd_fail:
    adrp    x0, msg_fs_sd_fail
    add     x0, x0, :lo12:msg_fs_sd_fail
    bl      print_string
    mov     w0, #0
    b       sd_ret
sd_err:
    bl      fs_report_error
sd_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
msg_fs_written: .asciz "FS: arquivo gravado (PiOSFS v4).\n"
msg_fs_write_usage: .asciz "uso: write <caminho> <texto>\n"
msg_fs_write_fail: .asciz "FS: nao foi possivel gravar.\n"
msg_fs_trashed: .asciz "FS: movido para Sistema/Lixeira.\n"
msg_fs_sd_ok: .asciz "SD: bloco 70000 escrito e relido OK.\n"
msg_fs_sd_refuse: .asciz "SD: bloco 70000 dentro da area PiOSFS v4; teste recusado.\n"
msg_fs_sd_fail: .asciz "SD: falha no teste do bloco 70000.\n"
