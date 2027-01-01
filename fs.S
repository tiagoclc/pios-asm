.section .text,"ax",@progbits
// ============================================================
// PiOSFS - sistema de ficheiros simples, leitura e escrita,
// particao 2. v1 (PIOSFS01) so leitura; v2 (PIOSFS02) com
// bitmap de blocos permite criar/sobrescrever/apagar.
// Layout (blocos de 512 bytes, relativos ao inicio da particao):
//   bloco 0      superbloco: magic "PIOSFS01" (8 bytes),
//                u32 versao @8, u32 n_ficheiros @12,
//                u32 table_lba @16, u32 table_blocks @20,
//                u32 data_start @24
//   table_lba..  tabela: entradas de 64 bytes:
//                nome[32] NUL-terminado, u32 tamanho @32,
//                u32 start_lba (relativo) @36, resto reservado
//   dados        conteudo contiguo de cada ficheiro
// Imagens criadas no PC com tools/mkfs.py.
// ============================================================

.equ FS_MAX_TABLE_BLOCKS, 8

// fs_mount: le MBR (silencioso quanto a part2) + superbloco +
// tabela. Devolve w0=0 ok.
fs_mount:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    // garantir part2_lba: ler bloco 0 sem imprimir
    mov     x0, #0
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, fs_mount_fail
    ldr     x19, =sector_buf
    ldrb    w0, [x19, #510]
    cmp     w0, #0x55
    b.ne    fs_mount_fail
    // entrada 2: offset 446+16=462; tipo @+4, lba @+8
    add     x0, x19, #462
    ldrb    w2, [x0, #4]            // tipo (w2: nao destruir x0)
    cbz     w2, fs_mount_fail
    ldr     w0, [x0, #8]
    ldr     x1, =part2_lba
    str     w0, [x1]
    mov     w20, w0
    add     x0, x19, #462
    ldr     w0, [x0, #12]
    ldr     x1, =part2_sectors
    str     w0, [x1]
    // superbloco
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
    b.ne    fs_mount_badmagic
    mov     w0, #2
    b       fs_mount_ver
fs_mount_v1:
    mov     w0, #1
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
    cmp     w0, #16
    b.le    1f
    mov     w0, #16
1:  ldr     x1, =fs_bitmap_blocks
    str     w0, [x1]
    ldr     w0, [x19, #12]
    ldr     x1, =fs_file_count
    str     w0, [x1]
    ldr     w0, [x19, #16]
    ldr     x1, =fs_table_lba
    str     w0, [x1]
    ldr     w0, [x19, #20]
    cmp     w0, #FS_MAX_TABLE_BLOCKS
    b.le    1f
    mov     w0, #FS_MAX_TABLE_BLOCKS
1:  ldr     x1, =fs_table_blocks
    str     w0, [x1]
    // ler tabela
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
    // slots da tabela: v2 = table_blocks*8, v1 = n_ficheiros
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    1f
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
    b.ne    3f
    ldr     x0, =part2_lba
    ldr     w0, [x0]
    ldr     x1, =fs_bitmap_lba
    ldr     w1, [x1]
    add     x0, x0, x1
    ldr     x1, =fs_bitmap_blocks
    ldr     w1, [x1]
    cbz     w1, fs_mount_fail
    ldr     x2, =fs_bitmap
    bl      sd_read_blocks
    cbnz    w0, fs_mount_fail
3:  mov     w0, #0
    b       fs_mount_done
fs_mount_badmagic:
    mov     w0, #2
    b       fs_mount_done
fs_mount_fail:
    mov     w0, #1
fs_mount_done:
    ldr     x30, [sp, #16]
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
    add     w21, w21, #1
    mov     x0, x19
    bl      print_string            // nome
    ldr     x0, =msg_fs_tab
    bl      print_string
    ldr     w0, [x19, #32]          // tamanho
    bl      print_dec
    ldr     x0, =msg_fs_bytes
    bl      print_string
ls_next:
    add     x19, x19, #64
    sub     w20, w20, #1
    b       ls_loop
ls_check_empty:
    cbnz    w21, ls_done
ls_empty:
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

// cmd_cat: nome em line_buffer+4
cmd_cat:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      fs_mount
    cbnz    w0, cat_err
    ldr     x19, =fs_table
    ldr     x0, =fs_slots
    ldr     w20, [x0]
cat_find:
    cbz     w20, cat_notfound
    mov     x0, x19
    ldr     x1, =line_buffer
    add     x1, x1, #4
    bl      strcmp
    cbz     w0, cat_found
    add     x19, x19, #64
    sub     w20, w20, #1
    b       cat_find
cat_found:
    ldr     w21, [x19, #32]         // tamanho restante
    ldr     w22, [x19, #36]         // lba relativo
cat_block:
    cbz     w21, cat_done
    ldr     x0, =part2_lba
    ldr     w0, [x0]
    add     x0, x0, x22
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, cat_read_err
    // imprimir min(512, restante) bytes imprimiveis
    mov     w0, #512
    cmp     w21, w0
    b.ge    1f
    mov     w0, w21
1:  mov     w20, w0                 // bytes neste bloco
    ldr     x19, =sector_buf
    mov     w1, #0
cat_byte:
    cmp     w1, w20
    b.ge    cat_next_block
    ldrb    w0, [x19, x1]
    cmp     w0, #'\n'
    b.eq    cat_print
    cmp     w0, #'\t'
    b.eq    cat_print
    cmp     w0, #32
    b.lt    cat_dot
    cmp     w0, #126
    b.gt    cat_dot
    b       cat_print
cat_dot:
    mov     w0, #'.'
cat_print:
    stp     x1, x2, [sp, #-16]!
    bl      putc
    ldp     x1, x2, [sp], #16
    add     w1, w1, #1
    b       cat_byte
cat_next_block:
    sub     w21, w21, w20
    add     w22, w22, #1
    b       cat_block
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
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

.section .rodata,"a",@progbits
msg_fs_fail:    .asciz "FS: nao foi possivel ler a particao 2 (SD/MBR).\n"
msg_fs_magic:   .asciz "FS: superbloco PiOSFS nao encontrado na particao 2.\n"
msg_fs_empty:   .asciz "(sem ficheiros)\n"
msg_fs_tab:     .asciz "  "
msg_fs_bytes:   .asciz " bytes\n"
msg_fs_notfound: .asciz "FS: ficheiro nao encontrado.\n"
msg_fs_readerr: .asciz "FS: erro de leitura do SD.\n"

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
fs_bitmap:      .space 16*512

.section .text,"ax",@progbits
// ============================================================
// PiOSFS v2 escrita. Ordem anti-corrupcao: 1) dados nos blocos
// novos, 2) tabela, 3) bitmap, 4) superbloco (contagem).
// Blocos antigos so sao libertados no bitmap depois de a
// tabela ja apontar para os novos. Queda de energia a meio
// pode vazar blocos (bitmap) mas nao deve partir ficheiros.
// ============================================================

// fs_find: x0=nome -> x0=entrada ou 0 (apos fs_mount)
fs_find:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    ldr     x20, =fs_table
    ldr     x0, =fs_slots
    ldr     w21, [x0]
1:  cbz     w21, 9f
    ldrb    w0, [x20]
    cbz     w0, 2f
    mov     x0, x20
    mov     x1, x19
    bl      strcmp
    cbz     w0, 3f
2:  add     x20, x20, #64
    sub     w21, w21, #1
    b       1b
3:  mov     x0, x20
    b       8f
9:  mov     x0, #0
8:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bitmap helpers: bloco b -> byte b/8, bit b%8 (1=usado)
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

// fs_alloc: w0=n_blocos -> w0=lba relativo ou -1 (contiguo)
fs_alloc:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0                 // precisos
    ldr     x0, =fs_data_start
    ldr     w20, [x0]               // candidato
    ldr     x0, =fs_total_blocks
    ldr     w21, [x0]               // limite
    cmp     w21, #65536
    b.le    1f
    mov     w21, #65536
1:  add     w0, w20, w19
    cmp     w0, w21
    b.gt    alloc_fail
    mov     w22, #0                 // i no run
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
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_write_table_bitmap_super: grava tabela, bitmap, superbloco
fs_flush_meta:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =part2_lba
    ldr     w19, [x0]
    ldr     x0, =fs_table_lba
    ldr     w0, [x0]
    add     x0, x19, x0
    ldr     x1, =fs_table_blocks
    ldr     w1, [x1]
    ldr     x2, =fs_table
    bl      sd_write_blocks
    cbnz    w0, 9f
    ldr     x0, =fs_bitmap_lba
    ldr     w0, [x0]
    add     x0, x19, x0
    ldr     x1, =fs_bitmap_blocks
    ldr     w1, [x1]
    ldr     x2, =fs_bitmap
    bl      sd_write_blocks
    cbnz    w0, 9f
    // superbloco: reler, atualizar contagem, gravar
    mov     x0, x19
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, 9f
    // contar entradas usadas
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
2:  ldr     x0, =sector_buf
    str     w2, [x0, #12]
    ldr     x1, =fs_file_count
    str     w2, [x1]
    mov     x0, x19
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_write_blocks
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// fs_write_file: x0=nome x1=buffer w2=tamanho -> w0=0 ok
fs_write_file:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // nome
    mov     x20, x1                 // buffer
    mov     w21, w2                 // tamanho
    bl      fs_mount
    cbnz    w0, fw_fail
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    fw_v1
    // blocos precisos
    add     w22, w21, #511
    lsr     w22, w22, #9
    cbnz    w22, 1f
    mov     w22, #1
1:  mov     w0, w22
    bl      fs_alloc
    cmp     w0, #0
    b.lt    fw_fail
    mov     w23, w0                 // lba novo
    // 1) gravar dados
    mov     w24, #0                 // bloco i
fw_data_loop:
    cmp     w24, w22
    b.ge    fw_data_done
    mov     w0, #512
    mul     w0, w24, w0
    cmp     w0, w21
    b.ge    fw_pad_only
    sub     w1, w21, w0             // restantes
    cmp     w1, #512
    b.ge    fw_full_block
    // bloco parcial: copiar para sector_buf com zeros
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
    add     w0, w0, w23
    add     w0, w0, w24
    mov     w1, #1
    // x2 ja aponta para os dados
    bl      sd_write_blocks
    cbnz    w0, fw_fail
    add     w24, w24, #1
    b       fw_data_loop
fw_data_done:
    // encontrar entrada existente ou livre
    mov     x0, x19
    bl      fs_find
    mov     x25, x0
    mov     w26, #0                 // lba antigo
    mov     w24, #0                 // blocos antigos
    cbz     x25, fw_new_entry
    ldr     w26, [x25, #36]
    ldr     w24, [x25, #32]
    add     w24, w24, #511
    lsr     w24, w24, #9
    cbnz    w24, fw_update_entry
    mov     w24, #1
    b       fw_update_entry
fw_new_entry:
    ldr     x25, =fs_table
    ldr     x0, =fs_slots
    ldr     w1, [x0]
1:  cbz     w1, fw_fail             // tabela cheia
    ldrb    w0, [x25]
    cbz     w0, fw_update_entry
    add     x25, x25, #64
    sub     w1, w1, #1
    b       1b
fw_update_entry:
    // limpar entrada e escrever nome/tamanho/lba
    mov     w0, #0
1:  cmp     w0, #64
    b.ge    2f
    strb    wzr, [x25, x0]
    add     w0, w0, #1
    b       1b
2:  mov     w0, #0
3:  cmp     w0, #31
    b.ge    4f
    ldrb    w1, [x19, x0]
    cbz     w1, 4f
    strb    w1, [x25, x0]
    add     w0, w0, #1
    b       3b
4:  str     w21, [x25, #32]
    str     w23, [x25, #36]
    // bitmap: marcar novos, libertar antigos
    mov     w0, #0
5:  cmp     w0, w22
    b.ge    6f
    add     w0, w23, w0
    mov     w1, #1
    // guardar contador
    str     w0, [sp, #72]
    bl      fs_bmp_set
    ldr     w0, [sp, #72]
    sub     w0, w0, w23
    add     w0, w0, #1
    b       5b
6:  cbz     w26, fw_flush
    mov     w0, #0
7:  cmp     w0, w24
    b.ge    fw_flush
    add     w0, w26, w0
    mov     w1, #0
    str     w0, [sp, #72]
    bl      fs_bmp_set
    ldr     w0, [sp, #72]
    sub     w0, w0, w26
    add     w0, w0, #1
    b       7b
fw_flush:
    bl      fs_flush_meta
    cbnz    w0, fw_fail
    mov     w0, #0
    b       fw_done
fw_v1:
    mov     w0, #5
    b       fw_done
fw_fail:
    mov     w0, #1
fw_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// fs_read_file: x0=nome x1=buffer w2=max -> w0=bytes ou -1
fs_read_file:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      fs_mount
    cbnz    w0, fr_fail
    mov     x0, x19
    bl      fs_find
    cbz     x0, fr_fail
    ldr     w22, [x0, #32]          // tamanho
    ldr     w23, [x0, #36]          // lba
    cmp     w22, w21
    b.le    1f
    mov     w22, w21
1:  mov     w24, #0                 // lidos
fr_loop:
    cmp     w24, w22
    b.ge    fr_done
    ldr     x0, =part2_lba
    ldr     w0, [x0]
    add     w0, w0, w23
    mov     w1, #1
    ldr     x2, =sector_buf
    bl      sd_read_blocks
    cbnz    w0, fr_fail
    sub     w0, w22, w24
    cmp     w0, #512
    b.le    2f
    mov     w0, #512
2:  ldr     x1, =sector_buf
    add     x2, x20, w24, uxtw
    mov     w3, #0
3:  cmp     w3, w0
    b.ge    4f
    ldrb    w4, [x1, x3]
    strb    w4, [x2, x3]
    add     w3, w3, #1
    b       3b
4:  add     w24, w24, w0
    add     w23, w23, #1
    b       fr_loop
fr_done:
    mov     w0, w22
    b       fr_ret
fr_fail:
    mov     w0, #-1
fr_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// fs_delete_file: x0=nome -> w0=0 ok
fs_delete_file:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    bl      fs_mount
    cbnz    w0, fd_fail
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    fd_fail
    mov     x0, x19
    bl      fs_find
    cbz     x0, fd_fail
    mov     x20, x0
    ldr     w21, [x20, #36]
    ldr     w22, [x20, #32]
    add     w22, w22, #511
    lsr     w22, w22, #9
    cbnz    w22, 1f
    mov     w22, #1
1:  strb    wzr, [x20]              // nome vazio = livre
    mov     w0, #0
2:  cmp     w0, w22
    b.ge    3f
    add     w0, w21, w0
    mov     w1, #0
    str     w0, [sp, #40]
    bl      fs_bmp_set
    ldr     w0, [sp, #40]
    sub     w0, w0, w21
    add     w0, w0, #1
    b       2b
3:  bl      fs_flush_meta
    cbnz    w0, fd_fail
    mov     w0, #0
    b       fd_done
fd_fail:
    mov     w0, #1
fd_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_rename_file: x0=nome antigo x1=nome novo -> w0=0 ok
// So v2. Erro sem alterar nada se o antigo nao existir ou se
// o novo (truncado a 31 caracteres) ja existir.
fs_rename_file:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #64]
    mov     x19, x0                 // nome antigo
    mov     x20, x1                 // nome novo
    bl      fs_mount
    cbnz    w0, frn_fail
    ldr     x0, =fs_version
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    frn_fail                // v1 e so leitura
    cbz     x19, frn_fail
    cbz     x20, frn_fail
    ldrb    w0, [x20]
    cbz     w0, frn_fail            // nome novo vazio
    // nome novo truncado a 31 caracteres em [sp, #32..63]
    add     x21, sp, #32
    mov     w0, #0
1:  cmp     w0, #32
    b.ge    2f
    strb    wzr, [x21, x0]
    add     w0, w0, #1
    b       1b
2:  mov     w0, #0
3:  cmp     w0, #31
    b.ge    4f
    ldrb    w1, [x20, x0]
    cbz     w1, 4f
    strb    w1, [x21, x0]
    add     w0, w0, #1
    b       3b
4:  mov     x0, x19
    bl      fs_find
    cbz     x0, frn_fail            // antigo nao existe
    mov     x22, x0                 // entrada antiga
    mov     x0, x21
    bl      fs_find
    cbnz    x0, frn_fail            // novo ja existe: nao mexer
    // atualizar so nome[32]; tamanho/lba ficam como estao
    mov     w0, #0
5:  cmp     w0, #32
    b.ge    6f
    ldrb    w1, [x21, x0]
    strb    w1, [x22, x0]
    add     w0, w0, #1
    b       5b
6:  bl      fs_flush_meta
    cbnz    w0, frn_fail
    mov     w0, #0
    b       frn_done
frn_fail:
    mov     w0, #1
frn_done:
    ldr     x30, [sp, #64]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// cmd_write: "write <nome> <texto>" em line_buffer
cmd_write:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    ldr     x19, =line_buffer
    add     x19, x19, #6            // nome
    // encontrar espaco
    mov     x20, x19
1:  ldrb    w0, [x20]
    cbz     w0, write_usage
    cmp     w0, #' '
    b.eq    2f
    add     x20, x20, #1
    b       1b
2:  strb    wzr, [x20]              // terminar nome
    add     x20, x20, #1            // texto
    mov     x0, x20
    mov     w21, #0
3:  ldrb    w1, [x0, x21]
    cbz     w1, 4f
    add     w21, w21, #1
    b       3b
4:  // acrescentar newline no fim do texto
    mov     w1, #10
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

// cmd_rm: "rm <nome>"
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
// pelo PiOSFS (offset 70000 da particao 2). Recusa se a
// particao for pequena demais para isso ser seguro.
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
    ldr     x0, =part2_lba
    ldr     w19, [x0]
    ldr     w0, =70000
    add     w19, w19, w0        // LBA absoluto do bloco teste
    // padrao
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
    ldr     x2, =fs_bitmap          // reutilizar como buffer leitura
    bl      sd_read_blocks
    cbnz    w0, sdtest_err
    ldr     x0, =fs_bitmap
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
msg_fs_written: .asciz "FS: ficheiro guardado.\n"
msg_fs_write_err: .asciz "FS: erro ao guardar (SD/sem espaco/tabela cheia).\n"
msg_fs_v1:      .asciz "FS: imagem v1 e so leitura; recria com tools/mkfs.py (v2).\n"
msg_fs_write_usage: .asciz "Uso: write <nome> <texto>\n"
msg_fs_removed: .asciz "FS: ficheiro apagado.\n"
msg_fs_rm_err:  .asciz "FS: nao foi possivel apagar (existe? v2?).\n"
msg_sdtest_ok:  .asciz "sdtest OK: escrita+leitura do bloco reservado conferem.\n"
msg_sdtest_bad: .asciz "sdtest FALHOU: dados relidos diferem.\n"
msg_sdtest_small: .asciz "sdtest recusado: particao 2 pequena (<=70001 setores).\n"
msg_sdtest_err: .asciz "sdtest: erro de SD/FS.\n"
