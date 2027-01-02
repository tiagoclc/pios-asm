.section .text,"ax",@progbits
// ============================================================
// tls_x509.S - Validacao X.509 para o cliente TLS 1.3 (v0.10).
// Parser ASN.1/DER defensivo + cadeia ate as raizes Mozilla
// embutidas (tls_roots.inc, gerado por tools/make_tls_roots.py).
// Desenvolvido por tiagoclc
//
// ABI PUBLICA
//   x509_verify_chain(x0=certs, x1=certs_len, x2=hostname,
//                     x3=hostname_len, x4=epoch_seg) -> w0
//   x509_verify_chain_roots(x0..x4 idem, x5=raizes,
//                     x6=raizes_len) -> w0
//     Igual, mas com ancora personalizada (testes / CA privada).
//     x509_verify_chain usa sempre as raizes Mozilla embutidas;
//     nao ha forma de as desligar nem de aceitar auto-assinado
//     fora da loja de raizes.
//
// FORMATO de certs e de raizes (o mesmo): registos concatenados
//   [u32 LE comprimento][certificado DER]  (repetir)
//   certs: folha primeiro, depois intermedios por ordem de
//   emissao (cada um emitido pelo seguinte); o ultimo pode ser
//   um intermedio emitido por uma raiz, ou a propria raiz
//   (identica byte a byte a uma da loja: ancora sem verificar a
//   auto-assinatura, como manda a semantica de trust anchor).
//   Limites: 1..6 certificados, cada um <=16384 B, total <=64KiB;
//   raizes <=512 registos, total <=1MiB.
//   hostname: ASCII sem NUL (punycode xn-- para IDN), ponto final
//   opcional; literal IPv4 casa com SAN iPAddress. epoch_seg:
//   segundos Unix (UTC) de agora; <=0 (relogio por acertar) e
//   erro -1, nunca "aceitar sem validade".
//
// RETORNO w0: 0 = cadeia valida para este hostname neste instante
//   -1  argumento invalido (NULL, hostname malformado, epoch<=0)
//   -2  DER malformado (comprimentos, tags, tempos, duplicados)
//   -3  expirado (folha, intermedio ou raiz)
//   -4  ainda nao valido
//   -5  hostname nao casa com o SAN da folha (sem SAN dNS/iP, ou
//       sem correspondencia; CN ignorado, sem fallback)
//   -6  cadeia quebrada (emissor != subject seguinte, ou nenhuma
//       raiz da loja com o subject do emissor do topo)
//   -7  assinatura invalida
//   -8  basicConstraints (intermedio/raiz sem CA:TRUE, pathLen)
//   -9  EKU sem serverAuth (folha exige EKU com serverAuth ou
//       anyEKU; intermedio com EKU tem de incluir um dos dois)
//   -10 algoritmo nao suportado/fraco (SHA-1/MD5, RSA<2048 ou
//       >4096, curva != P-256/P-384, Ed448, PSS exotico,
//       extensao critica desconhecida, nameConstraints e
//       politicas restritivas presentes: nao as sabemos impor,
//       logo recusamos em vez de ignorar)
//   -11 keyUsage incompativel (folha sem digitalSignature,
//       CA sem keyCertSign; so quando a extensao existe)
//   -12 limite excedido (n. de certificados/tamanhos acima)
//
// VERIFICA: DER estrito (sem comprimento indefinido, comprimentos
// minimos, TLV dentro do pai, consumo exacto, INTEGERs minimos e
// nao negativos onde exigido, BIT STRING com unused-bits certos,
// versao <=v3, serial <=20 octetos, sigAlg exterior == do TBS),
// validade UTCTime/GeneralizedTime em Z com datas reais
// (incl. bissextos), SAN dNSName com wildcard so de um rotulo
// (*.exemplo.com casa www.exemplo.com, nao exemplo.com nem
// a.b.exemplo.com, nem *.com), SAN iPAddress IPv4, BC/pathLen,
// EKU, KU, assinaturas RSA PKCS#1 v1.5 e RSASSA-PSS, ECDSA
// P-256/P-384 e Ed25519, com SHA-256/384/512. Nome do emissor
// comparado byte a byte (DER) com o subject seguinte/semelhante
// na raiz; tentam-se todas as raizes com esse subject (cross-sign).
//
// NAO VERIFICA (limites honestos): revogacao (sem OCSP nem CRL:
// um certificado revogado mas dentro da validade passa), CT/SCT,
// nameConstraints/politicas (recusados com -10, nao impostos),
// lista de sufixos publicos (wildcard *.co.uk nao e detectado),
// canonicalizacao de nomes (emissor tem de ser DER identico ao
// subject), AKI/SKI (ignorados), hostname IPv6 literal, cadeia
// fora de ordem ou com certificados extra/cross-sign no meio.
// A hora vem de quem chama: relogio errado = validade errada.
//
// EXTERNS (tls_crypto.S + existentes; w0=0 ok, !=0 falha)
//   fs4_sha256(x0=buf,x1=len,x2=out32)              [fs4.S]
//   crypto_sha512(x0=buf,x1=len,x2=out64)           [crypto.S]
//   tls_sha384(x0=buf,x1=len,x2=out48)              [tls_crypto.S]
//   ecdsa_p256_verify(x0=pub65 04||X||Y, x1=digest,
//                     x2=digest_len, x3=r32 BE, x4=s32 BE)
//   ecdsa_p384_verify(x0=pub97, x1=digest, x2=digest_len,
//                     x3=r48 BE, x4=s48 BE)
//   rsa_pkcs1_verify(x0=modulo BE sem zero inicial, x1=mod_len,
//                     x2=expoente BE, x3=exp_len, x4=assinatura,
//                     x5=digest, w6=hash_alg 256/384/512)
//   rsa_pss_verify(idem, w7=salt_len)  [tls_crypto.S; MGF1=hash]
//   ed25519_verify(x0=pub32, x1=msg, x2=msg_len, x3=sig64)
// Integracao: .include "tls_x509.S" depois de
// crypto.S/tls_crypto.S em boot.S; este ficheiro inclui
// tls_roots.inc no fim. Provado em tools/test_tls_x509.py
// (Unicorn + openssl; criptografia substituida por referencias Python que
// verificam a serio). Nada testado em Pi real.
// ============================================================

.equ X509_OK,        0
.equ X509_E_ARG,    -1
.equ X509_E_DER,    -2
.equ X509_E_EXP,    -3
.equ X509_E_NYV,    -4
.equ X509_E_NAME,   -5
.equ X509_E_CHAIN,  -6
.equ X509_E_SIG,    -7
.equ X509_E_BC,     -8
.equ X509_E_EKU,    -9
.equ X509_E_ALG,   -10
.equ X509_E_KU,    -11
.equ X509_E_LIMIT, -12

.equ X509_MAX_CERTS, 6
.equ X509_MAX_CERT_LEN, 16384
.equ X509_MAX_TOTAL, 65536
.equ X509_MAX_ROOTS, 512
.equ X509_MAX_ROOTS_LEN, 1048576

// Estrutura de certificado analisado (192 B), offsets:
.equ CI_TBS,       0    // ptr TBS (TLV completo)
.equ CI_TBS_LEN,   8
.equ CI_ISSUER,    16   // ptr Name (TLV)
.equ CI_ISSUER_LEN, 24
.equ CI_SUBJECT,   32
.equ CI_SUBJECT_LEN, 40
.equ CI_NOT_BEFORE, 48  // i64 epoch
.equ CI_NOT_AFTER, 56
.equ CI_SPKI_TYPE, 64   // w: 0 desc,1 RSA,2 P-256,3 P-384,4 Ed25519
.equ CI_SIG_KIND,  68   // w: 0 desc/fraco,1 RSAv15,2 PSS,3 ECDSA,4 Ed
.equ CI_HASH_ALG,  72   // w: 256/384/512, 0 Ed/desc
.equ CI_PSS_SALT,  76   // w
.equ CI_KEY,       80   // RSA modulo / ponto EC / pub Ed (no DER)
.equ CI_KEY_LEN,   88
.equ CI_EXP,       96   // RSA expoente
.equ CI_EXP_LEN,   104
.equ CI_SIG,       112  // assinatura (apos byte unused-bits)
.equ CI_SIG_LEN,   120
.equ CI_SAN,       128  // conteudo da SEQUENCE SAN, 0 se ausente
.equ CI_SAN_LEN,   136
.equ CI_FLAGS,     144  // w bits abaixo
.equ CI_PATHLEN,   148  // w, -1 ausente
.equ CI_KU,        152  // w: byte0 | byte1<<8
.equ CI_VERSION,   156  // w 0=v1..2=v3
.equ CI_DER,       160
.equ CI_DER_LEN,   168
.equ CI_SIZE,      192

.equ CIF_BC,       1
.equ CIF_CA,       2
.equ CIF_EKU,      4
.equ CIF_EKU_SRV,  8
.equ CIF_EKU_ANY,  16
.equ CIF_KU,       32
.equ CIF_SAN,      64
.equ CIF_BAD_EXT,  128  // NC/politica restritiva/critica desconhecida

// ------------------------------------------------------------
// x509_der_read: x0=ptr x1=end ->
//   w0=0/-2, x1=tag, x2=conteudo, x3=len, x4=proximo, x5=TLV
// Estrito: tag 1 byte, sem indefinido, comprimento minimo,
// conteudo dentro de [ptr,end). Clobbers x6-x15.
// ------------------------------------------------------------
x509_der_read:
    mov     x5, x0
    cmp     x0, x1
    b.hs    .Ldr_err
    ldrb    w6, [x0], #1
    and     w7, w6, #0x1f
    cmp     w7, #0x1f
    b.eq    .Ldr_err            // tag multi-byte: nao em X.509
    cmp     x0, x1
    b.hs    .Ldr_err
    ldrb    w7, [x0], #1
    cmp     w7, #0x80
    b.lo    .Ldr_short
    and     w8, w7, #0x7f
    cbz     w8, .Ldr_err        // indefinido proibido em DER
    cmp     w8, #4
    b.hi    .Ldr_err
    add     x9, x0, x8
    cmp     x9, x1
    b.hi    .Ldr_err
    ldrb    w10, [x0]
    cbz     w10, .Ldr_err       // comprimento nao minimo
    mov     x3, #0
1:  ldrb    w10, [x0], #1
    lsl     x3, x3, #8
    orr     x3, x3, x10
    subs    w8, w8, #1
    b.ne    1b
    cmp     x3, #0x80
    b.lo    .Ldr_err            // forma longa p/ valor curto
    b       .Ldr_have_len
.Ldr_short:
    mov     x3, x7
.Ldr_have_len:
    sub     x9, x1, x0          // restante
    cmp     x3, x9
    b.hi    .Ldr_err
    mov     x2, x0
    add     x4, x0, x3
    mov     x1, x6              // tag
    mov     w0, #0
    ret
.Ldr_err:
    mov     w0, #X509_E_DER
    ret

// x509_mem_eq: x0=a x1=b x2=len -> w0=1 igual / 0 diferente
// Preserva x0-x2. Clobbers x9-x13.
x509_mem_eq:
    mov     x9, #0
1:  cmp     x9, x2
    b.hs    2f
    ldrb    w10, [x0, x9]
    ldrb    w11, [x1, x9]
    cmp     w10, w11
    b.ne    3f
    add     x9, x9, #1
    b       1b
2:  mov     w0, #1
    ret
3:  mov     w0, #0
    ret

// x509_bytes_eq: x0=a x1=alen x2=b x3=blen -> w0=1/0
// Preserva x0-x3. Clobbers x9-x13.
x509_bytes_eq:
    cmp     x1, x3
    b.ne    3f
    mov     x9, #0
1:  cmp     x9, x1
    b.hs    2f
    ldrb    w10, [x0, x9]
    ldrb    w11, [x2, x9]
    cmp     w10, w11
    b.ne    3f
    add     x9, x9, #1
    b       1b
2:  mov     w0, #1
    ret
3:  mov     w0, #0
    ret

// x509_int_strip: x0=conteudo INTEGER x1=len ->
//   w0=0/-2, x1=ptr sem zero inicial, x2=len
// Rejeita negativo e codificacao nao minima. Preserva x0.
x509_int_strip:
    cbz     x1, .Lis_err
    ldrb    w9, [x0]
    tbnz    w9, #7, .Lis_err    // negativo
    mov     x2, x1
    mov     x1, x0
    cbnz    w9, 1f
    cmp     x2, #1
    b.eq    1f                  // valor zero
    ldrb    w10, [x0, #1]
    tbz     w10, #7, .Lis_err   // zero desnecessario
    add     x1, x0, #1
    sub     x2, x2, #1
1:  mov     w0, #0
    ret
.Lis_err:
    mov     w0, #X509_E_DER
    ret

// x509_int_small: x0=conteudo x1=len -> w0=0/-2, x1=valor (<=2^31-1)
x509_int_small:
    stp     x19, x30, [sp, #-16]!
    bl      x509_int_strip
    cbnz    w0, 9f
    cmp     x2, #4
    b.hi    8f
    mov     x9, #0
    mov     x10, #0
1:  cmp     x10, x2
    b.hs    2f
    ldrb    w11, [x1, x10]
    lsl     x9, x9, #8
    orr     x9, x9, x11
    add     x10, x10, #1
    b       1b
2:  movz    x10, #65535
    movk    x10, #32767, lsl #16
    cmp     x9, x10
    b.hi    8f
    mov     x1, x9
    mov     w0, #0
    b       9f
8:  mov     w0, #X509_E_DER
9:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// x509_parse_time: x0=ptr x1=len w2=tag(0x17 UTC/0x18 Gen) ->
//   x0=epoch seg, w1=0 ok / -2 erro
// So forma Z com segundos (RFC 5280); datas reais validadas.
// ------------------------------------------------------------
.macro X509_D2 dst, off
    ldrb    w9, [x19, #\off]
    ldrb    w10, [x19, #(\off + 1)]
    sub     w9, w9, #0x30
    sub     w10, w10, #0x30
    cmp     w9, #9
    b.hi    .Lpt_err
    cmp     w10, #9
    b.hi    .Lpt_err
    mov     w11, #10
    madd    \dst, w9, w11, w10
.endm
x509_parse_time:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0             // ptr
    mov     w20, w2             // tag
    cmp     w20, #0x17
    b.eq    .Lpt_utc
    cmp     w20, #0x18
    b.ne    .Lpt_err
    cmp     x1, #15             // YYYYMMDDHHMMSSZ
    b.ne    .Lpt_err
    X509_D2 w21, 0
    X509_D2 w9, 2
    mov     w10, #100
    madd    w21, w21, w10, w9   // ano
    mov     x22, #4             // offset do mes
    b       .Lpt_rest
.Lpt_utc:
    cmp     x1, #13             // YYMMDDHHMMSSZ
    b.ne    .Lpt_err
    X509_D2 w21, 0
    cmp     w21, #50
    b.lo    1f
    add     w21, w21, #1900
    b       2f
1:  add     w21, w21, #2000
2:  mov     x22, #2
.Lpt_rest:
    // w21=ano; campos a partir de x22: MM DD HH MM SS Z
    add     x19, x19, x22
    X509_D2 w22, 0              // mes
    X509_D2 w23, 2              // dia
    X509_D2 w24, 4              // hora
    str     w24, [sp, #56]
    X509_D2 w24, 6              // minuto
    str     w24, [sp, #60]
    X509_D2 w24, 8              // segundo
    ldrb    w9, [x19, #10]
    cmp     w9, #0x5a           // 'Z'
    b.ne    .Lpt_err
    cmp     w21, #1950
    b.lo    .Lpt_err
    cmp     w22, #1
    b.lo    .Lpt_err
    cmp     w22, #12
    b.hi    .Lpt_err
    cmp     w23, #1
    b.lo    .Lpt_err
    cmp     w24, #59
    b.hi    .Lpt_err            // sem segundo bissexto
    ldr     w9, [sp, #56]
    cmp     w9, #23
    b.hi    .Lpt_err
    ldr     w9, [sp, #60]
    cmp     w9, #59
    b.hi    .Lpt_err
    // dias do mes (w9), com bissexto em fevereiro
    adrp    x9, x509_days_in_month
    add     x9, x9, :lo12:x509_days_in_month
    sub     w10, w22, #1
    ldrb    w9, [x9, x10]
    cmp     w22, #2
    b.ne    .Lpt_day_ok
    // bissexto: ano%4==0 e (ano%100!=0 ou ano%400==0)
    and     w10, w21, #3
    cbnz    w10, .Lpt_day_ok
    mov     w10, #100
    udiv    w11, w21, w10
    msub    w11, w11, w10, w21
    cbnz    w11, .Lpt_leap
    mov     w10, #400
    udiv    w11, w21, w10
    msub    w11, w11, w10, w21
    cbnz    w11, .Lpt_day_ok
.Lpt_leap:
    mov     w9, #29
.Lpt_day_ok:
    cmp     w23, w9
    b.hi    .Lpt_err
    // days_from_civil (Hinnant), anos positivos
    mov     x9, x21             // y
    cmp     w22, #2
    b.hi    1f
    sub     x9, x9, #1
1:  cmp     w22, #2
    b.hi    2f
    add     x10, x22, #9        // mp = mes+9
    b       3f
2:  sub     x10, x22, #3        // mp = mes-3
3:  mov     x11, #153
    mul     x10, x10, x11
    add     x10, x10, #2
    mov     x11, #5
    udiv    x10, x10, x11
    add     x10, x10, x23
    sub     x10, x10, #1         // doy
    mov     x11, #365
    mul     x12, x9, x11
    mov     x11, #4
    udiv    x13, x9, x11
    add     x12, x12, x13
    mov     x11, #100
    udiv    x13, x9, x11
    sub     x12, x12, x13
    mov     x11, #400
    udiv    x13, x9, x11
    add     x12, x12, x13
    add     x12, x12, x10
    movz    x11, #64108
    movk    x11, #10, lsl #16
    sub     x12, x12, x11       // dias desde 1970-01-01
    movz    x11, #20864
    movk    x11, #1, lsl #16
    mul     x0, x12, x11
    ldr     w9, [sp, #56]
    mov     x11, #3600
    madd    x0, x9, x11, x0
    ldr     w9, [sp, #60]
    mov     x11, #60
    madd    x0, x9, x11, x0
    add     x0, x0, x24         // segundos
    mov     w1, #0
    b       .Lpt_out
.Lpt_err:
    mov     x0, #0
    mov     w1, #X509_E_DER
.Lpt_out:
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldr     x30, [sp, #48]
    ldp     x19, x20, [sp], #64
    ret

// x509_hash_oid: x0=conteudo OID x1=len -> w0=256/384/512/1/0
x509_hash_oid:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    adrp    x2, x509_oid_sha256
    add     x2, x2, :lo12:x509_oid_sha256
    mov     x3, #9
    bl      x509_bytes_eq
    cbnz    w0, .Lho_256
    mov     x0, x19
    mov     x1, x20
    adrp    x2, x509_oid_sha384
    add     x2, x2, :lo12:x509_oid_sha384
    mov     x3, #9
    bl      x509_bytes_eq
    cbnz    w0, .Lho_384
    mov     x0, x19
    mov     x1, x20
    adrp    x2, x509_oid_sha512
    add     x2, x2, :lo12:x509_oid_sha512
    mov     x3, #9
    bl      x509_bytes_eq
    cbnz    w0, .Lho_512
    mov     x0, x19
    mov     x1, x20
    adrp    x2, x509_oid_sha1
    add     x2, x2, :lo12:x509_oid_sha1
    mov     x3, #5
    bl      x509_bytes_eq
    cbnz    w0, .Lho_1
    mov     w0, #0
    b       .Lho_out
.Lho_256:
    mov     w0, #256
    b       .Lho_out
.Lho_384:
    mov     w0, #384
    b       .Lho_out
.Lho_512:
    mov     w0, #512
    b       .Lho_out
.Lho_1:
    mov     w0, #1
.Lho_out:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.macro X509_OID_CMP label, len, target
    mov     x0, x22
    mov     x1, x23
    adrp    x2, \label
    add     x2, x2, :lo12:\label
    mov     x3, #\len
    bl      x509_bytes_eq
    cbnz    w0, \target
.endm

// ------------------------------------------------------------
// x509_parse_sigalg: x0=conteudo SEQ AlgorithmIdentifier
//   x1=len x2=CI -> w0=0/-2. Preenche CI_SIG_KIND/HASH/SALT.
//   Algoritmo desconhecido ou fraco: kind=0 (o -10 sai ao usar,
//   para a auto-assinatura fraca de uma raiz nao envenenar a
//   procura na loja). Parametros malformados de algoritmo
//   conhecido: -2.
// ------------------------------------------------------------
x509_parse_sigalg:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // slots: 56 hash,60 mgf,64 salt,68 vistos,72 params ptr,
    //        80 params len,88 params tag
    mov     x19, x0
    add     x20, x0, x1
    mov     x21, x2
    str     wzr, [x21, #CI_SIG_KIND]
    str     wzr, [x21, #CI_HASH_ALG]
    str     wzr, [x21, #CI_PSS_SALT]
    str     xzr, [sp, #72]
    str     xzr, [sp, #80]
    str     wzr, [sp, #88]
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x06
    b.ne    .Lsa_der
    mov     x22, x2             // OID
    mov     x23, x3
    mov     x19, x4
    cmp     x19, x20
    b.eq    .Lsa_dispatch
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read       // parametros (um TLV)
    cbnz    w0, .Lsa_out
    str     x2, [sp, #72]
    str     x3, [sp, #80]
    str     w1, [sp, #88]
    cmp     x4, x20
    b.ne    .Lsa_der            // lixo apos parametros
.Lsa_dispatch:
    X509_OID_CMP x509_oid_rsa_sha256, 9, .Lsa_rsa256
    X509_OID_CMP x509_oid_rsa_sha384, 9, .Lsa_rsa384
    X509_OID_CMP x509_oid_rsa_sha512, 9, .Lsa_rsa512
    X509_OID_CMP x509_oid_ec_sha256, 8, .Lsa_ec256
    X509_OID_CMP x509_oid_ec_sha384, 8, .Lsa_ec384
    X509_OID_CMP x509_oid_ec_sha512, 8, .Lsa_ec512
    X509_OID_CMP x509_oid_ed25519, 3, .Lsa_ed
    X509_OID_CMP x509_oid_rsa_pss, 9, .Lsa_pss
    // desconhecido/fraco (SHA-1, MD5, ...): kind fica 0
    mov     w0, #0
    b       .Lsa_out
.Lsa_rsa256:
    mov     w9, #256
    b       .Lsa_rsa
.Lsa_rsa384:
    mov     w9, #384
    b       .Lsa_rsa
.Lsa_rsa512:
    mov     w9, #512
.Lsa_rsa:
    str     w9, [sp, #56]
    bl      .Lsa_params_null
    cbnz    w0, .Lsa_out
    mov     w9, #1
    str     w9, [x21, #CI_SIG_KIND]
    ldr     w9, [sp, #56]
    str     w9, [x21, #CI_HASH_ALG]
    mov     w0, #0
    b       .Lsa_out
.Lsa_ec256:
    mov     w9, #256
    b       .Lsa_ec
.Lsa_ec384:
    mov     w9, #384
    b       .Lsa_ec
.Lsa_ec512:
    mov     w9, #512
.Lsa_ec:
    str     w9, [sp, #56]
    bl      .Lsa_params_null
    cbnz    w0, .Lsa_out
    mov     w9, #3
    str     w9, [x21, #CI_SIG_KIND]
    ldr     w9, [sp, #56]
    str     w9, [x21, #CI_HASH_ALG]
    mov     w0, #0
    b       .Lsa_out
.Lsa_ed:
    bl      .Lsa_params_null
    cbnz    w0, .Lsa_out
    mov     w9, #4
    str     w9, [x21, #CI_SIG_KIND]
    mov     w0, #0
    b       .Lsa_out
// parametros ausentes ou NULL; usa slots, preserva x19-x24
.Lsa_params_null:
    ldr     w9, [sp, #88]
    cbz     w9, 1f
    cmp     w9, #0x05
    b.ne    2f
    ldr     x9, [sp, #80]
    cbnz    x9, 2f
1:  mov     w0, #0
    ret
2:  mov     w0, #X509_E_DER
    ret
.Lsa_pss:
    // defaults RFC 8017: hash SHA-1, mgf1-SHA-1, salt 20
    mov     w9, #1
    str     w9, [sp, #56]
    str     w9, [sp, #60]
    mov     w9, #20
    str     w9, [sp, #64]
    str     wzr, [sp, #68]
    ldr     w9, [sp, #88]
    cbz     w9, .Lsa_pss_done   // sem parametros = SHA-1: kind 0
    cmp     w9, #0x30
    b.ne    .Lsa_der
    ldr     x19, [sp, #72]      // pos nos parametros
    ldr     x9, [sp, #80]
    add     x20, x19, x9        // fim
.Lsa_pss_loop:
    cmp     x19, x20
    b.eq    .Lsa_pss_done
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    mov     x19, x4
    // tag A0..A3, ordem crescente, sem duplicar
    cmp     x1, #0xa0
    b.lo    .Lsa_der
    cmp     x1, #0xa3
    b.hi    .Lsa_der
    sub     w9, w1, #0xa0       // indice 0..3
    mov     w10, #1
    lsl     w10, w10, w9
    ldr     w11, [sp, #68]
    tst     w11, w10
    b.ne    .Lsa_der
    orr     w11, w11, w10
    str     w11, [sp, #68]
    mov     x22, x2             // conteudo do explicito
    mov     x23, x3
    cmp     w9, #0
    b.eq    .Lsa_pss_hash
    cmp     w9, #1
    b.eq    .Lsa_pss_mgf
    cmp     w9, #2
    b.eq    .Lsa_pss_salt
    // [3] trailerField INTEGER == 1
    mov     x0, x22
    add     x1, x22, x23
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x02
    b.ne    .Lsa_der
    add     x9, x22, x23
    cmp     x4, x9
    b.ne    .Lsa_der
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_small
    cbnz    w0, .Lsa_out
    cmp     x1, #1
    b.ne    .Lsa_pss_unsup
    b       .Lsa_pss_loop
.Lsa_pss_salt:
    mov     x0, x22
    add     x1, x22, x23
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x02
    b.ne    .Lsa_der
    add     x9, x22, x23
    cmp     x4, x9
    b.ne    .Lsa_der
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_small
    cbnz    w0, .Lsa_out
    str     w1, [sp, #64]
    b       .Lsa_pss_loop
.Lsa_pss_hash:
    // SEQ { OID hash, params? }
    mov     x0, x22
    add     x1, x22, x23
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x30
    b.ne    .Lsa_der
    add     x9, x22, x23
    cmp     x4, x9
    b.ne    .Lsa_der
    mov     x0, x2
    add     x1, x2, x3
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x06
    b.ne    .Lsa_der
    mov     x0, x2
    mov     x1, x3
    bl      x509_hash_oid
    str     w0, [sp, #56]
    b       .Lsa_pss_loop
.Lsa_pss_mgf:
    // SEQ { OID mgf1, SEQ { OID hash, params? } }
    mov     x0, x22
    add     x1, x22, x23
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x30
    b.ne    .Lsa_der
    add     x9, x22, x23
    cmp     x4, x9
    b.ne    .Lsa_der
    mov     x22, x2             // conteudo mgf
    mov     x23, x3
    mov     x0, x22
    add     x1, x22, x23
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x06
    b.ne    .Lsa_der
    mov     x24, x4             // pos apos OID mgf
    // OID tem de ser mgf1
    mov     x9, x2
    mov     x10, x3
    mov     x0, x9
    mov     x1, x10
    adrp    x2, x509_oid_mgf1
    add     x2, x2, :lo12:x509_oid_mgf1
    mov     x3, #9
    bl      x509_bytes_eq
    cbz     w0, .Lsa_pss_unsup
    mov     x0, x24
    add     x1, x22, x23
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x30
    b.ne    .Lsa_der
    add     x9, x22, x23
    cmp     x4, x9
    b.ne    .Lsa_der
    mov     x0, x2
    add     x1, x2, x3
    bl      x509_der_read
    cbnz    w0, .Lsa_out
    cmp     x1, #0x06
    b.ne    .Lsa_der
    mov     x0, x2
    mov     x1, x3
    bl      x509_hash_oid
    str     w0, [sp, #60]
    b       .Lsa_pss_loop
.Lsa_pss_done:
    ldr     w9, [sp, #56]       // hash
    ldr     w10, [sp, #60]      // mgf hash
    cmp     w9, w10
    b.ne    .Lsa_pss_unsup
    cmp     w9, #256
    b.eq    1f
    cmp     w9, #384
    b.eq    1f
    cmp     w9, #512
    b.ne    .Lsa_pss_unsup
1:  ldr     w10, [sp, #64]      // salt
    cmp     w10, #512
    b.hi    .Lsa_pss_unsup
    mov     w11, #2
    str     w11, [x21, #CI_SIG_KIND]
    str     w9, [x21, #CI_HASH_ALG]
    str     w10, [x21, #CI_PSS_SALT]
    mov     w0, #0
    b       .Lsa_out
.Lsa_pss_unsup:
    mov     w0, #0              // kind fica 0 -> -10 ao usar
    b       .Lsa_out
.Lsa_der:
    mov     w0, #X509_E_DER
.Lsa_out:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// x509_parse_spki: x0=conteudo SEQ SPKI x1=len x2=CI -> w0=0/-2
// Tipo desconhecido/curva nao suportada/ponto comprimido:
// CI_SPKI_TYPE=0 (o -10 sai ao usar a chave).
// ------------------------------------------------------------
x509_parse_spki:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // slots: 56 key ptr, 64 key len, 72 params ptr, 80 params len,
    //        88 params tag
    mov     x19, x0
    add     x20, x0, x1
    mov     x21, x2
    str     wzr, [x21, #CI_SPKI_TYPE]
    str     xzr, [sp, #72]
    str     xzr, [sp, #80]
    str     wzr, [sp, #88]
    // AlgorithmIdentifier SEQ
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lsp_out
    cmp     x1, #0x30
    b.ne    .Lsp_der
    mov     x19, x4             // pos apos alg
    mov     x22, x2             // conteudo alg (cursor temp)
    mov     x23, x3
    mov     x0, x22
    add     x1, x22, x23
    bl      x509_der_read
    cbnz    w0, .Lsp_out
    cmp     x1, #0x06
    b.ne    .Lsp_der
    // guardar OID em x22/x23 via pilha temporaria? x22/x23 livres:
    mov     x24, x4             // pos apos OID dentro do alg
    mov     x22, x2
    mov     x23, x3
    add     x9, x19, #0         // fim do alg = x19 (pos exterior)
    cmp     x24, x19
    b.eq    .Lsp_bitstring
    mov     x0, x24
    mov     x1, x19
    bl      x509_der_read       // parametros
    cbnz    w0, .Lsp_out
    str     x2, [sp, #72]
    str     x3, [sp, #80]
    str     w1, [sp, #88]
    cmp     x4, x19
    b.ne    .Lsp_der
.Lsp_bitstring:
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lsp_out
    cmp     x1, #0x03
    b.ne    .Lsp_der
    cmp     x4, x20
    b.ne    .Lsp_der            // lixo apos SPKI
    cbz     x3, .Lsp_der
    ldrb    w9, [x2]
    cbnz    w9, .Lsp_der        // unused-bits tem de ser 0
    add     x9, x2, #1
    str     x9, [sp, #56]
    sub     x9, x3, #1
    str     x9, [sp, #64]
    // dispatch por OID do algoritmo (x22/x23)
    X509_OID_CMP x509_oid_rsa, 9, .Lsp_rsa
    X509_OID_CMP x509_oid_ec, 7, .Lsp_ec
    X509_OID_CMP x509_oid_ed25519, 3, .Lsp_ed
    mov     w0, #0              // tipo 0
    b       .Lsp_out
.Lsp_params_null:
    ldr     w9, [sp, #88]
    cbz     w9, 1f
    cmp     w9, #0x05
    b.ne    2f
    ldr     x9, [sp, #80]
    cbnz    x9, 2f
1:  mov     w0, #0
    ret
2:  mov     w0, #X509_E_DER
    ret
.Lsp_ed:
    bl      .Lsp_params_null
    cbnz    w0, .Lsp_out
    ldr     x9, [sp, #64]
    cmp     x9, #32
    b.ne    .Lsp_der
    mov     w9, #4
    str     w9, [x21, #CI_SPKI_TYPE]
    ldr     x9, [sp, #56]
    str     x9, [x21, #CI_KEY]
    mov     x9, #32
    str     x9, [x21, #CI_KEY_LEN]
    mov     w0, #0
    b       .Lsp_out
.Lsp_ec:
    ldr     w9, [sp, #88]
    cmp     w9, #0x06
    b.ne    .Lsp_unsup          // sem curva explicita
    ldr     x22, [sp, #72]      // OID da curva
    ldr     x23, [sp, #80]
    X509_OID_CMP x509_oid_p256, 8, .Lsp_p256
    X509_OID_CMP x509_oid_p384, 5, .Lsp_p384
    b       .Lsp_unsup           // P-521 e outras
.Lsp_p256:
    mov     w24, #2
    mov     x9, #65
    b       .Lsp_point
.Lsp_p384:
    mov     w24, #3
    mov     x9, #97
.Lsp_point:
    ldr     x10, [sp, #64]
    cmp     x10, x9
    b.ne    .Lsp_unsup          // comprimido ou truncado
    ldr     x10, [sp, #56]
    ldrb    w11, [x10]
    cmp     w11, #0x04
    b.ne    .Lsp_unsup
    str     w24, [x21, #CI_SPKI_TYPE]
    str     x10, [x21, #CI_KEY]
    str     x9, [x21, #CI_KEY_LEN]
    mov     w0, #0
    b       .Lsp_out
.Lsp_rsa:
    bl      .Lsp_params_null
    cbnz    w0, .Lsp_out
    ldr     x19, [sp, #56]      // SEQ RSAPublicKey
    ldr     x9, [sp, #64]
    add     x20, x19, x9
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lsp_out
    cmp     x1, #0x30
    b.ne    .Lsp_der
    cmp     x4, x20
    b.ne    .Lsp_der
    mov     x19, x2             // conteudo
    add     x20, x2, x3
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read       // modulo INTEGER
    cbnz    w0, .Lsp_out
    cmp     x1, #0x02
    b.ne    .Lsp_der
    mov     x24, x4
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_strip
    cbnz    w0, .Lsp_out
    str     x1, [x21, #CI_KEY]
    str     x2, [x21, #CI_KEY_LEN]
    mov     x0, x24
    mov     x1, x20
    bl      x509_der_read       // expoente INTEGER
    cbnz    w0, .Lsp_out
    cmp     x1, #0x02
    b.ne    .Lsp_der
    cmp     x4, x20
    b.ne    .Lsp_der
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_strip
    cbnz    w0, .Lsp_out
    str     x1, [x21, #CI_EXP]
    str     x2, [x21, #CI_EXP_LEN]
    mov     w9, #1
    str     w9, [x21, #CI_SPKI_TYPE]
    mov     w0, #0
    b       .Lsp_out
.Lsp_unsup:
    mov     w0, #0
    b       .Lsp_out
.Lsp_der:
    mov     w0, #X509_E_DER
.Lsp_out:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// Parsers de valor de extensao: x0=ptr x1=len x2=CI -> w0=0/-2
// (o conteudo da OCTET STRING, ou seja o DER do valor)
// ------------------------------------------------------------
x509_ext_bc:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    add     x20, x0, x1
    mov     x21, x2
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lbc_out
    cmp     x1, #0x30
    b.ne    .Lbc_der
    cmp     x4, x20
    b.ne    .Lbc_der
    mov     x19, x2
    add     x20, x2, x3
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_BC
    str     w9, [x21, #CI_FLAGS]
    cmp     x19, x20
    b.eq    .Lbc_ok             // SEQ vazia: CA:FALSE
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lbc_out
    cmp     x1, #0x01           // BOOLEAN cA
    b.ne    .Lbc_pathlen
    cmp     x3, #1
    b.ne    .Lbc_der
    ldrb    w9, [x2]
    cbz     w9, 1f
    cmp     w9, #0xff
    b.ne    .Lbc_der            // DER: TRUE e 0xff
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_CA
    str     w9, [x21, #CI_FLAGS]
1:  mov     x19, x4
    cmp     x19, x20
    b.eq    .Lbc_ok
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lbc_out
.Lbc_pathlen:
    cmp     x1, #0x02
    b.ne    .Lbc_der
    cmp     x4, x20
    b.ne    .Lbc_der
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_small
    cbnz    w0, .Lbc_out
    cmp     x1, #1000
    b.ls    1f
    mov     x1, #1000
1:  str     w1, [x21, #CI_PATHLEN]
.Lbc_ok:
    mov     w0, #0
    b       .Lbc_out
.Lbc_der:
    mov     w0, #X509_E_DER
.Lbc_out:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

x509_ext_ku:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x20, x0
    add     x19, x0, x1         // fim
    mov     x21, x2
    mov     x0, x20
    mov     x1, x19
    bl      x509_der_read
    cbnz    w0, .Lku_out
    cmp     x1, #0x03
    b.ne    .Lku_der
    cmp     x4, x19
    b.ne    .Lku_der
    cmp     x3, #2
    b.lo    .Lku_der            // unused + pelo menos 1 byte
    ldrb    w9, [x2]            // unused-bits
    cmp     w9, #7
    b.hi    .Lku_der
    sub     x10, x3, #1
    add     x11, x2, x10        // ultimo byte de dados
    ldrb    w11, [x11]
    cbz     w9, 1f
    mov     w12, #1
    lsl     w12, w12, w9
    sub     w12, w12, #1
    tst     w11, w12
    b.ne    .Lku_der            // bits de enchimento a 1
1:  ldrb    w9, [x2, #1]
    cmp     x3, #3
    b.lo    2f
    ldrb    w10, [x2, #2]
    orr     w9, w9, w10, lsl #8
2:  str     w9, [x21, #CI_KU]
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_KU
    str     w9, [x21, #CI_FLAGS]
    mov     w0, #0
    b       .Lku_out
.Lku_der:
    mov     w0, #X509_E_DER
.Lku_out:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

x509_ext_eku:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    add     x20, x0, x1
    mov     x21, x2
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Leku_out
    cmp     x1, #0x30
    b.ne    .Leku_der
    cmp     x4, x20
    b.ne    .Leku_der
    mov     x19, x2
    add     x20, x2, x3
    cmp     x19, x20
    b.eq    .Leku_der           // EKU vazio
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_EKU
    str     w9, [x21, #CI_FLAGS]
.Leku_loop:
    cmp     x19, x20
    b.eq    .Leku_ok
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Leku_out
    cmp     x1, #0x06
    b.ne    .Leku_der
    mov     x19, x4
    mov     x22, x2
    mov     x23, x3
    X509_OID_CMP x509_oid_eku_server, 8, .Leku_srv
    X509_OID_CMP x509_oid_eku_any, 4, .Leku_any
    b       .Leku_loop
.Leku_srv:
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_EKU_SRV
    str     w9, [x21, #CI_FLAGS]
    b       .Leku_loop
.Leku_any:
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_EKU_ANY
    str     w9, [x21, #CI_FLAGS]
    b       .Leku_loop
.Leku_ok:
    mov     w0, #0
    b       .Leku_out
.Leku_der:
    mov     w0, #X509_E_DER
.Leku_out:
    ldp     x21, x22, [sp, #16]
    ldp     x23, x30, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

x509_ext_san:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    add     x20, x0, x1
    mov     x21, x2
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lsan_out
    cmp     x1, #0x30
    b.ne    .Lsan_der
    cmp     x4, x20
    b.ne    .Lsan_der
    mov     x19, x2
    add     x20, x2, x3
    cmp     x19, x20
    b.eq    .Lsan_der           // SAN vazio
    str     x19, [x21, #CI_SAN]
    str     x3, [x21, #CI_SAN_LEN]
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_SAN
    str     w9, [x21, #CI_FLAGS]
.Lsan_loop:
    cmp     x19, x20
    b.eq    .Lsan_ok
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lsan_out
    mov     x19, x4
    // GeneralName: context-specific [0]..[8], primitivo ou construido
    and     w9, w1, #0xc0
    cmp     w9, #0x80
    b.ne    .Lsan_der
    and     w9, w1, #0x1f
    cmp     w9, #8
    b.hi    .Lsan_der
    cmp     x1, #0x82           // dNSName IA5String
    b.eq    .Lsan_dns
    cmp     x1, #0x87           // iPAddress
    b.ne    .Lsan_loop
    cmp     x3, #4
    b.eq    .Lsan_loop
    cmp     x3, #16
    b.ne    .Lsan_der
    b       .Lsan_loop
.Lsan_dns:
    cbz     x3, .Lsan_der
    cmp     x3, #253
    b.hi    .Lsan_der
    mov     x9, #0
1:  cmp     x9, x3
    b.hs    .Lsan_loop
    ldrb    w10, [x2, x9]
    cmp     w10, #0x21
    b.lo    .Lsan_der
    cmp     w10, #0x7e
    b.hi    .Lsan_der
    add     x9, x9, #1
    b       1b
.Lsan_ok:
    mov     w0, #0
    b       .Lsan_out
.Lsan_der:
    mov     w0, #X509_E_DER
.Lsan_out:
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// x509_parse_extensions: x0=conteudo SEQ Extensions x1=len
//   x2=CI -> w0=0/-2/-12. Duplicados recusados; critica
//   desconhecida e restricoes que nao impomos marcam CIF_BAD_EXT
//   (o -10 sai na validacao, para a raiz nao envenenar a procura
//   antes de sabermos se e ela a ancora).
// ------------------------------------------------------------
x509_parse_extensions:
    sub     sp, sp, #576
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // tabela de OIDs vistos em [sp+96 .. sp+96+24*16)
    // slots: 480 pos interior, 488 fim interior, 496 critico(w)
    mov     x19, x0
    add     x20, x0, x1
    mov     x21, x2
    mov     x22, #0             // n. extensoes
.Lext_loop:
    cmp     x19, x20
    b.eq    .Lext_ok
    cmp     x22, #24
    b.hs    .Lext_limit
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lext_out
    cmp     x1, #0x30
    b.ne    .Lext_der
    mov     x19, x4
    str     x2, [sp, #480]
    add     x9, x2, x3
    str     x9, [sp, #488]
    // OID
    ldr     x0, [sp, #480]
    ldr     x1, [sp, #488]
    bl      x509_der_read
    cbnz    w0, .Lext_out
    cmp     x1, #0x06
    b.ne    .Lext_der
    mov     x23, x2             // OID ptr
    mov     x24, x3             // OID len
    str     x4, [sp, #480]
    // duplicado?
    mov     x9, #0
1:  cmp     x9, x22
    b.hs    2f
    add     x10, sp, #96
    add     x10, x10, x9, lsl #4
    ldp     x0, x1, [x10]
    mov     x2, x23
    mov     x3, x24
    str     x9, [sp, #504]
    bl      x509_bytes_eq
    ldr     x9, [sp, #504]
    cbnz    w0, .Lext_der       // extensao duplicada
    add     x9, x9, #1
    b       1b
2:  add     x10, sp, #96
    add     x10, x10, x22, lsl #4
    stp     x23, x24, [x10]
    add     x22, x22, #1
    str     wzr, [sp, #496]
    // BOOLEAN critical opcional
    ldr     x0, [sp, #480]
    ldr     x1, [sp, #488]
    bl      x509_der_read
    cbnz    w0, .Lext_out
    cmp     x1, #0x01
    b.ne    .Lext_value
    cmp     x3, #1
    b.ne    .Lext_der
    ldrb    w9, [x2]
    cbz     w9, 1f
    cmp     w9, #0xff
    b.ne    .Lext_der
    mov     w9, #1
    str     w9, [sp, #496]
1:  str     x4, [sp, #480]
    ldr     x0, [sp, #480]
    ldr     x1, [sp, #488]
    bl      x509_der_read
    cbnz    w0, .Lext_out
.Lext_value:
    cmp     x1, #0x04           // OCTET STRING
    b.ne    .Lext_der
    ldr     x9, [sp, #488]
    cmp     x4, x9
    b.ne    .Lext_der
    mov     x25, x2             // valor
    mov     x26, x3
    // dispatch (x22 e o contador: usar copia do OID em x23/x24
    // mas a macro usa x22/x23... guardar contador)
    str     x22, [sp, #504]
    mov     x22, x23
    mov     x23, x24
    X509_OID_CMP x509_oid_ext_bc, 3, .Lext_bc
    X509_OID_CMP x509_oid_ext_ku, 3, .Lext_ku
    X509_OID_CMP x509_oid_ext_san, 3, .Lext_san
    X509_OID_CMP x509_oid_ext_eku, 3, .Lext_eku
    X509_OID_CMP x509_oid_ext_nc, 3, .Lext_bad
    X509_OID_CMP x509_oid_ext_polmap, 3, .Lext_bad
    X509_OID_CMP x509_oid_ext_polcon, 3, .Lext_bad
    X509_OID_CMP x509_oid_ext_inhibit, 3, .Lext_bad
    X509_OID_CMP x509_oid_ext_ski, 3, .Lext_ignore
    X509_OID_CMP x509_oid_ext_aki, 3, .Lext_ignore
    X509_OID_CMP x509_oid_ext_crldp, 3, .Lext_ignore
    X509_OID_CMP x509_oid_ext_aia, 8, .Lext_ignore
    X509_OID_CMP x509_oid_ext_policies, 3, .Lext_ignore
    // desconhecida: so critica e problema
    ldr     w9, [sp, #496]
    cbz     w9, .Lext_next
    b       .Lext_badflag
.Lext_bc:
    mov     x0, x25
    mov     x1, x26
    mov     x2, x21
    bl      x509_ext_bc
    b       .Lext_check
.Lext_ku:
    mov     x0, x25
    mov     x1, x26
    mov     x2, x21
    bl      x509_ext_ku
    b       .Lext_check
.Lext_san:
    mov     x0, x25
    mov     x1, x26
    mov     x2, x21
    bl      x509_ext_san
    b       .Lext_check
.Lext_eku:
    mov     x0, x25
    mov     x1, x26
    mov     x2, x21
    bl      x509_ext_eku
.Lext_check:
    cbnz    w0, .Lext_out
    b       .Lext_next
.Lext_ignore:
    ldr     w9, [sp, #496]
    cbz     w9, .Lext_next
    b       .Lext_badflag
.Lext_bad:
    // restricao presente: critica ou nao, nao a sabemos impor
.Lext_badflag:
    ldr     w9, [x21, #CI_FLAGS]
    orr     w9, w9, #CIF_BAD_EXT
    str     w9, [x21, #CI_FLAGS]
.Lext_next:
    ldr     x22, [sp, #504]
    b       .Lext_loop
.Lext_ok:
    mov     w0, #0
    b       .Lext_out
.Lext_limit:
    mov     w0, #X509_E_LIMIT
    b       .Lext_out
.Lext_der:
    mov     w0, #X509_E_DER
.Lext_out:
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldr     x30, [sp, #80]
    ldp     x19, x20, [sp]
    add     sp, sp, #576
    ret

// ------------------------------------------------------------
// x509_parse_cert: x0=DER x1=len x2=CI(192B) -> w0=0/-2/-12
// Estrutura completa; semantica (validade, CA, EKU, assinatura)
// fica para a validacao da cadeia.
// ------------------------------------------------------------
x509_parse_cert:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // slots: 88 sigalg TBS ptr, 96 len, 104 fim TBS
    mov     x19, x0             // DER
    add     x20, x0, x1         // fim
    mov     x21, x2             // CI
    mov     x9, #0
1:  str     xzr, [x21, x9]
    add     x9, x9, #8
    cmp     x9, #CI_SIZE
    b.lo    1b
    mov     w9, #-1
    str     w9, [x21, #CI_PATHLEN]
    str     x19, [x21, #CI_DER]
    str     x1, [x21, #CI_DER_LEN]
    // Certificate SEQ, consumo exacto
    mov     x0, x19
    mov     x1, x20
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    cmp     x4, x20
    b.ne    .Lpc_der
    mov     x22, x2             // cursor no certificado
    add     x23, x2, x3         // fim do conteudo
    // tbsCertificate SEQ
    mov     x0, x22
    mov     x1, x23
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    str     x5, [x21, #CI_TBS]
    sub     x9, x4, x5
    str     x9, [x21, #CI_TBS_LEN]
    mov     x24, x2             // cursor no TBS
    add     x25, x2, x3         // fim TBS
    str     x25, [sp, #104]
    mov     x22, x4             // cursor apos TBS
    // [0] version explicita opcional
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0xa0
    b.ne    .Lpc_serial
    mov     x24, x4
    mov     x0, x2
    add     x1, x2, x3
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x02
    b.ne    .Lpc_der
    add     x9, x24, #0
    // fim do [0] = x24; o INTEGER tem de o preencher
    cmp     x4, x24
    b.ne    .Lpc_der
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_small
    cbnz    w0, .Lpc_out
    cmp     x1, #2
    b.hi    .Lpc_der
    str     w1, [x21, #CI_VERSION]
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
.Lpc_serial:
    cmp     x1, #0x02
    b.ne    .Lpc_der
    mov     x24, x4
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_strip
    cbnz    w0, .Lpc_out
    cmp     x2, #20
    b.hi    .Lpc_der            // serial > 20 octetos
    // signature AlgorithmIdentifier (dentro do TBS)
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    str     x5, [sp, #88]
    sub     x9, x4, x5
    str     x9, [sp, #96]
    mov     x24, x4
    // issuer Name
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    cbz     x3, .Lpc_der        // issuer vazio
    str     x5, [x21, #CI_ISSUER]
    sub     x9, x4, x5
    str     x9, [x21, #CI_ISSUER_LEN]
    mov     x24, x4
    // validity SEQ { notBefore, notAfter }
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    mov     x24, x4
    mov     x26, x2             // cursor validity
    add     x27, x2, x3         // fim validity
    mov     x0, x26
    mov     x1, x27
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    mov     x26, x4
    mov     x0, x2
    mov     w2, w1
    mov     x1, x3
    bl      x509_parse_time
    cbnz    w1, .Lpc_time_err
    str     x0, [x21, #CI_NOT_BEFORE]
    mov     x0, x26
    mov     x1, x27
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x4, x27
    b.ne    .Lpc_der
    mov     x0, x2
    mov     w2, w1
    mov     x1, x3
    bl      x509_parse_time
    cbnz    w1, .Lpc_time_err
    str     x0, [x21, #CI_NOT_AFTER]
    ldr     x9, [x21, #CI_NOT_BEFORE]
    cmp     x9, x0
    b.gt    .Lpc_der            // notBefore > notAfter
    // subject Name
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    cbz     x3, .Lpc_der
    str     x5, [x21, #CI_SUBJECT]
    sub     x9, x4, x5
    str     x9, [x21, #CI_SUBJECT_LEN]
    mov     x24, x4
    // subjectPublicKeyInfo SEQ
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    mov     x24, x4
    mov     x0, x2
    mov     x1, x3
    mov     x2, x21
    bl      x509_parse_spki
    cbnz    w0, .Lpc_out
    // opcionais [1]/[2] unique IDs, [3] extensions; ordem e fim
    mov     w26, #0             // ultimo tag opcional visto
.Lpc_opt_loop:
    cmp     x24, x25
    b.eq    .Lpc_tbs_done
    mov     x0, x24
    mov     x1, x25
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    mov     x24, x4
    cmp     x1, #0x81
    b.eq    .Lpc_uid1
    cmp     x1, #0x82
    b.eq    .Lpc_uid2
    cmp     x1, #0xa3
    b.ne    .Lpc_der
    cmp     w26, #3
    b.hs    .Lpc_der
    mov     w26, #3
    // [3] explicito: dentro, SEQ Extensions a preencher tudo
    mov     x27, x2
    add     x28, x2, x3
    mov     x0, x27
    mov     x1, x28
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    cmp     x4, x28
    b.ne    .Lpc_der
    cbz     x3, .Lpc_der        // extensions vazias
    ldr     w9, [x21, #CI_VERSION]
    cmp     w9, #2
    b.ne    .Lpc_der            // extensoes so em v3
    mov     x0, x2
    mov     x1, x3
    mov     x2, x21
    bl      x509_parse_extensions
    cbnz    w0, .Lpc_out
    b       .Lpc_opt_loop
.Lpc_uid1:
    cmp     w26, #1
    b.hs    .Lpc_der
    mov     w26, #1
    cbz     x3, .Lpc_der
    ldrb    w9, [x2]
    cmp     w9, #7
    b.hi    .Lpc_der
    b       .Lpc_opt_loop
.Lpc_uid2:
    cmp     w26, #2
    b.hs    .Lpc_der
    mov     w26, #2
    cbz     x3, .Lpc_der
    ldrb    w9, [x2]
    cmp     w9, #7
    b.hi    .Lpc_der
    b       .Lpc_opt_loop
.Lpc_tbs_done:
    // signatureAlgorithm exterior == do TBS (byte a byte)
    mov     x0, x22
    mov     x1, x23
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x30
    b.ne    .Lpc_der
    mov     x22, x4
    mov     x26, x2             // conteudo alg exterior
    mov     x27, x3
    ldr     x0, [sp, #88]
    ldr     x1, [sp, #96]
    mov     x2, x5
    sub     x3, x4, x5
    bl      x509_bytes_eq
    cbz     w0, .Lpc_der
    mov     x0, x26
    mov     x1, x27
    mov     x2, x21
    bl      x509_parse_sigalg
    cbnz    w0, .Lpc_out
    // signatureValue BIT STRING
    mov     x0, x22
    mov     x1, x23
    bl      x509_der_read
    cbnz    w0, .Lpc_out
    cmp     x1, #0x03
    b.ne    .Lpc_der
    cmp     x4, x23
    b.ne    .Lpc_der
    cmp     x3, #2
    b.lo    .Lpc_der
    ldrb    w9, [x2]
    cbnz    w9, .Lpc_der        // unused-bits = 0
    add     x9, x2, #1
    str     x9, [x21, #CI_SIG]
    sub     x9, x3, #1
    str     x9, [x21, #CI_SIG_LEN]
    mov     w0, #0
    b       .Lpc_out
.Lpc_time_err:
    mov     w0, w1
    b       .Lpc_out
.Lpc_der:
    mov     w0, #X509_E_DER
.Lpc_out:
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldr     x30, [sp, #80]
    ldp     x19, x20, [sp], #128
    ret

// x509_rsa_key_ok: x0=CI -> w0=0 / -10 (2048..4096 bits,
// expoente impar >=3, <=8 octetos)
x509_rsa_key_ok:
    ldr     x9, [x0, #CI_KEY_LEN]
    cmp     x9, #256
    b.lo    .Lrk_bad
    cmp     x9, #512
    b.hi    .Lrk_bad
    ldr     x10, [x0, #CI_KEY]
    ldrb    w11, [x10]
    cbz     w11, .Lrk_bad
    clz     w11, w11
    mov     w12, #32
    sub     w11, w12, w11       // bits do byte de topo
    sub     x9, x9, #1
    add     x9, x11, x9, lsl #3 // bits totais
    cmp     x9, #2048
    b.lo    .Lrk_bad
    ldr     x9, [x0, #CI_EXP_LEN]
    cbz     x9, .Lrk_bad
    cmp     x9, #8
    b.hi    .Lrk_bad
    ldr     x10, [x0, #CI_EXP]
    sub     x11, x9, #1
    ldrb    w11, [x10, x11]
    tbz     w11, #0, .Lrk_bad   // expoente par
    cmp     x9, #1
    b.ne    1f
    cmp     w11, #3
    b.lo    .Lrk_bad
1:  mov     w0, #0
    ret
.Lrk_bad:
    mov     w0, #X509_E_ALG
    ret

// ------------------------------------------------------------
// x509_verify_sig: x0=CI filho x1=CI emissor x2=scratch192
//   -> w0=0 / -7 assinatura / -10 algoritmo ou chave
// ------------------------------------------------------------
x509_verify_sig:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // slots: 40 digest_len(w), 44 campo EC(w)
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     w9, [x19, #CI_SIG_KIND]
    cbz     w9, .Lvs_alg
    cmp     w9, #4
    b.eq    .Lvs_ed
    // hash do TBS para scratch[0..63]
    ldr     w10, [x19, #CI_HASH_ALG]
    ldr     x0, [x19, #CI_TBS]
    ldr     x1, [x19, #CI_TBS_LEN]
    mov     x2, x21
    cmp     w10, #256
    b.eq    .Lvs_h256
    cmp     w10, #384
    b.eq    .Lvs_h384
    cmp     w10, #512
    b.ne    .Lvs_alg
    bl      crypto_sha512
    mov     w9, #64
    b       .Lvs_hashed
.Lvs_h256:
    bl      fs4_sha256
    mov     w9, #32
    b       .Lvs_hashed
.Lvs_h384:
    bl      tls_sha384
    mov     w9, #48
.Lvs_hashed:
    str     w9, [sp, #40]
    ldr     w9, [x19, #CI_SIG_KIND]
    cmp     w9, #3
    b.eq    .Lvs_ecdsa
    // RSA v1.5 / PSS
    ldr     w9, [x20, #CI_SPKI_TYPE]
    cmp     w9, #1
    b.ne    .Lvs_alg
    mov     x0, x20
    bl      x509_rsa_key_ok
    cbnz    w0, .Lvs_out
    ldr     x9, [x19, #CI_SIG_LEN]
    ldr     x10, [x20, #CI_KEY_LEN]
    cmp     x9, x10
    b.ne    .Lvs_sig
    ldr     x0, [x20, #CI_KEY]
    ldr     x1, [x20, #CI_KEY_LEN]
    ldr     x2, [x20, #CI_EXP]
    ldr     x3, [x20, #CI_EXP_LEN]
    ldr     x4, [x19, #CI_SIG]
    mov     x5, x21             // digest
    ldr     w6, [x19, #CI_HASH_ALG]
    ldr     w9, [x19, #CI_SIG_KIND]
    cmp     w9, #2
    b.eq    1f
    bl      rsa_pkcs1_verify
    b       .Lvs_map
1:  ldr     w7, [x19, #CI_PSS_SALT]
    bl      rsa_pss_verify
    b       .Lvs_map
.Lvs_ecdsa:
    ldr     w9, [x20, #CI_SPKI_TYPE]
    cmp     w9, #2
    b.eq    1f
    cmp     w9, #3
    b.ne    .Lvs_alg
    mov     w10, #48
    b       2f
1:  mov     w10, #32
2:  str     w10, [sp, #44]
    // assinatura DER SEQ { r INTEGER, s INTEGER }
    ldr     x0, [x19, #CI_SIG]
    ldr     x9, [x19, #CI_SIG_LEN]
    add     x1, x0, x9
    mov     x22, x1             // fim assinatura
    bl      x509_der_read
    cbnz    w0, .Lvs_sig
    cmp     x1, #0x30
    b.ne    .Lvs_sig
    cmp     x4, x22
    b.ne    .Lvs_sig
    mov     x22, x2
    add     x9, x2, x3
    str     x9, [sp, #48]       // fim SEQ
    // r -> scratch+64 (48 B, alinhado a direita)
    add     x9, x21, #64
    mov     x10, #96
1:  str     xzr, [x9], #8
    subs    x10, x10, #8
    b.ne    1b
    mov     x0, x22
    ldr     x1, [sp, #48]
    bl      x509_der_read
    cbnz    w0, .Lvs_sig
    cmp     x1, #0x02
    b.ne    .Lvs_sig
    mov     x22, x4
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_strip
    cbnz    w0, .Lvs_sig
    ldr     w9, [sp, #44]
    cmp     x2, x9
    b.hi    .Lvs_sig
    cbz     x2, .Lvs_sig
    cmp     x2, #1
    b.ne    1f
    ldrb    w10, [x1]
    cbz     w10, .Lvs_sig       // r = 0
1:  add     x10, x21, #64
    add     x10, x10, x9
    sub     x10, x10, x2        // destino
    mov     x11, #0
1:  cmp     x11, x2
    b.hs    2f
    ldrb    w12, [x1, x11]
    strb    w12, [x10, x11]
    add     x11, x11, #1
    b       1b
2:  // s -> scratch+112
    mov     x0, x22
    ldr     x1, [sp, #48]
    bl      x509_der_read
    cbnz    w0, .Lvs_sig
    cmp     x1, #0x02
    b.ne    .Lvs_sig
    ldr     x9, [sp, #48]
    cmp     x4, x9
    b.ne    .Lvs_sig
    mov     x0, x2
    mov     x1, x3
    bl      x509_int_strip
    cbnz    w0, .Lvs_sig
    ldr     w9, [sp, #44]
    cmp     x2, x9
    b.hi    .Lvs_sig
    cbz     x2, .Lvs_sig
    cmp     x2, #1
    b.ne    1f
    ldrb    w10, [x1]
    cbz     w10, .Lvs_sig
1:  add     x10, x21, #112
    add     x10, x10, x9
    sub     x10, x10, x2
    mov     x11, #0
1:  cmp     x11, x2
    b.hs    2f
    ldrb    w12, [x1, x11]
    strb    w12, [x10, x11]
    add     x11, x11, #1
    b       1b
2:  ldr     x0, [x20, #CI_KEY]
    mov     x1, x21
    ldr     w2, [sp, #40]
    add     x3, x21, #64
    add     x4, x21, #112
    ldr     w9, [x20, #CI_SPKI_TYPE]
    cmp     w9, #2
    b.eq    1f
    bl      ecdsa_p384_verify
    b       .Lvs_map
1:  bl      ecdsa_p256_verify
    b       .Lvs_map
.Lvs_ed:
    ldr     w9, [x20, #CI_SPKI_TYPE]
    cmp     w9, #4
    b.ne    .Lvs_alg
    ldr     x9, [x19, #CI_SIG_LEN]
    cmp     x9, #64
    b.ne    .Lvs_sig
    ldr     x0, [x20, #CI_KEY]
    ldr     x1, [x19, #CI_TBS]
    ldr     x2, [x19, #CI_TBS_LEN]
    ldr     x3, [x19, #CI_SIG]
    bl      ed25519_verify
.Lvs_map:
    cbz     w0, .Lvs_ok
    mov     w0, #X509_E_SIG
    b       .Lvs_out
.Lvs_ok:
    mov     w0, #0
    b       .Lvs_out
.Lvs_sig:
    mov     w0, #X509_E_SIG
    b       .Lvs_out
.Lvs_alg:
    mov     w0, #X509_E_ALG
.Lvs_out:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Hostname: validacao e correspondencia com o SAN.
// ------------------------------------------------------------
// x509_hostname_validate: x0=ptr x1=len (sem ponto final)
//   -> w0=0/-1. Rotulos LDH 1..63, total 1..253.
x509_hostname_validate:
    cbz     x1, .Lhv_bad
    cmp     x1, #253
    b.hi    .Lhv_bad
    mov     x9, #0              // pos
    mov     x10, #0             // inicio do rotulo
.Lhv_loop:
    cmp     x9, x1
    b.hs    .Lhv_last
    ldrb    w11, [x0, x9]
    cmp     w11, #0x2e          // '.'
    b.eq    .Lhv_dot
    // [A-Za-z0-9-]
    cmp     w11, #0x2d
    b.eq    1f
    cmp     w11, #0x30
    b.lo    .Lhv_bad
    cmp     w11, #0x39
    b.ls    1f
    cmp     w11, #0x41
    b.lo    .Lhv_bad
    cmp     w11, #0x5a
    b.ls    1f
    cmp     w11, #0x61
    b.lo    .Lhv_bad
    cmp     w11, #0x7a
    b.hi    .Lhv_bad
1:  add     x9, x9, #1
    b       .Lhv_loop
.Lhv_dot:
    sub     x12, x9, x10        // len rotulo
    cbz     x12, .Lhv_bad
    cmp     x12, #63
    b.hi    .Lhv_bad
    ldrb    w11, [x0, x10]
    cmp     w11, #0x2d
    b.eq    .Lhv_bad
    sub     x12, x9, #1
    ldrb    w11, [x0, x12]
    cmp     w11, #0x2d
    b.eq    .Lhv_bad
    add     x10, x9, #1
    add     x9, x9, #1
    b       .Lhv_loop
.Lhv_last:
    sub     x12, x9, x10
    cbz     x12, .Lhv_bad
    cmp     x12, #63
    b.hi    .Lhv_bad
    ldrb    w11, [x0, x10]
    cmp     w11, #0x2d
    b.eq    .Lhv_bad
    sub     x12, x9, #1
    ldrb    w11, [x0, x12]
    cmp     w11, #0x2d
    b.eq    .Lhv_bad
    mov     w0, #0
    ret
.Lhv_bad:
    mov     w0, #X509_E_ARG
    ret

// x509_parse_ipv4: x0=ptr x1=len x2=out4 -> w0=1 e IPv4 valido,
//   0 nao e literal IPv4, -1 parece IPv4 mas invalido.
// "Parece": so digitos e pontos, com 3 pontos.
x509_parse_ipv4:
    mov     x9, #0
    mov     w10, #0             // pontos
1:  cmp     x9, x1
    b.hs    2f
    ldrb    w11, [x0, x9]
    cmp     w11, #0x2e
    b.eq    3f
    cmp     w11, #0x30
    b.lo    4f
    cmp     w11, #0x39
    b.hi    4f
    b       5f
3:  add     w10, w10, #1
5:  add     x9, x9, #1
    b       1b
4:  mov     w0, #0
    ret
2:  cmp     w10, #3
    b.ne    4b
    // 4 octetos
    mov     x9, #0              // pos
    mov     x10, #0             // octeto
.Lip_octet:
    mov     w11, #0             // valor
    mov     w12, #0             // digitos
1:  cmp     x9, x1
    b.hs    2f
    ldrb    w13, [x0, x9]
    cmp     w13, #0x2e
    b.eq    2f
    sub     w13, w13, #0x30
    mov     w14, #10
    madd    w11, w11, w14, w13
    add     w12, w12, #1
    cmp     w12, #3
    b.hi    .Lip_bad
    add     x9, x9, #1
    b       1b
2:  cbz     w12, .Lip_bad
    cmp     w11, #255
    b.hi    .Lip_bad
    cmp     w12, #1
    b.eq    3f
    // zero a esquerda recusado ("010" ambiguo)
    sub     x13, x9, x12
    ldrb    w13, [x0, x13]
    cmp     w13, #0x30
    b.eq    .Lip_bad
3:  strb    w11, [x2, x10]
    add     x10, x10, #1
    cmp     x10, #4
    b.eq    .Lip_ok
    add     x9, x9, #1          // saltar '.'
    b       .Lip_octet
.Lip_ok:
    cmp     x9, x1
    b.ne    .Lip_bad
    mov     w0, #1
    ret
.Lip_bad:
    mov     w0, #X509_E_ARG
    ret

// x509_dns_match: x0=host x1=hlen x2=entrada SAN x3=elen
//   -> w0=1 casa / 0 nao. Wildcard so "*.resto" de um rotulo.
x509_dns_match:
    // tirar ponto final da entrada
    cbz     x3, .Ldm_no
    sub     x9, x3, #1
    ldrb    w10, [x2, x9]
    cmp     w10, #0x2e
    b.ne    1f
    mov     x3, x9
    cbz     x3, .Ldm_no
1:  ldrb    w10, [x2]
    cmp     w10, #0x2a          // '*'
    b.ne    .Ldm_exact
    cmp     x3, #4
    b.lo    .Ldm_no             // pelo menos "*.a.b"
    ldrb    w10, [x2, #1]
    cmp     w10, #0x2e
    b.ne    .Ldm_no
    // sufixo (x2+2, x3-2) tem de conter um ponto e nao ter '*'
    mov     x9, #2
    mov     w11, #0             // viu ponto
1:  cmp     x9, x3
    b.hs    2f
    ldrb    w10, [x2, x9]
    cmp     w10, #0x2a
    b.eq    .Ldm_no
    cmp     w10, #0x2e
    b.ne    3f
    mov     w11, #1
3:  add     x9, x9, #1
    b       1b
2:  cbz     w11, .Ldm_no         // "*.com" recusado
    // host: primeiro rotulo + '.' + sufixo
    mov     x9, #0
1:  cmp     x9, x1
    b.hs    .Ldm_no
    ldrb    w10, [x0, x9]
    cmp     w10, #0x2e
    b.eq    2f
    add     x9, x9, #1
    b       1b
2:  cbz     x9, .Ldm_no
    add     x9, x9, #1          // inicio do sufixo do host
    sub     x10, x1, x9         // len sufixo host
    sub     x11, x3, #2         // len sufixo entrada
    cmp     x10, x11
    b.ne    .Ldm_no
    add     x0, x0, x9
    add     x2, x2, #2
    mov     x1, x10
    b       .Ldm_ci_eq
.Ldm_exact:
    // '*' em qualquer posicao invalida a entrada
    mov     x9, #0
1:  cmp     x9, x3
    b.hs    2f
    ldrb    w10, [x2, x9]
    cmp     w10, #0x2a
    b.eq    .Ldm_no
    add     x9, x9, #1
    b       1b
2:  cmp     x1, x3
    b.ne    .Ldm_no
.Ldm_ci_eq:
    mov     x9, #0
1:  cmp     x9, x1
    b.hs    .Ldm_yes
    ldrb    w10, [x0, x9]
    ldrb    w11, [x2, x9]
    cmp     w10, #0x41
    b.lo    2f
    cmp     w10, #0x5a
    b.hi    2f
    add     w10, w10, #32
2:  cmp     w11, #0x41
    b.lo    3f
    cmp     w11, #0x5a
    b.hi    3f
    add     w11, w11, #32
3:  cmp     w10, w11
    b.ne    .Ldm_no
    add     x9, x9, #1
    b       1b
.Ldm_yes:
    mov     w0, #1
    ret
.Ldm_no:
    mov     w0, #0
    ret

// x509_hostname_match: x0=host x1=hlen x2=CI folha
//   -> w0=0 casa / -5 nao casa / -1 IPv4 malformado / -2 DER
x509_hostname_match:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    // IP literal em [sp+48..51], flag em [sp+52]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     w9, [x21, #CI_FLAGS]
    tst     w9, #CIF_SAN
    b.eq    .Lhm_no
    add     x2, sp, #48
    mov     x0, x19
    mov     x1, x20
    bl      x509_parse_ipv4
    cmp     w0, #0
    b.lt    .Lhm_out            // -1
    str     w0, [sp, #52]
    ldr     x22, [x21, #CI_SAN]
    ldr     x9, [x21, #CI_SAN_LEN]
    add     x23, x22, x9        // fim SAN
.Lhm_loop:
    cmp     x22, x23
    b.eq    .Lhm_no
    mov     x0, x22
    mov     x1, x23
    bl      x509_der_read
    cbnz    w0, .Lhm_out
    mov     x22, x4
    ldr     w9, [sp, #52]
    cbnz    w9, .Lhm_ip
    cmp     x1, #0x82
    b.ne    .Lhm_loop
    mov     x9, x2
    mov     x10, x3
    mov     x0, x19
    mov     x1, x20
    mov     x2, x9
    mov     x3, x10
    bl      x509_dns_match
    cbnz    w0, .Lhm_yes
    b       .Lhm_loop
.Lhm_ip:
    cmp     x1, #0x87
    b.ne    .Lhm_loop
    cmp     x3, #4
    b.ne    .Lhm_loop
    mov     x0, x2
    add     x1, sp, #48
    mov     x2, #4
    bl      x509_mem_eq
    cbnz    w0, .Lhm_yes
    b       .Lhm_loop
.Lhm_yes:
    mov     w0, #0
    b       .Lhm_out
.Lhm_no:
    mov     w0, #X509_E_NAME
.Lhm_out:
    ldp     x21, x22, [sp, #16]
    ldp     x23, x30, [sp, #32]
    ldp     x19, x20, [sp], #80
    ret

// x509_next_record: x0=cursor x1=fim ->
//   w0=0/-2/-12, x1=DER, x2=len, x3=proximo
x509_next_record:
    sub     x9, x1, x0
    cmp     x9, #4
    b.lo    .Lnr_der
    ldr     w10, [x0]           // u32 LE (memoria normal)
    cbz     w10, .Lnr_der
    cmp     w10, #X509_MAX_CERT_LEN
    b.hi    .Lnr_limit
    sub     x9, x9, #4
    cmp     x10, x9
    b.hi    .Lnr_der
    add     x1, x0, #4
    mov     x2, x10
    add     x3, x1, x2
    mov     w0, #0
    ret
.Lnr_der:
    mov     w0, #X509_E_DER
    ret
.Lnr_limit:
    mov     w0, #X509_E_LIMIT
    ret

// x509_check_validity: x0=CI x1=epoch -> w0=0/-4/-3
x509_check_validity:
    ldr     x9, [x0, #CI_NOT_BEFORE]
    cmp     x1, x9
    b.lt    1f
    ldr     x9, [x0, #CI_NOT_AFTER]
    cmp     x1, x9
    b.gt    2f
    mov     w0, #0
    ret
1:  mov     w0, #X509_E_NYV
    ret
2:  mov     w0, #X509_E_EXP
    ret

// x509_check_ca: x0=CI x1=epoch w2=pathLen minimo exigido
//   -> w0=0/-10/-8/-11/-4/-3 (intermedio ou raiz)
x509_check_ca:
    ldr     w9, [x0, #CI_FLAGS]
    tst     w9, #CIF_BAD_EXT
    b.ne    .Lcc_alg
    tst     w9, #CIF_BC
    b.eq    .Lcc_bc
    tst     w9, #CIF_CA
    b.eq    .Lcc_bc
    ldr     w10, [x0, #CI_PATHLEN]
    cmp     w10, #0
    b.lt    1f
    cmp     w10, w2
    b.lt    .Lcc_bc
1:  tst     w9, #CIF_KU
    b.eq    2f
    ldr     w10, [x0, #CI_KU]
    tst     w10, #0x04          // keyCertSign
    b.eq    .Lcc_ku
2:  b       x509_check_validity
.Lcc_alg:
    mov     w0, #X509_E_ALG
    ret
.Lcc_bc:
    mov     w0, #X509_E_BC
    ret
.Lcc_ku:
    mov     w0, #X509_E_KU
    ret


// ------------------------------------------------------------
// x509_verify_chain_roots / x509_verify_chain (ver cabecalho)
// ------------------------------------------------------------
x509_verify_chain_roots:
    sub     sp, sp, #1728
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // CIs apresentados [sp+96..1248), raiz [sp+1248..1440),
    // scratch [sp+1440..1632); locais: 1632 anchor_err(w),
    // 1636 sig_seen(w), 1640 alg_seen(w), 1644 root_count(w),
    // 1648 tmp ptr, 1656 tmp len, 1664 buf IPv4
    add     x25, sp, #96
    cbz     x0, .Lvc_arg
    cbz     x2, .Lvc_arg
    cbz     x5, .Lvc_arg
    cbz     x1, .Lvc_arg
    cmp     x1, #X509_MAX_TOTAL
    b.hi    .Lvc_limit
    cbz     x6, .Lvc_arg
    cmp     x6, #X509_MAX_ROOTS_LEN
    b.hi    .Lvc_limit
    cmp     x4, #0
    b.le    .Lvc_arg            // relogio por acertar: recusar
    cbz     x3, .Lvc_arg
    cmp     x3, #254
    b.hi    .Lvc_arg
    mov     x19, x2             // hostname
    mov     x20, x3             // hostname_len
    mov     x21, x4             // epoch
    mov     x22, x5             // raizes
    add     x23, x5, x6         // fim raizes
    mov     x26, x0             // cursor certs
    add     x27, x0, x1         // fim certs
    sub     x9, x20, #1
    ldrb    w10, [x19, x9]
    cmp     w10, #0x2e
    b.ne    1f
    mov     x20, x9             // ponto final opcional
    cbz     x20, .Lvc_arg
1:  mov     x0, x19
    mov     x1, x20
    bl      x509_hostname_validate
    cbnz    w0, .Lvc_out
    add     x2, sp, #1664
    mov     x0, x19
    mov     x1, x20
    bl      x509_parse_ipv4
    cmp     w0, #0
    b.lt    .Lvc_out            // IPv4 malformado: -1
    // ---- analisar certificados apresentados
    mov     x24, #0             // n
.Lvc_parse_loop:
    cmp     x26, x27
    b.eq    .Lvc_parsed
    cmp     x24, #X509_MAX_CERTS
    b.hs    .Lvc_limit
    mov     x0, x26
    mov     x1, x27
    bl      x509_next_record
    cbnz    w0, .Lvc_out
    mov     x26, x3
    str     x1, [sp, #1648]
    str     x2, [sp, #1656]
    mov     x9, #CI_SIZE
    madd    x2, x24, x9, x25
    ldr     x0, [sp, #1648]
    ldr     x1, [sp, #1656]
    bl      x509_parse_cert
    cbnz    w0, .Lvc_out
    add     x24, x24, #1
    b       .Lvc_parse_loop
.Lvc_parsed:
    cbz     x24, .Lvc_arg
    // ---- folha
    ldr     w9, [x25, #CI_FLAGS]
    tst     w9, #CIF_BAD_EXT
    b.ne    .Lvc_alg
    mov     x0, x19
    mov     x1, x20
    mov     x2, x25
    bl      x509_hostname_match
    cbnz    w0, .Lvc_out
    mov     x0, x25
    mov     x1, x21
    bl      x509_check_validity
    cbnz    w0, .Lvc_out
    ldr     w9, [x25, #CI_FLAGS]
    tst     w9, #CIF_EKU
    b.eq    .Lvc_eku
    tst     w9, #(CIF_EKU_SRV | CIF_EKU_ANY)
    b.eq    .Lvc_eku
    tst     w9, #CIF_KU
    b.eq    1f
    ldr     w10, [x25, #CI_KU]
    tst     w10, #0x80          // digitalSignature
    b.eq    .Lvc_ku
1:  ldr     w9, [x25, #CI_SPKI_TYPE]
    cbz     w9, .Lvc_alg
    cmp     w9, #1
    b.ne    .Lvc_inter
    mov     x0, x25
    bl      x509_rsa_key_ok
    cbnz    w0, .Lvc_out
    // ---- intermedios
.Lvc_inter:
    mov     x26, #1             // i
.Lvc_inter_loop:
    cmp     x26, x24
    b.hs    .Lvc_links
    mov     x9, #CI_SIZE
    madd    x28, x26, x9, x25
    mov     x0, x28
    mov     x1, x21
    sub     w2, w26, #1         // pathLen minimo: CA abaixo
    bl      x509_check_ca
    cbnz    w0, .Lvc_out
    ldr     w9, [x28, #CI_FLAGS]
    tst     w9, #CIF_EKU
    b.eq    1f
    tst     w9, #(CIF_EKU_SRV | CIF_EKU_ANY)
    b.eq    .Lvc_eku
1:  add     x26, x26, #1
    b       .Lvc_inter_loop
    // ---- elos apresentados
.Lvc_links:
    mov     x26, #0
.Lvc_link_loop:
    add     x9, x26, #1
    cmp     x9, x24
    b.hs    .Lvc_anchor
    mov     x10, #CI_SIZE
    madd    x28, x26, x10, x25  // filho
    add     x9, x26, #1
    madd    x9, x9, x10, x25    // emissor apresentado
    str     x9, [sp, #1648]
    ldr     x0, [x28, #CI_ISSUER]
    ldr     x1, [x28, #CI_ISSUER_LEN]
    ldr     x2, [x9, #CI_SUBJECT]
    ldr     x3, [x9, #CI_SUBJECT_LEN]
    bl      x509_bytes_eq
    cbz     w0, .Lvc_chain
    mov     x0, x28
    ldr     x1, [sp, #1648]
    add     x2, sp, #1440
    bl      x509_verify_sig
    cbnz    w0, .Lvc_out
    add     x26, x26, #1
    b       .Lvc_link_loop
    // ---- ancora: topo identico a uma raiz?
.Lvc_anchor:
    sub     x9, x24, #1
    mov     x10, #CI_SIZE
    madd    x28, x9, x10, x25   // topo
    mov     x26, x22            // cursor raizes
    str     wzr, [sp, #1644]
.Lvc_scan1:
    cmp     x26, x23
    b.eq    .Lvc_scan2_init
    ldr     w9, [sp, #1644]
    cmp     w9, #X509_MAX_ROOTS
    b.hs    .Lvc_limit
    add     w9, w9, #1
    str     w9, [sp, #1644]
    mov     x0, x26
    mov     x1, x23
    bl      x509_next_record
    cbnz    w0, .Lvc_out
    mov     x26, x3
    str     x1, [sp, #1648]
    str     x2, [sp, #1656]
    ldr     x0, [x28, #CI_DER]
    ldr     x1, [x28, #CI_DER_LEN]
    ldr     x2, [sp, #1648]
    ldr     x3, [sp, #1656]
    bl      x509_bytes_eq
    cbz     w0, .Lvc_scan1
    // topo e a propria raiz: ancora sem auto-assinatura
    ldr     x0, [sp, #1648]
    ldr     x1, [sp, #1656]
    add     x2, sp, #1248
    bl      x509_parse_cert
    cbnz    w0, .Lvc_out
    add     x0, sp, #1248
    mov     x1, x21
    cmp     x24, #2
    b.lo    1f
    sub     w2, w24, #2         // intermedios abaixo da raiz
    b       2f
1:  mov     w2, #0
2:  bl      x509_check_ca
    b       .Lvc_out
    // ---- ancora: raiz emissora do topo
.Lvc_scan2_init:
    mov     x26, x22
    str     wzr, [sp, #1644]
    str     wzr, [sp, #1632]
    str     wzr, [sp, #1636]
    str     wzr, [sp, #1640]
.Lvc_scan2:
    cmp     x26, x23
    b.eq    .Lvc_anchor_done
    ldr     w9, [sp, #1644]
    cmp     w9, #X509_MAX_ROOTS
    b.hs    .Lvc_limit
    add     w9, w9, #1
    str     w9, [sp, #1644]
    mov     x0, x26
    mov     x1, x23
    bl      x509_next_record
    cbnz    w0, .Lvc_out
    mov     x26, x3
    str     x1, [sp, #1648]
    str     x2, [sp, #1656]
    add     x2, sp, #1248
    ldr     x0, [sp, #1648]
    ldr     x1, [sp, #1656]
    bl      x509_parse_cert
    cbnz    w0, .Lvc_out        // loja de raizes malformada
    // subject da raiz == issuer do topo?
    ldr     x0, [x28, #CI_ISSUER]
    ldr     x1, [x28, #CI_ISSUER_LEN]
    add     x9, sp, #1248
    ldr     x2, [x9, #CI_SUBJECT]
    ldr     x3, [x9, #CI_SUBJECT_LEN]
    bl      x509_bytes_eq
    cbz     w0, .Lvc_scan2
    mov     x0, x28
    add     x1, sp, #1248
    add     x2, sp, #1440
    bl      x509_verify_sig
    cbz     w0, .Lvc_candidate
    cmp     w0, #X509_E_SIG
    b.ne    1f
    mov     w9, #1
    str     w9, [sp, #1636]
    b       .Lvc_scan2
1:  mov     w9, #1
    str     w9, [sp, #1640]
    b       .Lvc_scan2
.Lvc_candidate:
    add     x0, sp, #1248
    mov     x1, x21
    sub     w2, w24, #1         // intermedios abaixo da raiz
    bl      x509_check_ca
    cbz     w0, .Lvc_out        // w0=0: cadeia valida
    ldr     w9, [sp, #1632]
    cbnz    w9, .Lvc_scan2      // guardar so o primeiro erro
    str     w0, [sp, #1632]
    b       .Lvc_scan2
.Lvc_anchor_done:
    ldr     w0, [sp, #1632]
    cbnz    w0, .Lvc_out
    ldr     w9, [sp, #1636]
    cbnz    w9, .Lvc_sig_err
    ldr     w9, [sp, #1640]
    cbnz    w9, .Lvc_alg
    mov     w0, #X509_E_CHAIN
    b       .Lvc_out
.Lvc_sig_err:
    mov     w0, #X509_E_SIG
    b       .Lvc_out
.Lvc_alg:
    mov     w0, #X509_E_ALG
    b       .Lvc_out
.Lvc_eku:
    mov     w0, #X509_E_EKU
    b       .Lvc_out
.Lvc_ku:
    mov     w0, #X509_E_KU
    b       .Lvc_out
.Lvc_chain:
    mov     w0, #X509_E_CHAIN
    b       .Lvc_out
.Lvc_arg:
    mov     w0, #X509_E_ARG
    b       .Lvc_out
.Lvc_limit:
    mov     w0, #X509_E_LIMIT
.Lvc_out:
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldr     x30, [sp, #80]
    ldp     x19, x20, [sp]
    add     sp, sp, #1728
    ret

x509_verify_chain:
    // ldr =label (adrp+add): as raizes ficam fundo no
    // .rodata do kernel inteiro, fora do alcance do adr
    adrp    x5, tls_roots_data
    add     x5, x5, :lo12:tls_roots_data
    adrp    x6, tls_roots_data_end
    add     x6, x6, :lo12:tls_roots_data_end
    sub     x6, x6, x5
    b       x509_verify_chain_roots

.section .rodata,"a",@progbits
x509_days_in_month:
    .byte 31,28,31,30,31,30,31,31,30,31,30,31
// Conteudos DER de OIDs (sem tag/comprimento)
x509_oid_rsa:        .byte 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01
x509_oid_rsa_pss:    .byte 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0a
x509_oid_mgf1:       .byte 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x08
x509_oid_rsa_sha256: .byte 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0b
x509_oid_rsa_sha384: .byte 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0c
x509_oid_rsa_sha512: .byte 0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x0d
x509_oid_ec:         .byte 0x2a,0x86,0x48,0xce,0x3d,0x02,0x01
x509_oid_p256:       .byte 0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07
x509_oid_p384:       .byte 0x2b,0x81,0x04,0x00,0x22
x509_oid_ec_sha256:  .byte 0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x02
x509_oid_ec_sha384:  .byte 0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x03
x509_oid_ec_sha512:  .byte 0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x04
x509_oid_ed25519:    .byte 0x2b,0x65,0x70
x509_oid_sha256:     .byte 0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x01
x509_oid_sha384:     .byte 0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x02
x509_oid_sha512:     .byte 0x60,0x86,0x48,0x01,0x65,0x03,0x04,0x02,0x03
x509_oid_sha1:       .byte 0x2b,0x0e,0x03,0x02,0x1a
x509_oid_ext_bc:     .byte 0x55,0x1d,0x13
x509_oid_ext_ku:     .byte 0x55,0x1d,0x0f
x509_oid_ext_san:    .byte 0x55,0x1d,0x11
x509_oid_ext_eku:    .byte 0x55,0x1d,0x25
x509_oid_ext_ski:    .byte 0x55,0x1d,0x0e
x509_oid_ext_aki:    .byte 0x55,0x1d,0x23
x509_oid_ext_crldp:  .byte 0x55,0x1d,0x1f
x509_oid_ext_policies: .byte 0x55,0x1d,0x20
x509_oid_ext_nc:     .byte 0x55,0x1d,0x1e
x509_oid_ext_polmap: .byte 0x55,0x1d,0x21
x509_oid_ext_polcon: .byte 0x55,0x1d,0x24
x509_oid_ext_inhibit: .byte 0x55,0x1d,0x36
x509_oid_ext_aia:    .byte 0x2b,0x06,0x01,0x05,0x05,0x07,0x01,0x01
x509_oid_eku_server: .byte 0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01
x509_oid_eku_any:    .byte 0x55,0x1d,0x25,0x00
.section .text,"ax",@progbits

.include "tls_roots.inc"
