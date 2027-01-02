.section .text,"ax",@progbits
// ============================================================
// usbgadget.S - Depuracao por USB (CDC-ACM) + registo em memoria
// Desenvolvido por tiagoclc.
//
// Consola de depuracao sem adaptador serie GPIO, onde o hardware
// permite de verdade (ver docs/DEPURACAO-USB.md):
//   Pi 4: DWC2 do SoC (0xFE980000) ligado ao USB-C, modo
//         dispositivo forcado (GUSBCFG.ForceDevMode; nao ha pino
//         ID no Pi 4/5). As portas USB-A sao xHCI separado e nao
//         sao tocadas por este modulo.
//   Pi 5: DWC2 do BCM2712 (0x100480000, usb@480000 no DT do
//         firmware) ligado ao USB-C. As portas USB-A vivem no
//         RP1 (xHCI) e tambem nao sao tocadas. Modo PIO/slave,
//         sem DMA: ha relatos de DMA de gadget no BCM2712 a
//         falhar nos endpoints OUT; PIO evita isso e evita
//         aliases de barramento diferentes por placa.
//   Pi 3B/3B+: NAO ha gadget. O DWC2 esta soldado atras do hub
//         LAN9514 (portas USB-A + Ethernet) e o micro-USB e so
//         alimentacao. Este modulo nao promete o impossivel:
//         no Pi 3 fica o registo de depuracao em memoria
//         (comando "log salvar" -> depuracao.log no PiOSFS) e a
//         serie GPIO continua a ser a consola ao vivo. Modelos
//         com OTG exposto (Zero/Zero W/Zero 2 W, 3A+) podem ligar
//         o mesmo DWC2 (0x3F980000) com "usbgadget otg" explicito:
//         a deteccao de placa (hal.S) nao distingue 3B de 3A+/Zero,
//         por isso nunca arranca sozinho na imagem Pi 3 e recusa
//         se o host USB/HID ja estiver ativo (mesmo controlador).
//
// Ligacao a consola existente (boot.S):
//   uart_putc      -> usbg_console_putc: cada caractere da consola
//                     serie entra no registo em memoria (16 KiB,
//                     sempre, todas as placas) e, se o gadget
//                     estiver ativo, no anel TX CDC-ACM.
//   uart_try_getc  -> usbg_try_getc primeiro: comandos escritos no
//                     terminal USB entram na mesma shell/GUI que a
//                     serie GPIO. Sem gadget, devolve -1 e a serie
//                     segue como antes.
// Arranque: usbg_early_init logo apos uart_init nas imagens
// Pi 4/Pi 5 (antes do banner, para o registo apanhar o arranque;
// o anel TX guarda os ultimos 4 KiB ate o host enumerar).
// Tudo em polling com timeouts, sem interrupcoes: se o
// controlador nao responder ou continuar em modo host (ex.:
// QEMU raspi4b, cujo DWC2 e so host), fica o erro registado e a
// shell/serie/GUI continuam. NUNCA TESTADO EM HARDWARE: o
// protocolo/descritores sao provados em Unicorn com registos
// DWC2 simulados (tools/test_usbgadget.py) e o arranque em QEMU
// raspi4b/raspi3b; enumeracao real so hardware prova.
//
// Endpoints CDC-ACM: EP0 controlo, EP1 IN bulk (log/shell -> PC),
// EP2 OUT bulk (PC -> shell), EP3 IN interrupt (notificacao
// SERIAL_STATE). Interfaces: 0 comunicacao (ACM), 1 dados, com
// IAD. VID/PID 0x1209:0x5049 sao provisorios (faixa de testes
// pid.codes; trocar por PID registado antes de distribuir) - os
// drivers do PC ligam pela classe CDC-ACM, nao pelo VID/PID.
// ============================================================

// ---- registos DWC2 (offsets; base em usbg_base) ----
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
.ifndef USB_BASE
.if PIOS_BOARD_ASM == 4
.equ USB_BASE, 0xFE980000
.elseif PIOS_BOARD_ASM == 5
.equ USB_BASE, 0x3F980000
.else
.equ USB_BASE, 0x3F980000
.endif
.endif
.ifndef PIA_BASE_ASM
.if PIOS_BOARD_ASM == 4
.equ PIA_BASE_ASM, 0x10000000
.elseif PIOS_BOARD_ASM == 5
.equ PIA_BASE_ASM, 0x10000000
.else
.equ PIA_BASE_ASM, 0x10000000
.endif
.endif

.equ USBG_GOTGCTL,  0x00
.equ USBG_GAHBCFG,  0x08
.equ USBG_GUSBCFG,  0x0C
.equ USBG_GRSTCTL,  0x10
.equ USBG_GINTSTS,  0x14
.equ USBG_GINTMSK,  0x18
.equ USBG_GRXSTSP,  0x20
.equ USBG_GRXFSIZ,  0x24
.equ USBG_GNPTXFSIZ,0x28
.equ USBG_GSNPSID,  0x40
.equ USBG_GHWCFG2,  0x48
.equ USBG_GHWCFG3,  0x4C
.equ USBG_DIEPTXF1, 0x104
.equ USBG_DIEPTXF3, 0x10C
.equ USBG_DCFG,     0x800
.equ USBG_DCTL,     0x804
.equ USBG_DSTS,     0x808
.equ USBG_DIEPMSK,  0x810
.equ USBG_DOEPMSK,  0x814
.equ USBG_DAINT,    0x818
.equ USBG_DAINTMSK, 0x81C
.equ USBG_DIEPCTL,  0x900        // + 0x20*ep; INT +8, TSIZ +0x10, TXFSTS +0x18
.equ USBG_DOEPCTL,  0xB00        // + 0x20*ep; INT +8, TSIZ +0x10
.equ USBG_PCGCCTL,  0xE00
.equ USBG_FIFO,     0x1000       // + 0x1000*ep

.equ USBG_TIMEOUT,  500000
.equ USBG_TX_SIZE,  4096
.equ USBG_RX_SIZE,  1024
.equ USBG_LOG_SIZE, 16384

// estados (usbg_state): 0 desligado, 1 aguardando host/reset,
// 2 enumerando (endereco ainda 0 ou sem configuracao),
// 3 configurado (CDC-ACM ativo), 4 erro (usbg_error != 0)
// usbg_error: 1 sem controlador, 2 continua em modo host,
// 3 timeout de reset, 4 FIFO pequena demais, 5 placa errada
// acoes EP0 (usbg_handle_setup): 0 stall, 1 dados IN,
// 2 dados OUT, 3 status IN sem dados

// ------------------------------------------------------------
// usbg_console_putc: w0 = caractere da consola (boot.S).
// Regista sempre no log em memoria; se gadget ativo, enfileira
// no TX. Nunca bloqueia; se o anel TX estiver cheio de dados
// por enviar e ja houver host configurado, descarta o novo e
// conta (integridade do fluxo); antes de configurar, descarta
// o mais antigo (fica a cauda do registo de arranque).
// ------------------------------------------------------------
usbg_console_putc:
    stp     x19, x30, [sp, #-16]!
    and     w19, w0, #0xFF
    // --- registo em memoria (exceto quando suprimido) ---
    adrp    x1, dbg_log_suppress
    add     x1, x1, :lo12:dbg_log_suppress
    ldr     w1, [x1]
    cbnz    w1, usbg_cp_tx
    adrp    x1, dbg_log_total
    add     x1, x1, :lo12:dbg_log_total
    ldr     x2, [x1]
    add     x2, x2, #1
    str     x2, [x1]
    adrp    x1, dbg_log_count
    add     x1, x1, :lo12:dbg_log_count
    ldr     w2, [x1]
    cmp     w2, #USBG_LOG_SIZE
    b.ge    1f
    add     w2, w2, #1
    str     w2, [x1]
    b       2f
1:  // cheio: cabeca avanca (descarta o mais antigo)
    adrp    x1, dbg_log_head
    add     x1, x1, :lo12:dbg_log_head
    ldr     w2, [x1]
    add     w2, w2, #1
    and     w2, w2, #(USBG_LOG_SIZE - 1)
    str     w2, [x1]
2:  adrp    x1, dbg_log_tail
    add     x1, x1, :lo12:dbg_log_tail
    ldr     w2, [x1]
    adrp    x3, dbg_log_buf
    add     x3, x3, :lo12:dbg_log_buf
    strb    w19, [x3, w2, uxtw]
    add     w2, w2, #1
    and     w2, w2, #(USBG_LOG_SIZE - 1)
    str     w2, [x1]
usbg_cp_tx:
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    ldr     w1, [x1]
    cbz     w1, usbg_cp_done
    adrp    x1, usbg_tx_count
    add     x1, x1, :lo12:usbg_tx_count
    ldr     w2, [x1]
    cmp     w2, #USBG_TX_SIZE
    b.lt    1f
    adrp    x1, usbg_tx_dropped
    add     x1, x1, :lo12:usbg_tx_dropped
    ldr     w2, [x1]
    add     w2, w2, #1
    str     w2, [x1]
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    ldr     w1, [x1]
    cbnz    w1, usbg_cp_maybe_poll   // configurado: descarta o novo
    // sem host: descarta o mais antigo e enfileira o novo
    adrp    x1, usbg_tx_head
    add     x1, x1, :lo12:usbg_tx_head
    ldr     w2, [x1]
    add     w2, w2, #1
    and     w2, w2, #(USBG_TX_SIZE - 1)
    str     w2, [x1]
    b       2f
1:  add     w2, w2, #1
    str     w2, [x1]
2:  adrp    x1, usbg_tx_tail
    add     x1, x1, :lo12:usbg_tx_tail
    ldr     w2, [x1]
    adrp    x3, usbg_tx_buf
    add     x3, x3, :lo12:usbg_tx_buf
    strb    w19, [x3, w2, uxtw]
    add     w2, w2, #1
    and     w2, w2, #(USBG_TX_SIZE - 1)
    str     w2, [x1]
usbg_cp_maybe_poll:
    // Saida longa sem leitura de entrada (ex.: cat): se o anel
    // esta a encher, tenta escoar ja (poll limitado, sem bloquear;
    // a guarda de reentrada esta em usbg_poll_hw).
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    ldr     w1, [x1]
    cbz     w1, usbg_cp_done
    adrp    x1, usbg_tx_count
    add     x1, x1, :lo12:usbg_tx_count
    ldr     w1, [x1]
    cmp     w1, #512
    b.lt    usbg_cp_done
    bl      usbg_poll_hw
usbg_cp_done:
    ldp     x19, x30, [sp], #16
    ret

// usbg_try_getc: w0 = caractere vindo do PC (CDC-ACM) ou -1.
// Faz poll (com travao de tempo) antes de ler o anel RX, para a
// enumeracao avancar mesmo sem entrada da serie GPIO.
usbg_try_getc:
    stp     x19, x30, [sp, #-16]!
    bl      usbg_poll
    adrp    x1, usbg_rx_count
    add     x1, x1, :lo12:usbg_rx_count
    ldr     w2, [x1]
    cbz     w2, 1f
    sub     w2, w2, #1
    str     w2, [x1]
    adrp    x1, usbg_rx_head
    add     x1, x1, :lo12:usbg_rx_head
    ldr     w2, [x1]
    adrp    x3, usbg_rx_buf
    add     x3, x3, :lo12:usbg_rx_buf
    ldrb    w19, [x3, w2, uxtw]
    add     w2, w2, #1
    and     w2, w2, #(USBG_RX_SIZE - 1)
    str     w2, [x1]
    mov     w0, w19
    b       2f
1:  mov     w0, #-1
2:  ldp     x19, x30, [sp], #16
    ret

// usbg_poll: poll com travao (~20 us) para nao martelar MMIO nos
// ciclos apertados que chamam uart_try_getc (shell/GUI).
usbg_poll:
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    ldr     w1, [x1]
    cbz     w1, 9f
    mrs     x1, cntfrq_el0
    cbz     x1, usbg_poll_hw        // sem relogio: poll sempre
    mov     x2, #50000
    udiv    x1, x1, x2              // ticks de 20 us
    mrs     x2, cntpct_el0
    adrp    x3, usbg_last_poll
    add     x3, x3, :lo12:usbg_last_poll
    ldr     x4, [x3]
    sub     x4, x2, x4
    cmp     x4, x1
    b.lt    9f
    str     x2, [x3]
    b       usbg_poll_hw
9:  ret

// ------------------------------------------------------------
// Arranque / paragem
// ------------------------------------------------------------
// usbg_board_base: -> x0 = base DWC2 da placa compilada,
// w1 = 1 se arranque automatico permitido (Pi4/Pi5), 0 se so
// explicito (Pi3 OTG), -1 se placa detetada nao e a da imagem.
usbg_board_base:
    adrp    x1, hal_board
    add     x1, x1, :lo12:hal_board
    ldr     w1, [x1]
    cbz     w1, 1f                  // deteccao nao correu (teste)
    cmp     w1, #PIOS_BOARD_ASM
    b.eq    1f
    mov     x0, #0
    mov     w1, #-1
    ret
1:  cmp     w1, #0                  // (w1 pode ser 0: usa compilacao)
    mov     w2, #PIOS_BOARD_ASM
    cmp     w2, #4
    b.eq    4f
    cmp     w2, #5
    b.eq    5f
    movz    x0, #(USB_BASE & 0xFFFF)         // Pi3: so Zero/3A+ (explicito)
    movk    x0, #((USB_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((USB_BASE >> 32) & 0xFFFF), lsl #32
    mov     w1, #0
    ret
4:  movz    x0, #(USB_BASE & 0xFFFF)         // Pi4: DWC2 do USB-C
    movk    x0, #((USB_BASE >> 16) & 0xFFFF), lsl #16
    movk    x0, #((USB_BASE >> 32) & 0xFFFF), lsl #32
    mov     w1, #1
    ret
5:  movz    x0, #0        // Pi5: DWC2 do BCM2712 (USB-C)
    movk    x0, #72, lsl #16
    movk    x0, #1, lsl #32
    mov     w1, #1
    ret

// usbg_early_init: chamado de boot.S apos uart_init. Pi4/Pi5:
// liga o gadget ja (o anel TX guarda o banner ate enumerar).
// Pi3: nao toca no DWC2 (host do hub LAN9514 no 3B/3B+).
usbg_early_init:
    stp     x19, x30, [sp, #-16]!
    bl      usbg_board_base
    cmp     w1, #1
    b.ne    9f                      // Pi3 ou mismatch: nao arranca
    mov     x19, x0
    cmp     w1, #1
    // Alimentacao do dominio USB via mailbox (device 3): no Pi4
    // o firmware pode deixar o DWC2 desligado. No Pi5 o alias de
    // barramento da mailbox nao e o do Pi3/Pi4; nao arriscar -
    // se o dominio estiver desligado, o GSNPSID nao responde e o
    // erro fica registado (por provar em hardware).
    mov     w1, #PIOS_BOARD_ASM
    cmp     w1, #4
    b.ne    1f
    bl      usb_power_on
1:  mov     x0, x19
    bl      usbg_init_hw
9:  ldp     x19, x30, [sp], #16
    ret

// usbg_start: w0 = 1 se explicito OTG (Pi3 Zero/3A+).
// -> w0 = 0 ok, !=0 erro (mensagem e do chamador/comando).
usbg_start:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w20, w0
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    ldr     w1, [x1]
    cbnz    w1, usbg_start_ok       // ja ativo
    // Mesmo controlador que o host USB/HID: nunca os dois.
    adrp    x1, usb_ready
    add     x1, x1, :lo12:usb_ready
    ldr     w1, [x1]
    cbnz    w1, usbg_start_busy
    bl      usbg_board_base
    cmp     w1, #0
    b.lt    usbg_start_board
    cbz     w1, 1f                  // Pi3: exige explicito
    b       2f
1:  cbz     w20, usbg_start_need_otg
2:  mov     x19, x0
    mov     w1, #PIOS_BOARD_ASM
    cmp     w1, #4
    b.ne    3f
    bl      usb_power_on
3:  mov     x0, x19
    bl      usbg_init_hw
    b       usbg_start_ret
usbg_start_ok:
    mov     w0, #0
    b       usbg_start_ret
usbg_start_busy:
    mov     w0, #6                  // host USB ativo
    b       usbg_start_ret
usbg_start_board:
    mov     w0, #5
    b       usbg_start_ret
usbg_start_need_otg:
    mov     w0, #7                  // Pi3 sem confirmacao OTG
usbg_start_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// usbg_stop: soft-disconnect; o PC ve o dispositivo sair.
usbg_stop:
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    ldr     w2, [x1]
    cbz     w2, 1f
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    cbz     x0, 1f
    ldr     w2, [x0, #USBG_DCTL]
    orr     w2, w2, #2              // SftDiscon
    str     w2, [x0, #USBG_DCTL]
1:  adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    str     wzr, [x1]
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    str     wzr, [x1]
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    str     wzr, [x1]
    ret

// ------------------------------------------------------------
// usbg_init_hw: x0 = base DWC2. -> w0 = 0 ok, !=0 usbg_error.
// Sequencia slave/PIO: soft-disconnect, forcar modo dispositivo,
// reset do nucleo, FIFOs, DCFG/EP0, ligar (limpar SftDiscon).
// Todos as esperas com timeout.
// ------------------------------------------------------------
usbg_init_hw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // base
    adrp    x1, usbg_base
    add     x1, x1, :lo12:usbg_base
    str     x19, [x1]
    adrp    x1, usbg_error
    add     x1, x1, :lo12:usbg_error
    str     wzr, [x1]
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    str     wzr, [x1]
    adrp    x1, usbg_address
    add     x1, x1, :lo12:usbg_address
    str     wzr, [x1]
    adrp    x1, usbg_rx_head
    add     x1, x1, :lo12:usbg_rx_head
    str     wzr, [x1]
    adrp    x1, usbg_rx_tail
    add     x1, x1, :lo12:usbg_rx_tail
    str     wzr, [x1]
    adrp    x1, usbg_rx_count
    add     x1, x1, :lo12:usbg_rx_count
    str     wzr, [x1]
    bl      usbg_proto_reset
    // Controlador presente? GSNPSID = 0x4F54xxxx ("OTG" + rev).
    ldr     w0, [x19, #USBG_GSNPSID]
    adrp    x1, usbg_gsnpsid
    add     x1, x1, :lo12:usbg_gsnpsid
    str     w0, [x1]
    lsr     w1, w0, #16
    mov     w2, #0x4F54
    cmp     w1, w2
    b.ne    usbg_init_nocore
    ldr     w0, [x19, #USBG_GHWCFG2]
    adrp    x1, usbg_ghwcfg2
    add     x1, x1, :lo12:usbg_ghwcfg2
    str     w0, [x1]
    ldr     w0, [x19, #USBG_GHWCFG3]
    adrp    x1, usbg_ghwcfg3
    add     x1, x1, :lo12:usbg_ghwcfg3
    str     w0, [x1]
    // Relogio do nucleo sem gating (PCGCCTL = 0).
    str     wzr, [x19, #USBG_PCGCCTL]
    // Soft-disconnect antes de mexer: o PC nao ve meio-configurado.
    ldr     w0, [x19, #USBG_DCTL]
    orr     w0, w0, #2
    str     w0, [x19, #USBG_DCTL]
    // Forcar modo dispositivo (sem pino ID no Pi4/Pi5/Zero).
    ldr     w0, [x19, #USBG_GUSBCFG]
    bic     w0, w0, #(1 << 29)      // ForceHostMode off
    orr     w0, w0, #(1 << 30)      // ForceDevMode on
    str     w0, [x19, #USBG_GUSBCFG]
    mov     x0, #30                 // >= 25 ms p/ trocar de modo
    bl      delay_ms
    // Reset do nucleo: esperar AHB idle, CSFTRST, esperar limpar.
    movz    x20, #41248
    movk    x20, #7, lsl #16
1:  ldr     w0, [x19, #USBG_GRSTCTL]
    tst     w0, #(1 << 31)
    b.ne    2f
    subs    x20, x20, #1
    b.ne    1b
    b       usbg_init_timeout
2:  orr     w0, w0, #1
    str     w0, [x19, #USBG_GRSTCTL]
    movz    x20, #41248
    movk    x20, #7, lsl #16
3:  ldr     w0, [x19, #USBG_GRSTCTL]
    tst     w0, #1
    b.eq    4f
    subs    x20, x20, #1
    b.ne    3b
    b       usbg_init_timeout
4:  mov     x0, #10
    bl      delay_ms
    // Ainda em modo host? (QEMU raspi4b: DWC2 so host; ou
    // otg_mode=1 no Pi4 a trocar o USB-C para xHCI.)
    ldr     w0, [x19, #USBG_GINTSTS]
    tst     w0, #1                  // CurMod: 1 = host
    b.ne    usbg_init_hostmode
    // Soft-disconnect outra vez (o reset pode ter limpo DCTL).
    ldr     w0, [x19, #USBG_DCTL]
    orr     w0, w0, #2
    str     w0, [x19, #USBG_DCTL]
    // Slave/PIO: DMA desligado, sem IRQ para o CPU (polling).
    // GINTMSK com os eventos que sondamos: o estado em GINTSTS
    // so e fiavel com a mascara posta em alguns bits (RxFLvl).
    str     wzr, [x19, #USBG_GAHBCFG]
    movz    w0, #14358         // wkup|disconn|conid|outep|inep|enumdone|reset|susp|rxflvl|otg|mismatch
    movk    w0, #45068, lsl #16
    str     w0, [x19, #USBG_GINTMSK]
    // --- FIFOs conforme a profundidade real (GHWCFG3) ---
    ldr     w0, [x19, #USBG_GHWCFG3]
    lsr     w0, w0, #16             // dfifo_depth (palavras)
    cbz     w0, 5f
    cmp     w0, #8192
    b.le    6f
5:  mov     w0, #1024               // valor absurdo: assumir 1024
6:  adrp    x1, usbg_fifo_depth
    add     x1, x1, :lo12:usbg_fifo_depth
    str     w0, [x1]
    cmp     w0, #256
    b.lt    usbg_init_smallfifo
    cmp     w0, #960
    b.ge    usbg_fifo_big
    cmp     w0, #480
    b.ge    usbg_fifo_mid
    // 256..479: RX=128 NPTX=32 EP1=64 EP3=16 (240)
    mov     w21, #128
    mov     w22, #32
    mov     w23, #64
    mov     w24, #16
    b       usbg_fifo_set
usbg_fifo_mid:                      // RX=256 NPTX=64 EP1=128 EP3=32
    mov     w21, #256
    mov     w22, #64
    mov     w23, #128
    mov     w24, #32
    b       usbg_fifo_set
usbg_fifo_big:                      // RX=512 NPTX=128 EP1=256 EP3=64
    mov     w21, #512
    mov     w22, #128
    mov     w23, #256
    mov     w24, #64
usbg_fifo_set:
    str     w21, [x19, #USBG_GRXFSIZ]
    add     w0, w21, w22
    lsl     w1, w21, #16
    orr     w1, w1, w22
    str     w1, [x19, #USBG_GNPTXFSIZ]   // EP0 IN
    lsl     w1, w0, #16
    orr     w1, w1, w23
    str     w1, [x19, #USBG_DIEPTXF1]    // EP1 bulk IN
    add     w0, w0, w23
    lsl     w1, w0, #16
    orr     w1, w1, w24
    str     w1, [x19, #USBG_DIEPTXF3]    // EP3 interrupt IN
    // Flush RX + todos os TX.
    movz    w0, #16
    str     w0, [x19, #USBG_GRSTCTL]
    movz    x20, #41248
    movk    x20, #7, lsl #16
1:  ldr     w0, [x19, #USBG_GRSTCTL]
    tst     w0, #(1 << 4)
    b.eq    2f
    subs    x20, x20, #1
    b.ne    1b
2:  movz    w0, #1056
    str     w0, [x19, #USBG_GRSTCTL]
    movz    x20, #41248
    movk    x20, #7, lsl #16
3:  ldr     w0, [x19, #USBG_GRSTCTL]
    tst     w0, #(1 << 5)
    b.eq    4f
    subs    x20, x20, #1
    b.ne    3b
4:  // DCFG: high-speed, endereco 0, handshake normal.
    str     wzr, [x19, #USBG_DCFG]
    // Mascaras de endpoint: XferCompl (+ SetupDone/StsPhs no OUT).
    mov     w0, #0x3                // XferCompl | EPDisbld
    str     w0, [x19, #USBG_DIEPMSK]
    mov     w0, #0x2B               // XferCompl|EPDisbld|SetupDone|StsPhsRcvd
    str     w0, [x19, #USBG_DOEPMSK]
    // DAINTMSK: IN EP0/1/3, OUT EP0/2.
    movz    w0, #11
    movk    w0, #5, lsl #16
    str     w0, [x19, #USBG_DAINTMSK]
    // Limpar interrupcoes pendentes herdadas.
    movz    w0, #65535
    movk    w0, #65535, lsl #16
    str     w0, [x19, #USBG_GINTSTS]
    // Velocidade por omissao ate EnumDone: HS (bulk 512).
    mov     w0, #512
    adrp    x1, usbg_bulk_mps
    add     x1, x1, :lo12:usbg_bulk_mps
    str     w0, [x1]
    adrp    x1, usbg_speed
    add     x1, x1, :lo12:usbg_speed
    str     wzr, [x1]               // 0 = HS (DSTS.EnumSpd)
    bl      usbg_ep0_arm_setup
    // Ativo e ligado: limpar SftDiscon (pull-up no D+).
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    mov     w0, #1
    str     w0, [x1]
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    str     w0, [x1]                // aguardando host
    ldr     w0, [x19, #USBG_DCTL]
    bic     w0, w0, #2
    str     w0, [x19, #USBG_DCTL]
    mov     w0, #0
    b       usbg_init_ret
usbg_init_nocore:
    mov     w0, #1
    b       usbg_init_fail
usbg_init_hostmode:
    mov     w0, #2
    b       usbg_init_fail
usbg_init_timeout:
    mov     w0, #3
    b       usbg_init_fail
usbg_init_smallfifo:
    mov     w0, #4
usbg_init_fail:
    adrp    x1, usbg_error
    add     x1, x1, :lo12:usbg_error
    str     w0, [x1]
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    str     wzr, [x1]
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    mov     w2, #4
    str     w2, [x1]
usbg_init_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// ------------------------------------------------------------
// Protocolo USB/CDC-ACM (sem MMIO: provavel em Unicorn)
// ------------------------------------------------------------
usbg_proto_reset:
    adrp    x1, usbg_pending_addr
    add     x1, x1, :lo12:usbg_pending_addr
    mov     w0, #-1
    str     w0, [x1]
    adrp    x1, usbg_pending_config
    add     x1, x1, :lo12:usbg_pending_config
    str     w0, [x1]
    adrp    x1, usbg_ep_halt
    add     x1, x1, :lo12:usbg_ep_halt
    str     wzr, [x1]
    adrp    x1, usbg_dtr
    add     x1, x1, :lo12:usbg_dtr
    str     wzr, [x1]
    adrp    x1, usbg_rts
    add     x1, x1, :lo12:usbg_rts
    str     wzr, [x1]
    adrp    x1, usbg_notif_pending
    add     x1, x1, :lo12:usbg_notif_pending
    str     wzr, [x1]
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    str     wzr, [x1]
    ret

// usbg_build_config: w0 = 0 configuracao / 1 other-speed.
// Copia o modelo para usbg_cfg_buf, poe o tipo certo e ajusta
// wMaxPacketSize do bulk a velocidade (HS 512 / FS 64; na
// other-speed, o contrario). -> x0 = buf, w1 = comprimento.
usbg_build_config:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x30, [sp, #16]
    mov     w19, w0
    adrp    x20, usbg_desc_config
    add     x20, x20, :lo12:usbg_desc_config
    adrp    x21, usbg_cfg_buf
    add     x21, x21, :lo12:usbg_cfg_buf
    mov     w2, #75                 // wTotalLength (ver descritor)
1:  sub     w2, w2, #1
    ldrb    w3, [x20, w2, uxtw]
    strb    w3, [x21, w2, uxtw]
    cbnz    w2, 1b
    cbz     w19, 2f
    mov     w3, #7                  // OTHER_SPEED_CONFIGURATION
    strb    w3, [x21, #1]
2:  // bulk MPS: HS se (speed==HS) XOR other_speed
    adrp    x1, usbg_speed
    add     x1, x1, :lo12:usbg_speed
    ldr     w1, [x1]
    cmp     w1, #0
    cset    w1, eq                  // 1 se HS
    eor     w1, w1, w19
    mov     w3, #64
    cbz     w1, 3f
    mov     w3, #512
3:  strh    w3, [x21, #65]          // EP1 bulk IN wMaxPacketSize
    strh    w3, [x21, #72]          // EP2 bulk OUT wMaxPacketSize
    mov     x0, x21
    mov     w1, #75
    ldp     x21, x30, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// usbg_build_string: w0 = indice (1..3) -> x0 = buf, w1 = len.
// Expande ASCII para UTF-16LE com cabecalho de descritor.
usbg_build_string:
    sub     w0, w0, #1
    cmp     w0, #2
    b.hi    9f
    adrp    x1, usbg_str_table
    add     x1, x1, :lo12:usbg_str_table
    lsl     w2, w0, #4              // entradas de 16 bytes
    ldr     x3, [x1, w2, uxtw]      // ponteiro ASCII
    add     w2, w2, #8
    ldr     w4, [x1, w2, uxtw]      // comprimento
    adrp    x0, usbg_str_buf
    add     x0, x0, :lo12:usbg_str_buf
    lsl     w5, w4, #1
    add     w5, w5, #2
    strb    w5, [x0]               // bLength
    mov     w6, #3
    strb    w6, [x0, #1]           // bDescriptorType = string
    mov     w2, #0
1:  cmp     w2, w4
    b.ge    2f
    ldrb    w6, [x3, w2, uxtw]
    add     w7, w2, #1
    lsl     w7, w7, #1
    strh    w6, [x0, w7, uxtw]
    add     w2, w2, #1
    b       1b
2:  mov     w1, w5
    ret
9:  mov     x0, #0
    mov     w1, #0
    ret

// usbg_handle_setup: pacote SETUP em usbg_setup_buf (8 bytes).
// -> w0 = acao (0 stall, 1 dados IN, 2 dados OUT, 3 status IN).
// Dados IN: usbg_ep0_tx_ptr/usbg_ep0_tx_len (ja cortados a
// wLength). Dados OUT: usbg_ep0_rx_expect. Endereco/configuracao
// ficam pendentes ate usbg_status_complete (fim do status).
usbg_handle_setup:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x19, usbg_setup_buf
    add     x19, x19, :lo12:usbg_setup_buf
    ldrb    w20, [x19]              // bmRequestType
    ldrb    w21, [x19, #1]          // bRequest
    ldrh    w22, [x19, #2]          // wValue
    ldrh    w23, [x19, #4]          // wIndex
    ldrh    w24, [x19, #6]          // wLength
    adrp    x1, usbg_setup_count
    add     x1, x1, :lo12:usbg_setup_count
    ldr     w0, [x1]
    add     w0, w0, #1
    str     w0, [x1]
    and     w0, w20, #0x60          // tipo: 0 standard, 0x20 class
    cmp     w0, #0x20
    b.eq    usbg_setup_class
    cbnz    w0, usbg_setup_stall
    // ---- pedidos standard ----
    cmp     w21, #6                 // GET_DESCRIPTOR
    b.eq    usbg_setup_get_desc
    cmp     w21, #5                 // SET_ADDRESS
    b.eq    usbg_setup_set_addr
    cmp     w21, #9                 // SET_CONFIGURATION
    b.eq    usbg_setup_set_config
    cmp     w21, #8                 // GET_CONFIGURATION
    b.eq    usbg_setup_get_config
    cmp     w21, #0                 // GET_STATUS
    b.eq    usbg_setup_get_status
    cmp     w21, #1                 // CLEAR_FEATURE
    b.eq    usbg_setup_feature
    cmp     w21, #3                 // SET_FEATURE
    b.eq    usbg_setup_feature
    cmp     w21, #10                // GET_INTERFACE
    b.eq    usbg_setup_get_iface
    cmp     w21, #11                // SET_INTERFACE
    b.eq    usbg_setup_set_iface
    b       usbg_setup_stall

usbg_setup_get_desc:
    lsr     w0, w22, #8             // tipo de descritor
    and     w1, w22, #0xFF          // indice
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #3
    b.eq    3f
    cmp     w0, #6                  // DEVICE_QUALIFIER
    b.eq    6f
    cmp     w0, #7                  // OTHER_SPEED_CONFIGURATION
    b.eq    7f
    b       usbg_setup_stall
1:  adrp    x0, usbg_desc_device
    add     x0, x0, :lo12:usbg_desc_device
    mov     w1, #18
    b       usbg_setup_in
2:  mov     w0, #0
    bl      usbg_build_config
    b       usbg_setup_in
7:  mov     w0, #1
    bl      usbg_build_config
    b       usbg_setup_in
6:  adrp    x0, usbg_desc_qualifier
    add     x0, x0, :lo12:usbg_desc_qualifier
    mov     w1, #10
    b       usbg_setup_in
3:  cbz     w1, 4f
    mov     w0, w1
    bl      usbg_build_string
    cbz     x0, usbg_setup_stall
    b       usbg_setup_in
4:  adrp    x0, usbg_desc_langid
    add     x0, x0, :lo12:usbg_desc_langid
    mov     w1, #4
    b       usbg_setup_in

usbg_setup_set_addr:
    cmp     w22, #127
    b.hi    usbg_setup_stall
    adrp    x1, usbg_pending_addr
    add     x1, x1, :lo12:usbg_pending_addr
    str     w22, [x1]
    b       usbg_setup_status
usbg_setup_set_config:
    cmp     w22, #1
    b.hi    usbg_setup_stall
    adrp    x1, usbg_pending_config
    add     x1, x1, :lo12:usbg_pending_config
    str     w22, [x1]
    b       usbg_setup_status
usbg_setup_get_config:
    adrp    x0, usbg_ep0_small
    add     x0, x0, :lo12:usbg_ep0_small
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    ldr     w1, [x1]
    strb    w1, [x0]
    mov     w1, #1
    b       usbg_setup_in
usbg_setup_get_status:
    adrp    x0, usbg_ep0_small
    add     x0, x0, :lo12:usbg_ep0_small
    strh    wzr, [x0]
    and     w1, w20, #0x1F          // receptor
    cbz     w1, 1f                  // dispositivo: self-powered
    cmp     w1, #2
    b.ne    2f                      // interface: 0
    // endpoint: bit0 = halt
    mov     w1, w23
    bl      usbg_ep_halt_bit        // w0 = bit ou -1 (x0 preservado? nao)
    cmp     w0, #0
    b.lt    usbg_setup_stall
    adrp    x1, usbg_ep_halt
    add     x1, x1, :lo12:usbg_ep_halt
    ldr     w1, [x1]
    lsr     w1, w1, w0
    and     w1, w1, #1
    adrp    x0, usbg_ep0_small
    add     x0, x0, :lo12:usbg_ep0_small
    strh    w1, [x0]
    b       2f
1:  mov     w1, #1
    strh    w1, [x0]
2:  adrp    x0, usbg_ep0_small
    add     x0, x0, :lo12:usbg_ep0_small
    mov     w1, #2
    b       usbg_setup_in
usbg_setup_feature:
    and     w1, w20, #0x1F
    cmp     w1, #2                  // so endpoint halt
    b.ne    usbg_setup_stall
    cbnz    w22, usbg_setup_stall   // feature 0 = ENDPOINT_HALT
    mov     w1, w23
    bl      usbg_ep_halt_bit
    cmp     w0, #0
    b.lt    usbg_setup_stall
    mov     w1, #1
    lsl     w1, w1, w0
    adrp    x2, usbg_ep_halt
    add     x2, x2, :lo12:usbg_ep_halt
    ldr     w3, [x2]
    cmp     w21, #3                 // SET_FEATURE?
    b.eq    1f
    bic     w3, w3, w1
    b       2f
1:  orr     w3, w3, w1
2:  str     w3, [x2]
    adrp    x2, usbg_ep_halt_dirty
    add     x2, x2, :lo12:usbg_ep_halt_dirty
    mov     w3, #1
    str     w3, [x2]
    b       usbg_setup_status
usbg_setup_get_iface:
    cmp     w23, #1
    b.hi    usbg_setup_stall
    adrp    x0, usbg_ep0_small
    add     x0, x0, :lo12:usbg_ep0_small
    strb    wzr, [x0]
    mov     w1, #1
    b       usbg_setup_in
usbg_setup_set_iface:
    cmp     w23, #1
    b.hi    usbg_setup_stall
    cbnz    w22, usbg_setup_stall   // so altsetting 0
    b       usbg_setup_status

    // ---- pedidos de classe CDC (interface 0) ----
usbg_setup_class:
    and     w0, w20, #0x1F
    cmp     w0, #1                  // receptor interface
    b.ne    usbg_setup_stall
    cbnz    w23, usbg_setup_stall   // interface de comunicacao = 0
    cmp     w21, #0x20              // SET_LINE_CODING
    b.eq    1f
    cmp     w21, #0x21              // GET_LINE_CODING
    b.eq    2f
    cmp     w21, #0x22              // SET_CONTROL_LINE_STATE
    b.eq    3f
    cmp     w21, #0x23              // SEND_BREAK
    b.eq    usbg_setup_status
    b       usbg_setup_stall
1:  cmp     w24, #7
    b.ne    usbg_setup_stall
    adrp    x1, usbg_ep0_rx_expect
    add     x1, x1, :lo12:usbg_ep0_rx_expect
    mov     w0, #7
    str     w0, [x1]
    adrp    x1, usbg_ep0_rx_got
    add     x1, x1, :lo12:usbg_ep0_rx_got
    str     wzr, [x1]
    mov     w0, #2                  // dados OUT
    b       usbg_setup_ret
2:  adrp    x0, usbg_line_coding
    add     x0, x0, :lo12:usbg_line_coding
    mov     w1, #7
    b       usbg_setup_in
3:  and     w0, w22, #1             // DTR
    adrp    x1, usbg_dtr
    add     x1, x1, :lo12:usbg_dtr
    str     w0, [x1]
    lsr     w0, w22, #1
    and     w0, w0, #1              // RTS
    adrp    x1, usbg_rts
    add     x1, x1, :lo12:usbg_rts
    str     w0, [x1]
    adrp    x1, usbg_notif_pending
    add     x1, x1, :lo12:usbg_notif_pending // responder SERIAL_STATE
    mov     w0, #1
    str     w0, [x1]
    b       usbg_setup_status

usbg_setup_in:                      // x0 = dados, w1 = comprimento
    cmp     w1, w24                 // cortar a wLength
    b.le    1f
    mov     w1, w24
1:  adrp    x2, usbg_ep0_tx_ptr
    add     x2, x2, :lo12:usbg_ep0_tx_ptr
    str     x0, [x2]
    adrp    x2, usbg_ep0_tx_len
    add     x2, x2, :lo12:usbg_ep0_tx_len
    str     w1, [x2]
    adrp    x2, usbg_ep0_tx_off
    add     x2, x2, :lo12:usbg_ep0_tx_off
    str     wzr, [x2]
    // ZLP se dados < wLength e multiplo de 64 (fim da fase)
    adrp    x2, usbg_ep0_tx_zlp
    add     x2, x2, :lo12:usbg_ep0_tx_zlp
    str     wzr, [x2]
    cmp     w1, w24
    b.ge    2f
    tst     w1, #63
    b.ne    2f
    mov     w0, #1
    str     w0, [x2]
2:  mov     w0, #1
    b       usbg_setup_ret
usbg_setup_status:
    mov     w0, #3
    b       usbg_setup_ret
usbg_setup_stall:
    mov     w0, #0
usbg_setup_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// usbg_ep_halt_bit: w1 = bEndpointAddress -> w0 = bit em
// usbg_ep_halt (0:EP0, 1:EP1 IN, 2:EP2 OUT, 3:EP3 IN) ou -1.
usbg_ep_halt_bit:
    cmp     w1, #0x00
    b.eq    0f
    cmp     w1, #0x80
    b.eq    0f
    cmp     w1, #0x81
    b.eq    1f
    cmp     w1, #0x02
    b.eq    2f
    cmp     w1, #0x83
    b.eq    3f
    mov     w0, #-1
    ret
0:  mov     w0, #0
    ret
1:  mov     w0, #1
    ret
2:  mov     w0, #2
    ret
3:  mov     w0, #3
    ret

// usbg_ep0_out_done: fase de dados OUT do EP0 terminou
// (usbg_ep0_out_buf/usbg_ep0_rx_got). Aplica SET_LINE_CODING.
// -> w0 = 3 (status IN) sempre: o PC ja mandou os dados.
usbg_ep0_out_done:
    adrp    x1, usbg_ep0_rx_expect
    add     x1, x1, :lo12:usbg_ep0_rx_expect
    ldr     w1, [x1]
    cmp     w1, #7
    b.ne    9f
    adrp    x0, usbg_ep0_out_buf
    add     x0, x0, :lo12:usbg_ep0_out_buf
    adrp    x1, usbg_line_coding
    add     x1, x1, :lo12:usbg_line_coding
    mov     w2, #7
1:  sub     w2, w2, #1
    ldrb    w3, [x0, w2, uxtw]
    strb    w3, [x1, w2, uxtw]
    cbnz    w2, 1b
9:  mov     w0, #3
    ret

// usbg_status_complete: status stage terminado. Aplica endereco
// e configuracao pendentes. -> w0 = bits do que mudou
// (1 endereco, 2 configuracao) para a camada HW programar DCFG
// e endpoints. Sem MMIO aqui.
usbg_status_complete:
    mov     w2, #0
    adrp    x1, usbg_pending_addr
    add     x1, x1, :lo12:usbg_pending_addr
    ldr     w0, [x1]
    cmp     w0, #0
    b.lt    1f
    adrp    x1, usbg_address
    add     x1, x1, :lo12:usbg_address
    str     w0, [x1]
    adrp    x1, usbg_pending_addr
    add     x1, x1, :lo12:usbg_pending_addr
    mov     w0, #-1
    str     w0, [x1]
    orr     w2, w2, #1
1:  adrp    x1, usbg_pending_config
    add     x1, x1, :lo12:usbg_pending_config
    ldr     w0, [x1]
    cmp     w0, #0
    b.lt    2f
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    str     w0, [x1]
    adrp    x1, usbg_pending_config
    add     x1, x1, :lo12:usbg_pending_config
    mov     w0, #-1
    str     w0, [x1]
    orr     w2, w2, #2
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    ldr     w0, [x1]
    cbz     w0, 2f
    adrp    x1, usbg_notif_pending
    add     x1, x1, :lo12:usbg_notif_pending
    mov     w0, #1
    str     w0, [x1]
2:  mov     w0, w2
    ret

// ------------------------------------------------------------
// Camada DWC2 (MMIO, polling, PIO/slave)
// ------------------------------------------------------------
// usbg_ep0_arm_setup: EP0 pronto p/ proximo SETUP.
// DOEPTSIZ0: SUPCnt=3, PktCnt=1, XferSize=8. EP0 IN em NAK.
usbg_ep0_arm_setup:
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    cbz     x0, 9f
    movz    w1, #65535
    movk    w1, #65535, lsl #16
    str     w1, [x0, #(USBG_DIEPCTL + 0x08)]   // DIEPINT0 limpar
    str     w1, [x0, #(USBG_DOEPCTL + 0x08)]   // DOEPINT0 limpar
    movz    w1, #8
    movk    w1, #24584, lsl #16
    str     w1, [x0, #(USBG_DOEPCTL + 0x10)]   // DOEPTSIZ0
    movz    w1, #32768
    movk    w1, #33792, lsl #16
    str     w1, [x0, #USBG_DOEPCTL]
    movz    w1, #32768  // DIEPCTL0: usbaep|snak
    movk    w1, #2048, lsl #16
    str     w1, [x0, #USBG_DIEPCTL]
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    str     wzr, [x1]                // 0 = aguardando SETUP
9:  ret

// usbg_ep0_stall: STALL nos dois sentidos do EP0 e rearma a
// rececao de SETUP (um SETUP novo tem sempre de ser aceite).
usbg_ep0_stall:
    stp     x19, x30, [sp, #-16]!
    adrp    x19, usbg_base
    add     x19, x19, :lo12:usbg_base
    ldr     x19, [x19]
    cbz     x19, 9f
    movz    w1, #32768
    movk    w1, #2064, lsl #16
    str     w1, [x19, #USBG_DIEPCTL]         // usbaep|stall|snak
    movz    w1, #8
    movk    w1, #24584, lsl #16
    str     w1, [x19, #(USBG_DOEPCTL + 0x10)]
    movz    w1, #32768
    movk    w1, #33808, lsl #16
    str     w1, [x19, #USBG_DOEPCTL]         // usbaep|stall|cnak|epena
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    str     wzr, [x1]
9:  ldp     x19, x30, [sp], #16
    ret

// usbg_fifo_write: x0 = base, w1 = ep, x2 = dados, w3 = bytes.
// Escreve palavras (ultima com zeros) na FIFO do endpoint.
usbg_fifo_write:
    add     w3, w3, #3
    lsr     w3, w3, #2              // palavras
    cbz     w3, 9f
    mov     x4, #USBG_FIFO
    lsl     w5, w1, #12
    add     x4, x4, w5, uxtw
    add     x4, x0, x4              // endereco da FIFO
1:  ldr     w5, [x2], #4            // pode ler alem do fim do
    str     w5, [x4]                // buffer: buffers tem folga
    subs    w3, w3, #1
    b.ne    1b
9:  ret

// usbg_ep0_send_chunk: envia o proximo bloco (<=64) da fase de
// dados IN, ou o ZLP final. Sem espaco na FIFO: adia (poll
// tenta outra vez). Marca usbg_ep0_stage=1 (dados IN).
usbg_ep0_send_chunk:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    adrp    x19, usbg_base
    add     x19, x19, :lo12:usbg_base
    ldr     x19, [x19]
    adrp    x1, usbg_ep0_tx_len
    add     x1, x1, :lo12:usbg_ep0_tx_len
    ldr     w20, [x1]
    adrp    x1, usbg_ep0_tx_off
    add     x1, x1, :lo12:usbg_ep0_tx_off
    ldr     w21, [x1]
    sub     w22, w20, w21           // restantes
    cmp     w22, #64
    b.le    1f
    mov     w22, #64
1:  // espaco na FIFO nao-periodica (DTXFSTS0, palavras livres)
    ldr     w0, [x19, #(USBG_DIEPCTL + 0x18)]
    and     w0, w0, #0xFFFF
    add     w1, w22, #3
    lsr     w1, w1, #2
    cmp     w0, w1
    b.lt    9f                      // sem espaco: tentar no poll
    lsl     w0, w22, #0
    orr     w0, w0, #(1 << 19)      // PktCnt=1
    str     w0, [x19, #(USBG_DIEPCTL + 0x10)]   // DIEPTSIZ0
    movz    w0, #32768
    movk    w0, #33792, lsl #16
    str     w0, [x19, #USBG_DIEPCTL]            // usbaep|cnak|epena
    adrp    x2, usbg_ep0_tx_ptr
    add     x2, x2, :lo12:usbg_ep0_tx_ptr
    ldr     x2, [x2]
    add     x2, x2, w21, uxtw
    mov     x0, x19
    mov     w1, #0
    mov     w3, w22
    bl      usbg_fifo_write
    add     w21, w21, w22
    adrp    x1, usbg_ep0_tx_off
    add     x1, x1, :lo12:usbg_ep0_tx_off
    str     w21, [x1]
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    mov     w0, #1
    str     w0, [x1]
9:  ldp     x21, x22, [sp, #16]
    ldp     x23, x30, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// usbg_ep0_status_in: pacote de status vazio (IN).
usbg_ep0_status_in:
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    movz    w1, #0
    movk    w1, #8, lsl #16
    str     w1, [x0, #(USBG_DIEPCTL + 0x10)]
    movz    w1, #32768
    movk    w1, #33792, lsl #16
    str     w1, [x0, #USBG_DIEPCTL]
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    mov     w2, #3                  // status IN
    str     w2, [x1]
    ret

// usbg_ep0_status_out_arm: aguardar status OUT vazio do PC
// (SUPCnt=3 para um SETUP novo poder abortar a transferencia).
usbg_ep0_status_out_arm:
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    movz    w1, #0
    movk    w1, #24584, lsl #16
    str     w1, [x0, #(USBG_DOEPCTL + 0x10)]
    movz    w1, #32768
    movk    w1, #33792, lsl #16
    str     w1, [x0, #USBG_DOEPCTL]
    movz    w1, #32768
    movk    w1, #2048, lsl #16
    str     w1, [x0, #USBG_DIEPCTL] // EP0 IN em NAK
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    mov     w2, #4                  // status OUT
    str     w2, [x1]
    ret

// usbg_ep0_data_out_arm: aguardar usbg_ep0_rx_expect bytes.
usbg_ep0_data_out_arm:
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    adrp    x1, usbg_ep0_rx_expect
    add     x1, x1, :lo12:usbg_ep0_rx_expect
    ldr     w1, [x1]
    add     w2, w1, #63
    lsr     w2, w2, #6              // pacotes de 64
    lsl     w2, w2, #19
    orr     w1, w1, w2
    movz    w2, #0         // SUPCnt=3
    movk    w2, #24576, lsl #16
    orr     w1, w1, w2
    str     w1, [x0, #(USBG_DOEPCTL + 0x10)]
    movz    w1, #32768
    movk    w1, #33792, lsl #16
    str     w1, [x0, #USBG_DOEPCTL]
    movz    w1, #32768
    movk    w1, #2048, lsl #16
    str     w1, [x0, #USBG_DIEPCTL]
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    mov     w2, #2                  // dados OUT
    str     w2, [x1]
    ret

// usbg_apply_config_hw: programa EP1/EP2/EP3 conforme
// usbg_configured (chamado apos SET_CONFIGURATION).
usbg_apply_config_hw:
    stp     x19, x30, [sp, #-16]!
    adrp    x19, usbg_base
    add     x19, x19, :lo12:usbg_base
    ldr     x19, [x19]
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    ldr     w1, [x1]
    cbz     w1, usbg_cfg_off
    adrp    x1, usbg_bulk_mps
    add     x1, x1, :lo12:usbg_bulk_mps
    ldr     w2, [x1]
    // EP1 IN bulk, TX FIFO 1, toggle DATA0
    mov     w0, w2
    orr     w0, w0, #(1 << 15)
    orr     w0, w0, #(2 << 18)
    orr     w0, w0, #(1 << 21)
    orr     w0, w0, #(1 << 28)
    orr     w0, w0, #(1 << 27)
    str     w0, [x19, #(USBG_DIEPCTL + 0x20)]
    // EP3 IN interrupt 64, TX FIFO 3
    mov     w0, #64
    orr     w0, w0, #(1 << 15)
    orr     w0, w0, #(3 << 18)
    orr     w0, w0, #(3 << 21)
    orr     w0, w0, #(1 << 28)
    orr     w0, w0, #(1 << 27)
    str     w0, [x19, #(USBG_DIEPCTL + 0x60)]
    // EP2 OUT bulk, toggle DATA0; armar ja
    mov     w0, w2
    orr     w0, w0, #(1 << 15)
    orr     w0, w0, #(2 << 18)
    orr     w0, w0, #(1 << 28)
    orr     w0, w0, #(1 << 27)
    str     w0, [x19, #(USBG_DOEPCTL + 0x40)]
    adrp    x1, usbg_bulk_in_busy
    add     x1, x1, :lo12:usbg_bulk_in_busy
    str     wzr, [x1]
    adrp    x1, usbg_notif_busy
    add     x1, x1, :lo12:usbg_notif_busy
    str     wzr, [x1]
    bl      usbg_bulk_out_arm
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    mov     w0, #3
    str     w0, [x1]
    b       9f
usbg_cfg_off:
    movz    w0, #(PIA_BASE_ASM & 0xFFFF)
    movk    w0, #((PIA_BASE_ASM >> 16) & 0xFFFF), lsl #16
    str     w0, [x19, #(USBG_DIEPCTL + 0x20)]
    str     w0, [x19, #(USBG_DIEPCTL + 0x60)]
    str     w0, [x19, #(USBG_DOEPCTL + 0x40)]
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    mov     w0, #2
    str     w0, [x1]
9:  ldp     x19, x30, [sp], #16
    ret

// usbg_bulk_out_arm: EP2 pronto p/ um pacote (se houver espaco
// no anel RX; senao fica em NAK ate o poll rearmar).
usbg_bulk_out_arm:
    adrp    x0, usbg_rx_count
    add     x0, x0, :lo12:usbg_rx_count
    ldr     w0, [x0]
    adrp    x1, usbg_bulk_mps
    add     x1, x1, :lo12:usbg_bulk_mps
    ldr     w1, [x1]
    add     w0, w0, w1
    cmp     w0, #USBG_RX_SIZE
    b.gt    1f
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    lsl     w2, w1, #0
    orr     w2, w2, #(1 << 19)      // PktCnt=1, XferSize=mps
    str     w2, [x0, #(USBG_DOEPCTL + 0x40 + 0x10)]
    mov     w2, w1
    orr     w2, w2, #(1 << 15)
    orr     w2, w2, #(2 << 18)
    orr     w2, w2, #(1 << 26)
    orr     w2, w2, #(1 << 31)
    str     w2, [x0, #(USBG_DOEPCTL + 0x40)]
    adrp    x1, usbg_bulk_out_armed
    add     x1, x1, :lo12:usbg_bulk_out_armed
    mov     w2, #1
    str     w2, [x1]
    ret
1:  adrp    x1, usbg_bulk_out_armed
    add     x1, x1, :lo12:usbg_bulk_out_armed
    str     wzr, [x1]
    ret

// usbg_bulk_in_try: se EP1 livre e ha dados no anel TX, envia
// um pacote (<= mps). Sem espera: conclusao via DIEPINT1.
usbg_bulk_in_try:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    adrp    x1, usbg_bulk_in_busy
    add     x1, x1, :lo12:usbg_bulk_in_busy
    ldr     w1, [x1]
    cbnz    w1, 9f
    adrp    x1, usbg_tx_count
    add     x1, x1, :lo12:usbg_tx_count
    ldr     w20, [x1]
    cbz     w20, 9f
    adrp    x19, usbg_base
    add     x19, x19, :lo12:usbg_base
    ldr     x19, [x19]
    adrp    x1, usbg_bulk_mps
    add     x1, x1, :lo12:usbg_bulk_mps
    ldr     w21, [x1]
    cmp     w20, w21
    b.le    1f
    mov     w20, w21
1:  // espaco na TX FIFO 1 (palavras)
    ldr     w0, [x19, #(USBG_DIEPCTL + 0x20 + 0x18)]
    and     w0, w0, #0xFFFF
    add     w1, w20, #3
    lsr     w1, w1, #2
    cmp     w0, w1
    b.lt    9f
    // copiar do anel para buffer linear (pacote pode dar a volta)
    adrp    x22, usbg_tx_head
    add     x22, x22, :lo12:usbg_tx_head
    ldr     w22, [x22]
    adrp    x23, usbg_bulk_buf
    add     x23, x23, :lo12:usbg_bulk_buf
    mov     w2, #0
2:  cmp     w2, w20
    b.ge    3f
    add     w3, w22, w2
    and     w3, w3, #(USBG_TX_SIZE - 1)
    adrp    x4, usbg_tx_buf
    add     x4, x4, :lo12:usbg_tx_buf
    ldrb    w3, [x4, w3, uxtw]
    strb    w3, [x23, w2, uxtw]
    add     w2, w2, #1
    b       2b
3:  orr     w0, w20, #(1 << 19)
    str     w0, [x19, #(USBG_DIEPCTL + 0x20 + 0x10)]  // DIEPTSIZ1
    mov     w0, w21
    orr     w0, w0, #(1 << 15)
    orr     w0, w0, #(2 << 18)
    orr     w0, w0, #(1 << 21)
    orr     w0, w0, #(1 << 26)
    orr     w0, w0, #(1 << 31)
    str     w0, [x19, #(USBG_DIEPCTL + 0x20)]         // DIEPCTL1
    mov     x0, x19
    mov     w1, #1
    mov     x2, x23
    mov     w3, w20
    bl      usbg_fifo_write
    // avancar cabeca do anel
    add     w22, w22, w20
    and     w22, w22, #(USBG_TX_SIZE - 1)
    adrp    x1, usbg_tx_head
    add     x1, x1, :lo12:usbg_tx_head
    str     w22, [x1]
    adrp    x1, usbg_tx_count
    add     x1, x1, :lo12:usbg_tx_count
    ldr     w0, [x1]
    sub     w0, w0, w20
    str     w0, [x1]
    adrp    x1, usbg_tx_sent
    add     x1, x1, :lo12:usbg_tx_sent
    ldr     x0, [x1]
    add     x0, x0, w20, uxtw
    str     x0, [x1]
    adrp    x1, usbg_bulk_in_busy
    add     x1, x1, :lo12:usbg_bulk_in_busy
    mov     w0, #1
    str     w0, [x1]
9:  ldp     x21, x22, [sp, #16]
    ldp     x23, x30, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// usbg_notif_try: notificacao SERIAL_STATE (DCD+DSR) no EP3.
usbg_notif_try:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, usbg_notif_pending
    add     x1, x1, :lo12:usbg_notif_pending
    ldr     w1, [x1]
    cbz     w1, 9f
    adrp    x1, usbg_notif_busy
    add     x1, x1, :lo12:usbg_notif_busy
    ldr     w1, [x1]
    cbnz    w1, 9f
    adrp    x19, usbg_base
    add     x19, x19, :lo12:usbg_base
    ldr     x19, [x19]
    ldr     w0, [x19, #(USBG_DIEPCTL + 0x60 + 0x18)]
    and     w0, w0, #0xFFFF
    cmp     w0, #3                  // 10 bytes = 3 palavras
    b.lt    9f
    mov     w0, #10
    orr     w0, w0, #(1 << 19)
    str     w0, [x19, #(USBG_DIEPCTL + 0x60 + 0x10)]
    mov     w0, #64
    orr     w0, w0, #(1 << 15)
    orr     w0, w0, #(3 << 18)
    orr     w0, w0, #(3 << 21)
    orr     w0, w0, #(1 << 26)
    orr     w0, w0, #(1 << 31)
    str     w0, [x19, #(USBG_DIEPCTL + 0x60)]
    mov     x0, x19
    mov     w1, #3
    adrp    x2, usbg_notif_data
    add     x2, x2, :lo12:usbg_notif_data
    mov     w3, #10
    bl      usbg_fifo_write
    adrp    x1, usbg_notif_pending
    add     x1, x1, :lo12:usbg_notif_pending
    str     wzr, [x1]
    adrp    x1, usbg_notif_busy
    add     x1, x1, :lo12:usbg_notif_busy
    mov     w0, #1
    str     w0, [x1]
9:  ldp     x19, x30, [sp], #16
    ret

// usbg_apply_halt_hw: aplica usbg_ep_halt aos registos (apos
// SET/CLEAR_FEATURE). Limpar halt repoe o toggle DATA0.
usbg_apply_halt_hw:
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    adrp    x1, usbg_ep_halt
    add     x1, x1, :lo12:usbg_ep_halt
    ldr     w1, [x1]
    adrp    x2, usbg_bulk_mps
    add     x2, x2, :lo12:usbg_bulk_mps
    ldr     w2, [x2]
    // EP1 IN
    mov     w3, w2
    orr     w3, w3, #(1 << 15)
    orr     w3, w3, #(2 << 18)
    orr     w3, w3, #(1 << 21)
    tst     w1, #2
    b.eq    1f
    orr     w3, w3, #(1 << 20)      // stall
    orr     w3, w3, #(1 << 27)
    b       2f
1:  orr     w3, w3, #(1 << 28)      // setd0pid
    orr     w3, w3, #(1 << 27)
2:  str     w3, [x0, #(USBG_DIEPCTL + 0x20)]
    // EP2 OUT
    mov     w3, w2
    orr     w3, w3, #(1 << 15)
    orr     w3, w3, #(2 << 18)
    tst     w1, #4
    b.eq    3f
    orr     w3, w3, #(1 << 20)
    orr     w3, w3, #(1 << 27)
    str     w3, [x0, #(USBG_DOEPCTL + 0x40)]
    adrp    x1, usbg_bulk_out_armed
    add     x1, x1, :lo12:usbg_bulk_out_armed
    str     wzr, [x1]
    b       4f
3:  orr     w3, w3, #(1 << 28)
    orr     w3, w3, #(1 << 27)
    str     w3, [x0, #(USBG_DOEPCTL + 0x40)]
    stp     x19, x30, [sp, #-16]!
    bl      usbg_bulk_out_arm
    ldp     x19, x30, [sp], #16
4:  ret

// ------------------------------------------------------------
// usbg_poll_hw: maquina de estados do gadget. Limitado a 64
// eventos por chamada; nunca espera pelo PC. Chamado de
// usbg_poll (travao de tempo), de usbg_console_putc quando o
// anel TX enche e diretamente pelos testes Unicorn.
// ------------------------------------------------------------
usbg_poll_hw:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    ldr     w1, [x1]
    cbz     w1, usbg_poll_ret
    adrp    x2, usbg_in_poll
    add     x2, x2, :lo12:usbg_in_poll
    ldr     w1, [x2]
    cbnz    w1, usbg_poll_ret       // reentrada (putc/excecao)
    mov     w1, #1
    str     w1, [x2]
    adrp    x19, usbg_base
    add     x19, x19, :lo12:usbg_base
    ldr     x19, [x19]
    mov     w24, #64                // orcamento de eventos
usbg_poll_loop:
    cbz     w24, usbg_poll_tail
    sub     w24, w24, #1
    ldr     w20, [x19, #USBG_GINTSTS]
    // limpar bits tratados (W1C); RxFLvl/INep/OUTep sao estado
    movz    w0, #14342
    movk    w0, #45056, lsl #16
    and     w0, w0, w20
    cbz     w0, 1f
    str     w0, [x19, #USBG_GINTSTS]
1:  tst     w20, #(1 << 12)         // USBReset
    b.ne    usbg_poll_reset
    tst     w20, #(1 << 13)         // EnumDone
    b.ne    usbg_poll_enum
    tst     w20, #(1 << 29)         // Disconnect
    b.ne    usbg_poll_disconn
    tst     w20, #(1 << 4)          // RxFLvl: pacote na FIFO RX
    b.ne    usbg_poll_rx
    tst     w20, #(1 << 18)         // IN endpoint interrupt
    b.ne    usbg_poll_inep
    tst     w20, #(1 << 19)         // OUT endpoint interrupt
    b.ne    usbg_poll_outep
    b       usbg_poll_tail

usbg_poll_reset:
    adrp    x1, usbg_reset_count
    add     x1, x1, :lo12:usbg_reset_count
    ldr     w0, [x1]
    add     w0, w0, #1
    str     w0, [x1]
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    str     wzr, [x1]
    adrp    x1, usbg_address
    add     x1, x1, :lo12:usbg_address
    str     wzr, [x1]
    adrp    x1, usbg_bulk_in_busy
    add     x1, x1, :lo12:usbg_bulk_in_busy
    str     wzr, [x1]
    adrp    x1, usbg_notif_busy
    add     x1, x1, :lo12:usbg_notif_busy
    str     wzr, [x1]
    bl      usbg_proto_reset
    // DCFG endereco 0 outra vez
    ldr     w0, [x19, #USBG_DCFG]
    bic     w0, w0, #0x7F0
    str     w0, [x19, #USBG_DCFG]
    bl      usbg_ep0_arm_setup
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    mov     w0, #1
    str     w0, [x1]
    b       usbg_poll_loop

usbg_poll_enum:
    ldr     w0, [x19, #USBG_DSTS]
    lsr     w0, w0, #1
    and     w0, w0, #3              // EnumSpd: 0=HS 1=FS 2=LS 3=FS
    adrp    x1, usbg_speed
    add     x1, x1, :lo12:usbg_speed
    str     w0, [x1]
    mov     w1, #64
    cbnz    w0, 1f
    mov     w1, #512
1:  adrp    x2, usbg_bulk_mps
    add     x2, x2, :lo12:usbg_bulk_mps
    str     w1, [x2]
    bl      usbg_ep0_arm_setup
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    ldr     w0, [x1]
    cmp     w0, #3
    b.eq    usbg_poll_loop
    mov     w0, #2
    str     w0, [x1]
    b       usbg_poll_loop

usbg_poll_disconn:
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    str     wzr, [x1]
    adrp    x1, usbg_address
    add     x1, x1, :lo12:usbg_address
    str     wzr, [x1]
    adrp    x1, usbg_bulk_in_busy
    add     x1, x1, :lo12:usbg_bulk_in_busy
    str     wzr, [x1]
    adrp    x1, usbg_notif_busy
    add     x1, x1, :lo12:usbg_notif_busy
    str     wzr, [x1]
    bl      usbg_proto_reset
    bl      usbg_ep0_arm_setup
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    mov     w0, #1
    str     w0, [x1]
    b       usbg_poll_loop

    // --- FIFO RX: um pacote de estado por volta ---
usbg_poll_rx:
    ldr     w21, [x19, #USBG_GRXSTSP]   // pop
    and     w22, w21, #0xF              // epnum
    lsr     w23, w21, #4
    and     w23, w23, #0x7FF            // bcnt
    lsr     w0, w21, #17
    and     w0, w0, #0xF                // pktsts
    cmp     w0, #6                      // SETUP data
    b.eq    usbg_rx_setup
    cmp     w0, #4                      // SETUP complete
    b.eq    usbg_rx_setup_done
    cmp     w0, #2                      // OUT data
    b.eq    usbg_rx_out
    cmp     w0, #3                      // OUT transfer complete
    b.eq    usbg_rx_out_done
    b       usbg_poll_loop              // global OUT NAK etc.: pop chega

usbg_rx_setup:
    // 8 bytes da FIFO EP0 para usbg_setup_buf
    adrp    x1, usbg_setup_buf
    add     x1, x1, :lo12:usbg_setup_buf
    ldr     w0, [x19, #USBG_FIFO]
    str     w0, [x1]
    ldr     w0, [x19, #USBG_FIFO]
    str     w0, [x1, #4]
    b       usbg_poll_loop

usbg_rx_setup_done:
    bl      usbg_handle_setup
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #3
    b.eq    3f
    bl      usbg_ep0_stall
    b       usbg_poll_loop
1:  bl      usbg_ep0_send_chunk
    b       usbg_poll_loop
2:  bl      usbg_ep0_data_out_arm
    b       usbg_poll_loop
3:  bl      usbg_ep0_status_in
    b       usbg_poll_loop

usbg_rx_out:
    cbz     w23, usbg_poll_loop         // pacote vazio (status)
    cmp     w22, #0
    b.eq    usbg_rx_out_ep0
    cmp     w22, #2
    b.eq    usbg_rx_out_ep2
    // endpoint inesperado: drenar e descartar
    mov     x1, #USBG_FIFO
    lsl     w2, w22, #12
    add     x1, x1, w2, uxtw
    add     x1, x19, x1
    add     w23, w23, #3
    lsr     w23, w23, #2
1:  ldr     w0, [x1]
    subs    w23, w23, #1
    b.ne    1b
    b       usbg_poll_loop

usbg_rx_out_ep0:
    adrp    x1, usbg_ep0_rx_got
    add     x1, x1, :lo12:usbg_ep0_rx_got
    ldr     w2, [x1]
    adrp    x3, usbg_ep0_out_buf
    add     x3, x3, :lo12:usbg_ep0_out_buf
    add     x3, x3, w2, uxtw
    add     w2, w2, w23
    cmp     w2, #64
    b.le    1f
    mov     w2, #64
1:  adrp    x1, usbg_ep0_rx_got
    add     x1, x1, :lo12:usbg_ep0_rx_got
    str     w2, [x1]
    add     w23, w23, #3
    lsr     w23, w23, #2
2:  ldr     w0, [x19, #USBG_FIFO]
    str     w0, [x3], #4
    subs    w23, w23, #1
    b.ne    2b
    b       usbg_poll_loop

usbg_rx_out_ep2:
    adrp    x1, usbg_rx_received
    add     x1, x1, :lo12:usbg_rx_received
    ldr     x0, [x1]
    add     x0, x0, w23, uxtw
    str     x0, [x1]
    // palavras da FIFO EP2 para o anel RX (byte a byte no fim)
    mov     w2, #0                      // bytes ja copiados
1:  cmp     w2, w23
    b.ge    3f
    ldr     w0, [x19, #(USBG_FIFO + 0x2000)]
    mov     w3, #0                      // byte dentro da palavra
2:  cmp     w3, #4
    b.ge    6f
    add     w4, w2, w3
    cmp     w4, w23
    b.ge    6f
    lsl     w6, w3, #3
    lsr     w5, w0, w6
    and     w5, w5, #0xFF
    // enfileirar (espaco garantido pelo arm; se cheio, conta)
    adrp    x6, usbg_rx_count
    add     x6, x6, :lo12:usbg_rx_count
    ldr     w7, [x6]
    cmp     w7, #USBG_RX_SIZE
    b.ge    4f
    add     w7, w7, #1
    str     w7, [x6]
    adrp    x6, usbg_rx_tail
    add     x6, x6, :lo12:usbg_rx_tail
    ldr     w7, [x6]
    adrp    x8, usbg_rx_buf
    add     x8, x8, :lo12:usbg_rx_buf
    strb    w5, [x8, w7, uxtw]
    add     w7, w7, #1
    and     w7, w7, #(USBG_RX_SIZE - 1)
    str     w7, [x6]
    b       5f
4:  adrp    x6, usbg_rx_dropped
    add     x6, x6, :lo12:usbg_rx_dropped
    ldr     w7, [x6]
    add     w7, w7, #1
    str     w7, [x6]
5:  add     w3, w3, #1
    b       2b
6:  add     w2, w2, #4
    b       1b
3:  // rearmar EP2 se houver espaco (senao NAK ate drenar)
    adrp    x1, usbg_bulk_out_armed
    add     x1, x1, :lo12:usbg_bulk_out_armed
    str     wzr, [x1]
    bl      usbg_bulk_out_arm
    b       usbg_poll_loop

usbg_rx_out_done:
    cmp     w22, #0
    b.ne    usbg_poll_loop
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    ldr     w0, [x1]
    cmp     w0, #2                      // dados OUT (line coding)
    b.eq    1f
    cmp     w0, #4                      // status OUT
    b.eq    2f
    b       usbg_poll_loop
1:  bl      usbg_ep0_out_done
    bl      usbg_ep0_status_in
    b       usbg_poll_loop
2:  bl      usbg_status_complete
    bl      usbg_apply_pending_hw
    bl      usbg_ep0_arm_setup
    b       usbg_poll_loop

    // --- interrupcoes IN ---
usbg_poll_inep:
    ldr     w21, [x19, #USBG_DAINT]
    tst     w21, #1                     // EP0 IN
    b.ne    usbg_inep0
    tst     w21, #2                     // EP1 IN
    b.ne    usbg_inep1
    tst     w21, #8                     // EP3 IN
    b.ne    usbg_inep3
    b       usbg_poll_tail
usbg_inep0:
    ldr     w0, [x19, #(USBG_DIEPCTL + 0x08)]
    str     w0, [x19, #(USBG_DIEPCTL + 0x08)]   // limpar DIEPINT0
    tst     w0, #1                      // XferCompl
    b.eq    usbg_poll_loop
    adrp    x1, usbg_ep0_stage
    add     x1, x1, :lo12:usbg_ep0_stage
    ldr     w0, [x1]
    cmp     w0, #1                      // dados IN
    b.eq    1f
    cmp     w0, #3                      // status IN
    b.eq    2f
    b       usbg_poll_loop
1:  adrp    x1, usbg_ep0_tx_off
    add     x1, x1, :lo12:usbg_ep0_tx_off
    ldr     w0, [x1]
    adrp    x1, usbg_ep0_tx_len
    add     x1, x1, :lo12:usbg_ep0_tx_len
    ldr     w1, [x1]
    cmp     w0, w1
    b.lt    3f                          // mais blocos
    adrp    x1, usbg_ep0_tx_zlp
    add     x1, x1, :lo12:usbg_ep0_tx_zlp
    ldr     w0, [x1]
    cbz     w0, 4f
    str     wzr, [x1]
    // ZLP final: tx_len=tx_off, enviar bloco vazio
    bl      usbg_ep0_send_chunk
    b       usbg_poll_loop
3:  bl      usbg_ep0_send_chunk
    b       usbg_poll_loop
4:  bl      usbg_ep0_status_out_arm
    b       usbg_poll_loop
2:  bl      usbg_status_complete
    bl      usbg_apply_pending_hw
    bl      usbg_ep0_arm_setup
    b       usbg_poll_loop
usbg_inep1:
    ldr     w0, [x19, #(USBG_DIEPCTL + 0x20 + 0x08)]
    str     w0, [x19, #(USBG_DIEPCTL + 0x20 + 0x08)]
    tst     w0, #1
    b.eq    usbg_poll_loop
    adrp    x1, usbg_bulk_in_busy
    add     x1, x1, :lo12:usbg_bulk_in_busy
    str     wzr, [x1]
    b       usbg_poll_loop
usbg_inep3:
    ldr     w0, [x19, #(USBG_DIEPCTL + 0x60 + 0x08)]
    str     w0, [x19, #(USBG_DIEPCTL + 0x60 + 0x08)]
    tst     w0, #1
    b.eq    usbg_poll_loop
    adrp    x1, usbg_notif_busy
    add     x1, x1, :lo12:usbg_notif_busy
    str     wzr, [x1]
    b       usbg_poll_loop

    // --- interrupcoes OUT (limpar; dados tratados via RX FIFO) ---
usbg_poll_outep:
    ldr     w21, [x19, #USBG_DAINT]
    tst     w21, #(1 << 16)             // EP0 OUT
    b.eq    1f
    ldr     w0, [x19, #(USBG_DOEPCTL + 0x08)]
    str     w0, [x19, #(USBG_DOEPCTL + 0x08)]
1:  tst     w21, #(1 << 18)             // EP2 OUT
    b.eq    usbg_poll_loop
    ldr     w0, [x19, #(USBG_DOEPCTL + 0x40 + 0x08)]
    str     w0, [x19, #(USBG_DOEPCTL + 0x40 + 0x08)]
    b       usbg_poll_loop

usbg_poll_tail:
    // trabalho pendente sem interrupcao nova
    adrp    x1, usbg_ep_halt_dirty
    add     x1, x1, :lo12:usbg_ep_halt_dirty
    ldr     w0, [x1]
    cbz     w0, 1f
    str     wzr, [x1]
    bl      usbg_apply_halt_hw
1:  adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    ldr     w0, [x1]
    cbz     w0, 2f
    bl      usbg_notif_try
    bl      usbg_bulk_in_try
    adrp    x1, usbg_bulk_out_armed
    add     x1, x1, :lo12:usbg_bulk_out_armed
    ldr     w0, [x1]
    cbnz    w0, 2f
    bl      usbg_bulk_out_arm           // drenou: rearmar EP2
2:  adrp    x1, usbg_in_poll
    add     x1, x1, :lo12:usbg_in_poll
    str     wzr, [x1]
usbg_poll_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// usbg_apply_pending_hw: w0 = bits de usbg_status_complete.
usbg_apply_pending_hw:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    tst     w19, #1
    b.eq    1f
    adrp    x0, usbg_base
    add     x0, x0, :lo12:usbg_base
    ldr     x0, [x0]
    ldr     w1, [x0, #USBG_DCFG]
    bic     w1, w1, #0x7F0
    adrp    x2, usbg_address
    add     x2, x2, :lo12:usbg_address
    ldr     w2, [x2]
    orr     w1, w1, w2, lsl #4
    str     w1, [x0, #USBG_DCFG]
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    ldr     w1, [x1]
    cmp     w1, #3
    b.eq    1f
    mov     w1, #2
    adrp    x2, usbg_state
    add     x2, x2, :lo12:usbg_state
    str     w1, [x2]
1:  tst     w19, #2
    b.eq    2f
    bl      usbg_apply_config_hw
2:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Registo de depuracao em memoria / arquivo (alternativa Pi 3)
// ------------------------------------------------------------
// dbg_log_save: w0 = 1 silencioso. Lineariza o anel e grava
// "depuracao.log" na raiz do PiOSFS (cartao SD) via
// fs_write_path. -> w0 = 0 ok, !=0 erro do fs_write_path.
// Nota honesta: pen USB nao serve - nao ha driver de
// armazenamento USB host (so HID/LAN9514); o cartao e o meio.
dbg_log_save:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x30, [sp, #32]
    mov     w23, w0
    adrp    x1, dbg_log_count
    add     x1, x1, :lo12:dbg_log_count
    ldr     w20, [x1]               // bytes no anel
    adrp    x1, dbg_log_head
    add     x1, x1, :lo12:dbg_log_head
    ldr     w21, [x1]
    adrp    x22, dbg_log_linear
    add     x22, x22, :lo12:dbg_log_linear
    mov     w2, #0
1:  cmp     w2, w20
    b.ge    2f
    add     w3, w21, w2
    and     w3, w3, #(USBG_LOG_SIZE - 1)
    adrp    x4, dbg_log_buf
    add     x4, x4, :lo12:dbg_log_buf
    ldrb    w3, [x4, w3, uxtw]
    strb    w3, [x22, w2, uxtw]
    add     w2, w2, #1
    b       1b
2:  adrp    x0, dbg_log_name
    add     x0, x0, :lo12:dbg_log_name
    mov     x1, x22
    mov     w2, w20
    bl      fs_write_path
    mov     w19, w0
    cbnz    w19, 3f
    adrp    x1, dbg_log_total
    add     x1, x1, :lo12:dbg_log_total
    ldr     x0, [x1]
    adrp    x1, dbg_log_saved_total
    add     x1, x1, :lo12:dbg_log_saved_total
    str     x0, [x1]
3:  cbnz    w23, 9f
    cbz     w19, 4f
    adrp    x0, msg_log_save_fail
    add     x0, x0, :lo12:msg_log_save_fail
    bl      print_string
    mov     w0, w19
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       9f
4:  adrp    x0, msg_log_saved
    add     x0, x0, :lo12:msg_log_saved
    bl      print_string
    mov     w0, w20
    bl      print_dec
    adrp    x0, msg_log_saved2
    add     x0, x0, :lo12:msg_log_saved2
    bl      print_string
9:  mov     w0, w19
    ldp     x21, x22, [sp, #16]
    ldp     x23, x30, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// dbg_log_autosave_poll: chamado do ciclo da shell (ponto
// seguro, sem fs a meio). Se "log auto" estiver ligado e houver
// dados novos, grava no maximo a cada 30 s. Falha desliga o auto
// (sem cartao/PiOSFS nao vale a pena insistir em silencio).
dbg_log_autosave_poll:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, dbg_log_auto
    add     x1, x1, :lo12:dbg_log_auto
    ldr     w1, [x1]
    cbz     w1, 9f
    adrp    x1, dbg_log_total
    add     x1, x1, :lo12:dbg_log_total
    ldr     x2, [x1]
    adrp    x1, dbg_log_saved_total
    add     x1, x1, :lo12:dbg_log_saved_total
    ldr     x3, [x1]
    cmp     x2, x3
    b.eq    9f
    mrs     x2, cntpct_el0
    mrs     x3, cntfrq_el0
    cbz     x3, 9f
    mov     x4, #30
    mul     x3, x3, x4
    adrp    x1, dbg_log_last_save
    add     x1, x1, :lo12:dbg_log_last_save
    ldr     x4, [x1]
    sub     x4, x2, x4
    cmp     x4, x3
    b.lt    9f
    str     x2, [x1]
    mov     w0, #1
    bl      dbg_log_save
    cbz     w0, 9f
    adrp    x1, dbg_log_auto
    add     x1, x1, :lo12:dbg_log_auto
    str     wzr, [x1]
    adrp    x0, msg_log_auto_off
    add     x0, x0, :lo12:msg_log_auto_off
    bl      print_string
9:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Estado / comandos da shell
// ------------------------------------------------------------
usbg_print_boot_line:
    stp     x19, x30, [sp, #-16]!
    mov     w19, #PIOS_BOARD_ASM
    cmp     w19, #3
    b.eq    3f
    adrp    x1, usbg_active
    add     x1, x1, :lo12:usbg_active
    ldr     w1, [x1]
    cbz     w1, 1f
    adrp    x0, msg_usbg_boot_on
    add     x0, x0, :lo12:msg_usbg_boot_on
    bl      print_string
    b       9f
1:  adrp    x0, msg_usbg_boot_err
    add     x0, x0, :lo12:msg_usbg_boot_err
    bl      print_string
    adrp    x1, usbg_error
    add     x1, x1, :lo12:usbg_error
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_boot_err2
    add     x0, x0, :lo12:msg_usbg_boot_err2
    bl      print_string
    b       9f
3:  adrp    x0, msg_usbg_boot_pi3
    add     x0, x0, :lo12:msg_usbg_boot_pi3
    bl      print_string
9:  ldp     x19, x30, [sp], #16
    ret

usbg_print_status:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, msg_usbg_status
    add     x0, x0, :lo12:msg_usbg_status
    bl      print_string
    mov     w0, #PIOS_BOARD_ASM
    bl      print_dec
    adrp    x0, msg_usbg_base
    add     x0, x0, :lo12:msg_usbg_base
    bl      print_string
    adrp    x1, usbg_base
    add     x1, x1, :lo12:usbg_base
    ldr     x0, [x1]
    bl      print_hex
    adrp    x0, msg_usbg_state
    add     x0, x0, :lo12:msg_usbg_state
    bl      print_string
    adrp    x1, usbg_state
    add     x1, x1, :lo12:usbg_state
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_err
    add     x0, x0, :lo12:msg_usbg_err
    bl      print_string
    adrp    x1, usbg_error
    add     x1, x1, :lo12:usbg_error
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_addr
    add     x0, x0, :lo12:msg_usbg_addr
    bl      print_string
    adrp    x1, usbg_address
    add     x1, x1, :lo12:usbg_address
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_cfg
    add     x0, x0, :lo12:msg_usbg_cfg
    bl      print_string
    adrp    x1, usbg_configured
    add     x1, x1, :lo12:usbg_configured
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_speed
    add     x0, x0, :lo12:msg_usbg_speed
    bl      print_string
    adrp    x1, usbg_speed
    add     x1, x1, :lo12:usbg_speed
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_dtr
    add     x0, x0, :lo12:msg_usbg_dtr
    bl      print_string
    adrp    x1, usbg_dtr
    add     x1, x1, :lo12:usbg_dtr
    ldr     w0, [x1]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    adrp    x0, msg_usbg_counts
    add     x0, x0, :lo12:msg_usbg_counts
    bl      print_string
    adrp    x1, usbg_setup_count
    add     x1, x1, :lo12:usbg_setup_count
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_resets
    add     x0, x0, :lo12:msg_usbg_resets
    bl      print_string
    adrp    x1, usbg_reset_count
    add     x1, x1, :lo12:usbg_reset_count
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_sent
    add     x0, x0, :lo12:msg_usbg_sent
    bl      print_string
    adrp    x1, usbg_tx_sent
    add     x1, x1, :lo12:usbg_tx_sent
    ldr     x0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_recv
    add     x0, x0, :lo12:msg_usbg_recv
    bl      print_string
    adrp    x1, usbg_rx_received
    add     x1, x1, :lo12:usbg_rx_received
    ldr     x0, [x1]
    bl      print_dec
    adrp    x0, msg_usbg_drop
    add     x0, x0, :lo12:msg_usbg_drop
    bl      print_string
    adrp    x1, usbg_tx_dropped
    add     x1, x1, :lo12:usbg_tx_dropped
    ldr     w0, [x1]
    bl      print_dec
    mov     w0, #'/'
    bl      putc
    adrp    x1, usbg_rx_dropped
    add     x1, x1, :lo12:usbg_rx_dropped
    ldr     w0, [x1]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    // registos crus (se houver base): prova p/ depurar no PC
    adrp    x19, usbg_base
    add     x19, x19, :lo12:usbg_base
    ldr     x19, [x19]
    cbz     x19, 1f
    adrp    x0, msg_usbg_regs
    add     x0, x0, :lo12:msg_usbg_regs
    bl      print_string
    ldr     w0, [x19, #USBG_GSNPSID]
    bl      print_hex
    adrp    x0, msg_usbg_gint
    add     x0, x0, :lo12:msg_usbg_gint
    bl      print_string
    ldr     w0, [x19, #USBG_GINTSTS]
    bl      print_hex
    adrp    x0, msg_usbg_gotg
    add     x0, x0, :lo12:msg_usbg_gotg
    bl      print_string
    ldr     w0, [x19, #USBG_GOTGCTL]
    bl      print_hex
    adrp    x0, msg_usbg_dsts
    add     x0, x0, :lo12:msg_usbg_dsts
    bl      print_string
    ldr     w0, [x19, #USBG_DSTS]
    bl      print_hex
    mov     w0, #'\n'
    bl      putc
1:  adrp    x0, msg_log_status
    add     x0, x0, :lo12:msg_log_status
    bl      print_string
    adrp    x1, dbg_log_count
    add     x1, x1, :lo12:dbg_log_count
    ldr     w0, [x1]
    bl      print_dec
    adrp    x0, msg_log_total
    add     x0, x0, :lo12:msg_log_total
    bl      print_string
    adrp    x1, dbg_log_total
    add     x1, x1, :lo12:dbg_log_total
    ldr     x0, [x1]
    bl      print_dec
    adrp    x0, msg_log_auto
    add     x0, x0, :lo12:msg_log_auto
    bl      print_string
    adrp    x1, dbg_log_auto
    add     x1, x1, :lo12:dbg_log_auto
    ldr     w0, [x1]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    ldp     x19, x30, [sp], #16
    ret

// cmd_usbgadget: linha em line_buffer (boot.S).
cmd_usbgadget:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbg_desligar
    add     x1, x1, :lo12:str_cmd_usbg_desligar
    bl      strcmp
    cbz     w0, 1f
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbg_ligar
    add     x1, x1, :lo12:str_cmd_usbg_ligar
    bl      strcmp
    cbz     w0, 2f
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_usbg_otg
    add     x1, x1, :lo12:str_cmd_usbg_otg
    bl      strcmp
    cbz     w0, 3f
    bl      usbg_print_status       // "usbgadget" / "... status"
    b       9f
1:  bl      usbg_stop
    adrp    x0, msg_usbg_off
    add     x0, x0, :lo12:msg_usbg_off
    bl      print_string
    b       9f
2:  mov     w0, #0
    bl      usbg_start
    b       4f
3:  mov     w0, #1
    bl      usbg_start
4:  cbz     w0, 5f
    mov     w19, w0
    cmp     w19, #7
    b.eq    6f
    cmp     w19, #6
    b.eq    7f
    adrp    x0, msg_usbg_start_fail
    add     x0, x0, :lo12:msg_usbg_start_fail
    bl      print_string
    mov     w0, w19
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       9f
5:  adrp    x0, msg_usbg_on
    add     x0, x0, :lo12:msg_usbg_on
    bl      print_string
    b       9f
6:  adrp    x0, msg_usbg_pi3_no
    add     x0, x0, :lo12:msg_usbg_pi3_no
    bl      print_string
    b       9f
7:  adrp    x0, msg_usbg_busy
    add     x0, x0, :lo12:msg_usbg_busy
    bl      print_string
9:  ldp     x19, x30, [sp], #16
    ret

// cmd_log: "log" estado+cauda, "log salvar", "log auto".
cmd_log:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_log_salvar
    add     x1, x1, :lo12:str_cmd_log_salvar
    bl      strcmp
    cbz     w0, 1f
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    adrp    x1, str_cmd_log_auto
    add     x1, x1, :lo12:str_cmd_log_auto
    bl      strcmp
    cbz     w0, 2f
    bl      usbg_print_status
    // cauda do registo (ultimos 512 bytes), sem re-registar
    adrp    x0, msg_log_tail
    add     x0, x0, :lo12:msg_log_tail
    bl      print_string
    adrp    x1, dbg_log_suppress
    add     x1, x1, :lo12:dbg_log_suppress
    mov     w0, #1
    str     w0, [x1]
    adrp    x1, dbg_log_count
    add     x1, x1, :lo12:dbg_log_count
    ldr     w19, [x1]
    cmp     w19, #512
    b.le    3f
    mov     w19, #512
3:  adrp    x1, dbg_log_tail
    add     x1, x1, :lo12:dbg_log_tail
    ldr     w2, [x1]
    sub     w2, w2, w19
    and     w2, w2, #(USBG_LOG_SIZE - 1)
    mov     w3, #0
4:  cmp     w3, w19
    b.ge    5f
    add     w4, w2, w3
    and     w4, w4, #(USBG_LOG_SIZE - 1)
    adrp    x5, dbg_log_buf
    add     x5, x5, :lo12:dbg_log_buf
    ldrb    w0, [x5, w4, uxtw]
    stp     w2, w3, [sp, #-16]!
    bl      putc
    ldp     w2, w3, [sp], #16
    add     w3, w3, #1
    b       4b
5:  adrp    x1, dbg_log_suppress
    add     x1, x1, :lo12:dbg_log_suppress
    str     wzr, [x1]
    mov     w0, #'\n'
    bl      putc
    b       9f
1:  mov     w0, #0
    bl      dbg_log_save
    b       9f
2:  adrp    x1, dbg_log_auto
    add     x1, x1, :lo12:dbg_log_auto
    ldr     w0, [x1]
    eor     w0, w0, #1
    str     w0, [x1]
    cbz     w0, 6f
    adrp    x0, msg_log_auto_on
    add     x0, x0, :lo12:msg_log_auto_on
    bl      print_string
    mov     w0, #0
    bl      dbg_log_save            // grava ja e prova o caminho
    b       9f
6:  adrp    x0, msg_log_auto_off2
    add     x0, x0, :lo12:msg_log_auto_off2
    bl      print_string
9:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Descritores CDC-ACM
// ------------------------------------------------------------
.section .rodata,"a",@progbits
.align 3
usbg_desc_device:
    .byte 18, 1                     // bLength, DEVICE
    .hword 0x0200                   // bcdUSB 2.0
    .byte 0xEF, 0x02, 0x01          // classe IAD (composite)
    .byte 64                        // bMaxPacketSize0
    .hword 0x1209, 0x5049           // VID/PID provisorios
    .hword 0x0100                   // bcdDevice 1.00
    .byte 1, 2, 3                   // iManufacturer/iProduct/iSerial
    .byte 1                         // bNumConfigurations
usbg_desc_qualifier:
    .byte 10, 6                     // bLength, DEVICE_QUALIFIER
    .hword 0x0200
    .byte 0xEF, 0x02, 0x01
    .byte 64
    .byte 1, 0
usbg_desc_langid:
    .byte 4, 3
    .hword 0x0416                   // pt-BR
// Configuracao (75 bytes). Offsets p/ patch de MPS: EP1=65 EP2=72.
usbg_desc_config:
    .byte 9, 2                      // CONFIGURATION
    .hword 75                       // wTotalLength
    .byte 2, 1, 0                   // interfaces, valor, iConfiguration
    .byte 0xC0                      // self-powered (alimentar a parte)
    .byte 0                         // bMaxPower (0 mA do barramento)
    // IAD: interfaces 0-1, CDC ACM
    .byte 8, 11, 0, 2, 0x02, 0x02, 0x01, 0
    // Interface 0: comunicacao ACM, 1 endpoint
    .byte 9, 4, 0, 0, 1, 0x02, 0x02, 0x01, 0
    .byte 5, 0x24, 0x00, 0x10, 0x01 // Header CDC 1.10
    .byte 5, 0x24, 0x01, 0x00, 1    // Call Management -> iface 1
    .byte 4, 0x24, 0x02, 0x02       // ACM: line coding/control
    .byte 5, 0x24, 0x06, 0, 1       // Union: mestre 0, escrava 1
    // EP3 IN interrupt (notificacoes)
    .byte 7, 5, 0x83, 0x03
    .hword 64
    .byte 16                        // bInterval
    // Interface 1: dados, 2 endpoints
    .byte 9, 4, 1, 0, 2, 0x0A, 0x00, 0x00, 0
    // EP1 IN bulk
    .byte 7, 5, 0x81, 0x02
    .hword 512
    .byte 0
    // EP2 OUT bulk
    .byte 7, 5, 0x02, 0x02
    .hword 512
    .byte 0
usbg_desc_config_end:
usbg_notif_data:
    .byte 0xA1, 0x20                // SERIAL_STATE
    .hword 0, 0, 2                  // wValue, wIndex, wLength
    .hword 0x0003                   // DCD + DSR
    .byte 0, 0                      // folga p/ leitura de palavra
usbg_str_manufacturer: .asciz "tiagoclc"
usbg_str_product:      .asciz "PiOS-ASM Depuracao USB"
usbg_str_serial:       .asciz "pios-asm-0001"
.align 3
usbg_str_table:
    .quad usbg_str_manufacturer
    .word 8, 0
    .quad usbg_str_product
    .word 22, 0
    .quad usbg_str_serial
    .word 13, 0
dbg_log_name: .asciz "depuracao.log"
str_cmd_usbgadget:       .asciz "usbgadget"
str_cmd_usbg_status:     .asciz "usbgadget status"
str_cmd_usbg_ligar:      .asciz "usbgadget ligar"
str_cmd_usbg_otg:        .asciz "usbgadget otg"
str_cmd_usbg_desligar:   .asciz "usbgadget desligar"
str_cmd_log:             .asciz "log"
str_cmd_log_salvar:      .asciz "log salvar"
str_cmd_log_auto:        .asciz "log auto"
msg_usbg_boot_on:    .asciz "Depuracao USB (CDC-ACM) ativa no USB-C: ligue ao PC e abra a porta serie USB (docs/DEPURACAO-USB.md).\n"
msg_usbg_boot_err:   .asciz "Depuracao USB (CDC-ACM) nao arrancou (erro "
msg_usbg_boot_err2:  .asciz "; comando usbgadget mostra os registos). Serie GPIO continua ativa.\n"
msg_usbg_boot_pi3:   .asciz "Depuracao: Pi 3B nao tem USB gadget (hub LAN9514); registo em memoria ativo (log salvar -> depuracao.log), serie GPIO ao vivo.\n"
msg_usbg_status:     .asciz "USB gadget CDC-ACM: placa Pi "
msg_usbg_base:       .asciz " base=0x"
msg_usbg_state:      .asciz " estado="
msg_usbg_err:        .asciz " erro="
msg_usbg_addr:       .asciz " endereco="
msg_usbg_cfg:        .asciz " configurado="
msg_usbg_speed:      .asciz " enumspd="
msg_usbg_dtr:        .asciz " dtr="
msg_usbg_counts:     .asciz "  setups="
msg_usbg_resets:     .asciz " resets="
msg_usbg_sent:       .asciz " enviados="
msg_usbg_recv:       .asciz " recebidos="
msg_usbg_drop:       .asciz " descartados tx/rx="
msg_usbg_regs:       .asciz "  GSNPSID=0x"
msg_usbg_gint:       .asciz " GINTSTS=0x"
msg_usbg_gotg:       .asciz " GOTGCTL=0x"
msg_usbg_dsts:       .asciz " DSTS=0x"
msg_log_status:      .asciz "Registo depuracao: bytes="
msg_log_total:       .asciz " total="
msg_log_auto:        .asciz " auto="
msg_log_tail:        .asciz "--- cauda do registo ---\n"
msg_log_saved:       .asciz "Registo gravado em depuracao.log ("
msg_log_saved2:      .asciz " bytes, PiOSFS no cartao).\n"
msg_log_save_fail:   .asciz "Falha ao gravar depuracao.log (erro "
msg_log_auto_on:     .asciz "Registo automatico ligado (grava depuracao.log a cada 30 s se houver dados novos).\n"
msg_log_auto_off:    .asciz "Registo automatico desligado: falha ao gravar depuracao.log.\n"
msg_log_auto_off2:   .asciz "Registo automatico desligado.\n"
msg_usbg_on:         .asciz "USB gadget ligado no USB-C (CDC-ACM). Abra a porta serie USB no PC.\n"
msg_usbg_off:        .asciz "USB gadget desligado (soft-disconnect).\n"
msg_usbg_start_fail: .asciz "USB gadget nao arrancou (erro "
msg_usbg_pi3_no:     .asciz "Pi 3B/3B+: sem USB gadget - o DWC2 esta atras do hub LAN9514 e o micro-USB e so alimentacao. Alternativas: log salvar (depuracao.log no cartao) ou serie GPIO 14/15. So Zero/Zero 2 W/3A+ tem OTG: usbgadget otg (desliga o host USB/HID do mesmo controlador).\n"
msg_usbg_busy:       .asciz "Host USB/HID ativo no mesmo DWC2: reinicie sem executar usb/net antes de ligar o gadget.\n"

// ------------------------------------------------------------
// Dados
// ------------------------------------------------------------
.section .data,"aw",@progbits
.align 3
usbg_line_coding:
    .word 115200                    // dwDTERate
    .byte 0, 0, 8                   // 1 stop, sem paridade, 8 bits
    .byte 0, 0, 0, 0, 0             // folga p/ leitura de palavra

.section .bss,"aw",@nobits
.align 3
usbg_base:           .quad 0
usbg_last_poll:      .quad 0
usbg_tx_sent:        .quad 0
usbg_rx_received:    .quad 0
dbg_log_total:       .quad 0
dbg_log_saved_total: .quad 0
dbg_log_last_save:   .quad 0
usbg_active:         .word 0
usbg_state:          .word 0
usbg_error:          .word 0
usbg_configured:     .word 0
usbg_address:        .word 0
usbg_speed:          .word 0
usbg_bulk_mps:       .word 0
usbg_gsnpsid:        .word 0
usbg_ghwcfg2:        .word 0
usbg_ghwcfg3:        .word 0
usbg_fifo_depth:     .word 0
usbg_in_poll:        .word 0
usbg_ep0_stage:      .word 0
usbg_ep0_tx_len:     .word 0
usbg_ep0_tx_off:     .word 0
usbg_ep0_tx_zlp:     .word 0
usbg_ep0_rx_expect:  .word 0
usbg_ep0_rx_got:     .word 0
usbg_pending_addr:   .word 0
usbg_pending_config: .word 0
usbg_ep_halt:        .word 0
usbg_ep_halt_dirty:  .word 0
usbg_dtr:            .word 0
usbg_rts:            .word 0
usbg_notif_pending:  .word 0
usbg_notif_busy:     .word 0
usbg_bulk_in_busy:   .word 0
usbg_bulk_out_armed: .word 0
usbg_setup_count:    .word 0
usbg_reset_count:    .word 0
usbg_tx_head:        .word 0
usbg_tx_tail:        .word 0
usbg_tx_count:       .word 0
usbg_tx_dropped:     .word 0
usbg_rx_head:        .word 0
usbg_rx_tail:        .word 0
usbg_rx_count:       .word 0
usbg_rx_dropped:     .word 0
dbg_log_head:        .word 0
dbg_log_tail:        .word 0
dbg_log_count:       .word 0
dbg_log_auto:        .word 0
dbg_log_suppress:    .word 0
.align 3
usbg_ep0_tx_ptr:     .quad 0
usbg_setup_buf:      .space 16
usbg_ep0_small:      .space 16
usbg_ep0_out_buf:    .space 72
usbg_cfg_buf:        .space 96
usbg_str_buf:        .space 128
usbg_bulk_buf:       .space 520
usbg_tx_buf:         .space USBG_TX_SIZE
usbg_rx_buf:         .space USBG_RX_SIZE
dbg_log_buf:         .space USBG_LOG_SIZE
dbg_log_linear:      .space USBG_LOG_SIZE
.section .text,"ax",@progbits
