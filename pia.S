.section .text,"ax",@progbits
// ============================================================
// pia.S - Aplicativos .pia instalaveis (v0.8)
// Formato completo em docs/PIA.md. Resumo:
//   pacote .pia = cabecalho 256B + icone opcional + codigo
//   AArch64 posicao-independente, carregado em PIA_BASE.
//   Instalar copia para /Sistema/Aplicativos/<nome>.pia e grava o
//   registo /Sistema/Aplicativos/<nome>.reg (texto chave=valor).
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
// v0.8: ate 4 apps .pia abertos ao mesmo tempo (areas de
// 4 MiB separadas, janelas independentes) e os 21
// aplicativos de fabrica sao pacotes .pia pre-instalados
// em /Sistema/Aplicativos, desinstalaveis em Configuracoes
// (protegidos: Configuracoes, Gerenciador de arquivos e
// Lixeira), com recuperacao em /Sistema/Recuperacao e
// catalogo embutido no kernel. A API valida ponteiros
// dentro de callbacks (area da instancia) e recusa
// escrita em /Sistema/Aplicativos, /Sistema e configuracoes.
//
// LIMITES HONESTOS: sem MMU completo (validacao de
// ponteiros nao impede instrucoes diretas fora da area;
// plano em docs/PIA.md); callback que nunca retorna bloqueia
// o ambiente (sem preempcao); Bluetooth e esqueleto HCI
// (sondar/estado, sem pareamento); rede_http_get aceita
// http:// e https:// (TLS 1.3 de tls.S, com verificacao de
// certificado; erro de certificado nunca e ignorado nem
// convertido em http); nao ha relogio de data (so hora do
// dia base+uptime); notificacoes sao fila de 1 mensagem
// para o gestor mostrar, se ele a implementar.
// ============================================================

.ifdef PIA_BASE_ASM
.equ PIA_BASE,        PIA_BASE_ASM // vem do boot.S por placa
.else
.equ PIA_BASE,        0x10000000   // testes isolados
.endif
.equ PIA_AREA_SIZE,   0x400000     // 4 MiB codigo+dados+pilha
.equ PIA_STACK_TOP,   PIA_BASE + PIA_AREA_SIZE
.equ PIA_MAX_CODE,    1048576      // 1 MiB de codigo
.equ PIA_HDR_SIZE,    256
.equ PIA_MAX_ICON,    16384        // 64x64x4
.equ PIA_MAX_TOTAL,   1065216      // 256+16384+1048576
.equ PIA_API_VERSION, 1
.equ PIA_INFO_SIZE,   128
.equ PIA_DESC_SIZE,   128
.equ PIA_LIST_ENT,    96
.equ PIA_RET_SAIR,    2            // retorno reservado: fechar
.equ PIA_MAX_INST,    4            // apps .pia abertos (v0.8)
.equ PIA_INST_SIZE,   512
.equ PIA_INST_RUNNING, 0
.equ PIA_INST_WIN,    4
.equ PIA_INST_BASE,   8
.equ PIA_INST_CODESIZE, 16
.equ PIA_INST_CW,     20
.equ PIA_INST_CH,     24
.equ PIA_INST_CX,     28
.equ PIA_INST_CY,     32
.equ PIA_INST_CLOSE,  36
.equ PIA_INST_REDRAW, 40
.equ PIA_INST_EXIT,   44
.equ PIA_INST_INFO,   48
.equ PIA_INST_DESC,   176
.equ PIA_FACTORY_COUNT, 19
.equ PIA_LIST_MAX,    64

// Codigos de erro (negativos; pia_error_text da o texto):
//  -1 magic invalido        -2 truncado/tamanho invalido
//  -3 API incompativel      -4 checksum nao confere
//  -5 nome invalido         -6 codigo/entrada/flags invalido
//  -7 icone invalido        -8 erro de arquivo/PiOSFS
//  -9 nao encontrado       -11 limite/ja aberto (4 inst.)
// -12 app recusou abrir    -13 aplicativo protegido
// -20 nao suportado (esqueleto)
// -21 (antigo: HTTPS indisponivel; ja nao e devolvido)
// -22 sem rede/IP          -23 tempo esgotado
// -24 pedido/URL/argumento invalido
// -25 ocupado (TCP/HTTP)   -26 falha de DNS
// -27 ligacao recusada/erro TCP  -28 HTTP nao-200
// -29 certificado expirado/ainda nao valido
// -30 certificado nao corresponde ao servidor
// -31 certificado nao confiavel (cadeia/assinatura)
// -32 falha na conexao segura (TLS)
// -33 data/hora por acertar (sem NTP nao ha verificacao
//     de validade do certificado)
// Codigos de tls_last_error() (tls.S):
//   -2 TCP, -3 prazo, -5 sem relogio, -8 certificado,
//   -9 CertificateVerify, -15 hostname invalido; resto
//   = falha TLS generica (-32). Para -8, o detalhe vem de
//   tls_last_x509_error() (tls_x509.S): -3 expirado, -4
//   ainda nao valido, -5 nome nao casa, resto = cadeia/
//   assinatura/uso nao confiavel.
// tls_connect falhado ja fechou o TCP; tls_close fecha a
// sessao TLS e o TCP por baixo. tls_recv -1 = fechado ou
// erro: limpo so se tls_last_error()==0.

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

// pia_is_common: w0=1 se sessao de utilizador comum
pia_is_common:
    adrp    x0, session_uid
    add     x0, x0, :lo12:session_uid
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    adrp    x0, session_role
    add     x0, x0, :lo12:session_role
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w0, eq
    ret
9:  mov     w0, #0
    ret

// pia_own_prefix: x0=out -> "Usuario/<login>/Aplicativos/"
pia_own_prefix:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     w1, #200
    bl      users_home_path
    mov     x0, x19
    bl      pia_strlen
    add     x0, x19, x0
    adrp    x1, pia_str_apps_suffix
    add     x1, x1, :lo12:pia_str_apps_suffix
    bl      pia_append
    strb    wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

// pia_build_path: x0=nome x1=extensao(".pia"/".reg") x2=out
// -> w0=0/-5. Admin/guard: "/Sistema/Aplicativos/<nome><ext>".
// Comum: o aplicativo dele em Usuario/<login>/Aplicativos se
// existir; senao o do sistema se existir (abrir fabrica);
// senao o dele (alvo de instalar).
pia_build_path:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    bl      pia_validate_nome
    cbnz    w0, 9f
    bl      pia_is_common
    cbz     w0, pbp_system
    mov     x0, x21
    bl      pia_own_prefix
    mov     x0, x21
    bl      pia_strlen
    add     x0, x21, x0
    mov     x1, x19
    bl      pia_append
    mov     x1, x20
    bl      pia_append
    strb    wzr, [x0]
    mov     x0, x21
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cbz     w0, pbp_ok              // dele existe: e esse
    // sistema existe?
    adrp    x0, pia_sys_path_buf
    add     x0, x0, :lo12:pia_sys_path_buf
    adrp    x1, pia_str_dir_slash
    add     x1, x1, :lo12:pia_str_dir_slash
    bl      pia_append
    mov     x1, x19
    bl      pia_append
    mov     x1, x20
    bl      pia_append
    strb    wzr, [x0]
    adrp    x0, pia_sys_path_buf
    add     x0, x0, :lo12:pia_sys_path_buf
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cbnz    w0, pbp_ok              // nao: alvo e o dele
    mov     x0, x21                 // sim: caminho do sistema
    adrp    x1, pia_sys_path_buf
    add     x1, x1, :lo12:pia_sys_path_buf
    bl      pia_append
    strb    wzr, [x0]
    b       pbp_ok
pbp_system:
    mov     x0, x21
    adrp    x1, pia_str_dir_slash
    add     x1, x1, :lo12:pia_str_dir_slash
    bl      pia_append
    mov     x1, x19
    bl      pia_append
    mov     x1, x20
    bl      pia_append
    strb    wzr, [x0]
pbp_ok:
    mov     w0, #0
9:  ldp     x21, x22, [sp, #16]
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// pia_set_error: w0=codigo -> w0 (grava pia_last_error)
pia_set_error:
    adrp    x1, pia_last_error
    add     x1, x1, :lo12:pia_last_error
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
    movz    x1, #18768  // "PIA1" + zeros
    movk    x1, #12609, lsl #16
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
    movz    w0, #16640
    movk    w0, #16, lsl #16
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
    mov     w0, #1048576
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
    movz    w2, #403           // FNV prime
    movk    w2, #256, lsl #16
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
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cbnz    w0, pia_inspect_nf
    adrp    x0, pia_stat_buf
    add     x0, x0, :lo12:pia_stat_buf
    ldr     x21, [x0, #256]         // tamanho u64
    ldr     w0, [x0, #268]          // tipo
    cbnz    w0, pia_inspect_e8      // e pasta
    movz    x0, #16640
    movk    x0, #16, lsl #16
    cmp     x21, x0
    b.gt    pia_inspect_e2
    mov     x0, x19
    adrp    x1, pia_buf
    add     x1, x1, :lo12:pia_buf
    movz    w2, #16640
    movk    w2, #16, lsl #16
    bl      fs_read_path
    cmp     w0, w21
    b.ne    pia_inspect_e8
    adrp    x0, pia_buf
    add     x0, x0, :lo12:pia_buf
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

// pia_ensure_dir: cria /Sistema/Aplicativos se nao existir.
// -> w0=0 ok, -8 erro (ex.: PiOSFS v2 sem pastas)
pia_ensure_dir:
    stp     x29, x30, [sp, #-16]!
    bl      pia_is_common
    cbz     w0, 5f
    adrp    x0, pia_sys_path_buf
    add     x0, x0, :lo12:pia_sys_path_buf
    bl      pia_own_prefix
    adrp    x0, pia_sys_path_buf
    add     x0, x0, :lo12:pia_sys_path_buf
    bl      pia_strlen
    sub     x0, x0, #1              // tirar '/' final
    adrp    x1, pia_sys_path_buf
    add     x1, x1, :lo12:pia_sys_path_buf
    strb    wzr, [x1, x0]
    adrp    x0, pia_sys_path_buf
    add     x0, x0, :lo12:pia_sys_path_buf
    bl      fs_resolve_path
    cmp     w0, #0
    b.gt    6f
    adrp    x0, pia_sys_path_buf
    add     x0, x0, :lo12:pia_sys_path_buf
    bl      fs_mkdir
    cmp     w0, #0
    b.lt    7f
6:  mov     w0, #0
    b       3f
7:  mov     w0, #-8
    b       3f
5:  adrp    x0, pia_str_sistema
    add     x0, x0, :lo12:pia_str_sistema
    bl      fs_resolve_path
    cmp     w0, #0
    b.gt    0f
    adrp    x0, pia_str_sistema
    add     x0, x0, :lo12:pia_str_sistema
    bl      fs_mkdir
0:  adrp    x0, pia_str_dir
    add     x0, x0, :lo12:pia_str_dir
    bl      fs_resolve_path
    cmp     w0, #0
    b.gt    1f                      // ja existe (id>0)
    adrp    x0, pia_str_dir
    add     x0, x0, :lo12:pia_str_dir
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
// /Sistema/Sistema/Aplicativos/<nome>.pia + .reg.
pia_install:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    adrp    x1, pia_info_tmp
    add     x1, x1, :lo12:pia_info_tmp
    bl      pia_inspect_path
    cbnz    w0, pia_install_ret
    bl      pia_ensure_dir
    cbnz    w0, pia_install_ret
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp       // nome
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_install_ret
    bl      pia_is_common
    cbz     w0, 1f
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf       // comum: alvo tem de ser dele
    ldrb    w0, [x0, #1]
    cmp     w0, #'S'                // "/Sistema/..." = fabrica
    b.eq    pia_install_e13
1:
    // ja existia?
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cmp     w0, #0
    cset    w20, eq                 // 1 = atualizado
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    ldr     w21, [x0, #96]          // total
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_buf
    add     x1, x1, :lo12:pia_buf
    mov     w2, w21
    bl      fs_write_path
    cbnz    w0, pia_install_e8
    // registo .reg (com campos de fabrica se o pacote
    // for exatamente o de fabrica, ex. vindo da recuperacao)
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    bl      pia_factory_match_info
    mov     w1, w0
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    bl      pia_write_reg
    cbnz    w0, pia_install_e8
    mov     w0, w20
    b       pia_install_ret
pia_install_e13:
    mov     w0, #-13
    b       pia_install_ret
pia_install_e8:
    mov     w0, #-8
pia_install_ret:
    bl      pia_set_error
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_list: x0=out w1=max -> w0=n apps validos (ou erro).
// Entrada de 96B: nome[32]@0 versao[16]@32 tamanho@48
// codigo_tam@52 icone_w@56 icone_h@60 api@64 flags@68
// origem@72 (0=utilizador, 1=fabrica) id_sistema@76
// (-1 utilizador) protegido@80 tipo@84 (0=.pia real,
// 1=interno) reservado@88. Ordem: fabrica por id_sistema,
// depois utilizador pela ordem da pasta. out=0/max=0 so
// conta. Sem pasta /Sistema/Aplicativos devolve 0. Arquivos .pia
// invalidos sao ignorados. Um pacote com nome de fabrica
// mas conteudo diferente e do utilizador.
pia_list:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     x19, x0                 // out
    mov     w20, w1                 // max
    mov     w21, #0                 // recolhidos
    adrp    x0, pia_scan_pass
    add     x0, x0, :lo12:pia_scan_pass
    str     wzr, [x0]
pia_list_scan:
    adrp    x0, pia_scan_pass
    add     x0, x0, :lo12:pia_scan_pass
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, pia_str_dir
    add     x0, x0, :lo12:pia_str_dir
    adrp    x1, pia_scan_prefix
    add     x1, x1, :lo12:pia_scan_prefix
    adrp    x2, pia_str_dir_slash
    add     x2, x2, :lo12:pia_str_dir_slash
    str     x2, [x1]
    b       2f
1:  adrp    x0, pia_own_dir_buf
    add     x0, x0, :lo12:pia_own_dir_buf
    bl      pia_own_prefix
    adrp    x0, pia_own_dir_buf
    add     x0, x0, :lo12:pia_own_dir_buf
    bl      pia_strlen
    sub     x0, x0, #1
    adrp    x1, pia_own_dir_buf
    add     x1, x1, :lo12:pia_own_dir_buf
    strb    wzr, [x1, x0]
    adrp    x0, pia_scan_prefix
    add     x0, x0, :lo12:pia_scan_prefix
    adrp    x1, pia_own_prefix_buf
    add     x1, x1, :lo12:pia_own_prefix_buf
    str     x1, [x0]
    adrp    x0, pia_own_prefix_buf
    add     x0, x0, :lo12:pia_own_prefix_buf
    bl      pia_own_prefix
    adrp    x0, pia_own_dir_buf
    add     x0, x0, :lo12:pia_own_dir_buf
2:  bl      fs_resolve_path
    cmp     w0, #0
    b.le    pia_list_next_pass      // sem pasta: proxima/fim
    adrp    x1, pia_dirents
    add     x1, x1, :lo12:pia_dirents
    mov     w2, #128
    bl      fs_list_dir
    cmp     w0, #0
    b.lt    pia_list_e8
    mov     w22, w0                 // n dirents
    mov     w23, #0                 // i
pia_list_loop:
    cmp     w23, w22
    b.ge    pia_list_next_pass
    cmp     w21, #PIA_LIST_MAX
    b.ge    pia_list_next_pass
    adrp    x24, pia_dirents
    add     x24, x24, :lo12:pia_dirents
    mov     w0, #288
    mul     w0, w23, w0
    add     x24, x24, w0, uxtw      // dirent v4
    ldr     w0, [x24, #268]         // tipo
    cbnz    w0, pia_list_next       // pasta: ignorar
    mov     x0, x24                 // nome termina .pia?
    bl      pia_strlen
    cmp     x0, #5
    b.lt    pia_list_next
    add     x1, x24, x0
    sub     x1, x1, #4
    adrp    x2, pia_str_ext_pia
    add     x2, x2, :lo12:pia_str_ext_pia
    mov     x0, x1
    mov     x1, x2
    bl      strcmp
    cbnz    w0, pia_list_next
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_scan_prefix
    add     x1, x1, :lo12:pia_scan_prefix
    ldr     x1, [x1]
    bl      pia_append
    mov     x1, x24
    bl      pia_append
    strb    wzr, [x0]
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_hdr_buf
    add     x1, x1, :lo12:pia_hdr_buf
    mov     w2, #PIA_HDR_SIZE
    mov     w3, #0
    bl      fs_read_at
    cmp     w0, #PIA_HDR_SIZE
    b.ne    pia_list_next
    adrp    x0, pia_hdr_buf
    add     x0, x0, :lo12:pia_hdr_buf
    mov     w1, #PIA_HDR_SIZE
    adrp    x2, pia_info_tmp
    add     x2, x2, :lo12:pia_info_tmp
    bl      pia_parse_header
    cbnz    w0, pia_list_next
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    ldr     w0, [x0, #96]           // total do cabecalho
    ldr     x1, [x24, #256]         // tamanho no PiOSFS u64
    cmp     x0, x1
    b.ne    pia_list_next
    mov     w0, #PIA_LIST_ENT
    mul     w0, w21, w0
    adrp    x25, pia_list_buf
    add     x25, x25, :lo12:pia_list_buf
    add     x25, x25, w0, uxtw      // entrada recolhida
    mov     x0, x25
    mov     w1, #0
    mov     x2, #PIA_LIST_ENT
    bl      pia_memset
    mov     x0, x25
    adrp    x1, pia_info_tmp
    add     x1, x1, :lo12:pia_info_tmp
    mov     x2, #48                 // nome+versao
    bl      pia_memcpy
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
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
    mov     w1, #-1
    str     w1, [x25, #76]          // id_sistema
    adrp    x0, pia_scan_pass
    add     x0, x0, :lo12:pia_scan_pass
    ldr     w0, [x0]
    cbnz    w0, pia_list_count      // dele: sempre do utilizador
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    bl      pia_factory_match_info
    cmp     w0, #0
    b.lt    pia_list_count
    mov     w1, #1
    str     w1, [x25, #72]          // origem=fabrica
    str     w0, [x25, #76]
    str     w0, [sp, #64]
    bl      pia_factory_entry
    ldr     w1, [x0, #24]           // flags
    and     w2, w1, #1
    str     w2, [x25, #80]          // protegido
    tst     w1, #2
    cset    w2, ne
    str     w2, [x25, #84]          // tipo interno?
pia_list_count:
    add     w21, w21, #1
pia_list_next:
    add     w23, w23, #1
    b       pia_list_loop
pia_list_next_pass:
    adrp    x0, pia_scan_pass
    add     x0, x0, :lo12:pia_scan_pass
    ldr     w0, [x0]
    cbnz    w0, pia_list_sort
    bl      pia_is_common
    cbz     w0, pia_list_sort
    adrp    x0, pia_scan_pass
    add     x0, x0, :lo12:pia_scan_pass
    mov     w1, #1
    str     w1, [x0]
    b       pia_list_scan
pia_list_sort:
    // insercao: fabrica (por id) antes do utilizador;
    // utilizador mantem a ordem da pasta (estavel)
    mov     w22, #1                 // i
1:  cmp     w22, w21
    b.ge    pia_list_copy
    mov     w0, #PIA_LIST_ENT
    mul     w0, w22, w0
    adrp    x24, pia_list_buf
    add     x24, x24, :lo12:pia_list_buf
    add     x24, x24, w0, uxtw      // &a[i]
    // guardar a[i] em pia_name_buf+... usar pia_reg_buf
    adrp    x0, pia_reg_buf
    add     x0, x0, :lo12:pia_reg_buf
    mov     x1, x24
    mov     x2, #PIA_LIST_ENT
    bl      pia_memcpy
    sub     w23, w22, #1            // j=i-1
2:  cmp     w23, #0
    b.lt    3f
    mov     w0, #PIA_LIST_ENT
    mul     w0, w23, w0
    adrp    x24, pia_list_buf
    add     x24, x24, :lo12:pia_list_buf
    add     x24, x24, w0, uxtw      // &a[j]
    adrp    x25, pia_reg_buf
    add     x25, x25, :lo12:pia_reg_buf       // chave
    // chave deve vir antes de a[j]?
    ldr     w0, [x25, #72]
    ldr     w1, [x24, #72]
    cmp     w0, w1
    b.gt    4f                      // chave fabrica, a[j] nao
    b.lt    3f
    cbz     w0, 3f                  // ambos utilizador: estavel
    ldr     w0, [x25, #76]
    ldr     w1, [x24, #76]
    cmp     w0, w1
    b.ge    3f
4:  // a[j+1]=a[j]
    add     x0, x24, #PIA_LIST_ENT
    mov     x1, x24
    mov     x2, #PIA_LIST_ENT
    bl      pia_memcpy
    sub     w23, w23, #1
    b       2b
3:  add     w23, w23, #1
    mov     w0, #PIA_LIST_ENT
    mul     w0, w23, w0
    adrp    x1, pia_list_buf
    add     x1, x1, :lo12:pia_list_buf
    add     x0, x1, w0, uxtw
    adrp    x1, pia_reg_buf
    add     x1, x1, :lo12:pia_reg_buf
    mov     x2, #PIA_LIST_ENT
    bl      pia_memcpy
    add     w22, w22, #1
    b       1b
pia_list_copy:
    cbz     x19, pia_list_done
    cmp     w20, #0
    b.le    pia_list_done
    cmp     w20, w21
    b.le    1f
    mov     w20, w21
1:  mov     x0, x19
    adrp    x1, pia_list_buf
    add     x1, x1, :lo12:pia_list_buf
    mov     w2, #PIA_LIST_ENT
    mul     x2, x20, x2
    bl      pia_memcpy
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

// pia_uninstall: x0=nome -> w0=0 ok, -9 nao instalado,
// -13 protegido. Apaga /Sistema/Aplicativos/<nome>.pia e o .reg.
// Se o app estiver aberto, recusa com -11 (fechar a
// janela primeiro). Apps de fabrica protegidos com o
// pacote original nao desinstalam.
pia_uninstall:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x0, x19
    bl      pia_find_running
    cmp     w0, #0
    b.ge    pia_uninstall_e11       // aberto: fechar primeiro
    mov     x0, x19
    bl      pia_factory_find
    cmp     w0, #0
    b.lt    1f
    str     w0, [sp, #24]
    bl      pia_factory_entry
    ldr     w0, [x0, #24]
    tst     w0, #1
    b.eq    1f
    b       pia_uninstall_e13       // protegido: nunca, por
                                    // ninguem (nem guard/admin),
                                    // mesmo pacote substituido
1:  mov     x0, x19
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_uninstall_ret
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cbnz    w0, pia_uninstall_nf
    bl      pia_is_common
    cbz     w0, 2f
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    ldrb    w0, [x0, #1]
    cmp     w0, #'S'
    b.eq    pia_uninstall_e13       // fabrica/sistema: nao
2:  adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    bl      fs_delete_tree
    cbnz    w0, pia_uninstall_e8
    mov     x0, x19
    adrp    x1, pia_str_ext_reg
    add     x1, x1, :lo12:pia_str_ext_reg
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    bl      fs_delete_tree          // .reg pode nao existir
    mov     w0, #0
    b       pia_uninstall_ret
pia_uninstall_e11:
    mov     w0, #-11
    b       pia_uninstall_ret
pia_uninstall_e13:
    mov     w0, #-13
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
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_icon_ret
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_info_tmp
    add     x1, x1, :lo12:pia_info_tmp
    bl      pia_inspect_path
    cbnz    w0, pia_icon_ret
    adrp    x21, pia_info_tmp
    add     x21, x21, :lo12:pia_info_tmp
    ldr     w0, [x21, #100]          // icone_w
    cbz     w0, pia_icon_none
    mov     w22, w0
    ldr     w1, [x21, #104]
    mul     w2, w0, w1
    lsl     w2, w2, #2              // bytes
    cmp     w2, w20
    b.gt    pia_icon_e2
    mov     x0, x19
    adrp    x1, pia_buf
    add     x1, x1, :lo12:pia_buf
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
    adrp    x0, pia_install_hook
    add     x0, x0, :lo12:pia_install_hook
    adrp    x1, pia_hook_install
    add     x1, x1, :lo12:pia_hook_install
    str     x1, [x0]
    adrp    x0, pia_uninstall_hook
    add     x0, x0, :lo12:pia_uninstall_hook
    adrp    x1, pia_hook_uninstall
    add     x1, x1, :lo12:pia_hook_uninstall
    str     x1, [x0]
    adrp    x0, pia_info_hook
    add     x0, x0, :lo12:pia_info_hook
    adrp    x1, pia_hook_info
    add     x1, x1, :lo12:pia_hook_info
    str     x1, [x0]
    adrp    x0, pia_app_count_hook
    add     x0, x0, :lo12:pia_app_count_hook
    adrp    x1, pia_hook_count
    add     x1, x1, :lo12:pia_hook_count
    str     x1, [x0]
    adrp    x0, pia_app_open_hook
    add     x0, x0, :lo12:pia_app_open_hook
    adrp    x1, pia_hook_open
    add     x1, x1, :lo12:pia_hook_open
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
    adrp    x1, pia_info_tmp
    add     x1, x1, :lo12:pia_info_tmp
    bl      pia_inspect_path
    cbnz    w0, 9f
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    mov     x1, x19
    mov     w2, #64
    bl      pia_utf8_para_latin1
    mov     x0, x20
    adrp    x1, pia_info_tmp
    add     x1, x1, :lo12:pia_info_tmp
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

// pia_hook_uninstall: x0="/Sistema/Aplicativos/<nome>.pia" -> 0/1
pia_hook_uninstall:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      pia_strlen
    cmp     x0, #19                 // "/Sistema/Aplicativos/" + ".pia"
    b.lt    9f
    sub     x0, x0, #18             // nome = total-14-4
    cmp     x0, #27
    b.gt    9f
    adrp    x1, pia_name_buf
    add     x1, x1, :lo12:pia_name_buf
    add     x2, x19, #14
    mov     x3, #0
1:  cmp     x3, x0
    b.ge    2f
    ldrb    w4, [x2, x3]
    strb    w4, [x1, x3]
    add     x3, x3, #1
    b       1b
2:  strb    wzr, [x1, x3]
    adrp    x0, pia_name_buf
    add     x0, x0, :lo12:pia_name_buf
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
    adrp    x0, pia_list_buf
    add     x0, x0, :lo12:pia_list_buf
    mov     w1, #16
    bl      pia_list
    cmp     w19, w0
    b.ge    9f
    mov     w0, #PIA_LIST_ENT
    mul     w0, w19, w0
    adrp    x1, pia_list_buf
    add     x1, x1, :lo12:pia_list_buf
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
    adrp    x10, pia_saved_sp
    add     x10, x10, :lo12:pia_saved_sp
    mov     x11, sp
    str     x11, [x10]
    adrp    x10, pia_in_callback
    add     x10, x10, :lo12:pia_in_callback
    mov     w11, #1
    str     w11, [x10]
    adrp    x10, pia_current_slot
    add     x10, x10, :lo12:pia_current_slot
    ldr     w11, [x10]
    adrp    x10, pia_callback_slot
    add     x10, x10, :lo12:pia_callback_slot
    str     w11, [x10]
    movz    x10, #(PIA_BASE & 0xFFFF)
    movk    x10, #((PIA_BASE >> 16) & 0xFFFF), lsl #16
    movk    x10, #((PIA_BASE >> 32) & 0xFFFF), lsl #32
    mov     w11, #PIA_AREA_SIZE
    adrp    x12, pia_current_slot
    add     x12, x12, :lo12:pia_current_slot
    ldr     w12, [x12]
    mul     w11, w12, w11
    add     x10, x10, w11, uxtw
    add     x10, x10, #PIA_AREA_SIZE
    mov     sp, x10
    blr     x9
    adrp    x10, pia_saved_sp
    add     x10, x10, :lo12:pia_saved_sp
    ldr     x10, [x10]
    mov     sp, x10
    adrp    x10, pia_in_callback
    add     x10, x10, :lo12:pia_in_callback
    str     wzr, [x10]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldp     x29, x30, [sp, #80]
    ldp     x19, x20, [sp], #96
    ret

// // pia_launch: x0=nome -> w0=0 aberto (callbacks em
// pia_current_desc, info em pia_current_info), ou erro.
// Carrega o codigo na area da instancia (zerada antes),
// chama a entrada uma vez: entrada(api, base, codigo_tam,
// desc). Ate 4 instancias; -11 no limite ou se o mesmo
// app ja estiver aberto (fica selecionado p/ focar).
pia_launch:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0                 // nome
    bl      pia_find_running
    cmp     w0, #0
    b.lt    1f
    bl      pia_select_slot         // ja aberto: selecionar
    b       pia_launch_e11
1:  bl      pia_free_slot
    cmp     w0, #0
    b.lt    pia_launch_e11          // 4 instancias abertas
    mov     w23, w0                 // slot
    bl      pia_select_slot
    mov     x0, x19
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    cbnz    w0, pia_launch_ret
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_current_info
    add     x1, x1, :lo12:pia_current_info
    bl      pia_inspect_path        // valida + pia_buf
    cbnz    w0, pia_launch_ret
    // base da instancia
    mov     w0, w23
    bl      pia_slot_base
    mov     x22, x0                 // base
    // zerar a area da instancia (codigo+dados+pilha)
    mov     x0, x22
    add     x1, x22, #PIA_AREA_SIZE
1:  cmp     x0, x1
    b.ge    2f
    str     xzr, [x0], #8
    b       1b
2:  adrp    x20, pia_current_info
    add     x20, x20, :lo12:pia_current_info
    mov     x0, x22
    adrp    x1, pia_buf
    add     x1, x1, :lo12:pia_buf
    ldr     w2, [x20, #88]          // codigo_off
    add     x1, x1, w2, uxtw
    ldr     w2, [x20, #92]          // codigo_tam
    uxtw    x2, w2
    bl      pia_memcpy
    mov     x0, x22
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
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    mov     w1, #0
    mov     x2, #PIA_DESC_SIZE
    bl      pia_memset
    adrp    x0, pia_close_requested
    add     x0, x0, :lo12:pia_close_requested
    str     wzr, [x0]
    adrp    x0, pia_redraw_requested
    add     x0, x0, :lo12:pia_redraw_requested
    str     wzr, [x0]
    adrp    x0, pia_content_w
    add     x0, x0, :lo12:pia_content_w
    str     wzr, [x0]
    adrp    x0, pia_content_h
    add     x0, x0, :lo12:pia_content_h
    str     wzr, [x0]
    adrp    x0, pia_content_x
    add     x0, x0, :lo12:pia_content_x
    str     wzr, [x0]
    adrp    x0, pia_content_y
    add     x0, x0, :lo12:pia_content_y
    str     wzr, [x0]
    // registar a instancia antes da entrada
    mov     w0, w23
    bl      pia_inst_ptr
    mov     w1, #1
    str     w1, [x0, #PIA_INST_RUNNING]
    mov     w1, #-1
    str     w1, [x0, #PIA_INST_WIN]
    str     x22, [x0, #PIA_INST_BASE]
    ldr     w1, [x20, #92]
    str     w1, [x0, #PIA_INST_CODESIZE]
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    mov     w1, #1
    str     w1, [x0]
    // chamar a entrada: (api, base, codigo_tam, desc)
    ldr     w0, [x20, #84]          // entrada (offset)
    add     x0, x22, w0, uxtw
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
    mov     x2, x22
    ldr     w3, [x20, #92]
    adrp    x4, pia_current_desc
    add     x4, x4, :lo12:pia_current_desc
    bl      pia_call_app
    cmp     w0, #PIA_RET_SAIR
    b.eq    pia_launch_recusou
    cbnz    w0, pia_launch_recusou
    adrp    x21, pia_current_desc
    add     x21, x21, :lo12:pia_current_desc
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
2:  ldr     w0, [x21, #4]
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
    bl      pia_sync_to_inst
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
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// pia_ptr_no_codigo: x0=ptr -> w0=0 se dentro do codigo
pia_ptr_no_codigo:
    adrp    x1, pia_current_slot
    add     x1, x1, :lo12:pia_current_slot
    ldr     w1, [x1]
    movz    x2, #(PIA_BASE & 0xFFFF)
    movk    x2, #((PIA_BASE >> 16) & 0xFFFF), lsl #16
    movk    x2, #((PIA_BASE >> 32) & 0xFFFF), lsl #32
    mov     w3, #PIA_AREA_SIZE
    mul     w3, w1, w3
    add     x2, x2, w3, uxtw        // base da instancia
    cmp     x0, x2
    b.lt    9f
    adrp    x1, pia_current_info
    add     x1, x1, :lo12:pia_current_info
    ldr     w1, [x1, #92]           // codigo_tam
    add     x1, x2, w1, uxtw
    cmp     x0, x1
    b.ge    9f
    tst     x0, #3
    b.ne    9f
    mov     w0, #0
    ret
9:  mov     w0, #-6
    ret

// // pia_unload: descarrega a instancia selecionada (apos
// fechar aprovado ou forcado). -> w0=0
pia_unload:
    stp     x19, x30, [sp, #-16]!
    // o som e partilhado: so parar se nao ficar nenhum app
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    str     wzr, [x0]
    adrp    x0, pia_close_requested
    add     x0, x0, :lo12:pia_close_requested
    str     wzr, [x0]
    adrp    x0, pia_redraw_requested
    add     x0, x0, :lo12:pia_redraw_requested
    str     wzr, [x0]
    adrp    x0, pia_current_info
    add     x0, x0, :lo12:pia_current_info
    mov     w1, #0
    mov     x2, #PIA_INFO_SIZE
    bl      pia_memset
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    mov     w1, #0
    mov     x2, #PIA_DESC_SIZE
    bl      pia_memset
    bl      pia_sync_to_inst
    adrp    x0, pia_current_slot
    add     x0, x0, :lo12:pia_current_slot
    ldr     w0, [x0]
    bl      pia_inst_ptr
    cbz     x0, 9f
    str     wzr, [x0, #PIA_INST_RUNNING]
    mov     w1, #-1
    str     w1, [x0, #PIA_INST_WIN]
9:  bl      pia_running_count
    cbnz    w0, 8f
    bl      sound_audio_stop
8:  mov     w0, #0
    ldp     x19, x30, [sp], #16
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
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dd_nada
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #32]
    cbz     x0, pia_dd_nada
    adrp    x0, pia_content_w
    add     x0, x0, :lo12:pia_content_w
    str     w21, [x0]
    adrp    x0, pia_content_h
    add     x0, x0, :lo12:pia_content_h
    str     w22, [x0]
    adrp    x0, pia_content_x
    add     x0, x0, :lo12:pia_content_x
    str     w19, [x0]
    adrp    x0, pia_content_y
    add     x0, x0, :lo12:pia_content_y
    str     w20, [x0]
    adrp    x0, pia_redraw_requested
    add     x0, x0, :lo12:pia_redraw_requested
    str     wzr, [x0]
    mov     w0, w19
    mov     w1, w20
    bl      draw_offset_set
    mov     w0, w19
    mov     w1, w20
    add     w2, w19, w21
    add     w3, w20, w22
    bl      clip_set
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #32]
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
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
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dc_nada
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #40]
    cbz     x0, pia_dc_nada
    // callback(api, x, y, botao, pressionado) via call_app2
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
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
    adrp    x10, pia_saved_sp
    add     x10, x10, :lo12:pia_saved_sp
    mov     x11, sp
    str     x11, [x10]
    adrp    x10, pia_in_callback
    add     x10, x10, :lo12:pia_in_callback
    mov     w11, #1
    str     w11, [x10]
    adrp    x10, pia_current_slot
    add     x10, x10, :lo12:pia_current_slot
    ldr     w11, [x10]
    adrp    x10, pia_callback_slot
    add     x10, x10, :lo12:pia_callback_slot
    str     w11, [x10]
    movz    x10, #(PIA_BASE & 0xFFFF)
    movk    x10, #((PIA_BASE >> 16) & 0xFFFF), lsl #16
    movk    x10, #((PIA_BASE >> 32) & 0xFFFF), lsl #32
    mov     w11, #PIA_AREA_SIZE
    adrp    x12, pia_current_slot
    add     x12, x12, :lo12:pia_current_slot
    ldr     w12, [x12]
    mul     w11, w12, w11
    add     x10, x10, w11, uxtw
    add     x10, x10, #PIA_AREA_SIZE
    mov     sp, x10
    blr     x9
    adrp    x10, pia_saved_sp
    add     x10, x10, :lo12:pia_saved_sp
    ldr     x10, [x10]
    mov     sp, x10
    adrp    x10, pia_in_callback
    add     x10, x10, :lo12:pia_in_callback
    str     wzr, [x10]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldp     x29, x30, [sp, #80]
    ldp     x19, x20, [sp], #96
    ret

// pia_dispatch_roda: w0=x w1=y (rel. conteudo) w2=delta
// (positivo = roda para cima). Callback roda(api,x,y,delta)
// em desc+80; sem callback, sintetiza setas cima/baixo
// (3 por clique) para o callback tecla: todos os apps .pia
// rolam, mesmo os antigos. Acumula p/ api.ler_roda.
pia_dispatch_roda:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    adrp    x0, pia_wheel_acc
    add     x0, x0, :lo12:pia_wheel_acc
    ldr     w1, [x0]
    add     w1, w1, w21
    str     w1, [x0]
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    cbz     w0, pdr_nada
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #80]
    cbz     x0, pdr_setas
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
    mov     w2, w19
    mov     w3, w20
    mov     w4, w21
    mov     x5, #0
    bl      pia_call_app2
    b       pdr_ret
pdr_setas:
    cmp     w21, #0
    b.gt    1f
    mov     w22, #257               // baixo
    neg     w21, w21
    b       2f
1:  mov     w22, #256               // cima
2:  mov     w0, #3
    mul     w21, w21, w0
    cmp     w21, #15
    b.le    3f
    mov     w21, #15
3:  cbz     w21, pdr_um
    sub     w21, w21, #1
    mov     w0, w22
    bl      pia_dispatch_tecla
    cmp     w0, #2
    b.eq    pdr_ret
    b       3b
pdr_um:
    mov     w0, #1
    b       pdr_ret
pdr_nada:
    mov     w0, #0
pdr_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_api_ler_roda: -> delta acumulado desde a ultima leitura
pia_api_ler_roda:
    adrp    x0, pia_wheel_acc
    add     x0, x0, :lo12:pia_wheel_acc
    ldr     w1, [x0]
    str     wzr, [x0]
    mov     w0, w1
    ret

// pia_dispatch_tecla: w0=tecla (ASCII, 27 Esc, 256..259
// setas) -> w0 do app (0/1/2)
pia_dispatch_tecla:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dt_nada
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #48]
    cbz     x0, pia_dt_nada
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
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
    adrp    x0, pia_content_w
    add     x0, x0, :lo12:pia_content_w
    str     w19, [x0]
    adrp    x0, pia_content_h
    add     x0, x0, :lo12:pia_content_h
    str     w20, [x0]
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dr_nada
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #56]
    cbz     x0, pia_dr_nada
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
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
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    cbz     w0, pia_dk_nada
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #72]
    cbz     x0, pia_dk_nada
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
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
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    cbz     w0, pia_df_sim
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    ldr     x0, [x0, #64]
    cbz     x0, pia_df_sim
    adrp    x1, pia_api_table
    add     x1, x1, :lo12:pia_api_table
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
    adrp    x1, pia_key_tail
    add     x1, x1, :lo12:pia_key_tail
    ldr     w2, [x1]
    add     w3, w2, #1
    and     w3, w3, #63
    adrp    x4, pia_key_head
    add     x4, x4, :lo12:pia_key_head
    ldr     w4, [x4]
    cmp     w3, w4
    b.eq    9f                      // fila cheia: descartar
    adrp    x4, pia_key_queue
    add     x4, x4, :lo12:pia_key_queue
    str     w0, [x4, x2, lsl #2]
    str     w3, [x1]
9:  ret

// pia_mouse_set: w0=x w1=y w2=botoes (absolutos do ecra)
pia_mouse_set:
    adrp    x3, pia_mouse_x
    add     x3, x3, :lo12:pia_mouse_x
    str     w0, [x3]
    adrp    x3, pia_mouse_y
    add     x3, x3, :lo12:pia_mouse_y
    str     w1, [x3]
    adrp    x3, pia_mouse_btn
    add     x3, x3, :lo12:pia_mouse_btn
    str     w2, [x3]
    ret

// pia_notification_take: x0=out w1=max -> w0=len copiado
// (gestor mostra o toast e limpa; 0 = nenhuma pendente)
pia_notification_take:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, pia_notification_pending
    add     x0, x0, :lo12:pia_notification_pending
    ldr     w0, [x0]
    cbz     w0, pia_nt_nada
    adrp    x0, pia_notification_text
    add     x0, x0, :lo12:pia_notification_text
    bl      pia_strlen
    cmp     w0, w20
    b.le    1f
    mov     w0, w20
    sub     w0, w0, #1
1:  mov     w20, w0
    mov     x0, x19
    adrp    x1, pia_notification_text
    add     x1, x1, :lo12:pia_notification_text
    uxtw    x2, w20
    bl      pia_memcpy
    strb    wzr, [x19, x20]
    adrp    x0, pia_notification_pending
    add     x0, x0, :lo12:pia_notification_pending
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
    adrp    x1, pia_exit_code
    add     x1, x1, :lo12:pia_exit_code
    str     w0, [x1]
    adrp    x1, pia_close_requested
    add     x1, x1, :lo12:pia_close_requested
    mov     w2, #1
    str     w2, [x1]
    adrp    x1, pia_in_callback
    add     x1, x1, :lo12:pia_in_callback
    ldr     w2, [x1]
    cbz     w2, 9f                  // fora de callback: so marca
    str     wzr, [x1]
    adrp    x1, pia_saved_sp
    add     x1, x1, :lo12:pia_saved_sp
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
    adrp    x0, pia_redraw_requested
    add     x0, x0, :lo12:pia_redraw_requested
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
    adrp    x2, pia_content_w
    add     x2, x2, :lo12:pia_content_w
    ldr     w2, [x2]
    cbnz    w2, 1f
    mov     w2, #1024
1:  adrp    x3, pia_content_h
    add     x3, x3, :lo12:pia_content_h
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
    movz    w5, #59626
    movk    w5, #220, lsl #16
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
    movz    w5, #35642
    movk    w5, #232, lsl #16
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
    movz    w5, #53956
    movk    w5, #216, lsl #16
    bl      fill_rounded_rect
    add     w0, w19, #1
    add     w1, w20, #1
    sub     w2, w21, #2
    sub     w3, w22, #2
    mov     w4, #11
    movz    w5, #65535
    movk    w5, #255, lsl #16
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
    adrp    x0, pia_key_head
    add     x0, x0, :lo12:pia_key_head
    ldr     w1, [x0]
    adrp    x2, pia_key_tail
    add     x2, x2, :lo12:pia_key_tail
    ldr     w2, [x2]
    cmp     w1, w2
    b.eq    pia_lt_serie
    adrp    x3, pia_key_queue
    add     x3, x3, :lo12:pia_key_queue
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
    movz    x19, #3392
    movk    x19, #3, lsl #16
1:  bl      uart_try_getc
    cmp     w0, #0
    b.ge    2f
    subs    x19, x19, #1
    b.ne    1b
    mov     w0, #27
    b       pia_lt_ret
2:  cmp     w0, #'['
    b.ne    pia_lt_esc
    movz    x19, #3392
    movk    x19, #3, lsl #16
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
    adrp    x1, pia_mouse_x
    add     x1, x1, :lo12:pia_mouse_x
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, pia_mouse_y
    add     x1, x1, :lo12:pia_mouse_y
    ldr     w1, [x1]
    str     w1, [x0, #4]
    adrp    x1, pia_mouse_btn
    add     x1, x1, :lo12:pia_mouse_btn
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
    movz    w1, #10000
    cmp     w0, w1
    b.le    1f
    movz    w0, #10000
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
    adrp    x1, net_ready
    add     x1, x1, :lo12:net_ready
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, net_link
    add     x1, x1, :lo12:net_link
    ldr     w1, [x1]
    str     w1, [x0, #4]
    adrp    x1, net_speed
    add     x1, x1, :lo12:net_speed
    ldr     w1, [x1]
    str     w1, [x0, #8]
    adrp    x1, net_dhcp_state
    add     x1, x1, :lo12:net_dhcp_state
    ldr     w1, [x1]
    str     w1, [x0, #12]
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    ldr     w1, [x1]
    str     w1, [x0, #16]
    adrp    x1, net_mask
    add     x1, x1, :lo12:net_mask
    ldr     w1, [x1]
    str     w1, [x0, #20]
    adrp    x1, net_gw
    add     x1, x1, :lo12:net_gw
    ldr     w1, [x1]
    str     w1, [x0, #24]
    adrp    x1, net_dns
    add     x1, x1, :lo12:net_dns
    ldr     w1, [x1]
    str     w1, [x0, #28]
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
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
    adrp    x1, tcp_state
    add     x1, x1, :lo12:tcp_state
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, tcp_eof
    add     x1, x1, :lo12:tcp_eof
    ldr     w1, [x1]
    str     w1, [x0, #4]
    adrp    x1, tcp_err
    add     x1, x1, :lo12:tcp_err
    ldr     w1, [x1]
    str     w1, [x0, #8]
    ldr     w0, [x0]
    ret

// api.bluetooth_estado(x0=out40) -> w0=presente
// out: presente,energia,hci_versao,hci_rev,lmp_versao,
// fabricante,endereco[6]+2,suporte(=0 esqueleto HCI:
// sondar/estado apenas, sem pareamento nem dados)
pia_api_bt_estado:
    adrp    x1, bt_present
    add     x1, x1, :lo12:bt_present
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, bt_power_ok
    add     x1, x1, :lo12:bt_power_ok
    ldr     w1, [x1]
    str     w1, [x0, #4]
    adrp    x1, bt_hci_ver
    add     x1, x1, :lo12:bt_hci_ver
    ldr     w1, [x1]
    str     w1, [x0, #8]
    adrp    x1, bt_hci_rev
    add     x1, x1, :lo12:bt_hci_rev
    ldr     w1, [x1]
    str     w1, [x0, #12]
    adrp    x1, bt_lmp_ver
    add     x1, x1, :lo12:bt_lmp_ver
    ldr     w1, [x1]
    str     w1, [x0, #16]
    adrp    x1, bt_manufacturer
    add     x1, x1, :lo12:bt_manufacturer
    ldr     w1, [x1]
    str     w1, [x0, #20]
    adrp    x1, bt_bdaddr
    add     x1, x1, :lo12:bt_bdaddr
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
    adrp    x0, pia_notification_text
    add     x0, x0, :lo12:pia_notification_text
    mov     x1, x19
    str     x2, [sp, #24]
    bl      pia_memcpy
    ldr     x2, [sp, #24]
    adrp    x0, pia_notification_text
    add     x0, x0, :lo12:pia_notification_text
    strb    wzr, [x0, x2]
    adrp    x0, pia_notification_pending
    add     x0, x0, :lo12:pia_notification_pending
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
// ou erro negativo. HTTP/1.0 simples sobre DNS+TCP do
// sistema; https:// usa tls_connect/tls_send/tls_recv/
// tls_close (tls.S) com o nome do servidor para SNI e
// verificacao do certificado. Certificado invalido e erro
// proprio (-29/-30/-31), nunca aceite em silencio nem
// refeito em http. Bloqueante ate timeout (1000..30000 ms;
// 0 = 10000; o handshake TLS conta dentro do prazo tanto
// quanto tls_connect o respeitar). Uma de cada vez.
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
    movz    w22, #10000
1:  cmp     w22, #1000
    b.ge    1f
    mov     w22, #1000
1:  movz    w0, #30000
    cmp     w22, w0
    b.le    1f
    movz    w22, #30000
1:  adrp    x0, pia_http_busy
    add     x0, x0, :lo12:pia_http_busy
    ldr     w0, [x0]
    cbnz    w0, pia_http_e25
    // esquema (sem distinguir maiusculas)
    adrp    x0, pia_http_tls
    add     x0, x0, :lo12:pia_http_tls
    str     wzr, [x0]
    mov     x0, x19
    adrp    x1, pia_str_https
    add     x1, x1, :lo12:pia_str_https
    mov     w2, #8
    bl      pia_prefixo_ci
    cbz     w0, pia_http_esquema_http
    adrp    x0, pia_http_tls
    add     x0, x0, :lo12:pia_http_tls
    mov     w1, #1
    str     w1, [x0]
    add     x23, x19, #8            // host[:porta][/caminho]
    mov     w25, #443               // porta padrao https
    b       pia_http_host_parse
pia_http_esquema_http:
    mov     x0, x19
    adrp    x1, pia_str_http
    add     x1, x1, :lo12:pia_str_http
    mov     w2, #7
    bl      pia_prefixo_ci
    cbz     w0, pia_http_e24
    add     x23, x19, #7
    mov     w25, #80                // porta padrao http
pia_http_host_parse:
    // host ate ':', '/', '?', '#' ou fim (sem usuario@,
    // sem IPv6 literal: recusados como URL invalida)
    adrp    x24, pia_http_host
    add     x24, x24, :lo12:pia_http_host
    mov     x0, #0
1:  ldrb    w1, [x23, x0]
    cbz     w1, 2f
    cmp     w1, #':'
    b.eq    2f
    cmp     w1, #'/'
    b.eq    2f
    cmp     w1, #'?'
    b.eq    2f
    cmp     w1, #'#'
    b.eq    2f
    cmp     w1, #'@'
    b.eq    pia_http_e24
    cmp     w1, #'['
    b.eq    pia_http_e24
    cmp     w1, #']'
    b.eq    pia_http_e24
    cmp     w1, #0x20
    b.le    pia_http_e24
    cmp     w1, #0x7f
    b.eq    pia_http_e24
    cmp     x0, #127
    b.ge    pia_http_e24
    strb    w1, [x24, x0]
    add     x0, x0, #1
    b       1b
2:  cbz     x0, pia_http_e24
    strb    wzr, [x24, x0]
    add     x23, x23, x0            // resto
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
    movz    w1, #65535
    cmp     w25, w1
    b.gt    pia_http_e24
pia_http_path:
    adrp    x24, pia_http_path_buf
    add     x24, x24, :lo12:pia_http_path_buf
    ldrb    w1, [x23]
    cbz     w1, 2f
    cmp     w1, #'#'
    b.eq    2f                      // so fragmento: caminho "/"
    cmp     w1, #'?'
    b.ne    4f
    mov     w1, #'/'
    strb    w1, [x24]
    add     x24, x24, #1            // "/?consulta"
    mov     x0, #0
    b       1f
4:  cmp     w1, #'/'
    b.ne    pia_http_e24
    mov     x0, #0
1:  ldrb    w1, [x23, x0]
    cbz     w1, 3f
    cmp     w1, #'#'
    b.eq    3f                      // fragmento nao e enviado
    cmp     w1, #0x20
    b.le    pia_http_e24
    cmp     x0, #510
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
    bl      bnet_close
    adrp    x0, pia_http_busy
    add     x0, x0, :lo12:pia_http_busy
    mov     w1, #1
    str     w1, [x0]
    bl      pia_api_tempo_ms
    add     x26, x0, w22, uxtw      // prazo
    // DNS
    adrp    x0, pia_http_host
    add     x0, x0, :lo12:pia_http_host
    adrp    x1, pia_ip4_buf
    add     x1, x1, :lo12:pia_ip4_buf
    bl      net_resolve
    cbnz    w0, pia_http_dns_err
    adrp    x0, pia_http_tls
    add     x0, x0, :lo12:pia_http_tls
    ldr     w0, [x0]
    cbnz    w0, pia_http_tls_connect
    // TCP ligar (http)
    adrp    x0, pia_ip4_buf
    add     x0, x0, :lo12:pia_ip4_buf
    mov     w1, w25
    bl      tcp_connect
    cmp     w0, #1
    b.eq    pia_http_e25b
    cmp     w0, #2
    b.eq    pia_http_e22b
    cbnz    w0, pia_http_e24b
pia_http_wait_conn:
    bl      net_poll
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    pia_http_send
    adrp    x0, tcp_err
    add     x0, x0, :lo12:tcp_err
    ldr     w0, [x0]
    cbnz    w0, pia_http_e27
    bl      pia_api_tempo_ms
    cmp     x0, x26
    b.lt    pia_http_wait_conn
    b       pia_http_e23
pia_http_tls_connect:
    // tls_connect(ip, porta, nome, len): TCP + handshake +
    // verificacao do certificado contra o nome do servidor.
    // Repor ALPN http/1.1 (o e-mail limpa-o com tls_set_alpn
    // ("",0) e a oferta e global).
    adrp    x0, pia_str_http11
    add     x0, x0, :lo12:pia_str_http11
    mov     x1, #8
    bl      tls_set_alpn
    adrp    x0, pia_http_host
    add     x0, x0, :lo12:pia_http_host
    bl      pia_strlen
    mov     x3, x0
    adrp    x0, pia_ip4_buf
    add     x0, x0, :lo12:pia_ip4_buf
    mov     w1, w25
    adrp    x2, pia_http_host
    add     x2, x2, :lo12:pia_http_host
    bl      tls_connect
    cbz     w0, pia_http_send
    str     w0, [sp, #80]
    bl      tls_last_error
    cbnz    w0, 1f
    ldr     w0, [sp, #80]
1:  bl      pia_tls_map_error
    b       pia_http_done
pia_http_send:
    adrp    x24, pia_http_req
    add     x24, x24, :lo12:pia_http_req
    mov     x0, x24
    adrp    x1, pia_http_get1
    add     x1, x1, :lo12:pia_http_get1
    bl      pia_append
    adrp    x1, pia_http_path_buf
    add     x1, x1, :lo12:pia_http_path_buf
    bl      pia_append
    adrp    x1, pia_http_get2
    add     x1, x1, :lo12:pia_http_get2
    bl      pia_append
    adrp    x1, pia_http_host
    add     x1, x1, :lo12:pia_http_host
    bl      pia_append
    adrp    x1, pia_http_tls
    add     x1, x1, :lo12:pia_http_tls
    ldr     w1, [x1]
    cbz     w1, pia_http_host_http
    cmp     w25, #443
    b.eq    pia_http_host_done
    b       pia_http_host_porta
pia_http_host_http:
    cmp     w25, #80
    b.eq    pia_http_host_done
pia_http_host_porta:
    adrp    x1, pia_str_colon
    add     x1, x1, :lo12:pia_str_colon
    bl      pia_append
    mov     w1, w25
    bl      pia_append_u32
pia_http_host_done:
    adrp    x1, pia_http_get3
    add     x1, x1, :lo12:pia_http_get3
    bl      pia_append
    sub     x23, x0, x24            // total pedido
    mov     x25, #0                 // enviado
pia_http_send_loop:
    cmp     x25, x23
    b.ge    pia_http_recv_init
    add     x0, x24, x25
    sub     w1, w23, w25
    adrp    x2, pia_http_tls
    add     x2, x2, :lo12:pia_http_tls
    ldr     w2, [x2]
    cbz     w2, pia_http_send_tcp
    bl      tls_send
    b       pia_http_send_done
pia_http_send_tcp:
    bl      tcp_send
pia_http_send_done:
    cmp     w0, #0
    b.gt    2f
    b.lt    pia_http_tls_io_err
    b       1f
2:  add     x25, x25, w0, uxtw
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
    adrp    x2, pia_http_tls
    add     x2, x2, :lo12:pia_http_tls
    ldr     w2, [x2]
    cbz     w2, pia_http_recv_tcp
    bl      tls_recv                // 0 nenhum, -1 fechado/erro
    cmp     w0, #0
    b.gt    3f
    b.eq    pia_http_recv_wait
    bl      tls_last_error
    cbz     w0, pia_http_parse      // fecho limpo (close_notify)
    b       pia_http_tls_io_err     // truncado/erro: nao aceitar
pia_http_recv_tcp:
    bl      tcp_recv
    cmp     w0, #0
    b.le    1f
3:  add     w23, w23, w0
    b       pia_http_recv_loop
pia_http_recv_wait:
    bl      pia_api_tempo_ms
    cmp     x0, x26
    b.lt    pia_http_recv_loop
    cbz     w23, pia_http_e23
    b       pia_http_parse
1:  adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof
    ldr     w0, [x0]
    cbnz    w0, pia_http_parse
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, pia_http_parse
    bl      pia_api_tempo_ms
    cmp     x0, x26
    b.lt    pia_http_recv_loop
    cbz     w23, pia_http_e23
pia_http_parse:
    bl      pia_http_close_conn
    cmp     w23, #12
    b.lt    pia_http_e28
    mov     x0, x20
    adrp    x1, pia_str_http_slash
    add     x1, x1, :lo12:pia_str_http_slash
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
pia_http_tls_io_err:
    bl      pia_http_close_conn
    mov     w0, #-32
    b       pia_http_done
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
    bl      pia_http_abort_conn
    mov     w0, #-27
    b       pia_http_done
pia_http_e23:
    bl      pia_http_abort_conn
    mov     w0, #-23
    b       pia_http_done
pia_http_e28:
    mov     w0, #-28
pia_http_done:
    str     w0, [sp, #72]
    adrp    x0, pia_http_busy
    add     x0, x0, :lo12:pia_http_busy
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

// pia_prefixo_ci: como pia_prefixo, sem distinguir caixa
pia_prefixo_ci:
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, #'A'
    b.lt    3f
    cmp     w4, #'Z'
    b.gt    3f
    add     w4, w4, #32
3:  cmp     w5, #'A'
    b.lt    4f
    cmp     w5, #'Z'
    b.gt    4f
    add     w5, w5, #32
4:  cmp     w4, w5
    b.ne    9f
    add     w3, w3, #1
    b       1b
2:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// pia_tls_map_error: w0=codigo tls -> erro .pia
// Certificado tem codigos proprios e claros; nunca vira
// sucesso nem http. Ver tabela no cabecalho do arquivo.
pia_tls_map_error:
    stp     x19, x30, [sp, #-16]!
    cmp     w0, #-8
    b.eq    pia_tls_map_cert
    cmp     w0, #-9
    b.eq    3f                        // CertificateVerify
    cmp     w0, #-5
    b.eq    8f                        // sem relogio/NTP
    cmp     w0, #-2
    b.eq    4f                        // TCP
    cmp     w0, #-3
    b.eq    6f                        // prazo
    cmp     w0, #-15
    b.eq    9f                        // hostname invalido
    mov     w0, #-32
    b       pia_tls_map_ret
pia_tls_map_cert:
    bl      tls_last_x509_error
    cmp     w0, #-3
    b.eq    1f                        // expirado
    cmp     w0, #-4
    b.eq    1f                        // ainda nao valido
    cmp     w0, #-5
    b.eq    2f                        // nome nao casa
3:  mov     w0, #-31
    b       pia_tls_map_ret
1:  mov     w0, #-29
    b       pia_tls_map_ret
2:  mov     w0, #-30
    b       pia_tls_map_ret
4:  mov     w0, #-27
    b       pia_tls_map_ret
6:  mov     w0, #-23
    b       pia_tls_map_ret
8:  mov     w0, #-33
    b       pia_tls_map_ret
9:  mov     w0, #-24
pia_tls_map_ret:
    ldp     x19, x30, [sp], #16
    ret

// pia_http_close_conn / pia_http_abort_conn: fecha pela
// camada certa (TLS fecha tambem o TCP por baixo)
pia_http_close_conn:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, pia_http_tls
    add     x0, x0, :lo12:pia_http_tls
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      tls_close
    b       2f
1:  bl      tcp_close
2:  ldp     x29, x30, [sp], #16
    ret
pia_http_abort_conn:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, pia_http_tls
    add     x0, x0, :lo12:pia_http_tls
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      tls_close
    b       2f
1:  bl      tcp_abort
2:  ldp     x29, x30, [sp], #16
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
    cmp     w0, #-13
    b.eq    pia_et_13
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
    cmp     w0, #-29
    b.eq    pia_et_29
    cmp     w0, #-30
    b.eq    pia_et_30
    cmp     w0, #-31
    b.eq    pia_et_31
    cmp     w0, #-32
    b.eq    pia_et_32
    cmp     w0, #-33
    b.eq    pia_et_33
    adrp    x0, pia_et_ok
    add     x0, x0, :lo12:pia_et_ok
    ret
pia_et_1:
    adrp    x0, pia_et_s1
    add     x0, x0, :lo12:pia_et_s1
    ret
pia_et_2:
    adrp    x0, pia_et_s2
    add     x0, x0, :lo12:pia_et_s2
    ret
pia_et_3:
    adrp    x0, pia_et_s3
    add     x0, x0, :lo12:pia_et_s3
    ret
pia_et_4:
    adrp    x0, pia_et_s4
    add     x0, x0, :lo12:pia_et_s4
    ret
pia_et_5:
    adrp    x0, pia_et_s5
    add     x0, x0, :lo12:pia_et_s5
    ret
pia_et_6:
    adrp    x0, pia_et_s6
    add     x0, x0, :lo12:pia_et_s6
    ret
pia_et_7:
    adrp    x0, pia_et_s7
    add     x0, x0, :lo12:pia_et_s7
    ret
pia_et_8:
    adrp    x0, pia_et_s8
    add     x0, x0, :lo12:pia_et_s8
    ret
pia_et_9:
    adrp    x0, pia_et_s9
    add     x0, x0, :lo12:pia_et_s9
    ret
pia_et_11:
    adrp    x0, pia_et_s11
    add     x0, x0, :lo12:pia_et_s11
    ret
pia_et_12:
    adrp    x0, pia_et_s12
    add     x0, x0, :lo12:pia_et_s12
    ret
pia_et_13:
    adrp    x0, pia_et_s13
    add     x0, x0, :lo12:pia_et_s13
    ret
pia_et_20:
    adrp    x0, pia_et_s20
    add     x0, x0, :lo12:pia_et_s20
    ret
pia_et_21:
    adrp    x0, pia_et_s21
    add     x0, x0, :lo12:pia_et_s21
    ret
pia_et_22:
    adrp    x0, pia_et_s22
    add     x0, x0, :lo12:pia_et_s22
    ret
pia_et_23:
    adrp    x0, pia_et_s23
    add     x0, x0, :lo12:pia_et_s23
    ret
pia_et_24:
    adrp    x0, pia_et_s24
    add     x0, x0, :lo12:pia_et_s24
    ret
pia_et_25:
    adrp    x0, pia_et_s25
    add     x0, x0, :lo12:pia_et_s25
    ret
pia_et_26:
    adrp    x0, pia_et_s26
    add     x0, x0, :lo12:pia_et_s26
    ret
pia_et_27:
    adrp    x0, pia_et_s27
    add     x0, x0, :lo12:pia_et_s27
    ret
pia_et_28:
    adrp    x0, pia_et_s28
    add     x0, x0, :lo12:pia_et_s28
    ret
pia_et_29:
    adrp    x0, pia_et_s29
    add     x0, x0, :lo12:pia_et_s29
    ret
pia_et_30:
    adrp    x0, pia_et_s30
    add     x0, x0, :lo12:pia_et_s30
    ret
pia_et_31:
    adrp    x0, pia_et_s31
    add     x0, x0, :lo12:pia_et_s31
    ret
pia_et_32:
    adrp    x0, pia_et_s32
    add     x0, x0, :lo12:pia_et_s32
    ret
pia_et_33:
    adrp    x0, pia_et_s33
    add     x0, x0, :lo12:pia_et_s33
    ret

// ---------- tabela API (passada ao app em x0) ----------
// Cabecalho: api_versao@0 tamanho@4 tela_w@8 tela_h@12,
// ponteiros de 8B a partir de 16 (ordem em docs/PIA.md).
.section .data,"aw",@progbits
.align 3
pia_api_table:
    .word PIA_API_VERSION
    .word 448                       // tamanho da tabela
    .word 1024                      // tela_w
    .word 768                       // tela_h
    .quad pia_api_sair              // 16
    .quad pia_api_redesenho         // 24
    .quad pia_api_retangulo         // 32 retangulo
    .quad pia_api_pixel             // 40
    .quad pia_api_texto             // 48 texto
    .quad pia_api_limpar            // 56
    .quad pia_api_botao_w           // 64 widget_botao
    .quad pia_api_alternador        // 72 widget_alternador
    .quad pia_api_deslizante        // 80 widget_deslizante
    .quad pia_api_progresso         // 88 widget_progresso
    .quad pia_api_painel            // 96 widget_painel
    .quad pia_api_largura_texto     // 104 largura_texto
    .quad pia_api_ler_tecla         // 112
    .quad pia_api_ler_rato_w        // 120
    .quad pia_api_arquivo_ler       // 128 arquivo_ler
    .quad pia_api_arquivo_gravar    // 136 arquivo_gravar
    .quad pia_api_arquivo_apagar    // 144 arquivo_apagar
    .quad pia_api_pasta_criar       // 152 pasta_criar
    .quad pia_api_listar_pasta      // 160 listar_pasta
    .quad pia_api_arquivo_info      // 168 arquivo_info
    .quad sound_beep                // 176 som_tom
    .quad sound_click               // 184 som_clique
    .quad sound_set_volume          // 192
    .quad sound_get_volume          // 200
    .quad sound_voice_on            // 208 som_nota_ligar
    .quad sound_voice_off           // 216 som_nota_desligar
    .quad pia_api_som_amostras      // 224 som_amostras
    .quad sound_audio_stop          // 232 som_parar
    .quad pia_api_tempo_ms          // 240
    .quad pia_api_dormir_ms         // 248
    .quad pia_api_relogio_w         // 256
    .quad pia_api_rede_estado_w     // 264
    .quad pia_api_rede_resolver     // 272 rede_resolver
    .quad pia_api_tcp_conectar      // 280 rede_tcp_conectar
    .quad pia_api_tcp_enviar        // 288 rede_tcp_enviar
    .quad pia_api_tcp_receber       // 296 rede_tcp_receber
    .quad pia_api_tcp_estado_w      // 304
    .quad tcp_close                 // 312 rede_tcp_fechar
    .quad pia_api_http_get_w        // 320 rede_http_get
    .quad pia_api_bt_estado_w       // 328 bluetooth_estado
    .quad bt_probe                  // 336 bluetooth_sondar
    .quad pia_api_bt_procurar_w     // 344 bluetooth_procurar
    .quad pia_api_notificacao_w     // 352 notificacao
    .quad pia_api_janela_origem     // 360 janela_origem (v0.8)
    .quad pia_api_relogio_ajustar   // 368 relogio_ajustar (v0.8)
    .quad pia_api_data_obter        // 376 data_obter (v0.8)
    .quad pia_api_data_definir_base // 384 data_definir_base (v0.8)
    .quad pia_api_menu_contextual   // 392 menu_contextual (v0.8)
    .quad pia_api_copiar_texto      // 400 copiar_texto (v0.8)
    .quad pia_api_colar_texto       // 408 colar_texto (v0.8)
    .quad pia_api_barra_menus       // 416 barra_menus (v0.8)
    .quad pia_api_idioma            // 424 idioma (v0.8)
    .quad pia_api_hora12            // 432 hora12 (v0.8)
    .quad pia_api_ler_roda          // 440 ler_roda (v0.8)

.section .rodata,"a",@progbits
pia_str_dir:       .asciz "/Sistema/Aplicativos"
pia_str_dir_slash: .asciz "/Sistema/Aplicativos/"
pia_str_apps_suffix: .asciz "/Aplicativos/"
pia_str_sistema:   .asciz "/Sistema"
pia_str_config:    .asciz "/Sistema/Configura\303\247\303\265es"
pia_str_fontes:    .asciz "/Sistema/Fontes"
pia_str_dados:     .asciz "/Sistema/Dados"
pia_str_recuperacao: .asciz "/Sistema/Recupera\303\247\303\243o"
pia_str_recuperacao_slash: .asciz "/Sistema/Recupera\303\247\303\243o/"
pia_str_lixeira:   .asciz "/Sistema/Lixeira"
pia_str_sons:      .asciz "/Sistema/Sons"
pia_str_usuario:   .asciz "/Usu\303\241rio"
pia_str_marcador:  .asciz "/Sistema/Configura\303\247\303\265es/registro.txt"
pia_str_marcador_txt: .asciz "PiOS-ASM v0.13: aplicativos de fabrica instalados\n"
pia_str_settings_cfg: .asciz "/settings.cfg"
pia_str_settings_cfg2: .asciz "settings.cfg"
pia_str_settings_novo: .asciz "/Sistema/Configura\303\247\303\265es/settings.cfg"
pia_str_dock_cfg:  .asciz "/dock.cfg"
pia_str_dock_cfg2: .asciz "dock.cfg"
pia_str_dock_novo: .asciz "/Sistema/Configura\303\247\303\265es/dock.cfg"
pia_str_apps_legado: .asciz "/Aplicativos"
pia_str_recup_legado: .asciz "/Sistema/Recuperacao"
pia_str_marcador_legado: .asciz "/Sistema/instalado-v08.txt"
pia_str_lixo_legado: .asciz "/.lixo"
mig_str_dados_old: .asciz "/Sistema/Sistema/Aplicativos/Dados"
mig_str_recup_old: .asciz "/Sistema/Sistema/Aplicativos/Recupera\303\247\303\243o"
mig_str_docs_old: .asciz "/Documentos"
mig_str_docs_new: .asciz "/Usu\303\241rio/Documentos"
mig_str_img_old: .asciz "/Imagens"
mig_str_img_new: .asciz "/Usu\303\241rio/Imagens"
mig_str_mus_old: .asciz "/M\303\272sicas"
mig_str_mus_new: .asciz "/Usu\303\241rio/M\303\272sicas"
mig_str_vid_old: .asciz "/V\303\255deos"
mig_str_vid_new: .asciz "/Usu\303\241rio/V\303\255deos"
mig_str_down_old: .asciz "/Downloads"
mig_str_down_new: .asciz "/Usu\303\241rio/Downloads"
mig_str_leia_old: .asciz "/leia-me.txt"
mig_str_leia_new: .asciz "/Usu\303\241rio/Documentos/leia-me.txt"
mig_str_nota_old: .asciz "/nota.txt"
mig_str_nota_new: .asciz "/Usu\303\241rio/Documentos/nota.txt"
mig_str_ola_old: .asciz "/ola.txt"
mig_str_ola_new: .asciz "/Usu\303\241rio/Documentos/ola.txt"
.align 3
mig_dirs:
    .quad pia_str_sistema, pia_str_config, pia_str_fontes
    .quad pia_str_dir, pia_str_dados, pia_str_recuperacao
    .quad pia_str_lixeira, pia_str_sons, pia_str_usuario
    .quad mig_str_docs_new, mig_str_img_new, mig_str_mus_new
    .quad mig_str_vid_new, mig_str_down_new, 0
mig_user_dirs:
    .quad mig_str_docs_old, mig_str_docs_new
    .quad mig_str_img_old, mig_str_img_new
    .quad mig_str_mus_old, mig_str_mus_new
    .quad mig_str_vid_old, mig_str_vid_new
    .quad mig_str_down_old, mig_str_down_new, 0
mig_root_files:
    .quad mig_str_leia_old, mig_str_leia_new
    .quad mig_str_nota_old, mig_str_nota_new
    .quad mig_str_ola_old, mig_str_ola_new, 0
pia_reg_origem:    .asciz "\norigem=fabrica"
pia_reg_id:        .asciz "\nid_sistema="
pia_reg_tipo_pia:  .asciz "\ntipo=pia"
pia_reg_tipo_interno: .asciz "\ntipo=interno"
pia_reg_protegido: .asciz "\nprotegido="
pia_str_ext_pia:   .asciz ".pia"
pia_str_ext_reg:   .asciz ".reg"
pia_str_http:      .asciz "http://"
pia_str_https:     .asciz "https://"
pia_str_http11:    .asciz "http/1.1"
pia_str_http_slash: .asciz "HTTP/"
pia_str_colon:     .asciz ":"
pia_http_get1:     .asciz "GET "
pia_http_get2:     .asciz " HTTP/1.0\r\nHost: "
pia_http_get3:     .asciz "\r\nUser-Agent: PiOS-ASM/0.13\r\nAccept: */*\r\nConnection: close\r\n\r\n"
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
pia_et_s11:  .asciz "Limite de aplicativos .pia abertos (4) ou j\341 aberto"
pia_et_s13:  .asciz "Aplicativo protegido do sistema (n\343o desinstala)"
pia_et_s12:  .asciz "O aplicativo recusou abrir"
pia_et_s20:  .asciz "Ainda n\343o suportado"
pia_et_s21:  .asciz "Conex\343o segura indispon\355vel"
pia_et_s22:  .asciz "Sem rede (verifique o cabo/DHCP)"
pia_et_s23:  .asciz "Tempo esgotado"
pia_et_s24:  .asciz "Pedido inv\341lido"
pia_et_s25:  .asciz "Rede ocupada"
pia_et_s26:  .asciz "Falha ao resolver o nome (DNS)"
pia_et_s27:  .asciz "Liga\347\343o recusada"
pia_et_s28:  .asciz "Resposta HTTP inv\341lida ou n\343o-200"
pia_et_s29:  .asciz "Certificado expirado ou ainda n\343o v\341lido (verifique a data e a hora)"
pia_et_s30:  .asciz "O certificado n\343o corresponde a este servidor"
pia_et_s31:  .asciz "Certificado n\343o confi\341vel"
pia_et_s32:  .asciz "Falha na conex\343o segura"
pia_et_s33:  .asciz "Data/hora por acertar: sem isso n\343o d\341 para verificar o certificado"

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
pia_wheel_acc:        .word 0
pia_key_head:         .word 0
pia_key_tail:         .word 0
pia_notification_pending: .word 0
pia_http_busy:        .word 0
pia_http_tls:         .word 0
.align 3
pia_saved_sp:         .quad 0
pia_current_info:     .space PIA_INFO_SIZE
pia_current_desc:     .space PIA_DESC_SIZE
pia_info_tmp:         .space PIA_INFO_SIZE
pia_stat_buf:         .space 288
pia_marker_buf:       .space 64
pia_hdr_buf:          .space PIA_HDR_SIZE
pia_path_buf:         .space 1024
mig_buf_old:    .space 1024
mig_buf_new:    .space 1024
mig_dirents:    .space 64*288
pia_path2_buf:        .space 320
pia_sys_path_buf:     .space 1024
pia_own_dir_buf:      .space 256
pia_own_prefix_buf:   .space 256
pia_scan_prefix:      .quad 0
pia_scan_pass:        .word 0
pia_name_buf:         .space 64
pia_reg_buf:          .space 640
pia_dirents:          .space 128*288
pia_list_buf:         .space PIA_LIST_MAX*PIA_LIST_ENT
pia_current_slot:     .word 0
pia_callback_slot:    .word 0
pia_content_x:        .word 0
pia_content_y:        .word 0
.align 3
pia_instances:        .space PIA_MAX_INST*PIA_INST_SIZE
pia_key_queue:        .space 64*4
pia_notification_text: .space 128
pia_http_host:        .space 128
pia_http_path_buf:    .space 512
pia_http_req:         .space 1024
pia_ip4_buf:          .space 4
.align 4
pia_buf:              .space PIA_MAX_TOTAL
.section .text,"ax",@progbits

// ============================================================
// v0.8: varias instancias .pia + aplicativos de fabrica +
// protecao por validacao (sem MMU; ver docs/PIA.md).
//
// Instancias: ate PIA_MAX_INST apps .pia abertos ao mesmo
// tempo, cada um na sua area de 4 MiB
// (PIA_BASE + slot*4MiB), janela independente no gestor.
// pia_current_* continua a ser o espelho da instancia
// selecionada (pia_select_slot), para compatibilidade.
// O slot 0 fica no endereco fixo 0x10000000 (v0.13; era
// 0x08000000 ate o BSS passar de 128 MiB): apps ligados
// para esse endereco (C/Rust sem PIC) so devem
// abrir ai; apps PIC (assembly de fabrica) abrem em
// qualquer slot. Uma instancia por nome: abrir o mesmo
// app outra vez foca a janela existente (-11).
// ============================================================

// pia_inst_ptr: w0=slot -> x0=instancia ou 0
pia_inst_ptr:
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #PIA_MAX_INST
    b.ge    9f
    adrp    x1, pia_instances
    add     x1, x1, :lo12:pia_instances
    mov     w2, #PIA_INST_SIZE
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    ret
9:  mov     x0, #0
    ret

// pia_sync_to_inst: espelho atual -> instancia selecionada
pia_sync_to_inst:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, pia_current_slot
    add     x0, x0, :lo12:pia_current_slot
    ldr     w0, [x0]
    bl      pia_inst_ptr
    cbz     x0, 9f
    mov     x19, x0
    adrp    x0, pia_running
    add     x0, x0, :lo12:pia_running
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_RUNNING]
    adrp    x0, pia_content_w
    add     x0, x0, :lo12:pia_content_w
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_CW]
    adrp    x0, pia_content_h
    add     x0, x0, :lo12:pia_content_h
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_CH]
    adrp    x0, pia_content_x
    add     x0, x0, :lo12:pia_content_x
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_CX]
    adrp    x0, pia_content_y
    add     x0, x0, :lo12:pia_content_y
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_CY]
    adrp    x0, pia_close_requested
    add     x0, x0, :lo12:pia_close_requested
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_CLOSE]
    adrp    x0, pia_redraw_requested
    add     x0, x0, :lo12:pia_redraw_requested
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_REDRAW]
    adrp    x0, pia_exit_code
    add     x0, x0, :lo12:pia_exit_code
    ldr     w0, [x0]
    str     w0, [x19, #PIA_INST_EXIT]
    add     x0, x19, #PIA_INST_INFO
    adrp    x1, pia_current_info
    add     x1, x1, :lo12:pia_current_info
    mov     x2, #PIA_INFO_SIZE
    bl      pia_memcpy
    add     x0, x19, #PIA_INST_DESC
    adrp    x1, pia_current_desc
    add     x1, x1, :lo12:pia_current_desc
    mov     x2, #PIA_DESC_SIZE
    bl      pia_memcpy
9:  ldp     x19, x30, [sp], #16
    ret

// pia_sync_from_inst: instancia selecionada -> espelho
pia_sync_from_inst:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, pia_current_slot
    add     x0, x0, :lo12:pia_current_slot
    ldr     w0, [x0]
    bl      pia_inst_ptr
    cbz     x0, 9f
    mov     x19, x0
    ldr     w0, [x19, #PIA_INST_RUNNING]
    adrp    x1, pia_running
    add     x1, x1, :lo12:pia_running
    str     w0, [x1]
    ldr     w0, [x19, #PIA_INST_CW]
    adrp    x1, pia_content_w
    add     x1, x1, :lo12:pia_content_w
    str     w0, [x1]
    ldr     w0, [x19, #PIA_INST_CH]
    adrp    x1, pia_content_h
    add     x1, x1, :lo12:pia_content_h
    str     w0, [x1]
    ldr     w0, [x19, #PIA_INST_CX]
    adrp    x1, pia_content_x
    add     x1, x1, :lo12:pia_content_x
    str     w0, [x1]
    ldr     w0, [x19, #PIA_INST_CY]
    adrp    x1, pia_content_y
    add     x1, x1, :lo12:pia_content_y
    str     w0, [x1]
    ldr     w0, [x19, #PIA_INST_CLOSE]
    adrp    x1, pia_close_requested
    add     x1, x1, :lo12:pia_close_requested
    str     w0, [x1]
    ldr     w0, [x19, #PIA_INST_REDRAW]
    adrp    x1, pia_redraw_requested
    add     x1, x1, :lo12:pia_redraw_requested
    str     w0, [x1]
    ldr     w0, [x19, #PIA_INST_EXIT]
    adrp    x1, pia_exit_code
    add     x1, x1, :lo12:pia_exit_code
    str     w0, [x1]
    adrp    x0, pia_current_info
    add     x0, x0, :lo12:pia_current_info
    add     x1, x19, #PIA_INST_INFO
    mov     x2, #PIA_INFO_SIZE
    bl      pia_memcpy
    adrp    x0, pia_current_desc
    add     x0, x0, :lo12:pia_current_desc
    add     x1, x19, #PIA_INST_DESC
    mov     x2, #PIA_DESC_SIZE
    bl      pia_memcpy
9:  ldp     x19, x30, [sp], #16
    ret

// pia_select_slot: w0=slot -> w0=0/-9. Troca o espelho.
pia_select_slot:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      pia_inst_ptr
    cbz     x0, 9f
    adrp    x0, pia_current_slot
    add     x0, x0, :lo12:pia_current_slot
    ldr     w0, [x0]
    cmp     w0, w19
    b.eq    8f
    bl      pia_sync_to_inst
    adrp    x0, pia_current_slot
    add     x0, x0, :lo12:pia_current_slot
    str     w19, [x0]
    bl      pia_sync_from_inst
8:  mov     w0, #0
    b       7f
9:  mov     w0, #-9
7:  ldp     x19, x30, [sp], #16
    ret

pia_current_slot_get:
    adrp    x0, pia_current_slot
    add     x0, x0, :lo12:pia_current_slot
    ldr     w0, [x0]
    ret

// pia_running_count: -> w0=instancias abertas
pia_running_count:
    mov     w0, #0
    mov     w1, #0
    adrp    x2, pia_instances
    add     x2, x2, :lo12:pia_instances
1:  cmp     w1, #PIA_MAX_INST
    b.ge    9f
    mov     w3, #PIA_INST_SIZE
    mul     w3, w1, w3
    ldr     w4, [x2, w3, uxtw]
    cbz     w4, 2f
    add     w0, w0, #1
2:  add     w1, w1, #1
    b       1b
9:  ret

// pia_free_slot: -> w0=slot livre ou -1
pia_free_slot:
    mov     w1, #0
    adrp    x2, pia_instances
    add     x2, x2, :lo12:pia_instances
1:  cmp     w1, #PIA_MAX_INST
    b.ge    9f
    mov     w3, #PIA_INST_SIZE
    mul     w3, w1, w3
    ldr     w4, [x2, w3, uxtw]
    cbz     w4, 8f
    add     w1, w1, #1
    b       1b
8:  mov     w0, w1
    ret
9:  mov     w0, #-1
    ret

// pia_find_running: x0=nome -> w0=slot ou -1
pia_find_running:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #PIA_MAX_INST
    b.ge    9f
    mov     w0, w20
    bl      pia_inst_ptr
    mov     x21, x0
    ldr     w0, [x21, #PIA_INST_RUNNING]
    cbz     w0, 2f
    add     x0, x21, #PIA_INST_INFO   // nome da instancia
    mov     x1, x19
    bl      strcmp
    cbz     w0, 8f
2:  add     w20, w20, #1
    b       1b
8:  mov     w0, w20
    b       7f
9:  mov     w0, #-1
7:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_slot_for_window: w0=id da janela -> w0=slot ou -1
pia_slot_for_window:
    mov     w1, #0
    adrp    x2, pia_instances
    add     x2, x2, :lo12:pia_instances
1:  cmp     w1, #PIA_MAX_INST
    b.ge    9f
    mov     w3, #PIA_INST_SIZE
    mul     w3, w1, w3
    add     x4, x2, w3, uxtw
    ldr     w5, [x4, #PIA_INST_RUNNING]
    cbz     w5, 2f
    ldr     w5, [x4, #PIA_INST_WIN]
    cmp     w5, w0
    b.eq    8f
2:  add     w1, w1, #1
    b       1b
8:  mov     w0, w1
    ret
9:  mov     w0, #-1
    ret

// pia_set_window_id: w0=slot w1=id da janela
pia_set_window_id:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w1
    bl      pia_inst_ptr
    cbz     x0, 9f
    str     w19, [x0, #PIA_INST_WIN]
9:  ldp     x19, x30, [sp], #16
    ret

// pia_slot_window_id: w0=slot -> w0=id ou -1
pia_slot_window_id:
    stp     x29, x30, [sp, #-16]!
    bl      pia_inst_ptr
    cbz     x0, 9f
    ldr     w1, [x0, #PIA_INST_RUNNING]
    cbz     w1, 9f
    ldr     w0, [x0, #PIA_INST_WIN]
    b       8f
9:  mov     w0, #-1
8:  ldp     x29, x30, [sp], #16
    ret

// pia_slot_name: w0=slot -> x0=nome ou 0
pia_slot_name:
    stp     x29, x30, [sp, #-16]!
    bl      pia_inst_ptr
    cbz     x0, 9f
    ldr     w1, [x0, #PIA_INST_RUNNING]
    cbz     w1, 9f
    add     x0, x0, #PIA_INST_INFO
    b       8f
9:  mov     x0, #0
8:  ldp     x29, x30, [sp], #16
    ret

// pia_slot_wants_tick: w0=slot -> w0=1 se desc.flags bit0
pia_slot_wants_tick:
    stp     x29, x30, [sp, #-16]!
    bl      pia_inst_ptr
    cbz     x0, 9f
    ldr     w1, [x0, #PIA_INST_RUNNING]
    cbz     w1, 9f
    ldr     w0, [x0, #(PIA_INST_DESC+20)]
    and     w0, w0, #1
    b       8f
9:  mov     w0, #0
8:  ldp     x29, x30, [sp], #16
    ret

// pia_slot_base: w0=slot -> x0=base da area
pia_slot_base:
    movz    x1, #(PIA_BASE & 0xFFFF)
    movk    x1, #((PIA_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((PIA_BASE >> 32) & 0xFFFF), lsl #32
    mov     w2, #PIA_AREA_SIZE
    mul     w0, w0, w2
    add     x0, x1, w0, uxtw
    ret

// ============================================================
// Aplicativos de fabrica (v0.8): catalogo de 18 pacotes .pia
// embutidos no kernel (factory-apps/pacotes/, gerados de
// fontes assembly por factory-apps/build_factory_apps.py),
// pre-instalados em /Sistema/Aplicativos, com copia de recuperacao
// em /Sistema/Recuperacao. Desinstalar apaga o pacote de
// /Aplicativos (some da gaveta/dock); restaurar volta a
// instala-lo do catalogo. Protegidos (Configuracoes,
// Gerenciador de arquivos, Lixeira) nao desinstalam: sem
// eles nao havia como restaurar os outros nem instalar
// pacotes. Tipo "pia" = codigo .pia real; tipo "interno" =
// pacote real cuja abertura usa um modulo interno do
// sistema (ainda nao migrado; lista em docs/PIA.md).
// ============================================================

// pia_factory_entry: w0=id 0..18 -> x0=entrada ou 0
// Entrada (40B): nome@0 blob@8 tamanho@16 id@20 flags@24
// flags: 1=protegido 2=interno 4=codigo .pia real
pia_factory_entry:
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #PIA_FACTORY_COUNT
    b.ge    9f
    adrp    x1, pia_factory_catalog
    add     x1, x1, :lo12:pia_factory_catalog
    mov     w2, #40
    mul     w2, w0, w2
    add     x0, x1, w2, uxtw
    ret
9:  mov     x0, #0
    ret

// pia_factory_find: x0=nome -> w0=id ou -1
pia_factory_find:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #PIA_FACTORY_COUNT
    b.ge    9f
    mov     w0, w20
    bl      pia_factory_entry
    mov     x21, x0
    ldr     x0, [x21]
    mov     x1, x19
    bl      strcmp
    cbz     w0, 8f
    add     w20, w20, #1
    b       1b
8:  mov     w0, w20
    b       7f
9:  mov     w0, #-1
7:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_factory_match_info: x0=info128 -> w0=id se o pacote
// e exatamente o de fabrica (nome+total+checksum), senao -1
pia_factory_match_info:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x0, x19                 // nome
    bl      pia_factory_find
    cmp     w0, #0
    b.lt    9f
    mov     w20, w0
    bl      pia_factory_entry
    mov     x21, x0
    ldr     w0, [x21, #16]          // tamanho do blob
    ldr     w1, [x19, #96]          // total do pacote
    cmp     w0, w1
    b.ne    9f
    ldr     x0, [x21, #8]           // blob: checksum@36
    ldr     w0, [x0, #36]
    ldr     w1, [x19, #112]         // checksum do pacote
    cmp     w0, w1
    b.ne    9f
    mov     w0, w20
    b       8f
9:  mov     w0, #-1
8:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_factory_is_installed: w0=id -> w0=1 se o pacote de
// fabrica esta instalado e integro em /Sistema/Aplicativos
pia_factory_is_installed:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      pia_factory_entry
    cbz     x0, 9f
    ldr     x0, [x0]                // nome
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    cbnz    w0, 9f
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_hdr_buf
    add     x1, x1, :lo12:pia_hdr_buf
    mov     w2, #PIA_HDR_SIZE
    mov     w3, #0
    bl      fs_read_at
    cmp     w0, #PIA_HDR_SIZE
    b.ne    9f
    adrp    x0, pia_hdr_buf
    add     x0, x0, :lo12:pia_hdr_buf
    mov     w1, #PIA_HDR_SIZE
    adrp    x2, pia_info_tmp
    add     x2, x2, :lo12:pia_info_tmp
    bl      pia_parse_header
    cbnz    w0, 9f
    // total tem de ser o tamanho real do arquivo
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cbnz    w0, 9f
    adrp    x0, pia_stat_buf
    add     x0, x0, :lo12:pia_stat_buf
    ldr     x0, [x0, #256]
    adrp    x1, pia_info_tmp
    add     x1, x1, :lo12:pia_info_tmp
    ldr     w1, [x1, #96]
    cmp     x0, x1
    b.ne    9f
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    bl      pia_factory_match_info
    cmp     w0, w19
    b.ne    9f
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_ensure_path_dir: x0=caminho de pasta -> w0=0/-8
pia_ensure_path_dir:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      fs_resolve_path
    cmp     w0, #0
    b.gt    1f
    mov     x0, x19
    bl      fs_mkdir
    cmp     w0, #0
    b.lt    2f
1:  mov     w0, #0
    b       3f
2:  mov     w0, #-8
3:  ldp     x19, x30, [sp], #16
    ret

// pia_factory_dirs: cria /Sistema/Aplicativos, /Sistema e
// /Sistema/Recuperacao se faltarem -> w0=0/-8
pia_factory_dirs:
    stp     x29, x30, [sp, #-16]!
    bl      pia_ensure_dir
    cbnz    w0, 9f
    adrp    x0, pia_str_sistema
    add     x0, x0, :lo12:pia_str_sistema
    bl      pia_ensure_path_dir
    cbnz    w0, 9f
    adrp    x0, pia_str_recuperacao
    add     x0, x0, :lo12:pia_str_recuperacao
    bl      pia_ensure_path_dir
9:  ldp     x29, x30, [sp], #16
    ret

// pia_write_reg: x0=info128 w1=id de fabrica ou -1
// Grava /Sistema/Aplicativos/<nome>.reg -> w0=0/erro
pia_write_reg:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // info
    mov     w20, w1                 // id ou -1
    mov     x0, x19
    adrp    x1, pia_str_ext_reg
    add     x1, x1, :lo12:pia_str_ext_reg
    adrp    x2, pia_path2_buf
    add     x2, x2, :lo12:pia_path2_buf
    bl      pia_build_path
    cbnz    w0, 9f
    adrp    x21, pia_reg_buf
    add     x21, x21, :lo12:pia_reg_buf
    mov     x0, x21
    adrp    x1, pia_reg_nome
    add     x1, x1, :lo12:pia_reg_nome
    bl      pia_append
    mov     x1, x19
    bl      pia_append
    adrp    x1, pia_reg_versao
    add     x1, x1, :lo12:pia_reg_versao
    bl      pia_append
    add     x1, x19, #32
    bl      pia_append
    adrp    x1, pia_reg_autor
    add     x1, x1, :lo12:pia_reg_autor
    bl      pia_append
    add     x1, x19, #48
    bl      pia_append
    adrp    x1, pia_reg_api
    add     x1, x1, :lo12:pia_reg_api
    bl      pia_append
    ldr     w1, [x19, #80]
    bl      pia_append_u32
    adrp    x1, pia_reg_icone
    add     x1, x1, :lo12:pia_reg_icone
    bl      pia_append
    ldr     w1, [x19, #100]
    cbz     w1, 1f
    bl      pia_append_u32
    mov     w1, #'x'
    strb    w1, [x0], #1
    ldr     w1, [x19, #104]
    bl      pia_append_u32
    b       2f
1:  adrp    x1, pia_reg_sem_icone
    add     x1, x1, :lo12:pia_reg_sem_icone
    bl      pia_append
2:  adrp    x1, pia_reg_tamanho
    add     x1, x1, :lo12:pia_reg_tamanho
    bl      pia_append
    ldr     w1, [x19, #96]
    bl      pia_append_u32
    cmp     w20, #0
    b.lt    5f
    // campos de fabrica
    adrp    x1, pia_reg_origem
    add     x1, x1, :lo12:pia_reg_origem
    bl      pia_append
    adrp    x1, pia_reg_id
    add     x1, x1, :lo12:pia_reg_id
    bl      pia_append
    mov     w1, w20
    bl      pia_append_u32
    mov     x22, x0
    mov     w0, w20
    bl      pia_factory_entry
    ldr     w1, [x0, #24]           // flags
    mov     x0, x22
    tst     w1, #4
    b.eq    3f
    adrp    x1, pia_reg_tipo_pia
    add     x1, x1, :lo12:pia_reg_tipo_pia
    b       4f
3:  adrp    x1, pia_reg_tipo_interno
    add     x1, x1, :lo12:pia_reg_tipo_interno
4:  bl      pia_append
    adrp    x1, pia_reg_protegido
    add     x1, x1, :lo12:pia_reg_protegido
    bl      pia_append
    mov     x22, x0
    mov     w0, w20
    bl      pia_factory_entry
    ldr     w1, [x0, #24]
    and     w1, w1, #1
    mov     x0, x22
    bl      pia_append_u32
5:  adrp    x1, pia_reg_data
    add     x1, x1, :lo12:pia_reg_data
    bl      pia_append
    strb    wzr, [x0]
    sub     x2, x0, x21
    adrp    x0, pia_path2_buf
    add     x0, x0, :lo12:pia_path2_buf
    mov     x1, x21
    bl      fs_write_path
    cbnz    w0, 8f
    mov     w0, #0
    b       9f
8:  mov     w0, #-8
9:  ldp     x21, x22, [sp, #16]
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// pia_factory_install_one: w0=id -> w0=0/erro. Grava o
// pacote em /Sistema/Aplicativos e a copia de recuperacao, mais
// o .reg de fabrica. Substitui o que la estiver.
pia_factory_install_one:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal     // sistema provisiona
    mov     w1, #1                  // fabrica (imutaveis ok)
    str     w1, [x0]
    mov     w0, w19
    bl      pia_factory_entry
    cbz     x0, 9f
    mov     x20, x0                 // entrada
    bl      pia_factory_dirs
    cbnz    w0, 9f
    // copia de recuperacao: /Sistema/Recuperacao/<nome>.pia
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_str_recuperacao_slash
    add     x1, x1, :lo12:pia_str_recuperacao_slash
    bl      pia_append
    ldr     x1, [x20]
    bl      pia_append
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    bl      pia_append
    strb    wzr, [x0]
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    ldr     x1, [x20, #8]
    ldr     w2, [x20, #16]
    bl      fs_write_path
    cbnz    w0, 8f
    // pacote instalado: /Sistema/Aplicativos/<nome>.pia
    ldr     x0, [x20]
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    cbnz    w0, 9f
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    ldr     x1, [x20, #8]
    ldr     w2, [x20, #16]
    bl      fs_write_path
    cbnz    w0, 8f
    // registo: analisar o blob para o info
    ldr     x0, [x20, #8]
    ldr     w1, [x20, #16]
    adrp    x2, pia_info_tmp
    add     x2, x2, :lo12:pia_info_tmp
    bl      pia_parse
    cbnz    w0, 9f
    adrp    x0, pia_info_tmp
    add     x0, x0, :lo12:pia_info_tmp
    mov     w1, w19
    bl      pia_write_reg
    b       9f
8:  mov     w0, #-8
9:  bl      pia_set_error
    adrp    x1, users_internal
    add     x1, x1, :lo12:users_internal   // x1: nao pisar o retorno
    str     wzr, [x1]
    ldp     x21, x22, [sp, #16]
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// pia_factory_marker_write: grava o marcador de instalacao
pia_factory_marker_write:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, pia_str_config
    add     x0, x0, :lo12:pia_str_config
    bl      pia_ensure_path_dir
    cbnz    w0, 9f
    adrp    x0, pia_str_marcador
    add     x0, x0, :lo12:pia_str_marcador
    adrp    x1, pia_str_marcador_txt
    add     x1, x1, :lo12:pia_str_marcador_txt
    mov     w2, #49
    bl      fs_write_path
    cbnz    w0, 8f
    mov     w0, #0
    b       9f
8:  mov     w0, #-8
9:  ldp     x29, x30, [sp], #16
    ret

// ---------- estrutura de pastas v0.8 ----------
// /Sistema/{Configuracoes,Fontes,Aplicativos/{Dados,
// Recuperacao},Lixeira} e /Usuario/{Documentos,Imagens,
// Musicas,Videos,Downloads} (nomes com acentos UTF-8).
// sistema_migrar_pastas: cria a arvore e move o legado
// (settings.cfg/dock.cfg da raiz, /Aplicativos, .lixo,
// pastas de exemplos da raiz) sem perder preferencias nem
// apps. Idempotente; chamado no arranque da GUI antes de
// provisionar a fabrica. Destino existente ganha (o novo),
// o legado duplicado e apagado.
// mig_move: x0=origem x1=destino -> w0=1 se moveu
mig_move:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x19
    bl      fs_resolve_path
    cmp     w0, #0
    b.le    8f                      // nao existe
    mov     x0, x20
    bl      fs_resolve_path
    cmp     w0, #0
    b.gt    7f                      // destino existe: apagar legado
    mov     x0, x19
    mov     x1, x20
    bl      fs_move
    cbnz    w0, 8f
    mov     w0, #1
    b       9f
7:  mov     x0, x19
    bl      fs_delete_tree
8:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mig_join: x0=dst x1=pasta x2=nome (pasta + "/" + nome)
mig_join:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x0, x19
    mov     x1, x20
    bl      pia_append
    mov     w1, #'/'
    strb    w1, [x0], #1
    mov     x1, x21
    bl      pia_append
    strb    wzr, [x0]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mig_move_children: x0=pasta antiga x1=pasta nova
// Move cada filho e apaga a pasta antiga se ficar vazia.
mig_move_children:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x19
    bl      fs_resolve_path
    cmp     w0, #0
    b.le    9f
    adrp    x1, mig_dirents
    add     x1, x1, :lo12:mig_dirents
    mov     w2, #64
    bl      fs_list_dir
    cmp     w0, #0
    b.lt    9f
    mov     w21, w0                 // n
    mov     w22, #0                 // i
1:  cmp     w22, w21
    b.ge    2f
    adrp    x0, mig_buf_old
    add     x0, x0, :lo12:mig_buf_old
    mov     x1, x19
    adrp    x2, mig_dirents
    add     x2, x2, :lo12:mig_dirents
    mov     w3, #288
    mul     w3, w22, w3
    add     x2, x2, w3, uxtw
    bl      mig_join
    adrp    x0, mig_buf_new
    add     x0, x0, :lo12:mig_buf_new
    mov     x1, x20
    adrp    x2, mig_dirents
    add     x2, x2, :lo12:mig_dirents
    mov     w3, #288
    mul     w3, w22, w3
    add     x2, x2, w3, uxtw
    bl      mig_join
    adrp    x0, mig_buf_old
    add     x0, x0, :lo12:mig_buf_old
    adrp    x1, mig_buf_new
    add     x1, x1, :lo12:mig_buf_new
    bl      mig_move
    add     w22, w22, #1
    b       1b
2:  // apagar a antiga so se ficou mesmo vazia
    mov     x0, x19
    bl      fs_resolve_path
    cmp     w0, #0
    b.le    9f
    adrp    x1, mig_dirents
    add     x1, x1, :lo12:mig_dirents
    mov     w2, #4
    bl      fs_list_dir
    cbnz    w0, 9f
    mov     x0, x19
    bl      fs_delete_tree
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mig_dock_ids: IDs v0.7 -> v0.8 (Sobre 1, Mensagens 12 e
// Audio 14 saem; restantes descem; generico 21->18).
mig_dock_ids:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, pia_str_dock_novo
    add     x0, x0, :lo12:pia_str_dock_novo
    adrp    x1, mig_buf_old
    add     x1, x1, :lo12:mig_buf_old
    mov     w2, #200
    bl      fs_read_path
    cmp     w0, #0
    b.le    9f
    adrp    x19, mig_buf_old
    add     x19, x19, :lo12:mig_buf_old
    strb    wzr, [x19, w0, uxtw]
    adrp    x20, mig_buf_new
    add     x20, x20, :lo12:mig_buf_new
    mov     w21, #0                 // pos leitura
    mov     w22, #0                 // pos escrita
1:  ldrb    w0, [x19, x21]
    cbz     w0, 8f
    cmp     w0, #'0'
    b.lt    2f
    cmp     w0, #'9'
    b.gt    2f
    mov     w23, #0                 // valor
3:  ldrb    w0, [x19, x21]
    cmp     w0, #'0'
    b.lt    4f
    cmp     w0, #'9'
    b.gt    4f
    sub     w0, w0, #'0'
    mov     w1, #10
    mul     w23, w23, w1
    add     w23, w23, w0
    add     w21, w21, #1
    b       3b
4:  cmp     w23, #1
    b.eq    1b                      // Sobre: fora
    cmp     w23, #12
    b.eq    1b                      // Mensagens: fora
    cmp     w23, #14
    b.eq    1b                      // Audio: fundido em Musica
    cmp     w23, #21
    b.gt    1b                      // invalido: fora
    cmp     w23, #2
    b.lt    5f
    sub     w23, w23, #1            // sem Sobre
    cmp     w23, #11
    b.lt    5f
    sub     w23, w23, #1            // sem Mensagens
    cmp     w23, #12
    b.lt    5f
    sub     w23, w23, #1            // sem Audio
5:  cmp     w23, #10
    b.lt    6f
    mov     w0, #10
    udiv    w0, w23, w0
    add     w0, w0, #'0'
    strb    w0, [x20, x22]
    add     w22, w22, #1
6:  mov     w0, #10
    udiv    w1, w23, w0
    msub    w0, w1, w0, w23
    add     w0, w0, #'0'
    strb    w0, [x20, x22]
    add     w22, w22, #1
    mov     w0, #' '
    strb    w0, [x20, x22]
    add     w22, w22, #1
    b       1b
2:  add     w21, w21, #1
    b       1b
8:  mov     w0, #10
    strb    w0, [x20, x22]
    add     w22, w22, #1
    adrp    x0, pia_str_dock_novo
    add     x0, x0, :lo12:pia_str_dock_novo
    mov     x1, x20
    mov     w2, w22
    bl      fs_write_path
9:  ldr     x30, [sp, #48]
    ldr     x23, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

sistema_migrar_pastas:
    stp     x19, x30, [sp, #-16]!
    // criar a arvore (erros ignorados: sem SD fica como esta)
    adrp    x19, mig_dirs
    add     x19, x19, :lo12:mig_dirs
1:  ldr     x0, [x19], #8
    cbz     x0, 2f
    bl      pia_ensure_path_dir
    b       1b
2:  // preferencias da raiz -> Configuracoes
    adrp    x0, pia_str_settings_cfg
    add     x0, x0, :lo12:pia_str_settings_cfg
    adrp    x1, pia_str_settings_novo
    add     x1, x1, :lo12:pia_str_settings_novo
    bl      mig_move
    adrp    x0, pia_str_dock_cfg
    add     x0, x0, :lo12:pia_str_dock_cfg
    adrp    x1, pia_str_dock_novo
    add     x1, x1, :lo12:pia_str_dock_novo
    bl      mig_move
    cbz     w0, 3f
    bl      mig_dock_ids            // so se veio do legado
3:  // apps e recuperacao antigos
    adrp    x0, pia_str_apps_legado
    add     x0, x0, :lo12:pia_str_apps_legado
    adrp    x1, pia_str_dir
    add     x1, x1, :lo12:pia_str_dir
    bl      mig_move_children
    adrp    x0, pia_str_recup_legado
    add     x0, x0, :lo12:pia_str_recup_legado
    adrp    x1, pia_str_recuperacao
    add     x1, x1, :lo12:pia_str_recuperacao
    bl      mig_move_children
    adrp    x0, pia_str_marcador_legado
    add     x0, x0, :lo12:pia_str_marcador_legado
    bl      fs_delete_tree
    // lixeira antiga
    adrp    x0, mig_str_dados_old
    add     x0, x0, :lo12:mig_str_dados_old
    adrp    x1, pia_str_dados
    add     x1, x1, :lo12:pia_str_dados
    bl      mig_move_children
    adrp    x0, mig_str_recup_old
    add     x0, x0, :lo12:mig_str_recup_old
    adrp    x1, pia_str_recuperacao
    add     x1, x1, :lo12:pia_str_recuperacao
    bl      mig_move_children
    adrp    x0, pia_str_lixo_legado
    add     x0, x0, :lo12:pia_str_lixo_legado
    adrp    x1, pia_str_lixeira
    add     x1, x1, :lo12:pia_str_lixeira
    bl      mig_move_children
    // pastas do utilizador na raiz -> /Usuario
    adrp    x19, mig_user_dirs
    add     x19, x19, :lo12:mig_user_dirs
4:  ldr     x0, [x19], #8
    cbz     x0, 5f
    ldr     x1, [x19], #8
    bl      mig_move_children
    b       4b
5:  // exemplos soltos da raiz -> Documentos
    adrp    x19, mig_root_files
    add     x19, x19, :lo12:mig_root_files
6:  ldr     x0, [x19], #8
    cbz     x0, 7f
    ldr     x1, [x19], #8
    bl      mig_move
    b       6b
7:  ldp     x19, x30, [sp], #16
    ret


// pia_factory_ensure: primeira instalacao dos apps de
// fabrica (arranque da GUI). Com marcador presente nao
// reinstala os desinstalados de proposito; so repara os
// protegidos se faltarem/estiverem corrompidos.
// -> w0=n instalados agora, ou erro negativo (sem SD/FS)
pia_factory_no_fs:
    mov     w0, #0
    ret
pia_factory_ensure:
    adrp    x0, fs_version
    add     x0, x0, :lo12:fs_version
    ldr     w0, [x0]
    cbnz    w0, 1f
    stp     x29, x30, [sp, #-16]!
    bl      fs_mount                // tenta montar 1 vez
    ldp     x29, x30, [sp], #16
    cbnz    w0, pia_factory_no_fs   // sem FS: nada a
                                    // provisionar (timeouts SD)
1:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal     // migracao interna do
    mov     w1, #1                  // arranque (settings/
    str     w1, [x0]                // dock imutaveis ok)
    bl      sistema_migrar_pastas
    adrp    x0, users_internal
    add     x0, x0, :lo12:users_internal
    str     wzr, [x0]
    adrp    x0, pia_str_marcador
    add     x0, x0, :lo12:pia_str_marcador
    bl      fs_resolve_path
    cmp     w0, #0
    b.gt    pia_factory_ensure_protegidos
    // sem marcador: instalar os que faltam (nao substituir
    // um app do utilizador com o mesmo nome)
    mov     w19, #0                 // id
    mov     w20, #0                 // instalados
1:  cmp     w19, #PIA_FACTORY_COUNT
    b.ge    3f
    mov     w0, w19
    bl      pia_factory_is_installed
    cbnz    w0, 2f
    // existe algum arquivo com esse nome? nao substituir
    mov     w0, w19
    bl      pia_factory_entry
    ldr     x0, [x0]
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cbz     w0, 2f                  // existe (do utilizador)
    mov     w0, w19
    bl      pia_factory_install_one
    cbnz    w0, 8f
    add     w20, w20, #1
2:  add     w19, w19, #1
    b       1b
3:  bl      pia_factory_marker_write
    cbnz    w0, 8f
    mov     w0, w20
    b       9f
pia_factory_ensure_protegidos:
    mov     w20, #0
    // migracao v0.13: marcador sem "v0.13" e de versao
    // antiga, onde o Navegador (id 18) nao existia: instala-lo
    // uma vez (sem substituir arquivo do utilizador com o
    // mesmo nome) e atualizar o marcador. Com marcador v0.13
    // nao reinstala desinstalados de proposito.
    adrp    x0, pia_str_marcador
    add     x0, x0, :lo12:pia_str_marcador
    adrp    x1, pia_marker_buf
    add     x1, x1, :lo12:pia_marker_buf
    mov     w2, #63
    bl      fs_read_path
    cmp     w0, #12
    b.lt    5f
    adrp    x0, pia_marker_buf
    add     x0, x0, :lo12:pia_marker_buf
    ldrb    w1, [x0, #9]            // "PiOS-ASM v0.13..."
    cmp     w1, #'v'
    b.ne    5f
    ldrb    w1, [x0, #12]
    cmp     w1, #'3'
    b.eq    6f                      // ja v0.13
5:  mov     w0, #18
    bl      pia_factory_is_installed
    cbnz    w0, 51f
    mov     w0, #18
    bl      pia_factory_entry
    ldr     x0, [x0]
    adrp    x1, pia_str_ext_pia
    add     x1, x1, :lo12:pia_str_ext_pia
    adrp    x2, pia_path_buf
    add     x2, x2, :lo12:pia_path_buf
    bl      pia_build_path
    adrp    x0, pia_path_buf
    add     x0, x0, :lo12:pia_path_buf
    adrp    x1, pia_stat_buf
    add     x1, x1, :lo12:pia_stat_buf
    bl      fs_stat_path
    cbz     w0, 51f                 // existe (do utilizador)
    mov     w0, #18
    bl      pia_factory_install_one
    cbnz    w0, 8f
    add     w20, w20, #1
51: bl      pia_factory_marker_write
    cbnz    w0, 8f
6:  mov     w19, #0
1:  cmp     w19, #PIA_FACTORY_COUNT
    b.ge    3f
    mov     w0, w19
    bl      pia_factory_entry
    ldr     w0, [x0, #24]
    tst     w0, #1
    b.eq    2f
    mov     w0, w19
    bl      pia_factory_is_installed
    cbnz    w0, 2f
    mov     w0, w19
    bl      pia_factory_install_one
    cbnz    w0, 8f
    add     w20, w20, #1
2:  add     w19, w19, #1
    b       1b
3:  mov     w0, w20
    b       9f
8:  // w0 = erro de install_one/marcador
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_factory_restore: reinstala todos os apps de fabrica
// que faltam ou nao conferem (substitui copias alteradas
// com o mesmo nome). -> w0=n reparados, ou erro negativo.
pia_factory_restore:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, #0
    mov     w20, #0
1:  cmp     w19, #PIA_FACTORY_COUNT
    b.ge    3f
    mov     w0, w19
    bl      pia_factory_is_installed
    cbnz    w0, 2f
    mov     w0, w19
    bl      pia_factory_install_one
    cbnz    w0, 8f
    add     w20, w20, #1
2:  add     w19, w19, #1
    b       1b
3:  bl      pia_factory_marker_write
    cbnz    w0, 8f
    mov     w0, w20
    b       9f
8:
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_factory_missing_count: -> w0=apps de fabrica em falta
pia_factory_missing_count:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #0
    mov     w20, #0
1:  cmp     w19, #PIA_FACTORY_COUNT
    b.ge    9f
    mov     w0, w19
    bl      pia_factory_is_installed
    cbnz    w0, 2f
    add     w20, w20, #1
2:  add     w19, w19, #1
    b       1b
9:  mov     w0, w20
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// Protecao sem MMU (v0.8): validacao de ponteiros da API.
// Dentro de um callback, todos os ponteiros do app
// (strings, buffers de entrada/saida) tem de estar dentro
// da area de 4 MiB da sua instancia; caminhos de escrita
// nao podem tocar em /Sistema/Aplicativos, /Sistema nem nos
// arquivos de configuracao do sistema. Fora de callback
// (chamadas do proprio sistema/testes) nao se valida.
// Isto nao substitui MMU: codigo do app continua a correr
// privilegiado e pode, com um bug ou malicia, escrever
// fora da area por instrucoes diretas. O plano MMU esta
// em docs/PIA.md (limitacoes conhecidas).
// ============================================================

// pia_callback_base: -> x0=base da instancia em callback,
// ou 0 se nao estamos num callback
pia_callback_base:
    adrp    x0, pia_in_callback
    add     x0, x0, :lo12:pia_in_callback
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, pia_callback_slot
    add     x0, x0, :lo12:pia_callback_slot
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #PIA_MAX_INST
    b.ge    9f
    b       pia_slot_base
9:  mov     x0, #0
    ret

// pia_check_buf: x0=ptr x1=tamanho -> w0=0 ok, -24 invalido
pia_check_buf:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      pia_callback_base
    cbz     x0, 8f                  // fora de callback: ok
    cmp     x20, #0
    b.lt    9f
    cmp     x19, x0
    b.lt    9f
    mov     x1, #PIA_AREA_SIZE
    add     x1, x0, x1              // fim da area
    cmp     x19, x1
    b.gt    9f
    sub     x1, x1, x19             // espaco ate ao fim
    cmp     x20, x1
    b.gt    9f
8:  mov     w0, #0
    b       7f
9:  mov     w0, #-24
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// pia_check_str: x0=str -> w0=0 ok, -24 invalido
// (dentro da area e com NUL em ate 2048 bytes)
pia_check_str:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      pia_callback_base
    cbz     x0, 8f
    mov     x20, x0
    cmp     x19, x20
    b.lt    9f
    mov     x1, #PIA_AREA_SIZE
    add     x1, x20, x1
    cmp     x19, x1
    b.ge    9f
    mov     x2, #0
1:  cmp     x2, #2048
    b.ge    9f
    add     x3, x19, x2
    cmp     x3, x1
    b.ge    9f
    ldrb    w3, [x3]
    cbz     w3, 8f
    add     x2, x2, #1
    b       1b
8:  mov     w0, #0
    b       7f
9:  mov     w0, #-24
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// pia_str_prefixo: x0=str x1=prefixo -> w0=1 se comeca
pia_str_prefixo:
    mov     x2, #0
1:  ldrb    w3, [x1, x2]
    cbz     w3, 8f
    ldrb    w4, [x0, x2]
    cmp     w3, w4
    b.ne    9f
    add     x2, x2, #1
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// pia_check_path_write: x0=caminho -> w0=0 ok, -24 se
// protegido/invalido para escrita ou apagamento por app
pia_check_path_write:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      pia_check_str
    cbnz    w0, 9f
    // fora de callback o sistema pode tudo
    bl      pia_callback_base
    cbz     x0, 8f
    mov     x0, x19
    adrp    x1, pia_str_dir
    add     x1, x1, :lo12:pia_str_dir
    bl      pia_str_prefixo
    cbnz    w0, 9f                  // /Aplicativos...
    mov     x0, x19
    adrp    x1, pia_str_sistema
    add     x1, x1, :lo12:pia_str_sistema
    bl      pia_str_prefixo
    cbnz    w0, 9f                  // /Sistema...
    mov     x0, x19
    adrp    x1, pia_str_settings_cfg
    add     x1, x1, :lo12:pia_str_settings_cfg
    bl      strcmp
    cbz     w0, 9f
    mov     x0, x19
    adrp    x1, pia_str_settings_cfg2
    add     x1, x1, :lo12:pia_str_settings_cfg2
    bl      strcmp
    cbz     w0, 9f
    mov     x0, x19
    adrp    x1, pia_str_dock_cfg
    add     x1, x1, :lo12:pia_str_dock_cfg
    bl      strcmp
    cbz     w0, 9f
    mov     x0, x19
    adrp    x1, pia_str_dock_cfg2
    add     x1, x1, :lo12:pia_str_dock_cfg2
    bl      strcmp
    cbz     w0, 9f
    // ".." como componente: recusar
    mov     x2, #0
1:  ldrb    w3, [x19, x2]
    cbz     w3, 8f
    cmp     w3, #'.'
    b.ne    2f
    add     x4, x2, #1
    ldrb    w3, [x19, x4]
    cmp     w3, #'.'
    b.ne    2f
    // antes: inicio ou '/'; depois: fim ou '/'
    cbz     x2, 3f
    sub     x4, x2, #1
    ldrb    w3, [x19, x4]
    cmp     w3, #'/'
    b.ne    2f
3:  add     x4, x2, #2
    ldrb    w3, [x19, x4]
    cbz     w3, 9f
    cmp     w3, #'/'
    b.eq    9f
2:  add     x2, x2, #1
    b       1b
8:  mov     w0, #0
    b       7f
9:  mov     w0, #-24
7:  ldp     x19, x30, [sp], #32
    ret

// ---- invólucros validados da tabela API ----
// Cada um valida e depois salta para a implementacao.

pia_api_retangulo:                  // (x,y,w,h,cor)
    cmp     w2, #0
    b.le    9f
    cmp     w3, #0
    b.le    9f
    cmp     w2, #1024
    b.le    1f
    mov     w2, #1024
1:  cmp     w3, #768
    b.le    1f
    mov     w3, #768
1:  cmp     w0, #-1024
    b.ge    1f
    mov     w0, #-1024
1:  cmp     w0, #2048
    b.le    1f
    mov     w0, #2048
1:  cmp     w1, #-768
    b.ge    1f
    mov     w1, #-768
1:  cmp     w1, #1536
    b.le    1f
    mov     w1, #1536
1:  b       fill_rect
9:  ret

pia_api_texto:                      // (x,y,str,cor,tamanho)
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    str     w4, [sp, #40]
    mov     x0, x2
    bl      pia_check_str
    cbnz    w0, 9f
    mov     w0, w19
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    ldr     w4, [sp, #40]
    cmp     w4, #0
    b.ge    1f
    mov     w4, #0
1:  cmp     w4, #2
    b.le    1f
    mov     w4, #2
1:  bl      draw_text_p
9:  ldp     x21, x22, [sp, #16]
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

pia_api_botao_w:                    // (x,y,w,h,rotulo,estilo)
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     x23, x4
    mov     w24, w5
    cbz     x4, 1f                  // rotulo nulo permitido
    mov     x0, x4
    bl      pia_check_str
    cbnz    w0, 9f
1:  mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    mov     x4, x23
    mov     w5, w24
    cmp     w5, #0
    b.ge    2f
    mov     w5, #0
2:  cmp     w5, #5
    b.le    2f
    mov     w5, #5
2:  bl      pia_api_botao
9:  ldp     x23, x24, [sp, #32]
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

pia_api_largura_texto:              // (str,tamanho) -> px
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    bl      pia_check_str
    cbnz    w0, 9f
    mov     x0, x19
    mov     w1, w20
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  cmp     w1, #2
    b.le    1f
    mov     w1, #2
1:  bl      text_width_p
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_arquivo_ler:                // (caminho,buf,max)
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      pia_check_str
    cbnz    w0, 9f
    mov     x0, x20
    sxtw    x1, w21
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      fs_read_path
    b       8f
9:  mov     w0, #-24
8:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

pia_api_arquivo_gravar:             // (caminho,buf,tamanho)
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      pia_check_path_write
    cbnz    w0, 9f
    mov     x0, x20
    sxtw    x1, w21
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      fs_write_path
    b       8f
9:  mov     w0, #-24
8:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

pia_api_arquivo_apagar:             // (caminho)
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      pia_check_path_write
    cbnz    w0, 9f
    mov     x0, x19
    bl      fs_delete_tree
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

pia_api_pasta_criar:                // (caminho)
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      pia_check_path_write
    cbnz    w0, 9f
    mov     x0, x19
    bl      fs_mkdir
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

pia_api_listar_pasta:               // (caminho,out,max)
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    bl      pia_check_str
    cbnz    w0, 9f
    cmp     w21, #0
    b.lt    9f
    cmp     w21, #256
    b.le    1f
    mov     w21, #256
1:  mov     x0, x20
    mov     w1, #48
    mul     x1, x21, x1
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    bl      fs_list_path
    b       8f
9:  mov     w0, #-24
8:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

pia_api_arquivo_info:               // (caminho,out288)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      pia_check_str
    cbnz    w0, 9f
    mov     x0, x20
    mov     x1, #288
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     x1, x20
    bl      fs_stat_path
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_som_amostras:               // (buf,frames,taxa,bits,canais)
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    str     w3, [sp, #40]
    str     w4, [sp, #44]
    cmp     w20, #0
    b.lt    9f
    ldr     w0, [sp, #40]
    cmp     w0, #16
    b.eq    1f
    cmp     w0, #8
    b.ne    9f
    mov     w22, #1
    b       2f
1:  mov     w22, #2
2:  ldr     w0, [sp, #44]
    cmp     w0, #1
    b.lt    9f
    cmp     w0, #2
    b.gt    9f
    mul     w22, w22, w0
    mul     x1, x20, x22
    mov     x0, x19
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     w1, w20
    mov     w2, w21
    ldr     w3, [sp, #40]
    ldr     w4, [sp, #44]
    bl      sound_pcm_start
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// validador generico de saida: x0=out x1=bytes, preserva
// x19-x28; salta para o rotulo de erro do chamador via w0
pia_api_relogio_w:                  // (out16)
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x1, #16
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    bl      pia_api_relogio
9:  ldp     x19, x30, [sp], #16
    ret

pia_api_ler_rato_w:                 // (out12)
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x1, #12
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    bl      pia_api_ler_rato
9:  ldp     x19, x30, [sp], #16
    ret

pia_api_rede_estado_w:              // (out40) -> pronto
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x1, #40
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    bl      pia_api_rede_estado
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

pia_api_rede_resolver:              // (nome,ip_out4)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      pia_check_str
    cbnz    w0, 9f
    mov     x0, x20
    mov     x1, #4
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     x1, x20
    bl      net_resolve
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_tcp_conectar:               // (ip4,porta)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      bnet_close
    mov     x19, x0
    mov     w20, w1
    mov     x1, #4
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     w1, w20
    bl      tcp_connect
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_tcp_enviar:                 // (buf,tamanho)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    sxtw    x1, w1
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     w1, w20
    bl      tcp_send
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_tcp_receber:                // (buf,max)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    sxtw    x1, w1
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     w1, w20
    bl      tcp_recv
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_tcp_estado_w:               // (out12) -> estado
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x1, #12
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    bl      pia_api_tcp_estado
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

pia_api_http_get_w:                 // (url,buf,max,timeout)
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    bl      pia_check_str
    cbnz    w0, 9f
    mov     x0, x20
    sxtw    x1, w21
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    mov     w3, w22
    bl      pia_api_http_get
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

pia_api_bt_estado_w:                // (out40) -> presente
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x1, #40
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    bl      pia_api_bt_estado
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

pia_api_bt_procurar_w:              // (out,max)
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    sxtw    x1, w1
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     x0, x19
    mov     w1, w20
    bl      pia_api_bt_procurar
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_notificacao_w:              // (texto Latin-1)
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      pia_check_str
    cbnz    w0, 9f
    mov     x0, x19
    bl      pia_api_notificacao
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

// ---- extensoes da API v1 (tabela maior; ver docs/PIA.md) ----

// api.janela_origem(out2): posicao absoluta do canto do
// conteudo da janela deste app (para ler_rato absoluto)
pia_api_janela_origem:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x1, #8
    bl      pia_check_buf
    cbnz    w0, 9f
    adrp    x0, pia_content_x
    add     x0, x0, :lo12:pia_content_x
    ldr     w0, [x0]
    str     w0, [x19]
    adrp    x0, pia_content_y
    add     x0, x0, :lo12:pia_content_y
    ldr     w0, [x0]
    str     w0, [x19, #4]
    mov     w0, #0
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

// api.relogio_ajustar(segundos): avanca/atrasa a hora do
// sistema (sem RTC; base ajustavel, como no app Relogio)
pia_api_relogio_ajustar:
    movz    w1, #20864
    movk    w1, #1, lsl #16
    cmp     w0, w1
    b.gt    9f
    neg     w1, w1
    cmp     w0, w1
    b.lt    9f
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    ldr     x2, [x1]
    sxtw    x0, w0
    add     x2, x2, x0
    str     x2, [x1]
    mov     w0, #0
    ret
9:  mov     w0, #-24
    ret

// api.data_obter(out6): ano,mes,dia de hoje (base+uptime)
// e ano,mes,dia da base ajustavel. Sem RTC.
pia_api_data_obter:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     x1, #24
    bl      pia_check_buf
    cbnz    w0, 9f
    bl      cal_today               // w0 ano w1 mes w2 dia
    str     w0, [x19]
    str     w1, [x19, #4]
    str     w2, [x19, #8]
    adrp    x0, cal_base_year
    add     x0, x0, :lo12:cal_base_year
    ldr     w0, [x0]
    str     w0, [x19, #12]
    adrp    x0, cal_base_month
    add     x0, x0, :lo12:cal_base_month
    ldr     w0, [x0]
    str     w0, [x19, #16]
    adrp    x0, cal_base_day
    add     x0, x0, :lo12:cal_base_day
    ldr     w0, [x0]
    str     w0, [x19, #20]
    mov     w0, #0
    b       8f
9:  mov     w0, #-24
8:  ldp     x19, x30, [sp], #16
    ret

// api.data_definir_base(ano,mes,dia): define a data base
pia_api_data_definir_base:
    cmp     w0, #1970
    b.lt    9f
    cmp     w0, #2100
    b.gt    9f
    cmp     w1, #1
    b.lt    9f
    cmp     w1, #12
    b.gt    9f
    cmp     w2, #1
    b.lt    9f
    cmp     w2, #31
    b.gt    9f
    adrp    x3, cal_base_year
    add     x3, x3, :lo12:cal_base_year
    str     w0, [x3]
    adrp    x3, cal_base_month
    add     x3, x3, :lo12:cal_base_month
    str     w1, [x3]
    adrp    x3, cal_base_day
    add     x3, x3, :lo12:cal_base_day
    str     w2, [x3]
    mov     w0, #0
    ret
9:  mov     w0, #-24
    ret

// ---------- catalogo de fabrica (dados) ----------
.section .rodata,"a",@progbits
.align 3
pia_factory_catalog:
    .quad pia_factory_nome_0
    .quad pia_factory_blob_0
    .word pia_factory_blob_0_fim - pia_factory_blob_0
    .word 0
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_2
    .quad pia_factory_blob_2
    .word pia_factory_blob_2_fim - pia_factory_blob_2
    .word 1
    .word 4
    .word 0
    .quad 0
    .quad pia_factory_nome_3
    .quad pia_factory_blob_3
    .word pia_factory_blob_3_fim - pia_factory_blob_3
    .word 2
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_4
    .quad pia_factory_blob_4
    .word pia_factory_blob_4_fim - pia_factory_blob_4
    .word 3
    .word 4
    .word 0
    .quad 0
    .quad pia_factory_nome_5
    .quad pia_factory_blob_5
    .word pia_factory_blob_5_fim - pia_factory_blob_5
    .word 4
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_6
    .quad pia_factory_blob_6
    .word pia_factory_blob_6_fim - pia_factory_blob_6
    .word 5
    .word 4
    .word 0
    .quad 0
    .quad pia_factory_nome_7
    .quad pia_factory_blob_7
    .word pia_factory_blob_7_fim - pia_factory_blob_7
    .word 6
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_8
    .quad pia_factory_blob_8
    .word pia_factory_blob_8_fim - pia_factory_blob_8
    .word 7
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_9
    .quad pia_factory_blob_9
    .word pia_factory_blob_9_fim - pia_factory_blob_9
    .word 8
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_10
    .quad pia_factory_blob_10
    .word pia_factory_blob_10_fim - pia_factory_blob_10
    .word 9
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_11
    .quad pia_factory_blob_11
    .word pia_factory_blob_11_fim - pia_factory_blob_11
    .word 10
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_13
    .quad pia_factory_blob_13
    .word pia_factory_blob_13_fim - pia_factory_blob_13
    .word 11
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_15
    .quad pia_factory_blob_15
    .word pia_factory_blob_15_fim - pia_factory_blob_15
    .word 12
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_16
    .quad pia_factory_blob_16
    .word pia_factory_blob_16_fim - pia_factory_blob_16
    .word 13
    .word 2
    .word 0
    .quad 0
    .quad pia_factory_nome_17
    .quad pia_factory_blob_17
    .word pia_factory_blob_17_fim - pia_factory_blob_17
    .word 14
    .word 4
    .word 0
    .quad 0
    .quad pia_factory_nome_18
    .quad pia_factory_blob_18
    .word pia_factory_blob_18_fim - pia_factory_blob_18
    .word 15
    .word 3
    .word 0
    .quad 0
    .quad pia_factory_nome_19
    .quad pia_factory_blob_19
    .word pia_factory_blob_19_fim - pia_factory_blob_19
    .word 16
    .word 3
    .word 0
    .quad 0
    .quad pia_factory_nome_20
    .quad pia_factory_blob_20
    .word pia_factory_blob_20_fim - pia_factory_blob_20
    .word 17
    .word 3
    .word 0
    .quad 0
    .quad pia_factory_nome_21
    .quad pia_factory_blob_21
    .word pia_factory_blob_21_fim - pia_factory_blob_21
    .word 18
    .word 2
    .word 0
    .quad 0
pia_factory_nome_0: .byte 84,101,114,109,105,110,97,108,0
pia_factory_nome_2: .byte 69,100,105,116,111,114,32,100,101,32,84,101,120,116,111,0
pia_factory_nome_3: .byte 67,97,108,101,110,100,195,161,114,105,111,0
pia_factory_nome_4: .byte 67,97,108,99,117,108,97,100,111,114,97,0
pia_factory_nome_5: .byte 82,101,108,195,179,103,105,111,0
pia_factory_nome_6: .byte 67,97,109,112,111,32,77,105,110,97,100,111,0
pia_factory_nome_7: .byte 77,111,110,105,116,111,114,32,100,101,32,82,101,99,117,114,115,111,115,0
pia_factory_nome_8: .byte 77,73,68,73,0
pia_factory_nome_9: .byte 73,109,97,103,101,110,115,0
pia_factory_nome_10: .byte 77,195,186,115,105,99,97,0
pia_factory_nome_11: .byte 69,45,109,97,105,108,0
pia_factory_nome_13: .byte 86,195,173,100,101,111,0
pia_factory_nome_15: .byte 80,108,97,110,105,108,104,97,0
pia_factory_nome_16: .byte 65,112,114,101,115,101,110,116,97,195,167,195,181,101,115,0
pia_factory_nome_17: .byte 51,68,0
pia_factory_nome_18: .byte 71,101,114,101,110,99,105,97,100,111,114,32,100,101,32,97,114,113,117,105,118,111,115,0
pia_factory_nome_19: .byte 76,105,120,101,105,114,97,0
pia_factory_nome_21: .byte 78,97,118,101,103,97,100,111,114,0
pia_factory_nome_20: .byte 67,111,110,102,105,103,117,114,97,195,167,195,181,101,115,0
.align 4
pia_factory_blob_0:
    .incbin "factory-apps/pacotes/terminal.pia"
pia_factory_blob_0_fim:
.align 4
pia_factory_blob_2:
    .incbin "factory-apps/pacotes/editor.pia"
pia_factory_blob_2_fim:
.align 4
pia_factory_blob_3:
    .incbin "factory-apps/pacotes/calendario.pia"
pia_factory_blob_3_fim:
.align 4
pia_factory_blob_4:
    .incbin "factory-apps/pacotes/calculadora.pia"
pia_factory_blob_4_fim:
.align 4
pia_factory_blob_5:
    .incbin "factory-apps/pacotes/relogio.pia"
pia_factory_blob_5_fim:
.align 4
pia_factory_blob_6:
    .incbin "factory-apps/pacotes/campo-minado.pia"
pia_factory_blob_6_fim:
.align 4
pia_factory_blob_7:
    .incbin "factory-apps/pacotes/monitor.pia"
pia_factory_blob_7_fim:
.align 4
pia_factory_blob_8:
    .incbin "factory-apps/pacotes/midi.pia"
pia_factory_blob_8_fim:
.align 4
pia_factory_blob_9:
    .incbin "factory-apps/pacotes/imagens.pia"
pia_factory_blob_9_fim:
.align 4
pia_factory_blob_10:
    .incbin "factory-apps/pacotes/musica.pia"
pia_factory_blob_10_fim:
.align 4
pia_factory_blob_11:
    .incbin "factory-apps/pacotes/email.pia"
pia_factory_blob_11_fim:
.align 4
pia_factory_blob_13:
    .incbin "factory-apps/pacotes/video.pia"
pia_factory_blob_13_fim:
.align 4
pia_factory_blob_15:
    .incbin "factory-apps/pacotes/planilha.pia"
pia_factory_blob_15_fim:
.align 4
pia_factory_blob_16:
    .incbin "factory-apps/pacotes/apresentacoes.pia"
pia_factory_blob_16_fim:
.align 4
pia_factory_blob_17:
    .incbin "factory-apps/pacotes/tres-d.pia"
pia_factory_blob_17_fim:
.align 4
pia_factory_blob_18:
    .incbin "factory-apps/pacotes/arquivos.pia"
pia_factory_blob_18_fim:
.align 4
pia_factory_blob_19:
    .incbin "factory-apps/pacotes/lixeira.pia"
pia_factory_blob_19_fim:
.align 4
pia_factory_blob_20:
    .incbin "factory-apps/pacotes/configuracoes.pia"
pia_factory_blob_20_fim:
.align 4
pia_factory_blob_21:
    .incbin "factory-apps/pacotes/navegador.pia"
pia_factory_blob_21_fim:
.section .text,"ax",@progbits

// ---------- API v0.8: menu contextual + area de transferencia ----------
// api.menu_contextual(itens, n): itens de 16 bytes
//   {rotulo, id, flags}; abre na posicao do rato. A escolha
//   chega ao callback de clique com lx=id, ly=-2.
// api.copiar_texto(str) / api.colar_texto(buf, max)->len
pia_api_menu_contextual:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #1
    b.lt    9f
    cmp     w20, #12
    b.gt    9f
    mov     w1, #16
    mul     x1, x20, x1
    mov     x0, x19
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    2f
    mov     w0, #16
    mul     w0, w21, w0
    ldr     x0, [x19, x0]
    bl      pia_check_str
    cbnz    w0, 9f
    // copiar item + rotulo para buffer do sistema
    mov     w0, #16
    mul     w0, w21, w0
    add     x22, x19, w0, uxtw
    adrp    x23, pia_menu_items
    add     x23, x23, :lo12:pia_menu_items
    add     x23, x23, w0, uxtw
    ldr     w0, [x22, #8]
    str     w0, [x23, #8]
    ldr     w0, [x22, #12]
    str     w0, [x23, #12]
    adrp    x24, pia_menu_labels
    add     x24, x24, :lo12:pia_menu_labels
    mov     w0, #64
    mul     w0, w21, w0
    add     x24, x24, w0, uxtw
    str     x24, [x23]
    ldr     x0, [x22]
    mov     w1, #63
3:  ldrb    w2, [x0], #1
    cbz     w2, 4f
    strb    w2, [x24], #1
    sub     w1, w1, #1
    cbnz    w1, 3b
4:  strb    wzr, [x24]
    add     w21, w21, #1
    b       1b
2:  adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    adrp    x2, pia_menu_items
    add     x2, x2, :lo12:pia_menu_items
    mov     w3, w20
    mov     w4, #4
    // janela da instancia atual
    adrp    x5, pia_current_slot
    add     x5, x5, :lo12:pia_current_slot
    ldr     w5, [x5]
    cmp     w5, #0
    b.lt    5f
    mov     w6, #PIA_INST_SIZE
    mul     w6, w5, w6
    adrp    x7, pia_instances
    add     x7, x7, :lo12:pia_instances
    add     x7, x7, w6, uxtw
    ldr     w5, [x7, #PIA_INST_WIN]
    b       6f
5:  mov     w5, #-1
6:  bl      menu_ctx_open
    mov     w0, #0
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// pia_menu_dispatch: w0=id w1=janela
pia_menu_dispatch:
    stp     x29, x30, [sp, #-16]!
    mov     w2, #-2
    mov     w3, #0
    // pia_wm_click_content_window(janela, lx=id, ly=-2, dir=0)
    mov     w4, w0
    mov     w0, w1
    mov     w1, w4
    bl      pia_wm_click_content_window
    ldp     x29, x30, [sp], #16
    ret

pia_api_copiar_texto:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      pia_check_str
    cbnz    w0, 9f
    adrp    x20, clipboard_buf
    add     x20, x20, :lo12:clipboard_buf
    mov     w1, #0
1:  mov     w3, #8191
    cmp     w1, w3
    b.ge    2f
    ldrb    w2, [x19, x1]
    cbz     w2, 2f
    strb    w2, [x20, x1]
    add     w1, w1, #1
    b       1b
2:  strb    wzr, [x20, x1]
    adrp    x0, clipboard_len
    add     x0, x0, :lo12:clipboard_len
    str     w1, [x0]
    mov     w0, #0
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

pia_api_colar_texto:                // x0=buf w1=max -> len/-24
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #1
    b.lt    9f
    mov     x1, x20
    bl      pia_check_buf
    cbnz    w0, 9f
    adrp    x0, clipboard_len
    add     x0, x0, :lo12:clipboard_len
    ldr     w0, [x0]
    sub     w1, w20, #1
    cmp     w0, w1
    b.le    1f
    mov     w0, w1
1:  adrp    x2, clipboard_buf
    add     x2, x2, :lo12:clipboard_buf
    mov     w1, #0
2:  cmp     w1, w0
    b.ge    3f
    ldrb    w3, [x2, x1]
    strb    w3, [x19, x1]
    add     w1, w1, #1
    b       2b
3:  strb    wzr, [x19, x1]
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.section .bss,"aw",@nobits
.align 3
pia_menu_items: .space 12*16
pia_menu_labels: .space 12*64
.section .text,"ax",@progbits

// api.barra_menus(x, y, menus, n): desenha barra (menu 24B
// {rotulo,itens,n}); clique: app chama menu_contextual.
// api.idioma()->0 pt-BR 1 en; api.hora12()->0/1
pia_api_barra_menus:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    cmp     w22, #1
    b.lt    9f
    cmp     w22, #8
    b.gt    9f
    mov     w1, #24
    mul     x1, x22, x1
    mov     x0, x21
    bl      pia_check_buf
    cbnz    w0, 9f
    mov     w0, #0
1:  cmp     w0, w22
    b.ge    2f
    str     w0, [sp, #40]
    mov     w1, #24
    mul     w1, w0, w1
    ldr     x0, [x21, x1]
    bl      pia_check_str
    cbnz    w0, 9f
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    b       1b
2:  mov     w0, w19
    mov     w1, w20
    mov     x2, x21
    mov     w3, w22
    bl      menubar_draw
    mov     w0, #0
    b       8f
9:  mov     w0, #-24
8:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

pia_api_idioma:
    adrp    x0, cfg_idioma
    add     x0, x0, :lo12:cfg_idioma
    ldr     w0, [x0]
    ret
pia_api_hora12:
    adrp    x0, cfg_hora12
    add     x0, x0, :lo12:cfg_hora12
    ldr     w0, [x0]
    ret
