    .section .text,"ax",@progbits
// ============================================================
// zip.S - ZIP + DEFLATE/INFLATE em assembly AArch64 puro.
// PiOS-ASM v0.13. Desenvolvido por tiagoclc
//
// Partilhado pela pish (zip/unzip) e pelo Gerenciador de
// arquivos (compactar/extrair). Trabalha so sobre buffers em
// memoria: quem chama le o arquivo para RAM, chama aqui e
// grava o resultado. Sem dependencias de outros .S.
// INTEGRACAO: incluir ANTES de pish.S no boot.S
// (.include "zip.S") e somar zip.S ao SRC do Makefile.
// Nada testado em Pi real; provas em tools/test_zip.py
// (Unicorn, contra zipfile/zlib do Python nos dois sentidos).
//
// ---------------- API ----------------
// Argumentos x0..x7, retorno x0 (ou w0); x19..x28
// preservados. Erros negativos (testar <0 chega; os codigos
// distinguem a causa p/ mensagens honestas na UI):
//   -1 argumento invalido        -5 nome inseguro
//   -2 buffer de saida pequeno   -6 nao suportado (metodo,
//      (zip_needed = bytes          ZIP64, encriptado,
//       necessarios)                multi-disco)
//   -3 formato invalido/corrompido
//   -4 nao encontrado            -7 CRC nao confere
//                                -8 limite excedido
//
//   zip_crc32     x0=buf x1=len -> w0=CRC32 IEEE (ZIP/zlib)
//   zip_name_safe x0=nome x1=len -> w0=1 seguro / 0 nao.
//                 Seguro: 1..512 bytes, relativo (sem '/'
//                 inicial), sem componente "."/".."/vazio
//                 (exceto '/' final de pasta), sem '\', sem
//                 "X:" inicial, sem NUL/controlos. E a regra
//                 de zip_create e zip_extract: ZIP hostil com
//                 "../" ou absoluto nunca sai do destino.
//                 Quem extrai deve ainda juntar ao destino e
//                 confirmar o prefixo (defesa dupla).
//   zip_deflate_bound x0=len -> x0=len+len/8+16 (pior caso)
//   zip_deflate   x0=src x1=len x2=dst x3=dst_cap
//                 -> x0=bytes escritos ou erro. DEFLATE cru
//                 (RFC 1951, sem zlib/gzip): bloco unico
//                 Huffman fixo, LZ77 hash+cabeias, janela
//                 32 KiB, match 3..258, lazy de 1 passo.
//                 Exige dst_cap >= bound; senao -2 com
//                 zip_needed=bound. Incompressiveis crescem
//                 ate ~12,5% (zip_create cai p/ store).
//   zip_inflate   x0=src x1=len x2=dst x3=dst_cap
//                 -> x0=bytes produzidos ou erro (-2 se dst
//                 encher; -3 se corrompido). DEFLATE cru
//                 completo: stored, Huffman fixo e dinamico.
//                 Rejeita codigos invalidos/sobrelotados,
//                 distancia alem do produzido, simbolo de
//                 comprimento/distancia reservado. Bytes apos
//                 o bloco final sao ignorados (quem chama
//                 limita pelo comp_size).
//   zip_create    x0=entradas x1=count x2=dst x3=dst_cap
//                 -> x0=tamanho total ou erro. Entradas:
//                 vetor de structs de 40 bytes:
//                   +0 nome_ptr  +8 nome_len  +16 dados_ptr
//                   +24 dados_len  +32 metodo u32 (0/8)
//                   +36 reservado (ignorado)
//                 Metodo 8 = deflate se compensar, senao
//                 store (cabecalho diz o metodo real).
//                 Diretorio: nome com '/' final, dados_len=0.
//                 Nomes validados (-5). Cabecalhos locais +
//                 diretorio central + EOCD, flag UTF-8,
//                 atributos Unix 0100644/0040755, data DOS
//                 fixa 1980-01-01 (deterministico; mtime fica
//                 p/ API v2). dst_cap tem de cobrir o pior
//                 caso 22+soma(76+2*nome+dados+(metodo8?
//                 dados/8+16:0)); senao -2/zip_needed. A
//                 saida real costuma ser bem menor.
//                 count=0 -> ZIP vazio valido (22 bytes).
//   zip_count     x0=buf x1=len -> x0=n_entradas ou erro
//   zip_entry_info x0=buf x1=len x2=indice x3=saida(64 B)
//                 -> w0=0 ou erro. Saida: +0 nome_ptr (dentro
//                 de buf, sem NUL; usar nome_len), +8 nome_
//                 len, +16 metodo u32, +20 flags u32, +24
//                 crc32 u32, +28 reservado, +32 comp_size,
//                 +40 uncomp_size, +48 local_offset (ja
//                 ajustado), +56 dos_datetime (data<<16|hora).
//                 Listar nao valida nome: mostrar/extrair so
//                 apos zip_name_safe (extract valida sempre).
//   zip_find      x0=buf x1=len x2=nome x3=nome_len
//                 -> x0=indice, -4 se nao existe, ou erro.
//   zip_extract   x0=buf x1=len x2=indice x3=dst x4=dst_cap
//                 -> x0=bytes produzidos ou erro. Valida
//                 nome (-5), metodo 0/8 sem encriptacao (-6),
//                 cabecalho local == central, dados antes do
//                 diretorio central, tamanhos e CRC (-7).
//                 dst_cap < uncomp -> -2/zip_needed=uncomp
//                 (guarda anti zip-bomb: o teto e de quem
//                 chama). Diretorio devolve 0 (criar a pasta
//                 e com quem chama); dst pode ser 0 se
//                 uncomp=0.
//   zip_needed    u64 global: bytes necessarios apos -2
//                 (exato, exceto zip_inflate onde e o minimo
//                 ja conhecido ao encher: tentar maior).
// Buffers p/ a pish (1 MiB cada): zip_in_buf, zip_out_buf,
// zip_tmp_buf. O codec em si nao tem teto de 1 MiB; o limite
// da pish vem destes buffers.
//
// ---------------- Limites honestos ----------------
// - Sem ZIP64: arquivo/total/offsets < ~4 GiB, nome <= 512,
//   zip_create count <= 8192 (ler: ate 65535 do formato).
//   ZIP64/multi-disco/encriptado/metodo != 0,8 -> -6.
// - Leitura aceita comentario no EOCD, extra fields, data
//   descriptor (bit 3; tamanhos do diretorio central) e lixo
//   prefixado (self-extracting; offsets ajustados).
// - Nao reentrante/thread-safe: estado e tabelas globais em
//   .bss (~260 KiB + 3 MiB de buffers da pish). Uso
//   sequencial, como o resto do kernel cooperativo.
// - Inflate Huffman bit a bit (estilo puff): correto, nao o
//   mais rapido. Deflate sem Huffman dinamico: razao abaixo
//   do zlib nivel 6 em geral, boa em texto/repetitivo.
// ============================================================
    .global zip_crc32, zip_deflate, zip_inflate, zip_name_safe
    .global zip_in_buf, zip_out_buf, zip_tmp_buf

// ---------- CRC32 ----------
zip_crc32:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    adrp    x0, zip_crc_ready
    add     x0, x0, :lo12:zip_crc_ready
    ldr     w0, [x0]
    cbnz    w0, 2f
    // gerar tabela
    mov     w21, #0
11: mov     w22, w21
    mov     w0, #8
12: tst     w22, #1
    b.eq    13f
    lsr     w22, w22, #1
    movz    w1, #33568
    movk    w1, #60856, lsl #16
    eor     w22, w22, w1
    b       14f
13: lsr     w22, w22, #1
14: sub     w0, w0, #1
    cbnz    w0, 12b
    adrp    x0, zip_crc_table
    add     x0, x0, :lo12:zip_crc_table
    str     w22, [x0, w21, uxtw #2]
    add     w21, w21, #1
    cmp     w21, #256
    b.lt    11b
    adrp    x0, zip_crc_ready
    add     x0, x0, :lo12:zip_crc_ready
    mov     w1, #1
    str     w1, [x0]
2:  mov     w21, #0xFFFFFFFF
    mov     x22, #0
21: cmp     x22, x20
    b.ge    22f
    ldrb    w0, [x19, x22]
    eor     w0, w0, w21
    and     w0, w0, #0xFF
    adrp    x1, zip_crc_table
    add     x1, x1, :lo12:zip_crc_table
    ldr     w0, [x1, w0, uxtw #2]
    lsr     w21, w21, #8
    eor     w21, w21, w0
    add     x22, x22, #1
    b       21b
22: mvn     w0, w21
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- nome seguro ----------
zip_name_safe:
    cbz     x1, 9f
    cmp     x1, #512
    b.hi    9f
    ldrb    w2, [x0]
    cmp     w2, #'/'
    b.eq    9f
    cmp     w2, #92                 // barra invertida
    b.eq    9f
    cmp     x1, #2
    b.lt    1f
    ldrb    w2, [x0, #1]
    cmp     w2, #':'
    b.eq    9f                      // X: unidade
1:  mov     x2, #0                  // pos
    mov     x3, #0                  // inicio componente
2:  cmp     x2, x1
    b.ge    5f
    ldrb    w4, [x0, x2]
    cbz     w4, 9f
    cmp     w4, #32
    b.lt    9f
    cmp     w4, #92
    b.eq    9f
    cmp     w4, #'/'
    b.ne    4f
    // componente [x3,x2)
    sub     x5, x2, x3
    cbz     x5, 9f                  // // vazio
    cmp     x5, #1
    b.ne    3f
    ldrb    w4, [x0, x3]
    cmp     w4, #'.'
    b.eq    9f                      // ./ nao
3:  cmp     x5, #2
    b.ne    31f
    ldrb    w4, [x0, x3]
    cmp     w4, #'.'
    b.ne    31f
    ldrb    w4, [x0, x3]
    add     x6, x3, #1
    ldrb    w4, [x0, x6]
    cmp     w4, #'.'
    b.eq    9f                      // ../ nao
31: add     x3, x2, #1
4:  add     x2, x2, #1
    b       2b
5:  // ultimo componente (pode ser vazio se terminar /)
    sub     x5, x1, x3
    cbz     x5, 8f                  // pasta "nome/"
    cmp     x5, #1
    b.ne    6f
    ldrb    w4, [x0, x3]
    cmp     w4, #'.'
    b.eq    9f
6:  cmp     x5, #2
    b.ne    8f
    ldrb    w4, [x0, x3]
    cmp     w4, #'.'
    b.ne    8f
    add     x6, x3, #1
    ldrb    w4, [x0, x6]
    cmp     w4, #'.'
    b.eq    9f
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// ---------- inflate ----------
// Estado global (nao reentrante, como o resto do nucleo).
// zip_bits: w0=n (0..16) -> w0=valor; zip_err=1 se faltar
// entrada. Bits LSB primeiro (RFC 1951).
zip_bits:
    mov     w5, w0                  // n
    adrp    x1, zip_bitcnt
    add     x1, x1, :lo12:zip_bitcnt
    ldr     w2, [x1]
    adrp    x3, zip_bitbuf
    add     x3, x3, :lo12:zip_bitbuf
    ldr     w3, [x3]
1:  cmp     w2, w5
    b.ge    2f
    adrp    x4, zip_in_ptr
    add     x4, x4, :lo12:zip_in_ptr
    ldr     x6, [x4]
    adrp    x7, zip_in_end
    add     x7, x7, :lo12:zip_in_end
    ldr     x7, [x7]
    cmp     x6, x7
    b.ge    9f
    ldrb    w7, [x6]
    add     x6, x6, #1
    str     x6, [x4]
    lsl     w7, w7, w2
    orr     w3, w3, w7
    add     w2, w2, #8
    b       1b
2:  mov     w4, #1
    lsl     w4, w4, w5
    sub     w4, w4, #1
    and     w0, w3, w4
    lsr     w3, w3, w5
    sub     w2, w2, w5
    adrp    x1, zip_bitcnt
    add     x1, x1, :lo12:zip_bitcnt
    str     w2, [x1]
    adrp    x1, zip_bitbuf
    add     x1, x1, :lo12:zip_bitbuf
    str     w3, [x1]
    ret
9:  adrp    x4, zip_err
    add     x4, x4, :lo12:zip_err
    mov     w5, #1
    str     w5, [x4]
    mov     w0, #0
    ret

// Huffman canonico estilo puff: struct {count[16] u16,
// symbol[288] u16}. zip_huff_build: x0=struct x1=lengths
// (bytes) w2=n -> w0=0 ok / -1 invalido. Incompleto so e
// aceite com um unico simbolo (caso real em distancias).
zip_huff_build:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     w0, #0
1:  cmp     w0, #16
    b.ge    2f
    strh    wzr, [x19, w0, uxtw #1]
    add     w0, w0, #1
    b       1b
2:  mov     w22, #0                 // total simbolos
    mov     w0, #0
21: cmp     w0, w21
    b.ge    3f
    ldrb    w1, [x20, x0]
    cmp     w1, #15
    b.hi    90f
    cbz     w1, 22f
    add     w22, w22, #1
    ldrh    w2, [x19, w1, uxtw #1]
    add     w2, w2, #1
    strh    w2, [x19, w1, uxtw #1]
22: add     w0, w0, #1
    b       21b
3:  // verificar sobrelotacao/incompleto
    mov     w23, #1                 // left
    mov     w0, #1
31: cmp     w0, #15
    b.gt    4f
    lsl     w23, w23, #1
    ldrh    w1, [x19, w0, uxtw #1]
    sub     w23, w23, w1
    cmp     w23, #0
    b.lt    90f
    add     w0, w0, #1
    b       31b
4:  cbz     w23, 5f
    cmp     w22, #1
    b.ne    90f                     // incompleto com >1 simbolo
5:  // offsets por comprimento em zip_offs[16]
    adrp    x0, zip_offs
    add     x0, x0, :lo12:zip_offs
    strh    wzr, [x0]
    strh    wzr, [x0, #2]
    mov     w1, #1
51: cmp     w1, #15
    b.ge    6f
    ldrh    w2, [x19, w1, uxtw #1]
    adrp    x0, zip_offs
    add     x0, x0, :lo12:zip_offs
    ldrh    w3, [x0, w1, uxtw #1]
    add     w2, w2, w3
    add     w1, w1, #1
    strh    w2, [x0, w1, uxtw #1]
    b       51b
6:  mov     w0, #0
61: cmp     w0, w21
    b.ge    8f
    ldrb    w1, [x20, x0]
    cbz     w1, 62f
    adrp    x2, zip_offs
    add     x2, x2, :lo12:zip_offs
    ldrh    w3, [x2, w1, uxtw #1]
    add     x4, x19, #32
    strh    w0, [x4, w3, uxtw #1]
    add     w3, w3, #1
    strh    w3, [x2, w1, uxtw #1]
62: add     w0, w0, #1
    b       61b
8:  mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// zip_huff_decode: x0=struct -> w0=simbolo ou -1
zip_huff_decode:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     w20, #0                 // code
    mov     w21, #0                 // first
    mov     w22, #0                 // index
    mov     w23, #1                 // len
1:  cmp     w23, #15
    b.gt    90f
    mov     w0, #1
    bl      zip_bits
    mov     w9, w0                  // bit (w0 vai ser o erro)
    adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    orr     w20, w20, w9
    ldrh    w24, [x19, w23, uxtw #1]  // count
    sub     w0, w20, w21
    cmp     w0, w24
    b.lt    8f
    add     w22, w22, w24
    add     w21, w21, w24
    lsl     w21, w21, #1
    lsl     w20, w20, #1
    add     w23, w23, #1
    b       1b
8:  sub     w0, w20, w21
    add     w0, w22, w0
    add     x1, x19, #32
    ldrh    w0, [x1, w0, uxtw #1]
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

zip_inflate:
    cbz     x1, 1f
    cbz     x0, 91f
1:  cbz     x3, 2f
    cbz     x2, 91f
2:  stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x4, zip_in_ptr
    add     x4, x4, :lo12:zip_in_ptr
    str     x0, [x4]
    add     x0, x0, x1
    adrp    x4, zip_in_end
    add     x4, x4, :lo12:zip_in_end
    str     x0, [x4]
    adrp    x4, zip_out_ptr
    add     x4, x4, :lo12:zip_out_ptr
    str     x2, [x4]
    adrp    x4, zip_out_start
    add     x4, x4, :lo12:zip_out_start
    str     x2, [x4]
    add     x2, x2, x3
    adrp    x4, zip_out_end
    add     x4, x4, :lo12:zip_out_end
    str     x2, [x4]
    adrp    x4, zip_bitbuf
    add     x4, x4, :lo12:zip_bitbuf
    str     wzr, [x4]
    adrp    x4, zip_bitcnt
    add     x4, x4, :lo12:zip_bitcnt
    str     wzr, [x4]
    adrp    x4, zip_err
    add     x4, x4, :lo12:zip_err
    str     wzr, [x4]
1:  // bloco: BFINAL + BTYPE
    mov     w0, #1
    bl      zip_bits
    mov     w19, w0
    mov     w0, #2
    bl      zip_bits
    adrp    x4, zip_err
    add     x4, x4, :lo12:zip_err
    ldr     w4, [x4]
    cbnz    w4, 90f
    cmp     w0, #0
    b.eq    2f
    cmp     w0, #1
    b.eq    3f
    cmp     w0, #2
    b.eq    4f
    b       90f
2:  bl      zip_inflate_stored
    b       5f
3:  bl      zip_fixed_tables
    cbnz    w0, 90f
    bl      zip_inflate_block
    b       5f
4:  bl      zip_dynamic_tables
    cbnz    w0, 90f
    bl      zip_inflate_block
5:  cbnz    w0, 90f
    cbz     w19, 1b
    adrp    x0, zip_out_ptr
    add     x0, x0, :lo12:zip_out_ptr
    ldr     x0, [x0]
    adrp    x1, zip_out_start
    add     x1, x1, :lo12:zip_out_start
    ldr     x1, [x1]
    sub     x0, x0, x1
    b       99f
90: adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    92f
    mov     x0, #-3
    b       99f
92: adrp    x0, zip_out_ptr
    add     x0, x0, :lo12:zip_out_ptr        // dst encheu: zip_needed
    ldr     x0, [x0]                // = produzido + 1 (minimo)
    adrp    x1, zip_out_start
    add     x1, x1, :lo12:zip_out_start
    ldr     x1, [x1]
    sub     x0, x0, x1
    add     x0, x0, #1
    adrp    x1, zip_needed
    add     x1, x1, :lo12:zip_needed
    str     x0, [x1]
    mov     x0, #-2
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret
91: mov     x0, #-1
    ret

zip_inflate_stored:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    // alinhar ao byte
    adrp    x0, zip_bitcnt
    add     x0, x0, :lo12:zip_bitcnt
    ldr     w0, [x0]
    and     w0, w0, #7
    cbz     w0, 1f
    bl      zip_bits
1:  mov     w0, #16
    bl      zip_bits
    mov     w19, w0                 // LEN
    mov     w0, #16
    bl      zip_bits
    mov     w9, w0                  // NLEN
    adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    mvn     w0, w9
    and     w0, w0, #0xFFFF
    cmp     w0, w19
    b.ne    90f
    // copiar LEN bytes (bitbuf pode ter bytes inteiros)
    mov     w20, w19
2:  cbz     w20, 8f
    mov     w0, #8
    bl      zip_bits
    mov     w21, w0                 // byte
    adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    bl      zip_out_byte
    cbnz    w0, 90f
    sub     w20, w20, #1
    b       2b
8:  mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// zip_out_byte: w21=byte -> w0=0/-1 (convencao interna;
// transbordo marca zip_err=2 p/ o -2 do zip_inflate)
zip_out_byte:
    adrp    x0, zip_out_ptr
    add     x0, x0, :lo12:zip_out_ptr
    ldr     x1, [x0]
    adrp    x2, zip_out_end
    add     x2, x2, :lo12:zip_out_end
    ldr     x2, [x2]
    cmp     x1, x2
    b.ge    9f
    strb    w21, [x1]
    add     x1, x1, #1
    str     x1, [x0]
    mov     w0, #0
    ret
9:  adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    mov     w1, #2
    str     w1, [x0]
    mov     w0, #-1
    ret

zip_fixed_tables:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, zip_lengths
    add     x0, x0, :lo12:zip_lengths
    mov     w1, #0
1:  cmp     w1, #144
    b.ge    2f
    mov     w2, #8
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       1b
2:  cmp     w1, #256
    b.ge    3f
    mov     w2, #9
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       2b
3:  cmp     w1, #280
    b.ge    4f
    mov     w2, #7
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       3b
4:  cmp     w1, #288
    b.ge    5f
    mov     w2, #8
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       4b
5:  adrp    x0, zip_lit_huff
    add     x0, x0, :lo12:zip_lit_huff
    adrp    x1, zip_lengths
    add     x1, x1, :lo12:zip_lengths
    mov     w2, #288
    bl      zip_huff_build
    cbnz    w0, 9f
    adrp    x0, zip_lengths
    add     x0, x0, :lo12:zip_lengths
    mov     w1, #0
6:  cmp     w1, #32
    b.ge    7f
    mov     w2, #5
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       6b
7:  adrp    x0, zip_dist_huff
    add     x0, x0, :lo12:zip_dist_huff
    adrp    x1, zip_lengths
    add     x1, x1, :lo12:zip_lengths
    mov     w2, #32
    bl      zip_huff_build
9:  ldp     x19, x30, [sp], #16
    ret

zip_dynamic_tables:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w0, #5
    bl      zip_bits
    add     w19, w0, #257           // HLIT
    mov     w0, #5
    bl      zip_bits
    add     w20, w0, #1             // HDIST
    mov     w0, #4
    bl      zip_bits
    add     w21, w0, #4             // HCLEN
    adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    cmp     w19, #288
    b.hi    90f
    cmp     w20, #32
    b.hi    90f
    // comprimentos do codigo de comprimentos
    adrp    x0, zip_cl_lengths
    add     x0, x0, :lo12:zip_cl_lengths
    mov     w1, #0
1:  cmp     w1, #19
    b.ge    2f
    strb    wzr, [x0, x1]
    add     w1, w1, #1
    b       1b
2:  mov     w22, #0
21: cmp     w22, w21
    b.ge    3f
    mov     w0, #3
    bl      zip_bits
    mov     w23, w0
    adrp    x0, zip_cl_order
    add     x0, x0, :lo12:zip_cl_order
    ldrb    w0, [x0, x22]
    adrp    x1, zip_cl_lengths
    add     x1, x1, :lo12:zip_cl_lengths
    strb    w23, [x1, x0]
    add     w22, w22, #1
    b       21b
3:  adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    adrp    x0, zip_cl_huff
    add     x0, x0, :lo12:zip_cl_huff
    adrp    x1, zip_cl_lengths
    add     x1, x1, :lo12:zip_cl_lengths
    mov     w2, #19
    bl      zip_huff_build
    cbnz    w0, 90f
    // ler HLIT+HDIST comprimentos
    add     w22, w19, w20           // total
    mov     w23, #0                 // indice
4:  cmp     w23, w22
    b.ge    6f
    adrp    x0, zip_cl_huff
    add     x0, x0, :lo12:zip_cl_huff
    bl      zip_huff_decode
    cmp     w0, #0
    b.lt    90f
    cmp     w0, #16
    b.lt    41f
    cmp     w0, #16
    b.eq    42f
    cmp     w0, #17
    b.eq    43f
    cmp     w0, #18
    b.eq    44f
    b       90f
41: adrp    x1, zip_lengths
    add     x1, x1, :lo12:zip_lengths
    strb    w0, [x1, x23]
    add     w23, w23, #1
    b       4b
42: cbz     w23, 90f
    mov     w0, #2
    bl      zip_bits
    add     w24, w0, #3             // repetir anterior
    adrp    x0, zip_lengths
    add     x0, x0, :lo12:zip_lengths
    sub     w1, w23, #1
    ldrb    w25, [x0, x1]
    b       45f
43: mov     w0, #3
    bl      zip_bits
    add     w24, w0, #3
    mov     w25, #0
    b       45f
44: mov     w0, #7
    bl      zip_bits
    add     w24, w0, #11
    mov     w25, #0
45: adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    add     w0, w23, w24
    cmp     w0, w22
    b.hi    90f
46: cbz     w24, 4b
    adrp    x0, zip_lengths
    add     x0, x0, :lo12:zip_lengths
    strb    w25, [x0, x23]
    add     w23, w23, #1
    sub     w24, w24, #1
    b       46b
6:  // fim de bloco tem de existir
    adrp    x0, zip_lengths
    add     x0, x0, :lo12:zip_lengths
    ldrb    w0, [x0, #256]
    cbz     w0, 90f
    adrp    x0, zip_lit_huff
    add     x0, x0, :lo12:zip_lit_huff
    adrp    x1, zip_lengths
    add     x1, x1, :lo12:zip_lengths
    mov     w2, w19
    bl      zip_huff_build
    cbnz    w0, 90f
    adrp    x0, zip_dist_huff
    add     x0, x0, :lo12:zip_dist_huff
    adrp    x1, zip_lengths
    add     x1, x1, :lo12:zip_lengths
    add     x1, x1, x19
    mov     w2, w20
    bl      zip_huff_build
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

zip_inflate_block:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
1:  adrp    x0, zip_lit_huff
    add     x0, x0, :lo12:zip_lit_huff
    bl      zip_huff_decode
    cmp     w0, #0
    b.lt    90f
    cmp     w0, #256
    b.eq    8f
    b.gt    2f
    mov     w21, w0
    bl      zip_out_byte
    cbnz    w0, 90f
    b       1b
2:  cmp     w0, #285
    b.hi    90f
    sub     w19, w0, #257           // indice comprimento
    adrp    x0, zip_len_base
    add     x0, x0, :lo12:zip_len_base
    ldrh    w20, [x0, w19, uxtw #1]
    adrp    x0, zip_len_extra
    add     x0, x0, :lo12:zip_len_extra
    ldrb    w0, [x0, w19, uxtw]
    cbz     w0, 21f
    bl      zip_bits
    add     w20, w20, w0
21: adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    adrp    x0, zip_dist_huff
    add     x0, x0, :lo12:zip_dist_huff
    bl      zip_huff_decode
    cmp     w0, #0
    b.lt    90f
    cmp     w0, #29
    b.hi    90f
    mov     w19, w0
    adrp    x0, zip_dist_base
    add     x0, x0, :lo12:zip_dist_base
    ldrh    w22, [x0, w19, uxtw #1]
    adrp    x0, zip_dist_extra
    add     x0, x0, :lo12:zip_dist_extra
    ldrb    w0, [x0, w19, uxtw]
    cbz     w0, 22f
    bl      zip_bits
    add     w22, w22, w0
22: adrp    x0, zip_err
    add     x0, x0, :lo12:zip_err
    ldr     w0, [x0]
    cbnz    w0, 90f
    // copiar w20 bytes de out-w22
    adrp    x0, zip_out_ptr
    add     x0, x0, :lo12:zip_out_ptr
    ldr     x23, [x0]
    adrp    x0, zip_out_start
    add     x0, x0, :lo12:zip_out_start
    ldr     x0, [x0]
    sub     x1, x23, x0
    cmp     x1, x22
    b.lt    90f                     // distancia alem do inicio
    sub     x24, x23, x22           // fonte
    mov     w25, w20
23: cbz     w25, 1b
    ldrb    w21, [x24]
    add     x24, x24, #1
    stp     x23, x24, [sp, #-16]!
    bl      zip_out_byte
    ldp     x23, x24, [sp], #16
    cbnz    w0, 90f
    sub     w25, w25, #1
    b       23b
8:  mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

    .section .text

// ---------- deflate (compressao) ----------
// Bloco unico Huffman fixo, LZ77 hash+cabeias, janela 32 KiB,
// match 3..258, lazy de 1 passo. Estado do escritor de bits:
//   x19=src x20=len x21=dst x22=out_ptr w23=bitbuf w24=bitcnt
//   x25=pos x26=prev_len x27=prev_dist x28=cur_len/cursor
// A bound verificada a entrada (len+len/8+16) garante que o
// escritor nunca transborda: pior caso 9 bits/byte literal.

// PUTBITS codigo_w, nbits_w: mete nbits LSB primeiro (w12,w13)
.macro ZIP_PUTBITS code, nbits
    lsl     w12, \code, w24
    orr     w23, w23, w12
    add     w24, w24, \nbits
.Lpb_\@:
    cmp     w24, #8
    b.lt    .Lpb_done_\@
    strb    w23, [x22], #1
    lsr     w23, w23, #8
    sub     w24, w24, #8
    b       .Lpb_\@
.Lpb_done_\@:
.endm

// PUTCODE codigo_w, nbits_w: codigo Huffman (inverte bits)
.macro ZIP_PUTCODE code, nbits
    rbit    w9, \code
    mov     w10, #32
    sub     w10, w10, \nbits
    lsr     w9, w9, w10
    mov     w11, \nbits
    ZIP_PUTBITS w9, w11
.endm

// EMIT_LIT: simbolo em w16 (0..287, Huffman fixo). Usa w9..w15.
.macro ZIP_EMIT_LIT
    cmp     w16, #144
    b.ge    .Lel_144_\@
    add     w14, w16, #0x30
    mov     w15, #8
    b       .Lel_go_\@
.Lel_144_\@:
    cmp     w16, #256
    b.ge    .Lel_256_\@
    sub     w14, w16, #144
    add     w14, w14, #0x190
    mov     w15, #9
    b       .Lel_go_\@
.Lel_256_\@:
    cmp     w16, #280
    b.ge    .Lel_280_\@
    sub     w14, w16, #256
    mov     w15, #7
    b       .Lel_go_\@
.Lel_280_\@:
    sub     w14, w16, #280
    add     w14, w14, #0xC0
    mov     w15, #8
.Lel_go_\@:
    ZIP_PUTCODE w14, w15
.endm

// EMIT_MATCH: comprimento w16 (3..258), distancia w17
// (1..32768). Usa w9..w15, x14 e 32 B de pilha.
.macro ZIP_EMIT_MATCH
    adrp    x14, zip_len_base
    add     x14, x14, :lo12:zip_len_base
    mov     w15, #28
.Lem_len_\@:
    ldrh    w13, [x14, x15, lsl #1]
    cmp     w13, w16
    b.le    .Lem_len_ok_\@
    sub     w15, w15, #1
    b       .Lem_len_\@
.Lem_len_ok_\@:
    sub     sp, sp, #32
    str     w15, [sp]
    sub     w13, w16, w13
    str     w13, [sp, #4]
    str     w17, [sp, #8]
    add     w16, w15, #257
    ZIP_EMIT_LIT
    ldr     w15, [sp]
    adrp    x14, zip_len_extra
    add     x14, x14, :lo12:zip_len_extra
    ldrb    w11, [x14, x15]
    cbz     w11, .Lem_dist_\@
    ldr     w9, [sp, #4]
    ZIP_PUTBITS w9, w11
.Lem_dist_\@:
    ldr     w17, [sp, #8]
    adrp    x14, zip_dist_base
    add     x14, x14, :lo12:zip_dist_base
    mov     w15, #29
.Lem_dloop_\@:
    ldrh    w13, [x14, x15, lsl #1]
    cmp     w13, w17
    b.le    .Lem_dok_\@
    sub     w15, w15, #1
    b       .Lem_dloop_\@
.Lem_dok_\@:
    str     w15, [sp, #16]
    sub     w13, w17, w13
    str     w13, [sp, #20]
    mov     w14, w15
    mov     w15, #5
    ZIP_PUTCODE w14, w15
    ldr     w15, [sp, #16]
    adrp    x14, zip_dist_extra
    add     x14, x14, :lo12:zip_dist_extra
    ldrb    w11, [x14, x15]
    cbz     w11, .Lem_done_\@
    ldr     w9, [sp, #20]
    ZIP_PUTBITS w9, w11
.Lem_done_\@:
    add     sp, sp, #32
.endm

// zip_deflate_bound: x0=len -> x0=len+len/8+16
zip_deflate_bound:
    lsr     x9, x0, #3
    add     x0, x0, x9
    add     x0, x0, #16
    ret

// zip_def_insert: x0=pos (insere se pos+3<=len). Preserva
// x0 e x19..x28; usa zip_def_len/zip_def_src globais.
zip_def_insert:
    adrp    x9, zip_def_len
    add     x9, x9, :lo12:zip_def_len
    ldr     x10, [x9]
    add     x11, x0, #3
    cmp     x11, x10
    b.hi    9f
    ldr     x11, [x9, #8]           // src
    ldrb    w12, [x11, x0]
    add     x13, x0, #1
    ldrb    w13, [x11, x13]
    add     x14, x0, #2
    ldrb    w14, [x11, x14]
    lsl     w12, w12, #10
    lsl     w13, w13, #5
    eor     w12, w12, w13
    eor     w12, w12, w14
    and     w12, w12, #0x7FFF
    adrp    x11, zip_def_head
    add     x11, x11, :lo12:zip_def_head
    ldr     w13, [x11, x12, lsl #2]
    str     w0, [x11, x12, lsl #2]
    adrp    x11, zip_def_prev
    add     x11, x11, :lo12:zip_def_prev
    and     x14, x0, #0x7FFF
    str     w13, [x11, x14, lsl #2]
9:  ret

// zip_def_search: x0=pos -> w0=melhor comprimento (0 ou
// 3..258), w1=distancia. Cadeia max. 64. Preserva x19..x28.
zip_def_search:
    mov     x16, x0                 // pos
    adrp    x9, zip_def_len
    add     x9, x9, :lo12:zip_def_len
    ldr     x10, [x9]               // len
    ldr     x11, [x9, #8]           // src
    mov     w0, #0
    mov     w1, #0
    add     x12, x16, #3
    cmp     x12, x10
    b.hi    9f
    sub     x12, x10, x16           // max_len
    cmp     x12, #258
    b.le    1f
    mov     x12, #258
1:  ldrb    w13, [x11, x16]
    add     x14, x16, #1
    ldrb    w14, [x11, x14]
    add     x15, x16, #2
    ldrb    w15, [x11, x15]
    lsl     w13, w13, #10
    lsl     w14, w14, #5
    eor     w13, w13, w14
    eor     w13, w13, w15
    and     w13, w13, #0x7FFF
    adrp    x14, zip_def_head
    add     x14, x14, :lo12:zip_def_head
    ldrsw   x13, [x14, x13, lsl #2] // cand
    adrp    x14, zip_def_prev
    add     x14, x14, :lo12:zip_def_prev
    mov     w15, #64                // orcamento de cadeia
2:  cmp     x13, #0
    b.lt    9f
    sub     x17, x16, x13           // distancia
    cmp     x17, #32768
    b.hi    9f                      // fora da janela; resto pior
    cbz     x17, 8f
    mov     x17, #0                 // k
4:  cmp     x17, x12
    b.ge    5f
    add     x9, x13, x17
    ldrb    w9, [x11, x9]
    add     x10, x16, x17
    ldrb    w10, [x11, x10]
    cmp     w9, w10
    b.ne    5f
    add     x17, x17, #1
    b       4b
5:  cmp     x17, #3
    b.lt    8f
    cmp     w17, w0
    b.le    8f
    mov     w0, w17
    sub     x17, x16, x13
    mov     w1, w17
    cmp     x0, x12
    b.ge    9f                      // match maximo
8:  and     x17, x13, #0x7FFF
    ldrsw   x13, [x14, x17, lsl #2]
    subs    w15, w15, #1
    b.ne    2b
9:  ret

// zip_deflate: x0=src x1=len x2=dst x3=dst_cap -> x0=out/erro
zip_deflate:
    cbz     x2, 91f
    cbz     x1, 1f
    cbz     x0, 91f
1:  lsr     x9, x1, #3
    add     x9, x9, x1
    add     x9, x9, #16             // bound
    cmp     x3, x9
    b.hs    2f
    adrp    x10, zip_needed
    add     x10, x10, :lo12:zip_needed
    str     x9, [x10]
    mov     x0, #-2
    ret
91: mov     x0, #-1
    ret
2:  stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x22, x2
    mov     w23, #0
    mov     w24, #0
    adrp    x9, zip_def_len
    add     x9, x9, :lo12:zip_def_len
    str     x20, [x9]
    str     x19, [x9, #8]
    adrp    x9, zip_def_head
    add     x9, x9, :lo12:zip_def_head
    mov     x10, #-1
    mov     x11, #0
3:  str     x10, [x9, x11]
    add     x11, x11, #8
    cmp     x11, #131072
    b.lt    3b
    mov     w9, #3                  // BFINAL=1, BTYPE=01
    mov     w11, #3
    ZIP_PUTBITS w9, w11
    mov     x25, #0                 // pos
    mov     x26, #0                 // prev_len
    mov     x27, #0                 // prev_dist
4:  cmp     x25, x20
    b.ge    7f
    mov     x0, x25
    bl      zip_def_search
    mov     x28, x0                 // cur_len
    str     w1, [sp, #88]           // cur_dist
    cmp     x26, #3
    b.lt    5f
    cmp     x28, x26
    b.hi    6f
    // emitir match prev (comeca em pos-1)
    mov     w16, w26
    mov     w17, w27
    ZIP_EMIT_MATCH
    add     x26, x25, x26
    sub     x26, x26, #1            // novo pos
    mov     x28, x25                // cursor de insercao
41: cmp     x28, x26
    b.ge    42f
    mov     x0, x28
    bl      zip_def_insert
    add     x28, x28, #1
    b       41b
42: mov     x25, x26
    mov     x26, #0
    b       4b
5:  cmp     x28, #3
    b.lt    51f
    mov     x26, x28                // prev = cur
    ldr     w27, [sp, #88]
    mov     x0, x25
    bl      zip_def_insert
    add     x25, x25, #1
    b       4b
51: ldrb    w16, [x19, x25]
    ZIP_EMIT_LIT
    mov     x0, x25
    bl      zip_def_insert
    add     x25, x25, #1
    b       4b
6:  sub     x9, x25, #1             // literal de pos-1
    ldrb    w16, [x19, x9]
    ZIP_EMIT_LIT
    mov     x26, x28
    ldr     w27, [sp, #88]
    mov     x0, x25
    bl      zip_def_insert
    add     x25, x25, #1
    b       4b
7:  cmp     x26, #3
    b.lt    71f
    mov     w16, w26
    mov     w17, w27
    ZIP_EMIT_MATCH
71: mov     w16, #256
    ZIP_EMIT_LIT
    cbz     w24, 72f
    strb    w23, [x22], #1
72: sub     x0, x22, x21
    ldp     x19, x20, [sp]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldr     x30, [sp, #80]
    add     sp, sp, #96
    ret

// ---------- contentor ZIP ----------
// zip_parse_eocd (interno): x0=buf x1=len x2=saida(40 B)
//   saida: +0 count +8 cd_off(ajustado) +16 cd_size
//          +24 delta +32 eocd_pos
//   -> w0=0 ou erro. Aceita comentario e lixo prefixado
//   (delta = bytes antes do inicio logico do arquivo).
zip_parse_eocd:
    cbz     x0, 91f
    cmp     x1, #22
    b.lo    93f
    sub     x9, x1, #22             // posicao candidata
    movz    x10, #21             // 22 + comentario maximo
    movk    x10, #1, lsl #16
    cmp     x1, x10
    b.le    1f
    sub     x10, x1, x10            // limite inferior da busca
    b       2f
1:  mov     x10, #0
2:  ldr     w11, [x0, x9]
    movz    w12, #19280
    movk    w12, #1541, lsl #16
    cmp     w11, w12
    b.ne    3f
    add     x11, x9, #20
    ldrh    w11, [x0, x11]          // comment_len
    add     x11, x11, x9
    add     x11, x11, #22
    cmp     x11, x1
    b.eq    4f                      // EOCD encontrado em x9
3:  cmp     x9, x10
    b.le    93f
    sub     x9, x9, #1
    b       2b
4:  add     x11, x0, x9             // ptr EOCD
    ldrh    w12, [x11, #4]          // disco
    cbnz    w12, 96f
    ldrh    w12, [x11, #6]          // disco do CD
    cbnz    w12, 96f
    ldrh    w12, [x11, #8]          // count neste disco
    ldrh    w13, [x11, #10]         // count total
    cmp     w12, w13
    b.ne    96f
    movz    w16, #0xFFFF
    cmp     w13, w16
    b.eq    96f                     // ZIP64
    ldr     w14, [x11, #12]         // cd_size
    ldr     w15, [x11, #16]         // cd_offset
    cmp     w14, #-1
    b.eq    96f
    cmp     w15, #-1
    b.eq    96f
    // delta = eocd_pos - cd_size - cd_offset (>=0)
    sub     x16, x9, x14
    sub     x16, x16, x15
    cmp     x16, #0
    b.lt    93f
    str     x13, [x2]
    add     x15, x15, x16
    str     x15, [x2, #8]
    str     x14, [x2, #16]
    str     x16, [x2, #24]
    str     x9, [x2, #32]
    mov     w0, #0
    ret
91: mov     w0, #-1
    ret
93: mov     w0, #-3
    ret
96: mov     w0, #-6
    ret

// zip_walk (interno): x0=buf x1=len x2=indice x3=info(64 B)
// -> w0=0 ou erro. Valida limites do diretorio central.
zip_walk:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // [sp,#56..96) = struct eocd (40 B)
    mov     x19, x0                 // buf
    mov     x20, x1                 // len
    mov     x21, x2                 // indice
    mov     x22, x3                 // info
    add     x2, sp, #56
    bl      zip_parse_eocd
    cbnz    w0, 99f
    ldr     x9, [sp, #56]           // count
    cmp     x21, x9
    b.hs    94f                     // indice fora -> -4
    ldr     x23, [sp, #64]          // cd_off ajustado
    ldr     x24, [sp, #72]
    add     x24, x24, x23           // cd_end
    mov     x10, #0                 // i
1:  add     x11, x23, #46
    cmp     x11, x24
    b.hi    93f
    add     x11, x19, x23           // ptr entrada central
    ldr     w12, [x11]
    movz    w13, #19280
    movk    w13, #513, lsl #16
    cmp     w12, w13
    b.ne    93f
    ldrh    w12, [x11, #28]         // nome_len
    ldrh    w13, [x11, #30]         // extra_len
    ldrh    w14, [x11, #32]         // comentario_len
    add     x15, x12, x13
    add     x15, x15, x14
    add     x15, x15, #46           // tamanho da entrada
    add     x16, x23, x15
    cmp     x16, x24
    b.hi    93f
    cmp     x10, x21
    b.eq    2f
    mov     x23, x16
    add     x10, x10, #1
    b       1b
2:  // preencher info a partir de x11 (entrada) / x23 (offset)
    ldr     w12, [x11, #16]         // crc
    cmn     w12, #1
    b.eq    96f
    ldr     w12, [x11, #20]         // comp_size
    cmn     w12, #1
    b.eq    96f
    ldr     w12, [x11, #24]         // uncomp_size
    cmn     w12, #1
    b.eq    96f
    ldr     w12, [x11, #42]         // local_offset
    cmn     w12, #1
    b.eq    96f
    add     x12, x11, #46
    str     x12, [x22]              // nome_ptr
    ldrh    w12, [x11, #28]
    str     x12, [x22, #8]          // nome_len
    ldrh    w12, [x11, #10]
    str     w12, [x22, #16]         // metodo
    ldrh    w12, [x11, #8]
    str     w12, [x22, #20]         // flags
    ldr     w12, [x11, #16]
    str     w12, [x22, #24]         // crc
    str     wzr, [x22, #28]
    ldr     w12, [x11, #20]
    str     x12, [x22, #32]         // comp_size
    ldr     w12, [x11, #24]
    str     x12, [x22, #40]         // uncomp_size
    ldr     w12, [x11, #42]
    ldr     x13, [sp, #80]          // delta
    add     x12, x12, x13
    str     x12, [x22, #48]         // local_offset ajustado
    ldrh    w12, [x11, #14]         // data DOS
    lsl     w12, w12, #16
    ldrh    w13, [x11, #12]         // hora DOS
    orr     w12, w12, w13
    str     w12, [x22, #56]
    str     wzr, [x22, #60]
    mov     w0, #0
    b       99f
93: mov     w0, #-3
    b       99f
94: mov     w0, #-4
    b       99f
96: mov     w0, #-6
99: ldp     x19, x20, [sp]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldr     x30, [sp, #48]
    add     sp, sp, #96
    ret

// zip_count: x0=buf x1=len -> x0=count ou erro
zip_count:
    sub     sp, sp, #48
    add     x2, sp, #8
    str     x30, [sp]
    bl      zip_parse_eocd
    ldr     x30, [sp]
    cbnz    w0, 1f
    ldr     x0, [sp, #8]
    add     sp, sp, #48
    ret
1:  sxtw    x0, w0
    add     sp, sp, #48
    ret

// zip_entry_info: x0=buf x1=len x2=indice x3=info -> w0
zip_entry_info:
    cbz     x3, 1f
    b       zip_walk
1:  mov     w0, #-1
    ret

// zip_find: x0=buf x1=len x2=nome x3=nome_len -> x0=idx/erro
zip_find:
    stp     x19, x20, [sp, #-128]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    // info em [sp,#64..128)
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2                 // nome
    mov     x22, x3                 // nome_len
    cbz     x21, 91f
    mov     x23, #0                 // i
1:  mov     x0, x19
    mov     x1, x20
    mov     x2, x23
    add     x3, sp, #64
    bl      zip_walk
    cmp     w0, #-4
    b.eq    94f                     // fim: nao encontrado
    cbnz    w0, 99f
    ldr     x9, [sp, #72]           // nome_len da entrada
    cmp     x9, x22
    b.ne    2f
    ldr     x10, [sp, #64]          // nome_ptr
    mov     x11, #0
11: cmp     x11, x22
    b.ge    3f
    ldrb    w12, [x10, x11]
    ldrb    w13, [x21, x11]
    cmp     w12, w13
    b.ne    2f
    add     x11, x11, #1
    b       11b
3:  mov     x0, x23
    b       98f
2:  add     x23, x23, #1
    b       1b
91: mov     w0, #-1
    b       99f
94: mov     x0, #-4
    b       98f
99: sxtw    x0, w0
98: ldp     x19, x20, [sp]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldr     x30, [sp, #48]
    add     sp, sp, #128
    ret

// zip_extract: x0=buf x1=len x2=indice x3=dst x4=dst_cap
// -> x0=bytes produzidos ou erro
zip_extract:
    stp     x19, x20, [sp, #-208]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    // info em [sp,#80..144), eocd em [sp,#160..200)
    mov     x19, x0                 // buf
    mov     x20, x1                 // len
    mov     x21, x3                 // dst
    mov     x22, x4                 // dst_cap
    add     x3, sp, #80
    bl      zip_walk
    cbnz    w0, 99f
    // nome seguro?
    ldr     x0, [sp, #80]
    ldr     x1, [sp, #88]
    bl      zip_name_safe
    cbz     w0, 95f
    ldr     w9, [sp, #100]          // flags
    tst     w9, #1
    b.ne    96f                     // encriptado
    ldr     w9, [sp, #96]           // metodo
    cmp     w9, #0
    b.eq    1f
    cmp     w9, #8
    b.ne    96f
1:  ldr     x23, [sp, #120]         // uncomp_size
    cmp     x22, x23
    b.hs    2f
    adrp    x9, zip_needed
    add     x9, x9, :lo12:zip_needed
    str     x23, [x9]
    mov     x0, #-2
    b       98f
2:  cbz     x23, 3f
    cbz     x21, 91f
3:  // cabecalho local
    ldr     x24, [sp, #128]         // local_offset
    add     x9, x24, #30
    cmp     x9, x20
    b.hi    93f
    add     x25, x19, x24           // ptr local
    ldr     w9, [x25]
    movz    w10, #19280
    movk    w10, #1027, lsl #16
    cmp     w9, w10
    b.ne    93f
    ldrh    w9, [x25, #8]           // metodo local
    ldr     w10, [sp, #96]
    cmp     w9, w10
    b.ne    93f
    ldrh    w26, [x25, #26]         // nome_len local
    ldr     x9, [sp, #88]
    cmp     x26, x9
    b.ne    93f
    // nome local == nome central
    ldr     x10, [sp, #80]
    add     x11, x25, #30
    mov     x12, #0
31: cmp     x12, x26
    b.ge    32f
    ldrb    w13, [x11, x12]
    ldrb    w14, [x10, x12]
    cmp     w13, w14
    b.ne    93f
    add     x12, x12, #1
    b       31b
32: ldrh    w9, [x25, #28]          // extra_len local
    add     x24, x24, #30
    add     x24, x24, x26
    add     x24, x24, x9            // data_off
    ldr     x25, [sp, #112]         // comp_size
    add     x9, x24, x25
    cmp     x9, x20
    b.hi    93f                     // dados fora do buffer
    // dados tem de terminar antes do diretorio central
    mov     x0, x19
    mov     x1, x20
    add     x2, sp, #160
    bl      zip_parse_eocd
    cbnz    w0, 99f
    ldr     x9, [sp, #168]          // cd_off (eocd+8)
    add     x10, x24, x25
    cmp     x10, x9
    b.hi    93f
    ldr     w9, [sp, #96]           // metodo
    cmp     w9, #0
    b.ne    5f
    cmp     x25, x23                // store: comp == uncomp
    b.ne    93f
    add     x10, x19, x24
    mov     x11, #0
41: cmp     x11, x23
    b.ge    6f
    ldrb    w12, [x10, x11]
    strb    w12, [x21, x11]
    add     x11, x11, #1
    b       41b
5:  add     x0, x19, x24            // inflate
    mov     x1, x25
    mov     x2, x21
    mov     x3, x22
    bl      zip_inflate
    cmp     x0, x23
    b.ne    93f                     // produzido != uncomp
6:  mov     x0, x21                 // CRC final
    mov     x1, x23
    bl      zip_crc32
    ldr     w9, [sp, #104]
    cmp     w0, w9
    b.ne    97f
    mov     x0, x23
    b       98f
91: mov     x0, #-1
    b       98f
93: mov     x0, #-3
    b       98f
95: mov     x0, #-5
    b       98f
96: mov     x0, #-6
    b       98f
97: mov     x0, #-7
    b       98f
99: sxtw    x0, w0
98: ldp     x19, x20, [sp]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldr     x30, [sp, #64]
    add     sp, sp, #208
    ret

// zip_copy (interno): x0=dst x1=src x2=len; usa x9..x12
zip_copy:
    mov     x9, #0
1:  add     x10, x9, #8
    cmp     x10, x2
    b.hi    2f
    ldr     x11, [x1, x9]
    str     x11, [x0, x9]
    mov     x9, x10
    b       1b
2:  cmp     x9, x2
    b.ge    3f
    ldrb    w11, [x1, x9]
    strb    w11, [x0, x9]
    add     x9, x9, #1
    b       2b
3:  ret

// zip_create: x0=entradas x1=count x2=dst x3=dst_cap
// -> x0=tamanho total ou erro (ver cabecalho do ficheiro)
zip_create:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    cbz     x2, 91f
    cmp     x1, #8192
    b.hi    98f
    cbz     x1, 1f
    cbz     x0, 91f
1:
    mov     x19, x0                 // entradas
    mov     x20, x1                 // count
    mov     x21, x2                 // dst
    mov     x22, x3                 // dst_cap
    // passagem 1: validar + bound do pior caso
    mov     x26, #22                // bound (inclui EOCD)
    mov     x24, #0                 // i
2:  cmp     x24, x20
    b.ge    3f
    mov     x9, #40
    mul     x25, x24, x9
    add     x25, x25, x19           // entrada
    ldr     x0, [x25]               // nome_ptr
    ldr     x1, [x25, #8]           // nome_len
    cbz     x0, 91f
    bl      zip_name_safe
    cbz     w0, 95f
    ldr     w9, [x25, #32]          // metodo
    cmp     w9, #0
    b.eq    21f
    cmp     w9, #8
    b.ne    91f
21: ldr     x10, [x25, #24]         // dados_len
    movz    x11, #65535
    movk    x11, #65535, lsl #16
    cmp     x10, x11
    b.hs    98f
    cbz     x10, 22f
    ldr     x11, [x25, #16]
    cbz     x11, 91f
22: // diretorio? nome termina em '/'
    ldr     x11, [x25]
    ldr     x12, [x25, #8]
    sub     x12, x12, #1
    ldrb    w11, [x11, x12]
    cmp     w11, #'/'
    b.ne    23f
    cbnz    x10, 91f                // diretorio com dados
    mov     w9, #0                  // metodo forcado store
23: ldr     x12, [x25, #8]
    add     x26, x26, #76           // 30 local + 46 central
    add     x26, x26, x12
    add     x26, x26, x12           // nome x2
    add     x26, x26, x10           // dados
    cmp     w9, #8
    b.ne    24f
    cbz     x10, 24f
    lsr     x11, x10, #3
    add     x26, x26, x11
    add     x26, x26, #16           // folga deflate
24: movz    x11, #0
    movk    x11, #65535, lsl #16
    cmp     x26, x11
    b.hi    98f                     // total nao cabe em ZIP32
    add     x24, x24, #1
    b       2b
3:  cmp     x22, x26
    b.hs    4f
    adrp    x9, zip_needed
    add     x9, x9, :lo12:zip_needed
    str     x26, [x9]
    mov     x0, #-2
    b       99f
    // passagem 2: cabecalhos locais + dados
4:  mov     x23, #0                 // pos
    mov     x24, #0
5:  cmp     x24, x20
    b.ge    6f
    mov     x9, #40
    mul     x25, x24, x9
    add     x25, x25, x19
    // nome em dst+pos+30
    add     x0, x21, x23
    add     x0, x0, #30
    ldr     x1, [x25]
    ldr     x2, [x25, #8]
    bl      zip_copy
    // crc dos dados -> [sp,#88]
    ldr     x0, [x25, #16]
    ldr     x1, [x25, #24]
    bl      zip_crc32
    str     w0, [sp, #88]
    // metodo real/comp -> x27/x28
    mov     x27, #0
    ldr     x28, [x25, #24]         // comp = dados_len
    ldr     w9, [x25, #32]
    cmp     w9, #8
    b.ne    52f
    cbz     x28, 52f
    ldr     x0, [x25, #16]
    mov     x1, x28
    add     x2, x21, x23
    add     x2, x2, #30
    ldr     x9, [x25, #8]
    add     x2, x2, x9
    lsr     x3, x28, #3
    add     x3, x3, x28
    add     x3, x3, #16
    bl      zip_deflate
    cmp     x0, #0
    b.le    52f
    cmp     x0, x28
    b.ge    52f                     // nao compensou: store
    mov     x27, #8
    mov     x28, x0
    b       53f
52: cbz     x28, 53f                // copiar dados crus
    add     x0, x21, x23
    add     x0, x0, #30
    ldr     x9, [x25, #8]
    add     x0, x0, x9
    ldr     x1, [x25, #16]
    mov     x2, x28
    bl      zip_copy
53: // preencher cabecalho local em dst+pos
    add     x9, x21, x23
    movz    w10, #19280
    movk    w10, #1027, lsl #16
    str     w10, [x9]
    mov     w10, #10
    cmp     x27, #8
    b.ne    54f
    mov     w10, #20
54: strh    w10, [x9, #4]           // versao necessaria
    mov     w10, #0x0800
    strh    w10, [x9, #6]           // flags: UTF-8
    strh    w27, [x9, #8]           // metodo
    strh    wzr, [x9, #10]          // hora DOS
    mov     w10, #0x0021
    strh    w10, [x9, #12]          // data DOS 1980-01-01
    ldr     w10, [sp, #88]
    str     w10, [x9, #14]          // crc
    str     w28, [x9, #18]          // comp_size
    ldr     x10, [x25, #24]
    str     w10, [x9, #22]          // uncomp_size
    ldr     x10, [x25, #8]
    strh    w10, [x9, #26]          // nome_len
    strh    wzr, [x9, #28]          // extra_len
    add     x23, x23, #30
    add     x23, x23, x10
    add     x23, x23, x28
    add     x24, x24, #1
    b       5b
    // passagem 3: diretorio central (le dos cabecalhos locais)
6:  mov     x26, x23                // cd_off
    mov     x27, #0                 // cursor local
    mov     x24, #0
7:  cmp     x24, x20
    b.ge    8f
    mov     x9, #40
    mul     x25, x24, x9
    add     x25, x25, x19
    add     x11, x21, x27           // cabecalho local
    add     x9, x21, x23             // destino central
    movz    w10, #19280
    movk    w10, #513, lsl #16
    str     w10, [x9]
    mov     w10, #0x0314            // Unix, versao 2.0
    strh    w10, [x9, #4]
    ldrh    w10, [x11, #8]          // metodo
    mov     w12, #10
    cmp     w10, #8
    b.ne    71f
    mov     w12, #20
71: strh    w12, [x9, #6]           // versao necessaria
    mov     w12, #0x0800
    strh    w12, [x9, #8]           // flags
    strh    w10, [x9, #10]          // metodo
    strh    wzr, [x9, #12]          // hora
    mov     w12, #0x0021
    strh    w12, [x9, #14]          // data
    ldr     w12, [x11, #14]
    str     w12, [x9, #16]          // crc
    ldr     w12, [x11, #18]
    str     w12, [x9, #20]          // comp
    ldr     w12, [x11, #22]
    str     w12, [x9, #24]          // uncomp
    ldr     x12, [x25, #8]
    strh    w12, [x9, #28]          // nome_len
    strh    wzr, [x9, #30]          // extra
    strh    wzr, [x9, #32]          // comentario
    strh    wzr, [x9, #34]          // disco
    strh    wzr, [x9, #36]          // atributos internos
    // atributos externos: diretorio ou arquivo regular
    ldr     x13, [x25]
    sub     x14, x12, #1
    ldrb    w13, [x13, x14]
    cmp     w13, #'/'
    b.eq    72f
    movz    w13, #0        // 0100644 << 16
    movk    w13, #33188, lsl #16
    b       73f
72: movz    w13, #16        // 0040755<<16 | dir DOS
    movk    w13, #16877, lsl #16
73: str     w13, [x9, #38]
    str     w27, [x9, #42]          // local_offset
    add     x0, x9, #46
    ldr     x1, [x25]
    mov     x2, x12
    str     x12, [sp, #88]
    ldr     w13, [x11, #18]         // comp (zip_copy usa x9..x12)
    str     w13, [sp, #96]
    bl      zip_copy
    ldr     x12, [sp, #88]
    ldr     w13, [sp, #96]
    add     x23, x23, #46
    add     x23, x23, x12
    // avancar cursor local: 30+nome+comp
    add     x27, x27, #30
    add     x27, x27, x12
    add     x27, x27, x13
    add     x24, x24, #1
    b       7b
8:  add     x9, x21, x23            // EOCD
    movz    w10, #19280
    movk    w10, #1541, lsl #16
    str     w10, [x9]
    strh    wzr, [x9, #4]
    strh    wzr, [x9, #6]
    strh    w20, [x9, #8]
    strh    w20, [x9, #10]
    sub     x10, x23, x26
    str     w10, [x9, #12]          // cd_size
    str     w26, [x9, #16]          // cd_off
    strh    wzr, [x9, #20]          // comentario
    add     x0, x23, #22
    b       99f
91: mov     x0, #-1
    b       99f
95: mov     x0, #-5
    b       99f
98: mov     x0, #-8
99: ldp     x19, x20, [sp]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldr     x30, [sp, #80]
    add     sp, sp, #112
    ret

// ---------- tabelas e buffers ----------
    .section .rodata,"a",@progbits
    .align 2
zip_len_base:
    .hword 3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43
    .hword 51,59,67,83,99,115,131,163,195,227,258
zip_dist_base:
    .hword 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257
    .hword 385,513,769,1025,1537,2049,3073,4097,6145,8193
    .hword 12289,16385,24577
zip_len_extra:
    .byte 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4
    .byte 5,5,5,5,0
zip_dist_extra:
    .byte 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10
    .byte 10,11,11,12,12,13,13
zip_cl_order:
    .byte 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15

    .section .bss,"aw",@nobits
    .align 3
    .global zip_needed, zip_deflate_bound
    .global zip_create, zip_count, zip_entry_info
    .global zip_find, zip_extract
zip_needed:     .space 8
zip_crc_ready:  .space 4
zip_bitbuf:     .space 4
zip_bitcnt:     .space 4
zip_err:        .space 4
    .align 3
zip_in_ptr:     .space 8
zip_in_end:     .space 8
zip_out_ptr:    .space 8
zip_out_start:  .space 8
zip_out_end:    .space 8
zip_def_len:    .space 8
zip_def_src:    .space 8
zip_crc_table:  .space 1024
zip_lengths:    .space 320
zip_cl_lengths: .space 19
    .align 1
zip_offs:       .space 32
zip_lit_huff:   .space 608
zip_dist_huff:  .space 608
zip_cl_huff:    .space 608
    .align 3
zip_def_head:   .space 131072
zip_def_prev:   .space 131072
// buffers de trabalho da pish (limite dito: 1 MiB cada)
zip_in_buf:     .space 1048576
zip_out_buf:    .space 1048576
zip_tmp_buf:    .space 1048576
