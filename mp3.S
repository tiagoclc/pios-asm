// ============================================================
// MP3 (MPEG-1/2/2.5 Audio Layer III) - descodificador completo
// em assembly AArch64 nosso (v0.7), ponto flutuante (FP ligado
// no arranque em boot.S). Frames, reservatorio de bits,
// Huffman (big values + count1), requantizacao, estereo MS e
// intensidade, reorder, antialias, IMDCT (longa/curta/mista),
// sintese polifasica de 32 bandas. Mono/estereo, todas as
// taxas e bitrates, VBR, ID3v2 ignorado, frames Xing/Info/
// VBRI ignorados. Tabelas padrao ISO em mp3_tables.inc
// (gerado por tools/make_mp3_tables.py; valores conferidos
// contra a referencia CC0 minimp3 - o codigo e nosso).
//
// md_mp3_decode: md_file_buf/md_file_len -> PCM16 interleaved
// em md_pcm_buf; preenche md_aud_rate/ch/bits/frames/ptr/fmt
// (=3) e md_mp3_bitrate (media kbps). -> w0=0 ok, -1 falha.
// md_mp3_decode_buf: x0=buf w1=len, igual (fase 7: amostras
// MP3 do MP4 juntas em buffer proprio, sem tocar md_file_buf).
// Trunca no teto do buffer PCM (MD_PCM_CAP frames por canal
// em estereo; o dobro em mono).
// ============================================================

.equ MD_PCM_CAP, 8388608         // frames estereo em 32 MiB

// Estrutura de granulo (96 bytes, 4 granulos)
.equ GR_PART23, 0
.equ GR_BIG, 4
.equ GR_GAIN, 8
.equ GR_SFC, 12
.equ GR_BLOCK, 16
.equ GR_MIXED, 20
.equ GR_REGION0, 24
.equ GR_REGION1, 28
.equ GR_TABLE0, 32
.equ GR_TABLE1, 36
.equ GR_TABLE2, 40
.equ GR_SUBGAIN0, 44
.equ GR_SUBGAIN1, 48
.equ GR_SUBGAIN2, 52
.equ GR_PREFLAG, 56
.equ GR_SCFSCALE, 60
.equ GR_COUNT1, 64
.equ GR_SCFI, 68
.equ GR_NLONG, 72
.equ GR_NSHORT, 76
.equ GR_SFBKIND, 80              // 0 longa 1 curta 2 mista
.equ GR_SIZE, 96

// mp3_pow2q: w0=expoente em quartos -> s0 = 2^(w0/4)
mp3_pow2q:
    asr     w1, w0, #2             // q = floor(e/4)
    and     w2, w0, #3             // r
    add     w1, w1, #127
    lsl     w1, w1, #23
    fmov    s0, w1                 // 2^q
    GP      x3, mp3_expfrac
    ldr     s1, [x3, w2, uxtw #2]
    fmul    s0, s0, s1
    ret

// mp3_getbits: w0=n (0..16) -> w0=bits; usa mp3_bs_base/pos.
// Alem do fim do buffer le zeros (buffer tem folga zerada).
mp3_getbits:
    cbz     w0, 9f
    mov     w1, w0                 // n
    mov     w0, #0                 // resultado
    GV      x2, mp3_bs_base
    GV      w3, mp3_bs_pos
1:  lsr     w4, w3, #3
    ldrb    w4, [x2, w4, uxtw]
    and     w5, w3, #7
    mov     w6, #7
    sub     w5, w6, w5
    lsr     w4, w4, w5
    and     w4, w4, #1
    lsl     w0, w0, #1
    orr     w0, w0, w4
    add     w3, w3, #1
    subs    w1, w1, #1
    b.ne    1b
    SV      mp3_bs_pos, w3
9:  ret

// mp3_parse_header: x0=ptr -> w0=0 ok/-1; preenche mp3_hdr_*
mp3_parse_header:
    ldrb    w1, [x0]
    cmp     w1, #0xFF
    b.ne    9f
    ldrb    w1, [x0, #1]
    and     w2, w1, #0xE0
    cmp     w2, #0xE0
    b.ne    9f
    lsr     w2, w1, #3
    and     w2, w2, #3             // versao
    cmp     w2, #1
    b.eq    9f
    SV      mp3_hdr_ver, w2
    lsr     w3, w1, #1
    and     w3, w3, #3             // layer
    cmp     w3, #1
    b.ne    9f
    and     w3, w1, #1
    eor     w3, w3, #1             // crc presente?
    SV      mp3_hdr_crc, w3
    ldrb    w1, [x0, #2]
    lsr     w3, w1, #4             // indice bitrate
    cbz     w3, 9f
    cmp     w3, #15
    b.eq    9f
    cmp     w2, #3
    b.eq    1f
    GP      x4, mp3_br_v2w
    b       2f
1:  GP      x4, mp3_br_v1w
2:  ldr     w3, [x4, w3, uxtw #2]
    SV      mp3_hdr_br, w3         // kbps
    lsr     w3, w1, #2
    and     w3, w3, #3             // indice taxa
    cmp     w3, #3
    b.eq    9f
    SV      mp3_hdr_sri, w3
    cmp     w2, #3
    b.eq    3f
    cmp     w2, #2
    b.eq    4f
    GP      x4, mp3_rate_25w
    b       5f
3:  GP      x4, mp3_rate_v1w
    b       5f
4:  GP      x4, mp3_rate_v2w
5:  ldr     w4, [x4, w3, uxtw #2]
    SV      mp3_hdr_rate, w4
    // flen = coef*br*1000/rate + padding
    GV      w3, mp3_hdr_br
    mov     w5, #1000
    mul     w3, w3, w5
    cmp     w2, #3
    b.eq    6f
    mov     w5, #72
    b       7f
6:  mov     w5, #144
7:  mul     w3, w3, w5
    udiv    w3, w3, w4
    lsr     w5, w1, #1
    and     w5, w5, #1
    add     w3, w3, w5
    SV      mp3_hdr_flen, w3
    ldrb    w1, [x0, #3]
    lsr     w3, w1, #6
    SV      mp3_hdr_mode, w3
    lsr     w3, w1, #4
    and     w3, w3, #3
    SV      mp3_hdr_ext, w3
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

// mp3_sr_idx: -> w0 indice nas tabelas de bandas (0..7)
// my = sri + (MPEG1?6 : MPEG2?3 : 0); idx = my - (my!=0)
mp3_sr_idx:
    GV      w0, mp3_hdr_sri
    GV      w1, mp3_hdr_ver
    cmp     w1, #3
    b.eq    1f
    cmp     w1, #2
    b.eq    2f
    b       3f
1:  add     w0, w0, #6
    b       3f
2:  add     w0, w0, #3
3:  cbz     w0, 4f
    sub     w0, w0, #1
4:  ret

// mp3_my_rate: -> w0 = my (para n_long_bands)
mp3_my_rate:
    GV      w0, mp3_hdr_sri
    GV      w1, mp3_hdr_ver
    cmp     w1, #3
    b.eq    1f
    cmp     w1, #2
    b.ne    2f
    add     w0, w0, #3
    ret
1:  add     w0, w0, #6
2:  ret

// mp3_read_side_info: x0=frame ptr -> w0=main_data_begin
// (bit reader posicionado apos side info; mp3_bs_base=frame)
mp3_read_side_info:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    SV      mp3_bs_base, x0
    mov     w0, #32
    SV      mp3_bs_pos, w0
    GV      w0, mp3_hdr_crc
    cbz     w0, 1f
    mov     w0, #16
    bl      mp3_getbits
1:  GV      w19, mp3_hdr_mode
    cmp     w19, #3
    cset    w19, eq                // mono?
    GV      w20, mp3_hdr_ver
    // gr_count = mono?1:2, MPEG1 dobra
    mov     w21, #2
    cbz     w19, 2f
    mov     w21, #1
2:  cmp     w20, #3
    b.ne    3f
    lsl     w21, w21, #1
    mov     w0, #9
    bl      mp3_getbits
    mov     w22, w0                // main_begin
    add     w0, w21, #7
    bl      mp3_getbits
    mov     w23, w0                // scfsi (com private bits)
    b       4f
3:  add     w0, w21, #8
    bl      mp3_getbits
    lsr     w22, w0, w21           // main_begin
    mov     w23, #0
4:  mov     w19, #0                // indice granulo
mp3_si_gr:
    cmp     w19, w21
    b.ge    mp3_si_done
5:  GP      x20, mp3_grs
    mov     w0, #GR_SIZE
    madd    x20, x19, x0, x20      // ptr granulo
    mov     w0, #12
    bl      mp3_getbits
    str     w0, [x20, #GR_PART23]
    mov     w0, #9
    bl      mp3_getbits
    str     w0, [x20, #GR_BIG]
    mov     w0, #8
    bl      mp3_getbits
    str     w0, [x20, #GR_GAIN]
    GV      w0, mp3_hdr_ver
    cmp     w0, #3
    b.eq    6f
    mov     w0, #9
    b       7f
6:  mov     w0, #4
7:  bl      mp3_getbits
    str     w0, [x20, #GR_SFC]
    // defaults: bloco longo
    mov     w0, #0
    str     w0, [x20, #GR_BLOCK]
    str     w0, [x20, #GR_MIXED]
    str     w0, [x20, #GR_SFBKIND]
    mov     w0, #22
    str     w0, [x20, #GR_NLONG]
    mov     w0, #0
    str     w0, [x20, #GR_NSHORT]
    mov     w0, #1
    bl      mp3_getbits             // window_switching
    cbz     w0, mp3_si_long
    mov     w0, #2
    bl      mp3_getbits
    str     w0, [x20, #GR_BLOCK]
    mov     w0, #1
    bl      mp3_getbits
    str     w0, [x20, #GR_MIXED]
    mov     w0, #7
    str     w0, [x20, #GR_REGION0]
    mov     w0, #255
    str     w0, [x20, #GR_REGION1]
    ldr     w0, [x20, #GR_BLOCK]
    cmp     w0, #2
    b.ne    mp3_si_tables10
    mov     w0, #0x0F0F
    and     w23, w23, w0
    ldr     w0, [x20, #GR_MIXED]
    cbnz    w0, 8f
    mov     w0, #8
    str     w0, [x20, #GR_REGION0]
    mov     w0, #1
    str     w0, [x20, #GR_SFBKIND]
    mov     w0, #0
    str     w0, [x20, #GR_NLONG]
    mov     w0, #39
    str     w0, [x20, #GR_NSHORT]
    b       mp3_si_tables10
8:  mov     w0, #2
    str     w0, [x20, #GR_SFBKIND]
    GV      w0, mp3_hdr_ver
    cmp     w0, #3
    b.eq    9f
    mov     w0, #6
    b       10f
9:  mov     w0, #8
10: str     w0, [x20, #GR_NLONG]
    mov     w0, #30
    str     w0, [x20, #GR_NSHORT]
mp3_si_tables10:
    mov     w0, #10
    bl      mp3_getbits
    lsl     w0, w0, #5              // tables<<5
    str     w0, [sp, #48]
    mov     w0, #3
    bl      mp3_getbits
    str     w0, [x20, #GR_SUBGAIN0]
    mov     w0, #3
    bl      mp3_getbits
    str     w0, [x20, #GR_SUBGAIN1]
    mov     w0, #3
    bl      mp3_getbits
    str     w0, [x20, #GR_SUBGAIN2]
    ldr     w0, [sp, #48]
    b       mp3_si_tables_done
mp3_si_long:
    mov     w0, #0
    str     w0, [x20, #GR_SUBGAIN0]
    str     w0, [x20, #GR_SUBGAIN1]
    str     w0, [x20, #GR_SUBGAIN2]
    mov     w0, #15
    bl      mp3_getbits
    str     w0, [sp, #48]
    mov     w0, #4
    bl      mp3_getbits
    str     w0, [x20, #GR_REGION0]
    mov     w0, #3
    bl      mp3_getbits
    str     w0, [x20, #GR_REGION1]
    ldr     w0, [sp, #48]
mp3_si_tables_done:
    lsr     w1, w0, #10
    str     w1, [x20, #GR_TABLE0]
    lsr     w1, w0, #5
    and     w1, w1, #31
    str     w1, [x20, #GR_TABLE1]
    and     w1, w0, #31
    str     w1, [x20, #GR_TABLE2]
    GV      w0, mp3_hdr_ver
    cmp     w0, #3
    b.ne    11f
    mov     w0, #1
    bl      mp3_getbits
    str     w0, [x20, #GR_PREFLAG]
    b       12f
11: ldr     w0, [x20, #GR_SFC]
    cmp     w0, #500
    cset    w0, ge
    str     w0, [x20, #GR_PREFLAG]
12: mov     w0, #1
    bl      mp3_getbits
    str     w0, [x20, #GR_SCFSCALE]
    mov     w0, #1
    bl      mp3_getbits
    str     w0, [x20, #GR_COUNT1]
    // scfsi do canal: estereo w23[7:4]=ch0 w23[3:0]=ch1;
    // mono w23[3:0]. (So usado no 2o granulo; read_scf trata.)
    GV      w0, mp3_hdr_mode
    cmp     w0, #3
    b.eq    13f
    and     w0, w19, #1            // canal
    mov     w1, #4
    sub     w1, w1, w0, lsl #2     // deslocamento 4 ou 0
    lsr     w0, w23, w1
    b       14f
13: mov     w0, w23
14: and     w0, w0, #15
    str     w0, [x20, #GR_SCFI]
    add     w19, w19, #1
    b       mp3_si_gr
mp3_si_done:
    mov     w0, w22
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mp3_sfb_ptr: w0=granulo -> x0=ptr tabela larguras
mp3_sfb_ptr:
    stp     x19, x30, [sp, #-16]!
    GP      x19, mp3_grs
    mov     w1, #GR_SIZE
    madd    x19, x0, x1, x19
    bl      mp3_sr_idx
    ldr     w1, [x19, #GR_SFBKIND]
    cmp     w1, #1
    b.eq    1f
    cmp     w1, #2
    b.eq    2f
    GP      x1, mp3_scf_long
    mov     w2, #23
    b       3f
1:  GP      x1, mp3_scf_short
    mov     w2, #40
    b       3f
2:  GP      x1, mp3_scf_mixed
    mov     w2, #40
3:  madd    x0, x0, x2, x1
    ldp     x19, x30, [sp], #16
    ret

// mp3_read_scf: w0=granulo w1=canal; le scalefactors do bit
// reader (main data) e preenche mp3_scf[] (multiplicadores).
mp3_read_scf:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                // granulo
    mov     w20, w1                // canal
    GP      x21, mp3_grs
    mov     w0, #GR_SIZE
    madd    x21, x19, x0, x21      // ptr granulo
    // particao: (!!nshort + !nlong)
    ldr     w0, [x21, #GR_NSHORT]
    cmp     w0, #0
    cset    w22, ne
    ldr     w0, [x21, #GR_NLONG]
    cbz     w0, 1f
    b       2f
1:  add     w22, w22, #1
2:  GP      x23, mp3_scf_partitions
    mov     w0, #28
    madd    x23, x22, x0, x23      // ptr particao (ajustavel MPEG2)
    ldr     w24, [x21, #GR_SCFI]   // scfsi
    // scfsi so se aplica ao 2o granulo do canal (MPEG1);
    // no 1o granulo os scalefactors sao sempre lidos
    GV      w0, mp3_hdr_ver
    cmp     w0, #3
    b.ne    31f
    GV      w0, mp3_hdr_mode
    cmp     w0, #3
    mov     w0, #2
    mov     w1, #1
    csel    w0, w0, w1, ne         // canais
    cmp     w19, w0
    b.ge    31f
    mov     w24, #0
31: GV      w0, mp3_hdr_ver
    cmp     w0, #3
    b.ne    mp3_scf_mpeg2
    // MPEG1: tamanhos via tabela de descodificacao sfc
    GP      x0, mp3_scfc_decode
    ldr     w1, [x21, #GR_SFC]
    ldrb    w0, [x0, w1, uxtw]
    lsr     w1, w0, #2
    str     w1, [sp, #72]          // sizes[0]
    str     w1, [sp, #76]          // sizes[1]
    and     w1, w0, #3
    str     w1, [sp, #80]          // sizes[2]
    str     w1, [sp, #84]          // sizes[3]
    b       mp3_scf_read
mp3_scf_mpeg2:
    // MPEG2/2.5: decomposicao modular do sfc
    GV      w0, mp3_hdr_mode
    cmp     w0, #1
    b.ne    3f
    GV      w0, mp3_hdr_ext
    tst     w0, #1
    b.eq    3f
    cmp     w20, #1
    b.ne    3f
    mov     w25, #1                // ist_ch
    b       4f
3:  mov     w25, #0
4:  ldr     w0, [x21, #GR_SFC]
    lsr     w0, w0, w25            // sfc>>ist
    mov     w26, w0                // sfc restante
    mov     w0, #12
    mul     w22, w25, w0           // k = ist*12
mp3_scf_mod_loop:
    cmp     w26, #0
    b.lt    mp3_scf_mod_done
    mov     w1, #1                 // modprod
    mov     w2, #3                 // i
5:  GP      x0, mp3_scf_mod
    add     w3, w22, w2
    ldrb    w3, [x0, w3, uxtw]     // mod[k+i]
    udiv    w4, w26, w1
    udiv    w5, w4, w3
    msub    w4, w5, w3, w4         // (sfc/modprod)%mod
    add     x0, sp, #72
    str     w4, [x0, w2, uxtw #2]  // sizes[i]
    mul     w1, w1, w3
    subs    w2, w2, #1
    b.ge    5b
    sub     w26, w26, w1
    add     w22, w22, #4
    b       mp3_scf_mod_loop
mp3_scf_mod_done:
    add     x23, x23, w22, uxtw    // grupo de particao = k/4
    mov     w24, #-16              // scfsi = -16
mp3_scf_read:
    GP      x25, mp3_ist
    mov     w0, #48
    madd    x25, x20, x0, x25      // ist[canal]
    GP      x26, mp3_iscf
    mov     w19, #0                // pos (indice scalefactor)
    mov     w20, #0                // i particao 0..3
mp3_scf_part:
    cmp     w20, #4
    b.ge    mp3_scf_adjust
    ldrb    w22, [x23, w20, uxtw]  // cnt
    cbz     w22, mp3_scf_adjust
    tst     w24, #8
    b.eq    mp3_scf_fresh
    // reutilizar ist[pos..pos+cnt]
    mov     w0, #0
6:  cmp     w0, w22
    b.ge    7f
    add     w1, w19, w0
    ldrsb   w2, [x25, w1, uxtw]
    strb    w2, [x26, w1, uxtw]
    add     w0, w0, #1
    b       6b
7:  b       mp3_scf_next
mp3_scf_fresh:
    add     x0, sp, #72
    ldr     w21, [x0, w20, uxtw #2] // bits (x21 livre: granulo ja nao)
    cbz     w21, mp3_scf_zero
    // maxscf = scfsi<0 ? (1<<bits)-1 : -1
    cmp     w24, #0
    b.ge    8f
    mov     w0, #1
    lsl     w0, w0, w21
    sub     w0, w0, #1
    b       9f
8:  mov     w0, #-1
9:  str     w0, [sp, #88]          // maxscf
    mov     w22, w22               // cnt mantido
    str     w22, [sp, #92]
    mov     w0, #0
    str     w0, [sp, #96]          // k
mp3_scf_one:
    ldr     w0, [sp, #96]
    ldr     w1, [sp, #92]
    cmp     w0, w1
    b.ge    mp3_scf_next
    mov     w0, w21
    bl      mp3_getbits            // s
    ldr     w1, [sp, #96]
    add     w2, w19, w1
    strb    w0, [x26, w2, uxtw]    // iscf[pos+k]=s
    ldr     w3, [sp, #88]
    cmp     w0, w3
    b.ne    10f
    mov     w0, #-1
10: strb    w0, [x25, w2, uxtw]    // ist = -1 se maxscf
    add     w1, w1, #1
    str     w1, [sp, #96]
    b       mp3_scf_one
mp3_scf_zero:
    mov     w0, #0
11: cmp     w0, w22
    b.ge    mp3_scf_next
    add     w1, w19, w0
    strb    wzr, [x26, w1, uxtw]
    strb    wzr, [x25, w1, uxtw]
    add     w0, w0, #1
    b       11b
mp3_scf_next:
    add     w19, w19, w22
    lsl     w24, w24, #1           // scfsi *= 2
    add     w20, w20, #1
    b       mp3_scf_part
mp3_scf_adjust:
    // iscf[pos..] zeros (ate 43)
    mov     w0, w19
12: cmp     w0, #43
    b.ge    13f
    strb    wzr, [x26, w0, uxtw]
    add     w0, w0, #1
    b       12b
13: // recuperar ptr granulo (x21 foi reutilizado)
    // granulo guardado? w19=pos; precisamos do indice: esta em
    // [sp,#64] nao. Usar mp3_cur_gr (definido pelo chamador).
    GV      w0, mp3_cur_gr
    GP      x21, mp3_grs
    mov     w1, #GR_SIZE
    madd    x21, x0, x1, x21
    ldr     w22, [x21, #GR_SCFSCALE]
    add     w22, w22, #1           // shift = scale+1
    ldr     w0, [x21, #GR_NSHORT]
    cbz     w0, mp3_scf_preamp
    // subblock gain: iscf[nlong+i+w] += subgain[w] << (3-shift)
    mov     w23, #3
    sub     w23, w23, w22          // sh
    ldr     w24, [x21, #GR_NLONG]
    mov     w19, #0                // i
14: ldr     w0, [x21, #GR_NSHORT]
    cmp     w19, w0
    b.ge    mp3_scf_gain
    mov     w20, #0                // w
15: cmp     w20, #3
    b.ge    16f
    add     w0, w24, w19
    add     w0, w0, w20            // indice
    cmp     w0, #43
    b.ge    16f
    add     x1, x21, #GR_SUBGAIN0
    ldr     w1, [x1, w20, uxtw #2]
    lsl     w1, w1, w23
    ldrsb   w2, [x26, w0, uxtw]
    add     w2, w2, w1
    strb    w2, [x26, w0, uxtw]
    add     w20, w20, #1
    b       15b
16: add     w19, w19, #3
    b       14b
mp3_scf_preamp:
    ldr     w0, [x21, #GR_PREFLAG]
    cbz     w0, mp3_scf_gain
    GP      x0, mp3_preamp
    mov     w19, #0
17: cmp     w19, #10
    b.ge    mp3_scf_gain
    add     w1, w19, #11
    ldrb    w2, [x0, w19, uxtw]
    ldrsb   w3, [x26, w1, uxtw]
    add     w3, w3, w2
    strb    w3, [x26, w1, uxtw]
    add     w19, w19, #1
    b       17b
mp3_scf_gain:
    // gain_exp = gain - 150 - (MS?2:0)  [escala int16 incluida]
    ldr     w23, [x21, #GR_GAIN]
    sub     w23, w23, #150
    GV      w0, mp3_hdr_mode
    cmp     w0, #1
    b.ne    18f
    GV      w0, mp3_hdr_ext
    tst     w0, #2
    b.eq    18f
    sub     w23, w23, #2
18: ldr     w24, [x21, #GR_NLONG]
    ldr     w0, [x21, #GR_NSHORT]
    add     w24, w24, w0           // nlong+nshort
    GP      x25, mp3_scf
    mov     w19, #0
19: cmp     w19, w24
    b.ge    20f
    ldrsb   w0, [x26, w19, uxtw]   // iscf[i]
    lsl     w0, w0, #1
    mul     w0, w0, w22            // iscf*2*shift
    sub     w0, w23, w0            // expoente
    bl      mp3_pow2q
    str     s0, [x25, w19, uxtw #2]
    add     w19, w19, #1
    b       19b
20: fmov    s0, wzr
    str     s0, [x25, w24, uxtw #2]
    add     w24, w24, #1
    str     s0, [x25, w24, uxtw #2]
    add     w24, w24, #1
    str     s0, [x25, w24, uxtw #2]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// mp3_huff_sym: w0=tabela -> w0=simbolo (arvore bit a bit)
mp3_huff_sym:
    stp     x19, x30, [sp, #-16]!
    GP      x19, mp3_huff_off
    ldrh    w19, [x19, w0, uxtw #1] // no raiz
1:  cmp     w19, #0x8000
    b.ge    2f
    mov     w0, #1
    bl      mp3_getbits
    GP      x1, mp3_huff_nodes
    add     w2, w19, w19
    add     w2, w2, w0             // 2*no+bit
    ldrh    w19, [x1, w2, uxtw #1]
    b       1b
2:  and     w0, w19, #0xFF
    ldp     x19, x30, [sp], #16
    ret

// mp3_c1_sym: w0=tabela count1 (0/1) -> w0=simbolo 0..15
mp3_c1_sym:
    stp     x19, x30, [sp, #-16]!
    GP      x19, mp3_c1_off
    ldrh    w19, [x19, w0, uxtw #1]
1:  cmp     w19, #0x8000
    b.ge    2f
    mov     w0, #1
    bl      mp3_getbits
    GP      x1, mp3_c1_nodes
    add     w2, w19, w19
    add     w2, w2, w0
    ldrh    w19, [x1, w2, uxtw #1]
    b       1b
2:  and     w0, w19, #0xFF
    ldp     x19, x30, [sp], #16
    ret

// mp3_huffman: w0=granulo w1=canal w2=limite (bits absolutos
// no main data). Preenche grbuf[canal][576] (zeros primeiro).
// Slots: 88 tab, 92 sfbcnt, 96 npairs, 100 pairs, 104 pair_i,
// 108 simbolo. s8 = multiplicador da banda.
mp3_huffman:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0                // granulo
    mov     w20, w1                // canal
    mov     w21, w2                // limite
    GP      x22, mp3_grs
    mov     w0, #GR_SIZE
    madd    x22, x19, x0, x22      // ptr granulo
    GP      x23, mp3_grbuf
    mov     w0, #2304
    madd    x23, x20, x0, x23      // dst
    mov     w0, #0
1:  cmp     w0, #576
    b.ge    2f
    str     wzr, [x23, w0, uxtw #2]
    add     w0, w0, #1
    b       1b
2:  mov     w0, w19
    bl      mp3_sfb_ptr
    mov     x24, x0                // sfbtab
    ldr     w25, [x22, #GR_BIG]    // big restante
    mov     w26, #0                // idx
    mov     w27, #0                // scfi
    mov     w28, #0                // ireg
mp3_huff_region:
    cmp     w25, #0
    b.le    mp3_huff_count1
    GV      w0, mp3_bs_pos
    cmp     w0, w21
    b.gt    mp3_huff_count1
    add     x0, x22, #GR_TABLE0
    ldr     w0, [x0, w28, uxtw #2]
    str     w0, [sp, #88]          // tab
    cmp     w28, #0
    b.eq    3f
    cmp     w28, #1
    b.eq    4f
    mov     w0, #255
    b       5f
3:  ldr     w0, [x22, #GR_REGION0]
    b       5f
4:  ldr     w0, [x22, #GR_REGION1]
5:  str     w0, [sp, #92]          // sfbcnt
    add     w28, w28, #1
mp3_huff_band:
    ldrb    w0, [x24, w27, uxtw]
    lsr     w0, w0, #1             // npairs
    str     w0, [sp, #96]
    cmp     w25, w0
    csel    w0, w25, w0, lt        // pairs = min(big, npairs)
    str     w0, [sp, #100]
    GP      x0, mp3_scf
    ldr     s8, [x0, w27, uxtw #2] // one
    add     w27, w27, #1
    str     wzr, [sp, #104]        // pair_i
mp3_huff_pair:
    ldr     w0, [sp, #104]
    ldr     w1, [sp, #100]
    cmp     w0, w1
    b.ge    mp3_huff_band_done
    GV      w0, mp3_bs_pos
    cmp     w0, w21
    b.gt    mp3_huff_band_done
    ldr     w0, [sp, #88]
    cbz     w0, 6f
    bl      mp3_huff_sym
    b       7f
6:  mov     w0, #0
7:  str     w0, [sp, #108]         // simbolo
    mov     w10, #0                // j
mp3_huff_value:
    cmp     w10, #2
    b.ge    mp3_huff_pair_next
    ldr     w11, [sp, #108]
    lsl     w12, w10, #2
    lsr     w11, w11, w12
    and     w11, w11, #15          // v (simbolo = y<<4|x)
    cmp     w11, #15
    b.ne    8f
    ldr     w0, [sp, #88]
    GP      x1, mp3_linbits
    ldrb    w0, [x1, w0, uxtw]     // linbits
    cbz     w0, 8f
    bl      mp3_getbits
    add     w11, w11, w0
8:  cbz     w11, 9f
    mov     w0, #1
    bl      mp3_getbits            // sinal
    GP      x1, mp3_pow43
    ldr     s0, [x1, w11, uxtw #2]
    fmul    s0, s0, s8
    cbz     w0, 10f
    fneg    s0, s0
10: str     s0, [x23, w26, uxtw #2]
9:  add     w26, w26, #1           // idx++
    add     w10, w10, #1
    b       mp3_huff_value
mp3_huff_pair_next:
    ldr     w0, [sp, #104]
    add     w0, w0, #1
    str     w0, [sp, #104]
    b       mp3_huff_pair
mp3_huff_band_done:
    ldr     w0, [sp, #96]
    sub     w25, w25, w0           // big -= npairs
    ldr     w0, [sp, #92]
    sub     w0, w0, #1
    str     w0, [sp, #92]          // sfbcnt--
    cmp     w25, #0
    b.le    mp3_huff_count1
    cmp     w0, #0
    b.ge    mp3_huff_band
    b       mp3_huff_region
mp3_huff_count1:
    // np_left = 1 - big
    mov     w0, #1
    sub     w0, w0, w25
    str     w0, [sp, #96]          // np_left
mp3_c1_loop:
    cmp     w26, #576
    b.ge    mp3_huff_done
    ldr     w0, [x22, #GR_COUNT1]
    bl      mp3_c1_sym
    str     w0, [sp, #108]         // quad simbolo
    GV      w0, mp3_bs_pos
    cmp     w0, w21
    b.gt    mp3_huff_done
    mov     w10, #0                // s
mp3_c1_value:
    cmp     w10, #4
    b.ge    mp3_c1_loop
    cmp     w26, #576
    b.ge    mp3_huff_done
    tst     w10, #1
    b.ne    11f
    // recarregar scalefactor a cada par
    ldr     w0, [sp, #96]
    sub     w0, w0, #1
    str     w0, [sp, #96]
    cbnz    w0, 11f
    cmp     w27, #40
    b.ge    mp3_huff_done
    ldrb    w0, [x24, w27, uxtw]
    cbz     w0, mp3_huff_done
    lsr     w0, w0, #1
    str     w0, [sp, #96]          // np_left = sfb[scfi]/2
    GP      x0, mp3_scf
    ldr     s8, [x0, w27, uxtw #2]
    add     w27, w27, #1
11: ldr     w11, [sp, #108]
    mov     w12, #3
    sub     w12, w12, w10
    lsr     w11, w11, w12
    and     w11, w11, #1           // quad[s]
    cbz     w11, 12f
    mov     w0, #1
    bl      mp3_getbits            // sinal
    fmov    s0, s8
    cbz     w0, 13f
    fneg    s0, s0
13: str     s0, [x23, w26, uxtw #2]
12: add     w26, w26, #1
    add     w10, w10, #1
    b       mp3_c1_value
mp3_huff_done:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// mp3_ms_stereo: L+=R, R=L-R (576 valores)
mp3_ms_stereo:
    GP      x0, mp3_grbuf
    add     x1, x0, #2304
    mov     w2, #0
1:  cmp     w2, #576
    b.ge    2f
    ldr     s0, [x0, w2, uxtw #2]
    ldr     s1, [x1, w2, uxtw #2]
    fadd    s2, s0, s1
    fsub    s3, s0, s1
    str     s2, [x0, w2, uxtw #2]
    str     s3, [x1, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  ret

// mp3_stereo: w0=granulo (ch0). Intensidade e/ou MS conforme
// mode_ext; sem joint stereo nao faz nada.
mp3_stereo:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                // granulo ch0
    GV      w0, mp3_hdr_mode
    cmp     w0, #1
    b.ne    mp3_st_done
    GV      w20, mp3_hdr_ext
    tst     w20, #1
    b.eq    mp3_st_ms_only
    // ---- intensidade ----
    mov     w0, w19
    bl      mp3_sfb_ptr
    mov     x21, x0                // sfbtab
    GP      x22, mp3_grs
    mov     w0, #GR_SIZE
    madd    x22, x19, x0, x22      // ptr granulo
    ldr     w23, [x22, #GR_NLONG]
    ldr     w0, [x22, #GR_NSHORT]
    add     w23, w23, w0           // n bandas
    // max_band[3] em [sp,72..80], inicial -1
    mov     w0, #-1
    str     w0, [sp, #72]
    str     w0, [sp, #76]
    str     w0, [sp, #80]
    GP      x24, mp3_grbuf
    add     x24, x24, #2304        // grbuf R
    mov     w25, #0                // pos
    mov     w26, #0                // i banda
mp3_st_maxband:
    cmp     w26, w23
    b.ge    mp3_st_istop
    ldrb    w0, [x21, w26, uxtw]   // largura
    mov     w1, #0
    mov     w2, #0                 // algum nao-zero?
1:  cmp     w1, w0
    b.ge    2f
    add     w3, w25, w1
    ldr     w3, [x24, w3, uxtw #2]
    cbz     w3, 3f
    mov     w2, #1
3:  add     w1, w1, #1
    b       1b
2:  cbz     w2, 4f
    mov     w0, #3
    udiv    w1, w26, w0
    msub    w1, w1, w0, w26        // i%3
    add     x0, sp, #72
    str     w26, [x0, w1, uxtw #2]
4:  ldrb    w0, [x21, w26, uxtw]
    add     w25, w25, w0
    add     w26, w26, #1
    b       mp3_st_maxband
mp3_st_istop:
    ldr     w0, [x22, #GR_NLONG]
    cbz     w0, 5f
    // max_band = [max]*3
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    cmp     w0, w1
    csel    w0, w0, w1, ge
    ldr     w1, [sp, #80]
    cmp     w0, w1
    csel    w0, w0, w1, ge
    str     w0, [sp, #72]
    str     w0, [sp, #76]
    str     w0, [sp, #80]
5:  // ist_pos topo: max_blocks = nshort?3:1
    ldr     w0, [x22, #GR_NSHORT]
    cmp     w0, #0
    mov     w1, #3
    mov     w2, #1
    csel    w25, w1, w2, ne        // max_blocks
    GP      x24, mp3_ist
    add     x24, x24, #48          // ist[1]
    mov     w26, #0                // i
mp3_st_istop_loop:
    cmp     w26, w25
    b.ge    mp3_st_bands
    sub     w0, w23, w25
    add     w0, w0, w26            // itop = n-max_blocks+i
    sub     w1, w0, w25            // prev
    mov     w2, #3
    udiv    w3, w26, w2
    msub    w3, w3, w2, w26        // i%3 (i<3, =i)
    add     x2, sp, #72
    ldr     w2, [x2, w3, uxtw #2]  // max_band[i]
    cmp     w2, w1
    b.lt    6f
    GV      w2, mp3_hdr_ver
    cmp     w2, #3
    mov     w2, #3
    mov     w3, #0
    csel    w2, w2, w3, eq
    strb    w2, [x24, w0, uxtw]
    b       7f
6:  ldrsb   w2, [x24, w1, uxtw]
    strb    w2, [x24, w0, uxtw]
7:  add     w26, w26, #1
    b       mp3_st_istop_loop
mp3_st_bands:
    mov     w25, #0                // pos
    mov     w26, #0                // i
mp3_st_band:
    cmp     w26, w23
    b.ge    mp3_st_done
    ldrsb   w0, [x24, w26, uxtw]   // ipos = ist[i]
    str     w0, [sp, #84]
    mov     w1, #3
    udiv    w2, w26, w1
    msub    w2, w2, w1, w26        // i%3
    add     x1, sp, #72
    ldr     w1, [x1, w2, uxtw #2]  // max_band[i%3]
    cmp     w26, w1
    b.le    mp3_st_band_ms
    GV      w1, mp3_hdr_ver
    cmp     w1, #3
    b.eq    8f
    mov     w1, #64
    b       9f
8:  mov     w1, #7
9:  cmp     w0, w1
    b.ge    mp3_st_band_ms
    // intensidade nesta banda: kl,kr em s8,s9; escala s10
    fmov    s10, #1.0
    tst     w20, #2
    b.eq    10f
    GP      x0, mp3_sqrt2
    ldr     s10, [x0]
10: GV      w0, mp3_hdr_ver
    cmp     w0, #3
    b.ne    mp3_st_pan_mpeg2
    ldr     w0, [sp, #84]
    GP      x0, mp3_pan
    lsl     w0, w0, #1
    ldr     s8, [x0, w0, uxtw #2]
    add     w0, w0, #1
    ldr     s9, [x0, w0, uxtw #2]
    b       mp3_st_apply
mp3_st_pan_mpeg2:
    // sh = grs[granulo+1].sfc & 1
    add     x0, x22, #GR_SIZE
    ldr     w0, [x0, #GR_SFC]
    and     w0, w0, #1             // sh
    ldr     w1, [sp, #84]          // ipos
    add     w2, w1, #1
    lsr     w2, w2, #1
    lsl     w2, w2, w0
    neg     w0, w2                 // expoente em quartos
    bl      mp3_pow2q              // s0 = kr (ou kl)
    fmov    s8, #1.0
    fmov    s9, s0
    tst     w1, #1
    b.eq    mp3_st_apply
    fmov    s8, s0
    fmov    s9, #1.0
mp3_st_apply:
    fmul    s8, s8, s10
    fmul    s9, s9, s10
    GP      x0, mp3_grbuf          // L
    add     x1, x0, #2304          // R
    ldrb    w2, [x21, w26, uxtw]   // largura
    mov     w3, #0
11: cmp     w3, w2
    b.ge    mp3_st_band_next
    add     w4, w25, w3
    ldr     s0, [x0, w4, uxtw #2]
    fmul    s1, s0, s9
    str     s1, [x1, w4, uxtw #2]
    fmul    s0, s0, s8
    str     s0, [x0, w4, uxtw #2]
    add     w3, w3, #1
    b       11b
mp3_st_band_ms:
    tst     w20, #2
    b.eq    mp3_st_band_next
    GP      x0, mp3_grbuf
    add     x1, x0, #2304
    ldrb    w2, [x21, w26, uxtw]
    mov     w3, #0
12: cmp     w3, w2
    b.ge    mp3_st_band_next
    add     w4, w25, w3
    ldr     s0, [x0, w4, uxtw #2]
    ldr     s1, [x1, w4, uxtw #2]
    fadd    s2, s0, s1
    fsub    s3, s0, s1
    str     s2, [x0, w4, uxtw #2]
    str     s3, [x1, w4, uxtw #2]
    add     w3, w3, #1
    b       12b
mp3_st_band_next:
    ldrb    w0, [x21, w26, uxtw]
    add     w25, w25, w0
    add     w26, w26, #1
    b       mp3_st_band
mp3_st_ms_only:
    tst     w20, #2
    b.eq    mp3_st_done
    bl      mp3_ms_stereo
mp3_st_done:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// mp3_reorder: w0=canal w1=n_long_bands x2=sfbtab+nlong
mp3_reorder:
    GP      x3, mp3_grbuf
    mov     w4, #2304
    madd    x3, x0, x4, x3
    mov     w4, #72                // 18*4
    madd    x3, x1, x4, x3         // src
    GP      x4, mp3_scratch        // dst
    mov     x5, x4                 // dst cursor
    mov     x6, x3                 // src cursor
1:  ldrb    w7, [x2]               // len
    cbz     w7, 3f
    mov     w8, #0                 // i
2:  cmp     w8, w7
    b.ge    4f
    add     w9, w8, w7
    add     w10, w9, w7
    ldr     s0, [x6, w8, uxtw #2]
    str     s0, [x5], #4
    ldr     s0, [x6, w9, uxtw #2]
    str     s0, [x5], #4
    ldr     s0, [x6, w10, uxtw #2]
    str     s0, [x5], #4
    add     w8, w8, #1
    b       2b
4:  mov     w8, #3
    mul     w8, w8, w7
    add     x6, x6, w8, uxtw #2
    add     x2, x2, #3
    b       1b
3:  // copiar de volta
    sub     x5, x5, x4             // bytes
    mov     x6, #0
5:  cmp     x6, x5
    b.ge    6f
    ldr     w7, [x4, x6]
    str     w7, [x3, x6]
    add     x6, x6, #4
    b       5b
6:  ret

// mp3_antialias: w0=canal w1=nbandas
mp3_antialias:
    cmp     w1, #0
    b.le    9f
    GP      x2, mp3_grbuf
    mov     w3, #2304
    madd    x2, x0, x3, x2         // base
    GP      x3, mp3_aa_cs
    GP      x4, mp3_aa_ca
    mov     w5, #0                 // banda
1:  cmp     w5, w1
    b.ge    9f
    mov     w6, #72
    madd    x7, x5, x6, x2         // base banda
    mov     w8, #0                 // i
2:  cmp     w8, #8
    b.ge    3f
    add     w9, w8, #18
    ldr     s0, [x7, w9, uxtw #2]  // u
    mov     w9, #17
    sub     w9, w9, w8
    ldr     s1, [x7, w9, uxtw #2]  // d
    ldr     s2, [x3, w8, uxtw #2]  // cs
    ldr     s3, [x4, w8, uxtw #2]  // ca
    fmul    s4, s0, s2
    fmul    s5, s1, s3
    fsub    s4, s4, s5
    add     w9, w8, #18
    str     s4, [x7, w9, uxtw #2]
    fmul    s4, s0, s3
    fmul    s5, s1, s2
    fadd    s4, s4, s5
    mov     w9, #17
    sub     w9, w9, w8
    str     s4, [x7, w9, uxtw #2]
    add     w8, w8, #1
    b       2b
3:  add     w5, w5, #1
    b       1b
9:  ret

// mp3_imdct: w0=canal w1=granulo w2=n_long_bands
// grbuf[canal] -> dominio temporal (com overlap e inversao
// de frequencia nas subbandas impares).
mp3_imdct:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                // canal
    mov     w20, w2                // n_long_bands
    GP      x21, mp3_grs
    mov     w0, #GR_SIZE
    madd    x21, x1, x0, x21       // ptr granulo
    GP      x22, mp3_grbuf
    mov     w0, #2304
    madd    x22, x19, x0, x22      // grbuf canal
    GP      x23, mp3_overlap
    mov     w0, #2304
    madd    x23, x19, x0, x23      // overlap canal
    mov     w24, #0                // sb
mp3_imdct_sb:
    cmp     w24, #32
    b.ge    mp3_imdct_sign
    mov     w0, #72
    madd    x25, x24, x0, x22      // x = grbuf+sb*18
    // copiar x[18] para mp3_tmp18
    GP      x26, mp3_tmp18
    mov     w0, #0
1:  cmp     w0, #18
    b.ge    2f
    ldr     w1, [x25, w0, uxtw #2]
    str     w1, [x26, w0, uxtw #2]
    add     w0, w0, #1
    b       1b
2:  // z[36] = 0 em mp3_tmp36
    GP      x0, mp3_tmp36
    mov     w1, #0
3:  cmp     w1, #36
    b.ge    4f
    str     wzr, [x0, w1, uxtw #2]
    add     w1, w1, #1
    b       3b
4:  ldr     w0, [x21, #GR_BLOCK]
    cmp     w0, #2
    b.ne    mp3_imdct_long
    cmp     w24, w20
    b.lt    mp3_imdct_long
    // ---- IMDCT curta: 3 janelas de 12 ----
    mov     w25, #0                // w (janela)
mp3_imdct_short_w:
    cmp     w25, #3
    b.ge    mp3_imdct_overlap
    mov     w26, #0                // i 0..11
mp3_imdct_short_i:
    cmp     w26, #12
    b.ge    mp3_imdct_short_next
    fmov    s8, wzr                // soma
    mov     w0, #0                 // k 0..5
5:  cmp     w0, #6
    b.ge    6f
    mov     w1, #3
    mul     w1, w1, w0
    add     w1, w1, w25            // 3k+w
    GP      x2, mp3_tmp18
    ldr     s0, [x2, w1, uxtw #2]
    GP      x2, mp3_imdct12_cos
    mov     w1, #6
    madd    w1, w26, w1, w0        // i*6+k
    ldr     s1, [x2, w1, uxtw #2]
    fmul    s0, s0, s1
    fadd    s8, s8, s0
    add     w0, w0, #1
    b       5b
6:  GP      x2, mp3_imdct12_win
    ldr     s0, [x2, w26, uxtw #2]
    fmul    s8, s8, s0
    GP      x2, mp3_tmp36
    mov     w0, #6
    mul     w0, w0, w25
    add     w0, w0, w26
    add     w0, w0, #6             // 6+6w+i
    ldr     s0, [x2, w0, uxtw #2]
    fadd    s0, s0, s8
    str     s0, [x2, w0, uxtw #2]
    add     w26, w26, #1
    b       mp3_imdct_short_i
mp3_imdct_short_next:
    add     w25, w25, #1
    b       mp3_imdct_short_w
mp3_imdct_long:
    // tipo de janela: sb<n_long_bands -> 0; senao block
    // (block 2 aqui so em sb<n_long_bands; block 1/3 proprios)
    cmp     w24, w20
    b.lt    7f
    ldr     w25, [x21, #GR_BLOCK]
    cmp     w25, #3
    b.ne    8f
    mov     w25, #2                // indice janela stop
    b       8f
7:  mov     w25, #0
8:  mov     w26, #0                // i 0..35
mp3_imdct_long_i:
    cmp     w26, #36
    b.ge    mp3_imdct_overlap
    fmov    s8, wzr
    mov     w0, #0                 // k 0..17
9:  cmp     w0, #18
    b.ge    10f
    GP      x2, mp3_tmp18
    ldr     s0, [x2, w0, uxtw #2]
    GP      x2, mp3_imdct36_cos
    mov     w1, #18
    madd    w1, w26, w1, w0        // i*18+k
    ldr     s1, [x2, w1, uxtw #2]
    fmul    s0, s0, s1
    fadd    s8, s8, s0
    add     w0, w0, #1
    b       9b
10: GP      x2, mp3_imdct_win
    mov     w0, #36
    madd    w0, w25, w0, w26
    ldr     s0, [x2, w0, uxtw #2]
    fmul    s8, s8, s0
    GP      x2, mp3_tmp36
    str     s8, [x2, w26, uxtw #2]
    add     w26, w26, #1
    b       mp3_imdct_long_i
mp3_imdct_overlap:
    mov     w0, #72
    madd    x25, x24, x0, x22      // grbuf+sb*18
    madd    x26, x24, x0, x23      // overlap+sb*18
    GP      x1, mp3_tmp36
    mov     w0, #0
11: cmp     w0, #18
    b.ge    12f
    ldr     s0, [x1, w0, uxtw #2]  // z[i]
    ldr     s1, [x26, w0, uxtw #2] // overlap[i]
    fadd    s0, s0, s1
    str     s0, [x25, w0, uxtw #2]
    add     w2, w0, #18
    ldr     s0, [x1, w2, uxtw #2]  // z[18+i]
    str     s0, [x26, w0, uxtw #2]
    add     w0, w0, #1
    b       11b
12: add     w24, w24, #1
    b       mp3_imdct_sb
mp3_imdct_sign:
    mov     w24, #1                // sb impar
13: cmp     w24, #32
    b.ge    15f
    mov     w0, #72
    madd    x25, x24, x0, x22
    mov     w0, #1
14: cmp     w0, #18
    b.ge    16f
    ldr     s0, [x25, w0, uxtw #2]
    fneg    s0, s0
    str     s0, [x25, w0, uxtw #2]
    add     w0, w0, #2
    b       14b
16: add     w24, w24, #2
    b       13b
15: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// mp3_synth_step: w0=canal w1=t (0..17) x2=dst float[32]
// Uma passo da sintese polifasica: S[k]=grbuf[k*18+t].
mp3_synth_step:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0                // canal
    mov     w20, w1                // t
    mov     x21, x2                // dst
    GP      x22, mp3_synth_v
    mov     w0, #4096
    madd    x22, x19, x0, x22      // V[canal]
    // V = [0]*64 + V[:960]: mover para tras
    mov     w0, #959
1:  cmp     w0, #0
    b.lt    2f
    ldr     w1, [x22, w0, uxtw #2]
    add     w2, w0, #64
    str     w1, [x22, w2, uxtw #2]
    sub     w0, w0, #1
    b       1b
2:  GP      x23, mp3_grbuf
    mov     w0, #2304
    madd    x23, x19, x0, x23      // grbuf canal
    mov     w24, #0                // i 0..63
mp3_synth_i:
    cmp     w24, #64
    b.ge    mp3_synth_window
    fmov    s8, wzr
    mov     w0, #0                 // k 0..31
3:  cmp     w0, #32
    b.ge    4f
    mov     w1, #18
    madd    w1, w0, w1, w20        // k*18+t
    ldr     s0, [x23, w1, uxtw #2]
    GP      x2, mp3_synth_cos
    mov     w1, #32
    madd    w1, w24, w1, w0        // i*32+k
    ldr     s1, [x2, w1, uxtw #2]
    fmul    s0, s0, s1
    fadd    s8, s8, s0
    add     w0, w0, #1
    b       3b
4:  str     s8, [x22, w24, uxtw #2]
    add     w24, w24, #1
    b       mp3_synth_i
mp3_synth_window:
    // W[m] = U[m]*D[m]; U[64i+j]=V[128i+j], U[64i+32+j]=V[128i+96+j]
    GP      x23, mp3_scratch       // W[512]
    GP      x24, mp3_synth_d
    mov     w0, #0                 // i
5:  cmp     w0, #8
    b.ge    mp3_synth_sum
    mov     w1, #0                 // j
6:  cmp     w1, #32
    b.ge    7f
    mov     w2, #128
    mul     w2, w2, w0
    add     w2, w2, w1             // 128i+j
    ldr     s0, [x22, w2, uxtw #2]
    mov     w3, #64
    mul     w3, w3, w0
    add     w3, w3, w1             // 64i+j
    ldr     s1, [x24, w3, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x23, w3, uxtw #2]
    add     w2, w2, #96            // 128i+96+j
    ldr     s0, [x22, w2, uxtw #2]
    add     w3, w3, #32             // 64i+32+j
    ldr     s1, [x24, w3, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x23, w3, uxtw #2]
    add     w1, w1, #1
    b       6b
7:  add     w0, w0, #1
    b       5b
mp3_synth_sum:
    mov     w0, #0                 // j 0..31
8:  cmp     w0, #32
    b.ge    10f
    fmov    s8, wzr
    mov     w1, #0                 // i 0..15
9:  cmp     w1, #16
    b.ge    11f
    mov     w2, #32
    madd    w2, w1, w2, w0         // j+32i
    ldr     s0, [x23, w2, uxtw #2]
    fadd    s8, s8, s0
    add     w1, w1, #1
    b       9b
11: str     s8, [x21, w0, uxtw #2]
    add     w0, w0, #1
    b       8b
10: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_mp3_decode: ver cabecalho do ficheiro.
// Registos: x19=pos x20=fim w21=frames saida w22=canais
// w23=taxa w24=soma bitrates w25=n frames audio w26=cap
md_mp3_decode:
    GP      x0, md_file_buf
    GV      w1, md_file_len
    b       md_mp3_decode_buf
md_mp3_decode_buf:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    SV      mp3_src_buf, x0
    mov     w0, w1
    add     x20, x19, w0, uxtw     // fim
    // ID3v2?
    cmp     w0, #10
    b.lt    mp3_dec_init
    ldrb    w0, [x19]
    cmp     w0, #'I'
    b.ne    mp3_dec_init
    ldrb    w0, [x19, #1]
    cmp     w0, #'D'
    b.ne    mp3_dec_init
    ldrb    w0, [x19, #2]
    cmp     w0, #'3'
    b.ne    mp3_dec_init
    ldrb    w0, [x19, #6]
    and     w0, w0, #0x7F
    lsl     w0, w0, #21
    ldrb    w1, [x19, #7]
    and     w1, w1, #0x7F
    lsl     w1, w1, #14
    orr     w0, w0, w1
    ldrb    w1, [x19, #8]
    and     w1, w1, #0x7F
    lsl     w1, w1, #7
    orr     w0, w0, w1
    ldrb    w1, [x19, #9]
    and     w1, w1, #0x7F
    orr     w0, w0, w1
    add     x19, x19, x0
    add     x19, x19, #10
    // rodape ID3v2 (flag 0x10 no byte 5)?
    GV      x0, mp3_src_buf
    ldrb    w0, [x0, #5]
    tst     w0, #0x10
    b.eq    mp3_dec_init
    add     x19, x19, #10
mp3_dec_init:
    // zerar estado: overlap, synth V, ist, reservatorio
    GP      x0, mp3_overlap
    mov     w1, #0
1:  cmp     w1, #(2304*2/4)
    b.ge    2f
    str     wzr, [x0, w1, uxtw #2]
    add     w1, w1, #1
    b       1b
2:  GP      x0, mp3_synth_v
    mov     w1, #0
3:  cmp     w1, #(4096*2/4)
    b.ge    4f
    str     wzr, [x0, w1, uxtw #2]
    add     w1, w1, #1
    b       3b
4:  GP      x0, mp3_ist
    mov     w1, #0
5:  cmp     w1, #80
    b.ge    6f
    strb    wzr, [x0, w1, uxtw]
    add     w1, w1, #1
    b       5b
6:  mov     w0, #0
    SV      mp3_res_len, w0
    mov     w21, #0                // frames de saida
    mov     w22, #0                // canais (0 = por definir)
    mov     w23, #0                // taxa
    mov     w24, #0                // soma bitrates
    mov     w25, #0                // frames audio
    mov     w26, #MD_PCM_CAP       // teto (ajusta em mono)
mp3_dec_loop:
    add     x0, x19, #4
    cmp     x0, x20
    b.gt    mp3_dec_done
    mov     x0, x19
    bl      mp3_parse_header
    cbnz    w0, mp3_dec_skip1
    GV      w0, mp3_hdr_flen
    add     x0, x19, w0, uxtw
    cmp     x0, x20
    b.gt    mp3_dec_skip1
    // Xing/Info/VBRI?
    GV      w0, mp3_hdr_ver
    GV      w1, mp3_hdr_mode
    cmp     w1, #3
    b.eq    7f
    cmp     w0, #3
    b.eq    8f
    mov     w2, #17
    b       9f
7:  cmp     w0, #3
    b.eq    10f
    mov     w2, #9
    b       9f
8:  mov     w2, #32
    b       9f
10: mov     w2, #17
9:  add     w2, w2, #4
    GV      w0, mp3_hdr_crc
    add     w2, w2, w0, lsl #1      // +2 se crc
    mov     w9, w2                 // fourcc destroi w2
    add     x0, x19, w9, uxtw
    GP      x1, mp3_str_xing
    bl      mp3_fourcc
    cbnz    w0, mp3_dec_xing
    add     x0, x19, w9, uxtw
    GP      x1, mp3_str_info
    bl      mp3_fourcc
    cbnz    w0, mp3_dec_xing
    add     x0, x19, #36
    GP      x1, mp3_str_vbri
    bl      mp3_fourcc
    cbz     w0, mp3_dec_frame
mp3_dec_xing:
    mov     w0, #0
    SV      mp3_res_len, w0
    GV      w0, mp3_hdr_flen
    add     x19, x19, w0, uxtw
    b       mp3_dec_loop
mp3_dec_skip1:
    add     x19, x19, #1
    b       mp3_dec_loop
mp3_dec_frame:
    // primeira frame define canais/taxa/teto
    cbnz    w22, 11f
    GV      w0, mp3_hdr_mode
    cmp     w0, #3
    b.eq    12f
    mov     w22, #2
    b       13f
12: mov     w22, #1
    mov     w26, #(MD_PCM_CAP*2)
13: GV      w23, mp3_hdr_rate
11: // teto de saida?
    GV      w0, mp3_hdr_ver
    cmp     w0, #3
    mov     w0, #1152
    mov     w1, #576
    csel    w27, w0, w1, eq        // amostras por frame
    add     w0, w21, w27
    cmp     w0, w26
    b.gt    mp3_dec_done
    GV      w0, mp3_hdr_br
    add     w24, w24, w0
    add     w25, w25, #1
    // side info
    mov     x0, x19
    bl      mp3_read_side_info
    mov     w28, w0                // main_begin
    GV      w0, mp3_bs_pos
    add     w0, w0, #7
    lsr     w0, w0, #3             // bytes side info+header
    str     w0, [sp, #88]          // main_off
    // montar main data: reservatorio[-main_begin:] + main
    GP      x0, mp3_main_buf
    mov     w1, #0
14: cmp     w1, #4096
    b.ge    15f
    strb    wzr, [x0, w1, uxtw]
    add     w1, w1, #1
    b       14b
15: GV      w1, mp3_res_len
    // prefixo = ultimos main_begin bytes do reservatorio;
    // se faltarem (inicio), zeros a esquerda (buffer zerado)
    cmp     w1, w28
    b.ge    16f
    mov     w2, #0                 // inicio no reservatorio
    sub     w4, w28, w1            // destino inicial
    b       17f
16: sub     w2, w1, w28
    mov     w4, #0
17: GP      x3, mp3_res_buf
    add     x3, x3, w2, uxtw
    mov     w5, #0
18: cmp     w4, w28
    b.ge    19f
    ldrb    w6, [x3, w5, uxtw]
    strb    w6, [x0, w4, uxtw]
    add     w4, w4, #1
    add     w5, w5, #1
    b       18b
19: ldr     w5, [sp, #88]          // main_off
    GV      w6, mp3_hdr_flen
    sub     w6, w6, w5             // bytes main da frame
    add     x3, x19, w5, uxtw
    mov     w7, #0
20: cmp     w7, w6
    b.ge    21f
    ldrb    w8, [x3, w7, uxtw]
    add     w9, w4, w7
    strb    w8, [x0, w9, uxtw]
    add     w7, w7, #1
    b       20b
21: add     w6, w4, w6
    str     w6, [sp, #92]          // main_total bytes
    GP      x0, mp3_main_buf
    SV      mp3_bs_base, x0
    mov     w0, #0
    SV      mp3_bs_pos, w0
    // granulos: MPEG1 = 2 por canal, senao 1
    GV      w0, mp3_hdr_ver
    cmp     w0, #3
    mov     w0, #2
    mov     w1, #1
    csel    w0, w0, w1, eq
    str     w0, [sp, #96]          // ngr
    str     wzr, [sp, #100]        // gr_i
mp3_dec_granule:
    ldr     w0, [sp, #100]
    ldr     w1, [sp, #96]
    cmp     w0, w1
    b.ge    mp3_dec_frame_done
    // Huffman por canal
    str     wzr, [sp, #104]        // ch
mp3_dec_huff_ch:
    ldr     w0, [sp, #104]
    cmp     w0, w22
    b.ge    mp3_dec_stereo
    ldr     w1, [sp, #100]
    mul     w1, w1, w22
    add     w1, w1, w0             // indice granulo
    str     w1, [sp, #108]
    SV      mp3_cur_gr, w1
    GP      x2, mp3_grs
    mov     w3, #GR_SIZE
    madd    x2, x1, x3, x2
    GV      w3, mp3_bs_pos
    ldr     w4, [x2, #GR_PART23]
    add     w3, w3, w4             // limite
    str     w3, [sp, #88]          // reutilizar slot: limite
    mov     w0, w1
    ldr     w1, [sp, #104]
    bl      mp3_read_scf
    ldr     w0, [sp, #108]
    ldr     w1, [sp, #104]
    ldr     w2, [sp, #88]
    bl      mp3_huffman
    ldr     w0, [sp, #88]
    SV      mp3_bs_pos, w0         // pos = limite
    ldr     w0, [sp, #104]
    add     w0, w0, #1
    str     w0, [sp, #104]
    b       mp3_dec_huff_ch
mp3_dec_stereo:
    cmp     w22, #2
    b.ne    mp3_dec_imdct_ch
    ldr     w0, [sp, #100]
    mul     w0, w0, w22
    bl      mp3_stereo
mp3_dec_imdct_ch:
    str     wzr, [sp, #104]
mp3_dec_imdct_one:
    ldr     w0, [sp, #104]
    cmp     w0, w22
    b.ge    mp3_dec_synth
    ldr     w1, [sp, #100]
    mul     w1, w1, w22
    add     w1, w1, w0             // granulo
    str     w1, [sp, #108]
    // n_long_bands = (mixed?2:0) << (my==2)
    GP      x2, mp3_grs
    mov     w3, #GR_SIZE
    madd    x2, x1, x3, x2
    ldr     w3, [x2, #GR_MIXED]
    cmp     w3, #0
    mov     w3, #2
    mov     w4, #0
    csel    w3, w3, w4, ne
    str     w3, [sp, #88]
    bl      mp3_my_rate
    cmp     w0, #2
    b.ne    22f
    ldr     w3, [sp, #88]
    lsl     w3, w3, #1
    str     w3, [sp, #88]
22: ldr     w0, [x2, #GR_NSHORT]
    cbz     w0, 23f
    // reorder
    ldr     w9, [x2, #GR_NLONG]
    ldr     w0, [sp, #108]
    bl      mp3_sfb_ptr
    add     x2, x0, w9, uxtw       // sfbtab+nlong
    ldr     w0, [sp, #104]
    ldr     w1, [sp, #88]
    bl      mp3_reorder
    // antialias n_long_bands-1
    ldr     w0, [sp, #104]
    ldr     w1, [sp, #88]
    sub     w1, w1, #1
    bl      mp3_antialias
    b       24f
23: ldr     w0, [sp, #104]
    mov     w1, #31
    bl      mp3_antialias
24: ldr     w0, [sp, #104]
    ldr     w1, [sp, #108]
    ldr     w2, [sp, #88]
    bl      mp3_imdct
    ldr     w0, [sp, #104]
    add     w0, w0, #1
    str     w0, [sp, #104]
    b       mp3_dec_imdct_one
mp3_dec_synth:
    // 18 passos x 32 amostras, interleaved p/ md_pcm_buf
    str     wzr, [sp, #104]        // t
mp3_dec_synth_t:
    ldr     w0, [sp, #104]
    cmp     w0, #18
    b.ge    mp3_dec_granule_next
    str     wzr, [sp, #108]        // ch
mp3_dec_synth_ch:
    ldr     w0, [sp, #108]
    cmp     w0, w22
    b.ge    mp3_dec_synth_write
    GP      x2, mp3_synth_out
    mov     w1, #128
    madd    x2, x0, x1, x2         // out[ch]
    mov     w1, w0
    ldr     w0, [sp, #104]
    // mp3_synth_step(w0=canal w1=t x2=dst): trocar
    mov     w3, w1
    mov     w1, w0
    mov     w0, w3
    bl      mp3_synth_step
    ldr     w0, [sp, #108]
    add     w0, w0, #1
    str     w0, [sp, #108]
    b       mp3_dec_synth_ch
mp3_dec_synth_write:
    GP      x0, md_pcm_buf
    mul     w1, w21, w22
    add     x0, x0, w1, uxtw #1    // destino frame atual
    mov     w1, #0                 // j
25: cmp     w1, #32
    b.ge    27f
    mov     w2, #0                 // ch
26: cmp     w2, w22
    b.ge    28f
    GP      x3, mp3_synth_out
    mov     w4, #128
    madd    x3, x2, x4, x3
    ldr     s0, [x3, w1, uxtw #2]
    // clamp + arredondar
    GP      x3, mp3_clamp_hi
    ldr     s1, [x3]
    fmin    s0, s0, s1
    GP      x3, mp3_clamp_lo
    ldr     s1, [x3]
    fmax    s0, s0, s1
    frintn  s0, s0
    fcvtzs  w3, s0
    mul     w4, w1, w22
    add     w4, w4, w2
    strh    w3, [x0, w4, uxtw #1]
    add     w2, w2, #1
    b       26b
28: add     w1, w1, #1
    b       25b
27: add     w21, w21, #32
    ldr     w0, [sp, #104]
    add     w0, w0, #1
    str     w0, [sp, #104]
    b       mp3_dec_synth_t
mp3_dec_granule_next:
    ldr     w0, [sp, #100]
    add     w0, w0, #1
    str     w0, [sp, #100]
    b       mp3_dec_granule
mp3_dec_frame_done:
    // reservatorio = ultimos 511 bytes do fluxo main data
    // (o main_data_begin da proxima frame aponta para tras
    // a partir do main dela, incluindo bytes ja consumidos)
    ldr     w1, [sp, #92]          // main_total
    cmp     w1, #0
    b.le    29f
    mov     w0, #0
    cmp     w1, #511
    b.le    30f
    sub     w0, w1, #511           // inicio da cauda
    mov     w1, #511
30: GP      x2, mp3_main_buf
    add     x2, x2, w0, uxtw
    GP      x3, mp3_res_buf
    mov     w4, #0
31: cmp     w4, w1
    b.ge    32f
    ldrb    w5, [x2, w4, uxtw]
    strb    w5, [x3, w4, uxtw]
    add     w4, w4, #1
    b       31b
32: SV      mp3_res_len, w1
    b       33f
29: mov     w0, #0
    SV      mp3_res_len, w0
33: GV      w0, mp3_hdr_flen
    add     x19, x19, w0, uxtw
    b       mp3_dec_loop
mp3_dec_done:
    cbz     w21, mp3_dec_fail
    SV      md_aud_rate, w23
    SV      md_aud_ch, w22
    mov     w0, #16
    SV      md_aud_bits, w0
    SV      md_aud_frames, w21
    GP      x0, md_pcm_buf
    SV      md_aud_ptr, x0
    mov     w0, #3
    SV      md_aud_fmt, w0
    cbz     w25, 34f
    udiv    w0, w24, w25           // bitrate medio kbps
    SV      md_mp3_bitrate, w0
34: mov     w0, #0
    b       mp3_dec_ret
mp3_dec_fail:
    mov     w0, #-1
mp3_dec_ret:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// mp3_fourcc: x0=ptr x1=str4 -> w0=1 se igual
mp3_fourcc:
    mov     w2, #0
1:  cmp     w2, #4
    b.ge    2f
    ldrb    w3, [x0, w2, uxtw]
    ldrb    w4, [x1, w2, uxtw]
    cmp     w3, w4
    b.ne    3f
    add     w2, w2, #1
    b       1b
2:  mov     w0, #1
    ret
3:  mov     w0, #0
    ret

.section .rodata,"a",@progbits
.align 2
mp3_br_v1w: .word 0,32,40,48,56,64,80,96,112,128,160,192,224,256,320,0
mp3_br_v2w: .word 0,8,16,24,32,40,48,56,64,80,96,112,128,144,160,0
mp3_rate_v1w: .word 44100,48000,32000
mp3_rate_v2w: .word 22050,24000,16000
mp3_rate_25w: .word 11025,12000,8000
mp3_scf_partitions:
    .byte 6,5,5,5,6,5,5,5,6,5,7,3,11,10,0,0,7,7,7,0,6,6,6,3,8,8,5,0
    .byte 8,9,6,12,6,9,9,9,6,9,12,6,15,18,0,0,6,15,12,0,6,12,9,6,6,18,9,0
    .byte 9,9,6,12,9,9,9,9,9,9,12,6,18,18,0,0,12,12,12,0,12,9,9,6,15,12,9,0
mp3_scfc_decode: .byte 0,1,2,3,12,5,6,7,9,10,11,13,14,15,18,19
mp3_scf_mod: .byte 5,5,4,4,5,5,4,1,4,3,1,1,5,6,6,1,4,4,4,1,4,3,1,1
mp3_preamp: .byte 1,1,1,1,2,2,3,3,3,2
mp3_str_xing: .ascii "Xing"
mp3_str_info: .ascii "Info"
mp3_str_vbri: .ascii "VBRI"
.align 2
mp3_sqrt2: .float 1.41421356
mp3_clamp_hi: .float 32767.0
mp3_clamp_lo: .float -32768.0

.include "mp3_tables.inc"

.section .bss,"aw",@nobits
.align 3
mp3_src_buf: .space 8
mp3_bs_base: .space 8
mp3_bs_pos: .space 4
mp3_hdr_ver: .space 4
mp3_hdr_crc: .space 4
mp3_hdr_br: .space 4
mp3_hdr_sri: .space 4
mp3_hdr_rate: .space 4
mp3_hdr_flen: .space 4
mp3_hdr_mode: .space 4
mp3_hdr_ext: .space 4
mp3_cur_gr: .space 4
mp3_res_len: .space 4
mp3_grs: .space GR_SIZE*4
mp3_scf: .space 43*4
mp3_iscf: .space 48
mp3_ist: .space 96
mp3_grbuf: .space 2304*2
mp3_overlap: .space 2304*2
mp3_synth_v: .space 4096*2
mp3_synth_out: .space 128*2
mp3_tmp18: .space 18*4
mp3_tmp36: .space 36*4
mp3_scratch: .space 576*4
mp3_main_buf: .space 4096
mp3_res_buf: .space 512

.section .text,"ax",@progbits
