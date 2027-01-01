// ============================================================
// AAC-LC (MPEG-2/4 Audio, perfil Low Complexity) -
// descodificador completo em assembly AArch64 nosso (v0.8),
// ponto flutuante (FP ligado no arranque em boot.S).
// ADTS e M4A/MP4 (atomos moov/mvhd/trak/edts/elst/mdia/
// mdhd/minf/stbl/stsd/mp4a/esds/stsz/stco/co64/stsc/stts),
// mono/estereo e multicanal com downmix para estereo, todas as taxas de amostragem
// (7350..96000), janelas longa/start/curta/stop seno e KBD,
// Huffman espectral e de scalefactors (com escape do livro
// 11), PNS, TNS, MS e intensidade, pulse, PCE, DSE/FIL.
// Tabelas padrao ISO em aac_tables.inc (gerado por
// tools/make_aac_tables.py; o codigo e nosso).
//
// Fora do ambito, com erro claro em md_aac_error (nada
// fingido): HE-AAC/SBR/PS (erro 3), perfis Main/SSR/LTP e
// predictor/LTP (erros 2/5), gain control SSR (erro 6),
// CCE - coupling channel element (erro 4), frame de 960
// amostras e taxas explicitas fora da tabela (erro 9).
//
// Interface publica (espelha a do MP3, mp3.S):
//
// md_aac_decode: sem argumentos; le md_file_buf/md_file_len
//   (ADTS ou M4A/MP4 detectado pelo conteudo; ID3v2 inicial
//   ignorado) e escreve PCM16 interleaved em md_pcm_buf.
//   Preenche md_aud_rate/ch/bits(=16)/frames/ptr/fmt(=4),
//   md_aac_bitrate (media, kbps), md_aac_duration_ms e
//   md_aac_error. -> w0=0 ok, -1 falha (ver md_aac_error).
//   Mono sai mono (ch=1); estereo e multicanal (downmix)
//   saem estereo (ch=2). Trunca no teto do buffer PCM
//   (8388608 frames em estereo; o dobro em mono).
//
// md_aac_reset: w0=indice da taxa (0..12), w1=configuracao
//   de canais (0=PCE, 1..7) -> w0=0 ok, -1 invalido. Zera
//   overlap, forma de janela anterior e o gerador PNS.
// md_aac_decode_raw: x0=ptr, x1=comprimento em bytes de um
//   raw_data_block (um sample M4A ou o payload de um frame
//   ADTS sem cabecalho) -> w0=1024 frames descodificados
//   ou -1 (md_aac_error diz porque). PCM16 interleaved em
//   aac_frame_buf (1024 frames; canais em md_aac_frame_ch:
//   1 mono, 2 estereo/downmix). Serve para seek: reset +
//   descodificar a partir do frame alvo (o primeiro frame
//   sai com o overlap a zero, como no inicio do ficheiro).
//
// md_aac_error: 0 ok, 1 formato nao reconhecido, 2 perfil
//   nao LC, 3 HE-AAC/SBR/PS, 4 CCE nao suportado,
//   5 predictor/LTP, 6 gain control (SSR), 7 canais/
//   configuracao invalidos, 8 dados truncados/corrompidos,
//   9 taxa ou frame length nao suportados.
//
// Simbolos externos usados: md_file_buf, md_file_len,
// md_pcm_buf, md_aud_rate, md_aud_ch, md_aud_bits,
// md_aud_frames, md_aud_ptr, md_aud_fmt (todos de media.S,
// os mesmos que mp3.S usa) e as macros GV/SV/GP de media.S.
// Deve ser incluido depois de media.S (que ja inclui
// mp3.S), como mp3.S e incluido no fim de media.S.
//
// Desenvolvido por tiagoclc
// ============================================================

.equ AAC_PCM_CAP, 8388608        // frames estereo em 32 MiB
.equ AAC_MAX_CH, 8

// Campos por canal (64 bytes por canal, aac_chinfo)
.equ CH_SEQ, 0                   // 0 longa 1 start 2 curta 3 stop
.equ CH_SHAPE, 4                 // 0 seno 1 KBD
.equ CH_PREV, 8                  // forma da janela anterior
.equ CH_MAXSFB, 12
.equ CH_NWIN, 16
.equ CH_NGRP, 20
.equ CH_GRP, 24                  // 8 bytes: janelas por grupo
.equ CH_WL, 32                   // peso downmix esquerdo (float)
.equ CH_WR, 36                   // peso downmix direito (float)
.equ CH_PULSE_N, 40
.equ CH_PULSE_START, 44
.equ CH_PULSE_OFF, 48            // 4 bytes
.equ CH_PULSE_AMP, 52            // 4 bytes
.equ CH_TNS, 56                  // tns_data presente
.equ CH_GAIN, 60                 // global_gain
.equ CH_SIZE, 64

// aac_pow2q: w0=expoente em quartos -> s0 = 2^(w0/4)
aac_pow2q:
    asr     w1, w0, #2
    and     w2, w0, #3
    add     w1, w1, #127
    lsl     w1, w1, #23
    fmov    s0, w1
    GP      x3, aac_expfrac
    ldr     s1, [x3, w2, uxtw #2]
    fmul    s0, s0, s1
    ret

// aac_getbits: w0=n (0..24) -> w0=bits; usa aac_bs_*.
// Alem do fim le zeros e marca aac_bs_err.
aac_getbits:
    cbz     w0, 9f
    mov     w1, w0                 // n
    mov     w0, #0
    GV      x2, aac_bs_base
    GV      w3, aac_bs_pos
    GV      w7, aac_bs_len
1:  cmp     w3, w7
    b.ge    2f
    lsr     w4, w3, #3
    ldrb    w4, [x2, w4, uxtw]
    and     w5, w3, #7
    mov     w6, #7
    sub     w5, w6, w5
    lsr     w4, w4, w5
    and     w4, w4, #1
    b       3f
2:  mov     w4, #1
    SV      aac_bs_err, w4
    mov     w4, #0
3:  lsl     w0, w0, #1
    orr     w0, w0, w4
    add     w3, w3, #1
    subs    w1, w1, #1
    b.ne    1b
    SV      aac_bs_pos, w3
9:  ret

// aac_huff: w0=livro (0 scalefactors, 1..11 espectrais)
// -> w0=indice ou -1 (md_aac_error=8). Arvore em aac_huff_nodes.
aac_huff:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    GP      x1, aac_huff_root
    ldr     w19, [x1, w0, uxtw #2] // no actual
    GP      x20, aac_huff_nodes
    mov     w21, #32               // teto de profundidade
1:  mov     w0, #1
    bl      aac_getbits
    lsl     w4, w19, #1
    add     w4, w4, w0
    ldrh    w19, [x20, w4, uxtw #1]
    tst     w19, #0x8000
    b.ne    2f
    subs    w21, w21, #1
    b.ne    1b
    mov     w0, #8
    SV      md_aac_error, w0
    mov     w0, #-1
    b       3f
2:  and     w0, w19, #0x7FFF
3:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// aac_pow43: w0=q>=0 -> s0=q^(4/3)
aac_pow43:
    cmp     w0, #1024
    b.ge    1f
    GP      x1, aac_pow43_tab
    ldr     s0, [x1, w0, uxtw #2]
    ret
1:  // q^(4/3) = q * cbrt(q); Newton sobre cbrt
    scvtf   s0, w0                 // q
    fmov    w1, s0
    mov     w2, #3
    udiv    w1, w1, w2
    mov     w2, #0x0000
    movk    w2, #0x2A51, lsl #16   // palpite inicial cbrt
    add     w1, w1, w2
    fmov    s1, w1                 // y ~ cbrt(q)
    mov     w3, #5
2:  fmul    s2, s1, s1
    fdiv    s2, s0, s2             // q/y^2
    fadd    s1, s1, s1
    fadd    s1, s1, s2
    GP      x4, aac_c_third
    ldr     s3, [x4]
    fmul    s1, s1, s3             // y=(2y+q/y^2)/3
    subs    w3, w3, #1
    b.ne    2b
    fmul    s0, s0, s1
    ret

// aac_ch_ptr: w0=canal -> x0=&aac_chinfo[canal]
aac_ch_ptr:
    mov     w1, w0
    GP      x0, aac_chinfo
    lsl     w1, w1, #6
    add     x0, x0, w1, uxtw
    ret

// aac_coef_ptr: w0=canal -> x0=&aac_coef[canal][0]
aac_coef_ptr:
    mov     w1, w0
    GP      x0, aac_coef
    lsl     w1, w1, #12
    add     x0, x0, w1, uxtw
    ret

// aac_swb_ptr: w0=canal -> x0=tabela de bandas, w1=num_swb
aac_swb_ptr:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      aac_ch_ptr
    ldr     w2, [x0, #CH_SEQ]
    GV      w3, aac_sf_index
    cmp     w2, #2
    b.eq    1f
    GP      x0, aac_swb_long
    mov     w4, #52
    mul     w4, w4, w3
    add     x0, x0, w4, uxtw #1
    GP      x1, aac_num_swb_long
    ldrb    w1, [x1, w3, uxtw]
    b       2f
1:  GP      x0, aac_swb_short
    lsl     w4, w3, #4
    add     x0, x0, w4, uxtw #1
    GP      x1, aac_num_swb_short
    ldrb    w1, [x1, w3, uxtw]
2:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// FFT complexa radix-2 iterativa (expoente positivo, sem
// escala) sobre aac_fft_re/aac_fft_im. w0=log2(tamanho).
// ------------------------------------------------------------
aac_fft:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, #1
    lsl     w19, w19, w0           // N
    GP      x20, aac_fft_re
    GP      x21, aac_fft_im
    // inversao de bits
    mov     w1, #0                 // i
    mov     w2, #0                 // j
1:  cmp     w1, w19
    b.ge    5f
    cmp     w1, w2
    b.ge    2f
    ldr     s0, [x20, w1, uxtw #2]
    ldr     s1, [x20, w2, uxtw #2]
    str     s1, [x20, w1, uxtw #2]
    str     s0, [x20, w2, uxtw #2]
    ldr     s0, [x21, w1, uxtw #2]
    ldr     s1, [x21, w2, uxtw #2]
    str     s1, [x21, w1, uxtw #2]
    str     s0, [x21, w2, uxtw #2]
2:  lsr     w3, w19, #1            // k=N/2
3:  cmp     w2, w3
    b.lt    4f
    sub     w2, w2, w3
    lsr     w3, w3, #1
    cbnz    w3, 3b
4:  add     w2, w2, w3
    add     w1, w1, #1
    b       1b
5:  mov     w22, #2                // comprimento do bloco
6:  cmp     w22, w19
    b.gt    12f
    lsr     w23, w22, #1           // metade
    mov     w4, #8192
    udiv    w24, w4, w22           // passo do twiddle
    mov     w5, #0                 // base do bloco
7:  cmp     w5, w19
    b.ge    11f
    mov     w6, #0                 // j
8:  cmp     w6, w23
    b.ge    10f
    mul     w7, w6, w24            // indice twiddle
    GP      x8, aac_tw8192
    lsl     w7, w7, #1
    ldr     s4, [x8, w7, uxtw #2]  // cos
    add     w7, w7, #1
    ldr     s5, [x8, w7, uxtw #2]  // sin
    add     w9, w5, w6             // a
    add     w10, w9, w23           // b
    ldr     s0, [x20, w9, uxtw #2] // ar
    ldr     s1, [x21, w9, uxtw #2] // ai
    ldr     s2, [x20, w10, uxtw #2] // br
    ldr     s3, [x21, w10, uxtw #2] // bi
    fmul    s6, s2, s4
    fmul    s7, s3, s5
    fsub    s6, s6, s7             // tr = br*cos - bi*sin
    fmul    s7, s2, s5
    fmul    s8, s3, s4
    fadd    s7, s7, s8             // ti = br*sin + bi*cos
    fadd    s8, s0, s6
    str     s8, [x20, w9, uxtw #2]
    fadd    s8, s1, s7
    str     s8, [x21, w9, uxtw #2]
    fsub    s8, s0, s6
    str     s8, [x20, w10, uxtw #2]
    fsub    s8, s1, s7
    str     s8, [x21, w10, uxtw #2]
    add     w6, w6, #1
    b       8b
10: add     w5, w5, w22
    b       7b
11: lsl     w22, w22, #1
    b       6b
12: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// IMDCT: x0=coef (N floats), w1=N (1024 ou 128), x2=saida
// (2N floats). x[m]=(1/N) soma_k X[k] cos(pi/N (m+1/2+N/2)
// (k+1/2)). Via DCT-IV/DST-IV com uma FFT de tamanho 2N:
// pre-twiddle exp(+i pi k/(2N)), FFT, post-twiddle
// exp(+i pi (2n+1)/(4N)); C=Re, S'=Im da metade alta.
// ------------------------------------------------------------
aac_imdct:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                // coef
    mov     w20, w1                // N
    mov     x21, x2                // saida
    GP      x22, aac_fft_re
    GP      x23, aac_fft_im
    GP      x24, aac_tw8192
    // zerar 2N complexos
    fmov    s0, wzr
    lsl     w1, w20, #1
    mov     w2, #0
1:  cmp     w2, w1
    b.ge    2f
    str     s0, [x22, w2, uxtw #2]
    str     s0, [x23, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  // pre-twiddle: indice = k*2048/N
    mov     w3, #2048
    udiv    w3, w3, w20            // passo
    mov     w2, #0                 // k
3:  cmp     w2, w20
    b.ge    4f
    mul     w4, w2, w3
    lsl     w4, w4, #1
    ldr     s1, [x24, w4, uxtw #2] // cos
    add     w4, w4, #1
    ldr     s2, [x24, w4, uxtw #2] // sin
    ldr     s0, [x19, w2, uxtw #2]
    fmul    s3, s0, s1
    str     s3, [x22, w2, uxtw #2]
    fmul    s3, s0, s2
    str     s3, [x23, w2, uxtw #2]
    add     w2, w2, #1
    b       3b
4:  // FFT de 2N: log2 = 11 (N=1024) ou 8 (N=128)
    cmp     w20, #1024
    mov     w0, #8
    b.ne    5f
    mov     w0, #11
5:  bl      aac_fft
    // post-twiddle: indice=(2n+1)*1024/N; escala 1/N
    mov     w3, #1024
    udiv    w3, w3, w20
    scvtf   s9, w20
    fmov    s8, #1.0
    fdiv    s8, s8, s9             // 1/N
    mov     w2, #0                 // n
6:  cmp     w2, w20
    b.ge    9f
    lsl     w4, w2, #1
    add     w4, w4, #1
    mul     w4, w4, w3
    lsl     w4, w4, #1
    ldr     s1, [x24, w4, uxtw #2] // cos
    add     w4, w4, #1
    ldr     s2, [x24, w4, uxtw #2] // sin
    // C = Re(F[n]*post)
    ldr     s3, [x22, w2, uxtw #2]
    ldr     s4, [x23, w2, uxtw #2]
    fmul    s5, s3, s1
    fmul    s6, s4, s2
    fsub    s5, s5, s6
    fmul    s5, s5, s8             // y[n]
    // S' = Im(F[n+N]*post)
    add     w5, w2, w20
    ldr     s3, [x22, w5, uxtw #2]
    ldr     s4, [x23, w5, uxtw #2]
    fmul    s6, s3, s2
    fmul    s7, s4, s1
    fadd    s6, s6, s7
    fmul    s6, s6, s8             // S'[n]/N
    fneg    s6, s6
    lsr     w6, w20, #1            // N/2
    add     w7, w6, w2
    str     s6, [x21, w7, uxtw #2] // out[N/2+n] = -S'/N
    cmp     w2, w6
    b.ge    7f
    // n<N/2: out[3N/2+n] = -y[n]
    mov     w7, #3
    mul     w7, w7, w6
    add     w7, w7, w2
    fneg    s5, s5
    str     s5, [x21, w7, uxtw #2]
    b       8f
7:  // n>=N/2: out[n-N/2] = y[n]
    sub     w7, w2, w6
    str     s5, [x21, w7, uxtw #2]
8:  add     w2, w2, #1
    b       6b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// aac_slope: w0=forma (0 seno 1 KBD), w1=curta? -> x0=ptr
aac_slope:
    cbz     w1, 1f
    cbz     w0, 2f
    GP      x0, aac_win_kbd_short
    ret
2:  GP      x0, aac_win_sine_short
    ret
1:  cbz     w0, 3f
    GP      x0, aac_win_kbd_long
    ret
3:  GP      x0, aac_win_sine_long
    ret

// ------------------------------------------------------------
// Sintese de um canal: IMDCT + janela + overlap-add,
// acumulando nos buffers de mistura aac_mix_l/aac_mix_r
// com os pesos de downmix do canal. w0=canal.
// ------------------------------------------------------------
aac_synth:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0                // canal
    bl      aac_ch_ptr
    mov     x20, x0                // info
    mov     w0, w19
    bl      aac_coef_ptr
    mov     x21, x0                // coef
    GP      x22, aac_synth_buf     // 2048 floats
    ldr     w1, [x20, #CH_SEQ]
    cmp     w1, #2
    b.eq    aac_synth_short
    // janela longa/start/stop: IMDCT 1024 -> synth_buf
    mov     x0, x21
    mov     w1, #1024
    mov     x2, x22
    bl      aac_imdct
    ldr     w23, [x20, #CH_SEQ]
    cmp     w23, #1
    b.eq    aac_win_start
    cmp     w23, #3
    b.eq    aac_win_stop
    // only long: esquerda forma anterior, direita actual
    ldr     w0, [x20, #CH_PREV]
    mov     w1, #0
    bl      aac_slope
    mov     x24, x0
    mov     w2, #0
1:  cmp     w2, #1024
    b.ge    2f
    ldr     s0, [x22, w2, uxtw #2]
    ldr     s1, [x24, w2, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x22, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  ldr     w0, [x20, #CH_SHAPE]
    mov     w1, #0
    bl      aac_slope
    mov     x24, x0
    mov     w2, #0
3:  cmp     w2, #1024
    b.ge    aac_synth_mix
    mov     w3, #1023
    sub     w3, w3, w2
    ldr     s1, [x24, w3, uxtw #2]
    add     w3, w2, #1024
    ldr     s0, [x22, w3, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x22, w3, uxtw #2]
    add     w2, w2, #1
    b       3b
aac_win_start:
    // esquerda longa (forma anterior); direita: 448 uns,
    // 128 a descer (curta, forma actual), 448 zeros
    ldr     w0, [x20, #CH_PREV]
    mov     w1, #0
    bl      aac_slope
    mov     x24, x0
    mov     w2, #0
1:  cmp     w2, #1024
    b.ge    2f
    ldr     s0, [x22, w2, uxtw #2]
    ldr     s1, [x24, w2, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x22, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  ldr     w0, [x20, #CH_SHAPE]
    mov     w1, #1
    bl      aac_slope
    mov     x24, x0
    mov     w2, #0
3:  cmp     w2, #128
    b.ge    4f
    mov     w3, #127
    sub     w3, w3, w2
    ldr     s1, [x24, w3, uxtw #2]
    add     w3, w2, #1472
    ldr     s0, [x22, w3, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x22, w3, uxtw #2]
    add     w2, w2, #1
    b       3b
4:  fmov    s0, wzr
    mov     w2, #1600
5:  cmp     w2, #2048
    b.ge    aac_synth_mix
    str     s0, [x22, w2, uxtw #2]
    add     w2, w2, #1
    b       5b
aac_win_stop:
    // esquerda: 448 zeros, 128 a subir (curta, forma
    // anterior), 448 uns; direita longa (forma actual)
    fmov    s0, wzr
    mov     w2, #0
1:  cmp     w2, #448
    b.ge    2f
    str     s0, [x22, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  ldr     w0, [x20, #CH_PREV]
    mov     w1, #1
    bl      aac_slope
    mov     x24, x0
    mov     w2, #0
3:  cmp     w2, #128
    b.ge    4f
    ldr     s1, [x24, w2, uxtw #2]
    add     w3, w2, #448
    ldr     s0, [x22, w3, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x22, w3, uxtw #2]
    add     w2, w2, #1
    b       3b
4:  ldr     w0, [x20, #CH_SHAPE]
    mov     w1, #0
    bl      aac_slope
    mov     x24, x0
    mov     w2, #0
5:  cmp     w2, #1024
    b.ge    aac_synth_mix
    mov     w3, #1023
    sub     w3, w3, w2
    ldr     s1, [x24, w3, uxtw #2]
    add     w3, w2, #1024
    ldr     s0, [x22, w3, uxtw #2]
    fmul    s0, s0, s1
    str     s0, [x22, w3, uxtw #2]
    add     w2, w2, #1
    b       5b
aac_synth_short:
    // oito janelas curtas em 448+128*w, sobrepostas
    fmov    s0, wzr
    mov     w2, #0
1:  cmp     w2, #2048
    b.ge    2f
    str     s0, [x22, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  mov     w23, #0                // w
3:  cmp     w23, #8
    b.ge    aac_synth_mix
    lsl     w1, w23, #7
    add     x0, x21, w1, uxtw #2   // coef + w*128
    mov     w1, #128
    GP      x2, aac_imdct_out
    bl      aac_imdct
    // forma esquerda: anterior na primeira, actual nas outras
    cbz     w23, 4f
    ldr     w0, [x20, #CH_SHAPE]
    b       5f
4:  ldr     w0, [x20, #CH_PREV]
5:  mov     w1, #1
    bl      aac_slope
    mov     x24, x0                // slope esquerda
    ldr     w0, [x20, #CH_SHAPE]
    mov     w1, #1
    bl      aac_slope
    mov     x25, x0                // slope direita
    GP      x26, aac_imdct_out
    mov     w2, #0                 // i 0..255
6:  cmp     w2, #256
    b.ge    9f
    cmp     w2, #128
    b.ge    7f
    ldr     s1, [x24, w2, uxtw #2]
    b       8f
7:  mov     w3, #255
    sub     w3, w3, w2
    ldr     s1, [x25, w3, uxtw #2]
8:  ldr     s0, [x26, w2, uxtw #2]
    fmul    s0, s0, s1
    lsl     w3, w23, #7
    add     w3, w3, #448
    add     w3, w3, w2
    ldr     s2, [x22, w3, uxtw #2]
    fadd    s2, s2, s0
    str     s2, [x22, w3, uxtw #2]
    add     w2, w2, #1
    b       6b
9:  add     w23, w23, #1
    b       3b
aac_synth_mix:
    // overlap-add e mistura com pesos
    GP      x23, aac_overlap
    lsl     w1, w19, #12
    add     x23, x23, w1, uxtw
    GP      x24, aac_mix_l
    GP      x25, aac_mix_r
    ldr     s8, [x20, #CH_WL]
    ldr     s9, [x20, #CH_WR]
    mov     w2, #0
1:  cmp     w2, #1024
    b.ge    2f
    ldr     s0, [x22, w2, uxtw #2]
    ldr     s1, [x23, w2, uxtw #2]
    fadd    s0, s0, s1             // amostra
    add     w3, w2, #1024
    ldr     s1, [x22, w3, uxtw #2]
    str     s1, [x23, w2, uxtw #2] // novo overlap
    ldr     s2, [x24, w2, uxtw #2]
    fmadd   s2, s0, s8, s2
    str     s2, [x24, w2, uxtw #2]
    ldr     s2, [x25, w2, uxtw #2]
    fmadd   s2, s0, s9, s2
    str     s2, [x25, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  ldr     w0, [x20, #CH_SHAPE]
    str     w0, [x20, #CH_PREV]
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// ics_info: w0=canal -> w0=0/-1
// ------------------------------------------------------------
aac_ics_info:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    mov     w0, #1
    bl      aac_getbits            // reservado
    mov     w0, #2
    bl      aac_getbits
    str     w0, [x20, #CH_SEQ]
    mov     w0, #1
    bl      aac_getbits
    str     w0, [x20, #CH_SHAPE]
    ldr     w0, [x20, #CH_SEQ]
    cmp     w0, #2
    b.eq    1f
    mov     w0, #6
    bl      aac_getbits
    str     w0, [x20, #CH_MAXSFB]
    mov     w0, #1
    str     w0, [x20, #CH_NWIN]
    str     w0, [x20, #CH_NGRP]
    strb    w0, [x20, #CH_GRP]
    mov     w0, #1
    bl      aac_getbits            // predictor_data_present
    cbz     w0, 3f
    mov     w0, #5                 // Main/LTP: fora do ambito
    SV      md_aac_error, w0
    mov     w0, #-1
    b       4f
1:  mov     w0, #4
    bl      aac_getbits
    str     w0, [x20, #CH_MAXSFB]
    mov     w0, #7
    bl      aac_getbits             // agrupamento
    mov     w1, #8
    str     w1, [x20, #CH_NWIN]
    mov     w1, #1
    str     w1, [x20, #CH_NGRP]
    strb    w1, [x20, #CH_GRP]
    mov     w2, #0                 // i
2:  cmp     w2, #7
    b.ge    3f
    mov     w3, #6
    sub     w3, w3, w2
    lsr     w4, w0, w3
    and     w4, w4, #1
    ldr     w5, [x20, #CH_NGRP]
    cbz     w4, 5f
    sub     w6, w5, #1
    add     x7, x20, #CH_GRP
    ldrb    w8, [x7, w6, uxtw]
    add     w8, w8, #1
    strb    w8, [x7, w6, uxtw]
    b       6f
5:  add     w5, w5, #1
    str     w5, [x20, #CH_NGRP]
    sub     w6, w5, #1
    add     x7, x20, #CH_GRP
    mov     w8, #1
    strb    w8, [x7, w6, uxtw]
6:  add     w2, w2, #1
    b       2b
3:  // validar max_sfb contra a tabela de bandas
    mov     w0, w19
    bl      aac_swb_ptr            // w1=num_swb
    ldr     w0, [x20, #CH_MAXSFB]
    cmp     w0, w1
    b.le    7f
    mov     w0, #8
    SV      md_aac_error, w0
    mov     w0, #-1
    b       4f
7:  mov     w0, #0
4:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// section_data (run-length): w0=canal -> w0=0/-1
// ------------------------------------------------------------
aac_section_data:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    GP      x21, aac_sect
    lsl     w1, w19, #9
    add     x21, x21, w1, uxtw // canal*512
    ldr     w22, [x20, #CH_SEQ]
    cmp     w22, #2
    mov     w23, #31               // escape longa
    mov     w24, #5                // bits comprimento
    b.ne    1f
    mov     w23, #7
    mov     w24, #3
1:  mov     w9, #0                 // g
2:  ldr     w10, [x20, #CH_NGRP]
    cmp     w9, w10
    b.ge    9f
    mov     w11, #0                // sfb
3:  ldr     w10, [x20, #CH_MAXSFB]
    cmp     w11, w10
    b.ge    8f
    mov     w0, #4
    bl      aac_getbits            // sect_cb
    cmp     w0, #12
    b.eq    10f
    mov     w12, w0                // cb
    mov     w13, #0                // comprimento
4:  mov     w0, w24
    bl      aac_getbits
    add     w13, w13, w0
    cmp     w0, w23
    b.eq    4b
    cbz     w13, 10f
5:  cbz     w13, 3b
    ldr     w10, [x20, #CH_MAXSFB]
    cmp     w11, w10
    b.ge    6f
    lsl     w14, w9, #6
    add     w14, w14, w11
    strb    w12, [x21, w14, uxtw]
    add     w11, w11, #1
6:  sub     w13, w13, #1
    b       5b
8:  add     w9, w9, #1
    b       2b
9:  mov     w0, #0
    b       11f
10: mov     w0, #8
    SV      md_aac_error, w0
    mov     w0, #-1
11: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// scale_factor_data: w0=canal -> w0=0/-1
// ------------------------------------------------------------
aac_scalefactors:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    GP      x21, aac_sect
    lsl     w1, w19, #9
    add     x21, x21, w1, uxtw
    GP      x22, aac_sf
    lsl     w1, w19, #10
    add     x22, x22, w1, uxtw // canal*1024
    ldr     w23, [x20, #CH_GAIN]   // sf corrente
    sub     w24, w23, #90          // energia PNS corrente
    mov     w25, #0                // posicao intensidade
    mov     w26, #1                // primeira banda PNS
    mov     w9, #0                 // g
1:  ldr     w10, [x20, #CH_NGRP]
    cmp     w9, w10
    b.ge    9f
    mov     w11, #0                // sfb
2:  ldr     w10, [x20, #CH_MAXSFB]
    cmp     w11, w10
    b.ge    8f
    lsl     w12, w9, #6
    add     w12, w12, w11          // indice g*64+sfb
    ldrb    w13, [x21, w12, uxtw]
    cbz     w13, 3f
    cmp     w13, #14
    b.ge    4f
    cmp     w13, #13
    b.eq    5f
    mov     w0, #0
    bl      aac_huff
    cmp     w0, #0
    b.lt    10f
    sub     w0, w0, #60
    add     w23, w23, w0
    strh    w23, [x22, w12, uxtw #1]
    b       7f
3:  strh    wzr, [x22, w12, uxtw #1]
    b       7f
4:  mov     w0, #0
    bl      aac_huff
    cmp     w0, #0
    b.lt    10f
    sub     w0, w0, #60
    add     w25, w25, w0
    strh    w25, [x22, w12, uxtw #1]
    b       7f
5:  cbz     w26, 6f
    mov     w26, #0
    mov     w0, #9
    bl      aac_getbits
    sub     w0, w0, #256
    add     w24, w24, w0
    strh    w24, [x22, w12, uxtw #1]
    b       7f
6:  mov     w0, #0
    bl      aac_huff
    cmp     w0, #0
    b.lt    10f
    sub     w0, w0, #60
    add     w24, w24, w0
    strh    w24, [x22, w12, uxtw #1]
7:  add     w11, w11, #1
    b       2b
8:  add     w9, w9, #1
    b       1b
9:  mov     w0, #0
    b       11f
10: mov     w0, #-1
11: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// pulse_data: w0=canal
aac_pulse_data:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    str     wzr, [x20, #CH_PULSE_N]
    mov     w0, #1
    bl      aac_getbits
    cbz     w0, 3f
    mov     w0, #2
    bl      aac_getbits
    add     w0, w0, #1
    str     w0, [x20, #CH_PULSE_N]
    mov     w0, #6
    bl      aac_getbits
    str     w0, [x20, #CH_PULSE_START]
    mov     w9, #0
1:  ldr     w10, [x20, #CH_PULSE_N]
    cmp     w9, w10
    b.ge    3f
    mov     w0, #5
    bl      aac_getbits
    add     x1, x20, #CH_PULSE_OFF
    strb    w0, [x1, w9, uxtw]
    mov     w0, #4
    bl      aac_getbits
    add     x1, x20, #CH_PULSE_AMP
    strb    w0, [x1, w9, uxtw]
    add     w9, w9, #1
    b       1b
3:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// tns_data: w0=canal -> w0=0/-1. Guarda coeficientes de
// reflexao (float) de aac_tns_coef.
// ------------------------------------------------------------
aac_tns_data:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x30, [sp, #64]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    str     wzr, [x20, #CH_TNS]
    mov     w0, #1
    bl      aac_getbits
    cbz     w0, 9f
    mov     w0, #1
    str     w0, [x20, #CH_TNS]
    ldr     w21, [x20, #CH_SEQ]
    cmp     w21, #2
    mov     w21, #0                // curta?
    b.ne    1f
    mov     w21, #1
1:  mov     w22, #0                // w
2:  ldr     w10, [x20, #CH_NWIN]
    cmp     w22, w10
    b.ge    9f
    cbz     w21, 3f
    mov     w0, #1
    b       4f
3:  mov     w0, #2
4:  bl      aac_getbits            // n_filt
    cmp     w0, #3
    b.gt    10f
    GP      x1, aac_tns_nfilt
    lsl     w2, w19, #3
    add     w2, w2, w22
    strb    w0, [x1, w2, uxtw]
    mov     w23, w0                // n_filt
    cbz     w23, 8f
    mov     w0, #1
    bl      aac_getbits
    mov     w24, w0                // coef_res
    mov     w25, #0                // filt
5:  cmp     w25, w23
    b.ge    8f
    cbz     w21, 6f
    mov     w0, #4
    b       7f
6:  mov     w0, #6
7:  bl      aac_getbits            // length
    mov     w26, w0
    cbz     w21, 11f
    mov     w0, #3
    b       12f
11: mov     w0, #5
12: bl      aac_getbits            // order
    cmp     w0, #12
    b.gt    10f
    // guardar meta: len,order,dir
    GP      x27, aac_tns_filt
    mov     w2, #96
    mul     w2, w2, w19
    lsl     w3, w22, #1
    add     w3, w3, w22            // w*3
    add     w3, w3, w25
    lsl     w3, w3, #2
    add     w2, w2, w3
    add     x27, x27, w2, uxtw    // x27: sobrevive ao getbits
    strb    w26, [x27]
    strb    w0, [x27, #1]
    strb    wzr, [x27, #2]
    cbz     w0, 13f
    mov     w9, w0                 // order guardada
    mov     w0, #1
    bl      aac_getbits            // direction
    strb    w0, [x27, #2]
    mov     w0, #1
    bl      aac_getbits            // coef_compress
    mov     w10, w0
    // bits = 3 + coef_res - compress
    add     w11, w24, #3
    sub     w11, w11, w10
    // base na tabela: ((coef_res*2+compress)*16)
    lsl     w12, w24, #1
    add     w12, w12, w10
    lsl     w12, w12, #4
    GP      x13, aac_tns_coef_tab
    add     x13, x13, w12, uxtw #2
    GP      x14, aac_tns_coef
    mov     w15, #1152
    mul     w15, w15, w19
    lsl     w3, w22, #1
    add     w3, w3, w22
    add     w3, w3, w25
    mov     w8, #48
    mul     w3, w3, w8
    add     w15, w15, w3
    add     x14, x14, w15, uxtw    // destino ks
    mov     w17, #0                // i
14: cmp     w17, w9
    b.ge    13f
    mov     w0, w11
    bl      aac_getbits            // valor bruto
    ldr     s0, [x13, w0, uxtw #2]
    str     s0, [x14, w17, uxtw #2]
    add     w17, w17, #1
    b       14b
13: add     w25, w25, #1
    b       5b
8:  add     w22, w22, #1
    b       2b
9:  mov     w0, #0
    b       15f
10: mov     w0, #8
    SV      md_aac_error, w0
    mov     w0, #-1
15: ldp     x27, x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// spectral_data: w0=canal -> w0=0/-1. Preenche aac_quant.
// Ordem: grupos -> bandas -> janelas do grupo -> coeficientes.
// ------------------------------------------------------------
aac_spectral:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    GP      x21, aac_quant
    lsl     w1, w19, #12
    add     x21, x21, w1, uxtw
    // zerar quant
    mov     w1, #0
1:  cmp     w1, #1024
    b.ge    2f
    str     wzr, [x21, w1, uxtw #2]
    add     w1, w1, #1
    b       1b
2:  mov     w0, w19
    bl      aac_swb_ptr
    mov     x22, x0                // swb
    GP      x23, aac_sect
    lsl     w1, w19, #9
    add     x23, x23, w1, uxtw
    mov     w24, #0                // g
    mov     w25, #0                // w0 do grupo
3:  ldr     w10, [x20, #CH_NGRP]
    cmp     w24, w10
    b.ge    20f
    mov     w26, #0                // sfb
4:  ldr     w10, [x20, #CH_MAXSFB]
    cmp     w26, w10
    b.ge    19f
    lsl     w12, w24, #6
    add     w12, w12, w26
    ldrb    w27, [x23, w12, uxtw]  // cb
    cmp     w27, #1
    b.lt    18f
    cmp     w27, #11
    b.gt    18f
    mov     w28, #0                // wi
5:  add     x1, x20, #CH_GRP
    ldrb    w10, [x1, w24, uxtw]
    cmp     w28, w10
    b.ge    18f
    // base da janela
    ldr     w10, [x20, #CH_SEQ]
    cmp     w10, #2
    mov     w9, #0
    b.ne    6f
    add     w9, w25, w28
    lsl     w9, w9, #7             // w*128
6:  ldrh    w11, [x22, w26, uxtw #1] // k=swb[sfb]
    add     w12, w26, #1
    ldrh    w12, [x22, w12, uxtw #1] // fim=swb[sfb+1]
7:  cmp     w11, w12
    b.ge    17f
    mov     w0, w27
    bl      aac_huff
    cmp     w0, #0
    b.lt    21f
    // desempacotar: dim valores modulo mod, do ultimo p/ primeiro
    GP      x1, aac_cb_dim
    ldrb    w13, [x1, w27, uxtw]   // dim
    GP      x1, aac_cb_mod
    ldrb    w14, [x1, w27, uxtw]   // mod
    GP      x15, aac_vals          // 4 words temporarias
    sub     w8, w13, #1           // i
8:  cmp     w8, #0
    b.lt    9f
    udiv    w17, w0, w14
    msub    w18, w17, w14, w0      // resto
    str     w18, [x15, w8, uxtw #2]
    mov     w0, w17
    sub     w8, w8, #1
    b       8b
9:  GP      x1, aac_cb_signed
    ldrb    w10, [x1, w27, uxtw]
    cbz     w10, 11f
    GP      x1, aac_cb_lav
    ldrb    w10, [x1, w27, uxtw]
    mov     w8, #0
10: cmp     w8, w13
    b.ge    16f
    ldr     w18, [x15, w8, uxtw #2]
    sub     w18, w18, w10
    str     w18, [x15, w8, uxtw #2]
    add     w8, w8, #1
    b       10b
11: // nao assinado: bits de sinal p/ valores nao nulos
    mov     w8, #0
12: cmp     w8, w13
    b.ge    13f
    ldr     w18, [x15, w8, uxtw #2]
    cbz     w18, 22f
    mov     w0, #1
    bl      aac_getbits
    cbz     w0, 22f
    neg     w18, w18
    str     w18, [x15, w8, uxtw #2]
22: add     w8, w8, #1
    b       12b
13: cmp     w27, #11
    b.ne    16f
    // escape do livro 11 apos os sinais
    mov     w8, #0
14: cmp     w8, w13
    b.ge    16f
    ldr     w18, [x15, w8, uxtw #2]
    cmp     w18, #16
    b.eq    15f
    cmp     w18, #-16
    b.ne    23f
15: mov     w17, #0                // n uns
24: mov     w0, #1
    bl      aac_getbits
    cbz     w0, 25f
    add     w17, w17, #1
    cmp     w17, #12
    b.gt    21f
    b       24b
25: add     w0, w17, #4
    mov     w10, w0
    bl      aac_getbits
    mov     w1, #1
    lsl     w1, w1, w10
    add     w0, w0, w1             // magnitude
    cmp     w18, #0
    b.ge    26f
    neg     w0, w0
26: str     w0, [x15, w8, uxtw #2]
23: add     w8, w8, #1
    b       14b
16: // gravar dim valores em quant[base+k+i]
    mov     w8, #0
27: cmp     w8, w13
    b.ge    28f
    add     w10, w9, w11
    add     w10, w10, w8
    cmp     w10, #1024
    b.ge    21f
    ldr     w18, [x15, w8, uxtw #2]
    str     w18, [x21, w10, uxtw #2]
    add     w8, w8, #1
    b       27b
28: add     w11, w11, w13
    b       7b
17: add     w28, w28, #1
    b       5b
18: add     w26, w26, #1
    b       4b
19: add     x1, x20, #CH_GRP
    ldrb    w10, [x1, w24, uxtw]
    add     w25, w25, w10
    add     w24, w24, #1
    b       3b
20: mov     w0, #0
    b       29f
21: mov     w0, #8
    SV      md_aac_error, w0
    mov     w0, #-1
29: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// Requantizacao + PNS: w0=canal. coef = sinal*|q|^(4/3)*
// 2^((sf-100)/4); PNS: vetor aleatorio LCG normalizado
// para energia total 2^(sf_pns/2) por banda/janela.
// ------------------------------------------------------------
aac_dequant:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    mov     w0, w19
    bl      aac_coef_ptr
    mov     x21, x0                // coef
    GP      x22, aac_quant
    lsl     w1, w19, #12
    add     x22, x22, w1, uxtw
    fmov    s0, wzr
    mov     w1, #0
1:  cmp     w1, #1024
    b.ge    2f
    str     s0, [x21, w1, uxtw #2]
    add     w1, w1, #1
    b       1b
2:  mov     w0, w19
    bl      aac_swb_ptr
    mov     x23, x0                // swb
    GP      x24, aac_sect
    lsl     w1, w19, #9
    add     x24, x24, w1, uxtw
    GP      x25, aac_sf
    lsl     w1, w19, #10
    add     x25, x25, w1, uxtw
    mov     w26, #0                // g
    mov     w27, #0                // w0 do grupo
3:  ldr     w10, [x20, #CH_NGRP]
    cmp     w26, w10
    b.ge    20f
    mov     w28, #0                // sfb
4:  ldr     w10, [x20, #CH_MAXSFB]
    cmp     w28, w10
    b.ge    19f
    lsl     w12, w26, #6
    add     w12, w12, w28
    ldrb    w9, [x24, w12, uxtw]   // cb
    cbz     w9, 18f
    cmp     w9, #14
    b.ge    18f                    // intensidade: depois
    ldrsh   w11, [x25, w12, uxtw #1] // sf
    mov     w13, #0                // wi
5:  add     x1, x20, #CH_GRP
    ldrb    w10, [x1, w26, uxtw]
    cmp     w13, w10
    b.ge    18f
    ldr     w10, [x20, #CH_SEQ]
    cmp     w10, #2
    mov     w14, #0
    b.ne    6f
    add     w14, w27, w13
    lsl     w14, w14, #7
6:  ldrh    w15, [x23, w28, uxtw #1]
    add     w15, w15, w14          // lo
    add     w8, w28, #1
    ldrh    w8, [x23, w8, uxtw #1]
    add     w8, w8, w14          // hi
    cmp     w9, #13
    b.eq    10f
    // ganho 2^((sf-100)/4)
    sub     w0, w11, #100
    bl      aac_pow2q
    fmov    s10, s0                // ganho
    mov     w17, w15
7:  cmp     w17, w8
    b.ge    17f
    ldr     w0, [x22, w17, uxtw #2] // q
    cbz     w0, 8f
    cmp     w0, #0
    b.ge    27f
    neg     w0, w0
    bl      aac_pow43
    fneg    s0, s0
    b       28f
27: bl      aac_pow43
28: fmul    s0, s0, s10
    str     s0, [x21, w17, uxtw #2]
8:  add     w17, w17, #1
    b       7b
10: // PNS: gerar vetor, medir energia, normalizar
    fmov    d11, xzr               // energia (double)
    mov     w17, w15
11: cmp     w17, w8
    b.ge    12f
    GV      w0, aac_random_state
    mov     w1, #0x660D
    movk    w1, #0x0019, lsl #16   // 1664525
    mul     w0, w0, w1
    mov     w1, #0xF35F
    movk    w1, #0x3C6E, lsl #16   // 1013904223
    add     w0, w0, w1
    SV      aac_random_state, w0
    scvtf   s0, w0                 // int32 com sinal
    str     s0, [x21, w17, uxtw #2]
    fcvt    d0, s0
    fmadd   d11, d0, d0, d11
    add     w17, w17, #1
    b       11b
12: fcmp    d11, #0.0
    b.le    17f
    // escala = 2^(sf/4) / sqrt(energia)
    mov     w0, w11
    bl      aac_pow2q
    fsqrt   d11, d11
    fcvt    s1, d11
    fdiv    s10, s0, s1
    mov     w17, w15
13: cmp     w17, w8
    b.ge    17f
    ldr     s0, [x21, w17, uxtw #2]
    fmul    s0, s0, s10
    str     s0, [x21, w17, uxtw #2]
    add     w17, w17, #1
    b       13b
17: add     w13, w13, #1
    b       5b
18: add     w28, w28, #1
    b       4b
19: add     x1, x20, #CH_GRP
    ldrb    w10, [x1, w26, uxtw]
    add     w27, w27, w10
    add     w26, w26, #1
    b       3b
20: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// TNS: w0=canal. Filtros all-pole sobre os coeficientes,
// empilhados do topo da tabela de bandas para baixo e
// cortados a min(max_sfb, tns_max_bands).
// ------------------------------------------------------------
aac_apply_tns:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      aac_ch_ptr
    mov     x20, x0
    ldr     w0, [x20, #CH_TNS]
    cbz     w0, 30f
    mov     w0, w19
    bl      aac_coef_ptr
    mov     x21, x0                // coef
    mov     w0, w19
    bl      aac_swb_ptr
    mov     x22, x0                // swb
    mov     w23, w1                // num_swb
    // mmm = min(max_sfb, tns_max_bands)
    GV      w1, aac_sf_index
    ldr     w2, [x20, #CH_SEQ]
    cmp     w2, #2
    b.eq    1f
    GP      x3, aac_tns_max_long
    b       2f
1:  GP      x3, aac_tns_max_short
2:  ldrb    w24, [x3, w1, uxtw]
    ldr     w2, [x20, #CH_MAXSFB]
    cmp     w24, w2
    b.le    3f
    mov     w24, w2                // mmm
3:  mov     w25, #0                // w
4:  ldr     w10, [x20, #CH_NWIN]
    cmp     w25, w10
    b.ge    30f
    mov     w26, w23               // bottom = num_swb
    GP      x1, aac_tns_nfilt
    lsl     w2, w19, #3
    add     w2, w2, w25
    ldrb    w27, [x1, w2, uxtw]    // n_filt
    mov     w28, #0                // filt
5:  cmp     w28, w27
    b.ge    29f
    // meta do filtro
    GP      x1, aac_tns_filt
    mov     w2, #96
    mul     w2, w2, w19
    lsl     w3, w25, #1
    add     w3, w3, w25
    add     w3, w3, w28
    lsl     w3, w3, #2
    add     w2, w2, w3
    add     x1, x1, w2, uxtw
    ldrb    w9, [x1]               // length
    ldrb    w10, [x1, #1]          // order
    ldrb    w11, [x1, #2]          // direction
    mov     w12, w26               // top = bottom
    subs    w26, w26, w9
    b.ge    6f
    mov     w26, #0                // bottom
6:  cbz     w10, 28f
    // reflexao -> LPC a[1..order] em aac_lpc (a[0] nao usado)
    GP      x13, aac_tns_coef
    mov     w2, #1152
    mul     w2, w2, w19
    lsl     w3, w25, #1
    add     w3, w3, w25
    add     w3, w3, w28
    mov     w4, #48
    mul     w3, w3, w4
    add     w2, w2, w3
    add     x13, x13, w2, uxtw     // ks
    GP      x14, aac_lpc
    fmov    s0, wzr
    mov     w2, #0
7:  cmp     w2, #13
    b.ge    8f
    str     s0, [x14, w2, uxtw #2]
    add     w2, w2, #1
    b       7b
8:  mov     w2, #0                 // m (0-based)
9:  cmp     w2, w10
    b.ge    13f
    ldr     s9, [x13, w2, uxtw #2] // k_m
    // tmp[i+1] = a[i+1] + k*a[m-i], i<m
    GP      x15, aac_lpc_tmp
    mov     w3, #0
10: cmp     w3, w2
    b.ge    11f
    add     w4, w3, #1
    ldr     s0, [x14, w4, uxtw #2]
    sub     w5, w2, w3
    ldr     s1, [x14, w5, uxtw #2]
    fmadd   s0, s9, s1, s0
    str     s0, [x15, w4, uxtw #2]
    add     w3, w3, #1
    b       10b
11: add     w4, w2, #1
    str     s9, [x14, w4, uxtw #2] // a[m+1]=k_m
    mov     w3, #0
12: cmp     w3, w2
    b.ge    27f
    add     w4, w3, #1
    ldr     s0, [x15, w4, uxtw #2]
    str     s0, [x14, w4, uxtw #2]
    add     w3, w3, #1
    b       12b
27: add     w2, w2, #1
    b       9b
13: // intervalo [swb[min(bottom,mmm)], swb[min(top,mmm)])
    cmp     w26, w24
    mov     w2, w26
    b.le    14f
    mov     w2, w24
14: ldrh    w15, [x22, w2, uxtw #1] // start
    cmp     w12, w24
    mov     w2, w12
    b.le    15f
    mov     w2, w24
15: ldrh    w8, [x22, w2, uxtw #1] // end
    ldr     w2, [x20, #CH_SEQ]
    cmp     w2, #2
    b.ne    16f
    lsl     w2, w25, #7
    add     w15, w15, w2
    add     w8, w8, w2
16: cmp     w8, w15
    b.le    28f
    // filtrar: direction 0 sobe, 1 desce
    // posicao corrente w17, passo w18 (+1/-1), total w9
    sub     w9, w8, w15           // size
    cbz     w11, 17f
    sub     w17, w8, #1
    mov     w18, #-1
    b       18f
17: mov     w17, w15
    mov     w18, #1
18: mov     w2, #0                 // m
19: cmp     w2, w9
    b.ge    28f
    ldr     s0, [x21, w17, uxtw #2]
    mov     w3, #1                 // i
20: cmp     w3, w10
    b.gt    21f
    cmp     w3, w2
    b.gt    21f
    mul     w4, w3, w18
    sub     w4, w17, w4
    ldr     s1, [x21, w4, uxtw #2]
    ldr     s2, [x14, w3, uxtw #2] // a[i]
    fmul    s1, s1, s2
    fsub    s0, s0, s1
    add     w3, w3, #1
    b       20b
21: str     s0, [x21, w17, uxtw #2]
    add     w17, w17, w18
    add     w2, w2, #1
    b       19b
28: add     w28, w28, #1
    b       5b
29: add     w25, w25, #1
    b       4b
30: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// individual_channel_stream: w0=canal, w1=common_window
// -> w0=0/-1. global_gain, [ics_info], seccoes, scalefactors,
// pulse, tns, gain_control, espectral, pulse aplicado,
// requantizacao/PNS. TNS aplicado fora (apos MS/intensidade).
// ------------------------------------------------------------
aac_ics:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w21, w1
    bl      aac_ch_ptr
    mov     x20, x0
    mov     w0, #8
    bl      aac_getbits
    str     w0, [x20, #CH_GAIN]
    cbnz    w21, 1f
    mov     w0, w19
    bl      aac_ics_info
    cbnz    w0, 9f
1:  mov     w0, w19
    bl      aac_section_data
    cbnz    w0, 9f
    mov     w0, w19
    bl      aac_scalefactors
    cbnz    w0, 9f
    mov     w0, w19
    bl      aac_pulse_data
    mov     w0, w19
    bl      aac_tns_data
    cbnz    w0, 9f
    mov     w0, #1
    bl      aac_getbits            // gain_control_data_present
    cbz     w0, 2f
    mov     w0, #6                 // SSR: fora do ambito
    SV      md_aac_error, w0
    mov     w0, #-1
    b       9f
2:  mov     w0, w19
    bl      aac_spectral
    cbnz    w0, 9f
    // aplicar pulse sobre quant
    ldr     w22, [x20, #CH_PULSE_N]
    cbz     w22, 8f
    mov     w0, w19
    bl      aac_swb_ptr            // x0=swb w1=num_swb
    ldr     w2, [x20, #CH_PULSE_START]
    cmp     w2, w1
    b.gt    3f
    ldrh    w2, [x0, w2, uxtw #1]
    b       4f
3:  mov     w2, #1024
4:  GP      x3, aac_quant
    lsl     w1, w19, #12
    add     x3, x3, w1, uxtw
    mov     w4, #0
5:  cmp     w4, w22
    b.ge    8f
    add     x5, x20, #CH_PULSE_OFF
    ldrb    w6, [x5, w4, uxtw]
    add     w2, w2, w6             // posicao
    cmp     w2, #1024
    b.ge    7f
    add     x5, x20, #CH_PULSE_AMP
    ldrb    w6, [x5, w4, uxtw]
    ldr     w7, [x3, w2, uxtw #2]
    cmp     w7, #0
    b.ge    6f
    sub     w7, w7, w6
    b       10f
6:  add     w7, w7, w6
10: str     w7, [x3, w2, uxtw #2]
7:  add     w4, w4, #1
    b       5b
8:  mov     w0, w19
    bl      aac_dequant
    mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// Pesos de downmix: atribui CH_WL/CH_WR aos canais do
// elemento que comeca em aac_nch_decoded. w0=n canais do
// elemento, w1=eh LFE. -> w0=0/-1
// Categorias: 0 centro, 1 FL, 2 FR, 3 BL, 4 BR, 5 SL,
// 6 SR, 7 centro tras, 8 LFE.
// ------------------------------------------------------------
aac_assign_weights:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                // n
    mov     w20, w1                // lfe
    mov     w21, #0                // i
1:  cmp     w21, w19
    b.ge    9f
    GV      w22, aac_nch_decoded
    add     w22, w22, w21          // posicao/canal
    cmp     w22, #AAC_MAX_CH
    b.ge    10f
    cbnz    w20, 2f
    GV      w0, aac_chan_config
    cbz     w0, 3f
    sub     w0, w0, #1
    lsl     w0, w0, #3
    add     w0, w0, w22
    GP      x1, aac_config_cat
    ldrb    w0, [x1, w0, uxtw]
    cmp     w0, #8
    b.gt    10f
    b       4f
3:  GV      w0, aac_pce_nch
    cmp     w22, w0
    b.ge    10f
    GP      x1, aac_pce_cat
    ldrb    w0, [x1, w22, uxtw]
    b       4f
2:  mov     w0, #8
4:  mov     w9, w0                 // categoria
    GV      w0, aac_chan_config
    cmp     w0, #1
    b.ne    41f
    mov     w9, #1                 // mono: peso FL (1,0)
41: mov     w0, w22
    bl      aac_ch_ptr
    GP      x1, aac_cat_weights
    lsl     w9, w9, #3             // 2 floats por categoria
    add     x1, x1, w9, uxtw
    ldr     s0, [x1]
    str     s0, [x0, #CH_WL]
    ldr     s0, [x1, #4]
    str     s0, [x0, #CH_WR]
    add     w21, w21, #1
    b       1b
9:  mov     w0, #0
    b       11f
10: mov     w0, #7
    SV      md_aac_error, w0
    mov     w0, #-1
11: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// program_config_element: guarda categorias e taxa.
// -> w0=0/-1
// ------------------------------------------------------------
aac_pce:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w0, #4
    bl      aac_getbits            // tag
    mov     w0, #2
    bl      aac_getbits            // object type (perfil)
    cmp     w0, #1
    b.eq    1f
    mov     w0, #2
    SV      md_aac_error, w0
    mov     w0, #-1
    b       20f
1:  mov     w0, #4
    bl      aac_getbits            // sf_index
    cmp     w0, #12
    b.gt    19f
    SV      aac_sf_index, w0
    GP      x1, aac_rate_tab
    ldr     w0, [x1, w0, uxtw #2]
    SV      aac_rate, w0
    mov     w0, #4
    bl      aac_getbits
    mov     w19, w0                // num_front
    mov     w0, #4
    bl      aac_getbits
    mov     w20, w0                // num_side
    mov     w0, #4
    bl      aac_getbits
    mov     w21, w0                // num_back
    mov     w0, #2
    bl      aac_getbits
    mov     w22, w0                // num_lfe
    mov     w0, #3
    bl      aac_getbits
    mov     w23, w0                // num_assoc
    mov     w0, #4
    bl      aac_getbits
    mov     w24, w0                // num_cc
    mov     w0, #1
    bl      aac_getbits
    cbz     w0, 2f
    mov     w0, #4
    bl      aac_getbits
2:  mov     w0, #1
    bl      aac_getbits
    cbz     w0, 3f
    mov     w0, #4
    bl      aac_getbits
3:  mov     w0, #1
    bl      aac_getbits
    cbz     w0, 4f
    mov     w0, #3
    bl      aac_getbits
4:  mov     w9, #0                 // canais guardados
    // front: is_cpe(1)+tag(4); par=FL/FR, single=centro
    mov     w10, #0
5:  cmp     w10, w19
    b.ge    6f
    mov     w0, #5
    bl      aac_getbits
    lsr     w0, w0, #4             // is_cpe
    GP      x1, aac_pce_cat
    cbz     w0, 51f
    mov     w2, #1
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
    mov     w2, #2
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
    b       52f
51: strb    wzr, [x1, w9, uxtw]
    add     w9, w9, #1
52: add     w10, w10, #1
    b       5b
6:  // side: par=SL/SR, single=SL
    mov     w10, #0
7:  cmp     w10, w20
    b.ge    8f
    mov     w0, #5
    bl      aac_getbits
    lsr     w0, w0, #4
    GP      x1, aac_pce_cat
    mov     w2, #5
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
    cbz     w0, 71f
    mov     w2, #6
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
71: add     w10, w10, #1
    b       7b
8:  // back: par=BL/BR, single=centro tras
    mov     w10, #0
11: cmp     w10, w21
    b.ge    12f
    mov     w0, #5
    bl      aac_getbits
    lsr     w0, w0, #4
    GP      x1, aac_pce_cat
    cbz     w0, 111f
    mov     w2, #3
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
    mov     w2, #4
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
    b       112f
111: mov    w2, #7
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
112: add    w10, w10, #1
    b       11b
12: cmp     w9, #AAC_MAX_CH
    b.gt    19f
    mov     w10, #0
13: cmp     w10, w22
    b.ge    14f
    mov     w0, #4
    bl      aac_getbits
    GP      x1, aac_pce_cat
    mov     w2, #8
    strb    w2, [x1, w9, uxtw]
    add     w9, w9, #1
    add     w10, w10, #1
    b       13b
14: cmp     w9, #AAC_MAX_CH
    b.gt    19f
    cbz     w9, 19f
    SV      aac_pce_nch, w9
    mov     w10, #0
15: cmp     w10, w23
    b.ge    16f
    mov     w0, #4
    bl      aac_getbits
    add     w10, w10, #1
    b       15b
16: mov     w10, #0
17: cmp     w10, w24
    b.ge    18f
    mov     w0, #5
    bl      aac_getbits
    add     w10, w10, #1
    b       17b
18: // alinhar a byte e saltar comentario
    GV      w0, aac_bs_pos
    add     w0, w0, #7
    and     w0, w0, #~7
    SV      aac_bs_pos, w0
    mov     w0, #8
    bl      aac_getbits
    lsl     w0, w0, #3
    GV      w1, aac_bs_pos
    add     w1, w1, w0
    SV      aac_bs_pos, w1
    mov     w0, #0
    b       20f
19: mov     w0, #7
    SV      md_aac_error, w0
    mov     w0, #-1
20: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// SCE / LFE: w0=eh LFE -> w0=0/-1
aac_sce:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w0, #4
    bl      aac_getbits            // tag
    mov     w0, #1
    mov     w1, w19
    bl      aac_assign_weights
    cbnz    w0, 9f
    GV      w20, aac_nch_decoded
    mov     w0, w20
    mov     w1, #0
    bl      aac_ics
    cbnz    w0, 9f
    mov     w0, w20
    bl      aac_apply_tns
    add     w20, w20, #1
    SV      aac_nch_decoded, w20
    mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// CPE: common window, MS mask, dois ICS, intensidade/MS,
// TNS nos dois canais. -> w0=0/-1
// ------------------------------------------------------------
aac_cpe:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w0, #4
    bl      aac_getbits            // tag
    mov     w0, #2
    mov     w1, #0
    bl      aac_assign_weights
    cbnz    w0, 40f
    GV      w19, aac_nch_decoded   // canal esquerdo
    add     w20, w19, #1           // canal direito
    mov     w0, #1
    bl      aac_getbits
    mov     w21, w0                // common_window
    // zerar ms_used
    GP      x1, aac_msused
    mov     w2, #0
1:  cmp     w2, #512
    b.ge    2f
    strb    wzr, [x1, w2, uxtw]
    add     w2, w2, #1
    b       1b
2:  cbz     w21, 6f
    mov     w0, w19
    bl      aac_ics_info
    cbnz    w0, 40f
    // copiar info para o canal direito
    mov     w0, w19
    bl      aac_ch_ptr
    mov     x22, x0
    mov     w0, w20
    bl      aac_ch_ptr
    mov     x23, x0
    ldr     w1, [x22, #CH_SEQ]
    str     w1, [x23, #CH_SEQ]
    ldr     w1, [x22, #CH_SHAPE]
    str     w1, [x23, #CH_SHAPE]
    ldr     w1, [x22, #CH_MAXSFB]
    str     w1, [x23, #CH_MAXSFB]
    ldr     w1, [x22, #CH_NWIN]
    str     w1, [x23, #CH_NWIN]
    ldr     w1, [x22, #CH_NGRP]
    str     w1, [x23, #CH_NGRP]
    mov     w2, #0
3:  cmp     w2, #8
    b.ge    4f
    add     x1, x22, #CH_GRP
    ldrb    w3, [x1, w2, uxtw]
    add     x1, x23, #CH_GRP
    strb    w3, [x1, w2, uxtw]
    add     w2, w2, #1
    b       3b
4:  mov     w0, #2
    bl      aac_getbits            // ms_mask_present
    cmp     w0, #3
    b.eq    41f
    cmp     w0, #1
    b.ne    5f
    // ms_used por grupo/banda
    mov     w24, #0                // g
42: ldr     w10, [x22, #CH_NGRP]
    cmp     w24, w10
    b.ge    6f
    mov     w25, #0                // sfb
43: ldr     w10, [x22, #CH_MAXSFB]
    cmp     w25, w10
    b.ge    44f
    mov     w0, #1
    bl      aac_getbits
    GP      x1, aac_msused
    lsl     w2, w24, #6
    add     w2, w2, w25
    strb    w0, [x1, w2, uxtw]
    add     w25, w25, #1
    b       43b
44: add     w24, w24, #1
    b       42b
5:  cmp     w0, #2
    b.ne    6f
    GP      x1, aac_msused
    mov     w2, #0
51: cmp     w2, #512
    b.ge    6f
    mov     w3, #1
    strb    w3, [x1, w2, uxtw]
    add     w2, w2, #1
    b       51b
6:  mov     w0, w19
    mov     w1, w21
    bl      aac_ics
    cbnz    w0, 40f
    mov     w0, w20
    mov     w1, w21
    bl      aac_ics
    cbnz    w0, 40f
    cbz     w21, 30f
    // intensidade + MS (so com common window)
    mov     w0, w19
    bl      aac_ch_ptr
    mov     x22, x0                // info esq
    mov     w0, w19
    bl      aac_coef_ptr
    mov     x23, x0                // coef esq
    mov     w0, w20
    bl      aac_coef_ptr
    mov     x24, x0                // coef dir
    mov     w0, w19
    bl      aac_swb_ptr
    mov     x25, x0                // swb
    GP      x26, aac_sect
    lsl     w1, w20, #9
    add     x26, x26, w1, uxtw // sect dir
    GP      x27, aac_sf
    lsl     w1, w20, #10
    add     x27, x27, w1, uxtw // sf dir
    mov     w28, #0                // g
    mov     w9, #0                 // w0 do grupo (em pilha)
    str     w9, [sp, #88]
7:  ldr     w10, [x22, #CH_NGRP]
    cmp     w28, w10
    b.ge    30f
    mov     w9, #0                 // sfb (guardar em x28? nao)
    // usar registos livres: w9=sfb, w10.. temporarios
8:  ldr     w10, [x22, #CH_MAXSFB]
    cmp     w9, w10
    b.ge    29f
    lsl     w12, w28, #6
    add     w12, w12, w9
    ldrb    w13, [x26, w12, uxtw]  // cb dir
    GP      x1, aac_msused
    ldrb    w14, [x1, w12, uxtw]   // ms_used
    cmp     w13, #14
    b.ge    10f
    cbz     w14, 28f
    b       12f
10: // intensidade: escala = +-2^(-pos/4)
    ldrsh   w0, [x27, w12, uxtw #1]
    neg     w0, w0
    bl      aac_pow2q
    cmp     w13, #14
    b.ne    11f
    fneg    s0, s0
11: fmov    s10, s0                // escala
    mov     w15, #1                // modo intensidade
    b       13f
12: mov     w15, #0                // modo MS
13: mov     w8, #0                // wi
14: add     x1, x22, #CH_GRP
    ldrb    w10, [x1, w28, uxtw]
    cmp     w8, w10
    b.ge    28f
    ldr     w17, [sp, #88]
    add     w17, w17, w8
    ldr     w10, [x22, #CH_SEQ]
    cmp     w10, #2
    mov     w17, #0
    b.ne    15f
    ldr     w17, [sp, #88]
    add     w17, w17, w8
    lsl     w17, w17, #7
15: ldrh    w18, [x25, w9, uxtw #1]
    add     w18, w18, w17          // lo
    add     w10, w9, #1
    ldrh    w10, [x25, w10, uxtw #1]
    add     w10, w10, w17          // hi
    mov     w11, w18
16: cmp     w11, w10
    b.ge    27f
    ldr     s0, [x23, w11, uxtw #2] // L
    cbz     w15, 17f
    fmul    s0, s0, s10
    str     s0, [x24, w11, uxtw #2] // R = L*escala
    b       18f
17: ldr     s1, [x24, w11, uxtw #2] // R
    fadd    s2, s0, s1
    fsub    s3, s0, s1
    str     s2, [x23, w11, uxtw #2]
    str     s3, [x24, w11, uxtw #2]
18: add     w11, w11, #1
    b       16b
27: add     w8, w8, #1
    b       14b
28: add     w9, w9, #1
    b       8b
29: add     x1, x22, #CH_GRP
    ldrb    w10, [x1, w28, uxtw]
    ldr     w11, [sp, #88]
    add     w11, w11, w10
    str     w11, [sp, #88]
    add     w28, w28, #1
    b       7b
30: mov     w0, w19
    bl      aac_apply_tns
    mov     w0, w20
    bl      aac_apply_tns
    add     w19, w19, #2
    SV      aac_nch_decoded, w19
    mov     w0, #0
    b       40f
41: mov     w0, #8
    SV      md_aac_error, w0
    mov     w0, #-1
40: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// raw_data_block: x0=ptr, x1=bytes -> w0=0/-1.
// Desc descodifica elementos e sintetiza para aac_mix_l/r.
// ------------------------------------------------------------
aac_raw_block:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    SV      aac_bs_base, x0
    lsl     w1, w1, #3
    SV      aac_bs_len, w1
    mov     w0, #0
    SV      aac_bs_pos, w0
    SV      aac_bs_err, w0
    SV      aac_nch_decoded, w0
    // zerar mistura
    GP      x19, aac_mix_l
    GP      x20, aac_mix_r
    fmov    s0, wzr
    mov     w1, #0
1:  cmp     w1, #1024
    b.ge    2f
    str     s0, [x19, w1, uxtw #2]
    str     s0, [x20, w1, uxtw #2]
    add     w1, w1, #1
    b       1b
2:  mov     w0, #3
    bl      aac_getbits            // id do elemento
    cmp     w0, #7
    b.eq    10f                    // END
    cmp     w0, #0
    b.eq    3f
    cmp     w0, #1
    b.eq    4f
    cmp     w0, #3
    b.eq    5f
    cmp     w0, #4
    b.eq    6f
    cmp     w0, #5
    b.eq    7f
    cmp     w0, #6
    b.eq    8f
    // CCE
    mov     w0, #4
    SV      md_aac_error, w0
    mov     w0, #-1
    b       20f
3:  mov     w0, #0
    bl      aac_sce
    cbnz    w0, 20f
    b       2b
4:  bl      aac_cpe
    cbnz    w0, 20f
    b       2b
5:  mov     w0, #1
    bl      aac_sce
    cbnz    w0, 20f
    b       2b
6:  // DSE
    mov     w0, #4
    bl      aac_getbits
    mov     w0, #1
    bl      aac_getbits
    mov     w21, w0                // alinhar
    mov     w0, #8
    bl      aac_getbits
    mov     w22, w0                // count
    cmp     w22, #255
    b.ne    61f
    mov     w0, #8
    bl      aac_getbits
    add     w22, w22, w0
61: cbz     w21, 62f
    GV      w0, aac_bs_pos
    add     w0, w0, #7
    and     w0, w0, #~7
    SV      aac_bs_pos, w0
62: GV      w0, aac_bs_pos
    lsl     w22, w22, #3
    add     w0, w0, w22
    SV      aac_bs_pos, w0
    b       2b
7:  bl      aac_pce
    cbnz    w0, 20f
    b       2b
8:  // FIL
    mov     w0, #4
    bl      aac_getbits
    mov     w21, w0                // count
    cmp     w21, #15
    b.ne    81f
    mov     w0, #8
    bl      aac_getbits
    add     w21, w21, w0
    sub     w21, w21, #1
81: GV      w22, aac_bs_pos         // inicio do payload
    cbz     w21, 2b
    mov     w0, #4
    bl      aac_getbits            // tipo de extensao
    cmp     w0, #13
    b.eq    82f
    cmp     w0, #14
    b.ne    83f
82: mov     w0, #3                 // SBR: HE-AAC fora do ambito
    SV      md_aac_error, w0
    mov     w0, #-1
    b       20f
83: lsl     w21, w21, #3
    add     w22, w22, w21
    SV      aac_bs_pos, w22
    b       2b
10: GV      w0, aac_bs_err
    cbnz    w0, 11f
    GV      w19, aac_nch_decoded
    cbz     w19, 11f
    // sintetizar todos os canais
    mov     w20, #0
12: cmp     w20, w19
    b.ge    13f
    mov     w0, w20
    bl      aac_synth
    add     w20, w20, #1
    b       12b
13: mov     w0, #0
    b       20f
11: mov     w0, #8
    SV      md_aac_error, w0
    mov     w0, #-1
20: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// Estado / interface por frame
// ------------------------------------------------------------
// aac_total_ch -> w0 canais totais da configuracao (0=?)
aac_total_ch:
    GV      w0, aac_chan_config
    cbz     w0, 1f
    GP      x1, aac_config_nch
    sub     w0, w0, #1
    ldrb    w0, [x1, w0, uxtw]
    ret
1:  GV      w0, aac_pce_nch
    ret

// md_aac_reset: w0=sf_index, w1=chan_config -> w0=0/-1
md_aac_reset:
    cmp     w0, #12
    b.gt    9f
    cmp     w1, #7
    b.gt    9f
    SV      aac_sf_index, w0
    SV      aac_chan_config, w1
    GP      x2, aac_rate_tab
    ldr     w0, [x2, w0, uxtw #2]
    SV      aac_rate, w0
    mov     w0, #0
    SV      md_aac_error, w0
    SV      aac_pce_nch, w0
    SV      aac_nch_decoded, w0
    mov     w0, #0x3D4C
    movk    w0, #0x1F2E, lsl #16   // semente PNS 0x1f2e3d4c
    SV      aac_random_state, w0
    // zerar overlap e forma anterior de todos os canais
    GP      x1, aac_overlap
    fmov    s0, wzr
    mov     w2, #0
1:  cmp     w2, #8192
    b.ge    2f
    str     s0, [x1, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
2:  GP      x1, aac_chinfo
    mov     w2, #0
3:  cmp     w2, #AAC_MAX_CH
    b.ge    4f
    lsl     w3, w2, #6
    add     x4, x1, w3, uxtw
    str     wzr, [x4, #CH_PREV]
    add     w2, w2, #1
    b       3b
4:  mov     w0, #0
    ret
9:  mov     w0, #9
    SV      md_aac_error, w0
    mov     w0, #-1
    ret

// aac_mix_to_pcm: x0=destino, w1=canais saida (1/2),
// w2=frame inicial na mistura, w3=quantos frames.
// Escreve PCM16 com clamp e arredondamento.
aac_mix_to_pcm:
    mov     w7, w2                 // inicio
    add     w8, w3, w2             // fim (w8: GP x2/x3 apaga w2/w3)
    GP      x2, aac_mix_l
    GP      x3, aac_mix_r
    GP      x4, aac_clamp_hi
    ldr     s8, [x4]
    GP      x4, aac_clamp_lo
    ldr     s9, [x4]
    mov     w4, w7                 // i
1:  cmp     w4, w8
    b.ge    9f
    ldr     s0, [x2, w4, uxtw #2]
    fmin    s0, s0, s8
    fmax    s0, s0, s9
    frintn  s0, s0
    fcvtzs  w5, s0
    sub     w6, w4, w7             // indice destino
    cmp     w1, #2
    b.eq    2f
    strh    w5, [x0, w6, uxtw #1]
    b       3f
2:  lsl     w6, w6, #1
    strh    w5, [x0, w6, uxtw #1]
    ldr     s0, [x3, w4, uxtw #2]
    fmin    s0, s0, s8
    fmax    s0, s0, s9
    frintn  s0, s0
    fcvtzs  w5, s0
    add     w6, w6, #1
    strh    w5, [x0, w6, uxtw #1]
3:  add     w4, w4, #1
    b       1b
9:  ret

// md_aac_decode_raw: x0=ptr, x1=bytes -> w0=1024 ou -1
md_aac_decode_raw:
    stp     x19, x30, [sp, #-16]!
    bl      aac_raw_block
    cbnz    w0, 9f
    bl      aac_total_ch
    cmp     w0, #1
    mov     w1, #2
    b.ne    1f
    mov     w1, #1
1:  SV      md_aac_frame_ch, w1
    GP      x0, aac_frame_buf
    mov     w2, #0
    mov     w3, #1024
    bl      aac_mix_to_pcm
    mov     w0, #1024
9:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Cabecalho ADTS: x0=ptr, x1=bytes restantes -> w0=0/-1.
// Preenche aac_adts_flen/hdr/rb e valida perfil/taxa.
// Erros especificos em aac_error (2 perfil, 9 taxa).
// ------------------------------------------------------------
aac_adts_header:
    cmp     x1, #7
    b.lt    9f
    ldrb    w2, [x0]
    cmp     w2, #0xFF
    b.ne    9f
    ldrb    w2, [x0, #1]
    and     w3, w2, #0xF0
    cmp     w3, #0xF0               // sync
    b.ne    9f
    lsr     w3, w2, #1
    and     w3, w3, #3             // layer tem de ser 0
    cbnz    w3, 9f
    and     w3, w2, #1             // protection_absent
    mov     w4, #7
    cbnz    w3, 1f
    mov     w4, #9                 // com CRC16
1:  SV      aac_adts_hdr, w4
    ldrb    w2, [x0, #2]
    lsr     w3, w2, #6             // perfil (0=Main 1=LC...)
    cmp     w3, #1
    b.eq    2f
    mov     w0, #2
    SV      md_aac_error, w0
    mov     w0, #-1
    ret
2:  lsr     w3, w2, #2
    and     w3, w3, #15            // sf_index
    cmp     w3, #12
    b.le    3f
    mov     w0, #9
    SV      md_aac_error, w0
    mov     w0, #-1
    ret
3:  SV      aac_adts_sf, w3
    and     w3, w2, #1
    lsl     w3, w3, #2
    ldrb    w2, [x0, #3]
    lsr     w4, w2, #6
    orr     w3, w3, w4             // chan_config
    SV      aac_adts_chan, w3
    and     w3, w2, #3
    lsl     w3, w3, #11
    ldrb    w2, [x0, #4]
    lsl     w2, w2, #3
    orr     w3, w3, w2
    ldrb    w2, [x0, #5]
    lsr     w2, w2, #5
    orr     w3, w3, w2             // frame_length
    SV      aac_adts_flen, w3
    GV      w4, aac_adts_hdr
    cmp     w3, w4
    b.le    9f
    ldrb    w2, [x0, #6]
    and     w2, w2, #3             // num_raw_blocks
    SV      aac_adts_rb, w2
    mov     w0, #0
    ret
9:  mov     w0, #1
    SV      md_aac_error, w0
    mov     w0, #-1
    ret

// ------------------------------------------------------------
// Fim comum: preenche md_aud_* e bitrate/duracao.
// Usa aac_frames_total, aac_out_ch, aac_audio_bytes, aac_rate.
// -> w0=0/-1
// ------------------------------------------------------------
aac_finish:
    GV      w0, aac_frames_total
    cbz     w0, 9f
    SV      md_aud_frames, w0
    GV      w0, aac_rate
    SV      md_aud_rate, w0
    GV      w0, aac_out_ch
    SV      md_aud_ch, w0
    mov     w0, #16
    SV      md_aud_bits, w0
    GP      x0, md_pcm_buf
    SV      md_aud_ptr, x0
    mov     w0, #4
    SV      md_aud_fmt, w0
    // duracao ms = frames*1000/rate
    GV      w0, aac_frames_total
    mov     w1, #1000
    umull   x0, w0, w1
    GV      w1, aac_rate
    udiv    x0, x0, x1
    SV      md_aac_duration_ms, w0
    // bitrate kbps = bytes*8*rate/(frames*1000)
    GV      x0, aac_audio_bytes
    lsl     x0, x0, #3
    GV      w1, aac_rate
    mul     x0, x0, x1
    GV      w1, aac_frames_total
    mov     w2, #1000
    mul     x1, x1, x2
    udiv    x0, x0, x1
    SV      md_aac_bitrate, w0
    mov     w0, #0
    ret
9:  GV      w0, md_aac_error
    cbnz    w0, 10f
    mov     w0, #1
    SV      md_aac_error, w0
10: mov     w0, #-1
    ret

aac_emit_frame:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    GV      w0, aac_out_ch
    cbnz    w0, 1f
    bl      aac_total_ch
    cmp     w0, #1
    mov     w1, #2
    b.ne    2f
    mov     w1, #1
2:  SV      aac_out_ch, w1
1:  GV      w19, aac_frames_total
    GV      w20, aac_skip_frames
    cmp     w20, #1024
    b.lt    3f
    sub     w20, w20, #1024
    SV      aac_skip_frames, w20
    mov     w0, #0
    b       10f
3:  mov     w3, #1024
    sub     w3, w3, w20            // frames uteis neste bloco
    mov     w0, #0
    SV      aac_skip_frames, w0
    // limite de duracao (elst/mdhd), 0 = sem limite
    GV      w0, aac_limit_frames
    cbz     w0, 4f
    sub     w0, w0, w19
    cmp     w0, #0
    b.le    9f
    cmp     w3, w0
    b.le    4f
    mov     w3, w0
4:  GV      w1, aac_out_ch
    mov     w2, #AAC_PCM_CAP
    cmp     w1, #1
    b.ne    5f
    lsl     w2, w2, #1
5:  add     w0, w19, w3
    cmp     w0, w2
    b.le    6f
    sub     w3, w2, w19
    cmp     w3, #0
    b.le    9f
6:  GP      x0, md_pcm_buf
    mul     w4, w19, w1
    add     x0, x0, w4, uxtw #1
    mov     w2, w20                // inicio na mistura
    mov     w21, w3                // contagem
    bl      aac_mix_to_pcm
    add     w19, w19, w21
    SV      aac_frames_total, w19
    GV      w0, aac_limit_frames
    cbz     w0, 7f
    cmp     w19, w0
    b.ge    9f
7:  mov     w0, #0
    b       10f
9:  mov     w0, #1
10: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// ADTS: x0=inicio, x1=fim -> w0=0/-1
// ------------------------------------------------------------
aac_decode_adts:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                // ptr
    mov     x20, x1                // fim
    mov     w21, #0                // estado inicializado?
aac_adts_loop:
    sub     x1, x20, x19
    cmp     x1, #7
    b.lt    aac_adts_done
    mov     x0, x19
    bl      aac_adts_header
    cbnz    w0, aac_adts_resync
    GV      w22, aac_adts_flen
    add     x0, x19, w22, uxtw
    cmp     x0, x20
    b.gt    aac_adts_done          // frame truncado no fim
    // inicializar ou reconfigurar estado
    GV      w0, aac_adts_sf
    GV      w1, aac_adts_chan
    cbnz    w21, 1f
    bl      md_aac_reset
    cbnz    w0, aac_adts_fail
    mov     w21, #1
    b       2f
1:  GV      w2, aac_sf_index
    cmp     w0, w2
    b.ne    11f
    GV      w2, aac_chan_config
    cmp     w1, w2
    b.eq    2f
    // config 0 (PCE) pode repetir-se; nao resetar
    cbz     w1, 2f
11: bl      md_aac_reset
    cbnz    w0, aac_adts_fail
2:  GV      w23, aac_adts_hdr
    add     x24, x19, w23, uxtw    // payload
    sub     w23, w22, w23          // bytes payload restantes
    GV      w0, aac_adts_rb
    add     w0, w0, #1
    str     w0, [sp, #56]          // raw blocks por descodificar
3:  ldr     w0, [sp, #56]
    cbz     w0, 6f
    mov     x0, x24
    mov     w1, w23
    bl      aac_raw_block
    cbnz    w0, aac_adts_fail
    bl      aac_emit_frame
    cbnz    w0, aac_adts_done      // teto PCM
    GV      x0, aac_audio_bytes
    add     x0, x0, w22, uxtw
    SV      aac_audio_bytes, x0
    // avancar payload pelos bytes consumidos
    GV      w0, aac_bs_pos
    add     w0, w0, #7
    lsr     w0, w0, #3
    add     x24, x24, w0, uxtw
    sub     w23, w23, w0
    ldr     w0, [sp, #56]
    sub     w0, w0, #1
    str     w0, [sp, #56]
    b       3b
6:  add     x19, x19, w22, uxtw
    b       aac_adts_loop
aac_adts_resync:
    // perfil/taxa invalidos num sync plausivel: erro claro
    GV      w0, md_aac_error
    cmp     w0, #2
    b.eq    aac_adts_fail
    cmp     w0, #9
    b.eq    aac_adts_fail
    add     x19, x19, #1
    b       aac_adts_loop
aac_adts_done:
    bl      aac_finish
    b       aac_adts_ret
aac_adts_fail:
    mov     w0, #-1
aac_adts_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// MP4/M4A
// ------------------------------------------------------------
// aac_be32: x0=ptr -> w0 big-endian
aac_be32:
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    lsl     w1, w1, #8
    orr     w1, w1, w2
    ldrb    w2, [x0, #2]
    lsl     w1, w1, #8
    orr     w1, w1, w2
    ldrb    w2, [x0, #3]
    lsl     w1, w1, #8
    orr     w0, w1, w2
    ret

// aac_atom: x0=ptr do atomo, x1=fim do pai ->
// x0=inicio, x1=fim do atomo, w2=cabecalho; x0=0 se invalido.
// Preserva x19-x28.
aac_atom:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    add     x0, x19, #8
    cmp     x0, x20
    b.gt    9f
    mov     x0, x19
    bl      aac_be32
    mov     w2, #8
    cmp     w0, #1
    b.ne    1f
    // tamanho 64-bit
    add     x0, x19, #8
    bl      aac_be32
    lsl     x3, x0, #32
    add     x0, x19, #12
    bl      aac_be32
    orr     x3, x3, x0
    mov     w2, #16
    b       2f
1:  cbnz    w0, 3f
    sub     x3, x20, x19           // tamanho 0: ate ao fim
    b       2f
3:  mov     x3, x0
2:  cmp     x3, #8
    b.lt    9f
    add     x1, x19, x3
    cmp     x1, x20
    b.gt    9f
    mov     x0, x19
    b       10f
9:  mov     x0, #0
    mov     x1, #0
    mov     w2, #0
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// aac_fourcc_eq: x0=ptr, x1=str4 -> w0=1 se igual
aac_fourcc_eq:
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

// aac_find_atom: x0=inicio filhos, x1=fim, x2=fourcc ->
// x0=inicio atomo ou 0, x1=fim atomo, w2=cabecalho
aac_find_atom:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
1:  cmp     x19, x20
    b.ge    9f
    mov     x0, x19
    mov     x1, x20
    bl      aac_atom
    cbz     x0, 9f
    mov     x22, x1                // fim atomo
    mov     w23, w2                // cabecalho
    add     x0, x19, #4
    mov     x1, x21
    bl      aac_fourcc_eq
    cbnz    w0, 8f
    mov     x19, x22
    b       1b
8:  mov     x0, x19
    mov     x1, x22
    mov     w2, w23
    b       10f
9:  mov     x0, #0
10: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// aac_desc_len: le comprimento de descritor MPEG-4 do
// bit reader (bytes alinhados): -> w0=comprimento
aac_desc_len:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #0
    mov     w1, #4
1:  mov     w0, #8
    bl      aac_getbits
    and     w2, w0, #0x7F
    lsl     w19, w19, #7
    orr     w19, w19, w2
    tst     w0, #0x80
    b.eq    2f
    subs    w1, w1, #1
    b.ne    1b
2:  mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

// aac_parse_asc: bit reader posicionado no AudioSpecificConfig,
// w0=bytes do descritor -> w0=0/-1. Preenche sf/config via reset.
aac_parse_asc:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                // bytes ASC
    mov     w0, #5
    bl      aac_getbits            // AudioObjectType
    cmp     w0, #31
    b.ne    1f
    mov     w0, #6
    bl      aac_getbits
    add     w0, w0, #32
1:  mov     w20, w0                // AOT
    cmp     w20, #5
    b.eq    90f                    // SBR
    cmp     w20, #29
    b.eq    90f                    // PS
    cmp     w20, #2
    b.ne    91f                    // nao LC
    mov     w0, #4
    bl      aac_getbits            // sf_index
    cmp     w0, #15
    b.eq    2f
    cmp     w0, #12
    b.gt    92f
    mov     w21, w0
    b       3f
2:  mov     w0, #24
    bl      aac_getbits            // taxa explicita
    // procurar na tabela
    GP      x1, aac_rate_tab
    mov     w21, #0
21: cmp     w21, #13
    b.ge    92f
    ldr     w2, [x1, w21, uxtw #2]
    cmp     w2, w0
    b.eq    3f
    add     w21, w21, #1
    b       21b
3:  mov     w0, #4
    bl      aac_getbits            // chan_config
    cmp     w0, #7
    b.gt    93f
    mov     w22, w0
    // GASpecificConfig
    mov     w0, #1
    bl      aac_getbits            // frameLengthFlag
    cbnz    w0, 92f                // 960: fora do ambito
    mov     w0, #1
    bl      aac_getbits            // dependsOnCoreCoder
    cbz     w0, 4f
    mov     w0, #14
    bl      aac_getbits
4:  mov     w0, #1
    bl      aac_getbits            // extensionFlag
    cbz     w0, 5f
    mov     w0, #1
    bl      aac_getbits            // extensionFlag3
5:  // extensao de sincronismo (SBR implicito)?
    GV      w0, aac_bs_pos
    lsl     w1, w19, #3
    sub     w1, w1, w0
    cmp     w1, #16
    b.lt    6f
    mov     w0, #11
    bl      aac_getbits
    mov     w1, #0x2B7
    cmp     w0, w1
    b.ne    6f
    mov     w0, #5
    bl      aac_getbits             // extension AOT
    cmp     w0, #5
    b.eq    90f
    cmp     w0, #29
    b.eq    90f
6:  mov     w0, w21
    mov     w1, w22
    bl      md_aac_reset
    b       99f
90: mov     w0, #3
    SV      md_aac_error, w0
    mov     w0, #-1
    b       99f
91: mov     w0, #2
    SV      md_aac_error, w0
    mov     w0, #-1
    b       99f
92: mov     w0, #9
    SV      md_aac_error, w0
    mov     w0, #-1
    b       99f
93: mov     w0, #7
    SV      md_aac_error, w0
    mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// aac_parse_esds: x0=ptr payload esds, x1=bytes -> w0=0/-1
aac_parse_esds:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    cmp     x1, #4
    b.lt    9f
    add     x0, x0, #4             // version/flags
    sub     x1, x1, #4
    SV      aac_bs_base, x0
    lsl     w1, w1, #3
    SV      aac_bs_len, w1
    mov     w0, #0
    SV      aac_bs_pos, w0
    SV      aac_bs_err, w0
    // procurar descritor 0x05 descendo 0x03 -> 0x04
    mov     w19, #0                // profundidade
1:  mov     w0, #8
    bl      aac_getbits            // tag
    mov     w20, w0
    bl      aac_desc_len
    mov     w21, w0                // comprimento
    cmp     w20, #3
    b.eq    2f
    cmp     w20, #4
    b.eq    3f
    cmp     w20, #5
    b.eq    4f
    // outro descritor: saltar
    GV      w0, aac_bs_pos
    lsl     w1, w21, #3
    add     w0, w0, w1
    SV      aac_bs_pos, w0
    b       5f
2:  // ES_Descriptor: ES_ID(2) flags(1) [depende/URL/OCR]
    mov     w0, #16
    bl      aac_getbits
    mov     w0, #8
    bl      aac_getbits
    mov     w22, w0
    tst     w22, #0x80
    b.eq    21f
    mov     w0, #16
    bl      aac_getbits
21: tst     w22, #0x40
    b.eq    22f
    mov     w0, #8
    bl      aac_getbits
    lsl     w0, w0, #3
    GV      w1, aac_bs_pos
    add     w0, w0, w1
    SV      aac_bs_pos, w0
22: tst     w22, #0x20
    b.eq    5f
    mov     w0, #16
    bl      aac_getbits
    b       5f
3:  // DecoderConfigDescriptor: 13 bytes, depois subdescritores
    mov     w0, #8
    bl      aac_getbits             // objectTypeIndication
    mov     w0, #8
    bl      aac_getbits
    mov     w0, #24
    bl      aac_getbits
    mov     w0, #24
    bl      aac_getbits
    mov     w0, #24
    bl      aac_getbits
    mov     w0, #16
    bl      aac_getbits             // total 13 bytes
    b       5f
4:  mov     w0, w21
    bl      aac_parse_asc
    b       10f
5:  GV      w0, aac_bs_pos
    GV      w1, aac_bs_len
    cmp     w0, w1
    b.lt    1b
9:  mov     w0, #1
    SV      md_aac_error, w0
    mov     w0, #-1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// MP4: x0=inicio ficheiro, x1=fim -> w0=0/-1
// Encontra a primeira pista com mp4a/esds AAC-LC e
// descodifica as amostras (stsz/stco/co64/stsc).
// ------------------------------------------------------------
aac_decode_mp4:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                // inicio
    mov     x20, x1                // fim
    // moov
    mov     x0, x19
    mov     x1, x20
    GP      x2, aac_cc_moov
    bl      aac_find_atom
    cbz     x0, aac_mp4_fail1
    add     x21, x0, w2, uxtw      // filhos de moov
    mov     x22, x1                // fim moov
    // mvhd: timescale do filme (para a duracao do elst)
    mov     x0, x21
    mov     x1, x22
    GP      x2, aac_cc_mvhd
    bl      aac_find_atom
    cbz     x0, aac_mp4_trak
    add     x26, x0, w2, uxtw      // payload mvhd
    ldrb    w27, [x26]
    cbnz    w27, 75f
    add     x0, x26, #12
    b       76f
75: add     x0, x26, #20
76: bl      aac_be32
    SV      aac_mp4_movie_ts, w0
aac_mp4_trak:
    cmp     x21, x22
    b.ge    aac_mp4_fail1
    mov     x0, x21
    mov     x1, x22
    GP      x2, aac_cc_trak
    bl      aac_find_atom
    cbz     x0, aac_mp4_fail1
    mov     x23, x1                // fim trak
    add     x24, x0, w2, uxtw      // filhos trak
    // edts/elst: priming a saltar (media_time da 1a entrada)
    mov     w0, #0
    SV      aac_skip_frames, w0
    SV      aac_mp4_segment, w0
    mov     x0, x24
    mov     x1, x23
    GP      x2, aac_cc_edts
    bl      aac_find_atom
    cbz     x0, aac_mp4_mdia
    add     x26, x0, w2, uxtw
    mov     x27, x1
    mov     x0, x26
    mov     x1, x27
    GP      x2, aac_cc_elst
    bl      aac_find_atom
    cbz     x0, aac_mp4_mdia
    add     x26, x0, w2, uxtw      // payload elst
    ldrb    w27, [x26]             // versao
    add     x0, x26, #4
    bl      aac_be32               // entry_count
    cbz     w0, aac_mp4_mdia
    cbnz    w27, 71f
    add     x0, x26, #8            // segment_duration v0
    bl      aac_be32
    SV      aac_mp4_segment, w0
    add     x0, x26, #12           // media_time v0 (com sinal)
    bl      aac_be32
    cmp     w0, #0
    b.le    aac_mp4_mdia
    SV      aac_skip_frames, w0
    b       aac_mp4_mdia
71: add     x0, x26, #8            // segment_duration v1 (64-bit)
    bl      aac_be32
    cbnz    w0, 77f                 // enorme: sem limite por elst
    add     x0, x26, #12
    bl      aac_be32
    SV      aac_mp4_segment, w0
77: add     x0, x26, #20           // media_time v1 (64-bit)
    bl      aac_be32
    cbnz    w0, aac_mp4_mdia       // priming enorme: ignorar
    add     x0, x26, #24
    bl      aac_be32
    cmp     w0, #0
    b.le    aac_mp4_mdia
    SV      aac_skip_frames, w0
aac_mp4_mdia:
    // mdia > minf > stbl
    mov     x0, x24
    mov     x1, x23
    GP      x2, aac_cc_mdia
    bl      aac_find_atom
    cbz     x0, aac_mp4_next_trak
    add     x24, x0, w2, uxtw
    mov     x25, x1
    // mdhd: timescale/duracao para cortar o padding final
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_mdhd
    bl      aac_find_atom
    cbz     x0, 72f
    add     x26, x0, w2, uxtw      // payload mdhd
    ldrb    w27, [x26]             // versao
    cbnz    w27, 73f
    add     x0, x26, #12
    bl      aac_be32
    SV      aac_mp4_timescale, w0
    add     x0, x26, #16
    bl      aac_be32
    SV      aac_mp4_duration, w0
    b       72f
73: add     x0, x26, #20
    bl      aac_be32
    SV      aac_mp4_timescale, w0
    add     x0, x26, #24
    bl      aac_be32
    cbnz    w0, 72f                // duracao >32-bit: sem limite
    add     x0, x26, #28
    bl      aac_be32
    SV      aac_mp4_duration, w0
72: mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_minf
    bl      aac_find_atom
    cbz     x0, aac_mp4_next_trak
    add     x24, x0, w2, uxtw
    mov     x25, x1
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_stbl
    bl      aac_find_atom
    cbz     x0, aac_mp4_next_trak
    add     x24, x0, w2, uxtw      // filhos stbl
    mov     x25, x1                // fim stbl
    // stsd > mp4a > esds
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_stsd
    bl      aac_find_atom
    cbz     x0, aac_mp4_next_trak
    add     x26, x0, w2, uxtw
    add     x26, x26, #8           // version/flags + entry_count
    mov     x27, x1
    mov     x0, x26
    mov     x1, x27
    GP      x2, aac_cc_mp4a
    bl      aac_find_atom
    cbz     x0, aac_mp4_next_trak
    add     x26, x0, w2, uxtw
    add     x26, x26, #28          // campos AudioSampleEntry v0
    mov     x27, x1
    // versao 1/2 do mp4a tem campos extra; procurar esds
    // a partir daqui cobre v0; se nao achar, tentar +16/+36
    mov     x0, x26
    mov     x1, x27
    GP      x2, aac_cc_esds
    bl      aac_find_atom
    cbnz    x0, aac_mp4_esds_ok
    add     x26, x26, #16
    mov     x0, x26
    mov     x1, x27
    GP      x2, aac_cc_esds
    bl      aac_find_atom
    cbz     x0, aac_mp4_next_trak
aac_mp4_esds_ok:
    add     x26, x0, w2, uxtw
    sub     x1, x1, x26
    mov     x0, x26
    bl      aac_parse_esds
    cbnz    w0, aac_mp4_fail     // perfil/SBR: erro claro
    // limite = segment_duration(elst) * taxa / movie_ts;
    // sem elst utilizavel, duracao_mdhd * taxa / timescale
    GV      w0, aac_mp4_movie_ts
    cbz     w0, 78f
    GV      w1, aac_mp4_segment
    cbz     w1, 78f
    GV      w2, aac_rate
    umull   x1, w1, w2
    udiv    x1, x1, x0
    SV      aac_limit_frames, w1
    b       74f
78: GV      w0, aac_mp4_timescale
    cbz     w0, 74f
    GV      w1, aac_mp4_duration
    cbz     w1, 74f
    GV      w2, aac_rate
    umull   x1, w1, w2
    udiv    x1, x1, x0
    SV      aac_limit_frames, w1
74:
    // tabelas de amostras desta pista
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_stsz
    bl      aac_find_atom
    cbz     x0, aac_mp4_fail1
    add     x0, x0, w2, uxtw
    SV      aac_mp4_stsz, x0
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_stsc
    bl      aac_find_atom
    cbz     x0, aac_mp4_fail1
    add     x0, x0, w2, uxtw
    SV      aac_mp4_stsc, x0
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_stco
    bl      aac_find_atom
    cbnz    x0, 1f
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_co64
    bl      aac_find_atom
    cbz     x0, aac_mp4_fail1
    mov     w1, #1
    SV      aac_mp4_co64, w1
    b       2f
1:  mov     w1, #0
    SV      aac_mp4_co64, w1
2:  add     x0, x0, w2, uxtw
    SV      aac_mp4_stco, x0
    // stts so para referencia de duracao (opcional)
    mov     x0, x24
    mov     x1, x25
    GP      x2, aac_cc_stts
    bl      aac_find_atom
    cbz     x0, 3f
    add     x0, x0, w2, uxtw
    SV      aac_mp4_stts, x0
3:  b       aac_mp4_samples
aac_mp4_next_trak:
    mov     x21, x23
    b       aac_mp4_trak
aac_mp4_fail1:
    mov     w0, #1
    SV      md_aac_error, w0
aac_mp4_fail:
    mov     w0, #-1
    b       aac_mp4_ret
aac_mp4_samples:
    // stsz: version/flags, sample_size, sample_count, [tamanhos]
    GV      x21, aac_mp4_stsz
    add     x0, x21, #4
    bl      aac_be32
    mov     w26, w0                // tamanho constante (0=lista)
    add     x0, x21, #8
    bl      aac_be32
    mov     w27, w0                // numero de amostras
    // stco/co64: version/flags, entry_count, offsets
    GV      x22, aac_mp4_stco
    add     x0, x22, #4
    bl      aac_be32
    mov     w28, w0                // numero de chunks
    // stsc: version/flags, entry_count, entradas de 12 bytes
    GV      x23, aac_mp4_stsc
    add     x0, x23, #4
    bl      aac_be32
    str     w0, [sp, #88]          // entradas stsc
    mov     w24, #0                // amostra
    mov     w25, #0                // chunk
aac_mp4_chunk:
    cmp     w25, w28
    b.ge    aac_mp4_done
    cmp     w24, w27
    b.ge    aac_mp4_done
    // offset do chunk
    GV      w0, aac_mp4_co64
    cbz     w0, 1f
    lsl     w1, w25, #3
    add     x0, x22, #8
    add     x0, x0, w1, uxtw
    bl      aac_be32
    lsl     x9, x0, #32
    lsl     w1, w25, #3
    add     x0, x22, #12
    add     x0, x0, w1, uxtw
    bl      aac_be32
    orr     x9, x9, x0
    b       2f
1:  lsl     w1, w25, #2
    add     x0, x22, #8
    add     x0, x0, w1, uxtw
    bl      aac_be32
    mov     x9, x0
2:  add     x9, x19, x9            // ptr no ficheiro
    // amostras neste chunk via stsc
    mov     w10, #1                // por omissao
    mov     w11, #0                // entrada
3:  ldr     w12, [sp, #88]
    cmp     w11, w12
    b.ge    4f
    mov     w13, #12
    mul     w13, w13, w11
    add     x0, x23, #8
    add     x0, x0, w13, uxtw
    bl      aac_be32               // first_chunk (1-based)
    sub     w0, w0, #1
    cmp     w0, w25
    b.gt    4f
    mov     w13, #12
    mul     w13, w13, w11
    add     x0, x23, #12
    add     x0, x0, w13, uxtw
    bl      aac_be32               // samples_per_chunk
    mov     w10, w0
    add     w11, w11, #1
    b       3b
4:  str     w10, [sp, #92]         // restantes no chunk
aac_mp4_sample:
    ldr     w10, [sp, #92]
    cbz     w10, aac_mp4_next_chunk
    cmp     w24, w27
    b.ge    aac_mp4_done
    cbnz    w26, 5f
    lsl     w1, w24, #2
    add     x0, x21, #12
    add     x0, x0, w1, uxtw
    bl      aac_be32
    mov     w10, w0
    b       6f
5:  mov     w10, w26
6:  // limites da amostra
    cmp     x9, x19
    b.lt    aac_mp4_fail1
    add     x0, x9, w10, uxtw
    cmp     x0, x20
    b.gt    aac_mp4_fail1
    mov     x0, x9
    mov     w1, w10
    SV      aac_mp4_size, w10
    SV      aac_mp4_ptr, x9
    bl      aac_raw_block
    GV      x9, aac_mp4_ptr
    cbnz    w0, aac_mp4_fail
    bl      aac_emit_frame
    cbnz    w0, aac_mp4_done       // teto PCM
    GV      w10, aac_mp4_size
    GV      x0, aac_audio_bytes
    add     x0, x0, w10, uxtw
    SV      aac_audio_bytes, x0
    add     x9, x9, w10, uxtw
    add     w24, w24, #1
    ldr     w10, [sp, #92]
    sub     w10, w10, #1
    str     w10, [sp, #92]
    b       aac_mp4_sample
aac_mp4_next_chunk:
    add     w25, w25, #1
    b       aac_mp4_chunk
aac_mp4_done:
    bl      aac_finish
aac_mp4_ret:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// md_aac_decode: ver cabecalho do ficheiro.
// ------------------------------------------------------------
md_aac_decode:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #0
    SV      md_aac_error, w0
    SV      aac_frames_total, w0
    SV      aac_out_ch, w0
    SV      aac_skip_frames, w0
    SV      aac_limit_frames, w0
    SV      aac_mp4_timescale, w0
    SV      aac_mp4_duration, w0
    SV      aac_mp4_movie_ts, w0
    SV      aac_mp4_segment, w0
    SV      md_aac_bitrate, w0
    SV      md_aac_duration_ms, w0
    SV      aac_audio_bytes, x0
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw     // fim
    cmp     w0, #7
    b.lt    9f
    // saltar ID3v2 se presente
    ldrb    w1, [x19]
    cmp     w1, #'I'
    b.ne    1f
    ldrb    w1, [x19, #1]
    cmp     w1, #'D'
    b.ne    1f
    ldrb    w1, [x19, #2]
    cmp     w1, #'3'
    b.ne    1f
    ldrb    w1, [x19, #6]
    and     w1, w1, #0x7F
    lsl     w1, w1, #7
    ldrb    w2, [x19, #7]
    and     w2, w2, #0x7F
    orr     w1, w1, w2
    lsl     w1, w1, #7
    ldrb    w2, [x19, #8]
    and     w2, w2, #0x7F
    orr     w1, w1, w2
    lsl     w1, w1, #7
    ldrb    w2, [x19, #9]
    and     w2, w2, #0x7F
    orr     w1, w1, w2
    add     w1, w1, #10
    ldrb    w2, [x19, #5]
    tst     w2, #0x10
    b.eq    11f
    add     w1, w1, #10            // footer ID3v2.4
11: add     x19, x19, w1, uxtw
    cmp     x19, x20
    b.ge    9f
1:  // MP4? fourcc em +4 ou atomo inicial conhecido
    sub     x0, x20, x19
    cmp     x0, #8
    b.lt    2f
    add     x0, x19, #4
    GP      x1, aac_cc_ftyp
    bl      aac_fourcc_eq
    cbnz    w0, 3f
    add     x0, x19, #4
    GP      x1, aac_cc_moov
    bl      aac_fourcc_eq
    cbnz    w0, 3f
    add     x0, x19, #4
    GP      x1, aac_cc_mdat
    bl      aac_fourcc_eq
    cbnz    w0, 3f
    add     x0, x19, #4
    GP      x1, aac_cc_free
    bl      aac_fourcc_eq
    cbnz    w0, 3f
2:  mov     x0, x19
    mov     x1, x20
    bl      aac_decode_adts
    b       10f
3:  mov     x0, x19
    mov     x1, x20
    bl      aac_decode_mp4
    b       10f
9:  mov     w0, #1
    SV      md_aac_error, w0
    mov     w0, #-1
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.section .rodata,"a",@progbits
.align 2
aac_cb_dim:    .byte 0,4,4,4,4,2,2,2,2,2,2,2
aac_cb_mod:    .byte 0,3,3,3,3,9,9,8,8,13,13,17
aac_cb_signed: .byte 0,1,1,0,0,1,1,0,0,0,0,0
aac_cb_lav:    .byte 0,1,1,2,2,4,4,7,7,12,12,16
aac_config_nch: .byte 1,2,3,4,5,6,8
// categorias por posicao nas configuracoes 1..7
aac_config_cat:
    .byte 0,255,255,255,255,255,255,255   // 1: C
    .byte 1,2,255,255,255,255,255,255     // 2: FL FR
    .byte 0,1,2,255,255,255,255,255       // 3: C FL FR
    .byte 0,1,2,7,255,255,255,255         // 4: C FL FR BC
    .byte 0,1,2,3,4,255,255,255           // 5: C FL FR BL BR
    .byte 0,1,2,3,4,8,255,255             // 6: 5.1
    .byte 0,1,2,5,6,3,4,8                 // 7: 7.1
.align 2
// pesos (esquerdo,direito) por categoria
aac_cat_weights:
    .float 0.70710678, 0.70710678  // centro
    .float 1.0, 0.0                // FL
    .float 0.0, 1.0                // FR
    .float 0.70710678, 0.0         // BL
    .float 0.0, 0.70710678         // BR
    .float 0.70710678, 0.0         // SL
    .float 0.0, 0.70710678         // SR
    .float 0.5, 0.5                // centro tras
    .float 0.5, 0.5                // LFE
aac_c_third: .float 0.33333334
aac_clamp_hi: .float 32767.0
aac_clamp_lo: .float -32768.0
aac_cc_ftyp: .ascii "ftyp"
aac_cc_moov: .ascii "moov"
aac_cc_mdat: .ascii "mdat"
aac_cc_free: .ascii "free"
aac_cc_trak: .ascii "trak"
aac_cc_mdia: .ascii "mdia"
aac_cc_minf: .ascii "minf"
aac_cc_stbl: .ascii "stbl"
aac_cc_stsd: .ascii "stsd"
aac_cc_mp4a: .ascii "mp4a"
aac_cc_esds: .ascii "esds"
aac_cc_stsz: .ascii "stsz"
aac_cc_stsc: .ascii "stsc"
aac_cc_stco: .ascii "stco"
aac_cc_co64: .ascii "co64"
aac_cc_stts: .ascii "stts"
aac_cc_edts: .ascii "edts"
aac_cc_elst: .ascii "elst"
aac_cc_mdhd: .ascii "mdhd"
aac_cc_mvhd: .ascii "mvhd"
.align 2

.include "aac_tables.inc"

.section .data,"aw",@progbits
.align 2
md_aac_bitrate: .word 0
md_aac_duration_ms: .word 0
md_aac_error: .word 0
md_aac_frame_ch: .word 0
aac_sf_index: .word 4
aac_chan_config: .word 2
aac_rate: .word 44100
aac_random_state: .word 0x1f2e3d4c
aac_bs_pos: .word 0
aac_bs_len: .word 0
aac_bs_err: .word 0
aac_nch_decoded: .word 0
aac_pce_nch: .word 0
aac_frames_total: .word 0
aac_out_ch: .word 0
aac_adts_flen: .word 0
aac_adts_hdr: .word 0
aac_adts_rb: .word 0
aac_adts_sf: .word 0
aac_adts_chan: .word 0
aac_mp4_co64: .word 0
aac_mp4_size: .word 0
aac_skip_frames: .word 0
aac_limit_frames: .word 0
aac_mp4_timescale: .word 0
aac_mp4_duration: .word 0
aac_mp4_movie_ts: .word 0
aac_mp4_segment: .word 0
.align 3
aac_bs_base: .quad 0
aac_audio_bytes: .quad 0
aac_mp4_stsz: .quad 0
aac_mp4_stsc: .quad 0
aac_mp4_stco: .quad 0
aac_mp4_stts: .quad 0
aac_mp4_ptr: .quad 0

.section .bss,"aw",@nobits
.align 3
aac_chinfo: .space 8*64
aac_coef: .space 8*1024*4
aac_quant: .space 8*1024*4
aac_overlap: .space 8*1024*4
aac_sect: .space 8*8*64
aac_sf: .space 8*8*64*2
aac_msused: .space 8*64
aac_tns_nfilt: .space 8*8
aac_tns_filt: .space 8*8*3*4
aac_tns_coef: .space 8*8*3*12*4
aac_pce_cat: .space 128 // max. sintatico 93; validado <=8
aac_vals: .space 4*4
aac_lpc: .space 13*4
aac_lpc_tmp: .space 13*4
aac_fft_re: .space 2048*4
aac_fft_im: .space 2048*4
aac_imdct_out: .space 256*4
aac_synth_buf: .space 2048*4
aac_mix_l: .space 1024*4
aac_mix_r: .space 1024*4
aac_frame_buf: .space 1024*2*2

.section .text,"ax",@progbits
