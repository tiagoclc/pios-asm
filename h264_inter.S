// ============================================================
// H.264/AVC Constrained Baseline - predicao inter (fatias P)
// em assembly AArch64 nosso. Frente B da v0.9 (ver
// docs/plano-h264.md 3.6 e ~/workspace/h264-abi.md, "Frente B").
//
// Tipos de MB P: 16x16, 16x8, 8x16, 8x8 com sub-particoes
// 8x8/8x4/4x8/4x4, P_Skip e P_8x8ref0. Predicao de MV por
// mediana dos vizinhos A/B/C (C indisponivel -> D; B e C
// indisponiveis -> B=C=A; um so vizinho com a mesma referencia
// -> MV desse vizinho) com as regras direccionais de 16x8
// (cima: B, baixo: A) e 8x16 (esquerda: A, direita: C), que
// so se aplicam se esse vizinho tiver o mesmo ref_idx da
// particao (senao single-ref/mediana).
// Compensacao de movimento luma a quarto de pixel: meios
// pixels com filtro de 6 taps (1,-5,20,20,-5,1), +16>>5,
// clip 0..255; o meio-meio j aplica o filtro na vertical sobre
// as somas horizontais cruas (sem clip/round), +512>>10;
// quartos sao media com
// arredondamento (a+b+1)>>1 dos dois meios/inteiros vizinhos
// (diagonais incluidos). Chroma a oitavo de pixel bilinear
// ((8-fx)(8-fy)A+fx(8-fy)B+(8-fx)fyC+fxfyD+32)>>6, com o MV
// luma em quartos a valer numericamente como oitavos chroma.
// Vetores fora da imagem: amostras de borda replicadas
// (clamp de cada coordenada de tap a [0,w-1]x[0,h-1]).
// Predicao ponderada explicita (fase 5): apos a MC de
// cada particao, se h264_weighted_pred (nucleo) estiver
// activo, aplica peso/offset do ref_idx da particao,
// luma e chroma com os seus denominadores (norma
// 8.4.2.3): denom>=1: Clip1(((w*pred+(1<<(denom-1)))>>
// denom)+offset); denom=0: Clip1(w*pred+offset). Vale
// para todas as particoes e para P_Skip (ref 0).
//
// Estado consumido (definido UMA vez pelo nucleo, h264.S):
//   h264_cur_y/u/v    .quad planos da imagem atual
//   h264_ref_y/u/v    .quad[4] planos das referencias, ordem
//                     da lista de referencias da fatia
//   h264_ref_pic_id   .word[4] id unico (slot DPB) de cada
//                     entrada da lista, para BS/skip
//   h264_mb_w/h       .word dimensoes em MB (teto da placa)
//   h264_stride_y/c   .word strides (refs com os mesmos
//                     strides e dimensoes em MB da atual)
//   h264_mb_info      definido em h264_deblock.S (16 B/MB);
//                     o nucleo preenche slice_id/QP antes de
//                     chamar aqui; aqui escreve-se o tipo.
// Estado proprio exportado (preenchido aqui, lido pelo
// deblocking e pela predicao dos MB seguintes):
//   h264_mv       i16[MB][16][2] MV por bloco 4x4 (quartos)
//   h264_ref_idx  i8[MB][16] indice na lista de refs, -1 intra
//   h264_ref_pic  i8[MB][16] id unico da imagem de referencia
// MB maximo conforme a placa (Pi 3: 3600; Pi 4/Pi 5: 32400). Vizinho disponivel para predicao de
// MV: dentro da imagem, mesma fatia, ja descodificado (indice
// raster <= MB atual; fatias sem FMO sao intervalos raster).
// Vizinho intra conta como disponivel com MV=0 e ref=-1.
//
// Funcoes exportadas:
//   h264_mc_luma: x0=dst, x1=dst_stride, x2=ref, x3=ref_stride,
//     w4=ref_w, w5=ref_h, w6=blk_x, w7=blk_y (coords. inteiras
//     do bloco na imagem atual), pilha: mv_x, mv_y (quartos),
//     blk_w, blk_h (cada um 8 bytes). -> w0=0 ok, -1 invalido.
//   h264_mc_chroma: idem em coordenadas chroma; mv_x/mv_y sao
//     o MV luma em quartos (= oitavos chroma); blk_w/h chroma.
//   h264_mv_pred: w0=mb_x, w1=mb_y, w2=part_x, w3=part_y,
//     w4=part_w, w5=part_h (em blocos 4x4), w6=ref_idx
//     -> w0=mv_x, w1=mv_y previstos (quartos).
//   h264_skip_mv: w0=mb_x, w1=mb_y -> w0=mv_x, w1=mv_y do
//     P_Skip (0,0 nas condicoes da norma, senao mediana ref 0).
//   h264_inter_mb: w0=mb_x, w1=mb_y, w2=tipo (0=16x16,
//     1=16x8, 2=8x16, 3=8x8, 4=P_8x8ref0, 5=P_Skip),
//     x3=descritores de particao (8 bytes cada, ordem raster;
//     8x8: quadrante a quadrante, sub-particoes dentro):
//       +0 i16 mvd_x, +2 i16 mvd_y, +4 i8 ref_idx,
//       +5 i8 ref_pic_id, +6 u8 sub_tipo (so 8x8: 0=8x8,
//       1=8x4, 2=4x8, 3=4x4; no 1o descritor do quadrante),
//       +7 reservado. Nas sub-particoes seguintes do quadrante
//       so o mvd conta (ref e a do quadrante); em P_8x8ref0 o
//       ref_idx e forcado a 0. Calcula MV=pred+mvd, preenche
//       h264_mv/ref_idx/ref_pic, tipo=1 em h264_mb_info e faz
//       MC luma+chroma para a imagem atual (residuo e do
//       nucleo, que tambem preenche as mascaras de coeficientes).
//     -> w0=0 ok, -1 argumento/tipo invalido, -2 referencia
//        invalida ou plano nulo, -3 erro de MC.
//   h264_inter_skip: w0=mb_x, w1=mb_y. MV de skip, ref 0, MC
//     16x16, tipo=2, mascaras de coeficientes a zero.
//     -> w0 como h264_inter_mb.
//
// Desenvolvido por tiagoclc
// ============================================================

.ifdef H264_MAX_MBS
.equ H264_INTER_MAX_MBS, H264_MAX_MBS
.else
#ifndef PIOS_BOARD
#define PIOS_BOARD 3
#endif
#if PIOS_BOARD >= 4
.equ H264_INTER_MAX_MBS, 32400
#else
.equ H264_INTER_MAX_MBS, 3600
#endif
.endif

.section .text,"ax",@progbits
.globl h264_mc_luma
.globl h264_mc_chroma
.globl h264_mv_pred
.globl h264_skip_mv
.globl h264_inter_mb
.globl h264_inter_skip

// ------------------------------------------------------------
// fetch_int (interno): w0=x, w1=y -> w0=amostra com clamp.
// Le x21=ref, x22=ref_stride, w23=ref_w, w24=ref_h.
// Clobbers w0-w3.
// ------------------------------------------------------------
fetch_int:
    cmp w0, #0
    csel w0, wzr, w0, lt
    sub w2, w23, #1
    cmp w0, w2
    csel w0, w2, w0, gt
    cmp w1, #0
    csel w1, wzr, w1, lt
    sub w2, w24, #1
    cmp w1, w2
    csel w1, w2, w1, gt
    madd x2, x1, x22, x21
    ldrb w0, [x2, x0]
    ret

// ------------------------------------------------------------
// half_h (interno): w0=x, w1=y -> meio pixel entre (x,y) e
// (x+1,y), filtro 6 taps horizontal. Clobbers w0-w12.
// half_h_raw: idem sem arredondamento nem clip (soma crua,
// para o meio-meio j). half_v: vertical entre (x,y)/(x,y+1).
// ------------------------------------------------------------
half_h:
    str x30, [sp, #-16]!
    bl half_h_raw
    add w0, w0, #16
    asr w0, w0, #5
    cmp w0, #0
    csel w0, wzr, w0, lt
    cmp w0, #255
    mov w1, #255
    csel w0, w1, w0, gt
    ldr x30, [sp], #16
    ret
half_h_raw:
    str x30, [sp, #-16]!
    mov w10, w0
    mov w11, w1
    sub w0, w10, #2
    mov w1, w11
    bl fetch_int
    mov w12, w0
    sub w0, w10, #1
    mov w1, w11
    bl fetch_int
    sub w12, w12, w0, lsl #2
    sub w12, w12, w0             // -5*tap
    mov w0, w10
    mov w1, w11
    bl fetch_int
    add w12, w12, w0, lsl #4
    add w12, w12, w0, lsl #2     // +20*tap
    add w0, w10, #1
    mov w1, w11
    bl fetch_int
    add w12, w12, w0, lsl #4
    add w12, w12, w0, lsl #2
    add w0, w10, #2
    mov w1, w11
    bl fetch_int
    sub w12, w12, w0, lsl #2
    sub w12, w12, w0
    add w0, w10, #3
    mov w1, w11
    bl fetch_int
    add w0, w12, w0             // soma crua, sem clip/round
    ldr x30, [sp], #16
    ret

half_v:
    str x30, [sp, #-16]!
    mov w10, w0
    mov w11, w1
    mov w0, w10
    sub w1, w11, #2
    bl fetch_int
    mov w12, w0
    mov w0, w10
    sub w1, w11, #1
    bl fetch_int
    sub w12, w12, w0, lsl #2
    sub w12, w12, w0
    mov w0, w10
    mov w1, w11
    bl fetch_int
    add w12, w12, w0, lsl #4
    add w12, w12, w0, lsl #2
    mov w0, w10
    add w1, w11, #1
    bl fetch_int
    add w12, w12, w0, lsl #4
    add w12, w12, w0, lsl #2
    mov w0, w10
    add w1, w11, #2
    bl fetch_int
    sub w12, w12, w0, lsl #2
    sub w12, w12, w0
    mov w0, w10
    add w1, w11, #3
    bl fetch_int
    add w12, w12, w0
    add w12, w12, #16
    asr w0, w12, #5
    cmp w0, #0
    csel w0, wzr, w0, lt
    cmp w0, #255
    mov w1, #255
    csel w0, w1, w0, gt
    ldr x30, [sp], #16
    ret

// ------------------------------------------------------------
// half_j (interno): w0=x, w1=y -> meio-meio entre (x,y),
// (x+1,y), (x,y+1), (x+1,y+1): filtro 6 taps vertical sobre
// as somas horizontais CRUAS (sem clip nem arredondamento)
// das linhas y-2..y+3, final Clip1((soma+512)>>10), como
// manda a norma. Clobbers w0-w17.
// ------------------------------------------------------------
half_j:
    str x30, [sp, #-16]!
    mov w13, w0
    mov w14, w1
    mov w0, w13
    sub w1, w14, #2
    bl half_h_raw
    mov w15, w0
    mov w0, w13
    sub w1, w14, #1
    bl half_h_raw
    sub w15, w15, w0, lsl #2
    sub w15, w15, w0
    mov w0, w13
    mov w1, w14
    bl half_h_raw
    add w15, w15, w0, lsl #4
    add w15, w15, w0, lsl #2
    mov w0, w13
    add w1, w14, #1
    bl half_h_raw
    add w15, w15, w0, lsl #4
    add w15, w15, w0, lsl #2
    mov w0, w13
    add w1, w14, #2
    bl half_h_raw
    sub w15, w15, w0, lsl #2
    sub w15, w15, w0
    mov w0, w13
    add w1, w14, #3
    bl half_h_raw
    add w15, w15, w0
    add w15, w15, #512
    asr w0, w15, #10
    cmp w0, #0
    csel w0, wzr, w0, lt
    cmp w0, #255
    mov w1, #255
    csel w0, w1, w0, gt
    ldr x30, [sp], #16
    ret

// ------------------------------------------------------------
// half_grid (interno): w0=hx, w1=hy (0..2, unidades de meio
// pixel relativas), w2=xi, w3=yi -> w0=amostra. Clobbers w0-w17.
// ------------------------------------------------------------
half_grid:
    str x30, [sp, #-16]!
    tst w0, #1
    b.ne .Lhg_xodd
    tst w1, #1
    b.ne .Lhg_v
    lsr w0, w0, #1
    add w0, w0, w2
    lsr w1, w1, #1
    add w1, w1, w3
    bl fetch_int
    b .Lhg_out
.Lhg_v:
    lsr w0, w0, #1
    add w0, w0, w2
    sub w1, w1, #1
    lsr w1, w1, #1
    add w1, w1, w3
    bl half_v
    b .Lhg_out
.Lhg_xodd:
    sub w0, w0, #1
    lsr w0, w0, #1
    add w0, w0, w2
    tst w1, #1
    b.ne .Lhg_j
    lsr w1, w1, #1
    add w1, w1, w3
    bl half_h
    b .Lhg_out
.Lhg_j:
    sub w1, w1, #1
    lsr w1, w1, #1
    add w1, w1, w3
    bl half_j
.Lhg_out:
    ldr x30, [sp], #16
    ret

// ------------------------------------------------------------
// NEON (fase 6): caminho rapido da compensacao de movimento
// para blocos interiores (taps dentro da imagem de
// referencia). Mesma aritmetica inteira do caminho escalar,
// bit a bit: filtro 6 taps (1,-5,20,20,-5,1) com +16>>5 e
// clip por sqxtun, meio-meio j sobre somas horizontais cruas
// (cache mc_raw, sem clip/round intermedio) com +512>>10,
// quartos por urhadd ((a+b+1)>>1), chroma bilinear exacto.
// Fora das condicoes (borda, tamanhos fora de 4/8/16) cai
// para o caminho escalar acima, que faz o clamp da norma.
// So registos v0-v7/v16-v25 (caller-saved na AAPCS64; o
// estado FP/NEON esta ligado no boot e ninguem guarda
// valores NEON entre chamadas do descodificador).
// ------------------------------------------------------------

// mc_store: guarda d<n>/s<n> em [x16] conforme w17 (bytes
// que faltam na linha do bloco: >=8 guarda 8, senao 4).
.macro mc_store n
    cmp w17, #8
    b.lt 991f
    str d\n, [x16]
    b 992f
991:
    str s\n, [x16]
992:
.endm

// Soma crua 6 taps: v0..v5 = taps alargados a 8h ->
// v2.8h = (t0+t5) -5*(t1+t4) +20*(t2+t3). Clobbers v0,v3,v6,v7.
.macro mc_raw6
    add v6.8h, v2.8h, v3.8h
    add v7.8h, v1.8h, v4.8h
    add v0.8h, v0.8h, v5.8h
    shl v2.8h, v6.8h, #4
    shl v3.8h, v6.8h, #2
    add v2.8h, v2.8h, v3.8h
    shl v3.8h, v7.8h, #2
    add v3.8h, v3.8h, v7.8h
    sub v2.8h, v2.8h, v3.8h
    add v2.8h, v2.8h, v0.8h
.endm

// Meio pixel: soma crua +16>>5 com clip -> v2.8b (v23.8h=16).
.macro mc_half6
    mc_raw6
    add v2.8h, v2.8h, v23.8h
    sshr v2.8h, v2.8h, #5
    sqxtun v2.8b, v2.8h
.endm

// Taps horizontais em x14 (x do bloco): v0..v5 alargados.
.macro mc_taps_h
    ldr d0, [x14, #-2]
    ldr d1, [x14, #-1]
    ldr d2, [x14]
    ldr d3, [x14, #1]
    ldr d4, [x14, #2]
    ldr d5, [x14, #3]
    uxtl v0.8h, v0.8b
    uxtl v1.8h, v1.8b
    uxtl v2.8h, v2.8b
    uxtl v3.8h, v3.8b
    uxtl v4.8h, v4.8b
    uxtl v5.8h, v5.8b
.endm

// mc_jcombine: v16..v21 = somas cruas das linhas -2..+3
// (4s) -> v<n>.4s = Clip parcial ((soma+512)>>10) sem clip
// final (o sqxtun trata). Clobbers v16, v22.
.macro mc_jcombine n
    add v\n\().4s, v18.4s, v19.4s
    shl v22.4s, v\n\().4s, #4
    shl v\n\().4s, v\n\().4s, #2
    add v\n\().4s, v\n\().4s, v22.4s
    add v22.4s, v17.4s, v20.4s
    add v\n\().4s, v\n\().4s, v16.4s
    add v\n\().4s, v\n\().4s, v21.4s
    shl v16.4s, v22.4s, #2
    add v16.4s, v16.4s, v22.4s
    sub v\n\().4s, v\n\().4s, v16.4s
    add v\n\().4s, v\n\().4s, v23.4s
    sshr v\n\().4s, v\n\().4s, #10
.endm

// mc_plane (interno NEON): plano half-grid (hx,hy em meios
// pixels, 0..2) para x9 com stride x10. Contexto de
// mc_common: x21=ref x22=ref_stride, locais +96 blk_w
// +100 blk_h +112 xi0 +116 yi0. Condicoes de interior ja
// verificadas pelo chamador. Preserva x19-x28; clobbers
// x9-x17, v0-v7, v16-v25.
mc_plane:
    // dx/dy: hx=2 -> inteiro xi0+1; hx=1 -> meio em xi0
    cmp w11, #2
    mov w13, #1
    csel w13, w13, wzr, eq     // dx
    cmp w12, #2
    mov w14, #1
    csel w14, w14, wzr, eq     // dy
    ldr w15, [x29, #112]
    add w13, w13, w15          // xi0+dx
    ldr w15, [x29, #116]
    add w14, w14, w15          // yi0+dy
    madd x17, x14, x22, x21
    add x13, x17, x13          // src (xi0+dx, yi0+dy)
    movi v23.8h, #16
    tst w11, #1
    b.ne .Lmp_hodd
    tst w12, #1
    b.ne .Lmp_half_v
    // ---- copia inteira ----
    mov w11, #0                // linha
.Lmp_copy_row:
    ldr w15, [x29, #100]
    cmp w11, w15
    b.ge .Lmp_ret
    madd x14, x11, x22, x13    // src linha
    madd x16, x11, x10, x9     // dst linha
    mov w12, #0                // xoff
.Lmp_copy_chunk:
    ldr w15, [x29, #96]
    cmp w12, w15
    b.ge .Lmp_copy_next
    sub w17, w15, w12
    ldr d0, [x14, x12]
    add x16, x16, x12
    mc_store 0
    sub x16, x16, x12
    add w12, w12, #8
    b .Lmp_copy_chunk
.Lmp_copy_next:
    add w11, w11, #1
    b .Lmp_copy_row
.Lmp_hodd:
    tst w12, #1
    b.ne .Lmp_j
    // ---- half_h ----
    mov w11, #0
.Lmp_hh_row:
    ldr w15, [x29, #100]
    cmp w11, w15
    b.ge .Lmp_ret
    madd x14, x11, x22, x13
    madd x16, x11, x10, x9
    mov w12, #0
.Lmp_hh_chunk:
    ldr w15, [x29, #96]
    cmp w12, w15
    b.ge .Lmp_hh_next
    sub w17, w15, w12
    add x14, x14, x12
    mc_taps_h
    sub x14, x14, x12
    mc_half6
    add x16, x16, x12
    mc_store 2
    sub x16, x16, x12
    add w12, w12, #8
    b .Lmp_hh_chunk
.Lmp_hh_next:
    add w11, w11, #1
    b .Lmp_hh_row
    // ---- half_v ----
.Lmp_half_v:
    mov w11, #0
.Lmp_hv_row:
    ldr w15, [x29, #100]
    cmp w11, w15
    b.ge .Lmp_ret
    madd x14, x11, x22, x13    // src linha yi+dy+linha
    madd x16, x11, x10, x9
    mov w12, #0
.Lmp_hv_chunk:
    ldr w15, [x29, #96]
    cmp w12, w15
    b.ge .Lmp_hv_next
    sub w17, w15, w12
    add x14, x14, x12
    sub x15, x14, x22, lsl #1  // linha -2
    ldr d0, [x15]
    add x15, x15, x22
    ldr d1, [x15]
    add x15, x15, x22
    ldr d2, [x15]
    add x15, x15, x22
    ldr d3, [x15]
    add x15, x15, x22
    ldr d4, [x15]
    add x15, x15, x22
    ldr d5, [x15]
    sub x14, x14, x12
    uxtl v0.8h, v0.8b
    uxtl v1.8h, v1.8b
    uxtl v2.8h, v2.8b
    uxtl v3.8h, v3.8b
    uxtl v4.8h, v4.8b
    uxtl v5.8h, v5.8b
    mc_half6
    add x16, x16, x12
    mc_store 2
    sub x16, x16, x12
    add w12, w12, #8
    b .Lmp_hv_chunk
.Lmp_hv_next:
    add w11, w11, #1
    b .Lmp_hv_row
    // ---- j: somas cruas horizontais em cache, depois
    // filtro vertical 6 taps sobre elas (+512>>10) ----
.Lmp_j:
    // fase 1: linhas yi0-2 .. yi0+blk_h+2 (blk_h+5 linhas)
    sub x13, x13, x22, lsl #1  // src linha yi0-2 (dx=dy=0)
    adrp x15, mc_raw
    add x15, x15, :lo12:mc_raw
    mov w11, #0                // linha crua
.Lmp_j_raw_row:
    ldr w14, [x29, #100]
    add w14, w14, #5
    cmp w11, w14
    b.ge .Lmp_j_phase2
    madd x14, x11, x22, x13
    mov w12, #0
.Lmp_j_raw_chunk:
    ldr w17, [x29, #96]
    cmp w12, w17
    b.ge .Lmp_j_raw_next
    add x14, x14, x12
    mc_taps_h
    sub x14, x14, x12
    mc_raw6
    // guardar 8h em mc_raw + linha*32 + xoff*2
    add x16, x15, x11, lsl #5
    add x16, x16, x12, lsl #1
    str q2, [x16]
    add w12, w12, #8
    b .Lmp_j_raw_chunk
.Lmp_j_raw_next:
    add w11, w11, #1
    b .Lmp_j_raw_row
.Lmp_j_phase2:
    movi v23.4s, #2, lsl #8    // 512
    mov w11, #0                // linha de saida
.Lmp_j_row:
    ldr w14, [x29, #100]
    cmp w11, w14
    b.ge .Lmp_ret
    madd x16, x11, x10, x9     // dst linha
    mov w12, #0
.Lmp_j_chunk:
    ldr w17, [x29, #96]
    cmp w12, w17
    b.ge .Lmp_j_next
    sub w17, w17, w12
    add x14, x15, x11, lsl #5  // mc_raw linha (saida-2+2)
    add x14, x14, x12, lsl #1
    ldr q0, [x14]
    ldr q1, [x14, #32]
    ldr q2, [x14, #64]
    ldr q3, [x14, #96]
    ldr q4, [x14, #128]
    ldr q5, [x14, #160]
    // metade baixa (4s): v16..v21 = linhas cruas
    sxtl v16.4s, v0.4h
    sxtl v17.4s, v1.4h
    sxtl v18.4s, v2.4h
    sxtl v19.4s, v3.4h
    sxtl v20.4s, v4.4h
    sxtl v21.4s, v5.4h
    mc_jcombine 24
    // metade alta
    sxtl2 v16.4s, v0.8h
    sxtl2 v17.4s, v1.8h
    sxtl2 v18.4s, v2.8h
    sxtl2 v19.4s, v3.8h
    sxtl2 v20.4s, v4.8h
    sxtl2 v21.4s, v5.8h
    mc_jcombine 25
    sqxtn v2.4h, v24.4s
    sqxtn2 v2.8h, v25.4s
    sqxtun v2.8b, v2.8h
    add x16, x16, x12
    mc_store 2
    sub x16, x16, x12
    add w12, w12, #8
    b .Lmp_j_chunk
.Lmp_j_next:
    add w11, w11, #1
    b .Lmp_j_row
.Lmp_ret:
    ret


// mc_chroma_neon (interno): bilinear oitavo de pixel directo
// para o destino. Contexto de mc_common (x19=dst x20=stride
// x21=ref x22=ref_stride, locais blk/xi0/yi0/fx/fy).
// Interior ja verificado. Preserva x19-x28.
mc_chroma_neon:
    ldr w9, [x29, #120]        // fx
    dup v20.8h, w9
    mov w10, #8
    sub w10, w10, w9
    dup v21.8h, w10            // 8-fx
    ldr w9, [x29, #124]        // fy
    dup v22.8h, w9
    mov w10, #8
    sub w10, w10, w9
    dup v23.8h, w10            // 8-fy
    movi v24.8h, #32
    ldr w9, [x29, #116]
    madd x13, x9, x22, x21
    ldr w9, [x29, #112]
    add x13, x13, x9           // src (xi0,yi0)
    mov w11, #0                // linha
.Lmcn_row:
    ldr w15, [x29, #100]
    cmp w11, w15
    b.ge .Lmcn_ret
    madd x14, x11, x22, x13
    madd x16, x11, x20, x19
    mov w12, #0
.Lmcn_chunk:
    ldr w15, [x29, #96]
    cmp w12, w15
    b.ge .Lmcn_next
    sub w17, w15, w12
    add x14, x14, x12
    ldr d0, [x14]              // A
    ldr d1, [x14, #1]          // B
    add x15, x14, x22
    ldr d2, [x15]              // C
    ldr d3, [x15, #1]          // D
    sub x14, x14, x12
    uxtl v0.8h, v0.8b
    uxtl v1.8h, v1.8b
    uxtl v2.8h, v2.8b
    uxtl v3.8h, v3.8b
    mul v0.8h, v0.8h, v21.8h
    mla v0.8h, v1.8h, v20.8h   // topo = (8-fx)A + fx B
    mul v2.8h, v2.8h, v21.8h
    mla v2.8h, v3.8h, v20.8h   // baixo
    mul v0.8h, v0.8h, v23.8h
    mla v0.8h, v2.8h, v22.8h
    add v0.8h, v0.8h, v24.8h
    ushr v0.8h, v0.8h, #6
    xtn v0.8b, v0.8h
    add x16, x16, x12
    mc_store 0
    sub x16, x16, x12
    add w12, w12, #8
    b .Lmcn_chunk
.Lmcn_next:
    add w11, w11, #1
    b .Lmcn_row
.Lmcn_ret:
    ret


// ------------------------------------------------------------
// h264_mc_luma / h264_mc_chroma: frame comum.
// x19=dst x20=dst_stride x21=ref x22=ref_stride w23=ref_w
// w24=ref_h w25=blk_x w26=blk_y w27=mv_x w28=mv_y
// Locais x29+: +96 blk_w +100 blk_h +104 i +108 j +112 xi0
// +116 yi0 +120 fx +124 fy +128 val +132 xi +136 yi
// ------------------------------------------------------------
h264_mc_luma:
    mov w9, #0
    b mc_common
h264_mc_chroma:
    mov w9, #1
mc_common:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    str w9, [x29, #140]         // 0 luma, 1 chroma
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov w23, w4
    mov w24, w5
    mov w25, w6
    mov w26, w7
    ldr w27, [x29, #160]        // mv_x (pilha do chamador)
    ldr w28, [x29, #168]        // mv_y
    ldr w9, [x29, #176]
    str w9, [x29, #96]          // blk_w
    ldr w9, [x29, #184]
    str w9, [x29, #100]         // blk_h
    cbz x19, .Lmc_err
    cbz x21, .Lmc_err
    cmp w23, #1
    b.lt .Lmc_err
    cmp w24, #1
    b.lt .Lmc_err
    ldr w9, [x29, #96]
    cmp w9, #1
    b.lt .Lmc_err
    ldr w9, [x29, #100]
    cmp w9, #1
    b.lt .Lmc_err
    ldr w9, [x29, #140]
    cbnz w9, .Lmc_chroma_setup
    // luma: Xq = blk_x*4+mv_x; xi0=Xq>>2, fx=Xq&3
    add w9, w27, w25, lsl #2
    asr w10, w9, #2
    str w10, [x29, #112]
    and w10, w9, #3
    str w10, [x29, #120]
    add w9, w28, w26, lsl #2
    asr w10, w9, #2
    str w10, [x29, #116]
    and w10, w9, #3
    str w10, [x29, #124]
    b .Lmc_try_neon
.Lmc_chroma_setup:
    // chroma: X8 = blk_x*8+mv_x; xi0=X8>>3, fx=X8&7
    add w9, w27, w25, lsl #3
    asr w10, w9, #3
    str w10, [x29, #112]
    and w10, w9, #7
    str w10, [x29, #120]
    add w9, w28, w26, lsl #3
    asr w10, w9, #3
    str w10, [x29, #116]
    and w10, w9, #7
    str w10, [x29, #124]
// ------------------------------------------------------------
// Tentativa NEON (fase 6): so blocos interiores; qualquer
// condicao falhada cai para o caminho escalar (.Lmc_rows),
// que trata bordas/clamp e tamanhos genericos.
// ------------------------------------------------------------
.Lmc_try_neon:
    ldr w9, [x29, #96]         // blk_w
    cmp w9, #4
    b.eq .Lmc_tn_wok
    cmp w9, #8
    b.eq .Lmc_tn_wok
    cmp w9, #16
    b.ne .Lmc_rows
.Lmc_tn_wok:
    ldr w10, [x29, #100]       // blk_h
    cmp w10, #16
    b.gt .Lmc_rows
    cmp w9, #8
    mov w13, #8
    csel w13, w13, w9, lt      // max(blk_w,8): leitura 8 larga
    ldr w11, [x29, #140]       // chroma?
    cbnz w11, .Lmc_tn_chroma
    // luma: filtro horizontal se fx!=0 (taps xi0-2..+2)
    ldr w11, [x29, #112]       // xi0
    ldr w12, [x29, #120]       // fx
    cbz w12, .Lmc_tn_x_int
    cmp w11, #2
    b.lt .Lmc_rows
    add w14, w11, w13
    add w14, w14, #3
    cmp w14, w23               // xi0+max+3 <= ref_w
    b.gt .Lmc_rows
    b .Lmc_tn_y
.Lmc_tn_x_int:
    cmp w11, #0
    b.lt .Lmc_rows
    add w14, w11, w13
    cmp w14, w23
    b.gt .Lmc_rows
.Lmc_tn_y:
    ldr w11, [x29, #116]       // yi0
    ldr w12, [x29, #124]       // fy
    ldr w10, [x29, #100]       // blk_h
    cbz w12, .Lmc_tn_y_int
    cmp w11, #2
    b.lt .Lmc_rows
    add w14, w11, w10
    add w14, w14, #3
    cmp w14, w24               // yi0+blk_h+3 <= ref_h
    b.gt .Lmc_rows
    b .Lmc_tn_luma_go
.Lmc_tn_y_int:
    cmp w11, #0
    b.lt .Lmc_rows
    add w14, w11, w10
    cmp w14, w24
    b.gt .Lmc_rows
.Lmc_tn_luma_go:
    // entrada da tabela de quartos (ax,ay,bx,by)
    ldr w9, [x29, #124]
    ldr w10, [x29, #120]
    add w9, w10, w9, lsl #2
    adrp x11, mc_quarter
    add x11, x11, :lo12:mc_quarter
    ldr w9, [x11, x9, lsl #2]
    and w11, w9, #255          // ax
    lsr w12, w9, #8
    and w12, w12, #255         // ay
    lsr w14, w9, #16
    and w14, w14, #255         // bx
    str w14, [x29, #128]
    lsr w14, w9, #24           // by
    str w14, [x29, #132]
    ldr w14, [x29, #128]
    cmp w14, #255
    b.ne .Lmc_tn_two
    mov x9, x19                // plano unico directo ao dst
    mov x10, x20
    bl mc_plane
    b .Lmc_ok
.Lmc_tn_two:
    adrp x9, mc_plane_a
    add x9, x9, :lo12:mc_plane_a
    ldr w10, [x29, #96]
    bl mc_plane                // plano A (ax,ay em w11/w12)
    adrp x9, mc_plane_b
    add x9, x9, :lo12:mc_plane_b
    ldr w10, [x29, #96]
    ldr w11, [x29, #128]       // bx
    ldr w12, [x29, #132]       // by
    bl mc_plane                // plano B
    // media (a+b+1)>>1 dos dois planos para o dst
    adrp x13, mc_plane_a
    add x13, x13, :lo12:mc_plane_a
    adrp x14, mc_plane_b
    add x14, x14, :lo12:mc_plane_b
    mov w11, #0                // linha
.Lmc_tn_avg_row:
    ldr w15, [x29, #100]
    cmp w11, w15
    b.ge .Lmc_ok
    madd x16, x11, x20, x19    // dst linha
    mov w12, #0
.Lmc_tn_avg_chunk:
    ldr w9, [x29, #96]
    cmp w12, w9
    b.ge .Lmc_tn_avg_next
    sub w17, w9, w12
    madd x15, x11, x9, x13
    ldr d0, [x15, x12]
    madd x9, x11, x9, x14
    ldr d1, [x9, x12]
    urhadd v0.8b, v0.8b, v1.8b
    add x16, x16, x12
    mc_store 0
    sub x16, x16, x12
    add w12, w12, #8
    b .Lmc_tn_avg_chunk
.Lmc_tn_avg_next:
    add w11, w11, #1
    b .Lmc_tn_avg_row
.Lmc_tn_chroma:
    cmp w9, #16
    b.eq .Lmc_rows             // chroma max 8
    ldr w11, [x29, #112]       // xi0
    cmp w11, #0
    b.lt .Lmc_rows
    ldr w12, [x29, #116]       // yi0
    cmp w12, #0
    b.lt .Lmc_rows
    ldr w14, [x29, #120]
    ldr w15, [x29, #124]
    orr w14, w14, w15
    cbnz w14, .Lmc_tn_chr_frac
    add w14, w11, w13          // copia: xi0+max <= ref_w
    cmp w14, w23
    b.gt .Lmc_rows
    ldr w10, [x29, #100]
    add w14, w12, w10
    cmp w14, w24
    b.gt .Lmc_rows
    mov x9, x19
    mov x10, x20
    mov w11, #0
    mov w12, #0
    bl mc_plane
    b .Lmc_ok
.Lmc_tn_chr_frac:
    add w14, w11, w13
    add w14, w14, #1           // xi0+max+1 <= ref_w (tap B)
    cmp w14, w23
    b.gt .Lmc_rows
    ldr w10, [x29, #100]
    add w14, w12, w10
    add w14, w14, #1           // yi0+blk_h+1 <= ref_h
    cmp w14, w24
    b.gt .Lmc_rows
    bl mc_chroma_neon
    b .Lmc_ok
.Lmc_rows:
    str wzr, [x29, #108]        // j
.Lmc_row:
    ldr w9, [x29, #108]
    ldr w10, [x29, #100]
    cmp w9, w10
    b.ge .Lmc_ok
    str wzr, [x29, #104]        // i
.Lmc_col:
    ldr w9, [x29, #104]
    ldr w10, [x29, #96]
    cmp w9, w10
    b.ge .Lmc_next_row
    ldr w11, [x29, #112]
    add w11, w11, w9
    str w11, [x29, #132]        // xi
    ldr w11, [x29, #116]
    ldr w12, [x29, #108]
    add w11, w11, w12
    str w11, [x29, #136]        // yi
    ldr w9, [x29, #140]
    cbnz w9, .Lmc_chroma_px
    // entrada da tabela de quartos: (fy*4+fx)*4
    ldr w9, [x29, #124]
    ldr w10, [x29, #120]
    add w9, w10, w9, lsl #2
    adrp x11, mc_quarter
    add x11, x11, :lo12:mc_quarter
    add x11, x11, x9, lsl #2
    ldrb w0, [x11]
    ldrb w1, [x11, #1]
    ldr w2, [x29, #132]
    ldr w3, [x29, #136]
    bl half_grid
    str w0, [x29, #128]
    ldr w9, [x29, #124]
    ldr w10, [x29, #120]
    add w9, w10, w9, lsl #2
    adrp x11, mc_quarter
    add x11, x11, :lo12:mc_quarter
    add x11, x11, x9, lsl #2
    ldrb w0, [x11, #2]
    cmp w0, #255
    b.eq .Lmc_store
    ldrb w1, [x11, #3]
    ldr w2, [x29, #132]
    ldr w3, [x29, #136]
    bl half_grid
    ldr w10, [x29, #128]
    add w0, w0, w10
    add w0, w0, #1
    lsr w0, w0, #1
    str w0, [x29, #128]
    b .Lmc_store
.Lmc_chroma_px:
    ldr w0, [x29, #132]
    ldr w1, [x29, #136]
    bl fetch_int
    mov w10, w0                 // A
    ldr w0, [x29, #132]
    add w0, w0, #1
    ldr w1, [x29, #136]
    bl fetch_int
    mov w11, w0                 // B
    ldr w0, [x29, #132]
    ldr w1, [x29, #136]
    add w1, w1, #1
    bl fetch_int
    mov w12, w0                 // C
    ldr w0, [x29, #132]
    add w0, w0, #1
    ldr w1, [x29, #136]
    add w1, w1, #1
    bl fetch_int
    mov w13, w0                 // D
    ldr w14, [x29, #120]        // fx
    ldr w15, [x29, #124]        // fy
    mov w16, #8
    sub w16, w16, w14           // 8-fx
    mov w17, #8
    sub w17, w17, w15           // 8-fy
    mul w9, w16, w17
    mul w9, w9, w10
    mul w10, w14, w17
    mul w10, w10, w11
    add w9, w9, w10
    mul w10, w16, w15
    mul w10, w10, w12
    add w9, w9, w10
    mul w10, w14, w15
    mul w10, w10, w13
    add w9, w9, w10
    add w9, w9, #32
    lsr w9, w9, #6
    str w9, [x29, #128]
.Lmc_store:
    ldr w9, [x29, #108]
    madd x10, x9, x20, x19
    ldr w11, [x29, #104]
    ldr w12, [x29, #128]
    strb w12, [x10, x11]
    ldr w9, [x29, #104]
    add w9, w9, #1
    str w9, [x29, #104]
    b .Lmc_col
.Lmc_next_row:
    ldr w9, [x29, #108]
    add w9, w9, #1
    str w9, [x29, #108]
    b .Lmc_row
.Lmc_ok:
    mov w0, #0
    b .Lmc_out
.Lmc_err:
    mov w0, #-1
.Lmc_out:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ------------------------------------------------------------
// in_neighbor (interno): w0=gx, w1=gy (blocos 4x4 globais)
// -> w0=mv_x, w1=mv_y, w2=ref_idx, w3=disponivel (0/1).
// Contexto: x19=mb_w, x20=mb_h, x21=mb_idx atual,
// w22=slice_id atual. Clobbers w0-w15.
// ------------------------------------------------------------
in_neighbor:
    cmp w0, #0
    b.lt .Lnb_unavail
    cmp w1, #0
    b.lt .Lnb_unavail
    lsl w9, w19, #2
    cmp w0, w9
    b.ge .Lnb_unavail
    lsl w9, w20, #2
    cmp w1, w9
    b.ge .Lnb_unavail
    lsr w10, w0, #2             // nmb_x
    lsr w11, w1, #2             // nmb_y
    madd w12, w11, w19, w10     // nmb
    cmp w12, w21
    b.gt .Lnb_unavail           // ainda nao descodificado
    adrp x13, h264_mb_info
    add x13, x13, :lo12:h264_mb_info
    add x13, x13, x12, lsl #4
    ldrb w14, [x13]
    cmp w14, #3
    b.eq .Lnb_unavail
    ldrh w15, [x13, #4]
    cmp w15, w22
    b.ne .Lnb_unavail
    cbz w14, .Lnb_intra
    and w10, w0, #3
    and w11, w1, #3
    add w10, w10, w11, lsl #2   // bloco
    add w11, w10, w12, lsl #4   // indice global 4x4
    adrp x13, h264_mv
    add x13, x13, :lo12:h264_mv
    add x13, x13, x11, lsl #2
    ldrsh w0, [x13]
    ldrsh w1, [x13, #2]
    adrp x13, h264_ref_idx
    add x13, x13, :lo12:h264_ref_idx
    ldrsb w2, [x13, x11]
    mov w3, #1
    ret
.Lnb_intra:
    mov w0, #0
    mov w1, #0
    mov w2, #-1
    mov w3, #1
    ret
.Lnb_unavail:
    mov w0, #0
    mov w1, #0
    mov w2, #-1
    mov w3, #0
    ret

// median3 (interno): w0,w1,w2 -> w0=mediana. Clobbers w3,w4.
median3:
    cmp w0, w1
    csel w3, w0, w1, lt         // min(a,b)
    csel w4, w1, w0, lt         // max(a,b)
    cmp w4, w2
    csel w4, w4, w2, lt         // min(max(a,b),c)
    cmp w3, w4
    csel w0, w4, w3, lt         // max(min(a,b), ...)
    ret

// ------------------------------------------------------------
// h264_mv_pred: ver cabecalho.
// Locais: +96 A(16B) +112 B +128 C +144 mb_x +148 mb_y
// +152 px +156 py +160 pw +164 ph +168 ref +172 gx0 +176 gy0
// ------------------------------------------------------------
h264_mv_pred:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    str w0, [x29, #144]
    str w1, [x29, #148]
    str w2, [x29, #152]
    str w3, [x29, #156]
    str w4, [x29, #160]
    str w5, [x29, #164]
    str w6, [x29, #168]
    adrp x9, h264_mb_w
    add x9, x9, :lo12:h264_mb_w
    ldr w19, [x9]
    adrp x9, h264_mb_h
    add x9, x9, :lo12:h264_mb_h
    ldr w20, [x9]
    ldr w0, [x29, #144]
    cmp w0, w19
    b.ge .Lpred_zero
    cmp w0, #0
    b.lt .Lpred_zero
    ldr w1, [x29, #148]
    cmp w1, w20
    b.ge .Lpred_zero
    cmp w1, #0
    b.lt .Lpred_zero
    madd w21, w1, w19, w0       // mb_idx
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    add x9, x9, x21, lsl #4
    ldrh w22, [x9, #4]          // slice atual
    ldr w9, [x29, #144]
    lsl w9, w9, #2
    ldr w10, [x29, #152]
    add w9, w9, w10
    str w9, [x29, #172]         // gx0
    ldr w9, [x29, #148]
    lsl w9, w9, #2
    ldr w10, [x29, #156]
    add w9, w9, w10
    str w9, [x29, #176]         // gy0
    // A = (gx0-1, gy0)
    ldr w0, [x29, #172]
    sub w0, w0, #1
    ldr w1, [x29, #176]
    bl in_neighbor
    stp w0, w1, [x29, #96]
    stp w2, w3, [x29, #104]
    // B = (gx0, gy0-1)
    ldr w0, [x29, #172]
    ldr w1, [x29, #176]
    sub w1, w1, #1
    bl in_neighbor
    stp w0, w1, [x29, #112]
    stp w2, w3, [x29, #120]
    // C = (gx0+pw, gy0-1); se indisponivel, D=(gx0-1,gy0-1)
    ldr w0, [x29, #172]
    ldr w9, [x29, #160]
    add w0, w0, w9
    ldr w1, [x29, #176]
    sub w1, w1, #1
    bl in_neighbor
    cbnz w3, .Lpred_c_ok
    ldr w0, [x29, #172]
    sub w0, w0, #1
    ldr w1, [x29, #176]
    sub w1, w1, #1
    bl in_neighbor
.Lpred_c_ok:
    stp w0, w1, [x29, #128]
    stp w2, w3, [x29, #136]
    // B e C indisponiveis -> B=C=A
    ldr w9, [x29, #124]
    cbnz w9, .Lpred_dir
    ldr w9, [x29, #140]
    cbnz w9, .Lpred_dir
    ldp w0, w1, [x29, #96]
    stp w0, w1, [x29, #112]
    stp w0, w1, [x29, #128]
    ldp w0, w1, [x29, #104]
    stp w0, w1, [x29, #120]
    stp w0, w1, [x29, #136]
.Lpred_dir:
    // 16x8: pw=4, ph=2. Cima (py=0): B; baixo: A.
    // 8x16: pw=2, ph=4. Esquerda (px=0): A; direita: C.
    // Norma 8.4.1.3.1: a regra direcional so se aplica se o
    // vizinho direcional estiver disponivel E tiver o mesmo
    // ref_idx da particao; senao cai para a regra de um so
    // vizinho com a mesma ref / mediana. (Era incondicional:
    // vizinho intra/indisponivel dava predicao 0 errada.)
    ldr w9, [x29, #160]
    cmp w9, #4
    b.ne .Lpred_check_8x16
    ldr w9, [x29, #164]
    cmp w9, #2
    b.ne .Lpred_median
    ldr w9, [x29, #156]
    cbnz w9, .Lpred_dir_a
    ldr w9, [x29, #124]         // B disponivel?
    cbz w9, .Lpred_median
    ldr w9, [x29, #120]         // B ref
    ldr w10, [x29, #168]
    cmp w9, w10
    b.ne .Lpred_median
    ldp w0, w1, [x29, #112]
    b .Lpred_out
.Lpred_check_8x16:
    cmp w9, #2
    b.ne .Lpred_median
    ldr w9, [x29, #164]
    cmp w9, #4
    b.ne .Lpred_median
    ldr w9, [x29, #152]
    cbnz w9, .Lpred_dir_c
.Lpred_dir_a:
    ldr w9, [x29, #108]         // A disponivel?
    cbz w9, .Lpred_median
    ldr w9, [x29, #104]         // A ref
    ldr w10, [x29, #168]
    cmp w9, w10
    b.ne .Lpred_median
    b .Lpred_ret_a
.Lpred_dir_c:
    ldr w9, [x29, #140]         // C disponivel?
    cbz w9, .Lpred_median
    ldr w9, [x29, #136]         // C ref
    ldr w10, [x29, #168]
    cmp w9, w10
    b.ne .Lpred_median
    b .Lpred_ret_c
.Lpred_ret_a:
    ldp w0, w1, [x29, #96]
    b .Lpred_out
.Lpred_ret_c:
    ldp w0, w1, [x29, #128]
    b .Lpred_out
.Lpred_median:
    // um so vizinho com ref == ref atual?
    ldr w9, [x29, #168]
    mov w10, #0                 // contagem
    mov w11, #-1                // qual (0 A, 1 B, 2 C)
    ldr w12, [x29, #104]
    cmp w12, w9
    b.ne 1f
    ldr w12, [x29, #108]
    cbz w12, 1f
    add w10, w10, #1
    mov w11, #0
1:  ldr w12, [x29, #120]
    cmp w12, w9
    b.ne 2f
    ldr w12, [x29, #124]
    cbz w12, 2f
    add w10, w10, #1
    mov w11, #1
2:  ldr w12, [x29, #136]
    cmp w12, w9
    b.ne 3f
    ldr w12, [x29, #140]
    cbz w12, 3f
    add w10, w10, #1
    mov w11, #2
3:  cmp w10, #1
    b.ne .Lpred_med
    cmp w11, #0
    b.eq .Lpred_ret_a
    cmp w11, #1
    b.eq .Lpred_ret_b
    b .Lpred_ret_c
.Lpred_ret_b:
    ldp w0, w1, [x29, #112]
    b .Lpred_out
.Lpred_med:
    ldr w0, [x29, #96]
    ldr w1, [x29, #112]
    ldr w2, [x29, #128]
    bl median3
    str w0, [x29, #180]
    ldr w0, [x29, #100]
    ldr w1, [x29, #116]
    ldr w2, [x29, #132]
    bl median3
    mov w1, w0
    ldr w0, [x29, #180]
    b .Lpred_out
.Lpred_zero:
    mov w0, #0
    mov w1, #0
.Lpred_out:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// ------------------------------------------------------------
// h264_skip_mv: w0=mb_x, w1=mb_y -> w0=mv_x, w1=mv_y.
// Locais: +96 A ref/avail/mv empacotados em palavras.
// ------------------------------------------------------------
h264_skip_mv:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    str w0, [x29, #96]          // mb_x
    str w1, [x29, #100]         // mb_y
    adrp x9, h264_mb_w
    add x9, x9, :lo12:h264_mb_w
    ldr w19, [x9]
    adrp x9, h264_mb_h
    add x9, x9, :lo12:h264_mb_h
    ldr w20, [x9]
    cmp w0, w19
    b.ge .Lskip_zero
    cmp w0, #0
    b.lt .Lskip_zero
    cmp w1, w20
    b.ge .Lskip_zero
    cmp w1, #0
    b.lt .Lskip_zero
    madd w21, w1, w19, w0
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    add x9, x9, x21, lsl #4
    ldrh w22, [x9, #4]
    // A = (mb_x*4-1, mb_y*4)
    ldr w0, [x29, #96]
    lsl w0, w0, #2
    sub w0, w0, #1
    ldr w1, [x29, #100]
    lsl w1, w1, #2
    bl in_neighbor
    stp w0, w1, [x29, #104]
    stp w2, w3, [x29, #112]
    // B = (mb_x*4, mb_y*4-1)
    ldr w0, [x29, #96]
    lsl w0, w0, #2
    ldr w1, [x29, #100]
    lsl w1, w1, #2
    sub w1, w1, #1
    bl in_neighbor
    stp w0, w1, [x29, #120]
    stp w2, w3, [x29, #128]
    ldr w9, [x29, #116]         // A disponivel?
    cbz w9, .Lskip_zero
    ldr w9, [x29, #132]         // B disponivel?
    cbz w9, .Lskip_zero
    // A ref 0 e MV 0 -> zero; idem B
    ldr w9, [x29, #112]
    cbnz w9, .Lskip_b
    ldr w9, [x29, #104]
    cbnz w9, .Lskip_b
    ldr w9, [x29, #108]
    cbz w9, .Lskip_zero
.Lskip_b:
    ldr w9, [x29, #128]
    cbnz w9, .Lskip_pred
    ldr w9, [x29, #120]
    cbnz w9, .Lskip_pred
    ldr w9, [x29, #124]
    cbz w9, .Lskip_zero
.Lskip_pred:
    ldr w0, [x29, #96]
    ldr w1, [x29, #100]
    mov w2, #0
    mov w3, #0
    mov w4, #4
    mov w5, #4
    mov w6, #0
    bl h264_mv_pred
    b .Lskip_out
.Lskip_zero:
    mov w0, #0
    mov w1, #0
.Lskip_out:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ------------------------------------------------------------
// in_apply_weight (interno): ponderacao explicita sobre o
// bloco ja compensado. x0=dst, x1=stride, w2=largura,
// w3=altura, w4=peso, w5=offset, w6=denominador (0..7).
// Clobbers w0-w17/x0-x3; preserva x19-x28.
// ------------------------------------------------------------
in_apply_weight:
    // NEON (fase 6) p/ larguras de particao 2/4/8/16;
    // peso -128..128 e offset -128..127 (validados no
    // cabecalho) cabem em s16 com o arredondamento.
    cmp w2, #2
    b.eq .Law_neon
    cmp w2, #4
    b.eq .Law_neon
    cmp w2, #8
    b.eq .Law_neon
    cmp w2, #16
    b.ne .Law_scalar
.Law_neon:
    dup v16.8h, w4              // peso
    dup v17.8h, w5              // offset
    cbz w6, .Law_round0
    mov w13, #1
    sub w14, w6, #1
    lsl w13, w13, w14
    b .Law_round
.Law_round0:
    mov w13, #0
.Law_round:
    dup v18.8h, w13             // arredondamento
    neg w13, w6
    dup v19.8h, w13             // -denominador (sshl=asr)
    mov w9, #0                  // y
.Law_row:
    cmp w9, w3
    b.ge .Law_ret
    madd x10, x9, x1, x0
    cmp w2, #8
    b.lt .Law_small
    ldr d0, [x10]
    uxtl v0.8h, v0.8b
    mul v0.8h, v0.8h, v16.8h
    add v0.8h, v0.8h, v18.8h
    sshl v0.8h, v0.8h, v19.8h
    add v0.8h, v0.8h, v17.8h
    sqxtun v0.8b, v0.8h
    str d0, [x10]
    cmp w2, #16
    b.ne .Law_next
    ldr d0, [x10, #8]
    uxtl v0.8h, v0.8b
    mul v0.8h, v0.8h, v16.8h
    add v0.8h, v0.8h, v18.8h
    sshl v0.8h, v0.8h, v19.8h
    add v0.8h, v0.8h, v17.8h
    sqxtun v0.8b, v0.8h
    str d0, [x10, #8]
    b .Law_next
.Law_small:
    ldr s0, [x10]
    uxtl v0.8h, v0.8b
    mul v0.8h, v0.8h, v16.8h
    add v0.8h, v0.8h, v18.8h
    sshl v0.8h, v0.8h, v19.8h
    add v0.8h, v0.8h, v17.8h
    sqxtun v0.8b, v0.8h
    cmp w2, #4
    b.eq .Law_store4
    str h0, [x10]
    b .Law_next
.Law_store4:
    str s0, [x10]
.Law_next:
    add w9, w9, #1
    b .Law_row
.Law_ret:
    ret
.Law_scalar:
    mov w9, #0                  // y
1:  cmp w9, w3
    b.ge 9f
    madd x10, x9, x1, x0        // linha
    mov w11, #0                 // x
2:  cmp w11, w2
    b.ge 3f
    ldrb w12, [x10, x11]
    mul w12, w12, w4            // w*pred
    cbz w6, 4f
    mov w13, #1
    sub w14, w6, #1
    lsl w13, w13, w14           // 1<<(denom-1)
    add w12, w12, w13
    asr w12, w12, w6
4:  add w12, w12, w5            // + offset
    cmp w12, #0
    csel w12, wzr, w12, lt
    cmp w12, #255
    mov w13, #255
    csel w12, w13, w12, gt
    strb w12, [x10, x11]
    add w11, w11, #1
    b 2b
3:  add w9, w9, #1
    b 1b
9:  ret

// ------------------------------------------------------------
// in_do_part (interno): processa uma particao. Frame do
// chamador (h264_inter_mb/skip) em x29, registos:
// x19=mb_x x20=mb_y x21=tipo x22=desc corrente x23=mb_w
// x24=mb_h. Locais: +96 part_x +100 part_y +104 part_w
// +108 part_h +112 ref_idx +116 ref_pic +120 mv_x +124 mv_y
// +128 sub_tipo +132 quad_x +136 quad_y +140 n_sub +144 sub_i
// +148 quad_i +152 part_i +156 fill_bx +160 fill_by
// +164 modo (0 pred+mvd, 1 mv ja em +120/+124) +168 mb_idx
// +172 resultado guardado. -> w0=0/-2/-3. Preserva x19-x24 e
// x27-x28; usa x25/x26 (o chamador nao os usa entre chamadas).
// ------------------------------------------------------------
in_do_part:
    str x30, [sp, #-16]!
    ldr w9, [x29, #112]
    cmp w9, #0
    b.lt .Lpart_ref_err
    cmp w9, #3
    b.gt .Lpart_ref_err
    adrp x10, h264_ref_y
    add x10, x10, :lo12:h264_ref_y
    ldr x10, [x10, x9, lsl #3]
    cbz x10, .Lpart_ref_err
    adrp x10, h264_ref_u
    add x10, x10, :lo12:h264_ref_u
    ldr x10, [x10, x9, lsl #3]
    cbz x10, .Lpart_ref_err
    adrp x10, h264_ref_v
    add x10, x10, :lo12:h264_ref_v
    ldr x10, [x10, x9, lsl #3]
    cbz x10, .Lpart_ref_err
    ldr w9, [x29, #164]
    cbnz w9, .Lpart_fill
    // predicao + mvd
    mov w0, w19
    mov w1, w20
    ldr w2, [x29, #96]
    lsr w2, w2, #2
    ldr w3, [x29, #100]
    lsr w3, w3, #2
    ldr w4, [x29, #104]
    lsr w4, w4, #2
    ldr w5, [x29, #108]
    lsr w5, w5, #2
    ldr w6, [x29, #112]
    bl h264_mv_pred
    ldrsh w9, [x22]
    add w0, w0, w9
    str w0, [x29, #120]
    ldrsh w9, [x22, #2]
    add w1, w1, w9
    str w1, [x29, #124]
.Lpart_fill:
    // preencher mv/ref_idx/ref_pic dos blocos 4x4 cobertos
    ldr w9, [x29, #100]
    lsr w9, w9, #2
    str w9, [x29, #160]         // fill_by
.Lpart_fill_y:
    ldr w9, [x29, #160]
    ldr w10, [x29, #100]
    ldr w11, [x29, #108]
    add w10, w10, w11
    lsr w10, w10, #2
    cmp w9, w10
    b.ge .Lpart_mc
    ldr w9, [x29, #96]
    lsr w9, w9, #2
    str w9, [x29, #156]         // fill_bx
.Lpart_fill_x:
    ldr w9, [x29, #156]
    ldr w10, [x29, #96]
    ldr w11, [x29, #104]
    add w10, w10, w11
    lsr w10, w10, #2
    cmp w9, w10
    b.ge .Lpart_fill_next_y
    ldr w12, [x29, #168]        // mb_idx
    lsl w12, w12, #4
    ldr w13, [x29, #160]
    add w12, w12, w13, lsl #2
    add w12, w12, w9            // indice 4x4 global
    adrp x13, h264_mv
    add x13, x13, :lo12:h264_mv
    add x13, x13, x12, lsl #2
    ldr w14, [x29, #120]
    strh w14, [x13]
    ldr w14, [x29, #124]
    strh w14, [x13, #2]
    adrp x13, h264_ref_idx
    add x13, x13, :lo12:h264_ref_idx
    ldr w14, [x29, #112]
    strb w14, [x13, x12]
    adrp x13, h264_ref_pic
    add x13, x13, :lo12:h264_ref_pic
    ldr w14, [x29, #116]
    strb w14, [x13, x12]
    add w9, w9, #1
    str w9, [x29, #156]
    b .Lpart_fill_x
.Lpart_fill_next_y:
    ldr w9, [x29, #160]
    add w9, w9, #1
    str w9, [x29, #160]
    b .Lpart_fill_y
.Lpart_mc:
    // ---- MC luma ----
    adrp x9, h264_stride_y
    add x9, x9, :lo12:h264_stride_y
    ldr w25, [x9]               // stride_y (x25 livre aqui)
    adrp x9, h264_cur_y
    add x9, x9, :lo12:h264_cur_y
    ldr x0, [x9]
    cbz x0, .Lpart_mc_err
    lsl x10, x20, #4
    ldr w11, [x29, #100]
    add x10, x10, x11
    madd x0, x10, x25, x0
    lsl x10, x19, #4
    ldr w11, [x29, #96]
    add x10, x10, x11
    add x0, x0, x10             // dst
    str x0, [x29, #180]         // dst p/ ponderacao
    mov x1, x25
    ldr w9, [x29, #112]
    adrp x10, h264_ref_y
    add x10, x10, :lo12:h264_ref_y
    ldr x2, [x10, x9, lsl #3]
    mov x3, x25
    lsl w4, w23, #4             // ref_w
    lsl w5, w24, #4             // ref_h
    lsl w6, w19, #4
    ldr w11, [x29, #96]
    add w6, w6, w11             // blk_x
    lsl w7, w20, #4
    ldr w11, [x29, #100]
    add w7, w7, w11             // blk_y
    sub sp, sp, #32
    ldr w9, [x29, #120]
    str x9, [sp]
    ldr w9, [x29, #124]
    str x9, [sp, #8]
    ldr w9, [x29, #104]
    str x9, [sp, #16]
    ldr w9, [x29, #108]
    str x9, [sp, #24]
    bl h264_mc_luma
    add sp, sp, #32
    cbnz w0, .Lpart_mc_err
    // ponderacao luma (se activa na fatia)
    adrp x9, h264_weighted_pred
    add x9, x9, :lo12:h264_weighted_pred
    ldr w9, [x9]
    cbz w9, .Lpart_chroma_start
    ldr x0, [x29, #180]
    adrp x9, h264_stride_y
    add x9, x9, :lo12:h264_stride_y
    ldr w1, [x9]
    ldr w2, [x29, #104]         // part_w
    ldr w3, [x29, #108]         // part_h
    ldr w9, [x29, #112]         // ref_idx
    adrp x10, h264_wpred_luma_w
    add x10, x10, :lo12:h264_wpred_luma_w
    ldr w4, [x10, x9, lsl #2]
    adrp x10, h264_wpred_luma_o
    add x10, x10, :lo12:h264_wpred_luma_o
    ldr w5, [x10, x9, lsl #2]
    adrp x10, h264_wpred_denom_luma
    add x10, x10, :lo12:h264_wpred_denom_luma
    ldr w6, [x10]
    bl in_apply_weight
.Lpart_chroma_start:
    // ---- MC chroma Cb e Cr ----
    mov w26, #0                 // plano 0=Cb, 1=Cr (x26 livre)
.Lpart_chroma:
    adrp x9, h264_stride_c
    add x9, x9, :lo12:h264_stride_c
    ldr w25, [x9]
    cmp w26, #0
    b.ne .Lpart_cr
    adrp x9, h264_cur_u
    add x9, x9, :lo12:h264_cur_u
    ldr x0, [x9]
    ldr w9, [x29, #112]
    adrp x10, h264_ref_u
    add x10, x10, :lo12:h264_ref_u
    ldr x2, [x10, x9, lsl #3]
    b .Lpart_chroma_go
.Lpart_cr:
    adrp x9, h264_cur_v
    add x9, x9, :lo12:h264_cur_v
    ldr x0, [x9]
    ldr w9, [x29, #112]
    adrp x10, h264_ref_v
    add x10, x10, :lo12:h264_ref_v
    ldr x2, [x10, x9, lsl #3]
.Lpart_chroma_go:
    cbz x0, .Lpart_mc_err
    lsl x10, x20, #3
    ldr w11, [x29, #100]
    lsr w11, w11, #1
    add x10, x10, x11
    madd x0, x10, x25, x0
    lsl x10, x19, #3
    ldr w11, [x29, #96]
    lsr w11, w11, #1
    add x10, x10, x11
    add x0, x0, x10
    str x0, [x29, #180]         // dst chroma p/ ponderacao
    mov x1, x25
    mov x3, x25
    lsl w4, w23, #3
    lsl w5, w24, #3
    lsl w6, w19, #3
    ldr w11, [x29, #96]
    lsr w11, w11, #1
    add w6, w6, w11
    lsl w7, w20, #3
    ldr w11, [x29, #100]
    lsr w11, w11, #1
    add w7, w7, w11
    sub sp, sp, #32
    ldr w9, [x29, #120]
    str x9, [sp]
    ldr w9, [x29, #124]
    str x9, [sp, #8]
    ldr w9, [x29, #104]
    lsr w9, w9, #1
    str x9, [sp, #16]
    ldr w9, [x29, #108]
    lsr w9, w9, #1
    str x9, [sp, #24]
    bl h264_mc_chroma
    add sp, sp, #32
    cbnz w0, .Lpart_mc_err
    // ponderacao chroma da componente w26 (0=Cb, 1=Cr)
    adrp x9, h264_weighted_pred
    add x9, x9, :lo12:h264_weighted_pred
    ldr w9, [x9]
    cbz w9, .Lpart_chroma_next
    ldr x0, [x29, #180]
    adrp x9, h264_stride_c
    add x9, x9, :lo12:h264_stride_c
    ldr w1, [x9]
    ldr w2, [x29, #104]
    lsr w2, w2, #1              // part_w chroma
    ldr w3, [x29, #108]
    lsr w3, w3, #1              // part_h chroma
    ldr w9, [x29, #112]         // ref_idx
    add w9, w26, w9, lsl #1     // indice [ref][comp]
    adrp x10, h264_wpred_chroma_w
    add x10, x10, :lo12:h264_wpred_chroma_w
    ldr w4, [x10, x9, lsl #2]
    adrp x10, h264_wpred_chroma_o
    add x10, x10, :lo12:h264_wpred_chroma_o
    ldr w5, [x10, x9, lsl #2]
    adrp x10, h264_wpred_denom_chroma
    add x10, x10, :lo12:h264_wpred_denom_chroma
    ldr w6, [x10]
    bl in_apply_weight
.Lpart_chroma_next:
    add w26, w26, #1
    cmp w26, #2
    b.lt .Lpart_chroma
    mov w0, #0
    b .Lpart_out
.Lpart_ref_err:
    mov w0, #-2
    b .Lpart_out
.Lpart_mc_err:
    mov w0, #-3
.Lpart_out:
    ldr x30, [sp], #16
    ret

// ------------------------------------------------------------
// h264_inter_mb / h264_inter_skip: frame comum de 192 bytes.
// x19=mb_x x20=mb_y x21=tipo x22=desc x23=mb_w x24=mb_h
// ------------------------------------------------------------
h264_inter_skip:
    mov w9, #5
    mov x3, #0
    b inter_common
h264_inter_mb:
    mov w9, w2
inter_common:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov w19, w0
    mov w20, w1
    mov w21, w9
    mov x22, x3
    adrp x9, h264_mb_w
    add x9, x9, :lo12:h264_mb_w
    ldr w23, [x9]
    adrp x9, h264_mb_h
    add x9, x9, :lo12:h264_mb_h
    ldr w24, [x9]
    cmp w19, #0
    b.lt .Linter_err1
    cmp w19, w23
    b.ge .Linter_err1
    cmp w20, #0
    b.lt .Linter_err1
    cmp w20, w24
    b.ge .Linter_err1
    cmp w21, #0
    b.lt .Linter_err1
    cmp w21, #5
    b.gt .Linter_err1
    madd w9, w20, w23, w19
    str w9, [x29, #168]         // mb_idx
    cmp w21, #5
    b.eq .Linter_skip
    cbz x22, .Linter_err1
    // tipo=1 em mb_info
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    ldr w10, [x29, #168]
    add x9, x9, x10, lsl #4
    mov w10, #1
    strb w10, [x9]
    str wzr, [x29, #164]        // modo pred+mvd
    cmp w21, #3
    b.ge .Linter_8x8
    // tipos 0/1/2: tabela de particoes
    str wzr, [x29, #152]        // part_i
.Linter_part_loop:
    cmp w21, #0
    mov w9, #1
    mov w10, #2
    csel w9, w9, w10, eq        // n_part
    ldr w10, [x29, #152]
    cmp w10, w9
    b.ge .Linter_ok
    // indice na tabela: tipo0->0, tipo1->1+i, tipo2->3+i
    cmp w21, #0
    mov w11, #0
    b.eq .Linter_part_idx
    cmp w21, #1
    mov w11, #1
    mov w12, #3
    csel w11, w11, w12, eq
.Linter_part_idx:
    add w11, w11, w10
    adrp x12, in_part_table
    add x12, x12, :lo12:in_part_table
    add x12, x12, x11, lsl #2
    ldrb w9, [x12]
    str w9, [x29, #96]
    ldrb w9, [x12, #1]
    str w9, [x29, #100]
    ldrb w9, [x12, #2]
    str w9, [x29, #104]
    ldrb w9, [x12, #3]
    str w9, [x29, #108]
    ldrsb w9, [x22, #4]
    str w9, [x29, #112]
    ldrsb w9, [x22, #5]
    str w9, [x29, #116]
    bl in_do_part
    cbnz w0, .Linter_out
    add x22, x22, #8
    ldr w10, [x29, #152]
    add w10, w10, #1
    str w10, [x29, #152]
    b .Linter_part_loop
.Linter_8x8:
    str wzr, [x29, #148]        // quad_i
.Linter_quad_loop:
    ldr w9, [x29, #148]
    cmp w9, #4
    b.ge .Linter_ok
    and w10, w9, #1
    lsl w10, w10, #3
    str w10, [x29, #132]        // quad_x
    lsr w10, w9, #1
    lsl w10, w10, #3
    str w10, [x29, #136]        // quad_y
    ldrb w10, [x22, #6]         // sub_tipo
    cmp w10, #3
    b.gt .Linter_err1
    str w10, [x29, #128]
    cmp w21, #4
    b.eq .Linter_ref0
    ldrsb w10, [x22, #4]
    str w10, [x29, #112]
    b .Linter_quad_pic
.Linter_ref0:
    str wzr, [x29, #112]
.Linter_quad_pic:
    ldrsb w10, [x22, #5]
    str w10, [x29, #116]
    // n_sub e indice base por sub_tipo: 0->1/0, 1->2/1, 2->2/3,
    // 3->4/5
    ldr w10, [x29, #128]
    cmp w10, #0
    mov w11, #1
    mov w12, #0
    b.eq .Linter_sub_setup
    cmp w10, #1
    mov w11, #2
    mov w12, #1
    b.eq .Linter_sub_setup
    cmp w10, #2
    mov w11, #2
    mov w12, #3
    b.eq .Linter_sub_setup
    mov w11, #4
    mov w12, #5
.Linter_sub_setup:
    str w11, [x29, #140]
    str w12, [x29, #176]        // base na tabela de subs
    str wzr, [x29, #144]        // sub_i
.Linter_sub_loop:
    ldr w9, [x29, #144]
    ldr w10, [x29, #140]
    cmp w9, w10
    b.ge .Linter_next_quad
    ldr w11, [x29, #176]
    add w11, w11, w9
    adrp x12, in_sub_table
    add x12, x12, :lo12:in_sub_table
    add x12, x12, x11, lsl #2
    ldrb w9, [x12]
    ldr w10, [x29, #132]
    add w9, w9, w10
    str w9, [x29, #96]
    ldrb w9, [x12, #1]
    ldr w10, [x29, #136]
    add w9, w9, w10
    str w9, [x29, #100]
    ldrb w9, [x12, #2]
    str w9, [x29, #104]
    ldrb w9, [x12, #3]
    str w9, [x29, #108]
    bl in_do_part
    cbnz w0, .Linter_out
    add x22, x22, #8
    ldr w9, [x29, #144]
    add w9, w9, #1
    str w9, [x29, #144]
    b .Linter_sub_loop
.Linter_next_quad:
    ldr w9, [x29, #148]
    add w9, w9, #1
    str w9, [x29, #148]
    b .Linter_quad_loop
.Linter_skip:
    mov w0, w19
    mov w1, w20
    bl h264_skip_mv
    str w0, [x29, #120]
    str w1, [x29, #124]
    str wzr, [x29, #96]
    str wzr, [x29, #100]
    mov w9, #16
    str w9, [x29, #104]
    str w9, [x29, #108]
    str wzr, [x29, #112]        // ref 0
    adrp x9, h264_ref_pic_id
    add x9, x9, :lo12:h264_ref_pic_id
    ldr w9, [x9]
    str w9, [x29, #116]
    mov w9, #1
    str w9, [x29, #164]         // modo mv directo
    adrp x9, h264_mb_info
    add x9, x9, :lo12:h264_mb_info
    ldr w10, [x29, #168]
    add x9, x9, x10, lsl #4
    mov w10, #2
    strb w10, [x9]              // tipo skip
    strh wzr, [x9, #6]          // sem coeficientes
    strb wzr, [x9, #8]
    bl in_do_part
    b .Linter_out
.Linter_ok:
    mov w0, #0
    b .Linter_out
.Linter_err1:
    mov w0, #-1
.Linter_out:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

.section .rodata,"a",@progbits
.align 2
// quartos: (ax,ay,bx,by) em unidades de meio pixel; bx=255
// significa amostra unica. Indice fy*4+fx.
mc_quarter:
    // diagonais e/g/p/r = media dos meios adjacentes
    .byte 0,0,255,0,  0,0,1,0,  1,0,255,0,  1,0,2,0
    .byte 0,0,0,1,    1,0,0,1,  1,0,1,1,    1,0,2,1
    .byte 0,1,255,0,  0,1,1,1,  1,1,255,0,  1,1,2,1
    .byte 0,1,0,2,    0,1,1,2,  1,1,1,2,    2,1,1,2
// particoes (x,y,w,h): 16x16 | 16x8 x2 | 8x16 x2
in_part_table:
    .byte 0,0,16,16
    .byte 0,0,16,8, 0,8,16,8
    .byte 0,0,8,16, 8,0,8,16
// sub-particoes relativas ao quadrante 8x8:
// 8x8 | 8x4 x2 | 4x8 x2 | 4x4 x4
in_sub_table:
    .byte 0,0,8,8
    .byte 0,0,8,4, 0,4,8,4
    .byte 0,0,4,8, 4,0,4,8
    .byte 0,0,4,4, 4,0,4,4, 0,4,4,4, 4,4,4,4

.section .bss,"aw",@nobits
// Scratch NEON da MC (fase 6): planos half-grid 16x16
// (+folga p/ leitura 8 larga na ultima linha) e somas
// cruas do meio-meio j (21 linhas x 16 amostras i16).
.align 4
mc_plane_a: .space 272
mc_plane_b: .space 272
mc_raw: .space 21*32
.globl h264_mv
h264_mv: .space H264_INTER_MAX_MBS*16*4
.globl h264_ref_idx
h264_ref_idx: .space H264_INTER_MAX_MBS*16
.globl h264_ref_pic
h264_ref_pic: .space H264_INTER_MAX_MBS*16
