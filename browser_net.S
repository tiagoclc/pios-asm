.section .text,"ax",@progbits
// ============================================================
// browser_net.S - Rede do navegador do PiOS-ASM (v0.13):
// cliente HTTP/1.1 e HTTPS (TLS 1.3 de tls.S) em assembly
// AArch64. Desenvolvido por tiagoclc. Nada testado em Pi
// real; prova em tools/test_browser_net.py (Unicorn, TCP/TLS
// simulados com respostas forjadas, inflate real de media.S).
//
// INTEGRACAO (fora deste ficheiro, a fazer pelo coordenador):
//   boot.S: .include "browser_net.S" DEPOIS de tls.S (precisa
//   de net.S tcp_*/net_resolve/net_poll/net_now_ms/
//   wall_now_unix_ms, tls.S tls_*, media.S md_inflate, fs.S
//   fs_write_path/fs_read_path/fs_mkdir/fs_stat_path, users.S
//   users_home_path, fs4.S fs4_crc32, sd.S delay_ms).
//   Makefile: acrescentar browser_net.S a SRC.
//   A ligacao fica em pool (keep-alive) ocupando o unico TCP
//   do sistema: chamar bnet_close() antes de correio/SSH/.pia
//   usarem a rede, ou esses falham "ocupado".
//
// API PUBLICA (bloqueante, uma operacao de cada vez; nao
// reentrante; congela a GUI ate ao prazo -- limite dito):
//   bnet_fetch(x0=url, x1=buf, w2=cap, w3=timeout_ms)
//     -> w0=bytes do corpo (>=0) ou erro BN_E_* (<0).
//     GET com redirects/chunked/gzip/cookies/cache. Corpo
//     devolvido tambem em 4xx/5xx (estado em bnet_status);
//     so erros de transporte/protocolo sao negativos.
//     timeout 0 = 30000; limitado a 1000..120000. DNS (~6 s)
//     e o handshake TLS (20 s, tls.S) podem passar do prazo:
//     sao bloqueantes por dentro (limite herdado).
//   bnet_request(x0=ptr estrutura BN_REQ de 72 B) -> idem.
//     BN_REQ: +0 url, +8 buf, +16 cap(w), +20 timeout(w),
//     +24 metodo (NULL="GET"; "GET"/"POST"/"HEAD"),
//     +32 corpo_pedido, +40 corpo_len(w), +44 flags(w:
//     1=sem cache, 2=sem cookies, 4=recarregar/no-cache),
//     +48 content_type (NULL=application/x-www-form-
//     urlencoded se houver corpo), +56 cabecalhos extra
//     (NULL ou linhas "Nome: valor\r\n" ja terminadas, sem
//     linha em branco; nao repetir Host/Cookie/Accept-*),
//     +64 referer (NULL ou URL).
//   bnet_download(x0=url, x1=nome_sugerido_ou_NULL,
//     w2=timeout_ms, x3=out_caminho, w4=out_max)
//     -> w0=bytes guardados ou BN_E_*; caminho final em
//     out_caminho. Guarda em <casa do utilizador>/Downloads
//     (users_home_path + "/Downloads", pastas criadas se
//     preciso). Nome: sugerido > Content-Disposition
//     filename/filename* > ultimo segmento do URL >
//     "download"; saneado (sem '/', controlos nem ".."),
//     colisao ganha " (2)", " (3)"... antes da extensao.
//     So guarda em 2xx; teto 1 MiB (fs_write_path grava de
//     buffer inteiro; acima disso BN_E_TOOBIG, nada gravado).
//   bnet_close() fecha a ligacao em pool (idempotente).
//   bnet_set_private(w0=1/0): modo privado = sem cookies
//     nem cache (nao apaga os existentes; limpar a parte).
//   bnet_set_user_agent(x0=str_ou_NULL_repor_omissao)
//
//   URL (RFC 3986, subconjunto http/https):
//   bnet_url_parse(x0=url, x1=out BN_URL 1296 B) -> 0/BN_E_URL
//     BN_URL: +0 esquema(w 0=http 1=https), +4 porta(w),
//     +8 host_len(w), +12 path_len(w), +16 host[256]
//     (minusculas, sem ponto final), +272 caminho[1024]
//     (comeca '/', inclui '?consulta', sem fragmento,
//     espacos/UTF-8 percent-codificados, '.'/'..' resolvidos).
//     Recusa: outro esquema, userinfo@, IPv6 literal (sem
//     pilha IPv6), host nao-ASCII (usar punycode xn--),
//     porta fora de 1..65535, URL >1279 B.
//   bnet_url_resolve(x0=base, x1=ref, x2=out, w3=max)
//     -> w0=bytes do URL absoluto normalizado ou BN_E_*.
//     Trata absoluta, //host, /abs, ?consulta, #fragmento,
//     vazia e relativa com merge + remocao de '.'/'..'.
//
//   Resultado da ultima operacao (getters):
//   bnet_status()->HTTP ou 0; bnet_last_error()->BN_E_* ou 0;
//   bnet_tls_error()/bnet_x509_error()->codigos crus de
//   tls.S/tls_x509.S; bnet_final_url(x0,w1)->len;
//   bnet_content_type(x0,w1)->len;
//   bnet_header(x0=nome,x1=out,w2=max)->len ou -1 (ultima
//   resposta; cabecalhos guardados ate 16 KiB);
//   bnet_from_cache()->0/1; bnet_redirect_count();
//   bnet_redirect_downgraded()->1 se algum redirect foi
//   https->http (seguido na mesma, como nos navegadores;
//   cookies Secure nao descem).
//
//   Cookies (RFC 6265, subconjunto): jar em memoria de 64,
//   por dominio/caminho, host-only por omissao, Domain= so
//   se sufixo do host e com ponto (ou igual ao host; sem
//   lista de sufixos publicos -- limite: Domain=co.uk nao e
//   detetado), Path= com regra de prefixo, Secure so em
//   https (e recusado se posto por http), HttpOnly guardado
//   mas nao imposto (sem JS ainda), Max-Age e Expires
//   (IMF-fixdate) com expiracao pelo relogio de parede;
//   sem relogio (NTP por sincronizar) cookies com expiracao
//   sao aceites e a expiracao so e imposta quando houver
//   relogio. SameSite nao imposto (sem contexto de site).
//   bnet_cookies_clear(); bnet_cookies_count();
//   bnet_cookies_serialize(x0=out,w1=max)->len/BN_E_TOOBIG
//     Formato texto "PIOSCOOK1\n" + linhas separadas por
//     TAB: dominio, caminho, nome, valor, flags, expira
//     (epoch s, 0=sessao), host_only. So persistentes
//     (expira>0): sessao nao se serializa.
//   bnet_cookies_deserialize(x0=buf,w1=len)->n/BN_E_ARG
//     (substitui o jar; expirados descartados se houver
//     relogio; linhas mas ignoradas, cabecalho obrigatorio)
//   bnet_cookies_save(x0=caminho)/bnet_cookies_load(x0)
//     -> 0/BN_E_FS (via fs_write_path/fs_read_path; caminho
//     e do chamador, ex. <casa>/Configuracoes/cookies.txt;
//     load de ficheiro ausente = BN_E_FS, jar fica vazio)
//
//   Cache simples em memoria: 8 entradas, corpo <=64 KiB,
//   so GET 200 sem Set-Cookie nem Vary, respeita
//   Cache-Control no-store/no-cache/private/max-age e
//   Expires; sem diretivas, TTL de 60 s. Revalidacao com
//   ETag/Last-Modified (304 serve da cache e renova).
//   Nao persiste em disco (limite dito; cookies persistem
//   pela serializacao acima). bnet_cache_clear();
//   bnet_cache_stats(x0=out: u32 acertos@0, falhas@4,
//   entradas@8).
//
// Erros BN_E_* (negativos, distintos por causa):
//   -1 argumento   -2 URL/esquema/host/porta
//   -3 DNS         -4 TCP (recusado/erro de ligacao)
//   -5 prazo       -6 TLS generico/protocolo
//   -7 certificado expirado      -8 certificado ainda nao
//   -9 certificado nome errado     valido
//   -10 certificado cadeia/assinatura nao confiavel
//   -11 certificado invalido (DER/algoritmo/EKU/KU/BC)
//   -12 TLS sem relogio (NTP)    -13 TLS handshake/alerta/
//                                    ALPN/versao nao suportada
//   -14 HTTP protocolo (estado/cabecalho/chunk mau)
//   -15 grande demais (corpo/cabecalhos/URL/pedido)
//   -16 truncado (EOF antes do fim do corpo; em https,
//       fecho sem close_notify com corpo por fechar)
//   -17 codificacao nao suportada (ex. br; so gzip/deflate
//       e identidade)  -18 gzip/deflate corrompido (CRC/ISIZE)
//   -19 redirects a mais (>10) ou Location invalida
//   -20 ocupado (reentrada ou TCP ocupado por outro)
//   -21 sem rede (sem IP)        -22 ficheiro (Downloads/
//                                    cookies)  -23 estado HTTP
//                                    nao-2xx (so download)
//   -24 sem sessao (Downloads sem utilizador ligado)
// Certificado invalido NUNCA e aceite nem refeito em http.
//
// Limites honestos: HTTP/1.1 com keep-alive de UMA ligacao
// (sem pipelining, sem HTTP/2 -- ALPN oferece so http/1.1,
// como tls.S), sem proxy, sem autenticacao Basic/Digest do
// URL, corpo do pedido <=64 KiB, pedido total <=8 KiB,
// cabecalhos da resposta <=16 KiB, corpo comprimido
// <=256 KiB para descomprimir (gzip de um membro,
// CRC32+ISIZE verificados; deflate zlib ou cru), corpo
// descomprimido limitado pelo buffer do chamador.
// Convencao interna: todas as funcoes bn_*/bnet_* preservam
// x19-x28; argumentos como documentados, resto volatiles.
// ============================================================

.equ BN_E_ARG,       -1
.equ BN_E_URL,       -2
.equ BN_E_DNS,       -3
.equ BN_E_TCP,       -4
.equ BN_E_TIMEOUT,   -5
.equ BN_E_TLS,       -6
.equ BN_E_CERT_EXP,  -7
.equ BN_E_CERT_NYV,  -8
.equ BN_E_CERT_NAME, -9
.equ BN_E_CERT_CHAIN,-10
.equ BN_E_CERT_BAD,  -11
.equ BN_E_TLS_CLOCK, -12
.equ BN_E_TLS_HS,    -13
.equ BN_E_HTTP,      -14
.equ BN_E_TOOBIG,    -15
.equ BN_E_TRUNC,     -16
.equ BN_E_ENCODING,  -17
.equ BN_E_GZIP,      -18
.equ BN_E_REDIRECT,  -19
.equ BN_E_BUSY,      -20
.equ BN_E_NONET,     -21
.equ BN_E_FS,        -22
.equ BN_E_STATUS,    -23
.equ BN_E_NOSESS,    -24
.equ BN_E_CANCELLED, -25  // cancelado pelo gancho de progresso

.equ BN_URL_MAX,     1280
.equ BN_HOST_MAX,    256
.equ BN_PATH_MAX,    1024
.equ BN_HDR_CAP,     16384
.equ BN_REQ_CAP,     8192
.equ BN_RAW_CAP,     262144
.equ BN_DL_CAP,      1048576
.equ BN_MAX_REDIR,   10
.equ BN_COOKIE_N,    64
.equ BN_COOKIE_REC,  592
// registo cookie: dominio[128]@0 caminho[128]@128 nome[64]@256
// valor[256]@320 expira u64@576 flags w@584 host_only w@588
// flags: 1 secure, 2 httponly
.equ BN_CACHE_N,     8
.equ BN_CACHE_BODY,  65536
.equ BN_CACHE_REC,   66944
// registo cache: valido w@0 corpo_len w@4 expira_ms x@8
// url[1024]@16 ctype[128]@1040 etag[160]@1168 lastmod[80]@1328
// corpo[65536]@1408

// ------------------------------------------------------------
// Utilitarios (preservam x19-x28)
// ------------------------------------------------------------

// bn_strlen: x0=str -> w0 len
bn_strlen:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// bn_lower: w0=char -> w0 minuscula ASCII
bn_lower:
    cmp     w0, #'A'
    b.lt    1f
    cmp     w0, #'Z'
    b.gt    1f
    add     w0, w0, #32
1:  ret

// bn_eq_ci: x0=ptr w1=len x2=cstr -> w0=1 se iguais (ci)
bn_eq_ci:
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    3f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x2, x3]
    cbz     w5, 9f
    cmp     w4, #'A'
    b.lt    2f
    cmp     w4, #'Z'
    b.gt    2f
    add     w4, w4, #32
2:  cmp     w5, #'A'
    b.lt    4f
    cmp     w5, #'Z'
    b.gt    4f
    add     w5, w5, #32
4:  cmp     w4, w5
    b.ne    9f
    add     w3, w3, #1
    b       1b
3:  ldrb    w5, [x2, x3]
    cbnz    w5, 9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// bn_eq: x0=ptr w1=len x2=cstr -> w0=1 se iguais (exacto)
bn_eq:
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    3f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x2, x3]
    cmp     w4, w5
    b.ne    9f
    add     w3, w3, #1
    b       1b
3:  ldrb    w5, [x2, x3]
    cbnz    w5, 9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// bn_streq: x0,x1 cstr -> w0=1/0
bn_streq:
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, w4
    b.ne    9f
    cbz     w3, 8f
    add     w2, w2, #1
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// bn_copy_lim: x0=dst w1=cap(incl NUL) x2=src w3=len
// -> w0=len copiado (trunca; sempre termina NUL se cap>0)
bn_copy_lim:
    cbz     w1, 9f
    sub     w4, w1, #1              // maximo sem NUL
    cmp     w3, w4
    b.le    1f
    mov     w3, w4
1:  cmp     w3, #0
    b.le    2f
    mov     w5, #0
3:  ldrb    w6, [x2, x5]
    strb    w6, [x0, x5]
    add     w5, w5, #1
    cmp     w5, w3
    b.lt    3b
2:  strb    wzr, [x0, x3]
    mov     w0, w3
    ret
9:  mov     w0, #0
    ret

// bn_strcpy_lim: x0=dst w1=cap x2=src cstr -> w0 len
bn_strcpy_lim:
    stp     x19, x30, [sp, #-32]!
    mov     x19, x0
    str     w1, [sp, #16]
    str     x2, [sp, #24]
    mov     x0, x2
    bl      bn_strlen
    mov     w3, w0
    mov     x0, x19
    ldr     w1, [sp, #16]
    ldr     x2, [sp, #24]
    bl      bn_copy_lim
    ldp     x19, x30, [sp], #32
    ret

// --- construtor de texto (globais bn_bld_*) ---
// bn_bld_init: x0=base w1=cap
bn_bld_init:
    adrp    x2, bn_bld_base
    add     x2, x2, :lo12:bn_bld_base
    str     x0, [x2]
    adrp    x2, bn_bld_cap
    add     x2, x2, :lo12:bn_bld_cap
    str     w1, [x2]
    adrp    x2, bn_bld_len
    add     x2, x2, :lo12:bn_bld_len
    str     wzr, [x2]
    adrp    x2, bn_bld_err
    add     x2, x2, :lo12:bn_bld_err
    str     wzr, [x2]
    ret

// bn_bld_mem: x0=ptr w1=len (sem NUL; erro fica em bn_bld_err)
bn_bld_mem:
    adrp    x2, bn_bld_len
    add     x2, x2, :lo12:bn_bld_len
    ldr     w3, [x2]
    adrp    x4, bn_bld_cap
    add     x4, x4, :lo12:bn_bld_cap
    ldr     w4, [x4]
    add     w5, w3, w1
    cmp     w5, w4
    b.le    1f
    adrp    x2, bn_bld_err
    add     x2, x2, :lo12:bn_bld_err
    mov     w3, #1
    str     w3, [x2]
    ret
1:  adrp    x2, bn_bld_base
    add     x2, x2, :lo12:bn_bld_base
    ldr     x2, [x2]
    add     x2, x2, w3, uxtw        // dst
    mov     w6, #0
2:  cmp     w6, w1
    b.ge    3f
    ldrb    w7, [x0, x6]
    strb    w7, [x2, x6]
    add     w6, w6, #1
    b       2b
3:  adrp    x2, bn_bld_len
    add     x2, x2, :lo12:bn_bld_len
    str     w5, [x2]
    ret

// bn_bld_str: x0=cstr
bn_bld_str:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      bn_strlen
    mov     w1, w0
    mov     x0, x19
    bl      bn_bld_mem
    ldp     x19, x30, [sp], #16
    ret

// bn_bld_ch: w0=char
bn_bld_ch:
    sub     sp, sp, #16
    strb    w0, [sp]
    mov     x0, sp
    mov     w1, #1
    stp     x29, x30, [sp, #-16]!
    bl      bn_bld_mem
    ldp     x29, x30, [sp], #16
    add     sp, sp, #16
    ret

// bn_bld_u64: x0=valor decimal
bn_bld_u64:
    stp     x19, x30, [sp, #-48]!
    mov     x19, x0
    add     x1, sp, #47             // fim do buffer temp
    strb    wzr, [x1]
    cbnz    x19, 1f
    sub     x1, x1, #1
    mov     w2, #'0'
    strb    w2, [x1]
    b       3f
1:  cbz     x19, 3f
    mov     x2, #10
    udiv    x3, x19, x2
    msub    x4, x3, x2, x19
    add     w4, w4, #'0'
    sub     x1, x1, #1
    strb    w4, [x1]
    mov     x19, x3
    b       1b
3:  mov     x0, x1
    bl      bn_bld_str
    ldp     x19, x30, [sp], #48
    ret

// bn_bld_done: termina NUL se couber -> w0=len ou -1 se erro
bn_bld_done:
    adrp    x0, bn_bld_err
    add     x0, x0, :lo12:bn_bld_err
    ldr     w0, [x0]
    cbnz    w0, 9f
    adrp    x0, bn_bld_len
    add     x0, x0, :lo12:bn_bld_len
    ldr     w1, [x0]
    adrp    x0, bn_bld_cap
    add     x0, x0, :lo12:bn_bld_cap
    ldr     w0, [x0]
    cmp     w1, w0
    b.ge    8f                      // sem espaco p/ NUL: len=cap
    adrp    x0, bn_bld_base
    add     x0, x0, :lo12:bn_bld_base
    ldr     x0, [x0]
    strb    wzr, [x0, x1]
8:  mov     w0, w1
    ret
9:  mov     w0, #-1
    ret

// bn_parse_u32: x0=ptr w1=len -> w0=valor, w1=1 ok/0 mau
// (so digitos, pelo menos 1, teto 2^31-1)
bn_parse_u32:
    cbz     w1, 9f
    mov     w2, #0                  // valor
    mov     w3, #0                  // i
1:  cmp     w3, w1
    b.ge    8f
    ldrb    w4, [x0, x3]
    cmp     w4, #'0'
    b.lt    9f
    cmp     w4, #'9'
    b.gt    9f
    movz    w5, #52428
    movk    w5, #3276, lsl #16
    cmp     w2, w5
    b.gt    9f
    mov     w5, #10
    mul     w2, w2, w5
    sub     w4, w4, #'0'
    add     w2, w2, w4
    cmp     w2, #0
    b.lt    9f
    add     w3, w3, #1
    b       1b
8:  mov     w0, w2
    mov     w1, #1
    ret
9:  mov     w0, #0
    mov     w1, #0
    ret

// bn_trim: x0=ptr w1=len -> x0=ptr' w1=len' (espaco/tab/CR/LF)
bn_trim:
1:  cbz     w1, 3f
    ldrb    w2, [x0]
    cmp     w2, #' '
    b.eq    2f
    cmp     w2, #9
    b.eq    2f
    cmp     w2, #13
    b.eq    2f
    cmp     w2, #10
    b.ne    3f
2:  add     x0, x0, #1
    sub     w1, w1, #1
    b       1b
3:  cbz     w1, 5f
    sub     w2, w1, #1
    ldrb    w3, [x0, x2]
    cmp     w3, #' '
    b.eq    4f
    cmp     w3, #9
    b.eq    4f
    cmp     w3, #13
    b.eq    4f
    cmp     w3, #10
    b.ne    5f
4:  sub     w1, w1, #1
    b       3b
5:  ret

// bn_hexval: w0=char -> w0=0..15 ou -1
bn_hexval:
    cmp     w0, #'0'
    b.lt    9f
    cmp     w0, #'9'
    b.le    1f
    cmp     w0, #'a'
    b.lt    2f
    cmp     w0, #'f'
    b.gt    9f
    sub     w0, w0, #('a' - 10)
    ret
2:  cmp     w0, #'A'
    b.lt    9f
    cmp     w0, #'F'
    b.gt    9f
    sub     w0, w0, #('A' - 10)
    ret
1:  sub     w0, w0, #'0'
    ret
9:  mov     w0, #-1
    ret

// ------------------------------------------------------------
// URL: parse/normalizar/resolver
// ------------------------------------------------------------

// bn_path_char_ok: w0=char -> w0=1 se pode ir sem codificar
bn_path_char_ok:
    cmp     w0, #'a'
    b.lt    1f
    cmp     w0, #'z'
    b.le    8f
1:  cmp     w0, #'A'
    b.lt    2f
    cmp     w0, #'Z'
    b.le    8f
2:  cmp     w0, #'0'
    b.lt    3f
    cmp     w0, #'9'
    b.le    8f
3:  // -._~!$&'()*+,;=:@/[]  (sem '%': tratado a parte)
    adrp    x1, bn_str_path_ok
    add     x1, x1, :lo12:bn_str_path_ok
    mov     w2, #0
4:  ldrb    w3, [x1, x2]
    cbz     w3, 9f
    cmp     w3, w0
    b.eq    8f
    add     w2, w2, #1
    b       4b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// bn_encode_into_bld: x0=src (ate NUL, '?' ou '#' conforme w1:
// 0=para em ?/#, 1=para so em #) -> x0=cursor no terminador;
// codifica no construtor corrente. '%' valido fica, invalido
// vira %25. Devolve tambem w1=terminador encontrado (0/?/#).
bn_encode_into_bld:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // cursor
    mov     w20, w1                 // modo
1:  ldrb    w21, [x19]
    cbz     w21, 8f
    cmp     w21, #'#'
    b.eq    8f
    cmp     w21, #'?'
    b.ne    2f
    cbz     w20, 8f
2:  cmp     w21, #'%'
    b.ne    4f
    ldrb    w0, [x19, #1]
    cbz     w0, 5f
    bl      bn_hexval
    cmp     w0, #0
    b.lt    5f
    ldrb    w0, [x19, #2]
    cbz     w0, 5f
    bl      bn_hexval
    cmp     w0, #0
    b.lt    5f
    mov     x0, x19                 // %XX valido: copiar 3
    mov     w1, #3
    bl      bn_bld_mem
    add     x19, x19, #3
    b       1b
4:  mov     w0, w21
    bl      bn_path_char_ok
    cbz     w0, 5f
    mov     w0, w21
    bl      bn_bld_ch
    add     x19, x19, #1
    b       1b
5:  mov     w0, #'%'                // percent-codificar w21
    bl      bn_bld_ch
    lsr     w0, w21, #4
    and     w0, w0, #15
    adrp    x1, bn_str_hex
    add     x1, x1, :lo12:bn_str_hex
    ldrb    w0, [x1, x0]
    bl      bn_bld_ch
    and     w0, w21, #15
    adrp    x1, bn_str_hex
    add     x1, x1, :lo12:bn_str_hex
    ldrb    w0, [x1, x0]
    bl      bn_bld_ch
    add     x19, x19, #1
    b       1b
8:  mov     x0, x19
    mov     w1, w21
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_remove_dots: x0=src caminho absoluto (comeca '/') cstr,
// x1=dst cap BN_PATH_MAX -> w0=len ou -1 se nao couber.
// Segmentos '.' saltam, '..' sobe um nivel (sem passar da
// raiz), vazios (//) ficam, barra final fica.
bn_remove_dots:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // src
    mov     x20, x1                 // dst
    mov     w21, #0                 // i (src)
    mov     w22, #0                 // out len
bn_rd_loop:
    ldrb    w0, [x19, x21]
    cbz     w0, bn_rd_done
    cmp     w0, #'/'
    b.ne    bn_rd_done                 // nao devia acontecer
    add     w23, w21, #1            // inicio do segmento
    mov     w24, w23                // fim do segmento
1:  ldrb    w0, [x19, x24]
    cbz     w0, 2f
    cmp     w0, #'/'
    b.eq    2f
    add     w24, w24, #1
    b       1b
2:  sub     w0, w24, w23            // seg len
    cmp     w0, #1
    b.ne    3f
    ldrb    w1, [x19, x23]
    cmp     w1, #'.'
    b.ne    bn_rd_copy
    // segmento '.': se for o ultimo, garantir barra final
    ldrb    w1, [x19, x24]
    cbnz    w1, bn_rd_next
    cbz     w22, bn_rd_slash
    sub     w1, w22, #1
    ldrb    w1, [x20, x1]
    cmp     w1, #'/'
    b.eq    bn_rd_next
bn_rd_slash:
    cmp     w22, #(BN_PATH_MAX - 2)
    b.ge    bn_rd_big
    mov     w1, #'/'
    strb    w1, [x20, x22]
    add     w22, w22, #1
    b       bn_rd_next
3:  cmp     w0, #2
    b.ne    bn_rd_copy
    ldrb    w1, [x19, x23]
    cmp     w1, #'.'
    b.ne    bn_rd_copy
    ldrb    w1, [x19, #1]
    add     x1, x19, x23
    ldrb    w1, [x1, #1]
    cmp     w1, #'.'
    b.ne    bn_rd_copy
    // '..': truncar dst ate a ultima '/' (exclusive)
    cbz     w22, 4f
    sub     w1, w22, #1
5:  cbz     w1, 6f
    ldrb    w2, [x20, x1]
    cmp     w2, #'/'
    b.eq    6f
    sub     w1, w1, #1
    b       5b
6:  mov     w22, w1
4:  ldrb    w1, [x19, x24]
    cbnz    w1, bn_rd_next
    // ultimo segmento '..': barra final
    cmp     w22, #(BN_PATH_MAX - 2)
    b.ge    bn_rd_big
    mov     w1, #'/'
    strb    w1, [x20, x22]
    add     w22, w22, #1
    b       bn_rd_next
bn_rd_copy:
    // '/' + segmento
    sub     w0, w24, w23
    add     w1, w22, w0
    add     w1, w1, #1
    cmp     w1, #(BN_PATH_MAX - 1)
    b.gt    bn_rd_big
    mov     w1, #'/'
    strb    w1, [x20, x22]
    add     w22, w22, #1
    mov     w0, #0
1:  add     w1, w23, w0
    cmp     w1, w24
    b.ge    bn_rd_next
    ldrb    w2, [x19, x1]
    strb    w2, [x20, x22]
    add     w22, w22, #1
    add     w0, w0, #1
    b       1b
bn_rd_next:
    mov     w21, w24
    b       bn_rd_loop
bn_rd_done:
    cbnz    w22, 1f
    mov     w1, #'/'
    strb    w1, [x20]
    mov     w22, #1
1:  strb    wzr, [x20, x22]
    mov     w0, w22
    b       bn_rd_ret
bn_rd_big:
    mov     w0, #-1
bn_rd_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bn_host_validate: bn_host ja em minusculas -> w0=1 ok/0 mau
bn_host_validate:
    adrp    x0, bn_host
    add     x0, x0, :lo12:bn_host
    mov     w1, #0                  // i
    mov     w2, #0                  // len rotulo
    mov     w3, #1                  // so digitos/pontos?
    mov     w4, #0                  // pontos
1:  ldrb    w5, [x0, x1]
    cbz     w5, 5f
    cmp     w1, #253
    b.ge    9f
    cmp     w5, #'.'
    b.ne    2f
    cbz     w2, 9f                  // rotulo vazio (.. ou inicio)
    mov     w2, #0
    add     w4, w4, #1
    b       4f
2:  cmp     w5, #'a'
    b.lt    3f
    cmp     w5, #'z'
    b.le    6f
3:  cmp     w5, #'0'
    b.lt    7f
    cmp     w5, #'9'
    b.gt    7f
    b       4f
6:  mov     w3, #0
    b       4f
7:  cmp     w5, #'-'
    b.eq    8f
    cmp     w5, #'_'
    b.ne    9f
8:  mov     w3, #0
4:  add     w2, w2, #1
    cmp     w2, #64
    b.ge    9f
    add     w1, w1, #1
    b       1b
5:  cbz     w1, 9f
    cbz     w2, 9f                  // termina em ponto (ja tirado)
    cbz     w3, 8f
    // so digitos/pontos: tem de ser IPv4 valido (4 octetos)
    cmp     w4, #3
    b.ne    9f
    mov     w1, #0
    mov     w2, #0                  // valor octeto
    mov     w3, #0                  // digitos octeto
    mov     w4, #0                  // octetos fechados
10: ldrb    w5, [x0, x1]
    cbz     w5, 12f
    cmp     w5, #'.'
    b.ne    11f
    cbz     w3, 9f
    cmp     w2, #255
    b.gt    9f
    add     w4, w4, #1
    mov     w2, #0
    mov     w3, #0
    b       13f
11: sub     w5, w5, #'0'
    mov     w6, #10
    mul     w2, w2, w6
    add     w2, w2, w5
    add     w3, w3, #1
    cmp     w3, #3
    b.gt    9f
13: add     w1, w1, #1
    b       10b
12: cbz     w3, 9f
    cmp     w2, #255
    b.gt    9f
    cmp     w4, #3
    b.ne    9f
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// bn_parse_url: x0=url -> w0=0/BN_E_URL; preenche bn_scheme,
// bn_port, bn_host, bn_path, bn_cur_url (normalizado).
bn_parse_url:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    cbz     x0, bn_pu_err
    // limpar: tirar TAB/CR/LF, espacos nas pontas -> bn_tmp_url
    mov     x19, x0
    adrp    x20, bn_tmp_url
    add     x20, x20, :lo12:bn_tmp_url
    mov     w21, #0                 // escrito
    mov     w22, #0                 // i
1:  ldrb    w0, [x19, x22]
    cbz     w0, 2f
    cmp     w0, #9
    b.eq    3f
    cmp     w0, #13
    b.eq    3f
    cmp     w0, #10
    b.eq    3f
    cmp     w21, #(BN_URL_MAX - 1)
    b.ge    bn_pu_err
    strb    w0, [x20, x21]
    add     w21, w21, #1
3:  add     w22, w22, #1
    cmp     w22, #4096
    b.gt    bn_pu_err
    b       1b
2:  strb    wzr, [x20, x21]
    // espacos iniciais/finais
    mov     x19, x20
4:  ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    5f
    add     x19, x19, #1
    b       4b
5:  mov     x0, x19
    bl      bn_strlen
    mov     w21, w0
6:  cbz     w21, bn_pu_err
    sub     w0, w21, #1
    ldrb    w1, [x19, x0]
    cmp     w1, #' '
    b.ne    7f
    strb    wzr, [x19, x0]
    sub     w21, w21, #1
    b       6b
7:  // esquema
    cmp     w21, #8
    b.lt    bn_pu_http
    mov     x0, x19
    mov     w1, #8
    adrp    x2, bn_str_https
    add     x2, x2, :lo12:bn_str_https
    bl      bn_eq_ci
    cbz     w0, bn_pu_http
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_port
    add     x0, x0, :lo12:bn_port
    mov     w1, #443
    str     w1, [x0]
    add     x19, x19, #8
    b       bn_pu_host
bn_pu_http:
    cmp     w21, #7
    b.lt    bn_pu_err
    mov     x0, x19
    mov     w1, #7
    adrp    x2, bn_str_http
    add     x2, x2, :lo12:bn_str_http
    bl      bn_eq_ci
    cbz     w0, bn_pu_err
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    str     wzr, [x0]
    adrp    x0, bn_port
    add     x0, x0, :lo12:bn_port
    mov     w1, #80
    str     w1, [x0]
    add     x19, x19, #7
bn_pu_host:
    // host ate ':', '/', '?', '#' ou fim; minusculas
    adrp    x20, bn_host
    add     x20, x20, :lo12:bn_host
    mov     w21, #0
1:  ldrb    w0, [x19, x21]
    cbz     w0, 2f
    cmp     w0, #':'
    b.eq    2f
    cmp     w0, #'/'
    b.eq    2f
    cmp     w0, #'?'
    b.eq    2f
    cmp     w0, #'#'
    b.eq    2f
    cmp     w0, #'@'
    b.eq    bn_pu_err                  // userinfo nao suportado
    cmp     w0, #'['
    b.eq    bn_pu_err                  // IPv6 nao suportado
    cmp     w0, #0x20
    b.le    bn_pu_err
    cmp     w0, #0x7f
    b.ge    bn_pu_err                 // nao-ASCII: punycode
    cmp     w21, #254
    b.ge    bn_pu_err
    bl      bn_lower
    strb    w0, [x20, x21]
    add     w21, w21, #1
    b       1b
2:  cbz     w21, bn_pu_err
    strb    wzr, [x20, x21]
    add     x19, x19, x21
    // ponto final do host sai (exemplo.com. == exemplo.com)
    sub     w0, w21, #1
    ldrb    w1, [x20, x0]
    cmp     w1, #'.'
    b.ne    3f
    strb    wzr, [x20, x0]
3:  bl      bn_host_validate
    cbz     w0, bn_pu_err
    // porta opcional
    ldrb    w0, [x19]
    cmp     w0, #':'
    b.ne    bn_pu_path
    add     x19, x19, #1
    mov     w21, #0                 // valor
    mov     w22, #0                 // digitos
1:  ldrb    w0, [x19]
    cmp     w0, #'0'
    b.lt    2f
    cmp     w0, #'9'
    b.gt    2f
    mov     w1, #10
    mul     w21, w21, w1
    sub     w0, w0, #'0'
    add     w21, w21, w0
    movz    w1, #65535
    cmp     w21, w1
    b.gt    bn_pu_err
    add     x19, x19, #1
    add     w22, w22, #1
    b       1b
2:  cbz     w22, bn_pu_path            // "host:" = porta omissao
    cbz     w21, bn_pu_err
    adrp    x0, bn_port
    add     x0, x0, :lo12:bn_port
    str     w21, [x0]
bn_pu_path:
    // caminho -> bn_tmp_path (codificado), consulta -> bn_tmp_query
    adrp    x0, bn_tmp_path
    add     x0, x0, :lo12:bn_tmp_path
    mov     w1, #BN_PATH_MAX
    bl      bn_bld_init
    ldrb    w0, [x19]
    cmp     w0, #'/'
    b.eq    1f
    mov     w0, #'/'                // sem caminho: "/"
    bl      bn_bld_ch
    b       2f
1:  mov     x0, x19
    mov     w1, #0
    bl      bn_encode_into_bld
    mov     x19, x0
2:  bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_pu_err
    adrp    x0, bn_tmp_query
    add     x0, x0, :lo12:bn_tmp_query
    mov     w1, #BN_PATH_MAX
    bl      bn_bld_init
    ldrb    w0, [x19]
    cmp     w0, #'?'
    b.ne    3f
    mov     w0, #'?'
    bl      bn_bld_ch
    add     x19, x19, #1
    mov     x0, x19
    mov     w1, #1
    bl      bn_encode_into_bld
    mov     x19, x0
3:  bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_pu_err
    // qualquer resto tem de ser fragmento
    ldrb    w0, [x19]
    cbz     w0, 4f
    cmp     w0, #'#'
    b.ne    bn_pu_err
4:  adrp    x0, bn_tmp_path
    add     x0, x0, :lo12:bn_tmp_path
    adrp    x1, bn_tmp_path2
    add     x1, x1, :lo12:bn_tmp_path2
    bl      bn_remove_dots
    cmp     w0, #0
    b.lt    bn_pu_err
    // bn_path = caminho limpo + consulta
    adrp    x0, bn_path
    add     x0, x0, :lo12:bn_path
    mov     w1, #BN_PATH_MAX
    bl      bn_bld_init
    adrp    x0, bn_tmp_path2
    add     x0, x0, :lo12:bn_tmp_path2
    bl      bn_bld_str
    adrp    x0, bn_tmp_query
    add     x0, x0, :lo12:bn_tmp_query
    bl      bn_bld_str
    bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_pu_err
    // bn_cur_url normalizado
    adrp    x0, bn_cur_url
    add     x0, x0, :lo12:bn_cur_url
    mov     w1, #BN_URL_MAX
    bl      bn_bld_init
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    cbz     w0, 5f
    adrp    x0, bn_str_https
    add     x0, x0, :lo12:bn_str_https
    b       6f
5:  adrp    x0, bn_str_http
    add     x0, x0, :lo12:bn_str_http
6:  bl      bn_bld_str
    adrp    x0, bn_host
    add     x0, x0, :lo12:bn_host
    bl      bn_bld_str
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    adrp    x1, bn_port
    add     x1, x1, :lo12:bn_port
    ldr     w1, [x1]
    cbz     w0, 7f
    cmp     w1, #443
    b.eq    8f
    b       9f
7:  cmp     w1, #80
    b.eq    8f
9:  mov     w0, #':'
    bl      bn_bld_ch
    adrp    x0, bn_port
    add     x0, x0, :lo12:bn_port
    ldr     w0, [x0]
    uxtw    x0, w0
    bl      bn_bld_u64
8:  adrp    x0, bn_path
    add     x0, x0, :lo12:bn_path
    bl      bn_bld_str
    bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_pu_err
    mov     w0, #0
    b       bn_pu_ret
bn_pu_err:
    mov     w0, #BN_E_URL
bn_pu_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bnet_url_parse: x0=url x1=out BN_URL -> 0/BN_E_URL
bnet_url_parse:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x1
    cbz     x19, 9f
    bl      bn_parse_url
    cbnz    w0, 8f
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    str     w0, [x19]
    adrp    x0, bn_port
    add     x0, x0, :lo12:bn_port
    ldr     w0, [x0]
    str     w0, [x19, #4]
    adrp    x0, bn_host
    add     x0, x0, :lo12:bn_host
    bl      bn_strlen
    str     w0, [x19, #8]
    add     x0, x19, #16
    mov     w1, #BN_HOST_MAX
    adrp    x2, bn_host
    add     x2, x2, :lo12:bn_host
    bl      bn_strcpy_lim
    adrp    x0, bn_path
    add     x0, x0, :lo12:bn_path
    bl      bn_strlen
    str     w0, [x19, #12]
    add     x0, x19, #272
    mov     w1, #BN_PATH_MAX
    adrp    x2, bn_path
    add     x2, x2, :lo12:bn_path
    bl      bn_strcpy_lim
    mov     w0, #0
    b       8f
9:  mov     w0, #BN_E_ARG
8:  ldp     x19, x30, [sp], #16
    ret

// bnet_url_resolve: x0=base x1=ref x2=out w3=max -> len/BN_E_*
bnet_url_resolve:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x20, x1                 // ref
    mov     x21, x2                 // out
    mov     w22, w3                 // max
    cbz     x20, bn_ur_arg
    cbz     x21, bn_ur_arg
    cmp     w22, #16
    b.lt    bn_ur_arg
    bl      bn_parse_url            // base (x0 ja e base)
    cbnz    w0, bn_ur_ret
    // guardar base normalizada, caminho e origem
    adrp    x0, bn_res_baseurl
    add     x0, x0, :lo12:bn_res_baseurl
    mov     w1, #BN_URL_MAX
    adrp    x2, bn_cur_url
    add     x2, x2, :lo12:bn_cur_url
    bl      bn_strcpy_lim
    adrp    x0, bn_res_basepath
    add     x0, x0, :lo12:bn_res_basepath
    mov     w1, #BN_PATH_MAX
    adrp    x2, bn_path
    add     x2, x2, :lo12:bn_path
    bl      bn_strcpy_lim
    adrp    x0, bn_res_origin
    add     x0, x0, :lo12:bn_res_origin
    mov     w1, #320
    bl      bn_bld_init
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w23, [x0]               // esquema base
    cbz     w23, 1f
    adrp    x0, bn_str_https
    add     x0, x0, :lo12:bn_str_https
    b       2f
1:  adrp    x0, bn_str_http
    add     x0, x0, :lo12:bn_str_http
2:  bl      bn_bld_str
    adrp    x0, bn_host
    add     x0, x0, :lo12:bn_host
    bl      bn_bld_str
    adrp    x0, bn_port
    add     x0, x0, :lo12:bn_port
    ldr     w24, [x0]
    cbz     w23, 3f
    cmp     w24, #443
    b.eq    4f
    b       5f
3:  cmp     w24, #80
    b.eq    4f
5:  mov     w0, #':'
    bl      bn_bld_ch
    uxtw    x0, w24
    bl      bn_bld_u64
4:  bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_ur_big
    // ref vazia ou so fragmento: base
    ldrb    w0, [x20]
    cbz     w0, bn_ur_base
    cmp     w0, #'#'
    b.eq    bn_ur_base
    // ref tem esquema? ALPHA *(alnum + - .) ':'
    ldrb    w0, [x20]
    cmp     w0, #'a'
    b.lt    10f
    cmp     w0, #'z'
    b.le    11f
10: cmp     w0, #'A'
    b.lt    bn_ur_noscheme
    cmp     w0, #'Z'
    b.gt    bn_ur_noscheme
11: mov     w1, #1
12: ldrb    w0, [x20, x1]
    cbz     w0, bn_ur_noscheme
    cmp     w0, #':'
    b.eq    bn_ur_scheme
    cmp     w0, #'a'
    b.lt    13f
    cmp     w0, #'z'
    b.le    14f
13: cmp     w0, #'A'
    b.lt    15f
    cmp     w0, #'Z'
    b.le    14f
15: cmp     w0, #'0'
    b.lt    16f
    cmp     w0, #'9'
    b.le    14f
16: cmp     w0, #'+'
    b.eq    14f
    cmp     w0, #'-'
    b.eq    14f
    cmp     w0, #'.'
    b.ne    bn_ur_noscheme
14: add     w1, w1, #1
    cmp     w1, #32
    b.gt    bn_ur_noscheme
    b       12b
bn_ur_scheme:
    // esquema presente: so http/https (parse valida o resto)
    mov     x0, x20
    adrp    x1, bn_res_cand
    add     x1, x1, :lo12:bn_res_cand
    mov     w2, #BN_URL_MAX
    // copiar ref -> candidato (bn_strcpy_lim: dst,cap,src)
    mov     x2, x20
    mov     x0, x1
    mov     w1, #BN_URL_MAX
    bl      bn_strcpy_lim
    mov     x0, x20
    bl      bn_strlen
    cmp     w0, #(BN_URL_MAX - 1)
    b.gt    bn_ur_big
    b       bn_ur_parse_cand
bn_ur_noscheme:
    adrp    x0, bn_res_cand
    add     x0, x0, :lo12:bn_res_cand
    mov     w1, #BN_URL_MAX
    bl      bn_bld_init
    ldrb    w0, [x20]
    cmp     w0, #'/'
    b.ne    20f
    ldrb    w0, [x20, #1]
    cmp     w0, #'/'
    b.ne    21f
    // //host/caminho: esquema da base + ':' + ref
    cbz     w23, 22f
    adrp    x0, bn_str_https_slash
    add     x0, x0, :lo12:bn_str_https_slash
    b       23f
22: adrp    x0, bn_str_http_slash
    add     x0, x0, :lo12:bn_str_http_slash
23: bl      bn_bld_str
    mov     x0, x20
    bl      bn_bld_str
    b       bn_ur_cand_done
21: // /absoluto
    adrp    x0, bn_res_origin
    add     x0, x0, :lo12:bn_res_origin
    bl      bn_bld_str
    mov     x0, x20
    bl      bn_bld_str
    b       bn_ur_cand_done
20: cmp     w0, #'?'
    b.ne    24f
    // ?consulta: origem + caminho base sem consulta + ref
    adrp    x0, bn_res_origin
    add     x0, x0, :lo12:bn_res_origin
    bl      bn_bld_str
    adrp    x0, bn_res_basepath
    add     x0, x0, :lo12:bn_res_basepath
    bl      bn_bld_path_noquery
    mov     x0, x20
    bl      bn_bld_str
    b       bn_ur_cand_done
24: // relativo: origem + diretorio do caminho base + ref
    adrp    x0, bn_res_origin
    add     x0, x0, :lo12:bn_res_origin
    bl      bn_bld_str
    adrp    x0, bn_res_basepath
    add     x0, x0, :lo12:bn_res_basepath
    bl      bn_bld_dir
    mov     x0, x20
    bl      bn_bld_str
bn_ur_cand_done:
    bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_ur_big
bn_ur_parse_cand:
    adrp    x0, bn_res_cand
    add     x0, x0, :lo12:bn_res_cand
    bl      bn_parse_url
    cbnz    w0, bn_ur_ret
    adrp    x0, bn_cur_url
    add     x0, x0, :lo12:bn_cur_url
    bl      bn_strlen
    cmp     w0, w22
    b.ge    bn_ur_big                  // precisa len < max (NUL)
    mov     w23, w0
    mov     x0, x21
    mov     w1, w22
    adrp    x2, bn_cur_url
    add     x2, x2, :lo12:bn_cur_url
    bl      bn_strcpy_lim
    mov     w0, w23
    b       bn_ur_ret
bn_ur_base:
    adrp    x0, bn_res_baseurl
    add     x0, x0, :lo12:bn_res_baseurl
    bl      bn_strlen
    cmp     w0, w22
    b.ge    bn_ur_big
    mov     w23, w0
    mov     x0, x21
    mov     w1, w22
    adrp    x2, bn_res_baseurl
    add     x2, x2, :lo12:bn_res_baseurl
    bl      bn_strcpy_lim
    mov     w0, w23
    b       bn_ur_ret
bn_ur_arg:
    mov     w0, #BN_E_ARG
    b       bn_ur_ret
bn_ur_big:
    mov     w0, #BN_E_TOOBIG
bn_ur_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bn_bld_path_noquery: x0=caminho cstr; junta ate '?' (exclusive)
bn_bld_path_noquery:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    mov     w1, #0
1:  ldrb    w0, [x19, x1]
    cbz     w0, 2f
    cmp     w0, #'?'
    b.eq    2f
    add     w1, w1, #1
    b       1b
2:  mov     x0, x19
    bl      bn_bld_mem
    ldp     x19, x30, [sp], #16
    ret

// bn_bld_dir: x0=caminho cstr; junta ate a ultima '/'
// (inclusive), ignorando consulta. Sem '/' junta "/".
bn_bld_dir:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #-1                // posicao da ultima '/'
    mov     w1, #0
1:  ldrb    w0, [x19, x1]
    cbz     w0, 2f
    cmp     w0, #'?'
    b.eq    2f
    cmp     w0, #'/'
    b.ne    3f
    mov     w20, w1
3:  add     w1, w1, #1
    b       1b
2:  cmp     w20, #0
    b.lt    4f
    add     w1, w20, #1
    mov     x0, x19
    bl      bn_bld_mem
    b       5f
4:  mov     w0, #'/'
    bl      bn_bld_ch
5:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// Datas HTTP e cookies
// ------------------------------------------------------------

// bn_wall_sec: -> x0 epoch s ou -1 (sem relogio NTP)
bn_wall_sec:
    stp     x29, x30, [sp, #-16]!
    bl      wall_now_unix_ms
    cmp     x0, #0
    b.lt    9f
    mov     x1, #1000
    udiv    x0, x0, x1
    b       8f
9:  mov     x0, #-1
8:  ldp     x29, x30, [sp], #16
    ret

// bn_digits2/4: x0=ptr w1=n -> w0 valor ou -1
bn_digits:
    mov     w2, #0
    mov     w3, #0
1:  cmp     w3, w1
    b.ge    8f
    ldrb    w4, [x0, x3]
    cmp     w4, #'0'
    b.lt    9f
    cmp     w4, #'9'
    b.gt    9f
    mov     w5, #10
    mul     w2, w2, w5
    sub     w4, w4, #'0'
    add     w2, w2, w4
    add     w3, w3, #1
    b       1b
8:  mov     w0, w2
    ret
9:  mov     w0, #-1
    ret

// bn_parse_http_date: x0=ptr w1=len -> x0 epoch s ou -1.
// IMF-fixdate ("Wed, 21 Oct 2015 07:28:00 GMT") e a variante
// com '-' dos cookies ("Thu, 01-Jan-1970 00:00:01 GMT"):
// mesmos offsets. Outros formatos -> -1 (cookie vira sessao
// ou cache usa TTL omissao; nunca inventa data).
bn_parse_http_date:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    cmp     w1, #25
    b.lt    bn_hd_err
    ldrb    w0, [x19, #3]
    cmp     w0, #','
    b.ne    bn_hd_err
    add     x0, x19, #5
    mov     w1, #2
    bl      bn_digits
    cmp     w0, #0
    b.lt    bn_hd_err
    mov     w20, w0                 // dia
    // mes: 3 letras em +8
    mov     w21, #1
1:  cmp     w21, #12
    b.gt    bn_hd_err
    adrp    x0, bn_str_months
    add     x0, x0, :lo12:bn_str_months
    sub     w1, w21, #1
    mov     w2, #3
    mul     w1, w1, w2
    add     x0, x0, w1, uxtw
    add     x1, x19, #8
    ldrb    w2, [x0]
    ldrb    w3, [x1]
    cmp     w2, w3
    b.ne    2f
    ldrb    w2, [x0, #1]
    ldrb    w3, [x1, #1]
    cmp     w2, w3
    b.ne    2f
    ldrb    w2, [x0, #2]
    ldrb    w3, [x1, #2]
    cmp     w2, w3
    b.eq    3f
2:  add     w21, w21, #1
    b       1b
3:  add     x0, x19, #12
    mov     w1, #4
    bl      bn_digits
    cmp     w0, #0
    b.lt    bn_hd_err
    mov     w22, w0                 // ano
    add     x0, x19, #17
    mov     w1, #2
    bl      bn_digits
    cmp     w0, #0
    b.lt    bn_hd_err
    mov     w23, w0                 // hora
    add     x0, x19, #20
    mov     w1, #2
    bl      bn_digits
    cmp     w0, #0
    b.lt    bn_hd_err
    mov     w24, w0                 // minuto
    add     x0, x19, #23
    mov     w1, #2
    bl      bn_digits
    cmp     w0, #0
    b.lt    bn_hd_err
    mov     w25, w0                 // segundo
    cmp     w20, #1
    b.lt    bn_hd_err
    cmp     w20, #31
    b.gt    bn_hd_err
    cmp     w23, #23
    b.gt    bn_hd_err
    cmp     w24, #59
    b.gt    bn_hd_err
    cmp     w25, #60
    b.gt    bn_hd_err
    cmp     w22, #1970
    b.ge    4f
    mov     x0, #0                  // antes de 1970: expirado
    b       bn_hd_ret
4:  // dias desde 1970 (days_from_civil, Hinnant)
    mov     w26, w22
    cmp     w21, #2
    b.gt    5f
    sub     w26, w26, #1
5:  mov     w0, #400
    udiv    w1, w26, w0             // era
    mul     w2, w1, w0
    sub     w2, w26, w2             // yoe
    cmp     w21, #2
    b.gt    6f
    add     w3, w21, #9
    b       7f
6:  sub     w3, w21, #3
7:  mov     w0, #153
    mul     w3, w3, w0
    add     w3, w3, #2
    mov     w0, #5
    udiv    w3, w3, w0
    add     w3, w3, w20
    sub     w3, w3, #1              // doy
    mov     w0, #365
    mul     w4, w2, w0
    mov     w0, #4
    udiv    w5, w2, w0
    add     w4, w4, w5
    mov     w0, #100
    udiv    w5, w2, w0
    sub     w4, w4, w5
    add     w4, w4, w3              // doe
    movz    w0, #15025
    movk    w0, #2, lsl #16
    mul     w1, w1, w0
    add     w1, w1, w4
    movz    w0, #64108
    movk    w0, #10, lsl #16
    sub     w1, w1, w0              // dias desde epoch
    sxtw    x0, w1
    movz    x1, #20864
    movk    x1, #1, lsl #16
    mul     x0, x0, x1
    mov     w1, #3600
    mul     w1, w23, w1
    add     x0, x0, w1, uxtw
    mov     w1, #60
    mul     w1, w24, w1
    add     x0, x0, w1, uxtw
    add     x0, x0, w25, uxtw
    b       bn_hd_ret
bn_hd_err:
    mov     x0, #-1
bn_hd_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// bn_domain_match: x0=dominio cstr x1=host cstr -> w0=1 se
// host==dominio ou host termina em '.'+dominio (ci; ambos ja
// costumam vir em minusculas, mas compara sem caixa)
bn_domain_match:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      bn_strlen               // dominio (x0)
    mov     w2, w0                  // dlen
    mov     x0, x20
    str     w2, [sp, #24]
    bl      bn_strlen
    ldr     w2, [sp, #24]
    cmp     w0, w2
    b.lt    9f
    sub     w3, w0, w2              // offset no host
    cbz     w3, 1f
    sub     w4, w3, #1
    ldrb    w4, [x20, x4]
    cmp     w4, #'.'
    b.ne    9f
1:  add     x0, x20, w3, uxtw
    mov     w1, w2
    mov     x2, x19
    bl      bn_eq_ci
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_cookie_rec: w0=indice -> x0 ptr registo
bn_cookie_rec:
    adrp    x1, bn_cookies
    add     x1, x1, :lo12:bn_cookies
    mov     w2, #BN_COOKIE_REC
    mul     w0, w0, w2
    add     x0, x1, w0, uxtw
    ret

bnet_cookies_clear:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, bn_cookies
    add     x0, x0, :lo12:bn_cookies
    mov     w1, #0
    movz    x2, #37888
    bl      net_memset
    ldp     x29, x30, [sp], #16
    ret

bnet_cookies_count:
    mov     w0, #0
    mov     w1, #0
    adrp    x2, bn_cookies
    add     x2, x2, :lo12:bn_cookies
1:  cmp     w1, #BN_COOKIE_N
    b.ge    2f
    mov     w3, #BN_COOKIE_REC
    mul     w3, w1, w3
    ldrb    w4, [x2, x3]
    cbz     w4, 3f
    add     w0, w0, #1
3:  add     w1, w1, #1
    b       1b
2:  ret

// bn_cookie_default_path: escreve em bn_ck_path o caminho por
// omissao (RFC 6265 5.1.4) a partir de bn_path
bn_cookie_default_path:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x19, bn_path
    add     x19, x19, :lo12:bn_path
    mov     w20, #-1                // ultima '/' antes de '?'
    mov     w1, #0
1:  ldrb    w0, [x19, x1]
    cbz     w0, 2f
    cmp     w0, #'?'
    b.eq    2f
    cmp     w0, #'/'
    b.ne    3f
    mov     w20, w1
3:  add     w1, w1, #1
    b       1b
2:  cmp     w20, #0
    b.le    4f                      // sem '/' ou so a inicial
    adrp    x0, bn_ck_path
    add     x0, x0, :lo12:bn_ck_path
    mov     w1, #128
    mov     x2, x19
    mov     w3, w20                 // ate a ultima '/' exclusive
    bl      bn_copy_lim
    b       5f
4:  adrp    x0, bn_ck_path
    add     x0, x0, :lo12:bn_ck_path
    mov     w1, #'/'
    strb    w1, [x0]
    strb    wzr, [x0, #1]
5:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_cookie_store: x0=valor do cabecalho Set-Cookie, w1=len.
// Usa bn_scheme/bn_host/bn_path correntes. Ignora em silencio
// o que nao presta (como manda a RFC: cookie mau nao e erro
// da pagina), mas nunca aceita fora das regras acima.
bn_cookie_store:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // cursor
    add     x20, x0, w1, uxtw       // fim
    // omissoes
    adrp    x0, bn_ck_domain
    add     x0, x0, :lo12:bn_ck_domain
    mov     w1, #128
    adrp    x2, bn_host
    add     x2, x2, :lo12:bn_host
    bl      bn_strcpy_lim
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    str     wzr, [x0]
    adrp    x0, bn_ck_hostonly
    add     x0, x0, :lo12:bn_ck_hostonly
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_ck_expires
    add     x0, x0, :lo12:bn_ck_expires
    str     xzr, [x0]
    adrp    x0, bn_ck_maxage_seen
    add     x0, x0, :lo12:bn_ck_maxage_seen
    str     wzr, [x0]
    bl      bn_cookie_default_path
    // primeiro segmento: nome=valor
    mov     x21, x19
1:  cmp     x21, x20
    b.ge    2f
    ldrb    w0, [x21]
    cmp     w0, #';'
    b.eq    2f
    add     x21, x21, #1
    b       1b
2:  sub     x1, x21, x19            // len segmento
    mov     x0, x19
    bl      bn_trim
    mov     x22, x0                 // segmento trim
    mov     w23, w1
    // '=' dentro do segmento
    mov     w1, #0
3:  cmp     w1, w23
    b.ge    bn_ck_ret                  // sem '=': ignorar
    ldrb    w0, [x22, x1]
    cmp     w0, #'='
    b.eq    4f
    add     w1, w1, #1
    b       3b
4:  mov     w24, w1                 // posicao do '='
    mov     x0, x22
    mov     w1, w24
    bl      bn_trim                 // nome
    cbz     w1, bn_ck_ret
    cmp     w1, #63
    b.gt    bn_ck_ret
    mov     x25, x0
    mov     w26, w1
    // nome: token sem controlos/espaco/separadores
    mov     w1, #0
5:  cmp     w1, w26
    b.ge    6f
    ldrb    w0, [x25, x1]
    cmp     w0, #0x21
    b.lt    bn_ck_ret
    cmp     w0, #0x7f
    b.ge    bn_ck_ret
    cmp     w0, #'('
    b.eq    bn_ck_ret
    cmp     w0, #')'
    b.eq    bn_ck_ret
    cmp     w0, #'<'
    b.eq    bn_ck_ret
    cmp     w0, #'>'
    b.eq    bn_ck_ret
    cmp     w0, #'@'
    b.eq    bn_ck_ret
    cmp     w0, #','
    b.eq    bn_ck_ret
    cmp     w0, #';'
    b.eq    bn_ck_ret
    cmp     w0, #':'
    b.eq    bn_ck_ret
    cmp     w0, #'\\'
    b.eq    bn_ck_ret
    cmp     w0, #'"'
    b.eq    bn_ck_ret
    cmp     w0, #'['
    b.eq    bn_ck_ret
    cmp     w0, #']'
    b.eq    bn_ck_ret
    cmp     w0, #'?'
    b.eq    bn_ck_ret
    cmp     w0, #'='
    b.eq    bn_ck_ret
    cmp     w0, #'{'
    b.eq    bn_ck_ret
    cmp     w0, #'}'
    b.eq    bn_ck_ret
    add     w1, w1, #1
    b       5b
6:  adrp    x0, bn_ck_name
    add     x0, x0, :lo12:bn_ck_name
    mov     w1, #64
    mov     x2, x25
    mov     w3, w26
    bl      bn_copy_lim
    // valor: depois do '=', trim, aspas envolventes fora
    add     x0, x22, w24, uxtw
    add     x0, x0, #1
    sub     w1, w23, w24
    sub     w1, w1, #1
    bl      bn_trim
    cmp     w1, #2
    b.lt    7f
    ldrb    w2, [x0]
    cmp     w2, #'"'
    b.ne    7f
    sub     w2, w1, #1
    ldrb    w2, [x0, x2]
    cmp     w2, #'"'
    b.ne    7f
    add     x0, x0, #1
    sub     w1, w1, #2
7:  cmp     w1, #255
    b.gt    bn_ck_ret
    mov     x25, x0
    mov     w26, w1
    mov     w1, #0
8:  cmp     w1, w26
    b.ge    9f
    ldrb    w0, [x25, x1]
    cmp     w0, #0x20
    b.lt    bn_ck_ret                 // controlos/TAB: fora
    cmp     w0, #0x7f
    b.eq    bn_ck_ret
    add     w1, w1, #1
    b       8b
9:  adrp    x0, bn_ck_value
    add     x0, x0, :lo12:bn_ck_value
    mov     w1, #256
    mov     x2, x25
    mov     w3, w26
    bl      bn_copy_lim
    // atributos: segmentos separados por ';' a partir de x21
bn_ck_attr_loop:
    cmp     x21, x20
    b.ge    bn_ck_apply
    ldrb    w0, [x21]
    cmp     w0, #';'
    b.ne    bn_ck_apply
    add     x21, x21, #1
    mov     x22, x21
1:  cmp     x21, x20
    b.ge    2f
    ldrb    w0, [x21]
    cmp     w0, #';'
    b.eq    2f
    add     x21, x21, #1
    b       1b
2:  sub     x1, x21, x22
    mov     x0, x22
    bl      bn_trim
    cbz     w1, bn_ck_attr_loop
    mov     x22, x0
    mov     w23, w1
    // nome do atributo ate '=' ou fim
    mov     w24, #0
3:  cmp     w24, w23
    b.ge    4f
    ldrb    w0, [x22, x24]
    cmp     w0, #'='
    b.eq    4f
    add     w24, w24, #1
    b       3b
4:  mov     x0, x22
    mov     w1, w24
    bl      bn_trim
    mov     x25, x0                 // attr nome
    mov     w26, w1
    // attr valor (pode nao existir: x23=0,w24b... usar globais)
    adrp    x0, bn_ck_attrval
    add     x0, x0, :lo12:bn_ck_attrval
    str     xzr, [x0]
    adrp    x0, bn_ck_attrlen
    add     x0, x0, :lo12:bn_ck_attrlen
    str     wzr, [x0]
    cmp     w24, w23
    b.ge    5f
    add     x0, x22, w24, uxtw
    add     x0, x0, #1
    sub     w1, w23, w24
    sub     w1, w1, #1
    bl      bn_trim
    adrp    x2, bn_ck_attrval
    add     x2, x2, :lo12:bn_ck_attrval
    str     x0, [x2]
    adrp    x2, bn_ck_attrlen
    add     x2, x2, :lo12:bn_ck_attrlen
    str     w1, [x2]
5:  // despachar por nome (ci)
    mov     x0, x25
    mov     w1, w26
    adrp    x2, bn_str_ck_domain
    add     x2, x2, :lo12:bn_str_ck_domain
    bl      bn_eq_ci
    cbnz    w0, bn_ck_a_domain
    mov     x0, x25
    mov     w1, w26
    adrp    x2, bn_str_ck_path
    add     x2, x2, :lo12:bn_str_ck_path
    bl      bn_eq_ci
    cbnz    w0, bn_ck_a_path
    mov     x0, x25
    mov     w1, w26
    adrp    x2, bn_str_ck_secure
    add     x2, x2, :lo12:bn_str_ck_secure
    bl      bn_eq_ci
    cbnz    w0, bn_ck_a_secure
    mov     x0, x25
    mov     w1, w26
    adrp    x2, bn_str_ck_httponly
    add     x2, x2, :lo12:bn_str_ck_httponly
    bl      bn_eq_ci
    cbnz    w0, bn_ck_a_httponly
    mov     x0, x25
    mov     w1, w26
    adrp    x2, bn_str_ck_maxage
    add     x2, x2, :lo12:bn_str_ck_maxage
    bl      bn_eq_ci
    cbnz    w0, bn_ck_a_maxage
    mov     x0, x25
    mov     w1, w26
    adrp    x2, bn_str_ck_expires
    add     x2, x2, :lo12:bn_str_ck_expires
    bl      bn_eq_ci
    cbnz    w0, bn_ck_a_expires
    b       bn_ck_attr_loop             // desconhecido: ignorar
bn_ck_a_secure:
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    ldr     w1, [x0]
    orr     w1, w1, #1
    str     w1, [x0]
    b       bn_ck_attr_loop
bn_ck_a_httponly:
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    ldr     w1, [x0]
    orr     w1, w1, #2
    str     w1, [x0]
    b       bn_ck_attr_loop
bn_ck_a_path:
    adrp    x0, bn_ck_attrval
    add     x0, x0, :lo12:bn_ck_attrval
    ldr     x0, [x0]
    cbz     x0, bn_ck_attr_loop
    ldrb    w1, [x0]
    cmp     w1, #'/'
    b.ne    bn_ck_attr_loop            // Path mau: fica omissao
    adrp    x1, bn_ck_attrlen
    add     x1, x1, :lo12:bn_ck_attrlen
    ldr     w3, [x1]
    cmp     w3, #127
    b.gt    bn_ck_attr_loop
    mov     x2, x0
    adrp    x0, bn_ck_path
    add     x0, x0, :lo12:bn_ck_path
    mov     w1, #128
    bl      bn_copy_lim
    b       bn_ck_attr_loop
bn_ck_a_domain:
    adrp    x0, bn_ck_attrval
    add     x0, x0, :lo12:bn_ck_attrval
    ldr     x25, [x0]
    cbz     x25, bn_ck_attr_loop
    adrp    x0, bn_ck_attrlen
    add     x0, x0, :lo12:bn_ck_attrlen
    ldr     w26, [x0]
    cbz     w26, bn_ck_attr_loop
    ldrb    w0, [x25]
    cmp     w0, #'.'
    b.ne    1f
    add     x25, x25, #1            // ponto inicial sai
    sub     w26, w26, #1
1:  cbz     w26, bn_ck_ret
    cmp     w26, #127
    b.gt    bn_ck_ret
    // copiar minusculas p/ bn_ck_domain_tmp e validar
    adrp    x22, bn_ck_domain_tmp
    add     x22, x22, :lo12:bn_ck_domain_tmp
    mov     w1, #0
    mov     w2, #0                  // tem ponto?
2:  cmp     w1, w26
    b.ge    3f
    ldrb    w0, [x25, x1]
    cmp     w0, #0x21
    b.lt    bn_ck_ret
    cmp     w0, #0x7f
    b.ge    bn_ck_ret
    cmp     w0, #'.'
    b.ne    4f
    mov     w2, #1
4:  bl      bn_lower
    strb    w0, [x22, x1]
    add     w1, w1, #1
    b       2b
3:  strb    wzr, [x22, x26]
    str     w2, [sp, #72]           // tem ponto
    // host tem de casar com o dominio pedido
    mov     x0, x22
    adrp    x1, bn_host
    add     x1, x1, :lo12:bn_host
    bl      bn_domain_match
    cbz     w0, bn_ck_ret               // Domain alheio: recusar
    // sem ponto so se for o proprio host (anti Domain=com)
    ldr     w2, [sp, #72]
    cbnz    w2, 5f
    mov     x0, x22
    adrp    x1, bn_host
    add     x1, x1, :lo12:bn_host
    bl      bn_streq
    cbz     w0, bn_ck_ret
5:  adrp    x0, bn_ck_domain
    add     x0, x0, :lo12:bn_ck_domain
    mov     w1, #128
    mov     x2, x22
    bl      bn_strcpy_lim
    adrp    x0, bn_ck_hostonly
    add     x0, x0, :lo12:bn_ck_hostonly
    str     wzr, [x0]
    b       bn_ck_attr_loop
bn_ck_a_maxage:
    adrp    x0, bn_ck_attrval
    add     x0, x0, :lo12:bn_ck_attrval
    ldr     x25, [x0]
    cbz     x25, bn_ck_attr_loop
    adrp    x0, bn_ck_attrlen
    add     x0, x0, :lo12:bn_ck_attrlen
    ldr     w26, [x0]
    mov     w1, #0                  // sinal
    ldrb    w0, [x25]
    cmp     w0, #'-'
    b.ne    1f
    mov     w1, #1
    add     x25, x25, #1
    sub     w26, w26, #1
1:  str     w1, [sp, #72]
    mov     x0, x25
    mov     w1, w26
    bl      bn_parse_u32
    cbz     w1, bn_ck_attr_loop
    ldr     w1, [sp, #72]
    cbz     w1, 2f
    neg     w0, w0
2:  adrp    x1, bn_ck_maxage
    add     x1, x1, :lo12:bn_ck_maxage
    sxtw    x0, w0
    str     x0, [x1]
    adrp    x1, bn_ck_maxage_seen
    add     x1, x1, :lo12:bn_ck_maxage_seen
    mov     w0, #1
    str     w0, [x1]
    b       bn_ck_attr_loop
bn_ck_a_expires:
    adrp    x0, bn_ck_attrval
    add     x0, x0, :lo12:bn_ck_attrval
    ldr     x0, [x0]
    cbz     x0, bn_ck_attr_loop
    adrp    x1, bn_ck_attrlen
    add     x1, x1, :lo12:bn_ck_attrlen
    ldr     w1, [x1]
    bl      bn_parse_http_date
    cmp     x0, #0
    b.lt    bn_ck_attr_loop
    adrp    x1, bn_ck_expires
    add     x1, x1, :lo12:bn_ck_expires
    str     x0, [x1]
    b       bn_ck_attr_loop
bn_ck_apply:
    // Secure posto por http: recusar (anti injecao)
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    ldr     w0, [x0]
    tst     w0, #1
    b.eq    1f
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    cbz     w0, bn_ck_ret
1:  // prefixos __Secure- / __Host-
    adrp    x0, bn_ck_name
    add     x0, x0, :lo12:bn_ck_name
    mov     w1, #9
    adrp    x2, bn_str_ck_pfx_secure
    add     x2, x2, :lo12:bn_str_ck_pfx_secure
    bl      bn_eq_ci
    cbz     w0, 2f
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    cbz     w0, bn_ck_ret
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    ldr     w0, [x0]
    tst     w0, #1
    b.eq    bn_ck_ret
2:  adrp    x0, bn_ck_name
    add     x0, x0, :lo12:bn_ck_name
    mov     w1, #7
    adrp    x2, bn_str_ck_pfx_host
    add     x2, x2, :lo12:bn_str_ck_pfx_host
    bl      bn_eq_ci
    cbz     w0, 3f
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    cbz     w0, bn_ck_ret
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    ldr     w0, [x0]
    tst     w0, #1
    b.eq    bn_ck_ret
    adrp    x0, bn_ck_hostonly
    add     x0, x0, :lo12:bn_ck_hostonly
    ldr     w0, [x0]
    cbz     w0, bn_ck_ret
    adrp    x0, bn_ck_path
    add     x0, x0, :lo12:bn_ck_path
    ldrb    w1, [x0]
    cmp     w1, #'/'
    b.ne    bn_ck_ret
    ldrb    w1, [x0, #1]
    cbnz    w1, bn_ck_ret
3:  // Max-Age manda sobre Expires
    adrp    x0, bn_ck_maxage_seen
    add     x0, x0, :lo12:bn_ck_maxage_seen
    ldr     w0, [x0]
    cbz     w0, bn_ck_expiry_check
    bl      bn_wall_sec
    mov     x21, x0                 // agora ou -1
    adrp    x0, bn_ck_maxage
    add     x0, x0, :lo12:bn_ck_maxage
    ldr     x22, [x0]
    cmp     x22, #0
    b.le    4f
    cmp     x21, #0
    b.lt    5f
    add     x22, x21, x22
    b       6f
5:  movz    x22, #16767      // sentinela sem relogio
    movk    x22, #65524, lsl #16
    movk    x22, #58, lsl #32
    b       6f
4:  mov     x22, #1                 // <=0: expirado ja
6:  adrp    x0, bn_ck_expires
    add     x0, x0, :lo12:bn_ck_expires
    str     x22, [x0]
bn_ck_expiry_check:
    // procurar registo igual (dominio+caminho+nome)
    mov     w21, #0                 // indice
    mov     w22, #-1                // igual
    mov     w23, #-1                // livre
1:  cmp     w21, #BN_COOKIE_N
    b.ge    2f
    mov     w0, w21
    bl      bn_cookie_rec
    mov     x24, x0
    ldrb    w0, [x24]
    cbnz    w0, 3f
    cmp     w23, #0
    b.ge    7f
    mov     w23, w21
    b       7f
3:  mov     x0, x24
    adrp    x1, bn_ck_domain
    add     x1, x1, :lo12:bn_ck_domain
    bl      bn_streq
    cbz     w0, 7f
    add     x0, x24, #128
    adrp    x1, bn_ck_path
    add     x1, x1, :lo12:bn_ck_path
    bl      bn_streq
    cbz     w0, 7f
    add     x0, x24, #256
    adrp    x1, bn_ck_name
    add     x1, x1, :lo12:bn_ck_name
    bl      bn_streq
    cbz     w0, 7f
    mov     w22, w21
7:  add     w21, w21, #1
    b       1b
2:  // expirado? apagar o igual e nao guardar
    adrp    x0, bn_ck_expires
    add     x0, x0, :lo12:bn_ck_expires
    ldr     x24, [x0]
    cbz     x24, bn_ck_save
    bl      bn_wall_sec
    cmp     x0, #0
    b.lt    bn_ck_save                 // sem relogio: guardar
    cmp     x24, x0
    b.gt    bn_ck_save
    cmp     w22, #0
    b.lt    bn_ck_ret
    mov     w0, w22
    bl      bn_cookie_rec
    strb    wzr, [x0]
    b       bn_ck_ret
bn_ck_save:
    cmp     w22, #0
    b.ge    1f
    cmp     w23, #0
    b.ge    2f
    // jar cheio: expulsar em rotacao
    adrp    x0, bn_ck_evict
    add     x0, x0, :lo12:bn_ck_evict
    ldr     w22, [x0]
    add     w1, w22, #1
    and     w1, w1, #(BN_COOKIE_N - 1)
    str     w1, [x0]
    b       1f
2:  mov     w22, w23
1:  mov     w0, w22
    bl      bn_cookie_rec
    mov     x24, x0
    mov     x0, x24
    mov     w1, #0
    mov     x2, #BN_COOKIE_REC
    bl      net_memset
    mov     x0, x24
    mov     w1, #128
    adrp    x2, bn_ck_domain
    add     x2, x2, :lo12:bn_ck_domain
    bl      bn_strcpy_lim
    add     x0, x24, #128
    mov     w1, #128
    adrp    x2, bn_ck_path
    add     x2, x2, :lo12:bn_ck_path
    bl      bn_strcpy_lim
    add     x0, x24, #256
    mov     w1, #64
    adrp    x2, bn_ck_name
    add     x2, x2, :lo12:bn_ck_name
    bl      bn_strcpy_lim
    add     x0, x24, #320
    mov     w1, #256
    adrp    x2, bn_ck_value
    add     x2, x2, :lo12:bn_ck_value
    bl      bn_strcpy_lim
    adrp    x0, bn_ck_expires
    add     x0, x0, :lo12:bn_ck_expires
    ldr     x0, [x0]
    str     x0, [x24, #576]
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    ldr     w0, [x0]
    str     w0, [x24, #584]
    adrp    x0, bn_ck_hostonly
    add     x0, x0, :lo12:bn_ck_hostonly
    ldr     w0, [x0]
    str     w0, [x24, #588]
bn_ck_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bn_cookie_path_match: x0=caminho cookie cstr -> w0=1 se casa
// com bn_path (sem consulta), RFC 6265 5.1.4
bn_cookie_path_match:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      bn_strlen
    mov     w20, w0                 // clen
    adrp    x0, bn_path
    add     x0, x0, :lo12:bn_path
    mov     w1, #0                  // plen sem consulta
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    cmp     w2, #'?'
    b.eq    2f
    add     w1, w1, #1
    b       1b
2:  cmp     w20, w1
    b.gt    9f
    // prefixo igual?
    mov     w2, #0
    adrp    x3, bn_path
    add     x3, x3, :lo12:bn_path
3:  cmp     w2, w20
    b.ge    4f
    ldrb    w4, [x19, x2]
    ldrb    w5, [x3, x2]
    cmp     w4, w5
    b.ne    9f
    add     w2, w2, #1
    b       3b
4:  cmp     w20, w1
    b.eq    8f                      // igual
    sub     w2, w20, #1
    ldrb    w2, [x19, x2]
    cmp     w2, #'/'
    b.eq    8f                      // cookie termina em '/'
    ldrb    w2, [x3, x20]
    cmp     w2, #'/'
    b.ne    9f
8:  mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_cookies_build_header: junta "Cookie: ...\r\n" ao
// construtor se houver cookies aplicaveis a bn_scheme/host/
// path. Ordem: caminho mais longo primeiro. -> w0=n enviados
bn_cookies_build_header:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // limpar marcas de enviado
    adrp    x0, bn_ck_sent
    add     x0, x0, :lo12:bn_ck_sent
    mov     w1, #0
    mov     x2, #BN_COOKIE_N
    bl      net_memset
    bl      bn_wall_sec
    mov     x24, x0                 // agora ou -1
    mov     w19, #0                 // enviados
    adrp    x0, bn_bld_len
    add     x0, x0, :lo12:bn_bld_len
    ldr     w20, [x0]               // len inicial do pedido
bn_ckb_loop:
    mov     w21, #-1                // melhor indice
    mov     w22, #-1                // melhor len caminho
    mov     w23, #0                 // i
1:  cmp     w23, #BN_COOKIE_N
    b.ge    2f
    adrp    x0, bn_ck_sent
    add     x0, x0, :lo12:bn_ck_sent
    ldrb    w0, [x0, x23]
    cbnz    w0, 7f
    mov     w0, w23
    bl      bn_cookie_rec
    mov     x9, x0                  // registo (volatil ok aqui)
    ldrb    w0, [x9]
    cbz     w0, 7f
    // expirado?
    ldr     x0, [x9, #576]
    cbz     x0, 3f
    cmp     x24, #0
    b.lt    3f
    cmp     x0, x24
    b.gt    3f
    strb    wzr, [x9]               // purgar
    b       7f
3:  // secure?
    ldr     w0, [x9, #584]
    tst     w0, #1
    b.eq    4f
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    cbz     w0, 7f
4:  // dominio
    ldr     w0, [x9, #588]
    cbz     w0, 5f
    mov     x0, x9
    adrp    x1, bn_host
    add     x1, x1, :lo12:bn_host
    bl      bn_streq
    cbz     w0, 7f
    b       6f
5:  mov     x0, x9
    adrp    x1, bn_host
    add     x1, x1, :lo12:bn_host
    bl      bn_domain_match
    cbz     w0, 7f
6:  mov     w0, w23
    bl      bn_cookie_rec
    add     x0, x0, #128
    str     x0, [sp, #56]
    bl      bn_cookie_path_match
    cbz     w0, 7f
    ldr     x0, [sp, #56]
    bl      bn_strlen
    cmp     w0, w22
    b.le    7f
    mov     w22, w0
    mov     w21, w23
7:  add     w23, w23, #1
    b       1b
2:  cmp     w21, #0
    b.lt    bn_ckb_done
    // teto do cabecalho Cookie: ~3800 B no pedido
    adrp    x0, bn_bld_len
    add     x0, x0, :lo12:bn_bld_len
    ldr     w0, [x0]
    sub     w0, w0, w20
    cmp     w0, #3800
    b.gt    bn_ckb_done
    adrp    x0, bn_ck_sent
    add     x0, x0, :lo12:bn_ck_sent
    mov     w1, #1
    strb    w1, [x0, x21]
    cbnz    w19, 3f
    adrp    x0, bn_str_cookie_hdr
    add     x0, x0, :lo12:bn_str_cookie_hdr
    bl      bn_bld_str
    b       4f
3:  adrp    x0, bn_str_semi_space
    add     x0, x0, :lo12:bn_str_semi_space
    bl      bn_bld_str
4:  mov     w0, w21
    bl      bn_cookie_rec
    add     x0, x0, #256
    bl      bn_bld_str               // nome
    mov     w0, #'='
    bl      bn_bld_ch
    mov     w0, w21
    bl      bn_cookie_rec
    add     x0, x0, #320
    bl      bn_bld_str               // valor
    add     w19, w19, #1
    b       bn_ckb_loop
bn_ckb_done:
    cbz     w19, 1f
    adrp    x0, bn_str_crlf
    add     x0, x0, :lo12:bn_str_crlf
    bl      bn_bld_str
1:  mov     w0, w19
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bnet_cookies_serialize: x0=out w1=max -> len/BN_E_TOOBIG
bnet_cookies_serialize:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    cbz     x0, 9f
    cmp     w1, #16
    b.lt    9f
    bl      bn_bld_init
    adrp    x0, bn_str_cook_magic
    add     x0, x0, :lo12:bn_str_cook_magic
    bl      bn_bld_str
    bl      bn_wall_sec
    mov     x22, x0
    mov     w19, #0
1:  cmp     w19, #BN_COOKIE_N
    b.ge    8f
    mov     w0, w19
    bl      bn_cookie_rec
    mov     x20, x0
    ldrb    w0, [x20]
    cbz     w0, 7f
    ldr     x21, [x20, #576]        // expira
    cbz     x21, 7f                 // sessao: nao serializa
    movz    x0, #16767
    movk    x0, #65524, lsl #16
    movk    x0, #58, lsl #32
    cmp     x21, x0
    b.eq    7f                      // sentinela sem relogio
    cmp     x22, #0
    b.lt    2f
    cmp     x21, x22
    b.le    7f                      // expirado
2:  mov     x0, x20
    bl      bn_bld_str
    mov     w0, #9
    bl      bn_bld_ch
    add     x0, x20, #128
    bl      bn_bld_str
    mov     w0, #9
    bl      bn_bld_ch
    add     x0, x20, #256
    bl      bn_bld_str
    mov     w0, #9
    bl      bn_bld_ch
    add     x0, x20, #320
    bl      bn_bld_str
    mov     w0, #9
    bl      bn_bld_ch
    ldr     w0, [x20, #584]
    uxtw    x0, w0
    bl      bn_bld_u64
    mov     w0, #9
    bl      bn_bld_ch
    mov     x0, x21
    bl      bn_bld_u64
    mov     w0, #9
    bl      bn_bld_ch
    ldr     w0, [x20, #588]
    uxtw    x0, w0
    bl      bn_bld_u64
    mov     w0, #10
    bl      bn_bld_ch
7:  add     w19, w19, #1
    b       1b
8:  bl      bn_bld_done
    cmp     w0, #0
    b.ge    6f
    mov     w0, #BN_E_TOOBIG
    b       6f
9:  mov     w0, #BN_E_ARG
6:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_ser_field: le campo ate TAB ou LF de bn_ser_ptr..bn_ser_end
// -> x0=ptr w1=len w2=separador (9/10/0 fim); avanca bn_ser_ptr
bn_ser_field:
    adrp    x0, bn_ser_ptr
    add     x0, x0, :lo12:bn_ser_ptr
    ldr     x0, [x0]
    adrp    x3, bn_ser_end
    add     x3, x3, :lo12:bn_ser_end
    ldr     x3, [x3]
    mov     w1, #0
1:  add     x4, x0, w1, uxtw
    cmp     x4, x3
    b.ge    2f
    ldrb    w2, [x4]
    cmp     w2, #9
    b.eq    3f
    cmp     w2, #10
    b.eq    3f
    cmp     w2, #13
    b.eq    3f
    add     w1, w1, #1
    b       1b
2:  mov     w2, #0
    b       4f
3:  // separador em x4; CR de CRLF consome tambem o LF
    cmp     w2, #13
    b.ne    4f
    add     x5, x4, #1
    cmp     x5, x3
    b.ge    4f
    ldrb    w5, [x5]
    cmp     w5, #10
    b.ne    4f
    mov     w2, #10
    add     x4, x4, #1
4:  add     x4, x0, w1, uxtw
    cmp     x4, x3
    b.ge    5f
    add     x4, x4, #1              // saltar separador
    cmp     w2, #10
    b.ne    5f
    // se era CRLF, x4 aponta LF: saltar tambem
    cmp     x4, x3
    b.ge    5f
    ldrb    w5, [x4]
    cmp     w5, #10
    b.ne    5f
    add     x4, x4, #1
5:  adrp    x5, bn_ser_ptr
    add     x5, x5, :lo12:bn_ser_ptr
    str     x4, [x5]
    ret

// bnet_cookies_deserialize: x0=buf w1=len -> n/BN_E_ARG
bnet_cookies_deserialize:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    cbz     x0, bn_cd_arg
    cmp     w1, #10
    b.lt    bn_cd_arg
    mov     x19, x0
    add     x20, x0, w1, uxtw
    mov     w1, #10
    adrp    x2, bn_str_cook_magic
    add     x2, x2, :lo12:bn_str_cook_magic
    bl      bn_eq                   // "PIOSCOOK1\n"
    cbz     w0, bn_cd_arg
    bl      bnet_cookies_clear
    add     x19, x19, #10
    adrp    x0, bn_ser_ptr
    add     x0, x0, :lo12:bn_ser_ptr
    str     x19, [x0]
    adrp    x0, bn_ser_end
    add     x0, x0, :lo12:bn_ser_end
    str     x20, [x0]
    bl      bn_wall_sec
    mov     x26, x0                 // agora ou -1
    mov     w25, #0                 // carregados
bn_cd_line:
    adrp    x0, bn_ser_ptr
    add     x0, x0, :lo12:bn_ser_ptr
    ldr     x0, [x0]
    cmp     x0, x20
    b.ge    bn_cd_done
    // campo 1 dominio -> bn_ck_domain
    bl      bn_ser_field
    cbz     w1, bn_cd_skip_line
    cmp     w1, #127
    b.gt    bn_cd_skip_line
    cmp     w2, #9
    b.ne    bn_cd_skip_line
    mov     x2, x0
    mov     w3, w1
    adrp    x0, bn_ck_domain
    add     x0, x0, :lo12:bn_ck_domain
    mov     w1, #128
    bl      bn_copy_lim
    // minusculas no dominio
    adrp    x0, bn_ck_domain
    add     x0, x0, :lo12:bn_ck_domain
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    cmp     w2, #0x21
    b.lt    bn_cd_skip_line
    cmp     w2, #0x7f
    b.ge    bn_cd_skip_line
    mov     w3, w2
    cmp     w3, #'A'
    b.lt    3f
    cmp     w3, #'Z'
    b.gt    3f
    add     w3, w3, #32
    strb    w3, [x0, x1]
3:  add     w1, w1, #1
    b       1b
2:  bl      bn_ser_field            // caminho
    cbz     w1, bn_cd_skip_line
    cmp     w1, #127
    b.gt    bn_cd_skip_line
    cmp     w2, #9
    b.ne    bn_cd_skip_line
    ldrb    w2, [x0]
    cmp     w2, #'/'
    b.ne    bn_cd_skip_line
    mov     x2, x0
    mov     w3, w1
    adrp    x0, bn_ck_path
    add     x0, x0, :lo12:bn_ck_path
    mov     w1, #128
    bl      bn_copy_lim
    bl      bn_ser_field            // nome
    cbz     w1, bn_cd_skip_line
    cmp     w1, #63
    b.gt    bn_cd_skip_line
    cmp     w2, #9
    b.ne    bn_cd_skip_line
    mov     x2, x0
    mov     w3, w1
    adrp    x0, bn_ck_name
    add     x0, x0, :lo12:bn_ck_name
    mov     w1, #64
    bl      bn_copy_lim
    bl      bn_ser_field            // valor (pode ser vazio)
    cmp     w1, #255
    b.gt    bn_cd_skip_line
    cmp     w2, #9
    b.ne    bn_cd_skip_line
    mov     x2, x0
    mov     w3, w1
    adrp    x0, bn_ck_value
    add     x0, x0, :lo12:bn_ck_value
    mov     w1, #256
    bl      bn_copy_lim
    bl      bn_ser_field            // flags
    cmp     w2, #9
    b.ne    bn_cd_skip_line
    bl      bn_parse_u32
    cbz     w1, bn_cd_skip_line
    and     w0, w0, #3
    adrp    x1, bn_ck_flags
    add     x1, x1, :lo12:bn_ck_flags
    str     w0, [x1]
    bl      bn_ser_field            // expira (u64 decimal)
    cmp     w2, #9
    b.ne    bn_cd_skip_line
    // parse u64 manual
    mov     x21, x0
    mov     w22, w1
    mov     x23, #0
    mov     w1, #0
    cbz     w22, bn_cd_skip_line
1:  cmp     w1, w22
    b.ge    2f
    ldrb    w2, [x21, x1]
    cmp     w2, #'0'
    b.lt    bn_cd_skip_line
    cmp     w2, #'9'
    b.gt    bn_cd_skip_line
    mov     x3, #10
    mul     x23, x23, x3
    sub     w2, w2, #'0'
    add     x23, x23, w2, uxtw
    add     w1, w1, #1
    b       1b
2:  adrp    x0, bn_ck_expires
    add     x0, x0, :lo12:bn_ck_expires
    str     x23, [x0]
    bl      bn_ser_field            // host_only (fim de linha)
    bl      bn_parse_u32
    cbz     w1, bn_cd_skip_line
    cmp     w0, #1
    b.gt    bn_cd_skip_line
    adrp    x1, bn_ck_hostonly
    add     x1, x1, :lo12:bn_ck_hostonly
    str     w0, [x1]
    // expirado?
    cbz     x23, bn_cd_line            // expira 0 nao devia vir
    cmp     x26, #0
    b.lt    3f
    cmp     x23, x26
    b.le    bn_cd_line
3:  // guardar no primeiro livre
    mov     w21, #0
1:  cmp     w21, #BN_COOKIE_N
    b.ge    bn_cd_line                 // cheio: ignorar resto
    mov     w0, w21
    bl      bn_cookie_rec
    mov     x24, x0
    ldrb    w0, [x24]
    cbz     w0, 2f
    add     w21, w21, #1
    b       1b
2:  mov     x0, x24
    mov     w1, #0
    mov     x2, #BN_COOKIE_REC
    bl      net_memset
    mov     x0, x24
    mov     w1, #128
    adrp    x2, bn_ck_domain
    add     x2, x2, :lo12:bn_ck_domain
    bl      bn_strcpy_lim
    add     x0, x24, #128
    mov     w1, #128
    adrp    x2, bn_ck_path
    add     x2, x2, :lo12:bn_ck_path
    bl      bn_strcpy_lim
    add     x0, x24, #256
    mov     w1, #64
    adrp    x2, bn_ck_name
    add     x2, x2, :lo12:bn_ck_name
    bl      bn_strcpy_lim
    add     x0, x24, #320
    mov     w1, #256
    adrp    x2, bn_ck_value
    add     x2, x2, :lo12:bn_ck_value
    bl      bn_strcpy_lim
    adrp    x0, bn_ck_expires
    add     x0, x0, :lo12:bn_ck_expires
    ldr     x0, [x0]
    str     x0, [x24, #576]
    adrp    x0, bn_ck_flags
    add     x0, x0, :lo12:bn_ck_flags
    ldr     w0, [x0]
    str     w0, [x24, #584]
    adrp    x0, bn_ck_hostonly
    add     x0, x0, :lo12:bn_ck_hostonly
    ldr     w0, [x0]
    str     w0, [x24, #588]
    add     w25, w25, #1
    b       bn_cd_line
bn_cd_skip_line:
    // avancar ate depois do proximo LF
    adrp    x0, bn_ser_ptr
    add     x0, x0, :lo12:bn_ser_ptr
    ldr     x19, [x0]
1:  cmp     x19, x20
    b.ge    bn_cd_done
    ldrb    w0, [x19]
    add     x19, x19, #1
    cmp     w0, #10
    b.ne    1b
    adrp    x0, bn_ser_ptr
    add     x0, x0, :lo12:bn_ser_ptr
    str     x19, [x0]
    b       bn_cd_line
bn_cd_done:
    mov     w0, w25
    b       bn_cd_ret
bn_cd_arg:
    mov     w0, #BN_E_ARG
bn_cd_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// bnet_cookies_save: x0=caminho -> 0/BN_E_FS
bnet_cookies_save:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    cbz     x19, 9f
    adrp    x0, bn_cookie_file_buf
    add     x0, x0, :lo12:bn_cookie_file_buf
    mov     w1, #32768
    bl      bnet_cookies_serialize
    cmp     w0, #0
    b.lt    9f
    mov     w2, w0
    mov     x0, x19
    adrp    x1, bn_cookie_file_buf
    add     x1, x1, :lo12:bn_cookie_file_buf
    bl      fs_write_path
    cbnz    w0, 9f
    mov     w0, #0
    b       8f
9:  mov     w0, #BN_E_FS
8:  ldp     x19, x30, [sp], #16
    ret

// bnet_cookies_load: x0=caminho -> 0/BN_E_FS (jar limpo se falhar)
bnet_cookies_load:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      bnet_cookies_clear
    cbz     x19, 9f
    mov     x0, x19
    adrp    x1, bn_cookie_file_buf
    add     x1, x1, :lo12:bn_cookie_file_buf
    mov     w2, #32767
    bl      fs_read_path
    cmp     w0, #0
    b.lt    9f
    mov     w1, w0
    adrp    x0, bn_cookie_file_buf
    add     x0, x0, :lo12:bn_cookie_file_buf
    bl      bnet_cookies_deserialize
    cmp     w0, #0
    b.lt    9f
    mov     w0, #0
    b       8f
9:  mov     w0, #BN_E_FS
8:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Cache em memoria
// ------------------------------------------------------------

// bn_cache_rec: w0=indice -> x0 ptr
bn_cache_rec:
    adrp    x1, bn_cache
    add     x1, x1, :lo12:bn_cache
    movz    w2, #1408
    movk    w2, #1, lsl #16
    mul     w0, w0, w2
    add     x0, x1, w0, uxtw
    ret

bnet_cache_clear:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, bn_cache
    add     x0, x0, :lo12:bn_cache
    mov     w1, #0
    movz    x2, #11264
    movk    x2, #8, lsl #16
    bl      net_memset
    ldp     x29, x30, [sp], #16
    ret

// bnet_cache_stats: x0=out (u32 acertos, falhas, entradas)
bnet_cache_stats:
    cbz     x0, 9f
    adrp    x1, bn_cache_hits
    add     x1, x1, :lo12:bn_cache_hits
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, bn_cache_misses
    add     x1, x1, :lo12:bn_cache_misses
    ldr     w1, [x1]
    str     w1, [x0, #4]
    mov     w1, #0
    mov     w2, #0
    adrp    x3, bn_cache
    add     x3, x3, :lo12:bn_cache
1:  cmp     w2, #BN_CACHE_N
    b.ge    2f
    movz    w4, #1408
    movk    w4, #1, lsl #16
    mul     w4, w2, w4
    ldr     w4, [x3, x4]
    cbz     w4, 3f
    add     w1, w1, #1
3:  add     w2, w2, #1
    b       1b
2:  str     w1, [x0, #8]
9:  ret

// bn_cache_find: x0=url -> w0 indice ou -1
bn_cache_find:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cmp     w20, #BN_CACHE_N
    b.ge    9f
    mov     w0, w20
    bl      bn_cache_rec
    ldr     w1, [x0]
    cbz     w1, 2f
    add     x0, x0, #16
    mov     x1, x19
    bl      bn_streq
    cbnz    w0, 8f
2:  add     w20, w20, #1
    b       1b
8:  mov     w0, w20
    b       7f
9:  mov     w0, #-1
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_cache_serve: w0=indice -> w0 corpo_len ou BN_E_TOOBIG.
// Preenche bn_status/ctype/final_url/from_cache.
bn_cache_serve:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      bn_cache_rec
    mov     x19, x0
    ldr     w20, [x19, #4]          // corpo_len
    adrp    x0, bn_out_cap
    add     x0, x0, :lo12:bn_out_cap
    ldr     w0, [x0]
    cmp     w20, w0
    b.gt    9f
    adrp    x0, bn_out
    add     x0, x0, :lo12:bn_out
    ldr     x0, [x0]
    add     x1, x19, #1408
    uxtw    x2, w20
    bl      net_memcpy
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    mov     w1, #200
    str     w1, [x0]
    adrp    x0, bn_ctype
    add     x0, x0, :lo12:bn_ctype
    mov     w1, #128
    add     x2, x19, #1040
    bl      bn_strcpy_lim
    adrp    x0, bn_final_url
    add     x0, x0, :lo12:bn_final_url
    mov     w1, #BN_URL_MAX
    add     x2, x19, #16
    bl      bn_strcpy_lim
    adrp    x0, bn_from_cache
    add     x0, x0, :lo12:bn_from_cache
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_hdr_len
    add     x0, x0, :lo12:bn_hdr_len
    str     wzr, [x0]
    adrp    x0, bn_hdr_buf
    add     x0, x0, :lo12:bn_hdr_buf
    strb    wzr, [x0]
    adrp    x0, bn_cache_hits
    add     x0, x0, :lo12:bn_cache_hits
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, w20
    b       8f
9:  mov     w0, #BN_E_TOOBIG
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_cache_store: guarda a resposta corrente se elegivel
// (ver cabecalho). bn_final_len = corpo em bn_out.
bn_cache_store:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, bn_is_get
    add     x0, x0, :lo12:bn_is_get
    ldr     w0, [x0]
    cbz     w0, bn_cs_ret
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    cmp     w0, #200
    b.ne    bn_cs_ret
    adrp    x0, bn_private
    add     x0, x0, :lo12:bn_private
    ldr     w0, [x0]
    cbnz    w0, bn_cs_ret
    adrp    x0, bn_req_flags
    add     x0, x0, :lo12:bn_req_flags
    ldr     w0, [x0]
    tst     w0, #1
    b.ne    bn_cs_ret
    adrp    x0, bn_extra_ptr
    add     x0, x0, :lo12:bn_extra_ptr
    ldr     x0, [x0]
    cbnz    x0, bn_cs_ret              // pedido personalizado
    adrp    x0, bn_set_cookie_seen
    add     x0, x0, :lo12:bn_set_cookie_seen
    ldr     w0, [x0]
    cbnz    w0, bn_cs_ret
    adrp    x0, bn_vary_seen
    add     x0, x0, :lo12:bn_vary_seen
    ldr     w0, [x0]
    cbnz    w0, bn_cs_ret
    adrp    x0, bn_cc_nostore
    add     x0, x0, :lo12:bn_cc_nostore
    ldr     w0, [x0]
    cbnz    w0, bn_cs_ret
    adrp    x0, bn_final_len
    add     x0, x0, :lo12:bn_final_len
    ldr     w19, [x0]
    cmp     w19, #BN_CACHE_BODY
    b.gt    bn_cs_ret
    // TTL
    adrp    x0, bn_cc_maxage
    add     x0, x0, :lo12:bn_cc_maxage
    ldr     w20, [x0]
    cmp     w20, #0
    b.ge    1f
    adrp    x0, bn_expires_ttl
    add     x0, x0, :lo12:bn_expires_ttl
    ldr     w20, [x0]
    cmp     w20, #0
    b.ge    1f
    mov     w20, #60
1:  // entrada: mesma URL, livre, expirada ou rotacao
    adrp    x0, bn_cur_url
    add     x0, x0, :lo12:bn_cur_url
    bl      bn_cache_find
    cmp     w0, #0
    b.ge    2f
    bl      net_now_ms
    mov     x21, x0                 // agora
    mov     w22, #0
3:  cmp     w22, #BN_CACHE_N
    b.ge    4f
    mov     w0, w22
    bl      bn_cache_rec
    ldr     w1, [x0]
    cbz     w1, 5f
    ldr     x1, [x0, #8]
    cmp     x21, x1
    b.ge    5f                      // expirada: reutilizar
    add     w22, w22, #1
    b       3b
5:  mov     w0, w22
    b       2f
4:  adrp    x0, bn_cache_evict
    add     x0, x0, :lo12:bn_cache_evict
    ldr     w22, [x0]
    add     w1, w22, #1
    and     w1, w1, #(BN_CACHE_N - 1)
    str     w1, [x0]
    mov     w0, w22
2:  bl      bn_cache_rec
    mov     x21, x0                 // registo
    mov     w0, #1
    str     w0, [x21]
    str     w19, [x21, #4]
    bl      net_now_ms
    mov     w1, #1000
    mul     w1, w20, w1
    add     x0, x0, w1, uxtw
    str     x0, [x21, #8]
    add     x0, x21, #16
    mov     w1, #BN_URL_MAX
    adrp    x2, bn_cur_url
    add     x2, x2, :lo12:bn_cur_url
    bl      bn_strcpy_lim
    add     x0, x21, #1040
    mov     w1, #128
    adrp    x2, bn_ctype
    add     x2, x2, :lo12:bn_ctype
    bl      bn_strcpy_lim
    add     x0, x21, #1168
    mov     w1, #160
    adrp    x2, bn_etag
    add     x2, x2, :lo12:bn_etag
    bl      bn_strcpy_lim
    add     x0, x21, #1328
    mov     w1, #80
    adrp    x2, bn_lastmod
    add     x2, x2, :lo12:bn_lastmod
    bl      bn_strcpy_lim
    add     x0, x21, #1408
    adrp    x1, bn_out
    add     x1, x1, :lo12:bn_out
    ldr     x1, [x1]
    uxtw    x2, w19
    bl      net_memcpy
bn_cs_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// Transporte: pool keep-alive sobre tcp_*/tls_*
// ------------------------------------------------------------

// bn_map_tls_error: w0=codigo tls -> w0 BN_E_* (guarda crus)
bn_map_tls_error:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    adrp    x0, bn_tls_err
    add     x0, x0, :lo12:bn_tls_err
    str     w19, [x0]
    bl      tls_last_x509_error
    adrp    x1, bn_x509_err
    add     x1, x1, :lo12:bn_x509_err
    str     w0, [x1]
    cmp     w19, #-8                // certificado
    b.ne    1f
    cmp     w0, #-3
    b.eq    10f
    cmp     w0, #-4
    b.eq    11f
    cmp     w0, #-5
    b.eq    12f
    cmp     w0, #-6
    b.eq    13f
    cmp     w0, #-7
    b.eq    13f
    mov     w0, #BN_E_CERT_BAD
    b       9f
10: mov     w0, #BN_E_CERT_EXP
    b       9f
11: mov     w0, #BN_E_CERT_NYV
    b       9f
12: mov     w0, #BN_E_CERT_NAME
    b       9f
13: mov     w0, #BN_E_CERT_CHAIN
    b       9f
1:  cmp     w19, #-5
    b.ne    2f
    mov     w0, #BN_E_TLS_CLOCK
    b       9f
2:  cmp     w19, #-3
    b.ne    3f
    mov     w0, #BN_E_TIMEOUT
    b       9f
3:  cmp     w19, #-2
    b.ne    4f
    mov     w0, #BN_E_TCP
    b       9f
4:  cmp     w19, #-15
    b.ne    5f
    mov     w0, #BN_E_URL
    b       9f
5:  cmp     w19, #-12               // alerta
    b.eq    14f
    cmp     w19, #-13               // ALPN
    b.eq    14f
    cmp     w19, #-7                // suite/grupo nao suportado
    b.eq    14f
    cmp     w19, #-14               // HRR mau
    b.eq    14f
    mov     w0, #BN_E_TLS
    b       9f
14: mov     w0, #BN_E_TLS_HS
9:  ldp     x19, x30, [sp], #16
    ret

// bn_pool_close: w0=1 abortar (RST) / 0 gracioso. Espera o
// TCP fechar (max ~500 ms) para a proxima ligacao nao bater
// em "ocupado" (tcp_close e assincrono em net.S).
bn_pool_close:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x0, bn_pool_valid
    add     x0, x0, :lo12:bn_pool_valid
    ldr     w0, [x0]
    cbz     w0, bn_pc_clear
    adrp    x0, bn_pool_tls
    add     x0, x0, :lo12:bn_pool_tls
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      tls_close               // close_notify + tcp_close
    b       2f
1:  cbz     w19, 3f
    bl      tcp_abort
    b       bn_pc_clear
3:  bl      tcp_close
2:  mov     w20, #0
4:  adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, bn_pc_clear
    cmp     w20, #100
    b.ge    5f
    bl      net_poll
    mov     x0, #5
    bl      delay_ms
    add     w20, w20, #1
    b       4b
5:  bl      tcp_abort               // nao fechou: forcar
bn_pc_clear:
    adrp    x0, bn_pool_valid
    add     x0, x0, :lo12:bn_pool_valid
    str     wzr, [x0]
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    str     wzr, [x0]
    adrp    x0, bn_rx_len
    add     x0, x0, :lo12:bn_rx_len
    str     wzr, [x0]
    adrp    x0, bn_rx_eof
    add     x0, x0, :lo12:bn_rx_eof
    str     wzr, [x0]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

bnet_close:
    stp     x29, x30, [sp, #-16]!
    mov     w0, #0
    bl      bn_pool_close
    ldp     x29, x30, [sp], #16
    ret

// bn_deadline_passed: -> w0=1 se passou bn_deadline
bn_deadline_passed:
    stp     x29, x30, [sp, #-16]!
    bl      net_now_ms
    adrp    x1, bn_deadline
    add     x1, x1, :lo12:bn_deadline
    ldr     x1, [x1]
    cmp     x0, x1
    b.ge    1f
    mov     w0, #0
    b       2f
1:  mov     w0, #1
2:  ldp     x29, x30, [sp], #16
    ret

// bn_connect: liga (ou reutiliza pool) a bn_scheme/host/port
// -> w0=0 ou BN_E_*; bn_reused diz se veio do pool
bn_connect:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, bn_reused
    add     x0, x0, :lo12:bn_reused
    str     wzr, [x0]
    adrp    x0, bn_pool_valid
    add     x0, x0, :lo12:bn_pool_valid
    ldr     w0, [x0]
    cbz     w0, bn_cn_new
    // mesmo destino?
    adrp    x0, bn_pool_scheme
    add     x0, x0, :lo12:bn_pool_scheme
    ldr     w0, [x0]
    adrp    x1, bn_scheme
    add     x1, x1, :lo12:bn_scheme
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    bn_cn_close_old
    adrp    x0, bn_pool_port
    add     x0, x0, :lo12:bn_pool_port
    ldr     w0, [x0]
    adrp    x1, bn_port
    add     x1, x1, :lo12:bn_port
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    bn_cn_close_old
    adrp    x0, bn_pool_host
    add     x0, x0, :lo12:bn_pool_host
    adrp    x1, bn_host
    add     x1, x1, :lo12:bn_host
    bl      bn_streq
    cbz     w0, bn_cn_close_old
    // ainda viva?
    adrp    x0, bn_pool_tls
    add     x0, x0, :lo12:bn_pool_tls
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      tls_get_state
    cmp     w0, #2
    b.ne    bn_cn_close_old
    b       bn_cn_reuse
1:  adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    bn_cn_close_old
    adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof
    ldr     w0, [x0]
    cbnz    w0, bn_cn_close_old
bn_cn_reuse:
    adrp    x0, bn_reused
    add     x0, x0, :lo12:bn_reused
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_resp_started
    add     x0, x0, :lo12:bn_resp_started
    str     wzr, [x0]
    mov     w0, #0
    b       bn_cn_ret
bn_cn_close_old:
    mov     w0, #0
    bl      bn_pool_close
bn_cn_new:
    adrp    x0, bn_host
    add     x0, x0, :lo12:bn_host
    adrp    x1, bn_ip
    add     x1, x1, :lo12:bn_ip
    bl      net_resolve
    cbz     w0, 2f
    cmp     w0, #2
    b.eq    bn_cn_nonet
    cmp     w0, #7
    b.eq    bn_cn_busy
    cmp     w0, #1
    b.eq    bn_cn_url
    mov     w0, #BN_E_DNS
    b       bn_cn_ret
bn_cn_nonet:
    mov     w0, #BN_E_NONET
    b       bn_cn_ret
bn_cn_busy:
    mov     w0, #BN_E_BUSY
    b       bn_cn_ret
bn_cn_url:
    mov     w0, #BN_E_URL
    b       bn_cn_ret
2:  adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w19, [x0]               // 1=https
    cbz     w19, bn_cn_tcp
    adrp    x0, bn_str_http11
    add     x0, x0, :lo12:bn_str_http11
    mov     x1, #8
    bl      tls_set_alpn
    adrp    x0, bn_host
    add     x0, x0, :lo12:bn_host
    bl      bn_strlen
    mov     x3, x0
    adrp    x0, bn_ip
    add     x0, x0, :lo12:bn_ip
    adrp    x1, bn_port
    add     x1, x1, :lo12:bn_port
    ldr     w1, [x1]
    adrp    x2, bn_host
    add     x2, x2, :lo12:bn_host
    bl      tls_connect
    cbz     w0, bn_cn_ok
    bl      bn_map_tls_error
    b       bn_cn_ret
bn_cn_tcp:
    adrp    x0, bn_ip
    add     x0, x0, :lo12:bn_ip
    adrp    x1, bn_port
    add     x1, x1, :lo12:bn_port
    ldr     w1, [x1]
    bl      tcp_connect
    cmp     w0, #1
    b.eq    bn_cn_busy
    cmp     w0, #2
    b.eq    bn_cn_nonet
    cbnz    w0, bn_cn_url
1:  bl      net_poll
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    bn_cn_ok
    adrp    x0, tcp_err
    add     x0, x0, :lo12:tcp_err
    ldr     w0, [x0]
    cbnz    w0, bn_cn_tcp_err
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, bn_cn_tcp_err
    bl      bn_deadline_passed
    cbnz    w0, bn_cn_timeout
    mov     x0, #2
    bl      delay_ms
    b       1b
bn_cn_tcp_err:
    bl      tcp_abort
    mov     w0, #BN_E_TCP
    b       bn_cn_ret
bn_cn_timeout:
    bl      tcp_abort
    mov     w0, #BN_E_TIMEOUT
    b       bn_cn_ret
bn_cn_ok:
    adrp    x0, bn_pool_valid
    add     x0, x0, :lo12:bn_pool_valid
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_pool_scheme
    add     x0, x0, :lo12:bn_pool_scheme
    str     w19, [x0]
    adrp    x0, bn_pool_tls
    add     x0, x0, :lo12:bn_pool_tls
    str     w19, [x0]
    adrp    x0, bn_port
    add     x0, x0, :lo12:bn_port
    ldr     w1, [x0]
    adrp    x0, bn_pool_port
    add     x0, x0, :lo12:bn_pool_port
    str     w1, [x0]
    adrp    x0, bn_pool_host
    add     x0, x0, :lo12:bn_pool_host
    mov     w1, #BN_HOST_MAX
    adrp    x2, bn_host
    add     x2, x2, :lo12:bn_host
    bl      bn_strcpy_lim
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    str     wzr, [x0]
    adrp    x0, bn_rx_len
    add     x0, x0, :lo12:bn_rx_len
    str     wzr, [x0]
    adrp    x0, bn_rx_eof
    add     x0, x0, :lo12:bn_rx_eof
    str     wzr, [x0]
    adrp    x0, bn_rx_clean
    add     x0, x0, :lo12:bn_rx_clean
    str     wzr, [x0]
    adrp    x0, bn_resp_started
    add     x0, x0, :lo12:bn_resp_started
    str     wzr, [x0]
    mov     w0, #0
bn_cn_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_send_all: x0=buf w1=len -> 0/BN_E_*
bn_send_all:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0                 // enviado
1:  cmp     w21, w20
    b.ge    8f
    add     x0, x19, w21, uxtw
    sub     w1, w20, w21
    adrp    x2, bn_pool_tls
    add     x2, x2, :lo12:bn_pool_tls
    ldr     w2, [x2]
    cbz     w2, 2f
    bl      tls_send
    cmp     w0, #0
    b.gt    3f
    b.lt    4f
    b       5f
2:  bl      tcp_send
    cmp     w0, #0
    b.gt    3f
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    6f
    b       5f
3:  add     w21, w21, w0
    b       1b
4:  bl      tls_last_error
    cbz     w0, 7f
    bl      bn_map_tls_error
    b       9f
7:  mov     w0, #BN_E_TLS
    b       9f
6:  mov     w0, #BN_E_TCP
    b       9f
5:  bl      net_poll
    bl      bn_deadline_passed
    cbnz    w0, 10f
    mov     x0, #2
    bl      delay_ms
    b       1b
10: mov     w0, #BN_E_TIMEOUT
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// Leitor em fluxo (buffer bn_rx_buf sobre tcp/tls)
// ------------------------------------------------------------

// bn_rx_fill: -> w0=1 dados, 0 EOF, <0 BN_E_*
// bn_rx_clean=1 se fecho limpo (FIN ou close_notify)
bn_rx_fill:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    ldr     w0, [x0]
    adrp    x1, bn_rx_len
    add     x1, x1, :lo12:bn_rx_len
    ldr     w1, [x1]
    cmp     w0, w1
    b.lt    bn_rf_data
    adrp    x0, bn_rx_eof
    add     x0, x0, :lo12:bn_rx_eof
    ldr     w0, [x0]
    cbnz    w0, bn_rf_eof
bn_rf_loop:
    bl      net_poll
    adrp    x0, bn_rx_buf
    add     x0, x0, :lo12:bn_rx_buf
    mov     w1, #8192
    adrp    x2, bn_pool_tls
    add     x2, x2, :lo12:bn_pool_tls
    ldr     w2, [x2]
    cbz     w2, bn_rf_tcp
    bl      tls_recv
    cmp     w0, #0
    b.gt    bn_rf_got
    b.lt    bn_rf_tls_err
    b       bn_rf_wait
bn_rf_tcp:
    bl      tcp_recv
    cmp     w0, #0
    b.gt    bn_rf_got
    adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof
    ldr     w0, [x0]
    cbnz    w0, bn_rf_eof_clean
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, bn_rf_eof_clean
    b       bn_rf_wait
bn_rf_tls_err:
    bl      tls_last_error
    cbz     w0, bn_rf_eof_clean        // close_notify
    cmp     w0, #-17
    b.eq    bn_rf_eof_unclean          // EOF sem close_notify
    bl      bn_map_tls_error
    b       bn_rf_ret
bn_rf_wait:
    adrp    x0, bn_wait_n
    add     x0, x0, :lo12:bn_wait_n
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    and     w1, w1, #31
    cbnz    w1, 1f
    adrp    x1, bnet_progress_hook
    add     x1, x1, :lo12:bnet_progress_hook
    ldr     x1, [x1]
    cbz     x1, 1f
    adrp    x0, bnet_progress_total
    add     x0, x0, :lo12:bnet_progress_total
    ldr     w0, [x0]
    blr     x1
    cbz     w0, 1f
    bl      bnet_close
    mov     w0, #BN_E_CANCELLED
    b       bn_rf_ret
1:  bl      bn_deadline_passed
    cbnz    w0, bn_rf_timeout
    mov     x0, #2
    bl      delay_ms
    b       bn_rf_loop
bn_rf_timeout:
    mov     w0, #BN_E_TIMEOUT
    b       bn_rf_ret
bn_rf_cancel:
    ldr     w0, [sp], #16
    bl      bnet_close
    mov     w0, #BN_E_CANCELLED
    b       bn_rf_ret
bn_rf_got:
    adrp    x1, bnet_progress_total
    add     x1, x1, :lo12:bnet_progress_total
    ldr     w2, [x1]
    add     w2, w2, w0
    str     w2, [x1]
    str     w0, [sp, #-16]!
    adrp    x1, bnet_progress_hook
    add     x1, x1, :lo12:bnet_progress_hook
    ldr     x1, [x1]
    cbz     x1, 1f
    mov     w0, w2
    blr     x1
    cbnz    w0, bn_rf_cancel
1:  ldr     w0, [sp], #16
    adrp    x1, bn_rx_len
    add     x1, x1, :lo12:bn_rx_len
    str     w0, [x1]
    adrp    x1, bn_rx_pos
    add     x1, x1, :lo12:bn_rx_pos
    str     wzr, [x1]
    adrp    x1, bn_resp_started
    add     x1, x1, :lo12:bn_resp_started
    mov     w2, #1
    str     w2, [x1]
bn_rf_data:
    mov     w0, #1
    b       bn_rf_ret
bn_rf_eof_clean:
    adrp    x0, bn_rx_clean
    add     x0, x0, :lo12:bn_rx_clean
    mov     w1, #1
    str     w1, [x0]
    b       bn_rf_eof_mark
bn_rf_eof_unclean:
    adrp    x0, bn_rx_clean
    add     x0, x0, :lo12:bn_rx_clean
    str     wzr, [x0]
bn_rf_eof_mark:
    adrp    x0, bn_rx_eof
    add     x0, x0, :lo12:bn_rx_eof
    mov     w1, #1
    str     w1, [x0]
bn_rf_eof:
    mov     w0, #0
bn_rf_ret:
    ldp     x19, x30, [sp], #16
    ret

// bn_read_byte: -> w0 byte, -1 EOF, -2 erro (bn_rx_err)
bn_read_byte:
    stp     x29, x30, [sp, #-16]!
    bl      bn_rx_fill
    cmp     w0, #0
    b.eq    1f
    b.lt    2f
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    ldr     w1, [x0]
    adrp    x2, bn_rx_buf
    add     x2, x2, :lo12:bn_rx_buf
    ldrb    w3, [x2, x1]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, w3
    b       3f
1:  mov     w0, #-1
    b       3f
2:  adrp    x1, bn_rx_err
    add     x1, x1, :lo12:bn_rx_err
    str     w0, [x1]
    mov     w0, #-2
3:  ldp     x29, x30, [sp], #16
    ret

// bn_read_line: x0=dst w1=cap -> w0 len sem CRLF, ou
// -1 EOF limpo no inicio, -2 erro, -3 EOF a meio, -4 longa
bn_read_line:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0                 // len
1:  bl      bn_read_byte
    cmp     w0, #-1
    b.eq    2f
    cmp     w0, #-2
    b.eq    3f
    cmp     w0, #10
    b.eq    4f
    sub     w1, w20, #1
    cmp     w21, w1
    b.ge    5f
    strb    w0, [x19, x21]
    add     w21, w21, #1
    b       1b
2:  cbz     w21, 6f
    mov     w0, #-3
    b       9f
6:  mov     w0, #-1
    b       9f
3:  mov     w0, #-2
    b       9f
5:  mov     w0, #-4
    b       9f
4:  cbz     w21, 7f
    sub     w1, w21, #1
    ldrb    w0, [x19, x1]
    cmp     w0, #13
    b.ne    7f
    sub     w21, w21, #1
7:  strb    wzr, [x19, x21]
    mov     w0, w21
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_sink_write: x0=ptr w1=len -> 0/BN_E_TOOBIG
// Destino: bn_sink_ptr/cap/len ou descarte (bn_sink_discard)
bn_sink_write:
    adrp    x2, bn_sink_len
    add     x2, x2, :lo12:bn_sink_len
    ldr     w3, [x2]
    add     w4, w3, w1
    adrp    x5, bn_sink_cap
    add     x5, x5, :lo12:bn_sink_cap
    ldr     w5, [x5]
    cmp     w4, w5
    b.gt    9f
    adrp    x5, bn_sink_discard
    add     x5, x5, :lo12:bn_sink_discard
    ldr     w5, [x5]
    cbnz    w5, 8f
    adrp    x5, bn_sink_ptr
    add     x5, x5, :lo12:bn_sink_ptr
    ldr     x5, [x5]
    add     x5, x5, w3, uxtw
    mov     w6, #0
1:  cmp     w6, w1
    b.ge    8f
    ldrb    w7, [x0, x6]
    strb    w7, [x5, x6]
    add     w6, w6, #1
    b       1b
8:  str     w4, [x2]
    mov     w0, #0
    ret
9:  mov     w0, #BN_E_TOOBIG
    ret

// bn_read_exact_sink: w0=n -> 0/BN_E_* (EOF cedo = TRUNC)
bn_read_exact_sink:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0                 // faltam
1:  cbz     w19, 8f
    bl      bn_rx_fill
    cmp     w0, #0
    b.eq    9f
    b.lt    7f
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    ldr     w20, [x0]
    adrp    x1, bn_rx_len
    add     x1, x1, :lo12:bn_rx_len
    ldr     w1, [x1]
    sub     w2, w1, w20             // disponiveis
    cmp     w2, w19
    b.le    2f
    mov     w2, w19
2:  adrp    x0, bn_rx_buf
    add     x0, x0, :lo12:bn_rx_buf
    add     x0, x0, w20, uxtw
    mov     w1, w2
    str     w2, [sp, #24]
    bl      bn_sink_write
    cbnz    w0, 7f
    ldr     w2, [sp, #24]
    add     w20, w20, w2
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    str     w20, [x0]
    sub     w19, w19, w2
    b       1b
9:  mov     w0, #BN_E_TRUNC
    b       7f
8:  mov     w0, #0
7:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_read_eof_sink: corpo delimitado por fecho -> 0/BN_E_*
// Em https exige close_notify (senao TRUNC: nao da para
// saber se o corpo veio inteiro).
bn_read_eof_sink:
    stp     x19, x30, [sp, #-32]!
1:  bl      bn_rx_fill
    cmp     w0, #0
    b.eq    2f
    b.lt    9f
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    ldr     w19, [x0]
    adrp    x1, bn_rx_len
    add     x1, x1, :lo12:bn_rx_len
    ldr     w1, [x1]
    sub     w1, w1, w19
    adrp    x0, bn_rx_buf
    add     x0, x0, :lo12:bn_rx_buf
    add     x0, x0, w19, uxtw
    str     w1, [sp, #16]
    bl      bn_sink_write
    cbnz    w0, 9f
    ldr     w1, [sp, #16]
    add     w19, w19, w1
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    str     w19, [x0]
    b       1b
2:  adrp    x0, bn_pool_tls
    add     x0, x0, :lo12:bn_pool_tls
    ldr     w0, [x0]
    cbz     w0, 8f
    adrp    x0, bn_rx_clean
    add     x0, x0, :lo12:bn_rx_clean
    ldr     w0, [x0]
    cbz     w0, 7f
8:  mov     w0, #0
    b       9f
7:  mov     w0, #BN_E_TRUNC
9:  ldp     x19, x30, [sp], #32
    ret

// ------------------------------------------------------------
// gzip/deflate sobre md_inflate (media.S)
// ------------------------------------------------------------

// bn_decompress: bn_raw_buf/bn_raw_len + bn_encoding ->
// bn_out, bn_final_len. -> 0/BN_E_GZIP/BN_E_TOOBIG
bn_decompress:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, bn_raw_len
    add     x0, x0, :lo12:bn_raw_len
    ldr     w19, [x0]               // raw len
    adrp    x20, bn_raw_buf
    add     x20, x20, :lo12:bn_raw_buf
    adrp    x0, bn_encoding
    add     x0, x0, :lo12:bn_encoding
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    bn_dc_deflate
    // gzip: cabecalho + deflate + CRC32/ISIZE (1 membro)
    cmp     w19, #18
    b.lt    bn_dc_gzip_err
    ldrb    w0, [x20]
    cmp     w0, #0x1f
    b.ne    bn_dc_gzip_err
    ldrb    w0, [x20, #1]
    cmp     w0, #0x8b
    b.ne    bn_dc_gzip_err
    ldrb    w0, [x20, #2]
    cmp     w0, #8
    b.ne    bn_dc_gzip_err
    ldrb    w21, [x20, #3]          // flags
    mov     w22, #10                // offset dados
    tst     w21, #4                 // FEXTRA
    b.eq    1f
    add     w0, w22, #2
    cmp     w0, w19
    b.gt    bn_dc_gzip_err
    ldrb    w0, [x20, x22]
    add     w1, w22, #1
    ldrb    w1, [x20, x1]
    orr     w0, w0, w1, lsl #8
    add     w22, w22, #2
    add     w22, w22, w0
1:  tst     w21, #8                 // FNAME
    b.eq    2f
3:  cmp     w22, w19
    b.ge    bn_dc_gzip_err
    ldrb    w0, [x20, x22]
    add     w22, w22, #1
    cbnz    w0, 3b
2:  tst     w21, #16                // FCOMMENT
    b.eq    4f
5:  cmp     w22, w19
    b.ge    bn_dc_gzip_err
    ldrb    w0, [x20, x22]
    add     w22, w22, #1
    cbnz    w0, 5b
4:  tst     w21, #2                 // FHCRC
    b.eq    6f
    add     w22, w22, #2
6:  add     w0, w22, #8
    cmp     w0, w19
    b.gt    bn_dc_gzip_err
    // ISIZE (ultimos 4) contra cap antes de inflar
    sub     w23, w19, #4
    ldrb    w0, [x20, x23]
    add     w1, w23, #1
    ldrb    w1, [x20, x1]
    orr     w0, w0, w1, lsl #8
    add     w1, w23, #2
    ldrb    w1, [x20, x1]
    orr     w0, w0, w1, lsl #16
    add     w1, w23, #3
    ldrb    w1, [x20, x1]
    orr     w0, w0, w1, lsl #24
    mov     w24, w0                 // isize
    adrp    x1, bn_out_cap
    add     x1, x1, :lo12:bn_out_cap
    ldr     w1, [x1]
    cmp     w24, w1
    b.gt    bn_dc_toobig
    add     x0, x20, w22, uxtw
    sub     w1, w19, w22
    sub     w1, w1, #8
    adrp    x2, bn_out
    add     x2, x2, :lo12:bn_out
    ldr     x2, [x2]
    adrp    x3, bn_out_cap
    add     x3, x3, :lo12:bn_out_cap
    ldr     w3, [x3]
    bl      md_inflate
    cmp     w0, #0
    b.lt    bn_dc_gzip_err
    cmp     w0, w24
    b.ne    bn_dc_gzip_err
    mov     w23, w0                 // len saida
    // CRC32 do trailer
    sub     w1, w19, #8
    ldrb    w0, [x20, x1]
    add     w2, w1, #1
    ldrb    w2, [x20, x2]
    orr     w0, w0, w2, lsl #8
    add     w2, w1, #2
    ldrb    w2, [x20, x2]
    orr     w0, w0, w2, lsl #16
    add     w2, w1, #3
    ldrb    w2, [x20, x2]
    orr     w0, w0, w2, lsl #24
    mov     w24, w0                 // crc esperado
    adrp    x0, bn_out
    add     x0, x0, :lo12:bn_out
    ldr     x0, [x0]
    uxtw    x1, w23
    bl      fs4_crc32
    cmp     w0, w24
    b.ne    bn_dc_gzip_err
    adrp    x0, bn_final_len
    add     x0, x0, :lo12:bn_final_len
    str     w23, [x0]
    mov     w0, #0
    b       bn_dc_ret
bn_dc_deflate:
    cmp     w19, #2
    b.lt    bn_dc_gzip_err
    mov     w22, #0                 // offset
    ldrb    w0, [x20]
    and     w1, w0, #15
    cmp     w1, #8
    b.ne    1f
    ldrb    w1, [x20, #1]
    mov     w2, #256
    mul     w0, w0, w2
    add     w0, w0, w1
    mov     w2, #31
    udiv    w1, w0, w2
    msub    w1, w1, w2, w0
    cbnz    w1, 1f
    mov     w22, #2                 // zlib: saltar cabecalho
1:  add     x0, x20, w22, uxtw
    sub     w1, w19, w22
    adrp    x2, bn_out
    add     x2, x2, :lo12:bn_out
    ldr     x2, [x2]
    adrp    x3, bn_out_cap
    add     x3, x3, :lo12:bn_out_cap
    ldr     w3, [x3]
    bl      md_inflate
    cmp     w0, #0
    b.lt    bn_dc_gzip_err
    adrp    x1, bn_final_len
    add     x1, x1, :lo12:bn_final_len
    str     w0, [x1]
    mov     w0, #0
    b       bn_dc_ret
bn_dc_toobig:
    mov     w0, #BN_E_TOOBIG
    b       bn_dc_ret
bn_dc_gzip_err:
    mov     w0, #BN_E_GZIP
bn_dc_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Pedido e resposta HTTP/1.1
// ------------------------------------------------------------

// bn_has_token: x0=ptr w1=len x2=token cstr -> w0=1 se a
// lista separada por virgulas contem o token (ci)
bn_has_token:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    add     x20, x0, w1, uxtw
    mov     x21, x2
1:  cmp     x19, x20
    b.ge    9f
    mov     x22, x19
2:  cmp     x22, x20
    b.ge    3f
    ldrb    w0, [x22]
    cmp     w0, #','
    b.eq    3f
    add     x22, x22, #1
    b       2b
3:  sub     x1, x22, x19
    mov     x0, x19
    bl      bn_trim
    mov     x2, x21
    bl      bn_eq_ci
    cbnz    w0, 8f
    add     x19, x22, #1
    b       1b
8:  mov     w0, #1
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_no_crlf: x0=cstr -> w0=1 se sem CR/LF/controlos
bn_no_crlf:
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 8f
    cmp     w2, #0x20
    b.lt    9f
    cmp     w2, #0x7f
    b.eq    9f
    add     w1, w1, #1
    cmp     w1, #2048
    b.gt    9f
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// bn_build_request: monta bn_req_buf -> w0 len ou BN_E_*
bn_build_request:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, bn_req_buf
    add     x0, x0, :lo12:bn_req_buf
    mov     w1, #BN_REQ_CAP
    bl      bn_bld_init
    adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    bl      bn_bld_str
    mov     w0, #' '
    bl      bn_bld_ch
    adrp    x0, bn_path
    add     x0, x0, :lo12:bn_path
    bl      bn_bld_str
    adrp    x0, bn_str_http11_req
    add     x0, x0, :lo12:bn_str_http11_req
    bl      bn_bld_str               // " HTTP/1.1\r\nHost: "
    adrp    x0, bn_host
    add     x0, x0, :lo12:bn_host
    bl      bn_bld_str
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    adrp    x1, bn_port
    add     x1, x1, :lo12:bn_port
    ldr     w19, [x1]
    cbz     w0, 1f
    cmp     w19, #443
    b.eq    2f
    b       3f
1:  cmp     w19, #80
    b.eq    2f
3:  mov     w0, #':'
    bl      bn_bld_ch
    uxtw    x0, w19
    bl      bn_bld_u64
2:  adrp    x0, bn_str_req_ua
    add     x0, x0, :lo12:bn_str_req_ua
    bl      bn_bld_str               // "\r\nUser-Agent: "
    adrp    x0, bn_ua
    add     x0, x0, :lo12:bn_ua
    bl      bn_bld_str
    adrp    x0, bn_str_req_fixed
    add     x0, x0, :lo12:bn_str_req_fixed
    bl      bn_bld_str
    // Referer opcional
    adrp    x0, bn_referer_ptr
    add     x0, x0, :lo12:bn_referer_ptr
    ldr     x19, [x0]
    cbz     x19, 4f
    adrp    x0, bn_str_req_referer
    add     x0, x0, :lo12:bn_str_req_referer
    bl      bn_bld_str
    mov     x0, x19
    bl      bn_bld_str
    adrp    x0, bn_str_crlf
    add     x0, x0, :lo12:bn_str_crlf
    bl      bn_bld_str
4:  // cookies
    adrp    x0, bn_private
    add     x0, x0, :lo12:bn_private
    ldr     w0, [x0]
    cbnz    w0, 5f
    adrp    x0, bn_req_flags
    add     x0, x0, :lo12:bn_req_flags
    ldr     w0, [x0]
    tst     w0, #2
    b.ne    5f
    bl      bn_cookies_build_header
5:  // revalidacao de cache
    adrp    x0, bn_reval_active
    add     x0, x0, :lo12:bn_reval_active
    ldr     w0, [x0]
    cbz     w0, 6f
    adrp    x0, bn_cond_etag
    add     x0, x0, :lo12:bn_cond_etag
    ldrb    w0, [x0]
    cbz     w0, 7f
    adrp    x0, bn_str_req_inm
    add     x0, x0, :lo12:bn_str_req_inm
    bl      bn_bld_str
    adrp    x0, bn_cond_etag
    add     x0, x0, :lo12:bn_cond_etag
    bl      bn_bld_str
    adrp    x0, bn_str_crlf
    add     x0, x0, :lo12:bn_str_crlf
    bl      bn_bld_str
7:  adrp    x0, bn_cond_lastmod
    add     x0, x0, :lo12:bn_cond_lastmod
    ldrb    w0, [x0]
    cbz     w0, 6f
    adrp    x0, bn_str_req_ims
    add     x0, x0, :lo12:bn_str_req_ims
    bl      bn_bld_str
    adrp    x0, bn_cond_lastmod
    add     x0, x0, :lo12:bn_cond_lastmod
    bl      bn_bld_str
    adrp    x0, bn_str_crlf
    add     x0, x0, :lo12:bn_str_crlf
    bl      bn_bld_str
6:  adrp    x0, bn_req_flags
    add     x0, x0, :lo12:bn_req_flags
    ldr     w0, [x0]
    tst     w0, #4
    b.eq    8f
    adrp    x0, bn_str_req_nocache
    add     x0, x0, :lo12:bn_str_req_nocache
    bl      bn_bld_str
8:  // corpo do pedido
    adrp    x0, bn_body_len
    add     x0, x0, :lo12:bn_body_len
    ldr     w19, [x0]
    cbnz    w19, 9f
    adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    adrp    x1, bn_str_post
    add     x1, x1, :lo12:bn_str_post
    bl      bn_streq
    cbz     w0, 10f
9:  adrp    x0, bn_str_req_ctype
    add     x0, x0, :lo12:bn_str_req_ctype
    bl      bn_bld_str
    adrp    x0, bn_ctype_ptr
    add     x0, x0, :lo12:bn_ctype_ptr
    ldr     x0, [x0]
    cbnz    x0, 11f
    adrp    x0, bn_str_form_ctype
    add     x0, x0, :lo12:bn_str_form_ctype
11: bl      bn_bld_str
    adrp    x0, bn_str_req_clen
    add     x0, x0, :lo12:bn_str_req_clen
    bl      bn_bld_str
    uxtw    x0, w19
    bl      bn_bld_u64
    adrp    x0, bn_str_crlf
    add     x0, x0, :lo12:bn_str_crlf
    bl      bn_bld_str
10: // cabecalhos extra do chamador (linhas ja com CRLF)
    adrp    x0, bn_extra_ptr
    add     x0, x0, :lo12:bn_extra_ptr
    ldr     x19, [x0]
    cbz     x19, 12f
    mov     x0, x19
    bl      bn_bld_str
    mov     x0, x19
    bl      bn_strlen
    cbz     w0, 12f
    sub     w0, w0, #1
    ldrb    w0, [x19, x0]
    cmp     w0, #10
    b.eq    12f
    adrp    x0, bn_str_crlf
    add     x0, x0, :lo12:bn_str_crlf
    bl      bn_bld_str
12: adrp    x0, bn_str_crlf
    add     x0, x0, :lo12:bn_str_crlf
    bl      bn_bld_str
    bl      bn_bld_done
    cmp     w0, #0
    b.ge    13f
    mov     w0, #BN_E_TOOBIG
13: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_parse_cl: x0=ptr w1=len -> w0 valor ou -1 (aceita lista
// "5, 5" com valores iguais, como manda a RFC 9110)
bn_parse_cl:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    add     x20, x0, w1, uxtw
    mov     w21, #-1                 // valor
1:  cmp     x19, x20
    b.ge    8f
    mov     x22, x19
2:  cmp     x22, x20
    b.ge    3f
    ldrb    w0, [x22]
    cmp     w0, #','
    b.eq    3f
    add     x22, x22, #1
    b       2b
3:  sub     x1, x22, x19
    mov     x0, x19
    bl      bn_trim
    bl      bn_parse_u32
    cbz     w1, 9f
    cmp     w21, #0
    b.lt    4f
    cmp     w0, w21
    b.ne    9f
    b       5f
4:  mov     w21, w0
5:  add     x19, x22, #1
    b       1b
8:  mov     w0, w21
    b       7f
9:  mov     w0, #-1
7:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_reset_resp: campos da resposta a omissao
bn_reset_resp:
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    str     wzr, [x0]
    adrp    x0, bn_cl
    add     x0, x0, :lo12:bn_cl
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, bn_chunked
    add     x0, x0, :lo12:bn_chunked
    str     wzr, [x0]
    adrp    x0, bn_conn_close
    add     x0, x0, :lo12:bn_conn_close
    str     wzr, [x0]
    adrp    x0, bn_conn_keepalive
    add     x0, x0, :lo12:bn_conn_keepalive
    str     wzr, [x0]
    adrp    x0, bn_encoding
    add     x0, x0, :lo12:bn_encoding
    str     wzr, [x0]
    adrp    x0, bn_set_cookie_seen
    add     x0, x0, :lo12:bn_set_cookie_seen
    str     wzr, [x0]
    adrp    x0, bn_vary_seen
    add     x0, x0, :lo12:bn_vary_seen
    str     wzr, [x0]
    adrp    x0, bn_cc_nostore
    add     x0, x0, :lo12:bn_cc_nostore
    str     wzr, [x0]
    adrp    x0, bn_cc_maxage
    add     x0, x0, :lo12:bn_cc_maxage
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, bn_expires_ttl
    add     x0, x0, :lo12:bn_expires_ttl
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, bn_ctype
    add     x0, x0, :lo12:bn_ctype
    strb    wzr, [x0]
    adrp    x0, bn_location
    add     x0, x0, :lo12:bn_location
    strb    wzr, [x0]
    adrp    x0, bn_disp
    add     x0, x0, :lo12:bn_disp
    strb    wzr, [x0]
    adrp    x0, bn_etag
    add     x0, x0, :lo12:bn_etag
    strb    wzr, [x0]
    adrp    x0, bn_lastmod
    add     x0, x0, :lo12:bn_lastmod
    strb    wzr, [x0]
    adrp    x0, bn_hdr_len
    add     x0, x0, :lo12:bn_hdr_len
    str     wzr, [x0]
    adrp    x0, bn_hdr_buf
    add     x0, x0, :lo12:bn_hdr_buf
    strb    wzr, [x0]
    ret

// bn_hdr_append_line: x0=linha cstr -> 0/-1 se nao couber
bn_hdr_append_line:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      bn_strlen
    mov     w20, w0
    adrp    x0, bn_hdr_len
    add     x0, x0, :lo12:bn_hdr_len
    ldr     w1, [x0]
    add     w2, w1, w20
    add     w2, w2, #2
    movz    w3, #16383
    cmp     w2, w3
    b.gt    9f
    adrp    x0, bn_hdr_buf
    add     x0, x0, :lo12:bn_hdr_buf
    add     x0, x0, w1, uxtw
    mov     x1, x19
    uxtw    x2, w20
    bl      net_memcpy
    adrp    x0, bn_hdr_len
    add     x0, x0, :lo12:bn_hdr_len
    ldr     w1, [x0]
    add     w1, w1, w20
    adrp    x2, bn_hdr_buf
    add     x2, x2, :lo12:bn_hdr_buf
    mov     w3, #13
    strb    w3, [x2, x1]
    add     w1, w1, #1
    mov     w3, #10
    strb    w3, [x2, x1]
    add     w1, w1, #1
    strb    wzr, [x2, x1]
    str     w1, [x0]
    mov     w0, #0
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bn_parse_cache_control: x0=ptr w1=len
bn_parse_cache_control:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    add     x20, x0, w1, uxtw
1:  cmp     x19, x20
    b.ge    9f
    mov     x21, x19
2:  cmp     x21, x20
    b.ge    3f
    ldrb    w0, [x21]
    cmp     w0, #','
    b.eq    3f
    add     x21, x21, #1
    b       2b
3:  sub     x1, x21, x19
    mov     x0, x19
    bl      bn_trim
    mov     x22, x0
    mov     w23, w1
    // token ate '='
    mov     w24, #0
4:  cmp     w24, w23
    b.ge    5f
    ldrb    w0, [x22, x24]
    cmp     w0, #'='
    b.eq    5f
    add     w24, w24, #1
    b       4b
5:  mov     x0, x22
    mov     w1, w24
    adrp    x2, bn_str_cc_nostore
    add     x2, x2, :lo12:bn_str_cc_nostore
    bl      bn_eq_ci
    cbnz    w0, 10f
    mov     x0, x22
    mov     w1, w24
    adrp    x2, bn_str_cc_nocache
    add     x2, x2, :lo12:bn_str_cc_nocache
    bl      bn_eq_ci
    cbnz    w0, 10f
    mov     x0, x22
    mov     w1, w24
    adrp    x2, bn_str_cc_private
    add     x2, x2, :lo12:bn_str_cc_private
    bl      bn_eq_ci
    cbnz    w0, 10f
    mov     x0, x22
    mov     w1, w24
    adrp    x2, bn_str_cc_maxage
    add     x2, x2, :lo12:bn_str_cc_maxage
    bl      bn_eq_ci
    cbz     w0, 11f
    cmp     w24, w23
    b.ge    11f
    add     x0, x22, w24, uxtw
    add     x0, x0, #1
    sub     w1, w23, w24
    sub     w1, w1, #1
    bl      bn_trim
    // aspas opcionais a volta do numero
    cmp     w1, #2
    b.lt    6f
    ldrb    w2, [x0]
    cmp     w2, #'"'
    b.ne    6f
    add     x0, x0, #1
    sub     w1, w1, #2
6:  bl      bn_parse_u32
    cbz     w1, 11f
    adrp    x1, bn_cc_maxage
    add     x1, x1, :lo12:bn_cc_maxage
    str     w0, [x1]
    b       11f
10: adrp    x0, bn_cc_nostore
    add     x0, x0, :lo12:bn_cc_nostore
    mov     w1, #1
    str     w1, [x0]
11: add     x19, x21, #1
    b       1b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bn_parse_resp_headers: interpreta bn_hdr_buf (sem a linha
// de estado) -> 0/BN_E_HTTP/BN_E_TOOBIG
bn_parse_resp_headers:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x19, bn_hdr_buf
    add     x19, x19, :lo12:bn_hdr_buf
    // saltar linha de estado
1:  ldrb    w0, [x19]
    cbz     w0, bn_ph_done
    add     x19, x19, #1
    cmp     w0, #10
    b.ne    1b
bn_ph_line:
    ldrb    w0, [x19]
    cbz     w0, bn_ph_done
    cmp     w0, #13
    b.eq    bn_ph_done
    cmp     w0, #10
    b.eq    bn_ph_done
    mov     x20, x19                // fim da linha
2:  ldrb    w0, [x20]
    cbz     w0, 3f
    cmp     w0, #13
    b.eq    3f
    cmp     w0, #10
    b.eq    3f
    add     x20, x20, #1
    b       2b
3:  mov     x21, x20                // proxima linha
4:  ldrb    w0, [x21]
    cbz     w0, 5f
    add     x21, x21, #1
    cmp     w0, #10
    b.ne    4b
5:  // obs-fold / linha sem ':': ignorar
    ldrb    w0, [x19]
    cmp     w0, #' '
    b.eq    bn_ph_next
    cmp     w0, #9
    b.eq    bn_ph_next
    mov     x22, x19                // ':' 
6:  cmp     x22, x20
    b.ge    bn_ph_next
    ldrb    w0, [x22]
    cmp     w0, #':'
    b.eq    7f
    add     x22, x22, #1
    b       6b
7:  sub     x23, x22, x19           // nome len
    mov     x0, x19
    mov     w1, w23
    bl      bn_trim
    mov     x19, x0
    mov     w23, w1
    add     x24, x22, #1            // valor ptr
    sub     x1, x20, x24
    mov     x0, x24
    bl      bn_trim
    mov     x24, x0
    mov     w25, w1                 // valor len
    // despachar
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_clen
    add     x2, x2, :lo12:bn_str_h_clen
    bl      bn_eq_ci
    cbnz    w0, bn_ph_clen
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_tenc
    add     x2, x2, :lo12:bn_str_h_tenc
    bl      bn_eq_ci
    cbnz    w0, bn_ph_tenc
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_cenc
    add     x2, x2, :lo12:bn_str_h_cenc
    bl      bn_eq_ci
    cbnz    w0, bn_ph_cenc
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_location
    add     x2, x2, :lo12:bn_str_h_location
    bl      bn_eq_ci
    cbnz    w0, bn_ph_location
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_ctype
    add     x2, x2, :lo12:bn_str_h_ctype
    bl      bn_eq_ci
    cbnz    w0, bn_ph_ctype
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_disp
    add     x2, x2, :lo12:bn_str_h_disp
    bl      bn_eq_ci
    cbnz    w0, bn_ph_disp
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_setcookie
    add     x2, x2, :lo12:bn_str_h_setcookie
    bl      bn_eq_ci
    cbnz    w0, bn_ph_cookie
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_cc
    add     x2, x2, :lo12:bn_str_h_cc
    bl      bn_eq_ci
    cbnz    w0, bn_ph_cc
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_expires
    add     x2, x2, :lo12:bn_str_h_expires
    bl      bn_eq_ci
    cbnz    w0, bn_ph_expires
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_etag
    add     x2, x2, :lo12:bn_str_h_etag
    bl      bn_eq_ci
    cbnz    w0, bn_ph_etag
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_lastmod
    add     x2, x2, :lo12:bn_str_h_lastmod
    bl      bn_eq_ci
    cbnz    w0, bn_ph_lastmod
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_conn
    add     x2, x2, :lo12:bn_str_h_conn
    bl      bn_eq_ci
    cbnz    w0, bn_ph_conn
    mov     x0, x19
    mov     w1, w23
    adrp    x2, bn_str_h_vary
    add     x2, x2, :lo12:bn_str_h_vary
    bl      bn_eq_ci
    cbnz    w0, bn_ph_vary
    b       bn_ph_next
bn_ph_clen:
    mov     x0, x24
    mov     w1, w25
    bl      bn_parse_cl
    cmp     w0, #0
    b.lt    bn_ph_http_err
    adrp    x1, bn_cl
    add     x1, x1, :lo12:bn_cl
    ldr     w2, [x1]
    cmp     w2, #0
    b.lt    1f
    cmp     w2, w0
    b.ne    bn_ph_http_err             // CL duplicado diferente
1:  str     w0, [x1]
    b       bn_ph_next
bn_ph_tenc:
    mov     x0, x24
    mov     w1, w25
    adrp    x2, bn_str_chunked
    add     x2, x2, :lo12:bn_str_chunked
    bl      bn_has_token
    cbz     w0, bn_ph_next
    adrp    x0, bn_chunked
    add     x0, x0, :lo12:bn_chunked
    mov     w1, #1
    str     w1, [x0]
    b       bn_ph_next
bn_ph_cenc:
    mov     x0, x24
    mov     w1, w25
    adrp    x2, bn_str_gzip
    add     x2, x2, :lo12:bn_str_gzip
    bl      bn_eq_ci
    cbnz    w0, 1f
    mov     x0, x24
    mov     w1, w25
    adrp    x2, bn_str_xgzip
    add     x2, x2, :lo12:bn_str_xgzip
    bl      bn_eq_ci
    cbz     w0, 2f
1:  adrp    x0, bn_encoding
    add     x0, x0, :lo12:bn_encoding
    mov     w1, #1
    str     w1, [x0]
    b       bn_ph_next
2:  mov     x0, x24
    mov     w1, w25
    adrp    x2, bn_str_deflate
    add     x2, x2, :lo12:bn_str_deflate
    bl      bn_eq_ci
    cbz     w0, 3f
    adrp    x0, bn_encoding
    add     x0, x0, :lo12:bn_encoding
    mov     w1, #2
    str     w1, [x0]
    b       bn_ph_next
3:  cbz     w25, bn_ph_next
    mov     x0, x24
    mov     w1, w25
    adrp    x2, bn_str_identity
    add     x2, x2, :lo12:bn_str_identity
    bl      bn_eq_ci
    cbnz    w0, bn_ph_next
    adrp    x0, bn_encoding
    add     x0, x0, :lo12:bn_encoding
    mov     w1, #3                  // br etc: nao suportado
    str     w1, [x0]
    b       bn_ph_next
bn_ph_location:
    cmp     w25, #(BN_URL_MAX - 1)
    b.gt    bn_ph_toobig
    adrp    x0, bn_location
    add     x0, x0, :lo12:bn_location
    mov     w1, #BN_URL_MAX
    mov     x2, x24
    mov     w3, w25
    bl      bn_copy_lim
    b       bn_ph_next
bn_ph_ctype:
    adrp    x0, bn_ctype
    add     x0, x0, :lo12:bn_ctype
    mov     w1, #128
    mov     x2, x24
    mov     w3, w25
    bl      bn_copy_lim
    b       bn_ph_next
bn_ph_disp:
    adrp    x0, bn_disp
    add     x0, x0, :lo12:bn_disp
    mov     w1, #512
    mov     x2, x24
    mov     w3, w25
    bl      bn_copy_lim
    b       bn_ph_next
bn_ph_cookie:
    adrp    x0, bn_set_cookie_seen
    add     x0, x0, :lo12:bn_set_cookie_seen
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_private
    add     x0, x0, :lo12:bn_private
    ldr     w0, [x0]
    cbnz    w0, bn_ph_next
    adrp    x0, bn_req_flags
    add     x0, x0, :lo12:bn_req_flags
    ldr     w0, [x0]
    tst     w0, #2
    b.ne    bn_ph_next
    mov     x0, x24
    mov     w1, w25
    bl      bn_cookie_store
    b       bn_ph_next
bn_ph_cc:
    mov     x0, x24
    mov     w1, w25
    bl      bn_parse_cache_control
    b       bn_ph_next
bn_ph_expires:
    mov     x0, x24
    mov     w1, w25
    bl      bn_parse_http_date
    cmp     x0, #0
    b.lt    bn_ph_next
    mov     x26, x0
    bl      bn_wall_sec
    cmp     x0, #0
    b.lt    bn_ph_next
    sub     x26, x26, x0
    cmp     x26, #0
    b.ge    1f
    mov     x26, #0
1:  movz    w1, #13184
    movk    w1, #481, lsl #16
    cmp     x26, x1
    b.le    2f
    mov     x26, x1
2:  adrp    x0, bn_expires_ttl
    add     x0, x0, :lo12:bn_expires_ttl
    str     w26, [x0]
    b       bn_ph_next
bn_ph_etag:
    adrp    x0, bn_etag
    add     x0, x0, :lo12:bn_etag
    mov     w1, #160
    mov     x2, x24
    mov     w3, w25
    bl      bn_copy_lim
    b       bn_ph_next
bn_ph_lastmod:
    adrp    x0, bn_lastmod
    add     x0, x0, :lo12:bn_lastmod
    mov     w1, #80
    mov     x2, x24
    mov     w3, w25
    bl      bn_copy_lim
    b       bn_ph_next
bn_ph_conn:
    mov     x0, x24
    mov     w1, w25
    adrp    x2, bn_str_close
    add     x2, x2, :lo12:bn_str_close
    bl      bn_has_token
    cbz     w0, 1f
    adrp    x0, bn_conn_close
    add     x0, x0, :lo12:bn_conn_close
    mov     w1, #1
    str     w1, [x0]
1:  mov     x0, x24
    mov     w1, w25
    adrp    x2, bn_str_keepalive
    add     x2, x2, :lo12:bn_str_keepalive
    bl      bn_has_token
    cbz     w0, bn_ph_next
    adrp    x0, bn_conn_keepalive
    add     x0, x0, :lo12:bn_conn_keepalive
    mov     w1, #1
    str     w1, [x0]
    b       bn_ph_next
bn_ph_vary:
    cbz     w25, bn_ph_next
    adrp    x0, bn_vary_seen
    add     x0, x0, :lo12:bn_vary_seen
    mov     w1, #1
    str     w1, [x0]
bn_ph_next:
    mov     x19, x21
    b       bn_ph_line
bn_ph_done:
    mov     w0, #0
    b       bn_ph_ret
bn_ph_http_err:
    mov     w0, #BN_E_HTTP
    b       bn_ph_ret
bn_ph_toobig:
    mov     w0, #BN_E_TOOBIG
bn_ph_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

.equ BN_E_STALE, -100

// bn_read_head: estado + cabecalhos -> 0/BN_E_* (BN_E_STALE
// interno: EOF antes de qualquer byte, ligacao reutilizada
// provavelmente morta). Trata 1xx (excepto 101).
bn_read_head:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // respostas 1xx vistas
    mov     w22, #0                 // linhas em branco saltadas
bn_rh_again:
    bl      bn_reset_resp
    adrp    x0, bn_line_buf
    add     x0, x0, :lo12:bn_line_buf
    mov     w1, #8192
    bl      bn_read_line
    cmp     w0, #-1
    b.eq    bn_rh_eof
    cmp     w0, #-2
    b.eq    bn_rh_rx_err
    cmp     w0, #0
    b.lt    bn_rh_trunc
    cbnz    w0, bn_rh_status
    add     w22, w22, #1            // linha em branco antes do
    cmp     w22, #4                 // estado (RFC 9112): tolerar
    b.gt    bn_rh_http_err
    b       bn_rh_again
bn_rh_status:
    // "HTTP/1.x NNN"
    cmp     w0, #12
    b.lt    bn_rh_http_err
    adrp    x20, bn_line_buf
    add     x20, x20, :lo12:bn_line_buf
    mov     x0, x20
    mov     w1, #5
    adrp    x2, bn_str_http_slash2
    add     x2, x2, :lo12:bn_str_http_slash2
    bl      bn_eq_ci
    cbz     w0, bn_rh_http_err
    ldrb    w0, [x20, #5]
    cmp     w0, #'1'
    b.ne    bn_rh_http_err
    ldrb    w0, [x20, #6]
    cmp     w0, #'.'
    b.ne    bn_rh_http_err
    ldrb    w0, [x20, #7]
    sub     w0, w0, #'0'
    cmp     w0, #9
    b.hi    bn_rh_http_err
    adrp    x1, bn_http_minor
    add     x1, x1, :lo12:bn_http_minor
    str     w0, [x1]
    ldrb    w0, [x20, #8]
    cmp     w0, #' '
    b.ne    bn_rh_http_err
    add     x0, x20, #9
    mov     w1, #3
    bl      bn_digits
    cmp     w0, #100
    b.lt    bn_rh_http_err
    cmp     w0, #599
    b.gt    bn_rh_http_err
    adrp    x1, bn_status
    add     x1, x1, :lo12:bn_status
    str     w0, [x1]
    mov     x0, x20
    bl      bn_hdr_append_line
    cbnz    w0, bn_rh_toobig
    // linhas de cabecalho ate vazia
    mov     w21, #0                 // n linhas
bn_rh_hdr_loop:
    cmp     w21, #256
    b.ge    bn_rh_toobig
    adrp    x0, bn_line_buf
    add     x0, x0, :lo12:bn_line_buf
    mov     w1, #8192
    bl      bn_read_line
    cmp     w0, #0
    b.eq    bn_rh_hdr_done
    cmp     w0, #-2
    b.eq    bn_rh_rx_err
    cmp     w0, #-4
    b.eq    bn_rh_toobig
    cmp     w0, #0
    b.lt    bn_rh_trunc                // EOF a meio dos cabecalhos
    adrp    x0, bn_line_buf
    add     x0, x0, :lo12:bn_line_buf
    bl      bn_hdr_append_line
    cbnz    w0, bn_rh_toobig
    add     w21, w21, #1
    b       bn_rh_hdr_loop
bn_rh_hdr_done:
    bl      bn_parse_resp_headers
    cbnz    w0, bn_rh_ret
    // HTTP/1.0 sem keep-alive fecha
    adrp    x0, bn_http_minor
    add     x0, x0, :lo12:bn_http_minor
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, bn_conn_keepalive
    add     x0, x0, :lo12:bn_conn_keepalive
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, bn_conn_close
    add     x0, x0, :lo12:bn_conn_close
    mov     w1, #1
    str     w1, [x0]
1:  adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    cmp     w0, #200
    b.ge    bn_rh_ok
    cmp     w0, #101
    b.eq    bn_rh_http_err             // upgrade nao suportado
    add     w19, w19, #1
    cmp     w19, #4
    b.gt    bn_rh_http_err
    b       bn_rh_again                 // 100/103: ler resposta real
bn_rh_ok:
    mov     w0, #0
    b       bn_rh_ret
bn_rh_eof:
    adrp    x0, bn_resp_started
    add     x0, x0, :lo12:bn_resp_started
    ldr     w0, [x0]
    cbnz    w0, bn_rh_trunc
    mov     w0, #BN_E_STALE
    b       bn_rh_ret
bn_rh_rx_err:
    adrp    x0, bn_rx_err
    add     x0, x0, :lo12:bn_rx_err
    ldr     w0, [x0]
    b       bn_rh_ret
bn_rh_trunc:
    mov     w0, #BN_E_TRUNC
    b       bn_rh_ret
bn_rh_http_err:
    mov     w0, #BN_E_HTTP
    b       bn_rh_ret
bn_rh_toobig:
    mov     w0, #BN_E_TOOBIG
bn_rh_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_read_body: w0=1 descartar / 0 guardar -> 0/BN_E_*
// Preenche bn_final_len e bn_can_reuse.
bn_read_body:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // descartar
    // sem corpo? (HEAD/204/304: nem codificacao se impoe)
    adrp    x0, bn_no_body
    add     x0, x0, :lo12:bn_no_body
    str     wzr, [x0]
    adrp    x0, bn_is_head
    add     x0, x0, :lo12:bn_is_head
    ldr     w0, [x0]
    cbnz    w0, 0f
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    cmp     w0, #204
    b.eq    0f
    cmp     w0, #304
    b.ne    1f
0:  adrp    x0, bn_no_body
    add     x0, x0, :lo12:bn_no_body
    mov     w1, #1
    str     w1, [x0]
1:  adrp    x0, bn_can_reuse
    add     x0, x0, :lo12:bn_can_reuse
    str     wzr, [x0]
    // destino
    adrp    x0, bn_sink_discard
    add     x0, x0, :lo12:bn_sink_discard
    str     w19, [x0]
    adrp    x0, bn_sink_len
    add     x0, x0, :lo12:bn_sink_len
    str     wzr, [x0]
    cbnz    w19, 1f
    adrp    x0, bn_no_body
    add     x0, x0, :lo12:bn_no_body
    ldr     w0, [x0]
    cbnz    w0, 2f
    adrp    x0, bn_encoding
    add     x0, x0, :lo12:bn_encoding
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    bn_rb_encoding
    cbz     w0, 2f
    adrp    x0, bn_sink_ptr
    add     x0, x0, :lo12:bn_sink_ptr
    adrp    x1, bn_raw_buf
    add     x1, x1, :lo12:bn_raw_buf
    str     x1, [x0]
    adrp    x0, bn_sink_cap
    add     x0, x0, :lo12:bn_sink_cap
    mov     w1, #BN_RAW_CAP
    str     w1, [x0]
    b       3f
2:  adrp    x0, bn_sink_ptr
    add     x0, x0, :lo12:bn_sink_ptr
    adrp    x1, bn_out
    add     x1, x1, :lo12:bn_out
    ldr     x1, [x1]
    str     x1, [x0]
    adrp    x0, bn_sink_cap
    add     x0, x0, :lo12:bn_sink_cap
    adrp    x1, bn_out_cap
    add     x1, x1, :lo12:bn_out_cap
    ldr     w1, [x1]
    str     w1, [x0]
    b       3f
1:  adrp    x0, bn_sink_cap
    add     x0, x0, :lo12:bn_sink_cap
    mov     w1, #4194304
    str     w1, [x0]
3:  adrp    x0, bn_no_body
    add     x0, x0, :lo12:bn_no_body
    ldr     w0, [x0]
    cbnz    w0, bn_rb_done
    adrp    x0, bn_chunked
    add     x0, x0, :lo12:bn_chunked
    ldr     w0, [x0]
    cbnz    w0, bn_rb_chunked
    adrp    x0, bn_cl
    add     x0, x0, :lo12:bn_cl
    ldr     w0, [x0]
    cmp     w0, #0
    b.lt    bn_rb_eof
    bl      bn_read_exact_sink
    cbnz    w0, bn_rb_ret
    b       bn_rb_done
bn_rb_eof:
    bl      bn_read_eof_sink
    cbnz    w0, bn_rb_ret
    adrp    x0, bn_conn_close
    add     x0, x0, :lo12:bn_conn_close
    mov     w1, #1
    str     w1, [x0]
    b       bn_rb_done
bn_rb_chunked:
    mov     w20, #0                 // chunks
bn_rb_chunk_loop:
    cmp     w20, #65536
    b.ge    bn_rb_http_err
    adrp    x0, bn_line_buf
    add     x0, x0, :lo12:bn_line_buf
    mov     w1, #256
    bl      bn_read_line
    cmp     w0, #-2
    b.eq    bn_rb_rx_err
    cmp     w0, #0
    b.lt    bn_rb_trunc
    // tamanho hex, extensoes ';' ignoradas
    adrp    x21, bn_line_buf
    add     x21, x21, :lo12:bn_line_buf
    mov     w22, #0                 // valor
    mov     w1, #0                  // digitos
1:  ldrb    w0, [x21]
    cbz     w0, 2f
    cmp     w0, #';'
    b.eq    2f
    cmp     w0, #' '
    b.eq    2f
    cmp     w0, #9
    b.eq    2f
    bl      bn_hexval
    cmp     w0, #0
    b.lt    bn_rb_http_err
    lsl     w22, w22, #4
    orr     w22, w22, w0
    cmp     w22, #0
    b.lt    bn_rb_http_err             // overflow
    add     x21, x21, #1
    add     w1, w1, #1
    cmp     w1, #8
    b.gt    bn_rb_http_err
    b       1b
2:  cbz     w1, bn_rb_http_err
    cbz     w22, bn_rb_trailers
    mov     w0, w22
    bl      bn_read_exact_sink
    cbnz    w0, bn_rb_ret
    adrp    x0, bn_line_buf
    add     x0, x0, :lo12:bn_line_buf
    mov     w1, #256
    bl      bn_read_line            // CRLF depois do chunk
    cmp     w0, #0
    b.ne    bn_rb_chunk_crlf_err
    add     w20, w20, #1
    b       bn_rb_chunk_loop
bn_rb_chunk_crlf_err:
    cmp     w0, #-2
    b.eq    bn_rb_rx_err
    cmp     w0, #0
    b.lt    bn_rb_trunc
    b       bn_rb_http_err
bn_rb_trailers:
    mov     w20, #0
1:  cmp     w20, #64
    b.ge    bn_rb_http_err
    adrp    x0, bn_line_buf
    add     x0, x0, :lo12:bn_line_buf
    mov     w1, #8192
    bl      bn_read_line
    cmp     w0, #0
    b.eq    bn_rb_done
    cmp     w0, #-2
    b.eq    bn_rb_rx_err
    cmp     w0, #0
    b.lt    bn_rb_trunc
    add     w20, w20, #1
    b       1b
bn_rb_done:
    // reutilizavel se nao fecha, sem EOF e sem bytes extra
    adrp    x0, bn_conn_close
    add     x0, x0, :lo12:bn_conn_close
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, bn_rx_eof
    add     x0, x0, :lo12:bn_rx_eof
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, bn_rx_pos
    add     x0, x0, :lo12:bn_rx_pos
    ldr     w0, [x0]
    adrp    x1, bn_rx_len
    add     x1, x1, :lo12:bn_rx_len
    ldr     w1, [x1]
    cmp     w0, w1
    b.lt    1f                      // bytes a mais: nao reutilizar
    adrp    x0, bn_can_reuse
    add     x0, x0, :lo12:bn_can_reuse
    mov     w1, #1
    str     w1, [x0]
1:  cbnz    w19, 2f                 // descarte: fim
    adrp    x0, bn_no_body
    add     x0, x0, :lo12:bn_no_body
    ldr     w0, [x0]
    cbnz    w0, 3f                  // HEAD/204/304: corpo 0
    adrp    x0, bn_encoding
    add     x0, x0, :lo12:bn_encoding
    ldr     w0, [x0]
    cbz     w0, 3f
    adrp    x0, bn_sink_len
    add     x0, x0, :lo12:bn_sink_len
    ldr     w0, [x0]
    adrp    x1, bn_raw_len
    add     x1, x1, :lo12:bn_raw_len
    str     w0, [x1]
    bl      bn_decompress
    b       bn_rb_ret
3:  adrp    x0, bn_sink_len
    add     x0, x0, :lo12:bn_sink_len
    ldr     w0, [x0]
    adrp    x1, bn_final_len
    add     x1, x1, :lo12:bn_final_len
    str     w0, [x1]
2:  mov     w0, #0
    b       bn_rb_ret
bn_rb_encoding:
    mov     w0, #BN_E_ENCODING
    b       bn_rb_ret
bn_rb_rx_err:
    adrp    x0, bn_rx_err
    add     x0, x0, :lo12:bn_rx_err
    ldr     w0, [x0]
    b       bn_rb_ret
bn_rb_trunc:
    mov     w0, #BN_E_TRUNC
    b       bn_rb_ret
bn_rb_http_err:
    mov     w0, #BN_E_HTTP
bn_rb_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Nucleo fetch: cache -> ligar -> pedido -> resposta ->
// redirect/corpo. Campos bn_* preparados pela entrada.
// ------------------------------------------------------------
bn_fetch_core:
    stp     x19, x20, [sp, #-64]!
    adrp    x0, bnet_progress_total
    add     x0, x0, :lo12:bnet_progress_total
    str     wzr, [x0]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, #0                 // redirects seguidos
    mov     w20, #0                 // ja repetiu ligacao morta
bn_fc_hop:
    adrp    x0, bn_cur_url
    add     x0, x0, :lo12:bn_cur_url
    bl      bn_parse_url
    cbnz    w0, bn_fc_err
    adrp    x0, bn_reval_active
    add     x0, x0, :lo12:bn_reval_active
    str     wzr, [x0]
    adrp    x0, bn_reval_idx
    add     x0, x0, :lo12:bn_reval_idx
    mov     w1, #-1
    str     w1, [x0]
    // cache (so GET sem pedido personalizado)
    adrp    x0, bn_is_get
    add     x0, x0, :lo12:bn_is_get
    ldr     w0, [x0]
    cbz     w0, bn_fc_connect
    adrp    x0, bn_private
    add     x0, x0, :lo12:bn_private
    ldr     w0, [x0]
    cbnz    w0, bn_fc_connect
    adrp    x0, bn_req_flags
    add     x0, x0, :lo12:bn_req_flags
    ldr     w0, [x0]
    tst     w0, #1
    b.ne    bn_fc_connect
    adrp    x0, bn_extra_ptr
    add     x0, x0, :lo12:bn_extra_ptr
    ldr     x0, [x0]
    cbnz    x0, bn_fc_connect
    adrp    x0, bn_cur_url
    add     x0, x0, :lo12:bn_cur_url
    bl      bn_cache_find
    cmp     w0, #0
    b.lt    bn_fc_cache_miss
    mov     w21, w0                 // indice
    mov     w0, w21
    bl      bn_cache_rec
    mov     x22, x0
    bl      net_now_ms
    ldr     x1, [x22, #8]
    cmp     x0, x1
    b.ge    bn_fc_cache_stale
    adrp    x0, bn_req_flags
    add     x0, x0, :lo12:bn_req_flags
    ldr     w0, [x0]
    tst     w0, #4                  // recarregar: revalidar
    b.ne    bn_fc_cache_stale
    mov     w0, w21
    bl      bn_cache_serve
    cmp     w0, #0
    b.lt    bn_fc_err                  // TOOBIG p/ este buffer
    b       bn_fc_ok_len
bn_fc_cache_stale:
    // validadores para pedido condicional
    add     x0, x22, #1168
    ldrb    w0, [x0]
    cbnz    w0, 1f
    add     x0, x22, #1328
    ldrb    w0, [x0]
    cbz    w0, bn_fc_cache_miss
1:  adrp    x0, bn_cond_etag
    add     x0, x0, :lo12:bn_cond_etag
    mov     w1, #160
    add     x2, x22, #1168
    bl      bn_strcpy_lim
    adrp    x0, bn_cond_lastmod
    add     x0, x0, :lo12:bn_cond_lastmod
    mov     w1, #80
    add     x2, x22, #1328
    bl      bn_strcpy_lim
    adrp    x0, bn_reval_idx
    add     x0, x0, :lo12:bn_reval_idx
    str     w21, [x0]
    adrp    x0, bn_reval_active
    add     x0, x0, :lo12:bn_reval_active
    mov     w1, #1
    str     w1, [x0]
    b       bn_fc_connect
bn_fc_cache_miss:
    adrp    x0, bn_cache_misses
    add     x0, x0, :lo12:bn_cache_misses
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
bn_fc_connect:
    bl      bn_connect
    cbnz    w0, bn_fc_err
    bl      bn_build_request
    cmp     w0, #0
    b.lt    bn_fc_err_close
    mov     w1, w0
    adrp    x0, bn_req_buf
    add     x0, x0, :lo12:bn_req_buf
    bl      bn_send_all
    cbnz    w0, bn_fc_send_err
    adrp    x0, bn_body_len
    add     x0, x0, :lo12:bn_body_len
    ldr     w1, [x0]
    cbz     w1, bn_fc_read_head
    adrp    x0, bn_body_ptr
    add     x0, x0, :lo12:bn_body_ptr
    ldr     x0, [x0]
    bl      bn_send_all
    cbnz    w0, bn_fc_send_err
bn_fc_read_head:
    bl      bn_read_head
    cmp     w0, #BN_E_STALE
    b.eq    bn_fc_stale
    cbnz    w0, bn_fc_err_close
    // 304 de revalidacao: servir cache e renovar prazo
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    cmp     w0, #304
    b.ne    bn_fc_not304
    adrp    x0, bn_reval_idx
    add     x0, x0, :lo12:bn_reval_idx
    ldr     w21, [x0]
    cmp     w21, #0
    b.lt    bn_fc_not304
    mov     w0, #1
    bl      bn_read_body            // 304 nao tem corpo
    cbnz    w0, bn_fc_err_close
    // renovar expiracao da entrada
    adrp    x0, bn_cc_maxage
    add     x0, x0, :lo12:bn_cc_maxage
    ldr     w22, [x0]
    cmp     w22, #0
    b.ge    1f
    adrp    x0, bn_expires_ttl
    add     x0, x0, :lo12:bn_expires_ttl
    ldr     w22, [x0]
    cmp     w22, #0
    b.ge    1f
    mov     w22, #60
1:  mov     w0, w21
    bl      bn_cache_rec
    mov     x23, x0
    bl      net_now_ms
    mov     w1, #1000
    mul     w1, w22, w1
    add     x0, x0, w1, uxtw
    str     x0, [x23, #8]
    bl      bn_maybe_close_pool
    mov     w0, w21
    bl      bn_cache_serve
    cmp     w0, #0
    b.lt    bn_fc_err
    b       bn_fc_ok_len
bn_fc_not304:
    // redirect?
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    cmp     w0, #301
    b.eq    bn_fc_maybe_redirect
    cmp     w0, #302
    b.eq    bn_fc_maybe_redirect
    cmp     w0, #303
    b.eq    bn_fc_maybe_redirect
    cmp     w0, #307
    b.eq    bn_fc_maybe_redirect
    cmp     w0, #308
    b.eq    bn_fc_maybe_redirect
    b       bn_fc_body
bn_fc_maybe_redirect:
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w0, [x0]
    adrp    x1, bn_prev_scheme
    add     x1, x1, :lo12:bn_prev_scheme
    str     w0, [x1]
    adrp    x0, bn_location
    add     x0, x0, :lo12:bn_location
    ldrb    w0, [x0]
    cbz     w0, bn_fc_body             // 3xx sem Location: corpo
    cmp     w19, #BN_MAX_REDIR
    b.ge    bn_fc_redirect_err
    mov     w0, #1
    bl      bn_read_body            // descartar corpo
    cbz     w0, 1f
    cmp     w0, #BN_E_TOOBIG
    b.eq    2f                      // descarte enorme: fechar e seguir
    cmp     w0, #BN_E_ENCODING
    b.eq    2f
    b       bn_fc_err_close
2:  mov     w0, #1
    bl      bn_pool_close
    b       3f
1:  bl      bn_maybe_close_pool
3:  adrp    x0, bn_cur_url
    add     x0, x0, :lo12:bn_cur_url
    adrp    x1, bn_location
    add     x1, x1, :lo12:bn_location
    adrp    x2, bn_next_url
    add     x2, x2, :lo12:bn_next_url
    mov     w3, #BN_URL_MAX
    bl      bnet_url_resolve
    cmp     w0, #0
    b.lt    bn_fc_redirect_err
    // downgrade https->http?
    adrp    x0, bn_scheme
    add     x0, x0, :lo12:bn_scheme
    ldr     w21, [x0]               // esquema antes (parse do
                                    // resolve ja o trocou? nao:
                                    // resolve parseia o candidato,
                                    // bn_scheme e o NOVO)
    // bn_scheme aqui e o do destino (o resolve parseou o
    // candidato); o de origem ficou em bn_prev_scheme.
    adrp    x0, bn_prev_scheme
    add     x0, x0, :lo12:bn_prev_scheme
    ldr     w22, [x0]
    cbz     w22, 4f
    cbnz    w21, 4f
    adrp    x0, bn_downgraded
    add     x0, x0, :lo12:bn_downgraded
    mov     w1, #1
    str     w1, [x0]
4:  // metodo: 303 -> GET (excepto HEAD); 301/302 POST -> GET
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    cmp     w0, #303
    b.ne    5f
    adrp    x0, bn_is_head
    add     x0, x0, :lo12:bn_is_head
    ldr     w0, [x0]
    cbnz    w0, 6f
    b       7f
5:  cmp     w0, #307
    b.eq    6f
    cmp     w0, #308
    b.eq    6f
    adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    adrp    x1, bn_str_post
    add     x1, x1, :lo12:bn_str_post
    bl      bn_streq
    cbz     w0, 6f
7:  adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    mov     w1, #16
    adrp    x2, bn_str_get
    add     x2, x2, :lo12:bn_str_get
    bl      bn_strcpy_lim
    adrp    x0, bn_is_get
    add     x0, x0, :lo12:bn_is_get
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_body_len
    add     x0, x0, :lo12:bn_body_len
    str     wzr, [x0]
    adrp    x0, bn_ctype_ptr
    add     x0, x0, :lo12:bn_ctype_ptr
    str     xzr, [x0]
6:  adrp    x0, bn_cur_url
    add     x0, x0, :lo12:bn_cur_url
    mov     w1, #BN_URL_MAX
    adrp    x2, bn_next_url
    add     x2, x2, :lo12:bn_next_url
    bl      bn_strcpy_lim
    add     w19, w19, #1
    adrp    x0, bn_redirects
    add     x0, x0, :lo12:bn_redirects
    str     w19, [x0]
    mov     w20, #0                 // novo salto, novo retry
    b       bn_fc_hop
bn_fc_body:
    mov     w0, #0
    bl      bn_read_body
    cbnz    w0, bn_fc_err_close
    adrp    x0, bn_final_url
    add     x0, x0, :lo12:bn_final_url
    mov     w1, #BN_URL_MAX
    adrp    x2, bn_cur_url
    add     x2, x2, :lo12:bn_cur_url
    bl      bn_strcpy_lim
    bl      bn_cache_store
    bl      bn_maybe_close_pool
    adrp    x0, bn_final_len
    add     x0, x0, :lo12:bn_final_len
    ldr     w0, [x0]
bn_fc_ok_len:
    adrp    x1, bn_last_err
    add     x1, x1, :lo12:bn_last_err
    str     wzr, [x1]
    b       bn_fc_ret
bn_fc_stale:
    // ligacao do pool morta sem resposta: repetir 1x se
    // idempotente (GET/HEAD); senao erro de transporte
    mov     w0, #1
    bl      bn_pool_close
    cbnz    w20, bn_fc_stale_err
    adrp    x0, bn_is_get
    add     x0, x0, :lo12:bn_is_get
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, bn_is_head
    add     x0, x0, :lo12:bn_is_head
    ldr     w0, [x0]
    cbz     w0, bn_fc_stale_err
1:  mov     w20, #1
    b       bn_fc_hop
bn_fc_stale_err:
    mov     w0, #BN_E_TCP
    b       bn_fc_err
bn_fc_send_err:
    // falha a enviar em ligacao reutilizada, sem resposta:
    // mesmo retry para GET/HEAD
    mov     w21, w0
    adrp    x0, bn_reused
    add     x0, x0, :lo12:bn_reused
    ldr     w0, [x0]
    cbz     w0, bn_fc_err_close_w21
    cbnz    w20, bn_fc_err_close_w21
    adrp    x0, bn_is_get
    add     x0, x0, :lo12:bn_is_get
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, bn_is_head
    add     x0, x0, :lo12:bn_is_head
    ldr     w0, [x0]
    cbz     w0, bn_fc_err_close_w21
1:  mov     w0, #1
    bl      bn_pool_close
    mov     w20, #1
    b       bn_fc_hop
bn_fc_err_close_w21:
    mov     w0, w21
    b       bn_fc_err_close
bn_fc_redirect_err:
    mov     w0, #BN_E_REDIRECT
    b       bn_fc_err
bn_fc_err_close:
    mov     w21, w0
    mov     w0, #1
    bl      bn_pool_close
    mov     w0, w21
bn_fc_err:
    adrp    x1, bn_last_err
    add     x1, x1, :lo12:bn_last_err
    str     w0, [x1]
bn_fc_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bn_maybe_close_pool: fecha se a resposta nao permite reuso
bn_maybe_close_pool:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, bn_can_reuse
    add     x0, x0, :lo12:bn_can_reuse
    ldr     w0, [x0]
    cbnz    w0, 1f
    mov     w0, #0
    bl      bn_pool_close
1:  ldp     x29, x30, [sp], #16
    ret

// bn_setup: prepara campos bn_* de um pedido.
// x0=url x1=buf w2=cap w3=timeout x4=metodo_ou_NULL
// x5=corpo w6=corpo_len w7=flags; bn_ctype_ptr/extra/referer
// ja postos pelo chamador. -> 0/BN_E_*
bn_setup:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    mov     x23, x4
    mov     x24, x5
    str     w6, [sp, #56]
    str     w7, [sp, #60]
    cbz     x19, bn_su_arg
    cbz     x20, bn_su_arg
    cmp     w21, #1
    b.lt    bn_su_arg
    cmp     w6, #0
    b.lt    bn_su_arg
    cmp     w6, #65536
    b.gt    bn_su_arg
    cbz     w6, 1f
    cbz     x24, bn_su_arg
1:  // metodo normalizado
    adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    mov     w1, #16
    cbz     x23, 2f
    mov     x2, x23
    b       3f
2:  adrp    x2, bn_str_get
    add     x2, x2, :lo12:bn_str_get
3:  bl      bn_strcpy_lim
    // maiusculas
    adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    mov     w1, #0
4:  ldrb    w2, [x0, x1]
    cbz     w2, 5f
    cmp     w2, #'a'
    b.lt    6f
    cmp     w2, #'z'
    b.gt    6f
    sub     w2, w2, #32
    strb    w2, [x0, x1]
6:  add     w1, w1, #1
    b       4b
5:  adrp    x0, bn_is_get
    add     x0, x0, :lo12:bn_is_get
    str     wzr, [x0]
    adrp    x0, bn_is_head
    add     x0, x0, :lo12:bn_is_head
    str     wzr, [x0]
    adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    adrp    x1, bn_str_get
    add     x1, x1, :lo12:bn_str_get
    bl      bn_streq
    cbz     w0, 7f
    adrp    x0, bn_is_get
    add     x0, x0, :lo12:bn_is_get
    mov     w1, #1
    str     w1, [x0]
    b       10f
7:  adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    adrp    x1, bn_str_head
    add     x1, x1, :lo12:bn_str_head
    bl      bn_streq
    cbz     w0, 8f
    adrp    x0, bn_is_head
    add     x0, x0, :lo12:bn_is_head
    mov     w1, #1
    str     w1, [x0]
    b       10f
8:  adrp    x0, bn_method
    add     x0, x0, :lo12:bn_method
    adrp    x1, bn_str_post
    add     x1, x1, :lo12:bn_str_post
    bl      bn_streq
    cbz     w0, bn_su_arg
10: // validar ponteiros de texto do chamador
    adrp    x0, bn_ctype_ptr
    add     x0, x0, :lo12:bn_ctype_ptr
    ldr     x0, [x0]
    cbz     x0, 11f
    bl      bn_no_crlf
    cbz     w0, bn_su_arg
11: adrp    x0, bn_referer_ptr
    add     x0, x0, :lo12:bn_referer_ptr
    ldr     x0, [x0]
    cbz     x0, 12f
    bl      bn_no_crlf
    cbz     w0, bn_su_arg
12: adrp    x0, bn_extra_ptr
    add     x0, x0, :lo12:bn_extra_ptr
    ldr     x0, [x0]
    cbz     x0, 13f
    // extra: sem linha em branco (injecao de corpo) e so
    // ASCII imprimivel + CRLF/TAB
    mov     w1, #0
14: ldrb    w2, [x0, x1]
    cbz     w2, 13f
    cmp     w2, #13
    b.eq    15f
    cmp     w2, #10
    b.eq    15f
    cmp     w2, #9
    b.eq    15f
    cmp     w2, #0x20
    b.lt    bn_su_arg
    cmp     w2, #0x7f
    b.eq    bn_su_arg
15: // "\n\n" ou "\n\r\n" = fim de cabecalhos: recusar
    cmp     w2, #10
    b.ne    16f
    add     w3, w1, #1
    ldrb    w3, [x0, x3]
    cmp     w3, #10
    b.eq    bn_su_arg
    cmp     w3, #13
    b.ne    16f
    add     w3, w1, #2
    ldrb    w3, [x0, x3]
    cmp     w3, #10
    b.eq    bn_su_arg
16: add     w1, w1, #1
    cmp     w1, #4096
    b.gt    bn_su_arg
    b       14b
13: // URL inicial normalizado
    mov     x0, x19
    bl      bn_parse_url
    cbnz    w0, bn_su_ret
    // campos
    adrp    x0, bn_out
    add     x0, x0, :lo12:bn_out
    str     x20, [x0]
    adrp    x0, bn_out_cap
    add     x0, x0, :lo12:bn_out_cap
    str     w21, [x0]
    adrp    x0, bn_body_ptr
    add     x0, x0, :lo12:bn_body_ptr
    str     x24, [x0]
    ldr     w0, [sp, #56]
    adrp    x1, bn_body_len
    add     x1, x1, :lo12:bn_body_len
    str     w0, [x1]
    ldr     w0, [sp, #60]
    and     w0, w0, #7
    adrp    x1, bn_req_flags
    add     x1, x1, :lo12:bn_req_flags
    str     w0, [x1]
    // prazo
    cmp     w22, #0
    b.gt    17f
    mov     w22, #30000
17: cmp     w22, #1000
    b.ge    18f
    mov     w22, #1000
18: movz    w0, #54464
    movk    w0, #1, lsl #16
    cmp     w22, w0
    b.le    19f
    mov     w22, w0
19: bl      net_now_ms
    add     x0, x0, w22, uxtw
    adrp    x1, bn_deadline
    add     x1, x1, :lo12:bn_deadline
    str     x0, [x1]
    // estado do resultado
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    str     wzr, [x0]
    adrp    x0, bn_redirects
    add     x0, x0, :lo12:bn_redirects
    str     wzr, [x0]
    adrp    x0, bn_downgraded
    add     x0, x0, :lo12:bn_downgraded
    str     wzr, [x0]
    adrp    x0, bn_from_cache
    add     x0, x0, :lo12:bn_from_cache
    str     wzr, [x0]
    adrp    x0, bn_last_err
    add     x0, x0, :lo12:bn_last_err
    str     wzr, [x0]
    adrp    x0, bn_tls_err
    add     x0, x0, :lo12:bn_tls_err
    str     wzr, [x0]
    adrp    x0, bn_x509_err
    add     x0, x0, :lo12:bn_x509_err
    str     wzr, [x0]
    adrp    x0, bn_final_url
    add     x0, x0, :lo12:bn_final_url
    strb    wzr, [x0]
    adrp    x0, bn_ctype
    add     x0, x0, :lo12:bn_ctype
    strb    wzr, [x0]
    adrp    x0, bn_hdr_len
    add     x0, x0, :lo12:bn_hdr_len
    str     wzr, [x0]
    adrp    x0, bn_hdr_buf
    add     x0, x0, :lo12:bn_hdr_buf
    strb    wzr, [x0]
    adrp    x0, bn_disp
    add     x0, x0, :lo12:bn_disp
    strb    wzr, [x0]
    mov     w0, #0
    b       bn_su_ret
bn_su_arg:
    mov     w0, #BN_E_ARG
bn_su_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bnet_request: x0=BN_REQ -> corpo_len/BN_E_*
bnet_request:
    stp     x19, x30, [sp, #-32]!
    mov     x19, x0
    cbz     x19, 9f
    adrp    x0, bn_busy
    add     x0, x0, :lo12:bn_busy
    ldr     w0, [x0]
    cbnz    w0, 8f
    adrp    x0, bn_busy
    add     x0, x0, :lo12:bn_busy
    mov     w1, #1
    str     w1, [x0]
    ldr     x0, [x19, #48]
    adrp    x1, bn_ctype_ptr
    add     x1, x1, :lo12:bn_ctype_ptr
    str     x0, [x1]
    ldr     x0, [x19, #56]
    adrp    x1, bn_extra_ptr
    add     x1, x1, :lo12:bn_extra_ptr
    str     x0, [x1]
    ldr     x0, [x19, #64]
    adrp    x1, bn_referer_ptr
    add     x1, x1, :lo12:bn_referer_ptr
    str     x0, [x1]
    ldr     x0, [x19]
    ldr     x1, [x19, #8]
    ldr     w2, [x19, #16]
    ldr     w3, [x19, #20]
    ldr     x4, [x19, #24]
    ldr     x5, [x19, #32]
    ldr     w6, [x19, #40]
    ldr     w7, [x19, #44]
    bl      bn_setup
    cbnz    w0, 7f
    bl      bn_fetch_core
7:  mov     w19, w0
    adrp    x0, bn_busy
    add     x0, x0, :lo12:bn_busy
    str     wzr, [x0]
    cmp     w19, #0
    b.ge    6f
    adrp    x0, bn_last_err
    add     x0, x0, :lo12:bn_last_err
    str     w19, [x0]
6:  mov     w0, w19
    b       10f
8:  mov     w0, #BN_E_BUSY
    b       10f
9:  mov     w0, #BN_E_ARG
10: ldp     x19, x30, [sp], #32
    ret

// bnet_fetch: x0=url x1=buf w2=cap w3=timeout -> idem
bnet_fetch:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // BN_REQ na pilha em sp+40 (72 B nao cabem: usar area
    // estatica bn_req_struct, protegido por bn_busy na mesma
    // via bnet_request)
    adrp    x19, bn_req_struct
    add     x19, x19, :lo12:bn_req_struct
    str     x0, [x19]
    str     x1, [x19, #8]
    str     w2, [x19, #16]
    str     w3, [x19, #20]
    str     xzr, [x19, #24]
    str     xzr, [x19, #32]
    str     wzr, [x19, #40]
    str     wzr, [x19, #44]
    str     xzr, [x19, #48]
    str     xzr, [x19, #56]
    str     xzr, [x19, #64]
    mov     x0, x19
    bl      bnet_request
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// Downloads para <casa>/Downloads
// ------------------------------------------------------------

// bn_dl_sanitize: x0=nome bruto cstr -> bn_dl_name saneado
bn_dl_sanitize:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    // basename: depois da ultima '/' ou '\\'
    mov     x20, x19
    mov     w1, #0
1:  ldrb    w2, [x19, x1]
    cbz     w2, 2f
    cmp     w2, #'/'
    b.eq    3f
    cmp     w2, #'\\'
    b.ne    4f
3:  add     x20, x19, x1
    add     x20, x20, #1
4:  add     w1, w1, #1
    b       1b
2:  adrp    x21, bn_dl_name
    add     x21, x21, :lo12:bn_dl_name
    mov     w22, #0                 // escrito
    mov     w1, #0                  // i
5:  ldrb    w2, [x20, x1]
    cbz     w2, 6f
    cmp     w22, #120
    b.ge    6f
    cmp     w2, #0x20
    b.lt    7f
    cmp     w2, #0x7f
    b.eq    7f
    cmp     w2, #'<'
    b.eq    7f
    cmp     w2, #'>'
    b.eq    7f
    cmp     w2, #':'
    b.eq    7f
    cmp     w2, #'"'
    b.eq    7f
    cmp     w2, #'|'
    b.eq    7f
    cmp     w2, #'?'
    b.eq    7f
    cmp     w2, #'*'
    b.eq    7f
    b       8f
7:  mov     w2, #'_'
8:  strb    w2, [x21, x22]
    add     w22, w22, #1
    add     w1, w1, #1
    b       5b
6:  strb    wzr, [x21, x22]
    // pontos/espacos iniciais e finais fora
    mov     w1, #0
9:  ldrb    w2, [x21, x1]
    cmp     w2, #'.'
    b.eq    10f
    cmp     w2, #' '
    b.ne    11f
10: add     w1, w1, #1
    b       9b
11: cbz     w1, 12f
    mov     x0, x21
    add     x2, x21, w1, uxtw
    sub     w3, w22, w1
    mov     w22, w3
    mov     w1, #128
    bl      bn_copy_lim
12: cmp     w22, #0
    b.le    13f
    sub     w1, w22, #1
    ldrb    w2, [x21, x1]
    cmp     w2, #'.'
    b.eq    14f
    cmp     w2, #' '
    b.ne    13f
14: strb    wzr, [x21, x1]
    sub     w22, w22, #1
    b       12b
13: cbnz    w22, 15f
    adrp    x0, bn_dl_name
    add     x0, x0, :lo12:bn_dl_name
    mov     w1, #128
    adrp    x2, bn_str_download
    add     x2, x2, :lo12:bn_str_download
    bl      bn_strcpy_lim
15: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bn_dl_name_from_disp: procura filename*/filename em bn_disp
// -> w0=1 se achou (bn_dl_raw), 0 se nao
bn_dl_name_from_disp:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x19, bn_disp
    add     x19, x19, :lo12:bn_disp
    // tentar filename*= primeiro, depois filename=
    adrp    x20, bn_str_filename_star
    add     x20, x20, :lo12:bn_str_filename_star
    mov     w23, #1                 // percent-decodificar
    bl      bn_dl_find_param
    cbnz    w0, 8f
    adrp    x20, bn_str_filename
    add     x20, x20, :lo12:bn_str_filename
    mov     w23, #0
    bl      bn_dl_find_param
    b       9f
8:  mov     w0, #1
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bn_dl_find_param: x19=bn_disp x20="filename*="/"filename="
// w23=percent-decode -> w0=1 achou (bn_dl_raw)
bn_dl_find_param:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x21, x19                // cursor procura
    mov     x0, x20
    bl      bn_strlen
    mov     w22, w0                 // len do parametro
1:  ldrb    w0, [x21]
    cbz     w0, 9f
    mov     x0, x21
    mov     w1, w22
    mov     x2, x20
    bl      bn_eq_ci
    cbz     w0, 2f
    // fronteira: anterior tem de ser ';' ou espaco ou inicio
    cmp     x21, x19
    b.eq    3f
    ldrb    w0, [x21, #-1]
    cmp     w0, #';'
    b.eq    3f
    cmp     w0, #' '
    b.eq    3f
    cmp     w0, #9
    b.ne    2f
3:  add     x21, x21, w22, uxtw     // valor
    b       4f
2:  add     x21, x21, #1
    b       1b
4:  // filename*: saltar charset'lang'
    cbz     w23, 5f
    mov     w1, #0                  // apostrofos vistos
6:  ldrb    w0, [x21]
    cbz     w0, 9f
    add     x21, x21, #1
    cmp     w0, #0x27               // '
    b.ne    6b
    add     w1, w1, #1
    cmp     w1, #2
    b.lt    6b
5:  // copiar valor (aspas opcionais) p/ bn_dl_raw
    adrp    x24, bn_dl_raw
    add     x24, x24, :lo12:bn_dl_raw
    mov     w1, #0                  // escrito
    ldrb    w0, [x21]
    cmp     w0, #'"'
    b.ne    7f
    add     x21, x21, #1
    mov     w2, #1                  // dentro de aspas
    b       10f
7:  mov     w2, #0
10: ldrb    w0, [x21]
    cbz     w0, 11f
    cbnz    w2, 12f
    cmp     w0, #';'
    b.eq    11f
    b       13f
12: cmp     w0, #'"'
    b.eq    11f
13: cmp     w1, #200
    b.ge    11f
    cbz     w23, 14f
    cmp     w0, #'%'
    b.ne    14f
    ldrb    w0, [x21, #1]
    cbz     w0, 14f
    bl      bn_hexval
    cmp     w0, #0
    b.lt    14f
    mov     w3, w0
    ldrb    w0, [x21, #2]
    cbz     w0, 14f
    bl      bn_hexval
    cmp     w0, #0
    b.lt    14f
    lsl     w3, w3, #4
    orr     w0, w3, w0
    strb    w0, [x24, x1]
    add     w1, w1, #1
    add     x21, x21, #3
    b       10b
14: ldrb    w0, [x21]
    strb    w0, [x24, x1]
    add     w1, w1, #1
    add     x21, x21, #1
    b       10b
11: strb    wzr, [x24, x1]
    cbz     w1, 9f
    mov     w0, #1
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// bn_dl_name_from_url: ultimo segmento de bn_final_url
// (percent-decodificado) -> bn_dl_raw, w0=1/0
bn_dl_name_from_url:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, bn_final_url
    add     x19, x19, :lo12:bn_final_url
    // caminho: depois de "://host"
    mov     x20, x19
1:  ldrb    w0, [x20]
    cbz     w0, 9f
    cmp     w0, #'/'
    b.ne    2f
    ldrb    w0, [x20, #1]
    cmp     w0, #'/'
    b.eq    3f
2:  add     x20, x20, #1
    b       1b
3:  add     x20, x20, #2
4:  ldrb    w0, [x20]
    cbz     w0, 9f
    cmp     w0, #'/'
    b.eq    5f
    add     x20, x20, #1
    b       4b
5:  // ultimo '/' antes de '?' 
    mov     x21, x20
    mov     x22, x20
6:  ldrb    w0, [x22]
    cbz     w0, 7f
    cmp     w0, #'?'
    b.eq    7f
    cmp     w0, #'/'
    b.ne    8f
    mov     x21, x22
8:  add     x22, x22, #1
    b       6b
7:  add     x21, x21, #1            // segmento
    cmp     x21, x22
    b.ge    9f
    // copiar percent-decodificando
    adrp    x20, bn_dl_raw
    add     x20, x20, :lo12:bn_dl_raw
    mov     w1, #0
10: cmp     x21, x22
    b.ge    11f
    cmp     w1, #200
    b.ge    11f
    ldrb    w0, [x21]
    cmp     w0, #'%'
    b.ne    12f
    add     x0, x21, #2
    cmp     x0, x22
    b.ge    12f
    ldrb    w0, [x21, #1]
    bl      bn_hexval
    cmp     w0, #0
    b.lt    12f
    mov     w3, w0
    ldrb    w0, [x21, #2]
    bl      bn_hexval
    cmp     w0, #0
    b.lt    12f
    lsl     w3, w3, #4
    orr     w0, w3, w0
    strb    w0, [x20, x1]
    add     w1, w1, #1
    add     x21, x21, #3
    b       10b
12: ldrb    w0, [x21]
    strb    w0, [x20, x1]
    add     w1, w1, #1
    add     x21, x21, #1
    b       10b
11: strb    wzr, [x20, x1]
    cbz     w1, 9f
    mov     w0, #1
    b       13f
9:  mov     w0, #0
13: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// bnet_download: ver cabecalho
bnet_download:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // url
    mov     x20, x1                 // nome sugerido
    mov     w21, w2                 // timeout
    mov     x22, x3                 // out caminho
    mov     w23, w4                 // out max
    cbz     x22, bn_dl_arg
    cmp     w23, #16
    b.lt    bn_dl_arg
    adrp    x0, bn_busy
    add     x0, x0, :lo12:bn_busy
    ldr     w0, [x0]
    cbnz    w0, bn_dl_busy
    adrp    x0, bn_busy
    add     x0, x0, :lo12:bn_busy
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, bn_ctype_ptr
    add     x0, x0, :lo12:bn_ctype_ptr
    str     xzr, [x0]
    adrp    x0, bn_extra_ptr
    add     x0, x0, :lo12:bn_extra_ptr
    str     xzr, [x0]
    adrp    x0, bn_referer_ptr
    add     x0, x0, :lo12:bn_referer_ptr
    str     xzr, [x0]
    mov     x0, x19
    adrp    x1, bn_dl_buf
    add     x1, x1, :lo12:bn_dl_buf
    mov     w2, #BN_DL_CAP
    mov     w3, w21
    mov     x4, #0
    mov     x5, #0
    mov     w6, #0
    mov     w7, #1                  // sem cache (Content-Disp.)
    bl      bn_setup
    cbnz    w0, bn_dl_done
    bl      bn_fetch_core
    cmp     w0, #0
    b.lt    bn_dl_done
    mov     w24, w0                 // bytes
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    cmp     w0, #200
    b.lt    bn_dl_status
    cmp     w0, #300
    b.ge    bn_dl_status
    // nome
    cbz     x20, 1f
    ldrb    w0, [x20]
    cbz     w0, 1f
    mov     x0, x20
    bl      bn_dl_sanitize
    b       2f
1:  bl      bn_dl_name_from_disp
    cbnz    w0, 3f
    bl      bn_dl_name_from_url
    cbnz    w0, 3f
    adrp    x0, bn_str_download
    add     x0, x0, :lo12:bn_str_download
    bl      bn_dl_sanitize
    b       2f
3:  adrp    x0, bn_dl_raw
    add     x0, x0, :lo12:bn_dl_raw
    bl      bn_dl_sanitize
2:  // pasta Downloads da casa do utilizador
    adrp    x0, bn_dl_home
    add     x0, x0, :lo12:bn_dl_home
    mov     w1, #256
    bl      users_home_path
    cmp     w0, #0
    b.lt    bn_dl_nosess
    adrp    x0, bn_dl_home
    add     x0, x0, :lo12:bn_dl_home
    bl      fs_mkdir                 // casa (ignorar ja existe)
    adrp    x0, bn_dl_dir
    add     x0, x0, :lo12:bn_dl_dir
    mov     w1, #256
    bl      bn_bld_init
    adrp    x0, bn_dl_home
    add     x0, x0, :lo12:bn_dl_home
    bl      bn_bld_str
    adrp    x0, bn_str_slash_downloads
    add     x0, x0, :lo12:bn_str_slash_downloads
    bl      bn_bld_str
    bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_dl_fs
    adrp    x0, bn_dl_dir
    add     x0, x0, :lo12:bn_dl_dir
    bl      fs_mkdir
    // caminho final com dedup " (n)"
    mov     w25, #1                 // tentativa
bn_dl_try:
    adrp    x0, bn_dl_path
    add     x0, x0, :lo12:bn_dl_path
    mov     w1, #512
    bl      bn_bld_init
    adrp    x0, bn_dl_dir
    add     x0, x0, :lo12:bn_dl_dir
    bl      bn_bld_str
    mov     w0, #'/'
    bl      bn_bld_ch
    cmp     w25, #1
    b.eq    4f
    // nome com " (n)" antes da extensao
    mov     w0, w25
    bl      bn_dl_bld_name_num
    b       5f
4:  adrp    x0, bn_dl_name
    add     x0, x0, :lo12:bn_dl_name
    bl      bn_bld_str
5:  bl      bn_bld_done
    cmp     w0, #0
    b.lt    bn_dl_fs
    adrp    x0, bn_dl_path
    add     x0, x0, :lo12:bn_dl_path
    adrp    x1, bn_stat_buf
    add     x1, x1, :lo12:bn_stat_buf
    bl      fs_stat_path
    cbnz    w0, bn_dl_free             // nao existe: livre
    add     w25, w25, #1
    cmp     w25, #99
    b.gt    bn_dl_fs
    b       bn_dl_try
bn_dl_free:
    adrp    x0, bn_dl_path
    add     x0, x0, :lo12:bn_dl_path
    bl      bn_strlen
    cmp     w0, w23
    b.ge    bn_dl_toobig
    mov     x0, x22
    mov     w1, w23
    adrp    x2, bn_dl_path
    add     x2, x2, :lo12:bn_dl_path
    bl      bn_strcpy_lim
    adrp    x0, bn_dl_path
    add     x0, x0, :lo12:bn_dl_path
    adrp    x1, bn_dl_buf
    add     x1, x1, :lo12:bn_dl_buf
    mov     w2, w24
    bl      fs_write_path
    cbnz    w0, bn_dl_fs
    mov     w0, w24
    b       bn_dl_done
bn_dl_status:
    mov     w0, #BN_E_STATUS
    b       bn_dl_done
bn_dl_nosess:
    mov     w0, #BN_E_NOSESS
    b       bn_dl_done
bn_dl_fs:
    mov     w0, #BN_E_FS
    b       bn_dl_done
bn_dl_toobig:
    mov     w0, #BN_E_TOOBIG
bn_dl_done:
    mov     w24, w0
    adrp    x0, bn_busy
    add     x0, x0, :lo12:bn_busy
    str     wzr, [x0]
    cmp     w24, #0
    b.ge    1f
    adrp    x0, bn_last_err
    add     x0, x0, :lo12:bn_last_err
    str     w24, [x0]
1:  mov     w0, w24
    b       bn_dl_ret
bn_dl_arg:
    mov     w0, #BN_E_ARG
    b       bn_dl_ret
bn_dl_busy:
    mov     w0, #BN_E_BUSY
bn_dl_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// bn_dl_bld_name_num: w0=n; junta bn_dl_name com " (n)" antes da
// extensao (ultimo '.' que nao seja o primeiro char)
bn_dl_bld_name_num:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w22, w0
    adrp    x19, bn_dl_name
    add     x19, x19, :lo12:bn_dl_name
    mov     x0, x19
    bl      bn_strlen
    mov     w20, w0                 // len
    mov     w21, #-1                // posicao do '.'
    mov     w1, #1
1:  cmp     w1, w20
    b.ge    2f
    ldrb    w0, [x19, x1]
    cmp     w0, #'.'
    b.ne    3f
    mov     w21, w1
3:  add     w1, w1, #1
    b       1b
2:  cmp     w21, #0
    b.lt    4f
    mov     x0, x19
    mov     w1, w21
    bl      bn_bld_mem
    b       5f
4:  mov     x0, x19
    bl      bn_bld_str
5:  adrp    x0, bn_str_space_paren
    add     x0, x0, :lo12:bn_str_space_paren
    bl      bn_bld_str
    uxtw    x0, w22
    bl      bn_bld_u64
    mov     w0, #')'
    bl      bn_bld_ch
    cmp     w21, #0
    b.lt    6f
    add     x0, x19, w21, uxtw
    bl      bn_bld_str
6:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// Getters e configuracao
// ------------------------------------------------------------
bnet_status:
    adrp    x0, bn_status
    add     x0, x0, :lo12:bn_status
    ldr     w0, [x0]
    ret
bnet_last_error:
    adrp    x0, bn_last_err
    add     x0, x0, :lo12:bn_last_err
    ldr     w0, [x0]
    ret
bnet_tls_error:
    adrp    x0, bn_tls_err
    add     x0, x0, :lo12:bn_tls_err
    ldr     w0, [x0]
    ret
bnet_x509_error:
    adrp    x0, bn_x509_err
    add     x0, x0, :lo12:bn_x509_err
    ldr     w0, [x0]
    ret
bnet_from_cache:
    adrp    x0, bn_from_cache
    add     x0, x0, :lo12:bn_from_cache
    ldr     w0, [x0]
    ret
bnet_redirect_count:
    adrp    x0, bn_redirects
    add     x0, x0, :lo12:bn_redirects
    ldr     w0, [x0]
    ret
bnet_redirect_downgraded:
    adrp    x0, bn_downgraded
    add     x0, x0, :lo12:bn_downgraded
    ldr     w0, [x0]
    ret

// bn_get_str: x0=out w1=max x2=src -> len copiado
bn_get_str:
    cbz     x0, 9f
    cmp     w1, #1
    b.lt    9f
    stp     x29, x30, [sp, #-16]!
    bl      bn_strcpy_lim
    ldp     x29, x30, [sp], #16
    ret
9:  mov     w0, #0
    ret

bnet_final_url:
    adrp    x2, bn_final_url
    add     x2, x2, :lo12:bn_final_url
    b       bn_get_str
bnet_content_type:
    adrp    x2, bn_ctype
    add     x2, x2, :lo12:bn_ctype
    b       bn_get_str

bnet_set_private:
    adrp    x1, bn_private
    add     x1, x1, :lo12:bn_private
    cmp     w0, #0
    b.eq    1f
    mov     w0, #1
1:  str     w0, [x1]
    ret

// bnet_set_user_agent: x0=str ou NULL (repor omissao)
bnet_set_user_agent:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    adrp    x0, bn_ua
    add     x0, x0, :lo12:bn_ua
    mov     w1, #160
    cbz     x19, 1f
    mov     x2, x19
    b       2f
1:  adrp    x2, bn_str_ua_default
    add     x2, x2, :lo12:bn_str_ua_default
2:  bl      bn_strcpy_lim
    ldp     x19, x30, [sp], #16
    ret

// bnet_header: x0=nome x1=out w2=max -> len ou -1
bnet_header:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // nome
    mov     x20, x1                 // out
    mov     w21, w2
    cbz     x19, bn_bh_err
    cbz     x20, bn_bh_err
    cmp     w21, #1
    b.lt    bn_bh_err
    mov     x0, x19
    bl      bn_strlen
    mov     w22, w0                 // nome len
    adrp    x23, bn_hdr_buf
    add     x23, x23, :lo12:bn_hdr_buf
    // saltar linha de estado
1:  ldrb    w0, [x23]
    cbz     w0, bn_bh_err
    add     x23, x23, #1
    cmp     w0, #10
    b.ne    1b
bn_bh_line:
    ldrb    w0, [x23]
    cbz     w0, bn_bh_err
    cmp     w0, #13
    b.eq    bn_bh_err
    mov     x24, x23
2:  ldrb    w0, [x24]
    cbz     w0, 3f
    cmp     w0, #13
    b.eq    3f
    cmp     w0, #10
    b.eq    3f
    add     x24, x24, #1
    b       2b
3:  // ':' na linha?
    mov     x0, x23
4:  cmp     x0, x24
    b.ge    bn_bh_next
    ldrb    w1, [x0]
    cmp     w1, #':'
    b.eq    5f
    add     x0, x0, #1
    b       4b
5:  sub     x1, x0, x23
    cmp     w1, w22
    b.ne    bn_bh_next
    str     x0, [sp, #56]
    mov     x0, x23
    mov     w1, w22
    mov     x2, x19
    bl      bn_eq_ci
    cbz     w0, bn_bh_next
    ldr     x0, [sp, #56]
    add     x0, x0, #1
    sub     x1, x24, x0
    bl      bn_trim
    mov     x2, x0
    mov     w3, w1
    mov     x0, x20
    mov     w1, w21
    bl      bn_copy_lim
    b       bn_bh_ret
bn_bh_next:
    mov     x23, x24
6:  ldrb    w0, [x23]
    cbz     w0, bn_bh_err
    add     x23, x23, #1
    cmp     w0, #10
    b.ne    6b
    b       bn_bh_line
bn_bh_err:
    mov     w0, #-1
bn_bh_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Dados
// ------------------------------------------------------------
.section .rodata,"a",@progbits
.align 3
bn_str_http:        .asciz "http://"
bn_str_https:       .asciz "https://"
bn_str_http_slash:  .asciz "http:"
bn_str_https_slash: .asciz "https:"
bn_str_http_slash2: .asciz "HTTP/"
bn_str_http11:      .asciz "http/1.1"
bn_str_http11_req:  .asciz " HTTP/1.1\r\nHost: "
bn_str_req_ua:      .asciz "\r\nUser-Agent: "
bn_str_ua_default:  .asciz "Mozilla/5.0 (PiOS-ASM; Raspberry Pi) Navegador/0.13"
bn_str_req_fixed:   .asciz "\r\nAccept: */*\r\nAccept-Language: pt-BR,pt;q=0.9,en;q=0.5\r\nAccept-Encoding: gzip, deflate\r\nConnection: keep-alive\r\n"
bn_str_req_referer: .asciz "Referer: "
bn_str_req_inm:     .asciz "If-None-Match: "
bn_str_req_ims:     .asciz "If-Modified-Since: "
bn_str_req_nocache: .asciz "Cache-Control: no-cache\r\n"
bn_str_req_ctype:   .asciz "Content-Type: "
bn_str_form_ctype:  .asciz "application/x-www-form-urlencoded"
bn_str_req_clen:    .asciz "\r\nContent-Length: "
bn_str_cookie_hdr:  .asciz "Cookie: "
bn_str_semi_space:  .asciz "; "
bn_str_crlf:        .asciz "\r\n"
bn_str_get:         .asciz "GET"
bn_str_head:        .asciz "HEAD"
bn_str_post:        .asciz "POST"
bn_str_hex:         .asciz "0123456789ABCDEF"
bn_str_path_ok:     .asciz "-._~!$&'()*+,;=:@/[]"
bn_str_months:      .ascii "JanFebMarAprMayJunJulAugSepOctNovDec"
bn_str_ck_domain:   .asciz "domain"
bn_str_ck_path:     .asciz "path"
bn_str_ck_secure:   .asciz "secure"
bn_str_ck_httponly: .asciz "httponly"
bn_str_ck_maxage:   .asciz "max-age"
bn_str_ck_expires:  .asciz "expires"
bn_str_ck_pfx_secure:.asciz "__secure-"
bn_str_ck_pfx_host: .asciz "__host-"
bn_str_cook_magic:  .asciz "PIOSCOOK1\n"
bn_str_h_clen:      .asciz "content-length"
bn_str_h_tenc:      .asciz "transfer-encoding"
bn_str_h_cenc:      .asciz "content-encoding"
bn_str_h_location:  .asciz "location"
bn_str_h_ctype:     .asciz "content-type"
bn_str_h_disp:      .asciz "content-disposition"
bn_str_h_setcookie: .asciz "set-cookie"
bn_str_h_cc:        .asciz "cache-control"
bn_str_h_expires:   .asciz "expires"
bn_str_h_etag:      .asciz "etag"
bn_str_h_lastmod:   .asciz "last-modified"
bn_str_h_conn:      .asciz "connection"
bn_str_h_vary:      .asciz "vary"
bn_str_chunked:     .asciz "chunked"
bn_str_gzip:        .asciz "gzip"
bn_str_xgzip:       .asciz "x-gzip"
bn_str_deflate:     .asciz "deflate"
bn_str_identity:    .asciz "identity"
bn_str_close:       .asciz "close"
bn_str_keepalive:   .asciz "keep-alive"
bn_str_cc_nostore:  .asciz "no-store"
bn_str_cc_nocache:  .asciz "no-cache"
bn_str_cc_private:  .asciz "private"
bn_str_cc_maxage:   .asciz "max-age"
bn_str_download:    .asciz "download"
bn_str_filename:    .asciz "filename="
bn_str_filename_star:.asciz "filename*="
bn_str_slash_downloads:.asciz "/Downloads"
bn_str_space_paren: .asciz " ("

.section .data,"aw",@progbits
.align 3
bn_ua:              .asciz "Mozilla/5.0 (PiOS-ASM; Raspberry Pi) Navegador/0.13"
                    .space 160 - (. - bn_ua)

.section .bss,"aw",@nobits
.align 3
bn_busy:            .word 0
bn_private:         .word 0
bn_scheme:          .word 0
bn_prev_scheme:     .word 0
bn_port:            .word 0
bn_status:          .word 0
bn_http_minor:      .word 0
bn_redirects:       .word 0
bn_downgraded:      .word 0
bn_from_cache:      .word 0
bn_last_err:        .word 0
bn_tls_err:         .word 0
bn_x509_err:        .word 0
bn_is_get:          .word 0
bn_is_head:         .word 0
bn_req_flags:       .word 0
bn_body_len:        .word 0
bnet_progress_hook: .quad 0
bnet_progress_total: .word 0
bn_wait_n:          .word 0
bn_out_cap:         .word 0
bn_final_len:       .word 0
bn_cl:              .word 0
bn_chunked:         .word 0
bn_conn_close:      .word 0
bn_conn_keepalive:  .word 0
bn_encoding:        .word 0
bn_set_cookie_seen: .word 0
bn_vary_seen:       .word 0
bn_cc_nostore:      .word 0
bn_cc_maxage:       .word 0
bn_expires_ttl:     .word 0
bn_hdr_len:         .word 0
bn_can_reuse:       .word 0
bn_no_body:         .word 0
bn_reused:          .word 0
bn_resp_started:    .word 0
bn_reval_active:    .word 0
bn_reval_idx:       .word 0
bn_pool_valid:      .word 0
bn_pool_tls:        .word 0
bn_pool_scheme:     .word 0
bn_pool_port:       .word 0
bn_rx_pos:          .word 0
bn_rx_len:          .word 0
bn_rx_eof:          .word 0
bn_rx_clean:        .word 0
bn_rx_err:          .word 0
bn_sink_cap:        .word 0
bn_sink_len:        .word 0
bn_sink_discard:    .word 0
bn_raw_len:         .word 0
bn_bld_cap:         .word 0
bn_bld_len:         .word 0
bn_bld_err:         .word 0
bn_ck_flags:        .word 0
bn_ck_hostonly:     .word 0
bn_ck_maxage_seen:  .word 0
bn_ck_attrlen:      .word 0
bn_ck_evict:        .word 0
bn_cache_hits:      .word 0
bn_cache_misses:    .word 0
bn_cache_evict:     .word 0
.align 3
bn_deadline:        .quad 0
bn_out:             .quad 0
bn_body_ptr:        .quad 0
bn_ctype_ptr:       .quad 0
bn_extra_ptr:       .quad 0
bn_referer_ptr:     .quad 0
bn_sink_ptr:        .quad 0
bn_bld_base:        .quad 0
bn_ck_expires:      .quad 0
bn_ck_maxage:       .quad 0
bn_ck_attrval:      .quad 0
bn_ser_ptr:         .quad 0
bn_ser_end:         .quad 0
bn_ip:              .space 4
bn_method:          .space 16
bn_host:            .space BN_HOST_MAX
bn_pool_host:       .space BN_HOST_MAX
bn_path:            .space BN_PATH_MAX
bn_tmp_path:        .space BN_PATH_MAX
bn_tmp_path2:       .space BN_PATH_MAX
bn_tmp_query:       .space BN_PATH_MAX
bn_res_basepath:    .space BN_PATH_MAX
bn_cur_url:         .space BN_URL_MAX
bn_next_url:        .space BN_URL_MAX
bn_final_url:       .space BN_URL_MAX
bn_location:        .space BN_URL_MAX
bn_tmp_url:         .space BN_URL_MAX
bn_res_baseurl:     .space BN_URL_MAX
bn_res_cand:        .space BN_URL_MAX
bn_res_origin:      .space 320
bn_ctype:           .space 128
bn_disp:            .space 512
bn_etag:            .space 160
bn_lastmod:         .space 80
bn_cond_etag:       .space 160
bn_cond_lastmod:    .space 80
bn_req_struct:      .space 72
bn_ck_domain:       .space 128
bn_ck_domain_tmp:   .space 128
bn_ck_path:         .space 128
bn_ck_name:         .space 64
bn_ck_value:        .space 256
bn_ck_sent:         .space BN_COOKIE_N
bn_dl_home:         .space 256
bn_dl_dir:          .space 256
bn_dl_path:         .space 512
bn_dl_name:         .space 128
bn_dl_raw:          .space 208
bn_stat_buf:        .space 288
bn_req_buf:         .space BN_REQ_CAP
bn_line_buf:        .space 8192
bn_rx_buf:          .space 8192
bn_hdr_buf:         .space BN_HDR_CAP
bn_cookie_file_buf: .space 32768
bn_cookies:         .space BN_COOKIE_N * BN_COOKIE_REC
bn_raw_buf:         .space BN_RAW_CAP
bn_cache:           .space BN_CACHE_N * BN_CACHE_REC
bn_dl_buf:          .space BN_DL_CAP
