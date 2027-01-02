    .section .text,"ax",@progbits
// ============================================================
// zipfile.S - ZIP no Gerenciador sobre zip.S (buffer API
// provada: zip_create/zip_count/zip_entry_info/zip_extract
// com CRC e nomes seguros). v0.13.
// Limites: ZIP ate 1 MiB, dados totais ate 1 MiB, ate 128
// entradas. Extracao recusa nomes inseguros (sem .. nem
// absolutos) via zip_name_safe + zip_extract valida.
//   zf_create_path  x0=origem x1=destino.zip -> w0=0/-1
//   zf_extract_path x0=arquivo.zip x1=pasta -> w0=n/-1
// Desenvolvido por tiagoclc.
// ============================================================
.equ ZF_CAP, 1048576
.equ ZF_MAX_ENT, 128

zf_strlen:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret
zf_strcpy:
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    cbz     w4, 3f
    add     w3, w3, #1
    b       1b
2:  sub     w3, w2, #1
    strb    wzr, [x0, x3]
3:  ret
zf_strcat:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      zf_strlen
    add     x0, x19, w0, uxtw
    sub     w2, w21, w0
    mov     x1, x20
    bl      zf_strcpy
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

zf_create_path:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, zf_nent
    add     x0, x0, :lo12:zf_nent
    str     wzr, [x0]
    adrp    x0, zf_arena_used
    add     x0, x0, :lo12:zf_arena_used
    str     wzr, [x0]
    adrp    x0, zf_names_used
    add     x0, x0, :lo12:zf_names_used
    str     wzr, [x0]
    // nome base
    mov     x0, x19
    mov     x1, x19
    mov     x2, x19
1:  ldrb    w3, [x1]
    cbz     w3, 2f
    cmp     w3, #'/'
    b.ne    11f
    add     x2, x1, #1
11: add     x1, x1, #1
    b       1b
2:  adrp    x0, zf_base
    add     x0, x0, :lo12:zf_base
    mov     x1, x2
    mov     w2, #256
    bl      zf_strcpy
    mov     x0, x19
    adrp    x1, zf_stat
    add     x1, x1, :lo12:zf_stat
    bl      fs_stat_path
    cbnz    w0, 8f
    adrp    x0, zf_stat
    add     x0, x0, :lo12:zf_stat
    ldr     w0, [x0, #268]
    cbnz    w0, 3f
    mov     x0, x19
    adrp    x1, zf_base
    add     x1, x1, :lo12:zf_base
    bl      zf_collect_file
    cbnz    w0, 8f
    b       4f
3:  mov     x0, x19
    adrp    x1, zf_base
    add     x1, x1, :lo12:zf_base
    mov     w2, #0
    bl      zf_collect_dir
    cbnz    w0, 8f
4:  adrp    x0, zf_entries
    add     x0, x0, :lo12:zf_entries
    adrp    x1, zf_nent
    add     x1, x1, :lo12:zf_nent
    ldr     w1, [x1]
    adrp    x2, zip_out_buf
    add     x2, x2, :lo12:zip_out_buf
    mov     x3, #ZF_CAP
    bl      zip_create
    cmp     x0, #0
    b.lt    8f
    mov     w2, w0
    mov     x0, x20
    adrp    x1, zip_out_buf
    add     x1, x1, :lo12:zip_out_buf
    bl      fs_write_path
    cbnz    w0, 8f
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// zf_collect_file: x0=caminho x1=nome zip
zf_collect_file:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, zf_nent
    add     x0, x0, :lo12:zf_nent
    ldr     w21, [x0]
    cmp     w21, #ZF_MAX_ENT
    b.ge    8f
    mov     x0, x20
    bl      zf_strlen
    mov     w22, w0
    cbz     w22, 8f
    cmp     w22, #240
    b.gt    8f
    // nome p/ arena de nomes
    adrp    x0, zf_names_used
    add     x0, x0, :lo12:zf_names_used
    ldr     w23, [x0]
    add     w1, w23, w22
    add     w1, w1, #1
    cmp     w1, #32768
    b.gt    8f
    str     w1, [x0]
    adrp    x24, zf_names
    add     x24, x24, :lo12:zf_names
    add     x24, x24, w23, uxtw
    mov     x0, x24
    mov     x1, x20
    mov     w2, #256
    bl      zf_strcpy
    // dados p/ arena
    adrp    x0, zf_arena_used
    add     x0, x0, :lo12:zf_arena_used
    ldr     w23, [x0]
    adrp    x1, zf_arena
    add     x1, x1, :lo12:zf_arena
    add     x1, x1, w23, uxtw
    mov     x0, x19
    mov     w2, #ZF_CAP
    sub     w2, w2, w23
    bl      fs_read_path
    cmp     w0, #0
    b.lt    8f
    mov     w22, w0                 // tamanho (nome len perdido)
    adrp    x0, zf_arena_used
    add     x0, x0, :lo12:zf_arena_used
    ldr     w1, [x0]
    add     w1, w1, w22
    str     w1, [x0]
    // entrada 40B
    adrp    x0, zf_entries
    add     x0, x0, :lo12:zf_entries
    mov     w1, #40
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    str     x24, [x0]
    mov     x1, x24
    str     x1, [sp, #56]
    mov     x0, x24
    bl      zf_strlen
    ldr     x1, [sp, #56]
    adrp    x2, zf_entries
    add     x2, x2, :lo12:zf_entries
    mov     w3, #40
    mul     w3, w21, w3
    add     x2, x2, w3, uxtw
    str     x0, [x2, #8]
    adrp    x3, zf_arena
    add     x3, x3, :lo12:zf_arena
    adrp    x4, zf_arena_used
    add     x4, x4, :lo12:zf_arena_used
    ldr     w4, [x4]
    sub     w4, w4, w22
    add     x3, x3, w4, uxtw
    str     x3, [x2, #16]
    str     x22, [x2, #24]
    mov     w3, #8
    str     w3, [x2, #32]
    str     wzr, [x2, #36]
    adrp    x0, zf_nent
    add     x0, x0, :lo12:zf_nent
    add     w21, w21, #1
    str     w21, [x0]
    mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

zf_collect_dir:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    cmp     w21, #8
    b.gt    8f
    mov     x0, x19
    adrp    x1, zf_dirents
    add     x1, x1, :lo12:zf_dirents
    mov     w2, #18432
    mul     w2, w21, w2
    add     x1, x1, w2, uxtw
    mov     x22, x1
    mov     w2, #64
    bl      fs_list_path
    cmp     w0, #0
    b.lt    8f
    mov     w23, w0
    mov     w24, #0
1:  cmp     w24, w23
    b.ge    7f
    mov     w0, #288
    mul     w0, w24, w0
    add     x25, x22, w0, uxtw
    adrp    x0, zf_saved_path
    add     x0, x0, :lo12:zf_saved_path
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, #512
    bl      zf_strcpy
    adrp    x0, zf_saved_path
    add     x0, x0, :lo12:zf_saved_path
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    adrp    x1, zf_str_slash
    add     x1, x1, :lo12:zf_str_slash
    mov     w2, #512
    bl      zf_strcat
    adrp    x0, zf_saved_path
    add     x0, x0, :lo12:zf_saved_path
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    mov     x1, x25
    mov     w2, #512
    bl      zf_strcat
    adrp    x0, zf_saved_name
    add     x0, x0, :lo12:zf_saved_name
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    mov     x1, x20
    mov     w2, #512
    bl      zf_strcpy
    adrp    x0, zf_saved_name
    add     x0, x0, :lo12:zf_saved_name
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    adrp    x1, zf_str_slash
    add     x1, x1, :lo12:zf_str_slash
    mov     w2, #512
    bl      zf_strcat
    adrp    x0, zf_saved_name
    add     x0, x0, :lo12:zf_saved_name
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    mov     x1, x25
    mov     w2, #512
    bl      zf_strcat
    ldr     w0, [x25, #268]
    cbnz    w0, 2f
    adrp    x0, zf_saved_path
    add     x0, x0, :lo12:zf_saved_path
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    adrp    x1, zf_saved_name
    add     x1, x1, :lo12:zf_saved_name
    mov     w2, #512
    mul     w2, w21, w2
    add     x1, x1, w2, uxtw
    bl      zf_collect_file
    cbnz    w0, 8f
    b       3f
2:  adrp    x0, zf_saved_path
    add     x0, x0, :lo12:zf_saved_path
    mov     w1, #512
    mul     w1, w21, w1
    add     x0, x0, w1, uxtw
    adrp    x1, zf_saved_name
    add     x1, x1, :lo12:zf_saved_name
    mov     w2, #512
    mul     w2, w21, w2
    add     x1, x1, w2, uxtw
    add     w2, w21, #1
    bl      zf_collect_dir
    cbnz    w0, 8f
3:  add     w24, w24, #1
    b       1b
7:  mov     w0, #0
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

zf_extract_path:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x1
    adrp    x1, zip_in_buf
    add     x1, x1, :lo12:zip_in_buf
    mov     w2, #ZF_CAP
    bl      fs_read_path
    cmp     w0, #0
    b.le    8f
    mov     w20, w0
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x20
    bl      zip_count
    cmp     x0, #0
    b.lt    8f
    mov     w21, w0
    cmp     w21, #ZF_MAX_ENT
    b.gt    8f
    mov     w22, #0
    mov     w23, #0
1:  cmp     w22, w21
    b.ge    7f
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x20
    mov     w2, w22
    adrp    x3, zf_info
    add     x3, x3, :lo12:zf_info
    bl      zip_entry_info
    cbnz    w0, 8f
    adrp    x0, zf_info
    add     x0, x0, :lo12:zf_info
    ldr     x24, [x0]               // nome ptr
    ldr     x25, [x0, #8]           // nome len
    cmp     x25, #240
    b.gt    8f
    mov     x0, x24
    mov     x1, x25
    bl      zip_name_safe
    cbz     w0, 8f
    adrp    x0, zf_name
    add     x0, x0, :lo12:zf_name
    mov     w1, #0
11: cmp     w1, w25
    b.ge    12f
    ldrb    w2, [x24, x1]
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       11b
12: strb    wzr, [x0, x1]
    adrp    x0, zf_out_path
    add     x0, x0, :lo12:zf_out_path
    mov     x1, x19
    mov     w2, #512
    bl      zf_strcpy
    adrp    x0, zf_out_path
    add     x0, x0, :lo12:zf_out_path
    adrp    x1, zf_str_slash
    add     x1, x1, :lo12:zf_str_slash
    mov     w2, #512
    bl      zf_strcat
    adrp    x0, zf_out_path
    add     x0, x0, :lo12:zf_out_path
    adrp    x1, zf_name
    add     x1, x1, :lo12:zf_name
    mov     w2, #512
    bl      zf_strcat
    adrp    x0, zf_out_path
    add     x0, x0, :lo12:zf_out_path
    bl      zf_mkdir_parents
    // pasta?
    adrp    x0, zf_name
    add     x0, x0, :lo12:zf_name
    sub     w1, w25, #1
    ldrb    w1, [x0, x1]
    cmp     w1, #'/'
    b.eq    6f
    adrp    x0, zip_in_buf
    add     x0, x0, :lo12:zip_in_buf
    mov     x1, x20
    mov     w2, w22
    adrp    x3, zip_out_buf
    add     x3, x3, :lo12:zip_out_buf
    mov     x4, #ZF_CAP
    bl      zip_extract
    cmp     x0, #0
    b.lt    8f
    mov     w2, w0
    adrp    x0, zf_out_path
    add     x0, x0, :lo12:zf_out_path
    adrp    x1, zip_out_buf
    add     x1, x1, :lo12:zip_out_buf
    bl      fs_write_path
    cbnz    w0, 8f
    add     w23, w23, #1
6:  add     w22, w22, #1
    b       1b
7:  mov     w0, w23
    b       9f
8:  mov     w0, #-1
9:  ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

zf_mkdir_parents:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x1, x0
    adrp    x0, zf_tmp_path
    add     x0, x0, :lo12:zf_tmp_path
    mov     w2, #512
    bl      zf_strcpy
    adrp    x19, zf_tmp_path
    add     x19, x19, :lo12:zf_tmp_path
    mov     w20, #1
1:  ldrb    w0, [x19, x20]
    cbz     w0, 9f
    cmp     w0, #'/'
    b.ne    2f
    strb    wzr, [x19, x20]
    mov     x0, x19
    bl      fs_mkdir
    mov     w0, #'/'
    strb    w0, [x19, x20]
2:  add     w20, w20, #1
    b       1b
9:  sub     w0, w20, #1
    ldrb    w0, [x19, x0]
    cmp     w0, #'/'
    b.ne    91f
    sub     w0, w20, #1
    strb    wzr, [x19, x0]
    mov     x0, x19
    bl      fs_mkdir
91: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

    .align 3
zf_entries: .skip ZF_MAX_ENT*40
zf_arena:   .skip ZF_CAP
zf_names:   .skip 32768
zf_dirents: .skip 9*18432
zf_saved_path: .skip 9*512
zf_saved_name: .skip 9*512
zf_info:    .skip 64
zf_stat:    .skip 288
zf_base:    .skip 256
zf_name:    .skip 256
zf_out_path: .skip 512
zf_tmp_path: .skip 512
zf_nent:    .word 0
zf_arena_used: .word 0
zf_names_used: .word 0
zf_str_slash: .asciz "/"
    .align 2
