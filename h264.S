// ============================================================
// H.264/AVC Constrained Baseline + subconjunto Main/High
// (fase 5 da v0.9: predicao ponderada explicita em fatias P
// e scaling_list 4x4 no SPS/PPS; ver docs/plano-h264.md
// 3.1-3.6 e a ABI interna). Nucleo intra (frente A).
// Assembly AArch64 nosso, sem bibliotecas.
//
// Inclui: leitor de bits MSB-first com fim verificado,
// EBSP->RBSP (remocao de bytes de emulacao 00 00 03), NAL
// Annex B e length-prefixed, SPS/PPS (ate 32 SPS / 256 PPS),
// cabecalho de fatia I (e cabecalho P completo para a frente
// B), CAVLC completo (coeff_token/total_zeros/run_before das
// arvores geradas em h264_tables.inc por
// tools/make_h264_tables.py), residuo, requantizacao com
// scaling_list 4x4 (LevelScale=weightScale*normAdjust,
// listas intra/inter Y/Cb/Cr do SPS/PPS com fallback e
// use_default; sem listas, weightScale=16 plano), IDCT 4x4
// inteira da
// norma, Hadamard DC luma 4x4 e chroma 2x2, predicao intra
// luma 16x16/4x4 (9 modos) e chroma 8x8, I_PCM, DPB basico
// (imagem atual + ate 4 referencias, janela deslizante, IDR
// limpa referencias).
//
// Perfis aceites: 66 (Baseline), 77 (Main) e 100 (High),
// mas so o subconjunto CAVLC, fatias I/P, 4:2:0 8 bits,
// progressivo, sem transformada 8x8 -- e esse subconjunto
// que traz weighted_pred (Main) e scaling_list (High).
// Fora do ambito -> erro claro, nunca crash nem imagem
// errada: outro perfil, CABAC, FMO/ASO
// (num_slice_groups>1), fatias B/SP/SI (incl. ponderacao
// bipred), entrelacado/campos, chroma != 4:2:0 ou bit
// depth != 8, transformada 8x8, qpprime transform bypass,
// redundant_pic_cnt, dimensoes acima do teto da placa (Pi 3: 1280x720;
// Pi 4/Pi 5: 3840x2160),
// max_num_ref_frames > 4.
//
// API publica:
//   h264_reset      limpa SPS/PPS/DPB/estado.
//   h264_decode_au  x0=ptr, x1=tamanho, x2=formato
//                   (0=Annex B, 1/2/4=lengthSize). ->
//                   x0=0 frame pronto, 1=sem frame (so
//                   SPS/PPS/SEI/AUD ou fatia parcial),
//                   negativo=erro (codigos abaixo).
//   h264_frame_info -> x0=largura, x1=altura, x2=stride Y,
//                   x3=ptr Y, x4=ptr U, x5=ptr V, x6=stride C.
//                   Planos YUV420p da imagem atual; stride Y
//                   = mb_w*16, stride C = mb_w*8. Deblocking
//                   aplicado se h264_deblock_frame estiver
//                   ligado (frente B) e a fatia o pedir;
//                   h264_deblock_applied diz se foi aplicado.
//
// Codigos de erro (h264_last_error guarda o ultimo):
//   -1 entrada invalida/truncada ou sintaxe impossivel
//   -2 perfil nao suportado (so 66/77/100, subconjunto
//      CAVLC I/P sem 8x8; ver acima)
//   -3 CABAC nao suportado
//   -4 FMO/ASO nao suportado
//   -5 tipo de fatia nao suportado (B/SP/SI, ou P sem a
//      frente inter ligada)
//   -6 entrelacado/campos ou formato de chroma/bit depth
//   -7 teto excedido (dimensoes, referencias, NAL grande)
//   -8 SPS/PPS em falta ou imagem incompleta
//   -9 8x8/redundant/bipred/qpprime-bypass nao suportado
//  -10 valor de sintaxe fora do intervalo da norma
//
// Estado exportado para as frentes B/D (prefixo h264_):
//   h264_width/height/mb_w/mb_h/stride_y/stride_c .word
//   h264_cur_y/u/v .quad, h264_cur_slot, h264_ref_count,
//   h264_ref_slots[4] (slots, [0]=referencia mais recente),
//   h264_slot_frame_num[5], h264_slot_poc[5],
//   h264_frames_base (slots de FRAME_SLOT_SIZE bytes; planos
//   dentro do slot: Y, depois U, depois V, com os strides
//   acima e alturas mb_h*16 / mb_h*8),
//   h264_mb_info 16 bytes/MB raster (definido em
//   h264_deblock.S da frente B; aqui so referencia externa,
//   layout no cabecalho de la: tipo 0=intra 1=inter
//   2=P_Skip 3=indisponivel, QP luma/Cb/Cr, slice_id u16,
//   mascara coeficientes luma u16 raster, mascara chroma,
//   disable_deblock, offsets alpha/beta i8, flags),
//   h264_mb_decoded u8[MB], h264_nnz u8[MB][24] (16 luma
//   ordem de varrimento de blocos, 4 Cb, 4 Cr; em I_16x16 o
//   nnz luma e o dos AC), h264_intra4_modes u8[MB][16],
//   h264_mb_intra_kind u8[MB] (0=I4 1=I16 2=I_PCM 3=inter),
//   h264_cur_mb/x/y, h264_qp_prev, h264_mb_qp_cur,
//   h264_slice_type (mod 5), h264_first_mb, h264_frame_num,
//   h264_idr_flag, h264_nal_ref_idc, h264_poc_cur,
//   h264_num_ref_l0/l1_active, h264_disable_deblock,
//   h264_alpha_off/beta_off, h264_constrained_intra,
//   h264_mmco_count + h264_mmco_ops[16][3] .word (op,arg1,
//   arg2 da fatia atual; marcacao aplicada por omissao e a
//   janela deslizante - ver h264_ref_marking abaixo),
//   h264_refmod_count + h264_refmod_ops[32][2] .word
//   (modification_of_pic_nums_idc, valor; lista L0),
//   h264_weighted_pred .word (PPS da fatia atual),
//   h264_wpred_denom_luma/chroma .word (0..7) e tabelas
//   da fatia P h264_wpred_luma_w/o[4] .word,
//   h264_wpred_chroma_w/o[4][2] .word (peso/offset por
//   ref_idx L0; a frente inter aplica-os na MC),
//   h264_mb_is_inter .word (0 intra, 1 inter; escolhe a
//   scaling_list intra/inter do residuo).
//
// Ganchos fracos (weak) para a frente B; sem ela, fatias P
// dao erro -5 e nao ha deblocking:
//   h264_decode_p_slice: chamado com o cabecalho da fatia P
//     ja lido e o leitor de bits em h264_bs_* posicionado nos
//     dados da fatia. Deve descodificar os MB a partir de
//     h264_first_mb, preencher mb_info/decoded/nnz, usar
//     h264_decode_intra_mb (mb_type ja sem o desvio +5 das
//     fatias P) para MB intra e h264_parse_residual +
//     h264_add_residual_luma/chroma para o residuo inter.
//     -> w0 = numero de MB descodificados na fatia ou
//     negativo em erro. Preserva x19-x28.
//   h264_deblock_frame: sem argumentos, filtra a imagem
//     atual no sitio -> w0=0 ok.
//   h264_ref_marking: se presente, substitui a marcacao por
//     omissao no fim da imagem (deve gerir h264_ref_slots/
//     count, incluindo inserir o slot atual se for
//     referencia; h264_nal_ref_idc e h264_mmco_* estao
//     postos). -> w0=0 ok.
//
// Funcoes internas exportadas (convencao: preservam
// x19-x28, argumentos em w/x0..):
//   h264_bs_u(w0=n)->w0, h264_bs_bit, h264_bs_ue, h264_bs_se,
//   h264_bs_more_rbsp()->w0, h264_bs_align
//   h264_cavlc_block(x0=out i32[16] ordem de varrimento,
//     w1=nC, w2=maxNumCoeff) -> w0=TotalCoeff ou -1
//   h264_nC_luma(w0=bloco 0..15), h264_nC_luma_dc(),
//   h264_nC_chroma(w0=comp, w1=bloco 0..3), h264_mb_avail(w0)
//   h264_decode_intra_mb(w0=mb_type 0..25) -> 0/erro
//   h264_parse_residual(w0=cbp, w1=intra16) -> 0/erro
//   h264_add_residual_luma(w0=intra16),
//   h264_add_residual_chroma(), h264_set_mb_qp(w0=qp),
//   h264_finish_mb_info(w0=tipo deblock) preenche mb_info
//     do MB atual e marca descodificado (o chamador poe
//     h264_cur_luma_coeff_mask/chroma_mask e qp antes).
//
// Desenvolvido por tiagoclc
// ============================================================

// Teto por placa em tempo de compilacao (PIOS_BOARD vem do
// Makefile/boot.S; testes isolados passam -DPIOS_BOARD=4/5).
// Pi 3: 1280x720. Pi 4/Pi 5: 3840x2160 (240x135 MB), DPB
// atual + 4 referencias; o BSS continua abaixo de PIA_BASE
// (assert no linker.ld). Fluidez nao e prometida: ver README.
.ifndef H264_MAX_MB_W
// Compilacao isolada (testes): -DPIOS_BOARD=4/5 sobe o teto;
// no kernel as constantes vem do boot.S (ver acima).
#ifndef PIOS_BOARD
#define PIOS_BOARD 3
#endif
#if PIOS_BOARD >= 4
.equ H264_MAX_MB_W, 240
.equ H264_MAX_MB_H, 135
.equ H264_MAX_MBS, 32400
.equ H264_FRAME_SLOT, 12441600     // 3840x2160 YUV420p
#else
.equ H264_MAX_MB_W, 80
.equ H264_MAX_MB_H, 45
.equ H264_MAX_MBS, 3600
.equ H264_FRAME_SLOT, 1382400      // 1280x720 YUV420p
#endif
.endif
.equ H264_RBSP_CAP, 4194304
.equ H264_SPS_SIZE, 128
.equ H264_PPS_SIZE, 128

// SPS (offsets .word)
.equ SPS_VALID, 0
.equ SPS_PROFILE, 4
.equ SPS_LEVEL, 8
.equ SPS_LOG2FN, 12
.equ SPS_POC_TYPE, 16
.equ SPS_LOG2POC, 20
.equ SPS_MAXREF, 24
.equ SPS_MBW, 28
.equ SPS_MBH, 32
.equ SPS_CROPL, 36
.equ SPS_CROPR, 40
.equ SPS_CROPT, 44
.equ SPS_CROPB, 48
.equ SPS_DIRECT8, 52
.equ SPS_WIDTH, 56
.equ SPS_HEIGHT, 60
.equ SPS_GAPS, 64
.equ SPS_POC_DELTA0, 68
.equ SPS_SCALING_PRESENT, 72

// PPS (offsets .word)
.equ PPS_VALID, 0
.equ PPS_SPS, 4
.equ PPS_ENTROPY, 8
.equ PPS_BOTTOM, 12
.equ PPS_GROUPS, 16
.equ PPS_REFL0, 20
.equ PPS_REFL1, 24
.equ PPS_WPRED, 28
.equ PPS_WBIPRED, 32
.equ PPS_INITQP, 36
.equ PPS_INITQS, 40
.equ PPS_CHROMA_OFF, 44
.equ PPS_DEBLOCK_CTRL, 48
.equ PPS_CONSTRAINED, 52
.equ PPS_REDUNDANT, 56
.equ PPS_T8X8, 60
.equ PPS_SCALING, 64
.equ PPS_CHROMA_OFF2, 68

.macro HGV r, v
    adrp    x16, \v
    add     x16, x16, :lo12:\v
    ldr     \r, [x16]
.endm
.macro HSV v, r
    adrp    x16, \v
    add     x16, x16, :lo12:\v
    str     \r, [x16]
.endm
.macro HGP r, v
    adrp    \r, \v
    add     \r, \r, :lo12:\v
.endm

.section .text,"ax",@progbits
// Na TU do kernel (boot.S define PIOS_H264_TU_ASM) o media.S
// ja declara a API como fraca e a frente B define os ganchos
// como globais: redeclarar mudaria o binding (erro do
// assembler). Isolado, a API e global e os ganchos fracos
// (ausentes = 0, erro claro/sem deblocking).
.ifndef PIOS_H264_TU_ASM
.globl h264_reset
.globl h264_decode_au
.globl h264_frame_info
.weak h264_decode_p_slice
.weak h264_deblock_frame
.endif
.weak h264_ref_marking

// ------------------------------------------------------------
// h264_reset
// ------------------------------------------------------------
h264_reset:
    HGP     x0, h264_sps_array
    mov     x1, #(32*H264_SPS_SIZE/8)
1:  str     xzr, [x0], #8
    subs    x1, x1, #1
    b.ne    1b
    HGP     x0, h264_pps_array
    mov     x1, #(256*H264_PPS_SIZE/8)
2:  str     xzr, [x0], #8
    subs    x1, x1, #1
    b.ne    2b
    HGP     x0, h264_state_zero
    HGP     x1, h264_state_zero_end
3:  cmp     x0, x1
    b.ge    4f
    str     xzr, [x0], #8
    b       3b
4:  mov     w0, #-1
    HSV     h264_cur_slot, w0
    ret

// ------------------------------------------------------------
// h264_frame_info
// ------------------------------------------------------------
h264_frame_info:
    HGV     w0, h264_width
    HGV     w1, h264_height
    HGV     w2, h264_stride_y
    HGV     x3, h264_cur_y
    HGV     x4, h264_cur_u
    HGV     x5, h264_cur_v
    HGV     w6, h264_stride_c
    ret

// ------------------------------------------------------------
// h264_decode_au: x0=ptr x1=tamanho x2=formato
// ------------------------------------------------------------
h264_decode_au:
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x0                 // ptr
    mov     x20, x1                 // fim (offset)
    mov     x21, x2                 // formato
    mov     x22, #0                 // offset atual
    mov     w23, #1                 // resultado: sem frame
    cbz     x19, .Lau_invalido
    cmp     x20, #0
    b.le    .Lau_invalido
    cmp     x21, #0
    b.eq    .Lau_annexb
    cmp     x21, #1
    b.eq    .Lau_len
    cmp     x21, #2
    b.eq    .Lau_len
    cmp     x21, #4
    b.eq    .Lau_len
    b       .Lau_invalido

.Lau_len:
    cmp     x22, x20
    b.ge    .Lau_fim
    // comprimento big-endian de x21 bytes
    mov     x0, #0                  // len NAL
    mov     x1, #0                  // i
1:  cmp     x1, x21
    b.ge    2f
    add     x2, x22, x1
    cmp     x2, x20
    b.ge    .Lau_invalido
    ldrb    w3, [x19, x2]
    lsl     x0, x0, #8
    orr     x0, x0, x3
    add     x1, x1, #1
    b       1b
2:  add     x22, x22, x21
    cbz     x0, .Lau_len            // NAL vazio: saltar
    add     x1, x22, x0
    cmp     x1, x20
    b.gt    .Lau_invalido
    add     x24, x22, x0            // proximo offset
    add     x0, x19, x22
    mov     x1, x24
    sub     x1, x1, x22
    bl      h264_handle_nal
    mov     x22, x24
    cmp     w0, #0
    b.lt    .Lau_erro
    cmp     w0, #2
    b.ne    .Lau_len
    mov     w23, #0
    b       .Lau_len

.Lau_annexb:
    // procurar codigo de inicio a partir de x22
    bl      h264_find_start         // x19 base x20 fim x22 de
    cmp     x0, #0                 // -> x0=offset NAL ou -1
    b.lt    .Lau_fim
    mov     x24, x0                 // inicio do NAL
    // fim: proximo codigo de inicio ou fim do buffer
    mov     x22, x24
    bl      h264_find_start
    cmp     x0, #0
    b.lt    1f
    // x1 = inicio do codigo seguinte = fim bruto deste NAL;
    // o proximo scan recomeca no codigo de inicio
    mov     x22, x1
    b       2f
1:  mov     x1, x20
    mov     x22, x20
2:  // x1=fim bruto do NAL; aparar zeros finais
    cmp     x1, x24
    b.le    3f
    sub     x2, x1, #1
    ldrb    w3, [x19, x2]
    cbnz    w3, 3f
    mov     x1, x2
    b       2b
3:  cmp     x1, x24
    b.le    .Lau_annexb             // NAL vazio
    sub     x1, x1, x24
    add     x0, x19, x24
    bl      h264_handle_nal
    cmp     w0, #0
    b.lt    .Lau_erro
    cmp     w0, #2
    b.ne    .Lau_annexb
    mov     w23, #0
    b       .Lau_annexb

.Lau_fim:
    mov     w0, w23
    b       .Lau_ret
.Lau_invalido:
    mov     w0, #-1
    HSV     h264_last_error, w0
    b       .Lau_ret
.Lau_erro:
    HSV     h264_last_error, w0
.Lau_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #64
    ret

// h264_find_start: x19=base x20=tamanho x22=de
//   -> x0=offset apos codigo de inicio (ou -1),
//      x1=offset do inicio do codigo (primeiro 00)
// Procura 00 00 01 (o 00 extra de 00 00 00 01 fica como
// zero final do NAL anterior e e aparado).
h264_find_start:
    mov     x0, x22
1:  add     x2, x0, #2
    cmp     x2, x20
    b.ge    9f
    ldrb    w3, [x19, x0]
    cbnz    w3, 2f
    add     x2, x0, #1
    ldrb    w3, [x19, x2]
    cbnz    w3, 2f
    add     x2, x0, #2
    ldrb    w3, [x19, x2]
    cmp     w3, #1
    b.ne    2f
    mov     x1, x0
    add     x0, x0, #3
    ret
2:  add     x0, x0, #1
    b       1b
9:  mov     x0, #-1
    ret

// ------------------------------------------------------------
// h264_handle_nal: x0=ptr x1=tamanho (com cabecalho NAL)
//   -> w0=0 ok, 2 frame completo, negativo erro
// ------------------------------------------------------------
h264_handle_nal:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #1
    b.lt    .Lnal_invalido
    ldrb    w21, [x19]
    tst     w21, #0x80              // forbidden_zero_bit
    b.ne    .Lnal_invalido
    and     w22, w21, #31           // nal_unit_type
    lsr     w21, w21, #5
    and     w21, w21, #3            // nal_ref_idc
    HSV     h264_nal_ref_idc, w21
    cmp     w22, #7
    b.eq    .Lnal_rbsp
    cmp     w22, #8
    b.eq    .Lnal_rbsp
    cmp     w22, #1
    b.eq    .Lnal_rbsp
    cmp     w22, #5
    b.eq    .Lnal_rbsp
    // SEI(6) AUD(9) fim seq/fluxo(10/11) filler(12) e
    // restantes: ignorar com seguranca
    mov     w0, #0
    b       .Lnal_ret
.Lnal_rbsp:
    add     x0, x19, #1
    sub     x1, x20, #1
    bl      h264_ebsp_to_rbsp       // -> x0=len RBSP ou -7
    cmp     x0, #0
    b.lt    .Lnal_ret
    mov     x1, x0
    HGP     x0, h264_rbsp_buf
    bl      h264_bs_init
    cmp     w22, #7
    b.eq    .Lnal_sps
    cmp     w22, #8
    b.eq    .Lnal_pps
    // fatia
    cmp     w22, #5
    cset    w0, eq
    HSV     h264_idr_flag, w0
    bl      h264_parse_slice
    b       .Lnal_ret
.Lnal_sps:
    bl      h264_parse_sps
    b       .Lnal_ret
.Lnal_pps:
    bl      h264_parse_pps
    b       .Lnal_ret
.Lnal_invalido:
    mov     w0, #-1
.Lnal_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #48
    ret

// h264_ebsp_to_rbsp: x0=src x1=len -> x0=len RBSP ou -7
// Remove o 03 de cada 00 00 03.
h264_ebsp_to_rbsp:
    cmp     x1, #H264_RBSP_CAP
    b.gt    9f
    HGP     x2, h264_rbsp_buf       // dst
    mov     x3, #0                  // i src
    mov     x4, #0                  // j dst
1:  cmp     x3, x1
    b.ge    8f
    ldrb    w5, [x0, x3]
    cmp     w5, #3
    b.ne    2f
    cmp     x3, #2
    b.lt    2f
    sub     x6, x3, #1
    ldrb    w7, [x0, x6]
    cbnz    w7, 2f
    sub     x6, x3, #2
    ldrb    w7, [x0, x6]
    cbnz    w7, 2f
    add     x3, x3, #1              // saltar o 03
    b       1b
2:  strb    w5, [x2, x4]
    add     x3, x3, #1
    add     x4, x4, #1
    b       1b
8:  mov     x0, x4
    ret
9:  mov     x0, #-7
    ret

// ------------------------------------------------------------
// Leitor de bits MSB-first sobre o RBSP, fim verificado.
// Alem do fim devolve 0 e poe h264_bs_err=1.
// ------------------------------------------------------------
.globl h264_bs_u
.globl h264_bs_bit
.globl h264_bs_ue
.globl h264_bs_se
.globl h264_bs_more_rbsp
.globl h264_bs_align

// h264_bs_init: x0=ptr x1=len bytes
h264_bs_init:
    HSV     h264_bs_ptr, x0
    HSV     h264_bs_len, x1
    mov     w2, #0
    HSV     h264_bs_pos, w2
    HSV     h264_bs_err, w2
    // posicao do bit de paragem (ultimo bit a 1 do RBSP)
    mov     x2, x1
1:  cbz     x2, 4f
    sub     x2, x2, #1
    ldrb    w3, [x0, x2]
    cbz     w3, 1b
    // bit mais baixo a 1 dentro do byte (bit de paragem)
    mov     w4, #0
2:  mov     w5, #1
    lsl     w5, w5, w4
    tst     w3, w5
    b.ne    3f
    add     w4, w4, #1
    b       2b
3:  lsl     x2, x2, #3
    mov     w5, #7
    sub     w5, w5, w4
    add     x2, x2, x5
    HSV     h264_bs_trailing, w2
    ret
4:  mov     w2, #0
    HSV     h264_bs_trailing, w2
    ret

h264_bs_bit:
    HGV     w0, h264_bs_pos
    HGV     x1, h264_bs_len
    lsl     x1, x1, #3
    cmp     x0, x1
    b.ge    9f
    HGV     x2, h264_bs_ptr
    lsr     w3, w0, #3
    ldrb    w3, [x2, w3, uxtw]
    and     w4, w0, #7
    mov     w5, #7
    sub     w4, w5, w4
    lsr     w3, w3, w4
    and     w3, w3, #1
    add     w0, w0, #1
    HSV     h264_bs_pos, w0
    mov     w0, w3
    ret
9:  mov     w0, #1
    HSV     h264_bs_err, w0
    mov     w0, #0
    ret

// h264_bs_u: w0=n (0..32) -> w0=valor
h264_bs_u:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     w19, w0
    mov     w20, #0
1:  cbz     w19, 2f
    bl      h264_bs_bit
    lsl     w20, w20, #1
    orr     w20, w20, w0
    sub     w19, w19, #1
    b       1b
2:  mov     w0, w20
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

h264_bs_ue:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     w19, #0                 // zeros iniciais
1:  bl      h264_bs_bit
    cbnz    w0, 2f
    add     w19, w19, #1
    cmp     w19, #31
    b.le    1b
    mov     w0, #1
    HSV     h264_bs_err, w0
    mov     w0, #0
    b       3f
2:  mov     w0, w19
    bl      h264_bs_u
    mov     w1, #1
    lsl     w1, w1, w19
    sub     w1, w1, #1
    add     w0, w0, w1
3:  ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

h264_bs_se:
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    bl      h264_bs_ue
    tst     w0, #1
    b.eq    1f
    add     w0, w0, #1
    lsr     w0, w0, #1
    b       2f
1:  lsr     w0, w0, #1
    neg     w0, w0
2:  ldp     x29, x30, [sp], #16
    ret

h264_bs_more_rbsp:
    HGV     w0, h264_bs_pos
    HGV     w1, h264_bs_trailing
    cmp     w0, w1
    cset    w0, lt
    ret

h264_bs_align:
    HGV     w0, h264_bs_pos
    add     w0, w0, #7
    and     w0, w0, #-8
    HSV     h264_bs_pos, w0
    ret

// ------------------------------------------------------------
// scaling_list 4x4 (norma 7.3.2.1.1.1 / 7.4.2.1.1, tabela
// 7-2). Listas guardadas em ordem de varrimento (a ordem
// transmitida), 6 listas de 16 bytes: 0 intra Y, 1 intra
// Cb, 2 intra Cr, 3 inter Y, 4 inter Cb, 5 inter Cr.
// Fall-back A (lista ausente no SPS, ou use_default no
// SPS/PPS): 0=Default_4x4_Intra, 3=Default_4x4_Inter,
// 1/2/4/5=lista anterior ja derivada (Cb herda de Y, Cr
// herda de Cb). Fall-back B (lista ausente no PPS com
// seq_scaling_matrix_present=1): 0/3 = lista do SPS (ja
// copiada para o tmp do PPS), chroma = lista anterior.
// Sem seq_scaling no SPS, lista ausente no PPS cai para o
// fall-back A -- e assim que o x264 sinaliza cqm=jvt
// (pic_scaling_present=1, todas ausentes = matrizes por
// omissao). Sem scaling nenhum: plano, weightScale=16.
// ------------------------------------------------------------

// h264_scaling_flat: x0=dst (96 bytes) = 16 em tudo
h264_scaling_flat:
    mov     w1, #16
    mov     x2, #96
1:  strb    w1, [x0], #1
    subs    x2, x2, #1
    b.ne    1b
    ret

// h264_scaling_copy96: x0=dst x1=src (96 bytes)
h264_scaling_copy96:
    mov     x2, #96
1:  ldrb    w3, [x1], #1
    strb    w3, [x0], #1
    subs    x2, x2, #1
    b.ne    1b
    ret

// h264_scaling_fallback_a: x0=base das 6 listas, w1=i
h264_scaling_fallback_a:
    add     x2, x0, x1, lsl #4      // dst
    cmp     w1, #0
    b.eq    1f
    cmp     w1, #3
    b.eq    2f
    sub     w1, w1, #1
    add     x3, x0, x1, lsl #4      // lista anterior
    b       3f
1:  HGP     x3, h264_default_scaling4_intra
    b       3f
2:  HGP     x3, h264_default_scaling4_inter
3:  mov     x4, #16
4:  ldrb    w5, [x3], #1
    strb    w5, [x2], #1
    subs    x4, x4, #1
    b.ne    4b
    ret

// h264_parse_scaling_list: x0=dst (bytes, ordem de
// varrimento), w1=tamanho (16 ou 64) ->
// w0=use_default (0/1) ou -10 (delta_scale fora de
// -128..127). Preserva x19-x28.
h264_parse_scaling_list:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0                 // dst
    mov     w20, #8                 // lastScale
    mov     w21, #8                 // nextScale
    mov     w22, #0                 // j
    str     w1, [sp, #44]           // tamanho
    str     wzr, [sp, #40]          // use_default
1:  ldr     w0, [sp, #44]
    cmp     w22, w0
    b.ge    4f
    cbz     w21, 3f                 // nextScale=0: sem delta
    bl      h264_bs_se              // delta_scale
    cmp     w0, #-128
    b.lt    9f
    cmp     w0, #127
    b.gt    9f
    add     w21, w20, w0
    and     w21, w21, #255          // (last+delta+256)%256
    cbnz    w22, 3f
    cmp     w21, #0                 // j=0 e nextScale=0:
    cset    w0, eq                  // use_default
    str     w0, [sp, #40]
3:  cbz     w21, 31f
    mov     w0, w21
    b       32f
31: mov     w0, w20                 // valor = lastScale
32: strb    w0, [x19, w22, uxtw]
    mov     w20, w0
    add     w22, w22, #1
    b       1b
4:  ldr     w0, [sp, #40]           // use_default
    b       8f
9:  mov     w0, #-10
8:  ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret

// ------------------------------------------------------------
// SPS: perfis 66/77 (sintaxe igual) e 100 (campos extra
// chroma/bit depth/scaling); resto erro claro.
// ------------------------------------------------------------
h264_parse_sps:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    HGP     x19, h264_sps_tmp
    mov     x0, #0
1:  str     xzr, [x19, x0]
    add     x0, x0, #8
    cmp     x0, #H264_SPS_SIZE
    b.lt    1b
    HGP     x0, h264_sps_scaling_tmp
    bl      h264_scaling_flat       // sem listas: plano 16
    mov     w0, #8
    bl      h264_bs_u               // profile_idc
    cmp     w0, #66
    b.eq    11f
    cmp     w0, #77
    b.eq    11f
    cmp     w0, #100
    b.ne    .Lsps_perfil
11: str     w0, [x19, #SPS_PROFILE]
    mov     w0, #8
    bl      h264_bs_u               // constraint flags
    mov     w0, #8
    bl      h264_bs_u               // level_idc
    str     w0, [x19, #SPS_LEVEL]
    bl      h264_bs_ue              // sps id
    cmp     w0, #31
    b.hi    .Lsps_valor
    mov     w20, w0                 // id
    ldr     w0, [x19, #SPS_PROFILE]
    cmp     w0, #100
    b.ne    .Lsps_log2fn
    // ---- campos extra do High Profile ----
    bl      h264_bs_ue              // chroma_format_idc
    cmp     w0, #1
    b.ne    .Lsps_entrelacado       // so 4:2:0 (-6)
    bl      h264_bs_ue              // bit_depth_luma-8
    cbnz    w0, .Lsps_entrelacado
    bl      h264_bs_ue              // bit_depth_chroma-8
    cbnz    w0, .Lsps_entrelacado
    bl      h264_bs_bit             // qpprime_y_zero_bypass
    cbnz    w0, .Lsps_nao_sup       // transform bypass: -9
    bl      h264_bs_bit             // seq_scaling_matrix_present
    str     w0, [x19, #SPS_SCALING_PRESENT]
    cbz     w0, .Lsps_log2fn
    mov     w21, #0                 // lista i=0..7
.Lsps_scale_loop:
    cmp     w21, #8
    b.ge    .Lsps_log2fn
    bl      h264_bs_bit             // seq_scaling_list_present
    cbnz    w0, .Lsps_scale_present
    cmp     w21, #6
    b.ge    .Lsps_scale_next        // 8x8 ausente: ignorar
    HGP     x0, h264_sps_scaling_tmp
    mov     w1, w21
    bl      h264_scaling_fallback_a
    b       .Lsps_scale_next
.Lsps_scale_present:
    cmp     w21, #6
    b.ge    12f
    HGP     x0, h264_sps_scaling_tmp
    add     x0, x0, x21, lsl #4
    mov     w1, #16
    b       13f
12: HGP     x0, h264_scaling8_tmp   // listas 8x8: ler e
    mov     w1, #64                 // deitar fora (sem 8x8)
13: bl      h264_parse_scaling_list
    cmp     w0, #0
    b.lt    .Lsps_valor
    cbz     w0, .Lsps_scale_next    // explicita
    cmp     w21, #6
    b.ge    .Lsps_scale_next
    HGP     x0, h264_sps_scaling_tmp // use_default: A
    mov     w1, w21
    bl      h264_scaling_fallback_a
.Lsps_scale_next:
    add     w21, w21, #1
    b       .Lsps_scale_loop
.Lsps_log2fn:
    bl      h264_bs_ue              // log2_max_frame_num-4
    cmp     w0, #12
    b.hi    .Lsps_valor
    add     w0, w0, #4
    str     w0, [x19, #SPS_LOG2FN]
    bl      h264_bs_ue              // pic_order_cnt_type
    cmp     w0, #2
    b.hi    .Lsps_valor
    str     w0, [x19, #SPS_POC_TYPE]
    cmp     w0, #0
    b.ne    2f
    bl      h264_bs_ue              // log2_max_poc_lsb-4
    cmp     w0, #12
    b.hi    .Lsps_valor
    add     w0, w0, #4
    str     w0, [x19, #SPS_LOG2POC]
    b       5f
2:  cmp     w0, #1
    b.ne    5f
    bl      h264_bs_bit             // delta_pic_order_always_zero
    str     w0, [x19, #SPS_POC_DELTA0]
    bl      h264_bs_se              // offset_for_non_ref_pic
    bl      h264_bs_se              // offset_for_top_to_bottom
    bl      h264_bs_ue              // num_ref_frames_in_poc_cycle
    cmp     w0, #255
    b.hi    .Lsps_valor
    mov     w21, w0
3:  cbz     w21, 5f
    bl      h264_bs_se              // offset_for_ref_frame[i]
    sub     w21, w21, #1
    b       3b
5:  bl      h264_bs_ue              // max_num_ref_frames
    cmp     w0, #4
    b.hi    .Lsps_teto
    str     w0, [x19, #SPS_MAXREF]
    bl      h264_bs_bit             // gaps_in_frame_num_allowed
    str     w0, [x19, #SPS_GAPS]
    bl      h264_bs_ue              // pic_width_in_mbs-1
    add     w0, w0, #1
    cmp     w0, #H264_MAX_MB_W
    b.hi    .Lsps_teto
    cbz     w0, .Lsps_valor
    str     w0, [x19, #SPS_MBW]
    bl      h264_bs_ue              // pic_height_in_map_units-1
    add     w0, w0, #1
    cmp     w0, #H264_MAX_MB_H
    b.hi    .Lsps_teto
    cbz     w0, .Lsps_valor
    str     w0, [x19, #SPS_MBH]
    bl      h264_bs_bit             // frame_mbs_only_flag
    cbz     w0, .Lsps_entrelacado
    bl      h264_bs_bit             // direct_8x8_inference
    str     w0, [x19, #SPS_DIRECT8]
    bl      h264_bs_bit             // frame_cropping_flag
    cbz     w0, 6f
    bl      h264_bs_ue
    str     w0, [x19, #SPS_CROPL]
    bl      h264_bs_ue
    str     w0, [x19, #SPS_CROPR]
    bl      h264_bs_ue
    str     w0, [x19, #SPS_CROPT]
    bl      h264_bs_ue
    str     w0, [x19, #SPS_CROPB]
6:  // VUI e resto do RBSP: nao precisamos (fps/cor ficam
    // para a integracao; o NAL e independente)
    HGV     w0, h264_bs_err
    cbnz    w0, .Lsps_invalido
    // largura/altura com recorte (unidade 2x2 em 4:2:0)
    ldr     w0, [x19, #SPS_MBW]
    lsl     w0, w0, #4
    ldr     w1, [x19, #SPS_CROPL]
    ldr     w2, [x19, #SPS_CROPR]
    add     w1, w1, w2
    sub     w0, w0, w1, lsl #1
    cmp     w0, #0
    b.le    .Lsps_valor
    str     w0, [x19, #SPS_WIDTH]
    ldr     w0, [x19, #SPS_MBH]
    lsl     w0, w0, #4
    ldr     w1, [x19, #SPS_CROPT]
    ldr     w2, [x19, #SPS_CROPB]
    add     w1, w1, w2
    sub     w0, w0, w1, lsl #1
    cmp     w0, #0
    b.le    .Lsps_valor
    str     w0, [x19, #SPS_HEIGHT]
    mov     w0, #1
    str     w0, [x19, #SPS_VALID]
    HGP     x0, h264_sps_array
    add     x0, x0, x20, lsl #7
    mov     x1, #0
7:  ldr     x2, [x19, x1]
    str     x2, [x0, x1]
    add     x1, x1, #8
    cmp     x1, #H264_SPS_SIZE
    b.lt    7b
    HGP     x0, h264_sps_scaling_array
    mov     x1, #96
    madd    x0, x20, x1, x0
    HGP     x1, h264_sps_scaling_tmp
    bl      h264_scaling_copy96
    mov     w0, #0
    b       .Lsps_ret
.Lsps_perfil:
    mov     w0, #-2
    b       .Lsps_ret
.Lsps_nao_sup:
    mov     w0, #-9
    b       .Lsps_ret
.Lsps_entrelacado:
    mov     w0, #-6
    b       .Lsps_ret
.Lsps_teto:
    mov     w0, #-7
    b       .Lsps_ret
.Lsps_valor:
    mov     w0, #-10
    b       .Lsps_ret
.Lsps_invalido:
    mov     w0, #-1
.Lsps_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #48
    ret

// ------------------------------------------------------------
// PPS: CAVLC, sem FMO/8x8/redundant/bipred; weighted_pred
// e scaling_list 4x4 aceites (listas efectivas derivadas
// do SPS + PPS e guardadas por PPS).
// ------------------------------------------------------------
h264_parse_pps:
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    HGP     x19, h264_pps_tmp
    mov     x0, #0
1:  str     xzr, [x19, x0]
    add     x0, x0, #8
    cmp     x0, #H264_PPS_SIZE
    b.lt    1b
    bl      h264_bs_ue              // pps id
    cmp     w0, #255
    b.hi    .Lpps_valor
    mov     w20, w0
    bl      h264_bs_ue              // sps id
    cmp     w0, #31
    b.hi    .Lpps_valor
    str     w0, [x19, #PPS_SPS]
    mov     w21, w0                 // sps id
    HGP     x22, h264_sps_array
    add     x22, x22, x0, lsl #7    // SPS referido
    ldr     w2, [x22, #SPS_VALID]
    cbz     w2, .Lpps_sem_sps
    // listas efectivas comecam nas do SPS
    HGP     x0, h264_pps_scaling_tmp
    HGP     x1, h264_sps_scaling_array
    mov     x2, #96
    madd    x1, x21, x2, x1
    bl      h264_scaling_copy96
    bl      h264_bs_bit             // entropy_coding_mode
    cbnz    w0, .Lpps_cabac
    str     w0, [x19, #PPS_ENTROPY]
    bl      h264_bs_bit             // bottom_field_order_present
    str     w0, [x19, #PPS_BOTTOM]
    bl      h264_bs_ue              // num_slice_groups-1
    cbnz    w0, .Lpps_fmo
    str     w0, [x19, #PPS_GROUPS]
    bl      h264_bs_ue              // num_ref_idx_l0_default-1
    cmp     w0, #31
    b.hi    .Lpps_valor
    add     w0, w0, #1
    str     w0, [x19, #PPS_REFL0]
    bl      h264_bs_ue              // num_ref_idx_l1_default-1
    cmp     w0, #31
    b.hi    .Lpps_valor
    add     w0, w0, #1
    str     w0, [x19, #PPS_REFL1]
    bl      h264_bs_bit             // weighted_pred_flag
    str     w0, [x19, #PPS_WPRED]
    mov     w0, #2
    bl      h264_bs_u               // weighted_bipred_idc
    str     w0, [x19, #PPS_WBIPRED]
    cbnz    w0, .Lpps_nao_sup       // bipred/B: -9
    bl      h264_bs_se              // pic_init_qp-26
    add     w0, w0, #26
    cmp     w0, #51
    b.hi    .Lpps_valor
    str     w0, [x19, #PPS_INITQP]
    bl      h264_bs_se              // pic_init_qs-26
    add     w0, w0, #26
    str     w0, [x19, #PPS_INITQS]
    bl      h264_bs_se              // chroma_qp_index_offset
    cmp     w0, #-12
    b.lt    .Lpps_valor
    cmp     w0, #12
    b.gt    .Lpps_valor
    str     w0, [x19, #PPS_CHROMA_OFF]
    str     w0, [x19, #PPS_CHROMA_OFF2]
    bl      h264_bs_bit             // deblocking_control_present
    str     w0, [x19, #PPS_DEBLOCK_CTRL]
    bl      h264_bs_bit             // constrained_intra_pred
    str     w0, [x19, #PPS_CONSTRAINED]
    bl      h264_bs_bit             // redundant_pic_cnt_present
    cbnz    w0, .Lpps_nao_sup
    bl      h264_bs_more_rbsp
    cbz     w0, 6f
    bl      h264_bs_bit             // transform_8x8_mode
    str     w0, [x19, #PPS_T8X8]
    cbnz    w0, .Lpps_nao_sup       // transformada 8x8: -9
    bl      h264_bs_bit             // pic_scaling_matrix_present
    str     w0, [x19, #PPS_SCALING]
    cbz     w0, .Lpps_second_chroma
    mov     w23, #0                 // lista i=0..5
.Lpps_scale_loop:
    cmp     w23, #6
    b.ge    .Lpps_second_chroma
    bl      h264_bs_bit             // pic_scaling_list_present
    cbnz    w0, .Lpps_scale_present
    // ausente: chroma herda da lista anterior (A/B igual);
    // luma (0/3) fica com a do SPS se o SPS tinha scaling
    // (fall-back B), senao matriz por omissao (fall-back A)
    cmp     w23, #0
    b.eq    11f
    cmp     w23, #3
    b.ne    12f
11: ldr     w0, [x22, #SPS_SCALING_PRESENT]
    cbnz    w0, .Lpps_scale_next    // ja esta a do SPS
12: HGP     x0, h264_pps_scaling_tmp
    mov     w1, w23
    bl      h264_scaling_fallback_a
    b       .Lpps_scale_next
.Lpps_scale_present:
    HGP     x0, h264_pps_scaling_tmp
    add     x0, x0, x23, lsl #4
    mov     w1, #16
    bl      h264_parse_scaling_list
    cmp     w0, #0
    b.lt    .Lpps_valor
    cbz     w0, .Lpps_scale_next    // explicita
    HGP     x0, h264_pps_scaling_tmp // use_default: A
    mov     w1, w23
    bl      h264_scaling_fallback_a
.Lpps_scale_next:
    add     w23, w23, #1
    b       .Lpps_scale_loop
.Lpps_second_chroma:
    bl      h264_bs_se              // second_chroma_qp_offset
    cmp     w0, #-12
    b.lt    .Lpps_valor
    cmp     w0, #12
    b.gt    .Lpps_valor
    str     w0, [x19, #PPS_CHROMA_OFF2]
6:  HGV     w0, h264_bs_err
    cbnz    w0, .Lpps_invalido
    mov     w0, #1
    str     w0, [x19, #PPS_VALID]
    HGP     x0, h264_pps_array
    add     x0, x0, x20, lsl #7
    mov     x1, #0
7:  ldr     x2, [x19, x1]
    str     x2, [x0, x1]
    add     x1, x1, #8
    cmp     x1, #H264_PPS_SIZE
    b.lt    7b
    HGP     x0, h264_pps_scaling_array
    mov     x1, #96
    madd    x0, x20, x1, x0
    HGP     x1, h264_pps_scaling_tmp
    bl      h264_scaling_copy96
    mov     w0, #0
    b       .Lpps_ret
.Lpps_cabac:
    mov     w0, #-3
    b       .Lpps_ret
.Lpps_fmo:
    mov     w0, #-4
    b       .Lpps_ret
.Lpps_nao_sup:
    mov     w0, #-9
    b       .Lpps_ret
.Lpps_sem_sps:
    mov     w0, #-8
    b       .Lpps_ret
.Lpps_valor:
    mov     w0, #-10
    b       .Lpps_ret
.Lpps_invalido:
    mov     w0, #-1
.Lpps_ret:
    ldp     x23, x24, [sp, #48]
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #64
    ret

// ------------------------------------------------------------
// Cabecalho de fatia + dados (I aqui; P via gancho fraco).
// -> w0=0 ok sem frame, 2 frame completo, negativo erro
// ------------------------------------------------------------
h264_parse_slice:
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    bl      h264_bs_ue              // first_mb_in_slice
    HSV     h264_first_mb, w0
    mov     w19, w0
    bl      h264_bs_ue              // slice_type
    cmp     w0, #9
    b.hi    .Lsl_valor
    mov     w1, #5
    udiv    w2, w0, w1
    msub    w0, w2, w1, w0          // slice_type mod 5
    HSV     h264_slice_type, w0
    mov     w20, w0
    bl      h264_bs_ue              // pps id
    cmp     w0, #255
    b.hi    .Lsl_valor
    HSV     h264_cur_pps_id, w0
    HGP     x21, h264_pps_array
    add     x21, x21, x0, lsl #7    // PPS atual
    ldr     w0, [x21, #PPS_VALID]
    cbz     w0, .Lsl_sem_pps
    ldr     w0, [x21, #PPS_SPS]
    HSV     h264_cur_sps_id, w0
    HGP     x22, h264_sps_array
    add     x22, x22, x0, lsl #7    // SPS atual
    ldr     w0, [x22, #SPS_VALID]
    cbz     w0, .Lsl_sem_pps
    // guardar caches do PPS
    ldr     w0, [x21, #PPS_CONSTRAINED]
    HSV     h264_constrained_intra, w0
    ldr     w0, [x21, #PPS_CHROMA_OFF]
    HSV     h264_chroma_off_cb, w0
    ldr     w0, [x21, #PPS_CHROMA_OFF2]
    HSV     h264_chroma_off_cr, w0
    ldr     w0, [x21, #PPS_REFL0]
    HSV     h264_num_ref_l0_active, w0
    ldr     w0, [x21, #PPS_REFL1]
    HSV     h264_num_ref_l1_active, w0
    ldr     w0, [x21, #PPS_WPRED]
    HSV     h264_weighted_pred, w0
    // listas efectivas do PPS -> h264_cur_scaling, ja em
    // ordem raster (weightScale[i][j] por posicao do bloco;
    // guardadas em ordem de varrimento, zigzag4 converte)
    HGV     w0, h264_cur_pps_id
    HGP     x1, h264_pps_scaling_array
    mov     x2, #96
    madd    x1, x0, x2, x1          // src (varrimento)
    HGP     x2, h264_cur_scaling    // dst (raster)
    HGP     x3, h264_zigzag4
    mov     w23, #0                 // lista
.Lsl_scale_list:
    cmp     w23, #6
    b.ge    .Lsl_scale_done
    mov     w24, #0                 // posicao de varrimento
.Lsl_scale_pos:
    cmp     w24, #16
    b.ge    .Lsl_scale_next
    add     w0, w24, w23, lsl #4
    ldrb    w4, [x1, w0, uxtw]      // valor
    ldrb    w5, [x3, w24, uxtw]     // posicao raster
    add     w5, w5, w23, lsl #4
    strb    w4, [x2, w5, uxtw]
    add     w24, w24, #1
    b       .Lsl_scale_pos
.Lsl_scale_next:
    add     w23, w23, #1
    b       .Lsl_scale_list
.Lsl_scale_done:
    // frame_num (e MaxFrameNum p/ a frente B)
    ldr     w0, [x22, #SPS_LOG2FN]
    mov     w1, #1
    lsl     w1, w1, w0
    HSV     h264_max_frame_num, w1
    bl      h264_bs_u
    HSV     h264_frame_num, w0
    HGV     w0, h264_idr_flag
    cbz     w0, 1f
    bl      h264_bs_ue              // idr_pic_id
    HSV     h264_idr_pic_id, w0
1:  // POC
    mov     w0, #0
    HSV     h264_poc_cur, w0
    ldr     w0, [x22, #SPS_POC_TYPE]
    cmp     w0, #0
    b.ne    2f
    ldr     w0, [x22, #SPS_LOG2POC]
    bl      h264_bs_u               // pic_order_cnt_lsb
    HSV     h264_poc_cur, w0
    ldr     w0, [x21, #PPS_BOTTOM]
    cbz     w0, 4f
    bl      h264_bs_se              // delta_pic_order_cnt_bottom
    b       4f
2:  cmp     w0, #1
    b.ne    3f
    ldr     w0, [x22, #SPS_POC_DELTA0]
    cbnz    w0, 4f
    bl      h264_bs_se              // delta_pic_order_cnt[0]
    HSV     h264_poc_cur, w0
    ldr     w0, [x21, #PPS_BOTTOM]
    cbz     w0, 4f
    bl      h264_bs_se              // delta_pic_order_cnt[1]
    b       4f
3:  // tipo 2: POC derivado do frame_num
    HGV     w0, h264_frame_num
    lsl     w0, w0, #1
    HSV     h264_poc_cur, w0
4:  // redundant_pic_cnt: PPS ja recusou se presente
    // num_ref_idx_active_override (P/SP/B)
    cmp     w20, #2
    b.eq    5f                      // I: nao
    cmp     w20, #4
    b.eq    5f                      // SI: nao (recusado depois)
    bl      h264_bs_bit
    cbz     w0, 5f
    bl      h264_bs_ue
    cmp     w0, #31
    b.hi    .Lsl_valor              // num_ref activo <= 32
    add     w0, w0, #1
    HSV     h264_num_ref_l0_active, w0
    cmp     w20, #1
    b.ne    5f                      // so B tem L1
    bl      h264_bs_ue
    cmp     w0, #31
    b.hi    .Lsl_valor
    add     w0, w0, #1
    HSV     h264_num_ref_l1_active, w0
5:  // ref_pic_list_modification (nao em I/SI)
    mov     w0, #0
    HSV     h264_refmod_count, w0
    cmp     w20, #2
    b.eq    8f
    cmp     w20, #4
    b.eq    8f
    bl      h264_bs_bit             // ref_pic_list_modification_flag_l0
    cbz     w0, 8f
    mov     w23, #0                 // contador
6:  bl      h264_bs_ue              // modification_of_pic_nums_idc
    cmp     w0, #3
    b.eq    8f
    cmp     w0, #2
    b.hi    .Lsl_valor
    mov     w24, w0
    cmp     w0, #2
    b.eq    7f
    bl      h264_bs_ue              // abs_diff_pic_num-1
    b       71f
7:  bl      h264_bs_ue              // long_term_pic_num
71: cmp     w23, #32
    b.ge    6b                      // guardar so os primeiros 32
    HGP     x1, h264_refmod_ops
    add     x1, x1, x23, lsl #3
    str     w24, [x1]
    str     w0, [x1, #4]
    add     w23, w23, #1
    HSV     h264_refmod_count, w23
    b       6b
8:  // pred_weight_table (norma 7.3.3.2): so fatia P com
    // weighted_pred_flag; SP/B nao suportados (-5 depois)
    cmp     w20, #0
    b.ne    81f
    ldr     w0, [x21, #PPS_WPRED]
    cbz     w0, 81f
    bl      h264_bs_ue              // luma_log2_weight_denom
    cmp     w0, #7
    b.hi    .Lsl_valor
    HSV     h264_wpred_denom_luma, w0
    bl      h264_bs_ue              // chroma_log2_weight_denom
    cmp     w0, #7
    b.hi    .Lsl_valor
    HSV     h264_wpred_denom_chroma, w0
    mov     w23, #0                 // ref i
.Lsl_wp_loop:
    HGV     w0, h264_num_ref_l0_active
    cmp     w23, w0
    b.ge    81f
    bl      h264_bs_bit             // luma_weight_l0_flag
    cbnz    w0, .Lsl_wp_luma_exp
    // omissao: peso=1<<denom, offset=0
    HGV     w1, h264_wpred_denom_luma
    mov     w0, #1
    lsl     w0, w0, w1
    cmp     w23, #4
    b.ge    .Lsl_wp_chroma_flag
    HGP     x1, h264_wpred_luma_w
    str     w0, [x1, w23, uxtw #2]
    HGP     x1, h264_wpred_luma_o
    str     wzr, [x1, w23, uxtw #2]
    b       .Lsl_wp_chroma_flag
.Lsl_wp_luma_exp:
    bl      h264_bs_se              // luma_weight_l0[i]
    cmp     w0, #-128
    b.lt    .Lsl_valor
    cmp     w0, #127
    b.gt    .Lsl_valor
    cmp     w23, #4
    b.ge    82f
    HGP     x1, h264_wpred_luma_w
    str     w0, [x1, w23, uxtw #2]
82: bl      h264_bs_se              // luma_offset_l0[i]
    cmp     w0, #-128
    b.lt    .Lsl_valor
    cmp     w0, #127
    b.gt    .Lsl_valor
    cmp     w23, #4
    b.ge    .Lsl_wp_chroma_flag
    HGP     x1, h264_wpred_luma_o
    str     w0, [x1, w23, uxtw #2]
.Lsl_wp_chroma_flag:
    bl      h264_bs_bit             // chroma_weight_l0_flag
    cbnz    w0, .Lsl_wp_chroma_exp
    HGV     w1, h264_wpred_denom_chroma
    mov     w0, #1
    lsl     w0, w0, w1
    cmp     w23, #4
    b.ge    .Lsl_wp_next
    add     w2, w23, w23            // indice [i][0]
    HGP     x1, h264_wpred_chroma_w
    str     w0, [x1, w2, uxtw #2]
    add     w2, w2, #1
    str     w0, [x1, w2, uxtw #2]
    sub     w2, w2, #1
    HGP     x1, h264_wpred_chroma_o
    str     wzr, [x1, w2, uxtw #2]
    add     w2, w2, #1
    str     wzr, [x1, w2, uxtw #2]
    b       .Lsl_wp_next
.Lsl_wp_chroma_exp:
    mov     w24, #0                 // componente Cb/Cr
.Lsl_wp_chroma_comp:
    cmp     w24, #2
    b.ge    .Lsl_wp_next
    bl      h264_bs_se              // chroma_weight_l0[i][j]
    cmp     w0, #-128
    b.lt    .Lsl_valor
    cmp     w0, #127
    b.gt    .Lsl_valor
    cmp     w23, #4
    b.ge    83f
    add     w2, w24, w23, lsl #1
    HGP     x1, h264_wpred_chroma_w
    str     w0, [x1, w2, uxtw #2]
83: bl      h264_bs_se              // chroma_offset_l0[i][j]
    cmp     w0, #-128
    b.lt    .Lsl_valor
    cmp     w0, #127
    b.gt    .Lsl_valor
    cmp     w23, #4
    b.ge    84f
    add     w2, w24, w23, lsl #1
    HGP     x1, h264_wpred_chroma_o
    str     w0, [x1, w2, uxtw #2]
84: add     w24, w24, #1
    b       .Lsl_wp_chroma_comp
.Lsl_wp_next:
    add     w23, w23, #1
    b       .Lsl_wp_loop
81: // dec_ref_pic_marking
    mov     w0, #0
    HSV     h264_mmco_count, w0
    HGV     w0, h264_nal_ref_idc
    cbz     w0, 12f
    HGV     w0, h264_idr_flag
    cbz     w0, 9f
    bl      h264_bs_bit             // no_output_of_prior_pics
    bl      h264_bs_bit             // long_term_reference_flag
    b       12f
9:  bl      h264_bs_bit             // adaptive_ref_pic_marking_mode
    cbz     w0, 12f
    mov     w23, #0
10: bl      h264_bs_ue              // memory_management_control_operation
    cbz     w0, 12f
    cmp     w0, #6
    b.hi    .Lsl_valor
    mov     w24, w0
    mov     w1, #0                  // arg1
    mov     w2, #0                  // arg2
    cmp     w24, #1
    b.eq    101f
    cmp     w24, #3
    b.eq    101f
    cmp     w24, #2
    b.eq    102f
    cmp     w24, #6
    b.eq    103f
    cmp     w24, #4
    b.eq    104f
    b       105f                     // 5: sem argumentos
101: bl     h264_bs_ue              // difference_of_pic_nums-1
    mov     w1, w0
    cmp     w24, #3
    b.ne    105f
    bl      h264_bs_ue              // long_term_frame_idx
    mov     w2, w0
    b       105f
102: bl     h264_bs_ue              // long_term_pic_num
    mov     w1, w0
    b       105f
103: bl     h264_bs_ue              // long_term_frame_idx
    mov     w1, w0
    b       105f
104: bl     h264_bs_ue              // max_long_term_frame_idx+1
    mov     w1, w0
105: cmp    w23, #16
    b.ge    10b
    HGP     x3, h264_mmco_ops
    mov     x4, #12
    madd    x3, x23, x4, x3
    str     w24, [x3]
    str     w1, [x3, #4]
    str     w2, [x3, #8]
    add     w23, w23, #1
    HSV     h264_mmco_count, w23
    b       10b
12: // slice_qp_delta
    bl      h264_bs_se
    ldr     w1, [x21, #PPS_INITQP]
    add     w0, w0, w1
    cmp     w0, #51
    b.hi    .Lsl_valor
    HSV     h264_slice_qp, w0
    HSV     h264_qp_prev, w0
    // deblocking por fatia
    mov     w0, #0
    HSV     h264_disable_deblock, w0
    HSV     h264_alpha_off, w0
    HSV     h264_beta_off, w0
    ldr     w0, [x21, #PPS_DEBLOCK_CTRL]
    cbz     w0, 13f
    bl      h264_bs_ue              // disable_deblocking_filter_idc
    cmp     w0, #2
    b.hi    .Lsl_valor
    HSV     h264_disable_deblock, w0
    cmp     w0, #1
    b.eq    13f
    bl      h264_bs_se              // slice_alpha_c0_offset_div2
    cmp     w0, #-6
    b.lt    .Lsl_valor
    cmp     w0, #6
    b.gt    .Lsl_valor
    HSV     h264_alpha_off, w0
    bl      h264_bs_se              // slice_beta_offset_div2
    cmp     w0, #-6
    b.lt    .Lsl_valor
    cmp     w0, #6
    b.gt    .Lsl_valor
    HSV     h264_beta_off, w0
13: HGV     w0, h264_bs_err
    cbnz    w0, .Lsl_invalido
    // tipo de fatia suportado?
    cmp     w20, #2
    b.eq    14f                     // I
    cmp     w20, #0
    b.eq    14f                     // P (gancho decide)
    mov     w0, #-5                 // B/SP/SI
    b       .Lsl_ret
14: HGV     w0, h264_idr_flag
    cbz     w0, 15f
    cmp     w20, #2
    b.ne    .Lsl_valor              // IDR tem de ser I
15: // inicio de imagem?
    cbnz    w19, 16f
    bl      h264_start_picture      // x22=SPS
    cmp     w0, #0
    b.lt    .Lsl_ret
    b       17f
16: HGV     w0, h264_pic_in_progress
    cbz     w0, .Lsl_incompleta
    HGV     w0, h264_total_mbs
    cmp     w19, w0
    b.hs    .Lsl_valor              // unsigned: first_mb absurdo nao passa
17: // novo slice_id
    HGV     w0, h264_slice_id_counter
    add     w0, w0, #1
    and     w0, w0, #0x7FFF
    HSV     h264_slice_id_counter, w0
    HSV     h264_cur_slice_id, w0
    cmp     w20, #0
    b.eq    .Lsl_p
    // ---- dados da fatia I ----
    mov     w23, w19                // mb atual
    mov     w24, #0                 // descodificados nesta fatia
18: HGV     w0, h264_total_mbs
    cmp     w23, w0
    b.ge    20f
    cbnz    w24, 181f
    b       182f
181: bl     h264_bs_more_rbsp
    cbz     w0, 20f
182: HSV    h264_cur_mb, w23
    HGV     w1, h264_mb_w
    udiv    w2, w23, w1
    msub    w3, w2, w1, w23
    HSV     h264_cur_mb_y, w2
    HSV     h264_cur_mb_x, w3
    bl      h264_bs_ue              // mb_type
    cmp     w0, #25
    b.hi    .Lsl_valor
    bl      h264_decode_intra_mb
    cmp     w0, #0
    b.lt    .Lsl_ret
    add     w23, w23, #1
    add     w24, w24, #1
    b       18b
20: HGV     w0, h264_mbs_decoded
    add     w0, w0, w24
    HSV     h264_mbs_decoded, w0
    b       .Lsl_completa
.Lsl_p:
    ldr     x0, =h264_decode_p_slice  // fraco: 0 se ausente
    cbz     x0, .Lsl_sem_inter
    blr     x0
    cmp     w0, #0
    b.lt    .Lsl_ret
    HGV     w1, h264_mbs_decoded
    add     w1, w1, w0
    HSV     h264_mbs_decoded, w1
.Lsl_completa:
    HGV     w0, h264_mbs_decoded
    HGV     w1, h264_total_mbs
    cmp     w0, w1
    b.lt    21f
    bl      h264_finish_picture
    mov     w0, #2
    b       .Lsl_ret
21: mov     w0, #0
    b       .Lsl_ret
.Lsl_sem_inter:
    mov     w0, #-5
    b       .Lsl_ret
.Lsl_sem_pps:
    mov     w0, #-8
    b       .Lsl_ret
.Lsl_incompleta:
    mov     w0, #-8
    b       .Lsl_ret
.Lsl_valor:
    mov     w0, #-10
    b       .Lsl_ret
.Lsl_invalido:
    mov     w0, #-1
.Lsl_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #64
    ret
    .ltorg

// h264_start_picture: x22=SPS. -> w0=0/erro
h264_start_picture:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    HGV     w0, h264_pic_in_progress
    cbnz    w0, .Lstart_incompleta
    ldr     w0, [x22, #SPS_MBW]
    HSV     h264_mb_w, w0
    lsl     w1, w0, #4
    HSV     h264_stride_y, w1
    lsl     w1, w0, #3
    HSV     h264_stride_c, w1
    ldr     w0, [x22, #SPS_MBH]
    HSV     h264_mb_h, w0
    ldr     w0, [x22, #SPS_WIDTH]
    HSV     h264_width, w0
    ldr     w0, [x22, #SPS_HEIGHT]
    HSV     h264_height, w0
    HGV     w0, h264_mb_w
    HGV     w1, h264_mb_h
    mul     w0, w0, w1
    HSV     h264_total_mbs, w0
    ldr     w0, [x22, #SPS_MAXREF]
    HSV     h264_max_ref, w0
    HGV     w0, h264_idr_flag
    cbz     w0, 1f
    mov     w0, #0
    HSV     h264_ref_count, w0      // IDR limpa referencias
1:  // escolher slot livre (nao referencia), a rodar
    HGV     w19, h264_cur_slot
    mov     w20, #0                 // tentativas
2:  add     w19, w19, #1
    cmp     w19, #5
    b.lt    3f
    mov     w19, #0
3:  // w19 esta em ref_slots?
    HGV     w0, h264_ref_count
    HGP     x1, h264_ref_slots
    mov     w2, #0
4:  cmp     w2, w0
    b.ge    5f
    ldr     w3, [x1, w2, uxtw #2]
    cmp     w3, w19
    b.eq    6f
    add     w2, w2, #1
    b       4b
5:  b       7f                      // livre
6:  add     w20, w20, #1
    cmp     w20, #5
    b.lt    2b
    mov     w19, #0                 // nao devia acontecer (<=4 refs)
7:  HSV     h264_cur_slot, w19
    HGP     x0, h264_frames_base
    movz    x1, #(H264_FRAME_SLOT & 0xFFFF)
    movk    x1, #((H264_FRAME_SLOT >> 16) & 0xFFFF), lsl #16
    movk    x1, #((H264_FRAME_SLOT >> 32) & 0xFFFF), lsl #32
    madd    x0, x19, x1, x0
    HSV     h264_cur_y, x0
    HGV     w1, h264_stride_y
    HGV     w2, h264_mb_h
    lsl     w2, w2, #4
    mul     w1, w1, w2
    add     x1, x0, x1
    HSV     h264_cur_u, x1
    HGV     w2, h264_stride_c
    HGV     w3, h264_mb_h
    lsl     w3, w3, #3
    mul     w2, w2, w3
    add     x1, x1, x2
    HSV     h264_cur_v, x1
    // limpar estado por MB
    HGP     x0, h264_mb_decoded
    HGV     w1, h264_total_mbs
8:  strb    wzr, [x0], #1
    subs    x1, x1, #1
    b.ne    8b
    HGP     x0, h264_mb_info
    mov     w1, #0
    HGV     w2, h264_total_mbs
9:  cmp     w1, w2
    b.ge    10f
    add     x4, x0, x1, lsl #4      // x4: x2 apagaria o limite w2
    mov     w3, #3                  // tipo indisponivel
    strb    w3, [x4]
    mov     w3, #0xFFFF
    strh    w3, [x4, #4]            // slice_id
    add     w1, w1, #1
    b       9b
10: HGV     w0, h264_nal_ref_idc
    HSV     h264_pic_nal_ref, w0
    mov     w0, #0
    HSV     h264_mbs_decoded, w0
    HSV     h264_deblock_applied, w0
    mov     w0, #1
    HSV     h264_pic_in_progress, w0
    mov     w0, #0
    b       .Lstart_ret
.Lstart_incompleta:
    mov     w0, #-8
.Lstart_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

// h264_finish_picture: deblocking (gancho) + DPB
h264_finish_picture:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    ldr     x0, =h264_deblock_frame  // fraco: 0 se ausente
    cbz     x0, 1f
    blr     x0
    mov     w0, #1
    HSV     h264_deblock_applied, w0
1:  HGV     w19, h264_cur_slot
    HGV     w0, h264_frame_num
    HGP     x1, h264_slot_frame_num
    str     w0, [x1, w19, uxtw #2]
    HGV     w0, h264_poc_cur
    HGP     x1, h264_slot_poc
    str     w0, [x1, w19, uxtw #2]
    ldr     x0, =h264_ref_marking  // fraco: 0 se ausente
    cbz     x0, 2f
    blr     x0                      // frente B gere o DPB
    b       5f
2:  // janela deslizante por omissao
    HGV     w0, h264_pic_nal_ref
    cbz     w0, 5f
    HGV     w20, h264_max_ref
    cmp     w20, #4
    b.le    3f
    mov     w20, #4
3:  cbz     w20, 5f
    HGV     w0, h264_ref_count
    add     w0, w0, #1
    cmp     w0, w20
    b.le    4f
    mov     w0, w20
4:  HSV     h264_ref_count, w0
    // deslocar para tras e inserir atual em [0]
    HGP     x1, h264_ref_slots
    mov     w2, w0
41: cmp     w2, #1
    b.le    42f
    sub     w3, w2, #2
    ldr     w4, [x1, w3, uxtw #2]
    sub     w3, w2, #1
    str     w4, [x1, w3, uxtw #2]
    sub     w2, w2, #1
    b       41b
42: str     w19, [x1]
5:  mov     w0, #0
    HSV     h264_pic_in_progress, w0
    HGV     w0, h264_frames_decoded
    add     w0, w0, #1
    HSV     h264_frames_decoded, w0
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
    .ltorg

// ------------------------------------------------------------
// CAVLC
// ------------------------------------------------------------
.globl h264_cavlc_block
.globl h264_mb_avail
.globl h264_nC_luma
.globl h264_nC_luma_dc
.globl h264_nC_chroma

// h264_vlc_read: x0=nos, w1=raiz -> w0=simbolo ou -1
// No = par .hword (filho0,filho1); 0=invalido,
// >=0x8000 folha com simbolo nos bits baixos.
h264_vlc_read:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0
    mov     w20, w1                 // no atual
    mov     w21, #0                 // profundidade
1:  cmp     w21, #20
    b.ge    9f
    bl      h264_bs_bit
    add     x1, x19, x20, lsl #2
    ldrh    w1, [x1, w0, uxtw #1]
    cbz     w1, 9f
    tst     w1, #0x8000
    b.ne    8f
    mov     w20, w1
    add     w21, w21, #1
    b       1b
8:  and     w0, w1, #0x7FFF
    b       10f
9:  mov     w0, #-1
10: ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #48
    ret

// h264_cavlc_block: x0=out i32[16] (ordem de varrimento),
// w1=nC, w2=maxNumCoeff -> w0=TotalCoeff ou -1
h264_cavlc_block:
    stp     x29, x30, [sp, #-96]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x0                 // out
    mov     w20, w2                 // maxNumCoeff
    // zerar out[maxNumCoeff] (nunca alem: os buffers sao
    // contiguos e o bloco AC comeca em +4)
    mov     x0, #0
    lsl     x3, x20, #2
1:  str     wzr, [x19, x0]
    add     x0, x0, #4
    cmp     x0, x3
    b.lt    1b
    // classe nC
    cmp     w1, #-1
    b.eq    21f
    cmp     w1, #2
    b.lt    20f
    cmp     w1, #4
    b.lt    22f
    cmp     w1, #8
    b.lt    23f
    mov     w1, #3
    b       24f
20: mov     w1, #0
    b       24f
21: mov     w1, #4
    b       24f
22: mov     w1, #1
    b       24f
23: mov     w1, #2
24: HGP     x0, h264_cavlc_ct_off
    ldrh    w1, [x0, w1, uxtw #1]
    HGP     x0, h264_cavlc_ct_nodes
    bl      h264_vlc_read
    cmp     w0, #0
    b.lt    .Lcav_erro
    lsr     w21, w0, #2             // TotalCoeff
    and     w22, w0, #3             // TrailingOnes
    cmp     w21, w20
    b.gt    .Lcav_erro
    cbz     w21, .Lcav_ok0
    // niveis[0..total): trailing ones primeiro (sinais)
    HGP     x23, h264_tmp_levels
    mov     w24, #0                 // i
2:  cmp     w24, w22
    b.ge    3f
    bl      h264_bs_bit
    cbz     w0, 21f
    mov     w0, #-1
    b       22f
21: mov     w0, #1
22: str     w0, [x23, w24, uxtw #2]
    add     w24, w24, #1
    b       2b
3:  // suffixLength inicial
    mov     w24, #0                 // suffix_len em w24? nao:
    // usar w24=i (continua), suffix em pilha local [sp,#8]
    mov     w0, #0
    cmp     w21, #10
    b.le    31f
    cmp     w22, #3
    b.ge    31f
    mov     w0, #1
31: str     w0, [sp, #64]
    mov     w24, w22                // i = trailing
4:  cmp     w24, w21
    b.ge    6f
    // level_prefix: zeros ate ao 1
    mov     w0, #0                  // prefix (guardado depois)
    str     w0, [sp, #68]
41: bl      h264_bs_bit
    cbnz    w0, 42f
    ldr     w0, [sp, #68]
    add     w0, w0, #1
    str     w0, [sp, #68]
    cmp     w0, #25
    b.le    41b
    b       .Lcav_erro
42: ldr     w1, [sp, #68]           // prefix
    ldr     w2, [sp, #64]            // suffix_len
    // suffix_size
    cmp     w1, #14
    b.ne    43f
    cbnz    w2, 43f
    mov     w3, #4
    b       45f
43: cmp     w1, #15
    b.lt    44f
    sub     w3, w1, #3
    b       45f
44: mov     w3, w2
45: mov     w0, w3
    bl      h264_bs_u               // suffix
    // code = (min(prefix,15) << suffix_len) + suffix
    ldr     w1, [sp, #68]
    ldr     w2, [sp, #64]
    cmp     w1, #15
    b.le    46f
    mov     w3, #15
    b       47f
46: mov     w3, w1
47: lsl     w3, w3, w2
    add     w3, w3, w0              // code
    cmp     w1, #15
    b.lt    48f
    cbnz    w2, 48f
    add     w3, w3, #15
48: cmp     w1, #16
    b.lt    49f
    sub     w4, w1, #3
    mov     w5, #1
    lsl     w5, w5, w4
    sub     w5, w5, #4096
    add     w3, w3, w5
49: // primeiro nivel apos trailing ones: +2 se trailing<3
    cmp     w24, w22
    b.ne    50f
    cmp     w22, #3
    b.ge    50f
    add     w3, w3, #2
50: tst     w3, #1
    b.ne    51f
    add     w3, w3, #2
    asr     w3, w3, #1              // nivel positivo
    b       52f
51: add     w3, w3, #1
    asr     w3, w3, #1
    neg     w3, w3                  // nivel negativo
52: str     w3, [x23, w24, uxtw #2]
    // atualizar suffix_len
    ldr     w2, [sp, #64]
    cbnz    w2, 53f
    mov     w2, #1
53: cmp     w2, #6
    b.ge    55f
    cmp     w3, #0
    b.ge    54f
    neg     w4, w3
    b       541f
54: mov     w4, w3
541: HGP    x5, h264_level_threshold
    ldrb    w5, [x5, w2, uxtw]
    cmp     w4, w5
    b.le    55f
    add     w2, w2, #1
55: str     w2, [sp, #64]
    add     w24, w24, #1
    b       4b
6:  // total_zeros
    mov     w24, #0                 // zeros_left
    cmp     w21, w20
    b.ge    7f
    cmp     w20, #4
    b.eq    61f
    HGP     x0, h264_cavlc_tz_off
    ldrh    w1, [x0, w21, uxtw #1]
    HGP     x0, h264_cavlc_tz_nodes
    bl      h264_vlc_read
    b       62f
61: HGP     x0, h264_cavlc_tz_cdc_off
    ldrh    w1, [x0, w21, uxtw #1]
    HGP     x0, h264_cavlc_tz_cdc_nodes
    bl      h264_vlc_read
62: cmp     w0, #0
    b.lt    .Lcav_erro
    mov     w24, w0
    add     w0, w0, w21
    cmp     w0, w20
    b.gt    .Lcav_erro
7:  // run_before[0..total-1)
    HGP     x23, h264_tmp_runs
    mov     w0, #0                  // i
    str     w0, [sp, #68]
71: ldr     w0, [sp, #68]
    add     w1, w0, #1
    cmp     w1, w21
    b.ge    74f
    cbz     w24, 73f
    mov     w1, w24
    cmp     w1, #7
    b.le    72f
    mov     w1, #7
72: HGP     x0, h264_cavlc_rb_off
    ldrh    w1, [x0, w1, uxtw #1]
    HGP     x0, h264_cavlc_rb_nodes
    bl      h264_vlc_read
    cmp     w0, #0
    b.lt    .Lcav_erro
    b       731f
73: mov     w0, #0
731: ldr    w1, [sp, #68]
    str     w0, [x23, w1, uxtw #2]
    sub     w24, w24, w0
    cmp     w24, #0
    b.lt    .Lcav_erro
    add     w1, w1, #1
    str     w1, [sp, #68]
    b       71b
74: sub     w0, w21, #1
    str     w24, [x23, w0, uxtw #2]  // ultimo run = zeros_left
    // colocar niveis: de tras para a frente
    HGP     x23, h264_tmp_levels
    HGP     x24, h264_tmp_runs
    mov     w0, #-1                 // pos
    sub     w1, w21, #1             // i
75: cmp     w1, #0
    b.lt    .Lcav_ok
    ldr     w2, [x24, w1, uxtw #2]
    add     w0, w0, w2
    add     w0, w0, #1
    cmp     w0, w20
    b.ge    .Lcav_erro
    ldr     w2, [x23, w1, uxtw #2]
    str     w2, [x19, w0, uxtw #2]
    sub     w1, w1, #1
    b       75b
.Lcav_ok:
    mov     w0, w21
    b       .Lcav_ret
.Lcav_ok0:
    mov     w0, #0
    b       .Lcav_ret
.Lcav_erro:
    mov     w0, #-1
.Lcav_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #96
    ret

// ------------------------------------------------------------
// Disponibilidade de MB vizinho e derivacao de nC.
// ------------------------------------------------------------
// h264_mb_avail: w0=mb -> w0=1/0
h264_mb_avail:
    cmp     w0, #0
    b.lt    9f
    HGV     w1, h264_total_mbs
    cmp     w0, w1
    b.ge    9f
    HGP     x1, h264_mb_decoded
    ldrb    w2, [x1, w0, uxtw]
    cbz     w2, 9f
    HGP     x1, h264_mb_info
    add     x1, x1, x0, lsl #4
    ldrh    w2, [x1, #4]            // slice_id
    HGV     w3, h264_cur_slice_id
    cmp     w2, w3
    b.ne    9f
    // constrained_intra: MB intra atual nao usa vizinho inter
    HGV     w2, h264_constrained_intra
    cbz     w2, 8f
    HGV     w2, h264_mb_type_cur
    cmp     w2, #2
    b.gt    8f                      // atual inter: sem restricao
    ldrb    w2, [x1]                // tipo do vizinho
    cbnz    w2, 9f                  // 0=intra apenas
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// bloco (bx,by) -> indice de varrimento: resultado em w0,
// entradas w0=bx w1=by. Folha, usa w2.
h264_blk_scan:
    and     w2, w0, #1
    and     w0, w0, #2
    lsl     w0, w0, #1               // (bx&2)<<1 = bit2
    orr     w2, w2, w0
    and     w0, w1, #1
    lsl     w0, w0, #1
    orr     w2, w2, w0
    and     w1, w1, #2
    lsl     w1, w1, #2               // (by&2)<<2 = bit3
    orr     w0, w2, w1
    ret

// h264_nC_combine: w0=nA w1=availA w2=nB w3=availB -> w0
h264_nC_combine:
    cbz     w1, 1f
    cbz     w3, 2f
    add     w0, w0, w2
    add     w0, w0, #1
    lsr     w0, w0, #1
    ret
1:  cbz     w3, 3f
    mov     w0, w2
    ret
2:  ret
3:  mov     w0, #0
    ret

// h264_nC_luma: w0=bloco 0..15 (varrimento) -> w0=nC
h264_nC_luma:
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    // bx = (i&1)|((i>>2)&1)<<1 ; by=((i>>1)&1)|((i>>3)&1)<<1
    and     w19, w0, #1
    lsr     w1, w0, #2
    and     w1, w1, #1
    orr     w19, w19, w1, lsl #1    // bx
    lsr     w20, w0, #1
    and     w20, w20, #1
    lsr     w1, w0, #3
    and     w1, w1, #1
    orr     w20, w20, w1, lsl #1    // by
    mov     w21, #0                 // nA
    mov     w22, #0                 // availA
    cbnz    w19, 1f
    HGV     w0, h264_cur_mb_x
    cbz     w0, 3f
    HGV     w0, h264_cur_mb
    sub     w0, w0, #1
    bl      h264_mb_avail
    cbz     w0, 3f
    mov     w22, #1
    HGV     w0, h264_cur_mb
    sub     w0, w0, #1
    mov     w1, #24
    mul     w0, w0, w1
    mov     w1, #3
    mov     w2, w20
    // scan(3,by) em w3 via formula inline
    and     w3, w2, #1
    lsl     w3, w3, #1
    orr     w3, w3, #1
    orr     w3, w3, #4               // bx=3: bits 0 e 2
    and     w2, w2, #2
    lsl     w2, w2, #2
    orr     w3, w3, w2
    add     w0, w0, w3
    HGP     x1, h264_nnz
    ldrb    w21, [x1, w0, uxtw]
    b       3f
1:  // vizinho esquerdo dentro do MB
    mov     w22, #1
    sub     w0, w19, #1
    mov     w1, w20
    bl      h264_blk_scan
    HGV     w1, h264_cur_mb
    mov     w2, #24
    madd    w0, w1, w2, w0
    HGP     x1, h264_nnz
    ldrb    w21, [x1, w0, uxtw]
3:  // cima: resultado em w2/w3 para combine
    stp     x21, x22, [sp, #48]
    // reutilizar registos: guardar nA/availA na pilha
    mov     w21, #0                 // nB
    mov     w22, #0                 // availB
    cbnz    w20, 4f
    HGV     w0, h264_cur_mb_y
    cbz     w0, 6f
    HGV     w0, h264_cur_mb
    HGV     w1, h264_mb_w
    sub     w0, w0, w1
    bl      h264_mb_avail
    cbz     w0, 6f
    mov     w22, #1
    HGV     w0, h264_cur_mb
    HGV     w1, h264_mb_w
    sub     w0, w0, w1
    mov     w1, #24
    mul     w0, w0, w1
    // scan(bx,3): bits: bx&1, bit1=1, (bx&2)<<1, bit3=1
    and     w3, w19, #1
    and     w2, w19, #2
    lsl     w2, w2, #1
    orr     w3, w3, w2
    orr     w3, w3, #2
    orr     w3, w3, #8
    add     w0, w0, w3
    HGP     x1, h264_nnz
    ldrb    w21, [x1, w0, uxtw]
    b       6f
4:  mov     w22, #1
    mov     w0, w19
    sub     w1, w20, #1
    bl      h264_blk_scan
    HGV     w1, h264_cur_mb
    mov     w2, #24
    madd    w0, w1, w2, w0
    HGP     x1, h264_nnz
    ldrb    w21, [x1, w0, uxtw]
6:  ldp     x0, x1, [sp, #48]       // nA, availA
    mov     w2, w21
    mov     w3, w22
    bl      h264_nC_combine
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #64
    ret

// h264_nC_luma_dc: vizinhos sao o bloco 5 (canto superior
// direito) do MB da esquerda e o bloco 10 (canto inferior
// esquerdo) do MB de cima, como se o DC fosse o bloco 0.
h264_nC_luma_dc:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     w19, #0
    mov     w20, #0
    HGV     w0, h264_cur_mb_x
    cbz     w0, 1f
    HGV     w0, h264_cur_mb
    sub     w0, w0, #1
    bl      h264_mb_avail
    cbz     w0, 1f
    mov     w20, #1
    HGV     w0, h264_cur_mb
    sub     w0, w0, #1
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #5
    HGP     x1, h264_nnz
    ldrb    w19, [x1, w0, uxtw]
1:  mov     w21, #0
    mov     w22, #0
    HGV     w0, h264_cur_mb_y
    cbz     w0, 2f
    HGV     w0, h264_cur_mb
    HGV     w1, h264_mb_w
    sub     w0, w0, w1
    bl      h264_mb_avail
    cbz     w0, 2f
    mov     w22, #1
    HGV     w0, h264_cur_mb
    HGV     w1, h264_mb_w
    sub     w0, w0, w1
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #10
    HGP     x1, h264_nnz
    ldrb    w21, [x1, w0, uxtw]
2:  mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    bl      h264_nC_combine
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #48
    ret

// h264_nC_chroma: w0=comp 0/1, w1=bloco 0..3 -> w0=nC
h264_nC_chroma:
    stp     x29, x30, [sp, #-80]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0                 // comp
    and     w20, w1, #1             // bx
    lsr     w21, w1, #1             // by
    mov     w22, #0                 // nA
    mov     w23, #0                 // availA
    cbnz    w20, 1f
    HGV     w0, h264_cur_mb_x
    cbz     w0, 2f
    HGV     w0, h264_cur_mb
    sub     w0, w0, #1
    bl      h264_mb_avail
    cbz     w0, 2f
    mov     w23, #1
    HGV     w0, h264_cur_mb
    sub     w0, w0, #1
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #16
    add     w0, w0, w19, lsl #2
    add     w0, w0, #1              // bloco (1,by): 1+by*2
    add     w0, w0, w21, lsl #1
    HGP     x1, h264_nnz
    ldrb    w22, [x1, w0, uxtw]
    b       2f
1:  mov     w23, #1
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #16
    add     w0, w0, w19, lsl #2
    add     w0, w0, w21, lsl #1     // bloco (0,by)
    HGP     x1, h264_nnz
    ldrb    w22, [x1, w0, uxtw]
2:  mov     w24, #0                 // nB (availB em pilha)
    mov     w0, #0
    str     w0, [sp, #64]
    cbnz    w21, 3f
    HGV     w0, h264_cur_mb_y
    cbz     w0, 4f
    HGV     w0, h264_cur_mb
    HGV     w1, h264_mb_w
    sub     w0, w0, w1
    bl      h264_mb_avail
    cbz     w0, 4f
    mov     w0, #1
    str     w0, [sp, #64]
    HGV     w0, h264_cur_mb
    HGV     w1, h264_mb_w
    sub     w0, w0, w1
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #16
    add     w0, w0, w19, lsl #2
    add     w0, w0, #2              // bloco (bx,1): 2+bx
    add     w0, w0, w20
    HGP     x1, h264_nnz
    ldrb    w24, [x1, w0, uxtw]
    b       4f
3:  mov     w0, #1
    str     w0, [sp, #64]
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #16
    add     w0, w0, w19, lsl #2
    add     w0, w0, w20              // bloco (bx,0)
    HGP     x1, h264_nnz
    ldrb    w24, [x1, w0, uxtw]
4:  mov     w0, w22
    mov     w1, w23
    mov     w2, w24
    ldr     w3, [sp, #64]
    bl      h264_nC_combine
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #80
    ret

// ------------------------------------------------------------
// Residuo: parse CAVLC para os buffers de coeficientes e
// reconstrucao (requantizacao + IDCT + soma a predicao).
// ------------------------------------------------------------
.globl h264_parse_residual
.globl h264_add_residual_luma
.globl h264_add_residual_chroma
.globl h264_set_mb_qp
.globl h264_finish_mb_info
.globl h264_decode_intra_mb

// h264_set_mb_qp: w0=QP luma do MB atual; deriva QP chroma
h264_set_mb_qp:
    HSV     h264_mb_qp_cur, w0
    HGV     w1, h264_chroma_off_cb
    add     w1, w0, w1
    cmp     w1, #0
    b.ge    1f
    mov     w1, #0
1:  cmp     w1, #51
    b.le    2f
    mov     w1, #51
2:  HGP     x2, h264_chroma_qp
    ldrb    w1, [x2, w1, uxtw]
    HSV     h264_qp_cb_cur, w1
    HGV     w1, h264_chroma_off_cr
    add     w1, w0, w1
    cmp     w1, #0
    b.ge    3f
    mov     w1, #0
3:  cmp     w1, #51
    b.le    4f
    mov     w1, #51
4:  HGP     x2, h264_chroma_qp
    ldrb    w1, [x2, w1, uxtw]
    HSV     h264_qp_cr_cur, w1
    ret

// h264_finish_mb_info: w0=tipo (0 intra 1 inter 2 skip)
// Preenche h264_mb_info do MB atual a partir dos globais
// (qp, mascaras de coeficientes, fatia) e marca descodificado.
h264_finish_mb_info:
    HGV     w1, h264_cur_mb
    HGP     x2, h264_mb_info
    add     x2, x2, x1, lsl #4
    strb    w0, [x2]
    HGV     w3, h264_mb_qp_cur
    strb    w3, [x2, #1]
    HGV     w3, h264_qp_cb_cur
    strb    w3, [x2, #2]
    HGV     w3, h264_qp_cr_cur
    strb    w3, [x2, #3]
    HGV     w3, h264_cur_slice_id
    strh    w3, [x2, #4]
    HGV     w3, h264_cur_luma_coeff_mask
    strh    w3, [x2, #6]
    HGV     w3, h264_cur_chroma_coeff_mask
    strb    w3, [x2, #8]
    HGV     w3, h264_disable_deblock
    strb    w3, [x2, #9]
    HGV     w3, h264_alpha_off
    strb    w3, [x2, #10]
    HGV     w3, h264_beta_off
    strb    w3, [x2, #11]
    HGV     w3, h264_cur_mb_flags
    strb    w3, [x2, #12]
    strb    wzr, [x2, #13]
    strh    wzr, [x2, #14]
    HGP     x2, h264_mb_decoded
    mov     w3, #1
    strb    w3, [x2, w1, uxtw]
    ret

// h264_parse_residual: w0=cbp, w1=intra16 -> w0=0/-1
// Ordem da sintaxe: DC luma (I16), AC/full luma por bloco
// em ordem de varrimento, DC chroma Cb/Cr, AC chroma Cb, Cr.
h264_parse_residual:
    stp     x29, x30, [sp, #-80]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0                 // cbp
    mov     w20, w1                 // intra16
    HSV     h264_mb_cbp_cur, w19
    // zerar coeficientes e nnz do MB (NEON, fase 6:
    // buffers contiguos, ver seccao de estado)
    movi    v31.16b, #0
    HGP     x0, h264_coeff_luma
    mov     x1, #((256+64+64)*4/32)
1:  stp     q31, q31, [x0], #32
    subs    x1, x1, #1
    b.ne    1b
    HGP     x0, h264_dc_luma
    stp     q31, q31, [x0], #32
    stp     q31, q31, [x0], #32
    stp     q31, q31, [x0]
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    HGP     x1, h264_nnz
    add     x1, x1, x0
    str     xzr, [x1]
    str     xzr, [x1, #8]
    str     xzr, [x1, #16]
    mov     w0, #0
    HSV     h264_cur_luma_coeff_mask, w0
    HSV     h264_cur_chroma_coeff_mask, w0
    HSV     h264_dc_nnz_cur, w0
    // ---- luma ----
    cbz     w20, 10f
    bl      h264_nC_luma_dc
    mov     w1, w0
    HGP     x0, h264_dc_luma
    mov     w2, #16
    bl      h264_cavlc_block
    cmp     w0, #0
    b.lt    .Lres_erro
    HSV     h264_dc_nnz_cur, w0
    and     w0, w19, #15
    cmp     w0, #15
    b.ne    20f                     // sem AC luma
    mov     w21, #0                 // bloco
4:  cmp     w21, #16
    b.ge    20f
    mov     w0, w21
    bl      h264_nC_luma
    mov     w1, w0
    HGP     x0, h264_coeff_luma
    add     x0, x0, x21, lsl #6
    add     x0, x0, #4              // AC: posicoes 1..15
    mov     w2, #15
    bl      h264_cavlc_block
    cmp     w0, #0
    b.lt    .Lres_erro
    bl      h264_store_nnz_luma     // w0=total, w21=bloco
    add     w21, w21, #1
    b       4b
10: // I4/inter: blocos por quadrante 8x8 (cbp bits 0..3),
    // ordem de varrimento 0..15 ja agrupa os quadrantes
    mov     w21, #0
11: cmp     w21, #16
    b.ge    20f
    lsr     w0, w21, #2             // quadrante
    mov     w1, #1
    lsl     w1, w1, w0
    tst     w19, w1
    b.eq    12f
    mov     w0, w21
    bl      h264_nC_luma
    mov     w1, w0
    HGP     x0, h264_coeff_luma
    add     x0, x0, x21, lsl #6
    mov     w2, #16
    bl      h264_cavlc_block
    cmp     w0, #0
    b.lt    .Lres_erro
    bl      h264_store_nnz_luma
12: add     w21, w21, #1
    b       11b
20: // ---- chroma DC ----
    lsr     w0, w19, #4
    and     w0, w0, #3              // cbp_chroma 0/1/2
    cbz     w0, 30f
    mov     w1, #-1
    HGP     x0, h264_dc_u
    mov     w2, #4
    bl      h264_cavlc_block
    cmp     w0, #0
    b.lt    .Lres_erro
    mov     w1, #-1
    HGP     x0, h264_dc_v
    mov     w2, #4
    bl      h264_cavlc_block
    cmp     w0, #0
    b.lt    .Lres_erro
    lsr     w0, w19, #4
    and     w0, w0, #3
    cmp     w0, #2
    b.ne    30f
    // ---- chroma AC: comp 0 depois 1, blocos 0..3 ----
    mov     w22, #0                 // comp
21: cmp     w22, #2
    b.ge    30f
    mov     w21, #0                 // bloco
22: cmp     w21, #4
    b.ge    23f
    mov     w0, w22
    mov     w1, w21
    bl      h264_nC_chroma
    mov     w1, w0
    HGP     x0, h264_coeff_u
    add     x0, x0, x22, lsl #8     // 64 words por comp
    add     x0, x0, x21, lsl #6
    add     x0, x0, #4
    mov     w2, #15
    bl      h264_cavlc_block
    cmp     w0, #0
    b.lt    .Lres_erro
    // nnz chroma
    HGV     w1, h264_cur_mb
    mov     w2, #24
    mul     w1, w1, w2
    add     w1, w1, #16
    add     w1, w1, w22, lsl #2
    add     w1, w1, w21
    HGP     x2, h264_nnz
    strb    w0, [x2, w1, uxtw]
    add     w21, w21, #1
    b       22b
23: add     w22, w22, #1
    b       21b
30: // mascaras de coeficientes para o deblocking
    bl      h264_build_coeff_masks  // w19=cbp w20=intra16
    HGV     w0, h264_bs_err
    cbnz    w0, .Lres_erro
    mov     w0, #0
    b       .Lres_ret
.Lres_erro:
    mov     w0, #-1
.Lres_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #80
    ret

// h264_store_nnz_luma: w0=total, w21=bloco (preserva w21)
h264_store_nnz_luma:
    HGV     w1, h264_cur_mb
    mov     w2, #24
    mul     w1, w1, w2
    add     w1, w1, w21
    HGP     x2, h264_nnz
    strb    w0, [x2, w1, uxtw]
    ret

// h264_build_coeff_masks: w19=cbp, w20=intra16
// Mascara luma bit by*4+bx (raster) se o bloco tem
// coeficiente nao nulo (AC/full ou DC em I16); chroma
// bits 0..3 Cb, 4..7 Cr idem.
h264_build_coeff_masks:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    // w19/w20 ja vem do chamador (nao recarregar)
    mov     w21, #0                 // mascara luma
    mov     w22, #0                 // bloco varrimento
1:  cmp     w22, #16
    b.ge    3f
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, w22
    HGP     x1, h264_nnz
    ldrb    w0, [x1, w0, uxtw]
    cbnz    w0, 2f
    cbz     w20, 21f
    // DC do bloco: dc_luma em ordem de varrimento do bloco
    // DC; posicao raster do bloco = zigzag[scan_dc]... o
    // coeficiente DC do bloco (bx,by) esta no indice de
    // varrimento cujo zigzag da by*4+bx. Precomputado:
    // dc_scan_por_bloco[bloco] via tabela zigzag inversa:
    // scan_dc = posicao i com zigzag4[i]=raster.
    // Raster do bloco atual:
    and     w0, w22, #1
    lsr     w1, w22, #2
    and     w1, w1, #1
    orr     w0, w0, w1, lsl #1      // bx
    lsr     w1, w22, #1
    and     w1, w1, #1
    lsr     w2, w22, #3
    and     w2, w2, #1
    orr     w1, w1, w2, lsl #1      // by
    add     w0, w0, w1, lsl #2      // raster
    // procurar i com zigzag4[i]==raster
    HGP     x1, h264_zigzag4
    mov     w2, #0
11: ldrb    w3, [x1, w2, uxtw]
    cmp     w3, w0
    b.eq    12f
    add     w2, w2, #1
    cmp     w2, #16
    b.lt    11b
    b       21f
12: HGP     x1, h264_dc_luma
    ldr     w3, [x1, w2, uxtw #2]
    cbz     w3, 21f
2:  // por bit raster do bloco
    and     w0, w22, #1
    lsr     w1, w22, #2
    and     w1, w1, #1
    orr     w0, w0, w1, lsl #1
    lsr     w1, w22, #1
    and     w1, w1, #1
    lsr     w2, w22, #3
    and     w2, w2, #1
    orr     w1, w1, w2, lsl #1
    add     w0, w0, w1, lsl #2
    mov     w1, #1
    lsl     w1, w1, w0
    orr     w21, w21, w1
21: add     w22, w22, #1
    b       1b
3:  HSV     h264_cur_luma_coeff_mask, w21
    // chroma
    mov     w21, #0
    mov     w22, #0                 // comp*4+bloco 0..7
4:  cmp     w22, #8
    b.ge    6f
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #16
    add     w0, w0, w22
    HGP     x1, h264_nnz
    ldrb    w0, [x1, w0, uxtw]
    cbnz    w0, 5f
    lsr     w0, w19, #4
    and     w0, w0, #3
    cbz     w0, 51f                  // sem DC chroma
    // dc do bloco: dc_u/dc_v ordem de varrimento = raster
    HGP     x1, h264_dc_u
    lsr     w0, w22, #2
    add     x1, x1, x0, lsl #4      // 4 words por comp
    and     w0, w22, #3
    ldr     w0, [x1, w0, uxtw #2]
    cbz     w0, 51f
5:  mov     w1, #1
    lsl     w1, w1, w22
    orr     w21, w21, w1
51: add     w22, w22, #1
    b       4b
6:  HSV     h264_cur_chroma_coeff_mask, w21
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #48
    ret

// ------------------------------------------------------------
// NEON (fase 6): transformada/residuo. Mesma aritmetica
// inteira escalar, bit a bit (requantizacao com
// LevelScale=weightScale*normAdjust e arredondamento da
// norma, borboletas com >>1 aritmetico, soma com clip por
// sqxtn/sqxtun). So registos v0-v7/v16-v27 (caller-saved).
// ------------------------------------------------------------

// Transposta 4x4 i32: v0..v3 linhas -> v0..v3 colunas
// (ou o inverso). Clobbers v16-v19.
.macro h264_transpose4
    trn1 v16.4s, v0.4s, v1.4s
    trn2 v17.4s, v0.4s, v1.4s
    trn1 v18.4s, v2.4s, v3.4s
    trn2 v19.4s, v2.4s, v3.4s
    mov v0.d[0], v16.d[0]
    mov v0.d[1], v18.d[0]
    mov v1.d[0], v17.d[0]
    mov v1.d[1], v19.d[0]
    mov v2.d[0], v16.d[1]
    mov v2.d[1], v18.d[1]
    mov v3.d[0], v17.d[1]
    mov v3.d[1], v19.d[1]
.endm

// Borboleta 1D da IDCT (norma 8.5.12.2) sobre v0..v3:
// g0=d0+d2 g1=d0-d2 g2=(d1>>1)-d3 g3=d1+(d3>>1)
// e0=g0+g3 e1=g1+g2 e2=g1-g2 e3=g0-g3. Clobbers v16-v19.
.macro h264_idct_butterfly
    add v16.4s, v0.4s, v2.4s
    sub v17.4s, v0.4s, v2.4s
    sshr v18.4s, v1.4s, #1
    sub v18.4s, v18.4s, v3.4s
    sshr v19.4s, v3.4s, #1
    add v19.4s, v19.4s, v1.4s
    add v0.4s, v16.4s, v19.4s
    add v1.4s, v17.4s, v18.4s
    sub v2.4s, v17.4s, v18.4s
    sub v3.4s, v16.4s, v19.4s
.endm

// Hadamard 4x4 1D sobre v0..v3: f0=d0+d1+d2+d3
// f1=d0+d1-d2-d3 f2=d0-d1-d2+d3 f3=d0-d1+d2-d3.
.macro h264_hadamard4
    add v16.4s, v0.4s, v1.4s
    sub v17.4s, v0.4s, v1.4s
    add v18.4s, v2.4s, v3.4s
    sub v19.4s, v2.4s, v3.4s
    add v0.4s, v16.4s, v18.4s
    sub v1.4s, v16.4s, v18.4s
    sub v2.4s, v17.4s, v19.4s
    add v3.4s, v17.4s, v19.4s
.endm

// Desvarrer zigzag 4x4: coeficientes i32[16] em [x0]
// (ordem de varrimento) -> v0..v3 linhas raster.
// Clobbers v16-v23, x1.
.macro h264_unzigzag4
    ld1 {v0.16b, v1.16b, v2.16b, v3.16b}, [x0]
    HGP x1, h264_zigzag_tbl
    ld1 {v16.16b, v17.16b, v18.16b, v19.16b}, [x1]
    tbl v20.16b, {v0.16b, v1.16b, v2.16b, v3.16b}, v16.16b
    tbl v21.16b, {v0.16b, v1.16b, v2.16b, v3.16b}, v17.16b
    tbl v22.16b, {v0.16b, v1.16b, v2.16b, v3.16b}, v18.16b
    tbl v23.16b, {v0.16b, v1.16b, v2.16b, v3.16b}, v19.16b
    mov v0.16b, v20.16b
    mov v1.16b, v21.16b
    mov v2.16b, v22.16b
    mov v3.16b, v23.16b
.endm

// h264_idct_add: x0=coeficientes i32[16] raster (niveis),
// w1=QP, w2=1 se o DC ja vem requantizado (I16/chroma DC),
// x3=ptr do bloco 4x4 no plano, w4=stride, w5=indice da
// scaling_list (0..5). Requantiza com
// LevelScale=weightScale*normAdjust (norma 8.5.9/8.5.12:
// QP>=24: d=(c*LevelScale)<<(QP/6-4); QP<24:
// d=(c*LevelScale+(1<<(3-QP/6)))>>(4-QP/6); com lista
// plana weightScale=16 isto reduz ao plano anterior),
// IDCT inteira da norma, soma a predicao com clip 0..255.
h264_idct_add:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    mov     x19, x0                 // coeficientes
    mov     w20, w1                 // QP
    mov     w21, w2                 // dc ja escalado
    mov     x22, x3                 // destino
    mov     w23, w4                 // stride
    mov     w24, w5                 // scaling_list
    ldr     q0, [x19]
    ldr     q1, [x19, #16]
    ldr     q2, [x19, #32]
    ldr     q3, [x19, #48]
    orr     v16.16b, v0.16b, v1.16b
    orr     v16.16b, v16.16b, v2.16b
    orr     v16.16b, v16.16b, v3.16b
    umaxv   b16, v16.16b
    fmov    w9, s16
    tst     w9, #255
    b.eq    .Lidct_ret              // residuo nulo
    // normAdjust por categoria: linha par [v0,v2,v0,v2],
    // linha impar [v2,v1,v2,v1] (categorias da norma)
    mov     w9, #6
    udiv    w10, w20, w9            // QP/6
    msub    w11, w10, w9, w20       // QP%6
    mov     w9, #3
    mul     w11, w11, w9
    HGP     x12, h264_norm_adjust
    add     x12, x12, x11
    ldrb    w13, [x12]              // categoria 0
    ldrb    w14, [x12, #1]          // categoria 1
    ldrb    w15, [x12, #2]          // categoria 2
    dup     v16.4s, w13
    ins     v16.s[1], w15
    ins     v16.s[3], w15
    dup     v17.4s, w15
    ins     v17.s[1], w14
    ins     v17.s[3], w14
    // weightScale raster da lista -> v21..v24 por linha
    HGP     x12, h264_cur_scaling
    add     x12, x12, x24, lsl #4
    ld1     {v18.16b}, [x12]
    uxtl    v19.8h, v18.8b
    uxtl2   v20.8h, v18.16b
    uxtl    v21.4s, v19.4h
    uxtl2   v22.4s, v19.8h
    uxtl    v23.4s, v20.4h
    uxtl2   v24.4s, v20.8h
    mul     v21.4s, v21.4s, v16.4s  // LevelScale linha 0
    mul     v22.4s, v22.4s, v17.4s
    mul     v23.4s, v23.4s, v16.4s
    mul     v24.4s, v24.4s, v17.4s
    mul     v0.4s, v0.4s, v21.4s
    mul     v1.4s, v1.4s, v22.4s
    mul     v2.4s, v2.4s, v23.4s
    mul     v3.4s, v3.4s, v24.4s
    // arredondamento/deslocamento conforme QP (sshl com
    // contagem negativa = asr, como no escalar)
    cmp     w20, #24
    b.ge    1f
    mov     w13, #3
    sub     w13, w13, w10
    mov     w14, #1
    lsl     w14, w14, w13           // 1<<(3-QP/6)
    dup     v25.4s, w14
    mov     w13, #4
    sub     w13, w13, w10
    neg     w13, w13                // -(4-QP/6)
    dup     v26.4s, w13
    b       2f
1:  movi    v25.4s, #0
    sub     w13, w10, #4            // QP/6-4
    dup     v26.4s, w13
2:  add     v0.4s, v0.4s, v25.4s
    sshl    v0.4s, v0.4s, v26.4s
    add     v1.4s, v1.4s, v25.4s
    sshl    v1.4s, v1.4s, v26.4s
    add     v2.4s, v2.4s, v25.4s
    sshl    v2.4s, v2.4s, v26.4s
    add     v3.4s, v3.4s, v25.4s
    sshl    v3.4s, v3.4s, v26.4s
    // DC ja requantizado substitui o calculado
    cbz     w21, 3f
    ldr     w9, [x19]
    ins     v0.s[0], w9
3:  // IDCT: transposta -> borboleta (linhas) -> transposta
    // -> borboleta (colunas); v0..v3 = linhas finais f
    h264_transpose4
    h264_idct_butterfly
    h264_transpose4
    h264_idct_butterfly
    // somar (f+32)>>6 a predicao, clip 0..255
    movi    v25.4s, #32
    mov     x9, x22
    add     v0.4s, v0.4s, v25.4s
    sshr    v0.4s, v0.4s, #6
    ldr     s16, [x9]
    uxtl    v16.8h, v16.8b
    sxtl    v16.4s, v16.4h
    add     v0.4s, v0.4s, v16.4s
    sqxtn   v16.4h, v0.4s
    sqxtun  v16.8b, v16.8h
    str     s16, [x9]
    add     x9, x9, x23
    add     v1.4s, v1.4s, v25.4s
    sshr    v1.4s, v1.4s, #6
    ldr     s16, [x9]
    uxtl    v16.8h, v16.8b
    sxtl    v16.4s, v16.4h
    add     v1.4s, v1.4s, v16.4s
    sqxtn   v16.4h, v1.4s
    sqxtun  v16.8b, v16.8h
    str     s16, [x9]
    add     x9, x9, x23
    add     v2.4s, v2.4s, v25.4s
    sshr    v2.4s, v2.4s, #6
    ldr     s16, [x9]
    uxtl    v16.8h, v16.8b
    sxtl    v16.4s, v16.4h
    add     v2.4s, v2.4s, v16.4s
    sqxtn   v16.4h, v2.4s
    sqxtun  v16.8b, v16.8h
    str     s16, [x9]
    add     x9, x9, x23
    add     v3.4s, v3.4s, v25.4s
    sshr    v3.4s, v3.4s, #6
    ldr     s16, [x9]
    uxtl    v16.8h, v16.8b
    sxtl    v16.4s, v16.4h
    add     v3.4s, v3.4s, v16.4s
    sqxtn   v16.4h, v3.4s
    sqxtun  v16.8b, v16.8h
    str     s16, [x9]
.Lidct_ret:
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// h264_luma_dc_dequant: dc_luma (varrimento) -> h264_dc_y
// raster[by*4+bx], Hadamard 4x4 + escala (norma 8.5.10).
h264_luma_dc_dequant:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x22, [sp, #16]
    HGP     x0, h264_dc_luma
    h264_unzigzag4                  // v0..v3 linhas raster
    h264_transpose4
    h264_hadamard4                  // linhas
    h264_transpose4
    h264_hadamard4                  // colunas
    // escala (norma 8.5.10, LevelScale=v0*weightScale[0][0]
    // da lista intra Y): QP>=36: (f*LS)<<(QP/6-6);
    // QP<36: (f*LS + (1<<(5-QP/6)))>>(6-QP/6)
    HGV     w19, h264_mb_qp_cur
    mov     w0, #6
    udiv    w20, w19, w0            // QP/6
    msub    w0, w20, w0, w19        // QP%6
    mov     w1, #3
    mul     w0, w0, w1              // categoria 0
    HGP     x1, h264_norm_adjust
    ldrb    w21, [x1, w0, uxtw]     // v0
    HGP     x1, h264_cur_scaling
    ldrb    w1, [x1]                // weightScale intra Y [0][0]
    mul     w21, w21, w1            // LevelScale
    dup     v25.4s, w21
    cmp     w19, #36
    b.ge    1f
    mov     w0, #5
    sub     w0, w0, w20
    mov     w1, #1
    lsl     w1, w1, w0              // 1<<(5-QP/6)
    dup     v26.4s, w1
    mov     w0, #6
    sub     w0, w0, w20
    neg     w0, w0                  // -(6-QP/6)
    dup     v27.4s, w0
    b       2f
1:  movi    v26.4s, #0
    sub     w0, w20, #6             // QP/6-6
    dup     v27.4s, w0
2:  mul     v0.4s, v0.4s, v25.4s
    add     v0.4s, v0.4s, v26.4s
    sshl    v0.4s, v0.4s, v27.4s
    mul     v1.4s, v1.4s, v25.4s
    add     v1.4s, v1.4s, v26.4s
    sshl    v1.4s, v1.4s, v27.4s
    mul     v2.4s, v2.4s, v25.4s
    add     v2.4s, v2.4s, v26.4s
    sshl    v2.4s, v2.4s, v27.4s
    mul     v3.4s, v3.4s, v25.4s
    add     v3.4s, v3.4s, v26.4s
    sshl    v3.4s, v3.4s, v27.4s
    HGP     x22, h264_dc_y
    str     q0, [x22]
    str     q1, [x22, #16]
    str     q2, [x22, #32]
    str     q3, [x22, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// h264_chroma_dc_dequant: w0=comp -> h264_dc_c raster[4]
// Hadamard 2x2 + escala (norma 8.5.11, LevelScale=
// v0*weightScale[0][0] da lista Cb/Cr intra ou inter
// conforme h264_mb_is_inter): QP>=30: (f*LS)<<(QP/6-5);
// QP<30: (f*LS)>>(5-QP/6), sem arredondamento.
h264_chroma_dc_dequant:
    // weightScale[0][0] da lista da componente -> w13
    HGV     w13, h264_mb_is_inter
    mov     w14, #3
    mul     w13, w13, w14
    add     w13, w13, #1
    add     w13, w13, w0            // indice da lista
    HGP     x14, h264_cur_scaling
    add     x14, x14, x13, lsl #4
    ldrb    w13, [x14]
    HGP     x1, h264_dc_u
    add     x1, x1, x0, lsl #4
    ldr     w2, [x1]                // c00
    ldr     w3, [x1, #4]            // c01
    ldr     w4, [x1, #8]            // c10
    ldr     w5, [x1, #12]           // c11
    add     w6, w2, w3
    sub     w7, w2, w3
    add     w8, w4, w5
    sub     w9, w4, w5
    HGP     x1, h264_dc_c
    add     w2, w6, w8
    str     w2, [x1]
    add     w2, w7, w9
    str     w2, [x1, #4]
    sub     w2, w6, w8
    str     w2, [x1, #8]
    sub     w2, w7, w9
    str     w2, [x1, #12]
    // QP da componente
    cbz     w0, 1f
    HGV     w10, h264_qp_cr_cur
    b       2f
1:  HGV     w10, h264_qp_cb_cur
2:  mov     w0, #6
    udiv    w11, w10, w0            // QP/6
    msub    w0, w11, w0, w10        // QP%6
    mov     w2, #3
    mul     w0, w0, w2
    HGP     x2, h264_norm_adjust
    ldrb    w12, [x2, w0, uxtw]     // v0
    mul     w12, w12, w13           // LevelScale
    // escala NEON dos 4 DC (mesma aritmetica)
    ldr     q0, [x1]
    dup     v1.4s, w12
    mul     v0.4s, v0.4s, v1.4s
    cmp     w10, #30
    b.lt    4f
    sub     w3, w11, #5
    dup     v1.4s, w3
    sshl    v0.4s, v0.4s, v1.4s
    b       5f
4:  mov     w3, #5
    sub     w3, w3, w11
    neg     w3, w3
    dup     v1.4s, w3
    sshl    v0.4s, v0.4s, v1.4s
5:  str     q0, [x1]
    ret

// h264_block_raster_coeff: x0=coeficientes varrimento[16]
// -> h264_tmp_block raster[16] (NEON tbl, fase 6)
h264_block_raster_coeff:
    h264_unzigzag4
    HGP     x1, h264_tmp_block
    str     q0, [x1]
    str     q1, [x1, #16]
    str     q2, [x1, #32]
    str     q3, [x1, #48]
    ret

// h264_add_residual_luma_block: w0=bloco varrimento,
// w1=intra16. Predicao ja esta no plano Y.
h264_add_residual_luma_block:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    // salto de bloco nulo (fase 6): nnz=0 e, em I16,
    // DC requantizado=0 => residuo zero, predicao intacta
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, w19
    HGP     x1, h264_nnz
    ldrb    w0, [x1, w0, uxtw]
    cbnz    w0, .Lresblk_run
    cbz     w20, .Lresblk_skip
    and     w0, w19, #1
    lsr     w1, w19, #2
    and     w1, w1, #1
    orr     w0, w0, w1, lsl #1      // bx
    lsr     w1, w19, #1
    and     w1, w1, #1
    lsr     w2, w19, #3
    and     w2, w2, #1
    orr     w1, w1, w2, lsl #1      // by
    add     w0, w0, w1, lsl #2      // raster
    HGP     x1, h264_dc_y
    ldr     w0, [x1, w0, uxtw #2]
    cbz     w0, .Lresblk_skip
.Lresblk_run:
    HGP     x0, h264_coeff_luma
    add     x0, x0, x19, lsl #6
    bl      h264_block_raster_coeff
    cbz     w20, 1f
    // DC requantizado do bloco (bx,by)
    and     w0, w19, #1
    lsr     w1, w19, #2
    and     w1, w1, #1
    orr     w0, w0, w1, lsl #1      // bx
    lsr     w1, w19, #1
    and     w1, w1, #1
    lsr     w2, w19, #3
    and     w2, w2, #1
    orr     w1, w1, w2, lsl #1      // by
    add     w0, w0, w1, lsl #2      // raster
    HGP     x1, h264_dc_y
    ldr     w0, [x1, w0, uxtw #2]
    HGP     x1, h264_tmp_block
    str     w0, [x1]
1:  // destino no plano
    and     w21, w19, #1
    lsr     w1, w19, #2
    and     w1, w1, #1
    orr     w21, w21, w1, lsl #1    // bx
    lsr     w22, w19, #1
    and     w22, w22, #1
    lsr     w1, w19, #3
    and     w1, w1, #1
    orr     w22, w22, w1, lsl #1    // by
    HGV     x3, h264_cur_y
    HGV     w0, h264_cur_mb_y
    lsl     w0, w0, #4
    add     w0, w0, w22, lsl #2
    HGV     w4, h264_stride_y
    mul     w0, w0, w4
    add     x3, x3, x0
    HGV     w0, h264_cur_mb_x
    lsl     w0, w0, #4
    add     w0, w0, w21, lsl #2
    add     x3, x3, x0
    HGP     x0, h264_tmp_block
    HGV     w1, h264_mb_qp_cur
    mov     w2, w20
    HGV     w4, h264_stride_y
    HGV     w5, h264_mb_is_inter
    mov     w6, #3
    mul     w5, w5, w6              // lista Y intra/inter
    bl      h264_idct_add
.Lresblk_skip:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #48
    ret

// h264_add_residual_luma: w0=intra16 (todos os blocos)
h264_add_residual_luma:
    stp     x29, x30, [sp, #-32]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    mov     w19, w0
    cbz     w19, 1f
    bl      h264_luma_dc_dequant
1:  mov     w20, #0
2:  cmp     w20, #16
    b.ge    3f
    mov     w0, w20
    mov     w1, w19
    bl      h264_add_residual_luma_block
    add     w20, w20, #1
    b       2b
3:  ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

// h264_add_residual_chroma: predicao ja nos planos U/V
h264_add_residual_chroma:
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    HGV     w0, h264_mb_cbp_cur
    lsr     w0, w0, #4
    and     w19, w0, #3             // cbp_chroma
    cbz     w19, .Lchr_ret
    mov     w20, #0                 // comp
1:  cmp     w20, #2
    b.ge    .Lchr_ret
    mov     w0, w20
    bl      h264_chroma_dc_dequant  // -> h264_dc_c
    mov     w21, #0                 // bloco
2:  cmp     w21, #4
    b.ge    3f
    // salto de bloco nulo (fase 6): nnz AC=0 e DC=0
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    add     w0, w0, #16
    add     w0, w0, w20, lsl #2
    add     w0, w0, w21
    HGP     x1, h264_nnz
    ldrb    w0, [x1, w0, uxtw]
    cbnz    w0, .Lchr_run
    HGP     x1, h264_dc_c
    ldr     w0, [x1, w21, uxtw #2]
    cbz     w0, .Lchr_skip
.Lchr_run:
    HGP     x0, h264_coeff_u
    add     x0, x0, x20, lsl #8
    add     x0, x0, x21, lsl #6
    bl      h264_block_raster_coeff
    HGP     x1, h264_dc_c
    ldr     w0, [x1, w21, uxtw #2]
    HGP     x1, h264_tmp_block
    str     w0, [x1]
    // destino: bloco (bx,by) no plano da componente
    and     w22, w21, #1            // bx
    lsr     w23, w21, #1            // by
    cbz     w20, 21f
    HGV     x3, h264_cur_v
    b       22f
21: HGV     x3, h264_cur_u
22: HGV     w0, h264_cur_mb_y
    lsl     w0, w0, #3
    add     w0, w0, w23, lsl #2
    HGV     w4, h264_stride_c
    mul     w0, w0, w4
    add     x3, x3, x0
    HGV     w0, h264_cur_mb_x
    lsl     w0, w0, #3
    add     w0, w0, w22, lsl #2
    add     x3, x3, x0
    HGP     x0, h264_tmp_block
    cbz     w20, 23f
    HGV     w1, h264_qp_cr_cur
    b       24f
23: HGV     w1, h264_qp_cb_cur
24: mov     w2, #1                  // DC ja escalado
    HGV     w4, h264_stride_c
    HGV     w5, h264_mb_is_inter
    mov     w6, #3
    mul     w5, w5, w6
    add     w5, w5, #1
    add     w5, w5, w20             // lista Cb/Cr intra/inter
    bl      h264_idct_add
.Lchr_skip:
    add     w21, w21, #1
    b       2b
3:  add     w20, w20, #1
    b       1b
.Lchr_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #64
    ret

// ------------------------------------------------------------
// Predicao intra. Amostras vizinhas obtidas com verificacao
// de disponibilidade (MB descodificado, mesma fatia,
// constrained_intra) e substituicao da norma.
// ------------------------------------------------------------
// h264_fetch_sample: w0=x, w1=y (coordenadas do plano),
// w2=plano 0=Y 1=U 2=V -> w0=amostra, w1=disponivel
h264_fetch_sample:
    stp     x29, x30, [sp, #-48]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    cmp     w19, #0
    b.lt    .Lfetch_nao
    cmp     w20, #0
    b.lt    .Lfetch_nao
    // MB da amostra
    cbz     w21, 1f
    lsr     w0, w19, #3
    lsr     w1, w20, #3
    b       2f
1:  lsr     w0, w19, #4
    lsr     w1, w20, #4
2:  HGV     w2, h264_mb_w
    cmp     w0, w2
    b.ge    .Lfetch_nao
    HGV     w3, h264_mb_h
    cmp     w1, w3
    b.ge    .Lfetch_nao
    madd    w22, w1, w2, w0         // mb da amostra
    HGV     w0, h264_cur_mb
    cmp     w22, w0
    b.ne    3f
    // dentro do MB atual: so blocos 4x4 ja reconstruidos
    // (h264_cur_blk_scan = bloco em curso; -1 = nenhum)
    cbnz    w21, .Lfetch_nao       // chroma: nunca dentro
    HGV     w0, h264_cur_blk_scan
    cmp     w0, #0
    b.lt    .Lfetch_nao
    // bloco da amostra dentro do MB
    HGV     w1, h264_cur_mb_x
    lsl     w1, w1, #4
    sub     w1, w19, w1
    lsr     w1, w1, #2              // bx
    HGV     w2, h264_cur_mb_y
    lsl     w2, w2, #4
    sub     w2, w20, w2
    lsr     w2, w2, #2              // by
    mov     w0, w1
    mov     w1, w2
    bl      h264_blk_scan
    HGV     w1, h264_cur_blk_scan
    cmp     w0, w1
    b.ge    .Lfetch_nao
    b       4f
3:  mov     w0, w22
    bl      h264_mb_avail
    cbz     w0, .Lfetch_nao
4:  // ler a amostra
    cbz     w21, 5f
    cmp     w21, #1
    b.eq    6f
    HGV     x0, h264_cur_v
    b       7f
6:  HGV     x0, h264_cur_u
7:  HGV     w1, h264_stride_c
    madd    w1, w20, w1, w19
    ldrb    w0, [x0, w1, uxtw]
    b       8f
5:  HGV     x0, h264_cur_y
    HGV     w1, h264_stride_y
    madd    w1, w20, w1, w19
    ldrb    w0, [x0, w1, uxtw]
8:  mov     w1, #1
    b       .Lfetch_ret
.Lfetch_nao:
    mov     w0, #128
    mov     w1, #0
.Lfetch_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x29, x30, [sp], #48
    ret

// h264_gather_neigh: w0=x0, w1=y0 (origem do bloco no
// plano), w2=plano, w3=n (4/8/16 amostras em cima/esquerda)
// Preenche h264_neigh_top[n], h264_neigh_left[n],
// h264_neigh_corner; -> w0=top_disp, w1=left_disp,
// w2=corner_disp
h264_gather_neigh:
    stp     x29, x30, [sp, #-80]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, #0                 // top_disp
    mov     w24, #0                 // left_disp (corner na pilha)
    mov     w0, #0
    str     w0, [sp, #64]
    // canto
    sub     w0, w19, #1
    sub     w1, w20, #1
    mov     w2, w21
    bl      h264_fetch_sample
    HSV     h264_neigh_corner, w0
    str     w1, [sp, #64]
    // cima
    mov     w0, #0
    str     w0, [sp, #68]           // i
1:  ldr     w0, [sp, #68]
    cmp     w0, w22
    b.ge    2f
    add     w0, w19, w0
    sub     w1, w20, #1
    mov     w2, w21
    bl      h264_fetch_sample
    ldr     w2, [sp, #68]
    HGP     x3, h264_neigh_top
    strb    w0, [x3, w2, uxtw]
    cbnz    w2, 11f
    mov     w23, w1
11: add     w2, w2, #1
    str     w2, [sp, #68]
    b       1b
2:  mov     w0, #0
    str     w0, [sp, #68]
3:  ldr     w0, [sp, #68]
    cmp     w0, w22
    b.ge    4f
    sub     w0, w19, #1
    ldr     w1, [sp, #68]
    add     w1, w20, w1
    mov     w2, w21
    bl      h264_fetch_sample
    ldr     w2, [sp, #68]
    HGP     x3, h264_neigh_left
    strb    w0, [x3, w2, uxtw]
    cbnz    w2, 31f
    mov     w24, w1
31: add     w2, w2, #1
    str     w2, [sp, #68]
    b       3b
4:  mov     w0, w23
    mov     w1, w24
    ldr     w2, [sp, #64]
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #80
    ret

// h264_pred16: w0=modo 0=V 1=H 2=DC 3=Plano
h264_pred16:
    stp     x29, x30, [sp, #-64]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0                 // modo
    mov     w0, #-1
    HSV     h264_cur_blk_scan, w0
    HGV     w0, h264_cur_mb_x
    lsl     w0, w0, #4
    HGV     w1, h264_cur_mb_y
    lsl     w1, w1, #4
    mov     w2, #0
    mov     w3, #16
    bl      h264_gather_neigh
    mov     w20, w0                 // top_disp
    mov     w21, w1                 // left_disp
    // modo impossivel por disponibilidade -> DC (o
    // codificador nunca o emite; nao crashar)
    cmp     w19, #0
    b.ne    1f
    cbz     w20, .Lp16_dc
    b       .Lp16_escreve
1:  cmp     w19, #1
    b.ne    2f
    cbz     w21, .Lp16_dc
    b       .Lp16_escreve
2:  cmp     w19, #3
    b.ne    .Lp16_escreve
    cbz     w20, .Lp16_dc
    cbz     w21, .Lp16_dc
    b       .Lp16_escreve
.Lp16_dc:
    mov     w19, #2
.Lp16_escreve:
    // valor DC (se modo 2) em w22
    mov     w22, #128
    cmp     w19, #2
    b.ne    3f
    HGP     x0, h264_neigh_top
    HGP     x1, h264_neigh_left
    mov     w2, #0                  // soma cima
    mov     w3, #0                  // soma esquerda
    mov     w4, #0
21: cmp     w4, #16
    b.ge    22f
    ldrb    w5, [x0, w4, uxtw]
    add     w2, w2, w5
    ldrb    w5, [x1, w4, uxtw]
    add     w3, w3, w5
    add     w4, w4, #1
    b       21b
22: cbz     w20, 23f
    cbz     w21, 24f
    add     w22, w2, w3
    add     w22, w22, #16
    lsr     w22, w22, #5
    b       3f
23: cbz     w21, 3f
    add     w22, w3, #8
    lsr     w22, w22, #4
    b       3f
24: add     w22, w2, #8
    lsr     w22, w22, #4
3:  // plano: a/b/c em w22/w23/w24 (reutilizar)
    cmp     w19, #3
    b.ne    4f
    HGP     x0, h264_neigh_top
    HGP     x1, h264_neigh_left
    mov     w2, #0                  // H
    mov     w3, #0                  // V
    mov     w4, #0
31: cmp     w4, #8
    b.ge    32f
    add     w5, w4, #8
    ldrb    w5, [x0, w5, uxtw]
    mov     w6, #6
    sub     w6, w6, w4
    cmp     w6, #0
    b.lt    311f
    ldrb    w6, [x0, w6, uxtw]
    b       312f
311: HGV    w6, h264_neigh_corner
312: sub    w5, w5, w6
    add     w6, w4, #1
    madd    w2, w5, w6, w2
    add     w5, w4, #8
    ldrb    w5, [x1, w5, uxtw]
    mov     w6, #6
    sub     w6, w6, w4
    cmp     w6, #0
    b.lt    313f
    ldrb    w6, [x1, w6, uxtw]
    b       314f
313: HGV    w6, h264_neigh_corner
314:
    sub     w5, w5, w6
    add     w6, w4, #1
    madd    w3, w5, w6, w3
    add     w4, w4, #1
    b       31b
32: ldrb    w4, [x0, #15]
    ldrb    w5, [x1, #15]
    add     w4, w4, w5
    lsl     w22, w4, #4             // a = 16*(p15top+p15left)
    mov     w4, #5
    mul     w2, w2, w4
    add     w2, w2, #32
    asr     w23, w2, #6             // b = (5H+32)>>6
    mul     w3, w3, w4
    add     w3, w3, #32
    asr     w24, w3, #6             // c = (5V+32)>>6
4:  // escrever 16x16
    HGV     x0, h264_cur_y
    HGV     w1, h264_cur_mb_y
    lsl     w1, w1, #4
    HGV     w2, h264_stride_y
    mul     w1, w1, w2
    add     x0, x0, x1
    HGV     w1, h264_cur_mb_x
    add     x0, x0, x1, lsl #4      // destino (0,0) do MB
    mov     w1, #0                  // y
41: cmp     w1, #16
    b.ge    9f
    mov     w2, #0                  // x
42: cmp     w2, #16
    b.ge    43f
    cmp     w19, #0
    b.eq    44f
    cmp     w19, #1
    b.eq    45f
    cmp     w19, #3
    b.eq    46f
    mov     w3, w22                 // DC
    b       47f
44: HGP     x3, h264_neigh_top
    ldrb    w3, [x3, w2, uxtw]
    b       47f
45: HGP     x3, h264_neigh_left
    ldrb    w3, [x3, w1, uxtw]
    b       47f
46: sub     w3, w2, #7
    mul     w3, w3, w23
    sub     w4, w1, #7
    madd    w3, w4, w24, w3
    add     w3, w3, w22
    add     w3, w3, #16
    asr     w3, w3, #5
    cmp     w3, #0
    b.ge    461f
    mov     w3, #0
461: cmp    w3, #255
    b.le    47f
    mov     w3, #255
47: HGV     w4, h264_stride_y
    madd    w4, w1, w4, w2
    strb    w3, [x0, w4, uxtw]
    add     w2, w2, #1
    b       42b
43: add     w1, w1, #1
    b       41b
9:  ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #64
    ret

// h264_pred_chroma: w0=modo 0=DC 1=H 2=V 3=Plano (ambos planos)
h264_pred_chroma:
    stp     x29, x30, [sp, #-80]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0                 // modo
    mov     w20, #0                 // comp
1:  cmp     w20, #2
    b.ge    9f
    mov     w0, #-1
    HSV     h264_cur_blk_scan, w0
    HGV     w0, h264_cur_mb_x
    lsl     w0, w0, #3
    HGV     w1, h264_cur_mb_y
    lsl     w1, w1, #3
    add     w2, w20, #1             // plano 1/2
    mov     w3, #8
    bl      h264_gather_neigh
    mov     w21, w0                 // top_disp
    mov     w22, w1                 // left_disp
    mov     w23, w19                // modo efetivo
    cmp     w23, #2
    b.ne    11f
    cbnz    w21, 13f
    mov     w23, #0
    b       13f
11: cmp     w23, #1
    b.ne    12f
    cbnz    w22, 13f
    mov     w23, #0
    b       13f
12: cmp     w23, #3
    b.ne    13f
    cbz     w21, 121f
    cbnz    w22, 13f
121: mov    w23, #0
13: // somas para DC/plano: guardar em pilha
    // [sp,64]=somaT0 [sp,68]=somaT1 [sp,72]=somaL0 [sp,76]=somaL1
    HGP     x0, h264_neigh_top
    HGP     x1, h264_neigh_left
    mov     w2, #0
    mov     w3, #0
    mov     w4, #0
    mov     w5, #0
    mov     w6, #0
14: cmp     w6, #4
    b.ge    15f
    ldrb    w7, [x0, w6, uxtw]
    add     w2, w2, w7
    add     w7, w6, #4
    ldrb    w7, [x0, w7, uxtw]
    add     w3, w3, w7
    ldrb    w7, [x1, w6, uxtw]
    add     w4, w4, w7
    add     w7, w6, #4
    ldrb    w7, [x1, w7, uxtw]
    add     w5, w5, w7
    add     w6, w6, #1
    b       14b
15: str     w2, [sp, #64]
    str     w3, [sp, #68]
    str     w4, [sp, #72]
    str     w5, [sp, #76]
    // destino
    cbz     w20, 16f
    HGV     x24, h264_cur_v
    b       17f
16: HGV     x24, h264_cur_u
17: HGV     w0, h264_cur_mb_y
    lsl     w0, w0, #3
    HGV     w1, h264_stride_c
    mul     w0, w0, w1
    add     x24, x24, x0
    HGV     w0, h264_cur_mb_x
    add     x24, x24, x0, lsl #3
    // plano a/b/c se modo 3: w21..w23 reutilizados apos
    // guardar disponibilidade em pilha nao e preciso:
    // DC precisa dela; calcular DCs antes de reutilizar.
    // dc[4] em h264_tmp_dc8[4] (words)
    HGP     x0, h264_tmp_dc8
    // quadrante (0,0)
    ldr     w2, [sp, #64]
    ldr     w4, [sp, #72]
    cbz     w21, 181f
    cbz     w22, 182f
    add     w2, w2, w4
    add     w2, w2, #4
    lsr     w2, w2, #3
    b       183f
181: cbz    w22, 184f
    add     w2, w4, #2
    lsr     w2, w2, #2
    b       183f
182: add    w2, w2, #2
    lsr     w2, w2, #2
    b       183f
184: mov    w2, #128
183: str    w2, [x0]
    // quadrante (1,0): cima se disp, senao esquerda(0..3)
    ldr     w3, [sp, #68]
    cbz     w21, 185f
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       186f
185: cbz    w22, 187f
    ldr     w3, [sp, #72]
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       186f
187: mov    w3, #128
186: str    w3, [x0, #4]
    // quadrante (0,1): esquerda(4..7) se disp, senao cima(0..3)
    ldr     w5, [sp, #76]
    cbz     w22, 188f
    add     w5, w5, #2
    lsr     w5, w5, #2
    b       189f
188: cbz    w21, 190f
    ldr     w5, [sp, #64]
    add     w5, w5, #2
    lsr     w5, w5, #2
    b       189f
190: mov    w5, #128
189: str    w5, [x0, #8]
    // quadrante (1,1)
    ldr     w3, [sp, #68]
    ldr     w5, [sp, #76]
    cbz     w21, 191f
    cbz     w22, 192f
    add     w3, w3, w5
    add     w3, w3, #4
    lsr     w3, w3, #3
    b       193f
191: cbz    w22, 194f
    add     w3, w5, #2
    lsr     w3, w3, #2
    b       193f
192: add    w3, w3, #2
    lsr     w3, w3, #2
    b       193f
194: mov    w3, #128
193: str    w3, [x0, #12]
    // coeficientes do plano
    cmp     w23, #3
    b.ne    20f
    HGP     x0, h264_neigh_top
    HGP     x1, h264_neigh_left
    mov     w2, #0                  // H
    mov     w3, #0                  // V
    mov     w4, #0
195: cmp    w4, #4
    b.ge    196f
    add     w5, w4, #4
    ldrb    w5, [x0, w5, uxtw]
    mov     w6, #2
    sub     w6, w6, w4
    cmp     w6, #0
    b.lt    1951f
    ldrb    w6, [x0, w6, uxtw]
    b       1952f
1951: HGV   w6, h264_neigh_corner
1952: sub   w5, w5, w6
    add     w6, w4, #1
    madd    w2, w5, w6, w2
    add     w5, w4, #4
    ldrb    w5, [x1, w5, uxtw]
    mov     w6, #2
    sub     w6, w6, w4
    cmp     w6, #0
    b.lt    1953f
    ldrb    w6, [x1, w6, uxtw]
    b       1954f
1953: HGV   w6, h264_neigh_corner
1954:
    sub     w5, w5, w6
    add     w6, w4, #1
    madd    w3, w5, w6, w3
    add     w4, w4, #1
    b       195b
196: ldrb   w4, [x0, #7]
    ldrb    w5, [x1, #7]
    add     w4, w4, w5
    lsl     w21, w4, #4             // a
    mov     w4, #17
    mul     w2, w2, w4
    add     w2, w2, #16
    asr     w22, w2, #5             // b=(17H+16)>>5
    mul     w3, w3, w4
    add     w3, w3, #16
    asr     w23, w3, #5             // c -- ATENCAO modo perdido
    mov     w23, w23                // (modo 3 implicito abaixo)
    // escrever com modo=3 forcado: usar flag em pilha
    mov     w0, #3
    str     w0, [sp, #64]
    b       201f
20: str     w23, [sp, #64]          // modo efetivo
201: // escrever 8x8
    mov     w1, #0                  // y
21: cmp     w1, #8
    b.ge    29f
    mov     w2, #0                  // x
22: cmp     w2, #8
    b.ge    28f
    ldr     w3, [sp, #64]
    cmp     w3, #2
    b.eq    24f
    cmp     w3, #1
    b.eq    25f
    cmp     w3, #3
    b.eq    26f
    // DC por quadrante
    lsr     w3, w2, #2
    lsr     w4, w1, #2
    add     w3, w3, w4, lsl #1
    HGP     x4, h264_tmp_dc8
    ldr     w3, [x4, w3, uxtw #2]
    b       27f
24: HGP     x3, h264_neigh_top
    ldrb    w3, [x3, w2, uxtw]
    b       27f
25: HGP     x3, h264_neigh_left
    ldrb    w3, [x3, w1, uxtw]
    b       27f
26: sub     w3, w2, #3
    mul     w3, w3, w22
    sub     w4, w1, #3
    madd    w3, w4, w23, w3
    add     w3, w3, w21
    add     w3, w3, #16
    asr     w3, w3, #5
    cmp     w3, #0
    b.ge    261f
    mov     w3, #0
261: cmp    w3, #255
    b.le    27f
    mov     w3, #255
27: HGV     w4, h264_stride_c
    madd    w4, w1, w4, w2
    strb    w3, [x24, w4, uxtw]
    add     w2, w2, #1
    b       22b
28: add     w1, w1, #1
    b       21b
29: add     w20, w20, #1
    b       1b
9:  ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #80
    ret

// h264_pred4: w0=bloco varrimento 0..15, w1=modo 0..8
// Escreve a predicao 4x4 no plano Y.
h264_pred4:
    stp     x29, x30, [sp, #-96]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0                 // bloco
    mov     w20, w1                 // modo
    HSV     h264_cur_blk_scan, w19
    and     w21, w19, #1
    lsr     w0, w19, #2
    and     w0, w0, #1
    orr     w21, w21, w0, lsl #1    // bx
    lsr     w22, w19, #1
    and     w22, w22, #1
    lsr     w0, w19, #3
    and     w0, w0, #1
    orr     w22, w22, w0, lsl #1    // by
    HGV     w0, h264_cur_mb_x
    lsl     w0, w0, #4
    add     w0, w0, w21, lsl #2     // X
    HGV     w1, h264_cur_mb_y
    lsl     w1, w1, #4
    add     w1, w1, w22, lsl #2     // Y
    mov     w2, #0
    mov     w3, #8                  // cima: 8 amostras
    // esquerda so precisa de 4; gather le 8 mas as 4
    // extra sao inofensivas (verificadas)
    bl      h264_gather_neigh
    mov     w23, w0                 // top_disp
    mov     w24, w1                 // left_disp
    str     w2, [sp, #64]           // corner_disp
    // disponibilidade do canto superior direito: amostra
    // top[4] -- verificar via fetch direto
    HGV     w0, h264_cur_mb_x
    lsl     w0, w0, #4
    add     w0, w0, w21, lsl #2
    add     w0, w0, #4
    HGV     w1, h264_cur_mb_y
    lsl     w1, w1, #4
    add     w1, w1, w22, lsl #2
    sub     w1, w1, #1
    mov     w2, #0
    bl      h264_fetch_sample
    str     w1, [sp, #68]           // tr_disp
    // ---- substituicao de amostras (norma 8.3.1.2.1) ----
    HGP     x0, h264_neigh_top
    HGP     x1, h264_neigh_left
    cbz     w23, 1f
    cbnz    w24, 3f
    // cima sim, esquerda nao: left = top[0], canto=top[0]
    ldrb    w2, [x0]
    mov     w3, #0
11: cmp     w3, #4
    b.ge    12f
    strb    w2, [x1, w3, uxtw]
    add     w3, w3, #1
    b       11b
12: ldr     w3, [sp, #64]
    cbnz    w3, 4f
    HSV     h264_neigh_corner, w2
    b       4f
1:  cbz     w24, 2f
    // esquerda sim, cima nao: top = left[0], canto=left[0]
    ldrb    w2, [x1]
    mov     w3, #0
13: cmp     w3, #8
    b.ge    14f
    strb    w2, [x0, w3, uxtw]
    add     w3, w3, #1
    b       13b
14: ldr     w3, [sp, #64]
    cbnz    w3, 4f
    HSV     h264_neigh_corner, w2
    b       4f
2:  // nenhum: tudo 128
    mov     w2, #128
    mov     w3, #0
15: cmp     w3, #8
    b.ge    16f
    strb    w2, [x0, w3, uxtw]
    cmp     w3, #4
    b.ge    151f
    strb    w2, [x1, w3, uxtw]
151: add    w3, w3, #1
    b       15b
16: HSV     h264_neigh_corner, w2
    b       4f
3:  // ambos: canto em falta -> top[0]
    ldr     w3, [sp, #64]
    cbnz    w3, 4f
    ldrb    w2, [x0]
    HSV     h264_neigh_corner, w2
4:  // canto superior direito em falta: top[4..7]=top[3]
    ldr     w3, [sp, #68]
    cbnz    w3, 5f
    HGP     x0, h264_neigh_top
    ldrb    w2, [x0, #3]
    mov     w3, #4
41: cmp     w3, #8
    b.ge    5f
    strb    w2, [x0, w3, uxtw]
    add     w3, w3, #1
    b       41b
5:  // arrays estendidos: ext_top[i+1]=top[i], ext_top[0]=canto
    HGP     x0, h264_ext_top
    HGV     w2, h264_neigh_corner
    strb    w2, [x0]
    HGP     x1, h264_neigh_top
    mov     w3, #0
51: cmp     w3, #8
    b.ge    52f
    ldrb    w2, [x1, w3, uxtw]
    add     w4, w3, #1
    strb    w2, [x0, w4, uxtw]
    add     w3, w3, #1
    b       51b
52: HGP     x0, h264_ext_left
    HGV     w2, h264_neigh_corner
    strb    w2, [x0]
    HGP     x1, h264_neigh_left
    mov     w3, #0
53: cmp     w3, #4
    b.ge    54f
    ldrb    w2, [x1, w3, uxtw]
    add     w4, w3, #1
    strb    w2, [x0, w4, uxtw]
    add     w3, w3, #1
    b       53b
54: // valor DC em [sp,72]
    mov     w2, #128
    cbz     w23, 55f
    cbz     w24, 56f
    HGP     x0, h264_neigh_top
    HGP     x1, h264_neigh_left
    mov     w2, #4
    mov     w3, #0
541: cmp    w3, #4
    b.ge    542f
    ldrb    w4, [x0, w3, uxtw]
    add     w2, w2, w4
    ldrb    w4, [x1, w3, uxtw]
    add     w2, w2, w4
    add     w3, w3, #1
    b       541b
542: lsr    w2, w2, #3
    b       58f
55: cbz     w24, 58f
    HGP     x1, h264_neigh_left
    mov     w2, #2
    mov     w3, #0
551: cmp    w3, #4
    b.ge    552f
    ldrb    w4, [x1, w3, uxtw]
    add     w2, w2, w4
    add     w3, w3, #1
    b       551b
552: lsr    w2, w2, #2
    b       58f
56: HGP     x0, h264_neigh_top
    mov     w2, #2
    mov     w3, #0
561: cmp    w3, #4
    b.ge    562f
    ldrb    w4, [x0, w3, uxtw]
    add     w2, w2, w4
    add     w3, w3, #1
    b       561b
562: lsr    w2, w2, #2
58: str     w2, [sp, #72]
    // destino
    HGV     x24, h264_cur_y
    HGV     w0, h264_cur_mb_y
    lsl     w0, w0, #4
    add     w0, w0, w22, lsl #2
    HGV     w1, h264_stride_y
    mul     w0, w0, w1
    add     x24, x24, x0
    HGV     w0, h264_cur_mb_x
    lsl     w0, w0, #4
    add     w0, w0, w21, lsl #2
    add     x24, x24, x0
    // loops y/x: y em [sp,76], x em w21? reutilizar:
    // w21=x, w22=y (bx/by ja nao precisos)
    mov     w22, #0                 // y
6:  cmp     w22, #4
    b.ge    9f
    mov     w21, #0                 // x
7:  cmp     w21, #4
    b.ge    8f
    // pred em w3 conforme o modo w20
    cmp     w20, #0
    b.eq    .Lp4_v
    cmp     w20, #1
    b.eq    .Lp4_h
    cmp     w20, #2
    b.eq    .Lp4_dc
    cmp     w20, #3
    b.eq    .Lp4_ddl
    cmp     w20, #4
    b.eq    .Lp4_ddr
    cmp     w20, #5
    b.eq    .Lp4_vr
    cmp     w20, #6
    b.eq    .Lp4_hd
    cmp     w20, #7
    b.eq    .Lp4_vl
    b       .Lp4_hu
.Lp4_v:
    HGP     x0, h264_neigh_top
    ldrb    w3, [x0, w21, uxtw]
    b       .Lp4_store
.Lp4_h:
    HGP     x0, h264_neigh_left
    ldrb    w3, [x0, w22, uxtw]
    b       .Lp4_store
.Lp4_dc:
    ldr     w3, [sp, #72]
    b       .Lp4_store
.Lp4_ddl:
    add     w0, w21, w22            // x+y
    cmp     w0, #6
    b.eq    71f
    HGP     x1, h264_neigh_top
    ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
71: HGP     x1, h264_neigh_top
    ldrb    w3, [x1, #6]
    ldrb    w4, [x1, #7]
    add     w4, w4, w4, lsl #1      // 3*top[7]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
.Lp4_ddr:
    cmp     w21, w22
    b.gt    72f
    b.lt    73f
    // x==y: (left[0]+2*canto+top[0]+2)>>2
    HGP     x0, h264_neigh_left
    ldrb    w3, [x0]
    HGV     w4, h264_neigh_corner
    add     w3, w3, w4, lsl #1
    HGP     x0, h264_neigh_top
    ldrb    w4, [x0]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
72: // x>y: centro top[x-y-1]
    sub     w0, w21, w22
    sub     w0, w0, #1              // indice centro -1..2
    HGP     x1, h264_ext_top        // ext[i+1]
    ldrb    w3, [x1, w0, uxtw]      // ext[centro] = top[centro-1]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
73: sub     w0, w22, w21
    sub     w0, w0, #1
    HGP     x1, h264_ext_left
    ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
.Lp4_vr:
    lsl     w0, w21, #1
    sub     w0, w0, w22             // zVR=2x-y
    cmp     w0, #-1
    b.eq    74f
    cmp     w0, #0
    b.lt    75f
    tst     w0, #1
    b.ne    76f
    // z par >=0: (top[x-(y>>1)-1]+top[x-(y>>1)]+1)>>1
    lsr     w0, w22, #1
    sub     w0, w21, w0
    sub     w0, w0, #1              // indice -1..2
    add     w0, w0, #1              // ext[idx+1]
    HGP     x1, h264_ext_top
    ldrb    w3, [x1, w0, uxtw]      // ext[idx] (idx+1-1)
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #1
    lsr     w3, w3, #1
    b       .Lp4_store
76: // z impar >0: (top[i-2]+2top[i-1]+top[i]+2)>>2,
    // i=x-(y>>1)
    lsr     w0, w22, #1
    sub     w0, w21, w0
    sub     w0, w0, #2              // indice inicial -1..
    add     w0, w0, #1
    HGP     x1, h264_ext_top
    ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
74: HGP     x0, h264_neigh_left
    ldrb    w3, [x0]
    HGV     w4, h264_neigh_corner
    add     w3, w3, w4, lsl #1
    HGP     x0, h264_neigh_top
    ldrb    w4, [x0]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
75: // z=-2: (left[1]+2left[0]+canto+2)>>2
    // z=-3: (left[2]+2left[1]+left[0]+2)>>2
    // ext_left[0]=canto, ext_left[i+1]=left[i]
    HGP     x1, h264_ext_left
    mov     w0, w22
    ldrb    w3, [x1, w0, uxtw]
    sub     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    sub     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
.Lp4_hd:
    lsl     w0, w22, #1
    sub     w0, w0, w21             // zHD=2y-x
    cmp     w0, #-1
    b.eq    74b
    cmp     w0, #0
    b.lt    77f
    tst     w0, #1
    b.ne    78f
    lsr     w0, w21, #1
    sub     w0, w22, w0
    sub     w0, w0, #1
    add     w0, w0, #1
    HGP     x1, h264_ext_left
    ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #1
    lsr     w3, w3, #1
    b       .Lp4_store
78: lsr     w0, w21, #1
    sub     w0, w22, w0
    sub     w0, w0, #2
    add     w0, w0, #1
    HGP     x1, h264_ext_left
    ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
77: // z=-2: (top[1]+2top[0]+canto+2)>>2
    // z=-3: (top[2]+2top[1]+top[0]+2)>>2
    HGP     x1, h264_ext_top
    mov     w0, w21
    ldrb    w3, [x1, w0, uxtw]
    sub     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    sub     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
.Lp4_vl:
    lsr     w0, w22, #1
    add     w0, w21, w0             // indice base top
    HGP     x1, h264_neigh_top
    tst     w22, #1
    b.ne    79f
    ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #1
    lsr     w3, w3, #1
    b       .Lp4_store
79: ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
.Lp4_hu:
    lsl     w0, w22, #1
    add     w0, w0, w21             // zHU=2y+x
    cmp     w0, #5
    b.eq    80f
    b.gt    81f
    lsr     w0, w21, #1
    add     w0, w22, w0             // indice base left
    HGP     x1, h264_neigh_left
    tst     w21, #1
    b.ne    82f
    // x par (z par): (left[i]+left[i+1]+1)>>1
    ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #1
    lsr     w3, w3, #1
    b       .Lp4_store
82: ldrb    w3, [x1, w0, uxtw]
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4, lsl #1
    add     w0, w0, #1
    ldrb    w4, [x1, w0, uxtw]
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
80: HGP     x1, h264_neigh_left
    ldrb    w3, [x1, #2]
    ldrb    w4, [x1, #3]
    add     w4, w4, w4, lsl #1
    add     w3, w3, w4
    add     w3, w3, #2
    lsr     w3, w3, #2
    b       .Lp4_store
81: HGP     x1, h264_neigh_left
    ldrb    w3, [x1, #3]
.Lp4_store:
    HGV     w4, h264_stride_y
    madd    w4, w22, w4, w21
    strb    w3, [x24, w4, uxtw]
    add     w21, w21, #1
    b       7b
8:  add     w22, w22, #1
    b       6b
9:  ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #96
    ret

// h264_intra4_most_probable: w0=bloco varrimento -> w0=modo
// min(modo esquerda, modo cima); vizinho indisponivel ou
// nao-I4 conta como DC (2).
h264_intra4_most_probable:
    stp     x29, x30, [sp, #-80]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    and     w19, w0, #1
    lsr     w1, w0, #2
    and     w1, w1, #1
    orr     w19, w19, w1, lsl #1    // bx
    lsr     w20, w0, #1
    and     w20, w20, #1
    lsr     w1, w0, #3
    and     w1, w1, #1
    orr     w20, w20, w1, lsl #1    // by
    mov     w21, #2                 // modo A (esquerda)
    mov     w23, #0                 // availA
    mov     w24, #0                 // availB
    cbnz    w19, 1f
    HGV     w0, h264_cur_mb_x
    cbz     w0, 2f
    HGV     w0, h264_cur_mb
    sub     w0, w0, #1
    mov     w22, w0                 // mb vizinho
    bl      h264_mb_avail
    cbz     w0, 2f
    mov     w23, #1
    HGP     x0, h264_mb_intra_kind
    ldrb    w0, [x0, w22, uxtw]
    cbnz    w0, 2f                  // so I4 tem modos 4x4
    mov     w0, #3
    mov     w1, w20
    bl      h264_blk_scan
    add     w0, w0, w22, lsl #4
    HGP     x1, h264_intra4_modes
    ldrb    w21, [x1, w0, uxtw]
    b       2f
1:  mov     w23, #1
    sub     w0, w19, #1
    mov     w1, w20
    bl      h264_blk_scan
    HGV     w1, h264_cur_mb
    add     w0, w0, w1, lsl #4
    HGP     x1, h264_intra4_modes
    ldrb    w21, [x1, w0, uxtw]
2:  mov     w22, #2                 // modo B (cima)
    cbnz    w20, 3f
    HGV     w0, h264_cur_mb_y
    cbz     w0, 4f
    HGV     w0, h264_cur_mb
    HGV     w1, h264_mb_w
    sub     w0, w0, w1
    str     w0, [sp, #64]
    bl      h264_mb_avail
    cbz     w0, 4f
    mov     w24, #1
    ldr     w3, [sp, #64]           // MB de cima (nao tocar availA)
    HGP     x0, h264_mb_intra_kind
    ldrb    w0, [x0, w3, uxtw]
    cbnz    w0, 4f
    mov     w0, w19
    mov     w1, #3
    bl      h264_blk_scan
    ldr     w3, [sp, #64]
    add     w0, w0, w3, lsl #4
    HGP     x1, h264_intra4_modes
    ldrb    w22, [x1, w0, uxtw]
    b       4f
3:  mov     w24, #1
    mov     w0, w19
    sub     w1, w20, #1
    bl      h264_blk_scan
    HGV     w1, h264_cur_mb
    add     w0, w0, w1, lsl #4
    HGP     x1, h264_intra4_modes
    ldrb    w22, [x1, w0, uxtw]
4:  cbz     w23, 6f
    cbz     w24, 6f
    cmp     w21, w22
    b.le    5f
    mov     w21, w22
5:  mov     w0, w21
    b       7f
6:  mov     w0, #2
7:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #80
    ret

// h264_decode_intra_mb: w0=mb_type 0=I4, 1..24=I16, 25=PCM
// MB atual em h264_cur_mb/x/y, h264_qp_prev posto.
// -> w0=0 ou negativo
h264_decode_intra_mb:
    stp     x29, x30, [sp, #-80]!
    mov     x29, sp
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     w19, w0                 // mb_type
    mov     w0, #0
    HSV     h264_cur_mb_flags, w0
    HSV     h264_mb_is_inter, w0    // listas intra
    cmp     w19, #25
    b.eq    .Lmb_pcm
    cmp     w19, #0
    b.eq    .Lmb_i4
    cmp     w19, #24
    b.hi    .Lmb_valor
    // ---- I_16x16 ----
    mov     w0, #1
    HSV     h264_mb_type_cur, w0
    sub     w0, w19, #1
    and     w21, w0, #3             // modo predicao
    HSV     h264_intra16_mode_cur, w21
    lsr     w1, w0, #2
    mov     w2, #3
    udiv    w3, w1, w2
    msub    w1, w3, w2, w1          // cbp_chroma 0/1/2
    lsl     w22, w1, #4             // cbp
    cbz     w3, 1f
    orr     w22, w22, #15
1:  bl      h264_bs_ue              // intra_chroma_pred_mode
    cmp     w0, #3
    b.hi    .Lmb_valor
    HSV     h264_chroma_mode_cur, w0
    mov     w20, #1                 // intra16
    b       .Lmb_qp
.Lmb_i4:
    mov     w0, #0
    HSV     h264_mb_type_cur, w0
    mov     w20, #0
    mov     w21, #0                 // bloco
2:  cmp     w21, #16
    b.ge    3f
    mov     w0, w21
    bl      h264_intra4_most_probable
    mov     w22, w0                 // mais provavel
    bl      h264_bs_bit              // prev_intra4x4_pred_mode
    cbnz    w0, 21f
    mov     w0, #3
    bl      h264_bs_u               // rem_intra4x4_pred_mode
    cmp     w0, w22
    b.ge    20f
    mov     w22, w0
    b       21f
20: add     w22, w0, #1
21: HGV     w0, h264_cur_mb
    add     w0, w21, w0, lsl #4
    HGP     x1, h264_intra4_modes
    strb    w22, [x1, w0, uxtw]
    add     w21, w21, #1
    b       2b
3:  bl      h264_bs_ue              // intra_chroma_pred_mode
    cmp     w0, #3
    b.hi    .Lmb_valor
    HSV     h264_chroma_mode_cur, w0
    bl      h264_bs_ue              // coded_block_pattern me(v)
    cmp     w0, #47
    b.hi    .Lmb_valor
    HGP     x1, h264_cbp_intra
    ldrb    w22, [x1, w0, uxtw]     // cbp
.Lmb_qp:
    // mb_qp_delta se cbp_luma>0 ou cbp_chroma>0 ou I16
    and     w0, w22, #15
    cbnz    w0, 4f
    and     w0, w22, #48
    cbnz    w0, 4f
    cbz     w20, 5f
4:  bl      h264_bs_se              // mb_qp_delta
    cmp     w0, #-26
    b.lt    .Lmb_valor
    cmp     w0, #25
    b.gt    .Lmb_valor
    HGV     w1, h264_qp_prev
    add     w0, w0, w1
    add     w0, w0, #52
    cmp     w0, #52
    b.lt    41f
    sub     w0, w0, #52
41: cmp     w0, #52
    b.lt    42f
    sub     w0, w0, #52
42: b       6f
5:  HGV     w0, h264_qp_prev
6:  bl      h264_set_mb_qp
    mov     w0, w22
    mov     w1, w20
    bl      h264_parse_residual
    cmp     w0, #0
    b.lt    .Lmb_erro
    // reconstrucao
    cbz     w20, 7f
    HGV     w0, h264_intra16_mode_cur
    bl      h264_pred16
    mov     w0, #1
    bl      h264_add_residual_luma
    b       8f
7:  // I4: predicao+residuo bloco a bloco (vizinhos ja
    // reconstruidos dentro do MB)
    HGV     w0, h264_mb_cbp_cur
    and     w0, w0, #15
    // DC luma nao existe; add por bloco com intra16=0
    mov     w21, #0
71: cmp     w21, #16
    b.ge    8f
    HGV     w0, h264_cur_mb
    add     w0, w21, w0, lsl #4
    HGP     x1, h264_intra4_modes
    ldrb    w1, [x1, w0, uxtw]
    mov     w0, w21
    bl      h264_pred4
    mov     w0, w21
    mov     w1, #0
    bl      h264_add_residual_luma_block
    add     w21, w21, #1
    b       71b
8:  HGV     w0, h264_chroma_mode_cur
    bl      h264_pred_chroma
    bl      h264_add_residual_chroma
    // registo do MB
    HGP     x0, h264_mb_intra_kind
    HGV     w1, h264_cur_mb
    strb    w20, [x0, w1, uxtw]     // 0=I4 1=I16
    HGP     x0, h264_mb_chroma_mode
    HGV     w2, h264_chroma_mode_cur
    strb    w2, [x0, w1, uxtw]
    mov     w0, #0                  // tipo deblock: intra
    bl      h264_finish_mb_info
    HGV     w0, h264_mb_qp_cur
    HSV     h264_qp_prev, w0
    HGV     w0, h264_bs_err
    cbnz    w0, .Lmb_erro
    mov     w0, #0
    b       .Lmb_ret
.Lmb_pcm:
    mov     w0, #2
    HSV     h264_mb_type_cur, w0
    mov     w0, #2                  // flag I_PCM
    HSV     h264_cur_mb_flags, w0
    bl      h264_bs_align
    HGV     w0, h264_qp_prev
    bl      h264_set_mb_qp
    // 256 amostras Y, 64 U, 64 V, linha a linha
    HGV     x19, h264_cur_y
    HGV     w0, h264_cur_mb_y
    lsl     w0, w0, #4
    HGV     w1, h264_stride_y
    mul     w0, w0, w1
    add     x19, x19, x0
    HGV     w0, h264_cur_mb_x
    add     x19, x19, x0, lsl #4
    mov     w20, #0                 // y
91: cmp     w20, #16
    b.ge    92f
    mov     w21, #0
911: cmp    w21, #16
    b.ge    912f
    mov     w0, #8
    bl      h264_bs_u
    HGV     w1, h264_stride_y
    madd    w1, w20, w1, w21
    strb    w0, [x19, w1, uxtw]
    add     w21, w21, #1
    b       911b
912: add    w20, w20, #1
    b       91b
92: mov     w22, #0                 // comp
93: cmp     w22, #2
    b.ge    96f
    cbz     w22, 94f
    HGV     x19, h264_cur_v
    b       95f
94: HGV     x19, h264_cur_u
95: HGV     w0, h264_cur_mb_y
    lsl     w0, w0, #3
    HGV     w1, h264_stride_c
    mul     w0, w0, w1
    add     x19, x19, x0
    HGV     w0, h264_cur_mb_x
    add     x19, x19, x0, lsl #3
    mov     w20, #0
951: cmp    w20, #8
    b.ge    953f
    mov     w21, #0
952: cmp    w21, #8
    b.ge    954f
    mov     w0, #8
    bl      h264_bs_u
    HGV     w1, h264_stride_c
    madd    w1, w20, w1, w21
    strb    w0, [x19, w1, uxtw]
    add     w21, w21, #1
    b       952b
954: add    w20, w20, #1
    b       951b
953: add    w22, w22, #1
    b       93b
96: // nnz: blocos PCM contam como cheios para o nC vizinho
    HGV     w0, h264_cur_mb
    mov     w1, #24
    mul     w0, w0, w1
    HGP     x1, h264_nnz
    add     x1, x1, x0
    mov     w2, #0
97: cmp     w2, #24
    b.ge    98f
    mov     w3, #16
    cmp     w2, #16
    b.lt    971f
    mov     w3, #15
971: strb   w3, [x1, w2, uxtw]
    add     w2, w2, #1
    b       97b
98: mov     w0, #0xFFFF
    HSV     h264_cur_luma_coeff_mask, w0
    mov     w0, #0xFF
    HSV     h264_cur_chroma_coeff_mask, w0
    mov     w0, #47
    HSV     h264_mb_cbp_cur, w0
    HGP     x0, h264_mb_intra_kind
    HGV     w1, h264_cur_mb
    mov     w2, #2
    strb    w2, [x0, w1, uxtw]
    HGP     x0, h264_intra4_modes
    add     x0, x0, x1, lsl #4
    mov     w2, #0
981: cmp    w2, #16
    b.ge    99f
    mov     w3, #2
    strb    w3, [x0, w2, uxtw]
    add     w2, w2, #1
    b       981b
99: mov     w0, #0
    bl      h264_finish_mb_info
    HGV     w0, h264_bs_err
    cbnz    w0, .Lmb_erro
    mov     w0, #0
    b       .Lmb_ret
.Lmb_valor:
    mov     w0, #-10
    b       .Lmb_ret
.Lmb_erro:
    mov     w0, #-1
.Lmb_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x21, x22, [sp, #32]
    ldp     x23, x24, [sp, #48]
    ldp     x29, x30, [sp], #80
    ret

// Indices tbl p/ desvarrer zigzag 4x4 i32 (fase 6):
// raster[r] = varrimento[inv[r]], inv da tabela
// h264_zigzag4; 4 bytes por coeficiente.
.section .rodata,"a",@progbits
.align 4
h264_zigzag_tbl:
    .byte 0,1,2,3,4,5,6,7,20,21,22,23,24,25,26,27
    .byte 8,9,10,11,16,17,18,19,28,29,30,31,48,49,50,51
    .byte 12,13,14,15,32,33,34,35,44,45,46,47,52,53,54,55
    .byte 36,37,38,39,40,41,42,43,56,57,58,59,60,61,62,63

// Tabelas da norma geradas (frente C): arvores CAVLC, CBP,
// QP chroma, norm_adjust, zigzag, deblocking.
.include "h264_tables.inc"

// ------------------------------------------------------------
// Estado
// ------------------------------------------------------------
.section .bss,"aw",@nobits
.align 4
.globl h264_width
.globl h264_height
.globl h264_mb_w
.globl h264_mb_h
.globl h264_stride_y
.globl h264_stride_c
.globl h264_cur_y
.globl h264_cur_u
.globl h264_cur_v
.globl h264_cur_slot
.globl h264_ref_count
.globl h264_ref_slots
.globl h264_slot_frame_num
.globl h264_slot_poc
.globl h264_frames_base
.globl h264_mb_decoded
.globl h264_nnz
.globl h264_intra4_modes
.globl h264_mb_intra_kind
.globl h264_mb_chroma_mode
.globl h264_cur_mb
.globl h264_cur_mb_x
.globl h264_cur_mb_y
.globl h264_qp_prev
.globl h264_mb_qp_cur
.globl h264_qp_cb_cur
.globl h264_qp_cr_cur
.globl h264_mb_cbp_cur
.globl h264_mb_type_cur
.globl h264_slice_type
.globl h264_first_mb
.globl h264_frame_num
.globl h264_max_frame_num
.globl h264_idr_flag
.globl h264_idr_pic_id
.globl h264_nal_ref_idc
.globl h264_poc_cur
.globl h264_num_ref_l0_active
.globl h264_num_ref_l1_active
.globl h264_disable_deblock
.globl h264_alpha_off
.globl h264_beta_off
.globl h264_constrained_intra
.globl h264_chroma_off_cb
.globl h264_chroma_off_cr
.globl h264_slice_qp
.globl h264_cur_sps_id
.globl h264_cur_pps_id
.globl h264_cur_slice_id
.globl h264_total_mbs
.globl h264_mbs_decoded
.globl h264_max_ref
.globl h264_frames_decoded
.globl h264_last_error
.globl h264_deblock_applied
.globl h264_mmco_count
.globl h264_mmco_ops
.globl h264_refmod_count
.globl h264_refmod_ops
.globl h264_cur_luma_coeff_mask
.globl h264_cur_chroma_coeff_mask
.globl h264_cur_mb_flags
.globl h264_bs_ptr
.globl h264_bs_len
.globl h264_bs_pos
.globl h264_bs_err
.globl h264_bs_trailing
.globl h264_coeff_luma
.globl h264_coeff_u
.globl h264_coeff_v
.globl h264_dc_luma
.globl h264_dc_u
.globl h264_dc_v
.globl h264_weighted_pred
.globl h264_wpred_denom_luma
.globl h264_wpred_denom_chroma
.globl h264_wpred_luma_w
.globl h264_wpred_luma_o
.globl h264_wpred_chroma_w
.globl h264_wpred_chroma_o
.globl h264_mb_is_inter

// Zona zerada pelo h264_reset (ordem nao importa)
h264_state_zero:
h264_width:            .space 4
h264_height:           .space 4
h264_mb_w:             .space 4
h264_mb_h:             .space 4
h264_stride_y:         .space 4
h264_stride_c:         .space 4
h264_total_mbs:        .space 4
h264_mbs_decoded:      .space 4
h264_max_ref:          .space 4
h264_frames_decoded:   .space 4
h264_last_error:       .space 4
h264_deblock_applied:  .space 4
h264_pic_in_progress:  .space 4
h264_pic_nal_ref:      .space 4
h264_slice_id_counter: .space 4
h264_cur_slice_id:     .space 4
h264_cur_sps_id:       .space 4
h264_cur_pps_id:       .space 4
h264_slice_type:       .space 4
h264_first_mb:         .space 4
h264_frame_num:        .space 4
h264_max_frame_num:    .space 4
h264_idr_flag:         .space 4
h264_idr_pic_id:       .space 4
h264_nal_ref_idc:      .space 4
h264_poc_cur:          .space 4
h264_num_ref_l0_active:.space 4
h264_num_ref_l1_active:.space 4
h264_disable_deblock:  .space 4
h264_alpha_off:        .space 4
h264_beta_off:         .space 4
h264_constrained_intra:.space 4
h264_chroma_off_cb:    .space 4
h264_chroma_off_cr:    .space 4
h264_slice_qp:         .space 4
h264_qp_prev:          .space 4
h264_cur_mb:           .space 4
h264_cur_mb_x:         .space 4
h264_cur_mb_y:         .space 4
h264_cur_blk_scan:     .space 4
h264_mb_type_cur:      .space 4
h264_mb_qp_cur:        .space 4
h264_qp_cb_cur:        .space 4
h264_qp_cr_cur:        .space 4
h264_mb_cbp_cur:       .space 4
h264_intra16_mode_cur: .space 4
h264_chroma_mode_cur:  .space 4
h264_dc_nnz_cur:       .space 4
h264_cur_luma_coeff_mask:   .space 4
h264_cur_chroma_coeff_mask: .space 4
h264_cur_mb_flags:     .space 4
h264_ref_count:        .space 4
h264_mmco_count:       .space 4
h264_refmod_count:     .space 4
h264_bs_pos:           .space 4
h264_bs_err:           .space 4
h264_bs_trailing:      .space 4
h264_neigh_corner:     .space 4
h264_weighted_pred:    .space 4
h264_wpred_denom_luma: .space 4
h264_wpred_denom_chroma:.space 4
h264_mb_is_inter:      .space 4
.align 3
h264_cur_y:            .space 8
h264_cur_u:            .space 8
h264_cur_v:            .space 8
h264_bs_ptr:           .space 8
h264_bs_len:           .space 8
h264_cur_slot:         .space 4
h264_ref_slots:        .space 16
h264_slot_frame_num:   .space 20
h264_slot_poc:         .space 20
h264_mmco_ops:         .space 16*12
h264_refmod_ops:       .space 32*8
.align 3
h264_state_zero_end:

// Buffers de trabalho (nao zerados no reset)
.align 4
h264_sps_tmp:          .space H264_SPS_SIZE
h264_pps_tmp:          .space H264_PPS_SIZE
// scaling_list: 6 listas 4x4 de 16 bytes por SPS/PPS
// (ordem de varrimento); cur em ordem raster. Arrays so
// sao lidos apos SPS/PPS validos, por isso o reset nao
// precisa de os zerar (valid flags sao zeradas).
h264_sps_scaling_tmp:  .space 96
h264_pps_scaling_tmp:  .space 96
h264_scaling8_tmp:     .space 64
h264_cur_scaling:      .space 96
h264_wpred_luma_w:     .space 4*4
h264_wpred_luma_o:     .space 4*4
h264_wpred_chroma_w:   .space 4*2*4
h264_wpred_chroma_o:   .space 4*2*4
h264_tmp_levels:       .space 16*4
h264_tmp_runs:         .space 16*4
h264_tmp_d:            .space 16*4
h264_tmp_e:            .space 16*4
h264_tmp_block:        .space 16*4
h264_tmp_dc:           .space 16*4
h264_dc_y:             .space 16*4
h264_dc_c:             .space 4*4
h264_tmp_dc8:          .space 4*4
// Coeficientes: contiguos nesta ordem (parse_residual zera
// em bloco a partir de h264_coeff_luma / h264_dc_luma)
h264_coeff_luma:       .space 256*4
h264_coeff_u:          .space 64*4
h264_coeff_v:          .space 64*4
h264_dc_luma:          .space 16*4
h264_dc_u:             .space 4*4
h264_dc_v:             .space 4*4
h264_neigh_top:        .space 32
h264_neigh_left:       .space 32
h264_ext_top:          .space 16
h264_ext_left:         .space 16

.align 4
h264_sps_array:        .space 32*H264_SPS_SIZE
h264_pps_array:        .space 256*H264_PPS_SIZE
h264_sps_scaling_array:.space 32*96
h264_pps_scaling_array:.space 256*96
// h264_mb_info: definido em h264_deblock.S (frente B)
h264_mb_decoded:       .space H264_MAX_MBS
h264_mb_intra_kind:    .space H264_MAX_MBS
h264_mb_chroma_mode:   .space H264_MAX_MBS
h264_nnz:              .space H264_MAX_MBS*24
h264_intra4_modes:     .space H264_MAX_MBS*16

.align 4
h264_rbsp_buf:         .space H264_RBSP_CAP
.align 4
h264_frames_base:      .space 5*H264_FRAME_SLOT
