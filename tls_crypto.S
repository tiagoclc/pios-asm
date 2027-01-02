.section .text,"ax",@progbits
// ============================================================
// tls_crypto.S - Criptografia para o cliente TLS 1.3 (v0.10)
// e assinatura Ed25519 para o SSH (v0.11),
// assembly AArch64 proprio, sem dependencias de outros
// ficheiros. Provado em tools/test_tls_crypto.py (Unicorn,
// vetores NIST/RFC + referencias independentes em Python).
// Nada testado em Pi real. Creditos: Desenvolvido por tiagoclc
//
// ABI PUBLICA (todos os buffers sao do chamador; retorno w0
// 0=ok, -1=invalido salvo nota; ponteiros nulos nao sao
// aceites salvo len=0 com qualquer ponteiro nao nulo):
//
// Hashes incrementais (ctx de 208 bytes, alinhar a 8):
//   tls_sha256_init(x0=ctx) / tls_sha384_init / tls_sha512_init
//   tls_sha256_update(x0=ctx,x1=buf,x2=len)   (idem 384/512)
//   tls_sha256_final(x0=ctx,x1=saida32)       (384:48, 512:64)
//   tls_sha256(x0=buf,x1=len,x2=saida32)      one-shot
//   tls_sha384(x0=buf,x1=len,x2=saida48)      one-shot
//   tls_sha512(x0=buf,x1=len,x2=saida64)      one-shot
//   (aliases sem prefixo: sha256_hash, sha384_hash, sha512_hash)
//   tls_hmac_sha256(x0=chave,x1=klen,x2=msg,x3=mlen,x4=saida32)
//   tls_hmac_sha384(... saida48)              -> w0=0 sempre
//   tls_hkdf_sha256(x0=salt,x1=slen,x2=ikm,x3=ilen,x4=info,
//                   x5=infolen,x6=saida,x7=saida_len<=8160)
//   tls_hkdf_sha384(... saida_len<=12240)     -> w0=0/-1
//   salt NULL/0 = zeros (RFC 5869); info <= 512 bytes.
//   Sem limite de msg no HMAC.
//
// AES-GCM (nonce so de 12 bytes, tag de 16; como ChaCha AEAD):
//   aes128_gcm_seal(x0=chave16,x1=nonce12,x2=aad,x3=aad_len,
//                   x4=claro,x5=len,x6=cifrado,x7=tag16) -> 0
//   aes128_gcm_open(idem, x4=cifrado,x6=claro) -> 0/-1 tag
//                   (com tag errada a saida NAO e escrita)
//   aes256_gcm_seal/open idem com chave32.
//   (aliases tls_aes128_gcm_seal etc.) Entrada=saida ok.
//
// Curvas NIST (pontos nao comprimidos 04||X||Y, escalares e
// coordenadas big-endian; P-256: 65/32 B, P-384: 97/48 B):
//   p256_public(x0=priv32,x1=saida65) -> 0/-1 priv fora [1,n)
//   p256_ecdh(x0=priv32,x1=par65,x2=saida32 X) -> 0/-1
//             (valida par na curva; resultado infinito = -1)
//   p384_public(x0=priv48,x1=saida97), p384_ecdh(...48)
//   ecdsa_p256_verify(x0=pub65,x1=digest,x2=dlen,x3=r32,
//                     x4=s32) -> 0/-1
//   ecdsa_p384_verify(x0=pub97,x1=digest,x2=dlen,x3=r48,x4=s48)
//   ecdsa_p256_verify_der(x0=pub65,x1=digest,x2=dlen,
//                         x3=der,x4=der_len) -> 0/-1
//   ecdsa_p384_verify_der(idem pub97)  (DER SEQUENCE de 2 INT)
//   digest: truncado a esquerda p/ bits da ordem se maior.
//
// RSA (verificacao apenas; n/e/sig big-endian, sig_len=n_len;
// n_len 256..512 = 2048..4096 bits, e_len 1..8, e impar >=3;
// hash_alg = 256, 384 ou 512; digest = hash da mensagem):
//   rsa_pkcs1_verify(x0=n,x1=n_len,x2=e,x3=e_len,x4=sig,
//                    x5=digest,w6=hash_alg) -> 0/-1
//   rsa_pss_verify(x0=n,x1=n_len,x2=e,x3=e_len,x4=sig,
//                  x5=digest,w6=hash_alg,w7=salt_len) -> 0/-1
//                  salt_len -1 = recuperar do bloco; MGF1 com
//                  o mesmo hash (TLS 1.3 e X.509 usual).
//   (alias rsa_verify_pkcs1 = rsa_pkcs1_verify,
//          rsa_verify_pss   = rsa_pss_verify)
//
// Ed25519 (RFC 8032; verificacao cofactorless):
//   ed25519_public(x0=seed32,x1=pub32) -> 0
//   ed25519_sign(x0=seed32,x1=msg,x2=len,x3=sig64) -> 0
//   ed25519_verify(x0=pub32,x1=msg,x2=len,x3=sig64) -> 0/-1
//   (aliases tls_ed25519_public/sign/verify)
//   seed = chave privada de 32 bytes (RFC 8032); sig nao
//   se sobrepoe a msg. Verificacao rejeita S>=L, y nao
//   canonico, A/R de ordem pequena.
//
// Tempo constante onde ha segredo: ECDH/escalar NIST com
// soma completa sempre executada + selecao por mascara,
// Montgomery com subtracao condicional por mascara, GHASH
// bit a bit sem desvios, comparacao de tag constante.
// Assinatura Ed25519 idem: escalar sempre somado, reducao
// e multiplicacao mod L com selecao por mascara, frames
// proprios limpos a saida (temporarios dos helpers de
// ponto/Montgomery nao; sem auditoria de canais).
// LIMITES honestos: AES por tabela S-box (fuga por cache,
// sem instrucoes AES: Pi 3/Cortex-A53 nao as tem); sem
// auditoria de canais laterais; pilha maxima ~5 KB (RSA
// 4096); mensagens/hash sem limite pratico (len < 2^61).
// ============================================================

// ---------- utilitarios internos ----------
tc_memcpy:                          // x0=dst x1=src x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

tc_memset:                          // x0=dst w1=byte x2=len
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    strb    w1, [x0, x3]
    add     x3, x3, #1
    b       1b
2:  ret

tc_bzero:                           // x0=dst x1=len
    mov     w2, #0
    mov     x3, x1
    mov     x1, x2
    mov     x2, x3
    b       tc_memset

// tc_ct_diff: x0=a x1=b x2=len -> w0 = OR de a[i]^b[i]
tc_ct_diff:
    mov     w3, #0
    mov     x4, #0
1:  cmp     x4, x2
    b.ge    2f
    ldrb    w5, [x0, x4]
    ldrb    w6, [x1, x4]
    eor     w5, w5, w6
    orr     w3, w3, w5
    add     x4, x4, #1
    b       1b
2:  mov     w0, w3
    ret

// ============================================================
// SHA-256 / SHA-384 / SHA-512 incrementais
// ctx 208 B: estado em +0 (32 ou 64 B), total_len u64 em +64,
// buf em +72 (ate 128 B), buflen u32 em +200, id u32 em +204
// id: 256, 384 ou 512.
// ============================================================
tc_sha256_block:                    // x0=estado32 x1=bloco64
    sub     sp, sp, #352
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0                 // t; W em [sp+80..335]
1:  cmp     w21, #16
    b.ge    2f
    ldr     w9, [x20, w21, uxtw #2]
    rev     w9, w9
    add     x10, sp, #80
    str     w9, [x10, w21, uxtw #2]
    add     w21, w21, #1
    b       1b
2:  cmp     w21, #64
    b.ge    3f
    add     x10, sp, #80
    sub     w11, w21, #15
    ldr     w9, [x10, w11, uxtw #2]
    ror     w12, w9, #7
    ror     w13, w9, #18
    eor     w12, w12, w13
    lsr     w13, w9, #3
    eor     w12, w12, w13           // s0
    sub     w11, w21, #2
    ldr     w9, [x10, w11, uxtw #2]
    ror     w13, w9, #17
    ror     w14, w9, #19
    eor     w13, w13, w14
    lsr     w14, w9, #10
    eor     w13, w13, w14           // s1
    sub     w11, w21, #16
    ldr     w9, [x10, w11, uxtw #2]
    add     w12, w12, w9
    sub     w11, w21, #7
    ldr     w9, [x10, w11, uxtw #2]
    add     w12, w12, w9
    add     w12, w12, w13
    str     w12, [x10, w21, uxtw #2]
    add     w21, w21, #1
    b       2b
3:  ldp     w21, w22, [x19]         // a b
    ldp     w23, w24, [x19, #8]     // c d
    ldp     w25, w26, [x19, #16]    // e f
    ldp     w27, w28, [x19, #24]    // g h
    mov     w20, #0
4:  cmp     w20, #64
    b.ge    5f
    ror     w9, w25, #6
    ror     w10, w25, #11
    eor     w9, w9, w10
    ror     w10, w25, #25
    eor     w9, w9, w10             // S1
    and     w10, w25, w26
    bic     w11, w27, w25
    orr     w10, w10, w11           // ch
    add     w9, w9, w10
    add     w9, w9, w28
    adrp    x10, tc_sha256_k
    add     x10, x10, :lo12:tc_sha256_k
    ldr     w10, [x10, w20, uxtw #2]
    add     w9, w9, w10
    add     x10, sp, #80
    ldr     w10, [x10, w20, uxtw #2]
    add     w9, w9, w10             // T1
    ror     w10, w21, #2
    ror     w11, w21, #13
    eor     w10, w10, w11
    ror     w11, w21, #22
    eor     w10, w10, w11           // S0
    and     w11, w21, w22
    and     w12, w21, w23
    orr     w11, w11, w12
    and     w12, w22, w23
    orr     w11, w11, w12           // maj
    add     w10, w10, w11           // T2
    mov     w28, w27
    mov     w27, w26
    mov     w26, w25
    add     w25, w24, w9
    mov     w24, w23
    mov     w23, w22
    mov     w22, w21
    add     w21, w9, w10
    add     w20, w20, #1
    b       4b
5:  ldp     w9, w10, [x19]
    add     w9, w9, w21
    add     w10, w10, w22
    stp     w9, w10, [x19]
    ldp     w9, w10, [x19, #8]
    add     w9, w9, w23
    add     w10, w10, w24
    stp     w9, w10, [x19, #8]
    ldp     w9, w10, [x19, #16]
    add     w9, w9, w25
    add     w10, w10, w26
    stp     w9, w10, [x19, #16]
    ldp     w9, w10, [x19, #24]
    add     w9, w9, w27
    add     w10, w10, w28
    stp     w9, w10, [x19, #24]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #352
    ret

tc_sha512_block:                    // x0=estado64 x1=bloco128
    sub     sp, sp, #848
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0                 // W em [sp+80..719]
1:  cmp     w21, #16
    b.ge    2f
    ldr     x9, [x20, w21, uxtw #3]
    rev     x9, x9
    add     x10, sp, #80
    str     x9, [x10, w21, uxtw #3]
    add     w21, w21, #1
    b       1b
2:  cmp     w21, #80
    b.ge    3f
    add     x10, sp, #80
    sub     w11, w21, #15
    ldr     x9, [x10, w11, uxtw #3]
    ror     x12, x9, #1
    ror     x13, x9, #8
    eor     x12, x12, x13
    lsr     x13, x9, #7
    eor     x12, x12, x13
    sub     w11, w21, #2
    ldr     x9, [x10, w11, uxtw #3]
    ror     x13, x9, #19
    ror     x14, x9, #61
    eor     x13, x13, x14
    lsr     x14, x9, #6
    eor     x13, x13, x14
    sub     w11, w21, #16
    ldr     x9, [x10, w11, uxtw #3]
    add     x12, x12, x9
    sub     w11, w21, #7
    ldr     x9, [x10, w11, uxtw #3]
    add     x12, x12, x9
    add     x12, x12, x13
    str     x12, [x10, w21, uxtw #3]
    add     w21, w21, #1
    b       2b
3:  ldp     x21, x22, [x19]
    ldp     x23, x24, [x19, #16]
    ldp     x25, x26, [x19, #32]
    ldp     x27, x28, [x19, #48]
    mov     w20, #0
4:  cmp     w20, #80
    b.ge    5f
    ror     x9, x25, #14
    ror     x10, x25, #18
    eor     x9, x9, x10
    ror     x10, x25, #41
    eor     x9, x9, x10
    and     x10, x25, x26
    bic     x11, x27, x25
    orr     x10, x10, x11
    add     x9, x9, x10
    add     x9, x9, x28
    adrp    x10, tc_sha512_k
    add     x10, x10, :lo12:tc_sha512_k
    ldr     x10, [x10, w20, uxtw #3]
    add     x9, x9, x10
    add     x10, sp, #80
    ldr     x10, [x10, w20, uxtw #3]
    add     x9, x9, x10              // T1
    ror     x10, x21, #28
    ror     x11, x21, #34
    eor     x10, x10, x11
    ror     x11, x21, #39
    eor     x10, x10, x11
    and     x11, x21, x22
    and     x12, x21, x23
    orr     x11, x11, x12
    and     x12, x22, x23
    orr     x11, x11, x12
    add     x10, x10, x11           // T2
    mov     x28, x27
    mov     x27, x26
    mov     x26, x25
    add     x25, x24, x9
    mov     x24, x23
    mov     x23, x22
    mov     x22, x21
    add     x21, x9, x10
    add     w20, w20, #1
    b       4b
5:  ldp     x9, x10, [x19]
    add     x9, x9, x21
    add     x10, x10, x22
    stp     x9, x10, [x19]
    ldp     x9, x10, [x19, #16]
    add     x9, x9, x23
    add     x10, x10, x24
    stp     x9, x10, [x19, #16]
    ldp     x9, x10, [x19, #32]
    add     x9, x9, x25
    add     x10, x10, x26
    stp     x9, x10, [x19, #32]
    ldp     x9, x10, [x19, #48]
    add     x9, x9, x27
    add     x10, x10, x28
    stp     x9, x10, [x19, #48]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #848
    ret

// tc_hash_params: w0=id -> w0=hash_len w1=block_len (0 se mau)
tc_hash_params:
    cmp     w0, #256
    b.ne    1f
    mov     w0, #32
    mov     w1, #64
    ret
1:  cmp     w0, #384
    b.ne    2f
    mov     w0, #48
    mov     w1, #128
    ret
2:  cmp     w0, #512
    b.ne    3f
    mov     w0, #64
    mov     w1, #128
    ret
3:  mov     w0, #0
    mov     w1, #0
    ret

// tc_hash_init: x0=ctx w1=id
tc_hash_init:
    str     wzr, [x0, #200]
    str     w1, [x0, #204]
    str     xzr, [x0, #64]
    cmp     w1, #256
    b.ne    1f
    adrp    x2, tc_sha256_h0
    add     x2, x2, :lo12:tc_sha256_h0
    mov     w3, #0
4:  ldr     w4, [x2, x3]
    str     w4, [x0, x3]
    add     w3, w3, #4
    cmp     w3, #32
    b.lt    4b
    ret
1:  cmp     w1, #384
    b.ne    2f
    adrp    x2, tc_sha384_h0
    add     x2, x2, :lo12:tc_sha384_h0
    b       3f
2:  adrp    x2, tc_sha512_h0
    add     x2, x2, :lo12:tc_sha512_h0
3:  mov     w3, #0
5:  ldr     x4, [x2, x3]
    str     x4, [x0, x3]
    add     w3, w3, #8
    cmp     w3, #64
    b.lt    5b
    ret

tls_sha256_init:
    mov     w1, #256
    b       tc_hash_init
tls_sha384_init:
    mov     w1, #384
    b       tc_hash_init
tls_sha512_init:
    mov     w1, #512
    b       tc_hash_init

// tc_hash_update: x0=ctx x1=buf x2=len
tc_hash_update:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     x9, [x19, #64]
    add     x9, x9, x21
    str     x9, [x19, #64]          // total += len
    ldr     w0, [x19, #204]
    bl      tc_hash_params
    mov     x22, x1                 // block_len
    ldr     w23, [x19, #200]        // buflen
    cbz     w23, 3f
    // completar bloco parcial
    sub     x9, x22, x23            // falta
    cmp     x9, x21
    csel    x9, x9, x21, le         // take = min(falta,len)
    add     x0, x19, #72
    add     x0, x0, x23
    mov     x1, x20
    mov     x2, x9
    mov     x23, x9                 // guardar take (w23 livre)
    bl      tc_memcpy
    add     x20, x20, x23
    sub     x21, x21, x23
    ldr     w9, [x19, #200]
    add     w9, w9, w23
    str     w9, [x19, #200]
    cmp     x9, x22
    b.lt    9f                      // ainda parcial (len acabou)
    mov     x0, x19
    add     x1, x19, #72
    ldr     w9, [x19, #204]
    cmp     w9, #256
    b.eq    1f
    bl      tc_sha512_block
    b       2f
1:  bl      tc_sha256_block
2:  str     wzr, [x19, #200]
3:  cmp     x21, x22
    b.lt    5f
    mov     x0, x19
    mov     x1, x20
    ldr     w9, [x19, #204]
    cmp     w9, #256
    b.eq    4f
    bl      tc_sha512_block
    b       6f
4:  bl      tc_sha256_block
6:  add     x20, x20, x22
    sub     x21, x21, x22
    b       3b
5:  cbz     x21, 9f
    add     x0, x19, #72
    mov     x1, x20
    mov     x2, x21
    bl      tc_memcpy
    str     w21, [x19, #200]
9:  ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

tls_sha256_update:
tls_sha384_update:
tls_sha512_update:
    b       tc_hash_update

// tc_hash_final: x0=ctx x1=saida (ctx destruido)
tc_hash_final:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    ldr     w0, [x19, #204]
    bl      tc_hash_params
    mov     x21, x0                 // hash_len
    mov     x22, x1                 // block_len
    ldr     x23, [x19, #64]         // total
    ldr     w9, [x19, #200]         // buflen
    add     x10, x19, #72
    mov     w11, #0x80
    strb    w11, [x10, x9]
    add     w9, w9, #1
    // zeros ate posicao do comprimento: block-8 (256) ou
    // block-16 (384/512, comprimento de 128 bits, alto=0)
    cmp     x22, #64
    b.eq    1f
    sub     x12, x22, #16
    b       2f
1:  sub     x12, x22, #8
2:  cmp     x9, x12
    b.le    4f
    // encher este bloco e comecar outro
3:  cmp     x9, x22
    b.ge    5f
    strb    wzr, [x10, x9]
    add     w9, w9, #1
    b       3b
5:  mov     x0, x19
    add     x1, x19, #72
    ldr     w9, [x19, #204]
    cmp     w9, #256
    b.eq    6f
    bl      tc_sha512_block
    b       7f
6:  bl      tc_sha256_block
7:  mov     w9, #0
    add     x10, x19, #72
    cmp     x22, #64                // x12 foi destruido
    b.eq    71f
    sub     x12, x22, #16
    b       4f
71: sub     x12, x22, #8
4:  cmp     x9, x12
    b.ge    8f
    strb    wzr, [x10, x9]
    add     w9, w9, #1
    b       4b
8:  cmp     x22, #64
    b.eq    10f
    str     xzr, [x10, x9]          // 64 bits altos do comp.
    add     x9, x9, #8
10: lsl     x11, x23, #3            // bits (total < 2^61)
    rev     x11, x11
    str     x11, [x10, x9]
    mov     x0, x19
    add     x1, x19, #72
    ldr     w9, [x19, #204]
    cmp     w9, #256
    b.eq    11f
    bl      tc_sha512_block
    b       12f
11: bl      tc_sha256_block
12: cmp     x22, #64
    b.eq    13f
    mov     w9, #0                  // estado u64 BE, truncar
14: cmp     x9, x21
    b.ge    15f
    ldr     x11, [x19, x9]
    rev     x11, x11
    str     x11, [x20, x9]
    add     w9, w9, #8
    b       14b
13: mov     w9, #0
16: cmp     w9, #32
    b.ge    15f
    ldr     w11, [x19, x9]
    rev     w11, w11
    str     w11, [x20, x9]
    add     w9, w9, #4
    b       16b
15: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

tls_sha256_final:
tls_sha384_final:
tls_sha512_final:
    b       tc_hash_final

// tc_hash_oneshot: w0=id x1=buf x2=len x3=saida
tc_hash_oneshot:
    sub     sp, sp, #256
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x1
    mov     x20, x2
    mov     x21, x3
    mov     w1, w0
    add     x0, sp, #32             // ctx [sp+32..239]
    bl      tc_hash_init
    add     x0, sp, #32
    mov     x1, x19
    mov     x2, x20
    bl      tc_hash_update
    add     x0, sp, #32
    mov     x1, x21
    bl      tc_hash_final
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #256
    ret

tls_sha256:
sha256_hash:
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     w0, #256
    b       tc_hash_oneshot
tls_sha384:
sha384_hash:
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     w0, #384
    b       tc_hash_oneshot
tls_sha512:
sha512_hash:
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     w0, #512
    b       tc_hash_oneshot

// tc_hmac: w0=id x1=chave x2=klen x3=msg x4=mlen x5=saida
// frame 1024: regs[0..79] ctx[80..287] chave[288..415]
//             pad[416..543] interno[544..607]
tc_hmac:
    sub     sp, sp, #1024
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    str     x5, [sp, #40]           // saida
    str     w0, [sp, #48]           // id
    mov     x19, x1
    mov     x20, x2
    mov     x21, x3
    mov     x22, x4
    bl      tc_hash_params
    str     x0, [sp, #56]           // hlen
    str     x1, [sp, #64]           // blen
    add     x0, sp, #288
    mov     x1, #128
    bl      tc_bzero
    ldr     x9, [sp, #64]
    cmp     x20, x9
    b.le    1f
    ldr     w0, [sp, #48]
    mov     x1, x19
    mov     x2, x20
    add     x3, sp, #288
    bl      tc_hash_oneshot
    b       2f
1:  add     x0, sp, #288
    mov     x1, x19
    mov     x2, x20
    bl      tc_memcpy
2:  mov     w9, #0x36
    bl      tc_hmac_pad              // pad = chave ^ w9
    add     x0, sp, #80
    ldr     w1, [sp, #48]
    bl      tc_hash_init
    add     x0, sp, #80
    add     x1, sp, #416
    ldr     x2, [sp, #64]
    bl      tc_hash_update
    add     x0, sp, #80
    mov     x1, x21
    mov     x2, x22
    bl      tc_hash_update
    add     x0, sp, #80
    add     x1, sp, #544
    bl      tc_hash_final
    mov     w9, #0x5c
    bl      tc_hmac_pad
    add     x0, sp, #80
    ldr     w1, [sp, #48]
    bl      tc_hash_init
    add     x0, sp, #80
    add     x1, sp, #416
    ldr     x2, [sp, #64]
    bl      tc_hash_update
    add     x0, sp, #80
    add     x1, sp, #544
    ldr     x2, [sp, #56]
    bl      tc_hash_update
    add     x0, sp, #80
    ldr     x1, [sp, #40]
    bl      tc_hash_final
    mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1024
    ret

// tc_hmac_pad: w9=byte xor; usa frame de tc_hmac (sp igual)
tc_hmac_pad:
    mov     x10, #0
1:  ldr     x11, [sp, #64]
    cmp     x10, x11
    b.ge    2f
    add     x11, sp, #288
    ldrb    w12, [x11, x10]
    eor     w12, w12, w9
    add     x11, sp, #416
    strb    w12, [x11, x10]
    add     x10, x10, #1
    b       1b
2:  ret

tls_hmac_sha256:
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     w0, #256
    b       tc_hmac
tls_hmac_sha384:
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     w0, #384
    b       tc_hmac

// tc_hkdf: w0=id x1=salt x2=slen x3=ikm x4=ilen x5=info
//          x6=infolen x7=saida, [sp]=saida_len ao entrar
// frame 1024: regs[0..79] prk[80..143] T[144..207]
//             tmp msg T||info||ctr [208..] info pode ser
//             grande: HMAC sobre T||info||ctr precisa de
//             msg contigua -> limitar infolen a 512 (TLS usa
//             < 100). Documentado: infolen>512 -> -1.
tc_hkdf:
    ldr     x9, [sp]                // saida_len (antes frame)
    sub     sp, sp, #1024
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    str     w0, [sp, #56]           // id
    str     x9, [sp, #64]           // saida_len
    mov     x19, x3                 // ikm
    mov     x20, x4                 // ilen
    mov     x21, x5                 // info
    mov     x22, x6                 // infolen
    mov     x23, x7                 // saida
    mov     x24, x1                 // salt
    str     x2, [sp, #72]           // slen
    cmp     x22, #512
    b.hi    90f
    bl      tc_hash_params          // w0=id
    str     x0, [sp, #80]           // hlen (regs livres aqui)
    // limite saida_len <= 255*hlen
    mov     x9, #255
    mul     x9, x9, x0
    ldr     x10, [sp, #64]
    cmp     x10, x9
    b.hi    90f
    cbz     x10, 90f
    // extract: PRK = HMAC(salt ou zeros, ikm)
    ldr     x9, [sp, #72]
    cbnz    x9, 1f
    add     x24, sp, #208           // zeros em tmp
    mov     x0, x24
    mov     x1, #64
    bl      tc_bzero
    ldr     x9, [sp, #80]
    str     x9, [sp, #72]
1:  ldr     w0, [sp, #56]
    mov     x1, x24
    ldr     x2, [sp, #72]
    mov     x3, x19
    mov     x4, x20
    add     x5, sp, #96             // prk [96..159]
    bl      tc_hmac
    // expand
    mov     x19, #0                 // feito
    mov     w20, #1                 // contador
    mov     x21, x21                // info (manter)
2:  ldr     x9, [sp, #64]
    cmp     x19, x9
    b.ge    8f
    // tmp = T(anterior, se contador>1) || info || contador
    add     x24, sp, #288           // tmp [288..863]
    mov     x10, #0                 // tmp_len
    cmp     w20, #1
    b.eq    3f
    mov     x0, x24
    add     x1, sp, #160            // T [160..223]
    ldr     x2, [sp, #80]
    bl      tc_memcpy
    ldr     x10, [sp, #80]
3:  add     x0, x24, x10
    mov     x1, x21
    mov     x2, x22
    str     x10, [sp, #88]
    bl      tc_memcpy
    ldr     x10, [sp, #88]
    add     x10, x10, x22
    strb    w20, [x24, x10]
    add     x10, x10, #1
    ldr     w0, [sp, #56]
    add     x1, sp, #96             // chave=PRK
    ldr     x2, [sp, #80]
    mov     x3, x24
    mov     x4, x10
    add     x5, sp, #160            // T
    bl      tc_hmac
    ldr     x9, [sp, #64]
    sub     x9, x9, x19             // falta
    ldr     x10, [sp, #80]
    cmp     x9, x10
    csel    x9, x9, x10, le         // take
    add     x0, x23, x19
    add     x1, sp, #160
    mov     x2, x9
    str     x9, [sp, #88]
    bl      tc_memcpy
    ldr     x9, [sp, #88]
    add     x19, x19, x9
    add     w20, w20, #1
    b       2b
8:  mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1024
    ret

tls_hkdf_sha256:
    sub     sp, sp, #16
    str     x7, [sp]                // saida_len p/ tc_hkdf
    str     x30, [sp, #8]
    mov     x7, x6
    mov     x6, x5
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     w0, #256
    bl      tc_hkdf
    ldr     x30, [sp, #8]
    add     sp, sp, #16
    ret
tls_hkdf_sha384:
    sub     sp, sp, #16
    str     x7, [sp]
    str     x30, [sp, #8]
    mov     x7, x6
    mov     x6, x5
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     w0, #384
    bl      tc_hkdf
    ldr     x30, [sp, #8]
    add     sp, sp, #16
    ret

.section .rodata,"a",@progbits
.align 3
tc_sha256_h0:
    .word 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .word 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
tc_sha256_k:
    .word 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5
    .word 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .word 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3
    .word 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .word 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc
    .word 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .word 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7
    .word 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .word 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13
    .word 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .word 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3
    .word 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .word 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5
    .word 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .word 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208
    .word 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
tc_sha512_h0:
    .quad 0x6a09e667f3bcc908, 0xbb67ae8584caa73b
    .quad 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1
    .quad 0x510e527fade682d1, 0x9b05688c2b3e6c1f
    .quad 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179
tc_sha384_h0:
    .quad 0xcbbb9d5dc1059ed8, 0x629a292a367cd507
    .quad 0x9159015a3070dd17, 0x152fecd8f70e5939
    .quad 0x67332667ffc00b31, 0x8eb44a8768581511
    .quad 0xdb0c2e0d64f98fa7, 0x47b5481dbefa4fa4
tc_sha512_k:
    .quad 0x428a2f98d728ae22, 0x7137449123ef65cd
    .quad 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc
    .quad 0x3956c25bf348b538, 0x59f111f1b605d019
    .quad 0x923f82a4af194f9b, 0xab1c5ed5da6d8118
    .quad 0xd807aa98a3030242, 0x12835b0145706fbe
    .quad 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2
    .quad 0x72be5d74f27b896f, 0x80deb1fe3b1696b1
    .quad 0x9bdc06a725c71235, 0xc19bf174cf692694
    .quad 0xe49b69c19ef14ad2, 0xefbe4786384f25e3
    .quad 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65
    .quad 0x2de92c6f592b0275, 0x4a7484aa6ea6e483
    .quad 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5
    .quad 0x983e5152ee66dfab, 0xa831c66d2db43210
    .quad 0xb00327c898fb213f, 0xbf597fc7beef0ee4
    .quad 0xc6e00bf33da88fc2, 0xd5a79147930aa725
    .quad 0x06ca6351e003826f, 0x142929670a0e6e70
    .quad 0x27b70a8546d22ffc, 0x2e1b21385c26c926
    .quad 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df
    .quad 0x650a73548baf63de, 0x766a0abb3c77b2a8
    .quad 0x81c2c92e47edaee6, 0x92722c851482353b
    .quad 0xa2bfe8a14cf10364, 0xa81a664bbc423001
    .quad 0xc24b8b70d0f89791, 0xc76c51a30654be30
    .quad 0xd192e819d6ef5218, 0xd69906245565a910
    .quad 0xf40e35855771202a, 0x106aa07032bbd1b8
    .quad 0x19a4c116b8d2d0c8, 0x1e376c085141ab53
    .quad 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8
    .quad 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb
    .quad 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3
    .quad 0x748f82ee5defb2fc, 0x78a5636f43172f60
    .quad 0x84c87814a1f0ab72, 0x8cc702081a6439ec
    .quad 0x90befffa23631e28, 0xa4506cebde82bde9
    .quad 0xbef9a3f7b2c67915, 0xc67178f2e372532b
    .quad 0xca273eceea26619c, 0xd186b8c721c0c207
    .quad 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178
    .quad 0x06f067aa72176fba, 0x0a637dc5a2c898a6
    .quad 0x113f9804bef90dae, 0x1b710b35131c471b
    .quad 0x28db77f523047d84, 0x32caab7b40c72493
    .quad 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c
    .quad 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a
    .quad 0x5fcb6fab3ad6faec, 0x6c44198c4a475817
.section .text,"ax",@progbits

// ============================================================
// AES (so cifrar bloco) + GCM
// tc_aes_expand: x0=chave x1=roundkeys(240) w2=Nk(4 ou 8)
//   -> w0=Nr. Palavras guardadas como bytes (ordem da chave).
// tc_aes_block: x0=roundkeys w1=Nr x2=entrada16 x3=saida16
// ============================================================
tc_aes_expand:
    mov     x3, #0                  // copiar chave
    lsl     x4, x2, #2              // Nk*4 bytes
1:  cmp     x3, x4
    b.ge    2f
    ldrb    w5, [x0, x3]
    strb    w5, [x1, x3]
    add     x3, x3, #1
    b       1b
2:  add     w9, w2, #6              // Nr = Nk+6
    add     w10, w9, #1
    lsl     w10, w10, #2            // total palavras
    mov     w11, w2                 // i = Nk
    mov     w12, #1                 // rcon
3:  cmp     w11, w10
    b.ge    9f
    sub     w13, w11, #1
    lsl     w13, w13, #2
    ldr     w14, [x1, x13]          // temp = w[i-1] (bytes LE)
    // resto de i mod Nk
    udiv    w15, w11, w2
    msub    w15, w15, w2, w11
    cbnz    w15, 5f
    // RotWord+SubWord+rcon: bytes de temp: b0 b1 b2 b3 (LE)
    adrp    x16, tc_aes_sbox
    add     x16, x16, :lo12:tc_aes_sbox
    lsr     w17, w14, #8
    and     w17, w17, #0xff
    ldrb    w17, [x16, x17]
    lsr     w18, w14, #16
    and     w18, w18, #0xff
    ldrb    w18, [x16, x18]
    lsl     w18, w18, #8
    orr     w17, w17, w18
    lsr     w18, w14, #24
    ldrb    w18, [x16, x18]
    lsl     w18, w18, #16
    orr     w17, w17, w18
    and     w18, w14, #0xff
    ldrb    w18, [x16, x18]
    lsl     w18, w18, #24
    orr     w14, w17, w18
    eor     w14, w14, w12           // rcon no byte 0
    lsl     w12, w12, #1
    tst     w12, #0x100
    b.eq    6f
    mov     w13, #0x11b
    eor     w12, w12, w13
6:  and     w12, w12, #0xff
    b       7f
5:  cmp     w2, #8
    b.ne    7f
    cmp     w15, #4
    b.ne    7f
    adrp    x16, tc_aes_sbox
    add     x16, x16, :lo12:tc_aes_sbox       // SubWord (AES-256)
    mov     w15, w14                // copia do temp
    mov     w17, #0
    mov     w18, #0
51: cmp     w18, #4
    b.ge    52f
    lsl     w13, w18, #3
    lsr     w14, w15, w13
    and     w14, w14, #0xff
    ldrb    w14, [x16, x14]
    lsl     w14, w14, w13
    orr     w17, w17, w14
    add     w18, w18, #1
    b       51b
52: mov     w14, w17
7:  sub     w13, w11, w2
    lsl     w13, w13, #2
    ldr     w15, [x1, x13]
    eor     w14, w14, w15
    lsl     w13, w11, #2
    str     w14, [x1, x13]
    add     w11, w11, #1
    b       3b
9:  mov     w0, w9
    ret

tc_aes_block:                       // x0=rk w1=Nr x2=in x3=out
    sub     sp, sp, #96
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x3
    mov     x0, sp
    add     x0, x0, #48             // estado [sp+48..63]
    mov     x1, x2
    mov     x2, #16
    bl      tc_memcpy
    mov     w9, #0                  // ronda
    bl      tc_aes_addround
1:  add     w9, w9, #1
    cmp     w9, w20
    b.gt    9f
    bl      tc_aes_subshift
    cmp     w9, w20
    b.eq    2f
    bl      tc_aes_mix
2:  bl      tc_aes_addround
    b       1b
9:  mov     x0, x21
    add     x1, sp, #48
    mov     x2, #16
    bl      tc_memcpy
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #96
    ret

// estado [sp+48] do frame de tc_aes_block; x19=rk w9=ronda
// (chamadas so de la, sp nao muda)
tc_aes_addround:
    lsl     w10, w9, #4
    add     x10, x19, x10
    mov     w11, #0
1:  cmp     w11, #16
    b.ge    2f
    add     x12, sp, #48
    ldrb    w13, [x12, x11]
    ldrb    w14, [x10, x11]
    eor     w13, w13, w14
    strb    w13, [x12, x11]
    add     w11, w11, #1
    b       1b
2:  ret

tc_aes_subshift:
    adrp    x10, tc_aes_sbox
    add     x10, x10, :lo12:tc_aes_sbox
    add     x11, sp, #48            // estado
    add     x12, sp, #64            // tmp [sp+64..79]
    mov     w13, #0                 // i = linha+4*coluna
1:  cmp     w13, #16
    b.ge    2f
    and     w14, w13, #3            // linha
    lsr     w15, w13, #2            // coluna
    add     w15, w15, w14
    and     w15, w15, #3            // coluna fonte
    lsl     w15, w15, #2
    add     w15, w15, w14           // indice fonte
    ldrb    w16, [x11, x15]
    ldrb    w16, [x10, x16]
    strb    w16, [x12, x13]
    add     w13, w13, #1
    b       1b
2:  mov     w13, #0
3:  cmp     w13, #16
    b.ge    4f
    ldrb    w16, [x12, x13]
    strb    w16, [x11, x13]
    add     w13, w13, #1
    b       3b
4:  ret

// xtime em w16 -> w16 (usa w17)
tc_aes_mix:
    str     x30, [sp, #80]          // chama tc_xtime
    add     x11, sp, #48
    mov     w13, #0                 // coluna
1:  cmp     w13, #4
    b.ge    9f
    lsl     w14, w13, #2
    add     x14, x11, x14           // &coluna
    ldrb    w15, [x14]              // a0
    ldrb    w16, [x14, #1]          // a1
    ldrb    w17, [x14, #2]          // a2
    ldrb    w18, [x14, #3]          // a3
    // guardar a0..a3 em [sp+64..67]
    add     x10, sp, #64
    strb    w15, [x10]
    strb    w16, [x10, #1]
    strb    w17, [x10, #2]
    strb    w18, [x10, #3]
    mov     w12, #0                 // linha de saida
2:  cmp     w12, #4
    b.ge    8f
    // coeficientes por linha: rotacao de (2,3,1,1)
    mov     w7, #0                  // acumulador
    mov     w8, #0                  // k
3:  cmp     w8, #4
    b.ge    7f
    add     x10, sp, #64
    ldrb    w16, [x10, x8]          // a[k]
    sub     w17, w8, w12
    and     w17, w17, #3            // posicao no padrao
    cmp     w17, #0
    b.eq    4f                      // coef 2
    cmp     w17, #1
    b.eq    5f                      // coef 3
    b       6f                      // coef 1
4:  bl      tc_xtime
    b       6f
5:  mov     w18, w16
    bl      tc_xtime
    eor     w16, w16, w18
6:  eor     w7, w7, w16
    add     w8, w8, #1
    b       3b
7:  strb    w7, [x14, x12]
    add     w12, w12, #1
    b       2b
8:  add     w13, w13, #1
    b       1b
9:  ldr     x30, [sp, #80]
    ret

tc_xtime:                           // w16 -> w16*2 em GF
    lsl     w17, w16, #1
    tst     w16, #0x80
    b.eq    1f
    mov     w6, #0x1b
    eor     w17, w17, w6
1:  and     w16, w17, #0xff
    ret

// tc_gf128_mul: x0=dst16 x1=a16 x2=b16 (dst!=a,b)
// bit a bit, sem desvios dependentes dos dados: Z=0 V=b;
// para cada bit de a (MSB primeiro): Z ^= V se bit;
// V = (V>>1) ^ (0xe1<<120 se bit baixo de V era 1)
tc_gf128_mul:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0                 // dst
    mov     x20, x1                 // a
    mov     x21, x2                 // b (bzero destroi x2)
    add     x0, sp, #32             // Z [sp+32..47]
    mov     x1, #16
    bl      tc_bzero
    add     x0, sp, #48             // V [sp+48..63]
    mov     x1, x21
    mov     x2, #16
    bl      tc_memcpy
    mov     w9, #0                  // bit i 0..127
1:  cmp     w9, #128
    b.ge    9f
    lsr     w10, w9, #3
    ldrb    w11, [x20, x10]
    and     w12, w9, #7
    mov     w13, #7
    sub     w12, w13, w12
    lsr     w11, w11, w12
    and     w11, w11, #1
    neg     w11, w11                // mascara 0 ou -1
    mov     w10, #0
2:  cmp     w10, #16
    b.ge    3f
    add     x12, sp, #48
    ldrb    w13, [x12, x10]
    and     w13, w13, w11
    add     x12, sp, #32
    ldrb    w14, [x12, x10]
    eor     w14, w14, w13
    strb    w14, [x12, x10]
    add     w10, w10, #1
    b       2b
3:  add     x12, sp, #48            // V >>= 1 (big-endian)
    ldrb    w13, [x12, #15]
    and     w13, w13, #1
    neg     w13, w13                // mascara do polinomio
    mov     w10, #0
    mov     w14, #0                 // bit vindo do byte anterior
4:  cmp     w10, #16
    b.ge    41f
    ldrb    w15, [x12, x10]
    mov     w16, w15
    lsr     w15, w15, #1
    orr     w15, w15, w14
    strb    w15, [x12, x10]
    and     w14, w16, #1
    lsl     w14, w14, #7
    add     w10, w10, #1
    b       4b
41:
    mov     w14, #0xe1
    and     w13, w13, w14
    ldrb    w15, [x12]
    eor     w15, w15, w13
    strb    w15, [x12]
    add     w9, w9, #1
    b       1b
9:  mov     x0, x19
    add     x1, sp, #32
    mov     x2, #16
    bl      tc_memcpy
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

// tc_ghash_update: x0=Y16(in/out) x1=H16 x2=dados x3=len
// processa blocos de 16, ultimo com zeros a direita.
tc_ghash_update:
    sub     sp, sp, #96
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
1:  cbz     x22, 9f
    add     x0, sp, #48             // bloco [sp+48..63]
    mov     x1, #16
    bl      tc_bzero
    mov     x9, #16
    cmp     x22, x9
    csel    x9, x22, x9, lt         // take=min(len,16)
    add     x0, sp, #48
    mov     x1, x21
    mov     x2, x9
    str     x9, [sp, #40]
    bl      tc_memcpy
    mov     w10, #0                 // Y ^= bloco
2:  cmp     w10, #16
    b.ge    3f
    ldrb    w11, [x19, x10]
    add     x12, sp, #48
    ldrb    w13, [x12, x10]
    eor     w11, w11, w13
    strb    w11, [x19, x10]
    add     w10, w10, #1
    b       2b
3:  add     x0, sp, #64             // tmp [sp+64..79]
    mov     x1, x19
    mov     x2, x20
    bl      tc_gf128_mul
    mov     x0, x19
    add     x1, sp, #64
    mov     x2, #16
    bl      tc_memcpy
    ldr     x9, [sp, #40]
    add     x21, x21, x9
    sub     x22, x22, x9
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #96
    ret

// tc_aes_gcm: w8=Nk(4/8) w9=0 selar 1 abrir; restantes args
// como aes128_gcm_seal. frame 1024:
// regs[0..95] rk[96..335] H[336..351] J0[352..367]
// Y[368..383] bloco[384..399] tagcalc[400..415] lens[416..431]
tc_aes_gcm:
    sub     sp, sp, #1024
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    str     w8, [sp, #72]           // Nk
    str     w9, [sp, #76]           // abrir?
    mov     x19, x1                 // nonce
    mov     x20, x2                 // aad
    mov     x21, x3                 // aad_len
    mov     x22, x4                 // entrada
    mov     x23, x5                 // len
    mov     x24, x6                 // saida
    mov     x25, x7                 // tag
    add     x1, sp, #96
    mov     w2, w8
    bl      tc_aes_expand           // x0=chave ja
    str     w0, [sp, #80]           // Nr
    add     x0, sp, #384            // H = AES(0)
    mov     x1, #16
    bl      tc_bzero
    add     x0, sp, #96
    ldr     w1, [sp, #80]
    add     x2, sp, #384
    add     x3, sp, #336
    bl      tc_aes_block
    add     x0, sp, #352            // J0 = nonce||1
    mov     x1, x19
    mov     x2, #12
    bl      tc_memcpy
    add     x9, sp, #352
    str     wzr, [x9, #12]
    mov     w10, #1
    strb    w10, [x9, #15]
    ldr     w9, [sp, #76]
    cbnz    w9, 1f                  // abrir: tag primeiro
    bl      tc_gcm_ctr              // selar: cifrar
    mov     x26, x24                // cifrado p/ GHASH
    b       2f
1:  mov     x26, x22
2:  add     x0, sp, #368            // Y=0
    mov     x1, #16
    bl      tc_bzero
    add     x0, sp, #368
    add     x1, sp, #336
    mov     x2, x20
    mov     x3, x21
    bl      tc_ghash_update
    add     x0, sp, #368
    add     x1, sp, #336
    mov     x2, x26
    mov     x3, x23
    bl      tc_ghash_update
    add     x9, sp, #416            // lens bits BE
    lsl     x10, x21, #3
    rev     x10, x10
    str     x10, [x9]
    lsl     x10, x23, #3
    rev     x10, x10
    str     x10, [x9, #8]
    add     x0, sp, #368
    add     x1, sp, #336
    add     x2, sp, #416
    mov     x3, #16
    bl      tc_ghash_update
    add     x0, sp, #96             // tag = Y ^ AES(J0)
    ldr     w1, [sp, #80]
    add     x2, sp, #352
    add     x3, sp, #384
    bl      tc_aes_block
    mov     w10, #0
3:  cmp     w10, #16
    b.ge    4f
    add     x11, sp, #368
    ldrb    w12, [x11, x10]
    add     x11, sp, #384
    ldrb    w13, [x11, x10]
    eor     w12, w12, w13
    add     x11, sp, #400
    strb    w12, [x11, x10]
    add     w10, w10, #1
    b       3b
4:  ldr     w9, [sp, #76]
    cbz     w9, 5f
    add     x0, sp, #400            // abrir: comparar tag
    mov     x1, x25
    mov     x2, #16
    bl      tc_ct_diff
    cbnz    w0, 90f
    bl      tc_gcm_ctr              // decifrar
    mov     w0, #0
    b       91f
5:  mov     x0, x25                 // selar: entregar tag
    add     x1, sp, #400
    mov     x2, #16
    bl      tc_memcpy
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1024
    ret

// tc_gcm_ctr: usa frame/regs de tc_aes_gcm (sp igual):
// contador = J0 com ultimos 32 bits a comecar em 2.
tc_gcm_ctr:
    sub     sp, sp, #96
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // frame pai esta em sp+96: rk+96, J0+352, Nr+80
    // regs do pai x19..x25 foram guardados por ele mas os
    // valores vivos estao nos registos: x22=in x23=len
    // x24=out. Guardar copias:
    mov     x19, x22
    mov     x20, x23
    mov     x21, x24
    mov     x22, #2                 // contador
1:  cbz     x20, 9f
    add     x0, sp, #48             // contador bloco [48..63]
    add     x1, sp, #96
    add     x1, x1, #352
    mov     x2, #16
    bl      tc_memcpy
    add     x9, sp, #48
    rev     w10, w22
    str     w10, [x9, #12]
    add     x0, sp, #96
    add     x0, x0, #96             // rk pai
    ldr     w1, [sp, #96+80]
    add     x2, sp, #48
    add     x3, sp, #64             // keystream [64..79]
    bl      tc_aes_block
    mov     x9, #16
    cmp     x20, x9
    csel    x9, x20, x9, lt
    mov     w10, #0
2:  cmp     x10, x9
    b.ge    3f
    ldrb    w11, [x19, x10]
    add     x12, sp, #64
    ldrb    w13, [x12, x10]
    eor     w11, w11, w13
    strb    w11, [x21, x10]
    add     w10, w10, #1
    b       2b
3:  add     x19, x19, x9
    add     x21, x21, x9
    sub     x20, x20, x9
    add     x22, x22, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #96
    ret

aes128_gcm_seal:
tls_aes128_gcm_seal:
    mov     w8, #4
    mov     w9, #0
    b       tc_aes_gcm
aes128_gcm_open:
tls_aes128_gcm_open:
    mov     w8, #4
    mov     w9, #1
    b       tc_aes_gcm
aes256_gcm_seal:
tls_aes256_gcm_seal:
    mov     w8, #8
    mov     w9, #0
    b       tc_aes_gcm
aes256_gcm_open:
tls_aes256_gcm_open:
    mov     w8, #8
    mov     w9, #1
    b       tc_aes_gcm

.section .rodata,"a",@progbits
tc_aes_sbox:
    .byte 99, 124, 119, 123, 242, 107, 111, 197, 48, 1, 103, 43, 254, 215, 171, 118
    .byte 202, 130, 201, 125, 250, 89, 71, 240, 173, 212, 162, 175, 156, 164, 114, 192
    .byte 183, 253, 147, 38, 54, 63, 247, 204, 52, 165, 229, 241, 113, 216, 49, 21
    .byte 4, 199, 35, 195, 24, 150, 5, 154, 7, 18, 128, 226, 235, 39, 178, 117
    .byte 9, 131, 44, 26, 27, 110, 90, 160, 82, 59, 214, 179, 41, 227, 47, 132
    .byte 83, 209, 0, 237, 32, 252, 177, 91, 106, 203, 190, 57, 74, 76, 88, 207
    .byte 208, 239, 170, 251, 67, 77, 51, 133, 69, 249, 2, 127, 80, 60, 159, 168
    .byte 81, 163, 64, 143, 146, 157, 56, 245, 188, 182, 218, 33, 16, 255, 243, 210
    .byte 205, 12, 19, 236, 95, 151, 68, 23, 196, 167, 126, 61, 100, 93, 25, 115
    .byte 96, 129, 79, 220, 34, 42, 144, 136, 70, 238, 184, 20, 222, 94, 11, 219
    .byte 224, 50, 58, 10, 73, 6, 36, 92, 194, 211, 172, 98, 145, 149, 228, 121
    .byte 231, 200, 55, 109, 141, 213, 78, 169, 108, 86, 244, 234, 101, 122, 174, 8
    .byte 186, 120, 37, 46, 28, 166, 180, 198, 232, 221, 116, 31, 75, 189, 139, 138
    .byte 112, 62, 181, 102, 72, 3, 246, 14, 97, 53, 87, 185, 134, 193, 29, 158
    .byte 225, 248, 152, 17, 105, 217, 142, 148, 155, 30, 135, 233, 206, 85, 40, 223
    .byte 140, 161, 137, 13, 191, 230, 66, 104, 65, 153, 45, 15, 176, 84, 187, 22
.section .text,"ax",@progbits

// ============================================================
// Bignum (limbs u64 little-endian) + Montgomery
// modctx: +0 mod ptr, +8 nlimbs, +16 minv, +24 R^2 mod m
// (R=2^(64*nlimbs); chamador reserva 24+8*nlimbs bytes)
// Valores em forma Montgomery ficam < m. nlimbs <= 64.
// ============================================================
tc_bn_zero:                         // x0=dst x1=n
    mov     x3, #0
1:  cmp     x3, x1
    b.ge    2f
    str     xzr, [x0, x3, lsl #3]
    add     x3, x3, #1
    b       1b
2:  ret

tc_bn_copy:                         // x0=dst x1=src x2=n
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    ldr     x4, [x1, x3, lsl #3]
    str     x4, [x0, x3, lsl #3]
    add     x3, x3, #1
    b       1b
2:  ret

tc_bn_iszero:                       // x0=a x1=n -> w0=1/0
    mov     x3, #0
    mov     x4, #0
1:  cmp     x3, x1
    b.ge    2f
    ldr     x5, [x0, x3, lsl #3]
    orr     x4, x4, x5
    add     x3, x3, #1
    b       1b
2:  cmp     x4, #0
    cset    w0, eq
    ret

tc_bn_cmp:                          // x0=a x1=b x2=n -> -1/0/1
    mov     x3, x2
1:  cbz     x3, 3f
    sub     x3, x3, #1
    ldr     x4, [x0, x3, lsl #3]
    ldr     x5, [x1, x3, lsl #3]
    cmp     x4, x5
    b.hi    2f
    b.lo    4f
    b       1b
2:  mov     w0, #1
    ret
4:  mov     w0, #-1
    ret
3:  mov     w0, #0
    ret

tc_bn_add:                          // x0=dst x1=a x2=b x3=n
    mov     x4, x3                  // restantes; -> w0=carry
    adds    xzr, xzr, xzr           // carry=0
1:  cbz     x4, 2f
    ldr     x6, [x1], #8
    ldr     x7, [x2], #8
    adcs    x6, x6, x7
    str     x6, [x0], #8
    sub     x4, x4, #1
    b       1b
2:  cset    w0, cs
    ret

tc_bn_sub:                          // x0=dst x1=a x2=b x3=n
    mov     x4, x3                  // -> w0=borrow (a<b)
    mov     x5, #-1
    adds    xzr, x5, #1             // carry=1 (sem borrow)
1:  cbz     x4, 2f
    ldr     x6, [x1], #8
    ldr     x7, [x2], #8
    sbcs    x6, x6, x7
    str     x6, [x0], #8
    sub     x4, x4, #1
    b       1b
2:  cset    w0, cc
    ret

tc_bn_select:                       // x0=dst x1=a x2=b
    mov     x5, #0                  // x3=mascara x4=n
1:  cmp     x5, x4                 // dst = mascara ? a : b
    b.ge    2f
    ldr     x6, [x1, x5, lsl #3]
    ldr     x7, [x2, x5, lsl #3]
    and     x6, x6, x3
    bic     x7, x7, x3
    orr     x6, x6, x7
    str     x6, [x0, x5, lsl #3]
    add     x5, x5, #1
    b       1b
2:  ret

// tc_bn_addmod: x0=dst x1=a x2=b x3=ctx (a,b < m)
// frame 576: regs[0..47] tmp[64..575]
tc_bn_addmod:
    sub     sp, sp, #576
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x3
    ldr     x3, [x20, #8]
    bl      tc_bn_add               // dst=a+b, w0=carry
    str     w0, [sp, #32]
    add     x0, sp, #64             // tmp = dst - m
    mov     x1, x19
    ldr     x2, [x20]
    ldr     x3, [x20, #8]
    bl      tc_bn_sub               // w0=borrow
    ldr     w9, [sp, #32]
    orr     w9, w9, w0              // carry ou borrow?
    // subtrair se carry=1 ou borrow=0: cond = carry | ~borrow
    ldr     w9, [sp, #32]
    eor     w0, w0, #1
    orr     w9, w9, w0
    neg     x3, x9                  // mascara
    mov     x0, x19
    add     x1, sp, #64
    mov     x2, x19
    ldr     x4, [x20, #8]
    bl      tc_bn_select
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #576
    ret

tc_bn_submod:                       // x0=dst x1=a x2=b x3=ctx
    sub     sp, sp, #576
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x3
    ldr     x3, [x20, #8]
    bl      tc_bn_sub               // dst=a-b w0=borrow
    str     w0, [sp, #32]
    add     x0, sp, #64             // tmp = dst + m
    mov     x1, x19
    ldr     x2, [x20]
    ldr     x3, [x20, #8]
    bl      tc_bn_add
    ldr     w9, [sp, #32]
    neg     x3, x9                  // mascara=borrow
    mov     x0, x19
    add     x1, sp, #64
    mov     x2, x19
    ldr     x4, [x20, #8]
    bl      tc_bn_select
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #576
    ret

tc_bn_negmod:                       // x0=dst x1=a x2=ctx
    sub     sp, sp, #576
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64             // zero[64]
    mov     x1, #64
    bl      tc_bn_zero
    mov     x0, x19
    add     x1, sp, #64
    mov     x2, x20
    mov     x3, x21
    bl      tc_bn_submod            // 0-a mod m
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #576
    ret

tc_bn_from_be:                      // x0=dst x1=n x2=src x3=len
    sub     sp, sp, #48
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x2
    mov     x21, x3
    mov     x22, x1
    mov     x1, x22
    bl      tc_bn_zero
    mov     x9, #0                  // i desde o fim
1:  cmp     x9, x21
    b.ge    9f
    sub     x10, x21, #1
    sub     x10, x10, x9
    ldrb    w11, [x20, x10]
    lsr     x12, x9, #3
    and     x13, x9, #7
    lsl     x13, x13, #3
    lsl     x11, x11, x13
    ldr     x14, [x19, x12, lsl #3]
    orr     x14, x14, x11
    str     x14, [x19, x12, lsl #3]
    add     x9, x9, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #48
    ret

tc_bn_to_be:                        // x0=dst x1=len x2=src x3=n
    mov     x9, #0
1:  cmp     x9, x1
    b.ge    9f
    sub     x10, x1, #1
    sub     x10, x10, x9            // posicao no dst
    lsr     x11, x9, #3
    cmp     x11, x3
    b.ge    2f
    ldr     x12, [x2, x11, lsl #3]
    and     x13, x9, #7
    lsl     x13, x13, #3
    lsr     x12, x12, x13
    b       3f
2:  mov     x12, #0
3:  strb    w12, [x0, x10]
    add     x9, x9, #1
    b       1b
9:  ret

tc_bn_from_le:                      // x0=dst x1=n x2=src x3=len
    sub     sp, sp, #48
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x2
    mov     x21, x3
    mov     x1, x1
    bl      tc_bn_zero
    mov     x9, #0
1:  cmp     x9, x21
    b.ge    9f
    ldrb    w11, [x20, x9]
    lsr     x12, x9, #3
    and     x13, x9, #7
    lsl     x13, x13, #3
    lsl     x11, x11, x13
    ldr     x14, [x19, x12, lsl #3]
    orr     x14, x14, x11
    str     x14, [x19, x12, lsl #3]
    add     x9, x9, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #48
    ret

tc_bn_to_le:                        // x0=dst x1=len x2=src x3=n
    mov     x9, #0
1:  cmp     x9, x1
    b.ge    9f
    lsr     x11, x9, #3
    cmp     x11, x3
    b.ge    2f
    ldr     x12, [x2, x11, lsl #3]
    and     x13, x9, #7
    lsl     x13, x13, #3
    lsr     x12, x12, x13
    b       3f
2:  mov     x12, #0
3:  strb    w12, [x0, x9]
    add     x9, x9, #1
    b       1b
9:  ret

// tc_mont_setup: x0=ctx x1=mod x2=n (mod impar)
tc_mont_setup:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    str     x1, [x19]
    str     x2, [x19, #8]
    ldr     x9, [x1]                // mod0
    mov     x10, #1                 // inv
    mov     w11, #6
1:  mul     x12, x9, x10
    mov     x13, #2
    sub     x13, x13, x12
    mul     x10, x10, x13
    sub     w11, w11, #1
    cbnz    w11, 1b
    neg     x10, x10
    str     x10, [x19, #16]         // minv = -mod^-1
    add     x0, x19, #24            // r2 = 1, dobrar 128n x
    ldr     x1, [x19, #8]
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [x19, #24]
    ldr     x20, [x19, #8]
    lsl     x20, x20, #7            // 128*n iteracoes
2:  cbz     x20, 9f
    add     x0, x19, #24
    mov     x1, x0
    mov     x2, x0
    mov     x3, x19
    bl      tc_bn_addmod
    sub     x20, x20, #1
    b       2b
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

// tc_mont_mul: x0=dst x1=a x2=b x3=ctx
// dst = a*b*R^-1 mod m (a,b < m). SOS escolar + reducao.
tc_mont_mul:
    sub     sp, sp, #96
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    ldr     x23, [x22, #8]          // n
    lsl     x24, x23, #4
    add     x24, x24, #32           // (2n+2)*8 arredondado
    and     x24, x24, #-16
    sub     sp, sp, x24             // t em [sp..]
    mov     x0, sp
    lsl     x1, x23, #1
    add     x1, x1, #2
    bl      tc_bn_zero
    mov     x25, #0                 // i
1:  cmp     x25, x23
    b.ge    5f
    ldr     x28, [x20, x25, lsl #3] // a[i]
    mov     x27, #0                 // carry
    mov     x26, #0                 // j
2:  cmp     x26, x23
    b.ge    3f
    ldr     x9, [x21, x26, lsl #3]  // b[j]
    mul     x10, x28, x9
    umulh   x11, x28, x9
    add     x12, x25, x26
    ldr     x13, [sp, x12, lsl #3]
    adds    x13, x13, x10
    adc     x11, x11, xzr
    adds    x13, x13, x27
    adc     x27, x11, xzr
    str     x13, [sp, x12, lsl #3]
    add     x26, x26, #1
    b       2b
3:  add     x12, x25, x23           // propagar carry
4:  cbz     x27, 41f
    ldr     x13, [sp, x12, lsl #3]
    adds    x13, x13, x27
    str     x13, [sp, x12, lsl #3]
    cset    x27, cs
    add     x12, x12, #1
    b       4b
41: add     x25, x25, #1
    b       1b
5:  mov     x25, #0                 // reducao
6:  cmp     x25, x23
    b.ge    10f
    ldr     x9, [sp, x25, lsl #3]
    ldr     x10, [x22, #16]
    mul     x28, x9, x10            // m = t[i]*minv
    mov     x27, #0
    mov     x26, #0
7:  cmp     x26, x23
    b.ge    8f
    ldr     x9, [x22]
    ldr     x9, [x9, x26, lsl #3]   // mod[j]
    mul     x10, x28, x9
    umulh   x11, x28, x9
    add     x12, x25, x26
    ldr     x13, [sp, x12, lsl #3]
    adds    x13, x13, x10
    adc     x11, x11, xzr
    adds    x13, x13, x27
    adc     x27, x11, xzr
    str     x13, [sp, x12, lsl #3]
    add     x26, x26, #1
    b       7b
8:  add     x12, x25, x23
81: cbz     x27, 82f
    ldr     x13, [sp, x12, lsl #3]
    adds    x13, x13, x27
    str     x13, [sp, x12, lsl #3]
    cset    x27, cs
    add     x12, x12, #1
    b       81b
82: add     x25, x25, #1
    b       6b
10: // resultado t[n..2n-1], t[2n] pode ser 1
    mov     x0, x19                 // dst = resultado - m
    add     x1, sp, x23, lsl #3
    ldr     x2, [x22]
    mov     x3, x23
    bl      tc_bn_sub               // w0=borrow
    lsl     x9, x23, #1
    ldr     x10, [sp, x9, lsl #3]   // t[2n]
    cmp     x10, #0
    cset    w10, ne
    eor     w0, w0, #1              // sem borrow
    orr     w9, w10, w0
    neg     x3, x9                  // mascara: usar dst
    mov     x0, x19
    mov     x1, x19
    add     x2, sp, x23, lsl #3
    mov     x4, x23
    bl      tc_bn_select
    add     sp, sp, x24
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #96
    ret

tc_mont_to:                         // x0=dst x1=a x2=ctx
    mov     x3, x2
    add     x2, x3, #24             // r2
    b       tc_mont_mul

tc_mont_from:                       // x0=dst x1=a x2=ctx
    sub     sp, sp, #576
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64             // um[64]
    mov     x1, #64
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [sp, #64]
    mov     x0, x19
    mov     x1, x20
    add     x2, sp, #64
    mov     x3, x21
    bl      tc_mont_mul
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #576
    ret

// tc_bn_powmod_mont: x0=dst x1=base_mont x2=exp x3=bits
//                    x4=ctx -> dst = base^exp (forma mont)
// frame 1152: regs[0..63] res[64..575] tmp[576..1087]
tc_bn_powmod_mont:
    sub     sp, sp, #1152
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3                 // bits
    mov     x23, x4                 // ctx
    add     x0, sp, #576            // tmp = 1
    mov     x1, #64
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [sp, #576]
    add     x0, sp, #64             // res = mont(1)
    add     x1, sp, #576
    mov     x2, x23
    bl      tc_mont_to
    sub     x24, x22, #1            // i = bits-1
1:  cmp     x24, #0
    b.lt    9f
    add     x0, sp, #64
    mov     x1, x0
    mov     x2, x0
    mov     x3, x23
    bl      tc_mont_mul             // res = res^2
    add     x0, sp, #576
    add     x1, sp, #64
    mov     x2, x20
    mov     x3, x23
    bl      tc_mont_mul             // tmp = res*base
    lsr     x9, x24, #6
    ldr     x10, [x21, x9, lsl #3]
    and     x11, x24, #63
    lsr     x10, x10, x11
    and     x10, x10, #1
    neg     x3, x10                 // mascara do bit
    add     x0, sp, #64
    add     x1, sp, #576
    mov     x2, x0
    ldr     x4, [x23, #8]
    bl      tc_bn_select
    sub     x24, x24, #1
    b       1b
9:  mov     x0, x19
    add     x1, sp, #64
    ldr     x2, [x23, #8]
    bl      tc_bn_copy
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1152
    ret

// tc_bn_invmod_mont: x0=dst x1=a_mont x2=ctx (m primo)
// frame 640: regs[0..63] exp[64..575]
tc_bn_invmod_mont:
    sub     sp, sp, #640
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64
    ldr     x1, [x21]
    ldr     x2, [x21, #8]
    bl      tc_bn_copy              // exp = m
    add     x9, sp, #64             // exp -= 2
    ldr     x10, [x9]
    subs    x10, x10, #2
    str     x10, [x9]
    mov     x11, #1
1:  b.cs    2f
    ldr     x10, [x9, x11, lsl #3]
    subs    x10, x10, #1
    str     x10, [x9, x11, lsl #3]
    add     x11, x11, #1
    b       1b
2:  mov     x0, x19
    mov     x1, x20
    add     x2, sp, #64
    ldr     x3, [x21, #8]
    lsl     x3, x3, #6              // bits = 64*n
    mov     x4, x21
    bl      tc_bn_powmod_mont
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #640
    ret

// ============================================================
// Curvas NIST P-256/P-384 (a=-3), Jacobiano, forma Montgomery
// params 256 B: +0 nlimbs +8 coord_bytes +16 p[6] +64 b[6]
//               +112 gx[6] +160 gy[6] +208 ordem[6]
// ecctx 160 B: pctx[0..71] nctx[72..143] params[144] n[152]
// ponto 144 B: X[0..47] Y[48..95] Z[96..143] (6 limbs cada,
// zeros alem de nlimbs)
// ============================================================
tc_fe_add:
    b       tc_bn_addmod
tc_fe_sub:
    b       tc_bn_submod
tc_fe_mul:
    b       tc_mont_mul
tc_fe_neg:
    b       tc_bn_negmod
tc_fe_inv:
    b       tc_bn_invmod_mont
tc_fe_from:
    b       tc_mont_to
tc_fe_to:
    b       tc_mont_from

// tc_fe_small: x0=dst x1=valor pequeno x2=ec
tc_fe_small:
    sub     sp, sp, #48
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x1, #6
    bl      tc_bn_zero
    str     x20, [x19]
    mov     x0, x19
    mov     x1, x19
    mov     x2, x21
    bl      tc_mont_to
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #48
    ret

tc_ec_setup:                        // x0=ecctx x1=params
    sub     sp, sp, #48
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    str     x20, [x19, #144]
    ldr     x9, [x20]
    str     x9, [x19, #152]
    mov     x0, x19                 // pctx
    add     x1, x20, #16
    ldr     x2, [x20]
    bl      tc_mont_setup
    add     x0, x19, #72            // nctx
    add     x1, x20, #208
    ldr     x2, [x20]
    bl      tc_mont_setup
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #48
    ret

// tc_ec_dbl: x0=dst x1=P x2=ec (dbl-2009-l, a=-3)
// frame 448: regs[0..63] delta64 gamma112 beta160 alpha208
//            t1 256 t2 304 x3v352 mascara_inf400
tc_ec_dbl:
    sub     sp, sp, #448
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, x20, #96            // Z==0?
    ldr     x1, [x21, #152]
    bl      tc_bn_iszero
    neg     x9, x0
    str     x9, [sp, #400]
    add     x0, sp, #64             // delta=Z^2
    add     x1, x20, #96
    mov     x2, x1
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #112            // gamma=Y^2
    add     x1, x20, #48
    mov     x2, x1
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #160            // beta=X*gamma
    mov     x1, x20
    add     x2, sp, #112
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #256            // t1=X-delta
    mov     x1, x20
    add     x2, sp, #64
    mov     x3, x21
    bl      tc_fe_sub
    add     x0, sp, #304            // t2=X+delta
    mov     x1, x20
    add     x2, sp, #64
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #208            // alpha=t1*t2
    add     x1, sp, #256
    add     x2, sp, #304
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #256            // t1=2*alpha
    add     x1, sp, #208
    mov     x2, x1
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #208            // alpha=3*alpha
    add     x1, sp, #256
    add     x2, sp, #208
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #256            // t1=alpha^2
    add     x1, sp, #208
    mov     x2, x1
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #304            // t2=2*beta
    add     x1, sp, #160
    mov     x2, x1
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #304            // t2=4*beta
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #304            // t2=8*beta
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #352            // x3v=t1-t2
    add     x1, sp, #256
    add     x2, sp, #304
    mov     x3, x21
    bl      tc_fe_sub
    add     x0, sp, #256            // t1=Y+Z
    add     x1, x20, #48
    add     x2, x20, #96
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #256            // t1=t1^2
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #256            // t1-=gamma
    mov     x1, x0
    add     x2, sp, #112
    mov     x3, x21
    bl      tc_fe_sub
    add     x0, sp, #256            // t1-=delta = Z3
    mov     x1, x0
    add     x2, sp, #64
    mov     x3, x21
    bl      tc_fe_sub
    add     x0, x19, #96            // dst.Z=Z3
    add     x1, sp, #256
    ldr     x2, [x21, #152]
    bl      tc_bn_copy
    add     x0, sp, #256            // t1=2*beta
    add     x1, sp, #160
    mov     x2, x1
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #256            // t1=4*beta
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #256            // t1=4beta-x3v
    mov     x1, x0
    add     x2, sp, #352
    mov     x3, x21
    bl      tc_fe_sub
    add     x0, sp, #256            // t1=alpha*t1
    mov     x1, x0
    add     x2, sp, #208
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #304            // t2=gamma^2
    add     x1, sp, #112
    mov     x2, x1
    mov     x3, x21
    bl      tc_fe_mul
    add     x0, sp, #304            // t2=2*t2
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_fe_add
    add     x0, sp, #304
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_fe_add                // 4*
    add     x0, sp, #304
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_fe_add                // 8*gamma^2
    add     x0, x19, #48            // dst.Y=t1-t2
    add     x1, sp, #256
    add     x2, sp, #304
    mov     x3, x21
    bl      tc_fe_sub
    mov     x0, x19                 // dst.X=x3v
    add     x1, sp, #352
    ldr     x2, [x21, #152]
    bl      tc_bn_copy
    // se entrada era infinito: dst=(0,1,0) forma mont
    add     x0, sp, #256            // t1=0
    mov     x1, #6
    bl      tc_bn_zero
    add     x0, sp, #304            // t2=mont(1)
    mov     x1, #1
    mov     x2, x21
    bl      tc_fe_small
    ldr     x3, [sp, #400]
    mov     x0, x19
    add     x1, sp, #256
    mov     x2, x19
    ldr     x4, [x21, #152]
    bl      tc_bn_select
    ldr     x3, [sp, #400]
    add     x0, x19, #48
    add     x1, sp, #304
    mov     x2, x0
    ldr     x4, [x21, #152]
    bl      tc_bn_select
    ldr     x3, [sp, #400]
    add     x0, x19, #96
    add     x1, sp, #256
    mov     x2, x0
    ldr     x4, [x21, #152]
    bl      tc_bn_select
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #448
    ret

// tc_ec_add: x0=dst x1=P x2=Q x3=ec (completa por selecoes)
// frame 1152: regs[0..63] G64 D208 INF352
//   Z1Z1 496 Z2Z2 544 U1 592 U2 640 S1 688 S2 736 H784
//   I832 J880 r928 V976 t1 1024 t2 1072 slots1120..
tc_ec_add:
    sub     sp, sp, #1152
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, sp, #64             // zerar G,D,INF
    mov     x1, #54                 // 3 pontos * 18 limbs
    bl      tc_bn_zero
    add     x0, sp, #208            // D=2P
    mov     x1, x20
    mov     x2, x22
    bl      tc_ec_dbl
    add     x0, sp, #496            // Z1Z1
    add     x1, x20, #96
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #544            // Z2Z2
    add     x1, x21, #96
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #592            // U1=X1*Z2Z2
    mov     x1, x20
    add     x2, sp, #544
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #640            // U2=X2*Z1Z1
    mov     x1, x21
    add     x2, sp, #496
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1024           // t1=Z2*Z2Z2
    add     x1, x21, #96
    add     x2, sp, #544
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #688            // S1=Y1*t1
    add     x1, x20, #48
    add     x2, sp, #1024
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1024           // t1=Z1*Z1Z1
    add     x1, x20, #96
    add     x2, sp, #496
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #736            // S2=Y2*t1
    add     x1, x21, #48
    add     x2, sp, #1024
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #784            // H=U2-U1
    add     x1, sp, #640
    add     x2, sp, #592
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1024           // t1=2H
    add     x1, sp, #784
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_add
    add     x0, sp, #832            // I=t1^2
    add     x1, sp, #1024
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #880            // J=H*I
    add     x1, sp, #784
    add     x2, sp, #832
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1024           // t1=S2-S1
    add     x1, sp, #736
    add     x2, sp, #688
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #928            // r=2*t1
    add     x1, sp, #1024
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_add
    add     x0, sp, #976            // V=U1*I
    add     x1, sp, #592
    add     x2, sp, #832
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1024           // t1=r^2
    add     x1, sp, #928
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1024           // t1-=J
    mov     x1, x0
    add     x2, sp, #880
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1072           // t2=2V
    add     x1, sp, #976
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_add
    add     x0, sp, #64             // G.X=t1-t2
    add     x1, sp, #1024
    add     x2, sp, #1072
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1024           // t1=V-G.X
    add     x1, sp, #976
    add     x2, sp, #64
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1024           // t1=r*t1
    mov     x1, x0
    add     x2, sp, #928
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1072           // t2=S1*J
    add     x1, sp, #688
    add     x2, sp, #880
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1072           // t2=2*t2
    mov     x1, x0
    mov     x2, x0
    mov     x3, x22
    bl      tc_fe_add
    add     x0, sp, #112            // G.Y=t1-t2
    add     x1, sp, #1024
    add     x2, sp, #1072
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1024           // t1=Z1+Z2
    add     x1, x20, #96
    add     x2, x21, #96
    mov     x3, x22
    bl      tc_fe_add
    add     x0, sp, #1024           // t1=t1^2
    mov     x1, x0
    mov     x2, x0
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #1024           // t1-=Z1Z1
    mov     x1, x0
    add     x2, sp, #496
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1024           // t1-=Z2Z2
    mov     x1, x0
    add     x2, sp, #544
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #160            // G.Z=t1*H
    add     x1, sp, #1024
    add     x2, sp, #784
    mov     x3, x22
    bl      tc_fe_mul
    // INF=(0,mont(1),0)
    add     x0, sp, #400
    mov     x1, #1
    mov     x2, x22
    bl      tc_fe_small
    // mascaras
    add     x0, sp, #1024           // t1=U1-U2
    add     x1, sp, #592
    add     x2, sp, #640
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1024
    ldr     x1, [x22, #152]
    bl      tc_bn_iszero
    str     x0, [sp, #1120]         // eq_x
    add     x0, sp, #1024           // t1=S1-S2
    add     x1, sp, #688
    add     x2, sp, #736
    mov     x3, x22
    bl      tc_fe_sub
    add     x0, sp, #1024
    ldr     x1, [x22, #152]
    bl      tc_bn_iszero
    str     x0, [sp, #1128]         // eq_y
    add     x0, x20, #96
    ldr     x1, [x22, #152]
    bl      tc_bn_iszero
    str     x0, [sp, #1136]         // p_inf
    add     x0, x21, #96
    ldr     x1, [x22, #152]
    bl      tc_bn_iszero
    str     x0, [sp, #1144]         // q_inf
    // dst=G; selecoes por ordem de prioridade crescente
    mov     x0, x19
    add     x1, sp, #64
    mov     x2, #18
    bl      tc_bn_copy
    ldr     x9, [sp, #1120]
    ldr     x10, [sp, #1128]
    and     x9, x9, x10             // eq_x & eq_y -> D
    neg     x3, x9
    mov     x0, x19
    add     x1, sp, #208
    mov     x2, x19
    mov     x4, #18
    bl      tc_bn_select
    ldr     x9, [sp, #1120]
    ldr     x10, [sp, #1128]
    eor     x10, x10, #1
    and     x9, x9, x10             // eq_x & !eq_y -> INF
    neg     x3, x9
    mov     x0, x19
    add     x1, sp, #352
    mov     x2, x19
    mov     x4, #18
    bl      tc_bn_select
    ldr     x9, [sp, #1144]         // q_inf -> P
    neg     x3, x9
    mov     x0, x19
    mov     x1, x20
    mov     x2, x19
    mov     x4, #18
    bl      tc_bn_select
    ldr     x9, [sp, #1136]         // p_inf -> Q
    neg     x3, x9
    mov     x0, x19
    mov     x1, x21
    mov     x2, x19
    mov     x4, #18
    bl      tc_bn_select
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1152
    ret

// tc_ec_scalarmul: x0=dst x1=escalar(limbs) x2=P x3=ec
// frame 384: regs[0..63] R64 T208
tc_ec_scalarmul:
    sub     sp, sp, #384
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, sp, #64             // R=inf
    mov     x1, #18
    bl      tc_bn_zero
    add     x0, sp, #112
    mov     x1, #1
    mov     x2, x22
    bl      tc_fe_small
    ldr     x9, [x22, #144]
    ldr     x23, [x9, #8]
    lsl     x23, x23, #3
    sub     x23, x23, #1            // i=bits-1
1:  cmp     x23, #0
    b.lt    9f
    add     x0, sp, #64             // R=2R
    mov     x1, x0
    mov     x2, x22
    bl      tc_ec_dbl
    add     x0, sp, #208            // T=R+P
    add     x1, sp, #64
    mov     x2, x21
    mov     x3, x22
    bl      tc_ec_add
    lsr     x9, x23, #6
    ldr     x10, [x20, x9, lsl #3]
    and     x11, x23, #63
    lsr     x10, x10, x11
    and     x10, x10, #1
    neg     x3, x10
    add     x0, sp, #64
    add     x1, sp, #208
    mov     x2, x0
    mov     x4, #18
    bl      tc_bn_select
    sub     x23, x23, #1
    b       1b
9:  mov     x0, x19
    add     x1, sp, #64
    mov     x2, #18
    bl      tc_bn_copy
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret

// tc_ec_to_affine: x0=x_out x1=y_out x2=P x3=ec -> w0
// frame 320: regs[0..63] zinv64 zinv2 112 zinv3 160 t208
tc_ec_to_affine:
    sub     sp, sp, #320
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, x21, #96
    ldr     x1, [x22, #152]
    bl      tc_bn_iszero
    cbnz    w0, 90f
    add     x0, sp, #64             // zinv
    add     x1, x21, #96
    mov     x2, x22
    bl      tc_fe_inv
    add     x0, sp, #112            // zinv2
    add     x1, sp, #64
    mov     x2, x1
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #160            // zinv3
    add     x1, sp, #112
    add     x2, sp, #64
    mov     x3, x22
    bl      tc_fe_mul
    add     x0, sp, #208            // t=X*zinv2
    mov     x1, x21
    add     x2, sp, #112
    mov     x3, x22
    bl      tc_fe_mul
    mov     x0, x19
    add     x1, sp, #208
    mov     x2, x22
    bl      tc_fe_to
    add     x0, sp, #208            // t=Y*zinv3
    add     x1, x21, #48
    add     x2, sp, #160
    mov     x3, x22
    bl      tc_fe_mul
    mov     x0, x20
    add     x1, sp, #208
    mov     x2, x22
    bl      tc_fe_to
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #320
    ret

// tc_ec_from_affine: x0=dst x1=x x2=y x3=ec (limbs normais)
tc_ec_from_affine:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x1, #18
    bl      tc_bn_zero
    mov     x0, x19
    mov     x1, x20
    mov     x2, x22
    bl      tc_fe_from
    add     x0, x19, #48
    mov     x1, x21
    mov     x2, x22
    bl      tc_fe_from
    add     x0, x19, #96
    mov     x1, #1
    mov     x2, x22
    bl      tc_fe_small
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

// tc_ec_validate: x0=pub bytes x1=ec x2=ponto_out -> w0
// frame 448: regs[0..63] x64 y112 lhs160 rhs208 t256 t2 304
tc_ec_validate:
    sub     sp, sp, #448
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldrb    w9, [x19]
    cmp     w9, #4
    b.ne    90f
    ldr     x9, [x20, #144]
    ldr     x10, [x9, #8]           // coord
    add     x0, sp, #64
    mov     x1, #6
    add     x2, x19, #1
    mov     x3, x10
    bl      tc_bn_from_be
    ldr     x9, [x20, #144]
    ldr     x10, [x9, #8]
    add     x0, sp, #112
    mov     x1, #6
    add     x2, x19, #1
    add     x2, x2, x10
    mov     x3, x10
    bl      tc_bn_from_be
    ldr     x9, [x20, #144]         // x<p, y<p
    add     x0, sp, #64
    add     x1, x9, #16
    mov     x2, #6
    bl      tc_bn_cmp
    cmp     w0, #0
    b.ge    90f
    ldr     x9, [x20, #144]
    add     x0, sp, #112
    add     x1, x9, #16
    mov     x2, #6
    bl      tc_bn_cmp
    cmp     w0, #0
    b.ge    90f
    mov     x0, x21                 // ponto mont
    add     x1, sp, #64
    add     x2, sp, #112
    mov     x3, x20
    bl      tc_ec_from_affine
    add     x0, sp, #160            // lhs=Y^2
    add     x1, x21, #48
    mov     x2, x1
    mov     x3, x20
    bl      tc_fe_mul
    add     x0, sp, #256            // t=X^2
    mov     x1, x21
    mov     x2, x1
    mov     x3, x20
    bl      tc_fe_mul
    add     x0, sp, #256            // t=X^3
    mov     x1, x0
    mov     x2, x21
    mov     x3, x20
    bl      tc_fe_mul
    add     x0, sp, #304            // t2=2X
    mov     x1, x21
    mov     x2, x1
    mov     x3, x20
    bl      tc_fe_add
    add     x0, sp, #304            // t2=3X
    mov     x1, x0
    mov     x2, x21
    mov     x3, x20
    bl      tc_fe_add
    add     x0, sp, #208            // rhs=t-t2
    add     x1, sp, #256
    add     x2, sp, #304
    mov     x3, x20
    bl      tc_fe_sub
    ldr     x9, [x20, #144]         // t=mont(b)
    add     x0, sp, #256
    add     x1, x9, #64
    mov     x2, x20
    bl      tc_fe_from
    add     x0, sp, #208            // rhs+=b
    mov     x1, x0
    add     x2, sp, #256
    mov     x3, x20
    bl      tc_fe_add
    add     x0, sp, #256            // t=lhs-rhs
    add     x1, sp, #160
    add     x2, sp, #208
    mov     x3, x20
    bl      tc_fe_sub
    add     x0, sp, #256
    ldr     x1, [x20, #152]
    bl      tc_bn_iszero
    cbz     w0, 90f
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #448
    ret

tc_ec_scalar_ok:                    // x0=escalar x1=ec -> w0
    sub     sp, sp, #48
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x1, #6
    bl      tc_bn_iszero
    cbnz    w0, 90f
    ldr     x9, [x20, #144]
    mov     x0, x19
    add     x1, x9, #208
    mov     x2, #6
    bl      tc_bn_cmp
    cmp     w0, #0
    b.ge    90f
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #48
    ret

tc_ec_generator:                    // x0=dst x1=ec
    sub     sp, sp, #48
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    ldr     x9, [x20, #144]
    mov     x0, x19
    add     x1, x9, #112
    add     x2, x9, #160
    mov     x3, x20
    bl      tc_ec_from_affine
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #48
    ret

// tc_ec_public: x0=params x1=priv x2=saida -> w0
// frame 768: regs[0..63] ec64 scalar224 G272 P416 ax560 ay608
tc_ec_public:
    sub     sp, sp, #768
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64
    mov     x1, x19
    bl      tc_ec_setup
    ldr     x10, [x19, #8]
    add     x0, sp, #224
    mov     x1, #6
    mov     x2, x20
    mov     x3, x10
    bl      tc_bn_from_be
    add     x0, sp, #224
    add     x1, sp, #64
    bl      tc_ec_scalar_ok
    cbnz    w0, 90f
    add     x0, sp, #272
    add     x1, sp, #64
    bl      tc_ec_generator
    add     x0, sp, #416
    add     x1, sp, #224
    add     x2, sp, #272
    add     x3, sp, #64
    bl      tc_ec_scalarmul
    add     x0, sp, #560
    mov     x1, #12
    bl      tc_bn_zero               // ax, ay
    add     x0, sp, #560
    add     x1, sp, #608
    add     x2, sp, #416
    add     x3, sp, #64
    bl      tc_ec_to_affine
    cbnz    w0, 90f
    mov     w9, #4
    strb    w9, [x21]
    ldr     x10, [x19, #8]
    add     x0, x21, #1
    mov     x1, x10
    add     x2, sp, #560
    mov     x3, #6
    bl      tc_bn_to_be
    ldr     x10, [x19, #8]
    add     x0, x21, #1
    add     x0, x0, x10
    mov     x1, x10
    add     x2, sp, #608
    mov     x3, #6
    bl      tc_bn_to_be
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret

// tc_ec_ecdh: x0=params x1=priv x2=par x3=saida -> w0
tc_ec_ecdh:
    sub     sp, sp, #768
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, sp, #64
    mov     x1, x19
    bl      tc_ec_setup
    ldr     x10, [x19, #8]
    add     x0, sp, #224
    mov     x1, #6
    mov     x2, x20
    mov     x3, x10
    bl      tc_bn_from_be
    add     x0, sp, #224
    add     x1, sp, #64
    bl      tc_ec_scalar_ok
    cbnz    w0, 90f
    mov     x0, x21
    add     x1, sp, #64
    add     x2, sp, #272
    bl      tc_ec_validate
    cbnz    w0, 90f
    add     x0, sp, #416
    add     x1, sp, #224
    add     x2, sp, #272
    add     x3, sp, #64
    bl      tc_ec_scalarmul
    add     x0, sp, #560
    mov     x1, #12
    bl      tc_bn_zero
    add     x0, sp, #560
    add     x1, sp, #608
    add     x2, sp, #416
    add     x3, sp, #64
    bl      tc_ec_to_affine
    cbnz    w0, 90f
    ldr     x10, [x19, #8]
    mov     x0, x22
    mov     x1, x10
    add     x2, sp, #560
    mov     x3, #6
    bl      tc_bn_to_be
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret

p256_public:
tls_p256_public:
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p256_params
    add     x0, x0, :lo12:tc_p256_params
    b       tc_ec_public
p384_public:
tls_p384_public:
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p384_params
    add     x0, x0, :lo12:tc_p384_params
    b       tc_ec_public
p256_ecdh:
tls_p256_ecdh:
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p256_params
    add     x0, x0, :lo12:tc_p256_params
    b       tc_ec_ecdh
p384_ecdh:
tls_p384_ecdh:
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p384_params
    add     x0, x0, :lo12:tc_p384_params
    b       tc_ec_ecdh

// tc_mod_reduce_once: x0=valor x1=ec (valor < 2*ordem)
// se valor>=ordem: valor-=ordem (selecao constante)
tc_mod_reduce_once:
    sub     sp, sp, #128
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    add     x0, sp, #64             // tmp
    mov     x1, x19
    ldr     x9, [x20, #144]
    add     x2, x9, #208
    mov     x3, #6
    bl      tc_bn_sub               // borrow se valor<ordem
    eor     w0, w0, #1
    neg     x3, x0
    mov     x0, x19
    add     x1, sp, #64
    mov     x2, x19
    mov     x4, #6
    bl      tc_bn_select
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #128
    ret

// tc_ecdsa_verify: x0=params x1=pub x2=digest x3=dlen
//                  x4=r x5=s -> w0
// frame 1408: regs[0..95] ec96 Q256 G400 P1 544 P2 688
//   r832 s880 e928 w976 u1 1024 u2 1072 ax1120 ay1168
//   t1216 t2 1264
tc_ecdsa_verify:
    sub     sp, sp, #1408
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // params
    mov     x20, x1                 // pub
    mov     x21, x2                 // digest
    mov     x22, x3                 // dlen
    mov     x23, x4                 // r bytes
    mov     x24, x5                 // s bytes
    add     x0, sp, #96
    mov     x1, x19
    bl      tc_ec_setup
    mov     x0, x20
    add     x1, sp, #96
    add     x2, sp, #256
    bl      tc_ec_validate
    cbnz    w0, 90f
    ldr     x10, [x19, #8]
    add     x0, sp, #832
    mov     x1, #6
    mov     x2, x23
    mov     x3, x10
    bl      tc_bn_from_be
    ldr     x10, [x19, #8]
    add     x0, sp, #880
    mov     x1, #6
    mov     x2, x24
    mov     x3, x10
    bl      tc_bn_from_be
    add     x0, sp, #832
    add     x1, sp, #96
    bl      tc_ec_scalar_ok
    cbnz    w0, 90f
    add     x0, sp, #880
    add     x1, sp, #96
    bl      tc_ec_scalar_ok
    cbnz    w0, 90f
    // e = digest truncado a coord bytes
    ldr     x10, [x19, #8]
    cmp     x22, x10
    csel    x10, x10, x22, hi       // take=min(dlen,coord)
    add     x0, sp, #928
    mov     x1, #6
    mov     x2, x21
    mov     x3, x10
    bl      tc_bn_from_be
    add     x0, sp, #928
    add     x1, sp, #96
    bl      tc_mod_reduce_once
    // w = s^-1 mod ordem (mont nctx em ec+72)
    add     x0, sp, #976            // w=mont(s)
    add     x1, sp, #880
    add     x2, sp, #96
    add     x2, x2, #72
    bl      tc_mont_to
    add     x0, sp, #976            // w=s^-1 mont
    mov     x1, x0
    add     x2, sp, #96
    add     x2, x2, #72
    bl      tc_bn_invmod_mont
    // u1 = e*w mod ordem
    add     x0, sp, #1216           // t=mont(e)
    add     x1, sp, #928
    add     x2, sp, #96
    add     x2, x2, #72
    bl      tc_mont_to
    add     x0, sp, #1024           // u1 mont
    add     x1, sp, #1216
    add     x2, sp, #976
    add     x3, sp, #96
    add     x3, x3, #72
    bl      tc_mont_mul
    add     x0, sp, #1024           // u1 normal
    mov     x1, x0
    add     x2, sp, #96
    add     x2, x2, #72
    bl      tc_mont_from
    // u2 = r*w
    add     x0, sp, #1216
    add     x1, sp, #832
    add     x2, sp, #96
    add     x2, x2, #72
    bl      tc_mont_to
    add     x0, sp, #1072
    add     x1, sp, #1216
    add     x2, sp, #976
    add     x3, sp, #96
    add     x3, x3, #72
    bl      tc_mont_mul
    add     x0, sp, #1072
    mov     x1, x0
    add     x2, sp, #96
    add     x2, x2, #72
    bl      tc_mont_from
    add     x0, sp, #400            // G
    add     x1, sp, #96
    bl      tc_ec_generator
    add     x0, sp, #544            // P1=u1*G
    add     x1, sp, #1024
    add     x2, sp, #400
    add     x3, sp, #96
    bl      tc_ec_scalarmul
    add     x0, sp, #688            // P2=u2*Q
    add     x1, sp, #1072
    add     x2, sp, #256
    add     x3, sp, #96
    bl      tc_ec_scalarmul
    add     x0, sp, #544            // P1+=P2
    mov     x1, x0
    add     x2, sp, #688
    add     x3, sp, #96
    bl      tc_ec_add
    add     x0, sp, #1120
    mov     x1, #12
    bl      tc_bn_zero
    add     x0, sp, #1120
    add     x1, sp, #1168
    add     x2, sp, #544
    add     x3, sp, #96
    bl      tc_ec_to_affine
    cbnz    w0, 90f
    add     x0, sp, #1120           // ax mod ordem
    add     x1, sp, #96
    bl      tc_mod_reduce_once
    add     x0, sp, #1216           // t=ax-r
    add     x1, sp, #1120
    add     x2, sp, #832
    mov     x3, #6
    bl      tc_bn_sub
    add     x0, sp, #1216
    mov     x1, #6
    bl      tc_bn_iszero
    cbz     w0, 90f
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1408
    ret

ecdsa_p256_verify:
tls_ecdsa_p256_verify:
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p256_params
    add     x0, x0, :lo12:tc_p256_params
    b       tc_ecdsa_verify
ecdsa_p384_verify:
tls_ecdsa_p384_verify:
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p384_params
    add     x0, x0, :lo12:tc_p384_params
    b       tc_ecdsa_verify

// tc_der_int: x0=der x1=pos x2=derlen x3=coord x4=saida coord
// -> x0=nova pos ou -1. Estrito DER (minimo, positivo).
tc_der_int:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1                 // pos
    mov     x21, x2                 // derlen
    mov     x22, x3                 // coord
    mov     x23, x4                 // saida
    add     x9, x20, #2
    cmp     x9, x21
    b.hi    90f
    ldrb    w9, [x19, x20]
    cmp     w9, #2
    b.ne    90f
    add     x9, x20, #1
    ldrb    w10, [x19, x9]          // len
    cbz     w10, 90f
    tst     w10, #0x80
    b.ne    90f                     // so forma curta
    add     x11, x20, #2            // inicio valor
    add     x12, x11, x10           // fim
    cmp     x12, x21
    b.hi    90f
    ldrb    w13, [x19, x11]
    tst     w13, #0x80
    b.ne    90f                     // negativo
    cbnz    w13, 1f
    // zero a esquerda: so se necessario e len>1
    cmp     w10, #1
    b.eq    90f                     // valor zero
    add     x14, x11, #1
    ldrb    w14, [x19, x14]
    tst     w14, #0x80
    b.eq    90f                     // nao minimo
    add     x11, x11, #1
    sub     w10, w10, #1
1:  cmp     x10, x22
    b.hi    90f
    mov     x0, x23                 // zerar saida
    mov     x1, x22
    bl      tc_bzero
    sub     x9, x22, x10            // offset
    add     x0, x23, x9
    add     x1, x19, x11
    mov     x2, x10
    bl      tc_memcpy
    mov     x0, x12
    b       91f
90: mov     x0, #-1
91: ldr     x30, [sp, #32]
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

// tc_ecdsa_verify_der: x0=params x1=pub x2=digest x3=dlen
//                      x4=der x5=derlen -> w0
// frame 256: regs[0..63] r64 s112 (48 cada)
tc_ecdsa_verify_der:
    sub     sp, sp, #256
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x24, x5
    cmp     x24, #8
    b.lo    90f
    ldrb    w9, [x23]
    cmp     w9, #0x30
    b.ne    90f
    ldrb    w10, [x23, #1]
    cmp     w10, #0x81
    b.eq    1f
    tst     w10, #0x80
    b.ne    90f
    add     x11, x10, #2            // total
    mov     x12, #2                 // pos
    b       2f
1:  ldrb    w10, [x23, #2]
    add     x11, x10, #3
    mov     x12, #3
2:  cmp     x11, x24
    b.ne    90f
    ldr     x13, [x19, #8]          // coord
    mov     x0, x23
    mov     x1, x12
    mov     x2, x24
    mov     x3, x13
    add     x4, sp, #64
    bl      tc_der_int
    cmp     x0, #0
    b.lt    90f
    ldr     x13, [x19, #8]
    mov     x1, x0
    mov     x0, x23
    mov     x2, x24
    mov     x3, x13
    add     x4, sp, #112
    bl      tc_der_int
    cmp     x0, x24
    b.ne    90f
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    mov     x3, x22
    add     x4, sp, #64
    add     x5, sp, #112
    bl      tc_ecdsa_verify
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #256
    ret

ecdsa_p256_verify_der:
tls_ecdsa_p256_verify_der:
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p256_params
    add     x0, x0, :lo12:tc_p256_params
    b       tc_ecdsa_verify_der
ecdsa_p384_verify_der:
tls_ecdsa_p384_verify_der:
    mov     x5, x4
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    adrp    x0, tc_p384_params
    add     x0, x0, :lo12:tc_p384_params
    b       tc_ecdsa_verify_der

.section .rodata,"a",@progbits
.align 3
tc_p256_params:
    .quad 4, 32
    .quad 0xffffffffffffffff, 0xffffffff, 0x0, 0xffffffff00000001, 0x0, 0x0
    .quad 0x3bce3c3e27d2604b, 0x651d06b0cc53b0f6, 0xb3ebbd55769886bc, 0x5ac635d8aa3a93e7, 0x0, 0x0
    .quad 0xf4a13945d898c296, 0x77037d812deb33a0, 0xf8bce6e563a440f2, 0x6b17d1f2e12c4247, 0x0, 0x0
    .quad 0xcbb6406837bf51f5, 0x2bce33576b315ece, 0x8ee7eb4a7c0f9e16, 0x4fe342e2fe1a7f9b, 0x0, 0x0
    .quad 0xf3b9cac2fc632551, 0xbce6faada7179e84, 0xffffffffffffffff, 0xffffffff00000000, 0x0, 0x0
tc_p384_params:
    .quad 6, 48
    .quad 0xffffffff, 0xffffffff00000000, 0xfffffffffffffffe, 0xffffffffffffffff, 0xffffffffffffffff, 0xffffffffffffffff
    .quad 0x2a85c8edd3ec2aef, 0xc656398d8a2ed19d, 0x314088f5013875a, 0x181d9c6efe814112, 0x988e056be3f82d19, 0xb3312fa7e23ee7e4
    .quad 0x3a545e3872760ab7, 0x5502f25dbf55296c, 0x59f741e082542a38, 0x6e1d3b628ba79b98, 0x8eb1c71ef320ad74, 0xaa87ca22be8b0537
    .quad 0x7a431d7c90ea0e5f, 0xa60b1ce1d7e819d, 0xe9da3113b5f0b8c0, 0xf8f41dbd289a147c, 0x5d9e98bf9292dc29, 0x3617de4a96262c6f
    .quad 0xecec196accc52973, 0x581a0db248b0a77a, 0xc7634d81f4372ddf, 0xffffffffffffffff, 0xffffffffffffffff, 0xffffffffffffffff
.section .text,"ax",@progbits

// ============================================================
// RSA verificacao (PKCS#1 v1.5 e PSS, MGF1 mesmo hash)
// ============================================================
// tc_rsa_pow: x0=n x1=nlen x2=e x3=elen x4=sig x5=em_saida
// -> w0. frame 2304: regs[0..95] mod96 sig608 e1120
//    ctx1184(536) res1720(512)
tc_rsa_pow:
    sub     sp, sp, #2304
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x24, x5
    cmp     x20, #256
    b.lo    90f
    cmp     x20, #512
    b.hi    90f
    cmp     x22, #1
    b.lo    90f
    cmp     x22, #8
    b.hi    90f
    sub     x9, x20, #1
    ldrb    w10, [x19, x9]
    tst     w10, #1
    b.eq    90f                     // n par
    sub     x9, x22, #1
    ldrb    w10, [x21, x9]
    tst     w10, #1
    b.eq    90f                     // e par
    // e >= 3 e valor/bits de e
    mov     x9, #0                  // valor e
    mov     x11, #0
1:  cmp     x11, x22
    b.ge    2f
    ldrb    w12, [x21, x11]
    lsl     x9, x9, #8
    orr     x9, x9, x12
    add     x11, x11, #1
    b       1b
2:  cmp     x9, #3
    b.lo    90f
    str     x9, [sp, #56]           // valor e
    clz     x10, x9
    mov     x11, #64
    sub     x10, x11, x10
    str     x10, [sp, #64]          // bits e
    // sig < n (mesmo comprimento, lexicografico)
    mov     x9, #0
3:  cmp     x9, x20
    b.ge    90f                     // sig == n
    ldrb    w10, [x23, x9]
    ldrb    w11, [x19, x9]
    cmp     w10, w11
    b.hi    90f
    b.lo    4f
    add     x9, x9, #1
    b       3b
4:  add     x9, x20, #7
    lsr     x9, x9, #3
    str     x9, [sp, #72]           // nlimbs
    add     x0, sp, #96
    mov     x1, x9
    mov     x2, x19
    mov     x3, x20
    bl      tc_bn_from_be
    add     x0, sp, #608
    ldr     x1, [sp, #72]
    mov     x2, x23
    mov     x3, x20
    bl      tc_bn_from_be
    // e como limb: valor em [sp+56]
    ldr     x9, [sp, #56]
    str     x9, [sp, #1120]
    add     x0, sp, #1184
    add     x1, sp, #96
    ldr     x2, [sp, #72]
    bl      tc_mont_setup
    add     x0, sp, #608            // sig = mont(sig)
    mov     x1, x0
    add     x2, sp, #1184
    bl      tc_mont_to
    add     x0, sp, #1720           // res = sig^e mont
    add     x1, sp, #608
    add     x2, sp, #1120
    ldr     x3, [sp, #64]
    add     x4, sp, #1184
    bl      tc_bn_powmod_mont
    add     x0, sp, #1720
    mov     x1, x0
    add     x2, sp, #1184
    bl      tc_mont_from
    mov     x0, x24
    mov     x1, x20
    add     x2, sp, #1720
    ldr     x3, [sp, #72]
    bl      tc_bn_to_be
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #2304
    ret

// rsa_pkcs1_verify: x0=n x1=nlen x2=e x3=elen x4=sig
//                   x5=digest w6=alg -> w0
// frame 768: regs[0..95] em96(512)
rsa_pkcs1_verify:
tls_rsa_pkcs1_verify:
rsa_verify_pkcs1:
    sub     sp, sp, #768
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x1                 // nlen
    mov     x20, x5                 // digest
    mov     w21, w6                 // alg
    add     x5, sp, #96
    bl      tc_rsa_pow
    cbnz    w0, 90f
    mov     w0, w21
    bl      tc_hash_params          // w0=hlen
    cbz     w0, 90f
    mov     x22, x0                 // hlen
    // ps_len = nlen - hlen - 22 >= 8
    sub     x9, x19, x22
    sub     x9, x9, #22
    cmp     x9, #8
    b.lo    90f
    str     x9, [sp, #40]           // ps_len
    add     x10, sp, #96
    ldrb    w11, [x10]
    cbnz    w11, 90f
    ldrb    w11, [x10, #1]
    cmp     w11, #1
    b.ne    90f
    mov     x11, #0                 // PS tudo 0xff
1:  cmp     x11, x9
    b.ge    2f
    add     x12, x11, #2
    ldrb    w13, [x10, x12]
    cmp     w13, #0xff
    b.ne    90f
    add     x11, x11, #1
    b       1b
2:  add     x12, x9, #2
    ldrb    w13, [x10, x12]
    cbnz    w13, 90f                // separador 0
    // prefixo DigestInfo conforme alg
    cmp     w21, #256
    b.eq    3f
    cmp     w21, #384
    b.eq    4f
    adrp    x11, tc_di_sha512
    add     x11, x11, :lo12:tc_di_sha512
    b       5f
3:  adrp    x11, tc_di_sha256
    add     x11, x11, :lo12:tc_di_sha256
    b       5f
4:  adrp    x11, tc_di_sha384
    add     x11, x11, :lo12:tc_di_sha384
5:  ldr     x9, [sp, #40]
    add     x0, sp, #96
    add     x0, x0, x9
    add     x0, x0, #3
    mov     x1, x11
    mov     x2, #19
    bl      tc_ct_diff
    cbnz    w0, 90f
    ldr     x9, [sp, #40]
    add     x0, sp, #96
    add     x0, x0, x9
    add     x0, x0, #22
    mov     x1, x20
    mov     x2, x22
    bl      tc_ct_diff
    cbnz    w0, 90f
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret

// tc_mgf1: w0=alg x1=seed x2=seedlen x3=saida x4=outlen
// frame 256: regs[0..63] entrada64(72) hash144(64)
tc_mgf1:
    sub     sp, sp, #256
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    str     wzr, [sp, #48]          // contador
    str     xzr, [sp, #56]          // feito
1:  ldr     x9, [sp, #56]
    cmp     x9, x23
    b.ge    9f
    add     x0, sp, #64
    mov     x1, x20
    mov     x2, x21
    bl      tc_memcpy
    ldr     w9, [sp, #48]
    rev     w9, w9
    add     x10, sp, #64
    str     w9, [x10, x21]
    mov     w0, w19
    add     x1, sp, #64
    add     x2, x21, #4
    add     x3, sp, #144
    bl      tc_hash_oneshot
    mov     w0, w19
    bl      tc_hash_params
    ldr     x9, [sp, #56]
    sub     x10, x23, x9            // falta
    cmp     x10, x0
    csel    x10, x10, x0, le        // take
    add     x0, x22, x9
    add     x1, sp, #144
    mov     x2, x10
    str     x10, [sp, #208]
    bl      tc_memcpy
    ldr     x10, [sp, #208]
    ldr     x9, [sp, #56]
    add     x9, x9, x10
    str     x9, [sp, #56]
    ldr     w9, [sp, #48]
    add     w9, w9, #1
    str     w9, [sp, #48]
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #256
    ret

// rsa_pss_verify: x0=n x1=nlen x2=e x3=elen x4=sig
//                 x5=digest w6=alg w7=salt_len(-1 auto) -> w0
// frame 2048: regs[0..127] em128(512) db640(512)
//             mask1152(512) ctx1664(208) hashout1872(64)
rsa_pss_verify:
tls_rsa_pss_verify:
rsa_verify_pss:
    sub     sp, sp, #2048
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // n
    mov     x20, x1                 // nlen
    mov     x21, x5                 // digest
    mov     w22, w6                 // alg
    sxtw    x23, w7                 // salt_len (sinal)
    add     x5, sp, #128
    bl      tc_rsa_pow
    cbnz    w0, 90f
    mov     w0, w22
    bl      tc_hash_params
    cbz     w0, 90f
    mov     x24, x0                 // hlen
    // modBits a partir do primeiro byte nao zero de n
    mov     x9, #0
1:  cmp     x9, x20
    b.ge    90f
    ldrb    w10, [x19, x9]
    cbnz    w10, 2f
    add     x9, x9, #1
    b       1b
2:  clz     w11, w10
    sub     w11, w11, #24           // zeros no byte
    mov     x12, #8
    sub     x12, x12, x11           // bits no byte
    sub     x13, x20, x9
    sub     x13, x13, #1
    lsl     x13, x13, #3
    add     x13, x13, x12           // modBits
    sub     x13, x13, #1            // emBits
    str     x13, [sp, #72]
    add     x14, x13, #7
    lsr     x14, x14, #3            // emLen
    str     x14, [sp, #80]
    cmp     x14, x20
    b.hi    90f
    // bytes iniciais de em alem de emLen tem de ser zero
    sub     x15, x20, x14           // offset
    str     x15, [sp, #88]
    mov     x9, #0
3:  cmp     x9, x15
    b.ge    4f
    add     x10, sp, #128
    ldrb    w11, [x10, x9]
    cbnz    w11, 90f
    add     x9, x9, #1
    b       3b
4:  add     x25, sp, #128
    add     x25, x25, x15           // em efectivo
    sub     x9, x14, #1
    ldrb    w10, [x25, x9]
    cmp     w10, #0xbc
    b.ne    90f
    // db_len = emLen-hlen-1
    sub     x26, x14, x24
    sub     x26, x26, #1
    cmp     x26, #1
    b.lt    90f
    str     x26, [sp, #96]
    // bits altos de maskedDB[0] a zero
    lsl     x9, x14, #3
    ldr     x10, [sp, #72]
    sub     x9, x9, x10             // excesso 0..7
    str     x9, [sp, #104]
    mov     w11, #0xff
    lsl     w11, w11, #8
    lsr     w11, w11, w9            // mascara bits validos
    // w11 = 0xff00 >> excesso; byte valido = w11 & 0xff
    ldrb    w12, [x25]
    and     w13, w12, #0xff
    // bits invalidos = ~mascara valida
    mov     w14, #0xff
    lsr     w14, w14, w9            // mascara valida (excesso>0)
    // se excesso=0 mascara=0xff correcto
    mvn     w14, w14
    and     w13, w13, w14
    and     w13, w13, #0xff
    cbnz    w13, 90f
    // mask = MGF1(H, db_len); H em em+db_len
    mov     w0, w22
    add     x1, x25, x26
    mov     x2, x24
    add     x3, sp, #1152
    mov     x4, x26
    bl      tc_mgf1
    mov     x9, #0                  // db = maskedDB ^ mask
5:  cmp     x9, x26
    b.ge    6f
    ldrb    w10, [x25, x9]
    add     x11, sp, #1152
    ldrb    w12, [x11, x9]
    eor     w10, w10, w12
    add     x11, sp, #640
    strb    w10, [x11, x9]
    add     x9, x9, #1
    b       5b
6:  ldr     x9, [sp, #104]          // limpar bits altos db[0]
    mov     w10, #0xff
    lsr     w10, w10, w9
    add     x11, sp, #640
    ldrb    w12, [x11]
    and     w12, w12, w10
    strb    w12, [x11]
    // analisar DB: zeros, 01, salt
    cmp     x23, #0
    b.lt    7f                      // auto
    sub     x9, x26, x23
    sub     x9, x9, #1              // ps_len
    cmp     x9, #0
    b.lt    90f
    str     x9, [sp, #112]          // ps_len
    b       8f
7:  mov     x9, #0
71: cmp     x9, x26
    b.ge    90f
    add     x11, sp, #640
    ldrb    w12, [x11, x9]
    cmp     w12, #1
    b.eq    72f
    cbnz    w12, 90f
    add     x9, x9, #1
    b       71b
72: str     x9, [sp, #112]
    sub     x23, x26, x9
    sub     x23, x23, #1            // salt_len recuperado
8:  ldr     x9, [sp, #112]
    mov     x11, #0                 // PS zeros
81: cmp     x11, x9
    b.ge    82f
    add     x12, sp, #640
    ldrb    w13, [x12, x11]
    cbnz    w13, 90f
    add     x11, x11, #1
    b       81b
82: add     x12, sp, #640
    ldrb    w13, [x12, x9]
    cmp     w13, #1
    b.ne    90f
    // hash(0*8 || digest || salt) == H
    add     x0, sp, #1664
    mov     w1, w22
    bl      tc_hash_init
    add     x0, sp, #1872           // zeros temporarios
    mov     x1, #8
    bl      tc_bzero
    add     x0, sp, #1664
    add     x1, sp, #1872
    mov     x2, #8
    bl      tc_hash_update
    add     x0, sp, #1664
    mov     x1, x21
    mov     x2, x24
    bl      tc_hash_update
    ldr     x9, [sp, #112]
    add     x0, sp, #1664
    add     x1, sp, #640
    add     x1, x1, x9
    add     x1, x1, #1               // salt
    mov     x2, x23
    bl      tc_hash_update
    add     x0, sp, #1664
    add     x1, sp, #1872
    bl      tc_hash_final
    add     x0, sp, #1872
    ldr     x26, [sp, #96]
    add     x1, x25, x26             // H
    mov     x2, x24
    bl      tc_ct_diff
    cbnz    w0, 90f
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #2048
    ret

.section .rodata,"a",@progbits
tc_di_sha256:
    .byte 0x30,0x31,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01
    .byte 0x65,0x03,0x04,0x02,0x01,0x05,0x00,0x04,0x20
tc_di_sha384:
    .byte 0x30,0x41,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01
    .byte 0x65,0x03,0x04,0x02,0x02,0x05,0x00,0x04,0x30
tc_di_sha512:
    .byte 0x30,0x51,0x30,0x0d,0x06,0x09,0x60,0x86,0x48,0x01
    .byte 0x65,0x03,0x04,0x02,0x03,0x05,0x00,0x04,0x40
.section .text,"ax",@progbits

// ============================================================
// Ed25519 verificacao (RFC 8032, cofactorless)
// edctx 256 B: modctx[0..55] 2d_mont[64..95] I_mont[96..127]
// ponto estendido 128 B: X0 Y32 Z64 T96 (Montgomery, 4 limbs)
// ============================================================
tc_ed_setup:                        // x0=edctx
    sub     sp, sp, #48
    stp     x19, x30, [sp]
    mov     x19, x0
    adrp    x1, tc_ed_p
    add     x1, x1, :lo12:tc_ed_p
    mov     x2, #4
    bl      tc_mont_setup
    add     x0, x19, #64
    adrp    x1, tc_ed_2d
    add     x1, x1, :lo12:tc_ed_2d
    mov     x2, x19
    bl      tc_mont_to
    add     x0, x19, #96
    adrp    x1, tc_ed_i
    add     x1, x1, :lo12:tc_ed_i
    mov     x2, x19
    bl      tc_mont_to
    ldp     x19, x30, [sp]
    add     sp, sp, #48
    ret

// tc_ed_add: x0=dst x1=P x2=Q x3=edctx (a=-1, completa)
// frame 384: regs[0..63] A64 B96 C128 D160 E192 F224 G256 H288
tc_ed_add:
    sub     sp, sp, #384
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, sp, #64             // A=(Y1-X1)(Y2-X2) via H,E
    add     x1, x20, #32
    mov     x2, x20
    mov     x3, x22
    bl      tc_bn_submod            // A=Y1-X1
    add     x0, sp, #288            // H=Y2-X2
    add     x1, x21, #32
    mov     x2, x21
    mov     x3, x22
    bl      tc_bn_submod
    add     x0, sp, #64
    mov     x1, x0
    add     x2, sp, #288
    mov     x3, x22
    bl      tc_mont_mul             // A
    add     x0, sp, #96             // B=(Y1+X1)(Y2+X2)
    add     x1, x20, #32
    mov     x2, x20
    mov     x3, x22
    bl      tc_bn_addmod
    add     x0, sp, #288
    add     x1, x21, #32
    mov     x2, x21
    mov     x3, x22
    bl      tc_bn_addmod
    add     x0, sp, #96
    mov     x1, x0
    add     x2, sp, #288
    mov     x3, x22
    bl      tc_mont_mul             // B
    add     x0, sp, #128            // C=T1*T2
    add     x1, x20, #96
    add     x2, x21, #96
    mov     x3, x22
    bl      tc_mont_mul
    add     x0, sp, #128            // C*=2d
    mov     x1, x0
    add     x2, x22, #64
    mov     x3, x22
    bl      tc_mont_mul
    add     x0, sp, #160            // D=Z1*Z2
    add     x1, x20, #64
    add     x2, x21, #64
    mov     x3, x22
    bl      tc_mont_mul
    add     x0, sp, #160            // D=2D
    mov     x1, x0
    mov     x2, x0
    mov     x3, x22
    bl      tc_bn_addmod
    add     x0, sp, #192            // E=B-A
    add     x1, sp, #96
    add     x2, sp, #64
    mov     x3, x22
    bl      tc_bn_submod
    add     x0, sp, #224            // F=D-C
    add     x1, sp, #160
    add     x2, sp, #128
    mov     x3, x22
    bl      tc_bn_submod
    add     x0, sp, #256            // G=D+C
    add     x1, sp, #160
    add     x2, sp, #128
    mov     x3, x22
    bl      tc_bn_addmod
    add     x0, sp, #288            // H=B+A
    add     x1, sp, #96
    add     x2, sp, #64
    mov     x3, x22
    bl      tc_bn_addmod
    mov     x0, x19                 // X=E*F
    add     x1, sp, #192
    add     x2, sp, #224
    mov     x3, x22
    bl      tc_mont_mul
    add     x0, x19, #32            // Y=G*H
    add     x1, sp, #256
    add     x2, sp, #288
    mov     x3, x22
    bl      tc_mont_mul
    add     x0, x19, #64            // Z=F*G
    add     x1, sp, #224
    add     x2, sp, #256
    mov     x3, x22
    bl      tc_mont_mul
    add     x0, x19, #96            // T=E*H
    add     x1, sp, #192
    add     x2, sp, #288
    mov     x3, x22
    bl      tc_mont_mul
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret

// tc_ed_dbl: x0=dst x1=P x2=edctx
// frame 384: regs[0..63] A64 B96 C128 D160 E192 F224 G256 H288
tc_ed_dbl:
    sub     sp, sp, #384
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64             // A=X^2
    mov     x1, x20
    mov     x2, x1
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #96             // B=Y^2
    add     x1, x20, #32
    mov     x2, x1
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #128            // C=Z^2
    add     x1, x20, #64
    mov     x2, x1
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #128            // C=2C
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_bn_addmod
    add     x0, sp, #160            // D=-A
    add     x1, sp, #64
    mov     x2, x21
    bl      tc_bn_negmod
    add     x0, sp, #192            // E=X+Y
    mov     x1, x20
    add     x2, x20, #32
    mov     x3, x21
    bl      tc_bn_addmod
    add     x0, sp, #192            // E=E^2
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #192            // E-=A
    mov     x1, x0
    add     x2, sp, #64
    mov     x3, x21
    bl      tc_bn_submod
    add     x0, sp, #192            // E-=B
    mov     x1, x0
    add     x2, sp, #96
    mov     x3, x21
    bl      tc_bn_submod
    add     x0, sp, #256            // G=D+B
    add     x1, sp, #160
    add     x2, sp, #96
    mov     x3, x21
    bl      tc_bn_addmod
    add     x0, sp, #224            // F=G-C
    add     x1, sp, #256
    add     x2, sp, #128
    mov     x3, x21
    bl      tc_bn_submod
    add     x0, sp, #288            // H=D-B
    add     x1, sp, #160
    add     x2, sp, #96
    mov     x3, x21
    bl      tc_bn_submod
    mov     x0, x19                 // X=E*F
    add     x1, sp, #192
    add     x2, sp, #224
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, x19, #32            // Y=G*H
    add     x1, sp, #256
    add     x2, sp, #288
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, x19, #64            // Z=F*G
    add     x1, sp, #224
    add     x2, sp, #256
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, x19, #96            // T=E*H
    add     x1, sp, #192
    add     x2, sp, #288
    mov     x3, x21
    bl      tc_mont_mul
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret

// tc_ed_scalarmul: x0=dst x1=escalar x2=P x3=edctx x4=bits
// frame 384: regs[0..63] R64 T192
tc_ed_scalarmul:
    sub     sp, sp, #384
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    sub     x23, x4, #1
    add     x0, sp, #64             // R=identidade
    mov     x1, #16
    bl      tc_bn_zero
    add     x0, sp, #192            // T temporario = 1
    mov     x1, #4
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [sp, #192]
    add     x0, sp, #96             // R.Y
    add     x1, sp, #192
    mov     x2, x22
    bl      tc_mont_to
    add     x0, sp, #128            // R.Z
    add     x1, sp, #192
    mov     x2, x22
    bl      tc_mont_to
1:  cmp     x23, #0
    b.lt    9f
    add     x0, sp, #64
    mov     x1, x0
    mov     x2, x22
    bl      tc_ed_dbl
    add     x0, sp, #192
    add     x1, sp, #64
    mov     x2, x21
    mov     x3, x22
    bl      tc_ed_add
    lsr     x9, x23, #6
    ldr     x10, [x20, x9, lsl #3]
    and     x11, x23, #63
    lsr     x10, x10, x11
    and     x10, x10, #1
    neg     x3, x10
    add     x0, sp, #64
    add     x1, sp, #192
    mov     x2, x0
    mov     x4, #16
    bl      tc_bn_select
    sub     x23, x23, #1
    b       1b
9:  mov     x0, x19
    add     x1, sp, #64
    mov     x2, #16
    bl      tc_bn_copy
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret

// tc_ed_decompress: x0=dst x1=enc32 x2=edctx -> w0
// frame 512: regs[0..63] enc64 y96 yy128 u160 v192 xx224
//            x256 t288
tc_ed_decompress:
    sub     sp, sp, #512
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64
    mov     x1, x20
    mov     x2, #32
    bl      tc_memcpy
    add     x9, sp, #64
    ldrb    w10, [x9, #31]
    lsr     w11, w10, #7
    str     w11, [sp, #32]          // sinal
    and     w10, w10, #0x7f
    strb    w10, [x9, #31]
    add     x0, sp, #96             // y normal
    mov     x1, #4
    add     x2, sp, #64
    mov     x3, #32
    bl      tc_bn_from_le
    add     x0, sp, #96             // y < p?
    adrp    x1, tc_ed_p
    add     x1, x1, :lo12:tc_ed_p
    mov     x2, #4
    bl      tc_bn_cmp
    cmp     w0, #0
    b.ge    90f
    add     x0, sp, #128            // yy = mont(y)^2
    add     x1, sp, #96
    mov     x2, x21
    bl      tc_mont_to              // yy=mont(y) temporario
    add     x0, sp, #288            // t=mont(1)
    mov     x1, #4
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [sp, #288]
    add     x0, sp, #288
    mov     x1, x0
    mov     x2, x21
    bl      tc_mont_to              // t=mont(1)
    add     x0, sp, #128
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_mont_mul             // yy=y^2 mont
    add     x0, sp, #160            // u=yy-1
    add     x1, sp, #128
    add     x2, sp, #288
    mov     x3, x21
    bl      tc_bn_submod
    add     x0, sp, #192            // v=d*yy: d mont = 2d/2
    add     x1, sp, #128
    add     x2, x21, #64            // 2d mont
    mov     x3, x21
    bl      tc_mont_mul             // v=2d*yy
    // xx=u/v calculado como (2u)/(2d*yy+2) p/ usar 2d guardado
    add     x0, sp, #192            // v' = 2d*yy+2
    mov     x1, x0
    add     x2, sp, #288
    mov     x3, x21
    bl      tc_bn_addmod
    add     x0, sp, #192
    mov     x1, x0
    add     x2, sp, #288
    mov     x3, x21
    bl      tc_bn_addmod
    add     x0, sp, #160            // u'=2u
    mov     x1, x0
    mov     x2, x0
    mov     x3, x21
    bl      tc_bn_addmod
    add     x0, sp, #192            // v=v'^-1
    mov     x1, x0
    mov     x2, x21
    bl      tc_bn_invmod_mont
    add     x0, sp, #224            // xx=u'*v^-1
    add     x1, sp, #160
    add     x2, sp, #192
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #256            // x=xx^((p+3)/8)
    add     x1, sp, #224
    adrp    x2, tc_ed_exp_sqrt
    add     x2, x2, :lo12:tc_ed_exp_sqrt
    mov     x3, #255
    mov     x4, x21
    bl      tc_bn_powmod_mont
    add     x0, sp, #288            // t=x^2
    add     x1, sp, #256
    mov     x2, x1
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #160            // u=t-xx
    add     x1, sp, #288
    add     x2, sp, #224
    mov     x3, x21
    bl      tc_bn_submod
    add     x0, sp, #160
    mov     x1, #4
    bl      tc_bn_iszero
    cbnz    w0, 5f                  // x^2=xx bom
    add     x0, sp, #160            // u=t+xx
    add     x1, sp, #288
    add     x2, sp, #224
    mov     x3, x21
    bl      tc_bn_addmod
    add     x0, sp, #160
    mov     x1, #4
    bl      tc_bn_iszero
    cbz     w0, 90f                 // sem raiz
    add     x0, sp, #256            // x*=I
    mov     x1, x0
    add     x2, x21, #96
    mov     x3, x21
    bl      tc_mont_mul
5:  add     x0, sp, #288            // t=x normal
    add     x1, sp, #256
    mov     x2, x21
    bl      tc_mont_from
    ldr     x9, [sp, #288]
    and     w9, w9, #1              // paridade x
    ldr     w10, [sp, #32]
    cmp     w9, w10
    b.eq    6f
    add     x0, sp, #256            // x=-x
    mov     x1, x0
    mov     x2, x21
    bl      tc_bn_negmod
6:  add     x0, sp, #256
    mov     x1, #4
    bl      tc_bn_iszero
    cbz     w0, 7f
    ldr     w10, [sp, #32]
    cbnz    w10, 90f                // x=0 com sinal 1
7:  mov     x0, x19                 // ponto: X=x
    add     x1, sp, #256
    mov     x2, #4
    bl      tc_bn_copy
    add     x0, x19, #32            // Y=mont(y)
    add     x1, sp, #96
    mov     x2, x21
    bl      tc_mont_to
    add     x0, sp, #288            // t=1 normal
    mov     x1, #4
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [sp, #288]
    add     x0, x19, #64            // Z=mont(1)
    add     x1, sp, #288
    mov     x2, x21
    bl      tc_mont_to
    add     x0, x19, #96            // T=X*Y
    mov     x1, x19
    add     x2, x19, #32
    mov     x3, x21
    bl      tc_mont_mul
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #512
    ret

// tc_ed_small_order: x0=P x1=edctx -> w0=1 se [8]P=identidade
// frame 256: regs[0..63] T64(128) t192
tc_ed_small_order:
    sub     sp, sp, #256
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    add     x0, sp, #64
    mov     x1, x19
    mov     x2, #16
    bl      tc_bn_copy
    mov     w9, #3
1:  add     x0, sp, #64
    mov     x1, x0
    mov     x2, x20
    str     w9, [sp, #24]
    bl      tc_ed_dbl
    ldr     w9, [sp, #24]
    sub     w9, w9, #1
    cbnz    w9, 1b
    add     x0, sp, #64             // X==0?
    mov     x1, #4
    bl      tc_bn_iszero
    cbz     w0, 8f
    add     x0, sp, #192            // t=Y-Z
    add     x1, sp, #96
    add     x2, sp, #128
    mov     x3, x20
    bl      tc_bn_submod
    add     x0, sp, #192
    mov     x1, #4
    bl      tc_bn_iszero
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #256
    ret

// ed25519_verify: x0=pub32 x1=msg x2=len x3=sig64 -> w0
// frame 1792: regs[0..95] edctx96(256) A352 R480 B608
//   SB736 kA864 soma992 hash1120(64) k1184 S1216
//   hctx1248(208) t1456 t2 1488
ed25519_verify:
tls_ed25519_verify:
    sub     sp, sp, #1792
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, sp, #96
    bl      tc_ed_setup
    add     x0, sp, #352            // A
    mov     x1, x19
    add     x2, sp, #96
    bl      tc_ed_decompress
    cbnz    w0, 90f
    add     x0, sp, #480            // R
    mov     x1, x22
    add     x2, sp, #96
    bl      tc_ed_decompress
    cbnz    w0, 90f
    add     x0, sp, #352
    add     x1, sp, #96
    bl      tc_ed_small_order
    cbnz    w0, 90f
    add     x0, sp, #480
    add     x1, sp, #96
    bl      tc_ed_small_order
    cbnz    w0, 90f
    add     x0, sp, #1216           // S
    mov     x1, #4
    add     x2, x22, #32
    mov     x3, #32
    bl      tc_bn_from_le
    add     x0, sp, #1216           // S<L?
    adrp    x1, tc_ed_l
    add     x1, x1, :lo12:tc_ed_l
    mov     x2, #4
    bl      tc_bn_cmp
    cmp     w0, #0
    b.ge    90f
    add     x0, sp, #1248           // h=SHA512(R||A||msg)
    bl      tls_sha512_init
    add     x0, sp, #1248
    mov     x1, x22
    mov     x2, #32
    bl      tc_hash_update
    add     x0, sp, #1248
    mov     x1, x19
    mov     x2, #32
    bl      tc_hash_update
    add     x0, sp, #1248
    mov     x1, x20
    mov     x2, x21
    bl      tc_hash_update
    add     x0, sp, #1248
    add     x1, sp, #1120
    bl      tc_hash_final
    // k = h mod L, bit a bit (h little-endian)
    add     x0, sp, #1184
    mov     x1, #4
    bl      tc_bn_zero
    mov     x9, #511
1:  cmp     x9, #0
    b.lt    5f
    str     x9, [sp, #40]
    add     x10, sp, #1184          // k <<= 1
    mov     x11, #0                 // carry
    mov     x12, #0
2:  cmp     x12, #4
    b.ge    3f
    ldr     x13, [x10, x12, lsl #3]
    lsr     x14, x13, #63
    lsl     x13, x13, #1
    orr     x13, x13, x11
    str     x13, [x10, x12, lsl #3]
    mov     x11, x14
    add     x12, x12, #1
    b       2b
3:  ldr     x9, [sp, #40]
    lsr     x10, x9, #3
    add     x11, sp, #1120
    ldrb    w12, [x11, x10]
    and     x13, x9, #7
    lsr     w12, w12, w13
    and     w12, w12, #1
    add     x10, sp, #1184
    ldr     x13, [x10]
    orr     x13, x13, x12
    str     x13, [x10]
    add     x0, sp, #1184           // k>=L?
    adrp    x1, tc_ed_l
    add     x1, x1, :lo12:tc_ed_l
    mov     x2, #4
    bl      tc_bn_cmp
    cmp     w0, #0
    b.lt    4f
    add     x0, sp, #1184
    mov     x1, x0
    adrp    x2, tc_ed_l
    add     x2, x2, :lo12:tc_ed_l
    mov     x3, #4
    bl      tc_bn_sub
4:  ldr     x9, [sp, #40]
    sub     x9, x9, #1
    b       1b
5:  // B ponto base
    add     x0, sp, #608
    mov     x1, #16
    bl      tc_bn_zero
    add     x0, sp, #608            // Bx mont
    adrp    x1, tc_ed_bx
    add     x1, x1, :lo12:tc_ed_bx
    add     x2, sp, #96
    bl      tc_mont_to
    add     x0, sp, #640            // By mont
    adrp    x1, tc_ed_by
    add     x1, x1, :lo12:tc_ed_by
    add     x2, sp, #96
    bl      tc_mont_to
    add     x0, sp, #1456           // t=1
    mov     x1, #4
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [sp, #1456]
    add     x0, sp, #672            // B.Z=mont(1)
    add     x1, sp, #1456
    add     x2, sp, #96
    bl      tc_mont_to
    add     x0, sp, #704            // B.T=Bx*By
    add     x1, sp, #608
    add     x2, sp, #640
    add     x3, sp, #96
    bl      tc_mont_mul
    add     x0, sp, #736            // SB=[S]B
    add     x1, sp, #1216
    add     x2, sp, #608
    add     x3, sp, #96
    mov     x4, #253
    bl      tc_ed_scalarmul
    add     x0, sp, #864            // kA=[k]A
    add     x1, sp, #1184
    add     x2, sp, #352
    add     x3, sp, #96
    mov     x4, #253
    bl      tc_ed_scalarmul
    add     x0, sp, #992            // soma=R+kA
    add     x1, sp, #480
    add     x2, sp, #864
    add     x3, sp, #96
    bl      tc_ed_add
    // SB == soma projectivo: X1*Z2==X2*Z1, Y1*Z2==Y2*Z1
    add     x0, sp, #1456
    add     x1, sp, #736
    add     x2, sp, #992+64
    add     x3, sp, #96
    bl      tc_mont_mul
    add     x0, sp, #1488
    add     x1, sp, #992
    add     x2, sp, #736+64
    add     x3, sp, #96
    bl      tc_mont_mul
    add     x0, sp, #1456
    mov     x1, x0
    add     x2, sp, #1488
    add     x3, sp, #96
    bl      tc_bn_submod
    add     x0, sp, #1456
    mov     x1, #4
    bl      tc_bn_iszero
    cbz     w0, 90f
    add     x0, sp, #1456
    add     x1, sp, #736+32
    add     x2, sp, #992+64
    add     x3, sp, #96
    bl      tc_mont_mul
    add     x0, sp, #1488
    add     x1, sp, #992+32
    add     x2, sp, #736+64
    add     x3, sp, #96
    bl      tc_mont_mul
    add     x0, sp, #1456
    mov     x1, x0
    add     x2, sp, #1488
    add     x3, sp, #96
    bl      tc_bn_submod
    add     x0, sp, #1456
    mov     x1, #4
    bl      tc_bn_iszero
    cbz     w0, 90f
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1792
    ret

// ============================================================
// Ed25519 assinatura (RFC 8032, v0.11, para o SSH)
// Reusa tc_ed_setup/tc_ed_scalarmul (e, por baixo,
// tc_ed_add/tc_ed_dbl) da verificacao acima.
// Provado em tools/test_ssh_crypto.py (Unicorn, vetores
// RFC 8032 TEST 1/2/3 + referencia Python independente).
// ============================================================

// tc_ed_base: x0=dst(128) x1=edctx -> B estendido (Montgomery)
// frame 96: regs[0..47] t48
tc_ed_base:
    sub     sp, sp, #96
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x19
    mov     x1, #16
    bl      tc_bn_zero
    mov     x0, x19                 // Bx mont
    adrp    x1, tc_ed_bx
    add     x1, x1, :lo12:tc_ed_bx
    mov     x2, x20
    bl      tc_mont_to
    add     x0, x19, #32            // By mont
    adrp    x1, tc_ed_by
    add     x1, x1, :lo12:tc_ed_by
    mov     x2, x20
    bl      tc_mont_to
    add     x0, sp, #48             // t=1
    mov     x1, #4
    bl      tc_bn_zero
    mov     x9, #1
    str     x9, [sp, #48]
    add     x0, x19, #64            // Z=mont(1)
    add     x1, sp, #48
    mov     x2, x20
    bl      tc_mont_to
    add     x0, x19, #96            // T=Bx*By
    mov     x1, x19
    add     x2, x19, #32
    mov     x3, x20
    bl      tc_mont_mul
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #96
    ret

// tc_ed_compress: x0=dst32 x1=P(128 estendido) x2=edctx
// dst = y afim little-endian, bit 255 = sinal de x afim.
// frame 192: regs[0..47] zinv48 x80 y112 (mont -> normal)
tc_ed_compress:
    sub     sp, sp, #192
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #48             // zinv = Z^-1 (mont)
    add     x1, x20, #64
    mov     x2, x21
    bl      tc_bn_invmod_mont
    add     x0, sp, #80             // x = X*zinv (mont)
    mov     x1, x20
    add     x2, sp, #48
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #112            // y = Y*zinv (mont)
    add     x1, x20, #32
    add     x2, sp, #48
    mov     x3, x21
    bl      tc_mont_mul
    add     x0, sp, #80             // x normal
    mov     x1, x0
    mov     x2, x21
    bl      tc_mont_from
    add     x0, sp, #112            // y normal
    mov     x1, x0
    mov     x2, x21
    bl      tc_mont_from
    mov     x0, x19                 // dst = y LE
    mov     x1, #32
    add     x2, sp, #112
    mov     x3, #4
    bl      tc_bn_to_le
    ldr     x9, [sp, #80]           // sinal = x&1
    and     w9, w9, #1
    lsl     w9, w9, #7
    ldrb    w10, [x19, #31]
    orr     w10, w10, w9
    strb    w10, [x19, #31]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #192
    ret

// tc_ed_reduce_l: x0=dst(4 limbs) x1=src x2=len (bytes)
// dst = int_le(src) mod L, bit a bit do topo. Selecao por
// mascara, sem desvio dependente dos bits (src pode ser
// segredo: hash do prefixo, a com clamp).
// frame 96: regs[0..47] tmp48
tc_ed_reduce_l:
    sub     sp, sp, #96
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    lsl     x21, x2, #3             // bits
    mov     x0, x19
    mov     x1, #4
    bl      tc_bn_zero
    sub     x21, x21, #1            // i = bits-1
1:  cmp     x21, #0
    b.lt    9f
    mov     x9, #0                  // dst <<= 1 (carry x9)
    mov     x10, #0                 // j
2:  cmp     x10, #4
    b.ge    3f
    ldr     x11, [x19, x10, lsl #3]
    lsr     x12, x11, #63
    lsl     x11, x11, #1
    orr     x11, x11, x9
    str     x11, [x19, x10, lsl #3]
    mov     x9, x12
    add     x10, x10, #1
    b       2b
3:  lsr     x10, x21, #3            // bit i de src
    ldrb    w11, [x20, x10]
    and     x12, x21, #7
    lsr     w11, w11, w12
    and     w11, w11, #1
    ldr     x12, [x19]
    orr     x12, x12, x11
    str     x12, [x19]
    add     x0, sp, #48             // tmp = dst-L
    mov     x1, x19
    adrp    x2, tc_ed_l
    add     x2, x2, :lo12:tc_ed_l
    mov     x3, #4
    bl      tc_bn_sub               // w0=borrow (dst<L)
    eor     w9, w0, #1              // 1 se dst>=L
    neg     x3, x9                  // mascara
    mov     x0, x19
    add     x1, sp, #48
    mov     x2, x19
    mov     x4, #4
    bl      tc_bn_select            // dst = dst>=L ? tmp : dst
    sub     x21, x21, #1
    b       1b
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #96
    ret

// tc_ed_addmod_l: x0=dst x1=a x2=b (a,b<L) -> (a+b) mod L
// frame 64: regs[0..31] lctx32 (mod/nlimbs p/ tc_bn_addmod)
tc_ed_addmod_l:
    sub     sp, sp, #64
    str     x30, [sp]
    adrp    x9, tc_ed_l
    add     x9, x9, :lo12:tc_ed_l
    str     x9, [sp, #32]
    mov     x9, #4
    str     x9, [sp, #40]
    add     x3, sp, #32
    bl      tc_bn_addmod
    ldr     x30, [sp]
    add     sp, sp, #64
    ret

// tc_ed_mulmod_l: x0=dst x1=a x2=b (a,b<L) -> a*b mod L
// Dobro-e-soma bit a bit com selecao por mascara; dst pode
// ser a ou b (so escrito no fim, de res).
// frame 160: regs[0..63] res64 tmp96
tc_ed_mulmod_l:
    sub     sp, sp, #160
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // dst
    mov     x20, x1                 // a
    mov     x21, x2                 // b
    add     x0, sp, #64
    mov     x1, #4
    bl      tc_bn_zero              // res=0
    mov     x22, #252               // b<L<2^253
1:  cmp     x22, #0
    b.lt    9f
    add     x0, sp, #64             // res=2*res
    mov     x1, x0
    mov     x2, x0
    bl      tc_ed_addmod_l
    add     x0, sp, #96             // tmp=res+a
    add     x1, sp, #64
    mov     x2, x20
    bl      tc_ed_addmod_l
    lsr     x9, x22, #6             // bit i de b
    ldr     x10, [x21, x9, lsl #3]
    and     x11, x22, #63
    lsr     x10, x10, x11
    and     x10, x10, #1
    neg     x3, x10                 // mascara
    add     x0, sp, #64
    add     x1, sp, #96
    mov     x2, x0
    mov     x4, #4
    bl      tc_bn_select            // res = bit ? tmp : res
    sub     x22, x22, #1
    b       1b
9:  mov     x0, x19
    add     x1, sp, #64
    mov     x2, #4
    bl      tc_bn_copy
    add     x0, sp, #64             // limpar res/tmp
    mov     x1, #64
    bl      tc_bzero
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #160
    ret

// tc_ed_derive: x0=seed32 x1=a(4 limbs) x2=prefixo32
//               x3=pub32 x4=edctx
// h=SHA512(seed); a=clamp(h[0..31]) (bits 0-2 e 255 limpos,
// bit 254 posto); prefixo=h[32..63]; pub=comprime([a]B).
// h/A/B limpos a saida; a/prefixo sao do chamador (segredo).
// frame 384: regs[0..63] h64 A128 B256
tc_ed_derive:
    sub     sp, sp, #384
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0                 // seed
    mov     x20, x1                 // a
    mov     x21, x2                 // prefixo
    mov     x22, x3                 // pub
    mov     x23, x4                 // edctx
    mov     x0, x19                 // h=SHA512(seed)
    mov     x1, #32
    add     x2, sp, #64
    bl      tls_sha512
    add     x9, sp, #64             // clamp de h[0..31]
    ldrb    w10, [x9]
    and     w10, w10, #0xf8
    strb    w10, [x9]
    ldrb    w10, [x9, #31]
    and     w10, w10, #0x3f
    orr     w10, w10, #0x40
    strb    w10, [x9, #31]
    mov     x0, x21                 // prefixo=h[32..63]
    add     x1, sp, #96
    mov     x2, #32
    bl      tc_memcpy
    mov     x0, x20                 // a limbs (LE)
    mov     x1, #4
    add     x2, sp, #64
    mov     x3, #32
    bl      tc_bn_from_le
    add     x0, sp, #256            // B
    mov     x1, x23
    bl      tc_ed_base
    add     x0, sp, #128            // A=[a]B (a<2^255)
    mov     x1, x20
    add     x2, sp, #256
    mov     x3, x23
    mov     x4, #255
    bl      tc_ed_scalarmul
    mov     x0, x22                 // pub=comprime(A)
    add     x1, sp, #128
    mov     x2, x23
    bl      tc_ed_compress
    add     x0, sp, #64             // limpar h/A/B
    mov     x1, #320
    bl      tc_bzero
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret

// ed25519_public: x0=seed32 x1=pub32 -> w0=0
// frame 384: regs[0..63] edctx64(256) a320 prefixo352
ed25519_public:
tls_ed25519_public:
    sub     sp, sp, #384
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0                 // seed
    mov     x20, x1                 // pub
    add     x0, sp, #64
    bl      tc_ed_setup
    mov     x0, x19
    add     x1, sp, #320            // a (descartado)
    add     x2, sp, #352            // prefixo (descartado)
    mov     x3, x20
    add     x4, sp, #64
    bl      tc_ed_derive
    add     x0, sp, #64             // limpar edctx/a/prefixo
    mov     x1, #320
    bl      tc_bzero
    mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret

// ed25519_sign: x0=seed32 x1=msg x2=len x3=sig64 -> w0=0
// r=SHA512(prefixo||msg) mod L; R=[r]B;
// k=SHA512(R||A||msg) mod L; S=(r+k*a) mod L, com a reduzido
// mod L antes (a com clamp pode ser >L). sig=R||S (LE).
// frame 1152: regs[0..63] edctx64(256) a320 prefixo352
//   pub384 renc416 hash448(64) r512 k544 ared576 ka608
//   S640 Rpoint672 Bpoint800 hctx928(208)
ed25519_sign:
tls_ed25519_sign:
    sub     sp, sp, #1152
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // seed
    mov     x20, x1                 // msg
    mov     x21, x2                 // len
    mov     x22, x3                 // sig
    add     x0, sp, #64
    bl      tc_ed_setup
    mov     x0, x19                 // a/prefixo/pub de seed
    add     x1, sp, #320
    add     x2, sp, #352
    add     x3, sp, #384
    add     x4, sp, #64
    bl      tc_ed_derive
    add     x0, sp, #928            // r=SHA512(prefixo||msg)
    bl      tls_sha512_init
    add     x0, sp, #928
    add     x1, sp, #352
    mov     x2, #32
    bl      tc_hash_update
    add     x0, sp, #928
    mov     x1, x20
    mov     x2, x21
    bl      tc_hash_update
    add     x0, sp, #928
    add     x1, sp, #448
    bl      tc_hash_final
    add     x0, sp, #512            // r mod L
    add     x1, sp, #448
    mov     x2, #64
    bl      tc_ed_reduce_l
    add     x0, sp, #800            // B
    add     x1, sp, #64
    bl      tc_ed_base
    add     x0, sp, #672            // R=[r]B (r<L<2^253)
    add     x1, sp, #512
    add     x2, sp, #800
    add     x3, sp, #64
    mov     x4, #253
    bl      tc_ed_scalarmul
    add     x0, sp, #416            // renc=comprime(R)
    add     x1, sp, #672
    add     x2, sp, #64
    bl      tc_ed_compress
    mov     x0, x22                 // sig[0..31]=R
    add     x1, sp, #416
    mov     x2, #32
    bl      tc_memcpy
    add     x0, sp, #928            // k=SHA512(R||A||msg)
    bl      tls_sha512_init
    add     x0, sp, #928
    add     x1, sp, #416
    mov     x2, #32
    bl      tc_hash_update
    add     x0, sp, #928
    add     x1, sp, #384
    mov     x2, #32
    bl      tc_hash_update
    add     x0, sp, #928
    mov     x1, x20
    mov     x2, x21
    bl      tc_hash_update
    add     x0, sp, #928
    add     x1, sp, #448
    bl      tc_hash_final
    add     x0, sp, #544            // k mod L
    add     x1, sp, #448
    mov     x2, #64
    bl      tc_ed_reduce_l
    add     x0, sp, #576            // ared=a mod L (a pode
    add     x1, sp, #320            // ser >L; limbs LE tem
    mov     x2, #32                 // os mesmos bytes)
    bl      tc_ed_reduce_l
    add     x0, sp, #608            // ka=k*ared mod L
    add     x1, sp, #544
    add     x2, sp, #576
    bl      tc_ed_mulmod_l
    add     x0, sp, #640            // S=(r+ka) mod L
    add     x1, sp, #512
    add     x2, sp, #608
    bl      tc_ed_addmod_l
    add     x0, x22, #32             // sig[32..63]=S LE
    mov     x1, #32
    add     x2, sp, #640
    mov     x3, #4
    bl      tc_bn_to_le
    add     x0, sp, #64             // limpar segredos
    mov     x1, #1088
    bl      tc_bzero
    mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1152
    ret

.section .rodata,"a",@progbits
.align 3
tc_ed_p:
    .quad 0xffffffffffffffed, 0xffffffffffffffff, 0xffffffffffffffff, 0x7fffffffffffffff
tc_ed_2d:
    .quad 0xebd69b9426b2f159, 0xe0149a8283b156, 0x198e80f2eef3d130, 0x2406d9dc56dffce7
tc_ed_i:
    .quad 0xc4ee1b274a0ea0b0, 0x2f431806ad2fe478, 0x2b4d00993dfbd7a7, 0x2b8324804fc1df0b
tc_ed_bx:
    .quad 0xc9562d608f25d51a, 0x692cc7609525a7b2, 0xc0a4e231fdd6dc5c, 0x216936d3cd6e53fe
tc_ed_by:
    .quad 0x6666666666666658, 0x6666666666666666, 0x6666666666666666, 0x6666666666666666
tc_ed_l:
    .quad 0x5812631a5cf5d3ed, 0x14def9dea2f79cd6, 0x0, 0x1000000000000000
tc_ed_exp_sqrt:
    .quad 0xfffffffffffffffe, 0xffffffffffffffff, 0xffffffffffffffff, 0xfffffffffffffff
.section .text,"ax",@progbits
