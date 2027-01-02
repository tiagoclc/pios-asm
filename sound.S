.section .text,"ax",@progbits
.globl snd_ready
.globl sound_init, sound_beep, sound_click, sound_startup
.globl sound_status_print, sound_off, sound_set_volume
.globl sound_get_volume, sound_note_freq, sound_voice_on
.globl sound_voice_off, sound_voices_off, sound_pcm_start
.globl sound_pcm_stop, sound_pcm_active, sound_pcm_pos
.globl sound_pcm_total, sound_audio_tick, sound_audio_stop
.globl sound_pcm_play, sound_pcm_pause, sound_pcm_paused
.globl sound_pcm_seek
// ============================================================
// Som PWM (saida analogica / auscultadores) - Pi 3, BCM2837
//
// Caminho de hardware: no Pi 3 a tomada jack de 3,5 mm e
// alimentada por um filtro RC ligado aos GPIO40 (PWM0, um
// canal) e GPIO41 (PWM1, outro canal), ambos em ALT0.
// Nao ha DAC: o PWM a 48 kHz, filtrado, faz de conversor.
//
// Registos usados:
//   CM_PWMCTL 0x3F1010A0  clock do PWM (password 0x5A)
//   CM_PWMDIV 0x3F1010A4  divisor desse clock (password 0x5A)
//   PWM       0x3F20C000  CTL +0x00 STA +0x04 RNG1 +0x10
//                         DAT1 +0x14 FIF1 +0x18 RNG2 +0x20
//                         DAT2 +0x24
//   GPIO      0x3F200000  GPFSEL4 +0x10 (GPIO40-49),
//                         GPPUD +0x94, GPPUDCLK1 +0x9C
//
// Matematica da taxa de amostragem:
//   fonte = oscilador 19,2 MHz (SRC=1), DIVI=2, DIVF=0,
//   MASH=0  ->  clock PWM = 9,6 MHz.
//   RNG1 = RNG2 = 200  ->  cada amostra dura 200 ciclos
//   ->  9 600 000 / 200 = 48 000 amostras/s exatas.
//   Cada palavra da FIFO e um duty cycle 0..200 (centro=100,
//   ~7,6 bits de resolucao; chega para beeps/cliques).
//
// FIFO partilhada: com USEF1+USEF2 os dois canais tiram
// palavras da MESMA FIFO alternadamente (uma para cada
// canal). Por isso cada amostra mono e escrita DUAS vezes
// (esquerda+direita iguais). Escrever so uma vez daria o
// dobro da velocidade/frequencia.
//
// Modo: M/S (mark/space, MSEN=1) + FIFO (USEF=1), sem
// serializador (MODE=0), polaridade normal. RPTL=1: se a
// FIFO esvaziar, repete a ultima palavra em vez de ir para
// o "silence bit". Como cada som termina com amostras de
// centro (100), o PWM fica a correr a 50% de duty entre
// sons: a saida filtrada fica no nivel medio, sem estalido
// de DC ao comecar/acabar cada beep. sound_off() desliga
// mesmo (ai sim pode haver um pequeno estalido).
//
// HDMI: NAO ha audio HDMI aqui, de proposito. No BCM2837 o
// audio HDMI e gerado pelo firmware VideoCore (servico de
// audio via VCHIQ/mailbox do firmware), nao por registos
// documentados que o ARM possa programar diretamente; as
// property tags da mailbox usadas para o framebuffer nao
// expoem streaming PCM. Implementar VCHIQ + protocolo do
// servico de audio do firmware seria um projeto a parte,
// fragil e nao documentado oficialmente. Fica o jack
// analogico via PWM, que e todo nosso e deterministico.
//
// Conflito GPIO40/41: estes pinos tambem tem funcoes
// alternativas SD1_DAT4/SD1_DAT5 (barramento SD de 8 bits).
// No Pi 3B a placa liga GPIO40/41 ao filtro de audio
// (PWM0_OUT/PWM1_OUT) e o cartao microSD de arranque esta
// nos GPIO48-53 (SDHOST); o sd.S reencaminha 48-53 para
// ALT3/EMMC. Logo por GPIO40/41 em ALT0 NAO afeta o
// arranque nem o cartao, desde que sound_init() corra ja
// com o kernel a executar (como tudo o resto). So se perde
// um eventual uso SD1 de 8 bits nesses pinos, que este
// projeto nao usa. O GPFSEL4 e mexido em read-modify-write
// so nos bits 0-5 (GPIO40/41), sem tocar nos bits dos
// GPIO48/49 que o sd.S configura - a ordem entre sd_init
// e sound_init nao importa.
//
// API (tudo bloqueante, duracoes curtas, com timeouts;
// nunca espera para sempre - ver limites abaixo):
//   sound_init          -> w0=0 ok, 1 erro (timeout clock)
//                          idempotente: 2a chamada nao faz nada
//   sound_beep          w0=freq Hz (limitado 30..10000)
//                       w1=duracao ms (limitada 10..2000)
//                       -> w0=0 ok, 1 erro; inicializa sozinho
//   sound_click         clique curto de GUI (~27 ms total)
//   sound_startup       melodia de arranque, 4 notas (~0,6 s)
//   sound_status_print  imprime estado/registos na consola
//   sound_off           (extra) para PWM e clock do PWM
//
// Limites/honestidade:
// - Bloqueante: a shell/GUI param durante o som (beep ate
//   ~2 s no maximo imposto; clique ~27 ms; arranque ~0,6 s).
//   Sem DMA nem interrupcoes: polling da FIFO a 48 kHz.
// - Se a FIFO ficar cheia mais de 200000 leituras de STA
//   (clock morto?), desiste, tenta repor o PWM em centro e
//   devolve erro. Esperas do BUSY do clock: 100000 leituras.
// - Volume global 0..100 (sound_set_volume, default 80),
//   aplicado a beep, vozes e PCM (ver motor no fim do ficheiro).
// - Mono duplicado nos dois canais; mistura de ate 4 vozes+PCM.
// - Nada disto foi testado em hardware (sem Pi 3 fisico no
//   ambiente de desenvolvimento); segue o datasheet
//   BCM2835/2837 e a pratica conhecida do audio PWM do Pi.
// Depende apenas de print_string/putc/print_dec/print_hex
// (boot.S) para o sound_status_print.
// ============================================================

// Bases por placa: no kernel vem do boot.S; em compilacao
// isolada (testes) derivam da placa (omissao: Pi 3).
.ifndef PIOS_BOARD_ASM
#ifdef PIOS_BOARD
.equ PIOS_BOARD_ASM, PIOS_BOARD
#else
.equ PIOS_BOARD_ASM, 3
#endif
// via .include o pre-processador nao corre: montam as
// duas linhas .equ e ganha a ultima (Pi 3); quem inclui
// p/ outra placa define PIOS_BOARD_ASM antes.
.endif
.ifndef PERIPHERAL_BASE
.if PIOS_BOARD_ASM == 4
.equ PERIPHERAL_BASE, 0xFE000000
.elseif PIOS_BOARD_ASM == 5
.equ PERIPHERAL_BASE, 0x107C000000
.else
.equ PERIPHERAL_BASE, 0x3F000000
.endif
.endif
.ifndef GPIO_BASE
.if PIOS_BOARD_ASM == 4
.equ GPIO_BASE, 0xFE200000
.elseif PIOS_BOARD_ASM == 5
.equ GPIO_BASE, 0x1F000D0000
.else
.equ GPIO_BASE, 0x3F200000
.endif
.endif

.equ SND_GPIO_BASE, PERIPHERAL_BASE + 0x200000
.equ SND_PWM_BASE,  PERIPHERAL_BASE + 0x20C000
.equ SND_CM_PWMCTL, PERIPHERAL_BASE + 0x1010A0
.equ SND_CM_PWMDIV, PERIPHERAL_BASE + 0x1010A4

.equ SND_RANGE,     200          // RNG1/RNG2 -> 48 kHz
.equ SND_CENTER,    100          // amostra de silencio
.equ SND_FIFO_WAIT, 200000       // leituras STA max. por palavra
.equ SND_CLK_WAIT,  100000       // leituras CM_PWMCTL max.

// ------------------------------------------------------------
// snd_delay_us: x0 = microssegundos (contador generico)
// ------------------------------------------------------------
snd_delay_us:
    mrs     x1, cntfrq_el0
    mul     x0, x0, x1
    movz    x2, #16960
    movk    x2, #15, lsl #16
    udiv    x0, x0, x2              // ticks a esperar
    mrs     x1, cntpct_el0
    add     x0, x0, x1
1:  mrs     x1, cntpct_el0
    cmp     x1, x0
    b.lt    1b
    ret

// snd_delay_ms: x0 = milissegundos
snd_delay_ms:
    mov     x1, #1000
    mul     x0, x0, x1
    b       snd_delay_us

// ------------------------------------------------------------
// snd_wait_clock_busy: w0=0 espera BUSY=0, w0!=0 espera BUSY=1
// Devolve w0=0 ok, 1 timeout.
// ------------------------------------------------------------
snd_wait_clock_busy:
    movz    x1, #(SND_CM_PWMCTL & 0xFFFF)
    movk    x1, #((SND_CM_PWMCTL >> 16) & 0xFFFF), lsl #16
    movk    x1, #((SND_CM_PWMCTL >> 32) & 0xFFFF), lsl #32
    movz    x2, #34464
    movk    x2, #1, lsl #16
1:  ldr     w3, [x1]
    tst     w3, #(1 << 7)           // BUSY
    b.ne    2f                      // BUSY=1
    cbz     w0, 3f                  // queriamos 0: ok
    b       4f
2:  cbnz    w0, 3f                  // queriamos 1: ok
4:  subs    x2, x2, #1
    b.ne    1b
    mov     w0, #1
    ret
3:  mov     w0, #0
    ret

// ------------------------------------------------------------
// snd_fifo_write: w0 = amostra 0..200; espera FIFO nao cheia.
// Devolve w0=0 ok, 1 timeout (nada escrito nesse caso).
// ------------------------------------------------------------
snd_fifo_write:
    movz    x1, #(SND_PWM_BASE & 0xFFFF)
    movk    x1, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    movz    x2, #3392
    movk    x2, #3, lsl #16
1:  ldr     w3, [x1, #0x04]         // STA
    tst     w3, #1                  // FULL1: FIFO cheia?
    b.eq    2f
    subs    x2, x2, #1
    b.ne    1b
    mov     w0, #1
    ret
2:  str     w0, [x1, #0x18]         // FIF1
    mov     w0, #0
    ret

// ------------------------------------------------------------
// snd_pwm_center_restart: (re)arranca os dois canais em
// M/S+FIFO com amostras de centro. Assume clock a correr.
// Devolve w0=0 ok, 1 timeout ao encher a FIFO.
// CTL 0xA5A5 = ch1: PWEN1|RPTL1|USEF1|MSEN1 (bits 0,2,5,7)
//              ch2: PWEN2|RPTL2|USEF2|MSEN2 (bits 8,10,13,15)
// ------------------------------------------------------------
snd_pwm_center_restart:
    stp     x19, x30, [sp, #-16]!
    movz    x19, #(SND_PWM_BASE & 0xFFFF)
    movk    x19, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x19, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    str     wzr, [x19, #0x00]       // CTL: canais desligados
    mov     w1, #0x1FC              // limpar erros STA (WERR/
    str     w1, [x19, #0x04]        //  RERR/GAPO/BERR, bits 2-8)
    mov     w1, #SND_RANGE
    str     w1, [x19, #0x10]        // RNG1
    str     w1, [x19, #0x20]        // RNG2
    mov     w1, #SND_CENTER
    str     w1, [x19, #0x14]        // DAT1 (valor inicial)
    str     w1, [x19, #0x24]        // DAT2
    mov     w1, #(1 << 6)           // CLRF: limpar a FIFO
    str     w1, [x19, #0x00]
    mov     x0, #10
    bl      snd_delay_us
    movz    w1, #42405
    str     w1, [x19, #0x00]        // CTL: ligar os dois canais
    // Encher a FIFO com centro (16 palavras = 8 amostras
    // stereo); depois o RPTL mantem o centro sozinho.
    mov     w19, #16
1:  mov     w0, #SND_CENTER
    bl      snd_fifo_write
    cbnz    w0, 2f
    subs    w19, w19, #1
    b.ne    1b
    mov     w0, #0
2:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// sound_init: clock PWM + canais + GPIO40/41 em ALT0.
// Devolve w0=0 ok, 1 erro. Idempotente.
// ------------------------------------------------------------
sound_init:
    stp     x19, x30, [sp, #-16]!
    // Audio PWM so provado no Pi 3; Pi4/Pi5 devolvem erro
    // honesto (hal_driver_status) em vez de tocar no gestor
    // de relogios nao modelado/provado nessas placas.
    adrp    x0, hal_board
    add     x0, x0, :lo12:hal_board
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    sound_init_fail
    adrp    x0, snd_ready
    add     x0, x0, :lo12:snd_ready
    ldr     w0, [x0]
    cbnz    w0, sound_init_ok       // ja inicializado

    // 1) Canais PWM desligados antes de mexer no clock
    movz    x0, #(SND_PWM_BASE & 0xFFFF)
    movk    x0, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    str     wzr, [x0, #0x00]        // CTL = 0

    // 2) Parar o clock do PWM (password 0x5A, SRC=oscilador,
    //    ENAB=0, MASH=0) e esperar BUSY cair. Nunca mudar o
    //    divisor com o clock a correr.
    movz    x0, #(SND_CM_PWMCTL & 0xFFFF)
    movk    x0, #((SND_CM_PWMCTL >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_CM_PWMCTL >> 32) & 0xFFFF), lsl #32
    movz    w1, #1
    movk    w1, #23040, lsl #16
    str     w1, [x0]
    mov     w0, #0
    bl      snd_wait_clock_busy
    cbnz    w0, sound_init_fail
    mov     x0, #200                // margem apos parar
    bl      snd_delay_us

    // 3) Divisor: DIVI=2 (bits 23:12), DIVF=0 -> 9,6 MHz
    movz    x0, #(SND_CM_PWMDIV & 0xFFFF)
    movk    x0, #((SND_CM_PWMDIV >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_CM_PWMDIV >> 32) & 0xFFFF), lsl #32
    movz    w1, #8192
    movk    w1, #23040, lsl #16
    str     w1, [x0]

    // 4) Arrancar o clock: password | ENAB (bit4) | SRC=1
    movz    x0, #(SND_CM_PWMCTL & 0xFFFF)
    movk    x0, #((SND_CM_PWMCTL >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_CM_PWMCTL >> 32) & 0xFFFF), lsl #32
    movz    w1, #17
    movk    w1, #23040, lsl #16
    str     w1, [x0]
    mov     w0, #1
    bl      snd_wait_clock_busy
    cbnz    w0, sound_init_fail

    // 5) Canais em M/S+FIFO a debitar centro
    bl      snd_pwm_center_restart
    cbnz    w0, sound_init_fail

    // 6) GPIO40/41: sem pull-up/down, depois ALT0 (=100b).
    //    GPPUDCLK1 cobre GPIO32-53: GPIO40=bit8, GPIO41=bit9.
    movz    x19, #(GPIO_BASE & 0xFFFF)
    movk    x19, #((GPIO_BASE >> 16) & 0xFFFF), lsl #16
    movk    x19, #((GPIO_BASE >> 32) & 0xFFFF), lsl #32
    str     wzr, [x19, #0x94]       // GPPUD = 0 (sem pull)
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    mov     w1, #(1 << 8) | (1 << 9)
    str     w1, [x19, #0x9C]        // GPPUDCLK1
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    str     wzr, [x19, #0x9C]
    // GPFSEL4: GPIO40 bits 0-2, GPIO41 bits 3-5; ALT0=4.
    // Read-modify-write: nao tocar nos GPIO42-49 (48/49 sao
    // do cartao SD, configurados pelo sd.S).
    ldr     w1, [x19, #0x10]
    bic     w1, w1, #0x3F
    orr     w1, w1, #4              // GPIO40 ALT0
    orr     w1, w1, #(4 << 3)       // GPIO41 ALT0
    str     w1, [x19, #0x10]

    adrp    x0, snd_ready
    add     x0, x0, :lo12:snd_ready
    mov     w1, #1
    str     w1, [x0]
sound_init_ok:
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
sound_init_fail:
    mov     w0, #1
    ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// sound_off: para os canais e o clock. GPIO40/41 ficam em
// ALT0. Proximo som volta a inicializar tudo.
// Devolve w0=0 ok, 1 timeout a parar o clock.
// ------------------------------------------------------------
sound_off:
    stp     x19, x30, [sp, #-16]!
    movz    x0, #(SND_PWM_BASE & 0xFFFF)
    movk    x0, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    str     wzr, [x0, #0x00]        // CTL = 0
    movz    x0, #(SND_CM_PWMCTL & 0xFFFF)
    movk    x0, #((SND_CM_PWMCTL >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_CM_PWMCTL >> 32) & 0xFFFF), lsl #32
    movz    w1, #1         // password | SRC=1, ENAB=0
    movk    w1, #23040, lsl #16
    str     w1, [x0]
    adrp    x0, snd_ready
    add     x0, x0, :lo12:snd_ready
    str     wzr, [x0]
    mov     w0, #0
    bl      snd_wait_clock_busy
    ldp     x19, x30, [sp], #16
    ret

// snd_ensure_init: inicializa se preciso; w0=0 ok, 1 erro
snd_ensure_init:
    adrp    x0, snd_ready
    add     x0, x0, :lo12:snd_ready
    ldr     w0, [x0]
    cbnz    w0, 1f
    b       sound_init
1:  mov     w0, #0
    ret

// ------------------------------------------------------------
// snd_tone: w0=frequencia Hz, w1=duracao ms (ja limitados).
// Assume inicializado. Seno por tabela de 64 pontos com
// acumulador de fase de 32 bits e envelope linear de
// ~5 ms a entrar/sair (evita estalidos). No fim, 5 ms de
// centro para o RPTL ficar em silencio verdadeiro.
// Devolve w0=0 ok, 1 timeout da FIFO (PWM reposto em centro).
// ------------------------------------------------------------
snd_tone:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x30, [sp, #48]
    mov     w19, w0                 // frequencia
    mov     w20, #48
    mul     w20, w1, w20            // total de amostras (48/ms)
    // incremento de fase = freq * 2^32 / 48000
    uxtw    x0, w19
    lsl     x0, x0, #32
    mov     x1, #48000
    udiv    x0, x0, x1
    mov     w23, w0                 // incremento
    mov     w21, #0                 // i (amostra atual)
    mov     w22, #0                 // fase
    adrp    x24, snd_sine_table
    add     x24, x24, :lo12:snd_sine_table
snd_tone_loop:
    cmp     w21, w20
    b.ge    snd_tone_tail
    lsr     w0, w22, #26            // indice 0..63 na tabela
    ldrsb   w25, [x24, x0]          // desvio -70..70
    // envelope: rampa = min(i, total-1-i, 256)
    sub     w1, w20, #1
    sub     w1, w1, w21
    cmp     w21, w1
    csel    w1, w21, w1, lt
    cmp     w1, #256
    b.ge    1f
    mul     w25, w25, w1
    asr     w25, w25, #8            // desvio * rampa / 256
1:  adrp    x0, snd_volume
    add     x0, x0, :lo12:snd_volume         // volume global 0..100
    ldr     w0, [x0]
    mul     w25, w25, w0
    mov     w0, #100
    sdiv    w25, w25, w0
    add     w25, w25, #SND_CENTER   // amostra ~30..170
    mov     w0, w25                 // canal esquerdo
    bl      snd_fifo_write
    cbnz    w0, snd_tone_err
    mov     w0, w25                 // canal direito (igual)
    bl      snd_fifo_write
    cbnz    w0, snd_tone_err
    add     w22, w22, w23           // avancar fase (wrap 32b)
    add     w21, w21, #1
    b       snd_tone_loop
snd_tone_tail:
    mov     w21, #240               // 5 ms de centro
1:  mov     w0, #SND_CENTER
    bl      snd_fifo_write
    cbnz    w0, snd_tone_err
    mov     w0, #SND_CENTER
    bl      snd_fifo_write
    cbnz    w0, snd_tone_err
    subs    w21, w21, #1
    b.ne    1b
    mov     w0, #0
    b       snd_tone_done
snd_tone_err:
    bl      snd_pwm_center_restart  // tentar recuperar
    mov     w0, #1
snd_tone_done:
    ldp     x25, x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// sound_beep: w0=frequencia Hz, w1=duracao ms.
// Limites impostos: 30..10000 Hz, 10..2000 ms.
// Devolve w0=0 ok, 1 erro (init ou FIFO).
// ------------------------------------------------------------
sound_beep:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    cmp     w19, #30
    b.ge    1f
    mov     w19, #30
1:  mov     w0, #10000
    cmp     w19, w0
    b.le    2f
    mov     w19, w0
2:  cmp     w20, #10
    b.ge    3f
    mov     w20, #10
3:  mov     w0, #2000
    cmp     w20, w0
    b.le    4f
    mov     w20, w0
4:  bl      snd_engine_busy         // musica a tocar? nao interromper
    cbnz    w0, 6f
    bl      snd_ensure_init
    cbnz    w0, 5f
    mov     w0, w19
    mov     w1, w20
    bl      snd_tone
    b       5f
6:  mov     w0, #0                  // ignorado (motor ocupado)
5:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// sound_click: clique curto para a GUI (1568 Hz, 22 ms +
// cauda de 5 ms). Bloqueia ~27 ms: chamar so num clique
// real, nunca em movimento/hover do cursor.
// Devolve w0=0 ok, 1 erro.
// ------------------------------------------------------------
sound_click:
    mov     w0, #1568
    mov     w1, #22
    b       sound_beep

// ------------------------------------------------------------
// sound_startup: melodia de arranque Do5 Mi5 Sol5 Do6
// (523/659/784/1047 Hz), ~0,6 s no total, bloqueante.
// Para na primeira nota que falhar. w0=0 ok, 1 erro.
// ------------------------------------------------------------
sound_startup:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x19, snd_startup_notes
    add     x19, x19, :lo12:snd_startup_notes
    mov     w20, #4                 // numero de notas
1:  ldrh    w0, [x19], #2           // frequencia
    ldrh    w1, [x19], #2           // duracao ms
    bl      sound_beep
    cbnz    w0, 3f
    subs    w20, w20, #1
    b.eq    2f
    mov     x0, #30                 // pausa entre notas
    bl      snd_delay_ms
    b       1b
2:  mov     w0, #0
3:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// sound_status_print: estado e registos na consola
// (print_string/putc/print_dec/print_hex de boot.S).
// Nao inicializa nada: so le.
// ------------------------------------------------------------
sound_status_print:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, snd_msg_title
    add     x0, x0, :lo12:snd_msg_title
    bl      print_string
    adrp    x0, snd_ready
    add     x0, x0, :lo12:snd_ready
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, snd_msg_on
    add     x0, x0, :lo12:snd_msg_on
    b       2f
1:  adrp    x0, snd_msg_off
    add     x0, x0, :lo12:snd_msg_off
2:  bl      print_string
    // Guardar registos antes de imprimir (print_* mexe em
    // x0-x3 e registos caller-saved)
    movz    x0, #(SND_CM_PWMCTL & 0xFFFF)
    movk    x0, #((SND_CM_PWMCTL >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_CM_PWMCTL >> 32) & 0xFFFF), lsl #32
    ldr     w19, [x0]
    movz    x0, #(SND_CM_PWMDIV & 0xFFFF)
    movk    x0, #((SND_CM_PWMDIV >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_CM_PWMDIV >> 32) & 0xFFFF), lsl #32
    ldr     w20, [x0]
    movz    x0, #(SND_PWM_BASE & 0xFFFF)
    movk    x0, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w21, [x0, #0x00]        // CTL
    ldr     w22, [x0, #0x04]        // STA
    adrp    x0, snd_msg_cmctl
    add     x0, x0, :lo12:snd_msg_cmctl
    bl      print_string
    mov     x0, x19
    bl      print_hex
    adrp    x0, snd_msg_cmdiv
    add     x0, x0, :lo12:snd_msg_cmdiv
    bl      print_string
    mov     x0, x20
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
    adrp    x0, snd_msg_ctl
    add     x0, x0, :lo12:snd_msg_ctl
    bl      print_string
    mov     x0, x21
    bl      print_hex
    adrp    x0, snd_msg_sta
    add     x0, x0, :lo12:snd_msg_sta
    bl      print_string
    mov     x0, x22
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
    movz    x0, #(SND_PWM_BASE & 0xFFFF)
    movk    x0, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w19, [x0, #0x10]        // RNG1
    ldr     w20, [x0, #0x20]        // RNG2
    adrp    x0, snd_msg_rng1
    add     x0, x0, :lo12:snd_msg_rng1
    bl      print_string
    mov     x0, x19
    bl      print_dec
    adrp    x0, snd_msg_rng2
    add     x0, x0, :lo12:snd_msg_rng2
    bl      print_string
    mov     x0, x20
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// Dados
// ------------------------------------------------------------
.section .rodata,"a",@progbits
// Seno de 64 pontos, amplitude 70 (desvio ao centro 100)
snd_sine_table:
    .byte 0, 7, 14, 20, 27, 33, 39, 44
    .byte 49, 54, 58, 62, 65, 67, 69, 70
    .byte 70, 70, 69, 67, 65, 62, 58, 54
    .byte 49, 44, 39, 33, 27, 20, 14, 7
    .byte 0, -7, -14, -20, -27, -33, -39, -44
    .byte -49, -54, -58, -62, -65, -67, -69, -70
    .byte -70, -70, -69, -67, -65, -62, -58, -54
    .byte -49, -44, -39, -33, -27, -20, -14, -7
// Notas de arranque: pares (frequencia Hz, duracao ms)
snd_startup_notes:
    .hword 523, 110
    .hword 659, 110
    .hword 784, 110
    .hword 1047, 200
snd_msg_title:
    .asciz "som: PWM GPIO40/41 ALT0 (jack), 48 kHz, oscilador 19,2 MHz/2, RNG 200\n"
snd_msg_on:
    .asciz "  estado: inicializado\n"
snd_msg_off:
    .asciz "  estado: nao inicializado (beep/som inicializa)\n"
snd_msg_cmctl:
    .asciz "  CM_PWMCTL=0x"
snd_msg_cmdiv:
    .asciz " CM_PWMDIV=0x"
snd_msg_ctl:
    .asciz "  PWM CTL=0x"
snd_msg_sta:
    .asciz " STA=0x"
snd_msg_rng1:
    .asciz "  RNG1="
snd_msg_rng2:
    .asciz " RNG2="

.section .bss,"aw",@nobits
.align 2
snd_ready:  .word 0

.section .text,"ax",@progbits

// ============================================================
// Motor de audio nao-bloqueante (v0.6, frente media):
// volume, vozes sintetizadas com envelope e stream PCM,
// bombeados por sound_audio_tick() sem bloquear a GUI.
//
// Modelo: o tick escreve na FIFO do PWM apenas enquanto ela
// nao esta cheia (try-write). A FIFO tem 16 palavras = 8
// amostras stereo a 48 kHz, ou seja ~167 us de audio. Logo
// o tick TEM de ser chamado com muita frequencia (cada
// iteracao do loop da GUI e o ideal; media_tick faz isso).
// Se for chamado so 1x/s, a FIFO esvazia e o RPTL repete a
// ultima palavra: ouve-se um zumbido/intervalos. O ritmo das
// amostras e dado pelo hardware (dreno da FIFO a 48 kHz),
// nao pelo tick: sem deriva de pitch.
//
// API nova:
//   sound_set_volume   w0=0..100 (clamp); sound_get_volume->w0
//   sound_note_freq    w0=nota MIDI 0..127 -> w0=Hz (inteiro)
//   sound_voice_on     w0=nota w1=velocity 0..127
//                      w2=onda 0=seno 1=quadrada suave 2=triangulo
//                      -> w0=slot 0..3 ou -1 (4 vozes ocupadas;
//                      rouba a voz em release mais antiga se houver)
//   sound_voice_off    w0=nota (release de todas com essa nota)
//   sound_voices_off   release imediato de todas
//   sound_pcm_start    x0=buffer w1=frames w2=taxa Hz
//                      w3=bits (8 ou 16) w4=canais (1 ou 2, mistura
//                      para mono) -> w0=0 ok, 1 erro de parametros
//                      Reamostra para 48 kHz por acumulador de
//                      fase 16.16 (sem interpolacao: aliasing
//                      audivel em taxas baixas, documentado).
//   sound_pcm_stop / sound_pcm_active->w0 / sound_pcm_pos->w0
//                      (frames da fonte ja consumidos) /
//                      sound_pcm_total->w0
//   sound_audio_tick   bombeia FIFO; -> w0=1 se ainda ha audio
//   sound_audio_stop   para PCM+vozes, cauda de centro
//   sound_pcm_play     como start mas bloqueante ate ao fim
//                      (timeout = duracao + 2 s); p/ shell/testes
//
// sound_beep/sound_click durante reproducao: ignorados
// (devolvem 0 sem tocar) para o clique da GUI nao matar a
// musica; o beep isolado mantem o comportamento antigo.
// Volume aplica-se a beep, vozes e PCM. Default 80.
// ============================================================

.equ SND_VOICES, 4
.equ SND_VSIZE, 32               // bytes por voz
// voz: +0 phase u32, +4 inc u32, +8 env u32 (0..65535),
//      +12 amp u32 (desvio max), +16 estado (0 off,1 on,2 rel),
//      +20 nota, +24 onda, +28 idade (p/ roubo)

sound_set_volume:
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, #100
    b.le    2f
    mov     w0, #100
2:  adrp    x1, snd_volume
    add     x1, x1, :lo12:snd_volume
    str     w0, [x1]
    ret

sound_get_volume:
    adrp    x0, snd_volume
    add     x0, x0, :lo12:snd_volume
    ldr     w0, [x0]
    ret

// snd_note_inc: w0=nota -> w0=incremento de fase 32b a 48kHz
snd_note_inc:
    and     w0, w0, #127
    adrp    x1, snd_note_freq256
    add     x1, x1, :lo12:snd_note_freq256
    ldr     w0, [x1, w0, uxtw #2]   // Hz*256
    uxtw    x0, w0
    lsl     x0, x0, #24             // Hz*256 * 2^24 = Hz * 2^32
    mov     x1, #48000
    udiv    x0, x0, x1
    ret                             // w0 = inc

sound_note_freq:
    and     w0, w0, #127
    adrp    x1, snd_note_freq256
    add     x1, x1, :lo12:snd_note_freq256
    ldr     w0, [x1, w0, uxtw #2]
    add     w0, w0, #128
    lsr     w0, w0, #8
    ret

// snd_any_voice: -> w0=1 se alguma voz ativa (on ou release)
snd_any_voice:
    adrp    x1, snd_voices
    add     x1, x1, :lo12:snd_voices
    mov     w2, #SND_VOICES
1:  ldr     w0, [x1, #16]
    cbnz    w0, 2f
    add     x1, x1, #SND_VSIZE
    subs    w2, w2, #1
    b.ne    1b
    mov     w0, #0
    ret
2:  mov     w0, #1
    ret

// snd_engine_busy: -> w0=1 se PCM ou vozes a tocar
snd_engine_busy:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, snd_pcm_active
    add     x0, x0, :lo12:snd_pcm_active
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, snd_pcm_paused
    add     x0, x0, :lo12:snd_pcm_paused
    ldr     w0, [x0]
    cbz     w0, 1f
2:
    bl      snd_any_voice
    ldp     x29, x30, [sp], #16
    ret
1:  mov     w0, #1
    ldp     x29, x30, [sp], #16
    ret

sound_voice_on:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                 // nota
    mov     w20, w1                 // velocity
    mov     w21, w2                 // onda
    bl      snd_ensure_init
    cbnz    w0, voice_on_fail
    cmp     w20, #1
    b.ge    1f
    mov     w20, #1
1:  cmp     w20, #127
    b.le    2f
    mov     w20, #127
2:  // procurar slot livre; senao voz em release; senao a mais velha
    adrp    x22, snd_voices
    add     x22, x22, :lo12:snd_voices
    mov     w0, #0                  // indice
    mov     w1, #-1                 // candidato release
    mov     w2, #-1                 // candidato roubo
    mov     w3, #0                  // maior idade vista
voice_on_scan:
    cmp     w0, #SND_VOICES
    b.ge    voice_on_pick
    mov     w4, #SND_VSIZE
    mul     w4, w0, w4
    add     x5, x22, x4
    ldr     w6, [x5, #16]           // estado
    cbz     w6, voice_on_use        // livre: w0 = slot
    cmp     w6, #2
    b.ne    3f
    cmp     w1, #0
    b.ge    3f
    mov     w1, w0
3:  ldr     w6, [x5, #28]           // idade
    cmp     w6, w3
    b.le    4f
    mov     w3, w6
    mov     w2, w0
4:  add     w0, w0, #1
    b       voice_on_scan
voice_on_pick:
    cmp     w1, #0
    b.ge    5f
    mov     w0, w2                  // roubar a mais velha
    b       voice_on_use
5:  mov     w0, w1
voice_on_use:
    mov     w22, w0                 // slot
    mov     w4, #SND_VSIZE
    mul     w4, w0, w4
    adrp    x5, snd_voices
    add     x5, x5, :lo12:snd_voices
    add     x5, x5, x4              // voz
    str     wzr, [x5, #0]           // phase=0
    mov     w0, w19
    str     x5, [sp, #40]
    bl      snd_note_inc
    ldr     x5, [sp, #40]
    str     w0, [x5, #4]             // inc
    str     wzr, [x5, #8]           // env=0 (ataque)
    mov     w0, #62                 // amp max por voz (4 vozes
    mul     w0, w0, w20             //  somam e sao clampadas)
    mov     w1, #127
    udiv    w0, w0, w1
    str     w0, [x5, #12]
    mov     w0, #1
    str     w0, [x5, #16]           // estado=on
    str     w19, [x5, #20]
    str     w21, [x5, #24]
    adrp    x0, snd_voice_age
    add     x0, x0, :lo12:snd_voice_age
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    str     w1, [x5, #28]
    mov     w0, w22
    b       voice_on_done
voice_on_fail:
    mov     w0, #-1
voice_on_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

sound_voice_off:
    adrp    x1, snd_voices
    add     x1, x1, :lo12:snd_voices
    mov     w2, #SND_VOICES
1:  ldr     w3, [x1, #16]
    cmp     w3, #1
    b.ne    2f
    ldr     w3, [x1, #20]
    cmp     w3, w0
    b.ne    2f
    mov     w3, #2
    str     w3, [x1, #16]           // release
2:  add     x1, x1, #SND_VSIZE
    subs    w2, w2, #1
    b.ne    1b
    ret

sound_voices_off:
    adrp    x1, snd_voices
    add     x1, x1, :lo12:snd_voices
    mov     w2, #SND_VOICES
1:  ldr     w3, [x1, #16]
    cbz     w3, 2f
    mov     w3, #2
    str     w3, [x1, #16]
2:  add     x1, x1, #SND_VSIZE
    subs    w2, w2, #1
    b.ne    1b
    ret

sound_pcm_start:
    stp     x19, x30, [sp, #-16]!
    // validar: buf!=0 frames>0 4000<=taxa<=96000 bits 8/16 canais 1/2
    cbz     x0, pcm_start_bad
    cbz     w1, pcm_start_bad
    mov     w5, #4000
    cmp     w2, w5
    b.lt    pcm_start_bad
    movz    w5, #30464
    movk    w5, #1, lsl #16
    cmp     w2, w5
    b.gt    pcm_start_bad
    cmp     w3, #8
    b.eq    1f
    cmp     w3, #16
    b.ne    pcm_start_bad
1:  cmp     w4, #1
    b.lt    pcm_start_bad
    cmp     w4, #2
    b.gt    pcm_start_bad
    mov     x19, x0
    adrp    x0, snd_pcm_buf
    add     x0, x0, :lo12:snd_pcm_buf
    str     x19, [x0]
    adrp    x0, snd_pcm_frames
    add     x0, x0, :lo12:snd_pcm_frames
    str     w1, [x0]
    adrp    x0, snd_pcm_rate
    add     x0, x0, :lo12:snd_pcm_rate
    str     w2, [x0]
    adrp    x0, snd_pcm_bits
    add     x0, x0, :lo12:snd_pcm_bits
    str     w3, [x0]
    adrp    x0, snd_pcm_ch
    add     x0, x0, :lo12:snd_pcm_ch
    str     w4, [x0]
    // passo 16.16 = taxa*65536/48000
    uxtw    x0, w2
    lsl     x0, x0, #16
    mov     x1, #48000
    udiv    x0, x0, x1
    adrp    x1, snd_pcm_step
    add     x1, x1, :lo12:snd_pcm_step
    str     x0, [x1]
    adrp    x0, snd_pcm_pos
    add     x0, x0, :lo12:snd_pcm_pos
    str     xzr, [x0]
    bl      snd_ensure_init
    cbnz    w0, pcm_start_bad
    adrp    x0, snd_pcm_active
    add     x0, x0, :lo12:snd_pcm_active
    mov     w1, #1
    str     w1, [x0]
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret
pcm_start_bad:
    mov     w0, #1
    ldp     x19, x30, [sp], #16
    ret

sound_pcm_stop:
    adrp    x0, snd_pcm_active
    add     x0, x0, :lo12:snd_pcm_active
    str     wzr, [x0]
    ret

sound_pcm_active:
    adrp    x0, snd_pcm_active
    add     x0, x0, :lo12:snd_pcm_active
    ldr     w0, [x0]
    ret

sound_pcm_pos:
    adrp    x0, snd_pcm_pos
    add     x0, x0, :lo12:snd_pcm_pos
    ldr     x0, [x0]
    lsr     x0, x0, #16
    ret                             // w0 = frames consumidos

sound_pcm_total:
    adrp    x0, snd_pcm_frames
    add     x0, x0, :lo12:snd_pcm_frames
    ldr     w0, [x0]
    ret

sound_audio_stop:
    stp     x29, x30, [sp, #-16]!
    bl      sound_pcm_stop
    bl      sound_voices_off
    adrp    x0, snd_tail
    add     x0, x0, :lo12:snd_tail
    mov     w1, #240                // 5 ms de centro no fim
    str     w1, [x0]
    ldp     x29, x30, [sp], #16
    ret

// snd_fifo_try_write: w0=amostra; w0=0 escreveu, 1 cheia
snd_fifo_try_write:
    movz    x1, #(SND_PWM_BASE & 0xFFFF)
    movk    x1, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w2, [x1, #0x04]         // STA
    tst     w2, #1                  // FULL1
    b.ne    1f
    str     w0, [x1, #0x18]         // FIF1
    mov     w0, #0
    ret
1:  mov     w0, #1
    ret

// snd_mix_sample: -> w0 = duty 5..195 (100=centro), avanca
// PCM e vozes uma amostra. Assume que ha algo a tocar ou cauda.
snd_mix_sample:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     w19, #0                 // desvio acumulado
    // --- PCM ---
    adrp    x0, snd_pcm_active
    add     x0, x0, :lo12:snd_pcm_active
    ldr     w0, [x0]
    cbz     w0, mix_voices
    adrp    x0, snd_pcm_pos
    add     x0, x0, :lo12:snd_pcm_pos
    ldr     x20, [x0]               // pos 16.16
    lsr     x21, x20, #16           // frame
    adrp    x0, snd_pcm_frames
    add     x0, x0, :lo12:snd_pcm_frames
    ldr     w0, [x0]
    cmp     x21, x0
    b.ge    mix_pcm_end
    adrp    x0, snd_pcm_buf
    add     x0, x0, :lo12:snd_pcm_buf
    ldr     x22, [x0]
    adrp    x0, snd_pcm_ch
    add     x0, x0, :lo12:snd_pcm_ch
    ldr     w23, [x0]
    adrp    x0, snd_pcm_bits
    add     x0, x0, :lo12:snd_pcm_bits
    ldr     w24, [x0]
    // offset do frame: frame * canais * bytes
    mul     x0, x21, x23
    cmp     w24, #16
    b.ne    1f
    lsl     x0, x0, #1
1:  add     x22, x22, x0
    mov     w0, #0                  // soma canais (escala 16-bit)
    mov     w1, #0                  // canal
mix_pcm_ch:
    cmp     w1, w23
    b.ge    mix_pcm_avg
    cmp     w24, #16
    b.ne    2f
    ldrsh   w2, [x22, x1, lsl #1]
    b       3f
2:  ldrb    w2, [x22, x1]           // 8-bit sem sinal, centro 128
    sub     w2, w2, #128
    lsl     w2, w2, #8
3:  add     w0, w0, w2
    add     w1, w1, #1
    b       mix_pcm_ch
mix_pcm_avg:
    cmp     w23, #2
    b.ne    4f
    asr     w0, w0, #1
4:  mov     w1, #70                 // desvio = amostra*70/32768
    mul     w0, w0, w1
    asr     w0, w0, #15
    add     w19, w19, w0
    adrp    x0, snd_pcm_step
    add     x0, x0, :lo12:snd_pcm_step
    ldr     x0, [x0]
    add     x20, x20, x0
    adrp    x0, snd_pcm_pos
    add     x0, x0, :lo12:snd_pcm_pos
    str     x20, [x0]
    b       mix_voices
mix_pcm_end:
    adrp    x0, snd_pcm_active
    add     x0, x0, :lo12:snd_pcm_active
    str     wzr, [x0]
    adrp    x0, snd_tail
    add     x0, x0, :lo12:snd_tail
    mov     w1, #240
    str     w1, [x0]
    // --- vozes ---
mix_voices:
    adrp    x20, snd_voices
    add     x20, x20, :lo12:snd_voices
    mov     w21, #SND_VOICES
mix_voice_loop:
    ldr     w22, [x20, #16]         // estado
    cbz     w22, mix_voice_next
    ldr     w23, [x20, #0]          // phase
    ldr     w24, [x20, #24]         // onda
    cmp     w24, #1
    b.eq    mix_wave_square
    cmp     w24, #2
    b.eq    mix_wave_tri
    lsr     w0, w23, #26            // seno: indice 0..63
    adrp    x1, snd_sine_table
    add     x1, x1, :lo12:snd_sine_table
    ldrsb   w0, [x1, x0]            // -70..70
    b       mix_wave_done
mix_wave_square:
    tst     w23, #0x80000000
    b.ne    1f
    mov     w0, #45
    b       2f
1:  mov     w0, #-45
2:  b       mix_wave_done
mix_wave_tri:
    lsr     w0, w23, #24            // 0..255
    cmp     w0, #128
    b.ge    1f
    lsl     w0, w0, #1              // 0..254
    sub     w0, w0, #127
    b       2f
1:  sub     w0, w0, #128
    lsl     w0, w0, #1
    mov     w1, #127
    sub     w0, w1, w0
2:  mov     w1, #70
    mul     w0, w0, w1
    mov     w1, #127
    sdiv    w0, w0, w1              // -70..70
mix_wave_done:
    // desvio = onda * amp/70 * env/65535
    ldr     w1, [x20, #12]          // amp
    mul     w0, w0, w1
    mov     w1, #70
    sdiv    w0, w0, w1
    ldr     w1, [x20, #8]           // env
    mul     x0, x0, x1
    asr     x0, x0, #16
    add     w19, w19, w0
    // avancar fase
    ldr     w0, [x20, #4]
    add     w23, w23, w0
    str     w23, [x20, #0]
    // envelope
    ldr     w0, [x20, #8]
    cmp     w22, #2
    b.eq    mix_env_rel
    // ataque rapido ate 65535, depois decay lento p/ sustain
    mov     w1, #60000
    cmp     w0, w1
    b.ge    1f
    add     w0, w0, #4096
    mov     w1, #65535
    cmp     w0, w1
    b.le    2f
    mov     w0, w1
    b       2f
1:  mov     w1, #36000              // sustain
    cmp     w0, w1
    b.le    2f
    sub     w0, w0, #2
2:  str     w0, [x20, #8]
    b       mix_voice_next
mix_env_rel:
    subs    w0, w0, #96             // release ~14 ms
    b.gt    3f
    str     wzr, [x20, #8]
    str     wzr, [x20, #16]         // off
    // se era a ultima coisa a tocar, cauda de centro
    str     x20, [sp, #56]
    str     w21, [sp, #52]
    bl      snd_engine_busy
    ldr     x20, [sp, #56]
    ldr     w21, [sp, #52]
    cbnz    w0, mix_voice_next
    adrp    x0, snd_tail
    add     x0, x0, :lo12:snd_tail
    mov     w1, #240
    str     w1, [x0]
    b       mix_voice_next
3:  str     w0, [x20, #8]
mix_voice_next:
    add     x20, x20, #SND_VSIZE
    subs    w21, w21, #1
    b.ne    mix_voice_loop
    // clamp + volume + centro
    cmp     w19, #95
    b.le    1f
    mov     w19, #95
1:  cmp     w19, #-95
    b.ge    2f
    mov     w19, #-95
2:  adrp    x0, snd_volume
    add     x0, x0, :lo12:snd_volume
    ldr     w0, [x0]
    mul     w19, w19, w0
    mov     w0, #100
    sdiv    w19, w19, w0
    add     w0, w19, #SND_CENTER
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// sound_audio_tick: enche a FIFO enquanto houver espaco.
// -> w0=1 se ainda ha audio (ou cauda), 0 se silencio total.
sound_audio_tick:
    stp     x19, x30, [sp, #-16]!
    bl      snd_engine_busy
    mov     w19, w0
    adrp    x0, snd_tail
    add     x0, x0, :lo12:snd_tail
    ldr     w0, [x0]
    orr     w19, w19, w0            // ativo ou cauda pendente
    cbz     w19, audio_tick_idle
    adrp    x0, snd_ready
    add     x0, x0, :lo12:snd_ready
    ldr     w0, [x0]
    cbz     w0, audio_tick_idle     // sem init: nada a fazer
audio_tick_loop:
    // ha espaco? (STA FULL) - verificar antes de misturar
    movz    x0, #(SND_PWM_BASE & 0xFFFF)
    movk    x0, #((SND_PWM_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((SND_PWM_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w0, [x0, #0x04]
    tst     w0, #1
    b.ne    audio_tick_done         // cheia: voltar ja
    bl      snd_engine_busy
    cbnz    w0, 1f
    adrp    x0, snd_tail
    add     x0, x0, :lo12:snd_tail
    ldr     w1, [x0]
    cbz     w1, audio_tick_done
    sub     w1, w1, #1
    str     w1, [x0]
    mov     w0, #SND_CENTER
    b       2f
1:  bl      snd_mix_sample
2:  mov     w19, w0
    bl      snd_fifo_try_write      // esquerdo
    cbnz    w0, audio_tick_done     // encheu entre verificacao e escrita:
                                    // amostra perdida (raro, 1 amostra)
    mov     w0, w19
    bl      snd_fifo_write          // direito: espera curta (<=1 amostra)
    cbnz    w0, audio_tick_done
    b       audio_tick_loop
audio_tick_done:
    bl      snd_engine_busy
    cbnz    w0, 1f
    adrp    x0, snd_tail
    add     x0, x0, :lo12:snd_tail
    ldr     w0, [x0]
    cbz     w0, audio_tick_idle
1:  mov     w0, #1
    ldp     x19, x30, [sp], #16
    ret
audio_tick_idle:
    mov     w0, #0
    ldp     x19, x30, [sp], #16
    ret

// sound_pcm_play: bloqueante (shell/testes). Mesmos args do start.
sound_pcm_play:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w1                 // frames
    mov     w20, w2                 // taxa
    bl      sound_pcm_start
    cbnz    w0, pcm_play_done
    // timeout: duracao + 2 s em ticks do contador generico
    mrs     x0, cntfrq_el0
    uxtw    x1, w19
    mul     x0, x0, x1
    uxtw    x1, w20
    udiv    x0, x0, x1
    mrs     x1, cntfrq_el0
    lsl     x1, x1, #1
    add     x0, x0, x1
    mrs     x1, cntpct_el0
    add     x19, x0, x1             // prazo
pcm_play_loop:
    bl      sound_audio_tick
    cbz     w0, pcm_play_ok
    mrs     x0, cntpct_el0
    cmp     x0, x19
    b.lt    pcm_play_loop
    bl      sound_audio_stop
    mov     w0, #1
    b       pcm_play_done
pcm_play_ok:
    mov     w0, #0
pcm_play_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

.section .rodata,"a",@progbits
.align 2
// Frequencia de cada nota MIDI * 256 (A4=440 Hz)
snd_note_freq256:
    .word 2093,2217,2349,2489,2637,2794
    .word 2960,3136,3322,3520,3729,3951
    .word 4186,4435,4699,4978,5274,5588
    .word 5920,6272,6645,7040,7459,7902
    .word 8372,8870,9397,9956,10548,11175
    .word 11840,12544,13290,14080,14917,15804
    .word 16744,17740,18795,19912,21096,22351
    .word 23680,25088,26580,28160,29834,31609
    .word 33488,35479,37589,39824,42192,44701
    .word 47359,50175,53159,56320,59669,63217
    .word 66976,70959,75178,79649,84385,89402
    .word 94719,100351,106318,112640,119338,126434
    .word 133952,141918,150356,159297,168769,178805
    .word 189437,200702,212636,225280,238676,252868
    .word 267905,283835,300713,318594,337539,357610
    .word 378874,401403,425272,450560,477352,505737
    .word 535809,567670,601425,637188,675077,715219
    .word 757749,802807,850544,901120,954703,1011473
    .word 1071618,1135340,1202851,1274376,1350154,1430439
    .word 1515497,1605613,1701088,1802240,1909407,2022946
    .word 2143237,2270680,2405702,2548752,2700309,2860878
    .word 3030994,3211227

.section .data,"aw",@progbits
.align 2
snd_volume:     .word 80

.section .bss,"aw",@nobits
.align 3
snd_voices:     .space SND_VOICES*SND_VSIZE
snd_voice_age:  .word 0
snd_tail:       .word 0
snd_pcm_active: .word 0
snd_pcm_paused: .word 0
snd_pcm_frames: .word 0
snd_pcm_rate:   .word 0
snd_pcm_bits:   .word 0
snd_pcm_ch:     .word 0
.align 3
snd_pcm_buf:    .quad 0
snd_pcm_pos:    .quad 0
snd_pcm_step:   .quad 0

.section .text,"ax",@progbits

// ---------- pausa/seek PCM (v0.6, apps de musica) ----------
sound_pcm_pause:                    // w0=1 pausa, 0 retoma
    adrp    x1, snd_pcm_paused
    add     x1, x1, :lo12:snd_pcm_paused
    str     w0, [x1]
    ret
sound_pcm_paused:
    adrp    x0, snd_pcm_paused
    add     x0, x0, :lo12:snd_pcm_paused
    ldr     w0, [x0]
    ret
sound_pcm_seek:                     // w0=frame destino
    adrp    x1, snd_pcm_frames
    add     x1, x1, :lo12:snd_pcm_frames
    ldr     w1, [x1]
    cmp     w0, w1
    b.le    1f
    mov     w0, w1
1:  uxtw    x0, w0
    lsl     x0, x0, #16
    adrp    x1, snd_pcm_pos
    add     x1, x1, :lo12:snd_pcm_pos
    str     x0, [x1]
    ret
