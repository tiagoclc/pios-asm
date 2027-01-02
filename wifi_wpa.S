.section .text,"ax",@progbits
// ============================================================
// wifi_wpa.S - Criptografia Wi-Fi WPA2/WPA3 (v0.12),
// assembly AArch64 proprio. Reutiliza as primitivas de
// tls_crypto.S (SHA-256/HMAC/HKDF, AES so-cifrar, bignum
// Montgomery e P-256 Jacobiano tc_*): este ficheiro tem de
// ser incluido DEPOIS de tls_crypto.S. crypto.S (ChaCha/
// X25519) nao e necessario aqui. Nenhum simbolo existente e
// redefinido; internos levam prefixo ww_.
// Provado isolado em tools/test_wifi_wpa.py (Unicorn,
// vetores oficiais + referencias independentes em Python).
// Nada testado em Pi real, sem driver/quadros 802.11 aqui:
// so as contas que o 4-way handshake e o SAE precisam.
// Creditos: Desenvolvido por tiagoclc
//
// REGRA DA SENHA: a senha/passphrase nunca e guardada por
// este codigo - nao ha buffers globais nem escrita em disco;
// vive so no buffer do chamador e em copias temporarias na
// pilha, apagadas antes do retorno (melhor esforco: os
// temporarios internos dos helpers tc_* nao sao auditados).
// Quem chama deve apagar a sua copia logo apos derivar a
// PMK/PT e nunca a persistir em texto simples.
//
// ABI PUBLICA (buffers do chamador, retorno w0=0 ok / -1
// invalido salvo nota; ponteiros nulos recusados salvo onde
// indicado; comprimentos fora dos limites -> -1 sem escrever
// a saida, salvo nota):
//
// SHA-1 / HMAC-SHA1 (FIPS 180-1 / RFC 2104; so para WPA2):
//   wifi_sha1(x0=buf,x1=len,x2=saida20)
//   wifi_hmac_sha1(x0=chave,x1=klen,x2=msg,x3=mlen,
//                  x4=saida20)
//   wifi_pbkdf2_hmac_sha1(x0=senha,x1=plen 1..128,
//        x2=salt,x3=slen 0..64,x4=iter 1..1000000,x5=saida,
//        x6=saida_len 1..128)              (RFC 8018)
//
// WPA2-PSK e 4-way handshake (IEEE 802.11-2020 12.7):
//   wifi_wpa2_pmk(x0=passphrase 8..63,x1=plen,
//        x2=ssid,x3=ssid_len 1..32,x4=pmk32)
//        PMK=PBKDF2-HMAC-SHA1(pass,ssid,4096,32). Passphrase
//        de 64 hex nao e aceite: isso ja e a PMK em bruto,
//        o chamador usa-a diretamente sem passar por aqui.
//   wifi_wpa_pmkid(x0=pmk32,x1=aa6,x2=spa6,x3=pmkid16)
//        HMAC-SHA1-128(PMK,"PMK Name"||AA||SPA)
//   wifi_wpa_prf_sha1(x0=chave,x1=klen 1..64,x2=rotulo,
//        x3=rotulo_len 0..64,x4=dados,x5=dados_len 0..256,
//        x6=saida,x7=saida_len 1..512)
//        PRF: HMAC-SHA1(K,rotulo||0x00||dados||contador_u8)
//        com contador a comecar em 0 (802.11 PRF). Rotulo/
//        dados podem ser NULL quando o comprimento e 0.
//   wifi_wpa_kdf_sha256(mesma assinatura; rotulo<=64,
//        contexto<=128, saida 1..1024)
//        KDF-Hash-Length: HMAC-SHA256(K,contador_le16||
//        rotulo||contexto||bits_le16), contador desde 1.
//   wifi_wpa_ptk_sha1(x0=pmk32,x1=aa6,x2=spa6,
//        x3=anonce32,x4=snonce32,x5=ptk,x6=ptk_len 16..80)
//        PTK=PRF-*(PMK,"Pairwise key expansion",
//        min(AA,SPA)||max||min(ANonce,SNonce)||max)
//        AKM 1/2 (802.1X/PSK). CCMP: 48 (KCK|KEK|TK 16+16+16)
//   wifi_wpa_ptk_sha256(idem, com KDF-Hash-Length)
//        AKM 5/6/8 (SHA256/SAE).
//   wifi_wpa_ptk_akm(idem + x7=akm) despacha pelos dois;
//        AKM fora de {1,2,5,6,8} -> -1.
//   wifi_wpa_akm_info(w0=akm) -> w0=versao_descritor (2/3)
//        ou -1, w1=kdf (1=PRF-SHA1,2=KDF-SHA256),
//        w2=mic (1=HMAC-SHA1-128,2=AES-CMAC). Pressupoe
//        cifra pairwise CCMP/GCMP; TKIP (descritor 1,
//        HMAC-MD5) e AKM FT/Suite-B/SHA384/OWE nao suportados.
//   wifi_wpa_mic_hmac_sha1(x0=kck16,x1=eapol,x2=len,
//        x3=mic16)   descritor 2: HMAC-SHA1 truncado a 16
//   wifi_wpa_mic_cmac(x0=kck16,x1=eapol,x2=len,x3=mic16)
//        descritor 3: AES-128-CMAC (RFC 4493)
//   wifi_wpa_mic(x0=kck16,w1=versao_descritor 2|3,
//        x2=eapol,x3=len 1..8192,x4=mic16)
//   wifi_wpa_mic_verify(x0=kck16,w1=versao,x2=eapol_com_
//        campo_mic_a_zeros,x3=len,x4=mic_esperado16)
//        -> 0/-1, comparacao em tempo constante. O chamador
//        zera o campo MIC numa copia do quadro antes; o
//        comprimento e o do quadro EAPOL tal como transmitido.
//
// AES bloco / CMAC / keywrap da GTK (RFC 3394):
//   wifi_aes_block_encrypt(x0=chave,x1=klen 16|32,
//        x2=entrada16,x3=saida16)  (reusa tc_aes_*)
//   wifi_aes_block_decrypt(idem; inverso novo aqui, a
//        S-box inversa e procurada na tc_aes_sbox)
//   wifi_aes_cmac(x0=chave,x1=klen 16|32,x2=msg,x3=len,
//        x4=saida16)
//   wifi_wpa_gtk_wrap(x0=kek,x1=keklen 16|32,x2=claro,
//        x3=len multiplo de 8, 16..256,x4=saida)
//        -> w0=len+8 ou -1   (alias wifi_wpa_key_wrap)
//   wifi_wpa_gtk_unwrap(x0=kek,x1=keklen,x2=embrulhado,
//        x3=len multiplo de 8, 24..264,x4=saida)
//        -> w0=len-8 ou -1; com integridade errada a saida
//        e zerada. (alias wifi_wpa_key_unwrap)
//        GTK tipica: 16 -> embrulhada 24; 32 -> 40.
//
// SAE Dragonfly grupo 19 (P-256), IEEE 802.11-2020 12.4.
// Pontos/escalares big-endian; ponto = X32||Y32 (sem 0x04,
// como o commit-element no ar). So grupo 19 e SHA-256:
// grupos 20/21 (P-384/P-521), MODP, SAE-PK e AKM 25
// (SHA-384) fora de ambito.
//   wifi_sae_pt_h2e(x0=senha,x1=plen 1..63,
//        x2=identificador_ou_NULL,x3=id_len 0..32,
//        x4=ssid,x5=ssid_len 1..32,x6=pt64)
//        Hash-to-element: pwd-seed=HKDF-Extract(SSID,
//        senha[||id]); u1/u2=HKDF-Expand(pwd-seed,"SAE Hash
//        to Element u1 P1"/"... u2 P2",48) mod p;
//        PT=SSWU(u1)+SSWU(u2) (RFC 9380 6.6.2, Z=-10,
//        sgn0=LSB). PT vale como segredo equivalente a
//        senha: nao guardar em texto simples.
//   wifi_sae_pwe_h2e(x0=pt64,x1=mac_a6,x2=mac_b6,
//        x3=pwe64)
//        val=HMAC-SHA256(0^32,max(MAC)||min(MAC));
//        PWE=((val mod (r-1))+1)*PT
//   wifi_sae_pwe_hnp(x0=senha,x1=plen,x2=id,x3=id_len,
//        x4=mac_a6,x5=mac_b6,x6=pwe64)
//        Hunting-and-pecking (legado, so interop; preferir
//        H2E): pwd-seed=HMAC-SHA256(max||min,senha[||id]||
//        contador); pwd-value=KDF-256(pwd-seed,"SAE Hunting
//        and Pecking",p); primeiro x<p com y na curva,
//        paridade de y = LSB(pwd-seed). Corre sempre >=40
//        iteracoes com o mesmo trabalho (mitigacao
//        Dragonblood, sem auditoria de canais laterais).
//   wifi_sae_commit(x0=pwe64,x1=rand32,x2=mask32,
//        x3=commit_scalar32,x4=commit_element64)
//        scalar=(rand+mask) mod r; element=-(mask*PWE).
//        rand/mask em [1,r) e scalar>1, senao -1 (sortear
//        outra vez). Aleatoriedade e do chamador (CSPRNG,
//        nunca reutilizar; apagar rand/mask apos o uso,
//        mask logo apos o commit).
//   wifi_sae_commit_validate(x0=scalar_proprio32,
//        x1=element_proprio64,x2=scalar_par32,
//        x3=element_par64) -> 0/-1
//        scalar do par em (1,r), element na curva e commit
//        do par diferente do proprio (anti-reflexao).
//   wifi_sae_shared_secret(x0=pwe64,x1=rand32,
//        x2=scalar_par32,x3=element_par64,x4=kx32)
//        K=rand*(scalar_par*PWE+element_par); saida=x(K);
//        K infinito -> -1.
//   wifi_sae_kck_pmk(x0=kx32,x1=scalar_proprio32,
//        x2=scalar_par32,x3=kck32,x4=pmk32,
//        x5=pmkid16_ou_NULL)
//        keyseed=HMAC-SHA256(0^32,kx); KCK||PMK=KDF-512(
//        keyseed,"SAE KCK and PMK",(scalar+scalar_par) mod r);
//        PMKID=primeiros 16 bytes dessa soma.
//   wifi_sae_confirm(x0=kck32,w1=send_confirm 1..65535,
//        x2=scalar_proprio32,x3=element_proprio64,
//        x4=scalar_par32,x5=element_par64,x6=confirm32)
//        HMAC-SHA256(KCK,send_confirm_le16||scalar||
//        element||scalar_par||element_par)
//   wifi_sae_confirm_verify(idem + x7=confirm_esperado32)
//        -> 0/-1, comparacao em tempo constante.
//
// NOTA de integracao: tc_sha256_block/tc_sha512_block de
// tls_crypto.S usam x27/x28 sem os guardar; este ficheiro
// nao mantem valores vivos nesses registos atraves de
// chamadas de hash (quem integrar deve fazer o mesmo).
// LIMITES honestos: AES por tabela (fuga por cache, como
// tls_crypto.S); escalares P-256 com soma completa sempre
// executada (tc_ec_*), mas sem auditoria de canais laterais;
// pilha maxima ~5 KB (SAE/SSWU; PBKDF2/PTK/MIC <1 KB).
// ============================================================

// ---------- utilitarios internos ----------
ww_memcmp:                          // x0=a x1=b x2=len -> w0
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    3f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.hi    2f
    b.lo    4f
    add     x3, x3, #1
    b       1b
2:  mov     w0, #1
    ret
4:  mov     w0, #-1
    ret
3:  mov     w0, #0
    ret

// ============================================================
// SHA-1 (ctx 128 B: estado5*u32 +0, total u64 +32,
// buf64 +40, buflen u32 +104)
// ============================================================
ww_sha1_block:                      // x0=estado x1=bloco64
    sub     sp, sp, #416            // regs[0..63] x30[64]
                                    // W[80..399]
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
    ldr     w9, [x20, w21, uxtw #2]
    rev     w9, w9
    add     x10, sp, #80
    str     w9, [x10, w21, uxtw #2]
    add     w21, w21, #1
    b       1b
2:  cmp     w21, #80
    b.ge    3f
    add     x10, sp, #80
    sub     w11, w21, #3
    ldr     w9, [x10, w11, uxtw #2]
    sub     w11, w21, #8
    ldr     w12, [x10, w11, uxtw #2]
    eor     w9, w9, w12
    sub     w11, w21, #14
    ldr     w12, [x10, w11, uxtw #2]
    eor     w9, w9, w12
    sub     w11, w21, #16
    ldr     w12, [x10, w11, uxtw #2]
    eor     w9, w9, w12
    ror     w9, w9, #31             // rol 1
    str     w9, [x10, w21, uxtw #2]
    add     w21, w21, #1
    b       2b
3:  ldr     w21, [x19]              // a..e em w21..w25
    ldr     w22, [x19, #4]
    ldr     w23, [x19, #8]
    ldr     w24, [x19, #12]
    ldr     w25, [x19, #16]
    mov     w26, #0                 // t
4:  cmp     w26, #80
    b.ge    9f
    cmp     w26, #20
    b.ge    5f
    and     w9, w22, w23            // f=Ch, k=5a827999
    bic     w10, w24, w22
    orr     w9, w9, w10
    movz    w11, #31129
    movk    w11, #23170, lsl #16
    b       8f
5:  cmp     w26, #40
    b.ge    6f
    eor     w9, w22, w23            // f=Parity
    eor     w9, w9, w24
    movz    w11, #60321
    movk    w11, #28377, lsl #16
    b       8f
6:  cmp     w26, #60
    b.ge    7f
    and     w9, w22, w23            // f=Maj
    and     w10, w22, w24
    orr     w9, w9, w10
    and     w10, w23, w24
    orr     w9, w9, w10
    movz    w11, #48348
    movk    w11, #36635, lsl #16
    b       8f
7:  eor     w9, w22, w23
    eor     w9, w9, w24
    movz    w11, #49622
    movk    w11, #51810, lsl #16
8:  ror     w12, w21, #27           // rol(a,5)
    add     w12, w12, w9
    add     w12, w12, w25
    add     w12, w12, w11
    add     x10, sp, #80
    ldr     w13, [x10, w26, uxtw #2]
    add     w12, w12, w13           // temp
    mov     w25, w24                // e=d
    mov     w24, w23                // d=c
    ror     w23, w22, #2            // c=rol(b,30)
    mov     w22, w21                // b=a
    mov     w21, w12                // a=temp
    add     w26, w26, #1
    b       4b
9:  ldr     w9, [x19]
    add     w9, w9, w21
    str     w9, [x19]
    ldr     w9, [x19, #4]
    add     w9, w9, w22
    str     w9, [x19, #4]
    ldr     w9, [x19, #8]
    add     w9, w9, w23
    str     w9, [x19, #8]
    ldr     w9, [x19, #12]
    add     w9, w9, w24
    str     w9, [x19, #12]
    ldr     w9, [x19, #16]
    add     w9, w9, w25
    str     w9, [x19, #16]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #416
    ret

ww_sha1_init:                       // x0=ctx
    movz    w9, #8961
    movk    w9, #26437, lsl #16
    str     w9, [x0]
    movz    w9, #43913
    movk    w9, #61389, lsl #16
    str     w9, [x0, #4]
    movz    w9, #56574
    movk    w9, #39098, lsl #16
    str     w9, [x0, #8]
    movz    w9, #21622
    movk    w9, #4146, lsl #16
    str     w9, [x0, #12]
    movz    w9, #57840
    movk    w9, #50130, lsl #16
    str     w9, [x0, #16]
    str     xzr, [x0, #32]          // total
    str     wzr, [x0, #104]         // buflen
    ret

ww_sha1_update:                     // x0=ctx x1=buf x2=len
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     x9, [x19, #32]
    add     x9, x9, x21
    str     x9, [x19, #32]
    ldr     w22, [x19, #104]        // buflen
    cbz     w22, 3f
    mov     x9, #64
    sub     x9, x9, x22             // falta
    cmp     x9, x21
    csel    x9, x9, x21, le         // take=min
    add     x0, x19, #40
    add     x0, x0, x22
    mov     x1, x20
    mov     x2, x9
    mov     x22, x9
    bl      tc_memcpy
    add     x20, x20, x22
    sub     x21, x21, x22
    ldr     w9, [x19, #104]
    add     w9, w9, w22
    str     w9, [x19, #104]
    cmp     x9, #64
    b.lt    9f
    mov     x0, x19
    add     x1, x19, #40
    bl      ww_sha1_block
    str     wzr, [x19, #104]
3:  cmp     x21, #64
    b.lt    5f
    mov     x0, x19
    mov     x1, x20
    bl      ww_sha1_block
    add     x20, x20, #64
    sub     x21, x21, #64
    b       3b
5:  cbz     x21, 9f
    add     x0, x19, #40
    mov     x1, x20
    mov     x2, x21
    bl      tc_memcpy
    str     w21, [x19, #104]
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

ww_sha1_final:                      // x0=ctx x1=saida20
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    ldr     x21, [x19, #32]         // total
    ldr     w9, [x19, #104]
    add     x10, x19, #40
    mov     w11, #0x80
    strb    w11, [x10, x9]
    add     w9, w9, #1
    cmp     w9, #56
    b.le    4f
1:  cmp     w9, #64
    b.ge    2f
    strb    wzr, [x10, x9]
    add     w9, w9, #1
    b       1b
2:  mov     x0, x19
    add     x1, x19, #40
    bl      ww_sha1_block
    mov     w9, #0
    add     x10, x19, #40
4:  cmp     w9, #56
    b.ge    5f
    strb    wzr, [x10, x9]
    add     w9, w9, #1
    b       4b
5:  lsl     x11, x21, #3            // bits BE64
    rev     x11, x11
    str     x11, [x10, #56]
    mov     x0, x19
    add     x1, x19, #40
    bl      ww_sha1_block
    mov     w9, #0
6:  cmp     w9, #20
    b.ge    7f
    ldr     w11, [x19, x9]
    rev     w11, w11
    str     w11, [x20, x9]
    add     w9, w9, #4
    b       6b
7:  mov     x0, x19                 // apagar ctx
    mov     x1, #128
    bl      tc_bzero
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

wifi_sha1:                          // x0=buf x1=len x2=saida20
    cbz     x0, 90f
    cbz     x2, 90f
    sub     sp, sp, #192            // regs[0..63] ctx[64..191]
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64
    bl      ww_sha1_init
    add     x0, sp, #64
    mov     x1, x19
    mov     x2, x20
    bl      ww_sha1_update
    add     x0, sp, #64
    mov     x1, x21
    bl      ww_sha1_final
    mov     w0, #0
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #192
    ret
90: mov     w0, #-1
    ret

// HMAC-SHA1 incremental interno: ctx 256 B =
// sha1ctx[0..127] opad[128..191] (resto livre)
ww_hmac_sha1_init:                  // x0=ctx x1=chave x2=klen
    sub     sp, sp, #192            // regs[0..63] kb[64..127]
                                    // pad[128..191]
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0                 // ctx
    mov     x20, x1                 // chave
    mov     x21, x2                 // klen
    add     x0, sp, #64
    mov     x1, #64
    bl      tc_bzero
    cmp     x21, #64
    b.le    1f
    mov     x0, x20                 // chave longa: hash dela
    mov     x1, x21
    add     x2, sp, #64
    bl      wifi_sha1
    b       2f
1:  add     x0, sp, #64
    mov     x1, x20
    mov     x2, x21
    bl      tc_memcpy
2:  mov     x9, #0                  // opad guardado no ctx
3:  cmp     x9, #64
    b.ge    4f
    add     x10, sp, #64
    ldrb    w11, [x10, x9]
    mov     w12, #0x5c
    eor     w12, w11, w12
    add     x10, x19, #128
    strb    w12, [x10, x9]
    mov     w12, #0x36
    eor     w12, w11, w12
    add     x10, sp, #128
    strb    w12, [x10, x9]
    add     x9, x9, #1
    b       3b
4:  mov     x0, x19
    bl      ww_sha1_init
    mov     x0, x19
    add     x1, sp, #128
    mov     x2, #64
    bl      ww_sha1_update
    add     x0, sp, #64              // apagar kb+ipad
    mov     x1, #128
    bl      tc_bzero
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #192
    ret

ww_hmac_sha1_update:                // x0=ctx x1=buf x2=len
    b       ww_sha1_update

ww_hmac_sha1_final:                 // x0=ctx x1=saida20
    sub     sp, sp, #128            // regs[0..63] inner[64..83]
    stp     x19, x20, [sp]
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x0, x19
    add     x1, sp, #64
    bl      ww_sha1_final           // apaga sha1ctx interno
    mov     x0, x19
    bl      ww_sha1_init
    mov     x0, x19
    add     x1, x19, #128
    mov     x2, #64
    bl      ww_sha1_update
    mov     x0, x19
    add     x1, sp, #64
    mov     x2, #20
    bl      ww_sha1_update
    mov     x0, x19
    mov     x1, x20
    bl      ww_sha1_final
    add     x0, x19, #128           // apagar opad
    mov     x1, #64
    bl      tc_bzero
    add     x0, sp, #64
    mov     x1, #20
    bl      tc_bzero
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #128
    ret

wifi_hmac_sha1:                     // x0=chave x1=klen x2=msg
                                    // x3=mlen x4=saida20
    cbz     x0, 90f
    cbz     x2, 90f
    cbz     x4, 90f
    sub     sp, sp, #384            // regs[0..63] ctx[64..319]
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    add     x0, sp, #64
    mov     x1, x19
    mov     x2, x20
    bl      ww_hmac_sha1_init
    add     x0, sp, #64
    mov     x1, x21
    mov     x2, x22
    bl      ww_hmac_sha1_update
    add     x0, sp, #64
    mov     x1, x23
    bl      ww_hmac_sha1_final
    mov     w0, #0
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret
90: mov     w0, #-1
    ret

// ============================================================
// PBKDF2-HMAC-SHA1 / PMK WPA2
// ============================================================
wifi_pbkdf2_hmac_sha1:
    // x0=senha x1=plen x2=salt x3=slen x4=iter x5=saida
    // x6=saida_len
    cbz     x0, 90f
    cbz     x5, 90f
    cmp     x1, #1
    b.lo    90f
    cmp     x1, #128
    b.hi    90f
    cmp     x3, #64
    b.hi    90f
    cbz     x3, 1f
    cbz     x2, 90f
1:  cbz     x4, 90f
    movz    x9, #16960
    movk    x9, #15, lsl #16
    cmp     x4, x9
    b.hi    90f
    cmp     x6, #1
    b.lo    90f
    cmp     x6, #128
    b.hi    90f
    // frame 640: regs[0..95] ctx[96..351] U[352..371]
    //            T[384..403] contador_be[416..419]
    sub     sp, sp, #640
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x30, [sp, #64]
    mov     x19, x0                 // senha
    mov     x20, x1                 // plen
    mov     x21, x2                 // salt
    mov     x22, x3                 // slen
    mov     x23, x4                 // iter
    mov     x24, x5                 // saida
    mov     x25, x6                 // restante
    mov     w26, #1                 // bloco i
2:  cbz     x25, 9f
    add     x0, sp, #416            // contador BE32
    rev     w9, w26
    str     w9, [x0]
    add     x0, sp, #96
    mov     x1, x19
    mov     x2, x20
    bl      ww_hmac_sha1_init
    add     x0, sp, #96
    mov     x1, x21
    mov     x2, x22
    bl      ww_hmac_sha1_update
    add     x0, sp, #96
    add     x1, sp, #416
    mov     x2, #4
    bl      ww_hmac_sha1_update
    add     x0, sp, #96
    add     x1, sp, #352            // U1
    bl      ww_hmac_sha1_final
    add     x0, sp, #384            // T=U1
    add     x1, sp, #352
    mov     x2, #20
    bl      tc_memcpy
    mov     x27, #1                 // iteracao feita
3:  cmp     x27, x23
    b.ge    5f
    add     x0, sp, #96
    mov     x1, x19
    mov     x2, x20
    bl      ww_hmac_sha1_init
    add     x0, sp, #96
    add     x1, sp, #352
    mov     x2, #20
    bl      ww_hmac_sha1_update
    add     x0, sp, #96
    add     x1, sp, #352            // U novo (final le ctx,
    bl      ww_hmac_sha1_final      // nao U: seguro)
    mov     x9, #0                  // T ^= U
4:  cmp     x9, #20
    b.ge    41f
    add     x10, sp, #384
    ldrb    w11, [x10, x9]
    add     x10, sp, #352
    ldrb    w12, [x10, x9]
    eor     w11, w11, w12
    add     x10, sp, #384
    strb    w11, [x10, x9]
    add     x9, x9, #1
    b       4b
41: add     x27, x27, #1
    b       3b
5:  mov     x9, #20                 // copiar min(20,restante)
    cmp     x25, x9
    csel    x9, x25, x9, lo
    mov     x0, x24
    add     x1, sp, #384
    mov     x2, x9
    mov     x27, x9
    bl      tc_memcpy
    add     x24, x24, x27
    sub     x25, x25, x27
    add     w26, w26, #1
    b       2b
9:  add     x0, sp, #96             // apagar ctx/U/T
    mov     x1, #384
    bl      tc_bzero
    mov     w0, #0
    ldp     x27, x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #640
    ret
90: mov     w0, #-1
    ret

wifi_wpa2_pmk:                      // x0=pass x1=plen x2=ssid
                                    // x3=ssid_len x4=pmk32
    cbz     x0, 90f
    cbz     x2, 90f
    cbz     x4, 90f
    cmp     x1, #8
    b.lo    90f
    cmp     x1, #63
    b.hi    90f
    cmp     x3, #1
    b.lo    90f
    cmp     x3, #32
    b.hi    90f
    mov     x6, #32                 // saida_len
    mov     x5, x4                  // saida
    mov     x4, #4096               // iter
    b       wifi_pbkdf2_hmac_sha1
90: mov     w0, #-1
    ret

wifi_wpa_pmkid:                     // x0=pmk32 x1=aa x2=spa
                                    // x3=pmkid16
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    // frame 512: regs[0..63] ctx[64..319] msg[320..339]
    //            digest[352..371]
    sub     sp, sp, #512
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, sp, #320
    adrp    x1, ww_str_pmk_name
    add     x1, x1, :lo12:ww_str_pmk_name
    mov     x2, #8
    bl      tc_memcpy
    add     x0, sp, #328
    mov     x1, x20
    mov     x2, #6
    bl      tc_memcpy
    add     x0, sp, #334
    mov     x1, x21
    mov     x2, #6
    bl      tc_memcpy
    add     x0, sp, #64
    mov     x1, x19
    mov     x2, #32
    bl      ww_hmac_sha1_init
    add     x0, sp, #64
    add     x1, sp, #320
    mov     x2, #20
    bl      ww_hmac_sha1_update
    add     x0, sp, #64
    add     x1, sp, #352
    bl      ww_hmac_sha1_final
    mov     x0, x22
    add     x1, sp, #352
    mov     x2, #16
    bl      tc_memcpy
    add     x0, sp, #64
    mov     x1, #384
    bl      tc_bzero
    mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #512
    ret
90: mov     w0, #-1
    ret

// ============================================================
// PRF-SHA1 (802.11) e KDF-Hash-Length SHA-256
// ============================================================
wifi_wpa_prf_sha1:
    // x0=chave x1=klen x2=rotulo x3=rlen x4=dados x5=dlen
    // x6=saida x7=saida_len
    cbz     x0, 90f
    cbz     x6, 90f
    cmp     x1, #1
    b.lo    90f
    cmp     x1, #64
    b.hi    90f
    cmp     x3, #64
    b.hi    90f
    cmp     x5, #256
    b.hi    90f
    cmp     x7, #1
    b.lo    90f
    cmp     x7, #512
    b.hi    90f
    cbz     x3, 1f
    cbz     x2, 90f
1:  cbz     x5, 2f
    cbz     x4, 90f
2:  // frame 768: regs[0..111] ctx[128..383] digest[384..403]
    //            zero_e_contador[416..417]
    sub     sp, sp, #768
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
    mov     x23, x4
    mov     x24, x5
    mov     x25, x6                 // saida (avanca)
    mov     x26, x7                 // restante
    mov     w27, #0                 // contador desde 0
    strb    wzr, [sp, #416]         // separador 0x00
3:  cbz     x26, 9f
    add     x0, sp, #128
    mov     x1, x19
    mov     x2, x20
    bl      ww_hmac_sha1_init
    add     x0, sp, #128
    mov     x1, x21
    mov     x2, x22
    bl      ww_hmac_sha1_update
    add     x0, sp, #128
    add     x1, sp, #416
    mov     x2, #1
    bl      ww_hmac_sha1_update
    add     x0, sp, #128
    mov     x1, x23
    mov     x2, x24
    bl      ww_hmac_sha1_update
    strb    w27, [sp, #417]
    add     x0, sp, #128
    add     x1, sp, #417
    mov     x2, #1
    bl      ww_hmac_sha1_update
    add     x0, sp, #128
    add     x1, sp, #384
    bl      ww_hmac_sha1_final
    mov     x9, #20
    cmp     x26, x9
    csel    x9, x26, x9, lo
    mov     x0, x25
    add     x1, sp, #384
    mov     x2, x9
    mov     x28, x9
    bl      tc_memcpy
    add     x25, x25, x28
    sub     x26, x26, x28
    add     w27, w27, #1
    b       3b
9:  add     x0, sp, #128
    mov     x1, #320
    bl      tc_bzero
    mov     w0, #0
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret
90: mov     w0, #-1
    ret

wifi_wpa_kdf_sha256:
    // x0=chave x1=klen x2=rotulo x3=rlen x4=contexto x5=clen
    // x6=saida x7=saida_len
    cbz     x0, 90f
    cbz     x6, 90f
    cmp     x1, #1
    b.lo    90f
    cmp     x1, #64
    b.hi    90f
    cmp     x3, #64
    b.hi    90f
    cmp     x5, #128
    b.hi    90f
    cmp     x7, #1
    b.lo    90f
    cmp     x7, #1024
    b.hi    90f
    cbz     x3, 1f
    cbz     x2, 90f
1:  cbz     x5, 2f
    cbz     x4, 90f
2:  // frame 512: regs[0..111] msg[128..323] digest[336..367]
    sub     sp, sp, #512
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
    mov     x23, x4
    mov     x24, x5
    mov     x25, x6
    mov     x26, x7                 // restante
    str     x7, [sp, #88]           // total (bits no fim)
    mov     w9, #1                  // contador desde 1
    str     w9, [sp, #104]
3:  cbz     x26, 9f
    add     x9, sp, #128            // msg = ctr_le16||rotulo
    ldr     w10, [sp, #104]
    strh    w10, [x9]               //       ||contexto||bits
    add     x0, sp, #130
    mov     x1, x21
    mov     x2, x22
    bl      tc_memcpy
    add     x0, sp, #130
    add     x0, x0, x22
    mov     x1, x23
    mov     x2, x24
    bl      tc_memcpy
    add     x9, sp, #130
    add     x9, x9, x22
    add     x9, x9, x24
    ldr     w10, [sp, #88]
    lsl     w10, w10, #3            // bits le16
    strh    w10, [x9]
    mov     x0, x19                 // tls_hmac_sha256(chave,
    mov     x1, x20                 //  klen,msg,mlen,digest)
    add     x2, sp, #128
    add     x3, x22, x24
    add     x3, x3, #4
    add     x4, sp, #336
    bl      tls_hmac_sha256
    mov     x9, #32
    cmp     x26, x9
    csel    x9, x26, x9, lo
    mov     x0, x25
    add     x1, sp, #336
    mov     x2, x9
    str     x9, [sp, #96]
    bl      tc_memcpy
    ldr     x9, [sp, #96]
    add     x25, x25, x9
    sub     x26, x26, x9
    ldr     w9, [sp, #104]
    add     w9, w9, #1
    str     w9, [sp, #104]
    b       3b
9:  add     x0, sp, #128
    mov     x1, #256
    bl      tc_bzero
    mov     w0, #0
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #512
    ret
90: mov     w0, #-1
    ret

// contexto PTK: min(AA,SPA)||max||min(AN,SNonce)||max (76 B)
// x0=aa x1=spa x2=anonce x3=snonce x4=saida76
ww_ptk_context:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x0, x19
    mov     x1, x20
    mov     x2, #6
    bl      ww_memcmp
    cmp     w0, #0
    b.gt    1f                      // aa>spa: min=spa
    mov     x0, x23
    mov     x1, x19
    mov     x2, #6
    bl      tc_memcpy
    add     x0, x23, #6
    mov     x1, x20
    mov     x2, #6
    bl      tc_memcpy
    b       2f
1:  mov     x0, x23
    mov     x1, x20
    mov     x2, #6
    bl      tc_memcpy
    add     x0, x23, #6
    mov     x1, x19
    mov     x2, #6
    bl      tc_memcpy
2:  mov     x0, x21
    mov     x1, x22
    mov     x2, #32
    bl      ww_memcmp
    cmp     w0, #0
    b.gt    3f
    add     x0, x23, #12
    mov     x1, x21
    mov     x2, #32
    bl      tc_memcpy
    add     x0, x23, #44
    mov     x1, x22
    mov     x2, #32
    bl      tc_memcpy
    b       4f
3:  add     x0, x23, #12
    mov     x1, x22
    mov     x2, #32
    bl      tc_memcpy
    add     x0, x23, #44
    mov     x1, x21
    mov     x2, #32
    bl      tc_memcpy
4:  ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

// PTK comum: w8=1 PRF-SHA1, w8=2 KDF-SHA256 (chamadas so
// dos wrappers abaixo, registos como na ABI publica)
ww_ptk_common:
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    cbz     x4, 90f
    cbz     x5, 90f
    cmp     x6, #16
    b.lo    90f
    cmp     x6, #80
    b.hi    90f
    // frame 256: regs[0..95] contexto[96..171]
    sub     sp, sp, #256
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    str     w8, [sp, #72]
    mov     x19, x0                 // pmk
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x24, x5                 // ptk
    mov     x25, x6                 // len
    mov     x0, x20
    mov     x1, x21
    mov     x2, x22
    mov     x3, x23
    add     x4, sp, #96
    bl      ww_ptk_context
    mov     x0, x19
    mov     x1, #32
    adrp    x2, ww_str_pairwise
    add     x2, x2, :lo12:ww_str_pairwise
    mov     x3, #22
    add     x4, sp, #96
    mov     x5, #76
    mov     x6, x24
    mov     x7, x25
    ldr     w9, [sp, #72]
    cmp     w9, #2
    b.eq    1f
    bl      wifi_wpa_prf_sha1
    b       2f
1:  bl      wifi_wpa_kdf_sha256
2:  mov     x26, x0
    add     x0, sp, #96
    mov     x1, #80
    bl      tc_bzero
    mov     w0, w26
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #256
    ret
90: mov     w0, #-1
    ret

wifi_wpa_ptk_sha1:
    mov     w8, #1
    b       ww_ptk_common
wifi_wpa_ptk_sha256:
    mov     w8, #2
    b       ww_ptk_common

wifi_wpa_akm_info:                  // w0=akm -> w0,w1,w2
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    1f
    cmp     w0, #5
    b.eq    2f
    cmp     w0, #6
    b.eq    2f
    cmp     w0, #8
    b.eq    2f
    mov     w0, #-1
    mov     w1, #0
    mov     w2, #0
    ret
1:  mov     w0, #2                  // descritor 2
    mov     w1, #1                  // PRF-SHA1
    mov     w2, #1                  // HMAC-SHA1-128
    ret
2:  mov     w0, #3                  // descritor 3
    mov     w1, #2                  // KDF-SHA256
    mov     w2, #2                  // AES-CMAC
    ret

wifi_wpa_ptk_akm:                   // ABI PTK + x7=akm
    sub     sp, sp, #64             // akm_info devolve w0-w2:
    str     x30, [sp]               // guardar x0-x2 (pmk/aa/spa)
    stp     x0, x1, [sp, #8]
    str     x2, [sp, #24]
    mov     w0, w7
    bl      wifi_wpa_akm_info
    cmp     w0, #0
    b.lt    90f
    mov     w8, w1                  // kdf
    ldp     x0, x1, [sp, #8]
    ldr     x2, [sp, #24]
    ldr     x30, [sp]
    add     sp, sp, #64
    b       ww_ptk_common
90: mov     w0, #-1
    ldr     x30, [sp]
    add     sp, sp, #64
    ret

// ============================================================
// MIC EAPOL
// ============================================================
wifi_wpa_mic_hmac_sha1:             // x0=kck16 x1=eapol
                                    // x2=len x3=mic16
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x3, 90f
    cmp     x2, #1
    b.lo    90f
    movz    x9, #8192
    cmp     x2, x9
    b.hi    90f
    // frame 512: regs[0..63] ctx[64..319] digest[320..339]
    sub     sp, sp, #512
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    add     x0, sp, #64
    mov     x1, x19
    mov     x2, #16
    bl      ww_hmac_sha1_init
    add     x0, sp, #64
    mov     x1, x20
    mov     x2, x21
    bl      ww_hmac_sha1_update
    add     x0, sp, #64
    add     x1, sp, #320
    bl      ww_hmac_sha1_final
    mov     x0, x22
    add     x1, sp, #320
    mov     x2, #16
    bl      tc_memcpy
    add     x0, sp, #64
    mov     x1, #320
    bl      tc_bzero
    mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #512
    ret
90: mov     w0, #-1
    ret

wifi_wpa_mic_cmac:                  // x0=kck16 x1=eapol
                                    // x2=len x3=mic16
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x3, 90f
    cmp     x2, #1
    b.lo    90f
    movz    x9, #8192
    cmp     x2, x9
    b.hi    90f
    mov     x4, x3
    mov     x3, x2
    mov     x2, x1
    mov     x1, #16
    b       wifi_aes_cmac
90: mov     w0, #-1
    ret

wifi_wpa_mic:                       // x0=kck w1=desc x2=eapol
                                    // x3=len x4=mic16
    cmp     w1, #2
    b.eq    1f
    cmp     w1, #3
    b.eq    2f
    mov     w0, #-1
    ret
1:  mov     x1, x2                  // -> kck,eapol,len,mic
    mov     x2, x3
    mov     x3, x4
    b       wifi_wpa_mic_hmac_sha1
2:  mov     x1, x2
    mov     x2, x3
    mov     x3, x4
    b       wifi_wpa_mic_cmac

wifi_wpa_mic_verify:                // x0=kck w1=desc x2=eapol
                                    // x3=len x4=esperado16
    cbz     x4, 90f
    sub     sp, sp, #128            // regs[0..63] mic[64..79]
    stp     x19, x30, [sp]
    mov     x19, x4
    add     x4, sp, #64
    bl      wifi_wpa_mic
    cbnz    w0, 9f
    add     x0, sp, #64
    mov     x1, x19
    mov     x2, #16
    bl      tc_ct_diff
    cmp     w0, #0
    cset    w0, ne
    neg     w0, w0                  // 0 igual, -1 diferente
9:  str     w0, [sp, #16]
    add     x0, sp, #64
    mov     x1, #16
    bl      tc_bzero
    ldr     w0, [sp, #16]
    ldp     x19, x30, [sp]
    add     sp, sp, #128
    ret
90: mov     w0, #-1
    ret

// ============================================================
// AES bloco (cifrar reusa tc_*; decifrar novo), CMAC,
// keywrap RFC 3394
// ============================================================
ww_aes_setup:                       // x0=chave x1=klen x2=rk240
                                    // -> w0=Nr ou -1
    cmp     x1, #16
    b.eq    1f
    cmp     x1, #32
    b.eq    2f
    mov     w0, #-1
    ret
1:  mov     w9, #4
    b       3f
2:  mov     w9, #8
3:  mov     x10, x2                 // tc_aes_expand(chave,rk,Nk)
    mov     x1, x10
    mov     w2, w9
    b       tc_aes_expand

wifi_aes_block_encrypt:             // x0=chave x1=klen
                                    // x2=entrada x3=saida
    cbz     x0, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    sub     sp, sp, #384            // regs[0..63] rk[64..303]
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x2
    mov     x20, x3
    mov     w21, #-1
    add     x2, sp, #64
    bl      ww_aes_setup
    cmp     w0, #0
    b.lt    91f
    mov     w21, w0
    add     x0, sp, #64
    mov     w1, w21
    mov     x2, x19
    mov     x3, x20
    bl      tc_aes_block
    mov     w21, #0
91: add     x0, sp, #64
    mov     x1, #240
    bl      tc_bzero
    mov     w0, w21
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret
90: mov     w0, #-1
    ret

ww_gf_mul:                          // w0=a w1=b -> w0=a*b GF
    mov     w2, #0                  // resultado
    mov     w3, #8
1:  tst     w1, #1
    b.eq    2f
    eor     w2, w2, w0
2:  tst     w0, #0x80
    lsl     w0, w0, #1
    and     w0, w0, #0xff
    b.eq    3f
    mov     w4, #0x1b
    eor     w0, w0, w4
3:  lsr     w1, w1, #1
    subs    w3, w3, #1
    b.ne    1b
    mov     w0, w2
    ret

// decifrar bloco: x0=rk w1=Nr x2=entrada x3=saida
// estado[sp+64..79] tmp[sp+80..95]; helpers usam este frame
ww_aes_dec_block:
    sub     sp, sp, #160
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // rk
    mov     w20, w1                 // Nr
    mov     x22, x3                 // saida
    add     x0, sp, #64
    mov     x1, x2
    mov     x2, #16
    bl      tc_memcpy
    mov     w21, w20                // ronda = Nr
    bl      ww_aes_addround_dec
1:  sub     w21, w21, #1
    cmp     w21, #1
    b.lt    2f
    bl      ww_aes_invshift
    bl      ww_aes_invsub
    bl      ww_aes_addround_dec
    bl      ww_aes_invmix
    b       1b
2:  bl      ww_aes_invshift
    bl      ww_aes_invsub
    mov     w21, #0
    bl      ww_aes_addround_dec
    mov     x0, x22
    add     x1, sp, #64
    mov     x2, #16
    bl      tc_memcpy
    add     x0, sp, #64
    mov     x1, #32
    bl      tc_bzero
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #160
    ret

ww_aes_addround_dec:                // x19=rk w21=ronda
    lsl     w10, w21, #4
    add     x10, x19, x10
    mov     w11, #0
1:  cmp     w11, #16
    b.ge    2f
    add     x12, sp, #64
    ldrb    w13, [x12, x11]
    ldrb    w14, [x10, x11]
    eor     w13, w13, w14
    strb    w13, [x12, x11]
    add     w11, w11, #1
    b       1b
2:  ret

ww_aes_invshift:                    // linha r roda p/ direita r
    mov     w13, #0                 // i=linha+4*coluna (dst)
1:  cmp     w13, #16
    b.ge    2f
    and     w14, w13, #3            // linha
    lsr     w15, w13, #2            // coluna dst
    sub     w15, w15, w14
    and     w15, w15, #3            // coluna fonte
    lsl     w15, w15, #2
    add     w15, w15, w14
    add     x11, sp, #64
    ldrb    w16, [x11, x15]
    add     x12, sp, #80
    strb    w16, [x12, x13]
    add     w13, w13, #1
    b       1b
2:  mov     w13, #0
3:  cmp     w13, #16
    b.ge    4f
    add     x12, sp, #80
    ldrb    w16, [x12, x13]
    add     x11, sp, #64
    strb    w16, [x11, x13]
    add     w13, w13, #1
    b       3b
4:  ret

ww_aes_invsub:                      // S-box inversa por procura
    mov     w13, #0
1:  cmp     w13, #16
    b.ge    9f
    add     x11, sp, #64
    ldrb    w14, [x11, x13]         // byte a inverter
    adrp    x10, tc_aes_sbox
    add     x10, x10, :lo12:tc_aes_sbox
    mov     w15, #0
2:  ldrb    w16, [x10, x15]
    cmp     w16, w14
    b.eq    3f
    add     w15, w15, #1
    cmp     w15, #256
    b.lt    2b
3:  strb    w15, [x11, x13]
    add     w13, w13, #1
    b       1b
9:  ret

ww_aes_invmix:                      // matriz 14 11 13 9 / ...
    // usa slots [sp+96..119] do frame de ww_aes_dec_block;
    // w21 (ronda do chamador) nao pode ser tocado
    str     x30, [sp, #96]
    str     wzr, [sp, #104]         // coluna
1:  ldr     w14, [sp, #104]
    cmp     w14, #4
    b.ge    9f
    add     x14, sp, #64
    ldr     w15, [sp, #104]
    lsl     w15, w15, #2
    add     x14, x14, x15           // &coluna
    mov     x9, #0                  // guardar a0..a3 em tmp
2:  cmp     x9, #4
    b.ge    3f
    ldrb    w10, [x14, x9]
    add     x11, sp, #80
    strb    w10, [x11, x9]
    add     x9, x9, #1
    b       2b
3:  str     wzr, [sp, #108]         // linha de saida
4:  ldr     w12, [sp, #108]
    cmp     w12, #4
    b.ge    8f
    str     wzr, [sp, #112]         // acumulador
    str     wzr, [sp, #116]         // k
5:  ldr     w8, [sp, #116]
    cmp     w8, #4
    b.ge    7f
    ldr     w12, [sp, #108]
    sub     w17, w8, w12
    and     w17, w17, #3            // posicao no padrao
    adrp    x10, ww_invmix_coef
    add     x10, x10, :lo12:ww_invmix_coef
    ldrb    w1, [x10, x17]          // coeficiente
    add     x11, sp, #80
    ldrb    w0, [x11, x8]
    bl      ww_gf_mul
    ldr     w7, [sp, #112]
    eor     w7, w7, w0
    str     w7, [sp, #112]
    ldr     w8, [sp, #116]
    add     w8, w8, #1
    str     w8, [sp, #116]
    b       5b
7:  ldr     w15, [sp, #104]
    lsl     w15, w15, #2
    add     x14, sp, #64
    add     x14, x14, x15
    ldr     w12, [sp, #108]
    ldr     w7, [sp, #112]
    strb    w7, [x14, x12]
    add     w12, w12, #1
    str     w12, [sp, #108]
    b       4b
8:  ldr     w14, [sp, #104]
    add     w14, w14, #1
    str     w14, [sp, #104]
    b       1b
9:  ldr     x30, [sp, #96]
    ret

wifi_aes_block_decrypt:             // x0=chave x1=klen
                                    // x2=entrada x3=saida
    cbz     x0, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    sub     sp, sp, #384
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x2
    mov     x20, x3
    mov     w21, #-1
    add     x2, sp, #64
    bl      ww_aes_setup
    cmp     w0, #0
    b.lt    91f
    mov     w21, w0
    add     x0, sp, #64
    mov     w1, w21
    mov     x2, x19
    mov     x3, x20
    bl      ww_aes_dec_block
    mov     w21, #0
91: add     x0, sp, #64
    mov     x1, #240
    bl      tc_bzero
    mov     w0, w21
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret
90: mov     w0, #-1
    ret

// dobrar em GF(2^128): x0=dst16 x1=src16 (dst pode=src)
ww_cmac_dbl:
    ldrb    w9, [x1]
    lsr     w9, w9, #7              // MSB
    mov     x10, #0
1:  cmp     x10, #15
    b.ge    2f
    ldrb    w11, [x1, x10]
    add     x12, x10, #1
    ldrb    w13, [x1, x12]
    lsl     w11, w11, #1
    lsr     w13, w13, #7
    orr     w11, w11, w13
    strb    w11, [x0, x10]
    add     x10, x10, #1
    b       1b
2:  ldrb    w11, [x1, #15]
    lsl     w11, w11, #1
    cbz     w9, 3f
    mov     w12, #0x87
    eor     w11, w11, w12
3:  strb    w11, [x0, #15]
    ret

wifi_aes_cmac:                      // x0=chave x1=klen x2=msg
                                    // x3=len x4=saida16
    cbz     x0, 90f
    cbz     x4, 90f
    cbz     x3, 1f
    cbz     x2, 90f
1:  // frame 640: regs[0..95] rk[96..335] L[336..351]
    //   K1[352..367] K2[368..383] X[384..399] bloco[400..415]
    sub     sp, sp, #640
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     x19, x2                 // msg
    mov     x20, x3                 // len
    mov     x21, x4                 // saida
    mov     w22, #-1
    add     x2, sp, #96
    bl      ww_aes_setup            // x0/x1 ainda chave/klen
    cmp     w0, #0
    b.lt    91f
    mov     w22, w0                 // Nr
    add     x0, sp, #400            // L=AES(0^16)
    mov     x1, #16
    bl      tc_bzero
    add     x0, sp, #96
    mov     w1, w22
    add     x2, sp, #400
    add     x3, sp, #336
    bl      tc_aes_block
    add     x0, sp, #352            // K1=dbl(L)
    add     x1, sp, #336
    bl      ww_cmac_dbl
    add     x0, sp, #368            // K2=dbl(K1)
    add     x1, sp, #352
    bl      ww_cmac_dbl
    add     x0, sp, #384            // X=0
    mov     x1, #16
    bl      tc_bzero
    // blocos completos exceto o ultimo
    mov     x23, #0                 // offset
2:  add     x9, x23, #16
    cmp     x9, x20
    b.ge    5f                      // resta <=16: ultimo
    mov     x9, #0                  // bloco = msg ^ X
3:  cmp     x9, #16
    b.ge    4f
    add     x10, x19, x23
    ldrb    w11, [x10, x9]
    add     x10, sp, #384
    ldrb    w12, [x10, x9]
    eor     w11, w11, w12
    add     x10, sp, #400
    strb    w11, [x10, x9]
    add     x9, x9, #1
    b       3b
4:  add     x0, sp, #96
    mov     w1, w22
    add     x2, sp, #400
    add     x3, sp, #384
    bl      tc_aes_block
    add     x23, x23, #16
    b       2b
5:  sub     x24, x20, x23           // resto 0..16
    cmp     x24, #16
    b.ne    6f
    add     x0, sp, #400            // ultimo completo ^K1
    add     x1, x19, x23
    mov     x2, #16
    bl      tc_memcpy
    mov     x25, #352               // K1
    b       7f
6:  add     x0, sp, #400            // parcial: pad 10*
    mov     x1, #16
    bl      tc_bzero
    add     x0, sp, #400
    add     x1, x19, x23
    mov     x2, x24
    bl      tc_memcpy
    add     x9, sp, #400
    mov     w10, #0x80
    strb    w10, [x9, x24]
    mov     x25, #368               // K2
7:  mov     x9, #0                  // bloco ^= X ^ K
8:  cmp     x9, #16
    b.ge    81f
    add     x10, sp, #400
    ldrb    w11, [x10, x9]
    add     x10, sp, #384
    ldrb    w12, [x10, x9]
    eor     w11, w11, w12
    add     x10, sp, x25
    ldrb    w12, [x10, x9]
    eor     w11, w11, w12
    add     x10, sp, #400
    strb    w11, [x10, x9]
    add     x9, x9, #1
    b       8b
81: add     x0, sp, #96
    mov     w1, w22
    add     x2, sp, #400
    mov     x3, x21
    bl      tc_aes_block
    mov     w22, #0
91: add     x0, sp, #96             // apagar rk/subchaves/X
    mov     x1, #384
    bl      tc_bzero
    mov     w0, w22
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #640
    ret
90: mov     w0, #-1
    ret

// ============================================================
// Keywrap RFC 3394 (A inicial A6A6..., 6 passagens)
// frame comum: regs[0..95] rk[96..335] R[336..599]
//              bloco[608..623]
// ============================================================
wifi_wpa_key_wrap:
wifi_wpa_gtk_wrap:                  // x0=kek x1=keklen
                                    // x2=claro x3=len x4=saida
    cbz     x0, 90f
    cbz     x2, 90f
    cbz     x4, 90f
    cmp     x3, #16
    b.lo    90f
    cmp     x3, #256
    b.hi    90f
    tst     x3, #7
    b.ne    90f
    sub     sp, sp, #768
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x2                 // claro
    mov     x20, x3                 // len
    mov     x21, x4                 // saida
    mov     w22, #-1
    add     x2, sp, #96
    bl      ww_aes_setup
    cmp     w0, #0
    b.lt    91f
    mov     w22, w0                 // Nr
    lsr     x23, x20, #3            // n semiblocos
    add     x0, sp, #336            // A=A6A6A6A6A6A6A6A6
    movz    x9, #42662
    movk    x9, #42662, lsl #16
    movk    x9, #42662, lsl #32
    movk    x9, #42662, lsl #48
    str     x9, [x0]
    add     x0, sp, #344            // R[1..n]=claro
    mov     x1, x19
    mov     x2, x20
    bl      tc_memcpy
    mov     x24, #0                 // j=0..5
1:  cmp     x24, #6
    b.ge    9f
    mov     x25, #1                 // i=1..n
2:  cmp     x25, x23
    b.gt    8f
    add     x0, sp, #608            // bloco=A||R[i]
    add     x1, sp, #336
    mov     x2, #8
    bl      tc_memcpy
    add     x0, sp, #616
    add     x1, sp, #336
    add     x1, x1, x25, lsl #3
    mov     x2, #8
    bl      tc_memcpy
    add     x0, sp, #96
    mov     w1, w22
    add     x2, sp, #608
    add     x3, sp, #608
    bl      tc_aes_block
    mul     x9, x23, x24            // t=n*j+i
    add     x9, x9, x25
    add     x10, sp, #608
    ldr     x11, [x10]              // A=MSB(B) xor t (BE64)
    rev     x11, x11
    eor     x11, x11, x9
    rev     x11, x11
    add     x10, sp, #336
    str     x11, [x10]
    add     x0, sp, #336            // R[i]=LSB(B)
    add     x0, x0, x25, lsl #3
    add     x1, sp, #616
    mov     x2, #8
    bl      tc_memcpy
    add     x25, x25, #1
    b       2b
8:  add     x24, x24, #1
    b       1b
9:  mov     x0, x21
    add     x1, sp, #336
    add     x2, x20, #8
    bl      tc_memcpy
    add     w22, w20, #8            // retorno len+8
91: add     x0, sp, #96
    mov     x1, #544
    bl      tc_bzero
    mov     w0, w22
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret
90: mov     w0, #-1
    ret

wifi_wpa_key_unwrap:
wifi_wpa_gtk_unwrap:                // x0=kek x1=keklen
                                    // x2=embrulhado x3=len
                                    // x4=saida -> len-8/-1
    cbz     x0, 90f
    cbz     x2, 90f
    cbz     x4, 90f
    cmp     x3, #24
    b.lo    90f
    cmp     x3, #264
    b.hi    90f
    tst     x3, #7
    b.ne    90f
    sub     sp, sp, #768
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x2
    mov     x20, x3
    mov     x21, x4
    mov     w22, #-1
    add     x2, sp, #96
    bl      ww_aes_setup
    cmp     w0, #0
    b.lt    91f
    mov     w22, w0
    sub     x23, x20, #8
    lsr     x23, x23, #3            // n
    add     x0, sp, #336            // A||R = embrulhado
    mov     x1, x19
    mov     x2, x20
    bl      tc_memcpy
    mov     x24, #5                 // j=5..0
1:  cmp     x24, #0
    b.lt    9f
    mov     x25, x23                // i=n..1
2:  cmp     x25, #1
    b.lt    8f
    mul     x9, x23, x24            // t=n*j+i
    add     x9, x9, x25
    add     x10, sp, #336
    ldr     x11, [x10]              // A xor t
    rev     x11, x11
    eor     x11, x11, x9
    rev     x11, x11
    add     x10, sp, #608
    str     x11, [x10]
    add     x0, sp, #616            // bloco=(A^t)||R[i]
    add     x1, sp, #336
    add     x1, x1, x25, lsl #3
    mov     x2, #8
    bl      tc_memcpy
    add     x0, sp, #96
    mov     w1, w22
    add     x2, sp, #608
    add     x3, sp, #608
    bl      ww_aes_dec_block
    add     x0, sp, #336            // A=MSB(B)
    add     x1, sp, #608
    mov     x2, #8
    bl      tc_memcpy
    add     x0, sp, #336            // R[i]=LSB(B)
    add     x0, x0, x25, lsl #3
    add     x1, sp, #616
    mov     x2, #8
    bl      tc_memcpy
    sub     x25, x25, #1
    b       2b
8:  sub     x24, x24, #1
    b       1b
9:  add     x10, sp, #336           // A == A6A6...?
    ldr     x11, [x10]
    movz    x12, #42662
    movk    x12, #42662, lsl #16
    movk    x12, #42662, lsl #32
    movk    x12, #42662, lsl #48
    cmp     x11, x12
    b.ne    92f
    mov     x0, x21
    add     x1, sp, #344
    sub     x2, x20, #8
    bl      tc_memcpy
    sub     w22, w20, #8
    b       91f
92: mov     x0, x21                 // integridade: zerar saida
    sub     x1, x20, #8
    bl      tc_bzero
    mov     w22, #-1
91: add     x0, sp, #96
    mov     x1, #544
    bl      tc_bzero
    mov     w0, w22
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret
90: mov     w0, #-1
    ret

// ============================================================
// SAE grupo 19 (P-256): helpers sobre tc_ec_*/tc_fe_*
// Elementos de campo em forma Montgomery, slots de 48 B
// (4 limbs uteis + zeros). x28 = ecctx nas funcoes com
// macros WW_FE* (guardado/restaurado por quem as usa).
// ============================================================
.macro WW_FEMUL dst, a, b
    add     x0, sp, #\dst
    add     x1, sp, #\a
    add     x2, sp, #\b
    mov     x3, x28
    bl      tc_fe_mul
.endm
.macro WW_FEADD dst, a, b
    add     x0, sp, #\dst
    add     x1, sp, #\a
    add     x2, sp, #\b
    mov     x3, x28
    bl      tc_fe_add
.endm
.macro WW_FESUB dst, a, b
    add     x0, sp, #\dst
    add     x1, sp, #\a
    add     x2, sp, #\b
    mov     x3, x28
    bl      tc_fe_sub
.endm
.macro WW_FENEG dst, a
    add     x0, sp, #\dst
    add     x1, sp, #\a
    mov     x2, x28
    bl      tc_fe_neg
.endm
.macro WW_FEINV dst, a
    add     x0, sp, #\dst
    add     x1, sp, #\a
    mov     x2, x28
    bl      tc_fe_inv
.endm
.macro WW_FESMALL dst, val
    add     x0, sp, #\dst
    mov     x1, #\val
    mov     x2, x28
    bl      tc_fe_small
.endm
.macro WW_FETO dst, a
    add     x0, sp, #\dst
    add     x1, sp, #\a
    mov     x2, x28
    bl      tc_fe_to
.endm

// reducao modular de bytes BE: x0=dst_limbs(48B) x1=src
// x2=len x3=mod_limbs(4 limbs) ; bit a bit, dst<mod no fim
ww_mod_reduce_bytes:
    sub     sp, sp, #192            // regs[0..63] acc5[64..103]
                                    // mod5[112..151]
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    lsl     x21, x2, #3             // total de bits
    mov     x22, x3
    add     x0, sp, #64
    mov     x1, #10
    bl      tc_bn_zero              // acc5 e mod5 (contiguos
                                    // nao: ver offsets abaixo)
    add     x0, sp, #112
    mov     x1, x22
    mov     x2, #4
    bl      tc_bn_copy
    add     x9, sp, #112
    str     xzr, [x9, #32]          // mod5[4]=0
    mov     x23, #0                 // j bit desde o MSB
1:  cmp     x23, x21
    b.ge    9f
    lsr     x9, x23, #3
    ldrb    w10, [x20, x9]
    and     x11, x23, #7
    mov     x12, #7
    sub     x12, x12, x11
    lsr     w10, w10, w12
    and     x10, x10, #1            // carry_in = bit
    mov     x13, #0                 // acc = acc*2 + bit
2:  cmp     x13, #5
    b.ge    3f
    add     x14, sp, #64
    ldr     x15, [x14, x13, lsl #3]
    lsr     x16, x15, #63
    lsl     x15, x15, #1
    orr     x15, x15, x10
    str     x15, [x14, x13, lsl #3]
    mov     x10, x16
    add     x13, x13, #1
    b       2b
3:  mov     x13, #5                 // acc >= mod?
4:  cbz     x13, 6f                 // iguais: subtrair
    sub     x13, x13, #1
    add     x14, sp, #64
    ldr     x15, [x14, x13, lsl #3]
    add     x14, sp, #112
    ldr     x16, [x14, x13, lsl #3]
    cmp     x15, x16
    b.hi    6f
    b.lo    7f
    b       4b
6:  mov     x17, #-1                // acc -= mod (5 limbs)
    adds    xzr, x17, #1            // carry=1 (sem cmp no
    mov     x13, #0                 // loop: destruia o borrow)
    mov     x17, #5
61: cbz     x17, 7f
    add     x14, sp, #64
    ldr     x15, [x14, x13, lsl #3]
    add     x14, sp, #112
    ldr     x16, [x14, x13, lsl #3]
    sbcs    x15, x15, x16
    add     x14, sp, #64
    str     x15, [x14, x13, lsl #3]
    add     x13, x13, #1
    sub     x17, x17, #1
    b       61b
7:  add     x23, x23, #1
    b       1b
9:  mov     x0, x19
    add     x1, sp, #64
    mov     x2, #4
    bl      tc_bn_copy
    str     xzr, [x19, #32]
    str     xzr, [x19, #40]
    add     x0, sp, #64
    mov     x1, #96
    bl      tc_bzero
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #192
    ret

// escalar BE32 -> limbs; x0=dst48 x1=src32
ww_scalar_from_be:
    mov     x3, #32
    mov     x2, x1
    mov     x1, #6
    b       tc_bn_from_be
// limbs -> BE32; x0=dst32 x1=src_limbs
ww_scalar_to_be:
    mov     x3, #6
    mov     x2, x1
    mov     x1, #32
    b       tc_bn_to_be

// validar escalar limbs: x0=limbs x1=ec w2=1 exige >1
// -> w0=0 se 1<=s<r (ou 1<s<r), senao -1
ww_scalar_check:
    sub     sp, sp, #64
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     x1, #6
    bl      tc_bn_iszero
    cbnz    w0, 90f
    ldr     x9, [x20, #144]
    mov     x0, x19
    add     x1, x9, #208            // ordem r
    mov     x2, #6
    bl      tc_bn_cmp
    cmp     w0, #0
    b.ge    90f
    cbz     w21, 91f
    ldr     x9, [x19]               // s==1?
    cmp     x9, #1
    b.ne    91f
    add     x0, x19, #8
    mov     x1, #5
    bl      tc_bn_iszero
    cbnz    w0, 90f
91: mov     w0, #0
    b       92f
90: mov     w0, #-1
92: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #64
    ret

// ponto X||Y -> Jacobiano validado: x0=xy64 x1=ec
// x2=ponto144 -> w0
ww_point_validate:
    sub     sp, sp, #192            // regs[0..63] pub[64..128]
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     w9, #4
    strb    w9, [sp, #64]
    add     x0, sp, #65
    mov     x1, x19
    mov     x2, #64
    bl      tc_memcpy
    add     x0, sp, #64
    mov     x1, x20
    mov     x2, x21
    bl      tc_ec_validate
    mov     w19, w0
    add     x0, sp, #64
    mov     x1, #80
    bl      tc_bzero
    mov     w0, w19
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #192
    ret

// Jacobiano -> X||Y: x0=ponto x1=ec x2=saida64 -> w0
ww_point_to_xy:
    sub     sp, sp, #256            // regs[0..63] ax[64..111]
                                    // ay[112..159]
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x0, sp, #64
    mov     x1, #12
    bl      tc_bn_zero
    add     x0, sp, #64
    add     x1, sp, #112
    mov     x2, x19
    mov     x3, x20
    bl      tc_ec_to_affine
    cbnz    w0, 90f
    mov     x0, x21
    add     x1, sp, #64
    bl      ww_scalar_to_be
    add     x0, x21, #32
    add     x1, sp, #112
    bl      ww_scalar_to_be
    mov     w0, #0
    b       91f
90: mov     w0, #-1
91: str     w0, [sp, #32]
    add     x0, sp, #64
    mov     x1, #96
    bl      tc_bzero
    ldr     w0, [sp, #32]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #256
    ret

// gx = x^3-3x+b (Montgomery): x0=dst x1=x x2=ec
ww_fe_gx:
    sub     sp, sp, #384            // regs[0..127] t1[128]
                                    // t2[176] b[224]
    stp     x19, x20, [sp]
    stp     x21, x28, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // dst
    mov     x20, x1                 // x
    mov     x28, x2                 // ec
    add     x0, sp, #128            // t1=x^2
    mov     x1, x20
    mov     x2, x20
    mov     x3, x28
    bl      tc_fe_mul
    mov     x0, x19                 // dst=t1*x
    add     x1, sp, #128
    mov     x2, x20
    mov     x3, x28
    bl      tc_fe_mul
    add     x0, sp, #176            // t2=2x
    mov     x1, x20
    mov     x2, x20
    mov     x3, x28
    bl      tc_fe_add
    add     x0, sp, #176            // t2=3x
    mov     x1, x0
    mov     x2, x20
    mov     x3, x28
    bl      tc_fe_add
    mov     x0, x19                 // dst-=3x
    mov     x1, x19
    add     x2, sp, #176
    mov     x3, x28
    bl      tc_fe_sub
    ldr     x9, [x28, #144]         // b (params+64) -> mont
    add     x0, sp, #224
    add     x1, x9, #64
    mov     x2, x28
    bl      tc_fe_from
    mov     x0, x19                 // dst+=b
    mov     x1, x19
    add     x2, sp, #224
    mov     x3, x28
    bl      tc_fe_add
    add     x0, sp, #128
    mov     x1, #144
    bl      tc_bzero
    ldr     x30, [sp, #32]
    ldp     x21, x28, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #384
    ret

// raiz quadrada mod p (p%4=3): x0=dst_mont x1=v_mont x2=ec
// dst=v^((p+1)/4); se v nao e residuo, dst^2 != v
ww_fe_sqrt:
    sub     sp, sp, #256            // regs[0..63] exp[64..111]
    stp     x19, x20, [sp]
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    ldr     x9, [x21, #144]
    add     x0, sp, #64             // exp=p
    add     x1, x9, #16
    mov     x2, #6
    bl      tc_bn_copy
    add     x9, sp, #64             // exp+=1 (carry via cset)
    mov     x10, #1
    mov     x11, #0
1:  cmp     x11, #6
    b.ge    2f
    cbz     x10, 2f
    ldr     x12, [x9, x11, lsl #3]
    adds    x12, x12, x10
    str     x12, [x9, x11, lsl #3]
    cset    x10, cs
    add     x11, x11, #1
    b       1b
2:  mov     x11, #5                 // exp>>=2
    mov     x12, #0                 // bits vindos de cima
3:  cmp     x11, #0
    b.lt    4f
    add     x9, sp, #64
    ldr     x10, [x9, x11, lsl #3]
    and     x13, x10, #3
    lsr     x10, x10, #2
    orr     x10, x10, x12, lsl #62
    str     x10, [x9, x11, lsl #3]
    mov     x12, x13
    sub     x11, x11, #1
    b       3b
4:  mov     x0, x19
    mov     x1, x20
    add     x2, sp, #64
    mov     x3, #256
    mov     x4, x21
    bl      tc_bn_powmod_mont
    add     x0, sp, #64
    mov     x1, #48
    bl      tc_bzero
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #256
    ret

// SSWU P-256 (RFC 9380 6.6.2, Z=-10, sgn0=LSB):
// x0=u_limbs48 (normal, <p) x1=ec x2=ponto144 saida
// slots FE: u128 u2 176 z224 a272 b320 t1 368 t2 416
//   m464 tv1 512 x1a560 x1b608 x1 656 x2 704 gx1 752
//   gx2 800 y1 848 y2 896 xsel944 ysel992 yneg1040
//   tmp1088 ynorm1136
ww_sswu:
    sub     sp, sp, #1408
    stp     x19, x20, [sp]
    stp     x21, x28, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // u limbs
    mov     x28, x1                 // ec
    mov     x20, x2                 // ponto saida
    add     x0, sp, #128            // zerar slots FE
    mov     x1, #1152
    bl      tc_bzero
    add     x0, sp, #128            // u_mont
    mov     x1, x19
    mov     x2, x28
    bl      tc_fe_from
    WW_FEMUL 176, 128, 128          // u2=u^2
    WW_FESMALL 224, 10
    WW_FENEG 224, 224               // z=-10
    WW_FESMALL 272, 3
    WW_FENEG 272, 272               // a=-3
    ldr     x9, [x28, #144]         // b
    add     x0, sp, #320
    add     x1, x9, #64
    mov     x2, x28
    bl      tc_fe_from
    WW_FEMUL 368, 224, 176          // t1=z*u2
    WW_FEMUL 464, 368, 368          // m=t1^2
    WW_FEADD 464, 464, 368          // m+=t1
    WW_FEINV 512, 464               // tv1=inv0(m)
    WW_FEMUL 368, 224, 272          // t1=z*a
    WW_FEINV 368, 368
    WW_FEMUL 560, 320, 368          // x1a=b/(z*a)
    WW_FEINV 368, 272               // t1=1/a
    WW_FENEG 416, 320               // t2=-b
    WW_FEMUL 368, 416, 368          // t1=-b/a
    WW_FESMALL 416, 1
    WW_FEADD 416, 416, 512          // t2=1+tv1
    WW_FEMUL 608, 368, 416          // x1b=(-b/a)*(1+tv1)
    add     x0, sp, #464            // m==0?
    mov     x1, #4
    bl      tc_bn_iszero
    neg     x3, x0
    add     x0, sp, #656            // x1=sel(m==0,x1a,x1b)
    add     x1, sp, #560
    add     x2, sp, #608
    mov     x4, #6
    bl      tc_bn_select
    add     x0, sp, #752            // gx1=g(x1)
    add     x1, sp, #656
    mov     x2, x28
    bl      ww_fe_gx
    WW_FEMUL 368, 224, 176          // t1=z*u2
    WW_FEMUL 704, 368, 656          // x2=t1*x1
    add     x0, sp, #800            // gx2=g(x2)
    add     x1, sp, #704
    mov     x2, x28
    bl      ww_fe_gx
    add     x0, sp, #848            // y1=sqrt(gx1)
    add     x1, sp, #752
    mov     x2, x28
    bl      ww_fe_sqrt
    add     x0, sp, #896            // y2=sqrt(gx2)
    add     x1, sp, #800
    mov     x2, x28
    bl      ww_fe_sqrt
    WW_FEMUL 1088, 848, 848         // tmp=y1^2-gx1
    WW_FESUB 1088, 1088, 752
    add     x0, sp, #1088           // gx1 e residuo?
    mov     x1, #4
    bl      tc_bn_iszero
    neg     x3, x0
    str     x3, [sp, #48]           // mascara is_qr
    add     x0, sp, #944            // xsel
    add     x1, sp, #656
    add     x2, sp, #704
    ldr     x3, [sp, #48]
    mov     x4, #6
    bl      tc_bn_select
    add     x0, sp, #992            // ysel
    add     x1, sp, #848
    add     x2, sp, #896
    ldr     x3, [sp, #48]
    mov     x4, #6
    bl      tc_bn_select
    WW_FETO 1136, 992               // y normal p/ paridade
    ldr     x9, [x19]               // LSB(u)
    ldr     x10, [sp, #1136]        // LSB(y)
    eor     x9, x9, x10
    and     x9, x9, #1
    str     x9, [sp, #56]
    WW_FENEG 1040, 992              // yneg=-y
    ldr     x9, [sp, #56]
    neg     x3, x9
    add     x0, sp, #992            // y=sel(difere,yneg,y)
    add     x1, sp, #1040
    mov     x2, x0
    mov     x4, #6
    bl      tc_bn_select
    mov     x0, x20                 // ponto=(xsel,ysel,1)
    mov     x1, #18
    bl      tc_bn_zero
    mov     x0, x20
    add     x1, sp, #944
    mov     x2, #6
    bl      tc_bn_copy
    add     x0, x20, #48
    add     x1, sp, #992
    mov     x2, #6
    bl      tc_bn_copy
    WW_FESMALL 1088, 1
    add     x0, x20, #96
    add     x1, sp, #1088
    mov     x2, #6
    bl      tc_bn_copy
    add     x0, sp, #128
    mov     x1, #1152
    bl      tc_bzero
    ldr     x30, [sp, #32]
    ldp     x21, x28, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1408
    ret

// ============================================================
// SAE: PT/PWE (H2E e hunting-and-pecking), commit, confirm
// ============================================================
wifi_sae_pt_h2e:
    // x0=senha x1=plen x2=id x3=id_len x4=ssid x5=ssid_len
    // x6=pt64
    cbz     x0, 90f
    cbz     x4, 90f
    cbz     x6, 90f
    cmp     x1, #1
    b.lo    90f
    cmp     x1, #63
    b.hi    90f
    cmp     x3, #32
    b.hi    90f
    cbz     x3, 1f
    cbz     x2, 90f
1:  cmp     x5, #1
    b.lo    90f
    cmp     x5, #32
    b.hi    90f
    // frame 1024: regs[0..127] ec[128..287] ikm[288..383]
    //   pwd_value[384..431] u[432..479] P1[480..623]
    //   P2[624..767] PT[768..911]
    sub     sp, sp, #1024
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
    mov     x23, x4
    mov     x24, x5
    mov     x25, x6
    mov     w9, #-1                 // resultado (pilha:
    str     w9, [sp, #88]           // x27 nao sobrevive
                                    // ao SHA-256)
    add     x28, sp, #128           // ec
    mov     x0, x28
    adrp    x1, tc_p256_params
    add     x1, x1, :lo12:tc_p256_params
    bl      tc_ec_setup
    add     x0, sp, #288            // ikm=senha||id
    mov     x1, x19
    mov     x2, x20
    bl      tc_memcpy
    add     x0, sp, #288
    add     x0, x0, x20
    mov     x1, x21
    mov     x2, x22
    bl      tc_memcpy
    mov     w26, #0                 // iteracao u1/u2
2:  cmp     w26, #2
    b.ge    5f
    mov     x0, x23                 // HKDF(salt=ssid,ikm,
    mov     x1, x24                 //  info,pwd_value,48)
    add     x2, sp, #288
    add     x3, x20, x22
    cbz     w26, 3f
    adrp    x4, ww_str_h2e_u2
    add     x4, x4, :lo12:ww_str_h2e_u2
    b       4f
3:  adrp    x4, ww_str_h2e_u1
    add     x4, x4, :lo12:ww_str_h2e_u1
4:  mov     x5, #25
    add     x6, sp, #384
    mov     x7, #48
    bl      tls_hkdf_sha256
    add     x28, sp, #128           // x28 estragado pelo hash
    cbnz    w0, 9f
    add     x0, sp, #432            // u=pwd_value mod p
    add     x1, sp, #384
    mov     x2, #48
    ldr     x9, [x28, #144]
    add     x3, x9, #16
    bl      ww_mod_reduce_bytes
    add     x0, sp, #432            // SSWU(u) -> P1/P2
    mov     x1, x28
    cbz     w26, 41f
    add     x2, sp, #624
    b       42f
41: add     x2, sp, #480
42: bl      ww_sswu
    add     w26, w26, #1
    b       2b
5:  add     x0, sp, #768            // PT=P1+P2
    add     x1, sp, #480
    add     x2, sp, #624
    mov     x3, x28
    bl      tc_ec_add
    add     x0, sp, #768
    mov     x1, x28
    mov     x2, x25
    bl      ww_point_to_xy
    str     w0, [sp, #88]
9:  add     x0, sp, #128
    mov     x1, #800
    bl      tc_bzero
    ldr     w0, [sp, #88]
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1024
    ret
90: mov     w0, #-1
    ret

wifi_sae_pwe_h2e:                   // x0=pt64 x1=mac_a
                                    // x2=mac_b x3=pwe64
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    // frame 1024: regs[0..127] ec[128..287] PT[288..431]
    //   PWE[432..575] macs[576..587] val_bytes[592..623]
    //   val[624..671] mod_r_menos_1[672..719] zeros[720..751]
    sub     sp, sp, #1024
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x28, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     w23, #-1
    add     x28, sp, #128
    mov     x0, x28
    adrp    x1, tc_p256_params
    add     x1, x1, :lo12:tc_p256_params
    bl      tc_ec_setup
    mov     x0, x19                 // PT valido?
    mov     x1, x28
    add     x2, sp, #288
    bl      ww_point_validate
    cbnz    w0, 9f
    mov     x0, x20                 // macs=max||min
    mov     x1, x21
    mov     x2, #6
    bl      ww_memcmp
    cmp     w0, #0
    b.lt    1f                      // a<b: max=b
    add     x0, sp, #576
    mov     x1, x20
    mov     x2, #6
    bl      tc_memcpy
    add     x0, sp, #582
    mov     x1, x21
    mov     x2, #6
    bl      tc_memcpy
    b       2f
1:  add     x0, sp, #576
    mov     x1, x21
    mov     x2, #6
    bl      tc_memcpy
    add     x0, sp, #582
    mov     x1, x20
    mov     x2, #6
    bl      tc_memcpy
2:  add     x0, sp, #720            // salt 0^32
    mov     x1, #32
    bl      tc_bzero
    add     x0, sp, #720            // val=HMAC(0^32,max||min)
    mov     x1, #32
    add     x2, sp, #576
    mov     x3, #12
    add     x4, sp, #592
    bl      tls_hmac_sha256
    add     x28, sp, #128           // x28 estragado pelo hash
    ldr     x9, [x28, #144]         // mod=r-1
    add     x0, sp, #672
    add     x1, x9, #208
    mov     x2, #6
    bl      tc_bn_copy
    add     x9, sp, #672
    ldr     x10, [x9]
    sub     x10, x10, #1
    str     x10, [x9]
    add     x0, sp, #624            // val mod (r-1)
    add     x1, sp, #592
    mov     x2, #32
    add     x3, sp, #672
    bl      ww_mod_reduce_bytes
    add     x9, sp, #624            // val+=1 (com carry)
    mov     x10, #1
    mov     x11, #0
3:  cmp     x11, #4
    b.ge    4f
    ldr     x12, [x9, x11, lsl #3]
    adds    x12, x12, x10
    str     x12, [x9, x11, lsl #3]
    cset    x10, cs
    add     x11, x11, #1
    b       3b
4:  add     x0, sp, #432            // PWE=val*PT
    add     x1, sp, #624
    add     x2, sp, #288
    mov     x3, x28
    bl      tc_ec_scalarmul
    add     x0, sp, #432
    mov     x1, x28
    mov     x2, x22
    bl      ww_point_to_xy
    mov     w23, w0
9:  add     x0, sp, #128
    mov     x1, #640
    bl      tc_bzero
    mov     w0, w23
    ldr     x30, [sp, #48]
    ldp     x23, x28, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1024
    ret
90: mov     w0, #-1
    ret

wifi_sae_pwe_hnp:
    // x0=senha x1=plen x2=id x3=id_len x4=mac_a x5=mac_b
    // x6=pwe64
    cbz     x0, 90f
    cbz     x4, 90f
    cbz     x5, 90f
    cbz     x6, 90f
    cmp     x1, #1
    b.lo    90f
    cmp     x1, #63
    b.hi    90f
    cmp     x3, #32
    b.hi    90f
    cbz     x3, 1f
    cbz     x2, 90f
1:  // frame 1536: regs[0..127] ec[128..287] chave[288..299]
    //   msg[304..399] seed[400..431] pwd_value[432..463]
    //   x[464..511] xcand[512..559] gx[560..607] y[608..655]
    //   yneg[656..703] tmp[704..751] guardado[752..895]
    //   candidato[896..1039] x_mont[1040..1087]
    sub     sp, sp, #1536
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
    mov     x23, x4
    mov     x24, x5
    mov     x25, x6
    add     x28, sp, #128
    mov     x0, x28
    adrp    x1, tc_p256_params
    add     x1, x1, :lo12:tc_p256_params
    bl      tc_ec_setup
    mov     x0, x23                 // chave=max||min
    mov     x1, x24
    mov     x2, #6
    bl      ww_memcmp
    cmp     w0, #0
    b.lt    11f
    add     x0, sp, #288
    mov     x1, x23
    mov     x2, #6
    bl      tc_memcpy
    add     x0, sp, #294
    mov     x1, x24
    mov     x2, #6
    bl      tc_memcpy
    b       12f
11: add     x0, sp, #288
    mov     x1, x24
    mov     x2, #6
    bl      tc_memcpy
    add     x0, sp, #294
    mov     x1, x23
    mov     x2, #6
    bl      tc_memcpy
12: add     x0, sp, #304            // msg=senha||id||contador
    mov     x1, x19
    mov     x2, x20
    bl      tc_memcpy
    add     x0, sp, #304
    add     x0, x0, x20
    mov     x1, x21
    mov     x2, x22
    bl      tc_memcpy
    add     x0, sp, #752            // ponto guardado=0
    mov     x1, #18
    bl      tc_bn_zero
    mov     w26, #1                 // contador
    mov     w24, #0                 // encontrado (w24:
                                    // mac_b ja nao faz falta;
                                    // x27 morre no SHA-256)
2:  cmp     w26, #40                // sempre >=40 iteracoes
    b.le    21f
    cbnz    w24, 8f
    cmp     w26, #255
    b.gt    8f
21: add     x9, sp, #304
    add     x9, x9, x20
    add     x9, x9, x22
    strb    w26, [x9]               // contador no fim da msg
    add     x0, sp, #288            // seed=HMAC(chave,msg)
    mov     x1, #12
    add     x2, sp, #304
    add     x3, x20, x22
    add     x3, x3, #1
    add     x4, sp, #400
    bl      tls_hmac_sha256
    add     x0, sp, #400            // pwd_value=KDF-256(seed,
    mov     x1, #32                 //  "SAE Hunting and
    adrp    x2, ww_str_sae_hnp
    add     x2, x2, :lo12:ww_str_sae_hnp     //  Pecking",p)
    mov     x3, #23
    adrp    x4, ww_p256_prime_be
    add     x4, x4, :lo12:ww_p256_prime_be
    mov     x5, #32
    add     x6, sp, #432
    mov     x7, #32
    bl      wifi_wpa_kdf_sha256
    add     x28, sp, #128           // x28 estragado pelo hash
    add     x0, sp, #464            // x=pwd_value (limbs)
    add     x1, sp, #432
    bl      ww_scalar_from_be
    ldr     x9, [x28, #144]
    add     x0, sp, #464            // x<p?
    add     x1, x9, #16
    mov     x2, #6
    bl      tc_bn_cmp
    cmp     w0, #0
    cset    w9, lt
    str     w9, [sp, #88]           // lt
    ldr     x9, [x28, #144]         // tmp=x-p (sempre)
    add     x0, sp, #704
    add     x1, sp, #464
    add     x2, x9, #16
    mov     x3, #6
    bl      tc_bn_sub
    ldr     w9, [sp, #88]
    neg     x3, x9
    add     x0, sp, #512            // xcand=sel(lt,x,x-p)
    add     x1, sp, #464
    add     x2, sp, #704
    mov     x4, #6
    bl      tc_bn_select
    add     x0, sp, #1040           // x_mont
    add     x1, sp, #512
    mov     x2, x28
    bl      tc_fe_from
    add     x0, sp, #560            // gx=g(xcand)
    add     x1, sp, #1040
    mov     x2, x28
    bl      ww_fe_gx
    add     x0, sp, #608            // y=sqrt(gx) (sempre)
    add     x1, sp, #560
    mov     x2, x28
    bl      ww_fe_sqrt
    WW_FEMUL 704, 608, 608          // tmp=y^2-gx
    WW_FESUB 704, 704, 560
    add     x0, sp, #704
    mov     x1, #4
    bl      tc_bn_iszero
    ldr     w9, [sp, #88]
    and     w9, w9, w0              // valido=lt & residuo
    str     w9, [sp, #92]
    WW_FETO 704, 608                // paridade de y
    ldrb    w9, [sp, #431]          // LSB(seed)
    ldr     x10, [sp, #704]
    eor     w9, w9, w10
    and     w9, w9, #1
    str     w9, [sp, #96]
    WW_FENEG 656, 608               // yneg
    ldr     w9, [sp, #96]
    neg     x3, x9
    add     x0, sp, #608            // y=sel(difere,yneg,y)
    add     x1, sp, #656
    mov     x2, x0
    mov     x4, #6
    bl      tc_bn_select
    add     x0, sp, #896            // candidato=(x_mont,y,1)
    mov     x1, #18
    bl      tc_bn_zero
    add     x0, sp, #896
    add     x1, sp, #1040
    mov     x2, #6
    bl      tc_bn_copy
    add     x0, sp, #944
    add     x1, sp, #608
    mov     x2, #6
    bl      tc_bn_copy
    WW_FESMALL 704, 1
    add     x0, sp, #992
    add     x1, sp, #704
    mov     x2, #6
    bl      tc_bn_copy
    ldr     w9, [sp, #92]           // guardar se 1o valido
    eor     w10, w24, #1
    and     w9, w9, w10
    neg     x3, x9
    add     x0, sp, #752
    add     x1, sp, #896
    mov     x2, x0
    mov     x4, #18
    bl      tc_bn_select
    ldr     w9, [sp, #92]
    orr     w24, w24, w9
    add     w26, w26, #1
    b       2b
8:  cbz     w24, 81f
    add     x0, sp, #752
    mov     x1, x28
    mov     x2, x25
    bl      ww_point_to_xy
    mov     w24, w0
    b       9f
81: mov     w24, #-1
9:  add     x0, sp, #128
    mov     x1, #1024
    bl      tc_bzero
    mov     w0, w24
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1536
    ret
90: mov     w0, #-1
    ret

wifi_sae_commit:
    // x0=pwe64 x1=rand32 x2=mask32 x3=scalar32 x4=element64
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    cbz     x4, 90f
    // frame 1024: regs[0..127] ec[128..287] PWE[288..431]
    //   E[432..575] rand[576..623] mask[624..671]
    //   scalar[672..719]
    sub     sp, sp, #1024
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x28, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     w25, #-1
    add     x28, sp, #128
    mov     x0, x28
    adrp    x1, tc_p256_params
    add     x1, x1, :lo12:tc_p256_params
    bl      tc_ec_setup
    mov     x0, x19
    mov     x1, x28
    add     x2, sp, #288
    bl      ww_point_validate
    cbnz    w0, 9f
    add     x0, sp, #576
    mov     x1, x20
    bl      ww_scalar_from_be
    add     x0, sp, #576
    mov     x1, x28
    mov     w2, #0
    bl      ww_scalar_check         // rand em [1,r)
    cbnz    w0, 9f
    add     x0, sp, #624
    mov     x1, x21
    bl      ww_scalar_from_be
    add     x0, sp, #624
    mov     x1, x28
    mov     w2, #0
    bl      ww_scalar_check         // mask em [1,r)
    cbnz    w0, 9f
    add     x0, sp, #672            // scalar=(rand+mask) mod r
    add     x1, sp, #576
    add     x2, sp, #624
    add     x3, x28, #72            // nctx
    bl      tc_bn_addmod
    add     x0, sp, #672
    mov     x1, x28
    mov     w2, #1
    bl      ww_scalar_check         // scalar>1
    cbnz    w0, 9f
    add     x0, sp, #432            // E=mask*PWE
    add     x1, sp, #624
    add     x2, sp, #288
    mov     x3, x28
    bl      tc_ec_scalarmul
    add     x0, sp, #480            // E.Y=-E.Y
    mov     x1, x0
    mov     x2, x28
    bl      tc_fe_neg
    add     x0, sp, #432
    mov     x1, x28
    mov     x2, x23
    bl      ww_point_to_xy
    cbnz    w0, 9f
    mov     x0, x22
    add     x1, sp, #672
    bl      ww_scalar_to_be
    mov     w25, #0
9:  add     x0, sp, #128
    mov     x1, #640
    bl      tc_bzero
    mov     w0, w25
    ldr     x30, [sp, #64]
    ldp     x25, x28, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1024
    ret
90: mov     w0, #-1
    ret

wifi_sae_commit_validate:
    // x0=scalar_proprio x1=element_proprio x2=scalar_par
    // x3=element_par
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    // frame 768: regs[0..127] ec[128..287] ponto[288..431]
    //   scalar[432..479]
    sub     sp, sp, #768
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x28, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     w23, #-1
    add     x28, sp, #128
    mov     x0, x28
    adrp    x1, tc_p256_params
    add     x1, x1, :lo12:tc_p256_params
    bl      tc_ec_setup
    add     x0, sp, #432
    mov     x1, x21
    bl      ww_scalar_from_be
    add     x0, sp, #432
    mov     x1, x28
    mov     w2, #1
    bl      ww_scalar_check         // scalar do par em (1,r)
    cbnz    w0, 9f
    mov     x0, x22                 // element do par na curva
    mov     x1, x28
    add     x2, sp, #288
    bl      ww_point_validate
    cbnz    w0, 9f
    mov     x0, x19                 // reflexao do proprio?
    mov     x1, x21
    mov     x2, #32
    bl      ww_memcmp
    cbnz    w0, 91f
    mov     x0, x20
    mov     x1, x22
    mov     x2, #64
    bl      ww_memcmp
    cbz     w0, 9f                  // igual nos dois: recusar
91: mov     w23, #0
9:  add     x0, sp, #128
    mov     x1, #384
    bl      tc_bzero
    mov     w0, w23
    ldr     x30, [sp, #48]
    ldp     x23, x28, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret
90: mov     w0, #-1
    ret

wifi_sae_shared_secret:
    // x0=pwe64 x1=rand32 x2=scalar_par32 x3=element_par64
    // x4=kx32
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    cbz     x4, 90f
    // frame 1280: regs[0..127] ec[128..287] PWE[288..431]
    //   Epar[432..575] T[576..719] K[720..863]
    //   rand[864..911] scalar_par[912..959] ax[960..1007]
    //   ay[1008..1055]
    sub     sp, sp, #1280
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x28, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     w25, #-1
    add     x28, sp, #128
    mov     x0, x28
    adrp    x1, tc_p256_params
    add     x1, x1, :lo12:tc_p256_params
    bl      tc_ec_setup
    mov     x0, x19
    mov     x1, x28
    add     x2, sp, #288
    bl      ww_point_validate
    cbnz    w0, 9f
    mov     x0, x22
    mov     x1, x28
    add     x2, sp, #432
    bl      ww_point_validate
    cbnz    w0, 9f
    add     x0, sp, #864
    mov     x1, x20
    bl      ww_scalar_from_be
    add     x0, sp, #864
    mov     x1, x28
    mov     w2, #0
    bl      ww_scalar_check
    cbnz    w0, 9f
    add     x0, sp, #912
    mov     x1, x21
    bl      ww_scalar_from_be
    add     x0, sp, #912
    mov     x1, x28
    mov     w2, #1
    bl      ww_scalar_check
    cbnz    w0, 9f
    add     x0, sp, #576            // T=scalar_par*PWE
    add     x1, sp, #912
    add     x2, sp, #288
    mov     x3, x28
    bl      tc_ec_scalarmul
    add     x0, sp, #576            // T+=element_par
    mov     x1, x0
    add     x2, sp, #432
    mov     x3, x28
    bl      tc_ec_add
    add     x0, sp, #720            // K=rand*T
    add     x1, sp, #864
    add     x2, sp, #576
    mov     x3, x28
    bl      tc_ec_scalarmul
    add     x0, sp, #960
    mov     x1, #12
    bl      tc_bn_zero
    add     x0, sp, #960
    add     x1, sp, #1008
    add     x2, sp, #720
    mov     x3, x28
    bl      tc_ec_to_affine
    cbnz    w0, 9f                  // K infinito
    mov     x0, x23
    add     x1, sp, #960
    bl      ww_scalar_to_be
    mov     w25, #0
9:  add     x0, sp, #128
    mov     x1, #960
    bl      tc_bzero
    mov     w0, w25
    ldr     x30, [sp, #64]
    ldp     x25, x28, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #1280
    ret
90: mov     w0, #-1
    ret

wifi_sae_kck_pmk:
    // x0=kx32 x1=scalar_proprio x2=scalar_par x3=kck32
    // x4=pmk32 x5=pmkid16_ou_NULL
    cbz     x0, 90f
    cbz     x1, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    cbz     x4, 90f
    // frame 768: regs[0..127] ec[128..287] proprio[288..335]
    //   par[336..383] soma[384..431] contexto[432..463]
    //   keyseed[464..495] saida64[496..559] zeros[560..591]
    sub     sp, sp, #768
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x28, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x24, x5
    mov     w25, #-1
    add     x28, sp, #128
    mov     x0, x28
    adrp    x1, tc_p256_params
    add     x1, x1, :lo12:tc_p256_params
    bl      tc_ec_setup
    add     x0, sp, #288
    mov     x1, x20
    bl      ww_scalar_from_be
    add     x0, sp, #288
    mov     x1, x28
    mov     w2, #1
    bl      ww_scalar_check
    cbnz    w0, 9f
    add     x0, sp, #336
    mov     x1, x21
    bl      ww_scalar_from_be
    add     x0, sp, #336
    mov     x1, x28
    mov     w2, #1
    bl      ww_scalar_check
    cbnz    w0, 9f
    add     x0, sp, #384            // soma mod r
    add     x1, sp, #288
    add     x2, sp, #336
    add     x3, x28, #72
    bl      tc_bn_addmod
    add     x0, sp, #432            // contexto BE32
    add     x1, sp, #384
    bl      ww_scalar_to_be
    add     x0, sp, #560            // keyseed=HMAC(0^32,kx)
    mov     x1, #32
    bl      tc_bzero
    add     x0, sp, #560
    mov     x1, #32
    mov     x2, x19
    mov     x3, #32
    add     x4, sp, #464
    bl      tls_hmac_sha256
    add     x0, sp, #464            // KCK||PMK=KDF-512(...)
    mov     x1, #32
    adrp    x2, ww_str_sae_kck
    add     x2, x2, :lo12:ww_str_sae_kck
    mov     x3, #15
    add     x4, sp, #432
    mov     x5, #32
    add     x6, sp, #496
    mov     x7, #64
    bl      wifi_wpa_kdf_sha256
    cbnz    w0, 9f
    mov     x0, x22                 // KCK
    add     x1, sp, #496
    mov     x2, #32
    bl      tc_memcpy
    mov     x0, x23                 // PMK
    add     x1, sp, #528
    mov     x2, #32
    bl      tc_memcpy
    cbz     x24, 91f
    mov     x0, x24                 // PMKID=soma[0..15]
    add     x1, sp, #432
    mov     x2, #16
    bl      tc_memcpy
91: mov     w25, #0
9:  add     x0, sp, #128
    mov     x1, #512
    bl      tc_bzero
    mov     w0, w25
    ldr     x30, [sp, #64]
    ldp     x25, x28, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #768
    ret
90: mov     w0, #-1
    ret

wifi_sae_confirm:
    // x0=kck32 w1=send_confirm x2=scalar_proprio
    // x3=element_proprio x4=scalar_par x5=element_par
    // x6=confirm32
    cbz     x0, 90f
    cbz     x2, 90f
    cbz     x3, 90f
    cbz     x4, 90f
    cbz     x5, 90f
    cbz     x6, 90f
    cmp     w1, #1
    b.lo    90f
    movz    w9, #65535
    cmp     w1, w9
    b.hi    90f
    // frame 512: regs[0..127] msg[128..321]
    sub     sp, sp, #512
    stp     x19, x20, [sp]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     x22, x3
    mov     x23, x4
    mov     x24, x5
    mov     x25, x6
    add     x9, sp, #128
    strh    w20, [x9]               // send-confirm LE16
    add     x0, sp, #130
    mov     x1, x21
    mov     x2, #32
    bl      tc_memcpy
    add     x0, sp, #162
    mov     x1, x22
    mov     x2, #64
    bl      tc_memcpy
    add     x0, sp, #226
    mov     x1, x23
    mov     x2, #32
    bl      tc_memcpy
    add     x0, sp, #258
    mov     x1, x24
    mov     x2, #64
    bl      tc_memcpy
    mov     x0, x19
    mov     x1, #32
    add     x2, sp, #128
    mov     x3, #194
    mov     x4, x25
    bl      tls_hmac_sha256
    add     x0, sp, #128
    mov     x1, #208
    bl      tc_bzero
    mov     w0, #0
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp]
    add     sp, sp, #512
    ret
90: mov     w0, #-1
    ret

wifi_sae_confirm_verify:
    // idem wifi_sae_confirm + x7=confirm_esperado32
    cbz     x7, 90f
    sub     sp, sp, #256            // regs[0..63] tmp[128..159]
    stp     x19, x30, [sp]
    mov     x19, x7
    add     x6, sp, #128
    bl      wifi_sae_confirm
    cbnz    w0, 9f
    add     x0, sp, #128
    mov     x1, x19
    mov     x2, #32
    bl      tc_ct_diff
    cmp     w0, #0
    cset    w0, ne
    neg     w0, w0
9:  str     w0, [sp, #16]
    add     x0, sp, #128
    mov     x1, #32
    bl      tc_bzero
    ldr     w0, [sp, #16]
    ldp     x19, x30, [sp]
    add     sp, sp, #256
    ret
90: mov     w0, #-1
    ret

.section .rodata,"a",@progbits
.align 3
ww_str_pmk_name:    .ascii "PMK Name"
ww_str_pairwise:    .ascii "Pairwise key expansion"
ww_str_sae_hnp:     .ascii "SAE Hunting and Pecking"
ww_str_sae_kck:     .ascii "SAE KCK and PMK"
ww_str_h2e_u1:      .ascii "SAE Hash to Element u1 P1"
ww_str_h2e_u2:      .ascii "SAE Hash to Element u2 P2"
ww_invmix_coef:     .byte 14, 11, 13, 9
.align 3
ww_p256_prime_be:
    .byte 0xff,0xff,0xff,0xff,0x00,0x00,0x00,0x01
    .byte 0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00
    .byte 0x00,0x00,0x00,0x00,0xff,0xff,0xff,0xff
    .byte 0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff
.section .text,"ax",@progbits
