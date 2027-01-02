// ============================================================
// H.264/AVC Constrained Baseline - filtro de desbloqueio
// (deblocking, seccao 8.7 da norma) em assembly AArch64 nosso.
// Frente B da v0.9 (ver docs/plano-h264.md 3.7 e a ABI interna
// em ~/workspace/h264-abi.md, seccao "Frente B").
//
// Filtro completo dentro do ciclo: forca de fronteira BS 0..4
// (intra/inter, coeficientes, referencia e vetor de movimento),
// tabelas alpha/beta/tc0 por QP com offsets de fatia, filtro
// forte (BS=4) e normal (BS=1..3), arestas verticais e
// horizontais, luma e chroma (estilo chroma: tc=tc0+1, sem
// filtrar p1/q1), disable_deblocking_filter_idc 0/1/2.
// Ordem da norma: por macrobloco em raster, arestas verticais
// da esquerda para a direita, depois horizontais de cima para
// baixo, sobre amostras ja filtradas dos MB anteriores.
//
// Estado consumido (definido UMA vez pelo nucleo, h264.S; este
// ficheiro nao define stubs porque o kernel e uma TU unica via
// .include em boot.S):
//   h264_cur_y/u/v   .quad  planos YUV420p da imagem atual
//   h264_mb_w/h      .word  dimensoes em macroblocos (teto da placa)
//   h264_stride_y/c  .word  strides dos planos (bytes)
//   h264_mv          i16[MB][16][2]  MV por bloco 4x4 (definido
//                    em h264_inter.S, quarto de pixel)
//   h264_ref_pic     i8[MB][16]  id unico da imagem de
//                    referencia por bloco 4x4, -1 intra/indisp.
//                    (definido em h264_inter.S)
// Estado proprio exportado (o nucleo preenche por MB):
//   h264_mb_info     16 bytes por MB, raster, max da placa:
//     +0  u8  tipo: 0=intra, 1=inter, 2=P_Skip, 3=indisponivel
//     +1  u8  QP luma (0..51)
//     +2  u8  QP chroma Cb (ja mapeado, 0..51)
//     +3  u8  QP chroma Cr (ja mapeado, 0..51)
//     +4  u16 slice_id (0xFFFF = indisponivel)
//     +6  u16 mascara de coeficientes luma codificados por
//             bloco 4x4 (bit by*4+bx, raster dentro do MB)
//     +8  u8  coeficientes chroma: bits 0..3 Cb, 4..7 Cr
//             (bit by*2+bx por bloco chroma 4x4)
//     +9  u8  disable_deblocking_filter_idc da fatia do MB
//     +10 i8  slice_alpha_c0_offset_div2 (-6..6)
//     +11 i8  slice_beta_offset_div2 (-6..6)
//     +12 u8  flags: bit0 transformada 8x8 (fora do baseline;
//             se posto, arestas internas luma a 4/12 nao sao
//             filtradas), bit1 I_PCM (informativo; BS intra)
//     +13..15 reservado (zero)
// Os offsets/disable usados numa aresta sao os do MB q (o MB a
// direita/abaixo da aresta), como manda a norma. BS chroma e
// o BS do segmento luma de 4 amostras correspondente (que
// cobre 2 amostras chroma): coeficientes/MV/referencia dos
// blocos luma 4x4 desse segmento, nao os coeficientes chroma
// (+8 fica informativo).
//
// Funcoes exportadas:
//   h264_deblock_frame: sem argumentos; filtra a imagem atual
//     no sitio. -> w0=0 ok, -1 dimensoes/ponteiros invalidos.
//   h264_deblock_bs: w0=mb_p, w1=bloco_p (0..15), w2=mb_q,
//     w3=bloco_q, w4=1 se aresta de MB, w5=0 luma/1 Cb/2 Cr
//     -> w0=BS 0..4 (0 se algum MB indisponivel).
//
// Desenvolvido por tiagoclc
// ============================================================

.ifdef H264_MAX_MB_W
.equ H264_DB_MAX_MB_W, H264_MAX_MB_W
.equ H264_DB_MAX_MB_H, H264_MAX_MB_H
.equ H264_DB_MAX_MBS, H264_MAX_MBS
.else
#ifndef PIOS_BOARD
#define PIOS_BOARD 3
#endif
#if PIOS_BOARD >= 4
.equ H264_DB_MAX_MB_W, 240
.equ H264_DB_MAX_MB_H, 135
.equ H264_DB_MAX_MBS, 32400
#else
.equ H264_DB_MAX_MB_W, 80
.equ H264_DB_MAX_MB_H, 45
.equ H264_DB_MAX_MBS, 3600
#endif
.endif

.section .text,"ax",@progbits
.globl h264_deblock_frame
.globl h264_deblock_bs

// ------------------------------------------------------------
// h264_deblock_bs: ver cabecalho. Preserva x19-x28.
// ------------------------------------------------------------
h264_deblock_bs:
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    add x10, x9, x2, lsl #4     // info_q
    add x9, x9, x0, lsl #4      // info_p
    ldrb w11, [x9]
    ldrb w12, [x10]
    cmp w11, #3
    b.eq .Lbs_zero
    cmp w12, #3
    b.eq .Lbs_zero
    cbz w11, .Lbs_intra
    cbz w12, .Lbs_intra
    // coded_block_flag do bloco luma 4x4, tambem nas
    // arestas chroma: o BS chroma e o BS do segmento luma
    // de 4 amostras (que cobre 2 amostras chroma), nao o
    // coeficiente chroma. w5 (plano) nao entra no BS.
    ldrh w13, [x9, #6]
    lsr w13, w13, w1
    tst w13, #1
    b.ne .Lbs_two
    ldrh w13, [x10, #6]
    lsr w13, w13, w3
    tst w13, #1
    b.ne .Lbs_two
.Lbs_mv:
    adrp x11, h264_ref_pic
    add x11, x11, :lo12:h264_ref_pic
    add x13, x11, x0, lsl #4
    ldrsb w13, [x13, x1]
    add x14, x11, x2, lsl #4
    ldrsb w14, [x14, x3]
    cmp w13, w14
    b.ne .Lbs_one
    adrp x11, h264_mv
    add x11, x11, :lo12:h264_mv
    add w13, w1, w0, lsl #4
    add x13, x11, x13, lsl #2   // 2 i16 por bloco
    add w14, w3, w2, lsl #4
    add x14, x11, x14, lsl #2
    ldrsh w15, [x13]
    ldrsh w16, [x14]
    sub w15, w15, w16
    cmp w15, #0
    cneg w15, w15, lt
    cmp w15, #4
    b.ge .Lbs_one
    ldrsh w15, [x13, #2]
    ldrsh w16, [x14, #2]
    sub w15, w15, w16
    cmp w15, #0
    cneg w15, w15, lt
    cmp w15, #4
    b.ge .Lbs_one
.Lbs_zero:
    mov w0, #0
    ret
.Lbs_intra:
    cmp w4, #0
    mov w0, #3
    mov w1, #4
    csel w0, w0, w1, eq
    ret
.Lbs_two:
    mov w0, #2
    ret
.Lbs_one:
    mov w0, #1
    ret

// ------------------------------------------------------------
// db_params (interno): w0=mb_p, w1=mb_q, w2=chroma (0/1/2),
// w3=BS -> w0=alpha, w1=beta, w2=tc0. Clobbers x0-x15.
// ------------------------------------------------------------
db_params:
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    add x10, x9, x0, lsl #4
    add x11, x9, x1, lsl #4
    add w12, w2, #1             // campo QP +1/+2/+3
    ldrb w13, [x10, x12]
    ldrb w14, [x11, x12]
    add w13, w13, w14
    add w13, w13, #1
    lsr w13, w13, #1            // QPav
    ldrsb w14, [x11, #10]
    add w14, w13, w14, lsl #1   // indexA
    cmp w14, #0
    csel w14, wzr, w14, lt
    cmp w14, #51
    mov w15, #51
    csel w14, w15, w14, gt
    ldrsb w15, [x11, #11]
    add w15, w13, w15, lsl #1   // indexB
    cmp w15, #0
    csel w15, wzr, w15, lt
    cmp w15, #51
    mov w12, #51
    csel w15, w12, w15, gt
    adrp x12, db_alpha
    add x12, x12, :lo12:db_alpha
    ldrb w0, [x12, x14]
    adrp x12, db_beta
    add x12, x12, :lo12:db_beta
    ldrb w1, [x12, x15]
    cmp w3, #4
    b.ge .Lpar_tc0_zero
    sub w13, w3, #1
    mov w15, #52
    madd w13, w13, w15, w14
    adrp x12, db_tc0
    add x12, x12, :lo12:db_tc0
    ldrb w2, [x12, x13]
    ret
.Lpar_tc0_zero:
    mov w2, #0
    ret

// ------------------------------------------------------------
// db_edge (interno): filtra 4 amostras ao longo de um segmento.
//   x0=ptr q0 da 1a amostra, x1=passo ao longo (bytes c/ sinal),
//   x2=passo atraves (bytes c/ sinal), w3=BS, w4=alpha,
//   w5=beta, w6=tc0, w7=estilo chroma (0/1), w8=n amostras
//   ao longo (4 luma, 2 chroma). Preserva x19-x28.
// Amostras originais: p3=w8 p2=w9 p1=w10 p0=w11 q0=w12 q1=w13
// q2=w14 q3=w15. Finais: p1'=w0 q1'=w1 p0'=w2 q0'=w3 p2'=w4
// q2'=w5. Temporarios w6,w7,w16,w17,w28.
// ------------------------------------------------------------
db_edge:
    stp x19, x20, [sp, #-80]!
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov w22, w3                 // BS
    mov w23, w4                 // alpha
    mov w24, w5                 // beta
    mov w25, w6                 // tc0
    mov w26, w7                 // chroma
    mov w27, w8                 // n amostras
.Ledge_loop:
    neg x16, x21
    ldrb w11, [x19, x16]        // p0
    add x16, x16, x16
    ldrb w10, [x19, x16]        // p1
    sub x16, x16, x21
    ldrb w9, [x19, x16]         // p2
    sub x16, x16, x21
    ldrb w8, [x19, x16]         // p3
    ldrb w12, [x19]             // q0
    ldrb w13, [x19, x21]        // q1
    add x16, x21, x21
    ldrb w14, [x19, x16]        // q2
    add x16, x16, x21
    ldrb w15, [x19, x16]        // q3
    sub w16, w11, w12
    cmp w16, #0
    cneg w16, w16, lt
    cmp w16, w23
    b.ge .Ledge_next
    sub w16, w10, w11
    cmp w16, #0
    cneg w16, w16, lt
    cmp w16, w24
    b.ge .Ledge_next
    sub w16, w13, w12
    cmp w16, #0
    cneg w16, w16, lt
    cmp w16, w24
    b.ge .Ledge_next
    cmp w22, #4
    b.eq .Ledge_strong
    // ---- normal BS 1..3 ----
    sub w16, w9, w11            // ap
    cmp w16, #0
    cneg w16, w16, lt
    sub w17, w14, w12           // aq
    cmp w17, #0
    cneg w17, w17, lt
    mov w0, w10                 // p1' = p1
    mov w1, w13                 // q1' = q1
    cbnz w26, .Ledge_chroma_tc
    mov w28, w25                // tc = tc0 + (ap<beta)+(aq<beta)
    cmp w16, w24
    b.ge 1f
    add w28, w28, #1
1:  cmp w17, w24
    b.ge 2f
    add w28, w28, #1
2:  cmp w16, w24
    b.ge .Ledge_q1f
    add w6, w11, w12
    add w6, w6, #1
    lsr w6, w6, #1
    add w6, w6, w9
    sub w6, w6, w10, lsl #1
    asr w6, w6, #1
    cmp w6, w25
    csel w6, w25, w6, gt
    neg w7, w25
    cmp w6, w7
    csel w6, w7, w6, lt
    add w0, w10, w6
.Ledge_q1f:
    cmp w17, w24
    b.ge .Ledge_delta
    add w6, w11, w12
    add w6, w6, #1
    lsr w6, w6, #1
    add w6, w6, w14
    sub w6, w6, w13, lsl #1
    asr w6, w6, #1
    cmp w6, w25
    csel w6, w25, w6, gt
    neg w7, w25
    cmp w6, w7
    csel w6, w7, w6, lt
    add w1, w13, w6
    b .Ledge_delta
.Ledge_chroma_tc:
    add w28, w25, #1            // tc = tc0+1, p1/q1 intactos
.Ledge_delta:
    sub w6, w12, w11
    lsl w6, w6, #2
    sub w7, w10, w13
    add w6, w6, w7
    add w6, w6, #4
    asr w6, w6, #3              // delta sem clip
    cmp w6, w28
    csel w6, w28, w6, gt
    neg w7, w28
    cmp w6, w7
    csel w6, w7, w6, lt
    add w2, w11, w6             // p0' clip1
    cmp w2, #0
    csel w2, wzr, w2, lt
    cmp w2, #255
    mov w7, #255
    csel w2, w7, w2, gt
    sub w3, w12, w6             // q0' clip1
    cmp w3, #0
    csel w3, wzr, w3, lt
    cmp w3, #255
    mov w7, #255
    csel w3, w7, w3, gt
    // guardar p1',p0',q0',q1'
    neg x16, x21
    strb w2, [x19, x16]
    add x16, x16, x16
    strb w0, [x19, x16]
    strb w3, [x19]
    strb w1, [x19, x21]
    b .Ledge_next
.Ledge_strong:
    cbnz w26, .Ledge_strong_chroma
    sub w16, w11, w12
    cmp w16, #0
    cneg w16, w16, lt
    lsr w6, w23, #2
    add w6, w6, #2              // (alpha>>2)+2
    cmp w16, w6
    b.ge .Ledge_strong_weak
    // Norma 8.7.2.4: mesmo com |p0-q0| pequeno, cada lado so
    // recebe o filtro forte (p2/p1/p0 resp. q2/q1/q0) se
    // ap=|p2-p0|<beta (resp. aq=|q2-q0|<beta); senao so o
    // p0/q0 fraco desse lado. (Faltava: forte sempre.)
    sub w16, w9, w11            // ap
    cmp w16, #0
    cneg w16, w16, lt
    sub w17, w14, w12           // aq
    cmp w17, #0
    cneg w17, w17, lt
    cmp w16, w24
    b.ge .Lstrong_p_weak
    // p0'=(p2+2p1+2p0+2q0+q1+4)>>3
    add w2, w9, w10, lsl #1
    add w2, w2, w11, lsl #1
    add w2, w2, w12, lsl #1
    add w2, w2, w13
    add w2, w2, #4
    lsr w2, w2, #3
    // p1'=(p2+p1+p0+q0+2)>>2
    add w0, w9, w10
    add w0, w0, w11
    add w0, w0, w12
    add w0, w0, #2
    lsr w0, w0, #2
    // p2'=(2p3+3p2+p1+p0+q0+4)>>3
    add w4, w9, w9, lsl #1
    add w4, w4, w8, lsl #1
    add w4, w4, w10
    add w4, w4, w11
    add w4, w4, w12
    add w4, w4, #4
    lsr w4, w4, #3
    neg x16, x21
    strb w2, [x19, x16]         // p0'
    add x16, x16, x16
    strb w0, [x19, x16]         // p1'
    sub x16, x16, x21
    strb w4, [x19, x16]         // p2'
    b .Lstrong_q
.Lstrong_p_weak:
    // p0'=(2p1+p0+q1+2)>>2
    add w2, w11, w10, lsl #1
    add w2, w2, w13
    add w2, w2, #2
    lsr w2, w2, #2
    neg x16, x21
    strb w2, [x19, x16]         // p0'
.Lstrong_q:
    cmp w17, w24
    b.ge .Lstrong_q_weak
    // q0'=(q2+2q1+2q0+2p0+p1+4)>>3
    add w3, w14, w13, lsl #1
    add w3, w3, w12, lsl #1
    add w3, w3, w11, lsl #1
    add w3, w3, w10
    add w3, w3, #4
    lsr w3, w3, #3
    // q1'=(q2+q1+q0+p0+2)>>2
    add w1, w14, w13
    add w1, w1, w12
    add w1, w1, w11
    add w1, w1, #2
    lsr w1, w1, #2
    // q2'=(2q3+3q2+q1+q0+p0+4)>>3
    add w5, w14, w14, lsl #1
    add w5, w5, w15, lsl #1
    add w5, w5, w13
    add w5, w5, w12
    add w5, w5, w11
    add w5, w5, #4
    lsr w5, w5, #3
    strb w3, [x19]              // q0'
    strb w1, [x19, x21]         // q1'
    add x16, x21, x21
    strb w5, [x19, x16]         // q2'
    b .Ledge_next
.Lstrong_q_weak:
    // q0'=(2q1+q0+p1+2)>>2
    add w3, w12, w13, lsl #1
    add w3, w3, w10
    add w3, w3, #2
    lsr w3, w3, #2
    strb w3, [x19]              // q0'
    b .Ledge_next
.Ledge_strong_weak:
.Ledge_strong_chroma:
    // p0'=(2p1+p0+q1+2)>>2 ; q0'=(2q1+q0+p1+2)>>2
    add w2, w11, w10, lsl #1
    add w2, w2, w13
    add w2, w2, #2
    lsr w2, w2, #2
    add w3, w12, w13, lsl #1
    add w3, w3, w10
    add w3, w3, #2
    lsr w3, w3, #2
    neg x16, x21
    strb w2, [x19, x16]
    strb w3, [x19]
.Ledge_next:
    add x19, x19, x20
    subs w27, w27, #1
    b.ne .Ledge_loop
    ldp x27, x28, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// h264_deblock_frame
// Registos: x19=mb_w x20=mb_h x21=stride_y x22=stride_c
// x23=cur_y x24=cur_u x25=cur_v x26=mb_x x27=mb_y x28=mb_idx
// Locais (x29=sp): +96 orient +100 edge_pos +104 mb_p
// +108 p_cr (coluna/linha bloco p) +112 q_cr +116 seg
// +120 plane +124 bs +128 alpha +132 beta +136 tc0
// +140 bs[4] +156 bs_valid +160 mascaras +168 ptrs BS
// ------------------------------------------------------------
h264_deblock_frame:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    adrp x9, h264_mb_w
    add x9, x9, :lo12:h264_mb_w
    ldr w19, [x9]
    adrp x9, h264_mb_h
    add x9, x9, :lo12:h264_mb_h
    ldr w20, [x9]
    adrp x9, h264_stride_y
    add x9, x9, :lo12:h264_stride_y
    ldr w21, [x9]
    adrp x9, h264_stride_c
    add x9, x9, :lo12:h264_stride_c
    ldr w22, [x9]
    adrp x9, h264_cur_y
    add x9, x9, :lo12:h264_cur_y
    ldr x23, [x9]
    adrp x9, h264_cur_u
    add x9, x9, :lo12:h264_cur_u
    ldr x24, [x9]
    adrp x9, h264_cur_v
    add x9, x9, :lo12:h264_cur_v
    ldr x25, [x9]
    cmp w19, #1
    b.lt .Lframe_err
    cmp w19, #H264_DB_MAX_MB_W
    b.gt .Lframe_err
    cmp w20, #1
    b.lt .Lframe_err
    cmp w20, #H264_DB_MAX_MB_H
    b.gt .Lframe_err
    mul w9, w19, w20
    mov w10, #H264_DB_MAX_MBS
    cmp w9, w10
    b.gt .Lframe_err
    cbz x23, .Lframe_err
    cbz x24, .Lframe_err
    cbz x25, .Lframe_err
    lsl w9, w19, #4
    cmp w21, w9
    b.lt .Lframe_err
    lsl w9, w19, #3
    cmp w22, w9
    b.lt .Lframe_err
    mov x27, #0                 // mb_y
.Lframe_mby:
    mov x26, #0                 // mb_x
.Lframe_mbx:
    madd x28, x27, x19, x26     // mb_idx
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    add x9, x9, x28, lsl #4     // info_q
    ldrb w10, [x9]
    cmp w10, #3
    b.eq .Lframe_next_mb
    ldrb w10, [x9, #9]
    cmp w10, #1
    b.eq .Lframe_next_mb        // disable idc=1
    str wzr, [x29, #96]         // orient=0 vertical
.Lframe_orient:
    str wzr, [x29, #100]        // edge_pos=0
.Lframe_edge:
    ldr w10, [x29, #100]
    cbnz w10, .Lframe_inner
    // aresta de MB
    ldr w11, [x29, #96]
    cbnz w11, .Lframe_top
    cbz x26, .Lframe_next_edge  // fronteira esquerda da imagem
    sub x12, x28, #1            // mb_p
    mov w13, #3                 // p_cr
    mov w14, #0                 // q_cr
    b .Lframe_have_p
.Lframe_top:
    cbz x27, .Lframe_next_edge
    sub x12, x28, x19
    mov w13, #3
    mov w14, #0
    b .Lframe_have_p
.Lframe_inner:
    mov x12, x28
    lsr w14, w10, #2            // q_cr = edge_pos/4
    sub w13, w14, #1            // p_cr
.Lframe_have_p:
    str w12, [x29, #104]
    str w13, [x29, #108]
    str w14, [x29, #112]
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    add x10, x9, x12, lsl #4    // info_p
    add x11, x9, x28, lsl #4    // info_q
    ldrb w15, [x10]
    cmp w15, #3
    b.eq .Lframe_next_edge
    ldr w10, [x29, #100]
    cbnz w10, .Lframe_planes
    ldrb w15, [x11, #9]
    cmp w15, #2
    b.ne .Lframe_planes
    // disable=2: nao filtrar aresta entre fatias diferentes
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    ldr w12, [x29, #104]
    add x10, x9, x12, lsl #4
    ldrh w15, [x10, #4]
    add x11, x9, x28, lsl #4
    ldrh w16, [x11, #4]
    cmp w15, w16
    b.eq .Lframe_planes
    b .Lframe_next_edge
.Lframe_planes:
    str wzr, [x29, #156]        // bs_valid=0 (nova aresta)
    // luma, salvo transformada 8x8 nas arestas internas 4/12
    ldr w10, [x29, #100]
    cmp w10, #4
    b.eq .Lframe_check_t8
    cmp w10, #12
    b.ne .Lframe_luma
.Lframe_check_t8:
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    add x11, x9, x28, lsl #4
    ldrb w15, [x11, #12]
    tst w15, #1
    b.ne .Lframe_chroma
.Lframe_luma:
    mov w0, #0
    bl db_plane
.Lframe_chroma:
    ldr w10, [x29, #100]
    cmp w10, #0
    b.eq .Lframe_chroma_check
    cmp w10, #8
    b.ne .Lframe_next_edge
.Lframe_chroma_check:
    // BS luma todos zero => chroma da aresta tambem zero
    ldr w10, [x29, #156]
    cbz w10, .Lframe_do_chroma
    ldr w10, [x29, #200]
    cbnz w10, .Lframe_next_edge
.Lframe_do_chroma:
    mov w0, #1
    bl db_plane
    mov w0, #2
    bl db_plane
.Lframe_next_edge:
    ldr w10, [x29, #100]
    add w10, w10, #4
    str w10, [x29, #100]
    cmp w10, #16
    b.lt .Lframe_edge
    ldr w10, [x29, #96]
    add w10, w10, #1
    str w10, [x29, #96]
    cmp w10, #2
    b.lt .Lframe_orient
.Lframe_next_mb:
    add x26, x26, #1
    cmp x26, x19
    b.lt .Lframe_mbx
    add x27, x27, #1
    cmp x27, x20
    b.lt .Lframe_mby
    mov w0, #0
    b .Lframe_out
.Lframe_err:
    mov w0, #-1
.Lframe_out:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// ------------------------------------------------------------
// NEON (fase 6): filtro de aresta inteira (16 amostras luma,
// 8 chroma) quando os 4 segmentos tem o mesmo BS (alpha/
// beta/tc0 iguais para a aresta toda). Mesma aritmetica da
// norma que db_edge escalar, bit a bit: condicoes alpha/beta
// por mascara, delta com clip a tc, p1/q1 com clip a tc0,
// forte BS=4 com seleccao por lado (ap/aq<beta) e chroma
// com tc=tc0+1 sem tocar p1/q1. Segmentos com BS diferentes
// continuam no caminho escalar por segmento.
// ------------------------------------------------------------

// db_cond: v16=mascara de condicoes (|p0-q0|<alpha,
// |p1-p0|<beta, |q1-q0|<beta), v24=|p0-q0|.
// Entradas v0..v7=p3..q3 (8h), v20=alpha, v21=beta.
.macro db_cond
    sub v24.8h, v3.8h, v4.8h
    abs v24.8h, v24.8h
    cmlt v16.8h, v24.8h, v20.8h
    sub v17.8h, v2.8h, v3.8h
    abs v17.8h, v17.8h
    cmlt v17.8h, v17.8h, v21.8h
    and v16.16b, v16.16b, v17.16b
    sub v17.8h, v5.8h, v4.8h
    abs v17.8h, v17.8h
    cmlt v17.8h, v17.8h, v21.8h
    and v16.16b, v16.16b, v17.16b
.endm

// Amostras originais s16 -> bytes em v0..v7.
.macro db_orig_bytes
    xtn v0.8b, v0.8h
    xtn v1.8b, v1.8h
    xtn v2.8b, v2.8h
    xtn v3.8b, v3.8h
    xtn v4.8b, v4.8h
    xtn v5.8b, v5.8h
    xtn v6.8b, v6.8h
    xtn v7.8b, v7.8h
.endm

// db_blend mascara, candidato, original: original =
// mascara ? candidato : original (bytes).
.macro db_blend m, c, o
    xtn v\m\().8b, v\m\().8h
    bsl v\m\().8b, v\c\().8b, v\o\().8b
    mov v\o\().8b, v\m\().8b
.endm

// Delta normal com clip a v19 (tc) -> v23. Clobbers v24.
.macro db_delta
    sub v23.8h, v4.8h, v3.8h
    shl v23.8h, v23.8h, #2
    sub v24.8h, v2.8h, v5.8h
    add v23.8h, v23.8h, v24.8h
    movi v24.8h, #4
    add v23.8h, v23.8h, v24.8h
    sshr v23.8h, v23.8h, #3
    smin v23.8h, v23.8h, v19.8h
    neg v19.8h, v19.8h
    smax v23.8h, v23.8h, v19.8h
.endm

// db_filter_neon (interno): v0..v7 = p3..q3 em 8h ->
// v0..v7 bytes filtrados. w2=BS, w6=chroma (0/1),
// w10=alpha, w11=beta, w12=tc0. Preserva registos GP
// excepto w13; clobbers v16-v31.
db_filter_neon:
    dup v20.8h, w10
    dup v21.8h, w11
    dup v22.8h, w12
    cbnz w6, .Ldf_chroma
    cmp w2, #4
    b.eq .Ldf_strong
    // ---- normal luma BS 1..3 ----
    db_cond
    sub v17.8h, v1.8h, v3.8h
    abs v17.8h, v17.8h
    cmlt v17.8h, v17.8h, v21.8h    // ap<beta
    sub v18.8h, v6.8h, v4.8h
    abs v18.8h, v18.8h
    cmlt v18.8h, v18.8h, v21.8h    // aq<beta
    sub v19.8h, v22.8h, v17.8h
    sub v19.8h, v19.8h, v18.8h     // tc=tc0+(ap<beta)+(aq<beta)
    db_delta
    add v24.8h, v3.8h, v23.8h
    sqxtun v24.8b, v24.8h          // p0'
    sub v25.8h, v4.8h, v23.8h
    sqxtun v25.8b, v25.8h          // q0'
    add v26.8h, v3.8h, v4.8h
    movi v27.8h, #1
    add v26.8h, v26.8h, v27.8h
    sshr v26.8h, v26.8h, #1
    add v26.8h, v26.8h, v1.8h
    sub v26.8h, v26.8h, v2.8h
    sub v26.8h, v26.8h, v2.8h
    sshr v26.8h, v26.8h, #1
    smin v26.8h, v26.8h, v22.8h
    neg v27.8h, v22.8h
    smax v26.8h, v26.8h, v27.8h
    add v26.8h, v26.8h, v2.8h
    sqxtun v26.8b, v26.8h          // p1'
    add v19.8h, v3.8h, v4.8h
    movi v27.8h, #1
    add v19.8h, v19.8h, v27.8h
    sshr v19.8h, v19.8h, #1
    add v19.8h, v19.8h, v6.8h
    sub v19.8h, v19.8h, v5.8h
    sub v19.8h, v19.8h, v5.8h
    sshr v19.8h, v19.8h, #1
    smin v19.8h, v19.8h, v22.8h
    neg v27.8h, v22.8h
    smax v19.8h, v19.8h, v27.8h
    add v19.8h, v19.8h, v5.8h
    sqxtun v19.8b, v19.8h          // q1'
    and v17.16b, v17.16b, v16.16b
    and v18.16b, v18.16b, v16.16b
    mov v27.16b, v16.16b
    db_orig_bytes
    db_blend 16, 24, 3
    db_blend 27, 25, 4
    db_blend 17, 26, 2
    db_blend 18, 19, 5
    ret
.Ldf_strong:
    // ---- forte luma BS=4 ----
    db_cond
    lsr w13, w10, #2
    add w13, w13, #2
    dup v23.8h, w13
    cmlt v24.8h, v24.8h, v23.8h    // |p0-q0|<(alpha>>2)+2
    sub v17.8h, v1.8h, v3.8h
    abs v17.8h, v17.8h
    cmlt v17.8h, v17.8h, v21.8h    // ap<beta
    sub v18.8h, v6.8h, v4.8h
    abs v18.8h, v18.8h
    cmlt v18.8h, v18.8h, v21.8h    // aq<beta
    and v17.16b, v17.16b, v16.16b
    and v17.16b, v17.16b, v24.16b  // lado p forte
    and v18.16b, v18.16b, v16.16b
    and v18.16b, v18.16b, v24.16b  // lado q forte
    mov v19.16b, v17.16b
    mov v23.16b, v18.16b
    mov v24.16b, v17.16b
    mov v27.16b, v18.16b
    // p0 fraco -> v25, forte -> v26, seleccao em v25
    add v25.8h, v2.8h, v2.8h
    add v25.8h, v25.8h, v3.8h
    add v25.8h, v25.8h, v5.8h
    movi v26.8h, #2
    add v25.8h, v25.8h, v26.8h
    sshr v25.8h, v25.8h, #2
    sqxtun v25.8b, v25.8h
    add v26.8h, v2.8h, v2.8h
    add v26.8h, v26.8h, v3.8h
    add v26.8h, v26.8h, v3.8h
    add v26.8h, v26.8h, v4.8h
    add v26.8h, v26.8h, v4.8h
    add v26.8h, v26.8h, v1.8h
    add v26.8h, v26.8h, v5.8h
    movi v28.8h, #4
    add v26.8h, v26.8h, v28.8h
    sshr v26.8h, v26.8h, #3
    sqxtun v26.8b, v26.8h
    db_blend 17, 26, 25
    // q0 fraco -> v26, forte -> v28, seleccao em v26
    add v26.8h, v5.8h, v5.8h
    add v26.8h, v26.8h, v4.8h
    add v26.8h, v26.8h, v2.8h
    movi v28.8h, #2
    add v26.8h, v26.8h, v28.8h
    sshr v26.8h, v26.8h, #2
    sqxtun v26.8b, v26.8h
    add v28.8h, v5.8h, v5.8h
    add v28.8h, v28.8h, v4.8h
    add v28.8h, v28.8h, v4.8h
    add v28.8h, v28.8h, v3.8h
    add v28.8h, v28.8h, v3.8h
    add v28.8h, v28.8h, v6.8h
    add v28.8h, v28.8h, v2.8h
    movi v29.8h, #4
    add v28.8h, v28.8h, v29.8h
    sshr v28.8h, v28.8h, #3
    sqxtun v28.8b, v28.8h
    db_blend 18, 28, 26
    // p1'/q1'/p2'/q2' fortes -> v28/v29/v30/v31
    add v28.8h, v1.8h, v2.8h
    add v28.8h, v28.8h, v3.8h
    add v28.8h, v28.8h, v4.8h
    movi v29.8h, #2
    add v28.8h, v28.8h, v29.8h
    sshr v28.8h, v28.8h, #2
    sqxtun v28.8b, v28.8h
    add v29.8h, v6.8h, v5.8h
    add v29.8h, v29.8h, v4.8h
    add v29.8h, v29.8h, v3.8h
    movi v30.8h, #2
    add v29.8h, v29.8h, v30.8h
    sshr v29.8h, v29.8h, #2
    sqxtun v29.8b, v29.8h
    add v30.8h, v0.8h, v0.8h
    add v30.8h, v30.8h, v1.8h
    add v30.8h, v30.8h, v1.8h
    add v30.8h, v30.8h, v1.8h
    add v30.8h, v30.8h, v2.8h
    add v30.8h, v30.8h, v3.8h
    add v30.8h, v30.8h, v4.8h
    movi v31.8h, #4
    add v30.8h, v30.8h, v31.8h
    sshr v30.8h, v30.8h, #3
    sqxtun v30.8b, v30.8h
    add v31.8h, v7.8h, v7.8h
    add v31.8h, v31.8h, v6.8h
    add v31.8h, v31.8h, v6.8h
    add v31.8h, v31.8h, v6.8h
    add v31.8h, v31.8h, v5.8h
    add v31.8h, v31.8h, v4.8h
    add v31.8h, v31.8h, v3.8h
    movi v17.8h, #4
    add v31.8h, v31.8h, v17.8h
    sshr v31.8h, v31.8h, #3
    sqxtun v31.8b, v31.8h
    db_orig_bytes
    mov v17.16b, v16.16b
    db_blend 16, 25, 3
    db_blend 17, 26, 4
    db_blend 19, 28, 2
    db_blend 23, 29, 5
    db_blend 24, 30, 1
    db_blend 27, 31, 6
    ret
.Ldf_chroma:
    cmp w2, #4
    b.eq .Ldf_chroma_strong
    // ---- chroma normal: tc=tc0+1, p1/q1 intactos ----
    movi v23.8h, #1
    add v19.8h, v22.8h, v23.8h     // tc
    db_cond
    db_delta
    add v24.8h, v3.8h, v23.8h
    sqxtun v24.8b, v24.8h
    sub v25.8h, v4.8h, v23.8h
    sqxtun v25.8b, v25.8h
    mov v27.16b, v16.16b
    db_orig_bytes
    db_blend 16, 24, 3
    db_blend 27, 25, 4
    ret
.Ldf_chroma_strong:
    // ---- chroma BS=4: so p0/q0 fracos ----
    db_cond
    add v25.8h, v2.8h, v2.8h
    add v25.8h, v25.8h, v3.8h
    add v25.8h, v25.8h, v5.8h
    movi v26.8h, #2
    add v25.8h, v25.8h, v26.8h
    sshr v25.8h, v25.8h, #2
    sqxtun v25.8b, v25.8h
    add v26.8h, v5.8h, v5.8h
    add v26.8h, v26.8h, v2.8h
    add v26.8h, v26.8h, v4.8h
    movi v27.8h, #2
    add v26.8h, v26.8h, v27.8h
    sshr v26.8h, v26.8h, #2
    sqxtun v26.8b, v26.8h
    mov v27.16b, v16.16b
    db_orig_bytes
    db_blend 16, 25, 3
    db_blend 27, 26, 4
    ret

// Transposta 8x8 de bytes: v0..v7 linhas -> v0..v7
// colunas (e o inverso). Clobbers v16-v23.
.macro db_transpose8
    trn1 v16.8b, v0.8b, v1.8b
    trn2 v17.8b, v0.8b, v1.8b
    trn1 v18.8b, v2.8b, v3.8b
    trn2 v19.8b, v2.8b, v3.8b
    trn1 v20.8b, v4.8b, v5.8b
    trn2 v21.8b, v4.8b, v5.8b
    trn1 v22.8b, v6.8b, v7.8b
    trn2 v23.8b, v6.8b, v7.8b
    trn1 v0.4h, v16.4h, v18.4h
    trn2 v1.4h, v16.4h, v18.4h
    trn1 v2.4h, v17.4h, v19.4h
    trn2 v3.4h, v17.4h, v19.4h
    trn1 v4.4h, v20.4h, v22.4h
    trn2 v5.4h, v20.4h, v22.4h
    trn1 v6.4h, v21.4h, v23.4h
    trn2 v7.4h, v21.4h, v23.4h
    trn1 v16.2s, v0.2s, v4.2s
    trn2 v17.2s, v0.2s, v4.2s
    trn1 v18.2s, v1.2s, v5.2s
    trn2 v19.2s, v1.2s, v5.2s
    trn1 v20.2s, v2.2s, v6.2s
    trn2 v21.2s, v2.2s, v6.2s
    trn1 v22.2s, v3.2s, v7.2s
    trn2 v23.2s, v3.2s, v7.2s
    mov v0.8b, v16.8b
    mov v1.8b, v20.8b
    mov v2.8b, v18.8b
    mov v3.8b, v22.8b
    mov v4.8b, v17.8b
    mov v5.8b, v21.8b
    mov v6.8b, v19.8b
    mov v7.8b, v23.8b
.endm

// db_edge_neon (interno): aresta inteira.
//   x0=ptr q0 da 1a amostra, x1=stride do plano, w2=BS,
//   w3=alpha, w4=beta, w5=tc0, w6=chroma (0/1),
//   w7=orient (0 vertical, 1 horizontal), w8=n amostras
//   ao longo (16 luma, 8 chroma). Preserva x19-x28.
db_edge_neon:
    str x30, [sp, #-16]!
    mov w10, w3
    mov w11, w4
    mov w12, w5
    mov w9, #0                  // deslocamento ao longo
.Lden_half:
    cmp w9, w8
    b.ge .Lden_done
    cbz w7, .Lden_v
    // horizontal: linhas p3..q3 contiguas
    add x14, x0, x9
    sub x15, x14, x1, lsl #2
    ldr d0, [x15]
    add x15, x15, x1
    ldr d1, [x15]
    add x15, x15, x1
    ldr d2, [x15]
    add x15, x15, x1
    ldr d3, [x15]
    add x15, x15, x1
    ldr d4, [x15]
    add x15, x15, x1
    ldr d5, [x15]
    add x15, x15, x1
    ldr d6, [x15]
    add x15, x15, x1
    ldr d7, [x15]
    uxtl v0.8h, v0.8b
    uxtl v1.8h, v1.8b
    uxtl v2.8h, v2.8b
    uxtl v3.8h, v3.8b
    uxtl v4.8h, v4.8b
    uxtl v5.8h, v5.8b
    uxtl v6.8h, v6.8b
    uxtl v7.8h, v7.8b
    bl db_filter_neon
    cbnz w6, .Lden_h_chroma
    sub x15, x14, x1, lsl #1
    sub x15, x15, x1            // linha p2
    str d1, [x15]
    add x15, x15, x1
    str d2, [x15]
    add x15, x15, x1
    str d3, [x15]
    add x15, x15, x1
    str d4, [x15]
    add x15, x15, x1
    str d5, [x15]
    add x15, x15, x1
    str d6, [x15]
    b .Lden_next
.Lden_h_chroma:
    sub x15, x14, x1
    str d3, [x15]
    str d4, [x14]
    b .Lden_next
.Lden_v:
    // vertical: 8 linhas x colunas p3..q3, transposta
    madd x14, x9, x1, x0
    sub x15, x14, #4
    ldr d0, [x15]
    add x15, x15, x1
    ldr d1, [x15]
    add x15, x15, x1
    ldr d2, [x15]
    add x15, x15, x1
    ldr d3, [x15]
    add x15, x15, x1
    ldr d4, [x15]
    add x15, x15, x1
    ldr d5, [x15]
    add x15, x15, x1
    ldr d6, [x15]
    add x15, x15, x1
    ldr d7, [x15]
    db_transpose8
    uxtl v0.8h, v0.8b
    uxtl v1.8h, v1.8b
    uxtl v2.8h, v2.8b
    uxtl v3.8h, v3.8b
    uxtl v4.8h, v4.8b
    uxtl v5.8h, v5.8b
    uxtl v6.8h, v6.8b
    uxtl v7.8h, v7.8b
    bl db_filter_neon
    db_transpose8
    sub x15, x14, #4
    str d0, [x15]
    add x15, x15, x1
    str d1, [x15]
    add x15, x15, x1
    str d2, [x15]
    add x15, x15, x1
    str d3, [x15]
    add x15, x15, x1
    str d4, [x15]
    add x15, x15, x1
    str d5, [x15]
    add x15, x15, x1
    str d6, [x15]
    add x15, x15, x1
    str d7, [x15]
.Lden_next:
    add w9, w9, #8
    b .Lden_half
.Lden_done:
    ldr x30, [sp], #16
    ret


// ------------------------------------------------------------
// db_plane (interno): w0=plano (0 luma, 1 Cb, 2 Cr). Usa os
// locais do frame de h264_deblock_frame (x29) e x19-x28 so
// para leitura. Preserva x19-x28.
// Fase 6: BS dos 4 segmentos primeiro; se forem todos
// iguais (e nao nulos), filtra a aresta inteira em NEON
// (db_edge_neon); senao caminho escalar por segmento.
// ------------------------------------------------------------
db_plane:
    str x30, [sp, #-16]!
    // x29 continua a apontar para o frame do chamador.
    str w0, [x29, #120]
    ldr w9, [x29, #156]         // bs_valid (cache da aresta)
    cbnz w9, .Lplane_bs_done
    // BS dos 4 segmentos, inline (fase 6): tipos/mascaras
    // uma vez; intra => BS uniforme 4/3 sem trabalho por
    // segmento. Resultado em +140..+152, cache p/ chroma.
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    ldr w10, [x29, #104]        // mb_p
    add x13, x9, x10, lsl #4    // info_p
    add x14, x9, x28, lsl #4    // info_q
    ldrb w15, [x13]
    ldrb w16, [x14]
    cbz w15, .Lplane_bs_intra
    cbz w16, .Lplane_bs_intra
    ldrh w15, [x13, #6]
    str w15, [x29, #160]        // mascara coeficientes p
    ldrh w16, [x14, #6]
    str w16, [x29, #164]        // mascara q
    adrp x9, h264_ref_pic
    add x9, x9, :lo12:h264_ref_pic
    ldr w10, [x29, #104]
    add x13, x9, x10, lsl #4
    str x13, [x29, #168]        // ref_pic p
    add x14, x9, x28, lsl #4
    str x14, [x29, #176]        // ref_pic q
    adrp x9, h264_mv
    add x9, x9, :lo12:h264_mv
    add x13, x9, x10, lsl #6
    str x13, [x29, #184]        // mv p
    add x14, x9, x28, lsl #6
    str x14, [x29, #192]        // mv q
    str wzr, [x29, #116]        // seg=0
.Lplane_bs_loop:
    ldr w11, [x29, #116]
    cmp w11, #4
    b.ge .Lplane_bs_store_done
    ldr w12, [x29, #96]         // orient
    ldr w13, [x29, #108]        // p_cr
    ldr w14, [x29, #112]        // q_cr
    cbz w12, .Lplane_bs_v
    lsl w1, w13, #2
    add w1, w1, w11             // bloco p
    lsl w3, w14, #2
    add w3, w3, w11             // bloco q
    b .Lplane_bs_seg
.Lplane_bs_v:
    lsl w1, w11, #2
    add w1, w1, w13
    lsl w3, w11, #2
    add w3, w3, w14
.Lplane_bs_seg:
    ldr w9, [x29, #160]
    lsr w9, w9, w1
    tst w9, #1
    b.ne .Lplane_bs_two
    ldr w9, [x29, #164]
    lsr w9, w9, w3
    tst w9, #1
    b.ne .Lplane_bs_two
    ldr x9, [x29, #168]
    ldrsb w9, [x9, x1]
    ldr x10, [x29, #176]
    ldrsb w10, [x10, x3]
    cmp w9, w10
    b.ne .Lplane_bs_one
    ldr x9, [x29, #184]
    add x9, x9, x1, lsl #2
    ldr x10, [x29, #192]
    add x10, x10, x3, lsl #2
    ldrsh w11, [x9]
    ldrsh w12, [x10]
    sub w11, w11, w12
    cmp w11, #0
    cneg w11, w11, lt
    cmp w11, #4
    b.ge .Lplane_bs_one
    ldrsh w11, [x9, #2]
    ldrsh w12, [x10, #2]
    sub w11, w11, w12
    cmp w11, #0
    cneg w11, w11, lt
    cmp w11, #4
    b.ge .Lplane_bs_one
    mov w0, #0
    b .Lplane_bs_store
.Lplane_bs_two:
    mov w0, #2
    b .Lplane_bs_store
.Lplane_bs_one:
    mov w0, #1
.Lplane_bs_store:
    add x9, x29, #140
    ldr w11, [x29, #116]
    str w0, [x9, x11, lsl #2]
    add w11, w11, #1
    str w11, [x29, #116]
    b .Lplane_bs_loop
.Lplane_bs_intra:
    ldr w10, [x29, #100]        // edge_pos
    cmp w10, #0
    mov w9, #4
    mov w10, #3
    csel w9, w9, w10, eq
    str w9, [x29, #140]
    str w9, [x29, #144]
    str w9, [x29, #148]
    str w9, [x29, #152]
.Lplane_bs_store_done:
    mov w9, #1
    str w9, [x29, #156]         // bs_valid
.Lplane_bs_done:
    ldr w9, [x29, #140]
    ldr w10, [x29, #144]
    orr w11, w9, w10
    ldr w10, [x29, #148]
    orr w11, w11, w10
    ldr w10, [x29, #152]
    orr w11, w11, w10
    cmp w11, #0
    mov w10, #1
    csel w10, w10, wzr, eq
    str w10, [x29, #200]        // bs_all_zero (cache)
    cbz w11, .Lplane_done       // BS todos zero
    ldr w10, [x29, #144]
    cmp w9, w10
    b.ne .Lplane_scalar
    ldr w10, [x29, #148]
    cmp w9, w10
    b.ne .Lplane_scalar
    ldr w10, [x29, #152]
    cmp w9, w10
    b.ne .Lplane_scalar
    // ---- aresta inteira NEON ----
    str w9, [x29, #124]         // BS comum
    // alpha/beta/tc0 inline (db_params sem chamada, fase 6)
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    ldr w10, [x29, #104]
    add x13, x9, x10, lsl #4    // info_p
    add x14, x9, x28, lsl #4    // info_q
    ldr w11, [x29, #120]
    add w11, w11, #1            // campo QP +1/+2/+3
    ldrb w15, [x13, x11]
    ldrb w16, [x14, x11]
    add w15, w15, w16
    add w15, w15, #1
    lsr w15, w15, #1            // QPav
    ldrsb w16, [x14, #10]
    add w16, w15, w16, lsl #1   // indexA
    cmp w16, #0
    csel w16, wzr, w16, lt
    cmp w16, #51
    mov w17, #51
    csel w16, w17, w16, gt
    ldrsb w17, [x14, #11]
    add w17, w15, w17, lsl #1   // indexB
    cmp w17, #0
    csel w17, wzr, w17, lt
    cmp w17, #51
    mov w9, #51
    csel w17, w9, w17, gt
    adrp x9, db_alpha
    add x9, x9, :lo12:db_alpha
    ldrb w9, [x9, x16]
    str w9, [x29, #128]         // alpha
    adrp x9, db_beta
    add x9, x9, :lo12:db_beta
    ldrb w9, [x9, x17]
    str w9, [x29, #132]         // beta
    ldr w9, [x29, #124]
    cmp w9, #4
    b.ge .Lplane_tc0_zero
    sub w9, w9, #1
    mov w10, #52
    madd w9, w9, w10, w16
    adrp x10, db_tc0
    add x10, x10, :lo12:db_tc0
    ldrb w9, [x10, x9]
    str w9, [x29, #136]         // tc0
    b .Lplane_params_done
.Lplane_tc0_zero:
    str wzr, [x29, #136]
.Lplane_params_done:
    ldr w9, [x29, #120]         // plano
    ldr w10, [x29, #96]         // orient
    ldr w12, [x29, #100]        // edge_pos
    cbnz w9, .Lplane_neon_chroma
    cbz w10, .Lplane_neon_v_luma
    lsl x13, x27, #4
    add x13, x13, x12
    madd x0, x13, x21, x23
    lsl x13, x26, #4
    add x0, x0, x13
    mov x1, x21
    b .Lplane_neon_call
.Lplane_neon_v_luma:
    lsl x13, x27, #4
    madd x0, x13, x21, x23
    lsl x13, x26, #4
    add x0, x0, x13
    add x0, x0, x12
    mov x1, x21
    b .Lplane_neon_call
.Lplane_neon_chroma:
    cmp w9, #1
    csel x14, x24, x25, eq
    cbz w10, .Lplane_neon_v_chroma
    lsl x13, x27, #3
    lsr w15, w12, #1
    add x13, x13, x15
    madd x0, x13, x22, x14
    lsl x13, x26, #3
    add x0, x0, x13
    mov x1, x22
    b .Lplane_neon_call
.Lplane_neon_v_chroma:
    lsl x13, x27, #3
    madd x0, x13, x22, x14
    lsl x13, x26, #3
    add x0, x0, x13
    lsr w15, w12, #1
    add x0, x0, x15
    mov x1, x22
.Lplane_neon_call:
    ldr w2, [x29, #124]
    ldr w3, [x29, #128]
    ldr w4, [x29, #132]
    ldr w5, [x29, #136]
    ldr w6, [x29, #120]
    cmp w6, #0
    mov w8, #8
    mov w9, #16
    csel w8, w9, w8, eq         // amostras: luma 16, chroma 8
    mov w6, #1
    csel w6, wzr, w6, eq        // estilo chroma
    ldr w7, [x29, #96]          // orient
    bl db_edge_neon
    b .Lplane_done
    // ---- escalar por segmento (BS diferentes) ----
.Lplane_scalar:
    str wzr, [x29, #116]        // seg=0
.Lplane_seg:
    ldr w11, [x29, #116]
    cmp w11, #4
    b.ge .Lplane_done
    add x9, x29, #140
    ldr w0, [x9, x11, lsl #2]   // bs[seg]
    cbz w0, .Lplane_next_seg
    str w0, [x29, #124]
    ldr w0, [x29, #104]
    mov w1, w28
    ldr w2, [x29, #120]
    ldr w3, [x29, #124]
    bl db_params
    str w0, [x29, #128]
    str w1, [x29, #132]
    str w2, [x29, #136]
    // ponteiro q0 e passos
    ldr w9, [x29, #120]         // plano
    ldr w10, [x29, #96]         // orient
    ldr w11, [x29, #116]        // seg
    ldr w12, [x29, #100]        // edge_pos
    cbnz w9, .Lplane_chroma_ptr
    cbz w10, .Lplane_v_luma_ptr
    // H luma: y=mb_y*16+edge_pos, x=mb_x*16+seg*4
    lsl x13, x27, #4
    add x13, x13, x12
    madd x0, x13, x21, x23
    lsl x13, x26, #4
    add x13, x13, x11, lsl #2
    add x0, x0, x13
    mov x1, #1
    mov x2, x21
    b .Lplane_call
.Lplane_v_luma_ptr:
    lsl x13, x27, #4
    add x13, x13, x11, lsl #2
    madd x0, x13, x21, x23
    lsl x13, x26, #4
    add x0, x0, x13
    add x0, x0, x12
    mov x1, x21
    mov x2, #1
    b .Lplane_call
.Lplane_chroma_ptr:
    cmp w9, #1
    csel x14, x24, x25, eq      // cur_u / cur_v
    cbz w10, .Lplane_v_chroma_ptr
    lsl x13, x27, #3
    lsr w15, w12, #1
    add x13, x13, x15
    madd x0, x13, x22, x14
    lsl x13, x26, #3
    add x13, x13, x11, lsl #1   // x = mb_x*8 + seg*2
    add x0, x0, x13
    mov x1, #1
    mov x2, x22
    b .Lplane_call
.Lplane_v_chroma_ptr:
    lsl x13, x27, #3
    add x13, x13, x11, lsl #1   // y = mb_y*8 + seg*2
    madd x0, x13, x22, x14
    lsl x13, x26, #3
    add x0, x0, x13
    lsr w15, w12, #1
    add x0, x0, x15
    mov x1, x22
    mov x2, #1
.Lplane_call:
    ldr w3, [x29, #124]
    ldr w4, [x29, #128]
    ldr w5, [x29, #132]
    ldr w6, [x29, #136]
    ldr w7, [x29, #120]
    cmp w7, #0
    mov w8, #2
    mov w9, #4
    csel w8, w9, w8, eq         // amostras: luma 4, chroma 2
    mov w7, #1
    csel w7, wzr, w7, eq        // estilo chroma
    bl db_edge
.Lplane_next_seg:
    ldr w11, [x29, #116]
    add w11, w11, #1
    str w11, [x29, #116]
    b .Lplane_seg
.Lplane_done:
    ldr x30, [sp], #16
    ret

// ------------------------------------------------------------
// Tabelas da norma (8.7): alpha, beta, tc0[BS-1][indexA]
// ------------------------------------------------------------
.section .rodata,"a",@progbits
.align 2
db_alpha:
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 4,4,5,6,7,8,9,10,12,13,15,17,20,22,25,28
    .byte 32,36,40,45,50,56,63,71,80,90,101,113,127,144,162,182
    .byte 203,226,255,255
db_beta:
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 2,2,2,3,3,3,3,4,4,4,6,6,7,7,8,8
    .byte 9,9,10,10,11,11,12,12,13,13,14,14,15,15,16,16
    .byte 17,17,18,18
db_tc0:
    // BS=1
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 0,0,0,0,0,0,0,1,1,1,1,1,1,1,1,1
    .byte 1,2,2,2,2,3,3,3,4,4,4,5,6,6,7,8
    .byte 9,10,11,13
    // BS=2
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 0,0,0,0,0,1,1,1,1,1,1,1,1,1,1,2
    .byte 2,2,2,3,3,3,4,4,5,5,6,7,8,8,10,11
    .byte 12,13,15,17
    // BS=3
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 0,1,1,1,1,1,1,1,1,1,1,2,2,2,2,3
    .byte 3,3,4,4,4,5,6,6,7,8,9,10,11,13,14,16
    .byte 18,20,23,25

.section .bss,"aw",@nobits
.align 4
.globl h264_mb_info
h264_mb_info: .space H264_DB_MAX_MBS*16
