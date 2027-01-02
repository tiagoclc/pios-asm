.section .text,"ax",@progbits
// ============================================================
// crypto.S - Primitivas criptograficas em assembly AArch64,
// para reaproveitar na fase TLS e, depois dela, no servidor
// SSH (decisao: SSH so depois do TLS; autenticacao SSH sera
// por usuario e senha - guard/administradores -, nao por
// chave do cliente). NENHUM servidor esta ligado aqui: so
// primitivas provadas contra vetores publicos em
// tools/test_crypto_ssh.py (Unicorn). Nada testado em Pi real.
//
//   crypto_chacha20_xor   x0=chave32 x1=nonce12 w2=contador
//                         x3=entrada x4=saida x5=len
//   crypto_poly1305_mac   x0=chave32 x1=msg x2=len x3=tag16
//   crypto_chacha20poly1305_seal  (RFC 8439 AEAD)
//                         x0=chave32 x1=nonce12 x2=aad
//                         x3=aad_len x4=claro x5=len
//                         x6=cifrado x7=tag16
//   crypto_chacha20poly1305_open  idem (x4=cifrado x6=claro)
//                         -> w0=0 ok, -1 tag invalida (saida
//                         nao escrita nesse caso)
//   crypto_x25519         x0=saida32 x1=escalar32 x2=u32
//                         -> w0=0 ok, -1 segredo todo zero
//                         (ponto de ordem pequena: recusar)
//   crypto_sha512         x0=buf x1=len x2=saida64
//   crypto_hmac_sha256    x0=chave x1=chave_len x2=msg
//                         x3=msg_len (<=1024) x4=saida32
//                         -> w0=0/-1. Reusa fs4_sha256.
//   crypto_hkdf_sha256    x0=salt x1=salt_len x2=ikm
//                         x3=ikm_len x4=info x5=info_len
//                         x6=saida x7=saida_len (<=8160)
//                         -> w0=0/-1 (RFC 5869)
//
// Notas honestas: implementacao direta, sem otimizacao NEON;
// X25519 com escada de Montgomery e troca condicional por
// mascara (sem desvio dependente do bit do escalar), mas sem
// auditoria de canais laterais. HMAC limitado a msg<=1024
// porque fs4_sha256 e one-shot; a fase TLS deve exportar
// SHA-256 incremental (init/update/final) de fs4.S ou somar
// um aqui antes de HMAC sobre registos grandes.
// Creditos do sistema: Desenvolvido por tiagoclc
// ============================================================

// ---------- ChaCha20 (RFC 8439) ----------
.macro QR a, b, c, d
    ldr     w9, [sp, #\a]
    ldr     w10, [sp, #\b]
    ldr     w11, [sp, #\c]
    ldr     w12, [sp, #\d]
    add     w9, w9, w10
    eor     w12, w12, w9
    ror     w12, w12, #16
    add     w11, w11, w12
    eor     w10, w10, w11
    ror     w10, w10, #20
    add     w9, w9, w10
    eor     w12, w12, w9
    ror     w12, w12, #24
    add     w11, w11, w12
    eor     w10, w10, w11
    ror     w10, w10, #25
    str     w9, [sp, #\a]
    str     w10, [sp, #\b]
    str     w11, [sp, #\c]
    str     w12, [sp, #\d]
.endm
// ror por 32-n = rotacao a esquerda por n (16,12,8,7)

// crypto_chacha20_block: x0=chave x1=nonce w2=contador x3=out64
// estado em [sp..63], copia inicial em [sp+64..127]
crypto_chacha20_block:
    sub     sp, sp, #128
    movz    w9, #30821
    movk    w9, #24944, lsl #16
    str     w9, [sp]
    movz    w9, #25710
    movk    w9, #13088, lsl #16
    str     w9, [sp, #4]
    movz    w9, #11570
    movk    w9, #31074, lsl #16
    str     w9, [sp, #8]
    movz    w9, #25972
    movk    w9, #27424, lsl #16
    str     w9, [sp, #12]
    mov     w9, #0
1:  ldr     w10, [x0, x9]
    add     x11, sp, #16
    str     w10, [x11, x9]
    add     w9, w9, #4
    cmp     w9, #32
    b.lt    1b
    str     w2, [sp, #48]
    ldr     w9, [x1]
    str     w9, [sp, #52]
    ldr     w9, [x1, #4]
    str     w9, [sp, #56]
    ldr     w9, [x1, #8]
    str     w9, [sp, #60]
    mov     w9, #0
1:  ldr     x10, [sp, x9]
    add     x11, sp, #64
    str     x10, [x11, x9]
    add     w9, w9, #8
    cmp     w9, #64
    b.lt    1b
    mov     w13, #10
2:  QR 0, 16, 32, 48
    QR 4, 20, 36, 52
    QR 8, 24, 40, 56
    QR 12, 28, 44, 60
    QR 0, 20, 40, 60
    QR 4, 24, 44, 48
    QR 8, 28, 32, 52
    QR 12, 16, 36, 56
    subs    w13, w13, #1
    b.ne    2b
    mov     w9, #0
1:  ldr     w10, [sp, x9]
    add     x11, sp, #64
    ldr     w12, [x11, x9]
    add     w10, w10, w12
    str     w10, [x3, x9]
    add     w9, w9, #4
    cmp     w9, #64
    b.lt    1b
    add     sp, sp, #128
    ret

crypto_chacha20_xor:
    stp     x19, x20, [sp, #-176]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // chave
    mov     x20, x1                 // nonce
    mov     w21, w2                 // contador
    mov     x22, x3                 // entrada
    mov     x23, x4                 // saida
    mov     x24, x5                 // restante
    // bloco de keystream em [sp+64..127], resto livre
1:  cbz     x24, 9f
    mov     x0, x19
    mov     x1, x20
    mov     w2, w21
    add     x3, sp, #64
    bl      crypto_chacha20_block
    add     w21, w21, #1
    mov     x9, #64
    cmp     x24, x9
    b.ge    2f
    mov     x9, x24
2:  mov     x10, #0
3:  cmp     x10, x9
    b.ge    4f
    ldrb    w11, [x22, x10]
    add     x12, sp, #64
    ldrb    w13, [x12, x10]
    eor     w11, w11, w13
    strb    w11, [x23, x10]
    add     x10, x10, #1
    b       3b
4:  add     x22, x22, x9
    add     x23, x23, x9
    sub     x24, x24, x9
    b       1b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #176
    ret

// ---------- Poly1305 (radix 2^26, estilo donna) ----------
// Estado (160 B): h[5]@0 r[5]@40 s[5]@80 pad[16]@120
//                 buf[16]@136 buflen@152
poly_init:                          // x0=estado x1=chave32
    mov     w2, #0
1:  str     xzr, [x0, x2]
    add     w2, w2, #8
    cmp     w2, #160
    b.lt    1b
    ldr     w2, [x1]                // t0
    ldr     w3, [x1, #4]            // t1
    ldr     w4, [x1, #8]            // t2
    ldr     w5, [x1, #12]           // t3
    movz    w6, #65535
    movk    w6, #1023, lsl #16
    and     w7, w2, w6
    str     x7, [x0, #40]           // r0
    lsr     w7, w2, #26
    lsl     w8, w3, #6
    orr     w7, w7, w8
    movz    w8, #65283
    movk    w8, #1023, lsl #16
    and     w7, w7, w8
    str     x7, [x0, #48]           // r1
    lsr     w7, w3, #20
    lsl     w8, w4, #12
    orr     w7, w7, w8
    movz    w8, #49407
    movk    w8, #1023, lsl #16
    and     w7, w7, w8
    str     x7, [x0, #56]           // r2
    lsr     w7, w4, #14
    lsl     w8, w5, #18
    orr     w7, w7, w8
    movz    w8, #16383
    movk    w8, #1008, lsl #16
    and     w7, w7, w8
    str     x7, [x0, #64]           // r3
    lsr     w7, w5, #8
    movz    w8, #65535
    movk    w8, #15, lsl #16
    and     w7, w7, w8
    str     x7, [x0, #72]           // r4
    mov     w2, #1                  // s_i = 5*r_i (i>=1)
1:  add     x3, x0, #40
    ldr     x4, [x3, w2, uxtw #3]
    mov     x5, #5
    mul     x4, x4, x5
    add     x3, x0, #80
    str     x4, [x3, w2, uxtw #3]
    add     w2, w2, #1
    cmp     w2, #5
    b.lt    1b
    ldr     x2, [x1, #16]           // pad
    str     x2, [x0, #120]
    ldr     x2, [x1, #24]
    str     x2, [x0, #128]
    ret

// poly_block: x0=estado x1=bloco w2=len(1..16)
poly_block:
    sub     sp, sp, #64             // buf16@0, hibit@16, estado@24
    str     x0, [sp, #24]
    str     xzr, [sp]
    str     xzr, [sp, #8]
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    ldrb    w4, [x1, x3]
    strb    w4, [sp, x3]
    add     w3, w3, #1
    b       1b
2:  cmp     w2, #16
    b.ge    3f
    mov     w4, #1
    strb    w4, [sp, x2]            // byte 0x01 apos a mensagem
    str     xzr, [sp, #16]
    b       4f
3:  mov     x4, #1
    lsl     x4, x4, #24
    str     x4, [sp, #16]           // hibit
4:  ldr     w2, [sp]                // t0
    ldr     w3, [sp, #4]
    ldr     w4, [sp, #8]
    ldr     w5, [sp, #12]
    ldr     x0, [sp, #24]
    movz    w6, #65535
    movk    w6, #1023, lsl #16
    ldr     x7, [x0]
    and     w8, w2, w6
    add     x7, x7, x8
    str     x7, [x0]
    ldr     x7, [x0, #8]
    lsr     w8, w2, #26
    lsl     w9, w3, #6
    orr     w8, w8, w9
    and     w8, w8, w6
    add     x7, x7, x8
    str     x7, [x0, #8]
    ldr     x7, [x0, #16]
    lsr     w8, w3, #20
    lsl     w9, w4, #12
    orr     w8, w8, w9
    and     w8, w8, w6
    add     x7, x7, x8
    str     x7, [x0, #16]
    ldr     x7, [x0, #24]
    lsr     w8, w4, #14
    lsl     w9, w5, #18
    orr     w8, w8, w9
    and     w8, w8, w6
    add     x7, x7, x8
    str     x7, [x0, #24]
    ldr     x7, [x0, #32]
    lsr     w8, w5, #8
    ldr     x9, [sp, #16]
    add     x8, x8, x9
    add     x7, x7, x8
    str     x7, [x0, #32]
    // d[5] em [sp+32..63] nao chega; usar registos x9-x13
    ldp     x14, x15, [x0]          // h0 h1
    ldp     x16, x17, [x0, #16]     // h2 h3
    ldr     x18, [x0, #32]          // h4
    // d0 = h0*r0 + h1*s4 + h2*s3 + h3*s2 + h4*s1
    ldr     x9, [x0, #40]
    mul     x9, x14, x9
    ldr     x10, [x0, #112]
    madd    x9, x15, x10, x9
    ldr     x10, [x0, #104]
    madd    x9, x16, x10, x9
    ldr     x10, [x0, #96]
    madd    x9, x17, x10, x9
    ldr     x10, [x0, #88]
    madd    x9, x18, x10, x9
    // d1 = h0*r1 + h1*r0 + h2*s4 + h3*s3 + h4*s2
    ldr     x10, [x0, #48]
    mul     x10, x14, x10
    ldr     x11, [x0, #40]
    madd    x10, x15, x11, x10
    ldr     x11, [x0, #112]
    madd    x10, x16, x11, x10
    ldr     x11, [x0, #104]
    madd    x10, x17, x11, x10
    ldr     x11, [x0, #96]
    madd    x10, x18, x11, x10
    // d2 = h0*r2 + h1*r1 + h2*r0 + h3*s4 + h4*s3
    ldr     x11, [x0, #56]
    mul     x11, x14, x11
    ldr     x12, [x0, #48]
    madd    x11, x15, x12, x11
    ldr     x12, [x0, #40]
    madd    x11, x16, x12, x11
    ldr     x12, [x0, #112]
    madd    x11, x17, x12, x11
    ldr     x12, [x0, #104]
    madd    x11, x18, x12, x11
    // d3 = h0*r3 + h1*r2 + h2*r1 + h3*r0 + h4*s4
    ldr     x12, [x0, #64]
    mul     x12, x14, x12
    ldr     x13, [x0, #56]
    madd    x12, x15, x13, x12
    ldr     x13, [x0, #48]
    madd    x12, x16, x13, x12
    ldr     x13, [x0, #40]
    madd    x12, x17, x13, x12
    ldr     x13, [x0, #112]
    madd    x12, x18, x13, x12
    // d4 = h0*r4 + h1*r3 + h2*r2 + h3*r1 + h4*r0
    ldr     x13, [x0, #72]
    mul     x13, x14, x13
    ldr     x14, [x0, #64]
    madd    x13, x15, x14, x13
    ldr     x14, [x0, #56]
    madd    x13, x16, x14, x13
    ldr     x14, [x0, #48]
    madd    x13, x17, x14, x13
    ldr     x14, [x0, #40]
    madd    x13, x18, x14, x13
    // cadeia de carries
    movz    x14, #65535
    movk    x14, #1023, lsl #16
    lsr     x15, x9, #26
    and     x9, x9, x14
    add     x10, x10, x15
    lsr     x15, x10, #26
    and     x10, x10, x14
    add     x11, x11, x15
    lsr     x15, x11, #26
    and     x11, x11, x14
    add     x12, x12, x15
    lsr     x15, x12, #26
    and     x12, x12, x14
    add     x13, x13, x15
    lsr     x15, x13, #26
    and     x13, x13, x14
    mov     x16, #5
    madd    x9, x15, x16, x9
    lsr     x15, x9, #26
    and     x9, x9, x14
    add     x10, x10, x15
    stp     x9, x10, [x0]
    stp     x11, x12, [x0, #16]
    str     x13, [x0, #32]
    add     sp, sp, #64
    ret

poly_update:                        // x0=estado x1=buf x2=len
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     x3, [x19, #152]         // buflen
    cbz     x3, 2f
    // completar bloco parcial
1:  cmp     x3, #16
    b.ge    3f
    cbz     x21, 9f
    ldrb    w4, [x20], #1
    add     x5, x19, #136
    strb    w4, [x5, x3]
    add     x3, x3, #1
    sub     x21, x21, #1
    b       1b
3:  str     xzr, [x19, #152]
    mov     x0, x19
    add     x1, x19, #136
    mov     w2, #16
    bl      poly_block
2:  cmp     x21, #16
    b.lt    4f
    mov     x0, x19
    mov     x1, x20
    mov     w2, #16
    bl      poly_block
    add     x20, x20, #16
    sub     x21, x21, #16
    b       2b
4:  cbz     x21, 9f
    mov     x3, #0
5:  cmp     x3, x21
    b.ge    6f
    ldrb    w4, [x20, x3]
    add     x5, x19, #136
    strb    w4, [x5, x3]
    add     x3, x3, #1
    b       5b
6:  str     x21, [x19, #152]
9:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

poly_final:                         // x0=estado x1=tag16
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    ldr     x2, [x19, #120]         // pad (guardar: x19 e
    str     x2, [sp, #24]           //  reutilizado abaixo)
    ldr     x2, [x19, #128]
    str     x2, [sp, #32]
    ldr     x2, [x19, #152]
    cbz     x2, 1f
    mov     x0, x19
    add     x1, x19, #136
    bl      poly_block              // w2=len parcial
1:  ldp     x9, x10, [x19]          // h0 h1
    ldp     x11, x12, [x19, #16]    // h2 h3
    ldr     x13, [x19, #32]         // h4
    movz    x14, #65535
    movk    x14, #1023, lsl #16
    lsr     x15, x10, #26
    and     x10, x10, x14
    add     x11, x11, x15
    lsr     x15, x11, #26
    and     x11, x11, x14
    add     x12, x12, x15
    lsr     x15, x12, #26
    and     x12, x12, x14
    add     x13, x13, x15
    lsr     x15, x13, #26
    and     x13, x13, x14
    mov     x16, #5
    madd    x9, x15, x16, x9
    lsr     x15, x9, #26
    and     x9, x9, x14
    add     x10, x10, x15
    // g = h + 5 - 2^130
    add     x16, x9, #5             // g0
    lsr     x15, x16, #26
    and     x16, x16, x14
    add     x17, x10, x15           // g1
    lsr     x15, x17, #26
    and     x17, x17, x14
    add     x18, x11, x15           // g2
    lsr     x15, x18, #26
    and     x18, x18, x14
    add     x19, x12, x15           // g3 (x19 livre: estado ja lido
    lsr     x15, x19, #26           //  excepto pad, relido abaixo)
    and     x19, x19, x14
    add     x15, x13, x15
    mov     x1, #1
    lsl     x1, x1, #26
    sub     x15, x15, x1            // g4
    // mascara: h>=p -> tudo 1 (escolhe g); h<p -> 0 (fica h)
    lsr     x1, x15, #63
    sub     x1, x1, #1              // mask
    mvn     x2, x1                  // notmask
    and     x9, x9, x2
    and     x16, x16, x1
    orr     x9, x9, x16
    and     x10, x10, x2
    and     x17, x17, x1
    orr     x10, x10, x17
    and     x11, x11, x2
    and     x18, x18, x1
    orr     x11, x11, x18
    and     x12, x12, x2
    and     x19, x19, x1
    orr     x12, x12, x19
    and     x13, x13, x2
    and     x15, x15, x1
    orr     x13, x13, x15
    // serializar h mod 2^128 + pad
    lsl     x16, x10, #26
    orr     x16, x16, x9            // f0 (52 bits uteis)
    lsr     x17, x10, #6
    lsl     x1, x11, #20
    orr     x17, x17, x1            // f1
    lsr     x18, x11, #12
    lsl     x1, x12, #14
    orr     x18, x18, x1            // f2
    lsr     x19, x12, #18
    lsl     x1, x13, #8
    orr     x19, x19, x1            // f3
    // flo = f0 | f1<<32 ; fhi = f2 | f3<<32
    lsl     x17, x17, #32
    orr     x16, x16, x17
    lsl     x19, x19, #32
    orr     x18, x18, x19
    ldr     x1, [sp, #24]           // pad lo
    ldr     x2, [sp, #32]           // pad hi
    adds    x16, x16, x1
    adc     x18, x18, x2
    str     x16, [x20]
    str     x18, [x20, #8]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

crypto_poly1305_mac:
    stp     x19, x20, [sp, #-208]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x1                 // msg
    mov     x20, x2                 // len
    mov     x21, x3                 // tag
    mov     x1, x0                  // chave
    add     x0, sp, #48             // estado 160 B
    bl      poly_init
    add     x0, sp, #48
    mov     x1, x19
    mov     x2, x20
    bl      poly_update
    add     x0, sp, #48
    mov     x1, x21
    bl      poly_final
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #208
    ret

// ---------- AEAD ChaCha20-Poly1305 (RFC 8439) ----------
// params guardados na pilha; estado poly em [sp+64..223],
// chave poly [sp+224..255], comprimentos [sp+256..271]
aead_common:                        // w8=0 selar, 1 abrir -> w0
    stp     x19, x20, [sp, #-320]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    str     x0, [sp, #288]          // chave
    str     x1, [sp, #296]          // nonce (fim do frame: ok,
    mov     x19, x2                 //  frame 320; bloco polykey 224..287)
    mov     x20, x3                 // aad_len
    mov     x21, x4                 // entrada
    mov     x22, x5                 // len
    mov     x23, x6                 // saida
    mov     x24, x7                 // tag
    str     w8, [sp, #56]           // modo
    // chave poly = primeiros 32 B do bloco contador 0
    ldr     x0, [sp, #288]
    ldr     x1, [sp, #296]
    mov     w2, #0
    add     x3, sp, #224
    bl      crypto_chacha20_block
    cbz     w8, 1f
    b       2f
1:  // selar: cifrar primeiro (contador 1)
    ldr     x0, [sp, #288]
    ldr     x1, [sp, #296]
    mov     w2, #1
    mov     x3, x21
    mov     x4, x23
    mov     x5, x22
    bl      crypto_chacha20_xor
2:  // MAC sobre aad || pad || cifrado || pad || lens
    add     x0, sp, #64
    add     x1, sp, #224
    bl      poly_init
    add     x0, sp, #64
    mov     x1, x19
    mov     x2, x20
    bl      poly_update
    // pad do aad: (16 - aad_len%16) % 16 zeros
    and     x2, x20, #15
    cbz     x2, 3f
    mov     x3, #16
    sub     x2, x3, x2
    add     x0, sp, #64
    adrp    x1, crypto_zeros
    add     x1, x1, :lo12:crypto_zeros
    bl      poly_update
3:  add     x0, sp, #64
    ldr     w8, [sp, #56]
    cbz     w8, 4f
    mov     x1, x21                 // abrir: cifrado = entrada
    b       5f
4:  mov     x1, x23                 // selar: cifrado = saida
5:  mov     x2, x22
    bl      poly_update
    and     x2, x22, #15
    cbz     x2, 6f
    mov     x3, #16
    sub     x2, x3, x2
    add     x0, sp, #64
    adrp    x1, crypto_zeros
    add     x1, x1, :lo12:crypto_zeros
    bl      poly_update
6:  str     x20, [sp, #256]         // aad_len u64 LE
    str     x22, [sp, #264]         // len u64 LE
    add     x0, sp, #64
    add     x1, sp, #256
    mov     x2, #16
    bl      poly_update
    ldr     w8, [sp, #56]
    cbnz    w8, 7f
    add     x0, sp, #64
    mov     x1, x24
    bl      poly_final
    mov     w0, #0
    b       9f
7:  // abrir: tag calculada em [sp+224..239], comparar constante
    add     x0, sp, #64
    add     x1, sp, #224
    bl      poly_final
    mov     w9, #0
    mov     w10, #0
8:  add     x11, sp, #224
    ldrb    w12, [x11, x10]
    ldrb    w13, [x24, x10]
    eor     w12, w12, w13
    orr     w9, w9, w12
    add     w10, w10, #1
    cmp     w10, #16
    b.lt    8b
    cbnz    w9, 10f
    ldr     x0, [sp, #288]
    ldr     x1, [sp, #296]
    mov     w2, #1
    mov     x3, x21
    mov     x4, x23
    mov     x5, x22
    bl      crypto_chacha20_xor
    mov     w0, #0
    b       9f
10: mov     w0, #-1
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #320
    ret

crypto_chacha20poly1305_seal:
    mov     w8, #0
    b       aead_common
crypto_chacha20poly1305_open:
    mov     w8, #1
    b       aead_common

.section .rodata,"a",@progbits
crypto_zeros: .space 16
.section .text,"ax",@progbits


// ---------- SHA-512 (FIPS 180-4) ----------
// estado [sp..63], W[80] [sp+64..703], bloco final [sp+704..831]
sha512_block:                       // x0=estado x1=bloco128
    sub     sp, sp, #848
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0                 // t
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
    ldr     x9, [x10, w11, uxtw #3] // W[t-15]
    ror     x12, x9, #1
    ror     x13, x9, #8
    eor     x12, x12, x13
    lsr     x13, x9, #7
    eor     x12, x12, x13           // s0
    sub     w11, w21, #2
    ldr     x9, [x10, w11, uxtw #3] // W[t-2]
    ror     x13, x9, #19
    ror     x14, x9, #61
    eor     x13, x13, x14
    lsr     x14, x9, #6
    eor     x13, x13, x14           // s1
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
3:  ldp     x21, x22, [x19]         // a b
    ldp     x23, x24, [x19, #16]    // c d
    ldp     x25, x26, [x19, #32]    // e f
    ldp     x27, x28, [x19, #48]    // g h
    mov     w20, #0
4:  cmp     w20, #80
    b.ge    5f
    ror     x9, x25, #14
    ror     x10, x25, #18
    eor     x9, x9, x10
    ror     x10, x25, #41
    eor     x9, x9, x10             // S1
    and     x10, x25, x26
    bic     x11, x27, x25
    orr     x10, x10, x11           // ch
    add     x9, x9, x10
    add     x9, x9, x28             // + h
    adrp    x10, sha512_k
    add     x10, x10, :lo12:sha512_k
    ldr     x10, [x10, w20, uxtw #3]
    add     x9, x9, x10
    add     x10, sp, #80
    ldr     x10, [x10, w20, uxtw #3]
    add     x9, x9, x10             // T1
    ror     x10, x21, #28
    ror     x11, x21, #34
    eor     x10, x10, x11
    ror     x11, x21, #39
    eor     x10, x10, x11           // S0
    and     x11, x21, x22
    and     x12, x21, x23
    orr     x11, x11, x12
    and     x12, x22, x23
    orr     x11, x11, x12           // maj
    add     x10, x10, x11           // T2
    mov     x28, x27
    mov     x27, x26
    mov     x26, x25
    add     x25, x24, x9            // e = d + T1
    mov     x24, x23
    mov     x23, x22
    mov     x22, x21
    add     x21, x9, x10            // a = T1 + T2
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

crypto_sha512:                      // x0=buf x1=len x2=out64
    stp     x19, x20, [sp, #-272]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    adrp    x9, sha512_h0
    add     x9, x9, :lo12:sha512_h0
    mov     w10, #0
1:  ldr     x11, [x9, x10]
    add     x12, sp, #48
    str     x11, [x12, x10]
    add     w10, w10, #8
    cmp     w10, #64
    b.lt    1b
    mov     x22, x20                // restante
2:  cmp     x22, #128
    b.lt    3f
    add     x0, sp, #48
    mov     x1, x19
    bl      sha512_block
    add     x19, x19, #128
    sub     x22, x22, #128
    b       2b
3:  // bloco(s) final(is) em [sp+112..367] nao cabe: frame 272,
    // final em [sp+112..239] (128) + segundo uso se preciso
    add     x9, sp, #112
    mov     w10, #0
4:  cmp     w10, #128
    b.ge    5f
    strb    wzr, [x9, x10]
    add     w10, w10, #1
    b       4b
5:  mov     x10, #0
6:  cmp     x10, x22
    b.ge    7f
    ldrb    w11, [x19, x10]
    strb    w11, [x9, x10]
    add     x10, x10, #1
    b       6b
7:  mov     w11, #0x80
    strb    w11, [x9, x22]
    cmp     x22, #112
    b.lt    8f
    add     x0, sp, #48
    add     x1, sp, #112
    bl      sha512_block
    add     x9, sp, #112
    mov     w10, #0
11: cmp     w10, #128
    b.ge    8f
    strb    wzr, [x9, x10]
    add     w10, w10, #1
    b       11b
8:  lsl     x10, x20, #3            // bits (len < 2^61)
    rev     x10, x10
    add     x9, sp, #112
    str     x10, [x9, #120]
    add     x0, sp, #48
    add     x1, sp, #112
    bl      sha512_block
    mov     w10, #0
9:  add     x9, sp, #48
    ldr     x11, [x9, x10]
    rev     x11, x11
    str     x11, [x21, x10]
    add     w10, w10, #8
    cmp     w10, #64
    b.lt    9b
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #272
    ret

.section .rodata,"a",@progbits
.align 3
sha512_h0:
    .quad 0x6a09e667f3bcc908, 0xbb67ae8584caa73b
    .quad 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1
    .quad 0x510e527fade682d1, 0x9b05688c2b3e6c1f
    .quad 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179
sha512_k:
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

// ---------- HMAC-SHA256 / HKDF-SHA256 (reusa fs4_sha256) ----------
// buffer [sp+64..1151] (64 + msg<=1024), chave norm. [sp+1152..1215]
crypto_hmac_sha256:
    sub     sp, sp, #1248
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // chave
    mov     x20, x1                 // chave_len
    mov     x21, x2                 // msg
    mov     x22, x3                 // msg_len
    mov     x23, x4                 // saida
    cmp     x22, #1024
    b.hi    9f
    add     x24, sp, #1152          // chave normalizada 64 B
    mov     w9, #0
1:  strb    wzr, [x24, x9]
    add     w9, w9, #1
    cmp     w9, #64
    b.lt    1b
    cmp     x20, #64
    b.le    2f
    mov     x0, x19
    mov     x1, x20
    mov     x2, x24
    bl      fs4_sha256
    b       3f
2:  mov     x9, #0
21: cmp     x9, x20
    b.ge    3f
    ldrb    w10, [x19, x9]
    strb    w10, [x24, x9]
    add     x9, x9, #1
    b       21b
3:  // interno: (chave ^ 0x36) || msg
    add     x9, sp, #64
    mov     w10, #0
4:  ldrb    w11, [x24, x10]
    mov     w12, #0x36
    eor     w11, w11, w12
    strb    w11, [x9, x10]
    add     w10, w10, #1
    cmp     w10, #64
    b.lt    4b
    mov     x10, #0
5:  cmp     x10, x22
    b.ge    6f
    ldrb    w11, [x21, x10]
    add     x12, x9, #64
    strb    w11, [x12, x10]
    add     x10, x10, #1
    b       5b
6:  add     x0, sp, #64
    add     x1, x22, #64
    add     x2, sp, #1216           // hash interno 32 B
    bl      fs4_sha256
    add     x9, sp, #64
    mov     w10, #0
7:  ldrb    w11, [x24, x10]
    mov     w12, #0x5c
    eor     w11, w11, w12
    strb    w11, [x9, x10]
    add     w10, w10, #1
    cmp     w10, #64
    b.lt    7b
    mov     w10, #0
8:  add     x11, sp, #1216
    ldrb    w11, [x11, x10]
    add     x12, x9, #64
    strb    w11, [x12, x10]
    add     w10, w10, #1
    cmp     w10, #32
    b.lt    8b
    add     x0, sp, #64
    mov     x1, #96
    mov     x2, x23
    bl      fs4_sha256
    mov     w0, #0
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1248
    ret

// HKDF: PRK [sp+80..111], T [sp+112..143],
// msg T||info||contador em [sp+144..1167] (info<=991)
crypto_hkdf_sha256:
    sub     sp, sp, #1200
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // salt
    mov     x20, x1                 // salt_len
    mov     x21, x2                 // ikm
    mov     x22, x3                 // ikm_len
    mov     x23, x4                 // info
    mov     x24, x5                 // info_len
    mov     x25, x6                 // saida
    mov     x26, x7                 // saida_len
    cbz     x26, 9f
    mov     x9, #8160
    cmp     x26, x9
    b.hi    9f
    cmp     x24, #991
    b.hi    9f
    cmp     x22, #1024
    b.hi    9f
    cbnz    x20, 1f
    adrp    x19, crypto_zeros
    add     x19, x19, :lo12:crypto_zeros      // salt omitido: 32 zeros
    mov     x20, #32
    // crypto_zeros tem 16 B; usar buffer proprio zerado
    add     x19, sp, #1168
    str     xzr, [x19]
    str     xzr, [x19, #8]
    str     xzr, [x19, #16]
    str     xzr, [x19, #24]
1:  mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    mov     x3, x22
    add     x4, sp, #80             // PRK
    bl      crypto_hmac_sha256
    cbnz    w0, 9f
    mov     w19, #1                 // contador
    mov     x20, #0                 // escritos
2:  cmp     x20, x26
    b.ge    8f
    add     x9, sp, #144            // msg
    mov     x10, #0                 // pos
    cmp     w19, #1
    b.eq    3f
21: cmp     x10, #32
    b.ge    3f
    add     x11, sp, #112
    ldrb    w12, [x11, x10]
    strb    w12, [x9, x10]
    add     x10, x10, #1
    b       21b
3:  mov     x11, #0
31: cmp     x11, x24
    b.ge    4f
    ldrb    w12, [x23, x11]
    add     x13, x9, x10
    strb    w12, [x13, x11]
    add     x11, x11, #1
    b       31b
4:  add     x10, x10, x24
    strb    w19, [x9, x10]
    add     x10, x10, #1
    add     x0, sp, #80
    mov     x1, #32
    add     x2, sp, #144
    mov     x3, x10
    add     x4, sp, #112            // T
    bl      crypto_hmac_sha256
    cbnz    w0, 9f
    mov     x9, #32
    sub     x10, x26, x20
    cmp     x10, x9
    b.ge    5f
    mov     x9, x10
5:  mov     x10, #0
6:  cmp     x10, x9
    b.ge    7f
    add     x11, sp, #112
    ldrb    w12, [x11, x10]
    add     x13, x25, x20
    strb    w12, [x13, x10]
    add     x10, x10, #1
    b       6b
7:  add     x20, x20, x9
    add     w19, w19, #1
    b       2b
8:  mov     w0, #0
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1200
    ret

// ---------- Campo mod 2^255-19 (radix 2^51, 5 membros) ----------
// Elemento: 5 x u64. Membros podem exceder 2^51 entre
// operacoes (preguica limitada, ver fe_mul). Interno ao
// X25519; a fase TLS/SSH pode reusar para Ed25519 depois.
fe_copy:                            // x0=dst x1=src
    ldp     x9, x10, [x1]
    stp     x9, x10, [x0]
    ldp     x9, x10, [x1, #16]
    stp     x9, x10, [x0, #16]
    ldr     x9, [x1, #32]
    str     x9, [x0, #32]
    ret
fe_0:                               // x0=dst
    stp     xzr, xzr, [x0]
    stp     xzr, xzr, [x0, #16]
    str     xzr, [x0, #32]
    ret
fe_1:                               // x0=dst
    mov     x9, #1
    str     x9, [x0]
    stp     xzr, xzr, [x0, #8]
    stp     xzr, xzr, [x0, #24]
    ret
fe_add:                             // x0=dst x1=a x2=b
    mov     w9, #0
1:  ldr     x10, [x1, x9]
    ldr     x11, [x2, x9]
    add     x10, x10, x11
    str     x10, [x0, x9]
    add     w9, w9, #8
    cmp     w9, #40
    b.lt    1b
    ret
fe_sub:                             // x0=dst x1=a x2=b (a+2p-b)
    movz    x9, #65535  // 2^52-1
    movk    x9, #65535, lsl #16
    movk    x9, #65535, lsl #32
    movk    x9, #15, lsl #48
    sub     x9, x9, #37             // 2p0 = 2^52-38
    ldr     x10, [x1]
    ldr     x11, [x2]
    add     x10, x10, x9
    sub     x10, x10, x11
    str     x10, [x0]
    movz    x9, #65535
    movk    x9, #65535, lsl #16
    movk    x9, #65535, lsl #32
    movk    x9, #15, lsl #48
    sub     x9, x9, #1              // 2p_i = 2^52-2 (i>=1)
    mov     w12, #8
1:  ldr     x10, [x1, x12]
    ldr     x11, [x2, x12]
    add     x10, x10, x9
    sub     x10, x10, x11
    str     x10, [x0, x12]
    add     w12, w12, #8
    cmp     w12, #40
    b.lt    1b
    ret
fe_cswap:                           // x0=a x1=b w2=bit(0/1)
    neg     x9, x2                  // mascara
    mov     w10, #0
1:  ldr     x11, [x0, x10]
    ldr     x12, [x1, x10]
    eor     x13, x11, x12
    and     x13, x13, x9
    eor     x11, x11, x13
    eor     x12, x12, x13
    str     x11, [x0, x10]
    str     x12, [x1, x10]
    add     w10, w10, #8
    cmp     w10, #40
    b.lt    1b
    ret

// fe_mul: x0=dst x1=a x2=b (alias dst=a/b ok: copias locais)
// frame 272: a[40]@48 b[40]@88 s[5]x128@128..207 regs@208..
fe_mul:
    sub     sp, sp, #272
    stp     x19, x20, [sp, #208]
    stp     x21, x22, [sp, #224]
    stp     x23, x24, [sp, #240]
    str     x30, [sp, #256]
    mov     x19, x0                 // dst
    add     x0, sp, #48
    bl      fe_copy                 // a -> [sp+48]
    add     x0, sp, #88
    mov     x1, x2
    bl      fe_copy                 // b -> [sp+88]
    mov     w9, #128
1:  str     xzr, [sp, x9]
    add     w9, w9, #8
    cmp     w9, #208
    b.lt    1b
    mov     w20, #0                 // i
2:  mov     w21, #0                 // j
3:  add     x9, sp, #48
    ldr     x9, [x9, w20, uxtw #3]
    add     x10, sp, #88
    ldr     x10, [x10, w21, uxtw #3]
    mul     x11, x9, x10            // lo
    umulh   x12, x9, x10           // hi
    add     w22, w20, w21           // idx
    cmp     w22, #5
    b.lt    4f
    sub     w22, w22, #5
    mov     x13, #19                // dobrar 2^255 = 19
    umulh   x14, x11, x13
    mul     x11, x11, x13
    madd    x12, x12, x13, x14
4:  add     x13, sp, #128
    add     x13, x13, w22, uxtw #4  // &s[idx] (16 B cada)
    ldp     x14, x15, [x13]
    adds    x14, x14, x11
    adc     x15, x15, x12
    stp     x14, x15, [x13]
    add     w21, w21, #1
    cmp     w21, #5
    b.lt    3b
    add     w20, w20, #1
    cmp     w20, #5
    b.lt    2b
    // duas passagens de carry
    mov     w23, #2
5:  mov     w20, #0
6:  add     x13, sp, #128
    add     x13, x13, w20, uxtw #4
    ldp     x11, x12, [x13]         // lo hi
    lsr     x14, x11, #51
    lsl     x15, x12, #13
    orr     x14, x14, x15           // carry = s >> 51
    movz    x15, #65535
    movk    x15, #65535, lsl #16
    movk    x15, #65535, lsl #32
    movk    x15, #7, lsl #48
    and     x11, x11, x15
    stp     x11, xzr, [x13]
    add     w21, w20, #1
    cmp     w21, #5
    b.lt    7f
    mov     w21, #0
    mov     x15, #19
    mul     x14, x14, x15           // wrap: carry*19 -> s0
7:  add     x13, sp, #128
    add     x13, x13, w21, uxtw #4
    ldp     x11, x12, [x13]
    adds    x11, x11, x14
    adc     x12, x12, xzr
    stp     x11, x12, [x13]
    add     w20, w20, #1
    cmp     w20, #5
    b.lt    6b
    subs    w23, w23, #1
    b.ne    5b
    mov     w20, #0
8:  add     x13, sp, #128
    add     x13, x13, w20, uxtw #4
    ldr     x11, [x13]
    str     x11, [x19, w20, uxtw #3]
    add     w20, w20, #1
    cmp     w20, #5
    b.lt    8b
    ldr     x30, [sp, #256]
    ldp     x23, x24, [sp, #240]
    ldp     x21, x22, [sp, #224]
    ldp     x19, x20, [sp, #208]
    add     sp, sp, #272
    ret

fe_sq:                              // x0=dst x1=a
    mov     x2, x1
    b       fe_mul

fe_frombytes:                       // x0=dst x1=src32
    ldp     x9, x10, [x1]           // w0 w1
    ldp     x11, x12, [x1, #16]     // w2 w3
    movz    x13, #65535
    movk    x13, #65535, lsl #16
    movk    x13, #65535, lsl #32
    movk    x13, #7, lsl #48
    and     x14, x9, x13
    str     x14, [x0]
    lsr     x14, x9, #51
    lsl     x15, x10, #13
    orr     x14, x14, x15
    and     x14, x14, x13
    str     x14, [x0, #8]
    lsr     x14, x10, #38
    lsl     x15, x11, #26
    orr     x14, x14, x15
    and     x14, x14, x13
    str     x14, [x0, #16]
    lsr     x14, x11, #25
    lsl     x15, x12, #39
    orr     x14, x14, x15
    and     x14, x14, x13
    str     x14, [x0, #24]
    lsr     x14, x12, #12
    and     x14, x14, x13            // mascara o bit 255
    str     x14, [x0, #32]
    ret

fe_tobytes:                         // x0=dst32 x1=src
    ldp     x9, x10, [x1]           // h0 h1
    ldp     x11, x12, [x1, #16]     // h2 h3
    ldr     x13, [x1, #32]          // h4
    movz    x14, #65535
    movk    x14, #65535, lsl #16
    movk    x14, #65535, lsl #32
    movk    x14, #7, lsl #48
    mov     w15, #2
1:  lsr     x16, x9, #51
    and     x9, x9, x14
    add     x10, x10, x16
    lsr     x16, x10, #51
    and     x10, x10, x14
    add     x11, x11, x16
    lsr     x16, x11, #51
    and     x11, x11, x14
    add     x12, x12, x16
    lsr     x16, x12, #51
    and     x12, x12, x14
    add     x13, x13, x16
    lsr     x16, x13, #51
    and     x13, x13, x14
    mov     x17, #19
    madd    x9, x16, x17, x9
    subs    w15, w15, #1
    b.ne    1b
    // t = h - p (sbcs encadeado); escolher t se C=1
    sub     sp, sp, #48
    movz    x16, #65517 // 2^51-19
    movk    x16, #65535, lsl #16
    movk    x16, #65535, lsl #32
    movk    x16, #7, lsl #48
    subs    x16, x9, x16
    str     x16, [sp]
    sbcs    x16, x10, x14
    str     x16, [sp, #8]
    sbcs    x16, x11, x14
    str     x16, [sp, #16]
    sbcs    x16, x12, x14
    str     x16, [sp, #24]
    sbcs    x16, x13, x14
    str     x16, [sp, #32]
    ldr     x16, [sp]
    csel    x9, x16, x9, cs
    ldr     x16, [sp, #8]
    csel    x10, x16, x10, cs
    ldr     x16, [sp, #16]
    csel    x11, x16, x11, cs
    ldr     x16, [sp, #24]
    csel    x12, x16, x12, cs
    ldr     x16, [sp, #32]
    csel    x13, x16, x13, cs
    add     sp, sp, #48
    lsl     x16, x10, #51
    orr     x16, x16, x9
    str     x16, [x0]
    lsr     x16, x10, #13
    lsl     x17, x11, #38
    orr     x16, x16, x17
    str     x16, [x0, #8]
    lsr     x16, x11, #26
    lsl     x17, x12, #25
    orr     x16, x16, x17
    str     x16, [x0, #16]
    lsr     x16, x12, #39
    lsl     x17, x13, #12
    orr     x16, x16, x17
    str     x16, [x0, #24]
    ret

// fe_invert: x0=dst x1=a -> a^(p-2), p-2 = 2^255-21
// bits: 254..5 todos 1; bits baixos 01011.
// frame: regs@0..31 resultado@32 base@72
fe_invert:
    stp     x19, x20, [sp, #-176]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    add     x0, sp, #72
    bl      fe_copy                 // base (x1=a)
    add     x0, sp, #32
    bl      fe_1
    mov     w20, #254
1:  add     x0, sp, #32
    add     x1, sp, #32
    bl      fe_sq
    cmp     w20, #5
    b.ge    2f
    mov     w9, #0x0B               // 01011
    lsr     w9, w9, w20
    tbz     w9, #0, 3f
2:  add     x0, sp, #32
    add     x1, sp, #32
    add     x2, sp, #72
    bl      fe_mul
3:  subs    w20, w20, #1
    b.ge    1b
    mov     x0, x19
    add     x1, sp, #32
    bl      fe_copy
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #176
    ret

// ---------- X25519 (RFC 7748) ----------
// frame 1024: x1@0 x2@40 z2@80 x3@120 z3@160 A@200 AA@240
// B@280 BB@320 E@360 C@400 D@440 DA@480 CB@520 tmp@560
// a24@600 escalar@640..671 regs@688..
crypto_x25519:
    sub     sp, sp, #1024
    str     x19, [sp, #688]
    str     x20, [sp, #696]
    str     x21, [sp, #704]
    str     x22, [sp, #712]
    str     x23, [sp, #720]
    str     x24, [sp, #728]
    str     x30, [sp, #736]
    mov     x19, x0                 // saida
    mov     x20, x1                 // escalar
    mov     x21, x2                 // u
    // escalar com clamp
    mov     w9, #0
1:  ldrb    w10, [x20, x9]
    add     x11, sp, #640
    strb    w10, [x11, x9]
    add     w9, w9, #1
    cmp     w9, #32
    b.lt    1b
    add     x11, sp, #640
    ldrb    w10, [x11]
    and     w10, w10, #248
    strb    w10, [x11]
    ldrb    w10, [x11, #31]
    and     w10, w10, #127
    orr     w10, w10, #64
    strb    w10, [x11, #31]
    mov     x0, sp                  // x1 = u
    mov     x1, x21
    bl      fe_frombytes
    add     x0, sp, #40
    bl      fe_1                    // x2 = 1
    add     x0, sp, #80
    bl      fe_0                    // z2 = 0
    add     x0, sp, #120
    mov     x1, sp
    bl      fe_copy                 // x3 = u
    add     x0, sp, #160
    bl      fe_1                    // z3 = 1
    add     x0, sp, #600
    bl      fe_0
    add     x9, sp, #600
    movz    x10, #56129            // a24 = (486662-2)/4
    movk    x10, #1, lsl #16
    str     x10, [x9]
    mov     w22, #0                 // swap
    mov     w23, #254               // t
2:  add     x9, sp, #640
    lsr     w10, w23, #3
    ldrb    w10, [x9, x10]
    and     w11, w23, #7
    lsr     w10, w10, w11
    and     w24, w10, #1            // k_t
    eor     w22, w22, w24
    add     x0, sp, #40
    add     x1, sp, #120
    mov     w2, w22
    bl      fe_cswap                // x2 <-> x3
    add     x0, sp, #80
    add     x1, sp, #160
    mov     w2, w22
    bl      fe_cswap                // z2 <-> z3
    mov     w22, w24
    add     x0, sp, #200            // A = x2+z2
    add     x1, sp, #40
    add     x2, sp, #80
    bl      fe_add
    add     x0, sp, #240            // AA = A^2
    add     x1, sp, #200
    bl      fe_sq
    add     x0, sp, #280            // B = x2-z2
    add     x1, sp, #40
    add     x2, sp, #80
    bl      fe_sub
    add     x0, sp, #320            // BB = B^2
    add     x1, sp, #280
    bl      fe_sq
    add     x0, sp, #360            // E = AA-BB
    add     x1, sp, #240
    add     x2, sp, #320
    bl      fe_sub
    add     x0, sp, #400            // C = x3+z3
    add     x1, sp, #120
    add     x2, sp, #160
    bl      fe_add
    add     x0, sp, #440            // D = x3-z3
    add     x1, sp, #120
    add     x2, sp, #160
    bl      fe_sub
    add     x0, sp, #480            // DA = D*A
    add     x1, sp, #440
    add     x2, sp, #200
    bl      fe_mul
    add     x0, sp, #520            // CB = C*B
    add     x1, sp, #400
    add     x2, sp, #280
    bl      fe_mul
    add     x0, sp, #560            // tmp = DA+CB
    add     x1, sp, #480
    add     x2, sp, #520
    bl      fe_add
    add     x0, sp, #120            // x3 = tmp^2
    add     x1, sp, #560
    bl      fe_sq
    add     x0, sp, #560            // tmp = DA-CB
    add     x1, sp, #480
    add     x2, sp, #520
    bl      fe_sub
    add     x0, sp, #160            // z3 = tmp^2 (provisorio)
    add     x1, sp, #560
    bl      fe_sq
    add     x0, sp, #160            // z3 = x1*z3
    mov     x1, sp
    add     x2, sp, #160
    bl      fe_mul
    add     x0, sp, #40             // x2 = AA*BB
    add     x1, sp, #240
    add     x2, sp, #320
    bl      fe_mul
    add     x0, sp, #560            // tmp = a24*E
    add     x1, sp, #600
    add     x2, sp, #360
    bl      fe_mul
    add     x0, sp, #560            // tmp = AA+tmp
    add     x1, sp, #240
    add     x2, sp, #560
    bl      fe_add
    add     x0, sp, #80             // z2 = E*tmp
    add     x1, sp, #360
    add     x2, sp, #560
    bl      fe_mul
    subs    w23, w23, #1
    b.ge    2b
    add     x0, sp, #40
    add     x1, sp, #120
    mov     w2, w22
    bl      fe_cswap
    add     x0, sp, #80
    add     x1, sp, #160
    mov     w2, w22
    bl      fe_cswap
    add     x0, sp, #560            // tmp = z2^-1
    add     x1, sp, #80
    bl      fe_invert
    add     x0, sp, #40             // x2 = x2*tmp
    add     x1, sp, #40
    add     x2, sp, #560
    bl      fe_mul
    mov     x0, x19
    add     x1, sp, #40
    bl      fe_tobytes
    mov     w9, #0
    mov     w10, #0
3:  ldrb    w11, [x19, x10]
    orr     w9, w9, w11
    add     w10, w10, #1
    cmp     w10, #32
    b.lt    3b
    cmp     w9, #0
    cset    w0, eq
    neg     w0, w0                  // 0 ok, -1 todo zero
    ldr     x30, [sp, #736]
    ldr     x24, [sp, #728]
    ldr     x23, [sp, #720]
    ldr     x22, [sp, #712]
    ldr     x21, [sp, #704]
    ldr     x20, [sp, #696]
    ldr     x19, [sp, #688]
    add     sp, sp, #1024
    ret
