.section .text,"ax",@progbits
// ============================================================
// tls.S - Cliente TLS 1.3 (RFC 8446) em assembly AArch64,
// sobre a ligacao TCP unica de net.S (tcp_*). v0.10. Desenvolvido por tiagoclc. Nada testado em Pi real;
// prova em tools/test_tls.py (Unicorn + openssl s_server
// local via ponte TCP simulada + vetores RFC 8448).
//
// API publica (uma ligacao de cada vez, como tcp_*):
//   tls_connect(x0=ptr ip4 ordem de rede, w1=porta,
//               x2=hostname, x3=hostname_len) -> w0=0 ou <0
//     Bloqueante (prazo 20 s): TCP + handshake completo.
//     SNI omitido se hostname for literal IPv4. ALPN oferece
//     so "http/1.1"; se o servidor escolher outro, aborta.
//     Sem relogio de parede (wall_now_unix_ms<0, NTP por
//     sincronizar) falha com TLS_E_CLOCK antes de ligar:
//     sem epoch nao ha como verificar validade do certificado
//     e aceitar as cegas seria pior. Quem chama pode repetir.
//   tls_send(x0=buf, w1=len) -> w0=len ou <0 (bloqueante,
//     fragmenta em registos <=16384; KeyUpdate automatico a
//     cada 2^20 registos enviados e em resposta a pedido)
//   tls_recv(x0=buf, w1=max) -> w0>0 bytes, 0=nenhum por
//     agora (nao bloqueia: faz um net_poll e tenta ler um
//     registo), -1=fechado/erro (ver tls_last_error).
//     Processa NewSessionTicket (ignora), KeyUpdate do
//     servidor (roda a chave e agenda o nosso), alertas e
//     close_notify. EOF TCP sem close_notify e erro
//     (TLS_E_CLOSED), nao fecho limpo.
//   tls_close() -> w0=0. close_notify cifrado + tcp_close.
//     Idempotente. Nao espera o close_notify do par.
//   tls_last_error() -> w0 (0 ou codigo TLS_E_* abaixo)
//   tls_last_alert() -> w0 descricao do ultimo alerta
//     recebido ou -1 se nenhum.
//   tls_get_state() -> w0: 0 fechado 1 handshake 2 aberto
//     3 fechado pelo par (close_notify) 4 erro
//   tls_get_suite() -> w0 suite negociada (0x1301..0x1303)
//   tls_alpn(x0=out, w1=max) -> w0 bytes copiados do ALPN
//     escolhido (0 se o servidor nao escolheu nenhum)
//   tls_key_update() -> w0=0/<0 (KeyUpdate nosso, voluntario)
//   tls_upgrade(x0=hostname, x1=len) -> w0=0/<0: STARTTLS
//     sobre o TCP ja estabelecido (mesmo handshake e
//     verificacao; nao liga TCP novo). Quem chama garante
//     que nao restam bytes em texto simples por ler.
//   tls_last_x509_error() -> w0 codigo cru de
//     x509_verify_chain (tls_x509.S: -3 expirado, -4 ainda
//     nao valido, -5 nome, ...) ou 0.
//   tls_set_alpn(x0=ptr, x1=len) -> w0=0/-1: ALPN a oferecer
//     nas proximas ligacoes (omissao "http/1.1"; len=0 nao
//     oferece ALPN -- usar no correio SMTPS/IMAPS, onde
//     http/1.1 pode ser recusado). Se o servidor escolher
//     um ALPN diferente do oferecido, aborta (TLS_E_ALPN).
//   tls_entropy_state() -> w0 bits da ultima geracao:
//     1=RNG hardware, 2=jitter/estado misturado,
//     4=FRACA (so jitter/estado, sem RNG hardware),
//     8=gancho externo tls_entropy_hook.
//
// Erros (tls_connect/tls_send devolvem o codigo; tls_recv
// devolve -1 e o codigo fica em tls_last_error):
//   -1 estado/generico   -2 TCP        -3 prazo esgotado
//   -4 entropia          -5 sem relogio (NTP)
//   -6 protocolo/decode  -7 suite/grupo/alg nao suportado
//   -8 certificado (x509_verify_chain recusou)
//   -9 CertificateVerify -10 Finished  -11 AEAD (registo)
//   -12 alerta recebido  -13 ALPN      -14 HelloRetryRequest
//   -15 hostname invalido -16 registo/transcript grande
//   -17 fechado pelo par sem close_notify
//   -18 primitiva cripto (tls_crypto.S/tls_x509.S) falhou
// Em erro de protocolo envia alerta fatal (cifrado se ja
// houver chaves de handshake/aplicacao, claro antes disso)
// e fecha o TCP. Segredos sao apagados ao fechar/abortar.
//
// Suites: TLS_CHACHA20_POLY1305_SHA256 (0x1303, preferida,
// crypto.S), TLS_AES_128_GCM_SHA256 (0x1301),
// TLS_AES_256_GCM_SHA384 (0x1302). Grupos: x25519 (0x001d) e
// secp256r1 (0x0017), key_share dos dois no ClientHello.
// HelloRetryRequest tratado (um retry, cookie ecoado,
// transcript message_hash RFC 8446 4.4.1). Assinaturas
// CertificateVerify: ecdsa_secp256r1_sha256 (0403),
// ecdsa_secp384r1_sha384 (0503), ed25519 (0807),
// rsa_pss_rsae_sha256/384/512 (0804/0805/0806). RSA PKCS#1
// v1.5 nao e aceite (proibido no TLS 1.3). Sem PSK, sem
// 0-RTT, sem retoma de sessao (tickets ignorados), sem
// certificado de cliente (CertificateRequest responde com
// Certificate vazio; autenticacao pos-handshake nao e
// oferecida e e recusada). CCS dummy de compatibilidade
// enviado apos cada ClientHello e aceite do servidor.
//
// ENTROPIA HONESTA: tls_entropy mistura, por esta ordem,
// (a) RNG de hardware BCM2837/BCM2711 (PERI+0x104000,
// Pi 3/Pi 4 via hal_board; FIFO com warmup, timeout e
// sanidade), (b) jitter do contador cntpct_el0 em voltas
// de trabalho variavel, (c) estado persistente com ratchet
// (SHA-256 com separacao de dominio; o estado roda a cada
// geracao e mistura MIDR, relogio de parede e contador).
// Pi 5 (BCM2712) nao tem endereco de RNG confirmado neste
// projeto: NAO se adivinha MMIO, cai para jitter/estado e
// tls_entropy_state() acende o bit 4 (fraca). Quem quiser
// falhar fechado sem RNG de hardware poe
// tls_entropy_require_hw=1 (variavel) e tls_connect passa a
// devolver TLS_E_ENTROPY. Gancho tls_entropy_hook (.quad,
// 0=desligado): se nao-zero e chamado como
// hook(x0=buf,w1=len)->w0=0/<0 e substitui tudo (testes e
// futura fonte melhor da integracao). Sem auditoria de
// canais laterais; comparacoes de Finished/tag sao em
// tempo constante, o resto nao promete ser.
//
// EXTERNS (tls_crypto.S/tls_x509.S na mesma TU):
//   sha384_hash(x0=buf,x1=len,x2=out48)
//   aes128_gcm_seal/open, aes256_gcm_seal/open:
//     (x0=chave,x1=nonce12,x2=aad,x3=aad_len,x4=entrada,
//      x5=len,x6=saida,x7=tag16) -> w0=0 ok/-1 tag ma.
//     Entrada e saida podem ser o mesmo buffer.
//   p256_public(x0=priv32,x1=pub65_out) -> w0=0/-1
//     (priv em [1,n-1]; pub = 04||X||Y)
//   p256_ecdh(x0=priv32,x1=peer_pub65,x2=shared32_out)
//     -> w0=0/-1 (valida ponto na curva; shared = X BE)
//   ecdsa_p256_verify_der(x0=pub65,x1=hash32,x2=32,
//     x3=sig_der,x4=sig_len) -> w0=0/-1
//   ecdsa_p384_verify_der(x0=pub97,x1=hash48,x2=48,
//     x3=sig_der,x4=sig_len) -> w0=0/-1
//   rsa_pss_verify(x0=modulo,x1=mod_len,x2=expoente,
//     x3=exp_len,x4=sig,x5=msg_hash,w6=hash_id 256/384/512,
//     w7=salt_len) -> w0=0/-1. tls.S extrai modulo/
//     expoente do SPKI da folha e passa salt_len=hash_len
//     (TLS 1.3); MGF1 com o mesmo hash, emBits=modBits-1.
//   ed25519_verify(x0=pub32,x1=msg,x2=len,x3=sig64)
//     -> w0=0/-1
//  X.509 (tls_x509.S):
//   x509_verify_chain(x0=certs,x1=len_total,x2=hostname,
//     x3=hostname_len,x4=epoch_seg) -> w0=0 ok/<0 erro.
//     FORMATO DE certs (ABI de tls_x509.S): repeticao de
//     [u32 LE comprimento][DER] por certificado, folha
//     primeiro, extensoes do Certificate ja retiradas.
//  Existentes: fs4_sha256(x0,x1,x2=out32),
//   crypto_sha512(x0,x1,x2=out64),
//   crypto_x25519(x0=out32,x1=escalar,x2=u32)->w0,
//   crypto_chacha20poly1305_seal/open (mesma assinatura
//   dos aes*_gcm_* acima),
//   tcp_connect(x0=ptr ip4,w1=porta)->w0 0/1/2/3,
//   tcp_send(x0,w1)->w0 aceites, tcp_recv(x0,w1)->w0 lidos,
//   tcp_close(), net_poll(), net_now_ms()->x0,
//   wall_now_unix_ms()->x0 epoch ms ou -1,
//   variaveis tcp_state/tcp_eof (net.S), hal_board (hal.S).
//
// Limites: transcript <=16384 B e cadeia <=12288 B (cadeias
// RSA-4096 com 3 certificados cabem; acima disso
// TLS_E_TOOBIG), registo recebido <=18432 B de payload,
// mensagem handshake <=16380 B, hostname <=253 B, cookie
// HRR <=1024 B. Buffers em .bss ~86 KiB no total.
// ============================================================

.equ TLS_E_STATE,    -1
.equ TLS_E_TCP,      -2
.equ TLS_E_TIMEOUT,  -3
.equ TLS_E_ENTROPY,  -4
.equ TLS_E_CLOCK,    -5
.equ TLS_E_PROTO,    -6
.equ TLS_E_UNSUP,    -7
.equ TLS_E_CERT,     -8
.equ TLS_E_CV,       -9
.equ TLS_E_FINISHED, -10
.equ TLS_E_AEAD,     -11
.equ TLS_E_ALERT,    -12
.equ TLS_E_ALPN,     -13
.equ TLS_E_HRR,      -14
.equ TLS_E_HOSTNAME, -15
.equ TLS_E_TOOBIG,   -16
.equ TLS_E_CLOSED,   -17
.equ TLS_E_CRYPTO,   -18

.equ TLS_AL_CLOSE,       0
.equ TLS_AL_UNEXPECTED,  10
.equ TLS_AL_BAD_MAC,     20
.equ TLS_AL_OVERFLOW,    22
.equ TLS_AL_HS_FAILURE,  40
.equ TLS_AL_BAD_CERT,    42
.equ TLS_AL_ILLEGAL,     47
.equ TLS_AL_DECODE,      50
.equ TLS_AL_DECRYPT,     51
.equ TLS_AL_VERSION,     70
.equ TLS_AL_INTERNAL,    80
.equ TLS_AL_MISSING_EXT, 109
.equ TLS_AL_UNSUP_EXT,   110
.equ TLS_AL_CERT_REQ,    116
.equ TLS_AL_NO_ALPN,     120

.equ TLS_SUITE_AES128, 0x1301
.equ TLS_SUITE_AES256, 0x1302
.equ TLS_SUITE_CHACHA, 0x1303
.equ TLS_GROUP_X25519, 0x001d
.equ TLS_GROUP_P256,   0x0017

.equ TLS_TRANSCRIPT_CAP, 16384
.equ TLS_RX_CAP,         18448
.equ TLS_PLAIN_CAP,      16400
.equ TLS_HS_CAP,         16384
.equ TLS_CERT_CAP,       12288
.equ TLS_TX_CAP,         16432
.equ TLS_CH_CAP,         1536
.equ TLS_COOKIE_CAP,     1024
.equ TLS_TIMEOUT_MS,     20000

// ------------------------------------------------------------
// Utilitarios (preservam x19-x28)
// ------------------------------------------------------------
// tls_copy: x0=dst x1=src x2=len (preserva x0-x2)
tls_copy:
    mov     x9, #0
1:  cmp     x9, x2
    b.ge    2f
    ldrb    w10, [x1, x9]
    strb    w10, [x0, x9]
    add     x9, x9, #1
    b       1b
2:  ret

// tls_zero: x0=dst x1=len (preserva x0-x1)
tls_zero:
    mov     x9, #0
1:  cmp     x9, x1
    b.ge    2f
    strb    wzr, [x0, x9]
    add     x9, x9, #1
    b       1b
2:  ret

// tls_cmp_ct: x0=a x1=b x2=len -> w0=0 iguais / 1 diferentes
tls_cmp_ct:
    mov     w9, #0
    mov     x10, #0
1:  cmp     x10, x2
    b.ge    2f
    ldrb    w11, [x0, x10]
    ldrb    w12, [x1, x10]
    eor     w11, w11, w12
    orr     w9, w9, w11
    add     x10, x10, #1
    b       1b
2:  cmp     w9, #0
    cset    w0, ne
    ret

// tls_strlen: x0=cstr -> x0=len
tls_strlen:
    mov     x9, #0
1:  ldrb    w10, [x0, x9]
    cbz     w10, 2f
    add     x9, x9, #1
    b       1b
2:  mov     x0, x9
    ret

// Leitor com limites: tls_rd_ptr/tls_rd_end/tls_rd_err
tls_rd_init:                        // x0=ptr x1=len
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    str     x0, [x9]
    add     x10, x0, x1
    adrp    x9, tls_rd_end
    add     x9, x9, :lo12:tls_rd_end
    str     x10, [x9]
    adrp    x9, tls_rd_err
    add     x9, x9, :lo12:tls_rd_err
    str     wzr, [x9]
    ret

tls_rremain:                        // -> w0 bytes restantes
    adrp    x9, tls_rd_end
    add     x9, x9, :lo12:tls_rd_end
    ldr     x9, [x9]
    adrp    x10, tls_rd_ptr
    add     x10, x10, :lo12:tls_rd_ptr
    ldr     x10, [x10]
    sub     x9, x9, x10
    mov     w0, w9
    ret

tls_rptr:                           // -> x0 cursor
    adrp    x0, tls_rd_ptr
    add     x0, x0, :lo12:tls_rd_ptr
    ldr     x0, [x0]
    ret

// tls_rneed: x0=n -> w0=0 ok/-1 (marca tls_rd_err)
tls_rneed:
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    ldr     x9, [x9]
    add     x9, x9, x0
    adrp    x10, tls_rd_end
    add     x10, x10, :lo12:tls_rd_end
    ldr     x10, [x10]
    cmp     x9, x10
    b.hi    1f
    mov     w0, #0
    ret
1:  adrp    x9, tls_rd_err
    add     x9, x9, :lo12:tls_rd_err
    mov     w10, #1
    str     w10, [x9]
    mov     w0, #-1
    ret

tls_r8:                             // -> w0 byte ou -1
    stp     x19, x30, [sp, #-16]!
    mov     x0, #1
    bl      tls_rneed
    cbnz    w0, 9f
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    ldr     x10, [x9]
    ldrb    w0, [x10]
    add     x10, x10, #1
    str     x10, [x9]
9:  ldp     x19, x30, [sp], #16
    ret

tls_r16:                            // -> w0 u16 BE ou -1
    stp     x19, x30, [sp, #-16]!
    mov     x0, #2
    bl      tls_rneed
    cbnz    w0, 9f
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    ldr     x10, [x9]
    ldrb    w0, [x10]
    ldrb    w11, [x10, #1]
    lsl     w0, w0, #8
    orr     w0, w0, w11
    add     x10, x10, #2
    str     x10, [x9]
9:  ldp     x19, x30, [sp], #16
    ret

tls_r24:                            // -> w0 u24 BE ou -1
    stp     x19, x30, [sp, #-16]!
    mov     x0, #3
    bl      tls_rneed
    cbnz    w0, 9f
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    ldr     x10, [x9]
    ldrb    w0, [x10]
    ldrb    w11, [x10, #1]
    ldrb    w12, [x10, #2]
    lsl     w0, w0, #16
    lsl     w11, w11, #8
    orr     w0, w0, w11
    orr     w0, w0, w12
    add     x10, x10, #3
    str     x10, [x9]
9:  ldp     x19, x30, [sp], #16
    ret

tls_rskip:                          // x0=n -> w0=0/-1
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x20, x0
    bl      tls_rneed
    cbnz    w0, 9f
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    ldr     x10, [x9]
    add     x10, x10, x20
    str     x10, [x9]
    mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

tls_rbytes:                         // x0=dst x1=n -> w0=0/-1
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x1
    bl      tls_rneed
    cbnz    w0, 9f
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    ldr     x21, [x9]
    mov     x0, x19
    mov     x1, x21
    mov     x2, x20
    bl      tls_copy
    add     x21, x21, x20
    adrp    x9, tls_rd_ptr
    add     x9, x9, :lo12:tls_rd_ptr
    str     x21, [x9]
    mov     w0, #0
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// Construtor com limites: tls_bld_start/ptr/end/err
tls_bld_init:                       // x0=ptr x1=cap
    adrp    x9, tls_bld_start
    add     x9, x9, :lo12:tls_bld_start
    str     x0, [x9]
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    str     x0, [x9]
    add     x10, x0, x1
    adrp    x9, tls_bld_end
    add     x9, x9, :lo12:tls_bld_end
    str     x10, [x9]
    adrp    x9, tls_bld_err
    add     x9, x9, :lo12:tls_bld_err
    str     wzr, [x9]
    ret

tls_bld_now:                        // -> x0 cursor
    adrp    x0, tls_bld_ptr
    add     x0, x0, :lo12:tls_bld_ptr
    ldr     x0, [x0]
    ret

tls_bld_len:                        // -> w0 bytes escritos
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    ldr     x9, [x9]
    adrp    x10, tls_bld_start
    add     x10, x10, :lo12:tls_bld_start
    ldr     x10, [x10]
    sub     x9, x9, x10
    mov     w0, w9
    ret

// tls_bneed: x0=n -> w0=0/-1 (marca tls_bld_err)
tls_bneed:
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    ldr     x9, [x9]
    add     x9, x9, x0
    adrp    x10, tls_bld_end
    add     x10, x10, :lo12:tls_bld_end
    ldr     x10, [x10]
    cmp     x9, x10
    b.hi    1f
    mov     w0, #0
    ret
1:  adrp    x9, tls_bld_err
    add     x9, x9, :lo12:tls_bld_err
    mov     w10, #1
    str     w10, [x9]
    mov     w0, #-1
    ret

tls_b8:                             // w0=byte
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     x0, #1
    bl      tls_bneed
    cbnz    w0, 9f
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    ldr     x10, [x9]
    strb    w19, [x10]
    add     x10, x10, #1
    str     x10, [x9]
9:  ldp     x19, x30, [sp], #16
    ret

tls_b16:                            // w0=u16 BE
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     x0, #2
    bl      tls_bneed
    cbnz    w0, 9f
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    ldr     x10, [x9]
    lsr     w11, w19, #8
    strb    w11, [x10]
    strb    w19, [x10, #1]
    add     x10, x10, #2
    str     x10, [x9]
9:  ldp     x19, x30, [sp], #16
    ret

tls_b24:                            // w0=u24 BE
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     x0, #3
    bl      tls_bneed
    cbnz    w0, 9f
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    ldr     x10, [x9]
    lsr     w11, w19, #16
    strb    w11, [x10]
    lsr     w11, w19, #8
    strb    w11, [x10, #1]
    strb    w19, [x10, #2]
    add     x10, x10, #3
    str     x10, [x9]
9:  ldp     x19, x30, [sp], #16
    ret

tls_bbytes:                         // x0=src x1=n
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x1
    bl      tls_bneed
    cbnz    w0, 9f
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    ldr     x21, [x9]
    mov     x0, x21
    mov     x1, x19
    mov     x2, x20
    bl      tls_copy
    add     x21, x21, x20
    adrp    x9, tls_bld_ptr
    add     x9, x9, :lo12:tls_bld_ptr
    str     x21, [x9]
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

tls_patch16:                        // x0=ptr w1=valor BE
    lsr     w9, w1, #8
    strb    w9, [x0]
    strb    w1, [x0, #1]
    ret

tls_patch24:                        // x0=ptr w1=valor BE
    lsr     w9, w1, #16
    strb    w9, [x0]
    lsr     w9, w1, #8
    strb    w9, [x0, #1]
    strb    w1, [x0, #2]
    ret

// tls_now_deadline: x0=ms a somar -> x0=prazo absoluto
tls_now_deadline:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      net_now_ms
    add     x0, x0, x19
    ldp     x19, x30, [sp], #16
    ret

// tls_expired: x0=prazo -> w0=1 se agora>=prazo
tls_expired:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      net_now_ms
    cmp     x0, x19
    cset    w0, ge
    ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Entropia (ver cabecalho: honesta, com bit de fraca)
// ------------------------------------------------------------
// tls_hw_rng: x0=dst64 -> w0=1 se leu 16 palavras sadias
// BCM2837/BCM2711: CTRL +0x00 (bit0 enable), STATUS +0x04
// (bits 31:24 = palavras na FIFO; escrita = warmup),
// DATA +0x08, FF_THRESHOLD +0x0C. Pi 5: sem endereco
// confirmado, nao tenta.
tls_hw_rng:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0                 // dst
    adrp    x9, hal_board
    add     x9, x9, :lo12:hal_board
    ldr     w9, [x9]
    cmp     w9, #3
    b.eq    1f
    cmp     w9, #4
    b.ne    8f
    movz    x20, #16384        // Pi 4 BCM2711
    movk    x20, #65040, lsl #16
    b       2f
1:  movz    x20, #16384        // Pi 3 BCM2837
    movk    x20, #16144, lsl #16
2:  ldr     w9, [x20]               // CTRL
    tst     w9, #1
    b.ne    3f
    movz    w9, #0            // warmup
    movk    w9, #4, lsl #16
    str     w9, [x20, #4]           // STATUS
    mov     w9, #1
    str     w9, [x20]               // CTRL enable
3:  mov     w21, #0                 // palavras lidas
4:  cmp     w21, #16
    b.ge    6f
    movz    x9, #33920            // timeout em voltas
    movk    x9, #30, lsl #16
5:  ldr     w10, [x20, #4]          // STATUS
    lsr     w10, w10, #24
    cbnz    w10, 55f
    subs    x9, x9, #1
    b.ne    5b
    b       8f                       // FIFO nao enche: sem RNG
55: ldr     w10, [x20, #8]          // DATA
    str     w10, [x19, w21, uxtw #2]
    add     w21, w21, #1
    b       4b
6:  // sanidade: nem tudo zero, nem tudo igual
    ldr     w9, [x19]
    mov     w10, #0                 // OR de todas
    mov     w11, #0                 // 1 se alguma difere da 1a
    mov     w12, #0
61: ldr     w13, [x19, w12, uxtw #2]
    orr     w10, w10, w13
    cmp     w13, w9
    cset    w14, ne
    orr     w11, w11, w14
    add     w12, w12, #1
    cmp     w12, #16
    b.lt    61b
    cbz     w10, 8f
    cbz     w11, 8f
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_entropy: x0=buf w1=len -> w0=0 ou TLS_E_ENTROPY
tls_entropy:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0                 // buf
    mov     w20, w1                 // len
    cbz     x19, 90f
    cmp     w20, #0
    b.le    90f
    adrp    x9, tls_entropy_hook
    add     x9, x9, :lo12:tls_entropy_hook
    ldr     x9, [x9]
    cbz     x9, 1f
    mov     x0, x19
    mov     w1, w20
    blr     x9
    cbnz    w0, 90f
    adrp    x9, tls_ent_state
    add     x9, x9, :lo12:tls_ent_state
    mov     w10, #8
    str     w10, [x9]
    mov     w0, #0
    b       99f
1:  // pool zerado (128 B): [0..63] RNG hw, [64..127] jitter
    adrp    x0, tls_ent_pool
    add     x0, x0, :lo12:tls_ent_pool
    mov     x1, #128
    bl      tls_zero
    adrp    x0, tls_ent_pool
    add     x0, x0, :lo12:tls_ent_pool
    bl      tls_hw_rng
    mov     w21, w0                 // hw_ok
    adrp    x9, tls_entropy_require_hw
    add     x9, x9, :lo12:tls_entropy_require_hw
    ldr     w9, [x9]
    cbz     w9, 2f
    cbz     w21, 90f
2:  // jitter: deltas de cntpct apos trabalho variavel
    mov     w22, #0                 // i
21: cmp     w22, #128
    b.ge    3f
    mrs     x9, cntpct_el0
    and     x10, x9, #63
    add     x10, x10, #1
    mov     x11, x9
22: eor     x11, x11, x11, lsl #13
    eor     x11, x11, x11, lsr #7
    mul     x11, x11, x11
    subs    x10, x10, #1
    b.ne    22b
    mrs     x12, cntpct_el0
    sub     x12, x12, x9            // delta
    eor     x12, x12, x11
    adrp    x13, tls_ent_pool
    add     x13, x13, :lo12:tls_ent_pool
    and     w14, w22, #63
    add     x13, x13, #64
    ldrb    w15, [x13, x14]
    eor     w15, w15, w12
    lsr     x12, x12, #8
    eor     w15, w15, w12
    strb    w15, [x13, x14]
    add     w22, w22, #1
    b       21b
3:  // material: dominio(1) || seed32 || pool128 || cntpct8
    //           || midr8 || wall8 || ctr8 || bloco8
    adrp    x23, tls_ent_buf
    add     x23, x23, :lo12:tls_ent_buf
    adrp    x0, tls_entropy_ctr
    add     x0, x0, :lo12:tls_entropy_ctr
    ldr     x9, [x0]
    add     x9, x9, #1
    str     x9, [x0]
    mov     w22, #0                 // escritos
    mov     x21, x21                // hw_ok em x21 (w21)
    // blocos de saida SHA-256(material||bloco)
4:  cmp     w22, w20
    b.ge    6f
    mov     w9, #1                  // dominio saida
    strb    w9, [x23]
    add     x0, x23, #1
    adrp    x1, tls_entropy_seed
    add     x1, x1, :lo12:tls_entropy_seed
    mov     x2, #32
    bl      tls_copy
    add     x0, x23, #33
    adrp    x1, tls_ent_pool
    add     x1, x1, :lo12:tls_ent_pool
    mov     x2, #128
    bl      tls_copy
    mrs     x9, cntpct_el0
    str     x9, [x23, #161]
    mrs     x9, midr_el1
    str     x9, [x23, #169]
    bl      wall_now_unix_ms
    str     x0, [x23, #177]
    adrp    x9, tls_entropy_ctr
    add     x9, x9, :lo12:tls_entropy_ctr
    ldr     x9, [x9]
    str     x9, [x23, #185]
    str     x22, [x23, #193]         // indice do bloco
    mov     x0, x23
    mov     x1, #201
    adrp    x2, tls_ent_block
    add     x2, x2, :lo12:tls_ent_block
    bl      fs4_sha256
    sub     w9, w20, w22
    cmp     w9, #32
    b.le    5f
    mov     w9, #32
5:  add     x0, x19, w22, uxtw
    adrp    x1, tls_ent_block
    add     x1, x1, :lo12:tls_ent_block
    mov     x2, x9
    str     w9, [sp, #48]
    bl      tls_copy
    ldr     w9, [sp, #48]
    add     w22, w22, w9
    b       4b
6:  // ratchet do estado: dominio 2, mesmo material
    mov     w9, #2
    strb    w9, [x23]
    mov     x0, x23
    mov     x1, #201
    adrp    x2, tls_ent_block
    add     x2, x2, :lo12:tls_ent_block
    bl      fs4_sha256
    adrp    x0, tls_entropy_seed
    add     x0, x0, :lo12:tls_entropy_seed
    adrp    x1, tls_ent_block
    add     x1, x1, :lo12:tls_ent_block
    mov     x2, #32
    bl      tls_copy
    adrp    x0, tls_ent_pool
    add     x0, x0, :lo12:tls_ent_pool
    mov     x1, #128
    bl      tls_zero
    adrp    x0, tls_ent_buf
    add     x0, x0, :lo12:tls_ent_buf
    mov     x1, #201
    bl      tls_zero
    // estado honesto
    mov     w9, #2                  // jitter sempre
    cbz     w21, 7f
    orr     w9, w9, #1              // + RNG hardware
    b       8f
7:  orr     w9, w9, #4              // fraca
8:  adrp    x10, tls_ent_state
    add     x10, x10, :lo12:tls_ent_state
    str     w9, [x10]
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_ENTROPY
    adrp    x9, tls_ent_state
    add     x9, x9, :lo12:tls_ent_state
    mov     w10, #4
    str     w10, [x9]
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

tls_entropy_state:
    adrp    x0, tls_ent_state
    add     x0, x0, :lo12:tls_ent_state
    ldr     w0, [x0]
    ret

// ------------------------------------------------------------
// Hash / HMAC / HKDF (suite atual manda: tls_hashlen 32/48)
// ------------------------------------------------------------
// tls_hash: x0=buf x1=len x2=out (hashlen bytes)
tls_hash:
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w9, [x9]
    cmp     w9, #48
    b.eq    sha384_hash            // tls_crypto.S
    b       fs4_sha256

// tls_hash_empty: x0=out
tls_hash_empty:
    stp     x19, x30, [sp, #-16]!
    mov     x2, x0
    adrp    x0, tls_zeros
    add     x0, x0, :lo12:tls_zeros
    mov     x1, #0
    bl      tls_hash
    ldp     x19, x30, [sp], #16
    ret

// tls_hmac: x0=chave x1=klen x2=msg x3=mlen(<=512) x4=out
// -> w0=0/-1. Bloco 64 (SHA-256) ou 128 (SHA-384).
tls_hmac:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     x19, x0                 // chave
    mov     x20, x1                 // klen
    mov     x21, x2                 // msg
    mov     x22, x3                 // mlen
    mov     x23, x4                 // out
    cmp     x22, #512
    b.hi    90f
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w24, [x9]               // hashlen
    cmp     w24, #48
    b.eq    1f
    mov     w25, #64                // bloco
    b       2f
1:  mov     w25, #128
2:  // chave normalizada em tls_hmac_key (128 B zerados)
    adrp    x0, tls_hmac_key
    add     x0, x0, :lo12:tls_hmac_key
    mov     x1, #128
    bl      tls_zero
    cmp     x20, x25
    b.hi    3f
    adrp    x0, tls_hmac_key
    add     x0, x0, :lo12:tls_hmac_key
    mov     x1, x19
    mov     x2, x20
    bl      tls_copy
    b       4f
3:  mov     x0, x19
    mov     x1, x20
    adrp    x2, tls_hmac_key
    add     x2, x2, :lo12:tls_hmac_key
    bl      tls_hash
4:  // interno: (chave^0x36) || msg em tls_hmac_buf
    adrp    x9, tls_hmac_buf
    add     x9, x9, :lo12:tls_hmac_buf
    adrp    x10, tls_hmac_key
    add     x10, x10, :lo12:tls_hmac_key
    mov     w11, #0
41: cmp     w11, w25
    b.ge    42f
    ldrb    w12, [x10, x11]
    mov     w13, #0x36
    eor     w12, w12, w13
    strb    w12, [x9, x11]
    add     w11, w11, #1
    b       41b
42: add     x0, x9, w25, uxtw
    mov     x1, x21
    mov     x2, x22
    bl      tls_copy
    adrp    x0, tls_hmac_buf
    add     x0, x0, :lo12:tls_hmac_buf
    add     x1, x22, w25, uxtw
    adrp    x2, tls_hmac_inner
    add     x2, x2, :lo12:tls_hmac_inner
    bl      tls_hash
    // externo: (chave^0x5c) || hash_interno
    adrp    x9, tls_hmac_buf
    add     x9, x9, :lo12:tls_hmac_buf
    adrp    x10, tls_hmac_key
    add     x10, x10, :lo12:tls_hmac_key
    mov     w11, #0
43: cmp     w11, w25
    b.ge    44f
    ldrb    w12, [x10, x11]
    mov     w13, #0x5c
    eor     w12, w12, w13
    strb    w12, [x9, x11]
    add     w11, w11, #1
    b       43b
44: add     x0, x9, w25, uxtw
    adrp    x1, tls_hmac_inner
    add     x1, x1, :lo12:tls_hmac_inner
    mov     x2, x24
    bl      tls_copy
    adrp    x0, tls_hmac_buf
    add     x0, x0, :lo12:tls_hmac_buf
    add     x1, x24, w25, uxtw
    mov     x2, x23
    bl      tls_hash
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// tls_hkdf_extract: x0=salt x1=slen(0=zeros) x2=ikm x3=ilen
// x4=out -> w0=0/-1
tls_hkdf_extract:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    cbnz    x20, 1f
    adrp    x0, tls_zero48
    add     x0, x0, :lo12:tls_zero48
    mov     x1, #48
    bl      tls_zero
    adrp    x19, tls_zero48
    add     x19, x19, :lo12:tls_zero48
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w20, [x9]
1:  mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    mov     x3, x22
    mov     x4, x23
    bl      tls_hmac
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_expand_label: x0=secret x1=label(cstr, sem "tls13 ")
// x2=contexto x3=ctx_len(<=255) x4=out x5=out_len -> w0=0/-1
// HKDF-Expand-Label RFC 8446 7.1.
tls_expand_label:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // secret
    mov     x20, x1                 // label
    mov     x21, x2                 // contexto
    mov     x22, x3                 // ctx_len
    mov     x23, x4                 // out
    mov     x24, x5                 // out_len
    cmp     x22, #255
    b.hi    90f
    cmp     x24, #255
    b.hi    90f
    mov     x0, x20
    bl      tls_strlen
    mov     x25, x0                 // label_len
    add     x9, x25, #6
    cmp     x9, #255
    b.hi    90f
    // info = u16 len || u8(6+label) || "tls13 " || label
    //        || u8 ctx_len || contexto   (tls_info_buf)
    adrp    x26, tls_info_buf
    add     x26, x26, :lo12:tls_info_buf
    lsr     w9, w24, #8
    strb    w9, [x26]
    strb    w24, [x26, #1]
    add     w9, w25, #6
    strb    w9, [x26, #2]
    add     x0, x26, #3
    adrp    x1, tls_str_tls13
    add     x1, x1, :lo12:tls_str_tls13
    mov     x2, #6
    bl      tls_copy
    add     x0, x26, #9
    mov     x1, x20
    mov     x2, x25
    bl      tls_copy
    add     x9, x26, #9
    add     x9, x9, x25
    strb    w22, [x9]
    add     x0, x9, #1
    mov     x1, x21
    mov     x2, x22
    bl      tls_copy
    add     x26, x25, x22
    add     x26, x26, #10           // info_len
    // Expand: T(i)=HMAC(secret, T(i-1)||info||i)
    mov     w25, #1                 // contador
    mov     x21, #0                 // escritos
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w22, [x9]               // hashlen
1:  cmp     x21, x24
    b.ge    8f
    adrp    x9, tls_expand_msg
    add     x9, x9, :lo12:tls_expand_msg
    mov     x10, #0                 // pos
    cmp     w25, #1
    b.eq    2f
    mov     x0, x9
    adrp    x1, tls_expand_t
    add     x1, x1, :lo12:tls_expand_t
    mov     x2, x22
    bl      tls_copy
    mov     x10, x22
2:  adrp    x9, tls_expand_msg
    add     x9, x9, :lo12:tls_expand_msg
    add     x0, x9, x10
    adrp    x1, tls_info_buf
    add     x1, x1, :lo12:tls_info_buf
    mov     x2, x26
    str     x10, [sp, #72]
    bl      tls_copy
    ldr     x10, [sp, #72]
    add     x10, x10, x26
    adrp    x9, tls_expand_msg
    add     x9, x9, :lo12:tls_expand_msg
    strb    w25, [x9, x10]
    add     x10, x10, #1
    mov     x0, x19
    mov     x1, x22
    adrp    x2, tls_expand_msg
    add     x2, x2, :lo12:tls_expand_msg
    mov     x3, x10
    adrp    x4, tls_expand_t
    add     x4, x4, :lo12:tls_expand_t
    bl      tls_hmac
    cbnz    w0, 90f
    sub     x9, x24, x21
    cmp     x9, x22
    b.le    3f
    mov     x9, x22
3:  add     x0, x23, x21
    adrp    x1, tls_expand_t
    add     x1, x1, :lo12:tls_expand_t
    mov     x2, x9
    str     x9, [sp, #72]
    bl      tls_copy
    ldr     x9, [sp, #72]
    add     x21, x21, x9
    add     w25, w25, #1
    b       1b
8:  mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// tls_derive_secret: x0=secret x1=label(cstr)
// x2=transcript_hash x3=out -> w0=0/-1
tls_derive_secret:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w9, [x9]
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    mov     x3, x9
    mov     x4, x22
    mov     x5, x9
    bl      tls_expand_label
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_derive_key_iv: x0=secret x1=key_out x2=iv_out -> w0
tls_derive_key_iv:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    adrp    x9, tls_keylen
    add     x9, x9, :lo12:tls_keylen
    ldr     w9, [x9]
    mov     x0, x19
    adrp    x1, tls_str_key
    add     x1, x1, :lo12:tls_str_key
    adrp    x2, tls_zeros
    add     x2, x2, :lo12:tls_zeros
    mov     x3, #0
    mov     x4, x20
    mov     x5, x9
    bl      tls_expand_label
    cbnz    w0, 9f
    mov     x0, x19
    adrp    x1, tls_str_iv
    add     x1, x1, :lo12:tls_str_iv
    adrp    x2, tls_zeros
    add     x2, x2, :lo12:tls_zeros
    mov     x3, #0
    mov     x4, x21
    mov     x5, #12
    bl      tls_expand_label
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_transcript_add: x0=ptr x1=len -> w0=0/TLS_E_TOOBIG
tls_transcript_add:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    adrp    x9, tls_transcript_len
    add     x9, x9, :lo12:tls_transcript_len
    ldr     w10, [x9]
    add     x11, x10, x20
    cmp     x11, #TLS_TRANSCRIPT_CAP
    b.hi    90f
    adrp    x0, tls_transcript
    add     x0, x0, :lo12:tls_transcript
    add     x0, x0, x10
    mov     x1, x19
    mov     x2, x20
    str     w11, [sp, #24]
    bl      tls_copy
    ldr     w11, [sp, #24]
    adrp    x9, tls_transcript_len
    add     x9, x9, :lo12:tls_transcript_len
    str     w11, [x9]
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_TOOBIG
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tls_transcript_hash: x0=out
tls_transcript_hash:
    stp     x19, x30, [sp, #-16]!
    mov     x2, x0
    adrp    x0, tls_transcript
    add     x0, x0, :lo12:tls_transcript
    adrp    x9, tls_transcript_len
    add     x9, x9, :lo12:tls_transcript_len
    ldr     w1, [x9]
    bl      tls_hash
    ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Camada de registos
// ------------------------------------------------------------
// tls_install_tx/rx: x0=secret -> w0=0/-1 (chave+IV, seq=0)
tls_install_tx:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, tls_tx_key
    add     x1, x1, :lo12:tls_tx_key
    adrp    x2, tls_tx_iv
    add     x2, x2, :lo12:tls_tx_iv
    bl      tls_derive_key_iv
    cbnz    w0, 9f
    adrp    x9, tls_tx_seq
    add     x9, x9, :lo12:tls_tx_seq
    str     xzr, [x9]
    adrp    x9, tls_tx_records
    add     x9, x9, :lo12:tls_tx_records
    str     xzr, [x9]
    adrp    x9, tls_tx_valid
    add     x9, x9, :lo12:tls_tx_valid
    mov     w10, #1
    str     w10, [x9]
    mov     w0, #0
9:  ldp     x19, x30, [sp], #16
    ret

tls_install_rx:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, tls_rx_key
    add     x1, x1, :lo12:tls_rx_key
    adrp    x2, tls_rx_iv
    add     x2, x2, :lo12:tls_rx_iv
    bl      tls_derive_key_iv
    cbnz    w0, 9f
    adrp    x9, tls_rx_seq
    add     x9, x9, :lo12:tls_rx_seq
    str     xzr, [x9]
    adrp    x9, tls_rx_valid
    add     x9, x9, :lo12:tls_rx_valid
    mov     w10, #1
    str     w10, [x9]
    mov     w0, #0
9:  ldp     x19, x30, [sp], #16
    ret

// AEAD por suite; mesma assinatura das primitivas.
tls_aead_seal:
    adrp    x9, tls_suite
    add     x9, x9, :lo12:tls_suite
    ldr     w9, [x9]
    mov     w10, #0x1301
    cmp     w9, w10
    b.eq    aes128_gcm_seal         // tls_crypto.S
    mov     w10, #0x1302
    cmp     w9, w10
    b.eq    aes256_gcm_seal         // tls_crypto.S
    b       crypto_chacha20poly1305_seal

tls_aead_open:
    adrp    x9, tls_suite
    add     x9, x9, :lo12:tls_suite
    ldr     w9, [x9]
    mov     w10, #0x1301
    cmp     w9, w10
    b.eq    aes128_gcm_open         // tls_crypto.S
    mov     w10, #0x1302
    cmp     w9, w10
    b.eq    aes256_gcm_open         // tls_crypto.S
    b       crypto_chacha20poly1305_open

// tls_nonce: x0=iv12 x1=seq x2=out12 (iv XOR seq BE)
tls_nonce:
    mov     x9, #0
1:  cmp     x9, #12
    b.ge    2f
    ldrb    w10, [x0, x9]
    strb    w10, [x2, x9]
    add     x9, x9, #1
    b       1b
2:  mov     x9, #0                  // byte do seq, BE
3:  cmp     x9, #8
    b.ge    4f
    mov     x10, #7
    sub     x10, x10, x9
    lsl     x10, x10, #3
    lsr     x11, x1, x10
    add     x12, x9, #4
    ldrb    w13, [x2, x12]
    eor     w13, w13, w11
    strb    w13, [x2, x12]
    add     x9, x9, #1
    b       3b
4:  ret

// tls_tcp_send_all: x0=buf x1=len x2=prazo -> w0=0/-2/-3
tls_tcp_send_all:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, #0                 // enviados
1:  cmp     x22, x20
    b.ge    8f
    add     x0, x19, x22
    sub     w1, w20, w22
    bl      tcp_send
    cmp     w0, #0
    b.le    2f
    add     x22, x22, w0, uxtw
    b       1b
2:  bl      net_poll
    adrp    x9, tcp_state
    add     x9, x9, :lo12:tcp_state
    ldr     w9, [x9]
    cbz     w9, 90f
    mov     x0, x21
    bl      tls_expired
    cbnz    w0, 91f
    b       1b
8:  mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_TCP
    b       99f
91: mov     w0, #TLS_E_TIMEOUT
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_send_plain_record: w0=tipo w1=versao x2=dados x3=len
// x4=prazo -> w0=0/<0. Constroi em tls_tx_buf.
tls_send_plain_record:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    cmp     x22, #16384
    b.hi    90f
    adrp    x9, tls_tx_buf
    add     x9, x9, :lo12:tls_tx_buf
    strb    w19, [x9]
    lsr     w10, w20, #8
    strb    w10, [x9, #1]
    strb    w20, [x9, #2]
    lsr     w10, w22, #8
    strb    w10, [x9, #3]
    strb    w22, [x9, #4]
    add     x0, x9, #5
    mov     x1, x21
    mov     x2, x22
    bl      tls_copy
    adrp    x0, tls_tx_buf
    add     x0, x0, :lo12:tls_tx_buf
    add     x1, x22, #5
    mov     x2, x23
    bl      tls_tcp_send_all
    b       99f
90: mov     w0, #TLS_E_TOOBIG
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_send_encrypted: w0=tipo_interno x1=dados x2=len
// x3=prazo -> w0=0/<0. Dados NAO podem estar em tls_tx_buf.
tls_send_encrypted:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0                 // tipo interno
    mov     x20, x1                 // dados
    mov     x21, x2                 // len
    mov     x22, x3                 // prazo
    cmp     x21, #16384
    b.hi    90f
    adrp    x9, tls_tx_valid
    add     x9, x9, :lo12:tls_tx_valid
    ldr     w9, [x9]
    cbz     w9, 91f
    // cabecalho: 17 0303 len(=len+1+16)
    adrp    x23, tls_tx_buf
    add     x23, x23, :lo12:tls_tx_buf
    mov     w9, #23
    strb    w9, [x23]
    mov     w9, #0x03
    strb    w9, [x23, #1]
    strb    w9, [x23, #2]
    add     x9, x21, #17
    lsr     x10, x9, #8
    strb    w10, [x23, #3]
    strb    w9, [x23, #4]
    // claro interno em tx_buf+5: dados || tipo
    add     x0, x23, #5
    mov     x1, x20
    mov     x2, x21
    bl      tls_copy
    add     x9, x23, #5
    strb    w19, [x9, x21]
    // nonce
    adrp    x0, tls_tx_iv
    add     x0, x0, :lo12:tls_tx_iv
    adrp    x9, tls_tx_seq
    add     x9, x9, :lo12:tls_tx_seq
    ldr     x1, [x9]
    adrp    x2, tls_nonce_buf
    add     x2, x2, :lo12:tls_nonce_buf
    bl      tls_nonce
    // selar no sitio: entrada=saida=tx_buf+5, tag a seguir
    adrp    x0, tls_tx_key
    add     x0, x0, :lo12:tls_tx_key
    adrp    x1, tls_nonce_buf
    add     x1, x1, :lo12:tls_nonce_buf
    mov     x2, x23                 // aad = cabecalho
    mov     x3, #5
    add     x4, x23, #5
    add     x5, x21, #1
    add     x6, x23, #5
    add     x7, x6, x5
    bl      tls_aead_seal
    cbnz    w0, 92f
    adrp    x9, tls_tx_seq
    add     x9, x9, :lo12:tls_tx_seq
    ldr     x10, [x9]
    add     x10, x10, #1
    str     x10, [x9]
    adrp    x9, tls_tx_records
    add     x9, x9, :lo12:tls_tx_records
    ldr     x10, [x9]
    add     x10, x10, #1
    str     x10, [x9]
    mov     x0, x23
    add     x1, x21, #22            // 5 + len + 1 + 16
    mov     x2, x22
    bl      tls_tcp_send_all
    b       99f
90: mov     w0, #TLS_E_TOOBIG
    b       99f
91: mov     w0, #TLS_E_STATE
    b       99f
92: mov     w0, #TLS_E_CRYPTO
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_send_alert: w0=descricao. Melhor esforco, sem retorno
// util. Cifrado se houver chaves TX, claro caso contrario.
tls_send_alert:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    adrp    x9, tls_alert_sent
    add     x9, x9, :lo12:tls_alert_sent
    str     w19, [x9]
    adrp    x9, tls_alert_buf
    add     x9, x9, :lo12:tls_alert_buf
    mov     w10, #2                  // fatal (close_notify=1)
    cmp     w19, #TLS_AL_CLOSE
    b.ne    1f
    mov     w10, #1                  // warning
1:  strb    w10, [x9]
    strb    w19, [x9, #1]
    mov     x0, #3000
    bl      tls_now_deadline
    mov     x20, x0
    adrp    x9, tls_tx_valid
    add     x9, x9, :lo12:tls_tx_valid
    ldr     w9, [x9]
    cbz     w9, 2f
    mov     w0, #21
    adrp    x1, tls_alert_buf
    add     x1, x1, :lo12:tls_alert_buf
    mov     x2, #2
    mov     x3, x20
    bl      tls_send_encrypted
    b       9f
2:  mov     w0, #21
    mov     w1, #0x0303
    adrp    x2, tls_alert_buf
    add     x2, x2, :lo12:tls_alert_buf
    mov     x3, #2
    mov     x4, x20
    bl      tls_send_plain_record
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_wipe_secrets: apaga segredos/chaves/privadas
tls_wipe_secrets:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, tls_secrets_start
    add     x0, x0, :lo12:tls_secrets_start
    adrp    x1, tls_secrets_end
    add     x1, x1, :lo12:tls_secrets_end
    sub     x1, x1, x0
    bl      tls_zero
    adrp    x9, tls_tx_valid
    add     x9, x9, :lo12:tls_tx_valid
    str     wzr, [x9]
    adrp    x9, tls_rx_valid
    add     x9, x9, :lo12:tls_rx_valid
    str     wzr, [x9]
    ldp     x19, x30, [sp], #16
    ret

// tls_abort: w0=codigo w1=alerta ou -1 -> w0=codigo.
// Regista erro, envia alerta (se pedido), fecha TCP, apaga
// segredos, estado=4. Nao usar para close_notify limpo.
tls_abort:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    adrp    x9, tls_last_err
    add     x9, x9, :lo12:tls_last_err
    str     w19, [x9]
    adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    ldr     w9, [x9]
    cbz     w9, 1f                  // TCP nao e nosso: nao tocar
    cmp     w20, #0
    b.lt    2f
    mov     w0, w20
    bl      tls_send_alert
2:  bl      tcp_close
    adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    str     wzr, [x9]
1:
    bl      tls_wipe_secrets
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    mov     w10, #4
    str     w10, [x9]
    mov     w0, w19
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tls_alert_for_error: w0=codigo -> w0=alerta ou -1
tls_alert_for_error:
    cmp     w0, #TLS_E_PROTO
    b.eq    50f
    cmp     w0, #TLS_E_UNSUP
    b.eq    40f
    cmp     w0, #TLS_E_CERT
    b.eq    42f
    cmp     w0, #TLS_E_CV
    b.eq    51f
    cmp     w0, #TLS_E_FINISHED
    b.eq    51f
    cmp     w0, #TLS_E_AEAD
    b.eq    20f
    cmp     w0, #TLS_E_ALPN
    b.eq    120f
    cmp     w0, #TLS_E_HRR
    b.eq    47f
    cmp     w0, #TLS_E_TOOBIG
    b.eq    22f
    cmp     w0, #TLS_E_CRYPTO
    b.eq    80f
    mov     w0, #-1
    ret
50: mov     w0, #TLS_AL_DECODE
    ret
40: mov     w0, #TLS_AL_HS_FAILURE
    ret
42: mov     w0, #TLS_AL_BAD_CERT
    ret
51: mov     w0, #TLS_AL_DECRYPT
    ret
20: mov     w0, #TLS_AL_BAD_MAC
    ret
120: mov     w0, #TLS_AL_NO_ALPN
    ret
47: mov     w0, #TLS_AL_ILLEGAL
    ret
22: mov     w0, #TLS_AL_OVERFLOW
    ret
80: mov     w0, #TLS_AL_INTERNAL
    ret

// tls_fail: w0=codigo -> w0=codigo (aborta com alerta mapa)
tls_fail:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      tls_alert_for_error
    mov     w1, w0
    mov     w0, w19
    bl      tls_abort
    ldp     x19, x30, [sp], #16
    ret

// tls_recv_more: tenta ler do TCP p/ tls_rx_buf.
// -> w0>0 lidos, 0 nada por agora, -1 par fechou (EOF/estado0
// sem dados). Compacta o buffer antes.
tls_recv_more:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    adrp    x9, tls_rx_off
    add     x9, x9, :lo12:tls_rx_off
    ldr     w19, [x9]
    adrp    x9, tls_rx_len
    add     x9, x9, :lo12:tls_rx_len
    ldr     w20, [x9]
    cbz     w19, 2f
    cmp     w19, w20
    b.ge    1f
    // memmove rx_buf[off..len) -> rx_buf[0..)
    adrp    x0, tls_rx_buf
    add     x0, x0, :lo12:tls_rx_buf
    add     x1, x0, w19, uxtw
    sub     w2, w20, w19
    mov     w21, w2
    bl      tls_copy                // frente: dst<src, seguro
    mov     w20, w21
    b       11f
1:  mov     w20, #0
11: adrp    x9, tls_rx_off
    add     x9, x9, :lo12:tls_rx_off
    str     wzr, [x9]
    adrp    x9, tls_rx_len
    add     x9, x9, :lo12:tls_rx_len
    str     w20, [x9]
2:  mov     w9, #TLS_RX_CAP
    sub     w9, w9, w20
    cbz     w9, 8f                  // cheio: registo grande
    adrp    x0, tls_rx_buf
    add     x0, x0, :lo12:tls_rx_buf
    add     x0, x0, w20, uxtw
    mov     w1, w9
    bl      tcp_recv
    cmp     w0, #0
    b.le    3f
    add     w20, w20, w0
    adrp    x9, tls_rx_len
    add     x9, x9, :lo12:tls_rx_len
    str     w20, [x9]
    b       9f                       // w0 = lidos
3:  adrp    x9, tcp_eof
    add     x9, x9, :lo12:tcp_eof
    ldr     w9, [x9]
    cbnz    w9, 7f
    adrp    x9, tcp_state
    add     x9, x9, :lo12:tcp_state
    ldr     w9, [x9]
    cbz     w9, 7f
    mov     w0, #0
    b       9f
7:  mov     w0, #-1
    b       9f
8:  mov     w0, #0
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_peek_record: -> w0=1 registo completo (tls_rec_type/
// tls_rec_len validos), 0 incompleto, <0 erro de protocolo
// (TLS_E_PROTO/TLS_E_TOOBIG). Nao consome.
tls_peek_record:
    adrp    x9, tls_rx_off
    add     x9, x9, :lo12:tls_rx_off
    ldr     w10, [x9]
    adrp    x9, tls_rx_len
    add     x9, x9, :lo12:tls_rx_len
    ldr     w11, [x9]
    sub     w11, w11, w10           // disponivel
    cmp     w11, #5
    b.lt    8f
    adrp    x12, tls_rx_buf
    add     x12, x12, :lo12:tls_rx_buf
    add     x12, x12, w10, uxtw
    ldrb    w13, [x12]              // tipo
    cmp     w13, #20
    b.lt    90f
    cmp     w13, #23
    b.hi    90f
    ldrb    w14, [x12, #1]
    ldrb    w15, [x12, #2]
    lsl     w14, w14, #8
    orr     w14, w14, w15           // versao legada
    cmp     w14, #0x0301
    b.lt    90f
    cmp     w14, #0x0303
    b.hi    90f
    ldrb    w14, [x12, #3]
    ldrb    w15, [x12, #4]
    lsl     w14, w14, #8
    orr     w14, w14, w15           // comprimento payload
    movz    w15, #18432
    cmp     w14, w15
    b.hi    91f
    cmp     w13, #23
    b.eq    1f
    cmp     w14, #16384
    b.hi    91f
    cmp     w13, #21
    b.ne    2f
    cmp     w14, #2
    b.ne    90f
2:  cmp     w13, #20
    b.ne    1f
    cmp     w14, #1
    b.ne    90f
1:  adrp    x9, tls_rec_type
    add     x9, x9, :lo12:tls_rec_type
    str     w13, [x9]
    adrp    x9, tls_rec_len
    add     x9, x9, :lo12:tls_rec_len
    str     w14, [x9]
    add     w14, w14, #5
    cmp     w11, w14
    b.lt    8f
    mov     w0, #1
    ret
8:  mov     w0, #0
    ret
90: mov     w0, #TLS_E_PROTO
    ret
91: mov     w0, #TLS_E_TOOBIG
    ret

// tls_rec_payload: -> x0=ptr payload, w1=len (apos peek=1)
tls_rec_payload:
    adrp    x9, tls_rx_off
    add     x9, x9, :lo12:tls_rx_off
    ldr     w9, [x9]
    adrp    x0, tls_rx_buf
    add     x0, x0, :lo12:tls_rx_buf
    add     x0, x0, w9, uxtw
    add     x0, x0, #5
    adrp    x9, tls_rec_len
    add     x9, x9, :lo12:tls_rec_len
    ldr     w1, [x9]
    ret

tls_consume_record:
    adrp    x9, tls_rx_off
    add     x9, x9, :lo12:tls_rx_off
    ldr     w10, [x9]
    adrp    x11, tls_rec_len
    add     x11, x11, :lo12:tls_rec_len
    ldr     w11, [x11]
    add     w10, w10, w11
    add     w10, w10, #5
    str     w10, [x9]
    adrp    x11, tls_rx_len
    add     x11, x11, :lo12:tls_rx_len
    ldr     w11, [x11]
    cmp     w10, w11
    b.lt    1f
    str     wzr, [x9]
    adrp    x11, tls_rx_len
    add     x11, x11, :lo12:tls_rx_len
    str     wzr, [x11]
1:  ret

// tls_decrypt_record: registo tipo 23 completo -> w0=tipo
// interno (>0) com claro em tls_plain_buf (tls_plain_off=0,
// tls_plain_avail=len), ou <0. Consome o registo sempre que
// tenta abrir; seq RX so avanca em sucesso.
tls_decrypt_record:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    adrp    x9, tls_rx_valid
    add     x9, x9, :lo12:tls_rx_valid
    ldr     w9, [x9]
    cbz     w9, 90f
    bl      tls_rec_payload
    mov     x19, x0                 // payload cifrado
    mov     w20, w1                 // len total
    cmp     w20, #17
    b.lt    91f                     // minimo: tipo+tag
    sub     w21, w20, #16           // claro interno+tipo
    movz    w9, #16385
    cmp     w21, w9
    b.hi    92f
    adrp    x0, tls_rx_iv
    add     x0, x0, :lo12:tls_rx_iv
    adrp    x9, tls_rx_seq
    add     x9, x9, :lo12:tls_rx_seq
    ldr     x1, [x9]
    adrp    x2, tls_nonce_buf
    add     x2, x2, :lo12:tls_nonce_buf
    bl      tls_nonce
    adrp    x0, tls_rx_key
    add     x0, x0, :lo12:tls_rx_key
    adrp    x1, tls_nonce_buf
    add     x1, x1, :lo12:tls_nonce_buf
    sub     x2, x19, #5             // aad = cabecalho
    mov     x3, #5
    mov     x4, x19
    mov     x5, x21
    adrp    x6, tls_plain_buf
    add     x6, x6, :lo12:tls_plain_buf
    add     x7, x19, x21            // tag
    bl      tls_aead_open
    mov     w22, w0
    bl      tls_consume_record
    cbnz    w22, 93f
    adrp    x9, tls_rx_seq
    add     x9, x9, :lo12:tls_rx_seq
    ldr     x10, [x9]
    add     x10, x10, #1
    str     x10, [x9]
    // retirar padding zeros; ultimo nao-zero = tipo interno
    adrp    x23, tls_plain_buf
    add     x23, x23, :lo12:tls_plain_buf
    mov     w9, w21
1:  cbz     w9, 91f                 // so zeros: ilegal
    sub     w9, w9, #1
    ldrb    w10, [x23, x9]
    cbz     w10, 1b
    // w9 = indice do tipo, w10 = tipo
    cmp     w10, #21
    b.lt    91f
    cmp     w10, #23
    b.hi    91f
    adrp    x11, tls_plain_off
    add     x11, x11, :lo12:tls_plain_off
    str     wzr, [x11]
    adrp    x11, tls_plain_avail
    add     x11, x11, :lo12:tls_plain_avail
    str     w9, [x11]
    mov     w0, w10
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
91: mov     w0, #TLS_E_PROTO
    b       99f
92: mov     w0, #TLS_E_TOOBIG
    b       99f
93: mov     w0, #TLS_E_AEAD
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_wait_record: x0=prazo -> w0=1 registo completo,
// <0 erro (protocolo/timeout/fechado). Bloqueante com poll.
tls_wait_record:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
1:  bl      tls_peek_record
    cmp     w0, #1
    b.eq    9f
    cmp     w0, #0
    b.lt    9f                      // erro de protocolo
    bl      net_poll
    bl      tls_recv_more
    cmp     w0, #0
    b.gt    1b
    b.lt    8f                      // par fechou
    mov     x0, x19
    bl      tls_expired
    cbnz    w0, 7f
    b       1b
7:  mov     w0, #TLS_E_TIMEOUT
    b       9f
8:  mov     w0, #TLS_E_CLOSED
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// Reassembly handshake: tls_hs_buf/tls_hs_len
tls_hs_feed:                        // x0=ptr x1=len -> w0
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    adrp    x9, tls_hs_len
    add     x9, x9, :lo12:tls_hs_len
    ldr     w10, [x9]
    add     x11, x10, x20
    cmp     x11, #TLS_HS_CAP
    b.hi    90f
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    add     x0, x0, x10
    mov     x1, x19
    mov     x2, x20
    str     w11, [sp, #24]
    bl      tls_copy
    ldr     w11, [sp, #24]
    adrp    x9, tls_hs_len
    add     x9, x9, :lo12:tls_hs_len
    str     w11, [x9]
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_TOOBIG
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tls_hs_next: -> w0=tipo da mensagem completa (ptr/len em
// tls_hs_msg_len; mensagem em tls_hs_buf), 0 incompleta,
// <0 erro. Chamar tls_hs_consume apos processar.
tls_hs_next:
    adrp    x9, tls_hs_len
    add     x9, x9, :lo12:tls_hs_len
    ldr     w10, [x9]
    cmp     w10, #4
    b.lt    8f
    adrp    x11, tls_hs_buf
    add     x11, x11, :lo12:tls_hs_buf
    ldrb    w12, [x11, #1]
    ldrb    w13, [x11, #2]
    ldrb    w14, [x11, #3]
    lsl     w12, w12, #16
    lsl     w13, w13, #8
    orr     w12, w12, w13
    orr     w12, w12, w14           // corpo
    add     w12, w12, #4            // total
    cmp     w12, #TLS_HS_CAP
    b.hi    90f
    cmp     w10, w12
    b.lt    8f
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    str     w12, [x9]
    ldrb    w0, [x11]
    ret
8:  mov     w0, #0
    ret
90: mov     w0, #TLS_E_TOOBIG
    ret

tls_hs_consume:
    stp     x19, x30, [sp, #-16]!
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w19, [x9]
    adrp    x9, tls_hs_len
    add     x9, x9, :lo12:tls_hs_len
    ldr     w10, [x9]
    sub     w10, w10, w19
    str     w10, [x9]
    cbz     w10, 9f
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    add     x1, x0, w19, uxtw
    mov     w2, w10
    bl      tls_copy
9:  ldp     x19, x30, [sp], #16
    ret

// tls_rotate_secret: x0=secret(in/out, hashlen) -> w0
// KeyUpdate: Expand-Label(secret,"traffic upd","",hashlen)
tls_rotate_secret:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w9, [x9]
    mov     x0, x19
    adrp    x1, tls_str_traffic_upd
    add     x1, x1, :lo12:tls_str_traffic_upd
    adrp    x2, tls_zeros
    add     x2, x2, :lo12:tls_zeros
    mov     x3, #0
    adrp    x4, tls_tmp_secret
    add     x4, x4, :lo12:tls_tmp_secret
    mov     x5, x9
    bl      tls_expand_label
    cbnz    w0, 9f
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w2, [x9]
    mov     x0, x19
    adrp    x1, tls_tmp_secret
    add     x1, x1, :lo12:tls_tmp_secret
    bl      tls_copy
    mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// tls_send_ku: w0=update_requested(0/1) x1=prazo -> w0
// Envia KeyUpdate e roda o segredo de aplicacao do cliente.
tls_send_ku:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    adrp    x9, tls_ku_buf
    add     x9, x9, :lo12:tls_ku_buf
    mov     w10, #24                 // key_update
    strb    w10, [x9]
    strb    wzr, [x9, #1]
    strb    wzr, [x9, #2]
    mov     w10, #1
    strb    w10, [x9, #3]
    strb    w19, [x9, #4]
    mov     w0, #22
    adrp    x1, tls_ku_buf
    add     x1, x1, :lo12:tls_ku_buf
    mov     x2, #5
    mov     x3, x20
    bl      tls_send_encrypted
    cbnz    w0, 9f
    adrp    x0, tls_sec_c_ap
    add     x0, x0, :lo12:tls_sec_c_ap
    bl      tls_rotate_secret
    cbnz    w0, 8f
    adrp    x0, tls_sec_c_ap
    add     x0, x0, :lo12:tls_sec_c_ap
    bl      tls_install_tx
    cbnz    w0, 8f
    adrp    x9, tls_pending_ku
    add     x9, x9, :lo12:tls_pending_ku
    str     wzr, [x9]
    mov     w0, #0
    b       9f
8:  mov     w0, #TLS_E_CRYPTO
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// ClientHello
// ------------------------------------------------------------
// tls_build_ch: w0=0 primeiro / 1 apos HRR -> w0=0/<0.
// Constroi em tls_ch_buf, junta ao transcript, envia registo
// + CCS dummy. Pressupoe efemeras ja geradas.
tls_build_ch:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                 // retry
    adrp    x0, tls_ch_buf
    add     x0, x0, :lo12:tls_ch_buf
    mov     x1, #TLS_CH_CAP
    bl      tls_bld_init
    mov     w0, #1                  // client_hello
    bl      tls_b8
    bl      tls_bld_now
    mov     x20, x0                 // ptr len24 corpo
    mov     w0, #0
    bl      tls_b24
    mov     w0, #0x0303             // legacy_version
    bl      tls_b16
    adrp    x0, tls_client_random
    add     x0, x0, :lo12:tls_client_random
    mov     x1, #32
    bl      tls_bbytes
    mov     w0, #32                 // legacy_session_id
    bl      tls_b8
    adrp    x0, tls_session_id
    add     x0, x0, :lo12:tls_session_id
    mov     x1, #32
    bl      tls_bbytes
    mov     w0, #6                  // cipher_suites
    bl      tls_b16
    mov     w0, #TLS_SUITE_CHACHA
    bl      tls_b16
    mov     w0, #TLS_SUITE_AES128
    bl      tls_b16
    mov     w0, #TLS_SUITE_AES256
    bl      tls_b16
    mov     w0, #1                  // compression: null
    bl      tls_b8
    mov     w0, #0
    bl      tls_b8
    bl      tls_bld_now
    mov     x21, x0                 // ptr len extensoes
    mov     w0, #0
    bl      tls_b16
    // --- server_name (se nao for literal IPv4) ---
    adrp    x9, tls_hostname_is_ip
    add     x9, x9, :lo12:tls_hostname_is_ip
    ldr     w9, [x9]
    cbnz    w9, 10f
    adrp    x9, tls_hostname_len
    add     x9, x9, :lo12:tls_hostname_len
    ldr     w22, [x9]
    cbz     w22, 10f
    mov     w0, #0                  // server_name
    bl      tls_b16
    add     w0, w22, #5
    bl      tls_b16                 // ext len
    add     w0, w22, #3
    bl      tls_b16                 // lista len
    mov     w0, #0                  // host_name
    bl      tls_b8
    mov     w0, w22
    bl      tls_b16
    adrp    x0, tls_hostname
    add     x0, x0, :lo12:tls_hostname
    mov     x1, x22
    bl      tls_bbytes
10: // --- supported_groups ---
    mov     w0, #10
    bl      tls_b16
    mov     w0, #6
    bl      tls_b16
    mov     w0, #4
    bl      tls_b16
    mov     w0, #TLS_GROUP_X25519
    bl      tls_b16
    mov     w0, #TLS_GROUP_P256
    bl      tls_b16
    // --- signature_algorithms ---
    mov     w0, #13
    bl      tls_b16
    mov     w0, #14
    bl      tls_b16
    mov     w0, #12
    bl      tls_b16
    adrp    x0, tls_sigalgs
    add     x0, x0, :lo12:tls_sigalgs
    mov     x1, #12
    bl      tls_bbytes
    // --- signature_algorithms_cert ---
    // Inclui RSA PKCS#1: proibido no CertificateVerify do
    // TLS 1.3, mas as assinaturas DENTRO da cadeia X.509
    // (CA->folha) continuam a ser PKCS#1 na pratica; sem
    // isto servidores RSA recusam o handshake.
    mov     w0, #50
    bl      tls_b16
    mov     w0, #20
    bl      tls_b16
    mov     w0, #18
    bl      tls_b16
    adrp    x0, tls_sigalgs_cert
    add     x0, x0, :lo12:tls_sigalgs_cert
    mov     x1, #18
    bl      tls_bbytes
    // --- ALPN (tls_set_alpn; omissao http/1.1) ---
    adrp    x9, tls_alpn_offer_len
    add     x9, x9, :lo12:tls_alpn_offer_len
    ldr     w22, [x9]
    cbz     w22, 18f                // len=0: sem extensao
    mov     w0, #16
    bl      tls_b16
    add     w0, w22, #3
    bl      tls_b16
    add     w0, w22, #1
    bl      tls_b16
    mov     w0, w22
    bl      tls_b8
    adrp    x0, tls_alpn_offer
    add     x0, x0, :lo12:tls_alpn_offer
    mov     x1, x22
    bl      tls_bbytes
18:
    // --- supported_versions: so TLS 1.3 ---
    mov     w0, #43
    bl      tls_b16
    mov     w0, #3
    bl      tls_b16
    mov     w0, #2
    bl      tls_b8
    mov     w0, #0x0304
    bl      tls_b16
    // --- cookie (so retry com cookie do HRR) ---
    cbz     w19, 11f
    adrp    x9, tls_cookie_len
    add     x9, x9, :lo12:tls_cookie_len
    ldr     w22, [x9]
    cbz     w22, 11f
    mov     w0, #44
    bl      tls_b16
    add     w0, w22, #2
    bl      tls_b16
    mov     w0, w22
    bl      tls_b16
    adrp    x0, tls_cookie
    add     x0, x0, :lo12:tls_cookie
    mov     x1, x22
    bl      tls_bbytes
11: // --- key_share ---
    mov     w0, #51
    bl      tls_b16
    bl      tls_bld_now
    mov     x22, x0                 // ptr ext len
    mov     w0, #0
    bl      tls_b16
    bl      tls_bld_now
    mov     x23, x0                 // ptr lista len
    mov     w0, #0
    bl      tls_b16
    cbz     w19, 12f
    // retry: so o grupo escolhido no HRR
    adrp    x9, tls_hrr_group
    add     x9, x9, :lo12:tls_hrr_group
    ldr     w24, [x9]
    cmp     w24, #TLS_GROUP_X25519
    b.eq    13f
    b       14f
12: adrp    x9, tls_ks_mask
    add     x9, x9, :lo12:tls_ks_mask
    ldr     w24, [x9]
    tst     w24, #1
    b.eq    15f
13: mov     w0, #TLS_GROUP_X25519
    bl      tls_b16
    mov     w0, #32
    bl      tls_b16
    adrp    x0, tls_pub_x25519
    add     x0, x0, :lo12:tls_pub_x25519
    mov     x1, #32
    bl      tls_bbytes
    cbnz     w19, 16f
15: adrp    x9, tls_ks_mask
    add     x9, x9, :lo12:tls_ks_mask
    ldr     w24, [x9]
    tst     w24, #2
    b.eq    16f
14: mov     w0, #TLS_GROUP_P256
    bl      tls_b16
    mov     w0, #65
    bl      tls_b16
    adrp    x0, tls_pub_p256
    add     x0, x0, :lo12:tls_pub_p256
    mov     x1, #65
    bl      tls_bbytes
16: // remendar comprimentos key_share/extensoes/corpo
    bl      tls_bld_now
    sub     x9, x0, x23
    sub     x9, x9, #2              // lista
    mov     x0, x23
    mov     w1, w9
    bl      tls_patch16
    bl      tls_bld_now
    sub     x9, x0, x22
    sub     x9, x9, #2              // ext key_share
    mov     x0, x22
    mov     w1, w9
    bl      tls_patch16
    bl      tls_bld_now
    sub     x9, x0, x21
    sub     x9, x9, #2              // extensoes
    mov     x0, x21
    mov     w1, w9
    bl      tls_patch16
    bl      tls_bld_len
    mov     w25, w0                 // mensagem total
    sub     w9, w25, #4
    mov     x0, x20
    mov     w1, w9
    bl      tls_patch24
    adrp    x9, tls_bld_err
    add     x9, x9, :lo12:tls_bld_err
    ldr     w9, [x9]
    cbnz    w9, 90f
    adrp    x9, tls_ch_len
    add     x9, x9, :lo12:tls_ch_len
    str     w25, [x9]
    // transcript + envio
    adrp    x0, tls_ch_buf
    add     x0, x0, :lo12:tls_ch_buf
    mov     x1, x25
    bl      tls_transcript_add
    cbnz    w0, 99f
    adrp    x9, tls_deadline
    add     x9, x9, :lo12:tls_deadline
    ldr     x26, [x9]
    mov     w0, #22
    mov     w1, #0x0301             // 1o CH: 0301 (RFC 5.1)
    cbz     w19, 17f
    mov     w1, #0x0303             // CH apos HRR: 0303
17: adrp    x2, tls_ch_buf
    add     x2, x2, :lo12:tls_ch_buf
    mov     x3, x25
    mov     x4, x26
    bl      tls_send_plain_record
    cbnz    w0, 99f
    // CCS dummy (compatibilidade middlebox, RFC D.4)
    adrp    x9, tls_ccs_byte
    add     x9, x9, :lo12:tls_ccs_byte
    mov     w10, #1
    strb    w10, [x9]
    mov     w0, #20
    mov     w1, #0x0303
    adrp    x2, tls_ccs_byte
    add     x2, x2, :lo12:tls_ccs_byte
    mov     x3, #1
    mov     x4, x26
    bl      tls_send_plain_record
    b       99f
90: mov     w0, #TLS_E_TOOBIG
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// ServerHello / HelloRetryRequest
// ------------------------------------------------------------
// tls_parse_sh: mensagem em tls_hs_buf (tls_hs_msg_len).
// -> w0=0 SH normal, 1 HRR, <0 erro. Preenche suite/hashlen/
// keylen/grupo/peer_share/cookie. Nao mexe no transcript.
tls_parse_sh:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    add     x0, x0, #4
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    sub     w1, w1, #4
    bl      tls_rd_init
    bl      tls_r16                 // legacy_version
    cmp     w0, #0x0303
    b.ne    90f
    adrp    x0, tls_server_random
    add     x0, x0, :lo12:tls_server_random
    mov     x1, #32
    bl      tls_rbytes
    cbnz    w0, 90f
    // HRR? random == magic RFC 8446 4.1.3
    adrp    x0, tls_server_random
    add     x0, x0, :lo12:tls_server_random
    adrp    x1, tls_hrr_magic
    add     x1, x1, :lo12:tls_hrr_magic
    mov     x2, #32
    bl      tls_cmp_ct
    mov     w19, w0                 // 0 = HRR
    cmp     w19, #0
    cset    w19, eq                // w19=1 se HRR
    // downgrade sentinel (so SH normal): ultimos 8 bytes
    cbnz    w19, 1f
    adrp    x0, tls_server_random
    add     x0, x0, :lo12:tls_server_random
    add     x0, x0, #24
    adrp    x1, tls_downgrade1
    add     x1, x1, :lo12:tls_downgrade1
    mov     x2, #8
    bl      tls_cmp_ct
    cbz     w0, 91f                 // DOWNGRD\x01: abortar
    adrp    x0, tls_server_random
    add     x0, x0, :lo12:tls_server_random
    add     x0, x0, #24
    adrp    x1, tls_downgrade0
    add     x1, x1, :lo12:tls_downgrade0
    mov     x2, #8
    bl      tls_cmp_ct
    cbz     w0, 91f
1:  bl      tls_r8                  // session_id_echo len
    cmp     w0, #32
    b.ne    90f
    bl      tls_rptr
    mov     x20, x0
    mov     x0, #32
    bl      tls_rskip
    cbnz    w0, 90f
    mov     x0, x20
    adrp    x1, tls_session_id
    add     x1, x1, :lo12:tls_session_id
    mov     x2, #32
    bl      tls_cmp_ct
    cbnz    w0, 90f                 // eco diferente: ilegal
    bl      tls_r16                 // cipher_suite
    mov     w20, w0
    mov     w9, #0x1303
    cmp     w20, w9
    b.eq    2f
    mov     w9, #0x1301
    cmp     w20, w9
    b.eq    2f
    mov     w9, #0x1302
    cmp     w20, w9
    b.ne    92f
2:  adrp    x9, tls_suite
    add     x9, x9, :lo12:tls_suite
    str     w20, [x9]
    mov     w9, #0x1302
    cmp     w20, w9
    b.eq    3f
    mov     w9, #32
    adrp    x10, tls_hashlen
    add     x10, x10, :lo12:tls_hashlen
    str     w9, [x10]
    mov     w9, #0x1301
    cmp     w20, w9
    b.eq    31f
    mov     w9, #32                 // chacha keylen
    b       32f
31: mov     w9, #16
32: adrp    x10, tls_keylen
    add     x10, x10, :lo12:tls_keylen
    str     w9, [x10]
    b       4f
3:  mov     w9, #48
    adrp    x10, tls_hashlen
    add     x10, x10, :lo12:tls_hashlen
    str     w9, [x10]
    mov     w9, #32
    adrp    x10, tls_keylen
    add     x10, x10, :lo12:tls_keylen
    str     w9, [x10]
4:  bl      tls_r8                  // compression null
    cbnz    w0, 90f
    bl      tls_r16                 // extensoes len
    cmp     w0, #0
    b.lt    90f
    mov     w21, w0
    bl      tls_rremain
    cmp     w0, w21
    b.ne    90f                     // extensoes = resto exacto
    mov     w22, #0                 // viu supported_versions
    mov     w23, #0                 // viu key_share
    adrp    x9, tls_cookie_len
    add     x9, x9, :lo12:tls_cookie_len
    str     wzr, [x9]
5:  bl      tls_rremain
    cbz     w0, 8f
    cmp     w0, #4
    b.lt    90f
    bl      tls_r16
    mov     w24, w0                 // tipo ext
    bl      tls_r16
    cmp     w0, #0
    b.lt    90f
    mov     w25, w0                 // ext len
    bl      tls_rremain
    cmp     w0, w25
    b.lt    90f
    cmp     w24, #43                // supported_versions
    b.eq    51f
    cmp     w24, #51                // key_share
    b.eq    52f
    cmp     w24, #44                // cookie (so HRR)
    b.eq    53f
    b       91f                      // outra ext no SH: ilegal
51: cmp     w25, #2
    b.ne    90f
    cbnz    w22, 90f                // duplicada
    mov     w22, #1
    bl      tls_r16
    cmp     w0, #0x0304
    b.ne    93f                     // nao e TLS 1.3
    b       5b
52: cbnz    w23, 90f
    mov     w23, #1
    bl      tls_r16                  // grupo
    cmp     w0, #TLS_GROUP_X25519
    b.eq    521f
    cmp     w0, #TLS_GROUP_P256
    b.ne    92f
521: adrp    x9, tls_group
    add     x9, x9, :lo12:tls_group
    str     w0, [x9]
    cbnz    w19, 522f               // HRR: so grupo, sem share
    sub     w9, w25, #4             // share len implicito
    cmp     w0, #TLS_GROUP_X25519
    b.eq    523f
    cmp     w9, #65
    b.ne    90f
    b       524f
523: cmp     w9, #32
    b.ne    90f
524: adrp    x10, tls_peer_share_len
    add     x10, x10, :lo12:tls_peer_share_len
    str     w9, [x10]
    bl      tls_r16                 // share len explicito
    adrp    x9, tls_peer_share_len
    add     x9, x9, :lo12:tls_peer_share_len
    ldr     w9, [x9]
    cmp     w0, w9
    b.ne    90f
    adrp    x0, tls_peer_share
    add     x0, x0, :lo12:tls_peer_share
    mov     x1, x9
    bl      tls_rbytes
    cbnz    w0, 90f
    adrp    x9, tls_group
    add     x9, x9, :lo12:tls_group
    ldr     w9, [x9]
    cmp     w9, #TLS_GROUP_P256
    b.ne    5b
    adrp    x9, tls_peer_share
    add     x9, x9, :lo12:tls_peer_share
    ldrb    w9, [x9]
    cmp     w9, #4                  // ponto nao comprimido
    b.ne    90f
    b       5b
522: cmp     w25, #2                 // HRR key_share: so grupo
    b.ne    90f
    adrp    x9, tls_group
    add     x9, x9, :lo12:tls_group
    ldr     w9, [x9]
    adrp    x10, tls_hrr_group
    add     x10, x10, :lo12:tls_hrr_group
    str     w9, [x10]
    b       5b
53: cbz    w19, 91f                 // cookie fora de HRR
    cmp     w25, #2
    b.lt    90f
    bl      tls_r16                 // cookie len
    sub     w9, w25, #2
    cmp     w0, w9
    b.ne    90f
    cmp     w0, #TLS_COOKIE_CAP
    b.hi    94f
    adrp    x9, tls_cookie_len
    add     x9, x9, :lo12:tls_cookie_len
    str     w0, [x9]
    adrp    x0, tls_cookie
    add     x0, x0, :lo12:tls_cookie
    mov     x1, x9
    ldr     w1, [x1]
    bl      tls_rbytes
    cbnz    w0, 90f
    b       5b
8:  cbz    w22, 93f                 // sem supported_versions
    cbz    w23, 90f                 // sem key_share
    mov     w0, w19                 // 0 normal / 1 HRR
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
91: mov     w0, #TLS_E_PROTO
    b       99f
92: mov     w0, #TLS_E_UNSUP
    b       99f
93: mov     w0, #TLS_E_UNSUP
    b       99f
94: mov     w0, #TLS_E_TOOBIG
99: ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// tls_ecdhe: segredo partilhado do grupo negociado
tls_ecdhe:
    stp     x19, x30, [sp, #-16]!
    adrp    x9, tls_group
    add     x9, x9, :lo12:tls_group
    ldr     w9, [x9]
    cmp     w9, #TLS_GROUP_P256
    b.eq    1f
    adrp    x0, tls_shared
    add     x0, x0, :lo12:tls_shared
    adrp    x1, tls_priv_x25519
    add     x1, x1, :lo12:tls_priv_x25519
    adrp    x2, tls_peer_share
    add     x2, x2, :lo12:tls_peer_share
    bl      crypto_x25519
    cbnz    w0, 90f                 // ponto ordem pequena
    b       8f
1:  adrp    x0, tls_priv_p256
    add     x0, x0, :lo12:tls_priv_p256
    adrp    x1, tls_peer_share
    add     x1, x1, :lo12:tls_peer_share
    adrp    x2, tls_shared
    add     x2, x2, :lo12:tls_shared
    bl      p256_ecdh               // tls_crypto.S
    cbnz    w0, 90f
8:  mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_CRYPTO
99: ldp     x19, x30, [sp], #16
    ret

// tls_schedule_handshake: Early->Handshake, c/s hs traffic,
// instala chaves RX (servidor) e TX (cliente). Transcript
// tem CH..SH neste ponto.
tls_schedule_handshake:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, tls_zeros
    add     x0, x0, :lo12:tls_zeros
    mov     x1, #0
    adrp    x2, tls_zeros
    add     x2, x2, :lo12:tls_zeros
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w3, [x9]
    adrp    x4, tls_sec_early
    add     x4, x4, :lo12:tls_sec_early
    bl      tls_hkdf_extract        // Extract(0, zeros)
    cbnz    w0, 90f
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_hash_empty
    adrp    x0, tls_sec_early
    add     x0, x0, :lo12:tls_sec_early
    adrp    x1, tls_str_derived
    add     x1, x1, :lo12:tls_str_derived
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    adrp    x3, tls_sec_derived
    add     x3, x3, :lo12:tls_sec_derived
    bl      tls_derive_secret
    cbnz    w0, 90f
    adrp    x0, tls_sec_derived
    add     x0, x0, :lo12:tls_sec_derived
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w1, [x9]
    adrp    x2, tls_shared
    add     x2, x2, :lo12:tls_shared
    mov     x3, #32                 // ECDHE x25519/p256: 32 B
    adrp    x4, tls_sec_hs
    add     x4, x4, :lo12:tls_sec_hs
    bl      tls_hkdf_extract
    cbnz    w0, 90f
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_transcript_hash     // H(CH..SH)
    adrp    x0, tls_sec_hs
    add     x0, x0, :lo12:tls_sec_hs
    adrp    x1, tls_str_c_hs
    add     x1, x1, :lo12:tls_str_c_hs
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    adrp    x3, tls_sec_c_hs
    add     x3, x3, :lo12:tls_sec_c_hs
    bl      tls_derive_secret
    cbnz    w0, 90f
    adrp    x0, tls_sec_hs
    add     x0, x0, :lo12:tls_sec_hs
    adrp    x1, tls_str_s_hs
    add     x1, x1, :lo12:tls_str_s_hs
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    adrp    x3, tls_sec_s_hs
    add     x3, x3, :lo12:tls_sec_s_hs
    bl      tls_derive_secret
    cbnz    w0, 90f
    adrp    x0, tls_sec_s_hs
    add     x0, x0, :lo12:tls_sec_s_hs
    bl      tls_install_rx
    cbnz    w0, 90f
    adrp    x0, tls_sec_c_hs
    add     x0, x0, :lo12:tls_sec_c_hs
    bl      tls_install_tx
    cbnz    w0, 90f
    // apagar early/derived/shared/privadas ja nao precisas
    adrp    x0, tls_sec_early
    add     x0, x0, :lo12:tls_sec_early
    mov     x1, #48
    bl      tls_zero
    adrp    x0, tls_sec_derived
    add     x0, x0, :lo12:tls_sec_derived
    mov     x1, #48
    bl      tls_zero
    adrp    x0, tls_shared
    add     x0, x0, :lo12:tls_shared
    mov     x1, #32
    bl      tls_zero
    adrp    x0, tls_priv_x25519
    add     x0, x0, :lo12:tls_priv_x25519
    mov     x1, #32
    bl      tls_zero
    adrp    x0, tls_priv_p256
    add     x0, x0, :lo12:tls_priv_p256
    mov     x1, #32
    bl      tls_zero
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_CRYPTO
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tls_schedule_app: Master + c/s ap traffic. Transcript tem
// CH..Finished(servidor). Nao instala chaves (quem chama
// instala apos enviar o Finished do cliente).
tls_schedule_app:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_hash_empty
    adrp    x0, tls_sec_hs
    add     x0, x0, :lo12:tls_sec_hs
    adrp    x1, tls_str_derived
    add     x1, x1, :lo12:tls_str_derived
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    adrp    x3, tls_sec_derived
    add     x3, x3, :lo12:tls_sec_derived
    bl      tls_derive_secret
    cbnz    w0, 90f
    adrp    x0, tls_sec_derived
    add     x0, x0, :lo12:tls_sec_derived
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w1, [x9]
    adrp    x2, tls_zeros
    add     x2, x2, :lo12:tls_zeros
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w3, [x9]
    adrp    x4, tls_sec_master
    add     x4, x4, :lo12:tls_sec_master
    bl      tls_hkdf_extract        // Extract(derived, zeros)
    cbnz    w0, 90f
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_transcript_hash     // H(CH..sFin)
    adrp    x0, tls_sec_master
    add     x0, x0, :lo12:tls_sec_master
    adrp    x1, tls_str_c_ap
    add     x1, x1, :lo12:tls_str_c_ap
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    adrp    x3, tls_sec_c_ap
    add     x3, x3, :lo12:tls_sec_c_ap
    bl      tls_derive_secret
    cbnz    w0, 90f
    adrp    x0, tls_sec_master
    add     x0, x0, :lo12:tls_sec_master
    adrp    x1, tls_str_s_ap
    add     x1, x1, :lo12:tls_str_s_ap
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    adrp    x3, tls_sec_s_ap
    add     x3, x3, :lo12:tls_sec_s_ap
    bl      tls_derive_secret
    cbnz    w0, 90f
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_CRYPTO
99: ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Flight cifrada do servidor: EE / Cert / CV / Finished
// (mensagem completa em tls_hs_buf, corpo apos 4 B)
// ------------------------------------------------------------
tls_rd_msg_body:
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    add     x0, x0, #4
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    sub     w1, w1, #4
    b       tls_rd_init

// tls_process_ee: EncryptedExtensions (ALPN/SNI ack)
tls_process_ee:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    bl      tls_rd_msg_body
    bl      tls_r16
    cmp     w0, #0
    b.lt    90f
    mov     w19, w0
    bl      tls_rremain
    cmp     w0, w19
    b.ne    90f
1:  bl      tls_rremain
    cbz     w0, 8f
    cmp     w0, #4
    b.lt    90f
    bl      tls_r16
    mov     w20, w0                 // tipo
    bl      tls_r16
    cmp     w0, #0
    b.lt    90f
    mov     w21, w0                 // len
    bl      tls_rremain
    cmp     w0, w21
    b.lt    90f
    cmp     w20, #16                // ALPN
    b.eq    2f
    cmp     w20, #0                 // server_name ack vazio
    b.eq    3f
    b       91f                      // ext nao oferecida p/ EE
3:  cbnz    w21, 90f
    b       1b
2:  // ALPN: lista len16, um protocolo len8
    cmp     w21, #3
    b.lt    90f
    bl      tls_r16
    sub     w9, w21, #2
    cmp     w0, w9
    b.ne    90f
    bl      tls_r8
    cmp     w0, #0
    b.le    90f
    mov     w22, w0                 // proto len
    sub     w9, w21, #3
    cmp     w22, w9
    b.ne    90f                     // mais de um protocolo
    cmp     w22, #31
    b.hi    92f
    adrp    x0, tls_alpn_buf
    add     x0, x0, :lo12:tls_alpn_buf
    mov     x1, x22
    bl      tls_rbytes
    cbnz    w0, 90f
    adrp    x9, tls_alpn_len
    add     x9, x9, :lo12:tls_alpn_len
    str     w22, [x9]
    adrp    x9, tls_alpn_offer_len
    add     x9, x9, :lo12:tls_alpn_offer_len
    ldr     w9, [x9]
    cmp     w22, w9
    b.ne    92f
    adrp    x0, tls_alpn_buf
    add     x0, x0, :lo12:tls_alpn_buf
    adrp    x1, tls_alpn_offer
    add     x1, x1, :lo12:tls_alpn_offer
    mov     x2, x22
    bl      tls_cmp_ct
    cbnz    w0, 92f                 // escolheu outro ALPN
    b       1b
8:  mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
91: mov     w0, #TLS_E_PROTO
    b       99f
92: mov     w0, #TLS_E_ALPN
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_process_cert: Certificate -> tls_cert_buf no formato
// [u32 LE len][DER]+ p/ x509_verify_chain (tls_x509.S).
tls_process_cert:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    bl      tls_rd_msg_body
    bl      tls_r8                  // contexto
    cmp     w0, #0
    b.ne    90f                     // contexto tem de ser vazio
    bl      tls_r24                 // lista len
    cmp     w0, #0
    b.le    90f
    mov     w19, w0
    bl      tls_rremain
    cmp     w0, w19
    b.ne    90f
    mov     w20, #0                 // escritos em cert_buf
    mov     w21, #0                 // n certificados
1:  bl      tls_rremain
    cbz     w0, 5f
    cmp     w0, #5
    b.lt    90f
    bl      tls_r24                 // cert len
    cmp     w0, #0
    b.le    90f
    mov     w22, w0
    bl      tls_rremain
    sub     w9, w0, #2              // + extensoes len16
    cmp     w22, w9
    b.hi    90f
    add     w9, w20, #4
    add     w9, w9, w22
    cmp     w9, #TLS_CERT_CAP
    b.hi    94f
    cbnz    w21, 2f
    adrp    x9, tls_leaf_off
    add     x9, x9, :lo12:tls_leaf_off
    add     w10, w20, #4
    str     w10, [x9]
    adrp    x9, tls_leaf_len
    add     x9, x9, :lo12:tls_leaf_len
    str     w22, [x9]
2:  adrp    x23, tls_cert_buf
    add     x23, x23, :lo12:tls_cert_buf
    add     x23, x23, w20, uxtw
    strb    w22, [x23]              // u32 LE (tls_x509.S)
    lsr     w9, w22, #8
    strb    w9, [x23, #1]
    lsr     w9, w22, #16
    strb    w9, [x23, #2]
    lsr     w9, w22, #24
    strb    w9, [x23, #3]
    add     x0, x23, #4
    mov     x1, x22
    bl      tls_rbytes
    cbnz    w0, 90f
    ldrb    w9, [x23, #4]
    cmp     w9, #0x30               // DER SEQUENCE
    b.ne    90f
    add     w20, w20, #4
    add     w20, w20, w22
    add     w21, w21, #1
    bl      tls_r16                 // extensoes da entrada
    cmp     w0, #0
    b.lt    90f
    mov     x0, x0
    bl      tls_rskip
    cbnz    w0, 90f
    b       1b
5:  cbz     w21, 90f                // lista vazia
    adrp    x9, tls_cert_len
    add     x9, x9, :lo12:tls_cert_len
    str     w20, [x9]
    // epoch (ja validado em tls_connect, reler fresco)
    bl      wall_now_unix_ms
    cmp     x0, #0
    b.lt    95f
    mov     x9, #1000
    udiv    x24, x0, x9             // epoch seg
    adrp    x0, tls_cert_buf
    add     x0, x0, :lo12:tls_cert_buf
    mov     x1, x20
    adrp    x2, tls_hostname
    add     x2, x2, :lo12:tls_hostname
    adrp    x9, tls_hostname_len
    add     x9, x9, :lo12:tls_hostname_len
    ldr     w3, [x9]
    mov     x4, x24
    bl      x509_verify_chain       // tls_x509.S
    adrp    x9, tls_x509_err
    add     x9, x9, :lo12:tls_x509_err
    str     w0, [x9]
    cbnz    w0, 96f
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
94: mov     w0, #TLS_E_TOOBIG
    b       99f
95: mov     w0, #TLS_E_CLOCK
    b       99f
96: mov     w0, #TLS_E_CERT
99: ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// --- DER minimo p/ extrair SPKI da folha ---
// tls_der_tlv: x0=ptr x1=fim -> w0=tag ou -1; preenche
// tls_der_content/clen/next/total. Tags de 1 byte, len
// curto ou longo ate 2 bytes.
tls_der_tlv:
    cmp     x0, x1
    b.ge    90f
    ldrb    w9, [x0]
    and     w10, w9, #0x1f
    cmp     w10, #0x1f
    b.eq    90f                     // tag multi-byte: nao aqui
    add     x11, x0, #1
    cmp     x11, x1
    b.ge    90f
    ldrb    w12, [x11]
    add     x11, x11, #1
    tst     w12, #0x80
    b.eq    2f
    and     w12, w12, #0x7f
    cbz     w12, 90f                // indefinido: ilegal DER
    cmp     w12, #1
    b.eq    1f
    cmp     w12, #2
    b.ne    90f
    add     x13, x11, #2
    cmp     x13, x1
    b.hi    90f
    ldrb    w14, [x11]
    ldrb    w15, [x11, #1]
    lsl     w14, w14, #8
    orr     w14, w14, w15
    add     x11, x11, #2
    b       3f
1:  cmp     x11, x1
    b.ge    90f
    ldrb    w14, [x11]
    add     x11, x11, #1
    b       3f
2:  mov     w14, w12
3:  add     x13, x11, w14, uxtw     // fim do conteudo
    cmp     x13, x1
    b.hi    90f
    adrp    x15, tls_der_content
    add     x15, x15, :lo12:tls_der_content
    str     x11, [x15]
    adrp    x15, tls_der_clen
    add     x15, x15, :lo12:tls_der_clen
    str     w14, [x15]
    adrp    x15, tls_der_next
    add     x15, x15, :lo12:tls_der_next
    str     x13, [x15]
    sub     x13, x13, x0
    adrp    x15, tls_der_total
    add     x15, x15, :lo12:tls_der_total
    str     w13, [x15]
    mov     w0, w9
    ret
90: mov     w0, #-1
    ret

// tls_oid_eq: x0=oid bytes x1=len x2=esperado x3=len esp.
// -> w0=1 iguais
tls_oid_eq:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    cmp     x1, x3
    b.ne    8f
    mov     x19, x0
    mov     x20, x2
    mov     x21, x1
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    bl      tls_cmp_ct
    cmp     w0, #0
    cset    w0, eq
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_parse_leaf_spki: folha em cert_buf -> tls_spki_ptr/len,
// tls_spki_alg (1=ec256 2=ec384 3=rsa 4=ed25519),
// tls_leaf_pub/len (EC/Ed). -> w0=0/<0
tls_parse_leaf_spki:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    adrp    x19, tls_cert_buf
    add     x19, x19, :lo12:tls_cert_buf
    adrp    x9, tls_leaf_off
    add     x9, x9, :lo12:tls_leaf_off
    ldr     w9, [x9]
    add     x19, x19, w9, uxtw      // folha DER
    adrp    x9, tls_leaf_len
    add     x9, x9, :lo12:tls_leaf_len
    ldr     w9, [x9]
    add     x20, x19, w9, uxtw      // fim folha
    mov     x0, x19
    mov     x1, x20
    bl      tls_der_tlv             // Certificate SEQ
    cmp     w0, #0x30
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x21, [x9]               // cursor
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x22, [x9]               // fim certificado
    mov     x0, x21
    mov     x1, x22
    bl      tls_der_tlv             // TBSCertificate SEQ
    cmp     w0, #0x30
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x21, [x9]
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x22, [x9]               // fim TBS
    // [0] versao opcional
    mov     x0, x21
    mov     x1, x22
    bl      tls_der_tlv
    cmp     w0, #0
    b.lt    90f
    cmp     w0, #0xa0
    b.ne    1f
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x21, [x9]
    mov     x0, x21
    mov     x1, x22
    bl      tls_der_tlv
1:  // serial, signature, issuer, validity, subject: saltar
    mov     w23, #5
2:  cmp     w0, #0
    b.lt    90f
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x21, [x9]
    subs    w23, w23, #1
    b.eq    3f
    mov     x0, x21
    mov     x1, x22
    bl      tls_der_tlv
    b       2b
3:  // SPKI SEQ em x21
    mov     x0, x21
    mov     x1, x22
    bl      tls_der_tlv
    cmp     w0, #0x30
    b.ne    90f
    adrp    x9, tls_spki_ptr
    add     x9, x9, :lo12:tls_spki_ptr
    str     x21, [x9]
    adrp    x9, tls_der_total
    add     x9, x9, :lo12:tls_der_total
    ldr     w9, [x9]
    adrp    x10, tls_spki_len
    add     x10, x10, :lo12:tls_spki_len
    str     w9, [x10]
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x23, [x9]               // cursor SPKI
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x24, [x9]               // fim SPKI
    mov     x0, x23
    mov     x1, x24
    bl      tls_der_tlv             // alg SEQ
    cmp     w0, #0x30
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x25, [x9]               // cursor alg
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x23, [x9]               // bitstring a seguir
    // OID do algoritmo (guardar ptr/len p/ depois do TLV)
    mov     x0, x25
    mov     x1, x23
    bl      tls_der_tlv
    cmp     w0, #0x06
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x19, [x9]               // oid ptr
    adrp    x9, tls_der_clen
    add     x9, x9, :lo12:tls_der_clen
    ldr     w20, [x9]               // oid len
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x25, [x9]               // parametros (curva) ou fim alg
    // bitstring da chave publica
    mov     x0, x23
    mov     x1, x24
    bl      tls_der_tlv
    cmp     w0, #0x03
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x23, [x9]
    adrp    x9, tls_der_clen
    add     x9, x9, :lo12:tls_der_clen
    ldr     w24, [x9]
    cmp     w24, #1
    b.lt    90f
    ldrb    w9, [x23]               // bits nao usados
    cbnz    w9, 90f
    add     x23, x23, #1            // chave crua
    sub     w24, w24, #1
    // classificar OID
    mov     x0, x19
    mov     x1, x20
    adrp    x2, tls_oid_ec
    add     x2, x2, :lo12:tls_oid_ec
    mov     x3, #7
    bl      tls_oid_eq
    cbnz    w0, 40f
    mov     x0, x19
    mov     x1, x20
    adrp    x2, tls_oid_rsa
    add     x2, x2, :lo12:tls_oid_rsa
    mov     x3, #9
    bl      tls_oid_eq
    cbnz    w0, 50f
    mov     x0, x19
    mov     x1, x20
    adrp    x2, tls_oid_ed25519
    add     x2, x2, :lo12:tls_oid_ed25519
    mov     x3, #3
    bl      tls_oid_eq
    cbnz    w0, 60f
    b       91f                      // chave de tipo nao suportado
40: // EC: parametros = OID da curva em x25..x23? fim alg e
    // o inicio do bitstring, guardado? x25 aponta parametros;
    // limite seguro: fim do SPKI (x24 ja reutilizado) -- usar
    // tls_spki_ptr+len como fim.
    adrp    x9, tls_spki_ptr
    add     x9, x9, :lo12:tls_spki_ptr
    ldr     x10, [x9]
    adrp    x9, tls_spki_len
    add     x9, x9, :lo12:tls_spki_len
    ldr     w9, [x9]
    add     x10, x10, w9, uxtw
    mov     x0, x25
    mov     x1, x10
    bl      tls_der_tlv
    cmp     w0, #0x06
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x19, [x9]
    adrp    x9, tls_der_clen
    add     x9, x9, :lo12:tls_der_clen
    ldr     w20, [x9]
    mov     x0, x19
    mov     x1, x20
    adrp    x2, tls_oid_p256
    add     x2, x2, :lo12:tls_oid_p256
    mov     x3, #8
    bl      tls_oid_eq
    cbnz    w0, 41f
    mov     x0, x19
    mov     x1, x20
    adrp    x2, tls_oid_p384
    add     x2, x2, :lo12:tls_oid_p384
    mov     x3, #5
    bl      tls_oid_eq
    cbnz    w0, 42f
    b       91f                      // outra curva (P-521 etc)
41: mov     w9, #1
    cmp     w24, #65
    b.ne    90f
    b       43f
42: mov     w9, #2
    cmp     w24, #97
    b.ne    90f
43: adrp    x10, tls_spki_alg
    add     x10, x10, :lo12:tls_spki_alg
    str     w9, [x10]
    ldrb    w9, [x23]
    cmp     w9, #4
    b.ne    90f
    adrp    x0, tls_leaf_pub
    add     x0, x0, :lo12:tls_leaf_pub
    mov     x1, x23
    mov     x2, x24
    bl      tls_copy
    adrp    x9, tls_leaf_pub_len
    add     x9, x9, :lo12:tls_leaf_pub_len
    str     w24, [x9]
    b       8f
50: mov     w9, #3
    adrp    x10, tls_spki_alg
    add     x10, x10, :lo12:tls_spki_alg
    str     w9, [x10]
    // bitstring = SEQ{ INTEGER n, INTEGER e } em x23/w24
    add     x20, x23, w24, uxtw     // fim da chave crua
    mov     x0, x23
    mov     x1, x20
    bl      tls_der_tlv
    cmp     w0, #0x30
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x23, [x9]
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x20, [x9]
    mov     x0, x23
    mov     x1, x20
    bl      tls_der_tlv             // INTEGER n
    cmp     w0, #0x02
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x23, [x9]
    adrp    x9, tls_der_clen
    add     x9, x9, :lo12:tls_der_clen
    ldr     w24, [x9]
    adrp    x9, tls_der_next
    add     x9, x9, :lo12:tls_der_next
    ldr     x25, [x9]               // INTEGER e a seguir
    // tirar zero inicial do modulo (sinal DER)
    cbz     w24, 90f
    ldrb    w9, [x23]
    cbnz    w9, 51f
    add     x23, x23, #1
    sub     w24, w24, #1
51: cmp     w24, #256
    b.lt    91f                     // RSA < 2048 recusado
    cmp     w24, #512
    b.hi    91f
    adrp    x9, tls_rsa_n_ptr
    add     x9, x9, :lo12:tls_rsa_n_ptr
    str     x23, [x9]
    adrp    x9, tls_rsa_n_len
    add     x9, x9, :lo12:tls_rsa_n_len
    str     w24, [x9]
    mov     x0, x25
    mov     x1, x20
    bl      tls_der_tlv             // INTEGER e
    cmp     w0, #0x02
    b.ne    90f
    adrp    x9, tls_der_content
    add     x9, x9, :lo12:tls_der_content
    ldr     x23, [x9]
    adrp    x9, tls_der_clen
    add     x9, x9, :lo12:tls_der_clen
    ldr     w24, [x9]
    cbz     w24, 90f
    ldrb    w9, [x23]
    cbnz    w9, 52f
    add     x23, x23, #1
    sub     w24, w24, #1
52: cmp     w24, #1
    b.lt    90f
    cmp     w24, #8
    b.hi    91f
    adrp    x9, tls_rsa_e_ptr
    add     x9, x9, :lo12:tls_rsa_e_ptr
    str     x23, [x9]
    adrp    x9, tls_rsa_e_len
    add     x9, x9, :lo12:tls_rsa_e_len
    str     w24, [x9]
    b       8f
60: mov     w9, #4
    adrp    x10, tls_spki_alg
    add     x10, x10, :lo12:tls_spki_alg
    str     w9, [x10]
    cmp     w24, #32
    b.ne    90f
    adrp    x0, tls_leaf_pub
    add     x0, x0, :lo12:tls_leaf_pub
    mov     x1, x23
    mov     x2, #32
    bl      tls_copy
    adrp    x9, tls_leaf_pub_len
    add     x9, x9, :lo12:tls_leaf_pub_len
    mov     w10, #32
    str     w10, [x9]
8:  mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
91: mov     w0, #TLS_E_UNSUP
99: ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// tls_process_cv: CertificateVerify. Transcript ainda NAO
// inclui esta mensagem (quem chama junta depois).
tls_process_cv:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    bl      tls_parse_leaf_spki
    cbnz    w0, 99f                 // erro ja codificado
    bl      tls_rd_msg_body
    bl      tls_r16                 // algoritmo
    cmp     w0, #0
    b.lt    90f
    mov     w19, w0
    bl      tls_r16                 // sig len
    cmp     w0, #0
    b.le    90f
    mov     w20, w0
    bl      tls_rremain
    cmp     w0, w20
    b.ne    90f
    cmp     w20, #1024
    b.hi    90f
    bl      tls_rptr
    mov     x21, x0                 // assinatura
    // conteudo: 64 espacos || contexto || 00 || H(transcript)
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_transcript_hash
    adrp    x22, tls_cv_content
    add     x22, x22, :lo12:tls_cv_content
    mov     w9, #0
1:  mov     w10, #0x20
    strb    w10, [x22, x9]
    add     w9, w9, #1
    cmp     w9, #64
    b.lt    1b
    add     x0, x22, #64
    adrp    x1, tls_str_cv_context
    add     x1, x1, :lo12:tls_str_cv_context
    mov     x2, #33
    bl      tls_copy
    strb    wzr, [x22, #97]
    add     x0, x22, #98
    adrp    x1, tls_hash_buf
    add     x1, x1, :lo12:tls_hash_buf
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w2, [x9]
    bl      tls_copy
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w23, [x9]
    add     w23, w23, #98           // conteudo len
    adrp    x9, tls_spki_alg
    add     x9, x9, :lo12:tls_spki_alg
    ldr     w24, [x9]
    cmp     w19, #0x0403
    b.eq    40f
    cmp     w19, #0x0503
    b.eq    50f
    cmp     w19, #0x0807
    b.eq    60f
    cmp     w19, #0x0804
    b.eq    70f
    cmp     w19, #0x0805
    b.eq    71f
    cmp     w19, #0x0806
    b.eq    72f
    b       91f                      // alg nao oferecido
40: cmp     w24, #1                 // ecdsa p256 sha256
    b.ne    91f
    mov     x0, x22
    mov     x1, x23
    adrp    x2, tls_hash_buf2
    add     x2, x2, :lo12:tls_hash_buf2
    bl      fs4_sha256
    adrp    x0, tls_leaf_pub
    add     x0, x0, :lo12:tls_leaf_pub
    adrp    x1, tls_hash_buf2
    add     x1, x1, :lo12:tls_hash_buf2
    mov     x2, #32
    mov     x3, x21
    mov     x4, x20
    bl      ecdsa_p256_verify_der   // tls_crypto.S
    b       80f
50: cmp     w24, #2                 // ecdsa p384 sha384
    b.ne    91f
    mov     x0, x22
    mov     x1, x23
    adrp    x2, tls_hash_buf2
    add     x2, x2, :lo12:tls_hash_buf2
    bl      sha384_hash             // tls_crypto.S
    adrp    x0, tls_leaf_pub
    add     x0, x0, :lo12:tls_leaf_pub
    adrp    x1, tls_hash_buf2
    add     x1, x1, :lo12:tls_hash_buf2
    mov     x2, #48
    mov     x3, x21
    mov     x4, x20
    bl      ecdsa_p384_verify_der   // tls_crypto.S
    b       80f
60: cmp     w24, #4                 // ed25519 (msg crua)
    b.ne    91f
    cmp     w20, #64
    b.ne    90f
    adrp    x0, tls_leaf_pub
    add     x0, x0, :lo12:tls_leaf_pub
    mov     x1, x22
    mov     x2, x23
    mov     x3, x21
    bl      ed25519_verify          // tls_crypto.S
    b       80f
70: mov     w25, #256
    b       73f
71: mov     w25, #384
    b       73f
72: mov     w25, #512
73: cmp     w24, #3                 // rsa-pss
    b.ne    91f
    cmp     w25, #256
    b.eq    74f
    cmp     w25, #384
    b.eq    75f
    mov     x0, x22
    mov     x1, x23
    adrp    x2, tls_hash_buf2
    add     x2, x2, :lo12:tls_hash_buf2
    bl      crypto_sha512
    mov     w9, #64
    b       76f
74: mov     x0, x22
    mov     x1, x23
    adrp    x2, tls_hash_buf2
    add     x2, x2, :lo12:tls_hash_buf2
    bl      fs4_sha256
    mov     w9, #32
    b       76f
75: mov     x0, x22
    mov     x1, x23
    adrp    x2, tls_hash_buf2
    add     x2, x2, :lo12:tls_hash_buf2
    bl      sha384_hash
    mov     w9, #48
76: str     w9, [sp, #64]          // hash_len = salt_len
    adrp    x9, tls_rsa_n_ptr
    add     x9, x9, :lo12:tls_rsa_n_ptr
    ldr     x0, [x9]
    adrp    x9, tls_rsa_n_len
    add     x9, x9, :lo12:tls_rsa_n_len
    ldr     w1, [x9]
    adrp    x9, tls_rsa_e_ptr
    add     x9, x9, :lo12:tls_rsa_e_ptr
    ldr     x2, [x9]
    adrp    x9, tls_rsa_e_len
    add     x9, x9, :lo12:tls_rsa_e_len
    ldr     w3, [x9]
    mov     x4, x21                 // assinatura
    adrp    x5, tls_hash_buf2
    add     x5, x5, :lo12:tls_hash_buf2       // digest
    mov     w6, w25                 // hash_id
    ldr     w7, [sp, #64]           // salt_len = hash_len
    bl      rsa_pss_verify          // tls_crypto.S
80: cbnz    w0, 92f
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
91: mov     w0, #TLS_E_UNSUP
    b       99f
92: mov     w0, #TLS_E_CV
99: ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// tls_verify_finished: x0=secret do par -> w0=0/<0.
// Mensagem Finished em tls_hs_buf; transcript ainda sem ela.
tls_verify_finished:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    bl      tls_rd_msg_body
    bl      tls_rremain
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w9, [x9]
    cmp     w0, w9
    b.ne    90f
    mov     w20, w0
    bl      tls_rptr
    mov     x21, x0                 // verify_data recebido
    // finished_key = Expand-Label(secret,"finished","",hl)
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w9, [x9]
    mov     x0, x19
    adrp    x1, tls_str_finished
    add     x1, x1, :lo12:tls_str_finished
    adrp    x2, tls_zeros
    add     x2, x2, :lo12:tls_zeros
    mov     x3, #0
    adrp    x4, tls_fin_key
    add     x4, x4, :lo12:tls_fin_key
    mov     x5, x9
    bl      tls_expand_label
    cbnz    w0, 91f
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_transcript_hash
    adrp    x0, tls_fin_key
    add     x0, x0, :lo12:tls_fin_key
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w1, [x9]
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w3, [x9]
    adrp    x4, tls_hash_buf2
    add     x4, x4, :lo12:tls_hash_buf2
    bl      tls_hmac
    cbnz    w0, 91f
    mov     x0, x21
    adrp    x1, tls_hash_buf2
    add     x1, x1, :lo12:tls_hash_buf2
    mov     x2, x20
    bl      tls_cmp_ct
    cbnz    w0, 92f
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
91: mov     w0, #TLS_E_CRYPTO
    b       99f
92: mov     w0, #TLS_E_FINISHED
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_send_client_finished: [Certificate vazio se CR] +
// Finished do cliente, cifrados com chaves de handshake.
// Transcript: junta Certificate (se houver) antes do
// Finished e o Finished depois. -> w0=0/<0
tls_send_client_finished:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x9, tls_deadline
    add     x9, x9, :lo12:tls_deadline
    ldr     x20, [x9]
    adrp    x9, tls_got_cr
    add     x9, x9, :lo12:tls_got_cr
    ldr     w9, [x9]
    cbz     w9, 2f
    // Certificate vazio: 0b 000004 00 000000
    adrp    x21, tls_tmp_buf
    add     x21, x21, :lo12:tls_tmp_buf
    mov     w9, #11
    strb    w9, [x21]
    strb    wzr, [x21, #1]
    strb    wzr, [x21, #2]
    mov     w9, #4
    strb    w9, [x21, #3]
    strb    wzr, [x21, #4]
    strb    wzr, [x21, #5]
    strb    wzr, [x21, #6]
    strb    wzr, [x21, #7]
    mov     x0, x21
    mov     x1, #8
    bl      tls_transcript_add
    cbnz    w0, 99f
    mov     w0, #22
    mov     x1, x21
    mov     x2, #8
    mov     x3, x20
    bl      tls_send_encrypted
    cbnz    w0, 99f
2:  adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w19, [x9]
    adrp    x0, tls_sec_c_hs
    add     x0, x0, :lo12:tls_sec_c_hs
    adrp    x1, tls_str_finished
    add     x1, x1, :lo12:tls_str_finished
    adrp    x2, tls_zeros
    add     x2, x2, :lo12:tls_zeros
    mov     x3, #0
    adrp    x4, tls_fin_key
    add     x4, x4, :lo12:tls_fin_key
    mov     x5, x19
    bl      tls_expand_label
    cbnz    w0, 90f
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_transcript_hash
    adrp    x0, tls_fin_key
    add     x0, x0, :lo12:tls_fin_key
    mov     x1, x19
    adrp    x2, tls_hash_buf
    add     x2, x2, :lo12:tls_hash_buf
    mov     x3, x19
    adrp    x4, tls_hash_buf2
    add     x4, x4, :lo12:tls_hash_buf2
    bl      tls_hmac
    cbnz    w0, 90f
    adrp    x21, tls_tmp_buf
    add     x21, x21, :lo12:tls_tmp_buf
    mov     w9, #20
    strb    w9, [x21]
    strb    wzr, [x21, #1]
    lsr     w9, w19, #8
    strb    w9, [x21, #2]
    strb    w19, [x21, #3]
    add     x0, x21, #4
    adrp    x1, tls_hash_buf2
    add     x1, x1, :lo12:tls_hash_buf2
    mov     x2, x19
    bl      tls_copy
    add     x22, x19, #4            // mensagem len
    mov     x0, x21
    mov     x1, x22
    bl      tls_transcript_add
    cbnz    w0, 99f
    mov     w0, #22
    mov     x1, x21
    mov     x2, x22
    mov     x3, x20
    bl      tls_send_encrypted
    b       99f
90: mov     w0, #TLS_E_CRYPTO
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_process_alert_plain: payload x0=ptr (2 B) -> regista e
// devolve w0=descricao. Quem chama decide o erro.
tls_note_alert:
    ldrb    w9, [x0, #1]
    adrp    x10, tls_alert_recv
    add     x10, x10, :lo12:tls_alert_recv
    str     w9, [x10]
    adrp    x10, tls_alert_recv_valid
    add     x10, x10, :lo12:tls_alert_recv_valid
    mov     w11, #1
    str     w11, [x10]
    mov     w0, w9
    ret

// ------------------------------------------------------------
// Ligacao: hostname, efemeras, handshake completo
// ------------------------------------------------------------
// tls_check_hostname: x0=ptr x1=len -> w0=0/<0; copia p/
// tls_hostname, marca tls_hostname_is_ip.
tls_check_hostname:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cbz     x19, 90f
    cmp     x20, #1
    b.lt    90f
    cmp     x20, #253
    b.hi    90f
    mov     w21, #1                 // ainda pode ser IPv4
    mov     x9, #0
1:  cmp     x9, x20
    b.ge    5f
    ldrb    w10, [x19, x9]
    cmp     w10, #'0'
    b.lt    2f
    cmp     w10, #'9'
    b.le    4f
2:  cmp     w10, #'.'
    b.eq    4f
    mov     w21, #0                 // nao e literal IPv4
    cmp     w10, #'a'
    b.lt    3f
    cmp     w10, #'z'
    b.le    4f
3:  cmp     w10, #'A'
    b.lt    31f
    cmp     w10, #'Z'
    b.le    4f
31: cmp     w10, #'-'
    b.eq    4f
    cmp     w10, #'_'
    b.eq    4f
    b       90f
4:  add     x9, x9, #1
    b       1b
5:  ldrb    w10, [x19]             // nao comecar/acabar em '.'
    cmp     w10, #'.'
    b.eq    90f
    sub     x9, x20, #1
    ldrb    w10, [x19, x9]
    cmp     w10, #'.'
    b.eq    90f
    adrp    x0, tls_hostname
    add     x0, x0, :lo12:tls_hostname
    mov     x1, x19
    mov     x2, x20
    bl      tls_copy
    adrp    x9, tls_hostname
    add     x9, x9, :lo12:tls_hostname
    strb    wzr, [x9, x20]
    adrp    x9, tls_hostname_len
    add     x9, x9, :lo12:tls_hostname_len
    str     w20, [x9]
    adrp    x9, tls_hostname_is_ip
    add     x9, x9, :lo12:tls_hostname_is_ip
    str     w21, [x9]
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_HOSTNAME
99: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_gen_ephemeral: random/session/privadas/publicas
tls_gen_ephemeral:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    adrp    x0, tls_client_random
    add     x0, x0, :lo12:tls_client_random
    mov     w1, #32
    bl      tls_entropy
    cbnz    w0, 99f
    adrp    x0, tls_session_id
    add     x0, x0, :lo12:tls_session_id
    mov     w1, #32
    bl      tls_entropy
    cbnz    w0, 99f
    adrp    x0, tls_priv_x25519
    add     x0, x0, :lo12:tls_priv_x25519
    mov     w1, #32
    bl      tls_entropy
    cbnz    w0, 99f
    // P-256: escalar em [1,n-1], repetir se fora (raro)
    mov     w19, #0
1:  cmp     w19, #16
    b.ge    90f
    add     w19, w19, #1
    adrp    x0, tls_priv_p256
    add     x0, x0, :lo12:tls_priv_p256
    mov     w1, #32
    bl      tls_entropy
    cbnz    w0, 99f
    // zero?
    adrp    x9, tls_priv_p256
    add     x9, x9, :lo12:tls_priv_p256
    mov     w10, #0
    mov     w11, #0
11: ldrb    w12, [x9, x11]
    orr     w10, w10, w12
    add     w11, w11, #1
    cmp     w11, #32
    b.lt    11b
    cbz     w10, 1b
    // < n? comparar BE com a ordem da curva
    adrp    x9, tls_priv_p256
    add     x9, x9, :lo12:tls_priv_p256
    adrp    x10, tls_p256_n
    add     x10, x10, :lo12:tls_p256_n
    mov     w11, #0
12: cmp     w11, #32
    b.ge    1b                      // igual a n: repetir
    ldrb    w12, [x9, x11]
    ldrb    w13, [x10, x11]
    cmp     w12, w13
    b.lo    2f                      // menor: ok
    b.hi    1b                      // maior: repetir
    add     w11, w11, #1
    b       12b
2:  // publicas
    adrp    x0, tls_pub_x25519
    add     x0, x0, :lo12:tls_pub_x25519
    adrp    x1, tls_priv_x25519
    add     x1, x1, :lo12:tls_priv_x25519
    adrp    x2, tls_x25519_base
    add     x2, x2, :lo12:tls_x25519_base
    bl      crypto_x25519
    cbnz    w0, 91f
    adrp    x0, tls_priv_p256
    add     x0, x0, :lo12:tls_priv_p256
    adrp    x1, tls_pub_p256
    add     x1, x1, :lo12:tls_pub_p256
    bl      p256_public             // tls_crypto.S
    cbnz    w0, 91f
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_ENTROPY
    b       99f
91: mov     w0, #TLS_E_CRYPTO
99: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_reset_state: limpa estado de ligacao (nao entropia)
tls_reset_state:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, tls_state
    add     x0, x0, :lo12:tls_state
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, tls_last_err
    add     x0, x0, :lo12:tls_last_err
    str     wzr, [x0]
    adrp    x0, tls_x509_err
    add     x0, x0, :lo12:tls_x509_err
    str     wzr, [x0]
    adrp    x0, tls_alert_recv_valid
    add     x0, x0, :lo12:tls_alert_recv_valid
    str     wzr, [x0]
    adrp    x0, tls_alert_sent
    add     x0, x0, :lo12:tls_alert_sent
    mov     w1, #-1
    str     w1, [x0]
    adrp    x0, tls_suite
    add     x0, x0, :lo12:tls_suite
    str     wzr, [x0]
    adrp    x0, tls_hashlen
    add     x0, x0, :lo12:tls_hashlen
    mov     w1, #32
    str     w1, [x0]
    adrp    x0, tls_keylen
    add     x0, x0, :lo12:tls_keylen
    mov     w1, #32
    str     w1, [x0]
    adrp    x0, tls_group
    add     x0, x0, :lo12:tls_group
    str     wzr, [x0]
    adrp    x0, tls_hrr_done
    add     x0, x0, :lo12:tls_hrr_done
    str     wzr, [x0]
    adrp    x0, tls_cookie_len
    add     x0, x0, :lo12:tls_cookie_len
    str     wzr, [x0]
    adrp    x0, tls_transcript_len
    add     x0, x0, :lo12:tls_transcript_len
    str     wzr, [x0]
    adrp    x0, tls_rx_off
    add     x0, x0, :lo12:tls_rx_off
    str     wzr, [x0]
    adrp    x0, tls_rx_len
    add     x0, x0, :lo12:tls_rx_len
    str     wzr, [x0]
    adrp    x0, tls_plain_off
    add     x0, x0, :lo12:tls_plain_off
    str     wzr, [x0]
    adrp    x0, tls_plain_avail
    add     x0, x0, :lo12:tls_plain_avail
    str     wzr, [x0]
    adrp    x0, tls_hs_len
    add     x0, x0, :lo12:tls_hs_len
    str     wzr, [x0]
    adrp    x0, tls_alpn_len
    add     x0, x0, :lo12:tls_alpn_len
    str     wzr, [x0]
    adrp    x0, tls_got_cr
    add     x0, x0, :lo12:tls_got_cr
    str     wzr, [x0]
    adrp    x0, tls_pending_ku
    add     x0, x0, :lo12:tls_pending_ku
    str     wzr, [x0]
    adrp    x0, tls_ks_mask
    add     x0, x0, :lo12:tls_ks_mask
    ldr     w1, [x0]
    cbnz    w1, 1f
    mov     w1, #3                  // omissao: os dois shares
    str     w1, [x0]
1:  bl      tls_wipe_secrets
    ldp     x19, x30, [sp], #16
    ret

// tls_connect / tls_upgrade: ver cabecalho
tls_connect:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // ip ptr
    mov     w20, w1                 // porta
    mov     x21, x2                 // hostname
    mov     x22, x3                 // hostname len
    bl      tls_connect_inner
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

tls_upgrade:                        // STARTTLS: TCP ja ligado
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x21, x0                 // hostname
    mov     x22, x1                 // hostname len
    mov     x19, #0                 // ip=0: nao ligar TCP novo
    mov     w20, #0
    bl      tls_connect_inner
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// x19=ip ptr ou 0 (upgrade), w20=porta, x21=hostname,
// x22=hostname len. Pode destruir x19-x25.
tls_connect_inner:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    // ligacao TLS anterior aberta? fechar primeiro (connect);
    // upgrade com TLS ja ativo e erro de estado
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    ldr     w9, [x9]
    cmp     w9, #2
    b.ne    1f
    cbz     x19, 97f
    bl      tls_close
1:  bl      tls_reset_state
    mov     x0, x21
    mov     x1, x22
    bl      tls_check_hostname
    cbnz    w0, 90f
    bl      wall_now_unix_ms
    cmp     x0, #0
    b.lt    91f                     // sem relogio: nao ligar
    mov     x0, #TLS_TIMEOUT_MS
    bl      tls_now_deadline
    adrp    x9, tls_deadline
    add     x9, x9, :lo12:tls_deadline
    str     x0, [x9]
    mov     x23, x0                 // prazo handshake
    bl      tls_gen_ephemeral
    cbnz    w0, 90f
    cbz     x19, 21f                // upgrade: TCP ja ligado
    mov     x0, x19
    mov     w1, w20
    bl      tcp_connect
    cbnz    w0, 92f
    adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    mov     w10, #1
    str     w10, [x9]
    // esperar TCP estabelecido
2:  bl      net_poll
    adrp    x9, tcp_state
    add     x9, x9, :lo12:tcp_state
    ldr     w9, [x9]
    cmp     w9, #2
    b.eq    3f
    cbz     w9, 92f
    mov     x0, x23
    bl      tls_expired
    cbnz    w0, 93f
    b       2b
21: adrp    x9, tcp_state
    add     x9, x9, :lo12:tcp_state
    ldr     w9, [x9]
    cmp     w9, #2
    b.ne    92f                     // upgrade sem TCP estabelecido
    adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    mov     w10, #1
    str     w10, [x9]
3:  mov     w0, #0
    bl      tls_build_ch             // CH1 + CCS
    cbnz    w0, 90f
    // --- esperar ServerHello (com possivel HRR) ---
4:  mov     x0, x23
    bl      tls_wait_record
    cmp     w0, #1
    b.ne    90f                     // w0 = erro
    adrp    x9, tls_rec_type
    add     x9, x9, :lo12:tls_rec_type
    ldr     w24, [x9]
    cmp     w24, #20                // CCS: ignorar
    b.eq    41f
    cmp     w24, #21                // alerta claro
    b.eq    42f
    cmp     w24, #22
    b.ne    94f
    bl      tls_rec_payload
    mov     x25, x0
    mov     w24, w1
    mov     x0, x25
    mov     x1, x24
    bl      tls_hs_feed
    cbnz    w0, 90f
    bl      tls_consume_record
    bl      tls_hs_next
    cmp     w0, #0
    b.eq    4b                      // SH fragmentado: esperar
    b.lt    90f
    cmp     w0, #2                   // server_hello
    b.ne    94f
    bl      tls_parse_sh
    mov     w24, w0
    cmp     w24, #0
    b.lt    90f
    // nada mais no buffer handshake alem do SH
    adrp    x9, tls_hs_len
    add     x9, x9, :lo12:tls_hs_len
    ldr     w9, [x9]
    adrp    x10, tls_hs_msg_len
    add     x10, x10, :lo12:tls_hs_msg_len
    ldr     w10, [x10]
    cmp     w9, w10
    b.ne    94f
    cbz     w24, 5f                 // SH normal
    // --- HelloRetryRequest ---
    adrp    x9, tls_hrr_done
    add     x9, x9, :lo12:tls_hrr_done
    ldr     w9, [x9]
    cbnz    w9, 95f                 // segundo HRR: ilegal
    mov     w9, #1
    adrp    x10, tls_hrr_done
    add     x10, x10, :lo12:tls_hrr_done
    str     w9, [x10]
    // grupo escolhido nao pode ja ter share enviado
    adrp    x9, tls_hrr_group
    add     x9, x9, :lo12:tls_hrr_group
    ldr     w9, [x9]
    cmp     w9, #TLS_GROUP_X25519
    b.eq    43f
    mov     w10, #2
    b       44f
43: mov     w10, #1
44: adrp    x9, tls_ks_mask
    add     x9, x9, :lo12:tls_ks_mask
    ldr     w9, [x9]
    tst     w9, w10
    b.ne    95f
    // transcript = message_hash(H(CH1)) || HRR
    adrp    x0, tls_hash_buf
    add     x0, x0, :lo12:tls_hash_buf
    bl      tls_transcript_hash
    adrp    x9, tls_transcript_len
    add     x9, x9, :lo12:tls_transcript_len
    str     wzr, [x9]
    adrp    x21, tls_tmp_buf
    add     x21, x21, :lo12:tls_tmp_buf
    mov     w9, #254                // message_hash
    strb    w9, [x21]
    strb    wzr, [x21, #1]
    strb    wzr, [x21, #2]
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w9, [x9]
    strb    w9, [x21, #3]
    add     x0, x21, #4
    adrp    x1, tls_hash_buf
    add     x1, x1, :lo12:tls_hash_buf
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w2, [x9]
    bl      tls_copy
    adrp    x9, tls_hashlen
    add     x9, x9, :lo12:tls_hashlen
    ldr     w9, [x9]
    add     x1, x9, #4
    mov     x0, x21
    bl      tls_transcript_add
    cbnz    w0, 90f
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    bl      tls_transcript_add      // HRR
    cbnz    w0, 90f
    bl      tls_hs_consume
    mov     w0, #1
    bl      tls_build_ch             // CH2 + CCS
    cbnz    w0, 90f
    b       4b
41: bl      tls_consume_record
    b       4b
42: bl      tls_rec_payload
    bl      tls_note_alert
    bl      tls_consume_record
    mov     w0, #TLS_E_ALERT
    b       90f
5:  // SH normal: transcript, ECDHE, chaves handshake
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    bl      tls_transcript_add
    cbnz    w0, 90f
    bl      tls_hs_consume
    bl      tls_ecdhe
    cbnz    w0, 90f
    bl      tls_schedule_handshake
    cbnz    w0, 90f
    // --- flight cifrada: EE [CR] Cert CV Finished ---
    mov     w24, #0                 // etapa: 0 EE 1 CR/Cert
                                    // 2 CV 3 Fin 4 feito
6:  cmp     w24, #4
    b.ge    7f
    // mensagens completas ja no buffer?
    bl      tls_hs_next
    cmp     w0, #0
    b.gt    61f
    b.lt    90f
    mov     x0, x23
    bl      tls_wait_record
    cmp     w0, #1
    b.ne    90f
    adrp    x9, tls_rec_type
    add     x9, x9, :lo12:tls_rec_type
    ldr     w9, [x9]
    cmp     w9, #20
    b.eq    62f                     // CCS dummy
    cmp     w9, #21
    b.eq    63f                     // alerta claro (tardio)
    cmp     w9, #23
    b.ne    94f                     // handshake claro apos SH
    bl      tls_decrypt_record
    cmp     w0, #0
    b.lt    90f
    cmp     w0, #21
    b.eq    64f                     // alerta cifrado
    cmp     w0, #22
    b.ne    94f                     // app data antes do Finished
    adrp    x0, tls_plain_buf
    add     x0, x0, :lo12:tls_plain_buf
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    ldr     w1, [x9]
    bl      tls_hs_feed
    cbnz    w0, 90f
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    str     wzr, [x9]
    b       6b
62: bl      tls_rec_payload
    ldrb    w9, [x0]
    cmp     w9, #1
    b.ne    94f
    bl      tls_consume_record
    b       6b
63: bl      tls_rec_payload
    bl      tls_note_alert
    bl      tls_consume_record
    mov     w0, #TLS_E_ALERT
    b       90f
64: adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    ldr     w9, [x9]
    cmp     w9, #2
    b.ne    94f
    adrp    x0, tls_plain_buf
    add     x0, x0, :lo12:tls_plain_buf
    bl      tls_note_alert
    mov     w0, #TLS_E_ALERT
    b       90f
61: // processar mensagem w0 na etapa w24
    mov     w25, w0                 // tipo
    cmp     w24, #0
    b.eq    610f
    cmp     w24, #1
    b.eq    611f
    cmp     w24, #2
    b.eq    612f
    // etapa 3: Finished
    cmp     w25, #20
    b.ne    94f
    adrp    x0, tls_sec_s_hs
    add     x0, x0, :lo12:tls_sec_s_hs
    bl      tls_verify_finished
    cbnz    w0, 90f
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    bl      tls_transcript_add
    cbnz    w0, 90f
    bl      tls_hs_consume
    mov     w24, #4
    b       6b
610: cmp     w25, #8                // encrypted_extensions
    b.ne    94f
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    bl      tls_transcript_add
    cbnz    w0, 90f
    bl      tls_process_ee
    cbnz    w0, 90f
    bl      tls_hs_consume
    mov     w24, #1
    b       6b
611: cmp     w25, #13               // certificate_request
    b.eq    613f
    cmp     w25, #11               // certificate
    b.ne    94f
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    bl      tls_transcript_add
    cbnz    w0, 90f
    bl      tls_process_cert
    cbnz    w0, 90f
    bl      tls_hs_consume
    mov     w24, #2
    b       6b
613: adrp    x9, tls_got_cr
    add     x9, x9, :lo12:tls_got_cr
    ldr     w9, [x9]
    cbnz    w9, 94f                 // CR duplicado
    mov     w9, #1
    adrp    x10, tls_got_cr
    add     x10, x10, :lo12:tls_got_cr
    str     w9, [x10]
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    bl      tls_transcript_add
    cbnz    w0, 90f
    bl      tls_hs_consume
    b       6b                        // continua etapa 1
612: cmp     w25, #15               // certificate_verify
    b.ne    94f
    bl      tls_process_cv           // transcript sem CV
    cbnz    w0, 90f
    adrp    x0, tls_hs_buf
    add     x0, x0, :lo12:tls_hs_buf
    adrp    x9, tls_hs_msg_len
    add     x9, x9, :lo12:tls_hs_msg_len
    ldr     w1, [x9]
    bl      tls_transcript_add
    cbnz    w0, 90f
    bl      tls_hs_consume
    mov     w24, #3
    b       6b
7:  // nada pendente no buffer handshake (NST usa chaves app)
    adrp    x9, tls_hs_len
    add     x9, x9, :lo12:tls_hs_len
    ldr     w9, [x9]
    cbnz    w9, 94f
    bl      tls_schedule_app
    cbnz    w0, 90f
    bl      tls_send_client_finished
    cbnz    w0, 90f
    adrp    x0, tls_sec_c_ap
    add     x0, x0, :lo12:tls_sec_c_ap
    bl      tls_install_tx
    cbnz    w0, 96f
    adrp    x0, tls_sec_s_ap
    add     x0, x0, :lo12:tls_sec_s_ap
    bl      tls_install_rx
    cbnz    w0, 96f
    // apagar segredos de handshake/master
    adrp    x0, tls_sec_hs
    add     x0, x0, :lo12:tls_sec_hs
    mov     x1, #48
    bl      tls_zero
    adrp    x0, tls_sec_master
    add     x0, x0, :lo12:tls_sec_master
    mov     x1, #48
    bl      tls_zero
    adrp    x0, tls_sec_c_hs
    add     x0, x0, :lo12:tls_sec_c_hs
    mov     x1, #48
    bl      tls_zero
    adrp    x0, tls_sec_s_hs
    add     x0, x0, :lo12:tls_sec_s_hs
    mov     x1, #48
    bl      tls_zero
    adrp    x0, tls_sec_derived
    add     x0, x0, :lo12:tls_sec_derived
    mov     x1, #48
    bl      tls_zero
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    mov     w10, #2
    str     w10, [x9]
    adrp    x9, tls_last_err
    add     x9, x9, :lo12:tls_last_err
    str     wzr, [x9]
    mov     w0, #0
    b       99f
90: // w0 = codigo de erro
    mov     w19, w0
    mov     w0, w19
    bl      tls_fail
    b       99f
91: mov     w0, #TLS_E_CLOCK
    adrp    x9, tls_last_err
    add     x9, x9, :lo12:tls_last_err
    str     w0, [x9]
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    str     wzr, [x9]
    b       99f
92: mov     w0, #TLS_E_TCP
    b       90b
93: mov     w0, #TLS_E_TIMEOUT
    b       90b
94: mov     w0, #TLS_E_PROTO
    b       90b
95: mov     w0, #TLS_E_HRR
    b       90b
96: mov     w0, #TLS_E_CRYPTO
    b       90b
97: mov     w0, #TLS_E_STATE
    adrp    x9, tls_last_err
    add     x9, x9, :lo12:tls_last_err
    str     w0, [x9]
99: ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// Dados de aplicacao
// ------------------------------------------------------------
// tls_send: x0=buf w1=len -> w0=len ou <0
tls_send:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    ldr     w9, [x9]
    cmp     w9, #2
    b.ne    90f
    cmp     w20, #0
    b.lt    90f
    cbz     w20, 8f
    mov     x0, #TLS_TIMEOUT_MS
    bl      tls_now_deadline
    mov     x21, x0                 // prazo
    // KeyUpdate pendente (pedido do servidor) sai primeiro
    adrp    x9, tls_pending_ku
    add     x9, x9, :lo12:tls_pending_ku
    ldr     w9, [x9]
    cbz     w9, 1f
    mov     w0, #0
    mov     x1, x21
    bl      tls_send_ku
    cbnz    w0, 91f
1:  mov     w22, #0                 // enviados
2:  cmp     w22, w20
    b.ge    8f
    adrp    x9, tls_tx_records
    add     x9, x9, :lo12:tls_tx_records
    ldr     x9, [x9]
    mov     x10, #1048576           // 2^20 registos/chave
    cmp     x9, x10
    b.lt    3f
    mov     w0, #0
    mov     x1, x21
    bl      tls_send_ku
    cbnz    w0, 91f
3:  sub     w23, w20, w22
    cmp     w23, #16384
    b.le    4f
    mov     w23, #16384
4:  mov     w0, #23
    add     x1, x19, w22, uxtw
    mov     x2, x23
    mov     x3, x21
    bl      tls_send_encrypted
    cbnz    w0, 91f
    add     w22, w22, w23
    b       2b
8:  mov     w0, w20
    b       99f
90: mov     w0, #TLS_E_STATE
    adrp    x9, tls_last_err
    add     x9, x9, :lo12:tls_last_err
    str     w0, [x9]
    b       99f
91: mov     w19, w0
    mov     w0, w19
    bl      tls_fail
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_process_post_hs: mensagens handshake pos-handshake no
// tls_hs_buf (NST/KU). -> w0=0 continua, <0 erro.
// Consome todas as completas; parcial fica no buffer.
tls_process_post_hs:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
1:  bl      tls_hs_next
    cmp     w0, #0
    b.eq    8f
    b.lt    99f
    mov     w19, w0
    cmp     w19, #4                 // new_session_ticket
    b.eq    2f
    cmp     w19, #24                // key_update
    b.eq    3f
    mov     w0, #TLS_E_PROTO        // CR pos-handshake etc:
    b       99f                      // nao oferecemos auth
2:  bl      tls_hs_consume          // ticket ignorado (sem PSK)
    b       1b
3:  bl      tls_rd_msg_body
    bl      tls_rremain
    cmp     w0, #1
    b.ne    90f
    bl      tls_r8
    cmp     w0, #1
    b.hi    90f
    mov     w20, w0                 // update_requested
    bl      tls_hs_consume
    adrp    x0, tls_sec_s_ap
    add     x0, x0, :lo12:tls_sec_s_ap
    bl      tls_rotate_secret
    cbnz    w0, 91f
    adrp    x0, tls_sec_s_ap
    add     x0, x0, :lo12:tls_sec_s_ap
    bl      tls_install_rx
    cbnz    w0, 91f
    cbz     w20, 1b
    adrp    x9, tls_pending_ku
    add     x9, x9, :lo12:tls_pending_ku     // responder no proximo send
    mov     w10, #1
    str     w10, [x9]
    b       1b
8:  mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_PROTO
    b       99f
91: mov     w0, #TLS_E_CRYPTO
99: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tls_recv: x0=buf w1=max -> w0>0 / 0 nenhum / -1 fechado
tls_recv:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #0
    b.le    97f
    mov     w21, #0                 // registos processados
1:  // claro em fila?
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    ldr     w22, [x9]
    cbz     w22, 2f
    cmp     w22, w20
    b.le    11f
    mov     w22, w20
11: adrp    x9, tls_plain_off
    add     x9, x9, :lo12:tls_plain_off
    ldr     w23, [x9]
    mov     x0, x19
    adrp    x1, tls_plain_buf
    add     x1, x1, :lo12:tls_plain_buf
    add     x1, x1, w23, uxtw
    mov     x2, x22
    bl      tls_copy
    add     w23, w23, w22
    adrp    x9, tls_plain_off
    add     x9, x9, :lo12:tls_plain_off
    str     w23, [x9]
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    ldr     w10, [x9]
    sub     w10, w10, w22
    str     w10, [x9]
    cbnz    w10, 12f
    adrp    x9, tls_plain_off
    add     x9, x9, :lo12:tls_plain_off
    str     wzr, [x9]
12: mov     w0, w22
    b       99f
2:  adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    ldr     w9, [x9]
    cmp     w9, #2
    b.ne    97f                     // fechado/erro/sem ligacao
    cmp     w21, #16                // limite por chamada
    b.ge    96f
    bl      tls_peek_record
    cmp     w0, #1
    b.eq    3f
    cmp     w0, #0
    b.lt    90f                     // erro protocolo
    bl      net_poll
    bl      tls_recv_more
    cmp     w0, #0
    b.gt    2b
    b.lt    95f                     // EOF sem close_notify
    b       96f                      // nada por agora
3:  add     w21, w21, #1
    adrp    x9, tls_rec_type
    add     x9, x9, :lo12:tls_rec_type
    ldr     w22, [x9]
    cmp     w22, #23
    b.eq    4f
    cmp     w22, #21                // alerta claro tardio:
    b.eq    5f                       // aceitar e tratar igual
    mov     w0, #TLS_E_PROTO        // CCS/handshake claro
    b       90f
5:  bl      tls_rec_payload
    bl      tls_note_alert
    mov     w22, w0
    bl      tls_consume_record
    b       6f
4:  bl      tls_decrypt_record
    cmp     w0, #0
    b.lt    90f
    cmp     w0, #23
    b.eq    1b                       // app data em fila
    cmp     w0, #22
    b.eq    7f                       // NST/KeyUpdate
    // alerta cifrado
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    ldr     w9, [x9]
    cmp     w9, #2
    b.ne    94f
    adrp    x0, tls_plain_buf
    add     x0, x0, :lo12:tls_plain_buf
    bl      tls_note_alert
    mov     w22, w0
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    str     wzr, [x9]
6:  cmp     w22, #TLS_AL_CLOSE
    b.ne    93f
    // close_notify limpo
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    mov     w10, #3
    str     w10, [x9]
    bl      tcp_close
    adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    str     wzr, [x9]
    bl      tls_wipe_secrets
    mov     w0, #-1
    b       99f
7:  adrp    x0, tls_plain_buf
    add     x0, x0, :lo12:tls_plain_buf
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    ldr     w1, [x9]
    bl      tls_hs_feed
    cbnz    w0, 90f
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    str     wzr, [x9]
    bl      tls_process_post_hs
    cbnz    w0, 90f
    b       2b
90: mov     w19, w0
    mov     w0, w19
    bl      tls_fail
    mov     w0, #-1
    b       99f
93: mov     w0, #TLS_E_ALERT
    adrp    x9, tls_last_err
    add     x9, x9, :lo12:tls_last_err
    str     w0, [x9]
    bl      tcp_close
    adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    str     wzr, [x9]
    bl      tls_wipe_secrets
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    mov     w10, #4
    str     w10, [x9]
    mov     w0, #-1
    b       99f
94: mov     w0, #TLS_E_PROTO
    b       90b
95: mov     w0, #TLS_E_CLOSED
    b       90b
96: mov     w0, #0
    b       99f
97: mov     w0, #-1
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// tls_close: close_notify (se aberto) + tcp_close
tls_close:
    stp     x19, x30, [sp, #-16]!
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    ldr     w19, [x9]
    cbz     w19, 8f
    cmp     w19, #2
    b.ne    1f
    mov     w0, #TLS_AL_CLOSE
    bl      tls_send_alert
1:  adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    ldr     w9, [x9]
    cbz     w9, 2f
    bl      tcp_close
    adrp    x9, tls_tcp_owned
    add     x9, x9, :lo12:tls_tcp_owned
    str     wzr, [x9]
2:  bl      tls_wipe_secrets
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    str     wzr, [x9]
    adrp    x9, tls_plain_avail
    add     x9, x9, :lo12:tls_plain_avail
    str     wzr, [x9]
    adrp    x9, tls_hs_len
    add     x9, x9, :lo12:tls_hs_len
    str     wzr, [x9]
    adrp    x9, tls_rx_off
    add     x9, x9, :lo12:tls_rx_off
    str     wzr, [x9]
    adrp    x9, tls_rx_len
    add     x9, x9, :lo12:tls_rx_len
    str     wzr, [x9]
8:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

tls_last_error:
    adrp    x0, tls_last_err
    add     x0, x0, :lo12:tls_last_err
    ldr     w0, [x0]
    ret

tls_last_alert:
    adrp    x0, tls_alert_recv_valid
    add     x0, x0, :lo12:tls_alert_recv_valid
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, tls_alert_recv
    add     x0, x0, :lo12:tls_alert_recv
    ldr     w0, [x0]
    ret
1:  mov     w0, #-1
    ret

tls_get_state:
    adrp    x0, tls_state
    add     x0, x0, :lo12:tls_state
    ldr     w0, [x0]
    ret

tls_get_suite:
    adrp    x0, tls_suite
    add     x0, x0, :lo12:tls_suite
    ldr     w0, [x0]
    ret

// tls_alpn: x0=out w1=max -> w0 copiados
tls_alpn:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x9, tls_alpn_len
    add     x9, x9, :lo12:tls_alpn_len
    ldr     w9, [x9]
    cmp     w20, w9
    b.le    1f
    mov     w20, w9
1:  cmp     w20, #0
    b.le    2f
    mov     x0, x19
    adrp    x1, tls_alpn_buf
    add     x1, x1, :lo12:tls_alpn_buf
    mov     x2, x20
    bl      tls_copy
    mov     w0, w20
    b       9f
2:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tls_key_update: voluntario, update_not_requested
tls_key_update:
    stp     x19, x30, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x9, tls_state
    add     x9, x9, :lo12:tls_state
    ldr     w9, [x9]
    cmp     w9, #2
    b.ne    90f
    mov     x0, #TLS_TIMEOUT_MS
    bl      tls_now_deadline
    mov     x1, x0
    mov     w0, #0
    bl      tls_send_ku
    cbnz    w0, 91f
    mov     w0, #0
    b       99f
90: mov     w0, #TLS_E_STATE
    b       99f
91: mov     w19, w0
    mov     w0, w19
    bl      tls_fail
99: ldr     x30, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

tls_last_x509_error:
    adrp    x0, tls_x509_err
    add     x0, x0, :lo12:tls_x509_err
    ldr     w0, [x0]
    ret

// tls_set_alpn: x0=ptr x1=len(0..31) -> w0=0/-1
tls_set_alpn:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #31
    b.hi    90f
    cbz     x20, 1f
    cbz     x19, 90f
    adrp    x0, tls_alpn_offer
    add     x0, x0, :lo12:tls_alpn_offer
    mov     x1, x19
    mov     x2, x20
    bl      tls_copy
1:  adrp    x9, tls_alpn_offer_len
    add     x9, x9, :lo12:tls_alpn_offer_len
    str     w20, [x9]
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// Dados
// ------------------------------------------------------------
.section .rodata,"a",@progbits
.align 3
tls_zeros:          .space 64
tls_str_tls13:      .ascii "tls13 "
tls_str_key:        .asciz "key"
tls_str_iv:         .asciz "iv"
tls_str_derived:    .asciz "derived"
tls_str_c_hs:       .asciz "c hs traffic"
tls_str_s_hs:       .asciz "s hs traffic"
tls_str_c_ap:       .asciz "c ap traffic"
tls_str_s_ap:       .asciz "s ap traffic"
tls_str_finished:   .asciz "finished"
tls_str_traffic_upd:.asciz "traffic upd"
tls_str_http11:     .ascii "http/1.1"
tls_str_cv_context: .ascii "TLS 1.3, server CertificateVerify"
tls_sigalgs:        .byte 0x04,0x03, 0x05,0x03, 0x08,0x07
                    .byte 0x08,0x04, 0x08,0x05, 0x08,0x06
tls_sigalgs_cert:   .byte 0x04,0x03, 0x05,0x03, 0x08,0x07
                    .byte 0x08,0x04, 0x08,0x05, 0x08,0x06
                    .byte 0x04,0x01, 0x05,0x01, 0x06,0x01
tls_hrr_magic:      .byte 0xCF,0x21,0xAD,0x74,0xE5,0x9A,0x61,0x11
                    .byte 0xBE,0x1D,0x8C,0x02,0x1E,0x65,0xB8,0x91
                    .byte 0xC2,0xA2,0x11,0x16,0x7A,0xBB,0x8C,0x5E
                    .byte 0x07,0x9E,0x09,0xE2,0xC8,0xA8,0x33,0x9C
tls_downgrade1:     .ascii "DOWNGRD\x01"
tls_downgrade0:     .ascii "DOWNGRD\x00"
tls_x25519_base:    .byte 9
                    .space 31
tls_p256_n:         .byte 0xFF,0xFF,0xFF,0xFF,0x00,0x00,0x00,0x00
                    .byte 0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF
                    .byte 0xBC,0xE6,0xFA,0xAD,0xA7,0x17,0x9E,0x84
                    .byte 0xF3,0xB9,0xCA,0xC2,0xFC,0x63,0x25,0x51
tls_oid_ec:         .byte 0x2A,0x86,0x48,0xCE,0x3D,0x02,0x01
tls_oid_p256:       .byte 0x2A,0x86,0x48,0xCE,0x3D,0x03,0x01,0x07
tls_oid_p384:       .byte 0x2B,0x81,0x04,0x00,0x22
tls_oid_rsa:        .byte 0x2A,0x86,0x48,0x86,0xF7,0x0D,0x01,0x01,0x01
tls_oid_ed25519:    .byte 0x2B,0x65,0x70

.section .data,"aw",@progbits
.align 3
tls_alpn_offer:     .ascii "http/1.1"
                    .space 24
tls_alpn_offer_len: .word 8
.section .bss,"aw",@nobits
.align 3
tls_state:          .word 0
tls_last_err:       .word 0
tls_x509_err:       .word 0
tls_alert_recv:     .word 0
tls_alert_recv_valid:.word 0
tls_alert_sent:     .word 0
tls_suite:          .word 0
tls_hashlen:        .word 0
tls_keylen:         .word 0
tls_group:          .word 0
tls_ks_mask:        .word 0   // 0->3 em reset; teste pode por 1/2
tls_hrr_done:       .word 0
tls_hrr_group:      .word 0
tls_cookie_len:     .word 0
tls_hostname_len:   .word 0
tls_hostname_is_ip: .word 0
tls_peer_share_len: .word 0
tls_transcript_len: .word 0
tls_rx_off:         .word 0
tls_rx_len:         .word 0
tls_rec_type:       .word 0
tls_rec_len:        .word 0
tls_plain_off:      .word 0
tls_plain_avail:    .word 0
tls_hs_len:         .word 0
tls_hs_msg_len:     .word 0
tls_cert_len:       .word 0
tls_leaf_off:       .word 0
tls_leaf_len:       .word 0
tls_spki_len:       .word 0
tls_spki_alg:       .word 0
tls_leaf_pub_len:   .word 0
tls_alpn_len:       .word 0
tls_got_cr:         .word 0
tls_pending_ku:     .word 0
tls_tcp_owned:      .word 0
tls_tx_valid:       .word 0
tls_rx_valid:       .word 0
tls_ent_state:      .word 0
tls_entropy_require_hw:.word 0
tls_rd_err:         .word 0
tls_bld_err:        .word 0
tls_der_clen:       .word 0
tls_der_total:      .word 0
tls_ch_len:         .word 0
.align 3
tls_entropy_hook:   .quad 0   // gancho: 0=desligado
tls_entropy_ctr:    .quad 0
tls_deadline:       .quad 0
tls_tx_seq:         .quad 0
tls_rx_seq:         .quad 0
tls_tx_records:     .quad 0
tls_rd_ptr:         .quad 0
tls_rd_end:         .quad 0
tls_bld_start:      .quad 0
tls_bld_ptr:        .quad 0
tls_bld_end:        .quad 0
tls_der_content:    .quad 0
tls_der_next:       .quad 0
tls_spki_ptr:       .quad 0
tls_rsa_n_ptr:      .quad 0
tls_rsa_e_ptr:      .quad 0
tls_rsa_n_len:      .word 0
tls_rsa_e_len:      .word 0
tls_hostname:       .space 256
tls_alpn_buf:       .space 32
tls_cookie:         .space TLS_COOKIE_CAP
tls_client_random:  .space 32
tls_session_id:     .space 32
tls_server_random:  .space 32
tls_peer_share:     .space 65
tls_pub_x25519:     .space 32
tls_pub_p256:       .space 65
tls_leaf_pub:       .space 97
tls_alert_buf:      .space 2
tls_ccs_byte:       .space 1
tls_ku_buf:         .space 8
tls_nonce_buf:      .space 12
tls_hash_buf:       .space 48
tls_hash_buf2:      .space 48
tls_fin_key:        .space 48
tls_tmp_secret:     .space 48
tls_zero48:         .space 48
tls_cv_content:     .space 160
tls_tmp_buf:        .space 512
tls_info_buf:       .space 320
tls_expand_msg:     .space 512
tls_expand_t:       .space 48
tls_hmac_key:       .space 128
tls_hmac_inner:     .space 48
tls_hmac_buf:       .space 768
tls_ent_pool:       .space 128
tls_ent_buf:        .space 256
tls_ent_block:      .space 32
tls_ch_buf:         .space TLS_CH_CAP
// segredos/chaves/privadas contiguos p/ apagar de uma vez
.align 3
tls_entropy_seed:   .space 32
tls_secrets_start:
tls_priv_x25519:    .space 32
tls_priv_p256:      .space 32
tls_shared:         .space 32
tls_sec_early:      .space 48
tls_sec_derived:    .space 48
tls_sec_hs:         .space 48
tls_sec_master:     .space 48
tls_sec_c_hs:       .space 48
tls_sec_s_hs:       .space 48
tls_sec_c_ap:       .space 48
tls_sec_s_ap:       .space 48
tls_tx_key:         .space 32
tls_tx_iv:          .space 12
tls_rx_key:         .space 32
tls_rx_iv:          .space 12
tls_secrets_end:
tls_transcript:     .space TLS_TRANSCRIPT_CAP
tls_rx_buf:         .space TLS_RX_CAP
tls_plain_buf:      .space TLS_PLAIN_CAP
tls_hs_buf:         .space TLS_HS_CAP
tls_cert_buf:       .space TLS_CERT_CAP
tls_tx_buf:         .space TLS_TX_CAP
.section .text,"ax",@progbits
