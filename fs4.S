.section .text,"ax",@progbits
// ============================================================
// PiOSFS v4 + seguranca -- nucleo em assembly (modulo novo).
// Formato completo em docs/PIOSFS-V4-E-USUARIOS.md e no modelo
// executavel tools/piosfs4.py (ferramenta de PC, como mkfs.py).
// Ligado ao kernel: fs.S usa fs4_crc32/fs4_name_validate/
// fs4_super_validate/fs4_journal_valid no caminho principal
// PiOSFS v4 (montagem, recuperacao do diario, escrita
// transacional). Nada aqui foi testado num Pi real -- provas
// em tools/test_piosfs_v4.py, tools/test_users.py e
// tools/test_fs.py (Unicorn, contra o modelo Python).
//
// API:
//   fs4_crc32          x0=buf x1=len -> w0=crc32 IEEE
//   fs4_sha256         x0=buf x1=len x2=out32
//   fs4_pass_hash      x0=senha w1=len x2=sal16 w3=iteracoes
//                      x4=out32. h=SHA256(sal||senha); repetir
//                      h=SHA256(h||sal). len<=128, iter>=1.
//   fs4_ct_equal       x0=a x1=b w2=len -> w0=1 igual (tempo
//                      constante: sem saida antecipada)
//   fs4_perm_check     w0=uid w1=papel(0 comum,1 admin,2 guard)
//                      w2=dono w3=modo w4=flags(bit0=sistema)
//                      w5=op(4 ler,2 escrever,1 executar)
//                      -> w0=1 permite, 0 nega. Serve tambem
//                      para "escrita na pasta pai" (op=2).
//                      admin/guard podem tudo; arquivo do
//                      sistema o comum nao escreve; resto modo
//                      dono (bits 8..6) ou outros (bits 2..0).
//   fs4_name_validate  x0=ptr w1=len -> w0=1 valido: 1..255
//                      bytes UTF-8 bem formado (sem overlong,
//                      sem surrogates, <=U+10FFFF), sem '/',
//                      sem controles, nem "." nem "..".
//   fs4_super_validate x0=bloco512 -> w0=1 se magic PIOSFS04,
//                      versao 4, bloco 512, entrada 512 e CRC ok
//   fs4_journal_valid  x0=cabecalho x1=alvos x2=payload
//                      w3=n_blocos x4=confirmacao -> w0=1 se a
//                      transacao esta confirmada e integra
//                      (magics, estado=1, seq igual, CRC certo);
//                      0 = descartar na recuperacao.
// Creditos do sistema: Desenvolvido por tiagoclc
// ============================================================

// ---- CRC32 (bit a bit; metadados sao blocos de 512 B) ----
fs4_crc32_update:                   // w0=crc corrente (sem xor
                                    // final) x1=buf x2=len -> w0
    cbz     x2, 9f
1:  ldrb    w3, [x1], #1
    eor     w0, w0, w3
    mov     w4, #8
2:  and     w5, w0, #1
    lsr     w0, w0, #1
    cbz     w5, 3f
    movz    w5, #33568
    movk    w5, #60856, lsl #16
    eor     w0, w0, w5
3:  subs    w4, w4, #1
    b.ne    2b
    subs    x2, x2, #1
    b.ne    1b
9:  ret

fs4_crc32:
    stp     x29, x30, [sp, #-16]!
    mov     x2, x1
    mov     x1, x0
    mov     w0, #-1
    bl      fs4_crc32_update
    mvn     w0, w0
    ldp     x29, x30, [sp], #16
    ret

fs4_ct_equal:
    mov     w3, #0                  // acumulador de diferencas
    cbz     w2, 2f
1:  ldrb    w4, [x0], #1
    ldrb    w5, [x1], #1
    eor     w4, w4, w5
    orr     w3, w3, w4
    subs    w2, w2, #1
    b.ne    1b
2:  cmp     w3, #0
    cset    w0, eq
    ret

// ---- Permissoes ----
fs4_perm_check:
    cmp     w1, #1                  // admin = guard: tudo
    b.ge    8f
    tbz     w4, #0, 1f              // nao e sistema
    cmp     w5, #2                  // sistema + escrever?
    b.ne    1f                      // ler/executar: pelo modo
    cmp     w1, #1                  // so administrador
    cset    w0, eq
    ret
1:  cmp     w0, w2                  // dono?
    b.ne    2f
    lsr     w3, w3, #6
2:  and     w3, w3, #7
    and     w3, w3, w5
    cmp     w3, #0
    cset    w0, ne
    ret
8:  mov     w0, #1
    ret

// ---- Nome: 1..255 bytes UTF-8 valido ----
fs4_name_validate:
    cbz     w1, 9f
    cmp     w1, #255
    b.hi    9f
    cmp     w1, #1
    b.ne    1f
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.eq    9f
1:  cmp     w1, #2
    b.ne    2f
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.ne    2f
    ldrb    w2, [x0, #1]
    cmp     w2, #'.'
    b.eq    9f
2:  mov     w2, #0                  // i
nv_loop:
    cmp     w2, w1
    b.ge    8f
    ldrb    w3, [x0, x2]            // byte inicial
    cmp     w3, #0x20
    b.lo    9f                      // controle/NUL
    cmp     w3, #0x7F
    b.eq    9f
    cmp     w3, #'/'
    b.eq    9f
    cmp     w3, #0x80
    b.lo    nv_ascii
    // sequencia multibyte: w4=n_cont, w5=code point, w6=minimo
    cmp     w3, #0xC2
    b.lo    9f                      // 0x80..0xC1: continuacao/overlong
    cmp     w3, #0xE0
    b.lo    nv_2
    cmp     w3, #0xF0
    b.lo    nv_3
    cmp     w3, #0xF5
    b.hs    9f
    mov     w4, #3
    and     w5, w3, #7
    movz    w6, #0
    movk    w6, #1, lsl #16
    b       nv_cont
nv_2:
    mov     w4, #1
    and     w5, w3, #0x1F
    mov     w6, #0x80
    b       nv_cont
nv_3:
    mov     w4, #2
    and     w5, w3, #0x0F
    movz    w6, #2048
nv_cont:
    add     w7, w2, w4
    cmp     w7, w1
    b.ge    9f                      // truncada (i+n_cont >= len)
    mov     w7, #0
1:  cmp     w7, w4
    b.ge    2f
    add     w8, w2, w7
    add     w8, w8, #1
    ldrb    w8, [x0, x8]
    and     w9, w8, #0xC0
    cmp     w9, #0x80
    b.ne    9f
    lsl     w5, w5, #6
    and     w8, w8, #0x3F
    orr     w5, w5, w8
    add     w7, w7, #1
    b       1b
2:  cmp     w5, w6
    b.lo    9f                      // overlong
    movz    w7, #65535
    movk    w7, #16, lsl #16
    cmp     w5, w7
    b.hi    9f
    movz    w7, #55296
    cmp     w5, w7
    b.lo    3f
    movz    w7, #57343
    cmp     w5, w7
    b.ls    9f                      // surrogate
3:  add     w2, w2, w4
    add     w2, w2, #1
    b       nv_loop
nv_ascii:
    add     w2, w2, #1
    b       nv_loop
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// ---- Superbloco v4 ----
fs4_super_validate:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    ldr     x0, [x19]
    movz    x1, #18768   // "PIOSFS04"
    movk    x1, #21327, lsl #16
    movk    x1, #21318, lsl #32
    movk    x1, #13360, lsl #48
    cmp     x0, x1
    b.ne    9f
    ldr     w0, [x19, #8]
    cmp     w0, #4
    b.ne    9f
    ldr     w0, [x19, #12]
    cmp     w0, #512
    b.ne    9f
    ldr     w0, [x19, #52]
    cmp     w0, #512
    b.ne    9f
    // CRC sobre o bloco com o campo @88 a zero: 3 trocos
    mov     w0, #-1
    mov     x1, x19
    mov     x2, #88
    bl      fs4_crc32_update
    mov     w20, w0
    adrp    x1, fs4_zero4
    add     x1, x1, :lo12:fs4_zero4
    mov     x2, #4
    mov     w0, w20
    bl      fs4_crc32_update
    mov     x1, x19
    add     x1, x1, #92
    mov     x2, #(512 - 92)
    bl      fs4_crc32_update
    mvn     w0, w0
    ldr     w1, [x19, #88]
    cmp     w0, w1
    cset    w0, eq
    b       10f
9:  mov     w0, #0
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---- Diario: transacao confirmada e integra? ----
fs4_journal_valid:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // cabecalho
    mov     x20, x1                 // alvos
    mov     x21, x2                 // payload
    mov     w22, w3                 // n
    mov     x23, x4                 // confirmacao
    cbz     w22, 9f
    cmp     w22, #64                // alvos u64 num bloco
    b.hi    9f
    ldr     x0, [x19]
    movz    x1, #18768   // "PIOSJR04"
    movk    x1, #21327, lsl #16
    movk    x1, #21066, lsl #32
    movk    x1, #13360, lsl #48
    cmp     x0, x1
    b.ne    9f
    ldr     w0, [x19, #16]          // n no cabecalho
    cmp     w0, w22
    b.ne    9f
    ldr     w0, [x19, #20]          // estado=1 preparada
    cmp     w0, #1
    b.ne    9f
    ldr     x0, [x23]
    movz    x1, #18768   // "PIOSJC04"
    movk    x1, #21327, lsl #16
    movk    x1, #17226, lsl #32
    movk    x1, #13360, lsl #48
    cmp     x0, x1
    b.ne    9f
    ldr     x0, [x19, #8]           // seq cabecalho
    ldr     x1, [x23, #8]           // seq confirmacao
    cmp     x0, x1
    b.ne    9f
    mov     w0, #-1
    mov     x1, x19
    mov     x2, #512
    bl      fs4_crc32_update
    mov     x1, x20
    mov     x2, #512
    bl      fs4_crc32_update
    mov     x1, x21
    lsl     x2, x22, #9
    bl      fs4_crc32_update
    mvn     w0, w0
    ldr     w1, [x23, #16]
    cmp     w0, w1
    cset    w0, eq
    b       10f
9:  mov     w0, #0
10: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ============================================================
// SHA-256 (FIPS 180-4), estado e W na pilha.
// sha256_block: x0=estado(8 u32) x1=bloco64; usa W em [sp..]
// chamado so por fs4_sha256 com frame montado.
// ============================================================
.macro ROR dst, src, n
    ror     \dst, \src, #\n
.endm

fs4_sha256:
    // frame: estado 0..31, W 32..287, cauda 288..415
    stp     x19, x20, [sp, #-480]!
    stp     x21, x22, [sp, #448]
    str     x30, [sp, #464]
    // cuidado: estado comeca em sp+0? stp escreveu em sp/sp+8.
    // -> deslocar tudo: estado=sp+16, W=sp+48, cauda=sp+304
    mov     x19, x0                 // dados
    mov     x20, x1                 // len
    mov     x21, x2                 // out
    adrp    x0, sha256_h0
    add     x0, x0, :lo12:sha256_h0
    add     x1, sp, #16
    mov     w2, #8
1:  ldr     w3, [x0], #4
    str     w3, [x1], #4
    subs    w2, w2, #1
    b.ne    1b
    mov     x22, x20                // restantes
sha_full:
    cmp     x22, #64
    b.lo    sha_tail
    add     x0, sp, #16
    mov     x1, x19
    bl      sha256_block
    add     x19, x19, #64
    sub     x22, x22, #64
    b       sha_full
sha_tail:
    add     x0, sp, #304            // cauda zerada (128 B)
    mov     w1, #128
1:  strb    wzr, [x0], #1
    subs    w1, w1, #1
    b.ne    1b
    add     x0, sp, #304
    mov     x1, x22
    cbz     x1, 2f
1:  ldrb    w2, [x19], #1
    strb    w2, [x0], #1
    subs    x1, x1, #1
    b.ne    1b
2:  add     x0, sp, #304
    mov     w1, #0x80
    strb    w1, [x0, x22]
    // comprimento em bits, big-endian, nos ultimos 8 B do
    // bloco final (1 ou 2 blocos conforme a cauda)
    lsl     x1, x20, #3
    cmp     x22, #56
    b.lo    3f
    add     x2, x0, #120
    b       4f
3:  add     x2, x0, #56
4:  mov     w3, #8
1:  sub     w3, w3, #1
    strb    w1, [x2, x3]
    lsr     x1, x1, #8
    cbnz    w3, 1b
    add     x0, sp, #16
    add     x1, sp, #304
    bl      sha256_block
    cmp     x22, #56
    b.lo    sha_out
    add     x0, sp, #16
    add     x1, sp, #368
    bl      sha256_block
sha_out:
    add     x0, sp, #16
    mov     w1, #8
1:  ldr     w2, [x0], #4
    rev     w2, w2                  // big-endian na saida
    str     w2, [x21], #4
    subs    w1, w1, #1
    b.ne    1b
    ldr     x30, [sp, #464]
    ldp     x21, x22, [sp, #448]
    ldp     x19, x20, [sp], #480
    ret

// sha256_block: x0=estado x1=bloco. W fica em [sp, #-256] local.
// Preserva x19-x28 do chamador (nao os usa).
sha256_block:
    sub     sp, sp, #288
    str     x30, [sp, #272]
    str     x0, [sp, #256]          // estado
    str     x1, [sp, #264]          // bloco
    // W[0..15] big-endian
    mov     w2, #0
1:  ldr     x1, [sp, #264]
    ldr     w3, [x1, w2, uxtw #2]
    rev     w3, w3
    str     w3, [sp, w2, uxtw #2]
    add     w2, w2, #1
    cmp     w2, #16
    b.lo    1b
    // W[16..63]
sha_w:
    cmp     w2, #64
    b.ge    sha_rounds
    sub     w3, w2, #15
    ldr     w3, [sp, w3, uxtw #2]   // w[t-15]
    ror     w4, w3, #7
    ror     w5, w3, #18
    eor     w4, w4, w5
    lsr     w5, w3, #3
    eor     w4, w4, w5              // s0
    sub     w3, w2, #2
    ldr     w3, [sp, w3, uxtw #2]   // w[t-2]
    ror     w5, w3, #17
    ror     w6, w3, #19
    eor     w5, w5, w6
    lsr     w6, w3, #10
    eor     w5, w5, w6              // s1
    sub     w3, w2, #16
    ldr     w3, [sp, w3, uxtw #2]
    add     w4, w4, w3
    sub     w3, w2, #7
    ldr     w3, [sp, w3, uxtw #2]
    add     w4, w4, w3
    add     w4, w4, w5
    str     w4, [sp, w2, uxtw #2]
    add     w2, w2, #1
    b       sha_w
sha_rounds:
    ldr     x0, [sp, #256]
    ldp     w8, w9, [x0]            // a b
    ldp     w10, w11, [x0, #8]      // c d
    ldp     w12, w13, [x0, #16]     // e f
    ldp     w14, w15, [x0, #24]     // g h
    mov     w2, #0                  // t
sha_round:
    cmp     w2, #64
    b.ge    sha_add
    // S1 = ror6(e)^ror11(e)^ror25(e)
    ror     w3, w12, #6
    ror     w4, w12, #11
    eor     w3, w3, w4
    ror     w4, w12, #25
    eor     w3, w3, w4
    // ch = (e&f)^(~e&g)
    and     w4, w12, w13
    mvn     w5, w12
    and     w5, w5, w14
    eor     w4, w4, w5
    // temp1 = h+S1+ch+K[t]+W[t]
    add     w3, w3, w15
    add     w3, w3, w4
    adrp    x4, sha256_k
    add     x4, x4, :lo12:sha256_k
    ldr     w4, [x4, w2, uxtw #2]
    add     w3, w3, w4
    ldr     w4, [sp, w2, uxtw #2]
    add     w3, w3, w4              // temp1 em w3
    // S0 = ror2(a)^ror13(a)^ror22(a)
    ror     w4, w8, #2
    ror     w5, w8, #13
    eor     w4, w4, w5
    ror     w5, w8, #22
    eor     w4, w4, w5
    // maj = (a&b)^(a&c)^(b&c)
    and     w5, w8, w9
    and     w6, w8, w10
    eor     w5, w5, w6
    and     w6, w9, w10
    eor     w5, w5, w6
    add     w4, w4, w5              // temp2
    mov     w15, w14                // h=g
    mov     w14, w13                // g=f
    mov     w13, w12                // f=e
    add     w12, w11, w3            // e=d+temp1
    mov     w11, w10                // d=c
    mov     w10, w9                 // c=b
    mov     w9, w8                  // b=a
    add     w8, w3, w4              // a=temp1+temp2
    add     w2, w2, #1
    b       sha_round
sha_add:
    ldr     x0, [sp, #256]
    ldr     w2, [x0]
    add     w2, w2, w8
    str     w2, [x0]
    ldr     w2, [x0, #4]
    add     w2, w2, w9
    str     w2, [x0, #4]
    ldr     w2, [x0, #8]
    add     w2, w2, w10
    str     w2, [x0, #8]
    ldr     w2, [x0, #12]
    add     w2, w2, w11
    str     w2, [x0, #12]
    ldr     w2, [x0, #16]
    add     w2, w2, w12
    str     w2, [x0, #16]
    ldr     w2, [x0, #20]
    add     w2, w2, w13
    str     w2, [x0, #20]
    ldr     w2, [x0, #24]
    add     w2, w2, w14
    str     w2, [x0, #24]
    ldr     w2, [x0, #28]
    add     w2, w2, w15
    str     w2, [x0, #28]
    ldr     x30, [sp, #272]
    add     sp, sp, #288
    ret

// ---- Hash de palavra-passe com sal, iterado ----
fs4_pass_hash:
    // frame: buf sal+senha 0..159, h 160..191, buf2 h+sal 192..239
    stp     x19, x20, [sp, #-320]!
    stp     x21, x22, [sp, #272]
    str     x23, [sp, #288]
    str     x30, [sp, #304]
    mov     x19, x0                 // senha
    mov     w20, w1                 // len
    mov     x21, x2                 // sal
    mov     w22, w3                 // iteracoes
    mov     x23, x4                 // out
    cmp     w20, #128
    b.hi    ph_done                 // fora do contrato: nao escreve
    cbz     w22, ph_done
    add     x0, sp, #16             // buf (apos x19/x20 guardados)
    mov     x1, x21
    mov     w2, #16
1:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    w2, w2, #1
    b.ne    1b
    mov     x1, x19
    mov     w2, w20
    cbz     w2, 2f
1:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    w2, w2, #1
    b.ne    1b
2:  add     x0, sp, #16
    add     x1, x20, #16
    add     x2, sp, #176            // h
    bl      fs4_sha256
    sub     w22, w22, #1
ph_loop:
    cbz     w22, ph_out
    add     x0, sp, #208            // buf2 = h || sal
    add     x1, sp, #176
    mov     w2, #32
1:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    w2, w2, #1
    b.ne    1b
    mov     x1, x21
    mov     w2, #16
1:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    w2, w2, #1
    b.ne    1b
    add     x0, sp, #208
    mov     x1, #48
    add     x2, sp, #176
    bl      fs4_sha256
    sub     w22, w22, #1
    b       ph_loop
ph_out:
    add     x1, sp, #176
    mov     x0, x23
    mov     w2, #32
1:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    w2, w2, #1
    b.ne    1b
ph_done:
    ldr     x30, [sp, #304]
    ldr     x23, [sp, #288]
    ldp     x21, x22, [sp, #272]
    ldp     x19, x20, [sp], #320
    ret

.section .rodata,"a",@progbits
.align 2
fs4_zero4: .word 0
sha256_h0:
    .word 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    .word 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
sha256_k:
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
