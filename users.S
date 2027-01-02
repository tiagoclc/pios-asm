.section .text,"ax",@progbits
// ============================================================
// Utilizadores, sessao e inicio de sessao -- modulo novo em
// assembly (depende de fs4.S: SHA-256 com sal, nomes UTF-8).
// Formato de usuarios.db e regras em
// docs/PIOSFS-V4-E-USUARIOS.md; modelo em tools/piosfs4.py.
// Ligado ao sistema por session.S (ecra de inicio de sessao,
// Configuracoes > Usuarios, permissoes no fs.S sobre o PiOSFS
// atual). Provas: tools/test_users.py. Nada em Pi real.
//
// Papeis: 0 comum, 1 administrador, 2 guard. A conta suprema
// chama-se "guard" (uid 0): nome curto pedido pelo utilizador,
// sem nomes herdados de outros sistemas. guard nao pode ser
// excluido nem rebaixado e so guard muda a senha do guard.
// Senhas: so hash SHA-256 iterado com sal de 16 B (fs4_pass_
// hash); nunca texto simples. guard nasce com senha inicial
// 1234 e flags bit0: aviso para trocar no 1o inicio de sessao
// (users_login devolve 3 com a sessao aberta). Administrador
// tem os mesmos poderes do guard (so o guard nao se exclui).
// O sal vem de quem chama (gancho de entropia da integracao:
// RNG do BCM2837 + temporizador; nunca constante em producao).
//
// API (tabela em RAM, max 64 utilizadores, registos de 128 B
// iguais aos do arquivo: uid u16@0, papel@2, flags@3,
// nome[32]@4, exibicao[40]@36, sal[16]@76, hash[32]@92,
// iteracoes u32@124):
//   users_load        x0=buf w1=len -> w0=n/-1
//   users_count       -> w0
//   users_find        x0=nome -> w0=indice/-1
//   users_login       x0=nome x1=senha w2=len -> w0=0 ok
//                     (sessao definida), 1 senha errada,
//                     2 sem utilizador, 3 senha inicial por
//                     trocar (sessao definida + aviso)
//   users_logout      limpa a sessao
//   users_create      x0=nome w1=papel(0/1) x2=senha w3=len
//                     x4=sal16 w5=iteracoes -> w0=uid/-1
//                     (exige sessao admin/guard; len=0 nasce
//                     para definir senha no 1o inicio)
//   users_delete      x0=nome -> w0=0/-1 (admin/guard; nunca
//                     guard, nunca a propria conta)
//   users_set_password x0=nome x1=senha w2=len x3=sal16
//                     w4=iteracoes -> w0=0/-1 (propria conta,
//                     admin excepto guard, guard qualquer)
//   users_serialize   x0=out -> w0=bytes (cabecalho 512 B +
//                     registos; gravar em usuarios.db)
//   users_home_path   x0=out w1=max -> w0=bytes/-1
//                     "Usuario/<login>" para todos (guard
//                     incluido: Usuario/guard)
//   users_prefs_path  idem; guard: settings.cfg do sistema,
//                     outros: <casa>/Configuracoes/
//                     preferencias.cfg
// Globais: session_uid (i32, -1 sem sessao), session_role,
// session_name[32], users_last_error (1 sem permissao,
// 2 ja existe, 3 invalido, 4 tabela cheia, 5 nao encontrado,
// 6 protegido).
// Creditos do sistema: Desenvolvido por tiagoclc
// ============================================================

.equ US_MAX, 64
.equ US_REC, 128

// us_strlen: x0=str -> w0
us_strlen:
    mov     w2, #0
1:  ldrb    w1, [x0, x2]
    cbz     w1, 2f
    add     w2, w2, #1
    b       1b
2:  mov     w0, w2
    ret

// us_streq: x0=a x1=b -> w0=1/0
us_streq:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// us_rec: w0=indice -> x0=ptr registo
us_rec:
    adrp    x1, users_table
    add     x1, x1, :lo12:users_table
    mov     w2, #US_REC
    mul     w0, w0, w2
    add     x0, x1, w0, uxtw
    ret

us_fail:                            // w0=codigo -> w0=-1
    adrp    x1, users_last_error
    add     x1, x1, :lo12:users_last_error
    str     w0, [x1]
    mov     w0, #-1
    ret

users_count:
    adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    ldr     w0, [x0]
    ret

users_load:
    cmp     w1, #512
    b.lo    9f
    ldr     x2, [x0]
    movz    x3, #18768   // "PIOSUS01"
    movk    x3, #21327, lsl #16
    movk    x3, #21333, lsl #32
    movk    x3, #12592, lsl #48
    cmp     x2, x3
    b.ne    9f
    ldr     w2, [x0, #8]            // versao
    cmp     w2, #1
    b.ne    9f
    ldr     w2, [x0, #12]           // n
    cmp     w2, #US_MAX
    b.hi    9f
    mov     w3, #US_REC
    mul     w3, w2, w3
    add     w3, w3, #512
    cmp     w1, w3
    b.lo    9f
    add     x0, x0, #512
    adrp    x1, users_table
    add     x1, x1, :lo12:users_table
    mov     w3, #US_REC
    mul     w3, w2, w3
    cbz     w3, 2f
1:  ldrb    w4, [x0], #1
    strb    w4, [x1], #1
    subs    w3, w3, #1
    b.ne    1b
2:  adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    str     w2, [x0]
    mov     w0, w2
    ret
9:  mov     w0, #3
    b       us_fail

users_find:
    stp     x19, x20, [sp, #-32]!
    str     x21, [sp, #16]
    str     x30, [sp, #24]
    mov     x19, x0
    mov     w20, #0
1:  adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    ldr     w0, [x0]
    cmp     w20, w0
    b.ge    9f
    mov     w0, w20
    bl      us_rec
    add     x0, x0, #4              // nome
    mov     x1, x19
    bl      us_streq
    cbnz    w0, 8f
    add     w20, w20, #1
    b       1b
8:  mov     w0, w20
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #24]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

users_login:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x1                 // senha
    mov     w20, w2                 // len
    bl      users_find              // x0=nome
    cmp     w0, #0
    b.lt    login_sem
    mov     w21, w0                 // indice
    bl      us_rec
    mov     x22, x0                 // registo
1:  mov     x0, x19
    mov     w1, w20
    add     x2, x22, #76            // sal
    ldr     w3, [x22, #124]         // iteracoes
    add     x4, sp, #40             // hash calculado (32 B)
    bl      fs4_pass_hash
    add     x0, sp, #40
    add     x1, x22, #92            // hash guardado
    mov     w2, #32
    bl      fs4_ct_equal
    cbz     w0, login_errada
    ldrh    w0, [x22]
    adrp    x1, session_uid
    add     x1, x1, :lo12:session_uid
    str     w0, [x1]
    ldrb    w0, [x22, #2]
    adrp    x1, session_role
    add     x1, x1, :lo12:session_role
    str     w0, [x1]
    add     x0, x22, #4
    adrp    x1, session_name
    add     x1, x1, :lo12:session_name
    mov     w2, #32
1:  ldrb    w3, [x0], #1
    strb    w3, [x1], #1
    subs    w2, w2, #1
    b.ne    1b
    ldrb    w0, [x22, #3]           // flags bit0: senha inicial
    tbz     w0, #0, 2f              // por trocar: sessao + aviso
    mov     w0, #3
    b       login_ret
2:  mov     w0, #0
    b       login_ret
login_errada:
    mov     w0, #1
    b       login_ret
login_sem:
    mov     w0, #2
login_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

users_logout:
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    str     wzr, [x0]
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    strb    wzr, [x0]
    ret

// us_actor_admin: w0=1 se sessao admin/guard
us_actor_admin:
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    ldr     w0, [x0]
    cmp     w0, #1
    cset    w0, ge
    ret
9:  mov     w0, #0
    ret

users_create:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // nome
    mov     w20, w1                 // papel
    mov     x21, x2                 // senha
    mov     w22, w3                 // len
    mov     x23, x4                 // sal
    mov     w24, w5                 // iteracoes
    bl      us_actor_admin
    cbz     w0, uc_perm
    cmp     w20, #1
    b.hi    uc_invalido             // guard nao se cria (unico)
    mov     x0, x19
    bl      us_strlen
    cbz     w0, uc_invalido
    cmp     w0, #31
    b.hi    uc_invalido
    mov     w1, w0
    mov     x0, x19
    bl      fs4_name_validate
    cbz     w0, uc_invalido
    mov     x0, x19
    bl      users_find
    cmp     w0, #0
    b.ge    uc_existe
    adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    ldr     w0, [x0]
    cmp     w0, #US_MAX
    b.ge    uc_cheia
    // novo uid = maior uid + 1
    mov     w1, #0                  // maior
    mov     w2, #0                  // i
1:  adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    ldr     w0, [x0]
    cmp     w2, w0
    b.ge    2f
    mov     w0, w2
    stp     w1, w2, [sp, #56]
    bl      us_rec
    ldp     w1, w2, [sp, #56]
    ldrh    w3, [x0]
    cmp     w3, w1
    b.le    3f
    mov     w1, w3
3:  add     w2, w2, #1
    b       1b
2:  add     w1, w1, #1              // uid novo
    str     w1, [sp, #56]
    adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    ldr     w0, [x0]
    bl      us_rec                  // registo novo em x0
    mov     x9, x0
    mov     w2, #US_REC
1:  strb    wzr, [x9], #1
    subs    w2, w2, #1
    b.ne    1b
    ldr     w1, [sp, #56]
    strh    w1, [x0]
    strb    w20, [x0, #2]
    cbz     w22, 4f
    strb    wzr, [x0, #3]
    b       5f
4:  mov     w2, #1                  // definir senha no 1o inicio
    strb    w2, [x0, #3]
5:  add     x1, x0, #4              // nome + exibicao = nome
    mov     x2, x19
1:  ldrb    w3, [x2], #1
    strb    w3, [x1], #1
    cbnz    w3, 1b
    add     x1, x0, #36
    mov     x2, x19
1:  ldrb    w3, [x2], #1
    strb    w3, [x1], #1
    cbnz    w3, 1b
    add     x1, x0, #76             // sal
    mov     x2, x23
    mov     w3, #16
1:  ldrb    w4, [x2], #1
    strb    w4, [x1], #1
    subs    w3, w3, #1
    b.ne    1b
    str     w24, [x0, #124]
    str     x0, [sp, #64]
    mov     x0, x21                 // hash (senha vazia se len=0:
    mov     w1, w22                 // nunca valida, flags manda
    mov     x2, x23                 // definir no 1o inicio)
    mov     w3, w24
    ldr     x4, [sp, #64]
    add     x4, x4, #92
    bl      fs4_pass_hash
    adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    ldr     w0, [sp, #56]           // uid
    b       uc_ret
uc_perm:
    mov     w0, #1
    bl      us_fail
    b       uc_ret
uc_existe:
    mov     w0, #2
    bl      us_fail
    b       uc_ret
uc_invalido:
    mov     w0, #3
    bl      us_fail
    b       uc_ret
uc_cheia:
    mov     w0, #4
    bl      us_fail
uc_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

users_delete:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      us_actor_admin
    cbz     w0, ud_perm
    mov     x0, x19
    bl      users_find
    cmp     w0, #0
    b.lt    ud_sem
    mov     w20, w0
    bl      us_rec
    ldrb    w1, [x0, #2]
    cmp     w1, #2
    b.eq    ud_protegido            // guard nunca se exclui
    ldrh    w1, [x0]
    adrp    x2, session_uid
    add     x2, x2, :lo12:session_uid
    ldr     w2, [x2]
    cmp     w1, w2
    b.eq    ud_protegido            // nem a propria conta
    // compactar a tabela
    mov     w0, w20
    bl      us_rec
    mov     x1, x0                  // destino
    add     x2, x0, #US_REC         // origem
    adrp    x3, users_n
    add     x3, x3, :lo12:users_n
    ldr     w3, [x3]
    sub     w3, w3, w20
    sub     w3, w3, #1
    mov     w4, #US_REC
    mul     w3, w3, w4
    cbz     w3, 2f
1:  ldrb    w4, [x2], #1
    strb    w4, [x1], #1
    subs    w3, w3, #1
    b.ne    1b
2:  adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    ldr     w1, [x0]
    sub     w1, w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       ud_ret
ud_perm:
    mov     w0, #1
    bl      us_fail
    b       ud_ret
ud_sem:
    mov     w0, #5
    bl      us_fail
    b       ud_ret
ud_protegido:
    mov     w0, #6
    bl      us_fail
ud_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

users_set_password:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #32]
    str     x30, [sp, #40]
    mov     x19, x0                 // nome alvo
    mov     x20, x1                 // senha
    mov     w21, w2                 // len
    mov     x22, x3                 // sal novo
    mov     w23, w4                 // iteracoes
    cbz     w21, usp_invalido
    mov     x0, x19
    bl      users_find
    cmp     w0, #0
    b.lt    usp_sem
    bl      us_rec
    mov     x9, x0                  // registo alvo
    str     x9, [sp, #48]
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    usp_perm
    ldrh    w1, [x9]
    cmp     w0, w1
    b.eq    usp_ok                  // propria conta
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    usp_ok                  // guard: qualquer conta
    cmp     w0, #1
    b.ne    usp_perm
    // administrador tem os mesmos poderes do guard
usp_ok:
    ldr     x9, [sp, #48]
    add     x0, x9, #76
    mov     x1, x22
    mov     w2, #16
1:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    w2, w2, #1
    b.ne    1b
    str     w23, [x9, #124]
    ldrb    w0, [x9, #3]
    and     w0, w0, #0xFE           // limpa "definir senha"
    strb    w0, [x9, #3]
    mov     x0, x20
    mov     w1, w21
    mov     x2, x22
    mov     w3, w23
    ldr     x4, [sp, #48]
    add     x4, x4, #92
    bl      fs4_pass_hash
    mov     w0, #0
    b       usp_ret
usp_perm:
    mov     w0, #1
    bl      us_fail
    b       usp_ret
usp_sem:
    mov     w0, #5
    bl      us_fail
    b       usp_ret
usp_invalido:
    mov     w0, #3
    bl      us_fail
usp_ret:
    ldr     x30, [sp, #40]
    ldr     x23, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

users_serialize:
    mov     x1, x0
    mov     w2, #512
1:  strb    wzr, [x1], #1
    subs    w2, w2, #1
    b.ne    1b
    adrp    x2, str_us_magic
    add     x2, x2, :lo12:str_us_magic
    ldr     x3, [x2]
    str     x3, [x0]
    mov     w2, #1
    str     w2, [x0, #8]
    adrp    x2, users_n
    add     x2, x2, :lo12:users_n
    ldr     w2, [x2]
    str     w2, [x0, #12]
    add     x1, x0, #512
    adrp    x2, users_table
    add     x2, x2, :lo12:users_table
    adrp    x3, users_n
    add     x3, x3, :lo12:users_n
    ldr     w3, [x3]
    mov     w4, #US_REC
    mul     w3, w3, w4
    mov     w0, w3
    add     w0, w0, #512
    cbz     w3, 2f
1:  ldrb    w4, [x2], #1
    strb    w4, [x1], #1
    subs    w3, w3, #1
    b.ne    1b
2:  ret

// us_path_join: x0=out w1=max x2=prefixo x3=sufixo(ou 0)
// -> w0=bytes sem NUL, ou -1 se nao couber. Escreve NUL final.
us_path_join:
    mov     w4, #0                  // escritos
    mov     x5, x2
1:  ldrb    w6, [x5], #1
    cbz     w6, 2f
    add     w7, w4, #1
    cmp     w7, w1
    b.ge    9f
    strb    w6, [x0, x4]
    add     w4, w4, #1
    b       1b
2:  cbz     x3, 8f
    mov     x5, x3
1:  ldrb    w6, [x5], #1
    cbz     w6, 8f
    add     w7, w4, #1
    cmp     w7, w1
    b.ge    9f
    strb    w6, [x0, x4]
    add     w4, w4, #1
    b       1b
8:  strb    wzr, [x0, x4]
    mov     w0, w4
    ret
9:  mov     w0, #-1
    ret

users_home_path:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    mov     x0, x19
    mov     w1, w20
    adrp    x2, str_us_home_prefix
    add     x2, x2, :lo12:str_us_home_prefix  // "Usuario/" UTF-8
    adrp    x3, session_name
    add     x3, x3, :lo12:session_name
    bl      us_path_join
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

users_prefs_path:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    b.eq    1f
    // casa + "/Configuracoes/preferencias.cfg" (UTF-8)
    add     x0, sp, #24             // tmp 24 B chega? nao: casa
    b       2f                      // ate 39 B -> usar buffer maior
1:  mov     x0, x19
    mov     w1, w20
    adrp    x2, str_us_prefs_guard
    add     x2, x2, :lo12:str_us_prefs_guard
    mov     x3, #0
    bl      us_path_join
    b       10f
2:  sub     sp, sp, #96
    mov     x0, sp
    mov     w1, #96
    bl      users_home_path
    cmp     w0, #0
    b.lt    3f
    mov     x0, x19
    mov     w1, w20
    mov     x2, sp
    adrp    x3, str_us_prefs_suffix
    add     x3, x3, :lo12:str_us_prefs_suffix
    bl      us_path_join
3:  add     sp, sp, #96
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- modelo ligado ao sistema (sobre o PiOSFS atual) ----------
// users_internal=1: operacoes internas do nucleo (arranque,
// gravar usuarios.db, criar pastas) passam sem sessao. Nunca
// fica ligado durante uso normal: quem liga desliga logo.
// users_perm_path: x0=caminho w1=1 escrita/0 leitura -> w0=1/0
//   sem sessao: nada. guard/administrador (papel>=1): tudo,
//   veem todas as pastas. Comum: le /Sistema (exceto
//   usuarios.db) sem escrever; le/escreve so na propria
//   Usuário/<login>/...; a pasta de outro utilizador (e as
//   pastas legadas Usuário/Documentos etc.) nem aparece:
//   leitura negada = escondida nas listas/busca/seletores
//   (fs.S filtra por aqui); raiz so mostra Sistema e Usuário.
us_comp_eq:                         // x0=ptr x1=str -> w0, x2=fim
    mov     x2, x0
1:  ldrb    w3, [x1], #1
    cbz     w3, 2f
    ldrb    w4, [x2], #1
    cmp     w3, w4
    b.ne    9f
    b       1b
2:  ldrb    w4, [x2]
    cbz     w4, 8f
    cmp     w4, #'/'
    b.ne    9f
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

users_perm_path:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #24]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    ldr     w0, [x0]
    cbnz    w0, perm_yes
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    perm_no
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    ldr     w0, [x0]
    cmp     w0, #1
    b.ge    perm_yes                // admin = guard: tudo
    cbz     x19, perm_no
    mov     x21, x19                // varrer ".." em qualquer
perm_scan_dd:                       // componente (fs resolve-o)
    ldrb    w0, [x21]
    cbz     w0, perm_skip_slash
    cmp     w0, #'.'
    b.ne    perm_scan_next
    ldrb    w0, [x21, #1]
    cmp     w0, #'.'
    b.ne    perm_scan_next
    ldrb    w0, [x21, #2]
    cbz     w0, perm_no
    cmp     w0, #'/'
    b.eq    perm_no
perm_scan_next:
    ldrb    w0, [x21], #1
    cbz     w0, perm_skip_slash
    cmp     w0, #'/'
    b.ne    perm_scan_next
    b       perm_scan_dd
perm_skip_slash:
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    1f
    add     x19, x19, #1
    b       perm_skip_slash
1:  cbz     w0, perm_root           // "" ou "/" = raiz
    mov     x0, x19
    adrp    x1, str_us_dotdot
    add     x1, x1, :lo12:str_us_dotdot
    bl      us_comp_eq
    cbnz    w0, perm_no             // ".." nunca p/ comum
    mov     x0, x19
    adrp    x1, str_us_dot
    add     x1, x1, :lo12:str_us_dot
    bl      us_comp_eq
    cbz     w0, 2f
    ldrb    w0, [x2]
    cbz     w0, perm_root
    add     x19, x2, #1
    b       perm_skip_slash
2:  mov     x0, x19
    adrp    x1, str_us_sistema
    add     x1, x1, :lo12:str_us_sistema
    bl      us_comp_eq
    cbz     w0, 3f
    cbnz    w20, perm_no            // comum nao escreve sistema
    mov     x21, x2                 // resto; us_streq destroi x2
    mov     x0, x21                 // resto "/Configuracoes/..."
    adrp    x1, str_us_usersdb_rest
    add     x1, x1, :lo12:str_us_usersdb_rest
    bl      us_streq
    cbnz    w0, perm_no             // usuarios.db nem le
    mov     x0, x21
    adrp    x1, str_us_ssh_rest
    add     x1, x1, :lo12:str_us_ssh_rest
    bl      us_streq
    cbnz    w0, perm_no             // chave SSH nem ve
    mov     x0, x21
    adrp    x1, str_us_ssh_prefix
    add     x1, x1, :lo12:str_us_ssh_prefix
    mov     w2, #5
    bl      fimm_prefix
    cbnz    w0, perm_no
    b       perm_yes
3:  mov     x0, x19
    adrp    x1, str_us_usuario
    add     x1, x1, :lo12:str_us_usuario
    bl      us_comp_eq
    cbz     w0, perm_no             // raiz: so Sistema/Usuario
    ldrb    w0, [x2]
    cbz     w0, perm_root           // "Usuario" contentor
    add     x19, x2, #1             // segundo componente
    mov     x0, x19
    adrp    x1, str_us_dotdot
    add     x1, x1, :lo12:str_us_dotdot
    bl      us_comp_eq
    cbnz    w0, perm_no
    mov     x0, x19
    adrp    x1, session_name
    add     x1, x1, :lo12:session_name
    bl      us_comp_eq
    cbz     w0, perm_no             // pasta alheia: escondida
    b       perm_yes                // propria pasta: tudo
perm_root:
    cbnz    w20, perm_no
perm_yes:
    mov     w0, #1
    b       perm_ret
perm_no:
    mov     w0, #0
perm_ret:
    ldr     x30, [sp, #24]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

users_is_admin:
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    ldr     w0, [x0]
    cmp     w0, #1
    cset    w0, ge
    ret
9:  mov     w0, #0
    ret

// users_init_guard: x0=sal16 w1=iteracoes. Tabela so com
// guard, senha inicial 1234 (hash+salt, nunca texto simples)
// e flags bit0 = avisar para trocar no 1o inicio de sessao.
users_init_guard:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, users_table
    add     x0, x0, :lo12:users_table
    mov     w1, #US_REC
1:  strb    wzr, [x0], #1
    subs    w1, w1, #1
    b.ne    1b
    adrp    x0, users_table
    add     x0, x0, :lo12:users_table
    mov     w1, #2
    strb    w1, [x0, #2]            // papel guard
    mov     w1, #1
    strb    w1, [x0, #3]            // trocar senha inicial
    add     x1, x0, #4
    adrp    x2, str_us_guard
    add     x2, x2, :lo12:str_us_guard
1:  ldrb    w3, [x2], #1
    strb    w3, [x1], #1
    cbnz    w3, 1b
    add     x1, x0, #36
    adrp    x2, str_us_guard
    add     x2, x2, :lo12:str_us_guard
1:  ldrb    w3, [x2], #1
    strb    w3, [x1], #1
    cbnz    w3, 1b
    add     x1, x0, #76
    mov     x2, x19
    mov     w3, #16
1:  ldrb    w4, [x2], #1
    strb    w4, [x1], #1
    subs    w3, w3, #1
    b.ne    1b
    str     w20, [x0, #124]
    adrp    x0, str_us_1234
    add     x0, x0, :lo12:str_us_1234
    mov     w1, #4
    mov     x2, x19
    mov     w3, w20
    adrp    x4, users_table
    add     x4, x4, :lo12:users_table
    add     x4, x4, #92
    bl      fs4_pass_hash
    adrp    x0, users_n
    add     x0, x0, :lo12:users_n
    mov     w1, #1
    str     w1, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

users_name_at:                      // w0=i -> x0=nome ou 0
    stp     x29, x30, [sp, #-16]!
    cmp     w0, #0
    b.lt    9f
    adrp    x1, users_n
    add     x1, x1, :lo12:users_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    bl      us_rec
    add     x0, x0, #4
    b       8f
9:  mov     x0, #0
8:  ldp     x29, x30, [sp], #16
    ret

users_role_at:                      // w0=i -> w0=papel/-1
    stp     x29, x30, [sp, #-16]!
    cmp     w0, #0
    b.lt    9f
    adrp    x1, users_n
    add     x1, x1, :lo12:users_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    bl      us_rec
    ldrb    w0, [x0, #2]
    b       8f
9:  mov     w0, #-1
8:  ldp     x29, x30, [sp], #16
    ret

users_flags_at:                     // w0=i -> w0=flags/-1
    stp     x29, x30, [sp, #-16]!
    cmp     w0, #0
    b.lt    9f
    adrp    x1, users_n
    add     x1, x1, :lo12:users_n
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    9f
    bl      us_rec
    ldrb    w0, [x0, #3]
    b       8f
9:  mov     w0, #-1
8:  ldp     x29, x30, [sp], #16
    ret


.section .rodata,"a",@progbits
str_us_magic:       .ascii "PIOSUS01"
// Caminhos no PiOSFS sao UTF-8 (como fs.S):
str_us_usuario:     .asciz "Usu\303\241rio"
str_us_sistema:     .asciz "Sistema"
str_us_dot:         .asciz "."
str_us_dotdot:      .asciz ".."
str_us_guard:       .asciz "guard"
str_us_1234:        .asciz "1234"
str_us_usersdb_rest: .asciz "/Configura\303\247\303\265es/usuarios.db"
str_us_ssh_rest: .asciz "/SSH"
str_us_ssh_prefix: .asciz "/SSH/"
str_us_home_prefix: .asciz "Usu\303\241rio/"
str_us_prefs_guard: .asciz "Sistema/Configura\303\247\303\265es/settings.cfg"
str_us_prefs_suffix: .asciz "/Configura\303\247\303\265es/preferencias.cfg"
// Textos da interface em portugues brasileiro (Latin-1, como
// settings.S). A integracao desenha com estes textos exactos.
.globl str_users_title, str_users_sub, str_login_title
.globl str_login_user, str_login_pass, str_login_enter
.globl str_login_wrong, str_login_none, str_login_setpass
.globl str_users_new, str_users_admin, str_users_comum
.globl str_users_guard_note, str_users_delete
str_users_title:    .asciz "Usu\341rios"
str_users_sub:      .asciz "Contas, administradores e senhas"
str_login_title:    .asciz "Iniciar sess\343o"
str_login_user:     .asciz "Usu\341rio"
str_login_pass:     .asciz "Senha"
str_login_enter:    .asciz "Entrar"
str_login_wrong:    .asciz "Senha incorreta. Tente de novo."
str_login_none:     .asciz "Usu\341rio n\343o encontrado."
str_login_setpass:  .asciz "Senha inicial: troque a senha agora."
str_users_new:      .asciz "Novo usu\341rio"
str_users_admin:    .asciz "Administrador"
str_users_comum:    .asciz "Comum"
str_users_guard_note: .asciz "guard \351 a conta suprema do sistema e n\343o pode ser exclu\355da."
str_users_delete:   .asciz "Excluir usu\341rio"

// Imutaveis: app Configuracoes e arquivos de configuracao.
// Ninguem apaga/renomeia/move/escreve direto (guard, admin
// ou comum); so o sistema, com users_internal=1, ao guardar
// preferencias/instalar de fabrica. Ver fs_immutable_path.
str_imm_cfg_pia: .asciz "Sistema/Aplicativos/Configura\303\247\303\265es.pia"
str_imm_cfg_reg: .asciz "Sistema/Aplicativos/Configura\303\247\303\265es.reg"
str_imm_cfg_rec: .asciz "Sistema/Recupera\303\247\303\243o/Configura\303\247\303\265es.pia"
str_imm_cfg_pia_slug: .asciz "Sistema/Aplicativos/configuracoes.pia"
str_imm_cfg_reg_slug: .asciz "Sistema/Aplicativos/configuracoes.reg"
str_imm_cfg_rec_slug: .asciz "Sistema/Recupera\303\247\303\243o/configuracoes.pia"
str_imm_settings: .asciz "Sistema/Configura\303\247\303\265es/settings.cfg"
str_imm_usuarios: .asciz "Sistema/Configura\303\247\303\265es/usuarios.db"
str_imm_dock:    .asciz "Sistema/Configura\303\247\303\265es/dock.cfg"
str_imm_sshkey:  .asciz "Sistema/SSH/ssh_host_ed25519_key"
str_imm_prefs_suf: .asciz "/Configura\303\247\303\265es/preferencias.cfg"
.align 3
fs_imm_paths:
    .quad str_imm_cfg_pia, str_imm_cfg_reg, str_imm_cfg_rec
    .quad str_imm_cfg_pia_slug, str_imm_cfg_reg_slug
    .quad str_imm_cfg_rec_slug
    .quad str_imm_settings, str_imm_usuarios, str_imm_dock
    .quad str_imm_sshkey, 0
.section .text,"ax",@progbits
// fs_immutable_path: x0=caminho -> w0=1 se imutavel p/ o
// chamador (users_internal=1 do sistema passa: guardar
// preferencias, provisionar fabrica, excluir usuario).
// Exatos da tabela + Usuario/<login>/Configuracoes/
// preferencias.cfg + a propria pasta Usuario/<login> (apagar
// a casa apaga as preferencias; excluir e pelo painel).
fs_immutable_path:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    ldr     w0, [x0]
    cbnz    w0, fimm_no
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.ne    1f
    add     x19, x19, #1
1:  adrp    x20, fs_imm_paths
    add     x20, x20, :lo12:fs_imm_paths
2:  ldr     x1, [x20], #8
    cbz     x1, 3f
    mov     x0, x19
    bl      fs_streq
    cbz     w0, 2b
    b       fimm_yes
3:  // Usuário/<login>[/Configurações/preferencias.cfg]
    mov     x0, x19
    adrp    x1, str_us_usuario
    add     x1, x1, :lo12:str_us_usuario
    mov     w2, #8
    bl      fimm_prefix
    cbz     w0, fimm_no
    add     x21, x19, #8
    ldrb    w0, [x21]
    cmp     w0, #'/'
    b.ne    fimm_no
    add     x21, x21, #1            // login...
    mov     x22, x21
4:  ldrb    w0, [x22]
    cbz     w0, 5f                  // fim: e a casa
    cmp     w0, #'/'
    b.eq    6f
    add     x22, x22, #1
    b       4b
5:  cmp     x22, x21
    b.eq    fimm_no                 // login vazio
    b       fimm_yes
6:  cmp     x22, x21
    b.eq    fimm_no
    mov     x0, x22                 // resto: /Configurações/...
    adrp    x1, str_imm_prefs_suf
    add     x1, x1, :lo12:str_imm_prefs_suf
    bl      fs_streq
    cbz     w0, fimm_no
fimm_yes:
    mov     w0, #1
    b       fimm_ret
fimm_no:
    mov     w0, #0
fimm_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// fs_streq: x0,x1 -> w0=1 se iguais
fs_streq:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// fimm_prefix: x0=str x1=prefixo w2=len -> w0=1 se comeca
fimm_prefix:
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    8f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    9f
    add     w3, w3, #1
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

.section .bss,"aw",@nobits
.align 3
users_table:    .space US_MAX*US_REC
users_n:        .word 0
session_role:   .word 0
session_name:   .space 32
users_last_error: .word 0
users_internal: .word 0
.section .data,"aw",@progbits
.align 2
session_uid:    .word -1            // sem sessao no arranque
