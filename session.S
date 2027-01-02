.section .text,"ax",@progbits
// ============================================================
// Sessao de utilizador ligada ao sistema (sobre o PiOSFS
// atual v3; o PiOSFS v4 continua modulo provado por ligar --
// ver docs/PIOSFS-V4-E-USUARIOS.md):
//  - users_boot: le Sistema/Configuracoes/usuarios.db; se nao
//    existir, cria guard com senha inicial 1234 (hash+salt) e
//    aviso de troca no 1o inicio de sessao; cria a pasta de
//    cada utilizador (Documentos/Imagens/Musicas/Videos/
//    Downloads/Aplicativos/Configuracoes dentro).
//  - Ecra de inicio de sessao moderno em ecra inteiro, sem
//    sobreposicoes: enquanto login_active=1 o ambiente, o
//    dock e as janelas nao desenham nem recebem teclas.
//  - Configuracoes > Usuarios (set_draw_users): criar com
//    nome/senha/papel, excluir, trocar senha, terminar
//    sessao. Comum so ve a propria conta e troca a sua senha.
// Permissoes/ocultacao: users_perm_path (users.S) aplicado no
// fs.S. Creditos: Desenvolvido por tiagoclc
// ============================================================

.equ US_ITERS, 20000

// entropy_fill: x0=buf w1=len. Semente do contador de tempo +
// MIDR, xorshift64. Chega para sais unicos; NAO e um gerador
// criptografico -- o RNG de hardware fica p/ a fase seguinte.
entropy_fill:
    mrs     x2, cntpct_el0
    mrs     x3, midr_el1
    eor     x2, x2, x3
    adrp    x3, entropy_ctr
    add     x3, x3, :lo12:entropy_ctr
    ldr     x4, [x3]
    add     x4, x4, #1
    str     x4, [x3]
    lsl     x4, x4, #32
    eor     x2, x2, x4
    cbnz    x2, 1f
    movz    x2, #31765
    movk    x2, #32586, lsl #16
    movk    x2, #31161, lsl #32
    movk    x2, #40503, lsl #48
1:  cbz     w1, 9f
    eor     x2, x2, x2, lsl #13
    eor     x2, x2, x2, lsr #7
    eor     x2, x2, x2, lsl #17
    strb    w2, [x0], #1
    sub     w1, w1, #1
    b       1b
9:  ret

// ses_append: x0=dst x1=src -> x0=fim (sem NUL)
ses_append:
1:  ldrb    w2, [x1], #1
    cbz     w2, 9f
    strb    w2, [x0], #1
    b       1b
9:  ret

ses_internal_on:
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    mov     w1, #1
    str     w1, [x0]
    ret
ses_internal_off:
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    str     wzr, [x0]
    ret

// users_save_db: grava usuarios.db (interno: ate o comum a
// trocar a propria senha precisa de gravar o registo).
users_save_db:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, users_fs_ok
    add     x0, x0, :lo12:users_fs_ok
    ldr     w0, [x0]
    cbz     w0, 9f                  // sem SD: so RAM, dito no ecra
    bl      ses_internal_on
    adrp    x0, ses_str_sistema
    add     x0, x0, :lo12:ses_str_sistema
    bl      fs_mkdir
    adrp    x0, ses_str_syscfg
    add     x0, x0, :lo12:ses_str_syscfg
    bl      fs_mkdir
    adrp    x0, users_db_buf
    add     x0, x0, :lo12:users_db_buf
    bl      users_serialize
    mov     w19, w0
    adrp    x0, ses_str_usersdb
    add     x0, x0, :lo12:ses_str_usersdb
    adrp    x1, users_db_buf
    add     x1, x1, :lo12:users_db_buf
    mov     w2, w19
    bl      fs_write_path
    bl      ses_internal_off
9:  ldp     x19, x30, [sp], #16
    ret

// ensure_home_of: x0=login. Cria Usuario/<login> + subpastas.
ensure_home_of:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    bl      ses_internal_on
    adrp    x0, ses_str_usuario
    add     x0, x0, :lo12:ses_str_usuario
    bl      fs_mkdir
    // base em ses_path_buf
    adrp    x0, ses_path_buf
    add     x0, x0, :lo12:ses_path_buf
    adrp    x1, ses_str_usuario_slash
    add     x1, x1, :lo12:ses_str_usuario_slash
    bl      ses_append
    mov     x1, x19
    bl      ses_append
    strb    wzr, [x0]
    adrp    x0, ses_path_buf
    add     x0, x0, :lo12:ses_path_buf
    bl      fs_mkdir
    mov     w20, #0                 // indice subpasta
1:  cmp     w20, #7
    b.ge    9f
    adrp    x0, ses_path2_buf
    add     x0, x0, :lo12:ses_path2_buf
    adrp    x1, ses_path_buf
    add     x1, x1, :lo12:ses_path_buf
    bl      ses_append
    mov     w1, #'/'
    strb    w1, [x0], #1
    adrp    x1, ses_subfolders
    add     x1, x1, :lo12:ses_subfolders
    ldr     x1, [x1, w20, uxtw #3]
    bl      ses_append
    strb    wzr, [x0]
    adrp    x0, ses_path2_buf
    add     x0, x0, :lo12:ses_path2_buf
    bl      fs_mkdir
    add     w20, w20, #1
    b       1b
9:  bl      ses_internal_off
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

users_boot:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    bl      ses_internal_on
    adrp    x0, fs_version
    add     x0, x0, :lo12:fs_version         // boot ja montou; montar
    ldr     w0, [x0]                // 2x falha no controlador
    cbnz    w0, 1f
    bl      fs_mount
    cbnz    w0, ub_no_fs
1:
    mov     w0, #1
    adrp    x1, users_fs_ok
    add     x1, x1, :lo12:users_fs_ok
    str     w0, [x1]
    adrp    x0, ses_str_usersdb
    add     x0, x0, :lo12:ses_str_usersdb
    adrp    x1, users_db_buf
    add     x1, x1, :lo12:users_db_buf
    mov     w2, #8704
    bl      fs_read_path
    cmp     w0, #512
    b.lt    ub_create
    mov     w1, w0
    adrp    x0, users_db_buf
    add     x0, x0, :lo12:users_db_buf
    bl      users_load
    cmp     w0, #1
    b.ge    ub_homes
ub_create:
    adrp    x0, ses_salt_buf
    add     x0, x0, :lo12:ses_salt_buf
    mov     w1, #16
    bl      entropy_fill
    adrp    x0, ses_salt_buf
    add     x0, x0, :lo12:ses_salt_buf
    mov     w1, #US_ITERS
    bl      users_init_guard        // guard / 1234 / aviso
    bl      ses_internal_off
    bl      users_save_db
    bl      ses_internal_on
    b       ub_homes
ub_no_fs:
    adrp    x0, users_fs_ok
    add     x0, x0, :lo12:users_fs_ok
    str     wzr, [x0]
    adrp    x0, ses_salt_buf
    add     x0, x0, :lo12:ses_salt_buf
    mov     w1, #16
    bl      entropy_fill
    adrp    x0, ses_salt_buf
    add     x0, x0, :lo12:ses_salt_buf
    mov     w1, #US_ITERS
    bl      users_init_guard
    b       ub_done
ub_homes:
    mov     w19, #0
1:  bl      users_count
    cmp     w19, w0
    b.ge    ub_done
    mov     w0, w19
    bl      users_name_at
    cbz     x0, 2f
    bl      ensure_home_of
2:  add     w19, w19, #1
    b       1b
ub_done:
    bl      ses_internal_off
    bl      users_logout
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- ecra de inicio de sessao ----------
login_begin:
    adrp    x0, login_active
    add     x0, x0, :lo12:login_active
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, login_mode
    add     x0, x0, :lo12:login_mode
    str     wzr, [x0]               // 0 entrar, 1 trocar senha
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    str     wzr, [x0]
    adrp    x0, login_user_buf
    add     x0, x0, :lo12:login_user_buf
    strb    wzr, [x0]
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    strb    wzr, [x0]
    adrp    x0, login_msg
    add     x0, x0, :lo12:login_msg
    str     xzr, [x0]
    b       login_draw

login_center:                       // w0=y x1=str w2=cor w3=titulo?
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    mov     x0, x20
    bl      text_width
    cbz     w22, 1f
    add     w0, w0, w0, lsr #1      // titulo ~1.5x (aprox.)
1:  adrp    x1, fb_width
    add     x1, x1, :lo12:fb_width
    ldr     w1, [x1]
    sub     w1, w1, w0
    lsr     w0, w1, #1
    mov     w1, w19
    mov     x2, x20
    mov     w3, w21
    cbz     w22, 2f
    bl      draw_text_title
    b       9f
2:  bl      draw_text_t
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// login_field: w0=x w1=y w2=w x3=rotulo x4=buf w5=mascara w6=foco
login_field:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     x23, x4
    mov     w24, w5
    str     w6, [sp, #56]
    mov     w0, w19
    sub     w1, w20, #22
    mov     x2, x22
    movz    w3, #47294
    movk    w3, #159, lsl #16
    bl      draw_text_t
    // caixa
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #44
    mov     w4, #12
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #58066
    movk    w6, #233, lsl #16
    bl      gradient_squircle_rect
    ldr     w0, [sp, #56]
    cbz     w0, 1f
    mov     w0, w19
    add     w1, w20, #40
    mov     w2, w21
    mov     w3, #4
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
1:  // texto (mascarado ou nao) + cursor
    adrp    x0, login_show_buf
    add     x0, x0, :lo12:login_show_buf
    cbz     w24, 2f
    mov     x1, x23
    mov     w2, #0
3:  ldrb    w3, [x1, x2]
    cbz     w3, 4f
    cmp     w2, #40
    b.ge    4f
    mov     w3, #0x2022             // nao: fonte Latin-1
    mov     w3, #'*'
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       3b
4:  strb    wzr, [x0, x2]
    b       5f
2:  mov     x1, x23
    bl      ses_append
    strb    wzr, [x0]
5:  add     w0, w19, #16
    add     w1, w20, #13
    adrp    x2, login_show_buf
    add     x2, x2, :lo12:login_show_buf
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    ldr     w0, [sp, #56]
    cbz     w0, 9f
    adrp    x0, login_show_buf
    add     x0, x0, :lo12:login_show_buf
    bl      text_width
    add     w0, w19, w0
    add     w0, w0, #18
    add     w1, w20, #11
    mov     w2, #2
    mov     w3, #22
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      fill_rect
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

login_draw:
    adrp    x0, login_full_draw
    add     x0, x0, :lo12:login_full_draw
    mov     w1, #1
    str     w1, [x0]
    b       login_draw_impl
login_draw_card:
    adrp    x0, login_full_draw
    add     x0, x0, :lo12:login_full_draw
    str     wzr, [x0]
login_draw_impl:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      clip_set_full
    adrp    x0, login_full_draw
    add     x0, x0, :lo12:login_full_draw
    ldr     w0, [x0]
    cbz     w0, ld_card_only
    adrp    x0, fb_width
    add     x0, x0, :lo12:fb_width
    ldr     w19, [x0]               // W
    adrp    x0, fb_height
    add     x0, x0, :lo12:fb_height
    ldr     w20, [x0]               // H
    mov     w0, #0
    mov     w1, #0
    mov     w2, w19
    mov     w3, w20
    movz    w4, #19034
    movk    w4, #14, lsl #16
    movz    w5, #9779
    movk    w5, #5, lsl #16
    bl      gradient_rect
    // aneis decorativos (mesma linguagem do ambiente)
    lsr     w0, w19, #1
    mov     w1, #150
    mov     w2, #190
    movz    w3, #24947
    movk    w3, #20, lsl #16
    bl      fill_circle
    lsr     w0, w19, #1
    mov     w1, #150
    mov     w2, #150
    movz    w3, #15692
    movk    w3, #11, lsl #16
    bl      fill_circle
ld_card_only:
    adrp    x0, fb_width
    add     x0, x0, :lo12:fb_width
    ldr     w19, [x0]
    adrp    x0, fb_height
    add     x0, x0, :lo12:fb_height
    ldr     w20, [x0]
    // cartao centrado 440x470
    sub     w21, w19, #440
    lsr     w21, w21, #1            // cx
    sub     w22, w20, #470
    lsr     w22, w22, #1            // cy
    adrp    x0, login_card_x
    add     x0, x0, :lo12:login_card_x
    str     w21, [x0]
    adrp    x0, login_card_y
    add     x0, x0, :lo12:login_card_y
    str     w22, [x0]
    add     w0, w21, #6
    add     w1, w22, #10
    mov     w2, #440
    mov     w3, #470
    mov     w4, #24
    movz    w5, #8235
    movk    w5, #4, lsl #16
    bl      fill_squircle_rect
    mov     w0, w21
    mov     w1, w22
    mov     w2, #440
    mov     w3, #470
    mov     w4, #24
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #61154
    movk    w6, #242, lsl #16
    bl      gradient_squircle_rect
    // avatar: circulo + inicial
    add     w0, w21, #220
    add     w1, w22, #74
    mov     w2, #42
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      fill_circle
    add     w0, w21, #220
    add     w1, w22, #74
    mov     w2, #36
    movz    w3, #35642
    movk    w3, #232, lsl #16
    bl      fill_circle
    adrp    x0, login_mode
    add     x0, x0, :lo12:login_mode
    ldr     w0, [x0]
    cbnz    w0, ld_change
    add     w0, w22, #132
    adrp    x1, str_login_title
    add     x1, x1, :lo12:str_login_title
    movz    w2, #12859
    movk    w2, #23, lsl #16
    mov     w3, #1
    bl      login_center
    add     w0, w22, #162
    adrp    x1, str_login_sub
    add     x1, x1, :lo12:str_login_sub
    movz    w2, #29818
    movk    w2, #95, lsl #16
    mov     w3, #0
    bl      login_center
    // campos
    add     w0, w21, #50
    add     w1, w22, #216
    mov     w2, #340
    adrp    x3, str_login_user
    add     x3, x3, :lo12:str_login_user
    adrp    x4, login_user_buf
    add     x4, x4, :lo12:login_user_buf
    mov     w5, #0
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    ldr     w6, [x0]
    cmp     w6, #0
    cset    w6, eq
    add     w0, w21, #50
    bl      login_field
    add     w0, w21, #50
    add     w1, w22, #296
    mov     w2, #340
    adrp    x3, str_login_pass
    add     x3, x3, :lo12:str_login_pass
    adrp    x4, login_pass_buf
    add     x4, x4, :lo12:login_pass_buf
    mov     w5, #1
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    ldr     w6, [x0]
    cmp     w6, #1
    cset    w6, eq
    add     w0, w21, #50
    bl      login_field
    // botao Entrar
    add     w0, w21, #50
    add     w1, w22, #364
    mov     w2, #340
    mov     w3, #48
    mov     w4, #14
    movz    w5, #45916
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
    add     w0, w22, #379
    adrp    x1, str_login_enter
    add     x1, x1, :lo12:str_login_enter
    movz    w2, #9224
    movk    w2, #58, lsl #16
    mov     w3, #0
    bl      login_center
    b       ld_msg
ld_change:
    add     w0, w22, #132
    adrp    x1, str_login_changetitle
    add     x1, x1, :lo12:str_login_changetitle
    movz    w2, #12859
    movk    w2, #23, lsl #16
    mov     w3, #1
    bl      login_center
    add     w0, w22, #162
    adrp    x1, str_login_setpass
    add     x1, x1, :lo12:str_login_setpass
    movz    w2, #20285
    movk    w2, #217, lsl #16
    mov     w3, #0
    bl      login_center
    add     w0, w21, #50
    add     w1, w22, #216
    mov     w2, #340
    adrp    x3, str_login_newpass
    add     x3, x3, :lo12:str_login_newpass
    adrp    x4, login_pass_buf
    add     x4, x4, :lo12:login_pass_buf
    mov     w5, #1
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    ldr     w6, [x0]
    cmp     w6, #0
    cset    w6, eq
    add     w0, w21, #50
    bl      login_field
    add     w0, w21, #50
    add     w1, w22, #296
    mov     w2, #340
    adrp    x3, str_login_confirm
    add     x3, x3, :lo12:str_login_confirm
    adrp    x4, login_pass2_buf
    add     x4, x4, :lo12:login_pass2_buf
    mov     w5, #1
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    ldr     w6, [x0]
    cmp     w6, #1
    cset    w6, eq
    add     w0, w21, #50
    bl      login_field
    add     w0, w21, #50
    add     w1, w22, #364
    mov     w2, #340
    mov     w3, #48
    mov     w4, #14
    movz    w5, #45916
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
    add     w0, w22, #379
    adrp    x1, str_login_changebtn
    add     x1, x1, :lo12:str_login_changebtn
    movz    w2, #9224
    movk    w2, #58, lsl #16
    mov     w3, #0
    bl      login_center
ld_msg:
    adrp    x0, login_msg
    add     x0, x0, :lo12:login_msg
    ldr     x1, [x0]
    cbz     x1, 1f
    add     w0, w22, #424
    movz    w2, #20285
    movk    w2, #217, lsl #16
    mov     w3, #0
    bl      login_center
1:  adrp    x0, login_full_draw
    add     x0, x0, :lo12:login_full_draw
    ldr     w0, [x0]
    cbz     w0, ld_done
    adrp    x0, users_fs_ok
    add     x0, x0, :lo12:users_fs_ok
    ldr     w0, [x0]
    cbnz    w0, 2f
    sub     w0, w20, #64
    adrp    x1, str_login_nosd
    add     x1, x1, :lo12:str_login_nosd
    movz    w2, #45916
    movk    w2, #255, lsl #16
    mov     w3, #0
    bl      login_center
2:  sub     w0, w20, #40
    adrp    x1, str_login_hint
    add     x1, x1, :lo12:str_login_hint
    movz    w2, #47294
    movk    w2, #159, lsl #16
    mov     w3, #0
    bl      login_center
    sub     w0, w20, #98
    adrp    x1, str_login_brand
    add     x1, x1, :lo12:str_login_brand
    movz    w2, #65535
    movk    w2, #255, lsl #16
    mov     w3, #1
    bl      login_center
ld_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

login_finish:                       // sessao aberta -> ambiente
    stp     x29, x30, [sp, #-16]!
    adrp    x0, login_active
    add     x0, x0, :lo12:login_active
    str     wzr, [x0]
    // fechar janelas da sessao anterior (privacidade)
    mov     w0, #0
1:  cmp     w0, #WIN_COUNT
    b.ge    2f
    adrp    x1, app_open
    add     x1, x1, :lo12:app_open
    strb    wzr, [x1, x0]
    add     w0, w0, #1
    b       1b
2:  adrp    x0, fm_cur_id
    add     x0, x0, :lo12:fm_cur_id
    str     wzr, [x0]
    adrp    x0, fm_home_done
    add     x0, x0, :lo12:fm_home_done
    str     wzr, [x0]
    bl      users_is_admin
    cbz     w0, 3f
    bl      pia_factory_ensure      // sem sessao era negado
3:  bl      pia_wm_refresh          // apps proprias do comum
    bl      gui_draw_desktop
    bl      cursor_draw
    ldp     x29, x30, [sp], #16
    ret

login_submit:
    stp     x19, x30, [sp, #-32]!
    str     x21, [sp, #16]
    adrp    x0, login_mode
    add     x0, x0, :lo12:login_mode
    ldr     w0, [x0]
    cbnz    w0, lsub_change
    adrp    x0, login_user_buf
    add     x0, x0, :lo12:login_user_buf
    bl      us_strlen
    cbz     w0, lsub_needuser
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    bl      us_strlen
    mov     w2, w0
    adrp    x0, login_user_buf
    add     x0, x0, :lo12:login_user_buf
    adrp    x1, login_pass_buf
    add     x1, x1, :lo12:login_pass_buf
    bl      users_login
    cmp     w0, #0
    b.eq    lsub_ok
    cmp     w0, #3
    b.eq    lsub_mustchange
    cmp     w0, #2
    b.eq    lsub_nouser
    adrp    x0, str_login_wrong
    add     x0, x0, :lo12:str_login_wrong
    b       lsub_err
lsub_nouser:
    adrp    x0, str_login_none
    add     x0, x0, :lo12:str_login_none
    b       lsub_err
lsub_needuser:
    adrp    x0, str_login_needuser
    add     x0, x0, :lo12:str_login_needuser
lsub_err:
    adrp    x1, login_msg
    add     x1, x1, :lo12:login_msg
    str     x0, [x1]
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    strb    wzr, [x0]
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    mov     w1, #1
    str     w1, [x0]
    bl      login_draw_card
    b       lsub_ret
lsub_mustchange:
    adrp    x0, login_mode
    add     x0, x0, :lo12:login_mode
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    str     wzr, [x0]
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    strb    wzr, [x0]
    adrp    x0, login_pass2_buf
    add     x0, x0, :lo12:login_pass2_buf
    strb    wzr, [x0]
    adrp    x0, login_msg
    add     x0, x0, :lo12:login_msg
    str     xzr, [x0]
    bl      login_draw_card
    b       lsub_ret
lsub_change:
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    bl      us_strlen
    cmp     w0, #4
    b.lt    lsub_short
    mov     w19, w0
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    adrp    x1, login_pass2_buf
    add     x1, x1, :lo12:login_pass2_buf
    bl      us_streq
    cbz     w0, lsub_mismatch
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    adrp    x1, str_us_1234
    add     x1, x1, :lo12:str_us_1234
    bl      us_streq
    cbnz    w0, lsub_same
    adrp    x0, ses_salt_buf
    add     x0, x0, :lo12:ses_salt_buf
    mov     w1, #16
    bl      entropy_fill
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    adrp    x1, login_pass_buf
    add     x1, x1, :lo12:login_pass_buf
    mov     w2, w19
    adrp    x3, ses_salt_buf
    add     x3, x3, :lo12:ses_salt_buf
    mov     w4, #US_ITERS
    bl      users_set_password
    cbnz    w0, lsub_short
    bl      users_save_db
lsub_ok:
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    strb    wzr, [x0]
    adrp    x0, login_pass2_buf
    add     x0, x0, :lo12:login_pass2_buf
    strb    wzr, [x0]
    bl      login_finish
    b       lsub_ret
lsub_short:
    adrp    x0, str_login_short
    add     x0, x0, :lo12:str_login_short
    b       lsub_err2
lsub_mismatch:
    adrp    x0, str_login_mismatch
    add     x0, x0, :lo12:str_login_mismatch
    b       lsub_err2
lsub_same:
    adrp    x0, str_login_same
    add     x0, x0, :lo12:str_login_same
lsub_err2:
    adrp    x1, login_msg
    add     x1, x1, :lo12:login_msg
    str     x0, [x1]
    bl      login_draw
lsub_ret:
    ldr     x21, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// login_key: w0=tecla -> consome tudo (sem sobreposicoes)
login_key:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #9                 // Tab
    b.eq    lk_tab
    cmp     w19, #10
    b.eq    lk_enter
    cmp     w19, #13
    b.eq    lk_enter
    cmp     w19, #27                // Esc: trocar depois (modo 1)
    b.eq    lk_esc
    cmp     w19, #8
    b.eq    lk_back
    cmp     w19, #127
    b.eq    lk_back
    cmp     w19, #32
    b.lt    lk_done
    cmp     w19, #126
    b.gt    lk_done
    bl      login_cur_buf           // x0=buf w1=max
    mov     x20, x0
    mov     w0, w1
    str     w0, [sp, #24]
    mov     x0, x20
    bl      us_strlen
    ldr     w1, [sp, #24]
    cmp     w0, w1
    b.ge    lk_done
    strb    w19, [x20, x0]
    add     w0, w0, #1
    strb    wzr, [x20, x0]
    bl      login_draw_card
    b       lk_done
lk_tab:
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    bl      login_draw_card
    b       lk_done
lk_enter:
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    ldr     w1, [x0]
    cbnz    w1, 1f
    mov     w1, #1
    str     w1, [x0]
    bl      login_draw_card
    b       lk_done
1:  bl      login_submit
    b       lk_done
lk_esc:
    adrp    x0, login_mode
    add     x0, x0, :lo12:login_mode
    ldr     w0, [x0]
    cbz     w0, lk_done
    bl      login_finish            // aviso visto; troca depois
    b       lk_done
lk_back:
    bl      login_cur_buf
    mov     x20, x0
    bl      us_strlen
    cbz     w0, lk_done
    sub     w0, w0, #1
    strb    wzr, [x20, x0]
    bl      login_draw_card
lk_done:
    mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

login_cur_buf:                      // -> x0=buf w1=max
    adrp    x0, login_mode
    add     x0, x0, :lo12:login_mode
    ldr     w0, [x0]
    adrp    x1, login_focus
    add     x1, x1, :lo12:login_focus
    ldr     w1, [x1]
    cbnz    w0, 1f
    cbnz    w1, 2f
    adrp    x0, login_user_buf
    add     x0, x0, :lo12:login_user_buf
    mov     w1, #31
    ret
2:  adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    mov     w1, #63
    ret
1:  cbnz    w1, 3f
    adrp    x0, login_pass_buf
    add     x0, x0, :lo12:login_pass_buf
    mov     w1, #63
    ret
3:  adrp    x0, login_pass2_buf
    add     x0, x0, :lo12:login_pass2_buf
    mov     w1, #63
    ret

// login_click: w0=x w1=y absolutos
login_click:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adrp    x0, login_card_x
    add     x0, x0, :lo12:login_card_x
    ldr     w0, [x0]
    add     w0, w0, #50
    cmp     w19, w0
    b.lt    lc_done
    add     w0, w0, #340
    cmp     w19, w0
    b.ge    lc_done
    adrp    x0, login_card_y
    add     x0, x0, :lo12:login_card_y
    ldr     w0, [x0]
    add     w1, w0, #216
    cmp     w20, w1
    b.lt    lc_done
    add     w1, w0, #260
    cmp     w20, w1
    b.lt    lc_f0
    add     w1, w0, #296
    cmp     w20, w1
    b.lt    lc_done
    add     w1, w0, #340
    cmp     w20, w1
    b.lt    lc_f1
    add     w1, w0, #364
    cmp     w20, w1
    b.lt    lc_done
    add     w1, w0, #612
    cmp     w20, w1
    b.ge    lc_done
    bl      login_submit
    b       lc_done
lc_f0:
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    str     wzr, [x0]
    bl      login_draw_card
    b       lc_done
lc_f1:
    adrp    x0, login_focus
    add     x0, x0, :lo12:login_focus
    mov     w1, #1
    str     w1, [x0]
    bl      login_draw
lc_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- Configuracoes > Usuarios ----------
// Acoes 600..: 600 novo, 601 excluir, 602 trocar senha,
// 603 papel, 604 campo nome, 605 campo senha, 606 terminar
// sessao, 610+i selecionar linha visivel i.
up_set_status:                      // x0=str
    adrp    x1, up_status
    add     x1, x1, :lo12:up_status
    str     x0, [x1]
    ret

up_selected_name:                   // -> x0=nome ou 0
    stp     x29, x30, [sp, #-16]!
    bl      users_is_admin
    cbnz    w0, 1f
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    b       9f
1:  adrp    x0, up_sel
    add     x0, x0, :lo12:up_sel
    ldr     w0, [x0]
    bl      users_name_at
9:  ldp     x29, x30, [sp], #16
    ret

users_panel_action:                 // w0=acao
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #610
    b.ge    upa_select
    cmp     w19, #604
    b.eq    upa_fnome
    cmp     w19, #605
    b.eq    upa_fsenha
    cmp     w19, #603
    b.eq    upa_role
    cmp     w19, #606
    b.eq    upa_logout
    cmp     w19, #600
    b.eq    upa_create
    cmp     w19, #601
    b.eq    upa_delete
    cmp     w19, #602
    b.eq    upa_pass
    b       upa_done
upa_select:
    sub     w0, w19, #610
    adrp    x1, up_row_base
    add     x1, x1, :lo12:up_row_base
    ldr     w1, [x1]
    add     w0, w0, w1
    adrp    x1, up_sel
    add     x1, x1, :lo12:up_sel
    str     w0, [x1]
    adrp    x0, up_del_pending
    add     x0, x0, :lo12:up_del_pending
    str     wzr, [x0]
    b       upa_done
upa_fnome:
    adrp    x0, up_focus
    add     x0, x0, :lo12:up_focus
    str     wzr, [x0]
    b       upa_done
upa_fsenha:
    adrp    x0, up_focus
    add     x0, x0, :lo12:up_focus
    mov     w1, #1
    str     w1, [x0]
    b       upa_done
upa_role:
    adrp    x0, up_new_role
    add     x0, x0, :lo12:up_new_role
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    b       upa_done
upa_logout:
    bl      users_logout
    bl      login_begin
    b       upa_done
upa_create:
    bl      users_is_admin
    cbz     w0, upa_denied
    adrp    x0, up_name_buf
    add     x0, x0, :lo12:up_name_buf
    bl      us_strlen
    cbz     w0, upa_badname
    adrp    x0, up_pass_buf
    add     x0, x0, :lo12:up_pass_buf
    bl      us_strlen
    cmp     w0, #4
    b.lt    upa_short
    mov     w20, w0
    adrp    x0, ses_salt_buf
    add     x0, x0, :lo12:ses_salt_buf
    mov     w1, #16
    bl      entropy_fill
    adrp    x0, up_name_buf
    add     x0, x0, :lo12:up_name_buf
    adrp    x1, up_new_role
    add     x1, x1, :lo12:up_new_role
    ldr     w1, [x1]
    adrp    x2, up_pass_buf
    add     x2, x2, :lo12:up_pass_buf
    mov     w3, w20
    adrp    x4, ses_salt_buf
    add     x4, x4, :lo12:ses_salt_buf
    mov     w5, #US_ITERS
    bl      users_create
    cmp     w0, #0
    b.lt    upa_create_err
    adrp    x0, up_name_buf
    add     x0, x0, :lo12:up_name_buf
    bl      ensure_home_of
    bl      users_save_db
    adrp    x0, up_name_buf
    add     x0, x0, :lo12:up_name_buf
    strb    wzr, [x0]
    adrp    x0, up_pass_buf
    add     x0, x0, :lo12:up_pass_buf
    strb    wzr, [x0]
    adrp    x0, str_up_created
    add     x0, x0, :lo12:str_up_created
    bl      up_set_status
    b       upa_done
upa_create_err:
    adrp    x0, users_last_error
    add     x0, x0, :lo12:users_last_error
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    upa_exists
    adrp    x0, str_up_badname
    add     x0, x0, :lo12:str_up_badname
    bl      up_set_status
    b       upa_done
upa_exists:
    adrp    x0, str_up_exists
    add     x0, x0, :lo12:str_up_exists
    bl      up_set_status
    b       upa_done
upa_badname:
    adrp    x0, str_up_badname
    add     x0, x0, :lo12:str_up_badname
    bl      up_set_status
    b       upa_done
upa_short:
    adrp    x0, str_login_short
    add     x0, x0, :lo12:str_login_short
    bl      up_set_status
    b       upa_done
upa_denied:
    adrp    x0, str_up_denied
    add     x0, x0, :lo12:str_up_denied
    bl      up_set_status
    b       upa_done
upa_delete:
    bl      users_is_admin
    cbz     w0, upa_denied
    bl      up_selected_name
    cbz     x0, upa_done
    mov     x19, x0
    // copiar nome (a tabela compacta ao excluir)
    adrp    x0, up_tmp_name
    add     x0, x0, :lo12:up_tmp_name
    mov     x1, x19
    bl      ses_append
    strb    wzr, [x0]
    adrp    x0, up_del_pending
    add     x0, x0, :lo12:up_del_pending
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #1
    adrp    x1, up_del_pending
    add     x1, x1, :lo12:up_del_pending
    str     w0, [x1]
    adrp    x0, str_up_del_confirm
    add     x0, x0, :lo12:str_up_del_confirm
    bl      up_set_status
    b       upa_done
1:  adrp    x0, up_del_pending
    add     x0, x0, :lo12:up_del_pending
    str     wzr, [x0]
    adrp    x0, up_tmp_name
    add     x0, x0, :lo12:up_tmp_name
    bl      users_delete
    cbnz    w0, upa_del_err
    // apagar a pasta do utilizador excluido
    adrp    x0, ses_path_buf
    add     x0, x0, :lo12:ses_path_buf
    adrp    x1, ses_str_usuario_slash
    add     x1, x1, :lo12:ses_str_usuario_slash
    bl      ses_append
    adrp    x1, up_tmp_name
    add     x1, x1, :lo12:up_tmp_name
    bl      ses_append
    strb    wzr, [x0]
    bl      ses_internal_on
    adrp    x0, ses_path_buf
    add     x0, x0, :lo12:ses_path_buf
    bl      fs_delete_tree
    bl      ses_internal_off
    bl      users_save_db
    adrp    x0, up_sel
    add     x0, x0, :lo12:up_sel
    str     wzr, [x0]
    adrp    x0, str_up_deleted
    add     x0, x0, :lo12:str_up_deleted
    bl      up_set_status
    b       upa_done
upa_del_err:
    adrp    x0, str_users_guard_note
    add     x0, x0, :lo12:str_users_guard_note
    bl      up_set_status
    b       upa_done
upa_pass:
    adrp    x0, up_pass_buf
    add     x0, x0, :lo12:up_pass_buf
    bl      us_strlen
    cmp     w0, #4
    b.lt    upa_short
    mov     w20, w0
    bl      up_selected_name
    cbz     x0, upa_done
    mov     x19, x0
    adrp    x0, ses_salt_buf
    add     x0, x0, :lo12:ses_salt_buf
    mov     w1, #16
    bl      entropy_fill
    mov     x0, x19
    adrp    x1, up_pass_buf
    add     x1, x1, :lo12:up_pass_buf
    mov     w2, w20
    adrp    x3, ses_salt_buf
    add     x3, x3, :lo12:ses_salt_buf
    mov     w4, #US_ITERS
    bl      users_set_password
    cbnz    w0, upa_denied
    bl      users_save_db
    adrp    x0, up_pass_buf
    add     x0, x0, :lo12:up_pass_buf
    strb    wzr, [x0]
    adrp    x0, str_up_pass_changed
    add     x0, x0, :lo12:str_up_pass_changed
    bl      up_set_status
upa_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// users_panel_key: w0=tecla -> w0=1 consumida
users_panel_key:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #9
    b.eq    upk_tab
    cmp     w19, #256               // cima: selecionar anterior
    b.eq    upk_up
    cmp     w19, #257
    b.eq    upk_down
    cmp     w19, #10
    b.eq    upk_enter
    cmp     w19, #13
    b.eq    upk_enter
    cmp     w19, #8
    b.eq    upk_back
    cmp     w19, #127
    b.eq    upk_back
    cmp     w19, #32
    b.lt    upk_no
    cmp     w19, #126
    b.gt    upk_no
    adrp    x0, up_focus
    add     x0, x0, :lo12:up_focus
    ldr     w0, [x0]
    cbnz    w0, 1f
    // nome: letras/digitos/._- (nome de pasta seguro)
    cmp     w19, #'.'
    b.eq    2f
    cmp     w19, #'_'
    b.eq    2f
    cmp     w19, #'-'
    b.eq    2f
    cmp     w19, #'0'
    b.lt    upk_yes
    cmp     w19, #'9'
    b.le    2f
    cmp     w19, #'A'
    b.lt    upk_yes
    cmp     w19, #'Z'
    b.le    2f
    cmp     w19, #'a'
    b.lt    upk_yes
    cmp     w19, #'z'
    b.gt    upk_yes
2:  adrp    x20, up_name_buf
    add     x20, x20, :lo12:up_name_buf
    mov     w0, #31
    b       3f
1:  adrp    x20, up_pass_buf
    add     x20, x20, :lo12:up_pass_buf
    mov     w0, #63
3:  str     w0, [sp, #24]
    mov     x0, x20
    bl      us_strlen
    ldr     w1, [sp, #24]
    cmp     w0, w1
    b.ge    upk_yes
    strb    w19, [x20, x0]
    add     w0, w0, #1
    strb    wzr, [x20, x0]
    b       upk_yes
upk_tab:
    adrp    x0, up_focus
    add     x0, x0, :lo12:up_focus
    ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
    b       upk_yes
upk_up:
    adrp    x0, up_sel
    add     x0, x0, :lo12:up_sel
    ldr     w1, [x0]
    cbz     w1, upk_yes
    sub     w1, w1, #1
    str     w1, [x0]
    b       upk_yes
upk_down:
    bl      users_count
    adrp    x1, up_sel
    add     x1, x1, :lo12:up_sel
    ldr     w2, [x1]
    add     w2, w2, #1
    cmp     w2, w0
    b.ge    upk_yes
    str     w2, [x1]
    b       upk_yes
upk_enter:
    bl      users_is_admin
    cbz     w0, 1f
    mov     w0, #600
    b       2f
1:  mov     w0, #602
2:  bl      users_panel_action
    b       upk_yes
upk_back:
    adrp    x0, up_focus
    add     x0, x0, :lo12:up_focus
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x20, up_name_buf
    add     x20, x20, :lo12:up_name_buf
    b       2f
1:  adrp    x20, up_pass_buf
    add     x20, x20, :lo12:up_pass_buf
2:  mov     x0, x20
    bl      us_strlen
    cbz     w0, upk_yes
    sub     w0, w0, #1
    strb    wzr, [x20, x0]
upk_yes:
    mov     w0, #1
    b       upk_ret
upk_no:
    mov     w0, #0
upk_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// up_field: w0=x w1=y w2=w x3=rotulo x4=buf w5=mascara
//           w6=acao clique (foco registado via set_hit)
up_field:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    str     x3, [sp, #40]
    str     x4, [sp, #48]
    str     w5, [sp, #56]
    mov     w3, #40
    mov     w4, w6
    bl      set_hit
    bl      clip_set_full           // clip residual corta rotulo
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #40
    mov     w4, #10
    movz    w5, #65535
    movk    w5, #255, lsl #16
    movz    w6, #58066
    movk    w6, #233, lsl #16
    bl      gradient_squircle_rect
    add     w0, w19, #12
    add     w1, w20, #4
    ldr     x2, [sp, #40]
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    ldr     w0, [sp, #56]
    cbz     w0, 1f
    adrp    x0, login_show_buf
    add     x0, x0, :lo12:login_show_buf
    ldr     x1, [sp, #48]
    mov     w2, #0
2:  ldrb    w3, [x1, x2]
    cbz     w3, 3f
    cmp     w2, #32
    b.ge    3f
    mov     w3, #'*'
    strb    w3, [x0, x2]
    add     w2, w2, #1
    b       2b
3:  strb    wzr, [x0, x2]
    adrp    x2, login_show_buf
    add     x2, x2, :lo12:login_show_buf
    b       4f
1:  ldr     x2, [sp, #48]
4:  add     w0, w19, #12
    add     w1, w20, #20
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// set_draw_users: detalhe da seccao Usuarios. Regs do
// settings_draw: w19=cx w20=cy w21=cw w22=ch, dx/dw na pilha.
set_draw_users:
    ldr     w27, [sp, #64]          // dx
    ldr     w28, [sp, #68]          // dw
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w23, w27                // dx
    mov     w24, w28                // dw
    mov     w25, w20                // cy
    bl      clip_set_full           // botoes deixam clip
    bl      users_is_admin
    mov     w26, w0                 // admin?
    // cartao da lista
    mov     w0, w23
    add     w1, w25, #78
    mov     w2, w24
    mov     w3, #150
    bl      set_card
    // linhas
    bl      users_count
    mov     w21, w0                 // n
    adrp    x0, up_sel
    add     x0, x0, :lo12:up_sel
    ldr     w22, [x0]
    cmp     w22, w21
    b.lt    1f
    mov     w22, #0
    adrp    x0, up_sel
    add     x0, x0, :lo12:up_sel
    str     wzr, [x0]
1:  // base visivel: manter selecao visivel (6 linhas)
    mov     w0, #0
    cmp     w22, #6
    b.lt    2f
    sub     w0, w22, #5
2:  adrp    x1, up_row_base
    add     x1, x1, :lo12:up_row_base
    str     w0, [x1]
    mov     w19, w0                 // i = base
    mov     w20, #0                 // linha visivel
sdu_loop:
    cmp     w20, #5
    b.ge    sdu_form
    cmp     w19, w21
    b.ge    sdu_form
    cbnz    w26, 3f
    // comum: so a propria conta aparece
    mov     w0, w19
    bl      users_name_at
    mov     x1, x0
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    bl      us_streq
    cbz     w0, sdu_next
3:  mov     w0, #34
    mul     w0, w20, w0
    add     w0, w0, w25
    add     w0, w0, #94             // y da linha
    str     w0, [sp, #72]
    cmp     w19, w22
    b.ne    4f
    cbnz    w26, 5f
4:  b       6f
5:  add     w0, w23, #8
    ldr     w1, [sp, #72]
    sub     w2, w24, #16
    mov     w3, #32
    mov     w4, #9
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_squircle_rect
6:  // clique na linha
    add     w0, w23, #8
    ldr     w1, [sp, #72]
    sub     w2, w24, #16
    mov     w3, #32
    add     w4, w20, #610
    bl      set_hit
    // avatar mini + nome + papel
    add     w0, w23, #30
    ldr     w1, [sp, #72]
    add     w1, w1, #16
    mov     w2, #11
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      fill_circle
    mov     w0, w19
    bl      users_name_at
    mov     x2, x0
    add     w0, w23, #52
    ldr     w1, [sp, #72]
    add     w1, w1, #8
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      draw_text_t
    mov     w0, w19
    bl      users_role_at
    cmp     w0, #2
    b.eq    7f
    cmp     w0, #1
    b.eq    8f
    adrp    x2, str_up_comum
    add     x2, x2, :lo12:str_up_comum
    b       9f
8:  adrp    x2, str_users_admin
    add     x2, x2, :lo12:str_users_admin
    b       9f
7:  adrp    x2, str_up_guard_role
    add     x2, x2, :lo12:str_up_guard_role
9:  add     w0, w23, #220
    ldr     w1, [sp, #72]
    add     w1, w1, #8
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_t
    add     w20, w20, #1
sdu_next:
    add     w19, w19, #1
    b       sdu_loop
sdu_form:
    // formulario abaixo da lista
    add     w19, w25, #240          // y formulario
    cbz     w26, sdu_common_form
    mov     w0, w23
    mov     w1, w19
    lsr     w2, w24, #1
    sub     w2, w2, #6
    adrp    x3, str_login_user
    add     x3, x3, :lo12:str_login_user
    adrp    x4, up_name_buf
    add     x4, x4, :lo12:up_name_buf
    mov     w5, #0
    mov     w6, #604
    bl      up_field
    lsr     w0, w24, #1
    add     w0, w23, w0
    add     w0, w0, #6
    mov     w1, w19
    lsr     w2, w24, #1
    sub     w2, w2, #6
    adrp    x3, str_login_pass
    add     x3, x3, :lo12:str_login_pass
    adrp    x4, up_pass_buf
    add     x4, x4, :lo12:up_pass_buf
    mov     w5, #1
    mov     w6, #605
    bl      up_field
    add     w19, w19, #50
    // papel + botoes
    adrp    x0, up_new_role
    add     x0, x0, :lo12:up_new_role
    ldr     w0, [x0]
    mov     w1, w19
    mov     w2, #180
    cbz     w0, 1f
    adrp    x3, str_users_admin
    add     x3, x3, :lo12:str_users_admin
    b       2f
1:  adrp    x3, str_users_comum
    add     x3, x3, :lo12:str_users_comum
2:  mov     w0, w23
    mov     w4, #603
    mov     w5, #0
    bl      set_btn
    add     w0, w23, #190
    mov     w1, w19
    mov     w2, #180
    adrp    x3, str_users_new
    add     x3, x3, :lo12:str_users_new
    mov     w4, #600
    mov     w5, #1
    bl      set_btn
    add     w19, w19, #46
    mov     w0, w23
    mov     w1, w19
    mov     w2, #180
    adrp    x3, str_up_changepass
    add     x3, x3, :lo12:str_up_changepass
    mov     w4, #602
    mov     w5, #0
    bl      set_btn
    add     w0, w23, #190
    mov     w1, w19
    mov     w2, #180
    adrp    x3, str_users_delete
    add     x3, x3, :lo12:str_users_delete
    mov     w4, #601
    mov     w5, #0
    bl      set_btn
    b       sdu_status
sdu_common_form:
    mov     w0, w23
    mov     w1, w19
    mov     w2, w24
    adrp    x3, str_login_newpass
    add     x3, x3, :lo12:str_login_newpass
    adrp    x4, up_pass_buf
    add     x4, x4, :lo12:up_pass_buf
    mov     w5, #1
    mov     w6, #605
    bl      up_field
    add     w19, w19, #50
    mov     w0, w23
    mov     w1, w19
    mov     w2, #200
    adrp    x3, str_up_changepass
    add     x3, x3, :lo12:str_up_changepass
    mov     w4, #602
    mov     w5, #1
    bl      set_btn
sdu_status:
    add     w19, w19, #46
    mov     w0, w23
    mov     w1, w19
    mov     w2, #180
    adrp    x3, str_up_logout
    add     x3, x3, :lo12:str_up_logout
    mov     w4, #606
    mov     w5, #0
    bl      set_btn
    adrp    x0, up_status
    add     x0, x0, :lo12:up_status
    ldr     x2, [x0]
    cbz     x2, 1f
    add     w0, w23, #200
    add     w1, w19, #10
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      draw_text_t
1:  add     w19, w19, #44
    mov     w0, w23
    mov     w1, w19
    adrp    x2, str_users_guard_note
    add     x2, x2, :lo12:str_users_guard_note
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      draw_text_small
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    // settings_draw despacha com b (sem bl): sair pelo
    // epilogo dele, como as outras seccoes. Um ret aqui
    // vazava a frame de 96 B do settings_draw e o
    // content_done saltava para um x30 lixo (sem dock/
    // barra, redesenhos parciais sobre a janela).
    b       set_draw_done

.section .rodata,"a",@progbits
ses_str_sistema:    .asciz "Sistema"
ses_str_syscfg:     .asciz "Sistema/Configura\303\247\303\265es"
ses_str_usersdb:    .asciz "Sistema/Configura\303\247\303\265es/usuarios.db"
ses_str_usuario:    .asciz "Usu\303\241rio"
ses_str_usuario_slash: .asciz "Usu\303\241rio/"
.align 3
ses_subfolders:
    .quad ses_sf_docs, ses_sf_imgs, ses_sf_mus, ses_sf_vids
    .quad ses_sf_down, ses_sf_apps, ses_sf_cfg
ses_sf_docs: .asciz "Documentos"
ses_sf_imgs: .asciz "Imagens"
ses_sf_mus:  .asciz "M\303\272sicas"
ses_sf_vids: .asciz "V\303\255deos"
ses_sf_down: .asciz "Downloads"
ses_sf_apps: .asciz "Aplicativos"
ses_sf_cfg:  .asciz "Configura\303\247\303\265es"
str_login_sub:      .asciz "PiOS-ASM"
str_login_brand:    .asciz "PiOS-ASM"
str_login_hint:     .asciz "Tab alterna o campo - Enter entra"
str_login_nosd:     .asciz "Sem cart\343o SD: sess\343o tempor\341ria, nada fica gravado."
str_login_needuser: .asciz "Escreva o usu\341rio."
str_login_changetitle: .asciz "Trocar a senha"
str_login_newpass:  .asciz "Nova senha"
str_login_confirm:  .asciz "Confirmar a nova senha"
str_login_changebtn: .asciz "Trocar a senha"
str_login_short:    .asciz "A senha precisa de pelo menos 4 caracteres."
str_login_mismatch: .asciz "As senhas n\343o conferem."
str_login_same:     .asciz "Escolha uma senha diferente da inicial."
str_up_created:     .asciz "Usu\341rio criado, com a pasta dele."
str_up_exists:      .asciz "J\341 existe um usu\341rio com esse nome."
str_up_badname:     .asciz "Nome inv\341lido (letras, d\355gitos, . _ -)."
str_up_denied:      .asciz "Sem permiss\343o para isso."
str_up_del_confirm: .asciz "Excluir mesmo? Clique de novo para confirmar."
str_up_deleted:     .asciz "Usu\341rio e pasta exclu\355dos."
str_up_pass_changed: .asciz "Senha trocada."
str_up_changepass:  .asciz "Trocar a senha"
str_up_logout:      .asciz "Terminar sess\343o"
str_up_guard_role:  .asciz "Guard (suprema)"
str_up_comum:       .asciz "Comum"

.section .bss,"aw",@nobits
.align 3
users_fs_ok:    .word 0
login_active:   .word 0
login_mode:     .word 0
login_focus:    .word 0
login_card_x:   .word 0
login_card_y:   .word 0
login_msg:      .quad 0
login_full_draw: .word 0
entropy_ctr:    .quad 0
up_sel:         .word 0
up_row_base:    .word 0
up_focus:       .word 0
up_new_role:    .word 0
up_del_pending: .word 0
up_status:      .quad 0
login_user_buf: .space 32
login_pass_buf: .space 64
login_pass2_buf: .space 64
login_show_buf: .space 64
up_name_buf:    .space 32
up_pass_buf:    .space 64
up_tmp_name:    .space 32
ses_salt_buf:   .space 16
ses_path_buf:   .space 128
ses_path2_buf:  .space 192
users_db_buf:   .space 8704
