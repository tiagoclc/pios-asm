// ============================================================
// H.264/AVC Constrained Baseline - sintaxe de fatia P
// (frente B2 da v0.9, ver docs/plano-h264.md 3.3/3.6 fase 3
// e ~/workspace/h264-abi.md, seccao "Frente B2").
//
// Implementa o gancho fraco h264_decode_p_slice que o nucleo
// (h264.S, frente A) chama com o cabecalho da fatia P ja lido
// e o leitor de bits posicionado nos dados da fatia
// (slice_data, seccao 7.3.5 da norma, CAVLC, sem FMO):
//   mb_skip_run ue(v), mb_type P (0=16x16, 1=16x8, 2=8x16,
//   3=P_8x8, 4=P_8x8ref0, 5..30=intra via h264_decode_intra_mb
//   com o desvio +5 retirado), sub_mb_type ue(v) (0=8x8,
//   1=8x4, 2=4x8, 3=4x4), ref_idx_l0 te(v) (ausente se
//   num_ref_l0_active==1; 1 bit invertido se ==2; ue(v) se
//   >2; ausente em P_8x8ref0), mvd_l0 se(v) por particao/
//   sub-particao na ordem da sintaxe (refs todos antes dos
//   mvd), coded_block_pattern me(v) (tabela inter), mb_qp_delta
//   se(v) se cbp!=0 com QP=(QPprev+delta+52)%52.
// Traduz para os descritores de h264_inter_mb (frente B) e
// chama h264_inter_mb/h264_inter_skip antes do residuo;
// residuo CAVLC via h264_parse_residual +
// h264_add_residual_luma(0)/chroma do nucleo; preenche
// h264_mb_info (prefill antes da predicao inter para o
// slice_id/QP estarem postos, h264_finish_mb_info no fim com
// as mascaras de coeficientes). MB intra: limpa
// h264_mv/ref_idx/ref_pic do MB (0/-1/-1).
//
// Lista de referencias: constroi h264_ref_y/u/v[4] +
// h264_ref_pic_id[4] (definidos AQUI, frente B2) a partir do
// DPB da frente A (h264_ref_slots[0]=mais recente,
// h264_slot_frame_num, h264_frames_base com slots de
// PS_FRAME_SLOT bytes, planos Y/U/V com os strides atuais),
// aplicando ref_pic_list_modification de curto prazo
// (idc 0/1, seccao 8.2.4.3.1) sobre a lista inicial completa
// do DPB e truncando a num_ref_l0_active. Entradas alem do
// DPB ficam a 0/-1; referencia-las e erro.
//
// Fora do ambito -> erro claro, nunca imagem errada:
//   MMCO (h264_mmco_count>0) e refmod de longo prazo (idc 2):
//   -9 (a marcacao por omissao da frente A e janela
//   deslizante; longo prazo fica para fase posterior).
//   num_ref_l0_active>4: -7 (teto do DPB). Sem referencias
//   no DPB: -8. Valor de sintaxe fora da norma (mb_type>30,
//   sub_mb_type>3, cbp codeNum>47, mb_qp_delta fora de
//   -26..25, ref_idx>=num_ref, |mvd|>8192, skip_run alem da
//   imagem): -10. Bitstream truncado/erro do leitor ou
//   dados alem do ultimo MB: -1.
//
// Contrato com a frente A (detalhe em h264-abi.md B2):
// globais/funcoes consumidos ja exportados por h264.S, mais
// h264_max_frame_num (.word = 1<<(log2_max_frame_num_minus4
// +4) do SPS ativo), que A tem de acrescentar; sem ele
// (valor 0) refmod com wrap de frame_num da -9.
// h264_decode_p_slice preserva x19-x28 e devolve w0=numero
// de MB descodificados na fatia ou negativo em erro.
//
// Desenvolvido por tiagoclc
// ============================================================

.ifdef H264_FRAME_SLOT
.equ PS_FRAME_SLOT, H264_FRAME_SLOT
.else
#ifndef PIOS_BOARD
#define PIOS_BOARD 3
#endif
#if PIOS_BOARD >= 4
.equ PS_FRAME_SLOT, 12441600    // = H264_FRAME_SLOT Pi 4/Pi 5
#else
.equ PS_FRAME_SLOT, 1382400     // = H264_FRAME_SLOT Pi 3
#endif
.endif

.macro PSGV r, v
    adrp    x16, \v
    add     x16, x16, :lo12:\v
    ldr     \r, [x16]
.endm
.macro PSSV v, r
    adrp    x16, \v
    add     x16, x16, :lo12:\v
    str     \r, [x16]
.endm
.macro PSGP r, v
    adrp    \r, \v
    add     \r, \r, :lo12:\v
.endm

.section .text,"ax",@progbits
.globl h264_decode_p_slice

// ------------------------------------------------------------
// ps_set_cur_mb: w0=endereco raster do MB. Poe
// h264_cur_mb/x/y. Clobbers w0-w3, x16.
// ------------------------------------------------------------
ps_set_cur_mb:
    PSSV    h264_cur_mb, w0
    PSGV    w1, h264_mb_w
    udiv    w2, w0, w1
    msub    w3, w2, w1, w0
    PSSV    h264_cur_mb_y, w2
    PSSV    h264_cur_mb_x, w3
    ret

// ------------------------------------------------------------
// ps_prefill_info: w0=tipo (1 inter, 2 skip). Escreve
// h264_mb_info do MB atual (QP ja posto por h264_set_mb_qp,
// slice/disable/offsets da fatia, mascaras a zero) antes da
// predicao inter; h264_finish_mb_info reescreve no fim com
// as mascaras reais e marca descodificado.
// Clobbers w1-w3, x2, x16.
// ------------------------------------------------------------
ps_prefill_info:
    PSGV    w1, h264_cur_mb
    PSGP    x2, h264_mb_info
    add     x2, x2, x1, lsl #4
    strb    w0, [x2]
    PSGV    w3, h264_mb_qp_cur
    strb    w3, [x2, #1]
    PSGV    w3, h264_qp_cb_cur
    strb    w3, [x2, #2]
    PSGV    w3, h264_qp_cr_cur
    strb    w3, [x2, #3]
    PSGV    w3, h264_cur_slice_id
    strh    w3, [x2, #4]
    strh    wzr, [x2, #6]
    strb    wzr, [x2, #8]
    PSGV    w3, h264_disable_deblock
    strb    w3, [x2, #9]
    PSGV    w3, h264_alpha_off
    strb    w3, [x2, #10]
    PSGV    w3, h264_beta_off
    strb    w3, [x2, #11]
    strb    wzr, [x2, #12]
    strb    wzr, [x2, #13]
    strh    wzr, [x2, #14]
    ret

// ------------------------------------------------------------
// ps_clear_mv_ref: MB atual intra -> mv=0, ref_idx=-1,
// ref_pic=-1 nos 16 blocos 4x4. Clobbers w0-w2, x1, x16.
// ------------------------------------------------------------
ps_clear_mv_ref:
    PSGV    w0, h264_cur_mb
    PSGP    x1, h264_mv
    add     x1, x1, x0, lsl #6
    mov     w2, #8
1:  str     xzr, [x1], #8
    subs    w2, w2, #1
    b.ne    1b
    mov     x2, #-1
    PSGP    x1, h264_ref_idx
    add     x1, x1, x0, lsl #4
    str     x2, [x1]
    str     x2, [x1, #8]
    PSGP    x1, h264_ref_pic
    add     x1, x1, x0, lsl #4
    str     x2, [x1]
    str     x2, [x1, #8]
    ret

// ------------------------------------------------------------
// ps_read_ref_idx: ref_idx_l0 te(v). w23=num_ref_l0_active
// (1..4, posto pelo chamador). -> w0=ref_idx ou -10.
// Preserva x19-x28.
// ------------------------------------------------------------
ps_read_ref_idx:
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    cmp     w23, #1
    b.eq    1f
    cmp     w23, #2
    b.ne    2f
    bl      h264_bs_bit             // te(v) x=1: valor = 1-bit
    eor     w0, w0, #1
    b       3f
2:  bl      h264_bs_ue              // te(v) x>1: ue(v)
    cmp     w0, w23
    b.hs    4f
3:  ldp     x29, x30, [sp], #16
    ret
1:  mov     w0, #0
    b       3b
4:  mov     w0, #-10
    b       3b

// ------------------------------------------------------------
// ps_read_mvd: x0=descritor. Le mvd_x/mvd_y se(v) e guarda
// i16 em +0/+2. -> w0=0 ou -10 (|mvd|>8192 nao cabe com
// seguranca no MV i16 da frente B). Preserva x19-x28.
// ------------------------------------------------------------
ps_read_mvd:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    str     x0, [sp, #16]
    bl      h264_bs_se
    add     w1, w0, #8192
    cmp     w1, #16384
    b.hi    9f                      // |mvd_x| > 8192
    str     w0, [sp, #24]
    bl      h264_bs_se
    add     w1, w0, #8192
    cmp     w1, #16384
    b.hi    9f                      // |mvd_y| > 8192
    ldr     x9, [sp, #16]
    ldr     w10, [sp, #24]
    strh    w10, [x9]
    strh    w0, [x9, #2]
    mov     w0, #0
    b       8f
9:  mov     w0, #-10
8:  ldp     x29, x30, [sp], #32
    ret

// ------------------------------------------------------------
// ps_build_ref_list: w0=num_ref_l0_active (1..4 validado
// pelo chamador). Constroi h264_ref_y/u/v[4],
// h264_ref_pic_id[4] e h264_ps_ref_slot[4] a partir do DPB
// da frente A, com refmod de curto prazo (norma 8.2.4.3:
// inserir em refIdxLX deslocando para a direita e
// compactar duplicados da pic inserida na cauda; seleccao
// repetida da mesma pic cria entradas duplicadas, como o
// x264 faz para weighted pred). -> w0=0 ou erro
// (-7 teto, -8 sem referencia, -9 MMCO/longo prazo,
// -10 sintaxe). Preserva x19-x28.
// ------------------------------------------------------------
ps_build_ref_list:
    stp     x29, x30, [sp, #-80]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0                 // num_ref_active
    PSGV    w0, h264_mmco_count
    cbnz    w0, .Lref_mmco
    PSGV    w20, h264_ref_count
    cmp     w20, #4
    b.gt    .Lref_teto
    cmp     w20, #0
    b.le    .Lref_sem
    // lista de trabalho: num_ref entradas (slots do DPB,
    // mais recente primeiro, truncada/preenchida com -1)
    // mais uma posicao scratch para o deslocamento do
    // refmod (norma 8.2.4.3 usa o indice num_ref)
    PSGP    x9, h264_ref_slots
    PSGP    x10, ps_work_slot
    PSGP    x11, h264_slot_frame_num
    PSGP    x12, ps_work_fn
    mov     w21, #0                 // i
1:  cmp     w21, #5
    b.ge    2f
    cmp     w21, w19                // i >= num_ref: -1
    b.ge    11f
    cmp     w21, w20                // i >= DPB: -1
    b.ge    11f
    ldr     w0, [x9, w21, uxtw #2]
    cmp     w0, #4
    b.hi    .Lref_sem               // slot invalido (unsigned)
    str     w0, [x10, w21, uxtw #2]
    ldr     w0, [x11, w0, uxtw #2]
    str     w0, [x12, w21, uxtw #2]
    b       12f
11: mov     w0, #-1
    str     w0, [x10, w21, uxtw #2]
    str     w0, [x12, w21, uxtw #2]
12: add     w21, w21, #1
    b       1b
2:  // ---- ref_pic_list_modification (curto prazo) ----
    PSGV    w21, h264_refmod_count
    cbz     w21, .Lref_fill
    PSGV    w22, h264_frame_num     // CurrPicNum
    PSGV    w23, h264_max_frame_num
    cbz     w23, .Lref_mmco         // A ainda nao exporta: -9
    mov     w24, w22                // picNumLXPred
    // w20=work_count, w21=ops restantes; num_ref guardado
    // em memoria porque x19 passa a ponteiro das ops.
    str     wzr, [sp, #64]          // refIdxLX
    PSSV    ps_num_ref_tmp, w19
    PSGP    x19, h264_refmod_ops    // ops ptr (avanca)
.Lref_mod_loop:
    cbz     w21, .Lref_mod_done
    ldr     w0, [x19]               // idc
    ldr     w1, [x19, #4]           // valor
    add     x19, x19, #8
    sub     w21, w21, #1
    cmp     w0, #2
    b.eq    .Lref_mmco              // longo prazo: -9
    cmp     w0, #1
    b.hi    .Lref_valor
    // abs_diff+1 tem de caber em MaxFrameNum
    add     w1, w1, #1
    cmp     w1, w23
    b.hi    .Lref_valor
    cbz     w0, 3f
    add     w24, w24, w1            // idc1: picNumLXNoWrap
    b       4f
3:  sub     w24, w24, w1            // idc0
4:  // picNumLX = wrap(picNumLXNoWrap) para [0,MaxFrameNum)
    mov     w0, w24
5:  cmp     w0, #0
    b.ge    6f
    add     w0, w0, w23
    b       5b
6:  cmp     w0, w23
    b.lt    7f
    sub     w0, w0, w23
    b       6b
7:  // procurar a pic no DPB (pode nao estar na lista
    // inicial truncada a num_ref) por frame_num
    PSGP    x9, h264_ref_slots
    PSGP    x11, h264_slot_frame_num
    mov     w1, #0                  // j no DPB
8:  cmp     w1, w20
    b.ge    .Lref_sem               // pic nao esta no DPB
    ldr     w3, [x9, w1, uxtw #2]   // slot
    cmp     w3, #4
    b.hi    .Lref_sem
    ldr     w2, [x11, w3, uxtw #2]
    cmp     w2, w0
    b.eq    9f
    add     w1, w1, #1
    b       8b
9:  // inserir em refIdxLX (norma 8.2.4.3): deslocar
    // [refIdxLX, num_ref) para a direita (scratch em
    // num_ref), colocar a pic, refIdxLX++, e compactar a
    // cauda removendo duplicados da pic inserida.
    // w3=slot alvo, w0=frame_num alvo.
    ldr     w2, [sp, #64]           // refIdxLX
    PSGV    w4, ps_num_ref_tmp
    cmp     w2, w4
    b.ge    .Lref_valor             // refIdx fora da lista
    PSGP    x10, ps_work_slot
    PSGP    x11, ps_work_fn
    mov     w5, w4                  // cIdx = num_ref
91: cmp     w5, w2
    b.le    92f
    sub     w6, w5, #1
    ldr     w7, [x10, w6, uxtw #2]
    str     w7, [x10, w5, uxtw #2]
    ldr     w7, [x11, w6, uxtw #2]
    str     w7, [x11, w5, uxtw #2]
    sub     w5, w5, #1
    b       91b
92: str     w3, [x10, w2, uxtw #2]
    str     w0, [x11, w2, uxtw #2]
    add     w2, w2, #1              // refIdxLX novo
    str     w2, [sp, #64]
    // compactar: nIdx=w2, cIdx=w2..num_ref inclusive
    mov     w5, w2                  // cIdx
    mov     w6, w2                  // nIdx
93: cmp     w5, w4
    b.gt    94f
    ldr     w7, [x11, w5, uxtw #2]
    cmp     w7, w0
    b.eq    95f                     // duplicado: saltar
    ldr     w7, [x10, w5, uxtw #2]
    str     w7, [x10, w6, uxtw #2]
    ldr     w7, [x11, w5, uxtw #2]
    str     w7, [x11, w6, uxtw #2]
    add     w6, w6, #1
95: add     w5, w5, #1
    b       93b
94: // limpar cauda alem de nIdx ate ao scratch
    cmp     w6, w4
    b.gt    .Lref_mod_loop
    mov     w7, #-1
    str     w7, [x10, w6, uxtw #2]
    str     w7, [x11, w6, uxtw #2]
    add     w6, w6, #1
    b       94b
.Lref_mod_done:
    PSGV    w19, ps_num_ref_tmp
.Lref_fill:
    // ---- preencher planos/pic_id, truncar a num_ref ----
    PSGV    w21, h264_stride_y
    PSGV    w22, h264_stride_c
    PSGV    w23, h264_mb_h
    lsl     w24, w23, #4
    mul     w24, w21, w24           // offset U no slot
    lsl     w23, w23, #3
    mul     w23, w22, w23           // tamanho plano chroma
    mov     w21, #0                 // i
1:  cmp     w21, #4
    b.ge    .Lref_ok
    mov     w0, #-1                 // slot
    cmp     w21, w19
    b.ge    2f
    PSGP    x9, ps_work_slot
    ldr     w0, [x9, w21, uxtw #2]
2:  PSGP    x9, h264_ps_ref_slot
    str     w0, [x9, w21, uxtw #2]
    PSGP    x9, h264_ref_pic_id
    str     w0, [x9, w21, uxtw #2]
    cmp     w0, #0
    b.lt    3f
    PSGP    x9, h264_frames_base
    movz    x10, #(PS_FRAME_SLOT & 0xFFFF)
    movk    x10, #((PS_FRAME_SLOT >> 16) & 0xFFFF), lsl #16
    movk    x10, #((PS_FRAME_SLOT >> 32) & 0xFFFF), lsl #32
    madd    x9, x0, x10, x9         // base Y do slot
    PSGP    x10, h264_ref_y
    str     x9, [x10, w21, uxtw #3]
    add     x11, x9, x24
    PSGP    x10, h264_ref_u
    str     x11, [x10, w21, uxtw #3]
    add     x11, x11, x23
    PSGP    x10, h264_ref_v
    str     x11, [x10, w21, uxtw #3]
    b       4f
3:  PSGP    x10, h264_ref_y
    str     xzr, [x10, w21, uxtw #3]
    PSGP    x10, h264_ref_u
    str     xzr, [x10, w21, uxtw #3]
    PSGP    x10, h264_ref_v
    str     xzr, [x10, w21, uxtw #3]
4:  add     w21, w21, #1
    b       1b
.Lref_ok:
    mov     w0, #0
    b       .Lref_ret
.Lref_teto:
    mov     w0, #-7
    b       .Lref_ret
.Lref_sem:
    mov     w0, #-8
    b       .Lref_ret
.Lref_mmco:
    mov     w0, #-9
    b       .Lref_ret
.Lref_valor:
    mov     w0, #-10
.Lref_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #80
    ret

// ------------------------------------------------------------
// h264_decode_p_slice: gancho da frente A. Cabecalho ja
// lido; globais da fatia postos (first_mb, qp_prev=slice QP,
// num_ref_l0_active, refmod/mmco, disable/offsets).
// -> w0=MB descodificados na fatia ou negativo.
// Preserva x19-x28.
// Pilha: desc[16] em sp+96, sub_type[4] sp+224,
// ref_part[4] sp+228.
// ------------------------------------------------------------
h264_decode_p_slice:
    stp     x29, x30, [sp, #-240]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    PSGV    w23, h264_num_ref_l0_active
    cmp     w23, #0
    b.le    .Lps_valor
    cmp     w23, #4
    b.gt    .Lps_teto
    mov     w0, w23
    bl      ps_build_ref_list
    cmp     w0, #0
    b.lt    .Lps_ret
    PSGV    w19, h264_first_mb      // mb atual
    PSGV    w21, h264_total_mbs
    cmp     w19, w21
    b.hs    .Lps_valor              // first_mb fora (unsigned)
    mov     w20, #0                 // descodificados
.Lps_loop:
    bl      h264_bs_ue              // mb_skip_run
    mov     w24, w0
    PSGV    w0, h264_bs_err
    cbnz    w0, .Lps_erro
    sub     w0, w21, w19            // MB restantes
    cmp     w24, w0
    b.hi    .Lps_valor              // skip alem da imagem
    // ---- MB P_Skip ----
.Lps_skip_loop:
    cbz     w24, .Lps_after_skip
    mov     w0, w19
    bl      ps_set_cur_mb
    PSGV    w0, h264_qp_prev
    bl      h264_set_mb_qp          // QP do skip = QPprev
    mov     w0, #0
    PSSV    h264_cur_mb_flags, w0
    mov     w0, #3
    PSSV    h264_mb_type_cur, w0    // inter (nao intra: ver abaixo)
    PSGP    x9, h264_mb_intra_kind
    mov     w0, #3
    strb    w0, [x9, w19, uxtw]
    mov     w0, #2
    bl      ps_prefill_info
    PSGV    w0, h264_cur_mb_x
    PSGV    w1, h264_cur_mb_y
    bl      h264_inter_skip
    cmp     w0, #0
    b.lt    .Lps_inter_erro
    mov     w0, #0
    mov     w1, #0
    bl      h264_parse_residual     // zera nnz/mascaras
    cmp     w0, #0
    b.lt    .Lps_ret
    mov     w0, #2
    bl      h264_finish_mb_info
    add     w19, w19, #1
    add     w20, w20, #1
    sub     w24, w24, #1
    b       .Lps_skip_loop
.Lps_after_skip:
    bl      h264_bs_more_rbsp
    cbz     w0, .Lps_done
    cmp     w19, w21
    b.ge    .Lps_erro               // dados alem do ultimo MB
    // ---- macroblock_layer ----
    mov     w0, w19
    bl      ps_set_cur_mb
    bl      h264_bs_ue              // mb_type
    mov     w25, w0
    PSGV    w0, h264_bs_err
    cbnz    w0, .Lps_erro
    cmp     w25, #30
    b.hi    .Lps_valor
    cmp     w25, #5
    b.ge    .Lps_intra
    // ---- inter 0..4: sintaxe de predicao ----
    cmp     w25, #3
    b.ge    .Lps_8x8
    // 16x16/16x8/8x16: refs primeiro, depois mvd
    cmp     w25, #0
    mov     w28, #1
    mov     w0, #2
    csel    w28, w28, w0, eq        // n_part
    mov     w24, #0                 // p
1:  cmp     w24, w28
    b.ge    2f
    bl      ps_read_ref_idx
    cmp     w0, #0
    b.lt    .Lps_ret
    add     x9, sp, #228
    strb    w0, [x9, w24, uxtw]
    add     w24, w24, #1
    b       1b
2:  mov     w24, #0
3:  cmp     w24, w28
    b.ge    .Lps_cbp
    add     x0, sp, #96
    add     x0, x0, w24, uxtw #3    // desc[p]
    bl      ps_read_mvd
    cmp     w0, #0
    b.lt    .Lps_ret
    add     x9, sp, #228
    ldrb    w0, [x9, w24, uxtw]     // ref_idx
    add     x9, sp, #96
    add     x9, x9, w24, uxtw #3
    strb    w0, [x9, #4]
    PSGP    x10, h264_ref_pic_id
    ldr     w0, [x10, w0, uxtw #2]
    strb    w0, [x9, #5]
    strb    wzr, [x9, #6]           // sub_tipo
    strb    wzr, [x9, #7]
    add     w24, w24, #1
    b       3b
.Lps_8x8:
    // sub_mb_type[4] (quadrantes em raster)
    mov     w24, #0
1:  cmp     w24, #4
    b.ge    2f
    bl      h264_bs_ue
    cmp     w0, #3
    b.hi    .Lps_valor
    add     x9, sp, #224
    strb    w0, [x9, w24, uxtw]
    add     w24, w24, #1
    b       1b
2:  // ref_idx[4] (ausente em P_8x8ref0)
    mov     w24, #0
3:  cmp     w24, #4
    b.ge    4f
    cmp     w25, #4
    b.eq    31f
    bl      ps_read_ref_idx
    cmp     w0, #0
    b.lt    .Lps_ret
    b       32f
31: mov     w0, #0
32: add     x9, sp, #228
    strb    w0, [x9, w24, uxtw]
    add     w24, w24, #1
    b       3b
4:  // mvd por quadrante/sub-particao, descritores em ordem
    mov     w24, #0                 // quadrante
    mov     w28, #0                 // indice descritor
5:  cmp     w24, #4
    b.ge    .Lps_cbp
    add     x9, sp, #224
    ldrb    w27, [x9, w24, uxtw]    // sub_tipo
    // NumSubMbPart: 8x8=1, 8x4=2, 4x8=2, 4x4=4
    cmp     w27, #0
    mov     w0, #1
    mov     w1, #2
    csel    w0, w0, w1, eq
    cmp     w27, #3
    mov     w1, #4
    csel    w0, w1, w0, eq
    str     w0, [sp, #232]          // n_sub
    str     wzr, [sp, #236]         // s
6:  ldr     w0, [sp, #236]
    ldr     w1, [sp, #232]
    cmp     w0, w1
    b.ge    7f
    add     x0, sp, #96
    add     x0, x0, w28, uxtw #3
    bl      ps_read_mvd
    cmp     w0, #0
    b.lt    .Lps_ret
    add     x9, sp, #228
    ldrb    w0, [x9, w24, uxtw]
    add     x9, sp, #96
    add     x9, x9, w28, uxtw #3
    strb    w0, [x9, #4]
    PSGP    x10, h264_ref_pic_id
    ldr     w0, [x10, w0, uxtw #2]
    strb    w0, [x9, #5]
    strb    w27, [x9, #6]
    strb    wzr, [x9, #7]
    add     w28, w28, #1
    ldr     w0, [sp, #236]
    add     w0, w0, #1
    str     w0, [sp, #236]
    b       6b
7:  add     w24, w24, #1
    b       5b
.Lps_cbp:
    bl      h264_bs_ue              // coded_block_pattern me
    cmp     w0, #47
    b.hi    .Lps_valor
    PSGP    x9, ps_cbp_inter
    ldrb    w26, [x9, w0, uxtw]     // cbp
    PSGV    w27, h264_qp_prev
    cbz     w26, 2f
    bl      h264_bs_se              // mb_qp_delta
    cmp     w0, #-26
    b.lt    .Lps_valor
    cmp     w0, #25
    b.gt    .Lps_valor
    add     w27, w27, w0
    add     w27, w27, #52
    cmp     w27, #52
    b.lt    1f
    sub     w27, w27, #52
1:  cmp     w27, #52
    b.lt    2f
    sub     w27, w27, #52
2:  PSGV    w0, h264_bs_err
    cbnz    w0, .Lps_erro
    mov     w0, w27
    bl      h264_set_mb_qp
    PSSV    h264_qp_prev, w27
    mov     w0, #0
    PSSV    h264_cur_mb_flags, w0
    // h264_mb_type_cur>2 = MB atual inter. Sem isto ficava o
    // valor intra (0/1/2) do MB anterior e, com
    // constrained_intra_pred_flag=1, o nucleo (h264_mb_avail)
    // tratava os vizinhos inter deste MB inter como
    // indisponiveis na derivacao de nC, dessincronizando o
    // CAVLC do residuo (rc=-1 no frame 1). A restricao
    // constrained-intra so se aplica a MB intra atuais, que
    // h264_decode_intra_mb marca com 0/1/2.
    mov     w0, #3
    PSSV    h264_mb_type_cur, w0
    mov     w0, #1
    PSSV    h264_mb_is_inter, w0    // listas inter do residuo
    PSGP    x9, h264_mb_intra_kind
    mov     w0, #3
    strb    w0, [x9, w19, uxtw]
    mov     w0, #1
    bl      ps_prefill_info
    PSGV    w0, h264_cur_mb_x
    PSGV    w1, h264_cur_mb_y
    mov     w2, w25                 // tipo inter = mb_type
    add     x3, sp, #96             // descritores
    bl      h264_inter_mb
    cmp     w0, #0
    b.lt    .Lps_inter_erro
    mov     w0, w26
    mov     w1, #0
    bl      h264_parse_residual
    cmp     w0, #0
    b.lt    .Lps_ret
    mov     w0, #0
    bl      h264_add_residual_luma
    bl      h264_add_residual_chroma
    mov     w0, #1
    bl      h264_finish_mb_info
    b       .Lps_mb_done
.Lps_intra:
    sub     w0, w25, #5             // retirar desvio P
    bl      h264_decode_intra_mb
    cmp     w0, #0
    b.lt    .Lps_ret
    bl      ps_clear_mv_ref
.Lps_mb_done:
    add     w19, w19, #1
    add     w20, w20, #1
    bl      h264_bs_more_rbsp
    cbz     w0, .Lps_done
    cmp     w19, w21
    b.ge    .Lps_erro
    b       .Lps_loop
.Lps_done:
    mov     w0, w20
    b       .Lps_ret
.Lps_inter_erro:
    cmp     w0, #-2                 // ref invalida/plano nulo
    mov     w0, #-8
    mov     w1, #-1
    csel    w0, w0, w1, eq
    b       .Lps_ret
.Lps_teto:
    mov     w0, #-7
    b       .Lps_ret
.Lps_valor:
    mov     w0, #-10
    b       .Lps_ret
.Lps_erro:
    mov     w0, #-1
.Lps_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x25, x26, [sp, #64]
    ldp     x27, x28, [sp, #80]
    ldp     x29, x30, [sp], #240
    ret

// coded_block_pattern me(v), tabela inter da norma
// (Table 9-4; igual a h264_cbp_inter de h264_tables.inc,
// copia local para nao depender da ordem de .include).
.section .rodata,"a",@progbits
ps_cbp_inter:
    .byte 0,16,1,2,4,8,32,3,5,10,12,15,47,7,11,13
    .byte 14,6,9,31,35,37,42,44,33,34,36,40,39,43,45,46
    .byte 17,18,20,24,19,21,26,28,23,27,29,30,22,25,38,41

// ------------------------------------------------------------
// Estado da frente B2. h264_ref_y/u/v[4] e
// h264_ref_pic_id[4] sao definidos AQUI (a frente A nao os
// define; nao duplicar). h264_ps_ref_slot[4] = slot DPB de
// cada entrada da lista (-1 vazia), para testes/depuracao.
// ------------------------------------------------------------
.section .bss,"aw",@nobits
.align 3
.globl h264_ref_y
.globl h264_ref_u
.globl h264_ref_v
.globl h264_ref_pic_id
.globl h264_ps_ref_slot
h264_ref_y:       .space 4*8
h264_ref_u:       .space 4*8
h264_ref_v:       .space 4*8
h264_ref_pic_id:  .space 4*4
h264_ps_ref_slot: .space 4*4
ps_work_slot:     .space 5*4
ps_work_fn:       .space 5*4
ps_num_ref_tmp:   .space 4
