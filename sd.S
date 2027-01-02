.section .text,"ax",@progbits
// ============================================================
// Driver do microSD, polling, sem DMA (v0.12, frente E).
// API consumida pelo fs.S (inalterada): sd_init,
// sd_read_blocks, sd_write_blocks, sd_flush, sd_ready,
// sd_card_sectors/sd_csd (estes dois vivem no fs.S).
//
// Pi 3: microSD no SDHOST (0x3F202000, GPIO48-53 ALT0), o
// desenho oficial do DT. O Arasan (0x3F300000, GPIO34-39
// ALT3) fica livre para o Wi-Fi SDIO: este driver nao toca
// nesses pinos nem nesse controlador, e sd_init ja nao mata
// o Wi-Fi. SDHOST so faz cartao SD (sem SDIO): chega.
// Pi 4: microSD no EMMC2 (0xFE340000), corpo Arasan/SDHCI
// de sempre, inalterado; o Arasan do Wi-Fi e outro bloco
// (0xFE300000) e tambem nao e tocado aqui.
// Pi 5: sem driver SD (SDHCI BCM2712 por fazer): sd_init/
// read/write devolvem erro sem tocar em MMIO. Erro honesto,
// nunca fingir cartao. Ver docs/WIFI.md e docs/PLACAS.md.
//
// Todas as esperas tem timeout: nunca bloqueia para sempre.
// Nada disto foi provado em hardware real ainda; QEMU
// raspi3b modela o SDHOST (o cartao -drive if=sd esta la,
// nao no Arasan), o que prova a logica, nao os tempos
// eletricos nem a FIFO real sob carga.
// ============================================================

// EMMC_BASE/PIOS_BOARD_ASM vem do boot.S conforme a placa
// (.include nao passa pelo pre-processador): Pi3 Arasan
// 0x3F300000 (Wi-Fi; so sd_set_clock_div o usa, ver abaixo),
// Pi4 EMMC2 0xFE340000 (cartao), Pi5 0x107C0FF000 (sem uso).
// offsets SDHCI: ARG2 00 BLKSIZECNT 04 ARG1 08 CMDTM 0C
// RESP0 10 DATA 20 STATUS 24 CONTROL0 28 CONTROL1 2C
// INTERRUPT 30 IRPT_MASK 34 IRPT_EN 38 CONTROL2 3C
// offsets SDHOST: SDCMD 00 SDARG 04 SDTOUT 08 SDCDIV 0C
// SDRSP0-3 10-1C SDHSTS 20 SDVDD 30 SDEDM 34 SDHCFG 38
// SDHBCT 3C SDDATA 40 SDHBLC 50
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
.ifndef EMMC_BASE
.if PIOS_BOARD_ASM == 4
.equ EMMC_BASE, 0xFE340000
.elseif PIOS_BOARD_ASM == 5
.equ EMMC_BASE, 0x107C0FF000
.else
.equ EMMC_BASE, 0x3F300000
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

.if PIOS_BOARD_ASM == 3
.equ SDHOST_BASE, 0x3F202000
.endif

.equ SD_TIMEOUT, 2000000

// delay_ms: x0 = milissegundos (aprox., via contador generico)
delay_ms:
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    udiv    x1, x1, x2
    mul     x0, x0, x1
    mrs     x1, cntpct_el0
    add     x0, x0, x1
1:  mrs     x1, cntpct_el0
    cmp     x1, x0
    b.lt    1b
    ret

uptime_seconds:
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    udiv    x0, x0, x1
    ret

// sd_set_clock_div: relogio do controlador SDHCI em
// EMMC_BASE. w0 = campo divisor (divisor real = 2*campo,
// campo 0 = divisor 1). Base ~41.67MHz: campo 64 -> ~325kHz,
// campo 1 -> ~20.8MHz.
// ATENCAO ao nome historico: no Pi 3 isto ja NAO e o relogio
// do cartao (cartao = SDHOST, sdhost_set_clock); e o relogio
// do Arasan do Wi-Fi, que o wifi_probe (net.S) programa por
// aqui. Nao "corrigir" para SDHOST ou o Wi-Fi fica sem
// relogio. No Pi 4 EMMC_BASE e o EMMC2 do cartao (o relogio
// do Arasan do Wi-Fi do Pi 4 e trabalho da frente do Wi-Fi,
// docs/WIFI.md). No Pi 5 devolve erro sem
// tocar em MMIO.
sd_set_clock_div:
.if PIOS_BOARD_ASM == 5
    mov     w0, #1                  // Pi 5: sem driver SD
    ret
.else
    movz    x1, #(EMMC_BASE & 0xFFFF)
    movk    x1, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w2, [x1, #0x2C]         // CONTROL1
    bic     w2, w2, #4              // CLK_EN off
    str     w2, [x1, #0x2C]
    bic     w2, w2, #0xFF00
    bic     w2, w2, #0xC0
    orr     w2, w2, w0, lsl #8
    orr     w2, w2, #1              // CLK_INTLEN
    movz    w3, #0
    movk    w3, #14, lsl #16
    orr     w2, w2, w3              // timeout maximo
    str     w2, [x1, #0x2C]
    movz    x3, #33920
    movk    x3, #30, lsl #16
1:  ldr     w2, [x1, #0x2C]
    tst     w2, #2                  // CLK_STABLE
    b.ne    2f
    subs    x3, x3, #1
    b.ne    1b
    mov     w0, #1
    ret
2:  orr     w2, w2, #4              // CLK_EN
    str     w2, [x1, #0x2C]
    mov     w0, #0
    ret
.endif

// sd_send_cmd: w0=indice w1=arg w2=tipo resposta (0 nenhuma,
// 1=136bit, 2=48bit, 3=48bit+busy) w3=flags extra estilo
// CMDTM (bit21 dados, bit5 multi, bit4 leitura, bit2
// auto-CMD12, bit1 block-count). Devolve w0=0 ok, !=0 erro.
// Resposta em sd_resp[0..3], sempre no formato historico do
// Arasan (R2: resp0=CSD[39:8] resp1=CSD[71:40]
// resp2=CSD[103:72] resp3=CSD[127:104]); o backend SDHOST
// converte os SDRSP para este formato, para a leitura do
// CSD/sd_card_sectors ser a mesma nas duas placas.
// Despacho por placa de compilacao: Pi3 SDHOST, Pi4 EMMC2,
// Pi5 erro sem MMIO.
sd_send_cmd:
.if PIOS_BOARD_ASM == 3
    b       sdhost_send_cmd
.elseif PIOS_BOARD_ASM == 5
    mov     w0, #12                 // Pi 5: sem driver SD
    ret
.else
    b       emmc_send_cmd
.endif

.if PIOS_BOARD_ASM == 4
// emmc_send_cmd: corpo Arasan/SDHCI de sempre, so Pi 4
// (EMMC2). No Pi 3 nem compila: o Arasan e do Wi-Fi.
emmc_send_cmd:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    // esperar CMD/DAT inhibit limpar
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x24]         // STATUS
    tst     w2, #3
    b.eq    2f
    subs    x1, x1, #1
    b.ne    1b
    mov     w0, #10
    b       sd_cmd_done
2:  // limpar interrupcoes pendentes
    movz    w2, #65535
    movk    w2, #65535, lsl #16
    str     w2, [x0, #0x30]
    str     w20, [x0, #0x08]        // ARG1
    // construir CMDTM
    lsl     w2, w19, #24
    orr     w2, w2, w21, lsl #16
    cbz     w21, 3f
    cmp     w21, #1
    b.eq    3f
    orr     w2, w2, #(1 << 19)      // CRC check (48bit)
    orr     w2, w2, #(1 << 20)      // index check
3:  orr     w2, w2, w22
    str     w2, [x0, #0x0C]         // CMDTM
    movz    x1, #33920
    movk    x1, #30, lsl #16
4:  ldr     w2, [x0, #0x30]         // INTERRUPT
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3                  // erro?
    b.ne    sd_cmd_error
    tst     w2, #1                  // CMD_DONE
    b.ne    5f
    subs    x1, x1, #1
    b.ne    4b
    mov     w0, #11
    b       sd_cmd_done
sd_cmd_error:
    adrp    x1, sd_last_int
    add     x1, x1, :lo12:sd_last_int
    str     w2, [x1]
    str     w2, [x0, #0x30]
    mov     w0, #12
    b       sd_cmd_done
5:  str     w2, [x0, #0x30]         // limpar
    adrp    x1, sd_resp
    add     x1, x1, :lo12:sd_resp
    ldr     w2, [x0, #0x10]
    str     w2, [x1]
    ldr     w2, [x0, #0x14]
    str     w2, [x1, #4]
    ldr     w2, [x0, #0x18]
    str     w2, [x1, #8]
    ldr     w2, [x0, #0x1C]
    str     w2, [x1, #12]
    mov     w0, #0
sd_cmd_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret
.endif

.if PIOS_BOARD_ASM == 3
// ------------------------------------------------------------
// Backend SDHOST (Pi 3). Registos/bits conforme o driver
// bcm2835.c do kernel Linux (SDCMD NEW 0x8000 FAIL 0x4000
// BUSYWAIT 0x800 NO_RESPONSE 0x400 LONG_RESPONSE 0x200
// WRITE 0x80 READ 0x40; SDHSTS erro 0xF8, limpar 0x7F8;
// SDHCFG SLOW 8 WIDE_EXT 4 WIDE_INT 2; SDEDM limiares
// leitura [18:14] escrita [13:9], nivel FIFO [8:4], FSM
// [3:0], FORCE_DATA_MODE bit19).
// Relogio: fonte = core clock. Com enable_uart=1 (config.txt)
// o firmware fixa core_freq=250MHz no Pi 3 (o mesmo pressuposto
// do baud Bluetooth em net.S); freq = 250MHz/(SDCDIV+2).
// Identificacao SDCDIV=623 -> 400kHz; dados SDCDIV=8 ->
// 25MHz (teto default-speed, conservador p/ PIO sem DMA).
// SDHCFG_SLOW_CARD forca este divisor tambem em modo dados
// (sem ele, em dados so contam 3 bits e o relogio disparava).
// Sem enables de IRQ no SDHCFG: polling puro, nenhuma IRQ do
// SDHOST entra no kernel.
// ------------------------------------------------------------

// sdhost_set_clock: w0=SDCDIV. SDTOUT = 500ms em ciclos do
// cartao (como o bcm2835_set_clock do Linux).
sdhost_set_clock:
    movz    x1, #8192
    movk    x1, #16160, lsl #16
    str     w0, [x1, #0x0C]         // SDCDIV
    add     w2, w0, #2
    movz    w3, #45696
    movk    w3, #3814, lsl #16
    udiv    w3, w3, w2              // freq do cartao
    lsr     w3, w3, #1              // 500 ms
    str     w3, [x1, #0x08]         // SDTOUT
    ret

// sdhost_send_cmd: mesmo contrato de sd_send_cmd. Espera so
// a fase de comando/resposta (SDCMD NEW limpa); os dados
// PIO sao de quem chama (sdhost_read/write_blocks, que poe
// SDHBCT/SDHBLC antes). Erro: SDCMD FAIL ou SDHSTS & 0xF8;
// o SDHSTS fica em sd_last_int p/ diagnostico (sdinfo/log).
sdhost_send_cmd:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w19, w0                 // indice
    mov     w20, w1                 // arg
    mov     w21, w2                 // tipo resposta
    mov     w22, w3                 // flags estilo CMDTM
    movz    x23, #8192
    movk    x23, #16160, lsl #16
    movz    x1, #33920
    movk    x1, #30, lsl #16
sdhost_cmd_wait_idle:
    ldr     w2, [x23]               // SDCMD
    tst     w2, #0x8000             // NEW: comando anterior
    b.eq    sdhost_cmd_issue
    subs    x1, x1, #1
    b.ne    sdhost_cmd_wait_idle
    mov     w0, #10
    b       sdhost_cmd_done
sdhost_cmd_issue:
    mov     w2, #0x7F8
    str     w2, [x23, #0x20]        // limpar SDHSTS
    str     w20, [x23, #0x04]       // SDARG
    and     w2, w19, #0x3F
    orr     w2, w2, #0x8000         // NEW
    cmp     w21, #0
    b.ne    1f
    orr     w2, w2, #0x400          // NO_RESPONSE
    b       4f
1:  cmp     w21, #1
    b.ne    2f
    orr     w2, w2, #0x200          // LONG_RESPONSE
    b       4f
2:  cmp     w21, #3
    b.ne    4f
    orr     w2, w2, #0x800          // BUSYWAIT (R1b)
4:  tst     w22, #(1 << 21)         // dados?
    b.eq    5f
    tst     w22, #(1 << 4)          // leitura?
    mov     w3, #0x80               // WRITE_CMD
    b.eq    6f
    mov     w3, #0x40               // READ_CMD
6:  orr     w2, w2, w3
5:  str     w2, [x23]               // SDCMD: arranca
    movz    x1, #33920
    movk    x1, #30, lsl #16
sdhost_cmd_wait_done:
    ldr     w2, [x23]               // SDCMD
    tst     w2, #0x8000
    b.eq    sdhost_cmd_check
    subs    x1, x1, #1
    b.ne    sdhost_cmd_wait_done
    mov     w0, #11
    b       sdhost_cmd_done
sdhost_cmd_check:
    ldr     w3, [x23, #0x20]        // SDHSTS
    tst     w2, #0x4000             // FAIL
    b.ne    sdhost_cmd_error
    tst     w3, #0xF8               // timeouts/CRC/FIFO
    b.ne    sdhost_cmd_error
    adrp    x1, sd_resp
    add     x1, x1, :lo12:sd_resp
    ldr     w2, [x23, #0x10]        // SDRSP0
    str     w2, [x1]
    ldr     w2, [x23, #0x14]
    str     w2, [x1, #4]
    ldr     w2, [x23, #0x18]
    str     w2, [x1, #8]
    ldr     w2, [x23, #0x1C]
    str     w2, [x1, #12]
    cmp     w21, #1
    b.ne    sdhost_cmd_ok
    // R2: SDRSP0-3 = CSD[31:0]/[63:32]/[95:64]/[127:96];
    // converter p/ o formato Arasan de sd_resp (ver acima),
    // senao o CSD/tamanho do cartao sai deslocado 8 bits.
    ldr     w2, [x1]
    ldr     w3, [x1, #4]
    ldr     w4, [x1, #8]
    ldr     w5, [x1, #12]
    lsr     w6, w2, #8
    orr     w6, w6, w3, lsl #24
    str     w6, [x1]
    lsr     w6, w3, #8
    orr     w6, w6, w4, lsl #24
    str     w6, [x1, #4]
    lsr     w6, w4, #8
    orr     w6, w6, w5, lsl #24
    str     w6, [x1, #8]
    lsr     w6, w5, #8
    str     w6, [x1, #12]
sdhost_cmd_ok:
    mov     w0, #0
    b       sdhost_cmd_done
sdhost_cmd_error:
    adrp    x1, sd_last_int
    add     x1, x1, :lo12:sd_last_int
    str     w3, [x1]                // SDHSTS do erro
    mov     w2, #0x7F8
    str     w2, [x23, #0x20]
    mov     w0, #12
sdhost_cmd_done:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// sdhost_wait_fsm: w0=FSM "idle alternativo" (4=READWAIT na
// leitura, 0xA=WRITESTART1 na escrita). Espera a FSM voltar
// a IDENT(0)/DATA(1); no alternativo forca DATA mode, como
// o bcm2835_wait_transfer_complete do Linux. -> w0=0 ok.
sdhost_wait_fsm:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    movz    x2, #8192
    movk    x2, #16160, lsl #16
    movz    x1, #11520           // escrita pode demorar
    movk    x1, #305, lsl #16
sdhost_fsm_loop:                    // (programacao do cartao)
    ldr     w3, [x2, #0x34]         // SDEDM
    and     w4, w3, #0xF            // FSM
    cmp     w4, #1
    b.ls    sdhost_fsm_done         // 0 IDENT, 1 DATA
    cmp     w4, w19
    b.ne    sdhost_fsm_next
    orr     w3, w3, #(1 << 19)      // FORCE_DATA_MODE
    str     w3, [x2, #0x34]
    b       sdhost_fsm_done
sdhost_fsm_next:
    subs    x1, x1, #1
    b.ne    sdhost_fsm_loop
    mov     w0, #1
    b       sdhost_fsm_ret
sdhost_fsm_done:
    ldr     w3, [x2, #0x20]         // SDHSTS
    mov     w4, #0x7F8
    str     w4, [x2, #0x20]         // limpar p/ o proximo
    tst     w3, #0xF8
    b.eq    1f
    adrp    x1, sd_last_int
    add     x1, x1, :lo12:sd_last_int
    str     w3, [x1]
    mov     w0, #1
    b       sdhost_fsm_ret
1:  mov     w0, #0
sdhost_fsm_ret:
    ldp     x19, x30, [sp], #16
    ret

// PIO de um bloco (512 B = 128 words), FIFO de 16 words,
// nivel em SDEDM[8:4], rajadas de 8 words (como o Linux).
// A 25MHz/4-bit uma word chega a cada 320ns e a FIFO enche
// em ~5us: durante a rajada as IRQ ficam mascaradas (DAIF
// guardado/restaurado), senao um tick/escalonador a meio do
// bloco rebenta a FIFO. E por isto que o backend faz
// CMD17/CMD24 bloco a bloco em vez de CMD18/CMD25: IRQ
// mascarada so ~41us por bloco (+ latencia do cartao na
// escrita), sem CMD12 nem estado multi-bloco por recuperar
// em erro. DMA fica para depois, se fizer falta.
// sdhost_pio_read: x0=buffer -> w0=0 ok. Espera a primeira
// rajada com IRQ ligadas (latencia de acesso do cartao nao
// mascara IRQ); so mascara quando os dados ja fluem.
sdhost_pio_read:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0                 // buffer
    movz    x20, #8192
    movk    x20, #16160, lsl #16
    mov     w21, #128               // words por ler
    movz    x22, #19264
    movk    x22, #76, lsl #16
sdhost_pio_r_first:
    ldr     w2, [x20, #0x34]        // SDEDM
    lsr     w3, w2, #4
    and     w3, w3, #0x1F           // nivel FIFO
    cmp     w3, #8
    b.ge    sdhost_pio_r_mask
    ldr     w4, [x20, #0x20]        // SDHSTS
    tst     w4, #0xF8
    b.ne    sdhost_pio_r_fail
    subs    x22, x22, #1
    b.ne    sdhost_pio_r_first
    b       sdhost_pio_r_fail
sdhost_pio_r_mask:
    mrs     x23, daif
    msr     daifset, #2             // mascarar IRQ
sdhost_pio_r_loop:
    cbz     w21, sdhost_pio_r_ok
    mov     w9, #8
    cmp     w21, w9
    csel    w9, w21, w9, lt         // rajada=min(8, resto)
    movz    x10, #3392
    movk    x10, #3, lsl #16
sdhost_pio_r_wait:
    ldr     w2, [x20, #0x34]
    lsr     w3, w2, #4
    and     w3, w3, #0x1F
    cmp     w3, w9
    b.ge    sdhost_pio_r_copy
    subs    x10, x10, #1
    b.ne    sdhost_pio_r_wait
    msr     daif, x23
    b       sdhost_pio_r_fail
sdhost_pio_r_copy:
    mov     w11, w9
1:  ldr     w12, [x20, #0x40]       // SDDATA
    str     w12, [x19], #4
    subs    w11, w11, #1
    b.ne    1b
    sub     w21, w21, w9
    b       sdhost_pio_r_loop
sdhost_pio_r_ok:
    msr     daif, x23
    mov     w0, #0
    b       sdhost_pio_r_ret
sdhost_pio_r_fail:
    adrp    x1, sd_last_int
    add     x1, x1, :lo12:sd_last_int
    ldr     w2, [x20, #0x20]
    str     w2, [x1]
    mov     w0, #1
sdhost_pio_r_ret:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// sdhost_pio_write: x0=buffer -> w0=0 ok. Mascara IRQ o
// bloco todo: a FIFO comeca vazia e o cartao consome ao
// ritmo do relogio; uma preempcao a meio esvazia a FIFO.
sdhost_pio_write:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     x19, x0
    movz    x20, #8192
    movk    x20, #16160, lsl #16
    mov     w21, #128
    mrs     x23, daif
    msr     daifset, #2
sdhost_pio_w_loop:
    cbz     w21, sdhost_pio_w_ok
    mov     w9, #8
    cmp     w21, w9
    csel    w9, w21, w9, lt
    movz    x10, #3392
    movk    x10, #3, lsl #16
sdhost_pio_w_wait:
    ldr     w2, [x20, #0x34]
    lsr     w3, w2, #4
    and     w3, w3, #0x1F           // nivel FIFO
    mov     w4, #16
    sub     w4, w4, w3              // espaco livre
    cmp     w4, w9
    b.ge    sdhost_pio_w_copy
    subs    x10, x10, #1
    b.ne    sdhost_pio_w_wait
    msr     daif, x23
    b       sdhost_pio_w_fail
sdhost_pio_w_copy:
    mov     w11, w9
1:  ldr     w12, [x19], #4
    str     w12, [x20, #0x40]       // SDDATA
    subs    w11, w11, #1
    b.ne    1b
    sub     w21, w21, w9
    b       sdhost_pio_w_loop
sdhost_pio_w_ok:
    msr     daif, x23
    mov     w0, #0
    b       sdhost_pio_w_ret
sdhost_pio_w_fail:
    adrp    x1, sd_last_int
    add     x1, x1, :lo12:sd_last_int
    ldr     w2, [x20, #0x20]
    str     w2, [x1]
    mov     w0, #1
sdhost_pio_w_ret:
    ldp     x23, x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// sdhost_read_blocks: x0=LBA w1=contagem x2=buffer -> w0=0.
// CMD17 bloco a bloco (ver PIO acima). Em erro sd_ready=0:
// a proxima chamada reinicializa host+cartao do zero, que e
// a recuperacao conhecida de FSM/FIFO encravadas.
sdhost_read_blocks:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                 // LBA
    mov     w20, w1                 // contagem
    mov     x21, x2                 // buffer
    mov     w22, w1                 // blocos por ler
    cbz     w22, sdhost_read_ok
    bl      sd_init
    cbnz    w0, sdhost_read_fail
sdhost_read_loop:
    cbz     w22, sdhost_read_ok
    movz    x0, #8192
    movk    x0, #16160, lsl #16
    mov     w1, #512
    str     w1, [x0, #0x3C]         // SDHBCT
    mov     w1, #1
    str     w1, [x0, #0x50]         // SDHBLC
    adrp    x1, sd_sdhc
    add     x1, x1, :lo12:sd_sdhc
    ldr     w1, [x1]
    cbnz    w1, 1f
    lsl     x1, x19, #9             // SDSC: offset em bytes
    b       2f
1:  mov     x1, x19                 // SDHC: LBA
2:  mov     w1, w1
    mov     w0, #17
    mov     w2, #2
    movz    w3, #16
    movk    w3, #32, lsl #16
    bl      sd_send_cmd
    cbnz    w0, sdhost_read_fail
    mov     x0, x21
    bl      sdhost_pio_read
    cbnz    w0, sdhost_read_fail
    mov     w0, #4                  // READWAIT alternativo
    bl      sdhost_wait_fsm
    cbnz    w0, sdhost_read_fail
    add     x19, x19, #1
    add     x21, x21, #512
    sub     w22, w22, #1
    b       sdhost_read_loop
sdhost_read_ok:
    mov     w0, #0
    b       sdhost_read_done
sdhost_read_fail:
    adrp    x0, sd_ready
    add     x0, x0, :lo12:sd_ready
    str     wzr, [x0]               // forcar re-init a seguir
    mov     w0, #3
sdhost_read_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// sdhost_write_blocks: x0=LBA w1=contagem x2=buffer -> w0=0.
// CMD24 bloco a bloco + CMD13 ready/tran por bloco (o cartao
// em programacao so aceita CMD13; sem isto o CMD24 seguinte
// batia no busy). sd_flush continua a ser a barreira do fs.
sdhost_write_blocks:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w1
    cbz     w22, sdhost_write_ok
    bl      sd_init
    cbnz    w0, sdhost_write_fail
sdhost_write_loop:
    cbz     w22, sdhost_write_ok
    movz    x0, #8192
    movk    x0, #16160, lsl #16
    mov     w1, #512
    str     w1, [x0, #0x3C]
    mov     w1, #1
    str     w1, [x0, #0x50]
    adrp    x1, sd_sdhc
    add     x1, x1, :lo12:sd_sdhc
    ldr     w1, [x1]
    cbnz    w1, 1f
    lsl     x1, x19, #9
    b       2f
1:  mov     x1, x19
2:  mov     w1, w1
    mov     w0, #24
    mov     w2, #2
    movz    w3, #0
    movk    w3, #32, lsl #16
    bl      sd_send_cmd
    cbnz    w0, sdhost_write_fail
    mov     x0, x21
    bl      sdhost_pio_write
    cbnz    w0, sdhost_write_fail
    mov     w0, #0xA                // WRITESTART1 alternativo
    bl      sdhost_wait_fsm
    cbnz    w0, sdhost_write_fail
    bl      sd_wait_card_ready      // CMD13: ready + tran
    cbnz    w0, sdhost_write_fail
    add     x19, x19, #1
    add     x21, x21, #512
    sub     w22, w22, #1
    b       sdhost_write_loop
sdhost_write_ok:
    mov     w0, #0
    b       sdhost_write_done
sdhost_write_fail:
    adrp    x0, sd_ready
    add     x0, x0, :lo12:sd_ready
    str     wzr, [x0]
    mov     w0, #4
sdhost_write_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret
.endif

// sd_app_cmd: w0=indice w1=arg w2=resp -> CMD55 + ACMD
sd_app_cmd:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    adrp    x0, sd_rca
    add     x0, x0, :lo12:sd_rca
    ldr     w1, [x0]
    lsl     w1, w1, #16
    mov     w0, #55
    mov     w2, #2
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, 1f
    mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     w3, #0
    bl      sd_send_cmd
1:  ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// sd_init: sequencia do cartao comum as placas
// (CMD0/8/55+ACMD41/2/3/9/7/ACMD6); so o prologo do host
// (pinos/reset/relogio de identificacao) e o epilogo
// (largura 4-bit do host + relogio de dados) mudam.
sd_init:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, sd_ready
    add     x0, x0, :lo12:sd_ready
    ldr     w0, [x0]
    cbnz    w0, sd_init_ok
.if PIOS_BOARD_ASM == 5
    mov     w0, #2                  // Pi 5: sem driver SD,
    b       sd_init_done             // erro honesto, sem MMIO
.elseif PIOS_BOARD_ASM == 3
    // Pi 3: GPIO48-53 ALT0 (SDHOST). GPIO34-39 (Arasan do
    // Wi-Fi) nao sao tocados: cartao e Wi-Fi coexistem.
    movz    x0, #(GPIO_BASE & 0xFFFF)
    movk    x0, #((GPIO_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((GPIO_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w1, [x0, #0x10]         // GPFSEL4 (40-49)
    bic     w1, w1, #(7 << 24)      // GPIO48 CLK
    bic     w1, w1, #(7 << 27)      // GPIO49 CMD
    orr     w1, w1, #(4 << 24)      // ALT0 = SDHOST
    orr     w1, w1, #(4 << 27)
    str     w1, [x0, #0x10]
    ldr     w1, [x0, #0x14]         // GPFSEL5 (50-53 DAT)
    bic     w1, w1, #0xFFF
    mov     w2, #0x924              // ALT0 nos quatro
    orr     w1, w1, w2
    str     w1, [x0, #0x14]
    // Pulls: CMD/DAT (49-53) para cima, CLK (48) nenhum.
    // Sequencia GPPUD/GPPUDCLK1 do BCM2837.
    mov     w1, #2                  // pull-up
    str     w1, [x0, #0x94]         // GPPUD
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    mov     w1, #(0x1F << 17)       // GPIO49-53
    str     w1, [x0, #0x9C]         // GPPUDCLK1
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    str     wzr, [x0, #0x9C]
    str     wzr, [x0, #0x94]        // sem pull
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    mov     w1, #(1 << 16)          // GPIO48 CLK
    str     w1, [x0, #0x9C]
    mov     x2, #150
1:  subs    x2, x2, #1
    b.ne    1b
    str     wzr, [x0, #0x9C]
    // Reset do host SDHOST (bcm2835_reset_internal do Linux;
    // SDVDD no Pi e a FSM de power-on, a alimentacao do slot
    // esta sempre ligada).
    movz    x19, #8192
    movk    x19, #16160, lsl #16
    str     wzr, [x19, #0x30]       // SDVDD off
    str     wzr, [x19]              // SDCMD
    str     wzr, [x19, #0x04]       // SDARG
    movz    w1, #0
    movk    w1, #240, lsl #16
    str     w1, [x19, #0x08]        // SDTOUT
    str     wzr, [x19, #0x0C]       // SDCDIV
    mov     w1, #0x7F8
    str     w1, [x19, #0x20]        // limpar SDHSTS
    str     wzr, [x19, #0x38]       // SDHCFG
    str     wzr, [x19, #0x3C]       // SDHBCT
    str     wzr, [x19, #0x50]       // SDHBLC
    ldr     w1, [x19, #0x34]        // SDEDM: limiares FIFO 4/4
    movz    w2, #65024         // (bug de silicio se maior;
    movk    w2, #15, lsl #16
    bic     w1, w1, w2              //  limpa tambem FORCE_DATA)
    orr     w1, w1, #(4 << 14)      // limiar leitura
    orr     w1, w1, #(4 << 9)       // limiar escrita
    str     w1, [x19, #0x34]
    mov     x0, #20
    bl      delay_ms
    mov     w1, #1
    str     w1, [x19, #0x30]        // SDVDD on
    mov     x0, #20
    bl      delay_ms
    mov     w1, #0xA                // SLOW_CARD|WIDE_INT,
    str     w1, [x19, #0x38]        // 1-bit, sem IRQ
    movz    w0, #623                // 400 kHz @ core 250 MHz
    bl      sdhost_set_clock
    mov     x0, #10
    bl      delay_ms
    b       sd_init_cmd0
.else
    // Pi 4: EMMC2 tem pinos dedicados do slot; o mux
    // GPIO48-53 de sempre mantem-se (inalterado).
    movz    x0, #(GPIO_BASE & 0xFFFF)
    movk    x0, #((GPIO_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((GPIO_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w1, [x0, #0x10]         // GPFSEL4 (40-49)
    bic     w1, w1, #(7 << 24)
    bic     w1, w1, #(7 << 27)
    orr     w1, w1, #(7 << 24)
    orr     w1, w1, #(7 << 27)
    str     w1, [x0, #0x10]
    ldr     w1, [x0, #0x14]         // GPFSEL5 (50-53)
    bic     w1, w1, #0xFFF
    orr     w1, w1, #0xFFF
    str     w1, [x0, #0x14]

    movz    x19, #(EMMC_BASE & 0xFFFF)
    movk    x19, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x19, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    // reset do host
    ldr     w1, [x19, #0x2C]
    orr     w1, w1, #(1 << 24)
    str     w1, [x19, #0x2C]
    movz    x2, #33920
    movk    x2, #30, lsl #16
1:  ldr     w1, [x19, #0x2C]
    tst     w1, #(1 << 24)
    b.eq    2f
    subs    x2, x2, #1
    b.ne    1b
    mov     w0, #1
    b       sd_init_done
2:  str     wzr, [x19, #0x3C]       // CONTROL2
    movz    w1, #65535
    movk    w1, #65535, lsl #16
    str     w1, [x19, #0x34]        // IRPT_MASK: tudo visivel
    str     wzr, [x19, #0x38]       // IRPT_EN: sem IRQ, polling
    // alimentacao do barramento 3.3V, 1-bit
    mov     w1, #0xF00
    str     w1, [x19, #0x28]        // CONTROL0
    mov     w0, #64                 // ~325 kHz
    bl      sd_set_clock_div
    cbnz    w0, sd_init_fail
    mov     x0, #10
    bl      delay_ms
.endif
sd_init_cmd0:
    // CMD0
    mov     w0, #0
    mov     w1, #0
    mov     w2, #0
    mov     w3, #0
    bl      sd_send_cmd
    // CMD8 (SD v2)
    mov     w0, #8
    movz    w1, #426
    mov     w2, #2
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, sd_init_fail
    adrp    x0, sd_resp
    add     x0, x0, :lo12:sd_resp
    ldr     w0, [x0]
    and     w0, w0, #0xFFF
    movz    w1, #426
    cmp     w0, w1
    b.ne    sd_init_fail
    // ACMD41 ate OCR ready
    mov     w19, #1000
sd_acmd41:
    mov     w0, #41
    movz    w1, #32768         // HCS + tensoes
    movk    w1, #16639, lsl #16
    mov     w2, #2
    bl      sd_app_cmd
    cbnz    w0, sd_init_fail
    adrp    x0, sd_resp
    add     x0, x0, :lo12:sd_resp
    ldr     w20, [x0]               // OCR
    tst     w20, #(1 << 31)
    b.ne    sd_ocr_ready
    mov     x0, #10
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    sd_acmd41
    b       sd_init_fail
sd_ocr_ready:
    adrp    x0, sd_ocr
    add     x0, x0, :lo12:sd_ocr
    str     w20, [x0]
    tst     w20, #(1 << 30)         // CCS = SDHC/SDXC
    mov     w0, #0
    b.eq    1f
    mov     w0, #1
1:  adrp    x1, sd_sdhc
    add     x1, x1, :lo12:sd_sdhc
    str     w0, [x1]
    // CMD2 CID
    mov     w0, #2
    mov     w1, #0
    mov     w2, #1
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, sd_init_fail
    // CMD3 RCA
    mov     w0, #3
    mov     w1, #0
    mov     w2, #2
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, sd_init_fail
    adrp    x0, sd_resp
    add     x0, x0, :lo12:sd_resp
    ldr     w0, [x0]
    lsr     w0, w0, #16
    adrp    x1, sd_rca
    add     x1, x1, :lo12:sd_rca
    str     w0, [x1]
    // CMD9 SEND_CSD (estado stand-by, antes do CMD7): tamanho
    // real do cartao p/ a expansao do PiOSFS no 1o arranque
    // (fs_expand_if_needed). Falha aqui nao impede o arranque:
    // sd_card_sectors fica 0 = desconhecido, sem expansao.
    // Resposta R2 de 136 bits em sd_resp, sempre no formato
    // Arasan (o SDHOST converte em sdhost_send_cmd):
    // resp0=CSD[39:8] resp1=CSD[71:40] resp2=CSD[103:72]
    // resp3=CSD[127:104] nos 24 bits baixos.
    // sd_card_sectors/sd_csd vivem no fs.S (harness do fs sem
    // sd.S tem de ligar; 0 = desconhecido).
    adrp    x0, sd_rca
    add     x0, x0, :lo12:sd_rca
    ldr     w1, [x0]
    lsl     w1, w1, #16
    mov     w0, #9
    mov     w2, #1                  // resposta 136 bits
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, sd_csd_done
    adrp    x0, sd_resp
    add     x0, x0, :lo12:sd_resp
    adrp    x1, sd_csd
    add     x1, x1, :lo12:sd_csd
    ldr     w2, [x0]
    str     w2, [x1]
    ldr     w2, [x0, #4]
    str     w2, [x1, #4]
    ldr     w2, [x0, #8]
    str     w2, [x1, #8]
    ldr     w2, [x0, #12]
    str     w2, [x1, #12]
    // estrutura CSD[127:126] = RESP3[23:22]
    ldr     w2, [x1, #12]
    lsr     w2, w2, #22
    and     w2, w2, #3
    cmp     w2, #1
    b.eq    sd_csd_v2
    cbnz    w2, sd_csd_done         // reservado: desconhecido
    // CSD v1 (SDSC): capacidade =
    // (C_SIZE+1) * 2^(C_SIZE_MULT+2) * 2^READ_BL_LEN bytes
    // READ_BL_LEN=CSD[83:80]=RESP2[11:8]
    // C_SIZE=CSD[73:62]=(RESP2[1:0]<<10)|RESP1[31:22]
    // C_SIZE_MULT=CSD[49:47]=RESP1[9:7]
    ldr     w2, [x1, #8]            // RESP2
    ldr     w3, [x1, #4]            // RESP1
    lsr     w4, w2, #8
    and     w4, w4, #15             // READ_BL_LEN
    and     w2, w2, #3
    lsl     w2, w2, #10
    lsr     w5, w3, #22
    orr     w2, w2, w5              // C_SIZE
    add     x2, x2, #1
    lsr     w3, w3, #7
    and     w3, w3, #7              // C_SIZE_MULT
    add     w3, w3, w4
    add     w3, w3, #2              // expoente em bytes
    lsl     x2, x2, x3
    lsr     x2, x2, #9              // setores de 512 B
    b       sd_csd_store
sd_csd_v2:
    // CSD v2 (SDHC/SDXC): C_SIZE=CSD[69:48]=RESP1[29:8];
    // capacidade = (C_SIZE+1) * 512 KiB = (C_SIZE+1)*1024 setores
    ldr     w2, [x1, #4]            // RESP1
    lsr     w2, w2, #8
    movz    w3, #65535
    movk    w3, #63, lsl #16
    and     w2, w2, w3
    add     x2, x2, #1
    lsl     x2, x2, #10
sd_csd_store:
    adrp    x1, sd_card_sectors
    add     x1, x1, :lo12:sd_card_sectors
    str     x2, [x1]
sd_csd_done:
    adrp    x0, sd_rca
    add     x0, x0, :lo12:sd_rca
    ldr     w0, [x0]
    // CMD7 selecionar
    lsl     w1, w0, #16
    mov     w0, #7
    mov     w2, #3
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, sd_init_fail
    // ACMD6 largura 4-bit (se falhar, continua 1-bit)
    mov     w0, #6
    mov     w1, #2
    mov     w2, #2
    bl      sd_app_cmd
    cbnz    w0, 2f
.if PIOS_BOARD_ASM == 3
    movz    x0, #8192
    movk    x0, #16160, lsl #16
    ldr     w1, [x0, #0x38]         // SDHCFG
    orr     w1, w1, #4              // WIDE_EXT: 4-bit
    str     w1, [x0, #0x38]
.elseif PIOS_BOARD_ASM == 4
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w1, [x0, #0x28]
    orr     w1, w1, #2              // DWIDTH 4-bit
    str     w1, [x0, #0x28]
.endif
2:
.if PIOS_BOARD_ASM == 3
    mov     w0, #8                  // 25 MHz @ core 250 MHz
    bl      sdhost_set_clock        // (conservador p/ PIO)
.elseif PIOS_BOARD_ASM == 4
    mov     w0, #1                  // relogio rapido ~20.8 MHz
    bl      sd_set_clock_div
.endif
    mov     w0, #1
    adrp    x1, sd_ready
    add     x1, x1, :lo12:sd_ready
    str     w0, [x1]
sd_init_ok:
    mov     w0, #0
    b       sd_init_done
sd_init_fail:
    mov     w0, #2
sd_init_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// sd_read_blocks: x0=LBA w1=contagem x2=buffer -> w0=0 ok
// Pi3 SDHOST bloco a bloco; Pi4 EMMC2 multi-bloco de sempre;
// Pi5 erro honesto sem MMIO.
sd_read_blocks:
.if PIOS_BOARD_ASM == 3
    b       sdhost_read_blocks
.elseif PIOS_BOARD_ASM == 5
    mov     w0, #3
    ret
.else
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    bl      sd_init
    cbnz    w0, sd_read_fail
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    // BLKSIZECNT: contagem<<16 | 512
    lsl     w1, w20, #16
    orr     w1, w1, #512
    str     w1, [x0, #0x04]
    // argumento: LBA (SDHC) ou byte offset (SDSC)
    adrp    x1, sd_sdhc
    add     x1, x1, :lo12:sd_sdhc
    ldr     w1, [x1]
    cbnz    w1, 1f
    lsl     x19, x19, #9
1:  cmp     w20, #1
    b.eq    sd_cmd17
    mov     w0, #18
    mov     w1, w19
    mov     w2, #2
    movz    w3, #54
    movk    w3, #32, lsl #16
    bl      sd_send_cmd
    b       sd_read_data
sd_cmd17:
    mov     w0, #17
    mov     w1, w19
    mov     w2, #2
    movz    w3, #18
    movk    w3, #32, lsl #16
    bl      sd_send_cmd
sd_read_data:
    cbnz    w0, sd_read_fail
    mov     w22, #0                 // bloco atual
sd_block_loop:
    cmp     w22, w20
    b.ge    sd_wait_tc
    // esperar READ_RDY (bit5) ou erro
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x30]
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    sd_read_fail
    tst     w2, #(1 << 5)
    b.ne    2f
    subs    x1, x1, #1
    b.ne    1b
    b       sd_read_fail
2:  str     w2, [x0, #0x30]         // limpar bits
    mov     w3, #128                // 128 words = 512 bytes
3:  ldr     w4, [x0, #0x20]         // DATA
    str     w4, [x21], #4
    subs    w3, w3, #1
    b.ne    3b
    add     w22, w22, #1
    b       sd_block_loop
sd_wait_tc:
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x30]
    tst     w2, #2                  // TRANSFER_DONE
    b.ne    2f
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    sd_read_fail
    subs    x1, x1, #1
    b.ne    1b
    b       sd_read_fail
2:  str     w2, [x0, #0x30]
    mov     w0, #0
    b       sd_read_done
sd_read_fail:
    mov     w0, #3
sd_read_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret
.endif

cmd_sdinfo:
    stp     x29, x30, [sp, #-16]!
    bl      sd_init
    cbnz    w0, 1f
    adrp    x0, msg_sd_ok
    add     x0, x0, :lo12:msg_sd_ok
    bl      print_string
    adrp    x0, msg_sd_backend
    add     x0, x0, :lo12:msg_sd_backend
    bl      print_string
    adrp    x0, sd_rca
    add     x0, x0, :lo12:sd_rca
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_sd_sdhc
    add     x0, x0, :lo12:msg_sd_sdhc
    bl      print_string
    adrp    x0, sd_sdhc
    add     x0, x0, :lo12:sd_sdhc
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_sd_ocr
    add     x0, x0, :lo12:msg_sd_ocr
    bl      print_string
    adrp    x0, sd_ocr
    add     x0, x0, :lo12:sd_ocr
    ldr     w0, [x0]
    bl      print_hex
    adrp    x0, msg_sd_card
    add     x0, x0, :lo12:msg_sd_card
    bl      print_string
    adrp    x0, sd_card_sectors
    add     x0, x0, :lo12:sd_card_sectors
    ldr     x0, [x0]
    bl      print_dec
    adrp    x0, msg_sd_card_mb
    add     x0, x0, :lo12:msg_sd_card_mb
    bl      print_string
    adrp    x0, sd_card_sectors
    add     x0, x0, :lo12:sd_card_sectors
    ldr     x0, [x0]
    lsr     x0, x0, #11             // setores -> MiB
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       2f
1:  adrp    x0, msg_sd_fail
    add     x0, x0, :lo12:msg_sd_fail
    bl      print_string
2:  ldp     x29, x30, [sp], #16
    ret

// Le MBR, imprime particoes, guarda part2_lba/part2_sectors.
// Devolve w0=0 ok.
mbr_parse:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x0, #0
    mov     w1, #1
    adrp    x2, sector_buf
    add     x2, x2, :lo12:sector_buf
    bl      sd_read_blocks
    cbnz    w0, mbr_fail
    adrp    x19, sector_buf
    add     x19, x19, :lo12:sector_buf
    ldrb    w0, [x19, #510]
    cmp     w0, #0x55
    b.ne    mbr_fail
    ldrb    w0, [x19, #511]
    cmp     w0, #0xAA
    b.ne    mbr_fail
    mov     w20, #0                 // indice particao
mbr_loop:
    cmp     w20, #4
    b.ge    mbr_ok
    add     x0, x19, #446
    add     x0, x0, w20, uxtw #4    // entrada 16 bytes
    ldrb    w1, [x0, #4]            // tipo
    cbz     w1, mbr_next
    // guardar particao 2 (indice 1)
    cmp     w20, #1
    b.ne    1f
    ldr     w1, [x0, #8]
    adrp    x2, part2_lba
    add     x2, x2, :lo12:part2_lba
    str     w1, [x2]
    ldr     w1, [x0, #12]
    adrp    x2, part2_sectors
    add     x2, x2, :lo12:part2_sectors
    str     w1, [x2]
1:  adrp    x0, msg_part
    add     x0, x0, :lo12:msg_part
    bl      print_string
    add     w0, w20, #1
    bl      print_dec
    adrp    x0, msg_part_type
    add     x0, x0, :lo12:msg_part_type
    bl      print_string
    add     x0, x19, #446
    add     x0, x0, w20, uxtw #4
    ldrb    w0, [x0, #4]
    bl      print_hex
    adrp    x0, msg_part_lba
    add     x0, x0, :lo12:msg_part_lba
    bl      print_string
    add     x0, x19, #446
    add     x0, x0, w20, uxtw #4
    ldr     w0, [x0, #8]
    bl      print_dec
    adrp    x0, msg_part_size
    add     x0, x0, :lo12:msg_part_size
    bl      print_string
    add     x0, x19, #446
    add     x0, x0, w20, uxtw #4
    ldr     w0, [x0, #12]
    bl      print_dec
    adrp    x0, msg_part_sectors
    add     x0, x0, :lo12:msg_part_sectors
    bl      print_string
mbr_next:
    add     w20, w20, #1
    b       mbr_loop
mbr_ok:
    mov     w0, #0
    b       mbr_done
mbr_fail:
    mov     w0, #1
mbr_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

cmd_mbr:
    stp     x29, x30, [sp, #-16]!
    bl      mbr_parse
    cbz     w0, 1f
    adrp    x0, msg_mbr_fail
    add     x0, x0, :lo12:msg_mbr_fail
    bl      print_string
1:  ldp     x29, x30, [sp], #16
    ret

.section .rodata,"a",@progbits
msg_sd_ok:      .asciz "SD OK. controlador="
.if PIOS_BOARD_ASM == 3
msg_sd_backend: .asciz "SDHOST RCA="
.elseif PIOS_BOARD_ASM == 4
msg_sd_backend: .asciz "EMMC2 RCA="
.else
msg_sd_backend: .asciz "sem-driver RCA="
.endif
msg_sd_sdhc:    .asciz " SDHC="
msg_sd_ocr:     .asciz " OCR=0x"
msg_sd_card:    .asciz " cartao_setores="
msg_sd_card_mb: .asciz " cartao_MiB="
msg_sd_fail:    .asciz "SD: falha de inicializacao (timeout/erro). Cartao presente?\n"
msg_mbr_fail:   .asciz "MBR: nao foi possivel ler/validar o bloco 0.\n"
msg_part:       .asciz "Particao "
msg_part_type:  .asciz ": tipo 0x"
msg_part_lba:   .asciz " LBA inicial "
msg_part_size:  .asciz " tamanho "
msg_part_sectors: .asciz " setores\n"

.section .bss,"aw",@nobits
.align 3
sd_ready:   .word 0
sd_sdhc:    .word 0
sd_rca:     .word 0
sd_ocr:     .word 0
sd_last_int: .word 0
sd_resp:    .space 16
part2_lba:  .word 0
part2_sectors: .word 0
sector_buf: .space 512

.section .text,"ax",@progbits
// ------------------------------------------------------------
// Escrita: sd_write_blocks x0=LBA w1=contagem x2=buffer -> w0=0 ok
// Pi4/EMMC2: CMD24 (1 bloco) / CMD25 (multi + auto CMD12);
// o SDHCI trata do token de resposta de dados (0xE5 aceite),
// rejeicao/CRC aparece como erro de dados no INTERRUPT, e no
// fim espera o cartao sair de busy (CMD13: ready + tran).
// Pi3/SDHOST: sdhost_write_blocks (CMD24 bloco a bloco).
// Pi5: erro honesto sem MMIO.
// ------------------------------------------------------------
sd_write_blocks:
.if PIOS_BOARD_ASM == 3
    b       sdhost_write_blocks
.elseif PIOS_BOARD_ASM == 5
    mov     w0, #4
    ret
.else
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    bl      sd_init
    cbnz    w0, sd_write_fail
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    lsl     w1, w20, #16
    orr     w1, w1, #512
    str     w1, [x0, #0x04]         // BLKSIZECNT
    adrp    x1, sd_sdhc
    add     x1, x1, :lo12:sd_sdhc
    ldr     w1, [x1]
    cbnz    w1, 1f
    lsl     x19, x19, #9
1:  cmp     w20, #1
    b.eq    sd_cmd24
    mov     w0, #25
    mov     w1, w19
    mov     w2, #2
    movz    w3, #38
    movk    w3, #32, lsl #16
    bl      sd_send_cmd
    b       sd_write_data
sd_cmd24:
    mov     w0, #24
    mov     w1, w19
    mov     w2, #2
    movz    w3, #2
    movk    w3, #32, lsl #16
    bl      sd_send_cmd
sd_write_data:
    cbnz    w0, sd_write_fail
    mov     w22, #0
sd_wblock_loop:
    cmp     w22, w20
    b.ge    sd_write_wait_tc
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x30]
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    sd_write_fail
    tst     w2, #(1 << 4)           // WRITE_RDY
    b.ne    2f
    subs    x1, x1, #1
    b.ne    1b
    b       sd_write_fail
2:  str     w2, [x0, #0x30]
    mov     w3, #128
3:  ldr     w4, [x21], #4
    str     w4, [x0, #0x20]         // DATA
    subs    w3, w3, #1
    b.ne    3b
    add     w22, w22, #1
    b       sd_wblock_loop
sd_write_wait_tc:
    movz    x0, #(EMMC_BASE & 0xFFFF)
    movk    x0, #((EMMC_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((EMMC_BASE >> 32) & 0xFFFF), lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x30]
    tst     w2, #2                  // TRANSFER_DONE
    b.ne    2f
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    sd_write_fail
    subs    x1, x1, #1
    b.ne    1b
    b       sd_write_fail
2:  str     w2, [x0, #0x30]
    bl      sd_wait_card_ready
    cbnz    w0, sd_write_fail
    mov     w0, #0
    b       sd_write_done
sd_write_fail:
    mov     w0, #4
sd_write_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret
.endif

// sd_flush: barreira entre fases do diario PiOSFS v4.
// sd_write_blocks ja espera o fim do busy (CMD13 ready+tran)
// em cada escrita nos dois backends; sd_flush repete essa
// espera como barreira
// explicita. Limite honesto: nao ha comando de flush de cache
// interno do cartao ligado (SD nao expoe um flush generico
// como o eMMC CACHE_CTRL); se o cartao reordenar escritas na
// cache dele, a garantia do diario em hardware real fica por
// provar -- ver docs/PIOSFS-V4-E-USUARIOS.md.
sd_flush:
    adrp    x0, sd_ready
    add     x0, x0, :lo12:sd_ready
    ldr     w0, [x0]
    cbz     w0, 1f                  // nunca inicializado: nada
                                    // a descarregar (harness)
    stp     x29, x30, [sp, #-16]!
    bl      sd_wait_card_ready
    ldp     x29, x30, [sp], #16
    ret
1:  mov     w0, #0
    ret

// sd_wait_card_ready: CMD13 ate ready-for-data e estado tran
sd_wait_card_ready:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, #1000
1:  adrp    x0, sd_rca
    add     x0, x0, :lo12:sd_rca
    ldr     w1, [x0]
    lsl     w1, w1, #16
    mov     w0, #13
    mov     w2, #2
    mov     w3, #0
    bl      sd_send_cmd
    cbnz    w0, 2f
    adrp    x0, sd_resp
    add     x0, x0, :lo12:sd_resp
    ldr     w0, [x0]
    tst     w0, #(1 << 8)           // READY_FOR_DATA
    b.eq    2f
    lsr     w1, w0, #9
    and     w1, w1, #0xF
    cmp     w1, #4                  // tran
    b.eq    3f
2:  mov     x0, #1
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    1b
    mov     w0, #1
    b       9f
3:  mov     w0, #0
9:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
