.section .text,"ax",@progbits
.globl media_draw_app, media_click, media_key, media_tick
.globl md_decode_image, md_wav_parse, md_flac_decode, md_mp3_parse
.globl md_aac_parse, md_midi_load, md_avi_load, md_avi_build
.globl md_video_show, md_mp4_parse, sh_load_csv, sh_save_csv
.globl md_mp4_parse_buf, md_mp4_open_stream, md_annexb_index
.globl md_yuv420_to_img, md_video_seek, md_h264_show
.globl md_vid_read_at, md_h264_available, md_video_open_loaded
.globl sh_cell_value, sl_load_prs, sl_save_prs, md_inflate
.globl md_vid_aud_clock_ms, md_vid_aud_seek_ms, md_vid_aud_pump
.globl md_video_seek_ex, md_vid_aud_start, md_vid_aud_stop
// ============================================================
// Media v0.6 - apps multimedia e office do PiOS-ASM (Pi 3)
// 100% assembly AArch64, sem bibliotecas. IDs fixos:
//   8  Player MIDI        9  Imagens        10 Musica
//   13 Video (+editor)    14 Audio (editor)
//   15 Folha de calculo   16 Apresentacoes
// (11/12 Email/Mensagens sao de outra frente.)
//
// INTERFACE (chamada pela frente do gestor de janelas):
//   media_draw_app  w0=app id. Desenha SO o conteudo dentro
//                   da janela (a moldura/titulo sao de apps.S).
//   media_click     w0=app w1=x w2=y relativos ao canto
//                   superior esquerdo da JANELA (titulo
//                   incluido, ~38 px). -> w0=1 se tratou.
//   media_key       w0=app w1=carater ASCII (aceita tambem
//                   256..259 setas, convencao de apps.S).
//                   -> w0=1 se consumiu a tecla.
//   media_tick      periodico. DEVE ser chamado com muita
//                   frequencia (cada iteracao do loop da GUI):
//                   bombeia a FIFO de audio (so tem ~167 us
//                   de amostras), avanca MIDI/video e trata
//                   do fim das reproducoes. Nao redesenha;
//                   devolve w0=1 quando vale a pena redesenhar
//                   a app de media focada (~4x/s a tocar).
//                   Se so for chamado 1x/s, o audio falha
//                   (FIFO vazia repete a ultima palavra).
//
// SIMBOLOS ESPERADOS DE FORA (integracao):
//   app_geom        w0=id -> w0=x w1=y w2=w w3=h (apps.S,
//                   com entradas para 8,9,10,13,14,15,16).
//                   Se a geometria vier implausivel (tabela
//                   ainda sem as entradas), uso win_x/win_y/
//                   win_w/win_h definidos AQUI com defaults
//                   110/46/740/580. Quem integrar pode apagar
//                   estas variaveis e ligar as suas, ou deixar
//                   como estao e so estender app_geoms.
//   fill_rect       w0=x w1=y w2=w w3=h w4=cor (gui.S)
//   fill_circle     w0=cx w1=cy w2=raio w3=cor (gui.S)
//   draw_text_t     w0=x w1=y x2=str w3=cor (gui.S, transp.)
//   draw_text_s     w0=x w1=y x2=str w3=cor w4=escala (gui.S)
//   draw_text_xy    w0=x w1=y x2=str w3=cor w4=fundo (gui.S)
//   fb_ptr/fb_pitch framebuffer (boot.S) - blit de imagem/video
//   fs_mount        -> w0=0 ok (fs.S)
//   fs_read_file    x0=nome x1=buf w2=max -> w0=bytes ou -1
//   fs_write_file   x0=nome x1=buf w2=tamanho -> w0=0 ok
//   fs_table/fs_slots  cache PiOSFS v4 (dirent 288B:
//                   nome[256], u64 tamanho @256, id @264,
//                   tipo @268, pai @272) p/ listar ficheiros
//   sound_*         motor de audio (sound.S): set/get_volume,
//                   voice_on/off, pcm_start/stop/active/pos/
//                   total/pause/paused/seek, audio_tick/stop
//   strcmp          x0,x1 -> w0=0 se iguais (boot.S)
// Nao uso draw_button/draw_dec_* de apps.S (podem mudar na
// outra frente); desenho botoes/numeros aqui.
//
// FORMATOS - estado real (provado com tools/test_media.py,
// que executa este assembly no Unicorn e compara com
// ffmpeg/PIL; ver relatorio da frente):
//   MIDI SMF 0/1: VLQ, running status, tempo, ate 4 vozes
//     (seno/quadrada/triangulo com envelope), piano clicavel.
//   Imagens: BMP 8/24/32bpp sem compressao; PPM/PGM P6/P5/P3/P2;
//     GIF87a/89a (LZW, 1o frame, interlace); PNG (inflate
//     stored/fixo/dinamico, filtros, tipos 0/2/3/4/6, 1/2/4/8/16bit,
//     sem interlace Adam7); JPEG baseline (Huffman, 4:4:4,
//     4:2:2, 4:2:0, 4:1:1, cinzento, restart markers;
//     progressivo NAO); SVG subconjunto (rect/circle/ellipse/
//     line/text, fill/stroke #rgb/#rrggbb/nomes basicos,
//     viewBox); PSD subconjunto (composto achatado, 8bit,
//     RGB/cinzento, raw ou RLE PackBits). Escala bilinear.
//   Musica: WAV PCM 8/16/24bit mono/estereo; FLAC (subset
//     completo p/ 8/16/24bit, mono/estereo c/ decorrelacao,
//     fixed/LPC/verbatim/constante, Rice c/ escape; decodifica
//     p/ PCM em memoria, max 8388608 frames estereo no buffer PCM);
//     MP3 completo (mp3.S): MPEG-1/2/2.5 Layer III, Huffman,
//     reservatorio, IMDCT, sintese polifasica, MS/intensidade,
//     VBR, ID3/Xing ignorados; descodifica p/ PCM16 (teto
//     8388608 frames estereo). AAC-LC completo (aac.S):
//     ADTS e M4A/MP4, mono/estereo/multicanal downmix;
//     HE-AAC/SBR fora com erro claro. H.264 e o proximo.
//   Video: MJPEG em AVI (parse RIFF, frames JPEG, play/pause,
//     timeline, cortar inicio/fim, extrair frame .jpg, guardar
//     corte e juntar dois clips no PiOSFS); MP4/MOV H.264 e
//     Annex B .h264/.264: contentor completo (tabelas de
//     amostras, avcC, seek por chave, leitura em fluxo do
//     PiOSFS amostra a amostra, relogio por stts, YUV420p->
//     ecra BT.601/709 bilinear) ligado a API h264_decode_au/
//     h264_frame_info das frentes A/B (simbolos fracos: sem
//     h264.S ligado mostra "H.264 em construcao", nunca
//     finge reproducao). Edicao (corte/juntar) so em AVI.
//     Fase 7 (v0.9): faixa de audio do mesmo MP4 (AAC-LC via
//     mp4a/esds descodificado amostra a amostra com aac.S, ou
//     MP3 via mp4a/.mp3 descodificado inteiro com mp3.S) com
//     relogio comum: o audio e o relogio mestre (posicao PCM),
//     frames de video atrasados sao descodificados sem mostrar
//     (nunca se perde audio), pausa/seek coerentes, volume e
//     mudo (botoes Vol-/Vol+ e tecla m). Sem faixa de audio ou
//     com codec nao suportado: video mudo, dito no painel e no
//     estado. PCM linear em md_pcm_buf (teto da casa: 8388608
//     frames estereo); faixa mais longa toca ate ao teto e o
//     video continua mudo, dito. Saida pelo jack PWM (sound.S);
//     som por ouvir em hardware real.
//   Editor de audio: WAV, forma de onda, cortar inicio/fim,
//     ganho, fade in/out, guardar WAV no PiOSFS.
//   Folha: grelha 8x12, formulas =A1+B2, - * / parenteses,
//     SUM(A1:B3), CSV abrir/guardar no PiOSFS.
//   Apresentacoes: slides titulo/linhas/imagem (img:nome),
//     navegar/editar, formato .prs simples no PiOSFS.
// Sem PiOSFS/sem ficheiros: cada app mostra mensagem e usa
// exemplos embutidos (.incbin de tools/examples/embed/, que
// tools/make_examples.py gera; tem de existir p/ compilar).
// Limites: ficheiro max 8 MB em memoria (video MP4/H.264 do
// PiOSFS vai em fluxo, sem esse teto; offsets u32 < 4 GB);
// imagem max 1024x768
// no Pi 3 (buffers 4K no Pi 4/Pi 5, por provar)
// descodificada; texto ASCII sem acentos (fonte do sistema).
// ============================================================

.equ MD_APP_MIDI, 8
.equ MD_APP_IMG, 9
.equ MD_APP_MUSIC, 10
.equ MD_APP_VIDEO, 13
.equ MD_APP_AUDIOED, 14
.equ MD_APP_SHEET, 15
.equ MD_APP_SLIDES, 16

.equ MD_FILE_CAP, 8388608        // 8 MB (v0.8; era 2 MB)
.equ MD_OUT_CAP, 8388608
.ifdef FB_MAX_W
.equ MD_IMG_MAXW, FB_MAX_W   // 1024 Pi3 / 3840 Pi4+Pi5
.equ MD_IMG_MAXH, FB_MAX_H
.else
.equ FB_MAX_W, 1024          // compilacao isolada (testes)
.equ FB_MAX_H, 768
.equ MD_IMG_MAXW, FB_MAX_W
.equ MD_IMG_MAXH, FB_MAX_H
.endif
.equ MD_TITLE_H, 38              // altura da barra de titulo

.equ MD_INK, 0x0017323B
.equ MD_MUTED, 0x005F747A
.equ MD_PAPER, 0x00FFFFFF
.equ MD_PANEL, 0x00EFE9DA
.equ MD_PANEL2, 0x00E9E2D2
.equ MD_EDGE, 0x00B4A888
.equ MD_AMBER, 0x00E88B3A
.equ MD_AMBER_L, 0x00FFC65C
.equ MD_TEAL, 0x000E4A5A
.equ MD_TEAL_L, 0x0017708A
.equ MD_DARK, 0x0010262F
.equ MD_GREEN, 0x001E7A4F
.equ MD_RED, 0x00D94F3D
.equ MD_GREY, 0x009FB0B4
.equ MD_SEL, 0x00FFE1B8

// GV reg, var: le palavra da variavel; SV var, reg: guarda.
// Usam x16 como scratch (nunca vivo entre instrucoes nossas).
.macro GV r, v
    adrp    x16, \v
    add     x16, x16, :lo12:\v
    ldr     \r, [x16]
.endm
.macro SV v, r
    adrp    x16, \v
    add     x16, x16, :lo12:\v
    str     \r, [x16]
.endm
.macro GP r, v
    adrp    \r, \v
    add     \r, \r, :lo12:\v
.endm

// ------------------------------------------------------------
// Utilidades basicas
// ------------------------------------------------------------
md_now_ms:                          // -> x0 = ms desde arranque
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    mul     x0, x0, x2
    udiv    x0, x0, x1
    ret

md_strlen:                          // x0=str -> w0
    mov     w1, #0
1:  ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

md_strcpy:                          // x0=dst x1=src
    mov     w2, #0
1:  ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    cbz     w3, 2f
    add     w2, w2, #1
    cmp     w2, #255
    b.lt    1b
    strb    wzr, [x0, x2]
2:  ret

md_memcpy:                          // x0=dst x1=src x2=len
    cbz     x2, 2f
    mov     x3, #0
1:  ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    cmp     x3, x2
    b.lt    1b
2:  ret

md_memset:                          // x0=dst w1=val x2=len
    cbz     x2, 2f
    mov     x3, #0
1:  strb    w1, [x0, x3]
    add     x3, x3, #1
    cmp     x3, x2
    b.lt    1b
2:  ret

md_lower:                           // w0 -> w0 minuscula
    cmp     w0, #'A'
    b.lt    1f
    cmp     w0, #'Z'
    b.gt    1f
    add     w0, w0, #32
1:  ret

// md_ext_is: x0=nome x1=extensao (".mid") -> w0=1 se termina assim
md_ext_is:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      md_strlen
    mov     w21, w0                 // len nome (md_strlen usa w2)
    mov     x0, x20
    bl      md_strlen
    mov     w3, w0                  // len ext
    mov     w2, w21
    cmp     w2, w3
    b.le    9f
    sub     w2, w2, w3
    add     x19, x19, x2            // sufixo do nome
    mov     w2, #0
1:  cmp     w2, w3
    b.ge    8f
    ldrb    w0, [x19, x2]
    bl      md_lower
    mov     w4, w0
    ldrb    w0, [x20, x2]
    bl      md_lower
    cmp     w0, w4
    b.ne    9f
    add     w2, w2, #1
    b       1b
8:  mov     w0, #1
    b       10f
9:  mov     w0, #0
10: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

md_set_status:                      // x0=str
    GP      x1, md_status_buf
    // strcpy(dst=buf, src=x0): trocar
    mov     x2, x0
    mov     x0, x1
    mov     x1, x2
    b       md_strcpy

// md_status_dec: x0=prefixo w1=valor x2=sufixo -> status
md_status_dec:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    GP      x0, md_status_buf
    mov     x1, x19
    bl      md_strcpy
    GP      x0, md_status_buf
    bl      md_strlen
    GP      x22, md_status_buf
    add     x22, x22, x0            // fim
    // numero (sem sinal, ate 10 digitos) via pilha
    sub     sp, sp, #32
    add     x1, sp, #31
    strb    wzr, [x1]
    mov     w2, w20
    cbnz    w2, 1f
    sub     x1, x1, #1
    mov     w3, #'0'
    strb    w3, [x1]
    b       3f
1:  cbz     w2, 3f
    mov     w3, #10
    udiv    w4, w2, w3
    msub    w3, w4, w3, w2
    add     w3, w3, #'0'
    sub     x1, x1, #1
    strb    w3, [x1]
    mov     w2, w4
    b       1b
3:  mov     x0, x22
    bl      md_strcpy               // x1 ja aponta p/ digitos
    add     sp, sp, #32
    GP      x0, md_status_buf
    bl      md_strlen
    GP      x22, md_status_buf
    add     x0, x22, x0
    mov     x1, x21
    bl      md_strcpy
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_clamp: w0=val w1=min w2=max -> w0
md_clamp:
    cmp     w0, w1
    b.ge    1f
    mov     w0, w1
1:  cmp     w0, w2
    b.le    2f
    mov     w0, w2
2:  ret

// ------------------------------------------------------------
// Geometria da janela
// ------------------------------------------------------------
// md_geom: w0=app; preenche md_wx/wy/ww/wh e layout derivado.
// Tenta app_geom (apps.S); se implausivel usa win_* daqui.
md_geom:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    // id interno media -> id da janela (app_geom)
    cmp     w19, #8
    b.ne    1f
    mov     w19, #7
    b       9f
1:  cmp     w19, #9
    b.ne    1f
    mov     w19, #8
    b       9f
1:  cmp     w19, #10
    b.ne    1f
    mov     w19, #9
    b       9f
1:  cmp     w19, #13
    b.ne    1f
    mov     w19, #11
    b       9f
1:  cmp     w19, #15
    b.ne    1f
    mov     w19, #12
    b       9f
1:  cmp     w19, #16
    b.ne    9f
    mov     w19, #13
9:  mov     w0, w19
    bl      app_geom                // w0=x w1=y w2=w w3=h
    cmp     w2, #320
    b.lt    md_geom_fallback
    cmp     w2, #1000
    b.gt    md_geom_fallback
    cmp     w3, #300
    b.lt    md_geom_fallback
    cmp     w3, #740
    b.gt    md_geom_fallback
    cmp     w0, #0
    b.lt    md_geom_fallback
    cmp     w1, #0
    b.lt    md_geom_fallback
    b       md_geom_store
md_geom_fallback:
    GV      w0, win_x
    GV      w1, win_y
    GV      w2, win_w
    GV      w3, win_h
md_geom_store:
    SV      md_wx, w0
    SV      md_wy, w1
    SV      md_ww, w2
    SV      md_wh, w3
    // lista: largura = clamp(ww/3, 150, 220)
    mov     w0, #3
    udiv    w0, w2, w0
    mov     w1, #150
    mov     w2, #220
    bl      md_clamp
    SV      md_list_w, w0
    add     w0, w0, #24             // main_x = 12+list+12
    SV      md_main_x, w0
    GV      w1, md_ww
    sub     w1, w1, w0
    sub     w1, w1, #12
    SV      md_main_w, w1
    ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Primitivos relativos a janela
// ------------------------------------------------------------
md_rect:                            // w0=x w1=y w2=w w3=h w4=cor
    GV      w5, md_wx
    add     w0, w0, w5
    GV      w5, md_wy
    add     w1, w1, w5
    b       fill_rect

md_text:                            // w0=x w1=y x2=str w3=cor
    GV      w4, md_wx
    add     w0, w0, w4
    GV      w4, md_wy
    add     w1, w1, w4
    b       draw_text_t

md_text_s:                          // w0=x w1=y x2=str w3=cor w4=escala
    GV      w5, md_wx
    add     w0, w0, w5
    GV      w5, md_wy
    add     w1, w1, w5
    b       draw_text_s

// md_dec: w0=x w1=y x2=valor com sinal w3=cor -> w0=largura px
md_dec:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    sub     sp, sp, #32
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    add     x1, sp, #31
    strb    wzr, [x1]
    mov     x2, x21
    cmp     x2, #0
    b.ge    1f
    neg     x2, x2
1:  cbnz    x2, 2f
    sub     x1, x1, #1
    mov     w3, #'0'
    strb    w3, [x1]
    b       4f
2:  cbz     x2, 4f
    mov     x3, #10
    udiv    x4, x2, x3
    msub    x3, x4, x3, x2
    add     w3, w3, #'0'
    sub     x1, x1, #1
    strb    w3, [x1]
    mov     x2, x4
    b       2b
4:  cmp     x21, #0
    b.ge    5f
    sub     x1, x1, #1
    mov     w3, #'-'
    strb    w3, [x1]
5:  mov     x2, x1
    str     x1, [sp, #72]
    mov     w0, w19
    mov     w1, w20
    mov     w3, w22
    bl      md_text
    ldr     x0, [sp, #72]
    bl      md_strlen
    lsl     w0, w0, #3
    add     sp, sp, #32
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_button: w0=x w1=y w2=w x3=rotulo w4=ativo(0/1)
// Moderno: gradiente arredondado + brilho + sombra suave,
// rotulo proporcional centrado. Geometria inalterada (h=32).
md_button:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     w23, w4
    GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    mov     w2, w21
    mov     w3, #32
    mov     w4, #9
    bl      soft_shadow_rounded
    GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    mov     w2, w21
    mov     w3, #32
    mov     w4, #9
    cbz     w23, 1f
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    b       2f
1:  movz    w5, #62182
    movk    w5, #247, lsl #16
    movz    w6, #58066
    movk    w6, #233, lsl #16
2:  bl      gradient_rounded_rect
    GV      w0, md_wx
    add     w0, w0, w19
    add     w0, w0, #3
    GV      w1, md_wy
    add     w1, w1, w20
    add     w1, w1, #2
    sub     w2, w21, #6
    mov     w3, #13
    mov     w4, #6
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #42
    bl      blend_rounded_rect
    mov     x0, x22
    bl      text_width
    sub     w0, w21, w0
    asr     w0, w0, #1
    add     w0, w19, w0
    add     w1, w20, #7
    mov     x2, x22
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_progress: w0=x w1=y w2=w w3=permille 0..1000
// Pista arredondada, preenchimento ambar em gradiente, knob.
md_progress:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    cmp     w22, #0
    b.ge    1f
    mov     w22, #0
1:  cmp     w22, #1000
    b.le    2f
    mov     w22, #1000
2:  GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    mov     w2, w21
    mov     w3, #12
    mov     w4, #6
    movz    w5, #56520
    movk    w5, #227, lsl #16
    bl      fill_rounded_rect
    mul     w2, w21, w22
    mov     w0, #1000
    udiv    w2, w2, w0
    str     w2, [sp, #40]
    cbz     w2, 3f
    GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    mov     w3, #12
    mov     w4, #6
    movz    w5, #50780
    movk    w5, #255, lsl #16
    movz    w6, #35642
    movk    w6, #232, lsl #16
    bl      gradient_rounded_rect
3:  ldr     w0, [sp, #40]
    GV      w1, md_wx
    add     w0, w0, w1
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    add     w1, w1, #6
    mov     w2, #9
    movz    w3, #7206
    movk    w3, #4, lsl #16
    bl      fill_circle
    ldr     w0, [sp, #40]
    GV      w1, md_wx
    add     w0, w0, w1
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    add     w1, w1, #5
    mov     w2, #9
    movz    w3, #65535
    movk    w3, #255, lsl #16
    bl      fill_circle
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// Botoes do fundo: 6 slots, x=12+i*(bw+8), y=wh-44, h=32.
// bw calculado p/ caber: (ww-24-40)/6, min 70.
// md_btn_geom: w0=slot -> w0=x w1=y w2=w
md_btn_geom:
    GV      w3, md_btn_app
    cmp     w3, #MD_APP_MUSIC
    b.eq    2f
    cmp     w3, #MD_APP_VIDEO
    b.eq    2f
    cmp     w3, #MD_APP_IMG
    b.ne    3f
2:  mov     w3, #52                 // icone: iguais p/ todos
    b       1f
3:  GV      w3, md_ww
    sub     w3, w3, #64
    mov     w4, #6
    udiv    w3, w3, w4              // bw
    cmp     w3, #70
    b.ge    1f
    mov     w3, #70
1:  add     w4, w3, #8
    mul     w0, w0, w4
    add     w0, w0, #12
    GV      w1, md_wh
    sub     w1, w1, #44
    mov     w2, w3
    ret

// md_btn_labels: w0=app -> x0=tabela de 6 ponteiros (0=sem botao)
md_btn_labels:
    cmp     w0, #MD_APP_MIDI
    b.eq    1f
    cmp     w0, #MD_APP_IMG
    b.eq    2f
    cmp     w0, #MD_APP_MUSIC
    b.eq    3f
    cmp     w0, #MD_APP_VIDEO
    b.eq    4f
    cmp     w0, #MD_APP_AUDIOED
    b.eq    5f
    cmp     w0, #MD_APP_SHEET
    b.eq    6f
    GP      x0, md_btn_slides
    ret
1:  GP      x0, md_btn_midi
    ret
2:  GP      x0, md_btn_img
    ret
3:  GP      x0, md_btn_music
    ret
4:  GV      w1, vid_kind             // H.264: Vol-/Vol+/Frame
    cbz     w1, 41f                 // AVI: Salvar/Frame/Juntar
    GP      x0, md_btn_video_h264
    ret
41: GP      x0, md_btn_video
    ret
5:  GP      x0, md_btn_audioed
    ret
6:  GP      x0, md_btn_sheet
    ret

// md_btn_icons: w0=app -> x0=tabela de 6 icones (gui.S)
md_btn_icons:
    cmp     w0, #MD_APP_MUSIC
    b.eq    1f
    cmp     w0, #MD_APP_VIDEO
    b.eq    2f
    GP      x0, md_icons_img
    ret
1:  GP      x0, md_icons_music
    ret
2:  GV      w1, vid_kind
    cbz     w1, 3f
    GP      x0, md_icons_video_h264
    ret
3:  GP      x0, md_icons_video
    ret
.section .rodata,"a",@progbits
.align 2
md_icons_music: .word 10, 26, 27, 3, -1, -1   // parar, volume -, volume +, atualizar
md_icons_video: .word 6, 8, 9, 16, 32, 33
md_icons_video_h264: .word 6, 8, 9, 26, 27, 32
md_icons_img:   .word 8, 9, 19, 31, 3, 23
md_cap_prev: .asciz "Anterior"
md_cap_play: .asciz "Reproduzir"
md_cap_pause: .asciz "Pausar"
md_cap_next: .asciz "Pr\303\263xima"
.section .text,"ax",@progbits

// md_hover_caption: x0=legenda; texto preto, sem fundo,
// no canto inferior direito da janela (linha dos botoes).
md_hover_caption:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w1, #1
    bl      text_width_p
    mov     w20, w0                // largura do texto
    GV      w0, md_wx
    GV      w1, md_ww
    add     w0, w0, w1
    sub     w0, w0, w20
    sub     w21, w0, #12           // x (margem direita 12)
    GV      w0, md_wy
    GV      w1, md_wh
    add     w0, w0, w1
    sub     w22, w0, #36           // y (linha dos botoes)
    mov     w0, w21
    mov     w1, w22
    mov     x2, x19
    movz    w3, #0        // preto, sem pilula
    mov     w4, #1
    bl      draw_text_p
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_draw_buttons: w0=app w1=slot ativo (-1 nenhum)
md_draw_buttons:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    SV      md_btn_app, w19
    GP      x0, md_hover_label
    str     xzr, [x0]
    mov     w0, w19
    bl      md_btn_labels
    mov     x21, x0
    mov     w22, #0
1:  cmp     w22, #6
    b.ge    9f
    ldr     x3, [x21, w22, uxtw #3]
    cbz     x3, 8f
    mov     w0, w22
    str     x3, [sp, #40]
    bl      md_btn_geom
    ldr     x3, [sp, #40]
    cmp     w22, w20
    cset    w4, eq
    // musica/video/imagens: icone em vez de palavra
    cmp     w19, #MD_APP_MUSIC
    b.eq    5f
    cmp     w19, #MD_APP_VIDEO
    b.eq    5f
    cmp     w19, #MD_APP_IMG
    b.ne    6f
5:  str     w4, [sp, #40]
    mov     w0, w19
    bl      md_btn_icons            // x0=tabela de icones
    ldr     w7, [x0, w22, uxtw #2]
    mov     w0, w22
    bl      md_btn_geom             // x y w (rel janela)
    GV      w3, md_wx
    add     w0, w0, w3
    GV      w3, md_wy
    add     w1, w1, w3
    mov     w3, #32
    mov     x4, #0                  // sem texto
    ldr     w5, [sp, #40]
    cmp     w5, #0
    mov     w5, #BTN_SECONDARY
    b.eq    7f
    mov     w5, #BTN_PRIMARY
7:  mov     w6, #BTN_AUTO
    // hover? guarda a legenda do slot p/ o canto inferior
    str     w0, [sp, #40]
    str     w1, [sp, #44]
    adrp    x3, mouse_x
    add     x3, x3, :lo12:mouse_x
    ldr     w3, [x3]
    cmp     w3, w0
    b.lt    7f
    add     w4, w0, w2
    cmp     w3, w4
    b.ge    7f
    adrp    x3, mouse_y
    add     x3, x3, :lo12:mouse_y
    ldr     w3, [x3]
    cmp     w3, w1
    b.lt    7f
    add     w4, w1, #32
    cmp     w3, w4
    b.ge    7f
    ldr     x3, [x21, w22, uxtw #3]
    GP      x4, md_hover_label
    str     x3, [x4]
7:  ldr     w0, [sp, #40]
    ldr     w1, [sp, #44]
    mov     w2, #52
    mov     w3, #32
    mov     x4, #0
    bl      draw_button2
    b       8f
6:  bl      md_button
8:  add     w22, w22, #1
    b       1b
9:  GP      x0, md_hover_label
    ldr     x0, [x0]
    cbz     x0, 9f
    bl      md_hover_caption
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_btn_hit: w0=x w1=y (rel janela) -> w0=slot ou -1
md_btn_hit:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, #0
1:  cmp     w21, #6
    b.ge    9f
    mov     w0, w21
    bl      md_btn_geom              // x y w
    cmp     w19, w0
    b.lt    8f
    add     w2, w0, w2
    cmp     w19, w2
    b.ge    8f
    cmp     w20, w1
    b.lt    8f
    add     w1, w1, #32
    cmp     w20, w1
    b.ge    8f
    mov     w0, w21
    b       10f
8:  add     w21, w21, #1
    b       1b
9:  mov     w0, #-1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ============================================================
// Infraestrutura: lista de ficheiros, carga, frame generico
// ============================================================
// md_ext_ok: w0=app x1=nome -> w0=1 se extensao serve p/ app
md_ext_ok:
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    // tabela de extensoes por app: pares (app, ptr) terminada 0
    GP      x21, md_ext_table
1:  ldr     w0, [x21]
    cbz     w0, 9f
    cmp     w0, w19
    b.ne    2f
    mov     x0, x20
    ldr     x1, [x21, #8]
    bl      md_ext_is
    cbnz    w0, 8f
2:  add     x21, x21, #16
    b       1b
8:  mov     w0, #1
    b       10f
9:  mov     w0, #0
10: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// md_scan: w0=app. Preenche md_list_names/count a partir do
// PiOSFS; sem FS ou sem ficheiros compativeis, usa embutidos.
md_scan:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    SV      md_list_app, w19
    mov     w0, #0
    SV      md_list_count, w0
    SV      md_list_embed, w0
    SV      md_list_sel, w0
    bl      fs_mount
    cbnz    w0, md_scan_embed
    GV      w20, fs_slots
    GP      x21, fs_table
    mov     w22, #0                 // slot
md_scan_loop:
    cmp     w22, w20
    b.ge    md_scan_done
    ldrb    w0, [x21]
    cbz     w0, md_scan_next
    ldr     w0, [x21, #268]         // tipo: 1=pasta, nao lista
    cbnz    w0, md_scan_next
    mov     x0, x21
    bl      md_in_system_or_trash
    cbnz    w0, md_scan_next
    mov     x0, x21                 // privacidade: arquivo de
    bl      fs_entry_id             // outro utilizador nem
    mov     w1, #0                  // aparece na lista/busca
    bl      fs_perm_id
    cbz     w0, md_scan_next
    mov     x0, x21
    bl      md_search_match
    cbz     w0, md_scan_next
    mov     w0, w19
    mov     x1, x21
    bl      md_ext_ok
    cbz     w0, md_scan_next
    GV      w23, md_list_count
    cmp     w23, #48
    b.ge    md_scan_done
    GP      x0, md_list_names
    lsl     w9, w23, #8
    add     x0, x0, x9
    mov     x1, x21
    bl      md_strcpy
    add     w23, w23, #1
    SV      md_list_count, w23
md_scan_next:
    add     x21, x21, #288
    add     w22, w22, #1
    b       md_scan_loop
md_scan_done:
    bl      md_list_sort
    GV      w0, md_list_count
    cbnz    w0, md_scan_ret
md_scan_embed:
    mov     w0, #1
    SV      md_list_embed, w0
    GP      x21, md_embed_table
md_scan_emb_loop:
    ldr     x0, [x21]               // nome ou 0
    cbz     x0, md_scan_ret
    ldr     w0, [x21, #24]          // app
    cmp     w0, w19
    b.ne    md_scan_emb_next
    ldr     x0, [x21]
    bl      md_search_match
    cbz     w0, md_scan_emb_next
    GV      w23, md_list_count
    cmp     w23, #48
    b.ge    md_scan_ret
    GP      x0, md_list_names
    lsl     w9, w23, #8
    add     x0, x0, x9
    ldr     x1, [x21]
    bl      md_strcpy
    add     w23, w23, #1
    SV      md_list_count, w23
md_scan_emb_next:
    add     x21, x21, #32
    b       md_scan_emb_loop
md_scan_ret:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_ensure_list: w0=app; rescan so se app mudou
md_ensure_list:
    GV      w1, md_list_app
    cmp     w0, w1
    b.eq    1f
    b       md_scan
1:  ret

// md_load_name: x0=nome -> w0=0 ok (md_file_buf/len/name)
// Tenta PiOSFS; se falhar, procura nos embutidos.
md_load_name:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    mov     x19, x0
    GP      x0, md_file_name
    mov     x1, x19
    bl      md_strcpy
    mov     x0, x19
    GP      x1, md_file_buf
    mov     w2, #8388608
    bl      fs_read_file
    cmp     w0, #0
    b.gt    md_load_ok
    // embutidos
    GP      x20, md_embed_table
1:  ldr     x0, [x20]
    cbz     x0, 9f
    mov     x1, x19
    bl      strcmp
    cbnz    w0, 2f
    ldr     x1, [x20, #8]           // dados
    ldr     w0, [x20, #16]          // tamanho
    GP      x2, md_file_buf
    // memcpy(dst,src,len): reorganizar
    mov     x3, x0
    mov     x0, x2
    mov     x2, x3
    str     w2, [sp, #24]
    bl      md_memcpy
    ldr     w0, [sp, #24]
    b       md_load_ok
2:  add     x20, x20, #32
    b       1b
9:  mov     w0, #-1
    SV      md_file_len, w0
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret
md_load_ok:
    SV      md_file_len, w0
    mov     w0, #0
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// md_load_sel: carrega o ficheiro selecionado da lista
md_load_sel:
    stp     x19, x30, [sp, #-16]!
    GV      w0, md_list_count
    cbz     w0, 9f
    GV      w0, md_list_sel
    GP      x19, md_list_names
    lsl     w9, w0, #8
    add     x0, x19, x9
    bl      md_load_name
    ldp     x19, x30, [sp], #16
    ret
9:  GP      x0, md_str_nofiles
    bl      md_set_status
    mov     w0, #-1
    ldp     x19, x30, [sp], #16
    ret

// md_line: w0=x0 w1=y0 w2=x1 w3=y1 w4=cor (rel janela, 2px)
md_line:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    sub     w0, w21, w19
    cmp     w0, #0
    b.ge    1f
    neg     w0, w0
1:  sub     w1, w22, w20
    cmp     w1, #0
    b.ge    2f
    neg     w1, w1
2:  cmp     w0, w1
    csel    w24, w0, w1, ge         // passos
    cbnz    w24, 3f
    mov     w24, #1
3:  mov     w0, #0                  // i (guardado na pilha)
    str     w0, [sp, #56]
md_line_loop:
    ldr     w0, [sp, #56]
    cmp     w0, w24
    b.gt    md_line_done
    sub     w1, w21, w19
    mul     w1, w1, w0
    sdiv    w1, w1, w24
    add     w0, w19, w1
    ldr     w1, [sp, #56]
    sub     w2, w22, w20
    mul     w2, w2, w1
    sdiv    w2, w2, w24
    add     w1, w20, w2
    mov     w2, #2
    mov     w3, #2
    mov     w4, w23
    bl      md_rect
    ldr     w0, [sp, #56]
    add     w0, w0, #1
    str     w0, [sp, #56]
    b       md_line_loop
md_line_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_draw_list: lista a esquerda (y=48, linhas de 22)
md_draw_list:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w0, #12
    mov     w1, #48
    GV      w2, md_list_w
    GV      w3, md_wh
    sub     w3, w3, #118            // ate status
    movz    w4, #59866
    movk    w4, #239, lsl #16
    bl      md_rect
    bl      md_list_header           // "Arquivos (n)" ou "Busca: x"
    mov     w0, #18
    mov     w1, #52
    GP      x2, md_list_hdr
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    GV      w19, md_list_count
    cbz     w19, md_list_empty
    bl      md_list_window           // md_list_first segue a selecao
    GV      w20, md_list_first       // i inicial (rolagem)
md_list_loop:
    cmp     w20, w19
    b.ge    md_list_done
    GV      w0, md_list_first
    sub     w0, w20, w0
    mov     w9, #22
    mul     w0, w0, w9
    add     w21, w0, #72            // y da linha
    GV      w0, md_wh
    sub     w0, w0, #92
    cmp     w21, w0
    b.gt    md_list_done
    GV      w0, md_list_sel
    cmp     w20, w0
    b.ne    1f
    mov     w0, #14
    sub     w1, w21, #3
    GV      w2, md_list_w
    sub     w2, w2, #4
    mov     w3, #21
    movz    w4, #57784
    movk    w4, #255, lsl #16
    bl      md_rect
1:  mov     w0, #18
    mov     w1, w21
    GP      x2, md_list_names
    lsl     w9, w20, #8
    add     x2, x2, x9
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    add     w20, w20, #1
    b       md_list_loop
md_list_empty:
    mov     w0, #18
    mov     w1, #80
    GP      x2, md_str_nofiles
    movz    w3, #20285
    movk    w3, #217, lsl #16
    bl      md_text
    mov     w0, #18
    mov     w1, #100
    GP      x2, md_str_nofiles2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
md_list_done:
    GV      w0, md_list_embed
    cbz     w0, 1f
    mov     w0, #18
    GV      w1, md_wh
    sub     w1, w1, #88
    GP      x2, md_str_embed
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
1:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_draw_frame: w0=app w1=slot ativo; fundo+lista+status+botoes
// (lista omitida p/ folha/slides: w2=0 sem lista, 1 com lista)
md_draw_frame:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w0, #8
    mov     w1, #40
    GV      w2, md_ww
    sub     w2, w2, #16
    GV      w3, md_wh
    sub     w3, w3, #48
    movz    w4, #62182
    movk    w4, #247, lsl #16
    bl      md_rect
    cbz     w21, 1f
    bl      md_draw_list
1:  // status
    mov     w0, #12
    GV      w1, md_wh
    sub     w1, w1, #62
    GP      x2, md_status_buf
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      md_text
    mov     w0, w19
    mov     w1, w20
    bl      md_draw_buttons
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_list_hit: w0=x w1=y rel janela -> w0=indice ou -1
md_list_hit:
    cmp     w0, #12
    b.lt    9f
    GV      w2, md_list_w
    add     w2, w2, #12
    cmp     w0, w2
    b.ge    9f
    cmp     w1, #69
    b.lt    9f
    sub     w1, w1, #69
    mov     w2, #22
    udiv    w0, w1, w2
    GV      w2, md_list_first
    add     w0, w0, w2
    GV      w1, md_list_count
    cmp     w0, w1
    b.ge    9f
    ret
9:  mov     w0, #-1
    ret

// md_fmt_time: w0=segundos -> escreve "m:ss" em md_time_buf
md_fmt_time:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    GP      x0, md_time_buf
    mov     w1, #60
    udiv    w2, w19, w1             // min
    msub    w3, w2, w1, w19         // seg
    // min (1-2 digitos, sem zero a esquerda se <10... simples)
    cmp     w2, #10
    b.lt    1f
    mov     w1, #10
    udiv    w4, w2, w1
    add     w4, w4, #'0'
    strb    w4, [x0], #1
    sub     w4, w4, #'0'
    msub    w2, w4, w1, w2
1:  add     w2, w2, #'0'
    strb    w2, [x0], #1
    mov     w2, #':'
    strb    w2, [x0], #1
    mov     w1, #10
    udiv    w4, w3, w1
    add     w4, w4, #'0'
    strb    w4, [x0], #1
    sub     w4, w4, #'0'
    msub    w3, w4, w1, w3
    add     w3, w3, #'0'
    strb    w3, [x0], #1
    strb    wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

// md_parse_uint: x0=ptr -> w0=valor, x1=ptr apos numero
// (salta espacos/sinal nao; so digitos)
md_parse_uint:
    mov     w3, #0
1:  ldrb    w2, [x0]
    cmp     w2, #'0'
    b.lt    2f
    cmp     w2, #'9'
    b.gt    2f
    mov     w4, #10
    mul     w3, w3, w4
    sub     w2, w2, #'0'
    add     w3, w3, w2
    add     x0, x0, #1
    b       1b
2:  mov     x1, x0
    mov     w0, w3
    ret

// md_be16/md_be32/md_le16/md_le32: x0=ptr -> w0
md_be16:
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    lsl     w0, w1, #8
    orr     w0, w0, w2
    ret
md_be32:
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    ldrb    w3, [x0, #2]
    ldrb    w4, [x0, #3]
    lsl     w0, w1, #24
    orr     w0, w0, w2, lsl #16
    orr     w0, w0, w3, lsl #8
    orr     w0, w0, w4
    ret
md_le16:
    ldrh    w0, [x0]
    ret
md_le32:
    ldr     w0, [x0]
    ret
// md_fourcc_is: x0=ptr x1=str4 -> w0=1 se iguais (4 bytes)
md_fourcc_is:
    ldr     w0, [x0]
    ldr     w1, [x1]
    cmp     w0, w1
    cset    w0, eq
    ret

// ============================================================
// Imagens: destino comum md_img_buf (XRGB32, ate 1024x768)
// ============================================================
md_img_check:                       // w0=w w1=h -> w0=0 ok
    cmp     w0, #1
    b.lt    9f
    cmp     w0, #MD_IMG_MAXW
    b.gt    9f
    cmp     w1, #1
    b.lt    9f
    cmp     w1, #MD_IMG_MAXH
    b.gt    9f
    SV      md_img_w, w0
    SV      md_img_h, w1
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

md_img_fill:                        // w0=cor: enche imagem
    GV      w1, md_img_w
    GV      w2, md_img_h
    mul     w1, w1, w2
    GP      x2, md_img_buf
1:  cbz     w1, 2f
    str     w0, [x2], #4
    sub     w1, w1, #1
    b       1b
2:  ret

// md_img_px: w0=x w1=y w2=cor (com recorte)
md_img_px:
    cmp     w0, #0
    b.lt    9f
    cmp     w1, #0
    b.lt    9f
    GV      w3, md_img_w
    cmp     w0, w3
    b.ge    9f
    GV      w4, md_img_h
    cmp     w1, w4
    b.ge    9f
    mul     w1, w1, w3
    add     w1, w1, w0
    GP      x3, md_img_buf
    str     w2, [x3, w1, uxtw #2]
9:  ret

// md_rgb: w0=r w1=g w2=b -> w0=0x00RRGGBB (clamp 0..255)
md_rgb:
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, #255
    b.le    2f
    mov     w0, #255
2:  cmp     w1, #0
    b.ge    3f
    mov     w1, #0
3:  cmp     w1, #255
    b.le    4f
    mov     w1, #255
4:  cmp     w2, #0
    b.ge    5f
    mov     w2, #0
5:  cmp     w2, #255
    b.le    6f
    mov     w2, #255
6:  lsl     w0, w0, #16
    orr     w0, w0, w1, lsl #8
    orr     w0, w0, w2
    ret

md_isqrt:                           // w0 -> w0 = floor(sqrt)
    cmp     w0, #0
    b.le    9f
    mov     w1, #1
    lsl     w1, w1, #15             // palpite alto
1:  udiv    w2, w0, w1
    add     w2, w2, w1
    lsr     w2, w2, #1
    cmp     w2, w1
    b.ge    2f
    mov     w1, w2
    b       1b
2:  mov     w0, w1
    ret
9:  mov     w0, #0
    ret

// ------------------------------------------------------------
// Inflate (DEFLATE RFC1951): stored/fixed/dynamic.
// md_inflate: x0=src w1=len x2=dst w3=cap -> w0=len ou -1
// Huffman canonico estilo "puff": counts[16]+symbols[].
// ------------------------------------------------------------
inf_bits:                           // w0=n -> w0=valor (LSB 1o)
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cbz     w19, 9f
1:  GV      w0, inf_bitcnt
    cmp     w0, w19
    b.ge    2f
    GV      x0, inf_ptr
    GV      x1, inf_end
    cmp     x0, x1
    b.ge    3f
    ldrb    w2, [x0], #1
    SV      inf_ptr, x0
    GV      x0, inf_bitbuf
    GV      w1, inf_bitcnt
    lsl     x2, x2, x1
    orr     x0, x0, x2
    SV      inf_bitbuf, x0
    add     w1, w1, #8
    SV      inf_bitcnt, w1
    b       1b
3:  // fim dos dados: bits a zero (o chamador valida tamanho)
    GV      w1, inf_bitcnt
    add     w1, w1, #8
    SV      inf_bitcnt, w1
    b       1b
2:  GV      x0, inf_bitbuf
    mov     x1, #1
    lsl     x1, x1, x19
    sub     x1, x1, #1
    and     w0, w0, w1
    GV      x1, inf_bitbuf
    lsr     x1, x1, x19
    SV      inf_bitbuf, x1
    GV      w1, inf_bitcnt
    sub     w1, w1, w19
    SV      inf_bitcnt, w1
    ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// huff_build: x0=counts(16 words, [0] ignorado) x1=lengths
//   w2=n simbolos x3=symbols destino (hwords)
//   Preenche counts[1..15] e symbols ordenados por codigo.
huff_build:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     x22, x3
    mov     w0, #0
1:  cmp     w0, #16
    b.ge    2f
    str     wzr, [x19, w0, uxtw #2]
    add     w0, w0, #1
    b       1b
2:  mov     w0, #0
3:  cmp     w0, w21
    b.ge    4f
    ldrb    w1, [x20, x0]
    ldr     w2, [x19, w1, uxtw #2]
    add     w2, w2, #1
    str     w2, [x19, w1, uxtw #2]
    add     w0, w0, #1
    b       3b
4:  // offsets por comprimento em pilha (16 words)
    sub     sp, sp, #64
    str     wzr, [sp]
    str     wzr, [sp, #4]           // offs[1]=0
    mov     w0, #1
5:  cmp     w0, #15
    b.ge    6f
    ldr     w2, [sp, w0, uxtw #2]
    ldr     w3, [x19, w0, uxtw #2]
    add     w2, w2, w3
    add     w1, w0, #1
    str     w2, [sp, w1, uxtw #2]
    add     w0, w0, #1
    b       5b
6:  mov     w23, #0                 // simbolo
7:  cmp     w23, w21
    b.ge    8f
    ldrb    w1, [x20, x23]
    cbz     w1, 10f
    ldr     w2, [sp, w1, uxtw #2]
    strh    w23, [x22, x2, lsl #1]
    add     w2, w2, #1
    str     w2, [sp, w1, uxtw #2]
10: add     w23, w23, #1
    b       7b
8:  add     sp, sp, #64
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// huff_decode: x0=counts x1=symbols -> w0=simbolo ou -1
// (usa inf_bits; algoritmo puff)
huff_decode:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0                 // code
    mov     w22, #0                 // first
    mov     w23, #0                 // index
    mov     w0, #1
    str     w0, [sp, #48]           // len
1:  ldr     w0, [sp, #48]
    cmp     w0, #15
    b.gt    9f
    mov     w0, #1
    bl      inf_bits
    orr     w21, w21, w0            // code |= bit
    ldr     w0, [sp, #48]
    ldr     w1, [x19, w0, uxtw #2]  // count
    sub     w2, w21, w1
    cmp     w2, w22
    b.lt    8f                      // code-count < first
    add     w23, w23, w1            // index += count
    add     w22, w22, w1
    lsl     w22, w22, #1            // first = (first+count)<<1
    lsl     w21, w21, #1            // code <<= 1
    ldr     w0, [sp, #48]
    add     w0, w0, #1
    str     w0, [sp, #48]
    b       1b
8:  sub     w0, w23, w22
    add     w0, w0, w21             // index + (code-first)
    ldrh    w0, [x20, x0, lsl #1]
    b       10f
9:  mov     w0, #-1
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

md_inflate:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    SV      inf_ptr, x0
    add     x0, x0, w1, uxtw
    SV      inf_end, x0
    mov     x19, x2                 // dst
    mov     w20, w3                 // cap
    mov     w21, #0                 // out len
    mov     x0, #0
    SV      inf_bitbuf, x0
    SV      inf_bitcnt, w0
inf_block:
    mov     w0, #1
    bl      inf_bits
    mov     w22, w0                 // bfinal
    mov     w0, #2
    bl      inf_bits
    cmp     w0, #0
    b.eq    inf_stored
    cmp     w0, #1
    b.eq    inf_fixed
    cmp     w0, #2
    b.eq    inf_dynamic
    b       inf_fail
inf_stored:
    // alinhar ao byte: descartar bitcnt%8
    GV      w0, inf_bitcnt
    and     w0, w0, #7
    bl      inf_bits
    mov     w0, #16
    bl      inf_bits
    mov     w23, w0                 // LEN
    mov     w0, #16
    bl      inf_bits
    eor     w0, w0, #0xFFFF
    cmp     w0, w23
    b.ne    inf_fail
    mov     w24, #0
1:  cmp     w24, w23
    b.ge    inf_block_end
    cmp     w21, w20
    b.ge    inf_fail
    mov     w0, #8
    bl      inf_bits
    strb    w0, [x19, x21]
    add     w21, w21, #1
    add     w24, w24, #1
    b       1b
inf_fixed:
    // lengths lit: 8x144,9x112,7x24,8x8 ; dist: 5x30
    GP      x0, inf_lengths
    mov     w1, #0
1:  cmp     w1, #288
    b.ge    2f
    cmp     w1, #144
    b.lt    3f
    cmp     w1, #256
    b.lt    4f
    cmp     w1, #280
    b.lt    5f
    mov     w2, #8
    b       6f
3:  mov     w2, #8
    b       6f
4:  mov     w2, #9
    b       6f
5:  mov     w2, #7
6:  strb    w2, [x0, x1]
    add     w1, w1, #1
    b       1b
2:  GP      x0, inf_lit_counts
    GP      x1, inf_lengths
    mov     w2, #288
    GP      x3, inf_lit_syms
    bl      huff_build
    GP      x0, inf_lengths
    mov     w1, #5
    mov     w2, #30
    bl      md_memset               // dst,val,len (x0,w1,x2)
    GP      x0, inf_dist_counts
    GP      x1, inf_lengths
    mov     w2, #30
    GP      x3, inf_dist_syms
    bl      huff_build
    b       inf_compressed
inf_dynamic:
    mov     w0, #5
    bl      inf_bits
    add     w23, w0, #257           // HLIT
    mov     w0, #5
    bl      inf_bits
    add     w24, w0, #1             // HDIST
    mov     w0, #4
    bl      inf_bits
    add     w25, w0, #4             // HCLEN
    GP      x0, inf_lengths
    mov     w1, #0
    mov     x2, #19
    bl      md_memset
    mov     w0, #0
    str     w0, [sp, #64]           // i
1:  ldr     w0, [sp, #64]
    cmp     w0, w25
    b.ge    2f
    GP      x1, inf_clen_order
    ldrb    w1, [x1, x0]
    str     w1, [sp, #68]
    mov     w0, #3
    bl      inf_bits
    ldr     w1, [sp, #68]
    GP      x2, inf_lengths
    strb    w0, [x2, x1]
    ldr     w0, [sp, #64]
    add     w0, w0, #1
    str     w0, [sp, #64]
    b       1b
2:  GP      x0, inf_cl_counts
    GP      x1, inf_lengths
    mov     w2, #19
    GP      x3, inf_cl_syms
    bl      huff_build
    // ler HLIT+HDIST comprimentos com repeticoes
    add     w0, w23, w24
    str     w0, [sp, #64]           // total
    mov     w0, #0
    str     w0, [sp, #68]           // i
inf_dyn_loop:
    ldr     w0, [sp, #68]
    ldr     w1, [sp, #64]
    cmp     w0, w1
    b.ge    inf_dyn_done
    GP      x0, inf_cl_counts
    GP      x1, inf_cl_syms
    bl      huff_decode
    cmp     w0, #0
    b.lt    inf_fail
    cmp     w0, #16
    b.lt    inf_dyn_plain
    b.eq    inf_dyn_rep16
    cmp     w0, #17
    b.eq    inf_dyn_rep17
    // 18: zeros 11..138 (7 bits)
    mov     w0, #7
    bl      inf_bits
    add     w0, w0, #11
    mov     w1, #0
    b       inf_dyn_fill
inf_dyn_rep17:
    mov     w0, #3
    bl      inf_bits
    add     w0, w0, #3
    mov     w1, #0
    b       inf_dyn_fill
inf_dyn_rep16:
    ldr     w1, [sp, #68]
    cbz     w1, inf_fail
    GP      x2, inf_lengths
    sub     w1, w1, #1
    ldrb    w1, [x2, x1]            // valor anterior
    str     w1, [sp, #72]
    mov     w0, #2
    bl      inf_bits
    add     w0, w0, #3
    ldr     w1, [sp, #72]
    b       inf_dyn_fill
inf_dyn_plain:
    GP      x2, inf_lengths
    ldr     w1, [sp, #68]
    strb    w0, [x2, x1]
    add     w1, w1, #1
    str     w1, [sp, #68]
    b       inf_dyn_loop
inf_dyn_fill:                       // w0=quantidade w1=valor
    str     w0, [sp, #72]
    str     w1, [sp, #76]
1:  ldr     w0, [sp, #72]
    cbz     w0, inf_dyn_loop
    ldr     w1, [sp, #68]
    ldr     w2, [sp, #64]
    cmp     w1, w2
    b.ge    inf_fail
    GP      x2, inf_lengths
    ldr     w3, [sp, #76]
    strb    w3, [x2, x1]
    add     w1, w1, #1
    str     w1, [sp, #68]
    ldr     w0, [sp, #72]
    sub     w0, w0, #1
    str     w0, [sp, #72]
    b       1b
inf_dyn_done:
    GP      x0, inf_lit_counts
    GP      x1, inf_lengths
    mov     w2, w23
    GP      x3, inf_lit_syms
    bl      huff_build
    GP      x0, inf_dist_counts
    GP      x1, inf_lengths
    add     x1, x1, w23, uxtw
    mov     w2, w24
    GP      x3, inf_dist_syms
    bl      huff_build
inf_compressed:
    GP      x0, inf_lit_counts
    GP      x1, inf_lit_syms
    bl      huff_decode
    cmp     w0, #0
    b.lt    inf_fail
    cmp     w0, #256
    b.lt    inf_literal
    b.eq    inf_block_end
    sub     w23, w0, #257           // indice comprimento
    cmp     w23, #29
    b.ge    inf_fail
    GP      x0, inf_len_base
    ldrh    w24, [x0, w23, uxtw #1]
    GP      x0, inf_len_extra
    ldrb    w0, [x0, w23, uxtw]
    bl      inf_bits
    add     w24, w24, w0            // comprimento
    GP      x0, inf_dist_counts
    GP      x1, inf_dist_syms
    bl      huff_decode
    cmp     w0, #0
    b.lt    inf_fail
    cmp     w0, #30
    b.ge    inf_fail
    mov     w23, w0
    GP      x0, inf_dist_base
    ldrh    w25, [x0, w23, uxtw #1]
    GP      x0, inf_dist_extra
    ldrb    w0, [x0, w23, uxtw]
    bl      inf_bits
    add     w25, w25, w0            // distancia
    cmp     w25, w21
    b.gt    inf_fail
    cbz     w25, inf_fail
    // copiar w24 bytes de out-w25
1:  cbz     w24, inf_compressed
    cmp     w21, w20
    b.ge    inf_fail
    sub     w0, w21, w25
    ldrb    w0, [x19, x0]
    strb    w0, [x19, x21]
    add     w21, w21, #1
    sub     w24, w24, #1
    b       1b
inf_literal:
    cmp     w21, w20
    b.ge    inf_fail
    strb    w0, [x19, x21]
    add     w21, w21, #1
    b       inf_compressed
inf_block_end:
    cbz     w22, inf_block
    mov     w0, w21
    b       inf_ret
inf_fail:
    mov     w0, #-1
inf_ret:
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// BMP (8/24/32bpp sem compressao) e PPM/PGM (P6/P5/P3/P2)
// ------------------------------------------------------------
md_dec_bmp:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    GP      x19, md_file_buf
    GV      w20, md_file_len
    cmp     w20, #54
    b.lt    bmp_fail
    ldr     w21, [x19, #10]         // offset dados
    ldr     w0, [x19, #18]          // largura
    ldr     w1, [x19, #22]          // altura (pode ser negativa)
    mov     w22, #0                 // top-down?
    cmp     w1, #0
    b.ge    1f
    neg     w1, w1
    mov     w22, #1
1:  str     w0, [sp, #64]
    str     w1, [sp, #68]
    bl      md_img_check
    cbnz    w0, bmp_fail
    ldrh    w23, [x19, #28]         // bpp
    ldr     w0, [x19, #30]          // compressao
    cbnz    w0, bmp_fail
    cmp     w23, #24
    b.eq    2f
    cmp     w23, #32
    b.eq    2f
    cmp     w23, #8
    b.ne    bmp_fail
2:  // stride = ((w*bpp+31)/32)*4
    ldr     w0, [sp, #64]
    mul     w0, w0, w23
    add     w0, w0, #31
    lsr     w0, w0, #5
    lsl     w24, w0, #2             // stride
    mov     w25, #0                 // y destino
bmp_row:
    ldr     w0, [sp, #68]
    cmp     w25, w0
    b.ge    bmp_ok
    cbz     w22, 1f
    mov     w0, w25
    b       2f
1:  ldr     w0, [sp, #68]
    sub     w0, w0, #1
    sub     w0, w0, w25
2:  mul     w0, w0, w24
    add     w0, w0, w21
    add     x0, x19, w0, uxtw       // ptr linha fonte
    str     x0, [sp, #72]
    str     wzr, [sp, #80]          // x
bmp_col:
    ldr     w0, [sp, #80]
    GV      w1, md_img_w
    cmp     w0, w1
    b.ge    bmp_row_next
    ldr     x1, [sp, #72]
    cmp     w23, #8
    b.eq    bmp_px8
    cmp     w23, #24
    b.eq    bmp_px24
    lsl     w2, w0, #2
    add     x1, x1, x2
    ldrb    w2, [x1]                // B
    ldrb    w3, [x1, #1]            // G
    ldrb    w4, [x1, #2]            // R
    b       bmp_store
bmp_px24:
    mov     w2, #3
    mul     w2, w0, w2
    add     x1, x1, x2
    ldrb    w2, [x1]
    ldrb    w3, [x1, #1]
    ldrb    w4, [x1, #2]
    b       bmp_store
bmp_px8:
    ldrb    w2, [x1, x0]            // indice
    ldr     w3, [x19, #14]          // tamanho DIB
    add     w3, w3, #14
    add     x1, x19, w3, uxtw       // paleta BGRA
    lsl     w2, w2, #2
    add     x1, x1, x2
    ldrb    w2, [x1]
    ldrb    w3, [x1, #1]
    ldrb    w4, [x1, #2]
bmp_store:
    mov     w0, w4
    mov     w1, w3
    mov     w2, w2
    bl      md_rgb
    mov     w2, w0
    ldr     w0, [sp, #80]
    mov     w1, w25
    bl      md_img_px
    ldr     w0, [sp, #80]
    add     w0, w0, #1
    str     w0, [sp, #80]
    b       bmp_col
bmp_row_next:
    add     w25, w25, #1
    b       bmp_row
bmp_ok:
    mov     w0, #0
    b       bmp_ret
bmp_fail:
    mov     w0, #-1
bmp_ret:
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ppm_token: x0=ptr x1=end -> w0=valor, x1=ptr apos token
// (salta espacos e comentarios #)
ppm_token:
    mov     x2, x0                  // cursor
1:  cmp     x2, x1
    b.ge    9f
    ldrb    w3, [x2]
    cmp     w3, #'#'
    b.eq    2f
    cmp     w3, #' '
    b.eq    3f
    cmp     w3, #'\n'
    b.eq    3f
    cmp     w3, #'\r'
    b.eq    3f
    cmp     w3, #'\t'
    b.eq    3f
    b       4f
2:  add     x2, x2, #1
    cmp     x2, x1
    b.ge    9f
    ldrb    w3, [x2]
    cmp     w3, #'\n'
    b.ne    2b
    b       1b
3:  add     x2, x2, #1
    b       1b
4:  mov     w0, #0
5:  cmp     x2, x1
    b.ge    8f
    ldrb    w3, [x2]
    cmp     w3, #'0'
    b.lt    8f
    cmp     w3, #'9'
    b.gt    8f
    mov     w4, #10
    mul     w0, w0, w4
    sub     w3, w3, #'0'
    add     w0, w0, w3
    add     x2, x2, #1
    b       5b
8:  mov     x1, x2
    ret
9:  mov     w0, #-1
    mov     x1, x2
    ret

md_dec_ppm:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw      // end
    ldrb    w21, [x19, #1]          // '6','5','3','2'
    add     x0, x19, #2
    mov     x1, x20
    bl      ppm_token
    cmp     w0, #0
    b.le    ppm_fail
    mov     w22, w0                 // w
    mov     x0, x1
    mov     x1, x20
    bl      ppm_token
    cmp     w0, #0
    b.le    ppm_fail
    mov     w23, w0                 // h
    mov     x0, x1
    mov     x1, x20
    bl      ppm_token
    cmp     w0, #0
    b.le    ppm_fail
    mov     w24, w0                 // maxval
    mov     x25, x1                 // ptr dados
    mov     w0, w22
    mov     w1, w23
    bl      md_img_check
    cbnz    w0, ppm_fail
    cmp     w21, #'6'
    b.eq    1f
    cmp     w21, #'5'
    b.ne    2f
1:  add     x25, x25, #1            // um espaco apos maxval
2:  mov     w0, #0
    str     w0, [sp, #64]           // indice pixel
ppm_loop:
    mul     w0, w22, w23
    ldr     w1, [sp, #64]
    cmp     w1, w0
    b.ge    ppm_ok
    cmp     w21, #'6'
    b.eq    ppm_p6
    cmp     w21, #'5'
    b.eq    ppm_p5
    // ascii P3/P2
    mov     x0, x25
    mov     x1, x20
    bl      ppm_token
    cmp     w0, #0
    b.lt    ppm_fail
    mov     x25, x1
    mov     w0, w0
    str     w0, [sp, #68]
    cmp     w21, #'2'
    b.eq    ppm_grey_ascii
    mov     x0, x25
    mov     x1, x20
    bl      ppm_token
    mov     x25, x1
    str     w0, [sp, #72]
    mov     x0, x25
    mov     x1, x20
    bl      ppm_token
    mov     x25, x1
    mov     w2, w0
    ldr     w1, [sp, #72]
    ldr     w0, [sp, #68]
    b       ppm_scale_store
ppm_grey_ascii:
    ldr     w0, [sp, #68]
    mov     w1, w0
    mov     w2, w0
    b       ppm_scale_store
ppm_p6:
    cmp     w24, #255
    b.gt    ppm_fail                // 16bit nao suportado
    ldrb    w0, [x25]
    ldrb    w1, [x25, #1]
    ldrb    w2, [x25, #2]
    add     x25, x25, #3
    b       ppm_scale_store
ppm_p5:
    cmp     w24, #255
    b.gt    ppm_fail
    ldrb    w0, [x25], #1
    mov     w1, w0
    mov     w2, w0
ppm_scale_store:
    // escalar v*255/maxval
    mov     w3, #255
    mul     w0, w0, w3
    udiv    w0, w0, w24
    mul     w1, w1, w3
    udiv    w1, w1, w24
    mul     w2, w2, w3
    udiv    w2, w2, w24
    bl      md_rgb
    mov     w2, w0
    ldr     w0, [sp, #64]
    udiv    w1, w0, w22
    msub    w0, w1, w22, w0
    bl      md_img_px
    ldr     w0, [sp, #64]
    add     w0, w0, #1
    str     w0, [sp, #64]
    b       ppm_loop
ppm_ok:
    mov     w0, #0
    b       ppm_ret
ppm_fail:
    mov     w0, #-1
ppm_ret:
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// GIF87a/89a: primeiro frame, LZW, interlace, transparencia
// ------------------------------------------------------------
md_dec_gif:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw      // end
    cmp     w0, #13
    b.lt    gif_fail
    ldrh    w0, [x19, #6]
    ldrh    w1, [x19, #8]
    bl      md_img_check
    cbnz    w0, gif_fail
    movz    w0, #65535
    movk    w0, #255, lsl #16
    bl      md_img_fill
    ldrb    w21, [x19, #10]         // packed LSD
    add     x22, x19, #13           // ptr
    mov     x23, #0                 // paleta global
    mov     w24, #0                 // tamanho paleta global
    tst     w21, #0x80
    b.eq    gif_blocks
    and     w0, w21, #7
    add     w0, w0, #1
    mov     w1, #1
    lsl     w24, w1, w0
    mov     x23, x22
    mov     w0, #3
    mul     w0, w24, w0
    add     x22, x22, x0
gif_blocks:
    mov     w0, #-1
    SV      gif_transp, w0
gif_block_loop:
    cmp     x22, x20
    b.ge    gif_fail
    ldrb    w0, [x22], #1
    cmp     w0, #0x3B               // trailer
    b.eq    gif_fail                // sem imagem
    cmp     w0, #0x21               // extensao
    b.eq    gif_ext
    cmp     w0, #0x2C               // imagem
    b.eq    gif_image
    b       gif_fail
gif_ext:
    ldrb    w25, [x22], #1          // rotulo
1:  cmp     x22, x20
    b.ge    gif_fail
    ldrb    w0, [x22], #1           // tamanho sub-bloco
    cbz     w0, gif_block_loop
    cmp     w25, #0xF9              // graphic control
    b.ne    2f
    cmp     w0, #4
    b.lt    2f
    ldrb    w1, [x22]               // packed
    tst     w1, #1
    b.eq    2f
    ldrb    w1, [x22, #3]           // indice transparente
    SV      gif_transp, w1
2:  add     x22, x22, x0
    b       1b
gif_image:
    // descriptor: x,y,w,h,packed
    ldrh    w0, [x22, #4]
    ldrh    w1, [x22, #6]
    str     w0, [sp, #72]           // iw
    str     w1, [sp, #76]           // ih
    SV      gif_ih, w1
    ldrb    w21, [x22, #8]
    add     x22, x22, #9
    tst     w21, #0x80
    b.eq    1f
    and     w0, w21, #7
    add     w0, w0, #1
    mov     w1, #1
    lsl     w24, w1, w0
    mov     x23, x22
    mov     w0, #3
    mul     w0, w24, w0
    add     x22, x22, x0
1:  cbz     x23, gif_fail
    ldrb    w25, [x22], #1          // min code size
    cmp     w25, #2
    b.lt    gif_fail
    cmp     w25, #8
    b.gt    gif_fail
    // juntar sub-blocos em md_scratch
    GP      x26, md_scratch
    mov     w0, #0
    str     w0, [sp, #80]           // bytes juntos
2:  cmp     x22, x20
    b.ge    gif_fail
    ldrb    w0, [x22], #1
    cbz     w0, 3f
    mov     x1, x22
    GP      x2, md_scratch
    ldr     w3, [sp, #80]
    add     x2, x2, x3
    // memcpy(dst=x2,src=x1,len=w0) via loop proprio
    mov     w4, #0
4:  cmp     w4, w0
    b.ge    5f
    ldrb    w5, [x1, x4]
    strb    w5, [x2, x4]
    add     w4, w4, #1
    b       4b
5:  ldr     w3, [sp, #80]
    add     w3, w3, w0
    str     w3, [sp, #80]
    add     x22, x22, x0
    b       2b
3:  // LZW decode -> indices em md_raw_buf
    GP      x0, md_scratch
    SV      inf_ptr, x0
    ldr     w0, [sp, #80]
    GP      x1, md_scratch
    add     x1, x1, x0
    SV      inf_end, x1
    mov     x0, #0
    SV      inf_bitbuf, x0
    SV      inf_bitcnt, w0
    mov     w0, #1
    lsl     w0, w0, w25
    SV      gif_clear, w0
    add     w0, w0, #1
    SV      gif_eoi, w0
    add     w0, w0, #1
    SV      gif_next, w0
    add     w0, w25, #1
    SV      gif_codesize, w0
    mov     w0, #-1
    SV      gif_prev, w0
    mov     w0, #0
    SV      gif_outpos, w0
    // tabela prefix/suffix: inicializar suffix[i]=i
    GP      x0, gif_suffix
    mov     w1, #0
6:  cmp     w1, #4096
    b.ge    gif_lzw_loop
    strb    w1, [x0, x1]
    GP      x2, gif_prefix
    mov     w3, #-1
    strh    w3, [x2, w1, uxtw #1]
    add     w1, w1, #1
    b       6b
gif_lzw_loop:
    GV      w0, gif_codesize
    bl      inf_bits
    mov     w26, w0                 // code
    GV      w0, gif_eoi
    cmp     w26, w0
    b.eq    gif_lzw_done
    GV      w0, gif_clear
    cmp     w26, w0
    b.ne    1f
    add     w0, w0, #2
    SV      gif_next, w0
    GV      w0, gif_clear
    // codesize = bits(clear)+1: recomputar de w25
    add     w0, w25, #1
    SV      gif_codesize, w0
    mov     w0, #-1
    SV      gif_prev, w0
    b       gif_lzw_loop
1:  // expandir code (ou KwKwK) para pilha gif_stack
    GV      w0, gif_next
    cmp     w26, w0
    b.gt    gif_fail
    mov     w0, #0
    SV      gif_stacklen, w0
    mov     w1, w26
    GV      w0, gif_next
    cmp     w26, w0
    b.ne    2f
    // KwKwK: primeiro char da string anterior
    GV      w0, gif_prev
    cmp     w0, #0
    b.lt    gif_fail
    bl      gif_first_char          // w0=prev -> w0=char
    GP      x1, gif_stack
    GV      w2, gif_stacklen
    strb    w0, [x1, x2]
    add     w2, w2, #1
    SV      gif_stacklen, w2
    GV      w1, gif_prev
2:  // seguir prefixos de w1
    cmp     w1, #0
    b.lt    3f
    GP      x0, gif_suffix
    ldrb    w0, [x0, x1]
    GP      x2, gif_stack
    GV      w3, gif_stacklen
    cmp     w3, #4096
    b.ge    gif_fail
    strb    w0, [x2, x3]
    add     w3, w3, #1
    SV      gif_stacklen, w3
    GP      x0, gif_prefix
    ldrsh   w1, [x0, w1, uxtw #1]
    b       2b
3:  // primeiro char (topo da pilha) p/ entrada nova
    GV      w0, gif_stacklen
    sub     w0, w0, #1
    GP      x1, gif_stack
    ldrb    w0, [x1, x0]
    str     w0, [sp, #84]           // first char
    // despejar pilha invertida
4:  GV      w0, gif_stacklen
    cbz     w0, 5f
    sub     w0, w0, #1
    SV      gif_stacklen, w0
    GP      x1, gif_stack
    ldrb    w0, [x1, x0]
    GP      x1, md_raw_buf
    GV      w2, gif_outpos
    ldr     w3, [sp, #72]
    ldr     w4, [sp, #76]
    mul     w3, w3, w4
    cmp     w2, w3
    b.ge    5f
    strb    w0, [x1, x2]
    add     w2, w2, #1
    SV      gif_outpos, w2
    b       4b
5:  // adicionar entrada: prefix=prev suffix=first
    GV      w0, gif_prev
    cmp     w0, #0
    b.lt    6f
    GV      w1, gif_next
    cmp     w1, #4096
    b.ge    6f
    GP      x2, gif_prefix
    strh    w0, [x2, w1, uxtw #1]
    GP      x2, gif_suffix
    ldr     w0, [sp, #84]
    strb    w0, [x2, x1]
    add     w1, w1, #1
    SV      gif_next, w1
    // aumentar codesize se next == 2^codesize (e <12)
    GV      w0, gif_codesize
    cmp     w0, #12
    b.ge    6f
    mov     w2, #1
    lsl     w2, w2, w0
    cmp     w1, w2
    b.lt    6f
    add     w0, w0, #1
    SV      gif_codesize, w0
6:  SV      gif_prev, w26
    // parar se ja temos pixels que cheguem
    GV      w0, gif_outpos
    ldr     w1, [sp, #72]
    ldr     w2, [sp, #76]
    mul     w1, w1, w2
    cmp     w0, w1
    b.ge    gif_lzw_done
    b       gif_lzw_loop
gif_lzw_done:
    // indices -> pixels (interlace se packed bit6)
    mov     w25, #0                 // linha fonte
gif_row:
    ldr     w0, [sp, #76]
    cmp     w25, w0
    b.ge    gif_ok
    tst     w21, #0x40
    b.eq    1f
    // ordem interlace: 0,8,.. 4,12.. 2,6,10.. 1,3,5..
    mov     w0, w25
    bl      gif_interlace_row       // w0=linha fonte, w1=ih -> w0=destino
    mov     w26, w0
    b       2f
1:  mov     w26, w25
2:  mov     w0, #0
    str     w0, [sp, #80]           // x
gif_col:
    ldr     w0, [sp, #80]
    ldr     w1, [sp, #72]
    cmp     w0, w1
    b.ge    gif_row_next
    mul     w1, w25, w1
    add     w1, w1, w0
    GP      x2, md_raw_buf
    ldrb    w1, [x2, x1]            // indice
    GV      w2, gif_transp
    cmp     w1, w2
    b.eq    gif_col_next
    cmp     w1, w24
    b.ge    gif_col_next
    mov     w2, #3
    mul     w2, w1, w2
    add     x2, x23, x2
    ldrb    w0, [x2]
    ldrb    w1, [x2, #1]
    ldrb    w2, [x2, #2]
    bl      md_rgb
    mov     w2, w0
    ldr     w0, [sp, #80]
    mov     w1, w26
    bl      md_img_px
gif_col_next:
    ldr     w0, [sp, #80]
    add     w0, w0, #1
    str     w0, [sp, #80]
    b       gif_col
gif_row_next:
    add     w25, w25, #1
    b       gif_row
gif_ok:
    mov     w0, #0
    b       gif_ret
gif_fail:
    mov     w0, #-1
gif_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

gif_first_char:                     // w0=code -> w0=primeiro char
1:  GP      x1, gif_prefix
    ldrsh   w2, [x1, w0, uxtw #1]
    cmp     w2, #0
    b.lt    2f
    mov     w0, w2
    b       1b
2:  GP      x1, gif_suffix
    ldrb    w0, [x1, x0]
    ret

// gif_interlace_row: w0=linha na ordem do ficheiro (usa ih em
// gif_ih_tmp? recebe w1=ih) -> w0=linha destino
gif_interlace_row:
    // passagens: (inicio,passo): (0,8)(4,8)(2,4)(1,2)
    stp     x19, x20, [sp, #-32]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    // ih guardado por md_dec_gif em gif_ih
    GV      w20, gif_ih
    mov     w21, #0                 // contador
    GP      x0, gif_passes
    mov     w1, #0                  // passagem
1:  cmp     w1, #4
    b.ge    9f
    ldrb    w2, [x0, w1, uxtw]       // inicio
    add     w3, w1, #4
    ldrb    w3, [x0, w3, uxtw]      // passo
    mov     w4, w2
2:  cmp     w4, w20
    b.ge    3f
    cmp     w21, w19
    b.eq    8f
    add     w21, w21, #1
    add     w4, w4, w3
    b       2b
3:  add     w1, w1, #1
    b       1b
8:  mov     w0, w4
    b       10f
9:  mov     w0, w19
10: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// PNG: inflate + filtros; tipos 0/2/3/4/6, profundidade
// 1/2/4/8/16 (16 usa byte alto), sem interlace Adam7.
// ------------------------------------------------------------
md_dec_png:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    cmp     w0, #33
    b.lt    png_fail
    add     x21, x19, #8            // primeiro chunk
    mov     w0, #0
    SV      png_idat_len, w0
    SV      png_pal, x0
png_chunk:
    add     x0, x21, #8
    cmp     x0, x20
    b.gt    png_fail
    mov     x0, x21
    bl      md_be32
    mov     w22, w0                 // tamanho dados
    add     x23, x21, #8            // dados
    add     x0, x23, w22, uxtw
    cmp     x0, x20
    b.gt    png_fail
    add     x0, x21, #4
    GP      x1, md_cc_ihdr
    bl      md_fourcc_is
    cbnz    w0, png_ihdr
    add     x0, x21, #4
    GP      x1, md_cc_plte
    bl      md_fourcc_is
    cbnz    w0, png_plte
    add     x0, x21, #4
    GP      x1, md_cc_idat
    bl      md_fourcc_is
    cbnz    w0, png_idat
    add     x0, x21, #4
    GP      x1, md_cc_iend
    bl      md_fourcc_is
    cbnz    w0, png_decode
    b       png_next
png_ihdr:
    mov     x0, x23
    bl      md_be32
    mov     w24, w0                 // w
    add     x0, x23, #4
    bl      md_be32
    mov     w25, w0                 // h
    ldrb    w0, [x23, #8]
    SV      png_depth, w0
    ldrb    w0, [x23, #9]
    SV      png_type, w0
    ldrb    w0, [x23, #12]          // interlace
    cbnz    w0, png_fail            // Adam7 nao suportado
    mov     w0, w24
    mov     w1, w25
    bl      md_img_check
    cbnz    w0, png_fail
    b       png_next
png_plte:
    SV      png_pal, x23
    b       png_next
png_idat:
    GV      w0, png_idat_len
    add     w1, w0, w22
    movz    w2, #0
    movk    w2, #16, lsl #16
    cmp     w1, w2
    b.gt    png_fail
    GP      x0, md_scratch
    GV      w1, png_idat_len
    add     x0, x0, x1
    mov     x1, x23
    mov     x2, x22
    bl      md_memcpy
    GV      w0, png_idat_len
    add     w0, w0, w22
    SV      png_idat_len, w0
png_next:
    add     x21, x23, w22, uxtw
    add     x21, x21, #4            // CRC
    b       png_chunk
png_decode:
    GV      w0, png_idat_len
    cmp     w0, #6
    b.lt    png_fail
    // canais por tipo
    GV      w0, png_type
    cmp     w0, #0
    b.eq    1f
    cmp     w0, #3
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #4
    b.eq    3f
    cmp     w0, #6
    b.ne    png_fail
    mov     w26, #4
    b       4f
1:  mov     w26, #1
    b       4f
2:  mov     w26, #3
    b       4f
3:  mov     w26, #2
4:  SV      png_ch, w26
    // bits por pixel e bytes por linha (sem filtro)
    GV      w0, png_depth
    mul     w0, w0, w26             // bpp bits
    SV      png_bppbits, w0
    GV      w1, md_img_w
    mul     w0, w0, w1
    add     w0, w0, #7
    lsr     w0, w0, #3
    SV      png_rowbytes, w0
    // bytes por pixel p/ filtro (ceil, min 1)
    GV      w0, png_bppbits
    add     w0, w0, #7
    lsr     w0, w0, #3
    cbnz    w0, 5f
    mov     w0, #1
5:  SV      png_filtbpp, w0
    // zlib: 2 bytes cabecalho, inflate, adler ignorado
    GP      x0, md_scratch
    add     x0, x0, #2
    GV      w1, png_idat_len
    sub     w1, w1, #2
    GP      x2, md_raw_buf
    movz    w3, #0
    movk    w3, #48, lsl #16
    bl      md_inflate
    cmp     w0, #0
    b.lt    png_fail
    GV      w1, png_rowbytes
    add     w1, w1, #1
    GV      w2, md_img_h
    mul     w1, w1, w2
    cmp     w0, w1
    b.lt    png_fail
    // desfazer filtros in-place
    mov     w24, #0                 // y
png_unfilter:
    GV      w0, md_img_h
    cmp     w24, w0
    b.ge    png_convert
    GV      w0, png_rowbytes
    add     w0, w0, #1
    mul     w0, w24, w0
    GP      x21, md_raw_buf
    add     x21, x21, x0            // inicio da linha (filtro)
    ldrb    w25, [x21]
    add     x21, x21, #1            // dados
    mov     w0, #0
    str     w0, [sp, #72]           // i
png_uf_loop:
    ldr     w0, [sp, #72]
    GV      w1, png_rowbytes
    cmp     w0, w1
    b.ge    png_uf_next
    ldrb    w22, [x21, x0]          // byte filtrado
    // a = esquerda (i>=filtbpp)
    mov     w23, #0
    GV      w1, png_filtbpp
    cmp     w0, w1
    b.lt    1f
    sub     w1, w0, w1
    ldrb    w23, [x21, x1]
1:  // b = acima
    mov     w26, #0
    cbz     w24, 2f
    GV      w1, png_rowbytes
    add     w1, w1, #1
    sub     x1, x21, x1
    ldrb    w26, [x1, x0]
2:  // c = acima-esquerda
    mov     w1, #0
    str     w1, [sp, #76]
    cbz     w24, 3f
    ldr     w0, [sp, #72]
    GV      w1, png_filtbpp
    cmp     w0, w1
    b.lt    3f
    sub     w0, w0, w1
    GV      w1, png_rowbytes
    add     w1, w1, #1
    sub     x1, x21, x1
    ldrb    w1, [x1, x0]
    str     w1, [sp, #76]
3:  cmp     w25, #0
    b.eq    png_uf_store
    cmp     w25, #1
    b.eq    png_uf_sub
    cmp     w25, #2
    b.eq    png_uf_up
    cmp     w25, #3
    b.eq    png_uf_avg
    cmp     w25, #4
    b.ne    png_fail
    // Paeth
    add     w0, w23, w26
    ldr     w1, [sp, #76]
    sub     w0, w0, w1              // p = a+b-c
    str     w0, [sp, #80]
    sub     w0, w0, w23
    cmp     w0, #0
    b.ge    4f
    neg     w0, w0
4:  str     w0, [sp, #84]           // pa
    ldr     w0, [sp, #80]
    sub     w0, w0, w26
    cmp     w0, #0
    b.ge    5f
    neg     w0, w0
5:  str     w0, [sp, #88]           // pb
    ldr     w0, [sp, #80]
    ldr     w1, [sp, #76]
    sub     w0, w0, w1
    cmp     w0, #0
    b.ge    6f
    neg     w0, w0
6:  // pc em w0; escolher preditor
    ldr     w1, [sp, #84]
    ldr     w2, [sp, #88]
    cmp     w1, w2
    b.gt    7f
    cmp     w1, w0
    b.gt    8f
    add     w22, w22, w23
    b       png_uf_store
7:  cmp     w2, w0
    b.gt    8f
    add     w22, w22, w26
    b       png_uf_store
8:  ldr     w1, [sp, #76]
    add     w22, w22, w1
    b       png_uf_store
png_uf_sub:
    add     w22, w22, w23
    b       png_uf_store
png_uf_up:
    add     w22, w22, w26
    b       png_uf_store
png_uf_avg:
    add     w0, w23, w26
    lsr     w0, w0, #1
    add     w22, w22, w0
png_uf_store:
    ldr     w0, [sp, #72]
    strb    w22, [x21, x0]
    add     w0, w0, #1
    str     w0, [sp, #72]
    b       png_uf_loop
png_uf_next:
    add     w24, w24, #1
    b       png_unfilter
png_convert:
    mov     w24, #0                 // y
png_cv_row:
    GV      w0, md_img_h
    cmp     w24, w0
    b.ge    png_ok
    GV      w0, png_rowbytes
    add     w0, w0, #1
    mul     w0, w24, w0
    GP      x21, md_raw_buf
    add     x21, x21, x0
    add     x21, x21, #1            // dados da linha
    mov     w0, #0
    str     w0, [sp, #72]           // x
png_cv_col:
    ldr     w0, [sp, #72]
    GV      w1, md_img_w
    cmp     w0, w1
    b.ge    png_cv_next
    SV      png_cur_x, w0
    // extrair amostras do pixel: png_sample(canal) -> w0
    mov     w0, #0
    bl      png_sample
    str     w0, [sp, #76]           // s0
    GV      w0, png_ch
    cmp     w0, #2
    b.lt    png_cv_one
    mov     w0, #1
    bl      png_sample
    str     w0, [sp, #80]
    GV      w0, png_ch
    cmp     w0, #3
    b.lt    png_cv_two
    mov     w0, #2
    bl      png_sample
    mov     w2, w0
    ldr     w1, [sp, #80]
    ldr     w0, [sp, #76]
    bl      md_rgb
    b       png_cv_store
png_cv_two:
    // cinzento+alpha: alpha ignorado (fundo branco nao mistura)
    ldr     w0, [sp, #76]
    mov     w1, w0
    mov     w2, w0
    bl      md_rgb
    b       png_cv_store
png_cv_one:
    GV      w0, png_type
    cmp     w0, #3
    b.ne    1f
    GV      x1, png_pal
    cbz     x1, png_fail
    ldr     w0, [sp, #76]
    mov     w2, #3
    mul     w0, w0, w2
    add     x1, x1, x0
    ldrb    w0, [x1]
    ldrb    w1, [x1, #1]
    ldrb    w2, [x1, #2]
    bl      md_rgb
    b       png_cv_store
1:  ldr     w0, [sp, #76]
    mov     w1, w0
    mov     w2, w0
    bl      md_rgb
png_cv_store:
    mov     w2, w0
    ldr     w0, [sp, #72]
    mov     w1, w24
    bl      md_img_px
    ldr     w0, [sp, #72]
    add     w0, w0, #1
    str     w0, [sp, #72]
    b       png_cv_col
png_cv_next:
    add     w24, w24, #1
    b       png_cv_row
png_ok:
    mov     w0, #0
    b       png_ret
png_fail:
    mov     w0, #-1
png_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// png_sample: w0=canal; usa x21=linha, [sp+72] do chamador NAO
// acessivel: x guardado em png_cur_x por png_convert via
// registo? -> convencao: chamador poe x em png_cur_x antes.
// (png_convert atualizado abaixo por macro de conveniencia)
png_sample:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    GV      w0, png_cur_x
    GV      w1, png_bppbits
    mul     w0, w0, w1              // bit offset do pixel
    GV      w1, png_depth
    mul     w1, w19, w1
    add     w0, w0, w1              // bit offset da amostra
    lsr     w1, w0, #3              // byte
    and     w2, w0, #7              // bit no byte
    GV      w3, png_depth
    cmp     w3, #8
    b.eq    1f
    cmp     w3, #16
    b.eq    2f
    // 1/2/4 bits: extrair e escalar p/ 0..255
    ldrb    w0, [x21, x1]
    mov     w4, #8
    sub     w4, w4, w2
    sub     w4, w4, w3
    lsr     w0, w0, w4
    mov     w4, #1
    lsl     w4, w4, w3
    sub     w4, w4, #1
    and     w0, w0, w4
    // escalar: v*255/(2^depth-1); paleta NAO escala
    GV      w1, png_type
    cmp     w1, #3
    b.eq    9f
    mov     w1, #255
    mul     w0, w0, w1
    udiv    w0, w0, w4
    b       9f
1:  ldrb    w0, [x21, x1]
    b       9f
2:  ldrb    w0, [x21, x1]          // byte alto
9:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// JPEG baseline (SOF0): Huffman, 1/3 componentes, amostragem
// ate 4x2 (4:4:4/4:2:2/4:2:0/4:1:1), restart markers.
// Progressivo (SOF2) e aritmetico: recusados com erro claro.
// Planos de componentes em md_raw_buf: 3 x 786432 bytes.
// ------------------------------------------------------------
jpg_bits:                           // w0=n -> w0=valor (MSB 1o)
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cbz     w19, 9f
1:  GV      w0, jpg_bitcnt
    cmp     w0, w19
    b.ge    2f
    GV      x0, jpg_ptr
    GV      x1, jpg_end
    cmp     x0, x1
    b.ge    3f
    ldrb    w2, [x0], #1
    cmp     w2, #0xFF
    b.ne    4f
    cmp     x0, x1
    b.ge    3f
    ldrb    w3, [x0]
    cbz     w3, 5f                  // FF00 = FF de dados
    // marcador dentro do scan: nao consumir; bits de enchimento
    sub     x0, x0, #1
    SV      jpg_ptr, x0
    mov     w2, #0xFF
    b       4f
5:  add     x0, x0, #1              // saltar o 00
    mov     w2, #0xFF
4:  SV      jpg_ptr, x0
    GV      x0, jpg_bitbuf
    lsl     x0, x0, #8
    orr     x0, x0, x2
    SV      jpg_bitbuf, x0
    GV      w0, jpg_bitcnt
    add     w0, w0, #8
    SV      jpg_bitcnt, w0
    b       1b
3:  GV      x0, jpg_bitbuf
    lsl     x0, x0, #8
    orr     x0, x0, #0xFF
    SV      jpg_bitbuf, x0
    GV      w0, jpg_bitcnt
    add     w0, w0, #8
    SV      jpg_bitcnt, w0
    b       1b
2:  GV      w0, jpg_bitcnt
    sub     w0, w0, w19
    SV      jpg_bitcnt, w0
    GV      x1, jpg_bitbuf
    GV      w2, jpg_bitcnt
    lsr     x0, x1, x2
    mov     x1, #1
    lsl     x1, x1, x19
    sub     x1, x1, #1
    and     w0, w0, w1
    ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// jpg_huff: x0=tabela (counts 16 words + symbols hwords) -> w0
jpg_huff:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     w21, #0                 // code
    mov     w22, #0                 // first
    mov     w23, #0                 // index
    mov     w0, #1
    str     w0, [sp, #48]
1:  ldr     w0, [sp, #48]
    cmp     w0, #16
    b.gt    9f
    mov     w0, #1
    bl      jpg_bits
    lsl     w21, w21, #1
    orr     w21, w21, w0
    ldr     w0, [sp, #48]
    ldr     w1, [x19, w0, uxtw #2]
    sub     w2, w21, w1
    cmp     w2, w22
    b.lt    8f
    add     w23, w23, w1
    add     w22, w22, w1
    lsl     w22, w22, #1
    ldr     w0, [sp, #48]
    add     w0, w0, #1
    str     w0, [sp, #48]
    b       1b
8:  sub     w0, w23, w22
    add     w0, w0, w21
    add     x1, x19, #64
    ldrh    w0, [x1, w0, uxtw #1]
    b       10f
9:  mov     w0, #-1
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// jpg_receive_extend: w0=n bits -> w0=valor com sinal
jpg_receive_extend:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cbz     w19, 9f
    bl      jpg_bits
    mov     w1, #1
    sub     w2, w19, #1
    lsl     w1, w1, w2              // 2^(n-1)
    cmp     w0, w1
    b.ge    8f
    mov     w1, #1
    lsl     w1, w1, w19
    sub     w1, w1, #1
    sub     w0, w0, w1              // v - (2^n-1)
8:  ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// jpg_idct_block: x0=coef[64] words (dequantizados, ordem
// natural) -> escreve 8x8 bytes+128 em jpg_block_out
jpg_idct_block:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    // passagem linhas: tmp[y][x] = sum_u in[y][u]*T[x][u] >> 12
    mov     w20, #0                 // y
1:  cmp     w20, #8
    b.ge    5f
    mov     w21, #0                 // x
2:  cmp     w21, #8
    b.ge    4f
    mov     w22, #0                 // soma
    mov     w23, #0                 // u
3:  cmp     w23, #8
    b.ge    6f
    lsl     w0, w20, #3
    add     w0, w0, w23
    ldr     w0, [x19, w0, uxtw #2]
    lsl     w1, w21, #3
    add     w1, w1, w23
    GP      x2, jpg_idct_table
    ldrsh   w1, [x2, w1, uxtw #1]
    mul     w0, w0, w1
    add     w22, w22, w0
    add     w23, w23, #1
    b       3b
6:  add     w22, w22, #2048
    asr     w22, w22, #12
    lsl     w0, w20, #3
    add     w0, w0, w21
    GP      x1, jpg_tmp
    str     w22, [x1, w0, uxtw #2]
    add     w21, w21, #1
    b       2b
4:  add     w20, w20, #1
    b       1b
5:  // passagem colunas: out[y][x] = sum_v tmp[v][x]*T[y][v]>>12 +128
    mov     w20, #0                 // y
7:  cmp     w20, #8
    b.ge    11f
    mov     w21, #0                 // x
8:  cmp     w21, #8
    b.ge    10f
    mov     w22, #0
    mov     w23, #0                 // v
9:  cmp     w23, #8
    b.ge    12f
    lsl     w0, w23, #3
    add     w0, w0, w21
    GP      x1, jpg_tmp
    ldr     w0, [x1, w0, uxtw #2]
    lsl     w1, w20, #3
    add     w1, w1, w23
    GP      x2, jpg_idct_table
    ldrsh   w1, [x2, w1, uxtw #1]
    mul     w0, w0, w1
    add     w22, w22, w0
    add     w23, w23, #1
    b       9b
12: add     w22, w22, #2048
    asr     w22, w22, #12
    add     w22, w22, #128
    cmp     w22, #0
    b.ge    13f
    mov     w22, #0
13: cmp     w22, #255
    b.le    14f
    mov     w22, #255
14: lsl     w0, w20, #3
    add     w0, w0, w21
    GP      x1, jpg_block_out
    strb    w22, [x1, x0]
    add     w21, w21, #1
    b       8b
10: add     w20, w20, #1
    b       7b
11: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// jpg_decode_block: w0=componente -> coef em jpg_coef, DC em
// jpg_dc[comp]; -> w0=0 ok
jpg_decode_block:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    GP      x0, jpg_coef
    mov     w1, #0
    mov     x2, #256
    bl      md_memset
    // tabela DC: jpg_comp_dc[comp] (0/1) -> jpg_huff_dc0/1
    GP      x0, jpg_comp_dc
    ldrb    w0, [x0, x19]
    GP      x1, jpg_huff_dc0
    mov     w2, #576
    mul     w0, w0, w2
    add     x0, x1, x0
    bl      jpg_huff
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #15
    b.gt    9f
    bl      jpg_receive_extend
    GP      x1, jpg_dc
    ldr     w2, [x1, w19, uxtw #2]
    add     w2, w2, w0
    str     w2, [x1, w19, uxtw #2]
    // coef[0] = dc * qt[0]
    GP      x1, jpg_comp_qt
    ldrb    w1, [x1, x19]
    GP      x3, jpg_qt
    lsl     w1, w1, #6
    add     x3, x3, x1              // qt da componente (bytes)
    str     x3, [sp, #40]
    ldrb    w1, [x3]
    mul     w2, w2, w1
    GP      x1, jpg_coef
    str     w2, [x1]
    mov     w20, #1                 // k (zigzag)
jpg_ac_loop:
    cmp     w20, #64
    b.ge    8f
    GP      x0, jpg_comp_ac
    ldrb    w0, [x0, x19]
    GP      x1, jpg_huff_ac0
    mov     w2, #576
    mul     w0, w0, w2
    add     x0, x1, x0
    bl      jpg_huff
    cmp     w0, #0
    b.lt    9f
    cbz     w0, 8f                  // EOB
    lsr     w21, w0, #4             // run
    and     w22, w0, #15            // size
    cmp     w0, #0xF0
    b.ne    1f
    add     w20, w20, #16           // ZRL
    b       jpg_ac_loop
1:  add     w20, w20, w21
    cmp     w20, #64
    b.ge    9f
    mov     w0, w22
    bl      jpg_receive_extend
    GP      x1, jpg_zigzag
    ldrb    w1, [x1, x20]           // posicao natural
    ldr     x3, [sp, #40]
    ldrb    w2, [x3, x20]           // qt em ordem zigzag do ficheiro
    mul     w0, w0, w2
    GP      x2, jpg_coef
    str     w0, [x2, w1, uxtw #2]
    add     w20, w20, #1
    b       jpg_ac_loop
8:  mov     w0, #0
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

md_dec_jpeg:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GV      x19, md_dec_src
    cbnz    x19, 1f
    GP      x19, md_file_buf
    GV      w0, md_file_len
    b       2f
1:  GV      w0, md_dec_len
2:  add     x20, x19, w0, uxtw      // end
    cmp     w0, #4
    b.lt    jpg_fail
    mov     w0, #0
    SV      jpg_ncomp, w0
    SV      jpg_restart, w0
    SV      jpg_scan_ptr, x0
    add     x21, x19, #2            // apos SOI
jpg_marker:
    // encontrar FF xx (saltar enchimento)
1:  cmp     x21, x20
    b.ge    jpg_fail
    ldrb    w0, [x21], #1
    cmp     w0, #0xFF
    b.ne    1b
2:  cmp     x21, x20
    b.ge    jpg_fail
    ldrb    w22, [x21], #1
    cmp     w22, #0xFF
    b.eq    2b
    cbz     w22, jpg_marker
    cmp     w22, #0xD8
    b.eq    jpg_marker
    cmp     w22, #0xD9
    b.eq    jpg_fail                // EOI sem scan
    cmp     w22, #0x01
    b.eq    jpg_marker
    cmp     w22, #0xD0
    b.lt    3f
    cmp     w22, #0xD7
    b.le    jpg_marker
3:  // segmento com tamanho
    add     x0, x21, #2
    cmp     x0, x20
    b.gt    jpg_fail
    mov     x0, x21
    bl      md_be16
    mov     w23, w0                 // tamanho incl. 2 bytes
    cmp     w23, #2
    b.lt    jpg_fail
    add     x24, x21, #2            // dados
    sub     w25, w23, #2            // tamanho dados
    add     x0, x24, w25, uxtw
    cmp     x0, x20
    b.gt    jpg_fail
    cmp     w22, #0xDB
    b.eq    jpg_dqt
    cmp     w22, #0xC4
    b.eq    jpg_dht
    cmp     w22, #0xC0
    b.eq    jpg_sof
    cmp     w22, #0xC1
    b.eq    jpg_sof
    cmp     w22, #0xC2
    b.eq    jpg_prog
    cmp     w22, #0xDD
    b.eq    jpg_dri
    cmp     w22, #0xDA
    b.eq    jpg_sos
    // outros (APPn, COM, DNL...): saltar
    add     x21, x24, w25, uxtw
    b       jpg_marker
jpg_prog:
    GP      x0, md_str_jpegprog
    bl      md_set_status
    b       jpg_fail
jpg_dri:
    mov     x0, x24
    bl      md_be16
    SV      jpg_restart, w0
    add     x21, x24, w25, uxtw
    b       jpg_marker
jpg_dqt:
    mov     w26, #0                 // offset
1:  cmp     w26, w25
    b.ge    2f
    add     x0, x24, w26, uxtw
    ldrb    w0, [x0]
    lsr     w1, w0, #4              // precisao
    and     w0, w0, #15             // id
    cmp     w0, #3
    b.gt    jpg_fail
    GP      x2, jpg_qt
    lsl     w3, w0, #6
    add     x2, x2, x3
    add     w26, w26, #1
    cbz     w1, 3f
    // 16-bit: guardar byte alto (aprox. documentada)
    mov     w1, #0
4:  cmp     w1, #64
    b.ge    1b
    add     x0, x24, w26, uxtw
    ldrb    w0, [x0]
    strb    w0, [x2, x1]
    add     w26, w26, #2
    add     w1, w1, #1
    b       4b
3:  mov     x0, x2
    add     x1, x24, w26, uxtw
    mov     x2, #64
    str     w26, [sp, #72]
    bl      md_memcpy
    ldr     w26, [sp, #72]
    add     w26, w26, #64
    b       1b
2:  add     x21, x24, w25, uxtw
    b       jpg_marker
jpg_dht:
    mov     w26, #0
1:  cmp     w26, w25
    b.ge    2f
    add     x0, x24, w26, uxtw
    ldrb    w0, [x0]
    lsr     w1, w0, #4              // classe 0=DC 1=AC
    and     w0, w0, #15             // id
    cmp     w0, #1
    b.gt    jpg_fail
    cmp     w1, #1
    b.gt    jpg_fail
    // destino: dc0/dc1/ac0/ac1, cada 576 bytes
    GP      x2, jpg_huff_dc0
    mov     w3, #576
    mul     w3, w1, w3
    lsl     w3, w3, #1              // classe*1152
    add     x2, x2, x3
    mov     w3, #576
    mul     w0, w0, w3
    add     x2, x2, x0              // tabela destino
    add     w26, w26, #1
    // counts: 16 bytes -> words counts[1..16]
    str     wzr, [x2]
    mov     w1, #0
    str     w1, [sp, #72]           // total simbolos
3:  cmp     w1, #16
    b.ge    4f
    add     x0, x24, w26, uxtw
    ldrb    w0, [x0, x1]
    add     w3, w1, #1
    str     w0, [x2, w3, uxtw #2]
    ldr     w3, [sp, #72]
    add     w3, w3, w0
    str     w3, [sp, #72]
    add     w1, w1, #1
    b       3b
4:  add     w26, w26, #16
    ldr     w1, [sp, #72]
    cmp     w1, #256
    b.gt    jpg_fail
    // symbols (hwords) a partir dos bytes
    mov     w3, #0
5:  cmp     w3, w1
    b.ge    6f
    add     x0, x24, w26, uxtw
    ldrb    w0, [x0, x3]
    add     x4, x2, #64
    strh    w0, [x4, w3, uxtw #1]
    add     w3, w3, #1
    b       5b
6:  add     w26, w26, w1
    b       1b
2:  add     x21, x24, w25, uxtw
    b       jpg_marker
jpg_sof:
    ldrb    w0, [x24]               // precisao
    cmp     w0, #8
    b.ne    jpg_fail
    add     x0, x24, #1
    bl      md_be16
    mov     w1, w0                  // h
    add     x0, x24, #3
    str     w1, [sp, #72]
    bl      md_be16                 // w
    ldr     w1, [sp, #72]
    bl      md_img_check
    cbnz    w0, jpg_fail
    ldrb    w0, [x24, #5]
    SV      jpg_ncomp, w0
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #3
    b.ne    jpg_fail
1:  mov     w26, #0                 // comp
    mov     w0, #1
    SV      jpg_hmax, w0
    SV      jpg_vmax, w0
2:  GV      w0, jpg_ncomp
    cmp     w26, w0
    b.ge    3f
    mov     w0, #3
    mul     w0, w26, w0
    add     x0, x24, x0
    add     x0, x0, #6
    ldrb    w1, [x0]                // id
    GP      x2, jpg_comp_id
    strb    w1, [x2, x26]
    ldrb    w1, [x0, #1]            // amostragem HV
    lsr     w2, w1, #4
    and     w1, w1, #15
    GP      x3, jpg_comp_h
    strb    w2, [x3, x26]
    GP      x3, jpg_comp_v
    strb    w1, [x3, x26]
    ldrb    w1, [x0, #2]
    GP      x3, jpg_comp_qt
    strb    w1, [x3, x26]
    GV      w1, jpg_hmax
    cmp     w2, w1
    b.le    4f
    SV      jpg_hmax, w2
4:  GP      x3, jpg_comp_v
    ldrb    w1, [x3, x26]
    GV      w2, jpg_vmax
    cmp     w1, w2
    b.le    5f
    SV      jpg_vmax, w1
5:  add     w26, w26, #1
    b       2b
3:  add     x21, x24, w25, uxtw
    b       jpg_marker
jpg_sos:
    ldrb    w0, [x24]               // n comp no scan
    GV      w1, jpg_ncomp
    cmp     w0, w1
    b.ne    jpg_fail
    mov     w26, #0
1:  GV      w0, jpg_ncomp
    cmp     w26, w0
    b.ge    2f
    lsl     w0, w26, #1
    add     x0, x24, x0
    ldrb    w1, [x0, #1]            // id
    ldrb    w2, [x0, #2]            // tabelas DC/AC
    // encontrar componente com este id
    mov     w3, #0
3:  GV      w0, jpg_ncomp
    cmp     w3, w0
    b.ge    jpg_fail
    GP      x4, jpg_comp_id
    ldrb    w4, [x4, x3]
    cmp     w4, w1
    b.eq    4f
    add     w3, w3, #1
    b       3b
4:  lsr     w4, w2, #4
    GP      x5, jpg_comp_dc
    strb    w4, [x5, x3]
    and     w4, w2, #15
    GP      x5, jpg_comp_ac
    strb    w4, [x5, x3]
    add     w26, w26, #1
    b       1b
2:  add     x21, x24, w25, uxtw     // inicio dados entropy
    b       jpg_decode_scan
jpg_decode_scan:
    SV      jpg_ptr, x21
    SV      jpg_end, x20
    mov     x0, #0
    SV      jpg_bitbuf, x0
    SV      jpg_bitcnt, w0
    GP      x0, jpg_dc
    mov     w1, #0
    mov     x2, #12
    bl      md_memset
    // geometria MCU
    GV      w0, jpg_hmax
    lsl     w0, w0, #3              // largura MCU px
    GV      w1, md_img_w
    add     w1, w1, w0
    sub     w1, w1, #1
    udiv    w1, w1, w0
    SV      jpg_mcus_x, w1
    GV      w0, jpg_vmax
    lsl     w0, w0, #3
    GV      w1, md_img_h
    add     w1, w1, w0
    sub     w1, w1, #1
    udiv    w1, w1, w0
    SV      jpg_mcus_y, w1
    // stride de cada plano = mcus_x*h_i*8
    mov     w26, #0
1:  GV      w0, jpg_ncomp
    cmp     w26, w0
    b.ge    2f
    GP      x0, jpg_comp_h
    ldrb    w0, [x0, x26]
    GV      w1, jpg_mcus_x
    mul     w0, w0, w1
    lsl     w0, w0, #3
    GP      x1, jpg_stride
    str     w0, [x1, w26, uxtw #2]
    add     w26, w26, #1
    b       1b
2:  mov     w0, #0
    str     w0, [sp, #72]           // mcu contador p/ restart
    mov     w24, #0                 // my
jpg_mcu_y:
    GV      w0, jpg_mcus_y
    cmp     w24, w0
    b.ge    jpg_to_rgb
    mov     w25, #0                 // mx
jpg_mcu_x:
    GV      w0, jpg_mcus_x
    cmp     w25, w0
    b.ge    jpg_mcu_y_next
    // restart?
    GV      w0, jpg_restart
    cbz     w0, jpg_mcu_comps
    ldr     w1, [sp, #72]
    cbz     w1, jpg_mcu_comps
    udiv    w2, w1, w0
    msub    w2, w2, w0, w1
    cbnz    w2, jpg_mcu_comps
    // alinhar bits e saltar marcador RSTn
    mov     w0, #0
    SV      jpg_bitcnt, w0
    SV      jpg_bitbuf, x0
    GV      x0, jpg_ptr
1:  GV      x1, jpg_end
    cmp     x0, x1
    b.ge    jpg_mcu_comps
    ldrb    w1, [x0], #1
    cmp     w1, #0xFF
    b.ne    1b
    ldrb    w1, [x0]
    cmp     w1, #0xD0
    b.lt    1b
    cmp     w1, #0xD7
    b.gt    1b
    add     x0, x0, #1
    SV      jpg_ptr, x0
    GP      x0, jpg_dc
    mov     w1, #0
    mov     x2, #12
    bl      md_memset
jpg_mcu_comps:
    mov     w26, #0                 // comp
jpg_comp_loop:
    GV      w0, jpg_ncomp
    cmp     w26, w0
    b.ge    jpg_mcu_next
    GP      x0, jpg_comp_v
    ldrb    w0, [x0, x26]
    str     w0, [sp, #76]           // v_i
    mov     w0, #0
    str     w0, [sp, #80]           // by
jpg_by:
    ldr     w0, [sp, #80]
    ldr     w1, [sp, #76]
    cmp     w0, w1
    b.ge    jpg_comp_next
    GP      x0, jpg_comp_h
    ldrb    w0, [x0, x26]
    str     w0, [sp, #84]           // h_i
    mov     w0, #0
    str     w0, [sp, #88]           // bx
jpg_bx:
    ldr     w0, [sp, #88]
    ldr     w1, [sp, #84]
    cmp     w0, w1
    b.ge    jpg_by_next
    mov     w0, w26
    bl      jpg_decode_block
    cbnz    w0, jpg_fail
    GP      x0, jpg_coef
    bl      jpg_idct_block
    // copiar bloco p/ plano: base=raw+comp*786432
    GP      x0, md_raw_buf
    mov     w1, #786432
    mul     w1, w26, w1
    add     x0, x0, x1              // plano
    GP      x1, jpg_stride
    ldr     w1, [x1, w26, uxtw #2]
    // px = (mx*h_i+bx)*8 ; py=(my*v_i+by)*8
    ldr     w2, [sp, #84]
    mul     w2, w25, w2
    ldr     w3, [sp, #88]
    add     w2, w2, w3
    lsl     w2, w2, #3              // px
    ldr     w3, [sp, #76]
    mul     w3, w24, w3
    ldr     w4, [sp, #80]
    add     w3, w3, w4
    lsl     w3, w3, #3              // py
    mov     w4, #0                  // linha
1:  cmp     w4, #8
    b.ge    2f
    add     w5, w3, w4
    mul     w5, w5, w1
    add     w5, w5, w2
    add     x5, x0, x5              // destino
    GP      x6, jpg_block_out
    lsl     w7, w4, #3
    add     x6, x6, x7
    mov     w7, #0
3:  cmp     w7, #8
    b.ge    4f
    ldrb    w8, [x6, x7]
    strb    w8, [x5, x7]
    add     w7, w7, #1
    b       3b
4:  add     w4, w4, #1
    b       1b
2:  ldr     w0, [sp, #88]
    add     w0, w0, #1
    str     w0, [sp, #88]
    b       jpg_bx
jpg_by_next:
    ldr     w0, [sp, #80]
    add     w0, w0, #1
    str     w0, [sp, #80]
    b       jpg_by
jpg_comp_next:
    add     w26, w26, #1
    b       jpg_comp_loop
jpg_mcu_next:
    ldr     w0, [sp, #72]
    add     w0, w0, #1
    str     w0, [sp, #72]
    add     w25, w25, #1
    b       jpg_mcu_x
jpg_mcu_y_next:
    add     w24, w24, #1
    b       jpg_mcu_y
jpg_to_rgb:
    mov     w24, #0                 // y
1:  GV      w0, md_img_h
    cmp     w24, w0
    b.ge    jpg_ok
    mov     w25, #0                 // x
2:  GV      w0, md_img_w
    cmp     w25, w0
    b.ge    3f
    // amostra comp0
    mov     w0, #0
    mov     w1, w25
    mov     w2, w24
    bl      jpg_sample
    str     w0, [sp, #72]           // Y
    GV      w0, jpg_ncomp
    cmp     w0, #1
    b.eq    4f
    mov     w0, #1
    mov     w1, w25
    mov     w2, w24
    bl      jpg_sample
    str     w0, [sp, #76]           // Cb
    mov     w0, #2
    mov     w1, w25
    mov     w2, w24
    bl      jpg_sample
    mov     w26, w0                 // Cr
    // YCbCr -> RGB (BT.601 inteiro x256)
    ldr     w0, [sp, #72]
    lsl     w0, w0, #8              // Y*256
    sub     w1, w26, #128
    mov     w2, #359
    mul     w1, w1, w2
    add     w1, w0, w1
    asr     w1, w1, #8              // R
    str     w1, [sp, #80]
    ldr     w1, [sp, #76]
    sub     w1, w1, #128
    mov     w2, #88
    mul     w1, w1, w2
    sub     w2, w26, #128
    mov     w3, #183
    mul     w2, w2, w3
    add     w1, w1, w2
    sub     w1, w0, w1
    asr     w1, w1, #8              // G
    str     w1, [sp, #84]
    ldr     w1, [sp, #76]
    sub     w1, w1, #128
    movz    w2, #454
    mul     w1, w1, w2
    add     w1, w0, w1
    asr     w2, w1, #8              // B
    ldr     w1, [sp, #84]
    ldr     w0, [sp, #80]
    bl      md_rgb
    b       5f
4:  ldr     w0, [sp, #72]
    mov     w1, w0
    mov     w2, w0
    bl      md_rgb
5:  mov     w2, w0
    mov     w0, w25
    mov     w1, w24
    bl      md_img_px
    add     w25, w25, #1
    b       2b
3:  add     w24, w24, #1
    b       1b
jpg_ok:
    mov     w0, #0
    b       jpg_ret
jpg_fail:
    mov     w0, #-1
jpg_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// jpg_sample: w0=comp w1=x w2=y -> w0=valor plano (nearest)
jpg_sample:
    GP      x3, jpg_comp_h
    ldrb    w3, [x3, x0]
    GV      w4, jpg_hmax
    mul     w1, w1, w3
    udiv    w1, w1, w4              // sx
    GP      x3, jpg_comp_v
    ldrb    w3, [x3, x0]
    GV      w4, jpg_vmax
    mul     w2, w2, w3
    udiv    w2, w2, w4              // sy
    GP      x3, jpg_stride
    ldr     w3, [x3, w0, uxtw #2]
    mul     w2, w2, w3
    add     w2, w2, w1
    GP      x3, md_raw_buf
    mov     w4, #786432
    mul     w4, w0, w4
    add     x3, x3, x4
    ldrb    w0, [x3, x2]
    ret

// ------------------------------------------------------------
// PSD subconjunto: composto achatado, 8bit, RGB/cinzento,
// compressao 0 (raw) ou 1 (RLE PackBits por linha/canal).
// ------------------------------------------------------------
md_dec_psd:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    cmp     w0, #26
    b.lt    psd_fail
    add     x0, x19, #12
    bl      md_be16
    mov     w21, w0                 // canais
    add     x0, x19, #14
    bl      md_be32
    mov     w22, w0                 // h
    add     x0, x19, #18
    bl      md_be32
    mov     w23, w0                 // w
    add     x0, x19, #22
    bl      md_be16
    cmp     w0, #8
    b.ne    psd_fail                // so 8bit
    add     x0, x19, #24
    bl      md_be16
    cmp     w0, #3
    b.eq    1f
    cmp     w0, #1
    b.ne    psd_fail
1:  mov     w0, w23
    mov     w1, w22
    bl      md_img_check
    cbnz    w0, psd_fail
    cmp     w21, #1
    b.lt    psd_fail
    cmp     w21, #4
    b.gt    psd_fail
    // saltar 3 seccoes com tamanho BE32
    add     x24, x19, #26
    mov     w25, #3
2:  add     x0, x24, #4
    cmp     x0, x20
    b.gt    psd_fail
    mov     x0, x24
    bl      md_be32
    add     x24, x24, #4
    add     x24, x24, x0
    cmp     x24, x20
    b.gt    psd_fail
    subs    w25, w25, #1
    b.ne    2b
    mov     x0, x24
    bl      md_be16
    mov     w25, w0                 // compressao
    add     x24, x24, #2
    cmp     w25, #1
    b.gt    psd_fail
    cbz     w25, psd_raw
    // RLE: contagens u16 BE por linha de cada canal
    mul     w0, w22, w21
    lsl     w0, w0, #1
    add     x24, x24, x0            // inicio dados RLE
    cmp     x24, x20
    b.gt    psd_fail
    // descodificar canal a canal p/ planos raw (786432 cada)
    mov     w26, #0                 // canal
psd_rle_ch:
    cmp     w26, w21
    b.ge    psd_compose
    cmp     w26, #3
    b.ge    psd_compose             // alfa ignorado
    GP      x0, md_raw_buf
    mov     w1, #786432
    mul     w1, w26, w1
    add     x0, x0, x1
    str     x0, [sp, #72]           // destino plano
    mul     w0, w23, w22
    str     w0, [sp, #80]           // total bytes canal
    mov     w0, #0
    str     w0, [sp, #84]           // produzidos
psd_rle_loop:
    ldr     w0, [sp, #84]
    ldr     w1, [sp, #80]
    cmp     w0, w1
    b.ge    psd_rle_next
    cmp     x24, x20
    b.ge    psd_fail
    ldrsb   w0, [x24], #1           // n com sinal
    cmp     w0, #-128
    b.eq    psd_rle_loop            // nop
    cmp     w0, #0
    b.lt    psd_rle_rep
    add     w0, w0, #1              // copiar n+1 literais
    str     w0, [sp, #88]
1:  ldr     w0, [sp, #88]
    cbz     w0, psd_rle_loop
    ldrb    w0, [x24], #1
    ldr     x1, [sp, #72]
    ldr     w2, [sp, #84]
    strb    w0, [x1, x2]
    add     w2, w2, #1
    str     w2, [sp, #84]
    ldr     w0, [sp, #88]
    sub     w0, w0, #1
    str     w0, [sp, #88]
    b       1b
psd_rle_rep:
    neg     w0, w0
    add     w0, w0, #1              // repetir -n+1 vezes
    str     w0, [sp, #88]
    ldrb    w0, [x24], #1
    str     w0, [sp, #92]
1:  ldr     w0, [sp, #88]
    cbz     w0, psd_rle_loop
    ldr     x1, [sp, #72]
    ldr     w2, [sp, #84]
    ldr     w0, [sp, #92]
    strb    w0, [x1, x2]
    add     w2, w2, #1
    str     w2, [sp, #84]
    ldr     w0, [sp, #88]
    sub     w0, w0, #1
    str     w0, [sp, #88]
    b       1b
psd_rle_next:
    add     w26, w26, #1
    b       psd_rle_ch
psd_raw:
    mov     w26, #0
1:  cmp     w26, w21
    b.ge    psd_compose
    cmp     w26, #3
    b.ge    psd_compose
    mul     w0, w23, w22
    GP      x1, md_raw_buf
    mov     w2, #786432
    mul     w2, w26, w2
    add     x1, x1, x2
    // memcpy(dst=x1,src=x24,len=w0)
    mov     x2, x0
    mov     x0, x1
    mov     x1, x24
    str     w2, [sp, #72]
    bl      md_memcpy
    ldr     w0, [sp, #72]
    add     x24, x24, x0
    add     w26, w26, #1
    b       1b
psd_compose:
    mov     w24, #0                 // y
1:  cmp     w24, w22
    b.ge    psd_ok
    mov     w25, #0                 // x
2:  cmp     w25, w23
    b.ge    3f
    mul     w0, w24, w23
    add     w0, w0, w25             // indice
    str     w0, [sp, #72]
    GP      x1, md_raw_buf
    ldrb    w0, [x1, x0]
    cmp     w21, #3
    b.lt    4f
    ldr     w2, [sp, #72]
    movz    w3, #0
    movk    w3, #12, lsl #16
    add     w2, w2, w3
    ldrb    w4, [x1, x2]
    add     w2, w2, w3
    ldrb    w2, [x1, x2]
    mov     w1, w4
    bl      md_rgb
    b       5f
4:  mov     w1, w0
    mov     w2, w0
    bl      md_rgb
5:  mov     w2, w0
    mov     w0, w25
    mov     w1, w24
    bl      md_img_px
    add     w25, w25, #1
    b       2b
3:  add     w24, w24, #1
    b       1b
psd_ok:
    mov     w0, #0
    b       psd_ret
psd_fail:
    mov     w0, #-1
psd_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ------------------------------------------------------------
// SVG subconjunto: rect/circle/ellipse/line/text, fill/stroke
// (#rgb/#rrggbb/nomes), viewBox. Sem path/gradientes/transform.
// ------------------------------------------------------------
// svg_attr: x0=inicio tag x1=fim tag x2=nome -> x0=ptr valor
// (dentro das aspas) ou 0. Procura nome= com fronteira.
svg_attr:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    mov     x0, x21
    bl      md_strlen
    mov     w22, w0                 // len nome
    mov     x23, x19
svg_attr_loop:
    add     x0, x23, w22, uxtw
    cmp     x0, x20
    b.ge    svg_attr_none
    // fronteira antes: espaco
    ldrb    w0, [x23]
    cmp     w0, #' '
    b.ne    svg_attr_next
    add     x23, x23, #1
    // comparar nome
    mov     w0, #0
1:  cmp     w0, w22
    b.ge    2f
    ldrb    w1, [x23, x0]
    ldrb    w2, [x21, x0]
    cmp     w1, w2
    b.ne    svg_attr_next
    add     w0, w0, #1
    b       1b
2:  add     x0, x23, w22, uxtw
    ldrb    w1, [x0]
    cmp     w1, #'='
    b.ne    svg_attr_next
    add     x0, x0, #1
    ldrb    w1, [x0]
    cmp     w1, #'"'
    b.eq    3f
    cmp     w1, #0x27
    b.ne    svg_attr_next
3:  add     x0, x0, #1
    b       svg_attr_ret
svg_attr_next:
    add     x23, x23, #1
    b       svg_attr_loop
svg_attr_none:
    mov     x0, #0
svg_attr_ret:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// svg_num_at: x0=ptr -> w0=inteiro (trunca decimal), x1=apos
svg_num_at:
    mov     w1, #0                 // sinal
    ldrb    w2, [x0]
    cmp     w2, #'-'
    b.ne    1f
    mov     w1, #1
    add     x0, x0, #1
1:  str     x30, [sp, #-16]!
    str     w1, [sp, #8]
    bl      md_parse_uint
    mov     w3, w0
    mov     x0, x1
    ldr     w4, [sp, #8]
    ldr     x30, [sp], #16
    // saltar parte decimal
    ldrb    w2, [x0]
    cmp     w2, #'.'
    b.ne    2f
    add     x0, x0, #1
3:  ldrb    w2, [x0]
    cmp     w2, #'0'
    b.lt    2f
    cmp     w2, #'9'
    b.gt    2f
    add     x0, x0, #1
    b       3b
2:  mov     x1, x0
    mov     w0, w3
    cbz     w4, 4f
    neg     w0, w0
4:  ret

// svg_attr_num: x0=tag x1=fim x2=nome w3=default -> w0
svg_attr_num:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w3
    bl      svg_attr
    cbz     x0, 1f
    bl      svg_num_at
    ldp     x19, x30, [sp], #16
    ret
1:  mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

// svg_color_at: x0=ptr valor -> w0=cor ou -1 (none)
svg_color_at:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    mov     x19, x0
    ldrb    w0, [x19]
    cmp     w0, #'#'
    b.ne    svg_color_name
    // hex: contar digitos
    mov     w20, #0
    mov     w1, #1
1:  ldrb    w2, [x19, x1]
    // digito hex?
    cmp     w2, #'0'
    b.lt    2f
    cmp     w2, #'9'
    b.le    3f
    cmp     w2, #'a'
    b.lt    4f
    cmp     w2, #'f'
    b.le    5f
    b       2f
4:  cmp     w2, #'A'
    b.lt    2f
    cmp     w2, #'F'
    b.gt    2f
    add     w2, w2, #32
5:  sub     w2, w2, #'a'
    add     w2, w2, #10
    b       6f
3:  sub     w2, w2, #'0'
6:  lsl     w20, w20, #4
    orr     w20, w20, w2
    add     w1, w1, #1
    cmp     w1, #7
    b.lt    1b
2:  sub     w1, w1, #1              // digitos
    cmp     w1, #3
    b.ne    7f
    // #rgb -> expandir
    lsr     w0, w20, #8
    and     w0, w0, #15
    orr     w0, w0, w0, lsl #4
    lsr     w1, w20, #4
    and     w1, w1, #15
    orr     w1, w1, w1, lsl #4
    and     w2, w20, #15
    orr     w2, w2, w2, lsl #4
    bl      md_rgb
    b       svg_color_ret
7:  mov     w0, w20
    b       svg_color_ret
svg_color_name:
    // comparar prefixos conhecidos
    GP      x20, svg_color_names     // pares ptr,cor terminados 0
1:  ldr     x1, [x20]
    cbz     x1, 9f
    mov     w2, #0
2:  ldrb    w3, [x1, x2]
    cbz     w3, 3f
    ldrb    w4, [x19, x2]
    cmp     w3, w4
    b.ne    4f
    add     w2, w2, #1
    b       2b
3:  ldr     w0, [x20, #8]
    b       svg_color_ret
4:  add     x20, x20, #16
    b       1b
9:  mov     w0, #0                  // desconhecido = preto
svg_color_ret:
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// svg_attr_color: x0=tag x1=fim x2=nome w3=default(-2=ausente)
// -> w0=cor, -1=none, -2=ausente
svg_attr_color:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w3
    bl      svg_attr
    cbz     x0, 1f
    bl      svg_color_at
    ldp     x19, x30, [sp], #16
    ret
1:  mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

// svg_tx/svg_ty: w0=coord viewBox -> pixel canvas
svg_tx:
    GV      w1, svg_minx
    sub     w0, w0, w1
    GV      w1, svg_sx256
    mul     w0, w0, w1
    asr     w0, w0, #8
    ret
svg_ty:
    GV      w1, svg_miny
    sub     w0, w0, w1
    GV      w1, svg_sy256
    mul     w0, w0, w1
    asr     w0, w0, #8
    ret
svg_sx_len:                         // w0=comprimento x -> px
    GV      w1, svg_sx256
    mul     w0, w0, w1
    asr     w0, w0, #8
    ret
svg_sy_len:
    GV      w1, svg_sy256
    mul     w0, w0, w1
    asr     w0, w0, #8
    ret

// svg_fill_rect_img: w0=x w1=y w2=w w3=h w4=cor (na imagem)
svg_fill_rect_img:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    cmp     w23, #0
    b.lt    9f
    mov     w0, #0
    str     w0, [sp, #48]           // dy
1:  ldr     w0, [sp, #48]
    cmp     w0, w22
    b.ge    9f
    mov     w0, #0
    str     w0, [sp, #52]           // dx
2:  ldr     w0, [sp, #52]
    cmp     w0, w21
    b.ge    3f
    add     w0, w19, w0
    ldr     w1, [sp, #48]
    add     w1, w20, w1
    mov     w2, w23
    bl      md_img_px
    ldr     w0, [sp, #52]
    add     w0, w0, #1
    str     w0, [sp, #52]
    b       2b
3:  ldr     w0, [sp, #48]
    add     w0, w0, #1
    str     w0, [sp, #48]
    b       1b
9:  ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// svg_ellipse_img: w0=cx w1=cy w2=rx w3=ry w4=cor
svg_ellipse_img:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    cmp     w23, #0
    b.lt    9f
    cmp     w21, #0
    b.le    9f
    cmp     w22, #0
    b.le    9f
    neg     w24, w22                // dy
1:  cmp     w24, w22
    b.gt    9f
    // dxmax = rx*sqrt(1-(dy/ry)^2) via inteiros:
    // t = ry^2-dy^2; dx = rx*isqrt(t)/ry
    mul     w0, w22, w22
    mul     w1, w24, w24
    sub     w0, w0, w1
    bl      md_isqrt
    mul     w0, w21, w0
    udiv    w0, w0, w22
    str     w0, [sp, #56]           // dxmax
    neg     w0, w0
    str     w0, [sp, #60]           // dx
2:  ldr     w0, [sp, #60]
    ldr     w1, [sp, #56]
    cmp     w0, w1
    b.gt    3f
    add     w0, w19, w0
    add     w1, w20, w24
    mov     w2, w23
    bl      md_img_px
    ldr     w0, [sp, #60]
    add     w0, w0, #1
    str     w0, [sp, #60]
    b       2b
3:  add     w24, w24, #1
    b       1b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

md_dec_svg:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    // defaults canvas 640x480, viewBox = canvas
    mov     w0, #640
    SV      svg_cw, w0
    mov     w0, #480
    SV      svg_ch, w0
    mov     w0, #0
    SV      svg_minx, w0
    SV      svg_miny, w0
    mov     w0, #640
    SV      svg_vw, w0
    mov     w0, #480
    SV      svg_vh, w0
    // procurar tag svg p/ width/height/viewBox
    mov     x21, x19
svg_find_svg:
    cmp     x21, x20
    b.ge    svg_setup
    ldrb    w0, [x21]
    cmp     w0, #'<'
    b.ne    1f
    ldrb    w0, [x21, #1]
    cmp     w0, #'s'
    b.ne    1f
    ldrb    w0, [x21, #2]
    cmp     w0, #'v'
    b.ne    1f
    ldrb    w0, [x21, #3]
    cmp     w0, #'g'
    b.eq    svg_parse_root
1:  add     x21, x21, #1
    b       svg_find_svg
svg_parse_root:
    mov     x0, x21
    bl      svg_tag_end             // x0=ptr do '>'
    mov     x22, x0
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_width
    mov     w3, #640
    bl      svg_attr_num
    cmp     w0, #16
    b.lt    1f
    cmp     w0, #1024
    b.gt    1f
    SV      svg_cw, w0
    SV      svg_vw, w0
1:  mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_height
    mov     w3, #480
    bl      svg_attr_num
    cmp     w0, #16
    b.lt    2f
    cmp     w0, #768
    b.gt    2f
    SV      svg_ch, w0
    SV      svg_vh, w0
2:  mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_viewbox
    bl      svg_attr
    cbz     x0, svg_setup
    bl      svg_num_at
    SV      svg_minx, w0
    mov     x0, x1
    bl      svg_skip_sep
    bl      svg_num_at
    SV      svg_miny, w0
    mov     x0, x1
    bl      svg_skip_sep
    bl      svg_num_at
    cmp     w0, #0
    b.le    svg_setup
    SV      svg_vw, w0
    mov     x0, x1
    bl      svg_skip_sep
    bl      svg_num_at
    cmp     w0, #0
    b.le    svg_setup
    SV      svg_vh, w0
svg_setup:
    GV      w0, svg_cw
    GV      w1, svg_ch
    bl      md_img_check
    cbnz    w0, svg_fail
    movz    w0, #65535
    movk    w0, #255, lsl #16
    bl      md_img_fill
    GV      w0, svg_cw
    lsl     w0, w0, #8
    GV      w1, svg_vw
    udiv    w0, w0, w1
    SV      svg_sx256, w0
    GV      w0, svg_ch
    lsl     w0, w0, #8
    GV      w1, svg_vh
    udiv    w0, w0, w1
    SV      svg_sy256, w0
    // percorrer tags
    mov     x21, x19
svg_tag_loop:
    cmp     x21, x20
    b.ge    svg_ok
    ldrb    w0, [x21]
    cmp     w0, #'<'
    b.ne    svg_tag_next
    mov     x0, x21
    bl      svg_tag_end
    mov     x22, x0                 // '>'
    cmp     x22, x20
    b.ge    svg_ok
    // nome da tag em x21+1
    add     x0, x21, #1
    GP      x1, md_tag_rect
    bl      svg_tag_is
    cbnz    w0, svg_do_rect
    add     x0, x21, #1
    GP      x1, md_tag_circle
    bl      svg_tag_is
    cbnz    w0, svg_do_circle
    add     x0, x21, #1
    GP      x1, md_tag_ellipse
    bl      svg_tag_is
    cbnz    w0, svg_do_ellipse
    add     x0, x21, #1
    GP      x1, md_tag_line
    bl      svg_tag_is
    cbnz    w0, svg_do_line
    add     x0, x21, #1
    GP      x1, md_tag_text
    bl      svg_tag_is
    cbnz    w0, svg_do_text
    b       svg_tag_advance
svg_tag_next:
    add     x21, x21, #1
    b       svg_tag_loop
svg_tag_advance:
    add     x21, x22, #1
    b       svg_tag_loop
// macros de leitura de atributos (tag em x21, fim x22)
// resultado guardado na pilha pelo chamador
svg_do_rect:
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_x
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_tx
    str     w0, [sp, #72]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_y
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_ty
    str     w0, [sp, #76]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_width
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_sx_len
    str     w0, [sp, #80]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_height
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_sy_len
    str     w0, [sp, #84]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_fill
    mov     w3, #0                  // default preto
    bl      svg_attr_color
    str     w0, [sp, #88]
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldr     w2, [sp, #80]
    ldr     w3, [sp, #84]
    ldr     w4, [sp, #88]
    bl      svg_fill_rect_img
    // stroke: moldura
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_stroke
    mov     w3, #-2
    bl      svg_attr_color
    cmp     w0, #0
    b.lt    svg_tag_advance
    str     w0, [sp, #88]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_strokew
    mov     w3, #1
    bl      svg_attr_num
    cmp     w0, #1
    b.ge    1f
    mov     w0, #1
1:  str     w0, [sp, #92]
    // 4 lados
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldr     w2, [sp, #80]
    ldr     w3, [sp, #92]
    ldr     w4, [sp, #88]
    bl      svg_fill_rect_img
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldr     w2, [sp, #84]
    add     w1, w1, w2
    ldr     w3, [sp, #92]
    sub     w1, w1, w3
    ldr     w2, [sp, #80]
    ldr     w4, [sp, #88]
    bl      svg_fill_rect_img
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldr     w2, [sp, #92]
    ldr     w3, [sp, #84]
    ldr     w4, [sp, #88]
    bl      svg_fill_rect_img
    ldr     w0, [sp, #72]
    ldr     w2, [sp, #80]
    add     w0, w0, w2
    ldr     w2, [sp, #92]
    sub     w0, w0, w2
    ldr     w1, [sp, #76]
    ldr     w3, [sp, #84]
    ldr     w4, [sp, #88]
    bl      svg_fill_rect_img
    b       svg_tag_advance
svg_do_circle:
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_cx
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_tx
    str     w0, [sp, #72]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_cy
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_ty
    str     w0, [sp, #76]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_r
    mov     w3, #0
    bl      svg_attr_num
    str     w0, [sp, #80]
    bl      svg_sx_len
    str     w0, [sp, #84]
    ldr     w0, [sp, #80]
    bl      svg_sy_len
    str     w0, [sp, #88]
    b       svg_ellipse_common
svg_do_ellipse:
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_cx
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_tx
    str     w0, [sp, #72]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_cy
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_ty
    str     w0, [sp, #76]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_rx
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_sx_len
    str     w0, [sp, #84]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_ry
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_sy_len
    str     w0, [sp, #88]
svg_ellipse_common:
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_stroke
    mov     w3, #-2
    bl      svg_attr_color
    str     w0, [sp, #92]           // stroke ou -2
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_fill
    mov     w3, #0
    bl      svg_attr_color
    str     w0, [sp, #80]           // fill
    ldr     w0, [sp, #92]
    cmp     w0, #0
    b.lt    1f
    // desenhar stroke cheio, depois fill inset 2px
    ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldr     w2, [sp, #84]
    ldr     w3, [sp, #88]
    ldr     w4, [sp, #92]
    bl      svg_ellipse_img
    ldr     w2, [sp, #84]
    sub     w2, w2, #2
    ldr     w3, [sp, #88]
    sub     w3, w3, #2
    b       2f
1:  ldr     w2, [sp, #84]
    ldr     w3, [sp, #88]
2:  ldr     w0, [sp, #72]
    ldr     w1, [sp, #76]
    ldr     w4, [sp, #80]
    bl      svg_ellipse_img
    b       svg_tag_advance
svg_do_line:
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_x1
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_tx
    str     w0, [sp, #72]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_y1
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_ty
    str     w0, [sp, #76]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_x2
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_tx
    str     w0, [sp, #80]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_y2
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_ty
    str     w0, [sp, #84]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_stroke
    mov     w3, #0
    bl      svg_attr_color
    str     w0, [sp, #88]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_strokew
    mov     w3, #1
    bl      svg_attr_num
    cmp     w0, #1
    b.ge    1f
    mov     w0, #1
1:  cmp     w0, #16
    b.le    2f
    mov     w0, #16
2:  str     w0, [sp, #92]
    // passos = max(|dx|,|dy|)
    ldr     w0, [sp, #80]
    ldr     w1, [sp, #72]
    sub     w0, w0, w1
    cmp     w0, #0
    b.ge    3f
    neg     w0, w0
3:  ldr     w1, [sp, #84]
    ldr     w2, [sp, #76]
    sub     w1, w1, w2
    cmp     w1, #0
    b.ge    4f
    neg     w1, w1
4:  cmp     w0, w1
    csel    w0, w0, w1, ge
    cbnz    w0, 5f
    mov     w0, #1
5:  str     w0, [sp, #80+16]        // passos em [sp,96]? frame=96, usar global
    SV      svg_tmp_steps, w0
    mov     w0, #0
    SV      svg_tmp_i, w0
svg_line_loop:
    GV      w0, svg_tmp_i
    GV      w1, svg_tmp_steps
    cmp     w0, w1
    b.gt    svg_tag_advance
    ldr     w2, [sp, #80]
    ldr     w3, [sp, #72]
    sub     w2, w2, w3
    mul     w2, w2, w0
    sdiv    w2, w2, w1
    add     w2, w3, w2              // x
    ldr     w3, [sp, #84]
    ldr     w4, [sp, #76]
    sub     w3, w3, w4
    mul     w3, w3, w0
    sdiv    w3, w3, w1
    add     w3, w4, w3              // y
    // disco raio=strokew/2
    ldr     w4, [sp, #92]
    lsr     w4, w4, #1
    cbnz    w4, 1f
    mov     w4, #1
1:  mov     w0, w2
    mov     w1, w3
    mov     w2, w4
    mov     w3, w4
    ldr     w4, [sp, #88]
    bl      svg_ellipse_img
    GV      w0, svg_tmp_i
    add     w0, w0, #1
    SV      svg_tmp_i, w0
    b       svg_line_loop
svg_do_text:
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_x
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_tx
    str     w0, [sp, #72]
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_y
    mov     w3, #0
    bl      svg_attr_num
    bl      svg_ty
    str     w0, [sp, #76]           // baseline
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_fontsize
    mov     w3, #16
    bl      svg_attr_num
    bl      svg_sy_len
    cmp     w0, #8
    b.ge    1f
    mov     w0, #8
1:  str     w0, [sp, #80]           // tamanho px
    mov     x0, x21
    mov     x1, x22
    GP      x2, md_an_fill
    mov     w3, #0
    bl      svg_attr_color
    str     w0, [sp, #84]
    // texto entre '>' e '<'
    add     x23, x22, #1
    mov     x24, x23
1:  cmp     x24, x20
    b.ge    svg_tag_advance
    ldrb    w0, [x24]
    cmp     w0, #'<'
    b.eq    2f
    add     x24, x24, #1
    b       1b
2:  // desenhar glifos 8x16 escalados (escala inteira)
    ldr     w0, [sp, #80]
    add     w0, w0, #8
    lsr     w0, w0, #4              // escala ~ fontsize/16
    cbnz    w0, 3f
    mov     w0, #1
3:  cmp     w0, #4
    b.le    4f
    mov     w0, #4
4:  SV      svg_tmp_steps, w0       // escala
    ldr     w0, [sp, #72]
    SV      svg_tmp_i, w0           // cursor x
svg_text_loop:
    cmp     x23, x24
    b.ge    svg_tag_advance2
    ldrb    w0, [x23], #1
    cmp     w0, #32
    b.lt    svg_text_loop
    cmp     w0, #126
    b.gt    svg_text_loop
    sub     w0, w0, #32
    GP      x1, font_data
    add     x1, x1, w0, uxtw #4     // glifo
    str     x1, [sp, #88]
    mov     w0, #0
    SV      svg_tmp_gy, w0
svg_text_row:
    GV      w0, svg_tmp_gy
    cmp     w0, #16
    b.ge    svg_text_next
    ldr     x1, [sp, #88]
    ldrb    w1, [x1, x0]
    SV      svg_tmp_bits, w1
    mov     w0, #0
    SV      svg_tmp_gx, w0
svg_text_col:
    GV      w0, svg_tmp_gx
    cmp     w0, #8
    b.ge    svg_text_row_next
    GV      w1, svg_tmp_bits
    mov     w2, #7
    sub     w2, w2, w0
    lsr     w1, w1, w2
    and     w1, w1, #1
    cbz     w1, svg_text_col_next
    // bloco escala x escala
    GV      w0, svg_tmp_i
    GV      w1, svg_tmp_gx
    GV      w2, svg_tmp_steps
    mul     w1, w1, w2
    add     w0, w0, w1
    ldr     w1, [sp, #76]
    GV      w3, svg_tmp_gy
    GV      w2, svg_tmp_steps
    mul     w3, w3, w2
    add     w1, w1, w3
    lsl     w3, w2, #4              // 16*escala
    sub     w1, w1, w3
    mov     w3, w2
    ldr     w4, [sp, #84]
    bl      svg_fill_rect_img
svg_text_col_next:
    GV      w0, svg_tmp_gx
    add     w0, w0, #1
    SV      svg_tmp_gx, w0
    b       svg_text_col
svg_text_row_next:
    GV      w0, svg_tmp_gy
    add     w0, w0, #1
    SV      svg_tmp_gy, w0
    b       svg_text_row
svg_text_next:
    GV      w0, svg_tmp_i
    GV      w1, svg_tmp_steps
    lsl     w1, w1, #3
    add     w0, w0, w1
    SV      svg_tmp_i, w0
    b       svg_text_loop
svg_tag_advance2:
    mov     x21, x24
    b       svg_tag_loop
svg_ok:
    mov     w0, #0
    b       svg_ret
svg_fail:
    mov     w0, #-1
svg_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

svg_tag_end:                        // x0=ptr '<' -> x0=ptr '>' ou fim
    GV      w1, md_file_len
    GP      x2, md_file_buf
    add     x2, x2, x1
1:  cmp     x0, x2
    b.ge    2f
    ldrb    w1, [x0]
    cmp     w1, #'>'
    b.eq    2f
    add     x0, x0, #1
    b       1b
2:  ret

svg_tag_is:                         // x0=nome na tag x1=str -> w0
    mov     w2, #0
1:  ldrb    w3, [x1, x2]
    cbz     w3, 2f
    ldrb    w4, [x0, x2]
    cmp     w3, w4
    b.ne    9f
    add     w2, w2, #1
    b       1b
2:  ldrb    w4, [x0, x2]
    cmp     w4, #' '
    b.eq    8f
    cmp     w4, #'/'
    b.eq    8f
    cmp     w4, #'>'
    b.eq    8f
    cmp     w4, #'\n'
    b.eq    8f
    cmp     w4, #'\t'
    b.ne    9f
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

svg_skip_sep:                       // x0=ptr -> x0 apos espacos/virgula
1:  ldrb    w1, [x0]
    cmp     w1, #' '
    b.eq    2f
    cmp     w1, #','
    b.eq    2f
    cmp     w1, #'\t'
    b.ne    3f
2:  add     x0, x0, #1
    b       1b
3:  ret

// ------------------------------------------------------------
// Dispatch de imagem + blit bilinear
// ------------------------------------------------------------
// md_decode_image: md_file_buf/len -> w0=0 ok; md_img_fmt:
// 1 BMP 2 PPM 3 GIF 4 PNG 5 JPEG 6 SVG 7 PSD
md_decode_image:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #0
    SV      md_img_ok, w0
    SV      md_img_fmt, w0
    GP      x19, md_file_buf
    GV      w0, md_file_len
    cmp     w0, #8
    b.lt    9f
    ldrb    w0, [x19]
    ldrb    w1, [x19, #1]
    cmp     w0, #'B'
    b.ne    1f
    cmp     w1, #'M'
    b.ne    1f
    mov     w0, #1
    SV      md_img_fmt, w0
    bl      md_dec_bmp
    b       8f
1:  cmp     w0, #'P'
    b.ne    2f
    cmp     w1, #'6'
    b.eq    10f
    cmp     w1, #'5'
    b.eq    10f
    cmp     w1, #'3'
    b.eq    10f
    cmp     w1, #'2'
    b.ne    2f
10: mov     w0, #2
    SV      md_img_fmt, w0
    bl      md_dec_ppm
    b       8f
2:  cmp     w0, #'G'
    b.ne    3f
    cmp     w1, #'I'
    b.ne    3f
    mov     w0, #3
    SV      md_img_fmt, w0
    bl      md_dec_gif
    b       8f
3:  cmp     w0, #0x89
    b.ne    4f
    cmp     w1, #'P'
    b.ne    4f
    mov     w0, #4
    SV      md_img_fmt, w0
    bl      md_dec_png
    b       8f
4:  cmp     w0, #0xFF
    b.ne    5f
    cmp     w1, #0xD8
    b.ne    5f
    mov     w0, #5
    SV      md_img_fmt, w0
    bl      md_dec_jpeg
    b       8f
5:  cmp     w0, #'8'
    b.ne    6f
    cmp     w1, #'B'
    b.ne    6f
    mov     w0, #7
    SV      md_img_fmt, w0
    bl      md_dec_psd
    b       8f
6:  // SVG: procurar '<' nos primeiros 256 bytes
    mov     w0, #0
7:  cmp     w0, #256
    b.ge    9f
    GV      w1, md_file_len
    cmp     w0, w1
    b.ge    9f
    ldrb    w1, [x19, x0]
    cmp     w1, #'<'
    b.eq    11f
    add     w0, w0, #1
    b       7b
11: mov     w0, #6
    SV      md_img_fmt, w0
    bl      md_dec_svg
8:  cbz     w0, 12f
    mov     w0, #-1
    ldp     x19, x30, [sp], #16
    ret
12: mov     w0, #1
    SV      md_img_ok, w0
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #-1
    ldp     x19, x30, [sp], #16
    ret

// md_blit_image: w0=x w1=y w2=w w3=h (rel janela) area destino.
// Ajusta aspecto (fit) salvo md_img_zoom=1 (1:1 centrado) ou
// 2 (2x centrado). Bilinear; md_img_grey=1 -> cinzento.
md_blit_image:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GV      w4, md_img_ok
    cbz     w4, blit_ret
    mov     w19, w0                 // area x
    mov     w20, w1                 // area y
    mov     w21, w2                 // area w
    mov     w22, w3                 // area h
    GV      w0, md_img_zoom
    cmp     w0, #1
    b.eq    blit_zoom1
    cmp     w0, #2
    b.eq    blit_zoom2
    // fit: dw=area_w, dh=dw*ih/iw; se dh>area_h ajustar
    mov     w23, w21
    GV      w0, md_img_h
    mul     w0, w23, w0
    GV      w1, md_img_w
    udiv    w24, w0, w1
    cmp     w24, w22
    b.le    blit_center
    mov     w24, w22
    GV      w0, md_img_w
    mul     w0, w24, w0
    GV      w1, md_img_h
    udiv    w23, w0, w1
    b       blit_center
blit_zoom1:
    GV      w23, md_img_w
    GV      w24, md_img_h
    b       blit_center
blit_zoom2:
    GV      w23, md_img_w
    lsl     w23, w23, #1
    GV      w24, md_img_h
    lsl     w24, w24, #1
blit_center:
    cmp     w23, #1
    b.ge    1f
    mov     w23, #1
1:  cmp     w24, #1
    b.ge    2f
    mov     w24, #1
2:  sub     w0, w21, w23
    asr     w0, w0, #1
    add     w19, w19, w0            // dx0
    sub     w0, w22, w24
    asr     w0, w0, #1
    add     w20, w20, w0            // dy0
    // para absoluto
    GV      w0, md_wx
    add     w19, w19, w0
    GV      w0, md_wy
    add     w20, w20, w0
    str     w23, [sp, #72]          // dw
    str     w24, [sp, #76]          // dh
    mov     w25, #0                 // dy
blit_row:
    ldr     w0, [sp, #76]
    cmp     w25, w0
    b.ge    blit_ret
    add     w26, w20, w25           // Y absoluto
    cmp     w26, #0
    b.lt    blit_row_next
    cmp     w26, #768
    b.ge    blit_row_next
    // sy fixo 8.8: ((dy*2+1)*ih*128)/dh - 128
    lsl     w0, w25, #1
    add     w0, w0, #1
    GV      w1, md_img_h
    mul     w0, w0, w1
    lsl     w0, w0, #7
    ldr     w1, [sp, #76]
    udiv    w0, w0, w1
    sub     w0, w0, #128
    SV      blit_sy, w0             // sy256
    mov     w0, #0
    str     w0, [sp, #84]           // dx
blit_col:
    ldr     w0, [sp, #84]
    ldr     w1, [sp, #72]
    cmp     w0, w1
    b.ge    blit_row_next
    add     w1, w19, w0             // X absoluto
    cmp     w1, #0
    b.lt    blit_col_next
    cmp     w1, #1024
    b.ge    blit_col_next
    str     w1, [sp, #88]
    // sx256
    ldr     w0, [sp, #84]
    lsl     w0, w0, #1
    add     w0, w0, #1
    GV      w1, md_img_w
    mul     w0, w0, w1
    lsl     w0, w0, #7
    ldr     w1, [sp, #72]
    udiv    w0, w0, w1
    sub     w0, w0, #128
    // bilinear: x0,y0,fx,fy
    asr     w1, w0, #8
    and     w2, w0, #255
    str     w1, [sp, #92]           // x0 (pode ser -1)
    SV      blit_fx, w2
    GV      w0, blit_sy
    asr     w1, w0, #8
    and     w2, w0, #255
    SV      blit_y0, w1
    SV      blit_fy, w2
    // 4 amostras com clamp
    ldr     w0, [sp, #92]
    GV      w1, blit_y0
    bl      blit_sample
    SV      blit_p00, w0
    ldr     w0, [sp, #92]
    add     w0, w0, #1
    GV      w1, blit_y0
    bl      blit_sample
    SV      blit_p10, w0
    ldr     w0, [sp, #92]
    GV      w1, blit_y0
    add     w1, w1, #1
    bl      blit_sample
    SV      blit_p01, w0
    ldr     w0, [sp, #92]
    add     w0, w0, #1
    GV      w1, blit_y0
    add     w1, w1, #1
    bl      blit_sample
    SV      blit_p11, w0
    // interpolar canais
    mov     w0, #16
    SV      blit_shift, w0
    bl      blit_mix_chan            // R
    str     w0, [sp, #92]
    mov     w0, #8
    SV      blit_shift, w0
    bl      blit_mix_chan
    str     w0, [sp, #80]           // G
    mov     w0, #0
    SV      blit_shift, w0
    bl      blit_mix_chan
    mov     w2, w0
    ldr     w1, [sp, #80]
    ldr     w0, [sp, #92]
    GV      w3, md_img_grey
    cbz     w3, 1f
    // cinzento = (r*77+g*150+b*29)>>8
    mov     w3, #77
    mul     w0, w0, w3
    mov     w3, #150
    mul     w1, w1, w3
    add     w0, w0, w1
    mov     w3, #29
    mul     w2, w2, w3
    add     w0, w0, w2
    lsr     w0, w0, #8
    mov     w1, w0
    mov     w2, w0
1:  bl      md_rgb
    // escrever no fb
    GV      x1, fb_ptr
    cbz     x1, blit_ret
    GV      w2, fb_pitch
    mul     w2, w26, w2
    ldr     w3, [sp, #88]
    lsl     w3, w3, #2
    add     w2, w2, w3
    str     w0, [x1, x2]
blit_col_next:
    ldr     w0, [sp, #84]
    add     w0, w0, #1
    str     w0, [sp, #84]
    b       blit_col
blit_row_next:
    add     w25, w25, #1
    b       blit_row
blit_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

blit_sample:                        // w0=x w1=y clamp -> w0=cor
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  GV      w2, md_img_w
    sub     w2, w2, #1
    cmp     w0, w2
    b.le    2f
    mov     w0, w2
2:  cmp     w1, #0
    b.ge    3f
    mov     w1, #0
3:  GV      w2, md_img_h
    sub     w2, w2, #1
    cmp     w1, w2
    b.le    4f
    mov     w1, w2
4:  GV      w2, md_img_w
    mul     w1, w1, w2
    add     w1, w1, w0
    GP      x2, md_img_buf
    ldr     w0, [x2, w1, uxtw #2]
    ret

blit_mix_chan:                      // usa blit_p*/fx/fy/shift
    GV      w0, blit_shift
    GV      w1, blit_p00
    lsr     w1, w1, w0
    and     w1, w1, #255
    GV      w2, blit_p10
    lsr     w2, w2, w0
    and     w2, w2, #255
    GV      w3, blit_p01
    lsr     w3, w3, w0
    and     w3, w3, #255
    GV      w4, blit_p11
    lsr     w4, w4, w0
    and     w4, w4, #255
    GV      w5, blit_fx
    GV      w6, blit_fy
    // topo = p00*(256-fx)+p10*fx ; baixo idem; mistura fy
    mov     w7, #256
    sub     w7, w7, w5
    mul     w1, w1, w7
    mul     w2, w2, w5
    add     w1, w1, w2              // topo*256
    mul     w3, w3, w7
    mul     w4, w4, w5
    add     w3, w3, w4              // baixo*256
    mov     w7, #256
    sub     w7, w7, w6
    mul     w1, w1, w7
    mul     w3, w3, w6
    add     w0, w1, w3
    lsr     w0, w0, #16
    ret

// ------------------------------------------------------------
// Audio: WAV PCM, FLAC (descodifica p/ PCM16 em md_pcm_buf),
// MP3/AAC so metadados (descodificador nao implementado).
// md_aud_*: rate/ch/bits/frames/ptr/fmt(1 wav 2 flac 3 mp3 4 aac)
// ------------------------------------------------------------
md_wav_parse:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    cmp     w0, #44
    b.lt    wav_fail
    mov     x0, x19
    GP      x1, md_cc_riff
    bl      md_fourcc_is
    cbz     w0, wav_fail
    add     x0, x19, #8
    GP      x1, md_cc_wave
    bl      md_fourcc_is
    cbz     w0, wav_fail
    mov     w0, #0
    SV      md_aud_rate, w0
    SV      md_aud_ptr, x0
    add     x21, x19, #12
wav_chunk:
    add     x0, x21, #8
    cmp     x0, x20
    b.gt    wav_done
    ldr     w22, [x21, #4]          // tamanho chunk
    add     x23, x21, #8
    mov     x0, x21
    GP      x1, md_cc_fmt
    bl      md_fourcc_is
    cbnz    w0, wav_fmt
    mov     x0, x21
    GP      x1, md_cc_data
    bl      md_fourcc_is
    cbnz    w0, wav_data
    b       wav_next
wav_fmt:
    ldrh    w0, [x23]               // formato (1=PCM)
    cmp     w0, #1
    b.ne    wav_fail
    ldrh    w0, [x23, #2]
    SV      md_aud_ch, w0
    ldr     w0, [x23, #4]
    SV      md_aud_rate, w0
    ldrh    w0, [x23, #14]
    SV      md_aud_bits, w0
    b       wav_next
wav_data:
    SV      md_aud_ptr, x23
    SV      md_aud_bytes, w22
wav_next:
    add     x21, x23, w22, uxtw
    tst     w22, #1
    b.eq    wav_chunk
    add     x21, x21, #1            // padding par
    b       wav_chunk
wav_done:
    GV      w0, md_aud_rate
    cbz     w0, wav_fail
    GV      x0, md_aud_ptr
    cbz     x0, wav_fail
    GV      w0, md_aud_ch
    cmp     w0, #1
    b.lt    wav_fail
    cmp     w0, #2
    b.gt    wav_fail
    GV      w0, md_aud_bits
    cmp     w0, #8
    b.eq    1f
    cmp     w0, #16
    b.eq    1f
    cmp     w0, #24
    b.ne    wav_fail
1:  // frames = bytes / (ch*bits/8)
    GV      w0, md_aud_bits
    lsr     w0, w0, #3
    GV      w1, md_aud_ch
    mul     w0, w0, w1
    GV      w1, md_aud_bytes
    udiv    w1, w1, w0
    SV      md_aud_frames, w1
    mov     w0, #1
    SV      md_aud_fmt, w0
    GV      w0, md_aud_bits
    cmp     w0, #24
    b.ne    wav_ok
    // converter 24->16 para md_pcm_buf
    GV      w21, md_aud_frames
    GV      w22, md_aud_ch
    mul     w21, w21, w22           // amostras
    movz    w0, #0           // amostras no PCM 32 MiB
    movk    w0, #256, lsl #16
    cmp     w21, w0
    b.le    2f
    mov     w21, w0
    udiv    w0, w21, w22
    SV      md_aud_frames, w0
2:  GV      x23, md_aud_ptr
    GP      x24, md_pcm_buf
    mov     w0, #0
3:  cmp     w0, w21
    b.ge    4f
    mov     w1, #3
    mul     w1, w0, w1
    add     x1, x23, x1
    ldrb    w2, [x1, #1]
    ldrb    w3, [x1, #2]
    orr     w2, w2, w3, lsl #8
    // sinal: se bit15... valor = (b2<<8|b1) ja e 16 bits altos
    strh    w2, [x24, w0, uxtw #1]
    add     w0, w0, #1
    b       3b
4:  GP      x0, md_pcm_buf
    SV      md_aud_ptr, x0
    mov     w0, #16
    SV      md_aud_bits, w0
wav_ok:
    mov     w0, #0
    b       wav_ret
wav_fail:
    mov     w0, #-1
wav_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// md_audio_to_pcm16: normaliza md_aud_* (wav) p/ md_pcm_buf
// 16-bit interleaved (editor). -> w0=0 ok
md_audio_to_pcm16:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GV      w19, md_aud_frames
    GV      w20, md_aud_ch
    mul     w21, w19, w20           // amostras
    movz    w0, #0
    movk    w0, #16, lsl #16
    cmp     w21, w0
    b.le    1f
    mov     w21, w0
    udiv    w19, w21, w20
    SV      md_aud_frames, w19
1:  GV      x22, md_aud_ptr
    GP      x19, md_pcm_buf
    cmp     x22, x19
    b.eq    8f                      // ja esta em pcm_buf (16bit)
    GV      w0, md_aud_bits
    cmp     w0, #16
    b.eq    2f
    cmp     w0, #8
    b.ne    9f
    mov     w0, #0
3:  cmp     w0, w21
    b.ge    8f
    ldrb    w1, [x22, x0]
    sub     w1, w1, #128
    lsl     w1, w1, #8
    strh    w1, [x19, w0, uxtw #1]
    add     w0, w0, #1
    b       3b
2:  mov     x0, x19
    mov     x1, x22
    lsl     x2, x21, #1
    bl      md_memcpy
8:  GP      x0, md_pcm_buf
    SV      md_aud_ptr, x0
    mov     w0, #16
    SV      md_aud_bits, w0
    mov     w0, #0
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- FLAC ----------
// Reusa leitor de bits MSB (jpg_ptr/jpg_end/jpg_bitbuf/cnt).
flac_bits:                          // w0=n -> w0 (MSB 1o, sem FF00)
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cbz     w19, 9f
1:  GV      w0, jpg_bitcnt
    cmp     w0, w19
    b.ge    2f
    GV      x0, jpg_ptr
    GV      x1, jpg_end
    cmp     x0, x1
    b.ge    3f
    ldrb    w2, [x0], #1
    SV      jpg_ptr, x0
    b       4f
3:  mov     w2, #0
4:  GV      x0, jpg_bitbuf
    lsl     x0, x0, #8
    orr     x0, x0, x2
    SV      jpg_bitbuf, x0
    GV      w0, jpg_bitcnt
    add     w0, w0, #8
    SV      jpg_bitcnt, w0
    b       1b
2:  GV      w0, jpg_bitcnt
    sub     w0, w0, w19
    SV      jpg_bitcnt, w0
    GV      x1, jpg_bitbuf
    GV      w2, jpg_bitcnt
    lsr     x0, x1, x2
    mov     x1, #1
    lsl     x1, x1, x19
    sub     x1, x1, #1
    and     w0, w0, w1
    ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
// flac_signed: w0=n bits -> w0 com sinal
flac_signed:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      flac_bits
    mov     w1, #1
    sub     w2, w19, #1
    lsl     w1, w1, w2
    tst     w0, w1
    b.eq    1f
    mov     w1, #1
    lsl     w1, w1, w19
    sub     w0, w0, w1
1:  ldp     x19, x30, [sp], #16
    ret
// flac_rice: w0=parametro -> w0=residual com sinal
flac_rice:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, #0                 // quociente unario
1:  mov     w0, #1
    bl      flac_bits
    cbnz    w0, 2f
    add     w20, w20, #1
    movz    w1, #34464
    movk    w1, #1, lsl #16
    cmp     w20, w1
    b.lt    1b
2:  mov     w0, w19
    bl      flac_bits                // resto
    lsl     w20, w20, w19
    orr     w20, w20, w0            // valor zigzag
    lsr     w0, w20, #1
    tst     w20, #1
    b.eq    3f
    neg     w0, w0
    sub     w0, w0, #1
3:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

md_flac_decode:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    cmp     w0, #42
    b.lt    flac_fail
    mov     x0, x19
    GP      x1, md_cc_flac
    bl      md_fourcc_is
    cbz     w0, flac_fail
    add     x21, x19, #4
    mov     w0, #0
    SV      md_aud_rate, w0
    SV      flac_total, w0
flac_meta:
    add     x0, x21, #4
    cmp     x0, x20
    b.gt    flac_fail
    ldrb    w22, [x21]              // ultimo|tipo
    ldrb    w0, [x21, #1]
    ldrb    w1, [x21, #2]
    ldrb    w2, [x21, #3]
    lsl     w0, w0, #16
    orr     w0, w0, w1, lsl #8
    orr     w0, w0, w2
    mov     w23, w0                 // tamanho bloco
    add     x24, x21, #4
    and     w0, w22, #0x7F
    cbnz    w0, flac_meta_next
    // STREAMINFO
    cmp     w23, #34
    b.lt    flac_fail
    // rate 20 bits @10, ch 3 @12.4, bps 5 @12.1... ler 64 bits BE
    add     x0, x24, #10
    bl      md_be32
    lsr     w0, w0, #12
    SV      md_aud_rate, w0
    ldrb    w0, [x24, #12]
    lsr     w0, w0, #1
    and     w0, w0, #7
    add     w0, w0, #1
    SV      md_aud_ch, w0
    ldrb    w0, [x24, #12]
    and     w0, w0, #1
    lsl     w0, w0, #4
    ldrb    w1, [x24, #13]
    lsr     w1, w1, #4
    orr     w0, w0, w1
    add     w0, w0, #1
    SV      flac_bps, w0
flac_meta_next:
    add     x21, x24, w23, uxtw
    tst     w22, #0x80
    b.eq    flac_meta
    GV      w0, md_aud_rate
    cbz     w0, flac_fail
    GV      w0, md_aud_ch
    cmp     w0, #1
    b.lt    flac_fail
    cmp     w0, #2
    b.gt    flac_fail               // so mono/estereo
    SV      jpg_ptr, x21
    SV      jpg_end, x20
    mov     x0, #0
    SV      jpg_bitbuf, x0
    SV      jpg_bitcnt, w0
    SV      md_aud_frames, w0
flac_frame:
    GV      w0, md_aud_frames
    movz    w1, #0            // teto PCM 32 MiB estereo
    movk    w1, #128, lsl #16
    cmp     w0, w1
    b.ge    flac_done
    // sincronismo: espreitar sem consumir alem do preciso
    GV      x0, jpg_ptr
    GV      w1, jpg_bitcnt
    // alinhar: descartar bits parciais de byte
    and     w1, w1, #7
    mov     w0, w1
    bl      flac_bits
    GV      x0, jpg_ptr
    add     x0, x0, #4
    cmp     x0, x20
    b.gt    flac_done
    mov     w0, #14
    bl      flac_bits
    movz    w1, #16382
    cmp     w0, w1
    b.ne    flac_done               // fim/invalido: parar
    mov     w0, #1
    bl      flac_bits                // reservado
    mov     w0, #1
    bl      flac_bits                // blocking strategy
    mov     w0, #4
    bl      flac_bits
    SV      flac_bs_code, w0
    mov     w0, #4
    bl      flac_bits                // rate code (ignorar)
    mov     w0, #4
    bl      flac_bits
    SV      flac_ch_assign, w0
    mov     w0, #3
    bl      flac_bits
    SV      flac_bps_code, w0
    mov     w0, #1
    bl      flac_bits                // reservado
    // numero codificado (UTF-8 style)
    mov     w0, #8
    bl      flac_bits
    mov     w21, w0
    mov     w22, #0                 // bytes extra
    tst     w21, #0x80
    b.eq    flac_bs_extra
    mov     w0, #0xC0
    and     w1, w21, w0
    cmp     w1, #0xC0
    b.ne    flac_done
    // contar uns iniciais
    mov     w22, #0
    mov     w0, #0x80
1:  tst     w21, w0
    b.eq    2f
    add     w22, w22, #1
    lsr     w0, w0, #1
    cmp     w22, #7
    b.lt    1b
2:  sub     w22, w22, #1            // bytes de continuacao
    lsl     w22, w22, #3
    mov     w0, w22
    bl      flac_bits
flac_bs_extra:
    GV      w0, flac_bs_code
    cmp     w0, #0
    b.eq    flac_done               // reservado
    cmp     w0, #1
    b.ne    1f
    mov     w21, #192
    b       flac_bs_set
1:  cmp     w0, #6
    b.eq    flac_bs_8
    cmp     w0, #7
    b.eq    flac_bs_16
    cmp     w0, #8
    b.lt    flac_done
    sub     w0, w0, #8
    mov     w21, #256
    lsl     w21, w21, w0
    b       flac_bs_set
flac_bs_8:
    mov     w0, #8
    bl      flac_bits
    add     w21, w0, #1
    b       flac_bs_set
flac_bs_16:
    mov     w0, #16
    bl      flac_bits
    add     w21, w0, #1
flac_bs_set:
    SV      flac_blocksize, w21
    movz    w0, #65535
    cmp     w21, w0
    b.gt    flac_done
    // bps do frame
    GV      w0, flac_bps_code
    cbz     w0, 1f
    cmp     w0, #1
    b.ne    2f
    mov     w0, #8
    b       3f
2:  cmp     w0, #2
    b.ne    4f
    mov     w0, #12
    b       3f
4:  cmp     w0, #4
    b.ne    5f
    mov     w0, #16
    b       3f
5:  cmp     w0, #5
    b.ne    6f
    mov     w0, #20
    b       3f
6:  cmp     w0, #6
    b.ne    flac_done
    mov     w0, #24
    b       3f
1:  GV      w0, flac_bps
3:  SV      flac_frame_bps, w0
    mov     w0, #8
    bl      flac_bits                // CRC8 ignorado
    // subframes por canal (assign 8/9/10 = 2 canais)
    GV      w0, flac_ch_assign
    cmp     w0, #8
    b.lt    1f
    mov     w0, #2
    b       2f
1:  add     w0, w0, #1
2:  SV      flac_frame_ch, w0
    mov     w22, #0                 // canal
flac_sub_loop:
    GV      w0, flac_frame_ch
    cmp     w22, w0
    b.ge    flac_frame_out
    // bps deste canal
    GV      w23, flac_frame_bps
    GV      w0, flac_ch_assign
    cmp     w0, #8
    b.ne    1f
    cmp     w22, #1
    b.ne    3f
    add     w23, w23, #1            // side
    b       3f
1:  cmp     w0, #9
    b.ne    2f
    cbz     w22, 3f
    b       4f
2:  cmp     w0, #10
    b.ne    3f
    cmp     w22, #1
    b.ne    3f
4:  add     w23, w23, #1
3:  SV      flac_sub_bps, w23
    SV      flac_sub_ch, w22
    bl      flac_subframe
    cbnz    w0, flac_done
    add     w22, w22, #1
    b       flac_sub_loop
flac_frame_out:
    // decorrelacao + interleave p/ pcm16
    GV      w0, md_aud_frames
    GV      w1, flac_blocksize
    add     w2, w0, w1
    GV      w3, md_aud_ch
    mul     w2, w2, w3
    movz    w3, #0
    movk    w3, #16, lsl #16
    cmp     w2, w3
    b.gt    flac_done               // buffer cheio: parar
    mov     w22, #0                 // i
1:  GV      w0, flac_blocksize
    cmp     w22, w0
    b.ge    9f
    GP      x0, md_raw_buf
    ldr     w21, [x0, w22, uxtw #2] // ch0
    GV      w0, flac_frame_ch
    cmp     w0, #2
    b.lt    5f
    GP      x0, md_raw_buf
    add     x0, x0, #262144
    ldr     w23, [x0, w22, uxtw #2] // ch1/side
    GV      w0, flac_ch_assign
    cmp     w0, #8
    b.ne    2f
    sub     w23, w21, w23           // R = L - side
    b       5f
2:  cmp     w0, #9
    b.ne    3f
    add     w21, w23, w21           // L = side + R (ch0=side,ch1=R)
    // atencao: ordem dos planos: plano0=side plano1=R
    GP      x0, md_raw_buf
    add     x0, x0, #262144
    ldr     w23, [x0, w22, uxtw #2]
    b       5f
3:  cmp     w0, #10
    b.ne    5f
    // mid/side: mid=plano0 side=plano1
    lsl     w21, w21, #1
    tst     w23, #1
    b.eq    4f
    orr     w21, w21, #1
4:  add     w0, w21, w23
    asr     w0, w0, #1              // L
    sub     w23, w21, w23
    asr     w23, w23, #1            // R
    mov     w21, w0
5:  // escalar p/ 16bit conforme bps
    GV      w0, flac_frame_bps
    cmp     w0, #16
    b.eq    6f
    b.lt    7f
    sub     w0, w0, #16
    asr     w21, w21, w0
    asr     w23, w23, w0
    b       6f
7:  mov     w1, #16
    sub     w0, w1, w0
    lsl     w21, w21, w0
    lsl     w23, w23, w0
6:  GP      x0, md_pcm_buf
    GV      w1, md_aud_frames
    add     w1, w1, w22
    GV      w2, md_aud_ch
    mul     w1, w1, w2
    strh    w21, [x0, w1, uxtw #1]
    GV      w2, md_aud_ch
    cmp     w2, #2
    b.lt    8f
    add     w1, w1, #1
    strh    w23, [x0, w1, uxtw #1]
8:  add     w22, w22, #1
    b       1b
9:  GV      w0, md_aud_frames
    GV      w1, flac_blocksize
    add     w0, w0, w1
    SV      md_aud_frames, w0
    // CRC16: alinhar byte + 16 bits
    GV      w0, jpg_bitcnt
    and     w0, w0, #7
    bl      flac_bits
    mov     w0, #16
    bl      flac_bits
    b       flac_frame
flac_done:
    GV      w0, md_aud_frames
    cbz     w0, flac_fail
    GP      x0, md_pcm_buf
    SV      md_aud_ptr, x0
    mov     w0, #16
    SV      md_aud_bits, w0
    mov     w0, #2
    SV      md_aud_fmt, w0
    mov     w0, #0
    b       flac_ret
flac_fail:
    mov     w0, #-1
flac_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// flac_subframe: usa flac_sub_ch/bps/blocksize -> plano raw
// -> w0=0 ok
flac_subframe:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GP      x19, md_raw_buf
    GV      w0, flac_sub_ch
    lsl     w0, w0, #18             // *262144
    add     x19, x19, x0            // plano
    mov     w0, #1
    bl      flac_bits                // padding
    mov     w0, #6
    bl      flac_bits
    mov     w20, w0                 // tipo
    mov     w0, #1
    bl      flac_bits                // wasted flag
    mov     w21, #0                 // wasted bits
    cbz     w0, 1f
2:  add     w21, w21, #1
    mov     w0, #1
    bl      flac_bits
    cbz     w0, 2b
1:  SV      flac_wasted, w21
    GV      w22, flac_sub_bps
    sub     w22, w22, w21           // bps efectivo
    SV      flac_eff_bps, w22
    cmp     w20, #0
    b.eq    flac_sub_const
    cmp     w20, #1
    b.eq    flac_sub_verb
    tst     w20, #0x20
    b.ne    flac_sub_lpc
    // fixed: 001xxx
    lsr     w0, w20, #3
    cmp     w0, #1
    b.ne    flac_sub_fail
    and     w23, w20, #7            // ordem
    cmp     w23, #4
    b.gt    flac_sub_fail
    mov     w0, #0
    SV      flac_is_lpc, w0
    b       flac_sub_pred
flac_sub_const:
    mov     w0, w22
    bl      flac_signed
    GV      w1, flac_blocksize
    mov     w2, #0
1:  cmp     w2, w1
    b.ge    flac_sub_ok
    str     w0, [x19, w2, uxtw #2]
    add     w2, w2, #1
    b       1b
flac_sub_verb:
    mov     w23, #0
1:  GV      w0, flac_blocksize
    cmp     w23, w0
    b.ge    flac_sub_ok
    mov     w0, w22
    str     w23, [sp, #72]
    bl      flac_signed
    ldr     w23, [sp, #72]
    str     w0, [x19, w23, uxtw #2]
    add     w23, w23, #1
    b       1b
flac_sub_lpc:
    mov     w0, #1
    SV      flac_is_lpc, w0
    and     w23, w20, #31
    add     w23, w23, #1            // ordem 1..32
flac_sub_pred:
    SV      flac_order, w23
    // warmup
    mov     w24, #0
1:  cmp     w24, w23
    b.ge    2f
    mov     w0, w22
    str     w24, [sp, #72]
    bl      flac_signed
    ldr     w24, [sp, #72]
    str     w0, [x19, w24, uxtw #2]
    add     w24, w24, #1
    b       1b
2:  tst     w20, #0x20
    b.eq    flac_residual
    // LPC: precision 4 bits (+1), shift 5 signed, coeficientes
    mov     w0, #4
    bl      flac_bits
    add     w0, w0, #1
    cmp     w0, #16
    b.gt    flac_sub_fail
    SV      flac_lpc_prec, w0
    mov     w0, #5
    bl      flac_signed
    SV      flac_lpc_shift, w0
    mov     w24, #0
3:  cmp     w24, w23
    b.ge    flac_residual
    GV      w0, flac_lpc_prec
    str     w24, [sp, #72]
    bl      flac_signed
    ldr     w24, [sp, #72]
    GP      x1, flac_lpc_coef
    str     w0, [x1, w24, uxtw #2]
    add     w24, w24, #1
    b       3b
flac_residual:
    mov     w0, #2
    bl      flac_bits
    mov     w24, w0                 // metodo (0:4bit 1:5bit)
    cmp     w24, #1
    b.gt    flac_sub_fail
    mov     w0, #4
    bl      flac_bits
    mov     w25, w0                 // partition order
    mov     w0, #1
    lsl     w26, w0, w25            // n particoes
    GV      w0, flac_blocksize
    lsr     w0, w0, w25             // amostras/particao
    SV      flac_part_len, w0
    mov     w0, #0
    str     w0, [sp, #72]           // particao
    GV      w0, flac_order
    str     w0, [sp, #76]           // indice amostra
flac_part_loop:
    ldr     w0, [sp, #72]
    SV      flac_cur_part, w0
    cmp     w0, w26
    b.ge    flac_sub_ok
    // parametro Rice
    cmp     w24, #0
    b.ne    1f
    mov     w0, #4
    mov     w1, #15
    b       2f
1:  mov     w0, #5
    mov     w1, #31
2:  str     w1, [sp, #80]
    bl      flac_bits
    ldr     w1, [sp, #80]
    cmp     w0, w1
    b.eq    flac_escape
    SV      flac_rice_param, w0
    // quantas amostras nesta particao
    bl      flac_part_count         // -> w0
    str     w0, [sp, #80]
    mov     w0, #0
    str     w0, [sp, #84]           // j
flac_res_loop:
    ldr     w0, [sp, #84]
    ldr     w1, [sp, #80]
    cmp     w0, w1
    b.ge    flac_part_next
    GV      w0, flac_rice_param
    bl      flac_rice
    str     w0, [sp, #88]           // residual
    ldr     w0, [sp, #76]
    SV      flac_cur_idx, w0
    bl      flac_predict            // -> w0 predicao p/ [sp,76]
    ldr     w1, [sp, #88]
    add     w0, w0, w1
    ldr     w1, [sp, #76]
    str     w0, [x19, w1, uxtw #2]
    add     w1, w1, #1
    str     w1, [sp, #76]
    ldr     w0, [sp, #84]
    add     w0, w0, #1
    str     w0, [sp, #84]
    b       flac_res_loop
flac_escape:
    mov     w0, #5
    bl      flac_bits
    SV      flac_esc_bits, w0
    bl      flac_part_count
    str     w0, [sp, #80]
    mov     w0, #0
    str     w0, [sp, #84]
flac_esc_loop:
    ldr     w0, [sp, #84]
    ldr     w1, [sp, #80]
    cmp     w0, w1
    b.ge    flac_part_next
    GV      w0, flac_esc_bits
    cbz     w0, 1f
    bl      flac_signed
    b       2f
1:  mov     w0, #0
2:  str     w0, [sp, #88]
    ldr     w0, [sp, #76]
    SV      flac_cur_idx, w0
    bl      flac_predict
    ldr     w1, [sp, #88]
    add     w0, w0, w1
    ldr     w1, [sp, #76]
    str     w0, [x19, w1, uxtw #2]
    add     w1, w1, #1
    str     w1, [sp, #76]
    ldr     w0, [sp, #84]
    add     w0, w0, #1
    str     w0, [sp, #84]
    b       flac_esc_loop
flac_part_next:
    ldr     w0, [sp, #72]
    add     w0, w0, #1
    str     w0, [sp, #72]
    b       flac_part_loop
flac_sub_ok:
    cbz     w21, 2f
    mov     w0, #0
1:  GV      w1, flac_blocksize
    cmp     w0, w1
    b.ge    2f
    ldr     w2, [x19, w0, uxtw #2]
    lsl     w2, w2, w21
    str     w2, [x19, w0, uxtw #2]
    add     w0, w0, #1
    b       1b
2:  mov     w0, #0
    b       flac_sub_ret
flac_sub_fail:
    mov     w0, #-1
flac_sub_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// flac_part_count: amostras na particao actual ([sp+72] do
// chamador nao acessivel -> usa globais flac_cur_part)
// NOTA: flac_subframe guarda particao em pilha; sincronizar:
// ver flac_part_loop (str em pilha) - aqui lemos de global
// actualizado em flac_predict? Simplificacao: contagem a
// partir de flac_part_len/order e indice global de particao
// mantido em flac_cur_part por flac_part_next/loop abaixo.
flac_part_count:
    GV      w0, flac_cur_part
    cbnz    w0, 1f
    GV      w0, flac_part_len
    GV      w1, flac_order
    sub     w0, w0, w1
    ret
1:  GV      w0, flac_part_len
    ret

// flac_predict: predicao p/ amostra flac_cur_idx no plano
// flac_sub_ch. Chamador mantem indice em pilha [sp,76] e
// sincroniza flac_cur_idx antes (ver nota em flac_res_loop).
flac_predict:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GP      x19, md_raw_buf
    GV      w0, flac_sub_ch
    lsl     w0, w0, #18
    add     x19, x19, x0
    GV      w20, flac_cur_idx
    GV      w21, flac_order
    // LPC ou fixed? flac_is_lpc global
    GV      w0, flac_is_lpc
    cbnz    w0, flac_pred_lpc
    cmp     w21, #0
    b.eq    flac_pred_0
    cmp     w21, #1
    b.eq    flac_pred_1
    cmp     w21, #2
    b.eq    flac_pred_2
    cmp     w21, #3
    b.eq    flac_pred_3
    // ordem 4: 4a-6b+4c-d
    sub     w0, w20, #1
    ldr     w0, [x19, w0, uxtw #2]
    lsl     w0, w0, #2
    sub     w1, w20, #2
    ldr     w1, [x19, w1, uxtw #2]
    mov     w2, #6
    mul     w1, w1, w2
    sub     w0, w0, w1
    sub     w1, w20, #3
    ldr     w1, [x19, w1, uxtw #2]
    lsl     w1, w1, #2
    add     w0, w0, w1
    sub     w1, w20, #4
    ldr     w1, [x19, w1, uxtw #2]
    sub     w0, w0, w1
    b       flac_pred_ret
flac_pred_0:
    mov     w0, #0
    b       flac_pred_ret
flac_pred_1:
    sub     w0, w20, #1
    ldr     w0, [x19, w0, uxtw #2]
    b       flac_pred_ret
flac_pred_2:
    sub     w0, w20, #1
    ldr     w0, [x19, w0, uxtw #2]
    lsl     w0, w0, #1
    sub     w1, w20, #2
    ldr     w1, [x19, w1, uxtw #2]
    sub     w0, w0, w1
    b       flac_pred_ret
flac_pred_3:
    sub     w0, w20, #1
    ldr     w0, [x19, w0, uxtw #2]
    mov     w2, #3
    mul     w0, w0, w2
    sub     w1, w20, #2
    ldr     w1, [x19, w1, uxtw #2]
    mul     w1, w1, w2
    sub     w0, w0, w1
    sub     w1, w20, #3
    ldr     w1, [x19, w1, uxtw #2]
    add     w0, w0, w1
    b       flac_pred_ret
flac_pred_lpc:
    mov     x22, #0                 // soma 64b
    mov     w0, #0                  // j
1:  cmp     w0, w21
    b.ge    2f
    sub     w1, w20, w0
    sub     w1, w1, #1
    ldr     w1, [x19, w1, uxtw #2]
    GP      x2, flac_lpc_coef
    ldr     w2, [x2, w0, uxtw #2]
    sxtw    x1, w1
    sxtw    x2, w2
    mul     x1, x1, x2
    add     x22, x22, x1
    add     w0, w0, #1
    b       1b
2:  GV      w0, flac_lpc_shift
    cmp     w0, #0
    b.ge    3f
    neg     w0, w0
    lsl     x22, x22, x0
    b       4f
3:  asr     x22, x22, x0
4:  mov     w0, w22
flac_pred_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- MP3: metadados; AAC: so metadados ----------
// Aqui: ID3v2, frames, bitrate/taxa/canais. O descodificador
// MP3 completo esta em mp3.S (md_mp3_decode). AAC continua so
// metadados ate a proxima versao de codec.
md_mp3_parse:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    mov     x21, x19
    // ID3v2?
    ldrb    w0, [x21]
    cmp     w0, #'I'
    b.ne    mp3_scan
    ldrb    w0, [x21, #1]
    cmp     w0, #'D'
    b.ne    mp3_scan
    ldrb    w0, [x21, #2]
    cmp     w0, #'3'
    b.ne    mp3_scan
    ldrb    w0, [x21, #6]
    and     w0, w0, #0x7F
    lsl     w0, w0, #21
    ldrb    w1, [x21, #7]
    and     w1, w1, #0x7F
    lsl     w1, w1, #14
    orr     w0, w0, w1
    ldrb    w1, [x21, #8]
    and     w1, w1, #0x7F
    lsl     w1, w1, #7
    orr     w0, w0, w1
    ldrb    w1, [x21, #9]
    and     w1, w1, #0x7F
    orr     w0, w0, w1
    add     x21, x21, x0
    add     x21, x21, #10
mp3_scan:
    mov     w0, #0
    SV      md_aud_frames, w0       // frames MPEG
    SV      md_mp3_bitrate, w0
mp3_loop:
    add     x0, x21, #4
    cmp     x0, x20
    b.gt    mp3_done
    ldrb    w0, [x21]
    cmp     w0, #0xFF
    b.ne    mp3_next1
    ldrb    w0, [x21, #1]
    and     w0, w0, #0xE0
    cmp     w0, #0xE0
    b.ne    mp3_next1
    ldrb    w22, [x21, #1]
    lsr     w23, w22, #3
    and     w23, w23, #3            // versao 3=MPEG1 2=MPEG2 0=2.5
    cmp     w23, #1
    b.eq    mp3_next1
    lsr     w0, w22, #1
    and     w0, w0, #3              // layer 1=III
    cmp     w0, #1
    b.ne    mp3_next1
    ldrb    w24, [x21, #2]
    lsr     w0, w24, #4             // indice bitrate
    cbz     w0, mp3_next1
    cmp     w0, #15
    b.eq    mp3_next1
    // bitrate kbps
    cmp     w23, #3
    b.eq    1f
    GP      x1, mp3_br_v2
    b       2f
1:  GP      x1, mp3_br_v1
2:  ldrh    w1, [x1, w0, uxtw #1]
    SV      md_mp3_bitrate, w1
    lsr     w0, w24, #2
    and     w0, w0, #3              // indice taxa
    cmp     w0, #3
    b.eq    mp3_next1
    cmp     w23, #3
    b.eq    3f
    cmp     w23, #2
    b.eq    4f
    GP      x1, mp3_rate_25
    b       5f
3:  GP      x1, mp3_rate_v1
    b       5f
4:  GP      x1, mp3_rate_v2
5:  ldr     w1, [x1, w0, uxtw #2]
    SV      md_aud_rate, w1
    ldrb    w0, [x21, #3]
    lsr     w0, w0, #6              // modo canal
    cmp     w0, #3
    b.eq    6f
    mov     w0, #2
    b       7f
6:  mov     w0, #1
7:  SV      md_aud_ch, w0
    // tamanho frame = 144*br*1000/rate + padding (MPEG1)
    // MPEG2/2.5 L3: 72*...
    GV      w0, md_mp3_bitrate
    mov     w1, #1000
    mul     w0, w0, w1
    cmp     w23, #3
    b.eq    8f
    mov     w1, #72
    b       9f
8:  mov     w1, #144
9:  mul     w0, w0, w1
    GV      w1, md_aud_rate
    udiv    w0, w0, w1
    lsr     w1, w24, #1
    and     w1, w1, #1
    add     w0, w0, w1              // +padding
    cmp     w0, #24
    b.lt    mp3_next1
    GV      w1, md_aud_frames
    add     w1, w1, #1
    SV      md_aud_frames, w1
    add     x21, x21, x0
    b       mp3_loop
mp3_next1:
    add     x21, x21, #1
    b       mp3_loop
mp3_done:
    GV      w0, md_aud_frames
    cbz     w0, mp3_fail
    mov     w0, #3
    SV      md_aud_fmt, w0
    mov     w0, #0
    b       mp3_ret
mp3_fail:
    mov     w0, #-1
mp3_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

md_aac_parse:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    mov     x21, x19
    mov     w0, #0
    SV      md_aud_frames, w0
aac_loop:
    add     x0, x21, #7
    cmp     x0, x20
    b.gt    aac_done
    ldrb    w0, [x21]
    cmp     w0, #0xFF
    b.ne    aac_next1
    ldrb    w0, [x21, #1]
    and     w0, w0, #0xF0
    cmp     w0, #0xF0
    b.ne    aac_next1
    // ADTS: profile(2) rate_idx(4) private(1) ch(3)
    ldrb    w0, [x21, #2]
    lsr     w1, w0, #2
    and     w1, w1, #15
    cmp     w1, #12
    b.gt    aac_next1
    GP      x2, aac_rates
    ldr     w1, [x2, w1, uxtw #2]
    SV      md_aud_rate, w1
    ldrb    w0, [x21, #2]
    and     w0, w0, #1
    lsl     w0, w0, #2
    ldrb    w1, [x21, #3]
    lsr     w1, w1, #6
    orr     w0, w0, w1
    SV      md_aud_ch, w0
    // frame length 13 bits
    ldrb    w0, [x21, #3]
    and     w0, w0, #3
    lsl     w0, w0, #11
    ldrb    w1, [x21, #4]
    lsl     w1, w1, #3
    orr     w0, w0, w1
    ldrb    w1, [x21, #5]
    lsr     w1, w1, #5
    orr     w0, w0, w1
    cmp     w0, #7
    b.lt    aac_next1
    GV      w1, md_aud_frames
    add     w1, w1, #1
    SV      md_aud_frames, w1
    add     x21, x21, x0
    b       aac_loop
aac_next1:
    add     x21, x21, #1
    b       aac_loop
aac_done:
    GV      w0, md_aud_frames
    cbz     w0, aac_fail
    mov     w0, #4
    SV      md_aud_fmt, w0
    mov     w0, #0
    b       aac_ret
aac_fail:
    mov     w0, #-1
aac_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_music_parse: por extensao/magic -> w0=0 ok
md_music_parse:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #0
    SV      md_aac_error, w0
    GP      x19, md_file_buf
    ldrb    w0, [x19]
    cmp     w0, #'R'
    b.eq    1f
    cmp     w0, #'f'
    b.eq    2f
    // MP3 ou AAC por extensao do nome
    GP      x0, md_file_name
    GP      x1, md_ext_aac
    bl      md_ext_is
    cbnz    w0, 3f
    GP      x0, md_file_name
    GP      x1, md_ext_m4a
    bl      md_ext_is
    cbnz    w0, 3f
    // M4A/MP4 sem extensao certa: magic ftyp no offset 4
    ldrb    w0, [x19, #4]
    cmp     w0, #'f'
    b.ne    5f
    ldrb    w0, [x19, #5]
    cmp     w0, #'t'
    b.ne    5f
    ldrb    w0, [x19, #6]
    cmp     w0, #'y'
    b.ne    5f
    ldrb    w0, [x19, #7]
    cmp     w0, #'p'
    b.eq    3f
5:
    bl      md_mp3_parse
    cbnz    w0, 4f
    bl      md_mp3_decode
    b       4f
1:  bl      md_wav_parse
    b       4f
2:  bl      md_flac_decode
    b       4f
3:  bl      md_aac_decode
4:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// MIDI SMF 0/1: ate 16 pistas, tempo, running status.
// Estado por pista (32B): ptr,end,running,next_tick,feito
// ------------------------------------------------------------
md_midi_load:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    cmp     w0, #14
    b.lt    midi_fail
    mov     x0, x19
    GP      x1, md_cc_mthd
    bl      md_fourcc_is
    cbz     w0, midi_fail
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0                 // tamanho cabecalho
    add     x0, x19, #8
    bl      md_be16
    SV      midi_format, w0
    cmp     w0, #1
    b.gt    midi_fail               // formato 2 nao
    add     x0, x19, #10
    bl      md_be16
    SV      midi_ntracks, w0
    cmp     w0, #16
    b.gt    midi_fail
    cbz     w0, midi_fail
    add     x0, x19, #12
    bl      md_be16
    tst     w0, #0x8000
    b.ne    midi_fail               // SMPTE nao suportado
    cbz     w0, midi_fail
    SV      midi_div, w0
    add     x21, x19, x21
    add     x21, x21, #8            // primeira pista
    mov     w22, #0                 // pista
    mov     w23, #0                 // tick total max
midi_track_scan:
    GV      w0, midi_ntracks
    cmp     w22, w0
    b.ge    midi_scan_done
    add     x0, x21, #8
    cmp     x0, x20
    b.gt    midi_fail
    mov     x0, x21
    GP      x1, md_cc_mtrk
    bl      md_fourcc_is
    cbz     w0, midi_fail
    add     x0, x21, #4
    bl      md_be32
    mov     w24, w0                 // tamanho pista
    add     x0, x21, #8
    GP      x1, midi_tracks
    lsl     w2, w22, #5
    add     x1, x1, x2
    str     x0, [x1]                // ptr
    add     x0, x0, w24, uxtw
    str     x0, [x1, #8]            // end
    str     wzr, [x1, #16]          // running
    str     wzr, [x1, #20]          // next_tick (preencher ja)
    str     wzr, [x1, #24]          // feito
    // somar deltas p/ duracao total (varredura leve)
    add     x0, x21, #8
    add     x1, x0, w24, uxtw
    bl      midi_track_ticks        // x0=inicio x1=end -> w0
    cmp     w0, w23
    b.le    1f
    mov     w23, w0
1:  add     x21, x21, #8
    add     x21, x21, w24, uxtw
    add     w22, w22, #1
    b       midi_track_scan
midi_scan_done:
    SV      midi_total_ticks, w23
    mov     w0, #0
    SV      midi_playing, w0
    SV      midi_cur_tick, w0
    movz    w0, #41248
    movk    w0, #7, lsl #16
    SV      midi_tempo, w0
    mov     w0, #0
    b       midi_ret
midi_fail:
    mov     w0, #-1
midi_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// midi_vlq: x0=ptr x1=end -> w0=valor x1=ptr apos
midi_vlq:
    mov     w2, #0
    mov     w3, #0
1:  cmp     x0, x1
    b.ge    2f
    cmp     w3, #4
    b.ge    2f
    ldrb    w4, [x0], #1
    lsl     w2, w2, #7
    and     w5, w4, #0x7F
    orr     w2, w2, w5
    add     w3, w3, #1
    tst     w4, #0x80
    b.ne    1b
2:  mov     x1, x0
    mov     w0, w2
    ret

// midi_track_ticks: x0=inicio x1=end -> w0=soma deltas
midi_track_ticks:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0                 // total
    mov     w22, #0                 // running
1:  cmp     x19, x20
    b.ge    9f
    mov     x0, x19
    mov     x1, x20
    bl      midi_vlq
    add     w21, w21, w0
    mov     x19, x1
    cmp     x19, x20
    b.ge    9f
    ldrb    w23, [x19]
    tst     w23, #0x80
    b.eq    2f
    mov     w22, w23
    add     x19, x19, #1
    b       3f
2:  mov     w23, w22
3:  cmp     w23, #0xFF
    b.eq    4f
    cmp     w23, #0xF0
    b.eq    5f
    cmp     w23, #0xF7
    b.eq    5f
    and     w0, w23, #0xF0
    cmp     w0, #0xC0
    b.eq    6f
    cmp     w0, #0xD0
    b.eq    6f
    add     x19, x19, #2
    b       1b
6:  add     x19, x19, #1
    b       1b
4:  add     x19, x19, #1            // tipo meta
    mov     x0, x19
    mov     x1, x20
    bl      midi_vlq
    add     x19, x1, w0, uxtw
    b       1b
5:  mov     x0, x19
    mov     x1, x20
    bl      midi_vlq
    add     x19, x1, w0, uxtw
    b       1b
9:  mov     w0, w21
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// midi_start: recomecar do inicio
midi_start:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    // repor ptrs: reler cabecalho (file_buf continua carregado)
    bl      md_midi_load
    cbnz    w0, 9f
    // ler primeiro delta de cada pista
    mov     w19, #0
1:  GV      w0, midi_ntracks
    cmp     w19, w0
    b.ge    2f
    GP      x20, midi_tracks
    lsl     w0, w19, #5
    add     x20, x20, x0
    ldr     x0, [x20]
    ldr     x1, [x20, #8]
    bl      midi_vlq
    str     x1, [x20]
    str     w0, [x20, #20]
    add     w19, w19, #1
    b       1b
2:  bl      md_now_ms
    SV      midi_last_ms, x0
    mov     w0, #0
    SV      midi_cur_tick, w0
    SV      midi_rem, w0
    movz    w0, #41248
    movk    w0, #7, lsl #16
    SV      midi_tempo, w0
    mov     w0, #1
    SV      midi_playing, w0
    mov     w0, #0
9:  ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

midi_stop:
    stp     x29, x30, [sp, #-16]!
    mov     w0, #0
    SV      midi_playing, w0
    bl      sound_voices_off
    ldp     x29, x30, [sp], #16
    ret

// midi_tick: avanca conforme relogio; processa eventos
midi_tick:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GV      w0, midi_playing
    cbz     w0, midi_tick_ret
    bl      md_now_ms
    GV      x1, midi_last_ms
    sub     x2, x0, x1              // dt ms
    SV      midi_last_ms, x0
    cmp     x2, #0
    b.le    midi_process
    cmp     x2, #1000
    b.le    1f
    mov     x2, #1000
1:  // ticks += dt*1000*div/tempo (+ resto)
    GV      w0, midi_div
    mul     x2, x2, x0
    mov     x0, #1000
    mul     x2, x2, x0
    GV      w0, midi_rem
    add     x2, x2, x0
    GV      w0, midi_tempo
    udiv    x1, x2, x0
    msub    x2, x1, x0, x2
    SV      midi_rem, w2
    GV      w0, midi_cur_tick
    add     w0, w0, w1
    SV      midi_cur_tick, w0
midi_process:
    mov     w19, #0                 // alguma pista viva?
    mov     w20, #0                 // pista
midi_proc_loop:
    GV      w0, midi_ntracks
    cmp     w20, w0
    b.ge    midi_proc_done
    GP      x21, midi_tracks
    lsl     w0, w20, #5
    add     x21, x21, x0
    ldr     w0, [x21, #24]
    cbnz    w0, midi_proc_next
    mov     w19, #1
midi_ev_loop:
    ldr     w0, [x21, #20]
    GV      w1, midi_cur_tick
    cmp     w0, w1
    b.gt    midi_proc_next
    ldr     x0, [x21]
    ldr     x1, [x21, #8]
    cmp     x0, x1
    b.ge    midi_track_done
    bl      midi_event              // x21=pista; avanca ptr/delta
    b       midi_ev_loop
midi_track_done:
    mov     w0, #1
    str     w0, [x21, #24]
midi_proc_next:
    add     w20, w20, #1
    b       midi_proc_loop
midi_proc_done:
    cbnz    w19, midi_tick_ret
    // fim: verificar se todas feitas
    mov     w20, #0
1:  GV      w0, midi_ntracks
    cmp     w20, w0
    b.ge    2f
    GP      x21, midi_tracks
    lsl     w0, w20, #5
    add     x21, x21, x0
    ldr     w0, [x21, #24]
    cbz     w0, midi_tick_ret
    add     w20, w20, #1
    b       1b
2:  bl      midi_stop
midi_tick_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// midi_event: x21=pista; processa 1 evento + le delta seguinte
midi_event:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x21
    ldr     x20, [x19]              // ptr
    ldr     x22, [x19, #8]          // end
    ldrb    w0, [x20]
    tst     w0, #0x80
    b.eq    1f
    str     w0, [x19, #16]          // running = status
    add     x20, x20, #1
    b       2f
1:  ldr     w0, [x19, #16]
2:  mov     w21, w0                 // status
    cmp     w21, #0xFF
    b.eq    midi_ev_meta
    cmp     w21, #0xF0
    b.eq    midi_ev_sysex
    cmp     w21, #0xF7
    b.eq    midi_ev_sysex
    and     w0, w21, #0xF0
    cmp     w0, #0x90
    b.eq    midi_ev_noteon
    cmp     w0, #0x80
    b.eq    midi_ev_noteoff
    cmp     w0, #0xC0
    b.eq    midi_ev_1byte
    cmp     w0, #0xD0
    b.eq    midi_ev_1byte
    add     x20, x20, #2            // outros: 2 bytes dados
    b       midi_ev_delta
midi_ev_1byte:
    add     x20, x20, #1
    b       midi_ev_delta
midi_ev_noteon:
    ldrb    w0, [x20]
    ldrb    w1, [x20, #1]
    add     x20, x20, #2
    cbz     w1, midi_note_off_do
    and     w2, w21, #15
    cmp     w2, #9
    b.eq    midi_ev_delta           // bateria: ignorar
    str     w0, [sp, #40]
    str     w1, [sp, #44]
    // onda por canal: midi_wave global se definido, senao ch%3
    GV      w2, midi_wave
    cmp     w2, #3
    b.lt    1f
    and     w2, w21, #15
    mov     w3, #3
    udiv    w4, w2, w3
    msub    w2, w4, w3, w2
1:  ldr     w0, [sp, #40]
    ldr     w1, [sp, #44]
    SV      midi_last_note, w0
    bl      sound_voice_on
    b       midi_ev_delta
midi_ev_noteoff:
    ldrb    w0, [x20]
    add     x20, x20, #2
midi_note_off_do:
    bl      sound_voice_off
    b       midi_ev_delta
midi_ev_meta:
    ldrb    w0, [x20], #1           // tipo
    str     w0, [sp, #40]
    mov     x0, x20
    mov     x1, x22
    bl      midi_vlq
    mov     x20, x1
    mov     w1, w0                  // comprimento
    ldr     w0, [sp, #40]
    cmp     w0, #0x51               // tempo
    b.ne    1f
    cmp     w1, #3
    b.ne    1f
    ldrb    w0, [x20]
    lsl     w0, w0, #16
    ldrb    w2, [x20, #1]
    orr     w0, w0, w2, lsl #8
    ldrb    w2, [x20, #2]
    orr     w0, w0, w2
    cbz     w0, 1f
    SV      midi_tempo, w0
1:  cmp     w0, #0x2F
    b.ne    2f
    mov     w0, #1
    str     w0, [x19, #24]
2:  add     x20, x20, x1
    b       midi_ev_delta
midi_ev_sysex:
    mov     x0, x20
    mov     x1, x22
    bl      midi_vlq
    add     x20, x1, w0, uxtw
    b       midi_ev_delta
midi_ev_delta:
    str     x20, [x19]
    cmp     x20, x22
    b.ge    midi_ev_done
    mov     x0, x20
    mov     x1, x22
    bl      midi_vlq
    str     x1, [x19]
    ldr     w1, [x19, #20]
    add     w1, w1, w0
    str     w1, [x19, #20]
    b       midi_ev_ret
midi_ev_done:
    mov     w0, #1
    str     w0, [x19, #24]
midi_ev_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Video: MJPEG em AVI (tocar/editar), MP4 so metadados.
// H.264 nao descodificado: por software e enorme; a GPU so
// expoe decode via firmware VCHIQ nao documentado.
// ------------------------------------------------------------
// md_avi_parse: x0=buf w1=len x2=tabela frames (512x{off,len})
// -> w0=n frames ou -1; vid_w/h/frame_ms preenchidos
md_avi_parse:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // buf
    add     x20, x19, w1, uxtw      // end
    mov     x26, x2                 // tabela
    cmp     w1, #12
    b.lt    avi_fail
    mov     x0, x19
    GP      x1, md_cc_riff
    bl      md_fourcc_is
    cbz     w0, avi_fail
    add     x0, x19, #8
    GP      x1, md_cc_avi
    bl      md_fourcc_is
    cbz     w0, avi_fail
    mov     w0, #0
    SV      vid_nframes_tmp, w0
    mov     w0, #100
    SV      vid_frame_ms, w0
    add     x21, x19, #12
avi_chunk:
    add     x0, x21, #8
    cmp     x0, x20
    b.gt    avi_done
    ldr     w22, [x21, #4]          // tamanho
    add     x23, x21, #8            // dados
    add     x0, x23, w22, uxtw
    cmp     x0, x20
    b.le    1f
    sub     x0, x20, x23
    mov     w22, w0
1:  mov     x0, x21
    GP      x1, md_cc_list
    bl      md_fourcc_is
    cbnz    w0, avi_list
    mov     x0, x21
    GP      x1, md_cc_avih
    bl      md_fourcc_is
    cbnz    w0, avi_avih
    b       avi_next
avi_avih:
    cmp     w22, #40
    b.lt    avi_next
    ldr     w0, [x23]               // usec/frame
    cbz     w0, 1f
    mov     w1, #1000
    udiv    w0, w0, w1
    cbnz    w0, 2f
    mov     w0, #1
2:  SV      vid_frame_ms, w0
1:  ldr     w0, [x23, #32]
    SV      vid_w, w0
    ldr     w0, [x23, #36]
    SV      vid_h, w0
    b       avi_next
avi_list:
    cmp     w22, #4
    b.lt    avi_next
    mov     x0, x23
    GP      x1, md_cc_movi
    bl      md_fourcc_is
    cbnz    w0, avi_movi
    // hdrl/strl/odml: descer (chunks filhos apos o tipo)
    add     x21, x23, #4
    b       avi_chunk
avi_movi:
    add     x24, x23, #4            // primeiro chunk frame
    add     x25, x23, w22, uxtw      // fim da lista
avi_frame_loop:
    add     x0, x24, #8
    cmp     x0, x25
    b.gt    avi_done
    cmp     x0, x20
    b.gt    avi_done
    ldr     w22, [x24, #4]
    // ##dc ou ##db = video; ##wb audio ignorado
    ldrb    w0, [x24, #2]
    cmp     w0, #'d'
    b.ne    avi_frame_next
    ldrb    w0, [x24, #3]
    cmp     w0, #'c'
    b.eq    1f
    cmp     w0, #'b'
    b.ne    avi_frame_next
1:  GV      w0, vid_nframes_tmp
    cmp     w0, #512
    b.ge    avi_done
    add     x1, x24, #8
    sub     x1, x1, x19             // offset no ficheiro
    lsl     w2, w0, #3
    add     x2, x26, x2
    str     w1, [x2]
    str     w22, [x2, #4]
    add     w0, w0, #1
    SV      vid_nframes_tmp, w0
avi_frame_next:
    add     x24, x24, #8
    add     x24, x24, w22, uxtw
    tst     w22, #1
    b.eq    avi_frame_loop
    add     x24, x24, #1
    b       avi_frame_loop
avi_next:
    add     x21, x23, w22, uxtw
    tst     w22, #1
    b.eq    avi_chunk
    add     x21, x21, #1
    b       avi_chunk
avi_done:
    GV      w0, vid_nframes_tmp
    cbz     w0, avi_fail
    b       avi_ret
avi_fail:
    mov     w0, #-1
avi_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

md_avi_load:
    stp     x29, x30, [sp, #-16]!
    bl      mp4_reset_state          // limpa audio/PTS do MP4
    GP      x0, md_file_buf
    GV      w1, md_file_len
    GP      x2, vid_frames
    bl      md_avi_parse
    cmp     w0, #0
    b.lt    1f
    SV      vid_nframes, w0
    mov     w0, #0
    SV      vid_cur, w0
    SV      vid_in, w0
    GV      w0, vid_nframes
    sub     w0, w0, #1
    SV      vid_out, w0
    mov     w0, #0
    SV      vid_playing, w0
    SV      vid_is_mp4, w0
    SV      vid_join_n, w0
1:  ldp     x29, x30, [sp], #16
    ret

// md_video_show: descodifica frame vid_cur p/ md_img_buf
md_video_show:
    stp     x19, x30, [sp, #-16]!
    GV      w0, vid_nframes
    cbz     w0, 9f
    GV      w0, vid_cur
    GP      x19, vid_frames
    GV      w0, vid_cur
    lsl     w0, w0, #3
    add     x19, x19, x0
    ldr     w1, [x19]
    ldr     w2, [x19, #4]
    GP      x0, md_file_buf
    add     x0, x0, x1
    SV      md_dec_src, x0
    SV      md_dec_len, w2
    bl      md_dec_jpeg
    mov     w1, #0
    SV      md_dec_src, x1
    cbz     w0, 8f
    mov     w0, #-1
    b       10f
8:  mov     w0, #1
    SV      md_img_ok, w0
    mov     w0, #0
    b       10f
9:  mov     w0, #-1
10: ldp     x19, x30, [sp], #16
    ret

// md_avi_build: constroi AVI MJPEG em md_out_buf a partir de
// frames [vid_in..vid_out] do ficheiro actual e, se
// vid_join_n>0, frames da tabela vid_frames2 em md_file2_buf.
// -> w0=tamanho ou -1
md_avi_build:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    GP      x19, md_out_buf
    mov     x20, x19                // cursor
    // cabecalho fixo 232 bytes (RIFF+hdrl+avih+strl+strh+strf+movi)
    GP      x0, avi_header_tmpl
    mov     x1, x0
    mov     x0, x20
    mov     x2, #232
    bl      md_memcpy
    add     x20, x20, #232
    // preencher avih: usec/frame, frames, w, h
    GV      w0, vid_frame_ms
    mov     w1, #1000
    mul     w0, w0, w1
    str     w0, [x19, #32]          // avih+0 (offset 32)
    GV      w0, vid_out
    GV      w1, vid_in
    sub     w0, w0, w1
    add     w0, w0, #1
    GV      w1, vid_join_n
    add     w0, w0, w1
    str     w0, [x19, #48]          // avih total frames @32+16
    str     w0, [x19, #140]         // strh length @108+32
    GV      w0, vid_w
    str     w0, [x19, #64]          // avih w @32+32
    str     w0, [x19, #184]         // strf w
    GV      w0, vid_h
    str     w0, [x19, #68]
    str     w0, [x19, #188]         // strf h
    // strh scale/rate: frame_ms/1000 -> scale=frame_ms rate=1000
    GV      w0, vid_frame_ms
    str     w0, [x19, #128]         // strh scale @108+20
    mov     w0, #1000
    str     w0, [x19, #132]         // strh rate
    // frames do ficheiro actual
    GV      w21, vid_in
avi_build_loop1:
    GV      w0, vid_out
    cmp     w21, w0
    b.gt    avi_build_join
    GP      x0, vid_frames
    lsl     w1, w21, #3
    add     x0, x0, x1
    ldr     w22, [x0]               // offset
    ldr     w23, [x0, #4]           // len
    GP      x0, md_file_buf
    add     x0, x0, x22
    mov     x1, x0
    mov     w2, w23
    mov     x0, x20
    bl      avi_append_frame        // x0=cursor x1=src w2=len -> x0 novo ou 0
    cbz     x0, avi_build_fail
    mov     x20, x0
    add     w21, w21, #1
    b       avi_build_loop1
avi_build_join:
    mov     w21, #0
1:  GV      w0, vid_join_n
    cmp     w21, w0
    b.ge    avi_build_finish
    GP      x0, vid_frames2
    lsl     w1, w21, #3
    add     x0, x0, x1
    ldr     w22, [x0]
    ldr     w23, [x0, #4]
    GP      x0, md_file2_buf
    add     x0, x0, x22
    mov     x1, x0
    mov     w2, w23
    mov     x0, x20
    bl      avi_append_frame
    cbz     x0, avi_build_fail
    mov     x20, x0
    add     w21, w21, #1
    b       1b
avi_build_finish:
    sub     x0, x20, x19            // tamanho total
    sub     w1, w0, #8
    str     w1, [x19, #4]           // RIFF size
    // LIST movi size @224
    sub     w1, w0, #228
    str     w1, [x19, #224]
    b       avi_build_ret
avi_build_fail:
    mov     w0, #-1
avi_build_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// avi_append_frame: x0=cursor x1=src w2=len -> x0=novo cursor
avi_append_frame:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    GP      x0, md_out_buf
    sub     x0, x19, x0
    add     x0, x0, x21
    add     x0, x0, #16
    movz    w1, #0
    movk    w1, #128, lsl #16
    cmp     x0, x1
    b.gt    9f
    GP      x0, md_cc_00dc
    ldr     w0, [x0]
    str     w0, [x19]
    str     w21, [x19, #4]
    add     x0, x19, #8
    mov     x1, x20
    mov     x2, x21
    bl      md_memcpy
    add     x19, x19, #8
    add     x19, x19, x21
    tst     w21, #1
    b.eq    8f
    strb    wzr, [x19], #1
8:  mov     x0, x19
    b       10f
9:  mov     x0, #0
10: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- MP4/H.264: contentor, Annex B, reproducao ----------
// v0.9 frente D (docs/plano-h264.md fase 4). O descodificador
// e das frentes A/B (h264.S/h264_inter.S/h264_deblock.S, ABI em
// ~/workspace/h264-abi.md); aqui NAO se toca nesses arquivos.
//
// API do descodificador chamada daqui (simbolos fracos: se
// h264.S ainda nao estiver ligado ao kernel, o endereco e 0 e
// o aplicativo mostra "H.264 em construcao", nunca finge
// reproducao; quando h264.S for incluido, liga sozinho):
//   h264_reset()                      limpa SPS/PPS/DPB
//   h264_decode_au(x0=ptr, x1=len, w2=modo) -> w0
//       modo 0 = Annex B; 1/2/4 = lengthSize (MP4)
//       w0=0 frame pronto, 1=sem frame (SPS/PPS/SEI),
//       negativo = erro claro do descodificador
//   h264_frame_info() -> x0=largura x1=altura x2=strideY
//       x3=ptrY x4=ptrU x5=ptrV x6=strideC (YUV420p)
//       [convencao confirmada com a frente A em h264.S]
// Matriz de cor nao vem na ABI: usa-se o colr do MP4 quando
// existe; sem ele, BT.601 ate 576 linhas e BT.709 acima.
// Gama limitada por omissao (full range so com colr).
//
// Contentor MP4/MOV: faixa avc1 escolhida entre as faixas,
// tabelas stsz/stco/co64/stsc/stts/stss/ctts materializadas
// em vid_samples[] {off,size,dur,flags(bit0=chave)} de 16B,
// avcC (lengthSize 1/2/4, SPS/PPS guardados em Annex B p/
// enviar apos reset/seek). ctts com offsets != 0 (fatias B)
// = erro claro nesta fase. Leitura em fluxo do PiOSFS via
// fs_read_at (amostra a amostra; so o moov vai p/ RAM, teto
// 8 MB): o limite de arquivo em memoria nao se aplica a
// video MP4/H.264. Offsets sao u32 (fs_read_at): arquivo
// >= 4 GB = erro claro. Tetos: 32768 amostras (~18 min a
// 30 fps), 8192 chunks, amostra/AU ate 4 MB.
.equ VID_MAX_SAMPLES, 32768
.equ VID_MAX_CHUNKS, 8192
.equ VID_MAX_STSC, 1024
.equ VID_MAX_STTS, 1024
.equ VID_MAX_STSS, 8192
.equ VID_AU_CAP, 4194304
.equ VID_KIND_AVI, 0
.equ VID_KIND_MP4, 1
.equ VID_KIND_ANNEXB, 2
// Fase 7: faixa de audio do MP4 (tabelas proprias, mesmo
// formato de amostra {off,size,dur,flags} de 16B)
.equ AUD_MAX_SAMPLES, 32768
.equ AUD_MAX_CHUNKS, 8192
.equ AUD_MAX_STSC, 1024
.equ AUD_MAX_STTS, 1024
.equ AUD_SAMP_CAP, 262144       // maior amostra de audio
.equ AUD_CODEC_NONE, 0
.equ AUD_CODEC_AAC, 1
.equ AUD_CODEC_MP3, 2
.equ AUD_CODEC_UNSUP, 3         // faixa presente, codec fora
.equ AUD_ERR_NONE, 0
.equ AUD_ERR_TABLES, 1
.equ AUD_ERR_CODEC, 2           // codec/ASC nao suportado
.equ AUD_ERR_CAP, 3
.equ AUD_ERR_DECODE, 4
.equ AUD_ERR_READ, 5
// erros do contentor (mp4_err) e da reproducao (vid_h264_err)
.equ MP4_ERR_NONE, 0
.equ MP4_ERR_NO_AVC1, 1        // sem faixa avc1
.equ MP4_ERR_TABLES, 2         // tabelas em falta/invalidas
.equ MP4_ERR_CTTS, 3           // ctts != 0 (fatias B)
.equ MP4_ERR_CAP, 4            // teto de amostras/chunks/AU
.equ MP4_ERR_AVCC, 5           // avcC invalido/sem SPS-PPS
.equ MP4_ERR_OFFSET, 6         // offset fora do arquivo
.equ MP4_ERR_MOOV, 7           // moov > 8 MB
.equ MP4_ERR_CODEC, 8          // codec da faixa nao e avc1
.equ MP4_ERR_LENGTHSIZE, 9     // lengthSize 3 (invalido)
.equ MD_H264_ERR_NODEC, -100   // descodificador nao ligado
.equ MD_H264_ERR_AU, -101      // amostra maior que o buffer
.equ MD_H264_ERR_READ, -102    // leitura da amostra falhou
.equ MD_H264_ERR_FRAME, -103   // frame_info invalido
.weak h264_reset
.weak h264_decode_au
.weak h264_frame_info

// md_h264_available -> w0=1 se o descodificador esta ligado
md_h264_available:
    ldr     x0, =h264_decode_au  // fraco: 0 se ausente
    cmp     x0, #0
    cset    w0, ne
    ret

md_h264_reset_wrap:
    ldr     x9, =h264_reset  // fraco: 0 se ausente
    cbz     x9, 1f
    br      x9
1:  ret

// md_h264_decode: x0=ptr x1=len w2=modo -> w0 (ABI acima)
md_h264_decode:
    ldr     x9, =h264_decode_au  // fraco: 0 se ausente
    cbz     x9, 1f
    br      x9
1:  mov     w0, #MD_H264_ERR_NODEC
    ret

// md_h264_frame_info: -> w0=0 ok (vid_fi_* preenchidos)
md_h264_frame_info:
    stp     x19, x30, [sp, #-16]!
    ldr     x9, =h264_frame_info  // fraco: 0 se ausente
    cbz     x9, 9f
    blr     x9
    SV      vid_fi_w, w0
    SV      vid_fi_h, w1
    SV      vid_fi_stride, w2
    SV      vid_fi_y, x3
    SV      vid_fi_u, x4
    SV      vid_fi_v, x5
    SV      vid_fi_stride_c, w6
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
9:  mov     w0, #MD_H264_ERR_NODEC
    ldp     x19, x30, [sp], #16
    ret
    .ltorg

// ------------------------------------------------------------
// Fonte de video: memoria (md_file_buf) ou arquivo PiOSFS
// em fluxo (vid_path_buf + fs_read_at). Sem carregar o
// arquivo inteiro: e assim que cai o limite p/ video.
// ------------------------------------------------------------
// md_vid_read_at: x0=dst w1=offset w2=len -> w0=bytes ou -1
md_vid_read_at:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    GV      w0, vid_src_file
    cbnz    w0, 1f
    // memoria: clamp a md_file_len
    GV      w0, md_file_len
    cmp     w20, w0
    b.hs    8f
    sub     w0, w0, w20
    cmp     w21, w0
    b.le    2f
    mov     w21, w0
2:  GP      x1, md_file_buf
    add     x1, x1, x20
    mov     x0, x19
    mov     x2, x21
    bl      md_memcpy
    mov     w0, w21
    b       9f
1:  GP      x0, vid_path_buf
    mov     x1, x19
    mov     w2, w21
    mov     w3, w20
    bl      fs_read_at
    b       9f
8:  mov     w0, #0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_vid_resolve_path: x0=nome base -> w0=0 se existe no
// PiOSFS (com permissao); preenche vid_path_buf (caminho
// completo via fs_path_of), vid_file_size e vid_src_file=1.
// Nomes duplicados em pastas diferentes: primeiro com
// permissao, como o fallback legado do fs_read_file.
md_vid_resolve_path:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     w0, #0
    SV      vid_src_file, w0
    bl      fs_mount
    cbnz    w0, 9f
    GV      w20, fs_slots
    GP      x21, fs_table
    mov     w22, #0
1:  cmp     w22, w20
    b.ge    9f
    ldrb    w0, [x21]
    cbz     w0, 2f
    ldr     w0, [x21, #268]         // tipo: 1=pasta
    cbnz    w0, 2f
    mov     x0, x21
    mov     x1, x19
    bl      strcmp
    cbnz    w0, 2f
    mov     x0, x21
    bl      md_in_system_or_trash
    cbnz    w0, 2f
    mov     x0, x21
    bl      fs_entry_id
    mov     w23, w0
    mov     w1, #0
    bl      fs_perm_id
    cbz     w0, 2f
    ldr     x0, [x21, #256]         // tamanho u64
    movz    x1, #65535
    movk    x1, #65535, lsl #16
    cmp     x0, x1
    b.hi    9f                      // >=4GB: fs_read_at u32
    SV      vid_file_size, w0
    mov     w0, w23
    GP      x1, vid_path_buf
    mov     w2, #1024
    bl      fs_path_of
    cmp     w0, #0
    b.lt    9f
    mov     w0, #1
    SV      vid_src_file, w0
    mov     w0, #0
    b       10f
2:  add     x21, x21, #288
    add     w22, w22, #1
    b       1b
9:  mov     w0, #-1
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Parser MP4: caixas com limites verificados em cada leitura
// ------------------------------------------------------------
// mp4_box_hdr: x0=ptr x1=end -> w0=0 ok / -1 fim ou invalido
//   x2=box_end (clamp ao pai) w3=tamanho do cabecalho (8/16)
//   tipo em [x0,#4]; tamanho 0 = ate ao fim; largesize com
//   parte alta != 0 = caixa saltada (w0=1, x2=end do pai)
mp4_box_hdr:
    add     x2, x0, #8
    cmp     x2, x1
    b.gt    9f
    ldr     w2, [x0]
    rev     w2, w2                  // tamanho BE
    cmp     w2, #1
    b.eq    1f
    cbz     w2, 2f
    cmp     w2, #8
    b.lt    9f
    mov     w3, #8
    add     x2, x0, w2, uxtw
    cmp     x2, x1
    b.le    8f
    mov     x2, x1
    b       8f
2:  mov     w3, #8
    mov     x2, x1
    b       8f
1:  add     x2, x0, #16
    cmp     x2, x1
    b.gt    9f
    ldr     w2, [x0, #8]
    rev     w2, w2
    cbnz    w2, 3f                  // >4GB: saltar rama
    ldr     w2, [x0, #12]
    rev     w2, w2
    cmp     w2, #16
    b.lt    9f
    mov     w3, #16
    add     x2, x0, w2, uxtw
    cmp     x2, x1
    b.le    8f
    mov     x2, x1
    b       8f
3:  mov     x2, x1
    mov     w3, #16
    mov     w0, #1
    ret
8:  mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

// mp4_fail: w0=codigo -> guarda mp4_err, devolve -1
mp4_fail:
    SV      mp4_err, w0
    mov     w0, #-1
    ret

// mp4_reset_state: limpa estado do contentor/reproducao
mp4_reset_state:
    mov     w0, #0
    SV      mp4_err, w0
    SV      mp4_dur_s, w0
    SV      mp4_w, w0
    SV      mp4_h, w0
    SV      mp4_tracks, w0
    SV      mp4_timescale, w0
    SV      mp4_length_size, w0
    SV      mp4_profile, w0
    SV      mp4_level, w0
    SV      mp4_matrix, w0
    SV      mp4_full_range, w0
    SV      mp4_spspps_len, w0
    SV      mp4_nsamp, w0
    SV      mp4_nchunks, w0
    SV      mp4_nstsc, w0
    SV      mp4_nstts, w0
    SV      mp4_nstss, w0
    SV      mp4_has_stss, w0
    SV      mp4_ctts_nonzero, w0
    SV      mp4_stsz_fixed, w0
    SV      mp4_fps_x100, w0
    SV      vid_w, w0
    SV      vid_h, w0
    SV      vid_nframes, w0
    SV      vid_cur, w0
    SV      vid_in, w0
    SV      vid_out, w0
    SV      vid_playing, w0
    SV      vid_next, w0
    SV      vid_dropped, w0
    SV      vid_h264_err, w0
    SV      vid_send_spspps, w0
    SV      md_img_ok, w0
    mov     w0, #100
    SV      vid_frame_ms, w0
    mov     x0, #0
    SV      mp4_dur_ticks, x0
    SV      mp4_trak_ptr, x0
    SV      mp4_trak_end, x0
    SV      aud_trak_ptr, x0
    SV      aud_trak_end, x0
    SV      vid_next_pts_ticks, x0
    SV      vid_start_ms, x0
    SV      aud_dur_ticks, x0
    SV      aud_seg_frames, x0
    mov     w0, #0
    SV      mp4_movie_timescale, w0
    SV      aud_present, w0
    SV      aud_codec, w0
    SV      aud_err, w0
    SV      aud_timescale, w0
    SV      aud_rate, w0
    SV      aud_ch, w0
    SV      aud_out_ch, w0
    SV      aud_sf_index, w0
    SV      aud_chan_config, w0
    SV      aud_nsamp, w0
    SV      aud_nsamp_total, w0
    SV      aud_nchunks, w0
    SV      aud_nstsc, w0
    SV      aud_nstts, w0
    SV      aud_stsz_fixed, w0
    SV      aud_delay_ms, w0
    SV      aud_skip_frames, w0
    SV      aud_silence_frames, w0
    SV      aud_clock_offset, w0
    SV      aud_total_frames, w0
    SV      aud_write_frame, w0
    SV      aud_valid_from, w0
    SV      aud_next_samp, w0
    SV      aud_skip_left, w0
    SV      aud_started, w0
    SV      aud_ended, w0
    SV      aud_buffering, w0
    SV      aud_truncated, w0
    SV      aud_decoded_samps, w0
    SV      aud_underruns, w0
    SV      aud_pending_frame, w0
    SV      aud_mp3_ready, w0
    GP      x0, aud_codec_cc
    str     xzr, [x0]
    GP      x0, mp4_codec
    str     xzr, [x0]
    ret

// md_mp4_parse_buf: x0=buf w1=len x2=tamanho do arquivo
// (0 = len; com streaming o buf e so o moov e x2 e o total)
// -> w0=0 ok / -1 com mp4_err. Preenche vid_samples etc.
md_mp4_parse_buf:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    add     x20, x19, w1, uxtw
    mov     w21, w2
    cbnz    w21, 1f
    mov     w21, w1
1:  SV      vid_file_size, w21
    mov     w0, #VID_KIND_MP4
    SV      vid_kind, w0
    mov     w0, #1
    SV      vid_is_mp4, w0
    bl      mp4_reset_state
    cmp     w1, #8
    b.lt    mp4_parse_bad
    // passagem 1: mvhd + contar faixas + achar trak avc1
    mov     x0, x19
    mov     x1, x20
    bl      mp4_walk_top
    GV      x0, mp4_trak_ptr
    cbz     x0, mp4_parse_noavc
    // passagem 2: tabelas da faixa escolhida
    GV      x0, mp4_trak_ptr
    GV      x1, mp4_trak_end
    mov     w2, #0
    bl      mp4_walk_trak
    cbnz    w0, mp4_parse_ret       // mp4_err ja guardado
    bl      mp4_build_samples
    cbnz    w0, mp4_parse_ret
    GV      x0, aud_trak_ptr
    cbz     x0, mp4_parse_ret       // sem faixa de audio: mudo
    GV      x1, aud_trak_end
    bl      aud_parse_trak          // erro aqui nao falha o video
    mov     w0, #0
    b       mp4_parse_ret
mp4_parse_noavc:
    GV      w0, mp4_tracks
    cbz     w0, mp4_parse_bad
    mov     w0, #MP4_ERR_NO_AVC1
    bl      mp4_fail
    b       mp4_parse_ret
mp4_parse_bad:
    mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
mp4_parse_ret:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_mp4_parse: assinatura antiga (md_file_buf/len) p/ a UI
// e p/ tools/test_media.py. Fonte = memoria.
md_mp4_parse:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #0
    SV      vid_src_file, w0
    GP      x0, md_file_buf
    GV      w1, md_file_len
    mov     w2, #0
    bl      md_mp4_parse_buf
    ldp     x19, x30, [sp], #16
    ret

// mp4_walk_top: x0=ptr x1=end; moov desce, resto salta.
// (o buf pode ser o arquivo inteiro ou so a caixa moov)
mp4_walk_top:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
1:  mov     x0, x19
    mov     x1, x20
    bl      mp4_box_hdr
    cbnz    w0, 9f
    mov     x21, x2                 // box_end
    mov     w22, w3                 // hdr
    ldr     w0, [x19, #4]
    movz    w1, #28525         // "moov"
    movk    w1, #30319, lsl #16
    cmp     w0, w1
    b.ne    2f
    add     x0, x19, w22, uxtw
    mov     x1, x21
    bl      mp4_walk_moov
2:  mov     x19, x21
    cmp     x19, x20
    b.lt    1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mp4_walk_moov: x0=ptr x1=end (filhos do moov)
mp4_walk_moov:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
1:  mov     x0, x19
    mov     x1, x20
    bl      mp4_box_hdr
    cbnz    w0, 9f
    mov     x21, x2
    mov     w22, w3
    ldr     w23, [x19, #4]
    movz    w1, #30317         // "mvhd"
    movk    w1, #25704, lsl #16
    cmp     w23, w1
    b.ne    2f
    add     x0, x19, w22, uxtw
    sub     x1, x21, x0
    bl      mp4_parse_mvhd
    b       8f
2:  movz    w1, #29300         // "trak"
    movk    w1, #27489, lsl #16
    cmp     w23, w1
    b.ne    8f
    GV      w0, mp4_tracks
    add     w0, w0, #1
    SV      mp4_tracks, w0
    add     x0, x19, w22, uxtw
    mov     x1, x21
    mov     w2, #0
    bl      mp4_trak_scan           // codec/handler da faixa
    GV      w0, mp4_scan_codec
    movz    w1, #30305         // avc1
    movk    w1, #12643, lsl #16
    cmp     w0, w1
    b.ne    21f
    GV      x0, mp4_trak_ptr
    cbnz    x0, 8f                  // video ja escolhido
    SV      mp4_trak_ptr, x19
    SV      mp4_trak_end, x21
    b       8f
21: GV      x0, aud_trak_ptr
    cbnz    x0, 8f                  // audio ja escolhido
    GV      w0, mp4_scan_handler
    movz    w1, #28531         // "soun"
    movk    w1, #28277, lsl #16
    cmp     w0, w1
    b.eq    22f
    GV      w0, mp4_scan_codec      // sem hdlr: codec de audio?
    movz    w1, #28781         // mp4a
    movk    w1, #24884, lsl #16
    cmp     w0, w1
    b.eq    22f
    movz    w1, #27950         // .mp3
    movk    w1, #13168, lsl #16
    cmp     w0, w1
    b.ne    8f
22: SV      aud_trak_ptr, x19
    SV      aud_trak_end, x21
8:  mov     x19, x21
    cmp     x19, x20
    b.lt    1b
9:  ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mp4_parse_mvhd: x0=payload x1=len; duracao do filme (s)
mp4_parse_mvhd:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    ldrb    w0, [x19]               // versao
    cbnz    w0, 1f
    cmp     x20, #20
    b.lt    9f
    add     x0, x19, #12
    bl      md_be32
    mov     w1, w0                  // timescale
    SV      mp4_movie_timescale, w0
    add     x0, x19, #16
    str     w1, [sp, #24]
    bl      md_be32                 // duracao
    ldr     w1, [sp, #24]
    cbz     w1, 9f
    udiv    w0, w0, w1
    SV      mp4_dur_s, w0
    b       9f
1:  cmp     w0, #1
    b.ne    9f
    cmp     x20, #32
    b.lt    9f
    add     x0, x19, #20
    bl      md_be32
    mov     w1, w0
    SV      mp4_movie_timescale, w0
    add     x0, x19, #24
    str     w1, [sp, #24]
    bl      md_be32                 // duracao hi
    cbnz    w0, 9f                  // absurdo: ignorar
    add     x0, x19, #28
    bl      md_be32
    ldr     w1, [sp, #24]
    cbz     w1, 9f
    udiv    w0, w0, w1
    SV      mp4_dur_s, w0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mp4_trak_scan: x0=ptr x1=end w2=profundidade; regista em
// mp4_scan_codec o codec da 1a entrada stsd e em
// mp4_scan_handler o handler_type do hdlr (vide/soun/...).
// Regista tambem o primeiro codec visto em mp4_codec (p/ a
// mensagem de erro quando nao ha avc1).
mp4_trak_scan:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w24, w2
    cbnz    w24, 1f
    mov     w0, #0
    SV      mp4_scan_codec, w0
    SV      mp4_scan_handler, w0
1:  cmp     w24, #8
    b.gt    9f
2:  mov     x0, x19
    mov     x1, x20
    bl      mp4_box_hdr
    cbnz    w0, 9f
    mov     x21, x2
    mov     w22, w3
    ldr     w23, [x19, #4]
    // contentores: mdia/minf/stbl
    movz    w1, #25709         // mdia
    movk    w1, #24937, lsl #16
    cmp     w23, w1
    b.eq    3f
    movz    w1, #26989         // minf
    movk    w1, #26222, lsl #16
    cmp     w23, w1
    b.eq    3f
    movz    w1, #29811         // stbl
    movk    w1, #27746, lsl #16
    cmp     w23, w1
    b.ne    4f
3:  add     x0, x19, w22, uxtw
    mov     x1, x21
    add     w2, w24, #1
    bl      mp4_trak_scan
    b       8f
4:  movz    w1, #25704         // hdlr
    movk    w1, #29292, lsl #16
    cmp     w23, w1
    b.ne    5f
    // payload: ver/flags(4) pre_defined(4) handler_type(4)
    add     x0, x19, w22, uxtw
    add     x1, x0, #12
    cmp     x1, x21
    b.gt    8f
    ldr     w0, [x0, #8]
    SV      mp4_scan_handler, w0
    b       8f
5:  movz    w1, #29811         // stsd
    movk    w1, #25715, lsl #16
    cmp     w23, w1
    b.ne    8f
    // payload: ver/flags(4) count(4) entrada(size+codec)
    add     x0, x19, w22, uxtw
    add     x0, x0, #8
    add     x1, x0, #8
    cmp     x1, x21
    b.gt    8f
    ldr     w0, [x0, #4]            // codec da 1a entrada
    SV      mp4_scan_codec, w0
    GP      x1, mp4_codec
    ldr     w2, [x1]
    cbnz    w2, 8f
    str     w0, [x1]
    strb    wzr, [x1, #4]
8:  mov     x19, x21
    cmp     x19, x20
    b.lt    2b
9:  ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mp4_walk_trak: x0=ptr x1=end w2=profundidade -> w0=0/-1
// Percorre a faixa avc1 escolhida (trak/mdia/minf/stbl e
// folhas). Erro numa tabela = mp4_err + -1 (nunca crash).
mp4_walk_trak:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w24, w2
    cmp     w24, #8
    b.gt    9f
1:  mov     x0, x19
    mov     x1, x20
    bl      mp4_box_hdr
    cmp     w0, #0
    b.lt    9f                      // fim da rama
    cbnz    w0, 9f                  // caixa >4GB saltada
    mov     x21, x2                 // box_end
    mov     w22, w3                 // hdr
    ldr     w23, [x19, #4]          // tipo
    // contentores
    movz    w1, #29300         // trak
    movk    w1, #27489, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #25709         // mdia
    movk    w1, #24937, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #26989         // minf
    movk    w1, #26222, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #29811         // stbl
    movk    w1, #27746, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #26980         // dinf (sem tabelas)
    movk    w1, #26222, lsl #16
    cmp     w23, w1
    b.eq    8f
    movz    w1, #25701         // edts: descer p/ o elst
    movk    w1, #29556, lsl #16
    cmp     w23, w1
    b.eq    2f
    // folhas: x0=payload x1=len
    add     x0, x19, w22, uxtw
    sub     x1, x21, x0
    movz    w2, #27508         // tkhd
    movk    w2, #25704, lsl #16
    cmp     w23, w2
    b.eq    3f
    movz    w2, #25709         // mdhd
    movk    w2, #25704, lsl #16
    cmp     w23, w2
    b.eq    4f
    movz    w2, #29811         // stsd
    movk    w2, #25715, lsl #16
    cmp     w23, w2
    b.eq    5f
    movz    w2, #29811         // stts
    movk    w2, #29556, lsl #16
    cmp     w23, w2
    b.eq    6f
    movz    w2, #29795         // ctts
    movk    w2, #29556, lsl #16
    cmp     w23, w2
    b.eq    7f
    movz    w2, #27749         // elst
    movk    w2, #29811, lsl #16
    cmp     w23, w2
    b.eq    12f
    bl      mp4_leaf2               // stss/stsc/stsz/stco/...
    b       10f
3:  bl      mp4_parse_tkhd
    b       10f
4:  bl      mp4_parse_mdhd
    b       10f
5:  bl      mp4_parse_stsd
    b       10f
6:  bl      mp4_parse_stts
    b       10f
7:  bl      mp4_parse_ctts
    b       10f
12: bl      mp4_parse_elst_video
10: cbnz    w0, 11f                 // erro ja com mp4_err
    b       8f
2:  add     x0, x19, w22, uxtw
    mov     x1, x21
    add     w2, w24, #1
    bl      mp4_walk_trak
    cbnz    w0, 11f
8:  mov     x19, x21
    cmp     x19, x20
    b.lt    1b
9:  mov     w0, #0
11: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// mp4_leaf2: w23=tipo x0=payload x1=len -> w0=0/-1
// (chamada de mp4_walk_trak com w23 vivo; preserva x19-x24)
mp4_leaf2:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    movz    w2, #29811         // stss
    movk    w2, #29555, lsl #16
    cmp     w23, w2
    b.eq    1f
    movz    w2, #29811         // stsc
    movk    w2, #25459, lsl #16
    cmp     w23, w2
    b.eq    2f
    movz    w2, #29811         // stsz
    movk    w2, #31347, lsl #16
    cmp     w23, w2
    b.eq    3f
    movz    w2, #29811         // stco
    movk    w2, #28515, lsl #16
    cmp     w23, w2
    b.eq    4f
    movz    w2, #28515         // co64
    movk    w2, #13366, lsl #16
    cmp     w23, w2
    b.eq    5f
    movz    w2, #29811         // stz2: nao suportado
    movk    w2, #12922, lsl #16
    cmp     w23, w2
    b.eq    6f
    mov     w0, #0                  // hdlr/vmhd/...: ignorar
    b       9f
1:  mov     x0, x19
    bl      mp4_parse_stss
    b       9f
2:  mov     x0, x19
    bl      mp4_parse_stsc
    b       9f
3:  mov     x0, x19
    bl      mp4_parse_stsz
    b       9f
4:  mov     x0, x19
    mov     w2, #4
    bl      mp4_parse_chunks
    b       9f
5:  mov     x0, x19
    mov     w2, #8
    bl      mp4_parse_chunks
    b       9f
6:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
9:  ldp     x19, x30, [sp], #16
    ret

// mp4_parse_tkhd: x0=payload x1=len; w/h nos ultimos 8B
mp4_parse_tkhd:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #8
    b.lt    8f
    GV      w0, vid_w
    cbnz    w0, 8f                  // avc1 ja deu dimensoes
    add     x0, x19, x20
    sub     x0, x0, #8
    bl      md_be32
    lsr     w0, w0, #16
    cbz     w0, 8f
    SV      vid_w, w0
    SV      mp4_w, w0
    add     x0, x19, x20
    sub     x0, x0, #4
    bl      md_be32
    lsr     w0, w0, #16
    SV      vid_h, w0
    SV      mp4_h, w0
8:  mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mp4_parse_mdhd: x0=payload x1=len; timescale da faixa
mp4_parse_mdhd:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #4
    b.lt    9f
    ldrb    w0, [x19]
    cbnz    w0, 1f
    cmp     x20, #20
    b.lt    9f
    add     x0, x19, #12
    bl      md_be32
    SV      mp4_timescale, w0
    b       8f
1:  cmp     w0, #1
    b.ne    9f
    cmp     x20, #32
    b.lt    9f
    add     x0, x19, #20
    bl      md_be32
    SV      mp4_timescale, w0
8:  mov     w0, #0
    b       10f
9:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mp4_spspps_append: x0=ptr w1=len -> w0=0/-1
// Acrescenta 00 00 00 01 + NAL a vid_spspps (Annex B).
mp4_spspps_append:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    GV      w0, mp4_spspps_len
    add     w1, w0, #4
    add     w1, w1, w20
    cmp     w1, #4096
    b.gt    9f
    GP      x2, vid_spspps
    add     x2, x2, x0
    strb    wzr, [x2]
    strb    wzr, [x2, #1]
    strb    wzr, [x2, #2]
    mov     w3, #1
    strb    w3, [x2, #3]
    add     x0, x2, #4
    mov     x1, x19
    mov     x2, x20
    bl      md_memcpy
    GV      w0, mp4_spspps_len
    add     w0, w0, #4
    add     w0, w0, w20
    SV      mp4_spspps_len, w0
    mov     w0, #0
    b       10f
9:  mov     w0, #MP4_ERR_AVCC
    bl      mp4_fail
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mp4_parse_avcc: x0=payload x1=len -> w0=0/-1
mp4_parse_avcc:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #7
    b.lt    9f
    ldrb    w0, [x19]               // configurationVersion
    cmp     w0, #1
    b.ne    9f
    ldrb    w0, [x19, #1]
    SV      mp4_profile, w0
    ldrb    w0, [x19, #3]
    SV      mp4_level, w0
    ldrb    w0, [x19, #4]
    and     w0, w0, #3
    add     w0, w0, #1              // lengthSize 1..4
    cmp     w0, #3
    b.eq    8f                      // 3 nao existe na norma
    SV      mp4_length_size, w0
    ldrb    w21, [x19, #5]
    and     w21, w21, #31           // numOfSequenceParameterSets
    cbz     w21, 9f
    mov     w22, #6                 // pos
1:  cbz     w21, 2f
    add     w0, w22, #2
    cmp     w0, w20
    b.gt    9f
    add     x0, x19, x22
    bl      md_be16
    mov     w1, w0                  // SPS len
    add     w22, w22, #2
    add     w0, w22, w1
    cmp     w0, w20
    b.gt    9f
    add     x0, x19, x22
    str     w1, [sp, #40]
    bl      mp4_spspps_append
    cbnz    w0, 10f
    ldr     w1, [sp, #40]
    add     w22, w22, w1
    sub     w21, w21, #1
    b       1b
2:  cmp     w22, w20
    b.ge    9f
    add     x0, x19, x22
    ldrb    w21, [x0]               // numOfPictureParameterSets
    cbz     w21, 9f
    add     w22, w22, #1
3:  cbz     w21, 7f
    add     w0, w22, #2
    cmp     w0, w20
    b.gt    9f
    add     x0, x19, x22
    bl      md_be16
    mov     w1, w0
    add     w22, w22, #2
    add     w0, w22, w1
    cmp     w0, w20
    b.gt    9f
    add     x0, x19, x22
    str     w1, [sp, #40]
    bl      mp4_spspps_append
    cbnz    w0, 10f
    ldr     w1, [sp, #40]
    add     w22, w22, w1
    sub     w21, w21, #1
    b       3b
7:  mov     w0, #0
    b       10f
8:  mov     w0, #MP4_ERR_LENGTHSIZE
    bl      mp4_fail
    b       10f
9:  mov     w0, #MP4_ERR_AVCC
    bl      mp4_fail
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mp4_parse_colr: x0=payload x1=len; nclc -> matriz/gama
mp4_parse_colr:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #10
    b.lt    8f
    ldr     w0, [x19]
    movz    w1, #25454         // "nclc"
    movk    w1, #25452, lsl #16
    cmp     w0, w1
    b.ne    8f                      // prof: ignorar
    add     x0, x19, #8
    bl      md_be16                 // matrix_coefficients
    cmp     w0, #1
    b.ne    1f
    mov     w0, #709
    SV      mp4_matrix, w0
    b       2f
1:  cmp     w0, #5
    b.eq    3f
    cmp     w0, #6
    b.ne    2f
3:  mov     w0, #601
    SV      mp4_matrix, w0
2:  cmp     x20, #11
    b.lt    8f
    ldrb    w0, [x19, #10]          // full_range_flag<<7
    lsr     w0, w0, #7
    SV      mp4_full_range, w0
8:  mov     w0, #0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// mp4_parse_stsd: x0=payload x1=len -> w0=0/-1
// Entrada avc1: w/h be16 @+32/+34, filhos apos 86 bytes
// (avcC obrigatorio, colr opcional).
mp4_parse_stsd:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #16
    b.lt    9f
    add     x0, x19, #4
    bl      md_be32                 // entry_count
    cbz     w0, 9f
    add     x21, x19, #8            // entrada
    bl      md_be32_x21
    mov     w22, w0                 // entry size
    cmp     w22, #86
    b.lt    9f
    add     x0, x21, x22
    add     x1, x19, x20
    cmp     x0, x1
    b.gt    9f
    ldr     w0, [x21, #4]
    GP      x1, mp4_codec
    str     w0, [x1]
    strb    wzr, [x1, #4]
    movz    w1, #30305         // avc1
    movk    w1, #12643, lsl #16
    cmp     w0, w1
    b.ne    8f
    add     x0, x21, #32
    bl      md_be16
    SV      vid_w, w0
    SV      mp4_w, w0
    add     x0, x21, #34
    bl      md_be16
    SV      vid_h, w0
    SV      mp4_h, w0
    // filhos da entrada
    add     x23, x21, #86
    add     x20, x21, x22           // fim da entrada
1:  mov     x0, x23
    mov     x1, x20
    bl      mp4_box_hdr
    cbnz    w0, 7f
    mov     x21, x2                 // box_end (reusa)
    mov     w22, w3
    ldr     w0, [x23, #4]
    movz    w1, #30305         // avcC
    movk    w1, #17251, lsl #16
    cmp     w0, w1
    b.eq    2f
    movz    w1, #28515         // colr
    movk    w1, #29292, lsl #16
    cmp     w0, w1
    b.eq    3f
    b       6f
2:  add     x0, x23, w22, uxtw
    sub     x1, x21, x0
    bl      mp4_parse_avcc
    cbnz    w0, 10f
    b       6f
3:  add     x0, x23, w22, uxtw
    sub     x1, x21, x0
    bl      mp4_parse_colr
6:  mov     x23, x21
    cmp     x23, x20
    b.lt    1b
7:  GV      w0, mp4_length_size
    cbz     w0, 9f                  // sem avcC
    mov     w0, #0
    b       10f
8:  mov     w0, #MP4_ERR_CODEC
    bl      mp4_fail
    b       10f
9:  mov     w0, #MP4_ERR_AVCC
    bl      mp4_fail
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// md_be32_x21: be32 em [x21] (atalho local do stsd)
md_be32_x21:
    mov     x0, x21
    b       md_be32

// mp4_parse_stts: x0=payload x1=len -> w0=0/-1
// Guarda pares (count,delta) e soma mp4_dur_ticks.
mp4_parse_stts:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #8
    b.lt    9f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0                 // entry_count
    cmp     w21, #VID_MAX_STTS
    b.gt    8f
    lsl     w0, w21, #3
    add     w0, w0, #8
    cmp     w0, w20
    b.gt    9f
    SV      mp4_nstts, w21
    mov     w22, #0                 // i
    mov     x23, #0                 // ticks total
1:  cmp     w22, w21
    b.ge    7f
    add     x0, x19, #8
    add     x0, x0, w22, uxtw #3
    bl      md_be32
    mov     w1, w0                  // count
    add     x0, x19, #12
    add     x0, x0, w22, uxtw #3
    str     w1, [sp, #48]
    bl      md_be32
    mov     w2, w0                  // delta
    ldr     w1, [sp, #48]
    GP      x0, vid_stts
    add     x0, x0, w22, uxtw #3
    str     w1, [x0]
    str     w2, [x0, #4]
    umull   x0, w1, w2
    add     x23, x23, x0
    add     w22, w22, #1
    b       1b
7:  SV      mp4_dur_ticks, x23
    mov     w0, #0
    b       10f
8:  mov     w0, #MP4_ERR_CAP
    bl      mp4_fail
    b       10f
9:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mp4_parse_ctts: x0=payload x1=len -> w0=0/-1
// So valida: offset != 0 = fatias B (fora desta fase).
mp4_parse_ctts:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #8
    b.lt    9f
    ldrb    w0, [x19]
    cmp     w0, #1
    b.gt    9f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0
    lsl     x0, x21, #3
    add     x0, x0, #8
    cmp     x0, x20
    b.gt    9f
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    7f
    add     x0, x19, #12
    add     x0, x0, w22, uxtw #3
    bl      md_be32                 // composition offset
    cbz     w0, 2f
    mov     w0, #1
    SV      mp4_ctts_nonzero, w0
2:  add     w22, w22, #1
    b       1b
7:  mov     w0, #0
    b       10f
9:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mp4_parse_stss: x0=payload x1=len -> w0=0/-1
mp4_parse_stss:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #8
    b.lt    9f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0
    cmp     w21, #VID_MAX_STSS
    b.gt    8f
    lsl     w0, w21, #2
    add     w0, w0, #8
    cmp     w0, w20
    b.gt    9f
    SV      mp4_nstss, w21
    mov     w0, #1
    SV      mp4_has_stss, w0
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    7f
    add     x0, x19, #8
    add     x0, x0, w22, uxtw #2
    bl      md_be32
    GP      x1, vid_stss
    str     w0, [x1, w22, uxtw #2]
    add     w22, w22, #1
    b       1b
7:  mov     w0, #0
    b       10f
8:  mov     w0, #MP4_ERR_CAP
    bl      mp4_fail
    b       10f
9:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mp4_parse_stsc: x0=payload x1=len -> w0=0/-1
// Triplos (first_chunk, samples_per_chunk, description).
mp4_parse_stsc:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #8
    b.lt    9f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0
    cmp     w21, #VID_MAX_STSC
    b.gt    8f
    mov     w0, #12
    mul     w0, w21, w0
    add     w0, w0, #8
    cmp     w0, w20
    b.gt    9f
    SV      mp4_nstsc, w21
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    7f
    mov     w23, #0                 // campo 0..2
2:  cmp     w23, #3
    b.ge    3f
    add     x0, x19, #8
    mov     w1, #12
    mul     w1, w22, w1
    add     x0, x0, x1
    add     x0, x0, w23, uxtw #2
    bl      md_be32
    GP      x1, vid_stsc
    mov     w2, #12
    mul     w2, w22, w2
    add     x1, x1, x2
    str     w0, [x1, w23, uxtw #2]
    add     w23, w23, #1
    b       2b
3:  add     w22, w22, #1
    b       1b
7:  mov     w0, #0
    b       10f
8:  mov     w0, #MP4_ERR_CAP
    bl      mp4_fail
    b       10f
9:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mp4_parse_stsz: x0=payload x1=len -> w0=0/-1
// Tamanhos p/ vid_samples[i].size; count = mp4_nsamp.
mp4_parse_stsz:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #12
    b.lt    9f
    add     x0, x19, #4
    bl      md_be32
    mov     w23, w0                 // sample_size fixo
    SV      mp4_stsz_fixed, w23
    add     x0, x19, #8
    bl      md_be32
    mov     w21, w0                 // sample_count
    cmp     w21, #VID_MAX_SAMPLES
    b.gt    8f
    cbz     w21, 9f
    cbnz    w23, 1f
    lsl     w0, w21, #2
    add     w0, w0, #12
    cmp     w0, w20
    b.gt    9f
1:  SV      mp4_nsamp, w21
    mov     w22, #0
2:  cmp     w22, w21
    b.ge    7f
    cbnz    w23, 3f
    add     x0, x19, #12
    add     x0, x0, w22, uxtw #2
    bl      md_be32
    b       4f
3:  mov     w0, w23
4:  cmp     w0, #VID_AU_CAP
    b.gt    8f
    GP      x1, vid_samples
    add     x1, x1, w22, uxtw #4
    str     wzr, [x1]               // off (build preenche)
    str     w0, [x1, #4]            // size
    str     wzr, [x1, #8]           // dur
    str     wzr, [x1, #12]          // flags
    add     w22, w22, #1
    b       2b
7:  mov     w0, #0
    b       10f
8:  mov     w0, #MP4_ERR_CAP
    bl      mp4_fail
    b       10f
9:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mp4_parse_chunks: x0=payload x1=len w2=4(stco)/8(co64)
mp4_parse_chunks:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w23, w2
    cmp     x20, #8
    b.lt    9f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0
    cmp     w21, #VID_MAX_CHUNKS
    b.gt    8f
    cbz     w21, 9f
    mul     w0, w21, w23
    add     w0, w0, #8
    cmp     w0, w20
    b.gt    9f
    SV      mp4_nchunks, w21
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    7f
    add     x0, x19, #8
    mul     w1, w22, w23
    add     x0, x0, x1
    cmp     w23, #8
    b.eq    2f
    bl      md_be32
    mov     x0, x0
    b       3f
2:  str     x0, [sp, #48]
    bl      md_be32                 // co64 hi
    cbnz    w0, 6f                  // offset >= 4GB
    ldr     x0, [sp, #48]
    add     x0, x0, #4
    bl      md_be32
    mov     x0, x0
3:  GP      x1, vid_chunk_off
    str     x0, [x1, w22, uxtw #3]
    add     w22, w22, #1
    b       1b
6:  mov     w0, #MP4_ERR_OFFSET
    bl      mp4_fail
    b       10f
7:  mov     w0, #0
    b       10f
8:  mov     w0, #MP4_ERR_CAP
    bl      mp4_fail
    b       10f
9:  mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
10: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// mp4_build_samples: junta stts/stss/stsc/stco aos tamanhos
// -> w0=0/-1. Valida offsets contra vid_file_size.
mp4_build_samples:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GV      w19, mp4_nsamp
    cbz     w19, 90f
    GV      w0, mp4_nchunks
    cbz     w0, 90f
    GV      w0, mp4_nstsc
    cbz     w0, 90f
    GV      w0, mp4_nstts
    cbz     w0, 90f
    GV      w0, mp4_timescale
    cbz     w0, 90f
    GV      w0, mp4_length_size
    cbz     w0, 91f
    GV      w0, mp4_spspps_len
    cbz     w0, 91f
    // duracoes: expandir stts
    mov     w20, #0                 // amostra
    mov     w21, #0                 // entrada stts
1:  GV      w0, mp4_nstts
    cmp     w21, w0
    b.ge    2f
    GP      x0, vid_stts
    add     x0, x0, w21, uxtw #3
    ldr     w22, [x0]               // count
    ldr     w23, [x0, #4]           // delta
3:  cbz     w22, 4f
    cmp     w20, w19
    b.ge    2f
    GP      x0, vid_samples
    add     x0, x0, w20, uxtw #4
    str     w23, [x0, #8]
    add     w20, w20, #1
    sub     w22, w22, #1
    b       3b
4:  add     w21, w21, #1
    b       1b
2:  cmp     w20, w19
    b.lt    90f                     // stts curto demais
    // chaves: omissao todas; com stss so as listadas
    mov     w20, #0
5:  cmp     w20, w19
    b.ge    6f
    GP      x0, vid_samples
    add     x0, x0, w20, uxtw #4
    GV      w1, mp4_has_stss
    eor     w1, w1, #1
    str     w1, [x0, #12]
    add     w20, w20, #1
    b       5b
6:  GV      w0, mp4_has_stss
    cbz     w0, 8f
    mov     w20, #0
7:  GV      w0, mp4_nstss
    cmp     w20, w0
    b.ge    8f
    GP      x0, vid_stss
    ldr     w1, [x0, w20, uxtw #2]
    cmp     w1, #1
    b.lt    90f
    cmp     w1, w19
    b.gt    90f
    sub     w1, w1, #1
    GP      x0, vid_samples
    add     x0, x0, w1, uxtw #4
    mov     w1, #1
    str     w1, [x0, #12]
    add     w20, w20, #1
    b       7b
8:  // offsets: chunks x samples_per_chunk (stsc)
    GP      x0, vid_stsc
    ldr     w0, [x0]                // first_chunk da 1a entrada
    cmp     w0, #1
    b.ne    90f
    mov     w20, #0                 // amostra
    mov     w21, #0                 // chunk (0-based)
    mov     w24, #0                 // entrada stsc activa
10: GV      w0, mp4_nchunks
    cmp     w21, w0
    b.ge    11f
    cmp     w20, w19
    b.ge    11f
    // avancar stsc enquanto proxima entrada cobre este chunk
12: add     w0, w24, #1
    GV      w1, mp4_nstsc
    cmp     w0, w1
    b.ge    13f
    GP      x0, vid_stsc
    mov     w1, #12
    mul     w2, w24, w1
    add     x0, x0, x2
    ldr     w1, [x0, #12]           // first_chunk seguinte
    add     w2, w21, #1
    cmp     w1, w2
    b.gt    13f
    add     w24, w24, #1
    b       12b
13: GP      x0, vid_stsc
    mov     w1, #12
    mul     w1, w24, w1
    add     x0, x0, x1
    ldr     w22, [x0, #4]           // samples_per_chunk
    cbz     w22, 90f
    GP      x0, vid_chunk_off
    ldr     x25, [x0, w21, uxtw #3] // offset corrente
14: cbz     w22, 15f
    cmp     w20, w19
    b.ge    15f
    GP      x0, vid_samples
    add     x0, x0, w20, uxtw #4
    ldr     w23, [x0, #4]           // size
    cbz     w23, 90f
    add     x1, x25, x23
    GV      w2, vid_file_size
    cmp     x1, x2
    b.hi    93f                     // fora do arquivo
    str     w25, [x0]               // off
    mov     x25, x1
    add     w20, w20, #1
    sub     w22, w22, #1
    b       14b
15: add     w21, w21, #1
    b       10b
11: cmp     w20, w19
    b.lt    90f                     // chunks nao chegam
    // PTS: elst (atraso - media_time inicial) em ms
    mov     x0, #0
    SV      vid_next_pts_ticks, x0
    GV      x0, vid_elst_delay
    GV      w1, mp4_movie_timescale
    cbz     w1, 19f
    mov     x2, #1000
    mul     x0, x0, x2
    udiv    x0, x0, x1
19: str     x0, [sp, #72]
    GV      x0, vid_elst_media
    cmp     x0, #0
    b.le    20f
    mov     x1, #1000
    mul     x0, x0, x1
    GV      w1, mp4_timescale
    udiv    x0, x0, x1
    b       21f
20: mov     x0, #0
21: ldr     x1, [sp, #72]
    sub     x1, x1, x0
    SV      vid_start_ms, x1
    // estado de reproducao + fps/duracao
    SV      vid_nframes, w19
    mov     w0, #0
    SV      vid_cur, w0
    SV      vid_in, w0
    SV      vid_next, w0
    SV      vid_playing, w0
    sub     w0, w19, #1
    SV      vid_out, w0
    GV      x0, mp4_dur_ticks
    cbz     x0, 16f
    GV      w1, mp4_timescale
    udiv    x2, x0, x1
    SV      mp4_dur_s, w2
    // fps_x100 = nsamp*timescale*100/dur_ticks
    umull   x2, w19, w1
    mov     x3, #100
    mul     x2, x2, x3
    udiv    x2, x2, x0
    SV      mp4_fps_x100, w2
    // frame_ms medio = dur_ticks*1000/(timescale*nsamp)
    mov     x3, #1000
    mul     x0, x0, x3
    umull   x2, w19, w1
    udiv    x0, x0, x2
    cbz     x0, 17f
    SV      vid_frame_ms, w0
    b       16f
17: mov     w0, #1
    SV      vid_frame_ms, w0
16: GV      w0, mp4_ctts_nonzero
    cbz     w0, 18f
    // tabelas validas mas reproducao recusada (fatias B):
    // parse devolve 0 c/ mp4_err posto; seek/play recusam.
    mov     w0, #MP4_ERR_CTTS
    SV      mp4_err, w0
18: mov     w0, #0
    b       99f
90: mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
    b       99f
91: mov     w0, #MP4_ERR_AVCC
    bl      mp4_fail
    b       99f
92: mov     w0, #MP4_ERR_CTTS
    bl      mp4_fail
    b       99f
93: mov     w0, #MP4_ERR_OFFSET
    bl      mp4_fail
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// md_mp4_open_stream: vid_path_buf/vid_file_size ja postos
// (md_vid_resolve_path). Le so cabecalhos + o moov (teto
// 8 MB em md_file_buf); as amostras ficam no PiOSFS.
// -> w0=0/-1 com mp4_err
md_mp4_open_stream:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // pos
    GV      w20, vid_file_size
1:  add     w0, w19, #8
    cmp     w0, w20
    b.gt    90f
    GP      x0, vid_scan_buf
    mov     w1, w19
    mov     w2, #16
    bl      md_vid_read_at
    cmp     w0, #8
    b.lt    90f
    GP      x21, vid_scan_buf
    ldr     w0, [x21]
    rev     w0, w0
    mov     w22, #8                 // hdr
    cmp     w0, #1
    b.ne    2f
    ldr     w0, [x21, #8]
    rev     w0, w0
    cbnz    w0, 90f                 // caixa >4GB
    ldr     w0, [x21, #12]
    rev     w0, w0
    mov     w22, #16
2:  cbnz    w0, 3f
    sub     w0, w20, w19            // tamanho 0 = ate ao fim
3:  cmp     w0, w22
    b.lt    90f
    str     w0, [sp, #40]           // box size
    ldr     w0, [x21, #4]
    movz    w1, #28525         // moov
    movk    w1, #30319, lsl #16
    cmp     w0, w1
    b.ne    4f
    ldr     w0, [sp, #40]
    mov     w1, #8388608
    cmp     w0, w1
    b.gt    91f
    GP      x0, md_file_buf
    mov     w1, w19
    ldr     w2, [sp, #40]
    bl      md_vid_read_at
    ldr     w1, [sp, #40]
    cmp     w0, w1
    b.ne    90f
    SV      md_file_len, w0
    GP      x0, md_file_buf
    mov     w2, w20                 // tamanho total arquivo
    bl      md_mp4_parse_buf
    b       99f
4:  ldr     w0, [sp, #40]
    add     w19, w19, w0
    cmp     w19, w20
    b.lt    1b
90: mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
    b       99f
91: mov     w0, #MP4_ERR_MOOV
    bl      mp4_fail
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// Annex B (.h264/.264): indice de AUs em fluxo, sem carregar
// o arquivo. AU novo em AUD/SPS/PPS/SEI apos fatia, ou fatia
// com first_mb_in_slice=0 (ue(v)=0 <=> 1o bit RBSP = 1).
// SPS/PPS ficam colados a AU seguinte (seek leva-os juntos).
// fps desconhecido: assume 30 (dito no painel/limites).
// ------------------------------------------------------------
// ab_close_au: x0=pos fim -> w0=0/-1 (teto)
ab_close_au:
    GV      x1, ab_au_start
    cmp     x1, #0
    b.lt    8f
    GV      w2, ab_au_slice
    cbz     w2, 8f                  // so SPS/PPS: descartar
    GV      w2, ab_count
    cmp     w2, #VID_MAX_SAMPLES
    b.ge    9f
    sub     x3, x0, x1              // tamanho AU
    cbz     x3, 8f
    mov     x4, #4194304
    cmp     x3, x4
    b.gt    9f
    GP      x4, vid_samples
    add     x4, x4, w2, uxtw #4
    str     w1, [x4]                // off
    str     w3, [x4, #4]            // size
    mov     w5, #1
    str     w5, [x4, #8]            // dur (timescale 30)
    GV      w5, ab_au_key
    str     w5, [x4, #12]           // flags: chave=IDR
    add     w2, w2, #1
    SV      ab_count, w2
8:  mov     w0, #0
    ret
9:  mov     w0, #MP4_ERR_CAP
    b       mp4_fail

// ab_boundary: x0=pos onde comeca o proximo AU -> w0=0/-1
ab_boundary:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    GV      x1, ab_au_start
    cmp     x1, #0
    b.ge    1f
    SV      ab_au_start, x19
    mov     w0, #0
    SV      ab_au_slice, w0
    SV      ab_au_key, w0
    b       9f
1:  GV      w0, ab_au_slice
    cbz     w0, 8f                  // SPS/PPS colam ao AU
    mov     x0, x19
    bl      ab_close_au
    cbnz    w0, 9f
    SV      ab_au_start, x19
    mov     w0, #0
    SV      ab_au_slice, w0
    SV      ab_au_key, w0
8:  mov     w0, #0
9:  ldp     x19, x30, [sp], #16
    ret

// ab_feed: w0=byte x1=posicao absoluta -> w0=0/-1
ab_feed:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    GV      w0, ab_expect_hdr
    cbz     w0, 1f
    mov     w0, #0
    SV      ab_expect_hdr, w0
    cmp     w19, #0
    cset    w0, eq
    SV      ab_zeros, w0
    and     w0, w19, #31            // nal_unit_type
    cmp     w0, #1
    b.eq    2f
    cmp     w0, #5
    b.eq    2f
    cmp     w0, #6
    b.eq    3f
    cmp     w0, #7
    b.eq    3f
    cmp     w0, #8
    b.eq    3f
    cmp     w0, #9
    b.eq    3f
    GV      x0, ab_au_start
    cmp     x0, #0
    b.ge    8f
    GV      x0, ab_nal_start
    SV      ab_au_start, x0
    mov     w0, #0
    SV      ab_au_slice, w0
    SV      ab_au_key, w0
    b       8f
2:  GV      x0, ab_nal_start        // fatia: esperar 1o byte
    SV      ab_pend_start, x0
    and     w0, w19, #31
    cmp     w0, #5
    cset    w0, eq
    SV      ab_pend_key, w0
    mov     w0, #1
    SV      ab_pend_first, w0
    b       8f
3:  GV      x0, ab_nal_start        // AUD/SPS/PPS/SEI
    bl      ab_boundary
    b       9f
1:  GV      w0, ab_pend_first
    cbz     w0, 4f
    mov     w0, #0
    SV      ab_pend_first, w0
    tst     w19, #0x80              // first_mb_in_slice==0?
    b.eq    5f
    GV      x0, ab_pend_start
    bl      ab_boundary
    cbnz    w0, 9f
    b       6f
5:  GV      x0, ab_au_start
    cmp     x0, #0
    b.ge    6f
    GV      x0, ab_pend_start
    SV      ab_au_start, x0
    mov     w0, #0
    SV      ab_au_key, w0
6:  mov     w0, #1
    SV      ab_au_slice, w0
    GV      w0, ab_pend_key
    cbz     w0, 7f
    SV      ab_au_key, w0
7:  mov     x0, #-1
    SV      ab_pend_start, x0
    // cair p/ contagem de zeros com este byte
4:  cmp     w19, #1
    b.ne    10f
    GV      w0, ab_zeros
    cmp     w0, #2
    b.lt    10f
    // codigo de inicio: 00 00 01 ou 00 00 00 01
    cmp     w0, #3
    b.ge    11f
    sub     x0, x20, #2
    b       12f
11: sub     x0, x20, #3
12: SV      ab_nal_start, x0
    mov     w0, #1
    SV      ab_expect_hdr, w0
    mov     w0, #0
    SV      ab_zeros, w0
    b       8f
10: cmp     w19, #0
    b.ne    13f
    GV      w0, ab_zeros
    cmp     w0, #3
    b.ge    8f
    add     w0, w0, #1
    SV      ab_zeros, w0
    b       8f
13: mov     w0, #0
    SV      ab_zeros, w0
8:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// md_annexb_index: fonte (memoria/arquivo) + vid_file_size
// ja postos -> w0=0/-1 com mp4_err
md_annexb_index:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      mp4_reset_state
    mov     w0, #VID_KIND_ANNEXB
    SV      vid_kind, w0
    mov     w0, #0
    SV      vid_is_mp4, w0
    mov     w0, #30
    SV      mp4_timescale, w0
    GP      x0, mp4_codec
    movz    w1, #12904         // "h264"
    movk    w1, #13366, lsl #16
    str     w1, [x0]
    strb    wzr, [x0, #4]
    mov     x0, #-1
    SV      ab_au_start, x0
    SV      ab_pend_start, x0
    mov     w0, #0
    SV      ab_au_slice, w0
    SV      ab_au_key, w0
    SV      ab_expect_hdr, w0
    SV      ab_zeros, w0
    SV      ab_pend_first, w0
    SV      ab_count, w0
    GV      w19, vid_file_size
    cbz     w19, 90f
    mov     w20, #0                 // pos
1:  cmp     w20, w19
    b.ge    5f
    sub     w21, w19, w20
    cmp     w21, #65536
    b.le    2f
    mov     w21, #65536
2:  GP      x0, vid_scan_buf
    mov     w1, w20
    mov     w2, w21
    bl      md_vid_read_at
    cmp     w0, w21
    b.ne    90f
    mov     w22, #0                 // i no bloco
3:  cmp     w22, w21
    b.ge    4f
    GP      x0, vid_scan_buf
    ldrb    w0, [x0, w22, uxtw]
    add     x1, x20, x22
    bl      ab_feed
    cbnz    w0, 99f
    add     w22, w22, #1
    b       3b
4:  add     w20, w20, w21
    b       1b
5:  GV      x0, ab_pend_start
    cmp     x0, #0
    b.lt    6f
    bl      ab_boundary             // fatia truncada no fim
    cbnz    w0, 99f
    mov     w0, #1
    SV      ab_au_slice, w0
    GV      w0, ab_pend_key
    SV      ab_au_key, w0
6:  mov     x0, x19
    bl      ab_close_au
    cbnz    w0, 99f
    GV      w0, ab_count
    cbz     w0, 90f
    SV      vid_nframes, w0
    SV      mp4_nsamp, w0
    mov     w1, #30
    udiv    w2, w0, w1
    SV      mp4_dur_s, w2
    mov     w0, #33
    SV      vid_frame_ms, w0
    mov     w0, #3000
    SV      mp4_fps_x100, w0
    mov     w0, #0
    SV      vid_cur, w0
    SV      vid_in, w0
    SV      vid_next, w0
    GV      w0, vid_nframes
    sub     w0, w0, #1
    SV      vid_out, w0
    mov     w0, #0
    b       99f
90: mov     w0, #MP4_ERR_TABLES
    bl      mp4_fail
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ------------------------------------------------------------
// YUV420p -> md_img_buf (XRGB), BT.601/709, gama limitada/
// completa, escala bilinear (so reduz p/ caber no buffer;
// o blit da janela volta a escalar bilinear).
// ------------------------------------------------------------
// yuv_sample: x0=plano w1=stride w2=pw w3=ph w4=sx256
//             w5=sy256 -> w0=amostra bilinear 0..255
yuv_sample:
    mov     x9, x0
    asr     w6, w4, #8              // x0i
    and     w7, w4, #255            // fx
    asr     w8, w5, #8              // y0i
    and     w10, w5, #255           // fy
    // clamp x0i/x0i+1 -> w11/w12 ; y -> w13/w14
    mov     w11, w6
    cmp     w11, #0
    b.ge    1f
    mov     w11, #0
1:  sub     w15, w2, #1
    cmp     w11, w15
    b.le    2f
    mov     w11, w15
2:  add     w12, w6, #1
    cmp     w12, #0
    b.ge    3f
    mov     w12, #0
3:  cmp     w12, w15
    b.le    4f
    mov     w12, w15
4:  mov     w13, w8
    cmp     w13, #0
    b.ge    5f
    mov     w13, #0
5:  sub     w15, w3, #1
    cmp     w13, w15
    b.le    6f
    mov     w13, w15
6:  add     w14, w8, #1
    cmp     w14, #0
    b.ge    7f
    mov     w14, #0
7:  cmp     w14, w15
    b.le    8f
    mov     w14, w15
8:  mul     w15, w13, w1
    add     w15, w15, w11
    ldrb    w6, [x9, w15, uxtw]     // p00
    mul     w15, w13, w1
    add     w15, w15, w12
    ldrb    w8, [x9, w15, uxtw]     // p10
    mul     w15, w14, w1
    add     w15, w15, w11
    ldrb    w13, [x9, w15, uxtw]    // p01
    mul     w15, w14, w1
    add     w15, w15, w12
    ldrb    w14, [x9, w15, uxtw]    // p11
    mov     w15, #256
    sub     w15, w15, w7
    mul     w6, w6, w15
    mul     w8, w8, w7
    add     w6, w6, w8              // topo*256
    mul     w13, w13, w15
    mul     w14, w14, w7
    add     w13, w13, w14           // baixo*256
    mov     w15, #256
    sub     w15, w15, w10
    mul     w6, w6, w15
    mul     w13, w13, w10
    add     w0, w6, w13
    add     w0, w0, #32768
    lsr     w0, w0, #16
    ret

// ------------------------------------------------------------
// NEON (fase 6): YUV420p -> XRGB sem escala (destino =
// tamanho nativo, largura/altura pares). Replica exacta do
// caminho escalar nesse caso: Y directo; chroma bilinear
// com pesos 1/4-3/4 (scx256=dx*128-64, scy256=dy*128-64),
// ou seja, para dx=2k: (64*C[k-1]+192*C[k])/256 e
// dx=2k+1: (192*C[k]+64*C[k+1])/256, idem nas linhas, com
// clamp nas bordas e o arredondamento +32768>>16 do
// yuv_sample (reduzido a (H'+3H''+8)>>4 com H'=C+3C).
// Conversao BT.601/709 com os mesmos coeficientes x256,
// clip por sqxtn/sqxtun (= md_rgb). Fora destas condicoes
// (escala, impares) fica o caminho escalar bilinear.
// Contexto/locales de md_yuv420_to_img; preserva x19-x28.
// ------------------------------------------------------------

// Linha de chroma -> H' (8 amostras luma) em v<h>.
// x13=ptr da linha, w14=k=dx/2, w22=w. Clobbers x9,x15-x17,
// w15-w17, v16-v19 (v19 fica dup 3).
.macro yuv_chroma_row h
    cmp w14, #0
    b.eq 993f
    add w15, w14, #4
    lsr w16, w22, #1            // cw
    cmp w15, w16
    b.ge 994f
    add w15, w14, #6
    ldr w16, [sp, #128+16]         // strideC
    cmp w15, w16
    b.ge 994f
    sub x15, x13, #1
    add x15, x15, x14
    ldr d16, [x15]              // C[k-1..k+6]
    b 995f
993: // k=0: clamp a esquerda via scratch
    ldrb w15, [x13]
    strb w15, [sp, #192+16]
    ldr d16, [x13]
    str d16, [sp, #193+16]
    ldr d16, [sp, #192+16]
    b 995f
994: // borda direita/stride justo: segmento com clamp
    mov w15, #0                 // i
991:
    add w16, w14, w15
    sub w16, w16, #1            // idx=k-1+i
    cmp w16, #0
    csel w16, wzr, w16, lt
    lsr w17, w22, #1
    sub w17, w17, #1            // cw-1
    cmp w16, w17
    csel w16, w17, w16, gt
    ldrb w9, [x13, x16]
    add x17, sp, #192+16
    strb w9, [x17, x15]
    add w15, w15, #1
    cmp w15, #8
    b.lt 991b
    ldr d16, [sp, #192+16]
995:
    ext v17.16b, v16.16b, v16.16b, #1
    ext v18.16b, v16.16b, v16.16b, #2
    uxtl v16.8h, v16.8b         // C[k-1..]
    uxtl v17.8h, v17.8b         // C[k..]
    uxtl v18.8h, v18.8b         // C[k+1..]
    mov w15, #3
    dup v19.8h, w15
    mla v16.8h, v17.8h, v19.8h  // par: C[k-1]+3C[k]
    mla v18.8h, v17.8h, v19.8h  // impar: C[k+1]+3C[k]
    zip1 v\h\().8h, v16.8h, v18.8h
.endm

// Amostra chroma upsampled (8 luma) -> v<out>.8h.
// Locais: [sp+#top]/[sp+#bot] ptrs das linhas, [sp+#248]
// fy=192 (dy par). w28=dx.
.macro yuv_chroma_up out, top, bot
    lsr w14, w28, #1            // k
    ldr x13, [sp, #\top]
    yuv_chroma_row 20
    ldr x13, [sp, #\bot]
    yuv_chroma_row 21
    ldr w15, [sp, #248+16]
    cbnz w15, 996f
    mov v22.16b, v21.16b        // fy=64: 3*top+bot
    mla v22.8h, v20.8h, v19.8h
    b 997f
996:
    mov v22.16b, v20.16b        // fy=192: top+3*bot
    mla v22.8h, v21.8h, v19.8h
997:
    movi v23.8h, #8
    add v22.8h, v22.8h, v23.8h
    ushr v22.8h, v22.8h, #4
    mov v\out\().16b, v22.16b
.endm

yuv420_neon:
    str x30, [sp, #-16]!
    // coeficientes dup s32: v24=rv v25=gu v26=gv v27=bu
    // v28=y_mul v29=y_off v30=128 v7=0 (canal X)
    ldr w9, [sp, #96+16]
    dup v24.4s, w9
    ldr w9, [sp, #100+16]
    dup v25.4s, w9
    ldr w9, [sp, #104+16]
    dup v26.4s, w9
    ldr w9, [sp, #108+16]
    dup v27.4s, w9
    ldr w9, [sp, #112+16]
    dup v28.4s, w9
    ldr w9, [sp, #116+16]
    dup v29.4s, w9
    mov w9, #128
    dup v30.4s, w9
    movi v7.8b, #0
    mov w27, #0                 // dy
.Lyuvn_row:
    cmp w27, w23
    b.ge .Lyuvn_done
    // linhas de chroma (clamp) e fy
    lsr w9, w27, #1             // j
    tst w27, #1
    b.ne .Lyuvn_odd
    mov w10, #1
    str w10, [sp, #248+16]      // fy=192
    sub w10, w9, #1
    cmp w10, #0
    csel w10, wzr, w10, lt      // top=max(j-1,0)
    mov w11, w9                 // bot=j
    b .Lyuvn_ptrs
.Lyuvn_odd:
    str wzr, [sp, #248+16]      // fy=64
    mov w10, w9                 // top=j
    add w11, w9, #1
    lsr w12, w23, #1
    sub w12, w12, #1            // ch-1
    cmp w11, w12
    csel w11, w12, w11, gt      // bot=min(j+1,ch-1)
.Lyuvn_ptrs:
    ldr w12, [sp, #128+16]      // strideC
    madd x13, x10, x12, x20
    str x13, [sp, #208+16]      // U top
    madd x13, x11, x12, x20
    str x13, [sp, #216+16]      // U bot
    madd x13, x10, x12, x21
    str x13, [sp, #224+16]      // V top
    madd x13, x11, x12, x21
    str x13, [sp, #232+16]      // V bot
    GP x9, md_img_buf
    mul w10, w27, w25
    add x9, x9, x10, lsl #2
    str x9, [sp, #240+16]       // dst linha
    mov w28, #0                 // dx
.Lyuvn_chunk:
    cmp w28, w22
    b.ge .Lyuvn_next_row
    madd x9, x27, x24, x19
    add x9, x9, x28
    ldr d0, [x9]
    uxtl v0.8h, v0.8b           // Y
    yuv_chroma_up 1, 208+16, 216+16
    yuv_chroma_up 2, 224+16, 232+16
    // conversao, metade baixa (4s)
    sxtl v16.4s, v0.4h
    sxtl v17.4s, v1.4h
    sxtl v18.4s, v2.4h
    sub v16.4s, v16.4s, v29.4s
    mul v16.4s, v16.4s, v28.4s  // yy
    sub v17.4s, v17.4s, v30.4s  // du
    sub v18.4s, v18.4s, v30.4s  // dv
    mov v19.16b, v16.16b
    mla v19.4s, v18.4s, v24.4s
    add v19.4s, v19.4s, v30.4s
    sshr v19.4s, v19.4s, #8     // R baixo
    mov v20.16b, v16.16b
    mla v20.4s, v17.4s, v25.4s
    mla v20.4s, v18.4s, v26.4s
    add v20.4s, v20.4s, v30.4s
    sshr v20.4s, v20.4s, #8     // G baixo
    mov v21.16b, v16.16b
    mla v21.4s, v17.4s, v27.4s
    add v21.4s, v21.4s, v30.4s
    sshr v21.4s, v21.4s, #8     // B baixo
    // metade alta
    sxtl2 v16.4s, v0.8h
    sxtl2 v17.4s, v1.8h
    sxtl2 v18.4s, v2.8h
    sub v16.4s, v16.4s, v29.4s
    mul v16.4s, v16.4s, v28.4s
    sub v17.4s, v17.4s, v30.4s
    sub v18.4s, v18.4s, v30.4s
    mov v22.16b, v16.16b
    mla v22.4s, v18.4s, v24.4s
    add v22.4s, v22.4s, v30.4s
    sshr v22.4s, v22.4s, #8     // R alto
    mov v23.16b, v16.16b
    mla v23.4s, v17.4s, v25.4s
    mla v23.4s, v18.4s, v26.4s
    add v23.4s, v23.4s, v30.4s
    sshr v23.4s, v23.4s, #8     // G alto
    mov v3.16b, v16.16b
    mla v3.4s, v17.4s, v27.4s
    add v3.4s, v3.4s, v30.4s
    sshr v3.4s, v3.4s, #8       // B alto
    sqxtn v6.4h, v19.4s
    sqxtn2 v6.8h, v22.4s
    sqxtun v6.8b, v6.8h         // R
    sqxtn v5.4h, v20.4s
    sqxtn2 v5.8h, v23.4s
    sqxtun v5.8b, v5.8h         // G
    sqxtn v4.4h, v21.4s
    sqxtn2 v4.8h, v3.4s
    sqxtun v4.8b, v4.8h         // B
    sub w11, w22, w28
    cmp w11, #8
    b.lt .Lyuvn_tail
    ldr x10, [sp, #240+16]
    add x10, x10, x28, lsl #2
    st4 {v4.8b, v5.8b, v6.8b, v7.8b}, [x10]
    b .Lyuvn_next_chunk
.Lyuvn_tail:
    add x9, sp, #160+16
    st4 {v4.8b, v5.8b, v6.8b, v7.8b}, [x9]
    ldr x10, [sp, #240+16]
    add x10, x10, x28, lsl #2
    lsl w11, w11, #2            // bytes a copiar
    mov w12, #0
991:
    cmp w12, w11
    b.ge .Lyuvn_next_chunk
    ldrb w13, [x9, x12]
    strb w13, [x10, x12]
    add w12, w12, #1
    b 991b
.Lyuvn_next_chunk:
    add w28, w28, #8
    b .Lyuvn_chunk
.Lyuvn_next_row:
    add w27, w27, #1
    b .Lyuvn_row
.Lyuvn_done:
    ldr x30, [sp], #16
    ret


// md_yuv420_to_img: x0=Y x1=U x2=V w3=w w4=h w5=strideY
//                   w6=matriz(0=auto/601/709) w7=full_range
//                   w8=strideC (0 = strideY/2)
// -> w0=0/-1; md_img_w/h/ok preenchidos
md_yuv420_to_img:
    stp     x19, x20, [sp, #-256]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                 // Y
    mov     x20, x1                 // U
    mov     x21, x2                 // V
    mov     w22, w3                 // w
    mov     w23, w4                 // h
    mov     w24, w5                 // strideY
    str     w6, [sp, #88]           // matriz
    str     w7, [sp, #92]           // full
    cbnz    w8, 40f
    lsr     w8, w24, #1
40: str     w8, [sp, #128]           // strideC
    cbz     x19, 90f
    cbz     x20, 90f
    cbz     x21, 90f
    cmp     w22, #2
    b.lt    90f
    cmp     w23, #2
    b.lt    90f
    cmp     w22, #4096
    b.gt    90f
    cmp     w23, #4096
    b.gt    90f
    cmp     w24, w22
    b.lt    90f
    // destino: reduzir p/ caber em MD_IMG_MAXW/H
    mov     w25, w22                // dst_w
    mov     w26, w23                // dst_h
    cmp     w25, #MD_IMG_MAXW
    b.gt    1f
    cmp     w26, #MD_IMG_MAXH
    b.le    2f
1:  mov     w0, #MD_IMG_MAXW
    mul     w0, w23, w0             // h*MAXW
    mov     w1, #MD_IMG_MAXH
    mul     w1, w22, w1             // w*MAXH
    cmp     w0, w1
    b.gt    3f
    mov     w25, #MD_IMG_MAXW
    mul     w0, w23, w25
    udiv    w26, w0, w22
    b       2f
3:  mov     w26, #MD_IMG_MAXH
    mul     w0, w22, w26
    udiv    w25, w0, w23
2:  cmp     w25, #1
    b.ge    4f
    mov     w25, #1
4:  cmp     w26, #1
    b.ge    5f
    mov     w26, #1
5:  SV      md_img_w, w25
    SV      md_img_h, w26
    // coeficientes x256: [sp+96]=rv [100]=gu [104]=gv
    // [108]=bu [112]=y_mul [116]=y_off
    ldr     w0, [sp, #88]
    cbnz    w0, 6f
    cmp     w23, #576
    b.gt    7f
    mov     w0, #601
    b       6f
7:  mov     w0, #709
6:  str     w0, [sp, #88]
    ldr     w1, [sp, #92]
    cbnz    w1, 20f
    mov     w1, #298                // 1.164*256
    str     w1, [sp, #112]
    mov     w1, #16
    str     w1, [sp, #116]
    cmp     w0, #709
    b.eq    21f
    mov     w1, #409                // 601 limitada
    str     w1, [sp, #96]
    mov     w1, #-100
    str     w1, [sp, #100]
    mov     w1, #-208
    str     w1, [sp, #104]
    mov     w1, #517
    str     w1, [sp, #108]
    b       30f
21: mov     w1, #459                // 709 limitada
    str     w1, [sp, #96]
    mov     w1, #-55
    str     w1, [sp, #100]
    mov     w1, #-137
    str     w1, [sp, #104]
    mov     w1, #541
    str     w1, [sp, #108]
    b       30f
20: mov     w1, #256                // gama completa
    str     w1, [sp, #112]
    mov     w1, #0
    str     w1, [sp, #116]
    cmp     w0, #709
    b.eq    22f
    mov     w1, #359                // 601 completa
    str     w1, [sp, #96]
    mov     w1, #-88
    str     w1, [sp, #100]
    mov     w1, #-183
    str     w1, [sp, #104]
    mov     w1, #454
    str     w1, [sp, #108]
    b       30f
22: mov     w1, #403                // 709 completa
    str     w1, [sp, #96]
    mov     w1, #-48
    str     w1, [sp, #100]
    mov     w1, #-120
    str     w1, [sp, #104]
    mov     w1, #475
    str     w1, [sp, #108]
30: // NEON sem escala (fase 6): destino nativo, pares,
    // strideY com folga p/ leitura 8 larga na ultima coluna
    cmp     w25, w22
    b.ne    33f
    cmp     w26, w23
    b.ne    33f
    tst     w22, #1
    b.ne    33f
    tst     w23, #1
    b.ne    33f
    cmp     w22, #16
    b.lt    33f
    add     w0, w22, #7
    and     w0, w0, #-8
    cmp     w24, w0
    b.lt    33f
    bl      yuv420_neon
    b       80f
33: // passos x em 16.16 (sem divisao por pixel)
    lsl     w0, w22, #16
    udiv    w0, w0, w25
    str     w0, [sp, #132]          // stepx16
    add     w0, w22, #1
    lsr     w0, w0, #1
    lsl     w0, w0, #16
    udiv    w0, w0, w25
    str     w0, [sp, #136]          // stepcx16
    mov     w27, #0                 // dy
31: cmp     w27, w26
    b.ge    80f
    // sy256 e scy256 (croma) p/ esta linha
    lsl     w0, w27, #1
    add     w0, w0, #1
    mul     w0, w0, w23
    lsl     w0, w0, #7
    udiv    w0, w0, w26
    sub     w0, w0, #128
    str     w0, [sp, #120]          // sy256
    add     w1, w23, #1
    lsr     w1, w1, #1              // ph croma
    lsl     w0, w27, #1
    add     w0, w0, #1
    mul     w0, w0, w1
    lsl     w0, w0, #7
    udiv    w0, w0, w26
    sub     w0, w0, #128
    str     w0, [sp, #124]          // scy256
    ldr     w0, [sp, #132]
    lsr     w0, w0, #1
    sub     w0, w0, #32768
    str     w0, [sp, #140]          // sx16
    ldr     w0, [sp, #136]
    lsr     w0, w0, #1
    sub     w0, w0, #32768
    str     w0, [sp, #144]          // scx16
    mov     w28, #0                 // dx
32: cmp     w28, w25
    b.ge    79f
    // Y
    ldr     w4, [sp, #140]
    asr     w4, w4, #8              // sx256
    mov     x0, x19
    mov     w1, w24
    mov     w2, w22
    mov     w3, w23
    ldr     w5, [sp, #120]
    bl      yuv_sample
    str     w0, [sp, #92]           // Yv (reusa slot full)
    // U
    add     w2, w22, #1
    lsr     w2, w2, #1              // pw croma
    ldr     w4, [sp, #144]
    asr     w4, w4, #8              // scx256 (croma centrado;
    // medido contra o ffmpeg: melhor que co-localizado)
    mov     x0, x20
    ldr     w1, [sp, #128]           // strideC
    add     w3, w23, #1
    lsr     w3, w3, #1
    ldr     w5, [sp, #124]
    bl      yuv_sample
    sub     w0, w0, #128
    str     w0, [sp, #88]           // du
    // V
    add     w2, w22, #1
    lsr     w2, w2, #1
    ldr     w4, [sp, #144]
    asr     w4, w4, #8              // scx256
    mov     x0, x21
    ldr     w1, [sp, #128]
    add     w3, w23, #1
    lsr     w3, w3, #1
    ldr     w5, [sp, #124]
    bl      yuv_sample
    sub     w0, w0, #128            // dv em w0
    // converter
    ldr     w1, [sp, #92]           // Yv
    ldr     w2, [sp, #116]
    sub     w1, w1, w2
    ldr     w2, [sp, #112]
    mul     w1, w1, w2              // yy x256
    ldr     w2, [sp, #88]           // du
    ldr     w3, [sp, #96]
    mul     w3, w0, w3
    add     w3, w3, w1
    add     w3, w3, #128
    asr     w3, w3, #8              // R
    str     w3, [sp, #88]
    ldr     w3, [sp, #100]
    mul     w3, w2, w3
    ldr     w4, [sp, #104]
    mul     w4, w0, w4
    add     w3, w3, w4
    add     w3, w3, w1
    add     w3, w3, #128
    asr     w3, w3, #8              // G
    str     w3, [sp, #92]
    ldr     w3, [sp, #108]
    mul     w3, w2, w3
    add     w3, w3, w1
    add     w3, w3, #128
    asr     w2, w3, #8              // B
    ldr     w0, [sp, #88]
    ldr     w1, [sp, #92]
    bl      md_rgb
    GP      x1, md_img_buf
    mul     w2, w27, w25
    add     w2, w2, w28
    str     w0, [x1, w2, uxtw #2]
    ldr     w0, [sp, #140]
    ldr     w1, [sp, #132]
    add     w0, w0, w1
    str     w0, [sp, #140]
    ldr     w0, [sp, #144]
    ldr     w1, [sp, #136]
    add     w0, w0, w1
    str     w0, [sp, #144]
    add     w28, w28, #1
    b       32b
79: add     w27, w27, #1
    b       31b
80: mov     w0, #1
    SV      md_img_ok, w0
    mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #256
    ret

// ------------------------------------------------------------
// Reproducao H.264: relogio por stts, descarte de frames
// atrasados (descodifica sem mostrar p/ nao partir as
// referencias; atraso > 2 s salta p/ a chave seguinte).
// ------------------------------------------------------------
// md_vid_dur_ms: w0=amostra -> w0=duracao ms (1..10000)
md_vid_dur_ms:
    GV      w1, vid_nframes
    cmp     w0, w1
    b.lt    1f
    GV      w0, vid_frame_ms
    ret
1:  GP      x1, vid_samples
    add     x1, x1, w0, uxtw #4
    ldr     w0, [x1, #8]            // dur ticks
    GV      w1, mp4_timescale
    cbz     w1, 2f
    mov     w2, #1000
    umull   x0, w0, w2
    udiv    x0, x0, x1
    cmp     x0, #1
    b.ge    3f
    mov     w0, #1
    ret
3:  movz    x1, #10000
    cmp     x0, x1
    b.le    4f
    mov     w0, #10000
    ret
4:  mov     w0, w0
    ret
2:  GV      w0, vid_frame_ms
    ret

// md_h264_status_err: status a partir de vid_h264_err
md_h264_status_err:
    stp     x19, x30, [sp, #-16]!
    GV      w0, vid_h264_err
    cmp     w0, #MD_H264_ERR_NODEC
    b.ne    1f
    GP      x0, md_str_h264_construcao
    bl      md_set_status
    b       9f
1:  cmp     w0, #MD_H264_ERR_AU
    b.ne    2f
    GP      x0, md_str_h264_au
    bl      md_set_status
    b       9f
2:  cmp     w0, #MD_H264_ERR_READ
    b.ne    3f
    GP      x0, md_str_h264_read
    bl      md_set_status
    b       9f
3:  cmp     w0, #-2
    b.ne    4f
    GP      x0, md_str_h264_profile
    b       8f
4:  cmp     w0, #-3
    b.ne    5f
    GP      x0, md_str_h264_cabac
    b       8f
5:  cmp     w0, #-5
    b.ne    6f
    GP      x0, md_str_h264_slice
    b       8f
6:  cmp     w0, #-6
    b.ne    7f
    GP      x0, md_str_h264_interlace
    b       8f
7:  GP      x0, md_str_h264_err
8:  bl      md_set_status
9:  ldp     x19, x30, [sp], #16
    ret

// md_mp4_status_err: status a partir de mp4_err
md_mp4_status_err:
    stp     x19, x30, [sp, #-16]!
    GV      w0, mp4_err
    cmp     w0, #MP4_ERR_NO_AVC1
    b.ne    1f
    GP      x0, md_str_mp4_noavc
    b       9f
1:  cmp     w0, #MP4_ERR_CTTS
    b.ne    2f
    GP      x0, md_str_mp4_ctts
    b       9f
2:  cmp     w0, #MP4_ERR_CAP
    b.ne    3f
    GP      x0, md_str_mp4_cap
    b       9f
3:  cmp     w0, #MP4_ERR_AVCC
    b.ne    4f
    GP      x0, md_str_mp4_avcc
    b       9f
4:  cmp     w0, #MP4_ERR_OFFSET
    b.ne    5f
    GP      x0, md_str_mp4_offset
    b       9f
5:  cmp     w0, #MP4_ERR_MOOV
    b.ne    6f
    GP      x0, md_str_mp4_moov
    b       9f
6:  cmp     w0, #MP4_ERR_CODEC
    b.ne    7f
    GP      x0, md_str_mp4_codec
    b       9f
7:  cmp     w0, #MP4_ERR_LENGTHSIZE
    b.ne    8f
    GP      x0, md_str_mp4_len
    b       9f
8:  GP      x0, md_str_mp4_tables
9:  bl      md_set_status
    ldp     x19, x30, [sp], #16
    ret

// md_h264_decode_one: w0=mostrar(1/0) -> w0=0 frame,
// 1=sem frame, negativo=erro. Descodifica vid_next.
md_h264_decode_one:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // mostrar
    GV      w20, vid_next
    GV      w0, vid_nframes
    cmp     w20, w0
    b.ge    90f
    GP      x21, vid_samples
    add     x21, x21, w20, uxtw #4
    ldr     w22, [x21, #4]          // size
    cmp     w22, #VID_AU_CAP
    b.gt    91f
    cbz     w22, 92f
    GP      x0, vid_au_buf
    ldr     w1, [x21]               // off
    mov     w2, w22
    bl      md_vid_read_at
    cmp     w0, w22
    b.ne    92f
    // SPS/PPS do avcC apos reset/seek (Annex B)
    GV      w0, vid_kind
    cmp     w0, #VID_KIND_MP4
    b.ne    1f
    GV      w0, vid_send_spspps
    cbz     w0, 1f
    mov     w0, #0
    SV      vid_send_spspps, w0
    GP      x0, vid_spspps
    GV      w1, mp4_spspps_len
    mov     w2, #0
    bl      md_h264_decode
    cmp     w0, #0
    b.lt    93f
1:  GP      x0, vid_au_buf
    mov     w1, w22
    GV      w2, vid_kind
    cmp     w2, #VID_KIND_MP4
    b.ne    2f
    GV      w2, mp4_length_size
    b       3f
2:  mov     w2, #0
3:  bl      md_h264_decode
    cmp     w0, #0
    b.lt    93f
    str     w0, [sp, #40]           // rc 0/1
    add     w0, w20, #1
    SV      vid_next, w0
    SV      vid_cur, w20
    ldr     w0, [x21, #8]           // dur ticks da amostra
    GV      x1, vid_next_pts_ticks
    add     x1, x1, x0
    SV      vid_next_pts_ticks, x1
    ldr     w0, [sp, #40]
    cbnz    w0, 99f                 // sem frame
    cbz     w19, 99f                // descodificado, nao mostra
    bl      md_h264_frame_info
    cbnz    w0, 94f
    GV      x0, vid_fi_y
    GV      x1, vid_fi_u
    GV      x2, vid_fi_v
    GV      w3, vid_fi_w
    GV      w4, vid_fi_h
    GV      w5, vid_fi_stride
    SV      vid_w, w3
    SV      vid_h, w4
    GV      w6, mp4_matrix
    GV      w7, mp4_full_range
    GV      w8, vid_fi_stride_c
    bl      md_yuv420_to_img
    cbnz    w0, 94f
    mov     w0, #0
    b       99f
90: mov     w0, #1                  // fim: sem frame
    b       99f
91: mov     w0, #MD_H264_ERR_AU
    b       95f
92: mov     w0, #MD_H264_ERR_READ
    b       95f
94: mov     w0, #MD_H264_ERR_FRAME
    b       95f
93:                                 // erro do descodificador
95: SV      vid_h264_err, w0
    str     w0, [sp, #40]
    mov     w0, #0
    SV      vid_playing, w0
    mov     w0, #1
    bl      md_vid_aud_pause
    bl      md_h264_status_err
    ldr     w0, [sp, #40]
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_video_seek: w0=amostra alvo -> w0=0/1/negativo
// Salta p/ a chave anterior (stss/IDR), reset, SPS/PPS e
// descodifica ate ao alvo mostrando so o ultimo. GOP com
// mais de 2048 amostras: fica na chave (nao bloqueia a GUI).
// Seek do utilizador move tambem o audio (relogio comum);
// md_video_seek_ex com w1=0 e o ressalto interno do tick
// (video atrasado salta, audio continua sem perder nada).
md_video_seek:
    mov     w1, #1
    b       md_video_seek_ex
md_video_seek_ex:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x30, [sp, #16]
    str     w1, [sp, #32]           // seek_audio
    mov     w19, w0                 // alvo
    GV      w0, vid_nframes
    cbz     w0, 90f
    cmp     w19, #0
    b.ge    1f
    mov     w19, #0
1:  GV      w0, vid_nframes
    sub     w0, w0, #1
    cmp     w19, w0
    b.le    2f
    mov     w19, w0
2:  GV      w0, vid_kind
    cbnz    w0, 3f
    SV      vid_cur, w19            // AVI: caminho antigo
    bl      md_video_show
    b       99f
3:  GV      w0, mp4_err
    cbz     w0, 30f
    bl      md_mp4_status_err
    mov     w0, #-1
    b       99f
30: mov     w20, w19                // procurar chave <= alvo
4:  cmp     w20, #0
    b.lt    5f
    GP      x0, vid_samples
    add     x0, x0, w20, uxtw #4
    ldr     w0, [x0, #12]
    tst     w0, #1
    b.ne    6f
    sub     w20, w20, #1
    b       4b
5:  mov     w20, #0
6:  sub     w0, w19, w20
    cmp     w0, #2048
    b.le    7f
    mov     w19, w20                // GOP enorme: fica na chave
7:  // PTS ticks da chave (soma das duracoes anteriores)
    mov     x9, #0
    mov     w10, #0
71: cmp     w10, w20
    b.ge    72f
    GP      x11, vid_samples
    add     x11, x11, w10, uxtw #4
    ldr     w11, [x11, #8]
    add     x9, x9, x11
    add     w10, w10, #1
    b       71b
72: SV      vid_next_pts_ticks, x9
    bl      md_h264_reset_wrap
    SV      vid_next, w20
    mov     w0, #1
    SV      vid_send_spspps, w0
    mov     w0, #0
    SV      vid_h264_err, w0
8:  GV      w0, vid_next
    cmp     w0, w19
    b.gt    9f
    cmp     w0, w19
    cset    w0, eq                  // mostrar so o alvo
    bl      md_h264_decode_one
    cmp     w0, #0
    b.lt    99f
    b       8b
9:  bl      aud_open_status          // com AAC/MP3 ou mudo dito
    bl      md_now_ms
    mov     x21, x0
    mov     w0, w19
    bl      md_vid_dur_ms
    add     x0, x21, x0
    SV      vid_deadline_ms, x0
    ldr     w0, [sp, #32]           // seek_audio?
    cbz     w0, 91f
    mov     w0, w19
    bl      vid_sample_pts_ms
    bl      aud_seek_ms              // audio acompanha o seek
91: mov     w0, #0
    b       99f
90: mov     w0, #-1
99: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_h264_show: w0=amostra -> w0=rc (sequencial ou seek)
md_h264_show:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    GV      w0, vid_next
    cmp     w19, w0
    b.ne    1f
    mov     w0, #1
    bl      md_h264_decode_one
    b       9f
1:  mov     w0, w19
    bl      md_video_seek
9:  ldp     x19, x30, [sp], #16
    ret

// md_video_tick_h264: x0=agora ms (parede) -> w0=1 redesenhar
// Chamado por media_tick com vid_playing=1 e kind!=AVI.
// Com audio a tocar, o relogio mestre e a posicao PCM:
// mostra o frame cujo PTS ja venceu, descodifica sem mostrar
// os atrasados (descartados) e nunca descarta audio. Sem
// audio (ou depois de ele acabar), relogio de parede por
// prazos stts, como antes.
md_video_tick_h264:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // agora (parede)
    GV      w0, aud_started
    cbz     w0, vtick_wall
    GV      w0, aud_ended
    cbnz    w0, vtick_wall
    bl      md_vid_aud_pump         // AAC a frente do cursor
    GV      w0, aud_buffering
    cbnz    w0, vtick_none           // audio+video esperam juntos
    bl      aud_check_ended
    cbz     w0, vtick_sync
    // audio acabou: video continua mudo pelo relogio de parede
    GV      w0, vid_next
    GV      w1, vid_nframes
    cmp     w0, w1
    b.ge    vtick_end
    GV      w0, vid_cur
    bl      md_vid_dur_ms
    add     x0, x19, x0
    SV      vid_deadline_ms, x0
    GV      w0, aud_truncated
    cbz     w0, 1f
    GP      x0, md_str_aud_ended_trunc
    b       2f
1:  GP      x0, md_str_aud_ended
2:  bl      md_set_status
    b       vtick_wall
vtick_sync:
    bl      md_vid_aud_clock_ms
    mov     x20, x0                 // agora (apresentacao)
    mov     w21, #4                 // orcamento por tick
    mov     w22, #0                 // redesenhar
1:  GV      w0, vid_next
    GV      w1, vid_nframes
    cmp     w0, w1
    b.ge    6f                      // sem mais frames
    bl      vid_pts_ms_next
    cmp     x0, x20
    b.gt    7f                      // proximo ainda nao venceu
    cbz     w21, 5f                 // orcamento gasto e atrasado
    // mostrar so se for o ultimo vencido (o seguinte nao)
    GV      w0, vid_next
    add     w0, w0, #1
    GV      w1, vid_nframes
    cmp     w0, w1
    b.ge    3f                      // ultimo frame: mostrar
    bl      vid_sample_pts_ms
    cmp     x0, x20
    b.le    2f                      // seguinte tambem venceu: descartar
3:  mov     w0, #1
    b       4f
2:  GV      w0, vid_dropped
    add     w0, w0, #1
    SV      vid_dropped, w0
    mov     w0, #0
4:  str     w0, [sp, #40]
    bl      md_h264_decode_one
    cmp     w0, #0
    b.lt    vvtick_ret22              // erro ja tratado
    ldr     w0, [sp, #40]
    cbz     w0, 41f
    mov     w22, #1
41: sub     w21, w21, #1
    b       1b
5:  // ainda atrasado apos o orcamento
    bl      vid_pts_ms_next
    sub     x0, x20, x0             // atraso ms
    cmp     x0, #2000
    b.le    7f
    // atraso grande: saltar video p/ perto do relogio do
    // audio (seek so de video; o audio nao perde nada)
    mov     x0, x20
    bl      vid_sample_at_ms
    mov     w1, #0
    bl      md_video_seek_ex
    mov     w22, #1
    b       vvtick_ret22
6:  // frames acabaram: fim quando o relogio passar o ultimo
    bl      vid_pts_ms_next         // fim (PTS apos o ultimo)
    cmp     x20, x0
    b.lt    7f
    b       vtick_end
7:  mov     w0, w22
    b       vtick_ret
vtick_wall:
    GV      x0, vid_deadline_ms
    cmp     x19, x0
    b.lt    vtick_none
    mov     w21, #0                 // descodificados neste tick
    mov     w22, #0                 // redesenhar
1:  cmp     w21, #4                 // orcamento por tick
    b.ge    5f
    GV      w0, vid_next
    GV      w1, vid_nframes
    cmp     w0, w1
    b.ge    vtick_end                // fim
    mov     w20, w0                 // amostra a descodificar
    bl      md_vid_dur_ms
    GV      x1, vid_deadline_ms
    add     x1, x1, x0              // proximo prazo
    str     x1, [sp, #40]
    cmp     x19, x1
    cset    w0, lt                  // mostrar se nao atrasado
    cbnz    w0, 2f
    GV      w0, vid_dropped
    add     w0, w0, #1
    SV      vid_dropped, w0
    mov     w0, #0
2:  bl      md_h264_decode_one
    cmp     w0, #0
    b.lt    vvtick_ret22
    cbz     w0, 3f
    b       4f
3:  mov     w22, #1
4:  ldr     x0, [sp, #40]
    SV      vid_deadline_ms, x0
    add     w21, w21, #1
    GV      x0, vid_deadline_ms
    cmp     x19, x0
    b.ge    1b
    b       vvtick_ret22
5:  // ainda atrasado apos o orcamento
    GV      x0, vid_deadline_ms
    sub     x0, x19, x0             // atraso ms
    cmp     x0, #2000
    b.le    7f
    GV      w1, vid_frame_ms
    cbz     w1, 7f
    udiv    x0, x0, x1
    GV      w1, vid_next
    add     x0, x0, x1
    GV      w1, vid_nframes
    sub     w1, w1, #1
    cmp     x0, x1
    b.le    8f
    mov     x0, x1
8:  mov     w0, w0
    mov     w1, #0                  // sem audio a acompanhar
    bl      md_video_seek_ex
    mov     w22, #1
    b       vvtick_ret22
7:  GV      w0, vid_cur
    bl      md_vid_dur_ms
    add     x0, x19, x0
    SV      vid_deadline_ms, x0
    b       vvtick_ret22
vtick_end:
    mov     w0, #0
    SV      vid_playing, w0
    mov     w0, #1
    bl      md_vid_aud_pause
    GP      x0, md_str_video_end
    bl      md_set_status
    mov     w22, #1
vvtick_ret22:
    mov     w0, w22
    b       vtick_ret
vtick_none:
    mov     w0, #0
vtick_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// md_video_after_open: w0=rc do parser -> w0=0 painel ok
// Mostra o 1o frame se houver descodificador; sem ele,
// mensagem clara (nunca reproducao fingida).
md_video_after_open:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cbnz    w19, 1f
    GV      w0, mp4_err
    cbnz    w0, 1f
    bl      md_h264_available
    cbz    w0, 2f
    mov     w0, #0
    bl      md_video_seek
    cmp     w0, #0
    b.lt    9f
    bl      aud_open_status          // com AAC/MP3 ou mudo dito
    b       9f
2:  GP      x0, md_str_h264_construcao
    bl      md_set_status
    b       9f
1:  bl      md_mp4_status_err
9:  mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// md_video_open_loaded: arquivo ja em md_file_buf/len e
// md_file_name posto (gestor de arquivos) -> w0=0/-1
md_video_open_loaded:
    stp     x19, x30, [sp, #-16]!
    bl      md_vid_aud_stop
    mov     w0, #0
    SV      vid_src_file, w0
    SV      vid_playing, w0
    SV      vid_join_n, w0
    GV      w0, md_file_len
    SV      vid_file_size, w0
    GP      x0, md_file_name
    GP      x1, md_ext_mp4
    bl      md_ext_is
    cbnz    w0, 1f
    GP      x0, md_file_name
    GP      x1, md_ext_mov
    bl      md_ext_is
    cbnz    w0, 1f
    GP      x0, md_file_name
    GP      x1, md_ext_h264
    bl      md_ext_is
    cbnz    w0, 2f
    GP      x0, md_file_name
    GP      x1, md_ext_264
    bl      md_ext_is
    cbnz    w0, 2f
    mov     w0, #VID_KIND_AVI
    SV      vid_kind, w0
    bl      md_avi_load
    cmp     w0, #0
    b.lt    9f
    bl      md_video_show
    GP      x0, md_str_video_ok
    bl      md_set_status
    mov     w0, #0
    b       10f
1:  GP      x0, md_file_buf
    GV      w1, md_file_len
    mov     w2, #0
    bl      md_mp4_parse_buf
    bl      md_video_after_open
    b       10f
2:  bl      md_annexb_index
    bl      md_video_after_open
    b       10f
9:  mov     w0, #-1
10: ldp     x19, x30, [sp], #16
    ret

// md_video_open_current: abre a selecao da lista. MP4/MOV/
// H.264 do PiOSFS vao em fluxo (sem limite de 8 MB); sem
// entrada no PiOSFS (embutido) carrega p/ memoria.
md_video_open_current:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    bl      md_vid_aud_stop
    GV      w0, md_list_count
    cbz     w0, 90f
    GV      w0, md_list_sel
    GP      x19, md_list_names
    lsl     w9, w0, #8
    add     x19, x19, x9            // nome selecionado
    GP      x0, md_file_name
    mov     x1, x19
    bl      md_strcpy
    mov     w0, #0
    SV      vid_playing, w0
    SV      vid_join_n, w0
    // extensao?
    mov     x0, x19
    GP      x1, md_ext_mp4
    bl      md_ext_is
    cbnz    w0, 1f
    mov     x0, x19
    GP      x1, md_ext_mov
    bl      md_ext_is
    cbnz    w0, 1f
    mov     x0, x19
    GP      x1, md_ext_h264
    bl      md_ext_is
    cbnz    w0, 2f
    mov     x0, x19
    GP      x1, md_ext_264
    bl      md_ext_is
    cbnz    w0, 2f
    // AVI/MJPEG: caminho antigo (memoria, teto 8 MB)
    mov     w0, #VID_KIND_AVI
    SV      vid_kind, w0
    bl      md_load_sel
    cbnz    w0, 90f
    bl      md_avi_load
    cmp     w0, #0
    b.lt    90f
    bl      md_video_show
    GP      x0, md_str_video_ok
    bl      md_set_status
    mov     w0, #0
    b       99f
1:  mov     w20, #VID_KIND_MP4
    b       3f
2:  mov     w20, #VID_KIND_ANNEXB
3:  mov     x0, x19
    bl      md_vid_resolve_path
    cbnz    w0, 4f
    cmp     w20, #VID_KIND_MP4
    b.ne    5f
    bl      md_mp4_open_stream
    bl      md_video_after_open
    b       99f
5:  bl      md_annexb_index
    bl      md_video_after_open
    b       99f
4:  bl      md_load_sel              // embutido/sem PiOSFS
    cbnz    w0, 90f
    bl      md_video_open_loaded
    b       99f
90: mov     w0, #-1
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_video_extract_h264: guarda o frame actual como PPM
// (frame.ppm) no PiOSFS. Sem frame descodificado, diz.
md_video_extract_h264:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GV      w0, md_img_ok
    cbz     w0, 90f
    GV      w19, md_img_w
    GV      w20, md_img_h
    GP      x21, md_out_buf
    mov     x0, x21
    GP      x1, md_str_ppm_hdr       // "P6\n"
    bl      md_strcpy
    mov     x0, x21
    bl      md_strlen
    add     x21, x21, x0
    mov     w0, w19
    mov     x1, x21
    bl      md_dec_to_buf
    add     x21, x21, x0
    mov     w0, #' '
    strb    w0, [x21], #1
    mov     w0, w20
    mov     x1, x21
    bl      md_dec_to_buf
    add     x21, x21, x0
    mov     x0, x21
    GP      x1, md_str_ppm_max       // "\n255\n"
    bl      md_strcpy
    mov     x0, x21
    bl      md_strlen
    add     x21, x21, x0
    // pixeis RGB
    GP      x22, md_img_buf
    mul     w19, w19, w20
1:  cbz     w19, 2f
    ldr     w0, [x22], #4
    lsr     w1, w0, #16
    strb    w1, [x21], #1
    lsr     w1, w0, #8
    strb    w1, [x21], #1
    strb    w0, [x21], #1
    sub     w19, w19, #1
    b       1b
2:  GP      x0, md_out_buf
    sub     x2, x21, x0
    mov     w2, w2
    GP      x0, md_name_frame_ppm
    GP      x1, md_out_buf
    bl      fs_write_file
    cbz     w0, 3f
    GP      x0, md_str_savefail
    bl      md_set_status
    b       99f
3:  GP      x0, md_str_savedppm
    bl      md_set_status
    b       99f
90: GP      x0, md_str_noimg
    bl      md_set_status
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_dec_to_buf: w0=valor x1=buf -> w0=digitos escritos
md_dec_to_buf:
    sub     sp, sp, #48
    add     x2, sp, #47
    strb    wzr, [x2]
    mov     w3, w0
    cbnz    w3, 1f
    sub     x2, x2, #1
    mov     w4, #'0'
    strb    w4, [x2]
    b       3f
1:  cbz     w3, 3f
    mov     w4, #10
    udiv    w5, w3, w4
    msub    w4, w5, w4, w3
    add     w4, w4, #'0'
    sub     x2, x2, #1
    strb    w4, [x2]
    mov     w3, w5
    b       1b
3:  mov     x0, x1
    mov     x1, x2
    stp     x19, x30, [sp]
    mov     x19, x2
    bl      md_strcpy
    mov     x0, x19
    bl      md_strlen
    ldp     x19, x30, [sp]
    add     sp, sp, #48
    ret

// ------------------------------------------------------------
// Fase 7 (v0.9): audio sincronizado do MP4 (AAC-LC / MP3)
// ------------------------------------------------------------
// Parser da faixa de audio (mp4a/esds ou .mp3) com tabelas
// proprias stsz/stco/co64/stsc/stts e edit list (elst:
// atraso inicial vira silencio no PCM, media_time inicial e
// o priming do codificador e e descartado). AAC descodifica
// amostra a amostra (md_aac_decode_raw de aac.S) para a
// frente do cursor de reproducao em md_pcm_buf; MP3 junta as
// amostras e descodifica inteiro (md_mp3_decode_buf), como
// na app Musica. O relogio mestre e a posicao PCM do motor
// de som (sound_pcm_pos): o video mostra o frame cujo PTS
// (stts + elst) ja venceu e descodifica sem mostrar os
// atrasados; o audio nunca e descartado (se a descodificacao
// ficar para tras, pausa os dois ate recuperar: "buffering").
// Sem faixa ou codec fora do ambito: mudo dito, relogio de
// parede antigo. Teto PCM da casa (8388608 frames estereo,
// o dobro em mono): faixa mais longa toca ate ao teto e o
// video continua mudo, dito no estado/painel.

// mp4_elst_parse: x0=payload x1=len -> elst_tmp_delay
// (ticks do filme, soma dos segmentos vazios), elst_tmp_media
// (media_time do 1o segmento real, -2 se nenhum),
// elst_tmp_seg (duracao desse segmento, ticks do filme).
// Segmentos depois do primeiro real sao ignorados (limite).
mp4_elst_parse:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     x0, #0
    SV      elst_tmp_delay, x0
    SV      elst_tmp_seg, x0
    mov     x0, #-2
    SV      elst_tmp_media, x0
    cmp     x20, #8
    b.lt    9f
    ldrb    w21, [x19]              // versao
    add     x0, x19, #4
    bl      md_be32
    mov     w22, w0                 // entry_count
    mov     w0, #8                  // pos
    str     w0, [sp, #40]
1:  cbz     w22, 9f
    ldr     w0, [sp, #40]
    cmp     w21, #1
    b.eq    2f
    add     w1, w0, #12
    cmp     w1, w20
    b.gt    9f
    add     x0, x19, w0, uxtw
    bl      md_be32                 // segment_duration
    str     w0, [sp, #44]
    ldr     w0, [sp, #40]
    add     x0, x19, w0, uxtw
    add     x0, x0, #4
    bl      md_be32                 // media_time (i32)
    sxtw    x0, w0
    str     x0, [sp, #48]
    ldr     w0, [sp, #40]
    add     w0, w0, #12
    str     w0, [sp, #40]
    ldr     w0, [sp, #44]
    str     x0, [sp, #56]           // seg (u64)
    b       3f
2:  add     w1, w0, #20
    cmp     w1, w20
    b.gt    9f
    add     x0, x19, w0, uxtw
    bl      md_be32                 // seg hi
    cbnz    w0, 9f                  // absurdo: ignorar elst
    ldr     w0, [sp, #40]
    add     x0, x19, w0, uxtw
    add     x0, x0, #4
    bl      md_be32                 // seg lo
    str     x0, [sp, #56]
    ldr     w0, [sp, #40]
    add     x0, x19, w0, uxtw
    add     x0, x0, #8
    bl      md_be32                 // media hi
    str     w0, [sp, #44]
    ldr     w0, [sp, #40]
    add     x0, x19, w0, uxtw
    add     x0, x0, #12
    bl      md_be32                 // media lo
    ldr     w1, [sp, #44]
    orr     x0, x0, x1, lsl #32
    str     x0, [sp, #48]
    ldr     w0, [sp, #40]
    add     w0, w0, #20
    str     w0, [sp, #40]
3:  ldr     x0, [sp, #48]           // media_time
    cmp     x0, #-1
    b.ne    4f
    GV      x0, elst_tmp_delay      // segmento vazio: atraso
    ldr     x1, [sp, #56]
    add     x0, x0, x1
    SV      elst_tmp_delay, x0
    sub     w22, w22, #1
    b       1b
4:  SV      elst_tmp_media, x0
    ldr     x0, [sp, #56]
    SV      elst_tmp_seg, x0
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// mp4_parse_elst_video: x0=payload x1=len -> w0=0
// Guarda atraso/media_time crus; a conversao p/ ms faz-se
// em mp4_build_samples (timescales ja conhecidos).
mp4_parse_elst_video:
    stp     x19, x30, [sp, #-16]!
    bl      mp4_elst_parse
    GV      x0, elst_tmp_delay
    SV      vid_elst_delay, x0
    GV      x0, elst_tmp_media
    SV      vid_elst_media, x0
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// aud_fail: w0=codigo -> aud_err, devolve -1
aud_fail:
    SV      aud_err, w0
    mov     w0, #-1
    ret

// aud_parse_mdhd: x0=payload x1=len -> w0=0/-1
aud_parse_mdhd:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #4
    b.lt    9f
    ldrb    w0, [x19]
    cbnz    w0, 1f
    cmp     x20, #24
    b.lt    9f
    add     x0, x19, #12
    bl      md_be32
    SV      aud_timescale, w0
    add     x0, x19, #16
    bl      md_be32
    SV      aud_dur_ticks, x0
    b       8f
1:  cmp     w0, #1
    b.ne    9f
    cmp     x20, #36
    b.lt    9f
    add     x0, x19, #20
    bl      md_be32
    SV      aud_timescale, w0
    add     x0, x19, #24
    bl      md_be32
    cbnz    w0, 9f
    add     x0, x19, #28
    bl      md_be32
    SV      aud_dur_ticks, x0
8:  mov     w0, #0
    b       10f
9:  mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// aud_esds_oti: x0=payload esds x1=len -> w0=objectType ou -1
// Desce ES_Descriptor (0x03) ate ao DecoderConfig (0x04).
aud_esds_oti:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    add     x20, x0, x1             // fim
    cmp     x1, #4
    b.lt    9f
    add     x19, x19, #4            // ver/flags
1:  cmp     x19, x20
    b.ge    9f
    ldrb    w21, [x19], #1          // tag
    mov     w22, #0                 // comprimento (varint)
    mov     w0, #0                  // bytes do varint
2:  cmp     x19, x20
    b.ge    9f
    ldrb    w1, [x19], #1
    and     w2, w1, #0x7F
    lsl     w22, w22, #7
    orr     w22, w22, w2
    tst     w1, #0x80
    b.eq    3f
    add     w0, w0, #1
    cmp     w0, #4
    b.lt    2b
    b       9f
3:  // w22 = comprimento do descritor
    cmp     w21, #4
    b.eq    6f
    cmp     w21, #3
    b.ne    5f
    // ES_Descriptor: ES_ID(2) flags(1) [condicionais]
    add     x0, x19, #3
    cmp     x0, x20
    b.gt    9f
    ldrb    w0, [x19, #2]
    add     x19, x19, #3
    tst     w0, #0x80
    b.eq    31f
    add     x19, x19, #2
31: tst     w0, #0x40
    b.eq    32f
    cmp     x19, x20
    b.ge    9f
    ldrb    w1, [x19], #1
    add     x19, x19, w1, uxtw
32: tst     w0, #0x20
    b.eq    1b
    add     x19, x19, #2
    b       1b
5:  add     x19, x19, w22, uxtw     // saltar descritor
    b       1b
6:  cmp     x19, x20
    b.ge    9f
    ldrb    w0, [x19]               // objectTypeIndication
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// aud_parse_stsd: x0=payload x1=len -> w0=0/-1
// Entrada de audio: canais be16 @+24, taxa 16.16 @+32,
// filhos @+36 (v0) ou @+52 (v1). mp4a: esds decide AAC/MP3.
aud_parse_stsd:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #16
    b.lt    90f
    add     x0, x19, #4
    bl      md_be32                 // entry_count
    cbz     w0, 90f
    add     x21, x19, #8            // entrada
    mov     x0, x21
    bl      md_be32
    mov     w22, w0                 // entry size
    cmp     w22, #36
    b.lt    90f
    add     x0, x21, w22, uxtw
    add     x1, x19, x20
    cmp     x0, x1
    b.gt    90f
    ldr     w23, [x21, #4]          // codec
    GP      x1, aud_codec_cc
    str     w23, [x1]
    strb    wzr, [x1, #4]
    add     x0, x21, #24
    bl      md_be16
    SV      aud_ch, w0
    add     x0, x21, #32
    bl      md_be32
    lsr     w0, w0, #16             // taxa (parte inteira)
    SV      aud_rate, w0
    add     x0, x21, #16
    bl      md_be16                 // versao da entrada
    mov     w24, #36                // filhos @+36 (v0)
    cmp     w0, #1
    b.ne    1f
    mov     w24, #52                // v1: +16 de campos QT
1:  cmp     w0, #2
    b.gt    91f                     // v2: fora do ambito
    movz    w1, #27950         // .mp3
    movk    w1, #13168, lsl #16
    cmp     w23, w1
    b.eq    80f                     // MP3 directo
    movz    w1, #28781         // mp4a: esds decide
    movk    w1, #24884, lsl #16
    cmp     w23, w1
    b.ne    91f                     // ac-3/alac/...: nao suportado
    // procurar esds nos filhos da entrada
    add     x23, x21, w24, uxtw
    add     x20, x21, w22, uxtw     // fim da entrada
2:  mov     x0, x23
    mov     x1, x20
    bl      mp4_box_hdr
    cbnz    w0, 91f                 // sem esds: nao suportado
    mov     x21, x2                 // box_end (reusa)
    mov     w22, w3                 // hdr
    ldr     w0, [x23, #4]
    movz    w1, #29541         // esds
    movk    w1, #29540, lsl #16
    cmp     w0, w1
    b.eq    3f
    mov     x23, x21
    cmp     x23, x20
    b.lt    2b
    b       91f
3:  add     x0, x23, w22, uxtw
    sub     x1, x21, x0
    str     x0, [sp, #56]
    str     x1, [sp, #64]
    bl      aud_esds_oti
    cmp     w0, #0x40
    b.eq    4f                      // AAC
    cmp     w0, #0x6B
    b.eq    80f                     // MP3 (MPEG-1 audio)
    cmp     w0, #0x69
    b.eq    80f                     // MP3 (MPEG-2 audio)
    b       91f
4:  ldr     x0, [sp, #56]
    ldr     x1, [sp, #64]
    bl      aac_parse_esds          // ASC: perfil/taxa/canais
    cbnz    w0, 91f                 // HE-AAC/Main/...: fora
    GV      w0, aac_sf_index
    SV      aud_sf_index, w0
    GV      w0, aac_chan_config
    SV      aud_chan_config, w0
    GV      w0, aac_rate
    SV      aud_rate, w0
    GV      w0, aud_chan_config
    cmp     w0, #1
    mov     w0, #2
    mov     w1, #1
    csel    w0, w1, w0, eq          // mono ou estereo/downmix
    SV      aud_out_ch, w0
    mov     w0, #AUD_CODEC_AAC
    SV      aud_codec, w0
    mov     w0, #0
    b       99f
80: mov     w0, #AUD_CODEC_MP3
    SV      aud_codec, w0
    GV      w0, aud_ch
    cmp     w0, #1
    b.ge    81f
    mov     w0, #2
    SV      aud_ch, w0
81: GV      w0, aud_ch
    cmp     w0, #2
    b.le    82f
    mov     w0, #2
    SV      aud_ch, w0
82: GV      w0, aud_ch
    SV      aud_out_ch, w0
    mov     w0, #0
    b       99f
90: mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
    b       99f
91: mov     w0, #AUD_CODEC_UNSUP
    SV      aud_codec, w0
    mov     w0, #AUD_ERR_CODEC
    bl      aud_fail
99: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// aud_parse_stts: x0=payload x1=len -> w0=0/-1
aud_parse_stts:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #8
    b.lt    90f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0
    cmp     w21, #AUD_MAX_STTS
    b.gt    91f
    lsl     w0, w21, #3
    add     w0, w0, #8
    cmp     w0, w20
    b.gt    90f
    SV      aud_nstts, w21
    mov     w22, #0
    mov     x23, #0                 // ticks total
1:  cmp     w22, w21
    b.ge    7f
    add     x0, x19, #8
    add     x0, x0, w22, uxtw #3
    bl      md_be32
    str     w0, [sp, #48]           // count
    add     x0, x19, #12
    add     x0, x0, w22, uxtw #3
    bl      md_be32                 // delta
    ldr     w1, [sp, #48]
    GP      x2, aud_stts
    add     x2, x2, w22, uxtw #3
    str     w1, [x2]
    str     w0, [x2, #4]
    umull   x0, w1, w0
    add     x23, x23, x0
    add     w22, w22, #1
    b       1b
7:  GV      x0, aud_dur_ticks
    cbnz    x0, 8f                  // mdhd ja deu a duracao
    SV      aud_dur_ticks, x23
8:  mov     w0, #0
    b       99f
90: mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
    b       99f
91: mov     w0, #AUD_ERR_CAP
    bl      aud_fail
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// aud_parse_stsc: x0=payload x1=len -> w0=0/-1
aud_parse_stsc:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #8
    b.lt    90f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0
    cmp     w21, #AUD_MAX_STSC
    b.gt    91f
    mov     w0, #12
    mul     w0, w21, w0
    add     w0, w0, #8
    cmp     w0, w20
    b.gt    90f
    SV      aud_nstsc, w21
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    7f
    mov     w23, #0
2:  cmp     w23, #3
    b.ge    3f
    add     x0, x19, #8
    mov     w1, #12
    mul     w1, w22, w1
    add     x0, x0, x1
    add     x0, x0, w23, uxtw #2
    bl      md_be32
    GP      x1, aud_stsc
    mov     w2, #12
    mul     w2, w22, w2
    add     x1, x1, x2
    str     w0, [x1, w23, uxtw #2]
    add     w23, w23, #1
    b       2b
3:  add     w22, w22, #1
    b       1b
7:  mov     w0, #0
    b       99f
90: mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
    b       99f
91: mov     w0, #AUD_ERR_CAP
    bl      aud_fail
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// aud_parse_stsz: x0=payload x1=len -> w0=0/-1
// Guarda ate AUD_MAX_SAMPLES amostras; o resto conta como
// truncado (o teto PCM chega muito antes).
aud_parse_stsz:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    cmp     x20, #12
    b.lt    90f
    add     x0, x19, #4
    bl      md_be32
    mov     w23, w0                 // tamanho fixo
    SV      aud_stsz_fixed, w23
    add     x0, x19, #8
    bl      md_be32
    SV      aud_nsamp_total, w0
    cbz     w0, 90f
    mov     w21, w0
    cmp     w21, #AUD_MAX_SAMPLES
    b.le    1f
    mov     w21, #AUD_MAX_SAMPLES
    mov     w0, #1
    SV      aud_truncated, w0
1:  cbnz    w23, 2f
    GV      w0, aud_nsamp_total
    lsl     x0, x0, #2
    add     x0, x0, #12
    cmp     x0, x20
    b.gt    90f
2:  SV      aud_nsamp, w21
    mov     w22, #0
3:  cmp     w22, w21
    b.ge    7f
    cbnz    w23, 4f
    add     x0, x19, #12
    add     x0, x0, w22, uxtw #2
    bl      md_be32
    b       5f
4:  mov     w0, w23
5:  cmp     w0, #AUD_SAMP_CAP
    b.gt    91f
    GP      x1, aud_samples
    add     x1, x1, w22, uxtw #4
    str     wzr, [x1]
    str     w0, [x1, #4]
    str     wzr, [x1, #8]
    str     wzr, [x1, #12]
    add     w22, w22, #1
    b       3b
7:  mov     w0, #0
    b       99f
90: mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
    b       99f
91: mov     w0, #AUD_ERR_CAP
    bl      aud_fail
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// aud_parse_chunks: x0=payload x1=len w2=4(stco)/8(co64)
aud_parse_chunks:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w23, w2
    cmp     x20, #8
    b.lt    90f
    add     x0, x19, #4
    bl      md_be32
    mov     w21, w0
    cmp     w21, #AUD_MAX_CHUNKS
    b.gt    91f
    cbz     w21, 90f
    mul     w0, w21, w23
    add     w0, w0, #8
    cmp     w0, w20
    b.gt    90f
    SV      aud_nchunks, w21
    mov     w22, #0
1:  cmp     w22, w21
    b.ge    7f
    add     x0, x19, #8
    mul     w1, w22, w23
    add     x0, x0, x1
    cmp     w23, #8
    b.eq    2f
    bl      md_be32
    mov     x0, x0
    b       3f
2:  str     x0, [sp, #48]
    bl      md_be32                 // co64 hi
    cbnz    w0, 92f
    ldr     x0, [sp, #48]
    add     x0, x0, #4
    bl      md_be32
    mov     x0, x0
3:  GP      x1, aud_chunk_off
    str     x0, [x1, w22, uxtw #3]
    add     w22, w22, #1
    b       1b
7:  mov     w0, #0
    b       99f
90: mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
    b       99f
91: mov     w0, #AUD_ERR_CAP
    bl      aud_fail
    b       99f
92: mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
99: ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// aud_walk_trak: x0=ptr x1=end w2=profundidade -> w0=0/-1
aud_walk_trak:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w24, w2
    cmp     w24, #8
    b.gt    9f
1:  mov     x0, x19
    mov     x1, x20
    bl      mp4_box_hdr
    cbnz    w0, 9f
    mov     x21, x2
    mov     w22, w3
    ldr     w23, [x19, #4]
    movz    w1, #29300         // trak
    movk    w1, #27489, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #25709         // mdia
    movk    w1, #24937, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #26989         // minf
    movk    w1, #26222, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #29811         // stbl
    movk    w1, #27746, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #25701         // edts
    movk    w1, #29556, lsl #16
    cmp     w23, w1
    b.eq    2f
    movz    w1, #26980         // dinf: saltar
    movk    w1, #26222, lsl #16
    cmp     w23, w1
    b.eq    8f
    add     x0, x19, w22, uxtw
    sub     x1, x21, x0
    movz    w2, #25709         // mdhd
    movk    w2, #25704, lsl #16
    cmp     w23, w2
    b.eq    3f
    movz    w2, #29811         // stsd
    movk    w2, #25715, lsl #16
    cmp     w23, w2
    b.eq    4f
    movz    w2, #29811         // stts
    movk    w2, #29556, lsl #16
    cmp     w23, w2
    b.eq    5f
    movz    w2, #27749         // elst
    movk    w2, #29811, lsl #16
    cmp     w23, w2
    b.eq    6f
    movz    w2, #29811         // stsc
    movk    w2, #25459, lsl #16
    cmp     w23, w2
    b.eq    7f
    movz    w2, #29811         // stsz
    movk    w2, #31347, lsl #16
    cmp     w23, w2
    b.eq    10f
    movz    w2, #29811         // stco
    movk    w2, #28515, lsl #16
    cmp     w23, w2
    b.eq    11f
    movz    w2, #28515         // co64
    movk    w2, #13366, lsl #16
    cmp     w23, w2
    b.eq    12f
    mov     w0, #0                  // hdlr/smhd/tkhd/...: ignorar
    b       13f
3:  bl      aud_parse_mdhd
    b       13f
4:  bl      aud_parse_stsd
    b       13f
5:  bl      aud_parse_stts
    b       13f
6:  bl      mp4_elst_parse
    GV      x0, elst_tmp_delay
    SV      aud_elst_delay, x0
    GV      x0, elst_tmp_media
    SV      aud_elst_media, x0
    GV      x0, elst_tmp_seg
    SV      aud_elst_seg, x0
    mov     w0, #0
    b       13f
7:  bl      aud_parse_stsc
    b       13f
10: bl      aud_parse_stsz
    b       13f
11: mov     w2, #4
    bl      aud_parse_chunks
    b       13f
12: mov     w2, #8
    bl      aud_parse_chunks
13: cbnz    w0, 14f                 // erro ja com aud_err
    b       8f
2:  add     x0, x19, w22, uxtw
    mov     x1, x21
    add     w2, w24, #1
    bl      aud_walk_trak
    cbnz    w0, 14f
8:  mov     x19, x21
    cmp     x19, x20
    b.lt    1b
9:  mov     w0, #0
14: ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// aud_build_samples: duracoes/offsets + totais PCM -> 0/-1
aud_build_samples:
    stp     x19, x20, [sp, #-112]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    GV      w19, aud_nsamp
    cbz     w19, 90f
    GV      w0, aud_nchunks
    cbz     w0, 90f
    GV      w0, aud_nstsc
    cbz     w0, 90f
    GV      w0, aud_nstts
    cbz     w0, 90f
    GV      w0, aud_timescale
    cbz     w0, 90f
    GV      w0, aud_rate
    cbz     w0, 90f
    // duracoes: expandir stts (so amostras guardadas)
    mov     w20, #0
    mov     w21, #0
1:  GV      w0, aud_nstts
    cmp     w21, w0
    b.ge    2f
    GP      x0, aud_stts
    add     x0, x0, w21, uxtw #3
    ldr     w22, [x0]
    ldr     w23, [x0, #4]
3:  cbz     w22, 4f
    cmp     w20, w19
    b.ge    2f
    GP      x0, aud_samples
    add     x0, x0, w20, uxtw #4
    str     w23, [x0, #8]
    add     w20, w20, #1
    sub     w22, w22, #1
    b       3b
4:  add     w21, w21, #1
    b       1b
2:  cmp     w20, w19
    b.lt    90f
    // offsets: chunks x samples_per_chunk
    GP      x0, aud_stsc
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    90f
    mov     w20, #0                 // amostra
    mov     w21, #0                 // chunk
    mov     w24, #0                 // entrada stsc activa
10: GV      w0, aud_nchunks
    cmp     w21, w0
    b.ge    11f
    cmp     w20, w19
    b.ge    11f
12: add     w0, w24, #1
    GV      w1, aud_nstsc
    cmp     w0, w1
    b.ge    13f
    GP      x0, aud_stsc
    mov     w1, #12
    mul     w2, w24, w1
    add     x0, x0, x2
    ldr     w1, [x0, #12]
    add     w2, w21, #1
    cmp     w1, w2
    b.gt    13f
    add     w24, w24, #1
    b       12b
13: GP      x0, aud_stsc
    mov     w1, #12
    mul     w1, w24, w1
    add     x0, x0, x1
    ldr     w22, [x0, #4]           // samples_per_chunk
    cbz     w22, 90f
    GP      x0, aud_chunk_off
    ldr     x25, [x0, w21, uxtw #3]
14: cbz     w22, 15f
    cmp     w20, w19
    b.ge    15f
    GP      x0, aud_samples
    add     x0, x0, w20, uxtw #4
    ldr     w23, [x0, #4]
    cbz     w23, 90f
    add     x1, x25, x23
    GV      w2, vid_file_size
    cmp     x1, x2
    b.hi    90f
    str     w25, [x0]
    mov     x25, x1
    add     w20, w20, #1
    sub     w22, w22, #1
    b       14b
15: add     w21, w21, #1
    b       10b
11: cmp     w20, w19
    b.lt    90f
    // --- totais: priming, atraso, duracao de apresentacao ---
    GV      x0, aud_elst_media
    cmp     x0, #0
    b.le    20f
    GV      w1, aud_rate
    mul     x0, x0, x1
    GV      w1, aud_timescale
    udiv    x0, x0, x1
    SV      aud_skip_frames, w0
20: GV      x0, aud_elst_delay
    cbz     x0, 21f
    GV      w1, mp4_movie_timescale
    cbz     w1, 21f
    mov     x2, #1000
    mul     x0, x0, x2
    udiv    x0, x0, x1
    mov     x1, #60000
    cmp     x0, x1
    b.le    22f
    mov     x0, x1                  // atraso absurdo: teto 60 s
22: SV      aud_delay_ms, w0
    GV      w1, aud_rate
    mul     x0, x0, x1
    mov     x1, #1000
    udiv    x0, x0, x1
    SV      aud_silence_frames, w0
21: // frames de media disponiveis = dur_ticks*rate/timescale
    GV      x0, aud_dur_ticks
    GV      w1, aud_rate
    mul     x0, x0, x1
    GV      w1, aud_timescale
    udiv    x0, x0, x1              // media_frames
    GV      w1, aud_skip_frames
    sub     x0, x0, x1
    cmp     x0, #0
    b.ge    23f
    mov     x0, #0
23: str     x0, [sp, #72]           // pres disponivel
    GV      x0, aud_elst_seg
    cbz     x0, 24f
    GV      w1, mp4_movie_timescale
    cbz     w1, 24f
    GV      w2, aud_rate
    mul     x0, x0, x2
    udiv    x0, x0, x1              // frames do segmento elst
    SV      aud_seg_frames, x0
    ldr     x1, [sp, #72]
    cmp     x0, x1
    b.ge    24f
    str     x0, [sp, #72]           // pres = min(segmento, media)
24: // teto PCM: 8388608 frames estereo (dobro em mono)
    mov     w0, #8388608
    GV      w1, aud_out_ch
    cmp     w1, #1
    b.ne    25f
    lsl     w0, w0, #1
25: GV      w1, aud_silence_frames
    sub     w0, w0, w1              // room p/ apresentacao
    cmp     w0, #0
    b.ge    26f
    mov     w0, #0
26: ldr     x1, [sp, #72]
    cmp     x1, x0
    b.le    27f
    mov     x1, x0
    mov     w0, #1
    SV      aud_truncated, w0
27: GV      w0, aud_silence_frames
    add     x0, x0, x1
    SV      aud_total_frames, w0
    GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_MP3
    b.ne    28f
    GV      w0, aud_skip_frames      // MP3: priming fica no PCM
    SV      aud_clock_offset, w0
    GV      w1, aud_total_frames     // total inclui o priming
    add     w1, w1, w0
    SV      aud_total_frames, w1
    b       29f
28: GV      w0, aud_silence_frames    // AAC: escrita apos silencio
    SV      aud_write_frame, w0
29: mov     w0, #0
    SV      aud_valid_from, w0
    SV      aud_next_samp, w0
    GV      w0, aud_skip_frames
    SV      aud_skip_left, w0
    GV      w0, aud_total_frames
    cbz     w0, 90f
    mov     w0, #0
    b       99f
90: mov     w0, #AUD_ERR_TABLES
    bl      aud_fail
99: ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #112
    ret

// aud_parse_trak: x0=trak ptr x1=end -> w0=0/-1
// Falha de audio nunca invalida o video (mudo dito).
aud_parse_trak:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w0, #1
    SV      aud_present, w0
    mov     x0, #-2
    SV      aud_elst_media, x0
    mov     x0, #0
    SV      aud_elst_delay, x0
    SV      aud_elst_seg, x0
    mov     x0, x19
    mov     x1, x20
    mov     w2, #0
    bl      aud_walk_trak
    cbnz    w0, 9f
    GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_AAC
    b.eq    1f
    cmp     w0, #AUD_CODEC_MP3
    b.eq    1f
    mov     w0, #AUD_CODEC_UNSUP
    SV      aud_codec, w0
    mov     w0, #AUD_ERR_CODEC
    bl      aud_fail
    b       9f
1:  bl      aud_build_samples
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// aud_supported -> w0=1 se AAC/MP3 parseado sem erro
aud_supported:
    GV      w0, aud_present
    cbz     w0, 9f
    GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_AAC
    b.eq    1f
    cmp     w0, #AUD_CODEC_MP3
    b.ne    9f
1:  GV      w0, aud_err
    cbnz    w0, 9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// aud_decode_one: descodifica a proxima amostra AAC e copia
// p/ md_pcm_buf (descartando priming) -> w0=1 descodificou,
// 0 = nao ha mais, -1 erro (aud_err posto, total=escrito)
aud_decode_one:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GV      w19, aud_next_samp
    GV      w0, aud_nsamp
    cmp     w19, w0
    b.ge    80f
    GV      w0, aud_write_frame
    GV      w1, aud_total_frames
    cmp     w0, w1
    b.ge    80f
    GP      x20, aud_samples
    add     x20, x20, w19, uxtw #4
    ldr     w21, [x20, #4]          // size
    GP      x0, aud_samp_buf
    ldr     w1, [x20]               // off
    mov     w2, w21
    bl      md_vid_read_at
    cmp     w0, w21
    b.ne    91f
    GP      x0, aud_samp_buf
    mov     w1, w21
    bl      md_aac_decode_raw       // -> 1024 frames aac_frame_buf
    cmp     w0, #0
    b.lt    92f
    GV      w0, md_aac_frame_ch
    GV      w1, aud_out_ch
    cbz     w1, 1f
    cmp     w0, w1
    b.ne    92f                     // canais mudaram a meio
    b       2f
1:  SV      aud_out_ch, w0
2:  // descartar priming restante
    GV      w22, aud_skip_left
    cmp     w22, #1024
    b.le    3f
    mov     w22, #1024
3:  GV      w0, aud_skip_left
    sub     w0, w0, w22
    SV      aud_skip_left, w0
    mov     w0, #1024
    sub     w0, w0, w22             // frames uteis
    GV      w1, aud_total_frames
    GV      w2, aud_write_frame
    sub     w1, w1, w2              // room
    cmp     w0, w1
    b.le    4f
    mov     w0, w1
4:  str     w0, [sp, #40]           // n frames a copiar
    cbz     w0, 5f
    GV      w9, aud_out_ch
    GP      x0, md_pcm_buf
    GV      w2, aud_write_frame
    mul     w2, w2, w9
    add     x0, x0, w2, uxtw #1     // dst
    GP      x1, aac_frame_buf
    mul     w2, w22, w9
    add     x1, x1, w2, uxtw #1     // src apos priming
    ldr     w2, [sp, #40]
    mul     w2, w2, w9
    lsl     w2, w2, #1              // bytes
    bl      md_memcpy
    GV      w0, aud_write_frame
    ldr     w1, [sp, #40]
    add     w0, w0, w1
    SV      aud_write_frame, w0
5:  add     w19, w19, #1
    SV      aud_next_samp, w19
    GV      w0, aud_decoded_samps
    add     w0, w0, #1
    SV      aud_decoded_samps, w0
    mov     w0, #1
    b       99f
80: mov     w0, #0
    b       99f
91: mov     w0, #AUD_ERR_READ
    b       93f
92: mov     w0, #AUD_ERR_DECODE
93: bl      aud_fail
    GV      w0, aud_write_frame      // toca o que ja descodificou
    SV      aud_total_frames, w0
    mov     w0, #-1
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// aud_prime_until: w0=frame alvo, w1=orcamento de amostras
aud_prime_until:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
1:  cbz     w20, 9f
    GV      w0, aud_write_frame
    cmp     w0, w19
    b.ge    9f
    bl      aud_decode_one
    cmp     w0, #0
    b.le    9f
    sub     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// aud_mp3_prepare: junta amostras MP3 e descodifica inteiro
// p/ md_pcm_buf (com silencio do elst a frente) -> w0=0/-1
aud_mp3_prepare:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GV      w0, aud_mp3_ready
    cbnz    w0, 80f
    mov     w19, #0                 // amostra
    mov     w20, #0                 // bytes juntos
1:  GV      w0, aud_nsamp
    cmp     w19, w0
    b.ge    2f
    GP      x0, aud_samples
    add     x0, x0, w19, uxtw #4
    ldr     w21, [x0, #4]
    add     w0, w20, w21
    movz    w1, #0
    movk    w1, #128, lsl #16
    cmp     w0, w1
    b.gt    3f                      // nao cabe: truncado dito
    GP      x0, md_out_buf
    add     x0, x0, w20, uxtw
    GP      x1, aud_samples
    add     x1, x1, w19, uxtw #4
    ldr     w1, [x1]
    mov     w2, w21
    str     w21, [sp, #40]
    bl      md_vid_read_at
    ldr     w21, [sp, #40]
    cmp     w0, w21
    b.ne    91f
    add     w20, w20, w21
    add     w19, w19, #1
    b       1b
3:  mov     w0, #1
    SV      aud_truncated, w0
2:  cbz     w20, 91f
    GP      x0, md_out_buf
    mov     w1, w20
    bl      md_mp3_decode_buf        // -> md_pcm_buf, md_aud_*
    cbnz    w0, 92f
    GV      w0, md_aud_rate
    SV      aud_rate, w0
    GV      w0, md_aud_ch
    SV      aud_ch, w0
    SV      aud_out_ch, w0
    GV      w21, md_aud_frames       // frames descodificados
    GV      w22, aud_silence_frames
    cbz     w22, 5f
    // deslocar PCM p/ a direita (silencio do elst a frente),
    // copia de tras p/ a frente em halfwords
    GV      w0, aud_out_ch
    mul     w1, w21, w0             // halfwords uteis
    mul     w2, w22, w0             // halfwords de silencio
    add     w3, w1, w2
    mov     w0, #8388608*2          // teto halfwords (32 MB)
    cmp     w3, w0
    b.le    4f
    sub     w1, w0, w2              // truncar o fim
    mov     w0, #1
    SV      aud_truncated, w0
    GV      w0, aud_out_ch
    udiv    w21, w1, w0
4:  GP      x0, md_pcm_buf
    mov     w3, w1
41: cbz     w3, 42f
    sub     w3, w3, #1
    ldrh    w4, [x0, w3, uxtw #1]
    add     w5, w3, w2
    strh    w4, [x0, w5, uxtw #1]
    b       41b
42: mov     w3, #0
43: cmp     w3, w2
    b.ge    5f
    strh    wzr, [x0, w3, uxtw #1]
    add     w3, w3, #1
    b       43b
5:  add     w0, w22, w21
    GV      w1, aud_total_frames     // nao passar da apresentacao
    cbz     w1, 51f                  // (padding final do MP3 fora)
    cmp     w0, w1
    b.le    51f
    mov     w0, w1
51: SV      aud_total_frames, w0
    SV      aud_write_frame, w0
    mov     w0, #0
    SV      aud_valid_from, w0
    GV      w0, aud_nsamp
    SV      aud_next_samp, w0
    SV      aud_decoded_samps, w0
    mov     w0, #1
    SV      aud_mp3_ready, w0
80: mov     w0, #0
    b       99f
91: mov     w0, #AUD_ERR_READ
    bl      aud_fail
    b       99f
92: mov     w0, #AUD_ERR_DECODE
    bl      aud_fail
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// aud_seek_frame: w0=frame PCM destino (buffer) -> w0=0/-1
// AAC: dentro do ja descodificado e instantaneo; fora,
// reposiciona o descodificador na amostra do destino (com
// uma amostra de priming p/ o overlap) e descodifica a
// frente. MP3: descodificado inteiro, so move o cursor.
aud_seek_frame:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    GV      w0, aud_total_frames
    cmp     w19, w0
    b.le    1f
    mov     w19, w0
1:  cmp     w19, #0
    b.ge    2f
    mov     w19, #0
2:  SV      aud_pending_frame, w19
    GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_MP3
    b.eq    70f
    // AAC dentro do valido?
    GV      w0, aud_valid_from
    cmp     w19, w0
    b.lt    3f
    GV      w0, aud_write_frame
    cmp     w19, w0
    b.gt    3f
    // ja descodificado: primar a frente e mover cursor
    GV      w0, aud_rate
    lsr     w0, w0, #1
    add     w0, w19, w0
    mov     w1, #128
    bl      aud_prime_until
    b       60f
3:  // reposicionar: amostra que contem o frame de media
    GV      w0, aud_silence_frames
    sub     w20, w19, w0            // frame de apresentacao
    cmp     w20, #0
    b.ge    31f
    mov     w20, #0
31: GV      w0, aud_skip_frames
    add     w20, w20, w0            // frame de media alvo
    // procurar amostra por duracoes acumuladas (ticks->frames)
    mov     w21, #0                 // j
    mov     x22, #0                 // ticks acumulados
32: GV      w0, aud_nsamp
    cmp     w21, w0
    b.ge    33f
    GP      x0, aud_samples
    add     x0, x0, w21, uxtw #4
    ldr     w0, [x0, #8]            // dur ticks
    add     x1, x22, x0
    GV      w2, aud_rate
    mul     x1, x1, x2
    GV      w2, aud_timescale
    udiv    x1, x1, x2              // frame de media no fim de j
    cmp     x1, x20
    b.gt    33f
    GP      x0, aud_samples
    add     x0, x0, w21, uxtw #4
    ldr     w0, [x0, #8]
    add     x22, x22, x0
    add     w21, w21, #1
    b       32b
33: GV      w0, aud_nsamp
    cmp     w21, w0
    b.lt    34f
    sub     w21, w0, #1
34: // frame de media no inicio da amostra j
    GV      w0, aud_rate
    mul     x22, x22, x0
    GV      w0, aud_timescale
    udiv    x22, x22, x0            // media_start
    GV      w0, aud_sf_index
    GV      w1, aud_chan_config
    bl      md_aac_reset
    cbnz    w0, 90f
    cbz     w21, 35f
    // priming: descodificar j-1 e descartar (overlap)
    sub     w0, w21, #1
    GP      x1, aud_samples
    add     x1, x1, w0, uxtw #4
    ldr     w2, [x1, #4]
    str     w2, [sp, #40]
    GP      x0, aud_samp_buf
    ldr     w1, [x1]
    bl      md_vid_read_at
    ldr     w2, [sp, #40]
    cmp     w0, w2
    b.ne    91f
    GP      x0, aud_samp_buf
    mov     w1, w2
    bl      md_aac_decode_raw
    cmp     w0, #0
    b.lt    90f
    GV      w0, aud_decoded_samps
    add     w0, w0, #1
    SV      aud_decoded_samps, w0
35: SV      aud_next_samp, w21
    // escrita comeca no frame de apresentacao da amostra j
    GV      w0, aud_skip_frames
    sub     x0, x22, x0             // pres_start (pode ser <0)
    cmp     x0, #0
    b.ge    36f
    // parte inicial ainda e priming por descartar
    neg     x1, x0
    SV      aud_skip_left, w1
    mov     x0, #0
    b       37f
36: mov     w1, #0
    SV      aud_skip_left, w1
37: GV      w1, aud_silence_frames
    add     w0, w0, w1
    SV      aud_write_frame, w0
    SV      aud_valid_from, w0
    GV      w0, aud_rate
    lsr     w0, w0, #1
    add     w0, w19, w0
    mov     w1, #128
    bl      aud_prime_until
    b       60f
60: GV      w0, aud_started
    cbz     w0, 80f
    GV      w0, aud_pending_frame
    GV      w1, aud_total_frames
    cmp     w0, w1
    b.le    61f
    mov     w0, w1
61: bl      sound_pcm_seek
    mov     w0, #0
    SV      aud_ended, w0
    SV      aud_buffering, w0
80: mov     w0, #0
    b       99f
70: // MP3
    GV      w0, aud_started
    cbz     w0, 80b
    GV      w0, aud_pending_frame
    bl      sound_pcm_seek
    mov     w0, #0
    SV      aud_ended, w0
    b       80b
90: mov     w0, #AUD_ERR_DECODE
    bl      aud_fail
    b       99f
91: mov     w0, #AUD_ERR_READ
    bl      aud_fail
99: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// md_vid_aud_seek_ms/aud_seek_ms: x0=ms -> w0=0/-1
md_vid_aud_seek_ms:
aud_seek_ms:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0
    bl      aud_supported
    cbz     w0, 9f
    cmp     x19, #0
    b.ge    1f
    mov     x19, #0
1:  GV      w0, aud_rate
    mul     x19, x19, x0
    mov     x0, #1000
    udiv    x19, x19, x0
    GV      w0, aud_clock_offset
    add     x19, x19, x0
    mov     w0, w19
    bl      aud_seek_frame
    b       10f
9:  mov     w0, #-1
10: ldp     x19, x30, [sp], #16
    ret

// md_vid_aud_start: arranca/retoma o audio no cursor actual
// -> w0=0 a tocar, -1 sem audio suportado (video mudo)
md_vid_aud_start:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    bl      aud_supported
    cbz     w0, 90f
    GV      w0, aud_started
    cbz     w0, 1f
    GV      w0, aud_buffering
    cbnz    w0, 80f                 // pump retoma quando houver
    mov     w0, #0
    bl      sound_pcm_pause
    b       80f
1:  GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_MP3
    b.ne    2f
    bl      aud_mp3_prepare
    cbnz    w0, 91f
    b       3f
2:  // AAC: posicionar no cursor pendente e primar 1 s
    GV      w0, aud_pending_frame
    bl      aud_seek_frame
    cbnz    w0, 91f
    GV      w0, aud_pending_frame
    GV      w1, aud_rate
    add     w0, w0, w1
    mov     w1, #256
    bl      aud_prime_until
    // silencio inicial a zero (regiao antes da escrita valida)
    GV      w0, aud_silence_frames
    cbz     w0, 3f
    GP      x0, md_pcm_buf
    GV      w1, aud_out_ch
    GV      w2, aud_silence_frames
    mul     w2, w2, w1
    lsl     w2, w2, #1
    mov     w1, #0
    bl      md_memset
3:  GP      x0, md_pcm_buf
    GV      w1, aud_total_frames
    GV      w2, aud_rate
    mov     w3, #16
    GV      w4, aud_out_ch
    bl      sound_pcm_start
    cbnz    w0, 91f
    mov     w0, #1
    SV      aud_started, w0
    mov     w0, #0
    SV      aud_ended, w0
    SV      aud_buffering, w0
    GV      w0, aud_pending_frame
    cbz     w0, 4f
    bl      sound_pcm_seek
4:  mov     w0, #0
    bl      sound_pcm_pause
80: mov     w0, #0
    b       99f
90: mov     w0, #-1
    b       99f
91: GP      x0, md_str_aud_fail
    bl      md_set_status
    mov     w0, #-1
99: ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// md_vid_aud_pause: w0=1 pausa, 0 retoma (se arrancado)
md_vid_aud_pause:
    GV      w1, aud_started
    cbz     w1, 9f
    b       sound_pcm_pause
9:  ret

// md_vid_aud_stop: para o PCM do video (troca de app/arquivo)
md_vid_aud_stop:
    stp     x19, x30, [sp, #-16]!
    GV      w0, aud_started
    cbz     w0, 9f
    bl      sound_pcm_stop
    mov     w0, #0
    SV      aud_started, w0
    SV      aud_buffering, w0
9:  ldp     x19, x30, [sp], #16
    ret

// md_vid_aud_pump: descodifica AAC a frente do cursor; se o
// cursor alcancar a escrita, pausa os dois (nunca perde
// audio nem toca lixo) ate haver margem outra vez.
md_vid_aud_pump:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    GV      w0, aud_started
    cbz     w0, 99f
    GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_AAC
    b.ne    99f
    bl      sound_pcm_pos
    mov     w19, w0                 // cursor
    GV      w0, aud_write_frame
    sub     w20, w0, w19            // margem escrita
    GV      w0, aud_rate
    lsl     w0, w0, #1              // alvo: 2 s a frente
    cmp     w20, w0
    b.ge    5f
    GV      w0, aud_rate
    lsr     w0, w0, #2
    cmp     w20, w0
    mov     w1, #8
    mov     w2, #32
    csel    w1, w2, w1, lt          // margem curta: mais orcamento
    GV      w0, aud_rate
    lsl     w0, w0, #1
    add     w0, w19, w0
    bl      aud_prime_until
    bl      sound_pcm_pos
    mov     w19, w0
    GV      w0, aud_write_frame
    sub     w20, w0, w19
5:  GV      w0, aud_next_samp
    GV      w1, aud_nsamp
    cmp     w0, w1
    b.ge    6f
    GV      w0, aud_write_frame
    GV      w1, aud_total_frames
    cmp     w0, w1
    b.ge    6f
    cmp     w20, #0
    b.gt    6f
    // cursor alcancou a escrita com audio por descodificar
    GV      w0, aud_buffering
    cbnz    w0, 99f
    mov     w0, #1
    SV      aud_buffering, w0
    GV      w0, aud_underruns
    add     w0, w0, #1
    SV      aud_underruns, w0
    mov     w0, #1
    bl      sound_pcm_pause
    GP      x0, md_str_aud_buffering
    bl      md_set_status
    b       99f
6:  GV      w0, aud_buffering
    cbz     w0, 99f
    GV      w0, aud_rate
    lsr     w0, w0, #2
    cmp     w20, w0
    b.lt    99f
    mov     w0, #0
    SV      aud_buffering, w0
    GV      w0, vid_playing
    cbz     w0, 99f
    mov     w0, #0
    bl      sound_pcm_pause
99: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// md_vid_aud_clock_ms -> x0=ms de apresentacao ou -1
md_vid_aud_clock_ms:
    stp     x19, x30, [sp, #-16]!
    GV      w0, aud_started
    cbz     w0, 9f
    bl      sound_pcm_pos
    GV      w1, aud_clock_offset
    sub     x0, x0, x1
    mov     x1, #1000
    mul     x0, x0, x1
    GV      w1, aud_rate
    cbz     w1, 9f
    sdiv    x0, x0, x1
    b       10f
9:  mov     x0, #-1
10: ldp     x19, x30, [sp], #16
    ret

// aud_check_ended -> w0=1 se o audio acabou neste instante
aud_check_ended:
    stp     x19, x30, [sp, #-16]!
    GV      w0, aud_started
    cbz     w0, 8f
    GV      w0, aud_ended
    cbnz    w0, 8f
    bl      sound_pcm_pos
    GV      w1, aud_total_frames
    cmp     w0, w1
    b.lt    8f
    mov     w0, #1
    SV      aud_ended, w0
    mov     w0, #0
    SV      aud_buffering, w0
    mov     w0, #1
    b       9f
8:  mov     w0, #0
9:  ldp     x19, x30, [sp], #16
    ret

// md_vid_aud_mute_toggle: mudo on/off (guarda o volume)
md_vid_aud_mute_toggle:
    stp     x19, x30, [sp, #-16]!
    GV      w0, aud_muted
    cbnz    w0, 1f
    bl      sound_get_volume
    cbz     w0, 1f                  // volume 0: ligar
    SV      aud_vol_saved, w0
    mov     w0, #0
    bl      sound_set_volume
    mov     w0, #1
    SV      aud_muted, w0
    GP      x0, md_str_muted
    bl      md_set_status
    b       9f
1:  GV      w0, aud_vol_saved
    cbnz    w0, 2f
    mov     w0, #80
2:  bl      sound_set_volume
    mov     w0, #0
    SV      aud_muted, w0
    GP      x0, md_str_unmuted
    bl      md_set_status
9:  ldp     x19, x30, [sp], #16
    ret

// --- linha de audio p/ painel/estado ---
// aud_line_reset/add_str/add_dec: compoe aud_line_buf
aud_line_reset:
    GP      x0, aud_line_buf
    strb    wzr, [x0]
    ret
aud_line_add_str:                   // x0=str
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    GP      x0, aud_line_buf
    bl      md_strlen
    GP      x20, aud_line_buf
    add     x0, x20, x0
    mov     x1, x19
    bl      md_strcpy
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
aud_line_add_dec:                   // w0=valor
    stp     x19, x30, [sp, #-32]!
    str     w0, [sp, #16]
    GP      x0, aud_line_buf
    bl      md_strlen
    GP      x1, aud_line_buf
    add     x1, x1, x0
    ldr     w0, [sp, #16]
    bl      md_dec_to_buf
    ldp     x19, x30, [sp], #32
    ret

// aud_build_line: aud_line_buf = descricao honesta do audio
aud_build_line:
    stp     x19, x30, [sp, #-16]!
    bl      aud_line_reset
    GV      w0, vid_kind
    cbnz    w0, 1f
    GP      x0, md_str_aud_avi
    bl      aud_line_add_str
    b       99f
1:  GV      w0, aud_present
    cbnz    w0, 2f
    GP      x0, md_str_aud_none
    bl      aud_line_add_str
    b       99f
2:  bl      aud_supported
    cbnz    w0, 3f
    GP      x0, md_str_aud_unsup1
    bl      aud_line_add_str
    GP      x0, aud_codec_cc
    ldrb    w0, [x0]
    cbz     w0, 21f
    GP      x0, aud_codec_cc
    bl      aud_line_add_str
    GP      x0, md_str_space
    bl      aud_line_add_str
21: GP      x0, md_str_aud_unsup2
    bl      aud_line_add_str
    b       99f
3:  GP      x0, md_str_aud_label
    bl      aud_line_add_str
    GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_MP3
    b.eq    31f
    GP      x0, md_str_aac
    b       32f
31: GP      x0, md_str_mp3
32: bl      aud_line_add_str
    GP      x0, md_str_space
    bl      aud_line_add_str
    GV      w0, aud_rate
    bl      aud_line_add_dec
    GP      x0, md_str_hz_ch
    bl      aud_line_add_str
    GV      w0, aud_out_ch
    bl      aud_line_add_dec
    GP      x0, md_str_ch_vol
    bl      aud_line_add_str
    bl      sound_get_volume
    bl      aud_line_add_dec
    GV      w0, aud_muted
    cbz     w0, 4f
    GP      x0, md_str_muted_tag
    bl      aud_line_add_str
4:  GV      w0, aud_truncated
    cbz     w0, 99f
    GP      x0, md_str_aud_trunc
    bl      aud_line_add_str
99: ldp     x19, x30, [sp], #16
    ret

// aud_open_status: estado apos abrir H.264 (com/sem audio)
aud_open_status:
    stp     x19, x30, [sp, #-16]!
    GV      w0, aud_present
    cbnz    w0, 1f
    GP      x0, md_str_h264_mute
    bl      md_set_status
    b       99f
1:  bl      aud_supported
    cbz    w0, 2f
    GV      w0, aud_codec
    cmp     w0, #AUD_CODEC_MP3
    b.eq    3f
    GP      x0, md_str_h264_aac
    b       4f
3:  GP      x0, md_str_h264_mp3
4:  bl      md_set_status
    b       99f
2:  GP      x0, md_str_h264_audunsup
    bl      md_set_status
99: ldp     x19, x30, [sp], #16
    ret

// --- PTS do video (stts + elst) ---
// vid_pts_ms_next -> x0=PTS ms da proxima amostra
vid_pts_ms_next:
    GV      w0, mp4_timescale
    cbz     w0, 1f
    GV      x0, vid_next_pts_ticks
    mov     x1, #1000
    mul     x0, x0, x1
    GV      w1, mp4_timescale
    udiv    x0, x0, x1
    GV      x1, vid_start_ms
    add     x0, x0, x1
    ret
1:  GV      w0, vid_next
    GV      w1, vid_frame_ms
    mul     x0, x0, x1
    ret

// vid_sample_pts_ms: w0=amostra -> x0=PTS ms
vid_sample_pts_ms:
    mov     w2, w0
    mov     x0, #0                  // ticks acumulados
    mov     w3, #0
1:  cmp     w3, w2
    b.ge    2f
    GP      x1, vid_samples
    add     x1, x1, w3, uxtw #4
    ldr     w1, [x1, #8]
    add     x0, x0, x1
    add     w3, w3, #1
    b       1b
2:  GV      w1, mp4_timescale
    cbz     w1, 3f
    mov     x1, #1000
    mul     x0, x0, x1
    GV      w1, mp4_timescale
    udiv    x0, x0, x1
    GV      x1, vid_start_ms
    add     x0, x0, x1
    ret
3:  GV      w1, vid_frame_ms
    mul     x0, x2, x1
    ret

// vid_sample_at_ms: x0=ms -> w0=ultima amostra com PTS<=ms
vid_sample_at_ms:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  GV      w0, vid_nframes
    sub     w0, w0, #1
    cmp     w20, w0
    b.ge    9f
    add     w0, w20, #1
    bl      vid_sample_pts_ms
    cmp     x0, x19
    b.gt    9f
    add     w20, w20, #1
    b       1b
9:  mov     w0, w20
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// Folha de calculo: 8 colunas x 12 linhas, celulas de 24
// carateres. Valores em ponto fixo x1000 (int64). Formulas:
// =A1+B2*3, parenteses, SUM(A1:B3), numeros decimais.
// ------------------------------------------------------------
.equ SH_COLS, 8
.equ SH_ROWS, 12
.equ SH_CELL, 24

// sh_cell_ptr: w0=col w1=row -> x0
sh_cell_ptr:
    mov     w2, #SH_COLS
    mul     w1, w1, w2
    add     w1, w1, w0
    mov     w2, #SH_CELL
    mul     w1, w1, w2
    GP      x0, sh_cells
    add     x0, x0, x1
    ret

sh_clear:
    GP      x0, sh_cells
    mov     w1, #0
    mov     x2, #(SH_COLS*SH_ROWS*SH_CELL)
    b       md_memset

// sh_parse_number: x0=ptr -> x0=valor x1000, x1=ptr apos
// (sinal opcional, parte decimal ate 3 digitos)
sh_parse_number:
    mov     x2, #0                  // sinal
    ldrb    w3, [x0]
    cmp     w3, #'-'
    b.ne    1f
    mov     x2, #1
    add     x0, x0, #1
1:  cmp     w3, #'+'
    b.ne    2f
    add     x0, x0, #1
2:  mov     x3, #0                  // inteiro
3:  ldrb    w4, [x0]
    cmp     w4, #'0'
    b.lt    4f
    cmp     w4, #'9'
    b.gt    4f
    mov     x5, #10
    mul     x3, x3, x5
    sub     w4, w4, #'0'
    add     x3, x3, x4
    add     x0, x0, #1
    b       3b
4:  mov     x5, #1000
    mul     x3, x3, x5
    ldrb    w4, [x0]
    cmp     w4, #'.'
    b.eq    5f
    cmp     w4, #','
    b.ne    8f
    // virgula decimal so se seguida de digito
    ldrb    w4, [x0, #1]
    cmp     w4, #'0'
    b.lt    8f
    cmp     w4, #'9'
    b.gt    8f
5:  add     x0, x0, #1
    mov     x5, #100                // peso do 1o decimal
6:  ldrb    w4, [x0]
    cmp     w4, #'0'
    b.lt    8f
    cmp     w4, #'9'
    b.gt    8f
    sub     w4, w4, #'0'
    mul     x4, x4, x5
    add     x3, x3, x4
    add     x0, x0, #1
    mov     x4, #10
    udiv    x5, x5, x4
    cbnz    x5, 6b
    // digitos extra: saltar
7:  ldrb    w4, [x0]
    cmp     w4, #'0'
    b.lt    8f
    cmp     w4, #'9'
    b.gt    8f
    add     x0, x0, #1
    b       7b
8:  mov     x1, x0
    cbz     x2, 9f
    neg     x3, x3
9:  mov     x0, x3
    ret

// Avaliador recursivo: sh_ptr global, sh_depth anti-ciclo.
// sh_eval_expr -> x0 valor; sh_err=1 em erro/div0.
sh_skip_ws:
    GV      x0, sh_ptr
1:  ldrb    w1, [x0]
    cmp     w1, #' '
    b.ne    2f
    add     x0, x0, #1
    b       1b
2:  SV      sh_ptr, x0
    ret

sh_eval_expr:
    stp     x19, x30, [sp, #-16]!
    bl      sh_eval_term
    mov     x19, x0
1:  bl      sh_skip_ws
    GV      x0, sh_ptr
    ldrb    w1, [x0]
    cmp     w1, #'+'
    b.eq    2f
    cmp     w1, #'-'
    b.ne    9f
    add     x0, x0, #1
    SV      sh_ptr, x0
    bl      sh_eval_term
    sub     x19, x19, x0
    b       1b
2:  add     x0, x0, #1
    SV      sh_ptr, x0
    bl      sh_eval_term
    add     x19, x19, x0
    b       1b
9:  mov     x0, x19
    ldp     x19, x30, [sp], #16
    ret

sh_eval_term:
    stp     x19, x30, [sp, #-16]!
    bl      sh_eval_factor
    mov     x19, x0
1:  bl      sh_skip_ws
    GV      x0, sh_ptr
    ldrb    w1, [x0]
    cmp     w1, #'*'
    b.eq    2f
    cmp     w1, #'/'
    b.ne    9f
    add     x0, x0, #1
    SV      sh_ptr, x0
    bl      sh_eval_factor
    cbz     x0, 3f
    mov     x1, #1000
    mul     x19, x19, x1
    sdiv    x19, x19, x0
    b       1b
3:  mov     w0, #1
    SV      sh_err, w0
    b       1b
2:  add     x0, x0, #1
    SV      sh_ptr, x0
    bl      sh_eval_factor
    mul     x19, x19, x0
    mov     x1, #1000
    sdiv    x19, x19, x1
    b       1b
9:  mov     x0, x19
    ldp     x19, x30, [sp], #16
    ret

sh_eval_factor:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      sh_skip_ws
    GV      x19, sh_ptr
    ldrb    w0, [x19]
    cmp     w0, #'-'
    b.ne    1f
    add     x19, x19, #1
    SV      sh_ptr, x19
    bl      sh_eval_factor
    neg     x0, x0
    b       9f
1:  cmp     w0, #'('
    b.ne    2f
    add     x19, x19, #1
    SV      sh_ptr, x19
    bl      sh_eval_expr
    mov     x20, x0
    bl      sh_skip_ws
    GV      x0, sh_ptr
    ldrb    w1, [x0]
    cmp     w1, #')'
    b.ne    3f
    add     x0, x0, #1
    SV      sh_ptr, x0
3:  mov     x0, x20
    b       9f
2:  // SUM( ?
    ldrb    w0, [x19]
    cmp     w0, #'S'
    b.eq    4f
    cmp     w0, #'s'
    b.ne    5f
4:  ldrb    w0, [x19, #1]
    cmp     w0, #'U'
    b.eq    6f
    cmp     w0, #'u'
    b.ne    5f
6:  ldrb    w0, [x19, #2]
    cmp     w0, #'M'
    b.eq    11f
    cmp     w0, #'m'
    b.ne    5f
11: bl      sh_eval_sum
    b       9f
5:  // referencia celula? letra+digitos
    ldrb    w0, [x19]
    cmp     w0, #'A'
    b.lt    7f
    cmp     w0, #'H'
    b.le    8f
    cmp     w0, #'a'
    b.lt    7f
    cmp     w0, #'h'
    b.gt    7f
    sub     w0, w0, #32
8:  ldrb    w1, [x19, #1]
    cmp     w1, #'0'
    b.lt    7f
    cmp     w1, #'9'
    b.gt    7f
    sub     w0, w0, #'A'            // col
    str     w0, [sp, #24]
    add     x0, x19, #1
    bl      md_parse_uint
    SV      sh_ptr, x1
    sub     w0, w0, #1              // row
    cmp     w0, #SH_ROWS
    b.ge    10f
    cmp     w0, #0
    b.lt    10f
    mov     w1, w0
    ldr     w0, [sp, #24]
    bl      sh_cell_value
    b       9f
10: mov     w0, #1
    SV      sh_err, w0
    mov     x0, #0
    b       9f
7:  mov     x0, x19
    bl      sh_parse_number
    SV      sh_ptr, x1
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

sh_eval_sum:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GV      x19, sh_ptr
    add     x19, x19, #3            // SUM
    SV      sh_ptr, x19
    bl      sh_skip_ws
    GV      x0, sh_ptr
    ldrb    w1, [x0]
    cmp     w1, #'('
    b.ne    sh_sum_err
    add     x0, x0, #1
    SV      sh_ptr, x0
    bl      sh_parse_ref             // -> w0=col w1=row
    mov     w19, w0
    mov     w20, w1
    bl      sh_skip_ws
    GV      x0, sh_ptr
    ldrb    w1, [x0]
    cmp     w1, #':'
    b.ne    sh_sum_err
    add     x0, x0, #1
    SV      sh_ptr, x0
    bl      sh_parse_ref
    mov     w21, w0
    mov     w22, w1
    bl      sh_skip_ws
    GV      x0, sh_ptr
    ldrb    w1, [x0]
    cmp     w1, #')'
    b.ne    1f
    add     x0, x0, #1
    SV      sh_ptr, x0
1:  // normalizar intervalos
    cmp     w19, w21
    b.le    2f
    mov     w0, w19
    mov     w19, w21
    mov     w21, w0
2:  cmp     w20, w22
    b.le    3f
    mov     w0, w20
    mov     w20, w22
    mov     w22, w0
3:  mov     x0, #0
    str     x0, [sp, #40]           // soma
    str     w20, [sp, #48]          // row actual? usar regs
    // loops com registos guardados: r em pilha
    mov     w0, w20
    str     w0, [sp, #48]
    SV      sh_sum_c, w19
sh_sum_row:
    ldr     w0, [sp, #48]
    cmp     w0, w22
    b.gt    sh_sum_done
sh_sum_col:
    GV      w0, sh_sum_c
    cmp     w0, w21
    b.gt    sh_sum_row_next
    ldr     w1, [sp, #48]
    bl      sh_cell_value
    ldr     x1, [sp, #40]
    add     x1, x1, x0
    str     x1, [sp, #40]
    GV      w0, sh_sum_c
    add     w0, w0, #1
    SV      sh_sum_c, w0
    b       sh_sum_col
sh_sum_row_next:
    SV      sh_sum_c, w19
    ldr     w0, [sp, #48]
    add     w0, w0, #1
    str     w0, [sp, #48]
    b       sh_sum_row
sh_sum_done:
    ldr     x0, [sp, #40]
    b       sh_sum_ret
sh_sum_err:
    mov     w0, #1
    SV      sh_err, w0
    mov     x0, #0
sh_sum_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// sh_parse_ref: em sh_ptr -> w0=col w1=row (avanca sh_ptr)
sh_parse_ref:
    stp     x19, x30, [sp, #-32]!
    bl      sh_skip_ws
    GV      x19, sh_ptr
    ldrb    w0, [x19]
    cmp     w0, #'a'
    b.lt    1f
    sub     w0, w0, #32
1:  sub     w0, w0, #'A'
    str     w0, [sp, #16]
    add     x0, x19, #1
    bl      md_parse_uint
    SV      sh_ptr, x1
    sub     w1, w0, #1
    ldr     w0, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// sh_cell_value: w0=col w1=row -> x0 valor x1000
sh_cell_value:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    GV      w2, sh_depth
    cmp     w2, #24
    b.ge    9f
    add     w2, w2, #1
    SV      sh_depth, w2
    bl      sh_cell_ptr
    mov     x19, x0
    ldrb    w0, [x19]
    cmp     w0, #'='
    b.eq    1f
    // numero ou texto (texto=0)
    cmp     w0, #'-'
    b.eq    2f
    cmp     w0, #'0'
    b.lt    8f
    cmp     w0, #'9'
    b.gt    8f
2:  mov     x0, x19
    bl      sh_parse_number
    mov     x20, x0
    b       7f
1:  GV      x20, sh_ptr             // guardar ptr do avaliador
    add     x0, x19, #1
    SV      sh_ptr, x0
    bl      sh_eval_expr
    mov     x21, x0
    SV      sh_ptr, x20
    mov     x20, x21
    b       7f
8:  mov     x20, #0
7:  GV      w0, sh_depth
    sub     w0, w0, #1
    SV      sh_depth, w0
    mov     x0, x20
    b       10f
9:  mov     w0, #1
    SV      sh_err, w0
    mov     x0, #0
10: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// sh_format: x0=valor x1000 x1=buf -> escreve decimal limpo
sh_format:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    cmp     x19, #0
    b.ge    1f
    mov     w0, #'-'
    strb    w0, [x20], #1
    neg     x19, x19
1:  mov     x0, #1000
    udiv    x21, x19, x0            // inteiro
    msub    x19, x21, x0, x19       // fracao 0..999
    sub     sp, sp, #32
    add     x1, sp, #31
    strb    wzr, [x1]
    cbnz    x21, 2f
    sub     x1, x1, #1
    mov     w0, #'0'
    strb    w0, [x1]
    b       4f
2:  cbz     x21, 4f
    mov     x0, #10
    udiv    x2, x21, x0
    msub    x0, x2, x0, x21
    add     w0, w0, #'0'
    sub     x1, x1, #1
    strb    w0, [x1]
    mov     x21, x2
    b       2b
4:  mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
    add     sp, sp, #32
    cbz     x19, 9f
    mov     w0, #'.'
    strb    w0, [x20], #1
    // tres digitos, cortar zeros finais
    mov     x0, #100
    udiv    x1, x19, x0
    msub    x19, x1, x0, x19
    add     w1, w1, #'0'
    strb    w1, [x20], #1
    mov     x0, #10
    udiv    x1, x19, x0
    msub    x19, x1, x0, x19
    str     w1, [sp, #32]
    str     x19, [sp, #40]
    // segundo digito so se houver resto ou for nao-zero
    cbnz    w1, 5f
    cbnz    x19, 5f
    sub     x20, x20, #1            // fracao era x00: tirar 1o? nao:
    add     x20, x20, #1            // manter (ex. 0.100 -> 0.1 ja)
    b       9f
5:  ldr     w1, [sp, #32]
    add     w1, w1, #'0'
    strb    w1, [x20], #1
    ldr     x19, [sp, #40]
    cbz     x19, 9f
    add     w19, w19, #'0'
    strb    w19, [x20], #1
9:  strb    wzr, [x20]
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// sh_load_csv: md_file_buf/len -> celulas. Sem aspas com
// virgulas dentro (aspas simples sao retiradas).
sh_load_csv:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      sh_clear
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    mov     w21, #0                 // row
    mov     w22, #0                 // col
sh_csv_loop:
    cmp     x19, x20
    b.ge    sh_csv_done
    cmp     w21, #SH_ROWS
    b.ge    sh_csv_done
    // celula: ate , ou \n
    mov     w0, w22
    mov     w1, w21
    bl      sh_cell_ptr
    mov     x1, x0                  // destino
    mov     w2, #0                  // n
1:  cmp     x19, x20
    b.ge    2f
    ldrb    w3, [x19]
    cmp     w3, #','
    b.eq    2f
    cmp     w3, #'\n'
    b.eq    2f
    cmp     w3, #'\r'
    b.eq    3f
    cmp     w3, #'"'
    b.eq    3f
    cmp     w2, #(SH_CELL-1)
    b.ge    3f
    strb    w3, [x1, x2]
    add     w2, w2, #1
3:  add     x19, x19, #1
    b       1b
2:  strb    wzr, [x1, x2]
    cmp     x19, x20
    b.ge    sh_csv_done
    ldrb    w3, [x19], #1
    cmp     w3, #','
    b.ne    4f
    add     w22, w22, #1
    cmp     w22, #SH_COLS
    b.lt    sh_csv_loop
    // colunas a mais: saltar ate fim da linha
5:  cmp     x19, x20
    b.ge    sh_csv_done
    ldrb    w3, [x19], #1
    cmp     w3, #'\n'
    b.ne    5b
    mov     w22, #0
    add     w21, w21, #1
    b       sh_csv_loop
4:  mov     w22, #0
    add     w21, w21, #1
    b       sh_csv_loop
sh_csv_done:
    mov     w0, #0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// sh_save_csv: -> md_out_buf, w0=tamanho
sh_save_csv:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GP      x19, md_out_buf
    mov     x20, x19
    mov     w21, #0                 // row
1:  cmp     w21, #SH_ROWS
    b.ge    9f
    // ultima coluna nao vazia da linha
    mov     w22, #SH_COLS-1
2:  cmp     w22, #0
    b.lt    3f
    mov     w0, w22
    mov     w1, w21
    bl      sh_cell_ptr
    ldrb    w0, [x0]
    cbnz    w0, 3f
    sub     w22, w22, #1
    b       2b
3:  cmp     w22, #0
    b.lt    8f                      // linha vazia: so \n se nao for ultima?
    mov     w0, #0
    str     w0, [sp, #40]           // col
4:  ldr     w0, [sp, #40]
    cmp     w0, w22
    b.gt    7f
    cbz     w0, 5f
    mov     w1, #','
    strb    w1, [x20], #1
5:  ldr     w0, [sp, #40]
    mov     w1, w21
    bl      sh_cell_ptr
    mov     x1, x0
    mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       4b
7:  mov     w0, #'\n'
    strb    w0, [x20], #1
8:  add     w21, w21, #1
    b       1b
9:  sub     x0, x20, x19
    mov     w0, w0
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Apresentacoes: ate 12 slides; cada um titulo[64] +
// 6 linhas[64] + img[32]. Formato .prs: "# titulo", linhas,
// "img:nome", "---" separa slides.
// ------------------------------------------------------------
.equ SL_MAX, 12
.equ SL_SIZE, 480                   // 64+6*64+32

sl_clear:
    GP      x0, sl_slides
    mov     w1, #0
    mov     x2, #(SL_MAX*SL_SIZE)
    stp     x29, x30, [sp, #-16]!
    bl      md_memset
    mov     w0, #1
    SV      sl_count, w0
    mov     w0, #0
    SV      sl_cur, w0
    ldp     x29, x30, [sp], #16
    ret

// sl_ptr: w0=slide -> x0
sl_ptr:
    mov     w1, #SL_SIZE
    mul     w0, w0, w1
    GP      x1, sl_slides
    add     x0, x1, x0
    ret

sl_load_prs:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    bl      sl_clear
    GP      x19, md_file_buf
    GV      w0, md_file_len
    add     x20, x19, w0, uxtw
    mov     w21, #0                 // slide
    mov     w22, #0                 // linha (0..5, 6=titulo feito?)
    mov     w0, #0
    SV      sl_count, w0
sl_line_loop:
    cmp     x19, x20
    b.ge    sl_load_done
    // extrair linha p/ md_line_buf
    GP      x23, md_line_buf
    mov     w0, #0
1:  cmp     x19, x20
    b.ge    2f
    ldrb    w1, [x19], #1
    cmp     w1, #'\n'
    b.eq    2f
    cmp     w1, #'\r'
    b.eq    1b
    cmp     w0, #120
    b.ge    1b
    strb    w1, [x23, x0]
    add     w0, w0, #1
    b       1b
2:  strb    wzr, [x23, x0]
    // "---" novo slide
    ldrb    w0, [x23]
    cmp     w0, #'-'
    b.ne    3f
    ldrb    w0, [x23, #1]
    cmp     w0, #'-'
    b.ne    3f
    ldrb    w0, [x23, #2]
    cmp     w0, #'-'
    b.ne    3f
    add     w21, w21, #1
    cmp     w21, #SL_MAX
    b.ge    sl_load_done
    mov     w22, #0
    b       sl_line_loop
3:  // garantir contagem
    add     w0, w21, #1
    GV      w1, sl_count
    cmp     w0, w1
    b.le    4f
    SV      sl_count, w0
4:  ldrb    w0, [x23]
    cmp     w0, #'#'
    b.ne    5f
    // titulo: saltar "# "
    add     x1, x23, #1
    ldrb    w0, [x1]
    cmp     w0, #' '
    b.ne    6f
    add     x1, x1, #1
6:  mov     w0, w21
    str     x1, [sp, #48]
    bl      sl_ptr
    ldr     x1, [sp, #48]
    bl      md_strcpy
    b       sl_line_loop
5:  // img:nome
    ldrb    w0, [x23]
    cmp     w0, #'i'
    b.ne    7f
    ldrb    w0, [x23, #1]
    cmp     w0, #'m'
    b.ne    7f
    ldrb    w0, [x23, #2]
    cmp     w0, #'g'
    b.ne    7f
    ldrb    w0, [x23, #3]
    cmp     w0, #':'
    b.ne    7f
    mov     w0, w21
    bl      sl_ptr
    add     x0, x0, #448
    add     x1, x23, #4
    bl      md_strcpy
    b       sl_line_loop
7:  cmp     w22, #6
    b.ge    sl_line_loop
    ldrb    w0, [x23]
    cbz     w0, sl_line_loop        // linha vazia salta
    mov     w0, w21
    bl      sl_ptr
    add     x0, x0, #64
    lsl     w1, w22, #6
    add     x0, x0, x1
    mov     x1, x23
    bl      md_strcpy
    add     w22, w22, #1
    b       sl_line_loop
sl_load_done:
    GV      w0, sl_count
    cbnz    w0, 1f
    mov     w0, #1
    SV      sl_count, w0
1:  mov     w0, #0
    SV      sl_cur, w0
    mov     w0, #0
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// sl_save_prs: -> md_out_buf w0=tamanho
sl_save_prs:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GP      x19, md_out_buf
    mov     x20, x19
    mov     w21, #0
1:  GV      w0, sl_count
    cmp     w21, w0
    b.ge    9f
    cbz     w21, 2f
    GP      x1, md_str_sep
    mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
2:  mov     w0, #'#'
    strb    w0, [x20], #1
    mov     w0, #' '
    strb    w0, [x20], #1
    mov     w0, w21
    bl      sl_ptr
    mov     x1, x0
    mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
    mov     w0, #'\n'
    strb    w0, [x20], #1
    mov     w22, #0
3:  cmp     w22, #6
    b.ge    5f
    mov     w0, w21
    bl      sl_ptr
    add     x0, x0, #64
    lsl     w1, w22, #6
    add     x1, x0, x1
    ldrb    w0, [x1]
    cbz     w0, 4f
    mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
    mov     w0, #'\n'
    strb    w0, [x20], #1
4:  add     w22, w22, #1
    b       3b
5:  mov     w0, w21
    bl      sl_ptr
    add     x1, x0, #448
    ldrb    w0, [x1]
    cbz     w0, 6f
    GP      x1, md_str_imgprefix
    mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
    mov     w0, w21
    bl      sl_ptr
    add     x1, x0, #448
    mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
    mov     w0, #'\n'
    strb    w0, [x20], #1
6:  add     w21, w21, #1
    b       1b
9:  sub     x0, x20, x19
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Apps: abertura de ficheiros e estado comum
// ------------------------------------------------------------
md_load_embedded:                   // x0=nome -> w0=0 ok
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    GP      x20, md_embed_table
1:  ldr     x0, [x20]
    cbz     x0, 9f
    mov     x1, x19
    bl      strcmp
    cbnz    w0, 2f
    GP      x0, md_file_name
    mov     x1, x19
    bl      md_strcpy
    ldr     x1, [x20, #8]
    ldr     w2, [x20, #16]
    GP      x0, md_file_buf
    str     w2, [sp, #24]
    bl      md_memcpy
    ldr     w0, [sp, #24]
    SV      md_file_len, w0
    mov     w0, #0
    b       10f
2:  add     x20, x20, #32
    b       1b
9:  mov     w0, #-1
10: ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// md_open_current: w0=app; carrega selecao e prepara app
md_open_current:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #MD_APP_SHEET
    b.eq    md_open_sheet
    cmp     w19, #MD_APP_SLIDES
    b.eq    md_open_slides
    cmp     w19, #MD_APP_VIDEO
    b.eq    md_open_video
    bl      md_load_sel
    cbnz    w0, md_open_fail
    cmp     w19, #MD_APP_MIDI
    b.eq    md_open_midi
    cmp     w19, #MD_APP_IMG
    b.eq    md_open_img
    cmp     w19, #MD_APP_MUSIC
    b.eq    md_open_music
    cmp     w19, #MD_APP_VIDEO
    b.eq    md_open_video
    cmp     w19, #MD_APP_AUDIOED
    b.eq    md_open_audioed
    b       md_open_fail
md_open_midi:
    bl      midi_stop
    bl      md_midi_load
    cbnz    w0, md_open_badfmt
    GP      x0, md_str_midi_ok
    bl      md_set_status
    b       md_open_ok
md_open_img:
    mov     w0, #0
    SV      md_cover_ok, w0
    bl      md_decode_image
    cbnz    w0, md_open_badfmt
    GP      x0, md_str_img_ok
    bl      md_set_status
    b       md_open_ok
md_open_music:
    bl      sound_audio_stop
    bl      md_music_parse
    cbz    w0, 1f
    GV      w0, md_aac_error
    cmp     w0, #3
    b.ne    md_open_badfmt
    GP      x0, md_str_heaac
    bl      md_set_status
    b       md_open_fail
1:
    bl      md_music_tags            // titulo/artista/capa (se houver)
    GP      x0, md_str_music_ok
    bl      md_set_status
    b       md_open_ok
md_open_video:
    bl      md_video_open_current
    cbnz    w0, md_open_badfmt
    b       md_open_ok
md_open_audioed:
    bl      sound_audio_stop
    bl      md_wav_parse
    cbnz    w0, md_open_badfmt
    bl      md_audio_to_pcm16
    cbnz    w0, md_open_badfmt
    mov     w0, #0
    SV      aud_cursor, w0
    GP      x0, md_str_audio_ok
    bl      md_set_status
    b       md_open_ok
md_open_sheet:
    GP      x0, md_name_folha
    bl      md_load_name
    cbnz    w0, 1f
    bl      sh_load_csv
    b       2f
1:  bl      sh_clear
2:  mov     w0, #0
    SV      sh_sel_col, w0
    SV      sh_sel_row, w0
    GP      x0, md_str_sheet_ok
    bl      md_set_status
    b       md_open_ok
md_open_slides:
    GP      x0, md_name_slides
    bl      md_load_name
    cbnz    w0, 1f
    bl      sl_load_prs
    b       2f
1:  bl      sl_clear
2:  mov     w0, #-1
    SV      sl_img_slide, w0
    mov     w0, #0
    SV      sl_field, w0
    GP      x0, md_str_slides_ok
    bl      md_set_status
    b       md_open_ok
md_open_badfmt:
    GP      x0, md_str_badfmt
    bl      md_set_status
md_open_fail:
    mov     w0, #-1
    ldp     x19, x30, [sp], #16
    ret
md_open_ok:
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// md_ensure: w0=app; se mudou, parar audio e abrir
md_ensure:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    GV      w0, md_loaded_app
    cmp     w0, w19
    b.eq    9f
    bl      md_vid_aud_stop
    bl      sound_audio_stop
    bl      midi_stop
    mov     w0, #0
    SV      vid_playing, w0
    mov     w0, w19
    bl      md_scan
    mov     w0, w19
    bl      md_open_current
    SV      md_loaded_app, w19
9:  ldp     x19, x30, [sp], #16
    ret

// md_info_line: desenha "rotulo valor" em main_x, w0=y
// x1=rotulo w2=valor
md_info_line:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    GV      w0, md_main_x
    mov     w1, w19
    mov     x2, x20
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    mov     x0, x20
    bl      md_strlen
    lsl     w0, w0, #3
    GV      w1, md_main_x
    add     w0, w0, w1
    add     w0, w0, #8
    mov     w1, w19
    sxtw    x2, w21
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_waveform: w0=x w1=y w2=w w3=h (rel janela) forma de onda
// do audio actual (md_aud_ptr 16/8bit) com cursor aud_cursor
md_waveform:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, w22
    movz    w4, #9775
    movk    w4, #16, lsl #16
    bl      md_rect
    GV      w0, md_aud_frames
    cbz     w0, md_wave_ret
    mov     w23, #0                 // coluna
md_wave_col:
    cmp     w23, w21
    b.ge    md_wave_cursor
    // frames desta coluna
    GV      w0, md_aud_frames
    mul     w0, w23, w0
    udiv    w24, w0, w21            // inicio
    add     w0, w23, #1
    GV      w1, md_aud_frames
    mul     w0, w0, w1
    udiv    w25, w0, w21            // fim
    cmp     w25, w24
    b.gt    1f
    add     w25, w24, #1
1:  mov     w0, #32767
    str     w0, [sp, #64]           // min
    mov     w0, #-32768
    str     w0, [sp, #68]           // max
    str     w24, [sp, #72]          // f
md_wave_samp:
    ldr     w0, [sp, #72]
    cmp     w0, w25
    b.ge    md_wave_draw
    // amostra canal 0
    GV      x1, md_aud_ptr
    GV      w2, md_aud_ch
    mul     w0, w0, w2
    GV      w2, md_aud_bits
    cmp     w2, #16
    b.ne    2f
    ldrsh   w0, [x1, w0, uxtw #1]
    b       3f
2:  ldrb    w0, [x1, x0]
    sub     w0, w0, #128
    lsl     w0, w0, #8
3:  ldr     w1, [sp, #64]
    cmp     w0, w1
    b.ge    4f
    str     w0, [sp, #64]
4:  ldr     w1, [sp, #68]
    cmp     w0, w1
    b.le    5f
    str     w0, [sp, #68]
5:  // passo: amostrar no maximo 64 pontos por coluna
    GV      w0, md_aud_frames
    udiv    w0, w0, w21
    lsr     w0, w0, #6
    cbnz    w0, 6f
    mov     w0, #1
6:  ldr     w1, [sp, #72]
    add     w1, w1, w0
    str     w1, [sp, #72]
    b       md_wave_samp
md_wave_draw:
    // y de max/min: centro - v*h/65536
    lsr     w0, w22, #1
    add     w0, w20, w0             // centro
    str     w0, [sp, #64+8]
    ldr     w1, [sp, #68]
    mul     w1, w1, w22
    asr     w1, w1, #16
    ldr     w0, [sp, #72]
    sub     w1, w0, w1              // y topo
    ldr     w2, [sp, #64]
    mul     w2, w2, w22
    asr     w2, w2, #16
    sub     w2, w0, w2              // y fundo
    cmp     w2, w1
    b.gt    1f
    add     w2, w1, #1
1:  add     w0, w19, w23
    sub     w3, w2, w1
    mov     w2, #1
    movz    w4, #50780
    movk    w4, #255, lsl #16
    bl      md_rect
    add     w23, w23, #1
    b       md_wave_col
md_wave_cursor:
    GV      w0, aud_cursor
    cbz     w0, md_wave_ret
    GV      w1, md_aud_frames
    cbz     w1, md_wave_ret
    mul     w0, w0, w21
    udiv    w0, w0, w1
    add     w0, w19, w0
    mov     w1, w20
    mov     w2, #2
    mov     w3, w22
    movz    w4, #20285
    movk    w4, #217, lsl #16
    bl      md_rect
md_wave_ret:
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ---------- desenho por app ----------
md_draw_midi:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    GV      w0, midi_playing
    cbz     w0, 1f
    mov     w1, #0
    b       2f
1:  mov     w1, #-1
2:  mov     w0, #MD_APP_MIDI
    mov     w2, #1
    bl      md_draw_frame
    GV      w0, md_main_x
    mov     w1, #52
    GP      x2, md_file_name
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    mov     w0, #76
    GP      x1, md_str_tracks
    GV      w2, midi_ntracks
    bl      md_info_line
    mov     w0, #96
    GP      x1, md_str_div
    GV      w2, midi_div
    bl      md_info_line
    mov     w0, #116
    GP      x1, md_str_wave
    GV      w2, midi_wave
    bl      md_info_line
    mov     w0, #136
    GP      x1, md_str_vol
    bl      sound_get_volume
    mov     w2, w0
    mov     w0, #136
    GP      x1, md_str_vol
    bl      md_info_line
    // progresso
    GV      w0, midi_total_ticks
    cbz     w0, 3f
    GV      w1, midi_cur_tick
    mov     w2, #1000
    mul     w1, w1, w2
    udiv    w1, w1, w0
    b       4f
3:  mov     w1, #0
4:  GV      w0, md_main_x
    mov     w3, w1
    mov     w1, #164
    GV      w2, md_main_w
    bl      md_progress
    // piano: 2 oitavas a partir de Do4 (60)
    bl      md_draw_piano
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// piano em main_x..+main_w, y=wh-190, altura 110
md_piano_geom:                      // -> w0=x w1=y w2=largura tecla branca
    GV      w0, md_main_x
    GV      w1, md_wh
    sub     w1, w1, #190
    GV      w2, md_main_w
    mov     w3, #14
    udiv    w2, w2, w3
    ret

md_draw_piano:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      md_piano_geom
    mov     w19, w0                 // x
    mov     w20, w1                 // y
    mov     w21, w2                 // kw
    mov     w22, #0                 // tecla branca 0..13
1:  cmp     w22, #14
    b.ge    2f
    mul     w0, w22, w21
    add     w0, w19, w0
    mov     w1, w20
    sub     w2, w21, #2
    mov     w3, #110
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      md_rect
    add     w22, w22, #1
    b       1b
2:  // pretas: padrao por oitava (apos brancas 0,1,3,4,5)
    mov     w22, #0                 // oitava
3:  cmp     w22, #2
    b.ge    9f
    mov     w0, #0
    str     w0, [sp, #40]           // i
4:  ldr     w0, [sp, #40]
    cmp     w0, #5
    b.ge    5f
    GP      x1, md_black_offsets
    ldrb    w1, [x1, x0]            // indice branca
    mov     w2, #7
    mul     w2, w22, w2
    add     w1, w1, w2
    add     w1, w1, #1
    mul     w1, w1, w21
    add     w0, w19, w1
    lsr     w1, w21, #2
    sub     w0, w0, w1
    mov     w1, w20
    lsr     w2, w21, #1
    mov     w3, #66
    movz    w4, #9775
    movk    w4, #16, lsl #16
    bl      md_rect
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       4b
5:  add     w22, w22, #1
    b       3b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// md_piano_note_at: w0=x w1=y rel janela -> w0=nota ou -1
md_piano_note_at:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    bl      md_piano_geom
    mov     w21, w2                 // kw
    sub     w19, w19, w0
    sub     w20, w20, w1
    cmp     w19, #0
    b.lt    9f
    cmp     w20, #0
    b.lt    9f
    cmp     w20, #110
    b.ge    9f
    // pretas primeiro (y<66)
    cmp     w20, #66
    b.ge    piano_white
    mov     w22, #0                 // oitava
1:  cmp     w22, #2
    b.ge    piano_white
    mov     w0, #0
    str     w0, [sp, #40]
2:  ldr     w0, [sp, #40]
    cmp     w0, #5
    b.ge    3f
    GP      x1, md_black_offsets
    ldrb    w1, [x1, x0]
    mov     w2, #7
    mul     w2, w22, w2
    add     w1, w1, w2
    add     w1, w1, #1
    mul     w1, w1, w21
    lsr     w2, w21, #2
    sub     w1, w1, w2              // x inicio preta
    cmp     w19, w1
    b.lt    4f
    lsr     w2, w21, #1
    add     w2, w1, w2
    cmp     w19, w2
    b.ge    4f
    // nota: base oitava + semitom preto
    GP      x1, md_black_notes
    ldr     w0, [sp, #40]
    ldrb    w0, [x1, x0]
    mov     w1, #12
    mul     w1, w22, w1
    add     w0, w0, w1
    add     w0, w0, #60
    b       10f
4:  ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       2b
3:  add     w22, w22, #1
    b       1b
piano_white:
    udiv    w0, w19, w21
    cmp     w0, #14
    b.ge    9f
    mov     w1, #7
    udiv    w2, w0, w1              // oitava
    msub    w0, w2, w1, w0          // indice na oitava
    GP      x1, md_white_notes
    ldrb    w0, [x1, x0]
    mov     w1, #12
    mul     w1, w2, w1
    add     w0, w0, w1
    add     w0, w0, #60
    b       10f
9:  mov     w0, #-1
10: ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

md_draw_img:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #MD_APP_IMG
    mov     w1, #-1
    mov     w2, #1
    bl      md_draw_frame
    GV      w0, md_main_x
    mov     w1, #52
    GP      x2, md_file_name
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    GV      w0, md_img_ok
    cbz     w0, 1f
    GV      w0, md_main_x
    mov     w1, #76
    GV      w2, md_main_w
    GV      w3, md_wh
    sub     w3, w3, #150
    bl      md_blit_image
    // info formato + dimensoes
    mov     w0, #0
    // (linha info no status ja; desenhar w x h)
    GV      w0, md_main_x
    GV      w1, md_wh
    sub     w1, w1, #86
    GP      x2, md_str_size
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    GV      w0, md_main_x
    add     w0, w0, #82
    GV      w1, md_wh
    sub     w1, w1, #86
    GV      w2, md_img_w
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec                  // w0=largura do numero
    mov     w19, w0
    GV      w0, md_main_x
    add     w0, w0, #88
    add     w0, w0, w19
    GV      w1, md_wh
    sub     w1, w1, #86
    GP      x2, md_an_x             // "x"
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    GV      w0, md_main_x
    add     w0, w0, #104
    add     w0, w0, w19
    GV      w1, md_wh
    sub     w1, w1, #86
    GV      w2, md_img_h
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec
    b       2f
1:  GV      w0, md_main_x
    mov     w1, #100
    GP      x2, md_str_noimg
    movz    w3, #20285
    movk    w3, #217, lsl #16
    bl      md_text
2:  ldp     x19, x30, [sp], #16
    ret

// md_transport_btn: w0=cx w1=cy w2=raio w3=tipo (0 anterior
// 1 play 2 pause 3 proxima) w4=pressionado. Coordenadas rel.
// janela. Circulo gradiente + anel + icone AA + brilho; hover
// pelo cursor (mouse_x/y absolutos).
md_transport_btn:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    // hover?
    GV      w0, md_wx
    add     w0, w0, w19
    adrp    x1, mouse_x
    add     x1, x1, :lo12:mouse_x
    ldr     w1, [x1]
    sub     w0, w1, w0
    cmp     w0, #0
    cneg    w0, w0, lt
    cmp     w0, w21
    b.gt    1f
    GV      w0, md_wy
    add     w0, w0, w20
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    sub     w0, w1, w0
    cmp     w0, #0
    cneg    w0, w0, lt
    cmp     w0, w21
    b.gt    1f
    mov     w24, #1
    b       2f
1:  mov     w24, #0
2:  // sombra suave
    GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    add     w1, w1, #4
    add     w2, w21, #2
    movz    w3, #7206
    movk    w3, #4, lsl #16
    bl      fill_circle
    // corpo: play/pause ambar, anterior/proxima petroleo
    cmp     w22, #1
    b.eq    3f
    cmp     w22, #2
    b.eq    3f
    movz    w3, #19034
    movk    w3, #14, lsl #16
    cbz     w24, 4f
    movz    w3, #28810
    movk    w3, #23, lsl #16
    b       4f
3:  movz    w3, #35642
    movk    w3, #232, lsl #16
    cbz     w24, 4f
    movz    w3, #39498
    movk    w3, #240, lsl #16
4:  cbz     w23, 5f
    movz    w3, #27166
    movk    w3, #185, lsl #16
    cmp     w22, #1
    b.eq    5f
    cmp     w22, #2
    b.eq    5f
    movz    w3, #11834
    movk    w3, #10, lsl #16
5:  GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    mov     w2, w21
    bl      fill_circle
    // anel claro + brilho superior
    GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, w20
    sub     w2, w21, #2
    movz    w3, #65535
    movk    w3, #255, lsl #16
    mov     w4, #46
    // (anel via circulo menor translucido nao; brilho oval)
    sub     w0, w0, w21
    add     w0, w0, #6
    sub     w1, w1, w21
    add     w1, w1, #4
    lsl     w2, w21, #1
    sub     w2, w2, #12
    lsr     w3, w21, #1
    mov     w4, #8
    movz    w5, #65535
    movk    w5, #255, lsl #16
    mov     w6, #52
    bl      blend_rounded_rect
    // icone
    GV      w0, md_wx
    add     w0, w0, w19
    str     w0, [sp, #56]           // cx abs
    GV      w0, md_wy
    add     w0, w0, w20
    str     w0, [sp, #60]           // cy abs
    cmp     w22, #1
    b.eq    mt_play
    cmp     w22, #2
    b.eq    mt_pause
    cmp     w22, #0
    b.eq    mt_prev
    // proxima: triangulo + barra
    ldr     w0, [sp, #56]
    sub     w0, w0, #10
    ldr     w1, [sp, #60]
    mov     w2, #11
    mov     w3, #15
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_right
    ldr     w0, [sp, #56]
    add     w0, w0, #7
    ldr     w1, [sp, #60]
    sub     w1, w1, #11
    mov     w2, #5
    mov     w3, #22
    mov     w4, #2
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_rounded_rect
    b       mt_done
mt_prev:
    ldr     w0, [sp, #56]
    sub     w0, w0, #5
    ldr     w1, [sp, #60]
    mov     w2, #11
    mov     w3, #15
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_left
    ldr     w0, [sp, #56]
    sub     w0, w0, #12
    ldr     w1, [sp, #60]
    sub     w1, w1, #11
    mov     w2, #5
    mov     w3, #22
    mov     w4, #2
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_rounded_rect
    b       mt_done
mt_play:
    ldr     w0, [sp, #56]
    sub     w0, w0, #8
    ldr     w1, [sp, #60]
    mov     w2, #14
    mov     w3, #20
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      fill_tri_right
    b       mt_done
mt_pause:
    ldr     w0, [sp, #56]
    sub     w0, w0, #11
    ldr     w1, [sp, #60]
    sub     w1, w1, #13
    mov     w2, #8
    mov     w3, #26
    mov     w4, #3
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_rounded_rect
    ldr     w0, [sp, #56]
    add     w0, w0, #3
    ldr     w1, [sp, #60]
    sub     w1, w1, #13
    mov     w2, #8
    mov     w3, #26
    mov     w4, #3
    movz    w5, #65535
    movk    w5, #255, lsl #16
    bl      fill_rounded_rect
mt_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// md_press_set: w0=id do botao pressionado (1/2/3)
md_press_set:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, md_press_id
    add     x1, x1, :lo12:md_press_id
    str     w0, [x1]
    bl      md_now_ms
    adrp    x1, md_press_ms
    add     x1, x1, :lo12:md_press_ms
    str     x0, [x1]
    ldp     x19, x30, [sp], #16
    ret

// md_music_step: w0=delta (+1/-1) com volta a lista; se estava
// a tocar, continua a tocar a nova faixa (WAV/FLAC).
md_music_step:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0
    GV      w0, md_list_count
    cbz     w0, 9f
    mov     w20, w0
    bl      sound_pcm_active
    str     w0, [sp, #40]
    GV      w0, md_list_sel
    add     w0, w0, w19
1:  cmp     w0, #0
    b.ge    2f
    add     w0, w0, w20
    b       1b
2:  cmp     w0, w20
    b.lt    3f
    sub     w0, w0, w20
    b       2b
3:  SV      md_list_sel, w0
    mov     w0, #MD_APP_MUSIC
    bl      md_open_current
    ldr     w0, [sp, #40]
    cbz     w0, 9f
    bl      md_music_play
9:  ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

md_draw_music:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #80]
    mov     w0, #MD_APP_MUSIC
    mov     w1, #-1
    mov     w2, #1
    bl      md_draw_frame
    // capa: imagem embutida se houver; senao azulejo + nota
    GV      w19, md_main_x
    GV      w20, md_main_w
    GV      w0, md_cover_ok
    cbz     w0, md_music_tile
    bl      md_draw_cover
    b       md_music_title
md_music_tile:
    GV      w0, md_wx
    add     w0, w0, w19
    GV      w1, md_wy
    add     w1, w1, #52
    mov     w2, #118
    mov     w3, #0                 // raio 0 = squircle 22,4%
    movz    w4, #24206
    movk    w4, #217, lsl #16
    movz    w5, #7726
    movk    w5, #122, lsl #16
    bl      icon_tile
    adrp    x0, icon_sc256
    add     x0, x0, :lo12:icon_sc256
    mov     w1, #384
    str     w1, [x0]
    mov     w0, #9                  // APP_MUSIC (10 = e-mail)
    GV      w1, md_wx
    add     w1, w1, w19
    add     w1, w1, #17
    GV      w2, md_wy
    add     w2, w2, #69
    bl      draw_app_icon_glyph
    adrp    x0, icon_sc256
    add     x0, x0, :lo12:icon_sc256
    mov     w1, #256
    str     w1, [x0]
md_music_title:
    // nome da faixa (titulo das etiquetas ou arquivo) + info
    add     w0, w19, #134
    mov     w1, #52
    GP      x2, md_title_buf
    ldrb    w9, [x2]
    cbnz    w9, 1f
    GP      x2, md_file_name
1:
    movz    w3, #12859
    movk    w3, #23, lsl #16
    GV      w4, md_wx
    add     w0, w0, w4
    GV      w4, md_wy
    add     w1, w1, w4
    bl      draw_text_title
    add     w0, w19, #134
    mov     w1, #82
    GP      x2, md_artist_buf
    ldrb    w9, [x2]
    cbz     w9, 1f
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      md_text
1:  add     w0, w19, #134
    mov     w1, #104
    GP      x2, md_str_rate
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    add     w0, w19, #248
    mov     w1, #104
    GV      w2, md_aud_rate
    mov     x2, x2
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec
    add     w0, w19, #134
    mov     w1, #126
    GP      x2, md_str_ch
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    add     w0, w19, #248
    mov     w1, #126
    GV      w2, md_aud_ch
    mov     x2, x2
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec
    GV      w0, md_aud_fmt
    cmp     w0, #4
    b.gt    md_music_meta
    // duracao
    GV      w0, md_aud_rate
    cbz     w0, 1f
    GV      w1, md_aud_frames
    udiv    w2, w1, w0
    str     w2, [sp, #40]
    add     w0, w19, #134
    mov     w1, #148
    GP      x2, md_str_dur
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    add     w0, w19, #248
    mov     w1, #148
    ldr     x2, [sp, #40]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec
    GV      w0, md_aud_fmt
    cmp     w0, #3
    b.lt    1f
    add     w0, w19, #134
    mov     w1, #170
    GP      x2, md_str_bitrate
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    add     w0, w19, #248
    mov     w1, #170
    GV      w2, md_aud_fmt
    cmp     w2, #4
    b.eq    6f
    GV      w2, md_mp3_bitrate
    b       7f
6:  GV      w2, md_aac_bitrate
7:
    mov     x2, x2
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec
1:  // forma de onda em cartao
    mov     w0, w19
    mov     w1, #186
    mov     w2, w20
    mov     w3, #74
    bl      md_waveform
    // progresso clicavel + tempos
    GV      w21, md_wh
    sub     w21, w21, #168          // y do progresso
    bl      sound_pcm_total
    mov     w22, w0
    bl      sound_pcm_pos
    str     w0, [sp, #44]
    cbz     w22, 2f
    mov     w1, #1000
    mul     w0, w0, w1
    udiv    w3, w0, w22
    b       3f
2:  mov     w3, #0
3:  mov     w0, w19
    mov     w1, w21
    mov     w2, w20
    bl      md_progress
    // tempos atual/total
    GV      w0, md_aud_rate
    cbz     w0, 4f
    ldr     w1, [sp, #44]
    udiv    w0, w1, w0
    bl      md_fmt_time
    mov     w0, w19
    add     w1, w21, #16
    GP      x2, md_time_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    GV      w0, md_aud_rate
    GV      w1, md_aud_frames
    udiv    w0, w1, w0
    bl      md_fmt_time
    GP      x0, md_time_buf
    bl      md_strlen
    lsl     w0, w0, #3
    add     w1, w19, w20
    sub     w0, w1, w0
    add     w1, w21, #16
    GP      x2, md_time_buf
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
4:  b       md_music_transport
md_music_meta:
    cmp     w0, #3
    b.ne    1f
    add     w0, w19, #134
    mov     w1, #140
    GP      x2, md_str_bitrate
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    add     w0, w19, #248
    mov     w1, #140
    GV      w2, md_mp3_bitrate
    mov     x2, x2
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_dec
1:  mov     w0, w19
    mov     w1, #196
    GP      x2, md_str_nodecoder
    movz    w3, #20285
    movk    w3, #217, lsl #16
    bl      md_text
    mov     w0, w19
    mov     w1, #220
    GP      x2, md_str_nodecoder2
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
md_music_transport:
    // anterior / play-pause / proxima, centrados
    GV      w21, md_wh
    sub     w21, w21, #104          // cy
    lsr     w22, w20, #1
    add     w22, w22, w19           // cx
    // pressionado recente?
    bl      md_now_ms
    adrp    x1, md_press_ms
    add     x1, x1, :lo12:md_press_ms
    ldr     x1, [x1]
    sub     x0, x0, x1
    cmp     x0, #220
    b.le    1f
    adrp    x0, md_press_id
    add     x0, x0, :lo12:md_press_id
    str     wzr, [x0]
1:  adrp    x0, md_press_id
    add     x0, x0, :lo12:md_press_id
    ldr     w0, [x0]
    str     w0, [sp, #40]
    sub     w0, w22, #96
    mov     w1, w21
    mov     w2, #27
    mov     w3, #0
    ldr     w4, [sp, #40]
    cmp     w4, #1
    cset    w4, eq
    bl      md_transport_btn
    bl      sound_pcm_active
    cbz     w0, 2f
    bl      sound_pcm_paused
    cbz     w0, 3f
2:  mov     w3, #1                  // play
    b       4f
3:  mov     w3, #2                  // pause
4:  mov     w0, w22
    mov     w1, w21
    mov     w2, #36
    ldr     w4, [sp, #40]
    cmp     w4, #2
    cset    w4, eq
    bl      md_transport_btn
    add     w0, w22, #96
    mov     w1, w21
    mov     w2, #27
    mov     w3, #3
    ldr     w4, [sp, #40]
    cmp     w4, #3
    cset    w4, eq
    bl      md_transport_btn
    // legenda de hover dos circulares (canto inferior dir.)
    adrp    x0, mouse_x
    add     x0, x0, :lo12:mouse_x
    ldr     w0, [x0]
    GV      w1, md_wx
    sub     w0, w0, w1             // mx rel janela
    adrp    x1, mouse_y
    add     x1, x1, :lo12:mouse_y
    ldr     w1, [x1]
    GV      w2, md_wy
    sub     w1, w1, w2             // my rel janela
    sub     w2, w21, #36
    cmp     w1, w2
    b.lt    9f
    add     w2, w21, #36
    cmp     w1, w2
    b.ge    9f
    sub     w2, w22, #123
    cmp     w0, w2
    b.lt    9f
    sub     w2, w22, #69
    cmp     w0, w2
    b.lt    1f
    sub     w2, w22, #36
    cmp     w0, w2
    b.lt    9f
    add     w2, w22, #36
    cmp     w0, w2
    b.lt    2f
    add     w2, w22, #69
    cmp     w0, w2
    b.lt    9f
    add     w2, w22, #123
    cmp     w0, w2
    b.ge    9f
    GP      x0, md_cap_next
    bl      md_hover_caption
    b       9f
1:  GP      x0, md_cap_prev
    bl      md_hover_caption
    b       9f
2:  bl      sound_pcm_active
    cbz     w0, 3f
    bl      sound_pcm_paused
    cbz     w0, 4f
3:  GP      x0, md_cap_play
    bl      md_hover_caption
    b       9f
4:  GP      x0, md_cap_pause
    bl      md_hover_caption
9:  ldr     x30, [sp, #80]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

md_draw_video:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    GV      w0, vid_playing
    cbz     w0, 1f
    mov     w1, #0
    b       2f
1:  mov     w1, #-1
2:  mov     w0, #MD_APP_VIDEO
    mov     w2, #1
    bl      md_draw_frame
    GV      w0, md_main_x
    mov     w1, #52
    GP      x2, md_file_name
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    GV      w0, md_img_ok
    cbz     w0, md_video_panel
    GV      w0, md_main_x
    mov     w1, #76
    GV      w2, md_main_w
    GV      w3, md_wh
    sub     w3, w3, #214
    bl      md_blit_image
    b       md_video_timeline
md_video_panel:
    // sem frame: metadados + estado (nunca imagem fingida)
    GV      w0, md_main_x
    mov     w1, #90
    GP      x2, md_str_codec
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    GV      w0, md_main_x
    add     w0, w0, #64
    mov     w1, #90
    GP      x2, mp4_codec
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    mov     w0, #114
    GP      x1, md_str_dur
    GV      w2, mp4_dur_s
    bl      md_info_line
    mov     w0, #138
    GP      x1, md_str_samples
    GV      w2, vid_nframes
    bl      md_info_line
    mov     w0, #162
    GP      x1, md_str_vidw
    GV      w2, mp4_w
    bl      md_info_line
    mov     w0, #186
    GP      x1, md_str_vidh
    GV      w2, mp4_h
    bl      md_info_line
    GV      w0, mp4_fps_x100
    mov     w1, #100
    udiv    w2, w0, w1
    mov     w0, #210
    GP      x1, md_str_fps
    bl      md_info_line
    GV      w0, vid_kind
    cmp     w0, #VID_KIND_MP4
    b.ne    1f
    mov     w0, #234
    GP      x1, md_str_tracks
    GV      w2, mp4_tracks
    bl      md_info_line
    mov     w0, #258
    GP      x1, md_str_profile
    GV      w2, mp4_profile
    bl      md_info_line
1:  bl      aud_build_line
    GV      w0, md_main_x
    mov     w1, #282
    GP      x2, aud_line_buf
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      md_text
    GV      w0, md_main_x
    mov     w1, #306
    GP      x2, md_status_buf
    movz    w3, #20285
    movk    w3, #217, lsl #16
    bl      md_text
    GV      w0, md_main_x
    mov     w1, #330
    GP      x2, md_str_h264_hint
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    b       md_video_timeline2
md_video_timeline:
    bl      aud_build_line
    GV      w0, md_main_x
    GV      w1, md_wh
    sub     w1, w1, #124
    GP      x2, aud_line_buf
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      md_text
md_video_timeline2:
    GV      w0, vid_nframes
    cbz     w0, md_video_done
    GV      w1, vid_cur
    mov     w2, #1000
    mul     w1, w1, w2
    udiv    w3, w1, w0
    GV      w0, md_main_x
    GV      w1, md_wh
    sub     w1, w1, #100
    GV      w2, md_main_w
    bl      md_progress
    GV      w0, md_wh
    sub     w0, w0, #86
    GP      x1, md_str_frame
    GV      w2, vid_cur
    bl      md_info_line
md_video_done:
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

md_draw_audioed:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #MD_APP_AUDIOED
    mov     w1, #-1
    mov     w2, #1
    bl      md_draw_frame
    GV      w0, md_main_x
    mov     w1, #52
    GP      x2, md_file_name
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    mov     w0, #80
    GP      x1, md_str_rate
    GV      w2, md_aud_rate
    bl      md_info_line
    mov     w0, #100
    GP      x1, md_str_ch
    GV      w2, md_aud_ch
    bl      md_info_line
    GV      w0, md_main_x
    mov     w1, #130
    GV      w2, md_main_w
    mov     w3, #120
    bl      md_waveform
    mov     w0, #266
    GP      x1, md_str_cursor
    GV      w2, aud_cursor
    bl      md_info_line
    GV      w0, md_main_x
    mov     w1, #292
    GP      x2, md_str_audio_hint
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_text
    ldp     x19, x30, [sp], #16
    ret

md_draw_sheet:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w0, #MD_APP_SHEET
    mov     w1, #-1
    mov     w2, #0
    bl      md_draw_frame
    // barra de formula: "B2: =B2*C2"
    mov     w0, #12
    mov     w1, #48
    GV      w2, md_ww
    sub     w2, w2, #24
    mov     w3, #26
    movz    w4, #59866
    movk    w4, #239, lsl #16
    bl      md_rect
    GV      w0, sh_sel_col
    add     w0, w0, #'A'
    GP      x1, md_line_buf
    strb    w0, [x1]
    GV      w0, sh_sel_row
    add     w0, w0, #1
    cmp     w0, #10
    b.lt    1f
    mov     w2, #10
    udiv    w3, w0, w2
    add     w3, w3, #'0'
    strb    w3, [x1, #1]
    msub    w0, w3, w2, w0
    sub     w0, w0, #480
    add     w0, w0, #'0'
    strb    w0, [x1, #2]
    mov     w0, #':'
    strb    w0, [x1, #3]
    strb    wzr, [x1, #4]
    b       2f
1:  add     w0, w0, #'0'
    strb    w0, [x1, #1]
    mov     w0, #':'
    strb    w0, [x1, #2]
    strb    wzr, [x1, #3]
2:  mov     w0, #18
    mov     w1, #53
    GP      x2, md_line_buf
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      md_text
    GV      w0, sh_sel_col
    GV      w1, sh_sel_row
    bl      sh_cell_ptr
    mov     x2, x0
    mov     w0, #62
    mov     w1, #53
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    // grelha
    GV      w19, md_ww
    sub     w19, w19, #64
    mov     w0, #SH_COLS
    udiv    w19, w19, w0            // largura coluna
    mov     w20, #30                // altura linha
    // cabecalhos colunas
    mov     w21, #0
1:  cmp     w21, #SH_COLS
    b.ge    2f
    mul     w0, w21, w19
    add     w0, w0, #44
    mov     w1, #80
    add     w2, w21, #'A'
    GP      x3, md_line_buf
    strb    w2, [x3]
    strb    wzr, [x3, #1]
    mov     x2, x3
    movz    w3, #19034
    movk    w3, #14, lsl #16
    bl      md_text
    add     w21, w21, #1
    b       1b
2:  mov     w21, #0                 // row
sh_draw_row:
    cmp     w21, #SH_ROWS
    b.ge    sh_draw_done
    mul     w0, w21, w20
    add     w22, w0, #100            // y linha
    GV      w0, md_wh
    sub     w0, w0, #80
    cmp     w22, w0
    b.gt    sh_draw_done
    // numero linha
    mov     w0, #16
    add     w1, w22, #6
    add     x2, x21, #1
    movz    w3, #29818
    movk    w3, #95, lsl #16
    bl      md_dec
    mov     w23, #0                 // col
sh_draw_col:
    cmp     w23, #SH_COLS
    b.ge    sh_draw_row_next
    mul     w0, w23, w19
    add     w24, w0, #40            // x celula
    // fundo
    GV      w0, sh_sel_col
    cmp     w23, w0
    b.ne    1f
    GV      w0, sh_sel_row
    cmp     w21, w0
    b.ne    1f
    mov     w0, w24
    mov     w1, w22
    sub     w2, w19, #2
    sub     w3, w20, #2
    movz    w4, #57784
    movk    w4, #255, lsl #16
    bl      md_rect
    b       2f
1:  mov     w0, w24
    mov     w1, w22
    sub     w2, w19, #2
    sub     w3, w20, #2
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      md_rect
2:  // conteudo: formula -> valor; senao texto
    mov     w0, w23
    mov     w1, w21
    bl      sh_cell_ptr
    mov     x0, x0
    str     x0, [sp, #56]
    ldrb    w0, [x0]
    cmp     w0, #'='
    b.ne    3f
    mov     w0, #0
    SV      sh_err, w0
    SV      sh_depth, w0
    mov     w0, w23
    mov     w1, w21
    bl      sh_cell_value
    GP      x1, md_line_buf
    bl      sh_format
    GV      w0, sh_err
    cbz     w0, 4f
    GP      x0, md_line_buf
    GP      x1, md_str_err
    bl      md_strcpy
4:  GP      x2, md_line_buf
    b       5f
3:  ldr     x2, [sp, #56]
5:  add     w0, w24, #4
    add     w1, w22, #6
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
    add     w23, w23, #1
    b       sh_draw_col
sh_draw_row_next:
    add     w21, w21, #1
    b       sh_draw_row
sh_draw_done:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

md_draw_slides:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x30, [sp, #16]
    mov     w0, #MD_APP_SLIDES
    mov     w1, #-1
    mov     w2, #0
    bl      md_draw_frame
    // area do slide
    mov     w0, #40
    mov     w1, #52
    GV      w2, md_ww
    sub     w2, w2, #80
    GV      w3, md_wh
    sub     w3, w3, #140
    movz    w4, #65535
    movk    w4, #255, lsl #16
    bl      md_rect
    mov     w0, #40
    mov     w1, #52
    GV      w2, md_ww
    sub     w2, w2, #80
    mov     w3, #10
    movz    w4, #35642
    movk    w4, #232, lsl #16
    bl      md_rect
    GV      w0, sl_cur
    bl      sl_ptr
    mov     x19, x0
    mov     w0, #64
    mov     w1, #84
    mov     x2, x19
    movz    w3, #19034
    movk    w3, #14, lsl #16
    mov     w4, #2
    bl      md_text_s
    mov     w20, #0                 // linha
1:  cmp     w20, #6
    b.ge    2f
    add     x2, x19, #64
    lsl     w0, w20, #6
    add     x2, x2, x0
    ldrb    w0, [x2]
    cbz     w0, 3f
    mov     w0, #64
    mov     w1, #36
    mul     w1, w20, w1
    add     w1, w1, #150
    str     x2, [sp, #32]
    movz    w3, #12859
    movk    w3, #23, lsl #16
    bl      md_text
3:  add     w20, w20, #1
    b       1b
2:  // imagem do slide (descodifica so ao mudar de slide)
    add     x0, x19, #448
    ldrb    w0, [x0]
    cbz     w0, sl_draw_info
    GV      w0, sl_img_slide
    GV      w1, sl_cur
    cmp     w0, w1
    b.eq    sl_draw_img
    SV      sl_img_slide, w1
    add     x0, x19, #448
    bl      md_load_name
    cbnz    w0, sl_draw_info
    bl      md_decode_image
    cbnz    w0, sl_draw_info
sl_draw_img:
    GV      w0, md_img_ok
    cbz     w0, sl_draw_info
    GV      w0, md_ww
    lsr     w0, w0, #1
    mov     w1, #0
    GV      w1, md_wh
    sub     w1, w1, #260
    GV      w2, md_ww
    lsr     w2, w2, #1
    sub     w2, w2, #60
    mov     w3, #170
    bl      md_blit_image
sl_draw_info:
    mov     w0, #12
    GV      w1, md_wh
    sub     w0, w1, #86
    GP      x1, md_str_slide
    GV      w2, sl_cur
    add     w2, w2, #1
    bl      md_info_line
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- interface publica ----------
media_draw_app:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    bl      md_geom
    mov     w0, w19
    bl      md_ensure
    cmp     w19, #MD_APP_MIDI
    b.eq    1f
    cmp     w19, #MD_APP_IMG
    b.eq    2f
    cmp     w19, #MD_APP_MUSIC
    b.eq    3f
    cmp     w19, #MD_APP_VIDEO
    b.eq    4f
    cmp     w19, #MD_APP_AUDIOED
    b.eq    5f
    cmp     w19, #MD_APP_SHEET
    b.eq    6f
    cmp     w19, #MD_APP_SLIDES
    b.eq    7f
    b       9f
1:  bl      md_draw_midi
    b       9f
2:  bl      md_draw_img
    b       9f
3:  bl      md_draw_music
    b       9f
4:  bl      md_draw_video
    b       9f
5:  bl      md_draw_audioed
    b       9f
6:  bl      md_draw_sheet
    b       9f
7:  bl      md_draw_slides
9:  ldp     x19, x30, [sp], #16
    ret

// md_select_delta: w0=app w1=delta; muda selecao e abre
md_select_delta:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    GV      w0, md_list_count
    cbz     w0, 9f
    GV      w2, md_list_sel
    add     w2, w2, w1
    cmp     w2, #0
    b.ge    1f
    mov     w2, #0
1:  GV      w0, md_list_count
    sub     w0, w0, #1
    cmp     w2, w0
    b.le    2f
    mov     w2, w0
2:  SV      md_list_sel, w2
    mov     w0, w19
    bl      md_open_current
9:  ldp     x19, x30, [sp], #16
    ret

md_vol_delta:                       // w0=delta
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    GV      w0, aud_muted
    cbz     w0, 1f
    mov     w0, #0                  // mexer no volume sai do mudo
    SV      aud_muted, w0
    GV      w0, aud_vol_saved
    cbnz    w0, 2f
    mov     w0, #80
    b       2f
1:  bl      sound_get_volume
2:  add     w0, w0, w19
    bl      sound_set_volume
    GP      x0, md_str_volset
    bl      md_set_status
    ldp     x19, x30, [sp], #16
    ret

// md_button_action: w0=app w1=slot
md_button_action:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    cmp     w19, #MD_APP_MIDI
    b.eq    act_midi
    cmp     w19, #MD_APP_IMG
    b.eq    act_img
    cmp     w19, #MD_APP_MUSIC
    b.eq    act_music
    cmp     w19, #MD_APP_VIDEO
    b.eq    act_video
    cmp     w19, #MD_APP_AUDIOED
    b.eq    act_audioed
    cmp     w19, #MD_APP_SHEET
    b.eq    act_sheet
    cmp     w19, #MD_APP_SLIDES
    b.eq    act_slides
    b       act_ret
act_midi:
    cmp     w20, #0
    b.ne    1f
    bl      midi_start
    b       act_ret
1:  cmp     w20, #1
    b.ne    2f
    bl      midi_stop
    b       act_ret
2:  cmp     w20, #2
    b.ne    3f
    GV      w0, midi_wave
    add     w0, w0, #1
    cmp     w0, #4
    b.lt    4f
    mov     w0, #0
4:  SV      midi_wave, w0
    b       act_ret
3:  cmp     w20, #3
    b.ne    5f
    mov     w0, #-10
    bl      md_vol_delta
    b       act_ret
5:  cmp     w20, #4
    b.ne    6f
    mov     w0, #10
    bl      md_vol_delta
    b       act_ret
6:  mov     w0, #MD_APP_MIDI
    bl      md_scan
    mov     w0, #MD_APP_MIDI
    bl      md_open_current
    b       act_ret
act_img:
    cmp     w20, #0
    b.ne    1f
    mov     w0, w19
    mov     w1, #-1
    bl      md_select_delta
    b       act_ret
1:  cmp     w20, #1
    b.ne    2f
    mov     w0, w19
    mov     w1, #1
    bl      md_select_delta
    b       act_ret
2:  cmp     w20, #2
    b.ne    3f
    GV      w0, md_img_zoom
    add     w0, w0, #1
    cmp     w0, #3
    b.lt    4f
    mov     w0, #0
4:  SV      md_img_zoom, w0
    b       act_ret
3:  cmp     w20, #3
    b.ne    5f
    GV      w0, md_img_grey
    eor     w0, w0, #1
    SV      md_img_grey, w0
    b       act_ret
5:  cmp     w20, #5
    b.ne    6f
    bl      wp_set_current_image
    cbz     w0, 7f
    GP      x0, md_str_wpfail
    bl      md_set_status
    b       act_ret
7:  GP      x0, md_str_wpok
    bl      md_set_status
    b       act_ret
6:  mov     w0, #MD_APP_IMG
    bl      md_scan
    mov     w0, #MD_APP_IMG
    bl      md_open_current
    b       act_ret
act_music:
    cmp     w20, #0
    b.ne    1f
    bl      sound_audio_stop
    b       act_ret
1:  cmp     w20, #1
    b.ne    2f
    mov     w0, #-10
    bl      md_vol_delta
    b       act_ret
2:  cmp     w20, #2
    b.ne    3f
    mov     w0, #10
    bl      md_vol_delta
    b       act_ret
3:  mov     w0, #MD_APP_MUSIC
    bl      md_scan
    mov     w0, #MD_APP_MUSIC
    bl      md_open_current
    b       act_ret
act_video:
    cmp     w20, #0
    b.ne    1f
    GV      w0, vid_kind
    cbz     w0, act_vid_avi_toggle
    // H.264: tocar/pausar (sem descodificador, diz e nao finge)
    bl      md_h264_available
    cbnz    w0, 10f
    GP      x0, md_str_h264_construcao
    bl      md_set_status
    b       act_ret
10: GV      w0, mp4_err
    cbz     w0, 11f
    bl      md_mp4_status_err
    b       act_ret
11: GV      w0, vid_playing
    cbz     w0, 12f
    mov     w0, #0                  // pausar audio+video juntos
    SV      vid_playing, w0
    mov     w0, #1
    bl      md_vid_aud_pause
    bl      md_now_ms
    GV      x1, vid_deadline_ms
    sub     x1, x1, x0
    cmp     x1, #0
    b.ge    13f
    mov     x1, #0
13: SV      vid_pause_remain, x1
    b       act_ret
12: GV      w0, vid_next             // tocar
    GV      w1, vid_nframes
    cmp     w0, w1
    b.lt    14f
    mov     w0, #0                  // no fim: recomecar
    bl      md_video_seek
    cmp     w0, #0
    b.lt    act_ret
14: mov     w0, #1
    SV      vid_playing, w0
    bl      md_now_ms
    GV      x1, vid_pause_remain
    add     x0, x0, x1
    SV      vid_deadline_ms, x0
    mov     x0, #0
    SV      vid_pause_remain, x0
    bl      md_vid_aud_start         // audio = relogio mestre
    cbnz    w0, 141f
    GP      x0, md_str_playing
    bl      md_set_status
    b       act_ret
141: bl      aud_supported          // sem audio: mudo dito
    cbnz    w0, act_ret             // erro de audio ja no estado
    bl      aud_open_status
    b       act_ret
act_vid_avi_toggle:
    GV      w0, vid_playing
    eor     w0, w0, #1
    SV      vid_playing, w0
    bl      md_now_ms
    SV      vid_last_ms, x0
    b       act_ret
1:  cmp     w20, #1
    b.ne    2f
    GV      w0, vid_kind             // Inicio
    cbz     w0, 15f
    mov     w0, #0
    bl      md_video_seek
    b       act_ret
15: GV      w0, vid_cur
    SV      vid_in, w0
    GP      x0, md_str_vidin
    bl      md_set_status
    b       act_ret
2:  cmp     w20, #2
    b.ne    3f
    GV      w0, vid_kind             // Fim
    cbz     w0, 16f
    GV      w0, vid_nframes
    sub     w0, w0, #1
    bl      md_video_seek
    b       act_ret
16: GV      w0, vid_cur
    SV      vid_out, w0
    GP      x0, md_str_vidout
    bl      md_set_status
    b       act_ret
3:  cmp     w20, #3
    b.ne    4f
    GV      w0, vid_kind             // AVI Salvar / H.264 Vol -
    cbnz    w0, 171f
    bl      md_video_save_cut
    b       act_ret
171: mov     w0, #-10
    bl      md_vol_delta
    b       act_ret
4:  cmp     w20, #4
    b.ne    5f
    GV      w0, vid_kind             // AVI Frame / H.264 Vol +
    cbnz    w0, 181f
    bl      md_video_extract
    b       act_ret
181: mov     w0, #10
    bl      md_vol_delta
    b       act_ret
5:  GV      w0, vid_kind             // AVI Juntar / H.264 Frame
    cbnz    w0, 191f
    bl      md_video_join
    b       act_ret
191: bl      md_video_extract_h264
    b       act_ret
act_audioed:
    cmp     w20, #0
    b.ne    1f
    bl      md_audioed_play
    b       act_ret
1:  cmp     w20, #1
    b.ne    2f
    bl      md_audioed_cut_in
    b       act_ret
2:  cmp     w20, #2
    b.ne    3f
    bl      md_audioed_cut_out
    b       act_ret
3:  cmp     w20, #3
    b.ne    4f
    mov     w0, #125
    bl      md_audioed_gain
    b       act_ret
4:  cmp     w20, #4
    b.ne    5f
    bl      md_audioed_fade
    b       act_ret
5:  bl      md_audioed_save
    b       act_ret
act_sheet:
    cmp     w20, #0
    b.ne    1f
    mov     w0, #MD_APP_SHEET
    bl      md_open_current
    b       act_ret
1:  cmp     w20, #1
    b.ne    2f
    bl      sh_save_csv
    mov     w2, w0
    GP      x0, md_name_folha
    GP      x1, md_out_buf
    bl      fs_write_file
    cbz     w0, 3f
    GP      x0, md_str_savefail
    bl      md_set_status
    b       act_ret
3:  GP      x0, md_str_saved
    bl      md_set_status
    b       act_ret
2:  cmp     w20, #2
    b.ne    4f
    GP      x0, md_name_folha
    bl      md_load_embedded
    cbnz    w0, act_ret
    bl      sh_load_csv
    b       act_ret
4:  cmp     w20, #3
    b.ne    5f
    bl      sh_clear
    b       act_ret
5:  // Somar coluna acima: insere =SUM(X1:Xr-1)
    bl      sh_insert_sum
    b       act_ret
act_slides:
    cmp     w20, #0
    b.ne    1f
    GV      w0, sl_cur
    cbz     w0, act_ret
    sub     w0, w0, #1
    SV      sl_cur, w0
    b       act_ret
1:  cmp     w20, #1
    b.ne    2f
    GV      w0, sl_cur
    add     w0, w0, #1
    GV      w1, sl_count
    cmp     w0, w1
    b.ge    act_ret
    SV      sl_cur, w0
    b       act_ret
2:  cmp     w20, #2
    b.ne    3f
    GV      w0, sl_count
    cmp     w0, #SL_MAX
    b.ge    act_ret
    SV      sl_cur, w0
    add     w0, w0, #1
    SV      sl_count, w0
    GV      w0, sl_cur
    bl      sl_ptr
    GP      x1, md_str_newslide
    bl      md_strcpy
    b       act_ret
3:  cmp     w20, #3
    b.ne    4f
    bl      sl_save_prs
    mov     w2, w0
    GP      x0, md_name_slides
    GP      x1, md_out_buf
    bl      fs_write_file
    cbz     w0, 5f
    GP      x0, md_str_savefail
    bl      md_set_status
    b       act_ret
5:  GP      x0, md_str_saved
    bl      md_set_status
    b       act_ret
4:  mov     w0, #MD_APP_SLIDES
    bl      md_open_current
act_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

md_music_play:
    stp     x29, x30, [sp, #-16]!
    GV      w0, md_aud_fmt
    cmp     w0, #4
    b.ge    1f
    GV      x0, md_aud_ptr
    GV      w1, md_aud_frames
    GV      w2, md_aud_rate
    GV      w3, md_aud_bits
    GV      w4, md_aud_ch
    bl      sound_pcm_start
    GP      x0, md_str_playing
    bl      md_set_status
    b       2f
1:  GP      x0, md_str_nodecoder
    bl      md_set_status
2:  ldp     x29, x30, [sp], #16
    ret

md_audioed_play:
    stp     x29, x30, [sp, #-16]!
    GP      x0, md_pcm_buf
    GV      w1, md_aud_frames
    GV      w2, md_aud_rate
    mov     w3, #16
    GV      w4, md_aud_ch
    bl      sound_pcm_start
    ldp     x29, x30, [sp], #16
    ret

md_audioed_cut_in:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    GV      w19, aud_cursor
    cbz     w19, 9f
    GV      w0, md_aud_frames
    cmp     w19, w0
    b.ge    9f
    GV      w20, md_aud_ch
    sub     w0, w0, w19
    SV      md_aud_frames, w0
    mul     w0, w0, w20
    lsl     x0, x0, #1              // bytes a mover
    GP      x1, md_pcm_buf
    mul     w2, w19, w20
    lsl     w2, w2, #1
    add     x1, x1, x2
    GP      x2, md_pcm_buf
    // memcpy(dst,src,len) com sobreposicao p/ tras: seguro
    mov     x3, x0
    mov     x0, x2
    mov     x2, x3
    bl      md_memcpy
    mov     w0, #0
    SV      aud_cursor, w0
    GP      x0, md_str_cut
    bl      md_set_status
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

md_audioed_cut_out:
    GV      w0, aud_cursor
    cbz     w0, 1f
    SV      md_aud_frames, w0
    GP      x0, md_str_cut
    stp     x29, x30, [sp, #-16]!
    bl      md_set_status
    ldp     x29, x30, [sp], #16
1:  ret

md_audioed_gain:                    // w0=percentagem
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    GV      w20, md_aud_frames
    GV      w0, md_aud_ch
    mul     w20, w20, w0
    GP      x0, md_pcm_buf
    mov     w1, #0
1:  cmp     w1, w20
    b.ge    9f
    ldrsh   w2, [x0, w1, uxtw #1]
    mul     w2, w2, w19
    mov     w3, #100
    sdiv    w2, w2, w3
    movz    w3, #32767
    cmp     w2, w3
    b.le    2f
    mov     w2, #32767
2:  movz    w3, #32768
    movk    w3, #65535, lsl #16
    cmp     w2, w3
    b.ge    3f
    mov     w2, w3
3:  strh    w2, [x0, w1, uxtw #1]
    add     w1, w1, #1
    b       1b
9:  GP      x0, md_str_gain
    bl      md_set_status
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

md_audioed_fade:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    GV      w19, md_aud_rate
    lsr     w19, w19, #1            // 0,5 s em frames
    GV      w0, md_aud_frames
    cmp     w19, w0
    b.le    1f
    mov     w19, w0
1:  GV      w20, md_aud_ch
    GP      x21, md_pcm_buf
    mov     w0, #0                  // i frame
2:  cmp     w0, w19
    b.ge    9f
    str     w0, [sp, #32]
    mov     w1, #0                  // canal
3:  cmp     w1, w20
    b.ge    4f
    ldr     w2, [sp, #32]
    mul     w2, w2, w20
    add     w2, w2, w1
    ldrsh   w3, [x21, w2, uxtw #1]
    ldr     w4, [sp, #32]
    mul     w3, w3, w4
    sdiv    w3, w3, w19
    strh    w3, [x21, w2, uxtw #1]
    // fade out simetrico
    GV      w2, md_aud_frames
    sub     w2, w2, #1
    ldr     w4, [sp, #32]
    sub     w2, w2, w4
    mul     w2, w2, w20
    add     w2, w2, w1
    ldrsh   w3, [x21, w2, uxtw #1]
    mul     w3, w3, w4
    sdiv    w3, w3, w19
    strh    w3, [x21, w2, uxtw #1]
    add     w1, w1, #1
    b       3b
4:  ldr     w0, [sp, #32]
    add     w0, w0, #1
    b       2b
9:  GP      x0, md_str_fade
    bl      md_set_status
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

md_audioed_save:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    GP      x19, md_out_buf
    // cabecalho WAV 44 bytes
    GP      x0, wav_header_tmpl
    mov     x1, x0
    mov     x0, x19
    mov     x2, #44
    bl      md_memcpy
    GV      w0, md_aud_frames
    GV      w1, md_aud_ch
    mul     w20, w0, w1
    lsl     w20, w20, #1            // bytes dados
    add     w0, w20, #36
    str     w0, [x19, #4]
    str     w20, [x19, #40]
    GV      w0, md_aud_ch
    strh    w0, [x19, #22]
    GV      w0, md_aud_rate
    str     w0, [x19, #24]
    GV      w1, md_aud_ch
    lsl     w1, w1, #1
    mul     w0, w0, w1
    str     w0, [x19, #28]          // byte rate
    strh    w1, [x19, #32]          // block align
    add     x0, x19, #44
    GP      x1, md_pcm_buf
    mov     x2, x20
    bl      md_memcpy
    GP      x0, md_name_editwav
    mov     x1, x19
    add     w2, w20, #44
    bl      fs_write_file
    cbz     w0, 1f
    GP      x0, md_str_savefail
    bl      md_set_status
    b       2f
1:  GP      x0, md_str_savedwav
    bl      md_set_status
2:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

md_video_save_cut:
    stp     x29, x30, [sp, #-16]!
    mov     w0, #0
    SV      vid_join_n, w0
    GV      w0, vid_in
    GV      w1, vid_out
    cmp     w0, w1
    b.le    1f
    SV      vid_in, w1
    SV      vid_out, w0
1:  bl      md_avi_build
    cmp     w0, #0
    b.lt    2f
    mov     w2, w0
    GP      x0, md_name_corte
    GP      x1, md_out_buf
    bl      fs_write_file
    cbz     w0, 3f
2:  GP      x0, md_str_savefail
    bl      md_set_status
    b       4f
3:  GP      x0, md_str_savedavi
    bl      md_set_status
4:  ldp     x29, x30, [sp], #16
    ret

md_video_extract:
    stp     x19, x30, [sp, #-16]!
    GV      w0, vid_cur
    GP      x19, vid_frames
    lsl     w0, w0, #3
    add     x19, x19, x0
    ldr     w1, [x19]
    ldr     w2, [x19, #4]
    GP      x0, md_file_buf
    add     x1, x0, x1
    GP      x0, md_name_frame
    bl      fs_write_file
    cbz     w0, 1f
    GP      x0, md_str_savefail
    bl      md_set_status
    b       2f
1:  GP      x0, md_str_savedframe
    bl      md_set_status
2:  ldp     x19, x30, [sp], #16
    ret

md_video_join:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #16]
    // proximo ficheiro da lista -> md_file2_buf
    GV      w0, md_list_count
    cmp     w0, #2
    b.lt    9f
    GV      w0, md_list_sel
    add     w0, w0, #1
    GV      w1, md_list_count
    cmp     w0, w1
    b.lt    1f
    mov     w0, #0
1:  GP      x19, md_list_names
    lsl     w0, w0, #8
    add     x19, x19, x0
    mov     x0, x19
    GP      x1, md_file2_buf
    movz    w2, #0
    movk    w2, #128, lsl #16
    bl      fs_read_file
    cmp     w0, #0
    b.gt    2f
    // embutido?
    GP      x20, md_embed_table
3:  ldr     x0, [x20]
    cbz     x0, 9f
    mov     x1, x19
    bl      strcmp
    cbnz    w0, 4f
    ldr     x1, [x20, #8]
    ldr     w2, [x20, #16]
    GP      x0, md_file2_buf
    str     w2, [sp, #24]
    bl      md_memcpy
    ldr     w0, [sp, #24]
    b       2f
4:  add     x20, x20, #32
    b       3b
2:  mov     w19, w0
    GP      x0, md_file2_buf
    mov     w1, w19
    GP      x2, vid_frames2
    bl      md_avi_parse
    cmp     w0, #0
    b.lt    9f
    SV      vid_join_n, w0
    mov     w0, #0
    SV      vid_in, w0
    GV      w0, vid_nframes
    sub     w0, w0, #1
    SV      vid_out, w0
    bl      md_avi_build
    cmp     w0, #0
    b.lt    9f
    mov     w2, w0
    GP      x0, md_name_junto
    GP      x1, md_out_buf
    bl      fs_write_file
    cbz     w0, 8f
9:  GP      x0, md_str_savefail
    bl      md_set_status
    b       10f
8:  GP      x0, md_str_savedjoin
    bl      md_set_status
10: mov     w0, #0
    SV      vid_join_n, w0
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

sh_insert_sum:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    GV      w19, sh_sel_row
    cbz     w19, 9f
    GV      w0, sh_sel_col
    mov     w1, w19
    bl      sh_cell_ptr
    mov     x20, x0
    // "=SUM(A1:A3)"
    GP      x1, md_str_sumopen
    mov     x0, x20
    bl      md_strcpy
    mov     x0, x20
    bl      md_strlen
    add     x20, x20, x0
    GV      w0, sh_sel_col
    add     w0, w0, #'A'
    strb    w0, [x20], #1
    mov     w0, #'1'
    strb    w0, [x20], #1
    mov     w0, #':'
    strb    w0, [x20], #1
    GV      w0, sh_sel_col
    add     w0, w0, #'A'
    strb    w0, [x20], #1
    // row (1-based, sel_row) digitos
    cmp     w19, #10
    b.lt    1f
    mov     w0, #'1'
    strb    w0, [x20], #1
    sub     w19, w19, #10
1:  add     w19, w19, #'0'
    strb    w19, [x20], #1
    mov     w0, #')'
    strb    w0, [x20], #1
    strb    wzr, [x20]
9:  ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

media_click:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // app
    mov     w20, w1                 // x
    mov     w21, w2                 // y
    bl      md_geom
    mov     w0, w19
    bl      md_ensure
    SV      md_btn_app, w19
    mov     w0, w20
    mov     w1, w21
    bl      md_btn_hit
    cmp     w0, #0
    b.lt    1f
    mov     w1, w0
    mov     w0, w19
    bl      md_button_action
    mov     w0, #1
    b       click_ret
1:  cmp     w19, #MD_APP_SHEET
    b.eq    click_sheet
    cmp     w19, #MD_APP_SLIDES
    b.eq    click_slides
    mov     w0, w20
    mov     w1, w21
    bl      md_list_hit
    cmp     w0, #0
    b.lt    2f
    SV      md_list_sel, w0
    mov     w0, w19
    bl      md_open_current
    mov     w0, #1
    b       click_ret
2:  cmp     w19, #MD_APP_MUSIC
    b.eq    click_music
    cmp     w19, #MD_APP_MIDI
    b.eq    click_midi
    cmp     w19, #MD_APP_VIDEO
    b.eq    click_video
    cmp     w19, #MD_APP_AUDIOED
    b.eq    click_audioed
    mov     w0, #0
    b       click_ret
click_music:
    // transporte: cy=wh-104, cx=main_x+main_w/2
    GV      w0, md_wh
    sub     w0, w0, #104
    sub     w0, w21, w0
    cmp     w0, #0
    cneg    w0, w0, lt
    cmp     w0, #38
    b.gt    click_music_prog
    GV      w0, md_main_w
    lsr     w0, w0, #1
    GV      w1, md_main_x
    add     w0, w0, w1              // cx
    sub     w1, w20, w0             // dx
    cmp     w1, #-62
    b.lt    cm_prev
    cmp     w1, #62
    b.gt    cm_next
    cmp     w1, #0
    cneg    w2, w1, lt
    cmp     w2, #38
    b.gt    click_none
    mov     w0, #2
    bl      md_press_set
    bl      sound_pcm_active
    cbz     w0, 1f
    bl      sound_pcm_paused
    eor     w0, w0, #1
    bl      sound_pcm_pause
    b       cm_yes
1:  bl      md_music_play
    b       cm_yes
cm_prev:
    cmp     w1, #-130
    b.lt    click_none
    mov     w0, #1
    bl      md_press_set
    mov     w0, #-1
    bl      md_music_step
    b       cm_yes
cm_next:
    cmp     w1, #130
    b.gt    click_none
    mov     w0, #3
    bl      md_press_set
    mov     w0, #1
    bl      md_music_step
cm_yes:
    mov     w0, #1
    b       click_ret
click_music_prog:
    GV      w0, md_wh
    sub     w0, w0, #176
    cmp     w21, w0
    b.lt    click_none
    GV      w0, md_wh
    sub     w0, w0, #152
    cmp     w21, w0
    b.gt    click_none
    GV      w0, md_main_x
    cmp     w20, w0
    b.lt    click_none
    sub     w20, w20, w0
    GV      w0, md_aud_fmt
    cmp     w0, #3
    b.ge    click_none
    bl      sound_pcm_active
    cbnz    w0, 1f
    bl      md_music_play
1:  GV      w0, md_aud_frames
    mul     w20, w20, w0
    GV      w0, md_main_w
    udiv    w0, w20, w0
    bl      sound_pcm_seek
    mov     w0, #1
    b       click_ret

click_midi:
    mov     w0, w20
    mov     w1, w21
    bl      md_piano_note_at
    cmp     w0, #0
    b.lt    click_none
    str     w0, [sp, #40]
    mov     w1, #100
    GV      w2, midi_wave
    cmp     w2, #3
    b.lt    1f
    mov     w2, #0
1:  ldr     w0, [sp, #40]
    SV      piano_note, w0
    bl      sound_voice_on
    bl      md_now_ms
    add     x0, x0, #700
    SV      piano_off_ms, x0
    mov     w0, #1
    b       click_ret
click_video:
    // timeline y = wh-100..wh-88, x main_x..+main_w
    GV      w0, md_wh
    sub     w0, w0, #104
    cmp     w21, w0
    b.lt    click_none
    GV      w0, md_wh
    sub     w0, w0, #84
    cmp     w21, w0
    b.gt    click_none
    GV      w0, md_main_x
    cmp     w20, w0
    b.lt    click_none
    sub     w20, w20, w0
    GV      w0, vid_nframes
    cbz     w0, click_none
    mul     w20, w20, w0
    GV      w0, md_main_w
    udiv    w20, w20, w0
    GV      w0, vid_nframes
    cmp     w20, w0
    b.lt    1f
    sub     w20, w0, #1
1:  GV      w0, vid_kind
    cbz     w0, 2f
    mov     w0, w20
    bl      md_video_seek
    b       3f
2:  SV      vid_cur, w20
    bl      md_video_show
3:  mov     w0, #1
    b       click_ret
click_audioed:
    cmp     w21, #130
    b.lt    click_none
    cmp     w21, #250
    b.gt    click_none
    GV      w0, md_main_x
    cmp     w20, w0
    b.lt    click_none
    sub     w20, w20, w0
    GV      w0, md_aud_frames
    mul     w20, w20, w0
    GV      w0, md_main_w
    udiv    w20, w20, w0
    SV      aud_cursor, w20
    mov     w0, #1
    b       click_ret
click_sheet:
    cmp     w21, #100
    b.lt    click_none
    sub     w21, w21, #100
    mov     w0, #30
    udiv    w21, w21, w0
    cmp     w21, #SH_ROWS
    b.ge    click_none
    cmp     w20, #40
    b.lt    click_none
    sub     w20, w20, #40
    GV      w0, md_ww
    sub     w0, w0, #64
    mov     w1, #SH_COLS
    udiv    w0, w0, w1
    udiv    w20, w20, w0
    cmp     w20, #SH_COLS
    b.ge    click_none
    SV      sh_sel_col, w20
    SV      sh_sel_row, w21
    mov     w0, #1
    b       click_ret
click_slides:
    cmp     w21, #84
    b.lt    click_none
    cmp     w21, #120
    b.ge    1f
    mov     w0, #0
    SV      sl_field, w0
    mov     w0, #1
    b       click_ret
1:  sub     w21, w21, #150
    cmp     w21, #0
    b.lt    click_none
    mov     w0, #36
    udiv    w21, w21, w0
    cmp     w21, #6
    b.ge    click_none
    add     w21, w21, #1
    SV      sl_field, w21
    mov     w0, #1
    b       click_ret
click_none:
    mov     w0, #0
click_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

media_key:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    bl      md_geom
    mov     w0, w19
    bl      md_ensure
    cmp     w19, #MD_APP_SHEET
    b.eq    key_sheet
    cmp     w19, #MD_APP_SLIDES
    b.eq    key_slides
    GV      w0, md_search_mode
    cbnz    w0, key_search
    cmp     w20, #'/'
    b.ne    1f
    mov     w0, #1
    SV      md_search_mode, w0
    GP      x0, md_str_search_hint
    bl      md_set_status
    b       key_yes
1:  // setas cima/baixo: lista
    cmp     w20, #256
    b.ne    1f
    mov     w0, w19
    mov     w1, #-1
    bl      md_select_delta
    b       key_yes
1:  cmp     w20, #257
    b.ne    2f
    mov     w0, w19
    mov     w1, #1
    bl      md_select_delta
    b       key_yes
2:  cmp     w20, #' '
    b.ne    3f
    cmp     w19, #MD_APP_MIDI
    b.eq    key_space_midi
    cmp     w19, #MD_APP_MUSIC
    b.eq    key_space_music
    cmp     w19, #MD_APP_VIDEO
    b.eq    key_space_video
    cmp     w19, #MD_APP_AUDIOED
    b.eq    key_space_audio
    b       key_no
key_space_midi:
    GV      w0, midi_playing
    cbnz    w0, 1f
    bl      midi_start
    b       key_yes
1:  bl      midi_stop
    b       key_yes
key_space_music:
    bl      sound_pcm_active
    cbz     w0, 1f
    bl      sound_pcm_paused
    eor     w0, w0, #1
    bl      sound_pcm_pause
    b       key_yes
1:  bl      md_music_play
    b       key_yes
key_space_video:
    mov     w0, w19
    mov     w1, #0
    bl      md_button_action
    b       key_yes
key_space_audio:
    bl      md_audioed_play
    b       key_yes
3:  cmp     w20, #'+'
    b.ne    4f
    cmp     w19, #MD_APP_AUDIOED
    b.eq    5f
    mov     w0, #10
    bl      md_vol_delta
    b       key_yes
5:  mov     w0, #125
    bl      md_audioed_gain
    b       key_yes
4:  cmp     w20, #'-'
    b.ne    6f
    cmp     w19, #MD_APP_AUDIOED
    b.eq    7f
    mov     w0, #-10
    bl      md_vol_delta
    b       key_yes
7:  mov     w0, #80
    bl      md_audioed_gain
    b       key_yes
6:  cmp     w19, #MD_APP_MUSIC
    b.ne    7f
    cmp     w20, #','
    b.eq    key_music_prev
    cmp     w20, #'.'
    b.eq    key_music_next
    b       key_no
key_music_prev:
    mov     w0, #-1
    bl      md_music_step
    b       key_yes
key_music_next:
    mov     w0, #1
    bl      md_music_step
    b       key_yes
7:  cmp     w20, #'m'
    b.ne    71f
    cmp     w19, #MD_APP_VIDEO
    b.eq    key_mute
    cmp     w19, #MD_APP_MUSIC
    b.ne    key_no
key_mute:
    bl      md_vid_aud_mute_toggle
    b       key_yes
71: cmp     w19, #MD_APP_VIDEO
    b.ne    key_no
    cmp     w20, #','
    b.eq    key_vid_prev
    cmp     w20, #'.'
    b.eq    key_vid_next
    cmp     w20, #'i'
    b.eq    key_vid_in
    cmp     w20, #'o'
    b.eq    key_vid_out
    cmp     w20, #'f'
    b.eq    key_vid_frame
    b       key_no
key_vid_prev:
    GV      w0, vid_cur
    cbz     w0, key_yes
    sub     w0, w0, #1
    GV      w1, vid_kind
    cbz     w1, 1f
    bl      md_video_seek
    b       key_yes
1:  SV      vid_cur, w0
    bl      md_video_show
    b       key_yes
key_vid_next:
    GV      w0, vid_cur
    add     w0, w0, #1
    GV      w1, vid_nframes
    cmp     w0, w1
    b.ge    key_yes
    GV      w1, vid_kind
    cbz     w1, 1f
    bl      md_video_seek
    b       key_yes
1:  SV      vid_cur, w0
    bl      md_video_show
    b       key_yes
key_vid_in:
    GV      w0, vid_kind
    cbnz    w0, key_yes
    GV      w0, vid_cur
    SV      vid_in, w0
    b       key_yes
key_vid_out:
    GV      w0, vid_kind
    cbnz    w0, key_yes
    GV      w0, vid_cur
    SV      vid_out, w0
    b       key_yes
key_vid_frame:
    GV      w0, vid_kind
    cbz     w0, 1f
    bl      md_video_extract_h264
    b       key_yes
1:  bl      md_video_extract
    b       key_yes
key_search:
    cmp     w20, #27                // Esc: sai e limpa
    b.ne    1f
    mov     w0, #0
    SV      md_search_mode, w0
    GP      x0, md_search_buf
    strb    wzr, [x0]
    b       key_search_rescan
1:  cmp     w20, #'\n'
    b.eq    key_search_done
    cmp     w20, #'\r'
    b.eq    key_search_done
    cmp     w20, #8
    b.eq    key_search_bs
    cmp     w20, #127
    b.eq    key_search_bs
    cmp     w20, #32
    b.lt    key_no
    cmp     w20, #126
    b.gt    key_no
    GP      x0, md_search_buf
    bl      md_strlen
    cmp     w0, #20
    b.ge    key_yes
    GP      x1, md_search_buf
    strb    w20, [x1, w0, uxtw]
    add     w0, w0, #1
    strb    wzr, [x1, w0, uxtw]
    b       key_search_rescan
key_search_bs:
    GP      x0, md_search_buf
    bl      md_strlen
    cbz     w0, key_yes
    sub     w0, w0, #1
    GP      x1, md_search_buf
    strb    wzr, [x1, w0, uxtw]
    b       key_search_rescan
key_search_done:
    mov     w0, #0
    SV      md_search_mode, w0
    b       key_yes
key_search_rescan:
    mov     w0, w19
    bl      md_scan
    GV      w0, md_list_count
    cbz     w0, key_yes
    mov     w0, w19
    bl      md_open_current
    b       key_yes
key_sheet:
    cmp     w20, #256
    b.ne    1f
    GV      w0, sh_sel_row
    cbz     w0, key_yes
    sub     w0, w0, #1
    SV      sh_sel_row, w0
    b       key_yes
1:  cmp     w20, #257
    b.ne    2f
    GV      w0, sh_sel_row
    add     w0, w0, #1
    cmp     w0, #SH_ROWS
    b.ge    key_yes
    SV      sh_sel_row, w0
    b       key_yes
2:  cmp     w20, #258
    b.ne    3f
    GV      w0, sh_sel_col
    cbz     w0, key_yes
    sub     w0, w0, #1
    SV      sh_sel_col, w0
    b       key_yes
3:  cmp     w20, #259
    b.ne    4f
    GV      w0, sh_sel_col
    add     w0, w0, #1
    cmp     w0, #SH_COLS
    b.ge    key_yes
    SV      sh_sel_col, w0
    b       key_yes
4:  cmp     w20, #'\n'
    b.eq    key_sheet_enter
    cmp     w20, #'\r'
    b.eq    key_sheet_enter
    cmp     w20, #8
    b.eq    key_sheet_bs
    cmp     w20, #127
    b.eq    key_sheet_bs
    cmp     w20, #32
    b.lt    key_no
    cmp     w20, #126
    b.gt    key_no
    GV      w0, sh_sel_col
    GV      w1, sh_sel_row
    bl      sh_cell_ptr
    mov     x1, x0
    mov     x0, x1
    str     x1, [sp, #24]
    bl      md_strlen
    cmp     w0, #(SH_CELL-1)
    b.ge    key_yes
    ldr     x1, [sp, #24]
    strb    w20, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
    b       key_yes
key_sheet_enter:
    GV      w0, sh_sel_row
    add     w0, w0, #1
    cmp     w0, #SH_ROWS
    b.ge    key_yes
    SV      sh_sel_row, w0
    b       key_yes
key_sheet_bs:
    GV      w0, sh_sel_col
    GV      w1, sh_sel_row
    bl      sh_cell_ptr
    mov     x1, x0
    str     x1, [sp, #24]
    bl      md_strlen
    cbz     w0, key_yes
    sub     w0, w0, #1
    ldr     x1, [sp, #24]
    strb    wzr, [x1, x0]
    b       key_yes
key_slides:
    cmp     w20, #258
    b.ne    1f
    mov     w0, w19
    mov     w1, #0
    bl      md_button_action
    b       key_yes
1:  cmp     w20, #259
    b.ne    2f
    mov     w0, w19
    mov     w1, #1
    bl      md_button_action
    b       key_yes
2:  // campo actual
    GV      w0, sl_cur
    bl      sl_ptr
    GV      w1, sl_field
    cbz     w1, 3f
    add     x0, x0, #64
    sub     w1, w1, #1
    lsl     w1, w1, #6
    add     x0, x0, x1
3:  str     x0, [sp, #24]
    cmp     w20, #'\n'
    b.eq    key_slides_enter
    cmp     w20, #'\r'
    b.eq    key_slides_enter
    cmp     w20, #8
    b.eq    key_slides_bs
    cmp     w20, #127
    b.eq    key_slides_bs
    cmp     w20, #32
    b.lt    key_no
    cmp     w20, #126
    b.gt    key_no
    ldr     x0, [sp, #24]
    str     x0, [sp, #24]
    bl      md_strlen
    cmp     w0, #62
    b.ge    key_yes
    ldr     x1, [sp, #24]
    strb    w20, [x1, x0]
    add     w0, w0, #1
    strb    wzr, [x1, x0]
    b       key_yes
key_slides_enter:
    GV      w0, sl_field
    add     w0, w0, #1
    cmp     w0, #7
    b.ge    key_yes
    SV      sl_field, w0
    b       key_yes
key_slides_bs:
    ldr     x0, [sp, #24]
    bl      md_strlen
    cbz     w0, key_yes
    sub     w0, w0, #1
    ldr     x1, [sp, #24]
    strb    wzr, [x1, x0]
    b       key_yes
key_yes:
    mov     w0, #1
    b       key_ret
key_no:
    mov     w0, #0
key_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

media_tick:
    stp     x19, x30, [sp, #-32]!
    str     x20, [sp, #16]
    mov     w19, #0                 // quer redesenho
    bl      sound_audio_tick
    cbnz    w0, 1f
    b       2f
1:  mov     w19, #1
2:  bl      midi_tick
    GV      w0, midi_playing
    cbz     w0, 3f
    mov     w19, #1
3:  // piano: desligar nota
    GV      w0, piano_note
    cmp     w0, #0
    b.lt    4f
    bl      md_now_ms
    GV      x1, piano_off_ms
    cmp     x0, x1
    b.lt    4f
    GV      w0, piano_note
    bl      sound_voice_off
    mov     w0, #-1
    SV      piano_note, w0
4:  // video: avancar frames pelo relogio
    GV      w0, vid_playing
    cbz     w0, md_tick_ret
    GV      w0, vid_kind
    cbz     w0, 6f
    bl      md_now_ms
    bl      md_video_tick_h264
    cbz     w0, md_tick_ret
    mov     w19, #1
    b       md_tick_ret
6:  bl      md_now_ms
    GV      x1, vid_last_ms
    sub     x2, x0, x1
    GV      w3, vid_frame_ms
    cmp     x2, x3
    b.lt    md_tick_ret
    SV      vid_last_ms, x0
    GV      w0, vid_cur
    add     w0, w0, #1
    GV      w1, vid_nframes
    cmp     w0, w1
    b.lt    5f
    mov     w0, #0
    SV      vid_playing, w0
    GV      w0, vid_nframes
    sub     w0, w0, #1
5:  SV      vid_cur, w0
    bl      md_video_show
    mov     w19, #1
md_tick_ret:
    mov     w0, w19
    ldr     x20, [sp, #16]
    ldp     x19, x30, [sp], #32
    ret

// ------------------------------------------------------------
// Dados
// ------------------------------------------------------------
.section .rodata,"a",@progbits
.align 3
md_str_files:    .asciz "Arquivos"
md_str_search:   .asciz "Busca: "
md_str_search_hint: .asciz "Busca: escreve; Enter confirma, Esc limpa."
md_str_sistema:  .asciz "Sistema"
md_str_lixeira:  .asciz "Lixeira"
md_str_dotlixo:  .asciz ".lixo"
md_str_nofiles:  .asciz "(sem arquivos)"
md_str_nofiles2: .asciz "no PiOSFS"
md_str_embed:    .asciz "(exemplos embutidos)"
md_str_midi_ok:  .asciz "MIDI pronto: Tocar ou piano."
md_str_img_ok:   .asciz "Imagem descodificada."
md_str_music_ok: .asciz "Musica pronta."
md_str_heaac:    .asciz "HE-AAC/SBR nao suportado (so AAC-LC)."
md_str_video_ok: .asciz "Video MJPEG pronto."
md_str_mp4_ok:   .asciz "MP4 H.264 pronto."
md_str_audio_ok: .asciz "Audio pronto p/ editar."
md_str_sheet_ok: .asciz "Escreve na celula; = formula."
md_str_slides_ok:.asciz "Setas navegam; clica e escreve."
md_str_badfmt:   .asciz "Formato nao suportado ou arquivo invalido."
md_str_noimg:    .asciz "Sem imagem descodificada."
md_str_nodecoder:.asciz "Formato de audio nao suportado."
md_str_nodecoder2:.asciz "WAV, FLAC, MP3 e AAC-LC tocam."
md_str_jpegprog: .asciz "JPEG progressivo nao suportado."
md_str_h264:     .asciz "H.264: contentor lido."
md_str_h264b:    .asciz "MJPEG em AVI toca e edita."
md_str_h264_construcao: .asciz "H.264 em constru\303\247\303\243o: sem descodificador ligado."
md_str_h264_ok:  .asciz "Video H.264 pronto: Tocar."
md_str_h264_err: .asciz "Erro do descodificador H.264."
md_str_h264_profile:.asciz "H.264: perfil fora do subconjunto CAVLC I/P (66/77/100)."
md_str_h264_cabac:.asciz "H.264 CABAC nao suportado (so CAVLC)."
md_str_h264_slice:.asciz "H.264: fatia B/SP/SI (ou P sem inter) nao suportada."
md_str_h264_interlace:.asciz "H.264 entrelacado nao suportado."
md_str_h264_au:  .asciz "Amostra H.264 maior que o buffer (4 MB)."
md_str_h264_read:.asciz "Falhou a leitura da amostra no PiOSFS."
md_str_h264_hint:.asciz "Tocar; ,/. passo; +/- volume, m mudo."
md_str_mp4_noavc:.asciz "MP4 sem faixa de video avc1/H.264."
md_str_mp4_ctts: .asciz "MP4 com fatias B (ctts): ainda nao suportado."
md_str_mp4_cap:  .asciz "Video grande demais p/ os tetos (amostras/AU)."
md_str_mp4_avcc: .asciz "avcC invalido ou sem SPS/PPS."
md_str_mp4_offset:.asciz "Amostras fora do arquivo (MP4 truncado?)."
md_str_mp4_moov: .asciz "moov maior que 8 MB: nao suportado."
md_str_mp4_codec:.asciz "Codec de video do MP4 nao e H.264/avc1."
md_str_mp4_len:  .asciz "lengthSize 3 no avcC: invalido."
md_str_mp4_tables:.asciz "Tabelas de amostras do MP4 invalidas."
md_str_edit_avi: .asciz "Edicao (corte/juntar) so em AVI MJPEG."
md_str_h264_mute:.asciz "Video H.264 pronto (sem audio: mudo): Tocar."
md_str_h264_aac: .asciz "Video H.264 + audio AAC pronto: Tocar."
md_str_h264_mp3: .asciz "Video H.264 + audio MP3 pronto: Tocar."
md_str_h264_audunsup:.asciz "Video H.264 pronto; audio nao suportado (mudo)."
md_str_aud_fail: .asciz "Falhou o audio: video continua mudo."
md_str_aud_buffering:.asciz "A descodificar audio..."
md_str_aud_ended:.asciz "Audio terminou: video continua mudo."
md_str_aud_ended_trunc:.asciz "Audio ate ao teto PCM: video continua mudo."
md_str_muted:    .asciz "Mudo (m para ligar o som)."
md_str_unmuted:  .asciz "Som ligado."
md_str_aud_avi:  .asciz "Audio: AVI MJPEG sem audio sincronizado (mudo)"
md_str_aud_none: .asciz "Audio: sem faixa de audio (video mudo)"
md_str_aud_unsup1:.asciz "Audio: "
md_str_aud_unsup2:.asciz "nao suportado (video mudo)"
md_str_aud_label:.asciz "Audio: "
md_str_aac:      .asciz "AAC"
md_str_mp3:      .asciz "MP3"
md_str_space:    .asciz " "
md_str_hz_ch:    .asciz " Hz "
md_str_ch_vol:   .asciz " canais  Vol "
md_str_muted_tag:.asciz " MUDO"
md_str_aud_trunc:.asciz " (ate ao teto PCM)"
md_str_video_end:.asciz "Fim do video."
md_str_samples:  .asciz "Amostras:"
md_str_fps:      .asciz "FPS:"
md_str_profile:  .asciz "Perfil H.264:"
md_str_ppm_hdr:  .asciz "P6\n"
md_str_ppm_max:  .asciz "\n255\n"
md_name_frame_ppm:.asciz "frame.ppm"
md_str_savedppm: .asciz "Frame guardado: frame.ppm"
md_str_playing:  .asciz "A tocar..."
md_str_volset:   .asciz "Volume ajustado."
md_str_saved:    .asciz "Guardado no PiOSFS."
md_str_savefail: .asciz "Falhou ao salvar (PiOSFS/SD?)."
md_str_savedavi: .asciz "Corte guardado: corte.avi"
md_str_savedjoin:.asciz "Junto guardado: junto.avi"
md_str_savedframe:.asciz "Frame guardado: frame.jpg"
md_str_savedwav: .asciz "Guardado: edit.wav"
md_str_cut:      .asciz "Corte aplicado."
md_str_gain:     .asciz "Volume da forma de onda ajustado."
md_str_fade:     .asciz "Fade in/out aplicado."
md_str_vidin:    .asciz "Inicio do corte marcado."
md_str_vidout:   .asciz "Fim do corte marcado."
md_str_tracks:   .asciz "Pistas:"
md_str_div:      .asciz "Divisao:"
md_str_wave:     .asciz "Onda(0-2,3=auto):"
md_str_vol:      .asciz "Volume:"
md_str_rate:     .asciz "Taxa Hz:"
md_str_ch:       .asciz "Canais:"
md_str_dur:      .asciz "Duracao s:"
md_str_bitrate:  .asciz "Bitrate kbps:"
md_str_codec:    .asciz "Codec:"
md_str_vidw:     .asciz "Largura:"
md_str_vidh:     .asciz "Altura:"
md_str_frame:    .asciz "Frame:"
md_str_cursor:   .asciz "Cursor (frame):"
md_str_size:     .asciz "Tamanho:"
md_str_slide:    .asciz "Slide:"
md_str_err:      .asciz "#ERRO"
md_str_sep:      .asciz "---\n"
md_str_imgprefix:.asciz "img:"
md_str_sumopen:  .asciz "=SUM("
md_str_newslide: .asciz "Novo slide"
md_str_audio_hint:.asciz "Clica na onda p/ cursor; +/- volume"
md_name_folha:   .asciz "folha.csv"
md_name_slides:  .asciz "slides.prs"
md_name_corte:   .asciz "corte.avi"
md_name_junto:   .asciz "junto.avi"
md_name_frame:   .asciz "frame.jpg"
md_name_editwav: .asciz "edit.wav"
md_ext_aac:      .asciz ".aac"
md_ext_m4a:      .asciz ".m4a"
md_ext_mp4:      .asciz ".mp4"
md_ext_mov:      .asciz ".mov"
md_ext_h264:     .asciz ".h264"
md_ext_264:      .asciz ".264"
md_cc_riff: .ascii "RIFF"
md_cc_wave: .ascii "WAVE"
md_cc_fmt:  .ascii "fmt "
md_cc_data: .ascii "data"
md_cc_flac: .ascii "fLaC"
md_cc_mthd: .ascii "MThd"
md_cc_mtrk: .ascii "MTrk"
md_cc_avi:  .ascii "AVI "
md_cc_list: .ascii "LIST"
md_cc_avih: .ascii "avih"
md_cc_movi: .ascii "movi"
md_cc_00dc: .ascii "00dc"
md_cc_ihdr: .ascii "IHDR"
md_cc_plte: .ascii "PLTE"
md_cc_idat: .ascii "IDAT"
md_cc_iend: .ascii "IEND"
md_cc_moov: .ascii "moov"
md_cc_trak: .ascii "trak"
md_cc_mdia: .ascii "mdia"
md_cc_minf: .ascii "minf"
md_cc_stbl: .ascii "stbl"
md_cc_mvhd: .ascii "mvhd"
md_cc_tkhd: .ascii "tkhd"
md_cc_stsd: .ascii "stsd"
md_tag_rect: .asciz "rect"
md_tag_circle: .asciz "circle"
md_tag_ellipse: .asciz "ellipse"
md_tag_line: .asciz "line"
md_tag_text: .asciz "text"
md_an_x: .asciz "x"
md_an_y: .asciz "y"
md_an_x1: .asciz "x1"
md_an_y1: .asciz "y1"
md_an_x2: .asciz "x2"
md_an_y2: .asciz "y2"
md_an_cx: .asciz "cx"
md_an_cy: .asciz "cy"
md_an_r: .asciz "r"
md_an_rx: .asciz "rx"
md_an_ry: .asciz "ry"
md_an_width: .asciz "width"
md_an_height: .asciz "height"
md_an_fill: .asciz "fill"
md_an_stroke: .asciz "stroke"
md_an_strokew: .asciz "stroke-width"
md_an_fontsize: .asciz "font-size"
md_an_viewbox: .asciz "viewBox"
md_black_offsets: .byte 0,1,3,4,5
md_black_notes:   .byte 1,3,6,8,10
md_white_notes:   .byte 0,2,4,5,7,9,11
gif_passes: .byte 0,4,2,1,8,8,4,2
inf_clen_order: .byte 16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15
inf_len_base: .hword 3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258
inf_len_extra: .byte 0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0
inf_dist_base: .hword 1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577
inf_dist_extra: .byte 0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13
mp3_br_v1: .hword 0,32,40,48,56,64,80,96,112,128,160,192,224,256,320,0
mp3_br_v2: .hword 0,8,16,24,32,40,48,56,64,80,96,112,128,144,160,0
.align 2
mp3_rate_v1: .word 44100,48000,32000
mp3_rate_v2: .word 22050,24000,16000
mp3_rate_25: .word 11025,12000,8000
aac_rates: .word 96000,88200,64000,48000,44100,32000,24000,22050,16000,12000,11025,8000,7350
jpg_zigzag: .byte 0,1,8,16,9,2,3,10,17,24,32,25,18,11,4,5,12,19,26,33,40,48,41,34,27,20,13,6,7,14,21,28,35,42,49,56,57,50,43,36,29,22,15,23,30,37,44,51,58,59,52,45,38,31,39,46,53,60,61,54,47,55,62,63
.align 1
jpg_idct_table:
    .hword 1448, 2009, 1892, 1703, 1448, 1138, 784, 400
    .hword 1448, 1703, 784, -400, -1448, -2009, -1892, -1138
    .hword 1448, 1138, -784, -2009, -1448, 400, 1892, 1703
    .hword 1448, 400, -1892, -1138, 1448, 1703, -784, -2009
    .hword 1448, -400, -1892, 1138, 1448, -1703, -784, 2009
    .hword 1448, -1138, -784, 2009, -1448, -400, 1892, -1703
    .hword 1448, -1703, 784, 400, -1448, 2009, -1892, 1138
    .hword 1448, -2009, 1892, -1703, 1448, -1138, 784, -400

.align 3
md_btn_midi:
    .quad md_btn_midi_l0
    .quad md_btn_midi_l1
    .quad md_btn_midi_l2
    .quad md_btn_midi_l3
    .quad md_btn_midi_l4
    .quad md_btn_midi_l5
md_btn_midi_l0: .asciz "Tocar"
md_btn_midi_l1: .asciz "Parar"
md_btn_midi_l2: .asciz "Onda"
md_btn_midi_l3: .asciz "Vol -"
md_btn_midi_l4: .asciz "Vol +"
md_btn_midi_l5: .asciz "Atualizar"
.align 3
md_btn_img:
    .quad md_btn_img_l0
    .quad md_btn_img_l1
    .quad md_btn_img_l2
    .quad md_btn_img_l3
    .quad md_btn_img_l4
    .quad md_btn_img_l5
md_btn_img_l0: .asciz "Anterior"
md_btn_img_l1: .asciz "Proxima"
md_btn_img_l2: .asciz "Zoom"
md_btn_img_l3: .asciz "Cinza"
md_btn_img_l4: .asciz "Atualizar"
md_btn_img_l5: .asciz "Fundo"
md_str_wpok: .asciz "Plano de fundo definido."
md_str_wpfail: .asciz "Nao foi possivel definir o fundo."
.align 3
md_btn_music:
    .quad md_btn_music_l0
    .quad md_btn_music_l1
    .quad md_btn_music_l2
    .quad md_btn_music_l3
    .quad 0
    .quad 0
md_btn_music_l0: .asciz "Parar"
md_btn_music_l1: .asciz "Vol -"
md_btn_music_l2: .asciz "Vol +"
md_btn_music_l3: .asciz "Atualizar"
.align 3
md_btn_video:
    .quad md_btn_video_l0
    .quad md_btn_video_l1
    .quad md_btn_video_l2
    .quad md_btn_video_l3
    .quad md_btn_video_l4
    .quad md_btn_video_l5
md_btn_video_l0: .asciz "Tocar"
md_btn_video_l1: .asciz "Inicio"
md_btn_video_l2: .asciz "Fim"
md_btn_video_l3: .asciz "Salvar"
md_btn_video_l4: .asciz "Frame"
md_btn_video_l5: .asciz "Juntar"
.align 3
md_btn_video_h264:
    .quad md_btn_video_l0
    .quad md_btn_video_l1
    .quad md_btn_video_l2
    .quad md_btn_vh_l3
    .quad md_btn_vh_l4
    .quad md_btn_video_l4
md_btn_vh_l3: .asciz "Vol -"
md_btn_vh_l4: .asciz "Vol +"
.align 3
md_btn_audioed:
    .quad md_btn_audioed_l0
    .quad md_btn_audioed_l1
    .quad md_btn_audioed_l2
    .quad md_btn_audioed_l3
    .quad md_btn_audioed_l4
    .quad md_btn_audioed_l5
md_btn_audioed_l0: .asciz "Tocar"
md_btn_audioed_l1: .asciz "Corte ini"
md_btn_audioed_l2: .asciz "Corte fim"
md_btn_audioed_l3: .asciz "Vol +"
md_btn_audioed_l4: .asciz "Fade"
md_btn_audioed_l5: .asciz "Salvar"
.align 3
md_btn_sheet:
    .quad md_btn_sheet_l0
    .quad md_btn_sheet_l1
    .quad md_btn_sheet_l2
    .quad md_btn_sheet_l3
    .quad md_btn_sheet_l4
    .quad 0
md_btn_sheet_l0: .asciz "Abrir"
md_btn_sheet_l1: .asciz "Salvar"
md_btn_sheet_l2: .asciz "Exemplo"
md_btn_sheet_l3: .asciz "Limpar"
md_btn_sheet_l4: .asciz "Somar"
.align 3
md_btn_slides:
    .quad md_btn_slides_l0
    .quad md_btn_slides_l1
    .quad md_btn_slides_l2
    .quad md_btn_slides_l3
    .quad md_btn_slides_l4
    .quad 0
md_btn_slides_l0: .asciz "Anterior"
md_btn_slides_l1: .asciz "Proximo"
md_btn_slides_l2: .asciz "Nova"
md_btn_slides_l3: .asciz "Salvar"
md_btn_slides_l4: .asciz "Abrir"
.align 3
md_ext_table:
    .word 8, 0
    .quad md_ext_s0
    .word 8, 0
    .quad md_ext_s1
    .word 9, 0
    .quad md_ext_s2
    .word 9, 0
    .quad md_ext_s3
    .word 9, 0
    .quad md_ext_s4
    .word 9, 0
    .quad md_ext_s5
    .word 9, 0
    .quad md_ext_s6
    .word 9, 0
    .quad md_ext_s7
    .word 9, 0
    .quad md_ext_s8
    .word 9, 0
    .quad md_ext_s9
    .word 9, 0
    .quad md_ext_s10
    .word 10, 0
    .quad md_ext_s11
    .word 10, 0
    .quad md_ext_s12
    .word 10, 0
    .quad md_ext_s13
    .word 10, 0
    .quad md_ext_s14
    .word 10, 0
    .quad md_ext_s20
    .word 13, 0
    .quad md_ext_s15
    .word 13, 0
    .quad md_ext_s16
    .word 13, 0
    .quad md_ext_s21
    .word 13, 0
    .quad md_ext_s22
    .word 13, 0
    .quad md_ext_s23
    .word 14, 0
    .quad md_ext_s17
    .word 15, 0
    .quad md_ext_s18
    .word 16, 0
    .quad md_ext_s19
    .word 0, 0
    .quad 0
md_ext_s0: .asciz ".mid"
md_ext_s1: .asciz ".midi"
md_ext_s2: .asciz ".bmp"
md_ext_s3: .asciz ".ppm"
md_ext_s4: .asciz ".pgm"
md_ext_s5: .asciz ".png"
md_ext_s6: .asciz ".gif"
md_ext_s7: .asciz ".jpg"
md_ext_s8: .asciz ".jpeg"
md_ext_s9: .asciz ".svg"
md_ext_s10: .asciz ".psd"
md_ext_s11: .asciz ".wav"
md_ext_s12: .asciz ".flac"
md_ext_s13: .asciz ".mp3"
md_ext_s14: .asciz ".aac"
md_ext_s15: .asciz ".avi"
md_ext_s16: .asciz ".mp4"
md_ext_s17: .asciz ".wav"
md_ext_s18: .asciz ".csv"
md_ext_s19: .asciz ".prs"
md_ext_s20: .asciz ".m4a"
md_ext_s21: .asciz ".mov"
md_ext_s22: .asciz ".h264"
md_ext_s23: .asciz ".264"
.align 3
svg_color_names:
    .quad svg_cn0
    .word -1, 0
    .quad svg_cn1
    .word 16777215, 0
    .quad svg_cn2
    .word 0, 0
    .quad svg_cn3
    .word 16711680, 0
    .quad svg_cn4
    .word 32768, 0
    .quad svg_cn5
    .word 255, 0
    .quad svg_cn6
    .word 16753920, 0
    .quad svg_cn7
    .word 32896, 0
    .quad svg_cn8
    .word 8421504, 0
    .quad svg_cn9
    .word 8421504, 0
    .quad svg_cn10
    .word 16776960, 0
    .quad svg_cn11
    .word 8388736, 0
    .quad svg_cn12
    .word 16761035, 0
    .quad svg_cn13
    .word 10824234, 0
    .quad svg_cn14
    .word 65535, 0
    .quad svg_cn15
    .word 16711935, 0
    .quad 0
    .word 0, 0
svg_cn0: .asciz "none"
svg_cn1: .asciz "white"
svg_cn2: .asciz "black"
svg_cn3: .asciz "red"
svg_cn4: .asciz "green"
svg_cn5: .asciz "blue"
svg_cn6: .asciz "orange"
svg_cn7: .asciz "teal"
svg_cn8: .asciz "grey"
svg_cn9: .asciz "gray"
svg_cn10: .asciz "yellow"
svg_cn11: .asciz "purple"
svg_cn12: .asciz "pink"
svg_cn13: .asciz "brown"
svg_cn14: .asciz "cyan"
svg_cn15: .asciz "magenta"
.align 2
avi_header_tmpl:
    .byte 82,73,70,70,0,0,0,0,65,86,73,32,76,73,83,84
    .byte 192,0,0,0,104,100,114,108,97,118,105,104,56,0,0,0
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,16,0,0,0
    .byte 0,0,0,0,0,0,0,0,1,0,0,0,0,0,16,0
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 0,0,0,0,0,0,0,0,76,73,83,84,116,0,0,0
    .byte 115,116,114,108,115,116,114,104,64,0,0,0,118,105,100,115
    .byte 77,74,80,71,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 100,0,0,0,232,3,0,0,0,0,0,0,0,0,0,0
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,115,116,114,102
    .byte 40,0,0,0,40,0,0,0,0,0,0,0,0,0,0,0
    .byte 1,0,24,0,77,74,80,71,0,0,0,0,0,0,0,0
    .byte 0,0,0,0,0,0,0,0,0,0,0,0,76,73,83,84
    .byte 4,0,0,0,109,111,118,105
.align 2
wav_header_tmpl:
    .byte 82,73,70,70,0,0,0,0,87,65,86,69,102,109,116,32
    .byte 16,0,0,0,1,0,0,0,0,0,0,0,0,0,0,0
    .byte 0,0,16,0,100,97,116,97,0,0,0,0
.align 3
md_embed_table:
    .quad md_emb_name0, md_emb_data_tema_mid
    .word md_emb_data_tema_mid_end - md_emb_data_tema_mid, 0
    .word 8, 0
    .quad md_emb_name1, md_emb_data_img_jpg
    .word md_emb_data_img_jpg_end - md_emb_data_img_jpg, 0
    .word 9, 0
    .quad md_emb_name2, md_emb_data_img_png
    .word md_emb_data_img_png_end - md_emb_data_img_png, 0
    .word 9, 0
    .quad md_emb_name3, md_emb_data_img_gif
    .word md_emb_data_img_gif_end - md_emb_data_img_gif, 0
    .word 9, 0
    .quad md_emb_name4, md_emb_data_img_svg
    .word md_emb_data_img_svg_end - md_emb_data_img_svg, 0
    .word 9, 0
    .quad md_emb_name5, md_emb_data_img_psd
    .word md_emb_data_img_psd_end - md_emb_data_img_psd, 0
    .word 9, 0
    .quad md_emb_name6, md_emb_data_som_wav
    .word md_emb_data_som_wav_end - md_emb_data_som_wav, 0
    .word 10, 0
    .quad md_emb_name7, md_emb_data_som_flac
    .word md_emb_data_som_flac_end - md_emb_data_som_flac, 0
    .word 10, 0
    .quad md_emb_name8, md_emb_data_som_mp3
    .word md_emb_data_som_mp3_end - md_emb_data_som_mp3, 0
    .word 10, 0
    .quad md_emb_name9, md_emb_data_video_avi
    .word md_emb_data_video_avi_end - md_emb_data_video_avi, 0
    .word 13, 0
    .quad md_emb_name10, md_emb_data_som_wav
    .word md_emb_data_som_wav_end - md_emb_data_som_wav, 0
    .word 14, 0
    .quad md_emb_name11, md_emb_data_folha_csv
    .word md_emb_data_folha_csv_end - md_emb_data_folha_csv, 0
    .word 15, 0
    .quad md_emb_name12, md_emb_data_slides_prs
    .word md_emb_data_slides_prs_end - md_emb_data_slides_prs, 0
    .word 16, 0
    .quad 0, 0
    .word 0, 0
    .word 0, 0
md_emb_name0: .asciz "tema.mid"
md_emb_name1: .asciz "img.jpg"
md_emb_name2: .asciz "img.png"
md_emb_name3: .asciz "img.gif"
md_emb_name4: .asciz "img.svg"
md_emb_name5: .asciz "img.psd"
md_emb_name6: .asciz "som.wav"
md_emb_name7: .asciz "som.flac"
md_emb_name8: .asciz "som.mp3"
md_emb_name9: .asciz "video.avi"
md_emb_name10: .asciz "som.wav"
md_emb_name11: .asciz "folha.csv"
md_emb_name12: .asciz "slides.prs"
.align 3
md_emb_data_tema_mid:
    .incbin "tools/examples/embed/tema.mid"
md_emb_data_tema_mid_end:
.align 3
md_emb_data_img_jpg:
    .incbin "tools/examples/embed/img.jpg"
md_emb_data_img_jpg_end:
.align 3
md_emb_data_img_png:
    .incbin "tools/examples/embed/img.png"
md_emb_data_img_png_end:
.align 3
md_emb_data_img_gif:
    .incbin "tools/examples/embed/img.gif"
md_emb_data_img_gif_end:
.align 3
md_emb_data_img_svg:
    .incbin "tools/examples/embed/img.svg"
md_emb_data_img_svg_end:
.align 3
md_emb_data_img_psd:
    .incbin "tools/examples/embed/img.psd"
md_emb_data_img_psd_end:
.align 3
md_emb_data_som_wav:
    .incbin "tools/examples/embed/som.wav"
md_emb_data_som_wav_end:
.align 3
md_emb_data_som_flac:
    .incbin "tools/examples/embed/som.flac"
md_emb_data_som_flac_end:
.align 3
md_emb_data_som_mp3:
    .incbin "tools/examples/embed/som.mp3"
md_emb_data_som_mp3_end:
.align 3
md_emb_data_video_avi:
    .incbin "tools/examples/embed/video.avi"
md_emb_data_video_avi_end:
.align 3
md_emb_data_folha_csv:
    .incbin "tools/examples/embed/folha.csv"
md_emb_data_folha_csv_end:
.align 3
md_emb_data_slides_prs:
    .incbin "tools/examples/embed/slides.prs"
md_emb_data_slides_prs_end:

.section .data,"aw",@progbits
.align 2
win_x: .word 110
win_y: .word 46
win_w: .word 740
win_h: .word 580
midi_wave_init_marker: .word 0

.section .bss,"aw",@nobits
.align 3
md_wx: .word 0
md_hover_label: .quad 0
md_btn_app: .word 0
md_wy: .word 0
md_ww: .word 0
md_wh: .word 0
md_press_id: .word 0
md_press_ms: .quad 0
md_list_w: .word 0
md_main_x: .word 0
md_main_w: .word 0
md_list_app: .word 0
md_list_count: .word 0
md_list_sel: .word 0
md_list_embed: .word 0
md_list_first: .word 0
md_search_mode: .word 0
md_cover_ok: .word 0
md_cover_w: .word 0
md_cover_h: .word 0
md_file_len: .word 0
md_img_w: .word 0
md_img_h: .word 0
md_img_ok: .word 0
md_img_fmt: .word 0
md_img_zoom: .word 0
md_img_grey: .word 0
md_loaded_app: .word 0
aud_cursor: .word 0
inf_bitcnt: .word 0
png_depth: .word 0
png_type: .word 0
png_ch: .word 0
png_bppbits: .word 0
png_rowbytes: .word 0
png_filtbpp: .word 0
png_idat_len: .word 0
png_cur_x: .word 0
gif_clear: .word 0
gif_eoi: .word 0
gif_next: .word 0
gif_codesize: .word 0
gif_prev: .word 0
gif_outpos: .word 0
gif_stacklen: .word 0
gif_transp: .word 0
gif_ih: .word 0
jpg_bitcnt: .word 0
jpg_ncomp: .word 0
jpg_hmax: .word 0
jpg_vmax: .word 0
jpg_restart: .word 0
jpg_mcus_x: .word 0
jpg_mcus_y: .word 0
md_aud_rate: .word 0
md_aud_ch: .word 0
md_aud_bits: .word 0
md_aud_frames: .word 0
md_aud_bytes: .word 0
md_aud_fmt: .word 0
md_mp3_bitrate: .word 0
md_dec_len: .word 0
flac_bps: .word 0
flac_total: .word 0
flac_bs_code: .word 0
flac_ch_assign: .word 0
flac_bps_code: .word 0
flac_blocksize: .word 0
flac_frame_bps: .word 0
flac_frame_ch: .word 0
flac_sub_ch: .word 0
flac_sub_bps: .word 0
flac_eff_bps: .word 0
flac_wasted: .word 0
flac_order: .word 0
flac_is_lpc: .word 0
flac_lpc_prec: .word 0
flac_lpc_shift: .word 0
flac_part_len: .word 0
flac_rice_param: .word 0
flac_esc_bits: .word 0
flac_cur_part: .word 0
flac_cur_idx: .word 0
midi_format: .word 0
midi_ntracks: .word 0
midi_div: .word 0
midi_total_ticks: .word 0
midi_playing: .word 0
midi_cur_tick: .word 0
midi_tempo: .word 0
midi_rem: .word 0
midi_last_note: .word 0
vid_w: .word 0
vid_h: .word 0
vid_frame_ms: .word 0
vid_nframes: .word 0
vid_nframes_tmp: .word 0
vid_cur: .word 0
vid_in: .word 0
vid_out: .word 0
vid_playing: .word 0
vid_is_mp4: .word 0
vid_join_n: .word 0
mp4_dur_s: .word 0
mp4_w: .word 0
mp4_h: .word 0
mp4_tracks: .word 0
vid_kind: .word 0
vid_src_file: .word 0
vid_file_size: .word 0
vid_next: .word 0
vid_dropped: .word 0
vid_h264_err: .word 0
vid_send_spspps: .word 0
vid_fi_w: .word 0
vid_fi_h: .word 0
vid_fi_stride: .word 0
vid_fi_stride_c: .word 0
mp4_timescale: .word 0
mp4_length_size: .word 0
mp4_profile: .word 0
mp4_level: .word 0
mp4_matrix: .word 0
mp4_full_range: .word 0
mp4_spspps_len: .word 0
mp4_nsamp: .word 0
mp4_nchunks: .word 0
mp4_nstsc: .word 0
mp4_nstts: .word 0
mp4_nstss: .word 0
mp4_has_stss: .word 0
mp4_ctts_nonzero: .word 0
mp4_stsz_fixed: .word 0
mp4_fps_x100: .word 0
mp4_err: .word 0
mp4_movie_timescale: .word 0
mp4_scan_codec: .word 0
mp4_scan_handler: .word 0
aud_present: .word 0
aud_codec: .word 0
aud_err: .word 0
aud_timescale: .word 0
aud_rate: .word 0
aud_ch: .word 0
aud_out_ch: .word 0
aud_sf_index: .word 0
aud_chan_config: .word 0
aud_nsamp: .word 0
aud_nsamp_total: .word 0
aud_nchunks: .word 0
aud_nstsc: .word 0
aud_nstts: .word 0
aud_stsz_fixed: .word 0
aud_delay_ms: .word 0
aud_skip_frames: .word 0
aud_silence_frames: .word 0
aud_clock_offset: .word 0
aud_total_frames: .word 0
aud_write_frame: .word 0
aud_valid_from: .word 0
aud_next_samp: .word 0
aud_skip_left: .word 0
aud_started: .word 0
aud_ended: .word 0
aud_buffering: .word 0
aud_truncated: .word 0
aud_decoded_samps: .word 0
aud_underruns: .word 0
aud_pending_frame: .word 0
aud_mp3_ready: .word 0
aud_muted: .word 0
aud_vol_saved: .word 0
ab_au_slice: .word 0
ab_au_key: .word 0
ab_expect_hdr: .word 0
ab_zeros: .word 0
ab_pend_key: .word 0
ab_pend_first: .word 0
ab_count: .word 0
sh_depth: .word 0
sh_err: .word 0
sh_sum_c: .word 0
sh_sel_col: .word 0
sh_sel_row: .word 0
sl_count: .word 0
sl_cur: .word 0
sl_field: .word 0
sl_img_slide: .word 0
svg_cw: .word 0
svg_ch: .word 0
svg_minx: .word 0
svg_miny: .word 0
svg_vw: .word 0
svg_vh: .word 0
svg_sx256: .word 0
svg_sy256: .word 0
svg_tmp_steps: .word 0
svg_tmp_i: .word 0
svg_tmp_gx: .word 0
svg_tmp_bits: .word 0
svg_tmp_gy: .word 0
blit_fx: .word 0
blit_fy: .word 0
blit_y0: .word 0
blit_sy: .word 0
blit_shift: .word 0
blit_p00: .word 0
blit_p01: .word 0
blit_p10: .word 0
blit_p11: .word 0
piano_note: .word 0
.section .data,"aw",@progbits
midi_wave: .word 3
.section .bss,"aw",@nobits
.align 3
inf_ptr: .quad 0
inf_end: .quad 0
inf_bitbuf: .quad 0
jpg_ptr: .quad 0
jpg_end: .quad 0
jpg_bitbuf: .quad 0
jpg_scan_ptr: .quad 0
md_aud_ptr: .quad 0
md_dec_src: .quad 0
png_pal: .quad 0
sh_ptr: .quad 0
midi_last_ms: .quad 0
vid_last_ms: .quad 0
vid_deadline_ms: .quad 0
vid_pause_remain: .quad 0
vid_fi_y: .quad 0
vid_fi_u: .quad 0
vid_fi_v: .quad 0
mp4_dur_ticks: .quad 0
mp4_trak_ptr: .quad 0
mp4_trak_end: .quad 0
aud_trak_ptr: .quad 0
aud_trak_end: .quad 0
aud_dur_ticks: .quad 0
aud_seg_frames: .quad 0
aud_elst_delay: .quad 0
aud_elst_media: .quad 0
aud_elst_seg: .quad 0
vid_elst_delay: .quad 0
vid_elst_media: .quad 0
vid_next_pts_ticks: .quad 0
vid_start_ms: .quad 0
elst_tmp_delay: .quad 0
elst_tmp_media: .quad 0
elst_tmp_seg: .quad 0
ab_au_start: .quad 0
ab_nal_start: .quad 0
ab_pend_start: .quad 0
piano_off_ms: .quad 0
md_status_buf: .space 128
md_time_buf: .space 16
md_file_name: .space 256
md_line_buf: .space 128
md_list_names: .space 48*256
md_search_buf: .space 32
md_list_hdr: .space 64
md_title_buf: .space 64
md_artist_buf: .space 64
mp4_codec: .space 8
aud_codec_cc: .space 8
aud_line_buf: .space 160
mp4_stack: .space 16*16
jpg_comp_id: .space 4
jpg_comp_h: .space 4
jpg_comp_v: .space 4
jpg_comp_qt: .space 4
jpg_comp_dc: .space 4
jpg_comp_ac: .space 4
.align 2
jpg_stride: .space 12
jpg_dc: .space 12
jpg_qt: .space 256
jpg_coef: .space 256
jpg_tmp: .space 256
jpg_block_out: .space 64
.align 3
jpg_huff_dc0: .space 576
jpg_huff_dc1: .space 576
jpg_huff_ac0: .space 576
jpg_huff_ac1: .space 576
inf_lengths: .space 320
.align 2
inf_lit_counts: .space 64
inf_dist_counts: .space 64
inf_cl_counts: .space 64
inf_lit_syms: .space 576
inf_dist_syms: .space 64
inf_cl_syms: .space 40
gif_prefix: .space 8192
gif_suffix: .space 4096
gif_stack: .space 4096
flac_lpc_coef: .space 128
midi_tracks: .space 16*32
vid_frames: .space 512*8
vid_frames2: .space 512*8
vid_samples: .space 32768*16
vid_chunk_off: .space 8192*8
vid_stsc: .space 1024*12
vid_stts: .space 1024*8
vid_stss: .space 8192*4
vid_spspps: .space 4096
aud_samples: .space 32768*16
aud_chunk_off: .space 8192*8
aud_stsc: .space 1024*12
aud_stts: .space 1024*8
aud_samp_buf: .space 262144
vid_path_buf: .space 1024
vid_scan_buf: .space 65536
vid_au_buf: .space 4194304
sh_cells: .space 8*12*24
sl_slides: .space 12*480
.align 3
md_file_buf: .space 8388608
md_file2_buf: .space 8388608
md_out_buf: .space 8388608
md_pcm_buf: .space 33554432  // 32 MB PCM16 (v0.8)
md_scratch: .space 1048576
md_raw_buf: .space 3145728
md_img_buf: .space FB_MAX_W*FB_MAX_H*4  // ate 4K no Pi4/Pi5


.section .text,"ax",@progbits
// ============================================================
// Biblioteca v0.8: filtro Sistema/Lixeira, busca, ordenacao,
// rolagem da lista, etiquetas (titulo/artista) e capa.
// ============================================================
// md_in_system_or_trash: x0=entrada fs_table -> w0=1 se algum
// ancestral se chama Sistema, Lixeira ou .lixo.
md_in_system_or_trash:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    ldr     w19, [x0, #272]         // pai (fs_table v4)
    mov     w20, #0                 // profundidade
1:  cmp     w19, #0
    b.le    8f                      // raiz/sem pai: fora
    cmp     w20, #32
    b.ge    8f
    add     w20, w20, #1
    GV      w21, fs_slots
    GP      x9, fs_table
    mov     w10, #0
2:  cmp     w10, w21
    b.ge    8f
    add     w11, w10, #1            // id = slot+1
    cmp     w11, w19
    b.eq    3f
    add     x9, x9, #288
    add     w10, w10, #1
    b       2b
3:  mov     x0, x9
    GP      x1, md_str_sistema
    bl      strcmp
    cbz     w0, 9f
    mov     x0, x9
    GP      x1, md_str_lixeira
    bl      strcmp
    cbz     w0, 9f
    mov     x0, x9
    GP      x1, md_str_dotlixo
    bl      strcmp
    cbz     w0, 9f
    ldr     w19, [x9, #272]
    b       1b
8:  mov     w0, #0
    b       10f
9:  mov     w0, #1
10: ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// md_search_match: x0=nome -> w0=1 se contem a busca (ou vazia)
md_search_match:
    GP      x1, md_search_buf
    ldrb    w2, [x1]
    cbz     w2, 9f
    mov     x3, x0                  // posicao inicial
1:  ldrb    w2, [x3]
    cbz     w2, 8f
    mov     x4, x3
    mov     x5, x1
2:  ldrb    w6, [x5]
    cbz     w6, 9f                  // busca inteira casou
    ldrb    w7, [x4]
    cbz     w7, 8f
    cmp     w6, #'A'
    b.lt    3f
    cmp     w6, #'Z'
    b.gt    3f
    add     w6, w6, #32
3:  cmp     w7, #'A'
    b.lt    4f
    cmp     w7, #'Z'
    b.gt    4f
    add     w7, w7, #32
4:  cmp     w6, w7
    b.ne    5f
    add     x4, x4, #1
    add     x5, x5, #1
    b       2b
5:  add     x3, x3, #1
    b       1b
8:  mov     w0, #0
    ret
9:  mov     w0, #1
    ret

// md_strcmp: x0,x1 -> w0 -1/0/1 (strcmp do boot so da 0/1)
md_strcmp:
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.lt    2f
    b.gt    3f
    cbnz    w2, 1b
    mov     w0, #0
    ret
2:  mov     w0, #-1
    ret
3:  mov     w0, #1
    ret

// md_list_sort: ordena md_list_names (bolha, md_strcmp)
md_list_sort:
    stp     x19, x20, [sp, #-96]!   // temp troca em sp+40..72
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    GV      w19, md_list_count
    cmp     w19, #2
    b.lt    9f
    mov     w20, #0                 // i
1:  sub     w0, w19, #1
    cmp     w20, w0
    b.ge    9f
    mov     w21, #0                 // j
2:  sub     w0, w19, #1
    sub     w0, w0, w20
    cmp     w21, w0
    b.ge    6f
    GP      x0, md_list_names
    lsl     w9, w21, #8
    add     x0, x0, x9
    add     x1, x0, #256
    bl      md_strcmp
    cmp     w0, #0
    b.le    5f
    // troca nomes de 256 bytes byte a byte
    GP      x0, md_list_names
    lsl     w9, w21, #8
    add     x0, x0, x9
    mov     w9, #0
7:  cmp     w9, #256
    b.ge    5f
    ldrb    w10, [x0, x9]
    add     x11, x0, #256
    ldrb    w12, [x11, x9]
    strb    w12, [x0, x9]
    strb    w10, [x11, x9]
    add     w9, w9, #1
    b       7b
5:  add     w21, w21, #1
    b       2b
6:  add     w20, w20, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// md_list_header: compoe md_list_hdr
md_list_header:
    stp     x19, x30, [sp, #-32]!
    GP      x19, md_list_hdr
    GP      x0, md_search_buf
    ldrb    w0, [x0]
    cbz     w0, 1f
    mov     x0, x19
    GP      x1, md_str_search
    bl      md_strcpy
    mov     x0, x19
    bl      md_strlen
    add     x0, x19, w0, uxtw
    GP      x1, md_search_buf
    bl      md_strcpy
    b       9f
1:  mov     x0, x19
    GP      x1, md_str_files
    bl      md_strcpy
    mov     x0, x19
    bl      md_strlen
    add     x9, x19, w0, uxtw
    mov     w0, #' '
    strb    w0, [x9], #1
    mov     w0, #'('
    strb    w0, [x9], #1
    GV      w0, md_list_count
    cmp     w0, #10
    b.lt    2f
    mov     w1, #10
    udiv    w2, w0, w1
    add     w3, w2, #'0'
    strb    w3, [x9], #1
    msub    w0, w2, w1, w0
2:  add     w0, w0, #'0'
    strb    w0, [x9], #1
    mov     w0, #')'
    strb    w0, [x9], #1
    strb    wzr, [x9]
9:  ldp     x19, x30, [sp], #32
    ret

// md_list_window: ajusta md_list_first p/ selecao visivel
md_list_window:
    GV      w0, md_wh
    sub     w0, w0, #164            // linhas cabiveis aprox.
    mov     w1, #22
    udiv    w0, w0, w1
    cmp     w0, #1
    b.ge    1f
    mov     w0, #1
1:  GV      w1, md_list_first
    GV      w2, md_list_sel
    cmp     w2, w1
    b.ge    2f
    mov     w1, w2
    b       4f
2:  add     w3, w1, w0
    cmp     w2, w3
    b.lt    4f
    sub     w1, w2, w0
    add     w1, w1, #1
4:  cmp     w1, #0
    b.ge    5f
    mov     w1, #0
5:  SV      md_list_first, w1
    ret

// md_draw_cover: capa embutida 118x118 em (main_x,52)
md_draw_cover:
    stp     x19, x30, [sp, #-32]!
    GV      w19, md_img_zoom
    str     w19, [sp, #16]
    GV      w19, md_img_grey
    str     w19, [sp, #20]
    mov     w0, #0
    SV      md_img_zoom, w0
    SV      md_img_grey, w0
    GV      w0, md_cover_w
    SV      md_img_w, w0
    GV      w0, md_cover_h
    SV      md_img_h, w0
    mov     w0, #1
    SV      md_img_ok, w0
    GV      w0, md_main_x
    mov     w1, #52
    mov     w2, #118
    mov     w3, #118
    bl      md_blit_image
    ldr     w0, [sp, #16]
    SV      md_img_zoom, w0
    ldr     w0, [sp, #20]
    SV      md_img_grey, w0
    ldp     x19, x30, [sp], #32
    ret

// md_copy_text: x0=dst(64) x1=src w2=len w3=codificacao
// 0/3 = latin1/UTF-8 copia; 1/2 = UTF-16 (fica vazio, honesto)
md_copy_text:
    strb    wzr, [x0]
    cmp     w3, #1
    b.eq    9f
    cmp     w3, #2
    b.eq    9f
    mov     w4, #0
1:  cmp     w4, w2
    b.ge    8f
    cmp     w4, #62
    b.ge    8f
    ldrb    w5, [x1, w4, uxtw]
    cbz     w5, 8f
    strb    w5, [x0, w4, uxtw]
    add     w4, w4, #1
    b       1b
8:  strb    wzr, [x0, w4, uxtw]
9:  ret

// md_music_tags: titulo/artista/capa de MP3(ID3v2)/FLAC/M4A.
// A capa e descodificada por md_decode_image (move os bytes
// p/ o inicio de md_file_buf; o PCM ja esta descodificado).
md_music_tags:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w0, #0
    SV      md_cover_ok, w0
    GP      x0, md_title_buf
    strb    wzr, [x0]
    GP      x0, md_artist_buf
    strb    wzr, [x0]
    str     xzr, [sp, #56]          // capa ptr
    str     wzr, [sp, #64]          // capa len
    GP      x19, md_file_buf
    GV      w20, md_file_len
    cmp     w20, #16
    b.lt    tags_done
    // ID3v2?
    ldrb    w0, [x19]
    cmp     w0, #'I'
    b.ne    tags_flac
    ldrb    w0, [x19, #1]
    cmp     w0, #'D'
    b.ne    tags_flac
    ldrb    w0, [x19, #2]
    cmp     w0, #'3'
    b.ne    tags_flac
    ldrb    w21, [x19, #3]          // versao major
    // tamanho syncsafe @6
    ldrb    w0, [x19, #6]
    and     w0, w0, #0x7F
    lsl     w0, w0, #21
    ldrb    w1, [x19, #7]
    and     w1, w1, #0x7F
    orr     w0, w0, w1, lsl #14
    ldrb    w1, [x19, #8]
    and     w1, w1, #0x7F
    orr     w0, w0, w1, lsl #7
    ldrb    w1, [x19, #9]
    and     w1, w1, #0x7F
    orr     w0, w0, w1
    add     w22, w0, #10            // fim das etiquetas
    cmp     w22, w20
    b.le    1f
    mov     w22, w20
1:  mov     w23, #10                // pos
tags_id3_loop:
    add     w0, w23, #10
    cmp     w0, w22
    b.gt    tags_cover
    add     x24, x19, w23, uxtw
    ldrb    w0, [x24]
    cbz     w0, tags_cover
    // tamanho do frame
    cmp     w21, #4
    b.eq    2f
    ldr     w0, [x24, #4]
    rev     w24, w0                 // BE (reutiliza w24 temp)
    b       3f
2:  ldrb    w0, [x24, #4]
    and     w0, w0, #0x7F
    lsl     w0, w0, #21
    ldrb    w1, [x24, #5]
    and     w1, w1, #0x7F
    orr     w0, w0, w1, lsl #14
    ldrb    w1, [x24, #6]
    and     w1, w1, #0x7F
    orr     w0, w0, w1, lsl #7
    ldrb    w1, [x24, #7]
    and     w1, w1, #0x7F
    orr     w24, w0, w1
3:  add     x24, x19, w23, uxtw           // frame ptr outra vez
    add     w0, w23, #10
    add     w0, w0, w24
    cmp     w0, w22
    b.gt    tags_cover
    cmp     w24, #1
    b.lt    tags_id3_next
    // TIT2 / TPE1
    ldr     w0, [x24]
    movz    w1, #18772         // "TIT2" LE
    movk    w1, #12884, lsl #16
    cmp     w0, w1
    b.eq    tags_id3_title
    movz    w1, #20564         // "TPE1"
    movk    w1, #12613, lsl #16
    cmp     w0, w1
    b.eq    tags_id3_artist
    movz    w1, #20545         // "APIC"
    movk    w1, #17225, lsl #16
    cmp     w0, w1
    b.eq    tags_id3_apic
    b       tags_id3_next
tags_id3_title:
    GP      x0, md_title_buf
    b       tags_id3_text
tags_id3_artist:
    GP      x0, md_artist_buf
tags_id3_text:
    ldrb    w3, [x24, #10]          // codificacao
    add     x1, x24, #11
    sub     w2, w24, #1
    bl      md_copy_text
    b       tags_id3_next
tags_id3_apic:
    ldrb    w3, [x24, #10]          // codificacao da descricao
    add     x9, x24, #11            // mime
    add     x10, x24, #10
    add     x10, x10, w24, uxtw           // fim do frame
1:  cmp     x9, x10
    b.ge    tags_id3_next
    ldrb    w0, [x9], #1
    cbnz    w0, 1b
    add     x9, x9, #1              // tipo de imagem
    cmp     w3, #1
    b.eq    2f
    cmp     w3, #2
    b.eq    2f
3:  cmp     x9, x10                 // descricao latin1/utf8
    b.ge    tags_id3_next
    ldrb    w0, [x9], #1
    cbnz    w0, 3b
    b       4f
2:  add     x9, x9, #1              // descricao UTF-16: pares
    cmp     x9, x10
    b.ge    tags_id3_next
    ldrh    w0, [x9]
    add     x9, x9, #2
    cbnz    w0, 2b
4:  cmp     x9, x10
    b.ge    tags_id3_next
    str     x9, [sp, #56]
    sub     x0, x10, x9
    str     w0, [sp, #64]
tags_id3_next:
    add     w23, w23, #10
    add     w23, w23, w24
    b       tags_id3_loop
tags_flac:
    ldr     w0, [x19]
    movz    w1, #19558         // "fLaC" LE
    movk    w1, #17249, lsl #16
    cmp     w0, w1
    b.ne    tags_m4a
    mov     w23, #4                 // pos dos blocos
tags_flac_loop:
    add     w0, w23, #4
    cmp     w0, w20
    b.gt    tags_cover
    add     x24, x19, w23, uxtw
    ldrb    w21, [x24]              // ultimo(0x80)|tipo
    str     w21, [sp, #72]          // guardar: comentario reusa w21
    ldrb    w0, [x24, #1]
    lsl     w0, w0, #16
    ldrb    w1, [x24, #2]
    orr     w0, w0, w1, lsl #8
    ldrb    w1, [x24, #3]
    orr     w22, w0, w1             // tamanho (x24=ptr bloco)
    add     w0, w23, #4
    add     w0, w0, w22
    cmp     w0, w20
    b.gt    tags_cover
    and     w0, w21, #0x7F
    cmp     w0, #6
    b.eq    tags_flac_pic
    cmp     w0, #4
    b.eq    tags_flac_comment
    b       tags_flac_next
tags_flac_pic:
    add     x9, x24, #4             // dados do bloco
    add     x10, x9, w22, uxtw            // fim
    add     x9, x9, #4              // tipo de imagem
    cmp     x9, x10
    b.ge    tags_flac_next
    ldr     w0, [x9]
    rev     w0, w0                  // mime len BE
    add     x9, x9, #4
    add     x9, x9, w0, uxtw
    cmp     x9, x10
    b.ge    tags_flac_next
    ldr     w0, [x9]
    rev     w0, w0                  // descricao len
    add     x9, x9, #4
    add     x9, x9, w0, uxtw
    add     x9, x9, #16             // w/h/prof/cores
    cmp     x9, x10
    b.ge    tags_flac_next
    ldr     w0, [x9]
    rev     w0, w0                  // dados len
    add     x9, x9, #4
    add     x11, x9, w0, uxtw
    cmp     x11, x10
    b.gt    tags_flac_next
    str     x9, [sp, #56]
    str     w0, [sp, #64]
    b       tags_flac_next
tags_flac_comment:
    add     x9, x24, #4
    add     x10, x9, w22, uxtw
    cmp     x9, x10
    b.ge    tags_flac_next
    ldr     w0, [x9]                // vendor len LE
    add     x9, x9, #4
    add     x9, x9, w0, uxtw
    add     x9, x9, #4              // n comentarios (salta contagem)
    // percorre ate ao fim do bloco procurando TITLE=/ARTIST=
tags_fc_loop:
    add     x11, x9, #4
    cmp     x11, x10
    b.gt    tags_flac_next
    ldr     w21, [x9]               // len LE (reusa w21)
    add     x9, x9, #4
    add     x11, x9, w21, uxtw
    cmp     x11, x10
    b.gt    tags_flac_next
    // TITLE= (6) / ARTIST= (7), maiusculas como gravado
    cmp     w21, #7
    b.lt    tags_fc_next
    ldr     w0, [x9]
    movz    w1, #18772         // "TITL"
    movk    w1, #19540, lsl #16
    cmp     w0, w1
    b.ne    1f
    ldrh    w0, [x9, #4]
    mov     w1, #0x3D45             // "E="
    cmp     w0, w1
    b.ne    tags_fc_next
    GP      x0, md_title_buf
    add     x1, x9, #6
    sub     w2, w21, #6
    mov     w3, #3
    bl      md_copy_text
    b       tags_fc_next
1:  movz    w1, #21057         // "ARTI"
    movk    w1, #18772, lsl #16
    cmp     w0, w1
    b.ne    tags_fc_next
    ldr     w0, [x9, #3]
    movz    w1, #21321         // "IST="
    movk    w1, #15700, lsl #16
    cmp     w0, w1
    b.ne    tags_fc_next
    GP      x0, md_artist_buf
    add     x1, x9, #7
    sub     w2, w21, #7
    mov     w3, #3
    bl      md_copy_text
tags_fc_next:
    add     x9, x9, w21, uxtw
    b       tags_fc_loop
tags_flac_next:
    add     w23, w23, #4
    add     w23, w23, w22
    ldr     w21, [sp, #72]          // flag ultimo do bloco
    tbz     w21, #7, tags_flac_loop
    b       tags_cover
tags_m4a:
    // procura atomos covr e (c)nam/(c)ART por varredura simples
    mov     w23, #0
tags_m4a_loop:
    add     w0, w23, #16
    cmp     w0, w20
    b.gt    tags_cover
    add     x24, x19, w23, uxtw
    ldr     w0, [x24, #4]           // tipo do atomo
    movz    w1, #28515         // "covr"
    movk    w1, #29302, lsl #16
    cmp     w0, w1
    b.eq    tags_m4a_covr
    movz    w1, #28329         // "(c)nam"
    movk    w1, #28001, lsl #16
    cmp     w0, w1
    b.eq    tags_m4a_title
    movz    w1, #16809         // "(c)ART"
    movk    w1, #21586, lsl #16
    cmp     w0, w1
    b.eq    tags_m4a_artist
    add     w23, w23, #4
    b       tags_m4a_loop
tags_m4a_title:
    GP      x0, md_title_buf
    b       tags_m4a_text
tags_m4a_artist:
    GP      x0, md_artist_buf
tags_m4a_text:
    // dentro: atomo data, cabecalho 16, texto UTF-8
    ldr     w1, [x24, #8]           // tamanho data BE?
    rev     w1, w1
    cmp     w1, #16
    b.lt    tags_m4a_next4
    sub     w2, w1, #16
    add     x1, x24, #24
    mov     w3, #3
    bl      md_copy_text
    b       tags_m4a_next4
tags_m4a_covr:
    ldr     w0, [x24, #8]
    rev     w0, w0                  // tamanho do atomo data
    cmp     w0, #16
    b.lt    tags_m4a_next4
    sub     w0, w0, #16
    add     x9, x24, #24
    add     x10, x9, w0, uxtw
    add     x11, x19, w20, uxtw
    cmp     x10, x11
    b.gt    tags_m4a_next4
    str     x9, [sp, #56]
    str     w0, [sp, #64]
tags_m4a_next4:
    add     w23, w23, #4
    b       tags_m4a_loop
tags_cover:
    ldr     x9, [sp, #56]
    cbz     x9, tags_done
    ldr     w10, [sp, #64]
    cmp     w10, #16
    b.lt    tags_done
    cmp     w10, #1048576
    b.gt    tags_done
    // move p/ inicio do buffer e descodifica como imagem
    mov     x0, x19
    mov     x1, x9
    mov     w2, w10
    str     w10, [sp, #68]
    bl      md_memcpy
    ldr     w0, [sp, #68]
    SV      md_file_len, w0
    bl      md_decode_image
    cbnz    w0, tags_done
    GV      w0, md_img_w
    SV      md_cover_w, w0
    GV      w0, md_img_h
    SV      md_cover_h, w0
    mov     w0, #1
    SV      md_cover_ok, w0
tags_done:
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

.section .text,"ax",@progbits
.include "mp3.S"
.include "aac.S"

