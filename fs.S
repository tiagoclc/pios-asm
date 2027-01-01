.section .text,"ax",@progbits
// ============================================================
// PiOSFS - sistema de ficheiros, leitura e escrita, particao 2.
// v1 (PIOSFS01) so leitura; v2 (PIOSFS02) plano com bitmap e
// alocacao contigua; v3 (PIOSFS03) com pastas aninhadas e
// alocacao por blocos encadeados (FAT), sem contiguidade.
//
// FORMATO v3 (blocos de 512B, relativos ao inicio da particao):
//   bloco 0     superbloco: magic "PIOSFS03" (8B), u32 versao=3
//               @8, u32 n_entradas @12, u32 table_lba @16,
//               u32 table_blocks @20, u32 data_start @24,
//               u32 total_blocks @28, u32 bitmap_lba @32,
//               u32 bitmap_blocks @36, u32 fat_lba @40,
//               u32 fat_blocks @44, u32 entry_size=64 @48,
//               u32 flags=0 @52
//   tabela      table_blocks (mkfs: 32) x 8 entradas de 64B:
//               nome[32] NUL (so nome base, sem '/'; vazio=livre),
//               u32 tamanho @32, u32 primeiro_bloco @36
//               (0=pasta/ficheiro vazio), u32 pai @40
//               (0=raiz, senao slot_do_pai+1), u32 tipo @44
//               (0=ficheiro, 1=pasta), @48..63 reservado (0)
//   bitmap      1 bit/bloco (LSB primeiro), 1=usado; cobre ate
//               65536 blocos (32 MB geridos)
//   FAT         u32/bloco: 0=livre, 0xFFFFFFFF=fim da cadeia,
//               senao bloco seguinte do ficheiro
//   dados       conteudo bloco a bloco seguindo a FAT
// O id de uma entrada e slot+1; a raiz e o id 0 (nao e entrada).
// Em v1/v2 as entradas sao sintetizadas em RAM com pai=0,tipo=0
// e o nome pode ser o literal antigo ".lixo/<nome>".
// Compatibilidade: le v1/v2/v3; escreve v2 (plano, como antes)
// e v3 (pastas). Sem conversao no kernel: imagem v2 continua a
// funcionar plana; para pastas, recriar/converter no PC com
// tools/mkfs.py (--convert preserva ficheiros e transforma
// ".lixo/<nome>" na pasta real .lixo/). A imagem SD tem de ser
// recriada para v3 (tools/make_sd_image.py chama o mkfs.py, que
// ja cria v3 organizado por omissao).
//
// LIMITES REAIS v3: 256 entradas (ficheiros+pastas; tabela de
// 32 blocos), nome base ate 31 bytes UTF-8 (sem '/', sem
// controlos, "." e ".." proibidos como nome), profundidade ate
// 16, caminho ate 255 bytes, area gerida ate 32 MB (bitmap),
// ficheiro ate ao espaco livre (u32). Sem datas/permissoes/
// links. Sobrescrever aloca blocos novos antes de libertar os
// antigos: precisa de espaco livre >= tamanho novo. Ordem de
// escrita anti-corrupcao: dados -> FAT/bitmap -> tabela ->
// superbloco -> libertar blocos antigos -> FAT/bitmap; apagar:
// tabela -> superbloco -> FAT/bitmap. Queda de energia a meio
// pode vazar blocos (fsck do mkfs.py deteta), nao partir os
// ficheiros que ja la estavam. fs_mount le tabela+bitmap+FAT
// inteiros para RAM (FAT ate 256 KB em .bss) a cada operacao
// publica, como ja fazia com tabela+bitmap.
//
// API PUBLICA (todas montam primeiro; ids estaveis entre
// montagens porque sao slots; fs_last_error: 0 ok, 1 SD/sem FS,
// 2 nao encontrado, 3 ja existe, 4 nome/caminho invalido,
// 5 so leitura (v1, ou pastas em v2), 6 sem espaco/tabela
// cheia, 7 nao e pasta / e pasta, 8 profundidade/ciclo,
// 9 destino dentro da origem):
//   fs_mount            -> w0=0 ok, 1 erro SD/MBR, 2 sem magic
//   fs_resolve_path     x0=caminho -> w0=id (0=raiz) ou -1
//   fs_stat_id          w0=id x1=out48 -> w0=0/-1
//   fs_stat_path        x0=caminho x1=out48 -> w0=0/-1
//     out48 (dirent): nome[32], u32 tamanho @32, u32 id @36,
//     u32 tipo @40 (0 ficheiro, 1 pasta), i32 pai @44
//     (raiz: nome "/", id 0, tipo 1, pai -1)
//   fs_list_dir         w0=id_pasta x1=out w2=max -> w0=n
//     escritos (dirents de 48B, ordem de slot; inclui .lixo,
//     a UI esconde; max=0 devolve a contagem total)
//   fs_list_path        x0=caminho x1=out w2=max -> w0=n/-1
//   fs_mkdir            x0=caminho -> w0=id/-1 (pai tem de
//     existir; so v3)
//   fs_mkdir_id         w0=id_pai x1=nome -> w0=id/-1 (so v3)
//   fs_create_file      x0=caminho -> w0=id/-1 (vazio; erro se
//     ja existir; v2: nome plano literal)
//   fs_read_path        x0=caminho x1=buf w2=max -> w0=bytes/-1
//   fs_read_at          x0=caminho x1=buf w2=max w3=offset
//                       -> w0=bytes/-1 (0 se offset>=tamanho)
//   fs_write_path       x0=caminho x1=buf w2=tamanho -> w0=0 ok,
//     1 erro, 5 v1 (alias de fs_write_file; cria ou sobrescreve;
//     pasta pai tem de existir em v3)
//   fs_move             x0=origem x1=destino -> w0=0/-1
//     (renomear = mover na mesma pasta; destino e o caminho
//     completo novo; nao sobrescreve; pasta nao entra em si)
//   fs_rename_path      alias de fs_move
//   fs_delete_tree      x0=caminho -> w0=0/-1 (ficheiro ou
//     pasta recursivo; recusa a raiz e a propria pasta .lixo)
//   fs_delete_tree_id   w0=id -> w0=0/-1
//   fs_trash_path       x0=caminho -> w0=0/-1 (move para a
//     pasta .lixo/, criada se preciso; colisao ganha sufixo
//     -2..-9 no fim do nome; em v2 renomeia p/ ".lixo/<nome>")
//   fs_space_info       x0=out32 -> w0=0/-1: u32 total_bytes @0,
//     usado_bytes @4, livre_bytes @8, entradas @12,
//     max_entradas @16, versao @20, tamanho_bloco=512 @24,
//     reservado @28 (usado inclui metadados)
//   fs_path_of          w0=id x1=buf w2=max -> w0=bytes/-1
//     ("/" na raiz, "/Documentos/nota.txt"; breadcrumb)
//   fs_parent_of        w0=id -> w0=id_pai ou -1 (raiz: -1)
//   fs_copy_path        x0=origem x1=destino -> w0=0/-1
//     (copia bloco a bloco, sem limite de tamanho; destino
//     nao pode existir; so arquivo, v2/v3)
// Caminhos: "Documentos/nota.txt", "/Documentos/nota.txt",
// "" e "/" = raiz; "." ignorado, ".." sobe; '/' final ignorado.
//
// API LEGADA (assinaturas e retornos como antes; a UI/media
// atuais continuam a ligar sem mudancas):
//   fs_read_file        x0=nome/caminho x1=buf w2=max
//                       -> w0=bytes/-1. Nome simples procura na
//                       raiz e, em v3, se falhar, o primeiro
//                       ficheiro com esse nome base fora da
//                       lixeira (media lista nomes base).
//   fs_write_file       x0=nome/caminho x1=buf w2=tamanho
//                       -> w0=0 ok, 5 imagem v1, 1 outro erro.
//                       Nome simples escreve na raiz.
//   fs_delete_file      x0=nome/caminho -> w0=0/1 (so ficheiro)
//   fs_rename_file      x0=antigo x1=novo -> w0=0/1. Em v3 e um
//                       fs_move, com uma excecao de compat.:
//                       destino ".lixo/<nome>" cria a pasta
//                       .lixo se ainda nao existir (lixeira
//                       antiga); restaurar ".lixo/<nome>" ->
//                       "<nome>" funciona. Em v2, rename literal
//                       como antes.
//   Globais legadas: fs_table (entradas 64B como acima; em v3
//   nome e so o nome base e ha entradas de pastas tipo=1 --
//   quem listar a tabela crua tem de filtrar por pai/tipo ou
//   usar fs_list_dir), fs_slots, fs_version (1/2/3; testar
//   >=2 para escrita, nao ==2), fs_total_blocks, fs_bitmap,
//   fs_data_start, fs_file_count. Novas: fs_last_error,
//   fs_fat_lba, fs_fat_blocks.
// ============================================================

.equ FS_MAX_TABLE_BLOCKS, 32
.equ FS_MAX_BITMAP_BLOCKS, 16
.equ FS_MAX_FAT_BLOCKS, 512
.equ FS_DIRENT_SIZE, 48

// fs_mount: le MBR (silencioso quanto a part2) + superbloco +
// tabela (+bitmap v2/v3, +FAT v3). Devolve w0=0 ok.
fs_mount:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =fs_fat_dirty_lo
    mov     w1, #-1
    str     w1, [x0]
    ldr     x0, =fs_fat_dirty_hi
    str     wzr, [x0]
    mov     x0, #0
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, fs_mount_fail
    ldr     x19, =sector_buf
    ldrb    w0, [x19, #510]
    cmp     w0, #0x55
    b.ne    fs_mount_fail
    add     x0, x19, #462          // entrada 2 do MBR
    ldrb    w2, [x0, #4]
    cbz     w2, fs_mount_fail
    ldr     w0, [x0, #8]
    ldr     x1, =part2_lba
    str     w0, [x1]
    mov     w20, w0
    add     x0, x19, #462
    ldr     w0, [x0, #12]
    ldr     x1, =part2_sectors
    str     w0, [x1]
    mov     x0, x20
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, fs_mount_fail
    ldr     x19, =sector_buf
    ldr     x0, [x19]
    ldr     x1, =0x31305346534F4950   // "PIOSFS01"
    cmp     x0, x1
    b.eq    fs_mount_v1
    ldr     x1, =0x32305346534F4950   // "PIOSFS02"
    cmp     x0, x1
    b.eq    fs_mount_v2
    ldr     x1, =0x33305346534F4950   // "PIOSFS03"
    cmp     x0, x1
    b.ne    fs_mount_badmagic
    mov     w0, #3
    b       fs_mount_ver
fs_mount_v1:
    mov     w0, #1
    b       fs_mount_ver
fs_mount_v2:
    mov     w0, #2
fs_mount_ver:
    ldr     x1, =fs_version
    str     w0, [x1]
    ldr     w0, [x19, #24]
    ldr     x1, =fs_data_start
    str     w0, [x1]
    ldr     w0, [x19, #28]
    ldr     x1, =fs_total_blocks
    str     w0, [x1]
    ldr     w0, [x19, #32]
    ldr     x1, =fs_bitmap_lba
    str     w0, [x1]
    ldr     w0, [x19, #36]
    cmp     w0, #FS_MAX_BITMAP_BLOCKS
    b.gt    fs_mount_fail
    ldr     x1, =fs_bitmap_blocks
    str     w0, [x1]
    ldr     w0, [x19, #40]
    ldr     x1, =fs_fat_lba
    str     w0, [x1]
    ldr     w0, [x19, #44]
    cmp     w0, #FS_MAX_FAT_BLOCKS
    b.gt    fs_mount_fail
    ldr     x1, =fs_fat_blocks
    str     w0, [x1]
    ldr     w0, [x19, #12]
    ldr     x1, =fs_file_count
    str     w0, [x1]
    ldr     w0, [x19, #16]
    ldr     x1, =fs_table_lba
    str     w0, [x1]
    ldr     w0, [x19, #20]
    cmp     w0, #FS_MAX_TABLE_BLOCKS
    b.gt    fs_mount_fail
    cbz     w0, fs_mount_fail
    ldr     x1, =fs_table_blocks
    str     w0, [x1]
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.lt    fs_mount_table
    ldr     x0, =fs_total_blocks
    ldr     w0, [x0]
    cbz     w0, fs_mount_fail
    ldr     x0, =fs_bitmap_blocks
    ldr     w0, [x0]
    cbz     w0, fs_mount_fail
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    fs_mount_table
    ldr     x0, =fs_fat_blocks
    ldr     w0, [x0]
    cbz     w0, fs_mount_fail
    ldr     x0, =fs_fat_lba
    ldr     w0, [x0]
    cbz     w0, fs_mount_fail
fs_mount_table:
    ldr     x0, =part2_lba
    ldr     w0, [x0]
    ldr     x1, =fs_table_lba
    ldr     w1, [x1]
    add     x0, x0, x1
    ldr     x1, =fs_table_blocks
    ldr     w1, [x1]
    ldr     x2, =fs_table
    bl      sd_read_blocks
    cbnz    w0, fs_mount_fail
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.lt    1f
    ldr     x0, =fs_table_blocks
    ldr     w0, [x0]
    lsl     w0, w0, #3
    b       2f
1:  ldr     x0, =fs_file_count
    ldr     w0, [x0]
2:  ldr     x1, =fs_slots
    str     w0, [x1]
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.lt    fs_mount_done_ok
    ldr     x0, =part2_lba
    ldr     w0, [x0]
    ldr     x1, =fs_bitmap_lba
    ldr     w1, [x1]
    add     x0, x0, x1
    ldr     x1, =fs_bitmap_blocks
    ldr     w1, [x1]
    ldr     x2, =fs_bitmap
    bl      sd_read_blocks
    cbnz    w0, fs_mount_fail
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    fs_mount_synth
    ldr     x0, =part2_lba
    ldr     w0, [x0]
    ldr     x1, =fs_fat_lba
    ldr     w1, [x1]
    add     x0, x0, x1
    ldr     x1, =fs_fat_blocks
    ldr     w1, [x1]
    ldr     x2, =fs_fat
    bl      sd_read_blocks
    cbnz    w0, fs_mount_fail
    b       fs_mount_done_ok
fs_mount_synth:
    // v1/v2: pai=0, tipo=0 em RAM (reservado antigo era zero)
    ldr     x19, =fs_table
    ldr     x0, =fs_slots
    ldr     w20, [x0]
1:  cbz     w20, fs_mount_done_ok
    ldrb    w0, [x19]
    cbz     w0, 2f
    str     wzr, [x19, #40]
    str     wzr, [x19, #44]
2:  add     x19, x19, #64
    sub     w20, w20, #1
    b       1b
fs_mount_done_ok:
    mov     w0, #0
    b       fs_mount_done
fs_mount_badmagic:
    mov     w0, #2
    b       fs_mount_done
fs_mount_fail:
    mov     w0, #1
fs_mount_done:
    cbnz    w0, 1f
    b       2f
1:  ldr     x1, =fs_last_error
    mov     w2, #1
    str     w2, [x1]
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_report_error:
    stp     x29, x30, [sp, #-16]!
    cmp     w0, #2
    b.eq    1f
    ldr     x0, =msg_fs_fail
    bl      print_string
    b       2f
1:  ldr     x0, =msg_fs_magic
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
    ldr     x19, =fs_table
    ldr     x0, =fs_slots
    ldr     w20, [x0]
    mov     w21, #0
ls_loop:
    cbz     w20, ls_check_empty
    ldrb    w0, [x19]
    cbz     w0, ls_next
    ldr     w0, [x19, #40]
    cbnz    w0, ls_next
    mov     x0, x19
    bl      fs_entry_id
    mov     w1, #0
    bl      fs_perm_id              // pasta alheia nem aparece
    cbz     w0, ls_next
    add     w21, w21, #1
    mov     x0, x19
    bl      print_string
    ldr     w0, [x19, #44]
    cbz     w0, 1f
    mov     w0, #'/'
    bl      putc
    mov     w0, #'\n'
    bl      putc
    b       ls_next
1:  ldr     x0, =msg_fs_tab
    bl      print_string
    ldr     w0, [x19, #32]
    bl      print_dec
    ldr     x0, =msg_fs_bytes
    bl      print_string
ls_next:
    add     x19, x19, #64
    sub     w20, w20, #1
    b       ls_loop
ls_check_empty:
    cbnz    w21, ls_done
    ldr     x0, =msg_fs_empty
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

// cmd_cat: caminho em line_buffer+4 (aceita pastas)
cmd_cat:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    bl      fs_mount
    cbnz    w0, cat_err
    ldr     x19, =line_buffer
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
    ldr     x1, =fs_scratch
    mov     w2, #512
    mov     w3, w20
    mov     w4, #1
    bl      fs_read_impl
    cmp     w0, #0
    b.lt    cat_read_err
    cbz     w0, cat_done
    mov     w21, w0
    add     w20, w20, w0
    ldr     x0, =fs_scratch
    mov     w1, #0
cat_byte:
    cmp     w1, w21
    b.ge    cat_chunk
    ldrb    w2, [x0, x1]
    cmp     w2, #'\n'
    b.eq    cat_print
    cmp     w2, #'\t'
    b.eq    cat_print
    cmp     w2, #32
    b.lt    cat_dot
    cmp     w2, #126
    b.gt    cat_dot
    b       cat_print
cat_dot:
    mov     w2, #'.'
cat_print:
    stp     x0, x1, [sp, #-16]!
    mov     w0, w2
    bl      putc
    ldp     x0, x1, [sp], #16
    add     w1, w1, #1
    b       cat_byte
cat_done:
    mov     w0, #'\n'
    bl      putc
    b       cat_ret
cat_notfound:
    ldr     x0, =msg_fs_notfound
    bl      print_string
    b       cat_ret
cat_read_err:
    ldr     x0, =msg_fs_readerr
    bl      print_string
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
msg_fs_magic:   .asciz "FS: superbloco PiOSFS nao encontrado na particao 2.\n"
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
fs_file_count:  .word 0
fs_table_lba:   .word 0
fs_table_blocks: .word 0
fs_table:       .space FS_MAX_TABLE_BLOCKS*512
fs_version:     .word 0
fs_slots:       .word 0
fs_data_start:  .word 0
fs_total_blocks: .word 0
fs_bitmap_lba:  .word 0
fs_bitmap_blocks: .word 0
fs_bitmap:      .space FS_MAX_BITMAP_BLOCKS*512
fs_fat_lba:     .word 0
fs_fat_blocks:  .word 0
fs_fat:         .space FS_MAX_FAT_BLOCKS*512
fs_fat_dirty_lo: .word 0
fs_fat_dirty_hi: .word 0
fs_last_error:  .word 0
fs_perm_buf:    .space 128
fs_scratch:     .space 512

.section .text,"ax",@progbits
// ============================================================
// Helpers internos (assumem fs_mount feito). Erros: fs_fail
// guarda o codigo em fs_last_error e devolve -1.
// ============================================================
fs_fail:                            // w0=codigo -> w0=-1
    ldr     x1, =fs_last_error
    str     w0, [x1]
    mov     w0, #-1
    ret

fs_strlen:                          // x0=str -> w0=len
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// fs_name_eq: x0=entrada x1=nome w2=len -> w0=1 se igual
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
2:  ldrb    w4, [x0, x2]
    cbz     w4, 4f
3:  mov     w0, #0
    ret
4:  mov     w0, #1
    ret

// fs_entry_ptr: w0=id -> x0=entrada ou 0 (raiz/invalido/livre)
fs_entry_ptr:
    cmp     w0, #1
    b.lt    9f
    ldr     x1, =fs_slots
    ldr     w1, [x1]
    cmp     w0, w1
    b.gt    9f
    sub     w0, w0, #1
    ldr     x1, =fs_table
    lsl     w0, w0, #6
    add     x0, x1, w0, uxtw
    ldrb    w1, [x0]
    cbz     w1, 9f
    ret
9:  mov     x0, #0
    ret

// fs_entry_id: x0=entrada -> w0=id
fs_entry_id:
    ldr     x1, =fs_table
    sub     x0, x0, x1
    lsr     x0, x0, #6
    add     w0, w0, #1
    ret

// fs_find_child: w0=pai x1=nome w2=len -> x0=entrada ou 0
fs_find_child:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    ldr     x22, =fs_table
    ldr     x0, =fs_slots
    ldr     w23, [x0]
1:  cbz     w23, 9f
    ldrb    w0, [x22]
    cbz     w0, 2f
    ldr     w0, [x22, #40]
    cmp     w0, w19
    b.ne    2f
    mov     x0, x22
    mov     x1, x20
    mov     w2, w21
    bl      fs_name_eq
    cbnz    w0, 3f
2:  add     x22, x22, #64
    sub     w23, w23, #1
    b       1b
3:  mov     x0, x22
    b       8f
9:  mov     x0, #0
8:  ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_validate_name: x0=nome w1=len -> w0=0 ok/-1 (erro 4)
fs_validate_name:
    cmp     w1, #1
    b.lt    9f
    cmp     w1, #31
    b.gt    9f
    cmp     w1, #1
    b.ne    1f
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.eq    9f
1:  cmp     w1, #2
    b.ne    2f
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.ne    2f
    ldrb    w2, [x0, #1]
    cmp     w2, #'.'
    b.eq    9f
2:  mov     w2, #0
3:  cmp     w2, w1
    b.ge    8f
    ldrb    w3, [x0, x2]
    cmp     w3, #'/'
    b.eq    9f
    cmp     w3, #32
    b.lt    9f
    cmp     w3, #127
    b.eq    9f
    add     w2, w2, #1
    b       3b
8:  mov     w0, #0
    ret
9:  mov     w0, #4
    b       fs_fail

// fs_is_dir_id: w0=id -> w0=1 se pasta (raiz conta)
fs_is_dir_id:
    stp     x19, x30, [sp, #-16]!
    cbz     w0, 1f
    bl      fs_entry_ptr
    cbz     x0, 2f
    ldr     w0, [x0, #44]
    cmp     w0, #1
    b.eq    1f
2:  mov     w0, #0
    b       3f
1:  mov     w0, #1
3:  ldp     x19, x30, [sp], #16
    ret

// fs_depth_id: w0=id -> w0=profundidade (raiz 0) ou -1 ciclo
fs_depth_id:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, #0
1:  cbz     w19, 8f
    cmp     w20, #64
    b.gt    9f
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 9f
    ldr     w19, [x0, #40]
    add     w20, w20, #1
    b       1b
8:  mov     w0, w20
    b       7f
9:  mov     w0, #8
    bl      fs_fail
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fs_is_desc_or_self: w0=id w1=ancestral -> w0=1/0
fs_is_desc_or_self:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, #0
1:  cmp     w19, w20
    b.eq    8f
    cbz     w19, 9f
    cmp     w21, #64
    b.gt    9f
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 9f
    ldr     w19, [x0, #40]
    add     w21, w21, #1
    b       1b
8:  mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_in_trash: w0=id -> w0=1 se ele ou um ancestral e a .lixo
fs_in_trash:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w21, #0
1:  cbz     w19, 9f
    cmp     w21, #64
    b.gt    9f
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 9f
    mov     x20, x0
    mov     x0, x20
    ldr     x1, =str_fs_lixeira
    mov     w2, #7
    bl      fs_name_eq
    cbnz    w0, 8f
    ldr     w0, [x20, #40]
    cbnz    w0, 2f
    mov     x0, x20
    ldr     x1, =str_fs_lixo
    mov     w2, #5
    bl      fs_name_eq
    cbnz    w0, 8f
2:  ldr     w19, [x20, #40]
    add     w21, w21, #1
    b       1b
8:  mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_resolve_impl: x0=caminho -> w0=id (0=raiz) ou -1
fs_resolve_impl:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    cbz     x0, resolve_bad
    mov     x19, x0
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ge    resolve_v3
1:  ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    2f
    add     x19, x19, #1
    b       1b
2:  ldrb    w0, [x19]
    cbz     w0, resolve_root
    mov     x0, x19
    bl      fs_strlen
    mov     w2, w0
    mov     w0, #0
    mov     x1, x19
    bl      fs_find_child
    cbz     x0, resolve_notfound
    bl      fs_entry_id
    b       resolve_done
resolve_v3:
    mov     w20, #0
    mov     w21, #0
resolve_comp:
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    1f
    add     x19, x19, #1
    b       resolve_comp
1:  cbz     w0, resolve_cur
    mov     w0, w20
    bl      fs_is_dir_id
    cbz     w0, resolve_notdir
    mov     x22, x19
2:  ldrb    w0, [x19]
    cbz     w0, 3f
    cmp     w0, #'/'
    b.eq    3f
    add     x19, x19, #1
    b       2b
3:  sub     x23, x19, x22
    cmp     w23, #1
    b.ne    4f
    ldrb    w0, [x22]
    cmp     w0, #'.'
    b.eq    resolve_comp
4:  cmp     w23, #2
    b.ne    5f
    ldrb    w0, [x22]
    cmp     w0, #'.'
    b.ne    5f
    ldrb    w0, [x22, #1]
    cmp     w0, #'.'
    b.ne    5f
    cbz     w20, resolve_comp
    mov     w0, w20
    bl      fs_entry_ptr
    cbz     x0, resolve_notfound
    ldr     w20, [x0, #40]
    sub     w21, w21, #1
    b       resolve_comp
5:  mov     w0, w20
    mov     x1, x22
    mov     w2, w23
    bl      fs_find_child
    cbz     x0, resolve_notfound
    bl      fs_entry_id
    mov     w20, w0
    add     w21, w21, #1
    cmp     w21, #16
    b.gt    resolve_deep
    b       resolve_comp
resolve_cur:
    mov     w0, w20
    b       resolve_done
resolve_root:
    mov     w0, #0
    b       resolve_done
resolve_bad:
    mov     w0, #4
    bl      fs_fail
    b       resolve_done
resolve_notfound:
    mov     w0, #2
    bl      fs_fail
    b       resolve_done
resolve_notdir:
    mov     w0, #7
    bl      fs_fail
    b       resolve_done
resolve_deep:
    mov     w0, #8
    bl      fs_fail
resolve_done:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_parse_target: x0=caminho x1=basename_out[32]
//   -> w0=id da pasta pai ou -1; basename copiado (NUL).
// Em v1/v2 o "basename" e o nome literal inteiro (pai=raiz).
fs_parse_target:
    stp     x19, x20, [sp, #-352]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    cbz     x19, parse_bad
    mov     w0, #0
1:  cmp     w0, #32
    b.ge    2f
    strb    wzr, [x20, x0]
    add     w0, w0, #1
    b       1b
2:  ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ge    parse_v3
    mov     x21, x19
3:  ldrb    w0, [x21]
    cmp     w0, #'/'
    b.ne    4f
    add     x21, x21, #1
    b       3b
4:  mov     x0, x21
    bl      fs_strlen
    cmp     w0, #1
    b.lt    parse_bad
    cmp     w0, #31
    b.gt    parse_bad
    mov     w22, w0
    mov     w0, #0
5:  cmp     w0, w22
    b.ge    6f
    ldrb    w1, [x21, x0]
    strb    w1, [x20, x0]
    add     w0, w0, #1
    b       5b
6:  mov     w0, #0
    b       parse_done
parse_v3:
    mov     x0, x19
    bl      fs_strlen
    mov     w21, w0
    cmp     w21, #1
    b.lt    parse_bad
    cmp     w21, #255
    b.gt    parse_bad
    mov     w22, w21
1:  cbz     w22, parse_bad
    sub     w0, w22, #1
    ldrb    w1, [x19, x0]
    cmp     w1, #'/'
    b.ne    2f
    sub     w22, w22, #1
    b       1b
2:  mov     w23, #-1
    mov     w0, #0
3:  cmp     w0, w22
    b.ge    4f
    ldrb    w1, [x19, x0]
    cmp     w1, #'/'
    b.ne    5f
    mov     w23, w0
5:  add     w0, w0, #1
    b       3b
4:  add     w24, w23, #1
    sub     w0, w22, w24
    cmp     w0, #1
    b.lt    parse_bad
    cmp     w0, #31
    b.gt    parse_bad
    mov     w1, #0
6:  cmp     w1, w0
    b.ge    7f
    add     w2, w24, w1
    ldrb    w3, [x19, x2]
    strb    w3, [x20, x1]
    add     w1, w1, #1
    b       6b
7:  cmp     w23, #0
    b.le    parse_root_parent
    add     x21, sp, #64
    mov     w0, #0
8:  cmp     w0, w23
    b.ge    9f
    ldrb    w1, [x19, x0]
    strb    w1, [x21, x0]
    add     w0, w0, #1
    b       8b
9:  strb    wzr, [x21, x0]
    mov     x0, x21
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    parse_done
    mov     w24, w0
    bl      fs_is_dir_id
    cbz     w0, parse_notdir
    mov     w0, w24
    b       parse_done
parse_root_parent:
    mov     w0, #0
    b       parse_done
parse_notdir:
    mov     w0, #7
    bl      fs_fail
    b       parse_done
parse_bad:
    mov     w0, #4
    bl      fs_fail
parse_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #352
    ret

// fs_free_slot -> x0=entrada livre ou 0
fs_free_slot:
    ldr     x0, =fs_table
    ldr     x1, =fs_slots
    ldr     w1, [x1]
1:  cbz     w1, 9f
    ldrb    w2, [x0]
    cbz     w2, 8f
    add     x0, x0, #64
    sub     w1, w1, #1
    b       1b
8:  ret
9:  mov     x0, #0
    ret

// fs_count_used -> w0=n entradas usadas
fs_count_used:
    ldr     x0, =fs_table
    ldr     x1, =fs_slots
    ldr     w1, [x1]
    mov     w2, #0
1:  cbz     w1, 2f
    ldrb    w3, [x0]
    cbz     w3, 3f
    add     w2, w2, #1
3:  add     x0, x0, #64
    sub     w1, w1, #1
    b       1b
2:  mov     w0, w2
    ret

fs_bmp_test:                        // w0=bloco -> w0=0/1
    ldr     x1, =fs_bitmap
    lsr     w2, w0, #3
    ldrb    w3, [x1, x2]
    and     w0, w0, #7
    lsr     w3, w3, w0
    and     w0, w3, #1
    ret
fs_bmp_set:                         // w0=bloco w1=valor
    ldr     x2, =fs_bitmap
    lsr     w3, w0, #3
    ldrb    w4, [x2, x3]
    and     w0, w0, #7
    mov     w5, #1
    lsl     w5, w5, w0
    cbz     w1, 1f
    orr     w4, w4, w5
    b       2f
1:  bic     w4, w4, w5
2:  strb    w4, [x2, x3]
    ret

// fs_managed_limit -> w0=min(total_blocks,65536)
fs_managed_limit:
    ldr     x0, =fs_total_blocks
    ldr     w0, [x0]
    cmp     w0, #65536
    b.le    1f
    mov     w0, #65536
1:  ret

// fs_count_free -> w0=blocos livres na area de dados
fs_count_free:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    bl      fs_managed_limit
    mov     w19, w0
    ldr     x0, =fs_data_start
    ldr     w20, [x0]
    mov     w21, #0
1:  cmp     w20, w19
    b.ge    2f
    mov     w0, w20
    bl      fs_bmp_test
    cbnz    w0, 3f
    add     w21, w21, #1
3:  add     w20, w20, #1
    b       1b
2:  mov     w0, w21
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_fat_get:                         // w0=bloco -> w0=valor
    ldr     x1, =fs_fat
    ldr     w0, [x1, w0, uxtw #2]
    ret
fs_fat_set:                         // w0=bloco w1=valor
    ldr     x2, =fs_fat
    str     w1, [x2, w0, uxtw #2]
    lsr     w0, w0, #7
    ldr     x2, =fs_fat_dirty_lo
    ldr     w3, [x2]
    cmp     w0, w3
    b.hs    1f                      // unsigned: lo comeca em -1
    str     w0, [x2]
1:  ldr     x2, =fs_fat_dirty_hi
    ldr     w3, [x2]
    cmp     w0, w3
    b.lt    2f
    add     w3, w0, #1
    str     w3, [x2]
2:  ret

// fs_alloc: w0=n_blocos -> w0=lba relativo ou -1 (contiguo, v2)
fs_alloc:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    ldr     x0, =fs_data_start
    ldr     w20, [x0]
    bl      fs_managed_limit
    mov     w21, w0
1:  add     w0, w20, w19
    cmp     w0, w21
    b.gt    alloc_fail
    mov     w22, #0
2:  cmp     w22, w19
    b.ge    alloc_ok
    add     w0, w20, w22
    bl      fs_bmp_test
    cbz     w0, 3f
    add     w20, w20, w22
    add     w20, w20, #1
    b       1b
3:  add     w22, w22, #1
    b       2b
alloc_ok:
    mov     w0, w20
    b       alloc_done
alloc_fail:
    mov     w0, #-1
alloc_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_alloc_chain: w0=n_blocos -> w0=primeiro bloco (0 se n=0)
// ou -1 sem espaco. Marca bitmap+FAT em RAM (flush depois).
fs_alloc_chain:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    cbz     w19, chain_zero
    bl      fs_count_free
    cmp     w0, w19
    b.lt    chain_nospace
    bl      fs_managed_limit
    mov     w20, w0
    ldr     x0, =fs_data_start
    ldr     w21, [x0]
    mov     w22, #0
    mov     w23, #0
    mov     w24, #0
chain_loop:
    cmp     w24, w19
    b.ge    chain_ok
chain_scan:
    cmp     w21, w20
    b.ge    chain_nospace
    mov     w0, w21
    bl      fs_bmp_test
    cbz     w0, chain_take
    add     w21, w21, #1
    b       chain_scan
chain_take:
    mov     w0, w21
    mov     w1, #1
    bl      fs_bmp_set
    mov     w0, w21
    mov     w1, #-1
    bl      fs_fat_set
    cbnz    w22, 1f
    mov     w22, w21
1:  cbz     w23, 2f
    mov     w0, w23
    mov     w1, w21
    bl      fs_fat_set
2:  mov     w23, w21
    add     w21, w21, #1
    add     w24, w24, #1
    b       chain_loop
chain_ok:
    mov     w0, w22
    b       chain_done
chain_zero:
    mov     w0, #0
    b       chain_done
chain_nospace:
    mov     w0, #6
    bl      fs_fail
chain_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fs_free_chain: w0=primeiro bloco; limpa bitmap+FAT em RAM.
fs_free_chain:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    bl      fs_managed_limit
    mov     w20, w0
    mov     w21, #0
1:  cbz     w19, 9f
    cmp     w19, #-1
    b.eq    9f
    ldr     x0, =fs_data_start
    ldr     w0, [x0]
    cmp     w19, w0
    b.lt    9f
    cmp     w19, w20
    b.ge    9f
    cmp     w21, w20
    b.gt    9f
    mov     w0, w19
    bl      fs_fat_get
    str     w0, [sp, #40]
    mov     w0, w19
    mov     w1, #0
    bl      fs_bmp_set
    mov     w0, w19
    mov     w1, #0
    bl      fs_fat_set
    ldr     w19, [sp, #40]
    add     w21, w21, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_free_contig:                     // w0=inicio w1=n (v2)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
1:  cbz     w20, 9f
    mov     w0, w19
    mov     w1, #0
    bl      fs_bmp_set
    add     w19, w19, #1
    sub     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_mark_contig:                     // w0=inicio w1=n (v2)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
1:  cbz     w20, 9f
    mov     w0, w19
    mov     w1, #1
    bl      fs_bmp_set
    add     w19, w19, #1
    sub     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// Flush por fases: fs_flush_fat_bitmap (FAT suja v3 + bitmap),
// fs_flush_table_super (tabela + superbloco/contagem). w0=0/-1.
fs_flush_fat_bitmap:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =part2_lba
    ldr     w19, [x0]
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    flush_bitmap
    ldr     x0, =fs_fat_dirty_lo
    ldr     w20, [x0]
    cmp     w20, #-1
    b.eq    flush_bitmap
    ldr     x0, =fs_fat_lba
    ldr     w0, [x0]
    add     w0, w0, w20
    add     x0, x19, x0
    ldr     x1, =fs_fat_dirty_hi
    ldr     w1, [x1]
    sub     w1, w1, w20
    ldr     x2, =fs_fat
    lsl     w3, w20, #9
    add     x2, x2, w3, uxtw
    bl      sd_write_blocks
    cbnz    w0, flush_fb_fail
    ldr     x0, =fs_fat_dirty_lo
    mov     w1, #-1
    str     w1, [x0]
    ldr     x0, =fs_fat_dirty_hi
    str     wzr, [x0]
flush_bitmap:
    ldr     x0, =fs_bitmap_lba
    ldr     w0, [x0]
    add     x0, x19, x0
    ldr     x1, =fs_bitmap_blocks
    ldr     w1, [x1]
    ldr     x2, =fs_bitmap
    bl      sd_write_blocks
    cbnz    w0, flush_fb_fail
    mov     w0, #0
    b       flush_fb_done
flush_fb_fail:
    mov     w0, #1
    bl      fs_fail
flush_fb_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_flush_table_super:
    stp     x19, x30, [sp, #-32]!
    ldr     x0, =part2_lba
    ldr     w19, [x0]
    ldr     x0, =fs_table_lba
    ldr     w0, [x0]
    add     x0, x19, x0
    ldr     x1, =fs_table_blocks
    ldr     w1, [x1]
    ldr     x2, =fs_table
    bl      sd_write_blocks
    cbnz    w0, flush_ts_fail
    mov     x0, x19
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, flush_ts_fail
    bl      fs_count_used
    ldr     x1, =sector_buf
    str     w0, [x1, #12]
    ldr     x1, =fs_file_count
    str     w0, [x1]
    mov     x0, x19
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_write_blocks
    cbnz    w0, flush_ts_fail
    mov     w0, #0
    b       flush_ts_done
flush_ts_fail:
    mov     w0, #1
    bl      fs_fail
flush_ts_done:
    ldp     x19, x30, [sp], #32
    ret

fs_flush_meta:
    stp     x29, x30, [sp, #-16]!
    bl      fs_flush_fat_bitmap
    cbnz    w0, 1f
    bl      fs_flush_table_super
1:  ldp     x29, x30, [sp], #16
    ret

// fs_write_impl: x0=caminho x1=buffer w2=tamanho -> w0=0/-1
// (montado). Cria ou sobrescreve ficheiro; pai tem de existir.
fs_write_impl:
    stp     x19, x20, [sp, #-160]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // basename em sp+96 (32B), temporarios sp+128..
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    1f
    mov     w0, #5
    bl      fs_fail
    b       fw_done
1:  mov     x0, x19
    add     x1, sp, #96
    bl      fs_parse_target
    cmp     w0, #0
    b.lt    fw_done
    mov     w22, w0                 // pai
    add     x0, sp, #96
    bl      fs_strlen
    str     w0, [sp, #128]          // len basename
    ldr     x1, =fs_version
    ldr     w1, [x1]
    cmp     w1, #3
    b.ne    2f
    add     x0, sp, #96
    ldr     w1, [sp, #128]
    bl      fs_validate_name
    cbnz    w0, fw_done
2:  mov     w0, w22
    add     x1, sp, #96
    ldr     w2, [sp, #128]
    bl      fs_find_child
    mov     x23, x0                 // existente ou 0
    cbz     x23, 3f
    ldr     w0, [x23, #44]
    cbz     w0, 3f
    mov     w0, #7                  // e pasta
    bl      fs_fail
    b       fw_done
3:  mov     x28, #0                 // slot livre
    cbnz    x23, 4f
    bl      fs_free_slot
    mov     x28, x0
    cbnz    x28, 4f
    mov     w0, #6
    bl      fs_fail
    b       fw_done
4:  // blocos precisos
    add     w27, w21, #511
    lsr     w27, w27, #9
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    5f
    cbnz    w27, 5f
    mov     w27, #1                 // v2: minimo 1 bloco
5:  // alocar (v3 marca bitmap/FAT em RAM; v2 so procura)
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    6f
    mov     w0, w27
    bl      fs_alloc_chain
    cmp     w0, #0
    b.lt    fw_done
    mov     w26, w0                 // primeiro bloco novo
    b       7f
6:  mov     w0, w27
    bl      fs_alloc
    cmp     w0, #0
    b.ge    61f
    mov     w0, #6
    bl      fs_fail
    b       fw_done
61: mov     w26, w0
7:  // gravar dados bloco a bloco
    mov     w24, #0                 // i
    str     w26, [sp, #132]         // bloco atual
fw_data_loop:
    cmp     w24, w27
    b.ge    fw_data_done
    mov     w0, #512
    mul     w0, w24, w0             // offset
    cmp     w0, w21
    b.ge    fw_pad_only
    sub     w1, w21, w0
    cmp     w1, #512
    b.ge    fw_full_block
    // parcial: sector_buf com zeros + resto
    ldr     x2, =sector_buf
    mov     w3, #0
2:  cmp     w3, #512
    b.ge    3f
    strb    wzr, [x2, x3]
    add     w3, w3, #1
    b       2b
3:  mov     w3, #0
4:  cmp     w3, w1
    b.ge    fw_write_sector
    add     x4, x20, w0, uxtw
    ldrb    w5, [x4, x3]
    strb    w5, [x2, x3]
    add     w3, w3, #1
    b       4b
fw_pad_only:
    ldr     x2, =sector_buf
    mov     w3, #0
2:  cmp     w3, #512
    b.ge    fw_write_sector
    strb    wzr, [x2, x3]
    add     w3, w3, #1
    b       2b
fw_full_block:
    add     x2, x20, w0, uxtw
fw_write_sector:
    ldr     x0, =part2_lba
    ldr     w0, [x0]
    ldr     w1, [sp, #132]
    add     w0, w0, w1
    mov     w1, #1
    bl      sd_write_blocks
    cbnz    w0, fw_io_fail
    // avancar bloco
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    8f
    ldr     w0, [sp, #132]
    bl      fs_fat_get
    str     w0, [sp, #132]
    b       9f
8:  ldr     w0, [sp, #132]
    add     w0, w0, #1
    str     w0, [sp, #132]
9:  add     w24, w24, #1
    b       fw_data_loop
fw_io_fail:
    // desfazer alocacao em RAM (disco ainda nao foi tocado
    // nos metadados; a proxima montagem releria o disco)
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    1f
    mov     w0, w26
    bl      fs_free_chain
1:  mov     w0, #1
    bl      fs_fail
    b       fw_done
fw_data_done:
    // guardar bloco/tamanho antigos
    mov     w24, #0                 // primeiro antigo
    mov     w25, #0                 // blocos antigos (v2)
    cbz     x23, fw_entry
    ldr     w24, [x23, #36]
    ldr     w25, [x23, #32]
    add     w25, w25, #511
    lsr     w25, w25, #9
    cbnz    w25, fw_entry
    mov     w25, #1
fw_entry:
    cbnz    x23, 1f
    mov     x23, x28
1:  mov     w0, #0
2:  cmp     w0, #64
    b.ge    3f
    strb    wzr, [x23, x0]
    add     w0, w0, #1
    b       2b
3:  mov     w0, #0
4:  cmp     w0, #32
    b.ge    5f
    add     x1, sp, #96
    ldrb    w2, [x1, x0]
    strb    w2, [x23, x0]
    add     w0, w0, #1
    b       4b
5:  str     w21, [x23, #32]
    str     w26, [x23, #36]
    str     w22, [x23, #40]
    str     wzr, [x23, #44]
    // fase 1: bitmap/FAT (novos marcados, antigos ainda)
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    6f
    mov     w0, w26
    mov     w1, w27
    bl      fs_mark_contig
6:  bl      fs_flush_fat_bitmap
    cbnz    w0, fw_done
    // fase 2: tabela/superbloco
    bl      fs_flush_table_super
    cbnz    w0, fw_done
    // fase 3: libertar antigos
    cbz     w24, fw_ok
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    7f
    mov     w0, w24
    bl      fs_free_chain
    b       8f
7:  mov     w0, w24
    mov     w1, w25
    bl      fs_free_contig
8:  bl      fs_flush_fat_bitmap
    cbnz    w0, fw_done
fw_ok:
    mov     w0, #0
fw_done:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #160
    ret

// fs_read_impl: x0=caminho x1=buf w2=max w3=offset w4=estrito
//   -> w0=bytes ou -1 (montado). Nao estrito: nome simples sem
//   '/' cai para o primeiro ficheiro com esse nome base fora
//   da lixeira (compat. media).
fs_read_impl:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2                 // max
    mov     w22, w3                 // offset
    mov     w23, w4                 // estrito
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.gt    fr_have_id
    b.eq    fr_isdir                // raiz
    // fallback nome base (so v3, sem '/')
    cbnz    w23, fr_fail_keep
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    fr_fail_keep
    mov     x0, x19
    bl      fs_strlen
    mov     w24, w0                 // len nome
    mov     w0, #0
1:  cmp     w0, w24
    b.ge    2f
    ldrb    w1, [x19, x0]
    cmp     w1, #'/'
    b.eq    fr_fail_keep
    add     w0, w0, #1
    b       1b
2:  ldr     x25, =fs_table
    ldr     x0, =fs_slots
    ldr     w26, [x0]
fr_scan:
    cbz     w26, fr_notfound
    ldrb    w0, [x25]
    cbz     w0, fr_scan_next
    ldr     w0, [x25, #44]
    cbnz    w0, fr_scan_next        // so ficheiros
    mov     x0, x25
    mov     x1, x19
    mov     w2, w24
    bl      fs_name_eq
    cbz     w0, fr_scan_next
    mov     x0, x25
    bl      fs_entry_id
    mov     w24, w0
    bl      fs_in_trash
    cbnz    w0, fr_scan_next
    mov     w0, w24
    b       fr_have_id
fr_scan_next:
    add     x25, x25, #64
    sub     w26, w26, #1
    b       fr_scan
fr_have_id:
    str     w0, [sp, #80]
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, fr_notfound
    ldr     w0, [sp, #80]
    bl      fs_entry_ptr
    cbz     x0, fr_notfound
    mov     x25, x0
    ldr     w0, [x25, #44]
    cbnz    w0, fr_isdir
    ldr     w24, [x25, #32]         // tamanho
    cmp     w22, w24
    b.ge    fr_zero
    sub     w24, w24, w22           // disponivel
    cmp     w24, w21
    b.le    1f
    mov     w24, w21                // a ler
1:  cbz     w24, fr_zero
    // bloco inicial
    lsr     w26, w22, #9            // indice do bloco
    and     w23, w22, #511          // dentro do bloco
    ldr     w0, [x25, #36]
    str     w0, [sp, #72]           // bloco atual
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    fr_skip_chain
    ldr     w0, [sp, #72]
    add     w0, w0, w26
    str     w0, [sp, #72]
    b       fr_loop_init
fr_skip_chain:
    cbz     w26, fr_loop_init
    ldr     w0, [sp, #72]
    cbz     w0, fr_io
    cmp     w0, #-1
    b.eq    fr_io
    bl      fs_fat_get
    str     w0, [sp, #72]
    sub     w26, w26, #1
    b       fr_skip_chain
fr_loop_init:
    mov     w26, #0                 // lidos
fr_loop:
    cmp     w26, w24
    b.ge    fr_done_ok
    ldr     w0, [sp, #72]
    cbz     w0, fr_io
    cmp     w0, #-1
    b.eq    fr_io
    ldr     x1, =part2_lba
    ldr     w1, [x1]
    add     w0, w0, w1
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, fr_io
    mov     w0, #512
    sub     w0, w0, w23             // neste bloco
    sub     w1, w24, w26
    cmp     w0, w1
    b.le    2f
    mov     w0, w1
2:  str     w0, [sp, #120]           // chunk
    ldr     x1, =sector_buf
    add     x1, x1, w23, uxtw
    add     x2, x20, w26, uxtw
    mov     w3, #0
3:  cmp     w3, w0
    b.ge    4f
    ldrb    w4, [x1, x3]
    strb    w4, [x2, x3]
    add     w3, w3, #1
    b       3b
4:  ldr     w0, [sp, #120]
    add     w26, w26, w0
    mov     w23, #0
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    5f
    ldr     w0, [sp, #72]
    bl      fs_fat_get
    str     w0, [sp, #72]
    b       fr_loop
5:  ldr     w0, [sp, #72]
    add     w0, w0, #1
    str     w0, [sp, #72]
    b       fr_loop
fr_done_ok:
    mov     w0, w24
    b       fr_done
fr_zero:
    mov     w0, #0
    b       fr_done
fr_isdir:
    mov     w0, #7
    bl      fs_fail
    b       fr_done
fr_notfound:
    mov     w0, #2
    bl      fs_fail
    b       fr_done
fr_io:
    mov     w0, #1
    bl      fs_fail
    b       fr_done
fr_fail_keep:                       // erro ja registado
    mov     w0, #-1
fr_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// fs_delete_file_impl: x0=caminho -> w0=0/-1 (montado, ficheiro)
fs_delete_file_impl:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // basename em sp+48 (32B)
    mov     x19, x0
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    1f
    mov     w0, #5
    bl      fs_fail
    b       fd_done
1:  mov     x0, x19
    add     x1, sp, #48
    bl      fs_parse_target
    cmp     w0, #0
    b.lt    fd_done
    mov     w20, w0
    add     x0, sp, #48
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w20
    add     x1, sp, #48
    bl      fs_find_child
    cbz     x0, fd_notfound
    mov     x19, x0
    ldr     w0, [x19, #44]
    cbnz    w0, fd_isdir
    ldr     w21, [x19, #36]         // primeiro bloco
    ldr     w22, [x19, #32]
    add     w22, w22, #511
    lsr     w22, w22, #9
    cbnz    w22, 2f
    mov     w22, #1
2:  strb    wzr, [x19]
    str     wzr, [x19, #40]
    str     wzr, [x19, #44]
    bl      fs_flush_table_super
    cbnz    w0, fd_done
    cbz     w21, fd_ok
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    3f
    mov     w0, w21
    bl      fs_free_chain
    b       4f
3:  mov     w0, w21
    mov     w1, w22
    bl      fs_free_contig
4:  bl      fs_flush_fat_bitmap
    cbnz    w0, fd_done
fd_ok:
    mov     w0, #0
    b       fd_done
fd_notfound:
    mov     w0, #2
    bl      fs_fail
    b       fd_done
fd_isdir:
    mov     w0, #7
    bl      fs_fail
fd_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// fs_mkdir_impl_id: w0=pai x1=nome w2=len -> w0=id/-1 (montado)
fs_mkdir_impl_id:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    1f
    mov     w0, #5
    bl      fs_fail
    b       mk_done
1:  mov     w0, w19
    bl      fs_is_dir_id
    cbnz    w0, 2f
    mov     w0, #7
    bl      fs_fail
    b       mk_done
2:  mov     x0, x20
    mov     w1, w21
    bl      fs_validate_name
    cbnz    w0, mk_done
    mov     w0, w19
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    mk_done
    add     w0, w0, #1
    cmp     w0, #16
    b.le    3f
    mov     w0, #8
    bl      fs_fail
    b       mk_done
3:  mov     w0, w19
    mov     x1, x20
    mov     w2, w21
    bl      fs_find_child
    cbz     x0, 4f
    mov     w0, #3
    bl      fs_fail
    b       mk_done
4:  bl      fs_free_slot
    mov     x22, x0
    cbnz    x22, 5f
    mov     w0, #6
    bl      fs_fail
    b       mk_done
5:  mov     w0, #0
6:  cmp     w0, #64
    b.ge    7f
    strb    wzr, [x22, x0]
    add     w0, w0, #1
    b       6b
7:  mov     w0, #0
8:  cmp     w0, w21
    b.ge    9f
    ldrb    w1, [x20, x0]
    strb    w1, [x22, x0]
    add     w0, w0, #1
    b       8b
9:  str     wzr, [x22, #32]
    str     wzr, [x22, #36]
    str     w19, [x22, #40]
    mov     w0, #1
    str     w0, [x22, #44]
    bl      fs_flush_table_super
    cbnz    w0, mk_done
    mov     x0, x22
    bl      fs_entry_id
mk_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_is_protected_id: w0=id -> w0=1 se pasta da estrutura
// v0.8 (/Sistema, /Usuario e subpastas proprias). Montado.
fs_is_protected_id:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    cbz     w19, 9f
    bl      fs_entry_ptr
    cbz     x0, 9f
    mov     x20, x0
    ldr     w0, [x20, #44]
    cmp     w0, #1
    b.ne    9f                      // so pastas
    // nome na lista protegida?
    ldr     x21, =fs_prot_names
1:  ldr     x0, [x21], #8
    cbz     x0, 9f
    mov     x22, x0
    bl      fs_strlen
    mov     w2, w0
    mov     x0, x20
    mov     x1, x22
    bl      fs_name_eq
    cbz     w0, 1b
    // ancestral raiz tem de ser Sistema ou Usuario
    mov     w19, w19
2:  mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 9f
    ldr     w1, [x0, #40]
    cbz     w1, 3f                  // este e da raiz
    mov     w19, w1
    b       2b
3:  mov     x20, x0
    mov     x0, x20
    ldr     x1, =str_fs_sistema
    mov     w2, #7
    bl      fs_name_eq
    cbnz    w0, 8f
    mov     x0, x20
    ldr     x1, =str_fs_usuario
    mov     w2, #8
    bl      fs_name_eq
    cbnz    w0, 8f
9:  mov     w0, #0
    b       7f
8:  mov     w0, #1
7:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_ensure_lixo -> w0=id de /Sistema/Lixeira ou -1
// (montado, v3). Cria /Sistema se preciso.
fs_ensure_lixo:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #0
    ldr     x1, =str_fs_sistema
    mov     w2, #7
    bl      fs_find_child
    cbnz    x0, 1f
    mov     w0, #0
    ldr     x1, =str_fs_sistema
    mov     w2, #7
    bl      fs_mkdir_impl_id
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0
    b       2f
1:  mov     x19, x0
    ldr     w0, [x19, #44]
    cmp     w0, #1
    b.ne    8f
    mov     x0, x19
    bl      fs_entry_id
    mov     w19, w0
2:  mov     w0, w19
    ldr     x1, =str_fs_lixeira
    mov     w2, #7
    bl      fs_find_child
    cbz     x0, 3f
    mov     x19, x0
    ldr     w0, [x19, #44]
    cmp     w0, #1
    b.ne    8f
    mov     x0, x19
    bl      fs_entry_id
    b       9f
3:  mov     w0, w19
    ldr     x1, =str_fs_lixeira
    mov     w2, #7
    bl      fs_mkdir_impl_id
    b       9f
8:  mov     w0, #3
    bl      fs_fail
9:  ldp     x19, x30, [sp], #16
    ret

// fs_move_impl: x0=origem x1=destino w2=auto_lixo -> w0=0/-1
fs_move_impl:
    stp     x19, x20, [sp, #-144]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // basename destino em sp+80 (32B)
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2                 // auto_lixo
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    1f
    mov     w0, #5
    bl      fs_fail
    b       mv_done
1:  cmp     w0, #3
    b.eq    mv_v3
    // v2: rename literal antigo
    mov     x0, x19
    add     x1, sp, #80
    bl      fs_parse_target         // basename = nome literal
    cmp     w0, #0
    b.lt    mv_done
    add     x0, sp, #80
    bl      fs_strlen
    mov     w2, w0
    mov     w0, #0
    add     x1, sp, #80
    bl      fs_find_child
    cbz     x0, mv_notfound
    mov     x22, x0                 // entrada origem
    mov     x0, x20
    add     x1, sp, #80
    bl      fs_parse_target
    cmp     w0, #0
    b.lt    mv_done
    add     x0, sp, #80
    bl      fs_strlen
    mov     w2, w0
    mov     w0, #0
    add     x1, sp, #80
    bl      fs_find_child
    cbnz    x0, mv_exists
    mov     w0, #0
2:  cmp     w0, #32
    b.ge    3f
    add     x1, sp, #80
    ldrb    w2, [x1, x0]
    strb    w2, [x22, x0]
    add     w0, w0, #1
    b       2b
3:  bl      fs_flush_table_super
    b       mv_done
mv_v3:
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    mv_done
    b.eq    mv_bad                  // mover a raiz
    mov     w22, w0                 // id origem
    mov     x0, x20
    add     x1, sp, #80
    bl      fs_parse_target
    cmp     w0, #0
    b.ge    mv_have_parent
    // compat lixeira: destino ".lixo/<nome>" cria a pasta
    cbz     w21, mv_done
    mov     w0, #0
4:  cmp     w0, #6
    b.ge    5f
    ldrb    w1, [x20, x0]
    ldr     x2, =str_fs_lixo_slash
    ldrb    w2, [x2, x0]
    cmp     w1, w2
    b.ne    mv_done                 // erro original fica
    add     w0, w0, #1
    b       4b
5:  add     x23, x20, #6            // nome dentro da lixeira
    mov     x0, x23
    bl      fs_strlen
    cmp     w0, #1
    b.lt    mv_bad
    cmp     w0, #31
    b.gt    mv_bad
    mov     w24, w0
    mov     w0, #0
6:  cmp     w0, w24
    b.ge    7f
    ldrb    w1, [x23, x0]
    cmp     w1, #'/'
    b.eq    mv_done
    add     x2, sp, #80
    strb    w1, [x2, x0]
    add     w0, w0, #1
    b       6b
7:  add     x2, sp, #80
    strb    wzr, [x2, x0]
    bl      fs_ensure_lixo
    cmp     w0, #0
    b.lt    mv_done
mv_have_parent:
    mov     w23, w0                 // id pai destino
    str     w0, [sp, #112]          // (w23 e reutilizado depois)
    add     x0, sp, #80
    bl      fs_strlen
    mov     w24, w0
    add     x0, sp, #80
    mov     w1, w24
    bl      fs_validate_name
    cbnz    w0, mv_done
    mov     w0, w23
    add     x1, sp, #80
    mov     w2, w24
    bl      fs_find_child
    cbz     x0, mv_no_clash
    bl      fs_entry_id
    cmp     w0, w22
    b.eq    mv_ok                   // mesmo sitio: nada a fazer
    b       mv_exists
mv_no_clash:
    mov     w0, w22
    bl      fs_entry_ptr
    mov     x25, x0                 // entrada origem
    ldr     w0, [x25, #44]
    cbz     w0, mv_depth
    mov     w0, w23
    mov     w1, w22
    bl      fs_is_desc_or_self
    cbz     w0, mv_depth
    mov     w0, #9
    bl      fs_fail
    b       mv_done
mv_depth:
    // profundidade destino + altura da subarvore <= 16
    mov     w0, w23
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    mv_done
    mov     w26, w0
    mov     w0, w22
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    mv_done
    str     w0, [sp, #116]          // profundidade origem
    ldr     x23, =fs_table
    ldr     x0, =fs_slots
    ldr     w24, [x0]
mv_height_loop:
    cbz     w24, mv_apply
    ldrb    w0, [x23]
    cbz     w0, mv_height_next
    mov     x0, x23
    bl      fs_entry_id
    str     w0, [sp, #120]
    mov     w1, w22
    bl      fs_is_desc_or_self
    cbz     w0, mv_height_next
    ldr     w0, [sp, #120]
    bl      fs_depth_id
    cmp     w0, #0
    b.lt    mv_done
    ldr     w1, [sp, #116]
    sub     w0, w0, w1              // altura relativa
    add     w0, w26, w0
    add     w0, w0, #1
    cmp     w0, #16
    b.le    mv_height_next
    mov     w0, #8
    bl      fs_fail
    b       mv_done
mv_height_next:
    add     x23, x23, #64
    sub     w24, w24, #1
    b       mv_height_loop
mv_apply:
    mov     w0, #0
1:  cmp     w0, #32
    b.ge    2f
    add     x1, sp, #80
    ldrb    w2, [x1, x0]
    strb    w2, [x25, x0]
    add     w0, w0, #1
    b       1b
2:  ldr     w0, [sp, #112]
    str     w0, [x25, #40]
    bl      fs_flush_table_super
    b       mv_done
mv_ok:
    mov     w0, #0
    b       mv_done
mv_notfound:
    mov     w0, #2
    bl      fs_fail
    b       mv_done
mv_exists:
    mov     w0, #3
    bl      fs_fail
    b       mv_done
mv_bad:
    mov     w0, #4
    bl      fs_fail
mv_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #144
    ret

// fs_delete_tree_impl: w0=id -> w0=0/-1 (montado). Recursivo;
// recusa raiz e a propria pasta .lixo. Em v2 so ficheiro plano.
fs_delete_tree_impl:
    // frame: regs + array de primeiros blocos (256 x u32)
    sub     sp, sp, #1152
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // blocos em sp+80.. sp+80+1024; temporarios sp+1104..
    mov     w19, w0                 // id alvo
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    1f
    mov     w0, #5
    bl      fs_fail
    b       dt_done
1:  cbz     w19, dt_bad
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, dt_notfound
    mov     x20, x0
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    dt_v3
    // v2: ficheiro plano
    ldr     w21, [x20, #36]
    ldr     w22, [x20, #32]
    add     w22, w22, #511
    lsr     w22, w22, #9
    cbnz    w22, 2f
    mov     w22, #1
2:  strb    wzr, [x20]
    bl      fs_flush_table_super
    cbnz    w0, dt_done
    mov     w0, w21
    mov     w1, w22
    bl      fs_free_contig
    bl      fs_flush_fat_bitmap
    b       dt_done
dt_v3:
    mov     w0, w19
    bl      fs_is_protected_id
    cbnz    w0, dt_bad
    // recusar a propria .lixo (esvaziar = apagar os filhos)
    ldr     w0, [x20, #40]
    cbnz    w0, dt_loop_init
    ldr     w0, [x20, #44]
    cmp     w0, #1
    b.ne    dt_loop_init
    mov     x0, x20
    ldr     x1, =str_fs_lixo
    mov     w2, #5
    bl      fs_name_eq
    cbnz    w0, dt_bad
dt_loop_init:
    mov     w21, #0                 // n cadeias registadas
dt_loop:
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, dt_flush            // alvo ja apagado
    // procurar folha na subarvore
    ldr     x22, =fs_table
    ldr     x0, =fs_slots
    ldr     w23, [x0]
dt_scan:
    cbz     w23, dt_cycle
    ldrb    w0, [x22]
    cbz     w0, dt_scan_next
    mov     x0, x22
    bl      fs_entry_id
    mov     w24, w0
    mov     w1, w19
    bl      fs_is_desc_or_self
    cbz     w0, dt_scan_next
    ldr     w0, [x22, #44]
    cbz     w0, dt_leaf              // ficheiro e folha
    // pasta: folha se nao tiver filhos
    ldr     x25, =fs_table
    ldr     x0, =fs_slots
    ldr     w26, [x0]
dt_child_scan:
    cbz     w26, dt_leaf
    ldrb    w0, [x25]
    cbz     w0, dt_child_next
    ldr     w0, [x25, #40]
    cmp     w0, w24
    b.eq    dt_scan_next            // tem filho: nao e folha
dt_child_next:
    add     x25, x25, #64
    sub     w26, w26, #1
    b       dt_child_scan
dt_scan_next:
    add     x22, x22, #64
    sub     w23, w23, #1
    b       dt_scan
dt_leaf:
    ldr     w0, [x22, #44]
    cbnz    w0, 3f
    ldr     w0, [x22, #36]
    cbz     w0, 3f
    add     x1, sp, #80
    str     w0, [x1, w21, uxtw #2]
    add     w21, w21, #1
3:  strb    wzr, [x22]
    str     wzr, [x22, #40]
    str     wzr, [x22, #44]
    b       dt_loop
dt_flush:
    bl      fs_flush_table_super
    cbnz    w0, dt_done
    mov     w22, #0
4:  cmp     w22, w21
    b.ge    5f
    add     x1, sp, #80
    ldr     w0, [x1, w22, uxtw #2]
    str     w22, [sp, #1104]
    bl      fs_free_chain
    ldr     w22, [sp, #1104]
    add     w22, w22, #1
    b       4b
5:  bl      fs_flush_fat_bitmap
    b       dt_done
dt_bad:
    mov     w0, #4
    bl      fs_fail
    b       dt_done
dt_notfound:
    mov     w0, #2
    bl      fs_fail
    b       dt_done
dt_cycle:
    mov     w0, #8
    bl      fs_fail
dt_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1152
    ret

// fs_trash_impl: x0=caminho -> w0=0/-1 (montado)
fs_trash_impl:
    stp     x19, x20, [sp, #-176]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // nome base sp+64 (32B), candidato sp+96 (32B),
    // destino v2 sp+128 (40B)
    mov     x19, x0
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    1f
    mov     w0, #5
    bl      fs_fail
    b       tr_done
1:  cmp     w0, #3
    b.eq    tr_v3
    // v2: renomear para ".lixo/<nome>" literal
    mov     x0, x19
    bl      fs_strlen
    cmp     w0, #25
    b.gt    tr_bad
    mov     w20, w0
    add     x21, sp, #128
    ldr     x0, =str_fs_lixo_slash
    mov     w1, #0
2:  cmp     w1, #6
    b.ge    3f
    ldrb    w2, [x0, x1]
    strb    w2, [x21, x1]
    add     w1, w1, #1
    b       2b
3:  mov     w1, #0
4:  cmp     w1, w20
    b.ge    5f
    ldrb    w2, [x19, x1]
    add     w3, w1, #6
    strb    w2, [x21, x3]
    add     w1, w1, #1
    b       4b
5:  add     w3, w20, #6
    strb    wzr, [x21, x3]
    mov     x0, x19
    mov     x1, x21
    mov     w2, #0
    bl      fs_move_impl
    b       tr_done
tr_v3:
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    tr_done
    b.eq    tr_bad                  // raiz
    mov     w20, w0                 // id origem
    bl      fs_is_protected_id
    cbnz    w0, tr_bad
    mov     w0, w20
    bl      fs_entry_ptr
    mov     x21, x0
    // recusar a propria .lixo
    ldr     w0, [x21, #40]
    cbnz    w0, 6f
    ldr     w0, [x21, #44]
    cmp     w0, #1
    b.ne    6f
    mov     x0, x21
    ldr     x1, =str_fs_lixo
    mov     w2, #5
    bl      fs_name_eq
    cbnz    w0, tr_bad
6:  // copiar nome base
    mov     w0, #0
7:  cmp     w0, #32
    b.ge    8f
    ldrb    w1, [x21, x0]
    add     x2, sp, #64
    strb    w1, [x2, x0]
    add     w0, w0, #1
    b       7b
8:  bl      fs_ensure_lixo
    cmp     w0, #0
    b.lt    tr_done
    mov     w22, w0                 // id lixeira
    mov     w0, w20
    bl      fs_entry_ptr
    mov     x21, x0
    ldr     w0, [x21, #40]
    cmp     w0, w22
    b.eq    tr_ok                   // ja esta na lixeira
    // candidato = nome base; colisao -> sufixo -2..-9
    mov     w23, #0                 // sufixo (0=sem)
tr_candidate:
    add     x0, sp, #64
    bl      fs_strlen
    mov     w24, w0                 // len base
    cbz     w23, 9f
    cmp     w24, #29
    b.le    9f
    mov     w24, #29
9:  mov     w0, #0
10: cmp     w0, w24
    b.ge    11f
    add     x1, sp, #64
    ldrb    w2, [x1, x0]
    add     x1, sp, #96
    strb    w2, [x1, x0]
    add     w0, w0, #1
    b       10b
11: cbz     w23, 12f
    add     x1, sp, #96
    mov     w2, #'-'
    strb    w2, [x1, x0]
    add     w0, w0, #1
    add     w2, w23, #'0'
    strb    w2, [x1, x0]
    add     w0, w0, #1
12: add     x1, sp, #96
    strb    wzr, [x1, x0]
    str     w0, [sp, #56]           // len candidato
    mov     w0, w22
    add     x1, sp, #96
    ldr     w2, [sp, #56]
    bl      fs_find_child
    cbz     x0, tr_apply
    cbz     w23, 13f
    cmp     w23, #9
    b.ge    tr_exists
    add     w23, w23, #1
    b       tr_candidate
13: mov     w23, #2
    b       tr_candidate
tr_apply:
    mov     w0, w20
    bl      fs_entry_ptr
    mov     x21, x0
    mov     w0, #0
14: cmp     w0, #32
    b.ge    15f
    add     x1, sp, #96
    ldrb    w2, [x1, x0]
    strb    w2, [x21, x0]
    add     w0, w0, #1
    b       14b
15: str     w22, [x21, #40]
    bl      fs_flush_table_super
    b       tr_done
tr_ok:
    mov     w0, #0
    b       tr_done
tr_bad:
    mov     w0, #4
    bl      fs_fail
    b       tr_done
tr_exists:
    mov     w0, #3
    bl      fs_fail
tr_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #176
    ret

// fs_fill_dirent: w0=id x1=out48 -> w0=0/-1 (montado)
fs_fill_dirent:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    cbz     x20, fs_fill_bad
    mov     w0, #0
1:  cmp     w0, #48
    b.ge    2f
    strb    wzr, [x20, x0]
    add     w0, w0, #1
    b       1b
2:  cbz     w19, fs_fill_root
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, fs_fill_notfound
    mov     w1, #0
3:  cmp     w1, #32
    b.ge    4f
    ldrb    w2, [x0, x1]
    strb    w2, [x20, x1]
    add     w1, w1, #1
    b       3b
4:  ldr     w1, [x0, #32]
    str     w1, [x20, #32]
    str     w19, [x20, #36]
    ldr     w1, [x0, #44]
    str     w1, [x20, #40]
    ldr     w1, [x0, #40]
    str     w1, [x20, #44]
    mov     w0, #0
    b       fs_fill_done
fs_fill_root:
    mov     w0, #'/'
    strb    w0, [x20]
    str     wzr, [x20, #32]
    str     wzr, [x20, #36]
    mov     w0, #1
    str     w0, [x20, #40]
    mov     w0, #-1
    str     w0, [x20, #44]
    mov     w0, #0
    b       fs_fill_done
fs_fill_bad:
    mov     w0, #4
    bl      fs_fail
    b       fs_fill_done
fs_fill_notfound:
    mov     w0, #2
    bl      fs_fail
fs_fill_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// Wrappers publicos: limpam fs_last_error, montam, chamam impl.
// ============================================================
.macro FS_PUBLIC_BEGIN
    ldr     x9, =fs_last_error
    str     wzr, [x9]
.endm

// Permissoes de utilizador (users.S users_perm_path) aplicadas
// em todos os wrappers publicos: leitura negada parece "nao
// encontrado" (pasta alheia nem aparece), escrita negada e
// fs_last_error=10. fs_perm_id decide pelos 3 primeiros
// componentes do caminho do id (chega p/ as regras: Sistema,
// usuarios.db, Usuario/<login>); tabela tem de estar montada.
fs_perm_id:                         // w0=id w1=escrita -> w0=1/0
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    cbz     w19, fperm_root
    mov     x21, #0                 // comp1
    mov     x22, #0                 // comp2
    mov     x23, #0                 // comp3
    mov     w24, #0                 // profundidade
fperm_walk:
    cbz     w19, fperm_build
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, fperm_no
    mov     x23, x22
    mov     x22, x21
    mov     x21, x0
    add     w24, w24, #1
    ldr     w19, [x0, #40]          // pai
    b       fperm_walk
fperm_build:
    ldr     x19, =fs_perm_buf
    mov     x0, x19
    mov     x1, x21
    bl      fperm_append
    cbz     x22, fperm_check
    mov     w1, #'/'
    strb    w1, [x0], #1
    mov     x1, x22
    bl      fperm_append
    cbz     x23, fperm_check
    mov     w1, #'/'
    strb    w1, [x0], #1
    mov     x1, x23
    bl      fperm_append
    cmp     w24, #3
    b.le    fperm_check
    mov     w1, #'/'
    strb    w1, [x0], #1
    mov     w1, #'x'
    strb    w1, [x0], #1
fperm_check:
    strb    wzr, [x0]
    mov     x0, x19
    mov     w1, w20
    bl      users_perm_path
    b       fperm_ret
fperm_root:
    ldr     x0, =str_fs_root
    mov     w1, w20
    bl      users_perm_path
    b       fperm_ret
fperm_no:
    mov     w0, #0
fperm_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret
fperm_append:                         // x0=dst x1=entrada -> x0=fim
    mov     w2, #0
1:  cmp     w2, #32
    b.ge    2f
    ldrb    w3, [x1, x2]
    cbz     w3, 2f
    strb    w3, [x0], #1
    add     w2, w2, #1
    b       1b
2:  ret

// fs_perm_dst: destino de mover; ".lixo/..." e permitido a
// quem pode escrever a origem (lixeira partilhada, escondida
// do comum nas listas; restaurar e do admin/guard).
fs_perm_dst:                        // x0=destino -> w0=1/0
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    1f
    add     x19, x19, #1
1:  mov     x0, x19
    ldr     x1, =str_fs_lixo_slash
    mov     w2, #0
2:  cmp     w2, #6
    b.ge    3f
    ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    4f
    add     w2, w2, #1
    b       2b
3:  mov     w0, #1
    b       9f
4:  mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
9:  ldp     x19, x30, [sp], #16
    ret

fs_resolve_path:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_resolve_impl
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldp     x19, x30, [sp], #16
    ret

fs_stat_id:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, 1f
    mov     w0, w19
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, 3f
    mov     w0, w19
    mov     x1, x20
    bl      fs_fill_dirent
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_stat_path:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    2f
    mov     x1, x20
    bl      fs_fill_dirent
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fs_list_dir_impl: w0=id x1=out w2=max -> w0=n escritos
fs_list_dir_impl:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     w0, w19
    bl      fs_is_dir_id
    cbnz    w0, 1f
    // distinguir inexistente de ficheiro
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 2f
    mov     w0, #7
    bl      fs_fail
    b       list_done
2:  mov     w0, #2
    bl      fs_fail
    b       list_done
1:  cmp     w21, #0
    b.le    3f
    cbnz    x20, 3f
    mov     w0, #4
    bl      fs_fail
    b       list_done
3:  ldr     x22, =fs_table
    ldr     x0, =fs_slots
    ldr     w23, [x0]
    mov     w24, #0                 // escritos/contados
list_loop:
    cbz     w23, list_ok
    ldrb    w0, [x22]
    cbz     w0, list_next
    ldr     w0, [x22, #40]
    cmp     w0, w19
    b.ne    list_next
    mov     x0, x22
    bl      fs_entry_id
    mov     w1, #0
    bl      fs_perm_id              // esconder alheio/sistema
    cbz     w0, list_next
    cmp     w21, #0
    b.le    4f                      // max=0: so contar
    cmp     w24, w21
    b.ge    list_ok                 // buffer cheio
    mov     x0, x22
    bl      fs_entry_id
    mov     w1, #48
    mul     w1, w24, w1
    add     x1, x20, w1, uxtw
    bl      fs_fill_dirent
4:  add     w24, w24, #1
list_next:
    add     x22, x22, #64
    sub     w23, w23, #1
    b       list_loop
list_ok:
    mov     w0, w24
list_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

fs_list_dir:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, 1f
    mov     w0, w19
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, 3f
    mov     w0, w19
    mov     x1, x20
    mov     w2, w21
    bl      fs_list_dir_impl
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_list_path:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    2f
    mov     x1, x20
    mov     w2, w21
    bl      fs_list_dir_impl
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_mkdir:
    stp     x19, x20, [sp, #-96]!
    str     x30, [sp, #16]
    // basename em sp+32 (32B)
    mov     x19, x0
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    add     x1, sp, #32
    bl      fs_parse_target
    cmp     w0, #0
    b.lt    2f
    mov     w19, w0
    add     x0, sp, #32
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w19
    add     x1, sp, #32
    bl      fs_mkdir_impl_id
    b       2f
3:  mov     w0, #10
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

fs_mkdir_id:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, 1f
    mov     w0, w19
    mov     w1, #1
    bl      fs_perm_id
    cbz     w0, 4f
    cbz     x20, 3f
    mov     x0, x20
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w19
    mov     x1, x20
    bl      fs_mkdir_impl_id
    b       2f
4:  mov     w0, #10
    bl      fs_fail
    b       2f
3:  mov     w0, #4
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_create_file:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 4f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 4f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.ge    3f                      // ja existe (incl. raiz)
    mov     x0, x19
    mov     x1, x19                 // buffer nao lido (len 0)
    mov     w2, #0
    bl      fs_write_impl
    cbnz    w0, 2f
    mov     x0, x19
    bl      fs_resolve_impl
    b       2f
4:  mov     w0, #10
    bl      fs_fail
    b       2f
3:  mov     w0, #3
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_read_path:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    FS_PUBLIC_BEGIN
        mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    mov     w3, #0
    mov     w4, #1
    bl      fs_read_impl
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_read_at:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    FS_PUBLIC_BEGIN
        mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    mov     w3, w22
    mov     w4, #1
    bl      fs_read_impl
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

fs_read_file:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    FS_PUBLIC_BEGIN
    mov     x0, x19                 // nome simples: fallback
4:  ldrb    w1, [x0], #1           // decide no fr_have_id
    cbz     w1, 5f
    cmp     w1, #'/'
    b.ne    4b
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, 3f
5:  bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    mov     w3, #0
    mov     w4, #0                  // fallback nome base
    bl      fs_read_impl
    b       2f
3:  mov     w0, #2
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_write_path:
fs_write_file:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 4f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 4f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      fs_write_impl
    cbz     w0, 2f
    ldr     x0, =fs_last_error
    ldr     w0, [x0]
    cmp     w0, #5
    b.eq    3f
1:  mov     w0, #1
    b       2f
4:  mov     w0, #10
    ldr     x1, =fs_last_error
    str     w0, [x1]
    mov     w0, #1
    b       2f
3:  mov     w0, #5                  // legado: v1 so leitura
2:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

fs_delete_file:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 1f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 1f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_delete_file_impl
    cbz     w0, 2f
1:  mov     w0, #1
    b       3f
2:  mov     w0, #0
3:  ldp     x19, x30, [sp], #16
    ret

fs_move:
fs_rename_path:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     x0, x20
    bl      fs_perm_dst
    cbz     w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    mov     x1, x20
    mov     w2, #0
    bl      fs_move_impl
    b       2f
3:  mov     w0, #10
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_rename_file:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 1f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 1f
    mov     x0, x20
    bl      fs_perm_dst
    cbz     w0, 1f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    mov     x1, x20
    mov     w2, #1                  // auto-criar .lixo (compat)
    bl      fs_move_impl
    cbz     w0, 2f
1:  mov     w0, #1
    b       3f
2:  mov     w0, #0
3:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

fs_delete_tree:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #0
    b.lt    2f
    bl      fs_delete_tree_impl
    b       2f
3:  mov     w0, #10
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldp     x19, x30, [sp], #16
    ret

fs_delete_tree_id:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, 1f
    mov     w0, w19
    mov     w1, #1
    bl      fs_perm_id
    cbz     w0, 3f
    mov     w0, w19
    ldr     x1, =fs_scratch
    mov     w2, #512
    bl      fs_path_of              // w0=comprimento
    ldr     x0, =fs_last_error
    ldr     w0, [x0]
    cbnz    w0, 3f
    ldr     x0, =fs_scratch
    bl      fs_immutable_path
    cbnz    w0, 3f
    mov     w0, w19
    bl      fs_delete_tree_impl
    b       2f
3:  mov     w0, #10
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldp     x19, x30, [sp], #16
    ret

fs_trash_path:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, 3f
    mov     x0, x19
    bl      fs_immutable_path
    cbnz    w0, 3f
    bl      fs_mount
    cbnz    w0, 1f
    mov     x0, x19
    bl      fs_trash_impl
    b       2f
3:  mov     w0, #10
    bl      fs_fail
    b       2f
1:  mov     w0, #-1
2:  ldp     x19, x30, [sp], #16
    ret

fs_space_info:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, space_fail
    cbz     x19, space_bad
    bl      fs_managed_limit
    mov     w20, w0                 // total blocos
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.lt    space_v1
    // usados pelo bitmap
    mov     w21, #0
    mov     w22, #0
1:  cmp     w22, w20
    b.ge    space_fill
    mov     w0, w22
    bl      fs_bmp_test
    add     w21, w21, w0
    add     w22, w22, #1
    b       1b
space_v1:
    ldr     x0, =part2_sectors
    ldr     w20, [x0]
    cmp     w20, #65536
    b.le    2f
    mov     w20, #65536
2:  ldr     x0, =fs_data_start
    ldr     w21, [x0]
    ldr     x22, =fs_table
    ldr     x0, =fs_slots
    ldr     w22, [x0]
    ldr     x0, =fs_table
    str     x0, [sp, #40]
3:  cbz     w22, space_fill
    ldr     x0, [sp, #40]
    ldrb    w1, [x0]
    cbz     w1, 4f
    ldr     w1, [x0, #32]
    add     w1, w1, #511
    lsr     w1, w1, #9
    cbnz    w1, 5f
    mov     w1, #1
5:  add     w21, w21, w1
4:  ldr     x0, [sp, #40]
    add     x0, x0, #64
    str     x0, [sp, #40]
    sub     w22, w22, #1
    b       3b
space_fill:
    cmp     w21, w20
    b.le    6f
    mov     w21, w20
6:  lsl     w0, w20, #9
    str     w0, [x19]
    lsl     w0, w21, #9
    str     w0, [x19, #4]
    sub     w0, w20, w21
    lsl     w0, w0, #9
    str     w0, [x19, #8]
    bl      fs_count_used
    str     w0, [x19, #12]
    ldr     x0, =fs_slots
    ldr     w0, [x0]
    str     w0, [x19, #16]
    ldr     x0, =fs_version
    ldr     w0, [x0]
    str     w0, [x19, #20]
    mov     w0, #512
    str     w0, [x19, #24]
    str     wzr, [x19, #28]
    mov     w0, #0
    b       space_done
space_bad:
    mov     w0, #4
    bl      fs_fail
    b       space_done
space_fail:
    mov     w0, #-1
space_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

fs_parent_of:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, 1f
    mov     w0, w19
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, 1f
    cbz     w19, 1f                 // raiz: pai -1 (sem erro)
    mov     w0, w19
    bl      fs_entry_ptr
    cbz     x0, 2f
    ldr     w0, [x0, #40]
    b       3f
2:  mov     w0, #2
    bl      fs_fail
    b       3f
1:  mov     w0, #-1
3:  ldp     x19, x30, [sp], #16
    ret

// fs_path_of: w0=id x1=buf w2=max -> w0=bytes/-1
fs_path_of:
    stp     x19, x20, [sp, #-160]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // ids recolhidos em sp+48 (16 x u32)
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, path_fail
    mov     w0, w19
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, path_notfound
    cbz     x20, path_bad
    cmp     w21, #2
    b.lt    path_bad
    cbz     w19, path_root
    mov     w22, #0                 // n ids
    mov     w0, w19
path_collect:
    cbz     w0, path_build
    cmp     w22, #16
    b.ge    path_deep
    add     x1, sp, #48
    str     w0, [x1, w22, uxtw #2]
    add     w22, w22, #1
    bl      fs_entry_ptr
    cbz     x0, path_notfound
    ldr     w0, [x0, #40]
    b       path_collect
path_build:
    mov     w0, #0                  // pos escrita
    str     w0, [sp, #40]
    // percorrer ids ao contrario
    sub     w22, w22, #1
path_part:
    cmp     w22, #0
    b.lt    path_finish
    add     x1, sp, #48
    ldr     w0, [x1, w22, uxtw #2]
    bl      fs_entry_ptr
    cbz     x0, path_notfound
    str     x0, [sp, #112]          // entrada (alem dos ids)
    ldr     w1, [sp, #40]
    add     w2, w1, #1
    cmp     w2, w21
    b.ge    path_bad                // sem espaco p/ '/' + NUL
    mov     w3, #'/'
    strb    w3, [x20, x1]
    add     w1, w1, #1
    str     w1, [sp, #40]
    mov     w3, #0
1:  cmp     w3, #32
    b.ge    2f
    ldr     x0, [sp, #112]
    ldrb    w4, [x0, x3]
    cbz     w4, 2f
    ldr     w1, [sp, #40]
    add     w2, w1, #1
    cmp     w2, w21
    b.ge    path_bad
    strb    w4, [x20, x1]
    add     w1, w1, #1
    str     w1, [sp, #40]
    add     w3, w3, #1
    b       1b
2:  sub     w22, w22, #1
    b       path_part
path_finish:
    ldr     w0, [sp, #40]
    strb    wzr, [x20, x0]
    b       path_done
path_root:
    mov     w0, #'/'
    strb    w0, [x20]
    strb    wzr, [x20, #1]
    mov     w0, #1
    b       path_done
path_bad:
    mov     w0, #4
    bl      fs_fail
    b       path_done
path_deep:
    mov     w0, #8
    bl      fs_fail
    b       path_done
path_notfound:
    mov     w0, #2
    bl      fs_fail
    b       path_done
path_fail:
    mov     w0, #-1
path_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #160
    ret

// cmd_write: "write <caminho> <texto>" em line_buffer
cmd_write:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    ldr     x19, =line_buffer
    add     x19, x19, #6
    mov     x20, x19
1:  ldrb    w0, [x20]
    cbz     w0, write_usage
    cmp     w0, #' '
    b.eq    2f
    add     x20, x20, #1
    b       1b
2:  strb    wzr, [x20]
    add     x20, x20, #1
    mov     x0, x20
    mov     w21, #0
3:  ldrb    w1, [x0, x21]
    cbz     w1, 4f
    add     w21, w21, #1
    b       3b
4:  mov     w1, #10
    strb    w1, [x20, x21]
    add     w21, w21, #1
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      fs_write_file
    cbz     w0, 5f
    cmp     w0, #5
    b.eq    write_v1
    ldr     x0, =msg_fs_write_err
    bl      print_string
    b       write_done
write_v1:
    ldr     x0, =msg_fs_v1
    bl      print_string
    b       write_done
5:  ldr     x0, =msg_fs_written
    bl      print_string
    b       write_done
write_usage:
    ldr     x0, =msg_fs_write_usage
    bl      print_string
write_done:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// cmd_rm: "rm <caminho>" (ficheiro; pastas via UI/fs_delete_tree)
cmd_rm:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =line_buffer
    add     x0, x0, #3
    bl      fs_delete_file
    cbz     w0, 1f
    ldr     x0, =msg_fs_rm_err
    bl      print_string
    b       2f
1:  ldr     x0, =msg_fs_removed
    bl      print_string
2:  ldp     x29, x30, [sp], #16
    ret

// cmd_sdtest: escreve+rele bloco reservado alem da area gerida
// (offset 70000 da particao 2). Recusa se a particao ou a area
// gerida do PiOSFS chegarem la.
cmd_sdtest:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      fs_mount
    cbnz    w0, sdtest_err
    ldr     x0, =part2_sectors
    ldr     w0, [x0]
    ldr     w1, =70001
    cmp     w0, w1
    b.le    sdtest_small
    ldr     x0, =fs_total_blocks
    ldr     w0, [x0]
    ldr     w1, =70000
    cmp     w0, w1
    b.gt    sdtest_small
    ldr     x0, =part2_lba
    ldr     w19, [x0]
    ldr     w0, =70000
    add     w19, w19, w0
    ldr     x0, =sector_buf
    mov     w1, #0
1:  cmp     w1, #512
    b.ge    2f
    and     w2, w1, #0xFF
    mov     w3, #0xA5
    eor     w2, w2, w3
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       1b
2:  mov     x0, x19
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_write_blocks
    cbnz    w0, sdtest_err
    mov     x0, x19
    mov     w1, #1
    ldr     x2, =fs_scratch
    bl      sd_read_blocks
    cbnz    w0, sdtest_err
    ldr     x0, =fs_scratch
    mov     w1, #0
3:  cmp     w1, #512
    b.ge    4f
    and     w2, w1, #0xFF
    mov     w3, #0xA5
    eor     w2, w2, w3
    ldrb    w3, [x0, x1]
    cmp     w2, w3
    b.ne    sdtest_mismatch
    add     w1, w1, #1
    b       3b
4:  ldr     x0, =msg_sdtest_ok
    bl      print_string
    b       sdtest_done
sdtest_mismatch:
    ldr     x0, =msg_sdtest_bad
    bl      print_string
    b       sdtest_done
sdtest_small:
    ldr     x0, =msg_sdtest_small
    bl      print_string
    b       sdtest_done
sdtest_err:
    ldr     x0, =msg_sdtest_err
    bl      print_string
sdtest_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.section .rodata,"a",@progbits
msg_fs_written: .asciz "FS: arquivo salvo.\n"
msg_fs_write_err: .asciz "FS: erro ao salvar (SD/sem espaco/tabela cheia).\n"
msg_fs_v1:      .asciz "FS: imagem v1 e so leitura; recria/converte com tools/mkfs.py (v3).\n"
msg_fs_write_usage: .asciz "Uso: write <caminho> <texto>\n"
msg_fs_removed: .asciz "FS: arquivo excluido.\n"
msg_fs_rm_err:  .asciz "FS: nao foi possivel apagar (existe? e pasta? v2/v3?).\n"
msg_sdtest_ok:  .asciz "sdtest OK: escrita+leitura do bloco reservado conferem.\n"
msg_sdtest_bad: .asciz "sdtest FALHOU: dados relidos diferem.\n"
msg_sdtest_small: .asciz "sdtest recusado: particao/area gerida chega ao bloco reservado.\n"
msg_sdtest_err: .asciz "sdtest: erro de SD/FS.\n"

.section .text,"ax",@progbits
.align 2
// ============================================================
// fs_copy_path: x0=origem x1=destino -> w0=0/-1 (v0.7)
// Copia um arquivo bloco a bloco (streaming, sem limite de
// tamanho alem do espaco livre): le cada bloco da origem
// para sector_buf e grava no bloco correspondente do destino
// (cadeia FAT em v3, contiguo em v2). Destino nao pode
// existir (erro 3); pasta nao copia (erro 7); v1 erro 5.
// Ordem anti-corrupcao igual a fs_write_impl: dados ->
// bitmap/FAT -> tabela/superbloco.
// ============================================================
fs_copy_path:
    stp     x19, x20, [sp, #-160]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                // origem
    mov     x20, x1                // destino
    FS_PUBLIC_BEGIN
    mov     x0, x19
    mov     w1, #0
    bl      users_perm_path
    cbz     w0, fcp_perm
    mov     x0, x20
    mov     w1, #1
    bl      users_perm_path
    cbz     w0, fcp_perm
    bl      fs_mount
    cbnz    w0, fcp_fail
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    1f
    mov     w0, #5
    bl      fs_fail
    b       fcp_done
1:  mov     x0, x19
    bl      fs_resolve_impl
    cmp     w0, #1
    b.lt    fcp_done               // -1 ou raiz
    bl      fs_entry_ptr
    cbz     x0, fcp_notfound
    mov     x21, x0                // entrada origem
    ldr     w0, [x21, #44]
    cbnz    w0, fcp_isdir
    ldr     w22, [x21, #32]        // tamanho
    ldr     w23, [x21, #36]        // primeiro bloco origem
    // destino: pai + basename em sp+96
    mov     x0, x20
    add     x1, sp, #96
    bl      fs_parse_target
    cmp     w0, #0
    b.lt    fcp_done
    mov     w24, w0                // pai destino
    add     x0, sp, #96
    bl      fs_strlen
    mov     w2, w0
    mov     w0, w24
    add     x1, sp, #96
    bl      fs_find_child
    cbnz    x0, fcp_exists
    bl      fs_free_slot
    cbz     x0, fcp_nospace
    mov     x25, x0                // entrada destino
    // blocos precisos
    add     w26, w22, #511
    lsr     w26, w26, #9
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    2f
    cbnz    w26, 2f
    mov     w26, #1                // v2: minimo 1 bloco
2:  mov     w27, #0                // primeiro bloco destino
    cbz     w26, fcp_entry
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    3f
    mov     w0, w26
    bl      fs_alloc_chain
    cmp     w0, #0
    b.lt    fcp_done
    mov     w27, w0
    b       fcp_data
3:  mov     w0, w26
    bl      fs_alloc
    cmp     w0, #0
    b.lt    fcp_nospace
    mov     w27, w0
fcp_data:
    str     w23, [sp, #128]        // bloco origem atual
    str     w27, [sp, #132]        // bloco destino atual
    mov     w28, #0                // i
fcp_loop:
    cmp     w28, w26
    b.ge    fcp_entry
    // ler bloco origem (zeros se origem vazia em v3)
    ldr     x2, =sector_buf
    mov     w3, #0
4:  cmp     w3, #512
    b.ge    5f
    strb    wzr, [x2, x3]
    add     w3, w3, #1
    b       4b
5:  ldr     w0, [sp, #128]
    cbz     w0, 6f
    ldr     x1, =part2_lba
    ldr     w1, [x1]
    add     w0, w0, w1
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, fcp_io_fail
6:  ldr     x0, =part2_lba
    ldr     w0, [x0]
    ldr     w1, [sp, #132]
    add     w0, w0, w1
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_write_blocks
    cbnz    w0, fcp_io_fail
    // avancar blocos
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    7f
    ldr     w0, [sp, #128]
    cbz     w0, 8f
    bl      fs_fat_get
    str     w0, [sp, #128]
8:  ldr     w0, [sp, #132]
    bl      fs_fat_get
    str     w0, [sp, #132]
    b       9f
7:  ldr     w0, [sp, #128]
    add     w0, w0, #1
    str     w0, [sp, #128]
    ldr     w0, [sp, #132]
    add     w0, w0, #1
    str     w0, [sp, #132]
9:  add     w28, w28, #1
    b       fcp_loop
fcp_entry:
    mov     w0, #0
1:  cmp     w0, #64
    b.ge    2f
    strb    wzr, [x25, x0]
    add     w0, w0, #1
    b       1b
2:  mov     w0, #0
3:  cmp     w0, #32
    b.ge    4f
    add     x1, sp, #96
    ldrb    w2, [x1, x0]
    strb    w2, [x25, x0]
    add     w0, w0, #1
    b       3b
4:  str     w22, [x25, #32]
    str     w27, [x25, #36]
    str     w24, [x25, #40]
    str     wzr, [x25, #44]
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    5f
    mov     w0, w27
    mov     w1, w26
    bl      fs_mark_contig
5:  bl      fs_flush_fat_bitmap
    cbnz    w0, fcp_done
    bl      fs_flush_table_super
    cbnz    w0, fcp_done
    mov     w0, #0
    b       fcp_done
fcp_io_fail:
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    fcp_fail
    mov     w0, w27
    bl      fs_free_chain
    b       fcp_fail
fcp_notfound:
    mov     w0, #2
    bl      fs_fail
    b       fcp_done
fcp_isdir:
    mov     w0, #7
    bl      fs_fail
    b       fcp_done
fcp_exists:
    mov     w0, #3
    bl      fs_fail
    b       fcp_done
fcp_nospace:
    mov     w0, #6
    bl      fs_fail
    b       fcp_done
fcp_perm:
    mov     w0, #10
    bl      fs_fail
    b       fcp_done
fcp_fail:
    mov     w0, #-1
fcp_done:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #160
    ret

// fs_stats: x0=out[8] palavras: arquivos, pastas, bytes,
// bytes .pia, bytes imagens, bytes audio, bytes video,
// bytes documentos. Contagem real da tabela PiOSFS.
fs_stats:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w0, #0
1:  cmp     w0, #32
    b.ge    2f
    strb    wzr, [x19, x0]
    add     w0, w0, #1
    b       1b
2:  FS_PUBLIC_BEGIN
    bl      fs_mount
    cbnz    w0, 9f
    ldr     x20, =fs_table
    ldr     x0, =fs_slots
    ldr     w21, [x0]
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    9f
    mov     w0, #64
    mul     w0, w22, w0
    add     x0, x20, w0, uxtw       // entrada
    ldrb    w1, [x0]
    cbz     w1, 8f
    ldr     w1, [x0, #44]           // tipo
    cmp     w1, #1
    b.ne    2f
    ldr     w1, [x19, #4]
    add     w1, w1, #1
    str     w1, [x19, #4]
    b       8f
2:  ldr     w1, [x19]
    add     w1, w1, #1
    str     w1, [x19]
    ldr     w2, [x0, #32]           // tamanho
    ldr     w1, [x19, #8]
    add     w1, w1, w2
    str     w1, [x19, #8]
    str     x0, [sp, #40]
    str     w2, [sp, #48]
    bl      fs_stats_cat            // x0=nome -> w0=cat 0..4
    ldr     w2, [sp, #48]
    cmp     w0, #0
    b.lt    8f
    mov     w1, #12
    add     w1, w1, w0, lsl #2
    ldr     w3, [x19, x1]
    add     w3, w3, w2
    str     w3, [x19, x1]
8:  add     w22, w22, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_stats_cat: x0=nome -> 0 pia 1 imagem 2 audio 3 video
// 4 documento, -1 outro (extensao, maiusculas ignoradas)
fs_stats_cat:
    mov     x1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     x1, x1, #1
    b       1b
2:  cmp     x1, #4
    b.lt    9f
    add     x0, x0, x1
    sub     x0, x0, #4              // ultimos 4
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.ne    3f
    ldrb    w2, [x0, #1]
    orr     w2, w2, #32
    cmp     w2, #'p'
    b.ne    3f
    mov     w0, #0
    ret
3:  // .png .jpg .bmp .gif -> imagem (testa 2a letra)
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.ne    9f
    ldrb    w2, [x0, #1]
    orr     w2, w2, #32
    cmp     w2, #'p'
    b.eq    4f
    cmp     w2, #'j'
    b.eq    4f
    cmp     w2, #'b'
    b.eq    4f
    cmp     w2, #'g'
    b.eq    4f
    cmp     w2, #'m'
    b.eq    5f
    cmp     w2, #'w'
    b.eq    5f
    cmp     w2, #'f'
    b.eq    5f
    cmp     w2, #'a'
    b.eq    6f
    cmp     w2, #'t'
    b.eq    7f
    cmp     w2, #'e'
    b.eq    7f
    cmp     w2, #'c'
    b.eq    7f
    b       9f
4:  mov     w0, #1
    ret
5:  // mp3/wav/flac audio; mp4/mov video: 3a letra
    ldrb    w2, [x0, #2]
    orr     w2, w2, #32
    cmp     w2, #'p'
    b.ne    8f
    ldrb    w2, [x0, #3]
    cmp     w2, #'4'
    b.eq    6f
8:  mov     w0, #2
    ret
6:  mov     w0, #3
    ret
7:  mov     w0, #4
    ret
9:  mov     w0, #-1
    ret
