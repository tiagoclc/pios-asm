.section .text,"ax",@progbits
// ============================================================
// net.S - Rede: Ethernet USB (LAN9514/SMSC95xx), Wi-Fi
// FullMAC CYW43438/43455/43456 (SDIO, driver em wifi.S,
// supplicant do anfitriao WPA2 sem idsup em wifi_wpa.S,
// integracao na seccao 2) e Bluetooth
// BCM43438 (HCI H4 sobre mini-UART). 100% assembly AArch64.
//
// NUNCA TESTADO EM HARDWARE (sem Pi fisico disponivel).
// Sequencias de registos seguem o driver smsc95xx do Linux /
// U-Boot e a documentacao conhecida do BCM2837, com timeouts
// em todas as esperas. Pode precisar de depuracao no 1o arranque.
//
// INTEGRACAO (a fazer em boot.S/Makefile, fora deste ficheiro):
//   1. Em boot.S, DEPOIS de .include "usb.S", acrescentar:
//          .include "net.S"
//      (usa print_string/putc/print_dec de boot.S, delay_ms e
//       sd_set_clock_div/sd_ready de sd.S, e as primitivas
//       usb_* de usb.S; por isso tem de vir depois de todos)
//   2. Makefile: acrescentar net.S as dependencias de kernel8.img
//   3. Comandos shell sugeridos (strcmp + bl, como os outros):
//          "net"  -> bl cmd_net   (init se preciso + DHCP + estado)
//          "wifi" -> bl cmd_wifi  (wifi_probe + wifi_status_print)
//          "bt"   -> bl cmd_bt    (bt_probe + bt_status_print)
//      e linhas correspondentes no msg_help.
//   4. net_poll: chamar regularmente para responder a ARP/ping
//      e avancar o DHCP. Sitios bons: no ciclo da GUI junto a
//      usb_poll_gui, e na shell (exige trocar uart_getc
//      bloqueante por uart_try_getc num ciclo com net_poll).
//      Sem isso, o DHCP so avanca dentro de cmd_net (que faz
//      polling ate ~20s) e ARP/ping so respondem nesse periodo.
//
// API:
//   net_init          w0=0 ok, 1 sem dispositivo USB/Ethernet,
//                     2 erro de registos/PHY. Inicia DHCP (async).
//   net_poll          processa RX (ARP/ICMP/DHCP), verifica link
//                     (max 2x/s) e retransmite DHCP. Nao bloqueia
//                     alem de uma transferencia bulk por frame.
//                     Devolve w0 = frames processados.
//   TCP (seccao 1b): tcp_connect/tcp_send/tcp_recv/
//     tcp_close/tcp_abort, uma ligacao, nao-bloqueante;
//     cmd_tcp p/ shell ("tcp <IP ou nome> <porta> [texto]").
//   DNS (seccao 1b, v0.7): net_resolve(x0=nome, x1=saida IP)
//     -> w0=0 ok, 1 nome invalido, 2 sem rede, 3 tempo
//     esgotado, 4 erro do servidor, 5 sem registo A/invalido,
//     6 cancelado, 7 ocupado. Bloqueante (net_poll interno,
//     max ~6 s); servidor = DNS do DHCP ou 8.8.8.8 de reserva;
//     cache de 4 nomes com TTL. So A/IPv4, segue CNAME.
//   net_status_print  MAC/IP/link/contadores via print_string.
//   cmd_net           wrapper p/ shell (init + espera DHCP + estado)
//   Variaveis: net_ready (1 = IP configurado), net_ip/net_mask/
//     net_gw/net_dns (4 bytes, ordem de rede), net_mac (6 bytes),
//     net_link, net_speed (10/100), net_duplex, net_dev_addr,
//     net_rx_count, net_tx_count, net_dhcp_state
//     (0 parado, 1 discover, 2 request, 3 concluido).
//   wifi_probe        w0=0 detetado, 1 nao responde, 2 erro parcial
//   wifi_status_print / cmd_wifi
//   bt_probe          w0=0 ok, 1 sem resposta HCI
//   bt_status_print / cmd_bt
//
// Wi-Fi v0.12 (frente F): adaptador SDIO por placa, firmware
// de /Sistema/Firmware, scan/join assincronos, um meio de
// cada vez (net_iface_active 0/1 Ethernet/2 Wi-Fi), DHCP ou
// estatico do Wi-Fi, auto-ligar apos login. NADA provado em
// hardware real; constantes [HW] por confirmar na placa.
//
// CONFLITOS DE HARDWARE (importante):
// - Ethernet: e um dispositivo USB atras do hub LAN9514
//   (porta interna 1 do hub, high-speed). Partilha o canal 0
//   do DWC2 com o HID: polling sequencial, sem DMA concorrente.
//   net_init chama cmd_usb se o USB ainda nao estiver pronto.
//   Re-correr o comando "usb" re-enumera tudo; depois disso
//   correr "net" outra vez (net_init relocaliza o dispositivo).
// - Wi-Fi: o CYW43438 esta ligado ao controlador EMMC/SDHCI
//   (0x3F300000) pelos GPIO34-39 em ALT3 (SD1) - NAO pelos
//   GPIO48-53, que sao o microSD (SDHOST em ALT0, ou EMMC em
//   ALT3 como faz sd.S). Como so ha um EMMC, ou ele serve o
//   microSD (GPIO48-53 ALT3, sd.S) ou o Wi-Fi (GPIO34-39
//   ALT3): wifi_probe reencaminha os pinos, poe sd_ready=0 e
//   o microSD fica inacessivel ate ao proximo comando SD
//   (sd_init reencaminha de volta e reinicializa o cartao,
//   matando qualquer estado do Wi-Fi). Comutacao exige sempre
//   reinicializar o lado que se quer usar.
// - Bluetooth: o chip esta nos GPIO30-33 (CTS/RTS/TXD/RXD).
//   PL011 (UART0) chega la em ALT3 e a mini-UART (UART1) em
//   ALT5 - as duas chegam. A consola esta no PL011 GPIO14/15,
//   por isso o BT usa aqui a mini-UART GPIO32/33 ALT5 (+
//   CTS/RTS GPIO30/31 ALT5, sem flow control automatico por
//   agora) e a consola nao mexe. Preco: o baud da mini-UART
//   depende do core clock; assumimos 250 MHz, o que o
//   config.txt atual garante com enable_uart=1 (o firmware
//   fixa core_freq=250). Se um dia tirarem enable_uart ou
//   mudarem core_freq, o divisor em bt_uart_init tem de mudar
//   ou troca-se: consola p/ mini-UART GPIO14/15 ALT5 e BT p/
//   PL011 GPIO32/33 ALT3 (exige mexer em uart_init/putc/getc
//   de boot.S: base AUX 0x3F215000 + divisor p/ consola, e
//   PL011 com IBRD/FBRD p/ 115200 nos GPIO32/33 p/ o BT).
// - WL_ON/BT_ON nao sao GPIOs do SoC no Pi 3B: sao pinos de
//   um expansor controlado pelo firmware VideoCore, via
//   mailbox (tag 0x00038041, pinos 128=BT_ON, 129=WL_ON).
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
.ifndef MBOX_BASE
.if PIOS_BOARD_ASM == 4
.equ MBOX_BASE, 0xFE00B880
.elseif PIOS_BOARD_ASM == 5
.equ MBOX_BASE, 0x107C013880
.else
.equ MBOX_BASE, 0x3F00B880
.endif
.endif

.equ NET_GPIO_BASE, PERIPHERAL_BASE + 0x200000
.equ NET_MBOX_BASE, MBOX_BASE
// Controlador SDIO do Wi-Fi por placa (docs/WIFI.md):
// Pi 3 Arasan 0x3F300000, Pi 4 Arasan 0xFE300000 (o microSD
// esta no EMMC2 0xFE340000), Pi 5 SDHCI BCM2712 0x1001100000
// (cfg em +0x400; nao e RP1). Registos compativeis SDHCI.
.if PIOS_BOARD_ASM == 5
.equ NET_WIFI_HOST_BASE, 0x1001100000
.else
.equ NET_WIFI_HOST_BASE, PERIPHERAL_BASE + 0x300000
.endif
.equ NET_EMMC_BASE, NET_WIFI_HOST_BASE
.equ NET_AUX_BASE,  PERIPHERAL_BASE + 0x215000

// ------------------------------------------------------------
// Utilitarios gerais
// ------------------------------------------------------------

// net_now_ms: devolve x0 = milissegundos desde o arranque
net_now_ms:
    mrs     x0, cntpct_el0
    mrs     x1, cntfrq_el0
    mov     x2, #1000
    mul     x0, x0, x2
    udiv    x0, x0, x1
    ret

// net_memcpy: x0=dst x1=src x2=len (preserva x19-x28)
net_memcpy:
    cbz     x2, 2f
    mov     x3, #0
1:  ldrb    w4, [x1, x3]
    strb    w4, [x0, x3]
    add     x3, x3, #1
    cmp     x3, x2
    b.lt    1b
2:  ret

// net_memset: x0=dst w1=byte x2=len
net_memset:
    cbz     x2, 2f
    mov     x3, #0
1:  strb    w1, [x0, x3]
    add     x3, x3, #1
    cmp     x3, x2
    b.lt    1b
2:  ret

// net_mem_eq: x0=a x1=b x2=len -> w0=1 se iguais
net_mem_eq:
    mov     x3, #0
1:  cmp     x3, x2
    b.ge    2f
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    3f
    add     x3, x3, #1
    b       1b
2:  mov     w0, #1
    ret
3:  mov     w0, #0
    ret

// net_csum16: x0=ptr w1=len -> w0 = soma dobrada (sem
// complemento) das palavras big-endian; len impar trata o
// ultimo byte como byte alto. Para gravar: complemento e
// guardar big-endian. Para verificar: resultado == 0xFFFF.
net_csum16:
    mov     w2, #0                  // soma
    mov     w3, #0                  // i
1:  add     w4, w3, #1
    cmp     w4, w1
    b.ge    2f
    ldrb    w5, [x0, x3]
    ldrb    w6, [x0, x4]
    orr     w5, w6, w5, lsl #8
    add     w2, w2, w5
    add     w3, w3, #2
    b       1b
2:  cmp     w3, w1
    b.ge    3f
    ldrb    w5, [x0, x3]
    add     w2, w2, w5, lsl #8
3:  // dobrar carries
    lsr     w4, w2, #16
    and     w2, w2, #0xFFFF
    add     w2, w2, w4
    lsr     w4, w2, #16
    add     w2, w2, w4
    and     w0, w2, #0xFFFF
    ret

// net_store_csum: x0=ptr do campo, w1=soma dobrada;
// grava o complemento em big-endian
net_store_csum:
    mvn     w1, w1
    lsr     w2, w1, #8
    strb    w2, [x0]
    strb    w1, [x0, #1]
    ret

// net_print_hex8: w0 = byte, imprime 2 digitos hex
net_print_hex8:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    lsr     w0, w19, #4
    bl      net_print_hex_digit
    mov     w0, w19
    bl      net_print_hex_digit
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

net_print_hex_digit:
    stp     x29, x30, [sp, #-16]!
    and     w0, w0, #0xF
    cmp     w0, #10
    b.lt    1f
    add     w0, w0, #('a' - 10)
    b       2f
1:  add     w0, w0, #'0'
2:  bl      putc
    ldp     x29, x30, [sp], #16
    ret

// net_print_hex16: w0 = valor, imprime 4 digitos hex
net_print_hex16:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    mov     w19, w0
    lsr     w0, w19, #8
    bl      net_print_hex8
    mov     w0, w19
    bl      net_print_hex8
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// net_print_mac: x0 = ponteiro p/ 6 bytes
net_print_mac:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cbz     w20, 2f
    mov     w0, #':'
    bl      putc
2:  ldrb    w0, [x19, x20]
    bl      net_print_hex8
    add     w20, w20, #1
    cmp     w20, #6
    b.lt    1b
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// net_print_ip: x0 = ponteiro p/ 4 bytes (ordem de rede)
net_print_ip:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, #0
1:  cbz     w20, 2f
    mov     w0, #'.'
    bl      putc
2:  ldrb    w0, [x19, x20]
    bl      print_dec
    add     w20, w20, #1
    cmp     w20, #4
    b.lt    1b
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// GPIO helpers (BCM2837)
// Codigos FSEL: entrada=0 saida=1 ALT0=4 ALT1=5 ALT2=6
//               ALT3=7 ALT4=3 ALT5=2
// ------------------------------------------------------------

// net_gpio_fsel: w0=pino w1=codigo de funcao (Pi 3/4;
// Pi 5 nao tem GPFSEL no SoC: nao faz nada, ver wifi_probe)
net_gpio_fsel:
.if PIOS_BOARD_ASM == 5
    ret
.else
    movz    x2, #(GPIO_BASE & 0xFFFF)
    movk    x2, #((GPIO_BASE >> 16) & 0xFFFF), lsl #16
    movk    x2, #((GPIO_BASE >> 32) & 0xFFFF), lsl #32
    mov     w3, #10
    udiv    w4, w0, w3
    msub    w5, w4, w3, w0
    mov     w6, #3
    mul     w5, w5, w6              // deslocamento do campo
    lsl     w4, w4, #2              // offset do registo
    add     x2, x2, w4, uxtw
    ldr     w7, [x2]
    mov     w8, #7
    lsl     w8, w8, w5
    bic     w7, w7, w8
    lsl     w1, w1, w5
    orr     w7, w7, w1
    str     w7, [x2]
    ret
.endif

// net_gpio_pull: w0=pino w1=modo (0 nenhum, 1 pull-down,
// 2 pull-up). Pi 3: sequencia GPPUD/GPPUDCLK. Pi 4
// (BCM2711): registos GPPUPPDN0..3 (GPIO+0xE4, 2 bits/pino,
// 0=nenhum 1=up 2=down -- up/down trocados face ao GPPUD).
// Pi 5: GPIO do SoC e pinctrl brcmstb, nao GPFSEL/GPPUD:
// nao escrever registos desconhecidos (estado honesto).
net_gpio_pull:
.if PIOS_BOARD_ASM == 5
    ret
.elseif PIOS_BOARD_ASM == 4
    movz    x2, #(GPIO_BASE & 0xFFFF)
    movk    x2, #((GPIO_BASE >> 16) & 0xFFFF), lsl #16
    movk    x2, #((GPIO_BASE >> 32) & 0xFFFF), lsl #32
    add     x2, x2, #0xE4           // GPPUPPDN0
    lsr     w3, w0, #4              // registo = pino/16
    add     x2, x2, w3, uxtw #2
    and     w3, w0, #15
    lsl     w3, w3, #1              // deslocamento 2 bits
    // modo nosso -> GPPUPPDN: 0->0, 1(down)->2, 2(up)->1
    cmp     w1, #1
    b.ne    1f
    mov     w1, #2
    b       2f
1:  cmp     w1, #2
    b.ne    2f
    mov     w1, #1
2:  ldr     w4, [x2]
    mov     w5, #3
    lsl     w5, w5, w3
    bic     w4, w4, w5
    lsl     w1, w1, w3
    orr     w4, w4, w1
    str     w4, [x2]
    ret
.else
    movz    x2, #(GPIO_BASE & 0xFFFF)
    movk    x2, #((GPIO_BASE >> 16) & 0xFFFF), lsl #16
    movk    x2, #((GPIO_BASE >> 32) & 0xFFFF), lsl #32
    str     w1, [x2, #0x94]         // GPPUD
    mov     x3, #150
1:  subs    x3, x3, #1
    b.ne    1b
    cmp     w0, #32
    b.ge    2f
    mov     w4, #1
    lsl     w4, w4, w0
    str     w4, [x2, #0x98]         // GPPUDCLK0
    b       3f
2:  sub     w0, w0, #32
    mov     w4, #1
    lsl     w4, w4, w0
    str     w4, [x2, #0x9C]         // GPPUDCLK1
3:  mov     x3, #150
1:  subs    x3, x3, #1
    b.ne    1b
    str     wzr, [x2, #0x94]
    str     wzr, [x2, #0x98]
    str     wzr, [x2, #0x9C]
    ret
.endif

// ------------------------------------------------------------
// Mailbox VideoCore (property tags, canal 8), com timeouts.
// net_mbox_call: x0 = buffer (16 bytes alinhado, ja preenchido
// com tamanho/codigo/tags). Devolve w0=0 se a resposta for
// 0x80000000, senao 1. O buffer fica com a resposta.
// ------------------------------------------------------------
net_mbox_call:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    orr     x1, x19, #0xC0000000    // alias do barramento GPU
    orr     x1, x1, #8              // canal 8
    movz    x2, #(MBOX_BASE & 0xFFFF)
    movk    x2, #((MBOX_BASE >> 16) & 0xFFFF), lsl #16
    movk    x2, #((MBOX_BASE >> 32) & 0xFFFF), lsl #32
    movz    x3, #16960
    movk    x3, #15, lsl #16
1:  ldr     w4, [x2, #0x18]         // STATUS
    tst     w4, #(1 << 31)          // FULL?
    b.eq    2f
    subs    x3, x3, #1
    b.ne    1b
    b       net_mbox_fail
2:  str     w1, [x2, #0x20]         // WRITE
    movz    x3, #16960
    movk    x3, #15, lsl #16
3:  ldr     w4, [x2, #0x18]
    tst     w4, #(1 << 30)          // EMPTY?
    b.ne    4f
    ldr     w4, [x2, #0x00]         // READ
    and     w5, w4, #0xF
    cmp     w5, #8
    b.eq    5f
4:  subs    x3, x3, #1
    b.ne    3b
    b       net_mbox_fail
5:  ldr     w4, [x19, #4]           // codigo de resposta
    movz    w5, #0
    movk    w5, #32768, lsl #16
    cmp     w4, w5
    b.ne    net_mbox_fail
    // barreira: garantir que lemos a resposta da memoria
    dmb     sy
    mov     w0, #0
    b       net_mbox_ret
net_mbox_fail:
    mov     w0, #1
net_mbox_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// net_mbox_set_expander_gpio: w0=pino do expansor (128=BT_ON,
// 129=WL_ON) w1=valor (0/1). Devolve w0=0 ok.
net_mbox_set_expander_gpio:
    stp     x29, x30, [sp, #-16]!
    adrp    x2, net_mbox_gpio_msg
    add     x2, x2, :lo12:net_mbox_gpio_msg
    // reconstruir a mensagem (o firmware pode te-la alterado)
    mov     w3, #32
    str     w3, [x2]                // tamanho total
    str     wzr, [x2, #4]           // pedido
    movz    w3, #32833         // SET_GPIO_STATE
    movk    w3, #3, lsl #16
    str     w3, [x2, #8]
    mov     w3, #8
    str     w3, [x2, #12]           // tamanho do valor
    str     wzr, [x2, #16]          // codigo do pedido
    str     w0, [x2, #20]           // pino
    str     w1, [x2, #24]           // valor
    str     wzr, [x2, #28]          // fim das tags
    mov     x0, x2
    bl      net_mbox_call
    ldp     x29, x30, [sp], #16
    ret

// net_mbox_get_mac: escreve o MAC do firmware (tag 0x00010003)
// em net_mac. Devolve w0=0 ok.
net_mbox_get_mac:
    stp     x29, x30, [sp, #-16]!
    adrp    x2, net_mbox_mac_msg
    add     x2, x2, :lo12:net_mbox_mac_msg
    mov     w3, #32
    str     w3, [x2]
    str     wzr, [x2, #4]
    movz    w3, #3         // GET_MAC_ADDRESS
    movk    w3, #1, lsl #16
    str     w3, [x2, #8]
    mov     w3, #8
    str     w3, [x2, #12]
    str     wzr, [x2, #16]
    str     wzr, [x2, #20]
    str     wzr, [x2, #24]
    str     wzr, [x2, #28]
    mov     x0, x2
    bl      net_mbox_call
    cbnz    w0, 1f
    adrp    x2, net_mbox_mac_msg
    add     x2, x2, :lo12:net_mbox_mac_msg
    add     x1, x2, #20             // MAC devolvido (6 bytes)
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #0
1:  ldp     x29, x30, [sp], #16
    ret

// ============================================================
// 1. ETHERNET LAN9514 / SMSC95xx por USB
// Registos (indices dos vendor requests 0xA0 escrever /
// 0xA1 ler, bmRequestType 0x40/0xC0, wValue=0, wIndex=registo,
// 4 bytes little-endian). Valores do smsc95xx.h do Linux.
// ============================================================
.equ SMSC_ID_REV,      0x00
.equ SMSC_INT_STS,     0x08
.equ SMSC_RX_CFG,      0x0C
.equ SMSC_TX_CFG,      0x10
.equ SMSC_HW_CFG,      0x14
.equ SMSC_PM_CTRL,     0x20
.equ SMSC_LED_GPIO_CFG, 0x24
.equ SMSC_GPIO_CFG,    0x28
.equ SMSC_AFC_CFG,     0x2C
.equ SMSC_E2P_CMD,     0x30
.equ SMSC_E2P_DATA,    0x34
.equ SMSC_BULK_IN_DLY, 0x6C
.equ SMSC_INT_EP_CTL,  0x68
// MAC CSRs: indices diretos (sem indireccao) a partir de 0x100
.equ SMSC_MAC_CR,      0x100
.equ SMSC_ADDRH,       0x104
.equ SMSC_ADDRL,       0x108
.equ SMSC_HASHH,       0x10C
.equ SMSC_HASHL,       0x110
.equ SMSC_MII_ADDR,    0x114
.equ SMSC_MII_DATA,    0x118
.equ SMSC_FLOW,        0x11C
.equ SMSC_COE_CR,      0x130

.equ SMSC_HW_CFG_LRST,   0x00000008
.equ SMSC_HW_CFG_RXDOFF, 0x00000600
.equ SMSC_HW_CFG_MEF,    0x00000020
.equ SMSC_HW_CFG_DRP,    0x00000040
.equ SMSC_PM_PHY_RST,    0x00000010
.equ SMSC_PM_DEV_RDY,    0x00000080
.equ SMSC_TX_CFG_ON,     0x00000004
.equ SMSC_TX_CFG_FLUSH,  0x00000001
.equ SMSC_RX_CFG_FLUSH,  0x00000001
.equ SMSC_MAC_CR_RXEN,   0x00000004
.equ SMSC_MAC_CR_TXEN,   0x00000008
.equ SMSC_MAC_CR_FDPX,   0x00100000
.equ SMSC_AFC_DEFAULT,   0x00F830A1
.equ SMSC_LED_ALL,       0x01110000  // SPD|LNK|FDX LED
.equ SMSC_PHY_ADDR,      1           // PHY interno do LAN9514

// smsc_read_reg: w0=registo -> w0=0 ok (valor em smsc_reg_val)
// ou w0!=0 erro de control transfer
smsc_read_reg:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w0, #0xC0               // IN | vendor | device
    mov     w1, #0xA1               // READ_REGISTER
    mov     w2, #0                  // wValue
    mov     w3, w19                 // wIndex = registo
    mov     w4, #4
    bl      make_setup
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    adrp    x1, net_dev_speed
    add     x1, x1, :lo12:net_dev_speed
    ldr     w1, [x1]
    adrp    x2, net_dev_hub
    add     x2, x2, :lo12:net_dev_hub
    ldr     w2, [x2]
    adrp    x3, net_dev_port
    add     x3, x3, :lo12:net_dev_port
    ldr     w3, [x3]
    adrp    x4, smsc_reg_buf
    add     x4, x4, :lo12:smsc_reg_buf
    mov     w5, #4
    mov     w6, #1                  // IN
    bl      usb_control
    cbnz    w0, 1f
    adrp    x0, smsc_reg_buf
    add     x0, x0, :lo12:smsc_reg_buf
    ldr     w0, [x0]
    adrp    x1, smsc_reg_val
    add     x1, x1, :lo12:smsc_reg_val
    str     w0, [x1]
    mov     w0, #0
1:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// smsc_write_reg: w0=registo w1=valor -> w0=0 ok
smsc_write_reg:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    adrp    x2, smsc_reg_buf
    add     x2, x2, :lo12:smsc_reg_buf
    str     w1, [x2]
    mov     w0, #0x40               // OUT | vendor | device
    mov     w1, #0xA0               // WRITE_REGISTER
    mov     w2, #0
    mov     w3, w19
    mov     w4, #4
    bl      make_setup
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    adrp    x1, net_dev_speed
    add     x1, x1, :lo12:net_dev_speed
    ldr     w1, [x1]
    adrp    x2, net_dev_hub
    add     x2, x2, :lo12:net_dev_hub
    ldr     w2, [x2]
    adrp    x3, net_dev_port
    add     x3, x3, :lo12:net_dev_port
    ldr     w3, [x3]
    adrp    x4, smsc_reg_buf
    add     x4, x4, :lo12:smsc_reg_buf
    mov     w5, #4
    mov     w6, #0                  // OUT
    bl      usb_control
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// smsc_mii_read: w0=registo PHY -> w0=valor 16bit ou -1 erro
// MII_ADDR: phy<<11 | reg<<6 | BUSY(1) (| WRITE(2) p/ escrever)
smsc_mii_read:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w0, #SMSC_MII_ADDR
    mov     w1, #(SMSC_PHY_ADDR << 11)
    orr     w1, w1, w19, lsl #6
    orr     w1, w1, #1              // BUSY, leitura
    bl      smsc_write_reg
    cbnz    w0, smsc_mii_fail
    mov     w20, #200               // tentativas (cada uma e um
1:  mov     w0, #SMSC_MII_ADDR      //  control transfer, ~ms)
    bl      smsc_read_reg
    cbnz    w0, smsc_mii_fail
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #1                  // BUSY limpo?
    b.eq    2f
    subs    w20, w20, #1
    b.ne    1b
    b       smsc_mii_fail
2:  mov     w0, #SMSC_MII_DATA
    bl      smsc_read_reg
    cbnz    w0, smsc_mii_fail
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    and     w0, w0, #0xFFFF
    b       smsc_mii_ret
smsc_mii_fail:
    mov     w0, #-1
smsc_mii_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// smsc_mii_write: w0=registo PHY w1=valor -> w0=0 ok
smsc_mii_write:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w20, w1
    mov     w0, #SMSC_MII_DATA
    mov     w1, w20
    bl      smsc_write_reg
    cbnz    w0, smsc_miiw_ret
    mov     w0, #SMSC_MII_ADDR
    mov     w1, #(SMSC_PHY_ADDR << 11)
    orr     w1, w1, w19, lsl #6
    orr     w1, w1, #3              // BUSY | WRITE
    bl      smsc_write_reg
    cbnz    w0, smsc_miiw_ret
    mov     w20, #200
1:  mov     w0, #SMSC_MII_ADDR
    bl      smsc_read_reg
    cbnz    w0, smsc_miiw_ret
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #1
    b.eq    2f
    subs    w20, w20, #1
    b.ne    1b
    mov     w0, #1
    b       smsc_miiw_ret
2:  mov     w0, #0
smsc_miiw_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// smsc_eeprom_read: w0=offset -> w0=byte ou -1 (sem EEPROM/
// timeout). E2P_CMD: BUSY|cmd(0=read)<<28|offset; TIMEOUT
// bit10, LOADED bit9.
smsc_eeprom_read:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    mov     w0, #SMSC_E2P_CMD
    bl      smsc_read_reg
    cbnz    w0, smsc_ee_fail
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #(1 << 9)           // LOADED: ha EEPROM valida?
    b.eq    smsc_ee_fail
    mov     w0, #SMSC_E2P_CMD
    movz    w1, #0
    movk    w1, #32768, lsl #16
    orr     w1, w1, w19             // BUSY | READ | offset
    bl      smsc_write_reg
    cbnz    w0, smsc_ee_fail
    mov     w20, #200
1:  mov     w0, #SMSC_E2P_CMD
    bl      smsc_read_reg
    cbnz    w0, smsc_ee_fail
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #0x80000000         // BUSY?
    b.eq    2f
    mov     x0, #1
    bl      delay_ms
    subs    w20, w20, #1
    b.ne    1b
    b       smsc_ee_fail
2:  tst     w0, #(1 << 10)          // TIMEOUT (sem resposta)
    b.ne    smsc_ee_fail
    mov     w0, #SMSC_E2P_DATA
    bl      smsc_read_reg
    cbnz    w0, smsc_ee_fail
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    and     w0, w0, #0xFF
    b       smsc_ee_ret
smsc_ee_fail:
    mov     w0, #-1
smsc_ee_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// Bulk transfers com toggle DATA0/DATA1 proprio por endpoint.
// net_bulk_xfer: w0=dir_in(1/0) x1=buffer w2=len
//   -> w0=0 ok (bytes em net_bulk_done), 1 NAK (sem dados,
//      toggle intacto), 2 outro erro (toggle pode ter
//      dessincronizado se houve pacotes ACK antes do erro;
//      recuperar com net_init, que faz SET_CONFIGURATION)
// O pid inicial vai em usb_xfer; o DWC2 alterna por pacote
// dentro da transferencia, por isso avancamos o toggle pelo
// numero de pacotes realmente transferidos (ZLP conta 1).
// ------------------------------------------------------------
net_bulk_xfer:
    stp     x19, x22, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, w0                 // dir
    mov     x20, x1                 // buffer
    mov     w21, w2                 // len
    // endpoint/mps/toggle conforme a direcao
    cbz     w19, 1f
    adrp    x0, net_ep_in
    add     x0, x0, :lo12:net_ep_in
    ldr     w22, [x0]
    adrp    x0, net_mps_in
    add     x0, x0, :lo12:net_mps_in
    ldr     w4, [x0]
    adrp    x0, net_rx_toggle
    add     x0, x0, :lo12:net_rx_toggle
    ldr     w7, [x0]
    b       2f
1:  adrp    x0, net_ep_out
    add     x0, x0, :lo12:net_ep_out
    ldr     w22, [x0]
    adrp    x0, net_mps_out
    add     x0, x0, :lo12:net_mps_out
    ldr     w4, [x0]
    adrp    x0, net_tx_toggle
    add     x0, x0, :lo12:net_tx_toggle
    ldr     w7, [x0]
2:  adrp    x0, net_bulk_mps
    add     x0, x0, :lo12:net_bulk_mps
    str     w4, [x0]
    sub     sp, sp, #32
    adrp    x0, net_dev_speed
    add     x0, x0, :lo12:net_dev_speed
    ldr     w0, [x0]
    str     w0, [sp]
    adrp    x0, net_dev_hub
    add     x0, x0, :lo12:net_dev_hub
    ldr     w0, [x0]
    str     w0, [sp, #8]
    adrp    x0, net_dev_port
    add     x0, x0, :lo12:net_dev_port
    ldr     w0, [x0]
    str     w0, [sp, #16]
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    mov     w1, w22                 // endpoint
    mov     w2, #2                  // tipo bulk
    mov     w3, w19                 // direcao
    // w4=mps, w7=pid ja preparados acima
    mov     x5, x20
    mov     w6, w21
    bl      usb_xfer
    add     sp, sp, #32
    cbnz    w0, net_bulk_err
    adrp    x0, usb_xfer_done
    add     x0, x0, :lo12:usb_xfer_done
    ldr     w0, [x0]
    adrp    x1, net_bulk_done
    add     x1, x1, :lo12:net_bulk_done
    str     w0, [x1]
    // pacotes = done==0 ? 1 : ceil(done/mps)
    cbz     w0, 3f
    adrp    x1, net_bulk_mps
    add     x1, x1, :lo12:net_bulk_mps
    ldr     w1, [x1]
    add     w0, w0, w1
    sub     w0, w0, #1
    udiv    w0, w0, w1
    b       4f
3:  mov     w0, #1
4:  and     w0, w0, #1
    cbz     w0, 5f                  // numero par: toggle igual
    cbz     w19, 6f
    adrp    x0, net_rx_toggle
    add     x0, x0, :lo12:net_rx_toggle
    b       7f
6:  adrp    x0, net_tx_toggle
    add     x0, x0, :lo12:net_tx_toggle
7:  ldr     w1, [x0]
    eor     w1, w1, #1
    str     w1, [x0]
5:  mov     w0, #0
    b       net_bulk_ret
net_bulk_err:
    adrp    x0, usb_xfer_hcint
    add     x0, x0, :lo12:usb_xfer_hcint
    ldr     w0, [x0]
    tst     w0, #(1 << 4)           // NAK: sem dados, normal
    b.eq    1f
    mov     w0, #1
    b       net_bulk_ret
1:  tst     w0, #(1 << 3)           // STALL: limpar halt e
    b.eq    2f                      // repor toggle a DATA0
    bl      net_clear_halt          // (usa w19=dir)
2:  mov     w0, #2
net_bulk_ret:
    ldr     x30, [sp, #32]
    ldp     x19, x22, [sp], #48
    ret

// net_clear_halt: w19=dir; CLEAR_FEATURE(ENDPOINT_HALT)
net_clear_halt:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    cbz     w19, 1f
    adrp    x0, net_ep_in
    add     x0, x0, :lo12:net_ep_in
    ldr     w20, [x0]
    orr     w20, w20, #0x80
    adrp    x0, net_rx_toggle
    add     x0, x0, :lo12:net_rx_toggle
    str     wzr, [x0]
    b       2f
1:  adrp    x0, net_ep_out
    add     x0, x0, :lo12:net_ep_out
    ldr     w20, [x0]
    adrp    x0, net_tx_toggle
    add     x0, x0, :lo12:net_tx_toggle
    str     wzr, [x0]
2:  mov     w0, #0x02               // OUT | standard | endpoint
    mov     w1, #1                  // CLEAR_FEATURE
    mov     w2, #0                  // ENDPOINT_HALT
    mov     w3, w20                 // wIndex = endereco do EP
    mov     w4, #0
    bl      make_setup
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    adrp    x1, net_dev_speed
    add     x1, x1, :lo12:net_dev_speed
    ldr     w1, [x1]
    adrp    x2, net_dev_hub
    add     x2, x2, :lo12:net_dev_hub
    ldr     w2, [x2]
    adrp    x3, net_dev_port
    add     x3, x3, :lo12:net_dev_port
    ldr     w3, [x3]
    adrp    x4, smsc_reg_buf
    add     x4, x4, :lo12:smsc_reg_buf
    mov     w5, #0
    mov     w6, #0
    bl      usb_control
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Localizar o SMSC95xx na tabela de dispositivos do usb.S
// (VID 0424, PID EC00=9512/9514, tambem 9500/9E00/9530).
// Devolve w0=0 e preenche net_dev_*.
// ------------------------------------------------------------
net_find_device:
    adrp    x0, usb_dev_count
    add     x0, x0, :lo12:usb_dev_count
    ldr     w1, [x0]
    adrp    x2, usb_dev_table
    add     x2, x2, :lo12:usb_dev_table
    mov     w3, #0                  // indice
1:  cmp     w3, w1
    b.ge    9f
    lsl     w4, w3, #5
    add     x5, x2, w4, uxtw        // entrada
    ldr     w6, [x5, #16]           // VID
    mov     w7, #0x0424
    cmp     w6, w7
    b.ne    8f
    ldr     w6, [x5, #20]           // PID
    mov     w7, #0xEC00
    cmp     w6, w7
    b.eq    2f
    mov     w7, #0x9500
    cmp     w6, w7
    b.eq    2f
    mov     w7, #0x9E00
    cmp     w6, w7
    b.eq    2f
    mov     w7, #0x9530
    cmp     w6, w7
    b.ne    8f
2:  ldr     w6, [x5]
    adrp    x7, net_dev_addr
    add     x7, x7, :lo12:net_dev_addr
    str     w6, [x7]
    ldr     w6, [x5, #4]
    adrp    x7, net_dev_speed
    add     x7, x7, :lo12:net_dev_speed
    str     w6, [x7]
    ldr     w6, [x5, #8]
    adrp    x7, net_dev_hub
    add     x7, x7, :lo12:net_dev_hub
    str     w6, [x7]
    ldr     w6, [x5, #12]
    adrp    x7, net_dev_port
    add     x7, x7, :lo12:net_dev_port
    str     w6, [x7]
    ldr     w6, [x5, #20]
    adrp    x7, net_dev_pid
    add     x7, x7, :lo12:net_dev_pid
    str     w6, [x7]
    mov     w0, #0
    ret
8:  add     w3, w3, #1
    b       1b
9:  mov     w0, #1
    ret

// ------------------------------------------------------------
// Ler o config descriptor e encontrar os endpoints bulk
// IN/OUT (layout tipico SMSC: EP1 IN, EP2 OUT, EP3 IN intr;
// nao assumimos, fazemos parse; fallback p/ esse layout se o
// parse nao encontrar nada, com net_ep_fallback=1).
// ------------------------------------------------------------
net_parse_endpoints:
    stp     x19, x22, [sp, #-48]!
    str     x30, [sp, #32]
    // valores por omissao (fallback)
    mov     w0, #1
    adrp    x1, net_ep_in
    add     x1, x1, :lo12:net_ep_in
    str     w0, [x1]
    mov     w0, #2
    adrp    x1, net_ep_out
    add     x1, x1, :lo12:net_ep_out
    str     w0, [x1]
    mov     w0, #512
    adrp    x1, net_mps_in
    add     x1, x1, :lo12:net_mps_in
    str     w0, [x1]
    adrp    x1, net_mps_out
    add     x1, x1, :lo12:net_mps_out
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, net_ep_fallback
    add     x1, x1, :lo12:net_ep_fallback
    str     w0, [x1]
    // cabecalho do config descriptor
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    adrp    x1, net_dev_speed
    add     x1, x1, :lo12:net_dev_speed
    ldr     w1, [x1]
    adrp    x2, net_dev_hub
    add     x2, x2, :lo12:net_dev_hub
    ldr     w2, [x2]
    adrp    x3, net_dev_port
    add     x3, x3, :lo12:net_dev_port
    ldr     w3, [x3]
    mov     w4, #(2 << 8)
    mov     w5, #9
    bl      usb_get_desc
    cbnz    w0, net_parse_done
    adrp    x0, usb_desc_buf
    add     x0, x0, :lo12:usb_desc_buf
    ldrh    w19, [x0, #2]           // wTotalLength
    cmp     w19, #256
    b.le    1f
    mov     w19, #256
1:  cmp     w19, #9
    b.lt    net_parse_done
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    adrp    x1, net_dev_speed
    add     x1, x1, :lo12:net_dev_speed
    ldr     w1, [x1]
    adrp    x2, net_dev_hub
    add     x2, x2, :lo12:net_dev_hub
    ldr     w2, [x2]
    adrp    x3, net_dev_port
    add     x3, x3, :lo12:net_dev_port
    ldr     w3, [x3]
    mov     w4, #(2 << 8)
    mov     w5, w19
    bl      usb_get_desc
    cbnz    w0, net_parse_done
    adrp    x20, usb_desc_buf
    add     x20, x20, :lo12:usb_desc_buf
    mov     w21, #0                 // offset
    mov     w22, #0                 // encontrados (bit0 in, bit1 out)
net_parse_loop:
    add     w0, w21, #2
    cmp     w0, w19
    b.ge    net_parse_end
    ldrb    w0, [x20, x21]          // bLength
    cbz     w0, net_parse_end
    add     x1, x20, x21
    ldrb    w1, [x1, #1]            // bDescriptorType
    cmp     w1, #5                  // endpoint?
    b.ne    net_parse_next
    ldrb    w2, [x1, #3]            // bmAttributes
    and     w2, w2, #3
    cmp     w2, #2                  // bulk?
    b.ne    net_parse_next
    ldrb    w2, [x1, #2]            // bEndpointAddress
    ldrh    w3, [x1, #4]            // wMaxPacketSize
    and     w3, w3, #0x7FF
    cbz     w3, net_parse_next
    tst     w2, #0x80
    b.eq    net_parse_out
    tst     w22, #1
    b.ne    net_parse_next          // ja temos IN
    and     w2, w2, #0xF
    adrp    x4, net_ep_in
    add     x4, x4, :lo12:net_ep_in
    str     w2, [x4]
    adrp    x4, net_mps_in
    add     x4, x4, :lo12:net_mps_in
    str     w3, [x4]
    orr     w22, w22, #1
    b       net_parse_next
net_parse_out:
    tst     w22, #2
    b.ne    net_parse_next
    and     w2, w2, #0xF
    adrp    x4, net_ep_out
    add     x4, x4, :lo12:net_ep_out
    str     w2, [x4]
    adrp    x4, net_mps_out
    add     x4, x4, :lo12:net_mps_out
    str     w3, [x4]
    orr     w22, w22, #2
net_parse_next:
    ldrb    w0, [x20, x21]
    add     w21, w21, w0
    b       net_parse_loop
net_parse_end:
    cmp     w22, #3
    b.ne    net_parse_done
    adrp    x0, net_ep_fallback
    add     x0, x0, :lo12:net_ep_fallback
    str     wzr, [x0]
net_parse_done:
    ldr     x30, [sp, #32]
    ldp     x19, x22, [sp], #48
    ret

// ------------------------------------------------------------
// Obter MAC, por ordem: 1) mailbox do firmware (o MAC "do Pi")
// 2) ADDRH/ADDRL ja programados 3) EEPROM bytes 1..6
// 4) local administrado fixo 02:50:69:4f:53:01 ("PiOS").
// Resultado em net_mac; nao escreve ainda nos registos.
// ------------------------------------------------------------
net_mac_valid:
    // x0=ptr -> w0=1 se nao for zero/multicast/broadcast
    ldrb    w1, [x0]
    tst     w1, #1                  // multicast/broadcast?
    b.ne    9f
    ldr     w1, [x0]
    ldrh    w2, [x0, #4]
    orr     w1, w1, w2
    cbz     w1, 9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

net_obtain_mac:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    bl      net_mbox_get_mac
    cbnz    w0, net_mac_regs
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    bl      net_mac_valid
    cbnz    w0, net_mac_done
net_mac_regs:
    mov     w0, #SMSC_ADDRL
    bl      smsc_read_reg
    cbnz    w0, net_mac_eeprom
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w19, [x0]               // ADDRL: mac[3..0]
    mov     w0, #SMSC_ADDRH
    bl      smsc_read_reg
    cbnz    w0, net_mac_eeprom
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w20, [x0]               // ADDRH: mac[5..4] nos bits baixos
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    str     w19, [x0]               // little-endian = ordem certa
    strh    w20, [x0, #4]
    bl      net_mac_valid
    cbnz    w0, net_mac_done
net_mac_eeprom:
    mov     w19, #0                 // i = 0..5, offset EEPROM 1..6
1:  add     w0, w19, #1
    bl      smsc_eeprom_read
    cmp     w0, #0
    b.lt    net_mac_fallback
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    strb    w0, [x1, x19]
    add     w19, w19, #1
    cmp     w19, #6
    b.lt    1b
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    bl      net_mac_valid
    cbnz    w0, net_mac_done
net_mac_fallback:
    adrp    x0, net_mac_fallback_bytes
    add     x0, x0, :lo12:net_mac_fallback_bytes
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    ldr     w2, [x0]
    str     w2, [x1]
    ldrh    w2, [x0, #4]
    strh    w2, [x1, #4]
net_mac_done:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// net_init: localizar dispositivo, inicializar SMSC95xx e PHY,
// arrancar DHCP (assincrono, via net_poll).
// Sequencia (driver smsc95xx do Linux, simplificada):
//  ID_REV -> HW_CFG LRST (poll) -> PM_CTRL PHY_RST (poll
//  DEV_RDY) -> LED_GPIO_CFG -> AFC_CFG -> HW_CFG (RXDOFF=0,
//  MEF=0: um frame por transferencia bulk, DRP=1) ->
//  BULK_IN_DLY=0 -> INT_EP_CTL=0 -> MAC (ADDRH/ADDRL, HASH=0,
//  COE_CR=0 sem offload, FLOW) -> RX_CFG/TX_CFG -> MAC_CR
//  RXEN|TXEN -> PHY autoneg (ANAR + BMCR restart).
// Devolve w0=0 ok, 1 sem dispositivo, 2 erro de registos.
// ------------------------------------------------------------
net_init:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, usb_ready
    add     x0, x0, :lo12:usb_ready
    ldr     w0, [x0]
    cbnz    w0, 1f
    bl      cmd_usb                 // inicializa DWC2+hub+HID
    adrp    x0, usb_ready
    add     x0, x0, :lo12:usb_ready
    ldr     w0, [x0]
    cbz     w0, net_init_nodev
1:  bl      net_find_device
    cbnz    w0, net_init_nodev
    bl      net_parse_endpoints
    // SET_CONFIGURATION 1: repoe toggles bulk a DATA0
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    adrp    x1, net_dev_speed
    add     x1, x1, :lo12:net_dev_speed
    ldr     w1, [x1]
    adrp    x2, net_dev_hub
    add     x2, x2, :lo12:net_dev_hub
    ldr     w2, [x2]
    adrp    x3, net_dev_port
    add     x3, x3, :lo12:net_dev_port
    ldr     w3, [x3]
    mov     w4, #9                  // SET_CONFIGURATION
    mov     w5, #1
    mov     w6, #0
    bl      usb_std_req
    cbnz    w0, net_init_regerr
    adrp    x0, net_rx_toggle
    add     x0, x0, :lo12:net_rx_toggle
    str     wzr, [x0]
    adrp    x0, net_tx_toggle
    add     x0, x0, :lo12:net_tx_toggle
    str     wzr, [x0]
    // ID_REV: confirmar que responde e guardar chip id
    mov     w0, #SMSC_ID_REV
    bl      smsc_read_reg
    cbnz    w0, net_init_regerr
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    lsr     w0, w0, #16
    adrp    x1, net_chip_id
    add     x1, x1, :lo12:net_chip_id
    str     w0, [x1]
    // Lite reset
    mov     w0, #SMSC_HW_CFG
    mov     w1, #SMSC_HW_CFG_LRST
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    mov     w19, #200               // ate ~1s
1:  mov     w0, #SMSC_HW_CFG
    bl      smsc_read_reg
    cbnz    w0, net_init_regerr
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #SMSC_HW_CFG_LRST
    b.eq    2f
    mov     x0, #5
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    1b
    b       net_init_regerr
2:  // Reset do PHY interno
    mov     w0, #SMSC_PM_CTRL
    mov     w1, #SMSC_PM_PHY_RST
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    mov     w19, #200
1:  mov     w0, #SMSC_PM_CTRL
    bl      smsc_read_reg
    cbnz    w0, net_init_regerr
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w0, [x0]
    tst     w0, #SMSC_PM_PHY_RST
    b.ne    3f
    tst     w0, #SMSC_PM_DEV_RDY
    b.ne    2f
3:  mov     x0, #5
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    1b
    // DEV_RDY pode demorar; nao e fatal, a autoneg decide
2:  // LEDs, flow control automatico, HW_CFG
    mov     w0, #SMSC_LED_GPIO_CFG
    mov     w1, #0x01110000
    bl      smsc_write_reg
    mov     w0, #SMSC_GPIO_CFG      // ler (sem alterar: nao ha
    bl      smsc_read_reg            // GPIOs nossos neste chip)
    mov     w0, #SMSC_AFC_CFG
    movz    w1, #12449
    movk    w1, #248, lsl #16
    bl      smsc_write_reg
    mov     w0, #SMSC_HW_CFG
    bl      smsc_read_reg
    cbnz    w0, net_init_regerr
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w1, [x0]
    bic     w1, w1, #SMSC_HW_CFG_RXDOFF  // frame logo apos o
    bic     w1, w1, #SMSC_HW_CFG_MEF     // status; 1 frame/URB
    orr     w1, w1, #SMSC_HW_CFG_DRP     // descartar frames c/ erro
    mov     w0, #SMSC_HW_CFG
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    mov     w0, #SMSC_BULK_IN_DLY
    mov     w1, #0                  // entregar sem atraso
    bl      smsc_write_reg
    mov     w0, #SMSC_INT_EP_CTL
    mov     w1, #0                  // nao usamos endpoint interrupt
    bl      smsc_write_reg
    mov     w0, #SMSC_INT_STS
    movz    w1, #65535
    movk    w1, #65535, lsl #16
    bl      smsc_write_reg           // limpar estado interrupt
    // MAC
    bl      net_obtain_mac
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    ldr     w1, [x0]                // mac[0..3] little-endian
    mov     w0, #SMSC_ADDRL
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    ldrh    w1, [x0, #4]            // mac[4..5]
    mov     w0, #SMSC_ADDRH
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    mov     w0, #SMSC_HASHH
    mov     w1, #0
    bl      smsc_write_reg
    mov     w0, #SMSC_HASHL
    mov     w1, #0
    bl      smsc_write_reg
    mov     w0, #SMSC_COE_CR
    mov     w1, #0                  // sem checksum offload:
    bl      smsc_write_reg           // checksums em software
    mov     w0, #SMSC_FLOW
    movz    w1, #2         // FCPT=0xFFFF | FCEN
    movk    w1, #65535, lsl #16
    bl      smsc_write_reg
    // FIFOs e MAC on
    mov     w0, #SMSC_RX_CFG
    mov     w1, #SMSC_RX_CFG_FLUSH
    bl      smsc_write_reg
    mov     w0, #SMSC_RX_CFG
    mov     w1, #0
    bl      smsc_write_reg
    mov     w0, #SMSC_TX_CFG
    mov     w1, #SMSC_TX_CFG_FLUSH
    bl      smsc_write_reg
    mov     w0, #SMSC_TX_CFG
    mov     w1, #SMSC_TX_CFG_ON
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    mov     w0, #SMSC_MAC_CR
    mov     w1, #(SMSC_MAC_CR_RXEN | SMSC_MAC_CR_TXEN)
    bl      smsc_write_reg
    cbnz    w0, net_init_regerr
    // PHY: anunciar 10/100 half/full + pause, reiniciar autoneg
    mov     w0, #4                  // ANAR
    mov     w1, #0x05E1
    bl      smsc_mii_write
    mov     w0, #0                  // BMCR
    mov     w1, #0x1200             // ANENABLE | ANRESTART
    bl      smsc_mii_write
    // Um meio de cada vez: Ethernet a ligar desliga o Wi-Fi
    // (o ultimo a ligar ganha) e guarda o MAC Ethernet.
    adrp    x0, net_eth_mac
    add     x0, x0, :lo12:net_eth_mac
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    ldr     w2, [x1]
    str     w2, [x0]
    ldrh    w2, [x1, #4]
    strh    w2, [x0, #4]
    bl      wifi_switch_to_ethernet
    // Estado IP/DHCP
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    str     wzr, [x0]
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    str     wzr, [x0]
    adrp    x0, net_mask
    add     x0, x0, :lo12:net_mask
    str     wzr, [x0]
    adrp    x0, net_gw
    add     x0, x0, :lo12:net_gw
    str     wzr, [x0]
    adrp    x0, net_dns
    add     x0, x0, :lo12:net_dns
    str     wzr, [x0]
    adrp    x0, net_link
    add     x0, x0, :lo12:net_link
    str     wzr, [x0]
    // xid DHCP derivado do MAC + tempo (unico o suficiente)
    bl      net_now_ms
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    ldr     w1, [x1]
    eor     w0, w0, w1
    adrp    x1, net_dhcp_xid
    add     x1, x1, :lo12:net_dhcp_xid
    str     w0, [x1]
    adrp    x0, net_dhcp_retries
    add     x0, x0, :lo12:net_dhcp_retries
    str     wzr, [x0]
    adrp    x0, net_dhcp_deadline
    add     x0, x0, :lo12:net_dhcp_deadline
    str     xzr, [x0]               // enviar assim que houver link
    adrp    x0, net_next_link_check
    add     x0, x0, :lo12:net_next_link_check
    str     xzr, [x0]
    adrp    x0, net_config_dhcp
    add     x0, x0, :lo12:net_config_dhcp
    ldr     w0, [x0]
    cbz     w0, net_init_static
    mov     w0, #1                  // estado: discover
    adrp    x1, net_dhcp_state
    add     x1, x1, :lo12:net_dhcp_state
    str     w0, [x1]
    bl      net_update_link
    mov     w0, #0
    b       net_init_ret
net_init_static:
    // IP estatico guardado nas preferencias: aplicar ja
    adrp    x0, net_static_ip
    add     x0, x0, :lo12:net_static_ip
    ldr     w0, [x0]
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    str     w0, [x1]
    adrp    x0, net_static_mask
    add     x0, x0, :lo12:net_static_mask
    ldr     w0, [x0]
    adrp    x1, net_mask
    add     x1, x1, :lo12:net_mask
    str     w0, [x1]
    adrp    x0, net_static_gw
    add     x0, x0, :lo12:net_static_gw
    ldr     w0, [x0]
    adrp    x1, net_gw
    add     x1, x1, :lo12:net_gw
    str     w0, [x1]
    adrp    x0, net_static_dns
    add     x0, x0, :lo12:net_static_dns
    ldr     w0, [x0]
    adrp    x1, net_dns
    add     x1, x1, :lo12:net_dns
    str     w0, [x1]
    adrp    x0, net_static_dns2
    add     x0, x0, :lo12:net_static_dns2
    ldr     w0, [x0]
    adrp    x1, net_dns2
    add     x1, x1, :lo12:net_dns2
    str     w0, [x1]
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    str     wzr, [x0]
    adrp    x0, ntp_dhcp_server
    add     x0, x0, :lo12:ntp_dhcp_server
    str     wzr, [x0]
    mov     w0, #1
    adrp    x1, net_ready
    add     x1, x1, :lo12:net_ready
    str     w0, [x1]
    bl      net_cfg_clear_caches
    bl      net_update_link
    bl      net_send_gratuitous_arp
    bl      ntp_on_network_up
    mov     w0, #0
    b       net_init_ret
net_init_nodev:
    mov     w0, #1
    b       net_init_ret
net_init_regerr:
    mov     w0, #2
net_init_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// net_update_link: le BMSR (2x, bit de link e latch-low),
// atualiza net_link/speed/duplex e o bit FDPX do MAC_CR.
// Se o link subir e ainda nao houver IP, acorda o DHCP.
// Devolve w0 = net_link.
// ------------------------------------------------------------
net_update_link:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    cbz     w0, net_link_ret0
    mov     w0, #1                  // BMSR (1a leitura limpa latch)
    bl      smsc_mii_read
    cmp     w0, #0
    b.lt    net_link_down
    mov     w0, #1
    bl      smsc_mii_read
    cmp     w0, #0
    b.lt    net_link_down
    mov     w19, w0                 // BMSR
    tst     w19, #(1 << 2)          // link status
    b.eq    net_link_down
    // link up: velocidade/duplex do registo especial do PHY
    mov     w0, #31                 // PHY_SPECIAL
    bl      smsc_mii_read
    mov     w20, #0                 // duplex
    mov     w1, #100                // velocidade assumida
    cmp     w0, #0
    b.lt    1f
    and     w0, w0, #0x1C
    cmp     w0, #0x18               // 100 full
    b.eq    2f
    cmp     w0, #0x08               // 100 half
    b.eq    1f
    cmp     w0, #0x14               // 10 full
    b.eq    3f
    cmp     w0, #0x04               // 10 half
    b.ne    1f
    mov     w1, #10
    b       1f
3:  mov     w1, #10
2:  mov     w20, #1
1:  adrp    x0, net_speed
    add     x0, x0, :lo12:net_speed
    str     w1, [x0]
    adrp    x0, net_duplex
    add     x0, x0, :lo12:net_duplex
    str     w20, [x0]
    // MAC_CR FDPX conforme duplex negociado
    mov     w0, #SMSC_MAC_CR
    bl      smsc_read_reg
    cbnz    w0, 4f
    adrp    x0, smsc_reg_val
    add     x0, x0, :lo12:smsc_reg_val
    ldr     w1, [x0]
    cbz     w20, 5f
    mov     w2, #0x00100000
    orr     w1, w1, w2
    b       6f
5:  mov     w2, #0x00100000
    bic     w1, w1, w2
6:  mov     w0, #SMSC_MAC_CR
    bl      smsc_write_reg
4:  adrp    x0, net_link
    add     x0, x0, :lo12:net_link
    ldr     w1, [x0]
    mov     w2, #1
    str     w2, [x0]
    cbnz    w1, 7f                  // ja estava up
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbnz    w0, 7f
    adrp    x0, net_config_dhcp
    add     x0, x0, :lo12:net_config_dhcp
    ldr     w0, [x0]
    cbz     w0, 7f                  // estatico: sem DHCP
    adrp    x0, net_dhcp_deadline
    add     x0, x0, :lo12:net_dhcp_deadline
    str     xzr, [x0]               // DHCP ja no proximo poll
7:  mov     w0, #1
    b       net_link_ret
net_link_down:
    adrp    x0, net_link
    add     x0, x0, :lo12:net_link
    str     wzr, [x0]
    adrp    x0, net_speed
    add     x0, x0, :lo12:net_speed
    str     wzr, [x0]
net_link_ret0:
    mov     w0, #0
net_link_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// net_send_frame: x0=frame Ethernet (sem FCS) w1=len
// Prepende TX_CMD_A/B e envia por bulk OUT. Padding ate 60
// bytes aqui (o MAC tambem faria). ZLP se o total for
// multiplo do MPS. Devolve w0=0 ok.
// ------------------------------------------------------------
// net_send_frame: x0=frame Ethernet II sem FCS w1=len
// (14..1514) -> w0=0 ok. Meio ativo decide o transporte:
// Wi-Fi (net_iface_active=2) vai p/ wifi_send_frame, senao
// SMSC95xx. Chamadores nao sabem o meio.
net_send_frame:
    adrp    x2, net_iface_active
    add     x2, x2, :lo12:net_iface_active
    ldr     w2, [x2]
    cmp     w2, #2
    b.eq    wifi_send_frame
    stp     x19, x21, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    str     w1, [sp, #40]           // comprimento original
    cmp     w20, #1514
    b.gt    net_send_err
    cmp     w20, #14
    b.lt    net_send_err
    cmp     w20, #60
    b.ge    1f
    mov     w20, #60                // comprimento com padding
1:  adrp    x21, net_tx_buf
    add     x21, x21, :lo12:net_tx_buf
    // TX_CMD_A: FIRST_SEG|LAST_SEG|buf_size ; TX_CMD_B: len
    mov     w0, #0x3000
    orr     w0, w0, w20
    str     w0, [x21]
    str     w20, [x21, #4]
    add     x0, x21, #8
    mov     w1, #0
    mov     x2, #1514
    bl      net_memset              // zeros p/ padding
    add     x0, x21, #8
    mov     x1, x19
    ldr     w2, [sp, #40]           // so o frame original;
    bl      net_memcpy              // padding fica a zero
    mov     w0, #0                  // OUT
    mov     x1, x21
    add     w2, w20, #8
    bl      net_bulk_xfer
    cbnz    w0, net_send_err
    // ZLP se (len+8) % mps == 0
    add     w0, w20, #8
    adrp    x1, net_mps_out
    add     x1, x1, :lo12:net_mps_out
    ldr     w1, [x1]
    udiv    w2, w0, w1
    msub    w2, w2, w1, w0          // resto
    cbnz    w2, 2f
    mov     w0, #0
    mov     x1, x21
    mov     w2, #0
    bl      net_bulk_xfer
    cbnz    w0, net_send_err
2:  adrp    x0, net_tx_count
    add     x0, x0, :lo12:net_tx_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       net_send_ret
net_send_err:
    mov     w0, #1
net_send_ret:
    ldr     x30, [sp, #32]
    ldp     x19, x21, [sp], #48
    ret

// net_store_be16: x0=ptr w1=valor
net_store_be16:
    lsr     w2, w1, #8
    strb    w2, [x0]
    strb    w1, [x0, #1]
    ret

// net_load_be16: x0=ptr -> w0=valor
net_load_be16:
    ldrb    w1, [x0]
    ldrb    w2, [x0, #1]
    orr     w0, w2, w1, lsl #8
    ret

// ------------------------------------------------------------
// DHCP: construir e enviar DISCOVER (w0=1) ou REQUEST (w0=3)
// ------------------------------------------------------------
net_dhcp_send:
    stp     x19, x21, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w21, w0                 // tipo de mensagem
    adrp    x19, net_frame_buf
    add     x19, x19, :lo12:net_frame_buf
    mov     x0, x19
    mov     w1, #0
    mov     x2, #600
    bl      net_memset
    // Ethernet: broadcast, nosso MAC, IPv4
    mov     w0, #0xFF
    mov     w1, #0
1:  strb    w0, [x19, x1]
    add     w1, w1, #1
    cmp     w1, #6
    b.lt    1b
    add     x0, x19, #6
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #0x08
    strb    w0, [x19, #12]
    strb    wzr, [x19, #13]
    // IP em +14 (comprimento/checksum no fim)
    mov     w0, #0x45
    strb    w0, [x19, #14]
    mov     w0, #64
    strb    w0, [x19, #22]          // TTL
    mov     w0, #17
    strb    w0, [x19, #23]          // UDP
    // src 0.0.0.0 (ja zero), dst 255.255.255.255
    mov     w0, #0xFF
    strb    w0, [x19, #30]
    strb    w0, [x19, #31]
    strb    w0, [x19, #32]
    strb    w0, [x19, #33]
    // UDP em +34: 68 -> 67, checksum 0 (permitido em IPv4)
    mov     w0, #68
    strb    w0, [x19, #35]
    mov     w0, #67
    strb    w0, [x19, #37]
    // BOOTP em +42, 240 bytes com cookie
    mov     w0, #1
    strb    w0, [x19, #42]          // op = request
    strb    w0, [x19, #43]          // htype = Ethernet
    mov     w0, #6
    strb    w0, [x19, #44]          // hlen
    adrp    x0, net_dhcp_xid
    add     x0, x0, :lo12:net_dhcp_xid
    ldr     w0, [x0]
    str     w0, [x19, #46]          // xid (ordem interna nossa)
    mov     w0, #0x80
    strb    w0, [x19, #52]          // flags: broadcast
    add     x0, x19, #70            // chaddr
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    // magic cookie 63 82 53 63 em +42+236 = +278
    mov     w0, #0x63
    strb    w0, [x19, #278]
    mov     w0, #0x82
    strb    w0, [x19, #279]
    mov     w0, #0x53
    strb    w0, [x19, #280]
    mov     w0, #0x63
    strb    w0, [x19, #281]
    // Opcoes a partir de +282, cursor em w20
    mov     w20, #282
    mov     w0, #53                 // tipo de mensagem DHCP
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #1
    strb    w0, [x19, x20]
    add     w20, w20, #1
    strb    w21, [x19, x20]
    add     w20, w20, #1
    cmp     w21, #3
    b.ne    net_dhcp_opts_common
    mov     w0, #50                 // IP pedido
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #4
    strb    w0, [x19, x20]
    add     w20, w20, #1
    add     x0, x19, x20
    adrp    x1, net_dhcp_offered
    add     x1, x1, :lo12:net_dhcp_offered
    mov     x2, #4
    bl      net_memcpy
    add     w20, w20, #4
    mov     w0, #54                 // servidor escolhido
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #4
    strb    w0, [x19, x20]
    add     w20, w20, #1
    add     x0, x19, x20
    adrp    x1, net_dhcp_server
    add     x1, x1, :lo12:net_dhcp_server
    mov     x2, #4
    bl      net_memcpy
    add     w20, w20, #4
net_dhcp_opts_common:
    mov     w0, #61                 // client identifier
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #7
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #1                  // tipo Ethernet
    strb    w0, [x19, x20]
    add     w20, w20, #1
    add     x0, x19, x20
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    add     w20, w20, #6
    mov     w0, #55                 // parametros pedidos
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #5
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #1                  // mascara
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #3                  // gateway
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #6                  // DNS
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #51                 // lease
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #42                 // servidor NTP (sem RTC!)
    strb    w0, [x19, x20]
    add     w20, w20, #1
    mov     w0, #255                // fim
    strb    w0, [x19, x20]
    add     w20, w20, #1
    // Comprimentos: frame=w20, IP=w20-14, UDP=w20-34
    sub     w1, w20, #14
    add     x0, x19, #16
    bl      net_store_be16
    sub     w1, w20, #34
    add     x0, x19, #38
    bl      net_store_be16
    add     x0, x19, #14
    mov     w1, #20
    bl      net_csum16
    mov     w1, w0
    add     x0, x19, #24
    bl      net_store_csum
    mov     x0, x19
    mov     w1, w20
    bl      net_send_frame
    ldr     x30, [sp, #32]
    ldp     x19, x21, [sp], #48
    ret

// ------------------------------------------------------------
// ARP gratuito apos DHCP (anunciar o nosso IP/MAC)
// ------------------------------------------------------------
net_send_gratuitous_arp:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x19, net_frame_buf
    add     x19, x19, :lo12:net_frame_buf
    mov     x0, x19
    mov     w1, #0
    mov     x2, #42
    bl      net_memset
    mov     w0, #0xFF
    mov     w1, #0
1:  strb    w0, [x19, x1]
    add     w1, w1, #1
    cmp     w1, #6
    b.lt    1b
    add     x0, x19, #6
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #0x08
    strb    w0, [x19, #12]
    mov     w0, #0x06
    strb    w0, [x19, #13]
    mov     w0, #1
    strb    w0, [x19, #15]          // htype=1
    mov     w0, #0x08
    strb    w0, [x19, #16]          // ptype=0x0800
    mov     w0, #6
    strb    w0, [x19, #18]          // hlen
    mov     w0, #4
    strb    w0, [x19, #19]          // plen
    mov     w0, #2
    strb    w0, [x19, #21]          // oper=reply
    add     x0, x19, #22
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x19, #28
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    add     x0, x19, #32
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x19, #38
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    mov     x0, x19
    mov     w1, #42
    bl      net_send_frame
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// Processar um frame recebido: x0=ptr w1=len (inclui FCS/
// padding no fim; usamos os comprimentos internos IP/ARP)
// ------------------------------------------------------------
net_dispatch_frame:
    stp     x19, x21, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #14
    b.lt    net_disp_ret
    ldrb    w0, [x19, #12]
    cmp     w0, #0x08
    b.ne    net_disp_ret
    ldrb    w0, [x19, #13]
    cmp     w0, #0x06
    b.eq    net_disp_arp
    cmp     w0, #0x00
    b.eq    net_disp_ipv4
    b       net_disp_ret

net_disp_arp:
    cmp     w20, #42
    b.lt    net_disp_ret
    // aprender sender IP/MAC p/ a cache (TCP precisa dela),
    // mesmo que o pedido nao seja para nos
    ldrb    w0, [x19, #18]
    cmp     w0, #6
    b.ne    1f
    ldrb    w0, [x19, #19]
    cmp     w0, #4
    b.ne    1f
    add     x0, x19, #28
    add     x1, x19, #22
    bl      arp_learn
1:  adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    ldr     w0, [x0]
    cbz     w0, net_disp_ret        // sem IP nao respondemos
    ldrb    w0, [x19, #21]          // oper baixo
    cmp     w0, #1                  // request?
    b.ne    net_disp_ret
    ldrb    w0, [x19, #18]
    cmp     w0, #6
    b.ne    net_disp_ret
    ldrb    w0, [x19, #19]
    cmp     w0, #4
    b.ne    net_disp_ret
    add     x0, x19, #38            // target IP
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, net_disp_ret
    // construir reply em net_frame_buf a partir do pedido
    adrp    x21, net_frame_buf
    add     x21, x21, :lo12:net_frame_buf
    mov     x0, x21
    mov     x1, x19
    mov     x2, #42
    bl      net_memcpy
    // target MAC/IP = sender original (antes de sobrescrever)
    add     x0, x21, #32
    add     x1, x19, #22
    mov     x2, #6
    bl      net_memcpy
    add     x0, x21, #38
    add     x1, x19, #28
    mov     x2, #4
    bl      net_memcpy
    // dst MAC = sender, src MAC = nosso
    mov     x0, x21
    add     x1, x19, #22
    mov     x2, #6
    bl      net_memcpy
    add     x0, x21, #6
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #2
    strb    w0, [x21, #21]          // oper=reply
    add     x0, x21, #22
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x21, #28
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    mov     x0, x21
    mov     w1, #42
    bl      net_send_frame
    b       net_disp_ret

net_disp_ipv4:
    cmp     w20, #34
    b.lt    net_disp_ret
    ldrb    w0, [x19, #14]
    and     w1, w0, #0xF0
    cmp     w1, #0x40               // IPv4?
    b.ne    net_disp_ret
    and     w21, w0, #0xF
    lsl     w21, w21, #2            // IHL em bytes
    cmp     w21, #20
    b.lt    net_disp_ret
    add     x0, x19, #16
    bl      net_load_be16           // total length
    mov     w1, w0
    cmp     w1, w21
    b.lt    net_disp_ret
    add     w2, w1, #14
    cmp     w2, #1514
    b.gt    net_disp_ret
    cmp     w2, w20
    b.gt    net_disp_ret           // truncado (FCS/padding a mais ok)
    str     w1, [sp, #40]           // guardar total length
    ldrb    w0, [x19, #23]          // protocolo
    cmp     w0, #1
    b.eq    net_disp_icmp
    cmp     w0, #6
    b.eq    net_disp_tcp
    cmp     w0, #17
    b.eq    net_disp_udp
    b       net_disp_ret

net_disp_tcp:
    mov     x0, x19
    mov     w1, w21
    ldr     w2, [sp, #40]
    bl      tcp_input
    b       net_disp_ret

net_disp_icmp:
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    ldr     w0, [x0]
    cbz     w0, net_disp_ret
    add     x0, x19, #30            // dst IP
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, net_disp_ret
    add     x1, x19, #14
    add     x1, x1, x21             // inicio ICMP
    ldrb    w0, [x1]
    cmp     w0, #8                  // echo request?
    b.ne    net_disp_ret
    ldr     w1, [sp, #40]
    sub     w1, w1, w21
    cmp     w1, #8
    b.lt    net_disp_ret
    // copiar frame e transformar em reply
    adrp    x21, net_frame_buf
    add     x21, x21, :lo12:net_frame_buf
    ldr     w2, [sp, #40]
    add     w2, w2, #14
    mov     x0, x21
    mov     x1, x19
    bl      net_memcpy              // x2 = comprimento total
    // trocar MACs: dst = src original, src = nosso
    mov     x0, x21
    add     x1, x19, #6
    mov     x2, #6
    bl      net_memcpy
    add     x0, x21, #6
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    // trocar IPs
    ldr     w0, [x21, #26]
    ldr     w1, [x21, #30]
    str     w1, [x21, #26]
    str     w0, [x21, #30]
    mov     w0, #64
    strb    w0, [x21, #22]          // TTL
    // IHL outra vez (w21 foi reutilizado p/ frame_buf)
    ldrb    w0, [x21, #14]
    and     w0, w0, #0xF
    lsl     w0, w0, #2
    str     w0, [sp, #44]
    add     x1, x21, #14
    add     x1, x1, x0              // ICMP
    strb    wzr, [x1]               // type = echo reply
    strb    wzr, [x1, #2]           // checksum a zero
    strb    wzr, [x1, #3]
    // checksum IP
    strb    wzr, [x21, #24]
    strb    wzr, [x21, #25]
    add     x0, x21, #14
    ldr     w1, [sp, #44]
    bl      net_csum16
    mov     w1, w0
    add     x0, x21, #24
    bl      net_store_csum
    // checksum ICMP
    ldr     w1, [sp, #40]
    ldr     w2, [sp, #44]
    sub     w1, w1, w2
    add     x0, x21, #14
    add     x0, x0, x2
    bl      net_csum16
    mov     w1, w0
    ldr     w2, [sp, #44]
    add     x0, x21, #16
    add     x0, x0, x2              // campo checksum ICMP (+14+ihl+2)
    bl      net_store_csum
    mov     x0, x21
    ldr     w1, [sp, #40]
    add     w1, w1, #14
    bl      net_send_frame
    b       net_disp_ret

net_disp_udp:
    // DHCP: dst port 68; DNS: dst port da consulta pendente
    add     x0, x19, #14
    add     x0, x0, x21             // UDP
    add     x0, x0, #2
    bl      net_load_be16
    str     w0, [sp, #44]           // dst port
    cmp     w0, #68
    b.ne    net_disp_dns
    bl      net_dhcp_parse          // x19=frame w21=IHL [sp,#40]=total
    b       net_disp_ret
net_disp_dns:
    adrp    x0, ntp_pending
    add     x0, x0, :lo12:ntp_pending
    ldr     w0, [x0]
    cbz     w0, net_disp_dns2
    ldr     w0, [sp, #44]
    adrp    x1, ntp_local_port
    add     x1, x1, :lo12:ntp_local_port
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    net_disp_dns2
    mov     x0, x19
    mov     w1, w21
    ldr     w2, [sp, #40]
    bl      ntp_input
    b       net_disp_ret
net_disp_dns2:
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    ldr     w0, [x0]
    cbz     w0, net_disp_ret
    ldr     w0, [sp, #44]
    adrp    x1, dns_local_port
    add     x1, x1, :lo12:dns_local_port
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    net_disp_ret
    mov     x0, x19                 // frame
    mov     w1, w21                 // IHL
    ldr     w2, [sp, #40]           // IP total length
    bl      dns_input
    b       net_disp_ret

net_disp_ret:
    ldr     x30, [sp, #32]
    ldp     x19, x21, [sp], #48
    ret

// ------------------------------------------------------------
// net_dhcp_parse: chamado de net_dispatch_frame com
// x19=frame, w21=IHL, [sp,#40]=IP total length (frame do
// dispatch). Nao mexe nos registos guardados do dispatch
// alem de x19-x21 (preservados por ele).
// ------------------------------------------------------------
net_dhcp_parse:
    stp     x22, x24, [sp, #-48]!
    str     x30, [sp, #32]
    adrp    x0, net_config_dhcp
    add     x0, x0, :lo12:net_config_dhcp
    ldr     w0, [x0]
    cbz     w0, net_dhcp_parse_ret  // estatico: ignorar DHCP
    // BOOTP = frame + 14 + IHL + 8
    add     x22, x19, #14
    add     x22, x22, x21
    add     x22, x22, #8
    ldr     w0, [sp, #88]           // total length (sp do dispatch
                                    // = sp atual + 48; slot #40)
    sub     w0, w0, w21
    sub     w0, w0, #8              // comprimento BOOTP+opcoes
    cmp     w0, #240
    b.lt    net_dhcp_parse_ret
    str     w0, [sp, #40]           // guardar comprimento util
    ldrb    w0, [x22]
    cmp     w0, #2                  // op = reply?
    b.ne    net_dhcp_parse_ret
    ldr     w0, [x22, #4]           // xid
    adrp    x1, net_dhcp_xid
    add     x1, x1, :lo12:net_dhcp_xid
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    net_dhcp_parse_ret
    // cookie
    ldrb    w0, [x22, #236]
    cmp     w0, #0x63
    b.ne    net_dhcp_parse_ret
    ldrb    w0, [x22, #237]
    cmp     w0, #0x82
    b.ne    net_dhcp_parse_ret
    // yiaddr -> oferecido
    add     x0, x22, #16
    ldr     w0, [x0]
    adrp    x1, net_dhcp_offered
    add     x1, x1, :lo12:net_dhcp_offered
    str     w0, [x1]
    // percorrer opcoes a partir de +240
    mov     w23, #240               // offset
    mov     w24, #0                 // tipo de mensagem
net_dhcp_opt_loop:
    ldr     w0, [sp, #40]
    cmp     w23, w0
    b.ge    net_dhcp_opt_done
    ldrb    w1, [x22, x23]          // codigo
    cmp     w1, #255
    b.eq    net_dhcp_opt_done
    cmp     w1, #0                  // pad
    b.ne    1f
    add     w23, w23, #1
    b       net_dhcp_opt_loop
1:  add     w2, w23, #1
    ldr     w0, [sp, #40]
    cmp     w2, w0
    b.ge    net_dhcp_opt_done
    ldrb    w2, [x22, x2]           // comprimento
    add     w3, w23, #2             // inicio dos dados
    add     w4, w3, w2              // fim
    ldr     w0, [sp, #40]
    cmp     w4, w0
    b.gt    net_dhcp_opt_done       // opcao truncada: parar
    cmp     w1, #53
    b.ne    2f
    cbz     w2, 9f
    ldrb    w24, [x22, x3]
    b       9f
2:  cmp     w2, #4
    b.lt    9f
    add     x0, x22, x3
    ldr     w0, [x0]                // valor 4 bytes (IP/lease)
    cmp     w1, #54
    b.ne    3f
    adrp    x1, net_dhcp_server
    add     x1, x1, :lo12:net_dhcp_server
    str     w0, [x1]
    b       9f
3:  cmp     w1, #1
    b.ne    4f
    adrp    x1, net_dhcp_mask
    add     x1, x1, :lo12:net_dhcp_mask
    str     w0, [x1]
    b       9f
4:  cmp     w1, #3
    b.ne    5f
    adrp    x1, net_dhcp_gw
    add     x1, x1, :lo12:net_dhcp_gw
    str     w0, [x1]
    b       9f
5:  cmp     w1, #6
    b.ne    6f
    adrp    x1, net_dhcp_dns
    add     x1, x1, :lo12:net_dhcp_dns
    str     w0, [x1]
    cmp     w2, #8
    b.lt    9f
    add     x0, x22, x3
    ldr     w0, [x0, #4]            // DNS secundario
    adrp    x1, net_dhcp_dns2
    add     x1, x1, :lo12:net_dhcp_dns2
    str     w0, [x1]
    b       9f
6:  cmp     w1, #42
    b.ne    7f
    adrp    x1, net_dhcp_ntp
    add     x1, x1, :lo12:net_dhcp_ntp
    str     w0, [x1]
    b       9f
7:  cmp     w1, #51
    b.ne    9f
    // lease big-endian -> guardar como numero
    add     x0, x22, x3
    bl      net_load_be16
    lsl     w0, w0, #16
    add     x1, x22, x3
    add     x0, x1, #2
    str     w0, [sp, #44]
    bl      net_load_be16
    ldr     w1, [sp, #44]
    orr     w0, w0, w1
    adrp    x1, net_dhcp_lease
    add     x1, x1, :lo12:net_dhcp_lease
    str     w0, [x1]
9:  add     w23, w23, #2
    add     w23, w23, w2
    b       net_dhcp_opt_loop
net_dhcp_opt_done:
    cmp     w24, #2                 // OFFER
    b.eq    net_dhcp_offer
    cmp     w24, #5                 // ACK
    b.eq    net_dhcp_ack
    cmp     w24, #6                 // NAK: recomecar
    b.ne    net_dhcp_parse_ret
    mov     w0, #1
    adrp    x1, net_dhcp_state
    add     x1, x1, :lo12:net_dhcp_state
    str     w0, [x1]
    adrp    x0, net_dhcp_deadline
    add     x0, x0, :lo12:net_dhcp_deadline
    str     xzr, [x0]
    b       net_dhcp_parse_ret
net_dhcp_offer:
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    net_dhcp_parse_ret      // offer fora de tempo
    mov     w0, #2                  // -> request ja no proximo poll
    adrp    x1, net_dhcp_state
    add     x1, x1, :lo12:net_dhcp_state
    str     w0, [x1]
    adrp    x0, net_dhcp_retries
    add     x0, x0, :lo12:net_dhcp_retries
    str     wzr, [x0]
    adrp    x0, net_dhcp_deadline
    add     x0, x0, :lo12:net_dhcp_deadline
    str     xzr, [x0]
    b       net_dhcp_parse_ret
net_dhcp_ack:
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    net_dhcp_parse_ret
    adrp    x0, net_dhcp_offered
    add     x0, x0, :lo12:net_dhcp_offered
    ldr     w0, [x0]
    cbz     w0, net_dhcp_parse_ret
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    str     w0, [x1]
    adrp    x0, net_dhcp_mask
    add     x0, x0, :lo12:net_dhcp_mask
    ldr     w0, [x0]
    adrp    x1, net_mask
    add     x1, x1, :lo12:net_mask
    str     w0, [x1]
    adrp    x0, net_dhcp_gw
    add     x0, x0, :lo12:net_dhcp_gw
    ldr     w0, [x0]
    adrp    x1, net_gw
    add     x1, x1, :lo12:net_gw
    str     w0, [x1]
    adrp    x0, net_dhcp_dns
    add     x0, x0, :lo12:net_dhcp_dns
    ldr     w0, [x0]
    adrp    x1, net_dns
    add     x1, x1, :lo12:net_dns
    str     w0, [x1]
    adrp    x0, net_dhcp_dns2
    add     x0, x0, :lo12:net_dhcp_dns2
    ldr     w0, [x0]
    adrp    x1, net_dns2
    add     x1, x1, :lo12:net_dns2
    str     w0, [x1]
    mov     w0, #3
    adrp    x1, net_dhcp_state
    add     x1, x1, :lo12:net_dhcp_state
    str     w0, [x1]
    adrp    x0, net_dhcp_ntp
    add     x0, x0, :lo12:net_dhcp_ntp
    ldr     w0, [x0]
    adrp    x1, ntp_dhcp_server
    add     x1, x1, :lo12:ntp_dhcp_server
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, net_ready
    add     x1, x1, :lo12:net_ready
    str     w0, [x1]
    bl      ntp_on_network_up       // sem RTC: hora vem da rede
    bl      dns_cache_clear         // rede nova: cache DNS antiga fora
    adrp    x0, msg_net_dhcp_ok
    add     x0, x0, :lo12:msg_net_dhcp_ok
    bl      print_string
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    bl      net_print_ip
    adrp    x0, msg_net_dhcp_gw
    add     x0, x0, :lo12:msg_net_dhcp_gw
    bl      print_string
    adrp    x0, net_gw
    add     x0, x0, :lo12:net_gw
    bl      net_print_ip
    mov     w0, #'\n'
    bl      putc
    bl      net_send_gratuitous_arp
net_dhcp_parse_ret:
    ldr     x30, [sp, #32]
    ldp     x22, x24, [sp], #48
    ret

// ------------------------------------------------------------
// net_poll: RX + link + DHCP. Ver API no cabecalho.
// ------------------------------------------------------------
net_poll:
    stp     x19, x22, [sp, #-48]!
    str     x30, [sp, #32]
    mov     w19, #0                 // frames processados
    // Wi-Fi primeiro (scan/join/EAPOL/RX/auto apos login),
    // mesmo sem Ethernet: o DHCP do Wi-Fi nao pode ficar
    // atras de net_dev_addr nem do interruptor da LAN.
    bl      wifi_tick
    adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    net_poll_dhcp           // Wi-Fi: RX ja foi no tick
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    cbz     w0, net_poll_dhcp
    bl      net_now_ms
    mov     x20, x0                 // agora (ms)
    adrp    x0, net_next_link_check
    add     x0, x0, :lo12:net_next_link_check
    ldr     x1, [x0]
    cmp     x20, x1
    b.lt    net_poll_rx
    add     x1, x20, #500
    str     x1, [x0]
    bl      net_update_link
net_poll_rx:
    mov     w21, #0                 // tentativas RX neste poll
net_poll_rx_loop:
    cmp     w21, #8
    b.ge    net_poll_dhcp
    add     w21, w21, #1
    mov     w0, #1                  // IN
    adrp    x1, net_rx_buf
    add     x1, x1, :lo12:net_rx_buf
    mov     w2, #2048
    bl      net_bulk_xfer
    cbnz    w0, net_poll_dhcp       // NAK/erro: nada (mais) p/ ler
    adrp    x0, net_bulk_done
    add     x0, x0, :lo12:net_bulk_done
    ldr     w22, [x0]               // bytes recebidos
    cbz     w22, net_poll_dhcp      // ZLP
    // percorrer frames: [status 4B][frame]... (MEF desligado,
    // normalmente so um; o ciclo cobre agregacao na mesma)
    mov     w0, #0
    str     w0, [sp, #40]           // offset
net_poll_frame_loop:
    ldr     w0, [sp, #40]
    add     w1, w0, #4
    cmp     w1, w22
    b.gt    net_poll_rx_loop
    adrp    x2, net_rx_buf
    add     x2, x2, :lo12:net_rx_buf
    add     x2, x2, x0
    ldr     w3, [x2]                // RX status
    lsr     w4, w3, #16
    and     w4, w4, #0x3FFF         // comprimento do frame
    cmp     w4, #14
    b.lt    net_poll_rx_loop
    add     w5, w1, w4
    cmp     w5, w22
    b.gt    net_poll_rx_loop        // truncado/invalido
    tst     w3, #(1 << 15)          // Error Summary?
    b.ne    net_poll_frame_next
    add     x0, x2, #4
    mov     w1, w4
    str     w4, [sp, #44]
    bl      net_dispatch_frame
    ldr     w4, [sp, #44]
    add     w19, w19, #1
    adrp    x0, net_rx_count
    add     x0, x0, :lo12:net_rx_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
net_poll_frame_next:
    add     w4, w4, #3
    and     w4, w4, #~3             // alinhar a 4
    ldr     w0, [sp, #40]
    add     w0, w0, #4
    add     w0, w0, w4
    str     w0, [sp, #40]
    b       net_poll_frame_loop
net_poll_dhcp:
    adrp    x0, net_config_dhcp
    add     x0, x0, :lo12:net_config_dhcp
    ldr     w0, [x0]
    cbz     w0, net_poll_ret        // estatico: sem DHCP
    // link do meio ativo: Ethernet net_link ou Wi-Fi ligado
    adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    1f
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cbz     w0, net_poll_ret
    b       2f
1:  adrp    x0, net_link
    add     x0, x0, :lo12:net_link
    ldr     w0, [x0]
    cbz     w0, net_poll_ret
2:
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    ldr     w21, [x0]
    cmp     w21, #1
    b.eq    1f
    cmp     w21, #2
    b.ne    net_poll_ret
1:  bl      net_now_ms
    mov     x20, x0
    adrp    x0, net_dhcp_deadline
    add     x0, x0, :lo12:net_dhcp_deadline
    ldr     x1, [x0]
    cmp     x20, x1
    b.lt    net_poll_ret
    cmp     w21, #1
    b.eq    2f
    mov     w0, #3                  // REQUEST
    b       3f
2:  mov     w0, #1                  // DISCOVER
3:  bl      net_dhcp_send
    // backoff: 2s, 4s, 8s, depois 10s
    adrp    x0, net_dhcp_retries
    add     x0, x0, :lo12:net_dhcp_retries
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    sub     w1, w1, #1
    cmp     w1, #3
    b.le    4f
    mov     w1, #3
4:  mov     x2, #2000
    lsl     x2, x2, x1
    movz    x3, #10000
    cmp     x2, x3
    b.le    5f
    mov     x2, #10000
5:  add     x2, x20, x2
    adrp    x0, net_dhcp_deadline
    add     x0, x0, :lo12:net_dhcp_deadline
    str     x2, [x0]
net_poll_ret:
    bl      usb_hotplug_poll        // HID hotplug (throttle interno)
    bl      tcp_tick                  // retransmissoes TCP (legado)
    bl      tcpm_tick                 // multi-ligacao + listen
    bl      ntp_tick                  // relogio pela rede (async)
    bl      ssh_poll                  // servidor SSH (se ativado)
    mov     w0, w19
    ldr     x30, [sp, #32]
    ldp     x19, x22, [sp], #48
    ret

// ------------------------------------------------------------
// net_status_print / cmd_net
// ------------------------------------------------------------
net_status_print:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    cbz     w0, net_status_none
    adrp    x0, msg_net_status1
    add     x0, x0, :lo12:msg_net_status1
    bl      print_string
    adrp    x0, net_dev_pid
    add     x0, x0, :lo12:net_dev_pid
    ldr     w0, [x0]
    bl      net_print_hex16
    adrp    x0, msg_net_status_addr
    add     x0, x0, :lo12:msg_net_status_addr
    bl      print_string
    adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_net_status_ep
    add     x0, x0, :lo12:msg_net_status_ep
    bl      print_string
    adrp    x0, net_ep_in
    add     x0, x0, :lo12:net_ep_in
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_net_status_ep2
    add     x0, x0, :lo12:msg_net_status_ep2
    bl      print_string
    adrp    x0, net_ep_out
    add     x0, x0, :lo12:net_ep_out
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, net_ep_fallback
    add     x0, x0, :lo12:net_ep_fallback
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, msg_net_status_fallback
    add     x0, x0, :lo12:msg_net_status_fallback
    bl      print_string
1:  mov     w0, #'\n'
    bl      putc
    adrp    x0, msg_net_mac
    add     x0, x0, :lo12:msg_net_mac
    bl      print_string
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    bl      net_print_mac
    mov     w0, #'\n'
    bl      putc
    adrp    x0, msg_net_link
    add     x0, x0, :lo12:msg_net_link
    bl      print_string
    adrp    x0, net_link
    add     x0, x0, :lo12:net_link
    ldr     w0, [x0]
    cbz     w0, net_status_linkdown
    adrp    x0, msg_net_linkup
    add     x0, x0, :lo12:msg_net_linkup
    bl      print_string
    adrp    x0, net_speed
    add     x0, x0, :lo12:net_speed
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_net_mbps
    add     x0, x0, :lo12:msg_net_mbps
    bl      print_string
    adrp    x0, net_duplex
    add     x0, x0, :lo12:net_duplex
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, msg_net_full
    add     x0, x0, :lo12:msg_net_full
    bl      print_string
    b       3f
2:  adrp    x0, msg_net_half
    add     x0, x0, :lo12:msg_net_half
    bl      print_string
3:  mov     w0, #'\n'
    bl      putc
    b       net_status_ip
net_status_linkdown:
    adrp    x0, msg_net_linkdown
    add     x0, x0, :lo12:msg_net_linkdown
    bl      print_string
net_status_ip:
    adrp    x0, msg_net_ip
    add     x0, x0, :lo12:msg_net_ip
    bl      print_string
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, net_status_noip
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    bl      net_print_ip
    adrp    x0, msg_net_mask
    add     x0, x0, :lo12:msg_net_mask
    bl      print_string
    adrp    x0, net_mask
    add     x0, x0, :lo12:net_mask
    bl      net_print_ip
    adrp    x0, msg_net_gw
    add     x0, x0, :lo12:msg_net_gw
    bl      print_string
    adrp    x0, net_gw
    add     x0, x0, :lo12:net_gw
    bl      net_print_ip
    adrp    x0, msg_net_dns
    add     x0, x0, :lo12:msg_net_dns
    bl      print_string
    adrp    x0, net_dns
    add     x0, x0, :lo12:net_dns
    bl      net_print_ip
    adrp    x0, net_dns2
    add     x0, x0, :lo12:net_dns2
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, msg_net_dns2
    add     x0, x0, :lo12:msg_net_dns2
    bl      print_string
    adrp    x0, net_dns2
    add     x0, x0, :lo12:net_dns2
    bl      net_print_ip
1:  adrp    x0, net_config_dhcp
    add     x0, x0, :lo12:net_config_dhcp
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, msg_net_mode_dhcp
    add     x0, x0, :lo12:msg_net_mode_dhcp
    bl      print_string
    b       3f
2:  adrp    x0, msg_net_mode_static
    add     x0, x0, :lo12:msg_net_mode_static
    bl      print_string
3:  mov     w0, #'\n'
    bl      putc
    b       net_status_counters
net_status_noip:
    adrp    x0, msg_net_noip
    add     x0, x0, :lo12:msg_net_noip
    bl      print_string
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_net_noip2
    add     x0, x0, :lo12:msg_net_noip2
    bl      print_string
net_status_counters:
    adrp    x0, msg_net_counters
    add     x0, x0, :lo12:msg_net_counters
    bl      print_string
    adrp    x0, net_rx_count
    add     x0, x0, :lo12:net_rx_count
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_net_tx
    add     x0, x0, :lo12:msg_net_tx
    bl      print_string
    adrp    x0, net_tx_count
    add     x0, x0, :lo12:net_tx_count
    ldr     w0, [x0]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       net_status_ret
net_status_none:
    adrp    x0, msg_net_none
    add     x0, x0, :lo12:msg_net_none
    bl      print_string
net_status_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// cmd_net: se ja houver IP, so poll+estado. Senao net_init e
// polling ate DHCP concluir, ~20s, ou tecla q/Esc na consola.
cmd_net:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbnz    w0, cmd_net_status
    adrp    x0, msg_net_start
    add     x0, x0, :lo12:msg_net_start
    bl      print_string
    bl      net_init
    cmp     w0, #1
    b.eq    cmd_net_nodev
    cmp     w0, #2
    b.eq    cmd_net_regerr
    bl      net_now_ms
    movz    x1, #20000
    add     x19, x0, x1             // prazo
cmd_net_loop:
    bl      net_poll
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbnz    w0, cmd_net_status
    bl      uart_try_getc
    cmp     w0, #'q'
    b.eq    cmd_net_status
    cmp     w0, #27
    b.eq    cmd_net_status
    bl      net_now_ms
    cmp     x0, x19
    b.ge    cmd_net_timeout
    mov     x0, #10
    bl      delay_ms
    b       cmd_net_loop
cmd_net_timeout:
    adrp    x0, msg_net_timeout
    add     x0, x0, :lo12:msg_net_timeout
    bl      print_string
cmd_net_status:
    bl      net_poll
    bl      net_status_print
    b       cmd_net_ret
cmd_net_nodev:
    adrp    x0, msg_net_nodev
    add     x0, x0, :lo12:msg_net_nodev
    bl      print_string
    b       cmd_net_ret
cmd_net_regerr:
    adrp    x0, msg_net_regerr
    add     x0, x0, :lo12:msg_net_regerr
    bl      print_string
cmd_net_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ============================================================
// 1b. TCP sobre IPv4 + cache ARP (v0.6)
//
// Uma ligacao de cada vez (chega para email/chat/teste e
// simplifica buffers e retransmissao; a API nao tem handles
// por isso mesmo). Cliente apenas: sem listen/accept.
// Handshake SYN/SYN-ACK/ACK (opcao MSS 1200), envio com
// janela do par, ACK cumulativo, retransmissao do segmento
// mais antigo por timeout (RTO 1s, backoff x2 ate 8s, max
// 8 tentativas -> aborta com tcp_err), rececao ordenada:
// so aceita bytes em sequencia (fora de ordem e descartado
// com ACK duplicado, o par retransmite; sem reassembly),
// janela anunciada = espaco livre no anel RX de 4096 bytes,
// FIN nos dois sentidos, RST recebido/enviado em erro.
// Checksum TCP com pseudo-cabecalho, correto.
//
// API (tudo nao-bloqueante; o progresso vem de net_poll,
// que chama tcp_tick, e de tcp_input no dispatch IPv4):
//   tcp_connect  x0=IP destino (4 bytes ordem de rede)
//                w1=porta -> w0=0 a ligar, 1 ocupado,
//                2 sem IP (corre 'net'), 3 IP invalido
//   tcp_send     x0=buf w1=len -> w0=bytes aceites (0 se
//                nao estabelecido ou buffer TX cheio: 2048)
//   tcp_recv     x0=buf w1=max -> w0=bytes lidos (0=nenhum)
//   tcp_close    FIN depois de drenar o TX (gracioso)
//   tcp_abort    RST e fecha ja
//   tcp_state    .word 0 fechado 1 SYN enviado
//                2 estabelecido 3 FIN enviado (a fechar)
//   tcp_eof      .word 1 quando o par fechou (FIN recebido)
//   tcp_err      .word 0 ok 1 timeout 2 RST/recusado
//                3 sem MAC (ARP sem resposta)
//   cmd_tcp      shell: "tcp <IP ou nome> <porta> [texto...]"
//                (dispatch em boot.S: starts_with "tcp ")
//   net_resolve  x0=nome (ASCII, \0) x1=saida(4B) -> w0=0 ok
//                ou 1..7 (ver seccao DNS abaixo). Bloqueante;
//                aceita IP literal sem tocar na rede. E a
//                funcao a ligar de outros sitios (ex.: mail.S
//                aceitar hostname nos campos *_ip: chamar
//                net_resolve(campo, ip4) em vez de net_parse_ip
//                e tratar w0!=0 como erro de configuracao/rede;
//                atencao: bloqueia a GUI ate ~6 s no pior caso)
//   net_parse_ip x0=texto x1=saida(4B) -> x0=ptr apos o IP
//                ou 0 se invalido (usado tambem por mail.S)
//   net_send_ipv4 x0=dst w1=proto x2=payload w3=len
//                -> w0=0 ok 1 sem MAC (ARP pedido) 2 erro
//
// ARP: cache de 4 entradas aprendida de qualquer pacote ARP
// (pedido/resposta) + pedidos ativos para o next-hop
// (destino se na mesma rede, senao gateway do DHCP).
// Sem MAC, o SYN espera e tcp_tick repete ARP+SYN.
// ============================================================

.equ TCP_CLOSED, 0
.equ TCP_SYN_SENT, 1
.equ TCP_ESTAB, 2
.equ TCP_FIN_WAIT, 3
.equ TCP_F_FIN, 1
.equ TCP_F_SYN, 2
.equ TCP_F_RST, 4
.equ TCP_F_PSH, 8
.equ TCP_F_ACK, 16
.equ TCP_MSS, 1200
.equ TCP_RX_SIZE, 4096
.equ TCP_TX_SIZE, 2048

// ---------- configuracao IP: DHCP ou estatico (v0.8) ----------
// API para Configuracoes (settings.S guarda os valores e
// chama net_config_apply ao arrancar e ao mudar):
//   struct net_config (24 bytes, IPs em ordem de rede):
//     +0  u32 dhcp (1=DHCP, 0=estatico)
//     +4  ip[4]  +8 mask[4]  +12 gw[4]
//     +16 dns1[4]  +20 dns2[4]
//   net_config_apply(x0=&struct) -> w0:
//     0 aplicado ja, 1 invalido (nada muda),
//     2 guardado (sem Ethernet ainda; net_init aplica)
//   net_config_get(x0=&struct) preenche com o desejado.
//   net_config_apply_dhcp() = apply com dhcp=1.
//   Variaveis: net_config_dhcp (1/0), net_static_ip/mask/
//     gw/dns/dns2 (desejado), net_dns2 (secundario em uso;
//     net_ip/mask/gw/dns continuam a ser os em uso).
// Estatico: ARP/rotas (net_next_hop)/DNS/NTP usam os
// valores manuais; DHCP tardio e ignorado; gratuitous ARP
// anuncia o IP. DNS: primario, secundario na 2a tentativa,
// 8.8.8.8 so se ambos vazios. Voltar a DHCP limpa o IP e
// recomeca DISCOVER no proximo net_poll. O Wi-Fi entra
// pelo mesmo caminho quando e o meio ativo (seccao 2).
.weak net_dev_addr
.weak net_dhcp_state
.weak net_dhcp_retries
.weak net_dhcp_deadline
.weak net_send_gratuitous_arp

// net_cfg_ip_ok: w0=ip (ordem de rede em registo LE) ->
// w0=1 se unicast plausivel (1o octeto 1..223, nao 127)
net_cfg_ip_ok:
    and     w1, w0, #0xFF
    cbz     w1, 9f
    cmp     w1, #223
    b.gt    9f
    cmp     w1, #127
    b.eq    9f
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// net_config_validate: x0=struct -> w0=0 ok/1 invalido
net_config_validate:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    cbz     x19, 9f
    ldr     w0, [x19]
    cbnz    w0, 8f                  // DHCP: sempre valido
    ldr     w20, [x19, #4]          // ip
    mov     w0, w20
    bl      net_cfg_ip_ok
    cbz     w0, 9f
    ldr     w21, [x19, #8]          // mask
    cbz     w21, 9f
    movz    w0, #65535
    movk    w0, #65535, lsl #16
    cmp     w21, w0
    b.eq    9f
    // mascara contigua (em ordem de rede: inverter bytes)
    rev     w0, w21
    mvn     w0, w0
    add     w1, w0, #1
    and     w2, w0, w1
    cbnz    w2, 9f
    // host nao pode ser rede nem broadcast
    mvn     w0, w21
    and     w1, w20, w0
    cbz     w1, 9f
    cmp     w1, w0
    b.eq    9f
    ldr     w22, [x19, #12]         // gw (0 = sem gateway)
    cbz     w22, 1f
    mov     w0, w22
    bl      net_cfg_ip_ok
    cbz     w0, 9f
    cmp     w22, w20
    b.eq    9f
    and     w0, w22, w21
    and     w1, w20, w21
    cmp     w0, w1
    b.ne    9f                      // gateway fora da rede
1:  mov     w23, #16                // dns1, depois dns2
2:  ldr     w24, [x19, x23]
    cbz     w24, 3f
    mov     w0, w24
    bl      net_cfg_ip_ok
    cbz     w0, 9f
    and     w0, w24, w21
    and     w1, w20, w21
    cmp     w0, w1
    b.eq    3f
    cbz     w22, 9f                 // DNS fora sem gateway
3:  add     w23, w23, #4
    cmp     w23, #24
    b.lt    2b
8:  mov     w0, #0
    b       7f
9:  mov     w0, #1
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// Estado do meio ativo (v0.12): definido aqui, junto do
// primeiro uso na seccao TCP, para os harnesses que extraem
// esta seccao (test_dns/test_net_config/test_tcp_host/
// test_ntp_tcp_multi) ligarem sem settings.S nem a cauda de
// dados de net.S. net_iface_active: 0 nenhum, 1 Ethernet,
// 2 Wi-Fi. wifi_connected: 1 se associado (settings.S e a
// barra superior so leem/escrevem; a definicao vive aqui).
.section .data,"aw",@progbits
.align 2
net_iface_active: .word 0
wifi_connected:   .word 0
.section .text,"ax",@progbits

// net_cfg_device_present -> w0=1 se ha meio ativo com link
// (Ethernet inicializado ou Wi-Fi associado); sem meio, a
// config fica so guardada (net_config_apply devolve 2).
net_cfg_device_present:
    adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    1f
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w0, ne
    ret
1:  adrp    x0, net_dev_addr
    add     x0, x0, :lo12:net_dev_addr
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w0, ne
    ret

// net_cfg_clear_caches: ARP + DNS (rede mudou)
net_cfg_clear_caches:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, arp_cache
    add     x0, x0, :lo12:arp_cache
    mov     w1, #0
    mov     x2, #64
    bl      net_memset
    bl      dns_cache_clear
    ldp     x19, x30, [sp], #16
    ret

net_config_apply:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    bl      net_config_validate
    cbnz    w0, 91f
    ldr     w20, [x19]              // dhcp?
    adrp    x0, net_config_dhcp
    add     x0, x0, :lo12:net_config_dhcp
    str     w20, [x0]
    // guardar desejado (estatico)
    ldr     w0, [x19, #4]
    adrp    x1, net_static_ip
    add     x1, x1, :lo12:net_static_ip
    str     w0, [x1]
    ldr     w0, [x19, #8]
    adrp    x1, net_static_mask
    add     x1, x1, :lo12:net_static_mask
    str     w0, [x1]
    ldr     w0, [x19, #12]
    adrp    x1, net_static_gw
    add     x1, x1, :lo12:net_static_gw
    str     w0, [x1]
    ldr     w0, [x19, #16]
    adrp    x1, net_static_dns
    add     x1, x1, :lo12:net_static_dns
    str     w0, [x1]
    ldr     w0, [x19, #20]
    adrp    x1, net_static_dns2
    add     x1, x1, :lo12:net_static_dns2
    str     w0, [x1]
    bl      net_cfg_clear_caches
    bl      net_cfg_device_present
    mov     w21, w0
    cbnz    w20, 5f
    // ---- estatico ----
    ldr     w0, [x19, #4]
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    str     w0, [x1]
    ldr     w0, [x19, #8]
    adrp    x1, net_mask
    add     x1, x1, :lo12:net_mask
    str     w0, [x1]
    ldr     w0, [x19, #12]
    adrp    x1, net_gw
    add     x1, x1, :lo12:net_gw
    str     w0, [x1]
    ldr     w0, [x19, #16]
    adrp    x1, net_dns
    add     x1, x1, :lo12:net_dns
    str     w0, [x1]
    ldr     w0, [x19, #20]
    adrp    x1, net_dns2
    add     x1, x1, :lo12:net_dns2
    str     w0, [x1]
    adrp    x0, ntp_dhcp_server
    add     x0, x0, :lo12:ntp_dhcp_server
    str     wzr, [x0]               // NTP via pool/DNS manual
    // parar DHCP
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    cbz     x0, 1f
    str     wzr, [x0]
1:  cbz     w21, 92f
    mov     w0, #1
    adrp    x1, net_ready
    add     x1, x1, :lo12:net_ready
    str     w0, [x1]
    adrp    x0, net_send_gratuitous_arp
    add     x0, x0, :lo12:net_send_gratuitous_arp
    cbz     x0, 2f
    bl      net_send_gratuitous_arp
2:  bl      ntp_on_network_up
    b       80f
5:  // ---- DHCP ----
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    str     wzr, [x0]
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    str     wzr, [x0]
    adrp    x0, net_mask
    add     x0, x0, :lo12:net_mask
    str     wzr, [x0]
    adrp    x0, net_gw
    add     x0, x0, :lo12:net_gw
    str     wzr, [x0]
    adrp    x0, net_dns
    add     x0, x0, :lo12:net_dns
    str     wzr, [x0]
    adrp    x0, net_dns2
    add     x0, x0, :lo12:net_dns2
    str     wzr, [x0]
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    cbz     x0, 6f
    mov     w1, #1                  // discover
    str     w1, [x0]
6:  adrp    x0, net_dhcp_retries
    add     x0, x0, :lo12:net_dhcp_retries
    cbz     x0, 61f
    str     wzr, [x0]
61: adrp    x0, net_dhcp_deadline
    add     x0, x0, :lo12:net_dhcp_deadline
    cbz     x0, 62f
    str     xzr, [x0]               // ja no proximo poll
62: cbz     w21, 92f
80: mov     w0, #0
    b       7f
91: mov     w0, #1
    b       7f
92: adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    str     wzr, [x0]
    mov     w0, #2
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

net_config_apply_dhcp:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w0, #1
    str     w0, [sp, #24]
    add     x0, sp, #24
    // struct temporaria de 24B nao cabe: usar buffer global
    adrp    x19, net_cfg_tmp
    add     x19, x19, :lo12:net_cfg_tmp
    mov     x0, x19
    mov     w1, #0
    mov     x2, #24
    bl      net_memset
    mov     w0, #1
    str     w0, [x19]
    mov     x0, x19
    bl      net_config_apply
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

net_config_get:
    adrp    x1, net_config_dhcp
    add     x1, x1, :lo12:net_config_dhcp
    ldr     w1, [x1]
    str     w1, [x0]
    adrp    x1, net_static_ip
    add     x1, x1, :lo12:net_static_ip
    ldr     w1, [x1]
    str     w1, [x0, #4]
    adrp    x1, net_static_mask
    add     x1, x1, :lo12:net_static_mask
    ldr     w1, [x1]
    str     w1, [x0, #8]
    adrp    x1, net_static_gw
    add     x1, x1, :lo12:net_static_gw
    ldr     w1, [x1]
    str     w1, [x0, #12]
    adrp    x1, net_static_dns
    add     x1, x1, :lo12:net_static_dns
    ldr     w1, [x1]
    str     w1, [x0, #16]
    adrp    x1, net_static_dns2
    add     x1, x1, :lo12:net_static_dns2
    ldr     w1, [x1]
    str     w1, [x0, #20]
    ret

net_config_is_static:
    adrp    x0, net_config_dhcp
    add     x0, x0, :lo12:net_config_dhcp
    ldr     w0, [x0]
    cmp     w0, #0
    cset    w0, eq
    ret

// ---------- cache ARP ----------
// arp_learn: x0=ip x1=mac
arp_learn:
    ldr     w2, [x0]                  // ip 0.0.0.0 nao aprende
    cbz     w2, 9f
    adrp    x2, arp_cache
    add     x2, x2, :lo12:arp_cache
    mov     w3, #0                    // i
1:  cmp     w3, #4
    b.ge    3f
    add     x4, x2, w3, uxtw #4       // entrada 16B
    ldrb    w5, [x4, #10]             // valido?
    cbz     w5, 4f                    // livre: usar
    mov     x5, x4
    mov     x6, x0
    mov     w7, #0
2:  cmp     w7, #4
    b.ge    4f                        // mesmo IP: atualizar
    ldrb    w8, [x5, x7]
    ldrb    w9, [x6, x7]
    cmp     w8, w9
    b.ne    5f
    add     w7, w7, #1
    b       2b
5:  add     w3, w3, #1
    b       1b
3:  // cache cheia: substituir rotativamente
    adrp    x3, arp_victim
    add     x3, x3, :lo12:arp_victim
    ldr     w4, [x3]
    add     w5, w4, #1
    and     w5, w5, #3
    str     w5, [x3]
    add     x4, x2, w4, uxtw #4
4:  // gravar ip+mac+valido em x4
    mov     w7, #0
6:  cmp     w7, #4
    b.ge    7f
    ldrb    w8, [x0, x7]
    strb    w8, [x4, x7]
    add     w7, w7, #1
    b       6b
7:  mov     w7, #0
8:  cmp     w7, #6
    b.ge    10f
    ldrb    w8, [x1, x7]
    add     w9, w7, #4
    strb    w8, [x4, x9]
    add     w7, w7, #1
    b       8b
10: mov     w7, #1
    strb    w7, [x4, #10]
9:  ret

// arp_lookup: x0=ip -> x0=ptr mac ou 0
arp_lookup:
    adrp    x1, arp_cache
    add     x1, x1, :lo12:arp_cache
    mov     w2, #0
1:  cmp     w2, #4
    b.ge    9f
    add     x3, x1, w2, uxtw #4
    ldrb    w4, [x3, #10]
    cbz     w4, 3f
    mov     w4, #0
2:  cmp     w4, #4
    b.ge    4f
    ldrb    w5, [x3, x4]
    ldrb    w6, [x0, x4]
    cmp     w5, w6
    b.ne    3f
    add     w4, w4, #1
    b       2b
4:  add     x0, x3, #4
    ret
3:  add     w2, w2, #1
    b       1b
9:  mov     x0, #0
    ret

// arp_request: x0=ip alvo (broadcast, usa net_frame_buf)
arp_request:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x20, x0
    adrp    x19, net_frame_buf
    add     x19, x19, :lo12:net_frame_buf
    mov     x0, x19
    mov     w1, #0
    mov     x2, #42
    bl      net_memset
    mov     w0, #0xFF
    mov     w1, #0
1:  strb    w0, [x19, x1]
    add     w1, w1, #1
    cmp     w1, #6
    b.lt    1b
    add     x0, x19, #6
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #0x08
    strb    w0, [x19, #12]
    mov     w0, #0x06
    strb    w0, [x19, #13]
    mov     w0, #1
    strb    w0, [x19, #15]            // htype=1
    mov     w0, #0x08
    strb    w0, [x19, #16]            // ptype=0x0800
    mov     w0, #6
    strb    w0, [x19, #18]
    mov     w0, #4
    strb    w0, [x19, #19]
    mov     w0, #1
    strb    w0, [x19, #21]            // oper=request
    add     x0, x19, #22
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    add     x0, x19, #28
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    // target MAC a zero (ja), target IP em +38
    add     x0, x19, #38
    mov     x1, x20
    mov     x2, #4
    bl      net_memcpy
    mov     x0, x19
    mov     w1, #42
    bl      net_send_frame
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// net_next_hop: x0=dst -> x0=ip do next-hop (dst ou gateway)
net_next_hop:
    adrp    x1, net_mask
    add     x1, x1, :lo12:net_mask
    ldr     w1, [x1]
    cbz     w1, 9f                    // sem mascara: direto
    ldr     w2, [x0]
    and     w2, w2, w1
    adrp    x3, net_ip
    add     x3, x3, :lo12:net_ip
    ldr     w3, [x3]
    and     w3, w3, w1
    cmp     w2, w3
    b.eq    9f                        // mesma rede
    adrp    x1, net_gw
    add     x1, x1, :lo12:net_gw
    ldr     w2, [x1]
    cbz     w2, 9f                    // sem gateway: direto
    mov     x0, x1
9:  ret

// net_send_ipv4: x0=dst w1=proto x2=payload w3=len
// -> w0=0 ok, 1 sem MAC (ARP pedido, tenta depois), 2 erro
net_send_ipv4:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0                   // dst
    mov     w20, w1                   // proto
    mov     x21, x2                   // payload
    mov     w22, w3                   // len
    cmp     w22, #1480
    b.gt    ipv4_err
    adrp    x0, ipv4_dst_tmp
    add     x0, x0, :lo12:ipv4_dst_tmp         // guardar dst (x19 muda)
    mov     x1, x19
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, ipv4_err
    mov     x0, x19
    bl      net_next_hop
    bl      arp_lookup                // x0=hop -> mac ou 0
    cbz     x0, ipv4_arp
    // guardar MAC destino na pilha (cache pode mudar? nao aqui)
    str     x0, [sp, #40]
    adrp    x19, tcp_frame_buf
    add     x19, x19, :lo12:tcp_frame_buf
    // cabecalho Ethernet+IP a zero (34 bytes)
    mov     x0, x19
    mov     w1, #0
    mov     x2, #34
    bl      net_memset
    mov     x0, x19
    ldr     x1, [sp, #40]
    mov     x2, #6
    bl      net_memcpy                // MAC destino
    add     x0, x19, #6
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #0x08
    strb    w0, [x19, #12]            // ethertype IPv4
    mov     w0, #0x45
    strb    w0, [x19, #14]            // versao/IHL
    add     w1, w22, #20
    add     x0, x19, #16
    bl      net_store_be16            // comprimento total
    adrp    x0, net_ip_id
    add     x0, x0, :lo12:net_ip_id
    ldr     w1, [x0]
    add     w2, w1, #1
    str     w2, [x0]
    add     x0, x19, #18
    bl      net_store_be16            // identificacao
    mov     w0, #0x40
    strb    w0, [x19, #20]            // DF, sem fragmentos
    mov     w0, #64
    strb    w0, [x19, #22]            // TTL
    strb    w20, [x19, #23]           // protocolo
    add     x0, x19, #26
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy                // IP origem
    // IP destino guardado a entrada
    add     x0, x19, #30
    adrp    x1, ipv4_dst_tmp
    add     x1, x1, :lo12:ipv4_dst_tmp
    mov     x2, #4
    bl      net_memcpy
    add     x0, x19, #34
    mov     x1, x21
    mov     w2, w22
    bl      net_memcpy                // payload
    add     x0, x19, #14
    mov     w1, #20
    bl      net_csum16
    mov     w1, w0
    add     x0, x19, #24
    bl      net_store_csum
    mov     x0, x19
    add     w1, w22, #34
    bl      net_send_frame
    b       ipv4_ret                   // w0 de net_send_frame
ipv4_arp:
    // pedir ARP do next-hop (x0 ja e o hop? nao: arp_lookup
    // devolveu 0; recalcular hop a partir de ipv4_dst_tmp)
    adrp    x0, ipv4_dst_tmp
    add     x0, x0, :lo12:ipv4_dst_tmp
    bl      net_next_hop
    bl      arp_request
    mov     w0, #1
    b       ipv4_ret
ipv4_err:
    mov     w0, #2
ipv4_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ---------- TCP: envio ----------
// tcp_csum: x0=segmento w1=len -> w0=soma dobrada (pseudo
// cabecalho net_ip -> tcp_remote_ip, proto 6). Para gravar:
// complemento big-endian. Para verificar: == 0xFFFF.
tcp_csum:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    // pseudo-cabecalho em sp+40..51? usar area livre sp+16
    add     x0, sp, #16
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    add     x0, sp, #20
    adrp    x1, tcp_remote_ip
    add     x1, x1, :lo12:tcp_remote_ip
    mov     x2, #4
    bl      net_memcpy
    strb    wzr, [sp, #24]
    mov     w0, #6
    strb    w0, [sp, #25]
    add     x0, sp, #26
    mov     w1, w20
    bl      net_store_be16
    add     x0, sp, #16
    mov     w1, #12
    bl      net_csum16
    str     w0, [sp, #40]
    mov     x0, x19
    mov     w1, w20
    bl      net_csum16
    ldr     w1, [sp, #40]
    add     w0, w0, w1
    lsr     w1, w0, #16
    and     w0, w0, #0xFFFF
    add     w0, w0, w1
    lsr     w1, w0, #16
    add     w0, w0, w1
    and     w0, w0, #0xFFFF
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// tcp_send_segment: w0=flags x1=dados w2=len w3=seq
// ack = tcp_rcv_nxt, janela = livre no RX. -> w0 de
// net_send_ipv4 (0 ok, 1 sem MAC, 2 erro)
tcp_send_segment:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0                   // flags
    mov     x20, x1                   // dados
    mov     w21, w2                   // len
    mov     w22, w3                   // seq
    cmp     w21, #TCP_MSS
    b.le    1f
    mov     w21, #TCP_MSS
1:  adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    mov     w1, #0
    mov     x2, #24
    bl      net_memset                // cabecalho a zero
    adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    adrp    x1, tcp_local_port
    add     x1, x1, :lo12:tcp_local_port
    ldr     w1, [x1]
    bl      net_store_be16            // porta origem
    adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    add     x0, x0, #2
    adrp    x1, tcp_remote_port
    add     x1, x1, :lo12:tcp_remote_port
    ldr     w1, [x1]
    bl      net_store_be16            // porta destino
    adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    rev     w1, w22
    str     w1, [x0, #4]              // seq big-endian
    adrp    x1, tcp_rcv_nxt
    add     x1, x1, :lo12:tcp_rcv_nxt
    ldr     w1, [x1]
    rev     w1, w1
    str     w1, [x0, #8]              // ack big-endian
    // data offset: 6 palavras se SYN (opcao MSS), senao 5
    mov     w1, #5
    tst     w19, #TCP_F_SYN
    b.eq    2f
    mov     w1, #6
2:  lsl     w1, w1, #4
    strb    w1, [x0, #12]
    strb    w19, [x0, #13]            // flags
    adrp    x1, tcp_rx_count
    add     x1, x1, :lo12:tcp_rx_count
    ldr     w1, [x1]
    mov     w2, #TCP_RX_SIZE
    sub     w1, w2, w1                // janela anunciada
    add     x0, x0, #14
    bl      net_store_be16
    // opcao MSS no SYN
    tst     w19, #TCP_F_SYN
    b.eq    3f
    adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    mov     w1, #2
    strb    w1, [x0, #20]
    mov     w1, #4
    strb    w1, [x0, #21]
    add     x0, x0, #22
    mov     w1, #TCP_MSS
    bl      net_store_be16
3:  // copiar dados apos cabecalho (20 ou 24)
    mov     w2, #20
    tst     w19, #TCP_F_SYN
    b.eq    4f
    mov     w2, #24
4:  str     w2, [sp, #40]             // hdr len
    cbz     w21, 5f
    adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    add     x0, x0, w2, uxtw
    mov     x1, x20
    mov     w2, w21
    bl      net_memcpy
5:  ldr     w2, [sp, #40]
    add     w2, w2, w21               // len total segmento
    str     w2, [sp, #40]
    adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    mov     w1, w2
    bl      tcp_csum
    mov     w1, w0
    adrp    x0, tcp_seg_buf
    add     x0, x0, :lo12:tcp_seg_buf
    add     x0, x0, #16
    bl      net_store_csum
    adrp    x0, tcp_remote_ip
    add     x0, x0, :lo12:tcp_remote_ip
    mov     w1, #6
    adrp    x2, tcp_seg_buf
    add     x2, x2, :lo12:tcp_seg_buf
    ldr     w3, [sp, #40]
    bl      net_send_ipv4
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// tcp_send_ack: ACK puro (seq=tcp_snd_nxt)
tcp_send_ack:
    stp     x29, x30, [sp, #-16]!
    mov     w0, #TCP_F_ACK
    mov     x1, #0
    mov     w2, #0
    adrp    x3, tcp_snd_nxt
    add     x3, x3, :lo12:tcp_snd_nxt
    ldr     w3, [x3]
    bl      tcp_send_segment
    ldp     x29, x30, [sp], #16
    ret

// tcp_arm_rto: prazo de retransmissao = agora + tcp_rto_ms
tcp_arm_rto:
    stp     x29, x30, [sp, #-16]!
    bl      net_now_ms
    adrp    x1, tcp_rto_ms
    add     x1, x1, :lo12:tcp_rto_ms
    ldr     w1, [x1]
    add     x0, x0, x1
    adrp    x1, tcp_rto_deadline
    add     x1, x1, :lo12:tcp_rto_deadline
    str     x0, [x1]
    ldp     x29, x30, [sp], #16
    ret

// tcp_try_send: envia o que a janela do par permitir e o
// FIN pendente quando o TX drenar. Sem bloquear.
tcp_try_send:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.ne    try_ret
try_loop:
    adrp    x0, tcp_tx_len
    add     x0, x0, :lo12:tcp_tx_len
    ldr     w19, [x0]                 // bytes no buffer
    adrp    x0, tcp_tx_sent
    add     x0, x0, :lo12:tcp_tx_sent
    ldr     w20, [x0]                 // ja enviados (sem ACK)
    cmp     w20, w19
    b.ge    try_fin
    adrp    x0, tcp_peer_win
    add     x0, x0, :lo12:tcp_peer_win
    ldr     w0, [x0]
    sub     w0, w0, w20               // janela utilizavel
    cmp     w0, #0
    b.le    try_ret                   // janela fechada: esperar
    sub     w1, w19, w20              // por enviar
    cmp     w1, w0
    b.le    1f
    mov     w1, w0
1:  cmp     w1, #TCP_MSS
    b.le    2f
    mov     w1, #TCP_MSS
2:  // chunk = w1; guardar
    str     w1, [sp, #24]
    mov     w2, w1                    // chunk (antes de mexer x1!)
    mov     w0, #(TCP_F_ACK | TCP_F_PSH)
    adrp    x1, tcp_tx_buf
    add     x1, x1, :lo12:tcp_tx_buf
    add     x1, x1, w20, uxtw
    adrp    x3, tcp_snd_una
    add     x3, x3, :lo12:tcp_snd_una
    ldr     w3, [x3]
    add     w3, w3, w20               // seq
    bl      tcp_send_segment
    cbnz    w0, try_ret               // sem MAC/erro: tick repete
    ldr     w1, [sp, #24]
    adrp    x0, tcp_tx_sent
    add     x0, x0, :lo12:tcp_tx_sent
    ldr     w2, [x0]
    cbz     w2, 3f
    b       4f
3:  // primeiro byte sem ACK: armar RTO
    str     w1, [sp, #24]
    bl      tcp_arm_rto
    ldr     w1, [sp, #24]
4:  adrp    x0, tcp_tx_sent
    add     x0, x0, :lo12:tcp_tx_sent
    ldr     w2, [x0]
    add     w2, w2, w1
    str     w2, [x0]
    adrp    x0, tcp_snd_nxt
    add     x0, x0, :lo12:tcp_snd_nxt
    ldr     w2, [x0]
    add     w2, w2, w1
    str     w2, [x0]
    b       try_loop
try_fin:
    adrp    x0, tcp_fin_pending
    add     x0, x0, :lo12:tcp_fin_pending
    ldr     w0, [x0]
    cbz     w0, try_ret
    adrp    x0, tcp_tx_len
    add     x0, x0, :lo12:tcp_tx_len
    ldr     w0, [x0]
    cbnz    w0, try_ret               // esperar ACK de tudo
    adrp    x0, tcp_fin_sent
    add     x0, x0, :lo12:tcp_fin_sent
    ldr     w0, [x0]
    cbnz    w0, try_ret
    mov     w0, #(TCP_F_FIN | TCP_F_ACK)
    mov     x1, #0
    mov     w2, #0
    adrp    x3, tcp_snd_nxt
    add     x3, x3, :lo12:tcp_snd_nxt
    ldr     w3, [x3]
    bl      tcp_send_segment
    cbnz    w0, try_ret
    adrp    x0, tcp_fin_sent
    add     x0, x0, :lo12:tcp_fin_sent
    mov     w1, #1
    str     w1, [x0]
    adrp    x0, tcp_snd_nxt
    add     x0, x0, :lo12:tcp_snd_nxt
    ldr     w1, [x0]
    add     w1, w1, #1                // FIN ocupa 1 seq
    str     w1, [x0]
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    mov     w1, #TCP_FIN_WAIT
    str     w1, [x0]
    bl      tcp_arm_rto
try_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- API publica ----------
// tcp_connect: x0=ip w1=porta -> w0=0/1 ocupado/2 sem IP/3 IP mau
tcp_connect:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbnz    w0, conn_busy
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, conn_noip
    ldr     w0, [x19]
    cbz     w0, conn_badip
    cbz     w20, conn_badip
    // guardar destino
    adrp    x0, tcp_remote_ip
    add     x0, x0, :lo12:tcp_remote_ip
    mov     x1, x19
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, tcp_remote_port
    add     x0, x0, :lo12:tcp_remote_port
    str     w20, [x0]
    // porta local efemera rotativa
    adrp    x0, tcp_next_port
    add     x0, x0, :lo12:tcp_next_port
    ldr     w1, [x0]
    add     w2, w1, #1
    movz    w3, #61000
    cmp     w2, w3
    b.lt    1f
    mov     w2, #49152
1:  str     w2, [x0]
    adrp    x0, tcp_local_port
    add     x0, x0, :lo12:tcp_local_port
    str     w1, [x0]
    // ISS do contador (nao previsivel o suficiente p/ LAN)
    mrs     x0, cntpct_el0
    lsr     x0, x0, #4
    adrp    x1, tcp_iss
    add     x1, x1, :lo12:tcp_iss
    str     w0, [x1]
    add     w2, w0, #1
    adrp    x1, tcp_snd_una
    add     x1, x1, :lo12:tcp_snd_una
    str     w0, [x1]                  // una=ISS (SYN por confirmar)
    adrp    x1, tcp_snd_nxt
    add     x1, x1, :lo12:tcp_snd_nxt
    str     w2, [x1]                  // nxt=ISS+1
    adrp    x1, tcp_rcv_nxt
    add     x1, x1, :lo12:tcp_rcv_nxt
    str     wzr, [x1]
    adrp    x1, tcp_tx_len
    add     x1, x1, :lo12:tcp_tx_len
    str     wzr, [x1]
    adrp    x1, tcp_tx_sent
    add     x1, x1, :lo12:tcp_tx_sent
    str     wzr, [x1]
    adrp    x1, tcp_rx_head
    add     x1, x1, :lo12:tcp_rx_head
    str     wzr, [x1]
    adrp    x1, tcp_rx_tail
    add     x1, x1, :lo12:tcp_rx_tail
    str     wzr, [x1]
    adrp    x1, tcp_rx_count
    add     x1, x1, :lo12:tcp_rx_count
    str     wzr, [x1]
    adrp    x1, tcp_eof
    add     x1, x1, :lo12:tcp_eof
    str     wzr, [x1]
    adrp    x1, tcp_err
    add     x1, x1, :lo12:tcp_err
    str     wzr, [x1]
    adrp    x1, tcp_fin_pending
    add     x1, x1, :lo12:tcp_fin_pending
    str     wzr, [x1]
    adrp    x1, tcp_fin_sent
    add     x1, x1, :lo12:tcp_fin_sent
    str     wzr, [x1]
    adrp    x1, tcp_fin_acked
    add     x1, x1, :lo12:tcp_fin_acked
    str     wzr, [x1]
    adrp    x1, tcp_retries
    add     x1, x1, :lo12:tcp_retries
    str     wzr, [x1]
    adrp    x1, tcp_rto_ms
    add     x1, x1, :lo12:tcp_rto_ms
    mov     w2, #1000
    str     w2, [x1]
    adrp    x1, tcp_peer_win
    add     x1, x1, :lo12:tcp_peer_win
    mov     w2, #TCP_MSS
    str     w2, [x1]
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    mov     w1, #TCP_SYN_SENT
    str     w1, [x0]
    // enviar SYN ja (se sem MAC, fica ARP pedido e o tick repete)
    mov     w0, #TCP_F_SYN
    mov     x1, #0
    mov     w2, #0
    adrp    x3, tcp_iss
    add     x3, x3, :lo12:tcp_iss
    ldr     w3, [x3]
    bl      tcp_send_segment
    bl      tcp_arm_rto
    mov     w0, #0
    b       conn_ret
conn_busy:
    mov     w0, #1
    b       conn_ret
conn_noip:
    mov     w0, #2
    b       conn_ret
conn_badip:
    mov     w0, #3
conn_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tcp_send: x0=buf w1=len -> w0=aceites
tcp_send:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.ne    send_none
    adrp    x0, tcp_fin_pending
    add     x0, x0, :lo12:tcp_fin_pending
    ldr     w0, [x0]
    cbnz    w0, send_none
    adrp    x0, tcp_tx_len
    add     x0, x0, :lo12:tcp_tx_len
    ldr     w0, [x0]
    mov     w1, #TCP_TX_SIZE
    sub     w1, w1, w0                // espaco livre
    cmp     w20, w1
    b.le    1f
    mov     w20, w1
1:  cmp     w20, #0
    b.le    send_none
    adrp    x0, tcp_tx_buf
    add     x0, x0, :lo12:tcp_tx_buf
    adrp    x1, tcp_tx_len
    add     x1, x1, :lo12:tcp_tx_len
    ldr     w1, [x1]
    add     x0, x0, w1, uxtw
    mov     x1, x19
    mov     w2, w20
    bl      net_memcpy
    adrp    x0, tcp_tx_len
    add     x0, x0, :lo12:tcp_tx_len
    ldr     w1, [x0]
    add     w1, w1, w20
    str     w1, [x0]
    bl      tcp_try_send
    mov     w0, w20
    b       send_ret
send_none:
    mov     w0, #0
send_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tcp_recv: x0=buf w1=max -> w0=bytes
tcp_recv:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, tcp_rx_count
    add     x0, x0, :lo12:tcp_rx_count
    ldr     w0, [x0]
    cmp     w20, w0
    b.le    1f
    mov     w20, w0
1:  cmp     w20, #0
    b.le    recv_none
    mov     w2, #0                    // i
2:  cmp     w2, w20
    b.ge    3f
    adrp    x0, tcp_rx_tail
    add     x0, x0, :lo12:tcp_rx_tail
    ldr     w3, [x0]
    adrp    x1, tcp_rx_buf
    add     x1, x1, :lo12:tcp_rx_buf
    ldrb    w4, [x1, x3]
    strb    w4, [x19, x2]
    add     w3, w3, #1
    and     w3, w3, #(TCP_RX_SIZE - 1)
    str     w3, [x0]
    add     w2, w2, #1
    b       2b
3:  adrp    x0, tcp_rx_count
    add     x0, x0, :lo12:tcp_rx_count
    ldr     w1, [x0]
    sub     w1, w1, w20
    str     w1, [x0]
    // janela reabriu bastante: avisar o par
    cmp     w20, #1024
    b.lt    4f
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.ne    4f
    bl      tcp_send_ack
4:  mov     w0, w20
    b       recv_ret
recv_none:
    mov     w0, #0
recv_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tcp_close: fecho gracioso (FIN apos drenar TX)
tcp_close:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.eq    1f
    cmp     w0, #TCP_SYN_SENT
    b.ne    2f
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state            // desistir de ligar
    str     wzr, [x0]
    b       2f
1:  adrp    x0, tcp_fin_pending
    add     x0, x0, :lo12:tcp_fin_pending
    mov     w1, #1
    str     w1, [x0]
    bl      tcp_try_send
2:  ldp     x29, x30, [sp], #16
    ret

// tcp_abort: RST (se houver ligacao) e fecha ja
tcp_abort:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #(TCP_F_RST | TCP_F_ACK)
    mov     x1, #0
    mov     w2, #0
    adrp    x3, tcp_snd_nxt
    add     x3, x3, :lo12:tcp_snd_nxt
    ldr     w3, [x3]
    bl      tcp_send_segment
1:  adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    str     wzr, [x0]
    ldp     x29, x30, [sp], #16
    ret

// tcp_tick: retransmissoes com backoff; chamado por net_poll.
// Nunca bloqueia alem de um segmento.
tcp_tick:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w19, [x0]
    cbz     w19, tick_ret
    bl      net_now_ms
    mov     x20, x0                   // agora
    adrp    x0, tcp_rto_deadline
    add     x0, x0, :lo12:tcp_rto_deadline
    ldr     x0, [x0]
    cmp     x20, x0
    b.lt    tick_try
    // prazo esgotado: ha algo por confirmar?
    cmp     w19, #TCP_SYN_SENT
    b.eq    tick_retransmit
    adrp    x0, tcp_tx_sent
    add     x0, x0, :lo12:tcp_tx_sent
    ldr     w0, [x0]
    cbnz    w0, tick_retransmit
    adrp    x0, tcp_fin_sent
    add     x0, x0, :lo12:tcp_fin_sent
    ldr     w0, [x0]
    cbz     w0, tick_try
    adrp    x0, tcp_fin_acked
    add     x0, x0, :lo12:tcp_fin_acked
    ldr     w0, [x0]
    cbnz    w0, tick_try
tick_retransmit:
    adrp    x0, tcp_retries
    add     x0, x0, :lo12:tcp_retries
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    cmp     w1, #8
    b.gt    tick_giveup
    cmp     w19, #TCP_SYN_SENT
    b.ne    1f
    mov     w0, #TCP_F_SYN
    mov     x1, #0
    mov     w2, #0
    adrp    x3, tcp_iss
    add     x3, x3, :lo12:tcp_iss
    ldr     w3, [x3]
    bl      tcp_send_segment
    b       tick_backoff
1:  adrp    x0, tcp_tx_sent
    add     x0, x0, :lo12:tcp_tx_sent
    ldr     w2, [x0]
    cbz     w2, 2f
    cmp     w2, #TCP_MSS
    b.le    3f
    mov     w2, #TCP_MSS
3:  mov     w0, #(TCP_F_ACK | TCP_F_PSH)
    adrp    x1, tcp_tx_buf
    add     x1, x1, :lo12:tcp_tx_buf
    adrp    x3, tcp_snd_una
    add     x3, x3, :lo12:tcp_snd_una
    ldr     w3, [x3]
    bl      tcp_send_segment
    b       tick_backoff
2:  // so o FIN por confirmar
    mov     w0, #(TCP_F_FIN | TCP_F_ACK)
    mov     x1, #0
    mov     w2, #0
    adrp    x3, tcp_snd_nxt
    add     x3, x3, :lo12:tcp_snd_nxt
    ldr     w3, [x3]
    sub     w3, w3, #1
    bl      tcp_send_segment
tick_backoff:
    adrp    x0, tcp_rto_ms
    add     x0, x0, :lo12:tcp_rto_ms
    ldr     w1, [x0]
    lsl     w1, w1, #1
    cmp     w1, #4096
    b.lt    4f
    mov     w1, #8000
4:  str     w1, [x0]
    bl      tcp_arm_rto
tick_try:
    bl      tcp_try_send
    b       tick_ret
tick_giveup:
    // sem resposta: fechar com erro (1=timeout; se nunca houve
    // MAC, o SYN nem saiu: distinguir pelo cache ARP)
    adrp    x0, tcp_err
    add     x0, x0, :lo12:tcp_err
    mov     w1, #1
    str     w1, [x0]
    cmp     w19, #TCP_SYN_SENT
    b.ne    5f
    adrp    x0, tcp_remote_ip
    add     x0, x0, :lo12:tcp_remote_ip
    bl      net_next_hop
    bl      arp_lookup
    cbnz    x0, 5f
    adrp    x0, tcp_err
    add     x0, x0, :lo12:tcp_err
    mov     w1, #3                    // ARP sem resposta
    str     w1, [x0]
5:  adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    str     wzr, [x0]
tick_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- TCP: rececao ----------
// tcp_input: x0=frame w1=IHL w2=IP total (do dispatch IPv4)
tcp_input:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                   // frame
    mov     w20, w1                   // IHL
    mov     w21, w2                   // total IP
    // multi-ligacao/listen primeiro (consome so os seus
    // segmentos; o resto cai para a ligacao legada abaixo)
    mov     x0, x19
    mov     w1, w20
    mov     w2, w21
    bl      tcpm_input
    cbnz    w0, in_ret
    // destino tem de ser o nosso IP
    add     x0, x19, #30
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, in_ret
    add     x22, x19, #14
    add     x22, x22, x20             // cabecalho TCP
    sub     w23, w21, w20             // len segmento
    cmp     w23, #20
    b.lt    in_ret
    // checksum: pseudo usa tcp_remote_ip; se o segmento nao e
    // da nossa ligacao, verificar com o IP origem real seria
    // preciso p/ RST generico. Simplificacao documentada:
    // so processamos segmentos da ligacao atual (origem ==
    // tcp_remote_ip e portas certas) e verificamos checksum
    // nesses; o resto e ignorado em silencio (sem RST), o que
    // e aceitavel num cliente LAN de uma ligacao.
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, in_ret
    add     x0, x19, #26
    adrp    x1, tcp_remote_ip
    add     x1, x1, :lo12:tcp_remote_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, in_ret
    mov     x0, x22
    bl      net_load_be16             // porta origem
    adrp    x1, tcp_remote_port
    add     x1, x1, :lo12:tcp_remote_port
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    in_ret
    add     x0, x22, #2
    bl      net_load_be16             // porta destino
    adrp    x1, tcp_local_port
    add     x1, x1, :lo12:tcp_local_port
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    in_ret
    mov     x0, x22
    mov     w1, w23
    bl      tcp_csum
    mov     w1, #0xFFFF
    cmp     w0, w1
    b.ne    in_ret                    // checksum mau: descartar
    ldr     w24, [x22, #4]
    rev     w24, w24                  // seq
    ldr     w25, [x22, #8]
    rev     w25, w25                  // ack
    ldrb    w26, [x22, #13]           // flags
    ldrb    w0, [x22, #12]
    lsr     w0, w0, #4
    lsl     w0, w0, #2                // hdr len
    cmp     w0, #20
    b.lt    in_ret
    cmp     w0, w23
    b.gt    in_ret
    str     w0, [sp, #72]             // hdr len
    add     x0, x22, #14
    bl      net_load_be16
    adrp    x1, tcp_peer_win
    add     x1, x1, :lo12:tcp_peer_win
    str     w0, [x1]                  // janela do par
    // RST: fecha com erro
    tst     w26, #TCP_F_RST
    b.eq    in_no_rst
    adrp    x0, tcp_err
    add     x0, x0, :lo12:tcp_err
    mov     w1, #2
    str     w1, [x0]
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    str     wzr, [x0]
    b       in_ret
in_no_rst:
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_SYN_SENT
    b.ne    in_estab
    // esperar SYN+ACK com ack == ISS+1
    mov     w1, #(TCP_F_SYN | TCP_F_ACK)
    and     w2, w26, w1
    cmp     w2, w1
    b.ne    in_ret
    adrp    x0, tcp_iss
    add     x0, x0, :lo12:tcp_iss
    ldr     w0, [x0]
    add     w0, w0, #1
    cmp     w25, w0
    b.ne    in_ret
    add     w0, w24, #1
    adrp    x1, tcp_rcv_nxt
    add     x1, x1, :lo12:tcp_rcv_nxt
    str     w0, [x1]
    adrp    x1, tcp_snd_una
    add     x1, x1, :lo12:tcp_snd_una
    str     w25, [x1]
    adrp    x1, tcp_retries
    add     x1, x1, :lo12:tcp_retries
    str     wzr, [x1]
    adrp    x1, tcp_rto_ms
    add     x1, x1, :lo12:tcp_rto_ms
    mov     w0, #1000
    str     w0, [x1]
    adrp    x1, tcp_state
    add     x1, x1, :lo12:tcp_state
    mov     w0, #TCP_ESTAB
    str     w0, [x1]
    bl      tcp_send_ack
    bl      tcp_try_send
    b       in_ret
in_estab:
    // ACK cumulativo valido?
    tst     w26, #TCP_F_ACK
    b.eq    in_data
    adrp    x0, tcp_snd_una
    add     x0, x0, :lo12:tcp_snd_una
    ldr     w0, [x0]
    sub     w1, w25, w0               // avanco (com wrap)
    cmp     w1, #0
    b.le    in_data
    adrp    x0, tcp_snd_nxt
    add     x0, x0, :lo12:tcp_snd_nxt
    ldr     w2, [x0]
    sub     w2, w2, w25               // ack nao pode passar nxt
    cmp     w2, #0
    b.lt    in_data
    // avanco de dados: min(w1, tcp_tx_len)
    adrp    x0, tcp_tx_len
    add     x0, x0, :lo12:tcp_tx_len
    ldr     w3, [x0]
    cmp     w1, w3
    b.le    1f
    mov     w1, w3
1:  str     w1, [sp, #76]             // bytes confirmados
    adrp    x0, tcp_snd_una
    add     x0, x0, :lo12:tcp_snd_una
    str     w25, [x0]
    // FIN confirmado?
    adrp    x0, tcp_fin_sent
    add     x0, x0, :lo12:tcp_fin_sent
    ldr     w0, [x0]
    cbz     w0, 2f
    adrp    x0, tcp_snd_nxt
    add     x0, x0, :lo12:tcp_snd_nxt
    ldr     w0, [x0]
    cmp     w25, w0
    b.ne    2f
    adrp    x0, tcp_fin_acked
    add     x0, x0, :lo12:tcp_fin_acked
    mov     w1, #1
    str     w1, [x0]
2:  ldr     w1, [sp, #76]
    cbz     w1, in_ack_done
    // memmove do TX: descartar w1 bytes da frente
    adrp    x0, tcp_tx_len
    add     x0, x0, :lo12:tcp_tx_len
    ldr     w3, [x0]
    sub     w3, w3, w1
    str     w3, [x0]                  // novo tx_len
    adrp    x0, tcp_tx_sent
    add     x0, x0, :lo12:tcp_tx_sent
    ldr     w4, [x0]
    sub     w4, w4, w1
    cmp     w4, #0
    b.ge    3f
    mov     w4, #0
3:  str     w4, [x0]
    cbz     w3, in_ack_done
    adrp    x0, tcp_tx_buf
    add     x0, x0, :lo12:tcp_tx_buf
    add     x1, x0, w1, uxtw
    mov     w2, w3
    bl      net_memcpy                // sobreposto p/ a frente: ok
in_ack_done:
    adrp    x0, tcp_retries
    add     x0, x0, :lo12:tcp_retries
    str     wzr, [x0]
    adrp    x0, tcp_rto_ms
    add     x0, x0, :lo12:tcp_rto_ms
    mov     w1, #1000
    str     w1, [x0]
    bl      tcp_arm_rto
    // fecho completo? FIN nosso confirmado + FIN do par
    adrp    x0, tcp_fin_acked
    add     x0, x0, :lo12:tcp_fin_acked
    ldr     w0, [x0]
    cbz     w0, in_data
    adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof
    ldr     w0, [x0]
    cbz     w0, in_data
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    str     wzr, [x0]
    b       in_ret
in_data:
    ldr     w0, [sp, #72]             // hdr len
    sub     w1, w23, w0               // datalen
    str     w1, [sp, #76]
    cbz     w1, in_fin
    adrp    x0, tcp_rcv_nxt
    add     x0, x0, :lo12:tcp_rcv_nxt
    ldr     w2, [x0]
    sub     w3, w24, w2                // seq - esperado
    cbnz    w3, in_dup_ack            // duplicado/futuro: ACK ja
    // em sequencia: copiar o que couber no anel
    adrp    x0, tcp_rx_count
    add     x0, x0, :lo12:tcp_rx_count
    ldr     w3, [x0]
    mov     w4, #TCP_RX_SIZE
    sub     w4, w4, w3                // livre
    cmp     w1, w4
    b.le    1f
    mov     w1, w4                    // resto fica p/ retransmissao
1:  str     w1, [sp, #76]             // aceites
    cbz     w1, in_send_ack
    mov     w2, #0                    // i
    ldr     w3, [sp, #72]
    add     x5, x22, x3               // dados
2:  cmp     w2, w1
    b.ge    3f
    ldrb    w6, [x5, x2]
    adrp    x0, tcp_rx_head
    add     x0, x0, :lo12:tcp_rx_head
    ldr     w7, [x0]
    adrp    x3, tcp_rx_buf
    add     x3, x3, :lo12:tcp_rx_buf
    strb    w6, [x3, x7]
    add     w7, w7, #1
    and     w7, w7, #(TCP_RX_SIZE - 1)
    str     w7, [x0]
    add     w2, w2, #1
    b       2b
3:  adrp    x0, tcp_rx_count
    add     x0, x0, :lo12:tcp_rx_count
    ldr     w3, [x0]
    add     w3, w3, w1
    str     w3, [x0]
    adrp    x0, tcp_rcv_nxt
    add     x0, x0, :lo12:tcp_rcv_nxt
    ldr     w3, [x0]
    add     w3, w3, w1
    str     w3, [x0]
in_send_ack:
    bl      tcp_send_ack
    b       in_fin
in_dup_ack:
    bl      tcp_send_ack
in_fin:
    tst     w26, #TCP_F_FIN
    b.eq    in_try
    // FIN so conta na posicao esperada (seq+datalen aceites
    // tem de ser rcv_nxt; se dados foram cortados, o par
    // retransmite dados+FIN e tratamos depois)
    ldr     w0, [sp, #72]
    sub     w1, w23, w0               // datalen original
    add     w1, w24, w1               // seq do FIN
    adrp    x0, tcp_rcv_nxt
    add     x0, x0, :lo12:tcp_rcv_nxt
    ldr     w2, [x0]
    cmp     w1, w2
    b.ne    in_try
    add     w2, w2, #1
    str     w2, [x0]
    adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof
    mov     w1, #1
    str     w1, [x0]
    bl      tcp_send_ack
    adrp    x0, tcp_fin_acked
    add     x0, x0, :lo12:tcp_fin_acked
    ldr     w0, [x0]
    cbz     w0, in_try
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    str     wzr, [x0]
    b       in_ret
in_try:
    bl      tcp_try_send
in_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// ============================================================
// 1c. HORA PELA REDE (NTP/SNTP) — o Pi 3 NAO tem RTC
// ============================================================
// Comportamento exato:
// - Com rede: ao obter IP por DHCP (ntp_on_network_up) e
//   depois de 6 em 6 horas, acerta automaticamente, sem
//   bloquear a GUI/shell (maquina de estados em ntp_tick,
//   chamada de net_poll). Servidor: opcao 42 do DHCP se o
//   router a der; senao resolve pool.ntp.org por DNS
//   assincrono (reutiliza a maquinaria DNS sem bloquear;
//   durante essa resolucao curta, um net_resolve bloqueante
//   de outro sitio devolve "ocupado") e pergunta UDP/123.
// - Sem rede/sem resposta: mantem a data/hora guardada nas
//   preferencias (settings.cfg: ano/mes/dia/relogio_seg,
//   carregada no arranque) + tempo decorrido desde o
//   arranque. Nao finge RTC: o tempo desligado nao conta.
//   Tenta outra vez a cada 60 s enquanto houver IP.
// - O que fica guardado: apos cada acerto, cal_base_* e
//   clock_offset (as variaveis que Calendario/Relogio usam)
//   sao atualizados e settings_save grava settings.cfg, por
//   isso o proximo arranque sem rede parte da ultima hora
//   certa conhecida (+ uptime). Fuso: Europa/Lisboa com
//   horario de verao (ultimo domingo de marco/outubro,
//   01:00 UTC), calculado aqui; sem base de fusos geral.
// - wall_now_unix_ms() da o epoch UTC p/ uso futuro (TLS).
// RTC externo I2C (DS3231): nao implementado — sem hardware
// para provar, fica fora; a hora certa vem da rede.
// Provado em Unicorn com servidor NTP/DNS falsos
// (tools/test_ntp_tcp_multi.py). Nao testado em Pi real.
// ============================================================

.weak cal_base_year
.weak cal_base_month
.weak cal_base_day
.weak cal_view_year
.weak cal_view_month
.weak clock_offset
.weak settings_save

.equ NTP_STATE_IDLE, 0
.equ NTP_STATE_DNS,  1
.equ NTP_STATE_WAIT, 2

// ntp_on_network_up: chamado no ACK do DHCP.
ntp_on_network_up:
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, ntp_next_try_ms
    add     x0, x0, :lo12:ntp_next_try_ms
    str     xzr, [x0]               // tentar ja no proximo tick
1:  ret

// wall_now_unix_ms -> x0 = epoch ms UTC ou -1 se nao acertado
wall_now_unix_ms:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    ldr     w0, [x0]
    cbz     w0, 9f
    bl      net_now_ms
    adrp    x1, wall_uptime_sync_ms
    add     x1, x1, :lo12:wall_uptime_sync_ms
    ldr     x1, [x1]
    sub     x0, x0, x1
    adrp    x1, wall_epoch_ms_sync
    add     x1, x1, :lo12:wall_epoch_ms_sync
    ldr     x1, [x1]
    add     x0, x0, x1
    b       8f
9:  mov     x0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

// is_leap: w0=ano -> w0=1 se bissexto
ntp_is_leap:
    and     w1, w0, #3
    cbnz    w1, 9f
    mov     w1, #100
    udiv    w2, w0, w1
    msub    w2, w2, w1, w0
    cbnz    w2, 8f
    mov     w1, #400
    udiv    w2, w0, w1
    msub    w2, w2, w1, w0
    cbnz    w2, 9f
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// civil_from_days: x0=dias desde 1970-01-01 ->
// w0=ano w1=mes w2=dia (intervalo util 1970..2100)
civil_from_days:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                 // dias restantes
    mov     w20, #1970              // ano
1:  mov     w0, w20
    bl      ntp_is_leap
    add     w1, w0, #365
    cmp     x19, x1
    b.lt    2f
    sub     x19, x19, x1
    add     w20, w20, #1
    b       1b
2:  mov     w21, #1                 // mes
3:  adrp    x0, ntp_month_days
    add     x0, x0, :lo12:ntp_month_days
    ldrb    w1, [x0, x21]
    cmp     w21, #2
    b.ne    4f
    mov     w0, w20
    str     w1, [sp, #88]
    bl      ntp_is_leap
    ldr     w1, [sp, #88]
    add     w1, w1, w0
4:  cmp     x19, x1
    b.lt    5f
    sub     x19, x19, x1
    add     w21, w21, #1
    b       3b
5:  mov     w0, w20
    mov     w1, w21
    add     w2, w19, #1
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// days_from_civil: w0=ano w1=mes w2=dia -> x0=dias desde epoch
days_from_civil:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, #0                 // dias
    mov     w23, #1970
1:  cmp     w23, w19
    b.ge    2f
    mov     w0, w23
    bl      ntp_is_leap
    add     x22, x22, #365
    add     x22, x22, x0
    add     w23, w23, #1
    b       1b
2:  mov     w23, #1
3:  cmp     w23, w20
    b.ge    4f
    adrp    x0, ntp_month_days
    add     x0, x0, :lo12:ntp_month_days
    ldrb    w1, [x0, x23]
    cmp     w23, #2
    b.ne    31f
    mov     w0, w19
    str     w1, [sp, #88]
    bl      ntp_is_leap
    ldr     w1, [sp, #88]
    add     w1, w1, w0
31: add     x22, x22, x1
    add     w23, w23, #1
    b       3b
4:  add     x0, x22, x21
    sub     x0, x0, #1
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// lisbon_offset: x0=unix UTC -> x0=offset segundos (0 ou 3600)
// WEST (UTC+1) do ultimo domingo de marco 01:00 UTC ao ultimo
// domingo de outubro 01:00 UTC; senao WET (UTC+0).
lisbon_offset:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                 // unix
    movz    x1, #20864
    movk    x1, #1, lsl #16
    udiv    x0, x19, x1
    bl      civil_from_days         // w0=ano (UTC)
    mov     w20, w0
    // inicio: ultimo domingo de marco
    mov     w0, w20
    mov     w1, #3
    mov     w2, #31
    bl      days_from_civil         // dias de 31 marco
    mov     x21, x0
    add     x0, x0, #4              // dia0=quinta; 0=domingo
    mov     x1, #7
    udiv    x2, x0, x1
    msub    x2, x2, x1, x0          // weekday de 31 marco
    sub     x21, x21, x2            // ultimo domingo
    movz    x1, #20864
    movk    x1, #1, lsl #16
    mul     x21, x21, x1
    add     x21, x21, #3600         // 01:00 UTC
    cmp     x19, x21
    b.lt    9f
    // fim: ultimo domingo de outubro
    mov     w0, w20
    mov     w1, #10
    mov     w2, #31
    bl      days_from_civil
    mov     x21, x0
    add     x0, x0, #4
    mov     x1, #7
    udiv    x2, x0, x1
    msub    x2, x2, x1, x0
    sub     x21, x21, x2
    movz    x1, #20864
    movk    x1, #1, lsl #16
    mul     x21, x21, x1
    add     x21, x21, #3600
    cmp     x19, x21
    b.ge    9f
    mov     x0, #3600
    b       8f
9:  mov     x0, #0
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// wall_apply: escreve data/hora local nas variaveis que o
// Calendario/Relogio usam (cal_base_* + clock_offset), de
// forma que base+uptime = agora. Chamado no acerto e a cada
// 30 s (a data vira a meia-noite local, nao a do uptime).
wall_apply:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    bl      wall_now_unix_ms
    cmp     x0, #0
    b.lt    9f
    mov     x1, #1000
    udiv    x19, x0, x1            // unix UTC s
    mov     x0, x19
    bl      lisbon_offset
    add     x19, x19, x0            // unix local s
    movz    x1, #20864
    movk    x1, #1, lsl #16
    udiv    x20, x19, x1           // dias locais
    msub    x21, x20, x1, x19      // segundos do dia
    mov     x0, x20
    bl      civil_from_days         // w0=ano w1=mes w2=dia
    adrp    x3, wall_year
    add     x3, x3, :lo12:wall_year
    str     w0, [x3]
    adrp    x3, wall_month
    add     x3, x3, :lo12:wall_month
    str     w1, [x3]
    adrp    x3, wall_day
    add     x3, x3, :lo12:wall_day
    str     w2, [x3]
    mov     x1, #3600
    udiv    x22, x21, x1
    adrp    x1, wall_hour
    add     x1, x1, :lo12:wall_hour
    str     w22, [x1]
    mov     x1, #3600
    msub    x21, x22, x1, x21
    mov     x1, #60
    udiv    x22, x21, x1
    adrp    x1, wall_min
    add     x1, x1, :lo12:wall_min
    str     w22, [x1]
    mov     x1, #60
    msub    x21, x22, x1, x21
    adrp    x1, wall_sec
    add     x1, x1, :lo12:wall_sec
    str     w21, [x1]
    // uptime em segundos (net_now_ms/1000 aproxima uptime_seconds)
    bl      net_now_ms
    mov     x1, #1000
    udiv    x22, x0, x1            // uptime s
    // cal_base = data local - dias de uptime
    movz    x1, #20864
    movk    x1, #1, lsl #16
    udiv    x23, x22, x1
    sub     x0, x20, x23
    bl      civil_from_days         // w0=ano w1=mes w2=dia
    adrp    x3, cal_base_year
    add     x3, x3, :lo12:cal_base_year
    cbz     x3, 1f
    str     w0, [x3]
    adrp    x3, cal_base_month
    add     x3, x3, :lo12:cal_base_month
    str     w1, [x3]
    adrp    x3, cal_base_day
    add     x3, x3, :lo12:cal_base_day
    str     w2, [x3]
    adrp    x1, cal_view_year
    add     x1, x1, :lo12:cal_view_year
    cbz     x1, 1f
    adrp    x2, wall_year
    add     x2, x2, :lo12:wall_year
    ldr     w2, [x2]
    str     w2, [x1]
    adrp    x1, cal_view_month
    add     x1, x1, :lo12:cal_view_month
    adrp    x2, wall_month
    add     x2, x2, :lo12:wall_month
    ldr     w2, [x2]
    str     w2, [x1]
1:  // clock_offset = segundos do dia - uptime
    adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    mov     x1, #3600
    mul     x0, x0, x1
    adrp    x1, wall_min
    add     x1, x1, :lo12:wall_min
    ldr     w1, [x1]
    mov     x2, #60
    madd    x0, x1, x2, x0
    adrp    x1, wall_sec
    add     x1, x1, :lo12:wall_sec
    ldr     w1, [x1]
    add     x0, x0, x1
    sub     x0, x0, x22
    adrp    x1, clock_offset
    add     x1, x1, :lo12:clock_offset
    cbz     x1, 9f
    str     x0, [x1]
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ntp_print_pad2: w0=valor 0..99 com zero a esquerda
ntp_print_pad2:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    cmp     w19, #10
    b.ge    1f
    mov     w0, #'0'
    bl      putc
1:  mov     w0, w19
    bl      print_dec
    ldp     x19, x30, [sp], #16
    ret

ntp_print_datetime:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wall_day
    add     x0, x0, :lo12:wall_day
    ldr     w0, [x0]
    bl      ntp_print_pad2
    mov     w0, #'/'
    bl      putc
    adrp    x0, wall_month
    add     x0, x0, :lo12:wall_month
    ldr     w0, [x0]
    bl      ntp_print_pad2
    mov     w0, #'/'
    bl      putc
    adrp    x0, wall_year
    add     x0, x0, :lo12:wall_year
    ldr     w0, [x0]
    bl      print_dec
    mov     w0, #' '
    bl      putc
    adrp    x0, wall_hour
    add     x0, x0, :lo12:wall_hour
    ldr     w0, [x0]
    bl      ntp_print_pad2
    mov     w0, #':'
    bl      putc
    adrp    x0, wall_min
    add     x0, x0, :lo12:wall_min
    ldr     w0, [x0]
    bl      ntp_print_pad2
    mov     w0, #':'
    bl      putc
    adrp    x0, wall_sec
    add     x0, x0, :lo12:wall_sec
    ldr     w0, [x0]
    bl      ntp_print_pad2
    ldp     x19, x30, [sp], #16
    ret

// ntp_send_query: constroi e envia UDP/123 p/ ntp_server_ip
ntp_send_query:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x19, ntp_buf
    add     x19, x19, :lo12:ntp_buf
    mov     x0, x19
    mov     w1, #0
    mov     x2, #56
    bl      net_memset
    adrp    x0, ntp_local_port
    add     x0, x0, :lo12:ntp_local_port
    ldr     w1, [x0]
    mov     x0, x19
    bl      net_store_be16
    mov     w1, #123
    add     x0, x19, #2
    bl      net_store_be16
    mov     w1, #56
    add     x0, x19, #4
    bl      net_store_be16
    // NTP: LI=0 VN=4 Mode=3 (cliente), poll=6, precisao=-20
    mov     w0, #0x23
    strb    w0, [x19, #8]
    mov     w0, #6
    strb    w0, [x19, #10]
    mov     w0, #0xEC
    strb    w0, [x19, #11]
    // transmit timestamp (bytes 40..47 do NTP): valor unico
    // que o servidor copia para originate; verificamos o eco.
    mrs     x0, cntpct_el0
    adrp    x1, ntp_originate
    add     x1, x1, :lo12:ntp_originate
    str     x0, [x1]
    // gravar big-endian em ntp_buf+8+40
    mov     w1, #0
1:  cmp     w1, #8
    b.ge    2f
    mov     w2, #56
    sub     w2, w2, w1, lsl #3
    lsr     x3, x0, x2
    add     x4, x19, #48
    strb    w3, [x4, x1]
    add     w1, w1, #1
    b       1b
2:  // checksum UDP com pseudo-cabecalho (reutiliza dns_pseudo)
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    add     x0, x0, #4
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    strb    wzr, [x0, #8]
    mov     w1, #17
    strb    w1, [x0, #9]
    mov     w1, #56
    add     x0, x0, #10
    bl      net_store_be16
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    mov     w1, #12
    bl      net_csum16
    mov     w20, w0
    mov     x0, x19
    mov     w1, #56
    bl      net_csum16
    add     w0, w0, w20
    lsr     w1, w0, #16
    and     w0, w0, #0xFFFF
    add     w0, w0, w1
    lsr     w1, w0, #16
    add     w0, w0, w1
    and     w0, w0, #0xFFFF
    mvn     w0, w0
    and     w0, w0, #0xFFFF
    cbnz    w0, 3f
    mov     w0, #0xFFFF
3:  lsr     w1, w0, #8
    strb    w1, [x19, #6]
    strb    w0, [x19, #7]
    bl      net_now_ms
    adrp    x1, ntp_sent_ms
    add     x1, x1, :lo12:ntp_sent_ms
    str     x0, [x1]
    add     x0, x0, #2000
    adrp    x1, ntp_deadline_ms
    add     x1, x1, :lo12:ntp_deadline_ms
    str     x0, [x1]
    adrp    x0, ntp_server_ip
    add     x0, x0, :lo12:ntp_server_ip
    mov     w1, #17
    mov     x2, x19
    mov     w3, #56
    bl      net_send_ipv4           // 1=ARP pedido: timeout reenvia
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ntp_start_query: servidor ja em ntp_server_ip
ntp_start_query:
    stp     x19, x30, [sp, #-16]!
    // porta local efemera rotativa
    adrp    x0, ntp_port_ctr
    add     x0, x0, :lo12:ntp_port_ctr
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    and     w1, w1, #0x3FFF
    mov     w2, #40000
    add     w1, w1, w2
    adrp    x0, ntp_local_port
    add     x0, x0, :lo12:ntp_local_port
    str     w1, [x0]
    mov     w1, #NTP_STATE_WAIT
    adrp    x0, ntp_state
    add     x0, x0, :lo12:ntp_state
    str     w1, [x0]
    mov     w1, #1
    adrp    x0, ntp_pending
    add     x0, x0, :lo12:ntp_pending
    str     w1, [x0]
    adrp    x0, ntp_attempts
    add     x0, x0, :lo12:ntp_attempts
    str     wzr, [x0]
    bl      ntp_send_query
    ldp     x19, x30, [sp], #16
    ret

// ntp_start_resolve: DNS assincrono de pool.ntp.org.
// Devolve w0=0 a resolver, 1 servidor ja conhecido (query
// enviada), 2 DNS ocupado (tentar depois), 3 erro.
ntp_start_resolve:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    ldr     w0, [x0]
    cbnz    w0, 92f
    adrp    x0, str_ntp_pool
    add     x0, x0, :lo12:str_ntp_pool
    adrp    x1, dns_query_buf
    add     x1, x1, :lo12:dns_query_buf
    add     x1, x1, #20
    bl      dns_encode_name
    cbz     w0, 93f
    mov     w19, w0                 // qname len
    adrp    x0, dns_query_name
    add     x0, x0, :lo12:dns_query_name
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    bl      dns_cache_lookup
    cbz     w0, 1f
    bl      ntp_start_query         // cache: direto a query
    mov     w0, #1
    b       8f
1:  adrp    x0, net_dns
    add     x0, x0, :lo12:net_dns
    ldr     w0, [x0]
    cbnz    w0, 2f
    adrp    x0, net_dns2
    add     x0, x0, :lo12:net_dns2
    ldr     w0, [x0]
    cbnz    w0, 2f
    movz    w0, #2056
    movk    w0, #2056, lsl #16
2:  adrp    x1, dns_server_ip
    add     x1, x1, :lo12:dns_server_ip
    str     w0, [x1]
    adrp    x0, dns_id_ctr
    add     x0, x0, :lo12:dns_id_ctr
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w20, w1
    bl      net_now_ms
    mov     w1, #0x9E37
    mul     w1, w20, w1
    eor     w1, w1, w0
    and     w1, w1, #0xFFFF
    cbnz    w1, 3f
    mov     w1, #1
3:  adrp    x0, dns_id
    add     x0, x0, :lo12:dns_id
    str     w1, [x0]
    bl      net_now_ms
    lsr     x0, x0, #4
    mov     w1, #257
    mul     w1, w20, w1
    eor     x0, x0, x1
    and     w0, w0, #0x3FFF
    add     w0, w0, #49152
    adrp    x1, dns_local_port
    add     x1, x1, :lo12:dns_local_port
    str     w0, [x1]
    adrp    x0, dns_done_code
    add     x0, x0, :lo12:dns_done_code
    str     wzr, [x0]
    adrp    x0, dns_rcode
    add     x0, x0, :lo12:dns_rcode
    str     wzr, [x0]
    mov     w1, #1
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    str     w1, [x0]
    mov     w0, w19
    bl      dns_build_query
    adrp    x1, ntp_dns_udp_len
    add     x1, x1, :lo12:ntp_dns_udp_len
    str     w0, [x1]
    mov     w1, #NTP_STATE_DNS
    adrp    x0, ntp_state
    add     x0, x0, :lo12:ntp_state
    str     w1, [x0]
    adrp    x0, ntp_attempts
    add     x0, x0, :lo12:ntp_attempts
    str     wzr, [x0]
    bl      ntp_dns_send
    mov     w0, #0
    b       8f
92: mov     w0, #2
    b       8f
93: mov     w0, #3
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

ntp_dns_send:
    stp     x19, x30, [sp, #-16]!
    bl      net_now_ms
    add     x0, x0, #2000
    adrp    x1, ntp_deadline_ms
    add     x1, x1, :lo12:ntp_deadline_ms
    str     x0, [x1]
    adrp    x0, dns_server_ip
    add     x0, x0, :lo12:dns_server_ip
    mov     w1, #17
    adrp    x2, dns_query_buf
    add     x2, x2, :lo12:dns_query_buf
    adrp    x3, ntp_dns_udp_len
    add     x3, x3, :lo12:ntp_dns_udp_len
    ldr     w3, [x3]
    bl      net_send_ipv4
    ldp     x19, x30, [sp], #16
    ret

// ntp_fail: w0=codigo erro; agenda nova tentativa automatica
ntp_fail:
    stp     x19, x30, [sp, #-16]!
    adrp    x1, ntp_last_error
    add     x1, x1, :lo12:ntp_last_error
    str     w0, [x1]
    adrp    x0, ntp_state
    add     x0, x0, :lo12:ntp_state
    str     wzr, [x0]
    adrp    x0, ntp_pending
    add     x0, x0, :lo12:ntp_pending
    str     wzr, [x0]
    bl      net_now_ms
    movz    x17, #60000
    add     x0, x0, x17          // tentar outra vez em 60 s
    adrp    x1, ntp_next_try_ms
    add     x1, x1, :lo12:ntp_next_try_ms
    str     x0, [x1]
    ldp     x19, x30, [sp], #16
    ret

// ntp_input: x0=frame w1=IHL w2=IP total (dispatch UDP)
ntp_input:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    // origem tem de ser o servidor e porta 123
    add     x0, x19, #26
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, 9f
    add     x22, x19, #14
    add     x22, x22, x20           // UDP
    mov     x0, x22
    bl      net_load_be16
    cmp     w0, #123
    b.ne    9f
    add     x0, x22, #4
    bl      net_load_be16           // comprimento UDP
    cmp     w0, #56
    b.lt    9f
    sub     w1, w21, w20
    cmp     w0, w1
    b.gt    9f
    add     x22, x22, #8            // NTP
    ldrb    w0, [x22]
    and     w1, w0, #7              // modo: 4 servidor, 5 broadcast
    cmp     w1, #4
    b.eq    1f
    cmp     w1, #5
    b.ne    9f
1:  lsr     w1, w0, #6              // LI: 3 = nao sincronizado
    cmp     w1, #3
    b.eq    9f
    ldrb    w0, [x22, #1]           // stratum 1..15
    cbz     w0, 9f
    cmp     w0, #15
    b.gt    9f
    // originate (bytes 24..31) tem de ecoar o nosso transmit
    add     x0, x22, #24
    mov     w1, #0
    mov     x23, #0
31: cmp     w1, #8
    b.ge    32f
    ldrb    w2, [x0, x1]
    lsl     x23, x23, #8
    orr     x23, x23, x2
    add     w1, w1, #1
    b       31b
32: adrp    x0, ntp_originate
    add     x0, x0, :lo12:ntp_originate
    ldr     x0, [x0]
    cmp     x23, x0
    b.ne    9f                      // nao e resposta a nossa query
    // transmit timestamp do servidor: segundos BE em +40
    add     x0, x22, #40
    mov     w1, #0
    mov     x23, #0
4:  cmp     w1, #4
    b.ge    5f
    ldrb    w2, [x0, x1]
    lsl     x23, x23, #8
    orr     x23, x23, x2
    add     w1, w1, #1
    b       4b
5:  cbz     x23, 9f
    // fracao -> ms (aprox: fracao * 1000 / 2^32)
    add     x0, x22, #44
    mov     w1, #0
    mov     x2, #0
6:  cmp     w1, #4
    b.ge    7f
    ldrb    w3, [x0, x1]
    lsl     x2, x2, #8
    orr     x2, x2, x3
    add     w1, w1, #1
    b       6b
7:  mov     x3, #1000
    mul     x2, x2, x3
    lsr     x2, x2, #32             // ms da fracao
    str     x2, [sp, #88]
    // era NTP: segundos < 2^31 sao era 1 (depois de 2036)
    movz    x0, #0
    movk    x0, #32768, lsl #16
    cmp     x23, x0
    b.ge    71f
    movz    x0, #0
    movk    x0, #1, lsl #32
    add     x23, x23, x0
71: movz    x0, #32384         // 1900 -> 1970
    movk    x0, #33706, lsl #16
    sub     x23, x23, x0            // unix segundos
    movz    x0, #57600         // 2020-01-01: sanidade
    movk    x0, #24075, lsl #16
    cmp     x23, x0
    b.lt    9f
    movz    x0, #22272         // 2100-01-01
    movk    x0, #62598, lsl #16
    cmp     x23, x0
    b.gt    9f
    // epoch ms + metade do RTT
    mov     x0, #1000
    mul     x23, x23, x0
    ldr     x2, [sp, #88]
    add     x23, x23, x2
    bl      net_now_ms
    mov     x20, x0                 // agora (uptime ms)
    adrp    x1, ntp_sent_ms
    add     x1, x1, :lo12:ntp_sent_ms
    ldr     x1, [x1]
    sub     x1, x0, x1
    lsr     x1, x1, #1
    add     x23, x23, x1
    adrp    x0, wall_epoch_ms_sync
    add     x0, x0, :lo12:wall_epoch_ms_sync
    str     x23, [x0]
    adrp    x0, wall_uptime_sync_ms
    add     x0, x0, :lo12:wall_uptime_sync_ms
    str     x20, [x0]
    mov     w1, #1
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    str     w1, [x0]
    adrp    x0, ntp_state
    add     x0, x0, :lo12:ntp_state
    str     wzr, [x0]
    adrp    x0, ntp_pending
    add     x0, x0, :lo12:ntp_pending
    str     wzr, [x0]
    adrp    x0, ntp_last_error
    add     x0, x0, :lo12:ntp_last_error
    str     wzr, [x0]
    adrp    x0, ntp_sync_count
    add     x0, x0, :lo12:ntp_sync_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    adrp    x0, ntp_last_sync_ms
    add     x0, x0, :lo12:ntp_last_sync_ms
    str     x20, [x0]
    bl      wall_apply
    // guardar nas preferencias (proximo arranque sem rede
    // parte desta hora + uptime; nao ha RTC)
    adrp    x0, settings_save
    add     x0, x0, :lo12:settings_save
    cbz     x0, 8f
    blr     x0
8:  adrp    x0, msg_ntp_ok
    add     x0, x0, :lo12:msg_ntp_ok
    bl      print_string
    bl      ntp_print_datetime
    adrp    x0, msg_ntp_ok2
    add     x0, x0, :lo12:msg_ntp_ok2
    bl      print_string
    adrp    x0, ntp_server_ip
    add     x0, x0, :lo12:ntp_server_ip
    bl      net_print_ip
    mov     w0, #'\n'
    bl      putc
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ntp_tick: maquina de estados, chamada de net_poll.
ntp_tick:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    bl      net_now_ms
    mov     x19, x0                 // agora
    // reaplicar data/hora a cada 30 s apos acerto
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, wall_apply_next_ms
    add     x0, x0, :lo12:wall_apply_next_ms
    ldr     x1, [x0]
    cmp     x19, x1
    b.lt    1f
    movz    x17, #30000
    add     x1, x19, x17
    str     x1, [x0]
    bl      wall_apply
1:  adrp    x0, ntp_state
    add     x0, x0, :lo12:ntp_state
    ldr     w20, [x0]
    cmp     w20, #NTP_STATE_DNS
    b.eq    ntp_tick_dns
    cmp     w20, #NTP_STATE_WAIT
    b.eq    ntp_tick_wait
    // idle: arrancar se houver rede e for altura
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, 9f
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    ldr     w0, [x0]
    cbz     w0, 2f
    // ja acertado: reacertar de 6 em 6 horas
    adrp    x0, ntp_last_sync_ms
    add     x0, x0, :lo12:ntp_last_sync_ms
    ldr     x0, [x0]
    movz    x1, #38656
    movk    x1, #329, lsl #16
    add     x0, x0, x1
    cmp     x19, x0
    b.lt    9f
    b       3f
2:  adrp    x0, ntp_next_try_ms
    add     x0, x0, :lo12:ntp_next_try_ms
    ldr     x0, [x0]
    cmp     x19, x0
    b.lt    9f
3:  // servidor do DHCP ou pool.ntp.org
    adrp    x0, ntp_dhcp_server
    add     x0, x0, :lo12:ntp_dhcp_server
    ldr     w0, [x0]
    cbz     w0, 4f
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    str     w0, [x1]
    bl      ntp_start_query
    b       9f
4:  bl      ntp_start_resolve
    cmp     w0, #2
    b.ne    9f
    // DNS ocupado: tentar daqui a 5 s
    movz    x17, #5000
    add     x0, x19, x17
    adrp    x1, ntp_next_try_ms
    add     x1, x1, :lo12:ntp_next_try_ms
    str     x0, [x1]
    b       9f
ntp_tick_dns:
    adrp    x0, dns_done_code
    add     x0, x0, :lo12:dns_done_code
    ldr     w0, [x0]
    cbz     w0, 5f
    mov     w20, w0
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    str     wzr, [x0]
    cmp     w20, #1
    b.ne    6f
    adrp    x0, ntp_server_ip
    add     x0, x0, :lo12:ntp_server_ip
    adrp    x1, dns_result_ip
    add     x1, x1, :lo12:dns_result_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, dns_query_name
    add     x0, x0, :lo12:dns_query_name
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    adrp    x2, dns_result_ttl
    add     x2, x2, :lo12:dns_result_ttl
    ldr     w2, [x2]
    bl      dns_cache_store
    bl      ntp_start_query
    b       9f
6:  mov     w0, #4                  // DNS falhou
    bl      ntp_fail
    b       9f
5:  adrp    x0, ntp_deadline_ms
    add     x0, x0, :lo12:ntp_deadline_ms
    ldr     x0, [x0]
    cmp     x19, x0
    b.lt    9f
    adrp    x0, ntp_attempts
    add     x0, x0, :lo12:ntp_attempts
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    cmp     w1, #3
    b.ge    7f
    bl      ntp_dns_send
    b       9f
7:  adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    str     wzr, [x0]
    mov     w0, #3                  // DNS timeout
    bl      ntp_fail
    b       9f
ntp_tick_wait:
    adrp    x0, ntp_deadline_ms
    add     x0, x0, :lo12:ntp_deadline_ms
    ldr     x0, [x0]
    cmp     x19, x0
    b.lt    9f
    adrp    x0, ntp_attempts
    add     x0, x0, :lo12:ntp_attempts
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    cmp     w1, #3
    b.ge    8f
    bl      ntp_send_query
    b       9f
8:  mov     w0, #2                  // NTP timeout
    bl      ntp_fail
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// cmd_ntp: "ntp" ou "ntp <IP|nome>" na shell.
cmd_ntp:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, msg_ntp_nonet
    add     x0, x0, :lo12:msg_ntp_nonet
    bl      print_string
    b       9f
1:  // argumento opcional depois de "ntp "
    adrp    x19, line_buffer
    add     x19, x19, :lo12:line_buffer
    ldrb    w0, [x19, #3]
    cbz     w0, cmd_ntp_auto
    add     x19, x19, #4
    // IP literal?
    mov     x0, x19
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    bl      net_parse_ip
    cbz     x0, 2f
    ldrb    w0, [x0]
    cbz     w0, cmd_ntp_query
2:  mov     x0, x19
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    bl      net_resolve
    cbz     w0, cmd_ntp_query
    adrp    x0, msg_ntp_dnsfail
    add     x0, x0, :lo12:msg_ntp_dnsfail
    bl      print_string
    b       9f
cmd_ntp_auto:
    adrp    x0, ntp_dhcp_server
    add     x0, x0, :lo12:ntp_dhcp_server
    ldr     w0, [x0]
    cbz     w0, 3f
    adrp    x1, ntp_server_ip
    add     x1, x1, :lo12:ntp_server_ip
    str     w0, [x1]
    b       cmd_ntp_query
3:  // sem servidor do DHCP: forcar resolucao ja (tick trata)
    adrp    x0, ntp_next_try_ms
    add     x0, x0, :lo12:ntp_next_try_ms
    str     xzr, [x0]
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    str     wzr, [x0]               // forcar novo acerto
    b       cmd_ntp_wait
cmd_ntp_query:
    adrp    x0, ntp_synced
    add     x0, x0, :lo12:ntp_synced
    str     wzr, [x0]
    bl      ntp_start_query
cmd_ntp_wait:
    adrp    x0, msg_ntp_wait
    add     x0, x0, :lo12:msg_ntp_wait
    bl      print_string
    bl      net_now_ms
    movz    x17, #15000
    add     x20, x0, x17
    adrp    x0, ntp_sync_count
    add     x0, x0, :lo12:ntp_sync_count
    ldr     w21, [x0]
4:  bl      net_poll
    adrp    x0, ntp_sync_count
    add     x0, x0, :lo12:ntp_sync_count
    ldr     w0, [x0]
    cmp     w0, w21
    b.gt    9f                      // acertado (mensagem ja impressa)
    bl      uart_try_getc
    cmp     w0, #'q'
    b.eq    5f
    cmp     w0, #27
    b.eq    5f
    bl      net_now_ms
    cmp     x0, x20
    b.ge    6f
    mov     x0, #5
    bl      delay_ms
    b       4b
5:  adrp    x0, ntp_state
    add     x0, x0, :lo12:ntp_state
    ldr     w0, [x0]
    cmp     w0, #NTP_STATE_DNS
    b.ne    51f
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    str     wzr, [x0]
51: mov     w0, #6
    bl      ntp_fail
    adrp    x0, msg_ntp_cancel
    add     x0, x0, :lo12:msg_ntp_cancel
    bl      print_string
    b       9f
6:  adrp    x0, msg_ntp_timeout
    add     x0, x0, :lo12:msg_ntp_timeout
    bl      print_string
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

.section .rodata,"a",@progbits
str_ntp_pool:   .asciz "pool.ntp.org"
msg_ntp_ok:     .asciz "NTP: relogio acertado pela rede: "
msg_ntp_ok2:    .asciz " (servidor "
msg_ntp_nonet:  .asciz "NTP: sem rede/IP (corre 'net'). Sem RTC no Pi 3: mantem a data/hora guardada nas preferencias + tempo desde o arranque.\n"
msg_ntp_dnsfail:.asciz "NTP: nao consegui resolver o servidor.\n"
msg_ntp_wait:   .asciz "NTP: a perguntar a hora a rede (q cancela)...\n"
msg_ntp_cancel: .asciz "NTP: cancelado; mantem a hora anterior.\n"
msg_ntp_timeout:.asciz "NTP: sem resposta; mantem a hora anterior e tenta outra vez em 60 s.\n"
ntp_month_days: .byte 0,31,28,31,30,31,30,31,31,30,31,30,31
.section .bss,"aw",@nobits
.align 3
ntp_state:      .word 0
ntp_pending:    .word 0
ntp_synced:     .word 0
ntp_local_port: .word 0
ntp_port_ctr:   .word 0
ntp_attempts:   .word 0
ntp_last_error: .word 0
ntp_sync_count: .word 0
ntp_dns_udp_len:.word 0
wall_year:      .word 0
wall_month:     .word 0
wall_day:       .word 0
wall_hour:      .word 0
wall_min:       .word 0
wall_sec:       .word 0
ntp_deadline_ms:.quad 0
ntp_next_try_ms:.quad 0
ntp_sent_ms:    .quad 0
ntp_last_sync_ms:.quad 0
wall_apply_next_ms:.quad 0
wall_epoch_ms_sync:.quad 0
wall_uptime_sync_ms:.quad 0
ntp_originate:  .quad 0
ntp_server_ip:  .space 4
ntp_dhcp_server:.space 4
ntp_buf:        .space 64
.section .text,"ax",@progbits

// ============================================================
// 1d. TCP MULTI-LIGACAO + LISTEN/SERVIDOR (v0.8)
// ============================================================
// A ligacao legada de uma-so-vez (1b, usada por E-mail/
// Mensagens/.pia) fica intacta. Ao lado, ate 4 ligacoes
// simultaneas com handles 0..3, cliente e servidor:
//   tcp_listen(w0=porta) -> 0/-1; tcp_unlisten()
//   tcp_accept() -> handle ou -1 (ligacao ja aceite no SYN)
//   tcp_conn_connect(x0=ip,w1=porta) -> handle ou -1
//   tcp_conn_send(w0=h,x1=buf,w2=len) -> bytes aceites
//   tcp_conn_recv(w0=h,x1=buf,w2=max) -> bytes lidos
//   tcp_conn_close/abort/state/eof(w0=h)
//   tcp_echo_poll(): ecoa o que chegar nas ligacoes de
//     servidor aceites (base do comando `eco [porta]`).
// SYN para porta sem listen (e que nao e da ligacao legada)
// recebe RST, como manda o RFC. Buffers 1 KiB TX/RX por
// ligacao, retransmissao com backoff igual a legada, sem
// reassembly (fora de ordem descartado com ACK duplicado).
// Provado em Unicorn com pares forjados (2 clientes em
// simultaneo + servidor de eco). Nao testado em Pi real.
// ============================================================

.equ TCPM_MAX,      4
.equ TCPM_BUF,      1024
.equ TCPM_FREE,     0
.equ TCPM_SYN_SENT, 1
.equ TCPM_ESTAB,    2
.equ TCPM_FIN_WAIT, 3
.equ TCPM_SYN_RCVD, 4
// TCB (128 bytes): +0 estado +4 porta_local +8 porta_remota
// +12 ip_remoto +16 snd_una +20 snd_nxt +24 rcv_nxt +28 iss
// +32 janela_par +36 tx_len +40 tx_sent +44 rx_head
// +48 rx_tail +52 rx_count +56 eof +60 erro +64 fin_pending
// +68 fin_sent +72 fin_acked +76 tentativas +80 rto_ms
// +84 flags (1=por aceitar,2=servidor,4=aceite) +88 prazo_rto

// tcpm_tcb: w0=handle -> x0=ptr TCB ou 0
tcpm_tcb:
    cmp     w0, #TCPM_MAX
    b.ge    9f
    cmp     w0, #0
    b.lt    9f
    adrp    x1, tcpm_tcbs
    add     x1, x1, :lo12:tcpm_tcbs
    add     x0, x1, x0, lsl #7
    ret
9:  mov     x0, #0
    ret

// tcpm_csum: x0=ip_origem x1=segmento w2=len -> w0=soma
// dobrada com pseudo-cabecalho (origem -> net_ip, proto 6).
// Para verificar: resultado tem de ser 0xFFFF. Para gravar:
// checksum = ~resultado (com segmento a zero no campo).
tcpm_csum:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    mov     x1, x19
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    add     x0, x0, #4
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    strb    wzr, [x0, #8]
    mov     w1, #6
    strb    w1, [x0, #9]
    mov     w1, w21
    add     x0, x0, #10
    bl      net_store_be16
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    mov     w1, #12
    bl      net_csum16
    mov     w19, w0
    mov     x0, x20
    mov     w1, w21
    bl      net_csum16
    add     w0, w0, w19
    lsr     w1, w0, #16
    and     w0, w0, #0xFFFF
    add     w0, w0, w1
    lsr     w1, w0, #16
    add     w0, w0, w1
    and     w0, w0, #0xFFFF
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// tcpm_send_segment: w0=handle w1=flags x2=dados w3=len
// w4=seq. ACK = rcv_nxt, janela = livre no RX.
tcpm_send_segment:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0                 // handle
    mov     w20, w1                 // flags
    mov     x21, x2                 // dados
    mov     w22, w3                 // len
    str     w4, [sp, #88]           // seq
    bl      tcpm_tcb
    cbz     x0, 9f
    mov     x23, x0                 // TCB
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    mov     w1, #0
    mov     x2, #20
    bl      net_memset
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    ldr     w1, [x23, #4]
    bl      net_store_be16
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    add     x0, x0, #2
    ldr     w1, [x23, #8]
    bl      net_store_be16
    ldr     w0, [sp, #88]
    rev     w0, w0
    adrp    x1, tcpm_seg_buf
    add     x1, x1, :lo12:tcpm_seg_buf
    str     w0, [x1, #4]
    ldr     w0, [x23, #24]
    rev     w0, w0
    str     w0, [x1, #8]
    mov     w0, #0x50
    strb    w0, [x1, #12]
    strb    w20, [x1, #13]
    ldr     w0, [x23, #52]
    mov     w2, #TCPM_BUF
    sub     w1, w2, w0              // janela livre
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    add     x0, x0, #14
    bl      net_store_be16
    cbz     w22, 1f
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    add     x0, x0, #20
    mov     x1, x21
    mov     w2, w22
    bl      net_memcpy
1:  // checksum: pseudo net_ip -> ip_remoto. tcpm_csum faz
    // origem->net_ip; para enviar trocamos os papeis usando
    // um pseudo manual aqui.
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    add     x0, x0, #4
    add     x1, x23, #12
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    strb    wzr, [x0, #8]
    mov     w1, #6
    strb    w1, [x0, #9]
    add     w1, w22, #20
    add     x0, x0, #10
    bl      net_store_be16
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    mov     w1, #12
    bl      net_csum16
    str     w0, [sp, #92]
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    add     w1, w22, #20
    bl      net_csum16
    ldr     w1, [sp, #92]
    add     w0, w0, w1
    lsr     w1, w0, #16
    and     w0, w0, #0xFFFF
    add     w0, w0, w1
    lsr     w1, w0, #16
    add     w0, w0, w1
    and     w0, w0, #0xFFFF
    mvn     w0, w0
    and     w0, w0, #0xFFFF
    adrp    x1, tcpm_seg_buf
    add     x1, x1, :lo12:tcpm_seg_buf
    lsr     w2, w0, #8
    strb    w2, [x1, #16]
    strb    w0, [x1, #17]
    add     x0, x23, #12
    mov     w1, #6
    adrp    x2, tcpm_seg_buf
    add     x2, x2, :lo12:tcpm_seg_buf
    add     w3, w22, #20
    bl      net_send_ipv4
    b       8f
9:  mov     w0, #2
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

tcpm_arm_rto:                       // w0=handle
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    bl      net_now_ms
    mov     x20, x0
    mov     w0, w19
    bl      tcpm_tcb
    ldr     w1, [x0, #80]
    add     x20, x20, x1
    str     x20, [x0, #88]
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// tcpm_try_send: w0=handle; envia TX pendente + FIN
tcpm_try_send:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      tcpm_tcb
    cbz     x0, 9f
    mov     x20, x0
    ldr     w0, [x20, #0]
    cmp     w0, #TCPM_ESTAB
    b.eq    1f
    cmp     w0, #TCPM_FIN_WAIT
    b.ne    9f
1:  ldr     w21, [x20, #36]         // tx_len
    ldr     w22, [x20, #40]         // tx_sent
    cmp     w22, w21
    b.ge    5f
    ldr     w23, [x20, #32]         // janela do par
    sub     w1, w21, w22
    cmp     w1, w23
    b.le    2f
    mov     w1, w23
2:  cmp     w1, #TCPM_BUF
    b.le    3f
    mov     w1, #TCPM_BUF
3:  cbz     w1, 9f
    str     w1, [sp, #88]           // n a enviar
    mov     w0, w19
    mov     w1, #(TCP_F_ACK | TCP_F_PSH)
    adrp    x2, tcpm_tx_bufs
    add     x2, x2, :lo12:tcpm_tx_bufs
    add     x2, x2, x19, lsl #10
    add     x2, x2, x22
    ldr     w3, [sp, #88]
    ldr     w4, [x20, #16]
    add     w4, w4, w22             // seq = una+sent
    bl      tcpm_send_segment
    ldr     w1, [sp, #88]
    add     w22, w22, w1
    str     w22, [x20, #40]
    ldr     w0, [x20, #20]
    add     w0, w0, w1
    str     w0, [x20, #20]
    mov     w0, w19
    bl      tcpm_arm_rto
    b       9f
5:  ldr     w0, [x20, #64]          // fin_pending
    cbz     w0, 9f
    ldr     w0, [x20, #68]          // fin_sent
    cbnz    w0, 9f
    mov     w0, w19
    mov     w1, #(TCP_F_FIN | TCP_F_ACK)
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #20]
    bl      tcpm_send_segment
    mov     w0, #1
    str     w0, [x20, #68]
    ldr     w0, [x20, #20]
    add     w0, w0, #1
    str     w0, [x20, #20]
    mov     w0, #TCPM_FIN_WAIT
    str     w0, [x20, #0]
    mov     w0, w19
    bl      tcpm_arm_rto
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// tcpm_alloc: -> w0=handle livre ou -1; TCB a zero
tcpm_alloc:
    mov     w1, #0
1:  cmp     w1, #TCPM_MAX
    b.ge    9f
    adrp    x0, tcpm_tcbs
    add     x0, x0, :lo12:tcpm_tcbs
    add     x0, x0, x1, lsl #7
    ldr     w2, [x0, #0]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w2, #0
3:  cmp     w2, #128
    b.ge    4f
    str     xzr, [x0, x2]
    add     w2, w2, #8
    b       3b
4:  mov     w0, w1
    ret
9:  mov     w0, #-1
    ret

tcp_listen:                         // w0=porta -> 0/-1
    cbz     w0, 9f
    mov     w1, #65535
    cmp     w0, w1
    b.gt    9f
    adrp    x1, net_ready
    add     x1, x1, :lo12:net_ready
    ldr     w1, [x1]
    cbz     w1, 9f
    adrp    x1, tcpm_listen_active
    add     x1, x1, :lo12:tcpm_listen_active
    ldr     w1, [x1]
    cbnz    w1, 9f                  // ja ha listen
    // nao colidir com a ligacao legada ativa
    adrp    x1, tcp_state
    add     x1, x1, :lo12:tcp_state
    ldr     w1, [x1]
    cbz     w1, 1f
    adrp    x1, tcp_local_port
    add     x1, x1, :lo12:tcp_local_port
    ldr     w1, [x1]
    cmp     w1, w0
    b.eq    9f
1:  adrp    x1, tcpm_listen_port
    add     x1, x1, :lo12:tcpm_listen_port
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, tcpm_listen_active
    add     x1, x1, :lo12:tcpm_listen_active
    str     w0, [x1]
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

tcp_unlisten:
    adrp    x0, tcpm_listen_active
    add     x0, x0, :lo12:tcpm_listen_active
    str     wzr, [x0]
    ret

tcp_accept:                         // -> handle ou -1
    mov     w1, #0
1:  cmp     w1, #TCPM_MAX
    b.ge    9f
    adrp    x0, tcpm_tcbs
    add     x0, x0, :lo12:tcpm_tcbs
    add     x0, x0, x1, lsl #7
    ldr     w2, [x0, #84]
    tst     w2, #1                  // por aceitar?
    b.eq    2f
    bic     w2, w2, #1
    orr     w2, w2, #4              // aceite
    str     w2, [x0, #84]
    mov     w0, w1
    ret
2:  add     w1, w1, #1
    b       1b
9:  mov     w0, #-1
    ret

// tcp_conn_connect: x0=ip w1=porta -> handle ou -1
tcp_conn_connect:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    cbz     w20, 9f
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, 9f
    ldr     w0, [x19]
    cbz     w0, 9f
    bl      tcpm_alloc
    cmp     w0, #0
    b.lt    9f
    mov     w21, w0                 // handle
    bl      tcpm_tcb
    mov     x22, x0
    ldr     w0, [x19]
    str     w0, [x22, #12]
    str     w20, [x22, #8]
    adrp    x0, tcpm_next_port
    add     x0, x0, :lo12:tcpm_next_port
    ldr     w1, [x0]
    add     w2, w1, #1
    mov     w3, #49000
    cmp     w2, w3
    b.lt    1f
    mov     w2, #40000
1:  str     w2, [x0]
    str     w1, [x22, #4]
    bl      net_now_ms
    lsl     x0, x0, #4
    add     w0, w0, w21
    str     w0, [x22, #28]          // iss
    str     w0, [x22, #16]
    add     w0, w0, #1
    str     w0, [x22, #20]
    mov     w0, #TCPM_BUF
    str     w0, [x22, #32]
    mov     w0, #1000
    str     w0, [x22, #80]
    mov     w0, #TCPM_SYN_SENT
    str     w0, [x22, #0]
    mov     w0, w21
    mov     w1, #TCP_F_SYN
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x22, #28]
    bl      tcpm_send_segment
    mov     w0, w21
    bl      tcpm_arm_rto
    mov     w0, w21
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

tcp_conn_send:                      // w0=h x1=buf w2=len -> aceites
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    bl      tcpm_tcb
    cbz     x0, 9f
    mov     x22, x0
    ldr     w0, [x22, #0]
    cmp     w0, #TCPM_ESTAB
    b.ne    9f
    ldr     w0, [x22, #64]
    cbnz    w0, 9f
    ldr     w0, [x22, #36]
    mov     w1, #TCPM_BUF
    sub     w1, w1, w0
    cmp     w21, w1
    b.le    1f
    mov     w21, w1
1:  cbz     w21, 9f
    adrp    x0, tcpm_tx_bufs
    add     x0, x0, :lo12:tcpm_tx_bufs
    add     x0, x0, x19, lsl #10
    ldr     w1, [x22, #36]
    add     x0, x0, x1
    mov     x1, x20
    mov     w2, w21
    bl      net_memcpy
    ldr     w0, [x22, #36]
    add     w0, w0, w21
    str     w0, [x22, #36]
    mov     w0, w19
    bl      tcpm_try_send
    mov     w0, w21
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

tcp_conn_recv:                      // w0=h x1=buf w2=max -> lidos
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    bl      tcpm_tcb
    cbz     x0, 9f
    mov     x22, x0
    ldr     w0, [x22, #52]
    cmp     w21, w0
    b.le    1f
    mov     w21, w0
1:  cbz     w21, 9f
    mov     w2, #0
2:  cmp     w2, w21
    b.ge    3f
    ldr     w3, [x22, #48]
    adrp    x0, tcpm_rx_bufs
    add     x0, x0, :lo12:tcpm_rx_bufs
    add     x0, x0, x19, lsl #10
    ldrb    w4, [x0, x3]
    strb    w4, [x20, x2]
    add     w3, w3, #1
    and     w3, w3, #(TCPM_BUF - 1)
    str     w3, [x22, #48]
    add     w2, w2, #1
    b       2b
3:  ldr     w0, [x22, #52]
    sub     w0, w0, w21
    str     w0, [x22, #52]
    // anunciar janela reaberta
    ldr     w0, [x22, #0]
    cmp     w0, #TCPM_ESTAB
    b.ne    4f
    mov     w0, w19
    mov     w1, #TCP_F_ACK
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x22, #20]
    bl      tcpm_send_segment
4:  mov     w0, w21
    b       8f
9:  mov     w0, #0
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

tcp_conn_close:                     // w0=h
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      tcpm_tcb
    cbz     x0, 9f
    mov     x20, x0
    ldr     w0, [x20, #0]
    cbz     w0, 9f
    cmp     w0, #TCPM_SYN_SENT
    b.eq    1f
    cmp     w0, #TCPM_SYN_RCVD
    b.eq    1f
    mov     w0, #1
    str     w0, [x20, #64]
    mov     w0, w19
    bl      tcpm_try_send
    b       9f
1:  str     wzr, [x20, #0]
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

tcp_conn_abort:                     // w0=h
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      tcpm_tcb
    cbz     x0, 9f
    mov     x20, x0
    ldr     w0, [x20, #0]
    cbz     w0, 9f
    mov     w0, w19
    mov     w1, #TCP_F_RST
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #20]
    bl      tcpm_send_segment
    str     wzr, [x20, #0]
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

tcp_conn_state:                     // w0=h -> estado ou -1
    stp     x19, x30, [sp, #-16]!
    bl      tcpm_tcb
    cbz     x0, 9f
    ldr     w0, [x0, #0]
    b       8f
9:  mov     w0, #-1
8:  ldp     x19, x30, [sp], #16
    ret

tcp_conn_eof:                       // w0=h -> 1 se par fechou
    stp     x19, x30, [sp, #-16]!
    bl      tcpm_tcb
    cbz     x0, 9f
    ldr     w0, [x0, #56]
    b       8f
9:  mov     w0, #1
8:  ldp     x19, x30, [sp], #16
    ret

// tcp_echo_poll: ecoa dados das ligacoes de servidor aceites;
// fecha as que chegaram a EOF sem dados por ecoar.
tcp_echo_poll:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, #0
1:  cmp     w19, #TCPM_MAX
    b.ge    9f
    mov     w0, w19
    bl      tcpm_tcb
    mov     x20, x0
    ldr     w0, [x20, #84]
    and     w0, w0, #6              // servidor+aceite
    cmp     w0, #6
    b.ne    8f
    ldr     w0, [x20, #0]
    cmp     w0, #TCPM_ESTAB
    b.ne    8f
2:  mov     w0, w19
    adrp    x1, tcpm_echo_buf
    add     x1, x1, :lo12:tcpm_echo_buf
    mov     w2, #512
    bl      tcp_conn_recv
    cbz     w0, 3f
    mov     w21, w0
    mov     w0, w19
    adrp    x1, tcpm_echo_buf
    add     x1, x1, :lo12:tcpm_echo_buf
    mov     w2, w21
    bl      tcp_conn_send
    cmp     w0, w21
    b.lt    3f                      // TX cheio: resto fica p/ depois
    b       2b
3:  ldr     w0, [x20, #56]          // eof?
    cbz     w0, 8f
    ldr     w0, [x20, #52]
    cbnz    w0, 8f
    mov     w0, w19
    bl      tcp_conn_close
8:  add     w19, w19, #1
    b       1b
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// tcpm_send_rst: x0=ip_destino w1=porta_local w2=porta_remota
// w3=seq w4=ack w5=flags (RST solto p/ porta sem listen)
tcpm_send_rst:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    str     w3, [sp, #88]
    str     w4, [sp, #92]
    mov     w22, w5
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    mov     w1, #0
    mov     x2, #20
    bl      net_memset
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    mov     w1, w20
    bl      net_store_be16
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    add     x0, x0, #2
    mov     w1, w21
    bl      net_store_be16
    ldr     w0, [sp, #88]
    rev     w0, w0
    adrp    x1, tcpm_seg_buf
    add     x1, x1, :lo12:tcpm_seg_buf
    str     w0, [x1, #4]
    ldr     w0, [sp, #92]
    rev     w0, w0
    str     w0, [x1, #8]
    mov     w0, #0x50
    strb    w0, [x1, #12]
    strb    w22, [x1, #13]
    // checksum com pseudo net_ip -> destino
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    add     x0, x0, #4
    mov     x1, x19
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    strb    wzr, [x0, #8]
    mov     w1, #6
    strb    w1, [x0, #9]
    mov     w1, #20
    add     x0, x0, #10
    bl      net_store_be16
    adrp    x0, tcpm_pseudo
    add     x0, x0, :lo12:tcpm_pseudo
    mov     w1, #12
    bl      net_csum16
    mov     w23, w0
    adrp    x0, tcpm_seg_buf
    add     x0, x0, :lo12:tcpm_seg_buf
    mov     w1, #20
    bl      net_csum16
    add     w0, w0, w23
    lsr     w1, w0, #16
    and     w0, w0, #0xFFFF
    add     w0, w0, w1
    lsr     w1, w0, #16
    add     w0, w0, w1
    and     w0, w0, #0xFFFF
    mvn     w0, w0
    and     w0, w0, #0xFFFF
    adrp    x1, tcpm_seg_buf
    add     x1, x1, :lo12:tcpm_seg_buf
    lsr     w2, w0, #8
    strb    w2, [x1, #16]
    strb    w0, [x1, #17]
    mov     x0, x19
    mov     w1, #6
    adrp    x2, tcpm_seg_buf
    add     x2, x2, :lo12:tcpm_seg_buf
    mov     w3, #20
    bl      net_send_ipv4
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// tcpm_input: x0=frame w1=IHL w2=IP total -> w0=1 consumido
tcpm_input:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                 // frame
    mov     w20, w1                 // IHL
    mov     w21, w2                 // total
    add     x0, x19, #30
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, tcpm_in_no
    add     x22, x19, #14
    add     x22, x22, x20           // TCP
    sub     w23, w21, w20           // len segmento
    cmp     w23, #20
    b.lt    tcpm_in_no
    mov     x0, x22
    bl      net_load_be16
    mov     w24, w0                 // porta origem
    add     x0, x22, #2
    bl      net_load_be16
    mov     w25, w0                 // porta destino
    // procurar TCB pelo tuplo
    mov     w26, #0
1:  cmp     w26, #TCPM_MAX
    b.ge    2f
    mov     w0, w26
    bl      tcpm_tcb
    ldr     w1, [x0, #0]
    cbz     w1, 11f
    ldr     w1, [x0, #4]
    cmp     w1, w25
    b.ne    11f
    ldr     w1, [x0, #8]
    cmp     w1, w24
    b.ne    11f
    add     x1, x0, #12
    add     x0, x19, #26
    mov     x2, #4
    str     x1, [sp, #88]
    bl      net_mem_eq
    cbnz    w0, tcpm_in_found
11: add     w26, w26, #1
    b       1b
2:  // sem TCB: e SYN para a porta de listen?
    ldrb    w0, [x22, #13]
    tst     w0, #TCP_F_SYN
    b.eq    tcpm_in_rst_check
    tst     w0, #TCP_F_ACK
    b.ne    tcpm_in_rst_check
    adrp    x0, tcpm_listen_active
    add     x0, x0, :lo12:tcpm_listen_active
    ldr     w0, [x0]
    cbz     w0, tcpm_in_rst_check
    adrp    x0, tcpm_listen_port
    add     x0, x0, :lo12:tcpm_listen_port
    ldr     w0, [x0]
    cmp     w0, w25
    b.ne    tcpm_in_rst_check
    // verificar checksum antes de aceitar
    add     x0, x19, #26
    mov     x1, x22
    mov     w2, w23
    bl      tcpm_csum
    mov     w1, #0xFFFF
    cmp     w0, w1
    b.ne    tcpm_in_yes             // checksum mau: descartar
    bl      tcpm_alloc
    cmp     w0, #0
    b.lt    tcpm_in_yes             // sem slots: ignorar (retry)
    mov     w26, w0
    bl      tcpm_tcb
    mov     x20, x0                 // TCB (x20 livre: IHL ja usado)
    str     w25, [x20, #4]
    str     w24, [x20, #8]
    ldr     w0, [x19, #26]
    str     w0, [x20, #12]
    ldr     w0, [x22, #4]
    rev     w0, w0                  // seq do cliente
    add     w0, w0, #1
    str     w0, [x20, #24]          // rcv_nxt
    bl      net_now_ms
    lsl     x0, x0, #4
    add     w0, w0, w26
    str     w0, [x20, #28]
    str     w0, [x20, #16]
    add     w0, w0, #1
    str     w0, [x20, #20]
    mov     w0, #TCPM_BUF
    str     w0, [x20, #32]
    mov     w0, #1000
    str     w0, [x20, #80]
    mov     w0, #3                  // por aceitar + servidor
    str     w0, [x20, #84]
    mov     w0, #TCPM_SYN_RCVD
    str     w0, [x20, #0]
    mov     w0, w26
    mov     w1, #(TCP_F_SYN | TCP_F_ACK)
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #28]
    bl      tcpm_send_segment
    mov     w0, w26
    bl      tcpm_arm_rto
    b       tcpm_in_yes
tcpm_in_rst_check:
    // Nao e nosso: se e da ligacao legada, deixar para ela.
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, 3f
    adrp    x0, tcp_local_port
    add     x0, x0, :lo12:tcp_local_port
    ldr     w0, [x0]
    cmp     w0, w25
    b.eq    tcpm_in_no
3:  ldrb    w0, [x22, #13]
    tst     w0, #TCP_F_RST
    b.ne    tcpm_in_yes             // RST solto: ignorar
    // RST+ACK para porta fechada (RFC 793)
    ldr     w0, [x22, #4]
    rev     w0, w0                  // seq recebido
    ldrb    w1, [x22, #12]
    lsr     w1, w1, #4
    lsl     w1, w1, #2
    sub     w2, w23, w1             // dados
    add     w2, w2, w0
    ldrb    w1, [x22, #13]
    tst     w1, #TCP_F_SYN
    b.eq    4f
    add     w2, w2, #1
4:  tst     w1, #TCP_F_FIN
    b.eq    5f
    add     w2, w2, #1
5:  add     x0, x19, #26
    mov     w1, w25
    mov     w3, #0                  // seq do RST
    mov     w4, w2                  // ack = seq+len
    mov     w2, w24
    mov     w5, #(TCP_F_RST | TCP_F_ACK)
    bl      tcpm_send_rst
    b       tcpm_in_yes
tcpm_in_found:
    mov     w0, w26
    bl      tcpm_tcb
    mov     x20, x0                 // TCB
    // checksum
    add     x0, x19, #26
    mov     x1, x22
    mov     w2, w23
    bl      tcpm_csum
    mov     w1, #0xFFFF
    cmp     w0, w1
    b.ne    tcpm_in_yes
    ldr     w24, [x22, #4]
    rev     w24, w24                // seq
    ldr     w25, [x22, #8]
    rev     w25, w25                // ack
    ldrb    w0, [x22, #13]
    str     w0, [sp, #88]           // flags
    ldrb    w0, [x22, #12]
    lsr     w0, w0, #4
    lsl     w0, w0, #2
    cmp     w0, #20
    b.lt    tcpm_in_yes
    cmp     w0, w23
    b.gt    tcpm_in_yes
    str     w0, [sp, #92]           // hdr len
    add     x0, x22, #14
    bl      net_load_be16
    str     w0, [x20, #32]          // janela do par
    ldr     w0, [sp, #88]
    tst     w0, #TCP_F_RST
    b.eq    1f
    mov     w0, #2
    str     w0, [x20, #60]
    str     wzr, [x20, #0]
    b       tcpm_in_yes
1:  ldr     w0, [x20, #0]
    cmp     w0, #TCPM_SYN_SENT
    b.eq    tcpm_in_synack
    cmp     w0, #TCPM_SYN_RCVD
    b.eq    tcpm_in_synrcvd
    b       tcpm_in_estab
tcpm_in_synack:
    ldr     w0, [sp, #88]
    mov     w1, #(TCP_F_SYN | TCP_F_ACK)
    and     w2, w0, w1
    cmp     w2, w1
    b.ne    tcpm_in_yes
    ldr     w0, [x20, #28]
    add     w0, w0, #1
    cmp     w25, w0
    b.ne    tcpm_in_yes
    add     w0, w24, #1
    str     w0, [x20, #24]
    str     w25, [x20, #16]
    str     wzr, [x20, #76]
    mov     w0, #1000
    str     w0, [x20, #80]
    mov     w0, #TCPM_ESTAB
    str     w0, [x20, #0]
    mov     w0, w26
    mov     w1, #TCP_F_ACK
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #20]
    bl      tcpm_send_segment
    mov     w0, w26
    bl      tcpm_try_send
    b       tcpm_in_yes
tcpm_in_synrcvd:
    ldr     w0, [sp, #88]
    tst     w0, #TCP_F_ACK
    b.eq    tcpm_in_yes
    ldr     w0, [x20, #28]
    add     w0, w0, #1
    cmp     w25, w0
    b.ne    tcpm_in_yes
    str     w25, [x20, #16]
    str     wzr, [x20, #76]
    mov     w0, #1000
    str     w0, [x20, #80]
    mov     w0, #TCPM_ESTAB
    str     w0, [x20, #0]
    b       tcpm_in_estab           // pode trazer dados/FIN ja
tcpm_in_estab:
    ldr     w0, [sp, #88]
    tst     w0, #TCP_F_ACK
    b.eq    tcpm_in_data
    ldr     w0, [x20, #16]
    sub     w1, w25, w0             // avanco
    cmp     w1, #0
    b.le    tcpm_in_data
    ldr     w0, [x20, #20]
    sub     w2, w0, w25
    cmp     w2, #0
    b.lt    tcpm_in_data
    ldr     w3, [x20, #36]
    cmp     w1, w3
    b.le    1f
    mov     w1, w3
1:  str     w1, [sp, #88]           // confirmados (flags ja lidas)
    str     w25, [x20, #16]
    ldr     w0, [x20, #68]
    cbz     w0, 2f
    ldr     w0, [x20, #20]
    cmp     w25, w0
    b.ne    2f
    mov     w0, #1
    str     w0, [x20, #72]
2:  ldr     w1, [sp, #88]
    cbz     w1, 3f
    ldr     w3, [x20, #36]
    sub     w3, w3, w1
    str     w3, [x20, #36]
    ldr     w4, [x20, #40]
    sub     w4, w4, w1
    cmp     w4, #0
    b.ge    21f
    mov     w4, #0
21: str     w4, [x20, #40]
    cbz     w3, 3f
    adrp    x0, tcpm_tx_bufs
    add     x0, x0, :lo12:tcpm_tx_bufs
    add     x0, x0, x26, lsl #10
    add     x1, x0, x1
    mov     w2, w3
    bl      net_memcpy
3:  str     wzr, [x20, #76]
    mov     w0, #1000
    str     w0, [x20, #80]
    mov     w0, w26
    bl      tcpm_arm_rto
    ldr     w0, [x20, #72]
    cbz     w0, tcpm_in_data
    ldr     w0, [x20, #56]
    cbz     w0, tcpm_in_data
    str     wzr, [x20, #0]          // fecho completo
    b       tcpm_in_yes
tcpm_in_data:
    // flags outra vez (sp72 foi reutilizado no ACK)
    ldrb    w0, [x22, #13]
    str     w0, [sp, #88]
    ldr     w0, [sp, #92]
    sub     w1, w23, w0             // datalen
    cbz     w1, tcpm_in_fin
    ldr     w2, [x20, #24]
    sub     w3, w24, w2
    cbnz    w3, tcpm_in_dupack
    ldr     w3, [x20, #52]
    mov     w4, #TCPM_BUF
    sub     w4, w4, w3
    cmp     w1, w4
    b.le    1f
    mov     w1, w4
1:  cbz     w1, tcpm_in_acknow
    str     w1, [sp, #88]
    mov     w2, #0
    ldr     w3, [sp, #92]
    add     x5, x22, x3
2:  cmp     w2, w1
    b.ge    3f
    ldrb    w6, [x5, x2]
    ldr     w7, [x20, #44]
    adrp    x0, tcpm_rx_bufs
    add     x0, x0, :lo12:tcpm_rx_bufs
    add     x0, x0, x26, lsl #10
    strb    w6, [x0, x7]
    add     w7, w7, #1
    and     w7, w7, #(TCPM_BUF - 1)
    str     w7, [x20, #44]
    add     w2, w2, #1
    b       2b
3:  ldr     w1, [sp, #88]
    ldr     w3, [x20, #52]
    add     w3, w3, w1
    str     w3, [x20, #52]
    ldr     w3, [x20, #24]
    add     w3, w3, w1
    str     w3, [x20, #24]
tcpm_in_acknow:
    mov     w0, w26
    mov     w1, #TCP_F_ACK
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #20]
    bl      tcpm_send_segment
    b       tcpm_in_fin
tcpm_in_dupack:
    mov     w0, w26
    mov     w1, #TCP_F_ACK
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #20]
    bl      tcpm_send_segment
tcpm_in_fin:
    ldrb    w0, [x22, #13]
    tst     w0, #TCP_F_FIN
    b.eq    tcpm_in_try
    ldr     w0, [sp, #92]
    sub     w1, w23, w0
    add     w1, w24, w1
    ldr     w2, [x20, #24]
    cmp     w1, w2
    b.ne    tcpm_in_try
    add     w2, w2, #1
    str     w2, [x20, #24]
    mov     w0, #1
    str     w0, [x20, #56]
    mov     w0, w26
    mov     w1, #TCP_F_ACK
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #20]
    bl      tcpm_send_segment
    ldr     w0, [x20, #72]
    cbz     w0, tcpm_in_try
    str     wzr, [x20, #0]
    b       tcpm_in_yes
tcpm_in_try:
    mov     w0, w26
    bl      tcpm_try_send
tcpm_in_yes:
    mov     w0, #1
    b       tcpm_in_ret
tcpm_in_no:
    mov     w0, #0
tcpm_in_ret:
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// tcpm_tick: retransmissoes de todas as ligacoes
tcpm_tick:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    bl      net_now_ms
    mov     x21, x0                 // agora
    mov     w19, #0
1:  cmp     w19, #TCPM_MAX
    b.ge    9f
    mov     w0, w19
    bl      tcpm_tcb
    mov     x20, x0
    ldr     w0, [x20, #0]
    cbz     w0, 8f
    ldr     x0, [x20, #88]
    cmp     x21, x0
    b.lt    7f
    // prazo: ha algo por confirmar?
    ldr     w0, [x20, #0]
    cmp     w0, #TCPM_SYN_SENT
    b.eq    2f
    cmp     w0, #TCPM_SYN_RCVD
    b.eq    2f
    ldr     w0, [x20, #40]
    cbnz    w0, 2f
    ldr     w0, [x20, #68]
    cbz     w0, 7f
    ldr     w0, [x20, #72]
    cbnz    w0, 7f
2:  ldr     w0, [x20, #76]
    add     w0, w0, #1
    str     w0, [x20, #76]
    cmp     w0, #8
    b.gt    6f
    ldr     w0, [x20, #0]
    cmp     w0, #TCPM_SYN_SENT
    b.ne    3f
    mov     w0, w19
    mov     w1, #TCP_F_SYN
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #28]
    bl      tcpm_send_segment
    b       5f
3:  cmp     w0, #TCPM_SYN_RCVD
    b.ne    4f
    mov     w0, w19
    mov     w1, #(TCP_F_SYN | TCP_F_ACK)
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #28]
    bl      tcpm_send_segment
    b       5f
4:  ldr     w2, [x20, #40]
    cbz     w2, 41f
    cmp     w2, #TCPM_BUF
    b.le    42f
    mov     w2, #TCPM_BUF
42: mov     w0, w19
    mov     w1, #(TCP_F_ACK | TCP_F_PSH)
    adrp    x2, tcpm_tx_bufs
    add     x2, x2, :lo12:tcpm_tx_bufs
    add     x2, x2, x19, lsl #10
    ldr     w3, [x20, #40]
    cmp     w3, #TCPM_BUF
    b.le    43f
    mov     w3, #TCPM_BUF
43: ldr     w4, [x20, #16]
    bl      tcpm_send_segment
    b       5f
41: mov     w0, w19
    mov     w1, #(TCP_F_FIN | TCP_F_ACK)
    mov     x2, #0
    mov     w3, #0
    ldr     w4, [x20, #20]
    sub     w4, w4, #1
    bl      tcpm_send_segment
5:  ldr     w0, [x20, #80]
    lsl     w0, w0, #1
    cmp     w0, #4096
    b.lt    51f
    mov     w0, #8000
51: str     w0, [x20, #80]
    mov     w0, w19
    bl      tcpm_arm_rto
    b       8f
6:  mov     w0, #1                  // timeout: libertar slot
    str     w0, [x20, #60]
    str     wzr, [x20, #0]
    b       8f
7:  mov     w0, w19
    bl      tcpm_try_send
8:  add     w19, w19, #1
    b       1b
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// cmd_eco: "eco" ou "eco <porta>" — servidor TCP de eco.
cmd_eco:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, msg_eco_nonet
    add     x0, x0, :lo12:msg_eco_nonet
    bl      print_string
    b       9f
1:  mov     w19, #7778
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    ldrb    w1, [x0, #3]
    cbz     w1, 2f
    add     x0, x0, #4
    bl      net_parse_dec
    cbz     w2, 2f
    cbz     w0, 2f
    mov     w1, #65535
    cmp     w0, w1
    b.gt    2f
    mov     w19, w0
2:  mov     w0, w19
    bl      tcp_listen
    cbnz    w0, 3f
    adrp    x0, msg_eco_listen
    add     x0, x0, :lo12:msg_eco_listen
    bl      print_string
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    bl      net_print_ip
    mov     w0, #':'
    bl      putc
    mov     w0, w19
    bl      print_dec
    adrp    x0, msg_eco_listen2
    add     x0, x0, :lo12:msg_eco_listen2
    bl      print_string
4:  bl      net_poll
    bl      tcp_accept
    cmp     w0, #0
    b.lt    5f
    mov     w20, w0
    adrp    x0, msg_eco_client
    add     x0, x0, :lo12:msg_eco_client
    bl      print_string
    mov     w0, w20
    bl      tcpm_tcb
    add     x0, x0, #12
    bl      net_print_ip
    mov     w0, #':'
    bl      putc
    mov     w0, w20
    bl      tcpm_tcb
    ldr     w0, [x0, #8]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
5:  bl      tcp_echo_poll
    bl      uart_try_getc
    cmp     w0, #'q'
    b.eq    6f
    cmp     w0, #27
    b.eq    6f
    mov     x0, #5
    bl      delay_ms
    b       4b
6:  bl      tcp_unlisten
    mov     w19, #0
7:  cmp     w19, #TCPM_MAX
    b.ge    8f
    mov     w0, w19
    bl      tcp_conn_abort
    add     w19, w19, #1
    b       7b
8:  adrp    x0, msg_eco_done
    add     x0, x0, :lo12:msg_eco_done
    bl      print_string
    b       9f
3:  adrp    x0, msg_eco_fail
    add     x0, x0, :lo12:msg_eco_fail
    bl      print_string
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

.section .rodata,"a",@progbits
msg_eco_nonet:  .asciz "ECO: sem rede/IP (corre 'net' primeiro).\n"
msg_eco_listen: .asciz "ECO: servidor TCP a escutar em "
msg_eco_listen2:.asciz " (ate 4 clientes; q sai)\n"
msg_eco_client: .asciz "ECO: cliente ligado de "
msg_eco_done:   .asciz "ECO: servidor parado.\n"
msg_eco_fail:   .asciz "ECO: nao consegui escutar (porta ocupada?).\n"
.section .data,"aw",@progbits
.align 3
tcpm_next_port: .word 40000
.section .bss,"aw",@nobits
.align 3
tcpm_listen_active: .word 0
tcpm_listen_port:   .word 0
tcpm_tcbs:      .space 128 * TCPM_MAX
tcpm_tx_bufs:   .space TCPM_BUF * TCPM_MAX
tcpm_rx_bufs:   .space TCPM_BUF * TCPM_MAX
tcpm_seg_buf:   .space 1100
tcpm_echo_buf:  .space 512
tcpm_pseudo:    .space 12
.section .text,"ax",@progbits

// ---------- parsing p/ shell e mail.cfg ----------
// net_parse_dec: x0=texto -> w0=valor x1=ptr apos w2=1 se houve digitos
net_parse_dec:
    mov     w5, #0                    // valor (x0 e o cursor!)
    mov     w2, #0
1:  ldrb    w3, [x0]
    cmp     w3, #'0'
    b.lt    2f
    cmp     w3, #'9'
    b.gt    2f
    mov     w2, #1
    movz    w4, #34464
    movk    w4, #1, lsl #16
    cmp     w5, w4
    b.ge    3f                       // saturar sem overflow
    sub     w3, w3, #'0'
    mov     w4, #10
    mul     w5, w5, w4
    add     w5, w5, w3
3:  add     x0, x0, #1
    b       1b
2:  mov     x1, x0
    mov     w0, w5
    ret

// net_parse_ip: x0=texto x1=saida(4B) -> x0=ptr apos ou 0
net_parse_ip:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    mov     w3, #0                    // octeto i (pilha)
    str     w3, [sp, #24]
1:  mov     x0, x19
    bl      net_parse_dec
    cbz     w2, parse_ip_fail
    cmp     w0, #255
    b.gt    parse_ip_fail
    ldr     w3, [sp, #24]
    strb    w0, [x20, x3]
    mov     x19, x1
    add     w3, w3, #1
    str     w3, [sp, #24]
    cmp     w3, #4
    b.ge    2f
    ldrb    w0, [x19]
    cmp     w0, #'.'
    b.ne    parse_ip_fail
    add     x19, x19, #1
    b       1b
2:  mov     x0, x19
    b       parse_ip_ret
parse_ip_fail:
    mov     x0, #0
parse_ip_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---------- DNS (v0.7): resolver nome -> IPv4 ----------
// net_resolve: x0=nome ASCII terminado em \0, x1=saida (4 bytes,
// ordem de rede) -> w0:
//   0 ok (IP gravado na saida; nome pode ser IP literal)
//   1 nome invalido   2 sem rede/IP (corre 'net' antes)
//   3 tempo esgotado sem resposta (3 tentativas x 2 s)
//   4 servidor respondeu erro (NXDOMAIN ou outro RCODE;
//     codigo em dns_rcode)
//   5 resposta invalida, truncada (TC) ou sem registo A
//   6 cancelado com q/Esc na consola serie
//   7 ja ha uma resolucao em curso (nao reentrante)
// Bloqueante: chama net_poll a espera da resposta (a GUI fica
// parada durante a resolucao; max ~6 s). Servidor: o DNS do
// DHCP (net_dns); se o DHCP nao deu DNS, 8.8.8.8 de reserva
// (precisa de gateway; sem gateway da tempo esgotado, nao
// finge sucesso). Cache de 4 nomes (<=63 carateres) com o TTL
// do registo A, teto 3600 s; limpa a cada DHCP ACK novo.
// So registo A/IPv4: sem AAAA/IPv6, sem dominios de pesquisa
// (nome de uma so etiqueta vai tal como esta), sem DNS sobre
// TCP (resposta TC = erro 5), sem DoH/DoT/DNSSEC. A resposta
// so e aceite se vier do servidor consultado, porta 53 -> a
// nossa porta efemera, ID igual e pergunta igual (nome/tipo/
// classe); o resto e ignorado e conta para o tempo esgotado.
// Segue cadeias CNAME (ate 8) dentro da mesma resposta,
// incluindo A na seccao adicional.

.equ DNS_TIMEOUT_MS, 2000
.equ DNS_ATTEMPTS, 3

// dns_strlen: x0=texto -> w0=comprimento (mexe x1,x2)
dns_strlen:
    mov     x2, #0
1:  ldrb    w1, [x0, x2]
    cbz     w1, 2f
    add     x2, x2, #1
    b       1b
2:  mov     w0, w2
    ret

// dns_strcpy: x0=dst x1=src (mexe x2,x3)
dns_strcpy:
    mov     x2, #0
1:  ldrb    w3, [x1, x2]
    strb    w3, [x0, x2]
    cbz     w3, 2f
    add     x2, x2, #1
    b       1b
2:  ret

// dns_name_eq_ci: x0=a x1=b -> w0=1 se iguais sem caixa
dns_name_eq_ci:
    mov     x2, #0
1:  ldrb    w3, [x0, x2]
    ldrb    w4, [x1, x2]
    cmp     w3, #'A'
    b.lt    2f
    cmp     w3, #'Z'
    b.gt    2f
    add     w3, w3, #32
2:  cmp     w4, #'A'
    b.lt    3f
    cmp     w4, #'Z'
    b.gt    3f
    add     w4, w4, #32
3:  cmp     w3, w4
    b.ne    9f
    cbz     w3, 8f
    add     x2, x2, #1
    b       1b
8:  mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// dns_encode_name: x0=nome x1=saida QNAME (255 bytes) ->
// w0=comprimento do QNAME ou 0 se invalido. Valida etiquetas
// (1-63, [A-Za-z0-9-], sem '-' nas pontas, total <=253, um
// ponto final opcional) e rejeita nomes so numericos que nao
// sejam IPv4 valido (ex.: 999.1.1.1). Deixa o nome sem ponto
// final em dns_query_name. Preserva x19-x28.
dns_encode_name:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // nome
    mov     x20, x1                 // saida
    mov     w21, #0                 // indice na origem
    mov     w22, #0                 // indice na saida
    mov     w25, #1                 // todas as etiquetas numericas?
dns_enc_label:
    mov     w23, #0                 // comprimento da etiqueta
    mov     w24, w21                // inicio da etiqueta
    mov     w26, #1                 // etiqueta so digitos?
dns_enc_scan:
    add     w0, w21, w23
    ldrb    w0, [x19, x0]
    cbz     w0, dns_enc_label_end
    cmp     w0, #'.'
    b.eq    dns_enc_label_end
    cmp     w0, #'0'
    b.lt    dns_enc_char
    cmp     w0, #'9'
    b.le    dns_enc_ok
dns_enc_char:
    mov     w26, #0                 // nao e so digitos
    cmp     w0, #'a'
    b.lt    1f
    cmp     w0, #'z'
    b.le    dns_enc_ok
1:  cmp     w0, #'A'
    b.lt    2f
    cmp     w0, #'Z'
    b.le    dns_enc_ok
2:  cmp     w0, #'-'
    b.ne    dns_enc_bad
dns_enc_ok:
    add     w23, w23, #1
    cmp     w23, #63
    b.gt    dns_enc_bad
    b       dns_enc_scan
dns_enc_label_end:
    cbz     w23, dns_enc_bad        // etiqueta vazia (.. ou inicial)
    ldrb    w0, [x19, x24]
    cmp     w0, #'-'
    b.eq    dns_enc_bad
    add     w0, w24, w23
    sub     w0, w0, #1
    ldrb    w0, [x19, x0]
    cmp     w0, #'-'
    b.eq    dns_enc_bad
    cbz     w26, 1f
    b       2f
1:  mov     w25, #0                 // ha etiqueta nao numerica
2:  // gravar etiqueta: comprimento + carateres
    add     w0, w22, w23
    add     w0, w0, #2              // +comprimento +raiz final
    cmp     w0, #255
    b.gt    dns_enc_bad
    strb    w23, [x20, x22]
    mov     w1, #0
3:  cmp     w1, w23
    b.ge    4f
    add     w0, w24, w1
    ldrb    w0, [x19, x0]
    add     w2, w22, w1
    add     w2, w2, #1
    strb    w0, [x20, x2]
    add     w1, w1, #1
    b       3b
4:  add     w22, w22, w23
    add     w22, w22, #1
    add     w21, w21, w23           // origem no '.' ou no \0
    ldrb    w0, [x19, x21]
    cbz     w0, dns_enc_done        // fim sem ponto final
    add     w21, w21, #1            // saltar '.'
    ldrb    w0, [x19, x21]
    cbz     w0, dns_enc_trailing    // ponto final unico: ok
    b       dns_enc_label
dns_enc_trailing:
    sub     w21, w21, #1            // comprimento sem o ponto
dns_enc_done:
    cbnz    w25, dns_enc_bad        // so numeros e nao e IPv4
    strb    wzr, [x20, x22]         // raiz
    add     w22, w22, #1
    // dns_query_name = nome[0..w21)
    adrp    x0, dns_query_name
    add     x0, x0, :lo12:dns_query_name
    mov     w1, #0
1:  cmp     w1, w21
    b.ge    2f
    ldrb    w2, [x19, x1]
    strb    w2, [x0, x1]
    add     w1, w1, #1
    b       1b
2:  strb    wzr, [x0, x21]
    mov     w0, w22
    b       dns_enc_ret
dns_enc_bad:
    mov     w0, #0
dns_enc_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// dns_decode_name: x0=mensagem w1=comprimento w2=offset
// x3=saida (256 bytes, nome com pontos, sem ponto final) ->
// w0=offset seguinte ao nome na mensagem (depois do ponteiro
// de compressao, se houve) ou -1 se invalido. Segue ponteiros
// com limite de saltos; valida limites e tamanho total.
dns_decode_name:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x25, [sp, #48]
    mov     x19, x0                 // mensagem
    mov     w20, w1                 // comprimento
    mov     w21, w2                 // posicao atual
    mov     x23, x3                 // saida
    mov     w22, #0                 // comprimento na saida
    mov     w24, #0                 // offset seguinte (0=por fixar)
    mov     w25, #0                 // saltos de ponteiro
    cmp     w21, w20
    b.ge    dns_dec_bad
dns_dec_loop:
    cmp     w21, w20
    b.ge    dns_dec_bad
    ldrb    w0, [x19, x21]
    cbz     w0, dns_dec_root
    and     w1, w0, #0xC0
    cmp     w1, #0xC0
    b.eq    dns_dec_ptr
    cbnz    w1, dns_dec_bad         // bits reservados 01/10
    // etiqueta de w0 bytes em w21+1
    add     w1, w21, #1
    add     w1, w1, w0
    cmp     w1, w20
    b.gt    dns_dec_bad
    cbz     w22, 1f
    add     w1, w22, #1             // ponto separador
    cmp     w1, #253
    b.gt    dns_dec_bad
    mov     w2, #'.'
    strb    w2, [x23, x22]
    mov     w22, w1
1:  add     w1, w22, w0
    cmp     w1, #253
    b.gt    dns_dec_bad
    mov     w2, #0
2:  cmp     w2, w0
    b.ge    3f
    add     w3, w21, w2
    add     w3, w3, #1
    ldrb    w3, [x19, x3]
    cbz     w3, dns_dec_bad
    cmp     w3, #'.'
    b.eq    dns_dec_bad
    add     w4, w22, w2
    strb    w3, [x23, x4]
    add     w2, w2, #1
    b       2b
3:  add     w22, w22, w0
    add     w21, w21, w0
    add     w21, w21, #1
    b       dns_dec_loop
dns_dec_ptr:
    add     w1, w21, #1
    cmp     w1, w20
    b.ge    dns_dec_bad
    and     w0, w0, #0x3F
    lsl     w0, w0, #8
    ldrb    w1, [x19, x1]
    orr     w0, w0, w1              // alvo do ponteiro
    cmp     w0, w20
    b.ge    dns_dec_bad
    cbnz    w24, 1f
    add     w24, w21, #2            // seguinte = depois do ponteiro
1:  add     w25, w25, #1
    cmp     w25, #16
    b.gt    dns_dec_bad             // ciclo de ponteiros
    mov     w21, w0
    b       dns_dec_loop
dns_dec_root:
    cbnz    w24, 1f
    add     w24, w21, #1
1:  strb    wzr, [x23, x22]
    mov     w0, w24
    b       dns_dec_ret
dns_dec_bad:
    mov     w0, #-1
dns_dec_ret:
    ldr     x25, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- cache DNS: 4 entradas de 80 bytes ----------
// +0 valido +4 IP +8 expira_ms (.quad) +16 nome[64]
dns_cache_clear:
    adrp    x0, dns_cache
    add     x0, x0, :lo12:dns_cache
    mov     w1, #0
1:  cmp     w1, #4
    b.ge    2f
    mov     w2, #80
    mul     w2, w1, w2
    str     wzr, [x0, x2]
    add     w1, w1, #1
    b       1b
2:  ret

// dns_cache_lookup: x0=nome x1=saida IP -> w0=1 se hit valido
dns_cache_lookup:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    bl      dns_strlen
    cmp     w0, #63
    b.gt    dns_cache_miss
    bl      net_now_ms
    mov     x21, x0                 // agora
    mov     w22, #0                 // i
1:  cmp     w22, #4
    b.ge    dns_cache_miss
    mov     w0, #80
    mul     w0, w22, w0
    adrp    x1, dns_cache
    add     x1, x1, :lo12:dns_cache
    add     x1, x1, x0              // entrada
    ldr     w0, [x1]
    cbz     w0, 2f
    ldr     x0, [x1, #8]
    cmp     x21, x0
    b.ge    2f                      // expirado
    str     x1, [sp, #40]
    mov     x0, x19
    add     x1, x1, #16
    bl      dns_name_eq_ci
    cbz     w0, 2f
    ldr     x1, [sp, #40]
    mov     x0, x20
    add     x1, x1, #4
    mov     x2, #4
    bl      net_memcpy
    mov     w0, #1
    b       dns_cache_ret
2:  add     w22, w22, #1
    b       1b
dns_cache_miss:
    mov     w0, #0
dns_cache_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// dns_cache_store: x0=nome x1=IP w2=TTL segundos
dns_cache_store:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    cbz     w21, dns_cache_store_ret // TTL 0: nao guardar
    cmp     w21, #3600
    b.le    1f
    mov     w21, #3600              // teto de 1 hora
1:  mov     x0, x19
    bl      dns_strlen
    cmp     w0, #63
    b.gt    dns_cache_store_ret
    // entrada rotativa
    adrp    x0, dns_cache_victim
    add     x0, x0, :lo12:dns_cache_victim
    ldr     w1, [x0]
    add     w2, w1, #1
    and     w2, w2, #3
    str     w2, [x0]
    mov     w0, #80
    mul     w0, w1, w0
    adrp    x22, dns_cache
    add     x22, x22, :lo12:dns_cache
    add     x22, x22, x0            // entrada
    add     x0, x22, #16
    mov     x1, x19
    bl      dns_strcpy
    add     x0, x22, #4
    mov     x1, x20
    mov     x2, #4
    bl      net_memcpy
    bl      net_now_ms
    mov     x1, #1000
    mul     x1, x21, x1
    add     x0, x0, x1
    str     x0, [x22, #8]
    mov     w0, #1
    str     w0, [x22]
dns_cache_store_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// dns_build_query: w0=comprimento do QNAME ja em
// dns_query_buf+20 -> w0=comprimento total UDP (cabecalho
// UDP+DNS+pergunta), checksum UDP calculado.
dns_build_query:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0                 // qname len
    adrp    x20, dns_query_buf
    add     x20, x20, :lo12:dns_query_buf
    // UDP: porta local -> 53, comprimento, checksum depois
    adrp    x0, dns_local_port
    add     x0, x0, :lo12:dns_local_port
    ldr     w1, [x0]
    mov     x0, x20
    bl      net_store_be16
    mov     w1, #53
    add     x0, x20, #2
    bl      net_store_be16
    add     w1, w19, #24            // UDP8+DNS12+qname+4
    add     x0, x20, #4             // comprimento UDP
    bl      net_store_be16
    strh    wzr, [x20, #6]          // checksum a zero p/ calcular
    // DNS: ID, RD, QDCOUNT=1, resto zero
    adrp    x0, dns_id
    add     x0, x0, :lo12:dns_id
    ldr     w1, [x0]
    add     x0, x20, #8
    bl      net_store_be16
    mov     w1, #0x0100             // RD
    add     x0, x20, #10
    bl      net_store_be16
    mov     w1, #1
    add     x0, x20, #12
    bl      net_store_be16
    strh    wzr, [x20, #14]
    strh    wzr, [x20, #16]
    strh    wzr, [x20, #18]
    // QTYPE=A QCLASS=IN depois do QNAME
    add     x0, x20, #20
    add     x0, x0, x19
    mov     w1, #1
    str     w0, [sp, #24]
    bl      net_store_be16
    ldr     x0, [sp, #24]
    add     x0, x0, #2
    mov     w1, #1
    bl      net_store_be16
    // checksum UDP com pseudo-cabecalho
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    adrp    x1, net_ip
    add     x1, x1, :lo12:net_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    add     x0, x0, #4
    adrp    x1, dns_server_ip
    add     x1, x1, :lo12:dns_server_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    strb    wzr, [x0, #8]
    mov     w1, #17
    strb    w1, [x0, #9]
    add     w1, w19, #24            // comprimento UDP total
    add     x0, x0, #10
    bl      net_store_be16
    adrp    x0, dns_pseudo
    add     x0, x0, :lo12:dns_pseudo
    mov     w1, #12
    bl      net_csum16
    str     w0, [sp, #24]
    mov     x0, x20
    add     w1, w19, #24            // total UDP: 8+12+qname+4
    bl      net_csum16
    ldr     w1, [sp, #24]
    add     w0, w0, w1
    lsr     w1, w0, #16
    and     w0, w0, #0xFFFF
    add     w0, w0, w1
    lsr     w1, w0, #16
    add     w0, w0, w1
    and     w0, w0, #0xFFFF
    mvn     w0, w0
    and     w0, w0, #0xFFFF
    cbnz    w0, 1f
    mov     w0, #0xFFFF             // zero calculado envia-se FFFF
1:  lsr     w1, w0, #8
    strb    w1, [x20, #6]
    strb    w0, [x20, #7]
    add     w0, w19, #24
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// dns_input: x0=frame w1=IHL w2=IP total length. Chamado do
// dispatch UDP quando a porta destino e a da consulta.
// Pacotes que nao casam (servidor/ID/pergunta) sao ignorados;
// resposta valida mas com erro/sem A fixa dns_done_code 4/5;
// sucesso fixa 1 + dns_result_ip/dns_result_ttl.
dns_input:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0                 // frame
    mov     w20, w1                 // IHL
    mov     w21, w2                 // IP total
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    ldr     w0, [x0]
    cbz     w0, dns_in_ret
    adrp    x0, dns_done_code
    add     x0, x0, :lo12:dns_done_code
    ldr     w0, [x0]
    cbnz    w0, dns_in_ret          // primeira resposta valida ganha
    cmp     w20, #20
    b.lt    dns_in_ret
    add     w0, w20, #20            // IHL+UDP8+DNS12
    cmp     w21, w0
    b.lt    dns_in_ret
    add     x22, x19, #14
    add     x22, x22, x20           // UDP
    mov     x0, x22
    bl      net_load_be16           // porta origem
    cmp     w0, #53
    b.ne    dns_in_ret
    add     x0, x22, #2
    bl      net_load_be16           // porta destino
    adrp    x1, dns_local_port
    add     x1, x1, :lo12:dns_local_port
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    dns_in_ret
    add     x0, x22, #4
    bl      net_load_be16           // comprimento UDP
    cmp     w0, #20
    b.lt    dns_in_ret
    sub     w23, w0, #8             // comprimento DNS
    sub     w1, w21, w20
    sub     w1, w1, #8              // disponivel no IP
    cmp     w23, w1
    b.gt    dns_in_ret              // truncado: ignorar
    add     x0, x19, #26            // IP origem
    adrp    x1, dns_server_ip
    add     x1, x1, :lo12:dns_server_ip
    mov     x2, #4
    bl      net_mem_eq
    cbz     w0, dns_in_ret
    add     x24, x22, #8            // mensagem DNS
    mov     x0, x24
    bl      net_load_be16           // ID
    adrp    x1, dns_id
    add     x1, x1, :lo12:dns_id
    ldr     w1, [x1]
    cmp     w0, w1
    b.ne    dns_in_ret
    add     x0, x24, #2
    bl      net_load_be16           // flags
    mov     w25, w0
    tst     w25, #0x8000            // QR = resposta?
    b.eq    dns_in_ret
    and     w0, w25, #0x7800        // opcode
    cbnz    w0, dns_in_ret
    and     w0, w25, #0xF           // RCODE
    cbz     w0, 1f
    adrp    x1, dns_rcode
    add     x1, x1, :lo12:dns_rcode
    str     w0, [x1]
    mov     w0, #4                  // NXDOMAIN ou outro erro
    b       dns_in_done
1:  tst     w25, #0x0200            // TC: truncada, sem fallback TCP
    b.eq    2f
    mov     w0, #5
    b       dns_in_done
2:  add     x0, x24, #4
    bl      net_load_be16           // QDCOUNT
    cmp     w0, #1
    b.ne    dns_in_ret
    // pergunta: nome tem de casar com o consultado
    mov     x0, x24
    mov     w1, w23
    mov     w2, #12
    adrp    x3, dns_scratch_name
    add     x3, x3, :lo12:dns_scratch_name
    bl      dns_decode_name
    cmp     w0, #0
    b.lt    dns_in_ret
    mov     w26, w0                 // pos depois da pergunta-nome
    add     w0, w26, #4
    cmp     w0, w23
    b.gt    dns_in_ret
    add     x0, x24, x26
    bl      net_load_be16           // QTYPE
    cmp     w0, #1
    b.ne    dns_in_ret
    add     x0, x24, x26
    add     x0, x0, #2
    bl      net_load_be16           // QCLASS
    cmp     w0, #1
    b.ne    dns_in_ret
    adrp    x0, dns_scratch_name
    add     x0, x0, :lo12:dns_scratch_name
    adrp    x1, dns_query_name
    add     x1, x1, :lo12:dns_query_name
    bl      dns_name_eq_ci
    cbz     w0, dns_in_ret
    add     w26, w26, #4            // inicio dos registos
    // total de registos AN+NS+AR (A pode vir no adicional)
    add     x0, x24, #6
    bl      net_load_be16
    adrp    x1, dns_rr_total
    add     x1, x1, :lo12:dns_rr_total
    str     w0, [x1]
    add     x0, x24, #8
    bl      net_load_be16
    adrp    x1, dns_rr_total
    add     x1, x1, :lo12:dns_rr_total
    ldr     w2, [x1]
    add     w0, w0, w2
    str     w0, [x1]
    add     x0, x24, #10
    bl      net_load_be16
    adrp    x1, dns_rr_total
    add     x1, x1, :lo12:dns_rr_total
    ldr     w2, [x1]
    add     w0, w0, w2
    str     w0, [x1]
    // esperado = nome consultado; seguir CNAME ate 8 saltos
    adrp    x0, dns_expect_name
    add     x0, x0, :lo12:dns_expect_name
    adrp    x1, dns_query_name
    add     x1, x1, :lo12:dns_query_name
    bl      dns_strcpy
    mov     w25, #0                 // saltos CNAME
dns_in_chain:
    cmp     w25, #8
    b.gt    dns_in_no_a
    adrp    x0, dns_cname_found
    add     x0, x0, :lo12:dns_cname_found
    str     wzr, [x0]
    adrp    x0, dns_rr_i
    add     x0, x0, :lo12:dns_rr_i
    str     wzr, [x0]
    mov     w21, w26                // posicao de varrimento
dns_in_rr:
    adrp    x0, dns_rr_i
    add     x0, x0, :lo12:dns_rr_i
    ldr     w0, [x0]
    adrp    x1, dns_rr_total
    add     x1, x1, :lo12:dns_rr_total
    ldr     w1, [x1]
    cmp     w0, w1
    b.ge    dns_in_rr_done
    mov     x0, x24
    mov     w1, w23
    mov     w2, w21
    adrp    x3, dns_owner_name
    add     x3, x3, :lo12:dns_owner_name
    bl      dns_decode_name
    cmp     w0, #0
    b.lt    dns_in_bad
    mov     w21, w0                 // cabecalho do registo
    add     w0, w21, #10
    cmp     w0, w23
    b.gt    dns_in_bad
    add     x0, x24, x21
    bl      net_load_be16           // tipo
    adrp    x1, dns_rr_type
    add     x1, x1, :lo12:dns_rr_type
    str     w0, [x1]
    add     x0, x24, x21
    add     x0, x0, #2
    bl      net_load_be16           // classe
    adrp    x1, dns_rr_class
    add     x1, x1, :lo12:dns_rr_class
    str     w0, [x1]
    // TTL big-endian
    add     x0, x24, x21
    ldrb    w3, [x0, #4]
    lsl     w3, w3, #8
    ldrb    w4, [x0, #5]
    orr     w3, w3, w4
    lsl     w3, w3, #8
    ldrb    w4, [x0, #6]
    orr     w3, w3, w4
    lsl     w3, w3, #8
    ldrb    w4, [x0, #7]
    orr     w3, w3, w4
    adrp    x1, dns_rr_ttl
    add     x1, x1, :lo12:dns_rr_ttl
    str     w3, [x1]
    add     x0, x24, x21
    add     x0, x0, #8
    bl      net_load_be16           // RDLEN
    str     w0, [sp, #72]           // rdlen
    add     w21, w21, #10           // rdata
    add     w0, w21, w0
    cmp     w0, w23
    b.gt    dns_in_bad
    // dono casa com o esperado e classe IN?
    adrp    x0, dns_owner_name
    add     x0, x0, :lo12:dns_owner_name
    adrp    x1, dns_expect_name
    add     x1, x1, :lo12:dns_expect_name
    bl      dns_name_eq_ci
    cbz     w0, dns_in_rr_next
    adrp    x0, dns_rr_class
    add     x0, x0, :lo12:dns_rr_class
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    dns_in_rr_next
    adrp    x0, dns_rr_type
    add     x0, x0, :lo12:dns_rr_type
    ldr     w0, [x0]
    cmp     w0, #1
    b.eq    dns_in_maybe_a
    cmp     w0, #5
    b.eq    dns_in_maybe_cname
    b       dns_in_rr_next
dns_in_maybe_a:
    ldr     w0, [sp, #72]           // rdlen
    cmp     w0, #4
    b.ne    dns_in_rr_next
    adrp    x0, dns_result_ip
    add     x0, x0, :lo12:dns_result_ip
    add     x1, x24, x21
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, dns_rr_ttl
    add     x0, x0, :lo12:dns_rr_ttl
    ldr     w0, [x0]
    adrp    x1, dns_result_ttl
    add     x1, x1, :lo12:dns_result_ttl
    str     w0, [x1]
    mov     w0, #1
    b       dns_in_done
dns_in_maybe_cname:
    mov     x0, x24
    mov     w1, w23
    mov     w2, w21
    adrp    x3, dns_cname_name
    add     x3, x3, :lo12:dns_cname_name
    bl      dns_decode_name
    cmp     w0, #0
    b.lt    dns_in_bad
    sub     w0, w0, w21
    ldr     w1, [sp, #72]           // rdlen
    cmp     w0, w1
    b.gt    dns_in_bad
    adrp    x0, dns_cname_found
    add     x0, x0, :lo12:dns_cname_found
    mov     w1, #1
    str     w1, [x0]
    // continuar a varrer: pode haver A do nome atual mais a frente
dns_in_rr_next:
    ldr     w0, [sp, #72]           // rdlen
    add     w21, w21, w0
    adrp    x0, dns_rr_i
    add     x0, x0, :lo12:dns_rr_i
    ldr     w0, [x0]
    add     w0, w0, #1
    adrp    x1, dns_rr_i
    add     x1, x1, :lo12:dns_rr_i
    str     w0, [x1]
    b       dns_in_rr
dns_in_rr_done:
    adrp    x0, dns_cname_found
    add     x0, x0, :lo12:dns_cname_found
    ldr     w0, [x0]
    cbz     w0, dns_in_no_a
    adrp    x0, dns_cname_name
    add     x0, x0, :lo12:dns_cname_name
    adrp    x1, dns_expect_name
    add     x1, x1, :lo12:dns_expect_name
    bl      dns_name_eq_ci
    cbnz    w0, dns_in_no_a         // CNAME para si proprio: ciclo
    adrp    x0, dns_expect_name
    add     x0, x0, :lo12:dns_expect_name
    adrp    x1, dns_cname_name
    add     x1, x1, :lo12:dns_cname_name
    bl      dns_strcpy
    add     w25, w25, #1
    b       dns_in_chain
dns_in_no_a:
dns_in_bad:
    mov     w0, #5
dns_in_done:
    adrp    x1, dns_done_code
    add     x1, x1, :lo12:dns_done_code
    str     w0, [x1]
dns_in_ret:
    ldr     x30, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

// net_resolve: ver assinatura/codigos no cabecalho da seccao.
net_resolve:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0                 // nome
    mov     x20, x1                 // saida
    cbz     x19, dns_res_badname
    ldrb    w0, [x19]
    cbz     w0, dns_res_badname
    // IP literal: nao precisa de rede nem de DNS
    mov     x0, x19
    adrp    x1, dns_tmp_ip
    add     x1, x1, :lo12:dns_tmp_ip
    bl      net_parse_ip
    cbz     x0, dns_res_not_ip
    ldrb    w0, [x0]
    cbnz    w0, dns_res_not_ip      // sobra texto: nao e IP puro
    mov     x0, x20
    adrp    x1, dns_tmp_ip
    add     x1, x1, :lo12:dns_tmp_ip
    mov     x2, #4
    bl      net_memcpy
    mov     w0, #0
    b       dns_res_ret
dns_res_not_ip:
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    ldr     w0, [x0]
    cbnz    w0, dns_res_busy
    // validar/codificar (preenche dns_query_name)
    mov     x0, x19
    adrp    x1, dns_query_buf
    add     x1, x1, :lo12:dns_query_buf
    add     x1, x1, #20
    bl      dns_encode_name
    cbz     w0, dns_res_badname
    mov     w23, w0                 // qname len
    str     w23, [sp, #56]
    // cache (chave: nome normalizado sem ponto final)
    adrp    x0, dns_query_name
    add     x0, x0, :lo12:dns_query_name
    mov     x1, x20
    bl      dns_cache_lookup
    cbz     w0, dns_res_nocache
    mov     w0, #0
    b       dns_res_ret
dns_res_nocache:
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, dns_res_nonet
    // servidor: DNS primario (DHCP ou manual), senao
    // secundario, senao 8.8.8.8 de reserva
    adrp    x0, net_dns
    add     x0, x0, :lo12:net_dns
    ldr     w0, [x0]
    cbnz    w0, 1f
    adrp    x0, net_dns2
    add     x0, x0, :lo12:net_dns2
    ldr     w0, [x0]
    cbnz    w0, 1f
    movz    w0, #2056         // 8.8.8.8 em ordem de rede
    movk    w0, #2056, lsl #16
1:  adrp    x1, dns_server_ip
    add     x1, x1, :lo12:dns_server_ip
    str     w0, [x1]
    // ID e porta efemera variam por resolucao
    adrp    x0, dns_id_ctr
    add     x0, x0, :lo12:dns_id_ctr
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w24, w1
    bl      net_now_ms
    mov     w1, #0x9E37
    mul     w1, w24, w1
    eor     w1, w1, w0
    and     w1, w1, #0xFFFF
    cbnz    w1, 2f
    mov     w1, #1
2:  adrp    x0, dns_id
    add     x0, x0, :lo12:dns_id
    str     w1, [x0]
    bl      net_now_ms
    lsr     x0, x0, #4
    mov     w1, #257
    mul     w1, w24, w1
    eor     x0, x0, x1
    and     w0, w0, #0x3FFF
    add     w0, w0, #49152
    adrp    x1, dns_local_port
    add     x1, x1, :lo12:dns_local_port
    str     w0, [x1]
    adrp    x0, dns_done_code
    add     x0, x0, :lo12:dns_done_code
    str     wzr, [x0]
    adrp    x0, dns_rcode
    add     x0, x0, :lo12:dns_rcode
    str     wzr, [x0]
    mov     w0, #1
    adrp    x1, dns_pending
    add     x1, x1, :lo12:dns_pending
    str     w0, [x1]
    mov     w0, w23
    bl      dns_build_query
    mov     w23, w0                 // comprimento UDP total
    mov     w21, #0                 // tentativa
dns_res_attempt:
    cmp     w21, #DNS_ATTEMPTS
    b.ge    dns_res_timeout
    cmp     w21, #1
    b.ne    1f
    // 2a tentativa: DNS secundario, se houver
    adrp    x0, net_dns2
    add     x0, x0, :lo12:net_dns2
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x1, dns_server_ip
    add     x1, x1, :lo12:dns_server_ip
    ldr     w2, [x1]
    cmp     w0, w2
    b.eq    1f
    str     w0, [x1]
    ldr     w0, [sp, #56]           // qname len
    bl      dns_build_query         // checksum p/ novo servidor
    mov     w23, w0
1:  adrp    x0, dns_server_ip
    add     x0, x0, :lo12:dns_server_ip
    mov     w1, #17                 // UDP
    adrp    x2, dns_query_buf
    add     x2, x2, :lo12:dns_query_buf
    mov     w3, w23
    bl      net_send_ipv4           // 1=ARP pedido: esperar na mesma
    bl      net_now_ms
    add     x22, x0, #DNS_TIMEOUT_MS
dns_res_wait:
    adrp    x0, dns_done_code
    add     x0, x0, :lo12:dns_done_code
    ldr     w0, [x0]
    cbnz    w0, dns_res_finish
    bl      net_poll
    adrp    x0, dns_done_code
    add     x0, x0, :lo12:dns_done_code
    ldr     w0, [x0]
    cbnz    w0, dns_res_finish
    bl      uart_try_getc
    cmp     w0, #'q'
    b.eq    dns_res_cancel
    cmp     w0, #27
    b.eq    dns_res_cancel
    bl      net_now_ms
    cmp     x0, x22
    b.ge    dns_res_next
    mov     x0, #5
    bl      delay_ms
    b       dns_res_wait
dns_res_next:
    add     w21, w21, #1
    b       dns_res_attempt
dns_res_finish:
    mov     w24, w0                 // codigo (1 ok, 4/5 erro)
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    str     wzr, [x0]
    cmp     w24, #1
    b.ne    1f
    mov     x0, x20
    adrp    x1, dns_result_ip
    add     x1, x1, :lo12:dns_result_ip
    mov     x2, #4
    bl      net_memcpy
    adrp    x0, dns_query_name
    add     x0, x0, :lo12:dns_query_name
    mov     x1, x20
    adrp    x2, dns_result_ttl
    add     x2, x2, :lo12:dns_result_ttl
    ldr     w2, [x2]
    bl      dns_cache_store
    mov     w0, #0
    b       dns_res_ret
1:  mov     w0, w24
    b       dns_res_ret
dns_res_timeout:
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    str     wzr, [x0]
    mov     w0, #3
    b       dns_res_ret
dns_res_cancel:
    adrp    x0, dns_pending
    add     x0, x0, :lo12:dns_pending
    str     wzr, [x0]
    mov     w0, #6
    b       dns_res_ret
dns_res_badname:
    mov     w0, #1
    b       dns_res_ret
dns_res_nonet:
    mov     w0, #2
    b       dns_res_ret
dns_res_busy:
    mov     w0, #7
dns_res_ret:
    ldr     x30, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #64
    ret

// ---------- comando shell tcp ----------
// cmd_tcp: "tcp <IP ou nome> <porta> [texto]" em line_buffer.
// Nome resolve via DNS (net_resolve) antes de ligar. Liga
// (max 10s, q/Esc aborta), envia a linha, mostra a resposta
// ate EOF/5s sem dados, fecha. Teste manual da pilha; o
// trabalho a serio e mail.S (nao bloqueante).
cmd_tcp:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #48]
    adrp    x19, line_buffer
    add     x19, x19, :lo12:line_buffer
    add     x19, x19, #4              // apos "tcp "
    mov     x0, x19
    adrp    x1, tcp_cmd_ip
    add     x1, x1, :lo12:tcp_cmd_ip
    bl      net_parse_ip
    cbz     x0, tcp_cmd_host
    ldrb    w1, [x0]
    cmp     w1, #' '
    b.ne    tcp_cmd_host              // nao e IP puro: e nome
    add     x19, x0, #1               // porta a seguir ao espaco
    b       tcp_cmd_port
tcp_cmd_host:
    // copiar o nome (ate ao espaco) p/ tcp_cmd_hostname
    mov     w21, #0                   // comprimento
1:  ldrb    w0, [x19, x21]
    cbz     w0, 2f
    cmp     w0, #' '
    b.eq    2f
    cmp     w21, #253
    b.ge    tcp_usage
    adrp    x1, tcp_cmd_hostname
    add     x1, x1, :lo12:tcp_cmd_hostname
    strb    w0, [x1, x21]
    add     w21, w21, #1
    b       1b
2:  cbz     w21, tcp_usage
    ldrb    w0, [x19, x21]
    cmp     w0, #' '
    b.ne    tcp_usage                 // sem porta depois do nome
    adrp    x1, tcp_cmd_hostname
    add     x1, x1, :lo12:tcp_cmd_hostname
    strb    wzr, [x1, x21]
    add     x19, x19, x21
    add     x19, x19, #1              // porta
    adrp    x0, msg_dns_resolvendo
    add     x0, x0, :lo12:msg_dns_resolvendo
    bl      print_string
    adrp    x0, tcp_cmd_hostname
    add     x0, x0, :lo12:tcp_cmd_hostname
    bl      print_string
    adrp    x0, msg_tcp_dots
    add     x0, x0, :lo12:msg_tcp_dots
    bl      print_string
    adrp    x0, tcp_cmd_hostname
    add     x0, x0, :lo12:tcp_cmd_hostname
    adrp    x1, tcp_cmd_ip
    add     x1, x1, :lo12:tcp_cmd_ip
    bl      net_resolve
    cbnz    w0, tcp_dns_error
    adrp    x0, msg_dns_ok
    add     x0, x0, :lo12:msg_dns_ok
    bl      print_string
    adrp    x0, tcp_cmd_hostname
    add     x0, x0, :lo12:tcp_cmd_hostname
    bl      print_string
    adrp    x0, msg_dns_eq
    add     x0, x0, :lo12:msg_dns_eq
    bl      print_string
    adrp    x0, tcp_cmd_ip
    add     x0, x0, :lo12:tcp_cmd_ip
    bl      net_print_ip
    mov     w0, #'\n'
    bl      putc
tcp_cmd_port:
    mov     x0, x19
    bl      net_parse_dec
    cbz     w2, tcp_usage
    movz    w1, #65535
    cmp     w0, w1
    b.gt    tcp_usage
    mov     w20, w0                   // porta
    mov     x19, x1                   // resto (texto opcional)
    adrp    x0, tcp_cmd_ip
    add     x0, x0, :lo12:tcp_cmd_ip
    mov     w1, w20
    bl      tcp_connect
    cmp     w0, #1
    b.eq    tcp_busy
    cmp     w0, #2
    b.eq    tcp_noip
    cbnz    w0, tcp_usage
    adrp    x0, msg_tcp_conn
    add     x0, x0, :lo12:msg_tcp_conn
    bl      print_string
    adrp    x0, tcp_cmd_ip
    add     x0, x0, :lo12:tcp_cmd_ip
    bl      net_print_ip
    mov     w0, #':'
    bl      putc
    mov     w0, w20
    bl      print_dec
    adrp    x0, msg_tcp_dots
    add     x0, x0, :lo12:msg_tcp_dots
    bl      print_string
    bl      net_now_ms
    movz    x1, #10000
    add     x0, x0, x1                // prazo ligar (pilha:
    str     x0, [sp, #56]             // net_poll destroi x21)
tcp_wait_conn:
    bl      net_poll
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cmp     w0, #TCP_ESTAB
    b.eq    tcp_connected
    cbz     w0, tcp_failed
    bl      uart_try_getc
    cmp     w0, #'q'
    b.eq    tcp_abort_cmd
    cmp     w0, #27
    b.eq    tcp_abort_cmd
    bl      net_now_ms
    ldr     x1, [sp, #56]
    cmp     x0, x1
    b.ge    tcp_failed
    mov     x0, #10
    bl      delay_ms
    b       tcp_wait_conn
tcp_connected:
    adrp    x0, msg_tcp_ok
    add     x0, x0, :lo12:msg_tcp_ok
    bl      print_string
    // texto a enviar: resto da linha ou omissao
    ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    1f
    add     x19, x19, #1
1:  ldrb    w0, [x19]
    cbz     w0, 2f
    mov     x0, x19
    b       3f
2:  adrp    x0, msg_tcp_hello
    add     x0, x0, :lo12:msg_tcp_hello
3:  mov     x22, x0
    mov     w1, #0                    // comprimento
4:  ldrb    w2, [x22, x1]
    cbz     w2, 5f
    add     w1, w1, #1
    b       4b
5:  mov     x0, x22
    bl      tcp_send
    adrp    x0, msg_tcp_nl
    add     x0, x0, :lo12:msg_tcp_nl
    mov     w1, #2
    bl      tcp_send
    // recolher resposta: ate EOF ou 5s sem dados (max 30s)
    bl      net_now_ms
    movz    x1, #5000
    add     x2, x0, x1                // prazo sem dados
    str     x2, [sp, #56]
    movz    x1, #30000
    add     x2, x0, x1                // prazo total
    str     x2, [sp, #64]
tcp_recv_loop:
    bl      net_poll
    adrp    x0, tcp_cmd_buf
    add     x0, x0, :lo12:tcp_cmd_buf
    mov     w1, #512
    bl      tcp_recv
    cbz     w0, tcp_recv_idle
    mov     w2, w0
    adrp    x3, tcp_cmd_buf
    add     x3, x3, :lo12:tcp_cmd_buf
    mov     w4, #0
6:  cmp     w4, w2
    b.ge    7f
    ldrb    w0, [x3, x4]
    cmp     w0, #'\r'
    b.eq    8f
    bl      putc
8:  add     w4, w4, #1
    b       6b
7:  bl      net_now_ms
    movz    x1, #5000
    add     x21, x0, x1
    b       tcp_recv_check
tcp_recv_idle:
    adrp    x0, tcp_eof
    add     x0, x0, :lo12:tcp_eof
    ldr     w0, [x0]
    cbnz    w0, tcp_done
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, tcp_done
    bl      uart_try_getc
    cmp     w0, #'q'
    b.eq    tcp_done
    cmp     w0, #27
    b.eq    tcp_done
    mov     x0, #10
    bl      delay_ms
tcp_recv_check:
    bl      net_now_ms
    ldr     x1, [sp, #56]
    cmp     x0, x1
    b.ge    tcp_done
    ldr     x1, [sp, #64]
    cmp     x0, x1
    b.ge    tcp_done
    b       tcp_recv_loop
tcp_done:
    mov     w0, #'\n'
    bl      putc
    bl      tcp_close
    // dar ate 2s p/ FIN/ACK sairem
    bl      net_now_ms
    movz    x1, #2000
    add     x0, x0, x1
    str     x0, [sp, #56]
9:  bl      net_poll
    adrp    x0, tcp_state
    add     x0, x0, :lo12:tcp_state
    ldr     w0, [x0]
    cbz     w0, tcp_cmd_ret
    bl      net_now_ms
    ldr     x1, [sp, #56]
    cmp     x0, x1
    b.ge    10f
    mov     x0, #10
    bl      delay_ms
    b       9b
10: bl      tcp_abort
    b       tcp_cmd_ret
tcp_failed:
    adrp    x0, msg_tcp_fail
    add     x0, x0, :lo12:msg_tcp_fail
    bl      print_string
    adrp    x0, tcp_err
    add     x0, x0, :lo12:tcp_err
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_tcp_fail2
    add     x0, x0, :lo12:msg_tcp_fail2
    bl      print_string
    bl      tcp_abort
    b       tcp_cmd_ret
tcp_abort_cmd:
    bl      tcp_abort
    adrp    x0, msg_tcp_abort
    add     x0, x0, :lo12:msg_tcp_abort
    bl      print_string
    b       tcp_cmd_ret
tcp_busy:
    adrp    x0, msg_tcp_busy
    add     x0, x0, :lo12:msg_tcp_busy
    bl      print_string
    b       tcp_cmd_ret
tcp_noip:
    adrp    x0, msg_tcp_noip
    add     x0, x0, :lo12:msg_tcp_noip
    bl      print_string
    b       tcp_cmd_ret
tcp_dns_error:
    // w0 = codigo de net_resolve (1..7); mensagem clara por codigo
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #3
    b.eq    3f
    cmp     w0, #4
    b.eq    4f
    cmp     w0, #5
    b.eq    5f
    cmp     w0, #6
    b.eq    6f
    adrp    x0, msg_dns_erro7
    add     x0, x0, :lo12:msg_dns_erro7
    b       9f
1:  adrp    x0, msg_dns_erro1
    add     x0, x0, :lo12:msg_dns_erro1
    b       9f
2:  adrp    x0, msg_dns_erro2
    add     x0, x0, :lo12:msg_dns_erro2
    b       9f
3:  adrp    x0, msg_dns_erro3
    add     x0, x0, :lo12:msg_dns_erro3
    b       9f
4:  adrp    x0, msg_dns_erro4
    add     x0, x0, :lo12:msg_dns_erro4
    bl      print_string
    adrp    x0, dns_rcode
    add     x0, x0, :lo12:dns_rcode
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_dns_erro4b
    add     x0, x0, :lo12:msg_dns_erro4b
    b       9f
5:  adrp    x0, msg_dns_erro5
    add     x0, x0, :lo12:msg_dns_erro5
    b       9f
6:  adrp    x0, msg_dns_erro6
    add     x0, x0, :lo12:msg_dns_erro6
9:  bl      print_string
    b       tcp_cmd_ret
tcp_usage:
    adrp    x0, msg_tcp_usage
    add     x0, x0, :lo12:msg_tcp_usage
    bl      print_string
tcp_cmd_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #80
    ret

.section .rodata,"a",@progbits
// Textos visiveis em portugues do Brasil (ASCII, fonte do sistema)
msg_tcp_usage: .asciz "Uso: tcp <IP ou nome> <porta> [texto]  (execute 'net' antes)\n"
msg_tcp_busy:  .asciz "TCP: ja existe uma conexao ativa.\n"
msg_tcp_noip:  .asciz "TCP: sem IP. Execute 'net' primeiro.\n"
msg_tcp_conn:  .asciz "TCP: conectando a "
msg_tcp_dots:  .asciz " ...\n"
msg_tcp_ok:    .asciz "TCP: conectado. Resposta:\n"
msg_tcp_hello: .asciz "Ola do PiOS-ASM (TCP)"
msg_tcp_nl:    .asciz "\r\n"
msg_tcp_fail:  .asciz "TCP: falhou (erro "
msg_tcp_fail2: .asciz ": 1 tempo esgotado, 2 recusado/RST, 3 ARP sem resposta)\n"
msg_tcp_abort: .asciz "TCP: cancelado.\n"
msg_dns_resolvendo: .asciz "DNS: resolvendo "
msg_dns_ok:    .asciz "DNS: "
msg_dns_eq:    .asciz " = "
msg_dns_erro1: .asciz "DNS: nome invalido.\n"
msg_dns_erro2: .asciz "DNS: sem rede/IP. Execute 'net' primeiro.\n"
msg_dns_erro3: .asciz "DNS: tempo esgotado sem resposta do servidor.\n"
msg_dns_erro4: .asciz "DNS: servidor respondeu erro (RCODE "
msg_dns_erro4b: .asciz "; 3 = nome nao existe).\n"
msg_dns_erro5: .asciz "DNS: resposta invalida ou sem registro A.\n"
msg_dns_erro6: .asciz "DNS: resolucao cancelada.\n"
msg_dns_erro7: .asciz "DNS: ja ha uma resolucao em andamento.\n"

.section .data,"aw",@progbits
.align 2
tcp_next_port:  .word 49152
net_config_dhcp:.word 1

.section .bss,"aw",@nobits
.align 3
tcp_state:      .word 0
tcp_eof:        .word 0
tcp_err:        .word 0
tcp_local_port: .word 0
tcp_remote_port:.word 0
tcp_iss:        .word 0
tcp_snd_una:    .word 0
tcp_snd_nxt:    .word 0
tcp_rcv_nxt:    .word 0
tcp_peer_win:   .word 0
tcp_tx_len:     .word 0
tcp_tx_sent:    .word 0
tcp_rx_head:    .word 0
tcp_rx_tail:    .word 0
tcp_rx_count:   .word 0
tcp_fin_pending:.word 0
tcp_fin_sent:   .word 0
tcp_fin_acked:  .word 0
tcp_retries:    .word 0
tcp_rto_ms:     .word 0
net_ip_id:      .word 0
arp_victim:     .word 0
.align 3
tcp_rto_deadline: .quad 0
tcp_remote_ip:  .space 4
ipv4_dst_tmp:   .space 4
tcp_cmd_ip:     .space 4
arp_cache:      .space 4*16
net_static_ip:  .space 4
net_static_mask:.space 4
net_static_gw:  .space 4
net_static_dns: .space 4
net_static_dns2:.space 4
net_dns2:       .space 4
net_cfg_tmp:    .space 24
tcp_seg_buf:    .space 1224
tcp_frame_buf:  .space 1600
tcp_tx_buf:     .space TCP_TX_SIZE
tcp_rx_buf:     .space TCP_RX_SIZE
tcp_cmd_buf:    .space 512
// DNS (v0.7)
dns_pending:    .word 0
dns_done_code:  .word 0
dns_rcode:      .word 0
dns_id:         .word 0
dns_local_port: .word 0
dns_result_ttl: .word 0
dns_id_ctr:     .word 0
dns_cache_victim: .word 0
dns_cname_found: .word 0
dns_rr_total:   .word 0
dns_rr_i:       .word 0
dns_rr_type:    .word 0
dns_rr_class:   .word 0
dns_rr_ttl:     .word 0
.align 3
dns_server_ip:  .space 4
dns_result_ip:  .space 4
dns_tmp_ip:     .space 4
tcp_cmd_hostname: .space 256
dns_query_name: .space 256
dns_expect_name: .space 256
dns_owner_name: .space 256
dns_cname_name: .space 256
dns_scratch_name: .space 256
dns_pseudo:     .space 12
dns_query_buf:  .space 288          // UDP8+DNS12+QNAME255+4
.align 3
dns_cache:      .space 320          // 4 entradas x 80 bytes

.section .text,"ax",@progbits

// ============================================================
// 2. WI-FI FullMAC por SDIO (CYW43438/43455/43456)
// Adaptador SDIO por placa + integracao (frente F v0.12):
//  Pi 3: Arasan 0x3F300000 GPIO34-39 ALT3, WL_ON expansor
//        mailbox 129, microSD sai do Arasan p/ GPIO48-53
//        ALT0 (SDHOST) e sd_ready=0 ate sd_init seguinte.
//  Pi 4: Arasan 0xFE300000 GPIO34-39 ALT3, WL_ON mailbox
//        129, pulls GPPUPPDN; microSD no EMMC2 nao e tocado.
//  Pi 5: SDHCI BCM2712 0x1001100000 (cfg +0x400, forcar
//        card-detect), WL_ON=GPIO28 do SoC via mailbox
//        (tentativa; pinctrl brcmstb dos GPIO28/30-35 NAO
//        esta implementado -- mapa de registos por confirmar
//        em hardware, nao escrevemos registos desconhecidos;
//        se o firmware nao deixar mux/WL_ON prontos, a
//        enumeracao falha e o estado diz isso, sem fingir).
// Driver SDPCM/BCDC/scan/join: wifi.S (ops abaixo).
// Criptografia do anfitriao: wifi_wpa.S. Firmware oficial
// de /Sistema/Firmware (trio .bin/.txt/.clm_blob por chip).
// NADA provado em hardware real.
// ============================================================

// wifi_sdio_cmd: w0=indice w1=arg w2=tipo resposta (0 nenhuma,
// 2=48bit, 3=48bit+busy) w3=flags CMDTM extra (bit21 dados,
// bit5 multi, bit4 leitura, bit1 block-count) w4=verificar
// CRC/indice (0 p/ CMD5: resposta R4 tem indice 63, a
// verificacao de indice do SDHCI rejeitaria-a)
// Devolve w0=0 ok; resposta em wifi_resp.
wifi_sdio_cmd:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #40]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     w22, w3
    mov     w23, w4
    movz    x0, #0
    movk    x0, #272, lsl #16
    movk    x0, #16, lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x24]         // STATUS: CMD/DAT inhibit
    tst     w2, #3
    b.eq    2f
    subs    x1, x1, #1
    b.ne    1b
    mov     w0, #10
    b       wifi_cmd_done
2:  movz    w2, #65535
    movk    w2, #65535, lsl #16
    str     w2, [x0, #0x30]         // INTERRUPT: limpar
    str     w20, [x0, #0x08]        // ARG1
    lsl     w2, w19, #24
    orr     w2, w2, w21, lsl #16
    cbz     w23, 3f
    orr     w2, w2, #(1 << 19)      // CRC check
    orr     w2, w2, #(1 << 20)      // index check
3:  orr     w2, w2, w22
    str     w2, [x0, #0x0C]         // CMDTM
    movz    x1, #33920
    movk    x1, #30, lsl #16
4:  ldr     w2, [x0, #0x30]
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    wifi_cmd_error
    tst     w2, #1                  // CMD_DONE
    b.ne    5f
    subs    x1, x1, #1
    b.ne    4b
    mov     w0, #11
    b       wifi_cmd_done
wifi_cmd_error:
    adrp    x1, wifi_last_int
    add     x1, x1, :lo12:wifi_last_int
    str     w2, [x1]
    str     w2, [x0, #0x30]
    mov     w0, #12
    b       wifi_cmd_done
5:  str     w2, [x0, #0x30]
    adrp    x1, wifi_resp
    add     x1, x1, :lo12:wifi_resp
    ldr     w2, [x0, #0x10]
    str     w2, [x1]
    ldr     w2, [x0, #0x14]
    str     w2, [x1, #4]
    mov     w0, #0
wifi_cmd_done:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldr     x23, [sp, #40]
    ldp     x19, x20, [sp], #48
    ret

// wifi_cmd52: w0=rw(1 escreve) w1=funcao w2=endereco w3=dado
// Devolve w0=0 ok; byte lido em wifi_cmd52_data. Resposta R5:
// RESP0 bits7-0=dado, bits15-8=flags de erro.
wifi_cmd52:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     w19, w0
    lsl     w1, w1, #28             // funcao
    orr     w1, w1, w2, lsl #9      // endereco (17 bits)
    cbz     w19, 1f
    movz    w19, #0
    movk    w19, #32768, lsl #16
    orr     w1, w1, w19             // R/W
    and     w3, w3, #0xFF
    orr     w1, w1, w3              // dado a escrever
1:  mov     w0, #52
    mov     w2, #2
    mov     w3, #0
    mov     w4, #1
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_cmd52_ret
    adrp    x0, wifi_resp
    add     x0, x0, :lo12:wifi_resp
    ldr     w0, [x0]
    and     w1, w0, #0xFF
    adrp    x2, wifi_cmd52_data
    add     x2, x2, :lo12:wifi_cmd52_data
    str     w1, [x2]
    lsr     w0, w0, #8
    and     w0, w0, #0xFF           // flags R5
    adrp    x1, wifi_cmd52_flags
    add     x1, x1, :lo12:wifi_cmd52_flags
    str     w0, [x1]
    mov     w2, #0xCB
    tst     w0, w2                  // CRC/ilegal/erro/funcao?
    b.eq    2f
    mov     w0, #1
    b       wifi_cmd52_ret
2:  mov     w0, #0
wifi_cmd52_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wifi_cmd53: w0=rw w1=funcao w2=endereco x3=buffer w4=len
// (1..512, byte mode) w5=incrementar endereco (OP code)
// Devolve w0=0 ok. Buffer precisa de folga ate multiplo de 4.
wifi_cmd53:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x23, [sp, #40]
    str     x30, [sp, #32]
    mov     w19, w0                 // rw
    mov     w20, w1                 // funcao
    mov     w21, w2                 // endereco
    mov     x22, x3                 // buffer
    mov     w23, w4                 // len
    str     w5, [sp, #40]           // op
    cmp     w23, #1
    b.lt    wifi_cmd53_err
    cmp     w23, #512
    b.gt    wifi_cmd53_err
    movz    x0, #0
    movk    x0, #272, lsl #16
    movk    x0, #16, lsl #32
    movz    w1, #0
    movk    w1, #1, lsl #16
    orr     w1, w1, w23
    str     w1, [x0, #0x04]         // BLKSIZECNT: 1 bloco de len
    lsl     w1, w20, #28
    orr     w1, w1, w21, lsl #9
    ldr     w2, [sp, #40]
    orr     w1, w1, w2, lsl #26      // OP code
    and     w2, w23, #0x1FF         // count (0 = 512)
    orr     w1, w1, w2
    cbz     w19, 1f
    movz    w2, #0
    movk    w2, #32768, lsl #16
    orr     w1, w1, w2               // R/W
1:  mov     w0, #53
    mov     w2, #2
    movz    w3, #2
    movk    w3, #32, lsl #16
    cbnz    w19, 2f
    orr     w3, w3, #(1 << 4)       // leitura
2:  mov     w4, #1
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_cmd53_err
    // flags R5
    adrp    x0, wifi_resp
    add     x0, x0, :lo12:wifi_resp
    ldr     w0, [x0]
    lsr     w0, w0, #8
    mov     w2, #0xCB
    tst     w0, w2
    b.ne    wifi_cmd53_err
    // dados: ceil(len/4) palavras pelo DATA port
    add     w20, w23, #3
    lsr     w20, w20, #2            // palavras
    cbz     w19, wifi_cmd53_read
    // escrita: esperar WRITE_RDY por bloco (um so bloco)
    movz    x0, #0
    movk    x0, #272, lsl #16
    movk    x0, #16, lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x30]
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    wifi_cmd53_err
    tst     w2, #(1 << 4)           // WRITE_RDY
    b.ne    2f
    subs    x1, x1, #1
    b.ne    1b
    b       wifi_cmd53_err
2:  str     w2, [x0, #0x30]
    mov     x3, x22
3:  ldr     w4, [x3], #4
    str     w4, [x0, #0x20]         // DATA
    subs    w20, w20, #1
    b.ne    3b
    b       wifi_cmd53_wait_tc
wifi_cmd53_read:
    movz    x0, #0
    movk    x0, #272, lsl #16
    movk    x0, #16, lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x30]
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    wifi_cmd53_err
    tst     w2, #(1 << 5)           // READ_RDY
    b.ne    2f
    subs    x1, x1, #1
    b.ne    1b
    b       wifi_cmd53_err
2:  str     w2, [x0, #0x30]
    mov     x3, x22
3:  ldr     w4, [x0, #0x20]
    str     w4, [x3], #4
    subs    w20, w20, #1
    b.ne    3b
wifi_cmd53_wait_tc:
    movz    x0, #0
    movk    x0, #272, lsl #16
    movk    x0, #16, lsl #32
    movz    x1, #33920
    movk    x1, #30, lsl #16
1:  ldr     w2, [x0, #0x30]
    tst     w2, #2                  // TRANSFER_DONE
    b.ne    2f
    movz    w3, #32768
    movk    w3, #382, lsl #16
    tst     w2, w3
    b.ne    wifi_cmd53_err
    subs    x1, x1, #1
    b.ne    1b
    b       wifi_cmd53_err
2:  str     w2, [x0, #0x30]
    mov     w0, #0
    b       wifi_cmd53_ret
wifi_cmd53_err:
    mov     w0, #1
wifi_cmd53_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldr     x23, [sp, #40]
    ldp     x19, x20, [sp], #48
    ret

// wifi_bp_set_window: x0=endereco backplane; programa a janela
// da funcao 1 (registos 0x1000A/B/C = bits 15-8/23-16/31-24
// do endereco base). Acesso depois em 0x8000|(addr & 0x7FFF).
wifi_bp_set_window:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w0, #1
    mov     w1, #1
    movz    w2, #10
    movk    w2, #1, lsl #16
    lsr     w3, w19, #8
    bl      wifi_cmd52
    cbnz    w0, wifi_bp_win_ret
    mov     w0, #1
    mov     w1, #1
    movz    w2, #11
    movk    w2, #1, lsl #16
    lsr     w3, w19, #16
    bl      wifi_cmd52
    cbnz    w0, wifi_bp_win_ret
    mov     w0, #1
    mov     w1, #1
    movz    w2, #12
    movk    w2, #1, lsl #16
    lsr     w3, w19, #24
    bl      wifi_cmd52
wifi_bp_win_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wifi_bp_read32: x0=endereco backplane -> w0=0 ok, valor em
// wifi_bp_val. (Nao testado; layout da janela conforme brcmfmac.)
wifi_bp_read32:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    bl      wifi_bp_set_window
    cbnz    w0, wifi_bp_read_ret
    mov     w0, #0
    mov     w1, #1
    and     w2, w19, #0x7FFF
    orr     w2, w2, #0x8000
    adrp    x3, wifi_bp_buf
    add     x3, x3, :lo12:wifi_bp_buf
    mov     w4, #4
    mov     w5, #1
    bl      wifi_cmd53
    cbnz    w0, wifi_bp_read_ret
    adrp    x0, wifi_bp_buf
    add     x0, x0, :lo12:wifi_bp_buf
    ldr     w0, [x0]
    adrp    x1, wifi_bp_val
    add     x1, x1, :lo12:wifi_bp_val
    str     w0, [x1]
    mov     w0, #0
wifi_bp_read_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wifi_bp_write32: x0=endereco backplane w1=valor -> w0=0 ok
wifi_bp_write32:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x2, wifi_bp_buf
    add     x2, x2, :lo12:wifi_bp_buf
    str     w1, [x2]
    bl      wifi_bp_set_window
    cbnz    w0, wifi_bp_write_ret
    mov     w0, #1
    mov     w1, #1
    and     w2, w19, #0x7FFF
    orr     w2, w2, #0x8000
    adrp    x3, wifi_bp_buf
    add     x3, x3, :lo12:wifi_bp_buf
    mov     w4, #4
    mov     w5, #1
    bl      wifi_cmd53
wifi_bp_write_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// wifi_route_pins: pinos SDIO do Wi-Fi por placa.
// Pi 3/4: GPIO34-39 ALT3 (CLK sem pull, CMD/DAT pull-up,
// DT sdio_pins pulls 0,2,2,2,2,2), GPCLK2 32,768 kHz no
// GPIO43 ALT0 (LPO do chip; fonte OSC 19,2 MHz, divisor
// 585 + 3840/4096). Pi 3: GPIO48-53 ALT0 (SDHOST/microSD)
// + sd_ready=0. Pi 4: GPIO48-53 nao tocados (microSD no
// EMMC2, pinos dedicados). Pi 5: mux sd2 GPIO30-35 e
// WL_ON GPIO28 sao pinctrl brcmstb (nao implementado, ver
// cabecalho): nao tocar em GPFSEL/RP1.
// ------------------------------------------------------------
wifi_route_pins:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
.if PIOS_BOARD_ASM == 5
    b       wifi_route_ret
.else
.if PIOS_BOARD_ASM == 3
    adrp    x0, sd_ready
    add     x0, x0, :lo12:sd_ready
    str     wzr, [x0]
.endif
    mov     w19, #34
1:  mov     w0, w19
    mov     w1, #7                  // ALT3 = SD1/Arasan
    bl      net_gpio_fsel
    add     w19, w19, #1
    cmp     w19, #40
    b.lt    1b
.if PIOS_BOARD_ASM == 3
    mov     w19, #48
1:  mov     w0, w19
    mov     w1, #4                  // ALT0 = SDHOST (microSD)
    bl      net_gpio_fsel
    add     w19, w19, #1
    cmp     w19, #54
    b.lt    1b
.endif
    mov     w19, #35                // CMD+DAT pull-up
1:  mov     w0, w19
    mov     w1, #2
    bl      net_gpio_pull
    add     w19, w19, #1
    cmp     w19, #40
    b.lt    1b
    mov     w0, #34                 // CLK sem pull
    mov     w1, #0
    bl      net_gpio_pull
    // GPCLK2 32.768 kHz no GPIO43
    mov     w0, #43
    mov     w1, #4                  // ALT0 = GPCLK2
    bl      net_gpio_fsel
    movz    x0, #4224         // CM_GP2CTL
    movk    x0, #65040, lsl #16
    movz    w1, #0
    movk    w1, #23040, lsl #16
    str     w1, [x0]                // parar (password, sem ENAB)
    mov     x1, #100
1:  subs    x1, x1, #1
    b.ne    1b
    movz    x0, #4228         // CM_GP2DIV
    movk    x0, #65040, lsl #16
    movz    w1, #0
    movk    w1, #23040, lsl #16
    mov     w2, #585
    orr     w1, w1, w2, lsl #12     // parte inteira
    mov     w2, #3840
    orr     w1, w1, w2              // parte fracionaria /4096
    str     w1, [x0]
    movz    x0, #4224
    movk    x0, #65040, lsl #16
    movz    w1, #0
    movk    w1, #23040, lsl #16
    orr     w1, w1, #(1 << 9)       // MASH=1 (fracionario)
    orr     w1, w1, #(1 << 4)       // ENAB
    orr     w1, w1, #1              // fonte = oscilador 19.2MHz
    str     w1, [x0]
.endif
wifi_route_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wifi_set_clock_div: w0=campo divisor (relogio =
// base/(2*campo), campo 0 = base). No controlador do
// Wi-Fi (nao sd_set_clock_div, que e o do cartao: no Pi 4
// seria o EMMC2). Base: Pi 3 ~41,67 MHz; Pi 4 [HW por
// confirmar]; Pi 5 200 MHz fixo (DT clk-emmc2).
wifi_set_clock_div:
    movz    x1, #0
    movk    x1, #272, lsl #16
    movk    x1, #16, lsl #32
    ldr     w2, [x1, #0x2C]         // CONTROL1/CLOCK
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

// wifi_power_cycle: WL_ON 0 -> espera -> 1 -> 150 ms.
// Pi 3/4: expansor mailbox 129. Pi 5: GPIO28 do SoC via
// mailbox SET_GPIO_STATE (tentativa [HW]; sem pinctrl
// brcmstb pode nao chegar). -> w0=0 se mailbox aceitou.
wifi_power_cycle:
    stp     x19, x30, [sp, #-16]!
.if PIOS_BOARD_ASM == 5
    mov     w19, #28                // WL_ON GPIO28
.else
    mov     w19, #129               // WL_ON expansor
.endif
    mov     w0, w19
    mov     w1, #0
    bl      net_mbox_set_expander_gpio
    str     w0, [sp, #8]
    mov     x0, #20
    bl      delay_ms
    mov     w0, w19
    mov     w1, #1
    bl      net_mbox_set_expander_gpio
    ldr     w1, [sp, #8]
    orr     w19, w0, w1
    mov     x0, #150                // startup-delay do DT
    bl      delay_ms
    mov     w0, w19
    ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// wifi_probe: enumeracao SDIO ate CIS + chip ID (pre-
// requisito do driver wifi.S: F1+F2 enable, 4-bit, bloco
// 512). Devolve w0=0 detetado, 1 nao responde, 2 parcial.
// Recusa placa detetada diferente da imagem compilada
// (hal_board_mismatch): enderecos/pinos seriam errados.
// ------------------------------------------------------------
wifi_probe:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, hal_board_mismatch
    add     x0, x0, :lo12:hal_board_mismatch
    ldr     w0, [x0]
    cbnz    w0, wifi_probe_none
    adrp    x0, wifi_present
    add     x0, x0, :lo12:wifi_present
    str     wzr, [x0]
    bl      wifi_power_cycle
    adrp    x1, wifi_power_ok
    add     x1, x1, :lo12:wifi_power_ok
    cmp     w0, #0
    mov     w0, #0
    b.ne    1f
    mov     w0, #1
1:  str     w0, [x1]
    bl      wifi_route_pins
    // Reset do host EMMC (como sd_init, mas p/ SDIO)
    movz    x19, #0
    movk    x19, #272, lsl #16
    movk    x19, #16, lsl #32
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
    mov     w0, #2
    b       wifi_probe_ret
2:  str     wzr, [x19, #0x3C]       // CONTROL2
    movz    w1, #65535
    movk    w1, #65535, lsl #16
    str     w1, [x19, #0x34]        // IRPT_MASK
    str     wzr, [x19, #0x38]       // IRPT_EN: polling
.if PIOS_BOARD_ASM == 5
    // BCM2712: forcar card-detect no bloco cfg (+0x400,
    // SDIO_CFG_CTRL bits 31/30 TEST_EN/TEST_LEV) e esperar
    // PRESENT_STATE CARD_PRESENT+CD_STABLE antes de ligar
    // a alimentacao do barramento (sdhci-brcmstb cfginit).
    movz    x0, #1024
    movk    x0, #272, lsl #16
    movk    x0, #16, lsl #32
    ldr     w1, [x0]
    movz    w2, #0
    movk    w2, #49152, lsl #16
    orr     w1, w1, w2
    str     w1, [x0]
    movz    x2, #33920
    movk    x2, #30, lsl #16
1:  ldr     w1, [x19, #0x24]        // PRESENT_STATE
    movz    w3, #0            // CARD_PRESENT|CD_STABLE
    movk    w3, #3, lsl #16
    and     w1, w1, w3
    cmp     w1, w3
    b.eq    2f
    subs    x2, x2, #1
    b.ne    1b
    b       wifi_probe_none         // sem CD: WL_ON/mux?
2:
.endif
    mov     w1, #0xF00              // CONTROL0: power 3.3V, 1-bit
    str     w1, [x19, #0x28]
.if PIOS_BOARD_ASM == 3
    mov     w0, #64                 // ~325 kHz (base 41,67M)
.else
    mov     w0, #250                // <=400 kHz (base ~200M)
.endif
    bl      wifi_set_clock_div
    cbnz    w0, wifi_probe_partial
    mov     x0, #10
    bl      delay_ms
    // CMD0 + CMD5 (IO_SEND_OP_COND)
    mov     w0, #0
    mov     w1, #0
    mov     w2, #0
    mov     w3, #0
    mov     w4, #0
    bl      wifi_sdio_cmd
    mov     w19, #100               // tentativas CMD5
wifi_cmd5_loop:
    mov     w0, #5
    movz    w1, #32768         // janela de tensao 2.7-3.6V
    movk    w1, #255, lsl #16
    mov     w2, #2
    mov     w3, #0
    mov     w4, #0                  // R4: sem check CRC/indice
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_probe_none
    adrp    x0, wifi_resp
    add     x0, x0, :lo12:wifi_resp
    ldr     w20, [x0]               // OCR R4
    tst     w20, #0x80000000        // ready?
    b.ne    wifi_cmd5_ready
    mov     x0, #10
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    wifi_cmd5_loop
    b       wifi_probe_none
wifi_cmd5_ready:
    adrp    x0, wifi_ocr
    add     x0, x0, :lo12:wifi_ocr
    str     w20, [x0]
    lsr     w0, w20, #28
    and     w0, w0, #7              // numero de funcoes IO
    adrp    x1, wifi_funcs
    add     x1, x1, :lo12:wifi_funcs
    str     w0, [x1]
    cbz     w0, wifi_probe_none
    // CMD3 RCA + CMD7 selecionar
    mov     w0, #3
    mov     w1, #0
    mov     w2, #2
    mov     w3, #0
    mov     w4, #1
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_probe_partial
    adrp    x0, wifi_resp
    add     x0, x0, :lo12:wifi_resp
    ldr     w0, [x0]
    lsr     w0, w0, #16
    adrp    x1, wifi_rca
    add     x1, x1, :lo12:wifi_rca
    str     w0, [x1]
    lsl     w1, w0, #16
    mov     w0, #7
    mov     w2, #3                  // R1b (busy)
    mov     w3, #0
    mov     w4, #1
    bl      wifi_sdio_cmd
    cbnz    w0, wifi_probe_partial
    // relogio de dados conservador (~20-25 MHz; PIO sem DMA)
.if PIOS_BOARD_ASM == 3
    mov     w0, #1                  // 41,67M/2 = ~20,8 MHz
.elseif PIOS_BOARD_ASM == 4
    mov     w0, #5                  // base Pi4 [HW]: ~20 MHz
.else
    mov     w0, #4                  // 200M/8 = 25 MHz
.endif
    bl      wifi_set_clock_div
    // CCCR: enable funcao 1 e 2 (registo 0x02), esperar ready
    mov     w0, #0
    mov     w1, #0
    mov     w2, #2
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, wifi_probe_partial
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w3, [x0]
    orr     w3, w3, #0x06           // IOE1 | IOE2
    mov     w0, #1
    mov     w1, #0
    mov     w2, #2
    bl      wifi_cmd52
    cbnz    w0, wifi_probe_partial
    mov     w19, #200
1:  mov     w0, #0
    mov     w1, #0
    mov     w2, #3                  // IO ready
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, wifi_probe_partial
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w0, [x0]
    and     w0, w0, #0x06
    cmp     w0, #0x06
    b.eq    2f
    mov     x0, #5
    bl      delay_ms
    subs    w19, w19, #1
    b.ne    1b
    // funcoes nao prontas: continuar na mesma p/ CIS
2:  // Largura 4-bit: CCCR 0x07 bits1-0 = 2, host DWIDTH
    mov     w0, #0
    mov     w1, #0
    mov     w2, #7
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, 3f
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w3, [x0]
    bic     w3, w3, #3
    orr     w3, w3, #2
    mov     w0, #1
    mov     w1, #0
    mov     w2, #7
    bl      wifi_cmd52
    cbnz    w0, 3f
    movz    x0, #0
    movk    x0, #272, lsl #16
    movk    x0, #16, lsl #32
    ldr     w1, [x0, #0x28]
    orr     w1, w1, #2              // DWIDTH 4-bit
    str     w1, [x0, #0x28]
    mov     w0, #1
    adrp    x1, wifi_bus4
    add     x1, x1, :lo12:wifi_bus4
    str     w0, [x1]
3:  // Block size 512 nas funcoes 1 e 2 (FBR 0x110/0x210)
    mov     w0, #1
    mov     w1, #0
    mov     w2, #0x110
    mov     w3, #0                  // 512 = 0x0200 little-endian
    bl      wifi_cmd52
    mov     w0, #1
    mov     w1, #0
    mov     w2, #0x111
    mov     w3, #2
    bl      wifi_cmd52
    mov     w0, #1
    mov     w1, #0
    mov     w2, #0x210
    mov     w3, #0
    bl      wifi_cmd52
    mov     w0, #1
    mov     w1, #0
    mov     w2, #0x211
    mov     w3, #2
    bl      wifi_cmd52
    // CIS: ponteiro em CCCR 0x09..0x0B
    mov     w20, #0                 // endereco CIS
    mov     w21, #0                 // deslocamento
1:  mov     w0, #0
    mov     w1, #0
    add     w2, w21, #9
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, wifi_probe_partial
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w0, [x0]
    lsl     w1, w21, #3
    lsl     w0, w0, w1
    orr     w20, w20, w0
    add     w21, w21, #1
    cmp     w21, #3
    b.lt    1b
    adrp    x0, wifi_cis_addr
    add     x0, x0, :lo12:wifi_cis_addr
    str     w20, [x0]
    bl      wifi_read_cis           // w20 = endereco CIS
    // Chip ID via backplane (chipcommon 0x18000000), nao fatal
    movz    x0, #0
    movk    x0, #6144, lsl #16
    bl      wifi_bp_read32
    cbnz    w0, 4f
    adrp    x0, wifi_bp_val
    add     x0, x0, :lo12:wifi_bp_val
    ldr     w0, [x0]
    and     w0, w0, #0xFFFF
    adrp    x1, wifi_chip_id
    add     x1, x1, :lo12:wifi_chip_id
    str     w0, [x1]
4:  mov     w0, #1
    adrp    x1, wifi_present
    add     x1, x1, :lo12:wifi_present
    str     w0, [x1]
    mov     w0, #0
    b       wifi_probe_ret
wifi_probe_none:
    mov     w0, #1
    b       wifi_probe_ret
wifi_probe_partial:
    mov     w0, #2
wifi_probe_ret:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wifi_read_cis: w20=endereco CIS; percorre tuplos via CMD52
// (funcao 0), guarda MANFID (0x20) em wifi_vendor/wifi_device.
// Limite de 512 bytes lidos. Erros sao ignorados (best effort).
wifi_read_cis:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // bytes percorridos
wifi_cis_loop:
    cmp     w19, #512
    b.ge    wifi_cis_done
    add     w2, w20, w19
    mov     w0, #0
    mov     w1, #0
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, wifi_cis_done
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w21, [x0]               // codigo do tuplo
    cmp     w21, #0xFF
    b.eq    wifi_cis_done
    add     w19, w19, #1
    cbz     w21, wifi_cis_loop      // tuplo nulo
    add     w2, w20, w19
    mov     w0, #0
    mov     w1, #0
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, wifi_cis_done
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w0, [x0]                // comprimento (link)
    str     w0, [sp, #40]
    add     w19, w19, #1
    cmp     w21, #0x20              // CISTPL_MANFID
    b.ne    wifi_cis_skip
    cmp     w0, #4
    b.lt    wifi_cis_skip
    // vendor (2 bytes LE) + device (2 bytes LE)
    mov     w21, #0                 // i
1:  add     w2, w20, w19
    add     w2, w2, w21
    mov     w0, #0
    mov     w1, #0
    mov     w3, #0
    bl      wifi_cmd52
    cbnz    w0, wifi_cis_done
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w0, [x0]
    adrp    x1, wifi_cis_buf
    add     x1, x1, :lo12:wifi_cis_buf
    strb    w0, [x1, x21]
    add     w21, w21, #1
    cmp     w21, #4
    b.lt    1b
    adrp    x0, wifi_cis_buf
    add     x0, x0, :lo12:wifi_cis_buf
    ldrh    w1, [x0]
    adrp    x2, wifi_vendor
    add     x2, x2, :lo12:wifi_vendor
    str     w1, [x2]
    ldrh    w1, [x0, #2]
    adrp    x2, wifi_device
    add     x2, x2, :lo12:wifi_device
    str     w1, [x2]
wifi_cis_skip:
    ldr     w0, [sp, #40]
    add     w19, w19, w0
    b       wifi_cis_loop
wifi_cis_done:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// Integracao Wi-Fi v0.12 (frente F): adaptador SDIO p/ as ops
// do driver (wifi.S), firmware de /Sistema/Firmware, scan e
// join assincronos (wifi_tick via net_poll/barra superior),
// supplicant do anfitriao WPA2 sem idsup (wifi_wpa.S:
// PMK/PTK/MIC/GTK), TX/RX na pilha IP, um meio de cada vez,
// DHCP/estatico do Wi-Fi e auto-ligar apos login.
//
// Politica de seguranca por firmware (firmware/WIFI.md):
//  43430 (Pi 3B, idsup): WPA2/misto pelo supplicant do
//    firmware; WPA3 so com o .bin especifico da placa
//    (extsae+mfp) -- tentativa SAE offload do firmware.
//  43455/43456 (sem idsup, extsae+mfp): WPA2/misto com
//    handshake de 4 vias no anfitriao (sup_wpa=0, EAPOL
//    0x888e interceptado, chaves TK/GTK via iovar wsec_key
//    [HW layout por confirmar]); WPA3-only: tentativa SAE
//    offload do firmware (sup_wpa=1+sae_password) -- se o
//    firmware exigir SAE externo (extsae) com transporte de
//    quadros de autenticacao do anfitriao, isso ainda NAO
//    esta implementado/provado e a ligacao falha com erro
//    dito, nunca fingida. Misto liga como WPA2 (AKM PSK).
// Senha: copia propria apagada apos derivar PMK/entregar ao
// firmware; PMK/PTK apagados ao desligar/falhar. A senha
// guardada continua cifrada (settings.S) e so decifra apos
// login (chave da conta), logo auto-ligar e apos login.
// ------------------------------------------------------------

// ---- ops do driver: cmd52/cmd53/delay/now/rx_cb ----
wifi_op_cmd52:                      // x0=rw x1=func x2=addr
    stp     x19, x20, [sp, #-32]!   // x3=dado x4=ptr byte
    str     x30, [sp, #16]
    mov     x19, x4
    mov     w0, w0
    mov     w1, w1
    mov     w2, w2
    mov     w3, w3
    bl      wifi_cmd52
    cbnz    w0, 1f
    cbz     x19, 1f
    adrp    x0, wifi_cmd52_data
    add     x0, x0, :lo12:wifi_cmd52_data
    ldr     w0, [x0]
    strb    w0, [x19]
    mov     w0, #0
1:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

wifi_op_cmd53:                      // x0=rw x1=func x2=addr
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]  // x3=buf x4=len x5=inc
    str     x30, [sp, #48]
    mov     w19, w0
    mov     w20, w1
    mov     w21, w2
    mov     x22, x3
    mov     x23, x4
    mov     w24, w5
    cbz     x23, wifi_op53_ok
1:  mov     x4, x23
    cmp     x4, #512
    b.le    2f
    mov     x4, #512                // partir em CMD53 <=512
2:  mov     w0, w19
    mov     w1, w20
    mov     w2, w21
    mov     x3, x22
    mov     w5, w24
    str     x4, [sp, #56]
    bl      wifi_cmd53
    cbnz    w0, wifi_op53_ret
    ldr     x4, [sp, #56]
    add     x22, x22, x4
    sub     x23, x23, x4
    cbz     w24, 3f
    add     w21, w21, w4            // endereco incrementa
3:  cbnz    x23, 1b
wifi_op53_ok:
    mov     w0, #0
wifi_op53_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

wifi_ops_table:
    .quad wifi_op_cmd52, wifi_op_cmd53, delay_ms, net_now_ms
    .quad wifi_rx_cb

// wifi_set_status: x0=str -> wifi_status_str (UI) copia
wifi_set_status:
    adrp    x1, wifi_status_str
    add     x1, x1, :lo12:wifi_status_str
    mov     x2, #0
1:  cmp     x2, #95
    b.ge    2f
    ldrb    w3, [x0, x2]
    strb    w3, [x1, x2]
    cbz     w3, 3f
    add     x2, x2, #1
    b       1b
2:  strb    wzr, [x1, x2]
3:  ret

// wifi_wipe: x0=ptr x1=len (segredos na RAM)
wifi_wipe:
    cbz     x1, 2f
    mov     x2, #0
1:  strb    wzr, [x0, x2]
    add     x2, x2, #1
    cmp     x2, x1
    b.lt    1b
2:  ret

wifi_wipe_secrets:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_pass_copy
    add     x0, x0, :lo12:wifi_pass_copy
    mov     x1, #64
    bl      wifi_wipe
    adrp    x0, wifi_pmk
    add     x0, x0, :lo12:wifi_pmk
    mov     x1, #32
    bl      wifi_wipe
    adrp    x0, wifi_ptk
    add     x0, x0, :lo12:wifi_ptk
    mov     x1, #64
    bl      wifi_wipe
    adrp    x0, wifi_pass_len
    add     x0, x0, :lo12:wifi_pass_len
    str     wzr, [x0]
    adrp    x0, wifi_eapol_state
    add     x0, x0, :lo12:wifi_eapol_state
    str     wzr, [x0]
    ldp     x19, x30, [sp], #16
    ret

// ---- firmware de /Sistema/Firmware ----
// Conjunto (set) de 64B: +0 familia u32, +4 especifico u32,
// +8 bin ptr, +16 bin len, +24 txt ptr, +32 txt len,
// +40 clm ptr, +48 clm len, +56 prefixo ptr.
wifi_fw_prefixes:
.if PIOS_BOARD_ASM == 3
    .word 43430, 1
    .quad str_fw_43430_pi3
    .word 43455, 1
    .quad str_fw_43455_pi3p
    .word 43430, 0
    .quad str_fw_43430_gen
    .word 43455, 0
    .quad str_fw_43455_gen
    .word 0, 0
    .quad 0
.elseif PIOS_BOARD_ASM == 4
    .word 43455, 1
    .quad str_fw_43455_pi4
    .word 43456, 1
    .quad str_fw_43456_pi400
    .word 43456, 1
    .quad str_fw_43456_cm4
    .word 43455, 0
    .quad str_fw_43455_gen
    .word 43456, 0
    .quad str_fw_43456_gen
    .word 0, 0
    .quad 0
.else
    .word 43455, 1
    .quad str_fw_43455_pi5
    .word 43455, 0
    .quad str_fw_43455_gen
    .word 0, 0
    .quad 0
.endif

// wifi_fw_path: x0=prefixo x1=extensao -> wifi_path_buf
wifi_fw_path:
    adrp    x2, wifi_path_buf
    add     x2, x2, :lo12:wifi_path_buf
    adrp    x3, str_fw_dir
    add     x3, x3, :lo12:str_fw_dir
    mov     x4, #0
1:  ldrb    w5, [x3, x4]
    cbz     w5, 2f
    strb    w5, [x2, x4]
    add     x4, x4, #1
    b       1b
2:  mov     x5, #0
1:  ldrb    w6, [x0, x5]
    cbz     w6, 2f
    strb    w6, [x2, x4]
    add     x4, x4, #1
    add     x5, x5, #1
    cmp     x4, #200
    b.lt    1b
2:  mov     x5, #0
1:  ldrb    w6, [x1, x5]
    strb    w6, [x2, x4]
    cbz     w6, 2f
    add     x4, x4, #1
    add     x5, x5, #1
    cmp     x4, #220
    b.lt    1b
    strb    wzr, [x2, x4]
2:  adrp    x0, wifi_path_buf
    add     x0, x0, :lo12:wifi_path_buf
    ret

// wifi_fw_read: x0=prefixo x1=ext x2=min x3=max
// -> x0=ptr kmalloc (ou 0) x1=len. Le via fs_stat_path
// (tamanho dirent+256) + fs_read_at; nao trunca em silencio.
wifi_fw_read:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x21, x2
    mov     x22, x3
    bl      wifi_fw_path
    mov     x19, x0
    adrp    x1, wifi_dirent
    add     x1, x1, :lo12:wifi_dirent
    bl      fs_stat_path
    cbnz    w0, wifi_fw_read_fail
    adrp    x0, wifi_dirent
    add     x0, x0, :lo12:wifi_dirent
    ldr     w1, [x0, #268]          // tipo: 0 arquivo
    cbnz    w1, wifi_fw_read_fail
    ldr     x20, [x0, #256]         // tamanho u64
    cmp     x20, x21
    b.lt    wifi_fw_read_fail
    cmp     x20, x22
    b.gt    wifi_fw_read_fail
    add     x0, x20, #64            // folga CMD53 palavra
    bl      kmalloc
    cbz     x0, wifi_fw_read_fail
    mov     x23, x0
    mov     x0, x19
    mov     x1, x23
    mov     w2, w20
    mov     w3, #0
    bl      fs_read_at
    cmp     x0, x20
    b.ne    wifi_fw_read_free
    mov     x0, x23
    mov     x1, x20
    b       wifi_fw_read_ret
wifi_fw_read_free:
    mov     x0, x23
    bl      kfree
wifi_fw_read_fail:
    mov     x0, #0
    mov     x1, #0
wifi_fw_read_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

wifi_fw_free_sets:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, #0                 // set i
1:  cmp     w19, #5
    b.ge    9f
    mov     x0, #64
    mul     x0, x0, x19
    adrp    x20, wifi_fw_sets
    add     x20, x20, :lo12:wifi_fw_sets
    add     x20, x20, x0
    mov     w21, #8                 // campos ptr 8,24,40
2:  cmp     w21, #48
    b.gt    3f
    ldr     x0, [x20, x21]
    cbz     x0, 4f
    // apagar conteudo (NVRAM tem MAC; bin/clm publicos)
    ldr     x1, [x20, x21]
    add     x1, x1, #8
    ldr     x1, [x20, x1]
    str     x0, [sp, #40]
    bl      wifi_wipe
    ldr     x0, [sp, #40]
    bl      kfree
    str     xzr, [x20, x21]
4:  add     w21, w21, #16
    b       2b
3:  add     w19, w19, #1
    b       1b
9:  ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wifi_fw_preload: carregar trios candidatos p/ RAM ANTES
// da enumeracao SDIO (no Pi 3 ela tira o microSD do
// Arasan; com SDHOST o cartao continua, mas pre-carregar
// e inofensivo e necessario sem SDHOST).
wifi_fw_preload:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    bl      wifi_fw_free_sets
    adrp    x19, wifi_fw_prefixes
    add     x19, x19, :lo12:wifi_fw_prefixes
    mov     w20, #0                 // set i
wifi_pre_loop:
    ldr     w0, [x19]
    cbz     w0, wifi_pre_done
    cmp     w20, #5
    b.ge    wifi_pre_done
    mov     x0, #64
    mul     x0, x0, x20
    adrp    x21, wifi_fw_sets
    add     x21, x21, :lo12:wifi_fw_sets
    add     x21, x21, x0            // set
    mov     x0, x21
    mov     w1, #0
    mov     x2, #64
    bl      net_memset
    ldr     w0, [x19]
    str     w0, [x21]
    ldr     w0, [x19, #4]
    str     w0, [x21, #4]
    ldr     x22, [x19, #8]          // prefixo
    str     x22, [x21, #56]
    // .bin 100KB..1MB
    mov     x0, x22
    adrp    x1, str_fw_ext_bin
    add     x1, x1, :lo12:str_fw_ext_bin
    movz    x2, #34464
    movk    x2, #1, lsl #16
    movz    x3, #0
    movk    x3, #16, lsl #16
    bl      wifi_fw_read
    str     x0, [x21, #8]
    str     x1, [x21, #16]
    cbz     x0, wifi_pre_next       // sem bin: set invalido
    // .txt (NVRAM) 100..8192
    mov     x0, x22
    adrp    x1, str_fw_ext_txt
    add     x1, x1, :lo12:str_fw_ext_txt
    mov     x2, #100
    mov     x3, #8192
    bl      wifi_fw_read
    str     x0, [x21, #24]
    str     x1, [x21, #32]
    cbz     x0, wifi_pre_next
    // .clm_blob 100..65536 (opcional mas esperado)
    mov     x0, x22
    adrp    x1, str_fw_ext_clm
    add     x1, x1, :lo12:str_fw_ext_clm
    mov     x2, #100
    mov     x3, #65536
    bl      wifi_fw_read
    str     x0, [x21, #40]
    str     x1, [x21, #48]
wifi_pre_next:
    add     x19, x19, #16
    add     w20, w20, #1
    b       wifi_pre_loop
wifi_pre_done:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// wifi_mac_is_placeholder: x0=mac -> w0=1 se placeholder
// conhecido da NVRAM (nunca apresentar como MAC da placa)
wifi_mac_is_placeholder:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    adrp    x1, wifi_mac_ph1
    add     x1, x1, :lo12:wifi_mac_ph1
    mov     x2, #6
    mov     x0, x19
    bl      net_mem_eq
    cbnz    w0, 1f
    mov     x0, x19
    adrp    x1, wifi_mac_ph2
    add     x1, x1, :lo12:wifi_mac_ph2
    mov     x2, #6
    bl      net_mem_eq
1:  ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// wifi_derive_mac: MAC unico da placa p/ wifi_mac.
// 1) mailbox GET_MAC (MAC do Pi) +1 no ultimo octeto
//    (enderecos consecutivos eth/wifi da placa);
// 2) mailbox serial -> 02:50:69:xx:xx:xx;
// 3) entropia local administrado (nao estavel, dito).
wifi_derive_mac:
    stp     x19, x20, [sp, #-48]!
    str     x30, [sp, #32]
    // guardar net_mac (net_mbox_get_mac escreve la)
    adrp    x0, wifi_tmp_mac
    add     x0, x0, :lo12:wifi_tmp_mac
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    ldr     w2, [x1]
    str     w2, [x0]
    ldrh    w2, [x1, #4]
    strh    w2, [x0, #4]
    bl      net_mbox_get_mac
    cbnz    w0, wifi_mac_serial
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    bl      net_mac_valid
    cbz     w0, wifi_mac_serial
    adrp    x0, wifi_mac
    add     x0, x0, :lo12:wifi_mac
    adrp    x1, net_mac
    add     x1, x1, :lo12:net_mac
    mov     x2, #6
    bl      net_memcpy
    adrp    x0, wifi_mac
    add     x0, x0, :lo12:wifi_mac
    ldrb    w1, [x0, #5]
    add     w1, w1, #1
    strb    w1, [x0, #5]
    b       wifi_mac_done
wifi_mac_serial:
    bl      net_mbox_get_serial     // -> w0 ok, serial em x1?
    cbnz    w0, wifi_mac_entropy
    adrp    x0, wifi_serial_val
    add     x0, x0, :lo12:wifi_serial_val
    ldr     x19, [x0]
    adrp    x0, wifi_mac
    add     x0, x0, :lo12:wifi_mac
    mov     w1, #0x02
    strb    w1, [x0]
    mov     w1, #'P'
    strb    w1, [x0, #1]
    mov     w1, #'i'
    strb    w1, [x0, #2]
    lsr     x1, x19, #16
    strb    w1, [x0, #3]
    lsr     x1, x19, #8
    strb    w1, [x0, #4]
    strb    w19, [x0, #5]
    b       wifi_mac_done
wifi_mac_entropy:
    adrp    x0, wifi_mac
    add     x0, x0, :lo12:wifi_mac
    mov     w1, #0x02
    strb    w1, [x0]
    mov     w1, #'P'
    strb    w1, [x0, #1]
    mov     w1, #'i'
    strb    w1, [x0, #2]
    add     x0, x0, #3
    mov     w1, #3
    bl      entropy_fill
wifi_mac_done:
    // repor net_mac
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    adrp    x1, wifi_tmp_mac
    add     x1, x1, :lo12:wifi_tmp_mac
    ldr     w2, [x1]
    str     w2, [x0]
    ldrh    w2, [x1, #4]
    strh    w2, [x0, #4]
    ldr     x30, [sp, #32]
    ldp     x19, x20, [sp], #48
    ret

// net_mbox_get_serial: tag 0x00010004 -> wifi_serial_val
net_mbox_get_serial:
    stp     x19, x30, [sp, #-16]!
    adrp    x2, net_mbox_mac_msg
    add     x2, x2, :lo12:net_mbox_mac_msg
    mov     w3, #32
    str     w3, [x2]
    str     wzr, [x2, #4]
    movz    w3, #4
    movk    w3, #1, lsl #16
    str     w3, [x2, #8]
    mov     w3, #8
    str     w3, [x2, #12]
    str     wzr, [x2, #16]
    str     wzr, [x2, #20]
    str     wzr, [x2, #24]
    str     wzr, [x2, #28]
    mov     x0, x2
    bl      net_mbox_call
    cbnz    w0, 1f
    adrp    x2, net_mbox_mac_msg
    add     x2, x2, :lo12:net_mbox_mac_msg
    ldr     x0, [x2, #20]
    adrp    x1, wifi_serial_val
    add     x1, x1, :lo12:wifi_serial_val
    str     x0, [x1]
    cbz     x0, 1f
    mov     w0, #0
    b       2f
1:  mov     w0, #1
2:  ldp     x19, x30, [sp], #16
    ret

// wifi_nvram_patch_mac: x0=txt x1=len. Substituir valor de
// macaddr=/il0macaddr= pelo wifi_mac (hex minusculo).
wifi_nvram_patch_mac:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    mov     x19, x0
    mov     x20, x1
    mov     w21, #0                 // 0 macaddr, 1 il0macaddr
wifi_nv_key:
    cmp     w21, #2
    b.ge    wifi_nv_done
    adrp    x22, str_nv_macaddr
    add     x22, x22, :lo12:str_nv_macaddr
    cbz     w21, 1f
    adrp    x22, str_nv_il0macaddr
    add     x22, x22, :lo12:str_nv_il0macaddr
1:  // procurar chave no inicio de linha
    mov     x23, #0                 // pos
wifi_nv_scan:
    cmp     x23, x20
    b.ge    wifi_nv_next
    cbz     x23, 2f
    sub     x0, x23, #1
    ldrb    w0, [x19, x0]
    cmp     w0, #10
    b.ne    wifi_nv_adv
2:  mov     x24, #0                 // k
1:  ldrb    w0, [x22, x24]
    cbz     w0, wifi_nv_found
    add     x1, x23, x24
    cmp     x1, x20
    b.ge    wifi_nv_next
    ldrb    w1, [x19, x1]
    cmp     w0, w1
    b.ne    wifi_nv_adv
    add     x24, x24, #1
    b       1b
wifi_nv_adv:
    add     x23, x23, #1
    b       wifi_nv_scan
wifi_nv_found:
    add     x23, x23, x24           // pos apos '='
    mov     w24, #0                 // octeto
1:  cmp     w24, #6
    b.ge    wifi_nv_next
    add     x0, x23, #2
    cmp     x0, x20
    b.gt    wifi_nv_next
    adrp    x0, wifi_mac
    add     x0, x0, :lo12:wifi_mac
    ldrb    w0, [x0, x24]
    lsr     w1, w0, #4
    bl      wifi_hex_digit
    strb    w1, [x19, x23]
    and     w1, w0, #15
    bl      wifi_hex_digit
    add     x0, x23, #1
    strb    w1, [x19, x0]
    add     x23, x23, #2
    cmp     w24, #5
    b.ge    2f
    cmp     x23, x20
    b.ge    wifi_nv_next
    mov     w0, #':'
    strb    w0, [x19, x23]
    add     x23, x23, #1
2:  add     w24, w24, #1
    b       1b
wifi_nv_next:
    add     w21, w21, #1
    b       wifi_nv_key
wifi_nv_done:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

wifi_hex_digit:                     // w1=nibble -> w1=hex
    cmp     w1, #10
    b.lt    1f
    add     w1, w1, #('a' - 10)
    ret
1:  add     w1, w1, #'0'
    ret

// wifi_ensure_driver -> w0=0 driver pronto (firmware
// carregado, MAC unico, pais PT, up), 1 erro (status dito).
// Bloqueante na primeira vez (upload firmware); depois
// devolve logo. Chamado de scan/ligar/auto/shell.
wifi_ensure_driver:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, wifi_driver_present
    add     x0, x0, :lo12:wifi_driver_present
    ldr     w0, [x0]
    cbnz    w0, wifi_ensure_ok
    adrp    x0, hal_board_mismatch
    add     x0, x0, :lo12:hal_board_mismatch
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, str_wifi_err_board
    add     x0, x0, :lo12:str_wifi_err_board
    bl      wifi_set_status
    mov     w0, #1
    b       wifi_ensure_ret
1:  adrp    x0, str_wifi_loading
    add     x0, x0, :lo12:str_wifi_loading
    bl      wifi_set_status
    bl      wifi_fw_preload
    // sem nenhum trio .bin+.txt: nao tocar no hardware
    mov     w19, #0
1:  cmp     w19, #5
    b.ge    2f
    mov     x0, #64
    mul     x0, x0, x19
    adrp    x1, wifi_fw_sets
    add     x1, x1, :lo12:wifi_fw_sets
    add     x1, x1, x0
    ldr     x0, [x1, #8]
    cbz     x0, 3f
    ldr     x0, [x1, #24]
    cbnz    x0, 4f
3:  add     w19, w19, #1
    b       1b
2:  adrp    x0, str_wifi_err_fw
    add     x0, x0, :lo12:str_wifi_err_fw
    bl      wifi_set_status
    bl      wifi_fw_free_sets
    mov     w0, #1
    b       wifi_ensure_ret
4:  bl      wifi_probe
    cbz     w0, 1f
    adrp    x0, str_wifi_err_probe
    add     x0, x0, :lo12:str_wifi_err_probe
    bl      wifi_set_status
    bl      wifi_fw_free_sets
    mov     w0, #1
    b       wifi_ensure_ret
1:  bl      wifi_drv_clear
    adrp    x0, wifi_ops_table
    add     x0, x0, :lo12:wifi_ops_table
    bl      wifi_drv_set_ops
    bl      wifi_drv_probe_chip
    cbz     w0, 1f
    adrp    x0, str_wifi_err_chip
    add     x0, x0, :lo12:str_wifi_err_chip
    bl      wifi_set_status
    bl      wifi_fw_free_sets
    mov     w0, #1
    b       wifi_ensure_ret
1:  // escolher trio pela familia do chip (especifico 1o)
    adrp    x0, wifi_drv_chip_family
    add     x0, x0, :lo12:wifi_drv_chip_family
    ldr     w19, [x0]               // familia
    mov     x20, #0                 // set escolhido
    mov     w21, #0
1:  cmp     w21, #5
    b.ge    2f
    mov     x0, #64
    mul     x0, x0, x21
    adrp    x22, wifi_fw_sets
    add     x22, x22, :lo12:wifi_fw_sets
    add     x22, x22, x0
    ldr     w0, [x22]
    cmp     w0, w19
    b.ne    3f
    ldr     x0, [x22, #8]
    cbz     x0, 3f
    ldr     x0, [x22, #24]
    cbz     x0, 3f
    mov     x20, x22
    b       2f
3:  add     w21, w21, #1
    b       1b
2:  cbnz    x20, 1f
    adrp    x0, str_wifi_err_fw
    add     x0, x0, :lo12:str_wifi_err_fw
    bl      wifi_set_status
    bl      wifi_fw_free_sets
    mov     w0, #1
    b       wifi_ensure_ret
1:  ldr     w0, [x20, #4]
    adrp    x1, wifi_fw_specific
    add     x1, x1, :lo12:wifi_fw_specific
    str     w0, [x1]
    // idsup/extsae conforme firmware/WIFI.md
    movz    w0, #43430
    cmp     w19, w0
    b.ne    2f
    mov     w0, #1                  // 43430 tem idsup
    adrp    x1, wifi_fw_idsup
    add     x1, x1, :lo12:wifi_fw_idsup
    str     w0, [x1]
    adrp    x0, wifi_fw_specific
    add     x0, x0, :lo12:wifi_fw_specific
    ldr     w0, [x0]
    adrp    x1, wifi_fw_extsae
    add     x1, x1, :lo12:wifi_fw_extsae     // extsae so no especifico
    str     w0, [x1]
    b       3f
2:  adrp    x1, wifi_fw_idsup
    add     x1, x1, :lo12:wifi_fw_idsup      // 43455/43456 sem idsup
    str     wzr, [x1]
    mov     w0, #1                  // extsae+mfp
    adrp    x1, wifi_fw_extsae
    add     x1, x1, :lo12:wifi_fw_extsae
    str     w0, [x1]
3:  bl      wifi_derive_mac
    ldr     x0, [x20, #24]
    ldr     x1, [x20, #32]
    bl      wifi_nvram_patch_mac
    ldr     x0, [x20, #8]
    ldr     x1, [x20, #16]
    ldr     x2, [x20, #24]
    ldr     x3, [x20, #32]
    ldr     x4, [x20, #40]
    ldr     x5, [x20, #48]
    bl      wifi_drv_load_firmware
    mov     w21, w0
    bl      wifi_fw_free_sets
    cbz     w21, 1f
    adrp    x0, wifi_last_err_code
    add     x0, x0, :lo12:wifi_last_err_code
    str     w21, [x0]
    adrp    x0, str_wifi_err_fwload
    add     x0, x0, :lo12:str_wifi_err_fwload
    bl      wifi_set_status
    mov     w0, #1
    b       wifi_ensure_ret
1:  // pais PT (regulatorio/CLM); erro dito mas nao fatal
    adrp    x0, str_wifi_country
    add     x0, x0, :lo12:str_wifi_country
    bl      wifi_drv_set_country
    // MAC unico (nunca placeholder da NVRAM)
    adrp    x0, wifi_mac
    add     x0, x0, :lo12:wifi_mac
    bl      wifi_drv_set_mac
    cbz     w0, 1f
    adrp    x0, wifi_drv_mac
    add     x0, x0, :lo12:wifi_drv_mac
    bl      wifi_mac_is_placeholder
    cbz     w0, 1f
    adrp    x0, str_wifi_err_mac
    add     x0, x0, :lo12:str_wifi_err_mac
    bl      wifi_set_status
    mov     w0, #1
    b       wifi_ensure_ret
1:  bl      wifi_drv_up
    cbz     w0, 1f
    adrp    x0, str_wifi_err_up
    add     x0, x0, :lo12:str_wifi_err_up
    bl      wifi_set_status
    mov     w0, #1
    b       wifi_ensure_ret
1:  mov     w0, #1
    adrp    x1, wifi_driver_present
    add     x1, x1, :lo12:wifi_driver_present
    str     w0, [x1]
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    str     w0, [x1]                // pronto
    adrp    x0, str_wifi_ready
    add     x0, x0, :lo12:str_wifi_ready
    bl      wifi_set_status
wifi_ensure_ok:
    mov     w0, #0
wifi_ensure_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// ---- scan assincrono ----
// wifi_scan_request -> w0=0 arrancou (resultados chegam
// via wifi_tick p/ as tabelas wifi_scan_*), 1 erro.
wifi_scan_request:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    bl      wifi_ensure_driver
    cbnz    w0, wifi_scan_req_ret
    adrp    x0, wifi_state_int
    add     x0, x0, :lo12:wifi_state_int
    ldr     w0, [x0]
    cmp     w0, #2
    b.eq    wifi_scan_req_ok        // ja a procurar
    cmp     w0, #3
    b.eq    wifi_scan_req_busy
    cmp     w0, #4
    b.eq    wifi_scan_req_busy
    bl      wifi_drv_up
    cbnz    w0, wifi_scan_req_err
    adrp    x0, wifi_drv_scan_count
    add     x0, x0, :lo12:wifi_drv_scan_count
    str     wzr, [x0]
    adrp    x0, wifi_scan_done
    add     x0, x0, :lo12:wifi_scan_done
    str     wzr, [x0]
    // escan params (mesmo layout do wifi_drv_scan [HW])
    adrp    x19, wifi_escan_req
    add     x19, x19, :lo12:wifi_escan_req
    mov     x0, x19
    mov     w1, #0
    mov     x2, #80
    bl      net_memset
    mov     w1, #1
    str     w1, [x19]               // version
    strh    w1, [x19, #4]           // action START
    adrp    x0, wifi_scan_sync
    add     x0, x0, :lo12:wifi_scan_sync
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    strh    w1, [x19, #6]           // sync_id
    mov     w1, #0xFF
    mov     x2, #44
1:  strb    w1, [x19, x2]
    add     x2, x2, #1
    cmp     x2, #50
    b.lt    1b
    mov     w1, #2
    strb    w1, [x19, #50]          // bss_type any
    mov     w1, #-1
    str     w1, [x19, #52]
    str     w1, [x19, #56]
    str     w1, [x19, #60]
    str     w1, [x19, #64]
    mov     w0, #4                  // estado driver scanning
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]
    adrp    x0, str_iovar_escan
    add     x0, x0, :lo12:str_iovar_escan
    mov     x1, x19
    mov     x2, #80
    mov     x3, #2000
    bl      wifi_drv_iovar_set
    cbz     w0, 1f
    mov     w0, #3
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]
    b       wifi_scan_req_err
1:  bl      net_now_ms
    movz    x1, #12000
    add     x0, x0, x1
    adrp    x1, wifi_scan_deadline
    add     x1, x1, :lo12:wifi_scan_deadline
    str     x0, [x1]
    mov     w0, #2
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    str     w0, [x1]
    adrp    x0, str_wifi_scanning
    add     x0, x0, :lo12:str_wifi_scanning
    bl      wifi_set_status
wifi_scan_req_ok:
    mov     w0, #0
    b       wifi_scan_req_ret
wifi_scan_req_busy:
    adrp    x0, str_wifi_busy
    add     x0, x0, :lo12:str_wifi_busy
    bl      wifi_set_status
    mov     w0, #1
    b       wifi_scan_req_ret
wifi_scan_req_err:
    adrp    x0, str_wifi_err_scan
    add     x0, x0, :lo12:str_wifi_err_scan
    bl      wifi_set_status
    mov     w0, #1
wifi_scan_req_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wifi_scan_fill_tables: driver results -> tabelas UI
// (nome/sinal%/segura + BSSID/canal/auth), ordenado por
// sinal, sem SSID oculto. Publica wifi_scan_n no fim.
wifi_scan_fill_tables:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    adrp    x0, wifi_drv_scan_count
    add     x0, x0, :lo12:wifi_drv_scan_count
    ldr     w19, [x0]               // n driver
    cmp     w19, #32
    b.le    1f
    mov     w19, #32
1:  // bubble sort por RSSI desc (entradas 64B)
    mov     w20, #0                 // i
wifi_sort_i:
    cmp     w20, w19
    b.ge    wifi_sort_done
    mov     w21, #0                 // j
wifi_sort_j:
    add     w0, w21, #1
    cmp     w0, w19
    b.ge    wifi_sort_next
    mov     x0, #64
    mul     x0, x0, x21
    adrp    x22, wifi_drv_scan_results
    add     x22, x22, :lo12:wifi_drv_scan_results
    add     x22, x22, x0            // a
    add     x23, x22, #64           // b
    ldrsh   w0, [x22, #40]
    ldrsh   w1, [x23, #40]
    cmp     w0, w1
    b.ge    wifi_sort_no_swap
    mov     x0, x22
    adrp    x1, wifi_scan_tmp
    add     x1, x1, :lo12:wifi_scan_tmp
    mov     x2, #64
    bl      net_memcpy2             // tmp=a (dst,src) ver abaixo
    mov     x0, x23
    mov     x1, x22
    mov     x2, #64
    bl      net_memcpy2
    adrp    x0, wifi_scan_tmp
    add     x0, x0, :lo12:wifi_scan_tmp
    mov     x1, x23
    mov     x2, #64
    bl      net_memcpy2
wifi_sort_no_swap:
    add     w21, w21, #1
    b       wifi_sort_j
wifi_sort_next:
    add     w20, w20, #1
    b       wifi_sort_i
wifi_sort_done:
    mov     w20, #0                 // lidos
    mov     w21, #0                 // escritos UI
wifi_fill_loop:
    cmp     w20, w19
    b.ge    wifi_fill_done
    mov     x0, #64
    mul     x0, x0, x20
    adrp    x22, wifi_drv_scan_results
    add     x22, x22, :lo12:wifi_drv_scan_results
    add     x22, x22, x0
    ldrb    w0, [x22]
    cbz     w0, wifi_fill_next      // SSID oculto: saltar
    // nome 33B
    mov     w0, #33
    mul     w0, w0, w21
    adrp    x1, wifi_scan_names
    add     x1, x1, :lo12:wifi_scan_names
    add     x0, x1, w0, uxtw
    mov     x1, x22
    mov     x2, #33
    bl      net_memcpy
    // sinal %: clamp(2*(rssi+100),0,100)
    ldrsh   w0, [x22, #40]
    add     w0, w0, #100
    lsl     w0, w0, #1
    cmp     w0, #0
    b.ge    1f
    mov     w0, #0
1:  cmp     w0, #100
    b.le    1f
    mov     w0, #100
1:  adrp    x1, wifi_scan_signal
    add     x1, x1, :lo12:wifi_scan_signal
    strb    w0, [x1, x21]
    // auth/secure
    ldrb    w0, [x22, #39]
    adrp    x1, wifi_scan_auth
    add     x1, x1, :lo12:wifi_scan_auth
    strb    w0, [x1, x21]
    cmp     w0, #0
    cset    w0, ne
    adrp    x1, wifi_scan_secure
    add     x1, x1, :lo12:wifi_scan_secure
    strb    w0, [x1, x21]
    // BSSID 6B
    mov     w0, #6
    mul     w0, w0, w21
    adrp    x1, wifi_scan_bssid
    add     x1, x1, :lo12:wifi_scan_bssid
    add     x0, x1, w0, uxtw
    add     x1, x22, #33
    mov     x2, #6
    bl      net_memcpy
    // canal: chanspec bits baixos [HW encoding]
    ldrh    w0, [x22, #42]
    and     w0, w0, #0xFF
    adrp    x1, wifi_scan_chan
    add     x1, x1, :lo12:wifi_scan_chan
    strb    w0, [x1, x21]
    // akm/cipher masks p/ join
    ldr     w0, [x22, #48]
    adrp    x1, wifi_scan_akm
    add     x1, x1, :lo12:wifi_scan_akm
    str     w0, [x1, x21, lsl #2]
    ldr     w0, [x22, #52]
    adrp    x1, wifi_scan_cipher
    add     x1, x1, :lo12:wifi_scan_cipher
    str     w0, [x1, x21, lsl #2]
    add     w21, w21, #1
wifi_fill_next:
    add     w20, w20, #1
    b       wifi_fill_loop
wifi_fill_done:
    adrp    x0, wifi_scan_n
    add     x0, x0, :lo12:wifi_scan_n
    str     w21, [x0]
    adrp    x0, wifi_list_first
    add     x0, x0, :lo12:wifi_list_first
    str     wzr, [x0]
    mov     w0, w21
    ldr     x30, [sp, #64]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x19, x20, [sp], #80
    ret

// net_memcpy2: x0=src x1=dst x2=len (ordem p/ sort acima)
net_memcpy2:
    mov     x3, x0
    mov     x0, x1
    mov     x1, x3
    b       net_memcpy

// ---- join assincrono ----
// wifi_iovar_int: x0=nome w1=valor -> w0 erro driver
wifi_iovar_int:
    stp     x19, x30, [sp, #-32]!
    str     w1, [sp, #16]
    add     x1, sp, #16
    mov     x2, #4
    mov     x3, #2000
    bl      wifi_drv_iovar_set
    ldp     x19, x30, [sp], #32
    ret

// wifi_connect_request: x0=ssid x1=senha(ou 0) w2=auth
// (WIFI_SEC_*) x3=bssid(ou 0) w4=canal x5=akm_mask
// w6=cipher_mask -> w0=0 a ligar (wifi_tick conclui),
// 1 erro imediato (status dito). Copia ssid/senha; a
// copia da senha e apagada apos PMK/entrega ao firmware.
wifi_connect_request:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     x20, x1
    mov     w21, w2
    mov     x22, x3
    mov     w23, w4
    mov     w24, w5
    mov     w25, w6
    cbz     x19, wifi_conn_einval
    cmp     w21, #1
    b.eq    wifi_conn_esec          // WEP nao suportado
    cmp     w21, #5
    b.ge    wifi_conn_esec          // enterprise/outro
    bl      wifi_ensure_driver
    cbnz    w0, wifi_conn_ret1
    // ssid 1..32
    mov     x0, x19
    bl      net_strlen
    cbz     w0, wifi_conn_einval
    cmp     w0, #32
    b.gt    wifi_conn_einval
    str     w0, [sp, #72]           // ssid len
    adrp    x0, wifi_target_ssid
    add     x0, x0, :lo12:wifi_target_ssid
    mov     w1, #0
    mov     x2, #40
    bl      net_memset
    adrp    x0, wifi_target_ssid
    add     x0, x0, :lo12:wifi_target_ssid
    mov     x1, x19
    ldr     w2, [sp, #72]
    bl      net_memcpy
    adrp    x0, wifi_target_auth
    add     x0, x0, :lo12:wifi_target_auth
    str     w21, [x0]
    adrp    x0, wifi_target_chan
    add     x0, x0, :lo12:wifi_target_chan
    str     w23, [x0]
    adrp    x0, wifi_target_akm_mask
    add     x0, x0, :lo12:wifi_target_akm_mask
    str     w24, [x0]
    adrp    x0, wifi_target_cipher_mask
    add     x0, x0, :lo12:wifi_target_cipher_mask
    str     w25, [x0]
    adrp    x0, wifi_target_bssid
    add     x0, x0, :lo12:wifi_target_bssid
    mov     w1, #0
    mov     x2, #8
    bl      net_memset
    cbz     x22, 1f
    adrp    x0, wifi_target_bssid
    add     x0, x0, :lo12:wifi_target_bssid
    mov     x1, x22
    mov     x2, #6
    bl      net_memcpy
1:  // senha
    bl      wifi_wipe_secrets
    cmp     w21, #0
    b.eq    wifi_conn_start         // aberta: sem senha
    cbz     x20, wifi_conn_esec
    mov     x0, x20
    bl      net_strlen
    cmp     w0, #8
    b.lt    wifi_conn_esec
    cmp     w0, #63
    b.gt    wifi_conn_esec
    adrp    x1, wifi_pass_len
    add     x1, x1, :lo12:wifi_pass_len
    str     w0, [x1]
    adrp    x1, wifi_pass_copy
    add     x1, x1, :lo12:wifi_pass_copy
    mov     x2, x0
    mov     x0, x1
    mov     x1, x20
    bl      net_memcpy
wifi_conn_start:
    adrp    x0, wifi_user_off
    add     x0, x0, :lo12:wifi_user_off
    str     wzr, [x0]
    // desligar ligacao anterior (se houver)
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      wifi_link_down_local
1:  adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      wifi_drv_disconnect
1:  bl      wifi_drv_up
    cbnz    w0, wifi_conn_err
    // modo: 0 aberta, 1 supplicant firmware, 2 anfitriao
    mov     w26, #0
    cmp     w21, #0
    b.eq    wifi_conn_iovars
    cmp     w21, #3
    b.eq    wifi_conn_wpa3
    // WPA2/misto
    adrp    x0, wifi_fw_idsup
    add     x0, x0, :lo12:wifi_fw_idsup
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w26, #1                 // idsup: firmware
    b       wifi_conn_iovars
1:  mov     w26, #2                 // sem idsup: anfitriao
    b       wifi_conn_iovars
wifi_conn_wpa3:
    adrp    x0, wifi_fw_extsae
    add     x0, x0, :lo12:wifi_fw_extsae
    ldr     w0, [x0]
    cbz     w0, wifi_conn_noextsae
    mov     w26, #1                 // SAE offload (tentativa)
wifi_conn_iovars:
    adrp    x0, wifi_join_mode
    add     x0, x0, :lo12:wifi_join_mode
    str     w26, [x0]
    adrp    x0, str_iovar_infra
    add     x0, x0, :lo12:str_iovar_infra
    mov     w1, #1
    bl      wifi_iovar_int
    cbnz    w0, wifi_conn_err
    adrp    x0, str_iovar_auth
    add     x0, x0, :lo12:str_iovar_auth
    mov     w1, #0
    bl      wifi_iovar_int
    cbnz    w0, wifi_conn_err
    // wsec / wpa_auth / sup_wpa / mfp
    mov     w19, #0                 // wsec
    mov     w20, #0                 // wpa_auth
    cmp     w21, #0
    b.eq    1f
    mov     w19, #4                 // AES/CCMP
    cmp     w21, #3
    b.ne    2f
    movz    w20, #0           // SAE
    movk    w20, #4, lsl #16
    b       1f
2:  mov     w20, #0x80              // WPA2-PSK (misto idem)
1:  adrp    x0, str_iovar_wsec
    add     x0, x0, :lo12:str_iovar_wsec
    mov     w1, w19
    bl      wifi_iovar_int
    cbnz    w0, wifi_conn_err
    adrp    x0, str_iovar_wpa_auth
    add     x0, x0, :lo12:str_iovar_wpa_auth
    mov     w1, w20
    bl      wifi_iovar_int
    cbnz    w0, wifi_conn_err
    adrp    x0, str_iovar_sup_wpa
    add     x0, x0, :lo12:str_iovar_sup_wpa
    cmp     w26, #1
    mov     w1, #0
    b.ne    1f
    mov     w1, #1
1:  bl      wifi_iovar_int
    cbnz    w0, wifi_conn_err
    adrp    x0, str_iovar_mfp
    add     x0, x0, :lo12:str_iovar_mfp
    mov     w1, #0
    cmp     w21, #3
    b.ne    1f
    mov     w1, #2                  // PMF obrigatorio WPA3
    b       2f
1:  cmp     w21, #4
    b.ne    2f
    mov     w1, #1                  // misto: PMF opcional
2:  bl      wifi_iovar_int
    cbnz    w0, wifi_conn_err
    // credencial conforme modo
    cmp     w26, #2
    b.eq    wifi_conn_host_pmk
    cmp     w26, #1
    b.ne    wifi_conn_ssid
    cmp     w21, #3
    b.eq    wifi_conn_sae_pass
    // wsec_pmk passphrase (idsup WPA2/misto)
    adrp    x19, wifi_cred_buf
    add     x19, x19, :lo12:wifi_cred_buf
    mov     x0, x19
    mov     w1, #0
    mov     x2, #68
    bl      net_memset
    adrp    x0, wifi_pass_len
    add     x0, x0, :lo12:wifi_pass_len
    ldr     w0, [x0]
    strh    w0, [x19]
    mov     w0, #1
    strh    w0, [x19, #2]           // flags passphrase [HW]
    add     x0, x19, #4
    adrp    x1, wifi_pass_copy
    add     x1, x1, :lo12:wifi_pass_copy
    adrp    x2, wifi_pass_len
    add     x2, x2, :lo12:wifi_pass_len
    ldr     w2, [x2]
    bl      net_memcpy
    adrp    x0, str_iovar_wsec_pmk
    add     x0, x0, :lo12:str_iovar_wsec_pmk
    mov     x1, x19
    mov     x2, #68
    mov     x3, #2000
    bl      wifi_drv_iovar_set
    mov     w19, w0
    adrp    x0, wifi_cred_buf
    add     x0, x0, :lo12:wifi_cred_buf
    mov     x1, #68
    bl      wifi_wipe
    cbnz    w19, wifi_conn_err
    cmp     w21, #4
    b.ne    wifi_conn_ssid
wifi_conn_sae_pass:
    // sae_password (WPA3 offload / misto idsup)
    adrp    x0, str_iovar_sae_password
    add     x0, x0, :lo12:str_iovar_sae_password
    adrp    x1, wifi_pass_copy
    add     x1, x1, :lo12:wifi_pass_copy
    adrp    x2, wifi_pass_len
    add     x2, x2, :lo12:wifi_pass_len
    ldr     w2, [x2]
    mov     x3, #2000
    bl      wifi_drv_iovar_set
    cbnz    w0, wifi_conn_err
    b       wifi_conn_ssid
wifi_conn_host_pmk:
    // PMK no anfitriao (wifi_wpa.S), senha apagada ja a seguir
    adrp    x0, wifi_pass_copy
    add     x0, x0, :lo12:wifi_pass_copy
    adrp    x1, wifi_pass_len
    add     x1, x1, :lo12:wifi_pass_len
    ldr     w1, [x1]
    adrp    x2, wifi_target_ssid
    add     x2, x2, :lo12:wifi_target_ssid
    ldr     w3, [sp, #72]
    adrp    x4, wifi_pmk
    add     x4, x4, :lo12:wifi_pmk
    bl      wifi_wpa2_pmk
    cbnz    w0, wifi_conn_err
    // AKM/cifra p/ EAPOL a partir do scan
    mov     w0, #2                  // PSK
    tst     w24, #(1 << 2)
    b.ne    1f
    tst     w24, #(1 << 6)
    b.eq    1f
    mov     w0, #6                  // PSK-SHA256
1:  adrp    x1, wifi_akm
    add     x1, x1, :lo12:wifi_akm
    str     w0, [x1]
    mov     w0, #4                  // CCMP
    tst     w25, #(1 << 4)
    b.ne    1f
    tst     w25, #(1 << 8)
    b.eq    2f
    mov     w0, #8                  // GCMP-128
    b       1f
2:  cbz     w25, 1f                 // sem info: assumir CCMP
    b       wifi_conn_cipher
1:  adrp    x1, wifi_cipher_type
    add     x1, x1, :lo12:wifi_cipher_type
    str     w0, [x1]
    mov     w0, #1
    adrp    x1, wifi_eapol_state
    add     x1, x1, :lo12:wifi_eapol_state
    str     w0, [x1]                // a espera da msg 1
wifi_conn_ssid:
    // apagar copia da senha (PMK/credencial ja entregues)
    adrp    x0, wifi_pass_copy
    add     x0, x0, :lo12:wifi_pass_copy
    mov     x1, #64
    bl      wifi_wipe
    adrp    x0, wifi_pass_len
    add     x0, x0, :lo12:wifi_pass_len
    str     wzr, [x0]
    // WLC_SET_SSID {len u32, ssid[32]}
    adrp    x19, wifi_cred_buf
    add     x19, x19, :lo12:wifi_cred_buf
    mov     x0, x19
    mov     w1, #0
    mov     x2, #36
    bl      net_memset
    ldr     w0, [sp, #72]
    str     w0, [x19]
    add     x0, x19, #4
    adrp    x1, wifi_target_ssid
    add     x1, x1, :lo12:wifi_target_ssid
    ldr     w2, [sp, #72]
    bl      net_memcpy
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    str     wzr, [x0]
    mov     w0, #5                  // driver JOIN (eventos)
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]
    mov     w0, #26                 // WLC_SET_SSID
    mov     x1, #1
    mov     x2, x19
    mov     x3, #36
    mov     x4, #2000
    mov     x5, #0
    bl      wifi_drv_ioctl
    cbz     w0, 1f
    mov     w0, #3
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]
    b       wifi_conn_err
1:  bl      net_now_ms
    movz    x1, #20000
    add     x0, x0, x1
    adrp    x1, wifi_join_deadline
    add     x1, x1, :lo12:wifi_join_deadline
    str     x0, [x1]
    mov     w0, #3
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    str     w0, [x1]                // a ligar
    adrp    x0, str_wifi_joining
    add     x0, x0, :lo12:str_wifi_joining
    bl      wifi_set_status
    mov     w0, #0
    b       wifi_conn_ret
wifi_conn_noextsae:
    adrp    x0, str_wifi_err_wpa3fw
    add     x0, x0, :lo12:str_wifi_err_wpa3fw
    bl      wifi_set_status
    b       wifi_conn_fail_wipe
wifi_conn_cipher:
    adrp    x0, str_wifi_err_cipher
    add     x0, x0, :lo12:str_wifi_err_cipher
    bl      wifi_set_status
    b       wifi_conn_fail_wipe
wifi_conn_esec:
    adrp    x0, str_wifi_err_sec
    add     x0, x0, :lo12:str_wifi_err_sec
    bl      wifi_set_status
    b       wifi_conn_fail_wipe
wifi_conn_einval:
    adrp    x0, str_wifi_err_ssid
    add     x0, x0, :lo12:str_wifi_err_ssid
    bl      wifi_set_status
    b       wifi_conn_fail_wipe
wifi_conn_err:
    adrp    x0, str_wifi_err_join
    add     x0, x0, :lo12:str_wifi_err_join
    bl      wifi_set_status
wifi_conn_fail_wipe:
    bl      wifi_wipe_secrets
wifi_conn_ret1:
    mov     w0, #1
wifi_conn_ret:
    ldr     x30, [sp, #64]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x19, x20, [sp], #80
    ret

// net_strlen: x0=str -> w0 (teto 256)
net_strlen:
    mov     w1, #0
1:  cmp     w1, #256
    b.ge    2f
    ldrb    w2, [x0, x1]
    cbz     w2, 2f
    add     w1, w1, #1
    b       1b
2:  mov     w0, w1
    ret

// ---- EAPOL do anfitriao (WPA2 sem idsup) ----
// wifi_install_key: w0=index x1=chave w2=len w3=algo
// iovar wsec_key, struct wl_wsec_key 72B [HW layout].
wifi_install_key:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    mov     w22, w3
    adrp    x0, wifi_key_buf
    add     x0, x0, :lo12:wifi_key_buf
    mov     w1, #0
    mov     x2, #72
    bl      net_memset
    adrp    x0, wifi_key_buf
    add     x0, x0, :lo12:wifi_key_buf
    str     w19, [x0]
    str     w21, [x0, #4]
    add     x0, x0, #8
    mov     x1, x20
    mov     x2, x21
    bl      net_memcpy
    adrp    x0, wifi_key_buf
    add     x0, x0, :lo12:wifi_key_buf
    str     w22, [x0, #48]          // algo
    cmp     w19, #0
    b.eq    1f
    mov     w1, #2                  // primaria (grupo) [HW]
    str     w1, [x0, #52]
1:  add     x0, x0, #64             // ea = BSSID
    adrp    x1, wifi_target_bssid
    add     x1, x1, :lo12:wifi_target_bssid
    mov     x2, #6
    bl      net_memcpy
    adrp    x0, str_iovar_wsec_key
    add     x0, x0, :lo12:str_iovar_wsec_key
    adrp    x1, wifi_key_buf
    add     x1, x1, :lo12:wifi_key_buf
    mov     x2, #72
    mov     x3, #2000
    bl      wifi_drv_iovar_set
    mov     w19, w0
    adrp    x0, wifi_key_buf
    add     x0, x0, :lo12:wifi_key_buf
    mov     x1, #72
    bl      wifi_wipe
    mov     w0, w19
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wifi_eapol_send: frame em wifi_eapol_buf, w0=len total
wifi_eapol_send:
    mov     x1, x0
    adrp    x0, wifi_eapol_buf
    add     x0, x0, :lo12:wifi_eapol_buf
    b       wifi_drv_tx

// wifi_eapol_handle: x0=frame x1=len (ethertype 0x888e)
wifi_eapol_handle:
    stp     x19, x20, [sp, #-80]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    str     x30, [sp, #64]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #(14 + 99)
    b.lt    wifi_eapol_ret
    ldrb    w0, [x19, #15]          // tipo EAPOL
    cmp     w0, #3                  // Key
    b.ne    wifi_eapol_ret
    add     x21, x19, #14           // EAPOL
    ldrb    w0, [x21, #5]
    lsl     w22, w0, #8
    ldrb    w0, [x21, #6]
    orr     w22, w22, w0            // key info BE
    adrp    x0, wifi_eapol_state
    add     x0, x0, :lo12:wifi_eapol_state
    ldr     w0, [x0]
    cmp     w0, #9
    b.eq    wifi_eapol_unexpected
    tst     w22, #(1 << 7)          // ACK?
    b.ne    wifi_eapol_ack
    b       wifi_eapol_ret          // msg2/4 nao sao p/ nos
wifi_eapol_unexpected:
    // EAPOL sem PMK (WPA3 offload nao fez handshake):
    // falhar dito em vez de fingir ligado.
    adrp    x0, str_wifi_err_extsae
    add     x0, x0, :lo12:str_wifi_err_extsae
    bl      wifi_set_status
    bl      wifi_join_fail
    b       wifi_eapol_ret
wifi_eapol_ack:
    tst     w22, #(1 << 8)          // MIC?
    b.eq    wifi_eapol_msg1
    b       wifi_eapol_msg3
wifi_eapol_msg1:
    adrp    x0, wifi_eapol_state
    add     x0, x0, :lo12:wifi_eapol_state
    ldr     w0, [x0]
    cmp     w0, #1
    b.ne    wifi_eapol_ret
    // AA = src; guardar BSSID se ainda nao tinhamos
    adrp    x0, wifi_target_bssid
    add     x0, x0, :lo12:wifi_target_bssid
    add     x1, x19, #6
    mov     x2, #6
    bl      net_memcpy
    add     x0, x21, #17
    adrp    x1, wifi_anonce
    add     x1, x1, :lo12:wifi_anonce
    mov     x2, #32
    bl      net_memcpy2
    add     x0, x21, #9
    adrp    x1, wifi_replay
    add     x1, x1, :lo12:wifi_replay
    mov     x2, #8
    bl      net_memcpy2
    adrp    x0, wifi_snonce
    add     x0, x0, :lo12:wifi_snonce
    mov     w1, #32
    bl      entropy_fill
    // PTK
    adrp    x0, wifi_akm
    add     x0, x0, :lo12:wifi_akm
    ldr     w0, [x0]
    bl      wifi_wpa_akm_info       // w0 descver w1 kdf w2 mic
    cmp     w0, #0
    b.lt    wifi_eapol_fail
    adrp    x1, wifi_desc_ver
    add     x1, x1, :lo12:wifi_desc_ver
    str     w0, [x1]
    adrp    x0, wifi_pmk
    add     x0, x0, :lo12:wifi_pmk
    adrp    x1, wifi_target_bssid
    add     x1, x1, :lo12:wifi_target_bssid
    adrp    x2, wifi_mac
    add     x2, x2, :lo12:wifi_mac
    adrp    x3, wifi_anonce
    add     x3, x3, :lo12:wifi_anonce
    adrp    x4, wifi_snonce
    add     x4, x4, :lo12:wifi_snonce
    adrp    x5, wifi_ptk
    add     x5, x5, :lo12:wifi_ptk
    mov     x6, #48                 // KCK|KEK|TK 16+16+16
    adrp    x7, wifi_akm
    add     x7, x7, :lo12:wifi_akm
    ldr     w7, [x7]
    bl      wifi_wpa_ptk_akm
    cbnz    w0, wifi_eapol_fail
    // construir msg2 em wifi_eapol_buf
    adrp    x23, wifi_eapol_buf
    add     x23, x23, :lo12:wifi_eapol_buf
    mov     x0, x23
    mov     w1, #0
    mov     x2, #256
    bl      net_memset
    mov     x0, x23
    adrp    x1, wifi_target_bssid
    add     x1, x1, :lo12:wifi_target_bssid
    mov     x2, #6
    bl      net_memcpy              // dst = AP
    add     x0, x23, #6
    adrp    x1, wifi_mac
    add     x1, x1, :lo12:wifi_mac
    mov     x2, #6
    bl      net_memcpy              // src = nos
    mov     w0, #0x88
    strb    w0, [x23, #12]
    mov     w0, #0x8E
    strb    w0, [x23, #13]
    add     x24, x23, #14           // EAPOL
    mov     w0, #2
    strb    w0, [x24]               // versao
    mov     w0, #3
    strb    w0, [x24, #1]           // Key
    // comprimento EAPOL: 95 + keydata(RSN IE 22) = 117
    mov     w0, #0
    strb    w0, [x24, #2]
    mov     w0, #117
    strb    w0, [x24, #3]
    mov     w0, #2
    strb    w0, [x24, #4]           // descritor RSN
    // key info: descver | pairwise(1<<3) | MIC(1<<8)
    adrp    x0, wifi_desc_ver
    add     x0, x0, :lo12:wifi_desc_ver
    ldr     w0, [x0]
    orr     w0, w0, #(1 << 3)
    orr     w0, w0, #(1 << 8)
    lsr     w1, w0, #8
    strb    w1, [x24, #5]
    strb    w0, [x24, #6]
    // key len 16 (CCMP/GCMP-128)
    strb    wzr, [x24, #7]
    mov     w0, #16
    strb    w0, [x24, #8]
    add     x0, x24, #9             // replay igual ao msg1
    adrp    x1, wifi_replay
    add     x1, x1, :lo12:wifi_replay
    mov     x2, #8
    bl      net_memcpy
    add     x0, x24, #17            // SNonce
    adrp    x1, wifi_snonce
    add     x1, x1, :lo12:wifi_snonce
    mov     x2, #32
    bl      net_memcpy
    // key data len 22, RSN IE
    strb    wzr, [x24, #97]
    mov     w0, #22
    strb    w0, [x24, #98]
    add     x25, x24, #99
    mov     w0, #48
    strb    w0, [x25]
    mov     w0, #20
    strb    w0, [x25, #1]
    mov     w0, #1
    strb    w0, [x25, #2]           // versao RSN LE
    strb    wzr, [x25, #3]
    // grupo: 00-0F-AC:4 (CCMP) [assumido, ver cabecalho]
    bl      wifi_rsn_suite_ccmp     // x25+4
    add     x25, x25, #8
    mov     w0, #1
    strb    w0, [x25]
    strb    wzr, [x25, #1]         // pairwise count
    add     x25, x25, #2
    adrp    x0, wifi_cipher_type
    add     x0, x0, :lo12:wifi_cipher_type
    ldr     w0, [x0]
    bl      wifi_rsn_suite          // x25, tipo w0
    add     x25, x25, #4
    mov     w0, #1
    strb    w0, [x25]
    strb    wzr, [x25, #1]         // AKM count
    add     x25, x25, #2
    adrp    x0, wifi_akm
    add     x0, x0, :lo12:wifi_akm
    ldr     w0, [x0]
    bl      wifi_rsn_suite
    add     x25, x25, #4
    strb    wzr, [x25]              // RSN caps
    strb    wzr, [x25, #1]
    // MIC sobre EAPOL (117+4 bytes) com campo MIC a zero
    adrp    x0, wifi_ptk
    add     x0, x0, :lo12:wifi_ptk            // KCK
    adrp    x1, wifi_desc_ver
    add     x1, x1, :lo12:wifi_desc_ver
    ldr     w1, [x1]
    mov     x2, x24
    mov     x3, #121
    add     x4, x24, #81
    bl      wifi_wpa_mic
    cbnz    w0, wifi_eapol_fail
    mov     w0, #(14 + 121)
    bl      wifi_eapol_send
    cbnz    w0, wifi_eapol_fail
    mov     w0, #3
    adrp    x1, wifi_eapol_state
    add     x1, x1, :lo12:wifi_eapol_state
    str     w0, [x1]                // a espera da msg3
    b       wifi_eapol_ret
wifi_rsn_suite_ccmp:
    mov     w0, #4
wifi_rsn_suite:                     // x25=dst w0=tipo
    strb    wzr, [x25]
    mov     w1, #0x0F
    strb    w1, [x25, #1]
    mov     w1, #0xAC
    strb    w1, [x25, #2]
    strb    w0, [x25, #3]
    ret
wifi_eapol_msg3:
    // pairwise msg3 ou rekey de grupo (pairwise bit 3)
    adrp    x0, wifi_eapol_state
    add     x0, x0, :lo12:wifi_eapol_state
    ldr     w0, [x0]
    cmp     w0, #3
    b.eq    1f
    cmp     w0, #5
    b.ne    wifi_eapol_ret
1:  // verificar MIC (copia com MIC a zero)
    adrp    x23, wifi_eapol_buf
    add     x23, x23, :lo12:wifi_eapol_buf
    mov     x0, x23
    mov     x1, x19
    mov     x2, x20
    cmp     x2, #1600
    b.le    1f
    mov     x2, #1600
1:  bl      net_memcpy
    add     x24, x23, #14
    add     x0, x24, #81
    mov     x1, #16
    bl      wifi_wipe               // MIC a zero na copia
    // comprimento EAPOL
    ldrb    w0, [x24, #2]
    lsl     w25, w0, #8
    ldrb    w0, [x24, #3]
    orr     w25, w25, w0
    add     w25, w25, #4            // total EAPOL
    cmp     w25, #99
    b.lt    wifi_eapol_fail
    add     w0, w25, #14
    cmp     w0, w20
    b.gt    wifi_eapol_fail
    adrp    x0, wifi_ptk
    add     x0, x0, :lo12:wifi_ptk
    adrp    x1, wifi_desc_ver
    add     x1, x1, :lo12:wifi_desc_ver
    ldr     w1, [x1]
    mov     x2, x24
    mov     x3, x25
    add     x4, x21, #81            // MIC esperado (original)
    bl      wifi_wpa_mic_verify
    cbnz    w0, wifi_eapol_fail
    // key data cifrada? desembrulhar GTK KDEs
    tst     w22, #(1 << 12)
    b.eq    wifi_eapol_install_tk
    ldrb    w0, [x21, #97]
    lsl     w26, w0, #8
    ldrb    w0, [x21, #98]
    orr     w26, w26, w0            // kdlen
    cmp     w26, #24
    b.lt    wifi_eapol_install_tk
    add     w0, w26, #99
    cmp     w0, w25
    b.gt    wifi_eapol_fail
    adrp    x0, wifi_ptk
    add     x0, x0, :lo12:wifi_ptk
    add     x0, x0, #16             // KEK
    mov     x1, #16
    add     x2, x21, #99
    mov     x3, x26
    adrp    x4, wifi_kde_buf
    add     x4, x4, :lo12:wifi_kde_buf
    bl      wifi_wpa_gtk_unwrap
    cmp     w0, #0
    b.lt    wifi_eapol_fail
    mov     w26, w0                 // claro len
    bl      wifi_kde_install        // GTK/IGTK dos KDEs
wifi_eapol_install_tk:
    tst     w22, #(1 << 3)
    b.eq    wifi_eapol_msg4         // so grupo: sem TK novo
    adrp    x0, wifi_cipher_type
    add     x0, x0, :lo12:wifi_cipher_type
    ldr     w0, [x0]
    mov     w3, #4                  // algo AES_CCM [HW]
    cmp     w0, #8
    b.ne    1f
    mov     w3, #11                 // AES_GCM [HW]
1:  mov     w0, #0                  // index pairwise
    adrp    x1, wifi_ptk
    add     x1, x1, :lo12:wifi_ptk
    add     x1, x1, #32             // TK
    mov     w2, #16
    bl      wifi_install_key
    cbnz    w0, wifi_eapol_fail
wifi_eapol_msg4:
    // msg4: MIC|secure|pairwise(se aplicavel), replay da msg3
    adrp    x23, wifi_eapol_buf
    add     x23, x23, :lo12:wifi_eapol_buf
    mov     x0, x23
    mov     w1, #0
    mov     x2, #256
    bl      net_memset
    mov     x0, x23
    adrp    x1, wifi_target_bssid
    add     x1, x1, :lo12:wifi_target_bssid
    mov     x2, #6
    bl      net_memcpy
    add     x0, x23, #6
    adrp    x1, wifi_mac
    add     x1, x1, :lo12:wifi_mac
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #0x88
    strb    w0, [x23, #12]
    mov     w0, #0x8E
    strb    w0, [x23, #13]
    add     x24, x23, #14
    mov     w0, #2
    strb    w0, [x24]
    mov     w0, #3
    strb    w0, [x24, #1]
    strb    wzr, [x24, #2]
    mov     w0, #95
    strb    w0, [x24, #3]
    mov     w0, #2
    strb    w0, [x24, #4]
    adrp    x0, wifi_desc_ver
    add     x0, x0, :lo12:wifi_desc_ver
    ldr     w0, [x0]
    orr     w0, w0, #(1 << 8)       // MIC
    orr     w0, w0, #(1 << 9)       // secure
    tst     w22, #(1 << 3)
    b.eq    1f
    orr     w0, w0, #(1 << 3)
1:  lsr     w1, w0, #8
    strb    w1, [x24, #5]
    strb    w0, [x24, #6]
    strb    wzr, [x24, #7]
    mov     w0, #16
    strb    w0, [x24, #8]
    add     x0, x24, #9             // replay da msg3
    add     x1, x21, #9
    mov     x2, #8
    bl      net_memcpy
    adrp    x0, wifi_ptk
    add     x0, x0, :lo12:wifi_ptk
    adrp    x1, wifi_desc_ver
    add     x1, x1, :lo12:wifi_desc_ver
    ldr     w1, [x1]
    mov     x2, x24
    mov     x3, #99
    add     x4, x24, #81
    bl      wifi_wpa_mic
    cbnz    w0, wifi_eapol_fail
    mov     w0, #(14 + 99)
    bl      wifi_eapol_send
    cbnz    w0, wifi_eapol_fail
    adrp    x0, wifi_eapol_state
    add     x0, x0, :lo12:wifi_eapol_state
    ldr     w0, [x0]
    cmp     w0, #5
    b.eq    wifi_eapol_ret          // rekey de grupo feito
    mov     w0, #5
    adrp    x1, wifi_eapol_state
    add     x1, x1, :lo12:wifi_eapol_state
    str     w0, [x1]
    bl      wifi_connected_up
    b       wifi_eapol_ret
wifi_eapol_fail:
    adrp    x0, str_wifi_err_eapol
    add     x0, x0, :lo12:str_wifi_err_eapol
    bl      wifi_set_status
    bl      wifi_join_fail
wifi_eapol_ret:
    ldr     x30, [sp, #64]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x19, x20, [sp], #80
    ret

// wifi_kde_install: KDEs em wifi_kde_buf, len w26.
// GTK KDE: DD len 00-0F-AC 01 keyid tx gtk... IGTK: tipo 6.
wifi_kde_install:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x19, wifi_kde_buf
    add     x19, x19, :lo12:wifi_kde_buf
    mov     w20, w26
    mov     w21, #0                 // pos
wifi_kde_loop:
    add     w0, w21, #2
    cmp     w0, w20
    b.gt    wifi_kde_done
    ldrb    w0, [x19, x21]
    cmp     w0, #0xDD
    b.ne    wifi_kde_done
    add     x0, x21, #1
    ldrb    w22, [x19, x0]          // len KDE
    add     w0, w21, #2
    add     w0, w0, w22
    cmp     w0, w20
    b.gt    wifi_kde_done
    cmp     w22, #6
    b.lt    wifi_kde_next
    add     x23, x19, x21
    ldrb    w0, [x23, #2]
    cbnz    w0, wifi_kde_next
    ldrb    w0, [x23, #3]
    cmp     w0, #0x0F
    b.ne    wifi_kde_next
    ldrb    w0, [x23, #4]
    cmp     w0, #0xAC
    b.ne    wifi_kde_next
    ldrb    w0, [x23, #5]           // tipo KDE
    cmp     w0, #1
    b.eq    wifi_kde_gtk
    cmp     w0, #6
    b.eq    wifi_kde_igtk
    b       wifi_kde_next
wifi_kde_gtk:
    cmp     w22, #8
    b.lt    wifi_kde_next
    ldrb    w24, [x23, #6]
    and     w24, w24, #3            // key id
    sub     w2, w22, #6             // gtk len
    cmp     w2, #32
    b.gt    wifi_kde_next
    mov     w0, w24
    add     x1, x23, #8
    mov     w3, #4                  // AES_CCM [HW]
    adrp    x4, wifi_cipher_type
    add     x4, x4, :lo12:wifi_cipher_type
    ldr     w4, [x4]
    cmp     w4, #8
    b.ne    1f
    mov     w3, #11
1:  str     w21, [sp, #56]
    str     w20, [sp, #60]
    bl      wifi_install_key
    ldr     w21, [sp, #56]
    ldr     w20, [sp, #60]
    b       wifi_kde_next
wifi_kde_igtk:
    // IGTK (PMF/BIP): keyid 2B LE, IPN 6B, chave 16B.
    // Algo BIP no wsec_key por confirmar [HW]: tentar 9.
    cmp     w22, #24
    b.lt    wifi_kde_next
    ldrb    w24, [x23, #6]
    and     w24, w24, #3
    mov     w0, w24
    add     x1, x23, #14
    mov     w2, #16
    mov     w3, #9
    str     w21, [sp, #56]
    str     w20, [sp, #60]
    bl      wifi_install_key
    ldr     w21, [sp, #56]
    ldr     w20, [sp, #60]
wifi_kde_next:
    add     w21, w21, #2
    add     w21, w21, w22
    b       wifi_kde_loop
wifi_kde_done:
    adrp    x0, wifi_kde_buf
    add     x0, x0, :lo12:wifi_kde_buf
    mov     x1, #256
    bl      wifi_wipe
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

// ---- ligado / caiu / falhou ----
// wifi_update_conn_str: wifi_conn_str = "SSID - IP" ou
// "SSID - a obter IP..." (ASCII p/ nao partir fontes)
wifi_update_conn_str:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    adrp    x19, wifi_conn_str
    add     x19, x19, :lo12:wifi_conn_str
    adrp    x0, wifi_target_ssid
    add     x0, x0, :lo12:wifi_target_ssid
    mov     x1, x19
    mov     x2, #33
    bl      net_memcpy2
    mov     x0, x19
    bl      net_strlen
    add     x20, x19, x0
    adrp    x0, str_wifi_conn_sep
    add     x0, x0, :lo12:str_wifi_conn_sep
    mov     x1, x20
1:  ldrb    w2, [x0], #1
    strb    w2, [x1], #1
    cbnz    w2, 1b
    sub     x20, x1, #1
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    ldr     w0, [x0]
    cbz     w0, wifi_conn_str_noip
    // IP decimal
    mov     w21, #0
1:  cmp     w21, #4
    b.ge    wifi_conn_str_done
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    ldrb    w0, [x0, x21]
    mov     x1, x20
    bl      wifi_fmt_dec             // -> x0 fim
    mov     x20, x0
    cmp     w21, #3
    b.ge    2f
    mov     w0, #'.'
    strb    w0, [x20], #1
2:  add     w21, w21, #1
    b       1b
wifi_conn_str_noip:
    adrp    x0, str_wifi_conn_noip
    add     x0, x0, :lo12:str_wifi_conn_noip
    mov     x1, x20
1:  ldrb    w2, [x0], #1
    strb    w2, [x1], #1
    cbnz    w2, 1b
    b       wifi_conn_str_ret
wifi_conn_str_done:
    strb    wzr, [x20]
wifi_conn_str_ret:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

wifi_fmt_dec:                       // w0=valor x1=dst -> x0=fim
    mov     w2, #100
    udiv    w3, w0, w2
    msub    w0, w3, w2, w0
    cbz     w3, 1f
    add     w3, w3, #'0'
    strb    w3, [x1], #1
    mov     w2, #10
    udiv    w3, w0, w2
    msub    w0, w3, w2, w0
    add     w3, w3, #'0'
    strb    w3, [x1], #1
    b       2f
1:  mov     w2, #10
    udiv    w3, w0, w2
    msub    w0, w3, w2, w0
    cbz     w3, 2f
    add     w3, w3, #'0'
    strb    w3, [x1], #1
2:  add     w0, w0, #'0'
    strb    w0, [x1], #1
    mov     x0, x1
    ret

// wifi_connected_up: associacao+handshake feitos. Um meio
// de cada vez: Wi-Fi passa a ativo, MAC/IP do Wi-Fi.
wifi_connected_up:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #1
    adrp    x1, wifi_connected
    add     x1, x1, :lo12:wifi_connected
    str     w0, [x1]
    mov     w0, #2
    adrp    x1, net_iface_active
    add     x1, x1, :lo12:net_iface_active
    str     w0, [x1]
    mov     w0, #5
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    str     w0, [x1]
    mov     w0, #6                  // driver LINKED
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]
    adrp    x1, wifi_reconnect_tries
    add     x1, x1, :lo12:wifi_reconnect_tries
    str     wzr, [x1]
    adrp    x0, net_mac
    add     x0, x0, :lo12:net_mac
    adrp    x1, wifi_mac
    add     x1, x1, :lo12:wifi_mac
    mov     x2, #6
    bl      net_memcpy
    bl      net_cfg_clear_caches
    // IP do Wi-Fi: DHCP ou estatico guardado
    mov     w0, #1                  // iface Wi-Fi
    adrp    x1, cfg_wifi_dhcp
    add     x1, x1, :lo12:cfg_wifi_dhcp
    ldr     w1, [x1]
    adrp    x2, cfg_wifi_ip
    add     x2, x2, :lo12:cfg_wifi_ip
    bl      net_apply_manual
    bl      wifi_update_conn_str
    adrp    x0, wifi_conn_str
    add     x0, x0, :lo12:wifi_conn_str
    bl      wifi_set_status
    ldp     x19, x30, [sp], #16
    ret

// wifi_link_down_local: limpar estado IP/ligacao (sem
// falar com o chip). Se o Wi-Fi era o meio ativo, IP cai.
wifi_link_down_local:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    str     wzr, [x0]
    adrp    x0, wifi_conn_str
    add     x0, x0, :lo12:wifi_conn_str
    strb    wzr, [x0]
    adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    1f
    adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    str     wzr, [x0]
    adrp    x0, net_ready
    add     x0, x0, :lo12:net_ready
    str     wzr, [x0]
    adrp    x0, net_dhcp_state
    add     x0, x0, :lo12:net_dhcp_state
    str     wzr, [x0]
    bl      net_cfg_clear_caches
1:  ldp     x19, x30, [sp], #16
    ret

wifi_join_fail:
    stp     x19, x30, [sp, #-16]!
    bl      wifi_drv_disconnect
    bl      wifi_link_down_local
    bl      wifi_wipe_secrets
    mov     w0, #3
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]                // UP
    mov     w0, #6
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    str     w0, [x1]                // erro (status ja dito)
    ldp     x19, x30, [sp], #16
    ret

// wifi_disconnect_user: desligar a pedido (esquecer/shell/
// trocar p/ Ethernet). Nao apaga rede conhecida.
wifi_disconnect_user:
    stp     x19, x30, [sp, #-16]!
    mov     w0, #1
    adrp    x1, wifi_user_off
    add     x1, x1, :lo12:wifi_user_off
    str     w0, [x1]
    adrp    x0, wifi_auto_pending
    add     x0, x0, :lo12:wifi_auto_pending
    str     wzr, [x0]
    adrp    x0, wifi_reconnect_at
    add     x0, x0, :lo12:wifi_reconnect_at
    str     xzr, [x0]
    adrp    x0, wifi_driver_present
    add     x0, x0, :lo12:wifi_driver_present
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      wifi_drv_disconnect
1:  bl      wifi_link_down_local
    bl      wifi_wipe_secrets
    mov     w0, #1
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    adrp    x2, wifi_driver_present
    add     x2, x2, :lo12:wifi_driver_present
    ldr     w2, [x2]
    cbz     w2, 1f
    str     w0, [x1]
    b       2f
1:  str     wzr, [x1]
2:  adrp    x0, str_wifi_off
    add     x0, x0, :lo12:str_wifi_off
    bl      wifi_set_status
    ldp     x19, x30, [sp], #16
    ret

// wifi_switch_to_ethernet: chamado de net_init com sucesso
wifi_switch_to_ethernet:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      wifi_disconnect_user
    adrp    x0, wifi_user_off
    add     x0, x0, :lo12:wifi_user_off
    str     wzr, [x0]               // troca de meio, nao "off"
1:  mov     w0, #1
    adrp    x1, net_iface_active
    add     x1, x1, :lo12:net_iface_active
    str     w0, [x1]
    ldp     x19, x30, [sp], #16
    ret

// wifi_forget: esquecer rede ativa (settings): desligar e,
// no Pi 3, repor o microSD (sd_init) p/ settings_save
// conseguir gravar. Com SDHOST sd_init e do cartao e o
// Wi-Fi ja esta desligado a pedido: sem conflito.
wifi_forget:
    stp     x19, x30, [sp, #-16]!
    bl      wifi_disconnect_user
.if PIOS_BOARD_ASM == 3
    adrp    x0, wifi_present
    add     x0, x0, :lo12:wifi_present
    ldr     w0, [x0]
    cbz     w0, 1f
    bl      sd_init
    adrp    x0, wifi_present
    add     x0, x0, :lo12:wifi_present
    str     wzr, [x0]
1:
.endif
    ldp     x19, x30, [sp], #16
    ret

// ---- TX/RX na pilha IP ----
wifi_send_frame:                    // x0=frame w1=len -> w0
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #14
    b.lt    wifi_send_err
    cmp     w20, #1514
    b.gt    wifi_send_err
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cbz     w0, wifi_send_err
    cmp     w20, #60
    b.ge    1f
    adrp    x21, wifi_tx_pad
    add     x21, x21, :lo12:wifi_tx_pad
    mov     x0, x21
    mov     w1, #0
    mov     x2, #60
    bl      net_memset
    mov     x0, x21
    mov     x1, x19
    mov     x2, x20
    bl      net_memcpy
    mov     x19, x21
    mov     w20, #60
1:  mov     w21, #20                // tentativas flow-control
wifi_send_try:
    mov     x0, x19
    mov     x1, x20
    bl      wifi_drv_tx
    cbz     w0, wifi_send_ok
    cmp     w0, #6                  // WIFI_EFLOW
    b.ne    wifi_send_err
    mov     x0, #4
    bl      wifi_drv_poll
    mov     x0, #1
    bl      delay_ms
    subs    w21, w21, #1
    b.ne    wifi_send_try
    b       wifi_send_err
wifi_send_ok:
    adrp    x0, net_tx_count
    add     x0, x0, :lo12:net_tx_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
    mov     w0, #0
    b       wifi_send_ret
wifi_send_err:
    mov     w0, #1
wifi_send_ret:
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

wifi_rx_cb:                         // x0=frame x1=len
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #14
    b.lt    wifi_rx_ret
    ldrb    w0, [x19, #12]
    cmp     w0, #0x88
    b.ne    1f
    ldrb    w0, [x19, #13]
    cmp     w0, #0x8E
    b.ne    1f
    mov     x0, x19                 // EAPOL: supplicant
    mov     x1, x20
    bl      wifi_eapol_handle
    b       wifi_rx_ret
1:  adrp    x0, net_iface_active
    add     x0, x0, :lo12:net_iface_active
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    wifi_rx_ret             // outro meio ativo: largar
    mov     x0, x19
    mov     w1, w20
    bl      net_dispatch_frame
    adrp    x0, net_rx_count
    add     x0, x0, :lo12:net_rx_count
    ldr     w1, [x0]
    add     w1, w1, #1
    str     w1, [x0]
wifi_rx_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ---- tick: maquina de estados assincrona ----
// wifi_tick: chamado de net_poll e (com throttle) da barra
// superior, p/ o Wi-Fi nao depender do interruptor da LAN.
// Reentrada bloqueada (dispatch responde sincronamente).
wifi_tick:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    adrp    x0, wifi_tick_busy
    add     x0, x0, :lo12:wifi_tick_busy
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_ret
    mov     w0, #1
    adrp    x1, wifi_tick_busy
    add     x1, x1, :lo12:wifi_tick_busy
    str     w0, [x1]
    bl      net_now_ms
    mov     x19, x0                 // agora
    adrp    x0, wifi_state_int
    add     x0, x0, :lo12:wifi_state_int
    ldr     w20, [x0]
    // throttle 2 ms salvo join/eapol (latencia handshake)
    cmp     w20, #3
    b.eq    wifi_tick_work
    cmp     w20, #4
    b.eq    wifi_tick_work
    adrp    x0, wifi_tick_last
    add     x0, x0, :lo12:wifi_tick_last
    ldr     x1, [x0]
    sub     x1, x19, x1
    cmp     x1, #2
    b.lt    wifi_tick_done
wifi_tick_work:
    adrp    x0, wifi_tick_last
    add     x0, x0, :lo12:wifi_tick_last
    str     x19, [x0]
    adrp    x0, wifi_driver_present
    add     x0, x0, :lo12:wifi_driver_present
    ldr     w0, [x0]
    cbz     w0, wifi_tick_auto
    mov     x0, #8
    bl      wifi_drv_poll           // eventos/dados/EAPOL
    adrp    x0, wifi_state_int
    add     x0, x0, :lo12:wifi_state_int
    ldr     w20, [x0]
    cmp     w20, #2
    b.eq    wifi_tick_scan
    cmp     w20, #3
    b.eq    wifi_tick_join
    cmp     w20, #4
    b.eq    wifi_tick_eapol
    cmp     w20, #5
    b.eq    wifi_tick_connected
    b       wifi_tick_auto
wifi_tick_scan:
    adrp    x0, wifi_scan_done
    add     x0, x0, :lo12:wifi_scan_done
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_scan_done
    adrp    x0, wifi_scan_deadline
    add     x0, x0, :lo12:wifi_scan_deadline
    ldr     x0, [x0]
    cmp     x19, x0
    b.lt    wifi_tick_done
    // timeout: abortar escan, manter parciais
    adrp    x0, wifi_escan_req
    add     x0, x0, :lo12:wifi_escan_req
    mov     w1, #2
    strh    w1, [x0, #4]
    mov     x1, x0
    adrp    x0, str_iovar_escan
    add     x0, x0, :lo12:str_iovar_escan
    mov     x2, #80
    mov     x3, #500
    bl      wifi_drv_iovar_set
wifi_tick_scan_done:
    bl      wifi_scan_fill_tables
    mov     w21, w0
    mov     w0, #3
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    adrp    x2, wifi_connected
    add     x2, x2, :lo12:wifi_connected
    ldr     w2, [x2]
    cbz     w2, 1f
    mov     w0, #6
1:  str     w0, [x1]
    mov     w0, #1
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    adrp    x2, wifi_connected
    add     x2, x2, :lo12:wifi_connected
    ldr     w2, [x2]
    cbz     w2, 1f
    mov     w0, #5
1:  str     w0, [x1]
    cbz     w21, 1f
    adrp    x0, str_wifi_scan_done
    add     x0, x0, :lo12:str_wifi_scan_done
    bl      wifi_set_status
    b       2f
1:  adrp    x0, str_wifi_scan_none
    add     x0, x0, :lo12:str_wifi_scan_none
    bl      wifi_set_status
2:  // auto apos login: ligar a rede conhecida encontrada
    adrp    x0, wifi_auto_pending
    add     x0, x0, :lo12:wifi_auto_pending
    ldr     w0, [x0]
    cbz     w0, wifi_tick_done
    bl      wifi_auto_connect_found
    b       wifi_tick_done
wifi_tick_join:
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_linked
    adrp    x0, wifi_join_result
    add     x0, x0, :lo12:wifi_join_result
    ldr     w0, [x0]
    cmp     w0, #-1
    b.eq    wifi_tick_join_refused
    adrp    x0, wifi_join_deadline
    add     x0, x0, :lo12:wifi_join_deadline
    ldr     x0, [x0]
    cmp     x19, x0
    b.lt    wifi_tick_done
    adrp    x0, str_wifi_err_timeout
    add     x0, x0, :lo12:str_wifi_err_timeout
    bl      wifi_set_status
    bl      wifi_join_fail
    b       wifi_tick_done
wifi_tick_join_refused:
    adrp    x0, str_wifi_err_refused
    add     x0, x0, :lo12:str_wifi_err_refused
    bl      wifi_set_status
    bl      wifi_join_fail
    b       wifi_tick_done
wifi_tick_linked:
    adrp    x0, wifi_join_mode
    add     x0, x0, :lo12:wifi_join_mode
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    1f
    mov     w0, #4                  // handshake anfitriao
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    str     w0, [x1]
    bl      net_now_ms
    movz    x1, #10000
    add     x0, x0, x1
    adrp    x1, wifi_join_deadline
    add     x1, x1, :lo12:wifi_join_deadline
    str     x0, [x1]
    adrp    x0, str_wifi_handshake
    add     x0, x0, :lo12:str_wifi_handshake
    bl      wifi_set_status
    b       wifi_tick_done
1:  cmp     w0, #1
    b.ne    2f
    adrp    x0, wifi_target_auth
    add     x0, x0, :lo12:wifi_target_auth
    ldr     w0, [x0]
    cmp     w0, #3
    b.ne    2f
    mov     w0, #9                  // WPA3: EAPOL inesperado
    adrp    x1, wifi_eapol_state
    add     x1, x1, :lo12:wifi_eapol_state
    str     w0, [x1]
2:  bl      wifi_connected_up
    b       wifi_tick_done
wifi_tick_eapol:
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_done      // msg3 ja ligou
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w0, [x0]
    cbz     w0, wifi_tick_join_refused
    adrp    x0, wifi_join_deadline
    add     x0, x0, :lo12:wifi_join_deadline
    ldr     x0, [x0]
    cmp     x19, x0
    b.lt    wifi_tick_done
    adrp    x0, str_wifi_err_eapol_to
    add     x0, x0, :lo12:str_wifi_err_eapol_to
    bl      wifi_set_status
    bl      wifi_join_fail
    b       wifi_tick_done
wifi_tick_connected:
    adrp    x0, wifi_drv_link
    add     x0, x0, :lo12:wifi_drv_link
    ldr     w0, [x0]
    cbz     w0, wifi_tick_link_lost
    // IP pode ter chegado por DHCP: refrescar texto
    adrp    x0, net_ip
    add     x0, x0, :lo12:net_ip
    ldr     w0, [x0]
    adrp    x1, wifi_conn_ip_seen
    add     x1, x1, :lo12:wifi_conn_ip_seen
    ldr     w1, [x1]
    cmp     w0, w1
    b.eq    wifi_tick_done
    adrp    x1, wifi_conn_ip_seen
    add     x1, x1, :lo12:wifi_conn_ip_seen
    str     w0, [x1]
    bl      wifi_update_conn_str
    adrp    x0, wifi_conn_str
    add     x0, x0, :lo12:wifi_conn_str
    bl      wifi_set_status
    b       wifi_tick_done
wifi_tick_link_lost:
    bl      wifi_link_down_local
    bl      wifi_wipe_secrets
    mov     w0, #1
    adrp    x1, wifi_state_int
    add     x1, x1, :lo12:wifi_state_int
    str     w0, [x1]
    mov     w0, #3
    adrp    x1, wifi_drv_state
    add     x1, x1, :lo12:wifi_drv_state
    str     w0, [x1]
    adrp    x0, str_wifi_lost
    add     x0, x0, :lo12:str_wifi_lost
    bl      wifi_set_status
    // reconectar (max 3, backoff) se rede conhecida/sessao
    adrp    x0, wifi_user_off
    add     x0, x0, :lo12:wifi_user_off
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_done
    adrp    x0, wifi_reconnect_tries
    add     x0, x0, :lo12:wifi_reconnect_tries
    ldr     w0, [x0]
    cmp     w0, #3
    b.ge    wifi_tick_done
    add     w0, w0, #1
    adrp    x1, wifi_reconnect_tries
    add     x1, x1, :lo12:wifi_reconnect_tries
    str     w0, [x1]
    mov     x1, #5000
    lsl     x1, x1, x0              // 10/20/40 s aprox
    add     x0, x19, x1
    adrp    x1, wifi_reconnect_at
    add     x1, x1, :lo12:wifi_reconnect_at
    str     x0, [x1]
    b       wifi_tick_done
wifi_tick_auto:
    // reconexao agendada?
    adrp    x0, wifi_reconnect_at
    add     x0, x0, :lo12:wifi_reconnect_at
    ldr     x0, [x0]
    cbz     x0, wifi_tick_auto_login
    cmp     x19, x0
    b.lt    wifi_tick_done
    adrp    x0, wifi_reconnect_at
    add     x0, x0, :lo12:wifi_reconnect_at
    str     xzr, [x0]
    bl      wifi_auto_start
    b       wifi_tick_done
wifi_tick_auto_login:
    adrp    x0, wifi_in_topbar
    add     x0, x0, :lo12:wifi_in_topbar
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_done      // desenho nao bloqueia
    // auto apos login: sessao nova + rede conhecida
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    ldrb    w0, [x0]
    cbz     w0, wifi_tick_done
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    ldrb    w0, [x0]
    cbz     w0, wifi_tick_done
    adrp    x0, wifi_user_off
    add     x0, x0, :lo12:wifi_user_off
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_done
    adrp    x0, wifi_connected
    add     x0, x0, :lo12:wifi_connected
    ldr     w0, [x0]
    cbnz    w0, wifi_tick_done
    adrp    x0, wifi_state_int
    add     x0, x0, :lo12:wifi_state_int
    ldr     w0, [x0]
    cmp     w0, #2
    b.ge    wifi_tick_done          // ocupado/erro: nao insistir
    cmp     w0, #6
    b.eq    wifi_tick_done
    // ja tentou nesta sessao?
    adrp    x0, session_name
    add     x0, x0, :lo12:session_name
    adrp    x1, wifi_auto_tried_name
    add     x1, x1, :lo12:wifi_auto_tried_name
    mov     x2, #32
    bl      net_mem_eq
    cbnz    w0, wifi_tick_done
    cmp     x19, #3000
    b.lt    wifi_tick_done          // deixar o ambiente arrancar
    // registar tentativa desta sessao
    adrp    x0, wifi_auto_tried_name
    add     x0, x0, :lo12:wifi_auto_tried_name
    mov     w1, #0
    mov     x2, #40
    bl      net_memset
    adrp    x0, wifi_auto_tried_name
    add     x0, x0, :lo12:wifi_auto_tried_name
    adrp    x1, session_name
    add     x1, x1, :lo12:session_name
    mov     x2, #32
    bl      net_memcpy
    bl      wifi_auto_start
wifi_tick_done:
    adrp    x0, wifi_tick_busy
    add     x0, x0, :lo12:wifi_tick_busy
    str     wzr, [x0]
wifi_tick_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// wifi_auto_start: scan + ligar rede conhecida (senha
// decifrada so apos login, settings.S wifi_load_known_pass)
wifi_auto_start:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, cfg_wifi_ssid
    add     x0, x0, :lo12:cfg_wifi_ssid
    ldrb    w0, [x0]
    cbz     w0, 1f
    mov     w0, #1
    adrp    x1, wifi_auto_pending
    add     x1, x1, :lo12:wifi_auto_pending
    str     w0, [x1]
    bl      wifi_scan_request
    cbz     w0, 1f
    adrp    x0, wifi_auto_pending
    add     x0, x0, :lo12:wifi_auto_pending
    str     wzr, [x0]
1:  ldp     x19, x30, [sp], #16
    ret

wifi_auto_connect_found:
    stp     x19, x20, [sp, #-64]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    str     x30, [sp, #48]
    adrp    x0, wifi_auto_pending
    add     x0, x0, :lo12:wifi_auto_pending
    str     wzr, [x0]
    mov     w19, #0                 // i
1:  adrp    x0, wifi_scan_n
    add     x0, x0, :lo12:wifi_scan_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    wifi_auto_notfound
    mov     w0, #33
    mul     w0, w0, w19
    adrp    x1, wifi_scan_names
    add     x1, x1, :lo12:wifi_scan_names
    add     x20, x1, w0, uxtw
    mov     x0, x20
    adrp    x1, cfg_wifi_ssid
    add     x1, x1, :lo12:cfg_wifi_ssid
    bl      wifi_streq
    cbz     w0, 2f
    // encontrada: auth/bssid/canal/masks da tabela
    adrp    x0, wifi_scan_auth
    add     x0, x0, :lo12:wifi_scan_auth
    ldrb    w21, [x0, x19]
    cmp     w21, #0
    b.eq    3f                      // aberta: sem senha
    bl      wifi_load_known_pass
    cbnz    w0, wifi_auto_nopass
3:  mov     w0, #6
    mul     w0, w0, w19
    adrp    x1, wifi_scan_bssid
    add     x1, x1, :lo12:wifi_scan_bssid
    add     x22, x1, w0, uxtw
    adrp    x0, wifi_scan_chan
    add     x0, x0, :lo12:wifi_scan_chan
    ldrb    w23, [x0, x19]
    adrp    x0, wifi_scan_akm
    add     x0, x0, :lo12:wifi_scan_akm
    ldr     w24, [x0, x19, lsl #2]
    adrp    x0, wifi_scan_cipher
    add     x0, x0, :lo12:wifi_scan_cipher
    ldr     w6, [x0, x19, lsl #2]
    mov     x0, x20
    adrp    x1, wifi_pass_buf
    add     x1, x1, :lo12:wifi_pass_buf
    cmp     w21, #0
    b.ne    4f
    mov     x1, #0
4:  mov     w2, w21
    mov     x3, x22
    mov     w4, w23
    mov     w5, w24
    bl      wifi_connect_request
    // apagar senha decifrada da RAM das Configuracoes
    adrp    x0, wifi_pass_buf
    add     x0, x0, :lo12:wifi_pass_buf
    mov     x1, #64
    bl      wifi_wipe
    b       wifi_auto_ret
2:  add     w19, w19, #1
    b       1b
wifi_auto_notfound:
    adrp    x0, str_wifi_auto_none
    add     x0, x0, :lo12:str_wifi_auto_none
    bl      wifi_set_status
    b       wifi_auto_ret
wifi_auto_nopass:
    adrp    x0, str_wifi_auto_nopass
    add     x0, x0, :lo12:str_wifi_auto_nopass
    bl      wifi_set_status
wifi_auto_ret:
    ldr     x30, [sp, #48]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x19, x20, [sp], #64
    ret

wifi_streq:                         // x0=a x1=b -> w0=1/0
1:  ldrb    w2, [x0], #1
    ldrb    w3, [x1], #1
    cmp     w2, w3
    b.ne    9f
    cbnz    w2, 1b
    mov     w0, #1
    ret
9:  mov     w0, #0
    ret

// ---- estado p/ shell ----
wifi_status_print:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, msg_wifi_state
    add     x0, x0, :lo12:msg_wifi_state
    bl      print_string
    adrp    x0, wifi_status_str
    add     x0, x0, :lo12:wifi_status_str
    ldrb    w0, [x0]
    cbz     w0, 1f
    adrp    x0, wifi_status_str
    add     x0, x0, :lo12:wifi_status_str
    bl      print_string
    b       2f
1:  adrp    x0, msg_wifi_none2
    add     x0, x0, :lo12:msg_wifi_none2
    bl      print_string
2:  mov     w0, #10
    bl      putc
    adrp    x0, wifi_driver_present
    add     x0, x0, :lo12:wifi_driver_present
    ldr     w0, [x0]
    cbz     w0, wifi_status_ret
    adrp    x0, msg_wifi_chip2
    add     x0, x0, :lo12:msg_wifi_chip2
    bl      print_string
    adrp    x0, wifi_drv_chip_id
    add     x0, x0, :lo12:wifi_drv_chip_id
    ldr     w0, [x0]
    bl      net_print_hex16
    adrp    x0, msg_wifi_family
    add     x0, x0, :lo12:msg_wifi_family
    bl      print_string
    adrp    x0, wifi_drv_chip_family
    add     x0, x0, :lo12:wifi_drv_chip_family
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_wifi_mac2
    add     x0, x0, :lo12:msg_wifi_mac2
    bl      print_string
    adrp    x0, wifi_mac
    add     x0, x0, :lo12:wifi_mac
    bl      net_print_mac
    mov     w0, #10
    bl      putc
    adrp    x0, msg_wifi_fwver
    add     x0, x0, :lo12:msg_wifi_fwver
    bl      print_string
    adrp    x0, wifi_drv_fw_ver
    add     x0, x0, :lo12:wifi_drv_fw_ver
    bl      print_string
    mov     w0, #10
    bl      putc
wifi_status_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// cmd_wifi: ensure + scan (bloqueante na shell) + lista.
// Senha nunca pela shell (fica no registo/log): ligar usa
// rede conhecida das Configuracoes/auto apos login.
cmd_wifi:
    stp     x19, x20, [sp, #-48]!
    str     x21, [sp, #16]
    str     x30, [sp, #32]
    bl      wifi_ensure_driver
    cbnz    w0, 1f
    bl      wifi_scan_request
    cbnz    w0, 1f
    mov     w19, #0                 // espera ate ~15 s
2:  bl      wifi_tick
    adrp    x0, wifi_state_int
    add     x0, x0, :lo12:wifi_state_int
    ldr     w0, [x0]
    cmp     w0, #2
    b.ne    3f
    mov     x0, #100
    bl      delay_ms
    add     w19, w19, #1
    cmp     w19, #150
    b.lt    2b
3:  mov     w19, #0
4:  adrp    x0, wifi_scan_n
    add     x0, x0, :lo12:wifi_scan_n
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    1f
    mov     w0, #33
    mul     w0, w0, w19
    adrp    x1, wifi_scan_names
    add     x1, x1, :lo12:wifi_scan_names
    add     x0, x1, w0, uxtw
    bl      print_string
    adrp    x0, msg_wifi_scan_sep
    add     x0, x0, :lo12:msg_wifi_scan_sep
    bl      print_string
    adrp    x0, wifi_scan_signal
    add     x0, x0, :lo12:wifi_scan_signal
    ldrb    w0, [x0, x19]
    bl      print_dec
    adrp    x0, msg_wifi_scan_pct
    add     x0, x0, :lo12:msg_wifi_scan_pct
    bl      print_string
    adrp    x0, wifi_scan_auth
    add     x0, x0, :lo12:wifi_scan_auth
    ldrb    w0, [x0, x19]
    bl      print_dec
    adrp    x0, msg_wifi_scan_chan
    add     x0, x0, :lo12:msg_wifi_scan_chan
    bl      print_string
    adrp    x0, wifi_scan_chan
    add     x0, x0, :lo12:wifi_scan_chan
    ldrb    w0, [x0, x19]
    bl      print_dec
    mov     w0, #10
    bl      putc
    add     w19, w19, #1
    b       4b
1:  bl      wifi_status_print
    ldr     x30, [sp, #32]
    ldr     x21, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ============================================================
// 3. BLUETOOTH BCM43438: HCI H4 sobre mini-UART (AUX)
// Pinos: GPIO32 TXD1 / GPIO33 RXD1 ALT5, GPIO30 CTS1 /
// GPIO31 RTS1 ALT5 (sem flow control automatico por agora;
// RTS afirmado a mao via AUX_MU_MCR). Consola PL011 intacta.
// Baud 115200 com core clock 250MHz (enable_uart=1): divisor
// = 250000000/(8*115200)-1 = 270. Sem patchram .hcd o chip
// responde ao HCI basico mas sem endereco publico valido nem
// correccoes; ver bt_patchram_stub.
// ============================================================

.equ BT_AUX_ENABLES, 0x04
.equ BT_AUX_MU_IO,   0x40
.equ BT_AUX_MU_IER,  0x44
.equ BT_AUX_MU_IIR,  0x48
.equ BT_AUX_MU_LCR,  0x4C
.equ BT_AUX_MU_MCR,  0x50
.equ BT_AUX_MU_LSR,  0x54
.equ BT_AUX_MU_CNTL, 0x60
.equ BT_AUX_MU_BAUD, 0x68

bt_uart_init:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    // pinos BT -> mini-UART ALT5
    mov     w19, #30
1:  mov     w0, w19
    mov     w1, #2                  // ALT5
    bl      net_gpio_fsel
    add     w19, w19, #1
    cmp     w19, #34
    b.lt    1b
    mov     w0, #33                 // RXD pull-up
    mov     w1, #2
    bl      net_gpio_pull
    mov     w0, #30                 // CTS pull-up
    mov     w1, #2
    bl      net_gpio_pull
    movz    x19, #(NET_AUX_BASE & 0xFFFF)
    movk    x19, #((NET_AUX_BASE >> 16) & 0xFFFF), lsl #16
    movk    x19, #((NET_AUX_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w1, [x19, #BT_AUX_ENABLES]
    orr     w1, w1, #1              // enable mini-UART
    str     w1, [x19, #BT_AUX_ENABLES]
    str     wzr, [x19, #BT_AUX_MU_CNTL]  // RX/TX off p/ configurar
    str     wzr, [x19, #BT_AUX_MU_IER]   // sem interrupcoes
    mov     w1, #3
    str     w1, [x19, #BT_AUX_MU_LCR]    // 8 bits
    mov     w1, #2
    str     w1, [x19, #BT_AUX_MU_MCR]    // RTS afirmado
    mov     w1, #0x06
    str     w1, [x19, #BT_AUX_MU_IIR]    // limpar FIFOs RX/TX
    mov     w1, #270
    str     w1, [x19, #BT_AUX_MU_BAUD]   // 115200 @ core 250MHz
    mov     w1, #3
    str     w1, [x19, #BT_AUX_MU_CNTL]   // RX enable | TX enable
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bt_putc: w0=byte -> w0=0 ok, 1 timeout
bt_putc:
    movz    x1, #(NET_AUX_BASE & 0xFFFF)
    movk    x1, #((NET_AUX_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((NET_AUX_BASE >> 32) & 0xFFFF), lsl #32
    movz    x2, #16960
    movk    x2, #15, lsl #16
1:  ldr     w3, [x1, #BT_AUX_MU_LSR]
    tst     w3, #(1 << 5)           // TX FIFO aceita?
    b.ne    2f
    subs    x2, x2, #1
    b.ne    1b
    mov     w0, #1
    ret
2:  str     w0, [x1, #BT_AUX_MU_IO]
    mov     w0, #0
    ret

// bt_getc_deadline: x0=prazo (ms) -> w0=byte ou -1 timeout
bt_getc_deadline:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0
1:  movz    x1, #(NET_AUX_BASE & 0xFFFF)
    movk    x1, #((NET_AUX_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((NET_AUX_BASE >> 32) & 0xFFFF), lsl #32
    ldr     w2, [x1, #BT_AUX_MU_LSR]
    tst     w2, #1                  // dado disponivel?
    b.eq    2f
    ldr     w0, [x1, #BT_AUX_MU_IO]
    and     w0, w0, #0xFF
    b       bt_getc_ret
2:  bl      net_now_ms
    cmp     x0, x19
    b.lt    1b
    mov     w0, #-1
bt_getc_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// bt_drain_rx: descarta bytes pendentes (max 256, sem esperar)
bt_drain_rx:
    movz    x1, #(NET_AUX_BASE & 0xFFFF)
    movk    x1, #((NET_AUX_BASE >> 16) & 0xFFFF), lsl #16
    movk    x1, #((NET_AUX_BASE >> 32) & 0xFFFF), lsl #32
    mov     w2, #256
1:  ldr     w3, [x1, #BT_AUX_MU_LSR]
    tst     w3, #1
    b.eq    2f
    ldr     w3, [x1, #BT_AUX_MU_IO]
    subs    w2, w2, #1
    b.ne    1b
2:  ret

// ------------------------------------------------------------
// bt_hci_cmd: x0=pacote H4 completo (comeca 0x01) w1=len
// w2=opcode esperado no Command Complete w3=timeout ms
// Devolve w0=0 ok; evento em bt_evt_buf (codigo, len, params)
// e bt_evt_len (bytes apos o 0x04). Eventos diferentes e
// pacotes ACL/SCO sao saltados ate ao prazo.
// ------------------------------------------------------------
bt_hci_cmd:
    stp     x19, x20, [sp, #-48]!
    stp     x21, x22, [sp, #16]
    str     x30, [sp, #32]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    bl      net_now_ms
    add     x22, x0, w3, uxtw       // prazo
    // sem drenar RX: eventos assincronos de pareamento
    // podem ja estar na fila e nao se podem perder
    mov     w0, #0
    str     w0, [sp, #40]           // i
1:  ldr     w0, [sp, #40]
    cmp     w0, w20
    b.ge    bt_hci_wait
    ldrb    w0, [x19, x0]
    bl      bt_putc
    cbnz    w0, bt_hci_fail
    ldr     w0, [sp, #40]
    add     w0, w0, #1
    str     w0, [sp, #40]
    b       1b
bt_hci_wait:
    mov     x0, x22
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    bt_hci_fail
    cmp     w0, #0x04               // evento HCI
    b.eq    bt_hci_event
    cmp     w0, #0x02               // ACL: header 4B, len 16bit
    b.eq    bt_hci_skip_acl
    cmp     w0, #0x03               // SCO: header 3B, len 8bit
    b.eq    bt_hci_skip_sco
    b       bt_hci_wait             // lixo: ressincronizar
bt_hci_skip_acl:
    mov     w0, #0
    str     w0, [sp, #40]
1:  mov     x0, x22
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    bt_hci_fail
    ldr     w1, [sp, #40]
    cmp     w1, #2
    b.ne    2f
    str     w0, [sp, #44]           // len baixo
2:  cmp     w1, #3
    b.ne    3f
    ldr     w2, [sp, #44]
    orr     w2, w2, w0, lsl #8
    str     w2, [sp, #44]
3:  add     w1, w1, #1
    str     w1, [sp, #40]
    cmp     w1, #4
    b.lt    1b
    ldr     w0, [sp, #44]
    b       bt_hci_skip_data
bt_hci_skip_sco:
    mov     w0, #0
    str     w0, [sp, #40]
1:  mov     x0, x22
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    bt_hci_fail
    ldr     w1, [sp, #40]
    cmp     w1, #2
    b.ne    2f
    str     w0, [sp, #44]
2:  add     w1, w1, #1
    str     w1, [sp, #40]
    cmp     w1, #3
    b.lt    1b
    ldr     w0, [sp, #44]
bt_hci_skip_data:
    // w0 = bytes a saltar
    str     w0, [sp, #40]
1:  ldr     w0, [sp, #40]
    cbz     w0, bt_hci_wait
    mov     x0, x22
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    bt_hci_fail
    ldr     w0, [sp, #40]
    sub     w0, w0, #1
    str     w0, [sp, #40]
    b       1b
bt_hci_event:
    // codigo + comprimento + params -> bt_evt_buf
    adrp    x19, bt_evt_buf
    add     x19, x19, :lo12:bt_evt_buf
    mov     x0, x22
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    bt_hci_fail
    strb    w0, [x19]               // codigo do evento
    mov     x0, x22
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    bt_hci_fail
    strb    w0, [x19, #1]           // comprimento dos params
    mov     w20, w0
    cmp     w20, #255
    b.gt    bt_hci_fail
    mov     w0, #0
    str     w0, [sp, #40]
1:  ldr     w0, [sp, #40]
    cmp     w0, w20
    b.ge    2f
    mov     x0, x22
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    bt_hci_fail
    ldr     w1, [sp, #40]
    add     w2, w1, #2
    strb    w0, [x19, x2]
    add     w1, w1, #1
    str     w1, [sp, #40]
    b       1b
2:  add     w0, w20, #2
    adrp    x1, bt_evt_len
    add     x1, x1, :lo12:bt_evt_len
    str     w0, [x1]
    ldrb    w0, [x19]
    cmp     w0, #0x0E               // Command Complete?
    b.eq    3f
    bl      bt_handle_event         // assincrono: tratar, nao perder
    b       bt_hci_wait
3:  nop
    cmp     w20, #3
    b.lt    bt_hci_wait
    ldrb    w0, [x19, #3]           // opcode baixo
    ldrb    w1, [x19, #4]           // opcode alto
    orr     w0, w0, w1, lsl #8
    cmp     w0, w21
    b.ne    bt_hci_wait
    mov     w0, #0
    b       bt_hci_ret
bt_hci_fail:
    mov     w0, #1
bt_hci_ret:
    ldr     x30, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #48
    ret

// ------------------------------------------------------------
// bt_probe: BT_ON via mailbox, mini-UART, HCI Reset,
// Read Local Version, Read BD_ADDR. w0=0 ok, 1 sem resposta.
// ------------------------------------------------------------
bt_probe:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    str     wzr, [x0]
    mov     w0, #128                // BT_ON
    mov     w1, #0
    bl      net_mbox_set_expander_gpio
    str     w0, [sp, #24]
    mov     x0, #20
    bl      delay_ms
    mov     w0, #128
    mov     w1, #1
    bl      net_mbox_set_expander_gpio
    ldr     w1, [sp, #24]
    orr     w0, w0, w1
    adrp    x1, bt_power_ok
    add     x1, x1, :lo12:bt_power_ok
    cmp     w0, #0
    mov     w0, #0
    b.ne    1f
    mov     w0, #1
1:  str     w0, [x1]
    bl      bt_uart_init
    mov     x0, #150                // arranque do chip
    bl      delay_ms
    // HCI Reset: 01 03 0C 00
    adrp    x0, bt_cmd_reset
    add     x0, x0, :lo12:bt_cmd_reset
    mov     w1, #4
    mov     w2, #0x0C03
    mov     w3, #2000
    bl      bt_hci_cmd
    cbnz    w0, bt_probe_fail
    // Read Local Version: 01 01 10 00
    adrp    x0, bt_cmd_version
    add     x0, x0, :lo12:bt_cmd_version
    mov     w1, #4
    mov     w2, #0x1001
    mov     w3, #2000
    bl      bt_hci_cmd
    cbnz    w0, bt_probe_fail
    // params: [2]=n cmds [3-4]=opcode [5]=status [6]=hci ver
    // [7-8]=hci rev [9]=lmp ver [10-11]=fabricante [12-13]=subver
    adrp    x19, bt_evt_buf
    add     x19, x19, :lo12:bt_evt_buf
    adrp    x0, bt_evt_len
    add     x0, x0, :lo12:bt_evt_len
    ldr     w0, [x0]
    cmp     w0, #14
    b.lt    bt_probe_fail
    ldrb    w0, [x19, #6]
    adrp    x1, bt_hci_ver
    add     x1, x1, :lo12:bt_hci_ver
    str     w0, [x1]
    ldrh    w0, [x19, #7]
    adrp    x1, bt_hci_rev
    add     x1, x1, :lo12:bt_hci_rev
    str     w0, [x1]
    ldrb    w0, [x19, #9]
    adrp    x1, bt_lmp_ver
    add     x1, x1, :lo12:bt_lmp_ver
    str     w0, [x1]
    ldrh    w0, [x19, #10]
    adrp    x1, bt_manufacturer
    add     x1, x1, :lo12:bt_manufacturer
    str     w0, [x1]
    ldrh    w0, [x19, #12]
    adrp    x1, bt_lmp_subver
    add     x1, x1, :lo12:bt_lmp_subver
    str     w0, [x1]
    // Read BD_ADDR: 01 09 10 00 (sem patchram pode vir a zero)
    adrp    x0, bt_cmd_bdaddr
    add     x0, x0, :lo12:bt_cmd_bdaddr
    mov     w1, #4
    mov     w2, #0x1009
    mov     w3, #2000
    bl      bt_hci_cmd
    cbnz    w0, 2f                  // nao fatal
    adrp    x0, bt_evt_len
    add     x0, x0, :lo12:bt_evt_len
    ldr     w0, [x0]
    cmp     w0, #12
    b.lt    2f
    // BD_ADDR vem little-endian em params[4..9] = buf[6..11];
    // guardar em ordem de apresentacao (invertido)
    mov     w19, #0
1:  adrp    x0, bt_evt_buf
    add     x0, x0, :lo12:bt_evt_buf
    mov     w1, #11
    sub     w1, w1, w19
    ldrb    w0, [x0, x1]
    adrp    x1, bt_bdaddr
    add     x1, x1, :lo12:bt_bdaddr
    strb    w0, [x1, x19]
    add     w19, w19, #1
    cmp     w19, #6
    b.lt    1b
2:  mov     w0, #1
    adrp    x1, bt_present
    add     x1, x1, :lo12:bt_present
    str     w0, [x1]
    mov     w0, #0
    b       bt_probe_ret
bt_probe_fail:
    mov     w0, #1
bt_probe_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

// ------------------------------------------------------------
// Bluetooth alem do esqueleto (v0.8): patchram + scan HCI.
// O ficheiro BCM43430A1.hcd ja vai na particao 1 da imagem SD
// (RPi-Distro/bluez-firmware, permissao Broadcom com aviso em
// licences/BCM-LEGAL.txt), mas o kernel nao le FAT32: para
// carregar, copia-o para a raiz do PiOSFS (particao 2), ex.
// com tools/mkfs.py ao criar a imagem. Sem o ficheiro, o erro
// diz exatamente isso e o HCI basico continua a funcionar.
// Sequencia Broadcom: Download Minidriver (0xFC2E), registos
// Write RAM (0xFC4C) do .hcd um a um esperando Command
// Complete com status 0, Launch RAM (0xFC4E, ultimo registo),
// espera, HCI Reset, reler BD_ADDR, nome local + descobrivel.
// Baud fica 115200 (lento mas simples; sem flow control por
// hardware provado). Provado em Unicorn com HCI falso
// (tools/test_bluetooth.py); NAO testado em Pi real.
// ------------------------------------------------------------

// bt_hci_cmd_ok: como bt_hci_cmd mas exige status 0 no
// Command Complete. -> w0=0 ok, 1 timeout, 2 status != 0
bt_hci_cmd_ok:
    stp     x19, x30, [sp, #-16]!
    bl      bt_hci_cmd
    cbnz    w0, 9f
    adrp    x0, bt_evt_buf
    add     x0, x0, :lo12:bt_evt_buf
    ldrb    w0, [x0, #5]            // status
    cbz     w0, 8f
    mov     w0, #2
    b       9f
8:  mov     w0, #0
9:  ldp     x19, x30, [sp], #16
    ret

// bt_read_bdaddr -> w0=0 ok (bt_bdaddr atualizado)
bt_read_bdaddr:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, bt_cmd_bdaddr
    add     x0, x0, :lo12:bt_cmd_bdaddr
    mov     w1, #4
    mov     w2, #0x1009
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    cbnz    w0, 9f
    adrp    x0, bt_evt_len
    add     x0, x0, :lo12:bt_evt_len
    ldr     w0, [x0]
    cmp     w0, #12
    b.lt    9f
    mov     w19, #0
1:  adrp    x0, bt_evt_buf
    add     x0, x0, :lo12:bt_evt_buf
    mov     w1, #11
    sub     w1, w1, w19
    ldrb    w0, [x0, x1]
    adrp    x1, bt_bdaddr
    add     x1, x1, :lo12:bt_bdaddr
    strb    w0, [x1, x19]
    add     w19, w19, #1
    cmp     w19, #6
    b.lt    1b
    mov     w0, #0
    b       8f
9:  mov     w0, #1
8:  ldp     x19, x30, [sp], #16
    ret

// bt_hcd_validate: x0=buf w1=len -> w0=0 ok/-1 invalido.
// Registos: opcode LE16 + len8 + params; so 0xFC4C (Write
// RAM) e um 0xFC4E (Launch RAM) final com 4 bytes.
bt_hcd_validate:
    mov     x2, #0                  // offset
    mov     w3, #0                  // registos
    mov     w4, #0                  // ultimo opcode
1:  add     x5, x2, #3
    cmp     x5, x1
    b.gt    9f
    ldrb    w5, [x0, x2]
    add     x6, x2, #1
    ldrb    w6, [x0, x6]
    orr     w5, w5, w6, lsl #8
    mov     w4, w5
    add     x6, x2, #2
    ldrb    w6, [x0, x6]           // param len
    mov     w7, #0xFC4C
    cmp     w5, w7
    b.eq    2f
    mov     w7, #0xFC4E
    cmp     w5, w7
    b.ne    9f
    cmp     w6, #4
    b.ne    9f
2:  add     x2, x2, #3
    add     x2, x2, x6
    cmp     x2, x1
    b.gt    9f
    add     w3, w3, #1
    cmp     x2, x1
    b.lt    1b
    mov     w7, #0xFC4E
    cmp     w4, w7
    b.ne    9f
    cmp     w3, #2
    b.lt    9f
    adrp    x0, bt_hcd_records
    add     x0, x0, :lo12:bt_hcd_records
    str     w3, [x0]
    mov     w0, #0
    ret
9:  mov     w0, #-1
    ret

// bt_patchram_load: x0=buf w1=len -> w0=0 ok, 1 invalido,
// 2 minidriver, 3 registo (bt_patchram_fail_record), 4 reset
bt_patchram_load:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, bt_patchram_loaded
    add     x0, x0, :lo12:bt_patchram_loaded
    ldr     w0, [x0]
    cbnz    w0, 80f                 // ja carregado
    mov     x0, x19
    mov     w1, w20
    bl      bt_hcd_validate
    cbnz    w0, 81f
    // Download Minidriver: 01 2E FC 00
    adrp    x0, bt_cmd_minidriver
    add     x0, x0, :lo12:bt_cmd_minidriver
    mov     w1, #4
    mov     w2, #0xFC2E
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    cbnz    w0, 82f
    mov     x0, #50
    bl      delay_ms
    mov     x21, #0                 // offset
    mov     w22, #0                 // indice do registo
1:  cmp     x21, x20
    b.ge    2f
    ldrb    w2, [x19, x21]
    add     x0, x21, #1
    ldrb    w3, [x19, x0]
    orr     w23, w2, w3, lsl #8     // opcode
    add     x0, x21, #2
    ldrb    w2, [x19, x0]           // param len
    // montar H4: 01 + registo (3+len)
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    mov     w1, #1
    strb    w1, [x0]
    add     w1, w2, #3
    str     w1, [sp, #88]           // len total H4
    mov     w3, #0
11: cmp     w3, w1
    b.ge    12f
    add     x4, x21, x3
    ldrb    w4, [x19, x4]
    add     x5, x0, #1
    strb    w4, [x5, x3]
    add     w3, w3, #1
    b       11b
12: mov     x0, x0
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    ldr     w1, [sp, #88]
    mov     w2, w23
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    cbnz    w0, 83f
    ldr     w1, [sp, #88]
    sub     w1, w1, #1
    add     x21, x21, x1
    add     w22, w22, #1
    b       1b
2:  mov     x0, #250                // arranque do patchram
    bl      delay_ms
    adrp    x0, bt_cmd_reset
    add     x0, x0, :lo12:bt_cmd_reset
    mov     w1, #4
    mov     w2, #0x0C03
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    cbnz    w0, 84f
    bl      bt_read_bdaddr          // endereco publico real
    mov     w1, #1
    adrp    x0, bt_patchram_loaded
    add     x0, x0, :lo12:bt_patchram_loaded
    str     w1, [x0]
    bl      bt_set_name_discoverable
80: mov     w0, #0
    b       8f
81: mov     w0, #1
    b       8f
82: mov     w0, #2
    b       8f
83: adrp    x0, bt_patchram_fail_record
    add     x0, x0, :lo12:bt_patchram_fail_record
    str     w22, [x0]
    mov     w0, #3
    b       8f
84: mov     w0, #4
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_set_name_discoverable: nome "PiOS-ASM" + scan enable.
// Falha aqui nao e fatal (devolve w0!=0, quem chama ignora).
bt_set_name_discoverable:
    stp     x19, x30, [sp, #-16]!
    adrp    x19, bt_cmd_buf
    add     x19, x19, :lo12:bt_cmd_buf
    mov     x0, x19
    mov     w1, #0
    mov     x2, #252
    bl      net_memset
    mov     w0, #1
    strb    w0, [x19]
    mov     w0, #0x13
    strb    w0, [x19, #1]
    mov     w0, #0x0C
    strb    w0, [x19, #2]
    mov     w0, #248
    strb    w0, [x19, #3]
    adrp    x0, str_bt_name
    add     x0, x0, :lo12:str_bt_name
    add     x1, x19, #4
    mov     w2, #0
1:  ldrb    w3, [x0, x2]
    cbz     w3, 2f
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  mov     x0, x19
    mov     w1, #252
    mov     w2, #0x0C13
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    // Write Scan Enable = 3 (inquiry+page scan)
    adrp    x0, bt_cmd_scan_enable
    add     x0, x0, :lo12:bt_cmd_scan_enable
    mov     w1, #5
    mov     w2, #0x0C1A
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    ldp     x19, x30, [sp], #16
    ret

// bt_load_patchram_file: le BCM43430A1.hcd do PiOSFS e carrega.
// -> w0=0 ok, 1 ficheiro em falta, outro=erro do load
bt_load_patchram_file:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, bt_patchram_loaded
    add     x0, x0, :lo12:bt_patchram_loaded
    ldr     w0, [x0]
    cbnz    w0, 80f
    adrp    x0, str_bt_hcd_name
    add     x0, x0, :lo12:str_bt_hcd_name
    adrp    x1, bt_hcd_buf
    add     x1, x1, :lo12:bt_hcd_buf
    movz    w2, #40960
    bl      fs_read_file
    cmp     w0, #0
    b.le    81f
    mov     w19, w0
    adrp    x0, msg_bt_patch_start
    add     x0, x0, :lo12:msg_bt_patch_start
    bl      print_string
    mov     w0, w19
    bl      print_dec
    adrp    x0, msg_bt_patch_start2
    add     x0, x0, :lo12:msg_bt_patch_start2
    bl      print_string
    adrp    x0, bt_hcd_buf
    add     x0, x0, :lo12:bt_hcd_buf
    mov     w1, w19
    bl      bt_patchram_load
    mov     w20, w0
    cbnz    w0, 82f
    adrp    x0, msg_bt_patch_ok
    add     x0, x0, :lo12:msg_bt_patch_ok
    bl      print_string
    adrp    x0, bt_bdaddr
    add     x0, x0, :lo12:bt_bdaddr
    bl      net_print_mac
    mov     w0, #'\n'
    bl      putc
80: mov     w0, #0
    b       8f
81: adrp    x0, msg_bt_hcd_missing
    add     x0, x0, :lo12:msg_bt_hcd_missing
    bl      print_string
    mov     w0, #1
    b       8f
82: adrp    x0, msg_bt_patch_fail
    add     x0, x0, :lo12:msg_bt_patch_fail
    bl      print_string
    mov     w0, w20
    bl      print_dec
    adrp    x0, msg_bt_patch_fail2
    add     x0, x0, :lo12:msg_bt_patch_fail2
    bl      print_string
    adrp    x0, bt_patchram_fail_record
    add     x0, x0, :lo12:bt_patchram_fail_record
    ldr     w0, [x0]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    mov     w0, w20
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_read_event: x0=prazo ms -> w0=codigo evento ou -1.
// Evento em bt_evt_buf/bt_evt_len (como bt_hci_cmd).
bt_read_event:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                 // prazo
1:  mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #0x04
    b.eq    2f
    cmp     w0, #0x02               // ACL: saltar
    b.eq    3f
    cmp     w0, #0x03               // SCO: saltar
    b.eq    4f
    b       1b
3:  mov     w20, #4
    b       5f
4:  mov     w20, #3
5:  mov     w21, #0
    str     wzr, [sp, #88]          // len dados
51: cmp     w21, w20
    b.ge    52f
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    cmp     w20, #4
    b.ne    53f
    cmp     w21, #2
    b.ne    54f
    str     w0, [sp, #88]
    b       53f
54: cmp     w21, #3
    b.ne    53f
    ldr     w1, [sp, #88]
    orr     w1, w1, w0, lsl #8
    str     w1, [sp, #88]
53: cmp     w20, #3
    b.ne    55f
    cmp     w21, #2
    b.ne    55f
    str     w0, [sp, #88]
55: add     w21, w21, #1
    b       51b
52: ldr     w20, [sp, #88]
56: cbz     w20, 1b
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    sub     w20, w20, #1
    b       56b
2:  adrp    x20, bt_evt_buf
    add     x20, x20, :lo12:bt_evt_buf
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    strb    w0, [x20]
    mov     w21, w0                 // codigo
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    strb    w0, [x20, #1]
    mov     w20, w0                 // len params (reuso)
    cmp     w20, #255
    b.gt    9f
    mov     w1, #0
    str     w21, [sp, #88]
21: cmp     w1, w20
    b.ge    22f
    str     w1, [sp, #92]
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    ldr     w1, [sp, #92]
    adrp    x2, bt_evt_buf
    add     x2, x2, :lo12:bt_evt_buf
    add     x2, x2, #2
    strb    w0, [x2, x1]
    add     w1, w1, #1
    b       21b
22: add     w0, w20, #2
    adrp    x1, bt_evt_len
    add     x1, x1, :lo12:bt_evt_len
    str     w0, [x1]
    ldr     w0, [sp, #88]
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_scan_record: regista/imprime um resultado.
// x0=addr LE, w1=classe, w2=rssi, w3=psrm, w4=clock offset
bt_scan_record:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    mov     w21, w2
    mov     w23, w3
    mov     w24, w4
    mov     x0, x19
    bl      bt_scan_find
    cbnz    x0, 2f                  // duplicado: atualizar
    adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    ldr     w22, [x0]
    cmp     w22, #8
    b.ge    9f
    mov     w0, #80
    mul     w0, w22, w0
    adrp    x25, bt_scan_table
    add     x25, x25, :lo12:bt_scan_table
    add     x25, x25, x0
    mov     x0, x25
    mov     w1, #0
    mov     x2, #80
    bl      net_memset
    mov     x0, x25
    mov     x1, x19
    mov     x2, #6
    bl      net_memcpy
    add     w22, w22, #1
    adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    str     w22, [x0]
    b       3f
2:  mov     x25, x0
    b       4f
3:  // imprimir so na primeira vez
    adrp    x0, msg_bt_found
    add     x0, x0, :lo12:msg_bt_found
    bl      print_string
    mov     w1, #5
31: ldrb    w0, [x19, x1]
    str     w1, [sp, #88]
    bl      net_print_hex8
    ldr     w1, [sp, #88]
    cbz     w1, 32f
    mov     w0, #':'
    bl      putc
    ldr     w1, [sp, #88]
    sub     w1, w1, #1
    b       31b
32: adrp    x0, msg_bt_class
    add     x0, x0, :lo12:msg_bt_class
    bl      print_string
    mov     w0, w20
    bl      net_print_hex16
    mov     w0, #' '
    bl      putc
    mov     w0, w20
    bl      bt_class_type_name
    bl      print_string
    cmp     w21, #0
    b.eq    33f
    adrp    x0, msg_bt_rssi
    add     x0, x0, :lo12:msg_bt_rssi
    bl      print_string
    mov     w0, w21
    sxtw    x0, w0
    cmp     x0, #0
    b.ge    34f
    mov     w0, #'-'
    bl      putc
    neg     w0, w21
34: bl      print_dec
33: mov     w0, #'
'
    bl      putc
4:  str     w20, [x25, #8]
    cmp     w21, #0
    b.eq    41f
    str     w21, [x25, #12]
41: strb    w23, [x25, #7]
    strh    w24, [x25, #68]
    // pareado?
    mov     x0, x19
    bl      bt_bond_find
    cbz     x0, 9f
    ldrb    w0, [x25, #6]
    orr     w0, w0, #1
    strb    w0, [x25, #6]
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_scan: inquiry HCI (~8 s), imprime dispositivos.
// -> w0=n encontrados ou -1 erro
bt_scan:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    str     wzr, [x0]
    bl      bt_drain_rx
    // Inquiry: 01 01 04 05 33 8B 9E 06 00 (LAP GIAC, 7.68 s)
    adrp    x19, bt_cmd_inquiry
    add     x19, x19, :lo12:bt_cmd_inquiry
    mov     w20, #0
1:  cmp     w20, #9
    b.ge    2f
    ldrb    w0, [x19, x20]
    str     w20, [sp, #88]
    bl      bt_putc
    ldr     w20, [sp, #88]
    cbnz    w0, 91f
    add     w20, w20, #1
    b       1b
2:  bl      net_now_ms
    movz    x1, #12000
    add     x21, x0, x1         // prazo total
3:  bl      uart_try_getc
    cmp     w0, #'q'
    b.eq    4f
    cmp     w0, #27
    b.ne    5f
4:  adrp    x0, bt_cmd_inquiry_cancel
    add     x0, x0, :lo12:bt_cmd_inquiry_cancel
    mov     w1, #4
    mov     w2, #0x0402
    mov     w3, #2000
    bl      bt_hci_cmd
    b       8f
5:  mov     x0, x21
    bl      bt_read_event
    cmp     w0, #0
    b.lt    8f                      // timeout: fim
    cmp     w0, #0x01               // Inquiry Complete
    b.eq    8f
    cmp     w0, #0x02               // Inquiry Result
    b.eq    6f
    cmp     w0, #0x22               // Result with RSSI
    b.eq    6f
    cmp     w0, #0x2F               // Extended Inquiry Result
    b.eq    7f
    b       3b                       // Command Status etc: ignorar
6:  // params: [2]=num, cada 14B a partir de [3].
    // 0x02: addr6 psrm1 reservado2 classe3 clock2
    // 0x22: addr6 psrm1 reservado1 classe3 clock2 rssi1
    adrp    x19, bt_evt_buf
    add     x19, x19, :lo12:bt_evt_buf
    ldrb    w20, [x19, #2]
    mov     w1, #0
    str     w20, [sp, #88]
61: ldr     w20, [sp, #88]
    cmp     w1, w20
    b.ge    3b
    str     w1, [sp, #92]
    mov     w2, #14
    mul     w2, w1, w2
    add     x0, x19, #3
    add     x0, x0, x2              // addr
    ldrb    w3, [x0, #6]           // psrm
    ldrb    w4, [x19]
    cmp     w4, #0x22
    b.eq    63f
    add     x5, x0, #9              // classe 0x02
    ldrh    w4, [x0, #12]          // clock
    mov     w2, #0                  // sem RSSI
    b       65f
63: add     x5, x0, #8              // classe 0x22
    ldrh    w4, [x0, #11]
    ldrsb   w2, [x0, #13]           // RSSI
65: ldrb    w1, [x5]
    ldrb    w6, [x5, #1]
    orr     w1, w1, w6, lsl #8
    ldrb    w6, [x5, #2]
    orr     w1, w1, w6, lsl #16
    bl      bt_scan_record
    ldr     w1, [sp, #92]
    add     w1, w1, #1
    b       61b
7:  // Extended: addr[3] psrm+6 classe+8 clock+11 rssi+13
    // EIR em +14 (estruturas AD: len,tipo,dados)
    adrp    x19, bt_evt_buf
    add     x19, x19, :lo12:bt_evt_buf
    add     x0, x19, #3
    ldrb    w3, [x0, #6]
    ldrh    w4, [x0, #11]
    ldrsb   w2, [x0, #13]
    add     x2, x0, #8
    ldrb    w1, [x2]
    ldrb    w5, [x2, #1]
    orr     w1, w1, w5, lsl #8
    ldrb    w5, [x2, #2]
    orr     w1, w1, w5, lsl #16
    str     x0, [sp, #88]
    bl      bt_scan_record
    // nome no EIR (tipo 0x08 curto / 0x09 completo)
    ldr     x19, [sp, #88]
    mov     x0, x19
    bl      bt_scan_find
    cbz     x0, 3b
    mov     x20, x0                 // entrada
    add     x26, x19, #14           // EIR (x21 = prazo)
    mov     w22, #0                 // offset EIR
71: cmp     w22, #240
    b.ge    3b
    ldrb    w0, [x26, x22]          // len
    cbz     w0, 3b
    add     w1, w22, #1
    cmp     w1, #240
    b.ge    3b
    ldrb    w1, [x26, x1]           // tipo
    cmp     w1, #0x09
    b.eq    72f
    cmp     w1, #0x08
    b.ne    73f
72: sub     w23, w0, #1             // len do nome
    cmp     w23, #31
    b.le    74f
    mov     w23, #31
74: mov     w24, #0
75: cmp     w24, w23
    b.ge    76f
    add     w1, w22, #2
    add     w1, w1, w24
    ldrb    w0, [x26, x1]
    add     x1, x20, #16
    strb    w0, [x1, x24]
    add     w24, w24, #1
    b       75b
76: add     x0, x20, #16
    strb    wzr, [x0, x23]
    ldrb    w0, [x20, #6]
    orr     w0, w0, #4
    strb    w0, [x20, #6]
    b       3b
73: add     w22, w22, w0
    add     w22, w22, #1
    b       71b
8:  adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    ldr     w0, [x0]
    b       9f
91: mov     w0, #-1
9:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

cmd_bt_patch:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbnz    w0, 1f
    bl      bt_probe
    cbnz    w0, 2f
1:  bl      bt_load_patchram_file
    bl      bt_status_print
    b       3f
2:  adrp    x0, msg_bt_none
    add     x0, x0, :lo12:msg_bt_none
    bl      print_string
3:  ldp     x29, x30, [sp], #16
    ret

cmd_bt_scan:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbnz    w0, 1f
    bl      bt_probe
    cbnz    w0, 3f
1:  bl      bt_load_patchram_file   // melhor esforco
    adrp    x0, msg_bt_scanning
    add     x0, x0, :lo12:msg_bt_scanning
    bl      print_string
    bl      bt_scan
    mov     w19, w0
    bl      bt_scan_names           // nome remoto de cada um
    adrp    x0, msg_bt_scan_done
    add     x0, x0, :lo12:msg_bt_scan_done
    bl      print_string
    mov     w0, w19
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       4f
3:  adrp    x0, msg_bt_none
    add     x0, x0, :lo12:msg_bt_none
    bl      print_string
4:  ldp     x19, x30, [sp], #16
    ret

// ------------------------------------------------------------
// Bluetooth pareamento/perfis (v0.8), por cima do HCI acima.
//
// API para a tela de Configuracoes (settings.S) e shell:
//   bt_power_on() -> 0 ok / 1 sem resposta HCI
//     probe + patchram (melhor esforco) + controlador pronto
//     p/ parear: SSP ligado, autenticacao ligada, nome
//     PiOS-ASM, descobrivel/conectavel, classe computador.
//   bt_power_off() -> 0; scan off, desconecta, BT_ON=0.
//   bt_set_discoverable(w0=0/1) -> 0 ok / !=0 erro HCI
//   bt_scan() -> n ou -1 (tabela bt_scan_table, ver abaixo)
//   bt_scan_names() -> pede o nome remoto de cada achado
//   bt_pair(x0=addr LE 6B, x1=PIN ASCII ou 0) -> codigos BT_*
//     Create Connection + autenticacao + encriptacao,
//     tratando PIN legado, SSP (Just Works; passkey fica em
//     bt_pair_passkey), Link Key Request/Notification.
//     PIN 0 = "0000" (fone/caixa legados). Confirmacao SSP:
//     se existir bt_pair_confirm(addr,passkey)->1/0 (weak,
//     definido por settings.S), e ele que decide; sem ele,
//     aceita (Just Works, sem MITM: conferir o aparelho).
//   bt_connect(x0=addr) -> BT_* (reconecta pareado c/ chave)
//   bt_disconnect(x0=addr) -> 0 ok / 1 nao ligado
//   bt_unpair(x0=addr) -> 0 (apaga chave local+controlador)
//   bt_service(w0=timeout ms) -> codigo do evento ou -1
//     Processa 1 evento assincrono: aceita ligacoes/pareamento
//     de entrada (telefone a parear com o Pi), guarda chaves.
//     Chamar em ciclo na tela de Bluetooth enquanto visivel.
//   bt_bond_count, bt_bond_table (pareados), bt_scan_count,
//     bt_scan_table (achados): entradas de 80 bytes:
//       +0  addr LE (6B; apresentar invertido)
//       +6  flags: bit0 pareado, bit1 ligado, bit2 nome valido
//       +7  page scan repetition mode
//       +8  classe do dispositivo (u32, 3B uteis)
//       +12 RSSI (i32; 0 = desconhecido)
//       +16 nome (32B, ASCII, terminado em 0)
//       +48 link key (16B; so na tabela de pareados)
//       +64 handle ACL (u16), +66 tipo da chave,
//       +68 clock offset (u16), +70 autenticado, +71 encriptado
//   bt_class_type_name(w0=classe) -> x0=texto do tipo
//   Persistencia: bt_bonds_export(x0=buf,w1=max) -> bytes;
//     bt_bonds_import(x0=buf,w1=len) -> 0/-1. Formato proprio
//     com magic/versao/checksum. Apos parear/desparear chama
//     bt_bonds_changed() se settings.S o definir (weak):
//     e ai que a frente de preferencias grava o export.
//   Perfis: bt_hid_connect(x0=addr) L2CAP PSM 0x11/0x13 +
//     bt_hid_poll(w0=timeout ms) -> bytes do relatorio em
//     bt_hid_report (teclado/rato/controle HID).
//     bt_a2dp_connect(x0=addr) L2CAP PSM 0x19 + AVDTP
//     Discover/GetCapabilities: devolve 3 = sinalizacao OK
//     mas SEM audio (falta codec SBC; nao fingir som).
//
// Codigos BT_*: 0 ok, 1 sem controlador, 2 timeout,
// 3 recusado/erro HCI (bt_pair_error = status HCI),
// 4 desconectado durante, 5 sem chave guardada (connect).
// Provado em Unicorn com HCI falso (tools/test_bluetooth.py):
// sequencias de comandos/eventos, nao o radio. NAO testado
// em Pi real nem com fone/caixa/telefone fisicos.
// ------------------------------------------------------------

.equ BT_OK, 0
.equ BT_ERR_NOCTRL, 1
.equ BT_ERR_TIMEOUT, 2
.equ BT_ERR_HCI, 3
.equ BT_ERR_DISCONN, 4
.equ BT_ERR_NOKEY, 5
.equ BT_MAX_DEV, 8
.equ BT_DEV_SIZE, 80

.weak bt_bonds_changed
.weak bt_pair_confirm

// bt_send_h4: x0=buf w1=len -> w0=0 ok/1 timeout UART
bt_send_h4:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    mov     w21, #0
1:  cmp     w21, w20
    b.ge    8f
    ldrb    w0, [x19, x21]
    bl      bt_putc
    cbnz    w0, 9f
    add     w21, w21, #1
    b       1b
8:  mov     w0, #0
    b       7f
9:  mov     w0, #1
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_cmd_build: w0=opcode w1=param len -> x0=bt_cmd_buf
// (cabecalho H4 pronto; params em bt_cmd_buf+4)
bt_cmd_build:
    adrp    x2, bt_cmd_buf
    add     x2, x2, :lo12:bt_cmd_buf
    mov     w3, #1
    strb    w3, [x2]
    strb    w0, [x2, #1]
    lsr     w3, w0, #8
    strb    w3, [x2, #2]
    strb    w1, [x2, #3]
    mov     x0, x2
    ret

// bt_simple_cmd: w0=opcode w1=param byte -> bt_hci_cmd_ok
bt_simple_cmd:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     w20, w1
    mov     w1, #1
    bl      bt_cmd_build
    strb    w20, [x0, #4]
    mov     w1, #5
    mov     w2, w19
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_dev_find: x0=tabela w1=count x2=addr -> x0=entrada ou 0
bt_dev_find:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    mov     x21, x2
    mov     w22, #0
1:  cmp     w22, w20
    b.ge    9f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w22, w0
    add     x23, x19, x0
    mov     x0, x23
    mov     x1, x21
    mov     x2, #6
    bl      net_mem_eq
    cbnz    w0, 8f
    add     w22, w22, #1
    b       1b
8:  mov     x0, x23
    b       7f
9:  mov     x0, #0
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_bond_find: x0=addr -> x0=entrada ou 0
bt_bond_find:
    stp     x19, x30, [sp, #-16]!
    mov     x2, x0
    adrp    x0, bt_bond_table
    add     x0, x0, :lo12:bt_bond_table
    adrp    x1, bt_bond_count
    add     x1, x1, :lo12:bt_bond_count
    ldr     w1, [x1]
    bl      bt_dev_find
    ldp     x19, x30, [sp], #16
    ret

// bt_scan_find: x0=addr -> x0=entrada ou 0
bt_scan_find:
    stp     x19, x30, [sp, #-16]!
    mov     x2, x0
    adrp    x0, bt_scan_table
    add     x0, x0, :lo12:bt_scan_table
    adrp    x1, bt_scan_count
    add     x1, x1, :lo12:bt_scan_count
    ldr     w1, [x1]
    bl      bt_dev_find
    ldp     x19, x30, [sp], #16
    ret

// bt_bond_upsert: x0=addr -> x0=entrada (cria se preciso,
// copiando classe/nome do scan) ou 0 se tabela cheia
bt_bond_upsert:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    bl      bt_bond_find
    cbnz    x0, 8f
    adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w20, [x0]
    cmp     w20, #BT_MAX_DEV
    b.ge    9f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w20, w0
    adrp    x21, bt_bond_table
    add     x21, x21, :lo12:bt_bond_table
    add     x21, x21, x0
    mov     x0, x21
    mov     w1, #0
    mov     x2, #BT_DEV_SIZE
    bl      net_memset
    mov     x0, x21
    mov     x1, x19
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #1
    strb    w0, [x21, #6]           // pareado
    add     w20, w20, #1
    adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    str     w20, [x0]
    // classe/nome/RSSI do scan, se la estiver
    mov     x0, x19
    bl      bt_scan_find
    cbz     x0, 1f
    mov     x22, x0
    ldr     w0, [x22, #8]
    str     w0, [x21, #8]
    ldr     w0, [x22, #12]
    str     w0, [x21, #12]
    add     x0, x21, #16
    add     x1, x22, #16
    mov     x2, #32
    bl      net_memcpy
    ldrb    w0, [x22, #6]
    and     w0, w0, #4
    ldrb    w1, [x21, #6]
    orr     w1, w1, w0
    strb    w1, [x21, #6]
    ldrb    w0, [x22, #7]
    strb    w0, [x21, #7]
    ldrh    w0, [x22, #68]
    strh    w0, [x21, #68]
1:  mov     x0, x21
    b       7f
8:  b       7f
9:  mov     x0, #0
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_bonds_notify: avisa a persistencia (weak, se existir)
bt_bonds_notify:
    adrp    x0, bt_bonds_changed
    add     x0, x0, :lo12:bt_bonds_changed
    cbz     x0, 9f
    b       bt_bonds_changed
9:  ret

// bt_bonds_export: x0=buf w1=max -> w0=bytes ou 0
bt_bonds_export:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w21, [x0]
    mov     w0, #72
    mul     w0, w21, w0
    add     w22, w0, #16            // header12 + checksum4
    cmp     w20, w22
    b.lt    9f
    mov     x0, x19
    mov     w1, #0
    mov     x2, x22
    bl      net_memset
    adrp    x0, str_bt_bonds_magic
    add     x0, x0, :lo12:str_bt_bonds_magic
    mov     x1, x19
    mov     w2, #0
1:  cmp     w2, #8
    b.ge    2f
    ldrb    w3, [x0, x2]
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  strb    w21, [x19, #8]
    mov     w23, #0                 // i
3:  cmp     w23, w21
    b.ge    4f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w23, w0
    adrp    x24, bt_bond_table
    add     x24, x24, :lo12:bt_bond_table
    add     x24, x24, x0            // origem
    mov     w0, #72
    mul     w0, w23, w0
    add     x25, x19, #12
    add     x25, x25, x0            // destino
    mov     x0, x25
    mov     x1, x24
    mov     x2, #6
    bl      net_memcpy              // addr
    ldr     w0, [x24, #8]
    str     w0, [x25, #8]           // classe (+6..7 zero)
    add     x0, x25, #12
    add     x1, x24, #16
    mov     x2, #32
    bl      net_memcpy              // nome
    add     x0, x25, #44
    add     x1, x24, #48
    mov     x2, #16
    bl      net_memcpy              // link key
    ldrb    w0, [x24, #66]
    strb    w0, [x25, #60]          // tipo da chave
    add     w23, w23, #1
    b       3b
4:  // checksum: soma de bytes antes dos ultimos 4
    mov     w0, #0
    mov     w1, #0
    sub     w2, w22, #4
5:  cmp     w1, w2
    b.ge    6f
    ldrb    w3, [x19, x1]
    add     w0, w0, w3
    add     w1, w1, #1
    b       5b
6:  sub     w2, w22, #4
    str     w0, [x19, x2]
    mov     w0, w22
    b       7f
9:  mov     w0, #0
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_bonds_import: x0=buf w1=len -> w0=0 ok/-1 invalido
bt_bonds_import:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w20, w1
    cmp     w20, #16
    b.lt    9f
    adrp    x0, str_bt_bonds_magic
    add     x0, x0, :lo12:str_bt_bonds_magic
    mov     x1, x19
    mov     x2, #8
    bl      net_mem_eq
    cbz     w0, 9f
    ldrb    w21, [x19, #8]
    cmp     w21, #BT_MAX_DEV
    b.gt    9f
    mov     w0, #72
    mul     w0, w21, w0
    add     w0, w0, #16
    cmp     w0, w20
    b.ne    9f
    mov     w0, #0
    mov     w1, #0
    sub     w2, w20, #4
1:  cmp     w1, w2
    b.ge    2f
    ldrb    w3, [x19, x1]
    add     w0, w0, w3
    add     w1, w1, #1
    b       1b
2:  sub     w2, w20, #4
    ldr     w3, [x19, x2]
    cmp     w0, w3
    b.ne    9f
    adrp    x0, bt_bond_table
    add     x0, x0, :lo12:bt_bond_table
    mov     w1, #0
    mov     x2, #(BT_MAX_DEV * BT_DEV_SIZE)
    bl      net_memset
    mov     w23, #0
3:  cmp     w23, w21
    b.ge    4f
    mov     w0, #72
    mul     w0, w23, w0
    add     x24, x19, #12
    add     x24, x24, x0
    mov     w0, #BT_DEV_SIZE
    mul     w0, w23, w0
    adrp    x25, bt_bond_table
    add     x25, x25, :lo12:bt_bond_table
    add     x25, x25, x0
    mov     x0, x25
    mov     x1, x24
    mov     x2, #6
    bl      net_memcpy
    mov     w0, #1
    strb    w0, [x25, #6]
    ldr     w0, [x24, #8]
    str     w0, [x25, #8]
    add     x0, x25, #16
    add     x1, x24, #12
    mov     x2, #32
    bl      net_memcpy
    ldrb    w0, [x25, #16]
    cbz     w0, 31f
    mov     w0, #5
    strb    w0, [x25, #6]
31: add     x0, x25, #48
    add     x1, x24, #44
    mov     x2, #16
    bl      net_memcpy
    ldrb    w0, [x24, #60]
    strb    w0, [x25, #66]
    add     w23, w23, #1
    b       3b
4:  adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    str     w21, [x0]
    mov     w0, #0
    b       7f
9:  mov     w0, #-1
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_class_type_name: w0=classe -> x0=texto (tipo principal)
bt_class_type_name:
    lsr     w0, w0, #8
    and     w0, w0, #0x1F
    cmp     w0, #1
    b.eq    1f
    cmp     w0, #2
    b.eq    2f
    cmp     w0, #3
    b.eq    3f
    cmp     w0, #4
    b.eq    4f
    cmp     w0, #5
    b.eq    5f
    cmp     w0, #6
    b.eq    6f
    cmp     w0, #7
    b.eq    7f
    cmp     w0, #8
    b.eq    8f
    cmp     w0, #9
    b.eq    9f
    adrp    x0, str_bt_type_unknown
    add     x0, x0, :lo12:str_bt_type_unknown
    ret
1:  adrp    x0, str_bt_type_computer
    add     x0, x0, :lo12:str_bt_type_computer
    ret
2:  adrp    x0, str_bt_type_phone
    add     x0, x0, :lo12:str_bt_type_phone
    ret
3:  adrp    x0, str_bt_type_network
    add     x0, x0, :lo12:str_bt_type_network
    ret
4:  adrp    x0, str_bt_type_audio
    add     x0, x0, :lo12:str_bt_type_audio
    ret
5:  adrp    x0, str_bt_type_peripheral
    add     x0, x0, :lo12:str_bt_type_peripheral
    ret
6:  adrp    x0, str_bt_type_imaging
    add     x0, x0, :lo12:str_bt_type_imaging
    ret
7:  adrp    x0, str_bt_type_wearable
    add     x0, x0, :lo12:str_bt_type_wearable
    ret
8:  adrp    x0, str_bt_type_toy
    add     x0, x0, :lo12:str_bt_type_toy
    ret
9:  adrp    x0, str_bt_type_health
    add     x0, x0, :lo12:str_bt_type_health
    ret

// bt_set_discoverable: w0=0/1
bt_set_discoverable:
    stp     x19, x30, [sp, #-16]!
    cbz     w0, 1f
    mov     w1, #3
    b       2f
1:  mov     w1, #0
2:  mov     w0, #0x0C1A
    bl      bt_simple_cmd
    ldp     x19, x30, [sp], #16
    ret

// bt_controller_init: SSP+auth+classe+nome+descobrivel
bt_controller_init:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, #0                 // erros
    // Set Event Mask: tudo ligado (8 bytes FF)
    mov     w0, #0x0C01
    mov     w1, #8
    bl      bt_cmd_build
    mov     w1, #0xFF
    mov     w2, #0
1:  cmp     w2, #8
    b.ge    2f
    add     x3, x0, #4
    strb    w1, [x3, x2]
    add     w2, w2, #1
    b       1b
2:  mov     w1, #12
    mov     w2, #0x0C01
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    add     w19, w19, w0
    mov     w0, #0x0C56             // Write Simple Pairing Mode=1
    mov     w1, #1
    bl      bt_simple_cmd
    add     w19, w19, w0
    mov     w0, #0x0C20             // Write Authentication Enable=1
    mov     w1, #1
    bl      bt_simple_cmd
    add     w19, w19, w0
    // Write Class of Device: computador (0x0C0104 LE)
    mov     w0, #0x0C24
    mov     w1, #3
    bl      bt_cmd_build
    mov     w1, #0x04
    strb    w1, [x0, #4]
    mov     w1, #0x01
    strb    w1, [x0, #5]
    mov     w1, #0x0C
    strb    w1, [x0, #6]
    mov     w1, #7
    mov     w2, #0x0C24
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    add     w19, w19, w0
    bl      bt_set_name_discoverable
    add     w19, w19, w0
    // Read Buffer Size (ACL MTU p/ L2CAP)
    mov     w0, #0x1005
    mov     w1, #0
    bl      bt_cmd_build
    mov     w1, #4
    mov     w2, #0x1005
    mov     w3, #2000
    bl      bt_hci_cmd_ok
    cbnz    w0, 3f
    adrp    x0, bt_evt_buf
    add     x0, x0, :lo12:bt_evt_buf
    ldrh    w1, [x0, #6]
    adrp    x2, bt_acl_mtu
    add     x2, x2, :lo12:bt_acl_mtu
    str     w1, [x2]
3:  mov     w0, w19
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_power_on / bt_power_off
bt_power_on:
    stp     x19, x30, [sp, #-16]!
    adrp    x0, bt_enabled
    add     x0, x0, :lo12:bt_enabled
    ldr     w0, [x0]
    cbnz    w0, 8f
    bl      bt_probe
    cbnz    w0, 9f
    bl      bt_load_patchram_file   // melhor esforco
    bl      bt_controller_init
    mov     w0, #1
    adrp    x1, bt_enabled
    add     x1, x1, :lo12:bt_enabled
    str     w0, [x1]
8:  mov     w0, #0
    b       7f
9:  mov     w0, #1
7:  ldp     x19, x30, [sp], #16
    ret

bt_power_off:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbz     w0, 1f
    mov     w0, #0
    bl      bt_set_discoverable
    // desconectar pareados ligados
    mov     w19, #0
2:  adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    1f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w19, w0
    adrp    x20, bt_bond_table
    add     x20, x20, :lo12:bt_bond_table
    add     x20, x20, x0
    ldrb    w0, [x20, #6]
    tst     w0, #2
    b.eq    3f
    mov     x0, x20
    bl      bt_disconnect
3:  add     w19, w19, #1
    b       2b
1:  mov     w0, #128                // BT_ON=0
    mov     w1, #0
    bl      net_mbox_set_expander_gpio
    adrp    x0, bt_enabled
    add     x0, x0, :lo12:bt_enabled
    str     wzr, [x0]
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    str     wzr, [x0]
    adrp    x0, bt_patchram_loaded
    add     x0, x0, :lo12:bt_patchram_loaded
    str     wzr, [x0]
    mov     w0, #0
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_addr_reply_cmd: w0=opcode, x1=addr, w2=extra len
// (params extra ja em bt_cmd_buf+10) -> envia e espera CC
bt_addr_reply_cmd:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    mov     w21, w2
    add     w1, w21, #6
    bl      bt_cmd_build
    add     x0, x0, #4
    mov     x1, x20
    mov     x2, #6
    bl      net_memcpy
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    add     w1, w21, #10
    mov     w2, w19
    mov     w3, #3000
    bl      bt_hci_cmd_ok
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_handle_event: processa bt_evt_buf (evento ja lido).
// -> w0=codigo. Respostas sobrescrevem bt_evt_buf, por isso
// os parametros sao copiados p/ a pilha primeiro.
bt_handle_event:
    stp     x19, x20, [sp, #-160]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    // copiar evento p/ sp+96 (max 64B uteis)
    adrp    x0, bt_evt_buf
    add     x0, x0, :lo12:bt_evt_buf
    add     x1, sp, #96
    mov     w2, #0
1:  cmp     w2, #64
    b.ge    2f
    ldrb    w3, [x0, x2]
    strb    w3, [x1, x2]
    add     w2, w2, #1
    b       1b
2:  add     x19, sp, #96            // copia
    ldrb    w20, [x19]              // codigo
    adrp    x0, bt_last_event
    add     x0, x0, :lo12:bt_last_event
    str     w20, [x0]
    cmp     w20, #0x0F              // Command Status
    b.ne    10f
    ldrb    w0, [x19, #2]
    adrp    x1, bt_last_cmd_status
    add     x1, x1, :lo12:bt_last_cmd_status
    str     w0, [x1]
    ldrh    w0, [x19, #5]
    adrp    x1, bt_last_cmd_opcode
    add     x1, x1, :lo12:bt_last_cmd_opcode
    str     w0, [x1]
    b       99f
10: cmp     w20, #0x03              // Connection Complete
    b.ne    11f
    ldrb    w0, [x19, #2]           // status
    adrp    x1, bt_pair_error
    add     x1, x1, :lo12:bt_pair_error
    str     w0, [x1]
    cbnz    w0, 99f
    add     x0, x19, #5             // addr
    bl      bt_bond_upsert
    cbz     x0, 99f
    mov     x21, x0
    ldrh    w0, [x19, #3]           // handle
    strh    w0, [x21, #64]
    ldrb    w0, [x21, #6]
    orr     w0, w0, #3
    strb    w0, [x21, #6]
    ldrb    w0, [x19, #12]          // encryption enabled
    strb    w0, [x21, #71]
    b       99f
11: cmp     w20, #0x05              // Disconnection Complete
    b.ne    12f
    ldrh    w21, [x19, #3]          // handle
    mov     w22, #0
111:adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w0, [x0]
    cmp     w22, w0
    b.ge    99f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w22, w0
    adrp    x23, bt_bond_table
    add     x23, x23, :lo12:bt_bond_table
    add     x23, x23, x0
    ldrh    w0, [x23, #64]
    cmp     w0, w21
    b.ne    112f
    ldrb    w0, [x23, #6]
    bic     w0, w0, #2
    strb    w0, [x23, #6]
    strh    wzr, [x23, #64]
    strb    wzr, [x23, #70]
    strb    wzr, [x23, #71]
112:add     w22, w22, #1
    b       111b
12: cmp     w20, #0x18              // Link Key Notification
    b.ne    13f
    add     x0, x19, #2             // addr
    bl      bt_bond_upsert
    cbz     x0, 99f
    mov     x21, x0
    add     x0, x21, #48
    add     x1, x19, #8
    mov     x2, #16
    bl      net_memcpy
    ldrb    w0, [x19, #24]          // key type
    strb    w0, [x21, #66]
    ldrb    w0, [x21, #6]
    orr     w0, w0, #1
    strb    w0, [x21, #6]
    bl      bt_bonds_notify
    b       99f
13: cmp     w20, #0x16              // PIN Code Request
    b.ne    14f
    // params extra: pin_len + pin[16]
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    add     x0, x0, #10
    mov     w1, #0
    mov     x2, #17
    bl      net_memset
    adrp    x0, bt_pair_pin_len
    add     x0, x0, :lo12:bt_pair_pin_len
    ldr     w21, [x0]
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    strb    w21, [x0, #10]
    add     x0, x0, #11
    adrp    x1, bt_pair_pin
    add     x1, x1, :lo12:bt_pair_pin
    mov     x2, x21
    bl      net_memcpy
    mov     w0, #0x040D             // PIN Code Request Reply
    add     x1, x19, #2
    mov     w2, #17
    bl      bt_addr_reply_cmd
    b       99f
14: cmp     w20, #0x17              // Link Key Request
    b.ne    15f
    add     x0, x19, #2
    bl      bt_bond_find
    cbz     x0, 141f
    mov     x21, x0
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    add     x0, x0, #10
    add     x1, x21, #48
    mov     x2, #16
    bl      net_memcpy
    // chave toda zero = sem chave
    mov     w0, #0
    mov     w1, #0
142:cmp     w1, #16
    b.ge    143f
    add     x2, x21, #48
    ldrb    w3, [x2, x1]
    orr     w0, w0, w3
    add     w1, w1, #1
    b       142b
143:cbz     w0, 141f
    mov     w0, #0x040B             // Link Key Request Reply
    add     x1, x19, #2
    mov     w2, #16
    bl      bt_addr_reply_cmd
    b       99f
141:mov     w0, #0x040C            // Negative Reply
    add     x1, x19, #2
    mov     w2, #0
    bl      bt_addr_reply_cmd
    b       99f
15: cmp     w20, #0x31              // IO Capability Request
    b.ne    16f
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    mov     w1, #3                  // NoInputNoOutput
    strb    w1, [x0, #10]
    strb    wzr, [x0, #11]          // OOB nao
    mov     w1, #4                  // general bonding, sem MITM
    strb    w1, [x0, #12]
    mov     w0, #0x042B
    add     x1, x19, #2
    mov     w2, #3
    bl      bt_addr_reply_cmd
    b       99f
16: cmp     w20, #0x33              // User Confirmation Request
    b.ne    17f
    ldr     w21, [x19, #8]          // passkey numerico
    adrp    x0, bt_pair_passkey
    add     x0, x0, :lo12:bt_pair_passkey
    str     w21, [x0]
    adrp    x0, bt_pair_confirm
    add     x0, x0, :lo12:bt_pair_confirm
    cbz     x0, 161f                // sem UI: Just Works aceita
    add     x0, x19, #2
    mov     w1, w21
    bl      bt_pair_confirm
    cbz     w0, 162f
161:mov     w0, #0x042C            // Confirmation Reply
    b       163f
162:mov     w0, #0x042D            // Negative Reply
163:add     x1, x19, #2
    mov     w2, #0
    bl      bt_addr_reply_cmd
    b       99f
17: cmp     w20, #0x34              // User Passkey Request
    b.ne    18f
    adrp    x0, bt_pair_passkey_input
    add     x0, x0, :lo12:bt_pair_passkey_input
    ldr     w21, [x0]
    cmp     w21, #0
    b.lt    171f
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    str     w21, [x0, #10]
    mov     w0, #0x042E
    add     x1, x19, #2
    mov     w2, #4
    bl      bt_addr_reply_cmd
    b       99f
171:mov     w0, #0x042F
    add     x1, x19, #2
    mov     w2, #0
    bl      bt_addr_reply_cmd
    b       99f
18: cmp     w20, #0x36              // Simple Pairing Complete
    b.ne    19f
    ldrb    w0, [x19, #2]
    adrp    x1, bt_pair_ssp_status
    add     x1, x1, :lo12:bt_pair_ssp_status
    str     w0, [x1]
    adrp    x1, bt_pair_error
    add     x1, x1, :lo12:bt_pair_error
    str     w0, [x1]
    b       99f
19: cmp     w20, #0x06              // Authentication Complete
    b.ne    20f
    ldrb    w21, [x19, #2]           // status
    adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    str     w21, [x0]
    ldrh    w22, [x19, #3]          // handle
    mov     w23, #0
191:adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    99f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w23, w0
    adrp    x24, bt_bond_table
    add     x24, x24, :lo12:bt_bond_table
    add     x24, x24, x0
    ldrh    w0, [x24, #64]
    cmp     w0, w22
    b.ne    192f
    cbz     w21, 193f
    strb    wzr, [x24, #70]
    b       99f
193:mov     w0, #1
    strb    w0, [x24, #70]
    b       99f
192:add     w23, w23, #1
    b       191b
20: cmp     w20, #0x08              // Encryption Change
    b.ne    21f
    ldrb    w21, [x19, #2]
    adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    str     w21, [x0]
    ldrh    w22, [x19, #3]
    mov     w23, #0
201:adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w0, [x0]
    cmp     w23, w0
    b.ge    99f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w23, w0
    adrp    x24, bt_bond_table
    add     x24, x24, :lo12:bt_bond_table
    add     x24, x24, x0
    ldrh    w0, [x24, #64]
    cmp     w0, w22
    b.ne    202f
    ldrb    w0, [x19, #5]
    strb    w0, [x24, #71]
    b       99f
202:add     w23, w23, #1
    b       201b
21: cmp     w20, #0x07              // Remote Name Complete
    b.ne    22f
    ldrb    w0, [x19, #2]
    cbnz    w0, 99f
    add     x0, x19, #3             // addr
    bl      bt_scan_find
    mov     x21, x0
    add     x0, x19, #3
    bl      bt_bond_find
    mov     x22, x0
    // nome em +9 (248B); copiar ate 31 p/ scan e bond
    mov     w23, #0
211:cmp     w23, #31
    b.ge    212f
    add     x0, x19, #9
    ldrb    w0, [x0, x23]
    cbz     w0, 212f
    cbz     x21, 213f
    add     x1, x21, #16
    strb    w0, [x1, x23]
213:cbz     x22, 214f
    add     x1, x22, #16
    strb    w0, [x1, x23]
214:add     w23, w23, #1
    b       211b
212:cbz     x21, 215f
    add     x0, x21, #16
    strb    wzr, [x0, x23]
    ldrb    w0, [x21, #6]
    orr     w0, w0, #4
    strb    w0, [x21, #6]
215:cbz     x22, 99f
    add     x0, x22, #16
    strb    wzr, [x0, x23]
    ldrb    w0, [x22, #6]
    orr     w0, w0, #4
    strb    w0, [x22, #6]
    b       99f
22: cmp     w20, #0x04              // Connection Request (entrada)
    b.ne    99f
    adrp    x0, bt_accept_incoming
    add     x0, x0, :lo12:bt_accept_incoming
    ldr     w0, [x0]
    cbz     w0, 221f
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    strb    wzr, [x0, #10]          // role: remain slave
    mov     w0, #0x0409             // Accept Connection Request
    add     x1, x19, #2
    mov     w2, #1
    bl      bt_addr_reply_cmd
    b       99f
221:adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    mov     w1, #0x0F               // reason: unacceptable BD_ADDR
    strb    w1, [x0, #10]
    mov     w0, #0x040A             // Reject Connection Request
    add     x1, x19, #2
    mov     w2, #1
    bl      bt_addr_reply_cmd
99: mov     w0, w20
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #160
    ret

// bt_service: w0=timeout ms -> codigo do evento ou -1
bt_service:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      net_now_ms
    add     x0, x0, w19, uxtw
    bl      bt_read_event
    cmp     w0, #0
    b.lt    9f
    bl      bt_handle_event
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_remote_name: x0=addr -> 0 ok / !=0
bt_remote_name:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     w0, #0x0419
    mov     w1, #10
    bl      bt_cmd_build
    add     x0, x0, #4
    mov     x1, x19
    mov     x2, #6
    bl      net_memcpy
    mov     x0, x19
    bl      bt_scan_find
    mov     w21, #0                  // psrm
    mov     w22, #0                  // clock offset
    cbz     x0, 1f
    ldrb    w21, [x0, #7]
    ldrh    w22, [x0, #68]
1:  adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    strb    w21, [x0, #10]
    strb    wzr, [x0, #11]
    orr     w22, w22, #0x8000
    strh    w22, [x0, #12]
    mov     x0, x0
    mov     w1, #14
    bl      bt_send_h4
    cbnz    w0, 9f
    bl      net_now_ms
    movz    x1, #10000
    add     x20, x0, x1
2:  mov     x0, x20
    bl      bt_read_event
    cmp     w0, #0
    b.lt    9f
    mov     w21, w0
    bl      bt_handle_event
    cmp     w21, #0x07
    b.ne    2b
    adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    // status guardado? remote name usa bt_last_event; reler:
    mov     w0, #0
    b       8f
9:  mov     w0, #1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_scan_names: nome remoto de cada achado sem nome
bt_scan_names:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, #0
1:  adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    8f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w19, w0
    adrp    x20, bt_scan_table
    add     x20, x20, :lo12:bt_scan_table
    add     x20, x20, x0
    ldrb    w0, [x20, #6]
    tst     w0, #4
    b.ne    2f
    mov     x0, x20
    bl      bt_remote_name
2:  add     w19, w19, #1
    b       1b
8:  mov     w0, #0
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_pair_common: x0=addr x1=pin ou 0 w2=exigir chave
bt_pair_common:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0                 // addr
    mov     x20, x1                 // pin
    mov     w21, w2                 // exigir chave
    // PIN guardado p/ o handler (default 0000)
    adrp    x0, bt_pair_pin
    add     x0, x0, :lo12:bt_pair_pin
    mov     w1, #0
    mov     x2, #16
    bl      net_memset
    cbz     x20, 1f
    mov     w22, #0
11: cmp     w22, #16
    b.ge    12f
    ldrb    w0, [x20, x22]
    cbz     w0, 12f
    adrp    x1, bt_pair_pin
    add     x1, x1, :lo12:bt_pair_pin
    strb    w0, [x1, x22]
    add     w22, w22, #1
    b       11b
12: b       2f
1:  adrp    x0, str_bt_default_pin
    add     x0, x0, :lo12:str_bt_default_pin
    adrp    x1, bt_pair_pin
    add     x1, x1, :lo12:bt_pair_pin
    mov     w22, #4
    mov     w0, #0
13: cmp     w0, #4
    b.ge    2f
    adrp    x2, str_bt_default_pin
    add     x2, x2, :lo12:str_bt_default_pin
    ldrb    w3, [x2, x0]
    strb    w3, [x1, x0]
    add     w0, w0, #1
    b       13b
2:  adrp    x0, bt_pair_pin_len
    add     x0, x0, :lo12:bt_pair_pin_len
    str     w22, [x0]
    // passkey numerico do PIN, se so digitos
    mov     w23, #0
    mov     w24, #0
21: cmp     w24, w22
    b.ge    22f
    adrp    x0, bt_pair_pin
    add     x0, x0, :lo12:bt_pair_pin
    ldrb    w0, [x0, x24]
    cmp     w0, #'0'
    b.lt    23f
    cmp     w0, #'9'
    b.gt    23f
    sub     w0, w0, #'0'
    mov     w1, #10
    mul     w23, w23, w1
    add     w23, w23, w0
    add     w24, w24, #1
    b       21b
23: mov     w23, #-1
22: adrp    x0, bt_pair_passkey_input
    add     x0, x0, :lo12:bt_pair_passkey_input
    str     w23, [x0]
    bl      bt_power_on
    cbnz    w0, 91f
    mov     x0, x19
    bl      bt_bond_find
    mov     x25, x0                 // bond ou 0
    cbz     w21, 3f
    cbz     x25, 95f
    // exigir chave nao-zero
    mov     w0, #0
    mov     w1, #0
31: cmp     w1, #16
    b.ge    32f
    add     x2, x25, #48
    ldrb    w3, [x2, x1]
    orr     w0, w0, w3
    add     w1, w1, #1
    b       31b
32: cbz     w0, 95f
3:  cbz     x25, 33f
    ldrb    w0, [x25, #6]
    tst     w0, #2
    b.ne    80f                     // ja ligado
33: adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    str     wzr, [x0]
    adrp    x0, bt_pair_ssp_status
    add     x0, x0, :lo12:bt_pair_ssp_status
    mov     w1, #-1
    str     w1, [x0]
    // Create Connection 0x0405: addr, packet type 0xCC18,
    // psrm, reserved, clock offset|0x8000, role switch=1
    mov     w0, #0x0405
    mov     w1, #13
    bl      bt_cmd_build
    add     x0, x0, #4
    mov     x1, x19
    mov     x2, #6
    bl      net_memcpy
    mov     x0, x19
    bl      bt_scan_find
    mov     w26, #0
    mov     w27, #0
    cbz     x0, 34f
    ldrb    w26, [x0, #7]
    ldrh    w27, [x0, #68]
34: adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    mov     w1, #0x18
    strb    w1, [x0, #10]
    mov     w1, #0xCC
    strb    w1, [x0, #11]
    strb    w26, [x0, #12]
    strb    wzr, [x0, #13]
    orr     w27, w27, #0x8000
    strh    w27, [x0, #14]
    mov     w1, #1
    strb    w1, [x0, #16]
    bl      bt_drain_rx
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    mov     w1, #17
    bl      bt_send_h4
    cbnz    w0, 91f
    bl      net_now_ms
    movz    x1, #45000
    add     x28, x0, x1             // prazo total
    mov     w26, #0                 // fase: 0 ligar 1 auth 2 enc
4:  // eventos podem ter sido tratados dentro de bt_hci_cmd
    // (respostas a IO cap/confirmacao): conferir o estado
    mov     x0, x19
    bl      bt_bond_find
    mov     x25, x0
    cbz     x25, 47f
    ldrb    w0, [x25, #71]
    cbnz    w0, 80f                 // encriptado: feito
    ldrb    w0, [x25, #70]
    cbz     w0, 48f
    cmp     w26, #2
    b.ge    47f
    mov     w26, #2
    ldrh    w0, [x25, #64]
    bl      bt_encrypt_request
    b       47f
48: ldrb    w0, [x25, #6]
    tst     w0, #2
    b.eq    47f
    cbnz    w26, 47f
    mov     w26, #1
    ldrh    w0, [x25, #64]
    bl      bt_auth_request
47: mov     x0, x28
    bl      bt_read_event
    cmp     w0, #0
    b.lt    92f
    mov     w27, w0
    bl      bt_handle_event
    cmp     w27, #0x0F              // Command Status
    b.ne    41f
    adrp    x0, bt_last_cmd_status
    add     x0, x0, :lo12:bt_last_cmd_status
    ldr     w0, [x0]
    cbz     w0, 4b
    adrp    x1, bt_pair_error
    add     x1, x1, :lo12:bt_pair_error
    str     w0, [x1]
    b       93f
41: cmp     w27, #0x03              // Connection Complete
    b.ne    42f
    adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    ldr     w0, [x0]
    cbnz    w0, 93f
    mov     x0, x19
    bl      bt_bond_find
    mov     x25, x0
    cbz     x25, 93f
    // autenticar
    mov     w26, #1
    ldrh    w0, [x25, #64]
    bl      bt_auth_request
    b       4b
42: cmp     w27, #0x06              // Authentication Complete
    b.ne    43f
    adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    ldr     w0, [x0]
    cbnz    w0, 93f
    cbz     x25, 44f
    ldrb    w0, [x25, #71]
    cbnz    w0, 80f                 // ja encriptado
44: mov     w26, #2
    ldrh    w0, [x25, #64]
    bl      bt_encrypt_request
    b       4b
43: cmp     w27, #0x08              // Encryption Change
    b.ne    45f
    adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    ldr     w0, [x0]
    cbnz    w0, 93f
    b       80f
45: cmp     w27, #0x36              // SSP Complete
    b.ne    46f
    adrp    x0, bt_pair_ssp_status
    add     x0, x0, :lo12:bt_pair_ssp_status
    ldr     w0, [x0]
    cbnz    w0, 93f
    b       4b
46: cmp     w27, #0x05              // Disconnection Complete
    b.ne    4b
    b       94f
80: mov     w0, #BT_OK
    b       7f
91: mov     w0, #BT_ERR_NOCTRL
    b       7f
92: mov     w0, #BT_ERR_TIMEOUT
    b       7f
93: mov     w0, #BT_ERR_HCI
    b       7f
94: mov     w0, #BT_ERR_DISCONN
    b       7f
95: mov     w0, #BT_ERR_NOKEY
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_auth_request: w0=handle (envia, nao espera: o loop trata)
bt_auth_request:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     w0, #0x0411
    mov     w1, #2
    bl      bt_cmd_build
    strh    w19, [x0, #4]
    mov     w1, #6
    bl      bt_send_h4
    ldp     x19, x30, [sp], #16
    ret

// bt_encrypt_request: w0=handle
bt_encrypt_request:
    stp     x19, x30, [sp, #-16]!
    mov     w19, w0
    mov     w0, #0x0413
    mov     w1, #3
    bl      bt_cmd_build
    strh    w19, [x0, #4]
    mov     w1, #1
    strb    w1, [x0, #6]
    mov     w1, #7
    bl      bt_send_h4
    ldp     x19, x30, [sp], #16
    ret

bt_pair:
    mov     w2, #0
    b       bt_pair_common

bt_connect:
    mov     x1, #0
    mov     w2, #1
    b       bt_pair_common

// bt_disconnect: x0=addr
bt_disconnect:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    bl      bt_bond_find
    cbz     x0, 9f
    mov     x19, x0
    ldrb    w0, [x19, #6]
    tst     w0, #2
    b.eq    9f
    mov     w0, #0x0406
    mov     w1, #3
    bl      bt_cmd_build
    ldrh    w1, [x19, #64]
    strh    w1, [x0, #4]
    mov     w1, #0x13               // remote user terminated
    strb    w1, [x0, #6]
    mov     w1, #7
    bl      bt_send_h4
    // esperar Disconnection Complete ate 5 s (best effort)
    bl      net_now_ms
    movz    x1, #5000
    add     x20, x0, x1
1:  mov     x0, x20
    bl      bt_read_event
    cmp     w0, #0
    b.lt    8f
    mov     w21, w0
    bl      bt_handle_event
    cmp     w21, #0x05
    b.ne    1b
8:  mov     w0, #0
    b       7f
9:  mov     w0, #1
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_unpair: x0=addr -> 0
bt_unpair:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    mov     x0, x19
    bl      bt_disconnect
    // Delete Stored Link Key no controlador (best effort)
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, bt_cmd_buf
    add     x0, x0, :lo12:bt_cmd_buf
    strb    wzr, [x0, #10]          // delete so este
    mov     w0, #0x0C12
    mov     x1, x19
    mov     w2, #1
    bl      bt_addr_reply_cmd
1:  mov     x0, x19
    bl      bt_bond_find
    cbz     x0, 8f
    mov     x20, x0
    // compactar a tabela
    adrp    x0, bt_bond_table
    add     x0, x0, :lo12:bt_bond_table
    sub     x0, x20, x0
    mov     w1, #BT_DEV_SIZE
    udiv    w21, w0, w1             // indice
    adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w22, [x0]
2:  add     w0, w21, #1
    cmp     w0, w22
    b.ge    3f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w21, w0
    adrp    x23, bt_bond_table
    add     x23, x23, :lo12:bt_bond_table
    add     x23, x23, x0
    add     x24, x23, #BT_DEV_SIZE
    mov     x0, x23
    mov     x1, x24
    mov     x2, #BT_DEV_SIZE
    bl      net_memcpy
    add     w21, w21, #1
    b       2b
3:  sub     w22, w22, #1
    adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    str     w22, [x0]
    bl      bt_bonds_notify
8:  mov     w0, #0
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// ---------- L2CAP minimo (sinalizacao) ----------
// bt_read_packet: x0=prazo -> w0=tipo H4 (2 ACL) ou -1.
// Eventos sao tratados pelo handler e a espera continua.
// ACL em bt_pkt_buf: handle u16, len u16, dados L2CAP.
bt_read_packet:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
1:  mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    cmp     w0, #0x04
    b.ne    2f
    // evento: ler via bt_read_event nao da (ja consumimos o
    // 0x04); ler codigo+len+params a mao p/ bt_evt_buf
    adrp    x20, bt_evt_buf
    add     x20, x20, :lo12:bt_evt_buf
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    strb    w0, [x20]
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    strb    w0, [x20, #1]
    mov     w21, w0
    mov     w22, #0
11: cmp     w22, w21
    b.ge    12f
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    add     x1, x20, #2
    strb    w0, [x1, x22]
    add     w22, w22, #1
    b       11b
12: add     w0, w21, #2
    adrp    x1, bt_evt_len
    add     x1, x1, :lo12:bt_evt_len
    str     w0, [x1]
    bl      bt_handle_event
    b       1b
2:  cmp     w0, #0x02
    b.ne    1b                      // SCO/lixo: ressincronizar
    adrp    x20, bt_pkt_buf
    add     x20, x20, :lo12:bt_pkt_buf
    mov     w21, #0
21: cmp     w21, #4
    b.ge    22f
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    strb    w0, [x20, x21]
    add     w21, w21, #1
    b       21b
22: ldrh    w22, [x20, #2]          // len dados
    cmp     w22, #1000
    b.gt    9f
    mov     w21, #0
23: cmp     w21, w22
    b.ge    24f
    mov     x0, x19
    bl      bt_getc_deadline
    cmp     w0, #0
    b.lt    9f
    add     x1, x20, #4
    strb    w0, [x1, x21]
    add     w21, w21, #1
    b       23b
24: add     w0, w22, #4
    adrp    x1, bt_pkt_len
    add     x1, x1, :lo12:bt_pkt_len
    str     w0, [x1]
    mov     w0, #2
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_acl_send: w0=handle w1=cid x2=dados w3=len
bt_acl_send:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     w20, w1
    mov     x21, x2
    mov     w22, w3
    adrp    x23, bt_acl_buf
    add     x23, x23, :lo12:bt_acl_buf
    mov     w0, #2
    strb    w0, [x23]
    orr     w0, w19, #0x2000        // PB=10 (primeiro/nao flush)
    strh    w0, [x23, #1]
    add     w0, w22, #4
    strh    w0, [x23, #3]           // len ACL
    strh    w22, [x23, #5]          // len L2CAP
    strh    w20, [x23, #7]          // CID
    add     x0, x23, #9
    mov     x1, x21
    mov     x2, x22
    bl      net_memcpy
    mov     x0, x23
    add     w1, w22, #9
    bl      bt_send_h4
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_l2cap_signal: w0=handle w1=codigo w2=id x3=params w4=len
bt_l2cap_signal:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    adrp    x20, bt_sig_buf
    add     x20, x20, :lo12:bt_sig_buf
    strb    w1, [x20]
    strb    w2, [x20, #1]
    strh    w4, [x20, #2]
    add     x0, x20, #4
    mov     x1, x3
    mov     x2, x4
    str     w4, [sp, #88]
    bl      net_memcpy
    mov     w0, w19
    mov     w1, #1                  // CID sinalizacao
    mov     x2, x20
    ldr     w3, [sp, #88]
    add     w3, w3, #4
    bl      bt_acl_send
    ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_l2cap_connect: w0=handle w1=psm w2=scid -> w0=dcid/-1
bt_l2cap_connect:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0                 // handle
    mov     w20, w1                 // psm
    mov     w21, w2                 // scid
    adrp    x0, bt_l2cap_id
    add     x0, x0, :lo12:bt_l2cap_id
    ldr     w22, [x0]
    add     w22, w22, #1
    and     w22, w22, #0xFF
    cbnz    w22, 1f
    mov     w22, #1
1:  str     w22, [x0]
    adrp    x0, bt_sig_params
    add     x0, x0, :lo12:bt_sig_params
    strh    w20, [x0]
    strh    w21, [x0, #2]
    mov     w0, w19
    mov     w1, #0x02               // Connection Request
    mov     w2, w22
    adrp    x3, bt_sig_params
    add     x3, x3, :lo12:bt_sig_params
    mov     w4, #4
    bl      bt_l2cap_signal
    bl      net_now_ms
    movz    x1, #10000
    add     x23, x0, x1
    mov     w24, #0                 // dcid
    mov     w25, #0                 // config nosso feito
2:  mov     x0, x23
    bl      bt_read_packet
    cmp     w0, #0
    b.lt    9f
    adrp    x0, bt_pkt_buf
    add     x0, x0, :lo12:bt_pkt_buf
    ldrh    w1, [x0, #6]            // CID (dados em +8)
    cmp     w1, #1
    b.ne    2b
    ldrb    w1, [x0, #8]            // codigo sinalizacao
    cmp     w1, #0x03               // Connection Response
    b.ne    3f
    ldrh    w24, [x0, #12]          // dcid
    ldrh    w1, [x0, #16]           // result
    cbnz    w1, 9f
    // Configuration Request: MTU 672
    adrp    x0, bt_sig_params
    add     x0, x0, :lo12:bt_sig_params
    strh    w24, [x0]
    strh    wzr, [x0, #2]
    mov     w1, #1                  // opcao MTU
    strb    w1, [x0, #4]
    mov     w1, #2
    strb    w1, [x0, #5]
    mov     w1, #672
    strh    w1, [x0, #6]
    add     w22, w22, #1
    mov     w0, w19
    mov     w1, #0x04
    mov     w2, w22
    adrp    x3, bt_sig_params
    add     x3, x3, :lo12:bt_sig_params
    mov     w4, #8
    bl      bt_l2cap_signal
    b       2b
3:  cmp     w1, #0x05               // Configuration Response
    b.ne    4f
    ldrh    w1, [x0, #14]           // result (dcid+flags+result)
    cbnz    w1, 9f
    mov     w25, #1
    cbnz    w24, 8f
    b       2b
4:  cmp     w1, #0x04               // Config Request do par
    b.ne    2b
    ldrb    w26, [x0, #9]           // id do par
    ldrh    w27, [x0, #12]          // scid do par (=nosso dcid
                                    // na perspetiva dele)
    adrp    x0, bt_sig_params
    add     x0, x0, :lo12:bt_sig_params
    strh    w27, [x0]
    strh    wzr, [x0, #2]
    strh    wzr, [x0, #4]           // result success
    mov     w0, w19
    mov     w1, #0x05
    mov     w2, w26
    adrp    x3, bt_sig_params
    add     x3, x3, :lo12:bt_sig_params
    mov     w4, #6
    bl      bt_l2cap_signal
    b       2b
8:  mov     w0, w24
    b       7f
9:  mov     w0, #-1
7:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_profile_handle: x0=addr -> w0=handle ACL ou -1
// (liga/parea se preciso: bt_connect, senao bt_pair)
bt_profile_handle:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     x19, x0
    bl      bt_bond_find
    cbz     x0, 1f
    ldrb    w1, [x0, #6]
    tst     w1, #2
    b.eq    1f
    ldrh    w0, [x0, #64]
    b       8f
1:  mov     x0, x19
    bl      bt_connect
    cbz     w0, 2f
    mov     x0, x19
    mov     x1, #0
    bl      bt_pair
    cbnz    w0, 9f
2:  mov     x0, x19
    bl      bt_bond_find
    cbz     x0, 9f
    ldrh    w0, [x0, #64]
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_hid_connect: x0=addr -> 0 ok / 1 falha
bt_hid_connect:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    bl      bt_profile_handle
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0
    adrp    x0, bt_hid_handle
    add     x0, x0, :lo12:bt_hid_handle
    str     w19, [x0]
    mov     w0, w19
    mov     w1, #0x11               // HID control
    mov     w2, #0x40
    bl      bt_l2cap_connect
    cmp     w0, #0
    b.lt    9f
    adrp    x1, bt_hid_ctrl_cid
    add     x1, x1, :lo12:bt_hid_ctrl_cid
    str     w0, [x1]
    mov     w0, w19
    mov     w1, #0x13               // HID interrupt
    mov     w2, #0x41
    bl      bt_l2cap_connect
    cmp     w0, #0
    b.lt    9f
    adrp    x1, bt_hid_int_cid
    add     x1, x1, :lo12:bt_hid_int_cid
    str     w0, [x1]
    mov     w0, #0
    b       8f
9:  mov     w0, #1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_hid_poll: w0=timeout ms -> bytes em bt_hid_report ou -1
bt_hid_poll:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    bl      net_now_ms
    add     x20, x0, w19, uxtw
1:  mov     x0, x20
    bl      bt_read_packet
    cmp     w0, #0
    b.lt    9f
    adrp    x0, bt_pkt_buf
    add     x0, x0, :lo12:bt_pkt_buf
    ldrh    w1, [x0, #6]            // CID
    cmp     w1, #0x41               // nosso SCID interrupt
    b.ne    1b
    ldrh    w21, [x0, #4]           // len L2CAP
    cmp     w21, #64
    b.le    2f
    mov     w21, #64
2:  adrp    x0, bt_hid_report
    add     x0, x0, :lo12:bt_hid_report
    adrp    x1, bt_pkt_buf
    add     x1, x1, :lo12:bt_pkt_buf
    add     x1, x1, #8
    mov     x2, x21
    bl      net_memcpy
    adrp    x0, bt_hid_report_len
    add     x0, x0, :lo12:bt_hid_report_len
    str     w21, [x0]
    mov     w0, w21
    b       8f
9:  mov     w0, #-1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// bt_a2dp_connect: x0=addr -> 0 impossivel aqui (sem SBC),
// 1 falha, 3 sinalizacao AVDTP OK sem audio (ver cabecalho)
bt_a2dp_connect:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    bl      bt_profile_handle
    cmp     w0, #0
    b.lt    9f
    mov     w19, w0
    adrp    x0, bt_a2dp_handle
    add     x0, x0, :lo12:bt_a2dp_handle
    str     w19, [x0]
    mov     w0, w19
    mov     w1, #0x19               // A2DP PSM
    mov     w2, #0x42
    bl      bt_l2cap_connect
    cmp     w0, #0
    b.lt    9f
    mov     w20, w0                 // dcid sinalizacao
    adrp    x0, bt_a2dp_cid
    add     x0, x0, :lo12:bt_a2dp_cid
    str     w20, [x0]
    // AVDTP Discover: label1, cmd, signal 0x01
    adrp    x0, bt_sig_buf
    add     x0, x0, :lo12:bt_sig_buf
    mov     w1, #0x10
    strb    w1, [x0]
    mov     w1, #0x01
    strb    w1, [x0, #1]
    mov     w0, w19
    mov     w1, w20
    adrp    x2, bt_sig_buf
    add     x2, x2, :lo12:bt_sig_buf
    mov     w3, #2
    bl      bt_acl_send
    bl      net_now_ms
    movz    x1, #8000
    add     x21, x0, x1
1:  mov     x0, x21
    bl      bt_read_packet
    cmp     w0, #0
    b.lt    9f
    adrp    x0, bt_pkt_buf
    add     x0, x0, :lo12:bt_pkt_buf
    ldrh    w1, [x0, #6]
    cmp     w1, #0x42
    b.ne    1b
    ldrb    w1, [x0, #8]            // header AVDTP
    and     w2, w1, #3
    cmp     w2, #2                  // accept
    b.ne    9f
    ldrb    w1, [x0, #9]            // signal
    cmp     w1, #0x01
    b.ne    1b
    // endpoints a partir de +10, 2B cada; procurar sink
    ldrh    w22, [x0, #4]           // len L2CAP
    mov     w23, #10
    mov     w24, #0                 // seid sink
2:  add     w1, w23, #2
    sub     w2, w22, #0
    add     w2, w2, #8              // fim em bt_pkt_buf
    cmp     w1, w2
    b.gt    3f
    adrp    x0, bt_pkt_buf
    add     x0, x0, :lo12:bt_pkt_buf
    ldrb    w1, [x0, x23]
    add     w3, w23, #1
    ldrb    w3, [x0, x3]
    and     w4, w3, #8              // tsep: 1=sink
    cbz     w4, 21f
    lsr     w24, w1, #2
    and     w24, w24, #0x3F
    b       3f
21: add     w23, w23, #2
    b       2b
3:  cbz     w24, 9f
    adrp    x0, bt_a2dp_seid
    add     x0, x0, :lo12:bt_a2dp_seid
    str     w24, [x0]
    // Get Capabilities do endpoint sink
    adrp    x0, bt_sig_buf
    add     x0, x0, :lo12:bt_sig_buf
    mov     w1, #0x20
    strb    w1, [x0]
    mov     w1, #0x02
    strb    w1, [x0, #1]
    lsl     w1, w24, #2
    strb    w1, [x0, #2]
    mov     w0, w19
    mov     w1, w20
    adrp    x2, bt_sig_buf
    add     x2, x2, :lo12:bt_sig_buf
    mov     w3, #3
    bl      bt_acl_send
    bl      net_now_ms
    movz    x1, #8000
    add     x21, x0, x1
4:  mov     x0, x21
    bl      bt_read_packet
    cmp     w0, #0
    b.lt    9f
    adrp    x0, bt_pkt_buf
    add     x0, x0, :lo12:bt_pkt_buf
    ldrh    w1, [x0, #6]
    cmp     w1, #0x42
    b.ne    4b
    ldrb    w1, [x0, #8]
    and     w2, w1, #3
    cmp     w2, #2
    b.ne    9f
    ldrb    w1, [x0, #9]
    cmp     w1, #0x02
    b.ne    4b
    // capacidades guardadas p/ a frente de audio (SBC)
    ldrh    w22, [x0, #4]
    sub     w22, w22, #2
    cmp     w22, #64
    b.le    5f
    mov     w22, #64
5:  adrp    x0, bt_a2dp_caps
    add     x0, x0, :lo12:bt_a2dp_caps
    adrp    x1, bt_pkt_buf
    add     x1, x1, :lo12:bt_pkt_buf
    add     x1, x1, #10
    mov     x2, x22
    bl      net_memcpy
    adrp    x0, bt_a2dp_caps_len
    add     x0, x0, :lo12:bt_a2dp_caps_len
    str     w22, [x0]
    mov     w0, #1
    adrp    x1, bt_a2dp_state
    add     x1, x1, :lo12:bt_a2dp_state
    str     w0, [x1]                // 1 = sinalizacao, sem audio
    mov     w0, #3
    b       8f
9:  mov     w0, #1
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// cmd_bt_list: pareados + achados (shell/Settings reutiliza)
cmd_bt_list:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, msg_bt_bonds
    add     x0, x0, :lo12:msg_bt_bonds
    bl      print_string
    mov     w19, #0
1:  adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    2f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w19, w0
    adrp    x20, bt_bond_table
    add     x20, x20, :lo12:bt_bond_table
    add     x20, x20, x0
    mov     w0, w19
    bl      print_dec
    adrp    x0, msg_bt_colon
    add     x0, x0, :lo12:msg_bt_colon
    bl      print_string
    add     x0, x20, #16
    bl      print_string
    mov     w0, #' '
    bl      putc
    ldr     w0, [x20, #8]
    bl      bt_class_type_name
    bl      print_string
    ldrb    w0, [x20, #6]
    tst     w0, #2
    b.eq    11f
    adrp    x0, msg_bt_connected
    add     x0, x0, :lo12:msg_bt_connected
    bl      print_string
11: mov     w0, #'\n'
    bl      putc
    add     w19, w19, #1
    b       1b
2:  adrp    x0, msg_bt_found_list
    add     x0, x0, :lo12:msg_bt_found_list
    bl      print_string
    mov     w19, #0
3:  adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    8f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w19, w0
    adrp    x20, bt_scan_table
    add     x20, x20, :lo12:bt_scan_table
    add     x20, x20, x0
    mov     w0, w19
    bl      print_dec
    adrp    x0, msg_bt_colon
    add     x0, x0, :lo12:msg_bt_colon
    bl      print_string
    add     x0, x20, #16
    bl      print_string
    mov     w0, #' '
    bl      putc
    ldr     w0, [x20, #8]
    bl      bt_class_type_name
    bl      print_string
    adrp    x0, msg_bt_rssi
    add     x0, x0, :lo12:msg_bt_rssi
    bl      print_string
    ldr     w0, [x20, #12]
    sxtw    x0, w0
    cmp     x0, #0
    b.ge    31f
    mov     w0, #'-'
    bl      putc
    ldr     w0, [x20, #12]
    neg     w0, w0
31: bl      print_dec
    mov     w0, #'\n'
    bl      putc
    add     w19, w19, #1
    b       3b
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// cmd_bt_pair_index: w0=indice no scan, x1=pin ou 0
cmd_bt_pair_index:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    mov     w19, w0
    mov     x20, x1
    adrp    x0, bt_scan_count
    add     x0, x0, :lo12:bt_scan_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    mov     w0, #BT_DEV_SIZE
    mul     w0, w19, w0
    adrp    x21, bt_scan_table
    add     x21, x21, :lo12:bt_scan_table
    add     x21, x21, x0
    adrp    x0, msg_bt_pairing
    add     x0, x0, :lo12:msg_bt_pairing
    bl      print_string
    add     x0, x21, #16
    bl      print_string
    mov     w0, #'\n'
    bl      putc
    mov     x0, x21
    mov     x1, x20
    bl      bt_pair
    mov     w19, w0
    cbnz    w0, 1f
    adrp    x0, msg_bt_paired
    add     x0, x0, :lo12:msg_bt_paired
    bl      print_string
    b       8f
1:  adrp    x0, msg_bt_pair_fail
    add     x0, x0, :lo12:msg_bt_pair_fail
    bl      print_string
    mov     w0, w19
    bl      print_dec
    adrp    x0, msg_bt_pair_fail2
    add     x0, x0, :lo12:msg_bt_pair_fail2
    bl      print_string
    adrp    x0, bt_pair_error
    add     x0, x0, :lo12:bt_pair_error
    ldr     w0, [x0]
    bl      print_dec
    mov     w0, #'\n'
    bl      putc
    b       8f
9:  adrp    x0, msg_bt_no_index
    add     x0, x0, :lo12:msg_bt_no_index
    bl      print_string
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret


// cmd_bt_pair_line: "bt pair N [PIN]" em line_buffer
cmd_bt_pair_line:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x19, line_buffer
    add     x19, x19, :lo12:line_buffer
    add     x19, x19, #8            // apos "bt pair "
    ldrb    w0, [x19]
    sub     w0, w0, #'0'
    cmp     w0, #9
    b.gt    9f
    mov     w20, w0
    add     x19, x19, #1
    ldrb    w0, [x19]
    cmp     w0, #' '
    b.ne    1f
    add     x19, x19, #1            // PIN
    b       2f
1:  mov     x19, #0
2:  mov     w0, w20
    mov     x1, x19
    bl      cmd_bt_pair_index
    b       8f
9:  adrp    x0, msg_bt_no_index
    add     x0, x0, :lo12:msg_bt_no_index
    bl      print_string
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

// cmd_bt_unpair_line: "bt unpair N" (indice nos pareados)
cmd_bt_unpair_line:
    stp     x19, x20, [sp, #-96]!
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    str     x30, [sp, #80]
    adrp    x0, line_buffer
    add     x0, x0, :lo12:line_buffer
    ldrb    w0, [x0, #10]           // apos "bt unpair "
    sub     w0, w0, #'0'
    cmp     w0, #9
    b.gt    9f
    mov     w19, w0
    adrp    x0, bt_bond_count
    add     x0, x0, :lo12:bt_bond_count
    ldr     w0, [x0]
    cmp     w19, w0
    b.ge    9f
    mov     w0, #80
    mul     w0, w19, w0
    adrp    x20, bt_bond_table
    add     x20, x20, :lo12:bt_bond_table
    add     x20, x20, x0
    mov     x0, x20
    bl      bt_unpair
    adrp    x0, msg_bt_unpaired
    add     x0, x0, :lo12:msg_bt_unpaired
    bl      print_string
    b       8f
9:  adrp    x0, msg_bt_no_index
    add     x0, x0, :lo12:msg_bt_no_index
    bl      print_string
8:  ldr     x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp], #96
    ret

.section .rodata,"a",@progbits
bt_cmd_minidriver: .byte 0x01, 0x2E, 0xFC, 0x00
bt_cmd_scan_enable: .byte 0x01, 0x1A, 0x0C, 0x01, 0x03
bt_cmd_inquiry: .byte 0x01, 0x01, 0x04, 0x05, 0x33, 0x8B, 0x9E, 0x06, 0x00
bt_cmd_inquiry_cancel: .byte 0x01, 0x02, 0x04, 0x00
str_bt_name:    .asciz "PiOS-ASM"
str_bt_hcd_name:.asciz "BCM43430A1.hcd"
msg_bt_patch_start: .asciz "BT: a carregar patchram ("
msg_bt_patch_start2:.asciz " bytes)...\n"
msg_bt_patch_ok:.asciz "BT: patchram carregado, endereco "
msg_bt_patch_fail:.asciz "BT: patchram falhou (codigo "
msg_bt_patch_fail2:.asciz ", registo "
msg_bt_hcd_missing:.asciz "BT: BCM43430A1.hcd nao esta no PiOSFS. Copia-o para a raiz da particao 2 (vai na particao 1 da imagem SD; o kernel nao le FAT32). HCI basico continua.\n"
msg_bt_scanning:.asciz "BT: a procurar dispositivos (~8 s, q cancela)...\n"
msg_bt_found:   .asciz "BT: encontrado "
msg_bt_class:   .asciz " classe 0x"
msg_bt_rssi:    .asciz " RSSI "
msg_bt_scan_done:.asciz "BT: procura terminada, dispositivos: "
str_bt_bonds_magic:.asciz "PIOSBT01"
str_bt_default_pin:.asciz "0000"
str_bt_type_unknown:.asciz "desconhecido"
str_bt_type_computer:.asciz "computador"
str_bt_type_phone:.asciz "telefone"
str_bt_type_network:.asciz "rede"
str_bt_type_audio:.asciz "audio/video"
str_bt_type_peripheral:.asciz "periferico"
str_bt_type_imaging:.asciz "imagem"
str_bt_type_wearable:.asciz "vestivel"
str_bt_type_toy:.asciz "brinquedo"
str_bt_type_health:.asciz "saude"
msg_bt_bonds:.asciz "BT pareados:\n"
msg_bt_found_list:.asciz "BT encontrados (bt scan):\n"
msg_bt_colon:.asciz ": "
msg_bt_connected:.asciz " [ligado]"
msg_bt_pairing:.asciz "BT: a parear com "
msg_bt_paired:.asciz "BT: pareado e ligado.\n"
msg_bt_pair_fail:.asciz "BT: pareamento falhou (codigo "
msg_bt_pair_fail2:.asciz ", status HCI "
msg_bt_no_index:.asciz "BT: indice invalido (faz bt scan primeiro).\n"
msg_bt_unpaired:.asciz "BT: despareado.\n"
.section .bss,"aw",@nobits
.align 3
bt_patchram_loaded: .word 0
bt_patchram_fail_record: .word 0
bt_hcd_records: .word 0
bt_scan_count:  .word 0
bt_scan_table:  .space 640
bt_bond_count:  .word 0
bt_bond_table:  .space 640
bt_enabled:     .word 0
.section .data,"aw",@progbits
bt_accept_incoming:.word 1
.section .bss,"aw",@nobits
bt_last_event:  .word 0
bt_last_cmd_status:.word 0
bt_last_cmd_opcode:.word 0
bt_pair_error:  .word 0
bt_pair_ssp_status:.word 0
bt_pair_passkey:.word 0
bt_pair_passkey_input:.word 0
bt_pair_pin_len:.word 0
bt_pair_pin:    .space 16
bt_acl_mtu:     .word 0
bt_l2cap_id:    .word 0
bt_pkt_len:     .word 0
bt_pkt_buf:     .space 1024
bt_acl_buf:     .space 1032
bt_sig_buf:     .space 64
bt_sig_params:  .space 32
bt_hid_handle:  .word 0
bt_hid_ctrl_cid:.word 0
bt_hid_int_cid: .word 0
bt_hid_report_len:.word 0
bt_hid_report:  .space 64
bt_a2dp_handle: .word 0
bt_a2dp_cid:    .word 0
bt_a2dp_seid:   .word 0
bt_a2dp_state:  .word 0
bt_a2dp_caps_len:.word 0
bt_a2dp_caps:   .space 64
bt_cmd_buf:     .space 264
bt_hcd_buf:     .space 40960
.section .text,"ax",@progbits

bt_status_print:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    adrp    x0, bt_present
    add     x0, x0, :lo12:bt_present
    ldr     w0, [x0]
    cbz     w0, bt_status_none
    adrp    x0, msg_bt_ok
    add     x0, x0, :lo12:msg_bt_ok
    bl      print_string
    adrp    x0, bt_hci_ver
    add     x0, x0, :lo12:bt_hci_ver
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_bt_rev
    add     x0, x0, :lo12:msg_bt_rev
    bl      print_string
    adrp    x0, bt_hci_rev
    add     x0, x0, :lo12:bt_hci_rev
    ldr     w0, [x0]
    bl      net_print_hex16
    adrp    x0, msg_bt_lmp
    add     x0, x0, :lo12:msg_bt_lmp
    bl      print_string
    adrp    x0, bt_lmp_ver
    add     x0, x0, :lo12:bt_lmp_ver
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_bt_manuf
    add     x0, x0, :lo12:msg_bt_manuf
    bl      print_string
    adrp    x0, bt_manufacturer
    add     x0, x0, :lo12:bt_manufacturer
    ldr     w0, [x0]
    bl      print_dec
    adrp    x0, msg_bt_addr
    add     x0, x0, :lo12:msg_bt_addr
    bl      print_string
    adrp    x0, bt_bdaddr
    add     x0, x0, :lo12:bt_bdaddr
    bl      net_print_mac
    adrp    x0, bt_patchram_loaded
    add     x0, x0, :lo12:bt_patchram_loaded
    ldr     w0, [x0]
    cbz     w0, 1f
    adrp    x0, msg_bt_patched
    add     x0, x0, :lo12:msg_bt_patched
    bl      print_string
    b       bt_status_ret
1:  adrp    x0, msg_bt_nopatch
    add     x0, x0, :lo12:msg_bt_nopatch
    bl      print_string
    b       bt_status_ret
bt_status_none:
    adrp    x0, msg_bt_none
    add     x0, x0, :lo12:msg_bt_none
    bl      print_string
bt_status_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret

cmd_bt:
    stp     x29, x30, [sp, #-16]!
    adrp    x0, msg_bt_start
    add     x0, x0, :lo12:msg_bt_start
    bl      print_string
    bl      bt_power_on
1:  bl      bt_status_print
    ldp     x29, x30, [sp], #16
    ret

// ============================================================
// Dados
// ============================================================
.section .rodata,"a",@progbits
net_mac_fallback_bytes: .byte 0x02, 0x50, 0x69, 0x4F, 0x53, 0x01
bt_cmd_reset:   .byte 0x01, 0x03, 0x0C, 0x00
bt_cmd_version: .byte 0x01, 0x01, 0x10, 0x00
bt_cmd_bdaddr:  .byte 0x01, 0x09, 0x10, 0x00
msg_net_start:  .asciz "NET: a inicializar Ethernet USB (LAN9514)...\n"
msg_net_nodev:  .asciz "NET: dispositivo SMSC95xx nao encontrado (USB falhou?).\n"
msg_net_regerr: .asciz "NET: erro nos registos SMSC95xx/PHY.\n"
msg_net_timeout: .asciz "NET: DHCP sem resposta em 20s (cabo/link/servidor?).\n"
msg_net_dhcp_ok: .asciz "NET: DHCP IP "
msg_net_dhcp_gw: .asciz " gateway "
msg_net_none:   .asciz "NET: nao inicializado (corre 'net').\n"
msg_net_status1: .asciz "NET: SMSC95xx PID 0x"
msg_net_status_addr: .asciz " endereco USB "
msg_net_status_ep: .asciz " bulk IN EP"
msg_net_status_ep2: .asciz " OUT EP"
msg_net_status_fallback: .asciz " (fallback)"
msg_net_mac:    .asciz "NET MAC: "
msg_net_link:   .asciz "NET link: "
msg_net_linkup: .asciz "up "
msg_net_mbps:   .asciz " Mbps "
msg_net_full:   .asciz "full-duplex"
msg_net_half:   .asciz "half-duplex"
msg_net_linkdown: .asciz "down (sem cabo?)\n"
msg_net_ip:     .asciz "NET IP: "
msg_net_mask:   .asciz " mascara "
msg_net_gw:     .asciz " gateway "
msg_net_dns:    .asciz " DNS "
msg_net_dns2:   .asciz " DNS2 "
msg_net_mode_dhcp:.asciz " (DHCP)"
msg_net_mode_static:.asciz " (estatico)"
msg_net_noip:   .asciz "sem IP (DHCP estado "
msg_net_noip2:  .asciz ": 1=discover 2=request 3=ok)\n"
msg_net_counters: .asciz "NET frames RX="
msg_net_tx:     .asciz " TX="
msg_wifi_state: .asciz "WIFI: "
msg_wifi_none2: .asciz "sem estado (corre 'wifi' ou Configuracoes > Wi-Fi)"
msg_wifi_chip2: .asciz "WIFI chip=0x"
msg_wifi_family:.asciz " familia="
msg_wifi_mac2:  .asciz " MAC="
msg_wifi_fwver: .asciz "WIFI firmware: "
msg_wifi_scan_sep:.asciz "  sinal="
msg_wifi_scan_pct:.asciz "% auth="
msg_wifi_scan_chan:.asciz " canal="
str_fw_dir:     .asciz "/Sistema/Firmware/"
str_fw_ext_bin: .asciz ".bin"
str_fw_ext_txt: .asciz ".txt"
str_fw_ext_clm: .asciz ".clm_blob"
str_fw_43430_pi3:.asciz "brcmfmac43430-sdio.raspberrypi,3-model-b"
str_fw_43455_pi3p:.asciz "brcmfmac43455-sdio.raspberrypi,3-model-b-plus"
str_fw_43455_pi4:.asciz "brcmfmac43455-sdio.raspberrypi,4-model-b"
str_fw_43456_pi400:.asciz "brcmfmac43456-sdio.raspberrypi,400"
str_fw_43456_cm4:.asciz "brcmfmac43456-sdio.raspberrypi,4-compute-module"
str_fw_43455_pi5:.asciz "brcmfmac43455-sdio.raspberrypi,5-model-b"
str_fw_43430_gen:.asciz "brcmfmac43430-sdio"
str_fw_43455_gen:.asciz "brcmfmac43455-sdio"
str_fw_43456_gen:.asciz "brcmfmac43456-sdio"
str_nv_macaddr: .asciz "macaddr="
str_nv_il0macaddr:.asciz "il0macaddr="
str_wifi_country:.asciz "PT"
str_iovar_escan:.asciz "escan"
str_iovar_infra:.asciz "infra"
str_iovar_auth: .asciz "auth"
str_iovar_wsec: .asciz "wsec"
str_iovar_wpa_auth:.asciz "wpa_auth"
str_iovar_sup_wpa:.asciz "sup_wpa"
str_iovar_mfp:  .asciz "mfp"
str_iovar_wsec_pmk:.asciz "wsec_pmk"
str_iovar_sae_password:.asciz "sae_password"
str_iovar_wsec_key:.asciz "wsec_key"
wifi_mac_ph1:   .byte 0x00,0x90,0x4c,0xc5,0x12,0x38
wifi_mac_ph2:   .byte 0xb8,0x27,0xeb,0x74,0xf2,0x6c
str_wifi_loading:.asciz "A carregar firmware Wi-Fi..."
str_wifi_ready: .asciz "Wi-Fi pronto (sem ligacao)"
str_wifi_scanning:.asciz "A procurar redes..."
str_wifi_scan_done:.asciz "Redes encontradas"
str_wifi_scan_none:.asciz "Nenhuma rede encontrada"
str_wifi_joining:.asciz "A ligar..."
str_wifi_handshake:.asciz "Associado, handshake WPA..."
str_wifi_off:   .asciz "Wi-Fi desligado"
str_wifi_lost:  .asciz "Ligacao Wi-Fi perdida"
str_wifi_busy:  .asciz "Wi-Fi ocupado"
str_wifi_conn_sep:.asciz " - "
str_wifi_conn_noip:.asciz "a obter IP..."
str_wifi_auto_none:.asciz "Rede conhecida nao encontrada"
str_wifi_auto_nopass:.asciz "Senha guardada nao decifra nesta conta"
str_wifi_err_board:.asciz "Placa diferente da imagem: Wi-Fi recusado"
str_wifi_err_probe:.asciz "Chip Wi-Fi nao respondeu (WL_ON/pinos?)"
str_wifi_err_chip:.asciz "Chip Wi-Fi desconhecido"
str_wifi_err_fw:.asciz "Firmware em falta em /Sistema/Firmware"
str_wifi_err_fwload:.asciz "Falha a carregar firmware Wi-Fi"
str_wifi_err_mac:.asciz "MAC do Wi-Fi invalido/placeholder"
str_wifi_err_up:.asciz "Falha a ativar Wi-Fi"
str_wifi_err_scan:.asciz "Falha no scan Wi-Fi"
str_wifi_err_ssid:.asciz "Nome de rede invalido"
str_wifi_err_sec:.asciz "Seguranca nao suportada (WEP/enterprise)"
str_wifi_err_join:.asciz "Falha a ligar (driver/firmware)"
str_wifi_err_refused:.asciz "Ligacao recusada (senha/rede?)"
str_wifi_err_timeout:.asciz "Tempo esgotado a ligar"
str_wifi_err_eapol:.asciz "Handshake WPA falhou"
str_wifi_err_eapol_to:.asciz "Handshake WPA sem resposta"
str_wifi_err_cipher:.asciz "Cifra WPA nao suportada"
str_wifi_err_wpa3fw:.asciz "WPA3 precisa firmware especifico da placa"
str_wifi_err_extsae:.asciz "WPA3: SAE externo do firmware nao suportado ainda"
msg_bt_start:   .asciz "BT: a sondar BCM43438 por HCI/mini-UART...\n"
msg_bt_ok:      .asciz "BT: HCI versao "
msg_bt_rev:     .asciz " rev 0x"
msg_bt_lmp:     .asciz " LMP "
msg_bt_manuf:   .asciz " fabricante "
msg_bt_addr:    .asciz " endereco "
msg_bt_nopatch: .asciz " (sem patchram: copia BCM43430A1.hcd p/ o PiOSFS e corre 'bt patch')\n"
msg_bt_patched: .asciz " (patchram carregado, nome PiOS-ASM, descobrivel)\n"
msg_bt_none:    .asciz "BT: sem resposta HCI (BT_ON/baud/core clock?).\n"
msg_bt_patchram_stub: .asciz "BT: falta BCM43430A1.hcd do usuario (ver net.S).\n"

.section .data,"aw",@progbits
.align 4
net_mbox_mac_msg:   .space 32
net_mbox_gpio_msg:  .space 32

.section .bss,"aw",@nobits
.align 3
// Ethernet / IP
net_ready:      .word 0
net_link:       .word 0
net_speed:      .word 0
net_duplex:     .word 0
net_dev_addr:   .word 0
net_dev_speed:  .word 0
net_dev_hub:    .word 0
net_dev_port:   .word 0
net_dev_pid:    .word 0
net_chip_id:    .word 0
net_ep_in:      .word 0
net_ep_out:     .word 0
net_mps_in:     .word 0
net_mps_out:    .word 0
net_ep_fallback: .word 0
net_rx_toggle:  .word 0
net_tx_toggle:  .word 0
net_bulk_done:  .word 0
net_bulk_mps:   .word 0
net_rx_count:   .word 0
net_tx_count:   .word 0
net_dhcp_state: .word 0
net_dhcp_retries: .word 0
net_dhcp_xid:   .word 0
net_dhcp_lease: .word 0
net_dhcp_deadline: .quad 0
net_next_link_check: .quad 0
smsc_reg_val:   .word 0
.align 3
net_mac:        .space 8
net_ip:         .space 4
net_mask:       .space 4
net_gw:         .space 4
net_dns:        .space 4
net_dhcp_offered: .space 4
net_dhcp_server:  .space 4
net_dhcp_mask:    .space 4
net_dhcp_gw:      .space 4
net_dhcp_dns:     .space 4
net_dhcp_dns2:    .space 4
net_dhcp_ntp:     .space 4
.align 4
smsc_reg_buf:   .space 64
net_frame_buf:  .space 1600
net_tx_buf:     .space 1600
net_rx_buf:     .space 2048
// Wi-Fi
wifi_present:   .word 0
wifi_power_ok:  .word 0
wifi_funcs:     .word 0
wifi_rca:       .word 0
wifi_ocr:       .word 0
wifi_vendor:    .word 0
wifi_device:    .word 0
wifi_chip_id:   .word 0
wifi_cis_addr:  .word 0
wifi_bus4:      .word 0
wifi_last_int:  .word 0
wifi_cmd52_data: .word 0
wifi_cmd52_flags: .word 0
wifi_bp_val:    .word 0
wifi_resp:      .space 16
wifi_cis_buf:   .space 16
.align 4
wifi_bp_buf:    .space 64
// Integracao Wi-Fi v0.12 (net_iface_active e wifi_connected
// definidos na seccao TCP, junto de net_cfg_device_present)
net_eth_mac:    .space 8
wifi_driver_present:.word 0
wifi_state_int: .word 0
wifi_last_err_code:.word 0
wifi_fw_idsup:  .word 0
wifi_fw_extsae: .word 0
wifi_fw_specific:.word 0
wifi_join_mode: .word 0
wifi_target_auth:.word 0
wifi_target_chan:.word 0
wifi_target_akm_mask:.word 0
wifi_target_cipher_mask:.word 0
wifi_pass_len:  .word 0
wifi_eapol_state:.word 0
wifi_akm:       .word 0
wifi_cipher_type:    .word 0
wifi_desc_ver:  .word 0
wifi_user_off:  .word 0
wifi_auto_pending:.word 0
wifi_reconnect_tries:.word 0
wifi_tick_busy: .word 0
wifi_in_topbar: .word 0
wifi_conn_ip_seen:.word 0
wifi_scan_deadline:.quad 0
wifi_join_deadline:.quad 0
wifi_reconnect_at:.quad 0
wifi_tick_last: .quad 0
wifi_serial_val:.quad 0
wifi_mac:       .space 8
wifi_tmp_mac:   .space 8
wifi_target_bssid:.space 8
wifi_target_ssid:.space 40
wifi_auto_tried_name:.space 40
wifi_status_str:.space 96
wifi_pass_copy: .space 64
wifi_pmk:       .space 32
wifi_ptk:       .space 64
wifi_snonce:    .space 32
wifi_anonce:    .space 32
wifi_replay:    .space 8
wifi_cred_buf:  .space 80
wifi_key_buf:   .space 80
wifi_kde_buf:   .space 256
wifi_scan_tmp:  .space 64
wifi_escan_req: .space 80
wifi_path_buf:  .space 256
wifi_dirent:    .space 288
wifi_fw_sets:   .space 5*64
.align 4
wifi_tx_pad:    .space 1520
wifi_eapol_buf: .space 1600
// Bluetooth
bt_present:     .word 0
bt_power_ok:    .word 0
bt_hci_ver:     .word 0
bt_hci_rev:     .word 0
bt_lmp_ver:     .word 0
bt_lmp_subver:  .word 0
bt_manufacturer: .word 0
bt_evt_len:     .word 0
bt_bdaddr:      .space 8
bt_evt_buf:     .space 260
