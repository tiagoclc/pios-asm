.section .text,"ax",@progbits
// ============================================================
// pia.S - Aplicativos .pia instalaveis (v0.7)
// Formato completo em docs/PIA.md. Resumo:
//   pacote .pia = cabecalho 256B + icone opcional + codigo
//   AArch64 posicao-independente, carregado em PIA_BASE.
//   Instalar copia para /Aplicativos/<nome>.pia e grava o
//   registo /Aplicativos/<nome>.reg (texto chave=valor).
//   Abrir carrega o codigo, chama a entrada uma vez para o
//   app registar callbacks (desenhar/clique/tecla/...) e a
//   janela fica com o gestor de janelas do sistema: titulo,
//   fechar/minimizar/maximizar, sombra, arrastar,
//   redimensionar, Alt+Tab e dock sao do sistema, nunca do
//   app. O app so desenha na area de conteudo (coordenadas
//   relativas ao conteudo; o despachante poe offset+clip) e
//   usa os widgets do sistema pela tabela API.
//
// INTEGRACAO (outro agente): .include "pia.S" em boot.S
// (depois de gui/apps/files/sd/fs/usb/net/sound) e chamar
// pia_init_hooks uma vez no arranque: regista os hooks
// pia_install_hook/pia_uninstall_hook/pia_info_hook/
// pia_app_count_hook/pia_app_open_hook ja previstos em
// gui.S/files.S/settings.S. O gestor de janelas cria a
// janela apos pia_launch (titulo/icone de pia_current_info,
// tamanho de pia_current_desc) e chama pia_dispatch_* nos
// eventos; ver docs/PIA.md seccao "Gestor de janelas".
//
// LIMITES HONESTOS: um app .pia aberto de cada vez (v1);
// sem protecao de memoria (sem MMU: app com bug pode
// corromper o sistema); callback que nunca retorna bloqueia
// o ambiente (sem preempcao); Bluetooth e esqueleto HCI
// (sondar/estado, sem pareamento); HTTPS ainda nao existe
// (rede_http_get devolve -21 para https://, mesma chamada
// quando TLS existir); nao ha relogio de data (so hora do
// dia base+uptime); notificacoes sao fila de 1 mensagem
// para o gestor mostrar, se ele a implementar.
// ============================================================

.equ PIA_BASE,        0x08000000   // 128 MiB: acima do kernel
                                   // (0x80000) e do BSS (~36 MiB
                                   // em v0.6.2), abaixo dos
                                   // perifericos (0x3F000000) e
                                   // da zona da GPU no topo da RAM
.equ PIA_AREA_SIZE,   0x400000     // 4 MiB codigo+dados+pilha
.equ PIA_STACK_TOP,   0x08400000   // PIA_BASE+PIA_AREA_SIZE
.equ PIA_MAX_CODE,    1048576      // 1 MiB de codigo
.equ PIA_HDR_SIZE,    256
.equ PIA_MAX_ICON,    16384        // 64x64x4
.equ PIA_MAX_TOTAL,   1065216      // 256+16384+1048576
.equ PIA_API_VERSION, 1
.equ PIA_INFO_SIZE,   128
.equ PIA_DESC_SIZE,   128
.equ PIA_LIST_ENT,    96
.equ PIA_RET_SAIR,    2            // retorno reservado: fechar

// Codigos de erro (negativos; pia_error_text da o texto):
//  -1 magic invalido        -2 truncado/tamanho invalido
//  -3 API incompativel      -4 checksum nao confere
//  -5 nome invalido         -6 codigo/entrada/flags invalido
//  -7 icone invalido        -8 erro de arquivo/PiOSFS
//  -9 nao encontrado       -11 ja ha um app .pia aberto
// -12 app recusou abrir    -20 nao suportado (esqueleto)
// -21 TLS/HTTPS indisponivel -22 sem rede/IP
// -23 tempo esgotado       -24 pedido/URL/argumento invalido
// -25 ocupado (TCP/HTTP)   -26 falha de DNS
// -27 ligacao recusada/erro TCP  -28 HTTP nao-200

// ---------- utilitarios internos ----------
// pia_strlen: x0=str -> x0=comprimento
pia_strlen:
    mov     x1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     x1, x1, #1
    b       1b
2:  mov     x0, x1
    ret

// pia_memcpy: x0=dst x1=src x2=len (preserva x19-x28)
pia_memcpy:
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

// pia_memset: x0=dst w1=byte x2=len
pia_memset:
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    strb    w1, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

// pia_append: x0=dst(fim) x1=str -> x0=novo fim (sem NUL)
pia_append:
1:  ldrb    w2, [x1], #1
    cbz     w2, 2f
    strb    w2, [x0], #1
    b       1b
2:  ret

// pia_append_u32: x0=dst(fim) w1=valor -> x0=novo fim
pia_append_u32:
    sub     sp, sp, #32
    mov     x2, sp
    add     x2, x2, #31
    strb    wzr, [x2]
    cbnz    w1, 1f
    sub     x2, x2, #1
    mov     w3, #'0'
    strb    w3, [x2]
    b       3f
1:  cbz     w1, 3f
    mov     w3, #10
    udiv    w4, w1, w3
    msub    w5, w4, w3, w1
    add     w5, w5, #'0'
    sub     x2, x2, #1
    strb    w5, [x2]
    mov     w1, w4
    b       1b
3:  mov     x1, x2
    stp     x29, x30, [sp, #-16]!
    bl      pia_append
    ldp     x29, x30, [sp], #16
    add     sp, sp, #32
    ret

// pia_validate_nome: x0=nome (NUL) -> w0=0 ok, -5 invalido.
// Nome de exibicao = nome do arquivo: 1..27 bytes UTF-8
// (para caber "<nome>.pia" nos 31 bytes do PiOSFS), sem
// '/', sem controlos, nao comeca por '.'.
pia_validate_nome:
    mov     x1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    cmp     w2, #'/'
    b.eq    9f
    cmp     w2, #0x20
    b.lt    9f
    cmp     w2, #0x7F
    b.eq    9f
    add     x1, x1, #1
    cmp     x1, #28
    b.ge    9f
    b       1b
2:  cbz     x1, 9f
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.eq    9f
    mov     w0, #0
    ret
9:  mov     w0, #-5
    ret

// pia_build_path: x0=nome x1=extensao(".pia"/".reg") x2=out
// -> w0=0/-5. out = "/Aplicativos/<nome><ext>"
pia_build_path:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    bl      pia_validate_nome
    cbnz    w0, 9f
    mov     x0, x21
    ldr     x1, =pia_str_dir_slash
    bl      pia_append
    mov     x1, x19
    bl      pia_append
    mov     x1, x20
    bl      pia_append
    strb    wzr, [x0]
    mov     w0, #0
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_set_error: w0=codigo -> w0 (grava pia_last_error)
pia_set_error:
    ldr     x1, =pia_last_error
    str     w0, [x1]
    ret

// ---------- analise do pacote ----------
// pia_parse: x0=buf w1=len x2=out128 ou 0 -> w0=0 ou erro.
// Valida magic, versao da API, tamanhos, icone, nome,
// entrada e checksum FNV-1a (campo checksum a zero no
// calculo). Pacote invalido e recusado sem tocar em nada.
// out (pia_info, 128B): nome[32]@0 versao[16]@32
//   autor[32]@48 api@80 entrada@84 codigo_off@88
//   codigo_tam@92 total@96 icone_w@100 icone_h@104
//   icone_off@108 checksum@112 flags@116 reservado@120
pia_parse:
    mov     w3, #0
    b       pia_parse_impl

// pia_parse_header: como pia_parse mas so o cabecalho
// (len>=256; sem checksum nem total==len). Para listar.
pia_parse_header:
    mov     w3, #1
    b       pia_parse_impl

pia_parse_impl:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     x19, x0                 // buf
    mov     w20, w1                 // len
    mov     x21, x2                 // out
    mov     w22, w3                 // modo
    cbz     x19, pia_parse_e2
    cmp     w20, #PIA_HDR_SIZE
    b.lt    pia_parse_e2
    ldr     x0, [x19]
    ldr     x1, =0x0000000031414950  // "PIA1" + zeros
    cmp     x0, x1
    b.ne    pia_parse_e1
    ldr     w0, [x19, #8]           // header_size
    cmp     w0, #PIA_HDR_SIZE
    b.ne    pia_parse_e2
    ldr     w0, [x19, #12]          // api_version
    cmp     w0, #PIA_API_VERSION
    b.ne    pia_parse_e3
    ldr     w0, [x19, #16]          // flags
    cbnz    w0, pia_parse_e6
    ldr     w23, [x19, #32]         // total_size
    ldr     w0, =PIA_MAX_TOTAL
    cmp     w23, w0
    b.gt    pia_parse_e2
    cmp     w23, #PIA_HDR_SIZE
    b.lt    pia_parse_e2
    cbnz    w22, 1f
    cmp     w23, w20                // total == len exato
    b.ne    pia_parse_e2
1:  ldr     w24, [x19, #24]         // code_offset
    ldr     w25, [x19, #28]         // code_size
    cmp     w25, #4
    b.lt    pia_parse_e6
    ldr     w0, =PIA_MAX_CODE
    cmp     w25, w0
    b.gt    pia_parse_e6
    tst     w25, #3
    b.ne    pia_parse_e6
    cmp     w24, #PIA_HDR_SIZE
    b.lt    pia_parse_e6
    tst     w24, #15
    b.ne    pia_parse_e6
    add     w0, w24, w25
    cmp     w0, w23                 // sem bytes a mais
    b.ne    pia_parse_e2
    ldr     w0, [x19, #20]          // entry_offset
    cmp     w0, w25
    b.ge    pia_parse_e6
    tst     w0, #3
    b.ne    pia_parse_e6
    // icone: formato 0 = nenhum; 1 = ARGB8888 w*h u32
    ldr     w0, [x19, #52]          // icon_format
    ldr     w1, [x19, #44]          // icon_w
    ldr     w2, [x19, #48]          // icon_h
    ldr     w3, [x19, #40]          // icon_offset
    cbz     w0, pia_parse_noicon
    cmp     w0, #1
    b.ne    pia_parse_e7
    cmp     w1, #1
    b.lt    pia_parse_e7
    cmp     w1, #64
    b.gt    pia_parse_e7
    cmp     w2, #1
    b.lt    pia_parse_e7
    cmp     w2, #64
    b.gt    pia_parse_e7
    cmp     w3, #PIA_HDR_SIZE
    b.ne    pia_parse_e7
    mul     w0, w1, w2
    lsl     w0, w0, #2              // bytes do icone
    add     w0, w0, #PIA_HDR_SIZE
    add     w0, w0, #15
    and     w0, w0, #~15            // align16
    cmp     w0, w24                 // codigo logo a seguir
    b.ne    pia_parse_e7
    b       pia_parse_nome
pia_parse_noicon:
    cbnz    w1, pia_parse_e7
    cbnz    w2, pia_parse_e7
    cbnz    w3, pia_parse_e7
    cmp     w24, #PIA_HDR_SIZE
    b.ne    pia_parse_e7
pia_parse_nome:
    // nome[32]@56: NUL dentro do campo, depois validar
    add     x0, x19, #56
    mov     w1, #32
    bl      pia_field_len           // -> w0=len ou -1
    cmp     w0, #0
    b.lt    pia_parse_e5
    add     x0, x19, #56
    bl      pia_validate_nome
    cbnz    w0, pia_parse_e5
    add     x0, x19, #88            // versao[16]
    mov     w1, #16
    bl      pia_field_len
    cmp     w0, #1
    b.lt    pia_parse_e5
    add     x0, x19, #88
    bl      pia_validate_texto
    cbnz    w0, pia_parse_e5
    add     x0, x19, #104           // autor[32] (pode ser "")
    mov     w1, #32
    bl      pia_field_len
    cmp     w0, #0
    b.lt    pia_parse_e5
    add     x0, x19, #104
    bl      pia_validate_texto
    cbnz    w0, pia_parse_e5
    // checksum (so modo completo)
    cbnz    w22, pia_parse_fill
    mov     w0, #0x9DC5
    movk    w0, #0x811C, lsl #16    // FNV offset basis
    mov     w1, #0                  // i
1:  cmp     w1, w20
    b.ge    2f
    cmp     w1, #36
    b.lt    3f
    cmp     w1, #40
    b.lt    4f                      // bytes 36..39 = 0
3:  ldrb    w2, [x19, x1]
    b       5f
4:  mov     w2, #0
5:  eor     w0, w0, w2
    ldr     w2, =16777619           // FNV prime
    mul     w0, w0, w2
    add     w1, w1, #1
    b       1b
2:  ldr     w1, [x19, #36]
    cmp     w0, w1
    b.ne    pia_parse_e4
pia_parse_fill:
    cbz     x21, pia_parse_ok
    mov     x0, x21
    mov     w1, #0
    mov     x2, #PIA_INFO_SIZE
    bl      pia_memset
    mov     x0, x21
    add     x1, x19, #56
    mov     x2, #32
    bl      pia_memcpy              // nome
    add     x0, x21, #32
    add     x1, x19, #88
    mov     x2, #16
    bl      pia_memcpy              // versao
    add     x0, x21, #48
    add     x1, x19, #104
    mov     x2, #32
    bl      pia_memcpy              // autor
    ldr     w0, [x19, #12]
    str     w0, [x21, #80]
    ldr     w0, [x19, #20]
    str     w0, [x21, #84]
    str     w24, [x21, #88]
    str     w25, [x21, #92]
    str     w23, [x21, #96]
    ldr     w0, [x19, #44]
    str     w0, [x21, #100]
    ldr     w0, [x19, #48]
    str     w0, [x21, #104]
    ldr     w0, [x19, #40]
    str     w0, [x21, #108]
    ldr     w0, [x19, #36]
    str     w0, [x21, #112]
    ldr     w0, [x19, #16]
    str     w0, [x21, #116]
pia_parse_ok:
    mov     w0, #0
    b       pia_parse_ret
pia_parse_e1:
    mov     w0, #-1
    b       pia_parse_ret
pia_parse_e2:
    mov     w0, #-2
    b       pia_parse_ret
pia_parse_e3:
    mov     w0, #-3
    b       pia_parse_ret
pia_parse_e4:
    mov     w0, #-4
    b       pia_parse_ret
pia_parse_e5:
    mov     w0, #-5
    b       pia_parse_ret
pia_parse_e6:
    mov     w0, #-6
    b       pia_parse_ret
pia_parse_e7:
    mov     w0, #-7
pia_parse_ret:
    bl      pia_set_error
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// pia_field_len: x0=campo w1=tamanho -> w0=len ate NUL/-1
pia_field_len:
    mov     w2, #0
1:  cmp     w2, w1
    b.ge    9f
    ldrb    w3, [x0, x2]
    cbz     w3, 2f
    add     w2, w2, #1
    b       1b
2:  mov     w0, w2
    ret
9:  mov     w0, #-1
    ret

// pia_validate_texto: x0=str -> w0=0 ok, -5 com controlos
pia_validate_texto:
    mov     x1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    cmp     w2, #0x20
    b.lt    9f
    cmp     w2, #0x7F
    b.eq    9f
    add     x1, x1, #1
    b       1b
2:  mov     w0, #0
    ret
9:  mov     w0, #-5
    ret

// pia_inspect_path: x0=caminho x1=out128 ou 0 -> w0=0/erro
// Le o arquivo inteiro para pia_buf e valida (com checksum).
pia_inspect_path:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    ldr     x1, =pia_stat_buf
    bl      fs_stat_path
    cbnz    w0, pia_inspect_nf
    ldr     x0, =pia_stat_buf
    ldr     w21, [x0, #32]          // tamanho
    ldr     w0, [x0, #40]           // tipo
    cbnz    w0, pia_inspect_e8      // e pasta
    ldr     w0, =PIA_MAX_TOTAL
    cmp     w21, w0
    b.gt    pia_inspect_e2
    mov     x0, x19
    ldr     x1, =pia_buf
    ldr     w2, =PIA_MAX_TOTAL
    bl      fs_read_path
    cmp     w0, w21
    b.ne    pia_inspect_e8
    ldr     x0, =pia_buf
    mov     w1, w21
    mov     x2, x20
    bl      pia_parse
    b       pia_inspect_ret
pia_inspect_nf:
    mov     w0, #-9
    b       pia_inspect_ret
pia_inspect_e2:
    mov     w0, #-2
    b       pia_inspect_ret
pia_inspect_e8:
    mov     w0, #-8
pia_inspect_ret:
    bl      pia_set_error
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_ensure_dir: cria /Aplicativos se nao existir.
// -> w0=0 ok, -8 erro (ex.: PiOSFS v2 sem pastas)
pia_ensure_dir:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =pia_str_dir
    bl      fs_resolve_path
    cmp     w0, #0
    b.gt    1f                      // ja existe (id>0)
    ldr     x0, =pia_str_dir
    bl      fs_mkdir
    cmp     w0, #0
    b.lt    2f
1:  mov     w0, #0
    b       3f
2:  mov     w0, #-8
3:  bl      pia_set_error
    ldp     x29, x30, [sp], #16
    ret

// ---------- instalar / listar / desinstalar ----------
// pia_install: x0=caminho do .pia -> w0=0 novo, 1 atualizado
// (ja existia, foi substituido), negativo = erro. Grava
// /Aplicativos/<nome>.pia + /Aplicativos/<nome>.reg.
pia_install:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    ldr     x1, =pia_info_tmp
    bl      pia_inspect_path
    cbnz    w0, pia_install_ret
    bl      pia_ensure_dir
    cbnz    w0, pia_install_ret
    ldr     x0, =pia_info_tmp       // nome
    ldr     x1, =pia_str_ext_pia
    ldr     x2, =pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_install_ret
    // ja existia?
    ldr     x0, =pia_path_buf
    ldr     x1, =pia_stat_buf
    bl      fs_stat_path
    cmp     w0, #0
    cset    w20, eq                 // 1 = atualizado
    ldr     x0, =pia_info_tmp
    ldr     w21, [x0, #96]          // total
    ldr     x0, =pia_path_buf
    ldr     x1, =pia_buf
    mov     w2, w21
    bl      fs_write_path
    cbnz    w0, pia_install_e8
    // registo .reg (texto chave=valor, UTF-8)
    ldr     x0, =pia_info_tmp
    ldr     x1, =pia_str_ext_reg
    ldr     x2, =pia_path2_buf
    bl      pia_build_path
    cbnz    w0, pia_install_ret
    ldr     x22, =pia_reg_buf
    mov     x0, x22
    ldr     x1, =pia_reg_nome
    bl      pia_append
    ldr     x1, =pia_info_tmp
    bl      pia_append
    ldr     x1, =pia_reg_versao
    bl      pia_append
    ldr     x1, =pia_info_tmp
    add     x1, x1, #32
    bl      pia_append
    ldr     x1, =pia_reg_autor
    bl      pia_append
    ldr     x1, =pia_info_tmp
    add     x1, x1, #48
    bl      pia_append
    ldr     x1, =pia_reg_api
    bl      pia_append
    ldr     x1, =pia_info_tmp
    ldr     w1, [x1, #80]
    bl      pia_append_u32
    ldr     x1, =pia_reg_icone
    bl      pia_append
    ldr     x1, =pia_info_tmp
    ldr     w1, [x1, #100]
    cbz     w1, 1f
    bl      pia_append_u32
    mov     w1, #'x'
    strb    w1, [x0], #1
    ldr     x1, =pia_info_tmp
    ldr     w1, [x1, #104]
    bl      pia_append_u32
    b       2f
1:  ldr     x1, =pia_reg_sem_icone
    bl      pia_append
2:  ldr     x1, =pia_reg_tamanho
    bl      pia_append
    mov     w1, w21
    bl      pia_append_u32
    ldr     x1, =pia_reg_data
    bl      pia_append
    strb    wzr, [x0]
    sub     x2, x0, x22             // comprimento
    ldr     x0, =pia_path2_buf
    mov     x1, x22
    bl      fs_write_path
    cbnz    w0, pia_install_e8
    mov     w0, w20
    b       pia_install_ret
pia_install_e8:
    mov     w0, #-8
pia_install_ret:
    bl      pia_set_error
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_list: x0=out w1=max -> w0=n apps validas (ou erro).
// Entrada de 96B: nome[32]@0 versao[16]@32 tamanho@48
// codigo_tam@52 icone_w@56 icone_h@60 api@64 flags@68
// reservado[24]@72. out=0/max=0 so conta. Sem pasta
// /Aplicativos devolve 0. Arquivos .pia invalidos sao
// ignorados (nao aparecem na gaveta nem em Configuracoes).
pia_list:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     x19, x0                 // out
    mov     w20, w1                 // max
    mov     w21, #0                 // escritos/contados
    ldr     x0, =pia_str_dir
    bl      fs_resolve_path
    cmp     w0, #0
    b.le    pia_list_done           // sem pasta: 0
    ldr     x1, =pia_dirents
    mov     w2, #64
    bl      fs_list_dir
    cmp     w0, #0
    b.lt    pia_list_e8
    mov     w22, w0                 // n dirents
    mov     w23, #0                 // i
pia_list_loop:
    cmp     w23, w22
    b.ge    pia_list_done
    ldr     x24, =pia_dirents
    mov     w0, #48
    mul     w0, w23, w0
    add     x24, x24, w0, uxtw      // dirent
    ldr     w0, [x24, #40]          // tipo
    cbnz    w0, pia_list_next       // pasta: ignorar
    mov     x0, x24                 // nome termina .pia?
    bl      pia_strlen
    cmp     x0, #5
    b.lt    pia_list_next
    add     x1, x24, x0
    sub     x1, x1, #4
    ldr     x2, =pia_str_ext_pia
    mov     x0, x1
    mov     x1, x2
    bl      strcmp
    cbnz    w0, pia_list_next
    // caminho e cabecalho
    ldr     x0, =pia_path_buf
    ldr     x1, =pia_str_dir_slash
    bl      pia_append
    mov     x1, x24
    bl      pia_append
    strb    wzr, [x0]
    ldr     x0, =pia_path_buf
    ldr     x1, =pia_hdr_buf
    mov     w2, #PIA_HDR_SIZE
    mov     w3, #0
    bl      fs_read_at
    cmp     w0, #PIA_HDR_SIZE
    b.ne    pia_list_next
    ldr     x0, =pia_hdr_buf
    mov     w1, #PIA_HDR_SIZE
    ldr     x2, =pia_info_tmp
    bl      pia_parse_header
    cbnz    w0, pia_list_next
    ldr     x0, =pia_info_tmp
    ldr     w0, [x0, #96]           // total do cabecalho
    ldr     w1, [x24, #32]          // tamanho no PiOSFS
    cmp     w0, w1
    b.ne    pia_list_next           // truncado/corrompido
    cbz     x19, pia_list_count
    cmp     w21, w20
    b.ge    pia_list_count
    mov     w0, #PIA_LIST_ENT
    mul     w0, w21, w0
    add     x25, x19, w0, uxtw      // entrada out
    mov     x0, x25
    mov     w1, #0
    mov     x2, #PIA_LIST_ENT
    bl      pia_memset
    mov     x0, x25
    ldr     x1, =pia_info_tmp
    mov     x2, #48                 // nome+versao
    bl      pia_memcpy
    ldr     x0, =pia_info_tmp
    ldr     w1, [x0, #96]
    str     w1, [x25, #48]
    ldr     w1, [x0, #92]
    str     w1, [x25, #52]
    ldr     w1, [x0, #100]
    str     w1, [x25, #56]
    ldr     w1, [x0, #104]
    str     w1, [x25, #60]
    ldr     w1, [x0, #80]
    str     w1, [x25, #64]
    ldr     w1, [x0, #116]
    str     w1, [x25, #68]
pia_list_count:
    add     w21, w21, #1
pia_list_next:
    add     w23, w23, #1
    b       pia_list_loop
pia_list_done:
    mov     w0, w21
    b       pia_list_ret
pia_list_e8:
    mov     w0, #-8
pia_list_ret:
    bl      pia_set_error
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// pia_uninstall: x0=nome -> w0=0 ok, -9 nao instalado.
// Apaga /Aplicativos/<nome>.pia e o .reg. Se o app estiver
// aberto, recusa com -11 (fechar a janela primeiro).
pia_uninstall:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, 1f
    ldr     x0, =pia_current_info    // mesmo nome?
    mov     x1, x19
    bl      strcmp
    cbz     w0, pia_uninstall_e11
1:  mov     x0, x19
    ldr     x1, =pia_str_ext_pia
    ldr     x2, =pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_uninstall_ret
    ldr     x0, =pia_path_buf
    ldr     x1, =pia_stat_buf
    bl      fs_stat_path
    cbnz    w0, pia_uninstall_nf
    ldr     x0, =pia_path_buf
    bl      fs_delete_tree
    cbnz    w0, pia_uninstall_e8
    mov     x0, x19
    ldr     x1, =pia_str_ext_reg
    ldr     x2, =pia_path_buf
    bl      pia_build_path
    ldr     x0, =pia_path_buf
    bl      fs_delete_tree          // .reg pode nao existir
    mov     w0, #0
    b       pia_uninstall_ret
pia_uninstall_e11:
    mov     w0, #-11
    b       pia_uninstall_ret
pia_uninstall_nf:
    mov     w0, #-9
    b       pia_uninstall_ret
pia_uninstall_e8:
    mov     w0, #-8
pia_uninstall_ret:
    bl      pia_set_error
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// pia_read_icon: x0=nome x1=out w2=max_bytes
// -> w0=(largura<<16)|altura, 0=sem icone, negativo=erro.
// Pixels u32 ARGB8888 (alfa 0 = transparente), linha a linha.
pia_read_icon:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x1
    mov     w20, w2
    ldr     x1, =pia_str_ext_pia
    ldr     x2, =pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_icon_ret
    ldr     x0, =pia_path_buf
    ldr     x1, =pia_info_tmp
    bl      pia_inspect_path
    cbnz    w0, pia_icon_ret
    ldr     x21, =pia_info_tmp
    ldr     w0, [x21, #100]          // icone_w
    cbz     w0, pia_icon_none
    mov     w22, w0
    ldr     w1, [x21, #104]
    mul     w2, w0, w1
    lsl     w2, w2, #2              // bytes
    cmp     w2, w20
    b.gt    pia_icon_e2
    mov     x0, x19
    ldr     x1, =pia_buf
    ldr     w3, [x21, #108]
    add     x1, x1, w3, uxtw
    uxtw    x2, w2
    bl      pia_memcpy
    lsl     w0, w22, #16
    ldr     w1, [x21, #104]
    orr     w0, w0, w1
    b       pia_icon_ret
pia_icon_none:
    mov     w0, #0
    b       pia_icon_ret
pia_icon_e2:
    mov     w0, #-2
pia_icon_ret:
    bl      pia_set_error
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- hooks para a UI existente (gui.S) ----------
// pia_init_hooks: registar nos ponteiros de gui.S. Chamar
// uma vez no arranque (depois dos .include).
pia_init_hooks:
    ldr     x0, =pia_install_hook
    ldr     x1, =pia_hook_install
    str     x1, [x0]
    ldr     x0, =pia_uninstall_hook
    ldr     x1, =pia_hook_uninstall
    str     x1, [x0]
    ldr     x0, =pia_info_hook
    ldr     x1, =pia_hook_info
    str     x1, [x0]
    ldr     x0, =pia_app_count_hook
    ldr     x1, =pia_hook_count
    str     x1, [x0]
    ldr     x0, =pia_app_open_hook
    ldr     x1, =pia_hook_open
    str     x1, [x0]
    ret

// pia_hook_install: x0=caminho -> w0=0 ok, 1 erro
pia_hook_install:
    stp     x29, x30, [sp, #-16]!
    bl      pia_install
    cmp     w0, #0
    cset    w0, lt                  // 0 novo/1 atualizado -> 0
    ldp     x29, x30, [sp], #16
    ret

// pia_hook_info: x0=caminho x1=buf_nome(64) x2=buf_versao(64)
// -> w0=0 ok, 1 invalido (buffers ficam como estavam).
// Nome convertido UTF-8 -> Latin-1 para desenhar na fonte.
pia_hook_info:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x1
    mov     x20, x2
    ldr     x1, =pia_info_tmp
    bl      pia_inspect_path
    cbnz    w0, 9f
    ldr     x0, =pia_info_tmp
    mov     x1, x19
    mov     w2, #64
    bl      pia_utf8_para_latin1
    mov     x0, x20
    ldr     x1, =pia_info_tmp
    add     x1, x1, #32
    mov     x2, #16
    bl      pia_memcpy
    strb    wzr, [x20, #16]
    mov     w0, #0
    b       8f
9:  mov     w0, #1
8:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_hook_uninstall: x0="/Aplicativos/<nome>.pia" -> 0/1
pia_hook_uninstall:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      pia_strlen
    cmp     x0, #19                 // "/Aplicativos/" + ".pia"
    b.lt    9f
    sub     x0, x0, #18             // nome = total-14-4
    cmp     x0, #27
    b.gt    9f
    ldr     x1, =pia_name_buf
    add     x2, x19, #14
    mov     x3, #0
1:  cmp     x3, x0
    b.ge    2f
    ldrb    w4, [x2, x3]
    strb    w4, [x1, x3]
    add     x3, x3, #1
    b       1b
2:  strb    wzr, [x1, x3]
    ldr     x0, =pia_name_buf
    bl      pia_uninstall
    cmp     w0, #0
    cset    w0, ne
    b       8f
9:  mov     w0, #1
8:  ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// pia_hook_count: -> w0=n apps instaladas (gaveta/dock)
pia_hook_count:
    stp     x29, x30, [sp, #-16]!
    mov     x0, #0
    mov     w1, #0
    bl      pia_list
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  ldp     x29, x30, [sp], #16
    ret

// pia_hook_open: w0=indice na pia_list -> w0=0/erro.
// Carrega e regista callbacks; criar a janela e do gestor
// (ver docs/PIA.md). Sem janela criada o app fica carregado
// mas invisivel: a integracao do gestor tem de tratar disto.
pia_hook_open:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    cmp     w19, #0
    b.lt    9f
    cmp     w19, #16
    b.ge    9f
    ldr     x0, =pia_list_buf
    mov     w1, #16
    bl      pia_list
    cmp     w19, w0
    b.ge    9f
    mov     w0, #PIA_LIST_ENT
    mul     w0, w19, w0
    ldr     x1, =pia_list_buf
    add     x0, x1, w0, uxtw        // nome da entrada
    bl      pia_launch
    b       8f
9:  mov     w0, #-9
8:  ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// ---------- abrir / despachar eventos / fechar ----------
// pia_call_app: x0=funcao x1..x4=args -> w0=retorno do app.
// Guarda x19-x28/x29/x30 e a pilha do sistema, corre o app
// na pilha dele (topo da area reservada) e repoe tudo,
// mesmo que o app desequilibre a pilha dele ou chame
// api.sair (que salta para aqui via pia_saved_sp).
pia_call_app:
    mov     x9, x0
    mov     x0, x1
    mov     x1, x2
    mov     x2, x3
    mov     x3, x4
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    stp     x29, x30, [sp, #80]
    ldr     x10, =pia_saved_sp
    mov     x11, sp
    str     x11, [x10]
    ldr     x10, =pia_in_callback
    mov     w11, #1
    str     w11, [x10]
    ldr     x10, =PIA_STACK_TOP
    mov     sp, x10
    blr     x9
    ldr     x10, =pia_saved_sp
    ldr     x10, [x10]
    mov     sp, x10
    ldr     x10, =pia_in_callback
    str     wzr, [x10]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldp     x29, x30, [sp, #80]
    ldp     x19, x20, [sp], #96
    ret

// pia_launch: x0=nome -> w0=0 aberto (callbacks registados
// em pia_current_desc, info em pia_current_info), ou erro.
// Carrega o codigo em PIA_BASE (area zerada antes: dados
// do app comecam a zero), chama a entrada uma vez:
//   entrada(x0=api, x1=PIA_BASE, w2=codigo_tam, x3=desc)
// O app preenche desc (128B) e devolve 0. A janela e criada
// pelo gestor a seguir; um app de cada vez (-11 se ocupado).
pia_launch:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbnz    w0, pia_launch_e11
    mov     x0, x19
    ldr     x1, =pia_str_ext_pia
    ldr     x2, =pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_launch_ret
    ldr     x0, =pia_path_buf
    ldr     x1, =pia_current_info
    bl      pia_inspect_path        // valida + pia_buf
    cbnz    w0, pia_launch_ret
    // zerar a area reservada (codigo+dados+pilha)
    ldr     x0, =PIA_BASE
    ldr     x1, =PIA_STACK_TOP
1:  cmp     x0, x1
    b.ge    2f
    str     xzr, [x0], #8
    b       1b
2:  // copiar o codigo
    ldr     x20, =pia_current_info
    ldr     x0, =PIA_BASE
    ldr     x1, =pia_buf
    ldr     w2, [x20, #88]          // codigo_off
    add     x1, x1, w2, uxtw
    ldr     w2, [x20, #92]          // codigo_tam
    uxtw    x2, w2
    bl      pia_memcpy
    // manutencao de cache (se um dia ligarem caches/MMU)
    ldr     x0, =PIA_BASE
    ldr     w1, [x20, #92]
    add     x1, x0, w1, uxtw
1:  cmp     x0, x1
    b.ge    2f
    dc      cvau, x0
    ic      ivau, x0
    add     x0, x0, #64
    b       1b
2:  dsb     ish
    isb
    // estado limpo
    ldr     x0, =pia_current_desc
    mov     w1, #0
    mov     x2, #PIA_DESC_SIZE
    bl      pia_memset
    ldr     x0, =pia_close_requested
    str     wzr, [x0]
    ldr     x0, =pia_redraw_requested
    str     wzr, [x0]
    ldr     x0, =pia_key_head
    str     wzr, [x0]
    ldr     x0, =pia_key_tail
    str     wzr, [x0]
    ldr     x0, =pia_content_w
    str     wzr, [x0]
    ldr     x0, =pia_content_h
    str     wzr, [x0]
    ldr     x0, =pia_running
    mov     w1, #1
    str     w1, [x0]
    // chamar a entrada
    ldr     w0, [x20, #84]          // entrada (offset)
    ldr     x1, =PIA_BASE
    add     x0, x1, w0, uxtw
    ldr     x1, =pia_api_table
    ldr     x2, =PIA_BASE
    ldr     w3, [x20, #92]
    ldr     x4, =pia_current_desc
    bl      pia_call_app
    cmp     w0, #PIA_RET_SAIR
    b.eq    pia_launch_recusou
    cbnz    w0, pia_launch_recusou
    // validar desc: desenhar obrigatorio dentro do codigo;
    // restantes callbacks 0 ou dentro do codigo
    ldr     x21, =pia_current_desc
    ldr     x0, [x21, #32]          // desenhar
    cbz     x0, pia_launch_e12
    bl      pia_ptr_no_codigo
    cbnz    w0, pia_launch_e12
    mov     w22, #40
1:  cmp     w22, #80
    b.ge    2f
    ldr     x0, [x21, x22]
    cbz     x0, 3f
    bl      pia_ptr_no_codigo
    cbnz    w0, pia_launch_e12
3:  add     w22, w22, #8
    b       1b
2:  // tamanhos com limites saneados (conteudo)
    ldr     w0, [x21, #4]
    cmp     w0, #240
    b.ge    1f
    mov     w0, #480
1:  cmp     w0, #960
    b.le    1f
    mov     w0, #960
1:  str     w0, [x21, #4]
    ldr     w0, [x21, #8]
    cmp     w0, #160
    b.ge    1f
    mov     w0, #360
1:  cmp     w0, #620
    b.le    1f
    mov     w0, #620
1:  str     w0, [x21, #8]
    mov     w0, #PIA_DESC_SIZE
    str     w0, [x21]
    mov     w0, #0
    b       pia_launch_ret
pia_launch_recusou:
pia_launch_e12:
    bl      pia_unload
    mov     w0, #-12
    b       pia_launch_ret
pia_launch_e11:
    mov     w0, #-11
pia_launch_ret:
    bl      pia_set_error
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_ptr_no_codigo: x0=ptr -> w0=0 se dentro do codigo
pia_ptr_no_codigo:
    ldr     x1, =PIA_BASE
    cmp     x0, x1
    b.lt    9f
    ldr     x2, =pia_current_info
    ldr     w2, [x2, #92]
    add     x1, x1, w2, uxtw
    cmp     x0, x1
    b.ge    9f
    tst     x0, #3
    b.ne    9f
    mov     w0, #0
    ret
9:  mov     w0, #-6
    ret

// pia_unload: descarrega o app aberto (apos fechar aprovado
// ou forcado). Para o som, limpa estado. -> w0=0
pia_unload:
    stp     x29, x30, [sp, #-16]!
    bl      sound_audio_stop
    ldr     x0, =pia_running
    str     wzr, [x0]
    ldr     x0, =pia_close_requested
    str     wzr, [x0]
    ldr     x0, =pia_redraw_requested
    str     wzr, [x0]
    ldr     x0, =pia_current_desc
    mov     w1, #0
    mov     x2, #PIA_DESC_SIZE
    bl      pia_memset
    ldr     x0, =pia_current_info
    mov     w1, #0
    mov     x2, #PIA_INFO_SIZE
    bl      pia_memset
    mov     w0, #0
    ldp     x29, x30, [sp], #16
    ret

// pia_dispatch_draw: w0=x w1=y w2=w w3=h (area de conteudo
// absoluta). Poe offset+clip, chama desenhar(api,w,h),
// repoe clip. -> w0=1 desenhou, 2 app pediu fechar, 0 nada.
pia_dispatch_draw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dd_nada
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #32]
    cbz     x0, pia_dd_nada
    ldr     x0, =pia_content_w
    str     w21, [x0]
    ldr     x0, =pia_content_h
    str     w22, [x0]
    ldr     x0, =pia_redraw_requested
    str     wzr, [x0]
    mov     w0, w19
    mov     w1, w20
    bl      draw_offset_set
    mov     w0, w19
    mov     w1, w20
    add     w2, w19, w21
    add     w3, w20, w22
    bl      clip_set
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #32]
    ldr     x1, =pia_api_table
    mov     w2, w21
    mov     w3, w22
    mov     x4, #0
    bl      pia_call_app
    mov     w19, w0
    bl      clip_set_full
    cmp     w19, #PIA_RET_SAIR
    b.eq    pia_dd_sair
    mov     w0, #1
    b       pia_dd_ret
pia_dd_sair:
    mov     w0, #PIA_RET_SAIR
    b       pia_dd_ret
pia_dd_nada:
    mov     w0, #0
pia_dd_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_dispatch_clique: w0=x w1=y (rel. conteudo) w2=botao
// (0 esquerdo, 1 direito) w3=1 pressionado/0 largado
// -> w0 do app (0 ignorou, 1 consumiu/redesenhar, 2 fechar)
pia_dispatch_clique:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    str     w3, [sp, #32]
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dc_nada
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #40]
    cbz     x0, pia_dc_nada
    // callback(api, x, y, botao, pressionado) via call_app2
    ldr     x1, =pia_api_table
    mov     w2, w19
    mov     w3, w20
    mov     w4, w21
    ldr     w5, [sp, #32]
    bl      pia_call_app2
    b       pia_dc_ret
pia_dc_nada:
    mov     w0, #0
pia_dc_ret:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_call_app2: como pia_call_app mas com 5 args
// x0=funcao x1..x5 -> funcao(x0=x1,...,x4=x5)
pia_call_app2:
    mov     x9, x0
    mov     x0, x1
    mov     x1, x2
    mov     x2, x3
    mov     x3, x4
    mov     x4, x5
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    stp     x29, x30, [sp, #80]
    ldr     x10, =pia_saved_sp
    mov     x11, sp
    str     x11, [x10]
    ldr     x10, =pia_in_callback
    mov     w11, #1
    str     w11, [x10]
    ldr     x10, =PIA_STACK_TOP
    mov     sp, x10
    blr     x9
    ldr     x10, =pia_saved_sp
    ldr     x10, [x10]
    mov     sp, x10
    ldr     x10, =pia_in_callback
    str     wzr, [x10]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldp     x29, x30, [sp, #80]
    ldp     x19, x20, [sp], #96
    ret

// pia_dispatch_tecla: w0=tecla (ASCII, 27 Esc, 256..259
// setas) -> w0 do app (0/1/2)
pia_dispatch_tecla:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dt_nada
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #48]
    cbz     x0, pia_dt_nada
    ldr     x1, =pia_api_table
    mov     w2, w19
    mov     x3, #0
    mov     x4, #0
    bl      pia_call_app
    b       pia_dt_ret
pia_dt_nada:
    mov     w0, #0
pia_dt_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// pia_dispatch_redimensionar: w0=nova largura w1=nova altura
// (conteudo) -> w0 do app (0/1/2); atualiza pia_content_*
pia_dispatch_redimensionar:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    ldr     x0, =pia_content_w
    str     w19, [x0]
    ldr     x0, =pia_content_h
    str     w20, [x0]
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dr_nada
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #56]
    cbz     x0, pia_dr_nada
    ldr     x1, =pia_api_table
    mov     w2, w19
    mov     w3, w20
    mov     x4, #0
    bl      pia_call_app
    b       pia_dr_ret
pia_dr_nada:
    mov     w0, #0
pia_dr_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_dispatch_tick: w0=ms desde o ultimo tick -> w0 do app
// (1 = redesenhar). So chamar se desc.flags bit0.
pia_dispatch_tick:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dk_nada
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #72]
    cbz     x0, pia_dk_nada
    ldr     x1, =pia_api_table
    mov     w2, w19
    mov     x3, #0
    mov     x4, #0
    bl      pia_call_app
    b       pia_dk_ret
pia_dk_nada:
    mov     w0, #0
pia_dk_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// pia_dispatch_fechar: pergunta ao app -> w0=1 pode fechar
// (gestor destroi a janela e chama pia_unload), 0 = vetou.
// Sem callback fechar, pode fechar. sair() aqui = pode.
pia_dispatch_fechar:
    stp     x29, x30, [sp, #-16]!
    ldr     x0, =pia_running
    ldr     w0, [x0]
    cbz     w0, pia_df_sim
    ldr     x0, =pia_current_desc
    ldr     x0, [x0, #64]
    cbz     x0, pia_df_sim
    ldr     x1, =pia_api_table
    mov     x2, #0
    mov     x3, #0
    mov     x4, #0
    bl      pia_call_app
    cmp     w0, #PIA_RET_SAIR
    b.eq    pia_df_sim
    cmp     w0, #0
    cset    w0, ne
    b       pia_df_ret
pia_df_sim:
    mov     w0, #1
pia_df_ret:
    ldp     x29, x30, [sp], #16
    ret

// pia_key_inject: w0=tecla (gestor/USB quando o app tem
// foco, se preferir fila a dispatch direto)
pia_key_inject:
    ldr     x1, =pia_key_tail
    ldr     w2, [x1]
    add     w3, w2, #1
    and     w3, w3, #63
    ldr     x4, =pia_key_head
    ldr     w4, [x4]
    cmp     w3, w4
    b.eq    9f                      // fila cheia: descartar
    ldr     x4, =pia_key_queue
    str     w0, [x4, x2, lsl #2]
    str     w3, [x1]
9:  ret

// pia_mouse_set: w0=x w1=y w2=botoes (absolutos do ecra)
pia_mouse_set:
    ldr     x3, =pia_mouse_x
    str     w0, [x3]
    ldr     x3, =pia_mouse_y
    str     w1, [x3]
    ldr     x3, =pia_mouse_btn
    str     w2, [x3]
    ret

// pia_notification_take: x0=out w1=max -> w0=len copiado
// (gestor mostra o toast e limpa; 0 = nenhuma pendente)
pia_notification_take:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    ldr     x0, =pia_notification_pending
    ldr     w0, [x0]
    cbz     w0, pia_nt_nada
    ldr     x0, =pia_notification_text
    bl      pia_strlen
    cmp     w0, w20
    b.le    1f
    mov     w0, w20
    sub     w0, w0, #1
1:  mov     w20, w0
    mov     x0, x19
    ldr     x1, =pia_notification_text
    uxtw    x2, w20
    bl      pia_memcpy
    strb    wzr, [x19, x20]
    ldr     x0, =pia_notification_pending
    str     wzr, [x0]
    mov     w0, w20
    b       pia_nt_ret
pia_nt_nada:
    mov     w0, #0
pia_nt_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_utf8_para_latin1: x0=src UTF-8 x1=dst w2=max (com NUL)
// Converte U+0000..U+00FF para Latin-1 (fonte do sistema);
// o resto vira '?'. -> w0=bytes escritos sem NUL
pia_utf8_para_latin1:
    mov     x3, #0                  // i src
    mov     x4, #0                  // j dst
    sub     w2, w2, #1
1:  cmp     w4, w2
    b.ge    9f
    ldrb    w5, [x0, x3]
    cbz     w5, 9f
    cmp     w5, #0x80
    b.lt    2f
    cmp     w5, #0xC2
    b.lt    8f
    cmp     w5, #0xDF
    b.gt    8f
    ldrb    w6, [x0, x3]
    add     x3, x3, #1
    ldrb    w6, [x0, x3]
    and     w7, w6, #0xC0
    cmp     w7, #0x80
    b.ne    8f
    and     w5, w5, #0x1F
    lsl     w5, w5, #6
    and     w6, w6, #0x3F
    orr     w5, w5, w6
    cmp     w5, #0xFF
    b.gt    8f
    add     x3, x3, #1
    b       3f
2:  add     x3, x3, #1
3:  strb    w5, [x1, x4]
    add     x4, x4, #1
    b       1b
8:  mov     w5, #'?'
    strb    w5, [x1, x4]
    add     x4, x4, #1
    add     x3, x3, #1
    b       1b
9:  strb    wzr, [x1, x4]
    mov     w0, w4
    ret

// ---------- implementacao da tabela API ----------
// Assinaturas completas em docs/PIA.md. Coordenadas de
// desenho relativas a area de conteudo da janela.

// api.sair(w0=codigo): pede para fechar a janela; nao
// retorna ao app (salta para o despachante, retorno 2).
pia_api_sair:
    ldr     x1, =pia_exit_code
    str     w0, [x1]
    ldr     x1, =pia_close_requested
    mov     w2, #1
    str     w2, [x1]
    ldr     x1, =pia_in_callback
    ldr     w2, [x1]
    cbz     w2, 9f                  // fora de callback: so marca
    str     wzr, [x1]
    ldr     x1, =pia_saved_sp
    ldr     x1, [x1]
    mov     sp, x1
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldp     x29, x30, [sp, #80]
    ldp     x19, x20, [sp], #96
    mov     w0, #PIA_RET_SAIR
    ret
9:  ret

// api.pedir_redesenho()
pia_api_redesenho:
    ldr     x0, =pia_redraw_requested
    mov     w1, #1
    str     w1, [x0]
    ret

// api.pixel(w0=x w1=y w2=cor)
pia_api_pixel:
    mov     w3, #255
    b       blend_pixel

// api.limpar(w0=cor): pinta toda a area de conteudo
pia_api_limpar:
    mov     w4, w0
    mov     w0, #0
    mov     w1, #0
    ldr     x2, =pia_content_w
    ldr     w2, [x2]
    cbnz    w2, 1f
    mov     w2, #1024
1:  ldr     x3, =pia_content_h
    ldr     w3, [x3]
    cbnz    w3, 1f
    mov     w3, #768
1:  b       fill_rect

// api.widget_botao(x,y,w,h,rotulo,estilo): botao do sistema
// estilo 0 primario 1 secundario 2 destrutivo 3 destaque
// 4 fantasma escuro 5 fantasma claro; hover automatico.
pia_api_botao:
    mov     w6, #4                  // BTN_AUTO
    mov     w7, #-1                 // sem icone
    b       draw_button2

// api.widget_alternador(x,y,ligado): pilula 52x30 do sistema
pia_api_alternador:
    cmp     w2, #0
    cset    w2, ne
    lsl     w2, w2, #8              // frac 0 ou 256
    mov     w3, #0                  // hover
    b       draw_switch_pill

// api.widget_deslizante(x,y,largura,valor 0..100)
// Altura visual 30 (trilho+manipulo do sistema).
pia_api_deslizante:
    cmp     w3, #0
    b.ge    1f
    mov     w3, #0
1:  cmp     w3, #100
    b.le    1f
    mov     w3, #100
1:  mov     w4, #256
    mul     w3, w3, w4
    mov     w4, #100
    udiv    w3, w3, w4              // frac 0..256
    mov     w4, #0                  // hover
    b       draw_slider

// api.widget_progresso(x,y,w,h,porcentagem 0..100)
pia_api_progresso:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    cmp     w23, #0
    b.ge    1f
    mov     w23, #0
1:  cmp     w23, #100
    b.le    1f
    mov     w23, #100
1:  mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    lsr     w4, w22, #1
    ldr     w5, =0x00DCE8EA
    bl      fill_rounded_rect
    mul     w0, w21, w23
    mov     w1, #100
    udiv    w0, w0, w1              // largura preenchida
    cmp     w0, #4
    b.lt    2f
    mov     w2, w0
    mov     w0, w19
    mov     w1, w20
    mov     w3, w22
    lsr     w4, w22, #1
    ldr     w5, =0x00E88B3A
    bl      fill_rounded_rect
2:  ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// api.widget_painel(x,y,w,h): cartao branco do sistema
pia_api_painel:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w4, #12
    ldr     w5, =0x00D8D2C4
    bl      fill_rounded_rect
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w21, #2
    sub     w3, w22, #2
    mov     w4, #11
    ldr     w5, =0x00FFFFFF
    bl      fill_rounded_rect
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// api.ler_tecla() -> w0=tecla ou -1 (fila + serie; o
// caminho principal e o callback tecla via gestor/USB)
pia_api_ler_tecla:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    ldr     x0, =pia_key_head
    ldr     w1, [x0]
    ldr     x2, =pia_key_tail
    ldr     w2, [x2]
    cmp     w1, w2
    b.eq    pia_lt_serie
    ldr     x3, =pia_key_queue
    ldr     w19, [x3, x1, lsl #2]
    add     w1, w1, #1
    and     w1, w1, #63
    str     w1, [x0]
    mov     w0, w19
    b       pia_lt_ret
pia_lt_serie:
    bl      uart_try_getc
    cmp     w0, #27
    b.ne    pia_lt_ret
    // ESC [ A/B/C/D = setas; ESC sozinho = 27
    ldr     x19, =200000
1:  bl      uart_try_getc
    cmp     w0, #0
    b.ge    2f
    subs    x19, x19, #1
    b.ne    1b
    mov     w0, #27
    b       pia_lt_ret
2:  cmp     w0, #'['
    b.ne    pia_lt_esc
    ldr     x19, =200000
1:  bl      uart_try_getc
    cmp     w0, #0
    b.ge    2f
    subs    x19, x19, #1
    b.ne    1b
    mov     w0, #27
    b       pia_lt_ret
2:  cmp     w0, #'A'
    b.eq    3f
    cmp     w0, #'B'
    b.eq    4f
    cmp     w0, #'C'
    b.eq    5f
    cmp     w0, #'D'
    b.eq    6f
pia_lt_esc:
    mov     w0, #27
    b       pia_lt_ret
3:  mov     w0, #256
    b       pia_lt_ret
4:  mov     w0, #257
    b       pia_lt_ret
5:  mov     w0, #259
    b       pia_lt_ret
6:  mov     w0, #258
pia_lt_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// api.ler_rato(x0=out12): x,y,botoes absolutos do ecra
pia_api_ler_rato:
    ldr     x1, =pia_mouse_x
    ldr     w1, [x1]
    str     w1, [x0]
    ldr     x1, =pia_mouse_y
    ldr     w1, [x1]
    str     w1, [x0, #4]
    ldr     x1, =pia_mouse_btn
    ldr     w1, [x1]
    str     w1, [x0, #8]
    ret

// api.tempo_ms() -> x0=ms desde o arranque
pia_api_tempo_ms:
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    cbz     x1, 9f
    mov     x2, #1000
    udiv    x1, x1, x2              // ticks por ms
    cbz     x1, 9f
    udiv    x0, x0, x1
    ret
9:  mov     x0, #0
    ret

// api.dormir_ms(w0=ms, max 10000): bloqueia; prefira tick
pia_api_dormir_ms:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    ldr     w1, =10000
    cmp     w0, w1
    b.le    1f
    ldr     w0, =10000
1:  cmp     w0, #0
    b.le    9f
    mov     w19, w0
    bl      pia_api_tempo_ms
    add     x20, x0, w19, uxtw      // prazo
1:  bl      pia_api_tempo_ms
    cmp     x0, x20
    b.lt    1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// api.relogio(x0=out16): hora,min,seg,tem_data(=0 sempre:
// nao ha relogio de data; hora = base ajustavel + uptime)
pia_api_relogio:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      clock_now               // w0 h w1 m w2 s
    str     w0, [x19]
    str     w1, [x19, #4]
    str     w2, [x19, #8]
    str     wzr, [x19, #12]
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// api.rede_estado(x0=out40) -> w0=pronto(tem IP)
// out: pronto,ligacao,velocidade,dhcp_estado,ip[4],
// mascara[4],gateway[4],dns[4],mac[6]+2 (palavras/bytes)
pia_api_rede_estado:
    ldr     x1, =net_ready
    ldr     w1, [x1]
    str     w1, [x0]
    ldr     x1, =net_link
    ldr     w1, [x1]
    str     w1, [x0, #4]
    ldr     x1, =net_speed
    ldr     w1, [x1]
    str     w1, [x0, #8]
    ldr     x1, =net_dhcp_state
    ldr     w1, [x1]
    str     w1, [x0, #12]
    ldr     x1, =net_ip
    ldr     w1, [x1]
    str     w1, [x0, #16]
    ldr     x1, =net_mask
    ldr     w1, [x1]
    str     w1, [x0, #20]
    ldr     x1, =net_gw
    ldr     w1, [x1]
    str     w1, [x0, #24]
    ldr     x1, =net_dns
    ldr     w1, [x1]
    str     w1, [x0, #28]
    ldr     x1, =net_mac
    ldr     w2, [x1]
    str     w2, [x0, #32]
    ldrh    w2, [x1, #4]
    strh    w2, [x0, #36]
    strh    wzr, [x0, #38]
    ldr     w0, [x0]
    ret

// api.rede_tcp_estado(x0=out12) -> w0=estado
// estado 0 fechado 1 a ligar 2 estabelecido 3 a fechar;
// out: estado, fim_do_par(0/1), erro(0/1 timeout/2 RST/3 ARP)
pia_api_tcp_estado:
    ldr     x1, =tcp_state
    ldr     w1, [x1]
    str     w1, [x0]
    ldr     x1, =tcp_eof
    ldr     w1, [x1]
    str     w1, [x0, #4]
    ldr     x1, =tcp_err
    ldr     w1, [x1]
    str     w1, [x0, #8]
    ldr     w0, [x0]
    ret

// api.bluetooth_estado(x0=out40) -> w0=presente
// out: presente,energia,hci_versao,hci_rev,lmp_versao,
// fabricante,endereco[6]+2,suporte(=0 esqueleto HCI:
// sondar/estado apenas, sem pareamento nem dados)
pia_api_bt_estado:
    ldr     x1, =bt_present
    ldr     w1, [x1]
    str     w1, [x0]
    ldr     x1, =bt_power_ok
    ldr     w1, [x1]
    str     w1, [x0, #4]
    ldr     x1, =bt_hci_ver
    ldr     w1, [x1]
    str     w1, [x0, #8]
    ldr     x1, =bt_hci_rev
    ldr     w1, [x1]
    str     w1, [x0, #12]
    ldr     x1, =bt_lmp_ver
    ldr     w1, [x1]
    str     w1, [x0, #16]
    ldr     x1, =bt_manufacturer
    ldr     w1, [x1]
    str     w1, [x0, #20]
    ldr     x1, =bt_bdaddr
    ldr     w2, [x1]
    str     w2, [x0, #24]
    ldrh    w2, [x1, #4]
    strh    w2, [x0, #28]
    strh    wzr, [x0, #30]
    str     wzr, [x0, #32]          // suporte: 0 esqueleto
    str     wzr, [x0, #36]
    ldr     w0, [x0]
    ret

// api.bluetooth_procurar(out,max): ainda nao suportado
pia_api_bt_procurar:
    mov     w0, #-20
    b       pia_set_error

// api.notificacao(x0=texto Latin-1) -> w0=0 enfileirada
// Fila de 1 mensagem; o gestor mostra e limpa com
// pia_notification_take. Sobrescreve a anterior pendente.
pia_api_notificacao:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    cbz     x0, pia_notif_e24
    mov     x19, x0
    bl      pia_strlen
    cmp     x0, #127
    b.le    1f
    mov     x0, #127
1:  mov     x2, x0
    ldr     x0, =pia_notification_text
    mov     x1, x19
    str     x2, [sp, #24]
    bl      pia_memcpy
    ldr     x2, [sp, #24]
    ldr     x0, =pia_notification_text
    strb    wzr, [x0, x2]
    ldr     x0, =pia_notification_pending
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       pia_notif_ret
pia_notif_e24:
    mov     w0, #-24
pia_notif_ret:
    bl      pia_set_error
    ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// api.rede_http_get(x0=url x1=buf w2=max w3=timeout_ms)
// -> w0=bytes do corpo (sem cabecalhos, com NUL se couber)
// ou erro negativo. HTTP/1.0 simples sobre TCP+DNS do
// sistema; https:// devolve -21 (TLS ainda nao existe; a
// mesma chamada passa a servir quando existir). Bloqueante
// ate timeout (1000..30000 ms; 0 = 10000). Uma de cada vez.
pia_api_http_get:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // url
    mov     x20, x1                 // buf
    mov     w21, w2                 // max
    mov     w22, w3                 // timeout
    cbz     x19, pia_http_e24
    cbz     x20, pia_http_e24
    cmp     w21, #64
    b.lt    pia_http_e24
    cmp     w22, #0
    b.gt    1f
    ldr     w22, =10000
1:  cmp     w22, #1000
    b.ge    1f
    mov     w22, #1000
1:  ldr     w0, =30000
    cmp     w22, w0
    b.le    1f
    ldr     w22, =30000
1:  ldr     x0, =pia_http_busy
    ldr     w0, [x0]
    cbnz    w0, pia_http_e25
    // esquema
    mov     x0, x19
    ldr     x1, =pia_str_https
    mov     w2, #8
    bl      pia_prefixo
    cbnz    w0, pia_http_e21
    mov     x0, x19
    ldr     x1, =pia_str_http
    mov     w2, #7
    bl      pia_prefixo
    cbz     w0, pia_http_e24
    add     x23, x19, #7            // host[:porta][/caminho]
    // host ate ':', '/' ou fim
    ldr     x24, =pia_http_host
    mov     x0, #0
1:  ldrb    w1, [x23, x0]
    cbz     w1, 2f
    cmp     w1, #':'
    b.eq    2f
    cmp     w1, #'/'
    b.eq    2f
    cmp     x0, #127
    b.ge    pia_http_e24
    strb    w1, [x24, x0]
    add     x0, x0, #1
    b       1b
2:  cbz     x0, pia_http_e24
    strb    wzr, [x24, x0]
    add     x23, x23, x0            // resto
    mov     w25, #80                // porta
    ldrb    w1, [x23]
    cmp     w1, #':'
    b.ne    pia_http_path
    add     x23, x23, #1
    mov     w25, #0
    mov     w0, #0                  // digitos
1:  ldrb    w1, [x23]
    cmp     w1, #'0'
    b.lt    2f
    cmp     w1, #'9'
    b.gt    2f
    mov     w2, #10
    mul     w25, w25, w2
    sub     w1, w1, #'0'
    add     w25, w25, w1
    add     x23, x23, #1
    add     w0, w0, #1
    b       1b
2:  cbz     w0, pia_http_e24
    cmp     w25, #1
    b.lt    pia_http_e24
    ldr     w1, =65535
    cmp     w25, w1
    b.gt    pia_http_e24
pia_http_path:
    ldr     x24, =pia_http_path_buf
    ldrb    w1, [x23]
    cbz     w1, 2f
    cmp     w1, #'/'
    b.ne    pia_http_e24
    mov     x0, #0
1:  ldrb    w1, [x23, x0]
    cbz     w1, 3f
    cmp     w1, #0x20
    b.le    pia_http_e24
    cmp     x0, #511
    b.ge    pia_http_e24
    strb    w1, [x24, x0]
    add     x0, x0, #1
    b       1b
3:  strb    wzr, [x24, x0]
    b       pia_http_go
2:  mov     w1, #'/'
    strb    w1, [x24]
    strb    wzr, [x24, #1]
pia_http_go:
    ldr     x0, =pia_http_busy
    mov     w1, #1
    str     w1, [x0]
    bl      pia_api_tempo_ms
    add     x26, x0, w22, uxtw      // prazo
    // DNS
    ldr     x0, =pia_http_host
    ldr     x1, =pia_ip4_buf
    bl      net_resolve
    cbnz    w0, pia_http_dns_err
    // TCP ligar
    ldr     x0, =pia_ip4_buf
    mov     w1, w25
    bl      tcp_connect
    cmp     w0, #1
    b.eq    pia_http_e25b
    cmp     w0, #2
    b.eq    pia_http_e22b
    cbnz    w0, pia_http_e24b
pia_http_wait_conn:
    bl      net_poll
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    pia_http_send
    ldr     x0, =tcp_err
    ldr     w0, [x0]
    cbnz    w0, pia_http_e27
    bl      pia_api_tempo_ms
    cmp     x0, x26
    b.lt    pia_http_wait_conn
    b       pia_http_e23
pia_http_send:
    ldr     x24, =pia_http_req
    mov     x0, x24
    ldr     x1, =pia_http_get1
    bl      pia_append
    ldr     x1, =pia_http_path_buf
    bl      pia_append
    ldr     x1, =pia_http_get2
    bl      pia_append
    ldr     x1, =pia_http_host
    bl      pia_append
    ldr     x1, =pia_http_get3
    bl      pia_append
    sub     x23, x0, x24            // total pedido
    mov     x25, #0                 // enviado
pia_http_send_loop:
    cmp     x25, x23
    b.ge    pia_http_recv_init
    add     x0, x24, x25
    sub     w1, w23, w25
    bl      tcp_send
    cmp     w0, #0
    b.le    1f
    add     x25, x25, w0, uxtw
    b       pia_http_send_loop
1:  bl      net_poll
    bl      pia_api_tempo_ms
    cmp     x0, x26
    b.lt    pia_http_send_loop
    b       pia_http_e23
pia_http_recv_init:
    mov     w23, #0                 // recebido
pia_http_recv_loop:
    bl      net_poll
    add     x0, x20, w23, uxtw
    sub     w1, w21, w23
    cbz     w1, pia_http_parse      // buffer cheio
    bl      tcp_recv
    cmp     w0, #0
    b.le    1f
    add     w23, w23, w0
    b       pia_http_recv_loop
1:  ldr     x0, =tcp_eof
    ldr     w0, [x0]
    cbnz    w0, pia_http_parse
    ldr     x0, =tcp_state
    ldr     w0, [x0]
    cbz     w0, pia_http_parse
    bl      pia_api_tempo_ms
    cmp     x0, x26
    b.lt    pia_http_recv_loop
    cbz     w23, pia_http_e23
pia_http_parse:
    bl      tcp_close
    cmp     w23, #12
    b.lt    pia_http_e28
    mov     x0, x20
    ldr     x1, =pia_str_http_slash
    mov     w2, #5
    bl      pia_prefixo
    cbz     w0, pia_http_e28
    // estado: "HTTP/1.x NNN" -> digitos em 9..11
    ldrb    w0, [x20, #9]
    cmp     w0, #'2'
    b.ne    pia_http_e28
    // procurar \r\n\r\n
    mov     w24, #0
1:  add     w0, w24, #4
    cmp     w0, w23
    b.gt    pia_http_e28
    ldrb    w0, [x20, x24]
    cmp     w0, #'\r'
    b.ne    2f
    add     x0, x20, x24
    ldrb    w1, [x0, #1]
    cmp     w1, #'\n'
    b.ne    2f
    ldrb    w1, [x0, #2]
    cmp     w1, #'\r'
    b.ne    2f
    ldrb    w1, [x0, #3]
    cmp     w1, #'\n'
    b.eq    3f
2:  add     w24, w24, #1
    b       1b
3:  add     w24, w24, #4            // inicio do corpo
    sub     w25, w23, w24           // bytes do corpo
    mov     x0, x20
    add     x1, x20, x24
    uxtw    x2, w25
    bl      pia_memcpy
    cmp     w25, w21
    b.ge    1f
    strb    wzr, [x20, x25]
1:  mov     w0, w25
    b       pia_http_done
pia_http_dns_err:
    cmp     w0, #2
    b.eq    pia_http_e22b
    mov     w0, #-26
    b       pia_http_done
pia_http_e21:
    mov     w0, #-21
    b       pia_http_ret
pia_http_e24:
    mov     w0, #-24
    b       pia_http_ret
pia_http_e25:
    mov     w0, #-25
    b       pia_http_ret
pia_http_e25b:
    mov     w0, #-25
    b       pia_http_done
pia_http_e22b:
    mov     w0, #-22
    b       pia_http_done
pia_http_e24b:
    mov     w0, #-24
    b       pia_http_done
pia_http_e27:
    bl      tcp_abort
    mov     w0, #-27
    b       pia_http_done
pia_http_e23:
    bl      tcp_abort
    mov     w0, #-23
    b       pia_http_done
pia_http_e28:
    mov     w0, #-28
pia_http_done:
    str     w0, [sp, #72]
    ldr     x0, =pia_http_busy
    str     wzr, [x0]
    ldr     w0, [sp, #72]
pia_http_ret:
    bl      pia_set_error
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// pia_prefixo: x0=str x1=prefixo w2=len -> w0=1 se comeca
pia_prefixo:
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    9f
    add     w3, w3, #1
    b       1b
2:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// pia_error_text: w0=codigo -> x0=texto pt-BR (Latin-1)
pia_error_text:
    cmp     w0, #-1
    b.eq    pia_et_1
    cmp     w0, #-2
    b.eq    pia_et_2
    cmp     w0, #-3
    b.eq    pia_et_3
    cmp     w0, #-4
    b.eq    pia_et_4
    cmp     w0, #-5
    b.eq    pia_et_5
    cmp     w0, #-6
    b.eq    pia_et_6
    cmp     w0, #-7
    b.eq    pia_et_7
    cmp     w0, #-8
    b.eq    pia_et_8
    cmp     w0, #-9
    b.eq    pia_et_9
    cmp     w0, #-11
    b.eq    pia_et_11
    cmp     w0, #-12
    b.eq    pia_et_12
    cmp     w0, #-20
    b.eq    pia_et_20
    cmp     w0, #-21
    b.eq    pia_et_21
    cmp     w0, #-22
    b.eq    pia_et_22
    cmp     w0, #-23
    b.eq    pia_et_23
    cmp     w0, #-24
    b.eq    pia_et_24
    cmp     w0, #-25
    b.eq    pia_et_25
    cmp     w0, #-26
    b.eq    pia_et_26
    cmp     w0, #-27
    b.eq    pia_et_27
    cmp     w0, #-28
    b.eq    pia_et_28
    ldr     x0, =pia_et_ok
    ret
pia_et_1:
    ldr     x0, =pia_et_s1
    ret
pia_et_2:
    ldr     x0, =pia_et_s2
    ret
pia_et_3:
    ldr     x0, =pia_et_s3
    ret
pia_et_4:
    ldr     x0, =pia_et_s4
    ret
pia_et_5:
    ldr     x0, =pia_et_s5
    ret
pia_et_6:
    ldr     x0, =pia_et_s6
    ret
pia_et_7:
    ldr     x0, =pia_et_s7
    ret
pia_et_8:
    ldr     x0, =pia_et_s8
    ret
pia_et_9:
    ldr     x0, =pia_et_s9
    ret
pia_et_11:
    ldr     x0, =pia_et_s11
    ret
pia_et_12:
    ldr     x0, =pia_et_s12
    ret
pia_et_20:
    ldr     x0, =pia_et_s20
    ret
pia_et_21:
    ldr     x0, =pia_et_s21
    ret
pia_et_22:
    ldr     x0, =pia_et_s22
    ret
pia_et_23:
    ldr     x0, =pia_et_s23
    ret
pia_et_24:
    ldr     x0, =pia_et_s24
    ret
pia_et_25:
    ldr     x0, =pia_et_s25
    ret
pia_et_26:
    ldr     x0, =pia_et_s26
    ret
pia_et_27:
    ldr     x0, =pia_et_s27
    ret
pia_et_28:
    ldr     x0, =pia_et_s28
    ret

// ---------- tabela API (passada ao app em x0) ----------
// Cabecalho: api_versao@0 tamanho@4 tela_w@8 tela_h@12,
// ponteiros de 8B a partir de 16 (ordem em docs/PIA.md).
.section .data,"aw",@progbits
.align 3
pia_api_table:
    .word PIA_API_VERSION
    .word 360                       // tamanho da tabela
    .word 1024                      // tela_w
    .word 768                       // tela_h
    .quad pia_api_sair              // 16
    .quad pia_api_redesenho         // 24
    .quad fill_rect                 // 32 retangulo
    .quad pia_api_pixel             // 40
    .quad draw_text_p               // 48 texto
    .quad pia_api_limpar            // 56
    .quad pia_api_botao             // 64 widget_botao
    .quad pia_api_alternador        // 72 widget_alternador
    .quad pia_api_deslizante        // 80 widget_deslizante
    .quad pia_api_progresso         // 88 widget_progresso
    .quad pia_api_painel            // 96 widget_painel
    .quad text_width_p              // 104 largura_texto
    .quad pia_api_ler_tecla         // 112
    .quad pia_api_ler_rato          // 120
    .quad fs_read_path              // 128 arquivo_ler
    .quad fs_write_path             // 136 arquivo_gravar
    .quad fs_delete_tree            // 144 arquivo_apagar
    .quad fs_mkdir                  // 152 pasta_criar
    .quad fs_list_path              // 160 listar_pasta
    .quad fs_stat_path              // 168 arquivo_info
    .quad sound_beep                // 176 som_tom
    .quad sound_click               // 184 som_clique
    .quad sound_set_volume          // 192
    .quad sound_get_volume          // 200
    .quad sound_voice_on            // 208 som_nota_ligar
    .quad sound_voice_off           // 216 som_nota_desligar
    .quad sound_pcm_start           // 224 som_amostras
    .quad sound_audio_stop          // 232 som_parar
    .quad pia_api_tempo_ms          // 240
    .quad pia_api_dormir_ms         // 248
    .quad pia_api_relogio           // 256
    .quad pia_api_rede_estado       // 264
    .quad net_resolve               // 272 rede_resolver
    .quad tcp_connect               // 280 rede_tcp_conectar
    .quad tcp_send                  // 288 rede_tcp_enviar
    .quad tcp_recv                  // 296 rede_tcp_receber
    .quad pia_api_tcp_estado        // 304
    .quad tcp_close                 // 312 rede_tcp_fechar
    .quad pia_api_http_get          // 320 rede_http_get
    .quad pia_api_bt_estado         // 328 bluetooth_estado
    .quad bt_probe                  // 336 bluetooth_sondar
    .quad pia_api_bt_procurar       // 344 bluetooth_procurar
    .quad pia_api_notificacao       // 352 notificacao

.section .rodata,"a",@progbits
pia_str_dir:       .asciz "/Aplicativos"
pia_str_dir_slash: .asciz "/Aplicativos/"
pia_str_ext_pia:   .asciz ".pia"
pia_str_ext_reg:   .asciz ".reg"
pia_str_http:      .asciz "http://"
pia_str_https:     .asciz "https://"
pia_str_http_slash: .asciz "HTTP/"
pia_http_get1:     .asciz "GET "
pia_http_get2:     .asciz " HTTP/1.0\r\nHost: "
pia_http_get3:     .asciz "\r\nUser-Agent: PiOS-ASM/0.7\r\nAccept: */*\r\nConnection: close\r\n\r\n"
pia_reg_nome:      .asciz "nome="
pia_reg_versao:    .asciz "\nversao="
pia_reg_autor:     .asciz "\nautor="
pia_reg_api:       .asciz "\napi="
pia_reg_icone:     .asciz "\nicone="
pia_reg_sem_icone: .asciz "nenhum"
pia_reg_tamanho:   .asciz "\ntamanho="
pia_reg_data:      .asciz "\ninstalado=sem data (o PiOS-ASM nao tem relogio de data)\n"
pia_et_ok:   .asciz "Sem erro"
pia_et_s1:   .asciz "Arquivo .pia inv\341lido"
pia_et_s2:   .asciz "Arquivo .pia truncado ou grande demais"
pia_et_s3:   .asciz "Vers\343o da API incompat\355vel"
pia_et_s4:   .asciz "Arquivo .pia corrompido (checksum)"
pia_et_s5:   .asciz "Nome do aplicativo inv\341lido"
pia_et_s6:   .asciz "C\363digo do aplicativo inv\341lido"
pia_et_s7:   .asciz "\315cone do aplicativo inv\341lido"
pia_et_s8:   .asciz "Erro de arquivo (cart\343o SD/PiOSFS)"
pia_et_s9:   .asciz "Aplicativo n\343o encontrado"
pia_et_s11:  .asciz "J\341 h\341 um aplicativo .pia aberto"
pia_et_s12:  .asciz "O aplicativo recusou abrir"
pia_et_s20:  .asciz "Ainda n\343o suportado"
pia_et_s21:  .asciz "HTTPS/TLS ainda n\343o dispon\355vel"
pia_et_s22:  .asciz "Sem rede (verifique o cabo/DHCP)"
pia_et_s23:  .asciz "Tempo esgotado"
pia_et_s24:  .asciz "Pedido inv\341lido"
pia_et_s25:  .asciz "Rede ocupada"
pia_et_s26:  .asciz "Falha ao resolver o nome (DNS)"
pia_et_s27:  .asciz "Liga\347\343o recusada"
pia_et_s28:  .asciz "Resposta HTTP inv\341lida ou n\343o-200"

.section .bss,"aw",@nobits
.align 3
pia_running:          .word 0
pia_close_requested:  .word 0
pia_redraw_requested: .word 0
pia_last_error:       .word 0
pia_exit_code:        .word 0
pia_in_callback:      .word 0
pia_content_w:        .word 0
pia_content_h:        .word 0
pia_mouse_x:          .word 0
pia_mouse_y:          .word 0
pia_mouse_btn:        .word 0
pia_key_head:         .word 0
pia_key_tail:         .word 0
pia_notification_pending: .word 0
pia_http_busy:        .word 0
.align 3
pia_saved_sp:         .quad 0
pia_current_info:     .space PIA_INFO_SIZE
pia_current_desc:     .space PIA_DESC_SIZE
pia_info_tmp:         .space PIA_INFO_SIZE
pia_stat_buf:         .space 48
pia_hdr_buf:          .space PIA_HDR_SIZE
pia_path_buf:         .space 320
pia_path2_buf:        .space 320
pia_name_buf:         .space 64
pia_reg_buf:          .space 640
pia_dirents:          .space 64*48
pia_list_buf:         .space 16*PIA_LIST_ENT
pia_key_queue:        .space 64*4
pia_notification_text: .space 128
pia_http_host:        .space 128
pia_http_path_buf:    .space 512
pia_http_req:         .space 1024
pia_ip4_buf:          .space 4
.align 4
pia_buf:              .space PIA_MAX_TOTAL
.section .text,"ax",@progbits
